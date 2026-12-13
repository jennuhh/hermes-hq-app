import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw chat transport and transcript")
@MainActor
struct OpenClawChatTests {
    private let session = "agent:otto:main"

    private func makeSession() -> LiveChatSession {
        let account = GatewayAccount(id: "oc-chat-\(UUID().uuidString)", baseURL: URL(string: "https://example.com")!,
                                     kind: .openclaw, username: nil, label: "OpenClaw")
        let client = FakeOpenClawNativeClient(account: account)
        let chat = LiveChatSession(client: client, account: account, profile: "otto", storedSessionId: session,
                                   title: "Main", head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        chat.runtimeSessionId = session
        return chat
    }

    @Test func commandReadsAndRevisionsIncludeNativeArgumentChoices() async throws {
        let chat = makeSession()
        let client = try #require(chat.client as? FakeOpenClawNativeClient)
        client.on("commands.list") { _, _ in
            ["commands": [["name": "think", "args": [["choices": [["value": "high"]]]]]]]
        }
        let first = try await chat.requestCommandsCatalog()
        #expect(first.openClaw?.options(for: "/think ")?.items.first?.text == "high")
        let call = try #require(client.recordedCalls.first)
        #expect(call.viaNative && call.method == "commands.list")
        #expect(call.params["sessionKey"]?.string == session)
        #expect(call.params["includeArgs"]?.bool == true)
        client.on("commands.list") { _, _ in
            ["commands": [["name": "think", "args": [["choices": [["value": "low"]]]]]]]
        }
        let second = try await chat.requestCommandsCatalog()
        #expect(CommandRevision(first) != CommandRevision(second))
    }

    @Test func queueRemainsAnOpenClawTextCommand() async throws {
        let chat = makeSession()
        let client = try #require(chat.client as? FakeOpenClawNativeClient)
        await chat.performSlash("/queue collect", recordInput: true)
        try #require(await waitUntil { client.recordedCalls.contains { $0.method == "prompt.submit" } })
        #expect(client.recordedCalls.first { $0.method == "prompt.submit" }?.params["text"] == "/queue collect")
    }

    @Test func queuedReplyCanFinishWithoutDeltasOrHermesRowIDs() {
        let chat = makeSession()
        chat.appendMessage(ChatMessage(id: "queued", role: .user, parts: [.text("Next")]))
        chat.turn.busy = true
        chat.turn.userAnchorId = "queued"
        chat.protectedAnchor = "queued"
        var runs = OpenClawChatRuns()
        let final: JSONValue = ["runId": "second", "state": "final", "message": ["content": "Ready"]]
        for update in runs.receive(final, session: session) {
            chat.dispatch(GatewayEvent(type: update.type, sessionId: session, seq: nil, payload: update.payload))
        }
        #expect(chat.messages.last?.plainText == "Ready")
        #expect(!chat.turn.busy)
        #expect(runs.receive(final, session: session).isEmpty)
    }

    @Test func streamCorrectionDoesNotDuplicateWordsOrLoseSteps() throws {
        var runs = OpenClawChatRuns()
        let chat = makeSession()
        func receive(_ event: JSONValue) {
            for update in runs.receive(event, session: session) {
                chat.dispatch(GatewayEvent(type: update.type, sessionId: session, seq: nil, payload: update.payload))
            }
        }
        receive(["runId": "r", "state": "status", "phase": "preparing_workspace", "seq": 1])
        #expect(chat.turn.providerWait == "Preparing the workspace…")
        receive(["runId": "r", "state": "delta", "deltaText": "First draft", "seq": 2])
        #expect(chat.turn.providerWait == nil)
        chat.dispatch(GatewayEvent(type: "tool.start", sessionId: session, seq: nil, payload: ["tool_id": "t", "name": "read"]))
        receive(["runId": "r", "state": "delta", "deltaText": "Extra", "seq": 3])
        receive(["runId": "r", "state": "delta", "deltaText": "Corrected", "seq": 4, "replace": true])
        receive(["runId": "r", "state": "delta", "deltaText": " stale", "seq": 3])
        receive(["runId": "r", "state": "delta", "message": ["content": "Corrected reply"], "seq": 5])
        chat.flushDeltas()
        let message = try #require(chat.messages.last)
        #expect(message.plainText == "Corrected reply")
        #expect(message.parts.contains(where: TranscriptMerge.isTool))
        receive(["runId": "r", "state": "final", "message": ["content": "[[reply_to_current]] Corrected reply"],
                 "usage": ["totalTokens": 77, "output": 12]])
        #expect(chat.messages.last?.plainText == "Corrected reply")
        #expect(chat.menus.usage?.total == 77)
        #expect(!chat.turn.busy)
    }

    @Test func streamingHidesSplitTagsAndHealsDroppedDeltas() {
        var runs = OpenClawChatRuns()
        var text: [String] = []
        for chunk in ["[", "[reply_to", ": 123]", "]", " Hello"] {
            let events = runs.receive(["runId": "r", "state": "delta", "deltaText": .string(chunk)], session: session)
            text += events.compactMap { $0.payload["text"]?.string }
        }
        #expect(text == ["Hello"])
        let recovered = runs.receive(["runId": "r", "state": "delta", "deltaText": "!",
                                      "message": ["content": "Hello there!"]], session: session)
        #expect(recovered.last?.payload["text"]?.string == " there!")
    }

    @Test func coldOpenAndReconnectRestoreThePartialThenSettleFromHistory() throws {
        var runs = OpenClawChatRuns()
        let chat = makeSession()
        let raw: JSONValue = [
            "sessionInfo": ["hasActiveRun": true],
            "inFlightRun": ["runId": "r", "text": "[[reply_to_current]] Partial", "startedAt": 1_774_000_001_000],
            "messages": [["role": "user", "content": "Go"]]
        ]
        let page = OpenClawTranslation.historyPage(sessionKey: session, profile: "otto", payload: raw,
                                                    requestedLimit: 24, requestedOffset: 0)
        let request = HistoryRequest(storedSessionId: session, profile: "otto", limit: 24)
        let decoded = try HistoryAPI.decodePage(page.encoded(), request: request)
        let restored = runs.restore(decoded.openClawRun, session: session)
        chat.graftInflight(restored)
        #expect(runs.active[session] == "r")
        #expect(restored["turn_started_at"]?.int == 1_774_000_001)
        #expect(chat.turn.busy)
        #expect(chat.messages.last?.plainText == "Partial")
        let delta = runs.receive(["runId": "r", "state": "delta", "message": ["content": "Partial reply"]], session: session)
        #expect(delta.count == 1)
        #expect(delta.first?.payload["text"]?.string == " reply")
        let idle = OpenClawTranslation.activeRun(["sessionInfo": ["hasActiveRun": false]])
        chat.graftInflight(runs.restore(idle, session: session))
        #expect(!chat.turn.busy)
        #expect(runs.active[session] == nil)
    }

    @Test func abortKeepsPartialAndDelayedAckCannotReviveIt() throws {
        var runs = OpenClawChatRuns()
        let start = runs.receive(["runId": "old", "state": "delta", "deltaText": "Partial"], session: session)
        #expect(start.map(\.type) == ["message.start", "message.delta"])
        runs.acknowledge("old", session: session)
        let aborted: JSONValue = ["runId": "old", "state": "aborted", "message": ["content": "Partial text"]]
        let updates = runs.receive(aborted, session: session)
        #expect(updates.map(\.type) == ["message.complete"])
        #expect(updates.first?.payload["status"]?.string == "interrupted")
        #expect(updates.first?.payload["text"]?.string == "Partial text")
        runs.acknowledge("current", session: session)
        runs.acknowledge("old", session: session)
        #expect(runs.receive(aborted, session: session).isEmpty)
        #expect(runs.active[session] == "current")
        #expect(runs.session(for: "old") == nil)
        let unknown = runs.receive(["runId": "other", "state": "unknown"], session: session)
        #expect(unknown.isEmpty)
        #expect(runs.active[session] == "current")
    }

    @Test func historyUsesPhysicalOffsetsAndStableSequenceAcrossDifferentPageSizes() throws {
        let rows: [JSONValue] = [
            ["role": "user", "content": "Go", "__openclaw": ["seq": 8]],
            ["role": "assistant", "content": [["type": "toolCall", "id": "t", "name": "read"]], "__openclaw": ["seq": 9]],
            ["role": "toolResult", "toolCallId": "t", "content": [["type": "text", "text": "Unavailable"]],
             "isError": true, "__openclaw": ["seq": 9]],
            ["role": "assistant", "content": "Raw", "openclawDisplayContent": [["type": "text", "text": "Shown"]],
             "__openclaw": ["seq": 12]],
        ]
        let page = OpenClawTranslation.historyPage(sessionKey: session, profile: "otto",
            payload: ["messages": .array(rows), "hasMore": true, "nextOffset": 5, "totalMessages": 12],
            requestedLimit: 24, requestedOffset: 0)
        let tail = OpenClawTranslation.historyPage(sessionKey: session, profile: "otto",
            payload: ["messages": .array([rows[3]])], requestedLimit: 1, requestedOffset: 0)
        #expect(page["pagination"]?["next_offset"]?.int == 5)
        let translated = try #require(page["messages"]?.array)
        #expect(translated.last == tail["messages"]?.array?.first)
        #expect(translated.last?["content"]?.string == "Shown")
        let ids = translated.compactMap(HistoryPage.rowId)
        #expect(ids == ids.sorted())
        #expect(Set(ids).count == 4)
        let messages = Hydration.fold(translated).messages
        let tools = messages.flatMap(\.parts).compactMap { part -> ToolCall? in
            if case .tool(let call) = part { return call }
            return nil
        }
        #expect(tools.first?.state == .failed)
        #expect(tools.first?.summary == "Unavailable")
    }

    @Test func exportFollowsShortAndHiddenPagesWithoutReversingMessages() async throws {
        let key = session
        let client = PagesFakeClient { request in
            let offset = Int(request.query["offset"] ?? "0") ?? 0
            let page: JSONValue
            switch offset {
            case 0:
                page = ["messages": [
                    ["role": "user", "content": "Third", "__openclaw": ["seq": 7]],
                    ["role": "assistant", "content": "Fourth", "__openclaw": ["seq": 9]]
                ], "nextOffset": 3, "hasMore": true]
            case 3:
                page = ["messages": [], "nextOffset": 5, "hasMore": true]
            default:
                page = ["messages": [
                    ["role": "user", "content": "First", "__openclaw": ["seq": 1]],
                    ["role": "assistant", "content": "Second", "__openclaw": ["seq": 2]],
                    ["role": "user", "content": "Third", "__openclaw": ["seq": 7]]
                ], "hasMore": false]
            }
            return OpenClawTranslation.historyPage(sessionKey: key, profile: "otto", payload: page,
                                                   requestedLimit: 500, requestedOffset: offset)
        }
        let rows = try await ChatTranscript.openClawRows(client: client, storedSessionId: session, profile: "otto")
        #expect(rows.compactMap { $0["content"]?.string } == ["First", "Second", "Third", "Fourth"])
        #expect(client.log.map { $0.query["offset"] ?? "0" } == ["0", "3", "5"])
        #expect(client.log.allSatisfy { $0.query["order"] == "latest" })
    }

    @Test func visibleReplyOmitsThoughtsMetadataAndTags() {
        #expect(OpenClawTranslation.replyText(["role": "assistant", "usage": ["input": 10]]) == "")
        let message: JSONValue = ["content": [
            ["type": "reasoning", "text": "Private"], ["type": "toolCall", "name": "read"],
            ["type": "text", "text": "[[reply_to: 123]] Answer"]
        ]]
        #expect(OpenClawTranslation.replyText(message) == "Answer")
    }

    @Test func imageOnlyPromptsSurviveHistory() throws {
        let message: JSONValue = ["role": "user", "content": [["type": "image", "url": "https://example.com/photo.jpg"]]]
        let page = OpenClawTranslation.historyPage(sessionKey: session, profile: "otto",
            payload: ["messages": [message]], requestedLimit: 24, requestedOffset: 0)
        let folded = Hydration.fold(try #require(page["messages"]?.array))
        let row = try #require(folded.messages.first)
        #expect(row.plainText.isEmpty)
        #expect(folded.meta[row.id]?.attachments.first?.source == .remote(URL(string: "https://example.com/photo.jpg")!))
    }

    @Test func attachmentsStayWithThePromptAndUseNoManagedFilesRPC() async throws {
        let chat = makeSession()
        let center = chat.attachmentCenter
        defer { AttachmentCenter.signedOut(accountId: chat.account.id) }
        let client = try #require(chat.client as? FakeOpenClawNativeClient)
        let bytes = Data("Hello".utf8)
        var drafts: [DraftAttachment] = []
        for (name, kind, uti) in [("note.txt", DraftAttachment.Kind.file, "public.plain-text"), ("photo.jpg", .image, "public.jpeg")] {
            let id = UUID().uuidString
            _ = try center.staging.write(bytes, id: id, name: name)
            let draft = DraftAttachment(id: id, kind: kind, name: name, localFile: "\(id)/\(name)", byteSize: Int64(bytes.count),
                                        typeIdentifier: uti, upload: .waiting)
            center.add(draft, scope: chat.draftScope, profile: "otto")
            drafts.append(draft)
        }
        _ = center.takeForSend(chat.draftScope)
        let result = await chat.attachForSend(drafts, localId: "l", epoch: chat.stopEpoch)
        guard case .ready(let sent) = result else { Issue.record("Couldn’t prepare inline attachments"); return }
        #expect(client.recordedCalls.isEmpty)
        #expect(sent.submitAttachments.count == 2)
        #expect(sent.submitAttachments.first?["content"]?.string == bytes.base64EncodedString())
        #expect(sent.submitAttachments.first?["type"]?.string == "file")
        #expect(sent.submitAttachments.last?["mimeType"]?.string == "image/jpeg")
        let prompt: JSONValue = ["submission_id": "hq-one", "text": "Review", "profile": "otto"]
        let params = OpenClawTranslation.chatSendParams(session: session, prompt: prompt, attachments: sent.submitAttachments)
        #expect(params["attachments"]?.array == sent.submitAttachments)
        #expect(params["idempotencyKey"]?.string == "hq-one")
        #expect(params["attachments"]?[0]?["path"] == nil)
        #expect(params == OpenClawTranslation.chatSendParams(session: session, prompt: prompt, attachments: sent.submitAttachments))
    }

    @Test func gatewayLimitsRefuseOversizedPicksBeforeSending() async throws {
        let info = OpenClawHandshakeInfo.parse(from: [
            "policy": ["maxPayload": 1048576, "attachments": ["maxBytes": 64, "maxImageBytes": 4]]
        ])
        #expect(OpenClawChatAttachments.budget(info) == 589824)
        let chat = makeSession()
        let center = chat.attachmentCenter
        defer { AttachmentCenter.signedOut(accountId: chat.account.id) }
        let id = UUID().uuidString
        let file = try center.staging.write(Data("Hello".utf8), id: id, name: "photo.jpg")
        let draft = DraftAttachment(id: id, kind: .image, name: "photo.jpg", localFile: "\(id)/photo.jpg",
                                    byteSize: 5, typeIdentifier: "public.jpeg", upload: .waiting)
        do {
            _ = try await OpenClawChatAttachments.encode(draft, at: file, policy: info, remaining: 64)
            Issue.record("Image exceeded the server limit")
        } catch let error as AttachmentUploadError {
            #expect(error == AttachmentUploadError.tooBig("photo.jpg"))
        }
    }
}
