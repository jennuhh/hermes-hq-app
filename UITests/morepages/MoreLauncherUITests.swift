import UIKit
import XCTest

final class MoreLauncherUITests: MorePagesCase {
    @MainActor private func launchGrid() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        app = XCUIApplication()
        app.launchEnvironment = ["HQN_SIGNIN_URL": account.url, "HQN_SIGNIN_USERNAME": account.username,
                                 "HQN_SIGNIN_PASSWORD": account.password]
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugResetTabs", "YES", "-HQDebugOpenMore", "YES",
                               "-hqn.more.discordInvite.closed.v2", "YES"]
        app.launch()
        let layout = app.buttons["more.layout"]
        XCTAssertTrue(app.cells["more-row-files"].waitForExistence(timeout: 15))
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        if layout.label == "Show Grid" { layout.tap() }
    }

    @MainActor func testGridListPinAndUndo() throws {
        try launchGrid()
        let files = app.cells["more-row-files"]
        let changes = app.cells["more-row-review"]
        let layout = app.navigationBars.buttons["more.layout"]
        let search = app.navigationBars.buttons["more.search"]
        XCTAssertTrue(search.isHittable)
        XCTAssertTrue(app.navigationBars.buttons["more.edit-tabs"].isHittable)
        XCTAssertGreaterThan(search.frame.midX, layout.frame.midX)
        XCTAssertFalse(app.searchFields["more.search.field"].exists)
        XCTAssertTrue(waitUntil(5) { changes.exists && files.frame.minY == changes.frame.minY })
        XCTAssertLessThanOrEqual(changes.frame.maxX, app.frame.maxX)
        shot("grid")
        layout.tap()
        XCTAssertTrue(waitUntil(5) { changes.frame.minY > files.frame.minY })
        XCTAssertTrue(search.isHittable)
        shot("list")
        layout.tap()
        XCTAssertTrue(waitUntil(5) { files.frame.minY == changes.frame.minY })

        files.press(forDuration: 0.85)
        let pin = app.buttons["Pin to Tab Bar"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        shot("hold")
        pin.tap()
        let replace = app.buttons["more.pin.replace.jobs"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        shot("replace")
        replace.tap()
        let undo = app.buttons["undo-pill.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Files"].exists)
        XCTAssertFalse(files.exists)
        shot("pinned")
        undo.tap()
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Jobs"].exists)
        XCTAssertFalse(app.tabBars.buttons["Files"].exists)
        files.tap()
        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 8))
    }

    @MainActor func testOptionsPinSurvivesRelaunchAndSearchShowsOneFilesTab() throws {
        try launchGrid()
        let files = app.cells["more-row-files"]
        defer { relaunch(["-HQDebugResetTabs", "YES"]) }
        let origin = files.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: files.frame.width - 25, dy: 25)).tap()
        let pin = app.buttons["Pin to Tab Bar"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()
        let jobs = app.buttons["more.pin.replace.jobs"]
        XCTAssertTrue(jobs.waitForExistence(timeout: 5))
        jobs.tap()
        XCTAssertTrue(app.tabBars.buttons["Files"].waitForExistence(timeout: 6))
        app.terminate()
        app.launchArguments = ["-HQDebugOpenMore", "YES"]
        app.launch()
        let tab = app.tabBars.buttons["Files"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        let search = app.navigationBars.buttons["more.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertFalse(files.exists)
        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("Files")
        let result = app.cells["more.result.goTo.tab-page-files"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertFalse(app.cells["more.result.goTo.files"].exists)
        result.tap()
        XCTAssertTrue(waitUntil(5) { tab.isSelected })
        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 8))
    }
}
