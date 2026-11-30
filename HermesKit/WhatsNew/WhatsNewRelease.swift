// [whats-new] Major-update highlights and curated App Store review quotes shown once after major releases, followed by
// the App Store rating screen (unless the user is in a review cooldown).
//
// How to ship a future major update:
//   1. Bump `WhatsNewRelease.current.id` to the new release key (e.g. "1.1") and update `versionLabel` + `features`.
//   2. Leave `id` unchanged on patch / bugfix updates so people only see this screen a few times a year.

import Foundation

nonisolated struct WhatsNewFeature: Equatable, Hashable, Identifiable, Sendable {
    enum Accent: String, Equatable, Hashable, Sendable {
        case tint, emerald, amber, indigo, violet
    }

    var id: String
    var symbol: String
    var accent: Accent
    var title: String
    var detail: String
}

nonisolated struct WhatsNewRelease: Equatable, Hashable, Identifiable, Sendable {
    /// Stable major-update key stored in UserDefaults (`hqn.whatsNew.lastSeenRelease`).
    /// Keep this identical across patch releases; bump it only for major feature releases.
    var id: String
    var versionLabel: String
    var title: String
    var subtitle: String
    var features: [WhatsNewFeature]

    static let current = WhatsNewRelease(
        id: "1.0.6",
        versionLabel: "1.0.6",
        title: "What’s New",
        subtitle: "Our biggest update yet, shaped by the Hermes HQ community.",
        features: [
            WhatsNewFeature(
                id: "favorites-2",
                symbol: "square.grid.2x2.fill",
                accent: .tint,
                title: "Favorites 2.0",
                detail: "A live Bento dashboard with Tasks, Approvals, Inline Ask, Jobs, and Starter Layouts."
            ),
            WhatsNewFeature(
                id: "provider-rotation",
                symbol: "arrow.triangle.2.circlepath",
                accent: .emerald,
                title: "Multi-Account Provider Rotation",
                detail: "Pool subscriptions or backup API keys with live usage bars and auto quota switching."
            ),
            WhatsNewFeature(
                id: "grouped-live-notifications",
                symbol: "bell.badge.fill",
                accent: .amber,
                title: "Grouped Live Notifications",
                detail: "Active replies, side chats, and jobs combine into one Lock Screen & Dynamic Island card."
            ),
            WhatsNewFeature(
                id: "decision-cards",
                symbol: "checkmark.bubble.fill",
                accent: .indigo,
                title: "Redesigned Ask & Draft Cards",
                detail: "Clearer decision cards with inline editing, Explain First, and travel & shopping cards."
            ),
            WhatsNewFeature(
                id: "kanban-proactivity-themes",
                symbol: "sparkles",
                accent: .violet,
                title: "Live Kanban, Proactivity & Themes",
                detail: "Real-time Kanban with voice comments, swipeable Proactivity cards, and 19 themes."
            ),
        ]
    )
}

nonisolated struct AppStoreReviewQuote: Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var rating: Int
    var title: String
    var body: String
    var author: String
    var source: String

    /// Real 5-star public App Store reviews for Hermes HQ (id6816242629).
    static let featured: [AppStoreReviewQuote] = [
        AppStoreReviewQuote(
            id: "us-omarmoori",
            rating: 5,
            title: "Best one here",
            body: "Tried many apps, this is definitely the best looking of all and all its functionality is very neat.",
            author: "Omarmoori",
            source: "App Store"
        ),
        AppStoreReviewQuote(
            id: "ca-chris",
            rating: 5,
            title: "Fantastic native app",
            body: "This app is my new favourite Hermes app. Great native iOS UX. Has a similar feel to Grok Bot but more customizable.",
            author: "Chris (X_X)",
            source: "App Store · CA"
        ),
        AppStoreReviewQuote(
            id: "jp-cecil24",
            rating: 5,
            title: "Easy to use",
            body: "Used this while waiting for the official Hermes app. Once I tried it, this one had a better UI and was way easier to use. I’m sticking with it.",
            author: "cecil_24",
            source: "App Store · JP"
        ),
    ]
}
