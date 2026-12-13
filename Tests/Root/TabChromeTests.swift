// 3x-morepages §1 (L852) and §9 (U8) against a real tab controller.
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct TabChromeTests {
    private func tabs() -> MainTabController {
        MainTabController(services: FakeAppServices()) { ChatViewController(session: $0) }
    }

    @Test func nativeTabColorsFollowTheWindowAppearance() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let set = ThemeResolver.resolve(ThemeState(skinID: "factory-dark"))
        ThemeTable.$testSet.withValue(set) {
            let window = UIWindow(windowScene: scene)
            let controller = tabs()
            window.rootViewController = controller
            window.isHidden = false
            defer { window.isHidden = true; window.rootViewController = nil }
            for style in [UIUserInterfaceStyle.light, .dark, .light] {
                window.overrideUserInterfaceStyle = style
                window.updateTraitsIfNeeded()
                controller.view.layoutIfNeeded()
                let tokens = set.tokens(dark: style == .dark)
                let bar = controller.tabBar
                #expect(bar.traitCollection.userInterfaceStyle == style)
                #expect(bar.tintColor == tokens.tabSelected.uiColor)
                #expect(bar.unselectedItemTintColor == tokens.tabIdle.uiColor)
            }
        }
    }

    /// The owner rejected the accessory over the tab bar (docs/owner-todo/morepages.md): nobody adds one by accident.
    @Test func noAccessorySitsOverTheTabBar() {
        let tabs = tabs()
        tabs.loadViewIfNeeded()
        #expect(tabs.bottomAccessory == nil)
        for index in 0..<(tabs.viewControllers?.count ?? 0) {
            tabs.selectedIndex = index
            #expect(tabs.bottomAccessory == nil)
        }
    }

    /// Every possible bar destination shares badge suppression, including Jobs and custom Tasks/Settings tabs.
    @Test func everyTabKeepsOneBadgeRenderer() throws {
        let savedOrder = UserDefaults.standard.object(forKey: TabOrder.key)
        defer {
            if let savedOrder { UserDefaults.standard.set(savedOrder, forKey: TabOrder.key) }
            else { UserDefaults.standard.removeObject(forKey: TabOrder.key) }
        }
        let choices = HQTab.movable.map(TabChoice.main) + TabChoice.pageIDs.map(TabChoice.page)
        for choice in choices {
            // No notification: isolate this controller from other controllers observing the owner's tab order.
            UserDefaults.standard.set(["bots", choice.key], forKey: TabOrder.key)
            let tabs = tabs()
            tabs.loadViewIfNeeded()
            let overlay = try #require(tabs.badgeOverlay)
            func page(tag: Int, title: String) -> UIViewController {
                let page = UIViewController()
                page.tabBarItem = UITabBarItem(title: title, image: UIImage(systemName: "circle"), tag: tag)
                return page
            }
            let candidate = page(tag: choice.tag, title: choice.key)
            let controllers = choice == .main(.bots)
                ? [candidate, page(tag: HQTab.more.rawValue, title: "More")]
                : [page(tag: HQTab.bots.rawValue, title: "Bots"), candidate, page(tag: HQTab.more.rawValue, title: "More")]
            tabs.setViewControllers(controllers, animated: false)
            #expect(tabs.tabBar.items?.contains { $0 === candidate.tabBarItem } == true, "\(choice.key) is on the tested bar")
            for (index, controller) in controllers.enumerated() { controller.tabBarItem.badgeValue = String(index + 2) }
            let counts = controllers.map { $0.tabBarItem.badgeValue }
            for style in [UIUserInterfaceStyle.light, .dark] {
                tabs.traitOverrides.userInterfaceStyle = style
                for index in controllers.indices {
                    tabs.selectedIndex = index
                    tabs.tabBar.scrollEdgeAppearance = nil
                    overlay.onChange?(true)
                    tabs.badgeChanged()
                    for appearance in [tabs.tabBar.standardAppearance, try #require(tabs.tabBar.scrollEdgeAppearance)] {
                        for layout in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
                            for state in [layout.normal, layout.selected] {
                                #expect(state.badgeBackgroundColor == UIColor.clear, "\(choice.key)")
                                #expect(state.badgeTextAttributes[.foregroundColor] as? UIColor == UIColor.clear, "\(choice.key)")
                            }
                        }
                    }
                    #expect(controllers.map { $0.tabBarItem.badgeValue } == counts, "custom bars and VoiceOver retain every count")
                    #expect(tabs.bottomAccessory == nil)
                }
            }
            overlay.onChange?(false)
            let fallback = UITabBarAppearance().stackedLayoutAppearance.normal.badgeBackgroundColor
            #expect(tabs.tabBar.standardAppearance.stackedLayoutAppearance.normal.badgeBackgroundColor == fallback)
            #expect(tabs.tabBar.scrollEdgeAppearance?.stackedLayoutAppearance.normal.badgeBackgroundColor == fallback)
        }
    }
    @Test func overlaySuppressesSystemBadgesInEveryBarAppearance() throws {
        let tabs = tabs()
        tabs.loadViewIfNeeded()
        let overlay = try #require(tabs.badgeOverlay)
        tabs.controller(for: .sessions)?.tabBarItem.badgeValue = "2"
        // A nil scroll-edge appearance asks UIKit for its default, not the customized standard appearance.
        tabs.tabBar.scrollEdgeAppearance = nil
        overlay.onChange?(true)
        for appearance in [tabs.tabBar.standardAppearance, try #require(tabs.tabBar.scrollEdgeAppearance)] {
            for layout in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
                for state in [layout.normal, layout.selected] {
                    #expect(state.badgeBackgroundColor == UIColor.clear)
                    #expect(state.badgeTextAttributes[.foregroundColor] as? UIColor == UIColor.clear)
                }
            }
        }
        #expect(tabs.controller(for: .sessions)?.tabBarItem.badgeValue == "2", "VoiceOver and custom bars retain the count")
        overlay.onChange?(false)
        let defaultColor = UITabBarAppearance().stackedLayoutAppearance.normal.badgeBackgroundColor
        #expect(tabs.tabBar.standardAppearance.stackedLayoutAppearance.normal.badgeBackgroundColor == defaultColor)
        #expect(tabs.tabBar.scrollEdgeAppearance?.stackedLayoutAppearance.normal.badgeBackgroundColor == defaultColor)
    }

    @Test func escapeContextFromTheControllerTree() throws {
        let tabs = tabs()
        tabs.loadViewIfNeeded()
        let stack = try #require(tabs.selectedViewController as? UINavigationController)
        #expect(EscapeRule.context(KeyCommands.escapeFacts(tabs)) == .tabRoot)
        #expect(KeyCommands.escapePageStep(tabs) == .nothing)

        stack.pushViewController(UIViewController(), animated: false)
        #expect(EscapeRule.context(KeyCommands.escapeFacts(tabs)) == .pushedPage)
        #expect(KeyCommands.escapePageStep(tabs) == .goBack)
        KeyCommands.escapeGoBack(tabs)
        #expect(stack.viewControllers.count == 1)
        KeyCommands.escapeGoBack(tabs)                       // a root is never popped
        #expect(stack.viewControllers.count == 1)

        // A page with unsaved edits runs its own Cancel instead of being popped.
        final class Editing: UIViewController, EscapeCancelling {
            var asked = 0, handles = true
            func escapeCancel() -> Bool { asked += 1; return handles }
        }
        let page = Editing()
        stack.pushViewController(page, animated: false)
        KeyCommands.escapeGoBack(tabs)
        #expect(page.asked == 1)
        #expect(stack.topViewController === page)
        page.handles = false                                 // nothing to guard: plain Back
        KeyCommands.escapeGoBack(tabs)
        #expect(stack.viewControllers.count == 1)

        // Every tab's root is a root.
        for index in 0..<(tabs.viewControllers?.count ?? 0) {
            tabs.selectedIndex = index
            #expect(KeyCommands.escapePageStep(tabs) == .nothing)
        }
    }

    /// ⌘[ (View › Back) goes back a pushed page, as Escape's last step does, and is off at a tab's root.
    @Test func commandBracketGoesBack() throws {
        let tabs = tabs()
        tabs.loadViewIfNeeded()
        let stack = try #require(tabs.selectedViewController as? UINavigationController)
        #expect(!KeyCommands.canGoBack(tabs))
        stack.pushViewController(UIViewController(), animated: false)
        #expect(KeyCommands.canGoBack(tabs))
        let back = KeyCommands.viewItems().compactMap { $0 as? UIMenu }.flatMap(\.children).compactMap { $0 as? UIKeyCommand }
            .first { $0.action == KeyCommands.back }
        #expect(back?.input == "[" && back?.modifierFlags == .command && back?.title == "Back")
        KeyCommands.escapeGoBack(tabs)
        #expect(stack.viewControllers.count == 1)
        #expect(!KeyCommands.canGoBack(tabs))
    }
}
