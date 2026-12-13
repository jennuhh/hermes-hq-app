// [kanban-live] Live updates over the Kanban plugin's `/events` WebSocket: wire URL and frame parsing, cursor handoff,
// coalesced board refreshes, in-flight write protection (Audit 863), board switches, lifecycle teardown, reconnect and
// 404 polling fallback, ping timeouts, and live task sheet updates.

import Foundation
import Synchronization
import Testing
import UIKit
@testable import HermesHQNative

/// Scripted Kanban `/events` socket for deterministic unit tests.
private nonisolated final class FakeKanbanEventsSocket: KanbanEventsSocketing {
    private enum Action: Sendable {
        case message(String)
        case fail(closeCode: Int?, refusedStatus: Int?)
    }

    private let stream: AsyncStream<Action>
    private let continuation: AsyncStream<Action>.Continuation
    private let state = Mutex<(closed: Bool, closeCode: Int?, refusedStatus: Int?, pingOK: Bool, pings: Int)>((false, nil, nil, true, 0))

    init(pingOK: Bool = true, closeCode: Int? = nil, refusedStatus: Int? = nil) {
        let (stream, continuation) = AsyncStream<Action>.makeStream()
        self.stream = stream
        self.continuation = continuation
        state.withLock {
            $0.pingOK = pingOK
            $0.closeCode = closeCode
            $0.refusedStatus = refusedStatus
        }
    }

    func push(_ text: String) {
        continuation.yield(.message(text))
    }

    func fail(closeCode: Int? = nil, refusedStatus: Int? = nil) {
        continuation.yield(.fail(closeCode: closeCode, refusedStatus: refusedStatus))
    }

    func setPingOK(_ ok: Bool) { state.withLock { $0.pingOK = ok } }
    var isClosed: Bool { state.withLock { $0.closed } }
    var pingCount: Int { state.withLock { $0.pings } }
    var closeCode: Int? { state.withLock { $0.closeCode } }
    var refusedStatus: Int? { state.withLock { $0.refusedStatus } }

    func receive() async throws -> String {
        for await action in stream {
            switch action {
            case .message(let text):
                return text
            case .fail(let code, let status):
                state.withLock {
                    if let code { $0.closeCode = code }
                    if let status { $0.refusedStatus = status }
                }
                throw URLError(.networkConnectionLost)
            }
        }
        throw URLError(.cancelled)
    }

    func ping(timeout: Duration) async -> Bool {
        state.withLock { s in
            s.pings += 1
            return !s.closed && s.refusedStatus == nil && s.pingOK
        }
    }

    func close() {
        state.withLock { $0.closed = true }
        continuation.finish()
    }
}

/// Minimal `PagesServices` stand-in for testing `KanbanTaskModel` live updates.
@MainActor
private final class FakeKanbanTaskServices: PagesServices {
    let account: GatewayAccount?
    let gateway: (any GatewayClient)?
    let bots: [Bot] = []
    let readOnlyGateway = false
    var onSignOutPages: (() -> Void)?

    init(client: PagesFakeClient) {
        self.account = client.account
        self.gateway = client
    }

    func chat(for session: SessionSummary) -> ChatSessionModel {
        UnavailableChat(title: "Chat", profile: "default", head: nil)
    }
}

struct KanbanEventsWireTests {
    @Test func socketURLBuildsWebSocketAddressWithPrefixAndTicketLast() throws {
        let https = try #require(URL(string: "https://user:pass@example.com:8443/hermes/#frag"))
        let query = KanbanEventsWire.query(board: "release-2-4", since: 42) + [
            URLQueryItem(name: "ticket", value: "stale"),
            URLQueryItem(name: "token", value: "secret"),
        ]
        let url = try #require(KanbanEventsWire.socketURL(base: https, query: query, ticket: "fresh-ticket"))
        #expect(url.absoluteString == "wss://example.com:8443/hermes/api/plugins/kanban/events?board=release-2-4&since=42&ticket=fresh-ticket")

        let http = try #require(URL(string: "http://127.0.0.1:9119/"))
        let currentURL = try #require(KanbanEventsWire.socketURL(base: http, query: KanbanEventsWire.query(board: "", since: nil), ticket: "t1"))
        #expect(currentURL.absoluteString == "ws://127.0.0.1:9119/api/plugins/kanban/events?ticket=t1")

        let badScheme = try #require(URL(string: "ftp://example.com"))
        #expect(KanbanEventsWire.socketURL(base: badScheme, query: [], ticket: "t1") == nil)
        #expect(KanbanEventsWire.socketURL(base: http, query: [], ticket: "") == nil)
    }

    @Test func parsesEventFramesAndClassifiesBoardCountChanges() throws {
        let text = #"{"events":[{"id":43,"task_id":"t_1","run_id":7,"kind":"status","created_at":1791636400},{"id":44,"task_id":"t_1","kind":"heartbeat"}],"cursor":44}"#
        let frame = try #require(KanbanEventsWire.parse(text))
        #expect(frame.cursor == 44)
        #expect(frame.events.count == 2)
        #expect(frame.events[0].taskId == "t_1")
        #expect(frame.events[0].runId == "7")
        #expect(frame.events[0].changesBoardCounts)
        #expect(!frame.events[1].changesBoardCounts)

        // Missing explicit cursor falls back to the max event id.
        let inferred = try #require(KanbanEventsWire.parse(#"{"events":[{"id":9,"task_id":"t_2","kind":"commented"}]}"#))
        #expect(inferred.cursor == 9)
        #expect(!inferred.events[0].changesBoardCounts)

        // Non-object or unrelated JSON returns nil.
        #expect(KanbanEventsWire.parse("[]") == nil)
        #expect(KanbanEventsWire.parse(#"{"ok":true}"#) == nil)
        #expect(KanbanEventsWire.parse("not json") == nil)
    }

    @Test func classifiesSocketEndings() {
        #expect(KanbanEventsWire.ending(code: nil, refused: 404) == .unsupported)
        #expect(KanbanEventsWire.ending(code: nil, refused: 403) == .unsupported)
        #expect(KanbanEventsWire.ending(code: nil, refused: 405) == .unsupported)
        #expect(KanbanEventsWire.ending(code: nil, refused: 501) == .unsupported)
        #expect(KanbanEventsWire.ending(code: 1008, refused: nil) == .policyViolation)
        #expect(KanbanEventsWire.ending(code: nil, refused: 502) == .retry)
        #expect(KanbanEventsWire.ending(code: 1006, refused: nil) == .retry)
        #expect(KanbanEventsWire.ending(code: nil, refused: nil) == .retry)
    }
}

@MainActor
struct KanbanLiveUpdatesTests {
    private nonisolated static let boardPath = "/api/plugins/kanban/board"
    private nonisolated static let boardsPath = "/api/plugins/kanban/boards"

    private nonisolated static func boardJSON(_ tasks: [(String, String, String)], eventId: Int) -> JSONValue {
        let columns = ["triage", "todo", "scheduled", "ready", "running", "blocked", "review", "done"].map { name -> JSONValue in
            .object(["name": .string(name), "tasks": .array(tasks.filter { $0.2 == name }.map {
                ["id": .string($0.0), "title": .string($0.1), "status": .string($0.2)]
            })])
        }
        return ["columns": .array(columns), "latest_event_id": .number(Double(eventId))]
    }

    private static func fastTiming() -> KanbanStoreTiming {
        var timing = KanbanStoreTiming()
        timing.poll = .seconds(3600)
        timing.pollWhenLive = .seconds(3600)
        timing.eventCoalesce = .milliseconds(40)
        timing.pingEvery = .zero
        timing.pingTimeout = .milliseconds(200)
        timing.retryBase = .milliseconds(40)
        timing.retryMax = .milliseconds(200)
        timing.retryDelay = .milliseconds(20)
        return timing
    }

    private nonisolated static func queryMap(_ items: [URLQueryItem]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func liveEventsStreamStartsAtBoardCursorAndRefreshesBoardAndBoardsLive() async throws {
        let state = Mutex<(status: String, eventId: Int)>(("ready", 41))
        let client = PagesFakeClient { request in
            switch request.path {
            case Self.boardPath:
                let current = state.withLock { $0 }
                return Self.boardJSON([("t_a", "Ship live board", current.status)], eventId: current.eventId)
            case Self.boardsPath:
                return ["boards": [["slug": "release-2-4", "total": 1, "is_current": true]], "current": "release-2-4"]
            default:
                return ["ok": true]
            }
        }
        let dials = Mutex<[(query: [String: String], socket: FakeKanbanEventsSocket)]>([])
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: Self.fastTiming()) { query in
            let socket = FakeKanbanEventsSocket()
            dials.withLock { $0.append((Self.queryMap(query), socket)) }
            return socket
        }
        let batches = Mutex<[KanbanStore.LiveBatch]>([])
        let obsId = store.addLiveObserver { batch in batches.withLock { $0.append(batch) } }
        defer { store.removeLiveObserver(obsId); store.stop() }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { store.eventsLive })
        let first = try #require(dials.withLock { $0.first })
        #expect(first.query["board"] == nil)
        #expect(first.query["since"] == "41")
        #expect(store.board?.task("t_a")?.status == "ready")

        let boardsReadsBefore = client.log.filter { $0.path == Self.boardsPath }.count
        // A bot claims the task and moves it to running.
        state.withLock { $0 = ("running", 42) }
        first.socket.push(#"{"events":[{"id":42,"task_id":"t_a","kind":"claimed"}],"cursor":42}"#)

        #expect(await waitUntil(timeout: .seconds(2)) { store.board?.task("t_a")?.status == "running" })
        #expect(await waitUntil(timeout: .seconds(2)) { client.log.filter { $0.path == Self.boardsPath }.count > boardsReadsBefore })
        #expect(batches.withLock { $0.last?.taskIds } == ["t_a"])

        // A heartbeat refreshes the board without hitting /boards again.
        let boardsAfterClaim = client.log.filter { $0.path == Self.boardsPath }.count
        let boardReadsBeforeHeartbeat = client.log.filter { $0.path == Self.boardPath }.count
        state.withLock { $0 = ("running", 43) }
        first.socket.push(#"{"events":[{"id":43,"task_id":"t_a","kind":"heartbeat"}],"cursor":43}"#)
        #expect(await waitUntil(timeout: .seconds(2)) { client.log.filter { $0.path == Self.boardPath }.count > boardReadsBeforeHeartbeat })
        try await Task.sleep(for: .milliseconds(80))
        #expect(client.log.filter { $0.path == Self.boardsPath }.count == boardsAfterClaim)
    }

    @Test func alreadyAppliedCursorSkipsRedundantBoardReadAndBurstsCoalesce() async throws {
        let state = Mutex<(status: String, eventId: Int)>(("todo", 10))
        let client = PagesFakeClient { request in
            if request.path == Self.boardPath {
                let current = state.withLock { $0 }
                return Self.boardJSON([("t_a", "Task A", current.status)], eventId: current.eventId)
            }
            return ["boards": [["slug": "default", "total": 1, "is_current": true]], "current": "default"]
        }
        let socketBox = Mutex<FakeKanbanEventsSocket?>(nil)
        var timing = Self.fastTiming()
        timing.eventCoalesce = .milliseconds(120)
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: timing) { _ in
            let s = FakeKanbanEventsSocket()
            socketBox.withLock { $0 = s }
            return s
        }
        defer { store.stop() }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { store.eventsLive })
        let socket = try #require(socketBox.withLock { $0 })
        let readsAfterOpen = client.log.filter { $0.path == Self.boardPath }.count

        // Event at or below latest_event_id=10 triggers no redundant GET /board.
        socket.push(#"{"events":[{"id":10,"task_id":"t_a","kind":"status"}],"cursor":10}"#)
        try await Task.sleep(for: .milliseconds(160))
        #expect(client.log.filter { $0.path == Self.boardPath }.count == readsAfterOpen)

        // Five rapid events coalesce into at most two reads (leading edge + one trailing), never five.
        state.withLock { $0 = ("done", 15) }
        for id in 11...15 {
            socket.push(#"{"events":[{"id":\#(id),"task_id":"t_a","kind":"heartbeat"}],"cursor":\#(id)}"#)
        }
        #expect(await waitUntil(timeout: .seconds(2)) { store.board?.task("t_a")?.status == "done" })
        try await Task.sleep(for: .milliseconds(200))
        let readsForBurst = client.log.filter { $0.path == Self.boardPath }.count - readsAfterOpen
        #expect(readsForBurst >= 1 && readsForBurst <= 2, "expected coalesced reads, got \(readsForBurst)")
    }

    @Test func inFlightOptimisticWriteIsNotOverwrittenByIncomingLiveEvent() async throws {
        let patchGate = AsyncStream<Void>.makeStream()
        let patchStarted = Mutex(false)
        let serverStatus = Mutex("todo")
        let serverEvent = Mutex(5)
        let client = PagesFakeClient { request in
            switch (request.method, request.path) {
            case ("GET", Self.boardPath):
                return Self.boardJSON([("t_a", "A", serverStatus.withLock { $0 })], eventId: serverEvent.withLock { $0 })
            case ("PATCH", "/api/plugins/kanban/tasks/t_a"):
                patchStarted.withLock { $0 = true }
                for await _ in patchGate.stream { break }
                serverStatus.withLock { $0 = "ready" }
                serverEvent.withLock { $0 = 7 }
                return ["task": ["id": "t_a", "title": "A", "status": "ready"]]
            default:
                return ["ok": true]
            }
        }
        let socketBox = Mutex<FakeKanbanEventsSocket?>(nil)
        let store = KanbanStore(api: KanbanAPI(client: client, nudger: KanbanNudger(client: client, delay: .seconds(60))),
                                account: client.account, directory: nil, timing: Self.fastTiming()) { _ in
            let s = FakeKanbanEventsSocket()
            socketBox.withLock { $0 = s }
            return s
        }
        defer { store.stop() }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { store.eventsLive })
        let socket = try #require(socketBox.withLock { $0 })
        let task = try #require(store.board?.task("t_a"))

        var acknowledged: Set<String> = []
        let observer = store.addLiveObserver { batch in
            if batch.kinds.contains("ack") { acknowledged.formUnion(batch.taskIds) }
        }
        defer { store.removeLiveObserver(observer) }
        let move = Task { await store.move(task, to: "ready") }
        #expect(await waitUntil(timeout: .seconds(2)) { patchStarted.withLock { $0 } })
        #expect(store.board?.task("t_a")?.status == "ready", "optimistically moved")
        let readsDuringWrite = client.log.filter { $0.path == Self.boardPath }.count

        // While PATCH is still in flight, another event arrives; board read must wait so optimistic state isn't clobbered.
        socket.push(#"{"events":[{"id":6,"task_id":"t_other","kind":"heartbeat"}],"cursor":6}"#)
        try await Task.sleep(for: .milliseconds(120))
        #expect(client.log.filter { $0.path == Self.boardPath }.count == readsDuringWrite)
        #expect(store.board?.task("t_a")?.status == "ready")

        #expect(acknowledged.isEmpty)
        patchGate.continuation.yield(())
        await move.value
        #expect(acknowledged == ["t_a"])
        #expect(await waitUntil(timeout: .seconds(2)) { client.log.filter { $0.path == Self.boardPath }.count > readsDuringWrite })
        #expect(store.board?.task("t_a")?.status == "ready")
    }

    @Test func boardSwitchClosesOldSocketAndDialsNewBoardWithItsCursor() async throws {
        let client = PagesFakeClient { request in
            switch request.path {
            case Self.boardsPath:
                return ["boards": [["slug": "release-2-4", "total": 1, "is_current": true], ["slug": "home", "total": 1]], "current": "release-2-4"]
            case Self.boardPath:
                if request.query["board"] == "home" {
                    return Self.boardJSON([("t_h", "Home task", "todo")], eventId: 99)
                }
                return Self.boardJSON([("t_r", "Release task", "todo")], eventId: 12)
            default:
                return ["ok": true]
            }
        }
        let dials = Mutex<[(query: [String: String], socket: FakeKanbanEventsSocket)]>([])
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: Self.fastTiming()) { query in
            let s = FakeKanbanEventsSocket()
            dials.withLock { $0.append((Self.queryMap(query), s)) }
            return s
        }
        UserDefaults.standard.removeObject(forKey: KanbanStore.slugKey(client.account))
        defer {
            UserDefaults.standard.removeObject(forKey: KanbanStore.slugKey(client.account))
            store.stop()
        }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { dials.withLock { $0.count } == 1 && store.eventsLive })
        let first = try #require(dials.withLock { $0.first })
        #expect(first.query["board"] == nil && first.query["since"] == "12")

        store.select(board: "home")
        #expect(first.socket.isClosed)
        #expect(await waitUntil(timeout: .seconds(2)) { dials.withLock { $0.count } == 2 && store.eventsLive })
        let second = dials.withLock { $0[1] }
        #expect(second.query["board"] == "home")
        #expect(second.query["since"] == "99")
    }

    @Test func unsupported404FallsBackToPollingUntilGatewayReady() async throws {
        let client = PagesFakeClient { request in
            request.path == Self.boardPath ? Self.boardJSON([("t_a", "A", "todo")], eventId: 3) : ["ok": true]
        }
        let dialCount = Mutex(0)
        let allowLive = Mutex(false)
        var timing = Self.fastTiming()
        timing.poll = .milliseconds(120)
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: timing) { _ in
            dialCount.withLock { $0 += 1 }
            if allowLive.withLock({ $0 }) { return FakeKanbanEventsSocket() }
            let refused = FakeKanbanEventsSocket(pingOK: false, refusedStatus: 404)
            refused.fail(refusedStatus: 404)
            return refused
        }
        defer { store.stop() }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { dialCount.withLock { $0 } == 1 })
        try await Task.sleep(for: .milliseconds(350))
        // Power saving triples the 120 ms poll period. Keep the no-spin window
        // and wait for the actual fallback read before reconnecting.
        #expect(await waitUntil(timeout: .seconds(2)) {
            client.log.filter { $0.path == Self.boardPath }.count >= 2
        }, "polling fallback stays active")
        #expect(dialCount.withLock { $0 } == 1, "does not spin on 404")
        #expect(!store.eventsLive)

        // Gateway reconnects (e.g. plugin updated): socket is tried again and goes live.
        allowLive.withLock { $0 = true }
        store.gatewayReady()
        #expect(await waitUntil(timeout: .seconds(2)) { store.eventsLive })
        #expect(dialCount.withLock { $0 } == 2)
    }

    @Test func dropReconnectsWithLastCursorAndHideClosesSocket() async throws {
        let client = PagesFakeClient { request in
            request.path == Self.boardPath ? Self.boardJSON([("t_a", "A", "todo")], eventId: 20) : ["ok": true]
        }
        let dials = Mutex<[(query: [String: String], socket: FakeKanbanEventsSocket)]>([])
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: Self.fastTiming()) { query in
            let s = FakeKanbanEventsSocket()
            dials.withLock { $0.append((Self.queryMap(query), s)) }
            return s
        }
        defer { store.stop() }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { store.eventsLive })
        let first = try #require(dials.withLock { $0.first })
        first.socket.push(#"{"events":[{"id":25,"task_id":"t_a","kind":"heartbeat"}],"cursor":25}"#)
        try await Task.sleep(for: .milliseconds(60))

        // Drop the socket: reconnects with since=25.
        first.socket.fail(closeCode: 1006)
        #expect(await waitUntil(timeout: .seconds(2)) { dials.withLock { $0.count } >= 2 && store.eventsLive })
        let second = dials.withLock { $0[1] }
        #expect(second.query["since"] == "25")

        // Backgrounding and hiding close the socket cleanly.
        store.appDidEnterBackground()
        #expect(second.socket.isClosed)
        #expect(!store.eventsLive)

        store.appDidBecomeActive()
        #expect(await waitUntil(timeout: .seconds(2)) { dials.withLock { $0.count } >= 3 && store.eventsLive })
        let third = dials.withLock { $0[2] }
        store.setVisible(false)
        #expect(third.socket.isClosed)
        #expect(!store.eventsLive)
    }

    @Test func pingTimeoutClosesHalfOpenSocketAndReconnects() async throws {
        let client = PagesFakeClient { request in
            request.path == Self.boardPath ? Self.boardJSON([("t_a", "A", "todo")], eventId: 5) : ["ok": true]
        }
        let dials = Mutex<[FakeKanbanEventsSocket]>([])
        var timing = Self.fastTiming()
        timing.pingEvery = .milliseconds(50)
        timing.pingTimeout = .milliseconds(50)
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: timing) { _ in
            let s = FakeKanbanEventsSocket()
            dials.withLock { $0.append(s) }
            return s
        }
        defer { store.stop() }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { store.eventsLive })
        let first = try #require(dials.withLock { $0.first })
        first.setPingOK(false)

        #expect(await waitUntil(timeout: .seconds(2)) { first.isClosed && dials.withLock { $0.count } >= 2 && store.eventsLive })
    }

    @Test func policyViolation1008RefreshesBoardsToFallBackFromDeletedBoard() async throws {
        let boardsAlive = Mutex(true)
        let client = PagesFakeClient { request in
            switch request.path {
            case Self.boardsPath:
                if boardsAlive.withLock({ $0 }) {
                    return ["boards": [["slug": "default", "total": 1, "is_current": true], ["slug": "home", "total": 1]], "current": "default"]
                }
                return ["boards": [["slug": "default", "total": 1, "is_current": true]], "current": "default"]
            case Self.boardPath:
                return Self.boardJSON([("t_a", "A", "todo")], eventId: 4)
            default:
                return ["ok": true]
            }
        }
        let dials = Mutex<[(query: [String: String], socket: FakeKanbanEventsSocket)]>([])
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: Self.fastTiming()) { query in
            let s = FakeKanbanEventsSocket()
            dials.withLock { $0.append((Self.queryMap(query), s)) }
            return s
        }
        UserDefaults.standard.removeObject(forKey: KanbanStore.slugKey(client.account))
        defer {
            UserDefaults.standard.removeObject(forKey: KanbanStore.slugKey(client.account))
            store.stop()
        }

        await store.readBoards()
        store.select(board: "home")
        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { dials.withLock { $0.last?.query["board"] } == "home" && store.eventsLive })
        let homeSocket = try #require(dials.withLock { $0.last?.socket })

        boardsAlive.withLock { $0 = false }
        homeSocket.fail(closeCode: 1008)
        #expect(await waitUntil(timeout: .seconds(2)) { store.slug.isEmpty && dials.withLock { $0.last?.query["board"] } == nil && store.eventsLive })
    }

    @Test func taskModelReloadsLiveForMatchingAndLinkedTaskEventsOnly() async throws {
        let taskStatus = Mutex("ready")
        let client = PagesFakeClient { request in
            switch request.path {
            case Self.boardPath:
                return Self.boardJSON([("t_a", "A", taskStatus.withLock { $0 })], eventId: 1)
            case "/api/plugins/kanban/tasks/t_a":
                return [
                    "task": ["id": "t_a", "title": "A", "status": .string(taskStatus.withLock { $0 })],
                    "comments": [], "events": [], "runs": [],
                    "links": ["parents": ["t_parent"], "children": []],
                    "link_tasks": [["id": "t_parent", "title": "Parent", "status": "running"]],
                ]
            case "/api/plugins/kanban/tasks/t_a/log":
                return ["exists": false, "content": ""]
            default:
                return ["ok": true]
            }
        }
        let socketBox = Mutex<FakeKanbanEventsSocket?>(nil)
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil, timing: Self.fastTiming()) { _ in
            let s = FakeKanbanEventsSocket()
            socketBox.withLock { $0 = s }
            return s
        }
        let services = FakeKanbanTaskServices(client: client)
        let model = KanbanTaskModel(taskId: "t_a", store: store, services: services)
        defer { model.stop(); store.stop() }

        store.setVisible(true)
        #expect(await waitUntil(timeout: .seconds(2)) { store.eventsLive })
        let socket = try #require(socketBox.withLock { $0 })

        #expect(!store.eventsHealthy, "the initial pong cannot prove event delivery")
        model.start()
        #expect(await waitUntil(timeout: .seconds(2)) { model.detail?.task.status == "ready" })
        let taskReadsBefore = client.log.filter { $0.path == "/api/plugins/kanban/tasks/t_a" }.count

        // Unrelated task event does not reload t_a.
        socket.push(#"{"events":[{"id":2,"task_id":"t_unrelated","kind":"status"}],"cursor":2}"#)
        try await Task.sleep(for: .milliseconds(120))
        #expect(client.log.filter { $0.path == "/api/plugins/kanban/tasks/t_a" }.count == taskReadsBefore)

        // Matching task event reloads t_a live.
        taskStatus.withLock { $0 = "running" }
        socket.push(#"{"events":[{"id":3,"task_id":"t_a","kind":"claimed"}],"cursor":3}"#)
        #expect(await waitUntil(timeout: .seconds(2)) { model.detail?.task.status == "running" })

        // Linked parent task event also reloads t_a so Waiting On status stays fresh.
        let readsBeforeParent = client.log.filter { $0.path == "/api/plugins/kanban/tasks/t_a" }.count
        socket.push(#"{"events":[{"id":4,"task_id":"t_parent","kind":"completed"}],"cursor":4}"#)
        #expect(await waitUntil(timeout: .seconds(2)) { client.log.filter { $0.path == "/api/plugins/kanban/tasks/t_a" }.count > readsBeforeParent })

        // Event 5 disappeared; the socket still pings and the next event is unrelated.
        taskStatus.withLock { $0 = "done" }
        socket.push(#"{"events":[{"id":6,"task_id":"t_other","kind":"completed"}],"cursor":6}"#)
        #expect(await waitUntil(timeout: .seconds(2)) { model.detail?.task.status == "done" })
        #expect(store.eventsLive && !store.eventsHealthy)
        taskStatus.withLock { $0 = "ready" }
        store.acknowledge(task: "t_a", board: store.slug)
        #expect(await waitUntil(timeout: .seconds(2)) { model.detail?.task.status == "ready" })
    }
}
