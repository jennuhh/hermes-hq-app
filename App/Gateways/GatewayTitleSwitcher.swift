// The Bots and Sessions titles switch gateways (spec 1x-settings §4.6; owner: "A + unread dots"): with two or more
// saved gateways the title gets the system's title menu (gateways with "In Use" / "Signed Out" / "N New", then Add
// Gateway… and Manage Gateways…) and the subtitle names the gateway in use, after a news dot when another gateway has
// news. One saved gateway: the plain title, as before. The menu hangs on the subtitle under the inline large title — no
// custom title view, no extra height. No `titleMenuProvider` and no compact `subtitleView`: with either, iOS draws a
// centred title on scroll with its own menu chevron beside the subtitle's (owner, build 284: "MORE ⌄ / Mac Studio ⌄"
// moved to the centre, "two down arrows… confusing"); without them the title scrolls away as it does with one gateway.

import UIKit

@MainActor final class GatewayTitleSwitcher {
    weak var host: UIViewController?
    let services: any AppServices
    let settings: any SettingsServices
    let baseTitle: String
    /// Called when the switcher turns off (one gateway left): the host shows its own subtitle again.
    var onDeactivate: (() -> Void)?
    private(set) var isActive = false
    private var token: UUID?
    /// [backdrop-ink] The bar's ink changed (the app's picture, its Dim, the mode): the line is drawn again.
    private var inkWatch: NSObjectProtocol?
    /// [all-gateways] Updates the subtitle and menu when All Gateways Together is toggled.
    private var allGatewaysWatch: NSObjectProtocol?

    init(host: UIViewController, services: any AppServices, settings: any SettingsServices, baseTitle: String) {
        self.host = host
        self.services = services
        self.settings = settings
        self.baseTitle = baseTitle
        token = settings.gateways.observe { [weak self] in self?.refresh() }
        inkWatch = NotificationCenter.default.addObserver(forName: BackdropBarInk.didChange, object: host.navigationItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        allGatewaysWatch = NotificationCenter.default.addObserver(forName: AllGatewaysMode.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        refresh()
    }

    isolated deinit {
        if let token { settings.gateways.stopObserving(token) }
        inkWatch.map(NotificationCenter.default.removeObserver)
        allGatewaysWatch.map(NotificationCenter.default.removeObserver)
    }

    var gateways: any GatewayAccounts { settings.gateways }

    func refresh() {
        guard let item = host?.navigationItem else { return }
        let active = gateways.accounts.count > 1
        if active {
            isActive = true
            apply()
        } else if isActive {
            isActive = false
            item.titleMenuProvider = nil
            item.subtitleView = nil
            item.largeSubtitleView = nil
            item.attributedSubtitle = nil
            item.subtitle = nil
            subtitleButtons = []
            onDeactivate?()
        }
    }

    /// The subtitle as a button that opens the gateway menu: iOS 26 shows no title menu with an inline large title
    /// (spec §4.6 UNKNOWN 1, checked on the simulator), so the fallback the spec names carries the chevron.
    private var subtitleButtons: [UIButton] = []
    private var lastShown: [String] = []
    /// The gateway a running switch is going to (its landing is announced).
    private var announcedSwitch: String?

    /// The link problem's words, as the Bots list words them.
    private var linkWords: String? { OutageClock.shared.words(services.connection) }   // [offline] one reading for every header

    private func isAllGatewaysActive(in rows: [GatewayAccountRow]) -> Bool {
        let accounts = rows.map(\.account)
        let current = rows.first(where: \.isCurrent)?.account ?? services.account
        return AllGatewaysMode.effective(accounts: accounts, activeAccount: current)
    }

    private func allGatewaysLabel(in rows: [GatewayAccountRow]) -> String {
        rows.contains(where: { $0.account.isOpenClaw }) ? "All Hermes Gateways" : "All Gateways"
    }

    /// "Switching to X…", "Offline · All Gateways", "All Gateways", "Offline · X", "X"; a news dot first when another gateway has news.
    var subtitleText: String {
        let rows = gateways.accounts
        if let switching = gateways.switchingTo, let row = rows.first(where: { $0.id == switching }) {
            return "Switching to \(row.title)…"
        }
        let title = isAllGatewaysActive(in: rows)
            ? allGatewaysLabel(in: rows)
            : (rows.first(where: \.isCurrent)?.title ?? "")
        return [linkWords, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func apply() {
        guard isActive, let item = host?.navigationItem else { return }
        let text = subtitleText
        let news = gateways.otherNews > 0 && gateways.switchingTo == nil
        var title = AttributedString()
        if news {
            var dot = AttributedString("● ")
            dot.foregroundColor = HQPalette.tint
            dot.font = HQFont.system(ofSize: 9, weight: .bold) // a11y-font-ok: a decorative dot, hidden from VoiceOver
            dot.baselineOffset = 1.5
            title += dot
        }
        var words = AttributedString(text)
        // [backdrop-ink] Straight on the app's picture: the ink that reads on it (the second label otherwise).
        let ink = BackdropBarInk.ink(of: item)?.label2 ?? HQPalette.label2
        words.foregroundColor = ink
        words.font = HQFont.preferred(.footnote)
        title += words
        // [botslist] One spoken line (parity §2 L128). The page's name is left out: the large title beside this button is
        // its own VoiceOver element on iOS (a header reading "Bots"), so "Bots" would be read twice.
        let switching = gateways.switchingTo.flatMap { id in gateways.accounts.first { $0.id == id }?.title }
        let spoken = GatewayNews.switcherLabel(page: nil, gateway: rowsCurrentTitle, switchingTo: switching, link: linkWords,
                                               otherNews: gateways.otherNews)
        // The inline large title draws `largeSubtitleView` (the only one: see the header).
        if subtitleButtons.isEmpty { subtitleButtons = [makeSubtitleButton()] }
        for button in subtitleButtons {
            var config = button.configuration ?? .plain()
            config.attributedTitle = title
            config.baseForegroundColor = ink   // the chevron
            button.configuration = config
            button.accessibilityLabel = spoken
            button.accessibilityHint = "Shows your gateways."
            // While a switch runs the menu is not offered (`gateway-title.tsx:73-75`).
            button.isUserInteractionEnabled = switching == nil
            button.accessibilityTraits = switching == nil ? [.button] : [.button, .notEnabled]
            button.sizeToFit()
        }
        // The switch landed: say where we are now (once, from the page on screen).
        if let was = announcedSwitch, switching == nil {
            announcedSwitch = nil
            if was == rowsCurrentTitle, host?.viewIfLoaded?.window != nil { HQAnnounce.say("Now on \(was)") }
        } else if let switching {
            announcedSwitch = switching
        }
        if item.largeSubtitleView !== subtitleButtons[0] { item.largeSubtitleView = subtitleButtons[0] }
        item.titleMenuProvider = nil
        item.subtitleView = nil
        host?.navigationController?.navigationBar.setNeedsLayout()
        // What the menu shows per row (news, signed out, name, all-gateways mode): an open menu follows changes.
        let shown = ["all:\(AllGatewaysMode.isOn)"] + gateways.accounts.map { "\($0.id)|\($0.title)|\($0.news)|\($0.hasSession)|\($0.isCurrent)" }
        if shown != lastShown { lastShown = shown; updateOpenMenus() }
    }

    private func makeSubtitleButton() -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: dp(2), leading: 0, bottom: dp(2), trailing: 0)
        let chevronConfig: UIImage.SymbolConfiguration = DeviceWord.isMac
            ? MacGlyph.accessory(weight: .semibold)
            : UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small).applying(UIImage.SymbolConfiguration(weight: .semibold))
        config.image = UIImage(systemName: "chevron.down", withConfiguration: chevronConfig)
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.baseForegroundColor = HQPalette.label2
        // [mac-audit] Owner 2026-11-02: one line, cut at the end; a long computer name ("alex’s Mac Studio") wrapped
        // onto two clipped lines under the title.
        config.titleLineBreakMode = .byTruncatingTail
        let button = TallTouchButton(configuration: config).hqPad()
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(title: "Gateways", children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self.map { $0.menu([]).children } ?? [])
        }])
        button.accessibilityIdentifier = "gateway-switcher"
        button.contentHorizontalAlignment = .leading
        button.registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (btn: UIButton, _) in
            btn.setNeedsUpdateConfiguration()
        }
        return button
    }

    private var rowsCurrentTitle: String {
        let rows = gateways.accounts
        if isAllGatewaysActive(in: rows) { return allGatewaysLabel(in: rows) }
        return rows.first(where: \.isCurrent)?.title ?? ""
    }

    // MARK: The menu (`S/gateway-title.tsx:23-36`)

    func menu(_ suggested: [UIMenuElement]) -> UIMenu {
        Haptics.play(.selection)
        gateways.checkSoon()
        return menuContent()
    }

    /// Counts that land while the menu is open update it in place (`S/gateway-title.tsx:61` patches subtitles live).
    private func updateOpenMenus() {
        for button in subtitleButtons {
            button.contextMenuInteraction?.updateVisibleMenu { [weak self] current in
                guard let self else { return current }
                return current.replacingChildren(self.menuContent().children)
            }
        }
    }

    /// One item per saved gateway, the one in use checked (unless All Gateways Together is on); picking another switches to it.
    func gatewayItems() -> [UIAction] {
        let rows = gateways.accounts
        let allOn = isAllGatewaysActive(in: rows)
        return rows.map { row -> UIAction in
            let status: String? = row.isCurrent ? nil : !row.hasSession ? "Signed Out"
                : row.unreachable ? SettingsHub.cantReach : GatewayNews.newsLabel(row.news)
            // [mac-audit] Two gateways with one name also include their address inline so every row stays one line.
            let twin = rows.contains { $0.id != row.id && $0.title == row.title }
            let base = twin ? "\(row.title) (\(GatewayNaming.host(row.account.baseURL, port: true)))" : row.title
            let engineTag = row.account.isOpenClaw ? GatewayEngine.openclaw.displayName : ""
            let tail = [engineTag, status ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            let title = tail.isEmpty ? base : "\(base) · \(tail)"
            // [botslist] While a switch runs no other gateway can be picked (`gateway-title.tsx:73-75`).
            // Hosted by Nous: a cloud beside its name; OpenClaw: a distinct symbol beside its name.
            let rowImage: UIImage? = if CloudGatewayFlow.isCloud(row.account.baseURL) {
                UIImage(systemName: "cloud")
            } else if row.account.isOpenClaw {
                UIImage(systemName: "bolt.horizontal.circle")
            } else {
                nil
            }
            let action = UIAction(title: title,
                                  image: rowImage,
                                  attributes: gateways.switchingTo == nil ? [] : .disabled,
                                  state: (!allOn && row.isCurrent) ? .on : .off) { [weak self] _ in
                self?.pickGateway(row)
            }
            action.accessibilityIdentifier = "gateway-menu-\(row.title)"
            return action
        }
    }

    private func allGatewaysItem() -> UIAction? {
        let rows = gateways.accounts
        guard AllGatewaysMode.canEnable(accounts: rows.map(\.account)) else { return nil }
        let active = isAllGatewaysActive(in: rows)
        let action = UIAction(title: allGatewaysLabel(in: rows),
                              image: UIImage(systemName: "square.stack.3d.up"),
                              attributes: gateways.switchingTo == nil ? [] : .disabled,
                              state: active ? .on : .off) { [weak self] _ in
            guard let self else { return }
            Haptics.play(.selection)
            AllGatewaysMode.isOn = true
            // If currently on an OpenClaw gateway, switch back to the first signed-in Hermes gateway so the unified view opens.
            if self.services.account?.isOpenClaw == true,
               let target = self.gateways.accounts.first(where: { !$0.account.isOpenClaw && $0.hasSession })
                   ?? self.gateways.accounts.first(where: { !$0.account.isOpenClaw }) {
                GatewaySwitchGuard.confirm(switchingTo: target.title, from: self.host) { [weak self] in
                    self?.switchNow(target)
                }
            }
        }
        action.accessibilityIdentifier = "gateway-all"
        return action
    }

    private func menuContent() -> UIMenu {
        let gatewayItems = [allGatewaysItem()].compactMap { $0 } + gatewayItems()
        let add = UIAction(title: "Add Gateway…", image: UIImage(systemName: "plus")) { [weak self] _ in
            guard let self else { return }
            GatewaySwitchGuard.confirm(switchingTo: nil, from: self.host) { [weak self] in
                guard let self else { return }
                AddGatewayFlow.present(from: self.host, services: self.services)
            }
        }
        let cloud = UIAction(title: CloudCopy.menuTitle, image: UIImage(systemName: "cloud")) { [weak self] _ in
            guard let self else { return }
            GatewaySwitchGuard.confirm(switchingTo: nil, from: self.host) { [weak self] in
                guard let self else { return }
                CloudGatewayFlow.present(from: self.host, services: self.services)
            }
        }
        cloud.accessibilityIdentifier = "gateway-menu-cloud"
        // In use and hosted by Nous: its own agent page, one tap from the title.
        var manageCloud: UIAction?
        var openDesktop: UIAction?
        if let current = gateways.accounts.first(where: \.isCurrent), CloudGatewayFlow.isCloud(current.account.baseURL) {
            // The agent's own page on Hermes Cloud (Start, Stop, Restart, Update, its size): Manage Gateways… below
            // already opens the Gateways page, so the two items no longer lead to the same place.
            let url = current.account.baseURL
            let action = UIAction(title: CloudCopy.manageAgent, image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                guard let self, let host = self.host else { return }
                CloudGatewayFlow.present(from: host, services: self.services, agent: url)
            }
            action.accessibilityIdentifier = "gateway-menu-cloud-manage"
            manageCloud = action
            // [cloud-desktop] The agent's own Hermes Desktop (Hermes 0.23's Webapp), inside the app.
            let desktop = UIAction(title: CloudDesktopWeb.menuTitle, image: UIImage(systemName: "macwindow")) { [weak self] _ in
                guard let self else { return }
                CloudDesktopWeb.present(gateway: url, name: current.title, from: self.host)
            }
            desktop.accessibilityIdentifier = "gateway-menu-cloud-desktop"
            openDesktop = desktop
        }
        let manage = UIAction(title: "Manage Gateways…", image: UIImage(systemName: "gearshape")) { [weak self] _ in
            guard let self, let host = self.host else { return }
            SettingsScreens.presentGateways(from: host, services: self.services)
        }
        return UIMenu(title: "Gateways", children: [
            UIMenu(options: .displayInline, children: gatewayItems),
            UIMenu(options: .displayInline, children: [openDesktop, manageCloud, add, cloud, manage].compactMap { $0 }),
        ])
    }

    private func pickGateway(_ row: GatewayAccountRow) {
        if row.isCurrent {
            if !row.account.isOpenClaw, AllGatewaysMode.isOn {
                Haptics.play(.selection)
                AllGatewaysMode.isOn = false
            }
            return
        }
        GatewaySwitchGuard.confirm(switchingTo: row.title, from: host) { [weak self] in
            if !row.account.isOpenClaw, AllGatewaysMode.isOn { AllGatewaysMode.isOn = false }
            self?.switchNow(row)
        }
    }

    private func switchTo(_ row: GatewayAccountRow) {
        guard !row.isCurrent else { return }
        GatewaySwitchGuard.confirm(switchingTo: row.title, from: host) { [weak self] in self?.switchNow(row) }
    }

    private func switchNow(_ row: GatewayAccountRow) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.gateways.switchTo(row.id)
            } catch GatewaySwitchError.needsSignIn(let account) {
                AddGatewayFlow.present(from: self.host, services: self.services, prefill: account)
            } catch let error as AccountStorageError {      // [offline] §3.4: the storage sentence, in the same alert
                FailureAlert.present(title: "Couldn’t Switch to \(row.title)", reason: StartupProblems.storage,
                                     detail: "\(error)", from: self.host, whole: true) { [weak self] in self?.switchTo(row) }
            } catch {
                FailureAlert.present(title: "Couldn’t Switch to \(row.title)",
                                     reason: GatewaySwitchError.reason(switchingTo: row.title),
                                     detail: "\(error)", from: self.host) { [weak self] in self?.switchTo(row) }
            }
        }
    }
}

/// The footnote-size gateway subtitle is about 20 pt tall: its touch area reaches 44 pt while it draws, and lays out,
/// at its own size. The extra height goes above the text, over the large title (which takes no taps), because the bar
/// ends a few points under the subtitle and a touch below it would land on the list. The bar's own views around the
/// subtitle are exactly its size, so `TallTouchNavigationBar` hands it the touches above it.
final class TallTouchButton: UIButton {
    nonisolated static let minimumTouchHeight: CGFloat = MacIdiom.pt(44)
    /// The buttons on screen, for the bar to find.
    fileprivate static let live = NSHashTable<TallTouchButton>.weakObjects()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { Self.live.remove(self) } else { Self.live.add(self) }
    }

    /// `bounds` grown upward to at least `minimumTouchHeight`, bottom edge kept; the width stays the text's.
    nonisolated static func touchRect(_ bounds: CGRect) -> CGRect {
        let height = max(bounds.height, minimumTouchHeight)
        return CGRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return super.point(inside: point, with: event) }
        return Self.touchRect(bounds).contains(point)
    }
}

/// The tabs' navigation bar: a touch on the large title just above a `TallTouchButton` goes to the button (its own
/// `point(inside:)` can't reach past the bar's wrappers, which are exactly its size). Touches on the bar's buttons are
/// left as they are.
final class TallTouchNavigationBar: UINavigationBar {
    #if targetEnvironment(macCatalyst)
    override func layoutSubviews() {
        super.layoutSubviews()
        // [mac-glass] Align list-pane inline titles onto `MacCanvas.leading` (16 pt, matching `ListGutter.side`)
        // across macOS versions so titles and rows share one crisp vertical rail while keeping trailing bar items anchored.
        guard let content = contentContainerView() else { return }
        guard topItem?.largeTitleDisplayMode == .inline,
              topItem?.leftBarButtonItems?.isEmpty ?? true,
              let naturalLeading = inlineTitleLeading(in: content) else {
            if content.frame != bounds { content.frame = bounds }
            return
        }
        let delta = MacGlassShell.canvasTitleLeading - naturalLeading
        let shift = bounds.width > 120 ? max(-8, min(delta, 20)) : 0
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let want = CGRect(x: rtl ? 0 : shift, y: 0, width: bounds.width - shift, height: bounds.height)
        if content.frame != want { content.frame = want }
    }

    /// Direct full-height content subview of the bar (excludes the background, which extends above `y = 0`, and zero-sized helper views).
    private func contentContainerView() -> UIView? {
        subviews.first { view in
            abs(view.frame.minY) < 0.5 && abs(view.frame.height - bounds.height) < 0.5 && view.frame.width > 0
        }
    }

    /// Natural leading distance from `container`'s edge to the inline title or gateway subtitle (invariant to `container.frame.minX`).
    private func inlineTitleLeading(in container: UIView) -> CGFloat? {
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func leadingEdge(of view: UIView) -> CGFloat {
            let rect = view.convert(view.bounds, to: container)
            return rtl ? container.bounds.width - rect.maxX : rect.minX
        }
        if let sub = topItem?.largeSubtitleView, sub.isDescendant(of: container), sub.bounds.width > 0 {
            return leadingEdge(of: sub)
        }
        if let title = topItem?.title, !title.isEmpty, let label = Self.findLabel(named: title, in: container), label.bounds.width > 0 {
            return leadingEdge(of: label)
        }
        return nil
    }

    private static func findLabel(named title: String, in root: UIView) -> UILabel? {
        if let label = root as? UILabel, label.text == title, !label.isHidden, label.alpha > 0.01 { return label }
        for sub in root.subviews {
            if let hit = findLabel(named: title, in: sub) { return hit }
        }
        return nil
    }
    #endif

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if let hit, sequence(first: hit, next: \.superview).contains(where: Self.takesTouches) { return hit }
        for button in TallTouchButton.live.allObjects where button.isDescendant(of: self) && Self.isShowing(button, in: self) {
            let local = convert(point, to: button)
            if button.point(inside: local, with: event) { return button }
        }
        return hit
    }

    /// A control with something to do: the bar's buttons. The large title is a control too, with no actions (no title
    /// menu here), so a touch on it can go to the subtitle.
    private static func takesTouches(_ view: UIView) -> Bool {
        guard let control = view as? UIControl else { return false }
        return control.allControlEvents.rawValue != 0 || !control.allTargets.isEmpty || !control.interactions.isEmpty
    }

    /// Visible and taking touches all the way up to the bar (the large title hides its subtitle on scroll).
    private static func isShowing(_ button: UIView, in bar: UIView) -> Bool {
        guard button.isUserInteractionEnabled else { return false }
        for view in sequence(first: button, next: \.superview) {
            if view === bar { return true }
            if view.isHidden || view.alpha < 0.01 { return false }
        }
        return false
    }
}
