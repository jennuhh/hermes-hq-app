// Manage Sessions keeps the full gateway inventory, including subagents, automations and
// archived sessions. The everyday Chats list deliberately folds or hides some of these.
import Foundation
import Observation

nonisolated struct OpenClawManagedSession: Identifiable, Equatable, Sendable {
    var row: OpenClawSessionRow
    let sessionId: String?
    let kind: String
    let state: String
    let tokens: Int?
    let capacity: Int?
    let estimated: Bool
    let model: String?
    var overrides: [String: JSONValue]

    var id: String { row.key }
    var title: String { row.isMain ? "Main chat" : row.displayTitle }
    var working: Bool { row.isActiveWork || row.isQueued || state == "Running" || state == "Queued" }
    var status: String {
        if row.isArchived { return "Archived" }
        if row.attention != nil { return "Needs you" }
        if row.isActiveWork { return "Running" }
        if row.isQueued { return "Queued" }
        if row.isSnoozed() { return "Snoozed" }
        return state
    }

    init(row: OpenClawSessionRow, raw: JSONValue, defaults: JSONValue?) {
        self.row = row
        sessionId = RosterText.trimmed(raw["sessionId"])
        kind = row.isMain ? "Main" : row.isSubagent ? "Subagent" : row.isCron ? "Automation"
            : RosterText.trimmed(raw["kind"])?.capitalized ?? row.zone.title
        state = RosterText.trimmed(raw["status"])?.capitalized ?? "Idle"
        tokens = raw["totalTokens"]?.int.flatMap { $0 >= 0 ? $0 : nil }
        capacity = (raw["contextTokens"] ?? defaults?["contextTokens"])?.int.flatMap { $0 > 0 ? $0 : nil }
        estimated = raw["totalTokensFresh"]?.bool == false
        model = row.model ?? RosterText.trimmed(defaults?["model"])
        overrides = [:]
        for field in OpenClawSessionOption.allCases {
            if let value = raw[field.rawValue], !value.isNull { overrides[field.rawValue] = value }
        }
    }

    var chat: SessionSummary {
        SessionSummary(id: row.key, profile: row.agentId, title: title, preview: row.preview,
                       lastActive: row.updatedAt.map(Date.init(timeIntervalSince1970:)), source: row.channelSource,
                       unread: row.unreadCount > 0, isRunning: row.isRunning, pinned: row.isPinned,
                       archived: row.isArchived, cwd: row.workspacePath, isMainChat: row.isMain,
                       openClawZone: row.zone.rawValue, openClawGroupId: row.customGroupId,
                       openClawParentId: row.parentSessionKey)
    }
}

nonisolated enum OpenClawSessionOption: String, CaseIterable {
    case thinkingLevel, fastMode, verboseLevel, reasoningLevel, responseUsage

    var title: String {
        switch self {
        case .thinkingLevel: "Thinking"
        case .fastMode: "Fast mode"
        case .verboseLevel: "Verbose output"
        case .reasoningLevel: "Show reasoning"
        case .responseUsage: "Usage footer"
        }
    }

    var choices: [(title: String, value: JSONValue)] {
        let strings: [String]
        switch self {
        case .thinkingLevel: strings = ["off", "minimal", "low", "medium", "high", "xhigh", "adaptive"]
        case .fastMode: return [("Default", .null), ("Auto", "auto"), ("Off", false), ("On", true), ("Ultrafast", "ultrafast")]
        case .verboseLevel: strings = ["off", "on", "full"]
        case .reasoningLevel: strings = ["off", "on", "stream"]
        case .responseUsage: strings = ["off", "tokens", "full"]
        }
        return [("Default", .null)] + strings.map { ($0 == "xhigh" ? "Extra high" : $0.capitalized, .string($0)) }
    }

    func permitted(by handshake: OpenClawHandshakeInfo) -> Bool {
        guard handshake.supportsMethod("sessions.patch") else { return false }
        switch self {
        case .thinkingLevel, .fastMode: return handshake.hasScope("operator.write", method: "sessions.patch")
        default: return handshake.hasScope("operator.admin")
        }
    }
}

@MainActor @Observable
final class OpenClawSessionDirectory {
    enum Scope: String, CaseIterable { case all = "All", open = "Open", working = "Working", archived = "Archived" }
    enum Sort: String, CaseIterable { case updated = "Recent", tokens = "Tokens", name = "Name" }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored private let readOnly: Bool
    @ObservationIgnored private let onChange: () -> Void
    @ObservationIgnored private let names: [String: String]
    @ObservationIgnored private let heads: [String: JSONValue]
    @ObservationIgnored private var offset = 0
    @ObservationIgnored private var pendingRefresh = false
    private(set) var rows: [OpenClawManagedSession] = []
    private(set) var hasMore = false
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var loadError: String?
    private(set) var saving: OpenClawSessionOption?
    private(set) var saveError: String?
    private(set) var selecting = false
    private(set) var applying = false
    private(set) var selected: Set<String> = []
    private(set) var selectionError: String?
    var scope = Scope.all { didSet { if oldValue != scope { endSelection() } } }
    var sort = Sort.updated
    var query = "" { didSet { if oldValue != query { endSelection() } } }

    init(client: any GatewayClient, bots: [Bot] = [], readOnly: Bool = false, onChange: @escaping () -> Void = {}) {
        self.client = client
        self.readOnly = readOnly
        self.onChange = onChange
        heads = Dictionary(bots.compactMap { bot in bot.head.map { (bot.id, $0) } }, uniquingKeysWith: { first, _ in first })
        names = Dictionary(bots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    func head(_ session: OpenClawManagedSession) -> JSONValue? { heads[session.row.agentId] }

    func agent(_ session: OpenClawManagedSession) -> String { names[session.row.agentId] ?? session.row.agentId }

    var filtered: [OpenClawManagedSession] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return rows.filter { session in
            switch scope {
            case .all: break
            case .open: if session.row.isArchived { return false }
            case .archived: if !session.row.isArchived { return false }
            case .working: if session.row.isArchived || !session.working { return false }
            }
            guard !terms.isEmpty else { return true }
            let fields = [session.id, session.title, agent(session), session.kind, session.status,
                          session.model, session.row.customGroupId, session.row.channelSource, session.row.workspacePath]
                .compactMap { $0 }.joined(separator: " ")
            return terms.allSatisfy { fields.localizedStandardContains($0) }
        }.sorted { a, b in
            switch sort {
            case .tokens where a.tokens != b.tokens: return (a.tokens ?? -1) > (b.tokens ?? -1)
            case .name where a.title != b.title: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            default: return (a.row.updatedAt ?? 0) > (b.row.updatedAt ?? 0)
            }
        }
    }

    func load(more: Bool = false) async {
        if saving != nil || applying || loading {
            if !more { pendingRefresh = true }
            return
        }
        guard !more || hasMore else { return }
        loading = true
        defer { loading = false }
        var append = more
        repeat {
            pendingRefresh = false
            let start = append ? offset : 0
            let limit = append ? 100 : max(100, offset)
            do {
                let result = try await client.openClawNativeRequest("sessions.list", params: .object([
                    "limit": .number(Double(limit)), "offset": .number(Double(start)), "archived": "all",
                    "includeGlobal": true, "includeUnknown": true, "includeDerivedTitles": true,
                ]), timeout: .seconds(25))
                try Task.checkCancellation()
                guard let raw = result["sessions"]?.array else { throw MenusError("OpenClaw didn’t return a session list.") }
                let main = client.openClawDefaultSessionKey
                let parsed = OpenClawWorkspaceParser.parseSessions(from: result,
                    defaultAgentId: OpenClawTranslation.agentId(fromSessionKey: main),
                    mainKey: RosterText.trimmed(result["defaults"]?["mainKey"]) ?? String(main.split(separator: ":").last ?? "main"))
                let byKey = Dictionary(parsed.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
                var seen: Set<String> = append ? Set(rows.map(\.id)) : []
                let page = raw.compactMap { item -> OpenClawManagedSession? in
                    guard let key = RosterText.trimmed(item["key"]) ?? RosterText.trimmed(item["sessionKey"]),
                          let row = byKey[key], seen.insert(key).inserted else { return nil }
                    return .init(row: row, raw: item, defaults: result["defaults"])
                }
                if !append && !selected.isEmpty {
                    // Reusing a key after a reset must not transfer a selection to another chat.
                    let previous = Dictionary(uniqueKeysWithValues: rows.filter { selected.contains($0.id) }.map { ($0.id, $0) })
                    selected = Set(page.compactMap { item in
                        guard let old = previous[item.id], old.sessionId == item.sessionId,
                              old.row.isArchived == item.row.isArchived else { return nil }
                        return item.id
                    })
                }
                rows = append ? rows + page : page
                if !selected.isEmpty { selected.formIntersection(filtered.map(\.id)) }
                if selecting && rows.isEmpty { endSelection() }
                offset = start + raw.count
                let moreRows = result["total"]?.int.map { offset < $0 } ?? (raw.count >= limit)
                hasMore = !page.isEmpty && (result["hasMore"]?.bool ?? moreRows)
                loaded = true
                loadError = nil
            } catch {
                if Task.isCancelled { return }
                loadError = OpenClawErrors.message(for: error)
            }
            append = false
        } while pendingRefresh && !Task.isCancelled
    }

    var canSelect: Bool {
        let info = client.openClawHandshakeInfo ?? .empty
        return !readOnly && info.supportsMethod("sessions.patchMany")
            && info.hasScope("operator.write", method: "sessions.patchMany")
    }

    var restoring: Bool { rows.first(where: { selected.contains($0.id) })?.row.isArchived == true }

    func canToggle(_ session: OpenClawManagedSession) -> Bool {
        guard !applying, !session.row.isMain else { return false }
        return selected.isEmpty || (restoring == session.row.isArchived && (selected.count < 100 || selected.contains(session.id)))
    }

    func beginSelection() {
        guard canSelect, !applying, saving == nil else { return }
        selecting = true
    }

    func endSelection() {
        guard !applying else { return }
        selecting = false
        selected.removeAll()
        selectionError = nil
    }

    func toggle(_ session: OpenClawManagedSession) {
        guard selecting, canToggle(session) else { return }
        if !selected.insert(session.id).inserted { selected.remove(session.id) }
        selectionError = nil
    }

    func applyArchive() async {
        guard canSelect, selecting, !selected.isEmpty, !applying, !loading, saving == nil else { return }
        let archived = !restoring
        let targets = rows.filter { selected.contains($0.id) && !$0.row.isMain && $0.row.isArchived != archived }
        guard targets.count == selected.count, targets.count <= 100 else { return }
        let identities = targets.map { item -> JSONValue in
            var fields = ["key": JSONValue.string(item.id)]
            if let sessionId = item.sessionId { fields["expectedSessionId"] = .string(sessionId) }
            return .object(fields)
        }
        applying = true
        selectionError = nil
        do {
            let response = try await client.openClawNativeRequest("sessions.patchMany", params: [
                "targets": .array(identities), "patch": ["archived": .bool(archived)],
            ], timeout: .seconds(30))
            guard let outcomes = response["outcomes"]?.array else {
                throw MenusError("OpenClaw didn’t confirm the changes. Refresh to check the sessions.")
            }
            let successes = Set(outcomes.compactMap { $0["ok"]?.bool == true ? $0["key"]?.string : nil }).intersection(selected)
            if !successes.isEmpty {
                for index in rows.indices where successes.contains(rows[index].id) {
                    rows[index].row.isArchived = archived
                }
                selected.subtract(successes)
                onChange()
            }
            if selected.isEmpty {
                selecting = false
            } else {
                let message = outcomes.first { $0["ok"]?.bool == false }?["error"]?["message"]?.string
                selectionError = message ?? "Some changes weren’t confirmed. Review the remaining selection and try again."
            }
        } catch {
            selectionError = OpenClawErrors.message(for: error)
        }
        applying = false
        if pendingRefresh { await load() }
    }

    func allows(_ option: OpenClawSessionOption) -> Bool {
        !readOnly && option.permitted(by: client.openClawHandshakeInfo ?? .empty)
    }

    func clearSaveError() { saveError = nil }

    func set(_ field: OpenClawSessionOption, to value: JSONValue, for session: OpenClawManagedSession) async {
        guard saving == nil, !applying, !loading, allows(field),
              field.choices.contains(where: { $0.value == value }),
              let index = rows.firstIndex(where: { $0.id == session.id && $0.sessionId == session.sessionId }),
              (rows[index].overrides[field.rawValue] ?? .null) != value else { return }
        saving = field
        saveError = nil
        var params: [String: JSONValue] = ["key": .string(session.id), field.rawValue: value]
        if let id = session.sessionId { params["expectedSessionId"] = .string(id) }
        do {
            _ = try await client.openClawNativeRequest("sessions.patch", params: .object(params), timeout: .seconds(20))
            if value.isNull {
                rows[index].overrides.removeValue(forKey: field.rawValue)
            } else {
                rows[index].overrides[field.rawValue] = value
            }
            onChange()
        } catch {
            saveError = OpenClawErrors.message(for: error)
        }
        saving = nil
        if pendingRefresh { await load() }
    }
}
