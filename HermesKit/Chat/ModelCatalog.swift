// The gateway's model catalog (`model.options`, spec 1x §3.1): decoding, provider matching, capabilities, the 30 s
// in-memory cache, and the Models sheet's sections (S:ui-chat/model-sheet.tsx:18-35).

import Foundation

nonisolated struct ModelCapabilities: Hashable, Sendable {
    var fast: Bool?
    var reasoning: Bool?
    var canDisableReasoning: Bool?
    var daybreak: Bool? = nil
    var ultrafast: Bool? = nil
    /// [v1.0.0] Model context window in tokens (`ModelCapabilities.context_window`).
    var contextWindow: Int? = nil
    /// [v1.0.0] Explicit reasoning effort levels advertised by the model (`ModelCapabilities.reasoning_efforts`).
    var reasoningEfforts: [String]? = nil

    /// Normalized non-empty reasoning efforts when advertised by the gateway (nil when absent so callers use standard choices).
    var supportedReasoningEfforts: [String]? {
        guard let efforts = reasoningEfforts else { return nil }
        let cleaned = efforts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }
}

nonisolated struct ModelProviderRow: Hashable, Sendable {
    var slug: String
    var name: String
    var models: [String]
    var aliases: [String]
    var capabilities: [String: ModelCapabilities]
    /// False for a provider listed but not signed in (only with `include_unconfigured`); nil when the gateway says nothing.
    var authenticated: Bool? = nil
    /// ⋯ › Model Prices: the gateway's $/Mtok per model (`ModelPricing`); empty when it knows none.
    var pricing: [String: ModelPrice] = [:]
    /// Nous before its prices are cached (`pricing_pending`): asked again, they come.
    var pricingPending = false
    /// [v0.23.6] Nous before its entitlement cache is warm (`free_tier_pending`).
    var freeTierPending = false
    /// ⋯ › Usage & Limits: subscription windows (`ProviderUsage`), a usage-window plan (`PlanUsage`), a rate limit.
    var usage: ProviderUsage? = nil
    var plan: PlanUsage? = nil
    var limit: ProviderLimit? = nil
    /// [v0.23.6] Window-plan cost multipliers against a base model (`usage_basis`, `usage_basis_name`, `usage_free_models`, `usage_multipliers`).
    var usageBasis: String? = nil
    var usageBasisName: String? = nil
    var usageFreeModels: [String] = []
    var usageMultipliers: [String: Double] = [:]
    /// [provider-manager] The owner's own name for this provider and its models (`ProviderPrefs`, set by
    /// `ModelOptions.applying`): the menus show them; the ids stay as they are.
    var customName: String? = nil
    var modelNames: [String: String] = [:]

    /// A row matches a slug by slug, display name, or alias (V:lib/model-options.ts:10-20).
    func matches(_ provider: String) -> Bool {
        guard !provider.isEmpty else { return false }
        return slug == provider || name == provider || aliases.contains(provider)
    }
}

/// `ModelOptionsResult` (only the fields the menus read).
nonisolated struct ModelOptions: Hashable, Sendable {
    var providers: [ModelProviderRow]
    var model: String
    var provider: String

    init(providers: [ModelProviderRow], model: String = "", provider: String = "") {
        self.providers = providers; self.model = model; self.provider = provider
    }

    init(json: JSONValue) {
        model = json["model"]?.string ?? ""
        provider = json["provider"]?.string ?? ""
        providers = (json["providers"]?.array ?? []).compactMap { row in
            guard let slug = row["slug"]?.string else { return nil }
            var caps: [String: ModelCapabilities] = [:]
            for (id, value) in row["capabilities"]?.object ?? [:] {
                caps[id] = ModelCapabilities(fast: value["fast"]?.bool, reasoning: value["reasoning"]?.bool,
                                             canDisableReasoning: value["can_disable_reasoning"]?.bool,
                                             daybreak: value["daybreak"]?.bool,
                                             ultrafast: value["ultrafast"]?.bool,
                                             contextWindow: value["context_window"]?.int.flatMap { $0 > 0 ? $0 : nil },
                                             reasoningEfforts: value["reasoning_efforts"]?.array?.compactMap(\.string))
            }
            var out = ModelProviderRow(slug: slug, name: row["name"]?.string ?? "",
                                       models: (row["models"]?.array ?? []).compactMap(\.string),
                                       aliases: (row["aliases"]?.array ?? []).compactMap(\.string), capabilities: caps)
            out.authenticated = row["authenticated"]?.bool
            for (id, value) in row["pricing"]?.object ?? [:] {
                if let price = ModelPrice(json: value) { out.pricing[id] = price }
            }
            out.pricingPending = row["pricing_pending"]?.bool ?? false
            out.freeTierPending = row["free_tier_pending"]?.bool ?? false
            out.usage = ProviderUsage(json: row["usage"])
            out.plan = PlanUsage(json: row["plan_usage"])
            out.limit = ProviderLimit(json: row["limit"])
            out.usageBasis = row["usage_basis"]?.string
            out.usageBasisName = row["usage_basis_name"]?.string
            out.usageFreeModels = (row["usage_free_models"]?.array ?? []).compactMap(\.string)
            var multipliers: [String: Double] = [:]
            for (id, value) in row["usage_multipliers"]?.object ?? [:] {
                if let num = value.double, num.isFinite, num > 0 { multipliers[id] = num }
            }
            out.usageMultipliers = multipliers
            return out
        }
    }

    func row(matching provider: String) -> ModelProviderRow? { providers.first { $0.matches(provider) } }

    /// The catalog's capabilities for a pick, nil while it doesn't say (callers then assume reasoning).
    func capabilities(provider: String, model: String) -> ModelCapabilities? {
        row(matching: provider)?.capabilities[model]
    }

    /// A model as the menus show it (`describe`, S:ui-chat/title-menu.ts:152-156).
    func describe(id: String, provider: String) -> ModelChoice {
        ModelOptions.describe(id: id, provider: provider, row: row(matching: provider))
    }

    static func describe(id: String, provider: String, row: ModelProviderRow?) -> ModelChoice {
        // [provider-manager] The owner's names first (the row's, set by `applying`, else the account's own copy when the
        // catalog isn't cached yet), typed as they were (no bracket trimming).
        let prefs = row == nil ? ProviderPrefs.active : nil
        let slug = row?.slug ?? provider
        let display = row?.modelNames[id].map(ModelNames.spacesInsteadOfDashes)
            ?? prefs?.modelName(provider: slug, model: id).map(ModelNames.spacesInsteadOfDashes)
            ?? ModelNames.displayModelName(id)
        let rowName = row?.name ?? ""
        let fallback = ModelNames.providerDisplayName(provider)
        let source = !rowName.isEmpty ? rowName : (!fallback.isEmpty ? fallback : provider)
        let own = row?.customName ?? prefs?.providerName(slug)
        return ModelChoice(id: id, name: display.isEmpty ? "Model" : display, provider: slug,
                           providerName: own ?? ModelNames.plainProviderName(source))
    }

    /// [v0.23.6] Mirror of upstream `keepWarmNousRow` (`apps/desktop/src/lib/query-client.ts`):
    /// keep warm Nous multipliers/free models/pricing when a follow-up catalog read lands with pending flags.
    static func keepingWarmNous(warm: ModelProviderRow?, next: ModelOptions) -> (options: ModelOptions, warm: ModelProviderRow?) {
        let isPending: (ModelProviderRow) -> Bool = { $0.slug == "nous" && ($0.pricingPending || $0.freeTierPending) }
        if let freshWarm = next.providers.first(where: { $0.slug == "nous" && !$0.usageMultipliers.isEmpty && !isPending($0) }) {
            return (next, freshWarm)
        }
        guard let warm, next.providers.contains(where: isPending) else {
            return (next, warm)
        }
        var merged = next
        merged.providers = next.providers.map { row in
            guard isPending(row) else { return row }
            var kept = row
            kept.usageMultipliers = warm.usageMultipliers
            kept.usageBasis = warm.usageBasis
            kept.usageBasisName = warm.usageBasisName
            kept.usageFreeModels = warm.usageFreeModels
            kept.pricing = warm.pricing
            if var plan = row.plan, let subIds = warm.plan?.subscriptionModelIds, !subIds.isEmpty {
                plan.subscriptionModelIds = subIds
                kept.plan = plan
            }
            return kept
        }
        return (merged, warm)
    }

    /// Every catalog model, in catalog order.
    var choices: [ModelChoice] {
        providers.flatMap { row in row.models.map { ModelOptions.describe(id: $0, provider: row.slug, row: row) } }
    }
}

/// One provider's rows in the Models sheet.
nonisolated struct ModelSection: Hashable, Sendable {
    var provider: String        // "" for Favorites
    var title: String
    var models: [ModelChoice]
}

nonisolated enum ModelSheetModel {
    /// The catalog by provider, filtered by `query` (`modelSections`): one row per id or display name within a
    /// provider; the chat's current model wins its name's place.
    static func sections(_ models: [ModelChoice], query: String, current: (id: String, provider: String)?) -> [ModelSection] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        func isCurrent(_ m: ModelChoice) -> Bool { current.map { m.id == $0.id && m.provider == $0.provider } ?? false }
        var order: [String] = []
        var sections: [String: (title: String, models: [ModelChoice], twins: [String: Int])] = [:]
        for model in models {
            if !words.isEmpty {
                let text = "\(model.id) \(model.name) \(model.provider) \(model.providerName ?? "")".lowercased()
                if !words.allSatisfy({ text.contains($0) }) { continue }
            }
            if sections[model.provider] == nil {
                order.append(model.provider)
                let title = (model.providerName ?? "").isEmpty ? model.provider : (model.providerName ?? "")
                sections[model.provider] = (title, [], [:])
            }
            guard var section = sections[model.provider] else { continue }
            let nameKey = "name:" + model.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let twin = section.twins["id:" + model.id] ?? section.twins[nameKey] {
                if isCurrent(model) && !isCurrent(section.models[twin]) { section.models[twin] = model }
            } else {
                section.twins["id:" + model.id] = section.models.count
                section.twins[nameKey] = section.models.count
                section.models.append(model)
            }
            sections[model.provider] = section
        }
        return order.compactMap { key in sections[key].map { ModelSection(provider: key, title: $0.title, models: $0.models) } }
    }

    /// The catalog's rows for the starred keys, in starred order; a star the catalog lacks shows nothing.
    /// Matches exact `provider::model` first, then case-insensitive provider slug so starred keys never diverge.
    static func favoriteRows(_ models: [ModelChoice], keys: [String]) -> [ModelChoice] {
        var byKey: [String: ModelChoice] = [:]
        var byLower: [String: ModelChoice] = [:]
        for m in models {
            if byKey[m.key] == nil { byKey[m.key] = m }
            let lower = ModelPrefs.lowercasedKey(m.key)
            if byLower[lower] == nil { byLower[lower] = m }
        }
        var seen = Set<String>()
        return keys.compactMap { key in
            guard let found = byKey[key] ?? byLower[ModelPrefs.lowercasedKey(key)],
                  seen.insert(found.key).inserted else { return nil }
            return found
        }
    }

    /// Resolves starred keys against a full `ModelOptions` catalog, also matching provider aliases (`row.aliases`).
    static func favoriteRows(options: ModelOptions, keys: [String]) -> [ModelChoice] {
        let choices = options.choices
        var byKey: [String: ModelChoice] = [:]
        var byLower: [String: ModelChoice] = [:]
        for m in choices {
            if byKey[m.key] == nil { byKey[m.key] = m }
            let lower = ModelPrefs.lowercasedKey(m.key)
            if byLower[lower] == nil { byLower[lower] = m }
        }
        var seen = Set<String>()
        return keys.compactMap { key -> ModelChoice? in
            if let direct = byKey[key] ?? byLower[ModelPrefs.lowercasedKey(key)] {
                return seen.insert(direct.key).inserted ? direct : nil
            }
            guard let at = key.range(of: "::"), at.lowerBound > key.startIndex else { return nil }
            let provider = String(key[..<at.lowerBound])
            let modelId = String(key[at.upperBound...])
            guard let row = options.row(matching: provider) else { return nil }
            let canonical = ModelPrefs.key(provider: row.slug, model: modelId)
            guard let matched = byKey[canonical] ?? byLower[ModelPrefs.lowercasedKey(canonical)],
                  seen.insert(matched.key).inserted else { return nil }
            return matched
        }
    }

    /// Favourites before a catalog is cached: each `provider::model` key described from the key alone.
    static func favoritesFromKeys(_ keys: [String]) -> [ModelChoice] {
        keys.compactMap { key in
            guard let at = key.range(of: "::"), at.lowerBound > key.startIndex else { return nil }
            return ModelOptions.describe(id: String(key[at.upperBound...]), provider: String(key[..<at.lowerBound]), row: nil)
        }
    }
}

// MARK: - Cache (spec 1x §3.1: memory only, fresh for 30 s)

@MainActor final class ModelCatalogCache {
    static let shared = ModelCatalogCache()
    /// Posted on main whenever any chat or menu stores a freshly fetched catalog (`userInfo`: account, profile, scope).
    static let didStore = Notification.Name("hqn.modelCatalog.didStore")

    struct Key: Hashable {
        var account: String
        var profile: String
        /// The runtime id, or "global".
        var scope: String
    }

    private struct Entry {
        var options: ModelOptions
        var at: ContinuousClock.Instant
        var stale = false
    }

    private var entries: [Key: Entry] = [:]
    /// [v0.23.6] Last warm Nous row per key so consecutive pending refreshes never blink off multiplier chips.
    private var warmNous: [Key: ModelProviderRow] = [:]
    /// Keys whose one ⋯ warm-up already ran in this app run (spec 1x §3.1 ⚑ DECISION).
    private var warmed: Set<Key> = []
    static let freshFor: Duration = .seconds(30)

    /// A profile's own reasoning default (`agent.reasoning_effort` in its config.yaml, the web's
    /// `$defaultReasoningEffort`), per account and profile: a pick with no saved preset applies it, never Hermes' built-in
    /// medium over the user's config (V:app/session/hooks/use-hermes-config.ts:105-114).
    struct ProfileKey: Hashable {
        var account: String
        var profile: String
    }

    private var profileEfforts: [ProfileKey: (value: String, at: ContinuousClock.Instant)] = [:]
    /// Read again after this long (the owner may edit config.yaml); the old value still answers meanwhile.
    static let profileEffortFreshFor: Duration = .seconds(300)

    /// [m9/composer] Keys whose last catalog read failed (both tries): the ⋯ › Model submenu says so.
    private var failedKeys: Set<Key> = []
    func loadFailed(_ key: Key) -> Bool { failedKeys.contains(key) }
    func setLoadFailed(_ failed: Bool, for key: Key) { if failed { failedKeys.insert(key) } else { failedKeys.remove(key) } }

    /// [provider-manager] The catalog as the menus show it (`ModelOptions.applying` the account's `ProviderPrefs`): the
    /// gateway's answer is kept as it came, and the shown copy is made again when the names or short lists change.
    func cached(_ key: Key) -> ModelOptions? { entries[key].map { shown($0, key) } }

    /// [stale-stars] The newest catalog cached for another chat of the same account and profile (a new chat has none of
    /// its own until its read answers): the same bot lists the same providers. Normalizes `""` and `"default"`.
    func sibling(_ key: Key) -> ModelOptions? {
        let profile = SidebarUsage.normalizeProfile(key.profile)
        return entries.filter { $0.key.account == key.account && SidebarUsage.normalizeProfile($0.key.profile) == profile }
            .max { $0.value.at < $1.value.at }
            .map { shown($0.value, $0.key) }
    }

    /// The catalog for Favorites resolution: custom names and extra models applied, without stripping hidden models or
    /// off providers so Favorites stay consistent across bots (matching Hermes Desktop).
    func favoriteCatalog(_ key: Key) -> ModelOptions? {
        entries[key].map { $0.options.applyingFavoriteDisplay(ProviderPrefs.active) }
    }

    /// The newest unfiltered-for-favorites catalog cached for any chat of the same account and normalized profile.
    func siblingFavoriteCatalog(_ key: Key) -> ModelOptions? {
        let profile = SidebarUsage.normalizeProfile(key.profile)
        return entries.filter { $0.key.account == key.account && SidebarUsage.normalizeProfile($0.key.profile) == profile }
            .max { $0.value.at < $1.value.at }
            .map { $0.value.options.applyingFavoriteDisplay(ProviderPrefs.active) }
    }

    /// Merged raw provider rows across every cached catalog for `account` (newest catalog wins order, union of models),
    /// used when translating model-visibility lists to/from Hermes Desktop's `ui-preferences.json`.
    func rawProviders(account: String) -> [ModelProviderRow] {
        let sorted = entries.filter { $0.key.account == account }.sorted { $0.value.at > $1.value.at }
        var order: [String] = []
        var bySlug: [String: ModelProviderRow] = [:]
        var seenModels: [String: Set<String>] = [:]
        for (_, entry) in sorted {
            for row in entry.options.providers {
                let key = ProviderPrefs.providerKey(row.slug)
                if var existing = bySlug[key] {
                    var seen = seenModels[key] ?? Set(existing.models)
                    for m in row.models where seen.insert(m).inserted { existing.models.append(m) }
                    bySlug[key] = existing
                    seenModels[key] = seen
                } else {
                    order.append(key)
                    bySlug[key] = row
                    seenModels[key] = Set(row.models)
                }
            }
        }
        return order.compactMap { bySlug[$0] }
    }

    /// [sidebar-usage] Newest catalog cached for `account` matching `normalizedProfile` (treating `""` and `"default"`
    /// as the same default profile so chats keyed under `"default"` match the sidebar's `""` key).
    func latest(account: String, normalizedProfile: String) -> ModelOptions? {
        entries.filter {
            $0.key.account == account && SidebarUsage.normalizeProfile($0.key.profile) == normalizedProfile
        }
        .max { $0.value.at < $1.value.at }
        .map { shown($0.value, $0.key) }
    }

    /// The gateway's own answer, without the owner's names or hidden models (Settings › Providers lists every model).
    func raw(_ key: Key) -> ModelOptions? { entries[key]?.options }

    func fresh(_ key: Key, now: ContinuousClock.Instant = .now) -> ModelOptions? {
        guard let e = entries[key], !e.stale, now - e.at < Self.freshFor else { return nil }
        return shown(e, key)
    }

    func store(_ options: ModelOptions, for key: Key) {
        let priorWarm = warmNous[key]
            ?? entries[key]?.options.providers.first(where: { $0.slug == "nous" && !$0.usageMultipliers.isEmpty && !$0.pricingPending && !$0.freeTierPending })
        let resolved = ModelOptions.keepingWarmNous(warm: priorWarm, next: options)
        if let warm = resolved.warm { warmNous[key] = warm }
        entries[key] = Entry(options: resolved.options, at: .now)
        applied[key] = nil
        NotificationCenter.default.post(name: Self.didStore, object: self,
                                        userInfo: ["account": key.account, "profile": key.profile, "scope": key.scope])
    }

    private var applied: [Key: (version: Int, model: String, provider: String, options: ModelOptions)] = [:]

    private func shown(_ entry: Entry, _ key: Key) -> ModelOptions {
        let version = ProviderPrefs.version
        if let hit = applied[key], hit.version == version, hit.model == entry.options.model, hit.provider == entry.options.provider {
            return hit.options
        }
        let options = entry.options.applying(ProviderPrefs.active)
        applied[key] = (version, entry.options.model, entry.options.provider, options)
        return options
    }

    /// A live switch's answer: the next load asks again.
    func markStale(_ key: Key) { entries[key]?.stale = true }

    /// [custom-providers] A provider added, renamed or removed in Settings: every menu of the account asks again on its
    /// next open (and shows the copy it has until then).
    func markStale(account: String) {
        for key in entries.keys where key.account == account { entries[key]?.stale = true }
    }

    /// Paints a pick into the cached answer (the web's `setQueryData`), so `current()` reads it at once.
    func paint(_ key: Key, model: String, provider: String) {
        guard var e = entries[key] else { return }
        e.options.model = model
        e.options.provider = provider
        entries[key] = e
    }

    /// True the first time it is asked for a key (and remembers it).
    func claimWarmUp(_ key: Key) -> Bool { warmed.insert(key).inserted }

    func profileEffort(_ key: ProfileKey) -> String? { profileEfforts[key]?.value }

    func profileEffortIsFresh(_ key: ProfileKey, now: ContinuousClock.Instant = .now) -> Bool {
        guard let e = profileEfforts[key] else { return false }
        return now - e.at < Self.profileEffortFreshFor
    }

    func storeProfileEffort(_ value: String, for key: ProfileKey) { profileEfforts[key] = (value, .now) }

    private var profileEffortReads: [ProfileKey: ContinuousClock.Instant] = [:]

    /// True when the ⋯ warm-up may read the profile's default now: not fresh, and not tried in the last 5 minutes (a
    /// gateway that can't answer isn't asked on every ⋯ open).
    func claimProfileEffortRead(_ key: ProfileKey, now: ContinuousClock.Instant = .now) -> Bool {
        if profileEffortIsFresh(key, now: now) { return false }
        if let last = profileEffortReads[key], now - last < Self.profileEffortFreshFor { return false }
        profileEffortReads[key] = now
        return true
    }

    func forget(account: String) {
        entries = entries.filter { $0.key.account != account }
        warmNous = warmNous.filter { $0.key.account != account }
        applied = applied.filter { $0.key.account != account }
        failedKeys = failedKeys.filter { $0.account != account }
        warmed = warmed.filter { $0.account != account }
        profileEfforts = profileEfforts.filter { $0.key.account != account }
        profileEffortReads = profileEffortReads.filter { $0.key.account != account }
    }

    #if DEBUG
    func reset() { entries = [:]; warmNous = [:]; applied = [:]; failedKeys = []; warmed = []; profileEfforts = [:]; profileEffortReads = [:] }
    #endif
}
