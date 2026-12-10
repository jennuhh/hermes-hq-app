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
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugNoPushOffer", "YES",
                               "-HQDebugAppearance", env["HQN_SHOTS_DARK"] == "1" ? "dark" : "light",
                               "-hqn.chatSwipeLeft", "chats"]
        if let path = env["HQN_CHATS_CRED"], let data = FileManager.default.contents(atPath: path),
           let cred = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            app.launchEnvironment["HQN_SIGNIN_URL"] = cred["url"] as? String
            app.launchEnvironment["HQN_SIGNIN_USERNAME"] = cred["username"] as? String
            app.launchEnvironment["HQN_SIGNIN_PASSWORD"] = cred["password"] as? String
        }
        app.launch()

        let botsTab = app.buttons["tab-bots"]
        if botsTab.waitForExistence(timeout: 15) { botsTab.tap() }

        let botRow = app.cells["bot-row-\(env["HQN_DRAWER_BOT"] ?? "app")"]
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

        // Scroll the list: rows slide under the floating header behind a soft edge, with no section header pinned
        // below a strip of visible text.
        let list = app.tables["bot-chats-drawer.list"]
        list.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 0.6)
        shot(app, "2b-drawer-scrolled")
        list.swipeDown(velocity: .fast)
        list.swipeDown(velocity: .fast)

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

        // The edge grabber opens it with a tap too (and is how VoiceOver reaches it).
        let grabber = app.buttons["bot-chats-drawer.grabber"]
        XCTAssertTrue(grabber.waitForExistence(timeout: 3), "Edge grabber shows on the chat")
        grabber.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "Tapping the edge grabber opens the drawer")
        shot(app, "5-drawer-from-grabber")
        app.buttons["bot-chats-drawer.close"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Tapping the header close button closes the drawer")
    }

    @MainActor private func launch(swipeLeft: String?, openChat: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        // A launch argument outranks the saved setting, so the Settings leg passes none (its pick must stick).
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugNoPushOffer", "YES",
                               "-HQDebugAppearance", env["HQN_SHOTS_DARK"] == "1" ? "dark" : "light"]
            + (swipeLeft.map { ["-hqn.chatSwipeLeft", $0] } ?? [])
        if let path = env["HQN_CHATS_CRED"], let data = FileManager.default.contents(atPath: path),
           let cred = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            app.launchEnvironment["HQN_SIGNIN_URL"] = cred["url"] as? String
            app.launchEnvironment["HQN_SIGNIN_USERNAME"] = cred["username"] as? String
            app.launchEnvironment["HQN_SIGNIN_PASSWORD"] = cred["password"] as? String
        }
        app.launch()
        let botsTab = app.buttons["tab-bots"]
        if botsTab.waitForExistence(timeout: 15) { botsTab.tap() }
        let botRow = app.cells["bot-row-\(env["HQN_DRAWER_BOT"] ?? "app")"]
        XCTAssertTrue(botRow.waitForExistence(timeout: 20), "Bots list loaded")
        guard openChat else { return app }
        botRow.tap()
        Thread.sleep(forTimeInterval: 0.9)
        return app
    }

    /// [swipe-left] Each setting does its own thing from the same edge, and Off leaves the edge alone.
    @MainActor func testSwipeLeftModes() throws {
        // Side Question: /btw in the message bar with the keys up.
        var app = launch(swipeLeft: "sideQuestion")
        XCTAssertEqual(app.buttons["bot-chats-drawer.grabber"].label, "Side Question")
        swipeFromRightEdge(app)
        let field = app.textViews["composer.text"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue((field.value as? String ?? "").hasPrefix("/btw"), "Side Question types /btw: \(String(describing: field.value))")
        XCTAssertFalse(app.otherElements["bot-chats-drawer.panel"].exists, "No card for Side Question")
        shot(app, "6-side-question")
        app.terminate()

        // Threads: the card lists this chat's threads.
        app = launch(swipeLeft: "threads")
        swipeFromRightEdge(app)
        XCTAssertTrue(app.otherElements["bot-chats-drawer.panel"].waitForExistence(timeout: 5), "Threads slide in")
        XCTAssertTrue(app.staticTexts["Threads"].exists, "Its header says Threads")
        XCTAssertFalse(app.buttons["bot-chats-drawer.new"].isHittable, "No New Chat in Threads")
        shot(app, "7-threads")
        app.terminate()

        // Off: no tab, and the swipe does nothing.
        app = launch(swipeLeft: "off")
        XCTAssertFalse(app.buttons["bot-chats-drawer.grabber"].exists, "No tab when Off")
        swipeFromRightEdge(app)
        XCTAssertFalse(app.otherElements["bot-chats-drawer.panel"].waitForExistence(timeout: 2), "Nothing opens when Off")
        app.terminate()

        // The picker in Settings › Chat.
        app = launch(swipeLeft: nil, openChat: false)
        let more = app.tabButton(id: "tab-more", label: "More")
        XCTAssertTrue(more.waitForExistence(timeout: 10), "More tab")
        let settingsRow = app.cells["more-row-settings"]
        for _ in 0..<4 {
            more.tap()
            if settingsRow.waitForExistence(timeout: 2), settingsRow.isHittable { break }
        }
        XCTAssertTrue(settingsRow.exists, "Settings row in More")
        settingsRow.tap()
        let chatRow = app.buttons["settings.chat-row"].exists ? app.buttons["settings.chat-row"] : app.cells["settings.chat-row"]
        for _ in 0..<6 where !chatRow.isHittable { app.swipeUp() }
        chatRow.tap()
        let threadsTile = app.buttons["settings.swipe-left.threads"]
        let offTile = app.buttons["settings.swipe-left.off"]
        for _ in 0..<6 where !offTile.isHittable { app.swipeUp() }
        XCTAssertTrue(threadsTile.waitForExistence(timeout: 5), "The Swipe Left picker is in Settings › Chat")
        shot(app, "8-settings-swipe-left")
        threadsTile.tap()
        shot(app, "9-settings-swipe-left-threads")
        let picked = expectation(for: NSPredicate(format: "value == 'Selected'"), evaluatedWith: threadsTile)
        wait(for: [picked], timeout: 5)
        app.buttons["settings.swipe-left.chats"].tap()
    }
}
