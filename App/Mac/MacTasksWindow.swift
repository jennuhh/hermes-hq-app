#if targetEnvironment(macCatalyst)
import UIKit

/// [mac-tasks-window] Standalone Mac window for Tasks, opened by double-clicking the Tasks icon in the sidebar
/// (or via "Open in New Window" on its context menu). Shares the active gateway's `TasksStore` with the main window
/// so every edit, check-off, and bot reply stays live in both windows. Like `MacFileWindow`, it is a separate scene
/// (`UIApplicationSupportsMultipleScenes` is enabled on Mac only) and is not restored on cold launch.
@MainActor enum MacTasksWindow {
    static let configurationName = "Tasks"
    static let activityType = "com.hermeshq.tasks-window"
    static let userInfoKey = "HQTasksWindow"
    static let frameKey = "HQMacTasksWindowFrame"

    /// The open Tasks window scene, if any.
    static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.first { $0.delegate is TasksSceneDelegate } as? UIWindowScene
    }

    static var delegate: TasksSceneDelegate? {
        scene?.delegate as? TasksSceneDelegate
    }

    /// Root controller of the open Tasks window, if any.
    static var controller: MacTasksWindowController? {
        scene?.windows.first?.rootViewController as? MacTasksWindowController
    }

    /// The live `TasksViewController` inside the standalone Tasks window, if open.
    static var tasksController: TasksViewController? {
        controller?.tasksController
    }

    /// True while the standalone Tasks window is AppKit's key window (or has a sheet over it).
    static var isKey: Bool {
        scene?.keyWindow?.hqIsAppKitKey == true
    }

    static var isOpen: Bool { scene != nil }

    /// Opens Tasks in its own window, or brings the existing Tasks window to the front.
    /// Returns false when signed out or when Tasks is disabled for the current gateway.
    @discardableResult static func open() -> Bool {
        guard MainTabController.current != nil, let context = MorePages.context, !TasksHub.isOff(context.account) else {
            return false
        }
        AppLog.note("mac", scene == nil ? "tasks window: open" : "tasks window: to the front")
        if let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
           app.value(forKey: "hidden") as? Bool == true {
            app.perform(NSSelectorFromString("unhideWithoutActivation"))
        }
        UIApplication.shared.requestSceneSessionActivation(
            scene?.session,
            userActivity: NSUserActivity(activityType: activityType),
            options: nil
        ) { error in
            AppLog.note("mac", "tasks window: couldn't open (\(error.localizedDescription))")
        }
        if let window = scene?.keyWindow ?? scene?.windows.first {
            window.hqMacOrderFront(activating: true)
        }
        return true
    }

    static func close() {
        guard let scene else { return }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
    }

    /// Rebuilds the open Tasks window after a gateway switch, or closes it if Tasks is off on the new gateway.
    static func accountChanged() {
        guard let controller else { return }
        guard let context = MorePages.context, !TasksHub.isOff(context.account) else {
            close()
            return
        }
        controller.reloadForAccount(store: TasksHub.store(context), context: context)
    }

    /// A Tasks window's session, also after a relaunch (marked in `userInfo` when it connects).
    static func isTasks(_ session: UISceneSession) -> Bool {
        session.configuration.name == configurationName || session.userInfo?[userInfoKey] as? Bool == true
    }

    /// The scene configuration for a Tasks window being connected.
    static func configuration(for session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration? {
        let asked = options.userActivities.contains { $0.activityType == activityType }
        guard asked || isTasks(session) else { return nil }
        let configuration = UISceneConfiguration(name: configurationName, sessionRole: session.role)
        configuration.delegateClass = TasksSceneDelegate.self
        return configuration
    }

    /// At cold launch: a Tasks window left open last time is not reopened (it needs the main window's active gateway).
    static func forgetRestored(_ application: UIApplication) {
        for session in application.openSessions where isTasks(session) {
            application.requestSceneSessionDestruction(session, options: nil)
        }
    }
}

/// Scene delegate for the standalone Mac Tasks window.
final class TasksSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var opening: CGRect?
    private var asks = 0
    private var keeps = false
    private var frameSaveWork: DispatchWorkItem?
    private var pendingFrame: CGRect?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        session.userInfo = (session.userInfo ?? [:]).merging([MacTasksWindow.userInfoKey: true]) { $1 }
        guard let windowScene = scene as? UIWindowScene,
              MainTabController.current != nil,
              let context = MorePages.context,
              !TasksHub.isOff(context.account) else {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
            return
        }
        windowScene.title = "Tasks"
        windowScene.titlebar?.titleVisibility = .hidden
        windowScene.titlebar?.toolbar = nil
        windowScene.sizeRestrictions?.minimumSize = TasksWindowLayout.minimumSize

        let saved = UserDefaults.standard.string(forKey: MacTasksWindow.frameKey)
        let main = MainTabController.current?.view.window?.windowScene?.effectiveGeometry.systemFrame
        let anchor = WindowFit.decode(saved, minimum: TasksWindowLayout.minimumSavedSize) ?? main ?? .zero
        let visible = MacSettingsWindow.visibleScreen(around: anchor)
        if let frame = TasksWindowLayout.initialFrame(saved: saved, main: main, visible: visible) {
            AppLog.note("mac", "tasks window: \(saved == nil ? "" : "as left, ")\(Int(frame.width))×\(Int(frame.height)) at \(Int(frame.minX)),\(Int(frame.minY))")
            opening = frame
            asks = 0
            windowScene.requestGeometryUpdate(.Mac(systemFrame: frame)) { _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.opening = nil
            self?.keeps = true
        }

        let window = UIWindow(windowScene: windowScene)
        MacToolTips.install(on: window)
        MacTitleBarClick.install(on: window)
        AppearanceSetting.apply(to: window)
        Theme.shared.adopt(window)
        let root = MacTasksWindowController(store: TasksHub.store(context), context: context)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        AppLog.note("mac", "tasks window: shown")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak window] in
            window?.hqMacOrderFront(activating: false)
        }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        window?.hqMacOrderFront(activating: true)
    }

    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
        let frame = windowScene.effectiveGeometry.systemFrame
        if let asked = opening {
            let there = abs(frame.minX - asked.minX) < 2 && abs(frame.minY - asked.minY) < 2
                && abs(frame.width - asked.width) < 2 && abs(frame.height - asked.height) < 2
            if there {
                opening = nil
                keeps = true
                return
            }
            if !frame.isEmpty, !windowScene.isFullScreen, asks < 6 {
                asks += 1
                windowScene.requestGeometryUpdate(.Mac(systemFrame: asked)) { _ in }
            }
            return
        }
        guard keeps, !windowScene.isFullScreen, !frame.isEmpty else { return }
        pendingFrame = frame
        frameSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let latest = self.pendingFrame else { return }
                self.pendingFrame = nil
                UserDefaults.standard.set(WindowFit.encode(latest), forKey: MacTasksWindow.frameKey)
            }
        }
        frameSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let latest = pendingFrame {
            frameSaveWork?.cancel()
            pendingFrame = nil
            UserDefaults.standard.set(WindowFit.encode(latest), forKey: MacTasksWindow.frameKey)
        }
        AppLog.note("mac", "tasks window: closed")
    }
}

/// Hosts `TasksViewController` in its own window, expanding cleanly to show an opened task or goal
/// beside the list (with a draggable divider) when wide, or full-width with a Close button when narrow.
final class MacTasksWindowController: UIViewController {
    private static let listWidthKey = MacSavedWidth.key("HQMacTasksWindowListWidth")

    private(set) var tasksController: TasksViewController
    private(set) var listNav: UINavigationController
    private let detailNav = UINavigationController()
    private let divider = MacPaneDivider(side: .leadingPane)

    private var wantedListWidth: CGFloat
    private var dragStartWidth: CGFloat = TasksWindowLayout.defaultListWidth
    private var themeToken: NSObjectProtocol?

    var hasDetail: Bool { !detailNav.viewControllers.isEmpty }
    var detailRoot: UIViewController? { detailNav.viewControllers.first }
    var detailTop: UIViewController? { detailNav.topViewController }
    var chatOnShow: ChatViewController? { detailNav.topViewController as? ChatViewController }

    init(store: TasksStore, context: MorePages.Context) {
        let tasks = TasksViewController(store: store, context: context)
        self.tasksController = tasks
        let nav = UINavigationController(rootViewController: tasks)
        nav.navigationBar.prefersLargeTitles = false
        nav.delegate = PushedPageTitles.shared
        self.listNav = nav
        let saved = UserDefaults.standard.double(forKey: Self.listWidthKey)
        self.wantedListWidth = saved > 0 ? CGFloat(saved) : TasksWindowLayout.defaultListWidth
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        if let themeToken { NotificationCenter.default.removeObserver(themeToken) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "mac-tasks-window"
        view.backgroundColor = HQPalette.panePage

        detailNav.navigationBar.prefersLargeTitles = false
        detailNav.delegate = PushedPageTitles.shared
        detailNav.view.isHidden = true

        addChild(listNav)
        view.addSubview(listNav.view)
        listNav.didMove(toParent: self)

        addChild(detailNav)
        view.addSubview(detailNav.view)
        detailNav.didMove(toParent: self)

        divider.lineColor = HQPalette.paneLine
        divider.isHidden = true
        divider.onDragBegan = { [weak self] in
            guard let self else { return }
            self.dragStartWidth = self.listNav.view.frame.width
        }
        divider.onDragDelta = { [weak self] delta in
            guard let self else { return }
            self.wantedListWidth = TasksWindowLayout.clampedListWidth(self.dragStartWidth + delta, totalWidth: self.view.bounds.width)
            self.layoutPanes()
        }
        divider.onDragEnded = { [weak self] delta in
            guard let self else { return }
            self.wantedListWidth = TasksWindowLayout.clampedListWidth(self.dragStartWidth + delta, totalWidth: self.view.bounds.width)
            UserDefaults.standard.set(Double(self.wantedListWidth), forKey: Self.listWidthKey)
            self.layoutPanes()
        }
        divider.onReset = { [weak self] in
            guard let self else { return }
            self.wantedListWidth = TasksWindowLayout.defaultListWidth
            UserDefaults.standard.removeObject(forKey: Self.listWidthKey)
            if !HQMotion.reduced {
                HQMotion.animate(HQMotion.pane, options: [.curveEaseInOut, .beginFromCurrentState], changes: { self.layoutPanes() })
            } else {
                self.layoutPanes()
            }
        }
        view.addSubview(divider)

        MacWindow.pageBar(tasksController)
        themeToken = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recolor() }
        }
        recolor()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPanes()
    }

    private func recolor() {
        view.backgroundColor = HQPalette.panePage
        divider.lineColor = HQPalette.paneLine
        MacWindow.pageBar(tasksController)
        if let root = detailRoot { MacWindow.pageBar(root) }
    }

    private func layoutPanes() {
        guard isViewLoaded else { return }
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let scale = max(view.window?.screen.scale ?? traitCollection.displayScale, 1)
        let panes = TasksWindowLayout.panes(
            bounds: view.bounds,
            hasDetail: hasDetail,
            wantedListWidth: wantedListWidth,
            rtl: rtl,
            scale: scale
        )
        listNav.view.isHidden = !panes.showsList
        detailNav.view.isHidden = !panes.showsDetail
        if panes.showsList, listNav.view.frame != panes.listFrame {
            listNav.view.frame = panes.listFrame
        }
        if panes.showsDetail, detailNav.view.frame != panes.detailFrame {
            detailNav.view.frame = panes.detailFrame
        }
        if let x = panes.dividerX {
            divider.isHidden = false
            divider.place(at: x + 1, height: view.bounds.height)
            view.bringSubviewToFront(divider)
        } else {
            divider.isHidden = true
        }
    }

    /// Shows a task or goal detail page beside the Tasks list (or full-width when the window is narrow).
    func openDetail(_ page: UIViewController, animated: Bool) {
        let close = UIBarButtonItem(image: UIImage(systemName: "xmark"), primaryAction: UIAction { [weak self] _ in
            self?.closeDetail(animated: true)
        })
        close.accessibilityLabel = "Close"
        close.accessibilityIdentifier = "tasks.window.detail.close"
        page.navigationItem.leftBarButtonItem = close
        MacWindow.pageBar(page)

        let wasOpen = hasDetail
        if animated && !wasOpen && !HQMotion.reduced && view.window != nil {
            let snapshot = view.snapshotView(afterScreenUpdates: false)
            detailNav.setViewControllers([page], animated: false)
            layoutPanes()
            if let snapshot {
                snapshot.frame = view.bounds
                snapshot.isUserInteractionEnabled = false
                view.addSubview(snapshot)
                HQMotion.animate(HQMotion.quick, options: [.curveEaseOut, .allowUserInteraction], changes: {
                    snapshot.alpha = 0
                }, completion: { _ in
                    snapshot.removeFromSuperview()
                })
            }
        } else {
            detailNav.setViewControllers([page], animated: false)
            layoutPanes()
        }
    }

    /// Closes the open task or goal detail pane and gives the full window back to the Tasks list.
    func closeDetail(animated: Bool) {
        guard hasDetail else { return }
        if let presented = detailNav.presentedViewController {
            presented.dismiss(animated: false)
        }
        detailNav.view.endEditing(true)
        if animated && !HQMotion.reduced && view.window != nil {
            let snapshot = view.snapshotView(afterScreenUpdates: false)
            detailNav.setViewControllers([], animated: false)
            tasksController.markOnShow(nil, keepsSelection: false)
            layoutPanes()
            if let snapshot {
                snapshot.frame = view.bounds
                snapshot.isUserInteractionEnabled = false
                view.addSubview(snapshot)
                HQMotion.animate(HQMotion.quick, options: [.curveEaseOut, .allowUserInteraction], changes: {
                    snapshot.alpha = 0
                }, completion: { _ in
                    snapshot.removeFromSuperview()
                })
            }
        } else {
            detailNav.setViewControllers([], animated: false)
            tasksController.markOnShow(nil, keepsSelection: false)
            layoutPanes()
        }
    }

    /// Replaces the Tasks page after a gateway switch while the window stays open.
    func reloadForAccount(store: TasksStore, context: MorePages.Context) {
        closeDetail(animated: false)
        let fresh = TasksViewController(store: store, context: context)
        tasksController = fresh
        listNav.setViewControllers([fresh], animated: false)
        MacWindow.pageBar(fresh)
        layoutPanes()
    }
}
#endif
