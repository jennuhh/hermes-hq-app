// [ui-prefs-sync] Bidirectional sync of model favorites, model lists (visibility), collapsed providers, and model
// presets between Hermes HQ and the native Hermes apps (Hermes Desktop & Webapp, `NousResearch/hermes-agent` v0.23.6).
//
// Upstream Hermes Desktop and Webapp share one machine-level JSON file (`<HERMES_ROOT>/ui-preferences.json`), kept in
// lockstep by `hermes_cli/ui_preferences.py` (served via `GET`/`PATCH /api/ui-preferences` on the `webapp` surface:
// Hermes Cloud and gateways with `webapp.enabled: true`) and `apps/desktop/electron/ui-preferences.ts` (direct disk
// access on the machine running Hermes Desktop, synchronized via the `<store>.lock` directory lock).
//
// This module implements:
// - `UiPreferencesMerge`: upstream's exact 3-way list and record rebase (`apps/desktop/src/lib/ui-preferences/merge.ts`),
//   also shared by `SettingsSync` so concurrent add/remove edits never drop an addition or exclusion.
// - `DesktopModelVisibility`: upstream's exact model-family collapsing and allowlist+known-snapshot resolution
//   (`apps/desktop/src/store/model-visibility.ts`), translated bidirectionally to/from HQ's `ProviderPrefs`.
// - `UiPreferencesFileStore`: byte-compatible reader/writer with the `<store>.lock` directory lock, stale-lock recovery,
//   corrupt-file backup, `0600` atomic rename, and full preservation of unrelated Desktop keys.
// - `UiPreferencesSync`: coordinates gateway HTTP (`/api/ui-preferences`) and optional local-file (`~/.hermes`) channels
//   with `ModelPrefs`, `ProviderPrefsStore`, `ModelCatalogCache`, and `GatewaySync`.

import CryptoKit
import Foundation

// MARK: - Keys & Snapshot

nonisolated enum UiPreferencesKeys {
    static let favoriteModels = "hermes.desktop.favorite-models"
    static let visibleModels = "hermes.desktop.visible-models"
    static let knownModels = "hermes.desktop.known-models"
    static let collapsedProviders = "hermes.desktop.collapsed-providers"
    static let modelPresets = "hermes.desktop.model-presets"

    static let managed: [String] = [
        favoriteModels,
        visibleModels,
        knownModels,
        collapsedProviders,
        modelPresets,
    ]

    static let allowedPrefixes = ["hermes.desktop.", "hermes-desktop-", "hermes-onboarding-"]
}

nonisolated struct UiPreferencesSnapshot: Sendable, Equatable {
    var exists: Bool
    var generation: String
    var revision: Int
    var values: [String: String]

    static let missing = UiPreferencesSnapshot(exists: false, generation: "", revision: 0, values: [:])

    init(exists: Bool, generation: String = "", revision: Int = 0, values: [String: String] = [:]) {
        self.exists = exists
        self.generation = generation
        self.revision = revision
        self.values = values
    }

    init?(json: JSONValue) {
        guard let obj = json.object else { return nil }
        let exists = obj["exists"]?.bool ?? true
        let revision = obj["revision"]?.int ?? 0
        let generation = obj["generation"]?.string ?? ""
        var vals: [String: String] = [:]
        for (k, v) in obj["values"]?.object ?? [:] {
            if let s = v.string { vals[k] = s }
        }
        self.init(exists: exists, generation: generation, revision: revision, values: vals)
    }
}

// MARK: - 3-Way Merge (upstream apps/desktop/src/lib/ui-preferences/merge.ts)

nonisolated enum UiPreferencesMerge {
    /// Unions two ordered string lists without duplicates (`primary` order first, then unseen items from `secondary`).
    static func unionList(primary: [String], secondary: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in primary + secondary where !item.isEmpty && seen.insert(item).inserted {
            out.append(item)
        }
        return out
    }

    /// Three-way list merge matching upstream `rebaseList`: removals from EITHER `theirs` or `mine` relative to `base`
    /// take effect, and additions from BOTH survive. Order follows `mine` unless only `theirs` reordered `base`.
    static func rebaseList(base: [String], theirs: [String], mine: [String]) -> [String] {
        let baseSet = Set(base)
        let theirsSet = Set(theirs)
        let mineSet = Set(mine)

        func reordered(_ list: [String]) -> Bool {
            let projected = list.filter { baseSet.contains($0) }
            let listSet = Set(list)
            let baseProjected = base.filter { listSet.contains($0) }
            return projected != baseProjected
        }

        let (first, second) = reordered(theirs) && !reordered(mine) ? (theirs, mine) : (mine, theirs)
        let removed = Set(base.filter { !theirsSet.contains($0) || !mineSet.contains($0) })

        var seen = Set<String>()
        var out: [String] = []
        for item in first where !removed.contains(item) && seen.insert(item).inserted {
            out.append(item)
        }
        for item in second where !seen.contains(item) && !baseSet.contains(item) && seen.insert(item).inserted {
            out.append(item)
        }
        return out
    }

    /// Three-way JSON object merge matching upstream `rebaseRecord`: properties changed or deleted in `mine` relative
    /// to `base` override `theirs`; untouched properties inherit `theirs`.
    static func rebaseRecord(base: [String: JSONValue], theirs: [String: JSONValue], mine: [String: JSONValue]) -> [String: JSONValue] {
        var result = theirs
        for key in Set(base.keys).union(mine.keys) {
            if base[key] != mine[key] {
                if let mineValue = mine[key] {
                    result[key] = mineValue
                } else {
                    result.removeValue(forKey: key)
                }
            }
        }
        return result
    }

    /// Rebases a JSON-encoded list or record string from `base` onto `theirs` keeping `mine`'s changes.
    static func rebaseJSONString(base: String?, theirs: String?, mine: String?) -> String? {
        if theirs == base { return mine }
        func parse(_ raw: String?) -> JSONValue? {
            guard let raw else { return .null }
            return try? JSONValue.parse(Data(raw.utf8))
        }
        guard let b = parse(base), let t = parse(theirs), let m = parse(mine) else { return mine }
        let nonNull = [b, t, m].first { !$0.isNull }
        guard let shape = nonNull else { return mine }

        if shape.array != nil {
            guard (b.isNull || b.array != nil), (t.isNull || t.array != nil), (m.isNull || m.array != nil) else { return mine }
            let bl = (b.array ?? []).compactMap(\.string)
            let tl = (t.array ?? []).compactMap(\.string)
            let ml = (m.array ?? []).compactMap(\.string)
            let merged = rebaseList(base: bl, theirs: tl, mine: ml)
            if mine == nil && merged.isEmpty { return nil }
            return encodeStringArray(merged)
        }
        if shape.object != nil {
            guard (b.isNull || b.object != nil), (t.isNull || t.object != nil), (m.isNull || m.object != nil) else { return mine }
            let merged = rebaseRecord(base: b.object ?? [:], theirs: t.object ?? [:], mine: m.object ?? [:])
            if mine == nil && merged.isEmpty { return nil }
            return encodeJSONObject(merged)
        }
        return mine
    }

    static func decodeStringArray(_ raw: String?) -> [String]? {
        guard let raw, let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        return parsed.compactMap { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// Decodes a string array allowing empty-model sentinel entries (`"provider::"`).
    static func decodeVisibilitySet(_ raw: String?) -> Set<String>? {
        guard let raw, let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        return Set(parsed.compactMap { $0 as? String }.filter { !$0.isEmpty })
    }

    static func encodeStringArray(_ items: [String]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: items),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    static func encodeJSONObject(_ object: [String: JSONValue]) -> String? {
        guard let data = try? JSONValue.object(object).encoded(),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }
}

// MARK: - Desktop Model Visibility Translation (upstream apps/desktop/src/store/model-visibility.ts)

nonisolated enum DesktopModelVisibility {
    static let defaultVisiblePerProvider = 50

    struct ModelFamily: Hashable, Sendable {
        var id: String
        var fastId: String?
    }

    static func key(_ provider: String, _ model: String) -> String { "\(provider)::\(model)" }
    static func emptyProviderSentinel(_ provider: String) -> String { "\(provider)::" }
    static func isProviderSentinel(_ key: String) -> Bool { key.hasSuffix("::") }

    static func split(_ key: String) -> (provider: String, model: String)? {
        guard let at = key.range(of: "::"), at.lowerBound > key.startIndex else { return nil }
        return (String(key[..<at.lowerBound]), String(key[at.upperBound...]))
    }

    /// Mirrors upstream `collapseModelFamilies`: collapses `…-fast` and `…-YYYYMMDD` into their base family when the
    /// base model is present in the same provider row.
    static func collapseModelFamilies(_ models: [String]) -> [ModelFamily] {
        let present = Set(models)
        var families: [ModelFamily] = []
        var consumed = Set<String>()
        for model in models {
            if consumed.contains(model) { continue }
            if let base = stripFastSuffix(model), present.contains(base) { continue }
            if let base = stripDateSuffix(model), present.contains(base) { continue }
            let fast = "\(model)-fast"
            let hasFast = present.contains(fast)
            families.append(ModelFamily(id: model, fastId: hasFast ? fast : nil))
            consumed.insert(model)
            if hasFast { consumed.insert(fast) }
        }
        return families
    }

    /// Maps an arbitrary catalog model id to its collapsed family id inside `present`.
    static func familyId(for model: String, in present: Set<String>) -> String {
        if let base = stripFastSuffix(model), present.contains(base) { return base }
        if let base = stripDateSuffix(model), present.contains(base) { return base }
        return model
    }

    private static func stripFastSuffix(_ model: String) -> String? {
        guard model.count > 5 else { return nil }
        let tail = model.suffix(5)
        guard tail.caseInsensitiveCompare("-fast") == .orderedSame else { return nil }
        return String(model.dropLast(5))
    }

    private static func stripDateSuffix(_ model: String) -> String? {
        guard model.count > 9 else { return nil }
        let idx = model.index(model.endIndex, offsetBy: -9)
        guard model[idx] == "-" else { return nil }
        let digits = model[model.index(after: idx)...]
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return String(model[..<idx])
    }

    /// Curated default visible keys before user customization (first 50 collapsed families per provider).
    static func defaultVisibleKeys(providers: [ModelProviderRow]) -> Set<String> {
        var out = Set<String>()
        for provider in providers {
            for family in collapseModelFamilies(provider.models).prefix(defaultVisiblePerProvider) {
                out.insert(key(provider.slug, family.id))
            }
        }
        return out
    }

    /// Mirrors upstream `resolveVisibleKeys`: returns the working set (sentinels preserved).
    static func resolveVisibleKeys(stored: Set<String>?, providers: [ModelProviderRow], known: Set<String>?) -> Set<String> {
        guard let stored else { return defaultVisibleKeys(providers: providers) }
        if stored.isEmpty { return [] }
        var next = stored
        for provider in providers {
            let prefix = "\(provider.slug)::"
            let lowerPrefix = "\(ProviderPrefs.providerKey(provider.slug))::"
            let hasSentinel = stored.contains { entry in
                isProviderSentinel(entry) && (entry == prefix || entry.lowercased() == lowerPrefix)
            }
            if hasSentinel { continue }
            let hasStoredProvider = stored.contains { entry in
                !isProviderSentinel(entry) && (entry.hasPrefix(prefix) || entry.lowercased().hasPrefix(lowerPrefix))
            }
            let defaults = collapseModelFamilies(provider.models).prefix(defaultVisiblePerProvider)
            if !hasStoredProvider {
                for family in defaults { next.insert(key(provider.slug, family.id)) }
            } else if let known {
                let lowerKnown = Set(known.map(ModelPrefs.lowercasedKey))
                for family in defaults {
                    let k = key(provider.slug, family.id)
                    if !known.contains(k) && !lowerKnown.contains(ModelPrefs.lowercasedKey(k)) {
                        next.insert(k)
                    }
                }
            }
        }
        return next
    }

    /// Translates Desktop's `(visible-models, known-models)` into HQ's `ProviderPrefs` (`hidden` and `isOff`), preserving
    /// custom names, extras, and hidden entries for providers absent from both `providers` and `visible`.
    static func applyToProviderPrefs(visible: Set<String>?, known: Set<String>?, previousVisible: Set<String>?,
                                     providers: [ModelProviderRow], prefs: inout ProviderPrefs) {
        guard let visible else { return }
        let resolved = resolveVisibleKeys(stored: visible, providers: providers, known: known)
        let resolvedLower = Set(resolved.map(ModelPrefs.lowercasedKey))

        // First apply sentinel changes for providers not in the current catalog.
        let newSentinels = Set(visible.compactMap { entry -> String? in
            guard isProviderSentinel(entry), let parts = split(entry) else { return nil }
            return ProviderPrefs.providerKey(parts.provider)
        })
        let oldSentinels = Set((previousVisible ?? []).compactMap { entry -> String? in
            guard isProviderSentinel(entry), let parts = split(entry) else { return nil }
            return ProviderPrefs.providerKey(parts.provider)
        })
        let activeProvidersInVisible = Set(visible.compactMap { entry -> String? in
            guard !isProviderSentinel(entry), let parts = split(entry) else { return nil }
            return ProviderPrefs.providerKey(parts.provider)
        })
        for slug in newSentinels { prefs.setOff(true, provider: slug) }
        for slug in oldSentinels.subtracting(newSentinels) { prefs.setOff(false, provider: slug) }
        for slug in activeProvidersInVisible where !newSentinels.contains(slug) { prefs.setOff(false, provider: slug) }

        // Then reconcile every provider present in the loaded catalog.
        for provider in providers {
            let pKey = ProviderPrefs.providerKey(provider.slug)
            if newSentinels.contains(pKey) {
                prefs.setOff(true, provider: pKey)
                continue
            }
            prefs.setOff(false, provider: pKey)
            let present = Set(provider.models)
            for model in provider.models {
                let fam = familyId(for: model, in: present)
                let k = key(provider.slug, fam)
                let shown = resolved.contains(k) || resolvedLower.contains(ModelPrefs.lowercasedKey(k))
                prefs.setHidden(!shown, provider: pKey, model: model)
            }
        }
    }

    /// Exports HQ's `ProviderPrefs` (`hidden` and `isOff`) into Desktop's `(visible-models, known-models)` sets.
    /// Returns `visible: nil` when neither Desktop nor HQ has customized visibility yet.
    static func exportFromProviderPrefs(prefs: ProviderPrefs, providers: [ModelProviderRow],
                                        existingVisible: Set<String>?, existingKnown: Set<String>?) -> (visible: Set<String>?, known: Set<String>?) {
        if existingVisible == nil && prefs.hidden.isEmpty {
            return (nil, existingKnown)
        }
        var nextVisible = existingVisible ?? defaultVisibleKeys(providers: providers)
        var nextKnown = existingKnown ?? Set<String>()

        let catalogSlugs = Set(providers.map { ProviderPrefs.providerKey($0.slug) })
        // Preserve off-provider sentinels for providers not in the loaded catalog, and clear sentinels for turned-on ones.
        let offSlugs = prefs.offProviders
        for entry in Array(nextVisible) where isProviderSentinel(entry) {
            if let parts = split(entry) {
                let pKey = ProviderPrefs.providerKey(parts.provider)
                if !catalogSlugs.contains(pKey) && !offSlugs.contains(pKey) {
                    nextVisible.remove(entry)
                }
            }
        }
        for slug in offSlugs where !catalogSlugs.contains(slug) {
            nextVisible = nextVisible.filter { entry in
                guard let parts = split(entry) else { return true }
                return ProviderPrefs.providerKey(parts.provider) != slug
            }
            nextVisible.insert(emptyProviderSentinel(slug))
        }

        for provider in providers {
            let slug = provider.slug
            let pKey = ProviderPrefs.providerKey(slug)
            let families = collapseModelFamilies(provider.models)
            for fam in families {
                nextKnown.insert(key(slug, fam.id))
            }
            // Rebuild this provider's visibility entries from scratch.
            nextVisible = nextVisible.filter { entry in
                guard let parts = split(entry) else { return true }
                return ProviderPrefs.providerKey(parts.provider) != pKey
            }
            if prefs.isOff(slug) {
                nextVisible.insert(emptyProviderSentinel(slug))
                continue
            }
            let visibleFamilies = families.filter { fam in
                if !prefs.isHidden(provider: slug, model: fam.id) { return true }
                if let fastId = fam.fastId, !prefs.isHidden(provider: slug, model: fastId) { return true }
                return false
            }
            if visibleFamilies.isEmpty && !families.isEmpty {
                nextVisible.insert(emptyProviderSentinel(slug))
            } else {
                for fam in visibleFamilies {
                    nextVisible.insert(key(slug, fam.id))
                }
            }
        }
        return (nextVisible, nextKnown.isEmpty ? nil : nextKnown)
    }
}

// MARK: - On-Disk Store (upstream hermes_cli/ui_preferences.py & apps/desktop/electron/ui-preferences.ts)

nonisolated enum UiPreferencesFileError: Error, Equatable {
    case invalidKey(String)
    case storeFull
    case busy
    case unreadable
}

nonisolated enum UiPreferencesFileStore {
    static let fileName = "ui-preferences.json"
    static let maxKeyChars = 256
    static let maxValueChars = 256 * 1024
    static let maxKeys = 512
    static let maxTotalChars = 2 * 1024 * 1024
    static let lockWaitSeconds: TimeInterval = 3.0
    static let lockStaleSeconds: TimeInterval = 10.0
    static let lockPollMicroseconds: useconds_t = 20_000

    /// Resolves `<HERMES_ROOT>/ui-preferences.json` using upstream's exact profile-root rule:
    /// a profile home (`<root>/profiles/<name>`) maps to `<root>/ui-preferences.json`.
    static func storeFile(for url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if standardized.lastPathComponent == fileName {
            return standardized
        }
        let parent = standardized.deletingLastPathComponent()
        let root: URL = parent.lastPathComponent.lowercased() == "profiles"
            ? parent.deletingLastPathComponent()
            : standardized
        return root.resolvingSymlinksInPath().appending(path: fileName)
    }

    struct FileStat: Equatable, Sendable {
        var mtime: TimeInterval
        var size: Int64
    }

    /// Cheap stat check used to skip re-reading `ui-preferences.json` when unchanged.
    static func stat(at fileURL: URL) -> FileStat? {
        let resolved = fileURL.resolvingSymlinksInPath().path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
              let modified = attrs[.modificationDate] as? Date else {
            return nil
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return FileStat(mtime: modified.timeIntervalSince1970, size: size)
    }

    static func read(at fileURL: URL) throws -> UiPreferencesSnapshot {
        try readRaw(at: fileURL).snapshot
    }

    private static func readRaw(at fileURL: URL) throws -> (snapshot: UiPreferencesSnapshot, corrupt: Bool) {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
            return (.missing, false)
        } catch let err as NSError where err.domain == NSPOSIXErrorDomain && err.code == Int(ENOENT) {
            return (.missing, false)
        } catch {
            throw UiPreferencesFileError.busy
        }
        // Strip UTF-8 BOM if written by another platform.
        let cleanData: Data
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
            cleanData = data.dropFirst(3)
        } else {
            cleanData = data
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: cleanData) as? [String: Any] else {
            return (.missing, true)
        }
        let revision = parsed["revision"] as? Int ?? 0
        let generation = parsed["generation"] as? String ?? ""
        var values: [String: String] = [:]
        if let rawValues = parsed["values"] as? [String: Any] {
            for (k, v) in rawValues {
                if let s = v as? String { values[k] = s }
            }
        }
        return (UiPreferencesSnapshot(exists: true, generation: generation, revision: revision, values: values), false)
    }

    /// Merges `changes` per key (`nil` deletes; `seed == true` only adds absent keys) under the shared `<store>.lock`
    /// directory lock and lands atomically with `0600` permissions. Preserves every unrelated key untouched.
    static func write(changes: [String: String?], seed: Bool = false, at fileURL: URL) throws -> UiPreferencesSnapshot {
        for (key, value) in changes {
            guard key.count <= maxKeyChars,
                  UiPreferencesKeys.allowedPrefixes.contains(where: { key.hasPrefix($0) }) else {
                throw UiPreferencesFileError.invalidKey(key)
            }
            if let value, value.count > maxValueChars {
                throw UiPreferencesFileError.invalidKey(key)
            }
        }
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        return try withStoreLock(at: fileURL) { stillOurs in
            let (current, corrupt) = try readRaw(at: fileURL)
            var values = current.values
            for (key, value) in changes {
                if seed {
                    if let value, values[key] == nil { values[key] = value }
                } else if let value {
                    values[key] = value
                } else {
                    values.removeValue(forKey: key)
                }
            }
            let totalChars = values.reduce(0) { $0 + $1.key.count + $1.value.count }
            guard values.count <= maxKeys && totalChars <= maxTotalChars else {
                throw UiPreferencesFileError.storeFull
            }
            if values == current.values && (current.exists || values.isEmpty) {
                return current
            }
            let revision = current.revision + 1
            let generation = current.generation.isEmpty ? randomHex(bytes: 8) : current.generation
            guard stillOurs() else { throw UiPreferencesFileError.busy }

            if corrupt {
                let backup = fileURL.deletingLastPathComponent()
                    .appending(path: "\(fileURL.lastPathComponent).corrupt-\(Int64(Date().timeIntervalSince1970 * 1000))")
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }

            let payload: [String: Any] = [
                "version": 1,
                "generation": generation,
                "revision": revision,
                "values": values,
            ]
            let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            let tmp = dir.appending(path: ".\(fileURL.lastPathComponent).tmp-\(randomHex(bytes: 6))")
            try encoded.write(to: tmp, options: [])
            _ = chmod(tmp.path, 0o600)
            guard Darwin.rename(tmp.path, fileURL.path) == 0 else {
                try? FileManager.default.removeItem(at: tmp)
                throw UiPreferencesFileError.busy
            }
            return UiPreferencesSnapshot(exists: true, generation: generation, revision: revision, values: values)
        }
    }

    private static let processLock = NSLock()

    private static func withStoreLock<T>(at fileURL: URL, _ body: (() -> Bool) throws -> T) throws -> T {
        let lockDir = fileURL.deletingLastPathComponent().appending(path: "\(fileURL.lastPathComponent).lock")
        let ownerFile = lockDir.appending(path: "owner")
        let token = "\(ProcessInfo.processInfo.processIdentifier)-\(randomHex(bytes: 8))"
        let deadline = Date().timeIntervalSinceReferenceDate + lockWaitSeconds

        func owns() -> Bool {
            (try? String(contentsOf: ownerFile, encoding: .utf8)) == token
        }

        func breakIfStale() {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: lockDir.path),
                  let modified = attrs[.modificationDate] as? Date else {
                return
            }
            guard Date().timeIntervalSince(modified) > lockStaleSeconds else { return }
            try? FileManager.default.removeItem(at: ownerFile)
            _ = Darwin.rmdir(lockDir.path)
        }

        return try processLock.withLock {
            while true {
                if Darwin.mkdir(lockDir.path, 0o700) == 0 {
                    break
                }
                if errno == EEXIST {
                    breakIfStale()
                    if Date().timeIntervalSinceReferenceDate > deadline {
                        throw UiPreferencesFileError.busy
                    }
                    usleep(lockPollMicroseconds)
                    continue
                }
                throw UiPreferencesFileError.busy
            }
            defer {
                if owns() {
                    try? FileManager.default.removeItem(at: ownerFile)
                    _ = Darwin.rmdir(lockDir.path)
                }
            }
            try token.write(to: ownerFile, atomically: false, encoding: .utf8)
            return try body(owns)
        }
    }

    private static func randomHex(bytes: Int) -> String {
        var raw = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &raw)
        return raw.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Mac Security-Scoped Folder Bookmark

/// Stores the Mac app's user-granted folder access to `~/.hermes` so the sandboxed Mac Catalyst app can sync directly
/// with Hermes Desktop's `ui-preferences.json` even on non-webapp gateways (`hermes serve` port 9119).
@MainActor final class HermesDesktopFolderAccess {
    static let shared = HermesDesktopFolderAccess()
    static let didChange = Notification.Name("hq.uiPrefs.desktopFolderDidChange")

    nonisolated private static let bookmarkKey = "hq.uiPrefs.desktopFolderBookmark"
    private static let pathKey = "hq.uiPrefs.desktopFolderPath"
    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isConnected: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }

    var displayPath: String? {
        guard isConnected else { return nil }
        return defaults.string(forKey: Self.pathKey)
    }

    /// Saves a folder picked by the user (typically `~/.hermes`). Returns the resolved `ui-preferences.json` display path.
    @discardableResult
    func connect(folderURL: URL) throws -> String {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }
        let bookmark: Data
        #if targetEnvironment(macCatalyst)
        do {
            bookmark = try folderURL.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            bookmark = try folderURL.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        #else
        bookmark = try folderURL.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        let resolvedFile = UiPreferencesFileStore.storeFile(for: folderURL)
        let shown = Self.abbreviateHome(resolvedFile.deletingLastPathComponent().path)
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        defaults.set(shown, forKey: Self.pathKey)
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return shown
    }

    func disconnect() {
        defaults.removeObject(forKey: Self.bookmarkKey)
        defaults.removeObject(forKey: Self.pathKey)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Resolves the bookmarked folder, activates security scope, and runs `work` on the resolved `ui-preferences.json` URL.
    nonisolated func withStoreFile<T>(_ work: (URL) throws -> T) throws -> T? {
        guard let bookmark = defaults.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        let folder: URL
        #if targetEnvironment(macCatalyst)
        do {
            folder = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            folder = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        #else
        folder = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        #endif
        let accessed = folder.startAccessingSecurityScopedResource()
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
        if stale {
            #if targetEnvironment(macCatalyst)
            if let refreshed = try? folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                defaults.set(refreshed, forKey: Self.bookmarkKey)
            }
            #endif
        }
        let file = UiPreferencesFileStore.storeFile(for: folder)
        return try work(file)
    }

    private static func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}

// MARK: - Channel Abstraction

nonisolated enum UiPreferencesChannelError: Error, Equatable {
    case unsupported
    case unauthorized
    case busy
    case failed(String)
}

nonisolated protocol UiPreferencesChannel: AnyObject, Sendable {
    var channelId: String { get }
    func read() async throws -> UiPreferencesSnapshot
    func patch(values: [String: String?], seed: Bool) async throws -> UiPreferencesSnapshot
    /// Fast change check for polling (nil = always read).
    func quickStat() async -> UiPreferencesFileStore.FileStat?
}

extension UiPreferencesChannel {
    func quickStat() async -> UiPreferencesFileStore.FileStat? { nil }
}

/// HTTP channel over `/api/ui-preferences` (active on Hermes Cloud and gateways with `webapp.enabled: true`).
nonisolated final class GatewayUiPreferencesChannel: UiPreferencesChannel, @unchecked Sendable {
    let channelId = "gateway-http"
    private let client: any GatewayClient

    init(client: any GatewayClient) {
        self.client = client
    }

    @concurrent func read() async throws -> UiPreferencesSnapshot {
        do {
            let data = try await client.rest("GET", "/api/ui-preferences", query: [], body: nil)
            let parsed = try JSONValue.parseFast(data)
            guard let snap = UiPreferencesSnapshot(json: parsed) else {
                throw UiPreferencesChannelError.failed("invalid snapshot")
            }
            return snap
        } catch let http as HTTPError {
            throw Self.mapHTTP(http)
        }
    }

    @concurrent func patch(values: [String: String?], seed: Bool) async throws -> UiPreferencesSnapshot {
        var encodedValues: [String: JSONValue] = [:]
        for (k, v) in values {
            encodedValues[k] = v.map(JSONValue.string) ?? .null
        }
        let payload = JSONValue.object(["values": .object(encodedValues), "seed": .bool(seed)])
        let body = try payload.encoded()
        do {
            let data = try await client.rest("PATCH", "/api/ui-preferences", query: [], body: body)
            let parsed = try JSONValue.parseFast(data)
            guard let snap = UiPreferencesSnapshot(json: parsed) else {
                throw UiPreferencesChannelError.failed("invalid snapshot")
            }
            return snap
        } catch let http as HTTPError {
            throw Self.mapHTTP(http)
        }
    }

    private static func mapHTTP(_ http: HTTPError) -> UiPreferencesChannelError {
        switch http.status {
        case 404, 405, 501: return .unsupported
        case 401, 403: return .unauthorized
        case 503: return .busy
        default: return .failed("HTTP \(http.status)")
        }
    }
}

/// Local file channel for `<HERMES_ROOT>/ui-preferences.json` (used via security-scoped bookmark on Mac, or direct URL in tests).
nonisolated final class LocalUiPreferencesChannel: UiPreferencesChannel, @unchecked Sendable {
    let channelId = "local-file"
    private let access: @Sendable ((URL) throws -> Any) throws -> Any?

    /// Direct file or folder URL (used in tests and non-sandboxed contexts).
    init(url: URL) {
        let file = UiPreferencesFileStore.storeFile(for: url)
        self.access = { work in try work(file) }
    }

    /// Mac security-scoped bookmark backed channel.
    init(bookmark: HermesDesktopFolderAccess) {
        self.access = { work in try bookmark.withStoreFile(work) }
    }

    @concurrent func quickStat() async -> UiPreferencesFileStore.FileStat? {
        try? access { file in UiPreferencesFileStore.stat(at: file) as Any } as? UiPreferencesFileStore.FileStat
    }

    @concurrent func read() async throws -> UiPreferencesSnapshot {
        do {
            guard let snap = try access({ file in try UiPreferencesFileStore.read(at: file) }) as? UiPreferencesSnapshot else {
                throw UiPreferencesChannelError.unsupported
            }
            return snap
        } catch UiPreferencesFileError.busy {
            throw UiPreferencesChannelError.busy
        } catch let err as UiPreferencesChannelError {
            throw err
        } catch {
            throw UiPreferencesChannelError.failed(error.localizedDescription)
        }
    }

    @concurrent func patch(values: [String: String?], seed: Bool) async throws -> UiPreferencesSnapshot {
        do {
            guard let snap = try access({ file in try UiPreferencesFileStore.write(changes: values, seed: seed, at: file) }) as? UiPreferencesSnapshot else {
                throw UiPreferencesChannelError.unsupported
            }
            return snap
        } catch UiPreferencesFileError.busy {
            throw UiPreferencesChannelError.busy
        } catch let err as UiPreferencesChannelError {
            throw err
        } catch {
            throw UiPreferencesChannelError.failed(error.localizedDescription)
        }
    }
}

// MARK: - Bidirectional Coordinator

/// Syncs model favorites, visibility lists, collapsed providers, and model presets between HQ (`ModelPrefs` +
/// `ProviderPrefsStore`) and upstream Hermes Desktop / Webapp (`ui-preferences.json` via `/api/ui-preferences` and/or
/// the local file bridge).
@MainActor final class UiPreferencesSync {
    static let statusDidChange = Notification.Name("hq.uiPrefs.statusDidChange")

    struct ChannelState: Codable, Equatable {
        var generation: String = ""
        var revision: Int = 0
        var baseValues: [String: String] = [:]
        var hasContacted: Bool = false
    }

    private let accountId: String
    private let modelPrefs: ModelPrefs
    private let providerPrefs: ProviderPrefsStore
    private let catalogCache: ModelCatalogCache
    private let defaults: UserDefaults
    private let readOnly: () -> Bool

    private var httpChannel: (any UiPreferencesChannel)?
    private var localChannel: (any UiPreferencesChannel)?

    private var httpUnsupported = false
    private var httpUnauthorized = false
    private var lastHttpPull: Date = .distantPast
    private var lastLocalStat: UiPreferencesFileStore.FileStat?
    private var localStatChecked = false

    /// Cached remote visibility snapshot so we can re-apply it once a model catalog loads.
    private var pendingRemoteVisibility: (visible: Set<String>?, known: Set<String>?, previousVisible: Set<String>?)?
    private var lastAppliedRemoteVisible: Set<String>?
    private var lastAppliedRemoteKnown: Set<String>?

    private var adopting = false
    private var pendingPush = false
    private var debounceTask: Task<Void, Never>?
    private var pollTimer: Timer?
    private var inFlight = false
    private var closed = false
    private var observers: [NSObjectProtocol] = []

    /// Exposed for status UI and tests.
    private(set) var gatewaySupported: Bool? = nil
    private(set) var lastSyncedAt: Date? = nil
    private(set) var lastError: String? = nil

    var debounceNanoseconds: UInt64 = 500_000_000
    var httpPullCooldown: TimeInterval = 15.0
    var localPollInterval: TimeInterval = 5.0

    init(accountId: String,
         modelPrefs: ModelPrefs,
         providerPrefs: ProviderPrefsStore,
         httpChannel: (any UiPreferencesChannel)? = nil,
         localChannel: (any UiPreferencesChannel)? = nil,
         catalogCache: ModelCatalogCache = .shared,
         defaults: UserDefaults = .standard,
         readOnly: @escaping () -> Bool = { false }) {
        self.accountId = accountId
        self.modelPrefs = modelPrefs
        self.providerPrefs = providerPrefs
        self.httpChannel = httpChannel
        self.localChannel = localChannel
        self.catalogCache = catalogCache
        self.defaults = defaults
        self.readOnly = readOnly

        observers = [
            NotificationCenter.default.addObserver(forName: ModelPrefs.didChange, object: nil, queue: .main) { [weak self] note in
                if let changed = note.userInfo?["accountId"] as? String, changed != accountId { return }
                MainActor.assumeIsolated { self?.localChanged() }
            },
            NotificationCenter.default.addObserver(forName: ProviderPrefsStore.didChange, object: providerPrefs, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.localChanged() }
            },
            NotificationCenter.default.addObserver(forName: ModelCatalogCache.didStore, object: catalogCache, queue: .main) { [weak self] note in
                if let changed = note.userInfo?["account"] as? String, changed != accountId { return }
                MainActor.assumeIsolated { self?.catalogUpdated() }
            },
        ]
    }

    func setLocalChannel(_ channel: (any UiPreferencesChannel)?) {
        localChannel = channel
        lastLocalStat = nil
        localStatChecked = false
        restartLocalPoll()
        if channel != nil {
            Task { @MainActor [weak self] in await self?.pullNow(force: true) }
        }
        NotificationCenter.default.post(name: Self.statusDidChange, object: self)
    }

    func start() {
        guard !closed else { return }
        restartLocalPoll()
        Task { @MainActor [weak self] in await self?.pullNow(force: true) }
    }

    func stop() {
        closed = true
        debounceTask?.cancel()
        debounceTask = nil
        pollTimer?.invalidate()
        pollTimer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    /// Triggers an immediate check for local file changes (if any) and HTTP pull (throttled unless `force`).
    func pullSoon(force: Bool = false) {
        guard !closed else { return }
        Task { @MainActor [weak self] in await self?.pullNow(force: force) }
    }

    func localChanged() {
        guard !closed, !adopting else { return }
        pendingPush = true
        armDebounce()
    }

    /// Flushes any waiting push immediately (backgrounding, teardown, tests).
    func flushNow() async {
        debounceTask?.cancel()
        debounceTask = nil
        guard !closed, pendingPush else { return }
        await syncChannels(pushLocal: true, forceHTTP: true)
    }

    /// Pulls from all active channels now (and pushes if anything was pending or merged).
    func pullNow(force: Bool = false) async {
        guard !closed else { return }
        await syncChannels(pushLocal: pendingPush, forceHTTP: force)
    }

    private func catalogUpdated() {
        guard !closed else { return }
        let providers = catalogCache.rawProviders(account: accountId)
        guard !providers.isEmpty else { return }
        if let pending = pendingRemoteVisibility {
            pendingRemoteVisibility = nil
            adopting = true
            providerPrefs.update { prefs in
                DesktopModelVisibility.applyToProviderPrefs(
                    visible: pending.visible,
                    known: pending.known,
                    previousVisible: pending.previousVisible,
                    providers: providers,
                    prefs: &prefs
                )
            }
            adopting = false
            modelPrefs.clearMissingStars()
        }
        // If we haven't pushed visibility yet because no catalog was loaded when the user edited ProviderPrefs, push now.
        if !providerPrefs.prefs.hidden.isEmpty, lastAppliedRemoteVisible == nil {
            pendingPush = true
            armDebounce()
        }
    }

    private func armDebounce() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.debounceNanoseconds)
            guard !Task.isCancelled, !self.closed else { return }
            self.debounceTask = nil
            await self.syncChannels(pushLocal: true, forceHTTP: true)
        }
    }

    private func restartLocalPoll() {
        pollTimer?.invalidate()
        pollTimer = nil
        guard !closed, localChannel != nil, localPollInterval > 0 else { return }
        let timer = Timer(timeInterval: localPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.closed, self.localChannel != nil else { return }
                Task { @MainActor [weak self] in await self?.pollLocalIfChanged() }
            }
        }
        timer.tolerance = min(1.0, localPollInterval * 0.25)
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func pollLocalIfChanged() async {
        guard !closed, !inFlight, let local = localChannel else { return }
        if localPollInterval >= 1, AppVisibility.shared.isOccludedOrAway { return }
        let stat = await local.quickStat()
        if localStatChecked && stat == lastLocalStat && !pendingPush { return }
        await syncChannels(pushLocal: pendingPush, forceHTTP: false)
    }

    // MARK: - Channel Reconciliation

    private func syncChannels(pushLocal: Bool, forceHTTP: Bool) async {
        guard !closed, !inFlight else { return }
        inFlight = true
        defer { inFlight = false }

        let shouldPush = pushLocal || pendingPush
        pendingPush = false

        var channels: [any UiPreferencesChannel] = []
        if let local = localChannel { channels.append(local) }
        if let http = httpChannel, !httpUnsupported, !httpUnauthorized {
            if shouldPush || forceHTTP || Date().timeIntervalSince(lastHttpPull) >= httpPullCooldown {
                channels.append(http)
            }
        }
        guard !channels.isEmpty else { return }

        var anyLocalAdopted = false
        for channel in channels {
            if closed { return }
            let isHTTP = channel.channelId == "gateway-http"
            if isHTTP && (httpUnsupported || httpUnauthorized) { continue }
            let changed = await reconcile(channel: channel, pushLocal: shouldPush || anyLocalAdopted)
            if changed { anyLocalAdopted = true }
        }
        // If channel 2 brought in changes while channel 1 already ran, propagate to channel 1 too.
        if anyLocalAdopted && channels.count > 1 && !closed {
            let first = channels[0]
            if first.channelId != "gateway-http" || (!httpUnsupported && !httpUnauthorized) {
                _ = await reconcile(channel: first, pushLocal: true)
            }
        }
        NotificationCenter.default.post(name: Self.statusDidChange, object: self)
    }

    /// Reconciles HQ's state against one `UiPreferencesChannel`. Returns `true` if local HQ state changed.
    private func reconcile(channel: any UiPreferencesChannel, pushLocal: Bool) async -> Bool {
        let isHTTP = channel.channelId == "gateway-http"
        var state = loadState(channelId: channel.channelId)
        let snapshot: UiPreferencesSnapshot
        do {
            snapshot = try await channel.read()
            if isHTTP {
                gatewaySupported = true
                lastHttpPull = Date()
            } else {
                lastLocalStat = await channel.quickStat()
                localStatChecked = true
            }
            lastError = nil
        } catch UiPreferencesChannelError.unsupported {
            if isHTTP {
                httpUnsupported = true
                gatewaySupported = false
            }
            return false
        } catch UiPreferencesChannelError.unauthorized {
            if isHTTP { httpUnauthorized = true }
            return false
        } catch {
            lastError = "\(error)"
            if pushLocal { pendingPush = true }
            return false
        }

        let providers = catalogCache.rawProviders(account: accountId)
        let remoteManaged = extractManaged(from: snapshot.values)
        let currentLocal = encodeLocalState(providers: providers, existingRemote: remoteManaged)

        let generationChanged = !state.hasContacted || (snapshot.exists && snapshot.generation != state.generation)
        let remoteAdvanced = snapshot.exists && (generationChanged || snapshot.revision > state.revision)

        var localDidChange = false
        var mergedToWrite: [String: String?] = [:]
        var useSeed = false

        if !snapshot.exists {
            // Store doesn't exist yet on this channel: seed it if HQ has any values.
            if !readOnly() {
                for key in UiPreferencesKeys.managed {
                    if let val = currentLocal[key] { mergedToWrite[key] = val }
                }
                useSeed = true
            }
        } else if generationChanged {
            // First contact with this store generation: merge HQ and Desktop without clobbering either side.
            let (adopted, toPush) = mergeFirstContact(local: currentLocal, remote: remoteManaged, providers: providers)
            if adopted { localDidChange = true }
            mergedToWrite = toPush
            // If remote already had values and we only want to fill absent keys, seed only if no key needed merge.
            useSeed = toPush.keys.allSatisfy { remoteManaged[$0] == nil }
        } else if remoteAdvanced {
            // Same generation, newer revision from Desktop / Webapp.
            let (adopted, toPush) = mergeRemoteAdvance(
                base: state.baseValues,
                local: currentLocal,
                remote: remoteManaged,
                pushLocal: pushLocal,
                providers: providers
            )
            if adopted { localDidChange = true }
            mergedToWrite = toPush
        } else if pushLocal {
            // Remote unchanged since our last contact: push only the managed keys that changed locally vs `baseValues`.
            mergedToWrite = diffForPush(base: state.baseValues, local: currentLocal, remote: remoteManaged)
        }

        // Write merged / local changes back when allowed and non-empty.
        var finalSnapshot = snapshot
        if !mergedToWrite.isEmpty && !readOnly() {
            do {
                finalSnapshot = try await channel.patch(values: mergedToWrite, seed: useSeed)
                if !isHTTP {
                    lastLocalStat = await channel.quickStat()
                    localStatChecked = true
                }
                lastError = nil
            } catch UiPreferencesChannelError.unsupported {
                if isHTTP { httpUnsupported = true; gatewaySupported = false }
                return localDidChange
            } catch UiPreferencesChannelError.unauthorized {
                if isHTTP { httpUnauthorized = true }
                return localDidChange
            } catch {
                lastError = "\(error)"
                pendingPush = true
                return localDidChange
            }
        }

        let finalManaged = extractManaged(from: finalSnapshot.values)
        if finalSnapshot.exists {
            state.generation = finalSnapshot.generation
            state.revision = finalSnapshot.revision
            state.baseValues = finalManaged
            state.hasContacted = true
            saveState(state, channelId: channel.channelId)
            lastSyncedAt = Date()
        } else {
            state.baseValues = currentLocal
            state.hasContacted = true
            saveState(state, channelId: channel.channelId)
        }
        return localDidChange
    }

    // MARK: - Local <-> Desktop Value Mapping

    private func extractManaged(from values: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for key in UiPreferencesKeys.managed {
            if let value = values[key] { out[key] = value }
        }
        return out
    }

    private func encodeLocalState(providers: [ModelProviderRow], existingRemote: [String: String]) -> [String: String] {
        var out: [String: String] = [:]

        let favs = modelPrefs.favorites
        if !favs.isEmpty, let encoded = UiPreferencesMerge.encodeStringArray(favs) {
            out[UiPreferencesKeys.favoriteModels] = encoded
        }

        let folded = modelPrefs.foldedProviders.sorted()
        if !folded.isEmpty, let encoded = UiPreferencesMerge.encodeStringArray(folded) {
            out[UiPreferencesKeys.collapsedProviders] = encoded
        }

        let presets = encodeLocalPresets(existingRaw: existingRemote[UiPreferencesKeys.modelPresets])
        if let presets { out[UiPreferencesKeys.modelPresets] = presets }

        let existingVisible = UiPreferencesMerge.decodeVisibilitySet(existingRemote[UiPreferencesKeys.visibleModels])
            ?? lastAppliedRemoteVisible
        let existingKnown = UiPreferencesMerge.decodeVisibilitySet(existingRemote[UiPreferencesKeys.knownModels])
            ?? lastAppliedRemoteKnown
        let exported = DesktopModelVisibility.exportFromProviderPrefs(
            prefs: providerPrefs.prefs,
            providers: providers,
            existingVisible: existingVisible,
            existingKnown: existingKnown
        )
        if let vis = exported.visible, let encoded = UiPreferencesMerge.encodeStringArray(vis.sorted()) {
            out[UiPreferencesKeys.visibleModels] = encoded
        }
        if let known = exported.known, let encoded = UiPreferencesMerge.encodeStringArray(known.sorted()) {
            out[UiPreferencesKeys.knownModels] = encoded
        }
        return out
    }

    private func encodeLocalPresets(existingRaw: String?) -> String? {
        let local = modelPrefs.allPresets
        guard !local.isEmpty else { return nil }
        let existingObj = existingRaw.flatMap { try? JSONValue.parse(Data($0.utf8)) }?.object ?? [:]
        var out: [String: JSONValue] = [:]
        for (key, preset) in local {
            var entry = existingObj[key]?.object ?? [:]
            if let effort = preset.effort { entry["effort"] = .string(effort) } else { entry.removeValue(forKey: "effort") }
            if let fast = preset.fast {
                entry["fast"] = .bool(fast)
                entry["serviceTier"] = .string(fast ? "priority" : "normal")
            } else {
                entry.removeValue(forKey: "fast")
                entry.removeValue(forKey: "serviceTier")
            }
            if !entry.isEmpty { out[key] = .object(entry) }
        }
        return out.isEmpty ? nil : UiPreferencesMerge.encodeJSONObject(out)
    }

    private func decodePresets(_ raw: String?) -> [String: ModelPreset] {
        guard let raw, let parsed = try? JSONValue.parse(Data(raw.utf8)), let obj = parsed.object else { return [:] }
        var out: [String: ModelPreset] = [:]
        for (key, value) in obj {
            guard let entry = value.object else { continue }
            let effort = entry["effort"]?.string
            let fast = entry["fast"]?.bool ?? entry["serviceTier"]?.string.map { $0 != "normal" }
            if effort != nil || fast != nil {
                out[key] = ModelPreset(effort: effort, fast: fast)
            }
        }
        return out
    }

    private func mergeFirstContact(local: [String: String], remote: [String: String],
                                   providers: [ModelProviderRow]) -> (adopted: Bool, toPush: [String: String?]) {
        var adopted = false
        var toPush: [String: String?] = [:]

        // 1. Favorites: union preserving order (local + remote additions, or remote if local empty).
        let localFavs = UiPreferencesMerge.decodeStringArray(local[UiPreferencesKeys.favoriteModels]) ?? []
        let remoteFavs = UiPreferencesMerge.decodeStringArray(remote[UiPreferencesKeys.favoriteModels]) ?? []
        let mergedFavs = localFavs.isEmpty ? remoteFavs : UiPreferencesMerge.unionList(primary: localFavs, secondary: remoteFavs)
        if mergedFavs != localFavs {
            applyFavorites(mergedFavs)
            adopted = true
        }
        if mergedFavs != remoteFavs {
            toPush[UiPreferencesKeys.favoriteModels] = mergedFavs.isEmpty ? nil : UiPreferencesMerge.encodeStringArray(mergedFavs)
        }

        // 2. Collapsed providers: union if both set.
        let localFolded = UiPreferencesMerge.decodeStringArray(local[UiPreferencesKeys.collapsedProviders]) ?? []
        let remoteFolded = UiPreferencesMerge.decodeStringArray(remote[UiPreferencesKeys.collapsedProviders]) ?? []
        let mergedFolded = Set(localFolded).union(remoteFolded).sorted()
        if Set(mergedFolded) != Set(localFolded) {
            applyFolded(Set(mergedFolded))
            adopted = true
        }
        if Set(mergedFolded) != Set(remoteFolded) {
            toPush[UiPreferencesKeys.collapsedProviders] = mergedFolded.isEmpty ? nil : UiPreferencesMerge.encodeStringArray(mergedFolded)
        }

        // 3. Model presets: merge per model key (remote fills missing, local wins on conflict).
        let localPresetsObj = local[UiPreferencesKeys.modelPresets].flatMap { try? JSONValue.parse(Data($0.utf8)) }?.object ?? [:]
        let remotePresetsObj = remote[UiPreferencesKeys.modelPresets].flatMap { try? JSONValue.parse(Data($0.utf8)) }?.object ?? [:]
        var mergedPresetsObj = remotePresetsObj
        for (k, v) in localPresetsObj { mergedPresetsObj[k] = v }
        let mergedPresetsRaw = mergedPresetsObj.isEmpty ? nil : UiPreferencesMerge.encodeJSONObject(mergedPresetsObj)
        if decodePresets(mergedPresetsRaw) != modelPrefs.allPresets {
            applyPresets(decodePresets(mergedPresetsRaw))
            adopted = true
        }
        if mergedPresetsObj != remotePresetsObj {
            toPush[UiPreferencesKeys.modelPresets] = mergedPresetsRaw
        }

        // 4. Model visibility lists.
        let remoteVisible = UiPreferencesMerge.decodeVisibilitySet(remote[UiPreferencesKeys.visibleModels])
        let remoteKnown = UiPreferencesMerge.decodeVisibilitySet(remote[UiPreferencesKeys.knownModels])
        if remoteVisible != nil {
            if applyVisibility(visible: remoteVisible, known: remoteKnown, previousVisible: nil, providers: providers) {
                adopted = true
            }
            // Re-export if HQ also had its own off providers / hidden models outside Desktop's customization.
            let updatedLocal = encodeLocalState(providers: providers, existingRemote: remote)
            if updatedLocal[UiPreferencesKeys.visibleModels] != remote[UiPreferencesKeys.visibleModels],
               let v = updatedLocal[UiPreferencesKeys.visibleModels] {
                toPush[UiPreferencesKeys.visibleModels] = v
                if let k = updatedLocal[UiPreferencesKeys.knownModels] { toPush[UiPreferencesKeys.knownModels] = k }
            }
        } else if !providerPrefs.prefs.hidden.isEmpty {
            if let v = local[UiPreferencesKeys.visibleModels] {
                toPush[UiPreferencesKeys.visibleModels] = v
                if let k = local[UiPreferencesKeys.knownModels] { toPush[UiPreferencesKeys.knownModels] = k }
            }
        }

        return (adopted, toPush)
    }

    private func mergeRemoteAdvance(base: [String: String], local: [String: String], remote: [String: String],
                                    pushLocal: Bool, providers: [ModelProviderRow]) -> (adopted: Bool, toPush: [String: String?]) {
        var adopted = false
        var toPush: [String: String?] = [:]

        func resolveKey(_ key: String) -> (effective: String?, changedLocal: Bool, needsPush: Bool) {
            let b = base[key], t = remote[key], m = local[key]
            if !pushLocal || m == b {
                return (t, t != m, false)
            }
            if t == b {
                return (m, false, m != t)
            }
            let rebased = UiPreferencesMerge.rebaseJSONString(base: b, theirs: t, mine: m)
            return (rebased, rebased != m, rebased != t)
        }

        // 1. Favorites
        let favRes = resolveKey(UiPreferencesKeys.favoriteModels)
        if favRes.changedLocal {
            applyFavorites(UiPreferencesMerge.decodeStringArray(favRes.effective) ?? [])
            adopted = true
        }
        if favRes.needsPush { toPush[UiPreferencesKeys.favoriteModels] = favRes.effective }

        // 2. Collapsed providers
        let foldRes = resolveKey(UiPreferencesKeys.collapsedProviders)
        if foldRes.changedLocal {
            applyFolded(Set(UiPreferencesMerge.decodeStringArray(foldRes.effective) ?? []))
            adopted = true
        }
        if foldRes.needsPush { toPush[UiPreferencesKeys.collapsedProviders] = foldRes.effective }

        // 3. Model presets
        let presetRes = resolveKey(UiPreferencesKeys.modelPresets)
        if presetRes.changedLocal {
            applyPresets(decodePresets(presetRes.effective))
            adopted = true
        }
        if presetRes.needsPush { toPush[UiPreferencesKeys.modelPresets] = presetRes.effective }

        // 4. Visibility lists
        let visChangedRemote = remote[UiPreferencesKeys.visibleModels] != base[UiPreferencesKeys.visibleModels]
            || remote[UiPreferencesKeys.knownModels] != base[UiPreferencesKeys.knownModels]
        let visChangedLocal = pushLocal && (local[UiPreferencesKeys.visibleModels] != base[UiPreferencesKeys.visibleModels])

        if visChangedRemote && !visChangedLocal {
            let remoteVis = UiPreferencesMerge.decodeVisibilitySet(remote[UiPreferencesKeys.visibleModels])
            let remoteKnown = UiPreferencesMerge.decodeVisibilitySet(remote[UiPreferencesKeys.knownModels])
            let prevVis = UiPreferencesMerge.decodeVisibilitySet(base[UiPreferencesKeys.visibleModels])
            if remoteVis == nil {
                // Desktop reset visibility back to default: unhide catalog models in HQ.
                if clearCatalogHidden(providers: providers, previousVisible: prevVis) { adopted = true }
            } else if applyVisibility(visible: remoteVis, known: remoteKnown, previousVisible: prevVis, providers: providers) {
                adopted = true
            }
        } else if visChangedRemote && visChangedLocal {
            let mergedVisRaw = UiPreferencesMerge.rebaseJSONString(
                base: base[UiPreferencesKeys.visibleModels],
                theirs: remote[UiPreferencesKeys.visibleModels],
                mine: local[UiPreferencesKeys.visibleModels]
            )
            let remoteKnown = UiPreferencesMerge.decodeVisibilitySet(remote[UiPreferencesKeys.knownModels]) ?? []
            let localKnown = UiPreferencesMerge.decodeVisibilitySet(local[UiPreferencesKeys.knownModels]) ?? []
            let mergedKnown = remoteKnown.union(localKnown)
            let mergedVis = UiPreferencesMerge.decodeVisibilitySet(mergedVisRaw)
            if applyVisibility(visible: mergedVis, known: mergedKnown.isEmpty ? nil : mergedKnown,
                               previousVisible: UiPreferencesMerge.decodeVisibilitySet(base[UiPreferencesKeys.visibleModels]),
                               providers: providers) {
                adopted = true
            }
            if mergedVisRaw != remote[UiPreferencesKeys.visibleModels] {
                toPush[UiPreferencesKeys.visibleModels] = mergedVisRaw
                toPush[UiPreferencesKeys.knownModels] = mergedKnown.isEmpty ? nil : UiPreferencesMerge.encodeStringArray(mergedKnown.sorted())
            }
        } else if visChangedLocal {
            if local[UiPreferencesKeys.visibleModels] != remote[UiPreferencesKeys.visibleModels] {
                toPush[UiPreferencesKeys.visibleModels] = local[UiPreferencesKeys.visibleModels]
                if let k = local[UiPreferencesKeys.knownModels] {
                    toPush[UiPreferencesKeys.knownModels] = k
                }
            }
        }

        return (adopted, toPush)
    }

    private func diffForPush(base: [String: String], local: [String: String], remote: [String: String]) -> [String: String?] {
        var changes: [String: String?] = [:]
        for key in UiPreferencesKeys.managed {
            let m = local[key]
            let b = base[key]
            let t = remote[key]
            if m != b && m != t {
                changes[key] = m
            }
        }
        return changes
    }

    // MARK: - Applying Remote State Locally (with loop suppression)

    private func applyFavorites(_ keys: [String]) {
        adopting = true
        modelPrefs.setFavorites(keys)
        adopting = false
    }

    private func applyFolded(_ slugs: Set<String>) {
        adopting = true
        modelPrefs.setFoldedProviders(slugs)
        adopting = false
    }

    private func applyPresets(_ presets: [String: ModelPreset]) {
        adopting = true
        modelPrefs.setAllPresets(presets)
        adopting = false
    }

    private func applyVisibility(visible: Set<String>?, known: Set<String>?, previousVisible: Set<String>?,
                                 providers: [ModelProviderRow]) -> Bool {
        lastAppliedRemoteVisible = visible
        lastAppliedRemoteKnown = known
        if providers.isEmpty {
            pendingRemoteVisibility = (visible, known, previousVisible)
        } else {
            pendingRemoteVisibility = nil
        }
        let before = providerPrefs.prefs
        adopting = true
        providerPrefs.update { prefs in
            DesktopModelVisibility.applyToProviderPrefs(
                visible: visible,
                known: known,
                previousVisible: previousVisible,
                providers: providers,
                prefs: &prefs
            )
        }
        adopting = false
        let changed = providerPrefs.prefs != before
        if changed { modelPrefs.clearMissingStars() }
        return changed
    }

    private func clearCatalogHidden(providers: [ModelProviderRow], previousVisible: Set<String>?) -> Bool {
        lastAppliedRemoteVisible = nil
        lastAppliedRemoteKnown = nil
        pendingRemoteVisibility = nil
        let before = providerPrefs.prefs
        adopting = true
        providerPrefs.update { prefs in
            for provider in providers {
                prefs.setOff(false, provider: provider.slug)
                prefs.setHidden(false, provider: provider.slug, models: provider.models)
            }
            for entry in previousVisible ?? [] where DesktopModelVisibility.isProviderSentinel(entry) {
                if let parts = DesktopModelVisibility.split(entry) {
                    prefs.setOff(false, provider: parts.provider)
                }
            }
        }
        adopting = false
        return providerPrefs.prefs != before
    }

    // MARK: - Channel Bookkeeping

    private func stateKey(_ channelId: String) -> String { "hq.uiPrefsSync.\(channelId)|\(accountId)" }

    private func loadState(channelId: String) -> ChannelState {
        guard let data = defaults.data(forKey: stateKey(channelId)),
              let decoded = try? JSONDecoder().decode(ChannelState.self, from: data) else {
            return ChannelState()
        }
        return decoded
    }

    private func saveState(_ state: ChannelState, channelId: String) {
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: stateKey(channelId))
        }
    }

    static func forget(accountId: String, defaults: UserDefaults = .standard) {
        for channelId in ["gateway-http", "local-file"] {
            defaults.removeObject(forKey: "hq.uiPrefsSync.\(channelId)|\(accountId)")
        }
    }
}
