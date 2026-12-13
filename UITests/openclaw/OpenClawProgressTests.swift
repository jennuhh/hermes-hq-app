import XCTest

/// Use a fresh local openclaw-gateway.py --organized --progress-card idle fixture.
/// Refresh moves the same saved note through an active plan and completion.
final class OpenClawProgressTests: XCTestCase {
    @MainActor func testTaskProgressInChat() throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HQN_OC_PROGRESS_URL"], let host = URL(string: url)?.host,
              ["localhost", "127.0.0.1", "::1"].contains(host) else { throw XCTSkip("Requires the local progress fixture") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HQN_SIGNIN_URL"] = url
        app.launchEnvironment["HQN_SIGNIN_OPENCLAW_TOKEN"] = "demo-token-123"
        func launch(_ page: String) {
            app.launchArguments = [
                "-HQDebugResetAccounts", "YES", "-HQDebugResetTheme", "YES", "-HQDebugThemeSide", "openclaw",
                "-HQDebugDesktopLook", "NO", "-HQDebugAppearance", "light", "-HQDebugOpenClawPage", page,
                "-chat.progress.open", "YES", "-hq.voice.tip.talk", "YES", "-dispatch.notifications.asked", "YES"
            ]
            app.launch()
        }
        func item(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        func tap(_ id: String) {
            let control = item(id)
            XCTAssertTrue(control.waitForExistence(timeout: 10), id)
            control.tap()
        }
        func info() {
            tap("chat.more")
            tap("chat.more.info")
            XCTAssertTrue(item("info.task-progress").waitForExistence(timeout: 8))
        }
        func record(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        launch("chat")
        let input = item("composer.text")
        let pill = item("chat.progress.line")
        XCTAssertTrue(input.waitForExistence(timeout: 30))
        info()
        record("saved-progress")
        tap("info.task-progress")
        XCTAssertTrue(item("chat.progress.notes").waitForExistence(timeout: 8))
        tap("sheet.close")
        tap("sheet.close")
        XCTAssertFalse(pill.exists)
        record("idle-chat")
        info()
        tap("info.task-progress")
        tap("chat.progress.refresh")
        XCTAssertTrue(item("chat.progress.summary").waitForExistence(timeout: 8))
        tap("sheet.close")
        tap("sheet.close")
        XCTAssertTrue(pill.waitForExistence(timeout: 8))
        XCTAssertLessThan(pill.frame.height, 60)
        XCTAssertLessThanOrEqual(pill.frame.maxY, input.frame.minY)
        XCTAssertTrue((pill.value as? String)?.contains("3 of 5") == true)
        record("active-chat")
        tap("chat.progress.line")
        XCTAssertTrue(item("chat.progress.step.3").waitForExistence(timeout: 8))
        record("progress-sheet")
        tap("chat.progress.dismiss")
        XCTAssertTrue(item("chat.progress.summary").waitForNonExistence(timeout: 6))
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        XCTAssertTrue(pill.waitForNonExistence(timeout: 6))
        info()
        tap("info.task-progress")
        tap("chat.progress.refresh")
        XCTAssertTrue(app.staticTexts["Task complete"].firstMatch.waitForExistence(timeout: 8))
        tap("sheet.close")
        tap("sheet.close")
        XCTAssertFalse(pill.exists)
        launch("settings-root")
        XCTAssertTrue(item("settings.chat-row").waitForExistence(timeout: 30))
        tap("settings.chat-row")
        let toggle = app.switches["settings.show-task-progress"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        XCTAssertEqual(toggle.value as? String, "1")
        record("chat-settings")
        // SwiftUI exposes the whole row as a switch, but the actual control is at the trailing edge.
        func tapSwitch() {
            if toggle.switches.firstMatch.exists {
                toggle.switches.firstMatch.tap()
            } else {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: -32, dy: 0)).tap()
            }
        }
        tapSwitch()
        XCTAssertEqual(toggle.value as? String, "0")
        tapSwitch()
        XCTAssertEqual(toggle.value as? String, "1")
    }
}
