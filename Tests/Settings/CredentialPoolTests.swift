// [credential-pool] Multi-account credential pools (`HermesKit/Settings/CredentialPool.swift`):
// wire decoding of `/api/credentials/pool`, live usage merging (`UsageAccount`), strategy persistence,
// shell-safe OAuth CLI command generation, ProviderList auto-switch badge, and GatewaySettingsAPI calls.

import Foundation
import Testing
@testable import HermesHQNative

@Suite struct CredentialPoolTests {
    @Test func parsesPoolProvidersAndEntries() throws {
        let json: JSONValue = [
            "providers": [
                [
                    "provider": "anthropic",
                    "entries": [
                        [
                            "index": 1,
                            "id": "acc1",
                            "label": "Personal",
                            "auth_type": "oauth",
                            "source": "manual:hermes_pkce",
                            "priority": 0,
                            "last_status": "ok",
                            "request_count": 42,
                            "token_preview": "…a1b2",
                            "has_refresh": true,
                        ],
                        [
                            "index": 2,
                            "id": "acc2",
                            "label": "Work",
                            "auth_type": "oauth",
                            "source": "manual:hermes_pkce",
                            "priority": 1,
                            "last_status": "exhausted",
                            "request_count": 19,
                            "token_preview": "…c3d4",
                            "has_refresh": true,
                        ],
                    ],
                ],
            ],
        ]

        let list = CredentialPoolProvider.list(json)
        #expect(list.count == 1)
        #expect(list[0].provider == "anthropic")
        #expect(list[0].entries.count == 2)
        #expect(list[0].entries[0].label == "Personal")
        #expect(list[0].entries[0].isOAuth)
        #expect(list[0].entries[1].lastStatus == "exhausted")
        #expect(list[0].entries[1].index == 2)
    }

    @Test func mergesLiveUsageAndMarksActiveAndCoolingDown() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let inTwoHours = now.addingTimeInterval(2 * 3600)
        let inFourHours = now.addingTimeInterval(4 * 3600)

        let entries = [
            CredentialPoolEntry(index: 1, id: "acc1", label: "Personal", authType: "oauth",
                                source: "manual:hermes_pkce", priority: 0, lastStatus: "exhausted",
                                tokenPreview: "…a1b2", hasRefresh: true),
            CredentialPoolEntry(index: 2, id: "acc2", label: "Work", authType: "oauth",
                                source: "manual:hermes_pkce", priority: 1, lastStatus: "ok",
                                tokenPreview: "…c3d4", hasRefresh: true),
            CredentialPoolEntry(index: 3, id: "key1", label: "ANTHROPIC_API_KEY", authType: "api_key",
                                source: "env:ANTHROPIC_API_KEY", priority: 2, lastStatus: "ok",
                                tokenPreview: "…99ff"),
        ]

        let iso = ISO8601DateFormatter()
        let usageAccounts = [
            UsageAccount(json: [
                "id": "acc1",
                "label": "Personal",
                "state": "limited",
                "resets_at": .string(iso.string(from: inTwoHours)),
                "windows": [
                    ["label": "Current session", "used_percent": 100.0, "resets_at": .string(iso.string(from: inTwoHours))],
                ],
            ])!,
            UsageAccount(json: [
                "id": "acc2",
                "label": "Work",
                "state": "ready",
                "windows": [
                    ["label": "Current session", "used_percent": 18.0, "resets_at": .string(iso.string(from: inFourHours))],
                    ["label": "Current week", "used_percent": 12.0],
                ],
            ])!,
        ]

        let views = CredentialPoolSupport.accountViews(
            providerId: "anthropic",
            entries: entries,
            usageAccounts: usageAccounts,
            now: now
        )
        #expect(views.count == 3)

        // Personal is exhausted/cooling down, so Work becomes the active primary seat.
        #expect(views[0].displayName == "Personal")
        #expect(views[0].tone == .limited)
        #expect(!views[0].isPrimary)
        #expect(views[0].detailLine.contains("Cooling down"))
        #expect(views[0].detailLine.contains("in 2h"))

        #expect(views[1].displayName == "Work")
        #expect(views[1].tone == .ready)
        #expect(views[1].isPrimary)
        #expect(views[1].detailLine.contains("Session 82% left"))
        #expect(views[1].kindBadge == "Claude")

        #expect(views[2].displayName == "Anthropic API Key")
        #expect(views[2].kindBadge == "API Key")
        #expect(!views[2].isPrimary)
    }

    @Test func sanitizesLabelsAndBuildsSafeOAuthCommands() {
        #expect(CredentialPoolSupport.oauthAddCommand(provider: "anthropic", label: "Work")
                == "hermes auth add anthropic --type oauth --label Work")
        #expect(CredentialPoolSupport.oauthAddCommand(provider: "anthropic", label: "Team Claude")
                == "hermes auth add anthropic --type oauth --label 'Team Claude'")
        #expect(CredentialPoolSupport.oauthAddCommand(provider: "claude-subscription", label: "  ")
                == "hermes auth add anthropic --type oauth")

        // Shell metacharacters must never survive into the command.
        let hostile = CredentialPoolSupport.oauthAddCommand(provider: "anthropic", label: "Work; rm -rf / && $(id)")
        #expect(!hostile.contains(";"))
        #expect(!hostile.contains("&"))
        #expect(!hostile.contains("$"))
        #expect(!hostile.contains("("))
        #expect(!hostile.contains("/"))
    }

    @Test func readsStrategyFromConfigWithFillFirstDefault() {
        #expect(CredentialPoolSupport.strategy(for: "anthropic", in: nil) == .fillFirst)
        let config: JSONValue = [
            "credential_pool_strategies": [
                "anthropic": "round_robin",
                "openrouter": "least_used",
            ],
        ]
        #expect(CredentialPoolSupport.strategy(for: "anthropic", in: config) == .roundRobin)
        #expect(CredentialPoolSupport.strategy(for: "openrouter", in: config) == .leastUsed)
        #expect(CredentialPoolSupport.strategy(for: "openai", in: config) == .fillFirst)
        #expect(CredentialPoolSupport.strategyConfigKey(for: "claude-code") == "credential_pool_strategies.anthropic")
    }

    @Test func providerListShowsAutoSwitchBadgeWhenPooled() {
        let vars = [EnvVarInfo(key: "ANTHROPIC_API_KEY", category: "provider", isPassword: true, isSet: true)]
        let catalog = [ModelProviderOption(slug: "anthropic", name: "Anthropic", models: ["claude-sonnet-5"], authenticated: true, keyEnv: "ANTHROPIC_API_KEY")]
        let pools: [String: [CredentialPoolEntry]] = [
            "anthropic": [
                CredentialPoolEntry(index: 1, id: "a1", label: "Personal", authType: "oauth"),
                CredentialPoolEntry(index: 2, id: "a2", label: "Work", authType: "oauth"),
            ],
        ]
        let rows = ProviderList.merge(custom: [], vars: vars, accounts: [], catalog: catalog, pools: pools)
        #expect(rows.count == 1)
        #expect(rows[0].poolCount == 2)
        #expect(rows[0].sourceLine == "2 accounts · Auto-switch")
    }

    @Test func searchFindsClaudeAccountsUnderProviders() {
        let hits = SettingsSearch.results("claude accounts", in: SettingsSearch.rootPages)
        #expect(hits.contains(where: { $0.id == "page:providers" }))
        let poolHits = SettingsSearch.results("second account", in: SettingsSearch.rootPages)
        #expect(poolHits.contains(where: { $0.id == "page:providers" }))
    }
}
