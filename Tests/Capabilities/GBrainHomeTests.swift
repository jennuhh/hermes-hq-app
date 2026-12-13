import Foundation
import Testing
import UIKit
import WebKit
@testable import HermesHQNative

@MainActor private final class GBrainPages: PagesServices {
    let client = BotsFakeGatewayClient()
    var account: GatewayAccount? { client.account }
    var gateway: (any GatewayClient)? { client }
    var bots = [Bot(id: "ivy", name: "Ivy", role: nil, preview: nil, lastActive: nil, isWorking: false,
                    unread: false, pinned: false, pinOrder: nil, sectionName: nil, hidden: false, canonicalSessionId: nil, head: nil)]
    var readOnlyGateway: Bool { false }
    func chat(for session: SessionSummary) -> ChatSessionModel { fatalError("No chat in this test") }
    var onSignOutPages: (() -> Void)?
}

@MainActor @Suite(.serialized) struct GBrainHomeTests {
    nonisolated static let dashboard = #"[{"name":"hermes-hq-gbrain","label":"GBrain","icon":"Brain","tab":{"path":"/gbrain"},"entry":"dist/index.js","css":"dist/style.css","has_api":true}]"#
    nonisolated static let enabled: JSONValue = ["plugins": [["name": "hermes-hq-gbrain", "key": "hermes-hq-gbrain", "status": "enabled"]]]
    nonisolated static let disabled: JSONValue = ["plugins": [["name": "hermes-hq-gbrain", "key": "hermes-hq-gbrain", "status": "disabled"]]]

    private func home(_ client: BotsFakeGatewayClient, readOnly: Bool = false) -> GBrainHomeModel {
        let services = CapabilitiesFakeServices(CapabilitiesStore(client: client))
        return GBrainHomeModel(services: services, profile: "ivy", readOnly: readOnly)
    }

    @Test func keepsTheExistingShortcutAndOneHome() throws {
        let brain = try #require(PluginDashboardPage.read(Data(Self.dashboard.utf8)).first)
        let wiki = try #require(PluginDashboardPage.read(["name": "wiki", "tab": ["path": "/wiki"], "entry": "index.js"]))
        let listed = PluginPagesMore.merge(["ivy": [brain, wiki], "otto": [brain]], bots: ["default", "ivy"])
        #expect(PluginPagesMore.rowID(brain.name) == PluginCatalogEntry.gbrainRowID)
        #expect(PluginPagesMore.genericRows(listed).map(\.page.name) == ["wiki"])
        #expect(listed.first { $0.page.name == brain.name }?.profiles == ["ivy"])
        #expect(GBrainHomeController.initialProfile(visible: ["default", "ivy"], installed: ["otto", "ivy"]) == "ivy")
        #expect(GBrainHomeController.initialProfile(visible: ["default", "ivy"], installed: ["default", "ivy"], saved: "ivy") == "ivy")
        #expect(GBrainHomeController.initialProfile(visible: ["ivy"], installed: [], saved: "otto") == "ivy")
        #expect(GBrainHomeController.initialProfile(visible: ["default", "ivy"], installed: []) == "default")
        #expect(GBrainHomeController.initialProfile(visible: [], installed: ["otto"]) == nil)
    }

    @Test func setupAndReaderShareOneNavigationStepAndTheSamePinnedDestination() async throws {
        let pages = GBrainPages()
        let client = pages.client
        let services = CapabilitiesFakeServices(CapabilitiesStore(client: client))
        services.bots = pages.bots
        let context = MorePages.Context(services: services, pages: pages, client: client, account: client.account,
                                        makeChat: { _ in UIViewController() })
        client.on("plugins.manage") { _ in ["plugins": []] }
        MorePages.install()
        let id = PluginCatalogEntry.gbrainRowID
        let page = try #require(MorePages.pages.first { $0.id == id })
        let factory = try #require(MorePages.factories[id])
        let row = MoreRow(id: id, title: page.title, symbol: page.symbol, image: nil, tile: MorePages.color(page.tile)) { factory(context) }
        let pinned = try #require(PagesTabs.pageTab(row, openClaw: false))
        #expect(pinned.topViewController is GBrainHomeController)
        #expect(pinned.tabBarItem.accessibilityIdentifier == "tab-page-" + id)

        let parent = UIViewController()
        parent.title = "More"
        let nav = UINavigationController(rootViewController: parent)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = nav
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        let home = try #require(row.make() as? GBrainHomeController)
        nav.pushViewController(home, animated: false)
        let started = await eventually { !client.calls.isEmpty && home.children.first?.view.accessibilityIdentifier == "gbrain.home" }
        #expect(started)
        client.on("plugins.manage") { _ in Self.enabled }
        client.onREST { _, path, _, _ in
            if path == "/api/dashboard/plugins" { return Data(Self.dashboard.utf8) }
            if path.hasSuffix("/dist/index.js") {
                let script = """
                const sdk = window.__HERMES_PLUGIN_SDK__;
                window.__HERMES_PLUGINS__.register("hermes-hq-gbrain", function () {
                    const [title, setTitle] = sdk.React.useState("");
                    sdk.React.useEffect(() => {
                        sdk.fetchJSON("/api/plugins/hermes-hq-gbrain/pages?limit=4").then(data => setTitle(data.pages[0].title));
                    }, []);
                    return sdk.React.createElement("p", null, title);
                });
                """
                return Data(script.utf8)
            }
            if path.hasPrefix("/api/plugins/hermes-hq-gbrain/pages?"), path.contains("profile=ivy") {
                return Data(#"{"ok":true,"pages":[{"title":"Planning","slug":"projects/planning","type":"project"},{"title":"Studio review","slug":"meetings/review","type":"meeting"}]}"#.utf8)
            }
            return Data()
        }
        home.reconnected()
        let ready = await eventually(.seconds(15)) { (home.children.first as? PluginWebPageController)?.state.phase == .ready }
        #expect(ready)
        let reader = try #require(home.children.first as? PluginWebPageController)
        let web = try #require(reader.view.subviews.compactMap { $0 as? WKWebView }.first)
        var displayed = false
        for _ in 0..<50 {
            if try await web.evaluateJavaScript("document.body.innerText.includes('Planning')", in: nil, contentWorld: .page) as? Bool == true {
                displayed = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(displayed, "The selected bot's page title should reach the reader through the HQ bridge.")
        #expect(reader.profile == "ivy" && reader.botName == "Ivy")
        #expect(home.navigationItem.rightBarButtonItems?.first?.accessibilityIdentifier == "plugin-web-page.reload")
        #expect(nav.viewControllers.count == 2)
        nav.popViewController(animated: false)
        #expect(nav.topViewController === parent)
    }

    @Test func firstUseAndDisabledAreDifferentDecisions() async {
        let client = BotsFakeGatewayClient()
        client.on("plugins.manage") { _ in ["plugins": []] }
        let model = home(client)
        await model.read()
        #expect(model.phase == .install)
        #expect(model.installer.repo == "https://github.com/mrcharlesiv/hermes-hq-plugins#hermes-hq-gbrain")
        #expect(model.installer.check == .ok && !model.installer.force && model.installer.enable)
        client.on("plugins.manage") { _ in Self.disabled }
        await model.read()
        #expect(model.phase == .disabled)
        #expect(model.capabilities.installedPlugin(for: .gbrain)?.title == "GBrain")
        #expect(client.restCalls.isEmpty)
        #expect(client.calls.allSatisfy { $0.params["action"]?.string == "list" })
        client.on("plugins.manage") { params in
            if params["action"]?.string == "toggle" { return ["ok": true] }
            return Self.enabled
        }
        client.onREST { _, _, _, _ in Data(Self.dashboard.utf8) }
        await model.turnOn()
        #expect(client.calls.map { $0.params["action"]?.string } == ["list", "list", "toggle", "list"])
        #expect(client.calls.allSatisfy { $0.params["profile"]?.string == "ivy" })
        #expect(client.restCalls.first?.query == [URLQueryItem(name: "profile", value: "ivy")])
        guard case .ready(let page) = model.phase else { Issue.record("No dashboard after enabling"); return }
        #expect(page.tabPath == "/gbrain" && page.symbol == "brain")
    }

    @Test func readOnlyDoesNotChangePluginsRescanOrWrite() async throws {
        let client = BotsFakeGatewayClient()
        client.on("plugins.manage") { _ in Self.disabled }
        let model = home(client, readOnly: true)
        await model.read()
        await model.turnOn()
        #expect(client.calls.count == 1)
        client.on("plugins.manage") { _ in Self.enabled }
        client.onREST { _, _, _, _ in Data("[]".utf8) }
        await model.read()
        #expect(model.phase == .restart)
        #expect(client.restCalls.map(\.path) == ["/api/dashboard/plugins"])
        let page = try #require(PluginDashboardPage.read(Data(Self.dashboard.utf8)).first)
        let host = PluginWebPageController(page: page, profile: "ivy", botName: "Ivy", client: client, services: nil, readOnly: true)
        #expect(String(decoding: host.shellHTML(), as: UTF8.self).contains(#""readOnly":true"#))
        for method in ["POST", "PUT", "PATCH", "DELETE"] {
            #expect(!PluginPageBridge.permits(method: method, plugin: page.name, readOnly: true))
            #expect(PluginPageBridge.permits(method: method, plugin: page.name, readOnly: false))
        }
        #expect(PluginPageBridge.permits(method: "GET", plugin: page.name, readOnly: true))
    }

    @Test func failedChecksAndPendingConsentNeverCountAsInstalled() {
        #expect(PluginInstallState.refusal(.read(["ok": true])) == nil)
        #expect(PluginInstallState.refusal(.read(["ok": false, "error": "Check failed"])) == "Check failed")
        #expect(PluginInstallState.refusal(.read(["ok": true, "scan_blocked": true])) != nil)
        #expect(PluginInstallState.refusal(.read(["ok": true, "consent_required": true])) != nil)
    }

    @Test func errorsAreNotInstallPromptsAndRescanCanRecover() async {
        let client = BotsFakeGatewayClient()
        let model = home(client)
        await model.read()
        #expect(model.phase == .failed(MoreWire.olderHermes))
        client.on("plugins.manage") { _ in ["ok": false] }
        await model.read()
        guard case .failed = model.phase else { Issue.record("A missing plugin list offered installation"); return }
        client.on("plugins.manage") { _ in Self.enabled }
        client.onREST { _, _, _, _ in throw HTTPError(status: 500, body: nil) }
        await model.read()
        guard case .failed = model.phase else { Issue.record("Missing read failure"); return }
        client.onREST { [weak client] _, path, _, _ in
            if path.hasSuffix("rescan") { return Data("{}".utf8) }
            let seen = client?.restCalls.contains { $0.path.hasSuffix("rescan") } == true
            return Data((seen ? Self.dashboard : "[]").utf8)
        }
        await model.read()
        guard case .ready = model.phase else { Issue.record("No dashboard after rescan"); return }
        #expect(client.restCalls.filter { $0.path.hasSuffix("rescan") }.count == 1)
    }
}
