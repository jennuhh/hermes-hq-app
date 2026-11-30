// [whats-new] Unit tests for major-update What's New gating, review cooldown, release catalog, and Settings search.

import Foundation
import Testing
@testable import HermesHQNative

@Suite struct WhatsNewGateTests {
    private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func freshInstallStampsSeenSilentlyAndNeverShows() {
        let action = WhatsNewGate.evaluateLaunch(
            releaseID: "1.0.6",
            lastSeenRelease: nil,
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: false,
            externalLaunch: false,
            isMac: false
        )
        #expect(action == .stampSeenSilently)

        let repeatFresh = WhatsNewGate.evaluateLaunch(
            releaseID: "1.0.6",
            lastSeenRelease: "1.0.6",
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: false,
            externalLaunch: false,
            isMac: false
        )
        #expect(repeatFresh == .none)
    }

    @Test func returningUserUpgradingFromPriorVersionSeesWhatsNewAndReview() {
        let action = WhatsNewGate.evaluateLaunch(
            releaseID: "1.0.6",
            lastSeenRelease: nil,
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: true,
            externalLaunch: false,
            isMac: false
        )
        #expect(action == .present(includeReview: true))
    }

    @Test func sameReleaseOrPatchDoesNotShowAgain() {
        let action = WhatsNewGate.evaluateLaunch(
            releaseID: "1.0.6",
            lastSeenRelease: "1.0.6",
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: true,
            externalLaunch: false,
            isMac: false
        )
        #expect(action == .none)
    }

    @Test func futureMajorReleaseShowsAgain() {
        let action = WhatsNewGate.evaluateLaunch(
            releaseID: "1.1",
            lastSeenRelease: "1.0.6",
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: true,
            externalLaunch: false,
            isMac: false
        )
        #expect(action == .present(includeReview: true))
    }

    @Test func reviewCooldownSkipsReviewButStillShowsWhatsNew() {
        let sixtyDaysAgo = baseDate.addingTimeInterval(-60 * 24 * 60 * 60)
        let action = WhatsNewGate.evaluateLaunch(
            releaseID: "1.1",
            lastSeenRelease: "1.0.6",
            lastReviewActionDate: sixtyDaysAgo,
            now: baseDate,
            returningUser: true,
            externalLaunch: false,
            isMac: false
        )
        #expect(action == .present(includeReview: false))

        let oneHundredTwentyOneDaysAgo = baseDate.addingTimeInterval(-121 * 24 * 60 * 60)
        let expired = WhatsNewGate.evaluateLaunch(
            releaseID: "1.1",
            lastSeenRelease: "1.0.6",
            lastReviewActionDate: oneHundredTwentyOneDaysAgo,
            now: baseDate,
            returningUser: true,
            externalLaunch: false,
            isMac: false
        )
        #expect(expired == .present(includeReview: true))
    }

    @Test func externalLaunchMacAndDebugHarnessDoNotAutoPresent() {
        let external = WhatsNewGate.evaluateLaunch(
            releaseID: "1.0.6",
            lastSeenRelease: nil,
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: true,
            externalLaunch: true,
            isMac: false
        )
        #expect(external == .none)

        let mac = WhatsNewGate.evaluateLaunch(
            releaseID: "1.0.6",
            lastSeenRelease: nil,
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: true,
            externalLaunch: false,
            isMac: true
        )
        #expect(mac == .none)
        #expect(!WhatsNewGate.supportsReviewScreen(isMac: true))
        #expect(WhatsNewGate.supportsReviewScreen(isMac: false))

        let debug = WhatsNewGate.evaluateLaunch(
            releaseID: "1.0.6",
            lastSeenRelease: nil,
            lastReviewActionDate: nil,
            now: baseDate,
            returningUser: true,
            externalLaunch: false,
            isMac: false,
            debugSuppressed: true
        )
        #expect(debug == .none)
    }

    @Test func persistenceRoundTripAndReset() {
        let suite = "WhatsNewGateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(WhatsNewGate.lastSeenRelease(in: defaults) == nil)
        #expect(WhatsNewGate.lastReviewActionDate(in: defaults) == nil)

        WhatsNewGate.markReleaseSeen("1.0.6", in: defaults)
        WhatsNewGate.recordReviewAction(at: baseDate, in: defaults)

        #expect(WhatsNewGate.lastSeenRelease(in: defaults) == "1.0.6")
        #expect(WhatsNewGate.lastReviewActionDate(in: defaults)?.timeIntervalSince1970 == baseDate.timeIntervalSince1970)

        WhatsNewGate.reset(in: defaults)
        #expect(WhatsNewGate.lastSeenRelease(in: defaults) == nil)
        #expect(WhatsNewGate.lastReviewActionDate(in: defaults) == nil)
    }
}

@Suite struct WhatsNewCatalogTests {
    @Test func currentReleaseAndFeaturedReviewsAreWellFormed() {
        let release = WhatsNewRelease.current
        #expect(release.id == "1.0.6")
        #expect(release.features.count >= 4)
        for feature in release.features {
            #expect(!feature.title.isEmpty)
            #expect(!feature.detail.isEmpty)
            #expect(!feature.symbol.isEmpty)
        }

        let reviews = AppStoreReviewQuote.featured
        #expect(reviews.count == 3)
        for quote in reviews {
            #expect(quote.rating == 5)
            #expect(!quote.title.isEmpty)
            #expect(!quote.body.isEmpty)
            #expect(!quote.author.isEmpty)
        }

        let url = WhatsNewGate.writeReviewURL.absoluteString
        #expect(url.contains("id6816242629"))
        #expect(url.contains("action=write-review"))
    }

    @Test func settingsSearchFindsWhatsNew() {
        let index = SettingsSearch.index()
        #expect(SettingsSearch.results("whats new", in: index).first?.target == .root("about:whats-new"))
        #expect(SettingsSearch.results("release notes", in: index).first?.target == .root("about:whats-new"))
    }
}
