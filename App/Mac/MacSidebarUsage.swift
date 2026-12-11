// [sidebar-usage] Owner 2026-11-28: "make it so that usage bars can show up on the bottom" of the sidebar. What is
// left on each signed-in plan, at the sidebar's foot: a bar per allowance beside its name while the sidebar is open, a
// ring with percentage and plan name on the folded rail. The numbers are ⋯ › Usage & Limits' own
// (`UsageLimitsModel.blocks`, cut down by `SidebarUsage`).
//
// Event-driven updates — zero periodic background polling:
//   1. Piggybacks on `ModelCatalogCache.didStore` whenever any menu/sheet already fetched `model.options` (0 extra HTTP).
//   2. Refreshes once ~3 s after a chat turn completes (`LiveChatSession.turnCompleted`), throttled to 2 min.
//   3. Refreshes on app activation (`UIScene.didActivateNotification`) only if >= 5 min stale.
//   4. Refreshes on click (>= 1 min stale) or immediately from the popover's Refresh button.
//   5. Schedules one exact one-shot timer for the soonest upcoming window reset instead of a repeating timer.

import SwiftUI
import UIKit

#if targetEnvironment(macCatalyst)

/// The plans' numbers for the sidebar's foot: one store for the app, read by the sidebar.
@MainActor
final class SidebarUsageStore {
    static let shared = SidebarUsageStore()
    static let changed = Notification.Name("HQSidebarUsageChanged")
    static let shownKey = "HQMacSidebarUsage"
    static let shownChanged = Notification.Name("HQMacSidebarUsageShownChanged")

    typealias RefreshReason = SidebarUsageEngine.RefreshReason

    /// Held for the launch, as the sidebar's other switches are (`MacSidebar.botsInSidebar`). On unless turned off:
    /// with no plan that reports an allowance there is nothing to draw, so the block is not there either.
    private static var storedShown = UserDefaults.standard.object(forKey: shownKey) == nil || UserDefaults.standard.bool(forKey: shownKey)
    static var shown: Bool {
        get { storedShown }
        set {
            guard newValue != storedShown else { return }
            storedShown = newValue
            UserDefaults.standard.set(newValue, forKey: shownKey)
            NotificationCenter.default.post(name: shownChanged, object: nil)
            if newValue { shared.refresh(reason: .initial) }
        }
    }

    private weak var services: (any AppServices)?
    private let engine = SidebarUsageEngine()
    private let openClawSource = OpenClawPlanUsageSource()
    private var observers: [NSObjectProtocol] = []
    #if DEBUG
    private var demoOverride: (blocks: [UsageBlock], updatedAt: Date)?
    #endif

    var blocks: [UsageBlock] {
        #if DEBUG
        if let demoOverride { return demoOverride.blocks }
        #endif
        if services?.account?.isOpenClaw == true { return openClawSource.blocks }
        return engine.blocks
    }

    var updatedAt: Date? {
        #if DEBUG
        if let demoOverride { return demoOverride.updatedAt }
        #endif
        if services?.account?.isOpenClaw == true { return openClawSource.updatedAt }
        return engine.updatedAt
    }

    var isRefreshing: Bool {
        #if DEBUG
        if demoOverride != nil { return false }
        #endif
        if services?.account?.isOpenClaw == true { return openClawSource.isRefreshing }
        return engine.isRefreshing
    }

    var rows: (rows: [SidebarUsageRow], more: Int) { SidebarUsage.rows(blocks) }

    private init() {
        engine.isShown = { Self.shown }
        engine.isAppActive = { UIApplication.shared.applicationState == .active }
        engine.currentAccount = { [weak self] in self?.services?.account?.id }
        engine.cachedCatalog = { account, normalizedProfile in
            ModelCatalogCache.shared.latest(account: account, normalizedProfile: normalizedProfile)
        }
        engine.fetcher = { [weak self] in
            guard let api = (self?.services as? GatewaySettingsServices)?.settingsAPI else { return nil }
            return { profile in
                var scoped = api
                scoped.profile = profile
                return try await scoped.modelCatalog()
            }
        }
        engine.onChange = { [weak self] in self?.announce() }
        engine.onLog = { message in AppLog.note("mac", message) }
        openClawSource.onChange = { [weak self] in self?.announce() }
    }

    /// The sidebar is up: subscribe to catalog & turn events and load once. Zero repeating timer.
    func attach(_ services: any AppServices) {
        self.services = services
        if observers.isEmpty {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: ModelCatalogCache.didStore, object: nil, queue: .main) { [weak self] note in
                let acc = note.userInfo?["account"] as? String
                let prof = note.userInfo?["profile"] as? String
                let scope = note.userInfo?["scope"] as? String
                MainActor.assumeIsolated {
                    guard let self, let acc, let scope else { return }
                    let key = ModelCatalogCache.Key(account: acc, profile: prof ?? "", scope: scope)
                    guard let loaded = ModelCatalogCache.shared.cached(key) else { return }
                    self.engine.catalogStored(account: acc, profile: prof, loaded: loaded)
                }
            })
            observers.append(center.addObserver(forName: LiveChatSession.turnCompleted, object: nil, queue: .main) { [weak self] note in
                let acc = note.userInfo?["account"] as? String
                let prof = note.userInfo?["profile"] as? String
                MainActor.assumeIsolated { self?.engine.turnCompleted(account: acc, profile: prof) }
            })
        }
        refresh(reason: .initial)
    }

    /// Called by `MacSidebar` when window height hides or reveals the usage block.
    func setVisible(_ isVisible: Bool) {
        engine.setVisible(isVisible)
    }

    /// Called by `MacSidebar` when the selected bot changes so per-bot credentials show their own plans.
    func setProfile(_ profile: String?) {
        #if DEBUG
        if applyDemoIfNeeded() { return }
        #endif
        engine.setProfile(profile)
    }

    /// Asks the gateway only when the triggering event justifies a read and the last answer is stale enough.
    /// A failed read keeps what was shown.
    func refresh(reason: RefreshReason = .foreground) {
        guard Self.shown else { return }
        #if DEBUG
        if applyDemoIfNeeded() { return }
        #endif
        if services?.account?.isOpenClaw == true {
            if let client = (services as? AppModel)?.gateway {
                openClawSource.refresh(client: client, force: reason == .manual || reason == .initial)
            }
            return
        }
        engine.refresh(reason: reason)
    }

    #if DEBUG
    private func applyDemoIfNeeded() -> Bool {
        guard let demo = Self.demoBlocks() else {
            demoOverride = nil
            return false
        }
        if demo != demoOverride?.blocks {
            demoOverride = (demo, Date())
            announce()
        }
        return true
    }
    #endif

    private func announce() { NotificationCenter.default.post(name: Self.changed, object: nil) }

    #if DEBUG
    /// `-HQDemoUsage YES|low|pool|extremes` (pictures): exercises real gateway provider names, pools, 0%, and 100%.
    private static func demoBlocks() -> [UsageBlock]? {
        guard let kind = UserDefaults.standard.string(forKey: "HQDemoUsage"), kind != "NO" else { return nil }
        let now = Date()
        func gauge(_ id: String, _ title: String, _ left: Double, hours: Double) -> UsageGauge {
            let resets = now.addingTimeInterval(hours * 3600)
            return UsageGauge(id: id, title: title, left: left, reset: "resets \(UsageDates.until(resets, now: now))", resetsAt: resets)
        }
        if kind == "pool" {
            // Mirrors real gateway names ("ChatGPT or Codex Subscription" with 2 pooled logins + "Anthropic Account" at 100%).
            return [
                UsageBlock(id: "openai-codex.1", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: "Account 1", current: false,
                           gauges: [gauge("c1.0", "Session", 0.0, hours: 1.5), gauge("c1.1", "Weekly", 0.30, hours: 72)], notes: []),
                UsageBlock(id: "openai-codex.2", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: "Account 2", current: false,
                           gauges: [gauge("c2.0", "Session", 1.0, hours: 5.0), gauge("c2.1", "Weekly", 0.90, hours: 140)], notes: []),
                UsageBlock(id: "anthropic", provider: "anthropic", title: "Anthropic Account", account: nil, current: false,
                           gauges: [gauge("a.0", "Current session", 1.0, hours: 4.8), gauge("a.1", "Current week", 1.0, hours: 160)], notes: []),
            ]
        }
        if kind == "extremes" {
            // Stress test: 0% red + 100% full side by side with real long gateway provider names.
            return [
                UsageBlock(id: "openai-codex", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: nil, current: false,
                           gauges: [gauge("c.0", "Session", 0.0, hours: 1.5), gauge("c.1", "Weekly", 0.0, hours: 72)], notes: []),
                UsageBlock(id: "anthropic", provider: "anthropic", title: "Anthropic Account", account: nil, current: false,
                           gauges: [gauge("a.0", "Current session", 1.0, hours: 4.8), gauge("a.1", "Current week", 1.0, hours: 160)], notes: []),
            ]
        }
        let low = kind == "low"
        return [
            UsageBlock(id: "anthropic", provider: "anthropic", title: "Anthropic Account", account: nil, current: false,
                       gauges: [gauge("a.0", "Current session", low ? 0.07 : 0.62, hours: 2.2), gauge("a.1", "Current week", low ? 0.19 : 0.41, hours: 75)],
                       notes: []),
            UsageBlock(id: "openai-codex", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: nil, current: false,
                       gauges: [gauge("c.0", "Session", 0.88, hours: 3.5), gauge("c.1", "Weekly", 0.73, hours: 120)],
                       notes: []),
        ]
    }
    #endif
}

/// The block at the sidebar's foot.
final class MacSidebarUsage: UIView {
    /// A click on a plan: the sidebar opens the panel hung from `view`.
    var onOpen: ((UIView) -> Void)?
    private let stack = UIStackView()
    private var signature = ""
    private(set) var isEmpty = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        accessibilityIdentifier = "mac-sidebar.usage"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Draws `rows` for the open sidebar (bars) or the folded rail (rings). Nothing to draw: no height at all.
    func show(_ rows: [SidebarUsageRow], more: Int, folded: Bool) {
        let chrome = MacSidebar.chrome
        let next = "\(folded)|\(chrome)|\(Theme.isDesktop)|\(more)|" + rows.map { row in
            "\(row.id)|\(row.title)|\(row.accountCount)|\(row.note ?? "")|"
                + row.all.map { "\($0.title)\(Int($0.left * 1000))\($0.reset ?? "")" }.joined()
        }.joined(separator: "|")
        guard next != signature else {
            stack.arrangedSubviews.forEach { $0.setNeedsLayout() }   // the theme may have changed: the rings' ink again
            return
        }
        signature = next
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        isEmpty = rows.isEmpty
        isHidden = rows.isEmpty
        // [breathing-room] 10 between two plans (was 4): the plans ran together into one block of bars.
        stack.spacing = folded ? (6 * chrome).rounded() : (10 * chrome).rounded()
        stack.alignment = folded ? .center : .fill
        for row in rows {
            let plan: UIControl = folded ? UsageRing(row: row) : UsagePlan(row: row)
            plan.addAction(UIAction { [weak self, weak plan] _ in
                guard let self, let plan else { return }
                self.onOpen?(plan)
            }, for: .touchUpInside)
            stack.addArrangedSubview(plan)
        }
        if more > 0, !folded {
            let label = UILabel()
            label.text = "\(more) more"
            label.font = MacSidebar.font(MacSidebar.scheme.count)
            label.textColor = MacSidebar.quietInk
            let box = UIView()
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: MacSidebar.contentLeading),
                label.topAnchor.constraint(equalTo: box.topAnchor, constant: dp(2)),
                label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -dp(2)),
            ])
            stack.addArrangedSubview(box)
        }
    }

    /// The ink of a bar or a ring: quiet while there is plenty, orange under a quarter, red under a tenth (the page's
    /// own steps). The sidebar's own ink while fine, not the accent: nothing here asks to be looked at until it should.
    fileprivate static func ink(_ gauge: UsageGauge) -> UIColor {
        switch SidebarUsage.level(gauge) {
        case .fine: HQPalette.label.withAlphaComponent(0.56)
        case .warning: HQPalette.orange
        case .low: HQPalette.red
        }
    }

    fileprivate nonisolated static let track = UIColor { @Sendable traits in
        HQPalette.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.14 : 0.11)
    }
}

/// One provider in the open sidebar: its clean name (plus subtle pool count when 2+ logins), then a line per allowance.
private final class UsagePlan: UIControl {
    private var hovered = false

    init(row: SidebarUsageRow) {
        super.init(frame: .zero)
        let chrome = MacSidebar.chrome
        let type = MacSidebar.scheme
        let lines = UIStackView()
        lines.axis = .vertical
        lines.spacing = (5 * chrome).rounded()   // [breathing-room] was 3: the bars nearly touched
        lines.isUserInteractionEnabled = false
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        let pad = (5 * chrome).rounded()
        NSLayoutConstraint.activate([
            lines.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            lines.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad),
            lines.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MacSidebar.contentLeading),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MacSidebar.edgeInset),
        ])

        let title = UILabel()
        title.text = row.title
        title.font = MacSidebar.font(type.heading, weight: .semibold)
        title.textColor = HQPalette.label2
        title.lineBreakMode = .byTruncatingTail
        if row.accountCount > 1 {
            let count = UILabel()
            count.text = "\(row.accountCount) accounts"
            count.font = MacSidebar.font(type.count)
            count.textColor = MacSidebar.quietInk
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            let header = UIStackView(arrangedSubviews: [title, UIView(), count])
            header.axis = .horizontal
            header.alignment = .firstBaseline
            header.spacing = dp(6)
            lines.addArrangedSubview(header)
        } else {
            lines.addArrangedSubview(title)
        }
        lines.setCustomSpacing((6 * chrome).rounded(), after: lines.arrangedSubviews[0])   // [breathing-room] the name, then its bars

        // One column for the names, one for the figures, so the bars start and end together down the block.
        let nameFont = MacSidebar.font(type.count)
        let nameWidth = row.gauges.map { (SidebarUsage.shortTitle($0) as NSString).size(withAttributes: [.font: nameFont]).width }.max() ?? 0
        let figureFont = HQFont.monoDigit(ofSize: nameFont.pointSize, weight: .regular)
        let figureWidth = ("100%" as NSString).size(withAttributes: [.font: figureFont]).width
        for gauge in row.gauges {
            let name = UILabel()
            name.text = SidebarUsage.shortTitle(gauge)
            name.font = nameFont
            name.textColor = HQPalette.label.withAlphaComponent(0.68)
            name.lineBreakMode = .byClipping
            let bar = UsageBarView(left: gauge.left, ink: MacSidebarUsage.ink(gauge))
            let figure = UILabel()
            figure.text = SidebarUsage.figure(gauge)
            figure.font = figureFont
            figure.textAlignment = .right
            figure.lineBreakMode = .byClipping
            figure.textColor = SidebarUsage.level(gauge) == .fine ? HQPalette.label.withAlphaComponent(0.68) : MacSidebarUsage.ink(gauge)
            let line = UIStackView(arrangedSubviews: [name, bar, figure])
            line.axis = .horizontal
            line.alignment = .center
            line.spacing = (8 * chrome).rounded()
            NSLayoutConstraint.activate([
                name.widthAnchor.constraint(equalToConstant: min(ceil(nameWidth) + 2, (96 * chrome).rounded())),
                figure.widthAnchor.constraint(equalToConstant: ceil(figureWidth) + dp(2)),
                bar.heightAnchor.constraint(equalToConstant: UsageBarView.height),
            ])
            lines.addArrangedSubview(line)
        }
        if row.gauges.isEmpty, let note = row.note {
            let label = UILabel()
            label.text = note
            label.font = nameFont
            label.textColor = HQPalette.orange
            label.lineBreakMode = .byTruncatingTail
            lines.addArrangedSubview(label)
        }

        layer.cornerRadius = MacSelection.radius
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = SidebarUsage.spoken(row)
        accessibilityHint = "Shows every plan"
        accessibilityIdentifier = "mac-sidebar.usage." + row.id
        toolTip = SidebarUsage.tip(row)
        MacHover.drawsOwnHover(self)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool { didSet { recolor() } }

    @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        let next = recognizer.state == .began || recognizer.state == .changed
        guard next != hovered else { return }
        hovered = next
        recolor()
    }

    private func recolor() {
        layer.cornerRadius = MacSelection.radius
        backgroundColor = isHighlighted || hovered ? MacSidebar.rowHover : .clear
    }
}

/// One provider on the folded rail: a roomy circular progress ring with the percentage left inside (never clipped
/// or ellipsized, even at 100%) and the crisp provider name underneath.
private final class UsageRing: UIControl {
    private let ringHost = UIView()
    private let trackLayer = CAShapeLayer()
    private let ringLayer = CAShapeLayer()
    private let left: Double
    private let ink: UIColor
    private var hovered = false
    private let side: CGFloat

    init(row: SidebarUsageRow) {
        let chrome = MacSidebar.chrome
        // 38 pt outer ring with 2.5 pt stroke leaves 33 pt inner diameter — plenty of room for "100%" without clipping.
        side = (38 * chrome).rounded()
        left = row.tightest?.left ?? 0
        ink = row.tightest.map(MacSidebarUsage.ink) ?? HQPalette.orange
        super.init(frame: .zero)

        ringHost.isUserInteractionEnabled = false
        ringHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ringHost)

        let line = max(2.5, (2.5 * chrome).rounded())
        for shape in [trackLayer, ringLayer] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineWidth = line
            shape.lineCap = .round
            ringHost.layer.addSublayer(shape)
        }

        let value = UILabel()
        let text = row.ringText
        let valueSize: CGFloat = text.count >= 4 ? 9 : 10.5
        value.font = HQFont.monoDigit(ofSize: (valueSize * chrome).rounded(), weight: .semibold)
        let warn = row.tightest.map { SidebarUsage.level($0) != .fine } ?? true
        value.textColor = warn ? ink : HQPalette.label.withAlphaComponent(0.8)
        // [breathing-room] The % sign smaller than the figure (as the battery ring does), so "41%" doesn't fill the
        // ring's inside edge to edge.
        if text.hasSuffix("%"), let font = value.font {
            let figure = NSMutableAttributedString(string: text, attributes: [.font: font])
            let sign = HQFont.monoDigit(ofSize: (font.pointSize * 0.72).rounded(), weight: .semibold)
            figure.addAttribute(.font, value: sign, range: NSRange(location: (text as NSString).length - 1, length: 1))
            value.attributedText = figure
        } else {
            value.text = text
        }
        value.textAlignment = .center
        value.numberOfLines = 1
        // Never draw "10…" inside a gauge ring — fit cleanly to inner chord width.
        value.lineBreakMode = .byClipping
        value.adjustsFontSizeToFitWidth = true
        value.minimumScaleFactor = 0.6
        value.isUserInteractionEnabled = false
        value.translatesAutoresizingMaskIntoConstraints = false
        ringHost.addSubview(value)

        let caption = UILabel()
        caption.text = row.title
        caption.font = MacSidebar.font(10.5, weight: .medium)
        caption.textColor = HQPalette.label2
        caption.textAlignment = .center
        caption.numberOfLines = 1
        caption.adjustsFontSizeToFitWidth = true
        caption.minimumScaleFactor = 0.72
        caption.lineBreakMode = .byTruncatingTail
        caption.isUserInteractionEnabled = false
        caption.translatesAutoresizingMaskIntoConstraints = false
        addSubview(caption)

        let railInner = (MacSidebar.compactRailWidth - 2 * MacSidebar.contentInset).rounded()
        let boxWidth = min(railInner, max(side + dp(18), railInner))
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: boxWidth),
            ringHost.topAnchor.constraint(equalTo: topAnchor, constant: dp(4)),
            ringHost.centerXAnchor.constraint(equalTo: centerXAnchor),
            ringHost.widthAnchor.constraint(equalToConstant: side),
            ringHost.heightAnchor.constraint(equalToConstant: side),
            value.centerXAnchor.constraint(equalTo: ringHost.centerXAnchor),
            value.centerYAnchor.constraint(equalTo: ringHost.centerYAnchor),
            value.widthAnchor.constraint(lessThanOrEqualTo: ringHost.widthAnchor, constant: -(line * 2) - (8 * chrome).rounded()),   // [breathing-room] 4 pt clear of the ring's inside
            caption.topAnchor.constraint(equalTo: ringHost.bottomAnchor, constant: dp(4)),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(2)),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(2)),
            caption.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(4)),
        ])

        layer.cornerRadius = MacSelection.radius
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = SidebarUsage.spoken(row)
        accessibilityHint = "Shows every plan"
        accessibilityIdentifier = "mac-sidebar.usage." + row.id
        toolTip = SidebarUsage.tip(row)
        MacHover.drawsOwnHover(self)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (ring: UsageRing, _) in ring.colour() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let line = trackLayer.lineWidth
        let radius = (side - line) / 2
        let centre = CGPoint(x: ringHost.bounds.midX, y: ringHost.bounds.midY)
        // From twelve o'clock, clockwise: what is left of the allowance.
        let whole = UIBezierPath(arcCenter: centre, radius: radius, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true)
        trackLayer.path = whole.cgPath
        ringLayer.path = whole.cgPath
        ringLayer.strokeEnd = left <= 0 ? 0 : max(0.02, left)
        colour()
    }

    private func colour() {
        trackLayer.strokeColor = MacSidebarUsage.track.resolvedColor(with: traitCollection).cgColor
        ringLayer.strokeColor = ink.resolvedColor(with: traitCollection).cgColor
    }

    override var isHighlighted: Bool { didSet { recolor() } }

    @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        let next = recognizer.state == .began || recognizer.state == .changed
        guard next != hovered else { return }
        hovered = next
        recolor()
    }

    private func recolor() {
        layer.cornerRadius = MacSelection.radius
        backgroundColor = isHighlighted || hovered ? MacSidebar.rowHover : .clear
    }
}

/// A thin bar of what is left, from the leading edge.
private final class UsageBarView: UIView {
    static var height: CGFloat { max(3, (4 * MacSidebar.chrome).rounded()) }
    private let fill = UIView()
    private let left: Double

    init(left: Double, ink: UIColor) {
        self.left = max(0, min(1, left))
        super.init(frame: .zero)
        backgroundColor = MacSidebarUsage.track
        fill.backgroundColor = ink
        addSubview(fill)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        fill.layer.cornerRadius = bounds.height / 2
        // Something left always shows as at least a dot; nothing left shows nothing.
        let width = left <= 0 ? 0 : max(bounds.height, bounds.width * left)
        fill.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
    }
}

// MARK: - Every plan in full (the panel a click opens)

@MainActor
enum SidebarUsagePanel {
    /// The panel hung from `source`: every plan and allowance with its reset time, and the way on to the open chat's
    /// Usage & Limits page when a chat is on show.
    static func present(from source: UIView, in host: UIViewController, openPage: (() -> Void)?) {
        let store = SidebarUsageStore.shared
        store.refresh(reason: .click)
        let page = UIHostingController(rootView: SidebarUsagePanelView(openPage: openPage.map { open in
            { [weak host] in host?.dismiss(animated: true) { open() } }
        }))
        page.modalPresentationStyle = .popover
        page.preferredContentSize = CGSize(width: SidebarUsagePanelView.width, height: SidebarUsagePanelView.height(button: openPage != nil))
        page.view.backgroundColor = .clear
        if let popover = page.popoverPresentationController {
            popover.sourceView = source
            popover.sourceRect = source.bounds
            popover.permittedArrowDirections = [.left, .down]
        }
        host.present(page, animated: true)
    }
}

private struct SidebarUsagePanelView: View {
    var openPage: (() -> Void)?
    @State private var blocks = SidebarUsageStore.shared.blocks
    @State private var updated = SidebarUsageStore.shared.updatedAt
    @State private var refreshing = SidebarUsageStore.shared.isRefreshing
    @State private var now = Date()

    /// False only to measure: the panel is as tall as what it lists, and a scroll view has no height of its own.
    var scrolls = true

    static let width: CGFloat = MacIdiom.pt(420)

    /// The panel's own height for what the store holds now (a guessed one left a strip of empty glass under the
    /// button), up to a cap past which it scrolls.
    static func height(button: Bool) -> CGFloat {
        let probe = UIHostingController(rootView: SidebarUsagePanelView(openPage: button ? {} : nil, scrolls: false))
        let fit = probe.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return min(560, max(80, fit.height.rounded(.up)))
    }

    var body: some View {
        Group {
            if scrolls { ScrollView { sheet } } else { sheet }
        }
        .onReceive(NotificationCenter.default.publisher(for: SidebarUsageStore.changed)) { _ in
            blocks = SidebarUsageStore.shared.blocks
            updated = SidebarUsageStore.shared.updatedAt
            refreshing = SidebarUsageStore.shared.isRefreshing
            now = Date()
        }
        .task {
            // Local-only countdown tick while the popover is open — stops immediately on dismiss.
            guard scrolls else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { now = Date() }
            }
        }
        .accessibilityIdentifier("mac-sidebar.usage.panel")
    }

    private var sheet: some View {
            VStack(alignment: .leading, spacing: dp(20)) {
                HStack(alignment: .center, spacing: dp(8)) {
                    Text("Plan Usage").font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                    Spacer()
                    if let line = UsageLimitsModel.freshness(updated, now: now, offline: false) {
                        Text(line).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    }
                    Button {
                        SidebarUsageStore.shared.refresh(reason: .manual)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(Font.hq(.footnote, weight: .medium))
                            .foregroundStyle(Color.hqLabel2)
                            .opacity(refreshing ? 0.45 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(refreshing)
                    .help("Refresh Plan Usage")
                    .accessibilityLabel("Refresh Plan Usage")
                    .accessibilityIdentifier("mac-sidebar.usage.refresh")
                }
                if blocks.isEmpty {
                    Text("No signed-in plan reports an allowance yet.")
                        .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
                ForEach(blocks) { block in
                    let providerName = SidebarUsage.providerName(slug: block.provider, fallback: block.title)
                    let heading = [providerName, block.account].compactMap { $0 }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    VStack(alignment: .leading, spacing: dp(10)) {
                        Text(heading)
                            .font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                        ForEach(block.gauges) { gauge in
                            let label = SidebarUsage.shortTitle(gauge)
                            VStack(alignment: .leading, spacing: dp(2)) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(label).foregroundStyle(Color.hqLabel).lineLimit(1)
                                    Spacer(minLength: 12)
                                    // One line: "7% left · resets in 2h 12m" broke after "in" at the panel's width.
                                    Text(gauge.detail).foregroundStyle(Color.hqLabel2).monospacedDigit()
                                        .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                                }
                                .font(Font.hq(.footnote))
                                UsageBar(left: gauge.left, elapsed: gauge.elapsed, height: dp(6))
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(label), \(gauge.detail)")
                        }
                        ForEach(block.notes, id: \.self) { note in
                            Text(note).font(Font.hq(.footnote)).foregroundStyle(Color.hqOrange)
                        }
                    }
                }
                if let openPage {
                    Button("Open Usage & Limits…", action: openPage)
                        .font(Font.hq(.subheadline))
                        .accessibilityIdentifier("mac-sidebar.usage.open-page")
                }
            }
            .padding(dp(20))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#endif
