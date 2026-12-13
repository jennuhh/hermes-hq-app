// The Discord invite heads More. Dismissing it temporarily hides the card, while the footer link stays available.
// More search, Settings › Tabs, Quick Actions and Open Quickly skip card rows.

import SwiftUI
import UIKit

@MainActor
enum HQCommunity {
    /// The server's permanent invite (never expires; checked 2026-11-23 against Discord's invite API: "Hermes HQ").
    static let discordInvite = URL(string: "https://discord.gg/KP9cDXD6ET")!
    /// Discord's blurple.
    static let blurple = UIColor(red: 0x58 / 255, green: 0x65 / 255, blue: 0xF2 / 255, alpha: 1)
    /// The More section the card stands in: first in `PagesTabs.sectionOrder`.
    static let sectionID = "community"
    private static let launchesUntilReminder = 20
    private static let dismissedKey = "hqn.more.discordInvite.closed.v2"
    private static let launchesKey = "hqn.more.discordInvite.launchesSinceDismissal"

    static func cardClosed(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: dismissedKey)
    }

    static func setCardClosed(_ closed: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(closed, forKey: dismissedKey)
        defaults.removeObject(forKey: launchesKey)
    }

    static func recordLaunch(in defaults: UserDefaults = .standard) {
        guard cardClosed(in: defaults) else { return }
        // Existing v2 dismissals start at zero, just like a new dismissal.
        let launches = defaults.integer(forKey: launchesKey)
        if launches >= launchesUntilReminder - 1 {
            setCardClosed(false, in: defaults)
        } else {
            defaults.set(launches + 1, forKey: launchesKey)
        }
    }

    /// Opened by the system, not the in-app browser, so the Discord app takes it when it's installed (it claims
    /// discord.gg links) and the browser opens it otherwise.
    static func openInvite(from place: String) {
        AppLog.note("screen", "discord invite: \(place)")
        UIApplication.shared.open(discordInvite)
    }

    static func closeCard() {
        AppLog.note("screen", "discord invite: card closed")
        setCardClosed(true)
        PagesTabs.moreRowsChanged()
    }

    /// The card's More section. `-HQDebugDiscordCard YES` shows it again for screenshots and tests (DEBUG only).
    static func registerMoreCard(isOpenClaw: @escaping @MainActor () -> Bool) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HQDebugDiscordCard") { setCardClosed(false) }
        #endif
        // M2Wiring installs once per process. The rows closure runs on every refresh of More.
        recordLaunch()
        PagesTabs.registerMoreSection(MoreSection(id: sectionID, header: nil) {
            guard !cardClosed() else { return [] }
            return [MoreRow(id: "discord-invite", title: "Join the HQ Discord", symbol: nil, image: nil, tile: .clear, make: {
                openInvite(from: "more card")
                return nil
            }, card: {
                UIHostingConfiguration { DiscordInviteCard(compact: isOpenClaw()) }.hqMargins(16).margins(.vertical, 0)
            })]
        })
    }
}

/// The card at the top of More: the Discord mark, what the server is for, a Join button, and a close button.
struct DiscordInviteCard: View {
    var compact = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var markSize: CGFloat = dp(30)

    private var blurple: Color { Color(uiColor: HQCommunity.blurple) }

    var body: some View {
        if compact { invitation } else { card }
    }

    // Keep the gateway and the first workspace tools in reach on a phone.
    private var invitation: some View {
        HStack(spacing: dp(8)) {
            Button { HQCommunity.openInvite(from: "more card join") } label: {
                HStack(spacing: dp(12)) {
                    if !typeSize.isAccessibilitySize { mark }
                    VStack(alignment: .leading, spacing: dp(4)) {
                        Label("Join the HQ Discord", systemImage: "arrow.up.right")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(OCColor.accentText)
                        Text("Share feedback. The link stays at the bottom of More.")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: dp(44), alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityHint("Opens the HQ server in Discord.")
            .accessibilityIdentifier("more.discord.join")
            close
        }
        .padding(.vertical, dp(12))
    }

    private var close: some View {
        Button {
            HQCommunity.closeCard()
        } label: {
            Image(systemName: "xmark")
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
                .frame(width: dp(28), height: dp(28))
                .background(Circle().fill(Color.hqLabel3.opacity(0.18)))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityHint("Hides this card. The Discord link stays at the bottom of More.")
        .accessibilityIdentifier("more.discord.close")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: dp(8)) {
                Button {
                    HQCommunity.openInvite(from: "more card join")
                } label: {
                    HStack(spacing: dp(10)) {
                        if !typeSize.isAccessibilitySize { mark }
                        Text("Join the HQ Discord")
                            .font(Font.hq(.headline))
                            .foregroundStyle(Color.hqLabel)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "arrow.up.right")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqLabel2)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the HQ server in Discord.")
                .accessibilityIdentifier("more.discord.join")

                Spacer(minLength: 0)
                close
            }
            Text("Share feedback and get updates. The link stays at the bottom of More.")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, dp(6))
        .padding(.bottom, dp(12))
    }

    private var mark: some View {
        RoundedRectangle(cornerRadius: markSize * 0.25, style: .continuous)
            .fill(blurple)
            .frame(width: markSize, height: markSize)
            .overlay {
                Image("Platforms/discord").renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(.white)
                    .frame(width: markSize * 0.6, height: markSize * 0.6)
            }
            .accessibilityHidden(true)
    }
}
