// [whats-new] Custom App Store review screen shown right after What's New on major updates (unless in cooldown).
// Inspired by the post-update review flow pattern: editorial 5-star laurel hero, community proof, horizontally
// scrolling real App Store reviews, a "Not happy? Send feedback" escape hatch, and a primary CTA that triggers
// StoreKit's native rating prompt ("Continue") before transitioning to an optional "Write a review" action.

import SwiftUI

struct AppReviewView: View {
    let reviews: [AppStoreReviewQuote]
    let onRequestRating: () -> Void
    let onWriteReview: () -> Void
    let onSendFeedback: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var laurelSize: CGFloat = 46
    @ScaledMetric(relativeTo: .title2) private var heroStarSize: CGFloat = 24
    @State private var hasRequestedReview = false
    @State private var appeared = false

    private static let starAmber = Color(red: 0.96, green: 0.65, blue: 0.14)
    private static let glowWarm = Color(red: 0.85, green: 0.44, blue: 0.11)

    var body: some View {
        let _ = Theme.touch()
        ZStack {
            Color.hqPage.ignoresSafeArea()
            ambientGlow

            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 26)

                    laurelHero
                        .padding(.top, dp(20))
                        .padding(.bottom, dp(20))

                    VStack(spacing: dp(10)) {
                        Text("Help us grow")
                            .font(Font.hq(.largeTitle).weight(.hqBold))
                            .foregroundStyle(Color.hqLabel)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("review.title")

                        Text("Enjoying Hermes HQ? A quick rating on the App Store helps more people discover it.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: dp(320))
                            .accessibilityIdentifier("review.subtitle")
                    }
                    .padding(.horizontal, dp(24))
                    .padding(.bottom, dp(24))

                    communityProof
                        .padding(.bottom, dp(28))

                    if !reviews.isEmpty {
                        ReviewMarquee(reviews: reviews)
                            .padding(.bottom, dp(24))
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomActions
        }
        .overlay(alignment: .topTrailing) {
            WhatsNewCloseButton(action: onClose)
                .padding(.top, dp(16))
                .padding(.trailing, dp(16))
        }
        .opacity(appeared || HQMotion.reduced ? 1 : 0)
        .onAppear {
            guard !appeared else { return }
            HQMotion.withAnimation(.easeOut(duration: HQMotion.move), fades: true) {
                appeared = true
            }
        }
    }

    private var ambientGlow: some View {
        GeometryReader { proxy in
            let dark = colorScheme == .dark
            RadialGradient(
                stops: [
                    .init(color: Self.glowWarm.opacity(dark ? 0.50 : 0.16), location: 0),
                    .init(color: Self.starAmber.opacity(dark ? 0.20 : 0.06), location: 0.45),
                    .init(color: Color.clear, location: 1),
                ],
                center: UnitPoint(x: 0.5, y: 1.04),
                startRadius: 16,
                endRadius: min(proxy.size.width * 0.85, 340)
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }

    private var laurelHero: some View {
        HStack(spacing: dp(10)) {
            Image(systemName: "laurel.leading")
                .font(Font.hqSystem(size: min(laurelSize, 58), weight: .regular))
                .foregroundStyle(Color.hqLabel)

            HStack(spacing: dp(6)) {
                ForEach(0..<5, id: \.self) { _ in
                    Image(systemName: "star.fill")
                        .font(Font.hqSystem(size: min(heroStarSize, 32), weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                }
            }

            Image(systemName: "laurel.trailing")
                .font(Font.hqSystem(size: min(laurelSize, 58), weight: .regular))
                .foregroundStyle(Color.hqLabel)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("5 out of 5 stars")
        .accessibilityIdentifier("review.hero-stars")
    }

    private var communityProof: some View {
        VStack(spacing: dp(10)) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: -dp(10)) {
                    proofBadge(symbol: "sparkles", bg: Color(red: 0.34, green: 0.45, blue: 0.95))
                    proofBadge(symbol: "bolt.fill", bg: Color(red: 0.14, green: 0.68, blue: 0.52))
                    proofBadge(symbol: "bubble.left.fill", bg: Color(red: 0.62, green: 0.38, blue: 0.92))
                    proofBadge(symbol: "star.fill", bg: Self.starAmber)
                }
                .accessibilityHidden(true)
            }

            Text("Rated 5.0 on the App Store")
                .font(Font.hq(.footnote).weight(.semibold))
                .foregroundStyle(Color.hqLabel)
                .accessibilityIdentifier("review.social-proof")
        }
        .padding(.horizontal, dp(24))
    }

    private func proofBadge(symbol: String, bg: Color) -> some View {
        Circle()
            .fill(bg)
            .frame(width: dp(34), height: dp(34))
            .overlay {
                Image(systemName: symbol)
                    .hqSymbolFont(14, weight: .semibold, cap: 16)
                    .foregroundStyle(.white)
            }
            .overlay {
                Circle()
                    .strokeBorder(Color.hqPage, lineWidth: dp(2.5))
            }
    }

    private var bottomActions: some View {
        VStack(spacing: dp(12)) {
            Button {
                Haptics.play(.light)
                onSendFeedback()
            } label: {
                Text("Not happy? Send feedback")
                    .font(Font.hq(.footnote).weight(.medium))
                    .foregroundStyle(Color.hqLabel2)
                    .padding(.vertical, dp(4))
                    .padding(.horizontal, dp(8))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("review.feedback")

            Button {
                Haptics.play(.light)
                if hasRequestedReview {
                    onWriteReview()
                } else {
                    onRequestRating()
                    HQMotion.withAnimation(.easeInOut(duration: HQMotion.fade), fades: true) {
                        hasRequestedReview = true
                    }
                }
            } label: {
                Text(hasRequestedReview ? "Write a review" : "Continue")
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqPage)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, dp(16))
                    .background(Color.hqLabel, in: HQPill())
                    .contentShape(HQPill())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(hasRequestedReview ? "review.write" : "review.continue")
        }
        .frame(maxWidth: dp(460))
        .padding(.horizontal, dp(24))
        .padding(.top, dp(10))
        .padding(.bottom, dp(16))
        .frame(maxWidth: .infinity)
    }
}

/// Smoothly auto-scrolling horizontal review card carousel with interactive drag support, and a static accessible
/// ScrollView fallback under Reduce Motion, Low Power Mode, or VoiceOver.
private struct ReviewMarquee: View {
    let reviews: [AppStoreReviewQuote]

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var startDate = Date()
    @State private var baseOffset: CGFloat = 0
    @State private var dragDelta: CGFloat = 0
    @State private var isDragging = false
    @State private var isVisible = AppVisibility.shared.isVisible

    private let cardWidth: CGFloat = dp(278)
    private let cardSpacing: CGFloat = dp(14)
    private let pointsPerSecond: CGFloat = 24

    private var loopWidth: CGFloat {
        max(1, CGFloat(reviews.count) * (cardWidth + cardSpacing))
    }

    private var useStaticScroll: Bool {
        HQMotion.decorativeStill || HQAccessibility.voiceOver || typeSize.isAccessibilitySize
    }

    var body: some View {
        if useStaticScroll {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: cardSpacing) {
                    ForEach(reviews) { quote in
                        ReviewQuoteCard(quote: quote, width: typeSize.isAccessibilitySize ? 310 : cardWidth)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, dp(24))
                .padding(.vertical, dp(4))
            }
            .scrollTargetBehavior(.viewAligned)
            .accessibilityIdentifier("review.carousel")
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: isDragging || HQMotion.decorativeStill || !isVisible)) { context in
                let elapsed = isDragging ? 0 : max(0, context.date.timeIntervalSince(startDate))
                let raw = baseOffset + CGFloat(elapsed) * pointsPerSecond - dragDelta
                let normalized = normalizedOffset(raw)

                // Sized by an invisible single-card measuring proxy so the 3× repeating strip never pushes the
                // parent ZStack wider than the viewport.
                HStack(alignment: .top, spacing: 0) {
                    ForEach(reviews) { quote in
                        ReviewQuoteCard(quote: quote, width: cardWidth)
                            .hidden()
                            .accessibilityHidden(true)
                            .frame(width: 0)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, dp(4))
                .overlay(alignment: .leading) {
                    HStack(alignment: .top, spacing: cardSpacing) {
                        ForEach(0..<3, id: \.self) { copy in
                            ForEach(reviews) { quote in
                                ReviewQuoteCard(quote: quote, width: cardWidth)
                                    .accessibilityHidden(copy > 0)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(x: -normalized)
                }
                .clipped()
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.06),
                            .init(color: .black, location: 0.94),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            if !isDragging {
                                let nowElapsed = max(0, Date().timeIntervalSince(startDate))
                                baseOffset = normalizedOffset(baseOffset + CGFloat(nowElapsed) * pointsPerSecond)
                                isDragging = true
                            }
                            dragDelta = value.translation.width
                        }
                        .onEnded { value in
                            baseOffset = normalizedOffset(baseOffset - value.translation.width)
                            dragDelta = 0
                            startDate = Date()
                            isDragging = false
                        }
                )
            }
            .accessibilityIdentifier("review.carousel")
            .onAppear {
                startDate = Date()
            }
            .onReceive(NotificationCenter.default.publisher(for: AppVisibility.didChange)) { _ in
                isVisible = AppVisibility.shared.isVisible
            }
        }
    }

    private func normalizedOffset(_ raw: CGFloat) -> CGFloat {
        let mod = raw.truncatingRemainder(dividingBy: loopWidth)
        return mod < 0 ? mod + loopWidth : mod
    }
}

private struct ReviewQuoteCard: View {
    let quote: AppStoreReviewQuote
    let width: CGFloat

    private static let starAmber = Color(red: 0.96, green: 0.65, blue: 0.14)

    var body: some View {
        let radius = HQShape.radius(18, .card)
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(spacing: dp(4)) {
                ForEach(0..<max(1, min(5, quote.rating)), id: \.self) { _ in
                    Image(systemName: "star.fill")
                        .hqSymbolFont(12, weight: .semibold, cap: 15)
                        .foregroundStyle(Self.starAmber)
                }
            }
            .accessibilityHidden(true)

            Text(quote.title)
                .font(Font.hq(.subheadline).weight(.semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(2)

            Text(quote.body)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)

            Spacer(minLength: 4)

            HStack(spacing: dp(6)) {
                Image(systemName: "person.fill")
                    .hqSymbolFont(11, weight: .medium, cap: 13)
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)

                Text(quote.author)
                    .font(Font.hq(.caption).weight(.medium))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(quote.source)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel3)
                    .lineLimit(1)
            }
        }
        .padding(dp(16))
        .frame(minWidth: width, maxWidth: width, minHeight: dp(174), maxHeight: .infinity, alignment: .topLeading)
        .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color(uiColor: HQPalette.cardEdge), lineWidth: HQShape.hairline)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(quote.rating) stars. \(quote.title). \(quote.body) By \(quote.author), \(quote.source)")
    }
}
