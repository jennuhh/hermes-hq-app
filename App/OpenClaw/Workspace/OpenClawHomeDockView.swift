// Home Dock (⇧⌘H) + Ask OpenClaw panel: opens the active agent's real Home conversation
// (sharing its live session & draft) alongside any other page or side chat, with an optional
// "Working on" reference snapshot and an Ask OpenClaw system-care tab.

import SwiftUI
import UIKit

nonisolated struct OpenClawWorkContextSnapshot: Equatable, Hashable, Sendable {
    var pageTitle: String
    var sessionKey: String?
    var agentName: String?
    var workspacePath: String?
    var excerpt: String?

    var summaryLine: String {
        var parts = [pageTitle]
        if let workspacePath, !workspacePath.isEmpty {
            parts.append(URL(fileURLWithPath: workspacePath).lastPathComponent)
        }
        return parts.joined(separator: " · ")
    }
}

@MainActor
final class OpenClawHomeDockViewController: UIViewController {
    enum Tab: Int { case home = 0, askOpenClaw = 1 }

    private let store: OpenClawWorkspaceStore
    private let services: any AppServices
    private let makeChat: (any ChatSessionModel) -> UIViewController
    private let onOpenHomeFullPage: () -> Void
    private let onClose: () -> Void

    private var activeTab: Tab
    private var workContext: OpenClawWorkContextSnapshot?
    private var homeChatVC: UIViewController?
    private var custodianVC: UIViewController?
    private var custodianModel: OpenClawCustodianModel?

    private let headerStack = UIStackView()
    private let homeTabBtn = UIButton(type: .system)
    private let askTabBtn = UIButton(type: .system)
    private let contextBanner = UIView()
    private let contextLabel = UILabel()
    private let contentContainer = UIView()

    init(
        store: OpenClawWorkspaceStore,
        services: any AppServices,
        makeChat: @escaping (any ChatSessionModel) -> UIViewController,
        initialTab: Tab = .home,
        workContext: OpenClawWorkContextSnapshot? = nil,
        onOpenHomeFullPage: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.services = services
        self.makeChat = makeChat
        self.activeTab = initialTab
        self.workContext = workContext
        self.onOpenHomeFullPage = onOpenHomeFullPage
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.page
        buildLayout()
        showTab(activeTab)
    }

    func updateWorkContext(_ context: OpenClawWorkContextSnapshot?) {
        workContext = context
        refreshContextBanner()
    }

    private func buildLayout() {
        homeTabBtn.setTitle("Home", for: .normal)
        homeTabBtn.addTarget(self, action: #selector(selectHomeTab), for: .touchUpInside)
        askTabBtn.setTitle("Ask OpenClaw", for: .normal)
        askTabBtn.addTarget(self, action: #selector(selectAskTab), for: .touchUpInside)

        let tabRow = UIStackView(arrangedSubviews: [homeTabBtn, askTabBtn])
        tabRow.axis = .horizontal
        tabRow.spacing = 6

        let fullPageBtn = UIButton(type: .system)
        fullPageBtn.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        fullPageBtn.accessibilityLabel = "Open Home full page"
        fullPageBtn.addTarget(self, action: #selector(openFullPage), for: .touchUpInside)

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.accessibilityLabel = "Close Home dock"
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.addArrangedSubview(tabRow)
        headerStack.addArrangedSubview(spacer)
        headerStack.addArrangedSubview(fullPageBtn)
        headerStack.addArrangedSubview(closeBtn)

        let hairline = UIView()
        hairline.backgroundColor = HQPalette.separator
        hairline.translatesAutoresizingMaskIntoConstraints = false

        contextBanner.backgroundColor = HQPalette.card
        contextBanner.layer.cornerRadius = 8
        contextBanner.translatesAutoresizingMaskIntoConstraints = false

        let ctxIcon = UIImageView(image: UIImage(systemName: "doc.text.magnifyingglass"))
        ctxIcon.tintColor = HQPalette.label2
        ctxIcon.translatesAutoresizingMaskIntoConstraints = false

        contextLabel.font = HQFont.preferred(.caption1)
        contextLabel.textColor = HQPalette.label2
        contextLabel.numberOfLines = 1
        contextLabel.translatesAutoresizingMaskIntoConstraints = false

        let removeCtxBtn = UIButton(type: .system)
        removeCtxBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        removeCtxBtn.tintColor = HQPalette.label3
        removeCtxBtn.accessibilityLabel = "Remove work context"
        removeCtxBtn.addTarget(self, action: #selector(removeWorkContext), for: .touchUpInside)
        removeCtxBtn.translatesAutoresizingMaskIntoConstraints = false

        contextBanner.addSubview(ctxIcon)
        contextBanner.addSubview(contextLabel)
        contextBanner.addSubview(removeCtxBtn)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false

        let topColumn = UIStackView(arrangedSubviews: [headerStack, contextBanner])
        topColumn.axis = .vertical
        topColumn.spacing = 6
        topColumn.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(topColumn)
        view.addSubview(hairline)
        view.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            topColumn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topColumn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            topColumn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            ctxIcon.leadingAnchor.constraint(equalTo: contextBanner.leadingAnchor, constant: 8),
            ctxIcon.centerYAnchor.constraint(equalTo: contextBanner.centerYAnchor),
            ctxIcon.widthAnchor.constraint(equalToConstant: 14),
            ctxIcon.heightAnchor.constraint(equalToConstant: 14),

            contextLabel.leadingAnchor.constraint(equalTo: ctxIcon.trailingAnchor, constant: 6),
            contextLabel.topAnchor.constraint(equalTo: contextBanner.topAnchor, constant: 6),
            contextLabel.bottomAnchor.constraint(equalTo: contextBanner.bottomAnchor, constant: -6),

            removeCtxBtn.leadingAnchor.constraint(equalTo: contextLabel.trailingAnchor, constant: 6),
            removeCtxBtn.trailingAnchor.constraint(equalTo: contextBanner.trailingAnchor, constant: -6),
            removeCtxBtn.centerYAnchor.constraint(equalTo: contextBanner.centerYAnchor),
            removeCtxBtn.widthAnchor.constraint(equalToConstant: 22),
            removeCtxBtn.heightAnchor.constraint(equalToConstant: 22),

            hairline.topAnchor.constraint(equalTo: topColumn.bottomAnchor, constant: 8),
            hairline.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale)),

            contentContainer.topAnchor.constraint(equalTo: hairline.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        refreshContextBanner()
    }

    private func refreshContextBanner() {
        if let ctx = workContext, activeTab == .home {
            contextLabel.text = "Working on: \(ctx.summaryLine)"
            contextBanner.isHidden = false
        } else {
            contextBanner.isHidden = true
        }
    }

    private func showTab(_ tab: Tab) {
        activeTab = tab
        homeTabBtn.configuration = tab == .home ? .hqFilled() : .plain()
        askTabBtn.configuration = tab == .askOpenClaw ? .hqFilled() : .plain()
        refreshContextBanner()

        let target: UIViewController
        switch tab {
        case .home:
            if let existing = homeChatVC {
                target = existing
            } else {
                let agent = store.activeAgent
                let homeKey = store.activeHomeSessionKey
                let summary = SessionSummary(
                    id: homeKey,
                    profile: store.activeAgentId,
                    title: agent?.displayName ?? "Home",
                    preview: agent?.homePreview,
                    lastActive: agent?.lastActive.map { Date(timeIntervalSince1970: $0) },
                    source: "desktop",
                    unread: false,
                    isRunning: agent?.isWorking ?? false
                )
                let chatModel = services.chat(for: summary)
                let vc = makeChat(chatModel)
                homeChatVC = vc
                target = vc
            }
        case .askOpenClaw:
            if let existing = custodianVC {
                target = existing
            } else {
                let model = OpenClawCustodianModel(client: store.client, account: store.account)
                custodianModel = model
                let vc = UIHostingController(rootView: OpenClawCustodianView(model: model))
                Task { await model.load() }
                custodianVC = vc
                target = vc
            }
        }

        for child in children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }

        addChild(target)
        target.view.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(target.view)
        NSLayoutConstraint.activate([
            target.view.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            target.view.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            target.view.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            target.view.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        target.didMove(toParent: self)
    }

    @objc private func selectHomeTab() { showTab(.home) }
    @objc private func selectAskTab() { showTab(.askOpenClaw) }

    @objc private func removeWorkContext() {
        workContext = nil
        refreshContextBanner()
    }

    @objc private func openFullPage() {
        onOpenHomeFullPage()
    }

    @objc private func closeTapped() {
        onClose()
    }
}
