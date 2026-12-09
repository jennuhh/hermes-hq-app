// Recording fake implementing `OpenClawNativeRPC` for deterministic unit & wire-contract tests across Waves 1–7.
// Uses invented stand-in addresses (`example.com`) and demo bots (`otto`, `wren`).

import Foundation
import Synchronization
@testable import HermesHQNative

nonisolated final class FakeOpenClawNativeClient: OpenClawNativeRPC, Sendable {
    struct RecordedCall: Sendable, Equatable {
        var viaNative: Bool
        var method: String
        var params: JSONValue
        var requestId: String?
    }

    private struct State {
        var calls: [RecordedCall] = []
        var handlers: [String: @Sendable (JSONValue, String?) async throws -> JSONValue] = [:]
        var fallbackHandler: (@Sendable (String, JSONValue, String?) async throws -> JSONValue)?
        var recentEvents: [JSONValue] = []
    }

    let account: GatewayAccount
    let capabilities: GatewayCapabilities = .openClawStock

    private let state = Mutex(State())
    private let eventHub = Broadcast<GatewayEvent>()
    private let openClawEventHub = Broadcast<OpenClawServerEvent>()
    private let terminalDataHub = OpenClawTerminalDataHub()
    private let handshakeInfo: Locked<OpenClawHandshakeInfo>
    private let handshakeHub = Broadcast<OpenClawHandshakeInfo>()
    private let connectionStateHub = StateHub(.ready)

    init(
        account: GatewayAccount = GatewayAccount(
            id: "https://gateway.example.com|openclaw",
            baseURL: URL(string: "https://gateway.example.com")!,
            kind: .openclaw,
            username: nil,
            label: "Demo OpenClaw",
            engine: .openclaw
        ),
        handshake: OpenClawHandshakeInfo = OpenClawHandshakeInfo(
            serverVersion: "2026.10.2-demo",
            connId: "conn-demo-1",
            authMethod: "token",
            authRole: "operator",
            grantedScopes: ["operator.read", "operator.write", "operator.approvals", "operator.admin"],
            advertisedMethods: [],
            advertisedEvents: [],
            serverCapabilities: [],
            isPopulated: true
        )
    ) {
        self.account = account
        self.handshakeInfo = Locked(handshake)
    }

    var stateSnapshot: ConnectionState { connectionStateHub.value }
    var connectionState: ConnectionState { connectionStateHub.value }
    var latestReady: JSONValue? { .object(["engine": .string("openclaw"), "version": .string(handshakeInfo.value.serverVersion)]) }
    var openClawHandshake: OpenClawHandshakeInfo { handshakeInfo.value }

    var recordedCalls: [RecordedCall] { state.withLock { $0.calls } }

    func resetCalls() { state.withLock { $0.calls.removeAll() } }

    func on(_ method: String, handler: @escaping @Sendable (JSONValue, String?) async throws -> JSONValue) {
        state.withLock { $0.handlers[method] = handler }
    }

    func onAny(_ handler: @escaping @Sendable (String, JSONValue, String?) async throws -> JSONValue) {
        state.withLock { $0.fallbackHandler = handler }
    }

    func updateHandshake(_ info: OpenClawHandshakeInfo) {
        handshakeInfo.set(info)
        handshakeHub.yield(info)
    }

    func emitOpenClawEvent(name: String, payload: JSONValue, seq: Int? = nil) {
        if name == "terminal.data" {
            let sid = payload["sessionId"]?.string ?? payload["id"]?.string ?? ""
            let text = payload["data"]?.string ?? payload["chunk"]?.string ?? ""
            terminalDataHub.yield(OpenClawTerminalDataChunk(sessionId: sid, data: text, seq: payload["seq"]?.int ?? seq))
            return
        }
        let redacted = OpenClawSafetyPolicy.redact(payload)
        let entry: JSONValue = .object([
            "ts": .number(Date().timeIntervalSince1970 * 1000),
            "event": .string(name),
            "seq": seq.map { .number(Double($0)) } ?? .null,
            "payload": redacted,
        ])
        state.withLock { s in
            s.recentEvents.append(entry)
            if s.recentEvents.count > 100 { s.recentEvents.removeFirst(s.recentEvents.count - 100) }
        }
        openClawEventHub.yield(OpenClawServerEvent(name: name, payload: redacted, seq: seq, receivedAt: Date()))
        eventHub.yield(GatewayEvent(type: "openclaw.event.\(name)", sessionId: redacted["sessionKey"]?.string ?? "", seq: seq, payload: redacted))
    }

    // MARK: OpenClawNativeRPC

    func openClawRequest(_ method: String, params: JSONValue, timeout: Duration, requestId: String?) async throws -> JSONValue {
        if let blocked = OpenClawSafetyPolicy.denylistedReason(method: method, params: params) {
            throw RPCError(code: -32601, message: blocked, data: nil,
                           openClaw: OpenClawErrorMeta(code: "CLIENT_BLOCKED", detailCode: "CLIENT_BLOCKED"))
        }
        return try await dispatch(viaNative: true, method: method, params: params, requestId: requestId)
    }

    func handshakeUpdates() -> AsyncStream<OpenClawHandshakeInfo> { handshakeHub.subscribe(first: handshakeInfo.value) }

    func openClawEvents(matching names: Set<String>) -> AsyncStream<OpenClawServerEvent> {
        names.isEmpty ? openClawEventHub.subscribe() : openClawEventHub.subscribe(where: { names.contains($0.name) })
    }

    func terminalDataStream() -> AsyncStream<OpenClawTerminalDataChunk> { terminalDataHub.subscribe() }

    func openClawRecentEvents() -> [JSONValue] { state.withLock { $0.recentEvents } }

    // MARK: GatewayClient

    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        throw HTTPError(status: 404, body: "FakeOpenClawNativeClient rest unmocked: \(method) \(path)")
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        if let blocked = OpenClawSafetyPolicy.denylistedReason(method: method, params: params) {
            throw RPCError(code: -32601, message: blocked, data: nil,
                           openClaw: OpenClawErrorMeta(code: "CLIENT_BLOCKED", detailCode: "CLIENT_BLOCKED"))
        }
        return try await dispatch(viaNative: false, method: method, params: params, requestId: nil)
    }

    func events() -> AsyncStream<GatewayEvent> { eventHub.subscribe() }
    func events(matching types: Set<String>) -> AsyncStream<GatewayEvent> { eventHub.subscribe(where: { types.contains($0.type) }) }
    func events(where predicate: @escaping @Sendable (GatewayEvent) -> Bool) -> AsyncStream<GatewayEvent> { eventHub.subscribe(where: predicate) }
    func connectionStates() -> AsyncStream<ConnectionState> { connectionStateHub.subscribe() }
    func appDidBecomeActive() {}
    func appDidEnterBackground() {}
    func holdThroughBackground(_ on: Bool) {}
    func shutdown() {
        eventHub.finish()
        openClawEventHub.finish()
        terminalDataHub.finish()
        handshakeHub.finish()
        connectionStateHub.finish()
    }

    private func dispatch(viaNative: Bool, method: String, params: JSONValue, requestId: String?) async throws -> JSONValue {
        let (handler, fallback) = state.withLock { s -> ((@Sendable (JSONValue, String?) async throws -> JSONValue)?, (@Sendable (String, JSONValue, String?) async throws -> JSONValue)?) in
            s.calls.append(RecordedCall(viaNative: viaNative, method: method, params: params, requestId: requestId))
            return (s.handlers[method], s.fallbackHandler)
        }
        if let handler { return try await handler(params, requestId) }
        if let fallback { return try await fallback(method, params, requestId) }
        return .object(["ok": .bool(true)])
    }
}
