// [whats-new] Sheet container that connects the "What's New" screen and the App Store "Help us grow" review screen
// inside one continuous modal presentation.

import SwiftUI
import UIKit

enum WhatsNewFlowStep: Equatable {
    case whatsNew
    case review
}

struct WhatsNewFlowView: View {
    let release: WhatsNewRelease
    let reviews: [AppStoreReviewQuote]
    let chainsToReview: Bool
    let onRequestRating: () -> Void
    let onWriteReview: () -> Void
    let onSendFeedback: () -> Void
    let onDismiss: () -> Void

    @State private var step: WhatsNewFlowStep

    init(
        release: WhatsNewRelease,
        reviews: [AppStoreReviewQuote],
        startStep: WhatsNewFlowStep,
        chainsToReview: Bool,
        onRequestRating: @escaping () -> Void,
        onWriteReview: @escaping () -> Void,
        onSendFeedback: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.release = release
        self.reviews = reviews
        self.chainsToReview = chainsToReview
        self.onRequestRating = onRequestRating
        self.onWriteReview = onWriteReview
        self.onSendFeedback = onSendFeedback
        self.onDismiss = onDismiss
        _step = State(initialValue: startStep)
    }

    var body: some View {
        ZStack {
            switch step {
            case .whatsNew:
                WhatsNewView(
                    release: release,
                    continueTitle: chainsToReview ? "Continue" : "Done",
                    onContinue: {
                        if chainsToReview {
                            HQMotion.withAnimation(.easeInOut(duration: HQMotion.move), fades: true) {
                                step = .review
                            }
                        } else {
                            onDismiss()
                        }
                    },
                    onClose: onDismiss
                )
                .transition(.hqMotion(
                    .asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    )
                ))

            case .review:
                AppReviewView(
                    reviews: reviews,
                    onRequestRating: onRequestRating,
                    onWriteReview: onWriteReview,
                    onSendFeedback: onSendFeedback,
                    onClose: onDismiss
                )
                .transition(.hqMotion(
                    .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .opacity
                    )
                ))
            }
        }
        .background(Color.hqPage.ignoresSafeArea())
    }
}

@MainActor
final class WhatsNewFlowController: UIHostingController<HQScaledRoot<WhatsNewFlowView>> {
    init(
        release: WhatsNewRelease = .current,
        reviews: [AppStoreReviewQuote] = AppStoreReviewQuote.featured,
        startStep: WhatsNewFlowStep = .whatsNew,
        chainsToReview: Bool,
        onRequestRating: @escaping () -> Void,
        onWriteReview: @escaping () -> Void,
        onSendFeedback: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        let content = WhatsNewFlowView(
            release: release,
            reviews: reviews,
            startStep: startStep,
            chainsToReview: chainsToReview,
            onRequestRating: onRequestRating,
            onWriteReview: onWriteReview,
            onSendFeedback: onSendFeedback,
            onDismiss: onDismiss
        )
        super.init(rootView: HQScaledRoot(content))
        view.backgroundColor = HQPalette.page
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
