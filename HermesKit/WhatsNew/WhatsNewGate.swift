// [whats-new] Pure decision rules and UserDefaults state for the post-update What's New → App Store Review flow.
//
// Rules:
// - Never interrupts a brand-new user on first install (`returningUser == false`): stamps the current release as seen.
// - Shows once per major release (`WhatsNewRelease.current.id`) to existing users when they open the app after updating.
// - Chains directly to the custom Review screen unless the user is inside the review cooldown (120 days, aligning with
//   Apple's 3-prompts-per-365-days StoreKit limit) or running on Mac Catalyst (distributed outside the Mac App Store).
// - Recording a rating tap, written-review tap, or feedback tap starts the cooldown; simply closing the review screen
//   does not lock out future major updates months later.

import Foundation

nonisolated enum WhatsNewGate {
    /// Hermes HQ's public App Store numeric ID (`com.charlesmcdowell.dispatch`).
    static let appStoreID = "6816242629"

    /// Deep link directly to the App Store "Write a Review" sheet for Hermes HQ.
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review")!

    /// 120-day cooldown after a user rates, opens Write a Review, or sends feedback (matches Apple's 3/year cap).
    static let reviewCooldown: TimeInterval = 120 * 24 * 60 * 60

    static let lastSeenReleaseKey = "hqn.whatsNew.lastSeenRelease"
    static let lastReviewActionDateKey = "hqn.whatsNew.lastReviewActionDate"

    /// What a launch should do for the post-update flow.
    enum LaunchAction: Equatable, Sendable {
        /// Do nothing (already seen, external launch, Mac DMG, or debug test harness).
        case none
        /// Fresh install: silently stamp `releaseID` as seen so day-1 users never see "What's New".
        case stampSeenSilently
        /// Returning user on a new major release: present What's New, optionally chaining to the Review screen.
        case present(includeReview: Bool)
    }

    /// Pure decision function (unit-tested in `Tests/WhatsNew/WhatsNewTests.swift`).
    static func evaluateLaunch(
        releaseID: String,
        lastSeenRelease: String?,
        lastReviewActionDate: Date?,
        now: Date,
        returningUser: Bool,
        externalLaunch: Bool,
        isMac: Bool,
        debugSuppressed: Bool = false,
        cooldown: TimeInterval = reviewCooldown
    ) -> LaunchAction {
        guard !isMac, !debugSuppressed else { return .none }
        if !returningUser {
            return lastSeenRelease == releaseID ? .none : .stampSeenSilently
        }
        guard !externalLaunch else { return .none }
        guard lastSeenRelease != releaseID else { return .none }
        let inCooldown = isInReviewCooldown(lastReviewActionDate: lastReviewActionDate, now: now, cooldown: cooldown)
        return .present(includeReview: !inCooldown)
    }

    static func isInReviewCooldown(
        lastReviewActionDate: Date?,
        now: Date,
        cooldown: TimeInterval = reviewCooldown
    ) -> Bool {
        guard let lastReviewActionDate else { return false }
        let elapsed = now.timeIntervalSince(lastReviewActionDate)
        return elapsed >= 0 && elapsed < cooldown
    }

    /// Whether this build can show the App Store review screen (iOS & iPadOS; Mac builds ship via Sparkle DMG).
    static func supportsReviewScreen(isMac: Bool) -> Bool {
        !isMac
    }

    // MARK: - Persistence helpers

    static func lastSeenRelease(in defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastSeenReleaseKey)
    }

    static func markReleaseSeen(_ releaseID: String = WhatsNewRelease.current.id, in defaults: UserDefaults = .standard) {
        defaults.set(releaseID, forKey: lastSeenReleaseKey)
    }

    static func lastReviewActionDate(in defaults: UserDefaults = .standard) -> Date? {
        guard defaults.object(forKey: lastReviewActionDateKey) != nil else { return nil }
        let raw = defaults.double(forKey: lastReviewActionDateKey)
        return raw > 0 ? Date(timeIntervalSince1970: raw) : nil
    }

    static func recordReviewAction(at date: Date = Date(), in defaults: UserDefaults = .standard) {
        defaults.set(date.timeIntervalSince1970, forKey: lastReviewActionDateKey)
    }

    static func reset(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: lastSeenReleaseKey)
        defaults.removeObject(forKey: lastReviewActionDateKey)
    }
}
