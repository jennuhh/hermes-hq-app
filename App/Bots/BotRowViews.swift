// The Bots tab's cells, drawn in SwiftUI inside UIKit list cells (UIHostingConfiguration). Metrics: spec 06 §6.

import SwiftUI

/// A bot's head with its status badge (bottom-right, 2 pt outside, ringed in the page colour; spec 06 §6.1).
struct BotAvatar: View {
    @Environment(\.hqBadgeRing) private var ring
    var bot: Bot
    var size: CGFloat
    /// [all-gateways] Optional gateway account id scoping photo & mood lookups when rendering bots from multiple gateways.
    var accountId: String? = nil
    /// [botslist] A pinned tile has no second line: its standing problem (an orange dot) and "Waking up…" (a small
    /// spinner) show in the badge's place instead (docs/spec/3x-botslist.md §8, §9).
    var tile = false
    /// The working arc round the face: a pinned tile only (a row rings the whole row).
    var faceArc = false
    /// Only an isolated face (the Mac rail) needs its own unread dot. A row or tile marks the name instead.
    var presence = false
    /// [working-ring] Theme › Working Ring (owner 2026-11-15: where the ring was all that said a bot works, say it).
    @AppStorage(WorkingRing.key) private var ringOn = false   // [ring-off-default]

    var body: some View {
        // [perf] The face's ring shape (a head resolve and a photo lookup) only when the ring is drawn: a row never is.
        // [working-ring] The working state only: the ring's own gate reads Working Ring, so it follows the switch live.
        let arc = faceArc && BotList.showsArc(bot, ring: true)
        HeadImage(raw: bot.head, profile: bot.id, accountId: accountId, size: size, working: bot.isWorking, moods: true)
            // [mac-polish-1209] On the Mac the badge's ring is cut out of the face, so the row behind (chosen, hovered,
            // the panel) shows through; a ring painted in one fixed colour read as a sticker on a chosen row.
            .modifier(BadgeCutout(spot: DeviceWord.isMac ? badgeSpot : nil))
            .workingArc(arc, shape: arc ? WorkingArc.faceShape(raw: bot.head, profile: bot.id, size: size) : .circle,
                        lineWidth: WorkingArc.faceLine, outset: WorkingArc.faceOutset)
            .overlay(alignment: .bottomTrailing) {
                let status = tile ? BotList.rowStatus(bot) : .idle
                // [working-ring] A standing problem stays until the bot's next good reply, so a tile asked to try again
                // showed only the orange badge, the ring alone saying it works. Ring off: the working dots while it works.
                let workingOverProblem = BotList.tileShowsWorkingOverProblem(bot, status: status, ringOn: ringOn)
                if status == .attention && !workingOverProblem {
                    AttentionBadge(height: Self.badgeSize(size)).offset(x: dp(2), y: 2)
                } else if status == .waking {
                    ProgressView().controlSize(.small)
                        .frame(width: Self.badgeSize(size), height: Self.badgeSize(size))
                        // [mac-polish-1209] On the Mac the ring is cut out of the face (`BadgeCutout`), not painted:
                        // this read the outer `ring`, so the spinner kept a page-coloured disc on a chosen row.
                        .background(Circle().fill(DeviceWord.isMac ? Color.clear : (ring ?? Color.hqPage)).padding(-dp(2)))
                        .offset(x: dp(2), y: 2)
                        .accessibilityHidden(true)
                } else if status == .needsInput {
                    // A face with no line beside it (a pinned tile, the Mac's sidebar) had no cue that its bot waits
                    // for you: the working dots, or nothing. The orange dot, as a waiting chat's Sessions row wears.
                    WaitingBadge(height: Self.presenceSize(size) + 2).offset(x: 1, y: 1)
                } else {
                    // [presence] The display for "Using its computer", the dots for a running turn or browser use.
                    switch BotList.rowBadge(bot) {
                    case .working: WorkingBadge(height: Self.badgeSize(size)).offset(x: dp(2), y: 2)
                    case .computer: ComputerBadge(height: Self.badgeSize(size)).offset(x: dp(2), y: 2)
                    case nil:
                        if presence, bot.unread { PresenceDot(height: Self.presenceSize(size)).offset(x: 1, y: 1) }
                    }
                }
            }
            .environment(\.hqBadgeRing, DeviceWord.isMac ? Color.clear : ring)   // [mac-polish-1209] cut out, not painted
    }

    /// [mac-polish-1209] Where the overlay's badge sits (as the branches above choose it), for `BadgeCutout`.
    private var badgeSpot: BadgeSpot? {
        let status = tile ? BotList.rowStatus(bot) : .idle
        if status == .attention && !BotList.tileShowsWorkingOverProblem(bot, status: status, ringOn: ringOn) {
            return BadgeSpot(side: Self.badgeSize(size), x: dp(2), y: 2)
        }
        if status == .waking { return BadgeSpot(side: Self.badgeSize(size), x: dp(2), y: 2) }
        if status == .needsInput { return BadgeSpot(side: Self.presenceSize(size) + 2, x: 1, y: 1) }
        switch BotList.rowBadge(bot) {
        case .working, .computer: return BadgeSpot(side: Self.badgeSize(size), x: dp(2), y: 2)
        case nil: return presence && bot.unread ? BadgeSpot(side: Self.presenceSize(size), x: 1, y: 1) : nil
        }
    }

    /// `clamp(14, 0.36 × head, 22)`: 20 pt on a 56 pt head.
    static func badgeSize(_ size: CGFloat) -> CGFloat { (min(22, max(14, size * 0.36))).rounded() }

    /// `clamp(8, 0.24 × head, 16)`: 12 pt on a 50 pt head.
    static func presenceSize(_ size: CGFloat) -> CGFloat { (min(16, max(8, size * 0.24))).rounded() }
}

/// [heads] Unread: a small round dot on the face's corner (the dot-matrix head's presence badge), white on a dark
/// page and black on a light one, with the other badges' 2 pt page-colour ring. Rows and tiles draw their own mark instead.
struct PresenceDot: View {
    var height: CGFloat
    @Environment(\.hqBadgeRing) private var ring
    var body: some View {
        Circle()
            .fill(Color.hqLabel)
            .frame(width: height, height: height)
            .background(Circle().fill(ring ?? Color.hqPage).padding(-dp(2)))
            .accessibilityHidden(true)
    }
}

/// Waiting for the person (an approval, a question): an orange dot with the other badges' 2 pt page-colour ring.
struct WaitingBadge: View {
    var height: CGFloat
    @Environment(\.hqBadgeRing) private var ring
    var body: some View {
        Circle()
            .fill(Color.hqOrange)
            .frame(width: height, height: height)
            .background(Circle().fill(ring ?? Color.hqPage).padding(-dp(2)))
            .accessibilityHidden(true)
    }
}

/// Working: a tint circle with three white dots and a 2 pt page-colour ring (`bot-avatar.css`; spec 06 §6.1: 20 pt on
/// a 56 pt head, not the 32 pt capsule round 2 found). The dots brighten in turn, as the chat's typing dots do (0.2 s
/// apart, every 1.2 s, on the same clock); they stood still, so a working bot read as stuck (owner, 2026-10-28; the web
/// pulses them, `bot-avatar.css:17`). Still under Reduce Motion: typing dots aren't decoration.
struct WorkingBadge: View {
    var height: CGFloat
    @Environment(\.hqBadgeRing) private var ring
    var body: some View {
        let dot = max(2, (height * 0.15).rounded())
        let gap = max(1, (height * 0.1).rounded())
        // Keep the pure SwiftUI Circle as the layout root and draw the UIKit dot layers in an overlay: a direct
        // UIViewRepresentable exports a zero firstTextBaseline, which pushes trailing HStacks down inside baseline-
        // aligned rows such as SessionTitleLine.
        Circle()
            .fill(Color.hqTintFill)
            .frame(width: height, height: height)
            .overlay {
                if HQMotion.reduced {
                    HStack(spacing: gap) {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.hqOnTintFill).frame(width: dot, height: dot) }
                    }
                } else {
                    WorkingBadgeDotsView(dot: dot, gap: gap)
                }
            }
            .background(Circle().fill(ring ?? Color.hqPage).padding(-dp(2)))
            .accessibilityHidden(true)
    }

    /// The chat's typing wave (`ChatWaitingCell.animate`): 30 % → 100 % over the first quarter, back by half, then rest.
    static func wave(_ time: TimeInterval) -> Double {
        let t = (time.truncatingRemainder(dividingBy: 1.2) + 1.2).truncatingRemainder(dividingBy: 1.2) / 1.2
        guard t < 0.5 else { return 0.3 }
        let half = t < 0.25 ? t / 0.25 : 1 - (t - 0.25) / 0.25
        return 0.3 + 0.7 * (0.5 - cos(half * .pi) / 2)
    }
}

/// [perf] GPU-driven `CAKeyframeAnimation` opacity wave for `WorkingBadge`'s 3 dots, replacing a 30 FPS SwiftUI
/// `TimelineView` so active bots burn ~0% MainActor CPU across sidebar, rail, and list rows.
private struct WorkingBadgeDotsView: UIViewRepresentable {
    var dot: CGFloat
    var gap: CGFloat

    func makeUIView(context: Context) -> DotsLayerView { DotsLayerView(dot: dot, gap: gap) }
    func updateUIView(_ view: DotsLayerView, context: Context) { view.update(dot: dot, gap: gap) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: DotsLayerView, context: Context) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: dot * 3 + gap * 2, height: dot))
    }

    final class DotsLayerView: UIView {
        private var dot: CGFloat
        private var gap: CGFloat
        private let dotLayers = [CALayer(), CALayer(), CALayer()]
        private var visibilityObserver: NSObjectProtocol?

        init(dot: CGFloat, gap: CGFloat) {
            self.dot = dot
            self.gap = gap
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            for d in dotLayers {
                d.opacity = 0.3
                layer.addSublayer(d)
            }
            registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (v: DotsLayerView, _) in
                v.applyColor()
            }
            visibilityObserver = NotificationCenter.default.addObserver(forName: AppVisibility.didChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncAnimation() }
            }
            applyColor()
        }

        isolated deinit {
            if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func update(dot: CGFloat, gap: CGFloat) {
            guard self.dot != dot || self.gap != gap else { return }
            self.dot = dot
            self.gap = gap
            setNeedsLayout()
        }

        private func applyColor() {
            let color = HQPalette.onTintFill.resolvedColor(with: traitCollection).cgColor
            for d in dotLayers { d.backgroundColor = color }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let totalW = dot * 3 + gap * 2
            let startX = (bounds.width - totalW) * 0.5
            let y = (bounds.height - dot) * 0.5
            let r = dot * 0.5
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (i, d) in dotLayers.enumerated() {
                d.frame = CGRect(x: startX + CGFloat(i) * (dot + gap), y: y, width: dot, height: dot)
                d.cornerRadius = r
            }
            CATransaction.commit()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncAnimation()
        }

        private func syncAnimation() {
            guard window != nil, !HQMotion.reduced, AppVisibility.shared.isVisible else {
                for d in dotLayers { d.removeAnimation(forKey: "wave") }
                return
            }
            let now = CACurrentMediaTime()
            let cycle = now.truncatingRemainder(dividingBy: 1.2)
            let ease = CAMediaTimingFunction(name: .easeInEaseOut)
            for (i, d) in dotLayers.enumerated() {
                guard d.animation(forKey: "wave") == nil else { continue }
                let anim = CAKeyframeAnimation(keyPath: "opacity")   // motion-ok: skipped when HQMotion.reduced
                anim.values = [0.3, 1.0, 0.3, 0.3]
                anim.keyTimes = [0.0, 0.25, 0.5, 1.0]
                anim.timingFunctions = [ease, ease, CAMediaTimingFunction(name: .linear)]
                anim.duration = 1.2
                anim.repeatCount = .infinity
                anim.beginTime = now - cycle + Double(i) * 0.2
                anim.preferredFrameRateRange = HQMotion.pulseFrameRate
                d.add(anim, forKey: "wave")
            }
        }
    }
}

/// [botslist] A standing problem on a pinned tile: an orange circle with the working badge's 2 pt page-colour ring.
struct AttentionBadge: View {
    var height: CGFloat
    @Environment(\.hqBadgeRing) private var ring
    var body: some View {
        Image(systemName: "exclamationmark")
            .font(Font.hqSystem(size: height * 0.55, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: height, height: height)
            .background(Circle().fill(Color.hqOrange))
            .background(Circle().fill(ring ?? Color.hqPage).padding(-dp(2)))
            .accessibilityHidden(true)
    }
}

/// [presence] Using its computer: a tint circle with a white display and the working badge's 2 pt page-colour ring
/// (R:src/ui-kit/bot-avatar.tsx:14-29; spec 3x-presence §4.2).
struct ComputerBadge: View {
    var height: CGFloat
    @Environment(\.hqBadgeRing) private var ring
    var body: some View {
        Image(systemName: "display")
            .font(Font.hqSystem(size: height * 0.5, weight: .bold))
            .foregroundStyle(Color.hqOnTintFill)   // [paper-ink] the tint's own ink: white on blue, dark on Paper's ivory
            .frame(width: height, height: height)
            .background(Circle().fill(Color.hqTintFill))
            .background(Circle().fill(ring ?? Color.hqPage).padding(-dp(2)))
            .accessibilityHidden(true)
    }
}

/// [mac-polish-1209] A face badge's circle: its side and its offset from the face's bottom-trailing corner.
struct BadgeSpot: Equatable {
    var side: CGFloat
    var x: CGFloat
    var y: CGFloat
}

/// [mac-polish-1209] Cuts a badge's ring out of the face under it (a reverse mask), so whatever is behind the face
/// shows round the badge: the badges' own rings were painted in one fixed colour and read as stickers on a chosen or
/// hovered Mac row. The ring is a whole point wide. No spot: the face as it is.
struct BadgeCutout: ViewModifier {
    var spot: BadgeSpot?
    func body(content: Content) -> some View {
        if let spot {
            let ring = MacIdiom.pt(2)
            content.mask {
                Rectangle()
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .frame(width: spot.side + 2 * ring, height: spot.side + 2 * ring)
                            .offset(x: spot.x + ring, y: spot.y + ring)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
        } else {
            content
        }
    }
}

private struct BadgeRingKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    /// What a face's badges (the unread dot, working dots, attention, computer) are ringed in: the page by default
    /// (nil). [mac] Mac polish #55: the Mac's sidebar gives its panel's, where a page-white ring showed on the iOS look's
    /// grey panel as a halo round every unread dot.
    var hqBadgeRing: Color? {
        get { self[BadgeRingKey.self] }
        set { self[BadgeRingKey.self] = newValue }
    }
}

/// The row's ⋯ menu actions (M1: open and mark read; the rest needs gateway writes that come later).
struct BotRowActions {
    var open: () -> Void
    var markRead: () -> Void
    /// [a11y] Named actions on the row (a pinned bot's Move Earlier / Move Later at accessibility sizes).
    var moves: [BotAccessibilityAction] = []
}

/// [a11y] A named accessibility action: what a drag does, for VoiceOver and Switch Control.
struct BotAccessibilityAction {
    var name: String
    var run: () -> Void
}

extension View {
    func botAccessibilityActions(_ actions: [BotAccessibilityAction]) -> some View {
        accessibilityActions {
            ForEach(actions.indices, id: \.self) { index in
                Button(actions[index].name, action: actions[index].run)
            }
        }
    }
}

/// The iOS/Native bot row's geometry; scales with UI Scale on Mac (`MacGlyph.chromeScale`) so faces and heights don't freeze while text grows.
@MainActor enum BotRowMetrics {
    private static var macFactor: CGFloat { DeviceWord.isMac ? MacGlyph.chromeScale : 1 }
    static var face: CGFloat { (Density.ios(50, 34) * macFactor).rounded() }
    static var gap: CGFloat { Density.ios(12, 10) }
    static var leading: CGFloat { ListGutter.side }
    static var padV: CGFloat { Density.ios(10, 6) }
    static var minHeight: CGFloat { (Density.ios(74, 50) * macFactor).rounded() }
    /// Where the separator starts: under the text.
    static var textLeading: CGFloat { leading + face + gap }
}

/// One bot row: 50 pt head, name + time, two-line preview, unread circle at the trailing edge. [botsminimal] No ⋯: a
/// long press holds the row's menu (owner, 2026-10-27).
struct BotRowView: View {
    var bot: Bot
    var time: String
    var actions: BotRowActions
    /// Muted on this iPhone: a bell.slash beside the pin (parity §3).
    var muted = false
    /// [all-gateways] Optional gateway account id for multi-gateway avatar/mood scoping.
    var accountId: String? = nil
    /// [all-gateways] Optional qualifier for global sections and names shared across gateways.
    var gatewayTag: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var rawPreviewLine: CGFloat = 20
    @ScaledMetric(relativeTo: .footnote) private var rawGlyph: CGFloat = dp(13)
    private var previewLine: CGFloat { DeviceWord.isMac ? (rawPreviewLine * MacGlyph.chromeScale).rounded() : rawPreviewLine }
    private var glyph: CGFloat { DeviceWord.isMac ? MacGlyph.accessorySize : rawGlyph }

    private var large: Bool { typeSize.isAccessibilitySize }
    /// [mac-polish-1209] The name's weight. On the Mac a resting row is regular and an unread or working one medium
    /// (every row was semibold, so nothing stood out); the iPhone keeps semibold.
    private var nameWeight: Font.Weight { DeviceWord.isMac ? (bot.unread || bot.isWorking ? .medium : .regular) : .semibold }
    /// The live mute, so VoiceOver reads a timed one's end ("Muted until 6:30 PM").
    private var muteForVoiceOver: BotMute? { muted ? BotMuteCenter.shared.mute(of: bot.id) : nil }

    var body: some View {
        if Theme.isDesktop && !large { desktopBody } else { iosBody }   // [desktoplook2]
    }

    /// Preserve both ends of long names. Keep the gateway separate so a long name cannot push it off screen.
    @ViewBuilder private func identity(_ style: Font.TextStyle) -> some View {
        let name = Text(bot.name)
            .font(Font.hq(style, weight: nameWeight))
            .foregroundStyle(Color.hqLabel)
            .lineLimit(large ? nil : 1)
            .truncationMode(.middle)
        if let gatewayTag, !gatewayTag.isEmpty {
            let gateway = Text(gatewayTag)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(large ? nil : 1)
                .truncationMode(.middle)
            if large {
                VStack(alignment: .leading, spacing: dp(2)) { name; gateway }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: dp(4)) {
                    name
                    Text("·").foregroundStyle(Color.hqLabel2)
                    // Both labels can yield space in a narrow pane, even at the largest Mac UI scale.
                    gateway.frame(maxWidth: HQFont.scaled(96), alignment: .leading)
                }
            }
        } else {
            name
        }
    }

    /// [desktoplook2] The desktop roster's row (phone-ui-desktop.css:193-203, 272-276): a 32 pt face, the name and its
    /// time on one line, one line of preview, 60 pt tall. No separators (the list hides them in the look); the press is
    /// the list's inset box. At the accessibility sizes the iOS row is kept (it grows).
    private var desktopBody: some View {
        HStack(alignment: .center, spacing: 0) {
            HStack(alignment: .center, spacing: DesktopRows.gap) {
                BotAvatar(bot: bot, size: DesktopRows.face, accountId: accountId)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                        HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                            identity(DesktopRows.titleStyle)
                            if bot.hidden {
                                Image(systemName: "eye.slash").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                        Spacer(minLength: 0)
                        Text(time)
                            .font(Font.hq(.caption2))
                            .monospacedDigit()
                            .foregroundStyle(BotList.showsUnread(bot) ? Color.hqTintText : Color.hqLabel2)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    let line = BotList.secondLine(bot)
                    HStack(alignment: .center, spacing: dp(6)) {
                        previewText(line, in: DesktopRows.previewStyle)
                            .font(Font.hq(DesktopRows.previewStyle))
                            .foregroundStyle(line.tone == .tint ? Color.hqTintText : line.tone == .attention ? Color.hqOrange : Color.hqLabel2)
                            .lineLimit(bot.step != nil && BotList.rowStatus(bot) == .working ? 1 : DesktopRows.previewLines)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if muted { Image(systemName: "bell.slash.fill").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2).accessibilityHidden(true) }
                        if bot.pinned { Image(systemName: "pin.fill").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2) }
                        if BotList.showsUnread(bot) { Circle().fill(muted ? Color.hqLabel3 : Color.hqTint).frame(width: dp(8), height: dp(8)) }
                    }
                }
            }
            .padding(.vertical, DesktopRows.padV)
            .padding(.horizontal, DesktopRows.gutter)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(BotList.accessibilityLabel(bot, time: time, muted: muted, mute: muteForVoiceOver, gatewayTag: gatewayTag))
            .accessibilityAddTraits(.isButton)
            .botAccessibilityActions(actions.moves)
        }
        .frame(minHeight: DesktopRows.height)
        .frame(height: DesktopRows.fixedHeight)
        .rowArc(BotList.showsArc(bot, ring: true))   // [working-ring] the gate reads the switch
    }

    private var iosBody: some View {
        HStack(alignment: large ? .top : .center, spacing: 0) {
            HStack(alignment: large ? .top : .center, spacing: BotRowMetrics.gap) {
                BotAvatar(bot: bot, size: BotRowMetrics.face, accountId: accountId)
                    .padding(.top, large ? dp(4) : 0)
                VStack(alignment: .leading, spacing: Density.compact ? dp(1) : dp(4)) {
                    topLine
                    bottomLine
                    // [a11y] At accessibility sizes the pin, bell and unread dot sit on the time's line, so the
                    // preview keeps the row's whole width (stress round 1: it was squeezed into a narrow column).
                    if large {
                        HStack(alignment: .center, spacing: dp(8)) {
                            timeText
                            Spacer(minLength: 0)
                            marks(topPadded: false)
                        }
                    }
                }
                .frame(minHeight: Density.ios(52, 34))
            }
            .padding(.vertical, BotRowMetrics.padV)
            .padding(.horizontal, BotRowMetrics.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(BotList.accessibilityLabel(bot, time: time, muted: muted, mute: muteForVoiceOver, gatewayTag: gatewayTag))
            .accessibilityAddTraits(.isButton)
            .botAccessibilityActions(actions.moves)
        }
        .frame(minHeight: large ? 0 : BotRowMetrics.minHeight)
        .rowArc(BotList.showsArc(bot, ring: true))   // [working-ring] the gate reads the switch
    }

    private var topLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                identity(Density.compact ? .callout : .body)
                if bot.hidden {
                    Image(systemName: "eye.slash")
                        .font(Font.hqSystem(size: min(glyph, 26)))
                        .foregroundStyle(Color.hqLabel2)
                }
            }
            Spacer(minLength: 0)
            if !large { timeText }
        }
    }

    private var timeText: some View {
        Text(time)
            .font(Font.hq(.caption))
            .monospacedDigit()
            .foregroundStyle(BotList.showsUnread(bot) ? Color.hqTintText : (DeviceWord.isMac ? Color.hqLabel3 : Color.hqLabel2))
            .lineLimit(1)
            .fixedSize()
    }

    /// The preview with its lead ("Draft:", "From Inbox:") in the label colour (spec 02 §6.4 item 4; verify round 3).
    /// `style`: the style the line is set in (its lead is that font at a weight, `Text.hqWeight`).
    private func previewText(_ line: (text: String, tone: BotList.Tone), in style: Font.TextStyle) -> Text {
        guard BotList.rowStatus(bot) == .idle, let prefix = bot.previewPrefix, line.text.hasPrefix(prefix + " ") else { return Text(line.text) }
        let rest = String(line.text.dropFirst(prefix.count))
        // [botslist] "Not Delivered:" is red and semibold, as the Sessions row draws it (parity §3 L189).
        if prefix == RosterPreview.notDeliveredPrefix {
            return Text("\(Text(prefix).hqWeight(.semibold, in: style).foregroundStyle(Color.hqRed))\(rest)")
        }
        return Text("\(Text(prefix).foregroundStyle(Color.hqLabel))\(rest)")
    }

    private var bottomLine: some View {
        let line = BotList.secondLine(bot)
        return HStack(alignment: .top, spacing: dp(6)) {
            // [botslist] "Waking up…" has a small spinner before the words (`bot-row.tsx:198`).
            if BotList.rowStatus(bot) == .waking {
                ProgressView().controlSize(.mini).frame(height: previewLine).accessibilityHidden(true)
            }
            previewText(line, in: Density.compact ? .footnote : .subheadline)
                .font(Font.hq(Density.compact ? .footnote : .subheadline))
                .foregroundStyle(line.tone == .tint ? Color.hqTint : line.tone == .attention ? Color.hqOrange : Color.hqLabel2)
                // [mac] Stress test 2026-10-28: one line in both looks. [toolnow] A step's line too: the row keeps its
                // height as the steps change.
                .lineLimit(large ? 3 : DeviceWord.isMac || Density.compact || (bot.step != nil && BotList.rowStatus(bot) == .working) ? 1 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !large { marks(topPadded: true) }
        }
    }

    /// The bell (muted here), the pin and the unread dot (grey when muted, as a muted group chat's).
    @ViewBuilder private func marks(topPadded: Bool) -> some View {
        if muted {
            Image(systemName: "bell.slash.fill")
                .font(Font.hqSystem(size: min(glyph, 26) * 0.9))
                .foregroundStyle(Color.hqLabel2)
                .padding(.top, topPadded ? max(0, (previewLine - min(glyph, 26)) / 2) : 0)
                .accessibilityHidden(true)
        }
        if bot.pinned {
            Image(systemName: "pin.fill")
                .font(Font.hqSystem(size: min(glyph, 26) * 0.9))
                .foregroundStyle(Color.hqLabel2)
                .padding(.top, topPadded ? max(0, (previewLine - min(glyph, 26)) / 2) : 0)
        }
        if BotList.showsUnread(bot) {
            let dot = Density.ios(16, 10)   // [density] the one-line preview's size in Compact
            Circle()
                .fill(muted ? Color.hqLabel3 : Color.hqTint)
                .frame(width: dot, height: dot)
                .padding(.top, topPadded ? max(0, (previewLine - dot) / 2) : 0)
        }
    }
}

/// A pinned tile: 60 pt head over the name (Footnote medium, two lines), 10 pt unread circle beside the name.
/// A press dims the head to 72 % (not a row rectangle).
struct PinnedTileView: View {
    var bot: Bot
    var press: TilePress
    var muted = false
    /// [a11y] Move Earlier / Move Later: the tile drag's path for VoiceOver and Switch Control.
    var moves: [BotAccessibilityAction] = []
    /// [all-gateways] Optional gateway account id for multi-gateway avatar/mood scoping.
    var accountId: String? = nil
    /// [all-gateways] Optional gateway subtitle under the name when pinned bots span multiple gateways.
    var gatewayTag: String? = nil
    /// [compact] 60 pt (was 72): the pinned row was the tallest thing on the Bots tab (owner 2026-10-17: too big).
    /// On Mac, compact 42 pt heads keep 4 pinned bots cleanly aligned in a single horizontal strip.
    static var face: CGFloat { DeviceWord.isMac ? HQFont.scaled(42) : Density.ios(60, 44) }
    static let gap: CGFloat = MacIdiom.pt(6)

    var body: some View {
        let faceSide = DeviceWord.isMac ? Self.face : (Theme.isDesktop ? HQFont.scaled(48) : Self.face)
        VStack(spacing: DeviceWord.isMac ? dp(4) : (Theme.isDesktop ? dp(8) : Self.gap)) {
            // Unread shows once, as the circle beside the name: the face's corner dot made it two (owner, 2026-10-28).
            BotAvatar(bot: bot, size: faceSide, accountId: accountId, tile: true, faceArc: true, presence: false)
                .modifier(TileHalo(press: press, shape: WorkingArc.faceShape(raw: bot.head, profile: bot.id,
                                                       size: faceSide)))
            VStack(spacing: dp(1)) {
                HStack(alignment: .center, spacing: dp(4)) {
                    Text(bot.name)
                        .font(Font.hq(DeviceWord.isMac ? .caption : .footnote, weight: .medium))
                        .foregroundStyle(Color.hqLabel)
                        .multilineTextAlignment(.center)
                        .lineLimit(DeviceWord.isMac ? 1 : (gatewayTag == nil ? 2 : 1))
                        .truncationMode(.middle)
                        .minimumScaleFactor(DeviceWord.isMac ? 0.82 : 1)
                    if muted {
                        Image(systemName: "bell.slash.fill")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                            .accessibilityHidden(true)
                    }
                    if BotList.showsUnread(bot) {
                        Circle().fill(muted ? Color.hqLabel3 : Color.hqTint).frame(width: DeviceWord.isMac ? dp(6) : dp(10), height: DeviceWord.isMac ? dp(6) : dp(10))
                    }
                }
                if let gatewayTag, !gatewayTag.isEmpty {
                    Text(gatewayTag)
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .allowsTightening(true)
                        .minimumScaleFactor(DeviceWord.isMac ? 1 : 0.85)
                }
            }
        }
        .padding(.vertical, dp(4))
        .padding(.horizontal, DeviceWord.isMac ? dp(1) : dp(4))
        .frame(maxWidth: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BotList.accessibilityLabel(bot, time: "", muted: muted, mute: muted ? BotMuteCenter.shared.mute(of: bot.id) : nil, gatewayTag: gatewayTag))
        .accessibilityAddTraits(.isButton)
        .botAccessibilityActions(moves)
    }
}

/// [perf] A tile's pressed state, flipped by its cell's `configurationUpdateHandler`, so a press dims the face without
/// building the tile's hosting content again. One per registration pass: a reused cell starts from its own state.
@Observable final class TilePress {
    private(set) var pressed: Bool
    /// [mac] Stress test 2026-10-28 #6: the tile of the chat open beside the list (two panes). Dimmed like a press it
    /// read as an offline bot (and a dot-matrix head barely changed), so it gets a mark of its own (`TileHalo`).
    private(set) var marked = false
    /// [mac] The pointer is over the tile (`MacHover.ownsHover`): the halo, never the rows' square fill.
    private(set) var hovered = false

    init(_ state: UICellConfigurationState, marks: Bool = false) {
        pressed = state.isHighlighted || (state.isSelected && !marks)
        marked = marks && state.isSelected && !state.isHighlighted
    }

    /// `marks`: the list keeps the open chat's row selected (two panes); a selection is then a mark, not a press.
    func update(_ state: UICellConfigurationState, marks: Bool = false) {
        let now = state.isHighlighted || (state.isSelected && !marks)
        if now != pressed { pressed = now }
        let mark = marks && state.isSelected && !state.isHighlighted
        if mark != marked { marked = mark }
        #if targetEnvironment(macCatalyst)
        let accent = MacSelection.emphasized(.list)
        if accent != focused { focused = accent }
        #endif
    }

    func hover(_ on: Bool) { if on != hovered { hovered = on } }

    #if targetEnvironment(macCatalyst)
    /// [mac] Stress test 2026-10-28 #54: the list has the focus, so the mark is the accent (`MacSelection`).
    private(set) var focused = MacSelection.emphasized(.list)
    #endif
}

/// The tile's face answers for the whole tile (owner 2026-10-28: "only the bot itself" shows hover and press, no square
/// behind the tile): a soft round halo the shape of the head, 5 pt round it. On the Mac hover, press and "this bot's
/// chat is open" are all that halo: faint under the pointer, the selection grey on a press, and the rows' mark (the
/// accent while the list has the focus, grey otherwise) for the open chat. On the iPhone and iPad a press still dims
/// the face to 72 %, and the open chat (iPad, two panes) gets the halo in the rows' pressed grey.
/// Its own view, so only it reads `press` and runs again when it flips.
struct TileHalo: ViewModifier {
    var press: TilePress
    /// [mac] Stress test 2026-10-28 round 2: the face's own edge: a tile's rounded square gets a rounded ring, every other
    /// head (round, dot-matrix, shaped) a round one.
    var shape: WorkingArc.Shape = .circle
    /// [mac] Stress test 2026-10-28 round 6: 2 pt further out on the Mac, where the ring is the open chat's mark. On a
    /// dot-matrix face (Inbox) the ring sat about 1 pt from the outer dots; now about 3.
    static let spread: CGFloat = DeviceWord.isMac ? MacIdiom.pt(7) : 5
    /// The ring's width: wide enough to read as the mark, outside the face so nothing fills behind it.
    static let ring: CGFloat = MacIdiom.half(2.5)

    func body(content: Content) -> some View {
        content
            .opacity(dims ? 0.72 : 1)
            // [mac] Stress test 2026-10-28 round 2: a ring round the face, not a disc behind it: the disc filled the gaps of
            // a dot-matrix head and showed through it as a coloured face.
            .overlay {
                GeometryReader { box in
                    ringShape(side: max(box.size.width, box.size.height) + Self.spread * 2)
                        .padding(-Self.spread)
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: HQMotion.fade), value: press.pressed)   // motion-ok: opacity and colour only
            .animation(.easeOut(duration: HQMotion.hover), value: press.hovered)   // motion-ok: colour only
    }

    @ViewBuilder private func ringShape(side: CGFloat) -> some View {
        let color = halo.map { Color(uiColor: $0) } ?? Color.clear
        if case .rounded = shape {
            RoundedRectangle(cornerRadius: side * BotFaces.cornerShare, style: .continuous).strokeBorder(color, lineWidth: Self.ring)
        } else {
            Circle().strokeBorder(color, lineWidth: Self.ring)
        }
    }

    private var dims: Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        return press.pressed
        #endif
    }

    private var halo: UIColor? {
        #if targetEnvironment(macCatalyst)
        // A thin ring needs more colour than the disc had: the accent itself while its pane has the focus.
        if press.marked { return press.focused ? HQPalette.tint : HQPalette.label3 }
        if press.pressed { return HQPalette.label3 }
        return press.hovered ? MacHover.buttonFill : nil
        #else
        return press.marked ? HQPalette.cellPressed : nil
        #endif
    }
}

/// A section header: the name in Subheadline semibold label-2 (the Desktop Look's tracked capitals), and at the trailing
/// edge a caret, down while the section is open and right while it's folded. [botscaret] A folded section shows its
/// count just before the caret; an open one drops it. Both sit softer than the name (owner, 2026-10-27; reverses the
/// [botsminimal] no-chevron call and its fade of a folded name). A tap anywhere on the header still folds it.
struct BotSectionHeaderView: View {
    /// [botsminimal] One of the hold menu's items, offered to VoiceOver as an action.
    struct Action {
        var name: String
        var run: () -> Void
    }

    var title: String
    var count: Int
    var collapsed: Bool
    /// [groups] What the count counts, for VoiceOver ("Group Chats, 2 group chats").
    var unit: (one: String, many: String) = ("bot", "bots")
    /// [botsminimal] A user section's menu items (Rename…, Move Up, Move Down, Delete Section).
    var actions: [Action] = []
    /// [all-gateways] Optional 3-tone gateway status dot (green / orange / grey).
    var gatewayTone: GatewayConnectionTone? = nil
    /// [all-gateways] Optional inline gateway status word ("Connecting…", "Offline", "Signed Out", "Sleeping").
    var gatewayStatus: String? = nil
    /// [all-gateways] Optional SF Symbol identifying Cloud or OpenClaw gateways.
    var gatewaySymbol: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize   // [groups]
    @State private var headerHovered = false

    /// [botscaret] The count and caret: label-3, faded further so they fall behind the name and the rows.
    private static let softOpacity = 0.6

    private var dotColor: Color {
        switch gatewayTone {
        case .online: Color(uiColor: .systemGreen)
        case .pending: Color(uiColor: .systemOrange)
        case .offline, nil: Color(uiColor: .systemGray2)
        }
    }

    @ViewBuilder private var leadingGatewayChrome: some View {
        if gatewayTone != nil {
            Circle()
                .fill(dotColor)
                .frame(width: dp(7), height: dp(7))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var trailingGatewayGlyph: some View {
        if let gatewaySymbol {
            Image(systemName: gatewaySymbol)
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
    }

    var body: some View {
        if Theme.isDesktop { desktopBody } else { iosBody }   // [desktoplook2]
    }

    /// [desktoplook2] The desktop's section label (WORK): tracked capitals, 36 pt, 10 pt above
    /// (phone-ui-desktop.css:277-281).
    private var desktopBody: some View {
        HStack(spacing: dp(6)) {
            leadingGatewayChrome
            HQSectionTitle(title)   // [design-study step 2] the one section header's words
            trailingGatewayGlyph
            Spacer(minLength: 0)
            if let gatewayStatus, !gatewayStatus.isEmpty {
                Text(gatewayStatus)
                    .font(Font.hq(.caption2))
                    .foregroundStyle(gatewayTone == .pending ? Color.hqOrange : Color.hqLabel3)
                    .lineLimit(1)
            }
            trailing(font: Font.hqSystem(size: HQFont.legibleLiteral(DesktopRows.labelSize * HQFont.dynamicRatio(nil))),
                     chevron: Font.hqSystem(size: HQFont.legibleLiteral(DesktopRows.labelSize * HQFont.dynamicRatio(nil)), weight: .semibold))
        }
        .padding(.horizontal, DesktopRows.gutter)
        .frame(minHeight: dp(36))
        .padding(.top, dp(10))
        .contentShape(Rectangle())
        .onHover { headerHovered = $0 }
        .modifier(SectionHeaderAccessibility(label: spokenLabel, collapsed: collapsed, actions: actions))
    }

    private var spokenLabel: String {
        let base = "\(title), \(count) \(count == 1 ? unit.one : unit.many)"
        if let gatewayStatus, !gatewayStatus.isEmpty { return "\(base), \(gatewayStatus)" }
        return base
    }

    private var iosBody: some View {
        HStack(spacing: dp(6)) {
            leadingGatewayChrome
            HQSectionTitle(title)   // [design-study step 2] the one section header's words
            trailingGatewayGlyph
            Spacer(minLength: 0)
            if let gatewayStatus, !gatewayStatus.isEmpty {
                Text(gatewayStatus)
                    .font(Font.hq(.caption))
                    .foregroundStyle(gatewayTone == .pending ? Color.hqOrange : Color.hqLabel3)
                    .lineLimit(1)
            }
            trailing(font: Font.hq(.subheadline), chevron: Font.hq(.subheadline, weight: .semibold))
        }
        .padding(.leading, ListGutter.side)
        .padding(.trailing, ListGutter.side)
        // [soft-cards] On a card the name stands as far under the card's top as the last row's words over its foot:
        // no room above for parting it from the group before (the card's own edge does that).
        .frame(minHeight: BackdropCards.live ? Density.ios(34, 28) : Density.ios(44, 34))   // [density]
        .padding(.top, BackdropCards.live ? 0 : Density.compact ? dp(4) : dp(8))
        .contentShape(Rectangle())
        .onHover { headerHovered = $0 }
        .modifier(SectionHeaderAccessibility(label: spokenLabel, collapsed: collapsed, actions: actions))
    }

    /// [botscaret] "4 ›" while folded, "⌄" while open: one chevron that turns, the count fading in beside it.
    /// On Mac, open section chevrons stay quiet at rest (`opacity: 0`) and fade in on hover (Sand progressive disclosure).
    /// `chevron`: `font` at semibold, made at that weight ([portal] one chained on would not move Mona Sans's axis).
    private func trailing(font: Font, chevron: Font) -> some View {
        let restOpacity: Double = (DeviceWord.isMac && !collapsed && !headerHovered) ? 0 : Self.softOpacity
        return HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
            if collapsed {
                Text("\(count)")
                    .font(font)
                    .monospacedDigit()
                    .fixedSize()   // [groups] the count keeps its width at the largest text sizes
                    .transition(.opacity)
            }
            Image(systemName: "chevron.right")
                .font(chevron)
                .imageScale(.small)
                .rotationEffect(.degrees(collapsed ? 0 : 90))
        }
        .foregroundStyle(Color.hqLabel3)
        .opacity(restOpacity)
        .animation(HQMotion.sandEase(HQMotion.micro, fades: true), value: headerHovered)
        .animation(HQMotion.sandEase(HQMotion.fade, fades: true), value: collapsed)
        .accessibilityHidden(true)
    }
}

/// One VoiceOver element for a section header: a button that folds it, with the hold menu's items as actions.
private struct SectionHeaderAccessibility: ViewModifier {
    var label: String
    var collapsed: Bool
    var actions: [BotSectionHeaderView.Action]

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(.isHeader)
            .accessibilityActions {
                ForEach(actions.indices, id: \.self) { index in
                    Button(actions[index].name, action: actions[index].run)
                }
            }
    }
}

/// Cold-load placeholder at the rows' own metrics: a 50 pt circle (a drawn head's shape) and two lines at 40 % and 78 %
/// width, in the one placeholder (`HQSkeleton`).
struct BotSkeletonRowView: View {
    var body: some View {
        // [ui-sizing 2026-11-09] The real row's gap and padding (12/10, Compact 10/6): at 14/14 the placeholders stood
        // 4-12 pt taller than the rows that replaced them, so the list jumped as it loaded.
        HStack(spacing: BotRowMetrics.gap) {
            HQSkeletonCircle(size: BotRowMetrics.face)
            GeometryReader { geo in
                VStack(alignment: .leading, spacing: dp(8)) {
                    HQSkeletonBar(width: geo.size.width * 0.4, height: dp(15))
                    HQSkeletonBar(width: geo.size.width * 0.78, height: dp(12))
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(height: BotRowMetrics.face)
        .padding(.vertical, BotRowMetrics.padV)
        .padding(.horizontal, BotRowMetrics.leading)
        .frame(minHeight: BotRowMetrics.minHeight)
        .hqSkeletonShine()   // [skeleton] the one light, in step with every other placeholder (was a pulse)
    }
}
