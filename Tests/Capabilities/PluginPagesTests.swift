// [plugin-pages] Page plugins: reading the dashboard's plugin list, the asset paths, what a page may ask the app for
// (the bridge), a route Hermes hasn't mounted, the rescan for a list older than an install, and the catalog's words.

import Foundation
import Testing
import UIKit
import WebKit
@testable import HermesHQNative

@Suite struct PluginPagesTests {
    private let list = """
    [
      {"name": "memory-wiki", "label": "Memory Wiki", "description": "Subject pages and daily logs.", "icon": "BookOpen", "version": "0.4.0",
       "tab": {"path": "/memory-wiki", "position": "after:skills"}, "slots": [], "entry": "dist/index.js", "css": "dist/style.css",
       "has_api": true, "source": "user"},
      {"name": "helper", "label": "Helper", "icon": "Puzzle", "tab": {"path": "/helper", "hidden": true}, "entry": "dist/index.js", "has_api": true},
      {"name": "my-sessions", "label": "Sessions+", "tab": {"path": "/sessions", "override": "/sessions"}, "entry": "dist/index.js"},
      {"name": "plain", "tab": {"path": "plain", "override": null}, "entry": "index.js"},
      {"name": "kanban", "label": "Kanban", "tab": {"path": "/kanban"}, "entry": "dist/index.js", "has_api": true},
      {"name": "no-entry", "label": "No Entry", "tab": {"path": "/x"}},
      {"name": "no-tab", "label": "No Tab", "entry": "dist/index.js"}
    ]
    """

    @Test func readsPagesOnly() throws {
        let pages = PluginDashboardPage.read(Data(list.utf8))
        #expect(pages.map(\.name) == ["memory-wiki", "plain"], "hidden tabs, overrides of a built-in page, pages HQ draws itself (Kanban) and rows without an entry or tab are not pages")
        let wiki = try #require(pages.first)
        #expect(wiki.label == "Memory Wiki")
        #expect(wiki.tabPath == "/memory-wiki")
        #expect(wiki.css == "dist/style.css")
        #expect(wiki.hasAPI)
        #expect(wiki.symbol == "book")
        let plain = pages[1]
        #expect(plain.label == "Plain", "no label: the name, titled")
        #expect(plain.tabPath == "/plain", "a path without its slash gets one")
        #expect(plain.css == nil)
        #expect(plain.symbol == "square.grid.2x2", "no icon: a grid")
        #expect(PluginDashboardPage.read(Data("{\"detail\":\"x\"}".utf8)).isEmpty)
    }

    @Test func lucideIcons() {
        #expect(PluginDashboardPage.symbol(forLucide: "NotebookPen") == "book.closed")
        #expect(PluginDashboardPage.symbol(forLucide: "bar-chart-3") == "chart.bar")
        #expect(PluginDashboardPage.symbol(forLucide: "SomethingNew") == "square.grid.2x2")
    }

    @Test func assetPaths() {
        #expect(PluginDashboardPage.assetPath(name: "memory-wiki", file: "dist/index.js", profile: "default") == "/dashboard-plugins/memory-wiki/dist/index.js")
        #expect(PluginDashboardPage.assetPath(name: "memory-wiki", file: "dist/index.js", profile: "") == "/dashboard-plugins/memory-wiki/dist/index.js")
        #expect(PluginDashboardPage.assetPath(name: "memory-wiki", file: "./dist/../index.js", profile: "ivy") == "/dashboard-plugins/@ivy/memory-wiki/dist/index.js",
                "dot segments are dropped, the bot named")
    }

    @Test func bridgeAllowsOnlyThePluginsOwnRoutes() {
        let allow = { (raw: String, profile: String) in PluginPageBridge.allowedPath(raw, plugin: "memory-wiki", profile: profile) }
        #expect(allow("/api/plugins/memory-wiki/overview", "default") == "/api/plugins/memory-wiki/overview")
        #expect(allow("/api/plugins/memory-wiki", "default") == "/api/plugins/memory-wiki")
        #expect(allow("/api/plugins/memory-wiki/subjects?q=lisbon", "default") == "/api/plugins/memory-wiki/subjects?q=lisbon")
        #expect(allow("/api/plugins/memory-wiki/overview", "ivy") == "/api/plugins/memory-wiki/overview?profile=ivy", "the bot is added, as the dashboard does")
        #expect(allow("/api/plugins/memory-wiki/x?a=1", "ivy") == "/api/plugins/memory-wiki/x?a=1&profile=ivy")
        #expect(allow("/api/plugins/memory-wiki/x?profile=research", "ivy") == "/api/plugins/memory-wiki/x?profile=ivy", "caller-supplied profile is stripped and replaced with the bound bot")
        #expect(allow("/api/plugins/memory-wiki/subject/caf%C3%A9", "default") == "/api/plugins/memory-wiki/subject/caf%C3%A9", "encoding kept")

        #expect(allow("/api/plugins/memory-wikix/overview", "default") == nil, "another plugin whose name starts the same")
        #expect(allow("/api/plugins/kanban/board", "default") == nil, "another plugin")
        #expect(allow("/api/env", "default") == nil, "the gateway's own API")
        #expect(allow("/api/plugins/memory-wiki/../../env", "default") == nil)
        #expect(allow("/api/plugins/memory-wiki/%2e%2e/%2e%2e/env", "default") == nil, "encoded dot segments")
        #expect(allow("/api/plugins/memory-wiki/./x", "default") == nil)
        #expect(allow("//evil.example/api/plugins/memory-wiki", "default") == nil)
        #expect(allow("https://evil.example/api/plugins/memory-wiki/x", "default") == nil)
        #expect(allow("api/plugins/memory-wiki/x", "default") == nil)
        #expect(allow("/api/plugins/memory-wiki/x\n", "default") == nil)
        #expect(allow("/api/plugins/memory-wiki\\..\\env", "default") == nil)
        #expect(PluginPageBridge.methods.contains("POST"))
        #expect(!PluginPageBridge.methods.contains("CONNECT"))
    }

    @Test func aRouteHermesHasNotMounted() {
        #expect(PluginPageBridge.routeMissing(status: 404, body: "{\"detail\":\"Not Found\"}"))
        #expect(PluginPageBridge.routeMissing(status: 404, body: ""))
        #expect(PluginPageBridge.routeMissing(status: 404, body: nil))
        #expect(!PluginPageBridge.routeMissing(status: 404, body: "{\"detail\":\"Subject not found\"}"), "the plugin's own 404")
        #expect(!PluginPageBridge.routeMissing(status: 404, body: "<html>nope</html>"))
        #expect(!PluginPageBridge.routeMissing(status: 500, body: "{\"detail\":\"Not Found\"}"))
    }

    @Test func rescansOnceWhenAnInstalledPluginIsMissing() async throws {
        let wiki: JSONValue = ["name": "memory-wiki", "label": "Memory Wiki", "tab": ["path": "/memory-wiki"], "entry": "dist/index.js"]
        let scanned = PagesFakeFlag()
        let client = PagesFakeClient { req in
            if req.path == "/api/dashboard/plugins/rescan" { scanned.set(); return ["ok": true] }
            return scanned.value ? .array([wiki]) : .array([])
        }
        var rescanned: Set<String> = []
        let first = try await DashboardPagesAPI.pages(client, profile: "ivy", installed: ["memory-wiki", "kanban"], rescanned: &rescanned)
        #expect(first.map(\.name) == ["memory-wiki"])
        #expect(client.logLines == ["GET /api/dashboard/plugins?profile=ivy", "GET /api/dashboard/plugins/rescan?profile=ivy", "GET /api/dashboard/plugins?profile=ivy"])
        #expect(rescanned == ["memory-wiki", "kanban"], "both were missing: remembered, so a plugin with no page (kanban) isn't rescanned for again")

        _ = try await DashboardPagesAPI.pages(client, profile: "ivy", installed: ["memory-wiki", "kanban"], rescanned: &rescanned)
        #expect(client.logLines.count == 4, "the next read: no rescan")

        let plain = PagesFakeClient { _ in .array([wiki]) }
        var none: Set<String> = []
        _ = try await DashboardPagesAPI.pages(plain, profile: "default", installed: ["memory-wiki"], rescanned: &none)
        #expect(plain.logLines == ["GET /api/dashboard/plugins"], "every installed plugin listed: no rescan; the default bot names no profile")
    }

    @Test func catalogWordsSayWhenAPluginAddsAPage() {
        func entry(_ words: String) -> PluginCatalogEntry {
            PluginCatalogEntry(name: "x", description: words, repo: "https://github.com/acme/x", sha: "", subdir: "", tier: "community", category: .general,
                               maintainer: "acme", version: "", requiresHermes: "", platforms: [], providesTools: [], requiresEnv: [], docsURL: nil,
                               image: nil, stars: nil, addedAt: nil, updatedAt: nil)
        }
        #expect(entry("Memory Wiki dashboard tab and opt-in native Desktop page: browsable subject pages and daily logs.").addsDashboardPage)
        #expect(entry("A Dashboard and Desktop plugin for budgets.").addsDashboardPage)
        #expect(!entry("Mem0 memory provider with semantic search.").addsDashboardPage)
        #expect(!entry("A pane for the desktop.").addsDashboardPage)
    }

    // [plugin-pages-more] More › Plugin Pages: one row per page, whoever has it.
    @Test func moreListsEachPageOnceWithItsBots() {
        let pages = PluginDashboardPage.read(Data(list.utf8))
        let wiki = pages[0], plain = pages[1]
        let listed = PluginPagesMore.merge(["finance": [wiki], "default": [wiki, plain], "travel": [plain]],
                                           bots: ["default", "finance", "travel", "gone"])
        #expect(listed.map(\.page.name) == ["memory-wiki", "plain"], "by label: Memory Wiki, then Plain")
        #expect(listed[0].profiles == ["default", "finance"], "the bots in the scope order (default first)")
        #expect(listed[1].profiles == ["default", "travel"])
        #expect(PluginPagesMore.merge(["finance": [wiki]], bots: ["default"]).isEmpty, "a bot that isn't listed (hidden, removed) adds nothing")
        #expect(PluginPagesMore.merge([:], bots: ["default"]).isEmpty, "no pages: no section")
    }

    @Test func moreReadsPluginPagesWithBoundedConcurrency() async {
        let pages = PluginDashboardPage.read(Data(list.utf8))
        let wiki = pages[0]
        let box = ConcurrencyBox()
        let profiles = ["default", "otto", "herald", "ivy", "wren"]
        let read = await PluginPagesMore.readPages(profiles: profiles) { profile in
            box.enter()
            try? await Task.sleep(for: .milliseconds(15))
            box.leave()
            return profile == "herald" ? nil : [wiki]
        }
        #expect(Set(read.keys) == ["default", "otto", "ivy", "wren"])
        #expect(box.most <= PluginPagesMore.readWidth, "never fans out across every profile at once")
    }

    @Test func integralWidthTrailingInsetFloorsFractionalWidths() {
        #expect(PluginWebPageController.integralWidthTrailingInset(for: 0) == 0)
        #expect(PluginWebPageController.integralWidthTrailingInset(for: 0.5) == 0)
        #expect(PluginWebPageController.integralWidthTrailingInset(for: 1279) == 0)
        #expect(abs(PluginWebPageController.integralWidthTrailingInset(for: 1277.5) - (-0.5)) < 0.0001)
        #expect(abs(PluginWebPageController.integralWidthTrailingInset(for: 800.35) - (-0.35)) < 0.0001)
        #expect(PluginWebPageController.integralWidthTrailingInset(for: .nan) == 0)
        #expect(PluginWebPageController.integralWidthTrailingInset(for: .infinity) == 0)
    }

    @Test func scrollIndicatorInsetsKeepHorizontalSideClear() {
        let safe = UIEdgeInsets(top: 95, left: 59, bottom: 21, right: 10)
        #expect(PluginWebPageController.verticalScrollIndicatorInsets(for: safe) == UIEdgeInsets(top: 95, left: 0, bottom: 21, right: 0))
        #expect(PluginWebPageController.horizontalScrollIndicatorInsets(for: safe) == UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 10))
        let negative = UIEdgeInsets(top: -4, left: -2, bottom: -8, right: -1)
        #expect(PluginWebPageController.verticalScrollIndicatorInsets(for: negative) == .zero)
        #expect(PluginWebPageController.horizontalScrollIndicatorInsets(for: negative) == .zero)
    }

    @Test func hostStylesheetPadsAllFourSafeAreaEdges() throws {
        let css = try #require(PluginWebPageController.resource("plugin-host", "css").flatMap { String(data: $0, encoding: .utf8) })
        #expect(css.contains("env(safe-area-inset-top)"), "with .never on WKWebView.scrollView, #root must clear the top bar via env(safe-area-inset-top)")
        #expect(css.contains("env(safe-area-inset-right)"))
        #expect(css.contains("env(safe-area-inset-bottom)"))
        #expect(css.contains("env(safe-area-inset-left)"))
    }

    @Test @MainActor func webPageStaysStableWithFractionalWidthAndSideSafeArea() async throws {
        let client = PluginBundleFakeClient()
        let page = PluginDashboardPage(name: "test-page", label: "Test Page", description: "", icon: "Sparkles",
                                       tabPath: "/test-page", entry: "dist/index.js", css: nil, hasAPI: false, source: "user", version: "0.1.0")
        let controller = PluginWebPageController(page: page, profile: "default", botName: "Hermes", client: client, services: nil)
        let nav = UINavigationController(rootViewController: controller)
        // Simulate Mac Settings / iPhone landscape side + bottom safe area with a fractional container width.
        nav.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 8, right: 10)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 412.5, height: 700)
        window.rootViewController = nav
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()

        for _ in 0..<80 where controller.state.phase != PluginWebPageState.Phase.ready {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(controller.state.phase == .ready)

        func findWeb(in view: UIView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for sub in view.subviews { if let found = findWeb(in: sub) { return found } }
            return nil
        }
        let web = try #require(findWeb(in: controller.view))
        #expect(web.scrollView.contentInsetAdjustmentBehavior == .never)
        #expect(web.scrollView.automaticallyAdjustsScrollIndicatorInsets == false)
        #expect(web.scrollView.adjustedContentInset == .zero)
        #expect(web.bounds.width == floor(controller.view.bounds.width))
        #expect(web.scrollView.verticalScrollIndicatorInsets == PluginWebPageController.verticalScrollIndicatorInsets(for: controller.view.safeAreaInsets))

        let padTopRaw = try await web.evaluateJavaScript("parseFloat(getComputedStyle(document.getElementById('root')).paddingTop)",
                                                         in: nil, contentWorld: .page)
        let padTop = try #require(padTopRaw as? Double)
        #expect(padTop >= Double(web.safeAreaInsets.top) + 11.5,
                "#root top padding (\(padTop)) must clear safeAreaInsets.top (\(web.safeAreaInsets.top)) + page top pad")

        // Verify zero oscillation over several layout ticks.
        var widths: Set<Int> = []
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(40))
            #expect(web.scrollView.adjustedContentInset == .zero)
            #expect(web.scrollView.contentSize.width <= web.bounds.width + 0.01)
            if let iw = try? await web.evaluateJavaScript("window.innerWidth", in: nil, contentWorld: .page) as? Int {
                widths.insert(iw)
            }
        }
        #expect(widths.count == 1, "innerWidth must never oscillate across frames; saw \(widths)")
    }
}

private final class PluginBundleFakeClient: GatewayClient, @unchecked Sendable {
    let account = GatewayAccount(id: "plugin-test", baseURL: URL(string: "http://127.0.0.1:1")!, kind: .password, username: "test", label: "Test")
    var latestReady: JSONValue? { nil }

    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        if path.hasSuffix("/dist/index.js") {
            let js = """
            window.__HERMES_PLUGINS__.register("test-page", function () {
              const React = window.__HERMES_PLUGIN_SDK__.React;
              return React.createElement("div", { className: "hq-card", style: { height: "80px" } }, "Stable");
            });
            """
            return Data(js.utf8)
        }
        return Data("{}".utf8)
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue { .object([:]) }
    func events() -> AsyncStream<GatewayEvent> { AsyncStream { _ in } }
    func connectionStates() -> AsyncStream<ConnectionState> { AsyncStream { _ in } }
    func appDidBecomeActive() {}
    func appDidEnterBackground() {}
    func shutdown() {}
}

nonisolated final class ConcurrencyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var out = 0
    private(set) var most = 0
    func enter() { lock.withLock { out += 1; most = max(most, out) } }
    func leave() { lock.withLock { out -= 1 } }
}

/// A flag the fake client's responder can set from its own task.
nonisolated final class PagesFakeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.withLock { on = true } }
    var value: Bool { lock.withLock { on } }
}
