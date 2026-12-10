// OpenClaw-native Channels page, laid out once from the look kit (OpenClawLookKit): Connected channels, Add a
// channel, DM access requests, in the web page's order and words. Fast status load + explicit Probe,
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
    var pairingAccountFilter = ""
    /// Goes up when something asks to see the DM access requests (the banner, a channel's "Review requests").
    var pairingFocusToken = 0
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

    /// The Channel filter's choices: every channel with a waiting request, and every connected channel (so a
    /// channel's "Review requests" can show that nothing waits for it).
    var pairingChannelOptions: [(id: String, label: String)] {
        var seen: Set<String> = []
        var out: [(String, String)] = []
        for req in pairingRequests {
            if seen.insert(req.channel).inserted {
                out.append((req.channel, req.channelLabel))
            }
        }
        for ch in connectedChannels where seen.insert(ch.id).inserted {
            out.append((ch.id, ch.label))
        }
        return out.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    /// The Account filter's choices, inside the picked channel when there is one.
    var pairingAccountOptions: [(id: String, label: String)] {
        var seen: Set<String> = []
        var out: [(String, String)] = []
        for req in pairingRequests where pairingChannelFilter.isEmpty || req.channel == pairingChannelFilter {
            if seen.insert(req.accountId).inserted {
                out.append((req.accountId, req.accountLabel ?? req.accountId))
            }
        }
        for ch in connectedChannels where pairingChannelFilter.isEmpty || ch.id == pairingChannelFilter {
            for acct in ch.accounts where seen.insert(acct.accountId).inserted {
                out.append((acct.accountId, acct.name))
            }
        }
        return out.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    var filteredPairingRequests: [OpenClawChannelsSupport.PairingRequest] {
        pairingRequests.filter { req in
            (pairingChannelFilter.isEmpty || req.channel == pairingChannelFilter)
                && (pairingAccountFilter.isEmpty || req.accountId == pairingAccountFilter)
        }
    }

    func pendingPairingCount(channel: String) -> Int {
        pairingRequests.filter { $0.channel == channel }.count
    }

    /// Drops a filter whose pick is no longer among its choices.
    func tidyPairingFilters() {
        if !pairingChannelFilter.isEmpty && !pairingChannelOptions.contains(where: { $0.id == pairingChannelFilter }) {
            pairingChannelFilter = ""
        }
        if !pairingAccountFilter.isEmpty && !pairingAccountOptions.contains(where: { $0.id == pairingAccountFilter }) {
            pairingAccountFilter = ""
        }
    }

    /// Shows the DM access requests, filtered to one channel when one is given.
    func reviewPairing(channel: String? = nil) {
        if let channel {
            pairingChannelFilter = channel
            pairingAccountFilter = ""
        }
        pairingFocusToken += 1
    }

    /// What is wrong with a channel, in one line: its first issue, else its last error, else an account's.
    func troubleLine(for ch: ChannelRow) -> String? {
        if let issue = issues.first(where: { $0.channel == ch.id }) { return issue.message }
        if let err = ch.lastError, !err.isEmpty { return err }
        return ch.accounts.compactMap(\.lastError).first { !$0.isEmpty }
    }

    func state(of ch: ChannelRow) -> OpenClawChannelState {
        if troubleLine(for: ch) != nil || ch.healthState == "error" { return .attention }
        if ch.connected || ch.running || ch.accounts.contains(where: { $0.connected || $0.running }) { return .running }
        if ch.isConnectedOrConfigured { return .configured }
        return .idle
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
            tidyPairingFilters()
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
            // The web page's result lines.
            let notif = RosterText.trimmed(res["notification"]) ?? "not-requested"
            let boot = RosterText.trimmed(res["commandOwnerBootstrap"]) ?? "not-requested"
            let notifyFailed = notif == "failed"
            let ownerFailed = boot == "unavailable"
            if notifyFailed && ownerFailed {
                noticeMessage = "DM access approved, but requester notification and command-owner setup both failed."
            } else if notifyFailed {
                noticeMessage = "DM access approved, but the requester notification could not be delivered."
            } else if ownerFailed {
                noticeMessage = "DM access approved, but the first command owner could not be configured."
            } else {
                var parts = [boot == "configured" ? "DM access approved and the first command owner was configured." : "DM access approved."]
                if notif == "sent" { parts.append("The requester was notified.") }
                if notif == "unsupported" { parts.append("This channel does not support approval notifications.") }
                if boot == "already-configured" { parts.append("A command owner was already configured.") }
                noticeMessage = parts.joined(separator: " ")
            }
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
            noticeMessage = "DM access request dismissed. The sender can request access again."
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

// MARK: - Shared pieces (the page and the channel sheet)

/// The web page's three status words for a channel.
enum OpenClawChannelState: Equatable {
    case running, configured, attention, idle

    var word: String {
        switch self {
        case .running: "Running"
        case .configured: "Configured"
        case .attention: "Needs attention"
        case .idle: "Not set up"
        }
    }

    var tone: OCTone {
        switch self {
        case .running: .ok
        case .attention: .warn
        case .configured, .idle: .neutral
        }
    }
}

/// A status dot and its word, kept whole at the end of a row.
struct OpenClawChannelStateWord: View {
    var word: String
    var tone: OCTone

    var body: some View {
        HStack(spacing: dp(6)) {
            OCDot(tone)
            Text(word)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A service's square tile: two letters on the service's own colour (no brand logos are bundled). The colours are
/// iOS's own, not the theme's: a tile names a service, and the theme's accent or red on it read as an error.
struct OpenClawChannelTile: View {
    var id: String
    var label: String
    /// The "More channels…" tile: a plus on a quiet square.
    var plus = false
    var size: CGFloat = 36

    /// The services the app knows: their two letters and colour.
    private static let known: [String: (code: String, color: UIColor)] = [
        "telegram": ("TG", .systemBlue),
        "whatsapp": ("WH", .systemGreen),
        "slack": ("SL", .systemPurple),
        "discord": ("DI", .systemIndigo),
        "googlechat": ("GO", .systemTeal),
        "signal": ("SI", .systemBlue),
        "imessage": ("IM", .systemGreen),
        "nostr": ("NO", .systemPurple),
    ]

    /// Any other service: one of four calm colours, by its id.
    private static let others: [UIColor] = [.systemBlue, .systemTeal, .systemIndigo, .systemGray]

    private var service: (code: String, color: UIColor)? {
        Self.known[id.lowercased().filter { $0.isLetter || $0.isNumber }]
    }

    private var code: String {
        if plus { return "+" }
        if let service { return service.code }
        let letters = label.filter(\.isLetter)
        let source = letters.isEmpty ? id : letters
        return String(source.prefix(2)).uppercased()
    }

    private var fill: Color {
        if plus { return Color.hqFill3 }
        if let service { return Color(uiColor: service.color) }
        let sum = id.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 1_000 }
        return Color(uiColor: Self.others[sum % Self.others.count])
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.small), style: .continuous)
        Text(code)
            .font(plus ? Font.hq(.body, weight: .medium) : Font.hqSystem(.caption2, design: .monospaced, weight: .bold))
            .foregroundStyle(plus ? Color.hqLabel2 : Color.white)
            .frame(width: dp(size), height: dp(size))
            .background(fill, in: shape)
            // The plus tile stands off the card: a hairline round its quiet fill.
            .overlay { if plus { shape.strokeBorder(OCColor.strongEdge, lineWidth: HQShape.hairline) } }
            .accessibilityHidden(true)
    }
}

/// A section head's small round icon button (Probe, Refresh): about 30 pt to look at, 44 pt to tap.
private struct OpenClawChannelsRoundIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let side = dp(DeviceWord.isMac ? 26 : 30)
        let reach = dp(DeviceWord.isMac ? 28 : 44)
        configuration.label
            .font(Font.hq(.footnote, weight: .semibold))
            .foregroundStyle(OCLook.on ? Color.hqLabel : OCColor.accentText)
            .frame(width: side, height: side)
            .background(OCColor.inset, in: Circle())
            .overlay { if OCLook.on { Circle().strokeBorder(OCColor.strongEdge, lineWidth: HQShape.hairline) } }
            .frame(width: reach, height: reach)
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// A section's name with its count, a grey line under it and a small control at the right.
struct OpenClawChannelsSectionHead<Trailing: View>: View {
    var title: String
    var count: Int?
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, count: Int? = nil, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.count = count
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                OCLabel(title, count: count)
                if let subtitle { OCHint(subtitle) }
            }
            Spacer(minLength: 0)
            // The control's tap room reaches past the head's own height without spreading the sections apart.
            trailing.padding(.vertical, -dp(DeviceWord.isMac ? 1 : 7)).padding(.trailing, -dp(DeviceWord.isMac ? 1 : 7))
        }
        .padding(.horizontal, dp(OCLook.on ? 2 : 0))
    }
}

extension OpenClawChannelsSectionHead where Trailing == EmptyView {
    init(_ title: String, count: Int? = nil, subtitle: String? = nil) {
        self.init(title, count: count, subtitle: subtitle, trailing: { EmptyView() })
    }
}

/// A channel row's tile, name and one grey (or amber) line.
private struct OpenClawChannelRowWords: View {
    var id: String
    var title: String
    var note: String?
    var noteTone: OCTone = .neutral
    var plus = false
    /// A few grey words beside the name ("· 2 accounts" in a wide pane).
    var titleNote: String?
    /// The row's state on the name's own line, so a long line under it (a channel's trouble) has the row's whole width.
    var state: (word: String, tone: OCTone)?

    var body: some View {
        HStack(alignment: .center, spacing: dp(12)) {
            OpenClawChannelTile(id: id, label: title, plus: plus)
            VStack(alignment: .leading, spacing: dp(2)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(4)) {
                    Text(title)
                        .font(OCLook.rowTitle)
                        .foregroundStyle(Color.hqLabel)
                    if let titleNote, !titleNote.isEmpty {
                        Text("· \(titleNote)")
                            .font(OCLook.rowNote)
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                    }
                    if let state {
                        Spacer(minLength: dp(6))
                        OpenClawChannelStateWord(word: state.word, tone: state.tone)
                    }
                }
                if let note, !note.isEmpty {
                    Text(note)
                        .font(OCLook.rowNote)
                        .foregroundStyle(noteTone == .neutral ? Color.hqLabel2 : noteTone.color)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

private extension View {
    /// A channel row's room inside its card.
    func openClawChannelRowRoom() -> some View {
        padding(.horizontal, dp(16))
            .padding(.vertical, dp(10))
            .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 48 : 56), alignment: .leading)
            .contentShape(Rectangle())
    }
}

private struct OpenClawChannelChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(Font.hq(.footnote, weight: .semibold))
            .foregroundStyle(Color.hqLabel3)
            .accessibilityHidden(true)
    }
}

/// When a time on the wire (ISO text, or a number of milliseconds) is, for "Requested … · Expires …".
private enum OpenClawPairingTime {
    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let number = Double(raw) {
            return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let made = parser.date(from: raw) { return made }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: raw)
    }

    static func relative(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let made = date(raw) else { return raw }
        return made.formatted(.relative(presentation: .numeric))
    }

    static func line(for req: OpenClawChannelsSupport.PairingRequest) -> String? {
        var parts: [String] = []
        if let asked = relative(req.createdAt) { parts.append("Requested \(asked)") }
        if let ends = relative(req.expiresAt) { parts.append("Expires \(ends)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Page

struct OpenClawChannelsView: View {
    @Bindable var model: OpenClawChannelsModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The requests whose "Sender details" are open.
    @State private var openDetails: Set<String> = []

    private static let pairingAnchor = "openclaw.channels.pairing"
    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        ScrollViewReader { proxy in
            page(proxy)
                .onChange(of: model.pairingFocusToken) { _, _ in showPairing(proxy) }
        }
        .refreshable { await model.load(probe: true) }
        .task {
            // 30s DM access auto-poll while the Channels screen is visible.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                if model.canPair && !model.loading {
                    await model.refreshPairingOnly()
                }
            }
        }
        .onChange(of: model.pairingChannelFilter) { _, _ in model.tidyPairingFilters() }
        .toolbar {
            // The quick Refresh (no probe): in the bar on a phone, in the page's head in a wide pane.
            if !wide {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await model.load(probe: false) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(model.loading)
                    .accessibilityLabel("Refresh")
                    .ocBarGlyph()
                }
                .ocBarItem()
            }
        }
        .modifier(OpenClawChannelsSheets(model: model))
    }

    private func showPairing(_ proxy: ScrollViewProxy) {
        if HQMotion.reduced { proxy.scrollTo(Self.pairingAnchor, anchor: .top) } else { withAnimation(.easeOut(duration: HQMotion.move)) { proxy.scrollTo(Self.pairingAnchor, anchor: .top) } }
    }

    private func page(_ proxy: ScrollViewProxy) -> some View {
        OCPage {
            head
            notices
            connectedSection
            addSection
            pairingSection.id(Self.pairingAnchor)
        }
    }

    // MARK: Head and notices

    private var headLine: AttributedString {
        var line = AttributedString("Channels and settings. ")
        var more = AttributedString("Learn more")
        more.link = URL(string: "https://docs.openclaw.ai/channels")
        line.append(more)
        return line
    }

    private var head: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                Text("Channels")
                    .font(Font.hq(DeviceWord.isMac ? .title3 : .title2, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
                Text(headLine)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .tint(OCColor.accentText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if wide {
                Button {
                    Task { await model.load(probe: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .ocButton(iconOnly: true)
                .disabled(model.loading)
                .accessibilityLabel("Refresh")
                .accessibilityIdentifier("openclaw.channels.refresh")
            }
        }
    }

    private var pendingLine: String {
        let count = model.pairingRequests.count
        return count == 1 ? "1 pending DM access request" : "\(count) pending DM access requests"
    }

    private var partialLine: String {
        (["Some channel checks did not finish before the UI budget."] + model.statusWarnings.prefix(3)).joined(separator: "\n")
    }

    private var looseIssues: [OpenClawChannelsModel.StatusIssueRow] {
        model.issues.filter { issue in !model.channels.contains { $0.id == issue.channel } }
    }

    private func looseIssueLine(_ issue: OpenClawChannelsModel.StatusIssueRow) -> String {
        let account = issue.accountId.map { " (account \($0))" } ?? ""
        var line = "\(issue.channel.capitalized)\(account), \(issue.kind): \(issue.message)"
        if let fix = issue.fix, !fix.isEmpty { line += " Fix: \(fix)" }
        return line
    }

    @ViewBuilder private var notices: some View {
        // HQ's own: the requests sit below the fold on a phone, so a banner says they wait.
        if !wide, model.canPair, !model.pairingRequests.isEmpty {
            OCNotice(pendingLine, tone: .accent, systemImage: "exclamationmark.triangle") {
                Button("Review requests") { model.reviewPairing() }
                    .buttonStyle(.plain)
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(OCColor.accentText)
            }
            .accessibilityIdentifier("openclaw.channels.pendingBanner")
        }
        if model.handshake != nil, !model.isAdmin {
            OCNotice("Browsing only. Channel setup requires operator.admin access.", systemImage: "lock")
        }
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad) {
                Button("Retry") { Task { await model.load(probe: false) } }
                    .ocButton()
                    .disabled(model.loading)
            }
        }
        if let pairingError = model.pairingErrorMessage {
            OCNotice(pairingError, tone: .bad)
        }
        if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok)
        }
        if model.partialSnapshot || !model.statusWarnings.isEmpty {
            OCNotice(partialLine, tone: .warn)
        }
        // An issue that belongs to no listed channel (the gateway's own) has no row to sit on.
        ForEach(looseIssues) { issue in
            OCNotice(looseIssueLine(issue), tone: .warn)
        }
    }

    // MARK: Connected channels

    private var firstLoad: Bool { model.loading && model.channels.isEmpty }

    private var probeButton: some View {
        Button {
            Task { await model.load(probe: true) }
        } label: {
            if model.probing {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .buttonStyle(OpenClawChannelsRoundIconStyle())
        .disabled(model.loading)
        .accessibilityLabel("Probe channels")
        .accessibilityIdentifier("openclaw.channels.probe")
    }

    private var connectedSection: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawChannelsSectionHead("Connected channels", count: firstLoad ? nil : model.connectedChannels.count) {
                probeButton
            }
            if firstLoad {
                loadingCard
            } else if model.connectedChannels.isEmpty {
                OCCard {
                    Text("No channels connected yet. Pick one below to get started.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, dp(10))
                }
            } else {
                OCRows {
                    ForEach(model.connectedChannels) { ch in
                        connectedRow(ch)
                    }
                }
            }
        }
    }

    private var loadingCard: some View {
        OCRows {
            Text("Loading OpenClaw channels…")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(12))
            placeholderRow(nameWidth: 120, noteWidth: 210)
            placeholderRow(nameWidth: 90, noteWidth: 180)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading OpenClaw channels…")
    }

    private func placeholderRow(nameWidth: CGFloat, noteWidth: CGFloat) -> some View {
        HStack(spacing: dp(12)) {
            RoundedRectangle(cornerRadius: OCLook.radius(.small), style: .continuous)
                .fill(OCColor.inset)
                .frame(width: dp(36), height: dp(36))
            VStack(alignment: .leading, spacing: dp(8)) {
                Capsule().fill(OCColor.inset).frame(width: dp(nameWidth), height: dp(9))
                Capsule().fill(OCColor.inset).frame(width: dp(noteWidth), height: dp(7))
            }
        }
        .openClawChannelRowRoom()
    }

    /// The account count: beside the name in a wide pane, in the grey line on a phone.
    private func accountCount(_ ch: OpenClawChannelsModel.ChannelRow) -> String? {
        ch.accounts.count > 1 ? "\(ch.accounts.count) accounts" : nil
    }

    private func connectedNote(_ ch: OpenClawChannelsModel.ChannelRow) -> (text: String?, tone: OCTone) {
        let accounts: String? = wide ? nil : accountCount(ch)
        if let trouble = model.troubleLine(for: ch) {
            return ([accounts, trouble].compactMap { $0 }.joined(separator: " · "), .warn)
        }
        var parts: [String] = []
        if wide, let detail = ch.detailLabel, !detail.isEmpty { parts.append(detail) }
        if let accounts { parts.append(accounts) }
        if let inbound = ch.lastInboundAt {
            let date = Date(timeIntervalSince1970: Double(inbound) / 1000.0)
            parts.append("Last message \(date.formatted(.relative(presentation: .named)))")
        }
        if parts.isEmpty, let detail = ch.detailLabel, !detail.isEmpty { parts.append(detail) }
        return (parts.isEmpty ? nil : parts.joined(separator: " · "), .neutral)
    }

    private func connectedRow(_ ch: OpenClawChannelsModel.ChannelRow) -> some View {
        let note = connectedNote(ch)
        let state = model.state(of: ch)
        // On a phone a channel's trouble is a sentence: the state moves up beside the name and the sentence runs the
        // row's width under both (it wrapped in a narrow column beside "Needs attention").
        let stateAbove = !wide && note.tone != .neutral
        return Button {
            model.selectedChannelId = ch.id
        } label: {
            HStack(spacing: dp(10)) {
                OpenClawChannelRowWords(id: ch.id, title: ch.label, note: note.text, noteTone: note.tone,
                                        titleNote: wide ? accountCount(ch) : nil,
                                        state: stateAbove ? (word: state.word, tone: state.tone) : nil)
                if !stateAbove { OpenClawChannelStateWord(word: state.word, tone: state.tone) }
                OpenClawChannelChevron()
            }
            .openClawChannelRowRoom()
        }
        .ocPress()
        .accessibilityIdentifier("openclaw.channels.row.\(ch.id)")
        .contextMenu { rowMenu(ch) }
    }

    /// What the page's old setup rows did, on the row they belong to.
    @ViewBuilder private func rowMenu(_ ch: OpenClawChannelsModel.ChannelRow) -> some View {
        Button {
            model.selectedChannelId = ch.id
        } label: {
            Label("Open details", systemImage: "info.circle")
        }
        Button {
            Task { await model.probeSingleChannel(ch.id) }
        } label: {
            Label("Probe", systemImage: "arrow.clockwise")
        }
        .disabled(model.busyId != nil)
        if model.isAdmin {
            Button {
                model.startChannelWizard(channel: ch.id)
            } label: {
                Label("Run setup", systemImage: "wand.and.stars")
            }
            if ch.id == "whatsapp" {
                Button {
                    Task { await model.startWhatsAppQR(accountId: ch.defaultAccountId) }
                } label: {
                    Label(ch.linked ? "Relink with a QR code" : "Link with a QR code", systemImage: "qrcode")
                }
                .disabled(model.busyId != nil)
            }
        }
    }

    // MARK: Add a channel

    private var addSection: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawChannelsSectionHead("Add a channel", subtitle: "Pick a service and follow the guided setup.")
            OCRows {
                ForEach(model.availableChannels) { ch in
                    addRow(ch)
                }
                moreRow
            }
        }
    }

    private func addRow(_ ch: OpenClawChannelsModel.ChannelRow) -> some View {
        let detail = ch.detailLabel.flatMap { $0.isEmpty ? nil : $0 } ?? "Guided step-by-step setup"
        return HStack(spacing: dp(10)) {
            // The name opens the channel's sheet; only "Set up" starts setup.
            Button {
                model.selectedChannelId = ch.id
            } label: {
                HStack(spacing: dp(10)) {
                    OpenClawChannelRowWords(id: ch.id, title: ch.label, note: detail)
                    if !model.isAdmin { OpenClawChannelChevron() }
                }
            }
            .ocPress()
            .accessibilityIdentifier("openclaw.channels.row.\(ch.id)")
            if model.isAdmin {
                Button("Set up") {
                    model.startChannelWizard(channel: ch.id)
                }
                .ocButton()
                .accessibilityLabel("Set up \(ch.label)")
                .accessibilityIdentifier("openclaw.channels.setup.\(ch.id)")
            }
        }
        .openClawChannelRowRoom()
        .contextMenu { rowMenu(ch) }
    }

    private var moreRow: some View {
        Button {
            model.startChannelWizard()
        } label: {
            HStack(spacing: dp(10)) {
                OpenClawChannelRowWords(id: "more", title: "More channels…",
                                        note: "Browse every available channel, including installable plugins.", plus: true)
                OpenClawChannelChevron()
            }
            .openClawChannelRowRoom()
        }
        .ocPress()
        .disabled(!model.isAdmin)
        .opacity(model.isAdmin ? 1 : 0.56)
        .accessibilityIdentifier("openclaw.channels.more")
    }

    // MARK: DM access requests

    private var pairingSection: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawChannelsSectionHead("DM access requests", count: model.canPair ? model.filteredPairingRequests.count : nil,
                                        subtitle: "Review people waiting to send direct messages to pairing-protected channels.") {
                if model.canPair {
                    Button {
                        Task { await model.refreshPairingOnly() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(OpenClawChannelsRoundIconStyle())
                    .accessibilityLabel("Refresh DM access requests")
                }
            }
            if model.canPair {
                OCRows {
                    pairingFilters
                    ForEach(model.filteredPairingRequests) { req in
                        requestRow(req)
                    }
                    if model.filteredPairingRequests.isEmpty {
                        pairingLine(model.pairingRequests.isEmpty ? "No pending DM access requests." : "No pending requests match these filters.",
                                    centred: true)
                    }
                    if let limits = limitsLine {
                        pairingLine(limits, centred: false)
                    }
                }
            } else {
                OCCard {
                    Text("This connection does not have operator.pairing access, so DM requests cannot be reviewed.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var limitsLine: String? {
        guard let limit = model.pairingPendingLimit else { return nil }
        let holds = "Each channel account can hold up to \(limit) pending requests."
        guard let ttl = model.pairingTtlMs else { return holds }
        return "Requests expire after \(max(1, ttl / 60_000)) minutes. \(holds)"
    }

    private func pairingLine(_ text: String, centred: Bool) -> some View {
        Text(text)
            .font(Font.hq(centred ? .footnote : .caption))
            .foregroundStyle(Color.hqLabel2)
            .multilineTextAlignment(centred ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(centred ? 18 : 11))
    }

    private var channelFilterName: String {
        model.pairingChannelOptions.first { $0.id == model.pairingChannelFilter }?.label ?? "All channels"
    }

    private var accountFilterName: String {
        model.pairingAccountOptions.first { $0.id == model.pairingAccountFilter }?.label ?? "All accounts"
    }

    private var pairingFilters: some View {
        HStack(alignment: .top, spacing: dp(10)) {
            OCFieldGroup("Channel") {
                Menu {
                    Picker("Channel", selection: $model.pairingChannelFilter) {
                        Text("All channels").tag("")
                        ForEach(model.pairingChannelOptions, id: \.id) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                } label: {
                    filterLabel(channelFilterName)
                }
                .accessibilityLabel("Channel")
                .accessibilityValue(channelFilterName)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OCFieldGroup("Account") {
                Menu {
                    Picker("Account", selection: $model.pairingAccountFilter) {
                        Text("All accounts").tag("")
                        ForEach(model.pairingAccountOptions, id: \.id) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                } label: {
                    filterLabel(accountFilterName)
                }
                .accessibilityLabel("Account")
                .accessibilityValue(accountFilterName)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
    }

    private func filterLabel(_ text: String) -> some View {
        HStack(spacing: dp(6)) {
            Text(text).lineLimit(1)
            Spacer(minLength: dp(4))
            Image(systemName: "chevron.down")
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .ocField()
    }

    private func toggleDetails(_ id: String) {
        if openDetails.contains(id) { openDetails.remove(id) } else { openDetails.insert(id) }
    }

    private func requestRow(_ req: OpenClawChannelsSupport.PairingRequest) -> some View {
        let account = req.accountLabel ?? req.accountId
        return VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(req.senderId)
                    .font(Font.hqSystem(.headline, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                OCChip(req.channelLabel, tone: .accent)
            }
            Text("\(req.senderLabel) · account \(account)")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            if let when = OpenClawPairingTime.line(for: req) {
                Text(when)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
            if !req.metadata.isEmpty {
                senderDetails(req)
            }
            HStack(spacing: dp(8)) {
                Button("Approve") {
                    model.beginApprovePairing(req)
                }
                .ocButton(.primary)
                .disabled(model.busyId != nil)
                .accessibilityLabel("Approve \(req.senderId) for \(req.channelLabel), account \(account)")

                Button("Dismiss", role: .destructive) {
                    model.dismissingPairing = req
                }
                .ocButton()
                .disabled(model.busyId != nil)
                .accessibilityLabel("Dismiss \(req.senderId) for \(req.channelLabel), account \(account)")
            }
            .padding(.top, dp(4))
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func senderDetails(_ req: OpenClawChannelsSupport.PairingRequest) -> some View {
        let open = openDetails.contains(req.id)
        Button {
            if HQMotion.reduced { toggleDetails(req.id) } else { withAnimation(.easeOut(duration: HQMotion.fade)) { toggleDetails(req.id) } }
        } label: {
            HStack(spacing: dp(4)) {
                Text("Sender details")
                Image(systemName: "chevron.right")
                    .font(Font.hq(.caption2, weight: .semibold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .font(Font.hq(.caption))
            .foregroundStyle(OCColor.accentText)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? "Open" : "Closed")
        if open {
            VStack(alignment: .leading, spacing: dp(4)) {
                ForEach(req.metadata.keys.sorted(), id: \.self) { key in
                    HStack(alignment: .firstTextBaseline, spacing: dp(10)) {
                        Text(key)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                        Spacer(minLength: 0)
                        Text(req.metadata[key] ?? "")
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.horizontal, dp(10))
            .padding(.vertical, dp(8))
            .ocCardBack(.control, fill: OCColor.inset)
        }
    }
}

// MARK: - Sheets and questions

private struct OpenClawChannelsSheets: ViewModifier {
    @Bindable var model: OpenClawChannelsModel

    func body(content: Content) -> some View {
        content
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
                OpenClawWhatsAppQRSheet(model: model)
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
                OpenClawPairingApproveSheet(model: model, request: req)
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
            } message: {
                Text("This removes the current request but does not block the sender. They can request access again later.")
            }
    }
}

/// Approve DM access: the web's one line of what it does, the request's facts, and the two options.
private struct OpenClawPairingApproveSheet: View {
    @Bindable var model: OpenClawChannelsModel
    let request: OpenClawChannelsSupport.PairingRequest

    var body: some View {
        NavigationStack {
            OCPage {
                Text("This lets the sender talk to the agent in direct messages. It does not grant group access.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
                OCRows {
                    OCRow("Sender ID", value: request.senderId, monoValue: true)
                    OCRow("Identifier field", value: request.senderLabel, monoValue: true)
                    OCRow("Channel", value: request.channelLabel, monoValue: true)
                    OCRow("Account", value: request.accountLabel ?? request.accountId, monoValue: true)
                }
                let ownerHelp = model.isAdmin
                    ? "Command owners can run privileged commands and approve dangerous actions. This option is only available while no owner is configured."
                    : "No command owner is configured. This connection needs operator.admin to assign the first owner."
                let notifyHelp = "This channel does not support approval notifications."
                OCSection(hint: [
                    request.notifySupported ? nil : notifyHelp,
                    !model.commandOwnerConfigured ? ownerHelp : nil,
                ].compactMap { $0 }.joined(separator: " ").nilIfEmpty) {
                    OCRows {
                        if request.notifySupported {
                            OCToggleRow("Notify the requester after approval", isOn: $model.approveNotify)
                        } else {
                            OCRow("Notify the requester after approval", value: "Unavailable")
                                .opacity(0.56)
                                .accessibilityHint(notifyHelp)
                                .help(notifyHelp)
                        }
                        if !model.commandOwnerConfigured {
                            if model.isAdmin {
                                OCToggleRow("Also make this sender the first command owner", isOn: $model.approveBootstrapOwner)
                                    .accessibilityHint(ownerHelp)
                                    .help(ownerHelp)
                            } else {
                                OCRow("Also make this sender the first command owner", value: "Admin only")
                                    .opacity(0.56)
                                    .accessibilityHint(ownerHelp)
                                    .help(ownerHelp)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Approve DM access")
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
}

/// Set up WhatsApp: the code in a white square in a card, with the web's scan help (beside it in a wide sheet, above
/// it on a phone), the live state and "New QR code".
private struct OpenClawWhatsAppQRSheet: View {
    @Bindable var model: OpenClawChannelsModel
    @State private var width: CGFloat = 0

    private var sideBySide: Bool { width > 520 }

    var body: some View {
        NavigationStack {
            OCPage(maxWidth: 640) {
                HStack(alignment: .center, spacing: dp(12)) {
                    OpenClawChannelTile(id: "whatsapp", label: "WhatsApp", size: 40)
                    VStack(alignment: .leading, spacing: dp(2)) {
                        Text("Set up WhatsApp")
                            .font(Font.hq(.title3, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                            .accessibilityAddTraits(.isHeader)
                        Text("Guided channel setup")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                OCCard(spacing: 14) {
                    if sideBySide {
                        HStack(alignment: .center, spacing: dp(20)) {
                            code
                            words
                        }
                    } else {
                        words
                        code.frame(maxWidth: .infinity)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle("WhatsApp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Link later") {
                        Task { await model.closeWhatsAppQR() }
                    }
                }
            }
        }
    }

    @ViewBuilder private var code: some View {
        let side = dp(sideBySide ? 180 : 240)
        Group {
            if let img = model.qrImage {
                Image(uiImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("WhatsApp QR code")
            } else {
                ProgressView()
            }
        }
        .frame(width: side, height: side)
        .padding(dp(12))
        // A QR code is read on white, whatever the theme.
        .background(Color.white, in: RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous))
    }

    private var stateLine: (text: String, tone: OCTone) {
        if model.qrConnected { return ("WhatsApp is linked and ready.", .ok) }
        if model.qrWaiting { return ("Waiting for scan…", .warn) }
        if model.busyId == "whatsapp-qr" { return ("Generating QR code…", .neutral) }
        return (model.qrImage == nil ? "No QR code yet." : "Not waiting for a scan.", .neutral)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Text("Link WhatsApp by scanning the QR code")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            Text("On your phone, open WhatsApp → Settings → Linked devices → Link a device, then scan this code.")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            if let msg = model.qrStatusMessage, !msg.isEmpty {
                Text(msg)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: dp(6)) {
                OCDot(stateLine.tone)
                Text(stateLine.text)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
            .accessibilityElement(children: .combine)
            Button {
                Task { await model.startWhatsAppQR(accountId: model.qrAccountId, forceOverride: true) }
            } label: {
                Label("New QR code", systemImage: "arrow.clockwise")
            }
            .ocButton()
            .disabled(model.busyId != nil)
            .padding(.top, dp(2))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
