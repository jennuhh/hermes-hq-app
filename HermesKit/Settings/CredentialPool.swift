// [credential-pool] Multi-account credential pools (`agent/credential_pool.py`, `hermes_cli/web_routers/ops.py`):
// multiple logins or API keys for the same provider (e.g. two Claude subscriptions, or a Claude subscription plus a
// backup API key) that Hermes rotates between automatically when one hits a rate limit or quota.
//
// Wire routes (all profile-scoped via `?profile=`):
//   GET    /api/credentials/pool                     redacted list of pools by provider
//   POST   /api/credentials/pool                     {provider, api_key, label?} adds an API-key entry
//   DELETE /api/credentials/pool/{provider}/{index}  removes the 1-based entry (sticky suppression on the gateway)
//   PUT    /api/config                               {config: {credential_pool_strategies: {<provider>: strategy}}}
//
// OAuth subscription logins (e.g. a second Claude account) are added via `hermes auth add <provider> --type oauth`
// because upstream Anthropic OAuth uses an interactive PKCE flow without a dashboard start route.

import Foundation

/// How Hermes chooses between multiple accounts on the same provider (`SUPPORTED_POOL_STRATEGIES`).
nonisolated enum CredentialPoolStrategy: String, CaseIterable, Sendable, Hashable, Identifiable {
    case fillFirst = "fill_first"
    case roundRobin = "round_robin"
    case leastUsed = "least_used"
    case random = "random"

    var id: String { rawValue }

    /// Short plain-English title for pickers and value rows.
    var title: String {
        switch self {
        case .fillFirst: "Use one until it runs out"
        case .roundRobin: "Alternate evenly"
        case .leastUsed: "Least used first"
        case .random: "Random"
        }
    }

    /// Concise title for compact controls (Mac pop-up button / Windows ComboBox).
    var shortTitle: String {
        switch self {
        case .fillFirst: "Use one until it runs out"
        case .roundRobin: "Alternate evenly"
        case .leastUsed: "Least used first"
        case .random: "Random"
        }
    }

    /// Plain-English explanation shown under the choice.
    var detail: String {
        switch self {
        case .fillFirst:
            "Recommended. Stays on one account until it hits a limit, then jumps to the next automatically. Keeps prompt caching warm."
        case .roundRobin:
            "Cycles through your accounts in order on each request."
        case .leastUsed:
            "Always picks the healthy account with the fewest requests so far."
        case .random:
            "Spreads requests randomly across your healthy accounts."
        }
    }

    static func parse(_ raw: String?) -> CredentialPoolStrategy {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let parsed = CredentialPoolStrategy(rawValue: raw) else {
            return .fillFirst
        }
        return parsed
    }
}

/// One redacted credential inside a provider's pool (`_pool_entry_summary` in `hermes_cli/web_routers/ops.py`).
nonisolated struct CredentialPoolEntry: Sendable, Hashable, Identifiable {
    /// 1-based index used by `DELETE /api/credentials/pool/{provider}/{index}`.
    var index: Int
    var id: String
    var label: String
    /// `"oauth"` or `"api_key"`.
    var authType: String
    var source: String
    var priority: Int
    /// `"ok"`, `"exhausted"`, `"dead"`, or nil if never recorded.
    var lastStatus: String?
    var requestCount: Int
    var tokenPreview: String
    var hasRefresh: Bool

    init(index: Int, id: String, label: String, authType: String, source: String = "",
         priority: Int = 0, lastStatus: String? = nil, requestCount: Int = 0,
         tokenPreview: String = "", hasRefresh: Bool = false) {
        self.index = index
        self.id = id
        self.label = label
        self.authType = authType
        self.source = source
        self.priority = priority
        self.lastStatus = lastStatus
        self.requestCount = requestCount
        self.tokenPreview = tokenPreview
        self.hasRefresh = hasRefresh
    }

    init?(_ value: JSONValue, fallbackIndex: Int) {
        guard value.object != nil else { return nil }
        let idx = value["index"]?.int ?? fallbackIndex
        let id = RosterText.trimmed(value["id"]) ?? "entry-\(idx)"
        self.init(
            index: idx,
            id: id,
            label: RosterText.trimmed(value["label"]) ?? "",
            authType: RosterText.trimmed(value["auth_type"]) ?? "api_key",
            source: RosterText.trimmed(value["source"]) ?? "",
            priority: value["priority"]?.int ?? max(0, idx - 1),
            lastStatus: RosterText.trimmed(value["last_status"])?.lowercased(),
            requestCount: value["request_count"]?.int ?? 0,
            tokenPreview: RosterText.trimmed(value["token_preview"]) ?? "",
            hasRefresh: value["has_refresh"]?.bool ?? false
        )
    }

    var isOAuth: Bool { authType.lowercased() == "oauth" }
}

/// One provider's credential pool from `GET /api/credentials/pool`.
nonisolated struct CredentialPoolProvider: Sendable, Hashable, Identifiable {
    var provider: String
    var entries: [CredentialPoolEntry]
    var id: String { provider }

    init(provider: String, entries: [CredentialPoolEntry]) {
        self.provider = provider
        self.entries = entries
    }

    init?(_ value: JSONValue) {
        guard let provider = RosterText.trimmed(value["provider"])?.lowercased() else { return nil }
        let rawEntries = value["entries"]?.array ?? []
        let parsed = rawEntries.enumerated().compactMap { offset, item in
            CredentialPoolEntry(item, fallbackIndex: offset + 1)
        }
        self.init(provider: provider, entries: parsed)
    }

    static func list(_ value: JSONValue) -> [CredentialPoolProvider] {
        (value["providers"]?.array ?? []).compactMap(CredentialPoolProvider.init)
    }
}

nonisolated struct CredentialPoolAddResult: Sendable, Equatable {
    var ok: Bool
    var provider: String
    var count: Int

    init(_ value: JSONValue) {
        ok = value["ok"]?.bool ?? true
        provider = RosterText.trimmed(value["provider"]) ?? ""
        count = value["count"]?.int ?? 0
    }
}

nonisolated struct CredentialPoolRemoveResult: Sendable, Equatable {
    var ok: Bool
    var provider: String
    var count: Int
    var cleaned: [String]
    var hints: [String]

    init(_ value: JSONValue) {
        ok = value["ok"]?.bool ?? true
        provider = RosterText.trimmed(value["provider"]) ?? ""
        count = value["count"]?.int ?? 0
        cleaned = value["cleaned"]?.array?.compactMap(\.string) ?? []
        hints = value["hints"]?.array?.compactMap(\.string) ?? []
    }
}

/// Presentation state for one account inside a provider's Accounts section (entry + live usage).
nonisolated struct CredentialPoolAccountView: Sendable, Hashable, Identifiable {
    enum Tone: String, Sendable, Hashable {
        case ready
        case warning
        case limited
        case expired
    }

    var entry: CredentialPoolEntry
    var displayName: String
    var kindBadge: String
    var detailLine: String
    var tone: Tone
    /// Tightest usage window fraction left (`0...1`), when live usage is reported for this account.
    var leftFraction: Double?
    /// True for the primary (first healthy) account Hermes is currently sending requests to under fill-first.
    var isPrimary: Bool

    var id: String { entry.id }
}

nonisolated enum CredentialPoolSupport {
    /// Providers where `hermes auth add <provider> --type oauth` opens an OAuth sign-in flow (`_OAUTH_CAPABLE_PROVIDERS`).
    static let oauthCapableProviders: Set<String> = [
        "anthropic", "nous", "openai-codex", "xai-oauth", "qwen-oauth", "minimax-oauth", "openrouter",
    ]

    /// Providers that accept extra API keys through `POST /api/credentials/pool`.
    static let apiKeyExcludedProviders: Set<String> = [
        "nous", "openai-codex", "xai-oauth", "qwen-oauth", "minimax-oauth", "copilot", "copilot-acp", "moa",
    ]

    /// Canonical credential pool provider key for a catalog/provider row id.
    static func poolKey(for providerId: String) -> String {
        let lower = ProviderPrefs.providerKey(providerId)
        if lower == "claude-code" || lower.hasPrefix("claude-subscription") { return "anthropic" }
        return lower
    }

    static func supportsOAuthAdd(_ providerId: String) -> Bool {
        oauthCapableProviders.contains(poolKey(for: providerId))
    }

    static func supportsApiKeyAdd(_ providerId: String) -> Bool {
        let key = poolKey(for: providerId)
        return !key.isEmpty && !apiKeyExcludedProviders.contains(key)
    }

    /// Plain-English name for an OAuth login on this provider.
    static func oauthAccountTitle(for providerId: String) -> String {
        switch poolKey(for: providerId) {
        case "anthropic": "Claude Account"
        case "openai-codex": "ChatGPT / Codex Account"
        case "nous": "Nous Account"
        case "xai-oauth": "xAI Grok Account"
        case "qwen-oauth": "Qwen Account"
        case "minimax-oauth": "MiniMax Account"
        case "openrouter": "OpenRouter Browser Sign-In"
        default: "Provider Account"
        }
    }

    /// Friendly explanation shown in the OAuth sign-in step.
    static func oauthSignInDetail(for providerId: String) -> String {
        switch poolKey(for: providerId) {
        case "anthropic":
            "Signs in to another Claude Pro or Max subscription via Hermes’s built-in OAuth flow. When one account hits its 5-hour or weekly limit, Hermes jumps straight to the next."
        case "openai-codex":
            "Signs in to another ChatGPT or Codex subscription. Hermes automatically switches when one hits a usage cap."
        default:
            "Signs in to another account in Hermes’s Terminal so it joins this provider’s automatic rotation."
        }
    }

    /// Strips shell metacharacters, quotes, and control characters so a label is safe in bash, zsh, and PowerShell.
    static func sanitizeLabel(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        let cleaned = raw.unicodeScalars
            .filter { allowed.contains($0) }
            .map(Character.init)
        let collapsed = String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(40))
    }

    /// Safe CLI command to add another OAuth account to a provider's pool.
    static func oauthAddCommand(provider providerId: String, label: String? = nil) -> String {
        let key = poolKey(for: providerId)
        var parts = ["hermes", "auth", "add", key, "--type", "oauth"]
        if let label {
            let safe = sanitizeLabel(label)
            if !safe.isEmpty {
                parts.append("--label")
                parts.append(safe.contains(" ") ? "'\(safe)'" : safe)
            }
        }
        return parts.joined(separator: " ")
    }

    /// Config path inside `config.yaml` for this provider's rotation strategy.
    static func strategyConfigKey(for providerId: String) -> String {
        "credential_pool_strategies.\(poolKey(for: providerId))"
    }

    static func strategy(for providerId: String, in config: JSONValue?) -> CredentialPoolStrategy {
        guard let config else { return .fillFirst }
        let raw = ConfigPath.get(config, strategyConfigKey(for: providerId))?.string
        return CredentialPoolStrategy.parse(raw)
    }

    /// Human-friendly account display name (turns raw internal source labels like `hermes_pkce` into clear names).
    static func displayName(for entry: CredentialPoolEntry, providerId: String, index: Int) -> String {
        let key = poolKey(for: providerId)
        let raw = entry.label.trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw.lowercased() {
        case "", "hermes_pkce", "anthropic_oauth":
            return key == "anthropic" ? "Claude Account \(index)" : "Account \(index)"
        case "claude_code":
            return "Claude Code"
        case "anthropic_api_key":
            return "Anthropic API Key"
        case "openrouter_api_key":
            return "OpenRouter API Key"
        case "openai_api_key":
            return "OpenAI API Key"
        case "device_code":
            return key == "openai-codex" ? "Codex Account \(index)" : "Account \(index)"
        default:
            return raw
        }
    }

    /// Plain-English origin text shown alongside status when no usage window is present.
    static func sourceLabel(for entry: CredentialPoolEntry) -> String {
        let src = entry.source.lowercased()
        if src.hasPrefix("env:") {
            return "Environment key (\(entry.source.dropFirst(4)))"
        }
        if src.contains("claude_code") { return "Claude Code login" }
        if src.contains("hermes_pkce") { return "Hermes sign-in" }
        if src.contains("device_code") { return "Device sign-in" }
        if src.contains("openrouter_pkce") { return "Browser sign-in" }
        if src == "manual" { return entry.isOAuth ? "Added account" : "Added API key" }
        return entry.isOAuth ? "Signed-in account" : "API key"
    }

    /// Merges pool entries from `/api/credentials/pool` with live usage accounts from `/api/model/options`.
    static func accountViews(providerId: String,
                             entries: [CredentialPoolEntry],
                             usageAccounts: [UsageAccount] = [],
                             now: Date = Date()) -> [CredentialPoolAccountView] {
        let key = poolKey(for: providerId)
        let ordered = entries.sorted { ($0.priority, $0.index) < ($1.priority, $1.index) }
        var matchedPrimary = false

        return ordered.enumerated().map { offset, entry in
            let usage = usageAccounts.first(where: { $0.id == entry.id })
                ?? usageAccounts.first(where: {
                    !$0.label.isEmpty && $0.label.caseInsensitiveCompare(entry.label) == .orderedSame
                })

            let name = displayName(for: entry, providerId: key, index: offset + 1)
            let kindBadge = entry.isOAuth
                ? (key == "anthropic" ? "Claude" : "Account")
                : "API Key"

            let tightestWindow = usage?.windows
                .map { w -> (window: UsageWindow, left: Double) in
                    if let reset = w.resetsAt, reset <= now { return (w, 1.0) }
                    return (w, max(0, min(1, 1 - w.usedPercent / 100)))
                }
                .min(by: { $0.left < $1.left })

            let isExpired = entry.lastStatus == "dead" || usage?.state == .unavailable
            let isLimited = !isExpired && (
                entry.lastStatus == "exhausted"
                    || (usage?.state == .limited && (usage?.resetsAt.map { $0 > now } ?? true))
                    || (tightestWindow?.left ?? 1) <= 0.005
            )
            let isWarning = !isExpired && !isLimited && (tightestWindow?.left ?? 1) < 0.25

            let tone: CredentialPoolAccountView.Tone
            let isPrimary: Bool
            if isExpired {
                tone = .expired
                isPrimary = false
            } else if isLimited {
                tone = .limited
                isPrimary = false
            } else if isWarning {
                tone = .warning
                isPrimary = !matchedPrimary
                if isPrimary { matchedPrimary = true }
            } else {
                tone = .ready
                isPrimary = !matchedPrimary
                if isPrimary { matchedPrimary = true }
            }

            var parts: [String] = []
            if isExpired {
                parts.append("Sign-in expired")
            } else if isLimited {
                if let reset = usage?.resetsAt, reset > now {
                    parts.append("Cooling down · resets \(UsageDates.until(reset, now: now))")
                } else if let reset = tightestWindow?.window.resetsAt, reset > now {
                    parts.append("Used up · resets \(UsageDates.until(reset, now: now))")
                } else {
                    parts.append("Cooling down")
                }
            } else if let tightest = tightestWindow {
                let title = SidebarUsage.shortTitle(tightest.window.label)
                let pct = UsageLimitsModel.percent(tightest.left)
                var text = "\(title) \(pct) left"
                if let reset = tightest.window.resetsAt, reset > now {
                    text += " · resets \(UsageDates.until(reset, now: now))"
                }
                parts.append(text)
            } else {
                parts.append(isPrimary && ordered.count > 1 ? "Active" : "Ready")
            }

            if !entry.tokenPreview.isEmpty {
                parts.append(entry.tokenPreview)
            } else {
                parts.append(sourceLabel(for: entry))
            }

            return CredentialPoolAccountView(
                entry: entry,
                displayName: name,
                kindBadge: kindBadge,
                detailLine: parts.joined(separator: " · "),
                tone: tone,
                leftFraction: tightestWindow?.left,
                isPrimary: isPrimary
            )
        }
    }

    /// Summary badge shown on a provider row in `Settings › Providers` when pooled.
    static func providerListBadge(accountCount: Int) -> String? {
        guard accountCount > 1 else { return nil }
        return "\(accountCount) accounts · Auto-switch"
    }

    /// Footer copy under the provider's Accounts section.
    static func sectionFooter(providerName: String, count: Int, hostPhrase: String) -> String {
        switch count {
        case 0:
            return "Add accounts or API keys for \(providerName). With two or more, Hermes jumps to the next one automatically when one hits a limit."
        case 1:
            return "Add a second \(providerName) account and Hermes will automatically jump to it if this one runs out. Stored on \(hostPhrase)."
        default:
            return "Hermes automatically jumps to the next healthy account if one hits a rate limit or quota. Stored on \(hostPhrase)."
        }
    }
}
