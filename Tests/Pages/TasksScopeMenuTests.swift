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

    @Test func submenuKeepsScopeChoicesAndCurrentSubtitle() throws {
        let key = "test.tasks.scope.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let account = GatewayAccount(id: "demo", baseURL: URL(string: "https://example.com")!,
                                     kind: .password, username: "demo", label: "Demo")
        let scope = PagesScope(account: account, key: key)
        for (value, subtitle) in [(PagesScope.all, "All Bots"), (PagesScope.me, "Just Me"), ("otto", "Otto"), ("removed", "All Bots")] {
            scope.set(value)
            let menu = ScopeMenu.filter(scope: scope, bots: bots)
            #expect(menu.title == "Bots")
            #expect(menu.subtitle == subtitle)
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
            #expect(selected.map(\.title) == [subtitle])
        }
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
