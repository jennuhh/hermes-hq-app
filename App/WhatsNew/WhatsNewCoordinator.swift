// [whats-new] Coordinates presenting the post-update What's New → App Store Review flow once per major release,
// plus manual entry points from Settings › About and DEBUG launch flags.

import StoreKit
import UIKit

@MainActor
final class WhatsNewCoordinator {
    static let shared = WhatsNewCoordinator()

    private var scheduledCheck: Task<Void, Never>?
    private weak var activeSheet: UIViewController?

    private init() {}

    /// Called when the signed-in app root is shown (`SceneDelegate.showApp`).
    /// `returningUser`: whether `OnboardingGate.signedInBefore` was already true before this launch.
    /// `externalLaunch`: whether the launch came from a deep link, notification, quick action, or intent.
    func appShown(on root: MainTabController, returningUser: Bool, externalLaunch: Bool) {
        scheduledCheck?.cancel()

        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "HQDebugReview") {
            schedulePresentation(on: root, startStep: .review, chainsToReview: false, markSeen: false)
            return
        }
        if defaults.bool(forKey: "HQDebugWhatsNew") {
            let includeReview = WhatsNewGate.supportsReviewScreen(isMac: DeviceWord.isMac)
            schedulePresentation(on: root, startStep: .whatsNew, chainsToReview: includeReview, markSeen: false)
            return
        }
        #endif

        let action = WhatsNewGate.evaluateLaunch(
            releaseID: WhatsNewRelease.current.id,
            lastSeenRelease: WhatsNewGate.lastSeenRelease(),
            lastReviewActionDate: WhatsNewGate.lastReviewActionDate(),
            now: Date(),
            returningUser: returningUser,
            externalLaunch: externalLaunch,
            isMac: DeviceWord.isMac,
            debugSuppressed: isDebugHarnessLaunch
        )

        switch action {
        case .none:
            return
        case .stampSeenSilently:
            WhatsNewGate.markReleaseSeen(WhatsNewRelease.current.id)
            AppLog.note("whats-new", "fresh install: stamped \(WhatsNewRelease.current.id) seen")
        case .present(let includeReview):
            schedulePresentation(on: root, startStep: .whatsNew, chainsToReview: includeReview, markSeen: true)
        }
    }

    /// Manual revisit from Settings › About: shows only What's New (tapping Done closes without a surprise review screen).
    func showWhatsNew(from presenter: UIViewController?) {
        presentFlow(from: presenter, startStep: .whatsNew, chainsToReview: false, markSeen: true)
    }

    /// Manual entry from Settings › About › Rate Hermes HQ (iOS & iPadOS).
    func showReview(from presenter: UIViewController?) {
        presentFlow(from: presenter, startStep: .review, chainsToReview: false, markSeen: false)
    }

    #if DEBUG
    /// DEBUG preview of the full connected What's New → Review flow (used with `-HQDemoLists -HQDebugWhatsNew YES`).
    func showWhatsNewFlowForDebug(from presenter: UIViewController?) {
        let includeReview = WhatsNewGate.supportsReviewScreen(isMac: DeviceWord.isMac)
        presentFlow(from: presenter, startStep: .whatsNew, chainsToReview: includeReview, markSeen: false)
    }
    #endif

    private func schedulePresentation(
        on root: MainTabController,
        startStep: WhatsNewFlowStep,
        chainsToReview: Bool,
        markSeen: Bool
    ) {
        scheduledCheck = Task { @MainActor [weak self, weak root] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self, let root, root.viewIfLoaded?.window != nil else { return }
            let presenter = root.split ?? root
            guard presenter.presentedViewController == nil, self.activeSheet == nil else { return }
            self.presentFlow(from: presenter, startStep: startStep, chainsToReview: chainsToReview, markSeen: markSeen)
        }
    }

    private func presentFlow(
        from presenter: UIViewController?,
        startStep: WhatsNewFlowStep,
        chainsToReview: Bool,
        markSeen: Bool
    ) {
        guard let presenter, presenter.viewIfLoaded?.window != nil else { return }
        let host = FailureAlert.topmost(presenter) ?? presenter
        guard activeSheet == nil else { return }

        if markSeen {
            WhatsNewGate.markReleaseSeen(WhatsNewRelease.current.id)
        }
        AppLog.note("whats-new", "presenting step=\(startStep == .whatsNew ? "whatsNew" : "review") chainsToReview=\(chainsToReview)")

        weak var weakSheet: WhatsNewFlowController?
        let sheet = WhatsNewFlowController(
            release: .current,
            reviews: AppStoreReviewQuote.featured,
            startStep: startStep,
            chainsToReview: chainsToReview,
            onRequestRating: { [weak self] in
                self?.requestStoreReview(from: weakSheet ?? host)
            },
            onWriteReview: { [weak self] in
                self?.openWriteReview()
            },
            onSendFeedback: { [weak self] in
                self?.openFeedback()
            },
            onDismiss: {
                weakSheet?.dismiss(animated: true)
            }
        )
        weakSheet = sheet

        if SheetStyle.inTwoPanes(host) {
            sheet.modalPresentationStyle = .formSheet
            #if targetEnvironment(macCatalyst)
            SheetStyle.macTall(sheet, from: host)
            #else
            sheet.preferredContentSize = CGSize(width: dp(540), height: dp(740))
            #endif
        } else {
            sheet.modalPresentationStyle = .pageSheet
            if let presentation = sheet.sheetPresentationController {
                presentation.detents = [.large()]
                presentation.prefersGrabberVisible = true
            }
        }

        activeSheet = sheet
        host.present(sheet, animated: true)
    }

    private func requestStoreReview(from controller: UIViewController?) {
        WhatsNewGate.recordReviewAction()
        AppLog.note("whats-new", "requestReview triggered")
        let scene = controller?.viewIfLoaded?.window?.windowScene
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        guard let scene else { return }
        #if !targetEnvironment(macCatalyst)
        AppStore.requestReview(in: scene)
        #endif
    }

    private func openWriteReview() {
        WhatsNewGate.recordReviewAction()
        AppLog.note("whats-new", "open Write a Review URL")
        UIApplication.shared.open(WhatsNewGate.writeReviewURL)
    }

    private func openFeedback() {
        WhatsNewGate.recordReviewAction()
        HQCommunity.openInvite(from: "review screen feedback")
    }

    /// Suppresses automatic launch presentation whenever a DEBUG test/screenshot argument is active
    /// (matching `FirstRunArrival.isOn`), so automated UI suites never collide with the sheet.
    private var isDebugHarnessLaunch: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["HQN_SIGNIN_URL"] != nil { return true }
        return ProcessInfo.processInfo.arguments.contains { arg in
            (arg.hasPrefix("-HQ") || arg.hasPrefix("-hqn."))
                && arg != "-HQDebugWhatsNew"
                && arg != "-HQDebugReview"
                && arg != "-HQDebugResetWhatsNew"
        }
        #else
        return false
        #endif
    }
}
