// OpenClaw-native Channels page: channel status, start/stop/logout, status issues, and channel pairing approvals
// backed directly by OpenClaw Protocol v4 RPCs (`channels.status`, `channels.start/stop/logout`, `channels.pairing.*`).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawChannelsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawChannelsModel(client: client, account: account)
        let page = MorePageController(title: "Channels", identifier: "openclaw.channels.page", OpenClawChannelsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load(probe: true) } }
        page.onAppear = { [weak model] in Task { await model?.load(probe: true) } }
        return page
    }
}

@MainActor @Observable
final class OpenClawChannelsModel {
    struct AccountRow: Identifiable, Hashable {
        var id: String
        var channelId: String
        var accountId: String
        var label: String
        var enabled: Bool
        var configured: Bool
        var running: Bool
        var connected: Bool
        var lastError: String?
    }

    struct ChannelRow: Identifiable, Hashable {
        var id: String
        var label: String
        var detailLabel: String?
        var configured: Bool
        var running: Bool
        var connected: Bool
        var lastError: String?
        var accounts: [AccountRow]
    }

    struct PairingRequestRow: Identifiable, Hashable {
        var id: String
        var channel: String
        var channelLabel: String
        var accountId: String
        var senderId: String
        var senderLabel: String
    }

    struct StatusIssueRow: Identifiable, Hashable {
        var id: String
        var channel: String
        var kind: String
        var message: String
        var fix: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var channels: [ChannelRow] = []
    var pairingRequests: [PairingRequestRow] = []
    var issues: [StatusIssueRow] = []
    var loading = false
    var busyId: String?
    var errorMessage: String?
    var noticeMessage: String?

    // WhatsApp QR login & guided Channel Setup wizard
    var qrImage: UIImage?
    var qrStatusMessage: String?
    var showingQR = false
    var wizardModel: OpenClawWizardModel?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load(probe: Bool = false) async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let status = try await client.call("channels.status", .object(["probe": .bool(probe)]), timeout: .seconds(20))
            parseStatus(status)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
        if let pairing = try? await client.call("channels.pairing.list", .object([:]), timeout: .seconds(15)) {
            parsePairing(pairing)
        }
    }

    private func parseStatus(_ payload: JSONValue) {
        let order = payload["channelOrder"]?.array?.compactMap(\.string) ?? []
        let labels = payload["channelLabels"]?.object ?? [:]
        let detailLabels = payload["channelDetailLabels"]?.object ?? [:]
        let summaryMap = payload["channels"]?.object ?? [:]
        let accountsMap = payload["channelAccounts"]?.object ?? [:]

        let ids = order.isEmpty ? Array(summaryMap.keys).sorted() : order
        channels = ids.map { cid in
            let summary = summaryMap[cid]?.object ?? [:]
            let rawAccounts = accountsMap[cid]?.array ?? []
            let acctRows: [AccountRow] = rawAccounts.compactMap { row in
                guard let aid = row["accountId"]?.string ?? row["id"]?.string, !aid.isEmpty else { return nil }
                return AccountRow(
                    id: "\(cid):\(aid)",
                    channelId: cid,
                    accountId: aid,
                    label: row["label"]?.string ?? row["name"]?.string ?? aid,
                    enabled: row["enabled"]?.bool ?? true,
                    configured: row["configured"]?.bool ?? false,
                    running: row["running"]?.bool ?? false,
                    connected: row["connected"]?.bool ?? false,
                    lastError: row["lastError"]?.string
                )
            }
            let configured = summary["configured"]?.bool ?? acctRows.contains(where: \.configured)
            let running = summary["running"]?.bool ?? acctRows.contains(where: \.running)
            let connected = summary["connected"]?.bool ?? acctRows.contains(where: \.connected)
            let lastError = summary["lastError"]?.string ?? acctRows.compactMap(\.lastError).first
            return ChannelRow(
                id: cid,
                label: labels[cid]?.string ?? cid.capitalized,
                detailLabel: detailLabels[cid]?.string,
                configured: configured,
                running: running,
                connected: connected,
                lastError: lastError,
                accounts: acctRows
            )
        }

        issues = (payload["statusIssues"]?.array ?? []).enumerated().compactMap { idx, item in
            guard let msg = item["message"]?.string, !msg.isEmpty else { return nil }
            let ch = item["channel"]?.string ?? "gateway"
            let kind = item["kind"]?.string ?? "runtime"
            return StatusIssueRow(id: "\(idx)-\(ch)-\(kind)", channel: ch, kind: kind, message: msg, fix: item["fix"]?.string)
        }
    }

    private func parsePairing(_ payload: JSONValue) {
        pairingRequests = (payload["requests"]?.array ?? []).compactMap { req in
            guard let reqId = req["requestId"]?.string,
                  let ch = req["channel"]?.string,
                  let aid = req["accountId"]?.string else { return nil }
            return PairingRequestRow(
                id: reqId,
                channel: ch,
                channelLabel: req["channelLabel"]?.string ?? ch.capitalized,
                accountId: aid,
                senderId: req["senderId"]?.string ?? "",
                senderLabel: req["senderLabel"]?.string ?? req["senderId"]?.string ?? "Unknown sender"
            )
        }
    }

    func start(channel: String, accountId: String? = nil) async {
        busyId = "\(channel):\(accountId ?? "")"
        noticeMessage = nil
        errorMessage = nil
        defer { busyId = nil }
        var params: [String: JSONValue] = ["channel": .string(channel)]
        if let accountId { params["accountId"] = .string(accountId) }
        do {
            _ = try await client.call("channels.start", .object(params), timeout: .seconds(20))
            noticeMessage = "Started \(channel.capitalized)."
            await load(probe: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func stop(channel: String, accountId: String? = nil) async {
        busyId = "\(channel):\(accountId ?? "")"
        noticeMessage = nil
        errorMessage = nil
        defer { busyId = nil }
        var params: [String: JSONValue] = ["channel": .string(channel)]
        if let accountId { params["accountId"] = .string(accountId) }
        do {
            _ = try await client.call("channels.stop", .object(params), timeout: .seconds(20))
            noticeMessage = "Stopped \(channel.capitalized)."
            await load(probe: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func logout(channel: String, accountId: String? = nil) async {
        busyId = "\(channel):\(accountId ?? "")"
        noticeMessage = nil
        errorMessage = nil
        defer { busyId = nil }
        var params: [String: JSONValue] = ["channel": .string(channel)]
        if let accountId { params["accountId"] = .string(accountId) }
        do {
            _ = try await client.call("channels.logout", .object(params), timeout: .seconds(20))
            noticeMessage = "Logged out \(channel.capitalized)."
            await load(probe: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func approvePairing(_ req: PairingRequestRow) async {
        busyId = req.id
        errorMessage = nil
        defer { busyId = nil }
        do {
            _ = try await client.call("channels.pairing.approve", .object([
                "channel": .string(req.channel),
                "accountId": .string(req.accountId),
                "requestId": .string(req.id),
                "notify": .bool(true),
            ]), timeout: .seconds(20))
            noticeMessage = "Approved \(req.senderLabel) on \(req.channelLabel)."
            await load(probe: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func dismissPairing(_ req: PairingRequestRow) async {
        busyId = req.id
        errorMessage = nil
        defer { busyId = nil }
        do {
            _ = try await client.call("channels.pairing.dismiss", .object([
                "channel": .string(req.channel),
                "accountId": .string(req.accountId),
                "requestId": .string(req.id),
            ]), timeout: .seconds(20))
            noticeMessage = "Dismissed request from \(req.senderLabel)."
            await load(probe: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func startWhatsAppQR() async {
        busyId = "whatsapp-qr"
        errorMessage = nil
        qrStatusMessage = "Requesting QR code from OpenClaw…"
        qrImage = nil
        showingQR = true
        defer { busyId = nil }
        do {
            let res = try await client.call("web.login.start", .object(["channel": .string("whatsapp"), "force": .bool(true)]), timeout: .seconds(30))
            qrStatusMessage = res["message"]?.string ?? "Scan this QR code in WhatsApp › Linked Devices."
            if let dataUrl = res["qrDataUrl"]?.string {
                qrImage = Self.decodeDataURLImage(dataUrl)
            }
            if res["connected"]?.bool == true {
                noticeMessage = "WhatsApp linked."
                showingQR = false
                await load(probe: true)
            }
        } catch {
            qrStatusMessage = OpenClawErrors.message(for: error)
        }
    }

    static func decodeDataURLImage(_ dataURL: String) -> UIImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let b64 = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }
}

struct OpenClawChannelsView: View {
    @Bindable var model: OpenClawChannelsModel

    var body: some View {
        List {
            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }

            Section {
                Button {
                    model.wizardModel = OpenClawWizardModel(client: model.client, flow: "channels")
                } label: {
                    Label("Add / Configure Channel Wizard…", systemImage: "wand.and.stars")
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqTint)
                }
                Button {
                    Task { await model.startWhatsAppQR() }
                } label: {
                    Label("Link WhatsApp via QR Code…", systemImage: "qrcode")
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqTint)
                }
                .disabled(model.busyId != nil)
            } header: {
                HQSectionLabel { Text("Channel Setup") }
            }

            if !model.pairingRequests.isEmpty {
                Section {
                    ForEach(model.pairingRequests) { req in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(req.senderLabel)
                                    .font(Font.hq(.headline))
                                    .foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text(req.channelLabel)
                                    .font(Font.hq(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                            if !req.senderId.isEmpty, req.senderId != req.senderLabel {
                                Text(req.senderId)
                                    .font(Font.hqSystem(.footnote, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                            HStack(spacing: 10) {
                                Button("Approve") {
                                    Task { await model.approvePairing(req) }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.busyId != nil)

                                Button("Dismiss", role: .destructive) {
                                    Task { await model.dismissPairing(req) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.busyId != nil)
                            }
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    HQSectionLabel { Text("Pairing Requests") }
                }
            }

            if !model.issues.isEmpty {
                Section {
                    ForEach(model.issues) { issue in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(issue.channel.capitalized)
                                    .font(Font.hq(.subheadline).weight(.semibold))
                                    .foregroundStyle(Color.hqOrange)
                                Spacer()
                                Text(issue.kind)
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                            Text(issue.message)
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel)
                            if let fix = issue.fix, !fix.isEmpty {
                                Text(fix)
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HQSectionLabel { Text("Channel Issues") }
                }
            }

            Section {
                if model.loading && model.channels.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Checking OpenClaw channels…")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    }
                } else if model.channels.isEmpty {
                    Text("No channels reported by this OpenClaw gateway.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.channels) { ch in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ch.label)
                                        .font(Font.hq(.body).weight(.medium))
                                        .foregroundStyle(Color.hqLabel)
                                    if let detail = ch.detailLabel, !detail.isEmpty {
                                        Text(detail)
                                            .font(Font.hq(.caption))
                                            .foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                Spacer()
                                statusBadge(configured: ch.configured, running: ch.running, connected: ch.connected, hasError: ch.lastError != nil)
                            }

                            if let err = ch.lastError, !err.isEmpty {
                                Text(err)
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqRed)
                            }

                            if !ch.accounts.isEmpty {
                                ForEach(ch.accounts) { acct in
                                    HStack(spacing: 8) {
                                        Text(acct.label)
                                            .font(Font.hq(.footnote))
                                            .foregroundStyle(Color.hqLabel2)
                                        Spacer()
                                        if acct.running || acct.connected {
                                            Button("Stop") {
                                                Task { await model.stop(channel: ch.id, accountId: acct.accountId) }
                                            }
                                            .font(Font.hq(.caption))
                                            .disabled(model.busyId != nil)
                                        } else if acct.configured {
                                            Button("Start") {
                                                Task { await model.start(channel: ch.id, accountId: acct.accountId) }
                                            }
                                            .font(Font.hq(.caption))
                                            .disabled(model.busyId != nil)
                                        }
                                        if acct.configured {
                                            Button("Logout", role: .destructive) {
                                                Task { await model.logout(channel: ch.id, accountId: acct.accountId) }
                                            }
                                            .font(Font.hq(.caption))
                                            .disabled(model.busyId != nil)
                                        }
                                    }
                                }
                            } else if ch.configured {
                                HStack(spacing: 12) {
                                    if ch.running || ch.connected {
                                        Button("Stop") { Task { await model.stop(channel: ch.id) } }
                                            .font(Font.hq(.footnote))
                                            .disabled(model.busyId != nil)
                                    } else {
                                        Button("Start") { Task { await model.start(channel: ch.id) } }
                                            .font(Font.hq(.footnote))
                                            .disabled(model.busyId != nil)
                                    }
                                    Button("Logout", role: .destructive) { Task { await model.logout(channel: ch.id) } }
                                        .font(Font.hq(.footnote))
                                        .disabled(model.busyId != nil)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } header: {
                HQSectionLabel { Text("Messaging Channels") }
            } footer: {
                Text("Channels are configured on your OpenClaw gateway. Use Gateway Config or Secrets & Env to add new channel tokens.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load(probe: true) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.load(probe: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.loading)
            }
        }
        .sheet(isPresented: $model.showingQR) {
            NavigationStack {
                VStack(spacing: 16) {
                    if let img = model.qrImage {
                        Image(uiImage: img)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 240, height: 240)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        ProgressView()
                    }
                    if let msg = model.qrStatusMessage {
                        Text(msg)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.hqGroupedPage)
                .navigationTitle("WhatsApp QR Login")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            model.showingQR = false
                            Task { await model.load(probe: true) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.wizardModel != nil }, set: { if !$0 { model.wizardModel = nil } })) {
            if let wm = model.wizardModel {
                OpenClawWizardSheet(model: wm) {
                    model.wizardModel = nil
                    Task { await model.load(probe: true) }
                }
            }
        }
    }

    private func statusBadge(configured: Bool, running: Bool, connected: Bool, hasError: Bool) -> some View {
        let (text, color): (String, Color) = if hasError {
            ("Issue", Color.hqRed)
        } else if connected {
            ("Connected", Color.hqGreen)
        } else if running {
            ("Running", Color.hqGreen)
        } else if configured {
            ("Stopped", Color.hqOrange)
        } else {
            ("Not Configured", Color.hqLabel3)
        }
        return Text(text)
            .font(Font.hq(.caption).weight(.medium))
            .foregroundStyle(color)
    }
}
