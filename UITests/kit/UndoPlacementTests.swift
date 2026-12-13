import XCTest

/// Use the actual two-tab demo. Its compact floating bar can cover a toast anchored to the window alone.
final class UndoPlacementTests: XCTestCase {
    @MainActor func testCopyAndUndoLeaveTheTabBarUsable() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-HQDemoLists", "-HQDemoStill", "YES", "-HQDemoNeutralNames", "YES", "-HQDemoTab", "1",
            "-HQDebugResetAccounts", "YES", "-HQDebugResetTheme", "YES", "-HQDebugDesktopLook", "NO",
            "-HQDebugNoSwipePeek", "YES", "-HQDemoUndoCopy", "YES", "-HQDebugHUDSeconds", "30",
            "-HQDebugUndoSeconds", "30"
        ]
        app.launch()
        let undo = app.buttons["undo-pill.undo"].firstMatch
        let copied = app.descendants(matching: .any)["toast.copied"].firstMatch
        let sessions = app.tabButton(id: "tab-sessions", label: "Sessions")
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        XCTAssertTrue(copied.waitForExistence(timeout: 4))
        XCTAssertTrue(sessions.waitForExistence(timeout: 4))
        let placement = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        placement.name = "Undo and Copy above Sessions"
        placement.lifetime = .keepAlways
        add(placement)
        XCTAssertLessThanOrEqual(copied.frame.maxY, undo.frame.minY)
        XCTAssertFalse(undo.frame.intersects(sessions.frame))
        XCTAssertTrue(undo.isHittable)
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 4))
        XCTAssertTrue(sessions.isHittable)
    }
}
