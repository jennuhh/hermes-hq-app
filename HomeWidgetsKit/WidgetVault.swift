// [tile-widgets] Where the Home Screen widgets' data lives: generic-password items in the app's own default Keychain
// access group, as the bot faces for pushed alerts (Shared/PushFaces.swift). The widget extension lists that group in
// keychain-access-groups (TalkActivityWidget/HermesHQTalkActivity.entitlements), which every team profile allows, so
// this needs no App Group and no change at Apple. Readable after the first unlock, never synced, never backed up.
//
// The app writes the index, the pictures and the tasks; the extension only reads them, and writes one thing: what each
// placed widget is (its family, its size, its tile), so the app draws exactly the sizes that are on the Home Screen. The
// extension never reaches the gateway: a Sign in with Nous account's refresh token rotates on every use, and a second
// process renewing it unattended could sign the person out.
//
// Built into the app and the extension (project.yml), Foundation and Security only.

import Foundation
import Security

nonisolated enum WidgetVault {
    /// Every widget item's service starts with this; a sign-out takes them all (`removeAll`).
    static let prefix = "ai.hermes.hq.widget."

    /// A test run's own services (`WidgetVault.testPrefix` set by the unit tests), so a test never touches what the app
    /// on the same simulator wrote.
    nonisolated(unsafe) static var testPrefix: String? = nil

    static func service(_ name: String) -> String { (testPrefix ?? prefix) + name }

    private static func query(_ service: String, _ account: String?, group: String? = KeychainGroups.group(for: .widgets)) -> [String: Any] {
        var item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrSynchronizable as String: false]
        if let account { item[kSecAttrAccount as String] = account }
        if let group { item[kSecAttrAccessGroup as String] = group }
        return item
    }

    /// Writes `data` (an update when the item is there). False when Keychain refused it.
    @discardableResult
    static func write(_ data: Data, service: String, account: String) -> Bool {
        let item = query(service, account)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        let saved: Bool
        if status == errSecSuccess {
            saved = true
        } else if status == errSecItemNotFound {
            var add = item
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            saved = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        } else {
            saved = false
        }
        if saved, let legacy = KeychainGroups.legacyAppGroup(migratingTo: .widgets) {
            SecItemDelete(query(service, account, group: legacy) as CFDictionary)
        }
        return saved
    }

    static func read(service: String, account: String) -> Data? {
        var item = query(service, account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        if SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            return data
        }
        guard let legacy = KeychainGroups.legacyAppGroup(migratingTo: .widgets) else { return nil }
        var legacyItem = query(service, account, group: legacy)
        legacyItem[kSecReturnData as String] = true
        legacyItem[kSecMatchLimit as String] = kSecMatchLimitOne
        var legacyOut: CFTypeRef?
        guard SecItemCopyMatching(legacyItem as CFDictionary, &legacyOut) == errSecSuccess,
              let data = legacyOut as? Data else { return nil }
        var add = query(service, account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        if added == errSecSuccess || added == errSecDuplicateItem {
            SecItemDelete(query(service, account, group: legacy) as CFDictionary)
        }
        return data
    }

    /// The accounts (item names) kept under `service`.
    static func accounts(service: String) -> [String] {
        var names = Set<String>()
        func collect(in group: String?) {
            var all = query(service, nil, group: group)
            all[kSecReturnAttributes as String] = true
            all[kSecMatchLimit as String] = kSecMatchLimitAll
            var result: CFTypeRef?
            guard SecItemCopyMatching(all as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return }
            for item in items {
                if let account = item[kSecAttrAccount as String] as? String { names.insert(account) }
            }
        }
        collect(in: KeychainGroups.group(for: .widgets))
        if let legacy = KeychainGroups.legacyAppGroup(migratingTo: .widgets) {
            collect(in: legacy)
        }
        return Array(names)
    }

    static func delete(service: String, account: String) {
        SecItemDelete(query(service, account) as CFDictionary)
        if let legacy = KeychainGroups.legacyAppGroup(migratingTo: .widgets) {
            SecItemDelete(query(service, account, group: legacy) as CFDictionary)
        }
    }

    static func deleteAll(service: String) {
        SecItemDelete(query(service, nil) as CFDictionary)
        if let legacy = KeychainGroups.legacyAppGroup(migratingTo: .widgets) {
            SecItemDelete(query(service, nil, group: legacy) as CFDictionary)
        }
    }

    // MARK: Lock-screen preview preference (mirrored from NotificationPrefs.previews)

    static let previewsService = "previews"
    static let previewsAccount = "show"

    /// Mirrors `NotificationPrefs.previews` (Settings › Notifications › Show Previews) into the `.widgets`
    /// Keychain group so widgets and Live Activities can honor it without App Group `UserDefaults`.
    static func showPreviews() -> Bool {
        guard let data = read(service: service(previewsService), account: previewsAccount), data.count == 1 else {
            return true
        }
        return data[0] != 0
    }

    @discardableResult
    static func setShowPreviews(_ on: Bool) -> Bool {
        write(Data([on ? 1 : 0]), service: service(previewsService), account: previewsAccount)
    }

    // MARK: Codable items

    static func save<T: Encodable>(_ value: T, service: String, account: String, maxBytes: Int) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(value), data.count <= maxBytes else { return false }
        if read(service: service, account: account) == data { return true }
        return write(data, service: service, account: account)
    }

    static func load<T: Decodable>(_ type: T.Type, service: String, account: String, maxBytes: Int) -> T? {
        guard let data = read(service: service, account: account), data.count <= maxBytes else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }
}
