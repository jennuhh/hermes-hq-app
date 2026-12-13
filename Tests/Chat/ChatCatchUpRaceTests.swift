import Foundation
import Testing
@testable import HermesHQNative

@Suite("Chat open and turn handoff races")
@MainActor
struct ChatCatchUpRaceTests {
    private func cold(_ h: ChatHarness) {
        let page = Hydration.fold([["role": "user", "row_id": 1, "content": "cached"]])
        h.cache.save(page.messages, meta: page.meta, account: h.client.account.id, profile: h.profile, storedId: h.stored)
        h.cache.flush()
        h.cache.trimMemory()
    }

    @Test func coldPaintIsDeferredAndSharedThenWarmPaintIsImmediate() async throws {
        let h = try ChatHarness()
        cold(h)
        let first = h.make(), second = h.make()
        #expect(first.messages.isEmpty)
        #expect(await waitUntil { first.messages.count == 1 && second.messages.count == 1 })
        #expect(h.make().messages.first?.plainText == "cached")
    }

    @Test func evenAnEmptyNetworkPageSupersedesDisk() async throws {
        let h = try ChatHarness()
        cold(h)
        let s = h.make()
        let page = HistoryPage(sessionId: h.stored, profile: h.profile, rows: [], pagination: nil,
                               requestedLimit: 24, requestedOffset: 0, order: "latest")
        s.applyFirstPage(page, Hydration.fold([]))
        let key = try #require(s.cacheKey)
        await withCheckedContinuation { done in h.cache.warm(key) { done.resume() } }
        #expect(s.messages.isEmpty)
    }

    @Test func deletedChatReturnsDraftInsteadOfStartingATurn() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        #expect(await h.open())
        var returned: String?
        s.onDraftReturned = { text, _ in returned = text }
        s.chatGone = true
        s.send("keep this draft", display: nil)
        #expect(returned == "keep this draft")
        #expect(s.queuedMessages.isEmpty)
    }

    @Test func confirmedStopReleasesOnceAndLateFramesCannotEndReplacement() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        #expect(await h.open())
        let rid = try #require(s.runtimeSessionId)
        h.client.onCall { method, params in
            if method == "session.active_list" { return ["sessions": [["id": .string(rid), "running": false]]] }
            if method == "prompt.submit" { return ["status": "streaming", "user_row_id": params["text"] == "one" ? 10 : 20] }
            return ["status": "interrupted"]
        }
        s.send("one")
        #expect(await waitUntil { h.lastUser?.rowId == 10 })
        s.stop()
        s.send("two")
        #expect(h.notices.contains("Waiting for stop"))
        #expect(await waitUntil { h.lastUser?.rowId == 20 })
        let late = h.event("message.complete", ["status": "interrupted", "persisted_turn": ["user_row_id": 10]], seq: 70)
        await h.emit([late, late, h.event("message.start", seq: 71), h.event("session.info", ["running": false], seq: 69)])
        await h.emit([h.event("message.complete", ["text": "stale"], seq: 72),
                      h.event("session.info", ["running": false], seq: 73),
                      h.event("session.info", ["running": false], seq: 74)])
        #expect(s.turn.busy)
        #expect(!s.messages.contains { $0.plainText == "stale" })
        #expect(h.client.calls("prompt.submit").count == 2)
        h.setPage("24", rows: [["role": "user", "content": "two", "row_id": 20],
                               ["role": "assistant", "content": "verified", "row_id": 21]])
        #expect(await waitUntil { s.idleProbe == nil })
        await h.emit([h.event("message.complete", ["text": "unverified"], seq: 75)])
        #expect(await waitUntil { !s.turn.busy && s.messages.last?.plainText == "verified" })
    }

    @Test func missingIdleUsesOneProbeAndDuplicateIdleDoesNotRedrain() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        s.queueDrainFallback = .seconds(20)
        #expect(await h.open())
        let rid = try #require(s.runtimeSessionId)
        h.client.onCall { method, _ in
            if method == "session.active_list" { return ["sessions": [["id": .string(rid), "status": "idle"]]] }
            return ["status": "streaming"]
        }
        s.send("one")
        await h.emit([h.event("message.start", seq: 40)])
        s.redirectUnsupported = true
        s.send("two")
        s.send("three")
        #expect(h.notices.contains("Queued"))
        let end = h.event("message.complete", ["text": "done"], seq: 41)
        await h.emit([end, end])
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        let idle = h.event("session.info", ["running": false], seq: 42)
        await h.emit([idle, idle, end])
        await h.emit([h.event("message.start", seq: 43),
                      h.event("message.complete", ["text": "done"], seq: 44),
                      h.event("session.info", ["running": false], seq: 45),
                      h.event("session.info", ["running": false], seq: 46)])
        #expect(s.turn.busy)
        #expect(h.client.calls("prompt.submit").count == 2)
        #expect(s.queuedMessages.map(\.text) == ["three"])
    }

    @Test func foreignPromptAndReplyMergeOnceAcrossDeviceHandoff() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        #expect(await h.open())
        let start = h.event("message.start", ["user_row_id": 20, "inflight": ["user": "from Mac"]], seq: 50)
        let end: JSONValue = ["text": "reply", "persisted_turn": ["user_row_id": 20, "final_assistant_row_id": 21]]
        await h.emit([start, start])
        #expect(s.messages.map(\.plainText) == ["from Mac"])
        h.setPage("24", rows: [["role": "user", "content": "from Mac", "row_id": 20],
                               ["role": "assistant", "content": "reply", "row_id": 21]])
        await h.emit([h.event("message.complete", end, seq: 51)])
        s.send("from phone")
        await h.emit([h.event("message.start", seq: 52), h.event("message.complete", end, seq: 53)])
        #expect(s.turn.busy)
        #expect(s.messages.map(\.plainText) == ["from Mac", "reply", "from phone"])
    }

    @Test func scopedForeignFinalOnlyFetchesOneUnseenGap() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        #expect(await h.open())
        h.setPage("24", rows: [["role": "user", "content": "Mac", "row_id": 10],
                               ["role": "assistant", "content": "saved", "row_id": 11]])
        func reads() -> Int { h.client.restLog.filter { $0.path.hasSuffix("/messages") }.count }
        let before = reads()
        let hint = h.event("message.complete", ["session_key": .string(h.stored), "row_id": 11,
                                                "text": "untrusted"], sid: "other-runtime")
        await h.emit([hint, hint])
        #expect(await waitUntil { s.messages.last?.plainText == "saved" })
        await h.emit([hint, h.event("message.complete", ["session_key": .string(h.stored), "row_id": 9], sid: "other-runtime")])
        #expect(reads() == before + 1)
        #expect(s.changedPassTask == nil)
    }

    @Test func oldGenerationWithFreshSequenceCannotSettleLiveTurn() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        #expect(await h.open())
        let rid = try #require(s.runtimeSessionId)
        s.send("current")
        s.receive(GatewayEvent(type: "message.start", sessionId: rid, seq: 50, payload: [:], generation: 9))
        s.receive(GatewayEvent(type: "message.complete", sessionId: rid, seq: 51, payload: ["text": "old"], generation: 8))
        s.receive(GatewayEvent(type: "session.info", sessionId: rid, seq: 52, payload: ["running": false], generation: 8))
        #expect(s.turn.busy)
        #expect(!s.messages.contains { $0.plainText == "old" })
    }

    @Test func targetedChangeSkipsOtherChatsAndDoesNotRetryStaleVersions() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        #expect(await h.open())
        let before = h.client.restLog.count
        func change(_ id: String, _ version: Int) -> JSONValue {
            h.event("sessions.changed", ["changes": [["profile": "default", "seq": .number(Double(version)),
                                                      "session_ids": [.string(id)]]]])
        }
        await h.emit([change("another", 1)])
        #expect(h.client.restLog.count == before)
        h.pages.map.withLock { $0.removeAll() }
        await h.emit([change(h.stored, 3), change(h.stored, 3), change(h.stored, 2)])
        #expect(await waitUntil { s.tailReadFailures > 0 })
        let failed = h.client.restLog.count
        await h.emit([change(h.stored, 3), change(h.stored, 4), change(h.stored, 5)])
        #expect(h.client.restLog.count == failed)
        #expect(s.changeCursor == nil)
        h.setPage("24", rows: [["role": "user", "content": "recovered", "row_id": 20]])
        #expect(await waitUntil { s.changeCursor?.version == 5 && s.messages.last?.plainText == "recovered" })
    }

    @Test func supersededSeedAndProbeCannotAcknowledgeAnOutstandingChange() async throws {
        let h = try ChatHarness()
        let rows: [JSONValue] = [["role": "user", "content": "original", "row_id": 1]]
        h.setPage("24", rows: rows)
        h.setPage("1", rows: rows)
        let s = h.make()
        #expect(await h.open())
        let page = HistoryPage(sessionId: h.stored, profile: h.profile, rows: rows, pagination: nil,
                               requestedLimit: 24, requestedOffset: 0, order: "latest")
        s.lastSyncAt = nil
        s.lastSyncIds = s.messages.map(\.id)
        s.observedChange = (h.stored, 7)
        s.retryOutstandingGap()
        let applied = s.tailReadApplied
        let seed: LiveChatSession.TailSeed = Task { (page, Hydration.fold(rows), false) }
        await s.refreshTail(force: false, isCurrent: { false }, seed: seed)
        var checks = 0
        await s.refreshTail(force: false, isCurrent: { checks += 1; return checks == 1 })
        #expect(s.lastSyncAt == nil)
        #expect(s.tailReadApplied == applied)
        #expect(s.changeCursor == nil)
        h.setPage("1", rows: [["role": "user", "content": "new", "row_id": 2]])
        h.setPage("24", rows: rows + [["role": "user", "content": "new", "row_id": 2]])
        #expect(await waitUntil { s.changeCursor?.version == 7 && s.messages.last?.rowId == 2 })
    }

    @Test func busyForeignGapSurvivesShortPageWithoutAnotherEvent() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let s = h.make()
        #expect(await h.open())
        s.turn.busy = true
        await h.emit([h.event("message.complete", ["session_key": .string(h.stored), "row_id": 25], sid: "other")])
        #expect(s.foreignRowHint?.row == 25)
        s.turn.busy = false
        let serial = s.tailReadApplied
        #expect(await waitUntil { s.tailReadApplied > serial })
        h.setPage("24", rows: [["role": "user", "content": "prompt", "row_id": 24],
                               ["role": "assistant", "content": "caught up", "row_id": 25]])
        #expect(await waitUntil { s.messages.last?.rowId == 25 && s.foreignRowHint == nil })
    }
}
