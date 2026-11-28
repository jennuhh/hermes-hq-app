// [credential-pool] Multi-account management inside Settings › Providers › <Provider>:
// lists every pooled account or API key from `GET /api/credentials/pool` merged with live usage from
// `/api/model/options`, lets the user add another Claude/OAuth account (via one-tap in-app Terminal sign-in)
// or backup API key (`POST /api/credentials/pool`), remove entries (`DELETE /api/credentials/pool/{provider}/{index}`),
// and pick how Hermes switches when an account runs out (`credential_pool_strategies.<provider>`).

import SwiftUI
import UIKit

// MARK: - Accounts section inside ProviderPageView

struct ProviderAccountsSection: View {
    let row: ManagedProvider
    let model: ProvidersModel
    let router: SettingsRouter

    @State private var strategySaving = false

    private var poolKey: String { CredentialPoolSupport.poolKey(for: row.id) }
    private var entries: [CredentialPoolEntry] { model.poolEntries(for: row.id) }
    private var usageAccounts: [UsageAccount] { model.usageAccounts(for: row.id) }
    private var accountViews: [CredentialPoolAccountView] {
        CredentialPoolSupport.accountViews(providerId: row.id, entries: entries, usageAccounts: usageAccounts)
    }
    private var configStore: GatewayConfigStore? { router.gatewaySettings?.configStore }
    private var currentStrategy: CredentialPoolStrategy {
        CredentialPoolSupport.strategy(for: row.id, in: configStore?.config)
    }
    private var providerTitle: String { row.name(model.prefs) }
    private var canAddOAuth: Bool { CredentialPoolSupport.supportsOAuthAdd(row.id) }
    private var canAddKey: Bool { CredentialPoolSupport.supportsApiKeyAdd(row.id) }

    /// Shown for non-custom providers that have pooled accounts, support OAuth login, or carry API keys.
    static func shouldShow(for row: ManagedProvider, model: ProvidersModel) -> Bool {
        guard row.endpoint == nil, !model.poolsUnsupported else { return false }
        if !model.poolEntries(for: row.id).isEmpty { return true }
        return CredentialPoolSupport.supportsOAuthAdd(row.id) || !row.keys.isEmpty
    }

    var body: some View {
        let views = accountViews
        let pooled = views.count >= 2
        Section {
            if views.isEmpty {
                if let account = row.account, account.connected {
                    singleAccountFallbackRow(account)
                } else {
                    Text("No accounts added yet.")
                        .foregroundStyle(Color.hqLabel2)
                        .hqRowPadding(4)
                        .accessibilityIdentifier("provider-accounts.empty")
                }
            } else {
                ForEach(views) { item in
                    ProviderAccountRow(
                        item: item,
                        showActiveBadge: pooled,
                        removing: model.removingPoolEntryId == item.entry.id,
                        readOnly: model.readOnly
                    ) {
                        confirmRemove(item)
                    }
                }
            }

            if !model.readOnly, canAddOAuth || canAddKey {
                Button(action: openAddAccount) {
                    if DeviceWord.isMac {
                        MacAddRowLabel(title: addButtonTitle(count: views.count))
                    } else {
                        Label(addButtonTitle(count: views.count), systemImage: "plus")
                    }
                }
                .hqRowPadding(4)
                .accessibilityIdentifier("provider-accounts.add")
            }

            if pooled, let configStore {
                strategyRow(store: configStore)
            }
        } header: {
            HQSectionLabel {
                HStack(spacing: 8) {
                    Text("Accounts")
                    if pooled {
                        Text("Auto-Switch")
                            .font(Font.hq(.caption2).weight(.semibold))
                            .textCase(nil)
                            .tracking(0)
                            .foregroundStyle(Color.hqTint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.hqTint.opacity(0.14)))
                            .accessibilityIdentifier("provider-accounts.auto-switch-badge")
                    }
                }
            }
        } footer: {
            HQSectionFooter {
                Text(CredentialPoolSupport.sectionFooter(providerName: providerTitle, count: views.count, hostPhrase: HostWord.phrase))
                    .accessibilityIdentifier("provider-accounts.footer")
            }
        }
        .task {
            await router.gatewaySettings?.configStore?.load()
        }
    }

    private func addButtonTitle(count: Int) -> String {
        switch count {
        case 0: return "Add Account…"
        case 1: return "Add Backup Account…"
        default: return "Add Another Account…"
        }
    }

    private func singleAccountFallbackRow(_ account: OAuthProviderRow) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color(uiColor: .systemGreen))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.detail ?? "Signed In")
                    .foregroundStyle(Color.hqLabel)
                Text("Connected on \(HostWord.phrase)")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
            Spacer(minLength: 8)
        }
        .hqRowPadding(4)
        .accessibilityIdentifier("provider-page.account")
    }

    @ViewBuilder
    private func strategyRow(store: GatewayConfigStore) -> some View {
        let strategy = currentStrategy
        if DeviceWord.isMac {
            MacFormRow(label: "When an Account Runs Out", trailing: true) {
                MacPopUp(
                    label: "When an Account Runs Out",
                    selection: Binding(
                        get: { currentStrategy },
                        set: { setStrategy($0, store: store) }
                    ),
                    options: CredentialPoolStrategy.allCases
                ) { $0.shortTitle }
            }
            .disabled(model.readOnly)
            .accessibilityIdentifier("provider-accounts.strategy")
        } else {
            ValueRow(title: "When an Account Runs Out", value: strategy.title) {
                router.push(
                    "When an Account Runs Out",
                    ProviderPoolStrategyPicker(
                        providerId: row.id,
                        providerName: providerTitle,
                        store: store,
                        readOnly: model.readOnly
                    )
                )
            }
            .disabled(model.readOnly)
            .accessibilityIdentifier("provider-accounts.strategy")
        }
    }

    private func setStrategy(_ next: CredentialPoolStrategy, store: GatewayConfigStore) {
        guard !model.readOnly else { return }
        Haptics.play(.selection)
        store.set(CredentialPoolSupport.strategyConfigKey(for: row.id), .string(next.rawValue))
        AppLog.note("settings", "credential pool strategy set: \(poolKey)=\(next.rawValue)")
    }

    private func openAddAccount() {
        Haptics.play(.selection)
        guard let host = FailureAlert.topmost(router.presenter) else { return }
        let sheet = AddProviderAccountSheet.make(
            providerId: row.id,
            providerName: providerTitle,
            existingCount: entries.count,
            model: model,
            onOpenTerminal: TerminalHooks.canOpen ? { command in
                TerminalHooks.open(from: host, initialCommand: command) {
                    Task { await model.refreshPoolsAndCatalog() }
                }
            } : nil
        )
        host.present(sheet, animated: true)
    }

    private func confirmRemove(_ item: CredentialPoolAccountView) {
        TextPrompt.confirm(
            title: "Remove \(item.displayName)?",
            message: "Hermes removes this credential from \(providerTitle)’s rotation on \(HostWord.phrase).",
            action: "Remove",
            from: router.presenter
        ) {
            Task {
                await model.removePoolEntry(providerId: row.id, entry: item.entry)
            }
        }
    }
}

// MARK: - Single pooled account row

private struct ProviderAccountRow: View {
    let item: CredentialPoolAccountView
    let showActiveBadge: Bool
    let removing: Bool
    let readOnly: Bool
    let onRemove: () -> Void

    private var dotColor: Color {
        switch item.tone {
        case .ready: Color(uiColor: .systemGreen)
        case .warning, .limited: Color.hqOrange
        case .expired: Color.hqRed
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 7) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(item.displayName)
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    Text(item.kindBadge)
                        .font(Font.hq(.caption2).weight(.medium))
                        .foregroundStyle(Color.hqLabel2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.hqFill3))
                    if showActiveBadge && item.isPrimary {
                        Text("Active")
                            .font(Font.hq(.caption2).weight(.semibold))
                            .foregroundStyle(Color(uiColor: .systemGreen))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color(uiColor: .systemGreen).opacity(0.14)))
                    }
                    Spacer(minLength: 0)
                }

                Text(removing ? "Removing…" : item.detailLine)
                    .font(Font.hq(.footnote))
                    .monospacedDigit()
                    .foregroundStyle(item.tone == .limited || item.tone == .expired ? dotColor : Color.hqLabel2)
                    .lineLimit(2)
                    .padding(.leading, 15)

                if let left = item.leftFraction, !removing {
                    UsageBar(left: left, height: 4)
                        .padding(.leading, 15)
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if DeviceWord.isMac, !readOnly, !removing {
                MacRemoveButton(identifier: "provider-account.remove.\(item.entry.id)", action: onRemove)
            }
        }
        .hqRowPadding(4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !readOnly, !removing {
                Button("Remove", action: onRemove).tint(.red)
            }
        }
        .contextMenu {
            if !readOnly, !removing {
                Button("Remove Account…", systemImage: "trash", role: .destructive, action: onRemove)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayName), \(item.kindBadge), \(item.detailLine)")
        .accessibilityIdentifier("provider-account.\(item.entry.id)")
    }
}

// MARK: - iOS Strategy Picker Page

struct ProviderPoolStrategyPicker: View {
    let providerId: String
    let providerName: String
    let store: GatewayConfigStore
    let readOnly: Bool

    private var selected: CredentialPoolStrategy {
        CredentialPoolSupport.strategy(for: providerId, in: store.config)
    }

    var body: some View {
        List {
            Group {
                ConfigFailureSection(store: store)
                Section {
                    ForEach(CredentialPoolStrategy.allCases) { option in
                        Button {
                            guard !readOnly else { return }
                            Haptics.play(.selection)
                            store.set(CredentialPoolSupport.strategyConfigKey(for: providerId), .string(option.rawValue))
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HQOptionRowLabel(title: option.title, selected: option == selected)
                                Text(option.detail)
                                    .font(Font.hq(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .disabled(readOnly)
                        .accessibilityAddTraits(option == selected ? .isSelected : [])
                        .accessibilityIdentifier("provider-strategy.\(option.rawValue)")
                    }
                } footer: {
                    HQSectionFooter {
                        Text("Hermes uses this rule whenever \(providerName) has two or more accounts. Saved on \(HostWord.phrase).")
                    }
                }
            }.hqMacSettingsRowInsets()
        }
        .settingsList().hqMacSettingsRows()
        .onDisappear { store.flush() }
        .accessibilityIdentifier("provider-strategy.page")
    }
}

// MARK: - Add Account Sheet (Sign In to Another Claude/OAuth Account OR Add Backup API Key)

@MainActor
enum AddProviderAccountSheet {
    static func make(providerId: String,
                     providerName: String,
                     existingCount: Int,
                     model: ProvidersModel,
                     onOpenTerminal: ((String) -> Void)?) -> UIViewController {
        var dismissAndRun: ((@escaping () -> Void) -> Void)?
        let title = existingCount == 0 ? "Add \(providerName) Account" : "Add Backup Account"
        let view = AddProviderAccountView(
            providerId: providerId,
            providerName: providerName,
            model: model,
            onOpenTerminal: onOpenTerminal.map { open in
                { command in dismissAndRun? { open(command) } }
            },
            onDone: { dismissAndRun? {} }
        )
        let host = SettingsPageController(title: title, view)
        let nav = UINavigationController(rootViewController: host)
        let close = UIBarButtonItem.hqClose(action: UIAction { [weak nav] _ in nav?.dismiss(animated: true) })
        close.accessibilityIdentifier = "add-account.close"
        host.navigationItem.hqPlaceClose(close)
        host.navigationItem.largeTitleDisplayMode = .never
        SheetStyle.apply(nav, from: nil)
        dismissAndRun = { [weak nav] next in
            if let nav, nav.presentingViewController != nil {
                nav.dismiss(animated: true, completion: next)
            } else {
                next()
            }
        }
        return nav
    }
}

private struct AddProviderAccountView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case oauth
        case apiKey
        var id: String { rawValue }
    }

    let providerId: String
    let providerName: String
    let model: ProvidersModel
    let onOpenTerminal: ((String) -> Void)?
    let onDone: () -> Void

    private var canOAuth: Bool { CredentialPoolSupport.supportsOAuthAdd(providerId) }
    private var canApiKey: Bool { CredentialPoolSupport.supportsApiKeyAdd(providerId) }
    private var poolKey: String { CredentialPoolSupport.poolKey(for: providerId) }

    @State private var mode: Mode = .oauth
    @State private var label = ""
    @State private var apiKey = ""
    @State private var saving = false
    @State private var failure: String?
    @State private var copied = false

    init(providerId: String, providerName: String, model: ProvidersModel,
         onOpenTerminal: ((String) -> Void)?, onDone: @escaping () -> Void) {
        self.providerId = providerId
        self.providerName = providerName
        self.model = model
        self.onOpenTerminal = onOpenTerminal
        self.onDone = onDone
        let defaultMode: Mode = CredentialPoolSupport.supportsOAuthAdd(providerId) && CredentialPoolSupport.poolKey(for: providerId) != "openrouter"
            ? .oauth : (CredentialPoolSupport.supportsApiKeyAdd(providerId) ? .apiKey : .oauth)
        _mode = State(initialValue: defaultMode)
    }

    private var oauthCommand: String {
        CredentialPoolSupport.oauthAddCommand(provider: providerId, label: label)
    }

    private var keyPlaceholder: String {
        switch poolKey {
        case "anthropic": "sk-ant-api03-..."
        case "openrouter": "sk-or-v1-..."
        case "openai": "sk-..."
        default: "Paste API key"
        }
    }

    var body: some View {
        List {
            Group {
                if let failure {
                    SaveFailureSection(text: failure, detail: nil, retry: nil, dismiss: { self.failure = nil })
                }

                if canOAuth && canApiKey {
                    Section {
                        HQSegmentedPicker("Account Type", options: [
                            (title: CredentialPoolSupport.oauthAccountTitle(for: providerId), value: Mode.oauth),
                            (title: "API Key", value: Mode.apiKey),
                        ], selection: $mode)
                        .hqRowPadding(4)
                        .accessibilityIdentifier("add-account.mode")
                    }
                }

                if mode == .oauth && canOAuth {
                    oauthSections
                } else {
                    apiKeySections
                }
            }.hqMacSettingsRowInsets()
        }
        .settingsList().hqMacSettingsRows()
        .accessibilityIdentifier("add-account.page")
    }

    @ViewBuilder
    private var oauthSections: some View {
        Section {
            TextField("Nickname (e.g. Work, Personal)", text: $label)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .hqRowPadding(4)
                .accessibilityIdentifier("add-account.label")
        } header: {
            HQSectionLabel { Text("Account Name") }
        } footer: {
            HQSectionFooter {
                Text(CredentialPoolSupport.oauthSignInDetail(for: providerId))
            }
        }

        Section {
            HStack(spacing: 10) {
                Text(oauthCommand)
                    .font(Font.hqSystem(.footnote, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "Copied" : "Copy") {
                    UIPasteboard.general.string = oauthCommand
                    Haptics.play(.success)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("add-account.copy-command")
            }
            .hqRowPadding(4)

            if let onOpenTerminal {
                Button {
                    Haptics.play(.selection)
                    onOpenTerminal(oauthCommand)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "apple.terminal")
                        Text("Sign In in Terminal")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .hqProminentButtonStyle()
                .accessibilityIdentifier("add-account.run-terminal")
            }
        } header: {
            HQSectionLabel { Text("Sign In via Terminal") }
        } footer: {
            HQSectionFooter {
                Text(onOpenTerminal != nil
                     ? "Opens Hermes HQ’s Terminal and runs the sign-in flow automatically. When you finish and close Terminal, the new account appears here right away."
                     : "Run this command on \(HostWord.phrase), complete the browser sign-in, then pull to refresh.")
            }
        }
    }

    @ViewBuilder
    private var apiKeySections: some View {
        Section {
            TextField("Label (e.g. Backup API Key)", text: $label)
                .autocorrectionDisabled()
                .hqRowPadding(4)
                .accessibilityIdentifier("add-account.label")
            SecureField(keyPlaceholder, text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(Font.hqSystem(.body, design: .monospaced))
                .hqRowPadding(4)
                .accessibilityIdentifier("add-account.api-key")
        } header: {
            HQSectionLabel { Text("\(providerName) API Key") }
        } footer: {
            HQSectionFooter {
                Text("Saved directly in \(providerName)’s rotation on \(HostWord.phrase), never stored in Hermes HQ.")
            }
        }

        Section {
            Button {
                submitApiKey()
            } label: {
                HStack(spacing: 8) {
                    if saving { ProgressView().controlSize(.small) }
                    Text(saving ? "Adding Key…" : "Add API Key")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .hqProminentButtonStyle()
            .disabled(saving || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("add-account.save-key")
        }
    }

    private func submitApiKey() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !saving else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            if let error = await model.addPoolKey(providerId: providerId, apiKey: key, label: label) {
                failure = error
                Haptics.play(.error)
            } else {
                Haptics.play(.success)
                onDone()
            }
        }
    }
}
