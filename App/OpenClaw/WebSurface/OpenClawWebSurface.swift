// Shared authenticated, non-persistent WKWebView surface for OpenClaw:
// 1. Dashboard widgets (`OpenClawWidgetSurfaceView`) with full OpenClaw postMessage/MessageChannel widget host bridge
//    (`openclaw:widget-host-init`, `widget-bridge-port-offer`, `widget-bridge-request/response`, `widget-size`),
//    gateway `accessHeaders`, `viewTicket` TTL refresh, and graceful native fallback when unreachable.
// 2. Authenticated URL surfaces (`OpenClawAuthenticatedWebView`) shared with MCP Apps (Wave 6) and Portals (Wave 7),
//    stripping sensitive tokens (`openclaw_portal`, `bt`) from displayed/copyable URLs.

import SwiftUI
import UIKit
import WebKit

// MARK: - Shared URL Sanitizer, Ephemeral No-Redirect Session, Sandbox CSP & Reachability Probe

private final class OpenClawNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = OpenClawNoRedirectDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Refuse all HTTP 3xx redirects so gateway access headers never leak to another origin.
        completionHandler(nil)
    }
}

/// Shared Content-Security-Policy and WebKit content-blocker policy preventing untrusted HTML sandboxes
/// (`HTMLPageSheet`, `PageSnapshots`, `LiveTiles`, `OpenClawIsolatedHTMLSurface`, `ArtifactTextViewController`,
/// `PluginWebPage`, and OpenClaw widgets) from making unauthorized external or private-network subresource requests.
enum WebSandboxPolicy {
    /// Strict CSP for local/isolated HTML documents: allows local inline scripts/styles and `data:`/`blob:` media
    /// needed for artifact rendering, while blocking all external/loopback/LAN network subresources and frames.
    nonisolated static let localDocumentCSP =
        "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; " +
        "img-src 'self' data: blob:; font-src 'self' data: blob:; media-src 'self' data: blob:; " +
        "connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none';"

    /// Strict CSP for `hqplugin://page` plugin pages: allows self-origin `hqplugin://page` bundles, inline styles/scripts,
    /// `data:`/`blob:` media, and `connect-src 'self'` (routed through `PluginPageSchemeHandler` / native bridge),
    /// while blocking all external, loopback, and LAN network egress.
    nonisolated static let pluginPageCSP =
        "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; " +
        "img-src 'self' data: blob:; font-src 'self' data: blob:; media-src 'self' data: blob:; " +
        "connect-src 'self'; frame-src 'none'; object-src 'none'; base-uri 'self'; form-action 'self';"

    /// Strict CSP for OpenClaw widget host shell (`/host.html`).
    nonisolated static let widgetHostShellCSP =
        "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; " +
        "frame-src 'self'; object-src 'none'; base-uri 'none'; form-action 'none';"

    /// Strict baseline CSP for OpenClaw sandboxed widgets (`/widget.html`).
    nonisolated static let defaultWidgetCSP =
        "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; " +
        "img-src 'self' data: blob:; font-src 'self' data: blob:; media-src 'self' data: blob:; " +
        "connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none';"

    /// Combines the baseline widget CSP with an optional gateway-supplied `Content-Security-Policy` header.
    /// Per W3C CSP3, comma-separated policies are intersected so both policies are enforced simultaneously.
    nonisolated static func effectiveWidgetCSP(gatewayHeader: String?) -> String {
        guard let raw = gatewayHeader?
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return defaultWidgetCSP
        }
        return "\(defaultWidgetCSP), \(raw)"
    }

    /// Prepends a `<meta http-equiv="Content-Security-Policy">` tag immediately after any leading `<!doctype ...>`
    /// declaration (or at byte 0), so CSP is enforced from the start of HTML5 parsing and cannot be bypassed by
    /// commented-out `<head>` tags (e.g. `<!-- <head> -->`).
    nonisolated static func injectCSPMeta(into html: String, csp: String = localDocumentCSP) -> String {
        let escaped = csp
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(escaped)\">"
        if let range = html.range(of: #"^\s*<!doctype[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            var out = html
            out.insert(contentsOf: "\n\(meta)\n", at: range.upperBound)
            return out
        }
        return "\(meta)\n\(html)"
    }

    /// Document-start `WKUserScript` that prepends a `<meta http-equiv="Content-Security-Policy">` element before
    /// page scripts run (for `file://` pages loaded directly via `loadFileURL`).
    @MainActor
    static func cspMetaUserScript(csp: String = localDocumentCSP) -> WKUserScript {
        let jsonCSP = (try? JSONSerialization.data(withJSONObject: [csp]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let js = """
        (function(){
          try {
            var csp = (\(jsonCSP))[0];
            if (!csp) return;
            var meta = document.createElement('meta');
            meta.httpEquiv = 'Content-Security-Policy';
            meta.content = csp;
            var target = document.head || document.documentElement;
            if (target) { target.insertBefore(meta, target.firstChild); }
          } catch (_) {}
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    /// WebKit content-blocker JSON blocking all outbound HTTP(S)/WS(S)/FTP subresource egress (including loopback/LAN).
    /// Excludes top-level `document` so user-tapped links still reach `decidePolicyFor` (`LinkOpener`), while
    /// blocking all subresources (`image`, `style-sheet`, `script`, `font`, `raw` [fetch/XHR/WebSocket/sendBeacon],
    /// `svg-document`, `media`, `popup`). Uses simple DFA patterns (no `|` alternation) per WebKit content-blocker rules.
    nonisolated static let blockNetworkEgressRuleJSON = """
    [
      {
        "trigger": {
          "url-filter": "^https?://",
          "resource-type": ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "popup"]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "^wss?://"
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "^ftp://",
          "resource-type": ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "popup"]
        },
        "action": { "type": "block" }
      }
    ]
    """

    @MainActor private static var cachedRuleList: WKContentRuleList?
    @MainActor private static var compileTask: Task<WKContentRuleList?, Never>?

    /// Synchronously installs the document-start CSP meta user script and cached `WKContentRuleList` if compiled,
    /// compiling and attaching the rule list asynchronously if not yet cached.
    @MainActor
    static func harden(_ controller: WKUserContentController, csp: String = localDocumentCSP, addCSPScript: Bool = true) {
        if addCSPScript {
            controller.addUserScript(cspMetaUserScript(csp: csp))
        }
        if let cached = cachedRuleList {
            controller.add(cached)
            return
        }
        Task { @MainActor in
            if let list = await compiledEgressRuleList() {
                controller.add(list)
            }
        }
    }

    /// Awaits compilation of the network-egress `WKContentRuleList` and installs it before loading untrusted HTML.
    @MainActor
    static func installEgressRuleList(on controller: WKUserContentController) async {
        if let list = await compiledEgressRuleList() {
            controller.add(list)
        }
    }

    @MainActor
    static func compiledEgressRuleList() async -> WKContentRuleList? {
        if let cached = cachedRuleList { return cached }
        if let existing = compileTask { return await existing.value }
        let task = Task<WKContentRuleList?, Never> { @MainActor in
            guard let store = WKContentRuleListStore.default() else { return nil }
            let identifier = "hq-sandbox-block-network-egress-v1"
            let compiled: WKContentRuleList? = await withCheckedContinuation { cont in
                store.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: blockNetworkEgressRuleJSON
                ) { list, _ in
                    cont.resume(returning: list)
                }
            }
            if let compiled {
                cachedRuleList = compiled
            }
            compileTask = nil
            return compiled
        }
        compileTask = task
        return await task.value
    }
}

nonisolated enum OpenClawWebSurfacePolicy {
    /// Dedicated ephemeral `URLSession` that disables cache/cookies and refuses all HTTP redirects,
    /// preventing gateway access headers (`openClawHTTPHeaders`) from leaking across 30x redirects.
    static let noRedirectSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg, delegate: OpenClawNoRedirectDelegate.shared, delegateQueue: nil)
    }()

    static let redactedQueryParams: Set<String> = [
        "openclaw_portal",
        "bt",
        "token",
        "access_token",
        "ticket",
    ]

    /// Strips sensitive query tokens (`openclaw_portal`, `bt`, `token`, etc.) before displaying or opening externally.
    static func sanitizedDisplayURL(_ url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        if let items = comps.queryItems {
            let filtered = items.filter { !redactedQueryParams.contains($0.name.lowercased()) }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        if comps.path.lowercased().contains("mcp-app") {
            comps.fragment = nil
        }
        return comps.url ?? url
    }

    static func sanitizedDisplayString(_ raw: String) -> String {
        guard let url = URL(string: raw) else { return raw }
        return sanitizedDisplayURL(url).absoluteString
    }

    /// Lightweight HEAD reachability probe (2.5s timeout) using the ephemeral no-redirect session.
    static func probeReachable(_ url: URL, headers: [String: String] = [:]) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 2.5
        req.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (_, resp) = try await noRedirectSession.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return http.statusCode < 500
            }
            return true
        } catch {
            return false
        }
    }

    @MainActor
    static func openExternalLink(_ url: URL) {
        let sanitized = sanitizedDisplayURL(url)
        if let host = FailureAlert.topmost(MainTabController.current) {
            LinkOpener.open(sanitized, from: host)
        } else {
            LinkOpener.openOutside(sanitized)
        }
    }
}

// MARK: - Dashboard Widget Host Bridge & Surface

struct OpenClawWidgetDescriptor: Equatable, Sendable {
    var sessionKey: String
    var name: String
    var title: String
    var revision: Int
    var viewGeneration: String?
    var viewTicket: String
    var viewTicketTtlMs: Int?
    var frameUrl: String
    var sandboxUrl: String?
    var sandboxOrigin: String?
    var sandboxPort: Int?
    var declaredSummary: [String]
}

/// SwiftUI view rendering a granted OpenClaw Dashboard widget inside an isolated non-persistent `WKWebView`
/// with full widget bridge proxying (`board.data.read`, `board.action`, `board.event`, `board.prompt.authorize`),
/// `viewTicket` TTL refresh, and a clean native fallback when the gateway or sandbox is unreachable.
struct OpenClawWidgetSurfaceView: View {
    let client: any GatewayClient
    let account: GatewayAccount
    let descriptor: OpenClawWidgetDescriptor
    var minHeight: CGFloat = 240
    var maxHeight: CGFloat = 640
    var onNeedsTicketRefresh: @MainActor () async -> Void
    var onPromptDispatch: (@MainActor (String) async -> Bool)? = nil

    @State private var htmlDocument: String?
    @State private var widgetCSP: String?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var sandboxUnreachableNote: String?
    @State private var contentHeight: CGFloat = 260
    @State private var reloadNonce = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let note = sandboxUnreachableNote {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle").foregroundStyle(Color.hqOrange)
                    Text(note).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                }
            }

            if loading && htmlDocument == nil {
                HQDelayedProgressView(label: "Loading \(descriptor.title)…")
                    .frame(maxWidth: .infinity, minHeight: dp(96))
            } else if let err = errorMessage, htmlDocument == nil {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Interactive widget unavailable", systemImage: "exclamationmark.triangle")
                        .font(Font.hq(.subheadline, weight: .medium))
                        .foregroundStyle(Color.hqOrange)
                    Text(err)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                    if !descriptor.declaredSummary.isEmpty {
                        Text("Declared capabilities: \(descriptor.declaredSummary.joined(separator: " · "))")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel3)
                    }
                    HStack(spacing: 10) {
                        Button("Try again") { reloadNonce += 1 }
                            .ocButton()
                        Button("Refresh ticket") {
                            Task {
                                await onNeedsTicketRefresh()
                                reloadNonce += 1
                            }
                        }
                        .ocButton()
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.hqFill3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if let html = htmlDocument {
                OpenClawWidgetWKRepresentable(
                    client: client,
                    account: account,
                    descriptor: descriptor,
                    htmlDocument: html,
                    widgetCSP: widgetCSP,
                    onHeightChanged: { h in
                        let clamped = min(maxHeight, max(minHeight, h))
                        if abs(contentHeight - clamped) > 4 {
                            contentHeight = clamped
                        }
                    },
                    onError: { msg in
                        errorMessage = msg
                    },
                    onPromptDispatch: onPromptDispatch
                )
                .frame(height: min(maxHeight, max(minHeight, contentHeight)))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .task(id: "\(descriptor.name)|\(descriptor.revision)|\(descriptor.viewGeneration ?? "")|\(reloadNonce)") {
            await fetchWidgetHTML()
        }
        .task(id: "\(descriptor.name)|\(descriptor.viewTicket)|\(descriptor.viewTicketTtlMs ?? 0)") {
            guard let ttlMs = descriptor.viewTicketTtlMs, ttlMs > 0 else { return }
            let refreshSec = max(15.0, (Double(ttlMs) / 1000.0) * 0.75)
            try? await Task.sleep(for: .seconds(refreshSec))
            guard !Task.isCancelled else { return }
            await onNeedsTicketRefresh()
        }
    }

    private func fetchWidgetHTML() async {
        loading = true
        errorMessage = nil
        sandboxUnreachableNote = nil
        defer { loading = false }

        guard !descriptor.viewTicket.isEmpty else {
            errorMessage = "Widget view ticket is missing; refresh the dashboard."
            htmlDocument = nil
            return
        }
        guard let url = OpenClawDashboardsSupport.resolveSameOriginFrameURL(
            frameUrl: descriptor.frameUrl,
            gatewayBaseURL: account.baseURL
        ) else {
            errorMessage = "Widget frame URL is invalid or outside the active gateway origin."
            htmlDocument = nil
            return
        }

        // Check if remote separate-port sandbox is configured & unreachable (informational note while native host renders safely).
        // SECURITY: Require matching scheme AND host (never downgrading https -> http) before attaching gateway headers.
        if let probeURL = OpenClawDashboardsSupport.resolveSandboxProbeURL(
            sandboxUrl: descriptor.sandboxUrl,
            sandboxOrigin: descriptor.sandboxOrigin,
            sandboxPort: descriptor.sandboxPort,
            gatewayBaseURL: account.baseURL
        ), !OpenClawDashboardsSupport.sameOrigin(probeURL, account.baseURL) {
            let sameScheme = (probeURL.scheme ?? "").lowercased() == (account.baseURL.scheme ?? "").lowercased()
            let probeHost = (probeURL.host ?? "").lowercased()
            let baseHost = (account.baseURL.host ?? "").lowercased()
            let sameSchemeAndHost = sameScheme && !probeHost.isEmpty && probeHost == baseHost
            let probeHeaders = sameSchemeAndHost ? client.openClawHTTPHeaders : [:]
            let reachable = await OpenClawWebSurfacePolicy.probeReachable(probeURL, headers: probeHeaders)
            if !reachable {
                sandboxUnreachableNote = "Remote sandbox port is unreachable on this network; rendering via isolated native host."
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in client.openClawHTTPHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }

        do {
            let (data, resp) = try await OpenClawWebSurfacePolicy.noRedirectSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                errorMessage = "Invalid HTTP response loading widget."
                htmlDocument = nil
                widgetCSP = nil
                return
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                errorMessage = "Widget view ticket expired or unauthorized (HTTP \(http.statusCode))."
                htmlDocument = nil
                widgetCSP = nil
                await onNeedsTicketRefresh()
                return
            }
            guard (200...299).contains(http.statusCode) else {
                errorMessage = "Gateway returned HTTP \(http.statusCode) loading widget content."
                htmlDocument = nil
                widgetCSP = nil
                return
            }
            widgetCSP = http.value(forHTTPHeaderField: "Content-Security-Policy")
            htmlDocument = String(decoding: data, as: UTF8.self)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "Could not load widget content: \(error.localizedDescription)"
            htmlDocument = nil
            widgetCSP = nil
        }
    }
}

private struct OpenClawWidgetWKRepresentable: UIViewRepresentable {
    let client: any GatewayClient
    let account: GatewayAccount
    let descriptor: OpenClawWidgetDescriptor
    let htmlDocument: String
    let widgetCSP: String?
    let onHeightChanged: @MainActor (CGFloat) -> Void
    let onError: @MainActor (String) -> Void
    let onPromptDispatch: (@MainActor (String) async -> Bool)?

    func makeCoordinator() -> OpenClawWidgetCoordinator {
        OpenClawWidgetCoordinator(
            client: client,
            account: account,
            descriptor: descriptor,
            widgetCSP: widgetCSP,
            onHeightChanged: onHeightChanged,
            onError: onError,
            onPromptDispatch: onPromptDispatch
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let coord = context.coordinator
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(coord, forURLScheme: OpenClawWidgetCoordinator.scheme)
        let proxy = OpenClawWeakBridgeProxy(coord)
        config.userContentController.addScriptMessageHandler(proxy, contentWorld: .page, name: "ocWidgetBridge")
        config.userContentController.add(proxy, name: "ocWidgetSize")
        WebSandboxPolicy.harden(config.userContentController, addCSPScript: false)

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coord
        web.uiDelegate = coord
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = true
        web.allowsBackForwardNavigationGestures = false
        coord.webView = web
        coord.load(html: htmlDocument, descriptor: descriptor, widgetCSP: widgetCSP)
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(html: htmlDocument, descriptor: descriptor, widgetCSP: widgetCSP)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: OpenClawWidgetCoordinator) {
        coordinator.teardown()
    }
}

private final class OpenClawWeakBridgeProxy: NSObject, WKScriptMessageHandlerWithReply, WKScriptMessageHandler {
    weak var target: OpenClawWidgetCoordinator?
    init(_ target: OpenClawWidgetCoordinator) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let target else { replyHandler(["ok": false, "error": "Widget closed"], nil); return }
        target.handleBridgeRequest(message: message, replyHandler: replyHandler)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleSizeOrNote(message: message)
    }
}

@MainActor
private final class OpenClawWidgetCoordinator: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate {
    static let scheme = "hqocwidget"

    let client: any GatewayClient
    let account: GatewayAccount
    var descriptor: OpenClawWidgetDescriptor
    let onHeightChanged: @MainActor (CGFloat) -> Void
    let onError: @MainActor (String) -> Void
    let onPromptDispatch: (@MainActor (String) async -> Bool)?

    weak var webView: WKWebView?
    private let instanceHost = "w-\(UUID().uuidString.prefix(12).lowercased())"
    private var currentHTML = ""
    private var widgetCSP: String?
    private var lastLoadedDocumentKey = ""
    private var liveTasks: Set<ObjectIdentifier> = []

    // State emission rate-limiting & 5s coalescing matching `widget-bridge.ts`
    private var recentStatePayloads: [String: Date] = [:]
    private var stateAttemptTimes: [Date] = []

    init(
        client: any GatewayClient,
        account: GatewayAccount,
        descriptor: OpenClawWidgetDescriptor,
        widgetCSP: String?,
        onHeightChanged: @escaping @MainActor (CGFloat) -> Void,
        onError: @escaping @MainActor (String) -> Void,
        onPromptDispatch: (@MainActor (String) async -> Bool)?
    ) {
        self.client = client
        self.account = account
        self.descriptor = descriptor
        self.widgetCSP = widgetCSP
        self.onHeightChanged = onHeightChanged
        self.onError = onError
        self.onPromptDispatch = onPromptDispatch
    }

    func teardown() {
        webView?.stopLoading()
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView = nil
    }

    func load(html: String, descriptor: OpenClawWidgetDescriptor, widgetCSP: String?) {
        self.descriptor = descriptor
        self.currentHTML = html
        self.widgetCSP = widgetCSP
        self.lastLoadedDocumentKey = "\(descriptor.name)|\(descriptor.revision)|\(descriptor.viewGeneration ?? "")|\(html.hashValue)|\(widgetCSP ?? "")"
        guard let url = URL(string: "\(Self.scheme)://\(instanceHost)/host.html") else { return }
        webView?.load(URLRequest(url: url))
    }

    func update(html: String, descriptor: OpenClawWidgetDescriptor, widgetCSP: String?) {
        let oldTicket = self.descriptor.viewTicket
        self.descriptor = descriptor
        let newKey = "\(descriptor.name)|\(descriptor.revision)|\(descriptor.viewGeneration ?? "")|\(html.hashValue)|\(widgetCSP ?? "")"
        if newKey != lastLoadedDocumentKey {
            load(html: html, descriptor: descriptor, widgetCSP: widgetCSP)
        } else if oldTicket != descriptor.viewTicket, !descriptor.viewTicket.isEmpty {
            // Renew ticket in-place without reloading the widget DOM!
            if let encoded = try? JSONSerialization.data(withJSONObject: [descriptor.viewTicket]),
               let arr = String(data: encoded, encoding: .utf8) {
                webView?.evaluateJavaScript("window.__ocUpdateTicket && window.__ocUpdateTicket(\(arr)[0]);")
            }
        }
    }

    // MARK: WKURLSchemeHandler (`hqocwidget://<instanceHost>/host.html` & `/widget.html`)

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let oid = ObjectIdentifier(urlSchemeTask)
        liveTasks.insert(oid)
        guard let url = urlSchemeTask.request.url else {
            finishTask(urlSchemeTask, status: 404, type: "text/plain", data: Data())
            return
        }
        switch url.path {
        case "/host.html":
            let hostHTML = buildHostShellHTML(
                ticket: descriptor.viewTicket,
                controlUiBaseUrl: client.openClawHandshakeInfo?.controlUiUrl
            )
            finishTask(
                urlSchemeTask,
                status: 200,
                type: "text/html; charset=utf-8",
                data: Data(hostHTML.utf8),
                csp: WebSandboxPolicy.widgetHostShellCSP
            )
        case "/widget.html":
            finishTask(
                urlSchemeTask,
                status: 200,
                type: "text/html; charset=utf-8",
                data: Data(currentHTML.utf8),
                csp: WebSandboxPolicy.effectiveWidgetCSP(gatewayHeader: widgetCSP)
            )
        default:
            finishTask(urlSchemeTask, status: 404, type: "text/plain", data: Data())
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        liveTasks.remove(ObjectIdentifier(urlSchemeTask))
    }

    private func finishTask(_ task: any WKURLSchemeTask, status: Int, type: String, data: Data, csp: String? = nil) {
        let oid = ObjectIdentifier(task)
        guard liveTasks.contains(oid), let url = task.request.url else { return }
        liveTasks.remove(oid)
        var headers: [String: String] = [
            "Content-Type": type,
            "Content-Length": "\(data.count)",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        if let csp, !csp.isEmpty {
            headers["Content-Security-Policy"] = csp
        }
        let resp = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        task.didReceive(resp)
        task.didReceive(data)
        task.didFinish()
    }

    /// Trusted outer host shell embedding the widget HTML in a sandboxed iframe (`allow-scripts allow-same-origin allow-forms`)
    /// and bridging the OpenClaw MessagePort widget protocol (`openclaw:widget-bridge-port-offer` / `widget-host-init` /
    /// `widget-bridge-request` / `widget-bridge-response` / `widget-size`) to native Swift.
    private func buildHostShellHTML(ticket: String, controlUiBaseUrl: String?) -> String {
        let initObj: [String: String] = [
            "ticket": ticket,
            "controlUiBaseUrl": controlUiBaseUrl ?? "",
        ]
        let initJSON = (try? JSONSerialization.data(withJSONObject: initObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: transparent; overflow: hidden; }
          iframe { border: 0; width: 100%; height: 100%; display: block; background: transparent; }
        </style>
        </head>
        <body>
        <iframe id="oc-frame" sandbox="allow-scripts allow-forms" src="/widget.html"></iframe>
        <script>
        (function() {
          const init = \(initJSON);
          let currentTicket = init.ticket || "";
          const controlUiBaseUrl = init.controlUiBaseUrl || "";
          const frame = document.getElementById("oc-frame");
          let bridgePort = null;

          function postHostInit() {
            if (!bridgePort || !currentTicket) return;
            const msg = { type: "openclaw:widget-host-init", ticket: currentTicket };
            if (controlUiBaseUrl) msg.controlUiBaseUrl = controlUiBaseUrl;
            bridgePort.postMessage(msg);
          }

          window.__ocUpdateTicket = function(nextTicket) {
            currentTicket = nextTicket || "";
            postHostInit();
          };

          async function dispatchBridgeRequest(req) {
            if (!req || req.type !== "openclaw:widget-bridge-request") return;
            try {
              const res = await window.webkit.messageHandlers.ocWidgetBridge.postMessage({
                id: req.id,
                method: req.method,
                params: req.params || {},
                ticket: req.ticket || currentTicket
              });
              if (bridgePort) {
                bridgePort.postMessage({
                  type: "openclaw:widget-bridge-response",
                  id: req.id,
                  ok: Boolean(res && res.ok),
                  ...(res && res.ok ? { result: res.result } : { error: (res && res.error) || "Widget host request failed" })
                });
              }
            } catch (e) {
              if (bridgePort) {
                bridgePort.postMessage({
                  type: "openclaw:widget-bridge-response",
                  id: req.id,
                  ok: false,
                  error: String(e && e.message ? e.message : e)
                });
              }
            }
          }

          window.addEventListener("message", function(event) {
            if (event.source !== frame.contentWindow) return;
            const d = event.data || {};
            if (d.type === "openclaw:widget-size" && typeof d.height === "number" && Number.isFinite(d.height)) {
              window.webkit.messageHandlers.ocWidgetSize.postMessage({ height: d.height });
              return;
            }
            if (d.type === "openclaw:widget-bridge-port-offer") {
              const port = event.ports && event.ports[0];
              if (!port || bridgePort) { if (port) port.close(); return; }
              bridgePort = port;
              bridgePort.addEventListener("message", function(ev) {
                const msg = ev.data;
                if (msg && msg.type === "openclaw:widget-host-init-ack") return;
                if (msg && msg.type === "openclaw:widget-bridge-request") {
                  dispatchBridgeRequest(msg);
                }
              });
              bridgePort.start();
              postHostInit();
              return;
            }
            if (d.type === "openclaw:widget-bridge-ready") {
              postHostInit();
              return;
            }
          });

          frame.addEventListener("load", function() {
            try {
              const h = frame.contentDocument && frame.contentDocument.documentElement ? frame.contentDocument.documentElement.scrollHeight : 0;
              if (h > 60) window.webkit.messageHandlers.ocWidgetSize.postMessage({ height: h });
            } catch (_) {}
          });
        })();
        </script>
        </body>
        </html>
        """
    }

    // MARK: Native Bridge Handler (`board.data.read`, `board.action`, `board.event`, `board.prompt.authorize`, `host.open`)

    func handleSizeOrNote(message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        if let dict = message.body as? [String: Any], let h = dict["height"] as? Double, h.isFinite, h > 40 {
            onHeightChanged(CGFloat(h))
        }
    }

    func handleBridgeRequest(message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame else {
            replyHandler(["ok": false, "error": "Unauthorized widget bridge frame"], nil)
            return
        }
        guard let body = message.body as? [String: Any],
              let method = body["method"] as? String else {
            replyHandler(["ok": false, "error": "Invalid widget bridge request"], nil)
            return
        }
        let ticket = (body["ticket"] as? String) ?? ""
        guard !ticket.isEmpty, ticket == descriptor.viewTicket else {
            replyHandler(["ok": false, "error": "Widget view ticket does not match active frame"], nil)
            return
        }
        let rawParams = body["params"] as? [String: Any] ?? [:]

        Task { @MainActor [weak self] in
            guard let self else {
                replyHandler(["ok": false, "error": "Widget closed"], nil)
                return
            }
            do {
                let resultJSON = try await self.executeBridge(method: method, params: rawParams, ticket: ticket)
                let swiftObj = Self.jsonValueToFoundation(resultJSON)
                replyHandler(["ok": true, "result": swiftObj], nil)
            } catch {
                replyHandler(["ok": false, "error": OpenClawErrors.message(for: error)], nil)
            }
        }
    }

    private func executeBridge(method: String, params: [String: Any], ticket: String) async throws -> JSONValue {
        switch method {
        case "host.open":
            guard let rawUrl = params["url"] as? String,
                  OpenClawDashboardsSupport.isAllowedExternalWidgetLink(rawUrl),
                  let url = URL(string: rawUrl) else {
                throw RPCError(code: -32602, message: "Widget link URL is invalid", data: nil)
            }
            OpenClawWebSurfacePolicy.openExternalLink(url)
            return .object(["ok": .bool(true)])

        case "data.read":
            guard let bindingId = params["bindingId"] as? String, !bindingId.isEmpty else {
                throw RPCError(code: -32602, message: "bindingId is required", data: nil)
            }
            var req: [String: JSONValue] = [
                "ticket": .string(ticket),
                "bindingId": .string(bindingId),
            ]
            if let sub = params["params"] as? [String: Any], let subJSON = Self.foundationToJSONValue(sub) {
                req["params"] = subJSON
            }
            return try await client.openClawNativeRequest("board.data.read", params: .object(req), timeout: .seconds(20))

        case "action.run":
            guard let action = params["action"] as? String, !action.isEmpty else {
                throw RPCError(code: -32602, message: "action is required", data: nil)
            }
            let subJSON = (params["params"] as? [String: Any]).flatMap(Self.foundationToJSONValue) ?? .object([:])
            return try await client.openClawNativeRequest("board.action", params: .object([
                "ticket": .string(ticket),
                "action": .string(action),
                "params": subJSON,
            ]), timeout: .seconds(25))

        case "cron.trigger":
            guard let jobId = params["jobId"] as? String, !jobId.isEmpty else {
                throw RPCError(code: -32602, message: "jobId is required", data: nil)
            }
            return try await client.openClawNativeRequest("board.action", params: .object([
                "ticket": .string(ticket),
                "action": .string("cron.trigger"),
                "jobId": .string(jobId),
            ]), timeout: .seconds(25))

        case "state.emit":
            let payloadVal = Self.foundationToJSONValue(params["payload"] ?? NSNull()) ?? .null
            let data = try payloadVal.encoded()
            guard data.count <= 8192 else {
                throw RPCError(code: -32602, message: "Widget state payload exceeds 8192 UTF-8 bytes", data: nil)
            }
            let key = String(decoding: data, as: UTF8.self)
            let now = Date()
            recentStatePayloads = recentStatePayloads.filter { now.timeIntervalSince($0.value) < 5.0 }
            if recentStatePayloads[key] != nil {
                return .object(["ok": .bool(true), "appended": .bool(false), "coalesced": .bool(true)])
            }
            stateAttemptTimes = stateAttemptTimes.filter { now.timeIntervalSince($0) < 60.0 }
            guard stateAttemptTimes.count < 12 else {
                throw RPCError(code: -32602, message: "Widget state emission rate limit exceeded", data: nil)
            }
            stateAttemptTimes.append(now)
            let res = try await client.openClawNativeRequest("board.event", params: .object([
                "ticket": .string(ticket),
                "payload": payloadVal,
            ]), timeout: .seconds(15))
            recentStatePayloads[key] = Date()
            return res

        case "prompt.send":
            guard let text = params["text"] as? String, !text.isEmpty else {
                throw RPCError(code: -32602, message: "Prompt text is required", data: nil)
            }
            let auth = try await client.openClawNativeRequest("board.prompt.authorize", params: .object([
                "ticket": .string(ticket),
            ]), timeout: .seconds(15))
            let needsConfirm = auth["confirmationRequired"]?.bool ?? true
            if needsConfirm {
                let accepted = await confirmWidgetPrompt(text)
                guard accepted else {
                    throw RPCError(code: -32602, message: "Widget prompt was declined by user", data: nil)
                }
            }
            if let handler = onPromptDispatch {
                let ok = await handler(text)
                guard ok else { throw RPCError(code: -32602, message: "Widget prompt was not accepted", data: nil) }
            } else {
                _ = try await client.openClawNativeRequest("chat.send", params: .object([
                    "sessionKey": .string(descriptor.sessionKey),
                    "message": .string(text),
                    "idempotencyKey": .string(UUID().uuidString),
                ]), timeout: .seconds(30))
            }
            return .object(["ok": .bool(true)])

        default:
            throw RPCError(code: -32601, message: "Widget host method not supported: \(method)", data: nil)
        }
    }

    private func confirmWidgetPrompt(_ text: String) async -> Bool {
        await withCheckedContinuation { done in
            let alert = UIAlertController(
                title: "Send Widget Prompt?",
                message: String(text.prefix(400)),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "Send", style: .default) { _ in done.resume(returning: true) })
            if let host = FailureAlert.topmost(MainTabController.current) {
                host.present(alert, animated: true)
            } else {
                done.resume(returning: false)
            }
        }
    }

    // MARK: WKNavigationDelegate / WKUIDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if url.scheme == Self.scheme { decisionHandler(.allow); return }
        if navigationAction.navigationType == .linkActivated,
           OpenClawDashboardsSupport.isAllowedExternalWidgetLink(url.absoluteString) {
            OpenClawWebSurfacePolicy.openExternalLink(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           OpenClawDashboardsSupport.isAllowedExternalWidgetLink(url.absoluteString) {
            OpenClawWebSurfacePolicy.openExternalLink(url)
        }
        return nil
    }

    private static func jsonValueToFoundation(_ value: JSONValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let arr): return arr.map(jsonValueToFoundation)
        case .object(let dict): return dict.mapValues(jsonValueToFoundation)
        }
    }

    private static func foundationToJSONValue(_ any: Any) -> JSONValue? {
        guard JSONSerialization.isValidJSONObject([any]),
              let data = try? JSONSerialization.data(withJSONObject: [any]),
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: data),
              let first = decoded.array?.first else { return nil }
        return first
    }
}

// MARK: - Shared Authenticated URL Surface (MCP Apps in Wave 6 + Portals in Wave 7)

struct OpenClawAuthenticatedWebSurface: View {
    let title: String
    let url: URL
    let gatewayBaseURL: URL
    let headers: [String: String]
    var allowExternalOpen: Bool = true

    @State private var loading = true
    @State private var loadError: String?
    @State private var reloadNonce = 0

    var displayURL: URL {
        OpenClawWebSurfacePolicy.sanitizedDisplayURL(url)
    }

    private var canOpenDisplayURL: Bool {
        let s = (displayURL.scheme ?? "").lowercased()
        return s == "https" || s == "http"
    }

    var body: some View {
        VStack(spacing: 0) {
            if let err = loadError {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Couldn’t load \(title)", systemImage: "wifi.exclamationmark")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqOrange)
                    Text(err)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                    Text(displayURL.absoluteString)
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel3)
                    OCChipFlow {
                        Button("Try again") {
                            loading = true
                            loadError = nil
                            reloadNonce += 1
                        }
                        .ocButton(.primary)
                        if allowExternalOpen && canOpenDisplayURL {
                            Button("Open in browser") {
                                LinkOpener.openOutside(displayURL)
                            }
                            .ocButton()
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.hqGroupedPage)
            } else {
                ZStack {
                    OpenClawAuthURLWKRepresentable(
                        url: url,
                        gatewayBaseURL: gatewayBaseURL,
                        headers: headers,
                        reloadNonce: reloadNonce,
                        onLoadingChanged: { loading = $0 },
                        onError: { loadError = $0 }
                    )
                    if loading {
                        HQDelayedProgressView(label: "Loading \(title)…")
                            .padding(dp(16))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }
}

private struct OpenClawAuthURLWKRepresentable: UIViewRepresentable {
    let url: URL
    let gatewayBaseURL: URL
    let headers: [String: String]
    let reloadNonce: Int
    let onLoadingChanged: @MainActor (Bool) -> Void
    let onError: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(gatewayBaseURL: gatewayBaseURL, headers: headers, onLoadingChanged: onLoadingChanged, onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        context.coordinator.load(url, in: web, nonce: reloadNonce)
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.load(url, in: webView, nonce: reloadNonce)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let gatewayBaseURL: URL
        let headers: [String: String]
        let onLoadingChanged: @MainActor (Bool) -> Void
        let onError: @MainActor (String) -> Void
        private var lastKey = ""

        init(gatewayBaseURL: URL, headers: [String: String], onLoadingChanged: @escaping @MainActor (Bool) -> Void, onError: @escaping @MainActor (String) -> Void) {
            self.gatewayBaseURL = gatewayBaseURL
            self.headers = headers
            self.onLoadingChanged = onLoadingChanged
            self.onError = onError
        }

        func load(_ url: URL, in web: WKWebView, nonce: Int) {
            let key = "\(url.absoluteString)#\(nonce)"
            guard key != lastKey else { return }
            lastKey = key
            // SECURITY: Require strict same-origin (matching scheme, host, and port — never downgrading https -> http)
            // against the active gateway base URL before attaching gateway access headers or loading.
            guard OpenClawDashboardsSupport.sameOrigin(url, gatewayBaseURL) else {
                onLoadingChanged(false)
                onError("Surface URL is outside the active gateway origin.")
                return
            }
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            onLoadingChanged(true)
            web.load(req)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let target = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = (target.scheme ?? "").lowercased()
            if scheme == "about" {
                decisionHandler(.allow)
                return
            }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if OpenClawDashboardsSupport.sameOrigin(target, gatewayBaseURL) {
                decisionHandler(.allow)
                return
            }
            if isMainFrame,
               navigationAction.navigationType == .linkActivated,
               scheme == "https" {
                OpenClawWebSurfacePolicy.openExternalLink(target)
            }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoadingChanged(false)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            onLoadingChanged(false)
            if (error as NSError).code != NSURLErrorCancelled {
                onError(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            onLoadingChanged(false)
            if (error as NSError).code != NSURLErrorCancelled {
                onError(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.navigationType == .linkActivated,
               let target = navigationAction.request.url,
               (target.scheme ?? "").lowercased() == "https" {
                OpenClawWebSurfacePolicy.openExternalLink(target)
            }
            return nil
        }
    }
}

// MARK: - Isolated Inline HTML Surface (MCP App fallback when standaloneUrl is unavailable)

struct OpenClawIsolatedHTMLSurface: View {
    let title: String
    let html: String

    var body: some View {
        OpenClawIsolatedHTMLWKRepresentable(html: html)
            .ignoresSafeArea(edges: .bottom)
    }
}

private struct OpenClawIsolatedHTMLWKRepresentable: UIViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        WebSandboxPolicy.harden(config.userContentController, csp: WebSandboxPolicy.localDocumentCSP, addCSPScript: true)
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.load(html, in: web)
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.load(html, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var lastHTMLHash: Int?

        func load(_ html: String, in web: WKWebView) {
            let hash = html.hashValue
            guard hash != lastHTMLHash else { return }
            lastHTMLHash = hash
            let hardenedHTML = WebSandboxPolicy.injectCSPMeta(into: html, csp: WebSandboxPolicy.localDocumentCSP)
            let escaped = hardenedHTML
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            let shell = """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta http-equiv="Content-Security-Policy" content="\(WebSandboxPolicy.localDocumentCSP)">
              <meta name="viewport" content="width=device-width, initial-scale=1.0">
              <style>
                html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; }
                iframe { border: 0; width: 100%; height: 100%; display: block; }
              </style>
            </head>
            <body>
              <iframe sandbox="allow-scripts allow-forms" srcdoc="\(escaped)"></iframe>
            </body>
            </html>
            """
            web.loadHTMLString(shell, baseURL: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = (url.scheme ?? "").lowercased()
            // Allow only `about:` (`about:blank` / `about:srcdoc`); disallow `data:` navigations.
            if scheme == "about" {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated,
               OpenClawDashboardsSupport.isAllowedExternalWidgetLink(url.absoluteString) {
                OpenClawWebSurfacePolicy.openExternalLink(url)
            }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.navigationType == .linkActivated,
               let target = navigationAction.request.url,
               OpenClawDashboardsSupport.isAllowedExternalWidgetLink(target.absoluteString) {
                OpenClawWebSurfacePolicy.openExternalLink(target)
            }
            return nil
        }
    }
}
