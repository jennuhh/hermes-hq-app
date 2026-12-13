// OpenClaw-native Exec Approvals, Standing Grants, Pending Queue & History screen:
// - Pending: hydrates `exec.approval.list`, `plugin.approval.list`, `openclaw.approval.list` + live WS events + `approval.resolve`
// - Policy: Gateway (`exec.approvals.{get,set}`) & connected Nodes (`exec.approvals.node.{get,set}`), preserves unset defaults,
//   per-agent overrides & allowlists (`allowlist`, `mcpTools`), and `tools.exec.node` binding
// - Standing Grants: Active vs Expired (`expiresAtMs <= now`) vs Revoked + exact `outcome`
// - History: `kind` filter, full `presentation`/`source`/`resolver`/`resolvedAtMs`, `nextCursor` pagination.
//
// [openclaw-look] The page is laid out once from the look kit (OpenClawLookKit.swift): three tabs (Pending, Security
// Policy, Approvals), where Approvals holds the standing grants and the history as the web page does. The words for
// states, decisions and reasons are the web page's.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawExecApprovalsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawExecApprovalsModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.approvals, identifier: "openclaw.approvals.page", OpenClawExecApprovalsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawExecApprovalsModel {
    enum Tab: String, CaseIterable, Identifiable {
        case pending = "Pending"
        case policy = "Security Policy"
        /// Standing grants and the approval history, one under the other (the web's whole Approvals page).
        case approvals = "Approvals"
        var id: String { rawValue }
    }

    struct PendingItem: Identifiable, Hashable {
        var id: String
        var kind: String // "exec" | "plugin" | "system-agent"
        var title: String
        var detail: String
        var agentId: String?
        var severity: String?
        var scopeSummary: String?
        var expiresAtMs: Double?
        var allowedDecisions: [String]
        /// The session that asked (`sourceSessionKey`), and the folder an exec request runs in.
        var sessionKey: String?
        var cwd: String?

        var canAllowAlways: Bool {
            if kind == "system-agent" { return false }
            if allowedDecisions.isEmpty { return true }
            return allowedDecisions.contains("allow-always")
        }
    }

    struct NodeChoice: Identifiable, Hashable {
        var id: String // "" for Gateway, else nodeId
        var label: String
    }

    struct AllowlistPattern: Identifiable, Hashable {
        var id: String
        var pattern: String
        var argPattern: String?
        var source: String?
    }

    struct GrantRow: Identifiable, Hashable {
        var id: String
        var command: String
        var agentId: String
        var cwd: String?
        var cronJobName: String?
        var cronJobId: String?
        var createdAtMs: Double?
        var expiresAtMs: Double?
        var lastUsedAtMs: Double?
        var useCount: Int
        var revokedAtMs: Double?
        var revokedBy: String?

        var isRevoked: Bool { revokedAtMs != nil }
        /// The automation the grant belongs to, as the web names it (`cronJobName ?? cronJobId`).
        var automation: String? { cronJobName ?? cronJobId }
        func isExpired(nowMs: Double = Date().timeIntervalSince1970 * 1000) -> Bool {
            guard let exp = expiresAtMs else { return false }
            return exp <= nowMs
        }
        func isActive(nowMs: Double = Date().timeIntervalSince1970 * 1000) -> Bool {
            !isRevoked && !isExpired(nowMs: nowMs)
        }
    }

    struct HistoryRow: Identifiable, Hashable {
        var id: String
        var kind: String
        var status: String
        var decision: String?
        var reason: String
        var commandOrTitle: String
        var detail: String?
        var agentId: String?
        var sessionKey: String?
        var resolverLabel: String?
        var resolvedAtMs: Double?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .pending { didSet { tabPicked = true } }
    /// The tab has been picked (by the person, or by the first load below), so a later load leaves it alone.
    @ObservationIgnored private var tabPicked = false
    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?

    // Pending inbox
    var pendingItems: [PendingItem] = []
    var pendingError: String?
    var loadingPending = false
    @ObservationIgnored private var pendingToken = 0
    var grantExpiryDaysText = ""
    /// The days typed on one request's card (each card that offers Always allow has its own field).
    var grantExpiryDays: [String: String] = [:]
    /// The grant being revoked, so its button can say so.
    var revokingGrantId: String?

    // Policy (Gateway or connected Node)
    var nodeChoices: [NodeChoice] = [NodeChoice(id: "", label: "Gateway (Default)")]
    var selectedNodeId = "" // "" = gateway
    var policyLoaded = false
    var policyPath = ""
    var policyExists = false
    var policyBaseHash: String?
    var fileObject: [String: JSONValue] = ["version": .number(1)]
    var isHostNativeNodePolicy = false
    var nativeDefaultAction = "ask"
    var nativeRulesCount = 0
    // Explicit choices (`__inherit__` keeps key omitted from `file.defaults`!)
    var securityChoice = OpenClawExecPolicyBuilder.inheritSentinel
    var askChoice = OpenClawExecPolicyBuilder.inheritSentinel
    var askFallbackChoice = OpenClawExecPolicyBuilder.inheritSentinel
    var autoAllowSkillsChoice = OpenClawExecPolicyBuilder.inheritSentinel
    var resolvedSecurity = "allowlist"
    var resolvedAsk = "on-miss"
    var resolvedAskFallback = "deny"
    var resolvedAutoAllowSkills = false

    // Per-agent allowlist inside `file.agents[selectedPolicyAgentId]`
    var policyAgentIds: [String] = ["main"]
    var selectedPolicyAgentId = "main"
    var newAllowlistPattern = ""
    var newAllowlistArgPattern = ""

    // Exec Node Binding (`tools.exec.node`)
    var execNodeBinding = ""
    var configBaseHash: String?

    // Standing grants
    var grants: [GrantRow] = []
    var grantsError: String?

    // History with kind filter & cursor pagination
    var historyKindFilter = "all" { // all | exec | plugin | system-agent
        didSet {
            guard historyKindFilter != oldValue else { return }
            history = []
            historyNextCursor = nil
        }
    }
    @ObservationIgnored private var historyToken = 0
    var loadingHistory = false
    var history: [HistoryRow] = []
    var historyNextCursor: String?
    var historyError: String?
    var loadingMoreHistory = false

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "exec.approvals.set")
    }

    var canApprove: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.approvals", method: "approval.resolve")
    }

    var currentAgentAllowlist: [AllowlistPattern] {
        let agents = fileObject["agents"]?.object ?? [:]
        let raw = agents[selectedPolicyAgentId]?["allowlist"]?.array ?? []
        return raw.enumerated().compactMap { idx, item in
            guard let pat = item["pattern"]?.string, !pat.isEmpty else { return nil }
            return AllowlistPattern(
                id: item["id"]?.string ?? "\(idx):\(pat)",
                pattern: pat,
                argPattern: RosterText.trimmed(item["argPattern"]),
                source: RosterText.trimmed(item["source"])
            )
        }
    }

    // MARK: Loading

    func load() async {
        loading = true
        errorMessage = nil
        grantsError = nil
        historyError = nil
        defer { loading = false }

        await loadPending()
        // The first load with nothing waiting opens on Approvals (standing grants and the history), not on an
        // empty Pending tab. Once a tab has been picked it stays.
        if !tabPicked {
            if pendingItems.isEmpty && pendingError == nil { tab = .approvals } else { tabPicked = true }
        }
        await loadNodesAndAgents()
        await loadPolicy()
        await loadGrants()
        await loadHistory(append: false)
    }

    func loadPending() async {
        pendingToken += 1
        let token = pendingToken
        loadingPending = true
        defer { if token == pendingToken { loadingPending = false } }
        var failures: [String] = []
        var collected: [PendingItem] = []
        let sources: [(method: String, kind: String)] = [
            ("exec.approval.list", "exec"),
            ("plugin.approval.list", "plugin"),
            ("openclaw.approval.list", "system-agent"),
        ]
        for src in sources {
            if let h = handshake, h.isPopulated, !h.supportsMethod(src.method) { continue }
            let res: JSONValue
            do {
                res = try await client.openClawNativeRequest(src.method, params: .object([:]), timeout: .seconds(12))
            } catch {
                failures.append(src.kind)
                continue
            }
            let arr = res.array ?? res["items"]?.array ?? res["approvals"]?.array ?? []
            for raw in arr {
                if let item = Self.parsePending(raw, defaultKind: src.kind) {
                    collected.append(item)
                }
            }
        }
        guard token == pendingToken, !Task.isCancelled else { return }
        pendingError = failures.isEmpty ? nil : "Couldn’t check pending requests for \(failures.joined(separator: ", "))."
        pendingItems = collected.sorted { ($0.expiresAtMs ?? .greatestFiniteMagnitude) < ($1.expiresAtMs ?? .greatestFiniteMagnitude) }
        let waiting = Set(collected.map(\.id))
        grantExpiryDays = grantExpiryDays.filter { waiting.contains($0.key) }
    }

    private func loadNodesAndAgents() async {
        if let nodesRes = try? await client.openClawNativeRequest("node.list", params: .object([:]), timeout: .seconds(10)) {
            let arr = nodesRes["nodes"]?.array ?? nodesRes.array ?? []
            var choices = [NodeChoice(id: "", label: "Gateway (Default)")]
            for n in arr {
                guard let id = RosterText.trimmed(n["nodeId"] ?? n["id"]) else { continue }
                let label = RosterText.trimmed(n["displayName"] ?? n["name"]) ?? id
                choices.append(NodeChoice(id: id, label: "Node: \(label)"))
            }
            nodeChoices = choices
        }
        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            let ids = (agentsRes["agents"]?.array ?? []).compactMap { $0["id"]?.string }.filter { !$0.isEmpty }
            if !ids.isEmpty {
                policyAgentIds = ids
                if !ids.contains(selectedPolicyAgentId) {
                    selectedPolicyAgentId = agentsRes["defaultId"]?.string ?? ids[0]
                }
            }
        }
        if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(10)) {
            configBaseHash = snap.hash
            execNodeBinding = RosterText.trimmed(snap.effectiveConfig["tools"]?["exec"]?["node"]) ?? ""
        }
    }

    func loadPolicy() async {
        policyLoaded = false
        policyPath = ""
        policyExists = false
        policyBaseHash = nil
        fileObject = ["version": .number(1)]
        isHostNativeNodePolicy = false
        nativeDefaultAction = "ask"
        nativeRulesCount = 0
        securityChoice = OpenClawExecPolicyBuilder.inheritSentinel
        askChoice = OpenClawExecPolicyBuilder.inheritSentinel
        askFallbackChoice = OpenClawExecPolicyBuilder.inheritSentinel
        autoAllowSkillsChoice = OpenClawExecPolicyBuilder.inheritSentinel

        do {
            let res: JSONValue
            if selectedNodeId.isEmpty {
                res = try await client.openClawNativeRequest("exec.approvals.get", params: .object([:]), timeout: .seconds(15))
            } else {
                res = try await client.openClawNativeRequest("exec.approvals.node.get", params: .object([
                    "nodeId": .string(selectedNodeId),
                ]), timeout: .seconds(15))
            }

            // Detect host-native macOS node snapshot (`"enabled"` present without `file`)
            if !selectedNodeId.isEmpty, res["enabled"]?.bool != nil, res["file"]?.object == nil {
                isHostNativeNodePolicy = true
                policyBaseHash = res["hash"]?.string ?? res["baseHash"]?.string
                nativeDefaultAction = res["defaultAction"]?.string ?? "ask"
                nativeRulesCount = res["rules"]?.array?.count ?? 0
                policyLoaded = true
                return
            }

            isHostNativeNodePolicy = false
            policyPath = res["path"]?.string ?? ""
            policyExists = res["exists"]?.bool ?? false
            policyBaseHash = res["hash"]?.string
            fileObject = res["file"]?.object ?? ["version": .number(1)]

            let resolved = res["resolvedDefaults"]?.object ?? [:]
            resolvedSecurity = resolved["security"]?.string ?? "allowlist"
            resolvedAsk = resolved["ask"]?.string ?? "on-miss"
            resolvedAskFallback = resolved["askFallback"]?.string ?? "deny"
            resolvedAutoAllowSkills = resolved["autoAllowSkills"]?.bool ?? false

            // Read ONLY explicitly set keys from `file.defaults` so untouched keys remain inherited!
            let explicit = fileObject["defaults"]?.object ?? [:]
            securityChoice = explicit["security"]?.string ?? OpenClawExecPolicyBuilder.inheritSentinel
            askChoice = explicit["ask"]?.string ?? OpenClawExecPolicyBuilder.inheritSentinel
            askFallbackChoice = explicit["askFallback"]?.string ?? OpenClawExecPolicyBuilder.inheritSentinel
            if let explicitAuto = explicit["autoAllowSkills"]?.bool {
                autoAllowSkillsChoice = explicitAuto ? "on" : "off"
            } else {
                autoAllowSkillsChoice = OpenClawExecPolicyBuilder.inheritSentinel
            }
            policyLoaded = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadGrants() async {
        do {
            let g = try await client.openClawNativeRequest("exec.approval.grants.list", params: .object(["limit": .number(100)]), timeout: .seconds(15))
            grants = (g["grants"]?.array ?? []).compactMap { row in
                guard let id = row["grantId"]?.string, !id.isEmpty else { return nil }
                return GrantRow(
                    id: id,
                    command: row["command"]?.string ?? id,
                    agentId: row["agentId"]?.string ?? "",
                    cwd: RosterText.trimmed(row["cwd"]),
                    cronJobName: RosterText.trimmed(row["cronJobName"]),
                    cronJobId: RosterText.trimmed(row["cronJobId"]),
                    createdAtMs: row["createdAtMs"]?.double,
                    expiresAtMs: row["expiresAtMs"]?.double,
                    lastUsedAtMs: row["lastUsedAtMs"]?.double,
                    useCount: row["useCount"]?.int ?? 0,
                    revokedAtMs: row["revokedAtMs"]?.double,
                    revokedBy: RosterText.trimmed(row["revokedBy"])
                )
            }
            grantsError = nil
        } catch {
            grantsError = OpenClawErrors.message(for: error)
        }
    }

    func loadHistory(append: Bool) async {
        if append && (loadingHistory || historyNextCursor == nil) { return }
        historyToken += 1
        let token = historyToken
        let kind = historyKindFilter
        loadingMoreHistory = append
        loadingHistory = true
        historyError = nil
        defer {
            if token == historyToken {
                loadingMoreHistory = false
                loadingHistory = false
            }
        }

        var params: [String: JSONValue] = ["limit": .number(40)]
        if historyKindFilter != "all" {
            params["kind"] = .string(historyKindFilter)
        }
        if append, let cursor = historyNextCursor, !cursor.isEmpty {
            params["cursor"] = .string(cursor)
        }
        do {
            let h = try await client.openClawNativeRequest("approval.history", params: .object(params), timeout: .seconds(15))
            guard token == historyToken, kind == historyKindFilter else { return }
            let rows: [HistoryRow] = (h["items"]?.array ?? []).compactMap { row in
                guard let id = row["id"]?.string, !id.isEmpty else { return nil }
                let pres = row["presentation"]
                let cmdOrTitle = RosterText.trimmed(pres?["commandText"])
                    ?? RosterText.trimmed(pres?["title"])
                    ?? RosterText.trimmed(row["request"]?["command"])   // an older gateway: the request's own words
                    ?? RosterText.trimmed(row["kind"])
                    ?? id
                let detail = RosterText.trimmed(pres?["description"])
                let sourceAgent = RosterText.trimmed(row["source"]?["agentId"])
                let resolver = RosterText.trimmed(row["resolver"]?["label"]) ?? RosterText.trimmed(row["resolver"]?["kind"])
                return HistoryRow(
                    id: id,
                    kind: row["kind"]?.string ?? "exec",
                    status: row["status"]?.string ?? "unknown",
                    decision: RosterText.trimmed(row["decision"]),
                    reason: row["reason"]?.string ?? "",
                    commandOrTitle: cmdOrTitle,
                    detail: detail,
                    agentId: sourceAgent,
                    sessionKey: RosterText.trimmed(row["source"]?["sessionKey"]),
                    resolverLabel: resolver,
                    resolvedAtMs: row["resolvedAtMs"]?.double
                )
            }
            if append {
                let seen = Set(history.map(\.id))
                history.append(contentsOf: rows.filter { !seen.contains($0.id) })
            } else {
                history = rows
            }
            historyNextCursor = RosterText.trimmed(h["nextCursor"])
            historyError = nil
        } catch {
            guard token == historyToken, kind == historyKindFilter else { return }
            historyError = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Actions

    func resolvePending(_ item: PendingItem, decision: String) async {
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }

        var params: [String: JSONValue] = [
            "id": .string(item.id),
            "kind": .string(item.kind),
            "decision": .string(decision),
        ]
        let typedDays = grantExpiryDays[item.id] ?? grantExpiryDaysText
        if decision == "allow-always", item.kind == "exec",
           let days = Int(typedDays.trimmingCharacters(in: .whitespacesAndNewlines)),
           days >= 1, days <= 3650 {
            params["grantExpiresInDays"] = .number(Double(days))
        }
        do {
            let res = try await client.openClawNativeRequest("approval.resolve", params: .object(params), timeout: .seconds(20))
            if res["applied"]?.bool == false {
                noticeMessage = "Approval was already resolved elsewhere."
            } else {
                noticeMessage = "Recorded: \(Self.decisionWord(decision))."
            }
            await loadPending()
            await loadHistory(append: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    @discardableResult
    func savePolicy() async -> Bool {
        guard policyLoaded else {
            errorMessage = "Load the target approval policy before saving."
            return false
        }
        guard !isHostNativeNodePolicy else {
            errorMessage = "Host-native macOS node approval rules are managed on the host Mac."
            return false
        }
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }

        let updatedFile = OpenClawExecPolicyBuilder.buildUpdatedFile(
            existingFile: fileObject,
            securityChoice: securityChoice,
            askChoice: askChoice,
            askFallbackChoice: askFallbackChoice,
            autoAllowSkillsChoice: autoAllowSkillsChoice
        )
        var params: [String: JSONValue] = ["file": .object(updatedFile)]
        if policyExists, let policyBaseHash, !policyBaseHash.isEmpty {
            params["baseHash"] = .string(policyBaseHash)
        }
        let method: String
        if selectedNodeId.isEmpty {
            method = "exec.approvals.set"
        } else {
            method = "exec.approvals.node.set"
            params["nodeId"] = .string(selectedNodeId)
        }
        do {
            let res = try await client.openClawNativeRequest(method, params: .object(params), timeout: .seconds(20))
            policyBaseHash = res["hash"]?.string ?? policyBaseHash
            if let freshFile = res["file"]?.object {
                fileObject = freshFile
            } else {
                fileObject = updatedFile
            }
            policyExists = true
            noticeMessage = "Exec approval policy saved."
            return true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            return false
        }
    }

    func addAllowlistPattern() async {
        guard policyLoaded else { return }
        let pat = newAllowlistPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pat.isEmpty else { return }
        let argPat = newAllowlistArgPattern.trimmingCharacters(in: .whitespacesAndNewlines)

        let previousFile = fileObject
        let previousPattern = newAllowlistPattern
        let previousArg = newAllowlistArgPattern

        var agents = fileObject["agents"]?.object ?? [:]
        var agentObj = agents[selectedPolicyAgentId]?.object ?? [:]
        var list = agentObj["allowlist"]?.array ?? []
        var entry: [String: JSONValue] = ["pattern": .string(pat)]
        if !argPat.isEmpty { entry["argPattern"] = .string(argPat) }
        list.append(.object(entry))
        agentObj["allowlist"] = .array(list)
        agents[selectedPolicyAgentId] = .object(agentObj)
        fileObject["agents"] = .object(agents)
        newAllowlistPattern = ""
        newAllowlistArgPattern = ""
        let ok = await savePolicy()
        if !ok {
            fileObject = previousFile
            newAllowlistPattern = previousPattern
            newAllowlistArgPattern = previousArg
        }
    }

    func removeAllowlistPattern(_ item: AllowlistPattern) async {
        guard policyLoaded else { return }
        let previousFile = fileObject

        var agents = fileObject["agents"]?.object ?? [:]
        var agentObj = agents[selectedPolicyAgentId]?.object ?? [:]
        var list = agentObj["allowlist"]?.array ?? []
        list.removeAll { row in
            (row["id"]?.string == item.id) || (row["pattern"]?.string == item.pattern && RosterText.trimmed(row["argPattern"]) == item.argPattern)
        }
        agentObj["allowlist"] = .array(list)
        agents[selectedPolicyAgentId] = .object(agentObj)
        fileObject["agents"] = .object(agents)
        let ok = await savePolicy()
        if !ok {
            fileObject = previousFile
        }
    }

    func saveExecNodeBinding(_ nodeId: String) async {
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }
        let val: JSONValue = nodeId.isEmpty ? .null : .string(nodeId)
        let patchObj: JSONValue = .object(["tools": .object(["exec": .object(["node": val])])])
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patchObj,
                note: "exec: set tools.exec.node",
                baseHash: configBaseHash
            )
            execNodeBinding = nodeId
            noticeMessage = nodeId.isEmpty ? "Cleared default exec node binding." : "Bound default exec node to \(nodeId)."
            await loadNodesAndAgents()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func revokeGrant(_ grant: GrantRow) async {
        saving = true
        revokingGrantId = grant.id
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false; revokingGrantId = nil }
        do {
            let res = try await client.openClawNativeRequest("exec.approval.grants.revoke", params: .object([
                "grantId": .string(grant.id),
            ]), timeout: .seconds(15))
            switch res["outcome"]?.string {
            case "already-revoked": noticeMessage = "Grant was already revoked."
            case "not-found": noticeMessage = "Grant was no longer present on the gateway."
            default: noticeMessage = "Revoked standing grant."
            }
            await loadGrants()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Parsers & Formatters

    private static func parsePending(_ raw: JSONValue, defaultKind: String) -> PendingItem? {
        guard let id = raw["id"]?.string, !id.isEmpty else { return nil }
        let kind = raw["kind"]?.string ?? defaultKind
        let req = raw["request"] ?? raw
        let pres = raw["presentation"]
        let title = RosterText.trimmed(pres?["commandText"])
            ?? RosterText.trimmed(pres?["title"])
            ?? RosterText.trimmed(req["command"])
            ?? RosterText.trimmed(req["title"])
            ?? id
        let detail = RosterText.trimmed(pres?["description"])
            ?? RosterText.trimmed(req["description"])
            ?? RosterText.trimmed(req["cwd"])
            ?? ""
        let scopeSummary: String? = {
            guard let sc = (raw["scope"] ?? pres?["scope"])?.object, let sk = sc["kind"]?.string else { return nil }
            // The web card's plain-words scope lines.
            let target = sc["target"]?.string ?? ""
            switch sk {
            case "payment":
                return "Pays \(sc["amount"]?.string ?? "") \(sc["currency"]?.string ?? "") to \(target)"
            case "message-send":
                guard let count = sc["recipientCount"]?.int else { return "Sends a message via \(target.isEmpty ? "a channel" : target)" }
                return "Sends to \(count) recipient(s) via \(target)"
            case "external-post":
                return "Posts externally to \(target)"
            case "standing-grant":
                let automation = sc["automation"]?.string ?? sc["command"]?.string ?? "this automation"
                if let days = sc["expiresInDays"]?.int {
                    return "Always allow runs this exact command for \"\(automation)\" without asking, for \(days) days (revocable)"
                }
                return "Always allow runs this exact command for \"\(automation)\" without asking, until revoked (revocable)"
            default: return sk
            }
        }()
        return PendingItem(
            id: id,
            kind: kind,
            title: title,
            detail: detail,
            agentId: RosterText.trimmed(req["agentId"] ?? raw["source"]?["agentId"]),
            severity: RosterText.trimmed(req["severity"] ?? pres?["severity"]),
            scopeSummary: scopeSummary,
            expiresAtMs: raw["expiresAtMs"]?.double,
            allowedDecisions: (raw["allowedDecisions"]?.array ?? []).compactMap(\.string),
            sessionKey: RosterText.trimmed(raw["sourceSessionKey"] ?? req["sessionKey"] ?? raw["source"]?["sessionKey"]),
            cwd: RosterText.trimmed(req["cwd"])
        )
    }

    // MARK: The web page's words

    static func kindWord(_ kind: String) -> String {
        switch kind {
        case "exec": "Exec"
        case "plugin": "Plugin"
        case "system-agent": "System agent"
        default: kind.capitalized
        }
    }

    static func decisionWord(_ decision: String) -> String {
        switch decision {
        case "allow-once": "Allow once"
        case "allow-always": "Always allow"
        case "deny": "Deny"
        default: decision.capitalized
        }
    }

    static func reasonWord(_ reason: String) -> String {
        switch reason {
        case "user": "User decision"
        case "timeout": "Timed out"
        case "malformed-verdict": "Malformed verdict"
        case "no-route": "No route"
        case "run-aborted": "Run aborted"
        case "gateway-restart": "Gateway restart"
        case "storage-corrupt": "Storage corrupt"
        default: reason
        }
    }

    /// "1m 42s", "48s", "2h 5m": what is left before a request runs out; nil once it has.
    static func timeLeft(untilMs ms: Double?, now: Date = Date()) -> String? {
        guard let ms, ms > 0 else { return nil }
        let left = Int((ms / 1000 - now.timeIntervalSince1970).rounded(.down))
        guard left > 0 else { return nil }
        if left >= 3600 { return "\(left / 3600)h \((left % 3600) / 60)m" }
        if left >= 60 { return "\(left / 60)m \(String(format: "%02d", left % 60))s" }
        return "\(left)s"
    }

    static func formatRelativeMs(_ ms: Double?) -> String? {
        guard let ms, ms > 0 else { return nil }
        let secs = ms > 10_000_000_000 ? ms / 1000.0 : ms
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: Date(timeIntervalSince1970: secs), relativeTo: Date())
    }
}

// MARK: - Page

struct OpenClawExecApprovalsView: View {
    @Bindable var model: OpenClawExecApprovalsModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    /// Pending | Security Policy | Approvals. In the look, underline tabs with the waiting count beside Pending. With
    /// it off, iOS's segments: the kit draws loose capsules whenever a count is given, so Native folds the count into
    /// the title ("Pending 2") and passes none.
    private var tabs: some View {
        let look = OCLook.on
        let waiting = model.pendingItems.count
        let count: ((OpenClawExecApprovalsModel.Tab) -> Int?)? = look ? { $0 == .pending && waiting > 0 ? waiting : nil } : nil
        return OCTabs(OpenClawExecApprovalsModel.Tab.allCases, selection: $model.tab, identifier: "openclaw.approvals.tabs",
                      count: count,
                      title: { tab in !look && tab == .pending && waiting > 0 ? "\(tab.rawValue) \(waiting.formatted())" : tab.rawValue })
    }

    var body: some View {
        OCPage {
            ApprovalsHead(wide: wide, loading: model.loading) { Task { await model.load() } }
            if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
            if let err = model.errorMessage { OCNotice(err, tone: .bad) }
            tabs
            switch model.tab {
            case .pending: ApprovalsPendingTab(model: model, wide: wide)
            case .policy: ApprovalsPolicyTab(model: model, wide: wide)
            case .approvals: ApprovalsLedgerTab(model: model, wide: wide)
            }
        }
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: [
            "exec.approval.requested", "exec.approval.resolved",
            "plugin.approval.requested", "plugin.approval.resolved", "plugin.approval.removed",
            "openclaw.approval.requested", "openclaw.approval.resolved",
        ]) { _ in
            await model.loadPending()
        }
    }
}

/// Help and the refresh button in a wide pane.
private struct ApprovalsHead: View {
    var wide: Bool
    var loading: Bool
    var refresh: () -> Void

    private static let docs = URL(string: "https://docs.openclaw.ai/tools/exec-approvals")

    var body: some View {
        OCPageHead(subtitle: "Review terminal, plugin, and system agent requests, newest first.",
                   learnMore: Self.docs) {
            if wide {
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .ocButton(.secondary, iconOnly: true)
                .disabled(loading)
                .accessibilityLabel("Refresh")
                .accessibilityIdentifier("openclaw.approvals.refresh")
            }
        }
    }
}

/// A sentence in the middle of a card: every empty state on this page.
private struct ApprovalsEmptyLine: View {
    var text: String

    var body: some View {
        Text(text)
            .font(Font.hq(.footnote))
            .foregroundStyle(Color.hqLabel2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(20))
    }
}

/// A section's name with its hint under it and a control at the right, above a card the page draws itself.
private struct ApprovalsSectionHead<Trailing: View>: View {
    var title: String
    var hint: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .center, spacing: dp(8)) {
                OCLabel(title)
                Spacer(minLength: 0)
                trailing
            }
            if let hint { OCHint(hint) }
        }
        .padding(.horizontal, dp(OCLook.on ? 2 : 16))
    }
}

/// A table's column name: small caps in the look, a small grey word with it off.
private struct ApprovalsColumnName: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        let look = OCLook.on
        Text(look ? text.uppercased() : text)
            .font(Font.hq(.caption2, weight: .semibold))
            .tracking(look ? 0.8 : 0)
            .foregroundStyle(Color.hqLabel2)
            .lineLimit(1)
    }
}

private extension View {
    /// A table cell: `width` points wide, or sharing what is left.
    @ViewBuilder func approvalsCell(_ width: CGFloat?) -> some View {
        if let width { frame(width: dp(width), alignment: .leading) } else { frame(maxWidth: .infinity, alignment: .leading) }
    }

    func approvalsTableRow() -> some View {
        padding(.horizontal, dp(16)).padding(.vertical, dp(10)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pending

private struct ApprovalsPendingTab: View {
    @Bindable var model: OpenClawExecApprovalsModel
    var wide: Bool

    var body: some View {
        if !model.canApprove {
            OCNotice("Read-only. Deciding approvals needs the operator.approvals (or operator.admin) permission. You can still see what is waiting.",
                     tone: .warn, systemImage: "lock")
                .accessibilityIdentifier("openclaw.approvals.readonly")
        }
        if let error = model.pendingError {
            OCNotice(error, tone: .bad) {
                Button("Try Again") { Task { await model.loadPending() } }.ocButton().disabled(model.loadingPending)
            }
        }
        if model.pendingItems.isEmpty {
            if model.pendingError == nil {
                ApprovalsEmptyLine(text: model.loadingPending ? "Loading…" : "No pending requests.")
                    .ocCardBack()
            }
        } else if wide {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: dp(12), alignment: .top), GridItem(.flexible(), alignment: .top)],
                      alignment: .leading, spacing: dp(12)) {
                ForEach(model.pendingItems) { item in ApprovalsPendingCard(model: model, item: item) }
            }
        } else {
            ForEach(model.pendingItems) { item in ApprovalsPendingCard(model: model, item: item) }
        }
        Text("New requests show up here as they arrive.")
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
            .frame(maxWidth: .infinity)
    }
}

/// One waiting request, as the web's approval card: what kind, how long is left, the command, who asked, the buttons.
private struct ApprovalsPendingCard: View {
    @Bindable var model: OpenClawExecApprovalsModel
    var item: OpenClawExecApprovalsModel.PendingItem

    private var eyebrow: String { "\(OpenClawExecApprovalsModel.kindWord(item.kind)) approval needed" }

    /// Who asked and where: "Approval requested by session main · otto · /Users/me/agents/otto".
    private var requester: String {
        var parts: [String] = []
        if item.kind == "exec" {
            if let session = item.sessionKey { parts.append("Approval requested by session \(session)") }
            if let agent = item.agentId { parts.append(agent) }
        } else {
            if let agent = item.agentId { parts.append(agent) }
            if let session = item.sessionKey { parts.append(session) }
        }
        if let cwd = item.cwd { parts.append(cwd) }
        if !item.detail.isEmpty, item.detail != item.cwd { parts.append(item.detail) }
        return parts.joined(separator: " · ")
    }

    private var offersDays: Bool { item.kind == "exec" && item.canAllowAlways }

    private var days: Binding<String> {
        Binding(get: { model.grantExpiryDays[item.id] ?? "" }, set: { model.grantExpiryDays[item.id] = $0 })
    }

    var body: some View {
        let locked = model.saving || !model.canApprove
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous)
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .center, spacing: dp(8)) {
                Text(OCLook.on ? eyebrow.uppercased() : eyebrow)
                    .font(Font.hq(.caption2, weight: .semibold))
                    .tracking(OCLook.on ? 0.9 : 0)
                    .foregroundStyle(Color.hqOrange)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                TimelineView(.periodic(from: .now, by: 1)) { moment in
                    if let left = OpenClawExecApprovalsModel.timeLeft(untilMs: item.expiresAtMs, now: moment.date) {
                        OCChip("expires in \(left)", tone: .warn, systemImage: "clock")
                    } else if item.expiresAtMs != nil {
                        OCChip("expired", systemImage: "clock")
                    }
                }
            }
            OCCode(item.title)
            if !requester.isEmpty { OCHint(requester) }
            if let scope = item.scopeSummary {
                Text(scope)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if offersDays {
                HStack(spacing: dp(8)) {
                    OCHint("Always allow for (days, optional)").frame(maxWidth: .infinity, alignment: .leading)
                    TextField("30", text: days)
                        .keyboardType(.numberPad)
                        .ocField(mono: true)
                        .frame(width: dp(76))
                        .accessibilityLabel("Always allow for, in days")
                }
                .disabled(locked)
            }
            HStack(spacing: dp(8)) {
                Button { Task { await model.resolvePending(item, decision: "allow-once") } } label: {
                    Text("Allow once").minimumScaleFactor(0.7)
                }
                .ocButton(.primary, fullWidth: true)
                if item.canAllowAlways {
                    Button { Task { await model.resolvePending(item, decision: "allow-always") } } label: {
                        Text("Always allow").minimumScaleFactor(0.7)
                    }
                    .ocButton(.secondary, fullWidth: true)
                }
                Button { Task { await model.resolvePending(item, decision: "deny") } } label: {
                    Text("Deny").minimumScaleFactor(0.7)
                }
                .ocButton(.danger, fullWidth: true)
            }
            .disabled(locked)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
        .overlay { shape.strokeBorder(Color.hqOrange.opacity(0.32), lineWidth: HQShape.hairline).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openclaw.approvals.pending.\(item.id)")
    }
}

// MARK: - Security Policy

private struct ApprovalsPolicyTab: View {
    @Bindable var model: OpenClawExecApprovalsModel
    var wide: Bool

    var body: some View {
        if wide {
            if !model.isHostNativeNodePolicy { ApprovalsPolicyTiles(model: model) }
            HStack(alignment: .top, spacing: dp(20)) {
                VStack(alignment: .leading, spacing: dp(10)) {
                    ApprovalsSecuritySection(model: model, wide: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: dp(10)) {
                    if !model.isHostNativeNodePolicy { ApprovalsAllowlistSection(model: model, wide: true) }
                    ApprovalsNodeBindingSection(model: model)
                }
                .frame(maxWidth: dp(430), alignment: .leading)
            }
        } else {
            ApprovalsSecuritySection(model: model, wide: false)
            if !model.isHostNativeNodePolicy { ApprovalsAllowlistSection(model: model, wide: false) }
            ApprovalsNodeBindingSection(model: model)
        }
    }
}

/// The values in effect (a wide pane only: on a phone each menu's "Inherit (value)" says the same).
private struct ApprovalsPolicyTiles: View {
    var model: OpenClawExecApprovalsModel

    private func inEffect(_ choice: String, _ resolved: String) -> String {
        choice == OpenClawExecPolicyBuilder.inheritSentinel ? resolved : choice
    }

    private var skillsOn: Bool {
        model.autoAllowSkillsChoice == OpenClawExecPolicyBuilder.inheritSentinel
            ? model.resolvedAutoAllowSkills : model.autoAllowSkillsChoice == "on"
    }

    var body: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            OCStat("Effective exec policy", value: inEffect(model.securityChoice, model.resolvedSecurity))
            OCStat("Prompt", value: inEffect(model.askChoice, model.resolvedAsk))
            OCStat("Unattended", value: inEffect(model.askFallbackChoice, model.resolvedAskFallback))
            OCStat("Skill binaries", value: skillsOn ? "auto-allow" : "ask", tone: skillsOn ? .ok : .neutral)
            OCStat("Allowlist rules", value: model.currentAgentAllowlist.count.formatted())
        }
    }
}

/// A menu in a row or beside a section's name: the pick in a field's box.
private struct ApprovalsMenu: View {
    var label: String
    var options: [(title: String, value: String)]
    @Binding var selection: String

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options.indices, id: \.self) { index in Text(options[index].title).tag(options[index].value) }
            }
        } label: {
            OCMenuLabel(text: options.first(where: { $0.value == selection })?.title ?? selection)
        }
        .accessibilityLabel(label)
    }
}

private struct ApprovalsSecuritySection: View {
    @Bindable var model: OpenClawExecApprovalsModel
    var wide: Bool

    private var inherit: String { OpenClawExecPolicyBuilder.inheritSentinel }

    private var targets: [(title: String, value: String)] {
        model.nodeChoices.map { (title: $0.id.isEmpty ? "Gateway" : $0.label, value: $0.id) }
    }

    private var securityOptions: [(title: String, value: String)] {
        [("Inherit (\(model.resolvedSecurity))", inherit), ("Deny", "deny"), ("Allowlist", "allowlist"), ("Full", "full")]
    }

    private var askOptions: [(title: String, value: String)] {
        [("Inherit (\(model.resolvedAsk))", inherit), ("Off", "off"), ("On miss", "on-miss"), ("Always", "always")]
    }

    private var fallbackOptions: [(title: String, value: String)] {
        [("Inherit (\(model.resolvedAskFallback))", inherit), ("Deny", "deny"), ("Allowlist", "allowlist"), ("Full", "full")]
    }

    private var skillOptions: [(title: String, value: String)] {
        [("Inherit (\(model.resolvedAutoAllowSkills ? "on" : "off"))", inherit), ("On", "on"), ("Off", "off")]
    }

    private var targetName: String {
        model.nodeChoices.first(where: { $0.id == model.selectedNodeId })?.label ?? "This node"
    }

    var body: some View {
        ApprovalsSectionHead(title: "Security", hint: nil) {
            HStack(spacing: dp(8)) {
                OCHint("Policy target")
                ApprovalsMenu(label: "Policy target", options: targets, selection: $model.selectedNodeId)
                    .accessibilityIdentifier("openclaw.approvals.target")
            }
        }
        .onChange(of: model.selectedNodeId) { _, _ in
            Task { await model.loadPolicy() }
        }
        if model.isHostNativeNodePolicy {
            OCRows {
                OCRow(targetName,
                      subtitle: "Uses macOS host-native approval rules, managed on that Mac. \(model.nativeRulesCount) rules · default \(model.nativeDefaultAction).",
                      trailing: { OCChip("Read-only") })
            }
        } else {
            OCRows {
                ApprovalsPolicyRow(title: "Exec policy", note: "Which commands an agent may run on this host.",
                                   options: securityOptions, selection: $model.securityChoice, wide: wide)
                ApprovalsPolicyRow(title: "Prompt mode", note: "When to ask you before a command runs.",
                                   options: askOptions, selection: $model.askChoice, wide: wide)
                ApprovalsPolicyRow(title: "Fallback when unattended", note: "What happens if nobody answers in time.",
                                   options: fallbackOptions, selection: $model.askFallbackChoice, wide: wide)
                ApprovalsPolicyRow(title: "Auto-allow skill binaries", note: "Let installed skills run their own tools without asking.",
                                   options: skillOptions, selection: $model.autoAllowSkillsChoice, wide: wide)
            }
            .disabled(!model.isAdmin)
            OCHint("Fields set to \"Inherit\" stay unset in the policy file so they keep tracking gateway defaults.")
                .padding(.horizontal, dp(OCLook.on ? 2 : 16))
            saveRow
        }
    }

    @ViewBuilder private var saveRow: some View {
        let save = Button(model.saving ? "Saving…" : "Save approval policy") {
            Task { await model.savePolicy() }
        }
        .disabled(model.saving || model.loading || !model.policyLoaded || !model.isAdmin)
        .accessibilityIdentifier("openclaw.approvals.save")
        if wide {
            HStack(spacing: dp(12)) {
                Text(model.policyPath)
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                save.ocButton(.primary)
            }
            .padding(.horizontal, dp(OCLook.on ? 2 : 16))
        } else {
            save.ocButton(.primary, fullWidth: true)
        }
    }
}

/// One setting: its name and line with pills under them in a wide pane; the name with a menu at the right on a phone.
private struct ApprovalsPolicyRow: View {
    var title: String
    var note: String
    var options: [(title: String, value: String)]
    @Binding var selection: String
    var wide: Bool

    var body: some View {
        if wide {
            VStack(alignment: .leading, spacing: dp(8)) {
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    Text(note).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                OCSeg(title, options: options, selection: $selection)
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            OCRow(title, trailing: {
                ApprovalsMenu(label: title, options: options, selection: $selection)
            })
        }
    }
}

private struct ApprovalsAllowlistSection: View {
    @Bindable var model: OpenClawExecApprovalsModel
    var wide: Bool

    private var agents: [(title: String, value: String)] {
        model.policyAgentIds.map { (title: $0, value: $0) }
    }

    private var canAdd: Bool {
        !model.saving && model.policyLoaded && !model.newAllowlistPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ApprovalsSectionHead(title: "Per-agent allowlist", hint: nil) {
            HStack(spacing: dp(8)) {
                OCHint("Agent")
                if model.policyAgentIds.count > 1 {
                    ApprovalsMenu(label: "Agent", options: agents, selection: $model.selectedPolicyAgentId)
                        .accessibilityIdentifier("openclaw.approvals.agent")
                } else {
                    Text(model.selectedPolicyAgentId).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel)
                }
            }
        }
        VStack(alignment: .leading, spacing: 0) {
            let rules = model.currentAgentAllowlist
            if wide && !rules.isEmpty {
                HStack(spacing: dp(10)) {
                    ApprovalsColumnName("Binary pattern").approvalsCell(nil)
                    ApprovalsColumnName("Args").approvalsCell(110)
                    Color.clear.frame(width: dp(30), height: 1)
                }
                .approvalsTableRow()
                OCDivider()
            }
            if rules.isEmpty {
                ApprovalsEmptyLine(text: "No binary allowlist patterns for \(model.selectedPolicyAgentId).")
            } else {
                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { OCDivider().padding(.leading, dp(16)) }
                    ruleRow(rule)
                }
            }
            if model.isAdmin {
                OCDivider()
                addRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }

    @ViewBuilder private func ruleRow(_ rule: OpenClawExecApprovalsModel.AllowlistPattern) -> some View {
        HStack(alignment: .center, spacing: dp(10)) {
            if wide {
                Text(rule.pattern).font(OCLook.mono).foregroundStyle(Color.hqLabel)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).approvalsCell(nil)
                Text(rule.argPattern ?? "any").font(OCLook.mono).foregroundStyle(Color.hqLabel2)
                    .lineLimit(1).truncationMode(.middle).approvalsCell(110)
            } else {
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(rule.pattern).font(OCLook.mono).foregroundStyle(Color.hqLabel)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    if let arg = rule.argPattern {
                        Text("Args: \(arg)").font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.isAdmin {
                Button {
                    Task { await model.removeAllowlistPattern(rule) }
                } label: {
                    Image(systemName: "trash").font(Font.hq(.subheadline)).foregroundStyle(Color.hqRed)
                        .frame(width: dp(30), height: dp(30)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.saving || !model.policyLoaded)
                .accessibilityLabel("Delete rule \(rule.pattern)")
            }
        }
        .approvalsTableRow()
        .contextMenu {
            if model.isAdmin {
                Button("Delete rule", systemImage: "trash", role: .destructive) {
                    Task { await model.removeAllowlistPattern(rule) }
                }
            }
        }
    }

    private var addRow: some View {
        HStack(spacing: dp(8)) {
            TextField("/usr/bin/git", text: $model.newAllowlistPattern)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .ocField(mono: true)
                .accessibilityLabel("Binary pattern")
            TextField("Arg pattern", text: $model.newAllowlistArgPattern)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .ocField(mono: true)
                .frame(width: dp(110))
                .accessibilityLabel("Arg pattern, optional")
            Button("Add") { Task { await model.addAllowlistPattern() } }
                .ocButton()
                .disabled(!canAdd)
                .accessibilityLabel("Add allowlist rule")
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(10))
        .background(OCColor.inset)
    }
}

private struct ApprovalsNodeBindingSection: View {
    @Bindable var model: OpenClawExecApprovalsModel

    private var nodes: [(title: String, value: String)] {
        [(title: "Unbound (Gateway)", value: "")] + model.nodeChoices.filter { !$0.id.isEmpty }.map { (title: $0.label, value: $0.id) }
    }

    private var binding: Binding<String> {
        Binding(get: { model.execNodeBinding }, set: { next in
            guard next != model.execNodeBinding else { return }
            Task { await model.saveExecNodeBinding(next) }
        })
    }

    var body: some View {
        OCSection("Exec node binding") {
            OCRows {
                OCRow("Default exec node", subtitle: "tools.exec.node", trailing: {
                    ApprovalsMenu(label: "Default exec node", options: nodes, selection: binding)
                        .disabled(model.saving || !model.isAdmin)
                        .accessibilityIdentifier("openclaw.approvals.execnode")
                })
            }
        }
    }
}

// MARK: - Approvals (standing grants and history)

private struct ApprovalsLedgerTab: View {
    @Bindable var model: OpenClawExecApprovalsModel
    var wide: Bool

    private static let kinds: [(title: String, value: String)] = [
        ("All", "all"), ("Exec", "exec"), ("Plugin", "plugin"), ("System agent", "system-agent"),
    ]

    private var kindPicker: some View {
        OCSeg("Kind", options: Self.kinds, selection: $model.historyKindFilter)
            .accessibilityIdentifier("openclaw.approvals.history.kind")
            .onChange(of: model.historyKindFilter) { _, _ in
                Task { await model.loadHistory(append: false) }
            }
    }

    var body: some View {
        ApprovalsSectionHead(
            title: "Standing grants",
            hint: "Choosing Always allow lets an automation repeat that exact command without asking again."
        ) { EmptyView() }
        if let failure = model.grantsError { OCNotice(failure, tone: .bad) }
        // A failed load shows its error alone, not an "empty" sentence that would be untrue.
        if model.grantsError == nil || !model.grants.isEmpty { ApprovalsGrantsCard(model: model) }

        ApprovalsSectionHead(title: "Approval history", hint: nil) {
            if wide { kindPicker }
        }
        .padding(.top, dp(4))
        if !wide { kindPicker.padding(.horizontal, dp(OCLook.on ? 0 : 16)) }
        if let failure = model.historyError {
            OCNotice(failure, tone: .bad) {
                Button("Try Again") { Task { await model.loadHistory(append: false) } }.ocButton()
            }
        }
        if model.historyError == nil || !model.history.isEmpty { ApprovalsHistoryCard(model: model) }
    }
}

private struct ApprovalsGrantsCard: View {
    @Bindable var model: OpenClawExecApprovalsModel

    private typealias Grant = OpenClawExecApprovalsModel.GrantRow

    var body: some View {
        ViewThatFits(in: .horizontal) {
            table.frame(minWidth: dp(760), idealWidth: dp(760), maxWidth: .infinity)
            stacked
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }

    private var emptyLine: some View {
        ApprovalsEmptyLine(text: model.loading && model.grants.isEmpty
            ? "Loading…" : "No standing grants.")
    }

    private func state(_ grant: Grant, nowMs: Double) -> (text: String, tone: OCTone) {
        if grant.isRevoked { return ("Revoked", .neutral) }
        guard let expires = grant.expiresAtMs else { return ("Until revoked", .ok) }
        if expires <= nowMs { return ("Expired", .neutral) }
        let days = max(1, Int(((expires - nowMs) / 86_400_000).rounded(.up)))
        return ("Expires in \(days)d", .warn)
    }

    @ViewBuilder private func revoke(_ grant: Grant, nowMs: Double) -> some View {
        if grant.isActive(nowMs: nowMs) && model.canApprove {
            Button(model.revokingGrantId == grant.id ? "Revoking…" : "Revoke") {
                Task { await model.revokeGrant(grant) }
            }
            .ocButton(.danger)
            .disabled(model.saving)
            .accessibilityLabel("Revoke: \(grant.automation ?? "Standing grant"), \(grant.command)")
        }
    }

    private func commandCell(_ grant: Grant, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: dp(1)) {
            Text(grant.command).font(OCLook.mono).foregroundStyle(Color.hqLabel)
                .lineLimit(lines).truncationMode(.middle).textSelection(.enabled)
            if let cwd = grant.cwd {
                Text(cwd).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private var table: some View {
        let nowMs = Date().timeIntervalSince1970 * 1000
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: dp(10)) {
                ApprovalsColumnName("Automation").approvalsCell(nil)
                ApprovalsColumnName("Command").approvalsCell(nil)
                ApprovalsColumnName("Agent").approvalsCell(90)
                ApprovalsColumnName("Uses").approvalsCell(56)
                ApprovalsColumnName("State").approvalsCell(130)
                Color.clear.frame(width: dp(96), height: 1)
            }
            .approvalsTableRow()
            OCDivider()
            if model.grants.isEmpty {
                emptyLine
            } else {
                ForEach(Array(model.grants.enumerated()), id: \.element.id) { index, grant in
                    if index > 0 { OCDivider().padding(.leading, dp(16)) }
                    let now = state(grant, nowMs: nowMs)
                    HStack(alignment: .center, spacing: dp(10)) {
                        Text(grant.automation ?? "Standing grant").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                            .lineLimit(2).approvalsCell(nil)
                        commandCell(grant, lines: 1).approvalsCell(nil)
                        Text(grant.agentId.isEmpty ? "—" : grant.agentId).font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2).lineLimit(1).approvalsCell(90)
                        Text(grant.useCount.formatted()).font(OCLook.mono).foregroundStyle(Color.hqLabel).approvalsCell(56)
                        OCChip(now.text, tone: now.tone).approvalsCell(130)
                        revoke(grant, nowMs: nowMs).frame(width: dp(96), alignment: .trailing)
                    }
                    .approvalsTableRow()
                    .accessibilityElement(children: .contain)
                }
            }
        }
    }

    private var stacked: some View {
        let nowMs = Date().timeIntervalSince1970 * 1000
        return VStack(alignment: .leading, spacing: 0) {
            if model.grants.isEmpty {
                emptyLine
            } else {
                ForEach(Array(model.grants.enumerated()), id: \.element.id) { index, grant in
                    if index > 0 { OCDivider().padding(.leading, dp(16)) }
                    let now = state(grant, nowMs: nowMs)
                    VStack(alignment: .leading, spacing: dp(4)) {
                        HStack(alignment: .center, spacing: dp(8)) {
                            Text(grant.automation ?? "Standing grant").font(Font.hq(.subheadline, weight: .semibold))
                                .foregroundStyle(Color.hqLabel).lineLimit(2)
                            Spacer(minLength: 0)
                            OCChip(now.text, tone: now.tone)
                        }
                        commandCell(grant, lines: 2)
                        HStack(alignment: .center, spacing: dp(8)) {
                            Text([grant.agentId.isEmpty ? nil : grant.agentId, "used \(grant.useCount)x"]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            Spacer(minLength: 0)
                            revoke(grant, nowMs: nowMs)
                        }
                    }
                    .approvalsTableRow()
                    .accessibilityElement(children: .contain)
                }
            }
        }
    }
}

private struct ApprovalsHistoryCard: View {
    @Bindable var model: OpenClawExecApprovalsModel

    private typealias Entry = OpenClawExecApprovalsModel.HistoryRow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                table.frame(minWidth: dp(840), idealWidth: dp(840), maxWidth: .infinity)
                stacked
            }
            OCDivider()
            foot
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }

    private var emptyLine: some View {
        ApprovalsEmptyLine(text: model.loading || model.loadingHistory
            ? "Loading approval history…" : (model.historyKindFilter == "all" ? "No resolved approvals in the last 30 days." : "No approvals match this filter."))
    }

    /// The decision when there was one ("Allow once"), else how it ended ("Expired", "Cancelled").
    private func decision(_ entry: Entry) -> (text: String, tone: OCTone) {
        let text = entry.decision.map { OpenClawExecApprovalsModel.decisionWord($0) } ?? entry.status.capitalized
        switch entry.status {
        case "allowed": return (text, .ok)
        case "denied": return (text, .bad)
        default: return (text, .neutral)
        }
    }

    /// The agent and session that asked, as far as the gateway said (a row may name neither: nil, never "Unknown").
    /// "otto / main", as the web page writes it: a session key "agent:otto:main" under its agent says its own part.
    private func source(_ entry: Entry) -> String? {
        let parts = [entry.agentId, entry.sessionKey.map { Self.sessionWord($0, agent: entry.agentId) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }

    /// A session key's own name: "agent:<agent>:<name>" shortens to "<name>" when that agent is already said (or the
    /// row names no agent and the key does). Any other key stays whole.
    static func sessionWord(_ key: String, agent: String?) -> String {
        let parts = key.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "agent", !parts[2].isEmpty else { return key }
        if let agent, agent != String(parts[1]) { return key }
        return agent == nil ? "\(parts[1]) / \(parts[2])" : String(parts[2])
    }

    /// Why it ended, when the gateway said.
    private func reason(_ entry: Entry) -> String? {
        let word = entry.reason.trimmingCharacters(in: .whitespaces)
        return word.isEmpty ? nil : OpenClawExecApprovalsModel.reasonWord(word)
    }

    private func resolved(_ entry: Entry) -> String {
        OpenClawExecApprovalsModel.formatRelativeMs(entry.resolvedAtMs) ?? "—"
    }

    private var foot: some View {
        HStack(alignment: .center, spacing: dp(10)) {
            OCHint("Approval history is a rolling 30-day window.")
            Spacer(minLength: 0)
            if model.historyNextCursor != nil {
                Button(model.loadingMoreHistory ? "Loading…" : "Load more") {
                    Task { await model.loadHistory(append: true) }
                }
                .ocButton()
                .disabled(model.loadingHistory)
                .accessibilityIdentifier("openclaw.approvals.history.more")
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OCColor.inset)
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: dp(10)) {
                ApprovalsColumnName("Resolved").approvalsCell(88)
                ApprovalsColumnName("Kind").approvalsCell(96)
                ApprovalsColumnName("Request").approvalsCell(nil)
                ApprovalsColumnName("Decision").approvalsCell(116)
                ApprovalsColumnName("Resolution reason").approvalsCell(130)
                ApprovalsColumnName("Source agent / session").approvalsCell(nil)
                ApprovalsColumnName("Resolver").approvalsCell(84)
            }
            .approvalsTableRow()
            OCDivider()
            if model.history.isEmpty {
                emptyLine
            } else {
                ForEach(Array(model.history.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { OCDivider().padding(.leading, dp(16)) }
                    tableRow(entry)
                }
            }
        }
    }

    private func tableRow(_ entry: Entry) -> some View {
        let verdict = decision(entry)
        return HStack(alignment: .center, spacing: dp(10)) {
            Text(resolved(entry)).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(1).approvalsCell(88)
            Text(OpenClawExecApprovalsModel.kindWord(entry.kind)).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel)
                .lineLimit(1).approvalsCell(96)
            Text(entry.commandOrTitle).font(OCLook.mono).foregroundStyle(Color.hqLabel)
                .lineLimit(1).truncationMode(.tail).textSelection(.enabled).help(entry.detail ?? entry.commandOrTitle)
                .approvalsCell(nil)
            OCChip(verdict.text, tone: verdict.tone).approvalsCell(116)
            Text(reason(entry) ?? "—").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(1).approvalsCell(130)
            Text(source(entry) ?? "—").font(Font.hq(.footnote))
                .foregroundStyle(source(entry) == nil ? Color.hqLabel2 : Color.hqLabel).lineLimit(1).truncationMode(.middle)
                .approvalsCell(nil)
            Text(entry.resolverLabel ?? "—").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                .approvalsCell(84)
        }
        .approvalsTableRow()
        .accessibilityElement(children: .combine)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.history.isEmpty {
                emptyLine
            } else {
                ForEach(Array(model.history.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { OCDivider().padding(.leading, dp(16)) }
                    stackedRow(entry)
                }
            }
        }
    }

    private func stackedRow(_ entry: Entry) -> some View {
        let verdict = decision(entry)
        let meta = [reason(entry), source(entry), entry.resolverLabel.map { "by \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .center, spacing: dp(8)) {
                OCChip(OpenClawExecApprovalsModel.kindWord(entry.kind))
                OCChip(verdict.text, tone: verdict.tone)
                Spacer(minLength: 0)
                Text(resolved(entry)).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
            }
            Text(entry.commandOrTitle).font(OCLook.mono).foregroundStyle(Color.hqLabel)
                .lineLimit(2).truncationMode(.tail).textSelection(.enabled)
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
            }
            if !meta.isEmpty {   // a row that names no reason, source or resolver keeps to its command and time
                Text(meta).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .approvalsTableRow()
        .accessibilityElement(children: .combine)
    }
}
