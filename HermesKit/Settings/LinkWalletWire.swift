// [link-wallet] Wire codec for Stripe Link wallet setup on Hermes's computer (`hermes-hq-push/link_wallet.py`).
// Lets a user connect their Link wallet so bots can complete real-world shopping checkouts with one-tap
// approval in Link. Access tokens and raw card numbers never reach the app.
//
//   GET    …/vault/link                status (cli/plugin/mcp/auth + brand/last4 card summaries)
//   POST   …/vault/link/connect        start install/configure/device-login job → {job, state}
//   GET    …/vault/link/connect/<job>  installing → configuring → authorize(url, phrase) → done | failed
//   POST   …/vault/link/add-card       {ok, url} (validated https://*.link.com manage URL)
//   DELETE …/vault/link                disconnect (link-cli auth logout)

import Foundation

nonisolated enum LinkWalletWire {
    static let route = PushPolicy.route + "/vault/link"
    static let defaultManageURL = URL(string: "https://app.link.com/settings/payment-methods")!

    struct Card: Identifiable, Equatable, Sendable {
        var id: String
        var brand: String
        var last4: String
        var isDefault: Bool

        /// "Amex ····4242" / "Visa ····4242"
        var displayName: String {
            "\(LinkWalletWire.brandName(brand)) ····\(last4)"
        }
    }

    struct Status: Equatable, Sendable {
        /// The gateway add-on exposes the Link wallet endpoints.
        var supported = false
        var cliInstalled = false
        var cliVersion = ""
        var pluginEnabled = false
        var mcpConfigured = false
        var authenticated = false
        var cards: [Card] = []
        var manageURL: URL?
        var canInstall = false

        var defaultCard: Card? {
            cards.first(where: \.isDefault) ?? cards.first
        }

        var summaryLine: String {
            guard authenticated else {
                if !cliInstalled && !canInstall {
                    return "Requires Node.js on the gateway computer"
                }
                return "Approve bot shopping checkouts in Link with one tap"
            }
            if let card = defaultCard {
                let extra = cards.count > 1 ? " · +\(cards.count - 1) more" : ""
                return "\(card.displayName)\(extra)"
            }
            return "Connected · Add a card in Link to start paying"
        }
    }

    enum Job: Equatable, Sendable {
        case installing
        case configuring
        case authorize(url: URL, phrase: String)
        case done(cards: [Card], manageURL: URL?)
        case failed(String, code: String)
    }

    /// Only allow `https://link.com` or `https://*.link.com` URLs returned by the gateway.
    static func safeLinkURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "link.com" || host.hasSuffix(".link.com")
        else { return nil }
        return url
    }

    static func brandName(_ brand: String) -> String {
        switch brand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "amex", "american_express": return "Amex"
        case "visa": return "Visa"
        case "mastercard": return "Mastercard"
        case "discover": return "Discover"
        case "diners", "diners_club": return "Diners"
        case "jcb": return "JCB"
        case "unionpay": return "UnionPay"
        case let other where !other.isEmpty:
            return other.prefix(1).uppercased() + other.dropFirst()
        default:
            return "Card"
        }
    }

    static func cards(_ body: [String: Any]?) -> [Card] {
        (body?["cards"] as? [Any] ?? []).compactMap { row in
            guard let row = row as? [String: Any],
                  let id = row["id"] as? String, !id.isEmpty,
                  let last4 = row["last4"] as? String, !last4.isEmpty
            else { return nil }
            let brand = (row["brand"] as? String) ?? "card"
            let isDefault = (row["is_default"] as? NSNumber)?.boolValue == true
            return Card(id: id, brand: brand, last4: String(last4.suffix(4)), isDefault: isDefault)
        }
    }

    static func status(_ body: [String: Any]?) -> Status {
        guard let body else { return Status() }
        func flag(_ key: String) -> Bool { (body[key] as? NSNumber)?.boolValue == true }
        return Status(
            supported: flag("supported"),
            cliInstalled: flag("cli_installed"),
            cliVersion: (body["cli_version"] as? String) ?? "",
            pluginEnabled: flag("plugin_enabled"),
            mcpConfigured: flag("mcp_configured"),
            authenticated: flag("authenticated"),
            cards: cards(body),
            manageURL: safeLinkURL(body["manage_url"] as? String),
            canInstall: flag("can_install")
        )
    }

    static func job(_ body: [String: Any]?) -> (id: String, job: Job)? {
        guard let body,
              let id = body["job"] as? String, !id.isEmpty,
              let state = body["state"] as? String
        else { return nil }
        switch state {
        case "installing":
            return (id, .installing)
        case "configuring":
            return (id, .configuring)
        case "authorize":
            let phrase = (body["phrase"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let url = safeLinkURL(body["verification_url"] as? String), !phrase.isEmpty else {
                return (id, .failed("Link did not return a valid approval URL and phrase.", code: "bad_login_response"))
            }
            return (id, .authorize(url: url, phrase: phrase))
        case "done":
            return (id, .done(cards: cards(body), manageURL: safeLinkURL(body["manage_url"] as? String)))
        case "failed":
            return (id, .failed(failure(body), code: (body["code"] as? String) ?? "failed"))
        default:
            return nil
        }
    }

    static func failure(_ body: [String: Any]?) -> String {
        let detail = (body?["detail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !detail.isEmpty { return detail }
        return "Could not connect Stripe Link. Try again."
    }
}
