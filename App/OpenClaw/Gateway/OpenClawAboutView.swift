// OpenClaw-native About & Updates page, drawn with the look kit (OpenClawLookKit.swift). About: the mark, the
// tagline, the version and the official links, then this app's build, the connected gateway, and what this session
// was granted (with a copyable diagnostics summary). Updates: the same view Devices & Status shows.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawAboutScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawAboutModel(client: client, account: account)
        // The Updates tab runs on the Devices & Status model, opened on its Updates view.
        let control = OpenClawGatewayControlModel(client: client, account: account, initialTab: .updates)
        let page = MorePageController(
            title: "About & Updates",
            identifier: "openclaw.about.page",
            OpenClawAboutView(model: model, control: control)
        )
        control.host = page
        page.retained = [model, control]
        page.keyRefresh = { [weak model, weak control] in
            Task {
                await model?.load()
                await control?.loadForUpdatesOnly()
            }
        }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawAboutModel {
    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var handshake: OpenClawHandshakeInfo?
    var runtimeVersion: String?
    var gatewayDeviceId: String?
    var osLabel: String?
    var nodeVersion: String?
    var copiedNotice = false

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var appVersionText: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? ver : "\(ver) (\(build))"
    }

    func load() async {
        handshake = client.openClawHandshakeInfo
        if let st = try? await client.openClawNativeRequest("status", params: .object([:]), timeout: .seconds(10)) {
            runtimeVersion = RosterText.trimmed(st["runtimeVersion"])
        }
        if let idRes = try? await client.openClawNativeRequest("gateway.identity.get", params: .object([:]), timeout: .seconds(10)) {
            gatewayDeviceId = RosterText.trimmed(idRes["deviceId"])
        }
        if let sys = try? await client.openClawNativeRequest("system.info", params: .object([:]), timeout: .seconds(10)) {
            osLabel = RosterText.trimmed(sys["osLabel"]) ?? RosterText.trimmed(sys["platform"])
            nodeVersion = RosterText.trimmed(sys["nodeVersion"])
        }
    }

    func copyDiagnosticsSummary() {
        var lines: [String] = [
            "Hermes HQ Native: \(appVersionText)",
            "Gateway Host: \(account.baseURL.host ?? account.baseURL.absoluteString)",
        ]
        if let sv = handshake?.serverVersion, !sv.isEmpty { lines.append("Gateway Server Version: \(sv)") }
        if let rv = runtimeVersion, !rv.isEmpty { lines.append("OpenClaw Runtime Version: \(rv)") }
        if let os = osLabel { lines.append("Host OS: \(os)") }
        if let nv = nodeVersion { lines.append("Node Runtime: \(nv)") }
        if let auth = handshake?.authMethod, !auth.isEmpty { lines.append("Auth Method: \(auth)") }
        if let scopes = handshake?.grantedScopes, !scopes.isEmpty {
            lines.append("Granted Scopes: \(scopes.sorted().joined(separator: ", "))")
        }
        lines.append("Client Caps: \(OpenClawFrame.defaultCaps.joined(separator: ", "))")
        UIPasteboard.general.string = lines.joined(separator: "\n")
        copiedNotice = true
    }
}

struct OpenClawAboutView: View {
    @Bindable var model: OpenClawAboutModel
    @Bindable var control: OpenClawGatewayControlModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum Tab: String, CaseIterable { case about = "About", updates = "Updates" }
    @State private var tab: Tab = .about

    private var wide: Bool { sizeClass == .regular }

    private static let links: [(title: String, icon: String, url: String)] = [
        ("Website", "globe", "https://openclaw.ai"),
        ("Docs", "book", "https://docs.openclaw.ai"),
        ("GitHub", "chevron.left.forwardslash.chevron.right", "https://github.com/openclaw/openclaw"),
        ("Discord", "bubble.left.and.bubble.right", "https://discord.gg/openclaw"),
        ("Changelog", "tag", "https://github.com/openclaw/openclaw/releases"),
    ]

    var body: some View {
        OCPage {
            if tab == .updates {
                OpenClawGatewayBanners(notice: control.noticeMessage, error: control.errorMessage)
            }
            OpenClawGatewayHead(
                title: tab == .about ? "About" : "Updates",
                subtitle: tab == .about ? nil : "Manage the connected Gateway's release channel and update policy.",
                learnMore: nil
            ) {
                OpenClawGatewayRefreshButton(busy: tab == .updates && control.loading) {
                    Task { await reload() }
                }
            }
            OCTabs(Tab.allCases, selection: $tab, identifier: "openclaw.about.tabs") { $0.rawValue }
            switch tab {
            case .about: aboutTab
            case .updates: OpenClawUpdatesView(model: control)
            }
        }
        .refreshable { await reload() }
        .task(id: tab) {
            if tab == .updates { await control.loadForUpdatesOnly() }
        }
        .onOpenClawEvents(client: control.client, matching: ["update.available", "update.run.changed"]) { _ in
            if control.isAdmin { await control.loadUpdates(refreshCheckout: false) }
        }
    }

    private func reload() async {
        await model.load()
        if tab == .updates { await control.loadForUpdatesOnly() }
    }

    // MARK: About

    @ViewBuilder
    private var aboutTab: some View {
        hero
        if wide {
            HStack(alignment: .top, spacing: dp(20)) {
                VStack(alignment: .leading, spacing: dp(16)) { appSection; gatewaySection }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: dp(16)) { diagnosticsSection }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            appSection
            gatewaySection
            diagnosticsSection
        }
        Text("© 2026 OpenClaw Foundation · MIT License.")
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, dp(4))
    }

    private var hero: some View {
        VStack(spacing: dp(10)) {
            OpenClawAboutMark()
                .frame(width: dp(72), height: dp(72))
            Text("OpenClaw")
                .font(Font.hq(.title2).weight(.bold))
                .foregroundStyle(Color.hqLabel)
                .accessibilityAddTraits(.isHeader)
            Text("Your personal AI assistant, running on your own devices.")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let version = model.handshake?.serverVersion.nilIfEmpty {
                OCChip("v\(version)", mono: true)
            }
            OpenClawAboutCentredFlow(spacing: dp(8)) {
                ForEach(Self.links, id: \.url) { link in
                    if let url = URL(string: link.url) {
                        Link(destination: url) {
                            Label(link.title, systemImage: link.icon)
                        }
                        .ocButton()
                    }
                }
            }
            .padding(.top, dp(4))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, dp(12))
    }

    private var appSection: some View {
        OpenClawGatewaySection("Hermes HQ", hint: "This app's own build.") {
            OCRows {
                OCRow("Version", value: model.appVersionText, monoValue: true)
            }
        }
    }

    private var gatewaySection: some View {
        OpenClawGatewaySection("Connected gateway", hint: "Reported by the active Gateway connection; separate from this app's build.") {
            OCRows {
                OCRow("Server version", value: model.handshake?.serverVersion.nilIfEmpty ?? "—", monoValue: true)
                if let runtime = model.runtimeVersion {
                    OCRow("Runtime version", value: runtime, monoValue: true)
                }
                if let os = model.osLabel {
                    OCRow("Host OS", value: os)
                }
                if let node = model.nodeVersion {
                    OCRow("Node runtime", value: node, monoValue: true)
                }
                if let auth = model.handshake?.authMethod, !auth.isEmpty {
                    OCRow("Auth method", value: auth)
                }
                if let gatewayId = model.gatewayDeviceId {
                    OCRow("Gateway device ID", value: String(gatewayId.prefix(16)) + "…", monoValue: true)
                }
            }
        }
    }

    @ViewBuilder
    private var diagnosticsSection: some View {
        if let handshake = model.handshake {
            OpenClawGatewaySection("Capabilities & diagnostics", hint: "What this session was granted at sign-in.") {
                OCRows {
                    OCRow("Protocol", value: "v\(OpenClawFrame.protocolVersion)", monoValue: true)
                    if let tick = handshake.tickIntervalMs {
                        OCRow("Tick interval", value: "\(tick) ms", monoValue: true)
                    }
                    OCRow("Advertised methods", value: "\(handshake.advertisedMethods.count)", monoValue: true)
                    if !handshake.grantedScopes.isEmpty {
                        VStack(alignment: .leading, spacing: dp(8)) {
                            Text("Granted scopes").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                            OCChipFlow {
                                ForEach(handshake.grantedScopes.sorted(), id: \.self) { scope in
                                    OCChip(scope, mono: true)
                                }
                            }
                        }
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(12))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    OCRow("Copy diagnostics summary", subtitle: "Versions, host, sign-in method and scopes as plain text.", trailing: {
                        Button { model.copyDiagnosticsSummary() } label: { Label("Copy", systemImage: "doc.on.doc") }
                            .ocButton()
                            .accessibilityLabel("Copy diagnostics summary")
                            .accessibilityIdentifier("openclaw.about.copy-diagnostics")
                    })
                }
                if model.copiedNotice {
                    OCNotice("Copied diagnostics summary to clipboard.", tone: .ok, systemImage: "checkmark.circle.fill")
                }
            }
        }
    }
}

/// A small drawn mark for the head of About (the app carries no OpenClaw artwork): a round body, two raised claws
/// and two eyes, in the look's accent.
private struct OpenClawAboutMark: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                // Claws
                Circle()
                    .trim(from: 0.12, to: 0.88)
                    .stroke(OCColor.accent, style: StrokeStyle(lineWidth: side * 0.09, lineCap: .round))
                    .frame(width: side * 0.26, height: side * 0.26)
                    .rotationEffect(.degrees(-125))
                    .offset(x: -side * 0.33, y: -side * 0.28)
                Circle()
                    .trim(from: 0.12, to: 0.88)
                    .stroke(OCColor.accent, style: StrokeStyle(lineWidth: side * 0.09, lineCap: .round))
                    .frame(width: side * 0.26, height: side * 0.26)
                    .rotationEffect(.degrees(-55))
                    .offset(x: side * 0.33, y: -side * 0.28)
                // Body
                RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                    .fill(OCColor.accent)
                    .frame(width: side * 0.62, height: side * 0.52)
                    .offset(y: side * 0.12)
                // Eyes
                HStack(spacing: side * 0.14) {
                    Circle().fill(OCColor.page).frame(width: side * 0.11, height: side * 0.11)
                    Circle().fill(OCColor.page).frame(width: side * 0.11, height: side * 0.11)
                }
                .offset(y: side * 0.06)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// Buttons that wrap onto more lines, each line centred (the links under the tagline).
private struct OpenClawAboutCentredFlow: Layout {
    var spacing: CGFloat

    private func lines(_ subviews: Subviews, width: CGFloat) -> [[(index: Int, size: CGSize)]] {
        var lines: [[(index: Int, size: CGSize)]] = [[]]
        var used: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = (lines[lines.count - 1].isEmpty ? 0 : spacing) + size.width
            if used + needed > width, !lines[lines.count - 1].isEmpty {
                lines.append([])
                used = 0
            }
            used += (lines[lines.count - 1].isEmpty ? 0 : spacing) + size.width
            lines[lines.count - 1].append((index, size))
        }
        return lines.filter { !$0.isEmpty }
    }

    private func lineWidth(_ line: [(index: Int, size: CGSize)]) -> CGFloat {
        line.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(0, line.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = lines(subviews, width: width)
        let height = rows.reduce(0) { $0 + ($1.map(\.size.height).max() ?? 0) } + spacing * CGFloat(max(0, rows.count - 1))
        let widest = rows.map(lineWidth).max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            let height = line.map(\.size.height).max() ?? 0
            var x = bounds.minX + (bounds.width - lineWidth(line)) / 2
            for item in line {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += height + spacing
        }
    }
}
