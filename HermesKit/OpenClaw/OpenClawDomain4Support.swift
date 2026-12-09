// Pure, unit-testable OpenClaw 2026.10.2 Domain 4 wire builders, parsers, and validators
// (Skills & Library & Tools, Skill Workshop, Plugins, MCP Servers & Apps, Channels & Pairing).

import Foundation

// MARK: - Skills, ClawHub & Skill Library Support

nonisolated enum OpenClawSkillsSupport {
    struct InstallOption: Identifiable, Hashable, Sendable {
        var id: String
        var kind: String
        var label: String
        var bins: [String]
    }

    struct HubItem: Identifiable, Hashable, Sendable {
        /// Keyed by `installRef` (`@owner/slug` or `skills-sh:...`) so two publishers sharing a slug never collide in SwiftUI.
        var id: String { installRef }
        var installRef: String
        var slug: String
        var displayName: String
        var summary: String
        var version: String?
        var ownerHandle: String?
        var trustState: String?
        var installOnly: Bool
        var registry: String?

        /// OpenClaw `skills.detail` rejects `installOnly` and external `skills-sh:` refs with `INVALID_REQUEST`.
        var canFetchDetail: Bool {
            !installOnly && !installRef.hasPrefix("skills-sh:")
        }
    }

    struct MissingRequirements: Hashable, Sendable {
        var bins: [String]
        var anyBins: [String]
        var env: [String]
        var config: [String]
        var os: [String]

        var summary: String? {
            var parts: [String] = []
            if !bins.isEmpty { parts.append("bins: \(bins.joined(separator: ", "))") }
            if !anyBins.isEmpty { parts.append("any bin: \(anyBins.joined(separator: " | "))") }
            if !env.isEmpty { parts.append("env: \(env.joined(separator: ", "))") }
            if !config.isEmpty { parts.append("config: \(config.joined(separator: ", "))") }
            if !os.isEmpty { parts.append("os: \(os.joined(separator: ", "))") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    static func parseMissingRequirements(_ raw: JSONValue?) -> MissingRequirements {
        let m = raw?.object ?? [:]
        return MissingRequirements(
            bins: m["bins"]?.array?.compactMap(\.string) ?? [],
            anyBins: m["anyBins"]?.array?.compactMap(\.string) ?? [],
            env: m["env"]?.array?.compactMap(\.string) ?? [],
            config: m["config"]?.array?.compactMap(\.string) ?? [],
            os: m["os"]?.array?.compactMap(\.string) ?? []
        )
    }

    /// Filters local dependency installers to only those providing a currently missing binary (`view.ts:388-392`).
    static func matchingInstallOptions(_ options: [InstallOption], missing: MissingRequirements) -> [InstallOption] {
        let needed = Set(missing.bins).union(missing.anyBins)
        guard !needed.isEmpty else { return [] }
        return options.filter { opt in
            opt.bins.isEmpty || opt.bins.contains(where: { needed.contains($0) })
        }
    }

    static func parseHubResults(_ raw: [JSONValue]) -> [HubItem] {
        var seen = Set<String>()
        return raw.compactMap { item in
            guard let slug = RosterText.trimmed(item["slug"]) else { return nil }
            let ref = RosterText.trimmed(item["installRef"]) ?? slug
            guard seen.insert(ref).inserted else { return nil }
            return HubItem(
                installRef: ref,
                slug: slug,
                displayName: RosterText.trimmed(item["displayName"]) ?? slug,
                summary: item["summary"]?.string ?? "",
                version: RosterText.trimmed(item["version"]),
                ownerHandle: RosterText.trimmed(item["ownerHandle"]),
                trustState: RosterText.trimmed(item["trustState"]),
                installOnly: item["installOnly"]?.bool ?? false,
                registry: RosterText.trimmed(item["registry"])
            )
        }
    }

    /// `skills.update` config variant (`closedObject` — NEVER accepts `agentId`).
    /// Pass `apiKey: ""` ONLY for explicit key removal!
    static func buildConfigUpdateParams(
        skillKey: String,
        enabled: Bool? = nil,
        apiKey: String? = nil,
        env: [String: String]? = nil
    ) -> JSONValue {
        var p: [String: JSONValue] = ["skillKey": .string(skillKey)]
        if let enabled { p["enabled"] = .bool(enabled) }
        if let apiKey { p["apiKey"] = .string(apiKey) }
        if let env {
            var envObj: [String: JSONValue] = [:]
            for (k, v) in env { envObj[k] = .string(v) }
            p["env"] = .object(envObj)
        }
        return .object(p)
    }

    /// `skills.update` ClawHub variant — strictly `slug` XOR `all: true`.
    /// Returns `nil` if neither `all == true` nor a non-empty `slug` is provided.
    static func buildClawHubUpdateParams(
        agentId: String?,
        slug: String? = nil,
        all: Bool = false,
        force: Bool = false
    ) -> JSONValue? {
        var p: [String: JSONValue] = ["source": .string("clawhub")]
        if let agentId, !agentId.isEmpty { p["agentId"] = .string(agentId) }
        if all {
            p["all"] = .bool(true)
        } else if let slug = slug?.trimmingCharacters(in: .whitespacesAndNewlines), !slug.isEmpty {
            p["slug"] = .string(slug)
        } else {
            return nil
        }
        if force { p["force"] = .bool(true) }
        return .object(p)
    }

    /// `skills.install` ClawHub variant — MUST send `installRef` as `slug` (`agents-models-skills-C5tzwL7k.mjs:686-690`).
    static func buildClawHubInstallParams(
        installRef: String,
        version: String? = nil,
        agentId: String? = nil,
        timeoutMs: Int = 90_000
    ) -> JSONValue {
        var p: [String: JSONValue] = [
            "source": .string("clawhub"),
            "slug": .string(installRef),
            "timeoutMs": .number(Double(max(1000, timeoutMs))),
        ]
        if let version, !version.isEmpty { p["version"] = .string(version) }
        if let agentId, !agentId.isEmpty { p["agentId"] = .string(agentId) }
        return .object(p)
    }

    /// Validates `skills.library.*` slug (`^[a-z0-9][a-z0-9-]{0,62}$`).
    static func isValidLibrarySlug(_ slug: String) -> Bool {
        guard !slug.isEmpty, slug.count <= 63 else { return false }
        let scalars = Array(slug.unicodeScalars)
        guard let first = scalars.first,
              (first.value >= 97 && first.value <= 122) || (first.value >= 48 && first.value <= 57) else { return false }
        return scalars.allSatisfy { s in
            (s.value >= 97 && s.value <= 122) || (s.value >= 48 && s.value <= 57) || s == "-"
        }
    }
}

// MARK: - Skill Workshop Support

nonisolated enum OpenClawWorkshopSupport {
    struct ScanSummary: Equatable, Sendable {
        var state: String
        var critical: Int
        var warn: Int
        var info: Int
        var findings: [String]
    }

    struct EvalOutcome: Identifiable, Hashable, Sendable {
        var id: String
        var pluginId: String
        var evaluatorId: String
        var status: String
        var decision: String? // pass | revise | block
        var summary: String?
        var decisionReason: String?
        var error: String?
    }

    struct SupportFile: Identifiable, Hashable, Sendable {
        var id: String { path }
        var path: String
        var content: String
    }

    static let learningPrompt = """
    Review my recent conversations and identify recurring workflows, conventions, or domain instructions that would make a great reusable OpenClaw skill. Summarize your top 1–3 candidates and create a Skill Workshop proposal for the strongest one once I confirm.
    """

    /// Builds strictly schema-valid `skills.proposals.create` params (`closedObject`):
    /// `{ agentId?, name, description (REQUIRED), content, goal?, evidence? }` — NEVER `skillName` or `reason`!
    static func buildCreateParams(
        agentId: String?,
        name: String,
        description: String,
        content: String,
        goal: String? = nil,
        evidence: String? = nil
    ) -> JSONValue? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !d.isEmpty, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var p: [String: JSONValue] = [
            "name": .string(n),
            "description": .string(d),
            "content": .string(content),
        ]
        if let agentId, !agentId.isEmpty { p["agentId"] = .string(agentId) }
        if let g = goal?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty { p["goal"] = .string(g) }
        if let e = evidence?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty { p["evidence"] = .string(e) }
        return .object(p)
    }

    /// Builds strictly schema-valid `skills.proposals.update` params (`skillName`, NOT `name`).
    static func buildUpdateParams(
        agentId: String?,
        skillName: String,
        description: String? = nil,
        content: String,
        goal: String? = nil,
        evidence: String? = nil
    ) -> JSONValue? {
        let sn = skillName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sn.isEmpty, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var p: [String: JSONValue] = [
            "skillName": .string(sn),
            "content": .string(content),
        ]
        if let agentId, !agentId.isEmpty { p["agentId"] = .string(agentId) }
        if let d = description?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { p["description"] = .string(d) }
        if let g = goal?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty { p["goal"] = .string(g) }
        if let e = evidence?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty { p["evidence"] = .string(e) }
        return .object(p)
    }

    /// Builds strictly schema-valid `skills.proposals.requestRevision` params (requires `proposalId`, `expectedRevisionHash`, `instructions`, `sessionKey`, `idempotencyKey`).
    static func buildRequestRevisionParams(
        agentId: String?,
        proposalId: String,
        expectedRevisionHash: String,
        instructions: String,
        sessionKey: String,
        idempotencyKey: String = UUID().uuidString
    ) -> JSONValue? {
        let instr = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !proposalId.isEmpty, !expectedRevisionHash.isEmpty, !instr.isEmpty, !sessionKey.isEmpty else { return nil }
        var p: [String: JSONValue] = [
            "proposalId": .string(proposalId),
            "expectedRevisionHash": .string(expectedRevisionHash),
            "instructions": .string(String(instr.prefix(32_768))),
            "sessionKey": .string(sessionKey),
            "idempotencyKey": .string(idempotencyKey),
        ]
        if let agentId, !agentId.isEmpty { p["agentId"] = .string(agentId) }
        return .object(p)
    }

    static func parseScan(_ record: JSONValue) -> ScanSummary? {
        guard let scan = record["scan"], scan.object != nil else { return nil }
        let findings: [String] = (scan["findings"]?.array ?? []).compactMap { f in
            if let s = f.string, !s.isEmpty { return s }
            let sev = RosterText.trimmed(f["severity"]) ?? ""
            let msg = RosterText.trimmed(f["message"]) ?? RosterText.trimmed(f["summary"]) ?? RosterText.trimmed(f["ruleId"]) ?? ""
            guard !msg.isEmpty else { return nil }
            return sev.isEmpty ? msg : "[\(sev)] \(msg)"
        }
        return ScanSummary(
            state: scan["state"]?.string ?? "pending",
            critical: scan["critical"]?.int ?? 0,
            warn: scan["warn"]?.int ?? 0,
            info: scan["info"]?.int ?? 0,
            findings: findings
        )
    }

    static func parseEvaluationOutcomes(_ record: JSONValue) -> [EvalOutcome] {
        (record["evaluation"]?["outcomes"]?.array ?? []).enumerated().map { idx, o in
            let pluginId = o["pluginId"]?.string ?? "evaluator"
            let evalId = o["evaluatorId"]?.string ?? "eval-\(idx)"
            let res = o["result"]
            return EvalOutcome(
                id: "\(pluginId):\(evalId):\(idx)",
                pluginId: pluginId,
                evaluatorId: evalId,
                status: o["status"]?.string ?? "unknown",
                decision: RosterText.trimmed(res?["decision"]),
                summary: RosterText.trimmed(res?["summary"]),
                decisionReason: RosterText.trimmed(res?["decisionReason"]),
                error: RosterText.trimmed(o["error"])
            )
        }
    }

    static func formatLifecycleEvent(_ e: JSONValue) -> String {
        let seq = e["sequence"]?.int
        let type = e["type"]?.string ?? "event"
        let actorType = RosterText.trimmed(e["actor"]?["type"])
        let actorId = RosterText.trimmed(e["actor"]?["id"])
        let actor = [actorType, actorId].compactMap { $0 }.joined(separator: ":")
        let reason = RosterText.trimmed(e["payload"]?["reason"])
        let parts: [String] = [
            seq.map { "#\($0)" },
            type,
            actor.isEmpty ? nil : "by \(actor)",
            reason,
        ].compactMap { $0 }
        return parts.joined(separator: " · ")
    }

    /// Computes a concise line-by-line unified diff between existing workspace skill content and proposed content.
    static func computeUnifiedLineDiff(oldText: String, newText: String) -> String {
        let oldLines = oldText.components(separatedBy: .newlines)
        let newLines = newText.components(separatedBy: .newlines)
        let diff = newLines.difference(from: oldLines)
        if diff.isEmpty { return "" }

        var removals = Set<Int>()
        var insertions: [Int: [String]] = [:]
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removals.insert(offset)
            case .insert(let offset, let element, _): insertions[offset, default: []].append(element)
            }
        }
        var out: [String] = []
        var newCursor = 0
        for (idx, line) in oldLines.enumerated() {
            while let added = insertions[newCursor] {
                for a in added { out.append("+ \(a)") }
                insertions.removeValue(forKey: newCursor)
                newCursor += added.count
            }
            if removals.contains(idx) {
                out.append("- \(line)")
            } else {
                out.append("  \(line)")
                newCursor += 1
            }
        }
        for key in insertions.keys.sorted() {
            for a in insertions[key] ?? [] { out.append("+ \(a)") }
        }
        return out.joined(separator: "\n")
    }

    static func isRevisionChanged(_ error: Error) -> Bool {
        if let dc = OpenClawErrors.detailCode(for: error)?.uppercased(),
           dc == "SKILL_PROPOSAL_REVISION_CHANGED" {
            return true
        }
        if let rpc = error as? RPCError,
           rpc.data?["expectedRevisionHash"] != nil || rpc.data?["currentRevisionHash"] != nil {
            return true
        }
        return OpenClawErrors.isConflict(error)
    }
}

// MARK: - Plugins Support

nonisolated enum OpenClawPluginsSupport {
    struct ConsentChallenge: Equatable, Sendable {
        var pluginId: String?
        var reviewToken: String?
        var widened: Bool
    }

    static func extractCapabilityConsent(_ error: Error) -> ConsentChallenge? {
        guard let rpc = error as? RPCError else { return nil }
        guard rpc.data?["capabilityConsentCode"]?.string == "PLUGIN_CAPABILITY_CONSENT_REQUIRED"
                || OpenClawErrors.detailCode(for: rpc) == "PLUGIN_CAPABILITY_CONSENT_REQUIRED" else {
            return nil
        }
        let widenedObj = rpc.data?["widened"]?.object
        let isWidened = (widenedObj != nil && !(widenedObj?.isEmpty ?? true)) || (rpc.data?["widened"]?.bool == true)
        return ConsentChallenge(
            pluginId: RosterText.trimmed(rpc.data?["pluginId"]),
            reviewToken: RosterText.trimmed(rpc.data?["reviewToken"]),
            widened: isWidened
        )
    }

    static func needsInstallPolicyWarningAck(_ error: Error) -> Bool {
        guard let rpc = error as? RPCError else { return false }
        let code = (rpc.data?["installPolicyCode"]?.string ?? OpenClawErrors.detailCode(for: rpc) ?? "").lowercased()
        return code == "install_policy_warning_acknowledgement_required"
    }

    /// Builds `plugins.install` params using authoritative `local.install` (never forcing clawhub on official plugins
    /// or attempting install when `localAction == "unavailable"`).
    static func buildCatalogInstallParams(
        localAction: String,
        localInstallSource: String?,
        packageName: String?,
        pluginId: String?,
        catalogId: String,
        mode: String = "install",
        acknowledgePolicyWarning: Bool = false,
        reviewToken: String? = nil
    ) -> JSONValue? {
        guard localAction != "unavailable" else { return nil }
        var p: [String: JSONValue] = [
            "enable": .bool(true),
            "mode": .string(mode),
        ]
        if localInstallSource == "official" {
            p["source"] = .string("official")
            p["pluginId"] = .string(pluginId ?? catalogId)
        } else if localInstallSource == "clawhub", let pkg = packageName, !pkg.isEmpty {
            p["source"] = .string("clawhub")
            p["packageName"] = .string(pkg)
        } else if let pkg = packageName, !pkg.isEmpty {
            p["source"] = .string("clawhub")
            p["packageName"] = .string(pkg)
        } else {
            p["source"] = .string("official")
            p["pluginId"] = .string(pluginId ?? catalogId)
        }
        if acknowledgePolicyWarning {
            p["acknowledgeInstallPolicyWarning"] = .bool(true)
        }
        if let reviewToken, !reviewToken.isEmpty {
            p["acknowledgeCapabilities"] = .object(["reviewToken": .string(reviewToken)])
        }
        return .object(p)
    }
}

// MARK: - MCP Servers & Apps Support

nonisolated enum OpenClawMCPSupport {
    /// OpenClaw server name pattern: `^[a-zA-Z0-9][a-zA-Z0-9._-]*$`.
    static func isValidServerName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128 else { return false }
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first,
              (first.value >= 65 && first.value <= 90) ||
              (first.value >= 97 && first.value <= 122) ||
              (first.value >= 48 && first.value <= 57) else { return false }
        return scalars.allSatisfy { s in
            (s.value >= 65 && s.value <= 90) ||
            (s.value >= 97 && s.value <= 122) ||
            (s.value >= 48 && s.value <= 57) ||
            s == "." || s == "_" || s == "-"
        }
    }

    /// Shell-quote-aware argument splitter (`"arg with spaces"`, `'literal'`, `\"` escapes).
    static func splitShellArgs(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaping = false
        var sawToken = false

        for ch in input {
            if escaping {
                current.append(ch)
                escaping = false
                sawToken = true
                continue
            }
            if ch == "\\" && !inSingle {
                escaping = true
                sawToken = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                sawToken = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                sawToken = true
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if sawToken {
                    result.append(current)
                    current = ""
                    sawToken = false
                }
                continue
            }
            current.append(ch)
            sawToken = true
        }
        if sawToken { result.append(current) }
        return result
    }

    /// Redacts embedded credentials (userinfo password & sensitive query params) from displayed MCP URLs.
    static func redactURL(_ raw: String) -> String {
        guard var comps = URLComponents(string: raw) else { return raw }
        if comps.password != nil { comps.password = "REDACTED" }
        if let items = comps.queryItems {
            comps.queryItems = items.map { item in
                let lower = item.name.lowercased()
                if lower.contains("token") || lower.contains("key") || lower.contains("secret") || lower.contains("auth") || lower.contains("pass") {
                    return URLQueryItem(name: item.name, value: "REDACTED")
                }
                return item
            }
        }
        return comps.string ?? raw
    }

    static func isOperatorOAuthServer(_ obj: [String: JSONValue]) -> Bool {
        if obj["enabled"]?.bool == false { return false }
        guard obj["auth"]?.string == "oauth" else { return false }
        if obj["oauth"]?["identity"]?.string == "per-requester" { return false }
        if RosterText.trimmed(obj["oauth"]?["authProfileId"]) != nil { return false }
        return true
    }

    /// Re-enabling deletes `enabled` (`null`) for canonical enabled-by-default OpenClaw config shape.
    static func toggleServerPatch(name: String, enabled: Bool) -> JSONValue {
        .object([
            "mcp": .object([
                "servers": .object([
                    name: .object(["enabled": enabled ? .null : .bool(false)]),
                ]),
            ]),
        ])
    }

    /// Computes `replacePaths` for removing an MCP server so array subfields (e.g. `args`) pass `rejectDestructiveArrayPatchWithoutIntent`.
    static func removeServerReplacePaths(name: String, existingObj: [String: JSONValue]?) -> [String] {
        var paths = ["mcp.servers.\(name)"]
        if let existingObj {
            for (k, v) in existingObj where v.array != nil {
                paths.append("mcp.servers.\(name).\(k)")
            }
        }
        return paths
    }
}

// MARK: - Channels & Pairing Support

nonisolated enum OpenClawChannelsSupport {
    struct PairingRequest: Identifiable, Hashable, Sendable {
        var id: String
        var channel: String
        var channelLabel: String
        var accountId: String
        var accountLabel: String?
        var senderId: String
        /// Field name label on the wire (e.g. `"telegramUserId"`), NOT the user's name!
        var senderLabel: String
        var notifySupported: Bool
        var metadata: [String: String]
        var createdAt: String?
        var expiresAt: String?
    }

    struct PairingSnapshot: Sendable {
        var requests: [PairingRequest]
        var commandOwnerConfigured: Bool
        var pendingLimit: Int?
        var ttlMs: Int?
    }

    static func parsePairingSnapshot(_ payload: JSONValue) -> PairingSnapshot {
        let requests: [PairingRequest] = (payload["requests"]?.array ?? []).compactMap { req in
            guard let reqId = RosterText.trimmed(req["requestId"]),
                  let ch = RosterText.trimmed(req["channel"]),
                  let aid = RosterText.trimmed(req["accountId"]) else { return nil }
            var meta: [String: String] = [:]
            if let m = req["metadata"]?.object {
                for (k, v) in m {
                    if let s = v.string { meta[k] = s }
                }
            }
            return PairingRequest(
                id: reqId,
                channel: ch,
                channelLabel: RosterText.trimmed(req["channelLabel"]) ?? ch.capitalized,
                accountId: aid,
                accountLabel: RosterText.trimmed(req["accountLabel"]),
                senderId: RosterText.trimmed(req["senderId"]) ?? reqId,
                senderLabel: RosterText.trimmed(req["senderLabel"]) ?? "senderId",
                notifySupported: req["notifySupported"]?.bool ?? false,
                metadata: meta,
                createdAt: RosterText.trimmed(req["createdAt"]),
                expiresAt: RosterText.trimmed(req["expiresAt"])
            )
        }
        return PairingSnapshot(
            requests: requests,
            commandOwnerConfigured: payload["commandOwnerConfigured"]?.bool ?? true,
            pendingLimit: payload["limits"]?["pendingPerAccount"]?.int,
            ttlMs: payload["limits"]?["ttlMs"]?.int
        )
    }

    static func buildPairingApproveParams(
        request: PairingRequest,
        notify: Bool,
        bootstrapCommandOwner: Bool
    ) -> JSONValue {
        var p: [String: JSONValue] = [
            "channel": .string(request.channel),
            "accountId": .string(request.accountId),
            "requestId": .string(request.id),
        ]
        if request.notifySupported {
            p["notify"] = .bool(notify)
        }
        if bootstrapCommandOwner {
            p["bootstrapCommandOwner"] = .bool(true)
        }
        return .object(p)
    }

    static func buildWhatsAppStartParams(accountId: String?, linked: Bool, forceOverride: Bool? = nil) -> JSONValue {
        var p: [String: JSONValue] = [
            "channel": .string("whatsapp"),
            "force": .bool(forceOverride ?? linked),
        ]
        if let accountId, !accountId.isEmpty { p["accountId"] = .string(accountId) }
        return .object(p)
    }

    static func buildWhatsAppWaitParams(
        accountId: String?,
        sessionKey: String?,
        currentQrDataUrl: String?,
        timeoutMs: Int = 120_000
    ) -> JSONValue {
        var p: [String: JSONValue] = [
            "channel": .string("whatsapp"),
            "timeoutMs": .number(Double(timeoutMs)),
        ]
        if let sessionKey, !sessionKey.isEmpty { p["sessionKey"] = .string(sessionKey) }
        if let accountId, !accountId.isEmpty { p["accountId"] = .string(accountId) }
        if let qr = currentQrDataUrl, qr.hasPrefix("data:image/png;base64,"), qr.count <= 16_384 {
            p["currentQrDataUrl"] = .string(qr)
        }
        return .object(p)
    }
}
