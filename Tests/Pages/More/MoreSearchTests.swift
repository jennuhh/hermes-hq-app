// 3x-morepages §18 (U17): More search's ranking, grouping and what it never offers.
import Testing
import UIKit
@testable import HermesHQNative

struct MoreSearchTests {
    @Test func foldingMatchesFoundationForEveryASCIIByteAndMixedScripts() {
        let ascii = (0...127).map { "  A \(Unicode.Scalar($0)!) b\(Unicode.Scalar($0)!)\t " }
        for text in ascii + ["\r\n \t", "Café İSTANBUL", "e\u{301} Straße", "👩🏽‍💻\u{a0}中文"] {
            let expected = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            #expect(MoreSearch.normalize(text) == expected)
        }
    }

    @Test func changingVisibilityAndMetadataInvalidatesTheWarmIndex() {
        var previous: MoreSearch.Catalog?
        var sessions = (0..<5000).map { MoreSearch.Item(id: String($0), title: "Café notes \($0)") }
        func search(_ phrase: String, all: Bool = false) -> [MoreSearch.Group] {
            let catalog = MoreSearch.Catalog(pages: [], bots: [], sessions: sessions, actions: [], previous: previous)
            previous = catalog
            return catalog.results(.init(phrase), settings: .init([]), allSessions: all)
        }
        #expect(search("cafe").first?.total == 5000)
        #expect(search("NOTES").first?.rows.map(\.id) == ["0", "1", "2", "3", "4", "5"])
        sessions.removeFirst()
        sessions[10].title = "Notes"
        sessions.append(sessions[10])
        #expect(search("notes").first?.rows.first?.id == "11")
        #expect(search("notes", all: true).first?.rows.count == 4999)
        sessions = []
        #expect(search("cafe").isEmpty)
    }

    typealias Item = MoreSearch.Item
    static let pages = [Item(id: "tab-bots", title: "Bots"), Item(id: "tab-sessions", title: "Sessions"), Item(id: "tab-jobs", title: "Jobs"),
                        Item(id: "settings", title: "Settings"), Item(id: "files", title: "Files"), Item(id: "review", title: "Review"),
                        Item(id: "command-center", title: "Status & Maintenance"), Item(id: "usage", title: "Usage"),
                        Item(id: "webhooks", title: "Webhooks"),
                        Item(id: "import-sessions", title: "Import Sessions"), Item(id: "star-map", title: "Star Map")]
    static let bots = [Item(id: "default", title: "Hermes", detail: "Bot"), Item(id: "research", title: "Research", detail: "Bot", keywords: ["research", "reads papers"]),
                       Item(id: "web", title: "Webster", detail: "Bot")]
    static let sessions = (1...9).map { Item(id: "s\($0)", title: "Web scrape \($0)", detail: "Research") }

    @Test func incrementalRankingKeepsFirstIDsAndStableBuckets() {
        let source = [Item(id: "0", title: "Other"), Item(id: "0", title: "Cafe"),
                      Item(id: "1", title: "Other", keywords: ["café"]), Item(id: "2", title: "McCafe"),
                      Item(id: "3", title: "The Cafe"), Item(id: "4", title: "Café A"), Item(id: "5", title: "Cafe B")]
        let index = MoreSearch.Index(source)
        let small = index.group(.sessions, MoreSearch.Query(" CAFÉ "), cap: 2)
        #expect(small?.rows.map(\.id) == ["4", "5"])
        #expect(small?.showAll == "Show All 5")
        #expect(index.group(.sessions, .init(" ")) == nil)
        var edited = source
        edited[2].keywords = ["new"]
        let updated = MoreSearch.Index(edited, previous: index)
        #expect(updated.group(.sessions, .init("cafe"))?.rows.map(\.id) == ["4", "5", "3", "2"])
        #expect(updated.group(.sessions, .init("NEW"))?.rows.map(\.id) == ["1"])
        #expect(index.group(.sessions, .init("new")) == nil)
    }

    @Test func catalogDropsRevokedActionsAndKeysStayOnMatchingActions() {
        let full = MoreSearch.Catalog(pages: [], bots: [], sessions: [], actions: MoreSearch.actions(.init(writable: true)))
        let limited = MoreSearch.Catalog(pages: [], bots: [], sessions: [], actions: MoreSearch.actions(.init(writable: false)), previous: full)
        let query = MoreSearch.Query("new chat")
        let groups = full.results(query, settings: .init([]), allSessions: false)
        let commands = [Item(id: "command-0", title: "New Chat…", keys: "⌘N")]
        let result = MoreSearch.addingCommands(commands, to: groups, query: query)
        #expect(result.map(\.kind) == [.actions])
        #expect(result.first?.rows.first?.keys == "⌘N")
        #expect(limited.results(query, settings: .init([]), allSessions: false).isEmpty)
    }

    func find(_ query: String, pages: [Item] = pages, actions: [Item] = MoreSearch.actions(.init(kanban: true, commandCenter: true, version: "v0.9.1+abc")),
              all: Bool = false) -> [MoreSearch.Group] {
        MoreSearch.results(query: query, pages: pages, bots: Self.bots, sessions: Self.sessions, settings: SettingsSearch.index(),
                           actions: actions, allSessions: all)
    }

    /// Audit 863 (08d-4): More search reads each page's own words (MorePages.pages), not only its shorter list.
    @MainActor @Test func aPagesOwnWordsFindIt() {
        let pages = [("messaging", "Messaging"), ("star-map", "Star Map"), ("spawn-tree", "Spawn Tree"),
                     ("command-center", "Status & Maintenance")].map { Item(id: $0.0, title: $0.1, keywords: MorePages.keywords(for: $0.0)) }
        func goTo(_ query: String) -> String? { find(query, pages: pages).first { $0.kind == .goTo }?.rows.first?.id }
        #expect(goTo("telegram") == "messaging")
        #expect(goTo("memory") == "star-map")
        #expect(goTo("subagents") == "spawn-tree")
        #expect(goTo("doctor") == "command-center")
        #expect(goTo("logs") == "command-center")
    }

    @MainActor @Test func gbrainSearchOpensTheSameDestinationBeforeAndAfterPinning() throws {
        let page = try #require(MorePages.pages.first { $0.id == PluginCatalogEntry.gbrainRowID })
        let row = Item(id: page.id, title: page.title, keywords: page.keywords)
        let pin = Item(id: "tab-2", title: page.title, detail: "Tab", keywords: page.keywords, tabPageID: page.id)
        for item in [row, pin] {
            for query in ["GBrain", "g brain", "knowledge base", "backlinks", "hermes-hq-gbrain"] {
                let results = find(query, pages: [item])
                #expect(MoreSearch.first(results)?.kind == .goTo)
                #expect(MoreSearch.first(results)?.item.id == item.id)
                #expect(results.flatMap(\.rows).filter { $0.title == "GBrain" }.count == 1)
            }
        }
    }

    @Test func anEmptyQueryFindsNothing() {
        #expect(find("").isEmpty)
        #expect(find("   ").isEmpty)
        #expect(MoreSearch.first(find("")) == nil)
    }

    @Test func chatBackgroundSearchFollowsLookChanges() {
        func results(_ query: String, look: Bool) -> [Item] {
            let entries = SettingsSearch.openClawIndex(connected: false, openClawLook: look)
            return MoreSearch.results(query: query, pages: [], bots: [], sessions: [], settings: entries, actions: [])
                .first { $0.kind == .settings }?.rows ?? []
        }
        for query in ["Chat Background", "Plain background", "Contour Lines"] {
            let rows = results(query, look: true)
            #expect(rows.map(\.id) == ["app:chat-background"])
            #expect(rows.first?.detail == "Settings › Appearance")
        }
        #expect(results("Contour Lines", look: false).isEmpty)
        #expect(results("Chat Background", look: false).first?.detail == "Settings › Backgrounds")
    }

    @Test func taskProgressSearchFindsOneChatSwitchAlongsideDashboardTools() {
        let id = "openclaw-dashboards"
        let page = Item(id: id, title: "Dashboards", keywords: SettingsSearch.openClawMoreKeywords[id] ?? [])
        let settings = SettingsSearch.openClawIndex(connected: true)
        let groups = MoreSearch.results(query: "task progress", pages: [page], bots: [], sessions: [],
                                        settings: settings, actions: [])
        #expect(groups.map(\.kind) == [.settings])
        #expect(groups.first?.rows.map(\.id) == ["app:show-task-progress"])
    }

    @MainActor @Test func matchedLettersKeepTheirOriginalSpellingAndTextSize() {
        let font = UIFont.preferredFont(forTextStyle: .footnote)
        let words = "Café · CAFÉ · notes"
        let result = MoreSearchUI.emphasized(words, terms: ["cafe"], font: font, weight: .medium)
        #expect(result.string == words)
        var matched: [String] = []
        result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            let drawn = value as? UIFont
            #expect(drawn?.pointSize == font.pointSize)
            if drawn != font { matched.append((words as NSString).substring(with: range)) }
        }
        #expect(matched == ["Café", "CAFÉ"])
    }

    @Test func groupsComeInTheSpecsOrder() {
        let groups = find("web")
        #expect(groups.map(\.kind) == [.goTo, .bots, .sessions, .settings])   // "Web Tools Open Private Addresses" (stress test #105)
        #expect(groups[0].rows.first?.title == "Webhooks")
        #expect(groups[1].rows.map(\.title) == ["Webster"])
        #expect(MoreSearch.first(groups)?.item.id == "webhooks")
        #expect(MoreSearch.Kind.allCases.map(\.title) == ["Go To", "Bots", "Sessions", "Settings", "Actions", "Commands"])
    }

    /// [Mac AAA 2026-11-16] Open Quickly's mark starts on the row named exactly what was typed ("New Chat" is an action,
    /// after the Settings group), else on the first row.
    @MainActor @Test func theMarkStartsOnAnExactName() {
        let newChat = find("new chat")
        let start = MoreSearch.startRow(newChat, query: "New Chat")
        #expect(newChat[start.section].kind == .actions)
        #expect(newChat[start.section].rows[start.row].id == "new-chat")
        let web = MoreSearch.startRow(find("web"), query: "web")
        #expect(web.section == 0 && web.row == 0)
    }

    @Test func sessionsStopAtSixAndOfferTheRest() {
        let group = find("web").first { $0.kind == .sessions }
        #expect(group?.rows.count == 6)
        #expect(group?.total == 9)
        #expect(group?.showAll == "Show All 9")
        let all = find("web", all: true).first { $0.kind == .sessions }
        #expect(all?.rows.count == 9)
        #expect(all?.showAll == nil)
        #expect(find("web").first { $0.kind == .goTo }?.showAll == nil)
    }

    @Test func exactNamesLeadBeforeEachCutoffAndAcrossGroups() {
        let pages = (0..<8).map { Item(id: "p\($0)", title: "Chat \($0)") }
        let settings = (0..<8).map {
            SettingsSearchEntry(id: "s\($0)", label: "Preferences \($0)", context: "Chat", target: .root("s\($0)"), isPage: true)
        } + [
            SettingsSearchEntry(id: "prefix", label: "Chat Bubbles", context: "Appearance", target: .root("chat-bubbles")),
            SettingsSearchEntry(id: "exact", label: "Chat", context: "App", target: .root("chat")),
        ]
        let hits = MoreSearch.results(query: " ChÁt  ", pages: pages, bots: [], sessions: [], settings: settings, actions: [])
        #expect(hits.map(\.kind) == [.settings, .goTo])
        #expect(hits.first?.rows.map(\.id) == ["exact", "prefix", "s0", "s1", "s2", "s3"])
        #expect(MoreSearch.first(hits)?.item.id == "exact")
        let withTab = MoreSearch.results(query: "chat", pages: pages + [Item(id: "tab-1", title: "Chat")],
                                         bots: [], sessions: [], settings: settings, actions: [])
        #expect(MoreSearch.first(withTab)?.item.id == "tab-1")
        #expect(withTab.first?.total == 9)
        #expect(MoreSearch.first(find("new chat"))?.item.id == "new-chat")
    }

    @Test func oneRoutePerPageEvenAsATabKeepingOtherMatchesAndControls() {
        let pages = [Item(id: "tab-1", title: "Passwords", tabPageID: "passwords"),
                     Item(id: "tasks", title: "Tasks"), Item(id: "connectors", title: "Connectors")]
        let settings = [
            SettingsSearchEntry(id: "vault", label: "Passwords", context: "Accounts", keywords: ["logins"], target: .root("vault"), isPage: true),
            SettingsSearchEntry(id: "connectors", label: "Connectors", context: "Capabilities", target: .root("connectors"), isPage: true),
            SettingsSearchEntry(id: "tasks", label: "Tasks", context: "Workspace", target: .root("row:tasks")),
        ]
        let catalog = MoreSearch.Catalog(pages: pages, bots: [], sessions: [], actions: [])
        let settingsIndex = MoreSearch.SettingsIndex(settings)
        func hits(_ query: String) -> [MoreSearch.Group] {
            catalog.results(.init(query), settings: settingsIndex, allSessions: false)
        }
        #expect(hits("passwords").map(\.kind) == [.goTo])
        #expect(hits("logins").map(\.kind) == [.settings])
        #expect(hits("connectors").map(\.kind) == [.goTo])
        #expect(hits("tasks").map(\.kind) == [.goTo, .settings])
        #expect(hits("passwords").map(\.kind) == [.goTo])
    }

    @Test func aPageOutsideTheGoToCutoffCanStillBeFoundInSettings() {
        let pages = (0..<MoreSearch.limit).map { Item(id: "p\($0)", title: "Status \($0)") }
            + [Item(id: "command-center", title: "Status & Maintenance")]
        func hits(_ query: String) -> [MoreSearch.Group] {
            MoreSearch.results(query: query, pages: pages, bots: [], sessions: [], settings: [SettingsSearch.statusEntry], actions: [])
        }
        #expect(hits("status").last?.rows.first?.id == SettingsSearch.statusEntry.id)
        #expect(hits("status & maintenance").map(\.kind) == [.goTo])
    }

    @Test func theWebsKeywordsFindPages() {
        #expect(find("git").first?.rows.map(\.id) == ["review"])
        #expect(find("codex").first?.rows.map(\.id) == ["import-sessions"])
        #expect(find("triggers").first?.rows.map(\.id) == ["webhooks"])
        // [status-page] Usage is its own page; Status & Maintenance is still found by its old name and its second part.
        #expect(find("usage").first { $0.kind == .goTo }?.rows.map(\.id) == ["usage"])
        #expect(find("tokens").first { $0.kind == .goTo }?.rows.map(\.id) == ["usage"])
        #expect(find("command center").first { $0.kind == .goTo }?.rows.map(\.id) == ["command-center"])
        #expect(find("maintenance").first { $0.kind == .goTo }?.rows.map(\.id) == ["command-center"])
        #expect(find("status").first { $0.kind == .goTo }?.rows.map(\.id) == ["command-center"])
        #expect(find("folder").first?.rows.map(\.id) == ["files"])
    }

    @Test func aHiddenPageIsNeverOffered() {
        let shown = Self.pages.filter { $0.id != "webhooks" && $0.id != "review" }
        #expect(find("webhooks", pages: shown).allSatisfy { $0.kind != .goTo })
        #expect(find("git", pages: shown).allSatisfy { $0.kind != .goTo })
        #expect(find("hooks", pages: shown).allSatisfy { group in !group.rows.contains { $0.id == "webhooks" } })
    }

    @Test func ranking() {
        #expect(MoreSearch.score("se", title: "Sessions") == 0)
        #expect(MoreSearch.score("se", title: "Import Sessions") == 1)
        #expect(MoreSearch.score("ss", title: "Sessions") == 2)
        #expect(MoreSearch.score("git", title: "Review", keywords: ["git"]) == 3)
        #expect(MoreSearch.score("xyz", title: "Review", keywords: ["git"]) == nil)
        #expect(MoreSearch.score("IMPORT ses", title: "Import Sessions") == 0)
        #expect(MoreSearch.score("ses imp", title: "Import Sessions") == 1)
        #expect(MoreSearch.score("café", title: "Cafe Notes") == 0)          // diacritics and case
        #expect(MoreSearch.score("import zzz", title: "Import Sessions") == nil)   // every word must match
        // prefix before word-prefix before substring before keyword
        let items = [Item(id: "k", title: "Review", keywords: ["sessions"]), Item(id: "sub", title: "Obsessions"),
                     Item(id: "word", title: "Import Sessions"), Item(id: "pre", title: "Sessions")]
        #expect(MoreSearch.rank(items, query: "sessions").map(\.id) == ["pre", "word", "sub", "k"])
        // one score keeps the given order; a repeated id shows once
        let same = [Item(id: "a", title: "Star Map"), Item(id: "b", title: "Start"), Item(id: "a", title: "Star Map")]
        #expect(MoreSearch.rank(same, query: "sta").map(\.id) == ["a", "b"])
    }

    @Test func samplehostSearchOpensTheSinglePhoneSettingsPage() {
        for query in ["samplehost", "samplehst API key", "voice connection", "caller ID", "call history"] {
            let settings = find(query).first { $0.kind == .settings }
            #expect(settings?.rows.filter { $0.id == "page:phone-calls" }.count == 1, "\(query)")
        }
    }

    @Test func settingsAreFoundAndSayWhereTheyLive() {
        let group = find("about").first { $0.kind == .settings }
        #expect(group != nil)
        #expect(group?.rows.allSatisfy { $0.detail.hasPrefix("Settings") } == true)
        #expect((group?.rows.count ?? 0) <= MoreSearch.limit)
    }

    @Test func hazeAndItsFormerNamesFindTheSameThemePicker() {
        let settings = SettingsSearch.index(side: .hermes)
        #expect(SettingsSearch.results("Factory", in: settings).contains { $0.target == .root("theme") })
        for query in ["Haze", "Haze Light", "Haze Dark", "Factory Light", "Factory Dark"] {
            let groups = MoreSearch.results(query: query, pages: Self.pages, bots: [], sessions: [], settings: settings, actions: [])
            #expect(groups.flatMap(\.rows).map(\.id) == ["app:theme"])
            #expect(SettingsSearch.results(query, in: settings).map(\.target) == [.root("theme")])
        }
        let reset = SettingsSearch.results("factory reset", in: settings)
        #expect(reset.contains { $0.target == .action("reset") })
        #expect(!reset.contains { $0.target == .root("theme") })
    }

    @Test func settingsResultsHaveUniqueIDsForSo() {
        let settings = SettingsSearch.index()
        let entries = SettingsSearch.results("so", in: settings)
        let fastModes = entries.filter { $0.id == "field:agent.service_tier" }
        #expect(fastModes.count == 1)
        #expect(fastModes.first?.context == "Main Model")

        let group = find("so").first { $0.kind == .settings }
        let ids = group?.rows.map(\.id) ?? []
        #expect(!ids.isEmpty)
        #expect(ids.count == Set(ids).count)
    }

    @Test func actionsShowOnlyWhereTheyWork() {
        let full = MoreSearch.actions(.init(kanban: true, commandCenter: true, version: "v0.9.1+abc"))
        #expect(full.map(\.id) == ["new-chat", "new-bot", "new-task", "restart-gateway", "update-hermes", "perf-logs"])
        #expect(full.first { $0.id == "update-hermes" }?.detail == "Hermes 0.9.1")
        #expect(full.first { $0.id == "update-hermes" }?.title == "Update Hermes")
        #expect(MoreSearch.actions(.init(kanban: false, commandCenter: false)).map(\.id) == ["new-chat", "new-bot", "perf-logs"])
        #expect(MoreSearch.actions(.init(writable: false, kanban: true, commandCenter: true)).map(\.id) == ["perf-logs"])
        #expect(MoreSearch.actions(.init(commandCenter: true, version: nil)).first { $0.id == "update-hermes" }?.detail == "")
        #expect(MoreSearch.actions(.init(commandCenter: true, version: " ")).first { $0.id == "update-hermes" }?.detail == "")
        let rest = find("rest").first { $0.kind == .actions }
        #expect(rest?.rows.first?.id == "restart-gateway")
        for item in full { #expect(!item.title.contains("Dispatch")) }
    }

    @Test func versionsReadShort() {
        #expect(MoreSearch.shortVersion("v1.2.3") == "1.2.3")
        #expect(MoreSearch.shortVersion(" 1.2.3-rc1 ") == "1.2.3")
        #expect(MoreSearch.shortVersion("V2.0+build") == "2.0")
        #expect(MoreSearch.shortVersion("") == "")
    }

    @Test func aLargeRosterStaysBounded() {
        let many = (0..<5000).map { Item(id: "s\($0)", title: "Session \($0)") }
        let groups = MoreSearch.results(query: "session 4", pages: [], bots: [], sessions: many, settings: [], actions: [])
        #expect(groups.first?.rows.count == 6)
        #expect((groups.first?.total ?? 0) > 6)
    }
}
