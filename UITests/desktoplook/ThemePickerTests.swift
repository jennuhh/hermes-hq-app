import XCTest

/// Run against the built-in demo so switching between catalogs never needs credentials.
final class ThemePickerTests: XCTestCase {
    @MainActor private func open(_ side: String, look: Bool = false, scale: Int = 100,
                                 reset: Bool = true, appearance: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-HQDemoLists", "-HQDemoStill", "YES", "-HQDebugThemeSide", side,
            "-HQDebugDesktopLook", look ? "YES" : "NO", "-HQDebugUIScale", String(scale)
        ]
        if reset { app.launchArguments += ["-HQDebugResetTheme", "YES"] }
        app.launchArguments += appearance
            ? ["-HQDebugOpenSettings", "YES", "-HQDebugOpenAppearance", "YES"]
            : ["-HQDebugOpenTheme", "YES"]
        app.launch()
        return app
    }

    @MainActor func testPicksFollowTheServiceAcrossLaunches() {
        let hermes = open("hermes")
        let paper = hermes.buttons["theme.skin.paper"]
        XCTAssertTrue(paper.waitForExistence(timeout: 12))
        XCTAssertFalse(hermes.buttons["theme.skin.oc-claw"].exists)
        paper.tap()
        XCTAssertTrue(paper.wait(for: \.isSelected, toEqual: true, timeout: 5))
        hermes.terminate()

        let claw = open("openclaw", look: true, reset: false)
        let dash = claw.buttons["theme.skin.oc-dash"]
        XCTAssertTrue(dash.waitForExistence(timeout: 12))
        XCTAssertFalse(claw.buttons["theme.skin.paper"].exists)
        dash.tap()
        XCTAssertTrue(dash.wait(for: \.isSelected, toEqual: true, timeout: 5))
        claw.terminate()

        let again = open("hermes", reset: false)
        XCTAssertTrue(again.buttons["theme.skin.paper"].wait(for: \.isSelected, toEqual: true, timeout: 12))
        again.terminate()
        let native = open("openclaw", reset: false)
        XCTAssertTrue(native.buttons["theme.skin.oc-dash"].wait(for: \.isSelected, toEqual: true, timeout: 12))
    }

    @MainActor func testHazeFollowsAppearanceAfterRelaunchInTheHermesLook() {
        let app = open("hermes", appearance: true)
        let row = app.hqAppearance(app.buttons["settings.theme-row"])
        XCTAssertTrue(row.isHittable)
        row.tap()
        let card = app.buttons["theme.skin.factory-dark"]
        for _ in 0..<10 where !(card.exists && card.isHittable) { app.swipeUp() }
        XCTAssertTrue(card.isHittable)
        XCTAssertTrue(card.label.hasPrefix("Haze, "))
        XCTAssertFalse(card.label.contains("Only"))
        card.tap()
        XCTAssertTrue(card.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.terminate()

        let again = open("hermes", look: true, reset: false, appearance: true)
        let saved = again.hqAppearance(again.buttons["settings.theme-row"])
        XCTAssertTrue(saved.label.contains("Haze") || saved.value as? String == "Haze")
        let appearance = again.hqAppearance(again.buttons["settings.appearance"])
        for mode in ["Dark", "Light", "System"] {
            appearance.tap()
            let option = again.buttons[mode].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", mode), object: appearance)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        }
    }

    @MainActor func testGridAtLargeScaleAndContourSwitch() {
        let claw = open("openclaw", scale: 150)
        let first = claw.buttons["theme.skin.oc-claw"]
        let second = claw.buttons["theme.skin.oc-knot"]
        XCTAssertTrue(second.waitForExistence(timeout: 12))
        if claw.frame.width < 440 {
            XCTAssertLessThanOrEqual(first.frame.maxY, second.frame.minY)
            XCTAssertEqual(first.frame.width, second.frame.width, accuracy: 1)
        }
        second.tap()
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 5))
        claw.terminate()

        let app = open("openclaw", appearance: true)
        let look = app.buttons["theme.desktopLook.desktop"]
        XCTAssertTrue(look.waitForExistence(timeout: 12))
        XCTAssertEqual(look.label, "OpenClaw Look")
        XCTAssertFalse(app.buttons["theme.backgroundLines"].exists)
        look.tap()
        XCTAssertTrue(look.wait(for: \.isSelected, toEqual: true, timeout: 5))
        let lines = app.hqAppearance(app.buttons["theme.backgroundLines"])
        let plain = app.buttons["theme.backgroundPlain"]
        XCTAssertTrue(lines.isHittable && plain.isHittable)
        XCTAssertTrue(lines.isSelected)
        plain.tap()
        XCTAssertTrue(plain.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(lines.isSelected)
        app.terminate()

        let again = open("openclaw", look: true, scale: 150, reset: false, appearance: true)
        let saved = again.hqAppearance(again.buttons["theme.backgroundPlain"])
        XCTAssertTrue(saved.isSelected)
        let restore = again.buttons["theme.backgroundLines"]
        XCTAssertTrue(restore.isHittable)
        restore.tap()
        XCTAssertTrue(restore.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(saved.isSelected)
    }

    /// Set TEST_RUNNER_HQN_OC_URL to the loopback OpenClaw fixture with --pages.
    @MainActor func testGatewayPullInBothLooks() throws {
        guard let url = ProcessInfo.processInfo.environment["HQN_OC_URL"],
              URL(string: url)?.host == "127.0.0.1" else { throw XCTSkip("Requires the local OpenClaw fixture") }
        // The app restores a saved account (and its theme side) even after the fixture has stopped.
        // Leave this test simulator signed out for the next launch, including hosted palette tests.
        defer {
            let clean = XCUIApplication()
            clean.launchEnvironment["HQN_SIGNIN_URL"] = ""
            clean.launchEnvironment["HQN_SIGNIN_OPENCLAW_TOKEN"] = ""
            clean.launchArguments = ["-HQDebugResetAccounts", "YES"]
            clean.launch()
            clean.terminate()
        }
        continueAfterFailure = false
        for look in ["NO", "YES"] {
            let app = XCUIApplication()
            app.launchEnvironment["HQN_SIGNIN_URL"] = url
            app.launchEnvironment["HQN_SIGNIN_OPENCLAW_TOKEN"] = "demo-token-123"
            app.launchArguments = [
                "-HQDebugResetAccounts", "YES", "-HQDebugResetTheme", "YES", "-HQDebugThemeSide", "openclaw",
                "-HQDebugDesktopLook", look, "-HQDebugOpenTheme", "YES", "-HQOpenClawThemeSyncEnabled", "NO",
                "-dispatch.notifications.asked", "YES"
            ]
            app.launch()
            XCTAssertTrue(app.buttons["theme.skin.oc-claw"].waitForExistence(timeout: 20))
            XCTAssertTrue(app.buttons["theme.skin.oc-claw"].isSelected)
            let pull = app.buttons["theme.gateway.pull"].firstMatch
            let importButton = app.buttons["theme.gateway.import"].firstMatch
            for _ in 0..<6 where !(importButton.exists && importButton.isHittable) { app.swipeUp() }
            XCTAssertTrue(importButton.isHittable)
            XCTAssertTrue(app.buttons["theme.gateway.push"].exists)
            let preview = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            preview.name = look == "YES" ? "OpenClaw Look sync" : "Native sync"
            preview.lifetime = .keepAlways
            add(preview)
            for _ in 0..<3 where !(pull.exists && pull.isHittable) { app.swipeDown() }
            XCTAssertTrue(pull.isHittable)
            pull.tap()
            let tide = app.buttons["theme.skin.oc-tide"].firstMatch
            for _ in 0..<6 where !(tide.exists && tide.isHittable) { app.swipeDown() }
            XCTAssertTrue(tide.wait(for: \.isSelected, toEqual: true, timeout: 5))
            app.terminate()
        }
    }
}
