// Following the Control UI is opt-in and one-way. Only explicit saves, selections
// and imports write to the gateway, even while following is on.

import SwiftUI

@MainActor @Observable
final class OpenClawThemeSyncViewModel {
    private let gateway: () -> (any GatewayClient)?
    private let readOnly: Bool
    private let apply: (String, AppearanceSetting?) -> Void
    @ObservationIgnored private var session = 0
    @ObservationIgnored private weak var catalogClient: (any GatewayClient)?
    @ObservationIgnored private var stopWatchingAccounts: (() -> Void)?
    private var gatewayID: ObjectIdentifier?

    var syncEnabled: Bool {
        didSet { OpenClawThemeSync.isSyncEnabled = syncEnabled }
    }
    private(set) var catalog: OpenClawThemeCatalog?
    private(set) var busy = false
    private(set) var unavailable = false
    private(set) var errorMessage: String? {
        didSet { HQAnnounce.say(errorMessage, priority: .high, coalesce: true) }
    }
    private(set) var noticeMessage: String? {
        didSet { HQAnnounce.say(noticeMessage, coalesce: true) }
    }

    var showingImport = false
    var importId = ""
    var importJson = ""
    var importApply = true
    var importError: String? {
        didSet { HQAnnounce.say(importError, priority: .high, coalesce: true) }
    }

    convenience init(services: (any AppServices)?) {
        let pages = services as? any PagesServices
        self.init(gateway: { [weak pages] in
            guard let account = pages?.account, account.isOpenClaw,
                  let gateway = pages?.gateway, gateway.account.id == account.id else { return nil }
            return gateway
        }, readOnly: pages?.readOnlyGateway == true, follow: OpenClawThemeSync.isSyncEnabled) { id, mode in
            if Theme.shared.state.skinID != id { Theme.shared.pick(skin: id) }
            if let mode, mode != AppearanceSetting.current { AppearanceSetting.current = mode }
        }
        // A second window can switch OpenClaw accounts without changing the theme side.
        // Restart the page's task for a new client, never for ordinary connection or badge updates.
        if let accounts = (services as? any SettingsServices)?.gateways {
            let token = accounts.observe { [weak self] in
                guard let self else { return }
                self.gatewayID = self.gateway().map { ObjectIdentifier($0) }
            }
            stopWatchingAccounts = { [weak accounts] in accounts?.stopObserving(token) }
        }
    }

    isolated deinit { stopWatchingAccounts?() }

    init(gateway: @escaping () -> (any GatewayClient)?, readOnly: Bool = false, follow: Bool = false,
         apply: @escaping (String, AppearanceSetting?) -> Void) {
        self.gateway = gateway
        self.gatewayID = gateway().map { ObjectIdentifier($0) }
        self.readOnly = readOnly
        self.syncEnabled = follow
        self.apply = apply
    }

    // All Gateways Together can show an OpenClaw account while keeping the Hermes appearance.
    private var client: (any GatewayClient)? {
        guard ThemeTable.current.state.side == .openClaw, let client = gateway(), client.account.isOpenClaw else { return nil }
        return client
    }

    var connectionID: ObjectIdentifier? { ThemeTable.current.state.side == .openClaw ? gatewayID : nil }

    private func canWrite(_ method: String) -> Bool {
        guard !readOnly, let catalog, !catalog.readOnly, let client, client === catalogClient else { return false }
        guard let info = client.openClawHandshakeInfo else { return true }
        return info.supportsMethod(method) && info.hasScope("operator.write", method: method)
    }

    var canSave: Bool { canWrite("themes.set") }
    var canImport: Bool { canWrite("themes.import") }

    /// The page owns this task. Register before the first read to avoid missing an update
    /// while it is in flight, and ignore unrelated preferences such as notification settings.
    func observe() async {
        session &+= 1
        let page = session
        busy = false
        unavailable = false
        catalog = nil
        errorMessage = nil
        noticeMessage = nil
        if client !== catalogClient {
            showingImport = false
            importId = ""
            importJson = ""
            importError = nil
        }
        catalogClient = nil
        guard let client else { return }
        guard client.openClawHandshakeInfo?.supportsMethod("themes.list") != false else {
            unavailable = true
            return
        }
        let events = (client as? any OpenClawNativeRPC)?.openClawEvents(matching: ["users.prefs.changed"])
        await perform(syncEnabled ? .follow : .refresh)
        guard let events, !unavailable else { return }
        for await event in events {
            guard session == page, !Task.isCancelled, client === self.client else { break }
            guard syncEnabled, OpenClawThemeSync.affectsTheme(event) else { continue }
            // A preference update can arrive during a manual request. Wait for the request to
            // settle so we compare against the acknowledged selection and never drop the update.
            if busy {
                for await updating in Observations({ self.busy }) {
                    if !updating { break }
                }
                guard session == page, !Task.isCancelled, client === self.client else { break }
                guard syncEnabled else { continue }
            }
            await perform(.change)
        }
        if session == page { session &+= 1 }
    }

    enum Action: Equatable {
        case refresh, follow, change, pull, push, select(OpenClawThemeDescriptor), importTheme
    }

    /// All operations share a single in-flight gate. Apply only the reply to this request,
    /// and only if the same OpenClaw account and local selection are still in use.
    func perform(_ action: Action) async {
        guard let client, !busy, !Task.isCancelled else { return }
        let page = session
        let skinID = ThemeTable.current.state.skinID
        let mode = AppearanceSetting.current
        func isCurrent() -> Bool { session == page && client === self.client && !Task.isCancelled }

        busy = true
        errorMessage = nil
        if action != .change { noticeMessage = nil }
        defer { if session == page { busy = false } }
        do {
            switch action {
            case .refresh, .follow, .change, .pull:
                let fresh = try await OpenClawThemeSync.list(client: client)
                guard isCurrent() else { return }
                let previous = catalog
                catalogClient = client
                catalog = fresh
                guard action != .refresh, action == .pull || syncEnabled else { return }
                // Events also arrive for our own writes and save-only imports. Merely updating
                // the catalog must not overwrite a newer local pick with an unchanged selection.
                if action == .change, previous?.currentId == fresh.currentId,
                   previous?.currentMode == fresh.currentMode { return }
                applySelection(fresh, replacing: skinID, mode: mode, manual: action == .pull)

            case .push, .select:
                guard canSave else { return }
                let response: JSONValue
                if case .select(let item) = action {
                    guard catalog?.themes.contains(item) == true else { return }
                    response = try await OpenClawThemeSync.set(client: client, id: item.id)
                } else {
                    guard let id = OpenClawThemeSync.gatewayThemeId(fromLocalSkinId: skinID) else { return }
                    response = try await OpenClawThemeSync.set(client: client, id: id, mode: mode.rawValue)
                }
                guard isCurrent() else { return }
                catalog = OpenClawThemeCatalog(response: response, updating: catalog)
                noticeMessage = "Saved the theme to the OpenClaw Control UI."

            case .importTheme:
                guard canImport else { return }
                importError = nil
                guard let definition = try? JSONValue.parseFast(Data(importJson.utf8)),
                      RosterText.nonBlank(definition["name"]?.string) != nil,
                      RosterText.nonBlank(definition["description"]?.string) != nil,
                      definition["light"]?.object != nil || definition["dark"]?.object != nil else {
                    importError = "Paste a JSON object with a name, description and at least one light or dark palette."
                    return
                }
                let response = try await OpenClawThemeSync.importTheme(
                    client: client, localId: importId, definition: definition, apply: importApply, mode: mode.rawValue
                )
                guard isCurrent() else { return }
                catalog = OpenClawThemeCatalog(response: response, updating: catalog)
                showingImport = false
                importId = ""
                importJson = ""
                noticeMessage = importApply ? "Imported and selected the theme in the Control UI." : "Imported the theme into the Control UI."
            }
        } catch {
            guard isCurrent() else { return }
            if case .importTheme = action {
                importError = OpenClawErrors.message(for: error)
            } else if OpenClawErrors.isUnknownMethod(error), catalog == nil {
                unavailable = true
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    private func applySelection(_ fresh: OpenClawThemeCatalog, replacing skinID: String, mode: AppearanceSetting, manual: Bool) {
        guard let skin = fresh.localSkin else {
            noticeMessage = fresh.currentId == nil
                ? "The gateway didn’t return a theme."
                : "This theme is available only in the Control UI. HQ kept its current theme."
            return
        }
        guard skinID == ThemeTable.current.state.skinID, mode == AppearanceSetting.current else { return }
        apply(skin.id, fresh.currentMode.flatMap(AppearanceSetting.init(rawValue:)))
        if manual { noticeMessage = "Applied \(skin.label) in HQ." }
    }
}

struct OpenClawThemeSyncSection: View {
    @Bindable var model: OpenClawThemeSyncViewModel

    private var footer: String? {
        guard model.catalog != nil else { return nil }
        let follow = "Follow applies the gateway’s built-in theme and appearance mode while this page is open."
        return model.canSave
            ? "\(follow) Save to Gateway updates the Control UI on your other devices."
            : "\(follow) This connection has read-only access to themes."
    }

    var body: some View {
        if model.connectionID != nil {
            Group {
                if Theme.isDesktop {
                    VStack(alignment: .leading, spacing: dp(8)) {
                        DesktopLabel("Gateway Theme Sync")
                        DesktopGroup(footer: footer) {
                            VStack(alignment: .leading, spacing: dp(12)) { rows }
                        }
                    }
                } else {
                    Section {
                        rows
                    } header: {
                        HQSectionLabel { Text("Gateway Theme Sync") }
                    } footer: {
                        if let footer { HQSectionFooter { Text(footer) } }
                    }
                }
            }
            .sheet(isPresented: $model.showingImport) { importSheet }
        }
    }

    @ViewBuilder private var rows: some View {
        if model.unavailable {
            Text("This gateway doesn’t support theme sync. You can still choose a theme above.")
                .font(Font.hqDetail).foregroundStyle(Color.hqDetail)
        } else if let catalog = model.catalog {
            Toggle("Follow Gateway Theme", isOn: $model.syncEnabled)
                .hqInkSwitches()
                .disabled(model.busy && !model.syncEnabled)
                .onChange(of: model.syncEnabled) { _, on in
                    if on { Task { await model.perform(.follow) } }
                }
                .accessibilityIdentifier("theme.gateway.follow")
            if let name = catalog.currentName {
                let mode = catalog.currentMode.flatMap(AppearanceSetting.init(rawValue:))
                HQFormRow(value: name + (mode.map { " · \($0.title)" } ?? "")) { Text("Gateway Theme") }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("theme.gateway.current")
            }
            HQResponsiveRow {
                Button("Use Here") { Task { await model.perform(.pull) } }
                    .hqRowActionButtonStyle()
                    .accessibilityHint("Apply the gateway’s built-in theme and appearance in HQ.")
                    .accessibilityIdentifier("theme.gateway.pull")
            } trailing: {
                if model.canSave {
                    Button("Save to Gateway") { Task { await model.perform(.push) } }
                        .hqRowActionButtonStyle()
                        .accessibilityHint("Use the current HQ theme and appearance in the OpenClaw Control UI.")
                        .accessibilityIdentifier("theme.gateway.push")
                }
            }
            .disabled(model.busy)

            let extras = catalog.themes.filter { $0.source != "builtin" }
            if !extras.isEmpty && model.canSave {
                Text("These themes change only the OpenClaw Control UI.")
                    .font(Font.hqDetail).foregroundStyle(Color.hqDetail)
                ForEach(extras) { item in
                    let selected = catalog.currentId == item.id
                    Button {
                        Task { await model.perform(.select(item)) }
                    } label: {
                        HStack(spacing: dp(8)) {
                            HQFormRow(value: item.source.capitalized) {
                                Text(item.name).foregroundStyle(Color.hqLabel)
                            }
                            if selected {
                                Image(systemName: "checkmark").foregroundStyle(Color.hqTintText)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: DeviceWord.isMac ? MacForm.settingsRowHeight : dp(44))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy || selected)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("theme.gateway.extra.\(item.id)")
                }
            }
            if model.canImport {
                Button("Import Theme JSON…") {
                    model.importError = nil
                    model.showingImport = true
                }
                .hqRowActionButtonStyle()
                .disabled(model.busy)
                .accessibilityIdentifier("theme.gateway.import")
            }
        }
        if model.busy {
            ProgressView("Updating gateway theme…").controlSize(.small)
        } else if let error = model.errorMessage {
            Text(error).font(Font.hq(.footnote)).foregroundStyle(Color.hqRed)
            if model.catalog == nil {
                Button("Try Again") { Task { await model.perform(model.syncEnabled ? .follow : .refresh) } }
                    .hqRowActionButtonStyle()
            }
        } else if let notice = model.noticeMessage {
            Text(notice).font(Font.hqDetail).foregroundStyle(Color.hqDetail)
        }
    }

    private var importSheet: some View {
        let id = OpenClawThemeSync.importID(model.importId)
        let replacing = id.map { id in model.catalog?.themes.contains { $0.id == "user/\(id)" } == true } ?? false
        return NavigationStack {
            Form {
                Section {
                    HQField(label: "Theme ID", description: "Use 1–64 letters or digits. Hyphens and underscores are allowed after the first character.",
                            error: model.importId.isEmpty || id != nil ? nil : "Enter a valid theme ID.") {
                        TextField("my-theme", text: $model.importId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("Theme ID")
                    }
                    Toggle("Use in Control UI after import", isOn: $model.importApply)
                } footer: {
                    HQSectionFooter { Text("Custom themes are available in the OpenClaw Control UI only.") }
                }
                Section {
                    TextEditor(text: $model.importJson)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: dp(160))
                        .accessibilityLabel("Theme definition JSON")
                } header: { HQSectionLabel { Text("Theme Definition JSON") } }
                Section {
                    if let error = model.importError {
                        Text(error).font(Font.hq(.footnote)).foregroundStyle(Color.hqRed)
                    }
                    Button(model.busy ? "Importing…" : replacing ? "Replace Theme" : "Import Theme") {
                        Task { await model.perform(.importTheme) }
                    }
                    .disabled(id == nil || RosterText.nonBlank(model.importJson) == nil)
                }
            }
            .disabled(model.busy)
            .hqGroupedPage()
            .navigationTitle("Import OpenClaw Theme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.showingImport = false }.disabled(model.busy)
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
    }
}
