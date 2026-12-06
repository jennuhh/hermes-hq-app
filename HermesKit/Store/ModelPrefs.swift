// Favourite models, recent models and per-model presets (spec 1x §2.3): the web app's three localStorage stores with
// the same keys and JSON formats, kept per gateway account (the web snapshots its whole storage per account). Stored
// in UserDefaults under "<web key>|<account id>"; forgotten on Sign Out with the account's other caches. Main actor.

import Foundation

/// A model as the menus show it (`TitleModel`, S:ui-chat/title-menu.ts:5).
nonisolated struct ModelChoice: Hashable, Sendable, Codable {
    var id: String
    var name: String
    var provider: String
    var providerName: String?

    /// The `provider::model` key favourites and presets use.
    var key: String { ModelPrefs.key(provider: provider, model: id) }
}

/// Reasoning and Fast remembered per model and re-applied when it is picked again (V:store/model-presets.ts).
nonisolated struct ModelPreset: Hashable, Sendable, Codable {
    var effort: String?
    var fast: Bool?
}

final class ModelPrefs {
    /// Posted on the main actor whenever favorites, folded providers, recents, or presets change locally or via sync.
    static let didChange = Notification.Name("hq.modelPrefs.didChange")

    static let favoritesKey = "hermes.desktop.favorite-models"
    static let recentsKey = "dispatch.chat.recentModels"
    static let presetsKey = "hermes.desktop.model-presets"
    /// Ours, not the web's: the provider sections folded in the Models sheet.
    static let foldedKey = "hq.models.folded-providers"
    /// Ours: per profile, the provider slugs the last catalog read listed (the menus' stand-in before a chat's catalog loads).
    static let knownProvidersKey = "hq.models.known-providers"
    /// Ours: per profile, the starred keys the last catalog read didn't list (their model or provider is gone there).
    static let missingStarsKey = "hq.models.missing-stars"
    /// Ours, every account: Settings › Chat › Favorites Wait for Models (stored only when on).
    static let waitForModelsKey = "hq.models.waitForCatalog"
    static let recentsLimit = 3

    /// [ghost-stars] A new chat's menus list no favourites until its own catalog read answers, instead of guessing from
    /// the bot's last read (which still lists a provider removed in Hermes itself since). Off by default: the wait.
    static var waitForModels: Bool {
        get { UserDefaults.standard.bool(forKey: waitForModelsKey) }
        set {
            if newValue { UserDefaults.standard.set(true, forKey: waitForModelsKey) }
            else { UserDefaults.standard.removeObject(forKey: waitForModelsKey) }
        }
    }

    let accountId: String
    private let defaults: UserDefaults

    init(accountId: String, defaults: UserDefaults = .standard) {
        self.accountId = accountId
        self.defaults = defaults
    }

    nonisolated static func key(provider: String, model: String) -> String { "\(provider)::\(model)" }

    nonisolated static func normalizeProfile(_ profile: String) -> String {
        let trimmed = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "default" ? "" : trimmed
    }

    private func storageKey(_ web: String) -> String { "\(web)|\(accountId)" }

    private func postChanged() {
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["accountId": accountId])
    }

    // MARK: Favourites (S:favorite-models.ts)

    /// Starred `provider::model` keys, in starred order.
    var favorites: [String] {
        guard let data = defaults.data(forKey: storageKey(Self.favoritesKey)),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return rows.compactMap { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
    }

    func setFavorites(_ keys: [String]) {
        var seen = Set<String>()
        let next = keys.filter { !$0.isEmpty && seen.insert($0).inserted }
        let prior = favorites
        guard next != prior else { return }
        if next.isEmpty {
            defaults.removeObject(forKey: storageKey(Self.favoritesKey))
        } else if let data = try? JSONSerialization.data(withJSONObject: next) {
            defaults.set(data, forKey: storageKey(Self.favoritesKey))
        }
        // Any newly added star should not remain masked by a stale per-profile missingStars cache.
        let added = Set(next).subtracting(prior)
        if !added.isEmpty { removeMissingStars(added) }
        postChanged()
    }

    /// Star (it joins the end) or unstar a model.
    func toggleFavorite(provider: String, model: String) {
        let key = Self.key(provider: provider, model: model)
        let current = favorites
        if current.contains(key) {
            setFavorites(current.filter { $0 != key })
            return
        }
        // Match case-insensitively on provider so unstarring cleans up differently-cased aliases too.
        let lower = Self.key(provider: provider.lowercased(), model: model)
        if let existing = current.first(where: { Self.lowercasedKey($0) == lower }) {
            setFavorites(current.filter { $0 != existing })
        } else {
            setFavorites(current + [key])
        }
    }

    func isFavorite(_ model: ModelChoice) -> Bool {
        let target = Self.lowercasedKey(model.key)
        return favorites.contains { $0 == model.key || Self.lowercasedKey($0) == target }
    }

    nonisolated static func lowercasedKey(_ key: String) -> String {
        guard let at = key.range(of: "::") else { return key.lowercased() }
        return "\(key[..<at.lowerBound].lowercased())::\(key[at.upperBound...])"
    }

    // MARK: Folded providers

    /// The provider slugs whose sections the Models sheet shows folded to their heading.
    var foldedProviders: Set<String> {
        Set((defaults.array(forKey: storageKey(Self.foldedKey)) as? [String] ?? []).filter { !$0.isEmpty })
    }

    func setFoldedProviders(_ providers: Set<String>) {
        let cleaned = Set(providers.filter { !$0.isEmpty })
        guard cleaned != foldedProviders else { return }
        if cleaned.isEmpty {
            defaults.removeObject(forKey: storageKey(Self.foldedKey))
        } else {
            defaults.set(cleaned.sorted(), forKey: storageKey(Self.foldedKey))
        }
        postChanged()
    }

    // MARK: Known providers

    /// [stale-stars] The providers `profile`'s last catalog listed; nil before one was read. A new chat's Switch Model
    /// menu is drawn before its own catalog loads, and listed every star then, a removed provider's too; these keep
    /// those out until the catalog answers.
    func knownProviders(profile: String) -> Set<String>? {
        let key = Self.normalizeProfile(profile)
        guard let all = defaults.dictionary(forKey: storageKey(Self.knownProvidersKey)) else { return nil }
        if let slugs = all[key] as? [String] { return Set(slugs) }
        if key.isEmpty, let legacy = all["default"] as? [String] { return Set(legacy) }
        return nil
    }

    func setKnownProviders(_ slugs: Set<String>, profile: String) {
        let key = Self.normalizeProfile(profile)
        var all = defaults.dictionary(forKey: storageKey(Self.knownProvidersKey)) ?? [:]
        let next = slugs.sorted()
        let hadLegacy = key.isEmpty && all["default"] != nil
        if all[key] as? [String] == next && !hadLegacy { return }
        all[key] = next
        if key.isEmpty { all["default"] = nil }
        defaults.set(all, forKey: storageKey(Self.knownProvidersKey))
    }

    /// [ghost-stars] A provider removed in Settings › Providers: no profile lists it from now, before any catalog is
    /// read again (the catalogs in memory still do until then).
    func removeKnownProvider(_ slug: String) {
        guard var all = defaults.dictionary(forKey: storageKey(Self.knownProvidersKey)) else { return }
        var changed = false
        for (profile, value) in all {
            guard let slugs = value as? [String], slugs.contains(slug) else { continue }
            all[profile] = slugs.filter { $0 != slug }
            changed = true
        }
        if changed { defaults.set(all, forKey: storageKey(Self.knownProvidersKey)) }
    }

    // MARK: Missing stars

    /// [ghost-stars] The starred keys `profile`'s last catalog didn't list: a model its provider dropped, or a provider
    /// that is gone.
    func missingStars(profile: String) -> Set<String> {
        let key = Self.normalizeProfile(profile)
        guard let all = defaults.dictionary(forKey: storageKey(Self.missingStarsKey)) else { return [] }
        if let rows = all[key] as? [String] { return Set(rows) }
        if key.isEmpty, let legacy = all["default"] as? [String] { return Set(legacy) }
        return []
    }

    func setMissingStars(_ keys: Set<String>, profile: String) {
        let key = Self.normalizeProfile(profile)
        var all = defaults.dictionary(forKey: storageKey(Self.missingStarsKey)) ?? [:]
        let next = keys.sorted()
        let hadLegacy = key.isEmpty && all["default"] != nil
        if (all[key] as? [String] ?? []) == next && !hadLegacy { return }
        all[key] = next.isEmpty ? nil : next
        if key.isEmpty { all["default"] = nil }
        if all.isEmpty {
            defaults.removeObject(forKey: storageKey(Self.missingStarsKey))
        } else {
            defaults.set(all, forKey: storageKey(Self.missingStarsKey))
        }
    }

    /// Drops `keys` from every profile's cached missing-stars list (e.g. when newly starred or synced in).
    func removeMissingStars(_ keys: Set<String>) {
        guard !keys.isEmpty, var all = defaults.dictionary(forKey: storageKey(Self.missingStarsKey)) else { return }
        var changed = false
        for (profile, value) in all {
            guard let rows = value as? [String] else { continue }
            let filtered = rows.filter { !keys.contains($0) }
            if filtered.count != rows.count {
                all[profile] = filtered.isEmpty ? nil : filtered
                changed = true
            }
        }
        guard changed else { return }
        if all.isEmpty {
            defaults.removeObject(forKey: storageKey(Self.missingStarsKey))
        } else {
            defaults.set(all, forKey: storageKey(Self.missingStarsKey))
        }
    }

    /// Clears every profile's cached missing-stars list (e.g. after syncing preferences or unhiding models).
    func clearMissingStars() {
        defaults.removeObject(forKey: storageKey(Self.missingStarsKey))
    }

    /// [stale-stars] Settings › Clear Favorite & Recent Models.
    func clearFavoritesAndRecents() {
        defaults.removeObject(forKey: storageKey(Self.favoritesKey))
        defaults.removeObject(forKey: storageKey(Self.recentsKey))
        defaults.removeObject(forKey: storageKey(Self.missingStarsKey))
        postChanged()
    }

    // MARK: Recents (S:ui-chat/title-menu.ts:59-76)

    /// Newest first, at most three; malformed rows are dropped.
    var recents: [ModelChoice] {
        guard let data = defaults.data(forKey: storageKey(Self.recentsKey)),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        let valid: [ModelChoice] = rows.compactMap { row in
            guard let o = row as? [String: Any], let id = o["id"] as? String, let name = o["name"] as? String,
                  let provider = o["provider"] as? String else { return nil }
            if let pn = o["providerName"], !(pn is String) { return nil }
            return ModelChoice(id: id, name: name, provider: provider, providerName: o["providerName"] as? String)
        }
        return Array(valid.prefix(Self.recentsLimit))
    }

    /// `remember(m)`: newest first, the same id+provider once, three at most.
    func remember(_ model: ModelChoice) {
        let next = [model] + recents.filter { $0.id != model.id || $0.provider != model.provider }
        let rows: [[String: Any]] = next.prefix(Self.recentsLimit).map { m in
            var o: [String: Any] = ["id": m.id, "name": m.name, "provider": m.provider]
            if let pn = m.providerName { o["providerName"] = pn }
            return o
        }
        if let data = try? JSONSerialization.data(withJSONObject: rows) {
            defaults.set(data, forKey: storageKey(Self.recentsKey))
            postChanged()
        }
    }

    // MARK: Presets (V:store/model-presets.ts:9-53)

    /// All stored per-model presets keyed by `provider::model`.
    var allPresets: [String: ModelPreset] {
        guard let data = defaults.data(forKey: storageKey(Self.presetsKey)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: ModelPreset] = [:]
        for (key, value) in object {
            guard let o = value as? [String: Any] else { continue }
            let fast = (o["fast"] as? Bool) ?? (o["serviceTier"] as? String).map { $0 != "normal" }
            out[key] = ModelPreset(effort: o["effort"] as? String, fast: fast)
        }
        return out
    }

    func preset(provider: String, model: String) -> ModelPreset {
        allPresets[Self.key(provider: provider, model: model)] ?? ModelPreset()
    }

    /// Merge-patch one model's preset (`nil` fields leave the stored value).
    func setPreset(provider: String, model: String, _ patch: ModelPreset) {
        var all = allPresets
        let key = Self.key(provider: provider, model: model)
        var merged = all[key] ?? ModelPreset()
        if let effort = patch.effort { merged.effort = effort }
        if let fast = patch.fast { merged.fast = fast }
        all[key] = merged
        writePresets(all)
    }

    /// Replaces one model's preset as a whole (a rollback).
    func replacePreset(provider: String, model: String, _ preset: ModelPreset) {
        var all = allPresets
        all[Self.key(provider: provider, model: model)] = preset
        writePresets(all)
    }

    /// Replaces the entire presets map (used by cross-app preferences sync).
    func setAllPresets(_ all: [String: ModelPreset]) {
        guard all != allPresets else { return }
        writePresets(all)
    }

    private func writePresets(_ all: [String: ModelPreset]) {
        var object: [String: Any] = [:]
        for (key, preset) in all {
            var o: [String: Any] = [:]
            if let effort = preset.effort { o["effort"] = effort }
            if let fast = preset.fast { o["fast"] = fast }
            if !o.isEmpty { object[key] = o }
        }
        if object.isEmpty {
            defaults.removeObject(forKey: storageKey(Self.presetsKey))
        } else if let data = try? JSONSerialization.data(withJSONObject: object) {
            defaults.set(data, forKey: storageKey(Self.presetsKey))
        }
        postChanged()
    }

    // MARK: Sign Out

    /// Forgets every account's stores (a clean first run, DEBUG reset).
    static func forgetAll(defaults: UserDefaults = .standard) {
        let webKeys = [favoritesKey, recentsKey, presetsKey, foldedKey, knownProvidersKey, missingStarsKey]
        for key in defaults.dictionaryRepresentation().keys where webKeys.contains(where: { key.hasPrefix($0 + "|") }) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Forgets this account's stores (Sign Out).
    static func forget(accountId: String, defaults: UserDefaults = .standard) {
        for web in [favoritesKey, recentsKey, presetsKey, foldedKey, knownProvidersKey, missingStarsKey] { defaults.removeObject(forKey: "\(web)|\(accountId)") }
    }
}
