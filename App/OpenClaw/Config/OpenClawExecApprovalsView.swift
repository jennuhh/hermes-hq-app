// OpenClaw-native Exec Approvals, Standing Grants, Pending Queue & History screen:
// - Pending: hydrates `exec.approval.list`, `plugin.approval.list`, `openclaw.approval.list` + live WS events + `approval.resolve`
// - Policy: Gateway (`exec.approvals.{get,set}`) & connected Nodes (`exec.approvals.node.{get,set}`), preserves unset defaults,
//   per-agent overrides & allowlists (`allowlist`, `mcpTools`), and `tools.exec.node` binding
// - Standing Grants: Active vs Expired (`expiresAtMs <= now`) vs Revoked + exact `outcome`
// - History: `kind` filter, full `presentation`/`source`/`resolver`/`resolvedAtMs`, `nextCursor` pagination.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawExecApprovalsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawExecApprovalsModel(client: client, account: account)
        let page = MorePageController(title: "Exec Approvals", identifier: "openclaw.approvals.page", OpenClawExecApprovalsView(model: model))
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
        case policy = "Policy"
        case grants = "Grants"
        case history = "History"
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
        var createdAtMs: Double?
        var expiresAtMs: Double?
        var lastUsedAtMs: Double?
        var useCount: Int
        var revokedAtMs: Double?
        var revokedBy: String?

        var isRevoked: Bool { revokedAtMs != nil }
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
        var resolverLabel: String?
        var resolvedAtMs: Double?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .pending
    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?

    // Pending inbox
    var pendingItems: [PendingItem] = []
    var grantExpiryDaysText = ""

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
    var historyKindFilter = "all" // all | exec | plugin | system-agent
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
        await loadNodesAndAgents()
        await loadPolicy()
        await loadGrants()
        await loadHistory(append: false)
    }

    func loadPending() async {
        var collected: [PendingItem] = []
        let sources: [(method: String, kind: String)] = [
            ("exec.approval.list", "exec"),
            ("plugin.approval.list", "plugin"),
            ("openclaw.approval.list", "system-agent"),
        ]
        for src in sources {
            if let h = handshake, h.isPopulated, !h.supportsMethod(src.method) { continue }
            guard let res = try? await client.openClawNativeRequest(src.method, params: .object([:]), timeout: .seconds(12)) else { continue }
            let arr = res.array ?? res["items"]?.array ?? res["approvals"]?.array ?? []
            for raw in arr {
                if let item = Self.parsePending(raw, defaultKind: src.kind) {
                    collected.append(item)
                }
            }
        }
        pendingItems = collected.sorted { ($0.expiresAtMs ?? .greatestFiniteMagnitude) < ($1.expiresAtMs ?? .greatestFiniteMagnitude) }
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
        if append { loadingMoreHistory = true } else { historyError = nil }
        defer { loadingMoreHistory = false }

        var params: [String: JSONValue] = ["limit": .number(40)]
        if historyKindFilter != "all" {
            params["kind"] = .string(historyKindFilter)
        }
        if append, let cursor = historyNextCursor, !cursor.isEmpty {
            params["cursor"] = .string(cursor)
        }
        do {
            let h = try await client.openClawNativeRequest("approval.history", params: .object(params), timeout: .seconds(15))
            let rows: [HistoryRow] = (h["items"]?.array ?? []).compactMap { row in
                guard let id = row["id"]?.string, !id.isEmpty else { return nil }
                let pres = row["presentation"]
                let cmdOrTitle = RosterText.trimmed(pres?["commandText"])
                    ?? RosterText.trimmed(pres?["title"])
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
        if decision == "allow-always", item.kind == "exec",
           let days = Int(grantExpiryDaysText.trimmingCharacters(in: .whitespacesAndNewlines)),
           days >= 1, days <= 3650 {
            params["grantExpiresInDays"] = .number(Double(days))
        }
        do {
            let res = try await client.openClawNativeRequest("approval.resolve", params: .object(params), timeout: .seconds(20))
            if res["applied"]?.bool == false {
                noticeMessage = "Approval was already resolved elsewhere."
            } else {
                noticeMessage = "Recorded decision: \(decision)."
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
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }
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
            switch sk {
            case "payment":
                return "Payment: \(sc["amount"]?.string ?? "") \(sc["currency"]?.string ?? "") -> \(sc["target"]?.string ?? "")"
            case "message-send":
                return "Message to \(sc["target"]?.string ?? "recipients")"
            case "external-post":
                return "External post (\(sc["visibility"]?.string ?? "public")) -> \(sc["target"]?.string ?? "")"
            case "standing-grant":
                return "Standing grant for \(sc["command"]?.string ?? "command")"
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
            allowedDecisions: (raw["allowedDecisions"]?.array ?? []).compactMap(\.string)
        )
    }

    static func formatRelativeMs(_ ms: Double?) -> String? {
        guard let ms, ms > 0 else { return nil }
        let secs = ms > 10_000_000_000 ? ms / 1000.0 : ms
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: Date(timeIntervalSince1970: secs), relativeTo: Date())
    }
}

struct OpenClawExecApprovalsView: View {
    @Bindable var model: OpenClawExecApprovalsModel

    var body: some View {
        List {
            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }

            Section {
                HQSegmentedPicker(
                    "View",
                    options: OpenClawExecApprovalsModel.Tab.allCases.map { t in
                        let title = (t == .pending && !model.pendingItems.isEmpty) ? "Pending (\(model.pendingItems.count))" : t.rawValue
                        return (title, t)
                    },
                    selection: $model.tab
                )
                .labelsHidden()
            }

            switch model.tab {
            case .pending:
                pendingSections
            case .policy:
                policySections
            case .grants:
                grantsSections
            case .history:
                historySections
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: [
            "exec.approval.requested", "exec.approval.resolved",
            "plugin.approval.requested", "plugin.approval.resolved", "plugin.approval.removed",
            "openclaw.approval.requested", "openclaw.approval.resolved",
        ]) { _ in
            await model.loadPending()
        }
    }

    // MARK: Pending Tab

    @ViewBuilder private var pendingSections: some View {
        Section {
            if !model.canApprove {
                Text("Requires `operator.approvals` (or `operator.admin`) scope to decide approvals.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            } else if model.pendingItems.isEmpty {
                Text("No pending exec, plugin, or system-agent approvals.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                TextField("Standing grant expiry days (optional, 1–3650)", text: $model.grantExpiryDaysText)
                    .font(Font.hq(.footnote))
                    .keyboardType(.numberPad)

                ForEach(model.pendingItems) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.kind.uppercased())
                                .font(Font.hq(.caption2).weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.hqOrange.opacity(0.16))
                                .foregroundStyle(Color.hqOrange)
                                .clipShape(Capsule())
                            if let agent = item.agentId {
                                Text(agent).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                            }
                            Spacer()
                            if let exp = OpenClawExecApprovalsModel.formatRelativeMs(item.expiresAtMs) {
                                Text("Expires \(exp)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                            }
                        }
                        Text(item.title)
                            .font(Font.hqSystem(.footnote, design: .monospaced).weight(.medium))
                            .foregroundStyle(Color.hqLabel)
                        if !item.detail.isEmpty {
                            Text(item.detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        if let scope = item.scopeSummary {
                            Label(scope, systemImage: "exclamationmark.shield.fill")
                                .font(Font.hq(.caption).weight(.medium))
                                .foregroundStyle(Color.hqOrange)
                        }
                        HStack(spacing: 10) {
                            Button("Allow Once") {
                                Task { await model.resolvePending(item, decision: "allow-once") }
                            }
                            .buttonStyle(.borderedProminent)
                            if item.canAllowAlways {
                                Button("Allow Always") {
                                    Task { await model.resolvePending(item, decision: "allow-always") }
                                }
                                .buttonStyle(.bordered)
                            }
                            Button("Deny", role: .destructive) {
                                Task { await model.resolvePending(item, decision: "deny") }
                            }
                            .buttonStyle(.bordered)
                        }
                        .font(Font.hq(.caption))
                        .disabled(model.saving)
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("Pending Approvals (\(model.pendingItems.count))") }
        }
    }

    // MARK: Policy Tab

    @ViewBuilder private var policySections: some View {
        Section {
            Picker("Policy Target", selection: $model.selectedNodeId) {
                ForEach(model.nodeChoices) { n in
                    Text(n.label).tag(n.id)
                }
            }
            .onChange(of: model.selectedNodeId) { _, _ in
                Task { await model.loadPolicy() }
            }
        } header: {
            HQSectionLabel { Text("Target Host") }
        }

        if model.isHostNativeNodePolicy {
            Section {
                LabeledContent("Policy Mode", value: "Host-Native macOS Approvals")
                LabeledContent("Default Action", value: model.nativeDefaultAction.capitalized)
                LabeledContent("Rules", value: "\(model.nativeRulesCount)")
            } footer: {
                HQSectionFooter { Text("This node uses macOS host-native exec approval rules managed directly on that Mac.") }
            }
        } else {
            Section {
                Picker("Security Mode", selection: $model.securityChoice) {
                    Text("Inherit (\(model.resolvedSecurity))").tag(OpenClawExecPolicyBuilder.inheritSentinel)
                    Text("Deny").tag("deny")
                    Text("Allowlist").tag("allowlist")
                    Text("Full").tag("full")
                }
                .disabled(!model.isAdmin)

                Picker("Prompt Mode", selection: $model.askChoice) {
                    Text("Inherit (\(model.resolvedAsk))").tag(OpenClawExecPolicyBuilder.inheritSentinel)
                    Text("Off").tag("off")
                    Text("On Miss").tag("on-miss")
                    Text("Always").tag("always")
                }
                .disabled(!model.isAdmin)

                Picker("Fallback When Unattended", selection: $model.askFallbackChoice) {
                    Text("Inherit (\(model.resolvedAskFallback))").tag(OpenClawExecPolicyBuilder.inheritSentinel)
                    Text("Deny").tag("deny")
                    Text("Allowlist").tag("allowlist")
                    Text("Full").tag("full")
                }
                .disabled(!model.isAdmin)

                Picker("Auto-Allow Skill Binaries", selection: $model.autoAllowSkillsChoice) {
                    Text("Inherit (\(model.resolvedAutoAllowSkills ? "On" : "Off"))").tag(OpenClawExecPolicyBuilder.inheritSentinel)
                    Text("On").tag("on")
                    Text("Off").tag("off")
                }
                .disabled(!model.isAdmin)

                Button(model.saving ? "Saving…" : "Save Approval Policy") {
                    Task { await model.savePolicy() }
                }
                .disabled(model.saving || model.loading || !model.policyLoaded || !model.isAdmin)
            } header: {
                HQSectionLabel { Text("Default Command Execution Policy") }
            } footer: {
                HQSectionFooter {
                    Text("Fields set to \"Inherit\" remain unset in the policy file so they continue tracking gateway defaults.")
                }
            }

            Section {
                if model.policyAgentIds.count > 1 {
                    Picker("Agent", selection: $model.selectedPolicyAgentId) {
                        ForEach(model.policyAgentIds, id: \.self) { id in
                            Text(id).tag(id)
                        }
                    }
                }
                if model.currentAgentAllowlist.isEmpty {
                    Text("No binary allowlist patterns for \(model.selectedPolicyAgentId).")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.currentAgentAllowlist) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.pattern).font(Font.hqSystem(.footnote, design: .monospaced))
                                if let arg = entry.argPattern {
                                    Text("Args: \(arg)").font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                            Spacer()
                            if model.isAdmin {
                                Button(role: .destructive) {
                                    Task { await model.removeAllowlistPattern(entry) }
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(Color.hqRed)
                                }
                                .buttonStyle(.plain)
                                .disabled(model.saving || !model.policyLoaded)
                            }
                        }
                    }
                }
                if model.isAdmin {
                    TextField("Binary pattern (e.g. /usr/bin/git)", text: $model.newAllowlistPattern)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Arg pattern (optional)", text: $model.newAllowlistArgPattern)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Add Allowlist Rule") {
                        Task { await model.addAllowlistPattern() }
                    }
                    .disabled(model.saving || !model.policyLoaded || model.newAllowlistPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                HQSectionLabel { Text("Per-Agent Allowlist (\(model.selectedPolicyAgentId))") }
            }
        }

        if model.nodeChoices.count > 1 {
            Section {
                Picker("Default Exec Node (`tools.exec.node`)", selection: Binding(
                    get: { model.execNodeBinding },
                    set: { next in Task { await model.saveExecNodeBinding(next) } }
                )) {
                    Text("Unbound (Gateway)").tag("")
                    ForEach(model.nodeChoices.filter { !$0.id.isEmpty }) { n in
                        Text(n.label).tag(n.id)
                    }
                }
                .disabled(model.saving || !model.isAdmin)
            } header: {
                HQSectionLabel { Text("Exec Node Binding") }
            }
        }
    }

    // MARK: Standing Grants Tab

    @ViewBuilder private var grantsSections: some View {
        let nowMs = Date().timeIntervalSince1970 * 1000
        Section {
            if let gErr = model.grantsError {
                Label(gErr, systemImage: "exclamationmark.triangle.fill")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqRed)
            } else if model.grants.isEmpty {
                Text("No standing exec approval grants.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.grants) { g in
                    let expired = g.isExpired(nowMs: nowMs)
                    let active = g.isActive(nowMs: nowMs)
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(g.command)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .foregroundStyle(Color.hqLabel)
                            let statusLabel = g.isRevoked ? "Revoked" : (expired ? "Expired" : "Active")
                            let meta = [
                                statusLabel,
                                g.agentId.isEmpty ? nil : g.agentId,
                                "used \(g.useCount)x",
                                g.cronJobName.map { "job: \($0)" },
                            ].compactMap { $0 }.joined(separator: " · ")
                            Text(meta)
                                .font(Font.hq(.caption))
                                .foregroundStyle(active ? Color.hqGreen : Color.hqLabel2)
                            if let cwd = g.cwd {
                                Text(cwd).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                            }
                            if let exp = OpenClawExecApprovalsModel.formatRelativeMs(g.expiresAtMs) {
                                Text(expired ? "Expired \(exp)" : "Expires \(exp)")
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                        }
                        Spacer()
                        if active && model.canApprove {
                            Button("Revoke", role: .destructive) {
                                Task { await model.revokeGrant(g) }
                            }
                            .font(Font.hq(.caption))
                            .disabled(model.saving)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            HQSectionLabel { Text("Standing Exec Grants (\(model.grants.count))") }
        }
    }

    // MARK: History Tab

    @ViewBuilder private var historySections: some View {
        Section {
            Picker("Kind", selection: $model.historyKindFilter) {
                Text("All").tag("all")
                Text("Exec").tag("exec")
                Text("Plugin").tag("plugin")
                Text("System Agent").tag("system-agent")
            }
            .onChange(of: model.historyKindFilter) { _, _ in
                Task { await model.loadHistory(append: false) }
            }
        }

        Section {
            if let hErr = model.historyError {
                Label(hErr, systemImage: "exclamationmark.triangle.fill")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqRed)
            } else if model.history.isEmpty {
                Text("No recent approval history.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.history) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.commandOrTitle)
                                .font(Font.hqSystem(.footnote, design: .monospaced).weight(.medium))
                                .foregroundStyle(Color.hqLabel)
                                .lineLimit(2)
                            Spacer()
                            Text(item.status.capitalized)
                                .font(Font.hq(.caption).weight(.semibold))
                                .foregroundStyle(item.status == "allowed" ? Color.hqGreen : Color.hqOrange)
                        }
                        if let detail = item.detail, !detail.isEmpty {
                            Text(detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                        }
                        let meta = [
                            item.kind,
                            item.decision,
                            item.reason.isEmpty ? nil : item.reason,
                            item.agentId,
                            item.resolverLabel.map { "by \($0)" },
                            OpenClawExecApprovalsModel.formatRelativeMs(item.resolvedAtMs),
                        ].compactMap { $0 }.joined(separator: " · ")
                        Text(meta).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                    }
                    .padding(.vertical, 2)
                }

                if model.historyNextCursor != nil {
                    Button {
                        Task { await model.loadHistory(append: true) }
                    } label: {
                        HStack {
                            if model.loadingMoreHistory { ProgressView().controlSize(.small) }
                            Text(model.loadingMoreHistory ? "Loading…" : "Load More History")
                        }
                    }
                    .disabled(model.loadingMoreHistory)
                }
            }
        } header: {
            HQSectionLabel { Text("Approval Ledger (\(model.history.count))") }
        }
    }
}
