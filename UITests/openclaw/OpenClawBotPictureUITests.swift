import XCTest

/// Run with TEST_RUNNER_HQN_OC_URL pointing to scripts/fixtures/openclaw-gateway.py.
final class OpenClawBotPictureUITests: XCTestCase {
    @MainActor func testUploadReadBackAndRemove() throws {
        guard let url = ProcessInfo.processInfo.environment["HQN_OC_URL"],
              let host = URL(string: url)?.host, ["localhost", "127.0.0.1"].contains(host) else {
            throw XCTSkip("Requires the local OpenClaw fixture")
        }
        continueAfterFailure = false
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 120)
        try UIGraphicsImageRenderer(bounds: bounds).pngData { context in
            UIColor.systemGreen.setFill()
            context.fill(bounds)
        }.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let app = XCUIApplication()
        app.launchEnvironment = ["HQN_SIGNIN_URL": url, "HQN_SIGNIN_OPENCLAW_TOKEN": "demo-token-123"]
        app.launchArguments = [
            "-HQDebugResetAccounts", "YES", "-HQDebugThemeSide", "openclaw", "-HQDebugDesktopLook", "NO",
            "-HQDebugTour", "editbot", "-HQDebugTourBot", "wren", "-HQDebugBotPhoto", file.path,
            "-dispatch.notifications.asked", "YES"
        ]
        let save = app.buttons["edit-bot.save"]
        let remove = app.buttons["edit-bot.remove-picture"]
        app.launch()
        let upload = app.segmentedControls["edit-bot.picture-tabs"].buttons["Upload"]
        XCTAssertTrue(upload.waitForExistence(timeout: 30))
        upload.tap()
        app.buttons["edit-bot.choose-image"].tap()
        app.buttons["Photo Library"].firstMatch.tap()
        let choose = app.buttons["photo-framer.choose"]
        XCTAssertTrue(choose.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        choose.tap()
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        save.tap()
        XCTAssertTrue(app.buttons["bot-info.edit"].waitForExistence(timeout: 10))

        // ResetAccounts clears the photo cache, so only a successful gateway read can bring the photo back.
        app.terminate()
        app.launch()
        XCTAssertTrue(remove.waitForExistence(timeout: 30))
        remove.tap()
        save.tap()
        XCTAssertTrue(app.buttons["bot-info.edit"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(upload.waitForExistence(timeout: 30))
        XCTAssertFalse(remove.waitForExistence(timeout: 2))
    }
}
