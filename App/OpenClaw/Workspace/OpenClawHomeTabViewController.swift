// Native OpenClaw "Home" tab view controller that lives directly inside MainTabController's
// PaneNavigationController (keeping the existing glass tab bar, DesktopTabBar, iPad split view,
// and MacSidebar menu system intact — replacing the separate Bots + Sessions tabs on OpenClaw).

import SwiftUI
import UIKit

@MainActor
final class OpenClawHomeTabViewController: UIViewController {
    let store: OpenClawWorkspaceStore
    let services: any AppServices
    let makeChat: (any ChatSessionModel) -> UIViewController

    private var hostingVC: UIHostingController<OpenClawSidebarView>!
    private var sideChatModels: [String: OpenClawSideChatModel] = [:]

    init(
        store: OpenClawWorkspaceStore,
        services: any AppServices,
        makeChat: @escaping (any ChatSessionModel) -> UIViewController
    ) {
        self.store = store
        self.services = services
        self.makeChat = makeChat
        super.init(nibName: nil, bundle: nil)
        title = "Home"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.page
        navigationItem.largeTitleDisplayMode = .never
        navigationController?.setNavigationBarHidden(true, animated: false)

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
                self?.presentHomeDock(startOnAskOpenClaw: askOpenClaw)
            },
            onOpenSettings: { [weak self] in
                guard let self else { return }
                SettingsScreens.presentSettings(from: self, services: self.services)
            },
            onOpenGatewaySwitcher: { [weak self] in
                guard let self else { return }
                SettingsScreens.presentSettings(from: self, services: self.services) { nav in
                    if let settingsRoot = nav.viewControllers.first as? SettingsRootController {
                        settingsRoot.router.openGateway?()
                    }
                }
            },
            onNewSession: { [weak self] agentId, groupId in
                self?.createAndOpenNewSession(agentId: agentId, groupId: groupId)
            },
            onNewAgent: { [weak self] in
                self?.presentHomeDock(startOnAskOpenClaw: true)
            }
        )

        hostingVC = UIHostingController(rootView: OpenClawSidebarView(store: store, actions: actions))
        hostingVC.view.backgroundColor = .clear
        addChild(hostingVC)
        hostingVC.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hostingVC.view)
        NSLayoutConstraint.activate([
            hostingVC.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingVC.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hostingVC.didMove(toParent: self)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSideChatRequest(_:)),
            name: .hqOpenClawOpenSideChat,
            object: nil
        )

        store.start()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    // MARK: Navigation (uses the app's native PaneNavigationController)

    func openSession(key: String, agentId: String) {
        store.selectedSessionKey = key
        let row = store.session(forKey: key)
        let isMain = row?.isMain ?? OpenClawWorkspaceParser.isMainSessionKey(key, mainKey: store.mainKey)
        let title = isMain
            ? (store.agent(forId: agentId)?.displayName ?? "Home")
            : (row?.displayTitle ?? OpenClawWorkspaceParser.fallbackDisplayName(forKey: key))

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

        let sideChatBtn = UIBarButtonItem(
            image: UIImage(systemName: "bubble.left.and.exclamationmark.bubble.right"),
            style: .plain,
            target: self,
            action: #selector(openActiveSideChat)
        )
        sideChatBtn.accessibilityLabel = "Side Chat (BTW)"
        if let chat = chatVC as? ChatViewController {
            chat.openClawTrailingItem = sideChatBtn
        }

        if row?.isArchived == true {
            chatVC.navigationItem.prompt = "Archived conversation — restore from Home to continue"
        } else if let parentKey = row?.parentSessionKey, !parentKey.isEmpty, !isMain {
            let parentName = store.session(forKey: parentKey)?.displayTitle
                ?? OpenClawWorkspaceParser.fallbackDisplayName(forKey: parentKey)
            chatVC.navigationItem.prompt = "From \(parentName)"
        }

        navigationController?.setNavigationBarHidden(false, animated: false)
        navigationController?.pushViewController(chatVC, animated: true)

        if (row?.unreadCount ?? 0) > 0 {
            Task { await store.markRead(key, unread: false) }
        }
    }

    func openGatewayPage(_ page: OpenClawGatewayPageID) {
        let vc = OpenClawPageRouter.makeViewController(
            for: page,
            store: store,
            services: services,
            onOpenAgentHome: { [weak self] agent in
                self?.openSession(key: agent.mainSessionKey, agentId: agent.id)
            },
            onNewAgent: { [weak self] in
                self?.presentHomeDock(startOnAskOpenClaw: true)
            }
        )
        navigationController?.setNavigationBarHidden(false, animated: false)
        navigationController?.pushViewController(vc, animated: true)
    }

    private func createAndOpenNewSession(agentId: String?, groupId: String?) {
        let targetAgent = agentId ?? store.activeAgentId
        Task { [weak self] in
            guard let self else { return }
            if let newKey = try? await self.store.createSession(agentId: targetAgent, groupId: groupId) {
                self.openSession(key: newKey, agentId: targetAgent)
            }
        }
    }

    // MARK: Side Chat (/btw) & Home Dock Sheets

    @objc private func openActiveSideChat() {
        let key = store.selectedSessionKey ?? store.activeHomeSessionKey
        let title = store.session(forKey: key)?.displayTitle ?? "Home"
        presentSideChat(sessionKey: key, title: title, initialQuestion: nil, quote: nil)
    }

    @objc private func handleSideChatRequest(_ note: Notification) {
        guard let info = note.userInfo,
              let key = info["sessionKey"] as? String else { return }
        let title = (info["title"] as? String) ?? store.session(forKey: key)?.displayTitle ?? "Chat"
        presentSideChat(
            sessionKey: key,
            title: title,
            initialQuestion: info["question"] as? String,
            quote: info["quote"] as? String
        )
    }

    private func presentSideChat(sessionKey: String, title: String, initialQuestion: String?, quote: String?) {
        let model: OpenClawSideChatModel
        if let existing = sideChatModels[sessionKey] {
            model = existing
        } else {
            let digest = store.session(forKey: sessionKey)?.headlineDigest
            model = OpenClawSideChatModel(client: store.client, sessionKey: sessionKey, sessionTitle: title, headlineDigest: digest)
            sideChatModels[sessionKey] = model
        }
        if let quote, !quote.isEmpty { model.stageSelection(quote) }
        if let q = initialQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            Task { await model.ask(q) }
        }
        let presenter = topPresenter()
        let vc = OpenClawSideChatViewController(model: model) { [weak presenter] in
            presenter?.dismiss(animated: true)
        }
        vc.modalPresentationStyle = .pageSheet
        vc.sheetPresentationController?.detents = [.large()]
        vc.sheetPresentationController?.prefersGrabberVisible = true
        presenter.present(vc, animated: true)
    }

    private func presentHomeDock(startOnAskOpenClaw: Bool) {
        let presenter = topPresenter()
        let dockVC = OpenClawHomeDockViewController(
            store: store,
            services: services,
            makeChat: makeChat,
            initialTab: startOnAskOpenClaw ? .askOpenClaw : .home,
            workContext: nil,
            onOpenHomeFullPage: { [weak self, weak presenter] in
                presenter?.dismiss(animated: true) {
                    guard let self else { return }
                    self.openSession(key: self.store.activeHomeSessionKey, agentId: self.store.activeAgentId)
                }
            },
            onClose: { [weak presenter] in
                presenter?.dismiss(animated: true)
            }
        )
        dockVC.modalPresentationStyle = .pageSheet
        dockVC.sheetPresentationController?.detents = [.large()]
        dockVC.sheetPresentationController?.prefersGrabberVisible = true
        presenter.present(dockVC, animated: true)
    }

    private func topPresenter() -> UIViewController {
        var top: UIViewController = tabBarController ?? navigationController ?? self
        while let presented = top.presentedViewController { top = presented }
        return top
    }
}
