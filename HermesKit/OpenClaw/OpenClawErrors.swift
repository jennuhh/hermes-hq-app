// Shared OpenClaw error inspection, UTF-16 validation, and safe config-patching helpers.
// Lives in HermesKit so both App views and HermesKit clients/tests share one authoritative implementation
// without conforming `RPCError` to `LocalizedError` (which would alter Hermes curated error copy).

import Foundation

nonisolated enum OpenClawErrors {
    /// Human-readable message for any OpenClaw call failure, preferring `RPCError.message` over NSError fallback.
    static func message(for error: Error) -> String {
        if let rpc = error as? RPCError {
            let trimmed = rpc.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            if let code = rpc.openClaw?.code, !code.isEmpty { return code }
            return "OpenClaw request failed (code \(rpc.code))."
        }
        if let failure = error as? GatewayFailure {
            return failure.errorDescription ?? failure.code
        }
        if let http = error as? HTTPError {
            return http.body?.isEmpty == false ? http.body! : "HTTP \(http.status)"
        }
        return error.localizedDescription
    }

    static func code(for error: Error) -> String? {
        (error as? RPCError)?.openClaw?.code
    }

    static func detailCode(for error: Error) -> String? {
        guard let rpc = error as? RPCError else { return nil }
        return rpc.openClaw?.detailCode ?? rpc.data?["code"]?.string
    }

    static func detailType(for error: Error) -> String? {
        (error as? RPCError)?.data?["type"]?.string
    }

    static func retryAfterMs(for error: Error) -> Int? {
        guard let rpc = error as? RPCError else { return nil }
        return rpc.openClaw?.retryAfterMs ?? rpc.data?["retryAfterMs"]?.int
    }

    static func isRetryable(_ error: Error) -> Bool {
        (error as? RPCError)?.openClaw?.retryable == true
    }

    static func isMissingScope(_ error: Error) -> Bool {
        guard let rpc = error as? RPCError else { return false }
        if detailCode(for: rpc) == "MISSING_SCOPE" { return true }
        let upper = rpc.openClaw?.code?.uppercased() ?? ""
        if upper == "FORBIDDEN" || upper == "UNAUTHORIZED" { return true }
        return rpc.message.lowercased().contains("missing scope")
    }

    static func isUnknownMethod(_ error: Error) -> Bool {
        guard let rpc = error as? RPCError else { return false }
        let upper = rpc.openClaw?.code?.uppercased() ?? ""
        if upper == "CLIENT_BLOCKED" || upper == "NOT_FOUND" { return false }
        if upper == "UNKNOWN_METHOD" || upper == "METHOD_NOT_FOUND" { return true }
        if rpc.message.lowercased().hasPrefix("unknown method:") { return true }
        return rpc.code == -32601
    }

    static func isConflict(_ error: Error) -> Bool {
        guard let rpc = error as? RPCError else { return false }
        let c = (rpc.openClaw?.code ?? "").lowercased()
        let dc = (detailCode(for: rpc) ?? "").lowercased()
        let dt = (detailType(for: rpc) ?? "").lowercased()
        if c.contains("conflict") || dc.contains("conflict") || dt.contains("conflict") { return true }
        if dc == "skill_proposal_revision_changed" || dc == "config_hash_mismatch" { return true }
        let low = rpc.message.lowercased()
        return low.contains("base hash") && (low.contains("changed") || low.contains("mismatch") || low.contains("stale"))
    }
}

/// Snapshot returned by `OpenClawConfigPatcher.fetch`.
nonisolated struct OpenClawConfigSnapshot: Sendable {
    var rawResponse: JSONValue
    /// Effective read-order config matching OpenClaw Control UI: `sourceConfig ?? resolved ?? config`.
    var effectiveConfig: JSONValue
    /// Authoritative `config.get` hash required as `baseHash` for `config.patch` / `config.set` / `config.apply`.
    var hash: String?
    var valid: Bool
    var rawText: String?
}

/// Safe OpenClaw `config.get` / `config.patch` helper implementing native read precedence, `baseHash` enforcement,
/// `replacePaths` capping (<= 256), explicit `null` merge-patch encoding, and reconnect-safe hash verification.
nonisolated enum OpenClawConfigPatcher {
    static let maxReplacePaths = 256

    static func effectiveConfig(from response: JSONValue) -> JSONValue {
        if let src = response["sourceConfig"], !src.isNull { return src }
        if let res = response["resolved"], !res.isNull { return res }
        if let cfg = response["config"], !cfg.isNull { return cfg }
        return .object([:])
    }

    static func fetch(client: any GatewayClient, timeout: Duration = .seconds(15)) async throws -> OpenClawConfigSnapshot {
        let res = try await client.openClawNativeRequest("config.get", params: .object([:]), timeout: timeout)
        let hash = res["hash"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        return OpenClawConfigSnapshot(
            rawResponse: res,
            effectiveConfig: effectiveConfig(from: res),
            hash: (hash?.isEmpty == false) ? hash : nil,
            valid: res["valid"]?.bool ?? true,
            rawText: res["raw"]?.string
        )
    }

    /// Sends a JSON Merge Patch via `config.patch` using an authoritative `baseHash`.
    /// - Re-reads `config.get` if `baseHash` is omitted.
    /// - Caps/validates `replacePaths` to OpenClaw's 256-path server limit.
    /// - If the gateway restarts mid-patch (dropping the socket), waits briefly for reconnect and compares the
    ///   re-read `config.get().hash` against `previousHash` rather than blindly retrying a possibly-applied write.
    @discardableResult
    static func patch(
        client: any GatewayClient,
        patchObject: JSONValue,
        note: String? = nil,
        baseHash: String? = nil,
        replacePaths: [String] = [],
        timeout: Duration = .seconds(25)
    ) async throws -> JSONValue {
        let resolvedHash: String
        if let provided = baseHash?.trimmingCharacters(in: .whitespacesAndNewlines), !provided.isEmpty {
            resolvedHash = provided
        } else {
            let snap = try await fetch(client: client, timeout: min(timeout, .seconds(15)))
            guard let fresh = snap.hash, !fresh.isEmpty else {
                throw RPCError(code: -32602, message: "Gateway config hash unavailable; refresh before saving.", data: nil)
            }
            resolvedHash = fresh
        }

        guard replacePaths.count <= maxReplacePaths else {
            throw RPCError(code: -32602, message: "Too many replacePaths (\(replacePaths.count) > \(maxReplacePaths)).", data: nil)
        }

        let rawData = try patchObject.encoded()
        let rawString = String(decoding: rawData, as: UTF8.self)
        var params: [String: JSONValue] = [
            "raw": .string(rawString),
            "baseHash": .string(resolvedHash),
        ]
        if let note, !note.isEmpty {
            params["note"] = .string(note)
        }
        if !replacePaths.isEmpty {
            params["replacePaths"] = .array(replacePaths.map(JSONValue.string))
        }

        do {
            return try await client.openClawNativeRequest("config.patch", params: .object(params), timeout: timeout)
        } catch let err as RPCError where err.isConnectionLost {
            // `config.patch` triggers `commitConfigRestartWrite` on restartable config sections, which may drop
            // the WebSocket right after applying. Wait briefly for reconnect and verify BOTH that the hash moved
            // AND that our patched paths actually landed in the effective config (guarding against another client's
            // concurrent change advancing the hash while our write was dropped).
            if let confirmed = await verifyAppliedAfterDisconnect(
                client: client,
                previousHash: resolvedHash,
                expectedPatch: patchObject
            ) {
                return confirmed
            }
            throw err
        }
    }

    /// Recursively checks whether every key/value in a JSON Merge Patch object is reflected in `config`.
    /// A `.null` leaf in a merge patch means "key deleted / null".
    static func patchMatches(expectedPatch: JSONValue, in config: JSONValue) -> Bool {
        guard case .object(let patchDict) = expectedPatch else {
            return config == expectedPatch
        }
        let cfgDict = config.object ?? [:]
        for (key, expectedVal) in patchDict {
            if expectedVal.isNull {
                if let actual = cfgDict[key], !actual.isNull {
                    return false
                }
            } else if case .object = expectedVal {
                guard let actual = cfgDict[key], !actual.isNull else { return false }
                if !patchMatches(expectedPatch: expectedVal, in: actual) {
                    return false
                }
            } else {
                guard cfgDict[key] == expectedVal else { return false }
            }
        }
        return true
    }

    private static func verifyAppliedAfterDisconnect(
        client: any GatewayClient,
        previousHash: String,
        expectedPatch: JSONValue
    ) async -> JSONValue? {
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(600))
            if Task.isCancelled { return nil }
            if let snap = try? await fetch(client: client, timeout: .seconds(6)),
               let newHash = snap.hash, !newHash.isEmpty, newHash != previousHash,
               patchMatches(expectedPatch: expectedPatch, in: snap.effectiveConfig) {
                return .object([
                    "ok": .bool(true),
                    "hash": .string(newHash),
                    "restarted": .bool(true),
                ])
            }
        }
        return nil
    }
}
