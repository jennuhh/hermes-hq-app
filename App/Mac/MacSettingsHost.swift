import Observation
import SwiftUI
import UIKit

/// [mac-settings-in-window] Grouped navigation sections for in-window Mac Settings, mirroring iOS's exact Settings
/// root hierarchy (`Gateway`, `App`, `Hermes`, `Accounts & Keys`, plus Mac-only `Bots & Channels` dissolved from More,
/// and `Backup & About`). Kept platform-neutral so unit tests run directly on the iOS simulator test host too.
enum MacSettingsGroup: String, CaseIterable, Identifiable {
    case app, hermes, accounts, channels, system
    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: "App"
        case .hermes: "Hermes"
        case .accounts: "Accounts & Keys"
        case .channels: "Bots & Channels"
        case .system: "Backup & About"
        }
    }
}

enum MacSettingsSection: Hashable, Identifiable {
    case gateway
    // App
    case appearance
    case chat
    case notifications
    case sounds
    case deviceAccess
    case proactivity
    // Hermes (ConfigCatalog.sections + Capabilities right above Advanced, matching iOS root order)
    case config(String)
    case capabilities
    // Accounts & Keys
    case passwords
    case shopping
    case providers
    case keys
    case billing
    // Bots & Channels (Mac-only setup pages dissolved from More)
    case more(String)
    // Backup & About
    case backup
    case about

    var id: String { storageKey }

    var storageKey: String {
        switch self {
        case .gateway: "gateway"
        case .appearance: "appearance"
        case .chat: "chat"
        case .notifications: "notifications"
        case .sounds: "sounds"
        case .deviceAccess: "device-access"
        case .proactivity: "proactivity-beta"
        case .config(let id): "config:\(id)"
        case .capabilities: "capabilities"
        case .passwords: "vault"
        case .shopping: "shopping"
        case .providers: "providers"
        case .keys: "keys"
        case .billing: "billing"
        case .more(let id): "more:\(id)"
        case .backup: "backup-reset"
        case .about: "about"
        }
    }

    init?(storageKey: String) {
        if storageKey.hasPrefix("config:") {
            let id = String(storageKey.dropFirst("config:".count))
            guard ConfigCatalog.section(id) != nil else { return nil }
            self = .config(id)
            return
        }
        if storageKey.hasPrefix("more:") {
            self = .more(String(storageKey.dropFirst("more:".count)))
            return
        }
        switch storageKey {
        case "gateway": self = .gateway
        case "appearance": self = .appearance
        case "chat": self = .chat
        case "notifications": self = .notifications
        case "sounds": self = .sounds
        case "device-access": self = .deviceAccess
        case "proactivity-beta": self = .proactivity
        case "capabilities": self = .capabilities
        case "vault": self = .passwords
        case "shopping": self = .shopping
        case "providers": self = .providers
        case "keys": self = .keys
        case "billing": self = .billing
        case "backup-reset": self = .backup
        case "about": self = .about
        default: return nil
        }
    }

    var group: MacSettingsGroup? {
        switch self {
        case .gateway: nil
        case .appearance, .chat, .notifications, .sounds, .deviceAccess, .proactivity: .app
        case .config, .capabilities: .hermes
        case .passwords, .shopping, .providers, .keys, .billing: .accounts
        case .more: .channels
        case .backup, .about: .system
        }
    }

    func title(services: any AppServices, moreRows: [MoreRow] = []) -> String {
        switch self {
        case .gateway: "Gateway"
        case .appearance: AppearancePage.title
        case .chat: ChatSettingsPage.title
        case .notifications: "Notifications"
        case .sounds: SoundsHapticsPage.title
        case .deviceAccess: "Device Access"
        case .proactivity: "Proactivity"
        case .config(let id):
            ConfigCatalog.section(id).map { ConfigScreens.displayTitle(for: $0, services: services) } ?? id.capitalized
        case .capabilities: "Capabilities"
        case .passwords: "Passwords"
        case .shopping: "Shopping & Payments"
        case .providers: "Providers"
        case .keys: "Keys"
        case .billing: "Billing"
        case .more(let id): moreRows.first { $0.id == id }?.title ?? id.capitalized
        case .backup: BackupResetPage.title
        case .about: "About"
        }
    }

    func symbol(moreRows: [MoreRow] = []) -> String {
        switch self {
        case .gateway: "desktopcomputer"
        case .appearance: "paintbrush"
        case .chat: "bubble.left.and.bubble.right"
        case .notifications: "bell.badge"
        case .sounds: "speaker.wave.2"
        case .deviceAccess: "hand.raised"
        case .proactivity: ProactivityBeta.symbol
        case .config(let id): ConfigCatalog.section(id)?.symbol ?? "gearshape"
        case .capabilities: "square.grid.2x2"
        case .passwords: "person.badge.key"
        case .shopping: "bag"
        case .providers: "bolt"
        case .keys: "key"
        case .billing: "creditcard"
        case .more(let id): moreRows.first { $0.id == id }?.symbol.map(PagesTabs.outlineSymbol) ?? "square.grid.2x2"
        case .backup: "arrow.up.arrow.down.circle"
        case .about: "info.circle"
        }
    }

    /// Maps legacy `SettingsCategory` jumps (e.g. from Open Quickly or older callers) to a sensible default section.
    static func defaultSection(for category: SettingsCategory) -> MacSettingsSection {
        switch category {
        case .general: .notifications
        case .appearance: .appearance
        case .chat: .chat
        case .gateway: .config("model")
        case .accounts: .providers
        case .tools: .capabilities
        case .about: .about
        }
    }

    /// The legacy `SettingsCategory` this section belongs to, so `router.jump(category)` is a no-op when the user is
    /// already inside a section of that category (e.g. clicking a sub-page row inside `Advanced` or `Voice` keeps the
    /// current section as root instead of jumping back to `Models`).
    var legacyCategory: SettingsCategory {
        switch self {
        case .notifications, .sounds, .deviceAccess, .proactivity: .general
        case .appearance: .appearance
        case .chat: .chat
        case .gateway, .config, .backup: .gateway
        case .passwords, .shopping, .providers, .keys, .billing: .accounts
        case .capabilities, .more: .tools
        case .about: .about
        }
    }

    /// Maps a `SettingsNavigator.openRoot` id to its owning sidebar section.
    static func section(forRootID id: String) -> MacSettingsSection? {
        if id.hasPrefix("config:") {
            return .config(String(id.dropFirst("config:".count)))
        }
        if id.hasPrefix("more:") {
            return .more(String(id.dropFirst("more:".count)))
        }
        if id.hasPrefix("background:") { return .appearance }
        if id.hasPrefix("about:") { return .about }
        switch id {
        case "gateway", SettingsSearch.statusTarget: return .gateway
        case "appearance", "theme", "chat-bubbles", "backgrounds", "tab-order", SettingsSearch.kanbanTabTarget, "app-icon":
            return .appearance
        case "chat", "tool-calls": return .chat
        case "notifications": return .notifications
        case "sounds", "sound-picker": return .sounds
        case "device-access": return .deviceAccess
        case "proactivity-beta": return .proactivity
        case let id where ProactivitySubpage.from(rootID: id) != nil: return .proactivity   // [proactivity-080]
        case "tile-model", "auxiliary-models": return .config("model")
        case "attachment-limit": return .config("chat")
        case "sessions": return .config("workspace")
        case "browser-use-cloud": return .config("browser")
        case "phone-calls": return .config("voice")
        case "capabilities", "skills", "connectors", "tools", "plugins", ComposioRow.id: return .capabilities
        case "vault": return .passwords
        case "shopping": return .shopping
        case "providers": return .providers
        case "keys": return .keys
        case "billing": return .billing
        case "backup-reset": return .backup
        case "about", "diagnostics", "licenses": return .about
        default: return nil
        }
    }

    /// Maps an inline row id (`row:…`) to the Mac sidebar section that owns it.
    static func section(forRowID row: String) -> MacSettingsSection? {
        if AppearanceRows.contains(row) { return .appearance }
        if SoundsHapticsRows.contains(row) { return .sounds }
        if ChatSettingsRows.contains(row) || row == "row:share-menu" { return .chat }
        switch row {
        case "row:tasks": return .config("workspace")
        case "row:plugin-update-checks", "row:check-plugin-updates": return .capabilities
        default: return nil
        }
    }
}

#if targetEnvironment(macCatalyst)

/// Dedicated navigation stack for the Mac Settings modal (`MacPlaceTitle` and `MacWindow.pageBar`
/// recognize it so root titles lead cleanly and pushed sub-pages show `< Back  Subpage`).
final class MacSettingsNavigationController: UINavigationController {
    private var tokens: [NSObjectProtocol] = []
    private let solidSurface: UIColor
    private let isSidebar: Bool
    private var paneDelegate: MacSettingsPaneDelegate?

    init(solidSurface: UIColor = HQPalette.groupedPage, isSidebar: Bool = false, onClose: (() -> Void)? = nil) {
        self.solidSurface = solidSurface
        self.isSidebar = isSidebar
        super.init(nibName: nil, bundle: nil)
        if !isSidebar {
            let proxy = MacSettingsPaneDelegate(onClose: onClose)
            self.paneDelegate = proxy
            self.delegate = proxy
        }
    }

    init(rootViewController: UIViewController, solidSurface: UIColor, isSidebar: Bool = false) {
        self.solidSurface = solidSurface
        self.isSidebar = isSidebar
        super.init(rootViewController: rootViewController)
    }

    required init?(coder aDecoder: NSCoder) {
        self.solidSurface = HQPalette.groupedPage
        self.isSidebar = false
        super.init(coder: aDecoder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationBar.prefersLargeTitles = false
        if isSidebar {
            setNavigationBarHidden(true, animated: false)
        } else if delegate == nil {
            delegate = PushedPageTitles.shared
        }
        // Always paint solid opaque surfaces inside the floating Settings modal sheet so grouped cards pop crisply.
        traitOverrides[MacGlassCanvasTrait.self] = false
        applyBarAppearance()
        for name in [Theme.didChange, MacGlassShell.transparencyDidChange] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyBarAppearance() }
            })
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (self: MacSettingsNavigationController, _) in
            self.applyBarAppearance()
        }
    }

    isolated deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    func applyBarAppearance() {
        traitOverrides[MacGlassCanvasTrait.self] = false
        view.isOpaque = true
        view.backgroundColor = solidSurface
        guard !isSidebar else { return }

        let dark = traitCollection.userInterfaceStyle == .dark
        let hairline = dark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.08)
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = solidSurface
        appearance.shadowColor = hairline
        appearance.titleTextAttributes = ThemeChrome.titleAttributes(MacType.pageTitle).merging([.foregroundColor: HQPalette.label]) { _, new in new }

        navigationBar.scrollEdgeAppearance = appearance
        navigationBar.compactScrollEdgeAppearance = appearance
        navigationBar.standardAppearance = appearance
        navigationBar.compactAppearance = appearance
        if let root = viewControllers.first {
            root.navigationItem.scrollEdgeAppearance = appearance
            root.navigationItem.compactScrollEdgeAppearance = appearance
            root.navigationItem.standardAppearance = appearance
            root.navigationItem.compactAppearance = appearance
        }
    }
}

/// Forwards `paneStack` delegate callbacks to `PushedPageTitles.shared` while keeping a consistent "Done" close
/// button in the top-right corner of every root and pushed Settings page inside the modal sheet.
@MainActor
private final class MacSettingsPaneDelegate: NSObject, UINavigationControllerDelegate {
    private let onClose: (() -> Void)?
    private static let closeID = "mac-settings.close"

    init(onClose: (() -> Void)?) {
        self.onClose = onClose
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        PushedPageTitles.shared.navigationController(navigationController, willShow: viewController, animated: animated)
        installCloseButton(on: viewController)
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        PushedPageTitles.shared.navigationController(navigationController, didShow: viewController, animated: animated)
        installCloseButton(on: viewController)
        if let nav = navigationController as? MacSettingsNavigationController {
            nav.applyBarAppearance()
        }
    }

    private func installCloseButton(on page: UIViewController) {
        let existing = page.navigationItem.rightBarButtonItems ?? []
        if existing.contains(where: { $0.accessibilityIdentifier == Self.closeID }) { return }
        // [portal] In Portal Settings closes as every other Mac sheet does there, on the desktop's primary button
        // (`MacCloseItem.drawsPrimary`), not a word in the accent.
        if MacCloseItem.drawsPrimary(semibold: true) {
            let closeAction = onClose
            let item = MacCloseItem(word: "Done", semibold: true, action: UIAction { _ in closeAction?() })
            item.accessibilityIdentifier = Self.closeID
            item.accessibilityLabel = "Close Settings"
            item.customView?.accessibilityIdentifier = Self.closeID
            item.customView?.accessibilityLabel = "Close Settings"
            (item.customView as? UIButton)?.toolTip = "Close Settings (Esc)"
            page.navigationItem.rightBarButtonItems = [item] + existing
            return
        }
        // [mac-polish-1209] A plain "Done" where a grey ✕ disc stood: Mac sheets close with a word (docs/mac.md,
        // "Controls drawn the Mac way"). Unconfigured, so the Mac draws bare words, no push-button bezel.
        // Custom, not system: a system button took the window's dimmed tint and drew the word mid-grey (112 on 13).
        let button = UIButton(type: .custom).hqPad()
        button.setTitle("Done", for: .normal)
        button.titleLabel?.font = MacSidebar.font(MacSidebar.placeSize, weight: .medium)
        button.setTitleColor(HQPalette.tintText, for: .normal)
        button.setTitleColor(HQPalette.tintText.withAlphaComponent(0.56), for: .highlighted)
        button.isPointerInteractionEnabled = true
        button.accessibilityIdentifier = Self.closeID
        button.accessibilityLabel = "Close Settings"
        button.toolTip = "Close Settings (Esc)"
        let closeAction = onClose
        button.addAction(UIAction { _ in closeAction?() }, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        // Whole points, so the word's box lands on whole pixels at 1x.
        let fit = button.intrinsicContentSize
        let width = (fit.width + dp(8)).rounded(.up), height = max(dp(28), fit.height).rounded(.up)
        let box = UIView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        box.addSubview(button)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: width),
            box.heightAnchor.constraint(equalToConstant: height),
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: height),
            button.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        let item = UIBarButtonItem(customView: box)
        item.accessibilityIdentifier = Self.closeID
        item.accessibilityLabel = "Close Settings"
        page.navigationItem.rightBarButtonItems = [item] + existing
    }
}

@MainActor @Observable
final class MacSettingsState {
    static let lastSectionKey = "hqn.settings.lastMacSection"

    var selected: MacSettingsSection = {
        #if DEBUG
        if let key = UserDefaults.standard.string(forKey: "HQDebugSettingsSection"),
           let asked = MacSettingsSection(storageKey: key) {
            return asked
        }
        if let raw = UserDefaults.standard.string(forKey: "HQDebugSettingsCategory"),
           let cat = SettingsCategory(rawValue: raw) {
            return MacSettingsSection.defaultSection(for: cat)
        }
        #endif
        if let saved = UserDefaults.standard.string(forKey: MacSettingsState.lastSectionKey),
           let section = MacSettingsSection(storageKey: saved) {
            return section
        }
        return .appearance
    }()

    var moreRows: [MoreRow] = []

    func setSelected(_ section: MacSettingsSection, persist: Bool) {
        selected = section
        if persist {
            UserDefaults.standard.set(section.storageKey, forKey: Self.lastSectionKey)
        }
    }
}

/// Focused centered modal sheet for Mac Settings (Cursor / Notion / Raycast style): dims the live workspace behind
/// a crisp floating rounded two-pane card (Settings sidebar | active Settings detail stack), keeping chats, tabs, and
/// sidebar visibly anchored underneath. Clicking the dimmed backdrop, pressing `✕`, or hitting `Esc` closes straight
/// back into the workspace.
@MainActor
final class MacSettingsModalController: UIViewController {
    let sidebarNav: MacSettingsNavigationController
    let paneStack: MacSettingsNavigationController
    private let onDismiss: () -> Void

    let scrimView = UIView()
    let cardShadow = UIView()
    let cardView = UIView()
    private let divider = UIView()
    private var themeToken: NSObjectProtocol?
    private var lastShadowBounds: CGRect = .zero

    /// [portal] In Portal the column is the desktop's window canvas, as its rail is (`ThemeResolver.portalCanvas`,
    /// measured #0D0D1B / #F2F2F2): the neutral grey below read as another app's panel on the navy sheet.
    static let sidebarSurface = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        if ThemeTable.set(generation: traits[ThemeGenerationTrait.self]).isPortalDesktop { return ThemeResolver.portalCanvas(dark: dark).uiColor }
        return dark ? UIColor(rgb: 0x1E1E20) : UIColor(rgb: 0xF3F3F1)
    }

    init(sidebarNav: MacSettingsNavigationController, paneStack: MacSettingsNavigationController, onDismiss: @escaping () -> Void) {
        self.sidebarNav = sidebarNav
        self.paneStack = paneStack
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        if let themeToken { NotificationCenter.default.removeObserver(themeToken) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "mac-settings.split"

        scrimView.autoresizingMask = []
        let tap = UITapGestureRecognizer(target: self, action: #selector(scrimTapped))
        scrimView.addGestureRecognizer(tap)
        scrimView.accessibilityIdentifier = "mac-settings.scrim"
        view.addSubview(scrimView)

        cardShadow.autoresizingMask = []
        cardShadow.backgroundColor = .clear
        cardShadow.layer.shadowColor = UIColor.black.cgColor
        view.addSubview(cardShadow)

        cardView.autoresizingMask = []
        cardView.clipsToBounds = true
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.accessibilityIdentifier = "mac-settings.card"
        cardShadow.addSubview(cardView)

        addChild(sidebarNav)
        sidebarNav.view.autoresizingMask = []
        cardView.addSubview(sidebarNav.view)
        sidebarNav.didMove(toParent: self)

        addChild(paneStack)
        paneStack.view.autoresizingMask = []
        cardView.addSubview(paneStack.view)
        paneStack.didMove(toParent: self)

        divider.autoresizingMask = []
        divider.isUserInteractionEnabled = false
        cardView.addSubview(divider)

        themeToken = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restyleChrome()
                self?.viewIfLoaded?.setNeedsLayout()
            }
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitDisplayScale.self]) { (vc: MacSettingsModalController, _) in
            vc.restyleChrome()
            vc.view.setNeedsLayout()
        }
        restyleChrome()
    }

    @objc private func scrimTapped() {
        onDismiss()
    }

    private func restyleChrome() {
        let dark = traitCollection.userInterfaceStyle == .dark
        scrimView.backgroundColor = UIColor(white: 0, alpha: dark ? 0.44 : 0.24)
        cardView.backgroundColor = HQPalette.groupedPage
        cardView.layer.borderWidth = HQShape.pixel(traitCollection.displayScale)
        cardView.layer.borderColor = (dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.12)).resolvedColor(with: traitCollection).cgColor
        cardShadow.layer.shadowOffset = CGSize(width: 0, height: dark ? 18 : 14)
        cardShadow.layer.shadowRadius = dark ? 44 : 36
        cardShadow.layer.shadowOpacity = dark ? 0.56 : 0.22
        divider.backgroundColor = dark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.08)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        if scrimView.frame != bounds { scrimView.frame = bounds }

        let padH: CGFloat = bounds.width < 760 ? 16 : 32
        let topSafe = max(MacGlassShell.topBarHeight + 8, 44)
        let padBottom: CGFloat = 24
        let availW = max(520, bounds.width - padH * 2)
        let availH = max(420, bounds.height - topSafe - padBottom)
        let cardW = min(980, availW)
        let cardH = min(740, availH)
        let cardX = ((bounds.width - cardW) / 2).rounded()
        let centeredY = ((bounds.height - cardH) / 2).rounded()
        let cardY = max(topSafe, min(centeredY, bounds.height - padBottom - cardH))
        let cardFrame = CGRect(x: cardX, y: cardY, width: cardW, height: cardH)
        let cardBounds = CGRect(origin: .zero, size: cardFrame.size)

        if cardShadow.bounds.size != cardBounds.size { cardShadow.bounds = cardBounds }
        let cardCenter = CGPoint(x: cardFrame.midX, y: cardFrame.midY)
        if cardShadow.center != cardCenter { cardShadow.center = cardCenter }
        if cardView.frame != cardBounds { cardView.frame = cardBounds }
        if lastShadowBounds != cardBounds {
            lastShadowBounds = cardBounds
            cardShadow.layer.shadowPath = UIBezierPath(roundedRect: cardBounds, cornerRadius: 16).cgPath
        }

        let pixel = HQShape.pixel(traitCollection.displayScale)
        let preferredSidebar: CGFloat = 244
        let sidebarWidth = min(preferredSidebar, max(206, (cardBounds.width * 0.28).rounded()))
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let (menuRect, rest) = cardBounds.divided(atDistance: min(sidebarWidth, cardBounds.width), from: rtl ? .maxXEdge : .minXEdge)
        let dividerRect = CGRect(x: rtl ? menuRect.minX - pixel : menuRect.maxX, y: 0, width: pixel, height: cardBounds.height)
        var detailRect = rest
        if rtl {
            detailRect.size.width = max(0, detailRect.size.width - pixel)
        } else {
            detailRect.origin.x += pixel
            detailRect.size.width = max(0, detailRect.size.width - pixel)
        }
        if sidebarNav.view.frame != menuRect { sidebarNav.view.frame = menuRect }
        if divider.frame != dividerRect { divider.frame = dividerRect }
        if paneStack.view.frame != detailRect { paneStack.view.frame = detailRect }
    }
}

/// Coordinates focused centered-modal Mac Settings inside `RootSplitController`: keeps the live workspace visible
/// behind a dimmed scrim and presents the grouped Settings sidebar + active detail pane inside `modalController`.
@MainActor
final class MacSettingsController {
    let model: SettingsRootModel
    let router: SettingsRouter
    let actions: SettingsFileActions
    let state = MacSettingsState()
    let paneStack: MacSettingsNavigationController
    let sidebarNav: MacSettingsNavigationController
    let sidebarController: UIViewController
    let modalController: MacSettingsModalController
    var onClose: (() -> Void)?

    private var timer: Timer?
    private var activeConfigSectionID: String?
    private weak var activeConfigStore: GatewayConfigStore?
    private var pendingInitialSection: MacSettingsSection?
    private var pendingRootOverride: ((SettingsRouter) -> UIViewController)?
    private var didMountInitialPage = false

    init(
        services: any AppServices,
        initialSection: MacSettingsSection? = nil,
        rootOverride: ((SettingsRouter) -> UIViewController)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.onClose = onClose
        self.pendingInitialSection = initialSection
        self.pendingRootOverride = rootOverride
        self.router = SettingsRouter(services: services, navigation: nil)
        self.model = SettingsRootModel(services: services)
        self.actions = SettingsFileActions(router: router)
        self.model.ownWindow = true
        self.model.twoColumn = true

        let state = self.state
        var selectHandler: ((MacSettingsSection) -> Void)?
        var resultHandler: ((SettingsSearchEntry.Target) -> Void)?
        var closeHandler: (() -> Void)?

        let paneStack = MacSettingsNavigationController(solidSurface: HQPalette.groupedPage, isSidebar: false) {
            closeHandler?()
        }
        self.paneStack = paneStack

        let sidebarView = MacSettingsSidebarView(
            model: model,
            state: state,
            router: router,
            onSelect: { selectHandler?($0) },
            onOpenResult: { resultHandler?($0) }
        )
        let host = UIHostingController(rootView: HQScaledRoot(sidebarView))
        host.title = nil
        host.navigationItem.largeTitleDisplayMode = .never
        host.view.isOpaque = false
        host.view.backgroundColor = .clear
        host.view.accessibilityIdentifier = "mac-settings.sidebar"
        self.sidebarController = host

        let nav = MacSettingsNavigationController(rootViewController: host, solidSurface: MacSettingsModalController.sidebarSurface, isSidebar: true)
        self.sidebarNav = nav

        self.modalController = MacSettingsModalController(sidebarNav: nav, paneStack: paneStack) {
            closeHandler?()
        }

        router.navigation = paneStack
        router.jump = { [weak self] category in
            // No-op when the user is already inside a section of `category` (e.g. clicking Advanced › Subagents
            // or Voice › Text to Speech stays on Advanced / Voice instead of re-rooting on Models).
            guard let self, self.state.selected.legacyCategory != category else { return }
            self.select(MacSettingsSection.defaultSection(for: category))
        }
        router.openGateway = { [weak self] in
            self?.model.query = ""
            self?.select(.gateway)
        }
        router.selectRoot = { [weak self] id in
            self?.handleOpenRoot(id) ?? false
        }
        router.selectConfigSection = { [weak self] section, reveal in
            self?.handleOpenConfigSection(section, reveal: reveal) ?? false
        }
        actions.onStatus = { [weak model] in model?.fileStatus = $0 }
        actions.onResetting = { [weak model] in model?.resetting = $0 }
        model.endSearch = { [weak self] then in
            self?.model.query = ""
            then()
        }
        model.openResult = { [weak self] target in
            self?.open(target: target)
        }

        selectHandler = { [weak self] section in self?.select(section) }
        resultHandler = { [weak self] target in self?.open(target: target) }
        closeHandler = { [weak self] in self?.onClose?() }

        refreshMoreRows()
    }

    /// Mounts the starting Settings page once `containerController` is already inside `macCanvas` at its final
    /// bounds so `MacPlaceTitle`, `MacWindow.pageBar`, safe-area insets, and SwiftUI's `List` settle on frame 0.
    func mountInitialPage() {
        guard !didMountInitialPage else { return }
        didMountInitialPage = true
        sidebarNav.applyBarAppearance()
        let startSection = pendingInitialSection ?? initialAvailableSection()
        let override = pendingRootOverride
        pendingInitialSection = nil
        pendingRootOverride = nil
        if let override, isAvailable(startSection) {
            select(startSection, customRoot: override(router))
        } else {
            select(startSection)
        }
    }

    func start() {
        mountInitialPage()
        model.refresh()
        model.start()
        refreshMoreRows()
        Task { [model] in await model.refreshNotifications() }
        if let store = model.configStore { Task { await store.load() } }
        timer?.invalidate()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AppVisibility.shared.isVisible else { return }
                self.model.refresh()
                self.refreshMoreRows()
            }
        }
        t.tolerance = 1.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Replaces the root controller of `paneStack` directly (used by deep links such as Add Provider… so the
    /// Providers page opens in place instead of pushing a second Providers page on top of itself).
    func replaceRoot(_ controller: UIViewController) {
        controller.navigationItem.largeTitleDisplayMode = .never
        paneStack.setViewControllers([controller], animated: false)
        MacWindow.pageBar(controller)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        model.stop()
        flushActiveConfigIfNeeded()
    }

    func focusSearch() {
        model.focusSearch += 1
    }

    func backOrClose() {
        if let presented = paneStack.presentedViewController {
            presented.dismiss(animated: true)
            return
        }
        if paneStack.viewControllers.count > 1 {
            paneStack.popViewController(animated: true)
            return
        }
        if !model.query.isEmpty {
            model.query = ""
            return
        }
        onClose?()
    }

    func refreshMoreRows() {
        let next = SettingsRootView.movedFromMore()
        if next.map(\.id) != state.moreRows.map(\.id) {
            state.moreRows = next
        }
    }

    private func initialAvailableSection() -> MacSettingsSection {
        let wanted = state.selected
        if isAvailable(wanted) { return wanted }
        return .appearance
    }

    private func isAvailable(_ section: MacSettingsSection) -> Bool {
        switch section {
        case .proactivity, .passwords, .providers, .keys, .billing, .backup:
            return model.configStore != nil
        case .config(let id):
            return id == "voice" || model.configStore != nil
        case .more(let id):
            return state.moreRows.contains { $0.id == id }
        default:
            return true
        }
    }

    private func flushActiveConfigIfNeeded() {
        if activeConfigSectionID != nil {
            (activeConfigStore ?? model.configStore)?.flush()
            activeConfigSectionID = nil
            activeConfigStore = nil
        }
    }

    /// Selects a top-level sidebar destination and sets its page directly as `paneStack`'s root (zero middle-menu drill-down).
    func select(_ section: MacSettingsSection, reveal: String? = nil, customRoot: UIViewController? = nil) {
        let available = isAvailable(section)
        let resolved = available ? section : .appearance
        flushActiveConfigIfNeeded()
        state.setSelected(resolved, persist: available)
        model.gatewayMarked = (resolved == .gateway)
        if case .config(let id) = resolved, let sec = ConfigCatalog.section(id), ConfigScreens.flattensOnMac(sec) {
            activeConfigSectionID = id
            activeConfigStore = model.configStore
        }
        let vc = (available ? customRoot : nil) ?? makeRootController(for: resolved, reveal: reveal)
        vc.navigationItem.largeTitleDisplayMode = .never
        vc.navigationItem.backButtonTitle = nil
        paneStack.setViewControllers([vc], animated: false)
        MacWindow.pageBar(vc)
    }

    /// Handles a search hit from the sidebar or Open Quickly (⌘K).
    func open(target: SettingsSearchEntry.Target) {
        model.query = ""
        switch target {
        case .root(let id):
            if id.hasPrefix("row:") {
                reveal(id)
                return
            }
            if id == "sound-picker" {
                select(.sounds, reveal: model.completionSound ? SoundsHapticsRows.sound : SoundsHapticsRows.completionSound)
                return
            }
            if id == "attachment-limit" {
                if model.configStore != nil, let chat = ConfigCatalog.section("chat") {
                    select(.config(chat.id))
                } else {
                    select(.chat, reveal: ChatSettingsRows.attachmentLimit)
                }
                return
            }
            if id == SettingsSearch.statusTarget {
                select(.gateway)
                if let make = SettingsHooks.commandCenter?() {
                    let page = make()
                    page.navigationItem.largeTitleDisplayMode = .never
                    paneStack.pushViewController(page, animated: true)
                }
                return
            }
            SettingsNavigator.openRoot(id, router: router)
        case .page(let key):
            guard let page = ConfigCatalog.page(key) else { return }
            select(.config(page.section))
            if let section = ConfigCatalog.section(page.section), !ConfigScreens.flattensOnMac(section),
               let controller = ConfigScreens.makePage(page, router: router) {
                router.push(controller)
            }
        case .field(let pageKey, let key):
            guard let page = ConfigCatalog.page(pageKey) else { return }
            if let section = ConfigCatalog.section(page.section), ConfigScreens.flattensOnMac(section) {
                ConfigFieldReveal.shared.pending = key
                select(.config(page.section))
            } else {
                select(.config(page.section))
                if !ConfigCatalog.customPages.contains(pageKey) { ConfigFieldReveal.shared.pending = key }
                if let controller = ConfigScreens.makePage(page, router: router) {
                    router.push(controller)
                }
            }
        case .action(let id):
            switch id {
            case "export":
                select(.backup)
                actions.export()
            case "import":
                select(.backup)
                actions.pickImport()
            case "clear-models":
                select(.chat)
                actions.confirmClearModels()
            default:
                select(.backup)
                actions.confirmReset()
            }
        }
    }

    func reveal(_ rowID: String) {
        model.query = ""
        if rowID == "row:tasks" {
            select(.config("workspace"), reveal: rowID)
            return
        }
        if let section = MacSettingsSection.section(forRowID: rowID) {
            select(section, reveal: rowID)
        }
    }

    /// Intercepts `SettingsNavigator.openRoot` so top-level destinations replace the pane root directly
    /// and sub-pages first select their owning section and push ONLY the child (no duplicate parent).
    private func handleOpenRoot(_ id: String) -> Bool {
        // Direct top-level sidebar destinations become the pane root with no `< Back`.
        if let direct = directSection(forRootID: id) {
            select(direct)
            return true
        }
        // Special direct-with-reveal destinations.
        if id.hasPrefix("about:") {
            select(.about)
            let revealKey = "about." + id.dropFirst("about:".count)
            let about = AboutController(services: model.services, router: router, reveal: revealKey)
            about.navigationItem.largeTitleDisplayMode = .never
            paneStack.setViewControllers([about], animated: false)
            MacWindow.pageBar(about)
            return true
        }
        // Sub-pages whose `SettingsNavigator` case pushes `[parent, child]` on iOS: here `select(parent)` is already
        // the root of `paneStack`, so push only `child` directly.
        let services = model.services
        switch id {
        case "phone-calls":
            select(.config("voice"))
            if let client = (services as? AppModel)?.client {
                router.push("Phone Calls (Beta)", PhoneSettingsView(accountID: client.account.id))
            }
            return true
        case ComposioRow.id:
            select(.capabilities)
            router.push(ConnectAppsScreens.makeRoot(services: services))
            return true
        case "skills", "connectors", "tools", "plugins":
            select(.capabilities)
            if let tab = CapabilitiesTab(rawValue: id) {
                let pages = CapabilitiesPages.pages(tab, services: services, settingsPage: true)
                if let child = pages.last, pages.count > 1 { router.push(child) } else if let first = pages.first { router.push(first) }
            }
            return true
        case "browser-use-cloud":
            select(.config("browser"))
            let cloud = SettingsPageController(title: "Browser Use Cloud", BrowserCloudSettingsView(model: BrowserCloudSettingsModel(
                service: (services as? AppModel)?.browser, router: router, setUp: BrowserCloudSettingsModel.setUp(services, router: router))))
            router.push(cloud)
            return true
        case "sessions":
            select(.config("workspace"))
            if let store = model.configStore {
                router.push(SettingsSearch.sessionsPageTitle, SessionsSettingsView(store: store, router: router))
            }
            return true
        case "tile-model":
            select(.config("model"))
            if let account = services.account {
                router.push("Tile Model", TileModelView(router: router, accountId: account.id))
            }
            return true
        case "auxiliary-models":
            select(.config("model"))
            if let page = ConfigCatalog.page("model.auxiliary"), let aux = ConfigScreens.makePage(page, router: router) {
                router.push(aux)
            } else {
                router.push("Auxiliary Models", AuxiliaryModelsView(router: router))
            }
            return true
        case SettingsSearch.statusTarget:
            select(.gateway)
            if let open = SettingsHooks.commandCenter?() { router.push(open()) }
            return true
        case let id where ProactivitySubpage.from(rootID: id) != nil:
            // [proactivity-080] Proactivity's page as the pane's root, opening the subpage search found once loaded.
            select(.proactivity, customRoot: ProactivityBetaPage.make(router: router, open: ProactivitySubpage.from(rootID: id)))
            return true
        case "licenses":
            select(.about)
            router.push("Open-Source Licenses", LicensesView(router: router))
            return true
        default:
            break
        }
        // Single-page sub-pages (`theme`, `chat-bubbles`, `backgrounds`, `tab-order`, `app-icon`, `tool-calls`, `diagnostics`):
        // switch to the parent section root first, then let `SettingsNavigator.openRoot` push the sub-page.
        if let parent = MacSettingsSection.section(forRootID: id) {
            select(parent)
        }
        return false
    }

    private func handleOpenConfigSection(_ section: ConfigSection, reveal: String?) -> Bool {
        select(.config(section.id), reveal: reveal)
        return true
    }

    private func directSection(forRootID id: String) -> MacSettingsSection? {
        if id.hasPrefix("config:") { return .config(String(id.dropFirst("config:".count))) }
        if id.hasPrefix("more:") { return .more(String(id.dropFirst("more:".count))) }
        switch id {
        case "gateway": return .gateway
        case "appearance": return .appearance
        case "chat": return .chat
        case "notifications": return .notifications
        case "sounds": return .sounds
        case "device-access": return .deviceAccess
        case "proactivity-beta": return .proactivity
        case "capabilities": return .capabilities
        case "vault": return .passwords
        case "shopping": return .shopping
        case "providers": return .providers
        case "keys": return .keys
        case "billing": return .billing
        case "backup-reset": return .backup
        case "about": return .about
        default: return nil
        }
    }

    private func makeRootController(for section: MacSettingsSection, reveal: String?) -> UIViewController {
        switch section {
        case .gateway:
            return GatewayPageController(services: model.services, router: router)
        case .appearance:
            return AppearancePage.make(model: model, router: router, reveal: reveal)
        case .chat:
            return ChatSettingsPage.make(model: model, router: router, actions: actions, reveal: reveal)
        case .notifications:
            return NotificationsSettingsController(app: model.services as? AppModel)
        case .sounds:
            return SoundsHapticsPage.make(model: model, router: router, reveal: reveal)
        case .deviceAccess:
            return DeviceAccessSettingsController()
        case .proactivity:
            return ProactivityBetaPage.make(router: router)
        case .config(let id):
            if id == "voice" { return VoiceSettingsScreens.makeSection(router: router) }
            if let sec = ConfigCatalog.section(id), let store = model.configStore {
                return SettingsPageController(
                    title: ConfigScreens.displayTitle(for: sec, services: model.services),
                    ConfigSectionView(section: sec, store: store, router: router, reveal: reveal)
                )
            }
            return AppearancePage.make(model: model, router: router)
        case .capabilities:
            return CapabilitiesHubController(services: model.services, settingsPage: true, settingsModel: model, reveal: reveal)
        case .passwords:
            return PasswordsPageController(router: router)
        case .shopping:
            return ShoppingPaymentsPageController(router: router)
        case .providers:
            return SettingsPageController(title: "Providers", ProvidersPageView(router: router))
        case .keys:
            return SettingsPageController(title: "Keys", KeysPageView(router: router))
        case .billing:
            return SettingsPageController(title: "Billing", BillingPageView(router: router))
        case .more(let id):
            if let row = state.moreRows.first(where: { $0.id == id }), let vc = row.make() {
                return vc
            }
            return AppearancePage.make(model: model, router: router)
        case .backup:
            return BackupResetPage.make(model: model, actions: actions)
        case .about:
            return AboutController(services: model.services, router: router)
        }
    }
}

// MARK: - Sidebar View

/// In-canvas Settings navigation menu (mounted as the leading column inside `macCanvas` beside the active
/// Settings page, leaving the far-left `MacSidebar` completely untouched).
/// Matches Hermes HQ's exact visual identity in both **Hermes Look** (monochrome outline symbols) and
/// **Native Look** (colored rounded icon tiles matching iOS), with capsule search, in-menu live filtering,
/// and 1-click grouped navigation.
private struct MacSettingsSidebarView: View {
    @Bindable var model: SettingsRootModel
    @Bindable var state: MacSettingsState
    let router: SettingsRouter
    let onSelect: (MacSettingsSection) -> Void
    let onOpenResult: (SettingsSearchEntry.Target) -> Void

    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme

    private static var selectionFill: Color { Color(uiColor: MacSelection.accent) }
    private static var selectionRadius: CGFloat { MacSelection.radius }
    private static var titleFont: UIFont { HQFont.displayTitle(HQFont.portalDisplayPanel) ?? MacSidebar.font(22, weight: .bold) }

    private var isSearching: Bool { !model.query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var subtitleInk: Color { Color.hqLabel.opacity(scheme == .dark ? 0.72 : 0.66) }
    private var rowMinHeight: CGFloat { max(MacSidebar.openRowHeight, (38 * MacSidebar.chrome).rounded()) }

    var body: some View {
        let _ = Theme.touch()
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                // [portal] A panel's heading is a display title on the desktop: Oswald at the 32 px its "Chats" panel
                // heading measures, tracked -1 px (`HQFont.portalDisplayPanel`; desktop-measurements.txt:39).
                .font(Font(Self.titleFont))
                .tracking(ThemeChrome.titleAttributes(Self.titleFont)[.kern] as? CGFloat ?? 0)
                .foregroundStyle(Color.hqLabel)
                .padding(.horizontal, MacSidebar.inset + dp(2))
                .padding(.top, dp(20))
                .padding(.bottom, dp(10))
                .accessibilityAddTraits(.isHeader)
            searchField
                .padding(.horizontal, MacSidebar.inset)
                .padding(.bottom, dp(12))
            ScrollView {
                VStack(alignment: .leading, spacing: dp(4)) {
                    if isSearching {
                        searchResultsList
                    } else {
                        gatewayRow
                        updateBanners
                        groupedNavigation
                    }
                }
                .padding(.horizontal, MacSidebar.inset)
                .padding(.bottom, dp(16))
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.clear)
    }

    // MARK: Capsule Search

    private var searchField: some View {
        HStack(spacing: dp(8)) {
            Image(systemName: "magnifyingglass")
                .font(Font(MacSidebar.font(16, weight: .medium)))
                .foregroundStyle(Color.hqLabel.opacity(scheme == .dark ? 0.76 : 0.66))
            TextField(
                "",
                text: $model.query,
                prompt: Text("Search Settings").foregroundStyle(Color.hqLabel.opacity(scheme == .dark ? 0.60 : 0.54))
            )
                .textFieldStyle(.plain)
                .font(Font(MacSidebar.font(MacSidebar.scheme.search)))
                .foregroundStyle(Color.hqLabel)
                .frame(maxWidth: .infinity)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("settings.search")
                .focused($searching)
                .onChange(of: model.focusSearch) { _, _ in searching = true }
                .onSubmit {
                    guard let first = model.searchResults.first else { return }
                    searching = false
                    onOpenResult(first.target)
                }
                .onKeyPress(.escape) {
                    if !model.query.isEmpty {
                        model.query = ""
                        return .handled
                    }
                    searching = false
                    return .handled
                }
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Font(MacSidebar.font(16)))
                        .foregroundStyle(Color.hqLabel.opacity(scheme == .dark ? 0.72 : 0.62))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, dp(12))
        .frame(minHeight: (36 * MacSidebar.chrome).rounded())
        .background {
            // [portal] The desktop's search field is a square-cornered input, not a capsule: the field fill inside
            // its field line on the 3 pt control corner (portal-controls.css:262-266; desktop-05a).
            if ThemeTable.portalOwnShape {
                RoundedRectangle(cornerRadius: DesktopRows.controlRadius, style: .continuous).fill(Color(uiColor: HQPalette.searchFill))
            } else {
                Capsule().fill(Color.hqLabel.opacity(scheme == .dark ? 0.10 : 0.065))
            }
        }
        .overlay {
            if ThemeTable.portalOwnShape {
                RoundedRectangle(cornerRadius: DesktopRows.controlRadius, style: .continuous)
                    .strokeBorder(Color(uiColor: HQPalette.fieldStroke), lineWidth: HQShape.hairline)
            } else {
                Capsule().strokeBorder(Color.hqLabel.opacity(scheme == .dark ? 0.16 : 0.12), lineWidth: HQShape.hairline)
            }
        }
    }

    // MARK: Gateway Row

    private var gatewayRow: some View {
        let on = state.selected == .gateway
        let dotSide = (8 * MacSidebar.chrome).rounded()
        let cardShape = RoundedRectangle(cornerRadius: dp(10), style: .continuous)
        let cardFill: Color = on
            ? Color.hqTint.opacity(scheme == .dark ? 0.22 : 0.13)
            : (scheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.92))
        let cardBorder: Color = on
            ? Color.hqTint.opacity(scheme == .dark ? 0.42 : 0.30)
            : (scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
        return Button { onSelect(.gateway) } label: {
            HStack(spacing: dp(10)) {
                Circle()
                    .fill(model.dotColor)
                    .frame(width: dotSide, height: dotSide)
                    .frame(width: MacSidebar.iconColumn)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(model.gatewayName.isEmpty ? "Gateway" : model.gatewayName)
                        .font(Font(MacSidebar.font(MacSidebar.placeSize, weight: .semibold)))
                        .foregroundStyle(on ? Color.hqTintText : Color.hqLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(model.statusLine)
                        .font(Font(MacSidebar.font(14.5)))
                        .foregroundStyle(subtitleInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: dp(4))
                Image(systemName: "chevron.right")
                    .font(Font(MacSidebar.font(12, weight: .semibold)))
                    .foregroundStyle(on ? Color.hqTintText.opacity(0.8) : Color.hqLabel3)
            }
            .padding(.horizontal, MacSidebar.iconLeading)
            .padding(.vertical, dp(10))
            .background(cardFill, in: cardShape)
            .overlay(cardShape.strokeBorder(cardBorder, lineWidth: HQShape.hairline))
            .hqPointerFill(dp(10), on: !on)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityIdentifier("settings.gateway-card")
        .padding(.bottom, dp(4))
    }

    // MARK: Update Alerts (Add-on / Plugins)

    @ViewBuilder
    private var updateBanners: some View {
        if !model.isOpenClaw {
        let addOn = AddOnReminder.shared, update = AddOnUpdate.shared
        let addOnBusy = update.busy && !update.pluginRun
        if let title = addOnBusy ? update.rowLabel : addOn.title, let app = model.services as? AppModel {
            Button {
                Task { @MainActor in _ = await PushSetupOffer.shared.check(model: app, fromSettings: true, from: router.presenter) }
            } label: {
                HStack(spacing: dp(10)) {
                    sidebarIcon(symbol: "puzzlepiece.extension", selected: false)
                    Text(title)
                        .font(Font(MacSidebar.font(MacSidebar.placeSize, weight: .medium)))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                    Spacer(minLength: 4)
                    if addOnBusy { ProgressView().controlSize(.small) } else if addOn.badged { CountBadgeView(count: 1) }
                }
                .padding(.horizontal, MacSidebar.iconLeading)
                .frame(minHeight: rowMinHeight)
                .hqPointerFill(Self.selectionRadius)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.addon-update")
        }

        let plugin = PluginUpdateReminder.shared
        let pluginBusy = update.busy && update.pluginRun
        if let title = pluginBusy ? update.rowLabel : plugin.title, let app = model.services as? AppModel {
            Button {
                PluginUpdateFlow.shared.run(model: app, from: router.presenter)
            } label: {
                HStack(spacing: dp(10)) {
                    sidebarIcon(symbol: "puzzlepiece.extension", selected: false)
                    Text(title)
                        .font(Font(MacSidebar.font(MacSidebar.placeSize, weight: .medium)))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                    Spacer(minLength: 4)
                    if pluginBusy { ProgressView().controlSize(.small) } else { CountBadgeView(count: plugin.count) }
                }
                .padding(.horizontal, MacSidebar.iconLeading)
                .frame(minHeight: rowMinHeight)
                .hqPointerFill(Self.selectionRadius)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.plugin-update")
        }
        }
    }

    // MARK: Grouped Navigation (Exact iOS Root Parity)

    @ViewBuilder
    private var groupedNavigation: some View {
        // App
        sectionGroup(.app, items: appItems)
        // Hermes
        if !hermesItems.isEmpty {
            sectionGroup(.hermes, items: hermesItems)
        }
        // Accounts & Keys
        if model.configStore != nil, !model.isOpenClaw {
            sectionGroup(.accounts, items: [.passwords, .shopping, .providers, .keys, .billing])
        }
        // OpenClaw (grouped to match iOS Settings categories instead of one flat 26-row wall)
        if model.isOpenClaw, !state.moreRows.isEmpty {
            let openClawCore = state.moreRows.filter { SettingsRootView.openClawSettingsGroupTitle(forMoreRowID: $0.id) == "OpenClaw" }
            let openClawAccount = state.moreRows.filter { SettingsRootView.openClawSettingsGroupTitle(forMoreRowID: $0.id) == "Secrets & Profile" }
            let openClawWorkspace = state.moreRows.filter { SettingsRootView.openClawSettingsGroupTitle(forMoreRowID: $0.id) == "Extensions & Workspace" }
            if !openClawCore.isEmpty {
                sectionGroup(.hermes, title: "OpenClaw", items: openClawCore.map { .more($0.id) })
            }
            if !openClawAccount.isEmpty {
                sectionGroup(.accounts, title: "Secrets & Profile", items: openClawAccount.map { .more($0.id) })
            }
            if !openClawWorkspace.isEmpty {
                sectionGroup(.channels, title: "Extensions & Workspace", items: openClawWorkspace.map { .more($0.id) })
            }
        }
        // Bots & Channels (Mac-only dissolved More pages on Hermes)
        if !model.isOpenClaw, !state.moreRows.isEmpty {
            sectionGroup(.channels, items: state.moreRows.map { .more($0.id) })
        }
        // Backup & About (or About on OpenClaw)
        sectionGroup(.system, title: model.configStore != nil ? MacSettingsGroup.system.title : "About", items: systemItems)
    }

    private var appItems: [MacSettingsSection] {
        if model.isOpenClaw {
            return [.appearance, .chat, .sounds]
        }
        var items: [MacSettingsSection] = [.appearance, .chat, .notifications, .sounds, .deviceAccess]
        if model.configStore != nil { items.append(.proactivity) }
        return items
    }

    private var hermesItems: [MacSettingsSection] {
        if model.isOpenClaw { return [] }
        if model.configStore != nil {
            var items: [MacSettingsSection] = []
            for sec in ConfigCatalog.sections {
                if sec.id == "advanced" { items.append(.capabilities) }
                items.append(.config(sec.id))
            }
            return items
        } else {
            return [.config("voice"), .capabilities]
        }
    }

    private var systemItems: [MacSettingsSection] {
        model.configStore != nil ? [.backup, .about] : [.about]
    }

    private func sectionGroup(_ group: MacSettingsGroup, title: String? = nil, items: [MacSettingsSection]) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            // [mac-polish-1209] The main sidebar's group heading (`MacSidebarHeading`: 11 medium, label 2): at 15.5
            // semibold it outweighed the rows under it.
            Text(title ?? group.title)
                .font(Font(MacSidebar.headingFont))   // [portal] the desktop's section label in Portal
                .foregroundStyle(Color(uiColor: MacSidebar.headingInk))
                .padding(.horizontal, MacSidebar.iconLeading)
                .padding(.top, dp(16))
                .padding(.bottom, dp(6))
            ForEach(items) { item in
                navRow(item)
            }
        }
    }

    private func navRow(_ item: MacSettingsSection) -> some View {
        let on = state.selected == item
        let title = item.title(services: model.services, moreRows: state.moreRows)
        let symbol = item.symbol(moreRows: state.moreRows)
        let capIssue = item == .capabilities ? CapabilitiesIssues.moreStatus() : nil
        return Button { onSelect(item) } label: {
            HStack(spacing: dp(10)) {
                sidebarIcon(symbol: symbol, selected: on)
                Text(title)
                    // [mac-polish-1209] Regular at rest, medium when chosen (was medium/semibold): one step, as the main sidebar.
                    .font(Font(MacSidebar.font(MacSidebar.placeSize, weight: on ? .medium : .regular)))
                    .foregroundStyle(on && !Theme.isDesktop ? Color.hqTintText : Color(uiColor: MacSidebar.nameInk(marked: on)))   // [portal] the rail's ink
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if item == .proactivity {
                    Text("Beta")
                        .font(Font(MacSidebar.font(14.5, weight: .semibold)))
                        .foregroundStyle(Color.hqLabel.opacity(scheme == .dark ? 0.78 : 0.70))
                        .padding(.horizontal, dp(8))
                        .padding(.vertical, dp(2))
                        .background(Color.hqLabel.opacity(scheme == .dark ? 0.14 : 0.09), in: Capsule())
                } else if let capIssue {
                    Text(capIssue.text)
                        .font(Font(MacSidebar.font(14.5, weight: .semibold)))
                        .foregroundStyle(Color.hqRed)
                        .padding(.horizontal, dp(8))
                        .padding(.vertical, dp(2))
                        .background(Color.hqRed.opacity(0.18), in: Capsule())
                }
            }
            .padding(.horizontal, MacSidebar.iconLeading)
            .frame(minHeight: rowMinHeight)
            .modifier(MacSettingsRowMark(on: on, fill: Self.selectionFill, radius: Self.selectionRadius))
            .hqPointerFill(Self.selectionRadius, on: !on)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityIdentifier("settings.nav.\(item.storageKey)")
    }

    /// Respects Hermes HQ's chosen look: monochrome outline symbols in Hermes Look (`Theme.isDesktop`),
    /// colored rounded icon tiles in Native Look (`!Theme.isDesktop`) — identical to iOS, sized to match `MacSidebar`.
    @ViewBuilder
    private func sidebarIcon(symbol: String, selected: Bool) -> some View {
        let outline = SettingsRowLabel.outline(symbol, dark: scheme == .dark)
        if Theme.isDesktop {
            Image(systemName: outline)
                .font(Font(MacSidebar.font(MacSidebar.scheme.icon, weight: .regular)))
                .foregroundStyle(selected ? Color.hqLabel : Color.hqLabel.opacity(scheme == .dark ? 0.80 : 0.72))
                .frame(width: MacSidebar.iconColumn, height: MacSidebar.iconColumn)
        } else {
            let side = (26 * MacSidebar.chrome).rounded()
            let tile = SettingsRowLabel.tile(for: symbol)
            Image(systemName: tile.glyph)
                .font(Font(MacSidebar.font(14, weight: .semibold)))
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .background(Color(uiColor: UIColor(rgb: tile.colour)), in: RoundedRectangle(cornerRadius: (side * 0.24).rounded(), style: .continuous))
                .frame(width: MacSidebar.iconColumn)
        }
    }

    // MARK: In-Sidebar Live Search Results

    @ViewBuilder
    private var searchResultsList: some View {
        let results = model.searchResults
        if results.isEmpty {
            VStack(spacing: dp(8)) {
                Image(systemName: "magnifyingglass")
                    .font(Font(MacSidebar.font(22)))
                    .foregroundStyle(Color.hqLabel2)
                Text("No Matching Settings")
                    .font(Font(MacSidebar.font(MacSidebar.scheme.search, weight: .medium)))
                    .foregroundStyle(Color.hqLabel2)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, dp(32))
            .accessibilityIdentifier("settings.search-empty")
        } else {
            ForEach(results) { result in
                Button {
                    searching = false
                    onOpenResult(result.target)
                } label: {
                    VStack(alignment: .leading, spacing: dp(2)) {
                        if !result.context.isEmpty {
                            Text(result.context)
                                .font(Font(MacSidebar.font(MacSidebar.scheme.heading, weight: .medium)))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        }
                        Text(result.label)
                            .font(Font(MacSidebar.font(MacSidebar.placeSize, weight: .regular)))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, MacSidebar.iconLeading)
                    .padding(.vertical, dp(8))
                    .hqPointerFill(Self.selectionRadius)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.result.\(result.id)")
            }
        }
    }
}
/// Clear high-contrast active row pill inside the Settings modal sidebar so the active category reads immediately in
/// both Light and Dark mode, respecting Native Look (tinted pill) and Hermes Look (crisp elevated surface).
private struct MacSettingsRowMark: ViewModifier {
    let on: Bool
    let fill: Color
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dark = scheme == .dark
        if on {
            if Theme.isDesktop {
                content
                    .background(dark ? Color.white.opacity(0.12) : Color.white, in: shape)
                    .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08), lineWidth: HQShape.hairline))
            } else {
                content
                    .background(Color.hqTint.opacity(dark ? 0.22 : 0.13), in: shape)
            }
        } else {
            content.background(Color.clear, in: shape)
        }
    }
}
#endif
