// [kanban-live] The Kanban plugin's `/events` WebSocket (`/api/plugins/kanban/events?board=<slug>&since=<cursor>&ticket=<ws ticket>`):
// tails `task_events` on the gateway and sends text JSON frames `{"events":[…],"cursor":N}` whenever tasks change.
// Behind `KanbanEventsSocketing` so unit tests can drive frames, pings, closes and HTTP upgrade refusals deterministically.

import Foundation

nonisolated enum KanbanEventsWire {
    static let path = KanbanAPI.base + "/events"
    /// Room for a batch of 200 task events with payloads.
    static let maxMessage = 2 << 20

    struct Event: Sendable, Equatable {
        var id: Int
        var taskId: String?
        var runId: String?
        var kind: String
        var createdAt: Double?

        private static let nonCountKinds: Set<String> = ["heartbeat", "commented", "reprioritized", "specified", "assigned", "spawned"]

        /// True when this event can change task totals or per-status counts in `/boards`.
        var changesBoardCounts: Bool { !Self.nonCountKinds.contains(kind) }
    }

    struct Frame: Sendable, Equatable {
        var events: [Event]
        var cursor: Int?
    }

    /// Query parameters for `/events`: `board` omitted for the server's current board; `since` omitted when no cursor
    /// is known yet so the server starts at its current tail without replaying history.
    static func query(board: String, since: Int?) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if !board.isEmpty { items.append(URLQueryItem(name: "board", value: board)) }
        if let since { items.append(URLQueryItem(name: "since", value: String(max(0, since)))) }
        return items
    }

    /// `ws(s)://<gateway><prefix>/api/plugins/kanban/events?…&ticket=<ticket>`, nil for a non-http(s) gateway URL.
    static func socketURL(base: URL, query: [URLQueryItem], ticket: String) -> URL? {
        guard !ticket.isEmpty, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.scheme?.lowercased() {
        case "https": parts.scheme = "wss"
        case "http": parts.scheme = "ws"
        default: return nil
        }
        let prefix = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = prefix + path
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        parts.queryItems = query.filter { $0.name != "ticket" && $0.name != "token" } + [LoopbackSession.socketItem(ticket)]   // [ssh] `token=` for a Hermes without a gate
        return parts.url
    }

    static func parse(_ text: String) -> Frame? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONValue.parse(data),
              case .object = json else { return nil }
        let rawEvents = json["events"]?.array
        let rawCursor = json["cursor"]?.int ?? json["cursor"]?.pgString.flatMap(Int.init)
        guard rawEvents != nil || rawCursor != nil else { return nil }
        let events: [Event] = (rawEvents ?? []).compactMap { row in
            guard case .object = row,
                  let id = row["id"]?.int ?? row["id"]?.pgString.flatMap(Int.init) else { return nil }
            let taskId = row["task_id"]?.pgString.flatMap { $0.isEmpty ? nil : $0 }
            let runId = row["run_id"]?.pgString.flatMap { $0.isEmpty ? nil : $0 }
            return Event(id: id, taskId: taskId, runId: runId, kind: row["kind"]?.string ?? "",
                         createdAt: row["created_at"]?.pgSeconds)
        }
        let cursor = rawCursor ?? events.map(\.id).max()
        return Frame(events: events, cursor: cursor)
    }

    /// How a Kanban `/events` socket ended.
    enum Ending: Equatable, Sendable {
        /// Link dropped or transient failure: back off and dial again.
        case retry
        /// Gateway or proxy refused the WebSocket upgrade (403/404/405/501): stop dialling until reconnect and poll.
        case unsupported
        /// Close code 1008: auth refused or the pinned board slug was archived/deleted.
        case policyViolation
    }

    static func ending(code: Int?, refused status: Int?) -> Ending {
        if code == nil, let status, [403, 404, 405, 501].contains(status) { return .unsupported }
        if code == 1008 { return .policyViolation }
        return .retry
    }
}

nonisolated protocol KanbanEventsSocketing: AnyObject, Sendable {
    func receive() async throws -> String
    /// True when the pong came back within `timeout`.
    func ping(timeout: Duration) async -> Bool
    func close()
    /// WebSocket close code from the gateway (nil when no close frame was seen).
    var closeCode: Int? { get }
    /// HTTP status when the upgrade never became a WebSocket (nil once open).
    var refusedStatus: Int? { get }
}

/// A client that can open the Kanban `/events` socket. `LiveGatewayClient` adopts it.
nonisolated protocol GatewayKanbanSockets: AnyObject, Sendable {
    func kanbanEventsSocket(query: [URLQueryItem]) async throws -> any KanbanEventsSocketing
}

nonisolated final class KanbanEventsSocket: KanbanEventsSocketing {
    private let task: URLSessionWebSocketTask
    private let closed = Locked(false)

    /// Takes an unresumed WebSocket task and starts it.
    init(_ task: URLSessionWebSocketTask) {
        self.task = task
        task.maximumMessageSize = KanbanEventsWire.maxMessage
        task.resume()
    }

    deinit {
        if !closed.value { task.cancel(with: .normalClosure, reason: nil) }
    }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(data: data, encoding: .utf8) ?? ""
        @unknown default: return ""
        }
    }

    func ping(timeout: Duration) async -> Bool {
        let answered = Locked(false)
        let task = self.task
        let waiter = Locked<Task<Void, Never>?>(nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let finish: @Sendable (Bool) -> Void = { ok in
                    let first = answered.mutate { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    if first {
                        waiter.mutate { $0?.cancel(); $0 = nil }
                        continuation.resume(returning: ok)
                    }
                }
                let timeoutTask = Task {
                    try? await Task.sleep(for: timeout)
                    finish(false)
                }
                waiter.mutate { $0 = timeoutTask }
                if Task.isCancelled {
                    finish(false)
                    return
                }
                task.sendPing { error in finish(error == nil) }
            }
        } onCancel: {
            waiter.mutate { $0?.cancel(); $0 = nil }
        }
    }

    func close() {
        guard !closed.mutate({ was -> Bool in defer { was = true }; return was }) else { return }
        task.cancel(with: .normalClosure, reason: nil)
    }

    var closeCode: Int? {
        let code = task.closeCode.rawValue
        return code == 0 ? nil : code
    }

    var refusedStatus: Int? {
        guard let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 else { return nil }
        return status
    }
}
