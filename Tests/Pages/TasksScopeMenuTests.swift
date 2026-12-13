import Testing
import UIKit
@testable import HermesHQNative

@MainActor
struct TasksScopeMenuTests {
    private var bots: [Bot] {
        ["ivy", "default", "otto"].map { id in
            Bot(id: id, name: id == "default" ? "Hermes" : id.capitalized, role: nil, preview: nil,
                lastActive: nil, isWorking: false, unread: false, pinned: false, pinOrder: nil,
                sectionName: nil, hidden: false, canonicalSessionId: nil, head: nil)
        }
    }

    @Test func singleLineSubmenuAndFilterStripAgreeOnEffectiveScope() throws {
        let key = "test.tasks.scope.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let account = GatewayAccount(id: "demo", baseURL: URL(string: "https://example.com")!,
                                     kind: .password, username: "demo", label: "Demo")
        let scope = PagesScope(account: account, key: key)
        for (value, name) in [(PagesScope.all, "All Bots"), (PagesScope.me, "Just Me"), ("otto", "Otto"), ("removed", "All Bots")] {
            scope.set(value)
            let menu = ScopeMenu.filter(scope: scope, bots: bots)
            #expect(menu.title == "Bots")
            #expect(menu.subtitle == nil)
            #expect(menu.accessibilityValue == name)
            #expect(menu.image != nil)
            #expect(menu.options.contains(.singleSelection))
            #expect(!menu.options.contains(.displayInline))
            let all = try #require(menu.children[0] as? UIAction)
            let me = try #require(menu.children[1] as? UIAction)
            let botGroup = try #require(menu.children[2] as? UIMenu)
            #expect([all.title, me.title] == ["All Bots", "Just Me"])
            #expect(me.image != nil)
            #expect(botGroup.options.contains(.displayInline))
            let botActions = botGroup.children.compactMap { $0 as? UIAction }
            #expect(botActions.map(\.title) == ["Hermes", "Ivy", "Otto"])
            let selected = ([all, me] + botActions).filter { $0.state == .on }
            #expect(selected.map(\.title) == [name])
            let strip = TaskActiveFilter.make(scope: scope.effective(bots: bots), bots: bots, priority: nil, tag: nil)
            #expect(strip.map(\.text) == (name == "All Bots" ? [] : [name]))
        }
    }

    @Test func namedSummaryKeepsEachSelectionAndAnnouncesResultCount() {
        let filters = TaskActiveFilter.make(scope: "ivy", bots: bots, priority: 1, tag: "launch")
        #expect(filters.map(\.id) == [.bot, .priority, .tag])
        #expect(filters.map(\.text) == ["Ivy", "High priority", "#launch"])
        #expect(TaskActiveFilter.summary(filters) == "Ivy + 2 filters")
        #expect(TaskActiveFilter.announcement(filters, count: 0) == "Ivy, High priority, #launch. 0 results.")
        let withoutTag = TaskActiveFilter.make(scope: "ivy", bots: bots, priority: 1, tag: nil)
        #expect(TaskActiveFilter.summary(withoutTag) == "Ivy + 1 filter")
        #expect(TaskActiveFilter.announcement(withoutTag, count: 1) == "Ivy, High priority. 1 result.")
        let withoutBot = TaskActiveFilter.make(scope: PagesScope.all, bots: bots, priority: 1, tag: "launch")
        #expect(TaskActiveFilter.announcement(withoutBot, count: 2) == "All Bots, High priority, #launch. 2 results.")
        let onlyMe = TaskActiveFilter.make(scope: PagesScope.me, bots: bots, priority: nil, tag: nil)
        #expect(TaskActiveFilter.summary(onlyMe) == "Just Me")
        #expect(TaskActiveFilter.announcement([], count: 3) == "All Bots. 3 results.")
    }

    @Test func jobsAndTasksRequireALoadedListBeforeReportingAMiss() {
        let query = "  report  "
        func state(hasList: Bool, loading: Bool, matches: Bool = false) -> PageStates.ListState {
            PageStates.listState(hasList: hasList, loading: loading, error: "Offline", query: query, matches: matches)
        }
        #expect(state(hasList: false, loading: false) == .failed("Offline"))
        #expect(state(hasList: false, loading: true) == .pending)
        #expect(state(hasList: true, loading: false) == .searchMiss("report"))
        #expect(state(hasList: true, loading: false, matches: true) == .content)
        #expect(state(hasList: true, loading: true, matches: true) == .content)
        #expect(PageStates.listState(hasList: true, loading: false, error: nil, query: "  ", matches: false) == .empty)
    }

    @Test func compactScopeStaysInlineUnlessTasksOptsIn() throws {
        let key = "test.tasks.scope.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let account = GatewayAccount(id: "demo", baseURL: URL(string: "https://example.com")!,
                                     kind: .password, username: "demo", label: "Demo")
        let scope = PagesScope(account: account, key: key)
        let bar = ScopeBarItem()
        let navigation = UINavigationItem()
        let extra = UIDeferredMenuElement.uncached { done in done([]) }
        bar.compact = true
        bar.update(scope: scope, bots: bots, on: navigation, menuExtra: extra, me: true)
        let inline = try #require(bar.item.menu?.children.first as? UIMenu)
        #expect(inline.options.contains(.displayInline))
        #expect((inline.children.first as? UIAction)?.title == "All Bots")
        bar.update(scope: scope, bots: bots, on: navigation, menuExtra: extra, me: true, scopeInMenuExtra: true)
        #expect(bar.item.menu?.children.count == 1)
        #expect(bar.item.menu?.children.first is UIDeferredMenuElement)
        bar.compact = false
        bar.update(scope: scope, bots: bots, on: navigation, menuExtra: extra, me: true)
        #expect(bar.item.title == "All Bots")
        #expect(bar.item.menu?.children.first is UIMenu)
    }
}
