// [asks] Real brand icons for external apps shown on Ask and Draft decision cards.
// Third-party apps resolve via `CatalogLogoStore` (with synchronous memory + disk cache hits) using an alias table
// and URL-host / email-domain inference; Apple first-party system apps (Messages, Apple Mail, Calendar, Reminders,
// Notes, Phone) use clean App-Review-safe colored rounded-rect SF Symbol tiles.

import UIKit

nonisolated enum AppBrandResolver {
    enum Spec: Equatable, Sendable {
        /// Apple first-party / generic system channel rendered with a crisp SF Symbol on a brand-tinted rounded tile.
        case firstParty(symbol: String, bgHex: UInt32, fgHex: UInt32)
        /// Third-party app icon fetched & cached through `CatalogLogoStore`, with an SF Symbol fallback while loading
        /// or offline.
        case remote(key: String, slugs: [String], site: URL?, fallbackSymbol: String)
    }

    private struct RemoteEntry {
        var key: String
        var slugs: [String]
        var site: String
        var fallback: String
    }

    private static let remotes: [String: RemoteEntry] = [
        "slack": RemoteEntry(key: "brand:slack", slugs: ["slack"], site: "https://slack.com", fallback: "number"),
        "gmail": RemoteEntry(key: "brand:gmail", slugs: ["gmail"], site: "https://mail.google.com", fallback: "envelope.fill"),
        "google mail": RemoteEntry(key: "brand:gmail", slugs: ["gmail"], site: "https://mail.google.com", fallback: "envelope.fill"),
        "spark": RemoteEntry(key: "brand:spark", slugs: ["spark"], site: "https://sparkmailapp.com", fallback: "envelope.fill"),
        "spark mail": RemoteEntry(key: "brand:spark", slugs: ["spark"], site: "https://sparkmailapp.com", fallback: "envelope.fill"),
        "outlook": RemoteEntry(key: "brand:outlook", slugs: ["outlook", "microsoft_outlook"], site: "https://outlook.live.com", fallback: "envelope.fill"),
        "microsoft outlook": RemoteEntry(key: "brand:outlook", slugs: ["outlook", "microsoft_outlook"], site: "https://outlook.live.com", fallback: "envelope.fill"),
        "linear": RemoteEntry(key: "brand:linear", slugs: ["linear"], site: "https://linear.app", fallback: "checklist"),
        "notion": RemoteEntry(key: "brand:notion", slugs: ["notion"], site: "https://notion.so", fallback: "doc.text"),
        "github": RemoteEntry(key: "brand:github", slugs: ["github"], site: "https://github.com", fallback: "chevron.left.forwardslash.chevron.right"),
        "gitlab": RemoteEntry(key: "brand:gitlab", slugs: ["gitlab"], site: "https://gitlab.com", fallback: "arrow.triangle.branch"),
        "google calendar": RemoteEntry(key: "brand:googlecalendar", slugs: ["googlecalendar"], site: "https://calendar.google.com", fallback: "calendar"),
        "gcal": RemoteEntry(key: "brand:googlecalendar", slugs: ["googlecalendar"], site: "https://calendar.google.com", fallback: "calendar"),
        "google drive": RemoteEntry(key: "brand:googledrive", slugs: ["googledrive"], site: "https://drive.google.com", fallback: "folder"),
        "google docs": RemoteEntry(key: "brand:googledrive", slugs: ["googledocs", "googledrive"], site: "https://docs.google.com", fallback: "doc.text"),
        "whatsapp": RemoteEntry(key: "brand:whatsapp", slugs: ["whatsapp"], site: "https://whatsapp.com", fallback: "bubble.left.fill"),
        "telegram": RemoteEntry(key: "brand:telegram", slugs: ["telegram"], site: "https://telegram.org", fallback: "paperplane.fill"),
        "discord": RemoteEntry(key: "brand:discord", slugs: ["discord"], site: "https://discord.com", fallback: "bubble.left.and.bubble.right.fill"),
        "teams": RemoteEntry(key: "brand:microsoft_teams", slugs: ["microsoft_teams", "msteams"], site: "https://teams.microsoft.com", fallback: "video.fill"),
        "microsoft teams": RemoteEntry(key: "brand:microsoft_teams", slugs: ["microsoft_teams", "msteams"], site: "https://teams.microsoft.com", fallback: "video.fill"),
        "ms teams": RemoteEntry(key: "brand:microsoft_teams", slugs: ["microsoft_teams", "msteams"], site: "https://teams.microsoft.com", fallback: "video.fill"),
        "x": RemoteEntry(key: "brand:twitter", slugs: ["twitter"], site: "https://x.com", fallback: "at"),
        "twitter": RemoteEntry(key: "brand:twitter", slugs: ["twitter"], site: "https://x.com", fallback: "at"),
        "jira": RemoteEntry(key: "brand:jira", slugs: ["jira"], site: "https://atlassian.com", fallback: "ticket"),
        "asana": RemoteEntry(key: "brand:asana", slugs: ["asana"], site: "https://asana.com", fallback: "checkmark.circle"),
        "figma": RemoteEntry(key: "brand:figma", slugs: ["figma"], site: "https://figma.com", fallback: "paintbrush"),
        "zoom": RemoteEntry(key: "brand:zoom", slugs: ["zoom"], site: "https://zoom.us", fallback: "video.fill"),
        "hubspot": RemoteEntry(key: "brand:hubspot", slugs: ["hubspot"], site: "https://hubspot.com", fallback: "person.2"),
        "salesforce": RemoteEntry(key: "brand:salesforce", slugs: ["salesforce"], site: "https://salesforce.com", fallback: "cloud"),
        "stripe": RemoteEntry(key: "brand:stripe", slugs: ["stripe"], site: "https://stripe.com", fallback: "creditcard"),
        "zendesk": RemoteEntry(key: "brand:zendesk", slugs: ["zendesk"], site: "https://zendesk.com", fallback: "lifepreserver"),
        "intercom": RemoteEntry(key: "brand:intercom", slugs: ["intercom"], site: "https://intercom.com", fallback: "bubble.left.fill"),
        "trello": RemoteEntry(key: "brand:trello", slugs: ["trello"], site: "https://trello.com", fallback: "rectangle.3.group"),
        "airtable": RemoteEntry(key: "brand:airtable", slugs: ["airtable"], site: "https://airtable.com", fallback: "tablecells"),
        "dropbox": RemoteEntry(key: "brand:dropbox", slugs: ["dropbox"], site: "https://dropbox.com", fallback: "tray.full"),
        "linkedin": RemoteEntry(key: "brand:linkedin", slugs: ["linkedin"], site: "https://linkedin.com", fallback: "person.crop.square"),
        "sentry": RemoteEntry(key: "brand:sentry", slugs: ["sentry"], site: "https://sentry.io", fallback: "exclamationmark.triangle.fill"),
        "pagerduty": RemoteEntry(key: "brand:pagerduty", slugs: ["pagerduty"], site: "https://pagerduty.com", fallback: "bell.badge.fill"),
        "datadog": RemoteEntry(key: "brand:datadog", slugs: ["datadog"], site: "https://datadoghq.com", fallback: "waveform.path.ecg"),
        "vercel": RemoteEntry(key: "brand:vercel", slugs: ["vercel"], site: "https://vercel.com", fallback: "triangle.fill"),
        "netlify": RemoteEntry(key: "brand:netlify", slugs: ["netlify"], site: "https://netlify.com", fallback: "globe"),
        "cloudflare": RemoteEntry(key: "brand:cloudflare", slugs: ["cloudflare"], site: "https://cloudflare.com", fallback: "cloud.fill"),
        "aws": RemoteEntry(key: "brand:aws", slugs: ["aws"], site: "https://aws.amazon.com", fallback: "server.rack"),
        "amazon web services": RemoteEntry(key: "brand:aws", slugs: ["aws"], site: "https://aws.amazon.com", fallback: "server.rack"),
        "shopify": RemoteEntry(key: "brand:shopify", slugs: ["shopify"], site: "https://shopify.com", fallback: "bag.fill"),
        "paypal": RemoteEntry(key: "brand:paypal", slugs: ["paypal"], site: "https://paypal.com", fallback: "creditcard.fill"),
        "google meet": RemoteEntry(key: "brand:googlemeet", slugs: ["googlemeet", "google_meet"], site: "https://meet.google.com", fallback: "video.fill"),
        "meet": RemoteEntry(key: "brand:googlemeet", slugs: ["googlemeet", "google_meet"], site: "https://meet.google.com", fallback: "video.fill"),
        "calendly": RemoteEntry(key: "brand:calendly", slugs: ["calendly"], site: "https://calendly.com", fallback: "calendar"),
        "clickup": RemoteEntry(key: "brand:clickup", slugs: ["clickup"], site: "https://clickup.com", fallback: "checkmark.square"),
        "monday": RemoteEntry(key: "brand:monday", slugs: ["monday"], site: "https://monday.com", fallback: "list.bullet.rectangle"),
        "monday.com": RemoteEntry(key: "brand:monday", slugs: ["monday"], site: "https://monday.com", fallback: "list.bullet.rectangle"),
        "todoist": RemoteEntry(key: "brand:todoist", slugs: ["todoist"], site: "https://todoist.com", fallback: "checkmark.circle"),
        "supabase": RemoteEntry(key: "brand:supabase", slugs: ["supabase"], site: "https://supabase.com", fallback: "cylinder.split.1x2"),
        "better stack": RemoteEntry(key: "brand:betterstack", slugs: ["betterstack"], site: "https://betterstack.com", fallback: "checkmark.shield"),
        "betterstack": RemoteEntry(key: "brand:betterstack", slugs: ["betterstack"], site: "https://betterstack.com", fallback: "checkmark.shield"),
        "circleci": RemoteEntry(key: "brand:circleci", slugs: ["circleci"], site: "https://circleci.com", fallback: "arrow.triangle.2.circlepath"),
        "front": RemoteEntry(key: "brand:front", slugs: ["front"], site: "https://frontapp.com", fallback: "tray.full"),
        "google sheets": RemoteEntry(key: "brand:googlesheets", slugs: ["googlesheets", "googledrive"], site: "https://docs.google.com", fallback: "tablecells"),
        "google chat": RemoteEntry(key: "brand:googlechat", slugs: ["googlechat", "google_chat"], site: "https://chat.google.com", fallback: "bubble.left.and.bubble.right.fill"),
        "mattermost": RemoteEntry(key: "brand:mattermost", slugs: ["mattermost"], site: "https://mattermost.com", fallback: "bubble.left.fill"),
        "basecamp": RemoteEntry(key: "brand:basecamp", slugs: ["basecamp"], site: "https://basecamp.com", fallback: "checklist"),
        "help scout": RemoteEntry(key: "brand:helpscout", slugs: ["helpscout"], site: "https://helpscout.com", fallback: "lifepreserver"),
        "helpscout": RemoteEntry(key: "brand:helpscout", slugs: ["helpscout"], site: "https://helpscout.com", fallback: "lifepreserver"),
        "loom": RemoteEntry(key: "brand:loom", slugs: ["loom"], site: "https://loom.com", fallback: "video.circle.fill"),
        "reddit": RemoteEntry(key: "brand:reddit", slugs: ["reddit"], site: "https://reddit.com", fallback: "bubble.left.and.bubble.right"),
    ]

    private static func matchesHost(_ host: String, _ domain: String) -> Bool {
        var clean = host.lowercased()
        while clean.hasSuffix(".") { clean.removeLast() }
        return clean == domain || clean.hasSuffix("." + domain)
    }

    /// Infers a concrete brand key from a link host or sender/account address when the bot wrote a generic app label
    /// such as "Email" or left `app` empty. Exact host or subdomain match only (prevents spoofing like `slack.com.evil.com`).
    static func inferredBrand(linkURL: URL? = nil, addressHints: [String] = []) -> String? {
        if let host = linkURL?.host?.lowercased() {
            if matchesHost(host, "mail.google.com") { return "gmail" }
            if matchesHost(host, "sparkmailapp.com") { return "spark" }
            if matchesHost(host, "calendar.google.com") { return "google calendar" }
            if matchesHost(host, "meet.google.com") { return "google meet" }
            if matchesHost(host, "chat.google.com") { return "google chat" }
            if matchesHost(host, "drive.google.com") { return "google drive" }
            if matchesHost(host, "docs.google.com") {
                if linkURL?.path.lowercased().contains("/spreadsheets") == true { return "google sheets" }
                return "google docs"
            }
            if matchesHost(host, "outlook.office.com") || matchesHost(host, "outlook.office365.com") || matchesHost(host, "outlook.live.com") { return "outlook" }
            if matchesHost(host, "slack.com") { return "slack" }
            if matchesHost(host, "linear.app") { return "linear" }
            if matchesHost(host, "notion.so") || matchesHost(host, "notion.site") { return "notion" }
            if matchesHost(host, "github.com") { return "github" }
            if matchesHost(host, "gitlab.com") { return "gitlab" }
            if matchesHost(host, "teams.microsoft.com") { return "microsoft teams" }
            if matchesHost(host, "discord.com") || matchesHost(host, "discordapp.com") { return "discord" }
            if matchesHost(host, "atlassian.net") { return "jira" }
            if matchesHost(host, "figma.com") { return "figma" }
            if matchesHost(host, "asana.com") { return "asana" }
            if matchesHost(host, "zoom.us") { return "zoom" }
            if matchesHost(host, "x.com") || matchesHost(host, "twitter.com") { return "twitter" }
            if matchesHost(host, "telegram.org") || matchesHost(host, "t.me") { return "telegram" }
            if matchesHost(host, "whatsapp.com") || matchesHost(host, "wa.me") { return "whatsapp" }
            if matchesHost(host, "linkedin.com") { return "linkedin" }
            if matchesHost(host, "sentry.io") { return "sentry" }
            if matchesHost(host, "pagerduty.com") { return "pagerduty" }
            if matchesHost(host, "datadoghq.com") { return "datadog" }
            if matchesHost(host, "vercel.com") { return "vercel" }
            if matchesHost(host, "netlify.com") { return "netlify" }
            if matchesHost(host, "cloudflare.com") { return "cloudflare" }
            if matchesHost(host, "aws.amazon.com") { return "aws" }
            if matchesHost(host, "stripe.com") { return "stripe" }
            if matchesHost(host, "paypal.com") { return "paypal" }
            if matchesHost(host, "shopify.com") || matchesHost(host, "myshopify.com") { return "shopify" }
            if matchesHost(host, "hubspot.com") { return "hubspot" }
            if matchesHost(host, "salesforce.com") || matchesHost(host, "force.com") { return "salesforce" }
            if matchesHost(host, "zendesk.com") { return "zendesk" }
            if matchesHost(host, "intercom.com") { return "intercom" }
            if matchesHost(host, "frontapp.com") { return "front" }
            if matchesHost(host, "trello.com") { return "trello" }
            if matchesHost(host, "airtable.com") { return "airtable" }
            if matchesHost(host, "dropbox.com") { return "dropbox" }
            if matchesHost(host, "calendly.com") { return "calendly" }
            if matchesHost(host, "clickup.com") { return "clickup" }
            if matchesHost(host, "monday.com") { return "monday" }
            if matchesHost(host, "todoist.com") { return "todoist" }
            if matchesHost(host, "supabase.com") { return "supabase" }
            if matchesHost(host, "betterstack.com") { return "better stack" }
            if matchesHost(host, "circleci.com") { return "circleci" }
            if matchesHost(host, "loom.com") { return "loom" }
            if matchesHost(host, "reddit.com") { return "reddit" }
            if matchesHost(host, "basecamp.com") { return "basecamp" }
            if matchesHost(host, "helpscout.com") { return "help scout" }
            if matchesHost(host, "mattermost.com") { return "mattermost" }
        }
        for raw in addressHints {
            let lower = raw.lowercased()
            guard let at = lower.lastIndex(of: "@") else { continue }
            let domain = String(lower[lower.index(after: at)...]).trimmingCharacters(in: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-")).inverted)
            if domain == "gmail.com" || domain == "googlemail.com" { return "gmail" }
            if domain == "outlook.com" || domain == "hotmail.com" || domain == "live.com" { return "outlook" }
            if domain == "icloud.com" || domain == "me.com" { return "apple mail" }
        }
        return nil
    }

    static func resolve(app: String, linkURL: URL? = nil, addressHints: [String] = []) -> Spec? {
        let stripped = DraftCards.split(app: app).name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = stripped.lowercased()

        // If `app` is empty or generic ("Email", "Mail", "Text", "DM", "Calendar", "Notification"), try inferring a specific provider from URL/address.
        let genericNames: Set<String> = [
            "", "email", "mail", "inbox", "text", "sms", "message", "messages", "chat", "dm",
            "calendar", "meeting", "event", "notification", "alert", "incident", "deploy", "build", "ci",
        ]
        let lookup: String
        if genericNames.contains(lower), let inferred = inferredBrand(linkURL: linkURL, addressHints: addressHints) {
            lookup = inferred
        } else {
            lookup = lower
        }

        guard !lookup.isEmpty else { return nil }

        // 1. Known third-party brands (exact alias match).
        if let entry = remotes[lookup] {
            return .remote(key: entry.key, slugs: entry.slugs, site: URL(string: entry.site), fallbackSymbol: entry.fallback)
        }

        // 2. First-party / native system apps (App-Review-safe colored SF Symbol tiles).
        switch lookup {
        case "messages", "imessage", "sms", "text", "text message", "message":
            return .firstParty(symbol: "message.fill", bgHex: 0x34C759, fgHex: 0xFFFFFF)
        case "apple mail", "icloud mail", "mail", "email", "inbox":
            return .firstParty(symbol: "envelope.fill", bgHex: 0x007AFF, fgHex: 0xFFFFFF)
        case "apple calendar", "calendar", "meeting", "event":
            return .firstParty(symbol: "calendar", bgHex: 0xFF3B30, fgHex: 0xFFFFFF)
        case "reminders", "reminder":
            return .firstParty(symbol: "checklist", bgHex: 0x007AFF, fgHex: 0xFFFFFF)
        case "notes", "apple notes":
            return .firstParty(symbol: "note.text", bgHex: 0xFFCC00, fgHex: 0x1F2328)
        case "phone", "call", "facetime":
            return .firstParty(symbol: "phone.fill", bgHex: 0x34C759, fgHex: 0xFFFFFF)
        case "missed call":
            return .firstParty(symbol: "phone.arrow.down.left.fill", bgHex: 0xFF3B30, fgHex: 0xFFFFFF)
        case "voicemail":
            return .firstParty(symbol: "recordingtape", bgHex: 0x34C759, fgHex: 0xFFFFFF)
        case "signal":
            return .firstParty(symbol: "bubble.left.fill", bgHex: 0x3A76F0, fgHex: 0xFFFFFF)
        case "incident", "outage", "alert", "monitor":
            return .firstParty(symbol: "bell.badge.fill", bgHex: 0xFF3B30, fgHex: 0xFFFFFF)
        case "deploy", "build", "ci":
            return .firstParty(symbol: "shippingbox.fill", bgHex: 0x5856D6, fgHex: 0xFFFFFF)
        case "notification":
            return .firstParty(symbol: "bell.fill", bgHex: 0x007AFF, fgHex: 0xFFFFFF)
        default:
            break
        }

        // 3. Substring check for compound names like "Slack DM", "Gmail Work", "Linear Issues".
        for (alias, entry) in remotes where alias.count >= 4 && lookup.contains(alias) {
            return .remote(key: entry.key, slugs: entry.slugs, site: URL(string: entry.site), fallbackSymbol: entry.fallback)
        }

        // 4. Unknown third-party app: try normalized Composio slug + origin site if link exists, else ConnectorSymbol.
        let compact = lookup.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
        let underscored = lookup.split { !$0.isLetter && !$0.isNumber }.joined(separator: "_")
        var slugs: [String] = []
        if !underscored.isEmpty { slugs.append(underscored) }
        if !compact.isEmpty, compact != underscored { slugs.append(compact) }
        // [alerts] The link's host is asked for an icon only when it is the app's own site ("Acme Pay" at
        // acmepay.example), never any host a bot names, and its icon is kept under that host so it can't stand in
        // for every card with the same app name.
        let origin: URL? = linkURL.flatMap { url in
            guard PublicHostPolicy.publicHTTPS(url), let host = url.host?.lowercased(),
                  siteNames(host, app: compact) else { return nil }
            let candidate = URL(string: "https://\(host)")
            return PublicHostPolicy.publicHTTPS(candidate) ? candidate : nil
        }
        let name = compact.isEmpty ? lookup : compact
        return .remote(key: origin?.host.map { "brand:\(name)|\($0)" } ?? "brand:\(name)", slugs: slugs, site: origin,
                       fallbackSymbol: ConnectorSymbol.of(stripped))
    }

    /// Whether `host`'s registrable part (its last two labels, dots removed) holds the compacted app name.
    static func siteNames(_ host: String, app compact: String) -> Bool {
        guard !compact.isEmpty else { return false }
        let labels = host.split(separator: ".")
        let registrable = labels.suffix(2)
        // A one- or two-letter name must be the whole label ("x.com"), or it would match almost any host.
        if compact.count < 3 { return registrable.first.map { String($0) == compact } ?? false }
        return registrable.joined().contains(compact)
    }

    static func resolve(ask: AskCards.Ask) -> Spec? {
        var hints: [String] = []
        if let from = ask.replyTo?.from, !from.isEmpty { hints.append(from) }
        if let to = ask.replyTo?.to, !to.isEmpty { hints.append(to) }
        if !ask.from.isEmpty { hints.append(ask.from) }
        let app = ask.app.isEmpty ? (ask.replyTo?.app ?? "") : ask.app
        return resolve(app: app, linkURL: ask.link?.url, addressHints: hints)
    }

    static func resolve(draft: DraftCards.Draft) -> Spec? {
        // [drafts] Only the sender says which app sends it: a gmail.com recipient doesn't make it a Gmail draft.
        let hints = [draft.from].filter { !$0.isEmpty }
        return resolve(app: DraftCards.name(draft), linkURL: nil, addressHints: hints)
    }

    static func resolve(alert: MessageAlertCards.Alert) -> Spec? {
        let hints = [alert.from, alert.replyTo?.from ?? "", alert.replyTo?.to ?? ""].filter { !$0.isEmpty }
        return resolve(app: alert.app, linkURL: alert.link?.url, addressHints: hints)
    }
}

/// UIKit brand icon tile for Ask & Draft card headers and receipts: fixed-slot square rounded rect that paints
/// synchronously from memory/disk cache when available and fetches asynchronously with cell-reuse cancellation.
@MainActor final class AppBrandTileView: UIView {
    private let imageView = UIImageView()
    private var spec: AppBrandResolver.Spec?
    private var loadedImage: UIImage?
    private var loadedKey: String?
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = true
        layer.cornerCurve = .continuous
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: AppBrandTileView, _) in
            view.applyAppearance()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
    }

    func configure(_ newSpec: AppBrandResolver.Spec?) {
        guard let newSpec else {
            cancel()
            spec = nil
            loadedImage = nil
            loadedKey = nil
            isHidden = true
            return
        }
        isHidden = false
        if spec == newSpec {
            // Re-check cache in case another cell finished loading the same logo while this cell stayed mounted.
            if case .remote(let key, _, _, _) = newSpec, loadedImage == nil,
               let cached = CatalogLogoStore.shared.cachedImage(key: key) {
                loadedImage = cached
                loadedKey = key
                applyAppearance()
            }
            return
        }
        cancel()
        spec = newSpec
        loadedImage = nil
        loadedKey = nil
        switch newSpec {
        case .firstParty:
            applyAppearance()
        case .remote(let key, let slugs, let site, _):
            if let cached = CatalogLogoStore.shared.cachedImage(key: key) {
                loadedImage = cached
                loadedKey = key
                applyAppearance()
            } else {
                applyAppearance()
                loadTask = Task { [weak self] in
                    let fetched = await CatalogLogoStore.shared.image(key: key, slugs: slugs, site: site)
                    guard !Task.isCancelled, let self, self.spec == newSpec else { return }
                    if let fetched {
                        self.loadedImage = fetched
                        self.loadedKey = key
                        self.applyAppearance()
                    }
                }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        layer.cornerRadius = min(7, (side * 0.27).rounded())
        let inset = imageInset(for: side)
        imageView.frame = bounds.insetBy(dx: inset, dy: inset)
        if loadedImage == nil {
            updateSymbolSize(side: side)
        }
    }

    private func imageInset(for side: CGFloat) -> CGFloat {
        guard let spec else { return 0 }
        switch spec {
        case .firstParty:
            return (side * 0.19).rounded(.down)
        case .remote(let key, _, _, _):
            if let img = loadedImage {
                let darkMark = CatalogLogoTone.isDarkMark(img, key: key)
                return (side * (darkMark ? 0.18 : 0.13)).rounded(.down)
            }
            return (side * 0.20).rounded(.down)
        }
    }

    private func updateSymbolSize(side: CGFloat) {
        guard let spec, side > 0 else { return }
        switch spec {
        case .firstParty(let symbol, _, _):
            let cfg = UIImage.SymbolConfiguration(pointSize: side * 0.52, weight: .semibold)
            imageView.image = UIImage(systemName: symbol, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
        case .remote(_, _, _, let fallback):
            guard loadedImage == nil else { return }
            let cfg = UIImage.SymbolConfiguration(pointSize: side * 0.50, weight: .medium)
            imageView.image = UIImage(systemName: fallback, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
        }
    }

    private func applyAppearance() {
        guard let spec else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        let hair = HQShape.pixel(traitCollection.displayScale)
        let side = min(bounds.width, bounds.height)
        switch spec {
        case .firstParty(let symbol, let bgHex, let fgHex):
            backgroundColor = UIColor(hex: bgHex)
            layer.borderWidth = 0
            layer.borderColor = nil
            imageView.tintColor = UIColor(hex: fgHex)
            if side > 0 {
                let cfg = UIImage.SymbolConfiguration(pointSize: side * 0.52, weight: .semibold)
                imageView.image = UIImage(systemName: symbol, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
            } else {
                imageView.image = UIImage(systemName: symbol)?.withRenderingMode(.alwaysTemplate)
            }
        case .remote(let key, _, _, let fallback):
            if let img = loadedImage {
                let darkMark = CatalogLogoTone.isDarkMark(img, key: key)
                backgroundColor = dark ? UIColor(white: 1, alpha: 0.08) : ChatPalette.fill4.resolvedColor(with: traitCollection)
                layer.borderColor = ChatPalette.decisionEdge.resolvedColor(with: traitCollection).cgColor
                layer.borderWidth = hair
                if darkMark {
                    imageView.image = img.withRenderingMode(.alwaysTemplate)
                    imageView.tintColor = ChatPalette.label
                } else {
                    imageView.image = img.withRenderingMode(.alwaysOriginal)
                    imageView.tintColor = nil
                }
            } else {
                backgroundColor = ChatPalette.fill4.resolvedColor(with: traitCollection)
                layer.borderColor = ChatPalette.decisionEdge.resolvedColor(with: traitCollection).cgColor
                layer.borderWidth = hair
                imageView.tintColor = ChatPalette.label2
                if side > 0 {
                    let cfg = UIImage.SymbolConfiguration(pointSize: side * 0.50, weight: .medium)
                    imageView.image = UIImage(systemName: fallback, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
                } else {
                    imageView.image = UIImage(systemName: fallback)?.withRenderingMode(.alwaysTemplate)
                }
            }
        }
        setNeedsLayout()
    }
}
