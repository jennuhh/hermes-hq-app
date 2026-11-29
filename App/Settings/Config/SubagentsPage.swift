// Settings › Advanced › Subagents (and per bot from Bot Info › Brain and More › Bot Profiles):
// Supports Hermes' pluggable delegation backends (`delegation.backend`: Default, Model routes, Profile routes)
// from the official `advanced-delegation` plugin (v1.2.0) alongside the built-in `delegation.*` settings.
// Talks to `/api/delegation/routing` (and its PUT endpoints) with `?profile=` scoping, falling back cleanly
// to `GET`/`PUT /api/config` on older gateways that do not yet expose `/api/delegation/*`.

import Observation
import SwiftUI
import UIKit

// MARK: - Routing model

@MainActor @Observable
final class SubagentsRoutingModel {
    private(set) var state: DelegationRoutingState?
    private(set) var loading = false
    private(set) var saving = false
    var loadError: String?
    var saveFailure: String?
    var saveDetail: String?
    @ObservationIgnored var retrySave: (() -> Void)?

    @ObservationIgnored let store: GatewayConfigStore
    @ObservationIgnored let hostProfiles: [String]
    @ObservationIgnored private var saveChain: Task<Void, Never>?
    @ObservationIgnored private var writeGeneration = 0

    init(store: GatewayConfigStore, hostProfiles: [String] = []) {
        self.store = store
        self.hostProfiles = hostProfiles
    }

    var readOnly: Bool { store.readOnly }

    func load(force: Bool = false) async {
        if loading { return }
        if !force, state != nil { return }
        loading = true
        defer { loading = false }
        do {
            let loaded = try await store.api.delegationRouting()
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

    @discardableResult
    func chooseBackend(_ mode: String) async -> Bool {
        let normalized = DelegationMode.normalized(mode)
        return await writeThrough(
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
    }

    @discardableResult
    func saveModelMap(_ next: DelegationModelMap) async -> Bool {
        await writeThrough(
            patch: { current in
                var copy = current
                copy.modelMap = next
                return copy
            },
            dedicated: { api in
                let saved = try await api.saveDelegationModelRoutes(next)
                return { current in
                    var copy = current
                    copy.modelMap = saved
                    return copy
                }
            },
            fallbackPatch: DelegationRoutingState.configPatchForModelMap(next),
            retry: { [weak self] in Task { await self?.saveModelMap(next) } }
        )
    }

    @discardableResult
    func saveProfileRoutes(_ next: DelegationProfileRoutes) async -> Bool {
        await writeThrough(
            patch: { current in
                var copy = current
                copy.profileRoutes = next
                return copy
            },
            dedicated: { api in
                let saved = try await api.saveDelegationProfileRoutes(next)
                return { current in
                    var copy = current
                    copy.profileRoutes = saved
                    return copy
                }
            },
            fallbackPatch: DelegationRoutingState.configPatchForProfileRoutes(next),
            retry: { [weak self] in Task { await self?.saveProfileRoutes(next) } }
        )
    }

    func dismissFailure() {
        saveFailure = nil
        saveDetail = nil
        retrySave = nil
    }

    /// Optimistically paints `patch`, serializes the write behind any earlier edit, and adopts the server's
    /// answer only if no newer write superseded it. On failure, re-reads so the screen reflects the host.
    private func writeThrough(
        patch: (DelegationRoutingState) -> DelegationRoutingState,
        dedicated: @escaping (GatewaySettingsAPI) async throws -> ((DelegationRoutingState) -> DelegationRoutingState),
        fallbackPatch: JSONValue,
        retry: @escaping () -> Void
    ) async -> Bool {
        guard !readOnly else {
            saveFailure = BotWriteError.readOnlyReason
            saveDetail = nil
            retrySave = nil
            return false
        }
        guard let current = state else { return false }
        let usesDedicated = current.usesDedicatedAPI
        state = patch(current)
        saveFailure = nil
        saveDetail = nil
        retrySave = nil

        writeGeneration &+= 1
        let generation = writeGeneration
        let previous = saveChain
        saving = true

        var succeeded = false
        let task = Task { @MainActor in
            await previous?.value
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
                await self.load(force: true)
            }
            if self.writeGeneration == generation {
                self.saving = false
                self.saveChain = nil
            }
        }
        saveChain = task
        await task.value
        return succeeded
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
    @State private var selectedRoute: String?

    private static let saveFailureAnchor = "subagents.save-failure"

    init(store: GatewayConfigStore, router: SettingsRouter, botName: String? = nil) {
        self.store = store
        self.router = router
        self.botName = botName
        let profiles = router.services.bots.map(\.id)
        _routing = State(initialValue: SubagentsRoutingModel(store: store, hostProfiles: profiles))
        _catalog = State(initialValue: ModelCatalogModel(api: store.api))
    }

    private var delegationPage: ConfigPage? { ConfigCatalog.page("advanced.delegation") }
    private var state: DelegationRoutingState? { routing.state }
    private var routesOwnModel: Bool { state?.routesOwnSubagentModel == true }

    var body: some View {
        ScrollViewReader { proxy in
            List { Group {
                ConfigFailureSection(store: store)
                if let failure = routing.saveFailure {
                    SaveFailureSection(text: failure, detail: routing.saveDetail, retry: routing.retrySave,
                                       dismiss: { routing.dismissFailure() }, anchor: Self.saveFailureAnchor)
                }
                routingSection
                if let state {
                    if state.configured == DelegationMode.modelMap {
                        modelRoutesSection(state)
                    } else if state.configured == DelegationMode.profileRoutes {
                        profileRoutesSection(state)
                    }
                    if state.routesOwnSubagentModel {
                        inactiveSubagentModelSection(state)
                    }
                }
                if let page = delegationPage {
                    ConfigFieldsContent(page: page, store: store, router: router,
                                        excluding: routesOwnModel ? DelegationMode.inactiveFields : [],
                                        showsLoadState: state == nil)
                }
            }.hqMacSettingsRowInsets() }
            .settingsList().hqMacSettingsRows()
            .saveFailureFeedback(routing.saveFailure, anchor: Self.saveFailureAnchor)
            .saveFailureFeedback(store.failure?.text)
            .task {
                async let configLoad: Void = store.load()
                async let catalogLoad: Void = catalog.load()
                _ = await (configLoad, catalogLoad)
                await routing.load()
                if let page = delegationPage {
                    await ConfigFieldReveal.shared.reveal(store.fields(page).map(\.key), proxy: proxy)
                }
            }
            .refreshable {
                async let configLoad: Void = store.load(force: true)
                async let catalogLoad: Void = catalog.load()
                _ = await (configLoad, catalogLoad)
                await routing.load(force: true)
            }
            .accessibilityIdentifier("subagents.list")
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
                    blockedNoticeRow(blocked)
                }
            } header: { HQSectionLabel {
                Text("Delegation Backend")
            } } footer: { HQSectionFooter {
                let base = "Choose how subagents pick their model. Model routes and Profile routes are provided by the Advanced Delegation plugin."
                Text(SettingsWords.botScoped(base, bot: botName, defaultBot: router.defaultBotName, otherBots: router.hasOtherBots))
                    .accessibilityIdentifier("subagents.backend.footer")
            } }
        } else if routing.loading {
            LoadingSection(text: "Loading subagent routing…")
        } else if let error = routing.loadError {
            LoadFailureSection(title: "Couldn’t Load Delegation Routing", text: error) {
                Task { await routing.load(force: true) }
            }
        }
    }

    private func backendRow(_ mode: String, in state: DelegationRoutingState) -> some View {
        let selected = state.configured == mode
        let available = state.isAvailable(mode)
        let info = state.backendInfo(mode)
        let title = DelegationMode.title(for: mode, backends: state.backends)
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
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(Font.hq(.body))
                            .foregroundStyle(available ? Color.hqLabel : Color.hqLabel2)
                        if !available && DelegationMode.isPluginMode(mode) {
                            Text("Plugin")
                                .font(Font.hq(.caption2).weight(.medium))
                                .foregroundStyle(Color.hqLabel2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.hqFill3))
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

    private func blockedNoticeRow(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Active Backend Unavailable", systemImage: "exclamationmark.triangle.fill")
                .font(Font.hq(.subheadline).weight(.semibold))
                .foregroundStyle(Color.hqOrange)
            Text("\(reason) Subagents are blocked until this backend is available or you switch back to Default.")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            if !routing.readOnly {
                Button("Switch to Default") {
                    Haptics.play(.selection)
                    Task { _ = await routing.chooseBackend(DelegationMode.defaultMode) }
                }
                .hqMacFormButton()
                .accessibilityIdentifier("subagents.backend.switch-default")
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subagents.backend.blocked")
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
                ForEach(Array(map.options.enumerated()), id: \.offset) { index, route in
                    modelRouteRow(route, index: index, map: map, supportsDaybreak: state.supportsDaybreak)
                }
                .onDelete { offsets in
                    guard !routing.readOnly else { return }
                    Haptics.play(.selection)
                    var next = map
                    for index in offsets.sorted(by: >) where next.options.indices.contains(index) {
                        next = next.removing(named: next.options[index].name)
                    }
                    Task { _ = await routing.saveModelMap(next) }
                }
                defaultRouteRow(map)
            }
            if !routing.readOnly {
                if DeviceWord.isMac {
                    HStack(spacing: 0) {
                        MacAddRemoveButtons(
                            addLabel: "Add Model Route",
                            removeLabel: "Remove Model Route",
                            addHelp: "Add Model Route…",
                            removeHelp: "Remove the Selected Route",
                            canRemove: selectedRoute != nil && map.options.contains(where: { $0.name == selectedRoute }),
                            add: { openRouteEditor(route: nil, state: state) },
                            remove: {
                                guard let name = selectedRoute else { return }
                                removeModelRoute(name, from: map)
                            },
                            addIdentifier: "subagents.model-routes.add",
                            removeIdentifier: "subagents.model-routes.remove"
                        )
                        Spacer(minLength: 0)
                    }
                } else {
                    Button { openRouteEditor(route: nil, state: state) } label: {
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
            if DeviceWord.isMac { selectedRoute = route.name }
            openRouteEditor(route: route, state: routing.state ?? DelegationRoutingState())
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(route.name)
                            .font(Font.hq(.body).monospaced().weight(.medium))
                            .foregroundStyle(Color.hqLabel)
                        if isDefault {
                            Text("Default")
                                .font(Font.hq(.caption2).weight(.semibold))
                                .foregroundStyle(Color.hqTintText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.hqTint.opacity(0.14)))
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
        .listRowBackground(DeviceWord.isMac && selectedRoute == route.name ? Color.hqTint.opacity(0.14) : nil)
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
                        Task { _ = await routing.saveModelMap(map.withDefault(nil)) }
                    }
                } else {
                    Button("Make Default", systemImage: "star") {
                        Task { _ = await routing.saveModelMap(map.withDefault(route.name)) }
                    }
                }
                if index > 0 {
                    Button("Move Up", systemImage: "arrow.up") {
                        Task { _ = await routing.saveModelMap(map.moving(from: index, to: index - 1)) }
                    }
                }
                if index < map.options.count - 1 {
                    Button("Move Down", systemImage: "arrow.down") {
                        Task { _ = await routing.saveModelMap(map.moving(from: index, to: index + 1)) }
                    }
                }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    removeModelRoute(route.name, from: map)
                }
            }
        }
    }

    @ViewBuilder private func defaultRouteRow(_ map: DelegationModelMap) -> some View {
        let choices = [""] + map.options.map(\.name)
        let selection = Binding<String>(
            get: { map.defaultRoute ?? "" },
            set: { picked in
                let next = picked.isEmpty ? nil : picked
                guard next != map.defaultRoute else { return }
                Haptics.play(.selection)
                Task { _ = await routing.saveModelMap(map.withDefault(next)) }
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

    private func removeModelRoute(_ name: String, from map: DelegationModelMap) {
        Haptics.play(.selection)
        let next = map.removing(named: name)
        if selectedRoute == name { selectedRoute = nil }
        Task { _ = await routing.saveModelMap(next) }
    }

    private func openRouteEditor(route: DelegationModelRoute?, state: DelegationRoutingState) {
        let taken = state.modelMap.options.map(\.name).filter { $0 != route?.name }
        let title = route == nil ? "New Model Route" : "Edit Route"
        let editor = ModelRouteEditorView(
            route: route,
            taken: taken,
            supportsDaybreak: state.supportsDaybreak,
            readOnly: routing.readOnly,
            catalog: catalog,
            router: router,
            botName: botName,
            saveError: { routing.saveFailure },
            onSave: { updated in
                let current = routing.state?.modelMap ?? state.modelMap
                return await routing.saveModelMap(current.upserting(updated, replacing: route?.name))
            },
            onDelete: route.map { existing in
                {
                    let current = routing.state?.modelMap ?? state.modelMap
                    return await routing.saveModelMap(current.removing(named: existing.name))
                }
            }
        )
        router.push(title, editor.hqMacFormSide(in: router.navigation))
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
                    ProfileRouteRow(
                        name: item.name,
                        missing: item.missing,
                        entry: routes.entry(item.name),
                        isDefault: routes.defaultProfile == item.name,
                        readOnly: routing.readOnly,
                        onToggle: { on in
                            Haptics.play(.selection)
                            Task { _ = await routing.saveProfileRoutes(routes.toggling(item.name, enabled: on)) }
                        },
                        onDescribe: { text in
                            Task { _ = await routing.saveProfileRoutes(routes.describing(item.name, description: text)) }
                        },
                        onMakeDefault: {
                            Haptics.play(.selection)
                            Task { _ = await routing.saveProfileRoutes(routes.withDefault(item.name)) }
                        },
                        onClearDefault: {
                            Haptics.play(.selection)
                            Task { _ = await routing.saveProfileRoutes(routes.withDefault(nil)) }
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
            get: { routes.defaultProfile ?? "" },
            set: { picked in
                let next = picked.isEmpty ? nil : picked
                guard next != routes.defaultProfile else { return }
                Haptics.play(.selection)
                Task { _ = await routing.saveProfileRoutes(routes.withDefault(next)) }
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
            VStack(alignment: .leading, spacing: 8) {
                Label("Subagent Model & Provider Inactive", systemImage: "info.circle")
                    .font(Font.hq(.subheadline).weight(.semibold))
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
                    .hqMacFormButton()
                    .accessibilityIdentifier("subagents.inactive-model.use-default")
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("subagents.inactive-model")
        }
    }
}

// MARK: - Profile route row

private struct ProfileRouteRow: View {
    let name: String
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
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { enabled }, set: { onToggle($0) })) {
                HStack(spacing: 6) {
                    Text(missing ? "\(name) (missing)" : name)
                        .font(Font.hq(.body))
                        .foregroundStyle(missing ? Color.hqLabel2 : Color.hqLabel)
                    if isDefault {
                        Text("Default")
                            .font(Font.hq(.caption2).weight(.semibold))
                            .foregroundStyle(Color.hqTintText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.hqTint.opacity(0.14)))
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
    @State private var showEndpoint = false
    @State private var selectedFallback: Int?

    private var problems: [DelegationModelRouteDraft.Field: DelegationModelRouteDraft.Problem] {
        draft.validate(taken: taken)
    }

    private var canSave: Bool {
        !readOnly && !saving && problems.isEmpty
    }

    private var showsDaybreak: Bool {
        supportsDaybreak || draft.daybreak
    }

    var body: some View {
        List { Group {
            if let failure {
                SaveFailureSection(text: failure, detail: nil, retry: nil, dismiss: { self.failure = nil })
            }
            identitySection
            modelSection
            optionsSection
            fallbacksSection
            endpointSection
            if route != nil, let onDelete, !readOnly {
                Section {
                    Button("Delete Route", role: .destructive) {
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
                    Button(route == nil ? "Add" : "Save") { submit() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                        .accessibilityIdentifier("subagents.route-editor.save")
                }
            }
        }
        .onAppear {
            guard !started else { return }
            started = true
            if let route {
                draft = DelegationModelRouteDraft(route: route)
                showEndpoint = !route.baseURL.isEmpty || !route.apiKey.isEmpty
            }
        }
        .task {
            if catalog.providers.isEmpty { await catalog.load() }
        }
        .accessibilityIdentifier("subagents.route-editor")
    }

    // MARK: Editor sections

    private var identitySection: some View {
        Section {
            fieldRow(label: "Name", placeholder: "e.g. fast, deep, local", text: $draft.name,
                     monospaced: true, capitalize: false, id: "subagents.route-editor.name")
            fieldRow(label: "Description", placeholder: "What tasks should use this route", text: $draft.description,
                     monospaced: false, capitalize: true, id: "subagents.route-editor.description")
        } header: { HQSectionLabel {
            Text("Route")
        } } footer: { HQSectionFooter {
            if submitted, let p = problems[.name] {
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
        Section {
            let effortBinding = Binding<String>(
                get: { draft.reasoningEffort },
                set: { draft.reasoningEffort = $0 }
            )
            let tierOptions = [""] + DelegationMode.serviceTiers
            let tierBinding = Binding<String>(
                get: { draft.serviceTier },
                set: { draft.serviceTier = $0 }
            )
            if DeviceWord.isMac {
                MacFormRow(label: "Reasoning Effort") {
                    MacPopUp(label: "Reasoning Effort", selection: effortBinding, options: DelegationMode.reasoningEfforts) {
                        DelegationMode.reasoningEffortLabel($0)
                    }
                    .disabled(readOnly)
                }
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
                    ForEach(DelegationMode.reasoningEfforts, id: \.self) { effort in
                        Text(DelegationMode.reasoningEffortLabel(effort)).tag(effort)
                    }
                }
                .disabled(readOnly)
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
                    subtitle: DelegationMode.isCodexProvider(draft.provider)
                        ? "Run this route with OpenAI’s Daybreak trusted-access program."
                        : "Requires the OpenAI Codex provider.",
                    isOn: $draft.daybreak,
                    disabled: readOnly || (!DelegationMode.isCodexProvider(draft.provider) && !draft.daybreak)
                )
                .accessibilityIdentifier("subagents.route-editor.daybreak")
            }
        } header: { HQSectionLabel {
            Text("Options")
        } } footer: { HQSectionFooter {
            if submitted, let p = problems[.daybreak] {
                Text(p.message(for: .daybreak)).foregroundStyle(Color.hqRed)
            }
        } }
    }

    private var fallbacksSection: some View {
        Section {
            ForEach(Array(draft.fallbackProviders.enumerated()), id: \.offset) { index, entry in
                HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center) {
                    Text("\(index + 1).").foregroundStyle(Color.hqLabel2).monospacedDigit()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(catalog.modelName(entry.provider, entry.model)).foregroundStyle(Color.hqLabel)
                        Text(entry.provider.isEmpty ? entry.baseURL : catalog.providerName(entry.provider))
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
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
            Text(draft.fallbackProviders.isEmpty
                 ? "Optional backup models tried in order if this route’s primary model fails."
                 : "Tried in order if this route’s primary model fails.")
        } }
    }

    private var endpointSection: some View {
        Section {
            if showEndpoint {
                fieldRow(label: "Base URL", placeholder: "http://localhost:8080/v1", text: $draft.baseURL,
                         monospaced: true, capitalize: false, keyboard: .URL, id: "subagents.route-editor.base-url")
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
            } else {
                Button("Configure Custom Endpoint…") {
                    HQMotion.withAnimation { showEndpoint = true }
                }
                .accessibilityIdentifier("subagents.route-editor.show-endpoint")
            }
        } header: { HQSectionLabel {
            Text("Custom Endpoint")
        } } footer: { HQSectionFooter {
            Text(showEndpoint
                 ? "Optional OpenAI-compatible base URL (such as a local model server). Leave API Key as-is to keep a stored key on \(HostWord.phrase)."
                 : "Optional — only needed for a custom OpenAI-compatible endpoint without a configured provider.")
        } }
    }

    // MARK: Helpers

    @ViewBuilder
    private func fieldRow(label: String, placeholder: String, text: Binding<String>, monospaced: Bool,
                          capitalize: Bool, keyboard: UIKeyboardType = .default, id: String) -> some View {
        if DeviceWord.isMac {
            MacFormRow(label: label) {
                TextField(placeholder, text: text)
                    .font(monospaced ? Font.hq(.body).monospaced() : Font.hq(.body))
                    .textInputAutocapitalization(capitalize ? .sentences : .never)
                    .autocorrectionDisabled(!capitalize)
                    .keyboardType(keyboard)
                    .hqMacFieldBox()
                    .disabled(readOnly)
            }
            .accessibilityIdentifier(id)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                TextField(placeholder, text: text)
                    .font(monospaced ? Font.hq(.body).monospaced() : Font.hq(.body))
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
            if !DelegationMode.isCodexProvider(provider) { draft.daybreak = false }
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
            draft.fallbackProviders.append(DelegationFallback(provider: provider, model: model))
        }
        router.openChooser("Add Fallback", view)
    }

    private func removeFallback(_ index: Int) {
        guard draft.fallbackProviders.indices.contains(index) else { return }
        draft.fallbackProviders.remove(at: index)
        selectedFallback = draft.fallbackProviders.isEmpty ? nil : min(index, draft.fallbackProviders.count - 1)
    }

    private func moveFallback(_ index: Int, by step: Int) {
        let target = index + step
        guard draft.fallbackProviders.indices.contains(index), draft.fallbackProviders.indices.contains(target) else { return }
        draft.fallbackProviders.swapAt(index, target)
        selectedFallback = target
    }

    private func submit() {
        submitted = true
        guard problems.isEmpty else {
            Haptics.play(.error)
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
