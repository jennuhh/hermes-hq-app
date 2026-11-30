// [1password-allow] Login boxes as a local page loaded with the target service's origin as its base URL, so iOS
// shares that exact URL with password managers (Bitwarden, 1Password, Passwords) above the keyboard.
//
// iOS offers a saved login by the page's address. Plain native text fields can only advertise static Associated Domains
// baked into the app at build time, which cannot match a user's self-hosted gateway or an arbitrary site a bot visits.
// These boxes are a tiny local page loaded with the site's or gateway's origin as its base (nothing is fetched from the
// host, nothing can navigate, non-persistent storage): Bitwarden, 1Password or Passwords then shows the matching login
// right above the keyboard, one tap and Face ID fills both boxes, and typing by hand still works.

import UIKit
import WebKit

@MainActor final class LoginWebFields: UIView, WKScriptMessageHandler, WKNavigationDelegate {
    nonisolated enum Style: Equatable, Sendable {
        /// Bot login sheet (`PromptSheets.swift`): email keyboard, "you@example.com" placeholder.
        case site
        /// Gateway sign-in form (`SignInView.swift`): plain username keyboard, "Username" placeholder.
        case gateway
    }

    /// Both boxes as they are now; `filled` when a password manager put them in at once.
    var onChange: ((_ username: String, _ password: String, _ filled: Bool) -> Void)?
    /// Return in the password box.
    var onGo: (() -> Void)?
    private let web: WKWebView
    private let style: Style
    private var rowHeight: CGFloat
    private var heightConstraint: NSLayoutConstraint!
    private(set) var currentAddress: URL
    private var loaded = false

    /// Clean origin URL (`https://host[:port]/`) for an external site login; nil when the address isn't https.
    nonisolated static func address(_ origin: String) -> URL? {
        guard let url = URL(string: origin.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil else { return nil }
        return originURL(scheme: "https", url: url)
    }

    /// Clean origin URL (`https://host[:port]/`, or `http://host[:port]/` for private/Tailscale hosts) for gateway
    /// sign-in, matching `SignInAddress.normalize` and `GatewayAddress.validated`. Nil for invalid or insecure public
    /// addresses.
    nonisolated static func gatewayAddress(_ raw: String) -> URL? {
        let normalized = SignInAddress.normalize(raw)
        guard !normalized.isEmpty, let validated = try? GatewayAddress.validated(normalized),
              let scheme = validated.scheme?.lowercased() else { return nil }
        return originURL(scheme: scheme, url: validated)
    }

    private nonisolated static func originURL(scheme: String, url: URL) -> URL? {
        guard let rawHost = url.host(percentEncoded: false)?.lowercased(), !rawHost.isEmpty else { return nil }
        let host = rawHost.contains(":") && !rawHost.hasPrefix("[") ? "[\(rawHost)]" : rawHost
        let portSuffix: String
        if let port = url.port {
            let isDefault = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            portSuffix = isDefault ? "" : ":\(port)"
        } else {
            portSuffix = ""
        }
        return URL(string: "\(scheme)://\(host)\(portSuffix)/")
    }

    /// Safely encodes a Swift string as a JavaScript string literal that cannot break out of a `<script>` tag.
    nonisolated static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              var json = String(data: data, encoding: .utf8) else { return "\"\"" }
        json = json.replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return json
    }

    /// The page: two boxes, no scripts but its own, nothing loaded from anywhere.
    nonisolated static func page(font: CGFloat, style: Style = .site, rowHeight: CGFloat = 48, initialUsername: String = "") -> String {
        let inputHeight = max(40, Int(rowHeight.rounded()))
        let sidePadding = style == .gateway ? 14 : 16
        let userType = style == .gateway ? "text" : "email"
        let userPlaceholder = style == .gateway ? "Username" : "you@example.com"
        let userLabel = style == .gateway ? "Username" : "Email or Username"
        let initialU = jsStringLiteral(initialUsername)
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
        <meta name="color-scheme" content="light dark">
        <style>
        html, body { margin: 0; padding: 0; background: transparent; -webkit-text-size-adjust: none; }
        form { margin: 0; }
        input { display: block; box-sizing: border-box; width: 100%; height: \(inputHeight)px; margin: 0; padding: 0 \(sidePadding)px; border: 0; border-radius: 0;
                outline: none; background: transparent; color: -apple-system-label; font: \(Int(font))px -apple-system; -webkit-appearance: none; }
        input::placeholder { color: -apple-system-tertiary-label; }
        input:-webkit-autofill { -webkit-text-fill-color: -apple-system-label; box-shadow: 0 0 0 100px transparent inset; }
        hr { margin: 0; border: 0; height: 1px; background: -apple-system-separator; transform: scaleY(0.5); }
        </style></head><body>
        <form id="f" autocomplete="on" onsubmit="return false">
        <input id="u" name="username" type="\(userType)" autocomplete="username" placeholder="\(userPlaceholder)" aria-label="\(userLabel)" autocapitalize="none" autocorrect="off" spellcheck="false" enterkeyhint="next">
        <hr>
        <input id="p" name="password" type="password" autocomplete="current-password" placeholder="Password" aria-label="Password" enterkeyhint="go">
        </form>
        <script>
        (function () {
          var u = document.getElementById('u'), p = document.getElementById('p');
          var initialU = \(initialU);
          if (initialU) { u.value = initialU; }
          var last = {u: u.value, p: '', at: 0};
          function tell(filled) { window.webkit.messageHandlers.login.postMessage({u: u.value, p: p.value, filled: !!filled}); }
          function changed() {
            var now = Date.now(), jumpU = u.value.length - last.u.length > 2, jumpP = p.value.length - last.p.length > 2;
            var autoP = false;
            try { autoP = p.matches(':-webkit-autofill'); } catch (e) {}
            // A password manager writes both boxes in one go (or fills a password onto a prefilled username with WebKit autofill).
            var filled = u.value.length > 0 && p.value.length > 0 && jumpP && (jumpU || autoP || now - last.at < 700);
            last = {u: u.value, p: p.value, at: (jumpU || jumpP) ? now : last.at};
            tell(filled);
          }
          window.__hqReset = function (clearUser) {
            if (clearUser) { u.value = ''; last.u = ''; }
            p.value = ''; last.p = ''; last.at = 0;
          };
          u.addEventListener('input', changed); p.addEventListener('input', changed);
          u.addEventListener('change', changed); p.addEventListener('change', changed);
          u.addEventListener('keydown', function (e) { if (e.key === 'Enter') { e.preventDefault(); p.focus(); } });
          p.addEventListener('keydown', function (e) { if (e.key === 'Enter') { e.preventDefault(); window.webkit.messageHandlers.login.postMessage({go: true}); } });
        })();
        </script></body></html>
        """
    }

    init(address: URL, style: Style = .site, rowHeight: CGFloat = 48, initialUsername: String = "") {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.suppressesIncrementalRendering = true
        self.style = style
        self.rowHeight = rowHeight
        self.currentAddress = address
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        configuration.userContentController.add(WeakHandler(self), name: "login")
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.allowsLinkPreview = false
        web.accessibilityIdentifier = style == .gateway ? "sign-in.login-web" : "prompt.login-web"
        web.translatesAutoresizingMaskIntoConstraints = false
        addSubview(web)
        heightConstraint = heightAnchor.constraint(equalToConstant: Self.totalHeight(rowHeight: rowHeight))
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: topAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor),
            web.leadingAnchor.constraint(equalTo: leadingAnchor), web.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightConstraint,
        ])
        loadPage(address: address, initialUsername: initialUsername)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    nonisolated static func totalHeight(rowHeight: CGFloat) -> CGFloat {
        max(40, rowHeight.rounded()) * 2 + 1
    }

    private func loadPage(address: URL, initialUsername: String) {
        loaded = false
        currentAddress = address
        let font = min(22, max(15, HQFont.preferred(.body).pointSize))
        web.loadHTMLString(Self.page(font: font, style: style, rowHeight: rowHeight, initialUsername: initialUsername), baseURL: address)
    }

    /// Switches the local page's base URL when the gateway address changes so AutoFill matches the new host.
    func reloadIfNeeded(address: URL, username: String, rowHeight newHeight: CGFloat) {
        let roundedHeight = max(40, newHeight.rounded())
        let heightChanged = abs(roundedHeight - max(40, rowHeight.rounded())) > 0.5
        if heightChanged {
            rowHeight = newHeight
            heightConstraint.constant = Self.totalHeight(rowHeight: newHeight)
        }
        guard address != currentAddress || heightChanged else { return }
        loadPage(address: address, initialUsername: username)
    }

    /// Empties both boxes (the request went).
    func clear() {
        web.evaluateJavaScript("if(window.__hqReset){window.__hqReset(true);}else{var u=document.getElementById('u'),p=document.getElementById('p');if(u)u.value='';if(p)p.value='';}")
    }

    /// Empties only the password box (e.g. after returning from the guide or finishing sign-in).
    func clearPassword() {
        web.evaluateJavaScript("if(window.__hqReset){window.__hqReset(false);}else{var p=document.getElementById('p');if(p)p.value='';}")
    }

    /// Moves keyboard focus into either the username or password box.
    func focusField(password: Bool) {
        let id = password ? "p" : "u"
        web.evaluateJavaScript("var el=document.getElementById('\(id)');if(el)el.focus();")
    }

    // Nothing but the page itself ever loads here: no link, no form post, no redirect to the real site.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if !loaded, action.navigationType == .other { loaded = true; return .allow }
        return .cancel
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "login", let body = message.body as? [String: Any] else { return }
        if body["go"] as? Bool == true { onGo?(); return }
        onChange?(body["u"] as? String ?? "", body["p"] as? String ?? "", body["filled"] as? Bool ?? false)
    }

    /// The page's messages without the web view keeping this view alive.
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: LoginWebFields?
        init(_ target: LoginWebFields) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { target?.userContentController(controller, didReceive: message) }
        }
    }
}
