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
        // iPhone and iPad: Copy diagnostics sits in the bar (refresh is pull to refresh and ⌘R); the page's head
        // keeps no button. The Mac keeps the round refresh button in the head.
        if !DeviceWord.isMac {
            let copy = UIBarButtonItem(image: UIImage(systemName: "doc.on.doc"), primaryAction: UIAction { [weak model] _ in
                model?.copyDiagnosticsSummary()
            })
            copy.accessibilityLabel = "Copy diagnostics summary"
            copy.accessibilityIdentifier = "openclaw.about.copy-diagnostics.bar"
            page.navigationItem.rightBarButtonItems = [copy]
        }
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
            "HQ: \(appVersionText)",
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
                if DeviceWord.isMac {
                    OpenClawGatewayRefreshButton(busy: tab == .updates && control.loading) {
                        Task { await reload() }
                    }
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
                .frame(width: dp(DeviceWord.isMac ? 64 : 56), height: dp(DeviceWord.isMac ? 64 : 56))
            Text("OpenClaw")
                .font(Font.hq(.title2, weight: .bold))
                .foregroundStyle(Color.hqLabel)
                .accessibilityAddTraits(.isHeader)
            Text("Your personal AI assistant, running on your own devices.")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let version = model.handshake?.serverVersion.nilIfEmpty {
                OpenClawAboutVersionPill(text: "v\(version)")
            }
            OpenClawAboutCentredFlow(spacing: dp(8)) {
                ForEach(Self.links, id: \.url) { link in
                    if let url = URL(string: link.url) {
                        Link(destination: url) {
                            Label(link.title, systemImage: link.icon)
                        }
                        .buttonStyle(OpenClawAboutLinkStyle())
                    }
                }
            }
            .padding(.top, dp(4))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, dp(12))
    }

    private var appSection: some View {
        OpenClawGatewaySection("HQ", hint: "This app's own build.") {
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
                    let copyHelp = "Versions, host, sign-in method and scopes as plain text."
                    OCRow("Copy diagnostics summary", trailing: {
                        Button { model.copyDiagnosticsSummary() } label: { Label("Copy", systemImage: "doc.on.doc") }
                            .ocButton()
                            .accessibilityLabel("Copy diagnostics summary")
                            .accessibilityHint(copyHelp)
                            .help(copyHelp)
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

/// A small drawn mark for the head of About (the app carries no OpenClaw artwork): OpenClaw's mascot as the web page
/// draws it, a round body with a small claw at each side, two short antennae and two eyes, in the look's accent.
private struct OpenClawAboutMark: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let ink = OCColor.accent
            ZStack {
                // Antennae: two short strokes leaning out from the top of the body.
                Path { path in
                    path.move(to: CGPoint(x: side * 0.42, y: side * 0.22))
                    path.addLine(to: CGPoint(x: side * 0.36, y: side * 0.08))
                    path.move(to: CGPoint(x: side * 0.58, y: side * 0.22))
                    path.addLine(to: CGPoint(x: side * 0.64, y: side * 0.08))
                }
                .stroke(ink, style: StrokeStyle(lineWidth: side * 0.05, lineCap: .round))
                // Claws at mid-height, half tucked behind the body.
                Circle().fill(ink).frame(width: side * 0.2, height: side * 0.2).position(x: side * 0.12, y: side * 0.56)
                Circle().fill(ink).frame(width: side * 0.2, height: side * 0.2).position(x: side * 0.88, y: side * 0.56)
                // Body
                Circle().fill(ink).frame(width: side * 0.7, height: side * 0.7).position(x: side * 0.5, y: side * 0.56)
                // Eyes in the upper half: the page's colour with a small glint.
                ForEach([0.4, 0.6], id: \.self) { x in
                    Circle().fill(OCColor.page).frame(width: side * 0.13, height: side * 0.13)
                        .overlay(alignment: .topTrailing) {
                            Circle().fill(Color.hqLabel).frame(width: side * 0.045, height: side * 0.045)
                                .offset(x: -side * 0.015, y: side * 0.015)
                        }
                        .position(x: side * x, y: side * 0.46)
                }
            }
            .frame(width: side, height: side)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// The small version capsule under the tagline.
private struct OpenClawAboutVersionPill: View {
    var text: String

    var body: some View {
        let look = OCLook.on
        Text(text)
            .font(Font.hqSystem(.caption2, design: .monospaced))
            .foregroundStyle(Color.hqLabel2)
            .lineLimit(1)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(2))
            .background(look ? Color.clear : OCColor.inset, in: Capsule())
            .overlay { if look { Capsule().strokeBorder(OCColor.strongEdge, lineWidth: HQShape.hairline) } }
            .textSelection(.enabled)
    }
}

/// The official links: small capsules in both looks (the page's everyday buttons are taller boxes in the look).
private struct OpenClawAboutLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        OpenClawAboutLinkBody(pressed: configuration.isPressed) { configuration.label }
    }
}

private struct OpenClawAboutLinkBody<Label: View>: View {
    var pressed: Bool
    @ViewBuilder var label: Label

    var body: some View {
        let look = OCLook.on
        label
            .labelStyle(OpenClawAboutLinkLabel())
            .font(Font.hq(.caption, weight: .semibold))
            .foregroundStyle(look ? Color.hqLabel : OCColor.accentText)
            .lineLimit(1)
            .padding(.horizontal, dp(12))
            .frame(minHeight: dp(DeviceWord.isMac ? 26 : 32))
            .background(look ? Color.clear : OCColor.inset, in: Capsule())
            .overlay { if look { Capsule().strokeBorder(OCColor.strongEdge, lineWidth: HQShape.hairline) } }
            .contentShape(Capsule())
            .opacity(pressed ? 0.56 : 1)
    }
}

private struct OpenClawAboutLinkLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: dp(6)) {
            configuration.icon.accessibilityHidden(true)
            configuration.title
        }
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
