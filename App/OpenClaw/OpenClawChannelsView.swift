// OpenClaw-native Channels page: fast status load + explicit Probe, Connected vs Add-a-Channel split,
// full WhatsApp QR `web.login.start` + cancellable `web.login.wait` loop (with channel restart on cancel),
// guided Channel Wizard with WhatsApp QR handoff, full DM Pairing queue (senderId headline, notifySupported,
// bootstrapCommandOwner, metadata, limits, 30s polling, confirmations), and per-channel Detail + Config/Nostr sheets.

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
        // Fast initial load (`probe: false`); explicit Probe button runs full 30s probe.
        page.onAppear = { [weak model] in Task { await model?.load(probe: false) } }
        return page
    }
}

@MainActor @Observable
final class OpenClawChannelsModel {
    struct AccountRow: Identifiable, Hashable {
        var id: String
        var channelId: String
        var accountId: String
        var name: String
        var enabled: Bool
        var configured: Bool
        var linked: Bool
        var running: Bool
        var connected: Bool
        var healthState: String?
        var lastError: String?
        var lastInboundAt: Int?
        var lastOutboundAt: Int?
        var lastProbeAt: Int?
        var lastConnectedAt: Int?
        var mode: String?
        var dmPolicy: String?
        var phoneNumber: String?
        var botUsername: String?
        var probeSummary: String?
        var rawJSON: String?
    }

    struct ChannelRow: Identifiable, Hashable {
        var id: String
        var label: String
        var detailLabel: String?
        var systemImage: String?
        var defaultAccountId: String?
        var configured: Bool
        var linked: Bool
        var running: Bool
        var connected: Bool
        var healthState: String?
        var lastError: String?
        var lastInboundAt: Int?
        var accounts: [AccountRow]

        var isConnectedOrConfigured: Bool {
            configured || linked || running || connected
                || accounts.contains { $0.configured || $0.linked || $0.running || $0.connected }
        }
    }

    struct StatusIssueRow: Identifiable, Hashable {
        var id: String
        var channel: String
        var accountId: String?
        var kind: String
        var message: String
        var fix: String?
    }

    struct LogoutTarget: Identifiable, Hashable {
        var id: String { "\(channel):\(accountId ?? "")" }
        var channel: String
        var channelLabel: String
        var accountId: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var handshake: OpenClawHandshakeInfo?
    var channels: [ChannelRow] = []
    var pairingRequests: [OpenClawChannelsSupport.PairingRequest] = []
    var commandOwnerConfigured = true
    var pairingPendingLimit: Int?
    var pairingTtlMs: Int?
    var pairingChannelFilter = ""
    var issues: [StatusIssueRow] = []
    var partialSnapshot = false
    var statusWarnings: [String] = []

    var loading = false
    var probing = false
    var busyId: String?
    var errorMessage: String?
    var pairingErrorMessage: String?
    var noticeMessage: String?

    // Selection & confirmations
    var selectedChannelId: String?
    var pendingLogout: LogoutTarget?
    var approvingPairing: OpenClawChannelsSupport.PairingRequest?
    var approveNotify = true
    var approveBootstrapOwner = false
    var dismissingPairing: OpenClawChannelsSupport.PairingRequest?

    // WhatsApp QR login (`web.login.start` + cancellable `web.login.wait` loop)
    var showingQR = false
    var qrImage: UIImage?
    var qrDataUrl: String?
    var qrSessionKey: String?
    var qrAccountId: String?
    var qrStatusMessage: String?
    var qrConnected = false
    var qrWaiting = false
    @ObservationIgnored private var qrWasRunningBeforeOpen = false
    @ObservationIgnored private var qrStoppedChannel = false
    @ObservationIgnored private var qrWaitTask: Task<Void, Never>?

    // Guided Channel Wizard (with WhatsApp QR handoff)
    var wizardModel: OpenClawWizardModel?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var isAdmin: Bool { handshake?.hasScope("operator.admin") ?? false }
    var canPair: Bool { handshake?.hasScope("operator.pairing") ?? isAdmin }

    var connectedChannels: [ChannelRow] { channels.filter(\.isConnectedOrConfigured) }
    var availableChannels: [ChannelRow] { channels.filter { !$0.isConnectedOrConfigured } }

    var selectedChannel: ChannelRow? {
        guard let selectedChannelId else { return nil }
        return channels.first { $0.id == selectedChannelId }
    }

    var pairingChannelOptions: [(id: String, label: String)] {
        var seen: Set<String> = []
        var out: [(String, String)] = []
        for req in pairingRequests {
            if seen.insert(req.channel).inserted {
                out.append((req.channel, req.channelLabel))
            }
        }
        return out.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    var filteredPairingRequests: [OpenClawChannelsSupport.PairingRequest] {
        guard !pairingChannelFilter.isEmpty else { return pairingRequests }
        return pairingRequests.filter { $0.channel == pairingChannelFilter }
    }

    func load(probe: Bool = false) async {
        loading = true
        if probe { probing = true }
        errorMessage = nil
        defer {
            loading = false
            probing = false
        }
        handshake = client.openClawHandshakeInfo
        do {
            var params: [String: JSONValue] = ["probe": .bool(probe)]
            if probe { params["timeoutMs"] = .number(30_000) }
            let status = try await client.openClawNativeRequest(
                "channels.status",
                params: .object(params),
                timeout: probe ? .seconds(40) : .seconds(20)
            )
            parseStatus(status)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
        await refreshPairingOnly()
    }

    func refreshPairingOnly() async {
        guard canPair else {
            pairingRequests = []
            pairingErrorMessage = nil
            return
        }
        do {
            let pairing = try await client.openClawNativeRequest("channels.pairing.list", params: .object([:]), timeout: .seconds(15))
            let snap = OpenClawChannelsSupport.parsePairingSnapshot(pairing)
            pairingRequests = snap.requests
            commandOwnerConfigured = snap.commandOwnerConfigured
            pairingPendingLimit = snap.pendingLimit
            pairingTtlMs = snap.ttlMs
            pairingErrorMessage = nil
            if !pairingChannelFilter.isEmpty && !pairingRequests.contains(where: { $0.channel == pairingChannelFilter }) {
                pairingChannelFilter = ""
            }
        } catch {
            pairingErrorMessage = OpenClawErrors.message(for: error)
        }
    }

    func probeSingleChannel(_ channelId: String) async {
        busyId = "probe:\(channelId)"
        errorMessage = nil
        noticeMessage = nil
        defer { busyId = nil }
        do {
            let status = try await client.openClawNativeRequest(
                "channels.status",
                params: .object([
                    "channel": .string(channelId),
                    "probe": .bool(true),
                    "timeoutMs": .number(30_000),
                ]),
                timeout: .seconds(40)
            )
            // Merge updated single-channel snapshot into current list, or full refresh if needed.
            if let existingIdx = channels.firstIndex(where: { $0.id == channelId }) {
                let parsed = parseChannelRows(from: status)
                if let updated = parsed.first(where: { $0.id == channelId }) {
                    channels[existingIdx] = updated
                }
                let updatedIssues = parseIssues(from: status)
                issues.removeAll { $0.channel == channelId }
                issues.append(contentsOf: updatedIssues)
            } else {
                parseStatus(status)
            }
            noticeMessage = "Probed \(channelId.capitalized)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func parseStatus(_ payload: JSONValue) {
        partialSnapshot = payload["partial"]?.bool ?? false
        statusWarnings = (payload["warnings"]?.array ?? []).compactMap { RosterText.trimmed($0) }
        channels = parseChannelRows(from: payload)
        issues = parseIssues(from: payload)
    }

    private func parseChannelRows(from payload: JSONValue) -> [ChannelRow] {
        let order = payload["channelOrder"]?.array?.compactMap(\.string) ?? []
        let labels = payload["channelLabels"]?.object ?? [:]
        let detailLabels = payload["channelDetailLabels"]?.object ?? [:]
        let systemImages = payload["channelSystemImages"]?.object ?? [:]
        let defaultAccounts = payload["channelDefaultAccountId"]?.object ?? [:]
        let summaryMap = payload["channels"]?.object ?? [:]
        let accountsMap = payload["channelAccounts"]?.object ?? [:]

        var metaById: [String: [String: JSONValue]] = [:]
        for item in payload["channelMeta"]?.array ?? [] {
            if let id = RosterText.trimmed(item["id"]), let obj = item.object {
                metaById[id] = obj
            }
        }

        let ids: [String]
        if !order.isEmpty {
            ids = order
        } else {
            let all = Set(summaryMap.keys).union(accountsMap.keys).union(metaById.keys)
            ids = all.sorted()
        }

        return ids.map { cid in
            let summary = summaryMap[cid]?.object ?? [:]
            let meta = metaById[cid] ?? [:]
            let rawAccounts = accountsMap[cid]?.array ?? []
            let acctRows: [AccountRow] = rawAccounts.compactMap { row in
                guard let aid = RosterText.trimmed(row["accountId"]) ?? RosterText.trimmed(row["id"]) else { return nil }
                let probeSummary = Self.summarizeProbe(row["probe"])
                let phone = RosterText.trimmed(row["phoneNumber"]) ?? RosterText.trimmed(row["e164"]) ?? RosterText.trimmed(row["selfE164"])
                let botUser = RosterText.trimmed(row["botUsername"]) ?? RosterText.trimmed(row["probe"]?["bot"]?["username"])
                let rawJSON: String? = {
                    guard let data = try? row.encoded(),
                          let obj = try? JSONSerialization.jsonObject(with: data),
                          let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return nil }
                    return String(decoding: pretty, as: UTF8.self)
                }()
                return AccountRow(
                    id: "\(cid):\(aid)",
                    channelId: cid,
                    accountId: aid,
                    name: RosterText.trimmed(row["name"]) ?? RosterText.trimmed(row["label"]) ?? aid,
                    enabled: row["enabled"]?.bool ?? true,
                    configured: row["configured"]?.bool ?? false,
                    linked: row["linked"]?.bool ?? false,
                    running: row["running"]?.bool ?? false,
                    connected: row["connected"]?.bool ?? false,
                    healthState: RosterText.trimmed(row["healthState"]),
                    lastError: RosterText.trimmed(row["lastError"]),
                    lastInboundAt: row["lastInboundAt"]?.int,
                    lastOutboundAt: row["lastOutboundAt"]?.int,
                    lastProbeAt: row["lastProbeAt"]?.int,
                    lastConnectedAt: row["lastConnectedAt"]?.int,
                    mode: RosterText.trimmed(row["mode"]),
                    dmPolicy: RosterText.trimmed(row["dmPolicy"]),
                    phoneNumber: phone,
                    botUsername: botUser,
                    probeSummary: probeSummary,
                    rawJSON: rawJSON
                )
            }
            let configured = summary["configured"]?.bool ?? acctRows.contains(where: \.configured)
            let linked = summary["linked"]?.bool ?? acctRows.contains(where: \.linked)
            let running = summary["running"]?.bool ?? acctRows.contains(where: \.running)
            let connected = summary["connected"]?.bool ?? acctRows.contains(where: \.connected)
            let healthState = RosterText.trimmed(summary["healthState"]) ?? acctRows.compactMap(\.healthState).first
            let lastError = RosterText.trimmed(summary["lastError"]) ?? acctRows.compactMap(\.lastError).first
            let lastInboundAt = summary["lastInboundAt"]?.int ?? acctRows.compactMap(\.lastInboundAt).max()
            return ChannelRow(
                id: cid,
                label: RosterText.trimmed(labels[cid]) ?? RosterText.trimmed(meta["label"]) ?? cid.capitalized,
                detailLabel: RosterText.trimmed(detailLabels[cid]) ?? RosterText.trimmed(meta["detailLabel"]),
                systemImage: RosterText.trimmed(systemImages[cid]) ?? RosterText.trimmed(meta["systemImage"]),
                defaultAccountId: RosterText.trimmed(defaultAccounts[cid]),
                configured: configured,
                linked: linked,
                running: running,
                connected: connected,
                healthState: healthState,
                lastError: lastError,
                lastInboundAt: lastInboundAt,
                accounts: acctRows
            )
        }
    }

    private func parseIssues(from payload: JSONValue) -> [StatusIssueRow] {
        (payload["statusIssues"]?.array ?? []).enumerated().compactMap { idx, item in
            guard let msg = RosterText.trimmed(item["message"]) else { return nil }
            let ch = RosterText.trimmed(item["channel"]) ?? "gateway"
            let kind = RosterText.trimmed(item["kind"]) ?? "runtime"
            return StatusIssueRow(
                id: "\(idx)-\(ch)-\(kind)",
                channel: ch,
                accountId: RosterText.trimmed(item["accountId"]),
                kind: kind,
                message: msg,
                fix: RosterText.trimmed(item["fix"])
            )
        }
    }

    private static func summarizeProbe(_ probe: JSONValue?) -> String? {
        guard let probe, probe != .null else { return nil }
        if let ok = probe["ok"]?.bool {
            if let err = RosterText.trimmed(probe["error"]) { return ok ? "OK (\(err))" : "Failed: \(err)" }
            if let status = RosterText.trimmed(probe["status"]) { return ok ? "OK · \(status)" : "Failed · \(status)" }
            return ok ? "OK" : "Failed"
        }
        if let msg = RosterText.trimmed(probe["message"]) { return msg }
        return nil
    }

    // MARK: Channel Lifecycle

    func start(channel: String, accountId: String? = nil) async {
        busyId = "\(channel):\(accountId ?? "")"
        noticeMessage = nil
        errorMessage = nil
        defer { busyId = nil }
        var params: [String: JSONValue] = ["channel": .string(channel)]
        if let accountId, !accountId.isEmpty { params["accountId"] = .string(accountId) }
        do {
            let res = try await client.openClawNativeRequest("channels.start", params: .object(params), timeout: .seconds(25))
            if res["started"]?.bool == false {
                let outcome = RosterText.trimmed(res["outcome"]) ?? "not started"
                errorMessage = "\(channel.capitalized) did not start (\(outcome))."
            } else {
                noticeMessage = "Started \(channel.capitalized)."
            }
            await load(probe: false)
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
        if let accountId, !accountId.isEmpty { params["accountId"] = .string(accountId) }
        do {
            let res = try await client.openClawNativeRequest("channels.stop", params: .object(params), timeout: .seconds(25))
            if res["stopped"]?.bool == false {
                errorMessage = "\(channel.capitalized) did not stop."
            } else {
                noticeMessage = "Stopped \(channel.capitalized)."
            }
            await load(probe: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func requestLogout(channel: String, label: String, accountId: String? = nil) {
        pendingLogout = LogoutTarget(channel: channel, channelLabel: label, accountId: accountId)
    }

    func confirmLogout(_ target: LogoutTarget) async {
        pendingLogout = nil
        busyId = "\(target.channel):\(target.accountId ?? "")"
        noticeMessage = nil
        errorMessage = nil
        defer { busyId = nil }
        var params: [String: JSONValue] = ["channel": .string(target.channel)]
        if let accountId = target.accountId, !accountId.isEmpty { params["accountId"] = .string(accountId) }
        do {
            let res = try await client.openClawNativeRequest("channels.logout", params: .object(params), timeout: .seconds(25))
            let cleared = res["cleared"]?.bool ?? false
            if cleared {
                noticeMessage = "Logged out \(target.channelLabel) and cleared credentials."
            } else {
                errorMessage = "Logout ran for \(target.channelLabel), but the gateway reported credentials were not cleared."
            }
            await load(probe: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: DM Pairing

    func beginApprovePairing(_ req: OpenClawChannelsSupport.PairingRequest) {
        approvingPairing = req
        approveNotify = req.notifySupported
        approveBootstrapOwner = false
    }

    func confirmApprovePairing() async {
        guard let req = approvingPairing else { return }
        busyId = req.id
        errorMessage = nil
        noticeMessage = nil
        defer { busyId = nil }
        let params = OpenClawChannelsSupport.buildPairingApproveParams(
            request: req,
            notify: approveNotify,
            bootstrapCommandOwner: approveBootstrapOwner && !commandOwnerConfigured && isAdmin
        )
        do {
            let res = try await client.openClawNativeRequest("channels.pairing.approve", params: params, timeout: .seconds(25))
            approvingPairing = nil
            var parts: [String] = ["Approved \(req.senderId) on \(req.channelLabel)."]
            if let notif = RosterText.trimmed(res["notification"]), notif != "not-requested" {
                switch notif {
                case "sent": parts.append("Notification sent.")
                case "failed": parts.append("Notification delivery failed.")
                case "unsupported": parts.append("Channel does not support approval notifications.")
                default: break
                }
            }
            if let boot = RosterText.trimmed(res["commandOwnerBootstrap"]), boot != "not-requested" {
                switch boot {
                case "configured": parts.append("Configured as command owner.")
                case "already-configured": parts.append("Command owner was already configured.")
                case "unavailable": parts.append("Command owner bootstrap unavailable.")
                default: break
                }
            }
            noticeMessage = parts.joined(separator: " ")
            await refreshPairingOnly()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func confirmDismissPairing(_ req: OpenClawChannelsSupport.PairingRequest) async {
        dismissingPairing = nil
        busyId = req.id
        errorMessage = nil
        noticeMessage = nil
        defer { busyId = nil }
        do {
            _ = try await client.openClawNativeRequest("channels.pairing.dismiss", params: .object([
                "channel": .string(req.channel),
                "accountId": .string(req.accountId),
                "requestId": .string(req.id),
            ]), timeout: .seconds(20))
            noticeMessage = "Dismissed pairing request from \(req.senderId)."
            await refreshPairingOnly()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: WhatsApp QR Login (`web.login.start` + cancellable `web.login.wait` loop)

    func startWhatsAppQR(accountId: String? = nil, forceOverride: Bool? = nil) async {
        qrWaitTask?.cancel()
        qrWaitTask = nil

        let waChannel = channels.first { $0.id == "whatsapp" }
        let resolvedAccountId = accountId ?? waChannel?.defaultAccountId
        let acctSnap = resolvedAccountId.flatMap { aid in waChannel?.accounts.first { $0.accountId == aid } }
        let linked = acctSnap?.linked ?? waChannel?.linked ?? false
        let wasRunning = acctSnap?.running ?? waChannel?.running ?? false

        if !showingQR {
            qrWasRunningBeforeOpen = wasRunning
            qrStoppedChannel = false
        }
        qrAccountId = resolvedAccountId
        qrConnected = false
        qrWaiting = false
        qrImage = nil
        qrDataUrl = nil
        qrSessionKey = nil
        qrStatusMessage = "Requesting WhatsApp QR code…"
        showingQR = true
        busyId = "whatsapp-qr"
        errorMessage = nil
        defer { busyId = nil }

        let params = OpenClawChannelsSupport.buildWhatsAppStartParams(
            accountId: resolvedAccountId,
            linked: linked,
            forceOverride: forceOverride
        )
        do {
            let res = try await client.openClawNativeRequest("web.login.start", params: params, timeout: .seconds(35))
            qrSessionKey = RosterText.trimmed(res["sessionKey"])
            qrStatusMessage = RosterText.trimmed(res["message"]) ?? "Scan this QR code in WhatsApp › Linked Devices."
            let didForce = forceOverride ?? linked
            if let dataUrl = RosterText.trimmed(res["qrDataUrl"]) {
                qrDataUrl = dataUrl
                qrImage = Self.decodeDataURLImage(dataUrl)
                qrStoppedChannel = true
            } else if didForce {
                qrStoppedChannel = true
            }
            if res["connected"]?.bool == true {
                qrConnected = true
                noticeMessage = "WhatsApp linked."
                showingQR = false
                await load(probe: false)
                return
            }
            startWhatsAppWaitLoop()
        } catch {
            qrStatusMessage = OpenClawErrors.message(for: error)
        }
    }

    private func startWhatsAppWaitLoop() {
        qrWaitTask?.cancel()
        qrWaiting = true
        qrWaitTask = Task { [weak self] in
            guard let self else { return }
            defer { self.qrWaiting = false }
            while !Task.isCancelled && self.showingQR && !self.qrConnected {
                let params = OpenClawChannelsSupport.buildWhatsAppWaitParams(
                    accountId: self.qrAccountId,
                    sessionKey: self.qrSessionKey,
                    currentQrDataUrl: self.qrDataUrl,
                    timeoutMs: 120_000
                )
                do {
                    let res = try await self.client.openClawNativeRequest("web.login.wait", params: params, timeout: .seconds(135))
                    guard !Task.isCancelled else { return }
                    if let msg = RosterText.trimmed(res["message"]) {
                        self.qrStatusMessage = msg
                    }
                    if res["connected"]?.bool == true {
                        self.qrConnected = true
                        self.noticeMessage = "WhatsApp linked and started."
                        self.showingQR = false
                        await self.load(probe: false)
                        return
                    }
                    if let nextQr = RosterText.trimmed(res["qrDataUrl"]), nextQr != self.qrDataUrl {
                        self.qrDataUrl = nextQr
                        self.qrImage = Self.decodeDataURLImage(nextQr)
                    } else {
                        // Avoid a tight spin loop if the server returns immediately with `connected: false` and no new QR.
                        try? await Task.sleep(for: .milliseconds(750))
                    }
                } catch is CancellationError {
                    return
                } catch let rpc as RPCError where rpc.isTimeout {
                    // Keep waiting while QR sheet stays open (server will rotate QR or report connected).
                    continue
                } catch {
                    guard !Task.isCancelled else { return }
                    self.qrStatusMessage = OpenClawErrors.message(for: error)
                    return
                }
            }
        }
    }

    func closeWhatsAppQR() async {
        qrWaitTask?.cancel()
        qrWaitTask = nil
        qrWaiting = false
        let shouldRestart = !qrConnected && qrWasRunningBeforeOpen && qrStoppedChannel
        let acctId = qrAccountId
        showingQR = false
        qrWasRunningBeforeOpen = false
        qrStoppedChannel = false
        if shouldRestart {
            var p: [String: JSONValue] = ["channel": .string("whatsapp")]
            if let acctId, !acctId.isEmpty { p["accountId"] = .string(acctId) }
            _ = try? await client.openClawNativeRequest("channels.start", params: .object(p), timeout: .seconds(20))
        }
        await load(probe: false)
    }

    // MARK: Wizard + WhatsApp Handoff

    func startChannelWizard(channel: String? = nil) {
        wizardModel = OpenClawWizardModel(client: client, flow: "channels", channel: channel)
    }

    func handleWizardDismissed(_ completedModel: OpenClawWizardModel) async {
        let succeeded = completedModel.isFinishedWithSuccess
        let handoff = completedModel.handoffAccounts
        wizardModel = nil
        await load(probe: false)
        guard succeeded else { return }
        if let waAccount = handoff.first(where: { RosterText.trimmed($0["channel"])?.lowercased() == "whatsapp" }) {
            let aid = RosterText.trimmed(waAccount["accountId"])
            await startWhatsAppQR(accountId: aid, forceOverride: false)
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
            if model.partialSnapshot || !model.statusWarnings.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Partial channel snapshot", systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote).weight(.semibold))
                            .foregroundStyle(Color.hqOrange)
                        ForEach(Array(model.statusWarnings.prefix(3).enumerated()), id: \.offset) { _, w in
                            Text(w).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
            }

            // Quick Actions
            Section {
                if model.isAdmin {
                    Button {
                        model.startChannelWizard()
                    } label: {
                        Label("Browse & Configure Channels Wizard…", systemImage: "wand.and.stars")
                            .font(Font.hq(.body))
                            .foregroundStyle(Color.hqTint)
                    }
                    Button {
                        Task { await model.startWhatsAppQR() }
                    } label: {
                        let waLinked = model.channels.first(where: { $0.id == "whatsapp" })?.linked == true
                        Label(waLinked ? "Relink WhatsApp via QR Code…" : "Link WhatsApp via QR Code…", systemImage: "qrcode")
                            .font(Font.hq(.body))
                            .foregroundStyle(Color.hqTint)
                    }
                    .disabled(model.busyId != nil)
                } else {
                    Text("Channel configuration requires operator.admin scope.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
            } header: {
                HQSectionLabel { Text("Channel Setup") }
            }

            // DM Pairing Queue
            if model.canPair && (!model.pairingRequests.isEmpty || model.pairingErrorMessage != nil) {
                Section {
                    if let pErr = model.pairingErrorMessage {
                        Label(pErr, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                    if model.pairingChannelOptions.count > 1 {
                        Picker("Channel", selection: $model.pairingChannelFilter) {
                            Text("All Channels").tag("")
                            ForEach(model.pairingChannelOptions, id: \.id) { opt in
                                Text(opt.label).tag(opt.id)
                            }
                        }
                        .font(Font.hq(.footnote))
                    }
                    ForEach(model.filteredPairingRequests) { req in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(req.senderId)
                                    .font(Font.hqSystem(.headline, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text(req.channelLabel)
                                    .font(Font.hq(.caption).weight(.medium))
                                    .foregroundStyle(Color.hqTint)
                            }
                            Text("\(req.senderLabel) · \(req.accountLabel ?? req.accountId)")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                            if let created = req.createdAt ?? req.expiresAt {
                                let expSuffix = req.expiresAt.map { " · expires \($0)" } ?? ""
                                Text("Requested \(created)\(expSuffix)")
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                            if !req.metadata.isEmpty {
                                DisclosureGroup("Sender Details") {
                                    ForEach(req.metadata.keys.sorted(), id: \.self) { k in
                                        HStack {
                                            Text(k).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                            Spacer()
                                            Text(req.metadata[k] ?? "")
                                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                                .foregroundStyle(Color.hqLabel2)
                                        }
                                    }
                                }
                                .font(Font.hq(.caption))
                            }
                            HStack(spacing: 10) {
                                Button("Approve…") {
                                    model.beginApprovePairing(req)
                                }
                                .buttonStyle(.borderedProminent)
                                .font(Font.hq(.caption))
                                .disabled(model.busyId != nil)

                                Button("Dismiss", role: .destructive) {
                                    model.dismissingPairing = req
                                }
                                .buttonStyle(.bordered)
                                .font(Font.hq(.caption))
                                .disabled(model.busyId != nil)
                            }
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    HQSectionLabel { Text("DM Pairing Requests (\(model.filteredPairingRequests.count))") }
                } footer: {
                    if let limit = model.pairingPendingLimit {
                        let ttlText = model.pairingTtlMs.map { " · TTL \(max(1, $0 / 60_000)) min" } ?? ""
                        Text("Limit: up to \(limit) pending per account\(ttlText). Auto-refreshes every 30s.")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }

            // Status Issues
            if !model.issues.isEmpty {
                Section {
                    ForEach(model.issues) { issue in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(issue.channel.capitalized)
                                    .font(Font.hq(.subheadline).weight(.semibold))
                                    .foregroundStyle(Color.hqOrange)
                                if let acct = issue.accountId {
                                    Text(acct).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                }
                                Spacer()
                                Text(issue.kind).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                            Text(issue.message).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                            if let fix = issue.fix, !fix.isEmpty {
                                Text("Fix: \(fix)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HQSectionLabel { Text("Channel Issues (\(model.issues.count))") }
                }
            }

            // Connected & Configured Channels
            Section {
                if model.loading && model.channels.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading OpenClaw channels…")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    }
                } else if model.connectedChannels.isEmpty {
                    Text("No configured channels yet. Set up a channel below.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.connectedChannels) { ch in
                        Button {
                            model.selectedChannelId = ch.id
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(ch.label)
                                            .font(Font.hq(.body).weight(.medium))
                                            .foregroundStyle(Color.hqLabel)
                                        if ch.accounts.count > 1 {
                                            Text("\(ch.accounts.count) accounts")
                                                .font(Font.hq(.caption2))
                                                .foregroundStyle(Color.hqLabel3)
                                        }
                                    }
                                    if let detail = ch.detailLabel, !detail.isEmpty {
                                        Text(detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                    if let err = ch.lastError, !err.isEmpty {
                                        Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed).lineLimit(2)
                                    } else if let inbound = ch.lastInboundAt {
                                        let date = Date(timeIntervalSince1970: Double(inbound) / 1000.0)
                                        Text("Last inbound \(date.formatted(.relative(presentation: .named)))")
                                            .font(Font.hq(.caption2))
                                            .foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                Spacer()
                                statusBadge(ch: ch)
                                Image(systemName: "chevron.right")
                                    .font(Font.hq(.caption).weight(.semibold))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Connected & Configured (\(model.connectedChannels.count))") }
            }

            // Available Channels (Add a Channel)
            if !model.availableChannels.isEmpty {
                Section {
                    ForEach(model.availableChannels) { ch in
                        HStack(spacing: 10) {
                            Button {
                                model.selectedChannelId = ch.id
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ch.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    if let detail = ch.detailLabel, !detail.isEmpty {
                                        Text(detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if model.isAdmin {
                                Button("Set up") {
                                    model.startChannelWizard(channel: ch.id)
                                }
                                .buttonStyle(.bordered)
                                .font(Font.hq(.caption))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HQSectionLabel { Text("Add a Channel") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load(probe: true) }
        .task {
            // 30s DM Pairing auto-poll while the Channels screen is visible.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                if model.canPair && !model.loading {
                    await model.refreshPairingOnly()
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await model.load(probe: true) }
                } label: {
                    if model.probing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Probe").font(Font.hq(.footnote).weight(.medium))
                    }
                }
                .disabled(model.loading)

                Button {
                    Task { await model.load(probe: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.loading)
            }
        }
        .sheet(isPresented: Binding(get: { model.selectedChannelId != nil }, set: { if !$0 { model.selectedChannelId = nil } })) {
            if let ch = model.selectedChannel {
                OpenClawChannelDetailSheet(model: model, channel: ch)
            }
        }
        .sheet(isPresented: Binding(get: { model.showingQR }, set: { next in
            if !next && model.showingQR {
                Task { await model.closeWhatsAppQR() }
            }
        })) {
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
                    if model.qrWaiting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Waiting for scan in WhatsApp › Linked Devices…")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel3)
                        }
                    }
                    Button("Regenerate QR") {
                        Task { await model.startWhatsAppQR(accountId: model.qrAccountId, forceOverride: true) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.busyId != nil)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.hqGroupedPage)
                .navigationTitle("WhatsApp QR Login")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            Task { await model.closeWhatsAppQR() }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.wizardModel != nil }, set: { next in
            if !next, let wm = model.wizardModel {
                Task { await model.handleWizardDismissed(wm) }
            }
        })) {
            if let wm = model.wizardModel {
                OpenClawWizardSheet(model: wm) {
                    Task { await model.handleWizardDismissed(wm) }
                }
            }
        }
        .sheet(item: $model.approvingPairing) { req in
            NavigationStack {
                Form {
                    Section("Approve Sender") {
                        LabeledContent("Sender ID", value: req.senderId)
                        LabeledContent("Identifier Field", value: req.senderLabel)
                        LabeledContent("Channel", value: req.channelLabel)
                        LabeledContent("Account", value: req.accountLabel ?? req.accountId)
                    }
                    Section("Options") {
                        if req.notifySupported {
                            Toggle("Notify sender on channel", isOn: $model.approveNotify)
                        } else {
                            Text("This channel does not support approval notifications.")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                        }
                        if !model.commandOwnerConfigured && model.isAdmin {
                            Toggle("Configure as Command Owner", isOn: $model.approveBootstrapOwner)
                        }
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Approve Pairing")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { model.approvingPairing = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Approve") { Task { await model.confirmApprovePairing() } }
                            .disabled(model.busyId != nil)
                    }
                }
            }
        }
        .confirmationDialog(
            "Dismiss pairing request from \(model.dismissingPairing?.senderId ?? "")?",
            isPresented: Binding(get: { model.dismissingPairing != nil }, set: { if !$0 { model.dismissingPairing = nil } }),
            titleVisibility: .visible
        ) {
            if let req = model.dismissingPairing {
                Button("Dismiss Request", role: .destructive) { Task { await model.confirmDismissPairing(req) } }
            }
            Button("Cancel", role: .cancel) {}
        }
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

    private func statusBadge(ch: OpenClawChannelsModel.ChannelRow) -> some View {
        let (text, color): (String, Color) = if ch.lastError != nil || ch.healthState == "error" {
            ("Attention", Color.hqRed)
        } else if ch.connected {
            ("Connected", Color.hqGreen)
        } else if ch.running {
            ("Running", Color.hqGreen)
        } else if ch.linked {
            ("Linked", Color.hqTint)
        } else if ch.configured {
            ("Stopped", Color.hqOrange)
        } else {
            ("Not Configured", Color.hqLabel3)
        }
        return Text(text)
            .font(Font.hq(.caption).weight(.medium))
            .foregroundStyle(color)
    }
}
