import Foundation
import Testing
#if targetEnvironment(macCatalyst)
import UIKit
#endif
@testable import HermesHQNative

/// [sidebar-separators] The Mac's sidebar as one list: separators stored beside `TabOrder`, moved and removed as any
/// place, and the old fixed divider carried over once.
@Suite struct SidebarLayoutTests {
    private func defaults() -> UserDefaults {
        let name = "SidebarLayoutTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private let sessions = SidebarEntry.place(.main(.sessions))
    private let jobs = SidebarEntry.place(.main(.jobs))
    private let tasks = SidebarEntry.place(.page("tasks"))
    private let files = SidebarEntry.place(.page("files"))
    private let all: (SidebarEntry) -> Bool = { _ in true }

    @Test func separatorsAreStoredAfterTheirPlaceAndReadBack() {
        let defaults = defaults()
        let layout: [SidebarEntry] = [sessions, .separator(0), jobs, tasks, .separator(1), files]
        #expect(SidebarLayout.set(layout, in: defaults))
        #expect(SidebarLayout.entries(in: defaults) == layout)
        #expect(defaults.stringArray(forKey: SidebarLayout.key) == ["sessions", "page.tasks"])
        // The places alone, for the iPhone's and iPad's bar (and an older build): no separator among them.
        #expect(TabOrder.tabs(in: defaults) == [.main(.sessions), .main(.jobs), .page("tasks"), .page("files")])
    }

    @Test func aSeparatorCanLeadTheList() {
        let (tabs, anchors) = SidebarLayout.split([.separator(0), sessions, jobs])
        #expect(anchors == [""])
        #expect(SidebarLayout.entries(tabs: tabs, anchors: anchors) == [.separator(0), sessions, jobs])
    }

    @Test func mainPlacesAndPagesMoveAcrossEachOther() {
        // The old divider kept a page under the main places: now a page moves above Sessions.
        let layout: [SidebarEntry] = [sessions, jobs, tasks]
        #expect(SidebarLayout.canMove(tasks, by: -1, in: layout, shown: all))
        let up = SidebarLayout.moving(tasks, by: -1, in: layout, shown: all)
        #expect(up == [sessions, tasks, jobs])
        #expect(SidebarLayout.moving(tasks, before: sessions, in: layout, shown: all) == [tasks, sessions, jobs])
        #expect(SidebarLayout.moving(sessions, before: nil, in: layout, shown: all) == [jobs, tasks, sessions])
    }

    @Test func aSeparatorMovesLikeAPlace() {
        let layout: [SidebarEntry] = [sessions, jobs, .separator(0), tasks]
        #expect(SidebarLayout.moving(.separator(0), by: -1, in: layout, shown: all) == [sessions, .separator(0), jobs, tasks])
        #expect(SidebarLayout.moving(.separator(0), by: 1, in: layout, shown: all) == [sessions, jobs, tasks, .separator(0)])
        #expect(!SidebarLayout.canMove(.separator(0), by: 1, in: [sessions, .separator(0)], shown: all))
        #expect(SidebarLayout.moving(.separator(0), before: sessions, in: layout, shown: all) == [.separator(0), sessions, jobs, tasks])
    }

    @Test func movesStepOverEntriesWithoutARow() {
        // Bots has no row while the bots are listed in the sidebar.
        let bots = SidebarEntry.place(.main(.bots))
        let layout: [SidebarEntry] = [bots, sessions, jobs]
        let shown: (SidebarEntry) -> Bool = { $0 != bots }
        #expect(!SidebarLayout.canMove(sessions, by: -1, in: layout, shown: shown))
        #expect(SidebarLayout.moving(jobs, by: -1, in: layout, shown: shown) == [bots, jobs, sessions])
    }

    @Test func separatorsAreNumberedTopToBottomAfterAMove() {
        let layout: [SidebarEntry] = [.separator(0), sessions, .separator(1), jobs]
        let moved = SidebarLayout.moving(.separator(1), before: sessions, in: layout, shown: all)
        #expect(moved == [.separator(0), .separator(1), sessions, jobs])
        let added = SidebarLayout.addingSeparator(to: [sessions, jobs])
        #expect(added == [sessions, jobs, .separator(0)])
        #expect(SidebarLayout.addingSeparator(to: added) == [sessions, jobs, .separator(0), .separator(1)])
    }

    @Test func removingAPlaceKeepsTheSeparatorAfterIt() {
        let layout: [SidebarEntry] = [sessions, jobs, tasks, .separator(0), files]
        #expect(SidebarLayout.removing(tasks, from: layout) == [sessions, jobs, .separator(0), files])
        #expect(SidebarLayout.removing(.separator(0), from: layout) == [sessions, jobs, tasks, files])
        #expect(SidebarLayout.adding(.page("files"), to: layout) == layout)   // already there
        #expect(SidebarLayout.adding(.page("review"), to: [sessions]) == [sessions, .place(.page("review"))])
    }

    @Test func aSeparatorWhosePlaceIsGoneIsDropped() {
        #expect(SidebarLayout.entries(tabs: [.main(.sessions)], anchors: ["page.tasks"]) == [sessions])
    }

    @Test func theOldDividerBecomesASeparatorOnce() {
        let defaults = defaults()
        // Settings › Tabs saved a page between the main places; the old sidebar drew the main places first. (Four
        // places: the test host is an iPhone, whose bar keeps four.)
        TabOrder.set([.main(.sessions), .page("tasks"), .main(.jobs), .page("files")], in: defaults)
        SidebarLayout.migrateIfNeeded(in: defaults, botsHaveRow: false)
        #expect(SidebarLayout.entries(in: defaults) == [sessions, jobs, .separator(0), tasks, files])
        // Once: a separator the user removes stays removed.
        SidebarLayout.set([sessions, jobs, tasks, files], in: defaults)
        SidebarLayout.migrateIfNeeded(in: defaults, botsHaveRow: false)
        #expect(SidebarLayout.entries(in: defaults) == [sessions, jobs, tasks, files])
    }

    @Test func gatewayEditsAreIsolatedAndEmptyOverridesFallback() {
        let defaults = defaults()
        let global: [SidebarEntry] = [sessions, .separator(0), jobs]
        SidebarLayout.set(global, in: defaults)
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == global)
        SidebarLayout.set([sessions, jobs], for: "demo-a", in: defaults)
        #expect(SidebarLayout.anchors(for: "demo-a", in: defaults) == [])
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == [sessions, jobs])
        #expect(SidebarLayout.entries(for: "demo-b", in: defaults) == global)
        SidebarLayout.set([jobs, .separator(0), sessions], for: "demo-b", in: defaults)
        #expect(TabOrder.tabs(for: "demo-b", in: defaults) == [.main(.jobs), .main(.sessions)])
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == [sessions, jobs])
        #expect(SidebarLayout.entries(in: defaults) == global)
        #expect(!SidebarLayout.set([sessions, jobs], for: "demo-a", in: defaults))
    }

    @Test func eachGatewayMigratesItsOwnOldDividerOnce() {
        let defaults = defaults()
        TabOrder.set([.main(.sessions), .page("tasks"), .main(.jobs)], for: "demo-a", in: defaults)
        TabOrder.set([.main(.sessions), .main(.jobs)], for: "demo-b", in: defaults)
        SidebarLayout.migrateIfNeeded(for: "demo-a", in: defaults, botsHaveRow: true)
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == [sessions, jobs, .separator(0), tasks])
        #expect(defaults.object(forKey: SidebarLayout.key) == nil)
        SidebarLayout.migrateIfNeeded(for: "demo-b", in: defaults, botsHaveRow: true)
        #expect(SidebarLayout.entries(for: "demo-b", in: defaults) == [sessions, jobs])
        SidebarLayout.set([tasks, sessions, jobs], for: "demo-a", in: defaults)
        SidebarLayout.migrateIfNeeded(for: "demo-a", in: defaults, botsHaveRow: true)
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == [tasks, sessions, jobs])
    }

    @Test func migrationKeepsLegacySeparatorsAndResetClearsEveryScope() {
        let defaults = defaults()
        let global: [SidebarEntry] = [sessions, .separator(0), jobs]
        SidebarLayout.set(global, in: defaults)
        SidebarLayout.migrateIfNeeded(for: "demo-a", in: defaults, botsHaveRow: true)
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == global)
        #expect(defaults.object(forKey: SidebarLayout.key(for: "demo-a")) == nil)
        SidebarLayout.set([jobs, sessions, .separator(0)], for: "demo-b", in: defaults)
        defaults.set("untouched", forKey: "demo.unrelated")
        SidebarLayout.resetAll(in: defaults)
        TabOrder.resetAll(in: defaults)
        #expect(SidebarLayout.anchors(in: defaults) == nil)
        #expect(SidebarLayout.anchors(for: "demo-b", in: defaults) == nil)
        #expect(SidebarLayout.entries(for: "demo-b", in: defaults) == TabOrder.defaultTabs.map(SidebarEntry.place))
        #expect(defaults.string(forKey: "demo.unrelated") == "untouched")
    }

    @Test func aGlobalMigrationDoesNotSuppressAnotherGatewaysDivider() {
        let defaults = defaults()
        SidebarLayout.migrateIfNeeded(in: defaults, botsHaveRow: true)
        TabOrder.set([.main(.sessions), .page("files"), .main(.jobs)], for: "demo-a", in: defaults)
        SidebarLayout.migrateIfNeeded(for: "demo-a", in: defaults, botsHaveRow: true)
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == [sessions, jobs, .separator(0), files])
        #expect(SidebarLayout.anchors(in: defaults) == [])
    }

    @Test func openClawUsesTheChatSlotAndKeepsLinesAndPinsWhenEditing() {
        let defaults = defaults()
        let legacy: [SidebarEntry] = [files, .place(.main(.workspace)), .separator(0), .place(.main(.bots)), tasks]
        SidebarLayout.set(legacy, for: "demo-a", in: defaults)
        let displayed = SidebarLayout.entries(for: "demo-a", openClaw: true, in: defaults)
        #expect(displayed == [files, .separator(0), sessions, tasks])
        #expect(SidebarLayout.entries(for: "demo-a", in: defaults) == legacy)
        #expect(!TabOrder.canHide(.main(.sessions), from: displayed.compactMap(\.place)))
        let moved = SidebarLayout.moving(sessions, before: files, in: displayed, shown: all)
        SidebarLayout.set(moved, for: "demo-a", in: defaults)
        #expect(SidebarLayout.entries(for: "demo-a", openClaw: true, in: defaults) == [sessions, files, .separator(0), tasks])
        #expect(TabOrder.tabs(for: "demo-a", in: defaults) == [.main(.sessions), .page("files"), .page("tasks")])
        #expect(TabOrder.tabs(for: "demo-b", in: defaults) == TabOrder.defaultTabs)
    }

    @Test func shortcutsFollowTheMixedOrderSkippingLinesAndUnavailablePages() {
        let defaults = defaults()
        let layout: [SidebarEntry] = [tasks, .separator(0), jobs, files, .separator(1), sessions]
        SidebarLayout.set(layout, in: defaults)
        let order = TabOrder.tabs(in: defaults)
        let built = [HQTab.sessions.rawValue, HQTab.jobs.rawValue, HQTab.more.rawValue, TabChoice.page("tasks").tag]
        let tags = TabOrder.arranged(built, tabs: order) { $0 }
        let targets = (0..<9).compactMap { TabShortcut.place(forShortcut: $0, keys: 9, tags: tags, numbersMore: false) }
        #expect(targets.map { tags[$0] } == [TabChoice.page("tasks").tag, HQTab.jobs.rawValue, HQTab.sessions.rawValue])
        #expect(SidebarLayout.entries(in: defaults) == layout)
        let openClaw = SidebarLayout.displayed(TabOrder.defaultTabs.map(SidebarEntry.place), openClaw: true)
        #expect(openClaw == [sessions, jobs])
    }

    #if targetEnvironment(macCatalyst)
    @MainActor @Test func footerAndContextMenuBothOfferASeparator() {
        func actions(_ elements: [UIMenuElement]) -> [String] {
            elements.flatMap { element -> [String] in
                if let menu = element as? UIMenu { return actions(menu.children) }
                return [element.title]
            }
        }
        let footer = actions(SidebarEditing.addMenuItems())
        #expect(footer.filter { $0 == SidebarLayout.separatorTitle }.count == 1)
        let context = actions(SidebarEditing.spaceMenu().children)
        #expect(footer.allSatisfy(context.contains))
        #expect(actions(SidebarEditing.separatorMenu(.separator(0)).children).contains("Remove Separator"))
    }
    #endif

    @Test func noSeparatorWhereThereWasNoDivider() {
        let onlyMains = defaults()
        SidebarLayout.migrateIfNeeded(in: onlyMains, botsHaveRow: false)
        #expect(SidebarLayout.entries(in: onlyMains) == TabOrder.defaultTabs.map(SidebarEntry.place))
        #expect(onlyMains.stringArray(forKey: SidebarLayout.key) == [])

        // Only Bots above the pages, and the bots listed in the sidebar: Bots had no row, so no line was drawn.
        let botsOnly = defaults()
        TabOrder.set([.main(.bots), .page("tasks")], in: botsOnly)
        SidebarLayout.migrateIfNeeded(in: botsOnly, botsHaveRow: false)
        #expect(SidebarLayout.entries(in: botsOnly) == [.place(.main(.bots)), tasks])
        let botsRow = defaults()
        TabOrder.set([.main(.bots), .page("tasks")], in: botsRow)
        SidebarLayout.migrateIfNeeded(in: botsRow, botsHaveRow: true)
        #expect(SidebarLayout.entries(in: botsRow) == [.place(.main(.bots)), .separator(0), tasks])
    }
}
