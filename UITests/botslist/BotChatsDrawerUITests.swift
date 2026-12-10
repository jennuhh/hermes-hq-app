import XCTest

final class BotChatsDrawerUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        guard env["HQN_DRAWER_DEMO"] == "1" else {
            throw XCTSkip("Run against the everyday Sessions fixture with HQN_DRAWER_DEMO=1.")
        }
        continueAfterFailure = false
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        Thread.sleep(forTimeInterval: 0.45)
        let screenshot = app.screenshot()
        if let dir = env["HQN_SHOTS"], !dir.isEmpty {
            let mode = env["HQN_SHOTS_DARK"] == "1" ? "dark" : "light"
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(mode).png"))
        }
    }

    @MainActor private func swipeFromRightEdge(_ app: XCUIApplication, toX: CGFloat = 0.22, velocity: XCUIGestureVelocity = .default) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.992, dy: 0.52))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: toX, dy: 0.52))
        start.press(forDuration: 0.02, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0.05)
    }

    @MainActor func testRightEdgeSwipeDrawer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugAppearance", env["HQN_SHOTS_DARK"] == "1" ? "dark" : "light"]
        if let path = env["HQN_CHATS_CRED"], let data = FileManager.default.contents(atPath: path),
           let cred = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            app.launchEnvironment["HQN_SIGNIN_URL"] = cred["url"] as? String
            app.launchEnvironment["HQN_SIGNIN_USERNAME"] = cred["username"] as? String
            app.launchEnvironment["HQN_SIGNIN_PASSWORD"] = cred["password"] as? String
        }
        app.launch()

        let botsTab = app.buttons["tab-bots"]
        if botsTab.waitForExistence(timeout: 15) { botsTab.tap() }

        let botRow = app.cells["bot-row-app"]
        XCTAssertTrue(botRow.waitForExistence(timeout: 20), "Bots list loaded")
        botRow.tap()

        // Wait for the chat screen to settle.
        Thread.sleep(forTimeInterval: 0.9)
        if let dir = env["HQN_SHOTS"], !dir.isEmpty {
            try? String(Date().timeIntervalSince1970).write(toFile: dir + "/action-start.txt", atomically: true, encoding: .utf8)
        }
        shot(app, "1-bot-chat")

        // Swipe from the right edge to open the drawer.
        swipeFromRightEdge(app)
        let panel = app.otherElements["bot-chats-drawer.panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "Right-edge swipe opens the bot chats drawer")
        XCTAssertTrue(app.cells["bot-chats-drawer.bot"].waitForExistence(timeout: 3), "Bot Chat row appears")
        XCTAssertTrue(app.buttons["bot-chats-drawer.new"].exists, "New Chat button appears")
        let chatRows = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'bot-chats-drawer.chat.'"))
        XCTAssertTrue(chatRows.firstMatch.waitForExistence(timeout: 3), "Bot's owned chats appear in drawer")
        shot(app, "2-drawer-open")

        // Tap the first owned chat to switch into it.
        chatRows.firstMatch.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Selecting a chat closes the drawer")
        Thread.sleep(forTimeInterval: 0.8)
        shot(app, "3-child-chat")

        // Swipe from the right edge again while on the child chat.
        swipeFromRightEdge(app)
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "Right-edge swipe works on a child chat too")
        shot(app, "4-drawer-on-child")

        // Tap Bot Chat to return cleanly to the main bot chat.
        app.cells["bot-chats-drawer.bot"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Tapping Bot Chat closes drawer and returns")
        Thread.sleep(forTimeInterval: 0.7)
    }
}
