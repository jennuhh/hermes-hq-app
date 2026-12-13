// Per-channel detail sheet for OpenClaw Channels, laid out from the look kit: the title block (tile, name, the web's
// one line for the service, status word), Overview facts with Probe and Run setup, one row per account with its
// lifecycle buttons, Issues with their fix, the DM access card, the Nostr profile REST editor and the
// schema-assisted `channels.<id>` JSON config editor. Two columns when the sheet is wider than 640 pt.

import SwiftUI
import UIKit

struct OpenClawChannelDetailSheet: View {
    @Bindable var model: OpenClawChannelsModel
    let channel: OpenClawChannelsModel.ChannelRow
    @Environment(\.dismiss) private var dismiss

    @State private var configDraft = "{}"
    @State private var configBaseHash: String?
    @State private var schemaHelpText: String?
    @State private var loadingConfig = false
    @State private var savingConfig = false
    @State private var localNotice: String?
    @State private var localError: String?
    @State private var width: CGFloat = 0

    // Nostr Profile REST state (`PUT /api/channels/nostr/:accountId/profile` + `POST .../import`)
    @State private var nostrAccountId = "default"
    @State private var nostrName = ""
    @State private var nostrDisplayName = ""
    @State private var nostrAbout = ""
    @State private var nostrPicture = ""
    @State private var nostrBanner = ""
    @State private var nostrWebsite = ""
    @State private var nostrNip05 = ""
    @State private var nostrLud16 = ""
    @State private var nostrBusy = false

    private var channelIssues: [OpenClawChannelsModel.StatusIssueRow] {
        model.issues.filter { $0.channel == channel.id }
    }

    private var twoColumns: Bool { width > 640 }
    private var showsNostr: Bool { channel.id == "nostr" && model.isAdmin }

    /// The web page's one line under each service's name.
    private var subtitle: String {
        switch channel.id.lowercased().filter(\.isLetter) {
        case "discord", "telegram": "Bot status and channel configuration."
        case "googlechat": "Chat API webhook status and channel configuration."
        case "imessage": "macOS bridge status and channel configuration."
        case "signal": "signal-cli status and channel configuration."
        case "slack": "Socket mode status and channel configuration."
        case "whatsapp": "Link WhatsApp Web and monitor connection health."
        case "nostr": "Decentralized DMs via Nostr relays (NIP-04)."
        default: "Channel status and configuration."
        }
    }

    var body: some View {
        NavigationStack {
            OCPage {
                titleBlock
                notices
                if twoColumns {
                    HStack(alignment: .top, spacing: dp(16)) {
                        VStack(alignment: .leading, spacing: dp(16)) {
                            overviewSection
                            issuesSection
                            accessSection
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: dp(16)) {
                            accountsSection
                            nostrSection
                            configSection
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    overviewSection
                    accountsSection
                    issuesSection
                    accessSection
                    nostrSection
                    configSection
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle(channel.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                if let def = channel.defaultAccountId ?? channel.accounts.first?.accountId, !def.isEmpty {
                    nostrAccountId = def
                }
                if model.isAdmin {
                    await loadChannelConfig()
                }
            }
            // Log out is asked for from this sheet, so the question is put here, over it.
            .confirmationDialog(
                "Log out \(model.pendingLogout?.channelLabel ?? "channel")?",
                isPresented: Binding(get: { model.pendingLogout != nil }, set: { if !$0 { model.pendingLogout = nil } }),
                titleVisibility: .visible
            ) {
                if let target = model.pendingLogout {
                    Button("Log Out & Clear Session", role: .destructive) {
                        Task { await model.confirmLogout(target) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This signs out the channel account on your OpenClaw gateway and clears stored credentials.")
            }
        }
    }

    // MARK: Title block and notices

    private var titleBlock: some View {
        let state = model.state(of: channel)
        return HStack(alignment: .center, spacing: dp(12)) {
            OpenClawChannelTile(id: channel.id, label: channel.label, size: 40)
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(channel.label)
                    .font(Font.hq(.title3, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OpenClawChannelStateWord(word: state.word, tone: state.tone)
        }
    }

    @ViewBuilder private var notices: some View {
        if let note = localNotice ?? model.noticeMessage {
            OCNotice(note, tone: .ok)
        }
        if let err = localError ?? model.errorMessage {
            OCNotice(err, tone: .bad)
        }
    }

    // MARK: Overview

    private func yesNo(_ value: Bool) -> String { value ? "Yes" : "No" }

    private var overviewSection: some View {
        OCSection("Overview") {
            OCRows {
                OCRow("Channel ID", value: channel.id, monoValue: true)
                OCRow("Configured", value: yesNo(channel.configured), monoValue: true)
                OCRow("Running", value: yesNo(channel.running), monoValue: true)
                OCRow("Connected", value: yesNo(channel.connected), monoValue: true)
                if channel.linked {
                    OCRow("Linked", value: "Yes", monoValue: true)
                }
                if let health = channel.healthState {
                    OCRow("Health", value: health, monoValue: true)
                }
                if let err = channel.lastError, !err.isEmpty {
                    Text(err)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqRed)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(10))
                }
                overviewButtons
            }
        }
    }

    private var overviewButtons: some View {
        OCFlowLayout(spacing: dp(8)) {
            Button {
                Task { await model.probeSingleChannel(channel.id) }
            } label: {
                if model.busyId == "probe:\(channel.id)" {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Probe", systemImage: "arrow.clockwise")
                }
            }
            .ocButton()
            .disabled(model.busyId != nil)
            .accessibilityLabel("Probe")

            if model.isAdmin {
                Button("Run setup") {
                    dismiss()
                    model.startChannelWizard(channel: channel.id)
                }
                .ocButton()
            }
            if channel.id == "whatsapp" && model.isAdmin {
                Button {
                    dismiss()
                    Task { await model.startWhatsAppQR(accountId: channel.defaultAccountId) }
                } label: {
                    Label(channel.linked ? "Relink QR" : "Show QR", systemImage: "qrcode")
                }
                .ocButton(.outline)
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Accounts

    private var accountsSection: some View {
        OCSection("Accounts", count: channel.accounts.isEmpty ? nil : channel.accounts.count) {
            OCRows {
                if channel.accounts.isEmpty {
                    noAccountsRow
                } else {
                    ForEach(channel.accounts) { acct in
                        accountRow(acct)
                    }
                }
            }
        }
    }

    /// A channel that reports no accounts: one row, with the channel's own Start or Stop and Log out.
    private var noAccountsRow: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Text("No individual channel accounts reported.")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            if channel.configured && model.isAdmin {
                OCFlowLayout(spacing: dp(8)) {
                    if channel.running || channel.connected {
                        Button("Stop") { Task { await model.stop(channel: channel.id) } }
                            .ocButton()
                            .disabled(model.busyId != nil)
                    } else {
                        Button("Start") { Task { await model.start(channel: channel.id) } }
                            .ocButton(.primary)
                            .disabled(model.busyId != nil)
                    }
                    Button("Log out", role: .destructive) {
                        model.requestLogout(channel: channel.id, label: channel.label)
                    }
                    .ocButton(.danger)
                    .disabled(model.busyId != nil)
                }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accountState(_ acct: OpenClawChannelsModel.AccountRow) -> (word: String, tone: OCTone) {
        if acct.connected || acct.running { return ("Running", .ok) }
        if acct.configured { return ("Stopped", .bad) }
        return ("Not configured", .neutral)
    }

    private func accountFacts(_ acct: OpenClawChannelsModel.AccountRow) -> [String] {
        var lines: [String] = []
        if let phone = acct.phoneNumber { lines.append("Phone: \(phone)") }
        if let bot = acct.botUsername { lines.append("Bot: @\(bot)") }
        if let mode = acct.mode ?? acct.dmPolicy { lines.append("Mode / DM policy: \(mode)") }
        var last: [String] = []
        if let probe = acct.probeSummary { last.append("Probe: \(probe)") }
        if let inbound = acct.lastInboundAt {
            let date = Date(timeIntervalSince1970: Double(inbound) / 1000.0)
            last.append("Last inbound \(date.formatted(.relative(presentation: .named)))")
        }
        if !last.isEmpty { lines.append(last.joined(separator: " · ")) }
        return lines
    }

    private func accountRow(_ acct: OpenClawChannelsModel.AccountRow) -> some View {
        let state = accountState(acct)
        return VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(acct.name)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                OpenClawChannelStateWord(word: state.word, tone: state.tone)
            }
            Text("account \(acct.accountId)\(acct.healthState.map { " · \($0)" } ?? "")")
                .font(Font.hqSystem(.caption, design: .monospaced))
                .foregroundStyle(Color.hqLabel2)
                .textSelection(.enabled)
            ForEach(accountFacts(acct), id: \.self) { line in
                Text(line)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let err = acct.lastError {
                Text(err)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqOrange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if model.isAdmin {
                accountButtons(acct).padding(.top, dp(6))
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The account's buttons, on as many lines as they need (they never run off a phone).
    private func accountButtons(_ acct: OpenClawChannelsModel.AccountRow) -> some View {
        OCFlowLayout(spacing: dp(8)) {
            if acct.running || acct.connected {
                Button("Stop") { Task { await model.stop(channel: channel.id, accountId: acct.accountId) } }
                    .ocButton()
                    .disabled(model.busyId != nil)
            } else if acct.configured {
                Button("Start") { Task { await model.start(channel: channel.id, accountId: acct.accountId) } }
                    .ocButton()
                    .disabled(model.busyId != nil)
            }
            if channel.id == "whatsapp" {
                Button {
                    dismiss()
                    Task { await model.startWhatsAppQR(accountId: acct.accountId) }
                } label: {
                    Label(acct.linked ? "Relink QR" : "Show QR", systemImage: "qrcode")
                }
                .ocButton()
            }
            if acct.configured || acct.linked {
                Button("Log out", role: .destructive) {
                    model.requestLogout(channel: channel.id, label: "\(channel.label) (\(acct.name))", accountId: acct.accountId)
                }
                .ocButton(.danger)
                .disabled(model.busyId != nil)
            }
        }
    }

    // MARK: Issues

    @ViewBuilder private var issuesSection: some View {
        if !channelIssues.isEmpty {
            OCSection("Issues", count: channelIssues.count) {
                OCRows {
                    ForEach(channelIssues) { issue in
                        VStack(alignment: .leading, spacing: dp(4)) {
                            Text("\(issue.kind)\(issue.accountId.map { " (account \($0))" } ?? ""): \(issue.message)")
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqOrange)
                                .fixedSize(horizontal: false, vertical: true)
                            if let fix = issue.fix, !fix.isEmpty {
                                Text("Fix: \(fix)")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(12))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    // MARK: DM access

    private var accessSection: some View {
        let pending = model.pendingPairingCount(channel: channel.id)
        return OCSection("DM access") {
            OCRows {
                OCRow("DM access", subtitle: "People must be approved before their direct messages reach the agent.", trailing: {
                    if pending > 0 {
                        OCChip("\(pending) pending", tone: .accent)
                    } else {
                        OCChip("No pending requests")
                    }
                })
                Button("Review requests") {
                    // Back to the page, at DM access requests, filtered to this channel.
                    model.reviewPairing(channel: channel.id)
                    dismiss()
                }
                .ocButton()
                .disabled(!model.canPair)
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(12))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Nostr profile (`PUT /api/channels/nostr/:accountId/profile` & `POST .../import`)

    @ViewBuilder private var nostrSection: some View {
        if showsNostr {
            OCSection("Nostr profile") {
                OCCard(spacing: 12) {
                    nostrField("Account ID", text: $nostrAccountId, plain: true)
                    nostrField("Name", text: $nostrName, plain: false)
                    nostrField("Display Name", text: $nostrDisplayName, plain: false)
                    nostrField("About", text: $nostrAbout, plain: false)
                    nostrField("Picture URL", text: $nostrPicture, plain: true)
                    nostrField("Banner URL", text: $nostrBanner, plain: true)
                    nostrField("Website", text: $nostrWebsite, plain: true)
                    nostrField("NIP-05 Identifier", text: $nostrNip05, plain: true)
                    nostrField("Lightning Address (LUD-16)", text: $nostrLud16, plain: true)
                    OCFlowLayout(spacing: dp(8)) {
                        Button(nostrBusy ? "Saving…" : "Save") {
                            Task { await saveNostrProfile() }
                        }
                        .ocButton(.primary)
                        .disabled(nostrBusy)
                        .accessibilityLabel("Save Nostr profile")

                        Button("Import from Relays") {
                            Task { await importNostrProfile() }
                        }
                        .ocButton()
                        .disabled(nostrBusy)
                    }
                }
            }
        }
    }

    /// One of the profile's fields; `plain` for ids and addresses (no capitals, no corrections).
    @ViewBuilder private func nostrField(_ name: String, text: Binding<String>, plain: Bool) -> some View {
        OCFieldGroup(name) {
            if plain {
                TextField(name, text: text)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .ocField()
            } else {
                TextField(name, text: text)
                    .ocField()
            }
        }
    }

    // MARK: Channel configuration (`channels.<id>`)

    @ViewBuilder private var configSection: some View {
        if model.isAdmin {
            OCSection("Channel configuration") {
                Text("channels.\(channel.id)")
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            } content: {
                if let help = schemaHelpText, !help.isEmpty {
                    OCHint(help).padding(.horizontal, dp(OCLook.on ? 2 : 16))
                }
                if loadingConfig {
                    OCCard {
                        HStack(spacing: dp(10)) {
                            ProgressView().controlSize(.small)
                            Text("Loading…")
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                } else {
                    TextEditor(text: $configDraft)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: dp(160))
                        .padding(.horizontal, dp(8))
                        .padding(.vertical, dp(6))
                        .ocCardBack(.control, fill: OCColor.inset)
                        .accessibilityLabel("Channel configuration")
                    HStack {
                        Spacer(minLength: 0)
                        Button(savingConfig ? "Saving…" : "Save") {
                            Task { await saveChannelConfig() }
                        }
                        .ocButton(.primary)
                        .disabled(savingConfig)
                        .accessibilityLabel("Save channel configuration")
                    }
                }
            }
        }
    }

    private func loadChannelConfig() async {
        loadingConfig = true
        defer { loadingConfig = false }
        if let snap = try? await OpenClawConfigPatcher.fetch(client: model.client) {
            configBaseHash = snap.hash
            let existing = snap.effectiveConfig["channels"]?[channel.id] ?? .object([:])
            if let data = try? existing.encoded(),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                configDraft = String(decoding: pretty, as: UTF8.self)
            }
        }
        if let lookup = try? await model.client.openClawNativeRequest(
            "config.schema.lookup",
            params: .object(["path": .string("channels.\(channel.id)")]),
            timeout: .seconds(10)
        ) {
            schemaHelpText = RosterText.trimmed(lookup["hint"]?["help"]) ?? RosterText.trimmed(lookup["schema"]?["description"])
        }
    }

    private func saveChannelConfig() async {
        localError = nil
        localNotice = nil
        guard let data = configDraft.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
              parsed.object != nil else {
            localError = "Channel config must be a valid JSON object."
            return
        }
        savingConfig = true
        defer { savingConfig = false }
        let patch: JSONValue = .object(["channels": .object([channel.id: parsed])])
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: model.client,
                patchObject: patch,
                note: "channels: update \(channel.id)",
                baseHash: configBaseHash
            )
            localNotice = "Saved channels.\(channel.id) configuration."
            await loadChannelConfig()
            await model.load(probe: false)
        } catch {
            localError = OpenClawErrors.message(for: error)
        }
    }

    private func nostrEndpoint(suffix: String) -> URL? {
        let aid = nostrAccountId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aid.isEmpty, aid != ".", aid != ".." else { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encoded = aid.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return OpenClawDashboardsSupport.resolveSameOriginFrameURL(
            frameUrl: "/api/channels/nostr/\(encoded)/profile\(suffix)",
            gatewayBaseURL: model.account.baseURL
        )
    }

    private func saveNostrProfile() async {
        guard let url = nostrEndpoint(suffix: "") else {
            localError = "Enter a valid Nostr account ID."
            return
        }
        nostrBusy = true
        localError = nil
        localNotice = nil
        defer { nostrBusy = false }

        var payload: [String: String] = [:]
        let fields: [(String, String)] = [
            ("name", nostrName),
            ("displayName", nostrDisplayName),
            ("about", nostrAbout),
            ("picture", nostrPicture),
            ("banner", nostrBanner),
            ("website", nostrWebsite),
            ("nip05", nostrNip05),
            ("lud16", nostrLud16),
        ]
        for (k, v) in fields {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { payload[k] = trimmed }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in model.client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, resp) = try await OpenClawWebSurfacePolicy.noRedirectSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                localError = "Gateway rejected Nostr profile update (HTTP \(code))."
                return
            }
            if let decoded = try? JSONDecoder().decode(JSONValue.self, from: data), decoded["ok"]?.bool == false {
                localError = RosterText.trimmed(decoded["error"]) ?? "Nostr profile save failed."
                return
            }
            localNotice = "Saved Nostr profile for \(nostrAccountId)."
        } catch {
            localError = error.localizedDescription
        }
    }

    private func importNostrProfile() async {
        guard let url = nostrEndpoint(suffix: "/import") else {
            localError = "Enter a valid Nostr account ID."
            return
        }
        nostrBusy = true
        localError = nil
        localNotice = nil
        defer { nostrBusy = false }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in model.client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["autoMerge": true])

        do {
            let (data, resp) = try await OpenClawWebSurfacePolicy.noRedirectSession.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                localError = "Nostr relay import failed (HTTP \(code))."
                return
            }
            if let decoded = try? JSONDecoder().decode(JSONValue.self, from: data) {
                if decoded["ok"]?.bool == false {
                    localError = RosterText.trimmed(decoded["error"]) ?? "Nostr relay import failed."
                    return
                }
                let src = decoded["merged"] ?? decoded["imported"]
                if let obj = src?.object {
                    if let v = obj["name"]?.string { nostrName = v }
                    if let v = obj["displayName"]?.string { nostrDisplayName = v }
                    if let v = obj["about"]?.string { nostrAbout = v }
                    if let v = obj["picture"]?.string { nostrPicture = v }
                    if let v = obj["banner"]?.string { nostrBanner = v }
                    if let v = obj["website"]?.string { nostrWebsite = v }
                    if let v = obj["nip05"]?.string { nostrNip05 = v }
                    if let v = obj["lud16"]?.string { nostrLud16 = v }
                }
            }
            localNotice = "Imported Nostr profile from relays."
        } catch {
            localError = error.localizedDescription
        }
    }
}
