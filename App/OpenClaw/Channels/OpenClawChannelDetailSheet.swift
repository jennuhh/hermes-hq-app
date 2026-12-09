// Per-channel detail sheet for OpenClaw Channels: status facts, account lifecycle controls,
// schema-assisted `channels.<id>` JSON config editor, and Nostr profile REST editor.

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

    var body: some View {
        NavigationStack {
            List {
                if let n = localNotice {
                    Section {
                        Label(n, systemImage: "checkmark.circle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqGreen)
                    }
                }
                if let e = localError {
                    Section {
                        Label(e, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }

                // Overview & Quick Actions
                Section {
                    LabeledContent("Channel ID", value: channel.id)
                    LabeledContent("Configured", value: channel.configured ? "Yes" : "No")
                    LabeledContent("Running", value: channel.running ? "Yes" : "No")
                    LabeledContent("Connected", value: channel.connected ? "Yes" : "No")
                    if channel.linked {
                        LabeledContent("Linked", value: "Yes")
                    }
                    if let health = channel.healthState {
                        LabeledContent("Health", value: health)
                    }
                    if let err = channel.lastError, !err.isEmpty {
                        Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                    }
                    HStack(spacing: 12) {
                        Button("Probe") {
                            Task { await model.probeSingleChannel(channel.id) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.busyId != nil)

                        if model.isAdmin {
                            Button("Run Setup") {
                                dismiss()
                                model.startChannelWizard(channel: channel.id)
                            }
                            .buttonStyle(.bordered)
                        }
                        if channel.id == "whatsapp" && model.isAdmin {
                            Button(channel.linked ? "Relink QR" : "Show QR") {
                                dismiss()
                                Task { await model.startWhatsAppQR(accountId: channel.defaultAccountId) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    HQSectionLabel { Text("Overview") }
                }

                // Accounts
                Section {
                    if channel.accounts.isEmpty {
                        if channel.configured && model.isAdmin {
                            HStack(spacing: 12) {
                                if channel.running || channel.connected {
                                    Button("Stop") { Task { await model.stop(channel: channel.id) } }
                                        .buttonStyle(.bordered)
                                        .disabled(model.busyId != nil)
                                } else {
                                    Button("Start") { Task { await model.start(channel: channel.id) } }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(model.busyId != nil)
                                }
                                Button("Log Out", role: .destructive) {
                                    model.requestLogout(channel: channel.id, label: channel.label)
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.busyId != nil)
                            }
                        } else {
                            Text("No individual channel accounts reported.")
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    } else {
                        ForEach(channel.accounts) { acct in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(acct.name)
                                        .font(Font.hq(.subheadline).weight(.semibold))
                                        .foregroundStyle(Color.hqLabel)
                                    Spacer()
                                    Text(acct.connected ? "Connected" : (acct.running ? "Running" : (acct.configured ? "Stopped" : "Unconfigured")))
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(acct.connected || acct.running ? Color.hqGreen : Color.hqLabel2)
                                }
                                Text("Account ID: \(acct.accountId)\(acct.healthState.map { " · \($0)" } ?? "")")
                                    .font(Font.hqSystem(.caption2, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel3)
                                if let phone = acct.phoneNumber {
                                    Text("Phone: \(phone)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                if let bot = acct.botUsername {
                                    Text("Bot: @\(bot)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                if let mode = acct.mode ?? acct.dmPolicy {
                                    Text("Mode / DM Policy: \(mode)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                if let probe = acct.probeSummary {
                                    Text("Probe: \(probe)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                if let inbound = acct.lastInboundAt {
                                    let d = Date(timeIntervalSince1970: Double(inbound) / 1000.0)
                                    Text("Last inbound: \(d.formatted(.relative(presentation: .named)))")
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                                if let err = acct.lastError {
                                    Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                                }
                                if model.isAdmin {
                                    HStack(spacing: 10) {
                                        if acct.running || acct.connected {
                                            Button("Stop") { Task { await model.stop(channel: channel.id, accountId: acct.accountId) } }
                                                .buttonStyle(.bordered)
                                                .font(Font.hq(.caption))
                                                .disabled(model.busyId != nil)
                                        } else if acct.configured {
                                            Button("Start") { Task { await model.start(channel: channel.id, accountId: acct.accountId) } }
                                                .buttonStyle(.borderedProminent)
                                                .font(Font.hq(.caption))
                                                .disabled(model.busyId != nil)
                                        }
                                        if channel.id == "whatsapp" {
                                            Button(acct.linked ? "Relink QR" : "Show QR") {
                                                dismiss()
                                                Task { await model.startWhatsAppQR(accountId: acct.accountId) }
                                            }
                                            .buttonStyle(.bordered)
                                            .font(Font.hq(.caption))
                                        }
                                        if acct.configured || acct.linked {
                                            Button("Log Out", role: .destructive) {
                                                model.requestLogout(channel: channel.id, label: "\(channel.label) (\(acct.name))", accountId: acct.accountId)
                                            }
                                            .buttonStyle(.bordered)
                                            .font(Font.hq(.caption))
                                            .disabled(model.busyId != nil)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Accounts") }
                }

                // Channel-filtered Issues
                if !channelIssues.isEmpty {
                    Section {
                        ForEach(channelIssues) { issue in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(issue.kind): \(issue.message)")
                                    .font(Font.hq(.footnote))
                                    .foregroundStyle(Color.hqOrange)
                                if let fix = issue.fix {
                                    Text("Fix: \(fix)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                        }
                    } header: {
                        HQSectionLabel { Text("Issues") }
                    }
                }

                // Nostr Profile REST Editor (`PUT /api/channels/nostr/:accountId/profile` & `POST .../import`)
                if channel.id == "nostr" && model.isAdmin {
                    Section {
                        TextField("Account ID", text: $nostrAccountId)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Name", text: $nostrName)
                        TextField("Display Name", text: $nostrDisplayName)
                        TextField("About", text: $nostrAbout)
                        TextField("Picture URL", text: $nostrPicture)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Banner URL", text: $nostrBanner)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Website", text: $nostrWebsite)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("NIP-05 Identifier", text: $nostrNip05)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Lightning Address (LUD-16)", text: $nostrLud16)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        HStack(spacing: 12) {
                            Button(nostrBusy ? "Saving…" : "Save Nostr Profile") {
                                Task { await saveNostrProfile() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(nostrBusy)

                            Button("Import from Relays") {
                                Task { await importNostrProfile() }
                            }
                            .buttonStyle(.bordered)
                            .disabled(nostrBusy)
                        }
                    } header: {
                        HQSectionLabel { Text("Nostr Profile") }
                    }
                }

                // Schema-assisted `channels.<id>` Config Editor
                if model.isAdmin {
                    Section {
                        if let help = schemaHelpText, !help.isEmpty {
                            Text(help)
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                        }
                        if loadingConfig {
                            ProgressView("Loading channels.\(channel.id) config…")
                        } else {
                            TextEditor(text: $configDraft)
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .frame(minHeight: 160)
                            Button(savingConfig ? "Saving…" : "Save channels.\(channel.id) Config") {
                                Task { await saveChannelConfig() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(savingConfig)
                        }
                    } header: {
                        HQSectionLabel { Text("Channel Configuration (channels.\(channel.id))") }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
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
        guard !aid.isEmpty else { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encoded = aid.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "/api/channels/nostr/\(encoded)/profile\(suffix)", relativeTo: model.account.baseURL)?.absoluteURL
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
            let (data, resp) = try await URLSession.shared.data(for: req)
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
            let (data, resp) = try await URLSession.shared.data(for: req)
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
