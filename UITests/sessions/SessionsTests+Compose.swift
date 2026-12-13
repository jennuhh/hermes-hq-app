// Owner report (build 257, real iPhone): the Sessions tab's Compose button shows Choose a Bot, but picking a bot opened
// nothing. These tests do what the owner did, with a finger (a coordinate tap, not an accessibility activation).

import XCTest

extension SessionsTests {
    @MainActor private func fingerTap(_ app: XCUIApplication, _ element: XCUIElement) {
        let frame = element.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
    }

    @MainActor private func composeWithAFinger(_ app: XCUIApplication, bot: String) {
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        app.buttons["sessions.compose"].tap()
        let pill = app.buttons["new-chat-bot-\(bot)"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "New Chat")
        fingerTap(app, pill)
        XCTAssertTrue(waitUntil(3) { pill.isSelected }, "the pill lights")
        fingerTap(app, app.buttons["new-chat-start"])
        XCTAssertTrue(waitUntil(8) { self.rpc("session.create").contains { $0["profile"] as? String == bot } }, "session.create in \(bot)")
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 10), "the new chat opens")
        XCTAssertFalse(app.buttons["new-chat-bot-\(bot)"].exists, "the sheet is gone")
    }

    @MainActor func testC1_ComposePickedWithAFingerOpensTheChat() throws {
        composeWithAFinger(launch(), bot: "research")
    }

    @MainActor func testC2_ComposePickedWithAFingerOpensTheChatInDesktopLook() throws {
        composeWithAFinger(launch(extra: ["-HQDebugDesktopLook", "YES"]), bot: "deploys")
    }

    /// Compose under All: a bot's pill, then a project's row; the chat starts in that project's folder. The next time
    /// the sheet opens that bot is lit and the project carries "Last used".
    @MainActor func testC3_ComposeInAProject() throws {
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(10) { self.rpc("projects.tree").contains { $0["profile"] as? String == "default" } }, "projects read with the list")
        app.buttons["sessions.compose"].tap()
        let website = app.buttons["new-chat-project-Website"]
        XCTAssertTrue(website.waitForExistence(timeout: 5), "the projects, as rows")
        XCTAssertTrue(app.buttons["new-chat-start"].exists && app.buttons["new-chat-project-new"].exists, "Start Chat and New Project…")
        XCTAssertTrue(app.buttons["new-chat-start"].label.contains("Start Chat with Hermes"), "the button names the lit bot")
        XCTAssertFalse(app.buttons["new-chat-project-all"].exists, "a few projects: all on the sheet, no All Projects")
        XCTAssertFalse(website.label.contains("Last Used"), "nothing used yet")
        shot(app, "compose-project-choice")
        app.buttons["new-chat-bot-research"].tap()
        XCTAssertTrue(waitUntil(3) { app.buttons["new-chat-start"].label.contains("Start Chat with Research") }, "the button follows the pill")
        website.tap()
        XCTAssertTrue(waitUntil(8) {
            self.rpc("projects.create").contains { $0["profile"] as? String == "research" && $0["name"] as? String == "Website" }
        }, "Research is given Website (\(rpc("projects.create")))")
        XCTAssertTrue(waitUntil(8) {
            self.rpc("session.create").contains { $0["cwd"] as? String == "/home/hermes/site" && $0["profile"] as? String == "research" }
        }, "session.create in Website's folder (\(rpc("session.create")))")
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 10), "the new chat opens")
        backToList(app)
        app.buttons["sessions.compose"].tap()
        XCTAssertTrue(app.buttons["new-chat-bot-research"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["new-chat-bot-research"].isSelected, "the bot used last is lit")
        XCTAssertTrue(waitUntil(3) { app.buttons["new-chat-project-Website"].label.contains("Last Used") }, "its project says Last used")
        shot(app, "compose-last-used")
    }

    /// Many projects (owner 2026-11-11, "without overwhelm"): the sheet lists five and All Projects; that page has every
    /// project A to Z and a search field, and a tap there starts the chat.
    @MainActor func testC3f_ManyProjectsFoldIntoAllProjects() throws {
        fixture("/__fixture/mode", ["projects": "many"])
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(10) { self.rpc("projects.tree").contains { $0["profile"] as? String == "default" } }, "projects read with the list")
        app.buttons["sessions.compose"].tap()
        let all = app.buttons["new-chat-project-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 5), "All Projects")
        let listed = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'new-chat-project-'")).count
        XCTAssertEqual(listed, 7, "five projects, All Projects and New Project…")
        XCTAssertTrue(app.buttons["new-chat-project-new"].isHittable, "New Project… is on show without a scroll")
        shot(app, "compose-many-projects")
        all.tap()
        let zebra = app.buttons["new-chat-all-Zebra"]
        let field = app.textFields["new-chat-all-search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the search field")
        XCTAssertTrue(app.buttons["new-chat-all-Budget"].exists, "every project is listed")
        shot(app, "compose-all-projects")
        field.tap()
        field.typeText("zeb")
        XCTAssertTrue(waitUntil(4) { zebra.exists && !app.buttons["new-chat-all-Budget"].exists }, "the search narrows the list")
        zebra.tap()
        XCTAssertTrue(waitUntil(8) {
            self.rpc("session.create").contains { ($0["cwd"] as? String)?.hasSuffix("/many/zebra") == true && $0["profile"] as? String == "default" }
        }, "session.create in Zebra's folder (\(rpc("session.create")))")
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 10), "the new chat opens")
    }

    /// A tester, 2026-11-14: New Chat listed each bot's own working folder as a project. Hermes reports every folder
    /// chats ran in; the bot's own (where its Bot Chat runs) is left out, a checkout nobody saved is listed under
    /// "In a Folder", and a chat started there makes no project.
    @MainActor func testC3g_ABotsOwnFolderIsNotAProject() throws {
        fixture("/__fixture/mode", ["projects": "found"])
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(10) { self.rpc("projects.tree").contains { $0["profile"] as? String == "default" } }, "projects read with the list")
        Thread.sleep(forTimeInterval: 2.5)   // each bot's own folder is read after its projects
        app.buttons["sessions.compose"].tap()
        let checkout = app.buttons["new-chat-folder-checkout"]
        XCTAssertTrue(checkout.waitForExistence(timeout: 5), "a folder Hermes found, as a folder")
        XCTAssertTrue(app.buttons["new-chat-project-Website"].exists && app.buttons["new-chat-project-App"].exists, "saved projects stay projects")
        XCTAssertTrue(app.staticTexts["In a Folder"].exists || app.otherElements["In a Folder"].exists
                      || app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] 'In a folder'")).count > 0, "its own heading")
        for own in ["default", "research", "deploys"] {
            XCTAssertFalse(app.buttons["new-chat-folder-\(own)"].exists || app.buttons["new-chat-project-\(own)"].exists,
                           "\(own)'s own working folder is not offered")
        }
        shot(app, "compose-found-folders")
        app.buttons["new-chat-bot-research"].tap()
        checkout.tap()
        XCTAssertTrue(waitUntil(8) {
            self.rpc("session.create").contains { ($0["cwd"] as? String)?.hasSuffix("/code/checkout") == true && $0["profile"] as? String == "research" }
        }, "the chat starts in the folder (\(rpc("session.create")))")
        XCTAssertTrue(rpc("projects.create").isEmpty, "and no project is made of it (\(rpc("projects.create")))")
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 10), "the new chat opens")
    }

    /// [own-folder-everywhere] The same tester, 2026-11-21, on build 1166: with their own chats recording no folder, New
    /// Chat still listed the other bots' own folders, and Sessions › Projects listed them as projects. Each bot's folder
    /// is now read from its `terminal.cwd` and is no project or folder anywhere, whichever bot is picked.
    @MainActor func testC3h_NoBotsOwnFolderAnywhere() throws {
        fixture("/__fixture/mode", ["projects": "configured"])
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(10) { self.rpc("projects.tree").contains { $0["profile"] as? String == "default" } }, "projects read with the list")
        XCTAssertTrue(waitUntil(10) { !self.rest("GET", "/api/config").isEmpty }, "each bot's config is read with its projects")
        Thread.sleep(forTimeInterval: 2.5)
        app.buttons["sessions.compose"].tap()
        let checkout = app.buttons["new-chat-folder-checkout"]
        XCTAssertTrue(checkout.waitForExistence(timeout: 5), "a folder Hermes found, as a folder")
        func noOwnFolder(_ picked: String) {
            for own in ["default", "research", "deploys"] {
                XCTAssertFalse(app.buttons["new-chat-folder-\(own)"].exists || app.buttons["new-chat-project-\(own)"].exists,
                               "\(own)'s own working folder is not offered with \(picked) picked")
            }
        }
        noOwnFolder("the first bot")
        shot(app, "compose-no-bots-folders")
        for bot in ["research", "deploys"] where app.buttons["new-chat-bot-\(bot)"].exists {
            app.buttons["new-chat-bot-\(bot)"].tap()
            Thread.sleep(forTimeInterval: 0.4)
            noOwnFolder(bot)
        }
        XCTAssertTrue(app.buttons["new-chat-project-Website"].exists, "saved projects stay projects")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(waitUntil(6) { !checkout.exists }, "the sheet closes")
        // Filter › Project: the saved projects and the checkout; no bot's own folder.
        var listed = false
        for _ in 0..<4 where !listed {
            openFilter(app)
            tapFilter(app, "project")
            listed = filterItem(app, "project.0").waitForExistence(timeout: 3)
            if !listed { closeFilter(app) }
        }
        XCTAssertTrue(listed, "Project lists the projects")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sessions.filter.project.'"))
        let labels = (0..<rows.count).map { rows.element(boundBy: $0).label }
        XCTAssertTrue(labels.contains("checkout") && labels.contains("Website"), "\(labels)")
        for own in ["default", "research", "deploys"] { XCTAssertFalse(labels.contains(own), "\(own) is no project (\(labels))") }
        shot(app, "filter-project-no-bots-folders")
        closeFilter(app)
    }

    /// Owner 2026-11-11: "Test for very long project titles." A long name (with spaces, without any, accented) keeps
    /// its row one line high and inside the sheet (cut in the middle), leaves room for "Last used", and reads whole to
    /// VoiceOver; All Projects gives it two lines.
    @MainActor func testC3g_VeryLongProjectNames() throws {
        fixture("/__fixture/mode", ["projects": "long"])
        let long = "A Quarterly Marketing Strategy and Customer Outreach Plan for the Northwest Region 2027"
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(10) { self.rpc("projects.tree").contains { $0["profile"] as? String == "default" } }, "projects read with the list")
        app.buttons["sessions.compose"].tap()
        let first = app.buttons["new-chat-project-\(long)"]
        XCTAssertTrue(first.waitForExistence(timeout: 5), "the long project is listed")
        let short = app.buttons["new-chat-project-all"]
        XCTAssertTrue(short.exists, "All Projects")
        XCTAssertEqual(first.frame.height, short.frame.height, accuracy: 1, "a long name keeps the row's height")
        XCTAssertEqual(first.frame.width, short.frame.width, accuracy: 1, "and its width: nothing runs off the sheet")
        XCTAssertTrue(first.label.contains(long), "VoiceOver reads the whole name (\(first.label))")
        XCTAssertTrue(app.buttons["new-chat-project-new"].isHittable && app.buttons["new-chat-start"].isHittable, "the sheet still fits")
        shot(app, "compose-long-names")
        first.tap()
        XCTAssertTrue(waitUntil(8) { self.rpc("session.create").contains { ($0["cwd"] as? String)?.hasSuffix("/long/p0") == true } }, "the chat starts in it")
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 10), "the new chat opens")
        shot(app, "compose-long-name-chat")
        backToList(app)
        app.buttons["sessions.compose"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil(3) { first.label.contains("Last Used") }, "Last used shows beside the long name")
        XCTAssertEqual(first.frame.height, short.frame.height, accuracy: 1, "still one row high with the tag")
        shot(app, "compose-long-names-last-used")
        short.tap()
        let all = app.buttons["new-chat-all-\(long)"]
        XCTAssertTrue(all.waitForExistence(timeout: 5), "on All Projects too")
        let plain = app.buttons["new-chat-all-Budget"].frame.height
        XCTAssertGreaterThan(all.frame.height, plain, "All Projects gives a long name a second line")
        XCTAssertLessThan(all.frame.height, plain * 2, "and no more than two")
        shot(app, "compose-long-names-all")
        let field = app.textFields["new-chat-all-search"]
        field.tap()
        field.typeText("northwest")
        XCTAssertTrue(waitUntil(4) { all.exists && !app.buttons["new-chat-all-Budget"].exists }, "found by a word in the middle of its name")
        shot(app, "compose-long-names-search")
    }

    /// New Project… is the sheet's last row: the New Project alert for the lit bot.
    @MainActor func testC3b_NewProjectFromTheSheet() throws {
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        app.buttons["sessions.compose"].tap()
        let new = app.buttons["new-chat-project-new"]
        XCTAssertTrue(new.waitForExistence(timeout: 5), "New Project… in the sheet")
        new.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 6), "the New Project alert")
        shot(app, "compose-new-project-alert")
    }

    /// Tester 2026-11-10: with a bot's pill picked, Compose opens the same sheet with that bot lit; a
    /// project's row starts the chat there.
    @MainActor func testC3c_ComposeWithAPillAsksForTheProject() throws {
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(10) { self.rpc("projects.tree").contains { $0["profile"] as? String == "default" } }, "projects read with the list")
        tapChip(app, "research")
        app.buttons["sessions.compose"].tap()
        let pill = app.buttons["new-chat-bot-research"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "New Chat")
        XCTAssertTrue(pill.isSelected, "the picked bot is lit")
        XCTAssertTrue(app.buttons["new-chat-bot-deploys"].exists, "the other bots are one tap away")
        shot(app, "compose-with-pill")
        app.buttons["new-chat-project-Website"].tap()
        XCTAssertTrue(waitUntil(8) {
            self.rpc("session.create").contains { $0["cwd"] as? String == "/home/hermes/site" && $0["profile"] as? String == "research" }
        }, "session.create in Website's folder (\(rpc("session.create")))")
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 10), "the new chat opens")
    }

    /// Settings › Chat › New Chat Asks for a Project off: a picked pill's New Chat starts in no project at once.
    @MainActor func testC3d_ComposeWithAPillAndTheSwitchOffStartsAtOnce() throws {
        let app = launch(extra: ["-hqn.newChatAsksProject", "NO"])
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        tapChip(app, "research")
        app.buttons["sessions.compose"].tap()
        XCTAssertTrue(waitUntil(8) { self.rpc("session.create").contains { $0["profile"] as? String == "research" } },
                      "a new Research chat, straight away")
        XCTAssertFalse(app.buttons["new-chat-bot-research"].exists, "no sheet")
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 8), "the new chat opens")
    }

    /// The empty page of a bot with no chats: its New Chat opens the same sheet, that bot lit.
    @MainActor func testC3e_EmptyBotPageOpensTheSheet() throws {
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        setRow("s-release", ["archived": true], event: true)
        XCTAssertTrue(waitUntil(15) { !self.row(app, "s-release").exists })
        tapChip(app, "deploys")
        let new = app.buttons["sessions.empty.compose"]
        XCTAssertTrue(new.waitForExistence(timeout: 5), "New Chat on the page")
        shot(app, "empty-bot")
        new.tap()
        XCTAssertTrue(app.buttons["new-chat-bot-deploys"].waitForExistence(timeout: 5), "the New Chat sheet")
        XCTAssertTrue(app.buttons["new-chat-bot-deploys"].isSelected, "Deploys is lit")
        XCTAssertTrue(app.buttons["new-chat-project-new"].exists, "New Project… is in it")
        shot(app, "empty-bot-sheet")
    }
}

extension SessionsTests {
    /// Owner report (2026-10-26, iPhone): Compose's sheet sat flush with the bottom of the screen, its bottom corners
    /// cut off by the screen's (the Desktop Look's 8 pt sheet radius, not concentric with them). Opens the sheet in both
    /// looks, with a few bots and with many, at its medium height and swiped up. HQN_SHOT_HOLD (seconds) holds each
    /// state so a masked `simctl io screenshot` can be taken; ThemeChromeSheetTests checks the radius itself.
    @MainActor func testC4_ComposeSheetClearsTheBottomEdge() throws {
        for (look, extra, count) in [("plain", [String](), 3), ("desktop", ["-HQDebugDesktopLook", "YES"], 3),
                                     ("plain-12", [], 12), ("desktop-12", ["-HQDebugDesktopLook", "YES"], 12)] {
            fixture("/__fixture/mode", ["bots": count])
            let app = launch(extra: extra)
            XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
            app.buttons["sessions.compose"].tap()
            let bots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'new-chat-bot-'"))
            XCTAssertTrue(bots.firstMatch.waitForExistence(timeout: 5), "New Chat")
            Thread.sleep(forTimeInterval: 0.8)
            shot(app, "compose-sheet-\(look)")
            Thread.sleep(forTimeInterval: Double(ProcessInfo.processInfo.environment["HQN_SHOT_HOLD"] ?? "") ?? 0)
            app.collectionViews.firstMatch.swipeUp()
            app.collectionViews.firstMatch.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
            shot(app, "compose-sheet-\(look)-scrolled")
            Thread.sleep(forTimeInterval: Double(ProcessInfo.processInfo.environment["HQN_SHOT_HOLD"] ?? "") ?? 0)
            app.terminate()
        }
    }
}

extension SessionsTests {
    /// Owner 2026-10-30: "a shortcut here to name the session". A new chat's intro offers Name Chat under Talk and Bot
    /// Info; it opens the Rename prompt with an empty field, the name goes out before anything is sent, and the
    /// shortcut leaves once the chat has a name.
    @MainActor func testC5_NameChatFromTheEmptyChat() throws {
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        tapChip(app, "research")
        app.buttons["sessions.compose"].tap()
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 8), "the new chat")
        let name = app.buttons["chat.intro.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 8), "an unnamed chat offers Name Chat")
        XCTAssertEqual(name.label, "Name Chat")
        XCTAssertGreaterThanOrEqual(name.frame.height, 44)
        let info = app.buttons["chat.intro.info"]
        if info.exists { XCTAssertGreaterThan(name.frame.minY, info.frame.maxY, "under the capsules") }
        shot(app, "C5-name-chat-intro")
        name.tap()
        let field = app.textFields["rename.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Name Chat expands inline into a text field")
        XCTAssertEqual(field.value as? String ?? "", field.placeholderValue ?? "", "the field opens empty, not \"New Chat\"")
        let save = app.buttons["chat.intro.name.save"]
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled, "Save waits for a name")
        shot(app, "C5-name-chat-inline")
        field.typeText("Hiring plan")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(waitUntil(5) { !field.exists }, "the inline field closed")
        XCTAssertTrue(waitUntil(5) { app.descendants(matching: .any)["chat.title"].label.contains("Hiring plan") }, "the bar shows it at once")
        XCTAssertTrue(waitUntil(8) { self.rpc("session.title").contains { $0["title"] as? String == "Hiring plan" } },
                      "session.title before the first message (\(rpc("session.title")))")
        XCTAssertTrue(waitUntil(5) { !name.exists }, "a named chat drops the shortcut")
        XCTAssertTrue(app.buttons["chat.intro.info"].exists || !info.exists, "the rest of the intro stays")
        shot(app, "C5-named")
    }

    /// Owner 2026-11-22: "Waking up…" over a new chat's intro, the keyboard up, sat right on the intro's name (the
    /// head hidden under the bar). The intro keeps clear of the pill.
    @MainActor func testC5c_WakingUpClearsTheIntro() throws {
        let app = launch()
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        tapChip(app, "research")
        fixture("/__fixture/fail", ["rpc": "session.resume", "delay": 25, "count": 1])
        app.buttons["sessions.compose"].tap()
        let start = app.buttons["new-chat-start"]
        if start.waitForExistence(timeout: 5) { start.tap() }   // the New Chat sheet, when it asks first
        let pill = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Waking up…")).firstMatch
        let talk = app.buttons["chat.intro.talk"]
        let both = waitUntil(15) { talk.exists && pill.exists }
        shot(app, "C5c-waking-intro")
        XCTAssertTrue(both, "the new chat's intro under Waking up… (intro \(talk.exists), pill \(pill.exists))")
        app.textViews["composer.text"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(pill.exists, "still waking")
        shot(app, "C5c-waking-intro-keyboard")
        // Squeezed by the keys the intro leaves out its face, so the name is its top (12 pt under the pill before).
        let title = app.staticTexts["chat.intro.title"]
        XCTAssertTrue(title.exists, "the intro's name is on screen")
        XCTAssertGreaterThanOrEqual(title.frame.minY, pill.frame.maxY + 20,
                                    "the intro starts clear of the pill (name \(title.frame), pill \(pill.frame))")
    }

    /// The same shortcut in the Desktop Look (screenshots; every look is checked, not just the iOS one).
    @MainActor func testC5b_NameChatInDesktopLook() throws {
        let app = launch(extra: ["-HQDebugDesktopLook", "YES"])
        XCTAssertTrue(row(app, "s-garden").waitForExistence(timeout: 15))
        tapChip(app, "research")
        app.buttons["sessions.compose"].tap()
        let name = app.buttons["chat.intro.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), "an unnamed chat offers Name Chat")
        XCTAssertGreaterThanOrEqual(name.frame.height, 44)
        shot(app, "C5b-name-chat-desktop")
        name.tap()
        let field = app.textFields["rename.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        shot(app, "C5b-name-chat-inline-desktop")
        app.buttons["chat.intro.name.cancel"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5), "Cancel keeps it")
    }
}
