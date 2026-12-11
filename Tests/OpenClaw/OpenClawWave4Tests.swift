// Wave 4 tests: Domain 2 — Gateway Config (effective config, exact hash without configRevisionHash fallback,
// uiHints.help, replacePaths), Secrets & Env (regex, env empty value, secret placeholder rejection, allowedHosts
// secret-only, bulk .env), Exec Approvals (preserve inherited defaults, Pending/Grants/History), Voice & Speech
// (tts.* config without clobbering inbound/tagged, Voice Wake 32/64 UTF-16 caps), Model Providers (unavailable,
// env key removal hidden, per-profile probe, authOrderSet, fallback replacePaths), and Web Search (testProvider.id,
// modelProvider+modelId pairing, credentialPath patching).

import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Wave 4 Domain 2 (Config, Secrets, Approvals, Voice, Models, Web Search)")
struct OpenClawWave4Tests {

    private static let sampleAccount = GatewayAccount(
        id: "oc-w4",
        baseURL: URL(string: "https://example.com")!,
        kind: .openclaw,
        username: nil,
        label: "Demo",
        engine: .openclaw
    )

    // MARK: - Secrets & Env Validator + Bulk .env

    @Test("Secrets validator enforces regex, allows empty env, rejects placeholders, and never sends allowedHosts on env")
    func secretsValidatorAndDotEnv() throws {
        // Env allows empty value and MUST NOT emit allowedHosts
        let envRes = OpenClawSecretsValidator.buildSetParams(
            name: " app_mode ",
            value: "",
            kind: "env",
            allowedHostsRaw: "api.example.com",
            includeAllowedHosts: true
        )
        guard case .success(let envParams) = envRes else {
            Issue.record("Expected valid env params")
            return
        }
        #expect(envParams["name"]?.string == "APP_MODE")
        #expect(envParams["value"]?.string == "")
        #expect(envParams["kind"]?.string == "env")
        #expect(envParams["allowedHosts"] == nil)

        // Secret rejects empty and placeholder values like "***"
        if case .success = OpenClawSecretsValidator.buildSetParams(name: "MY_API_KEY", value: "", kind: "secret", allowedHostsRaw: "", includeAllowedHosts: true) {
            Issue.record("Empty secret must fail")
        }
        if case .success = OpenClawSecretsValidator.buildSetParams(name: "MY_API_KEY", value: "***", kind: "secret", allowedHostsRaw: "", includeAllowedHosts: true) {
            Issue.record("Placeholder secret must fail")
        }
        if case .success = OpenClawSecretsValidator.buildSetParams(name: "9BAD-KEY", value: "abc", kind: "env", allowedHostsRaw: "", includeAllowedHosts: false) {
            Issue.record("Invalid key name must fail")
        }

        // Secret with allowedHosts deduplicates and emits allowedHosts
        let secRes = OpenClawSecretsValidator.buildSetParams(
            name: "demo_token",
            value: "real-secret-val",
            kind: "secret",
            allowedHostsRaw: "api.example.com, api.example.com\nalt.example.com",
            includeAllowedHosts: true
        )
        guard case .success(let secParams) = secRes else {
            Issue.record("Expected valid secret params")
            return
        }
        #expect(secParams["name"]?.string == "DEMO_TOKEN")
        #expect(secParams["allowedHosts"]?.array?.compactMap(\.string) == ["api.example.com", "alt.example.com"])

        // Bulk `.env` parser
        let parsed = OpenClawSecretsValidator.parseDotEnv("""
        # comment
        export DEMO_API_KEY="val-1"
        LOG_LEVEL=debug # inline
        EMPTY_ENV=
        BAD-NAME=123
        MASKED_TOKEN=***
        """)
        #expect(parsed.entries.count == 3)
        #expect(parsed.entries.first(where: { $0.name == "DEMO_API_KEY" })?.kind == "secret")
        #expect(parsed.entries.first(where: { $0.name == "LOG_LEVEL" })?.kind == "env")
        #expect(parsed.entries.first(where: { $0.name == "LOG_LEVEL" })?.value == "debug")
        #expect(parsed.entries.first(where: { $0.name == "EMPTY_ENV" })?.value == "")
        #expect(parsed.invalidLines.count == 2)
    }

    // MARK: - Voice Wake Validator

    @Test("VoiceWake validator preserves commas in newline-delimited phrases and enforces 32 phrases / 64 UTF-16 cap")
    func voiceWakeValidation() {
        let ok = OpenClawVoiceWakeValidator.parseLines("hey, claw\nopen claw")
        #expect(ok.error == nil)
        #expect(ok.triggers == ["hey, claw", "open claw"])
        #expect(ok.willRestoreDefaults == false)

        let empty = OpenClawVoiceWakeValidator.parseLines("  \n  ")
        #expect(empty.error == nil)
        #expect(empty.willRestoreDefaults == true)

        let tooMany = (1...33).map { "phrase \($0)" }.joined(separator: "\n")
        #expect(OpenClawVoiceWakeValidator.parseLines(tooMany).error != nil)

        let tooLong = String(repeating: "a", count: 65)
        #expect(OpenClawVoiceWakeValidator.parseLines(tooLong).error != nil)
    }

    // MARK: - Exec Approvals Policy, Pending, Grants & History

    @Test("ExecPolicyBuilder preserves unset/inherited defaults instead of locking resolvedDefaults into file.defaults")
    func execPolicyPreservesInheritedDefaults() {
        let updated = OpenClawExecPolicyBuilder.buildUpdatedFile(
            existingFile: ["version": .number(1), "agents": .object(["otto": .object([:])])],
            securityChoice: "allowlist",
            askChoice: OpenClawExecPolicyBuilder.inheritSentinel,
            askFallbackChoice: OpenClawExecPolicyBuilder.inheritSentinel,
            autoAllowSkillsChoice: OpenClawExecPolicyBuilder.inheritSentinel
        )
        let defs = updated["defaults"]?.object
        #expect(defs?["security"]?.string == "allowlist")
        #expect(defs?["ask"] == nil)
        #expect(defs?["askFallback"] == nil)
        #expect(defs?["autoAllowSkills"] == nil)
        #expect(updated["agents"]?["otto"] != nil)

        // Setting all back to inherit removes `defaults` completely
        let cleared = OpenClawExecPolicyBuilder.buildUpdatedFile(
            existingFile: updated,
            securityChoice: OpenClawExecPolicyBuilder.inheritSentinel,
            askChoice: OpenClawExecPolicyBuilder.inheritSentinel,
            askFallbackChoice: OpenClawExecPolicyBuilder.inheritSentinel,
            autoAllowSkillsChoice: OpenClawExecPolicyBuilder.inheritSentinel
        )
        #expect(cleared["defaults"] == nil)
    }

    @Test("ExecApprovalsModel loads Pending/Grants/History with expiry detection and presentation parsing")
    @MainActor
    func execApprovalsPendingGrantsHistory() async throws {
        let fake = FakeOpenClawNativeClient()
        let pastMs = (Date().timeIntervalSince1970 - 600) * 1000
        let futureMs = (Date().timeIntervalSince1970 + 3600) * 1000
        fake.on("exec.approval.list") { _, _ in
            .array([.object(["id": .string("e1"), "request": .object(["command": .string("git status"), "agentId": .string("otto")]), "allowedDecisions": .array([.string("allow-once"), .string("deny")])])])
        }
        fake.on("plugin.approval.list") { _, _ in .array([]) }
        fake.on("openclaw.approval.list") { _, _ in
            .array([.object(["id": .string("s1"), "request": .object(["title": .string("Update config")])])])
        }
        fake.on("node.list") { _, _ in .object(["nodes": .array([])]) }
        fake.on("agents.list") { _, _ in .object(["defaultId": .string("otto"), "agents": .array([.object(["id": .string("otto")])])]) }
        fake.on("config.get") { _, _ in .object(["hash": .string("c1"), "config": .object([:])]) }
        fake.on("exec.approvals.get") { _, _ in
            .object(["path": .string("/tmp/exec.json"), "exists": .bool(true), "hash": .string("h1"), "file": .object(["version": .number(1)]), "resolvedDefaults": .object(["security": .string("allowlist"), "ask": .string("on-miss")])])
        }
        fake.on("exec.approval.grants.list") { _, _ in
            .object(["grants": .array([
                .object(["grantId": .string("g-exp"), "command": .string("ls"), "agentId": .string("otto"), "useCount": .number(2), "expiresAtMs": .number(pastMs)]),
                .object(["grantId": .string("g-act"), "command": .string("pwd"), "agentId": .string("otto"), "useCount": .number(1), "expiresAtMs": .number(futureMs)]),
            ])])
        }
        fake.on("approval.history") { _, _ in
            .object([
                "items": .array([
                    .object([
                        "id": .string("hist-1"),
                        "kind": .string("exec"),
                        "status": .string("allowed"),
                        "decision": .string("allow-once"),
                        "reason": .string("user"),
                        "source": .object(["agentId": .string("otto")]),
                        "resolver": .object(["label": .string("Operator")]),
                        "presentation": .object(["commandText": .string("npm test")]),
                    ]),
                ]),
                "nextCursor": .string("cur-2"),
            ])
        }

        let model = OpenClawExecApprovalsModel(client: fake, account: Self.sampleAccount)
        await model.load()

        // Policy keeps inherited sentinels because `file.defaults` was absent
        #expect(model.securityChoice == OpenClawExecPolicyBuilder.inheritSentinel)
        #expect(model.resolvedSecurity == "allowlist")

        // Pending enforces allowedDecisions & system-agent canAllowAlways == false
        #expect(model.pendingItems.count == 2)
        #expect(model.pendingItems.first(where: { $0.id == "e1" })?.canAllowAlways == false)
        #expect(model.pendingItems.first(where: { $0.id == "s1" })?.canAllowAlways == false)

        // Grants distinguishes expired vs active
        #expect(model.grants.first(where: { $0.id == "g-exp" })?.isActive() == false)
        #expect(model.grants.first(where: { $0.id == "g-act" })?.isActive() == true)

        // History parses presentation.commandText, resolver, and cursor
        #expect(model.history.first?.commandOrTitle == "npm test")
        #expect(model.history.first?.resolverLabel == "Operator")
        #expect(model.historyNextCursor == "cur-2")
    }

    // MARK: - Gateway Config (`hash` without bogus fallback, `uiHints.help`, `replacePaths`)

    @Test("OpenClawConfigModel uses exact hash, detects unapplied revision, reads uiHints.help, and computes replacePaths")
    @MainActor
    func gatewayConfigExactHashAndHints() async throws {
        let fake = FakeOpenClawNativeClient()
        fake.on("config.get") { _, _ in
            .object([
                "path": .string("/Users/me/.openclaw/config.json5"),
                "exists": .bool(true),
                "valid": .bool(true),
                "configRevisionHash": .string("rev-only-not-basehash"),
                "appliedConfigHash": .string("rev-older"),
                "sourceConfig": .object(["tools": .object(["web": .object(["search": .object(["enabled": .bool(true)])])])]),
            ])
        }
        fake.on("config.schema") { _, _ in
            .object([
                "schema": .object(["properties": .object(["tools": .object(["type": .string("object")])])]),
                "uiHints": .object(["tools": .object(["label": .string("Tools"), "help": .string("Configure tool behavior")])]),
            ])
        }

        let model = OpenClawConfigModel(client: fake, account: Self.sampleAccount)
        await model.load()
        // Must NOT fall back to `configRevisionHash` when `hash` is missing!
        #expect(model.baseHash == nil)
        #expect(model.hasUnappliedChanges == true)
        #expect(model.sections.first(where: { $0.id == "tools" })?.help == "Configure tool behavior")
        #expect(OpenClawConfigSchemaSupport.needsReplacePath(original: .array([.string("a"), .string("b")]), updatedArrayCount: 1) == true)
        #expect(OpenClawConfigSchemaSupport.needsReplacePath(original: .array([.string("a")]), updatedArrayCount: 2) == false)
    }

    // MARK: - Voice & Speech (`tts.*` config without clobbering `inbound`)

    @Test("OpenClawVoiceModel patches tts.* directly without clobbering inbound mode or calling tts.enable/disable")
    @MainActor
    func voiceModelTtsConfigIntegrity() async throws {
        let fake = FakeOpenClawNativeClient()
        let patchedRaw = Locked<String?>(nil)
        fake.on("config.get") { _, _ in
            .object(["hash": .string("vh1"), "sourceConfig": .object(["tts": .object(["auto": .string("inbound"), "provider": .string("openai")])])])
        }
        fake.on("config.patch") { params, _ in
            patchedRaw.set(params["raw"]?.string)
            return .object(["ok": .bool(true), "hash": .string("vh2")])
        }
        fake.on("tts.enable") { _, _ in Issue.record("Must not mix tts.enable prefs with tts.* config"); return .object([:]) }
        fake.on("tts.disable") { _, _ in Issue.record("Must not mix tts.disable prefs with tts.* config"); return .object([:]) }
        fake.on("tts.status") { _, _ in .object(["enabled": .bool(true), "auto": .string("inbound"), "provider": .string("openai"), "providerStates": .array([])]) }
        fake.on("talk.catalog") { _, _ in .object(["modes": .array([.string("realtime")]), "realtime": .object(["providers": .array([])])]) }
        fake.on("talk.config") { _, _ in .object(["config": .object([:])]) }
        fake.on("voicewake.get") { _, _ in .object(["triggers": .array([.string("hey, claw")])]) }

        let model = OpenClawVoiceModel(client: fake, account: Self.sampleAccount)
        await model.load()
        #expect(model.ttsAutoMode == "inbound")
        #expect(model.wakeTriggersText == "hey, claw")

        model.ttsPersonaDraft = "warm"
        await model.saveTTSConfig()
        let raw = try #require(patchedRaw.value)
        let parsed = try JSONValue.parseFast(Data(raw.utf8))
        #expect(parsed["tts"]?["auto"]?.string == "inbound")
        #expect(parsed["tts"]?["persona"]?.string == "warm")
    }

    // MARK: - Model Providers (`unavailable`, env key removal hidden, fallback `replacePaths`)

    @Test("OpenClawModelsModel hides Remove Key on env credentials, surfaces unavailable, and sends replacePaths on fallback shrink")
    @MainActor
    func modelsEnvGuardAndFallbacksReplacePaths() async throws {
        let fake = FakeOpenClawNativeClient()
        let capturedReplacePaths = Locked<[String]>([])
        fake.on("agents.list") { _, _ in .object(["agents": .array([])]) }
        fake.on("models.authStatus") { _, _ in
            .object([
                "providers": .array([
                    .object(["provider": .string("openai"), "displayName": .string("OpenAI"), "status": .string("ok"), "apiKey": .object(["source": .string("env"), "envVar": .string("OPENAI_API_KEY")]), "profiles": .array([])]),
                    .object(["provider": .string("anthropic"), "displayName": .string("Anthropic"), "status": .string("ok"), "apiKey": .object(["source": .string("config")]), "profiles": .array([])]),
                ]),
                "providerCapabilities": .array([]),
                "unavailable": .object(["code": .string("PREPARED_MODEL_AUTH_UNAVAILABLE"), "message": .string("Runtime auth starting")]),
            ])
        }
        fake.on("models.list") { _, _ in .object(["models": .array([])]) }
        fake.on("config.get") { _, _ in
            .object([
                "hash": .string("mh1"),
                "sourceConfig": .object([
                    "agents": .object(["defaults": .object(["model": .object(["primary": .string("openai/gpt-5"), "fallbacks": .array([.string("anthropic/claude-sonnet-4-6"), .string("google/gemini-2.5-pro")])])])]),
                ]),
            ])
        }
        fake.on("config.patch") { params, _ in
            capturedReplacePaths.set((params["replacePaths"]?.array ?? []).compactMap(\.string))
            return .object(["ok": .bool(true), "hash": .string("mh2")])
        }

        let model = OpenClawModelsModel(client: fake, account: Self.sampleAccount)
        await model.load(refresh: false)
        #expect(model.unavailableBanner?.contains("Runtime auth starting") == true)
        #expect(model.providers.first(where: { $0.id == "openai" })?.canRemoveApiKey == false)
        #expect(model.providers.first(where: { $0.id == "anthropic" })?.canRemoveApiKey == true)

        // Shrinking fallbacks from 2 -> 1 MUST pass `replacePaths: ["agents.defaults.model.fallbacks"]`
        model.defaultFallbacks = ["anthropic/claude-sonnet-4-6"]
        await model.saveDefaultModels()
        #expect(capturedReplacePaths.value == ["agents.defaults.model.fallbacks"])
    }

    // MARK: - Web Search Server Guard & Path Builder

    @Test("OpenClawWebSearchSupport enforces route.testable/testProvider.id, modelProvider+modelId pairing, and nested credentialPatch")
    func webSearchSupportGuards() throws {
        // Non-testable route with no testProvider -> rejected client-side
        if case .success = OpenClawWebSearchSupport.buildTestParams(
            query: "swift", routeKind: "native", routeTestable: false, testProviderId: nil,
            agentId: "otto", modelProvider: "openai", modelId: "gpt-5"
        ) {
            Issue.record("Untestable native route with no testProvider must be blocked")
        }

        // Native route WITH fallback testProvider -> sends `providerId: testProvider.id` and BOTH modelProvider+modelId
        let fb = OpenClawWebSearchSupport.buildTestParams(
            query: "swift", routeKind: "native", routeTestable: false, testProviderId: "brave",
            agentId: "otto", modelProvider: "openai", modelId: "gpt-5"
        )
        guard case .success(let fbParams) = fb else {
            Issue.record("Expected valid fallback test params")
            return
        }
        #expect(fbParams["providerId"]?.string == "brave")
        #expect(fbParams["modelProvider"]?.string == "openai")
        #expect(fbParams["modelId"]?.string == "gpt-5")

        // Managed testable route -> omits `providerId`; incomplete modelProvider (nil modelId) omits BOTH!
        let mg = OpenClawWebSearchSupport.buildTestParams(
            query: "swift", routeKind: "managed", routeTestable: true, testProviderId: "brave",
            agentId: nil, modelProvider: "openai", modelId: nil
        )
        guard case .success(let mgParams) = mg else {
            Issue.record("Expected valid managed test params")
            return
        }
        #expect(mgParams["providerId"] == nil)
        #expect(mgParams["modelProvider"] == nil)
        #expect(mgParams["modelId"] == nil)

        // Nested dot-path patch for credentialPath
        let patch = OpenClawWebSearchSupport.nestedPatch(dotPath: "plugins.entries.brave.config.webSearch.apiKey", value: .string("demo-k"))
        #expect(patch["plugins"]?["entries"]?["brave"]?["config"]?["webSearch"]?["apiKey"]?.string == "demo-k")
    }
}
