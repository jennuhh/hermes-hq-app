import XCTest

final class BotChatsDrawerUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        guard env["HQN_DRAWER_DEMO"] == "1" else {
            throw XCTSkip("Run against the everyday Sessions fixture with HQN_DRAWER_DEMO=1.")
        }
        continueAfterFailure = false
        let fixture = try FixtureAccount.load(path: XCTUnwrap(env["HQN_CHATS_CRED"]))
        try fixture.control("/__fixture/reset", [:])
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

    @MainActor private func launch(swipeLeft: String?, openChat: Bool = true, bot: String? = nil, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // A launch argument outranks the saved setting, so the Settings leg passes none (its pick must stick).
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugNoPushOffer", "YES",
                               "-HQDebugAppearance", env["HQN_SHOTS_DARK"] == "1" ? "dark" : "light"]
            + (swipeLeft.map { ["-hqn.chatSwipeLeft", $0] } ?? []) + extra
        if let path = env["HQN_CHATS_CRED"], let data = FileManager.default.contents(atPath: path),
           let cred = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            app.launchEnvironment["HQN_SIGNIN_URL"] = cred["url"] as? String
            app.launchEnvironment["HQN_SIGNIN_USERNAME"] = cred["username"] as? String
            app.launchEnvironment["HQN_SIGNIN_PASSWORD"] = cred["password"] as? String
        }
        app.launch()
        let botsTab = app.buttons["tab-bots"]
        if botsTab.waitForExistence(timeout: 15) { botsTab.tap() }
        let botRow = app.cells["bot-row-\(bot ?? env["HQN_DRAWER_BOT"] ?? "app")"]
        XCTAssertTrue(botRow.waitForExistence(timeout: 20), "Bots list loaded")
        guard openChat else { return app }
        botRow.tap()
        Thread.sleep(forTimeInterval: 0.9)
        return app
    }

    @MainActor func testSharedProjectInDrawer() throws {
        let app = launch(swipeLeft: "chats", bot: "herald")
        swipeFromRightEdge(app)
        let panel = app.otherElements["bot-chats-drawer.panel"]
        let website = app.cells.matching(identifier: "bot-chats-drawer.project./home/hermes/site")
        let heraldChat = app.cells["bot-chats-drawer.chat.e-12"]
        let otherBotChat = app.cells["bot-chats-drawer.chat.e-08"]
        let podcastChat = app.cells["bot-chats-drawer.chat.e-03"]
        XCTAssertTrue(website.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(website.count, 1, "One Website row even though two bots share the project")
        XCTAssertTrue(heraldChat.waitForExistence(timeout: 5))
        XCTAssertTrue(podcastChat.exists)
        XCTAssertFalse(otherBotChat.exists, "Only Herald's chats belong at the top level")
        shot(app, "10-bot-projects")

        website.firstMatch.tap()
        let back = app.buttons["bot-chats-drawer.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(panel.exists)
        XCTAssertTrue(otherBotChat.waitForExistence(timeout: 5), "Website includes the other bot's chat")
        XCTAssertTrue(heraldChat.exists)
        XCTAssertFalse(podcastChat.exists, "Podcast has its own chats")
        shot(app, "11-shared-project")

        back.tap()
        XCTAssertTrue(website.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(podcastChat.exists)
        XCTAssertFalse(otherBotChat.exists)
        website.firstMatch.tap()
        XCTAssertTrue(otherBotChat.waitForExistence(timeout: 5))
        otherBotChat.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        shot(app, "12-shared-project-chat")

        // The next swipe should show the selected chat as current among its own bot's other chats.
        swipeFromRightEdge(app)
        XCTAssertTrue(app.cells["bot-chats-drawer.chat.e-02"].waitForExistence(timeout: 5))
        XCTAssertTrue(otherBotChat.isSelected || (otherBotChat.value as? String)?.contains("Current") == true)
        XCTAssertFalse(heraldChat.exists)
        shot(app, "13-project-chat-owner")
    }

    @MainActor func testNewChatInSharedProject() throws {
        let fixture = try FixtureAccount.load(path: XCTUnwrap(env["HQN_CHATS_CRED"]))
        let app = launch(swipeLeft: "chats", bot: "herald")
        swipeFromRightEdge(app)
        let project = app.cells["bot-chats-drawer.project./home/hermes/site"]
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertTrue(app.buttons["bot-chats-drawer.back"].waitForExistence(timeout: 5))
        let compose = app.buttons["bot-chats-drawer.new"]
        XCTAssertEqual(compose.label, "New Chat with Herald in Website")
        func creates() throws -> [[String: Any]] {
            let calls = try fixture.control("/__fixture/state")["rpc"] as? [[String: Any]] ?? []
            return calls.filter { $0["method"] as? String == "session.create" }.compactMap { $0["params"] as? [String: Any] }
        }
        let before = try creates().count
        compose.tap()
        XCTAssertTrue(app.otherElements["bot-chats-drawer.panel"].waitForNonExistence(timeout: 5))
        let title = app.descendants(matching: .any)["chat.title"].firstMatch
        let inProject = expectation(for: NSPredicate(format: "label CONTAINS 'Project: Website'"), evaluatedWith: title)
        wait(for: [inProject], timeout: 10)
        let calls = try creates()
        XCTAssertEqual(calls.count, before + 1)
        XCTAssertEqual(calls.last?["profile"] as? String, "herald")
        XCTAssertEqual(calls.last?["cwd"] as? String, "/home/hermes/site")
        shot(app, "15-new-project-chat")
    }

    @MainActor func testFindAcrossBotsAndOpenArchivedChat() throws {
        let app = launch(swipeLeft: "chats", bot: "herald")
        let handle = app.buttons["bot-chats-drawer.grabber"]
        XCTAssertTrue(handle.waitForExistence(timeout: 6))
        handle.tap()
        let scope = app.buttons["bot-chats-drawer.scope"]
        let other = app.cells["bot-chats-drawer.chat.e-08"]
        XCTAssertTrue(scope.waitForExistence(timeout: 8))
        XCTAssertEqual(scope.label, "Herald")
        XCTAssertFalse(other.exists)
        let unread = app.buttons["bot-chats-drawer.filter.unread"]
        XCTAssertTrue(unread.waitForExistence(timeout: 4))
        unread.tap()
        XCTAssertTrue(app.cells["bot-chats-drawer.chat.e-03"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.cells["bot-chats-drawer.chat.e-12"].exists)
        shot(app, "drawer-unread")
        unread.tap()
        scope.tap()
        let all = app.buttons["bot-chats-drawer.all-bots"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        shot(app, "drawer-choose")
        all.tap()
        XCTAssertEqual(scope.label, "All Bots")
        XCTAssertTrue(app.cells["bot-chats-drawer.chat.e-01"].waitForExistence(timeout: 8))
        shot(app, "drawer-all")
        app.buttons["bot-chats-drawer.search"].tap()
        let field = app.descendants(matching: .any)["bot-chats-drawer.query"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("pricing")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        XCTAssertFalse(app.cells["bot-chats-drawer.chat.e-03"].exists)
        shot(app, "drawer-search")
        app.buttons["bot-chats-drawer.cancel-search"].tap()
        app.buttons["bot-chats-drawer.more"].tap()
        let archived = app.buttons["bot-chats-drawer.menu.archived"]
        XCTAssertTrue(archived.waitForExistence(timeout: 5))
        shot(app, "drawer-options")
        archived.tap()
        let old = app.cells["bot-chats-drawer.chat.a-00"]
        XCTAssertTrue(old.waitForExistence(timeout: 10))
        shot(app, "drawer-archive")
        old.tap()
        XCTAssertTrue(scope.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Old campaign brief")).firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testManageChatAndProjectInsideDrawer() throws {
        let app = launch(swipeLeft: "chats", bot: "herald")
        let handle = app.buttons["bot-chats-drawer.grabber"]
        XCTAssertTrue(handle.waitForExistence(timeout: 6))
        handle.tap()
        let row = app.cells["bot-chats-drawer.chat.e-12"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 0.8)
        let pin = app.buttons["Pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Rename…"].exists)
        shot(app, "drawer-hold")
        pin.tap()
        XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout: 8))
        row.press(forDuration: 0.8)
        let unpin = app.buttons["Unpin"]
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        unpin.tap()
        XCTAssertTrue(app.staticTexts["Pinned"].waitForNonExistence(timeout: 8))
        let project = app.cells["bot-chats-drawer.project./home/hermes/site"]
        project.tap()
        let scope = app.buttons["bot-chats-drawer.scope"]
        XCTAssertEqual(scope.label, "Website")
        scope.tap()
        let settings = app.buttons["Project Settings…"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        shot(app, "drawer-project-menu")
        settings.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sessions.projectSettings"].waitForExistence(timeout: 6))
        shot(app, "drawer-project-settings")
    }

    @MainActor func testActivityAcrossBots() throws {
        let fixture = try FixtureAccount.load(path: XCTUnwrap(env["HQN_CHATS_CRED"]))
        try fixture.control("/__fixture/mode", ["working": ["e-19"], "live": ["e-19": "working", "e-12": "waiting", "e-04": "waiting"]])
        defer { _ = try? fixture.control("/__fixture/mode", ["working": [String](), "live": [String: String]()]) }
        let app = launch(swipeLeft: "chats", bot: "herald")
        let handle = app.buttons["bot-chats-drawer.grabber"]
        XCTAssertTrue(handle.waitForExistence(timeout: 6))
        handle.tap()
        let across = app.cells["bot-chats-drawer.global-needs"]
        XCTAssertTrue(across.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["bot-chats-drawer.filter.needsYou"].label, "Needs You, 1")
        XCTAssertEqual(app.buttons["bot-chats-drawer.filter.working"].label, "Working, 1")
        shot(app, "drawer-activity")
        across.tap()
        XCTAssertTrue(app.cells["bot-chats-drawer.chat.e-04"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.cells["bot-chats-drawer.chat.e-12"].exists)
        XCTAssertFalse(app.cells["bot-chats-drawer.chat.e-19"].exists)
        shot(app, "drawer-needs")
        app.buttons["bot-chats-drawer.back"].tap()
        XCTAssertTrue(app.cells["bot-chats-drawer.chat.e-19"].waitForExistence(timeout: 6))
        shot(app, "drawer-everyone")
    }

    @MainActor func testUndoAfterClosingAllChats() throws {
        let app = launch(swipeLeft: "off", openChat: false, extra: ["-HQDebugUndoSeconds", "30"])
        let chats = app.buttons["bots.all-chats"]
        XCTAssertTrue(chats.waitForExistence(timeout: 8))
        chats.tap()
        let row = app.cells["bot-chats-drawer.chat.e-00"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 0.8)
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.tap()
        let undo = app.buttons["undo-pill.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertTrue(row.waitForNonExistence(timeout: 4))
        app.buttons["bot-chats-drawer.close"].tap()
        XCTAssertTrue(chats.waitForExistence(timeout: 3))
        XCTAssertTrue(undo.isHittable)
        undo.tap()
        chats.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8), "Undo outside the drawer brings the same chat back")
    }

    @MainActor func testDrawerWithoutProjects() throws {
        let app = launch(swipeLeft: "chats", bot: "juno")
        swipeFromRightEdge(app)
        XCTAssertTrue(app.cells["bot-chats-drawer.chat.e-10"].waitForExistence(timeout: 5))
        let projects = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'bot-chats-drawer.project.'"))
        XCTAssertFalse(projects.firstMatch.waitForExistence(timeout: 2), "Home alone gives Juno no project rows")
        XCTAssertFalse(app.staticTexts["Projects"].exists)
        shot(app, "14-no-projects")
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
