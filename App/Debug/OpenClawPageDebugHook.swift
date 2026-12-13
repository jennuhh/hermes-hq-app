// DEBUG-only launch hook: one OpenClaw page on screen straight after launch, for pictures of every page in both looks
// (scripts/openclaw-look-shots.sh). Compiled out of Release. It needs an OpenClaw account (the stand-in gateway,
// scripts/fixtures/openclaw-gateway.py, signed in through SIMCTL_CHILD_HQN_SIGNIN_URL + …_OPENCLAW_TOKEN).
//
// - `-HQDebugOpenClawPage <route>`  the page, by its route id in App/Settings/SettingsNavigator+OpenClaw.swift
//                                   (`openclaw:models`, or just `models`). Pages that have no route of their own:
//                                   `worktrees`, `cloud-workers` (the Systems family opened on that page), `usage`
//                                   (More › Usage), `jobs` (the first job's page; `jobs-list` the Jobs tab),
//                                   `sessions` (Session Tools for the main chat), `session-groups` (the Session Groups
//                                   sheet), `agent-files` (= `files`), `chats` (the Chats tab; `chats-end` its foot, `chats-mid` scrolled
//                                   past the Main chats, `chats-archived` its Archived side, `chats-group` its first own
//                                   group opened: the open state is kept, so a second run closes it), `more-root` (the
//                                   More tab at its root), `settings-root` (Settings), `chat` / `chat:<bot>`
//                                   (a bot's Main chat; otto when none is named), `side:<session key>` (a side chat,
//                                   e.g. `side:agent:otto:hq-trip`, once the Chats list has it)
// - `-HQDebugOpenClawTab <title>`   …and pick the tab with that name on it ("Devices", "Run history"). Any `OCTabs`
//                                   bar that has a tab of that name takes it, once. Several names, split by commas,
//                                   reach tabs inside tabs ("Sources,Wiki"). On Dashboards, open the newest board
//                                   and select that tab, e.g. dashboards@Checks in openclaw-look-shots.sh.
// - `-HQDebugOpenClawScroll <pt>`  …and scroll the page that far down once it has loaded (4 s), for the bar's
//                                   scrolled look (its standard appearance, not the scroll-edge one at rest)
// - `-HQDebugOpenClawSend <text>`  [openclaw-look] …and, in a chat route, send that text once it is open (a turn at
//                                   work; the stand-in holds "APPROVE_ME" ones)
// - `-HQDebugOpenClawStatus <text>` …and, in a chat route, put that text in the status capsule under the bar, 5 s in
// - `-HQDebugOpenClawShot <path>`   [mac] …and write the window as a PNG to that path once the page has had
//                                   `-HQDebugOpenClawShotDelay <s>` (default 6) to load (the Mac has no `simctl io`)

#if DEBUG
import SwiftUI
import UIKit

@MainActor
enum OpenClawPageDebugHook {
    private static var defaults: UserDefaults { .standard }

    static var route: String? {
        guard let raw = defaults.string(forKey: "HQDebugOpenClawPage"), !raw.isEmpty else { return nil }
        return raw.hasPrefix("openclaw:") ? String(raw.dropFirst("openclaw:".count)) : raw
    }

    // MARK: Tabs

    private static var wantedTabs: [String] = (UserDefaults.standard.string(forKey: "HQDebugOpenClawTab") ?? "")
        .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    private static var takenBars: Set<String> = []

    /// The tab a bar should start on, when `-HQDebugOpenClawTab` names one of its tabs. Each bar is asked once.
    static func wantedTab<Tab: Hashable>(among tabs: [Tab], bar identifier: String, title: (Tab) -> String) -> Tab? {
        guard route != nil, !wantedTabs.isEmpty, !takenBars.contains(identifier) else { return nil }
        guard let tab = tabs.first(where: { wantedTabs.contains(title($0).lowercased()) }) else { return nil }
        takenBars.insert(identifier)
        return tab
    }

    // MARK: Opening

    static func applyAfterLaunch(_ root: MainTabController) {
        guard let route else { return }
        Task { @MainActor in
            // Signed in to an OpenClaw gateway, its bots listed and the tabs on screen (an environment sign-in is late).
            for _ in 0..<120 {
                if let app = root.services as? AppModel, app.account?.isOpenClaw == true, app.gateway != nil,
                   app.botsLoaded, !app.bots.isEmpty, root.view.window != nil { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .seconds(1))
            await open(route, root: root)
            scrollIfAsked(root)
            sendIfAsked(root)
            statusIfAsked(root)
            shootIfAsked(root)
        }
    }

    private static func open(_ route: String, root: MainTabController) async {
        guard let app = root.services as? AppModel, let client = app.gateway, let account = app.account, account.isOpenClaw else {
            AppLog.note("debug", "openclaw page \(route): no OpenClaw account")
            return
        }
        if route == "jobs" || route == "jobs-list" {
            root.select(.jobs)
            guard route == "jobs" else { return }
            for _ in 0..<40 {
                if let jobs = (root.selectedViewController as? UINavigationController)?.viewControllers.first as? JobsViewController,
                   let job = jobs.store.jobs.first {
                    jobs.openDetail(job.key)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return
        }
        // The More tab at its root (the tab bar over a tab's own page).
        if route == "more-root" {
            root.select(.more)
            (root.selectedViewController as? UINavigationController)?.popToRootViewController(animated: false)
            return
        }
        // The Chats tab with its first own group ("Your groups") opened, as a tap on its row opens it.
        if route == "chats-group" {
            root.select(.sessions)
            for _ in 0..<40 {
                let list = root.sessionsViewController
                if let group = list.groups.first(where: { SessionListPipeline.isOpenClawGroup($0.id) }) {
                    list.toggleGroup(group.id)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return
        }
        // The Chats tab, and a bot's Main chat (`chat`, or `chat:<bot>`) opened as a tapped alert opens it.
        if route == "chats" || route == "chats-end" || route == "chats-mid" || route == "chats-archived" {
            root.select(.sessions)
            if route == "chats-archived" {
                try? await Task.sleep(for: .seconds(2))
                root.sessionsViewController.pickArchivedSide(true)
                return
            }
            guard route != "chats" else { return }
            // The foot of the list (Messages, Groups, the folds), or its middle (Pinned, Your groups), once its rows are in.
            try? await Task.sleep(for: .seconds(3))
            guard let list = root.sessionsViewController.collectionView else { return }
            list.layoutIfNeeded()
            let top = -list.adjustedContentInset.top
            let bottom = max(top, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
            let y = route == "chats-end" ? bottom : min(bottom, top + list.bounds.height * 0.42)
            list.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            return
        }
        if route == "chat" || route.hasPrefix("chat:") {
            let bot = route.hasPrefix("chat:") ? String(route.dropFirst("chat:".count)) : "otto"
            root.select(.sessions)
            guard let found = app.bots.first(where: { $0.id == bot }) ?? app.bots.first,
                  let navigation = root.sessionsViewController.navigationController else { return }
            navigation.popToRootViewController(animated: false)
            let screen = app.makeChatScreen(app.chat(for: found))
            screen.hidesBottomBarWhenPushed = true
            screen.navigationItem.largeTitleDisplayMode = .never
            ChatViewController.push(screen, on: navigation) {}
            return
        }
        if route.hasPrefix("side:") {
            let key = String(route.dropFirst("side:".count))
            root.select(.sessions)
            guard let navigation = root.sessionsViewController.navigationController else { return }
            for _ in 0..<40 {   // the Chats list arrives after sign-in
                if let row = app.sessions.first(where: { $0.id == key }) {
                    navigation.popToRootViewController(animated: false)
                    let screen = app.makeChatScreen(app.chat(for: row))
                    screen.hidesBottomBarWhenPushed = true
                    screen.navigationItem.largeTitleDisplayMode = .never
                    ChatViewController.push(screen, on: navigation) {}
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            AppLog.note("debug", "openclaw side chat \(key): not in the list")
            return
        }
        if route == "manage-sessions" {
            root.select(.sessions)
            OpenClawManageSessions.present(from: root.sessionsViewController, services: app)
            return
        }
        if route == "session-groups" {
            let model = OpenClawGroupsManagerModel(client: client, onChanged: {})
            let sheet = UIHostingController(rootView: HQScaledRoot(OpenClawGroupsManagerSheet(model: model)))
            sheet.modalPresentationStyle = .formSheet
            root.select(.sessions)
            root.present(sheet, animated: false)
            return
        }
        let page: UIViewController? = switch route {
        case "worktrees": OpenClawSystemsWorktreesScreen.make(client: client, account: account, initialTab: .worktrees)
        case "cloud-workers": OpenClawSystemsWorktreesScreen.make(client: client, account: account, initialTab: .workers)
        case "settings-root": SettingsScreens.makeSettings(services: app)
        case "usage": MarketplaceAnywhere.context(app).flatMap { MorePages.factories["usage"]?($0) }
        case "sessions":
            OpenClawSessionWorkspaceScreen.make(client: client, account: account, sessionKey: client.openClawDefaultSessionKey,
                                                title: app.bots.first?.name ?? "Main")
        case "agent-files": SettingsNavigator.openClawPage("openclaw:files", app: app)
        default: SettingsNavigator.openClawPage("openclaw:" + route, app: app)
        }
        guard let page else {
            AppLog.note("debug", "openclaw page \(route): no such page")
            return
        }
        page.navigationItem.largeTitleDisplayMode = .never
        // On More's stack, as a tap on the page's row puts it; with no More tab, on the stack in front.
        root.select(.more)
        if let stack = root.selectedViewController as? UINavigationController {
            stack.popToRootViewController(animated: false)
            stack.pushViewController(page, animated: false)
        } else {
            let stack = UINavigationController(rootViewController: page)
            stack.modalPresentationStyle = .fullScreen
            root.present(stack, animated: false)
        }
        if !wantedTabs.isEmpty, let gallery = page as? MorePageController<OpenClawDashboardsView> {
            await openDashboardTab(gallery.rootView.content.content.model)
        }
    }

    private static func openDashboardTab(_ model: OpenClawDashboardsModel) async {
        // Wait for the gallery's own read and open the same board a tap on the first card would.
        for _ in 0..<80 {
            if let session = model.filteredSessions.first {
                model.openBoard(session)
                break
            }
            if model.galleryError != nil { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !model.selectedSessionKey.isEmpty else { return }
        for _ in 0..<80 {
            if let tab = wantedTab(among: model.tabs, bar: "openclaw.dashboards.tabs", title: { $0.title }) {
                model.selectedTabId = tab.tabId
                return
            }
            if model.boardError != nil || !model.tabs.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// `-HQDebugOpenClawScroll <pt>`: the front page's tallest scroll view moved that far down (as far as it goes).
    private static func scrollIfAsked(_ root: MainTabController) {
        let distance = defaults.double(forKey: "HQDebugOpenClawScroll")
        guard distance > 0 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard let stack = root.selectedViewController as? UINavigationController,
                  let page = stack.topViewController else { return }
            // A chat follows its newest row: its own debug scroll leaves that (toward older rows), as `-HQDebugScrollChat`.
            if let chat = page as? ChatViewController { chat.debugScroll(by: CGFloat(distance)); return }
            var found: [UIScrollView] = []
            @MainActor func walk(_ view: UIView) {
                if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { found.append(scroll) }
                for subview in view.subviews { walk(subview) }
            }
            walk(page.view)
            guard let list = found.max(by: { $0.bounds.height < $1.bounds.height }) else { return }
            let top = -list.adjustedContentInset.top
            let bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            list.setContentOffset(CGPoint(x: 0, y: min(top + distance, max(top, bottom))), animated: true)
        }
    }

    /// `-HQDebugOpenClawSend <text>`: the front chat sends that text (the composer's own submit), 3 s in.
    private static func sendIfAsked(_ root: MainTabController) {
        guard let text = defaults.string(forKey: "HQDebugOpenClawSend"), !text.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard let chat = (root.selectedViewController as? UINavigationController)?.topViewController as? ChatViewController else { return }
            chat.composer.text = text
            chat.composer.submit()
        }
    }

    /// `-HQDebugOpenClawStatus <text>`: the front chat's status capsule shows that text (until the chat next sets its own).
    private static func statusIfAsked(_ root: MainTabController) {
        guard let text = defaults.string(forKey: "HQDebugOpenClawStatus"), !text.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            ((root.selectedViewController as? UINavigationController)?.topViewController as? ChatViewController)?.debugStatus(text)
        }
    }

    /// [mac] `-HQDebugOpenClawShot <path>`: the window as a PNG, then the app quits (a picture run, one page a launch).
    private static func shootIfAsked(_ root: MainTabController) {
        guard let path = defaults.string(forKey: "HQDebugOpenClawShot"), !path.isEmpty else { return }
        let wait = defaults.object(forKey: "HQDebugOpenClawShotDelay") != nil ? defaults.double(forKey: "HQDebugOpenClawShotDelay") : 6
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            guard let window = root.view.window else { return }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? image.pngData()?.write(to: url)
            AppLog.note("debug", "openclaw page shot written")
        }
    }
}
#endif
