import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
private final class InitialLayoutTestSession: ChatSessionModel, ChatActivityProviding {
    let title = "Deploys"
    let profile = "deploys"
    let head: JSONValue? = nil
    var messages: [ChatMessage]
    var isRunning = false
    var hasOlder = false
    var isLoadingOlder = false
    var connection: ConnectionState = .ready
    var statusText: String? = nil
    var onChange: ((ChatChange) -> Void)?
    var activity = ChatActivity()
    var onActivityChange: (() -> Void)?
    var liveStep: ToolLine? { nil }
    var statusIsWorking: Bool { false }
    var providerWait: String? { nil }
    var displayFlags: DisplayFlags { DisplayFlags() }
    var activityStore: ActivityStore? = nil
    var activityRuntimeId: String? { nil }
    var hiddenTurnAnchor: String? { nil }
    var revealedSteps: Set<String> = []

    init(messages: [ChatMessage]) {
        self.messages = messages
    }

    func start() {}
    func stopObserving() {}
    func loadOlder() {}
    func stop() {}
    func send(_ text: String) {}
    func sendHidden(_ text: String, display: String?) {}
    func reasoningSeconds(messageId: String) -> [Int: Double] { [:] }
    func setActivityVisible(_ visible: Bool, openSubagent: String?) {}
}

@MainActor @Suite(.serialized) struct ChatInitialLayoutTests {
    private func sampleMessages() -> [ChatMessage] {
        [
            ChatMessage(id: "u1", role: .user, parts: [.text("Morning. Anything for me?")],
                        timestamp: Date(timeIntervalSince1970: 1_791_590_000), rowId: 1),
            ChatMessage(id: "a1", role: .assistant, parts: [.text("Morning. Deploys here: nothing urgent today.")],
                        timestamp: Date(timeIntervalSince1970: 1_791_590_010), rowId: 2),
        ]
    }

    /// Off-window layout (before `ChatViewController` enters a `UIWindow`) must pin the composer to the bottom via
    /// resting constraints rather than `view.keyboardLayoutGuide` (whose `layoutFrame` is `.zero` off-window), keep
    /// table insets sane, and keep `MemoRecorderOverlay` hidden so nothing flashes during cold launch.
    @Test func offWindowLayoutKeepsComposerAtBottomAndInsetsSane() {
        let session = InitialLayoutTestSession(messages: sampleMessages())
        let chat = ChatViewController(session: session)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        chat.loadViewIfNeeded()
        chat.view.frame = bounds
        chat.view.layoutIfNeeded()

        #expect(chat.view.window == nil)
        #expect(chat.composer.frame.height > 30)
        #expect(abs(chat.composer.frame.maxY - (bounds.height - ChatMetrics.composerBottomDown)) < 2.0,
                "composer must rest at bottom off-window, not top (frame=\(chat.composer.frame))")
        #expect(chat.composer.frame.minY > bounds.height - 200,
                "composer must never collapse to y=0 off-window (minY=\(chat.composer.frame.minY))")
        #expect(chat.tableView.contentInset.top > 40 && chat.tableView.contentInset.top < 250,
                "table bottom inset must reflect resting composer, not 750+ pt (inset=\(chat.tableView.contentInset.top))")

        let overlays = chat.view.subviews.compactMap { $0 as? MemoRecorderOverlay }
        #expect(!overlays.isEmpty)
        for overlay in overlays {
            #expect(overlay.isHidden, "MemoRecorderOverlay must stay hidden until a recording actually starts")
        }
    }

    /// Mounting a restored chat inside a `UIWindow` without animations and settling it before reveal must leave the
    /// composer resting at the bottom, visible rows pinned to `-contentInset.top`, and zero implicit layer animations
    /// on the composer or table.
    @Test func inWindowSettlePlacesComposerAndRowsWithoutAnimation() throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return
        }
        let session = InitialLayoutTestSession(messages: sampleMessages())
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        defer { window.isHidden = true; window.rootViewController = nil }

        var chat: ChatViewController!
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            let root = UIViewController()
            let nav = UINavigationController(rootViewController: root)
            chat = ChatViewController(session: session)
            chat.hidesBottomBarWhenPushed = true
            nav.setViewControllers([root, chat], animated: false)
            window.rootViewController = nav
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            chat.settleForInitialDisplay()
            window.layoutIfNeeded()
        }
        CATransaction.commit()

        let expectedBottom = chat.view.bounds.height - ChatMetrics.composerBottomDown
        #expect(abs(chat.composer.frame.maxY - expectedBottom) < 2.0,
                "in-window composer maxY=\(chat.composer.frame.maxY) expected=\(expectedBottom)")
        #expect(chat.composer.frame.minY > chat.view.bounds.height - 200)
        #expect(chat.tableView.contentInset.top > 40 && chat.tableView.contentInset.top < 250)
        #expect(!chat.tableView.visibleCells.isEmpty, "initial rows must already be visible after settle")
        #expect(abs(chat.tableView.contentOffset.y - (-chat.tableView.contentInset.top)) < 1.0,
                "newest end must already sit at -contentInset.top")
        #expect((chat.composer.layer.animationKeys() ?? []).isEmpty)
        #expect((chat.tableView.layer.animationKeys() ?? []).isEmpty)
    }

    /// Detaching a `ChatViewController` from a window and laying it out off-window must swap back to resting
    /// bottom constraints so the composer never snaps to `y = 0` when re-laid out off-screen.
    @Test func detachingFromWindowPreservesBottomComposerRestingPosition() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return
        }
        let session = InitialLayoutTestSession(messages: sampleMessages())
        let chat = ChatViewController(session: session)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        defer { window.isHidden = true; window.rootViewController = nil }

        UIView.performWithoutAnimation {
            window.rootViewController = chat
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            chat.settleForInitialDisplay()
        }
        #expect(chat.view.window === window)
        #expect(chat.composer.frame.minY > 650)

        // Detach from window and force another off-window layout pass.
        window.rootViewController = nil
        #expect(chat.view.window == nil)
        chat.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        chat.view.setNeedsLayout()
        chat.view.layoutIfNeeded()

        #expect(chat.composer.frame.minY > 650,
                "composer must stay anchored at bottom after detaching from window (minY=\(chat.composer.frame.minY))")
    }

    /// Presenting a `ChatViewController` inside a modal `UINavigationController` sheet (as `GoalPage.make` and
    /// `TodoSheet.make` do) when the window's Dynamic Type category differs from off-window defaults must not crash
    /// inside `_UINavigationBarTitleControl.updateConstraints`, even though `chat.view.window` is still `nil` when
    /// the sheet's navigation bar enters the window.
    @Test func presentingChatInSheetWithNonDefaultTextSizeDoesNotCrash() async {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return
        }
        for category in [UIContentSizeCategory.small, .extraLarge, .accessibilityLarge] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 430, height: 932)
            window.traitOverrides.preferredContentSizeCategory = category
            let presenter = UIViewController()
            window.rootViewController = presenter
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            defer { window.isHidden = true; window.rootViewController = nil }

            let session = InitialLayoutTestSession(messages: sampleMessages())
            let chat = ChatViewController(session: session)
            chat.loadViewIfNeeded()
            chat.titleOverride = "Goal"
            let mark = UIImageView(image: UIImage(systemName: "smallcircle.filled.circle"))
            chat.titleAccessoryView = mark
            let nav = ChatSheet.wrap(chat, title: "Goal", detents: [.large()])
            nav.sheetPresentationController?.selectedDetentIdentifier = .large

            await withCheckedContinuation { done in
                presenter.present(nav, animated: true) { done.resume() }
            }
            try? await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            #expect(chat.view.window === window, "category \(category.rawValue): chat must be in window")
            #expect(chat.navigationItem.titleView?.window === window, "category \(category.rawValue): titleView must remain in bar")
            await withCheckedContinuation { done in
                presenter.dismiss(animated: false) { done.resume() }
            }
        }
    }

    /// Cold-launch mounting of a pre-stacked `ChatViewController` into a window whose Dynamic Type category differs
    /// from off-window defaults must also defer title reinstallation instead of pulling `titleView` out of
    /// `_UINavigationBarTitleControl` during `UINavigationController.viewDidMoveToWindow`.
    @Test func mountingChatNavigationStackWithNonDefaultTextSizeDoesNotCrash() async {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 430, height: 932)
        window.traitOverrides.preferredContentSizeCategory = .extraLarge
        defer { window.isHidden = true; window.rootViewController = nil }

        let session = InitialLayoutTestSession(messages: sampleMessages())
        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        let chat = ChatViewController(session: session)
        chat.loadViewIfNeeded()
        nav.setViewControllers([root, chat], animated: false)

        window.rootViewController = nav
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        chat.settleForInitialDisplay()
        try? await Task.sleep(for: .milliseconds(50))
        window.layoutIfNeeded()

        #expect(chat.view.window === window)
        #expect(chat.navigationItem.titleView?.window === window)
    }
}
