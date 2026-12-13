// The page behind a plugin card, and the plugins hub's sheets: bundled skill reader (`plugins.skills.read`),
// capability consent, and the uninstall prompt.
//
// [openclaw-look] One pushed page for an installed plugin and for a ClawHub plugin: the web's head (icon tile, name,
// one line, chips, actions), then its tab row (README, Skills, Configuration, MCP Servers, Access, Lifecycle), one
// tab's cards at a time. A tab with nothing in it is left out. Laid out once from the look kit.

import SwiftUI

/// What a plugin page shows: a plugin on this gateway (`plugins.inspect`), or one from ClawHub (`plugins.catalog.get`).
enum OpenClawPluginDetailSubject {
    case installed(OpenClawPluginsModel.PluginInspection)
    case catalog(OpenClawPluginsModel.CatalogDetail)

    var name: String {
        switch self {
        case .installed(let info): info.name
        case .catalog(let detail): detail.name
        }
    }
}

struct OpenClawPluginDetailView: View {
    @Bindable var model: OpenClawPluginsModel
    let subject: OpenClawPluginDetailSubject
    let pageID: String
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum Tab: String, Hashable {
        case readme = "README"
        case skills = "Skills"
        case configuration = "Configuration"
        case mcp = "MCP Servers"
        case access = "Access"
        case lifecycle = "Lifecycle"
    }

    @State private var tab: Tab = .readme
    @State private var configMode = 0 // 0 Form, 1 Raw
    @State private var configJSONText = "{}"
    @State private var savedConfigText: String?
    @State private var loadingConfig = false
    @State private var configValid = true
    @State private var configObject: [String: JSONValue] = [:]
    @State private var configBaseHash: String?
    @State private var configStatusNote: String?
    @State private var configError: String?
    @State private var savingConfig = false
    @State private var credentialDetails: [String: String] = [:]
    @State private var readingSkillName: String?
    @State private var readingSkillFiles: [(path: String, content: String)] = []

    private var wide: Bool { sizeClass == .regular }

    private var info: OpenClawPluginsModel.PluginInspection? {
        if case .installed(let info) = subject { return info }
        return nil
    }

    private var detail: OpenClawPluginsModel.CatalogDetail? {
        if case .catalog(let detail) = subject { return detail }
        return nil
    }

    /// The plugin's live row on this gateway (its switch, its state, whether it can be removed).
    private var row: OpenClawPluginsModel.PluginRow? {
        guard let info else { return nil }
        return model.allPlugins.first { $0.id == info.id }
    }

    private var skills: [String] { info?.skills ?? detail?.skills ?? [] }
    private var mcpServers: [String] { info?.mcpServers ?? detail?.mcpServers ?? [] }

    private var tabs: [Tab] {
        var list: [Tab] = [.readme, .skills]
        if info != nil { list.append(.configuration) }
        if !mcpServers.isEmpty || !(info?.mcpAuthNotes.isEmpty ?? true) { list.append(.mcp) }
        if let info, info.promptContextAllowed != nil || info.conversationAllowed != nil || info.modelOverrideAllowed != nil {
            list.append(.access)
        }
        if info != nil { list.append(.lifecycle) }
        return list
    }

    var body: some View {
        OCPage {
            if DeviceWord.isMac {
                Button { model.closeDetail() } label: {
                    Label(detail == nil ? "Back to Plugins" : "Back to Explore plugins", systemImage: "chevron.left")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
                .buttonStyle(.plain)
            }
            header
            if let unavailable = info?.unavailableSummary {
                OCNotice("Unavailable: \(unavailable)", tone: .warn)
            }
            if row?.state.lowercased() == "needs-setup" {
                OCNotice("This plugin requires additional configuration.", tone: .warn)
            }
            OCPluginsBanners(model: model, catalogWarning: false)
            OCTabs(tabs, selection: $tab, identifier: "openclaw.plugins.detail.tabs") { $0.rawValue }
            tabBody
        }
        .refreshable {
            await model.loadInstalled()
            if info != nil { await loadPluginConfig() }
        }
        .task(id: info?.id) { if info != nil { await loadPluginConfig() } }
        .onChange(of: configJSONText) { _, text in
            // Raw edits feed the form, once they parse again.
            if let data = text.data(using: .utf8), let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
               let object = parsed.object {
                configValid = true
                if object != configObject { configObject = object }
            } else {
                configValid = false
            }
            if text != savedConfigText { configStatusNote = nil }
        }
        .onOpenClawEvents(client: model.client, matching: ["plugins.install.progress"]) { ev in
            model.handleProgressEvent(ev)
        }
        .sheet(isPresented: Binding(get: { readingSkillName != nil }, set: { if !$0 { readingSkillName = nil } })) {
            OpenClawPluginSkillReaderSheet(name: readingSkillName ?? "Bundled skill", files: readingSkillFiles) {
                readingSkillName = nil
            }
        }
        .modifier(OpenClawPluginSheets(model: model, page: pageID))
    }

    // MARK: Head

    @ViewBuilder private var header: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            OCPluginsTile(side: 56)
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(subject.name)
                    .font(Font.hq(DeviceWord.isMac ? .title3 : .title2, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
                if !summary.isEmpty {
                    Text(summary)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if wide { chips.padding(.top, dp(4)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let row, row.installed { enableSwitch(row) }
            if wide { HStack(spacing: dp(8)) { actionButtons(fullWidth: false) } }
        }
        if !wide {
            chips
            HStack(spacing: dp(8)) { actionButtons(fullWidth: true) }
        }
    }

    private var summary: String { info?.description ?? detail?.summary ?? "" }

    private func enableSwitch(_ row: OpenClawPluginsModel.PluginRow) -> some View {
        Toggle("Enable \(row.name)", isOn: Binding(
            get: { row.enabled },
            set: { on in Task { await model.toggle(row, enabled: on) } }
        ))
        .labelsHidden()
        .ocSwitch()
        .disabled(!model.canMutate)
        .accessibilityIdentifier("openclaw.plugins.detail.enabled")
    }

    @ViewBuilder private var chips: some View {
        OCChipFlow {
            if let detail {
                if detail.official { OCChip("Official", tone: .ok) }
                if let tier = detail.verification { OCChip(tier.capitalized, tone: .ok) }
                if let security = detail.security {
                    OCChip("Security audit: \(security)", tone: security.lowercased() == "clean" ? .ok : .warn)
                }
                if let downloads = detail.item.downloads {
                    OCChip("\(downloads.formatted(.number.notation(.compactName))) installs")
                }
                ForEach(detail.item.categories, id: \.self) { OCChip($0.capitalized) }
            }
            if let info {
                if let version = info.version { OCChip("v\(version)", mono: true) }
                if let origin = row?.origin { OCChip(origin.capitalized) }
                if let trust = info.trustDisposition { OCChip(Self.trustWord(trust), tone: Self.trustTone(trust)) }
                if let row, row.installed {
                    let state = OCPluginsState.line(row)
                    OCChip(state.text, tone: state.tone, dot: true)
                }
            }
        }
    }

    @ViewBuilder private func actionButtons(fullWidth: Bool) -> some View {
        if let detail {
            Button { model.openExternal(Self.clawHubURL(detail)) } label: {
                Label("View on ClawHub", systemImage: "arrow.up.right.square")
            }
            .ocButton(.secondary, fullWidth: fullWidth)
            if !detail.item.installed && detail.item.localAction != "unavailable" && model.mayMutate {
                Button { Task { await model.installCatalogItem(detail.item) } } label: {
                    // A phone's half-width button has no room for the name.
                    Label(fullWidth ? "Install" : "Install \(detail.name)", systemImage: "arrow.down.to.line")
                }
                .ocButton(.primary, fullWidth: fullWidth)
                .disabled(model.mutationInFlight)
                .accessibilityLabel("Install \(detail.name)")
                .accessibilityIdentifier("openclaw.plugins.detail.install")
            }
        } else if let row, model.mayMutate {
            if row.installed {
                if row.origin != "bundled" {
                    Button { Task { await model.updateInstalledPlugin(row) } } label: {
                        Label("Update", systemImage: "arrow.down.to.line")
                    }
                    .ocButton(.primary, fullWidth: fullWidth)
                    .disabled(model.mutationInFlight)
                }
                Button { Task { await model.reloadPlugin(row.id) } } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .ocButton(.secondary, fullWidth: fullWidth && row.origin == "bundled")
                .disabled(model.mutationInFlight)
            } else {
                Button { Task { await model.installAvailablePlugin(row) } } label: {
                    Label(fullWidth ? "Install" : "Install \(row.name)", systemImage: "arrow.down.to.line")
                }
                .ocButton(.primary, fullWidth: fullWidth)
                .disabled(model.mutationInFlight)
                .accessibilityLabel("Install \(row.name)")
                .accessibilityIdentifier("openclaw.plugins.detail.install")
            }
        }
    }

    private static func clawHubURL(_ detail: OpenClawPluginsModel.CatalogDetail) -> String {
        // The web links a publisher's ClawHub page by its handle; without one, ClawHub's front page.
        guard let author = detail.author?.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")), !author.isEmpty,
              let escaped = author.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return "https://clawhub.ai" }
        return "https://clawhub.ai/\(escaped)"
    }

    private static func trustWord(_ disposition: String) -> String {
        switch disposition.lowercased() {
        case "clean": "Verified"
        case "review-recommended": "Review recommended"
        case "review-required": "Review required"
        case "blocked": "Blocked"
        default: disposition.capitalized
        }
    }

    private static func trustTone(_ disposition: String) -> OCTone {
        switch disposition.lowercased() {
        case "clean": .ok
        case "blocked": .bad
        case "review-recommended", "review-required": .warn
        default: .neutral
        }
    }

    // MARK: Tabs

    @ViewBuilder private var tabBody: some View {
        switch tabs.contains(tab) ? tab : .readme {
        case .readme: readmeTab
        case .skills: skillsTab
        case .configuration: configurationTab
        case .mcp: mcpTab
        case .access: accessTab
        case .lifecycle: lifecycleTab
        }
    }

    // README beside the plugin's facts in a wide pane; the facts under it on a phone.
    @ViewBuilder private var readmeTab: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(16)) {
                readmeCard
                VStack(alignment: .leading, spacing: dp(14)) { facts }
                    .frame(width: dp(300))
            }
        } else {
            readmeCard
            facts
        }
    }

    private var readmeCard: some View {
        OCCard {
            if let readme = info?.readme ?? detail?.readme, !readme.isEmpty {
                Text(LocalizedStringKey(readme))
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("This plugin does not include a README.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
    }

    @ViewBuilder private var facts: some View {
        if let detail {
            OCSection("Catalog plugin") {
                OCRows {
                    OCRow("Author", value: detail.author ?? "Unknown")
                    if let version = detail.version { OCRow("Latest Version", value: version, monoValue: true) }
                    if let verification = detail.verification { OCRow("Verification", value: verification.capitalized) }
                    if let security = detail.security { OCRow("Security audit", value: security.capitalized) }
                    OCRow("Trust", value: detail.official ? "Official" : "Community")
                }
            }
            OCSection("Declared") {
                OCRows {
                    OCRow("MCP Servers", value: detail.mcpServers.isEmpty ? "none" : detail.mcpServers.joined(separator: ", "))
                    OCRow("Included Skills", value: detail.skills.count.formatted(), monoValue: true)
                }
            }
            if detail.repository != nil || detail.documentation != nil || detail.securityAuditURL != nil {
                OCSection("Links") {
                    OCRows {
                        if let link = detail.repository { linkRow("Repository", link) }
                        if let link = detail.documentation { linkRow("Documentation", link) }
                        if let link = detail.securityAuditURL { linkRow("Security audit", link) }
                    }
                }
            }
        }
        if let info {
            OCSection("Overview") {
                OCRows {
                    OCRow("Version", value: info.version ?? "Unknown", monoValue: true)
                    if let trust = info.trustDisposition { OCRow("Trust", value: Self.trustWord(trust)) }
                    ForEach(info.trustReasons, id: \.self) { reason in
                        Text(reason)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, dp(16))
                            .padding(.vertical, dp(8))
                    }
                }
            }
            OCSection("Declared") {
                OCRows {
                    OCRow("Tools", value: info.tools.count.formatted(), monoValue: true)
                    OCRow("Channels", value: info.channels.isEmpty ? "none" : info.channels.joined(separator: ", "))
                    OCRow("MCP Servers", value: info.mcpServers.isEmpty ? "none" : info.mcpServers.joined(separator: ", "))
                    OCRow("Providers", value: info.providers.isEmpty ? "none" : info.providers.joined(separator: ", "))
                    OCRow("Included Skills", value: info.skills.count.formatted(), monoValue: true)
                }
            }
        }
    }

    private func linkRow(_ title: String, _ link: String) -> some View {
        Button { model.openExternal(link) } label: {
            OCRow(title, value: Self.shortLink(link), trailing: {
                Image(systemName: "arrow.up.right")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            })
        }
        .ocPress()
    }

    private static func shortLink(_ link: String) -> String {
        guard let url = URL(string: link), let host = url.host else { return link }
        return host + url.path
    }

    // Skills, then HQ's own lists (tools, channels, providers) as cards.
    @ViewBuilder private var skillsTab: some View {
        if skills.isEmpty {
            OCCard {
                Text("This plugin does not declare any skills.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        } else {
            OCSection(info == nil ? "Included skills" : "Bundled skills", count: skills.count) {
                OCRows {
                    ForEach(skills, id: \.self) { skill in
                        OCRow(skill, trailing: {
                            if info != nil {
                                Button("Read") { Task { await readBundledSkill(skill) } }
                                    .ocButton()
                                    .accessibilityLabel("Read \(skill)")
                            }
                        })
                    }
                }
            }
        }
        if let info {
            nameCard("Tools", info.tools)
            nameCard("Channels", info.channels)
            nameCard("Providers", info.providers)
        }
    }

    @ViewBuilder private func nameCard(_ title: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            OCSection(title, count: names.count) {
                OCCard {
                    OCChipFlow { ForEach(names, id: \.self) { OCChip($0, mono: true) } }
                }
            }
        }
    }

    // The plugin's settings as fields (or raw JSON), then its credentials.
    @ViewBuilder private var configurationTab: some View {
        if let info {
            if let note = configStatusNote { OCNotice(note, tone: .ok) }
            if let error = configError {
                OCNotice(error, tone: .bad) {
                    if savedConfigText == nil {
                        Button("Retry") { Task { await loadPluginConfig() } }.ocButton()
                    }
                }
            }
            if loadingConfig && savedConfigText == nil {
                OCPluginsLoading(text: "Loading configuration…")
            } else if let savedConfigText {
                OCSection("Configuration") {
                    OCSeg("Editor", options: [("Form", 0), ("Raw", 1)], selection: $configMode)
                        .disabled(!configValid)
                } content: {
                    if configMode == 0 { configForm } else { configRaw }
                    if !configValid {
                        OCNotice("Enter a valid JSON object to use the form or save changes.", tone: .warn)
                    }
                    if model.isAdmin {
                        Button(savingConfig ? "Saving…" : "Save Plugin Config") { Task { await savePluginConfig() } }
                            .ocButton(.primary, fullWidth: !wide)
                            .disabled(!configValid || configJSONText == savedConfigText)
                            .accessibilityIdentifier("openclaw.plugins.detail.saveconfig")
                    }
                }
                .disabled(savingConfig || loadingConfig)
            }
            if !info.credentials.isEmpty {
                OCSection("Credentials") {
                    OCRows {
                        ForEach(info.credentials) { credential in credentialRow(credential) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var configForm: some View {
        let keys = configObject.keys.sorted()
        if keys.isEmpty {
            OCCard {
                Text("This plugin does not declare any configuration fields.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        } else {
            OCCard(spacing: 14) {
                ForEach(keys, id: \.self) { key in configField(key) }
            }
            .disabled(!model.isAdmin)
        }
    }

    @ViewBuilder private func configField(_ key: String) -> some View {
        let label = Self.fieldLabel(key)
        switch configObject[key] ?? .null {
        case .bool:
            Toggle(isOn: Binding(get: { configObject[key]?.bool ?? false }, set: { setConfig(key, .bool($0)) })) {
                Text(label).font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel)
            }
            .ocSwitch()
        case .string:
            OCFieldGroup(label) {
                TextField(label, text: Binding(get: { configObject[key]?.string ?? "" }, set: { setConfig(key, .string($0)) }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .ocField(mono: true)
            }
        case .number:
            OCFieldGroup(label) {
                TextField(label, value: Binding(get: { configObject[key]?.double ?? 0 }, set: { setConfig(key, .number($0)) }),
                          format: .number.grouping(.never))
                    .keyboardType(.numbersAndPunctuation)
                    .ocField(mono: true)
            }
        case .array, .object, .null:
            OCFieldGroup(label, hint: "A list or a group: edit it under Raw.") {
                OCCode(Self.compact(configObject[key] ?? .null), lineLimit: 3)
            }
        }
    }

    private var configRaw: some View {
        TextEditor(text: $configJSONText)
            .font(Font.hqSystem(.caption, design: .monospaced))
            .foregroundStyle(Color.hqLabel)
            .scrollContentBackground(.hidden)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .frame(minHeight: dp(180))
            .padding(dp(6))
            .ocFieldBack()
            .disabled(!model.isAdmin)
            .accessibilityLabel("Plugin config, JSON")
    }

    private func credentialRow(_ credential: OpenClawPluginsModel.CredentialRow) -> some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .center, spacing: dp(12)) {
                OCRowIcon(systemName: "key", tone: .neutral)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(credential.label).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    if !credential.envVars.isEmpty {
                        Text("Env: \(credential.envVars.joined(separator: ", "))")
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    if let source = credentialDetails[credential.id] {
                        Text(source)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                OCChip(credential.status.capitalized, tone: credential.status == "configured" ? .ok : .warn)
            }
            if model.isAdmin, configBaseHash != nil {
                Button("Inspect Credential Source") { Task { await inspectCredential(credential) } }
                    .buttonStyle(.plain)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(OCColor.accentText)
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
    }

    @ViewBuilder private var mcpTab: some View {
        OCSection("MCP Servers", count: mcpServers.isEmpty ? nil : mcpServers.count) {
            OCRows {
                ForEach(mcpServers, id: \.self) { name in
                    OCRow(name, leading: { OCRowIcon(systemName: "server.rack", tone: .neutral) })
                }
                ForEach(info?.mcpAuthNotes ?? [], id: \.self) { note in
                    Text(note)
                        .font(OCLook.mono)
                        .foregroundStyle(Color.hqLabel2)
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(8))
                }
            }
        }
    }

    @ViewBuilder private var accessTab: some View {
        if let info {
            OCSection("Access & capabilities", hint: "What this plugin can access with the current policy.") {
                OCRows {
                    if let allowed = info.promptContextAllowed {
                        accessRow("Add context to prompts", "Allows hooks to add plugin context before a model runs.", allowed)
                    }
                    if let allowed = info.conversationAllowed {
                        accessRow("Read conversation context", "Allows hooks to inspect conversation content.", allowed)
                    }
                    if let allowed = info.modelOverrideAllowed {
                        accessRow("Override model selection", "Allows plugin actions or subagents to choose another model.", allowed)
                    }
                }
            }
        }
    }

    private func accessRow(_ title: String, _ note: String, _ allowed: Bool) -> some View {
        OCRow(title, subtitle: note, trailing: {
            OCChip(allowed ? "Allowed" : "Blocked", tone: allowed ? .ok : .neutral)
        })
    }

    @ViewBuilder private var lifecycleTab: some View {
        if let info {
            OCSection("Lifecycle") {
                OCRows {
                    OCRow("Installed source", value: Self.sourceWord(row))
                    OCRow("Version", value: info.version ?? row?.version ?? "Unknown", monoValue: true)
                    if let trust = info.trustDisposition {
                        OCRow("Trust status", trailing: { OCChip(Self.trustWord(trust), tone: Self.trustTone(trust)) })
                    }
                    if let row, row.removable, model.mayMutate {
                        Button {
                            model.uninstallKeepFiles = false
                            model.uninstallCandidate = row
                        } label: {
                            OCRow("Uninstall \(row.name)", chevron: true, titleTone: .bad)
                        }
                        .ocPress()
                        .disabled(model.mutationInFlight)
                        .accessibilityIdentifier("openclaw.plugins.detail.uninstall")
                    }
                }
            }
        }
    }

    private static func sourceWord(_ row: OpenClawPluginsModel.PluginRow?) -> String {
        switch (row?.installSource ?? row?.origin ?? "").lowercased() {
        case "clawhub": "ClawHub"
        case "official": "Official"
        case "bundled": "Bundled"
        case "": "Unknown"
        case let other: other.capitalized
        }
    }

    // MARK: Config helpers

    /// "baseUrl" and "read_only" as "Base url" and "Read only".
    private static func fieldLabel(_ key: String) -> String {
        var words = ""
        for ch in key {
            if ch == "_" || ch == "-" || ch == "." {
                words.append(" ")
            } else if ch.isUppercase, let last = words.last, last.isLowercase || last.isNumber {
                words.append(" ")
                words.append(contentsOf: ch.lowercased())
            } else {
                words.append(ch)
            }
        }
        let trimmed = words.trimmingCharacters(in: .whitespaces)
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    private static func compact(_ value: JSONValue) -> String {
        guard let data = try? value.encoded() else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func pretty(_ value: JSONValue) -> String? {
        guard let data = try? value.encoded(),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return String(decoding: pretty, as: UTF8.self)
    }

    private func setConfig(_ key: String, _ value: JSONValue) {
        configObject[key] = value
        if let text = Self.pretty(.object(configObject)) { configJSONText = text }
    }

    private func loadPluginConfig() async {
        guard let info, !loadingConfig else { return }
        // A pull-to-refresh must not replace either an unsaved draft or the hash it was based on.
        if let savedConfigText, configJSONText != savedConfigText { return }
        loadingConfig = true
        configError = nil
        defer { loadingConfig = false }
        do {
            let snap = try await OpenClawConfigPatcher.fetch(client: model.client, timeout: .seconds(12))
            let cfg = snap.effectiveConfig["plugins"]?["entries"]?[info.id]?["config"] ?? .object([:])
            guard let object = cfg.object, let text = Self.pretty(cfg) else {
                configError = "This plugin’s configuration isn’t a JSON object."
                return
            }
            configBaseHash = snap.hash
            configObject = object
            savedConfigText = text
            configJSONText = text
        } catch {
            configError = OpenClawErrors.message(for: error)
        }
    }

    private func savePluginConfig() async {
        guard let info, savedConfigText != nil, !savingConfig, !loadingConfig else { return }
        guard let data = configJSONText.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
              parsed.object != nil else {
            configError = "Plugin config must be a valid JSON object."
            return
        }
        savingConfig = true
        configError = nil
        configStatusNote = nil
        defer { savingConfig = false }
        let patch: JSONValue = .object([
            "plugins": .object(["entries": .object([info.id: .object(["config": parsed])])]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: model.client, patchObject: patch, note: "plugins: update \(info.id) config", baseHash: configBaseHash)
            savedConfigText = configJSONText
            configStatusNote = "Saved configuration for \(info.name)."
            await loadPluginConfig()
        } catch {
            configError = OpenClawErrors.message(for: error)
        }
    }

    private func inspectCredential(_ cred: OpenClawPluginsModel.CredentialRow) async {
        guard let info, let baseHash = configBaseHash, !baseHash.isEmpty else { return }
        do {
            let res = try await model.client.openClawNativeRequest("plugins.credentials.inspect", params: .object([
                "pluginId": .string(info.id),
                "path": .array(cred.path.map(JSONValue.string)),
                "baseHash": .string(baseHash),
                "reveal": .bool(false),
            ]), timeout: .seconds(12))
            let c = res["credential"]
            let kind = c?["kind"]?.string ?? "unknown"
            let extra = RosterText.trimmed(c?["envVar"]) ?? RosterText.trimmed(c?["ref"]?["id"]) ?? ""
            credentialDetails[cred.id] = extra.isEmpty ? "Source: \(kind)" : "Source: \(kind) (\(extra))"
        } catch {
            credentialDetails[cred.id] = OpenClawErrors.message(for: error)
        }
    }

    private func readBundledSkill(_ skillName: String) async {
        guard let info else { return }
        do {
            let res = try await model.client.openClawNativeRequest("plugins.skills.read", params: .object([
                "source": .string("installed"),
                "pluginId": .string(info.id),
                "skillName": .string(skillName),
            ]), timeout: .seconds(15))
            readingSkillFiles = (res["files"]?.array ?? []).compactMap { f in
                guard let path = RosterText.trimmed(f["path"]) else { return nil }
                return (path: path, content: f["content"]?.string ?? "(\(f["status"]?.string ?? "unavailable"))")
            }
            readingSkillName = skillName
        } catch {
            configError = OpenClawErrors.message(for: error)
            model.errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

// MARK: - Bundled skill reader

struct OpenClawPluginSkillReaderSheet: View {
    var name: String
    var files: [(path: String, content: String)]
    var onDone: () -> Void

    var body: some View {
        NavigationStack {
            OCPage {
                if files.isEmpty {
                    OCCard { OCEmpty("No files", message: "This skill has nothing to read.") }
                }
                ForEach(files, id: \.path) { file in
                    OCSection(file.path) { OCCode(file.content) }
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { onDone() } }
            }
        }
    }
}

// MARK: - Uninstall prompt

struct OpenClawPluginUninstallSheet: View {
    @Bindable var model: OpenClawPluginsModel
    let plugin: OpenClawPluginsModel.PluginRow

    var body: some View {
        NavigationStack {
            OCPage {
                if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                OCRows {
                    OCRow("Uninstall \"\(plugin.name)\" from this OpenClaw gateway?")
                    OCToggleRow("Keep plugin data files on disk", isOn: $model.uninstallKeepFiles)
                }
                Button("Uninstall \(plugin.name)") {
                    Task { await model.confirmAndUninstall(plugin, keepFiles: model.uninstallKeepFiles) }
                }
                .ocButton(.danger, fullWidth: true)
                .disabled(model.mutationInFlight)
                .accessibilityIdentifier("openclaw.plugins.uninstall.confirm")
            }
            .navigationTitle("Confirm Uninstall")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.uninstallCandidate = nil } }
            }
        }
    }
}

// MARK: - Capability consent

struct OpenClawPluginConsentSheet: View {
    let prompt: OpenClawPluginsModel.ConsentPrompt
    let onDismiss: () -> Void
    @State private var busy = false

    var body: some View {
        NavigationStack {
            OCPage {
                OCNotice(
                    prompt.widened
                        ? "This plugin requests widened capabilities compared to its previously approved surface."
                        : "Review the capabilities declared by this plugin before enabling it.",
                    tone: .warn,
                    systemImage: "checkmark.shield"
                )
                if let insp = prompt.inspection {
                    declared("Declared Tools", insp.tools)
                    declared("Declared Providers", insp.providers)
                    declared("Declared Channels", insp.channels)
                    declared("Declared MCP Servers", insp.mcpServers)
                }
                Button(busy ? "Approving…" : "Approve & Continue") {
                    busy = true
                    // The sheet closes first, then the approved change runs (its progress shows on the page). A
                    // successful install leaves the plugin page, and a sheet still up on a page being popped would
                    // be presented again by the page underneath.
                    let retry = prompt.retryAction
                    let token = prompt.reviewToken
                    onDismiss()
                    Task { await retry(token) }
                }
                .ocButton(.primary, fullWidth: true)
                .disabled(busy)
                .accessibilityIdentifier("openclaw.plugins.consent.approve")
            }
            .navigationTitle(prompt.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDismiss() } }
            }
        }
    }

    @ViewBuilder private func declared(_ title: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            OCSection(title, count: names.count) {
                OCCard {
                    OCChipFlow { ForEach(names, id: \.self) { OCChip($0, mono: true) } }
                }
            }
        }
    }
}
