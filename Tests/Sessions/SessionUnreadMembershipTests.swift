import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) struct SessionUnreadMembershipTests {
    nonisolated static func row(_ id: String, unread: Bool = false) -> JSONValue {
        ["id": .string(id), "profile": "ivy", "source": "desktop", "title": .string("Chat \(id)"),
         "last_active": 100, "message_count": 2, "unread": .bool(unread), "last_read_at": .number(unread ? 0 : 200)]
    }

    private func make(_ client: BotsFakeGatewayClient) -> SessionStore {
        var timing = SessionStoreTiming.fast
        timing.readsLatest = false
        timing.readsUnreadMembership = true
        return SessionStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: timing)
    }

    nonisolated static func handler(capable: Bool = true, unread: [JSONValue]) -> BotsFakeGatewayClient.RESTHandler {
        { method, path, query, _ in
            if path.hasSuffix("/status") { return try JSONValue.object(["sessionUnread": .bool(capable)]).encoded() }
            if path.hasSuffix("/sessions/unread") {
                let offset = Int(query.first { $0.name == "offset" }?.value ?? "0") ?? 0
                return try JSONValue.object(["count": .number(Double(unread.count)), "sessions": .array(Array(unread.dropFirst(offset).prefix(200))),
                                             "has_more": .bool(offset + 200 < unread.count)]).encoded()
            }
            if method == "PATCH" { return try JSONValue.object(["ok": true]).encoded() }
            return try JSONValue.object(["recents": ["sessions": .array((0..<50).map { row("recent-\($0)") })],
                                         "cron": ["sessions": []], "messaging": ["sessions": []]]).encoded()
        }
    }

    @Test func launchCountsOldUnreadAndNewListBeforeDeepPage() async throws {
        let client = BotsFakeGatewayClient()
        client.onREST(Self.handler(unread: [Self.row("old", unread: true)]))
        let store = make(client)
        defer { store.stop() }
        #expect(await BotsTest.waitUntil { store.unreadCount == 1 })
        #expect(store.recents.count == 50 && store.sessions.count == 51)
        #expect(store.chipCounts[.new] == 1)
        #expect(SessionList.unreadCount(store.sessions) == 1, "tab and Mac sidebar share this pool")
        store.setStatusChip(.new)
        #expect(store.listGroups().flatMap(\.sessions).contains { $0.id == "old" })
    }

    @Test func readDecrementsImmediatelyAndStaleMembershipCannotResurrectIt() async throws {
        let client = BotsFakeGatewayClient()
        client.onREST(Self.handler(unread: [Self.row("old", unread: true)]))
        let store = make(client)
        defer { store.stop() }
        #expect(await BotsTest.waitUntil { store.unreadCount == 1 })
        let session = try #require(store.sessions.first { $0.id == "old" })
        store.markOpened(session)
        #expect(store.unreadCount == 0)
        #expect(store.chipCounts[.new, default: 0] == 0)
        #expect(await BotsTest.waitUntil { client.restCalls.contains { $0.method == "PATCH" } })
        client.onREST(Self.handler(unread: []))
        await store.refresh()
        #expect(store.unreadCount == 0)
        #expect(!store.sessions.contains { $0.id == "old" })
    }

    @Test func anInFlightUnreadResponseCannotUndoAnOptimisticRead() async throws {
        let client = BotsFakeGatewayClient()
        client.onREST(Self.handler(unread: [Self.row("old", unread: true)]))
        let store = make(client)
        defer { store.stop() }
        #expect(await BotsTest.waitUntil { store.unreadCount == 1 && !store.isRefreshing })
        let gate = Gate()
        let handler = Self.handler(unread: [Self.row("old", unread: true)])
        client.onREST { method, path, query, body in
            if path.hasSuffix("/sessions/unread") { await gate.wait() }
            return try await handler(method, path, query, body)
        }
        let readsBefore = client.restCalls.filter { $0.path.hasSuffix("/sessions/unread") }.count
        let refresh = Task { await store.refreshUnreadMembership() }
        #expect(await BotsTest.waitUntil { client.restCalls.filter { $0.path.hasSuffix("/sessions/unread") }.count > readsBefore })
        store.markOpened(try #require(store.sessions.first { $0.id == "old" }))
        #expect(store.unreadCount == 0)
        await gate.release()
        await refresh.value
        #expect(store.unreadCount == 0)
    }

    private actor Gate {
        private var open = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if open { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func release() { open = true; waiting.forEach { $0.resume() }; waiting = [] }
    }

    @Test func olderAddOnKeepsPageOnlyBehavior() async {
        let client = BotsFakeGatewayClient()
        client.onREST(Self.handler(capable: false, unread: [Self.row("old", unread: true)]))
        let store = make(client)
        defer { store.stop() }
        #expect(await BotsTest.waitUntil { store.loadState == .ready && !store.isRefreshing })
        #expect(store.unreadCount == 0 && store.sessions.count == 50)
        #expect(!client.restCalls.contains { $0.path.hasSuffix("/sessions/unread") })
    }

    @Test func membershipBeyondTwoHundredIsNotTruncated() async {
        let client = BotsFakeGatewayClient()
        client.onREST(Self.handler(unread: (0..<205).map { Self.row("old-\($0)", unread: true) }))
        let store = make(client)
        defer { store.stop() }
        #expect(await BotsTest.waitUntil { store.unreadCount == 205 })
        #expect(store.chipCounts[.new] == 205)
        #expect(client.restCalls.filter { $0.path.hasSuffix("/sessions/unread") }.count == 2)
    }
}
