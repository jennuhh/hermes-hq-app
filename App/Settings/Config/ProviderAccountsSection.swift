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

            if !model.readOnly, let account = row.account, account.isPKCE {
                Button {
                    openPKCESignIn(account)
                } label: {
                    Label(account.effectiveSignInLabel, systemImage: "safari")
                }
                .hqRowPadding(4)
                .accessibilityIdentifier("provider-accounts.pkce-signin")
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

            if let account = row.account {
                oauthCardMetadataRows(account)
            }

            if pooled, let configStore {
                strategyRow(store: configStore)
            }
        } header: {
            HQSectionLabel {
                HStack(spacing: dp(8)) {
                    Text("Accounts")
                    if pooled {
                        Text("Auto-Switch")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .textCase(nil)
                            .tracking(0)
                            .foregroundStyle(Color.hqTint)
                            .padding(.horizontal, dp(8))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color.hqTint.opacity(0.12)))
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
        HStack(spacing: dp(12)) {
            Circle()
                .fill(Color(uiColor: .systemGreen))
                .frame(width: dp(8), height: dp(8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(2)) {
                HStack(spacing: dp(6)) {
                    Text(account.detail ?? "Signed In")
                        .foregroundStyle(Color.hqLabel)
                    if account.inherited {
                        Text("Inherited")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqLabel2)
                            .padding(.horizontal, dp(6))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color.hqTint.opacity(0.12)))
                            .accessibilityIdentifier("provider-page.account.inherited")
                    }
                }
                Text(account.inherited
                     ? "Inherited from the default profile on \(HostWord.phrase)"
                     : (account.subtitle ?? "Connected on \(HostWord.phrase)"))
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
            Spacer(minLength: 8)
        }
        .hqRowPadding(4)
        .accessibilityIdentifier("provider-page.account")
    }

    @ViewBuilder
    private func oauthCardMetadataRows(_ account: OAuthProviderRow) -> some View {
        if let notice = account.planNotice {
            Text(notice)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .hqRowPadding(4)
                .accessibilityIdentifier("provider-accounts.plan-notice")
        }
        if account.isSavedModelCompletion {
            Text("OAuth sign-in for \(account.name) has been discontinued. Your saved model configuration remains available via API key.")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .hqRowPadding(4)
                .accessibilityIdentifier("provider-accounts.saved-model-notice")
        }
        if !account.canSignOut, account.connected, let hint = account.disconnectHint {
            Text(hint)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .hqRowPadding(4)
                .accessibilityIdentifier("provider-accounts.disconnect-hint")
        }
        if let url = OAuthURLPolicy.validatedURL(account.connectionsURL) {
            Button {
                guard let safe = OAuthURLPolicy.validatedURL(url.absoluteString) else { return }
                UIApplication.shared.open(safe)
            } label: {
                Label(account.connectionsLabel ?? "Manage Connections", systemImage: "arrow.up.right.square")
            }
            .hqRowPadding(4)
            .accessibilityIdentifier("provider-accounts.connections-url")
        }
        ForEach(account.links) { link in
            if let url = OAuthURLPolicy.validatedURL(link.url) {
                Button {
                    guard let safe = OAuthURLPolicy.validatedURL(url.absoluteString) else { return }
                    UIApplication.shared.open(safe)
                } label: {
                    Label(link.label, systemImage: "link")
                }
                .hqRowPadding(4)
            }
        }
        if !model.readOnly, account.connected, account.canSignOut, account.splitSignOut {
            Button {
                confirmSplitDisconnect(account, mode: "sign_out",
                                       title: "\(account.effectiveSignOutLabel)?",
                                       message: account.signOutConfirm ?? "Sign out on \(HostWord.phrase) without revoking the provider grant.",
                                       action: account.effectiveSignOutLabel)
            } label: {
                Text(account.effectiveSignOutLabel)
                    .foregroundStyle(Color.hqLabel)
            }
            .hqRowPadding(4)
            .accessibilityIdentifier("provider-accounts.split-sign-out")

            Button(role: .destructive) {
                confirmSplitDisconnect(account, mode: "disconnect",
                                       title: "\(account.effectiveDisconnectLabel)?",
                                       message: account.disconnectConfirm ?? "Sign out and revoke the OAuth grant for \(account.name).",
                                       action: account.effectiveDisconnectLabel)
            } label: {
                Text(account.effectiveDisconnectLabel)
            }
            .hqRowPadding(4)
            .accessibilityIdentifier("provider-accounts.split-disconnect")
        }
    }

    private func confirmSplitDisconnect(_ account: OAuthProviderRow, mode: String, title: String, message: String, action: String) {
        TextPrompt.confirm(title: title, message: message, action: action, from: router.presenter) {
            Task { _ = await model.disconnectOAuthAccount(account, mode: mode) }
        }
    }

    private func openPKCESignIn(_ account: OAuthProviderRow) {
        guard let api = model.api ?? router.gatewaySettings?.settingsAPI,
              let host = FailureAlert.topmost(router.presenter) else { return }
        Haptics.play(.selection)
        let sheet = OAuthPKCESignInSheet.make(account: account, api: api) {
            Task {
                await model.loadAccounts()
                await model.refreshPoolsAndCatalog()
            }
        }
        host.present(sheet, animated: true)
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
        HStack(alignment: .center, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                HStack(alignment: .center, spacing: dp(8)) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: dp(8), height: dp(8))
                        .accessibilityHidden(true)
                    Text(item.displayName)
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    Text(item.kindBadge)
                        .font(Font.hq(.caption2, weight: .medium))
                        .foregroundStyle(Color.hqLabel2)
                        .padding(.horizontal, dp(6))
                        .padding(.vertical, dp(2))
                        .background(Capsule().fill(Color.hqFill3))
                    if showActiveBadge && item.isPrimary {
                        Text("Active")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color(uiColor: .systemGreen))
                            .padding(.horizontal, dp(6))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color(uiColor: .systemGreen).opacity(0.12)))
                    }
                    Spacer(minLength: 0)
                }

                Text(removing ? "Removing…" : item.detailLine)
                    .font(Font.hq(.footnote))
                    .monospacedDigit()
                    .foregroundStyle(item.tone == .limited || item.tone == .expired ? dotColor : Color.hqLabel2)
                    .lineLimit(2)
                    .padding(.leading, dp(16))

                if let left = item.leftFraction, !removing {
                    UsageBar(left: left, height: dp(4))
                        .padding(.leading, dp(16))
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
                            VStack(alignment: .leading, spacing: dp(4)) {
                                HQOptionRowLabel(title: option.title, selected: option == selected)
                                Text(option.detail)
                                    .font(Font.hq(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, dp(4))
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
            HStack(spacing: dp(10)) {
                Text(oauthCommand)
                    .font(Font.hqSystem(.footnote, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy") {
                    UIPasteboard.general.string = oauthCommand
                    Haptics.play(.success)
                    HQToast.copied()   // [toast] the one "Copied"
                }
                .hqBorderedButtonStyle(prominent: false)
                .controlSize(.small)
                .accessibilityIdentifier("add-account.copy-command")
            }
            .hqRowPadding(4)

            if let onOpenTerminal {
                Button {
                    Haptics.play(.selection)
                    onOpenTerminal(oauthCommand)
                } label: {
                    HStack(spacing: dp(8)) {
                        Image(systemName: "apple.terminal")
                        Text("Sign In in Terminal")
                            .hqWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, dp(6))
                }
                .hqProminentButtonStyle()
                .accessibilityIdentifier("add-account.run-terminal")
            }
        } header: {
            HQSectionLabel { Text("Sign In via Terminal") }
        } footer: {
            HQSectionFooter {
                Text(onOpenTerminal != nil
                     ? "Opens HQ’s Terminal and runs the sign-in flow automatically. When you finish and close Terminal, the new account appears here right away."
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
                Text("Saved directly in \(providerName)’s rotation on \(HostWord.phrase), never stored in HQ.")
            }
        }

        Section {
            Button {
                submitApiKey()
            } label: {
                HStack(spacing: dp(8)) {
                    if saving { ProgressView().controlSize(.small) }
                    Text(saving ? "Adding Key…" : "Add API Key")
                        .hqWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, dp(6))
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

// MARK: - [v0.23.6] In-App OAuth PKCE Sign-In Sheet (`/start`, `/poll`, `/submit`)

@MainActor
enum OAuthPKCESignInSheet {
    static func make(account: OAuthProviderRow, api: GatewaySettingsAPI, onSignedIn: @escaping () -> Void) -> UINavigationController {
        var dismissAndRun: ((@escaping () -> Void) -> Void)?
        let view = OAuthPKCESignInView(account: account, api: api) {
            dismissAndRun? { onSignedIn() }
        }
        let host = SettingsPageController(title: "\(account.effectiveSignInLabel) — \(account.name)", view)
        let nav = UINavigationController(rootViewController: host)
        let close = UIBarButtonItem.hqClose(action: UIAction { [weak nav] _ in nav?.dismiss(animated: true) })
        close.accessibilityIdentifier = "pkce-signin.close"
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

private struct OAuthPKCESignInView: View {
    let account: OAuthProviderRow
    let api: GatewaySettingsAPI
    let onDone: () -> Void

    @State private var session: OAuthStartSession?
    @State private var code = ""
    @State private var starting = false
    @State private var submitting = false
    @State private var failure: String?
    @State private var completed = false

    var body: some View {
        List {
            if let failure {
                Section {
                    Text(failure)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color(uiColor: .systemRed))
                        .accessibilityIdentifier("pkce-signin.error")
                }
            }

            if starting {
                Section {
                    HStack(spacing: dp(10)) {
                        ProgressView().controlSize(.small)
                        Text("Starting sign-in…")
                            .foregroundStyle(Color.hqLabel2)
                    }
                    .hqRowPadding(4)
                }
            } else if let session {
                Section {
                    if let url = OAuthURLPolicy.validatedURL(session.authURL) {
                        Button {
                            guard let safe = OAuthURLPolicy.validatedURL(url.absoluteString) else { return }
                            UIApplication.shared.open(safe)
                        } label: {
                            Label("Open Sign-In Page in Browser", systemImage: "safari")
                                .hqWeight(.semibold)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, dp(6))
                        }
                        .hqProminentButtonStyle()
                        .accessibilityIdentifier("pkce-signin.open-browser")
                    }
                    if let userCode = session.userCode, !userCode.isEmpty {
                        HStack {
                            Text("Verification Code")
                                .foregroundStyle(Color.hqLabel2)
                            Spacer()
                            Text(userCode)
                                .font(Font.hqMono(.body))
                                .foregroundStyle(Color.hqLabel)
                        }
                        .hqRowPadding(4)
                    }
                } header: {
                    HQSectionLabel { Text("Step 1 · Authorize in Browser") }
                }

                Section {
                    TextField("Paste callback URL or code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(Font.hqMono(.body))
                        .accessibilityIdentifier("pkce-signin.code")
                    Button {
                        submitCode(session)
                    } label: {
                        HStack(spacing: dp(8)) {
                            if submitting { ProgressView().controlSize(.small) }
                            Text(submitting ? "Completing Sign-In…" : "Complete Sign-In")
                                .hqWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, dp(6))
                    }
                    .hqProminentButtonStyle()
                    .disabled(submitting || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("pkce-signin.submit")
                } header: {
                    HQSectionLabel { Text("Step 2 · Finish Sign-In") }
                } footer: {
                    HQSectionFooter {
                        Text("If the browser redirects back to \(HostWord.phrase) automatically, this sheet finishes on its own. Otherwise paste the callback URL or authorization code above.")
                    }
                }
            }
        }
        .settingsList()
        .task {
            await startAndPoll()
        }
        .onDisappear {
            if !completed, let sid = session?.sessionId {
                Task { await api.cancelOAuthLogin(sessionId: sid) }
            }
        }
    }

    private func startAndPoll() async {
        starting = true
        failure = nil
        do {
            let started = try await api.startOAuthLogin(account.id)
            session = started
            starting = false
            if let url = OAuthURLPolicy.validatedURL(started.authURL) {
                _ = await UIApplication.shared.open(url)
            }
            while !Task.isCancelled && !completed {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled && !completed else { break }
                if let poll = try? await api.pollOAuthLogin(account.id, sessionId: started.sessionId) {
                    if poll.isApproved {
                        completed = true
                        Haptics.play(.success)
                        onDone()
                        return
                    }
                    if !poll.isPending {
                        failure = poll.message ?? poll.error ?? "Sign-in did not complete (\(poll.status))."
                        return
                    }
                }
            }
        } catch {
            starting = false
            failure = SettingsErrorText.save(error)
        }
    }

    private func submitCode(_ session: OAuthStartSession) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !submitting else { return }
        submitting = true
        failure = nil
        Task {
            defer { submitting = false }
            do {
                let res = try await api.submitOAuthCode(account.id, sessionId: session.sessionId, code: trimmed)
                if res.isApproved {
                    completed = true
                    Haptics.play(.success)
                    onDone()
                } else {
                    failure = res.message ?? res.error ?? "Sign-in was not accepted (\(res.status))."
                    Haptics.play(.error)
                }
            } catch {
                failure = SettingsErrorText.save(error)
                Haptics.play(.error)
            }
        }
    }
}
