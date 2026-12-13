import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite("Queued message · Send in a Thread", .serialized)
struct QueueThreadTests {
    private var photo: DraftAttachment {
        DraftAttachment(id: "photo", kind: .image, name: "garden.png", localFile: "photo/garden.png", byteSize: 3,
                        pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.png",
                        upload: .uploaded(path: "/up/garden.png", folder: "/up"))
    }

    private func buttons(in view: UIView) -> [UIButton] {
        var result = (view as? UIButton).map { [$0] } ?? []
        result += view.subviews.flatMap { buttons(in: $0) }
        return result
    }

    @Test func gatewayRowsComeFirstAndOnlyOfferSupportedActions() throws {
        let card = ChatQueueCard()
        let remote = QueuedMessage(id: "admission", text: "Already accepted")
        let local = QueuedMessage(id: "local", text: "Waiting here")
        card.canSendInThread = { _ in true }
        card.canEdit = { _ in true }
        card.canSendNow = { $0.id == local.id }
        card.canDelete = { $0.id == local.id }
        card.update([local], parked: false, running: true, server: [remote])
        #expect(card.items == [remote, local])
        #expect(card.rowMenu(remote, sending: false).children.isEmpty)
        #expect(buttons(in: card).filter { $0.accessibilityIdentifier == "queue.more" }.count == 1)
        #expect(buttons(in: card).filter { $0.accessibilityIdentifier == "queue.sendnow" }.count == 1)
        #expect(card.rowMenu(local, sending: false).children.map(\.title)
            == ["Send in a Thread", "Send Now", "Stop and Send", "Edit", "Delete"])

        // The gateway can change the available actions without changing this input's text or identity.
        card.canSendNow = { _ in true }
        card.canDelete = { _ in true }
        #expect(card.update([local], parked: false, running: true, server: [remote]))
        #expect(card.rowMenu(remote, sending: false).children.map(\.title) == ["Send Now", "Delete"])
        card.update([local], parked: false, running: false, server: [remote], serverHeld: true)
        #expect(card.rowMenu(remote, sending: false).children.map(\.title) == ["Delete"])
        #expect(!card.rowMenu(local, sending: false).children.contains { $0.title == "Send Now" })
        let resume = try #require(buttons(in: card).first { $0.accessibilityIdentifier == "queue.resume" })
        var resumed = 0
        card.onResume = { resumed += 1 }
        #expect(!resume.isHidden)
        resume.sendActions(for: .primaryActionTriggered)
        #expect(resumed == 1)
        card.update([], parked: false, running: false, serverHeld: true)
        #expect(resume.isHidden, "internal work alone should not show an empty queue or a Resume button")
        card.update([], parked: false, running: false)
        #expect(resume.isHidden)
    }

    @Test func emptyReturnNeverStopsTheRunningReply() async throws {
        let (h, s) = try await busy()
        let screen = ChatViewController(session: s)
        screen.loadViewIfNeeded()
        let emptyReturn = try #require(screen.composer.onHardwareReturnEmpty)
        emptyReturn()
        #expect(s.isRunning)
        #expect(s.queuedMessages.map(\.id) == ["queued-photo"], "a photo cannot steer")
        h.client.onCall { method, _ in method == "session.redirect" ? ["status": "redirected"] : [:] }
        s.queuedMessages = [QueuedMessage(id: "text", text: "Leave the trees in place")]
        emptyReturn()
        #expect(await waitUntil { s.queuedMessages.isEmpty })
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(h.client.calls("session.interrupt").isEmpty)
        #expect(s.isRunning)
    }

    @Test func visibilityAndOrder() throws {
        let card = ChatQueueCard()
        card.canSendInThread = { _ in true }
        card.canSendNow = { SteerRule.steerable($0) }
        for item in [QueuedMessage(id: "text", text: "A separate question"),
                     QueuedMessage(id: "photo", text: "Identify this flower", attachments: [photo])] {
            card.update([item], parked: false, running: true)
            let presenters = buttons(in: card).filter { ["queue.words", "queue.more"].contains($0.accessibilityIdentifier ?? "") }
            #expect(presenters.count == 2)
            #expect(presenters.allSatisfy { $0.preferredMenuElementOrder == .fixed }, "UIKit must not reverse the bottom-anchored menu")
            let menu = card.rowMenu(item, sending: false)
            let first = try #require(menu.children.first as? UIAction)
            #expect(first.title == "Send in a Thread")
            #expect(first.subtitle == nil)
            #expect(first.accessibilityHint == "Starts a new thread with this message")
            #expect(first.accessibilityIdentifier == "queue.thread")
            #expect(!card.rowMenu(item, sending: true).children.contains { $0.title == "Send in a Thread" })
            card.update([item], parked: false, running: false)
            #expect(!card.rowMenu(item, sending: false).children.contains { $0.title == "Send in a Thread" })
            card.update([item], parked: false, running: true, editing: "another")
            #expect(!card.rowMenu(item, sending: false).children.contains { $0.title == "Send in a Thread" })
        }
        let item = QueuedMessage(id: "text", text: "Hello")
        card.canSendInThread = { _ in false }
        card.update([item], parked: false, running: true)
        #expect(!card.rowMenu(item, sending: false).children.contains { $0.title == "Send in a Thread" })
    }

    @Test func excludedItems() {
        for item in [QueuedMessage(id: "slash", text: "  /help"),
                     QueuedMessage(id: "skill", text: "Expanded skill", display: "/review"),
                     QueuedMessage(id: "goal", text: "Internal continuation", hidden: true, display: "/goal resume")] {
            #expect(!QueueThreadRule.allows(item))
        }
        #expect(QueueThreadRule.allows(QueuedMessage(id: "photo", text: "", attachments: [photo])))
        #expect(QueueThreadRule.allows(QueuedMessage(id: "memo", text: "A note", attachments: [photo],
            memo: MemoFile(path: "/demo/note.m4a", seconds: 2, peaks: [], mime: "audio/x-m4a"))))
    }

    @Test func voiceChatRecordsCannotBeThreaded() throws {
        var turns: [VoiceChatRecord.Turn] = []
        VoiceChatRecord.add(LiveTranscriptFragment(speaker: .user, text: "Check the garden", startMs: 0, endMs: 500), to: &turns)
        let text = try #require(VoiceChatRecord.message(turns, seconds: 2, foldedTags: [], includeExplicitMarker: true))
        let item = QueuedMessage(id: "record", text: text)
        #expect(!QueueThreadRule.allows(item))
        let card = ChatQueueCard()
        card.canSendInThread = { _ in true }
        card.update([item], parked: false, running: true)
        #expect(!card.rowMenu(item, sending: false).children.contains { $0.title == "Send in a Thread" })
    }

    private func busy() async throws -> (ChatHarness, LiveChatSession) {
        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        #expect(await h.open())
        h.client.onCall { method, _ in method == "prompt.submit" ? ["status": "streaming"] : [:] }
        s.send("Prepare the garden plan")
        await h.emit([h.event("message.start"), h.event("message.delta", ["text": "Checking the plan…"])])
        s.queuedMessages.append(QueuedMessage(id: "queued-photo", text: "Identify this flower", attachments: [photo]))
        return (h, s)
    }

    @Test func successfulTransferPreservesPayloadAndDoesNotStopMain() async throws {
        let (h, s) = try await busy()
        let item = try #require(s.queuedMessages.first)
        var received: QueuedMessage?
        let moved = await s.moveQueuedToThread(item.id) { payload in
            received = payload
            #expect(s.queuedMessages == [item], "source survives until acceptance")
            #expect(s.isQueuedSending(item.id))
            s.discardQueued(item.id)
            s.sendQueuedNow(item.id)
            #expect(s.removeQueued(item.id) == nil)
            #expect(!s.canEditQueued(item.id))
            return true
        }
        #expect(moved)
        #expect(received == item)
        #expect(s.queuedMessages.isEmpty)
        #expect(s.isRunning)
        #expect(h.client.calls("session.interrupt").isEmpty)
        #expect(!s.isQueuedSending(item.id))
    }

    @Test func failureKeepsTheWholeItemEvenWhenTheMainReplyEnds() async throws {
        let (h, s) = try await busy()
        let item = try #require(s.queuedMessages.first)
        let moved = await s.moveQueuedToThread(item.id) { _ in
            await h.emit([h.event("message.complete", ["text": "Plan ready", "status": "complete"]),
                          h.event("session.info", ["running": false])])
            s.drainQueueHead()
            #expect(s.queuedMessages == [item])
            return false
        }
        #expect(!moved)
        #expect(s.queuedMessages == [item])
        #expect(s.isQueueParked)
        #expect(!s.isQueuedSending(item.id))
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func controllerUsesComposerAnchorAndPassesRichPayload() async throws {
        let (_, s) = try await busy()
        let memo = MemoFile(path: "/demo/note.m4a", seconds: 2, peaks: [], mime: "audio/x-m4a")
        s.queuedMessages[0].memo = memo
        let item = try #require(s.queuedMessages.first)
        let host = QueueThreadHost()
        let screen = ChatViewController(session: s)
        screen.threadsHost = host
        let anchor = ThreadRules.composerAnchor(in: s.messages, running: s.isRunning)
        await screen.sendQueuedInThread(item.id)
        #expect(host.received == item)
        #expect(host.anchor?.id == anchor?.id)
        #expect(host.received?.attachments == [photo])
        #expect(host.received?.memo == memo)
        #expect(s.queuedMessages.isEmpty)
    }

    @Test func controllerFailureDoesNotRemoveTheRow() async throws {
        let (_, s) = try await busy()
        let host = QueueThreadHost()
        host.accepted = false
        let screen = ChatViewController(session: s)
        screen.threadsHost = host
        let item = try #require(s.queuedMessages.first)
        await screen.sendQueuedInThread(item.id)
        #expect(host.received == item)
        #expect(s.queuedMessages == [item])
    }

    @Test func duplicateTransferCannotStartASecondThread() async throws {
        let (_, s) = try await busy()
        var calls = 0
        let moved = await s.moveQueuedToThread("queued-photo") { _ in
            calls += 1
            let duplicate = await s.moveQueuedToThread("queued-photo") { _ in calls += 1; return true }
            #expect(!duplicate)
            return true
        }
        #expect(moved)
        #expect(calls == 1)
    }
}
