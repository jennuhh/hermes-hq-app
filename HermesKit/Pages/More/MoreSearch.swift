// More search, the phone's command palette (docs/spec/3x-morepages.md §18, D-M15; web `S/settings-ios-list.tsx:316-359`):
// what the More tab's magnifier finds, grouped Go To, Bots, Sessions, Settings, Actions. Pure: the page hands in what is
// on show right now (so a page hidden on this gateway is never offered) and gets rows back.

import Foundation

nonisolated enum MoreSearch {
    enum Kind: String, Sendable, CaseIterable {
        case goTo, bots, sessions, settings, actions
        /// [one-table] Open Quickly's menu bar commands (the Mac's `KeyCommands.table`), each with its key.
        case commands
        var title: String {
            switch self {
            case .goTo: "Go To"
            case .bots: "Bots"
            case .sessions: "Sessions"
            case .settings: "Settings"
            case .actions: "Actions"
            case .commands: "Commands"
            }
        }
    }

    struct Item: Sendable, Hashable, Identifiable {
        /// Unique within its group.
        var id: String
        var title: String
        /// The secondary line: "Settings › Chat", "Bot", a session's bot and time.
        var detail: String = ""
        var keywords: [String] = []
        var symbol: String? = nil
        /// [one-table] The key that runs it, as the menu bar draws it ("⇧⌘L"), shown as a keycap at the row's end.
        var keys: String? = nil
        /// [all-gateways] Owning gateway account id when All Gateways Together is active (nil in single-gateway mode).
        var accountId: String? = nil
        /// [all-gateways] Raw bot profile id when `id` is scoped across gateways (`ScopedBotKey.wireKey`).
        var profile: String? = nil
        /// A pinned page keeps its original route for deduplication, even though its tab has a separate ID.
        var tabPageID: String? = nil
    }

    struct Group: Sendable, Equatable {
        var kind: Kind
        var rows: [Item]
        /// How many matched in all (Sessions offers "Show All N" when it is more than the rows shown).
        var total: Int
        var showAll: String? { kind == .sessions && total > rows.count ? "Show All \(total)" : nil }
    }

    /// Each consumer owns one flight. A rejected result clears Return only for its own generation.
    struct Flight {
        private var token: UUID?
        private var queued = false
        var pending: Bool { token != nil }
        mutating func begin() -> UUID {
            let next = UUID()
            token = next
            queued = false
            return next
        }
        mutating func requestReturn() { queued = pending }
        mutating func finish(_ id: UUID, accepted: Bool) -> Bool? {
            guard token == id else { return nil }
            token = nil
            defer { queued = false }
            return accepted && queued
        }
    }

    static let limit = 6
    static let placeholder = "Search Pages, Settings, Sessions and Actions"
    /// In the field itself: the full sentence does not fit an iPhone's search field beside its magnifier glyph.
    static let fieldPlaceholder = "Pages, Settings and Sessions"

    /// The web's extra words for More's pages (`S/settings-ios-list.tsx:327-331`), by More row id. [status-page] The web's
    /// Command Center words split between Status & Maintenance (its old name still finds it) and Usage.
    static let pageKeywords: [String: [String]] = [
        "files": ["files", "browse", "folder", "documents", "agent", "soul", "memory", "workspace"],
        // [quick-actions] [favorites-retired] Favorites' words find the page that replaced it.
        "quick-actions": ["quick actions", "shortcuts", "launcher", "action button", "favorites", "favourites", "quick access"],
        "review": ["review", "changes", "diff", "git"],
        "command-center": ["command center", "system", "status", "maintenance", "updates", "logs", "devices", "nodes"],
        "usage": ["usage", "tokens", "cost", "quotas", "spend"],
        "passwords": ["passwords", "logins", "cards", "addresses", "keys", "vault", "keychain", "1password", "bitwarden"],   // [passwords-page]
        "shopping": ["shopping", "payments", "checkout", "wallet", "stripe", "link", "stripe link", "shop pay", "shop", "shopify", "cards"],   // [shopping-payments]
        "composio": ["composio", "connect apps", "api key", "gmail", "slack", "apps"],   // [composio-row]
        "webhooks": ["webhooks", "hooks", "triggers"],
        "import-sessions": ["import", "claude", "codex", "conversation", "sessions"],
        "openclaw-workboard": ["workboard", "kanban", "board", "cards", "tasks", "sessions board"],
        "openclaw-dashboards": ["dashboards", "widgets", "boards", "progress cards"],
        "openclaw-live": ["terminal", "browser", "desktop", "shell", "screencast", "live workspace"],
        "openclaw-systems": ["systems", "cloud workers", "crabbox", "worktrees", "backup", "storage", "portals", "environments"],
        "openclaw-custodian": ["custodian", "ask openclaw", "system agent", "assistant", "changes"],
        "openclaw-dreaming": ["dreaming", "dreams", "dream diary", "sleep", "consolidate", "memory health", "embeddings"],
        "openclaw-activity": ["activity", "audit", "runs", "suggestions", "timeline"],
        "openclaw-memory": ["memory", "wiki", "search", "embeddings", "active memory"],
        "openclaw-memory-import": ["memory import", "migration", "claude", "codex", "backfill", "session backfill"],
        "openclaw-meetings": ["meetings", "transcripts", "logbook", "standup", "timeline"],
        "openclaw-skills": ["skills", "clawhub", "library", "tools", "catalog"],
        "openclaw-skill-workshop": ["workshop", "skill workshop", "proposals", "self-learning"],
        "openclaw-plugins": ["plugins", "extensions", "marketplace", "add-ons"],
        "openclaw-mcp": ["mcp", "servers", "apps", "connectors", "oauth"],
        "openclaw-models": ["models", "providers", "api key", "oauth", "openai", "anthropic", "claude", "gemini", "ollama"],
        "openclaw-search": ["search", "web search", "brave", "perplexity", "tavily", "exa"],
        "openclaw-config": ["config", "json", "json5", "gateway config", "schema", "security", "automation"],
        "openclaw-secrets": ["secrets", "env", "environment", "api keys", "credentials", "dotenv", "vault"],
        "openclaw-approvals": ["approvals", "exec", "allowlist", "grants", "security", "permissions"],
        "openclaw-questions": ["questions", "ask", "clarify", "inbox", "prompts", "secret store"],
        "openclaw-voice": ["voice", "speech", "tts", "talk", "voice wake", "audio"],
        "openclaw-labs": ["labs", "experimental", "code mode", "tool search", "feature flags"],
        "openclaw-profile": ["profile", "github", "artifacts", "users", "avatar", "display name"],
        "openclaw-debug": ["debug", "diagnostics", "rpc", "lanes", "events", "presence"],
    ]

    static func normalize(_ text: String) -> String { SettingsSearch.normalize(text) }

    struct Query: Sendable {
        let name: String
        let terms: [String]
        init(_ text: String) {
            name = normalize(text)
            terms = name.split(separator: " ").map(String.init)
        }
    }

    /// Ordered and immutable. Replacing the catalog drops invisible rows and preserves the
    /// FIRST occurrence even when only a later duplicate would have matched.
    struct Index: Sendable {
        private struct Entry: Sendable {
            let item: Item
            let name: String
            let words: [Substring]
            let all: String
            init(_ item: Item) {
                self.item = item
                name = normalize(item.title)
                words = name.split(separator: " ")
                all = normalize(([item.title, item.detail] + item.keywords).joined(separator: " "))
            }
            func score(_ q: Query) -> Int? {
                guard !q.terms.isEmpty else { return nil }
                if name == q.name { return -1 }
                if name.hasPrefix(q.name) { return 0 }
                guard q.terms.allSatisfy({ all.contains($0) }) else { return nil }
                if q.terms.allSatisfy({ term in words.contains { $0.hasPrefix(term) } }) { return 1 }
                return q.terms.allSatisfy { name.contains($0) } ? 2 : 3
            }
        }
        private let entries: [Entry]
        private let positions: [String: Int]

        init(_ items: [Item], previous: Index? = nil) {
            var rows: [Entry] = [], offsets: [String: Int] = [:]
            for item in items {
                if Task.isCancelled { break }
                guard offsets[item.id] == nil else { continue }
                offsets[item.id] = rows.count
                if let previous, let i = previous.positions[item.id], previous.entries[i].item == item {
                    rows.append(previous.entries[i])
                } else { rows.append(Entry(item)) }
            }
            entries = rows
            positions = offsets
        }

        fileprivate static func score(_ item: Item, _ query: Query) -> Int? { Entry(item).score(query) }

        func group(_ kind: Kind, _ query: Query, cap: Int = limit) -> Group? {
            guard !query.terms.isEmpty else { return nil }
            var buckets = Array(repeating: [Item](), count: 5), total = 0
            for entry in entries {
                if Task.isCancelled { return nil }
                guard let score = entry.score(query) else { continue }
                total += 1
                let bucket = score + 1
                if buckets[bucket].count < cap { buckets[bucket].append(entry.item) }
            }
            guard total > 0 else { return nil }
            var rows: [Item] = []
            rows.reserveCapacity(min(total, cap))
            for bucket in buckets { rows.append(contentsOf: bucket.prefix(cap - rows.count)) }
            return Group(kind: kind, rows: rows, total: total)
        }
    }

    static func score(_ query: String, title: String, keywords: [String] = [], detail: String = "") -> Int? {
        Index.score(Item(id: "", title: title, detail: detail, keywords: keywords), Query(query))
    }

    static func rank(_ items: [Item], query: String) -> [Item] {
        Index(items).group(.commands, Query(query), cap: .max)?.rows ?? []
    }

    /// Keep the same exact-match ranking and page/field deduplication as Settings.
    struct SettingsIndex: Sendable {
        private let index: SettingsSearch.Index
        init(_ entries: [SettingsSearchEntry]) { index = SettingsSearch.Index(entries) }

        func group(_ query: Query, shown: Set<String>) -> Group? {
            let matches = index.results(terms: query.terms, limit: limit) { entry in
                // A Settings-only synonym or a page below Go To's cutoff must still lead somewhere.
                guard entry.isPage, case .root(let id) = entry.target else { return true }
                return !shown.contains(morePageID(for: id))
            }
            guard !matches.isEmpty else { return nil }
            let rows = matches.map {
                Item(id: $0.id, title: $0.label, detail: $0.context.isEmpty ? "Settings" : "Settings › " + $0.context)
            }
            return Group(kind: .settings, rows: rows, total: rows.count)
        }
    }

    struct Catalog: Sendable {
        let pages, bots, sessions, actions: Index
        init(pages: [Item], bots: [Item], sessions: [Item], actions: [Item], previous: Catalog? = nil) {
            self.pages = Index(pages.map { item in
                var item = item
                item.keywords += pageKeywords[item.id] ?? []
                return item
            }, previous: previous?.pages)
            self.bots = Index(bots, previous: previous?.bots)
            self.sessions = Index(sessions, previous: previous?.sessions)
            self.actions = Index(actions, previous: previous?.actions)
        }

        func results(_ query: Query, settings: SettingsIndex, allSessions: Bool) -> [Group] {
            guard !query.terms.isEmpty else { return [] }
            var groups = [pages.group(.goTo, query), bots.group(.bots, query),
                          sessions.group(.sessions, query, cap: allSessions ? .max : limit)].compactMap { $0 }
            guard !Task.isCancelled else { return [] }
            let shown = Set(groups.first { $0.kind == .goTo }?.rows.map { $0.tabPageID ?? $0.id } ?? [])
            if let group = settings.group(query, shown: shown) { groups.append(group) }
            if let group = actions.group(.actions, query) { groups.append(group) }
            // Return opens the first visible row. Keep normal group order for partial matches.
            if let exact = groups.firstIndex(where: { $0.rows.first.map { normalize($0.title) } == query.name }), exact > 0 {
                groups.insert(groups.remove(at: exact), at: 0)
            }
            return groups
        }
    }

    /// Match destinations by route, never by title. The Tasks list and the Tasks switch share a name.
    private static func morePageID(for root: String) -> String {
        switch root {
        case "vault": return "passwords"
        case SettingsSearch.statusTarget, "openclaw:status": return "command-center"
        case "openclaw:channels": return "messaging"
        case "openclaw:files": return "files"
        default:
            if root.hasPrefix("more:") { return String(root.dropFirst("more:".count)) }
            if root.hasPrefix("openclaw:") { return "openclaw-" + root.dropFirst("openclaw:".count) }
            return root
        }
    }

    /// `pages`: the five tabs and every More row on show. `settings`: the Settings index. `allSessions`: after
    /// "Show All N". An empty query has no results (More shows as usual).
    static func results(query: String, pages: [Item], bots: [Item], sessions: [Item], settings: [SettingsSearchEntry],
                        actions: [Item], allSessions: Bool = false) -> [Group] {
        Catalog(pages: pages, bots: bots, sessions: sessions, actions: actions)
            .results(Query(query), settings: SettingsIndex(settings), allSessions: allSessions)
    }

    /// Commands that duplicate a result lend it their shortcut instead of appearing twice.
    static func addingCommands(_ commands: [Item], to groups: [Group], query: Query) -> [Group] {
        guard !commands.isEmpty else { return groups }
        var out = groups
        let named = commands.map { (normalize($0.title.replacingOccurrences(of: "…", with: "")), $0) }
        var shown = Set<String>()
        for g in out.indices {
            for r in out[g].rows.indices {
                let title = normalize(out[g].rows[r].title)
                shown.insert(title)
                if out[g].kind == .actions, out[g].rows[r].keys == nil {
                    out[g].rows[r].keys = named.first { $0.0 == title }?.1.keys
                }
            }
        }
        let items = named.compactMap { shown.contains($0.0) ? nil : $0.1 }
        if let group = Index(items).group(.commands, query) { out.append(group) }
        return out
    }

    /// [Mac AAA 2026-11-16] Where Open Quickly's mark starts: the row whose name is exactly what was typed, wherever its
    /// group sits, else the first row. "New Chat" + Return opened Settings › Personality (Settings come before Actions,
    /// and the first row was what Return took), checked in the running app.
    static func startRow(_ groups: [Group], query: String) -> (section: Int, row: Int) {
        let wanted = normalize(query)
        for (section, group) in groups.enumerated() {
            if let row = group.rows.firstIndex(where: { normalize($0.title) == wanted }) { return (section, row) }
        }
        return (0, 0)
    }

    /// The first row Return opens.
    static func first(_ groups: [Group]) -> (kind: Kind, item: Item)? {
        groups.first.flatMap { group in group.rows.first.map { (group.kind, $0) } }
    }

    // MARK: Actions

    struct ActionFacts: Sendable, Equatable {
        var writable = true          // not a read-only gateway
        var kanban = false           // the Kanban page is on
        var commandCenter = false    // More lists Status & Maintenance (the gateway answers it)
        var version: String? = nil   // the gateway's Hermes version
        var openClaw = false         // stock OpenClaw gateway (hides Hermes-only actions)
    }

    /// "1.2.3" from "v1.2.3+abc" (`shortVersion`, `S/settings-ios-list.tsx:345`).
    static func shortVersion(_ version: String) -> String {
        var text = version.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let cut = text.firstIndex(where: { $0 == "+" || $0 == "-" }) { text = String(text[..<cut]) }
        return text
    }

    /// Each action shows only where its feature exists and the gateway is writable.
    static func actions(_ facts: ActionFacts) -> [Item] {
        var out: [Item] = []
        if facts.writable {
            out.append(Item(id: "new-chat", title: "New Chat", keywords: ["chat", "message", "start", "compose"], symbol: "square.and.pencil"))
            out.append(Item(id: "new-bot", title: facts.openClaw ? "New Agent" : "New Bot",
                            keywords: ["bot", "agent", "profile", "create", "add"], symbol: "plus.circle"))
            if !facts.openClaw {
                if facts.kanban {
                    out.append(Item(id: "new-task", title: "New Kanban Task", keywords: ["kanban", "task", "card", "add"], symbol: "plus.rectangle.on.rectangle"))
                }
                if facts.commandCenter {
                    out.append(Item(id: "restart-gateway", title: "Restart Gateway", keywords: ["restart", "reboot", "gateway"],
                                    symbol: "arrow.clockwise"))
                    let version = facts.version.map(shortVersion).flatMap { $0.isEmpty ? nil : "Hermes " + $0 } ?? ""
                    out.append(Item(id: "update-hermes", title: "Update Hermes", detail: version,
                                    keywords: ["update", "upgrade", "version"], symbol: "arrow.down.circle"))
                }
            }
        }
        if !facts.openClaw {
            out.append(Item(id: "perf-logs", title: "Send Performance Logs", detail: "Settings › About",
                            keywords: ["performance", "logs", "diagnostics", "janky"], symbol: "waveform.path.ecg"))
        }
        return out
    }
}
