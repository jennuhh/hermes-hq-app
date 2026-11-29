// Advanced Delegation tests (issue #676): routing payload decoding, config-fallback synthesis for older
// gateways, route draft validation, unknown-key and redacted-api-key round-tripping, profile routes,
// `?profile=` API scoping, and SubagentsRoutingModel optimistic saves and rollback.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

// MARK: - Parsing, validation and mutations

@Suite("Settings · Advanced Delegation model")
struct DelegationRoutingModelTests {
    private static let routingFixture: JSONValue = [
        "configured": "model_map",
        "blocked_reason": .null,
        "backends": [
            ["name": "default", "label": "Default", "description": "Single subagent model", "available": true, "reason": "", "builtin": true],
            ["name": "model_map", "label": "Model routes", "description": "Pick a named route", "available": true, "reason": "", "builtin": false, "route_keys": ["daybreak"]],
            ["name": "profile_routes", "label": "Profile routes", "description": "Run as a Hermes profile", "available": true, "reason": "", "builtin": false],
            ["name": "custom_router", "label": "Custom Router", "description": "Third-party backend", "available": false, "reason": "Plugin disabled", "builtin": false],
        ],
        "model_map": [
            "options": [
                [
                    "name": "fast",
                    "description": "Quick lookups and simple edits",
                    "provider": "openrouter",
                    "model": "google/gemini-3-flash-preview",
                    "reasoning_effort": "low",
                    "service_tier": "fast",
                    "fallback_providers": [
                        ["provider": "anthropic", "model": "claude-haiku-4.5", "timeout": 30],
                    ],
                ],
                [
                    "name": "local",
                    "description": "Private local model",
                    "base_url": "http://localhost:8080/v1",
                    "model": "qwen3-coder",
                    "api_key": "sk-•••1234",
                    "request_overrides": ["temperature": 0.2],
                ],
            ],
            "default": "fast",
        ],
        "profile_routes": [
            "profiles": [
                ["name": "ivy", "description": "Writes and refactors code"],
                ["name": "retired", "description": "Removed profile"],
            ],
            "default": "ivy",
        ],
        "profiles": ["default", "ivy", "wren"],
    ]

    @Test func parsesRoutingPayloadAndRoundTripsUnknownKeys() throws {
        let state = DelegationRoutingState(routingJSON: Self.routingFixture)
        #expect(state.configured == "model_map")
        #expect(state.blockedReason == nil)
        #expect(state.usesDedicatedAPI)
        #expect(state.routesOwnSubagentModel)
        #expect(state.supportsDaybreak)
        #expect(state.modeChoices == ["default", "model_map", "profile_routes", "custom_router"])
        #expect(state.isAvailable("default"))
        #expect(state.isAvailable("model_map"))
        #expect(!state.isAvailable("custom_router"))
        #expect(state.summaryLabel == "Model routes")

        #expect(state.modelMap.defaultRoute == "fast")
        #expect(state.modelMap.options.count == 2)
        let fast = state.modelMap.options[0]
        #expect(fast.provider == "openrouter")
        #expect(fast.model == "google/gemini-3-flash-preview")
        #expect(fast.reasoningEffort == "low")
        #expect(fast.serviceTier == "fast")
        #expect(fast.fallbackProviders.count == 1)
        #expect(fast.fallbackProviders[0].provider == "anthropic")
        #expect(fast.fallbackProviders[0].extras["timeout"] == 30)

        let local = state.modelMap.options[1]
        #expect(local.baseURL == "http://localhost:8080/v1")
        #expect(local.apiKey == "sk-•••1234")
        #expect(local.extras["request_overrides"] == ["temperature": 0.2])

        // Renaming a route through the draft keeps redacted api_key, unknown YAML keys, and original_name.
        var draft = DelegationModelRouteDraft(route: local)
        draft.name = "local-coder"
        let renamed = draft.buildRoute(previous: local)
        let wire = renamed.wireJSON(includeOriginalName: true)
        #expect(wire["name"] == "local-coder")
        #expect(wire["original_name"] == "local")
        #expect(wire["api_key"] == "sk-•••1234")
        #expect(wire["request_overrides"] == ["temperature": 0.2])

        // Missing profile stays visible and flagged in listedHostAndMissingProfiles.
        let listed = state.listedHostAndMissingProfiles
        #expect(listed.map(\.name) == ["default", "ivy", "wren", "retired"])
        #expect(listed.map(\.missing) == [false, false, false, true])
    }

    @Test func synthesizesRoutingStateFromConfigForOlderGateways() {
        let config: JSONValue = [
            "delegation": [
                "backend": "model_map",
                "backends": [
                    "model_map": [
                        "options": [
                            ["name": "deep", "description": "Hard debugging", "provider": "anthropic", "model": "claude-opus-5"],
                        ],
                        "default": "deep",
                    ],
                    "profile_routes": [
                        "profiles": [["name": "ivy", "description": "Research"]],
                        "default": "ivy",
                    ],
                ],
            ],
        ]
        let state = DelegationRoutingState.fromConfig(config, hostProfiles: ["default", "ivy", "wren"])
        #expect(!state.usesDedicatedAPI)
        #expect(state.configured == "model_map")
        #expect(state.modelMap.options.count == 1)
        #expect(state.modelMap.defaultRoute == "deep")
        #expect(state.profileRoutes.profiles.count == 1)
        #expect(state.profiles == ["default", "ivy", "wren"])
        #expect(DelegationRoutingState.summaryFromConfig(config) == "Model routes")
        #expect(DelegationRoutingState.summaryFromConfig(.object([:])) == "Default")
    }

    @Test func routeDraftValidationCoversRequiredDuplicateSpacesBaseURLAndDaybreak() {
        var draft = DelegationModelRouteDraft()
        let empty = draft.validate(taken: ["fast"])
        #expect(empty[.name] == .required)
        #expect(empty[.description] == .required)
        #expect(empty[.provider] == .required)
        #expect(empty[.model] == .required)

        draft.name = "my route"
        draft.description = "Quick tasks"
        draft.provider = "anthropic"
        draft.model = "claude-sonnet-5"
        #expect(draft.validate(taken: ["fast"])[.name] == .spaces)

        draft.name = "fast"
        #expect(draft.validate(taken: ["fast"])[.name] == .duplicate)

        draft.name = "deep"
        #expect(draft.validate(taken: ["fast"]).isEmpty)

        // Custom base_url satisfies provider requirement for local OpenAI-compatible endpoints.
        draft.provider = ""
        draft.baseURL = "http://localhost:8080/v1"
        #expect(draft.validate(taken: ["fast"]).isEmpty)

        // Daybreak requires openai-codex.
        draft.daybreak = true
        #expect(draft.validate(taken: ["fast"])[.daybreak] == .daybreakRequiresCodex)
        draft.provider = "openai-codex"
        #expect(draft.validate(taken: ["fast"]).isEmpty)
    }

    @Test func modelMapAndProfileRouteMutationsKeepDefaultsConsistent() {
        let fast = DelegationModelRoute(name: "fast", description: "Quick", provider: "openrouter", model: "gemini-flash")
        let deep = DelegationModelRoute(name: "deep", description: "Careful", provider: "anthropic", model: "claude-opus-5")
        var map = DelegationModelMap(options: [fast], defaultRoute: "fast")
        map = map.upserting(deep, replacing: nil)
        #expect(map.options.map(\.name) == ["fast", "deep"])
        #expect(map.defaultRoute == "fast")

        // Renaming the default route carries the default along.
        let quick = DelegationModelRoute(name: "quick", description: "Quick", provider: "openrouter", model: "gemini-flash")
        map = map.upserting(quick, replacing: "fast")
        #expect(map.options.map(\.name) == ["quick", "deep"])
        #expect(map.defaultRoute == "quick")

        // Moving reorders cleanly.
        map = map.moving(from: 1, to: 0)
        #expect(map.options.map(\.name) == ["deep", "quick"])

        // Removing the default route clears defaultRoute (falls back to parent model).
        map = map.removing(named: "quick")
        #expect(map.options.map(\.name) == ["deep"])
        #expect(map.defaultRoute == nil)

        // Profile routes toggle, describe, and default clearing.
        var profiles = DelegationProfileRoutes()
        profiles = profiles.toggling("ivy", enabled: true)
        profiles = profiles.describing("ivy", description: "Coding specialist")
        profiles = profiles.withDefault("ivy")
        #expect(profiles.entry("ivy")?.description == "Coding specialist")
        #expect(profiles.defaultProfile == "ivy")
        profiles = profiles.toggling("ivy", enabled: false)
        #expect(profiles.profiles.isEmpty)
        #expect(profiles.defaultProfile == nil)
    }

    @Test func inactiveModelSummaryNamesDefaultOrMainModel() {
        let withDefault = DelegationRoutingState(
            configured: "model_map",
            modelMap: DelegationModelMap(
                options: [DelegationModelRoute(name: "fast", description: "Quick", provider: "openrouter", model: "flash")],
                defaultRoute: "fast"
            )
        )
        #expect(withDefault.inactiveSubagentModelSummary.contains("“fast”"))

        let withoutDefault = DelegationRoutingState(configured: "model_map")
        #expect(withoutDefault.inactiveSubagentModelSummary.contains("main model"))

        let profileDefault = DelegationRoutingState(
            configured: "profile_routes",
            profileRoutes: DelegationProfileRoutes(profiles: [DelegationProfileRoute(name: "ivy")], defaultProfile: "ivy")
        )
        #expect(profileDefault.inactiveSubagentModelSummary.contains("“ivy”"))
    }

    @Test func subagentsPageIsCustomAndDiscoverableInSettingsSearch() {
        #expect(ConfigCatalog.customPages.contains("advanced.delegation"))
        let entries = SettingsSearch.configEntries()
        let hits = SettingsSearch.results("model routes", in: entries)
        #expect(hits.contains { $0.target == .page("advanced.delegation") })
        let profileHits = SettingsSearch.results("profile routes", in: entries)
        #expect(profileHits.contains { $0.target == .page("advanced.delegation") })
    }
}

// MARK: - API scoping and SubagentsRoutingModel

@MainActor @Suite("Settings · Advanced Delegation API & store", .serialized)
struct DelegationRoutingAPITests {
    @Test func gatewayAPIScopesAllDelegationCallsByProfile() async throws {
        let client = PagesFakeClient { request in
            switch (request.method, request.path) {
            case ("GET", "/api/delegation/routing"):
                return [
                    "configured": "default",
                    "blocked_reason": .null,
                    "backends": [["name": "default", "label": "Default", "available": true, "builtin": true]],
                    "model_map": ["options": [], "default": .null],
                    "profile_routes": ["profiles": [], "default": .null],
                    "profiles": ["default", "ivy"],
                ]
            case ("PUT", "/api/delegation/backend"):
                return ["ok": true, "backend": request.body?["backend"] ?? "default"]
            case ("PUT", "/api/delegation/backends/model_map"):
                return ["ok": true, "model_map": request.body ?? ["options": [], "default": .null]]
            case ("PUT", "/api/delegation/backends/profile_routes"):
                return ["ok": true, "profile_routes": request.body ?? ["profiles": [], "default": .null]]
            default:
                return ["ok": true]
            }
        }

        let ivy = GatewaySettingsAPI(client: client, profile: "ivy")
        _ = try await ivy.delegationRouting()
        let selected = try await ivy.selectDelegationBackend("model_map")
        #expect(selected == "model_map")
        let route = DelegationModelRoute(name: "fast", description: "Quick", provider: "openrouter", model: "gemini-flash")
        let savedMap = try await ivy.saveDelegationModelRoutes(DelegationModelMap(options: [route], defaultRoute: "fast"))
        #expect(savedMap.options.count == 1 && savedMap.defaultRoute == "fast")
        let savedProfiles = try await ivy.saveDelegationProfileRoutes(
            DelegationProfileRoutes(profiles: [DelegationProfileRoute(name: "ivy", description: "Code")], defaultProfile: "ivy")
        )
        #expect(savedProfiles.profiles.count == 1 && savedProfiles.defaultProfile == "ivy")

        #expect(client.log.count == 4)
        for request in client.log {
            #expect(request.query == ["profile": "ivy"])
        }

        // Default profile omits `?profile=`.
        let own = GatewaySettingsAPI(client: client)
        _ = try await own.delegationRouting()
        #expect(client.log.last?.query.isEmpty == true)
    }

    @Test func routingModelSavesViaDedicatedAPIAndRecoversOnFailure() async {
        let serverBackend = Mutex("default")
        let serverMap = Mutex(DelegationModelMap())
        let failNext = Mutex(false)

        let client = PagesFakeClient { request in
            switch (request.method, request.path) {
            case ("GET", "/api/config"):
                return ["delegation": ["backend": .string(serverBackend.withLock { $0 })]]
            case ("GET", "/api/config/schema"):
                return ["fields": ["delegation.model": ["type": "string"], "delegation.provider": ["type": "string"]]]
            case ("GET", "/api/config/defaults"):
                return .object([:])
            case ("GET", "/api/delegation/routing"):
                return [
                    "configured": .string(serverBackend.withLock { $0 }),
                    "blocked_reason": .null,
                    "backends": [
                        ["name": "default", "label": "Default", "available": true, "builtin": true],
                        ["name": "model_map", "label": "Model routes", "available": true, "builtin": false],
                        ["name": "profile_routes", "label": "Profile routes", "available": true, "builtin": false],
                    ],
                    "model_map": serverMap.withLock { $0.wireJSON(includeOriginalName: false) },
                    "profile_routes": ["profiles": [], "default": .null],
                    "profiles": ["default", "ivy"],
                ]
            case ("PUT", "/api/delegation/backend"):
                if failNext.withLock({ $0 }) { throw httpError(409, "Managed install") }
                let chosen = DelegationMode.normalized(request.body?["backend"]?.string)
                serverBackend.withLock { $0 = chosen }
                return ["ok": true, "backend": .string(chosen)]
            case ("PUT", "/api/delegation/backends/model_map"):
                let saved = DelegationModelMap(request.body)
                serverMap.withLock { $0 = saved }
                return ["ok": true, "model_map": saved.wireJSON(includeOriginalName: false)]
            default:
                return ["ok": true]
            }
        }

        let store = GatewayConfigStore(api: GatewaySettingsAPI(client: client, profile: "ivy"))
        await store.load()
        let model = SubagentsRoutingModel(store: store, hostProfiles: ["default", "ivy"])
        await model.load()
        #expect(model.state?.configured == "default")
        #expect(model.state?.usesDedicatedAPI == true)

        let switched = await model.chooseBackend("model_map")
        #expect(switched)
        #expect(model.state?.configured == "model_map")
        #expect(model.saveFailure == nil)

        let route = DelegationModelRoute(name: "fast", description: "Quick", provider: "openrouter", model: "gemini-flash")
        let saved = await model.saveModelMap(DelegationModelMap(options: [route], defaultRoute: "fast"))
        #expect(saved)
        #expect(model.state?.modelMap.options.map(\.name) == ["fast"])

        // A rejected backend switch shows the server's message and re-reads the real backend from the host.
        failNext.withLock { $0 = true }
        let refused = await model.chooseBackend("profile_routes")
        #expect(!refused)
        #expect(model.saveFailure == "Managed install")
        #expect(model.state?.configured == "model_map", "re-read restored server's real backend")
    }

    @Test func routingModelFallsBackToConfigEndpointsOn404Gateway() async {
        let serverConfig = Mutex<JSONValue>([
            "delegation": [
                "backend": "model_map",
                "backends": [
                    "model_map": [
                        "options": [
                            ["name": "fast", "description": "Quick", "provider": "openrouter", "model": "gemini-flash"],
                        ],
                        "default": "fast",
                    ],
                ],
            ],
        ])

        let client = PagesFakeClient { request in
            switch (request.method, request.path) {
            case ("GET", "/api/delegation/routing"):
                throw httpError(404, "Not Found")
            case ("GET", "/api/config"):
                return serverConfig.withLock { $0 }
            case ("GET", "/api/config/schema"):
                return ["fields": ["delegation.model": ["type": "string"]]]
            case ("GET", "/api/config/defaults"):
                return .object([:])
            case ("PUT", "/api/config"):
                if let patch = request.body?["config"] {
                    serverConfig.withLock { $0 = ConfigPath.merge($0, patch) }
                }
                return ["ok": true]
            default:
                return ["ok": true]
            }
        }

        let store = GatewayConfigStore(api: GatewaySettingsAPI(client: client, profile: "wren"))
        await store.load()
        let model = SubagentsRoutingModel(store: store, hostProfiles: ["default", "wren"])
        await model.load()
        #expect(model.state?.usesDedicatedAPI == false)
        #expect(model.state?.configured == "model_map")
        #expect(model.state?.modelMap.options.map(\.name) == ["fast"])

        // Adding a second route writes cleanly through PUT /api/config?profile=wren.
        let deep = DelegationModelRoute(name: "deep", description: "Hard work", provider: "anthropic", model: "claude-opus-5")
        let nextMap = model.state!.modelMap.upserting(deep, replacing: nil)
        let saved = await model.saveModelMap(nextMap)
        #expect(saved)
        #expect(model.state?.modelMap.options.map(\.name) == ["fast", "deep"])
        let put = client.log.last { $0.method == "PUT" && $0.path == "/api/config" }
        #expect(put?.query == ["profile": "wren"])
        #expect(put?.body?["config"]?["delegation"]?["backends"]?["model_map"]?["options"]?.array?.count == 2)
    }
}
