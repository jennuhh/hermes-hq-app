// Advanced Delegation settings model (`delegation.backend`, `delegation.backends.model_map`,
// `delegation.backends.profile_routes`), matching Hermes gateway's `/api/delegation/routing` routes
// (`hermes_cli/web_routers/delegation.py`) and the official `advanced-delegation` plugin (v1.2.0).
// Also supports reading/writing through `/api/config` when connected to an older gateway without
// `/api/delegation/routing`. Pure value types; safe on any actor.

import Foundation

nonisolated enum DelegationMode {
    static let defaultMode = "default"
    static let modelMap = "model_map"
    static let profileRoutes = "profile_routes"
    static let pluginModes = [modelMap, profileRoutes]
    static let knownModes = [defaultMode, modelMap, profileRoutes]

    static let advancedDelegationPluginName = "advanced-delegation"
    static let advancedDelegationRepoSource = "NousResearch/hermes-official-plugins#advanced-delegation"

    /// `service_tier` values accepted by `web_routers/delegation.py` (empty = inherit provider/subagent default).
    static let serviceTiers = ["normal", "fast", "ultrafast"]
    /// `reasoning_effort` values accepted for a route (`hermes_constants.VALID_REASONING_EFFORTS` plus `none` and empty = inherit).
    static let reasoningEfforts = ["", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    /// Optional wire protocol overrides for direct `base_url` endpoints (empty = auto-detect).
    static let apiModes = ["", "chat_completions", "codex_responses", "anthropic_messages"]

    /// Subagent fields that do not apply when a pluggable backend (`model_map`, `profile_routes`, or third-party) is active.
    static let inactiveFields: Set<String> = ["delegation.model", "delegation.provider"]

    static func normalized(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? defaultMode : trimmed
    }

    static func isPluginMode(_ mode: String) -> Bool {
        pluginModes.contains(mode)
    }

    static func title(for mode: String, backends: [DelegationBackendInfo] = []) -> String {
        switch mode {
        case defaultMode: return "Default"
        case modelMap: return "Model routes"
        case profileRoutes: return "Profile routes"
        default:
            if let label = backends.first(where: { $0.name == mode })?.label, !label.isEmpty { return label }
            return ConfigText.pretty(mode)
        }
    }

    static func blurb(for mode: String, backends: [DelegationBackendInfo] = []) -> String {
        if let info = backends.first(where: { $0.name == mode }), !info.description.isEmpty {
            return info.description
        }
        switch mode {
        case defaultMode:
            return "Every subagent uses Subagent Model below, else your main model."
        case modelMap:
            return "Name a few models. The agent picks one for each subagent."
        case profileRoutes:
            return "Subagents run as one of your Hermes profiles, with its own model, skills, and keys."
        default:
            return "From a plugin. Its settings live with that plugin."
        }
    }

    static func serviceTierLabel(_ tier: String) -> String {
        switch tier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "": return "Subagent Default"
        case "normal": return "Normal"
        case "fast": return "Fast"
        case "ultrafast": return "Ultrafast"
        default: return ConfigText.pretty(tier)
        }
    }

    static func reasoningEffortLabel(_ effort: String) -> String {
        let trimmed = effort.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Subagent Default" }
        return ConfigRenderer.optionLabel(key: "delegation.reasoning_effort", trimmed)
    }

    static func apiModeLabel(_ mode: String) -> String {
        switch mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "": return "Automatic"
        case "chat_completions": return "Chat Completions"
        case "codex_responses": return "Codex Responses"
        case "anthropic_messages": return "Anthropic Messages"
        default: return ConfigText.pretty(mode)
        }
    }

    static func isCodexProvider(_ provider: String) -> Bool {
        let normalized = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "openai-codex" || normalized == "codex"
    }

    /// Normalized `delegation.reasoning_effort` value (`false`/`disabled` map to `none`, blank stays blank = inherit).
    static func normalizedReasoningEffort(_ value: JSONValue?) -> String {
        let raw = ConfigText.text(value).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw == "false" || raw == "disabled" { return "none" }
        return raw
    }

    /// Reasoning effort choices for a model route, honoring model-advertised capabilities while always preserving `current`.
    static func reasoningEffortOptions(for capabilities: ModelCapabilities?, current: String) -> [String] {
        var list: [String]
        if let advertised = capabilities?.supportedReasoningEfforts {
            list = [""]
            if capabilities?.canDisableReasoning == true, !advertised.contains("none") {
                list.append("none")
            }
            for level in advertised where !list.contains(level) {
                list.append(level)
            }
        } else {
            list = reasoningEfforts
        }
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !list.contains(trimmed) { list.append(trimmed) }
        return list
    }

    /// Speed tier choices for a model route, honoring `fast`/`ultrafast` capabilities while always preserving `current`.
    static func serviceTierOptions(for capabilities: ModelCapabilities?, current: String) -> [String] {
        var list = ["", "normal"]
        if capabilities == nil || capabilities?.fast != false || current == "fast" {
            list.append("fast")
        }
        if capabilities == nil || capabilities?.ultrafast == true || current == "ultrafast" {
            list.append("ultrafast")
        }
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !list.contains(trimmed) { list.append(trimmed) }
        return list
    }
}

/// One backend row from `GET /api/delegation/routing` (`default` plus every registered plugin backend).
nonisolated struct DelegationBackendInfo: Sendable, Hashable, Identifiable {
    var name: String
    var label: String
    var description: String
    var available: Bool
    var reason: String
    var builtin: Bool
    /// Extra route-entry keys the backend declares (`DelegationProvider.route_keys`, e.g. `daybreak`).
    var routeKeys: [String]
    var id: String { name }

    init(name: String, label: String, description: String = "", available: Bool = true, reason: String = "",
         builtin: Bool = false, routeKeys: [String] = []) {
        self.name = name
        self.label = label
        self.description = description
        self.available = available
        self.reason = reason
        self.builtin = builtin
        self.routeKeys = routeKeys
    }

    init?(_ json: JSONValue) {
        guard let rawName = json["name"]?.string else { return nil }
        let name = DelegationMode.normalized(rawName)
        self.name = name
        self.label = RosterText.trimmed(json["label"]) ?? DelegationMode.title(for: name)
        self.description = RosterText.trimmed(json["description"]) ?? ""
        self.available = json["available"]?.bool ?? true
        self.reason = RosterText.trimmed(json["reason"]) ?? ""
        self.builtin = json["builtin"]?.bool ?? (name == DelegationMode.defaultMode)
        self.routeKeys = json["route_keys"]?.array?.compactMap(\.string) ?? []
    }
}

/// One entry in a model route's `fallback_providers` array. Unknown keys round-trip untouched.
nonisolated struct DelegationFallback: Sendable, Hashable {
    var provider: String
    var model: String
    var baseURL: String = ""
    var extras: [String: JSONValue] = [:]

    private static let knownKeys: Set<String> = ["provider", "model", "base_url"]

    init(provider: String, model: String, baseURL: String = "", extras: [String: JSONValue] = [:]) {
        self.provider = provider
        self.model = model
        self.baseURL = baseURL
        self.extras = extras
    }

    init?(_ json: JSONValue) {
        if let text = json.string {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                self.init(provider: parts[0], model: parts[1])
            } else {
                self.init(provider: "", model: trimmed)
            }
            return
        }
        guard let object = json.object else { return nil }
        let provider = RosterText.trimmed(object["provider"]) ?? ""
        let model = RosterText.trimmed(object["model"]) ?? ""
        let baseURL = RosterText.trimmed(object["base_url"]) ?? ""
        guard !model.isEmpty || !provider.isEmpty || !baseURL.isEmpty else { return nil }
        var extras: [String: JSONValue] = [:]
        for (key, value) in object where !Self.knownKeys.contains(key) {
            extras[key] = value
        }
        self.init(provider: provider, model: model, baseURL: baseURL, extras: extras)
    }

    var wireJSON: JSONValue {
        var out = extras
        if !provider.isEmpty { out["provider"] = .string(provider) }
        if !model.isEmpty { out["model"] = .string(model) }
        if !baseURL.isEmpty { out["base_url"] = .string(baseURL) }
        return .object(out)
    }

    static func list(_ value: JSONValue?) -> [DelegationFallback] {
        (value?.array ?? []).compactMap(DelegationFallback.init)
    }
}

/// One entry of `delegation.backends.model_map.options`. Unknown keys round-trip untouched.
nonisolated struct DelegationModelRoute: Sendable, Hashable, Identifiable {
    var name: String
    var description: String
    var provider: String = ""
    var model: String
    var baseURL: String = ""
    var apiMode: String = ""
    var reasoningEffort: String = ""
    var serviceTier: String = ""
    /// Display-only redacted preview from the gateway (or a newly entered key for custom endpoints).
    var apiKey: String = ""
    var fallbackProviders: [DelegationFallback] = []
    /// When true and `fallbackProviders` is empty, serializes `"fallback_providers": []` to explicitly disable
    /// inheriting `delegation.fallback_providers` (whereas false omits the key so inheritance stays active).
    var disableFallbacks: Bool = false
    var daybreak: Bool = false
    /// Unrecognised YAML keys (e.g. `request_overrides`, custom plugin fields) preserved across edits.
    var extras: [String: JSONValue] = [:]
    /// Set when saving a modified/renamed route so the server keeps its stored `api_key` and unknown keys.
    var originalName: String? = nil

    var id: String { name }

    private static let knownKeys: Set<String> = [
        "name", "description", "provider", "model", "base_url", "api_mode",
        "reasoning_effort", "service_tier", "api_key", "fallback_providers",
        "daybreak", "original_name",
    ]

    init(name: String, description: String, provider: String = "", model: String, baseURL: String = "",
         apiMode: String = "", reasoningEffort: String = "", serviceTier: String = "", apiKey: String = "",
         fallbackProviders: [DelegationFallback] = [], disableFallbacks: Bool = false, daybreak: Bool = false,
         extras: [String: JSONValue] = [:], originalName: String? = nil) {
        self.name = name
        self.description = description
        self.provider = provider
        self.model = model
        self.baseURL = baseURL
        self.apiMode = apiMode
        self.reasoningEffort = reasoningEffort
        self.serviceTier = serviceTier
        self.apiKey = apiKey
        self.fallbackProviders = fallbackProviders
        self.disableFallbacks = fallbackProviders.isEmpty ? disableFallbacks : false
        self.daybreak = daybreak
        self.extras = extras
        self.originalName = originalName
    }

    init?(_ json: JSONValue) {
        guard let object = json.object, let name = RosterText.trimmed(object["name"]), !name.isEmpty else { return nil }
        var extras: [String: JSONValue] = [:]
        for (key, value) in object where !Self.knownKeys.contains(key) {
            extras[key] = value
        }
        let rawFallbacks = object["fallback_providers"]?.array
        let parsedFallbacks = DelegationFallback.list(object["fallback_providers"])
        let explicitlyDisabled = rawFallbacks != nil && parsedFallbacks.isEmpty
        self.init(
            name: name,
            description: RosterText.trimmed(object["description"]) ?? "",
            provider: RosterText.trimmed(object["provider"]) ?? "",
            model: RosterText.trimmed(object["model"]) ?? "",
            baseURL: RosterText.trimmed(object["base_url"]) ?? "",
            apiMode: RosterText.trimmed(object["api_mode"]) ?? "",
            reasoningEffort: RosterText.trimmed(object["reasoning_effort"]) ?? "",
            serviceTier: RosterText.trimmed(object["service_tier"]) ?? "",
            apiKey: RosterText.trimmed(object["api_key"]) ?? "",
            fallbackProviders: parsedFallbacks,
            disableFallbacks: explicitlyDisabled,
            daybreak: object["daybreak"]?.bool == true,
            extras: extras
        )
    }

    func wireJSON(includeOriginalName: Bool = true) -> JSONValue {
        var out = extras
        out["name"] = .string(name)
        if !description.isEmpty { out["description"] = .string(description) }
        if !provider.isEmpty { out["provider"] = .string(provider) }
        if !model.isEmpty { out["model"] = .string(model) }
        if !baseURL.isEmpty { out["base_url"] = .string(baseURL) }
        if !apiMode.isEmpty { out["api_mode"] = .string(apiMode) }
        if !reasoningEffort.isEmpty { out["reasoning_effort"] = .string(reasoningEffort) }
        if !serviceTier.isEmpty { out["service_tier"] = .string(serviceTier) }
        if !apiKey.isEmpty { out["api_key"] = .string(apiKey) }
        if !fallbackProviders.isEmpty {
            out["fallback_providers"] = .array(fallbackProviders.map(\.wireJSON))
        } else if disableFallbacks {
            out["fallback_providers"] = .array([])
        }
        if daybreak { out["daybreak"] = .bool(true) }
        if includeOriginalName, let originalName, !originalName.isEmpty {
            out["original_name"] = .string(originalName)
        }
        return .object(out)
    }

    /// Concise summary line for the route row: "Anthropic · Claude Opus 5 · High · Fast · +1 fallback".
    func summaryLine(providerName: (String) -> String, modelName: (String, String) -> String) -> String {
        var parts: [String] = []
        if !provider.isEmpty {
            parts.append(providerName(provider))
        } else if !baseURL.isEmpty {
            parts.append(URL(string: baseURL)?.host ?? baseURL)
        }
        if !model.isEmpty {
            parts.append(modelName(provider, model))
        }
        if !reasoningEffort.isEmpty {
            parts.append(DelegationMode.reasoningEffortLabel(reasoningEffort))
        }
        if !serviceTier.isEmpty {
            parts.append(DelegationMode.serviceTierLabel(serviceTier))
        }
        if daybreak {
            parts.append("Daybreak")
        }
        if !fallbackProviders.isEmpty {
            let n = fallbackProviders.count
            parts.append("+\(n) \(n == 1 ? "fallback" : "fallbacks")")
        } else if disableFallbacks {
            parts.append("No fallback")
        }
        return parts.joined(separator: " · ")
    }
}

/// `delegation.backends.model_map`: ordered named routes plus an optional default route.
nonisolated struct DelegationModelMap: Sendable, Hashable {
    var options: [DelegationModelRoute] = []
    var defaultRoute: String? = nil

    init(options: [DelegationModelRoute] = [], defaultRoute: String? = nil) {
        self.options = options
        let names = Set(options.map(\.name))
        if let candidate = defaultRoute?.trimmingCharacters(in: .whitespacesAndNewlines), !candidate.isEmpty, names.contains(candidate) {
            self.defaultRoute = candidate
        } else {
            self.defaultRoute = nil
        }
    }

    init(_ json: JSONValue?) {
        let options = (json?["options"]?.array ?? []).compactMap(DelegationModelRoute.init)
        let defaultName = RosterText.trimmed(json?["default"])
        self.init(options: options, defaultRoute: defaultName)
    }

    func wireJSON(includeOriginalName: Bool = true) -> JSONValue {
        .object([
            "options": .array(options.map { $0.wireJSON(includeOriginalName: includeOriginalName) }),
            "default": defaultRoute.map(JSONValue.string) ?? .null,
        ])
    }

    /// Insert (`replacing: nil`) or replace the route named `originalName`. Renaming the default carries it along.
    func upserting(_ route: DelegationModelRoute, replacing originalName: String?) -> DelegationModelMap {
        var next = options
        if let originalName, let index = next.firstIndex(where: { $0.name == originalName }) {
            next[index] = route
        } else {
            next.append(route)
        }
        let nextDefault = (originalName != nil && defaultRoute == originalName) ? route.name : defaultRoute
        return DelegationModelMap(options: next, defaultRoute: nextDefault)
    }

    func removing(named name: String) -> DelegationModelMap {
        let next = options.filter { $0.name != name }
        let nextDefault = defaultRoute == name ? nil : defaultRoute
        return DelegationModelMap(options: next, defaultRoute: nextDefault)
    }

    func moving(from source: Int, to destination: Int) -> DelegationModelMap {
        guard options.indices.contains(source), options.indices.contains(destination), source != destination else { return self }
        var next = options
        let item = next.remove(at: source)
        next.insert(item, at: destination)
        return DelegationModelMap(options: next, defaultRoute: defaultRoute)
    }

    func withDefault(_ name: String?) -> DelegationModelMap {
        DelegationModelMap(options: options, defaultRoute: name)
    }
}

/// One entry of `delegation.backends.profile_routes.profiles`.
nonisolated struct DelegationProfileRoute: Sendable, Hashable, Identifiable {
    var name: String
    var description: String = ""
    var id: String { name }

    init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }

    init?(_ json: JSONValue) {
        guard let name = RosterText.trimmed(json["name"]), !name.isEmpty else { return nil }
        self.init(name: name, description: RosterText.trimmed(json["description"]) ?? "")
    }

    var wireJSON: JSONValue {
        var out: [String: JSONValue] = ["name": .string(name)]
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { out["description"] = .string(trimmed) }
        return .object(out)
    }
}

/// `delegation.backends.profile_routes`: allowed profiles plus an optional default profile.
nonisolated struct DelegationProfileRoutes: Sendable, Hashable {
    var profiles: [DelegationProfileRoute] = []
    var defaultProfile: String? = nil

    init(profiles: [DelegationProfileRoute] = [], defaultProfile: String? = nil) {
        self.profiles = profiles
        let names = Set(profiles.map(\.name))
        if let candidate = defaultProfile?.trimmingCharacters(in: .whitespacesAndNewlines), !candidate.isEmpty, names.contains(candidate) {
            self.defaultProfile = candidate
        } else {
            self.defaultProfile = nil
        }
    }

    init(_ json: JSONValue?) {
        let profiles = (json?["profiles"]?.array ?? []).compactMap(DelegationProfileRoute.init)
        let defaultName = RosterText.trimmed(json?["default"])
        self.init(profiles: profiles, defaultProfile: defaultName)
    }

    var wireJSON: JSONValue {
        .object([
            "profiles": .array(profiles.map(\.wireJSON)),
            "default": defaultProfile.map(JSONValue.string) ?? .null,
        ])
    }

    func contains(_ name: String) -> Bool {
        profiles.contains { $0.name == name }
    }

    func entry(_ name: String) -> DelegationProfileRoute? {
        profiles.first { $0.name == name }
    }

    func toggling(_ name: String, enabled: Bool) -> DelegationProfileRoutes {
        let next: [DelegationProfileRoute]
        if enabled {
            next = contains(name) ? profiles : profiles + [DelegationProfileRoute(name: name)]
        } else {
            next = profiles.filter { $0.name != name }
        }
        let nextDefault = (!enabled && defaultProfile == name) ? nil : defaultProfile
        return DelegationProfileRoutes(profiles: next, defaultProfile: nextDefault)
    }

    func describing(_ name: String, description: String) -> DelegationProfileRoutes {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = profiles.map { entry in
            entry.name == name ? DelegationProfileRoute(name: entry.name, description: trimmed) : entry
        }
        return DelegationProfileRoutes(profiles: next, defaultProfile: defaultProfile)
    }

    func withDefault(_ name: String?) -> DelegationProfileRoutes {
        DelegationProfileRoutes(profiles: profiles, defaultProfile: name)
    }
}

/// Editable draft for adding or modifying one model route.
nonisolated struct DelegationModelRouteDraft: Sendable, Hashable {
    enum Field: Hashable, Sendable { case name, description, provider, model, baseURL, daybreak }

    enum Problem: Equatable, Sendable {
        case required
        case spaces
        case duplicate
        case invalidBaseURL
        case daybreakRequiresCodex
        case daybreakRequiresPlugin
        case daybreakModelUnlisted

        func message(for field: Field) -> String {
            switch self {
            case .required:
                switch field {
                case .name: return "Enter a route name."
                case .description: return "Add a short description so the agent knows when to pick this route."
                case .provider: return "Choose a provider or enter a custom endpoint URL."
                case .model: return "Choose or enter a model."
                case .baseURL, .daybreak: return ""
                }
            case .spaces:
                return "Route names can’t contain spaces."
            case .duplicate:
                return "Another route already uses that name."
            case .invalidBaseURL:
                return "Enter a valid http:// or https:// URL (for example http://localhost:8080/v1)."
            case .daybreakRequiresCodex:
                return "Daybreak requires the OpenAI Codex provider."
            case .daybreakRequiresPlugin:
                return "Your Advanced Delegation plugin doesn’t run Daybreak routes yet. Update it, or turn Daybreak off."
            case .daybreakModelUnlisted:
                return "This model isn’t listed for Daybreak on your account. Turn Daybreak off or pick another model."
            }
        }
    }

    var name = ""
    var description = ""
    var provider = ""
    var model = ""
    var baseURL = ""
    var apiMode = ""
    var reasoningEffort = ""
    var serviceTier = ""
    var apiKey = ""
    var fallbackProviders: [DelegationFallback] = []
    var disableFallbacks = false
    var daybreak = false

    init() {}

    init(route: DelegationModelRoute) {
        name = route.name
        description = route.description
        provider = route.provider
        model = route.model
        baseURL = route.baseURL
        apiMode = route.apiMode
        reasoningEffort = route.reasoningEffort
        serviceTier = route.serviceTier
        apiKey = route.apiKey
        fallbackProviders = route.fallbackProviders
        disableFallbacks = route.disableFallbacks
        daybreak = route.daybreak
    }

    static func isValidBaseURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return false }
        return true
    }

    func matchesPrimary(provider candidateProvider: String, model candidateModel: String) -> Bool {
        let p1 = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        let p2 = candidateProvider.trimmingCharacters(in: .whitespacesAndNewlines)
        let m1 = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let m2 = candidateModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return !m1.isEmpty && m1 == m2 && p1.caseInsensitiveCompare(p2) == .orderedSame
    }

    func hasFallback(provider candidateProvider: String, model candidateModel: String) -> Bool {
        let p2 = candidateProvider.trimmingCharacters(in: .whitespacesAndNewlines)
        let m2 = candidateModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallbackProviders.contains {
            $0.model.trimmingCharacters(in: .whitespacesAndNewlines) == m2
                && $0.provider.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(p2) == .orderedSame
        }
    }

    func validate(taken: [String], supportsDaybreak: Bool = true, modelOffersDaybreak: Bool? = nil) -> [Field: Problem] {
        var problems: [Field: Problem] = [:]
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            problems[.name] = .required
        } else if trimmedName.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            problems[.name] = .spaces
        } else if taken.contains(where: { $0.caseInsensitiveCompare(trimmedName) == .orderedSame }) {
            problems[.name] = .duplicate
        }
        if description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems[.description] = .required
        }
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems[.model] = .required
        }
        let hasProvider = !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasBaseURL = !trimmedBaseURL.isEmpty
        if !hasProvider && !hasBaseURL {
            problems[.provider] = .required
        }
        if hasBaseURL && !Self.isValidBaseURL(trimmedBaseURL) {
            problems[.baseURL] = .invalidBaseURL
        }
        if daybreak {
            if !supportsDaybreak {
                problems[.daybreak] = .daybreakRequiresPlugin
            } else if !DelegationMode.isCodexProvider(provider) {
                problems[.daybreak] = .daybreakRequiresCodex
            } else if modelOffersDaybreak == false {
                problems[.daybreak] = .daybreakModelUnlisted
            }
        }
        return problems
    }

    func buildRoute(previous: DelegationModelRoute?) -> DelegationModelRoute {
        DelegationModelRoute(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            provider: provider.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            apiMode: apiMode.trimmingCharacters(in: .whitespacesAndNewlines),
            reasoningEffort: reasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines),
            serviceTier: serviceTier.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            fallbackProviders: fallbackProviders,
            disableFallbacks: fallbackProviders.isEmpty ? disableFallbacks : false,
            daybreak: daybreak,
            extras: previous?.extras ?? [:],
            originalName: previous?.name
        )
    }
}

/// Named model-route presets exposed by `advanced-delegation`'s plugin API (`/api/plugins/advanced-delegation/presets`).
nonisolated struct DelegationPresetsState: Sendable, Equatable {
    var names: [String] = []
    /// Non-empty only while the live model_map routes still match the named snapshot.
    var active: String? = nil

    init(names: [String] = [], active: String? = nil) {
        self.names = names
        let trimmed = active?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.active = !trimmed.isEmpty && names.contains(trimmed) ? trimmed : nil
    }

    init(_ json: JSONValue) {
        let names = (json["names"]?.array ?? []).compactMap(\.string)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let active = RosterText.trimmed(json["active"])
        self.init(names: names, active: active)
    }
}

/// Validation matching `advanced-delegation/store.py` (`_NAME_RE`).
nonisolated enum DelegationPresetName {
    private static let pattern = try! NSRegularExpression(pattern: #"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$"#)

    static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func problem(_ raw: String) -> String? {
        let name = normalized(raw)
        guard !name.isEmpty else { return "Enter a preset name." }
        let range = NSRange(name.startIndex..., in: name)
        guard pattern.firstMatch(in: name, range: range) != nil else {
            return "Use letters, digits, periods, underscores, or hyphens (start with a letter or digit, up to 64 characters)."
        }
        return nil
    }
}

/// Where the official `advanced-delegation` plugin stands for the active profile.
nonisolated enum AdvancedDelegationPluginState: Equatable, Sendable {
    case loading
    case missing
    case disabled(key: String)
    case notLoaded
    case ready

    static func resolve(plugins: [PluginInfo]?, routing: DelegationRoutingState) -> Self {
        if !routing.needsAdvancedDelegationPlugin { return .ready }
        guard let plugins else { return .loading }
        let hit = plugins.first {
            $0.name == DelegationMode.advancedDelegationPluginName
                || $0.catalogName == DelegationMode.advancedDelegationPluginName
                || $0.key == DelegationMode.advancedDelegationPluginName
        }
        guard let hit else { return .missing }
        return hit.enabled ? .notLoaded : .disabled(key: hit.key ?? hit.name)
    }
}

/// Complete delegation routing state for one profile (`GET /api/delegation/routing` or synthesized from `/api/config`).
nonisolated struct DelegationRoutingState: Sendable, Equatable {
    var configured: String
    var blockedReason: String?
    var backends: [DelegationBackendInfo]
    var modelMap: DelegationModelMap
    var profileRoutes: DelegationProfileRoutes
    var profiles: [String]
    /// True when loaded from `GET /api/delegation/routing`; false when synthesized from `/api/config` on an older gateway.
    var usesDedicatedAPI: Bool

    init(configured: String = DelegationMode.defaultMode, blockedReason: String? = nil,
         backends: [DelegationBackendInfo] = [], modelMap: DelegationModelMap = DelegationModelMap(),
         profileRoutes: DelegationProfileRoutes = DelegationProfileRoutes(), profiles: [String] = [],
         usesDedicatedAPI: Bool = true) {
        self.configured = DelegationMode.normalized(configured)
        let trimmed = blockedReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.blockedReason = trimmed.isEmpty ? nil : trimmed
        self.backends = backends
        self.modelMap = modelMap
        self.profileRoutes = profileRoutes
        self.profiles = profiles
        self.usesDedicatedAPI = usesDedicatedAPI
    }

    init(routingJSON json: JSONValue) {
        let configured = DelegationMode.normalized(json["configured"]?.string)
        let blocked = RosterText.trimmed(json["blocked_reason"])
        let backends = (json["backends"]?.array ?? []).compactMap(DelegationBackendInfo.init)
        let modelMap = DelegationModelMap(json[DelegationMode.modelMap])
        let profileRoutes = DelegationProfileRoutes(json[DelegationMode.profileRoutes])
        let profiles = json["profiles"]?.array?.compactMap(\.string) ?? []
        self.init(configured: configured, blockedReason: blocked, backends: backends,
                  modelMap: modelMap, profileRoutes: profileRoutes, profiles: profiles, usesDedicatedAPI: true)
    }

    /// Fallback for older Hermes gateways that do not yet expose `/api/delegation/routing`:
    /// reads `delegation.backend` and `delegation.backends.{model_map, profile_routes}` straight from `/api/config`.
    static func fromConfig(_ config: JSONValue?, hostProfiles: [String] = []) -> DelegationRoutingState {
        let delegation = config?["delegation"]
        let configured = DelegationMode.normalized(delegation?["backend"]?.string)
        let blocks = delegation?["backends"]
        let modelMap = DelegationModelMap(blocks?[DelegationMode.modelMap])
        let profileRoutes = DelegationProfileRoutes(blocks?[DelegationMode.profileRoutes])
        var knownProfiles: [String] = []
        for raw in hostProfiles {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !knownProfiles.contains(trimmed) { knownProfiles.append(trimmed) }
        }
        let defaultBackends = [
            DelegationBackendInfo(name: DelegationMode.defaultMode, label: "Default",
                                  description: DelegationMode.blurb(for: DelegationMode.defaultMode),
                                  available: true, builtin: true),
            DelegationBackendInfo(name: DelegationMode.modelMap, label: "Model routes",
                                  description: DelegationMode.blurb(for: DelegationMode.modelMap),
                                  available: true, builtin: false),
            DelegationBackendInfo(name: DelegationMode.profileRoutes, label: "Profile routes",
                                  description: DelegationMode.blurb(for: DelegationMode.profileRoutes),
                                  available: true, builtin: false),
        ]
        return DelegationRoutingState(configured: configured, blockedReason: nil, backends: defaultBackends,
                                      modelMap: modelMap, profileRoutes: profileRoutes, profiles: knownProfiles,
                                      usesDedicatedAPI: false)
    }

    /// All modes shown in the backend picker: the three built-in/official modes, any extra registered plugin backend,
    /// and the saved backend if nothing registered it.
    var modeChoices: [String] {
        let known = Set(DelegationMode.knownModes)
        var names = DelegationMode.knownModes + backends.filter { !$0.builtin && !known.contains($0.name) }.map(\.name)
        if !names.contains(configured) { names.append(configured) }
        return names
    }

    func backendInfo(_ mode: String) -> DelegationBackendInfo? {
        backends.first { $0.name == mode }
    }

    func isAvailable(_ mode: String) -> Bool {
        if !usesDedicatedAPI { return true }
        if mode == DelegationMode.defaultMode { return true }
        return backends.contains { $0.name == mode && $0.available }
    }

    /// True whenever a non-default backend owns subagent model selection (`delegation.model` / `delegation.provider` are inactive).
    var routesOwnSubagentModel: Bool {
        configured != DelegationMode.defaultMode
    }

    /// True when the saved backend cannot run on this profile (core fails closed, refusing all subagents).
    var isBlocked: Bool { blockedReason != nil }

    /// True when either official Advanced Delegation mode is unavailable or the saved official mode is blocked.
    var needsAdvancedDelegationPlugin: Bool {
        guard usesDedicatedAPI else { return false }
        if DelegationMode.isPluginMode(configured), isBlocked { return true }
        return DelegationMode.pluginModes.contains { !isAvailable($0) }
    }

    var supportsDaybreak: Bool {
        backendInfo(DelegationMode.modelMap)?.routeKeys.contains("daybreak") == true
    }

    /// Every profile shown in Profile routes: host profiles first, then any configured profile missing from the host.
    var listedHostAndMissingProfiles: [(name: String, missing: Bool)] {
        let hostSet = Set(profiles)
        let missing = profileRoutes.profiles.map(\.name).filter { !hostSet.contains($0) }
        return profiles.map { ($0, false) } + missing.map { ($0, true) }
    }

    /// Short display name of the active backend ("Default", "Model routes", "Profile routes").
    var summaryLabel: String {
        DelegationMode.title(for: configured, backends: backends)
    }

    /// Summary read straight from `/api/config` for settings list rows before `/api/delegation/routing` is opened.
    static func summaryFromConfig(_ config: JSONValue?) -> String {
        let delegation = config?["delegation"]
        let mode = DelegationMode.normalized(delegation?["backend"]?.string)
        if mode == DelegationMode.defaultMode {
            if let model = RosterText.trimmed(delegation?["model"]), !model.isEmpty {
                return ModelNames.displayModelName(model, provider: RosterText.trimmed(delegation?["provider"]) ?? "")
            }
            if let baseURL = RosterText.trimmed(delegation?["base_url"]), !baseURL.isEmpty {
                return URL(string: baseURL)?.host ?? baseURL
            }
        }
        return DelegationMode.title(for: mode)
    }

    /// True when Default mode has any direct-endpoint key (`base_url`, `api_key`, `api_mode`) in `config`.
    static func hasDirectEndpoint(in config: JSONValue?) -> Bool {
        let delegation = config?["delegation"]
        return !(RosterText.trimmed(delegation?["base_url"]) ?? "").isEmpty
            || !(RosterText.trimmed(delegation?["api_key"]) ?? "").isEmpty
            || !(RosterText.trimmed(delegation?["api_mode"]) ?? "").isEmpty
    }

    /// Human explanation shown when `delegation.model` and `delegation.provider` are inactive.
    var inactiveSubagentModelSummary: String {
        switch configured {
        case DelegationMode.modelMap:
            if let fallback = modelMap.defaultRoute {
                return "Subagent Model and Subagent Provider aren’t used while Model routes is active. Tasks without a route use “\(fallback)”."
            }
            return "Subagent Model and Subagent Provider aren’t used while Model routes is active. Tasks without a route use the main model."
        case DelegationMode.profileRoutes:
            if let fallback = profileRoutes.defaultProfile {
                return "Subagent Model and Subagent Provider aren’t used while Profile routes is active. Tasks without a profile run as “\(fallback)”."
            }
            return "Subagent Model and Subagent Provider aren’t used while Profile routes is active. Tasks without a profile use the main model."
        default:
            return "Subagent Model and Subagent Provider aren’t used while \(summaryLabel) is active."
        }
    }

    // MARK: Config patches (fallback for older gateways without /api/delegation/*)

    static func configPatchForBackend(_ mode: String) -> JSONValue {
        ["delegation": ["backend": .string(DelegationMode.normalized(mode))]]
    }

    static func configPatchForModelMap(_ map: DelegationModelMap) -> JSONValue {
        ["delegation": ["backends": [DelegationMode.modelMap: map.wireJSON(includeOriginalName: false)]]]
    }

    static func configPatchForProfileRoutes(_ routes: DelegationProfileRoutes) -> JSONValue {
        ["delegation": ["backends": [DelegationMode.profileRoutes: routes.wireJSON]]]
    }

    /// Patch for Default mode's `delegation.provider` + `delegation.model` (clearing stale direct-endpoint keys when leaving one).
    static func configPatchForDefaultModel(provider: String, model: String, clearDirectEndpoint: Bool = false) -> JSONValue {
        var delegation: [String: JSONValue] = [
            "provider": .string(provider.trimmingCharacters(in: .whitespacesAndNewlines)),
            "model": .string(model.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        if clearDirectEndpoint {
            delegation["base_url"] = .string("")
            delegation["api_key"] = .string("")
            delegation["api_mode"] = .string("")
        }
        return ["delegation": .object(delegation)]
    }
}
