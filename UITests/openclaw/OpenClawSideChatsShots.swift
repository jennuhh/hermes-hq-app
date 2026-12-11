import XCTest

/// [openclaw-from] Screenshots of OpenClaw's Main chat and side chats against the stand-in gateway started with
/// `--side-chats` (scripts/fixtures/openclaw-gateway.py; invented data). Run by scripts/openclaw-side-chats-shots.sh,
/// which passes the gateway as TEST_RUNNER_HQN_OC_URL and the screenshot folder as TEST_RUNNER_HQN_SHOTS_DIR.
final class OpenClawSideChatsShots: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard env["HQN_OC_URL"] != nil else { throw XCTSkip("needs the stand-in OpenClaw gateway (HQN_OC_URL)") }
    }

    @MainActor func launch(dark: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-HQDebugNoSwipePeek", "YES", "-HQDebugResetSessionsView", "YES", "-dispatch.notifications.asked", "YES",
                               "-HQDebugResetAccounts", "YES", "-HQDebugAppearance", dark ? "dark" : "light"]
        app.launchEnvironment["HQN_SIGNIN_URL"] = env["HQN_OC_URL"]
        app.launchEnvironment["HQN_SIGNIN_OPENCLAW_TOKEN"] = env["HQN_OC_TOKEN"] ?? "demo-token-123"
        app.launchEnvironment["HQN_SIGNIN_LABEL"] = "Demo Claw"
        app.launch()
        let cont = app.buttons["Continue"]
        if cont.waitForExistence(timeout: 6) { cont.tap() }
        return app
    }

    @MainActor func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["HQN_SHOTS_DIR"], !dir.isEmpty {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    @MainActor func row(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.cells["session-row-\(id)"].firstMatch
    }

    @MainActor func openMenu(_ app: XCUIApplication) {
        let more = app.buttons["chat.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        sleep(1)
    }

    @MainActor func closeMenu(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        sleep(1)
    }

    @MainActor func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.waitForExistence(timeout: 5) { button.tap() }
        sleep(1)
    }

    @MainActor func testShots() throws {
        for dark in [false, true] {
            let app = launch(dark: dark)
            let suffix = dark ? "-dark" : ""
            let main = row(app, "agent:otto:main")
            XCTAssertTrue(main.waitForExistence(timeout: 30), "Main chat row")
            sleep(2)
            shot("1-chats-list\(suffix)")
            guard !dark else { app.terminate(); continue }

            // Main chat: opens as the agent's own chat.
            main.tap()
            XCTAssertTrue(app.textViews["composer.text"].waitForExistence(timeout: 15))
            sleep(2)
            shot("2-main-chat")
            openMenu(app)
            shot("3-main-chat-menu")
            closeMenu(app)
            back(app)

            // A side chat: says where it came from, and its ⋯ has Side Chat and Open Main chat.
            let side = row(app, "agent:otto:hq-trip")
            XCTAssertTrue(side.waitForExistence(timeout: 10))
            side.tap()
            XCTAssertTrue(app.textViews["composer.text"].waitForExistence(timeout: 15))
            sleep(2)
            shot("4-side-chat")
            openMenu(app)
            shot("5-side-chat-menu")
            let sideChat = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "chat.more.sideChat", "Side Chat")).firstMatch
            XCTAssertTrue(sideChat.waitForExistence(timeout: 5), "Side Chat in the ⋯")
            sideChat.tap()
            sleep(2)
            shot("6-side-chat-sheet")
            app.swipeDown(velocity: .fast)
            sleep(1)
            openMenu(app)
            let parent = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "chat.more.openParent", "Open Main chat")).firstMatch
            XCTAssertTrue(parent.waitForExistence(timeout: 5), "Open Main chat in the ⋯")
            parent.tap()
            sleep(2)
            shot("7-opened-main-from-side")
            back(app)

            // The fork names its source chat.
            let fork = row(app, "agent:otto:hq-trip-fork")
            XCTAssertTrue(fork.waitForExistence(timeout: 10))
            fork.tap()
            sleep(2)
            shot("8-fork-chat")
            app.terminate()
        }
    }
}
