import Foundation
import Testing
@testable import HermesHQNative

@MainActor
@Suite("OpenClaw Session Tools and Side Chat")
struct OpenClawSessionToolsTests {
    private func workspace(_ fake: FakeOpenClawNativeClient) -> OpenClawSessionWorkspaceModel {
        OpenClawSessionWorkspaceModel(client: fake, account: fake.account, sessionKey: "agent:otto:main", sessionTitle: "Main")
    }

    @Test("Workspace folders and global search use browser entries independently of touched files")
    func browserAndSearch() async throws {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        fake.on("sessions.files.list") { params, _ in
            let searching = params["search"]?.string == "note"
            let root = !searching && params["path"] == nil
            let entry: JSONValue = root
                ? .object(["path": .string("docs"), "kind": .string("directory"), "sessionKind": .string("mixed")])
                : .object(["path": .string("docs/note.md"), "kind": .string("file"), "sessionKind": .string("read")])
            return .object([
                "files": .array([.object(["path": .string("/Users/me/docs/readme.md"), "workspacePath": .string("docs/readme.md"),
                                           "kind": .string("modified"), "missing": .bool(false)])]),
                "browser": .object(["entries": .array([entry]), "truncated": .bool(searching)])
            ])
        }
        model.tab = .files
        await model.loadCurrentTab()
        let folder = try #require(model.visibleFiles.first)
        #expect(folder.isDirectory)
        #expect(folder.activity == "Read and modified")
        await model.openSessionFile(folder, inSheet: true)
        #expect(model.folderPath == "docs")
        #expect(!model.showFileSheet)
        await model.loadCurrentTab()
        #expect(fake.recordedCalls.last?.params["path"]?.string == "docs")
        #expect(model.visibleFiles.first?.path == "docs/note.md")
        model.fileSearch = "  note "
        await model.loadCurrentTab()
        #expect(fake.recordedCalls.last?.params["search"]?.string == "note")
        #expect(fake.recordedCalls.last?.params["path"] == nil)
        #expect(model.fileListTruncated)
        model.fileScope = .touched
        #expect(model.visibleFiles.isEmpty)
        model.fileSearch = "README"
        #expect(model.visibleFiles.first?.displayPath == "docs/readme.md")
        #expect(model.visibleFiles.first?.path == "/Users/me/docs/readme.md")
        #expect(model.visibleFiles.first?.activity == "Modified")
        #expect(fake.recordedCalls.map(\.method) == Array(repeating: "sessions.files.list", count: 3))
    }

    @Test("A late workspace search cannot overwrite a newer result")
    func searchOrder() async {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        model.tab = .files
        fake.on("sessions.files.list") { [weak model] params, _ in
            let search = params["search"]?.string ?? ""
            if search == "old", let model {
                await MainActor.run { model.fileSearch = "new" }
                await model.loadCurrentTab()
            }
            return .object(["browser": .object(["entries": .array([.object(["path": .string(search)])])])])
        }
        model.fileSearch = "old"
        await model.loadCurrentTab()
        #expect(model.visibleFiles.first?.path == "new")
        #expect(!model.loading)
    }

    @Test("Read-only, image and unsupported previews can never send sessions.files.set")
    func binaryPreview() async throws {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        model.tab = .files
        let entry = try #require(OpenClawSessionWorkspaceModel.SessionFileEntry(.object(["path": .string("preview")])))
        for file: JSONValue in [
            .object(["previewKind": .string("image"), "contentEncoding": .string("base64"),
                     "content": .string("AA=="), "hash": .string("malformed")]),
            .object(["previewKind": .string("unsupported"), "hash": .string("malformed")]),
            .object(["previewKind": .string("text"), "content": .string("read only")]),
            .object(["contentEncoding": .string("utf8"), "hash": .string("malformed")])
        ] {
            fake.on("sessions.files.get") { _, _ in .object(["file": file]) }
            await model.openSessionFile(entry, inSheet: false)
            let opened = try #require(model.openFile)
            #expect(!opened.editable)
            #expect(opened.content != "AA==")
            await model.saveOpenFile()
        }
        #expect(!fake.recordedCalls.contains { $0.method == "sessions.files.set" })
    }

    @Test("A conflict preserves the user's draft, and the next confirmed save rotates its hash")
    func conflict() async throws {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        model.tab = .files
        let entry = try #require(OpenClawSessionWorkspaceModel.SessionFileEntry(.object(["path": .string("note.md")])))
        let initial = String(repeating: "a", count: 64)
        let latest = String(repeating: "b", count: 64)
        fake.on("sessions.files.get") { _, _ in
            .object(["file": .object(["previewKind": .string("text"), "hash": .string(initial), "content": .string("Hello")])])
        }
        fake.on("sessions.files.set") { _, _ in
            throw RPCError(code: -32602, message: "changed", data: .object(["type": .string("session_file_conflict")]))
        }
        await model.openSessionFile(entry, inSheet: true)
        await model.saveOpenFile()
        #expect(fake.recordedCalls.count == 1)
        model.openFile?.content = "Hello again"
        await model.saveOpenFile()
        #expect(model.showFileSheet)
        #expect(model.openFile?.isDirty == true)
        #expect(model.openFile?.content == "Hello again")
        #expect(model.fileError?.contains("changed") == true)
        #expect(model.openFile?.hash == initial)
        fake.on("sessions.files.set") { params, _ in
            #expect(params["expectedHash"]?.string == initial)
            #expect(params["content"]?.string == "Hello again")
            return .object(["file": .object(["hash": .string(latest)])])
        }
        await model.saveOpenFile()
        #expect(model.openFile?.hash == latest)
        #expect(model.openFile?.isDirty == false)
        #expect(!model.showFileSheet)
        #expect(model.fileError == nil)
    }

    @Test("Remote reveal failure is not reported as a successful open")
    func revealFailure() async {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        fake.on("sessions.files.reveal") { params, _ in
            #expect(params["key"]?.string == "agent:otto:main")
            return .object(["ok": .bool(false), "error": .string("Remote workspace")])
        }
        await model.revealWorkspaceOnHost()
        #expect(model.errorMessage == "Remote workspace")
        #expect(model.noticeMessage == nil)
    }

    @Test("Branch operations prefer persisted OpenClaw entry IDs and exclude pending and hidden user turns")
    func branchTargets() async throws {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        fake.on("chat.history") { _, _ in
            .object(["messages": .array([
                .object(["role": .string("user"), "id": .string("transport"),
                         "__openclaw": .object(["id": .string("entry-1")]), "content": .string("First")]),
                .object(["role": .string("user"), "__openclaw": .object(["id": .string("pending:queued")])]),
                .object(["role": .string("user"), "entryId": .string("hidden"), "display": .bool(false)]),
                .object(["role": .string("assistant"), "entryId": .string("agent")])
            ])])
        }
        model.tab = .branches
        await model.loadCurrentTab()
        #expect(model.userTurns.map(\.id) == ["entry-1"])
        let turn = try #require(model.userTurns.first)
        await model.forkAtUserTurn(turn)
        #expect(fake.recordedCalls.last?.params["entryId"]?.string == "entry-1")
    }

    @Test("The gateway's methods and scopes control available tools and writes")
    func permissionGates() async {
        let fake = FakeOpenClawNativeClient(handshake: OpenClawHandshakeInfo(
            grantedScopes: ["operator.sessions.read"], advertisedMethods: [
                "sessions.files.list", "sessions.files.reveal", "sessions.files.set",
                "sessions.companion.ask", "sessions.storage.status", "sessions.storage.run",
                "sessions.fork", "sessions.rewind"
            ], isPopulated: true))
        let model = workspace(fake)
        #expect(model.availableTabs == [.files])
        #expect(model.tab == .files)
        #expect(!model.canRevealWorkspace)
        #expect(!model.canFork && !model.canRewind)
        model.companion.draft = "What changed?"
        #expect(!model.companion.canSendDraft)
        await model.revealWorkspaceOnHost()
        await model.runStorageMaintenance()
        await model.companion.ask()
        #expect(fake.recordedCalls.isEmpty)
    }

    @Test("Slash questions wait for history, preserve unsent drafts and quotes, and survive concurrent refreshes")
    func sideChatPresentation() async throws {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake).companion
        fake.on("sessions.companion.state") { _, _ in
            .object(["exchanges": .array([.object(["question": .string("Earlier?"), "answer": .string("Yes."), "ts": .number(1_700_000_000_000)])])])
        }
        fake.on("sessions.companion.ask") { [weak model] params, _ in
            #expect(params["question"]?.string == "Explain")
            #expect(params["selectionContext"]?.string == "Quote")
            await model?.loadHistory()
            await model?.clear()
            await model?.ask()
            return .object(["answer": .string("Done"), "ts": .number(1_700_000_001_000)])
        }
        model.draft = "Unsent"
        model.stageSelection("Quote")
        await model.open(question: "Explain")
        #expect(fake.recordedCalls.map(\.method) == ["sessions.companion.state", "sessions.companion.ask"])
        #expect(model.turns.map(\.question) == ["Earlier?", "Explain"])
        #expect(model.turns.last?.answer == "Done")
        #expect(model.turns.last?.quotedSelection == "Quote")
        #expect(model.draft == "Unsent")
        #expect(!model.busy)
        let id = try #require(model.turns.last?.id)
        await model.retry(turnId: id)
        #expect(fake.recordedCalls.count == 2)
    }

    @Test("Side-chat failures remain retryable after refresh, and failed clear keeps history")
    func sideChatFailures() async {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake).companion
        fake.on("sessions.companion.ask") { _, _ in .object(["answer": .string(" ")]) }
        fake.on("sessions.companion.state") { _, _ in .object(["exchanges": .array([])]) }
        fake.on("sessions.companion.reset") { _, _ in .object(["ok": .bool(false)]) }
        await model.ask("Question")
        await model.loadHistory()
        #expect(model.turns.first?.isError == true)
        await model.clear()
        #expect(model.errorMessage != nil)
        #expect(model.turns.first?.question == "Question")
        let longDraft = String(repeating: "👍", count: 201)
        await model.open(question: longDraft)
        #expect(model.draft == longDraft)
        #expect(!model.canSendDraft)
    }

    @Test("GitHub publication sends the selected account and a bound confirmation only after explicit review")
    func personalPublication() async throws {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        let generation = UUID().uuidString
        let requestID = UUID().uuidString
        let digest = String(repeating: "a", count: 64)
        let account = JSONValue.object(["accountId": .number(42), "login": .string("otto")])
        fake.on("sessions.github.options") { _, _ in
            .object([
                "personal": .object(["state": .string("connected"), "generation": .string(generation), "account": account]),
                "shared": .object(["source": .string("system-configured"), "accountId": .number(24), "login": .string("wren")])
            ])
        }
        let result = JSONValue.object(["status": .string("needs_confirmation"), "requestId": .string(requestID)])
        fake.on("sessions.github.publish") { params, _ in
            #expect(params["selection"]?["source"]?.string == "personal")
            #expect(params["selection"]?["generation"]?.string == generation)
            #expect(params["selection"]?["account"] == account)
            return result
        }
        fake.on("sessions.github.status") { _, _ in
            .object(["result": result, "confirmation": .object([
                "generation": .string(generation), "account": account, "requestDigest": .string(digest),
                "repository": .string("wren/demo"), "pushRepository": .string("otto/demo"),
                "branch": .string("notes"), "baseBranch": .string("main")
            ])])
        }
        fake.on("sessions.github.confirm") { params, _ in
            #expect(params["requestId"]?.string == requestID)
            #expect(params["requestDigest"]?.string == digest)
            #expect(params["account"] == account)
            return .object(["status": .string("published"), "url": .string("https://example.com/demo/pull/1")])
        }
        await model.loadCurrentTab()
        #expect(model.publishers.map(\.id) == ["shared", "personal"])
        model.publisherID = "personal"
        await model.publishPR()
        let confirmation = try #require(model.pendingGitHubConfirmation)
        #expect(confirmation.pushRepository == "otto/demo")
        #expect(model.prUrl == nil && model.noticeMessage == nil)
        #expect(fake.recordedCalls.last?.method == "sessions.github.status")
        await model.confirmGitHubPublish(confirmation)
        #expect(model.prUrl == "https://example.com/demo/pull/1")
        #expect(model.pendingGitHubConfirmation == nil && model.pendingPublicationID == nil)
        await model.confirmGitHubPublish(confirmation)
        #expect(fake.recordedCalls.filter { $0.method == "sessions.github.confirm" }.count == 1)
    }

    @Test("A dispatched push is not evidence of a published PR and retries reuse the same request key")
    func failedPublication() async {
        let fake = FakeOpenClawNativeClient()
        let model = workspace(fake)
        fake.on("sessions.github.options") { _, _ in
            .object(["shared": .object(["source": .string("system-detected"), "accountId": .number(24), "login": .string("wren")])])
        }
        await model.loadCurrentTab()
        fake.on("sessions.github.publish") { _, _ in throw RPCError(code: -32000, message: "No response", data: nil) }
        await model.publishPR()
        let key = fake.recordedCalls.last?.params["idempotencyKey"]?.string
        #expect(key != nil)
        fake.on("sessions.github.publish") { params, _ in
            #expect(params["idempotencyKey"]?.string == key)
            #expect(params["selection"]?["expected"]?["login"]?.string == "wren")
            return .object(["status": .string("failed"), "message": .string("GitHub rejected the request."),
                            "nextAction": .string("Check repository access."),
                            "effect": .object(["kind": .string("push"), "url": .string("https://example.com/branch")])])
        }
        await model.publishPR()
        #expect(model.prUrl == nil)
        #expect(model.noticeMessage == nil)
        #expect(model.errorMessage == "GitHub rejected the request. Check repository access.")
    }
}
