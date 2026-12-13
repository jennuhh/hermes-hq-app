// [plugin-pages] A page plugin's page, opened in Hermes HQ: the plugin's dashboard bundle runs in a web view on HQ's own
// host (scripts/plugin-host: React, the dashboard's plugin SDK, HQ-styled components). Everything the page loads comes
// through the signed-in gateway client:
// - `hqplugin://page/…` is served by `PluginPageSchemeHandler`: the shell, the host's files from the app, and the
//   plugin's own files (`/dashboard-plugins/<name>/…`) and GET routes (`/api/plugins/<name>/…`, for pictures);
// - fetchJSON/authedFetch reach `userContentController(_:didReceive:replyHandler:)`, which sends the request with the
//   account's auth (cookies, or a Nous bearer) and allows only the plugin's own `/api/plugins/<name>/` routes.
// A bundle that can't load, never registers or crashes, and a plugin API the server hasn't mounted yet (a 404 with no
// route: Hermes must restart), each get a native message instead of a blank page.

import SwiftUI
import UIKit
import WebKit

@MainActor @Observable
final class PluginWebPageState {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(title: String, words: String)
        /// The plugin's routes aren't on the server yet: Hermes must restart to finish adding the page.
        case needsRestart
    }

    var phase: Phase = .loading { didSet { if phase != oldValue { changed?(phase) } } }
    var asking = false
    /// The controller hides the message's view once the page is up, so touches reach the web view.
    @ObservationIgnored var changed: ((Phase) -> Void)?
    var askNote: String?
    /// Mac pass round 4: the plugin's own data didn't come (Hermes or the plugin failed, or no answer), in plain words.
    /// The page draws its own error; this offers Try Again under it. Cleared by the next answer that works.
    var trouble: String?
}

final class PluginWebPageController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, WKScriptMessageHandler,
                                     KeyRefreshing {
    static let scheme = "hqplugin"

    let page: PluginDashboardPage
    let profile: String
    let botName: String
    private let client: any GatewayClient
    private let readOnlyAtOpen: Bool
    private var readOnly: Bool { readOnlyAtOpen || services?.readOnlyGateway == true }
    private weak var services: AppModel?
    let state = PluginWebPageState()
    private var web: WKWebView?
    private var webTrailing: NSLayoutConstraint?
    private var schemes: PluginPageSchemeHandler?
    private var status: UIHostingController<HQScaledRoot<PluginWebPageStatus>>?
    private var troubleBar: UIHostingController<HQScaledRoot<PluginWebPageTrouble>>?
    private var loadTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private(set) var bundle: Data?
    private(set) var stylesheet: Data?
    private let opened = ContinuousClock.now
    /// [plugin-pages-more] The bots that have this page too (More › Plugin Pages), for the bar's bot switch; empty when
    /// only this bot has it.
    var otherBots: [(profile: String, name: String)] = []

    init(page: PluginDashboardPage, profile: String, botName: String, client: any GatewayClient, services: AppModel?,
         readOnly: Bool = false) {
        self.page = page
        self.profile = profile
        self.botName = botName
        self.client = client
        self.readOnlyAtOpen = readOnly
        self.services = services
        super.init(nibName: nil, bundle: nil)
        title = page.label
        navigationItem.largeTitleDisplayMode = .never
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The page for `page`, or nil when the app has no gateway client (signed out).
    static func make(page: PluginDashboardPage, model: CapabilitiesModel) -> PluginWebPageController? {
        guard let client = model.store?.client else { return nil }
        return PluginWebPageController(page: page, profile: model.profile, botName: model.botName, client: client,
                                       services: model.services as? AppModel, readOnly: model.readOnly)
    }

    isolated deinit {
        loadTask?.cancel()
        watchdog?.cancel()
        web?.stopLoading()
        web?.pauseAllMediaPlayback()
        web?.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        web?.setAllMediaPlaybackSuspended(false)
        installBarItemTips()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        web?.pauseAllMediaPlayback()
        web?.setAllMediaPlaybackSuspended(true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncWebTrailing()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncScrollIndicators()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.groupedPage
        view.accessibilityIdentifier = "plugin-web-page"
        let reload = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak self] _ in self?.reload() })
        reload.accessibilityLabel = "Reload"
        reload.accessibilityIdentifier = "plugin-web-page.reload"
        navigationItem.rightBarButtonItem = reload
        if otherBots.count > 1 {
            Self.addBotMenu(botMenu(), to: navigationItem, title: page.label, bot: botName, identifier: "plugin-web-page.bot")
        }

        let host = UIHostingController(rootView: HQScaledRoot(PluginWebPageStatus(state: state, page: page, botName: botName,
                                                                                   retry: { [weak self] in self?.reload() },
                                                                                   restart: { [weak self] in self?.askToRestart() },
                                                                                   canAsk: canAskRestart)))
        host.view.backgroundColor = .clear
        host.sizingOptions = []
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        status = host
        // Mac pass round 3: a reload that failed drew its notice over the last page, which VoiceOver still read out
        // ("Notes Board, 3 notes" under "Couldn't Open Notes Board"): the page under a notice is hidden from it.
        state.changed = { [weak host, weak self] phase in
            host?.view.isHidden = phase == .ready
            self?.web?.accessibilityElementsHidden = phase != .ready
        }

        // Mac pass round 4: a failed read of the plugin's data gets plain words and Try Again along the page's foot.
        let bar = UIHostingController(rootView: HQScaledRoot(PluginWebPageTrouble(state: state, retry: { [weak self] in self?.reload() })))
        bar.view.backgroundColor = .clear
        bar.sizingOptions = .intrinsicContentSize
        addChild(bar)
        bar.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar.view)
        NSLayoutConstraint.activate([
            bar.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            bar.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        bar.didMove(toParent: self)
        bar.view.isHidden = true
        troubleBar = bar

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self,
                                 UITraitAccessibilityContrast.self]) { (self: PluginWebPageController, _) in
            self.restyle()
        }
        load()
    }

    // MARK: Loading

    private func load() {
        loadTask?.cancel()
        watchdog?.cancel()
        state.phase = .loading
        let client = self.client, page = self.page, profile = self.profile
        let started = ContinuousClock.now
        loadTask = Task { [weak self] in
            do {
                async let script = client.pageRest("GET", PluginDashboardPage.assetPath(name: page.name, file: page.entry, profile: profile), query: [], body: nil, timeout: 30)
                async let hostAssets: Void = Self.prepareHostAssets()
                var css: Data?
                if let file = page.css { css = try? await client.pageRest("GET", PluginDashboardPage.assetPath(name: page.name, file: file, profile: profile), query: [], body: nil, timeout: 20) }
                let bundle = try await script
                await hostAssets
                guard let self, !Task.isCancelled else { return }
                AppLog.trace("plugin-pages", "\(page.name) bundle \(bundle.count) B\(css.map { ", css \($0.count) B" } ?? "") in \(AppLog.ms(since: started)) ms")
                self.bundle = bundle
                self.stylesheet = css
                self.showWeb()
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                let status = (error as? HTTPError)?.status
                AppLog.note("plugin-pages", "\(page.name) bundle failed after \(AppLog.ms(since: started)) ms: \(status.map { "HTTP \($0)" } ?? "\(type(of: error))")")
                if status == 404 {
                    self.state.phase = .failed(title: "Couldn’t Open \(page.label)",
                                               words: "Hermes didn’t send this page’s files. Check that the plugin is on for \(self.botName) in Plugins. If it was just installed, Hermes may need a restart first.")
                } else {
                    let words = (error as? HTTPError)?.plainWords ?? (error as? LocalizedError)?.errorDescription ?? "Hermes didn’t answer."
                    self.state.phase = .failed(title: "Couldn’t Open \(page.label)", words: words)
                }
            }
        }
    }

    private func showWeb() {
        web?.removeFromSuperview()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let handler = PluginPageSchemeHandler(owner: self)
        schemes = handler
        config.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
        let content = config.userContentController
        let proxy = PluginPageWeakHandler(self)
        content.addScriptMessageHandler(proxy, contentWorld: .page, name: "hq")
        content.add(proxy, name: "hqNote")
        WebSandboxPolicy.harden(content, csp: WebSandboxPolicy.pluginPageCSP, addCSPScript: false)
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = HQPalette.groupedPage
        web.scrollView.backgroundColor = HQPalette.groupedPage
        // Never let UIKit toggle horizontal safe-area content insets based on `contentSize.width > bounds.width`:
        // on fractional widths (2x Retina Mac Settings / Catalyst 77% scaling) or responsive breakpoints with non-zero
        // side safe area, `.automatic` creates an infinite feedback loop where WebKit alternates between full and
        // inset viewport widths every frame. `host.css` pads `#root` with `env(safe-area-inset-*)` on all four edges.
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        web.scrollView.keyboardDismissMode = .interactive
        web.allowsBackForwardNavigationGestures = false
        web.accessibilityIdentifier = "plugin-web-page.web"
        #if DEBUG
        web.isInspectable = true
        #endif
        web.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(web, at: 0)
        let trailing = web.trailingAnchor.constraint(equalTo: view.trailingAnchor,
                                                     constant: Self.integralWidthTrailingInset(for: view.bounds.width))
        webTrailing = trailing
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trailing,
        ])
        self.web = web
        setContentScrollView(web.scrollView, for: .top)
        syncScrollIndicators()
        web.accessibilityElementsHidden = state.phase != .ready
        web.load(URLRequest(url: URL(string: "\(Self.scheme)://page\(pageURLPath)")!))
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !Task.isCancelled, self.state.phase == .loading else { return }
            AppLog.note("plugin-pages", "\(self.page.name) never said it was ready")
            self.state.phase = .failed(title: "\(self.page.label) Didn’t Start", words: "Its page took too long to load. Try again.")
        }
    }

    private func syncWebTrailing() {
        guard let webTrailing else { return }
        let constant = Self.integralWidthTrailingInset(for: view.bounds.width)
        if abs(webTrailing.constant - constant) > 0.001 {
            webTrailing.constant = constant
        }
    }

    private func syncScrollIndicators() {
        guard let scroll = web?.scrollView else { return }
        let vertical = Self.verticalScrollIndicatorInsets(for: view.safeAreaInsets)
        if scroll.verticalScrollIndicatorInsets != vertical {
            scroll.verticalScrollIndicatorInsets = vertical
        }
        let horizontal = Self.horizontalScrollIndicatorInsets(for: view.safeAreaInsets)
        if scroll.horizontalScrollIndicatorInsets != horizontal {
            scroll.horizontalScrollIndicatorInsets = horizontal
        }
    }

    /// Trailing inset (`<= 0`) that floors `width` to a whole point so WebKit's integer-rounded CSS viewport width
    /// never exceeds `web.bounds.width` by a fraction of a point and shows a phantom horizontal scrollbar.
    nonisolated static func integralWidthTrailingInset(for width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 1 else { return 0 }
        let remainder = width - floor(width)
        return remainder > 0.001 ? -remainder : 0
    }

    /// Vertical scrollbar insets when `contentInsetAdjustmentBehavior == .never`: keeps the indicator clear of the
    /// navigation bar and home indicator / rounded sheet foot while leaving its side inset at zero.
    nonisolated static func verticalScrollIndicatorInsets(for safeArea: UIEdgeInsets) -> UIEdgeInsets {
        UIEdgeInsets(top: max(0, safeArea.top), left: 0, bottom: max(0, safeArea.bottom), right: 0)
    }

    /// Horizontal scrollbar insets when `contentInsetAdjustmentBehavior == .never`.
    nonisolated static func horizontalScrollIndicatorInsets(for safeArea: UIEdgeInsets) -> UIEdgeInsets {
        UIEdgeInsets(top: 0, left: max(0, safeArea.left), bottom: max(0, safeArea.bottom), right: max(0, safeArea.right))
    }

    /// Keep the bot next to the tool title on Mac and in the trailing menu on iPhone.
    static func addBotMenu(_ menu: UIMenu, to item: UINavigationItem, title: String, bot: String, identifier: String) {
        #if targetEnvironment(macCatalyst)
        let pop = MacToolBar.popUp(identifier: identifier)
        MacToolBar.setTitle(bot, on: pop)
        pop.menu = menu
        pop.accessibilityLabel = "Bot: \(bot)"
        item.leftBarButtonItem = MacToolBar.lead(title: title, popUp: pop)
        item.leftItemsSupplementBackButton = true
        item.titleView = UIView()
        #else
        item.subtitle = bot
        let button = UIBarButtonItem(image: UIImage(systemName: "person.crop.circle"), menu: menu)
        button.accessibilityLabel = "Bot"
        button.accessibilityValue = bot
        button.accessibilityIdentifier = identifier
        item.rightBarButtonItems = (item.rightBarButtonItems ?? []) + [button]
        #endif
    }

    /// [plugin-pages-more] The bots that have this page; picking one shows its page in this one's place.
    private func botMenu() -> UIMenu {
        UIMenu(title: "Show For", children: otherBots.map { bot in
            UIAction(title: bot.name, state: bot.profile == profile ? .on : .off) { [weak self] _ in
                guard let self, bot.profile != self.profile, let navigation = self.navigationController,
                      let next = PluginPagesMore.open(self.page.name, profile: bot.profile) else { return }
                Haptics.play(.light)
                AppLog.trace("plugin-pages", "\(self.page.name) bot \(AppLog.tag(self.profile)) → \(AppLog.tag(bot.profile))")
                var stack = navigation.viewControllers
                guard let index = stack.firstIndex(of: self) else { return }
                stack[index] = next
                navigation.setViewControllers(stack, animated: false)
            }
        })
    }

    private func reload() {
        Haptics.play(.light)
        noteTrouble(nil)
        load()
    }

    /// [keys] Mac polish #22: View › Refresh (⌘R) reloads the page as its Reload button does; it refreshed the list
    /// behind the page, or nothing.
    var keyRefresh: (() -> Void)? { { [weak self] in self?.reload() } }

    /// The page's own path on the host (the tab's path), so a plugin reading `location.pathname` sees what the
    /// dashboard would give it.
    var pageURLPath: String {
        let path = page.tabPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "/\(page.name)"
        return path.hasPrefix("/") ? path : "/" + path
    }

    private func restyle() {
        web?.backgroundColor = HQPalette.groupedPage
        web?.scrollView.backgroundColor = HQPalette.groupedPage
        let css = PluginPageTheme.css(traitCollection)
        guard let data = try? JSONSerialization.data(withJSONObject: [css], options: []), let json = String(data: data, encoding: .utf8) else { return }
        web?.evaluateJavaScript("window.__HQ_HOST__ && window.__HQ_HOST__.theme(\(json)[0])")
    }

    // MARK: The shell

    func shellHTML() -> Data {
        let info: [String: Any] = ["name": page.name, "label": page.label, "profile": profile == "default" ? "" : profile,
                                   "readOnly": readOnly]
        let infoJSON = (try? JSONSerialization.data(withJSONObject: info)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let entry = PluginDashboardPage.assetPath(name: page.name, file: page.entry, profile: profile)
        let hostCSS = Self.resource("plugin-host", "css").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let pluginCSS = page.css.map { "<link rel=\"stylesheet\" href=\"\(PluginDashboardPage.assetPath(name: page.name, file: $0, profile: profile))\">" } ?? ""
        let html = """
        <!doctype html>
        <html lang="en"><head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(WebSandboxPolicy.pluginPageCSP)">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <title>\(Self.escape(page.label))</title>
        <style id="hq-vars">\(PluginPageTheme.css(traitCollection))</style>
        <script>window.__HQ_PAGE__ = \(infoJSON);</script>
        <script src="/__hq/tailwind.js"></script>
        <style type="text/tailwindcss">\(hostCSS)</style>
        \(pluginCSS)
        <script src="/__hq/plugin-host.js"></script>
        </head><body><div id="root"></div>
        <script src="\(entry)" data-hermes-profile="\(Self.escape(profile == "default" ? "" : profile))" onerror="window.__HQ_HOST__ && window.webkit.messageHandlers.hqNote.postMessage({kind:'state',state:'script-error',message:'The page’s script didn’t load.'})"></script>
        <script>window.__HQ_HOST__ && window.__HQ_HOST__.bundleRan();</script>
        </body></html>
        """
        return Data(html.utf8)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // Only these three immutable app resources can enter this shared cache.
    private nonisolated static let assets: [String: Data] = {
        var assets: [String: Data] = [:]
        for (name, ext) in [("plugin-host", "css"), ("plugin-host", "js"), ("tailwind", "js")] {
            if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                assets[name + "." + ext] = try? Data(contentsOf: url, options: .mappedIfSafe)
            }
        }
        return assets
    }()

    @concurrent private static func prepareHostAssets() async { _ = assets }

    static func resource(_ name: String, _ ext: String) -> Data? { assets[name + "." + ext] }

    // MARK: Requests from the page

    private static func isTrustedBridgeFrame(_ frameInfo: WKFrameInfo) -> Bool {
        frameInfo.isMainFrame
            && frameInfo.securityOrigin.protocol.lowercased() == Self.scheme
            && frameInfo.securityOrigin.host.lowercased() == "page"
    }

    /// fetchJSON/authedFetch: the plugin's own routes only, sent with the account's auth.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard Self.isTrustedBridgeFrame(message.frameInfo) else {
            AppLog.note("plugin-pages", "\(page.name) refused bridge fetch from untrusted frame/origin")
            replyHandler(["status": 403, "body": "{\"detail\":\"Unauthorized origin\"}"], nil)
            return
        }
        guard let body = message.body as? [String: Any], body["kind"] as? String == "fetch", let raw = body["path"] as? String else {
            replyHandler(["status": 400, "body": "{\"detail\":\"Bad request\"}"], nil)
            return
        }
        let method = (body["method"] as? String ?? "GET").uppercased()
        guard PluginPageBridge.permits(method: method, plugin: page.name, readOnly: readOnly) else {
            replyHandler(["status": 403, "body": "{\"detail\":\"This gateway is read-only.\"}"], nil)
            return
        }
        guard PluginPageBridge.methods.contains(method),
              let path = PluginPageBridge.allowedPath(raw, plugin: page.name, profile: profile) else {
            AppLog.note("plugin-pages", "\(page.name) asked for a route outside its own: refused")
            replyHandler(["status": 403, "body": "{\"detail\":\"HQ lets a plugin page call only its own plugin’s routes.\"}"], nil)
            return
        }
        let text = body["body"] as? String
        let client = self.client, name = page.name
        let started = ContinuousClock.now
        Task { [weak self] in
            do {
                let data = try await client.pageRest(method, path, query: [], body: text.map { Data($0.utf8) }, timeout: 60)
                AppLog.trace("plugin-pages", "\(name) \(method) \(AppLog.tag(path)) 200 \(data.count) B in \(AppLog.ms(since: started)) ms")
                self?.noteTrouble(nil)
                replyHandler(["status": 200, "body": String(decoding: data, as: UTF8.self)], nil)
            } catch let error as HTTPError {
                AppLog.note("plugin-pages", "\(name) \(method) \(AppLog.tag(path)) HTTP \(error.status) in \(AppLog.ms(since: started)) ms")
                if PluginPageBridge.routeMissing(status: error.status, body: error.body) { self?.state.phase = .needsRestart }
                // The page's error reads these words, not "502: Bad Gateway" (host.jsx errorWords).
                if error.status >= 500 || error.status == 408 || error.status == 429 { self?.noteTrouble(error.plainWords) }
                replyHandler(["status": error.status, "body": error.body ?? "", "words": error.plainWords], nil)
            } catch {
                let words = (error as? LocalizedError)?.errorDescription ?? "HQ couldn’t reach Hermes."
                AppLog.note("plugin-pages", "\(name) \(method) \(AppLog.tag(path)) failed: \(type(of: error))")
                self?.noteTrouble(words)
                replyHandler(["status": 0, "error": words], nil)
            }
        }
    }

    /// The host's notes: ready, never registered, a script error, a crash.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard Self.isTrustedBridgeFrame(message.frameInfo) else { return }
        guard let body = message.body as? [String: Any], body["kind"] as? String == "state", let what = body["state"] as? String else { return }
        let detail = (body["message"] as? String).map { String($0.prefix(300)) }
        switch what {
        case "ready":
            guard state.phase == .loading else { return }
            watchdog?.cancel()
            AppLog.trace("plugin-pages", "\(page.name) ready in \(AppLog.ms(since: opened)) ms")
            // A breath for the page's first data and its styles, so the spinner gives way to a drawn page.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.state.phase == .loading else { return }
                // The page drew before the bars' insets reached it (the Mac): start at its top, not under the bar.
                if let scroll = self.web?.scrollView { scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false) }
                HQMotion.withAnimation(.easeOut(duration: HQMotion.fade)) { self.state.phase = .ready }
                #if DEBUG
                // Shots: `-HQDebugPluginPageClick <button words>` presses that button once the page is drawn (a dialog open).
                if let words = UserDefaults.standard.string(forKey: "HQDebugPluginPageClick"), !words.isEmpty {
                    try? await Task.sleep(for: .milliseconds(1200))
                    let quoted = String(decoding: (try? JSONSerialization.data(withJSONObject: [words])) ?? Data("[\"\"]".utf8), as: UTF8.self)
                    _ = try? await self.web?.evaluateJavaScript("[...document.querySelectorAll('button')].find(b => b.textContent.trim() === \(quoted)[0])?.click()",
                                                                 in: nil, contentWorld: .page)
                }
                #endif
            }
        case "unregistered":
            guard state.phase == .loading else { return }
            AppLog.note("plugin-pages", "\(page.name) bundle ran but never registered")
            state.phase = .failed(title: "\(page.label) Didn’t Start",
                                  words: "Its page loaded but never showed itself. It may need a newer version of HQ, or of the plugin.")
        case "script-error":
            guard state.phase == .loading else { return }
            AppLog.note("plugin-pages", "\(page.name) script error: \(detail ?? "")")
            state.phase = .failed(title: "\(page.label) Didn’t Start", words: "Its page hit an error while loading" + (detail.map { ": \($0)" } ?? "."))
        case "crashed":
            AppLog.note("plugin-pages", "\(page.name) crashed: \(detail ?? "")")
            state.phase = .failed(title: "\(page.label) Stopped", words: "Its page hit an error" + (detail.map { ": \($0)" } ?? "."))
        default:
            break
        }
    }

    // MARK: Links

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == "page" {
            decisionHandler(.allow)
            return
        }
        if action.navigationType == .linkActivated,
           ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            LinkOpener.open(url, from: self)
        }
        decisionHandler(.cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        AppLog.note("plugin-pages", "\(page.name) web content process ended; reloading")
        load()
    }

    // MARK: JavaScript panels & new windows (alert / confirm / prompt / target="_blank")

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            LinkOpener.open(url, from: self)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await runConfirmPanel(message, cancel: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await runConfirmPanel(message, cancel: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await withCheckedContinuation { done in
            let alert = UIAlertController(title: page.label, message: prompt, preferredStyle: .alert)
            alert.addTextField { field in field.text = defaultText }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: alert.textFields?.first?.text ?? "") })
            guard let host = FailureAlert.topmost(self) else { done.resume(returning: nil); return }
            host.present(alert, animated: true)
        }
    }

    private func runConfirmPanel(_ message: String, cancel: Bool) async -> Bool {
        await withCheckedContinuation { done in
            let alert = UIAlertController(title: page.label, message: message, preferredStyle: .alert)
            if cancel { alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) }) }
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
            guard let host = FailureAlert.topmost(self) else { done.resume(returning: false); return }
            host.present(alert, animated: true)
        }
    }

    // MARK: Restart

    private var canAskRestart: Bool {
        guard let services, !readOnly else { return false }
        return !CloudGatewayFlow.isCloud(services.account?.baseURL) && (try? MainBotRequest.mainBot(services.bots)) != nil
    }

    private func askToRestart() {
        guard let services, !readOnly, !state.asking else { return }
        do { try services.canAskMainBot() } catch {
            state.askNote = (error as? LocalizedError)?.errorDescription ?? MainBotRequest.couldNotSend
            return
        }
        state.asking = true
        state.askNote = nil
        let text = PluginPageRestart.prompt(label: page.label, plugin: page.name, bot: botName)
        Task { [weak self, weak services] in
            defer { self?.state.asking = false }
            do {
                try await MainBotRequest.queue(text: text, title: PluginPageRestart.title(page: self?.page.label ?? "the page"),
                                               linkReady: { services?.connection == .ready })
            } catch {
                self?.state.askNote = (error as? LocalizedError)?.errorDescription ?? MainBotRequest.couldNotSend
            }
        }
    }
}

/// What the main bot is asked when a page's routes need the web server restarted.
enum PluginPageRestart {
    static func title(page: String) -> String { "Restart Hermes so \(page) opens in \(AppIdentity.current.displayName)." }

    static func prompt(label: String, plugin: String, bot: String) -> String {
        let app = AppIdentity.current.displayName
        return """
        Please restart Hermes so the \(plugin) plugin's page (\(label)) works in \(app). It's installed and on for \(bot), but the server hasn't loaded its routes yet: /api/plugins/\(plugin)/ answers 404. Do it yourself with your terminal tools; ask me only for what you can't do.

        Hermes loads a plugin's web routes only when its web server starts, so restart the server \(app) connects to (hermes dashboard or hermes serve). Find how it runs first (whether a launchd, systemd or other service manages it), then restart it the same way, keeping its arguments and profile. Restarting ends this chat's connection for a moment, so tell me before you do it, and schedule the restart in the background to start about 15 seconds after your reply, so it survives this chat (for example nohup sh -c 'sleep 15; <restart command>' >/dev/null 2>&1 &). It must run exactly once: never schedule it with launchctl submit, a LaunchAgent, cron, a systemd timer or anything else that starts it again, because a restart that repeats keeps Hermes down and locks me out. Don't restart anything else.

        When you're done, tell me in a sentence what you did.
        """
    }
}

/// The message handlers keep their target weakly (the content controller holds its handlers).
private final class PluginPageWeakHandler: NSObject, WKScriptMessageHandlerWithReply, WKScriptMessageHandler {
    weak var target: PluginWebPageController?
    init(_ target: PluginWebPageController) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let target else { replyHandler(nil, "The page has closed."); return }
        target.userContentController(controller, didReceive: message, replyHandler: replyHandler)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

// MARK: - hqplugin://page/…

/// Serves the page: the shell, the host's files, and the plugin's own files and GET routes through the gateway client.
final class PluginPageSchemeHandler: NSObject, WKURLSchemeHandler {
    private weak var owner: PluginWebPageController?
    private var live: Set<ObjectIdentifier> = []
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(owner: PluginWebPageController) { self.owner = owner }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        live.insert(id)
        guard let owner, let url = task.request.url else { fail(task, 404); return }
        let path = url.path(percentEncoded: true)
        let query = url.query(percentEncoded: true).map { "?" + $0 } ?? ""
        let page = owner.page
        switch path {
        case "/__hq/plugin-host.js": serve(task, PluginWebPageController.resource("plugin-host", "js"), type: "application/javascript")
        case "/__hq/tailwind.js": serve(task, PluginWebPageController.resource("tailwind", "js"), type: "application/javascript")
        case owner.pageURLPath, "/", "/\(page.name)": serve(task, owner.shellHTML(), type: "text/html")
        case PluginDashboardPage.assetPath(name: page.name, file: page.entry, profile: owner.profile): serve(task, owner.bundle, type: "application/javascript")
        default:
            if let file = page.css, path == PluginDashboardPage.assetPath(name: page.name, file: file, profile: owner.profile), let css = owner.stylesheet {
                serve(task, css, type: "text/css")
                return
            }
            let remote: String?
            if let asset = Self.allowedAssetPath(path, query: query, plugin: page.name, profile: owner.profile) { remote = asset }
            else if task.request.httpMethod ?? "GET" == "GET" { remote = PluginPageBridge.allowedPath(path + query, plugin: page.name, profile: owner.profile) }
            else { remote = nil }
            guard let remote else { fail(task, 404); return }
            let client = owner.clientForAssets
            requests[id] = Task { [weak self] in
                defer { self?.requests[id] = nil }
                do {
                    let data = try await client.pageRest("GET", remote, query: [], body: nil, timeout: 30)
                    self?.serve(task, data, type: Self.type(of: path))
                } catch let error as HTTPError {
                    self?.fail(task, error.status)
                } catch {
                    self?.fail(task, 502)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        requests.removeValue(forKey: ObjectIdentifier(task))?.cancel()
        live.remove(ObjectIdentifier(task))
    }

    private func serve(_ task: any WKURLSchemeTask, _ data: Data?, type: String) {
        guard live.contains(ObjectIdentifier(task)), let url = task.request.url else { return }
        guard let data else { fail(task, 404); return }
        live.remove(ObjectIdentifier(task))
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": type,
                "Content-Length": "\(data.count)",
                "Cache-Control": "no-store",
                "Content-Security-Policy": WebSandboxPolicy.pluginPageCSP,
                "X-Content-Type-Options": "nosniff",
            ]
        )!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: any WKURLSchemeTask, _ status: Int) {
        guard live.contains(ObjectIdentifier(task)), let url = task.request.url else { return }
        live.remove(ObjectIdentifier(task))
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"])!
        task.didReceive(response)
        task.didReceive(Data())
        task.didFinish()
    }

    /// Validates a plugin asset request path strictly inside `/dashboard-plugins/[@<profile>/]<plugin>/`,
    /// rejecting percent-encoded traversal (`%2e%2e`, trailing `/..`, `.`), backslashes, and control/null bytes.
    nonisolated static func allowedAssetPath(_ path: String, query: String = "", plugin: String, profile: String) -> String? {
        let raw = path + query
        guard path.hasPrefix("/"), !path.hasPrefix("//"), raw.count < 8192,
              !raw.unicodeScalars.contains(where: { $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        let assets = PluginDashboardPage.assetPath(name: plugin, file: "", profile: profile)
        guard path.hasPrefix(assets),
              let decoded = path.removingPercentEncoding,
              let decodedAssets = assets.removingPercentEncoding,
              !decoded.unicodeScalars.contains(where: { $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F }),
              decoded.hasPrefix(decodedAssets),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
              !decoded.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
              let components = URLComponents(string: "https://page.invalid" + raw),
              components.path.hasPrefix(decodedAssets),
              !components.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return raw
    }

    static func type(of path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "js", "mjs": "application/javascript"
        case "css": "text/css"
        case "json", "map": "application/json"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "woff2": "font/woff2"
        case "woff": "font/woff"
        case "ttf": "font/ttf"
        case "html": "text/html"
        default: "application/octet-stream"
        }
    }
}

extension PluginWebPageController {
    var clientForAssets: any GatewayClient { client }

    /// Shows or clears the foot's Try Again (only over a page that's up: a notice of its own has one already).
    func noteTrouble(_ words: String?) {
        guard state.trouble != words else { return }
        state.trouble = words
        troubleBar?.view.isHidden = words == nil
        HQAnnounce.say(words, priority: .high)
    }
}

/// Mac pass round 4: plain words for a plugin page whose data didn't come, and Try Again, on a bar along its foot.
struct PluginWebPageTrouble: View {
    @Bindable var state: PluginWebPageState
    let retry: () -> Void

    var body: some View {
        if let words = state.trouble, state.phase == .ready {
            HStack(spacing: dp(12)) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.hqOrange).accessibilityHidden(true)
                Text(words).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again", action: retry).hqBorderedButtonStyle()
                    .accessibilityIdentifier("plugin-web-page.trouble-retry")
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous))
            .padding(.horizontal, dp(16))
            .padding(.bottom, dp(16))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("plugin-web-page.trouble")
        }
    }
}

// MARK: - The native message over the page

struct PluginWebPageStatus: View {
    @Bindable var state: PluginWebPageState
    let page: PluginDashboardPage
    let botName: String
    let retry: () -> Void
    let restart: () -> Void
    let canAsk: Bool

    var body: some View {
        Group {
            switch state.phase {
            case .ready:
                Color.clear.allowsHitTesting(false)
            case .loading:
                VStack(spacing: dp(12)) {
                    ProgressView()
                    Text("Opening \(page.label)…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.hqGroupedPage)
                .accessibilityIdentifier("plugin-web-page.loading")
            case .failed(let title, let words):
                message(symbol: "exclamationmark.triangle", title: title, words: words) {
                    Button("Try Again", action: retry).hqEmptyActionButtonStyle(glass: true)
                        .accessibilityIdentifier("plugin-web-page.retry")
                }
                .accessibilityIdentifier("plugin-web-page.failed")
            case .needsRestart:
                message(symbol: "arrow.clockwise.circle", title: "Restart Hermes to Finish",
                        words: "\(page.label) is installed, but Hermes loads a plugin’s web routes only when its web server starts. Restart Hermes once and this page will work.") {
                    VStack(spacing: dp(10)) {
                        if canAsk {
                            Button(state.asking ? "Asking…" : "Ask Hermes to Restart", action: restart)
                                .hqEmptyActionButtonStyle(glass: true)
                                .disabled(state.asking)
                                .accessibilityIdentifier("plugin-web-page.ask-restart")
                        }
                        Button("Try Again", action: retry).hqBorderedButtonStyle()
                            .accessibilityIdentifier("plugin-web-page.retry")
                        if let note = state.askNote {
                            Text(note).font(Font.hq(.footnote)).foregroundStyle(Color.hqRed).multilineTextAlignment(.center)
                        }
                    }
                }
                .accessibilityIdentifier("plugin-web-page.restart")
            }
        }
        .animation(HQMotion.swiftUI(.easeOut(duration: HQMotion.fade)), value: state.phase)
    }

    /// [design-study step 2] The one empty state (`HQEmptyStateView`).
    private func message<Actions: View>(symbol: String, title: String, words: String, @ViewBuilder actions: @escaping () -> Actions) -> some View {
        HQEmptyStateView(symbol: symbol, title: title, text: words, background: Color.hqGroupedPage, actions: actions)
    }
}

extension GatewayClient {
    /// A REST call with its own time limit where the client takes one (the live client); the plain call otherwise.
    nonisolated func pageRest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?, timeout: TimeInterval) async throws -> Data {
        try await self.rest(method, path, query: query, body: body, timeout: timeout)
    }
}
