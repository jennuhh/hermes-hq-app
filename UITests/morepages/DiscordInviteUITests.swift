// The Discord invite returns above the gateway. The footer link remains after dismissal.

import XCTest

final class DiscordInviteUITests: MorePagesCase {
    @MainActor func testDiscordCardClosesAndTheFooterLinkStays() throws {
        // Clear any dismissal from a previous test run, then simulate updating with the original card closed.
        launchSignedIn(["-HQDebugDiscordCard", "YES"])
        let previousDismissal = ["-hqn.more.discordInvite.closed", "YES"]
        relaunch(previousDismissal)
        tab("More")
        let card = app.cells["more-row-discord-invite"]
        XCTAssertTrue(card.waitForExistence(timeout: 5) && card.isHittable, "the renewed invite is visible without scrolling")
        let gateway = app.cells["more-row-gateway"]
        if gateway.exists { XCTAssertLessThan(card.frame.minY, gateway.frame.minY, "above the gateway card") }
        XCTAssertTrue(app.buttons["more.discord.join"].exists, "it has a Join button")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "bottom of More")).firstMatch.exists
                      || card.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "bottom of More")).firstMatch.exists,
                      "it says where the link stays")
        shot("discord-card")

        app.buttons["more.discord.close"].tap()
        XCTAssertTrue(waitUntil(5) { !app.cells["more-row-discord-invite"].exists }, "Close takes the card away")

        let link = app.buttons["more.link.discord"]
        for _ in 0..<12 where !link.isHittable { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(link.exists && link.isHittable, "the Discord pill is at More's foot")
        XCTAssertTrue(app.buttons["more.link.website"].exists && app.buttons["more.link.github"].exists, "beside Website and GitHub")
        XCTAssertEqual(abs(link.frame.midY - app.buttons["more.link.github"].frame.midY) < 2, true, "on the same line")
        shot("discord-footer")

        // The old dismissal is still present on the next launch.
        relaunch(previousDismissal)
        let bots = app.tabBars.buttons["Bots"]
        XCTAssertTrue(bots.waitForExistence(timeout: 15))
        tab("More")
        XCTAssertTrue(app.cells["more-row-gateway"].waitForExistence(timeout: 10) || app.cells["more-row-settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.cells["more-row-discord-invite"].exists, "the card stays closed after a relaunch")

        // Skip ahead to launch 19. Reopening More in the same run must not count as launch 20.
        relaunch(["-hqn.more.discordInvite.launchesSinceDismissal", "18"])
        tab("More")
        XCTAssertTrue(app.cells["more-row-settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.cells["more-row-discord-invite"].exists)
        tab("Bots")
        tab("More")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.cells["more-row-settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.cells["more-row-discord-invite"].exists)

        relaunch()
        tab("More")
        XCTAssertTrue(app.buttons["more.discord.join"].waitForExistence(timeout: 5), "the invite returns on launch 20")
    }
}
