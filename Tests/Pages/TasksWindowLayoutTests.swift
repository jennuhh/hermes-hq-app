// Unit tests for standalone Mac Tasks window frame placement and split pane layout rules.

import CoreGraphics
import Testing
@testable import HermesHQNative

struct TasksWindowLayoutTests {
    @Test func initialFrameRestoresSavedAndFitsInsideVisibleScreen() {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let saved = WindowFit.encode(CGRect(x: 1200, y: 600, width: 900, height: 600))
        let frame = TasksWindowLayout.initialFrame(saved: saved, main: CGRect(x: 100, y: 100, width: 1100, height: 750), visible: screen)
        #expect(frame != nil)
        #expect(frame!.width == 900)
        #expect(frame!.height == 600)
        #expect(frame!.maxX <= screen.maxX)
        #expect(frame!.maxY <= screen.maxY)
        #expect(frame!.minX >= screen.minX)
        #expect(frame!.minY >= screen.minY)
    }

    @Test func initialFrameOffsetsFromMainWindowWhenNoSavedFrame() {
        let screen = CGRect(x: 0, y: 25, width: 1920, height: 1055)
        let main = CGRect(x: 100, y: 80, width: 1200, height: 800)
        let frame = TasksWindowLayout.initialFrame(saved: nil, main: main, visible: screen)
        #expect(frame == CGRect(x: 148, y: 116, width: TasksWindowLayout.defaultSize.width, height: TasksWindowLayout.defaultSize.height))
    }

    @Test func initialFrameCentresInVisibleScreenWithoutMainWindow() {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let frame = TasksWindowLayout.initialFrame(saved: "invalid", main: nil, visible: screen)
        #expect(frame == CGRect(x: 200, y: 103, width: TasksWindowLayout.defaultSize.width, height: TasksWindowLayout.defaultSize.height))
    }

    @Test func panesGiveFullWindowToListWhenNoDetailIsOpen() {
        let bounds = CGRect(x: 0, y: 0, width: 1040, height: 720)
        let panes = TasksWindowLayout.panes(bounds: bounds, hasDetail: false, wantedListWidth: 420)
        #expect(panes.showsList)
        #expect(!panes.showsDetail)
        #expect(!panes.isSplit)
        #expect(panes.dividerX == nil)
        #expect(panes.listFrame == bounds)
    }

    @Test func panesShowSideBySideSplitWhenWideEnough() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 720)
        let panes = TasksWindowLayout.panes(bounds: bounds, hasDetail: true, wantedListWidth: 420, rtl: false, scale: 2)
        #expect(panes.showsList)
        #expect(panes.showsDetail)
        #expect(panes.isSplit)
        #expect(panes.listFrame == CGRect(x: 0, y: 0, width: 420, height: 720))
        #expect(panes.dividerX == 420)
        #expect(panes.detailFrame == CGRect(x: 420.5, y: 0, width: 579.5, height: 720))
    }

    @Test func panesShowDetailFullWidthWhenNarrow() {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 720)
        let panes = TasksWindowLayout.panes(bounds: bounds, hasDetail: true, wantedListWidth: 420)
        #expect(!panes.showsList)
        #expect(panes.showsDetail)
        #expect(!panes.isSplit)
        #expect(panes.dividerX == nil)
        #expect(panes.detailFrame == bounds)
    }

    @Test func panesClampListWidthSoDetailKeepsMinimumRoom() {
        #expect(TasksWindowLayout.clampedListWidth(100, totalWidth: 1000) == TasksWindowLayout.minListWidth)
        #expect(TasksWindowLayout.clampedListWidth(900, totalWidth: 1000) == TasksWindowLayout.maxListWidth)
        // At 780 pt wide, detail needs 360 pt, so list clamps to 420 pt.
        #expect(TasksWindowLayout.clampedListWidth(600, totalWidth: 780) == 420)
    }

    @Test func panesMirrorCleanlyForRightToLeft() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 720)
        let panes = TasksWindowLayout.panes(bounds: bounds, hasDetail: true, wantedListWidth: 400, rtl: true, scale: 2)
        #expect(panes.isSplit)
        #expect(panes.detailFrame == CGRect(x: 0, y: 0, width: 599.5, height: 720))
        #expect(panes.dividerX == 599.5)
        #expect(panes.listFrame == CGRect(x: 600, y: 0, width: 400, height: 720))
    }
}
