// Settings › Model (`vendor/.../settings/model-settings.tsx`, `fallback-models-field.tsx`): Main Model (provider and
// model, applied with `POST /api/model/set` scope main — an expensive model asks first — plus Reasoning Effort and Fast
// Mode as sparse config writes), Fallback Models (`fallback_providers`), Auxiliary Models (each helper task's model,
// `POST /api/model/set` scope auxiliary) and Mixture of Agents (`GET`/`PUT /api/model/moa`). Main Model is the default
// profile's; each bot's own is its Bot Info › Default Model (`BotDefaultModel`, the same call with `?profile=`), and
// its own Fallback Models and Auxiliary Models are these pages on its `?profile=` (`BotModelPages`).

import Observation
import SwiftUI
import UIKit

// MARK: - The provider catalog

@MainActor @Observable
final class ModelCatalogModel {
    /// [provider-manager] As the menus show them: the owner's names, hidden models left out (the one in use kept), models
    /// added by hand, and no provider turned off (`ProviderPrefs`). `raw` is the gateway's own answer.
    var providers: [ModelProviderOption] { raw.applying(prefs, keepProvider: mainProvider, keepModel: mainModel) }
    var raw: [ModelProviderOption] = []
    /// Read again when the names or short lists change (another page, another device).
    var prefs = ProviderPrefs.active
    @ObservationIgnored private var prefsWatch: NSObjectProtocol?
    var mainProvider = ""
    var mainModel = ""
    var loading = false
    var loadError: String?
    /// A load has gone through (an empty catalog after one is the gateway's answer, not one on its way).
    var loaded = false
    @ObservationIgnored let api: GatewaySettingsAPI?

    init(api: GatewaySettingsAPI?) {
        self.api = api
        prefsWatch = NotificationCenter.default.addObserver(forName: ProviderPrefsStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.prefs = ProviderPrefs.active }
        }
    }

    isolated deinit { if let prefsWatch { NotificationCenter.default.removeObserver(prefsWatch) } }

    /// A model's name under a provider: the owner's, else the usual one.
    func modelName(_ provider: String, _ model: String) -> String {
        prefs.modelName(provider: provider, model: model) ?? ModelNames.displayModelName(model)
    }

    func load() async {
        guard let api, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            async let options = api.modelOptions()
            async let info = api.modelInfo()
            let (rows, main) = try await (options, info)
            raw = rows
            prefs = ProviderPrefs.active
            mainProvider = main["provider"]?.string ?? ""
            mainModel = main["model"]?.string ?? ""
            loadError = nil
            loaded = true
        } catch {
            AppLog.note("settings", "model catalog failed: \(type(of: error))")
            loadError = SettingsErrorText.load(error)
        }
    }

    func provider(_ slug: String) -> ModelProviderOption? {
        providers.first { $0.slug == slug } ?? providers.first { $0.slug.lowercased() == slug.lowercased() }
    }

    func providerName(_ slug: String) -> String {
        if slug.isEmpty { return "None" }
        return provider(slug)?.name ?? ConfigText.pretty(slug)
    }

    /// "Claude Opus 5.5 · Anthropic".
    func describe(provider: String, model: String) -> String {
        guard !model.isEmpty else { return DeviceWord.isMac ? ConfigUnits.none : "Not Set" }   // [mac] Stress test 2026-10-28 #101
        return "\(modelName(provider, model)) · \(providerName(provider))"
    }

    /// Capabilities reported by `/api/model/options` for `(provider, model)` in the raw gateway catalog.
    func capabilities(provider slug: String, model: String) -> ModelCapabilities? {
        guard !slug.isEmpty, !model.isEmpty else { return nil }
        let row = raw.first { $0.slug == slug } ?? raw.first { $0.slug.lowercased() == slug.lowercased() }
        return row?.capabilities[model]
    }

    /// Whether the gateway's Codex catalog explicitly lists Daybreak for `(provider, model)`:
    /// `true` when listed, `false` when the provider's catalog loaded capabilities without Daybreak for this model,
    /// `nil` when the catalog hasn't loaded or doesn't report capabilities (older gateway).
    func offersDaybreak(provider slug: String, model: String) -> Bool? {
        guard DelegationMode.isCodexProvider(slug), !model.isEmpty else { return false }
        guard loaded else { return nil }
        let row = raw.first { $0.slug == slug }
            ?? raw.first { $0.slug.lowercased() == slug.lowercased() }
            ?? raw.first { DelegationMode.isCodexProvider($0.slug) }
        guard let row, !row.capabilities.isEmpty else { return nil }
        return row.capabilities[model]?.daybreak == true
    }
}

/// Picks a provider, then one of its models (`ModelSelect`): a provider without models offers a typed model name.
struct ModelChooserView: View {
    let catalog: ModelCatalogModel
    let title: String
    var currentProvider: String
    var currentModel: String
    /// MoA slots can't be the `moa` provider itself.
    var excludeMoa = false
    /// Under the provider: whose model this is (a bot's own Default Model).
    var note: String? = nil
    /// Optional top-level option to clear/inherit (e.g. "Main Model (Inherited)" for Default-mode Subagent Model).
    var clearTitle: String? = nil
    var clearSelected = false
    var onClear: (() -> Void)? = nil
    let pick: (_ provider: String, _ model: String) -> Void
    @State private var provider: String = ""
    @State private var custom = ""
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var availableRows: [ModelProviderOption] {
        catalog.providers.filter { !excludeMoa || $0.slug.lowercased() != "moa" }
    }

    private func syncDefaultProvider() {
        let rows = availableRows
        if !provider.isEmpty {
            if let canonical = rows.first(where: { $0.slug.caseInsensitiveCompare(provider) == .orderedSame })?.slug,
               canonical != provider {
                provider = canonical
            }
            return
        }
        if !currentProvider.isEmpty {
            provider = rows.first(where: { $0.slug.caseInsensitiveCompare(currentProvider) == .orderedSame })?.slug ?? currentProvider
            return
        }
        // Preselect the main provider (or first ready provider) so the chooser opens with searchable models instead of a blank page.
        if !catalog.mainProvider.isEmpty,
           let main = rows.first(where: { $0.slug.caseInsensitiveCompare(catalog.mainProvider) == .orderedSame }) {
            provider = main.slug
        } else if let ready = rows.first(where: \.isReady) ?? rows.first {
            provider = ready.slug
        }
    }

    private func isSelected(provider candidateProvider: String, model candidateModel: String) -> Bool {
        !clearSelected
            && candidateProvider.caseInsensitiveCompare(currentProvider) == .orderedSame
            && candidateModel == currentModel
    }

    var body: some View {
        List { Group {
            if let clearTitle, let onClear {
                Section {
                    Button {
                        Haptics.play(.selection)
                        onClear()
                    } label: {
                        HQOptionRowLabel(title: clearTitle, selected: clearSelected)
                    }
                    .hqRadioRow()
                    .accessibilityAddTraits(clearSelected ? .isSelected : [])
                    .accessibilityIdentifier("model-chooser.clear")
                }
            }
            // A bot's own catalog is read here, after the push (the other pages read theirs first): "Loading…" until it
            // comes, and a failure says why with Try Again rather than leaving a blank page.
            if catalog.providers.isEmpty, let error = catalog.loadError, !catalog.loading {
                LoadFailureSection(title: "Couldn’t Load Models", text: error) { Task { await catalog.load() } }
            } else if catalog.providers.isEmpty, !catalog.loaded {
                LoadingSection()
            } else if availableRows.isEmpty {
                Section {
                    Text("No providers are set up on \(HostWord.phrase) yet. Add one in Settings › Providers.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                        .hqRowPadding(4)
                        .accessibilityIdentifier("model-chooser.empty")
                }
            } else {
                choices
            }
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        .onAppear { syncDefaultProvider() }
        .onChange(of: catalog.loaded) { _, loaded in if loaded { syncDefaultProvider() } }
        .onChange(of: provider) { old, now in
            guard !old.isEmpty, old != now else { return }
            query = ""
            custom = ""
        }
        .task { if catalog.providers.isEmpty { await catalog.load() } }
    }

    @ViewBuilder private var choices: some View {
        Section {
            let rows = availableRows
            if DeviceWord.isMac {
                // [macpass-settings r3] The form's bordered pop-up, as on the page under this sheet (a menu picker drew
                // plain text with chevrons here, the one pop-up of the Model pages that looked like that).
                let slugs = (provider.isEmpty || catalog.provider(provider) == nil ? [provider] : []) + rows.map(\.slug)
                MacFormRow(label: "Provider") {
                    MacPopUp(label: "Provider", selection: $provider, options: slugs) { slug in
                        guard let row = catalog.provider(slug) else { return slug.isEmpty ? "Choose" : catalog.providerName(slug) }
                        return row.isReady ? row.name : "\(row.name) (Not Set Up)"
                    }
                }
                .accessibilityIdentifier("model-chooser.provider")
            } else {
            Picker("Provider", selection: $provider) {
                if provider.isEmpty || catalog.provider(provider) == nil {
                    Text(provider.isEmpty ? "Choose" : catalog.providerName(provider)).tag(provider)
                }
                ForEach(rows) { row in
                    Text(row.isReady ? row.name : "\(row.name) (Not Set Up)").tag(row.slug)
                }
            }
            .hqMenuPicker()
            .accessibilityIdentifier("model-chooser.provider")
            }
        } header: { HQSectionLabel { Text("Provider") } } footer: { HQSectionFooter {
            if let note { Text(note).accessibilityIdentifier("model-chooser.note") }
        } }
        // [provider-manager] Hidden models are left out, but the one in use stays, so the current value is never lost.
        let listed = catalog.provider(provider)?.models ?? []
        let sameProvider = provider.caseInsensitiveCompare(currentProvider) == .orderedSame
        let models = sameProvider && !currentModel.isEmpty && !listed.contains(currentModel) && catalog.provider(provider) != nil
            ? [currentModel] + listed : listed
        let shown = models.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) || catalog.modelName(provider, $0).localizedCaseInsensitiveContains(query) }
        if !models.isEmpty {
            Section {
                TextField("Search Models", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("model-chooser.search")
            }
            Section {
                ForEach(shown, id: \.self) { model in
                    let selected = isSelected(provider: provider, model: model)
                    Button {
                        Haptics.play(.selection)
                        pick(provider, model)
                    } label: {
                        HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center, spacing: DeviceWord.isMac ? MacForm.radioGap : nil) {   // [mac] Stress test 2026-10-28 #51 (round 6): the radio on the first line; [mac] round 7: the one radio gap
                            HQRadioMark(selected: selected)   // [mac] Stress test 2026-10-28 #51: a leading radio on the Mac
                            VStack(alignment: .leading, spacing: dp(2)) {
                                Text(catalog.modelName(provider, model)).foregroundStyle(Color.hqLabel)
                                if catalog.modelName(provider, model) != model {
                                    Text(model).font(Font.hqDetail).foregroundStyle(Color.hqDetail)
                                }
                            }
                            Spacer()
                            HQCheckMark(selected: selected)
                        }
                        .hqRowPadding(4)   // [mac] Stress test 2026-10-28 round 9: the list's one room on the Mac
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("model-option.\(model)")
                    .hqRadioRow()   // [mac] Stress test 2026-10-28 #51 (round 6)
                }
            } header: { HQSectionLabel { Text("Model") } } footer: { HQSectionFooter {
                // [macpass-settings r3] A search that matched nothing left the Model heading over nothing at all.
                if shown.isEmpty { Text("No model matches “\(query)”.") }
            } }
        }
        if !provider.isEmpty {
            Section {
                TextField("Model name", text: $custom)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { if !custom.trimmingCharacters(in: .whitespaces).isEmpty { pick(provider, custom.trimmingCharacters(in: .whitespaces)) } }
                    .accessibilityIdentifier("model-chooser.custom")
                // [macpass-settings r3] A push button, as Custom Provider's own Use This Model; dimmed, the row's words read
                // as a second empty text field under Model name.
                Button("Use This Model") {
                    pick(provider, custom.trimmingCharacters(in: .whitespaces))
                }
                .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                .hqMacPushButton(leading: true)
            } header: { HQSectionLabel {
                Text(models.isEmpty ? "Model" : "Another Model")
            } } footer: { HQSectionFooter {
                if let row = catalog.provider(provider), !row.isReady {
                    Text("\(row.name) isn’t set up on \(HostWord.phrase) yet. Add its key in Settings › Providers, or sign in to it there.")
                }
            } }
        }
    }
}

// MARK: - Main Model

struct MainModelView: View {
    let store: GatewayConfigStore
    let router: SettingsRouter
    @State private var catalog: ModelCatalogModel
    @State private var applying = false
    @State private var applyError: String?
    /// The change that failed, for Try Again (UX #201).
    @State private var lastAttempt: (() -> Void)?
    @State private var keyDraft = ""
    /// The model change's own failure card, apart from the store's (`SaveFailureSection.anchor`) on the same page.
    static let applyFailureAnchor = "settings.model-failure"

    init(store: GatewayConfigStore, router: SettingsRouter) {
        self.store = store
        self.router = router
        _catalog = State(initialValue: ModelCatalogModel(api: router.gatewaySettings?.settingsAPI))
    }

    var body: some View {
        List { Group {
            SettingsBotSection(router: router)
            if let applyError {
                SaveFailureSection(text: applyError, detail: nil, retry: lastAttempt.map { again in { self.applyError = nil; lastAttempt = nil; again() } },
                                   dismiss: { self.applyError = nil; lastAttempt = nil }, anchor: Self.applyFailureAnchor)
            }
            Section {
                let modelValue = catalog.loading && catalog.mainModel.isEmpty ? "Loading…"
                    : catalog.describe(provider: catalog.mainProvider, model: catalog.mainModel)
                if DeviceWord.isMac {
                    // [mac] Stress test 2026-10-28 #51 (review): a form row with a pop-up button that opens the chooser
                    // as a sheet, not a list row that pushes a page.
                    MacFormRow(label: "Model") { MacChooserButton(label: "Model", value: modelValue, action: openChooser) }
                        .accessibilityIdentifier("main-model.model")
                } else {
                    ValueRow(title: "Model", value: modelValue) {
                        openChooser()
                    }
                    .accessibilityIdentifier("main-model.model")
                }
                if applying {
                    HStack(spacing: dp(10)) { ProgressView(); Text("Switching…").foregroundStyle(Color.hqLabel2) }
                }
            } header: { HQSectionLabel {
                // Tester batch 3: whose model this is (it was "Default Model", which read as every bot's).
                Text(SettingsWords.mainModelHeader(defaultBot: defaultBot))
            } } footer: { HQSectionFooter {
                if let error = catalog.loadError {
                    Text(error).foregroundStyle(Color.hqRed)
                } else {
                    Text(SettingsWords.mainModelFooter(defaultBot: defaultBot, otherBots: otherBots))
                        .accessibilityIdentifier("main-model.footer")
                }
            } }
            if let row = catalog.provider(catalog.mainProvider), !row.isReady, row.authType == "api_key", let keyEnv = row.keyEnv {
                Section {
                    SecureField("API key", text: $keyDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("main-model.key")
                    Button("Save Key") { saveKey(keyEnv) }.disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: { HQSectionLabel {
                    Text("\(row.name) Key")
                } } footer: { HQSectionFooter {
                    Text("Saved on \(HostWord.phrase) as \(keyEnv). HQ never keeps it.")
                } }
            }
            if store.config != nil {
                Section {
                    if DeviceWord.isMac, let field = store.field("agent.reasoning_effort") {
                        // [mac] Stress test 2026-10-28 #51 (review): a pop-up in place, not a page for one choice.
                        MacConfigFieldRow(field: field, store: store, router: router, showsHelp: false)
                            .accessibilityIdentifier("main-model.reasoning")
                    } else {
                        NavigationChoiceRow(title: "Reasoning Effort",
                                            value: ConfigRenderer.optionLabel(key: "agent.reasoning_effort", ConfigCopy.reasoningEffort(store.value("agent.reasoning_effort")))) {
                            ConfigScreens.openField("agent.reasoning_effort", store: store, router: router)
                        }
                        .accessibilityIdentifier("main-model.reasoning")
                    }
                    SwitchRow(title: "Fast Mode", isOn: Binding(
                        get: { ConfigCopy.isFastTier(store.value("agent.service_tier")) },
                        set: { on in
                            Haptics.play(.selection)
                            store.set("agent.service_tier", .string(on ? "fast" : "normal"))
                        }))
                        .accessibilityIdentifier("main-model.fast")
                } header: { HQSectionLabel {
                    Text("Defaults")
                } } footer: { HQSectionFooter {
                    // [model-scope] Owner 2026-11-03: these are the default bot's too (`agent.*` in its config).
                    Text(SettingsWords.mainDefaultsFooter(defaultBot: defaultBot)).accessibilityIdentifier("main-model.defaults-footer")
                } }
            }
            ConfigFieldsContent(page: ConfigCatalog.page("model.main")!, store: store, router: router,
                                excluding: ["agent.reasoning_effort", "agent.service_tier", "model"], showsLoadState: true)
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        // Two cards can show at once (this page's own and the store's): each failure scrolls to its own card.
        .saveFailureFeedback(applyError, anchor: Self.applyFailureAnchor)
        .saveFailureFeedback(store.failure?.text)
        .task {
            await catalog.load()
            await store.load()
        }
        .refreshable {
            await catalog.load()
            await store.load(force: true)
        }
        .accessibilityIdentifier("main-model.list")
    }

    /// The gateway's own profile's bot (the default one), and whether there are others.
    private var defaultBot: String? { router.defaultBotName }
    private var otherBots: Bool { router.hasOtherBots }

    private func openChooser() {
        // [model-scope] Owner 2026-11-03: the chooser says whose model it changes, as the page's footer does.
        let view = ModelChooserView(catalog: catalog, title: "Model", currentProvider: catalog.mainProvider, currentModel: catalog.mainModel,
                                    note: SettingsWords.mainModelFooter(defaultBot: defaultBot, otherBots: otherBots)) { provider, model in
            router.closeChooser()
            apply(provider: provider, model: model, confirm: false)
        }
        router.openChooser("Model", view)   // [mac] Stress test 2026-10-28 #51: a sheet on the Mac
    }

    private func apply(provider: String, model: String, confirm: Bool) {
        guard !model.isEmpty else { return }
        if router.gatewaySettings?.isReadOnlyGateway == true {
            applyError = BotWriteError.readOnlyReason
            lastAttempt = nil
            return
        }
        guard let api = router.gatewaySettings?.settingsAPI else { return }
        applying = true
        applyError = nil
        let base = catalog.provider(provider)?.apiURL
        Task {
            defer { applying = false }
            do {
                try await api.setModel(scope: "main", provider: provider, model: model, baseURL: base, confirm: confirm)
                Haptics.play(.success)
                AppLog.note("settings", "main model changed")
                catalog.mainProvider = provider
                catalog.mainModel = model
                router.services.refreshBots()   // the default bot's Bot Info and Bot Profiles name the new model
                await catalog.load()
            } catch ModelSetError.confirm(let message) {
                TextPrompt.confirmPlain(title: "Use \(ModelNames.displayModelName(model, provider: provider))?", message: message, action: "Use It",
                                        from: router.presenter) {
                    apply(provider: provider, model: model, confirm: true)
                }
            } catch {
                AppLog.note("settings", "main model change failed: \(type(of: error))")
                applyError = SettingsErrorText.save(error)
                lastAttempt = { apply(provider: provider, model: model, confirm: confirm) }
            }
        }
    }

    private func saveKey(_ keyEnv: String) {
        guard let api = router.gatewaySettings?.settingsAPI else { return }
        let value = keyDraft.trimmingCharacters(in: .whitespaces)
        keyDraft = ""
        let start = ContinuousClock.now
        Task {
            do {
                try await api.setEnv(keyEnv, value: value, providerSetup: true)
                Haptics.play(.success)
                AppLog.trace("settings", "provider key \(keyEnv) saved in \(AppLog.ms(since: start)) ms")
                await catalog.load()
            } catch {
                AppLog.note("settings", "provider key \(keyEnv) save failed after \(AppLog.ms(since: start)) ms: \(type(of: error))")
                applyError = SettingsErrorText.save(error)
                lastAttempt = { keyDraft = value; saveKey(keyEnv) }
            }
        }
    }
}

/// A value row used for a picker that opens its own page.
struct NavigationChoiceRow: View {
    var title: String
    var value: String
    var action: () -> Void
    var body: some View { ValueRow(title: title, value: value, action: action) }
}

extension TextPrompt {
    /// A plain (not destructive) confirmation.
    @MainActor static func confirmPlain(title: String, message: String?, action: String, from presenter: UIViewController?,
                                        done: @escaping () -> Void) {
        guard let host = FailureAlert.topmost(presenter) else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let go = UIAlertAction(title: action, style: .default) { _ in done() }
        alert.addAction(go)
        alert.preferredAction = go
        host.present(alert, animated: true)
    }
}

// MARK: - A bot's own Default Model

/// A bot's own default model (tester batch 3): Bot Info's Brain row and More › Bot Profiles' page open the chooser on
/// that bot's catalog (`/api/model/options?profile=`), and a pick is saved for that bot alone (`BotEditing.setDefaultModel`,
/// `POST /api/model/set?profile=`), asking first when the gateway says the model costs more. Failures say why, with Try
/// Again; the row says "Switching…" while the gateway answers.
@MainActor @Observable
final class BotDefaultModel {
    /// The bot whose model is being saved.
    private(set) var switching: String?
    /// After a save went through (a page that shows more of the bot reads it again).
    @ObservationIgnored var onSaved: (() -> Void)?
    @ObservationIgnored let services: any AppServices

    init(services: any AppServices) { self.services = services }

    private var editing: (any BotEditing)? { (services as? SettingsServices)?.botEditing }
    private var api: GatewaySettingsAPI? { (services as? GatewaySettingsServices)?.settingsAPI }

    /// The row can open (signed in, with the bot editor).
    var available: Bool { editing != nil && api != nil }

    /// The row's value: the model's name, "Switching…" while one is saved.
    func value(_ bot: Bot) -> String {
        if switching == bot.id { return "Switching…" }
        return editing?.modelInfo(bot).model ?? (DeviceWord.isMac ? ConfigUnits.none : "Not Set")   // [mac] Stress test 2026-10-28 #101
    }

    /// Pushes the chooser for `bot` on `navigation`; a pick goes back to the page it came from and is saved.
    func open(_ bot: Bot, on navigation: UINavigationController?) {
        guard let navigation, let api, let editing else { return }
        Haptics.play(.selection)
        let catalog = ModelCatalogModel(api: GatewaySettingsAPI(client: api.client, profile: bot.id))
        let current = editing.defaultModel(bot)
        let chooser = ModelChooserView(catalog: catalog, title: "Default Model", currentProvider: current.provider ?? "",
                                       currentModel: current.model ?? "",
                                       note: SettingsWords.botModelScope(bot: bot.name, isDefault: BotModelPages.isDefault(bot.id))) {   // [model-scope]
            [weak self, weak navigation] provider, model in
            navigation?.popViewController(animated: true)
            self?.save(bot, provider: provider, model: model, baseURL: catalog.provider(provider)?.apiURL, confirm: false, from: navigation)
        }
        navigation.pushViewController(SettingsPageController(title: "Default Model", chooser.hqMacFormSide(in: navigation)), animated: true)
    }

    func save(_ bot: Bot, provider: String, model: String, baseURL: String?, confirm: Bool, from navigation: UINavigationController?) {
        guard let editing, !model.isEmpty, switching == nil else { return }
        switching = bot.id
        Task { [weak self] in
            do {
                try await editing.setDefaultModel(bot, provider: provider, model: model, baseURL: baseURL, confirm: confirm)
                self?.switching = nil
                Haptics.play(.success)
                AppLog.note("settings", "bot model changed")
                self?.onSaved?()
            } catch ModelSetError.confirm(let message) {
                self?.switching = nil
                TextPrompt.confirmPlain(title: "Use \(ModelNames.displayModelName(model, provider: provider))?", message: message, action: "Use It",
                                        from: navigation?.topViewController) { [weak self] in
                    self?.save(bot, provider: provider, model: model, baseURL: baseURL, confirm: true, from: navigation)
                }
            } catch {
                self?.switching = nil
                AppLog.note("settings", "bot model change failed: \(type(of: error))")
                FailureAlert.present(error, fallbackTitle: SettingsWords.botModelFailureTitle(bot.name), from: navigation?.topViewController) {
                    [weak self] in self?.save(bot, provider: provider, model: model, baseURL: baseURL, confirm: confirm, from: navigation)
                }
            }
        }
    }
}

// MARK: - A bot's own Fallback and Auxiliary Models

/// Tester 2026-10-30: "I can't change some important settings for individual profiles other than default from anywhere
/// in the app, like auxiliary model selection and fallback models selection." Bot Info › Brain and More › Bot Profiles
/// open Settings' Fallback Models and Auxiliary Models pages on that bot's own config (`/api/config?profile=`,
/// `/api/model/auxiliary?profile=`, `POST /api/model/set?profile=`), pushed on their own stack. The default bot's are
/// Settings' own (the shared store, so a change shows on both).
@MainActor enum BotModelPages {
    nonisolated static func isDefault(_ profile: String) -> Bool { profile.isEmpty || profile == "default" }

    /// The pages can open (signed in).
    static func available(_ services: any AppServices) -> Bool {
        (services as? GatewaySettingsServices)?.settingsAPI != nil
    }

    static func openFallbacks(_ bot: Bot, services: any AppServices, on navigation: UINavigationController?) {
        guard let navigation, let settings = services as? GatewaySettingsServices, let api = settings.settingsAPI else { return }
        let own = isDefault(bot.id)
        guard let store = own ? settings.configStore
                : GatewayConfigStore(api: GatewaySettingsAPI(client: api.client, profile: bot.id), readOnly: settings.isReadOnlyGateway)
        else { return }
        Haptics.play(.selection)
        let router = SettingsRouter(services: services, navigation: navigation)
        let page = SettingsPageController(title: "Fallback Models", FallbackModelsView(store: store, router: router, botName: own ? nil : bot.name)
                                                                 .hqMacFormSide(in: navigation))
        page.onDisappear = { store.flush() }
        router.push(page)
    }

    static func openAuxiliary(_ bot: Bot, services: any AppServices, on navigation: UINavigationController?) {
        guard let navigation, available(services) else { return }
        Haptics.play(.selection)
        let own = isDefault(bot.id)
        let router = SettingsRouter(services: services, navigation: navigation)
        router.push("Auxiliary Models", AuxiliaryModelsView(router: router, profile: own ? nil : bot.id, botName: own ? nil : bot.name)
                                            .hqMacFormSide(in: navigation))
    }
}

// MARK: - Whose models ([model-scope])

extension SettingsRouter {
    /// [model-scope] Settings' own model pages are the gateway's default profile's: its bot's name, and whether the
    /// roster has others (each with its own models in Bot Info › Brain).
    var defaultBotName: String? { services.bots.first { $0.id == (botSettingsOverride?.profile ?? "default") }?.name }
    var hasOtherBots: Bool { botSettingsOverride == nil && ((services as? SettingsServices)?.rosterCount ?? 0) > 1 }

    /// A model chooser's scope line: `bot`'s own page (opened from its Bot Info), else Settings' own (the default bot's).
    func modelScope(bot: String?) -> String {
        bot.map { SettingsWords.appliesOnly(to: $0) } ?? SettingsWords.defaultScope(defaultBot: defaultBotName, otherBots: hasOtherBots)
    }
}

// MARK: - Fallback Models

struct FallbackModelsView: View {
    let store: GatewayConfigStore
    let router: SettingsRouter
    /// A bot's own list (`store` reads its `?profile=`): the footer says whose they are. Nil: the default profile's.
    var botName: String? = nil
    @State private var catalog: ModelCatalogModel
    /// [mac] The row picked for − (Stress test 2026-10-28 #51).
    @State private var selected: Int?

    init(store: GatewayConfigStore, router: SettingsRouter, botName: String? = nil) {
        self.store = store
        self.router = router
        self.botName = botName
        _catalog = State(initialValue: ModelCatalogModel(api: store.api))   // the store's own profile's providers
    }

    private var list: [FallbackModel] { FallbackModel.list(store.value("fallback_providers")) }

    private func add() {
        let view = ModelChooserView(catalog: catalog, title: "Add Fallback", currentProvider: "", currentModel: "",
                                    note: router.modelScope(bot: botName)) { provider, model in   // [model-scope]
            router.closeChooser()
            var next = list
            next.append(FallbackModel(provider: provider, model: model))
            store.set("fallback_providers", FallbackModel.value(next))
        }
        router.openChooser("Add Fallback", view)   // [mac] a sheet with Cancel, as every other model choice (Mac polish #40)
    }

    private func remove(_ index: Int) {
        var next = list
        guard next.indices.contains(index) else { return }
        next.remove(at: index)
        store.set("fallback_providers", FallbackModel.value(next))
        selected = next.isEmpty ? nil : min(index, next.count - 1)
    }

    private func move(_ index: Int, by step: Int) {
        var next = list
        let to = index + step
        guard next.indices.contains(index), next.indices.contains(to) else { return }
        next.swapAt(index, to)
        store.set("fallback_providers", FallbackModel.value(next))
        selected = to
    }

    var body: some View {
        List { Group {
            SettingsBotSection(router: router)
            ConfigFailureSection(store: store)
            if store.config == nil {
                LoadingSection()
            } else {
                Section {
                    ForEach(Array(list.enumerated()), id: \.offset) { index, entry in
                        // [mac] Mac polish #93: the number on the model's line, not halfway down to the provider's.
                        HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center) {
                            Text("\(index + 1).").foregroundStyle(Color.hqLabel2).monospacedDigit()
                            VStack(alignment: .leading, spacing: dp(2)) {
                                Text(catalog.modelName(entry.provider, entry.model)).foregroundStyle(Color.hqLabel)
                                Text(catalog.providerName(entry.provider)).font(Font.hqDetail).foregroundStyle(Color.hqDetail)
                            }
                        }
                        .hqRowPadding(4)   // [mac] Stress test 2026-10-28 round 9: the list's one room on the Mac
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("fallback-row-\(index)")
                        // [mac] Stress test 2026-10-28 #51: a click picks the row for −, as in a Mac table; its menu
                        // moves it (no iOS edit mode with ⊖ and ≡).
                        .listRowBackground(DeviceWord.isMac && selected == index ? Color.hqTint.opacity(0.18) : nil)
                        .onTapGesture { if DeviceWord.isMac { selected = index } }
                        .contextMenu {
                            if DeviceWord.isMac {
                                Button("Move Up", systemImage: "arrow.up") { move(index, by: -1) }.disabled(index == 0)
                                Button("Move Down", systemImage: "arrow.down") { move(index, by: 1) }.disabled(index == list.count - 1)
                                Button("Remove", systemImage: "minus.circle", role: .destructive) { remove(index) }
                            }
                        }
                    }
                    .onDelete { offsets in
                        Haptics.play(.selection)   // as a word fix's removal
                        var next = list
                        next.remove(atOffsets: offsets)
                        store.set("fallback_providers", FallbackModel.value(next))
                    }
                    .onMove { from, to in
                        Haptics.play(.selection)   // as Tab Order's drag
                        var next = list
                        next.move(fromOffsets: from, toOffset: to)
                        store.set("fallback_providers", FallbackModel.value(next))
                    }
                    if DeviceWord.isMac {
                        // [mac] Stress test 2026-10-28 #51: + and − under the list, as a Mac table has.
                        // [mac] Stress test 2026-10-28 round 7: the Mac's list-editor pair (one bordered box, two
                        // square cells), not iOS's tinted and grey capsules.
                        HStack(spacing: 0) {
                            MacAddRemoveButtons(addLabel: "Add Fallback Model", removeLabel: "Remove Fallback Model",
                                                addHelp: "Add Fallback Model…", removeHelp: "Remove the Selected Fallback",
                                                canRemove: selected != nil && !list.isEmpty, add: add,
                                                remove: { if let selected { remove(selected) } },
                                                addIdentifier: "fallback.add", removeIdentifier: "fallback.remove")
                            Spacer(minLength: 0)
                        }
                    } else {
                    Button(action: add) {
                        Label("Add Fallback Model…", systemImage: "plus")
                    }
                    .accessibilityIdentifier("fallback.add")
                    }
                } footer: { HQSectionFooter {
                    Text(SettingsWords.botScoped(list.isEmpty ? "No fallback models. If the default model fails, the chat shows the error."
                         : DeviceWord.isMac ? "Tried in order when the default model fails. \(DeviceWord.hold) one to reorder."   // Mac polish #135: never "Control-" alone
                         : "Tried in order when the default model fails.",
                                                 bot: botName, defaultBot: router.defaultBotName, otherBots: router.hasOtherBots))   // [model-scope]
                        .accessibilityIdentifier("fallbacks.footer")
                } }
            }
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        .saveFailureFeedback(store.failure?.text)
        // [mac] Always in Edit mode with a fallback listed: a lone one had only a swipe to remove it, which a mouse can't do.
        .environment(\.editMode, .constant(list.isEmpty || DeviceWord.isMac ? .inactive : .active))
        .task {
            await store.load()
            await catalog.load()
        }
        .accessibilityIdentifier("fallbacks.list")
    }
}

// MARK: - Auxiliary Models

@MainActor @Observable
final class AuxiliaryModel {
    var tasks: [AuxiliaryAssignment] = []
    var loaded = false
    var error: String?
    var busy: String?
    @ObservationIgnored let api: GatewaySettingsAPI?
    @ObservationIgnored let readOnly: Bool

    init(api: GatewaySettingsAPI?, readOnly: Bool) {
        self.api = api
        self.readOnly = readOnly
    }

    func load() async {
        guard let api else { return }
        do {
            tasks = try await api.auxiliary()
            loaded = true
            error = nil
        } catch {
            AppLog.note("settings", "auxiliary models load failed: \(type(of: error))")
            self.error = SettingsErrorText.load(error)
        }
    }

    func set(_ task: String, provider: String, model: String, baseURL: String?) async -> String? {
        guard !readOnly else { return BotWriteError.readOnlyReason }
        guard let api else { return nil }
        busy = task
        defer { busy = nil }
        let start = ContinuousClock.now
        do {
            try await api.setModel(scope: "auxiliary", provider: provider, model: model, task: task, baseURL: baseURL)
            AppLog.trace("settings", "auxiliary model \(task) set in \(AppLog.ms(since: start)) ms")
            await load()
            return nil
        } catch {
            AppLog.note("settings", "auxiliary model \(task) set failed after \(AppLog.ms(since: start)) ms: \(type(of: error))")
            return SettingsErrorText.save(error)
        }
    }
}

struct AuxiliaryModelsView: View {
    let router: SettingsRouter
    /// A bot's own helper models (`?profile=`): the footer says whose they are. Nil: the default profile's.
    var botName: String? = nil
    @State private var model: AuxiliaryModel
    @State private var catalog: ModelCatalogModel
    @State private var failure: String?
    /// The assignment that failed, for Try Again (UX #201).
    @State private var lastAttempt: (() -> Void)?

    /// `profile`: a bot's own (its assignments, its catalog, its Main Model for "Use Main Model"); nil, the default's.
    init(router: SettingsRouter, profile: String? = nil, botName: String? = nil) {
        self.router = router
        self.botName = botName
        let shared = router.gatewaySettings?.settingsAPI
        let api = profile.flatMap { profile in shared.map { GatewaySettingsAPI(client: $0.client, profile: profile) } } ?? shared
        _model = State(initialValue: AuxiliaryModel(api: api, readOnly: router.gatewaySettings?.isReadOnlyGateway ?? false))
        _catalog = State(initialValue: ModelCatalogModel(api: api))
    }

    var body: some View {
        List { Group {
            SettingsBotSection(router: router)
            if let failure {
                SaveFailureSection(text: failure, detail: nil, retry: lastAttempt.map { again in { self.failure = nil; lastAttempt = nil; again() } },
                                   dismiss: { self.failure = nil; lastAttempt = nil })
            }
            if let error = model.error, !model.loaded {
                LoadFailureSection(title: "Couldn’t Load Auxiliary Models", text: error) { Task { await model.load() } }
            } else if !model.loaded {
                LoadingSection()
            } else {
                Section {
                    ForEach(model.tasks) { task in
                        ChooserRow(title: AuxiliaryAssignment.title(task.task),   // [mac] #51: a pop-up button on the Mac
                                   value: model.busy == task.task ? "Saving…" : task.followsMain ? "Main Model"
                                    : catalog.describe(provider: task.provider, model: task.model)) {
                            choose(task)
                        }
                        .accessibilityIdentifier("aux-task.\(task.task)")
                    }
                } footer: { HQSectionFooter {
                    Text(SettingsWords.botScoped("Helper jobs (reading images, summarizing long chats, naming chats…) can use a cheaper or faster model than your main one.",
                                                 bot: botName, defaultBot: router.defaultBotName, otherBots: router.hasOtherBots))   // [model-scope]
                        .accessibilityIdentifier("aux.footer")
                } }
            }
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        .saveFailureFeedback(failure)
        .task {
            await model.load()
            await catalog.load()
        }
        .accessibilityIdentifier("aux.list")
    }

    private func choose(_ task: AuxiliaryAssignment) {
        let view = AuxiliaryTaskView(task: task, catalog: catalog, note: router.modelScope(bot: botName)) { provider, model in   // [model-scope]
            router.closeChooser()
            assign(task.task, provider: provider, model: model)
        }
        router.openChooser(AuxiliaryAssignment.title(task.task), view)   // [mac] Stress test 2026-10-28 #51: a sheet on the Mac
    }

    private func assign(_ task: String, provider: String, model: String) {
        Task {
            if let error = await self.model.set(task, provider: provider, model: model, baseURL: catalog.provider(provider)?.apiURL) {
                failure = error
                lastAttempt = { assign(task, provider: provider, model: model) }
            } else {
                Haptics.play(.success)
            }
        }
    }
}

struct AuxiliaryTaskView: View {
    let task: AuxiliaryAssignment
    let catalog: ModelCatalogModel
    /// [model-scope] Whose helper model this is, under the chooser's provider.
    var note: String? = nil
    let pick: (_ provider: String, _ model: String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            List { Group {
                Section {
                    Button {
                        pick(catalog.mainProvider, catalog.mainModel)
                    } label: {
                        HQOptionRowLabel(title: "Use Main Model", selected: task.followsMain)   // [mac] Stress test 2026-10-28 #51: a leading radio on the Mac
                    }
                    .disabled(catalog.mainModel.isEmpty)
                    .accessibilityIdentifier("aux.use-main")
                }
            }.hqMacSettingsRowInsets() }
            .settingsList().hqMacSettingsRows()
            .frame(maxHeight: dp(150))
            ModelChooserView(catalog: catalog, title: "Model", currentProvider: task.followsMain ? "" : task.provider,
                             currentModel: task.followsMain ? "" : task.model, note: note, pick: pick)
        }
        .background(Color.hqGroupedPage)
    }
}

// MARK: - Mixture of Agents

// [moa-setup] Owner 2026-11-21: "The mixture of agents setup page needs all kinds of work. It's basically not usable."
// One page, reached from Settings › Model and from Settings › Providers › Mixture of Agents (which opened the page every
// provider gets: a typed model ID, a Default Model, nothing that sets it up). What it is for (`MixtureRecord`):
//   - Show in Model Menus. Mixture of Agents is a provider a chat picks, its presets the models; nothing here makes
//     Hermes "use" it otherwise. The switch is the app's own, the one its Providers row has (`ProviderPrefs.isOff`).
//     Turning it on also saves the presets to Hermes with one enabled when Hermes isn't listing it yet. (It was a
//     switch on the preset's `enabled` under words saying several models then answer each turn, which it never did.)
//   - Presets: pick one to set up, New Preset… (a copy of the one shown), Make Default (the one `/moa` uses) and
//     Delete Preset. There was no way to add one, and one preset showed no Preset row at all.
//   - A preset keeps at least one reference model: Hermes refuses a preset with none, so removing the last one used to
//     leave a page that looked changed and had saved nothing.

@MainActor @Observable
final class MixtureModel {
    var record: JSONValue?
    var error: String?
    var saveError: String?
    /// The record that failed to save, for Try Again (UX #201); nil when there's nothing to send again.
    var unsaved: JSONValue?
    var saving = false
    /// [moa-setup] Turned on, with the save that makes Hermes list it still on its way: the switch stands on meanwhile.
    var showPending = false
    /// [moa-setup] The app's own names and switches: Mixture of Agents turned off under Providers is off here too.
    var prefs: ProviderPrefs
    @ObservationIgnored let api: GatewaySettingsAPI?
    @ObservationIgnored let readOnly: Bool
    @ObservationIgnored let account: String?
    /// [moa-setup] After a save Hermes took: the page reads the model catalog again (its row there follows the presets).
    @ObservationIgnored var saved: (() -> Void)?
    @ObservationIgnored private var prefsWatch: NSObjectProtocol?

    init(api: GatewaySettingsAPI?, readOnly: Bool, account: String? = nil) {
        self.api = api
        self.readOnly = readOnly
        self.account = account
        prefs = Self.store(account)?.prefs ?? ProviderPrefs.active
        prefsWatch = NotificationCenter.default.addObserver(forName: ProviderPrefsStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPrefs() }
        }
    }

    isolated deinit { if let prefsWatch { NotificationCenter.default.removeObserver(prefsWatch) } }

    private static func store(_ account: String?) -> ProviderPrefsStore? {
        if let current = ProviderPrefsStore.current { return current }
        return account.map { ProviderPrefsStore.of(accountId: $0) }
    }

    private func reloadPrefs() { prefs = Self.store(account)?.prefs ?? ProviderPrefs.active }

    var presetNames: [String] { record.map(MixtureRecord.presetNames) ?? [] }
    var defaultPreset: String { record.map(MixtureRecord.defaultPreset) ?? "" }

    func preset(_ name: String) -> JSONValue? { record?["presets"]?[name] }

    func load() async {
        guard let api else { return }
        do {
            record = try await api.moa()
            error = nil
            tidyPrefs()
        } catch {
            AppLog.note("settings", "mixture of agents load failed: \(type(of: error))")
            self.error = SettingsErrorText.load(error)
        }
    }

    /// Every slot of every preset has a provider and a model: the only state the gateway accepts (`moaConfigComplete`).
    static func complete(_ record: JSONValue) -> Bool { MixtureRecord.complete(record) }

    /// [moa-setup] A preset hidden, or a "model" typed in, on the provider page this row used to open: no page shows
    /// either now, so opening this one undoes them (`MixtureRecord.tidied`).
    private func tidyPrefs() {
        guard let record, let store = Self.store(account),
              let tidy = MixtureRecord.tidied(store.prefs, presets: MixtureRecord.presetNames(record)) else { return }
        store.update { $0 = tidy }
        prefs = store.prefs
        if let account { ModelCatalogCache.shared.markStale(account: account) }
        AppLog.note("settings", "mixture of agents: the provider page's hidden presets and typed models undone")
    }

    // MARK: [moa-setup] In the model menus, or not

    /// In the app's model menus: not turned off here or under Providers, and listed by Hermes. `listed`: whether the
    /// model catalog has it (nil before the catalog has loaded: the presets' own `enabled` stands in).
    func isShown(listed: Bool?) -> Bool {
        guard let record, !prefs.isOff(MixtureRecord.provider) else { return false }
        return showPending || (listed ?? MixtureRecord.anyEnabled(record))
    }

    /// Off takes it out of the app's model menus and changes nothing on Hermes (as a provider's switch does). On puts
    /// it back and, when Hermes isn't listing it, saves the presets with one enabled so it does.
    func setShown(_ on: Bool, listed: Bool?) {
        if let store = Self.store(account) {
            store.update { $0.setOff(!on, provider: MixtureRecord.provider) }
            prefs = store.prefs
        }
        if let account { ModelCatalogCache.shared.markStale(account: account) }
        AppLog.note("settings", "mixture of agents turned \(on ? "on" : "off")")
        guard on, let record else { return }
        if let enabled = MixtureRecord.enabling(record) {
            self.record = enabled
            showPending = !readOnly
            save()
        } else if listed == false {
            showPending = !readOnly
            save()   // the presets are Hermes' defaults, never saved: saving them is what lists it
        }
    }

    // MARK: Changes

    /// Changes one preset, mirrors the default preset onto the top level (as the gateway serves it), and saves the whole
    /// record (`PUT /api/model/moa`) once it is complete.
    func edit(_ name: String, _ change: (inout [String: JSONValue]) -> Void) {
        guard let record, var preset = MixtureRecord.presets(record)[name]?.object else { return }
        change(&preset)
        self.record = MixtureRecord.replacing(name, with: .object(preset), in: record)
        save()
    }

    /// [moa-setup] The preset `/moa` uses.
    func setDefault(_ name: String) {
        guard let record, let next = MixtureRecord.settingDefault(name, in: record) else { return }
        self.record = next
        save()
    }

    /// [moa-setup] A new preset with the models of the one shown. Its name as kept, or nil when it couldn't be added.
    func addPreset(_ typed: String, copying source: String) -> String? {
        guard let record, let added = MixtureRecord.adding(typed, copying: source, to: record) else { return nil }
        self.record = added.record
        AppLog.note("settings", "mixture of agents preset added (\(MixtureRecord.presetNames(added.record).count) now)")
        save()
        return added.name
    }

    /// [moa-setup] Deletes a preset (never the last one).
    func deletePreset(_ name: String) {
        guard let record, let next = MixtureRecord.deleting(name, from: record) else { return }
        self.record = next
        AppLog.note("settings", "mixture of agents preset deleted (\(MixtureRecord.presetNames(next).count) left)")
        save(gone: name)
    }

    /// `gone`: a preset this save deletes. A Hermes from before presets could be deleted answers with it still there.
    private func save(gone: String? = nil) {
        guard let record, Self.complete(record), let api else { return }
        if readOnly { saveError = BotWriteError.readOnlyReason; unsaved = nil; return }
        saving = true
        let start = ContinuousClock.now
        Task {
            defer { saving = false }
            do {
                let answer = try await api.saveMoa(record)
                if answer["presets"] != nil { self.record = answer }
                saveError = nil
                unsaved = nil
                if let gone, answer["presets"]?[gone] != nil {
                    saveError = "Hermes on \(HostWord.phrase) kept that preset. Update Hermes there, then delete it again."
                }
                AppLog.trace("settings", "mixture of agents saved in \(AppLog.ms(since: start)) ms")
                if let account { ModelCatalogCache.shared.markStale(account: account) }
                saved?()
            } catch {
                AppLog.note("settings", "mixture of agents save failed after \(AppLog.ms(since: start)) ms: \(type(of: error))")
                saveError = SettingsErrorText.save(error)
                unsaved = record
                showPending = false
                await load()
            }
        }
    }

    /// Try Again: the record that failed, sent again.
    func retry() {
        guard let unsaved else { return }
        saveError = nil
        self.unsaved = nil
        record = unsaved
        save()
    }
}

struct MixtureOfAgentsView: View {
    let router: SettingsRouter
    @State private var model: MixtureModel
    @State private var catalog: ModelCatalogModel
    @State private var selected = ""
    /// [mac] The reference model picked for − (Mac polish #40, as Fallback Models' rows).
    @State private var pickedModel: Int?

    init(router: SettingsRouter) {
        self.router = router
        let api = router.gatewaySettings?.settingsAPI
        _model = State(initialValue: MixtureModel(api: api, readOnly: router.gatewaySettings?.isReadOnlyGateway ?? false,
                                                  account: router.services.account?.id))
        _catalog = State(initialValue: ModelCatalogModel(api: api))
    }

    /// [moa-setup] Whether Hermes lists Mixture of Agents in its model catalog; nil until the catalog has loaded.
    private var listed: Bool? {
        catalog.loaded ? catalog.raw.contains { ProviderPrefs.providerKey($0.slug) == MixtureRecord.provider } : nil
    }

    var body: some View {
        List { Group {
            SettingsBotSection(router: router)
            if let error = model.saveError {
                SaveFailureSection(text: error, detail: nil, retry: model.unsaved == nil ? nil : { model.retry() },
                                   dismiss: { model.saveError = nil; model.unsaved = nil })
            }
            if let error = model.error, model.record == nil {
                LoadFailureSection(title: "Couldn’t Load Mixture of Agents", text: error) { Task { await model.load() } }
            } else if model.record == nil || !(catalog.loaded || catalog.loadError != nil) {
                // [moa-setup] The switch reads the model catalog too: nothing shows until both have come, so it never
                // stands one way and then flips.
                LoadingSection()
            } else {
                let name = model.presetNames.contains(selected) ? selected : model.defaultPreset
                // Stress test 2026-10-28 #83 (both): the switch comes first and the rows it governs (the preset, the
                // models, Add Model, Aggregator) are dimmed while it is off, as a provider's models wait while it is off.
                let on = model.isShown(listed: listed)
                // Stress test 2026-10-28 #83, round 2 (both): `.disabled` alone left Model 1/2 and Aggregator at full
                // strength, because `ValueRow` paints its title and value in fixed colours that ignore the disabled
                // state (only Add Model…, a plain Label, dimmed). The rows the switch governs are now faded as well.
                // [mac] Stress test 2026-10-28 round 7: on the Mac the rows dim themselves while disabled (labels and
                // pop-ups in the secondary label colour, about 3:1 or better); 45 % opacity left them at about 1.5:1.
                let dim: Double = on || DeviceWord.isMac ? 1 : 0.45
                if let preset = model.preset(name) {
                    Section {
                        SwitchRow(title: "Show in Model Menus", isOn: Binding(
                            get: { on },
                            set: { model.setShown($0, listed: listed) }), disabled: model.readOnly)
                            .accessibilityIdentifier("moa.enabled")
                    } footer: { HQSectionFooter {
                        // [model-scope] Owner 2026-11-03: the default profile's presets (`/api/model/moa`); no other bot has this page.
                        Text(SettingsWords.moaFooter(defaultBot: router.defaultBotName, on: on))
                            .accessibilityIdentifier("moa.footer")
                    } }
                    presetSection(name, on: on, dim: dim)
                    referenceSection(name, preset, on: on, dim: dim)
                    Section {
                        let slot = preset["aggregator"]
                        ChooserRow(title: "Aggregator", value: catalog.describe(provider: slot?["provider"]?.string ?? "", model: slot?["model"]?.string ?? "")) {
                            chooseSlot(name, title: "Aggregator", slot: slot) { provider, picked in
                                model.edit(name) { preset in
                                    let current = preset["aggregator"] ?? .object([:])
                                    preset["aggregator"] = ConfigPath.set(ConfigPath.set(current, "provider", .string(provider)), "model", .string(picked))
                                }
                            }
                        }
                        .opacity(dim)
                        .accessibilityIdentifier("moa.aggregator")
                    } footer: { HQSectionFooter {
                        // [moa-setup] What the two kinds of model do, and how often the references are asked (the
                        // preset's `fanout`): the page named them and said nothing of either.
                        Text(model.saving ? "Saving…" : MixtureRecord.adviceLine(preset))
                            .accessibilityIdentifier("moa.advice")
                    } }
                    .disabled(!on)
                }
            }
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        .saveFailureFeedback(model.saveError)
        .task {
            model.saved = { [catalog, weak model] in
                Task {
                    await catalog.load()
                    model?.showPending = false
                }
            }
            async let record: Void = model.load()
            async let models: Void = catalog.load()
            _ = await (record, models)
        }
        .accessibilityIdentifier("moa.list")
    }

    // MARK: [moa-setup] Presets

    /// The preset being set up, and what can be done with presets: a new one, the one `/moa` uses, delete.
    @ViewBuilder private func presetSection(_ name: String, on: Bool, dim: Double) -> some View {
        let several = model.presetNames.count > 1
        let isDefault = name == model.defaultPreset
        Section {
            presetPicker(name)
                .accessibilityIdentifier("moa.preset")
                .opacity(dim)
            if DeviceWord.isMac {
                // [mac] One row of push buttons under the pop-up, as a Mac form groups a list's actions.
                HStack(spacing: dp(8)) {
                    Button("New Preset…") { newPreset(copying: name) }
                        .buttonStyle(MacPushButtonStyle(kind: .plain))
                        .accessibilityIdentifier("moa.preset-new")
                    if !isDefault {
                        Button("Make Default") { makeDefault(name) }
                            .buttonStyle(MacPushButtonStyle(kind: .plain))
                            .accessibilityIdentifier("moa.preset-default")
                    }
                    if several {
                        Button("Delete Preset…", role: .destructive) { askDelete(name) }
                            .buttonStyle(MacPushButtonStyle(kind: .destructive))
                            .accessibilityIdentifier("moa.preset-delete")
                    }
                    Spacer(minLength: 0)
                }
            } else {
                Button { newPreset(copying: name) } label: {
                    Label {
                        Text("New Preset…")
                    } icon: {
                        Image(systemName: "plus").foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.hqLabel3))
                    }
                }
                .opacity(dim)   // its words stayed full-strength beside the faded rows while the page is off
                .accessibilityIdentifier("moa.preset-new")
                if !isDefault {
                    Button("Make Default") { makeDefault(name) }
                        .accessibilityIdentifier("moa.preset-default")
                }
                if several {
                    Button("Delete Preset", role: .destructive) { askDelete(name) }
                        .accessibilityIdentifier("moa.preset-delete")
                }
            }
        } footer: {
            // Which preset `/moa` sends a message through: only worth a line once there is more than one.
            if several {
                HQSectionFooter {
                    Text(isDefault ? "/moa uses this preset." : "/moa uses \(ConfigText.pretty(model.defaultPreset)).")
                        .accessibilityIdentifier("moa.preset-footer")
                }
            }
        }
        .disabled(!on)
    }

    /// [mac] Stress test 2026-10-28 round 6: on the Mac the Preset is a form row, its pop-up in the control column under
    /// Model 1/2 and Aggregator's (a menu picker trailed the row, and dimmed its "Balanced" was nearly invisible in the
    /// Desktop Look dark). Elsewhere the menu picker as before.
    @ViewBuilder private func presetPicker(_ name: String) -> some View {
        let selection = Binding(get: { name }, set: { selected = $0; pickedModel = nil })   // [mac] − forgets the other preset's row
        if DeviceWord.isMac {
            MacFormRow(label: "Preset") {
                MacPopUp(label: "Preset", selection: selection, options: model.presetNames) { ConfigText.pretty($0) }
            }
        } else {
            Picker("Preset", selection: selection) {
                ForEach(model.presetNames, id: \.self) { Text(ConfigText.pretty($0)).tag($0) }
            }
            .hqMenuPicker()
        }
    }

    private func newPreset(copying name: String) {
        guard let record = model.record else { return }
        TextPrompt.present(title: "New Preset", message: "It starts with \(ConfigText.pretty(name))’s models.", placeholder: "Name",
                           action: "Add", maxLength: 40, identifier: "moa.preset-name", autocorrection: .no,
                           problem: { MixtureRecord.nameProblem($0, in: record) }, from: router.presenter) { typed in
            guard let added = model.addPreset(typed, copying: name) else { return }
            selected = added
            pickedModel = nil
            Haptics.play(.success)
        }
    }

    private func makeDefault(_ name: String) {
        Haptics.play(.selection)
        model.setDefault(name)
    }

    private func askDelete(_ name: String) {
        TextPrompt.confirm(title: "Delete \(ConfigText.pretty(name))?", message: "A chat set to this preset will need another model.",
                           action: "Delete", from: router.presenter) {
            model.deletePreset(name)
            selected = ""
            pickedModel = nil
            Haptics.play(.success)
        }
    }

    // MARK: Reference models

    @ViewBuilder private func referenceSection(_ name: String, _ preset: JSONValue, on: Bool, dim: Double) -> some View {
        let refs = preset["reference_models"]?.array ?? []
        // [moa-setup] The last one stays: Hermes refuses a preset with no reference model.
        let canRemove = MixtureRecord.canRemoveReference(preset)
        Section {
            ForEach(Array(refs.enumerated()), id: \.offset) { index, slot in
                // A reference switched off in the Hermes desktop app (its own `enabled`) says so.
                let off = slot["enabled"]?.bool == false ? " · Off" : ""
                ChooserRow(title: "Model \(index + 1)",   // [mac] #51: a pop-up button on the Mac
                           value: catalog.describe(provider: slot["provider"]?.string ?? "", model: slot["model"]?.string ?? "") + off) {
                    chooseSlot(name, title: "Model \(index + 1)", slot: slot) { provider, picked in
                        model.edit(name) { preset in
                            var list = preset["reference_models"]?.array ?? []
                            guard index < list.count else { return }
                            list[index] = ConfigPath.set(ConfigPath.set(list[index], "provider", .string(provider)), "model", .string(picked))
                            preset["reference_models"] = .array(list)
                        }
                    }
                }
                .opacity(dim)
                .accessibilityIdentifier("moa.ref-\(index)")
                // [mac] Mac polish #40 (owner 2026-11-07): a click beside the pop-up picks the row for −,
                // as Fallback Models' rows are picked.
                .contentShape(Rectangle())
                .listRowBackground(DeviceWord.isMac && pickedModel == index ? Color.hqTint.opacity(0.18) : nil)
                .onTapGesture { if DeviceWord.isMac { pickedModel = index } }
                // [mac] A mouse has no swipe: Remove on a right-click (and a touch and hold).
                .contextMenu {
                    if canRemove {
                        Button("Remove", systemImage: "minus.circle", role: .destructive) { removeModel(name, at: index) }
                    }
                }
            }
            .onDelete { offsets in
                Haptics.play(.selection)
                model.edit(name) { preset in
                    var list = preset["reference_models"]?.array ?? []
                    guard list.count > offsets.count else { return }
                    list.remove(atOffsets: offsets)
                    preset["reference_models"] = .array(list)
                }
            }
            .deleteDisabled(!canRemove)
            if DeviceWord.isMac {
                // [mac] Mac polish #40 (owner 2026-11-07): + and − under the list, as Fallback Models has
                // and as the Mac's own System Settings lists do, in place of an Add Model… row.
                HStack(spacing: 0) {
                    MacAddRemoveButtons(addLabel: "Add Reference Model", removeLabel: "Remove Reference Model",
                                        addHelp: "Add Reference Model…", removeHelp: "Remove the Selected Model",
                                        canRemove: canRemove && (pickedModel.map { refs.indices.contains($0) } ?? false),
                                        add: { addModel(name) },
                                        remove: { if let pickedModel { removeModel(name, at: pickedModel) } },
                                        addIdentifier: "moa.add", removeIdentifier: "moa.remove")
                    Spacer(minLength: 0)
                }
            } else {
                Button {
                    addModel(name)
                } label: {
                    // Stress test 2026-10-28 round 6 (both): the + kept the full accent while the section was
                    // dimmed (the disabled title went grey, the icon didn't); it dims with its title now.
                    Label {
                        Text("Add Model…")
                    } icon: {
                        Image(systemName: "plus")
                            .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.hqLabel3))
                    }
                }
                .opacity(dim)   // [moa-setup] as New Preset…: "Add Model…" read full-strength in a faded section
                .accessibilityIdentifier("moa.add")
            }
        } header: { HQSectionLabel {
            Text("Reference Models")
        } } footer: {
            if DeviceWord.isMac, canRemove {
                HQSectionFooter { Text("Click beside a model, then − to remove it.") }
            }
        }
        .disabled(!on)
    }

    /// A reference model for `name`, chosen in the model sheet.
    private func addModel(_ name: String) {
        chooseSlot(name, title: "Add Model", slot: nil) { provider, picked in
            model.edit(name) { preset in
                var list = preset["reference_models"]?.array ?? []
                list.append(["provider": .string(provider), "model": .string(picked)])
                preset["reference_models"] = .array(list)
            }
        }
    }

    private func removeModel(_ name: String, at index: Int) {
        guard MixtureRecord.canRemoveReference(model.preset(name)) else { return }
        Haptics.play(.selection)
        var left = 0
        model.edit(name) { preset in
            var list = preset["reference_models"]?.array ?? []
            guard list.indices.contains(index) else { return }
            list.remove(at: index)
            preset["reference_models"] = .array(list)
            left = list.count
        }
        pickedModel = left == 0 ? nil : min(index, left - 1)
    }

    private func chooseSlot(_ preset: String, title: String, slot: JSONValue?, done: @escaping (String, String) -> Void) {
        let view = ModelChooserView(catalog: catalog, title: title, currentProvider: slot?["provider"]?.string ?? "",
                                    currentModel: slot?["model"]?.string ?? "", excludeMoa: true,
                                    note: SettingsWords.appliesOnly(to: router.defaultBotName)) { provider, model in   // [model-scope]
            router.closeChooser()
            done(provider, model)
        }
        router.openChooser(title, view)   // [mac] Stress test 2026-10-28 #51: a sheet on the Mac
    }
}
