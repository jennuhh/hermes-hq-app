// [openclaw-look] Devices & Status › Devices: every phone, Mac and node paired with the gateway in one "Paired
// devices" card, as on OpenClaw's own Devices page. A device and its node are one row (matched by id); requests
// waiting for approval sit at the top; older pairings of the same machine fold under its newest one.

import SwiftUI
import UIKit

struct OpenClawDevicesTab: View {
    @Bindable var model: OpenClawGatewayControlModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var confirmCleanup = false
    @State private var rejecting: OpenClawGatewayControlModel.PendingDevice?
    @State private var removing: OpenClawGatewayControlModel.DeviceEntry?
    @State private var tokenAction: OpenClawDeviceTokenAction?
    @State private var openOlder: Set<String> = []

    private var wide: Bool { sizeClass == .regular }
    private var pending: [OpenClawGatewayControlModel.PendingDevice] { model.pendingDevices + model.pendingNodes }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(wide ? 16 : 14)) {
            if !model.isAdmin {
                OCNotice("Generating setup codes requires operator.admin scope.", tone: .warn, systemImage: "lock")
            }
            if !model.canPair {
                OCNotice("Browsing only. Device changes require operator.pairing access.")
            }
            header
            inventory
            approvalsLink
        }
        .confirmationDialog(
            model.staleEntries.count == 1 ? "Remove 1 stale pairing?" : "Remove \(model.staleEntries.count) stale pairings?",
            isPresented: $confirmCleanup,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { Task { await model.removeStaleEntries() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Affected clients re-pair silently on their next connection.")
        }
        .confirmationDialog(
            rejecting?.isNode == true ? "Reject this node pairing request?" : "Reject this device pairing request?",
            isPresented: Binding(get: { rejecting != nil }, set: { if !$0 { rejecting = nil } }),
            titleVisibility: .visible
        ) {
            if let request = rejecting {
                Button("Reject", role: .destructive) {
                    rejecting = nil
                    Task { if request.isNode { await model.rejectNode(request) } else { await model.rejectDevice(request) } }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The client must send a new pairing request before it can connect.")
        }
        .confirmationDialog(
            "Remove \(removing?.name ?? "this device")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            if let entry = removing {
                Button("Remove", role: .destructive) {
                    removing = nil
                    Task { await model.removeEntry(entry) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device must pair again before it can reconnect.")
        }
        .confirmationDialog(
            tokenAction?.title ?? "",
            isPresented: Binding(get: { tokenAction != nil }, set: { if !$0 { tokenAction = nil } }),
            titleVisibility: .visible
        ) {
            if let action = tokenAction {
                Button(action.revokes ? "Revoke" : "Rotate", role: .destructive) {
                    tokenAction = nil
                    Task {
                        if action.revokes {
                            await model.revokeDeviceToken(action.device, role: action.role)
                        } else {
                            await model.rotateDeviceToken(action.device, role: action.role)
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(tokenAction?.message ?? "")
        }
    }

    // MARK: Header (count line, Clean up, Pair device)

    private var countLine: String {
        let entries = model.allEntries
        var parts = ["\(entries.filter(\.connected).count) of \(entries.count) connected"]
        if !pending.isEmpty { parts.append("\(pending.count) awaiting approval") }
        if model.presenceCount > 0 {
            parts.append(model.presenceCount == 1 ? "1 live connection" : "\(model.presenceCount) live connections")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var header: some View {
        let title = VStack(alignment: .leading, spacing: dp(2)) {
            OCLabel("Paired devices")
            OCHint(countLine)
        }
        if wide {
            HStack(alignment: .center, spacing: dp(8)) {
                title
                Spacer(minLength: dp(8))
                headerButtons
            }
        } else {
            title
            HStack(spacing: dp(8)) { headerButtons }
        }
    }

    @ViewBuilder
    private var headerButtons: some View {
        let stale = model.staleEntries.count
        if stale > 0 {
            Button {
                confirmCleanup = true
            } label: {
                Label("Clean up \(stale) stale", systemImage: "trash")
            }
            .ocButton(.danger, fullWidth: !wide)
            .disabled(!model.canPair || model.busy)
            .accessibilityIdentifier("openclaw.devices.cleanup")
        }
        Button {
            model.showingSetupQR = true
        } label: {
            Label("Pair device", systemImage: "plus")
        }
        .ocButton(fullWidth: !wide)
        .disabled(!model.isAdmin || model.busy)
        .accessibilityIdentifier("openclaw.devices.pair")
    }

    // MARK: The one card

    @ViewBuilder
    private var inventory: some View {
        let groups = model.deviceGroups
        let gateway = model.gatewayPresence
        if groups.isEmpty && gateway == nil && pending.isEmpty {
            OCCard {
                if model.loading {
                    HStack(spacing: dp(8)) {
                        ProgressView().controlSize(.small)
                        Text("Loading devices…").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    }
                } else {
                    OCEmpty("No paired devices.")
                }
            }
        } else {
            OCRows {
                ForEach(pending) { request in
                    OpenClawPendingDeviceRow(
                        request: request,
                        note: pendingNote(request),
                        wide: wide,
                        enabled: model.canPair && !model.busy,
                        onApprove: { Task { if request.isNode { await model.approveNode(request) } else { await model.approveDevice(request) } } },
                        onReject: { rejecting = request }
                    )
                }
                if let gateway {
                    OpenClawGatewayDeviceRow(model: model, presence: gateway, wide: wide)
                }
                ForEach(groups) { group in
                    row(group.primary)
                    if !group.duplicates.isEmpty {
                        olderPairings(group)
                    }
                }
            }
        }
    }

    private func row(_ entry: OpenClawGatewayControlModel.DeviceEntry) -> some View {
        OpenClawDeviceRow(
            model: model,
            entry: entry,
            wide: wide,
            onRemove: { removing = entry },
            onToken: { tokenAction = $0 }
        )
    }

    private func olderPairings(_ group: OpenClawGatewayControlModel.DeviceGroup) -> some View {
        let open = Binding(
            get: { openOlder.contains(group.id) },
            set: { if $0 { openOlder.insert(group.id) } else { openOlder.remove(group.id) } }
        )
        let count = group.duplicates.count
        return VStack(alignment: .leading, spacing: 0) {
            OpenClawGatewayDisclosure(
                title: count == 1 ? "1 older pairing of \(group.name)" : "\(count) older pairings of \(group.name)",
                isOpen: open
            )
            .padding(.leading, dp(60))
            .padding(.trailing, dp(16))
            .padding(.vertical, dp(4))
            if open.wrappedValue {
                ForEach(group.duplicates) { entry in
                    OCDivider().padding(.leading, dp(16))
                    row(entry)
                }
            }
        }
    }

    /// Why a request is waiting, in the web page's words.
    private func pendingNote(_ request: OpenClawGatewayControlModel.PendingDevice) -> String {
        guard !request.isNode else { return "new node pairing request" }
        guard let id = request.deviceId, let known = model.pairedDevices.first(where: { $0.id == id }) else {
            return "new device pairing request"
        }
        if !Set(request.roles).isSubset(of: Set(known.roles)) { return "role upgrade requires approval" }
        if !Set(request.scopes).isSubset(of: Set(known.scopes)) { return "scope upgrade requires approval" }
        return "reconnect details changed; approval required"
    }

    // MARK: Approvals link

    private var approvalsLink: some View {
        OCRows {
            Button {
                model.openApprovals()
            } label: {
                OCRow(
                    "Exec approvals and node binding",
                    subtitle: "Allowlist and approval policy for exec host=gateway/node. HQ edits these on its Approvals page.",
                    value: wide ? "Open Approvals" : nil,
                    chevron: true
                )
            }
            .ocPress()
            .accessibilityIdentifier("openclaw.devices.approvals")
            .accessibilityHint("Opens the Approvals page")
        }
    }
}

/// A token change waiting for its confirm.
struct OpenClawDeviceTokenAction: Identifiable {
    var device: OpenClawGatewayControlModel.PairedDevice
    var role: String
    var revokes: Bool

    var id: String { "\(device.id)|\(role)|\(revokes)" }

    var title: String {
        revokes ? "Revoke the \(role) token?" : "Rotate \(role) token for \(device.label)?"
    }

    var message: String {
        if revokes { return "This token stops working immediately and cannot be restored." }
        if device.isSelf && role == "operator" {
            return "The gateway will briefly disconnect this session and reconnect with the newly saved token."
        }
        return "The previous token for this role will be invalidated immediately."
    }
}

// MARK: - Row pieces

/// A platform word as Apple and the web page write it ("macos 27.0" -> "macOS 27.0", "ipados" -> "iPadOS").
enum OpenClawPlatformName {
    private static let names: [String: String] = [
        "macos": "macOS", "ios": "iOS", "ipados": "iPadOS", "watchos": "watchOS",
        "visionos": "visionOS", "tvos": "tvOS", "linux": "Linux", "windows": "Windows", "win32": "Windows",
        "android": "Android",
    ]

    static func pretty(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        var words = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if let name = names[words[0].lowercased()] { words[0] = name }
        return words.joined(separator: " ")
    }
}

/// The square at the start of a row with the machine's glyph.
private struct OpenClawDeviceTile: View {
    var systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(Font.hq(.subheadline))
            .foregroundStyle(Color.hqLabel2)
            .frame(width: dp(32), height: dp(32))
            .ocCardBack(.small, fill: OCColor.inset)
            .accessibilityHidden(true)
    }

    static func symbol(platform: String?, family: String?, model: String?) -> String {
        let text = [platform, family, model].compactMap { $0?.lowercased() }.joined(separator: " ")
        if text.contains("ipad") { return "ipad" }
        if text.contains("iphone") || text.contains("ios") || text.contains("android") { return "iphone" }
        if text.contains("watch") { return "applewatch" }
        if text.contains("macmini") || text.contains("mac mini") || text.contains("macstudio") { return "macmini" }
        if text.contains("macbook") { return "laptopcomputer" }
        if text.contains("mac") || text.contains("darwin") { return "laptopcomputer" }
        if text.contains("linux") || text.contains("win") { return "desktopcomputer" }
        return "cpu"
    }
}

/// The ••• at a row's end.
private struct OpenClawDeviceMenuMark: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(Font.hq(.subheadline, weight: .semibold))
            .foregroundStyle(Color.hqLabel2)
            .frame(width: dp(32), height: dp(32))
            .contentShape(Rectangle())
    }
}

/// A request waiting for approval: the name, why it waits, Approve and Reject.
private struct OpenClawPendingDeviceRow: View {
    var request: OpenClawGatewayControlModel.PendingDevice
    var note: String
    var wide: Bool
    var enabled: Bool
    var onApprove: () -> Void
    var onReject: () -> Void

    private var meta: String {
        var parts: [String] = []
        if let platform = OpenClawPlatformName.pretty(request.platform) { parts.append(platform) }
        if let ip = request.remoteIp, !ip.isEmpty { parts.append(ip) }
        parts.append(request.isRepair ? "\(note) · repair" : note)
        if let at = request.requestedAtMs { parts.append("requested \(OpenClawGatewayText.ago(ms: at))") }
        if !request.roles.isEmpty { parts.append("Requested access: \(request.roles.joined(separator: ", "))") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            OpenClawDeviceTile(systemName: OpenClawDeviceTile.symbol(platform: request.platform, family: nil, model: nil))
            VStack(alignment: .leading, spacing: dp(4)) {
                OCChipFlow {
                    Text(request.displayName)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    OCChip("Pending approval", tone: .warn, dot: true)
                }
                Text(meta)
                    .font(OCLook.rowNote)
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if !wide { buttons.padding(.top, dp(4)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide { buttons }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        // One flat band per request, edge to edge; the card's clip is the only rounding (a ShapeStyle background
        // took the container's rounded shape and read as a card inside the card).
        .background { Rectangle().fill(Color.hqOrange.opacity(OCLook.on ? 0.06 : 0.10)) }
    }

    private var buttons: some View {
        HStack(spacing: dp(8)) {
            Button("Approve", action: onApprove)
                .ocButton(.primary)
                .accessibilityLabel("Approve \(request.displayName)")
            Button("Reject", action: onReject)
                .ocButton()
                .accessibilityLabel("Reject \(request.displayName)")
        }
        .disabled(!enabled)
    }
}

/// The gateway's own machine at the top of the list.
private struct OpenClawGatewayDeviceRow: View {
    var model: OpenClawGatewayControlModel
    var presence: OpenClawGatewayControlModel.PresenceRow
    var wide: Bool

    private var name: String { presence.host ?? model.gatewayHost?.machineName ?? "Gateway" }

    private var facts: String {
        var parts: [String] = []
        if let platform = OpenClawPlatformName.pretty(presence.platform ?? model.gatewayHost?.osLabel) { parts.append(platform) }
        if let machine = presence.modelIdentifier { parts.append(machine) }
        if let version = presence.version { parts.append(version) }
        if let uptime = model.gatewayHost?.uptimeMs { parts.append("up \(OpenClawGatewayText.span(seconds: uptime / 1000))") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            OpenClawDeviceTile(systemName: "server.rack")
            VStack(alignment: .leading, spacing: dp(4)) {
                // The actions sit on the name's line only, so the facts line and the bars take the row's full width.
                HStack(alignment: .top, spacing: dp(8)) {
                    OCChipFlow {
                        Text(name).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                        OCChip("gateway", tone: .accent, dot: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    actions
                }
                if !facts.isEmpty {
                    Text(facts).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let stats = model.gatewayHost?.stats {
                    OpenClawHostMeters(stats: stats)
                        .frame(maxWidth: dp(540), alignment: .leading)
                        .padding(.top, dp(2))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
    }

    @ViewBuilder
    private var actions: some View {
        if wide {
            Button {
                model.openDesktop(nodeId: nil)
            } label: {
                Label("Desktop", systemImage: "display")
            }
            .ocButton()
        }
        Menu {
            Button {
                model.openDesktop(nodeId: nil)
            } label: {
                Label("Open desktop", systemImage: "display")
            }
        } label: {
            OpenClawDeviceMenuMark()
        }
        .accessibilityLabel("Actions for \(name)")
    }
}

/// One paired machine: glyph, name, state, the grey facts line, its bars and what it can do, Details, and •••.
private struct OpenClawDeviceRow: View {
    var model: OpenClawGatewayControlModel
    var entry: OpenClawGatewayControlModel.DeviceEntry
    var wide: Bool
    var onRemove: () -> Void
    var onToken: (OpenClawDeviceTokenAction) -> Void

    @State private var detailsOpen = false

    private var hasDesktop: Bool {
        guard let node = entry.node, node.connected else { return false }
        return node.commands.contains { $0.hasPrefix("desktop.") } || node.caps.contains("desktop")
    }

    private var facts: String {
        var parts: [String] = []
        if let platform = OpenClawPlatformName.pretty(entry.platform) { parts.append(platform) }
        if let machine = entry.modelIdentifier { parts.append(machine) }
        if let version = entry.version { parts.append(version) }
        if entry.connected, let idle = entry.lastInputSeconds {
            parts.append("input \(OpenClawGatewayText.shortSpan(seconds: idle)) ago")
        } else if !entry.connected, let seen = entry.lastSeenAtMs {
            parts.append("seen \(OpenClawGatewayText.ago(ms: seen))")
        } else if !entry.connected, let approved = entry.approvedAtMs {
            parts.append("approved \(OpenClawGatewayText.ago(ms: approved))")
        }
        parts.append(contentsOf: entry.roles)
        if entry.autoApproved { parts.append("auto-paired") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            OpenClawDeviceTile(systemName: OpenClawDeviceTile.symbol(platform: entry.platform, family: entry.deviceFamily, model: entry.modelIdentifier))
            VStack(alignment: .leading, spacing: dp(4)) {
                // The actions sit on the name's line only, so the facts, bars and chips take the row's full width.
                HStack(alignment: .top, spacing: dp(8)) {
                    heading.frame(maxWidth: .infinity, alignment: .leading)
                    if wide, hasDesktop {
                        Button {
                            model.openDesktop(nodeId: entry.id)
                        } label: {
                            Label("Desktop", systemImage: "display")
                        }
                        .ocButton()
                    }
                    menu
                }
                if !facts.isEmpty {
                    Text(facts).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let stats = entry.node?.hostStats {
                    OpenClawHostMeters(stats: stats)
                        .frame(maxWidth: dp(540), alignment: .leading)
                        .padding(.top, dp(2))
                }
                if let caps = entry.node?.caps, !caps.isEmpty {
                    OpenClawCapabilityChips(caps: caps).padding(.top, dp(2))
                }
                OpenClawGatewayDisclosure(title: "Details", isOpen: $detailsOpen)
                    .accessibilityLabel("Details for \(entry.name)")
                if detailsOpen { details }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .contextMenu { menuItems }
        .accessibilityIdentifier("openclaw.devices.row.\(entry.id)")
    }

    private var heading: some View {
        OCChipFlow {
            Text(entry.name)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            if entry.connected {
                OCChip("connected", tone: .ok, dot: true)
            } else {
                OCChip("offline", dot: true)
            }
            if entry.isSelf { OCChip("This device") }
        }
    }

    // MARK: Details, folded open in place

    private var details: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            fact("Device ID", entry.id, mono: true)
            if let ip = entry.remoteIp { fact("Remote IP", ip, mono: true) }
            if !entry.roles.isEmpty { fact("Approved access", entry.roles.joined(separator: ", ")) }
            if let scopes = entry.device?.scopes, !scopes.isEmpty { fact("Scopes", scopes.joined(separator: ", "), mono: true) }
            if let tokens = entry.device?.tokens, !tokens.isEmpty {
                fact("Tokens", tokens.map { "\($0.role) \($0.isRevoked ? "revoked" : "active")" }.joined(separator: " · "))
            }
            if let slots = entry.node?.workerSlotsSummary { fact("Worker slots", slots) }
            if let commands = entry.node?.commands, !commands.isEmpty {
                fact("Commands", commands.joined(separator: ", "), mono: true)
            }
            Button("Tokens and more…") { model.selectedEntry = entry }
                .ocButton()
                .padding(.top, dp(4))
                .accessibilityIdentifier("openclaw.devices.details.\(entry.id)")
        }
        .padding(.top, dp(2))
    }

    private func fact(_ label: String, _ value: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: dp(1)) {
            Text(label).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
            Text(value)
                .font(mono ? Font.hqSystem(.caption, design: .monospaced) : Font.hq(.caption))
                .foregroundStyle(Color.hqLabel)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: The ••• menu (what a swipe held in the old list)

    private var menu: some View {
        Menu {
            menuItems
        } label: {
            OpenClawDeviceMenuMark()
        }
        .accessibilityLabel("Actions for \(entry.name)")
    }

    @ViewBuilder
    private var menuItems: some View {
        Button {
            model.selectedEntry = entry
        } label: {
            Label("Details", systemImage: "info.circle")
        }
        if hasDesktop {
            Button {
                model.openDesktop(nodeId: entry.id)
            } label: {
                Label("Open desktop", systemImage: "display")
            }
        }
        if model.canPair {
            Button {
                model.errorMessage = nil
                if let device = entry.device {
                    model.renameDraft = device.label
                    model.renamingDevice = device
                } else if let node = entry.node {
                    model.renameDraft = node.name
                    model.renamingNode = node
                }
            } label: {
                Label("Edit alias", systemImage: "pencil")
            }
        }
        Button {
            UIPasteboard.general.string = entry.id
            model.noticeMessage = "Device ID copied"
        } label: {
            Label("Copy device ID", systemImage: "doc.on.doc")
        }
        if model.canPair, let device = entry.device {
            ForEach(device.tokens.filter { !$0.isRevoked }) { token in
                Button {
                    onToken(OpenClawDeviceTokenAction(device: device, role: token.role, revokes: false))
                } label: {
                    Label("Rotate \(token.role) token", systemImage: "arrow.triangle.2.circlepath")
                }
                if !(device.isSelf && token.role == "operator") {
                    Button(role: .destructive) {
                        onToken(OpenClawDeviceTokenAction(device: device, role: token.role, revokes: true))
                    } label: {
                        Label("Revoke \(token.role) token", systemImage: "xmark.circle")
                    }
                }
            }
        }
        if model.canPair, !entry.isSelf {
            Divider()
            Button(role: .destructive, action: onRemove) {
                Label("Remove…", systemImage: "trash")
            }
        }
    }
}

/// What a node can do, as small chips ("2 runtimes", Browser, Files…), in the web page's words.
struct OpenClawCapabilityChips: View {
    var caps: [String]
    /// The row shows the known ones; the details sheet shows every one.
    var showsUnknown = false

    private static let runtimes: Set<String> = [
        "claude-sessions", "codex-cli-sessions", "codex-app-server-threads", "opencode-sessions", "pi-sessions",
    ]

    private static let known: [String: (label: String, symbol: String)] = [
        "browser": ("Browser", "globe"),
        "canvas": ("Canvas", "rectangle.on.rectangle"),
        "screen": ("Screen", "display"),
        "computer": ("Computer", "cursorarrow.click"),
        "file": ("Files", "folder"),
        "system": ("System", "terminal"),
        "mcp": ("MCP", "powerplug"),
        "local-inference": ("Local inference", "cpu"),
        "camera": ("Camera", "camera"),
        "talk": ("Talk", "mic"),
        "location": ("Location", "location"),
        "notifications": ("Notifications", "bell"),
        "contacts": ("Contacts", "person.2"),
        "calendar": ("Calendar", "calendar"),
        "reminders": ("Reminders", "checklist"),
        "device": ("Device", "iphone"),
        "photos": ("Photos", "photo"),
        "sms": ("SMS", "message"),
        "health": ("Health", "heart"),
        "motion": ("Motion", "figure.walk"),
    ]

    private struct Item: Identifiable {
        var id: String
        var label: String
        var symbol: String?
    }

    private var items: [Item] {
        var out: [Item] = []
        let runtimeCount = caps.filter { Self.runtimes.contains($0) }.count
        if runtimeCount > 0 {
            out.append(Item(id: "runtimes", label: runtimeCount == 1 ? "1 runtime" : "\(runtimeCount) runtimes", symbol: "list.bullet"))
        }
        var seen = Set<String>()
        for cap in caps where !Self.runtimes.contains(cap) && seen.insert(cap).inserted {
            if let match = Self.known[cap.lowercased()] {
                out.append(Item(id: cap, label: match.label, symbol: match.symbol))
            } else if showsUnknown {
                out.append(Item(id: cap, label: cap, symbol: nil))
            }
        }
        return out
    }

    var body: some View {
        let shown = items
        if !shown.isEmpty {
            OCChipFlow {
                ForEach(shown) { item in
                    OCChip(item.label, systemImage: item.symbol, mono: item.symbol == nil)
                }
            }
        }
    }
}
