// Sealed alerts (port of the web app's ios/App/Shared/DispatchSeal.swift, build 240). Compiled into the app and the
// notification extension. The hermes-hq-push plugin seals each alert with a key this phone made and gave only to its
// own gateway (AES-256-GCM), so Apple and the push relay carry a box they can't open: the visible alert says only
// "Hermes HQ: New notification". Byte for byte as gateway-plugin/hermes-hq-push/push.py seals them (seal-vectors.json).
// Nothing here logs: alert words, keys and tokens never reach AppLog.

import CryptoKit
import Foundation
import Security

nonisolated enum PushSeal {
    static let aad = Data("dispatch-push seal v1".utf8)

    static func makeKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    /// Which key a box names: the first 8 bytes of the key's SHA-256, in hex.
    static func kid(_ key: Data) -> String { SHA256.hash(data: key).prefix(8).map { String(format: "%02x", $0) }.joined() }

    /// The payload inside a pushed seal and the matching key that opened it, or nil.
    static func openWithKey(_ userInfo: [AnyHashable: Any], keys: [Data]) -> (inner: [String: Any], key: Data)? {
        guard let seal = userInfo["seal"] as? [String: Any], (seal["v"] as? NSNumber)?.intValue == 1,
              let kid = seal["kid"] as? String, let box = (seal["box"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let key = keys.first(where: { self.kid($0) == kid }),
              let sealed = try? AES.GCM.SealedBox(combined: box),
              let plain = try? AES.GCM.open(sealed, using: SymmetricKey(data: key), authenticating: aad),
              let object = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else { return nil }
        return (object, key)
    }

    /// The payload inside a pushed seal, or nil: not sealed, sealed with a key this phone doesn't hold, or tampered with.
    static func open(_ userInfo: [AnyHashable: Any], keys: [Data]) -> [String: Any]? {
        openWithKey(userInfo, keys: keys)?.inner
    }

    /// Cryptographic proof written into `userInfo` after `NotificationOpener` decrypts a valid seal, so
    /// `PushPolicy.mayAnswer` can distinguish a validly opened sealed alert from an unsealed push delivered
    /// directly (e.g. `mutable-content: 0`) while seal keys exist.
    static let openedProofKey = "hq_seal_proof"

    static func proof(dispatch: [String: Any], key: Data) -> String {
        let account = dispatch["account"] as? String ?? ""
        let session = dispatch["session"] as? String ?? ""
        let request = dispatch["request"] as? String ?? ""
        let message = Data("hq-seal-opened-v1\n\(account)\n\(session)\n\(request)".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))
        return Data(mac).base64EncodedString()
    }

    static func verifyProof(in delivered: [AnyHashable: Any], keys: [Data]) -> Bool {
        guard let proofText = delivered[openedProofKey] as? String, !proofText.isEmpty,
              let dispatch = delivered["dispatch"] as? [String: Any] else { return false }
        let expected = Data(proofText.utf8)
        return keys.contains { key in
            let candidate = Data(proof(dispatch: dispatch, key: key).utf8)
            guard candidate.count == expected.count else { return false }
            var diff: UInt8 = 0
            for index in 0..<candidate.count { diff |= candidate[index] ^ expected[index] }
            return diff == 0
        }
    }

    /// A push as the app reads it: an opened seal's `aps` and `dispatch` in place of the seal, else as it came.
    static func opened(_ userInfo: [AnyHashable: Any], keys: [Data]) -> [AnyHashable: Any] {
        guard let inner = open(userInfo, keys: keys) else { return userInfo }
        var info = userInfo
        info["seal"] = nil
        for (key, value) in inner { info[key] = value }
        return info
    }

    /// What the extension shows from an opened alert.
    struct Alert: Equatable {
        var title = "", subtitle = "", body = "", thread = "", category = ""
        var relevance: Double?
    }

    /// Why a sealed push couldn't be opened: "noKey" when no key here names it, else "unreadable".
    static func failure(_ userInfo: [AnyHashable: Any], keys: [Data]) -> String {
        guard let kid = (userInfo["seal"] as? [String: Any])?["kid"] as? String, keys.contains(where: { self.kid($0) == kid }) else { return "noKey" }
        return "unreadable"
    }

    static func alert(_ inner: [String: Any]) -> Alert? {
        guard let aps = inner["aps"] as? [String: Any], let alert = aps["alert"] as? [String: Any] else { return nil }
        return Alert(title: alert["title"] as? String ?? "", subtitle: alert["subtitle"] as? String ?? "", body: alert["body"] as? String ?? "",
                     thread: aps["thread-id"] as? String ?? "", category: aps["category"] as? String ?? "",
                     relevance: (aps["relevance-score"] as? NSNumber)?.doubleValue)
    }
}

/// Role-scoped Keychain access groups derived from the process's entitled `keychain-access-groups`
/// (`$(AppIdentifierPrefix)$(HQ_APP_BUNDLE_ID)` and its `.push`, `.widgets`, `.share` siblings).
///
/// - `.app`: Main-app-only secrets (SSH keys, Portal, connectors, phone calls) and legacy pre-migration items.
/// - `.push`: PushSeal keys, alert diagnostics, bot faces, and bot/project mutes (NotificationService + TalkActivityWidget).
/// - `.widgets`: Widget snapshots, placements, and preview setting (TalkActivityWidget only).
/// - `.share`: `AccountVault` gateway sessions (ShareExtension only).
nonisolated enum KeychainGroups {
    enum Scope: String, CaseIterable, Sendable {
        case app = ""
        case push = ".push"
        case widgets = ".widgets"
        case share = ".share"
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var baseGroup: String?
    nonisolated(unsafe) private static var resolved: [Scope: String?] = [:]
    private static let probeService = "ai.hermes.hq.keychain-group-probe"

    /// Strips any known extension suffix (`.push`, `.widgets`, `.share`) to recover `<prefix><appBundleId>`.
    static func base(from rawGroup: String) -> String? {
        let trimmed = rawGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for suffix in [Scope.push.rawValue, Scope.widgets.rawValue, Scope.share.rawValue] {
            if trimmed.hasSuffix(suffix), trimmed.count > suffix.count {
                return String(trimmed.dropLast(suffix.count))
            }
        }
        return trimmed
    }

    /// Returns the entitled `kSecAttrAccessGroup` string for `scope`, or `nil` if this process is not entitled
    /// to it (e.g. an extension probing `.app`, or an unsigned simulator test runner).
    static func group(for scope: Scope) -> String? {
        lock.lock()
        if let cached = resolved[scope] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let base = discoverBase() else { return nil }
        let candidate = base + scope.rawValue
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: "check-\(scope.rawValue)",
            kSecAttrAccessGroup as String: candidate,
            kSecAttrSynchronizable as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(probe as CFDictionary, &out)
        if status == errSecMissingEntitlement {
            lock.lock()
            resolved[scope] = .some(nil)
            lock.unlock()
            return nil
        }
        lock.lock()
        resolved[scope] = .some(candidate)
        lock.unlock()
        return candidate
    }

    /// Applies `kSecAttrSynchronizable = false` and `kSecAttrAccessGroup` for `scope` when entitled.
    static func apply(_ scope: Scope, to query: inout [String: Any]) {
        query[kSecAttrSynchronizable as String] = false
        if let group = group(for: scope) {
            query[kSecAttrAccessGroup as String] = group
        }
    }

    /// Returns the legacy `.app` access group when running in a process entitled to both `.app` and `scope`
    /// (i.e. the main app), enabling transparent read-fallback and migration of pre-segregation Keychain items.
    static func legacyAppGroup(migratingTo scope: Scope) -> String? {
        guard scope != .app,
              let target = group(for: scope),
              let legacy = group(for: .app),
              target != legacy else { return nil }
        return legacy
    }

    private static func discoverBase() -> String? {
        lock.lock()
        if let cached = baseGroup {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let account = "probe-\(UUID().uuidString)"
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: Data([1]),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemAdd(item as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        let cleanup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        SecItemDelete(cleanup as CFDictionary)
        guard let attrs = result as? [String: Any],
              let raw = attrs[kSecAttrAccessGroup as String] as? String,
              let discovered = base(from: raw) else { return nil }
        lock.lock()
        baseGroup = discovered
        lock.unlock()
        return discovered
    }
}

/// The seal keys, one per gateway account this phone registered (PushPolicy.owner). Same Keychain service as the web app
/// (an update keeps registrations working), stored in the dedicated `.push` access group shared only with the
/// notification and Live Activity extensions; readable after first unlock (alerts arrive on a locked phone), never synced.
nonisolated enum PushSealKeys {
    static let service = "ai.hermes.ios.push-seal"

    private static func baseQuery(_ account: String? = nil, group: String? = KeychainGroups.group(for: .push)) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrSynchronizable as String: false]
        if let account { q[kSecAttrAccount as String] = account }
        if let group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    /// This account's key, made on first use. Nil only if Keychain refuses (the registration then goes without one).
    static func key(for account: String) -> Data? {
        if let existing = read(account) { return existing }
        let key = PushSeal.makeKey()
        var add = baseQuery(account)
        add[kSecValueData as String] = key
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem { return read(account) }
        return status == errSecSuccess ? key : nil
    }

    static func all() -> [Data] {
        migrateLegacyKeysIfNeeded()
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
        return (result as? [Data]) ?? []
    }

    /// Keychain can't be read yet (the phone hasn't been unlocked since it started).
    static func locked() -> Bool {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecInteractionNotAllowed
    }

    static func remove(_ account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
        if let legacy = KeychainGroups.legacyAppGroup(migratingTo: .push) {
            SecItemDelete(baseQuery(account, group: legacy) as CFDictionary)
        }
    }

    private static func read(_ account: String) -> Data? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data, data.count == 32 {
            return data
        }
        guard let legacy = KeychainGroups.legacyAppGroup(migratingTo: .push) else { return nil }
        var legacyQuery = baseQuery(account, group: legacy)
        legacyQuery[kSecReturnData as String] = true
        legacyQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        var legacyOut: CFTypeRef?
        guard SecItemCopyMatching(legacyQuery as CFDictionary, &legacyOut) == errSecSuccess,
              let data = legacyOut as? Data, data.count == 32 else { return nil }
        var add = baseQuery(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        if added == errSecSuccess || added == errSecDuplicateItem {
            SecItemDelete(baseQuery(account, group: legacy) as CFDictionary)
        }
        return data
    }

    private static func migrateLegacyKeysIfNeeded() {
        guard let legacy = KeychainGroups.legacyAppGroup(migratingTo: .push) else { return }
        var query = baseQuery(group: legacy)
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let items = out as? [[String: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  let data = item[kSecValueData as String] as? Data, data.count == 32 else { continue }
            var add = baseQuery(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecSuccess || status == errSecDuplicateItem {
                SecItemDelete(baseQuery(account, group: legacy) as CFDictionary)
            }
        }
    }
}

/// What the notification extension did with each push, as counts (Settings › Notifications shows them): opened; no key
/// here; Keychain still locked after a restart; unreadable; not sealed; out of time; opened without a saved face. Counts
/// and the last time only, never a payload. Same Keychain item as the web app (`ai.hermes.ios.push-diagnostics`).
nonisolated enum PushAlertDiagnostics {
    static let service = "ai.hermes.ios.push-diagnostics"
    private static func item(group: String? = KeychainGroups.group(for: .push)) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "counts", kSecAttrSynchronizable as String: false]
        if let group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    /// Pure: `counts` with one more `outcome` at `at` (ms since 1970).
    static func adding(_ outcome: String, at: Double, to counts: [String: Double]) -> [String: Double] {
        var next = counts
        next[outcome, default: 0] += 1
        next[outcome + "LastAt"] = at
        return next
    }

    static func merged(_ a: [String: Double], _ b: [String: Double]) -> [String: Double] {
        a.merging(b) { old, new in old > 1_000_000_000 || new > 1_000_000_000 ? max(old, new) : old + new }
    }

    static func counts() -> [String: Double] {
        var query = item()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
           let counts = try? JSONDecoder().decode([String: Double].self, from: data) {
            return counts
        }
        guard let legacy = KeychainGroups.legacyAppGroup(migratingTo: .push) else { return [:] }
        var legacyQuery = item(group: legacy)
        legacyQuery[kSecReturnData as String] = true
        legacyQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        var legacyResult: CFTypeRef?
        guard SecItemCopyMatching(legacyQuery as CFDictionary, &legacyResult) == errSecSuccess,
              let data = legacyResult as? Data,
              let counts = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        var add = item()
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        if added == errSecSuccess || added == errSecDuplicateItem {
            SecItemDelete(item(group: legacy) as CFDictionary)
        }
        return counts
    }

    private static var pending: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("dispatch-alert-diagnostics.json")
    }

    static func record(_ outcome: String) {
        let now = Date().timeIntervalSince1970 * 1000
        var waiting: [String: Double] = [:]
        if let pending, let data = try? Data(contentsOf: pending) { waiting = (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:] }
        let next = merged(counts(), adding(outcome, at: now, to: waiting))
        guard let data = try? JSONEncoder().encode(next) else { return }
        let target = item()
        var status = SecItemUpdate(target as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = target
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status == errSecSuccess { if let pending { try? FileManager.default.removeItem(at: pending) }; return }
        // Locked: kept for later in a file readable before the first unlock (it holds only counts).
        if let pending, let saved = try? JSONEncoder().encode(adding(outcome, at: now, to: waiting)) {
            try? saved.write(to: pending, options: [.atomic, .noFileProtection])
        }
    }
}
