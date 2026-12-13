import CryptoKit
import Foundation
import Security
import WebKit

/// Preserve queries, fragments, scheme and port. Only a bare origin and its root slash are equivalent.
nonisolated enum PreviewAddress {
    static func same(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> String {
            guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
            c.scheme = c.scheme?.lowercased()
            c.host = c.host?.lowercased()
            if c.path.isEmpty { c.path = "/" }
            return c.string ?? url.absoluteString
        }
        return key(a) == key(b)
    }

    static func restorable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.absoluteString.utf8.count <= 4096 else { return false }
        return true
    }
}

/// A snapshot contains addresses, never page contents, credentials or screenshots. Pins belong to
/// one profile. Only explicit user actions may add/remove a pin, even if two windows show it.
nonisolated struct PreviewHistory: Codable, Equatable, Sendable {
    struct Scope: Codable, Equatable, Sendable {
        let profile: String
        let chat: String?
    }
    struct Group: Codable, Equatable, Sendable {
        let scope: Scope
        var pages: [URL]
        var active: URL?
    }
    var pins: [String: [URL]] = [:]
    var groups: [Group] = []

    func restore(_ scope: Scope, limit: Int) -> (pages: [URL], active: URL?) {
        let group = groups.first { $0.scope == scope }
        var pages = pins[scope.profile] ?? []
        for url in group?.pages ?? [] where !pages.contains(where: { PreviewAddress.same($0, url) }) {
            pages.append(url)
        }
        var visible = Array(pages.prefix(max(0, limit)))
        // A pin from another chat can displace a background tab, but keep the selected page.
        if let active = group?.active,
           let match = pages.first(where: { PreviewAddress.same($0, active) }) {
            if !visible.contains(match), visible.count > (pins[scope.profile]?.count ?? 0) {
                visible[visible.count - 1] = match
            }
            if visible.contains(match) { return (visible, match) }
        }
        return (visible, nil)
    }

    mutating func save(_ scope: Scope, pages: [URL], active: URL?) {
        guard scope.chat != nil else { return } // A draft never borrows another draft's tabs.
        let saved = pages.filter(PreviewAddress.restorable)
        let selected = active.flatMap { PreviewAddress.restorable($0) ? $0 : nil }
        if let first = groups.first, first.scope == scope, first.pages == saved, first.active == selected { return }
        groups.removeAll { $0.scope == scope }
        if !saved.isEmpty || selected != nil {
            groups.insert(Group(scope: scope, pages: saved, active: selected), at: 0)
            if groups.count > 32 { groups.removeLast() }
        }
    }

    mutating func pin(_ url: URL, profile: String, enabled: Bool) {
        guard PreviewAddress.restorable(url) else { return }
        var list = pins[profile] ?? []
        list.removeAll { PreviewAddress.same($0, url) }
        if enabled {
            list.insert(url, at: 0)
            for i in groups.indices where groups[i].scope.profile == profile {
                groups[i].pages.removeAll { PreviewAddress.same($0, url) }
            }
        }
        pins[profile] = list.isEmpty ? nil : list
    }

    mutating func remove(profile: String, chat: String? = nil) {
        groups.removeAll { $0.scope.profile == profile && (chat == nil || $0.scope.chat == chat) }
        if chat == nil { pins[profile] = nil }
    }
}

/// Account-local, device-only Keychain storage. Serialize writes off the UI thread and preserve
/// the previous item if a write fails. Do not persist addresses in preferences or log them.
@MainActor final class PreviewWorkspace {
    private let account: String
    private var cached: PreviewHistory?
    private(set) var active = true
    private static let io = DispatchQueue(label: "hq.preview.workspace", qos: .utility)

    init(account: String) { self.account = account }

    var history: PreviewHistory {
        get {
            if let cached { return cached }
            let account = account
            let value = Self.io.sync { Self.read(account) }
            cached = value
            return value
        }
        set {
            guard active, cached != newValue else { return }
            cached = newValue
            let account = account
            Self.io.async { Self.write(newValue, account: account) }
        }
    }

    func stop() { active = false }

    static func purge(account: String) {
        io.async { SecItemDelete(query(account) as CFDictionary) }
        WKWebsiteDataStore.remove(forIdentifier: storeID(account)) { _ in }
    }

    nonisolated static func storeID(_ account: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(("preview/" + account).utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private nonisolated static func query(_ account: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                               kSecAttrService as String: AppIdentity.current.bundleId + ".preview.tabs",
                               kSecAttrAccount as String: storeID(account).uuidString]
        KeychainGroups.apply(.app, to: &q)
        return q
    }

    private nonisolated static func read(_ account: String) -> PreviewHistory {
        var q = query(account)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let history = try? JSONDecoder().decode(PreviewHistory.self, from: data) else { return PreviewHistory() }
        return history
    }

    private nonisolated static func write(_ history: PreviewHistory, account: String) {
        guard let data = try? JSONEncoder().encode(history) else { return }
        var q = query(account)
        let change = [kSecValueData as String: data]
        if SecItemUpdate(q as CFDictionary, change as CFDictionary) == errSecItemNotFound {
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecValueData as String] = data
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}
