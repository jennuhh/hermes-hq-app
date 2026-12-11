// Opt-in OpenClaw Gateway Theme Sync section shown on Settings › Appearance › Theme when connected to OpenClaw.
// Disabled by default (`OpenClawThemeSync.isSyncEnabled == false`) so HQ never unexpectedly alters other devices.

import SwiftUI

@MainActor @Observable
final class OpenClawThemeSyncViewModel {
    @ObservationIgnored private weak var services: (any AppServices)?

    var syncEnabled: Bool = OpenClawThemeSync.isSyncEnabled {
        didSet {
            OpenClawThemeSync.isSyncEnabled = syncEnabled
            if syncEnabled { startListening() } else { stopListening() }
        }
    }

    var catalog: [OpenClawThemeDescriptor] = []
    var currentGatewayId: String?
    var currentGatewayMode: String?
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    var showingImport = false
    var importId = ""
    var importJson = ""
    var importApply = true

    @ObservationIgnored private var listenTask: Task<Void, Never>?

    init(services: (any AppServices)?) {
        self.services = services
        if syncEnabled { startListening() }
    }

    isolated deinit {
        listenTask?.cancel()
    }

    var client: (any GatewayClient)? {
        guard services?.account?.isOpenClaw == true else { return nil }
        return (services as? AppModel)?.gateway
    }

    func load() async {
        guard let client else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await OpenClawThemeSync.list(client: client)
            catalog = res.themes
            currentGatewayId = res.currentId
            currentGatewayMode = res.currentMode
        } catch {
            if !OpenClawErrors.isUnknownMethod(error) {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func pullFromGateway() async {
        await load()
        guard let gwId = currentGatewayId else { return }
        applyLocally(gatewayId: gwId, mode: currentGatewayMode)
        noticeMessage = "Applied \"\(gwId)\" from gateway."
    }

    func pushCurrentToGateway() async {
        guard let client else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        let gwId = OpenClawThemeSync.gatewayThemeId(fromLocalSkinId: Theme.shared.state.skinID)
        let mode = AppearanceSetting.current.rawValue
        do {
            _ = try await OpenClawThemeSync.set(client: client, id: gwId, mode: mode)
            currentGatewayId = gwId
            currentGatewayMode = mode
            noticeMessage = "Saved \"\(gwId)\" (\(mode)) to gateway."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func selectGatewayTheme(_ descriptor: OpenClawThemeDescriptor) async {
        guard let client else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            _ = try await OpenClawThemeSync.set(client: client, id: descriptor.id)
            currentGatewayId = descriptor.id
            applyLocally(gatewayId: descriptor.id, mode: nil)
            noticeMessage = "Selected \"\(descriptor.name)\"."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func submitImport() async {
        guard let client else { return }
        guard let data = importJson.data(using: .utf8),
              let def = try? JSONValue.parseFast(data), def.object != nil else {
            errorMessage = "Paste a valid OpenClaw ThemeDefinition JSON object."
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            _ = try await OpenClawThemeSync.importTheme(
                client: client,
                localId: importId,
                definition: def,
                apply: importApply,
                mode: AppearanceSetting.current.rawValue
            )
            showingImport = false
            importId = ""
            importJson = ""
            noticeMessage = "Imported custom theme to gateway."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyLocally(gatewayId: String, mode: String?) {
        if let localId = OpenClawThemeSync.matchingLocalSkinId(forGatewayThemeId: gatewayId) {
            Theme.shared.pick(skin: localId)
        }
        if let mode, let parsed = AppearanceSetting(rawValue: mode) {
            AppearanceSetting.current = parsed
        }
    }

    private func startListening() {
        listenTask?.cancel()
        guard let native = client as? any OpenClawNativeRPC else { return }
        let stream = native.openClawEvents(matching: ["users.prefs.changed"])
        listenTask = Task { [weak self] in
            for await _ in stream {
                guard let self, !Task.isCancelled, self.syncEnabled else { return }
                await self.pullFromGateway()
            }
        }
    }

    private func stopListening() {
        listenTask?.cancel()
        listenTask = nil
    }
}

struct OpenClawThemeSyncSection: View {
    @Bindable var model: OpenClawThemeSyncViewModel

    var body: some View {
        if model.client != nil {
            Section {
                Toggle("Sync Theme with Gateway", isOn: $model.syncEnabled)
                    .tint(Color.hqTint)
                if let current = model.currentGatewayId {
                    LabeledContent("Gateway Theme", value: current + (model.currentGatewayMode.map { " (\($0))" } ?? ""))
                }
                HStack(spacing: 12) {
                    Button("Pull from Gateway") { Task { await model.pullFromGateway() } }
                        .disabled(model.busy || model.loading)
                    Spacer()
                    Button("Push Current") { Task { await model.pushCurrentToGateway() } }
                        .disabled(model.busy || model.loading)
                }
                if !model.catalog.isEmpty {
                    let extras = model.catalog.filter { $0.source != "builtin" }
                    if !extras.isEmpty {
                        ForEach(extras) { item in
                            Button {
                                Task { await model.selectGatewayTheme(item) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                        Text(item.source.capitalized).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                    Spacer()
                                    if model.currentGatewayId == item.id {
                                        Image(systemName: "checkmark").foregroundStyle(Color.hqTint)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button("Import Custom Theme JSON…") {
                    model.showingImport = true
                }
                .disabled(model.busy)

                if let notice = model.noticeMessage {
                    Text(notice).font(Font.hq(.caption)).foregroundStyle(Color.hqGreen)
                }
                if let err = model.errorMessage {
                    Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                }
            } header: {
                HQSectionLabel { Text("Gateway Theme Sync") }
            } footer: {
                HQSectionFooter {
                    Text("Off by default. Turn on to sync with your OpenClaw Control UI theme while Theme Settings is open, or use Pull/Push manually.")
                }
            }
            .task { await model.load() }
            .sheet(isPresented: $model.showingImport) {
                NavigationStack {
                    Form {
                        Section {
                            TextField("Theme ID (e.g. my-theme)", text: $model.importId)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Toggle("Apply after import", isOn: $model.importApply)
                        } header: { HQSectionLabel { Text("Theme Details") } }
                        Section {
                            TextEditor(text: $model.importJson)
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .frame(minHeight: 160)
                        } header: { HQSectionLabel { Text("ThemeDefinition JSON") } }
                        if let err = model.errorMessage {
                            Section { Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed) }
                        }
                        Section {
                            Button(model.busy ? "Importing…" : "Import Theme") {
                                Task { await model.submitImport() }
                            }
                            .disabled(model.busy || model.importId.isEmpty || model.importJson.isEmpty)
                        }
                    }
                    .hqGroupedPage()
                    .navigationTitle("Import OpenClaw Theme")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { model.showingImport = false }
                        }
                    }
                }
            }
        }
    }
}
