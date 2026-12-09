// OpenClaw-native About screen displaying gateway server/runtime versions, connection metadata,
// granted scopes/capabilities, copyable diagnostics summary, and official OpenClaw links.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawAboutScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawAboutModel(client: client, account: account)
        let page = MorePageController(title: "About OpenClaw", identifier: "openclaw.about.page", OpenClawAboutView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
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

    var body: some View {
        List {
            if model.copiedNotice {
                Section {
                    Label("Copied diagnostics summary to clipboard.", systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqGreen)
                }
            }

            Section {
                LabeledContent("Server Version", value: model.handshake?.serverVersion.nilIfEmpty ?? "—")
                if let rv = model.runtimeVersion {
                    LabeledContent("Runtime Version", value: rv)
                }
                if let os = model.osLabel {
                    LabeledContent("Host OS", value: os)
                }
                if let nv = model.nodeVersion {
                    LabeledContent("Node Runtime", value: nv)
                }
                if let auth = model.handshake?.authMethod, !auth.isEmpty {
                    LabeledContent("Auth Method", value: auth)
                }
                if let gwId = model.gatewayDeviceId {
                    LabeledContent("Gateway Device ID") {
                        Text(gwId.prefix(16) + "…")
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                LabeledContent("Hermes HQ App", value: model.appVersionText)
            } header: {
                HQSectionLabel { Text("Versions & Connection") }
            }

            if let h = model.handshake {
                Section {
                    LabeledContent("Protocol", value: "v\(OpenClawFrame.protocolVersion)")
                    if let tick = h.tickIntervalMs {
                        LabeledContent("Tick Interval", value: "\(tick) ms")
                    }
                    LabeledContent("Advertised Methods", value: "\(h.advertisedMethods.count)")
                    if !h.grantedScopes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Granted Scopes").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            Text(h.grantedScopes.sorted().joined(separator: ", "))
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .foregroundStyle(Color.hqLabel)
                        }
                    }
                    Button("Copy Diagnostics Summary") {
                        model.copyDiagnosticsSummary()
                    }
                } header: {
                    HQSectionLabel { Text("Capabilities & Diagnostics") }
                }
            }

            Section {
                linkRow("OpenClaw Website", url: "https://openclaw.ai", icon: "globe")
                linkRow("Documentation", url: "https://docs.openclaw.ai", icon: "book")
                linkRow("GitHub Repository", url: "https://github.com/openclaw/openclaw", icon: "chevron.left.forwardslash.chevron.right")
                linkRow("Releases & Changelog", url: "https://github.com/openclaw/openclaw/releases", icon: "tag")
                linkRow("Discord Community", url: "https://discord.gg/openclaw", icon: "bubble.left.and.bubble.right")
            } header: {
                HQSectionLabel { Text("Resources") }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
    }

    @ViewBuilder
    private func linkRow(_ title: String, url: String, icon: String) -> some View {
        if let u = URL(string: url) {
            Link(destination: u) {
                Label(title, systemImage: icon)
                    .font(Font.hq(.body))
            }
        }
    }
}
