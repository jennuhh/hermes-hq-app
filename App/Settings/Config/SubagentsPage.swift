// Settings › Advanced › Subagents (and per bot from Bot Info › Brain and More › Bot Profiles):
// Supports Hermes' pluggable delegation backends (`delegation.backend`: Default, Model routes, Profile routes)
// from the official `advanced-delegation` plugin alongside the built-in `delegation.*` settings.
// Talks to `/api/delegation/routing` (and its PUT endpoints) and `/api/plugins/advanced-delegation/presets`
// with `?profile=` scoping, falling back cleanly to `GET`/`PUT /api/config` on older gateways that do not yet
// expose `/api/delegation/*`.

import Observation
import SwiftUI
import UIKit

// MARK: - Routing model

@MainActor @Observable
final class SubagentsRoutingModel {
    private(set) var state: DelegationRoutingState?
    private(set) var loading = false
    private(set) var saving = false
    private(set) var savingDefaultModel = false
    var loadError: String?
    var saveFailure: String?
    var saveDetail: String?
    @ObservationIgnored var retrySave: (() -> Void)?

    // Official `advanced-delegation` plugin lifecycle
    private(set) var pluginState: AdvancedDelegationPluginState = .loading
    private(set) var pluginBusy = false
    private(set) var pluginManagementUnavailable = false
    var pluginNotice: String?
    var pluginError: String?

    // Named model-route presets (`/api/plugins/advanced-delegation/presets`)
    private(set) var presets: DelegationPresetsState?
    private(set) var presetsSupported = false
    private(set) var presetBusy = false
    private(set) var applyingPreset: String?
    var presetError: String?

    @ObservationIgnored let store: GatewayConfigStore
    @ObservationIgnored let hostProfiles: [String]
    @ObservationIgnored let capabilities: CapabilitiesStore?
    @ObservationIgnored let services: (any AppServices)?
    @ObservationIgnored private var inFlightLoad: Task<Void, Never>?
    @ObservationIgnored private var saveChain: Task<Void, Never>?
    @ObservationIgnored private var writeGeneration = 0

    init(store: GatewayConfigStore, hostProfiles: [String] = [],
         capabilities: CapabilitiesStore? = nil, services: (any AppServices)? = nil) {
        self.store = store
        self.hostProfiles = hostProfiles
        self.capabilities = capabilities
        self.services = services
    }

    var readOnly: Bool { store.readOnly }
    var pluginProfile: String { store.api.profile ?? "default" }
    var canManagePlugins: Bool { capabilities != nil && !readOnly && !pluginManagementUnavailable }

    var canAskRestart: Bool {
        guard let app = services as? AppModel else { return false }
        return !CloudGatewayFlow.isCloud(app.account?.baseURL) && (try? MainBotRequest.mainBot(app.bots)) != nil
    }

    var mainBotName: String {
        guard let app = services as? AppModel, let bot = try? MainBotRequest.mainBot(app.bots) else { return "Your Main Bot" }
        return bot.name
    }

    func load(force: Bool = false) async {
        if let existing = inFlightLoad {
            await existing.value
            if !force, state != nil { return }
        }
        if !force, state != nil { return }
        let task = Task { @MainActor in
            loading = true
            defer { loading = false }
            do {
                var loaded = try await store.api.delegationRouting()
                if loaded.profiles.isEmpty, !hostProfiles.isEmpty {
                    loaded.profiles = hostProfiles
                }
                state = loaded
                loadError = nil
            } catch let error as HTTPError where error.status == 404 {
                // Older gateway without `/api/delegation/routing`: synthesize state from `/api/config`.
                if store.config == nil { await store.load() }
                state = DelegationRoutingState.fromConfig(store.config, hostProfiles: hostProfiles)
                loadError = nil
            } catch is CancellationError {
                return
            } catch {
                AppLog.note("settings", "delegation routing load failed: \(type(of: error))")
                if state == nil, let config = store.config {
                    state = DelegationRoutingState.fromConfig(config, hostProfiles: hostProfiles)
                }
                loadError = SettingsErrorText.load(error)
            }
        }
        inFlightLoad = task
        await task.value
        if inFlightLoad == task { inFlightLoad = nil }
    }

    func loadPluginState() async {
        guard let state else { return }
        if !state.needsAdvancedDelegationPlugin {
            pluginState = .ready
            return
        }
        guard let capabilities else {
            pluginState = .missing
            return
        }
        do {
            let list = try await capabilities.plugins(pluginProfile, concurrent: true)
            pluginManagementUnavailable = false
            if let latest = self.state {
                pluginState = AdvancedDelegationPluginState.resolve(plugins: list, routing: latest)
            }
        } catch is CancellationError {
            return
        } catch where CapabilitiesStore.isUnknownMethod(error) {
            pluginManagementUnavailable = true
            pluginState = .missing
        } catch {
            AppLog.note("settings", "advanced-delegation plugin check failed: \(type(of: error))")
            if pluginState == .loading { pluginState = .missing }
        }
    }

    @discardableResult
    func installAdvancedDelegation() async -> Bool {
        guard !pluginBusy, !readOnly, let capabilities else { return false }
        pluginBusy = true
        pluginError = nil
        pluginNotice = nil
        defer { pluginBusy = false }
        do {
            let result: PluginResult
            do {
                result = try await capabilities.plugin(
                    .installCatalog(name: DelegationMode.advancedDelegationPluginName, enable: true),
                    profile: pluginProfile
                )
            } catch where PluginCatalogEntryModel.predatesCatalogName(error) {
                AppLog.note("settings", "advanced-delegation install: gateway predates catalog_name, falling back to repo source")
                result = try await capabilities.plugin(
                    .install(identifier: DelegationMode.advancedDelegationRepoSource, force: false, enable: true, ref: nil),
                    profile: pluginProfile
                )
            }
            if result.consentRequired {
                pluginError = "Hermes asks to confirm this plugin in its terminal: hermes plugins install \(DelegationMode.advancedDelegationRepoSource) --enable"
                return false
            }
            if !result.ok && result.name == nil {
                pluginError = result.warnings.first ?? "Couldn’t install Advanced Delegation."
                return false
            }
        } catch {
            let detail = CapabilitiesStore.detail(error)
            let alreadyInstalled = (error as? RPCError)?.code == 4090 || detail.lowercased().contains("already installed")
            if alreadyInstalled {
                if let list = try? await capabilities.plugins(pluginProfile, concurrent: true),
                   let existing = list.first(where: {
                       $0.name == DelegationMode.advancedDelegationPluginName
                           || $0.catalogName == DelegationMode.advancedDelegationPluginName
                           || $0.key == DelegationMode.advancedDelegationPluginName
                   }), !existing.enabled {
                    _ = try? await capabilities.plugin(.toggle(key: existing.key ?? existing.name, enable: true), profile: pluginProfile)
                }
            } else {
                pluginError = String(McpEntryMask.phone.text(detail).prefix(400))
                return false
            }
        }
        await load(force: true)
        await loadPluginState()
        await loadPresets()
        if state?.needsAdvancedDelegationPlugin == false {
            pluginNotice = "Advanced Delegation is installed and ready."
        } else {
            pluginNotice = "Installed Advanced Delegation. Restart Hermes if the new modes haven’t appeared yet."
        }
        return true
    }

    @discardableResult
    func enableAdvancedDelegation(key: String) async -> Bool {
        guard !pluginBusy, !readOnly, let capabilities else { return false }
        pluginBusy = true
        pluginError = nil
        pluginNotice = nil
        defer { pluginBusy = false }
        do {
            let result = try await capabilities.plugin(.toggle(key: key, enable: true), profile: pluginProfile)
            if !result.ok {
                pluginError = result.warnings.first ?? "Couldn’t turn on Advanced Delegation."
                return false
            }
        } catch {
            pluginError = String(McpEntryMask.phone.text(CapabilitiesStore.detail(error)).prefix(400))
            return false
        }
        await load(force: true)
        await loadPluginState()
        await loadPresets()
        if state?.needsAdvancedDelegationPlugin == false {
            pluginNotice = "Advanced Delegation is turned on and ready."
        } else {
            pluginNotice = "Turned on Advanced Delegation. Restart Hermes if the new modes haven’t appeared yet."
        }
        return true
    }

    func askToRestart(botLabel: String) async {
        guard !pluginBusy, let app = services as? AppModel else { return }
        do {
            try app.canAskMainBot()
        } catch {
            pluginError = (error as? LocalizedError)?.errorDescription ?? MainBotRequest.couldNotSend
            return
        }
        pluginBusy = true
        pluginError = nil
        pluginNotice = nil
        defer { pluginBusy = false }
        let appName = AppIdentity.current.displayName
        let plugin = DelegationMode.advancedDelegationPluginName
        let prompt = """
        Please restart Hermes so the \(plugin) plugin's delegation backends (Model routes and Profile routes) load for \(botLabel) in \(appName). It's installed and enabled, but the gateway hasn't loaded its delegation providers yet. Do it yourself with your terminal tools; ask me only for what you can't do.

        Restart the Hermes server \(appName) connects to (hermes dashboard or hermes serve). Find how it runs first (whether a launchd, systemd or other service manages it), then restart it the same way, keeping its arguments and profile. Restarting ends this chat's connection for a moment, so tell me before you do it, and schedule the restart in the background to start about 15 seconds after your reply, so it survives this chat (for example nohup sh -c 'sleep 15; <restart command>' >/dev/null 2>&1 &). It must run exactly once: never schedule it with launchctl submit, a LaunchAgent, cron, a systemd timer or anything else that starts it again, because a restart that repeats keeps Hermes down and locks me out. Don't restart anything else.

        When you're done, tell me in a sentence what you did.
        """
        do {
            try await MainBotRequest.queue(
                text: prompt,
                title: "Restart Hermes so Advanced Delegation loads.",
                linkReady: { [weak app] in app?.connection == .ready }
            )
            pluginNotice = "Asked \(mainBotName) to restart Hermes. \(DeviceWord.Tap) Check Again once it’s back."
        } catch {
            pluginError = (error as? LocalizedError)?.errorDescription ?? MainBotRequest.couldNotSend
        }
    }

    // MARK: Presets (`/api/plugins/advanced-delegation/presets`)

    func loadPresets() async {
        guard let state, state.usesDedicatedAPI, state.isAvailable(DelegationMode.modelMap) else {
            presetsSupported = false
            presets = nil
            return
        }
        do {
            let loaded = try await store.api.delegationPresets()
            presets = loaded
            presetsSupported = true
            presetError = nil
        } catch let error as HTTPError where error.status == 404 {
            presetsSupported = false
            presets = nil
            presetError = nil
        } catch is CancellationError {
            return
        } catch {
            AppLog.note("settings", "delegation presets load failed: \(type(of: error))")
        }
    }

    @discardableResult
    func usePreset(_ name: String) async -> Bool {
        guard !readOnly, !presetBusy else { return false }
        presetBusy = true
        applyingPreset = name
        presetError = nil
        defer { presetBusy = false; applyingPreset = nil }
        await saveChain?.value
        do {
            let updated = try await store.api.useDelegationPreset(name)
            presets = updated
            await load(force: true)
            await store.load(force: true)
            return true
        } catch {
            AppLog.note("settings", "delegation preset use failed: \(type(of: error))")
            presetError = SettingsErrorText.save(error)
            return false
        }
    }

    @discardableResult
    func savePreset(_ rawName: String, overwrite: Bool = false) async -> Bool {
        guard !readOnly, !presetBusy else { return false }
        if let problem = DelegationPresetName.problem(rawName) {
            presetError = problem
            return false
        }
        let name = DelegationPresetName.normalized(rawName)
        presetBusy = true
        presetError = nil
        defer { presetBusy = false }
        await saveChain?.value
        do {
            presets = try await store.api.saveDelegationPreset(name, overwrite: overwrite)
            return true
        } catch {
            AppLog.note("settings", "delegation preset save failed: \(type(of: error))")
            presetError = SettingsErrorText.save(error)
            return false
        }
    }

    @discardableResult
    func renamePreset(from oldName: String, to rawNewName: String) async -> Bool {
        guard !readOnly, !presetBusy else { return false }
        if let problem = DelegationPresetName.problem(rawNewName) {
            presetError = problem
            return false
        }
        let newName = DelegationPresetName.normalized(rawNewName)
        guard newName != oldName else { return true }
        if presets?.names.contains(newName) == true {
            presetError = "Another preset is already named “\(newName)”."
            return false
        }
        presetBusy = true
        presetError = nil
        defer { presetBusy = false }
        await saveChain?.value
        do {
            presets = try await store.api.renameDelegationPreset(from: oldName, to: newName)
            return true
        } catch {
            AppLog.note("settings", "delegation preset rename failed: \(type(of: error))")
            presetError = SettingsErrorText.save(error)
            return false
        }
    }

    @discardableResult
    func deletePreset(_ name: String) async -> Bool {
        guard !readOnly, !presetBusy else { return false }
        presetBusy = true
        presetError = nil
        defer { presetBusy = false }
        await saveChain?.value
        do {
            presets = try await store.api.deleteDelegationPreset(name)
            return true
        } catch {
            AppLog.note("settings", "delegation preset delete failed: \(type(of: error))")
            presetError = SettingsErrorText.save(error)
            return false
        }
    }

    // MARK: Default-mode subagent model

    @discardableResult
    func setDefaultSubagentModel(provider: String, model: String) async -> Bool {
        guard !readOnly else {
            saveFailure = BotWriteError.readOnlyReason
            saveDetail = nil
            retrySave = nil
            return false
        }
        let clearDirect = DelegationRoutingState.hasDirectEndpoint(in: store.config)
        let patch = DelegationRoutingState.configPatchForDefaultModel(
            provider: provider,
            model: model,
            clearDirectEndpoint: clearDirect
        )
        saveFailure = nil
        saveDetail = nil
        retrySave = nil

        writeGeneration &+= 1
        let generation = writeGeneration
        let previous = saveChain
        saving = true
        savingDefaultModel = true

        var succeeded = false
        let retryAction: () -> Void = { [weak self] in Task { _ = await self?.setDefaultSubagentModel(provider: provider, model: model) } }
        let task = Task { @MainActor in
            await previous?.value
            do {
                try await store.write(patch)
                succeeded = true
            } catch {
                AppLog.note("settings", "default subagent model save failed: \(type(of: error))")
                let text = SettingsErrorText.save(error)
                let raw = (error as? HTTPError).map { "HTTP \($0.status)" } ?? (error as? RPCError)?.message
                self.saveFailure = text
                self.saveDetail = raw == text ? nil : raw
                self.retrySave = retryAction
            }
            if self.writeGeneration == generation {
                self.saving = false
                self.savingDefaultModel = false
                self.saveChain = nil
            }
        }
        saveChain = task
        await task.value
        return succeeded
    }

    // MARK: Backend & routes writes

    @discardableResult
    func chooseBackend(_ mode: String) async -> Bool {
        let normalized = DelegationMode.normalized(mode)
        let ok = await writeThrough(
            patch: { current in
                var copy = current
                copy.configured = normalized
                copy.blockedReason = nil
                return copy
            },
            dedicated: { api in
                let saved = try await api.selectDelegationBackend(normalized)
                return { current in
                    var copy = current
                    copy.configured = saved
                    copy.blockedReason = nil
                    return copy
                }
            },
            fallbackPatch: DelegationRoutingState.configPatchForBackend(normalized),
            retry: { [weak self] in Task { await self?.chooseBackend(normalized) } }
        )
        if ok, normalized == DelegationMode.modelMap {
            await loadPresets()
        }
        return ok
    }

    /// Synchronously applies `transform` to the latest optimistic `modelMap` on `@MainActor` in strict call order
    /// and chains the network write behind any earlier save, preventing rapid same-tick UI edits from reordering or
    /// clobbering one another.
    @discardableResult
    func enqueueModelMap(_ transform: (DelegationModelMap) -> DelegationModelMap) -> Task<Bool, Never> {
        guard let current = state?.modelMap else { return Task { false } }
        let next = transform(current)
        return enqueueWriteThrough(
            patch: { state in
                var copy = state
                copy.modelMap = next
                return copy
            },
            dedicated: { api in
                let saved = try await api.saveDelegationModelRoutes(next)
                return { state in
                    var copy = state
                    copy.modelMap = saved
                    return copy
                }
            },
            fallbackPatch: DelegationRoutingState.configPatchForModelMap(next),
            retry: { [weak self] in Task { _ = await self?.saveModelMap(next) } },
            afterSuccess: { [weak self] in
                if self?.presetsSupported == true {
                    await self?.loadPresets()
                }
            }
        )
    }

    @discardableResult
    func mutateModelMap(_ transform: (DelegationModelMap) -> DelegationModelMap) async -> Bool {
        await enqueueModelMap(transform).value
    }

    @discardableResult
    func saveModelMap(_ next: DelegationModelMap) async -> Bool {
        await enqueueModelMap { _ in next }.value
    }

    /// Synchronously applies `transform` to the latest optimistic `profileRoutes` on `@MainActor` in strict call order
    /// and chains the network write behind any earlier save, preventing blur-commit + toggle in the same click from
    /// overwriting each other.
    @discardableResult
    func enqueueProfileRoutes(_ transform: (DelegationProfileRoutes) -> DelegationProfileRoutes) -> Task<Bool, Never> {
        guard let current = state?.profileRoutes else { return Task { false } }
        let next = transform(current)
        return enqueueWriteThrough(
            patch: { state in
                var copy = state
                copy.profileRoutes = next
                return copy
            },
            dedicated: { api in
                let saved = try await api.saveDelegationProfileRoutes(next)
                return { state in
                    var copy = state
                    copy.profileRoutes = saved
                    return copy
                }
            },
            fallbackPatch: DelegationRoutingState.configPatchForProfileRoutes(next),
            retry: { [weak self] in Task { _ = await self?.saveProfileRoutes(next) } }
        )
    }

    @discardableResult
    func mutateProfileRoutes(_ transform: (DelegationProfileRoutes) -> DelegationProfileRoutes) async -> Bool {
        await enqueueProfileRoutes(transform).value
    }

    @discardableResult
    func saveProfileRoutes(_ next: DelegationProfileRoutes) async -> Bool {
        await enqueueProfileRoutes { _ in next }.value
    }

    func dismissFailure() {
        saveFailure = nil
        saveDetail = nil
        retrySave = nil
    }

    /// Optimistically paints `patch` synchronously, serializes the write behind any earlier edit, and adopts the server's
    /// answer only if no newer write superseded it. On failure, re-reads only when no newer write is queued.
    private func enqueueWriteThrough(
        patch: (DelegationRoutingState) -> DelegationRoutingState,
        dedicated: @escaping (GatewaySettingsAPI) async throws -> ((DelegationRoutingState) -> DelegationRoutingState),
        fallbackPatch: JSONValue,
        retry: @escaping () -> Void,
        afterSuccess: (@MainActor () async -> Void)? = nil
    ) -> Task<Bool, Never> {
        guard !readOnly else {
            saveFailure = BotWriteError.readOnlyReason
            saveDetail = nil
            retrySave = nil
            return Task { false }
        }
        guard let current = state else { return Task { false } }
        let usesDedicated = current.usesDedicatedAPI
        state = patch(current)
        saveFailure = nil
        saveDetail = nil
        retrySave = nil

        writeGeneration &+= 1
        let generation = writeGeneration
        let previous = saveChain
        saving = true

        let resultTask = Task<Bool, Never> { @MainActor in
            await previous?.value
            var succeeded = false
            do {
                if usesDedicated {
                    let apply = try await dedicated(store.api)
                    if self.writeGeneration == generation, let latest = self.state {
                        self.state = apply(latest)
                    }
                    // Keep the config store's cached `delegation` section fresh for summary rows elsewhere.
                    await store.load(force: true)
                } else {
                    try await store.write(fallbackPatch)
                    if self.writeGeneration == generation {
                        self.state = DelegationRoutingState.fromConfig(store.config, hostProfiles: hostProfiles)
                    }
                }
                succeeded = true
            } catch {
                AppLog.note("settings", "delegation routing save failed: \(type(of: error))")
                let text = SettingsErrorText.save(error)
                let raw = (error as? HTTPError).map { "HTTP \($0.status)" } ?? (error as? RPCError)?.message
                self.saveFailure = text
                self.saveDetail = raw == text ? nil : raw
                self.retrySave = retry
                if self.writeGeneration == generation {
                    await self.load(force: true)
                }
            }
            if self.writeGeneration == generation {
                self.saving = false
                self.saveChain = nil
            }
            if succeeded, let afterSuccess {
                await afterSuccess()
            }
            return succeeded
        }
        saveChain = Task { _ = await resultTask.value }
        return resultTask
    }

    private func writeThrough(
        patch: (DelegationRoutingState) -> DelegationRoutingState,
        dedicated: @escaping (GatewaySettingsAPI) async throws -> ((DelegationRoutingState) -> DelegationRoutingState),
        fallbackPatch: JSONValue,
        retry: @escaping () -> Void
    ) async -> Bool {
        await enqueueWriteThrough(patch: patch, dedicated: dedicated, fallbackPatch: fallbackPatch, retry: retry).value
    }
}

// MARK: - Subagents page

struct SubagentsView: View {
    let store: GatewayConfigStore
    let router: SettingsRouter
    /// A bot's own subagent settings (`store` reads its `?profile=`); nil = default profile (Settings › Advanced › Subagents).
    var botName: String? = nil

    @State private var routing: SubagentsRoutingModel
    @State private var catalog: ModelCatalogModel
    @State private var hasLeft = false
    /// Avoids firing a 5-endpoint refresh storm when returning from our own ModelChooser or RouteEditor push.
    @State private var openedChildScreen = false

    // Confirmations & preset prompts
    @State private var routePendingDelete: DelegationModelRoute?
    @State private var showSavePreset = false
    @State private var presetNameDraft = ""
    @State private var presetPendingOverwrite: String?
    @State private var presetPendingRename: String?
    @State private var presetRenameDraft = ""
    @State private var presetPendingDelete: String?

    private static let saveFailureAnchor = "subagents.save-failure"
    private static let defaultModelAnchor = "subagents.default-model"
    private static let inactiveModelAnchor = "subagents.inactive-model"

    init(store: GatewayConfigStore, router: SettingsRouter, botName: String? = nil) {
        self.store = store
        self.router = router
        self.botName = botName
        let profiles = router.services.bots.filter { !$0.hidden }.map(\.id)
        let capabilities = (router.services as? SettingsServices)?.capabilities as? CapabilitiesStore
        _routing = State(initialValue: SubagentsRoutingModel(
            store: store,
            hostProfiles: profiles,
            capabilities: capabilities,
            services: router.services
        ))
        _catalog = State(initialValue: ModelCatalogModel(api: store.api))
    }

    private var delegationPage: ConfigPage? { ConfigCatalog.page("advanced.delegation") }
    private var state: DelegationRoutingState? { routing.state }
    private var routesOwnModel: Bool { state?.routesOwnSubagentModel == true }
    private var profileDisplayName: String { botName ?? router.defaultBotName ?? "Hermes" }

    var body: some View {
        ScrollViewReader { proxy in
            List { Group {
                SettingsBotSection(router: router)
                ConfigFailureSection(store: store)
                if let failure = routing.saveFailure {
                    SaveFailureSection(text: failure, detail: routing.saveDetail, retry: routing.retrySave,
                                       dismiss: { routing.dismissFailure() }, anchor: Self.saveFailureAnchor)
                }
                routingSection
                if let state {
                    if state.configured == DelegationMode.defaultMode, store.config != nil {
                        defaultSubagentModelSection
                    } else if state.configured == DelegationMode.modelMap {
                        modelRoutesSection(state)
                        if routing.presetsSupported {
                            presetsSection(state)
                        }
                    } else if state.configured == DelegationMode.profileRoutes {
                        profileRoutesSection(state)
                    }
                    if state.routesOwnSubagentModel {
                        inactiveSubagentModelSection(state)
                    }
                }
                if let page = delegationPage {
                    // `delegation.model` and `delegation.provider` are always rendered by either
                    // `defaultSubagentModelSection` (chooser) or `inactiveSubagentModelSection` (banner).
                    // `showsFailure: false` avoids duplicating `ConfigFailureSection(store: store)` at the top.
                    // `showsLoadState` always renders store load errors (never silently hides Subagent Defaults).
                    ConfigFieldsContent(page: page, store: store, router: router,
                                        excluding: DelegationMode.inactiveFields,
                                        showsLoadState: state != nil || store.phase != .loading,
                                        showsFailure: false,
                                        sectionHeader: "Subagent Defaults")
                }
            }.hqMacSettingsRowInsets() }
            .settingsList().hqMacSettingsRows()
            .saveFailureFeedback(routing.saveFailure, anchor: Self.saveFailureAnchor)
            .saveFailureFeedback(store.failure?.text)
            .task {
                async let configLoad: Void = store.load()
                async let catalogLoad: Void = catalog.load()
                async let routingLoad: Void = routing.load()
                _ = await (configLoad, catalogLoad, routingLoad)
                async let pluginLoad: Void = routing.loadPluginState()
                async let presetsLoad: Void = routing.loadPresets()
                _ = await (pluginLoad, presetsLoad)
                await revealPendingField(proxy: proxy)
            }
            .refreshable {
                await refreshAll()
            }
            .onDisappear { hasLeft = true }
            .onAppear {
                guard hasLeft else { return }
                hasLeft = false
                if openedChildScreen {
                    openedChildScreen = false
                    return
                }
                guard !routing.saving else { return }
                Task { await refreshAll() }
            }
            .alert("Delete “\(routePendingDelete?.name ?? "")”?", isPresented: Binding(
                get: { routePendingDelete != nil },
                set: { if !$0 { routePendingDelete = nil } }
            )) {
                Button("Cancel", role: .cancel) { routePendingDelete = nil }
                Button("Delete", role: .destructive) {
                    if let target = routePendingDelete {
                        routePendingDelete = nil
                        removeModelRoute(target.name)
                    }
                }
            } message: {
                if let target = routePendingDelete, state?.modelMap.defaultRoute == target.name {
                    Text("This is your default route. Subagents without a route will fall back to your main model.")
                } else {
                    Text("Subagents will no longer be able to pick this route.")
                }
            }
            .alert("Save Preset", isPresented: $showSavePreset) {
                TextField("Preset name", text: $presetNameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { presetNameDraft = "" }
                Button("Save") {
                    let entered = DelegationPresetName.normalized(presetNameDraft)
                    presetNameDraft = ""
                    if let problem = DelegationPresetName.problem(entered) {
                        routing.presetError = problem
                    } else if routing.presets?.names.contains(entered) == true {
                        presetPendingOverwrite = entered
                    } else {
                        Task { _ = await routing.savePreset(entered, overwrite: false) }
                    }
                }
            } message: {
                Text("Save your current model routes under a name you can switch back to later.")
            }
            .alert("Overwrite “\(presetPendingOverwrite ?? "")”?", isPresented: Binding(
                get: { presetPendingOverwrite != nil },
                set: { if !$0 { presetPendingOverwrite = nil } }
            )) {
                Button("Cancel", role: .cancel) { presetPendingOverwrite = nil }
                Button("Overwrite", role: .destructive) {
                    if let name = presetPendingOverwrite {
                        presetPendingOverwrite = nil
                        Task { _ = await routing.savePreset(name, overwrite: true) }
                    }
                }
            } message: {
                Text("Replace the saved preset “\(presetPendingOverwrite ?? "")” with your current model routes?")
            }
            .alert("Rename Preset", isPresented: Binding(
                get: { presetPendingRename != nil },
                set: { if !$0 { presetPendingRename = nil; presetRenameDraft = "" } }
            )) {
                TextField("New name", text: $presetRenameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {
                    presetPendingRename = nil
                    presetRenameDraft = ""
                }
                Button("Rename") {
                    let oldName = presetPendingRename
                    let newName = presetRenameDraft
                    presetPendingRename = nil
                    presetRenameDraft = ""
                    if let oldName {
                        Task { _ = await routing.renamePreset(from: oldName, to: newName) }
                    }
                }
            } message: {
                Text("Enter a new name for “\(presetPendingRename ?? "")”.")
            }
            .alert("Delete Preset “\(presetPendingDelete ?? "")”?", isPresented: Binding(
                get: { presetPendingDelete != nil },
                set: { if !$0 { presetPendingDelete = nil } }
            )) {
                Button("Cancel", role: .cancel) { presetPendingDelete = nil }
                Button("Delete", role: .destructive) {
                    if let name = presetPendingDelete {
                        presetPendingDelete = nil
                        Task { _ = await routing.deletePreset(name) }
                    }
                }
            } message: {
                Text("Your live model routes won’t be changed.")
            }
            .accessibilityIdentifier("subagents.list")
        }
    }

    private func refreshAll() async {
        async let configLoad: Void = store.load(force: true)
        async let catalogLoad: Void = catalog.load()
        async let routingLoad: Void = routing.load(force: true)
        _ = await (configLoad, catalogLoad, routingLoad)
        async let pluginLoad: Void = routing.loadPluginState()
        async let presetsLoad: Void = routing.loadPresets()
        _ = await (pluginLoad, presetsLoad)
    }

    private func revealPendingField(proxy: ScrollViewProxy) async {
        if let pending = ConfigFieldReveal.shared.pending, DelegationMode.inactiveFields.contains(pending) {
            ConfigFieldReveal.shared.pending = nil
            let anchor = routesOwnModel ? Self.inactiveModelAnchor : Self.defaultModelAnchor
            try? await Task.sleep(for: .milliseconds(350))
            HQMotion.withAnimation { proxy.scrollTo(anchor, anchor: .center) }
            return
        }
        if let page = delegationPage {
            await ConfigFieldReveal.shared.reveal(store.fields(page).map(\.key), proxy: proxy)
        }
    }

    // MARK: Delegation backend picker

    @ViewBuilder private var routingSection: some View {
        if let state {
            Section {
                ForEach(state.modeChoices, id: \.self) { mode in
                    backendRow(mode, in: state)
                }
                if let blocked = state.blockedReason {
                    blockedNoticeRow(blocked, in: state)
                } else if state.needsAdvancedDelegationPlugin {
                    pluginSetupRow(in: state)
                }
                if let notice = routing.pluginNotice {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                        .hqRowPadding(4)
                        .accessibilityIdentifier("subagents.plugin.notice")
                }
                if let error = routing.pluginError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                        .fixedSize(horizontal: false, vertical: true)
                        .hqRowPadding(4)
                        .accessibilityIdentifier("subagents.plugin.error")
                }
            } header: { HQSectionLabel {
                Text("Delegation Backend")
            } } footer: { HQSectionFooter {
                let base = "Choose how subagents pick their model. Mode changes apply to new chats; in a running chat, use /delegation <mode> --now."
                Text(SettingsWords.botScoped(base, bot: botName, defaultBot: router.defaultBotName, otherBots: router.hasOtherBots))
                    .accessibilityIdentifier("subagents.backend.footer")
            } }
        } else if routing.loading {
            LoadingSection(text: "Loading subagent routing…")
        } else if let error = routing.loadError {
            LoadFailureSection(title: "Couldn’t Load Delegation Routing", text: error) {
                Task { await refreshAll() }
            }
        }
    }

    private func backendRow(_ mode: String, in state: DelegationRoutingState) -> some View {
        let selected = state.configured == mode
        let available = state.isAvailable(mode)
        let info = state.backendInfo(mode)
        let title = DelegationMode.title(for: mode, backends: state.backends)
        let isThirdParty = !DelegationMode.knownModes.contains(mode) && !(info?.builtin ?? false)
        let detail: String = {
            if !available {
                if let reason = info?.reason, !reason.isEmpty { return reason }
                if DelegationMode.isPluginMode(mode) { return "Install and enable the Advanced Delegation plugin to use this mode." }
                return "Unavailable on this gateway."
            }
            return DelegationMode.blurb(for: mode, backends: state.backends)
        }()
        return Button {
            guard !selected, available, !routing.readOnly else { return }
            Haptics.play(.selection)
            Task { _ = await routing.chooseBackend(mode) }
        } label: {
            HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center, spacing: DeviceWord.isMac ? MacForm.radioGap : 12) {
                HQRadioMark(selected: selected)
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack(spacing: dp(6)) {
                        Text(title)
                            .font(Font.hq(.body))
                            .foregroundStyle(available ? Color.hqLabel : Color.hqLabel2)
                        if selected && state.isBlocked {
                            statusPill("Not running", foreground: Color.hqOrange, fill: Color.hqOrange.opacity(0.12))
                        } else if selected {
                            statusPill("In use", foreground: Color.hqGreen, fill: Color.hqGreen.opacity(0.12))
                        } else if (!available && DelegationMode.isPluginMode(mode)) || isThirdParty {
                            statusPill("Plugin", foreground: Color.hqLabel2, fill: Color.hqFill3)
                        }
                    }
                    Text(detail)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HQCheckMark(selected: selected)
            }
            .hqRowPadding(4)
            .frame(minHeight: DeviceWord.isMac ? nil : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled((!available && !selected) || routing.readOnly)
        .opacity(available || selected ? 1 : 0.65)
        .hqRadioRow()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("subagents.backend.\(mode)")
    }

    private func statusPill(_ title: String, foreground: Color, fill: Color) -> some View {
        Text(title)
            .font(Font.hq(.caption2, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(2))
            .background(Capsule().fill(fill))
    }

    private func blockedNoticeRow(_ reason: String, in state: DelegationRoutingState) -> some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Label("Active Backend Unavailable", systemImage: "exclamationmark.triangle.fill")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqOrange)
            Text("\(reason) Subagents are blocked until this backend is available or you switch back to Default.")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            if !routing.readOnly {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: dp(8)) {
                        if DelegationMode.isPluginMode(state.configured) {
                            pluginPrimaryActionButton
                        }
                        Button("Switch to Default") {
                            Haptics.play(.selection)
                            Task { _ = await routing.chooseBackend(DelegationMode.defaultMode) }
                        }
                        .hqMacPushOnly()
                        .accessibilityIdentifier("subagents.backend.switch-default")
                    }
                    VStack(alignment: .leading, spacing: dp(8)) {
                        if DelegationMode.isPluginMode(state.configured) {
                            pluginPrimaryActionButton
                        }
                        Button("Switch to Default") {
                            Haptics.play(.selection)
                            Task { _ = await routing.chooseBackend(DelegationMode.defaultMode) }
                        }
                        .hqMacPushOnly()
                        .accessibilityIdentifier("subagents.backend.switch-default")
                    }
                }
            }
        }
        .padding(.vertical, dp(6))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagents.backend.blocked")
    }

    @ViewBuilder
    private func pluginSetupRow(in state: DelegationRoutingState) -> some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            switch routing.pluginState {
            case .loading:
                HStack(spacing: dp(8)) {
                    ProgressView().controlSize(.small)
                    Text("Checking Advanced Delegation plugin…")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
            case .missing:
                Text(routing.pluginManagementUnavailable
                     ? "Update Hermes on \(HostWord.phrase) or run `hermes plugins install \(DelegationMode.advancedDelegationRepoSource) --enable` to unlock Model routes and Profile routes."
                     : "Install the official Advanced Delegation plugin to unlock Model routes and Profile routes for \(profileDisplayName).")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if routing.canManagePlugins {
                    pluginPrimaryActionButton
                }
            case .disabled:
                Text("Advanced Delegation is installed for \(profileDisplayName), but turned off.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if routing.canManagePlugins {
                    pluginPrimaryActionButton
                }
            case .notLoaded:
                Text("Advanced Delegation is installed and turned on for \(profileDisplayName), but Hermes hasn’t loaded its backends yet. Restart Hermes, then check again.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: dp(8)) {
                        if routing.canAskRestart {
                            pluginPrimaryActionButton
                        }
                        Button("Check Again") {
                            Haptics.play(.selection)
                            Task { await refreshAll() }
                        }
                        .hqMacPushOnly()
                        .disabled(routing.pluginBusy)
                        .accessibilityIdentifier("subagents.plugin.check-again")
                    }
                    VStack(alignment: .leading, spacing: dp(8)) {
                        if routing.canAskRestart {
                            pluginPrimaryActionButton
                        }
                        Button("Check Again") {
                            Haptics.play(.selection)
                            Task { await refreshAll() }
                        }
                        .hqMacPushOnly()
                        .disabled(routing.pluginBusy)
                        .accessibilityIdentifier("subagents.plugin.check-again")
                    }
                }
            case .ready:
                EmptyView()
            }
        }
        .padding(.vertical, dp(6))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagents.plugin.setup")
    }

    @ViewBuilder
    private var pluginPrimaryActionButton: some View {
        switch routing.pluginState {
        case .missing where routing.canManagePlugins:
            Button {
                Haptics.play(.light)
                Task { _ = await routing.installAdvancedDelegation() }
            } label: {
                HStack(spacing: dp(6)) {
                    if routing.pluginBusy { ProgressView().controlSize(.small) }
                    Text(routing.pluginBusy ? "Installing…" : "Install Advanced Delegation")
                }
            }
            .hqMacPushOnly()
            .disabled(routing.pluginBusy)
            .accessibilityIdentifier("subagents.plugin.install")
        case .disabled(let key) where routing.canManagePlugins:
            Button {
                Haptics.play(.light)
                Task { _ = await routing.enableAdvancedDelegation(key: key) }
            } label: {
                HStack(spacing: dp(6)) {
                    if routing.pluginBusy { ProgressView().controlSize(.small) }
                    Text(routing.pluginBusy ? "Turning On…" : "Turn On Advanced Delegation")
                }
            }
            .hqMacPushOnly()
            .disabled(routing.pluginBusy)
            .accessibilityIdentifier("subagents.plugin.enable")
        case .notLoaded where routing.canAskRestart:
            Button {
                Haptics.play(.light)
                Task { await routing.askToRestart(botLabel: profileDisplayName) }
            } label: {
                HStack(spacing: dp(6)) {
                    if routing.pluginBusy { ProgressView().controlSize(.small) }
                    Text(routing.pluginBusy ? "Asking…" : "Ask \(routing.mainBotName) to Restart Hermes")
                }
            }
            .hqMacPushOnly()
            .disabled(routing.pluginBusy)
            .accessibilityIdentifier("subagents.plugin.restart")
        default:
            EmptyView()
        }
    }

    // MARK: Default-mode subagent model chooser

    private var defaultSubagentModelSection: some View {
        let provider = store.value("delegation.provider")?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let model = store.value("delegation.model")?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let baseURL = store.value("delegation.base_url")?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasOverride = !model.isEmpty || !provider.isEmpty || DelegationRoutingState.hasDirectEndpoint(in: store.config)
        let summary: String = {
            if routing.savingDefaultModel { return "Saving…" }
            if !model.isEmpty {
                if !provider.isEmpty { return catalog.describe(provider: provider, model: model) }
                if !baseURL.isEmpty { return "\(model) · \(URL(string: baseURL)?.host ?? baseURL)" }
                return catalog.modelName("", model)
            }
            if !provider.isEmpty { return catalog.providerName(provider) }
            if !baseURL.isEmpty { return URL(string: baseURL)?.host ?? baseURL }
            return "Main Model (Inherited)"
        }()
        return Section {
            ChooserRow(title: "Subagent Model", value: summary) {
                openDefaultModelChooser(currentProvider: provider, currentModel: model, hasOverride: hasOverride)
            }
            .disabled(routing.readOnly || routing.savingDefaultModel)
            .id(Self.defaultModelAnchor)
            .accessibilityIdentifier("subagents.default-model")

            if hasOverride, !routing.readOnly {
                Button("Use Main Model") {
                    Haptics.play(.selection)
                    Task { _ = await routing.setDefaultSubagentModel(provider: "", model: "") }
                }
                .disabled(routing.savingDefaultModel)
                .hqMacPushButton(leading: true)
                .accessibilityIdentifier("subagents.default-model.clear")
            }
        } header: { HQSectionLabel {
            Text("Subagent Model")
        } } footer: { HQSectionFooter {
            if !baseURL.isEmpty {
                Text("Currently uses custom endpoint \(baseURL). Picking a model above replaces that direct endpoint.")
            } else {
                Text("Leave unset to inherit your main chat model for subagents.")
            }
        } }
    }

    private func openDefaultModelChooser(currentProvider: String, currentModel: String, hasOverride: Bool) {
        openedChildScreen = true
        let view = ModelChooserView(
            catalog: catalog,
            title: "Subagent Model",
            currentProvider: currentProvider,
            currentModel: currentModel,
            note: router.modelScope(bot: botName),
            clearTitle: "Main Model (Inherited)",
            clearSelected: !hasOverride,
            onClear: {
                router.closeChooser()
                Task { _ = await routing.setDefaultSubagentModel(provider: "", model: "") }
            }
        ) { provider, model in
            router.closeChooser()
            Task { _ = await routing.setDefaultSubagentModel(provider: provider, model: model) }
        }
        router.openChooser("Subagent Model", view)
    }

    // MARK: Model routes (`delegation.backends.model_map`)

    @ViewBuilder private func modelRoutesSection(_ state: DelegationRoutingState) -> some View {
        let map = state.modelMap
        Section {
            if map.options.isEmpty {
                Text("No model routes yet. Add named routes (such as fast or deep) so subagents can pick the right model for each task.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                    .hqRowPadding(4)
                    .accessibilityIdentifier("subagents.model-routes.empty")
            } else {
                ForEach(map.options, id: \.name) { route in
                    let index = map.options.firstIndex(where: { $0.name == route.name }) ?? 0
                    modelRouteRow(route, index: index, map: map, supportsDaybreak: state.supportsDaybreak)
                }
                .onDelete { offsets in
                    guard !routing.readOnly else { return }
                    let current = routing.state?.modelMap ?? map
                    if offsets.count == 1, let first = offsets.first, current.options.indices.contains(first) {
                        routePendingDelete = current.options[first]
                        return
                    }
                    Haptics.play(.selection)
                    let namesToDelete = offsets.compactMap { current.options.indices.contains($0) ? current.options[$0].name : nil }
                    routing.enqueueModelMap { live in
                        namesToDelete.reduce(live) { $0.removing(named: $1) }
                    }
                }
                defaultRouteRow(map)
            }
            if !routing.readOnly {
                if DeviceWord.isMac {
                    Button("Add Model Route…") {
                        openRouteEditor(route: nil, state: routing.state ?? state)
                    }
                    .hqMacPushButton(leading: true)
                    .accessibilityIdentifier("subagents.model-routes.add")
                } else {
                    Button { openRouteEditor(route: nil, state: routing.state ?? state) } label: {
                        Label("Add Model Route…", systemImage: "plus")
                    }
                    .accessibilityIdentifier("subagents.model-routes.add")
                }
            }
        } header: { HQSectionLabel {
            Text("Model Routes")
        } } footer: { HQSectionFooter {
            Text(DeviceWord.isMac
                 ? "Only route names and descriptions are shown to the agent. \(DeviceWord.hold) a route to make it default, reorder, or delete it."
                 : "Only route names and descriptions are shown to the agent. Tap a route to edit it or swipe to delete.")
        } }
    }

    private func modelRouteRow(_ route: DelegationModelRoute, index: Int, map: DelegationModelMap,
                               supportsDaybreak: Bool) -> some View {
        let isDefault = map.defaultRoute == route.name
        let summary = route.summaryLine(providerName: { catalog.providerName($0) },
                                        modelName: { catalog.modelName($0, $1) })
        return Button {
            openRouteEditor(route: route, state: routing.state ?? DelegationRoutingState())
        } label: {
            HStack(alignment: .center, spacing: dp(12)) {
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack(spacing: dp(6)) {
                        Text(route.name)
                            .font(Font.hqMono(.body, weight: .medium))
                            .foregroundStyle(Color.hqLabel)
                        if isDefault {
                            statusPill("Default", foreground: Color.hqTintText, fill: Color.hqTint.opacity(0.12))
                        }
                    }
                    if !route.description.isEmpty {
                        Text(route.description)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(2)
                    }
                    if !summary.isEmpty {
                        Text(summary)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                SettingsChevron()
            }
            .hqRowPadding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hqMacRowHover()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("subagents.model-route.\(route.name)")
        .contextMenu {
            if !routing.readOnly {
                Button("Edit", systemImage: "pencil") {
                    openRouteEditor(route: route, state: routing.state ?? DelegationRoutingState())
                }
                if isDefault {
                    Button("Clear Default", systemImage: "star.slash") {
                        routing.enqueueModelMap { $0.withDefault(nil) }
                    }
                } else {
                    Button("Make Default", systemImage: "star") {
                        routing.enqueueModelMap { $0.withDefault(route.name) }
                    }
                }
                if index > 0 {
                    Button("Move Up", systemImage: "arrow.up") {
                        routing.enqueueModelMap { live in
                            guard let liveIdx = live.options.firstIndex(where: { $0.name == route.name }), liveIdx > 0 else { return live }
                            return live.moving(from: liveIdx, to: liveIdx - 1)
                        }
                    }
                }
                if index < map.options.count - 1 {
                    Button("Move Down", systemImage: "arrow.down") {
                        routing.enqueueModelMap { live in
                            guard let liveIdx = live.options.firstIndex(where: { $0.name == route.name }),
                                  liveIdx < live.options.count - 1 else { return live }
                            return live.moving(from: liveIdx, to: liveIdx + 1)
                        }
                    }
                }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    routePendingDelete = route
                }
            }
        }
    }

    @ViewBuilder private func defaultRouteRow(_ map: DelegationModelMap) -> some View {
        let choices = [""] + map.options.map(\.name)
        let selection = Binding<String>(
            get: { (routing.state?.modelMap ?? map).defaultRoute ?? "" },
            set: { picked in
                let current = routing.state?.modelMap ?? map
                let next = picked.isEmpty ? nil : picked
                guard next != current.defaultRoute else { return }
                Haptics.play(.selection)
                routing.enqueueModelMap { $0.withDefault(next) }
            }
        )
        if DeviceWord.isMac {
            MacFormRow(label: "Default Route", help: "Used when a subagent task doesn’t pick a route.") {
                MacPopUp(label: "Default Route", selection: selection, options: choices) { value in
                    value.isEmpty ? "Main Model (None)" : value
                }
                .disabled(routing.readOnly)
            }
            .accessibilityIdentifier("subagents.model-routes.default")
        } else {
            Picker("Default Route", selection: selection) {
                ForEach(choices, id: \.self) { value in
                    Text(value.isEmpty ? "Main Model (None)" : value).tag(value)
                }
            }
            .disabled(routing.readOnly)
            .accessibilityIdentifier("subagents.model-routes.default")
        }
    }

    private func removeModelRoute(_ name: String) {
        Haptics.play(.selection)
        routing.enqueueModelMap { $0.removing(named: name) }
    }

    private func openRouteEditor(route: DelegationModelRoute?, state: DelegationRoutingState) {
        openedChildScreen = true
        let taken = state.modelMap.options.map(\.name).filter { $0 != route?.name }
        let title = route == nil ? "New Model Route" : "Edit Route"
        let editor = ModelRouteEditorView(
            route: route,
            taken: taken,
            supportsDaybreak: state.supportsDaybreak,
            isDefaultRoute: route != nil && state.modelMap.defaultRoute == route?.name,
            readOnly: routing.readOnly,
            catalog: catalog,
            router: router,
            botName: botName,
            saveError: { routing.saveFailure },
            onSave: { updated in
                await routing.mutateModelMap { $0.upserting(updated, replacing: route?.name) }
            },
            onDelete: route.map { existing in
                {
                    await routing.mutateModelMap { $0.removing(named: existing.name) }
                }
            }
        )
        router.push(title, editor.hqMacFormSide(in: router.navigation))
    }

    // MARK: Named presets (`/api/plugins/advanced-delegation/presets`)

    @ViewBuilder private func presetsSection(_ state: DelegationRoutingState) -> some View {
        let names = routing.presets?.names ?? []
        let active = routing.presets?.active
        Section {
            if names.isEmpty {
                Text("No saved presets yet. Save your current routes to switch sets quickly.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                    .hqRowPadding(4)
                    .accessibilityIdentifier("subagents.presets.empty")
            } else {
                ForEach(names, id: \.self) { name in
                    let isActive = active == name
                    let isApplying = routing.applyingPreset == name
                    Button {
                        guard !routing.readOnly, !routing.presetBusy else { return }
                        Haptics.play(.selection)
                        Task { _ = await routing.usePreset(name) }
                    } label: {
                        HStack(spacing: dp(8)) {
                            Text(name)
                                .font(Font.hqMono(.body))
                                .foregroundStyle(Color.hqLabel)
                            if isActive {
                                statusPill("Active", foreground: Color.hqGreen, fill: Color.hqGreen.opacity(0.12))
                            }
                            Spacer(minLength: 8)
                            if isApplying {
                                ProgressView().controlSize(.small)
                            } else if isActive {
                                Image(systemName: "checkmark")
                                    .font(Font.hq(.footnote, weight: .semibold))
                                    .foregroundStyle(Color.hqTint)
                            }
                        }
                        .hqRowPadding(4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hqMacRowHover()
                    .disabled(routing.readOnly || routing.presetBusy)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("subagents.preset.\(name)")
                    .contextMenu {
                        if !routing.readOnly {
                            Button("Apply Preset", systemImage: "checkmark.circle") {
                                Task { _ = await routing.usePreset(name) }
                            }
                            if !state.modelMap.options.isEmpty {
                                Button("Overwrite with Current Routes", systemImage: "arrow.triangle.2.circlepath") {
                                    presetPendingOverwrite = name
                                }
                            }
                            Button("Rename…", systemImage: "pencil") {
                                presetRenameDraft = name
                                presetPendingRename = name
                            }
                            Divider()
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                presetPendingDelete = name
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    guard !routing.readOnly, let first = offsets.first, names.indices.contains(first) else { return }
                    presetPendingDelete = names[first]
                }
            }
            if !routing.readOnly, !state.modelMap.options.isEmpty {
                if DeviceWord.isMac {
                    Button("Save Current Routes as Preset…") {
                        presetNameDraft = active ?? ""
                        showSavePreset = true
                    }
                    .hqMacPushButton(leading: true)
                    .disabled(routing.presetBusy)
                    .accessibilityIdentifier("subagents.presets.save")
                } else {
                    Button {
                        presetNameDraft = active ?? ""
                        showSavePreset = true
                    } label: {
                        Label("Save Current Routes as Preset…", systemImage: "bookmark.fill")
                    }
                    .disabled(routing.presetBusy)
                    .accessibilityIdentifier("subagents.presets.save")
                }
            }
        } header: { HQSectionLabel {
            Text("Presets")
        } } footer: { HQSectionFooter {
            if let error = routing.presetError {
                Text(error).foregroundStyle(Color.hqRed)
                    .accessibilityIdentifier("subagents.presets.error")
            } else {
                Text("Save and switch named sets of model routes without rewriting them by hand.")
            }
        } }
    }

    // MARK: Profile routes (`delegation.backends.profile_routes`)

    @ViewBuilder private func profileRoutesSection(_ state: DelegationRoutingState) -> some View {
        let routes = state.profileRoutes
        let listed = state.listedHostAndMissingProfiles
        Section {
            if listed.isEmpty {
                Text("No Hermes profiles found on this host.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .hqRowPadding(4)
                    .accessibilityIdentifier("subagents.profile-routes.empty")
            } else {
                ForEach(listed, id: \.name) { item in
                    let botDisplay = router.services.bots.first { $0.id == item.name }?.name
                    let subtitle = (botDisplay != nil && botDisplay?.caseInsensitiveCompare(item.name) != .orderedSame) ? botDisplay : nil
                    ProfileRouteRow(
                        name: item.name,
                        displayName: subtitle,
                        missing: item.missing,
                        entry: routes.entry(item.name),
                        isDefault: routes.defaultProfile == item.name,
                        readOnly: routing.readOnly,
                        onToggle: { on in
                            Haptics.play(.selection)
                            routing.enqueueProfileRoutes { $0.toggling(item.name, enabled: on) }
                        },
                        onDescribe: { text in
                            routing.enqueueProfileRoutes { $0.describing(item.name, description: text) }
                        },
                        onMakeDefault: {
                            Haptics.play(.selection)
                            routing.enqueueProfileRoutes { $0.withDefault(item.name) }
                        },
                        onClearDefault: {
                            Haptics.play(.selection)
                            routing.enqueueProfileRoutes { $0.withDefault(nil) }
                        }
                    )
                }
                if !routes.profiles.isEmpty {
                    defaultProfileRow(routes)
                }
            }
        } header: { HQSectionLabel {
            Text("Profile Routes")
        } } footer: { HQSectionFooter {
            Text("Allow subagents to run as specific Hermes profiles, using each profile’s own model, credentials, skills, and instructions.")
        } }
    }

    @ViewBuilder private func defaultProfileRow(_ routes: DelegationProfileRoutes) -> some View {
        let choices = [""] + routes.profiles.map(\.name)
        let selection = Binding<String>(
            get: { (routing.state?.profileRoutes ?? routes).defaultProfile ?? "" },
            set: { picked in
                let current = routing.state?.profileRoutes ?? routes
                let next = picked.isEmpty ? nil : picked
                guard next != current.defaultProfile else { return }
                Haptics.play(.selection)
                routing.enqueueProfileRoutes { $0.withDefault(next) }
            }
        )
        if DeviceWord.isMac {
            MacFormRow(label: "Default Profile", help: "Used when a subagent task doesn’t pick a profile.") {
                MacPopUp(label: "Default Profile", selection: selection, options: choices) { value in
                    value.isEmpty ? "Main Model (None)" : value
                }
                .disabled(routing.readOnly)
            }
            .accessibilityIdentifier("subagents.profile-routes.default")
        } else {
            Picker("Default Profile", selection: selection) {
                ForEach(choices, id: \.self) { value in
                    Text(value.isEmpty ? "Main Model (None)" : value).tag(value)
                }
            }
            .disabled(routing.readOnly)
            .accessibilityIdentifier("subagents.profile-routes.default")
        }
    }

    // MARK: Inactive Subagent Model / Provider notice

    private func inactiveSubagentModelSection(_ state: DelegationRoutingState) -> some View {
        Section {
            VStack(alignment: .leading, spacing: dp(8)) {
                Label("Subagent Model & Provider Inactive", systemImage: "info.circle")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                Text(state.inactiveSubagentModelSummary)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if !routing.readOnly {
                    Button("Use Default Backend") {
                        Haptics.play(.selection)
                        Task { _ = await routing.chooseBackend(DelegationMode.defaultMode) }
                    }
                    .hqMacPushOnly()
                    .accessibilityIdentifier("subagents.inactive-model.use-default")
                }
            }
            .padding(.vertical, dp(6))
            .id(Self.inactiveModelAnchor)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("subagents.inactive-model")
        }
    }
}

// MARK: - Profile route row

private struct ProfileRouteRow: View {
    let name: String
    var displayName: String? = nil
    let missing: Bool
    let entry: DelegationProfileRoute?
    let isDefault: Bool
    let readOnly: Bool
    let onToggle: (Bool) -> Void
    let onDescribe: (String) -> Void
    let onMakeDefault: () -> Void
    let onClearDefault: () -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool

    private var enabled: Bool { entry != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Toggle(isOn: Binding(get: { enabled }, set: { on in
                if !on {
                    focused = false
                    draft = ""
                }
                onToggle(on)
            })) {
                HStack(spacing: dp(6)) {
                    Text(missing ? "\(name) (missing)" : name)
                        .font(Font.hq(.body))
                        .foregroundStyle(missing ? Color.hqLabel2 : Color.hqLabel)
                    if let displayName, !missing {
                        Text(displayName)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    if isDefault {
                        Text("Default")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqTintText)
                            .padding(.horizontal, dp(8))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color.hqTint.opacity(0.12)))
                    }
                }
            }
            .disabled(readOnly)
            if enabled {
                TextField("When should subagents pick this profile?", text: $draft)
                    .font(Font.hq(.footnote))
                    .focused($focused)
                    .disabled(readOnly)
                    .hqMacFieldBox()
                    .onSubmit(commit)
                    .onChange(of: focused) { _, now in if !now { commit() } }
                    .accessibilityLabel("\(name) description")
                    .accessibilityIdentifier("subagents.profile-route.\(name).description")
            }
        }
        .hqRowPadding(4)
        .onAppear { draft = entry?.description ?? "" }
        .onDisappear { commit() }
        .onChange(of: enabled) { _, now in
            if !now {
                focused = false
                draft = ""
            } else {
                draft = entry?.description ?? ""
            }
        }
        .onChange(of: entry?.description ?? "") { _, now in if !focused { draft = now } }
        .contextMenu {
            if enabled, !readOnly {
                if isDefault {
                    Button("Clear Default", systemImage: "star.slash", action: onClearDefault)
                } else {
                    Button("Make Default", systemImage: "star", action: onMakeDefault)
                }
            }
        }
        .accessibilityIdentifier("subagents.profile-route.\(name)")
    }

    private func commit() {
        guard enabled, !readOnly else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = (entry?.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != current { onDescribe(trimmed) }
    }
}

// MARK: - Model route editor

struct ModelRouteEditorView: View {
    let route: DelegationModelRoute?
    let taken: [String]
    let supportsDaybreak: Bool
    var isDefaultRoute: Bool = false
    let readOnly: Bool
    let catalog: ModelCatalogModel
    let router: SettingsRouter
    var botName: String? = nil
    var saveError: () -> String? = { nil }
    let onSave: (DelegationModelRoute) async -> Bool
    let onDelete: (() async -> Bool)?

    @State private var draft = DelegationModelRouteDraft()
    @State private var started = false
    @State private var submitted = false
    @State private var saving = false
    @State private var failure: String?
    @State private var fallbackNotice: String?
    @State private var showEndpoint = false
    @State private var selectedFallback: Int?
    @State private var confirmDelete = false

    private static let identityAnchor = "route-editor.section.identity"
    private static let modelAnchor = "route-editor.section.model"
    private static let optionsAnchor = "route-editor.section.options"
    private static let endpointAnchor = "route-editor.section.endpoint"

    private var modelCapabilities: ModelCapabilities? {
        catalog.capabilities(provider: draft.provider, model: draft.model)
    }

    private var modelOffersDaybreak: Bool? {
        catalog.offersDaybreak(provider: draft.provider, model: draft.model)
    }

    private var problems: [DelegationModelRouteDraft.Field: DelegationModelRouteDraft.Problem] {
        draft.validate(taken: taken, supportsDaybreak: supportsDaybreak, modelOffersDaybreak: modelOffersDaybreak)
    }

    private var firstProblemAnchor: String? {
        if problems[.name] != nil || problems[.description] != nil { return Self.identityAnchor }
        if problems[.provider] != nil || problems[.model] != nil { return Self.modelAnchor }
        if problems[.daybreak] != nil { return Self.optionsAnchor }
        if problems[.baseURL] != nil { return Self.endpointAnchor }
        return nil
    }

    private var showsDaybreak: Bool {
        (supportsDaybreak && DelegationMode.isCodexProvider(draft.provider) && modelOffersDaybreak != false) || draft.daybreak
    }

    private var daybreakEligible: Bool {
        supportsDaybreak && DelegationMode.isCodexProvider(draft.provider) && modelOffersDaybreak != false
    }

    private var daybreakSubtitle: String {
        if !supportsDaybreak {
            return "Your Advanced Delegation plugin doesn’t run Daybreak routes yet. Update it, or turn Daybreak off."
        }
        if !DelegationMode.isCodexProvider(draft.provider) {
            return "Requires the OpenAI Codex provider."
        }
        if modelOffersDaybreak == false {
            return "This model isn’t listed for Daybreak on your account."
        }
        return "Run this route with OpenAI’s Daybreak trusted-access program."
    }

    var body: some View {
        ScrollViewReader { proxy in
            List { Group {
                if let failure {
                    SaveFailureSection(text: failure, detail: nil, retry: nil, dismiss: { self.failure = nil })
                }
                identitySection
                modelSection
                optionsSection
                fallbacksSection
                endpointSection
                if route != nil, onDelete != nil, !readOnly {
                    Section {
                        Button("Delete Route", role: .destructive) {
                            confirmDelete = true
                        }
                        .disabled(saving)
                        .hqMacFormButton(destructive: true)
                        .accessibilityIdentifier("subagents.route-editor.delete")
                    }
                }
            }.hqMacSettingsRowInsets() }
            .settingsList().hqMacSettingsRows()
            .scrollDismissesKeyboard(.interactively)
            .saveFailureFeedback(failure)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else if !readOnly {
                        Button(route == nil ? "Add" : "Save") { submit(proxy: proxy) }
                            .keyboardShortcut(.return, modifiers: .command)
                            .fontWeight(.semibold)
                            .disabled(saving)
                            .accessibilityIdentifier("subagents.route-editor.save")
                    }
                }
            }
            .alert("Delete “\(route?.name ?? "")”?", isPresented: $confirmDelete) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { performDelete() }
            } message: {
                if isDefaultRoute {
                    Text("This is your default route. Subagents without a route will fall back to your main model.")
                } else {
                    Text("Subagents will no longer be able to pick this route.")
                }
            }
            .onAppear {
                guard !started else { return }
                started = true
                if let route {
                    draft = DelegationModelRouteDraft(route: route)
                    showEndpoint = !route.baseURL.isEmpty || !route.apiKey.isEmpty || !route.apiMode.isEmpty
                }
            }
            .task {
                if catalog.providers.isEmpty { await catalog.load() }
            }
            .accessibilityIdentifier("subagents.route-editor")
        }
    }

    // MARK: Editor sections

    private var identitySection: some View {
        let liveNameError: DelegationModelRouteDraft.Problem? = {
            guard let p = problems[.name] else { return nil }
            if submitted { return p }
            return p == .required ? nil : p
        }()
        return Section {
            fieldRow(label: "Name", placeholder: "e.g. fast, deep, local", text: $draft.name,
                     monospaced: true, capitalize: false, id: "subagents.route-editor.name")
                .id(Self.identityAnchor)
            fieldRow(label: "Description", placeholder: "What tasks should use this route", text: $draft.description,
                     monospaced: false, capitalize: true, id: "subagents.route-editor.description")
        } header: { HQSectionLabel {
            Text("Route")
        } } footer: { HQSectionFooter {
            if let p = liveNameError {
                Text(p.message(for: .name)).foregroundStyle(Color.hqRed)
            } else if submitted, let p = problems[.description] {
                Text(p.message(for: .description)).foregroundStyle(Color.hqRed)
            } else {
                Text("The agent only sees the route name and description — never your provider credentials or endpoint.")
            }
        } }
    }

    private var modelSection: some View {
        Section {
            let modelSummary: String = {
                if !draft.model.isEmpty {
                    if !draft.provider.isEmpty {
                        return catalog.describe(provider: draft.provider, model: draft.model)
                    }
                    return draft.model
                }
                return DeviceWord.isMac ? ConfigUnits.none : "Choose Model"
            }()
            ChooserRow(title: "Provider & Model", value: modelSummary) {
                openModelChooser()
            }
            .disabled(readOnly)
            .id(Self.modelAnchor)
            .accessibilityIdentifier("subagents.route-editor.model-chooser")

            if showEndpoint || (draft.provider.isEmpty && !draft.model.isEmpty) {
                fieldRow(label: "Model ID", placeholder: "e.g. qwen3-coder", text: $draft.model,
                         monospaced: true, capitalize: false, id: "subagents.route-editor.model-id")
            }
        } header: { HQSectionLabel {
            Text("Model")
        } } footer: { HQSectionFooter {
            if submitted, let p = problems[.provider] {
                Text(p.message(for: .provider)).foregroundStyle(Color.hqRed)
            } else if submitted, let p = problems[.model] {
                Text(p.message(for: .model)).foregroundStyle(Color.hqRed)
            }
        } }
    }

    private var optionsSection: some View {
        let caps = modelCapabilities
        let effortOptions = DelegationMode.reasoningEffortOptions(for: caps, current: draft.reasoningEffort)
        let tierOptions = DelegationMode.serviceTierOptions(for: caps, current: draft.serviceTier)
        let effortBinding = Binding<String>(
            get: { draft.reasoningEffort },
            set: { draft.reasoningEffort = $0 }
        )
        let tierBinding = Binding<String>(
            get: { draft.serviceTier },
            set: { draft.serviceTier = $0 }
        )
        return Section {
            if DeviceWord.isMac {
                MacFormRow(label: "Reasoning Effort") {
                    MacPopUp(label: "Reasoning Effort", selection: effortBinding, options: effortOptions) {
                        DelegationMode.reasoningEffortLabel($0)
                    }
                    .disabled(readOnly)
                }
                .id(Self.optionsAnchor)
                .accessibilityIdentifier("subagents.route-editor.reasoning")
                MacFormRow(label: "Speed Tier") {
                    MacPopUp(label: "Speed Tier", selection: tierBinding, options: tierOptions) {
                        DelegationMode.serviceTierLabel($0)
                    }
                    .disabled(readOnly)
                }
                .accessibilityIdentifier("subagents.route-editor.tier")
            } else {
                Picker("Reasoning Effort", selection: effortBinding) {
                    ForEach(effortOptions, id: \.self) { effort in
                        Text(DelegationMode.reasoningEffortLabel(effort)).tag(effort)
                    }
                }
                .disabled(readOnly)
                .id(Self.optionsAnchor)
                .accessibilityIdentifier("subagents.route-editor.reasoning")
                Picker("Speed Tier", selection: tierBinding) {
                    ForEach(tierOptions, id: \.self) { tier in
                        Text(DelegationMode.serviceTierLabel(tier)).tag(tier)
                    }
                }
                .disabled(readOnly)
                .accessibilityIdentifier("subagents.route-editor.tier")
            }
            if showsDaybreak {
                SwitchRow(
                    title: "Daybreak",
                    subtitle: daybreakSubtitle,
                    isOn: $draft.daybreak,
                    disabled: readOnly || (!daybreakEligible && !draft.daybreak)
                )
                .accessibilityIdentifier("subagents.route-editor.daybreak")
            }
        } header: { HQSectionLabel {
            Text("Options")
        } } footer: { HQSectionFooter {
            if let p = problems[.daybreak] {
                Text(p.message(for: .daybreak)).foregroundStyle(Color.hqRed)
            } else if caps?.reasoning == false {
                Text("This model doesn’t report reasoning effort support. Normal turns Fast off for this route.")
            } else {
                Text("Normal turns Fast off for this route. Fast and Ultrafast only apply on models that offer them.")
            }
        } }
    }

    private var fallbacksSection: some View {
        Section {
            ForEach(Array(draft.fallbackProviders.enumerated()), id: \.offset) { index, entry in
                HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center) {
                    Text("\(index + 1).").foregroundStyle(Color.hqLabel2).monospacedDigit()
                    VStack(alignment: .leading, spacing: dp(2)) {
                        Text(catalog.modelName(entry.provider, entry.model)).foregroundStyle(Color.hqLabel)
                        let sub = entry.provider.isEmpty ? entry.baseURL : catalog.providerName(entry.provider)
                        if !sub.isEmpty {
                            Text(sub)
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
                .hqRowPadding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .listRowBackground(DeviceWord.isMac && selectedFallback == index ? Color.hqTint.opacity(0.18) : nil)
                .onTapGesture { if DeviceWord.isMac { selectedFallback = index } }
                .contextMenu {
                    if !readOnly {
                        Button("Move Up", systemImage: "arrow.up") { moveFallback(index, by: -1) }.disabled(index == 0)
                        Button("Move Down", systemImage: "arrow.down") { moveFallback(index, by: 1) }
                            .disabled(index == draft.fallbackProviders.count - 1)
                        Button("Remove", systemImage: "minus.circle", role: .destructive) { removeFallback(index) }
                    }
                }
                .accessibilityIdentifier("subagents.route-editor.fallback-\(index)")
            }
            .onDelete { offsets in
                guard !readOnly else { return }
                draft.fallbackProviders.remove(atOffsets: offsets)
                fallbackNotice = nil
                if let selected = selectedFallback {
                    selectedFallback = draft.fallbackProviders.isEmpty ? nil : min(selected, draft.fallbackProviders.count - 1)
                }
            }
            .onMove { from, to in
                guard !readOnly else { return }
                Haptics.play(.selection)
                draft.fallbackProviders.move(fromOffsets: from, toOffset: to)
                selectedFallback = nil
            }
            if draft.fallbackProviders.isEmpty {
                SwitchRow(
                    title: "Disable Inherited Fallbacks",
                    subtitle: "Don’t fall back to your default subagent fallback chain if this route fails.",
                    isOn: $draft.disableFallbacks,
                    disabled: readOnly
                )
                .accessibilityIdentifier("subagents.route-editor.disable-fallbacks")
            }
            if !readOnly {
                if DeviceWord.isMac {
                    HStack(spacing: 0) {
                        MacAddRemoveButtons(
                            addLabel: "Add Fallback",
                            removeLabel: "Remove Fallback",
                            addHelp: "Add Fallback Provider…",
                            removeHelp: "Remove the Selected Fallback",
                            canRemove: selectedFallback != nil && !draft.fallbackProviders.isEmpty,
                            add: openFallbackChooser,
                            remove: { if let i = selectedFallback { removeFallback(i) } },
                            addIdentifier: "subagents.route-editor.fallback.add",
                            removeIdentifier: "subagents.route-editor.fallback.remove"
                        )
                        Spacer(minLength: 0)
                    }
                } else {
                    Button(action: openFallbackChooser) {
                        Label("Add Fallback Model…", systemImage: "plus")
                    }
                    .accessibilityIdentifier("subagents.route-editor.fallback.add")
                }
            }
        } header: { HQSectionLabel {
            Text("Fallback Providers")
        } } footer: { HQSectionFooter {
            if let fallbackNotice {
                Text(fallbackNotice).foregroundStyle(Color.hqOrange)
            } else if !draft.fallbackProviders.isEmpty {
                Text("Tried in order if this route’s primary model fails. \(DeviceWord.hold) a fallback to reorder or remove it.")
            } else if draft.disableFallbacks {
                Text("This route won’t fall back to other models if its primary model fails.")
            } else {
                Text("Optional backup models tried in order if this route’s primary model fails. Leave empty to inherit your subagent fallback chain.")
            }
        } }
    }

    private var endpointSection: some View {
        let hasBaseURL = !draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Section {
            if showEndpoint {
                fieldRow(label: "Base URL", placeholder: "http://localhost:8080/v1", text: $draft.baseURL,
                         monospaced: true, capitalize: false, keyboard: .URL, id: "subagents.route-editor.base-url")
                    .id(Self.endpointAnchor)
                if DeviceWord.isMac {
                    MacFormRow(label: "API Key") {
                        TextField("Optional", text: $draft.apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .hqMacFieldBox()
                            .disabled(readOnly)
                    }
                    .accessibilityIdentifier("subagents.route-editor.api-key")
                } else {
                    HStack {
                        Text("API Key").foregroundStyle(Color.hqLabel)
                        Spacer(minLength: 12)
                        TextField("Optional", text: $draft.apiKey)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(readOnly)
                    }
                    .accessibilityIdentifier("subagents.route-editor.api-key")
                }
                let apiModeBinding = Binding<String>(
                    get: { draft.apiMode },
                    set: { draft.apiMode = $0 }
                )
                if DeviceWord.isMac {
                    MacFormRow(label: "API Mode") {
                        MacPopUp(label: "API Mode", selection: apiModeBinding, options: DelegationMode.apiModes) {
                            DelegationMode.apiModeLabel($0)
                        }
                        .disabled(readOnly)
                    }
                    .accessibilityIdentifier("subagents.route-editor.api-mode")
                } else {
                    Picker("API Mode", selection: apiModeBinding) {
                        ForEach(DelegationMode.apiModes, id: \.self) { mode in
                            Text(DelegationMode.apiModeLabel(mode)).tag(mode)
                        }
                    }
                    .disabled(readOnly)
                    .accessibilityIdentifier("subagents.route-editor.api-mode")
                }
                if !draft.provider.isEmpty, hasBaseURL, !readOnly {
                    Button("Clear Provider (Use Direct Endpoint Only)") {
                        Haptics.play(.selection)
                        draft.provider = ""
                        draft.daybreak = false
                    }
                    .hqMacPushButton(leading: true)
                    .accessibilityIdentifier("subagents.route-editor.clear-provider")
                    Button("Clear Custom Endpoint (Use \(catalog.providerName(draft.provider)))") {
                        Haptics.play(.selection)
                        draft.baseURL = ""
                        draft.apiKey = ""
                        draft.apiMode = ""
                        showEndpoint = false
                    }
                    .hqMacPushButton(leading: true)
                    .accessibilityIdentifier("subagents.route-editor.clear-endpoint")
                }
            } else {
                Button("Configure Custom Endpoint…") {
                    HQMotion.withAnimation { showEndpoint = true }
                }
                .hqMacPushButton(leading: true)
                .id(Self.endpointAnchor)
                .accessibilityIdentifier("subagents.route-editor.show-endpoint")
            }
        } header: { HQSectionLabel {
            Text("Custom Endpoint")
        } } footer: { HQSectionFooter {
            if let p = problems[.baseURL] {
                Text(p.message(for: .baseURL)).foregroundStyle(Color.hqRed)
            } else if showEndpoint, !draft.provider.isEmpty, hasBaseURL {
                Text("Custom Base URL overrides \(catalog.providerName(draft.provider))’s default endpoint. Clear either one above if unintended.")
            } else {
                Text(showEndpoint
                     ? "Optional OpenAI-compatible base URL (such as a local model server). Leave API Key as-is to keep a stored key on \(HostWord.phrase)."
                     : "Optional — only needed for a custom OpenAI-compatible endpoint without a configured provider.")
            }
        } }
    }

    // MARK: Helpers

    @ViewBuilder
    private func fieldRow(label: String, placeholder: String, text: Binding<String>, monospaced: Bool,
                          capitalize: Bool, keyboard: UIKeyboardType = .default, id: String) -> some View {
        if DeviceWord.isMac {
            MacFormRow(label: label) {
                TextField(placeholder, text: text)
                    .font(monospaced ? Font.hqMono(.body) : Font.hq(.body))
                    .textInputAutocapitalization(capitalize ? .sentences : .never)
                    .autocorrectionDisabled(!capitalize)
                    .keyboardType(keyboard)
                    .hqMacFieldBox()
                    .disabled(readOnly)
            }
            .accessibilityIdentifier(id)
        } else {
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(label)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                TextField(placeholder, text: text)
                    .font(monospaced ? Font.hqMono(.body) : Font.hq(.body))
                    .textInputAutocapitalization(capitalize ? .sentences : .never)
                    .autocorrectionDisabled(!capitalize)
                    .keyboardType(keyboard)
                    .disabled(readOnly)
            }
            .hqRowPadding(2)
            .accessibilityIdentifier(id)
        }
    }

    private func openModelChooser() {
        let wasDirectEndpointOnly = draft.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let view = ModelChooserView(
            catalog: catalog,
            title: "Route Model",
            currentProvider: draft.provider,
            currentModel: draft.model,
            note: router.modelScope(bot: botName)
        ) { provider, model in
            router.closeChooser()
            draft.provider = provider
            draft.model = model
            if wasDirectEndpointOnly, !provider.isEmpty {
                draft.baseURL = ""
                draft.apiKey = ""
                draft.apiMode = ""
                showEndpoint = false
            }
            if !DelegationMode.isCodexProvider(provider) || catalog.offersDaybreak(provider: provider, model: model) == false {
                draft.daybreak = false
            }
            fallbackNotice = nil
        }
        router.openChooser("Route Model", view)
    }

    private func openFallbackChooser() {
        let view = ModelChooserView(
            catalog: catalog,
            title: "Add Fallback",
            currentProvider: "",
            currentModel: "",
            note: router.modelScope(bot: botName)
        ) { provider, model in
            router.closeChooser()
            if draft.matchesPrimary(provider: provider, model: model) {
                Haptics.play(.error)
                fallbackNotice = "That model is already this route’s primary model."
                return
            }
            if draft.hasFallback(provider: provider, model: model) {
                Haptics.play(.error)
                fallbackNotice = "That model is already in this route’s fallback list."
                return
            }
            fallbackNotice = nil
            draft.disableFallbacks = false
            draft.fallbackProviders.append(DelegationFallback(provider: provider, model: model))
        }
        router.openChooser("Add Fallback", view)
    }

    private func removeFallback(_ index: Int) {
        guard draft.fallbackProviders.indices.contains(index) else { return }
        draft.fallbackProviders.remove(at: index)
        fallbackNotice = nil
        selectedFallback = draft.fallbackProviders.isEmpty ? nil : min(index, draft.fallbackProviders.count - 1)
    }

    private func moveFallback(_ index: Int, by step: Int) {
        let target = index + step
        guard draft.fallbackProviders.indices.contains(index), draft.fallbackProviders.indices.contains(target) else { return }
        draft.fallbackProviders.swapAt(index, target)
        selectedFallback = target
    }

    private func performDelete() {
        guard let onDelete else { return }
        Haptics.play(.selection)
        saving = true
        failure = nil
        Task {
            let ok = await onDelete()
            saving = false
            if ok {
                router.navigation?.popViewController(animated: true)
            } else {
                failure = saveError() ?? "Your gateway didn’t accept the change."
            }
        }
    }

    private func submit(proxy: ScrollViewProxy) {
        submitted = true
        guard problems.isEmpty else {
            Haptics.play(.error)
            if let anchor = firstProblemAnchor {
                HQMotion.withAnimation { proxy.scrollTo(anchor, anchor: .center) }
            }
            return
        }
        saving = true
        failure = nil
        let built = draft.buildRoute(previous: route)
        Task {
            let ok = await onSave(built)
            saving = false
            if ok {
                Haptics.play(.success)
                router.navigation?.popViewController(animated: true)
            } else {
                failure = saveError() ?? "Your gateway didn’t accept the change."
            }
        }
    }
}

// MARK: - Opening Subagents per bot (`?profile=`)

extension BotModelPages {
    static func openSubagents(_ bot: Bot, services: any AppServices, store: GatewayConfigStore? = nil,
                              on navigation: UINavigationController?) {
        guard let navigation, let store = store ?? contextWindowStore(for: bot, services: services) else { return }
        Haptics.play(.selection)
        let own = isDefault(bot.id)
        let router = SettingsRouter(services: services, navigation: navigation)
        let page = SettingsPageController(
            title: "Subagents",
            SubagentsView(store: store, router: router, botName: own ? nil : bot.name)
                .hqMacFormSide(in: navigation)
        )
        page.onDisappear = { store.flush() }
        router.push(page)
    }
}
