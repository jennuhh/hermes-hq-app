import Foundation
import Testing
@testable import HermesHQNative

@MainActor
struct LiveChatSessionTerminalBoundaryTests {
    @Test func aScheduledPromptReadCannotReplaceANewerFinalBeforeItStarts() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [["role": "user", "content": "old", "row_id": 10],
                               ["role": "assistant", "content": "saved", "row_id": 11]])
        let s = h.make()
        s.turnEndReadDelay = .seconds(30)
        #expect(await h.open())
        let rid = try #require(s.runtimeSessionId)
        s.receive(GatewayEvent(type: "message.start", sessionId: rid, seq: 40, payload: [:], generation: nil))
        s.startRefresh(force: true)
        let applied = s.tailReadApplied
        s.receive(GatewayEvent(type: "message.complete", sessionId: rid, seq: 41,
                               payload: ["text": "new", "row_id": 13], generation: nil))
        await s.refreshTask?.value
        #expect(s.tailReadApplied == applied)
        #expect(s.messages.last?.plainText == "new")
        #expect(!s.turn.busy)
    }

    @Test func protectedLegacyEndMustMatchTheReplacementStream() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        s.turnEndReadDelay = .seconds(30)
        #expect(await h.open())
        h.client.onCall { _, _ in ["status": "streaming"] }
        s.send("first")
        await h.emit([h.event("message.start"), h.event("message.delta", ["text": "old"]),
                      h.event("session.info", ["running": false])])
        s.send("second")
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        await h.emit([h.event("message.start"), h.event("message.delta", ["text": "new"]),
                      h.event("message.complete", ["text": "old", "status": "complete"]),
                      h.event("session.info", ["running": false])])
        #expect(s.turn.busy)
        #expect(s.messages.last?.plainText == "new")
        await h.emit([h.event("message.delta", ["text": " answer"]),
                      h.event("message.complete", ["text": "new answer", "status": "complete"])])
        #expect(!s.turn.busy)
        #expect(s.messages.last?.plainText == "new answer")
    }

    @Test func cleanQueueBoundaryAcceptsLegacyEndsButNotAnOlderRow() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        s.turnEndReadDelay = .seconds(30)
        #expect(await h.open())
        h.client.onCall { _, _ in ["status": "streaming"] }
        s.redirectUnsupported = true
        s.send("first")
        await h.emit([h.event("message.start")])
        s.send("second")
        s.send("third")
        let old: JSONValue = ["text": "first reply", "row_id": 11]
        await h.emit([h.event("message.complete", old), h.event("session.info", ["running": false])])
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        await h.emit([h.event("message.start"), h.event("message.complete", old)])
        #expect(s.turn.busy)
        #expect(s.queuedMessages.map(\.text) == ["third"])
        await h.emit([h.event("message.complete", ["text": "second reply"]), h.event("session.info", ["running": false])])
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 3 })
        #expect(s.messages.contains { $0.plainText == "second reply" })
        #expect(s.queuedMessages.isEmpty)
    }
}
