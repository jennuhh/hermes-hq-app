// [onboarding] The welcome a first run opens on (docs/spec/3x-onboarding.md §5.1; `W:src/connection-onboarding.ts:47-57`).

import SwiftUI

struct WelcomeView: View {
    let go: (OnboardingStep) -> Void
    @ScaledMetric(relativeTo: .body) private var symbol: CGFloat = dp(30)
    @Environment(FirstRunLayout.self) private var layout: FirstRunLayout?

    var body: some View {
        FirstRunScroll {
            VStack(alignment: .leading, spacing: 0) {
                // UX study #80: the icon, heading and lead are centred, as on the sign-in screen that follows, so they
                // don't jump sideways; the feature rows below stay leading-aligned.
                VStack(spacing: 0) {
                    WornAppIcon(side: dp(72))
                        .padding(.top, layout?.centred == true ? 0 : dp(12))
                    Text(OnboardingCopy.Welcome.headingLine1 + "\n" + OnboardingCopy.Welcome.headingLine2)
                        .font(Font.hq(.largeTitle, weight: .hqBold))
                        .foregroundStyle(Color.hqLabel)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(OnboardingCopy.Welcome.headingLine1 + " " + OnboardingCopy.Welcome.headingLine2)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("onboarding.welcome")
                        .padding(.top, dp(20))
                    Text(OnboardingCopy.Welcome.lead)
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqLabel2)
                        .lineSpacing(3)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, dp(12))
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: dp(20)) {
                    ForEach(Array(OnboardingCopy.Welcome.points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .top, spacing: dp(14)) {
                            Image(systemName: point.symbol)
                                .font(Font.hq(.title3))
                                .foregroundStyle(Color.hqTint)
                                .frame(width: min(symbol, 52))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: dp(2)) {
                                Text(point.title).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                                Text(point.text).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, dp(28))
                // [Mac calls 2026-11-17] Owner's call (Q19): on the Mac the two ways on sit right under the three
                // points, part of the block (pinned to the window's foot they stood ~340 pt below the words).
                if DeviceWord.isMac {
                    buttons.padding(.top, dp(28))
                }
            }
            .frame(maxWidth: dp(440), alignment: .leading)
            .padding(.horizontal, dp(24))
            .firstRunVerticalPadding(top: 0, bottom: 32, centred: layout?.centred == true)
            .frame(maxWidth: .infinity)
        }
        // UX study #123: the two ways on are pinned under the words, on the page colour, as the system's own setup
        // screens do: at the largest text sizes the words fill several screens, and the buttons must not hide below them.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !DeviceWord.isMac {
                buttons
                    .frame(maxWidth: dp(440))
                    .padding(.horizontal, dp(24))
                    .padding(.vertical, dp(12))
                    .frame(maxWidth: .infinity)
                    .background(Color.hqPage.ignoresSafeArea(edges: .bottom))
            }
        }
        .background(Color.hqPage.ignoresSafeArea())
    }

    private var buttons: some View {
        VStack(spacing: dp(12)) {
            GuideActionButton(title: OnboardingCopy.Welcome.start, id: "onboarding.welcome.start") { go(.start) }
            GuideActionButton(title: OnboardingCopy.Welcome.haveAddress, id: "onboarding.welcome.address", prominent: false) { go(.connect) }
        }
    }
}
