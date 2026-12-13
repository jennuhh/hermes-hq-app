import XCTest

/// Run with TEST_RUNNER_HQN_OC_URL pointed at openclaw-gateway.py --pages --organized.
final class OpenClawSessionDirectoryTests: XCTestCase {
    @MainActor private func launch(_ page: String, extra: [String] = []) throws -> XCUIApplication {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HQN_OC_URL"], let host = URL(string: url)?.host,
              ["localhost", "127.0.0.1", "::1"].contains(host) else { throw XCTSkip("Requires the local organized fixture") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HQN_SIGNIN_URL"] = url
        app.launchEnvironment["HQN_SIGNIN_OPENCLAW_TOKEN"] = "demo-token-123"
        app.launchArguments = [
            "-HQDebugResetAccounts", "YES", "-HQDebugResetTheme", "YES", "-HQDebugThemeSide", "openclaw",
            "-HQDebugDesktopLook", "YES", "-HQDebugOpenClawPage", page, "-HQDebugNoSwipePeek", "YES",
            "-dispatch.notifications.asked", "YES"
        ] + extra
        app.launch()
        return app
    }

    @MainActor func testNativeCommandChoicesAndSideChat() throws {
        let app = try launch("chat")
        let composer = app.textViews["composer.text"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        composer.tap()
        composer.typeText("/thi")
        let think = app.descendants(matching: .any).matching(identifier: "drawer.row./think").firstMatch
        XCTAssertTrue(think.waitForExistence(timeout: 10))
        think.tap()
        let high = app.descendants(matching: .any).matching(identifier: "drawer.row.high").firstMatch
        XCTAssertTrue(high.waitForExistence(timeout: 6))
        high.tap()
        XCTAssertEqual((composer.value as? String)?.trimmingCharacters(in: .whitespaces), "/think high")
        app.buttons["chat.more"].firstMatch.tap()
        let side = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "chat.more.sideChat", "Side Chat")).firstMatch
        XCTAssertTrue(side.waitForExistence(timeout: 6))
        side.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "openclaw.side-chat.draft").firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testUsageRangeAndChart() throws {
        let app = try launch("usage")
        let filters = app.buttons["openclaw.usage.filters"].firstMatch
        XCTAssertTrue(filters.waitForExistence(timeout: 30))
        let cost = app.buttons.matching(NSPredicate(format: "label == 'Cost'")).firstMatch
        XCTAssertTrue(cost.waitForExistence(timeout: 5))
        XCTAssertTrue(cost.isHittable, "The chart controls should be visible without scrolling")
        cost.tap()
        let daily = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Daily cost'")).firstMatch
        XCTAssertTrue(daily.waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label == 'Tokens'")).firstMatch.tap()
        let tokens = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Daily token usage'")).firstMatch
        XCTAssertTrue(tokens.waitForExistence(timeout: 5))
        cost.tap()
        XCTAssertTrue(daily.waitForExistence(timeout: 5))
        filters.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "openclaw.usage.start").firstMatch.waitForExistence(timeout: 5))
        filters.tap()
        XCTAssertTrue(cost.isHittable)
    }

    @MainActor func testMoreAndJobsNavigation() throws {
        let app = try launch("more-root")
        let settings = app.cells["more-row-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        XCTAssertTrue(app.cells["more-row-gateway"].firstMatch.exists)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        app.tabButton(id: "tab-jobs", label: "Jobs").tap()
        XCTAssertTrue(app.navigationBars["Jobs"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["jobs.new"].firstMatch.isHittable)
    }

    @MainActor func testPinnedDashboardOpensAsTabAndReturnsFromBoard() throws {
        let app = try launch("more-root", extra: ["-hqn.tabOrder", "(sessions, jobs, \"page.openclaw-dashboards\")"])
        XCTAssertTrue(app.buttons["more.search"].waitForExistence(timeout: 30))
        let tab = app.tabButton(id: "tab-page-openclaw-dashboards", label: "Dashboards")
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        tab.tap()
        let heading = app.navigationBars["Dashboards"]
        XCTAssertTrue(heading.waitForExistence(timeout: 6))
        let card = app.buttons["openclaw.dashboards.card.agent:otto:hq-demo1"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.tap()
        let detail = app.navigationBars["Release Checklist"]
        XCTAssertTrue(detail.waitForExistence(timeout: 6))
        detail.buttons.firstMatch.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 6))
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        let titleFrame = heading.frame
        card.swipeUp()
        XCTAssertTrue(heading.isHittable)
        XCTAssertEqual(heading.frame.maxY, titleFrame.maxY, accuracy: 1)
    }

    @MainActor func testPinnedSkillsKeepsItsPageThroughSiblingNavigation() throws {
        let app = try launch("more-root", extra: ["-hqn.tabOrder", "(sessions, jobs, \"page.openclaw-skills\")"])
        XCTAssertTrue(app.buttons["more.search"].waitForExistence(timeout: 30))
        let tab = app.tabButton(id: "tab-page-openclaw-skills", label: "Skills")
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        tab.tap()
        let heading = app.navigationBars["Skills"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        let plugins = app.buttons["Plugins"].firstMatch
        XCTAssertTrue(plugins.waitForExistence(timeout: 6))
        plugins.tap()
        XCTAssertTrue(app.navigationBars["Plugins"].waitForExistence(timeout: 8))
        app.buttons["Skill Workshop"].firstMatch.tap()
        let workshop = app.navigationBars["Skill Workshop"]
        XCTAssertTrue(workshop.waitForExistence(timeout: 8))
        workshop.buttons.firstMatch.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertTrue(tab.isSelected)
    }

    @MainActor func testDashboardSearchAndBack() throws {
        let app = try launch("more-root")
        let search = app.buttons["more.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        let field = app.searchFields["more.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        app.typeText("widgets")
        let result = app.cells["more.result.goTo.openclaw-dashboards"]
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        result.tap()
        let heading = app.navigationBars["Dashboards"]
        XCTAssertTrue(heading.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["openclaw.dashboards.card.agent:otto:hq-demo1"].waitForExistence(timeout: 8))
        heading.buttons.firstMatch.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        XCTAssertEqual(field.value as? String, "widgets")
    }

    @MainActor func testDashboardReportsFromMore() throws {
        let app = try launch("more-root")
        func containsText(_ text: String) -> NSPredicate {
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        }
        let list = app.collectionViews["more.list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 30))
        let row = list.cells["more-row-openclaw-dashboards"].firstMatch
        for _ in 0..<3 where !row.exists || !row.isHittable { list.swipeUp() }
        XCTAssertTrue(row.isHittable)
        row.tap()
        XCTAssertTrue(app.navigationBars["Dashboards"].waitForExistence(timeout: 6))

        // The fixture sends the Checks widget first on the wire. The preview must use Overview.
        let card = app.buttons["openclaw.dashboards.card.agent:otto:hq-demo1"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(card.label.contains("Release Checklist"))
        XCTAssertFalse(app.buttons["openclaw.dashboards.card.agent:otto:main"].exists)
        let metric = containsText("18 of 20")
        let preview = XCTNSPredicateExpectation(predicate: metric, object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [preview], timeout: 6), .completed)
        card.tap()
        XCTAssertTrue(app.navigationBars["Release Checklist"].waitForExistence(timeout: 6))

        let checks = app.buttons["openclaw.dashboards.tab.checks"].firstMatch
        XCTAssertTrue(checks.waitForExistence(timeout: 8))
        let count = app.descendants(matching: .any).matching(metric).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 6))
        XCTAssertTrue(count.isHittable)
        checks.tap()
        let review = app.descendants(matching: .any).matching(containsText("Sign-in flow")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 6))
        XCTAssertTrue(review.isHittable)
        let guide = app.descendants(matching: .any).matching(containsText("Review guide")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        XCTAssertFalse(count.exists)
        app.buttons["openclaw.dashboards.tab.overview"].tap()
        XCTAssertTrue(count.waitForExistence(timeout: 6))
        XCTAssertFalse(review.exists)
    }

    @MainActor func testManageFromChats() throws {
        let app = try launch("chats")
        let filter = app.buttons["sessions.filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 30))
        filter.tap()
        let manage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Manage Sessions")).firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 6))
        manage.tap()

        let row = app.buttons["openclaw.manage.session.agent:otto:hq-release"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let thinking = app.buttons["openclaw.manage.option.thinkingLevel"].firstMatch
        XCTAssertTrue(thinking.waitForExistence(timeout: 6))
        if !thinking.isHittable { app.swipeUp() }
        thinking.tap()
        let high = app.buttons["High"].firstMatch
        XCTAssertTrue(high.waitForExistence(timeout: 4))
        high.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "High"), object: thinking)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        if !app.buttons["Session Tools"].firstMatch.isHittable { app.swipeDown() }
        app.buttons["Session Tools"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Session Tools"].waitForExistence(timeout: 6))
        app.navigationBars["Session Tools"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Session"].waitForExistence(timeout: 6))
        app.navigationBars["Session"].buttons.firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        // The Chats view behind the sheet also has an Archived control.
        let archived = app.buttons.matching(NSPredicate(format: "label == 'Archived' AND identifier != 'sessions.side.archived'")).firstMatch
        if !archived.isHittable { row.swipeDown() }
        archived.tap()
        XCTAssertTrue(app.buttons["openclaw.manage.session.agent:otto:hq-old-trip"].waitForExistence(timeout: 6))
        XCTAssertFalse(row.exists)
    }
}
