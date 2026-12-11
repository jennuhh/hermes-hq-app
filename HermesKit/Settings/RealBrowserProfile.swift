// Rules for `browser.use_real_profile` ("Use My Real Browser Profile").
//
// In Hermes (`tools/browser_use_cli.py`), `browser.cdp_url` takes strict precedence over `browser.use_real_profile`.
// Because HQ's browser add-on (`hermes-hq-browser`) writes a loopback `browser.cdp_url` (such as
// `http://127.0.0.1:9222`) into each bot's `config.yaml`, turning `browser.use_real_profile` on without clearing that
// managed `cdp_url` leaves Hermes attached to HQ's managed Chrome instead of snapshotting the user's default browser
// (Chrome, Edge, Brave, or Chromium) with their saved logins.

import Foundation

nonisolated enum RealBrowserProfile {
    static let key = "browser.use_real_profile"
    static let cdpURLKey = "browser.cdp_url"
    static let cloudProviderKey = "browser.cloud_provider"
    static let engineKey = "browser.engine"
    static let pageKey = "browser.profile"

    /// What currently prevents `browser.use_real_profile` from taking effect, if anything.
    enum Conflict: Equatable, Sendable {
        /// HQ's managed loopback Chrome (`http://127.0.0.1:9222`, etc.) is still overriding `use_real_profile`.
        case managedLocalCDP(String)
        /// A hand-configured remote or fixed-id `browser.cdp_url` is overriding `use_real_profile`.
        case customCDP(String)
        /// A cloud browser provider is configured, so ordinary browsing stays in the cloud.
        case cloudProvider(String)
        /// `browser.engine: lightpanda` cannot load a Chromium profile.
        case lightpanda

        var message: String {
            switch self {
            case .managedLocalCDP:
                "HQ’s managed browser is still overriding this setting, so Hermes isn’t using your default browser’s logins yet."
            case .customCDP:
                "A custom browser address (browser.cdp_url) is overriding this setting, so Hermes isn’t using your default browser’s logins."
            case .cloudProvider:
                "Cloud browsing is turned on for this bot, so normal browsing uses the cloud browser instead of your default browser."
            case .lightpanda:
                "Lightpanda is set as the browser engine and can’t load a real Chromium browser profile."
            }
        }

        var actionTitle: String? {
            switch self {
            case .managedLocalCDP: "Use My Default Browser"
            case .customCDP: "Clear Browser Address"
            case .cloudProvider: nil
            case .lightpanda: "Switch Engine to Automatic"
            }
        }
    }

    private static let nonCloudProviders: Set<String> = ["", "local", "none", "off", "false", "camofox"]

    /// Loopback discovery root (`http://` or `ws://` on `127.0.0.1`, `localhost`, or `[::1]` with a port and no path
    /// beyond an optional trailing slash), matching `hermes-hq-browser`'s `fleet.LOCAL`.
    static func isManagedLocalCDP(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed) else { return false }
        let scheme = (components.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "ws" else { return false }
        guard components.user == nil, components.password == nil, components.query == nil, components.fragment == nil else { return false }
        let host = (components.host ?? "").lowercased()
        guard host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]" else { return false }
        guard let port = components.port, (1...65535).contains(port) else { return false }
        return components.path.isEmpty || components.path == "/"
    }

    /// Trimmed `browser.cdp_url` from a config record, or nil when empty/absent.
    static func cdpURL(in config: JSONValue?) -> String? {
        guard let raw = config.flatMap({ ConfigPath.get($0, cdpURLKey)?.string })?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    /// Returns the active override blocking `browser.use_real_profile`, or nil when the toggle is off or clear to run.
    static func conflict(in config: JSONValue?) -> Conflict? {
        guard let config, ConfigPath.get(config, key)?.bool == true else { return nil }
        if let url = cdpURL(in: config) {
            return isManagedLocalCDP(url) ? .managedLocalCDP(url) : .customCDP(url)
        }
        if let provider = ConfigPath.get(config, cloudProviderKey)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !nonCloudProviders.contains(provider.lowercased()) {
            return .cloudProvider(provider)
        }
        if let engine = ConfigPath.get(config, engineKey)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           engine.lowercased() == "lightpanda" {
            return .lightpanda
        }
        return nil
    }
}
