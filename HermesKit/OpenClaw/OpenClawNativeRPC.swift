// Native OpenClaw Protocol v4 RPC seam, safety denylist, event/terminal streams, and secret redaction.
// Detected via `as? OpenClawNativeRPC` so `GatewayClient` gains zero new requirements and existing fakes stay intact.

import Foundation
import Synchronization

/// Redacted server-sent OpenClaw WebSocket event (excluding high-volume `terminal.data`).
nonisolated struct OpenClawServerEvent: Sendable {
    var name: String
    var payload: JSONValue
    var seq: Int?
    var receivedAt: Date
}

/// Bounded streaming chunk for `terminal.data`, kept off `Broadcast`, the Debug event ring, and `AppLog`.
nonisolated struct OpenClawTerminalDataChunk: Sendable, Equatable {
    var sessionId: String
    var data: String
    var seq: Int?
    var utf16Length: Int { data.utf16.count }
}

/// Central client-side safety guardrails enforced before any OpenClaw WebSocket RPC frame is sent or logged.
nonisolated enum OpenClawSafetyPolicy {
    /// Returns a human-readable denial reason when a method/params pair is hard-blocked on mobile/desktop clients.
    /// Enforced inside `OpenClawConnection.request` so BOTH `openClawRequest` and `call()` pass through it.
    static func denylistedReason(method: String, params: JSONValue) -> String? {
        let trimmed = method.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "gateway.stop.request" {
            return "Stopping the OpenClaw gateway host process is disabled from HQ."
        }
        if trimmed.hasPrefix("gateway.suspend.") {
            return "Suspending the OpenClaw gateway host process is disabled from HQ."
        }
        if trimmed.hasPrefix("push.web.") {
            return "Browser Web Push subscriptions are not supported on native Apple clients."
        }
        if trimmed == "environments.destroy", params["force"]?.bool == true {
            return "Force-destroying cloud worker environments with attached sessions is disabled from HQ."
        }
        return nil
    }

    /// Exact normalized (lowercased, `_` and `-` stripped) object keys whose values are always redacted.
    static let sensitiveExactKeys: Set<String> = [
        "token",
        "password",
        "passphrase",
        "secret",
        "apikey",
        "authorization",
        "cookie",
        "setcookie",
        "credentials",
        "privatekey",
        "setupcode",
        "viewticket",
        "tokenquery",
    ]

    /// Returns true when a JSON key name represents a credential/secret/token field (while leaving LLM token-count
    /// telemetry keys like `inputTokens`, `outputTokens`, `totalTokens`, `maxTokens`, `tokenCount` intact).
    static func isSensitiveKey(_ key: String) -> Bool {
        let normalized = key
            .lowercased()
            .filter { $0 != "_" && $0 != "-" }
        if sensitiveExactKeys.contains(normalized) { return true }
        if normalized.hasSuffix("token") { return true }
        if normalized.contains("secret") { return true }
        if normalized.contains("password") { return true }
        if normalized.contains("passphrase") { return true }
        if normalized.contains("credential") { return true }
        if normalized.contains("cookie") { return true }
        if normalized.contains("apikey") { return true }
        if normalized.contains("privatekey") { return true }
        return false
    }

    /// Recursively redacts sensitive keys from `value` so credentials never leak into Debug logs or event streams.
    static func redact(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let dict):
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (key, child) in dict {
                if isSensitiveKey(key) {
                    out[key] = .string("[REDACTED]")
                } else {
                    out[key] = redact(child)
                }
            }
            return .object(out)
        case .array(let arr):
            return .array(arr.map(redact))
        case .string(let text):
            return .string(redactSensitiveQueryTokens(in: text))
        default:
            return value
        }
    }

    private static let sensitiveQueryRegex = try! NSRegularExpression(
        pattern: #"([?&#](?:openclaw_portal|access_token|refresh_token|id_token|auth_token|session_token|token|bt|ticket|api_key|apikey|key|secret|client_secret|password|passwd|pass|pwd|auth|jwt|code|sig|signature|x-amz-signature|x-amz-credential|x-amz-security-token)=)([^&\s#"'<>)]*)"#,
        options: [.caseInsensitive]
    )

    /// Strips sensitive query/fragment tokens (case-insensitively, including inside URLs embedded in prose)
    /// so raw RPC output (e.g. `portal.list`, `browser.request POST /screencast`) never leaks live bearer tokens.
    private static func redactSensitiveQueryTokens(in raw: String) -> String {
        guard raw.contains("="),
              raw.contains("?") || raw.contains("&") || raw.contains("#") else {
            return raw
        }
        let range = NSRange(raw.startIndex..., in: raw)
        return sensitiveQueryRegex.stringByReplacingMatches(in: raw, range: range, withTemplate: "$1REDACTED")
    }
}

/// Bounded lock-protected multicast hub for high-volume `terminal.data` chunks (`bufferingNewest` prevents unbounded growth).
nonisolated final class OpenClawTerminalDataHub: Sendable {
    private struct State {
        var next = 0
        var subscribers: [Int: AsyncStream<OpenClawTerminalDataChunk>.Continuation] = [:]
        var finished = false
    }

    private let state = Mutex(State())
    private let bufferLimit: Int

    init(bufferLimit: Int = 256) {
        self.bufferLimit = max(16, bufferLimit)
    }

    func subscribe() -> AsyncStream<OpenClawTerminalDataChunk> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: OpenClawTerminalDataChunk.self,
            bufferingPolicy: .bufferingNewest(bufferLimit)
        )
        let id: Int? = state.withLock { s in
            guard !s.finished else { return nil }
            let id = s.next
            s.next += 1
            s.subscribers[id] = continuation
            return id
        }
        guard let id else {
            continuation.finish()
            return stream
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    func yield(_ chunk: OpenClawTerminalDataChunk) {
        state.withLock { s in
            for continuation in s.subscribers.values {
                continuation.yield(chunk)
            }
        }
    }

    func finish() {
        let continuations = state.withLock { s -> [AsyncStream<OpenClawTerminalDataChunk>.Continuation] in
            s.finished = true
            defer { s.subscribers.removeAll() }
            return Array(s.subscribers.values)
        }
        continuations.forEach { $0.finish() }
    }
}

/// Optional native OpenClaw Protocol v4 capability adopted by `OpenClawGatewayClient` (and `FakeOpenClawNativeClient`).
/// Views detect this with `as? OpenClawNativeRPC` or via the `GatewayClient.openClawNativeRequest` helper.
nonisolated protocol OpenClawNativeRPC: GatewayClient {
    /// Sends a raw OpenClaw Protocol v4 RPC bypassing Hermes translation adapters (enforcing `OpenClawSafetyPolicy`).
    /// Pass a caller-generated `requestId` when correlating progress events (e.g. `plugins.install.progress`) before sending.
    func openClawRequest(_ method: String, params: JSONValue, timeout: Duration, requestId: String?) async throws -> JSONValue

    /// Current parsed `hello-ok` snapshot (methods, scopes, capabilities, policy limits, controlUiUrl).
    var openClawHandshake: OpenClawHandshakeInfo { get }

    /// Multicast stream yielding the current `OpenClawHandshakeInfo` immediately and again on every reconnect.
    func handshakeUpdates() -> AsyncStream<OpenClawHandshakeInfo>

    /// Multicast stream of redacted OpenClaw server events matching `names` (empty set = all non-terminal events).
    func openClawEvents(matching names: Set<String>) -> AsyncStream<OpenClawServerEvent>

    /// Dedicated bounded stream of `terminal.data` chunks (excluded from Debug ring and `openclaw.raw_event`).
    func terminalDataStream() -> AsyncStream<OpenClawTerminalDataChunk>

    /// Snapshot of the bounded (<=100), redacted Debug ring buffer (excludes `terminal.data`).
    func openClawRecentEvents() -> [JSONValue]

    /// Gateway edge/proxy HTTP access headers (e.g. Cloudflare Access / Tailscale / Nous) for authenticated web surfaces and downloads.
    var openClawAccessHeaders: [String: String] { get }

    /// Canonical default session key (`agent:<defaultAgentId>:<mainKey>`) discovered from `agents.list`.
    var openClawDefaultSessionKey: String { get }

    /// Ed25519 device ID (`sha256(publicKey)`) of this HQ client instance, used to mark self rows safely.
    var openClawSelfDeviceId: String { get }
}

nonisolated extension OpenClawNativeRPC {
    var openClawAccessHeaders: [String: String] { [:] }
    var openClawDefaultSessionKey: String { "agent:main:main" }
    var openClawSelfDeviceId: String { "" }
}

nonisolated extension GatewayClient {
    /// Routes through `OpenClawNativeRPC.openClawRequest` when supported, falling back to `call` for generic test fakes.
    func openClawNativeRequest(_ method: String, params: JSONValue = .object([:]),
                               timeout: Duration = .seconds(30), requestId: String? = nil) async throws -> JSONValue {
        if let native = self as? any OpenClawNativeRPC {
            return try await native.openClawRequest(method, params: params, timeout: timeout, requestId: requestId)
        }
        if let blocked = OpenClawSafetyPolicy.denylistedReason(method: method, params: params) {
            throw RPCError(code: -32601, message: blocked, data: nil,
                           openClaw: OpenClawErrorMeta(code: "CLIENT_BLOCKED", detailCode: "CLIENT_BLOCKED"))
        }
        return try await call(method, params, timeout: timeout)
    }

    /// Jobs and Agent Files use the same paginated inventory. Older gateways return a bare list.
    func openClawCronJobs(timeout: Duration, through jobID: String? = nil) async throws -> [JSONValue] {
        var result: [JSONValue] = []
        var seen = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            var params: [String: JSONValue] = ["includeDisabled": true, "limit": 200]
            if offset > 0 { params["offset"] = .number(Double(offset)) }
            let page = try await openClawNativeRequest("cron.list", params: .object(params), timeout: timeout)
            guard let jobs = page["jobs"]?.array ?? page.array else {
                throw MenusError("The gateway didn’t return a job list. Try refreshing.")
            }
            let previousCount = result.count
            for job in jobs {
                guard let id = RosterText.trimmed(job["id"]) ?? RosterText.trimmed(job["jobId"]),
                      seen.insert(id).inserted else { continue }
                result.append(job)
                if id == jobID { return result }
            }
            let next = page["nextOffset"]?.int ?? (offset + jobs.count)
            let more = page["hasMore"]?.bool ?? page["total"]?.int.map { next < $0 } ?? (page["nextOffset"]?.int != nil)
            guard more else { return result }
            guard next > offset, result.count > previousCount else {
                throw MenusError("The gateway couldn’t load the next page of jobs. Try refreshing.")
            }
            offset = next
        }
    }

    /// Current OpenClaw handshake metadata when connected via `OpenClawNativeRPC`.
    var openClawHandshakeInfo: OpenClawHandshakeInfo? {
        (self as? any OpenClawNativeRPC)?.openClawHandshake
    }

    /// Configured HTTP access headers for gateway HTTP/WebView/download routes.
    var openClawHTTPHeaders: [String: String] {
        (self as? any OpenClawNativeRPC)?.openClawAccessHeaders ?? [:]
    }

    /// Canonical default session key (`agent:<defaultAgentId>:<mainKey>`), avoiding hardcoded `"agent:main:main"`.
    var openClawDefaultSessionKey: String {
        (self as? any OpenClawNativeRPC)?.openClawDefaultSessionKey ?? "agent:main:main"
    }

    /// Ed25519 device ID of this HQ client instance (empty when unavailable).
    var openClawSelfDeviceId: String {
        (self as? any OpenClawNativeRPC)?.openClawSelfDeviceId ?? ""
    }
}
