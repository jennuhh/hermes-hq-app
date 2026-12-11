// [ui-prefs-sync] Repro & regression tests for:
// 1. Cross-bot favorites & recents consistency (hidden shortlists, normalized default profile, cold catalog, aliases).
// 2. Cross-device `SettingsSync` reliability (3-way list/record merge for concurrent add+remove, clock skew, sign-out
//    bookkeeping, synchronous pre-background flush, folded-providers sync).
// 3. Bidirectional sync with native Hermes Desktop & Webapp (`ui-preferences.json` file store + `/api/ui-preferences`
//    HTTP channel + Desktop visibility translation + Mac -> GatewaySync -> iPhone bridge).

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

// MARK: - 1. Cross-Bot Favorites & Recents Consistency Repro Tests

@Suite("Menus · cross-bot favorites consistency")
@MainActor
struct CrossBotFavoritesConsistencyTests {
    private final class StubChat: ChatModelControlling {
        let client: any GatewayClient = FakeGatewayClient()
        let account = GatewayAccount(id: "http://example.com:9119|me", baseURL: URL(string: "http://example.com:9119")!,
                                     kind: .password, username: "me", label: "example")
        var profileParam: String?
        var runtimeSessionId: String?
        var connection: ConnectionState = .ready
        var modelState = ChatModelState()

        init(profile: String?, runtime: String?, model: String, provider: String) {
            self.profileParam = profile
            self.runtimeSessionId = runtime
            self.modelState = ChatModelState(model: model, provider: provider, reasoningEffort: "medium", fast: false)
        }

        func sessionCall(_ method: String, timeout: Duration, runtime: SessionCallRuntime,
                         params: @escaping (String?) -> [String: JSONValue]) async throws -> JSONValue { .object([:]) }
        func applyModelSwitch(_ model: String, provider: String) { modelState.model = model; modelState.provider = provider }
        func applyReasoning(_ effort: String) { modelState.reasoningEffort = effort }
        func applyFast(_ on: Bool) { modelState.fast = on }
        func applyApprovalMode(_ mode: String) { modelState.approvalMode = mode }
        func applyYolo(_ on: Bool) { modelState.yolo = on }
    }

    private func freshDefaults() -> UserDefaults {
        let suite = "hq.crossbot.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeOptions(model: String, provider: String) -> ModelOptions {
        ModelOptions(providers: [
            ModelProviderRow(slug: "openai-codex", name: "ChatGPT or Codex Subscription",
                             models: ["gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-astra"],
                             aliases: ["codex"], capabilities: [:]),
            ModelProviderRow(slug: "anthropic", name: "Anthropic",
                             models: ["claude-opus-5-5", "claude-sonnet-5"],
                             aliases: [], capabilities: [:]),
        ], model: model, provider: provider)
    }

    /// Repro: hiding models in ProviderPrefs previously made different bots show different Favorites depending on
    /// which model each bot currently had selected (via `keep`), and poisoned `missingStars` per profile.
    @Test func hiddenModelsStillShowIdenticalFavoritesAcrossAllBots() {
        let savedActive = ProviderPrefs.active
        defer { ProviderPrefs.setActive(savedActive) }

        var pPrefs = ProviderPrefs()
        pPrefs.setHidden(true, provider: "openai-codex", model: "gpt-6.1-terra")
        pPrefs.setHidden(true, provider: "openai-codex", model: "gpt-6.2-sol")
        ProviderPrefs.setActive(pPrefs)

        let defaults = freshDefaults()
        let cache = ModelCatalogCache()
        let prefs = ModelPrefs(accountId: "http://example.com:9119|me", defaults: defaults)
        prefs.setFavorites(["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol", "openai-codex::gpt-6.2-astra"])

        let otto = StubChat(profile: nil, runtime: "rt-otto", model: "gpt-6.1-terra", provider: "openai-codex")
        let herald = StubChat(profile: "herald", runtime: "rt-herald", model: "gpt-6.2-astra", provider: "openai-codex")
        let ivy = StubChat(profile: "ivy", runtime: "rt-ivy", model: "claude-opus-5-5", provider: "anthropic")

        let ctxOtto = ModelMenuContext(chat: otto, prefs: prefs, cache: cache)
        let ctxHerald = ModelMenuContext(chat: herald, prefs: prefs, cache: cache)
        let ctxIvy = ModelMenuContext(chat: ivy, prefs: prefs, cache: cache)

        for (ctx, m, p) in [(ctxOtto, "gpt-6.1-terra", "openai-codex"),
                            (ctxHerald, "gpt-6.2-astra", "openai-codex"),
                            (ctxIvy, "claude-opus-5-5", "anthropic")] {
            let raw = makeOptions(model: m, provider: p)
            cache.store(raw, for: ctx.key)
            ctx.noteCatalog(cache.cached(ctx.key), raw: raw)
        }

        let expected = ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol", "openai-codex::gpt-6.2-astra"]
        #expect(ctxOtto.input().favorites.map(\.key) == expected)
        #expect(ctxHerald.input().favorites.map(\.key) == expected)
        #expect(ctxIvy.input().favorites.map(\.key) == expected)
        #expect(ctxOtto.sheetFavorites().map(\.key) == expected)
        #expect(ctxHerald.sheetFavorites().map(\.key) == expected)
        #expect(ctxIvy.sheetFavorites().map(\.key) == expected)

        // None of the hidden-but-configured models should have poisoned missingStars.
        #expect(prefs.missingStars(profile: "").isEmpty)
        #expect(prefs.missingStars(profile: "herald").isEmpty)
        #expect(prefs.missingStars(profile: "ivy").isEmpty)

        // Meanwhile, the provider sections themselves STILL respect the hidden shortlist.
        #expect(ctxIvy.models().filter { $0.provider == "openai-codex" }.map(\.id) == ["gpt-6.2-astra"])
    }

    /// Repro: default bot chats keyed under `""` and `"default"` previously missed each other's sibling catalogs,
    /// knownProviders, and missingStars.
    @Test func defaultProfileKeyNormalizesEmptyAndDefault() {
        let defaults = freshDefaults()
        let cache = ModelCatalogCache()
        let prefs = ModelPrefs(accountId: "http://example.com:9119|me", defaults: defaults)
        prefs.setFavorites(["openai-codex::gpt-6.1-terra"])

        let chatEmpty = StubChat(profile: nil, runtime: "rt-1", model: "gpt-6.1-terra", provider: "openai-codex")
        let chatDefault = StubChat(profile: "default", runtime: "rt-2", model: "gpt-6.2-sol", provider: "openai-codex")
        let ctxEmpty = ModelMenuContext(chat: chatEmpty, prefs: prefs, cache: cache)
        let ctxDefault = ModelMenuContext(chat: chatDefault, prefs: prefs, cache: cache)

        let raw = makeOptions(model: "gpt-6.1-terra", provider: "openai-codex")
        cache.store(raw, for: ctxEmpty.key)
        ctxEmpty.noteCatalog(cache.cached(ctxEmpty.key), raw: raw)

        // chatDefault has no catalog of its own yet, but shares the default profile with chatEmpty.
        #expect(prefs.knownProviders(profile: "default") == ["openai-codex", "anthropic"])
        #expect(ctxDefault.input().favorites.map(\.key) == ["openai-codex::gpt-6.1-terra"])
    }

    /// Repro: cold chat (no own catalog yet) previously dropped recents and reported `isCurrentFavorite == false` so
    /// the Switch Model star button offered "Add" for an already-starred model and unstarring happened on tap.
    @Test func coldChatResolvesRecentsFromSiblingAndPreservesCurrentFavoriteFlag() {
        let defaults = freshDefaults()
        let cache = ModelCatalogCache()
        let prefs = ModelPrefs(accountId: "http://example.com:9119|me", defaults: defaults)
        prefs.setFavorites(["openai-codex::gpt-6.1-terra"])
        prefs.remember(ModelChoice(id: "claude-opus-5-5", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic"))

        let warm = StubChat(profile: "herald", runtime: "rt-warm", model: "gpt-6.1-terra", provider: "openai-codex")
        let cold = StubChat(profile: "herald", runtime: "rt-cold", model: "gpt-6.1-terra", provider: "openai-codex")
        let ctxWarm = ModelMenuContext(chat: warm, prefs: prefs, cache: cache)
        let ctxCold = ModelMenuContext(chat: cold, prefs: prefs, cache: cache)

        cache.store(makeOptions(model: "gpt-6.1-terra", provider: "openai-codex"), for: ctxWarm.key)

        // Cold chat inherits recents from its bot's sibling catalog.
        let coldInput = ctxCold.input()
        #expect(coldInput.recents.map(\.id) == ["claude-opus-5-5"])
        #expect(coldInput.isCurrentFavorite == true)

        // Even with ZERO catalogs cached at all (first launch), ModelPanelState.isCurrentFavorite stays true.
        let bareCache = ModelCatalogCache()
        let ctxBare = ModelMenuContext(chat: cold, prefs: prefs, cache: bareCache)
        let panelState = ModelPanelModel.build(ctxBare.input())
        #expect(panelState.favorites.isEmpty)
        #expect(panelState.isCurrentFavorite == true)
    }

    /// Repro: starring a model via a provider alias (`codex::gpt-6.1-terra`) still resolves cleanly against the
    /// catalog's canonical `openai-codex` row, and `canonicalProvider` normalizes before writing.
    @Test func providerAliasFavoriteResolvesAndCanonicalizes() {
        let defaults = freshDefaults()
        let cache = ModelCatalogCache()
        let prefs = ModelPrefs(accountId: "http://example.com:9119|me", defaults: defaults)
        prefs.setFavorites(["codex::gpt-6.1-terra"])

        let chat = StubChat(profile: nil, runtime: "rt-1", model: "gpt-6.1-terra", provider: "codex")
        let ctx = ModelMenuContext(chat: chat, prefs: prefs, cache: cache)
        let raw = makeOptions(model: "gpt-6.1-terra", provider: "openai-codex")
        cache.store(raw, for: ctx.key)

        #expect(ctx.canonicalProvider("codex") == "openai-codex")
        #expect(ctx.sheetFavorites().map(\.key) == ["openai-codex::gpt-6.1-terra"])
        #expect(ctx.input().favorites.map(\.key) == ["openai-codex::gpt-6.1-terra"])
    }
}

// MARK: - 2. Cross-Device SettingsSync Favorites & Sign-Out Regression Tests

@Suite("Sync · favorites 3-way merge, clock skew & sign-out")
@MainActor
struct SettingsSyncFavoritesRegressionTests {
    @MainActor final class PairDevice {
        let sync: GatewaySync
        let defaults: UserDefaults
        let settings: SettingsSync
        let prefs: ModelPrefs
        let accountId: String
        let dir: URL
        var clock: Double = 1_000_000

        init(_ name: String, server: SyncFakeServer, accountId: String = "http://example.com:9119|me",
             defaults existingDefaults: UserDefaults? = nil, dir existingDir: URL? = nil) {
            self.accountId = accountId
            defaults = existingDefaults ?? UserDefaults(suiteName: "hq.sync.fav.\(name).\(UUID().uuidString)")!
            dir = existingDir ?? FileManager.default.temporaryDirectory.appending(path: "sync-fav-\(UUID().uuidString)")
            let client = FakeGatewayClient()
            client.onCall { method, params in server.handle(method, params) }
            sync = GatewaySync(client: client, accountId: accountId, deviceName: name, defaults: defaults, knownDirectory: dir,
                               defaultRow: { RosterProfile(json: server.row) })
            sync.debounceNanoseconds = 1_000_000_000_000
            sync.backoffUnit = 0.001
            settings = SettingsSync(library: false, accountId: accountId, defaults: defaults)
            prefs = ModelPrefs(accountId: accountId, defaults: defaults)
            let readClock: () -> Double = { [unowned self] in self.clock }
            sync.now = readClock
            settings.now = readClock
            settings.syncChanged = { [weak sync] in sync?.changed("settings") }
        }

        func start() { sync.register(settings) }
        func shutdown() { settings.close(); sync.shutdown() }

        func round() async {
            settings.checkNow()
            sync.pulled()
            await sync.flushNow()
            sync.pulled()
        }
    }

    /// Repro: concurrent exclusion (unstar on Phone) + addition (star on Mac) previously clobbered one side under
    /// whole-blob LWW. With 3-way `rebaseList`, BOTH the exclusion and the addition survive.
    @Test func concurrentUnstarAndStarBothSurvive() async {
        let server = SyncFakeServer()
        let phone = PairDevice("iPhone", server: server)
        let mac = PairDevice("Mac", server: server)
        phone.start(); mac.start()
        defer { phone.shutdown(); mac.shutdown() }

        phone.prefs.setFavorites(["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol", "openai-codex::gpt-6.2-astra"])
        await phone.round()
        await mac.round()
        #expect(mac.prefs.favorites == ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol", "openai-codex::gpt-6.2-astra"])

        // Offline concurrent edits: Phone excludes gpt-6.2-sol; Mac adds cursor::composer-2.5.
        phone.clock += 5
        phone.prefs.toggleFavorite(provider: "openai-codex", model: "gpt-6.2-sol")
        phone.settings.checkNow()

        mac.clock += 10
        mac.prefs.toggleFavorite(provider: "cursor", model: "composer-2.5")
        mac.settings.checkNow()

        await mac.round()     // Mac pushes first
        await phone.round()   // Phone rebases its exclusion over Mac's addition and pushes merged list
        await mac.round()     // Mac adopts merged list

        let expected = ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-astra", "cursor::composer-2.5"]
        #expect(phone.prefs.favorites == expected)
        #expect(mac.prefs.favorites == expected)
    }

    /// Repro: a device whose wall clock lags behind another device previously had its star/unstar silently ignored.
    @Test func clockSkewDoesNotDropFavoritesOrExclusions() async {
        let server = SyncFakeServer()
        let mac = PairDevice("Mac", server: server)
        let phone = PairDevice("iPhone", server: server)
        mac.clock = 2_000_000
        phone.clock = 1_900_000   // 100 seconds behind Mac!
        mac.start(); phone.start()
        defer { mac.shutdown(); phone.shutdown() }

        mac.prefs.setFavorites(["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol"])
        await mac.round()
        await phone.round()
        #expect(phone.prefs.favorites == ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol"])

        // Phone (with lagging wall clock) removes gpt-6.2-sol. Monotonic stamp guarantees > mac's adopted stamp.
        phone.prefs.toggleFavorite(provider: "openai-codex", model: "gpt-6.2-sol")
        await phone.round()
        await mac.round()

        #expect(mac.prefs.favorites == ["openai-codex::gpt-6.1-terra"])
    }

    /// Repro: signing out deleted `ModelPrefs` without clearing `SettingsSync` per-account stamps, so re-signing in
    /// left favorites blank or wrote `null` over every other device.
    @Test func signOutAndReSignInRestoresFavoritesWithoutWipingGateway() async {
        let server = SyncFakeServer()
        let mac = PairDevice("Mac", server: server)
        let phone = PairDevice("iPhone", server: server)
        mac.start(); phone.start()
        defer { mac.shutdown() }

        mac.prefs.setFavorites(["openai-codex::gpt-6.1-terra", "cursor::composer-2.5"])
        mac.prefs.setFoldedProviders(["openrouter"])
        await mac.round()
        await phone.round()
        #expect(phone.prefs.favorites == ["openai-codex::gpt-6.1-terra", "cursor::composer-2.5"])
        #expect(phone.prefs.foldedProviders == ["openrouter"])

        // Sign out on Phone (same cleanup `AppModel.purgeAccountCaches` runs).
        let phoneDefaults = phone.defaults
        let phoneDir = phone.dir
        phone.shutdown()
        ModelPrefs.forget(accountId: phone.accountId, defaults: phoneDefaults)
        SettingsSync.forgetAccountKeys(accountId: phone.accountId, defaults: phoneDefaults, knownDirectory: phoneDir)
        #expect(ModelPrefs(accountId: phone.accountId, defaults: phoneDefaults).favorites.isEmpty)

        // Sign back in on Phone: takes gateway's copy without wiping Mac.
        let phoneAgain = PairDevice("iPhone", server: server, defaults: phoneDefaults, dir: phoneDir)
        phoneAgain.start()
        defer { phoneAgain.shutdown() }
        let writesBefore = server.writes
        await phoneAgain.round()
        await mac.round()

        #expect(phoneAgain.prefs.favorites == ["openai-codex::gpt-6.1-terra", "cursor::composer-2.5"])
        #expect(phoneAgain.prefs.foldedProviders == ["openrouter"])
        #expect(mac.prefs.favorites == ["openai-codex::gpt-6.1-terra", "cursor::composer-2.5"])
        #expect(server.writes == writesBefore, "re-signing in must not overwrite the gateway")
    }

    /// Repro: synchronous `checkNow()` makes `sync.hasPending` true immediately (no 300 ms debounce race before background).
    @Test func checkNowMarksPendingSynchronouslyBeforeBackgroundFlush() async {
        let server = SyncFakeServer()
        let phone = PairDevice("iPhone", server: server)
        phone.start()
        defer { phone.shutdown() }
        await phone.round()

        #expect(!phone.sync.hasPending)
        phone.prefs.toggleFavorite(provider: "openai-codex", model: "gpt-6.1-terra")
        phone.settings.checkNow()
        #expect(phone.sync.hasPending)
    }
}

// MARK: - 3. Native Hermes Desktop / Webapp `ui-preferences` Sync Tests

@Suite("Sync · native Hermes ui-preferences bridge")
@MainActor
struct UiPreferencesSyncTests {
    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ui-prefs-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func freshDefaults() -> UserDefaults {
        let suite = "hq.uiprefs.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func sampleProviders() -> [ModelProviderRow] {
        [
            ModelProviderRow(slug: "openai-codex", name: "ChatGPT or Codex Subscription",
                             models: ["gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-sol-fast", "gpt-6.2-astra", "gpt-6-luna"],
                             aliases: ["codex"], capabilities: [:]),
            ModelProviderRow(slug: "openrouter", name: "OpenRouter",
                             models: ["deepseek/deepseek-v4", "qwen/qwen3-coder"],
                             aliases: [], capabilities: [:]),
            ModelProviderRow(slug: "cursor", name: "Cursor Subscription",
                             models: ["composer-2.5", "opus-5.5", "sonnet-5.5"],
                             aliases: [], capabilities: [:]),
        ]
    }

    @Test func fileStorePreservesUnrelatedKeysHandlesProfileRootAndRecoversCorruptAndStaleLocks() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        // Profile-root rule: `<root>/profiles/herald` resolves to `<root>/ui-preferences.json`.
        let profileDir = root.appending(path: "profiles/herald", directoryHint: .isDirectory)
        let resolved = UiPreferencesFileStore.storeFile(for: profileDir)
        #expect(resolved.path == root.resolvingSymlinksInPath().appending(path: "ui-preferences.json").path)

        // Seed file as Hermes Desktop would write it, including unrelated Desktop-only keys.
        let initial = try UiPreferencesFileStore.write(changes: [
            "hermes-desktop-theme-v2": "\"catppuccin\"",
            UiPreferencesKeys.favoriteModels: #"["openai-codex::gpt-6.1-terra"]"#,
        ], at: resolved)
        #expect(initial.revision == 1 && !initial.generation.isEmpty)

        // Update favorites: unrelated theme key MUST survive untouched.
        let updated = try UiPreferencesFileStore.write(changes: [
            UiPreferencesKeys.favoriteModels: #"["openai-codex::gpt-6.1-terra","cursor::composer-2.5"]"#,
        ], at: resolved)
        #expect(updated.revision == 2 && updated.generation == initial.generation)
        #expect(updated.values["hermes-desktop-theme-v2"] == "\"catppuccin\"")
        #expect(updated.values[UiPreferencesKeys.favoriteModels] == #"["openai-codex::gpt-6.1-terra","cursor::composer-2.5"]"#)

        // Seed mode only adds absent keys, never overwrites existing ones.
        let seeded = try UiPreferencesFileStore.write(changes: [
            UiPreferencesKeys.favoriteModels: #"["should-not-overwrite"]"#,
            UiPreferencesKeys.collapsedProviders: #"["openrouter"]"#,
        ], seed: true, at: resolved)
        #expect(seeded.values[UiPreferencesKeys.favoriteModels] == #"["openai-codex::gpt-6.1-terra","cursor::composer-2.5"]"#)
        #expect(seeded.values[UiPreferencesKeys.collapsedProviders] == #"["openrouter"]"#)

        // Corrupt JSON is backed up to `.corrupt-*` and starts a new generation.
        try Data("{not json".utf8).write(to: resolved)
        let recovered = try UiPreferencesFileStore.write(changes: [
            UiPreferencesKeys.favoriteModels: #"["cursor::opus-5.5"]"#,
        ], at: resolved)
        #expect(recovered.revision == 1 && recovered.generation != initial.generation)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(files.contains { $0.hasPrefix("ui-preferences.json.corrupt-") })

        // Stale lock (>10 s old) is broken automatically.
        let lockDir = resolved.deletingLastPathComponent().appending(path: "ui-preferences.json.lock")
        try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: false)
        try "99999-dead".write(to: lockDir.appending(path: "owner"), atomically: true, encoding: .utf8)
        let oldDate = Date(timeIntervalSinceNow: -30)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: lockDir.path)
        let afterStale = try UiPreferencesFileStore.write(changes: [
            UiPreferencesKeys.collapsedProviders: #"["cursor"]"#,
        ], at: resolved)
        #expect(afterStale.values[UiPreferencesKeys.collapsedProviders] == #"["cursor"]"#)
        #expect(!FileManager.default.fileExists(atPath: lockDir.path))
    }

    @Test func desktopVisibilityRoundTripsCleanlyWithProviderPrefs() {
        let providers = sampleProviders()
        // Desktop hid OpenRouter completely (`openrouter::` sentinel), hid `gpt-6-luna` (in known, absent from visible),
        // and kept `gpt-6.1-terra` and `gpt-6.2-sol` (which covers `gpt-6.2-sol-fast`). `gpt-6.2-astra` is NEW (not in
        // known), so Desktop keeps it visible!
        let desktopVisible: Set<String> = [
            "openai-codex::gpt-6.1-terra",
            "openai-codex::gpt-6.2-sol",
            "openrouter::",
            "cursor::composer-2.5",
            "cursor::opus-5.5",
            "cursor::sonnet-5.5",
        ]
        let desktopKnown: Set<String> = [
            "openai-codex::gpt-6.1-terra",
            "openai-codex::gpt-6.2-sol",
            "openai-codex::gpt-6-luna",
            "openrouter::deepseek/deepseek-v4",
            "openrouter::qwen/qwen3-coder",
            "cursor::composer-2.5",
            "cursor::opus-5.5",
            "cursor::sonnet-5.5",
        ]

        var prefs = ProviderPrefs()
        prefs.setProviderName("My Codex", provider: "openai-codex")   // HQ-only rename must be preserved!
        DesktopModelVisibility.applyToProviderPrefs(visible: desktopVisible, known: desktopKnown, previousVisible: nil,
                                                    providers: providers, prefs: &prefs)

        #expect(prefs.isOff("openrouter"))
        #expect(!prefs.isOff("openai-codex"))
        #expect(!prefs.isHidden(provider: "openai-codex", model: "gpt-6.1-terra"))
        #expect(!prefs.isHidden(provider: "openai-codex", model: "gpt-6.2-sol"))
        #expect(!prefs.isHidden(provider: "openai-codex", model: "gpt-6.2-sol-fast"), "fast sibling follows base family")
        #expect(!prefs.isHidden(provider: "openai-codex", model: "gpt-6.2-astra"), "unseen model defaults visible")
        #expect(prefs.isHidden(provider: "openai-codex", model: "gpt-6-luna"))
        #expect(prefs.providerName("openai-codex") == "My Codex", "HQ custom provider rename preserved")

        // Export back to Desktop: idempotent!
        let exported = DesktopModelVisibility.exportFromProviderPrefs(
            prefs: prefs, providers: providers, existingVisible: desktopVisible, existingKnown: desktopKnown
        )
        #expect(exported.visible == [
            "openai-codex::gpt-6.1-terra",
            "openai-codex::gpt-6.2-sol",
            "openai-codex::gpt-6.2-astra",
            "openrouter::",
            "cursor::composer-2.5",
            "cursor::opus-5.5",
            "cursor::sonnet-5.5",
        ])
        #expect(exported.known?.contains("openai-codex::gpt-6.2-astra") == true)
    }

    private final class RestStubClient: GatewayClient, Sendable {
        typealias Handler = @Sendable (_ method: String, _ path: String, _ query: [URLQueryItem], _ body: Data?) throws -> Data
        let account = GatewayAccount(id: "http://example.com:9119|me", baseURL: URL(string: "http://example.com:9119")!,
                                     kind: .password, username: "me", label: "example")
        private let handler: Handler
        init(_ handler: @escaping Handler) { self.handler = handler }
        func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
            try handler(method, path, query, body)
        }
        func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue { .object([:]) }
        func events() -> AsyncStream<GatewayEvent> { AsyncStream { $0.finish() } }
        func connectionStates() -> AsyncStream<ConnectionState> { AsyncStream { $0.yield(.ready); $0.finish() } }
        var latestReady: JSONValue? { nil }
        func replayedCursor(session: String) async -> Int? { nil }
        func appDidBecomeActive() {}
        func appDidEnterBackground() {}
        func holdThroughBackground(_ on: Bool) {}
        func shutdown() {}
    }

    @Test func gatewayHttpChannelSyncsBidirectionallyAndBacksOffOn404() async throws {
        // 1. Gateway with Webapp enabled (`/api/ui-preferences` returns 200).
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeFile = dir.appending(path: "ui-preferences.json")
        _ = try UiPreferencesFileStore.write(changes: [
            UiPreferencesKeys.favoriteModels: #"["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol"]"#,
            UiPreferencesKeys.collapsedProviders: #"["openrouter"]"#,
            UiPreferencesKeys.modelPresets: #"{"openai-codex::gpt-6.1-terra":{"effort":"high","fast":true,"serviceTier":"priority"}}"#,
            UiPreferencesKeys.visibleModels: #"["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openrouter::","cursor::composer-2.5"]"#,
            UiPreferencesKeys.knownModels: #"["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openai-codex::gpt-6.2-astra","openai-codex::gpt-6-luna","openrouter::deepseek/deepseek-v4","cursor::composer-2.5","cursor::opus-5.5","cursor::sonnet-5.5"]"#,
        ], at: storeFile)

        let client = RestStubClient { method, path, _, body in
            guard path == "/api/ui-preferences" else { throw HTTPError(status: 404, body: nil) }
            let snap: UiPreferencesSnapshot
            if method == "GET" {
                snap = try UiPreferencesFileStore.read(at: storeFile)
            } else {
                let parsed = try JSONDecoder().decode(JSONValue.self, from: body ?? Data("{}".utf8))
                var changes: [String: String?] = [:]
                for (k, v) in parsed["values"]?.object ?? [:] { changes[k] = v.string }
                let seed = parsed["seed"]?.bool ?? false
                snap = try UiPreferencesFileStore.write(changes: changes, seed: seed, at: storeFile)
            }
            let payload: JSONValue = [
                "exists": .bool(snap.exists),
                "generation": .string(snap.generation),
                "revision": .number(Double(snap.revision)),
                "values": .object(snap.values.mapValues(JSONValue.string)),
            ]
            return try JSONEncoder().encode(payload)
        }

        let defaults = freshDefaults()
        let accountId = "https://otto.agents.nousresearch.com|me"
        let modelPrefs = ModelPrefs(accountId: accountId, defaults: defaults)
        let providerPrefs = ProviderPrefsStore(fileURL: nil)
        let cache = ModelCatalogCache()
        cache.store(ModelOptions(providers: sampleProviders()), for: .init(account: accountId, profile: "", scope: "global"))

        let sync = UiPreferencesSync(
            accountId: accountId,
            modelPrefs: modelPrefs,
            providerPrefs: providerPrefs,
            httpChannel: GatewayUiPreferencesChannel(client: client),
            catalogCache: cache,
            defaults: defaults
        )
        sync.debounceNanoseconds = 1_000_000_000_000
        defer { sync.stop() }

        await sync.pullNow(force: true)

        #expect(sync.gatewaySupported == true)
        #expect(modelPrefs.favorites == ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol"])
        #expect(modelPrefs.foldedProviders == ["openrouter"])
        #expect(modelPrefs.preset(provider: "openai-codex", model: "gpt-6.1-terra") == ModelPreset(effort: "high", fast: true))
        #expect(providerPrefs.prefs.isOff("openrouter"))
        #expect(providerPrefs.prefs.isHidden(provider: "cursor", model: "opus-5.5"))
        #expect(!providerPrefs.prefs.isHidden(provider: "cursor", model: "composer-2.5"))

        // Now edit in HQ: star `cursor::composer-2.5`, turn OpenRouter back on, and flush -> gateway file updates!
        modelPrefs.toggleFavorite(provider: "cursor", model: "composer-2.5")
        providerPrefs.update { $0.setOff(false, provider: "openrouter") }
        await sync.flushNow()

        let disk = try UiPreferencesFileStore.read(at: storeFile)
        #expect(UiPreferencesMerge.decodeStringArray(disk.values[UiPreferencesKeys.favoriteModels])
                == ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol", "cursor::composer-2.5"])
        let diskVis = UiPreferencesMerge.decodeVisibilitySet(disk.values[UiPreferencesKeys.visibleModels]) ?? []
        #expect(!diskVis.contains("openrouter::"))
        #expect(diskVis.contains("openrouter::deepseek/deepseek-v4"))

        // 2. Gateway without Webapp (`/api/ui-preferences` returns 404): probes once, then stops calling HTTP.
        let restCalls = Mutex(0)
        let oldClient = RestStubClient { _, _, _, _ in
            restCalls.withLock { $0 += 1 }
            throw HTTPError(status: 404, body: nil)
        }
        let oldSync = UiPreferencesSync(
            accountId: "http://example.com:9119|me",
            modelPrefs: ModelPrefs(accountId: "http://example.com:9119|me", defaults: defaults),
            providerPrefs: ProviderPrefsStore(fileURL: nil),
            httpChannel: GatewayUiPreferencesChannel(client: oldClient),
            catalogCache: cache,
            defaults: defaults
        )
        defer { oldSync.stop() }
        await oldSync.pullNow(force: true)
        await oldSync.pullNow(force: true)
        #expect(oldSync.gatewaySupported == false)
        #expect(restCalls.withLock { $0 } == 1, "404 disables HTTP polling cleanly after one probe")
    }

    /// Full bridge test: Hermes Desktop writes local `~/.hermes/ui-preferences.json` on a port-9119 setup ->
    /// HQ Mac picks it up -> GatewaySync carries it to HQ iPhone -> HQ iPhone edits -> HQ Mac writes back to Desktop!
    @Test func localDesktopFileBridgesThroughMacToIphoneAndBack() async throws {
        let desktopDir = tempDir()
        defer { try? FileManager.default.removeItem(at: desktopDir) }
        let desktopFile = desktopDir.appending(path: "ui-preferences.json")
        _ = try UiPreferencesFileStore.write(changes: [
            UiPreferencesKeys.favoriteModels: #"["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol"]"#,
            UiPreferencesKeys.visibleModels: #"["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openrouter::","cursor::composer-2.5"]"#,
            UiPreferencesKeys.knownModels: #"["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openai-codex::gpt-6.2-astra","openai-codex::gpt-6-luna","openrouter::deepseek/deepseek-v4","cursor::composer-2.5","cursor::opus-5.5","cursor::sonnet-5.5"]"#,
        ], at: desktopFile)

        let server = SyncFakeServer()
        let accountId = "http://example.com:9119|me"

        // Mac HQ device (with local `~/.hermes` file bridge + GatewaySync).
        let macDefaults = freshDefaults()
        let macClient = FakeGatewayClient()
        macClient.onCall { m, p in server.handle(m, p) }
        let macSync = GatewaySync(client: macClient, accountId: accountId, deviceName: "Mac", defaults: macDefaults,
                                  knownDirectory: tempDir(), defaultRow: { RosterProfile(json: server.row) })
        macSync.debounceNanoseconds = 1_000_000_000_000
        let macSettings = SettingsSync(library: false, accountId: accountId, defaults: macDefaults)
        let macProviders = ProviderPrefsStore(fileURL: nil)
        let macModelPrefs = ModelPrefs(accountId: accountId, defaults: macDefaults)
        macSettings.syncChanged = { [weak macSync] in macSync?.changed("settings") }
        macProviders.syncChanged = { [weak macSync] in macSync?.changed("providers") }
        macSync.register(macSettings)
        macSync.register(macProviders)

        let macCache = ModelCatalogCache()
        macCache.store(ModelOptions(providers: sampleProviders()), for: .init(account: accountId, profile: "", scope: "global"))
        let macUiPrefs = UiPreferencesSync(
            accountId: accountId,
            modelPrefs: macModelPrefs,
            providerPrefs: macProviders,
            localChannel: LocalUiPreferencesChannel(url: desktopDir),
            catalogCache: macCache,
            defaults: macDefaults
        )
        macUiPrefs.debounceNanoseconds = 1_000_000_000_000
        defer { macUiPrefs.stop(); macSettings.close(); macSync.shutdown() }

        // iPhone HQ device (GatewaySync only — no local Desktop file).
        let phoneDefaults = freshDefaults()
        let phoneClient = FakeGatewayClient()
        phoneClient.onCall { m, p in server.handle(m, p) }
        let phoneSync = GatewaySync(client: phoneClient, accountId: accountId, deviceName: "iPhone", defaults: phoneDefaults,
                                    knownDirectory: tempDir(), defaultRow: { RosterProfile(json: server.row) })
        phoneSync.debounceNanoseconds = 1_000_000_000_000
        let phoneSettings = SettingsSync(library: false, accountId: accountId, defaults: phoneDefaults)
        let phoneProviders = ProviderPrefsStore(fileURL: nil)
        let phoneModelPrefs = ModelPrefs(accountId: accountId, defaults: phoneDefaults)
        phoneSettings.syncChanged = { [weak phoneSync] in phoneSync?.changed("settings") }
        phoneProviders.syncChanged = { [weak phoneSync] in phoneSync?.changed("providers") }
        phoneSync.register(phoneSettings)
        phoneSync.register(phoneProviders)
        defer { phoneSettings.close(); phoneSync.shutdown() }

        // Step 1: Mac pulls from Hermes Desktop's local file, then pushes via GatewaySync -> iPhone adopts!
        await macUiPrefs.pullNow(force: true)
        macSettings.checkNow()
        await macSync.flushNow()
        phoneSync.pulled()
        await phoneSync.flushNow()

        #expect(phoneModelPrefs.favorites == ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol"])
        #expect(phoneProviders.prefs.isOff("openrouter"))
        #expect(phoneProviders.prefs.isHidden(provider: "cursor", model: "opus-5.5"))

        // Step 2: iPhone unstars `gpt-6.2-sol` and unhides `cursor::opus-5.5` -> Mac pulls from GatewaySync -> writes back to Desktop!
        phoneModelPrefs.toggleFavorite(provider: "openai-codex", model: "gpt-6.2-sol")
        phoneProviders.update { $0.setHidden(false, provider: "cursor", model: "opus-5.5") }
        phoneSettings.checkNow()
        await phoneSync.flushNow()

        macSettings.onAdopted = { _ in macUiPrefs.localChanged() }
        macSync.pulled()
        await macSync.flushNow()
        await macUiPrefs.flushNow()

        let finalDisk = try UiPreferencesFileStore.read(at: desktopFile)
        #expect(UiPreferencesMerge.decodeStringArray(finalDisk.values[UiPreferencesKeys.favoriteModels])
                == ["openai-codex::gpt-6.1-terra"])
        let finalVis = UiPreferencesMerge.decodeVisibilitySet(finalDisk.values[UiPreferencesKeys.visibleModels]) ?? []
        #expect(finalVis.contains("cursor::opus-5.5"))
    }
}
