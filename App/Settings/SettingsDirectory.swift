// One ordered list of destinations for iPhone/iPad Settings and the Mac Settings sidebar.
// Each group is a heading, never an extra screen. Gateway availability also governs search and restoration.

import UIKit

struct SettingsDirectory {
    struct Group: Identifiable {
        let title: String
        let items: [SettingsDestination]
        var id: String { title }

        init(_ title: String, _ items: [SettingsDestination]) {
            self.title = title
            self.items = items
        }
    }

    let groups: [Group]

    private static let openClawGroups = [
        Group("Agent Settings", [.openClaw("models"), .openClaw("voice"), .openClaw("search"), .openClaw("approvals")]),
        Group("Profile & Data", [.openClaw("profile"), .openClaw("secrets"), .openClaw("memory-import")]),
        Group("Gateway", [.openClaw("config"), .openClaw("devices"), .openClaw("portals"), .openClaw("status"),
                          .openClaw("labs"), .openClaw("debug")]),
        Group("About", [.openClaw("about"), .about]),
    ]

    private static let setupPageIDs = Set(openClawGroups.flatMap(\.items).compactMap { item -> String? in
        guard case .openClaw(let id) = item else { return nil }
        return "openclaw-" + id
    })

    static func isSetupPage(_ id: String) -> Bool { setupPageIDs.contains(id) }

    init(services: any AppServices, moreRows: [MoreRow] = []) {
        self.init(openClaw: services.account?.isOpenClaw == true, connected: (services as? AppModel)?.gateway != nil,
                  hasConfig: (services as? GatewaySettingsServices)?.configStore != nil, moreIDs: moreRows.map(\.id))
    }

    init(openClaw: Bool, connected: Bool, hasConfig: Bool, moreIDs: [String] = []) {
        var groups = [Group("App", openClaw ? [.appearance, .chat, .sounds]
                                           : [.appearance, .chat, .notifications, .sounds, .deviceAccess])]
        // The Mac has no More tab. These setup pages are supplied by its live registry.
        if !moreIDs.isEmpty {
            groups.append(Group("Bots & Channels", moreIDs.map(SettingsDestination.more)))
        }
        if openClaw {
            groups += connected ? Self.openClawGroups : [Group("About", [.about])]
        } else if hasConfig {
            groups += [
                Group("Models & Providers", [.config("model"), .providers, .keys, .billing]),
                Group("Bot Behavior", [.config("chat"), .config("voice"), .config("memory"), .proactivity]),
                Group("Tools & Workspace", [.capabilities, .config("workspace"), .config("browser"), .config("safety"), .config("advanced")]),
                Group("Personal", [.passwords, .shopping]),
                Group("Backup & About", [.backup, .about]),
            ]
        } else {
            groups.append(Group("Voice & Tools", DeviceWord.isMac ? [.config("voice"), .capabilities] : [.config("voice")]))
            groups.append(Group("About", [.about]))
        }
        self.groups = groups
    }

    func contains(_ destination: SettingsDestination) -> Bool {
        destination == .gateway || groups.contains { $0.items.contains(destination) }
    }
}

/// The storage key is also the search route. Changing a group or its label leaves restored pages intact.
enum SettingsDestination: Hashable, Identifiable {
    case gateway
    // App
    case appearance
    case chat
    case notifications
    case sounds
    case deviceAccess
    case proactivity
    // Gateway settings
    case config(String)
    case openClaw(String)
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

    /// Preserve the identifiers used by shortcuts, UI automation and accessibility.
    var rowIdentifier: String {
        switch self {
        case .appearance, .chat, .sounds: "settings.\(storageKey)-row"
        default: "settings." + storageKey.replacingOccurrences(of: ":", with: ".")
        }
    }

    var storageKey: String {
        switch self {
        case .gateway: "gateway"
        case .appearance: "appearance"
        case .chat: "chat"
        case .notifications: "notifications"
        case .sounds: "sounds"
        case .deviceAccess: "device-access"
        case .proactivity: "proactivity-beta"
        case .openClaw(let id): "openclaw:\(id)"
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
        if storageKey.hasPrefix("openclaw:") {
            self = .openClaw(String(storageKey.dropFirst("openclaw:".count)))
            return
        }
        if storageKey.hasPrefix("more:"), SettingsDirectory.isSetupPage(String(storageKey.dropFirst("more:".count))) {
            self = .openClaw(String(storageKey.dropFirst("more:openclaw-".count)))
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

    func title(services: any AppServices, moreRows: [MoreRow] = []) -> String {
        switch self {
        case .gateway: "Gateway"
        case .appearance: AppearancePage.title
        case .chat: ChatSettingsPage.title
        case .notifications: "Notifications"
        case .sounds: SoundsHapticsPage.title
        case .deviceAccess: "Device Access"
        case .proactivity: DeviceWord.isMac ? "Proactivity" : ProactivityBetaPage.title
        case .openClaw(let id): SettingsSearch.openClawPages.first { $0.id == storageKey }?.label ?? id.capitalized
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
        case .openClaw(let id):
            switch id {
            case "models": "cpu"
            case "search": "globe"
            case "voice": "waveform"
            case "config": "slider.horizontal.3"
            case "approvals": "checkmark.shield"
            case "devices": "desktopcomputer"
            case "status": "gauge.with.dots.needle.67percent"
            case "labs": "flask"
            case "debug": "ant"
            case "about": "info.circle"
            case "secrets": "key"
            case "profile": "person.crop.square"
            case "memory-import": "square.and.arrow.down"
            case "portals": "globe"
            default: "gearshape"
            }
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
    static func defaultSection(for category: SettingsCategory) -> SettingsDestination {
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
        case .openClaw: SettingsNavigator.openClawCategory(of: storageKey) ?? .gateway
        case .passwords, .shopping, .providers, .keys, .billing: .accounts
        case .capabilities, .more: .tools
        case .about: .about
        }
    }

    /// Maps a `SettingsNavigator.openRoot` id to its owning sidebar section.
    static func section(forRootID id: String) -> SettingsDestination? {
        if id.hasPrefix("openclaw:") { return SettingsDestination(storageKey: id) }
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
    static func section(forRowID row: String) -> SettingsDestination? {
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
