// Adaptive OpenClaw-native root shell for iPhone, iPad, and Mac Catalyst:
// - Compact (iPhone / narrow iPad): opens directly into Home (Main Chat) with a slide-over
//   left-edge sidebar drawer (Chip Mode + Team Mode) and modal Side Chat / Home Dock sheets.
// - Wide (iPad / Mac Catalyst >= 768pt): 2-column / 3-column layout with persistent OpenClaw
//   sidebar (⌘B), center chat/page stack, and optional right auxiliary rail for Side Chat (⇧⌘S)
//   or Home Dock + Ask OpenClaw (⇧⌘H).

import SwiftUI
import UIKit

@MainActor
final class OpenClawRootController: UIViewController {
    enum AuxiliaryMode: Equatable {
        case sideChat(sessionKey: String, title: String)
        case homeDock(startOnAskOpenClaw: Bool)
    }

    let store: OpenClawWorkspaceStore
    let services: any AppServices
    let makeChat: (any ChatSessionModel) -> UIViewController
    var onRequestSettings: (() -> Void)?
    var onRequestGatewaySwitcher: (() -> Void)?

    private var sidebarVC: OpenClawSidebarViewController!
    private let primaryNav = UINavigationController()
    private var auxiliaryContainer = UIView()
    private var auxiliaryVC: UIViewController?
    private var auxiliaryMode: AuxiliaryMode?

    // Compact drawer overlay views
    private let drawerBackdrop = UIControl()
    private let drawerContainer = UIView()
    private var isDrawerOpen = false

    // Wide layout state
    private var isSidebarHiddenOnWide = false
    private let sidebarWidth: CGFloat = 296
    private let auxiliaryWidth: CGFloat = 370
    private let sidebarHairline = UIView()
    private let auxiliaryHairline = UIView()

    // Cached side-chat models per session key (keeps up to 24 turns across switches)
    private var sideChatModels: [String: OpenClawSideChatModel] = [:]
    private var activeSessionKey: String?
    private var activeChatVC: ChatViewController?
    private var didOpenInitialHome = false

    private var isWideLayout: Bool {
        view.bounds.width >= 768
    }

    init(
        store: OpenClawWorkspaceStore,
        services: any AppServices,
        makeChat: @escaping (any ChatSessionModel) -> UIViewController
    ) {
        self.store = store
        self.services = services
        self.makeChat = makeChat
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.page

        let actions = OpenClawSidebarActions(
            onOpenSession: { [weak self] key, agentId in
                self?.openSession(key: key, agentId: agentId)
            },
            onOpenPage: { [weak self] page in
                self?.openGatewayPage(page)
            },
            onOpenAgentsRoster: { [weak self] in
                self?.openGatewayPage(.agents)
            },
            onOpenHomeDock: { [weak self] askOpenClaw in
                self?.openHomeDock(startOnAskOpenClaw: askOpenClaw)
            },
            onOpenSettings: { [weak self] in
                self?.setDrawerOpen(false, animated: true)
                self?.onRequestSettings?()
            },
            onOpenGatewaySwitcher: { [weak self] in
                self?.setDrawerOpen(false, animated: true)
                self?.onRequestGatewaySwitcher?()
            },
            onNewSession: { [weak self] agentId, groupId in
                self?.createAndOpenNewSession(agentId: agentId, groupId: groupId)
            },
            onNewAgent: { [weak self] in
                self?.openHomeDock(startOnAskOpenClaw: true)
            }
        )
        sidebarVC = OpenClawSidebarViewController(store: store, actions: actions)
        #if targetEnvironment(macCatalyst)
        sidebarVC.additionalSafeAreaInsets.top = 36
        #endif

        addChild(primaryNav)
        view.addSubview(primaryNav.view)
        primaryNav.didMove(toParent: self)

        sidebarHairline.backgroundColor = HQPalette.separator
        auxiliaryHairline.backgroundColor = HQPalette.separator
        auxiliaryContainer.backgroundColor = HQPalette.page
        view.addSubview(sidebarHairline)
        view.addSubview(auxiliaryHairline)
        view.addSubview(auxiliaryContainer)

        addChild(sidebarVC)
        drawerBackdrop.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        drawerBackdrop.alpha = 0
        drawerBackdrop.isHidden = true
        drawerBackdrop.addTarget(self, action: #selector(dismissDrawer), for: .touchUpInside)

        drawerContainer.backgroundColor = HQPalette.page
        drawerContainer.layer.shadowColor = UIColor.black.cgColor
        drawerContainer.layer.shadowOpacity = 0.22
        drawerContainer.layer.shadowRadius = 18
        drawerContainer.layer.shadowOffset = CGSize(width: 4, height: 0)

        view.addSubview(drawerBackdrop)
        view.addSubview(drawerContainer)

        let edgePan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleLeftEdgePan(_:)))
        edgePan.edges = .left
        view.addGestureRecognizer(edgePan)

        // Listen for in-chat Side Chat requests (/btw, /side, Ask in Side Chat)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSideChatRequest(_:)),
            name: .hqOpenClawOpenSideChat,
            object: nil
        )

        store.start()
        openInitialHomeIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPanes()
    }

    // MARK: Keyboard Shortcuts (⌘B, ⇧⌘S, ⇧⌘H, ⌘N)

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(title: "Toggle Sidebar", action: #selector(toggleSidebarCommand), input: "b", modifierFlags: .command),
            UIKeyCommand(title: "Side Chat", action: #selector(toggleSideChatCommand), input: "s", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Home Dock", action: #selector(toggleHomeDockCommand), input: "h", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "New Session", action: #selector(newSessionCommand), input: "n", modifierFlags: .command),
        ]
    }

    @objc private func toggleSidebarCommand() {
        if isWideLayout {
            isSidebarHiddenOnWide.toggle()
            if HQMotion.reduced { self.layoutPanes() } else { UIView.animate(withDuration: 0.2) { self.layoutPanes() } }
        } else {
            setDrawerOpen(!isDrawerOpen, animated: true)
        }
    }

    @objc private func toggleSideChatCommand() {
        if case .sideChat = auxiliaryMode {
            closeAuxiliary()
            return
        }
        guard let key = activeSessionKey else { return }
        let title = store.session(forKey: key)?.displayTitle ?? (OpenClawWorkspaceParser.isMainSessionKey(key) ? "Home" : key)
        openSideChat(sessionKey: key, title: title, initialQuestion: nil, quote: nil)
    }

    @objc private func toggleHomeDockCommand() {
        if case .homeDock = auxiliaryMode {
            closeAuxiliary()
            return
        }
        openHomeDock(startOnAskOpenClaw: false)
    }

    @objc private func newSessionCommand() {
        createAndOpenNewSession(agentId: store.activeAgentId, groupId: nil)
    }

    // MARK: Navigation

    func openInitialHomeIfNeeded() {
        guard !didOpenInitialHome else { return }
        didOpenInitialHome = true
        let homeKey = store.activeHomeSessionKey
        openSession(key: homeKey, agentId: store.activeAgentId)
    }

    func openSession(key: String, agentId: String) {
        setDrawerOpen(false, animated: true)
        store.selectedSessionKey = key
        activeSessionKey = key

        // If Home is opened full-page while Home Dock is open on Home tab, hide the dock to avoid duplicate composers.
        if case .homeDock(let askOpenClaw) = auxiliaryMode, !askOpenClaw, key == store.activeHomeSessionKey {
            closeAuxiliary()
        }

        let row = store.session(forKey: key)
        let isMain = row?.isMain ?? OpenClawWorkspaceParser.isMainSessionKey(key, mainKey: store.mainKey)
        let title = isMain ? (store.agent(forId: agentId)?.displayName ?? "Home") : (row?.displayTitle ?? OpenClawWorkspaceParser.fallbackDisplayName(forKey: key))

        let summary = SessionSummary(
            id: key,
            profile: agentId,
            title: title,
            preview: row?.preview,
            lastActive: row?.updatedAt.map { Date(timeIntervalSince1970: $0) },
            source: row?.channelSource ?? "desktop",
            unread: (row?.unreadCount ?? 0) > 0,
            isRunning: row?.isRunning ?? false,
            pinned: row?.isPinned ?? false,
            archived: row?.isArchived ?? false
        )

        let model = services.chat(for: summary)
        let chatVC = makeChat(model)
        activeChatVC = chatVC as? ChatViewController
        attachChrome(to: chatVC, sessionKey: key, row: row, isMain: isMain, agentId: agentId)
        primaryNav.setViewControllers([chatVC], animated: false)

        if (row?.unreadCount ?? 0) > 0 {
            Task { await store.markRead(key, unread: false) }
        }
    }

    func openGatewayPage(_ page: OpenClawGatewayPageID) {
        setDrawerOpen(false, animated: true)
        activeSessionKey = nil
        activeChatVC = nil
        let vc = OpenClawPageRouter.makeViewController(
            for: page,
            store: store,
            services: services,
            onOpenAgentHome: { [weak self] agent in
                self?.openSession(key: agent.mainSessionKey, agentId: agent.id)
            },
            onNewAgent: { [weak self] in
                self?.openHomeDock(startOnAskOpenClaw: true)
            }
        )
        attachPageChrome(to: vc)
        primaryNav.setViewControllers([vc], animated: false)
    }

    private func createAndOpenNewSession(agentId: String?, groupId: String?) {
        setDrawerOpen(false, animated: true)
        let targetAgent = agentId ?? store.activeAgentId
        Task { [weak self] in
            guard let self else { return }
            if let newKey = try? await self.store.createSession(agentId: targetAgent, groupId: groupId) {
                self.openSession(key: newKey, agentId: targetAgent)
            }
        }
    }

    // MARK: Side Chat (/btw) & Home Dock

    func openSideChat(sessionKey: String, title: String, initialQuestion: String?, quote: String?) {
        let model: OpenClawSideChatModel
        if let existing = sideChatModels[sessionKey] {
            model = existing
        } else {
            let digest = store.session(forKey: sessionKey)?.headlineDigest
            model = OpenClawSideChatModel(client: store.client, sessionKey: sessionKey, sessionTitle: title, headlineDigest: digest)
            sideChatModels[sessionKey] = model
        }
        if let quote, !quote.isEmpty {
            model.stageSelection(quote)
        }
        if let q = initialQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            Task { await model.ask(q) }
        }

        let vc = OpenClawSideChatViewController(model: model) { [weak self] in
            self?.closeAuxiliary()
        }
        presentAuxiliary(vc, mode: .sideChat(sessionKey: sessionKey, title: title))
    }

    func openHomeDock(startOnAskOpenClaw: Bool) {
        setDrawerOpen(false, animated: true)
        // If already viewing Home and user asks for Home Dock (not Ask OpenClaw), no duplicate dock needed.
        if !startOnAskOpenClaw && activeSessionKey == store.activeHomeSessionKey {
            return
        }
        let workContext: OpenClawWorkContextSnapshot?
        if let key = activeSessionKey, key != store.activeHomeSessionKey {
            let row = store.session(forKey: key)
            workContext = OpenClawWorkContextSnapshot(
                pageTitle: row?.displayTitle ?? key,
                sessionKey: key,
                agentName: store.agent(forId: row?.agentId ?? store.activeAgentId)?.displayName,
                workspacePath: row?.workspacePath,
                excerpt: nil
            )
        } else {
            workContext = nil
        }

        let dockVC = OpenClawHomeDockViewController(
            store: store,
            services: services,
            makeChat: makeChat,
            initialTab: startOnAskOpenClaw ? .askOpenClaw : .home,
            workContext: workContext,
            onOpenHomeFullPage: { [weak self] in
                guard let self else { return }
                self.closeAuxiliary()
                self.openSession(key: self.store.activeHomeSessionKey, agentId: self.store.activeAgentId)
            },
            onClose: { [weak self] in
                self?.closeAuxiliary()
            }
        )
        presentAuxiliary(dockVC, mode: .homeDock(startOnAskOpenClaw: startOnAskOpenClaw))
    }

    private func presentAuxiliary(_ vc: UIViewController, mode: AuxiliaryMode) {
        if isWideLayout {
            detachAuxiliaryChild()
            auxiliaryMode = mode
            auxiliaryVC = vc
            addChild(vc)
            vc.view.frame = auxiliaryContainer.bounds
            vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            auxiliaryContainer.addSubview(vc.view)
            vc.didMove(toParent: self)
            if HQMotion.reduced { self.layoutPanes() } else { UIView.animate(withDuration: 0.2) { self.layoutPanes() } }
        } else {
            auxiliaryMode = mode
            if presentedViewController != nil {
                dismiss(animated: false) { [weak self] in
                    self?.presentAuxiliarySheet(vc)
                }
            } else {
                presentAuxiliarySheet(vc)
            }
        }
    }

    private func presentAuxiliarySheet(_ vc: UIViewController) {
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }

    private func closeAuxiliary() {
        auxiliaryMode = nil
        if isWideLayout {
            detachAuxiliaryChild()
            if HQMotion.reduced { self.layoutPanes() } else { UIView.animate(withDuration: 0.2) { self.layoutPanes() } }
        } else if presentedViewController != nil {
            dismiss(animated: true)
        }
    }

    private func detachAuxiliaryChild() {
        if let vc = auxiliaryVC {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
            auxiliaryVC = nil
        }
    }

    @objc private func handleSideChatRequest(_ note: Notification) {
        guard let info = note.userInfo,
              let key = info["sessionKey"] as? String else { return }
        let title = (info["title"] as? String) ?? store.session(forKey: key)?.displayTitle ?? "Chat"
        let question = info["question"] as? String
        let quote = info["quote"] as? String
        openSideChat(sessionKey: key, title: title, initialQuestion: question, quote: quote)
    }

    // MARK: Navigation Chrome

    private func attachChrome(to vc: UIViewController, sessionKey: String, row: OpenClawSessionRow?, isMain: Bool, agentId: String) {
        let sidebarBtn = UIBarButtonItem(
            image: UIImage(systemName: "sidebar.left"),
            style: .plain,
            target: self,
            action: #selector(toggleSidebarCommand)
        )
        sidebarBtn.accessibilityLabel = "Open sidebar"
        vc.navigationItem.leftBarButtonItem = sidebarBtn

        let sideChatBtn = UIBarButtonItem(
            image: UIImage(systemName: "bubble.left.and.exclamationmark.bubble.right"),
            style: .plain,
            target: self,
            action: #selector(toggleSideChatCommand)
        )
        sideChatBtn.accessibilityLabel = "Side Chat (BTW)"

        if let chat = vc as? ChatViewController {
            chat.openClawLeadingItem = sidebarBtn
            chat.openClawTrailingItem = sideChatBtn
        }

        var rightItems = vc.navigationItem.rightBarButtonItems ?? []
        if !rightItems.contains(where: { $0.accessibilityLabel == "Side Chat (BTW)" }) {
            rightItems.append(sideChatBtn)
            vc.navigationItem.rightBarButtonItems = rightItems
        }

        // Archived banner when opening an archived session read-only
        if row?.isArchived == true {
            vc.navigationItem.prompt = "Archived conversation — restore from sidebar to continue"
        } else if let parentKey = row?.parentSessionKey, !parentKey.isEmpty, !isMain {
            let parentName = store.session(forKey: parentKey)?.displayTitle ?? OpenClawWorkspaceParser.fallbackDisplayName(forKey: parentKey)
            vc.navigationItem.prompt = "From \(parentName)"
        } else {
            vc.navigationItem.prompt = nil
        }
    }

    private func attachPageChrome(to vc: UIViewController) {
        let sidebarBtn = UIBarButtonItem(
            image: UIImage(systemName: "sidebar.left"),
            style: .plain,
            target: self,
            action: #selector(toggleSidebarCommand)
        )
        sidebarBtn.accessibilityLabel = "Open sidebar"
        vc.navigationItem.leftBarButtonItem = sidebarBtn
    }

    // MARK: Adaptive Layout & Drawer

    private func layoutPanes() {
        let bounds = view.bounds
        let px = 1.0 / max(traitCollection.displayScale, 1.0)

        if isWideLayout {
            drawerBackdrop.isHidden = true
            drawerContainer.isHidden = true
            isDrawerOpen = false

            if sidebarVC.view.superview !== view {
                sidebarVC.view.removeFromSuperview()
                view.insertSubview(sidebarVC.view, belowSubview: drawerBackdrop)
            }

            let leftW: CGFloat = isSidebarHiddenOnWide ? 0 : min(sidebarWidth, bounds.width * 0.34)
            let rightW: CGFloat = (auxiliaryVC != nil) ? min(auxiliaryWidth, bounds.width * 0.38) : 0
            let centerW = max(280, bounds.width - leftW - rightW)

            sidebarVC.view.isHidden = isSidebarHiddenOnWide
            sidebarVC.view.frame = CGRect(x: 0, y: 0, width: leftW, height: bounds.height)
            sidebarHairline.isHidden = isSidebarHiddenOnWide
            sidebarHairline.frame = CGRect(x: leftW, y: 0, width: px, height: bounds.height)

            primaryNav.view.frame = CGRect(x: leftW, y: 0, width: centerW, height: bounds.height)

            let showAux = auxiliaryVC != nil
            auxiliaryHairline.isHidden = !showAux
            auxiliaryContainer.isHidden = !showAux
            auxiliaryHairline.frame = CGRect(x: leftW + centerW, y: 0, width: px, height: bounds.height)
            auxiliaryContainer.frame = CGRect(x: leftW + centerW + px, y: 0, width: max(0, rightW - px), height: bounds.height)
        } else {
            sidebarHairline.isHidden = true
            auxiliaryHairline.isHidden = true
            auxiliaryContainer.isHidden = true

            primaryNav.view.frame = bounds

            let drawerW = min(320, bounds.width * 0.86)
            drawerBackdrop.frame = bounds
            drawerContainer.isHidden = !isDrawerOpen
            drawerContainer.frame = CGRect(
                x: isDrawerOpen ? 0 : -drawerW,
                y: 0,
                width: drawerW,
                height: bounds.height
            )
            if sidebarVC.view.superview !== drawerContainer {
                sidebarVC.view.removeFromSuperview()
                sidebarVC.view.isHidden = false
                drawerContainer.addSubview(sidebarVC.view)
            }
            sidebarVC.view.frame = drawerContainer.bounds
        }
    }

    private func setDrawerOpen(_ open: Bool, animated: Bool) {
        guard !isWideLayout else { return }
        guard isDrawerOpen != open else { return }
        isDrawerOpen = open
        if open {
            drawerBackdrop.isHidden = false
            drawerContainer.isHidden = false
        }
        let work = {
            self.drawerBackdrop.alpha = open ? 1 : 0
            self.layoutPanes()
        }
        let done: (Bool) -> Void = { _ in
            if !open {
                self.drawerBackdrop.isHidden = true
                self.drawerContainer.isHidden = true
            }
        }
        if animated {
            if HQMotion.reduced { work(); done(true) } else { UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0.2, animations: work, completion: done) }
        } else {
            work()
            done(true)
        }
    }

    @objc private func dismissDrawer() {
        setDrawerOpen(false, animated: true)
    }

    @objc private func handleLeftEdgePan(_ gr: UIScreenEdgePanGestureRecognizer) {
        guard !isWideLayout else { return }
        if gr.state == .began {
            setDrawerOpen(true, animated: true)
        }
    }
}

extension Notification.Name {
    /// Posted when `/btw`, `/side`, or "Ask in Side Chat" is triggered in an OpenClaw chat.
    /// `userInfo`: `["sessionKey": String, "title": String, "question": String?, "quote": String?]`.
    static let hqOpenClawOpenSideChat = Notification.Name("hq.openClaw.openSideChat")
}
