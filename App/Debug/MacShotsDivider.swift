// [sidebar-separators] DEBUG: `-HQDebugMacShotsDivider YES`. Two pages that can join the sidebar are added (one saved
// between the main places: one list now, it stays there), a separator is added and moved, then the sidebar is
// photographed open, folded to faces and folded with names; `<name>-divider.txt` logs the order, the ⌘ keys and which
// moves are on. What was stored (tabs, the fold, the names) goes back at the end: the Debug app shares its container.

#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

extension MacShots {
    @MainActor static func dividerTour(_ window: UIWindow, tabs: MainTabController, name: String, folder: URL) async {
        guard let split = tabs.split else { return }
        let bar = split.macSidebar
        let accountId = tabs.services.account?.id
        let orderKey = accountId.map(TabOrder.key(for:)) ?? TabOrder.key
        let separatorKey = accountId.map(SidebarLayout.key(for:)) ?? SidebarLayout.key
        let stored = UserDefaults.standard.object(forKey: orderKey)
        let storedSeparators = UserDefaults.standard.object(forKey: separatorKey)   // [sidebar-separators]
        let wasFolded = UserDefaults.standard.bool(forKey: MacSidebar.collapsedKey)
        let wasNamed = MacSidebar.railNamed
        var log = "stored before: \(stored.map { "\($0)" } ?? "nothing (default)")\n"
        func state(_ label: String) {
            let places = tabs.placedTabs
            log += "\(label): [\(places.map { ($0.tabBarItem.title ?? "?") + (bar.isTool($0) ? "(tool)" : "") }.joined(separator: ", "))]\n"
            log += "  ⌘ keys: " + places.enumerated().compactMap { index, controller in
                KeyCommands.shortcut(forTab: index, among: places.map { $0.tabBarItem.tag }).map { "⌘\($0) \(controller.tabBarItem.title ?? "?")" }
            }.joined(separator: ", ") + "\n"
            log += "  divider: \(bar.debugDivider)\n"
        }
        func shoot(_ label: String) async {
            try? await Task.sleep(for: .seconds(1.2))
            state(label)
            MacShots.shoot(window, to: folder.appending(path: "\(name)-\(label).png"))
        }
        if MacSidebar.isCollapsed { bar.toggleCollapsed() }
        await shoot("0-default")

        let pages = SidebarEditing.addable().filter { if case .page = $0.choice { true } else { false } }.prefix(2).map(\.choice)
        log += "adding: \(pages.map(\.key))\n"
        var order = TabOrder.tabs(for: accountId).filter { if case .main = $0 { true } else { false } }
        if pages.count == 2 { order.insert(pages[0], at: min(1, order.count)); order.append(pages[1]) } else { order += pages }
        TabOrder.setTabs(order, for: accountId)
        log += "saved: \(TabOrder.tabs(for: accountId).map(\.key))\n"
        await shoot("1-open")
        for choice in TabOrder.tabs(for: accountId) {
            log += "  can move \(choice.key): up \(SidebarEditing.canMove(.place(choice), by: -1)) down \(SidebarEditing.canMove(.place(choice), by: 1))\n"
        }
        if let first = pages.first {
            SidebarEditing.move(.place(first), before: .place(.main(.sessions)))   // [sidebar-separators] one list: it lands there
            try? await Task.sleep(for: .seconds(0.6))
            state("dropped \(first.key) above Sessions")
        }
        // [sidebar-add-tools] Add to Sidebar's list (a system menu can't be photographed: its items as text), then the
        // first of the Tools added from it: it leaves Tools for the pages under the line.
        func list(_ menu: UIMenu, _ pad: String = "  ") -> String {
            menu.children.map { element in
                if let sub = element as? UIMenu { return "\(pad)— \(sub.title)\n" + list(sub, pad + "  ") }
                return "\(pad)\((element as? UIAction)?.title ?? "?")\n"
            }.joined()
        }
        let space = SidebarEditing.spaceMenu()
        if let add = space.children.compactMap({ ($0 as? UIMenu)?.children.first as? UIMenu }).first(where: { $0.title == "Add to Sidebar" }) {
            log += "Add to Sidebar:\n" + list(add)
        } else {
            log += "Add to Sidebar: none\n"
        }
        // [sidebar-separators] A separator added (at the end), moved up one row, and its menu.
        SidebarEditing.addSeparator()
        SidebarEditing.move(.separator(0), by: -1)
        log += "separator menu:\n" + list(SidebarEditing.separatorMenu(.separator(0)))
        log += "entries: \(SidebarLayout.entries(for: accountId).map(\.key))\n"
        await shoot("1a-separator")
        if let tool = SidebarEditing.addable().first(where: \.fromTools) {
            SidebarEditing.add(tool.choice)
            log += "added from Tools: \(tool.title)\n"
            await shoot("1b-added-tool")
        }
        MacSidebar.railNamed = false
        bar.toggleCollapsed()
        await shoot("2-folded")
        MacSidebar.railNamed = true
        bar.rebuild()
        await shoot("3-folded-named")

        MacSidebar.railNamed = wasNamed
        if MacSidebar.isCollapsed != wasFolded { bar.toggleCollapsed() }
        UserDefaults.standard.set(wasFolded, forKey: MacSidebar.collapsedKey)
        if let stored { UserDefaults.standard.set(stored, forKey: orderKey) } else { UserDefaults.standard.removeObject(forKey: orderKey) }
        if let storedSeparators { UserDefaults.standard.set(storedSeparators, forKey: separatorKey) } else { UserDefaults.standard.removeObject(forKey: separatorKey) }
        log += "restored: \(UserDefaults.standard.object(forKey: orderKey).map { "\($0)" } ?? "nothing (default)")\n"
        try? log.write(to: folder.appending(path: "\(name)-divider.txt"), atomically: true, encoding: .utf8)
        post(folder.appending(path: "\(name)-divider.txt"))
        try? await Task.sleep(for: .seconds(1.5))
    }
}
#endif
