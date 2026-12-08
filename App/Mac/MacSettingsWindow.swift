#if targetEnvironment(macCatalyst)
import UIKit

/// [mac-settings-in-window] Settings lives inside the main Mac window (like Synara): opening Settings swaps the
/// leading sidebar to the iOS-matched Settings nav and displays the settings page inside `macCanvas`, keeping chats,
/// workspace tabs, and the inspector untouched underneath. Every existing caller (`⌘,`, sidebar gear, Open Quickly,
/// Add Provider…, Sidebar Settings…, Manage Gateways…) routes through this facade.
@MainActor enum MacSettingsWindow {
    static let configurationName = "Settings"
    static let activityType = "com.hermeshq.settings-window"

    /// Legacy external Settings scene (always nil now that Settings lives in-window).
    static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.first { $0.delegate is SettingsSceneDelegate } as? UIWindowScene
    }

    /// The active in-window Settings controller, when Settings is currently open in the main window.
    static var controller: MacSettingsController? {
        MainTabController.current?.split?.macSettings
    }

    /// True while in-window Settings is active in the key main window (so `⌘W`, `⌘F`, `⌘[`, `Esc` act on Settings).
    static var isKey: Bool {
        guard let split = MainTabController.current?.split, split.isShowingMacSettings else { return false }
        return split.viewIfLoaded?.window?.hqIsAppKitKey ?? true
    }

    /// Opens Settings in the main window (or keeps it open on the current section).
    @discardableResult static func open() -> Bool { openInWindow(section: nil, then: nil) }

    /// Toggles in-window Settings: closes back to chat when already open (with no modal sheet over it), opens otherwise.
    @discardableResult static func toggle() -> Bool {
        guard let split = MainTabController.current?.split else { return false }
        if let active = split.macSettings {
            if let presented = active.paneStack.presentedViewController {
                presented.dismiss(animated: true)
            } else {
                split.closeMacSettings(animated: true)
            }
            return true
        }
        return openInWindow(section: nil, then: nil)
    }

    /// Opens Settings in the main window directly on `section`, optionally supplying a custom root controller
    /// (so deep links like Add Provider… build their target root once instead of doubling) or running `then`.
    @discardableResult static func open(
        section: MacSettingsSection,
        rootOverride: ((SettingsRouter) -> UIViewController)? = nil,
        then: ((SettingsRouter) -> Void)? = nil
    ) -> Bool {
        openInWindow(section: section, rootOverride: rootOverride, then: then)
    }

    /// Opens Settings in the main window, mapping a legacy `SettingsCategory` to its default section, then runs `then`.
    @discardableResult static func open(category: SettingsCategory? = nil, then: @escaping (SettingsRouter) -> Void) -> Bool {
        openInWindow(section: category.map(MacSettingsSection.defaultSection(for:)), rootOverride: nil, then: then)
    }

    /// Legacy compatibility hook (no longer needed for in-window Settings).
    static var pendingPage: ((SettingsRouter) -> Void)?

    /// Legacy `SettingsRootController` accessor (nil for in-window Settings; see `controller`).
    static var root: SettingsRootController? {
        (scene?.windows.first?.rootViewController as? UINavigationController)?.viewControllers.first as? SettingsRootController
    }

    @discardableResult private static func openInWindow(
        section: MacSettingsSection?,
        rootOverride: ((SettingsRouter) -> UIViewController)? = nil,
        then: ((SettingsRouter) -> Void)?
    ) -> Bool {
        guard let split = MainTabController.current?.split else { return false }
        if let window = split.viewIfLoaded?.window, !window.hqIsAppKitKey {
            if let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
               app.value(forKey: "hidden") as? Bool == true {
                app.perform(NSSelectorFromString("unhideWithoutActivation"))
            }
            window.hqMacOrderFront(activating: true)
        }
        split.openMacSettings(section: section, rootOverride: rootOverride, animated: true, then: then)
        return true
    }

    static func close() {
        MainTabController.current?.split?.closeMacSettings(animated: true)
        if let scene {
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
        }
    }

    /// A legacy Settings window's session, also after a relaunch.
    static func isSettings(_ session: UISceneSession) -> Bool {
        session.configuration.name == configurationName || session.userInfo?[userInfoKey] as? Bool == true
    }
    static let userInfoKey = "HQSettingsWindow"
    static let frameKey = "HQMacSettingsWindowFrame"

    /// Claim any legacy restored Settings window session from an older build so `SettingsSceneDelegate` can
    /// immediately destroy it instead of letting AppDelegate fall through to `"Default"` and spawn a second main window.
    static func configuration(for session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration? {
        guard isSettings(session) else { return nil }
        return UISceneConfiguration(name: configurationName, sessionRole: session.role)
    }

    #if DEBUG
    /// `-HQDebugSettingsWindow <name>`: the Settings window opens 3 s after launch (and is photographed, above).
    private static var debugAsked = false
    static func openIfAsked() {
        // Once a launch (a gateway switch sets the main window up again).
        guard !debugAsked, UserDefaults.standard.string(forKey: "HQDebugSettingsWindow")?.isEmpty == false else { return }
        debugAsked = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            // [provider-add] Signed in for real, the main window comes once the gateway answers.
            for _ in 0..<60 where MainTabController.current == nil { try? await Task.sleep(for: .seconds(0.5)) }
            try? await Task.sleep(for: .seconds(2))
            // [provider-add] With `HQN_ADD_URL` (a stand-in saved as a second gateway at launch) the window shows that
            // gateway: switched to first, then back and the stand-in forgotten once photographed, and the app quits
            // (the Debug app's sign-in is shared by every run on this Mac).
            let gateways = (MainTabController.current?.services as? any SettingsServices)?.gateways
            var original = gateways?.accounts.first(where: \.isCurrent)?.id
            var added: String?
            // A run cut short left the stand-in in use: it is put back the same way at the end.
            if let gateways, let url = ProcessInfo.processInfo.environment["HQN_ADD_URL"].flatMap(URL.init(string:)),
               let current = gateways.accounts.first(where: \.isCurrent),
               current.account.baseURL.port == url.port, current.account.baseURL.host == url.host,
               let other = gateways.accounts.first(where: { !$0.isCurrent }) {
                added = current.id
                original = other.id
                try? await Task.sleep(for: .seconds(5))
            }
            if let gateways, let url = ProcessInfo.processInfo.environment["HQN_ADD_URL"].flatMap(URL.init(string:)),
               added == nil, let row = gateways.accounts.first(where: { !$0.isCurrent && $0.account.baseURL.port == url.port && $0.account.baseURL.host == url.host }) {
                let before = MainTabController.current
                try? await gateways.switchTo(row.id)
                added = row.id
                // The main window is set up again for the stand-in: Settings opened before that reads the old one.
                for _ in 0..<40 where MainTabController.current == nil || MainTabController.current === before {
                    try? await Task.sleep(for: .seconds(0.5))
                }
                try? await Task.sleep(for: .seconds(3))
            }
            if let gateways, let added, let original {
                let wait = max(4, UserDefaults.standard.double(forKey: "HQDebugSettingsWindowWait"))
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(wait + 8))
                    close()
                    try? await gateways.switchTo(original)
                    try? await Task.sleep(for: .seconds(4))
                    try? await gateways.remove(added)
                    try? await Task.sleep(for: .seconds(2))
                    AppLog.note("mac", "settings window shot: gateways now \(gateways.accounts.map { "\($0.hostAndPort)\($0.isCurrent ? " (current)" : "")" })")
                    exit(0)
                }
            }
            // [provider-add] `-HQDebugSettingsWindowPage providers|add|<preset id>`: Providers, its Add Provider
            // chooser, or a preset's page, in-window.
            if let page = UserDefaults.standard.string(forKey: "HQDebugSettingsWindowPage"), !page.isEmpty {
                let override: ((SettingsRouter) -> UIViewController)? = page == "add"
                    ? { router in SettingsPageController(title: "Providers", ProvidersPageView(router: router, startAdding: true)) }
                    : nil
                open(section: .providers, rootOverride: override) { router in
                    let preset = ProviderPreset.all.first(where: { $0.id == page })
                    guard let preset else { return }
                    let api = router.gatewaySettings?.settingsAPI
                    let env = EnvKeysModel(api: api, readOnly: false)
                    let custom = CustomProvidersModel(api: api, readOnly: false, account: MainTabController.current?.services.account?.id)
                    Task { @MainActor in
                        await env.load()
                        await custom.load()
                        try? await Task.sleep(for: .seconds(0.5))
                        let screen: UIViewController = switch ProviderAdding.route(preset, vars: env.vars) {
                        case .key(let info): SettingsPageController(title: preset.name, EnvKeyEditor(key: info.key, label: preset.name, model: env))
                        case .custom(let draft): SettingsPageController(title: preset.name, CustomProviderEditor(model: custom, router: router, original: draft))
                        }
                        screen.navigationItem.largeTitleDisplayMode = .never
                        router.push(screen)
                    }
                }
            } else {
                open()
            }
            if let name = UserDefaults.standard.string(forKey: "HQDebugSettingsWindow"), !name.isEmpty,
               let window = MainTabController.current?.view.window {
                SettingsWindowTour.startIfAsked(window: window, name: name)
                if UserDefaults.standard.string(forKey: "HQDebugSettingsTour")?.isEmpty != false {
                    DispatchQueue.main.asyncAfter(deadline: .now() + max(2.5, UserDefaults.standard.double(forKey: "HQDebugSettingsWindowWait"))) { [weak window] in
                        guard let window else { return }
                        MacShots.shoot(window, to: URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "\(name).png"))
                    }
                }
            }
        }
    }
    #endif

    /// The visible part (no menu bar, no Dock) of the screen `frame` (a system frame) is on, in system-frame terms.
    /// AppKit's `NSScreen`, by name: UIKit says nothing of the Dock. Nil when it can't be asked.
    static func visibleScreen(around frame: CGRect) -> CGRect? {
        func rect(_ screen: NSObject, _ key: String) -> CGRect? { (screen.value(forKey: key) as? NSValue)?.cgRectValue }
        guard let type = NSClassFromString("NSScreen") as? NSObject.Type, let screens = type.value(forKey: "screens") as? [NSObject],
              let first = screens.first, let main = rect(first, "frame") else { return nil }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        let visible = screens.compactMap { screen -> (whole: CGRect, visible: CGRect)? in
            guard let whole = rect(screen, "frame"), let visible = rect(screen, "visibleFrame") else { return nil }
            return (WindowFit.flipped(whole, main: main), WindowFit.flipped(visible, main: main))
        }
        return (visible.first { $0.whole.contains(middle) } ?? visible.first)?.visible
    }

    /// At launch: a Settings window left open last time is not reopened (its page needs the main window's gateway).
    static func forgetRestored(_ application: UIApplication) {
        for session in application.openSessions where isSettings(session) {
            application.requestSceneSessionDestruction(session, options: nil)
        }
    }
}

/// Legacy Settings window scene delegate: immediately destroys any restored Settings window session left over
/// from an older build so it never falls through to `"Default"` and opens a second main window.
final class SettingsSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
    }
}
#endif

#if targetEnvironment(macCatalyst)
extension UIWindow {
    /// [macpass-settings2] This window's AppKit window to the front with the keyboard (and the app forward when
    /// `activating`). A scene activation request alone leaves an open window behind the one in front, and a window
    /// opened while the app is hidden came up behind the main window. False when AppKit's window isn't found.
    /// [Mac AAA 2026-11-16] Whether AppKit's key window is this one (or a sheet over it). A scene's `isKeyWindow` stayed
    /// true for the Settings window after ⌘2 brought the main window forward with the keyboard, so the menus still
    /// read as Settings': ⌘W closed Settings instead of the chat, ⌘R and Hide Sidebar were off (seen in the running
    /// app). With the app in the background (no key window) the scene's own answer stands.
    private static let sharedNSApp: NSObject? =
        (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject

    var hqIsAppKitKey: Bool {
        guard let app = Self.sharedNSApp,
              let key = app.value(forKey: "keyWindow") as? NSObject else { return isKeyWindow }
        // [perf] Fast path: compare directly against our cached backing NSWindow pointer instead of copying
        // `uiWindows` on every menu validation call (50+ times per sweep).
        if let own = MacGlassShell.nsWindow(for: self) {
            var window: NSObject? = key
            while let here = window {
                if here === own { return true }
                window = here.value(forKey: "sheetParent") as? NSObject
            }
            return false
        }
        var window: NSObject? = key
        let uiWindowsSel = NSSelectorFromString("uiWindows")
        while let here = window {
            if here.responds(to: uiWindowsSel), (here.value(forKey: "uiWindows") as? [UIWindow])?.contains(self) == true {
                return true
            }
            window = here.value(forKey: "sheetParent") as? NSObject
        }
        return false
    }

    @discardableResult func hqMacOrderFront(activating: Bool) -> Bool {
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject],
              let ns = windows.first(where: { $0.responds(to: NSSelectorFromString("uiWindows"))
                  && ($0.value(forKey: "uiWindows") as? [UIWindow])?.contains(self) == true }) else {
            AppLog.note("mac", "window to the front: no AppKit window")
            return false
        }
        if activating {
            let activate = NSSelectorFromString("activate")   // as the Dock menu brings the app forward
            if app.responds(to: activate) { app.perform(activate) }
        }
        ns.perform(NSSelectorFromString("makeKeyAndOrderFront:"), with: nil)
        // makeKeyAndOrderFront: alone did not lift it over the app's other window while the app was not active.
        ns.perform(NSSelectorFromString("orderFrontRegardless"))
        AppLog.note("mac", "window to the front: \(ns.value(forKey: "title") as? String ?? "-")")
        return true
    }
}

private extension UIView {
    /// The Settings page's list (SwiftUI's own scroll view, made a moment after the page).
    var settingsScroll: UIScrollView? {
        if let scroll = self as? UIScrollView { return scroll }
        for sub in subviews { if let found = sub.settingsScroll { return found } }
        return nil
    }
}
#endif
