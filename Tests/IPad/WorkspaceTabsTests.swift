import CoreGraphics
import Foundation
import Testing
@testable import HermesHQNative

@Suite("Workspace tabs")
struct WorkspaceTabsTests {
    private func session(_ id: String, profile: String = "otto", title: String? = nil) -> WorkspaceTabRecord {
        WorkspaceTabRecord(kind: .session, profile: profile, id: id, title: title ?? "Session \(id)")
    }

    private func bot(_ id: String, title: String? = nil) -> WorkspaceTabRecord {
        WorkspaceTabRecord(kind: .bot, profile: id, id: id, title: title ?? id.capitalized)
    }

    @Test func openedSessionsAppendWithoutEvictionCap() {
        var list = WorkspaceTabList()
        for i in 1...12 {
            let added = list.open(session("s\(i)"))
            #expect(added)
        }
        #expect(list.tabs.count == 12)
        #expect(list.tabs.map(\.id) == (1...12).map { "s\($0)" })
    }

    @Test func reopeningExistingTabKeepsItsPositionAndUpdatesTitle() {
        var list = WorkspaceTabList(tabs: [session("s1", title: "Old"), session("s2"), bot("ivy")])
        let changed = list.open(session("s1", title: "Renamed"))
        #expect(changed)
        #expect(list.tabs.map(\.id) == ["s1", "s2", "ivy"])
        #expect(list.tabs[0].title == "Renamed")
        // Opening again with identical title is a no-op
        let repeated = list.open(session("s1", title: "Renamed"))
        #expect(!repeated)
    }

    @Test func closingActiveTabSelectsNeighborRightThenLeft() {
        var list = WorkspaceTabList(tabs: [session("s1"), session("s2"), session("s3")])
        let active2 = list.tabs[1].tabId
        let firstClose = list.close(tabId: active2, activeTabId: active2)
        #expect(firstClose.removed)
        #expect(firstClose.nextActive?.id == "s3")
        #expect(list.tabs.map(\.id) == ["s1", "s3"])

        // Closing rightmost active tab falls back to the tab on its left
        let active3 = list.tabs[1].tabId
        let secondClose = list.close(tabId: active3, activeTabId: active3)
        #expect(secondClose.removed)
        #expect(secondClose.nextActive?.id == "s1")
        #expect(list.tabs.map(\.id) == ["s1"])

        // Closing the final active tab returns nil
        let active1 = list.tabs[0].tabId
        let lastClose = list.close(tabId: active1, activeTabId: active1)
        #expect(lastClose.removed)
        #expect(lastClose.nextActive == nil)
        #expect(list.tabs.isEmpty)
    }

    @Test func closingInactiveTabLeavesActiveAlone() {
        var list = WorkspaceTabList(tabs: [session("s1"), session("s2"), session("s3")])
        let result = list.close(tabId: list.tabs[0].tabId, activeTabId: list.tabs[2].tabId)
        #expect(result.removed)
        #expect(result.nextActive == nil)
        #expect(list.tabs.map(\.id) == ["s2", "s3"])
    }

    @Test func closeOthersAndCloseToRight() {
        var list = WorkspaceTabList(tabs: [session("s1"), session("s2"), session("s3"), session("s4")])
        let keep2 = list.tabs[1].tabId
        let closedRight = list.closeToRight(of: keep2)
        #expect(closedRight)
        #expect(list.tabs.map(\.id) == ["s1", "s2"])
        let closedRightAgain = list.closeToRight(of: keep2)
        #expect(!closedRightAgain)

        let closedOthers = list.closeOthers(keeping: keep2)
        #expect(closedOthers)
        #expect(list.tabs.map(\.id) == ["s2"])
        let closedAll = list.closeAll()
        #expect(closedAll)
        #expect(list.tabs.isEmpty)
    }

    @Test func persistsPerGatewayAcrossRelaunches() {
        let suiteName = "hq.tests.workspace-tabs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var gwA = WorkspaceTabList()
        gwA.open(session("a1", title: "Plan week"))
        gwA.open(bot("otto", title: "Otto"))
        gwA.save(gatewayId: "gw-a", defaults: defaults)

        var gwB = WorkspaceTabList()
        gwB.open(session("b1", title: "Release notes"))
        gwB.save(gatewayId: "gw-b", defaults: defaults)

        let loadedA = WorkspaceTabList.load(gatewayId: "gw-a", defaults: defaults)
        let loadedB = WorkspaceTabList.load(gatewayId: "gw-b", defaults: defaults)
        #expect(loadedA == gwA)
        #expect(loadedB == gwB)

        // Closing all tabs clears persisted state
        gwA.closeAll()
        gwA.save(gatewayId: "gw-a", defaults: defaults)
        #expect(WorkspaceTabList.load(gatewayId: "gw-a", defaults: defaults).tabs.isEmpty)
    }

    @Test("Show Next Tab and Show Previous Tab step to the neighbour and wrap round at either end, as Safari's ⌃Tab does")
    func cyclingWrapsRound() {
        #expect(WorkspaceTabList.cycledIndex(count: 4, active: 0, step: 1) == 1)
        #expect(WorkspaceTabList.cycledIndex(count: 4, active: 2, step: -1) == 1)
        #expect(WorkspaceTabList.cycledIndex(count: 4, active: 3, step: 1) == 0)
        #expect(WorkspaceTabList.cycledIndex(count: 4, active: 0, step: -1) == 3)
    }

    @Test("With one tab, none, or no step there is nowhere to go; from a page with no tab the walk starts at an end")
    func cyclingEdges() {
        #expect(WorkspaceTabList.cycledIndex(count: 1, active: 0, step: 1) == nil)
        #expect(WorkspaceTabList.cycledIndex(count: 1, active: 0, step: -1) == nil)
        #expect(WorkspaceTabList.cycledIndex(count: 0, active: nil, step: 1) == nil)
        #expect(WorkspaceTabList.cycledIndex(count: 3, active: 1, step: 0) == nil)
        #expect(WorkspaceTabList.cycledIndex(count: 3, active: nil, step: 1) == 0)
        #expect(WorkspaceTabList.cycledIndex(count: 3, active: nil, step: -1) == 2)
        #expect(WorkspaceTabList.cycledIndex(count: 1, active: nil, step: 1) == 0)
        #expect(WorkspaceTabList.cycledIndex(count: 3, active: 7, step: 1) == 0)
    }

    @Test("Moving a tab by index or offset reorders sessions and bot chats and clamps bounds")
    func moveByIndexAndOffset() {
        var list = WorkspaceTabList(tabs: [session("s1"), bot("otto"), session("s2"), bot("ivy")])

        let movedToFront = list.move(tabId: "bot:ivy", toIndex: 0)
        #expect(movedToFront)
        #expect(list.tabs.map(\.tabId) == ["bot:ivy", "session:otto:s1", "bot:otto", "session:otto:s2"])

        // Out-of-bounds target clamps to the ends
        let movedToEnd = list.move(tabId: "bot:ivy", toIndex: 99)
        #expect(movedToEnd)
        #expect(list.tabs.map(\.tabId) == ["session:otto:s1", "bot:otto", "session:otto:s2", "bot:ivy"])

        // Moving to same slot or unknown id is a no-op
        let sameSlot = list.move(tabId: "bot:ivy", toIndex: 3)
        let unknown = list.move(tabId: "session:otto:missing", toIndex: 0)
        #expect(!sameSlot)
        #expect(!unknown)

        // Step left/right
        let steppedRight = list.move(tabId: "bot:otto", by: 1)
        #expect(steppedRight)
        #expect(list.tabs.map(\.tabId) == ["session:otto:s1", "session:otto:s2", "bot:otto", "bot:ivy"])
        let steppedLeft = list.move(tabId: "bot:otto", by: -2)
        #expect(steppedLeft)
        #expect(list.tabs.map(\.tabId) == ["bot:otto", "session:otto:s1", "session:otto:s2", "bot:ivy"])

        // Edge refusals and zero offset
        let pastLeft = list.move(tabId: "bot:otto", by: -1)
        let pastRight = list.move(tabId: "bot:ivy", by: 1)
        let zeroOffset = list.move(tabId: "session:otto:s1", by: 0)
        #expect(!pastLeft)
        #expect(!pastRight)
        #expect(!zeroOffset)
    }

    @Test("Reordering by id list deduplicates, ignores unknown ids, preserves newly added tabs, and persists")
    func reorderByIdsAndPersist() {
        let suiteName = "hq.tests.workspace-tabs.reorder.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var list = WorkspaceTabList(tabs: [session("s1"), bot("otto"), session("s2"), bot("ivy")])
        // Unknown id ignored, duplicate ignored, unlisted tab ("bot:ivy") preserved at the end
        let reordered = list.reorder(tabIds: ["session:otto:s2", "bot:missing", "session:otto:s1", "session:otto:s2", "bot:otto"])
        #expect(reordered)
        #expect(list.tabs.map(\.tabId) == ["session:otto:s2", "session:otto:s1", "bot:otto", "bot:ivy"])

        // Reapplying identical order is a no-op
        let repeated = list.reorder(tabIds: ["session:otto:s2", "session:otto:s1", "bot:otto", "bot:ivy"])
        #expect(!repeated)

        // Persisted order survives reload
        list.save(gatewayId: "gw-reorder", defaults: defaults)
        let loaded = WorkspaceTabList.load(gatewayId: "gw-reorder", defaults: defaults)
        #expect(loaded.tabs.map(\.tabId) == ["session:otto:s2", "session:otto:s1", "bot:otto", "bot:ivy"])

        // Closing after reorder picks the new neighbor on the right
        let closed = list.close(tabId: "session:otto:s1", activeTabId: "session:otto:s1")
        #expect(closed.removed && closed.nextActive?.tabId == "bot:otto")
    }

    @Test("Horizontal drag reorder swaps past neighbor midpoints without oscillating across variable widths")
    func dragReorderVariableWidths() {
        let order = ["wide", "narrow", "mid"]
        let widths: [String: CGFloat] = ["wide": 240, "narrow": 100, "mid": 160]
        let spacing: CGFloat = 4
        let total = WorkspaceTabList.totalWidth(for: order, widths: widths, spacing: spacing)
        #expect(total == 508)

        // Clamping keeps dragged tab within strip bounds
        #expect(WorkspaceTabList.clampedDragMinX(-25, draggedWidth: 240, totalWidth: total) == 0)
        #expect(WorkspaceTabList.clampedDragMinX(999, draggedWidth: 240, totalWidth: total) == total - 240)

        // Dragging "wide" right: narrow sits at [244, 344], mid = 294.
        // Before crossing midpoint (trailing = 293 -> minX = 53): stays in place.
        #expect(WorkspaceTabList.reorderedDuringDrag(
            order: order, draggedId: "wide", draggedMinX: 53, widths: widths, spacing: spacing
        ) == ["wide", "narrow", "mid"])

        // Crossing midpoint (trailing = 295 -> minX = 55): swaps past "narrow".
        let afterSwap = WorkspaceTabList.reorderedDuringDrag(
            order: order, draggedId: "wide", draggedMinX: 55, widths: widths, spacing: spacing
        )
        #expect(afterSwap == ["narrow", "wide", "mid"])

        // Holding the exact same x after swap MUST NOT oscillate back ("narrow" mid is now 50 < 55).
        #expect(WorkspaceTabList.reorderedDuringDrag(
            order: afterSwap, draggedId: "wide", draggedMinX: 55, widths: widths, spacing: spacing
        ) == ["narrow", "wide", "mid"])

        // Fast jump all the way to the trailing edge crosses multiple tabs in a single step.
        #expect(WorkspaceTabList.reorderedDuringDrag(
            order: order, draggedId: "wide", draggedMinX: total - 240, widths: widths, spacing: spacing
        ) == ["narrow", "mid", "wide"])

        // Dragging "mid" left all the way to 0 moves it to slot 0 cleanly.
        let movedLeft = WorkspaceTabList.reorderedDuringDrag(
            order: order, draggedId: "mid", draggedMinX: 0, widths: widths, spacing: spacing
        )
        #expect(movedLeft == ["mid", "wide", "narrow"])
        #expect(WorkspaceTabList.reorderedDuringDrag(
            order: movedLeft, draggedId: "mid", draggedMinX: 0, widths: widths, spacing: spacing
        ) == ["mid", "wide", "narrow"])
    }

    @Test("Horizontal drag reorder handles right-to-left visual slot mapping")
    func dragReorderRTL() {
        let order = ["first", "second", "third"]
        let widths: [String: CGFloat] = ["first": 100, "second": 100, "third": 100]
        let spacing: CGFloat = 4
        // In RTL, visual left-to-right is ["third", "second", "first"]:
        // third: 0..100, second: 104..204, first: 208..308
        let starts = WorkspaceTabList.slotStarts(for: order, widths: widths, spacing: spacing, rightToLeft: true)
        #expect(starts["third"] == 0)
        #expect(starts["second"] == 104)
        #expect(starts["first"] == 208)

        // Dragging "first" (at x=208) visually left past "second"'s midpoint (154) swaps it after "second" logically.
        let moved = WorkspaceTabList.reorderedDuringDrag(
            order: order, draggedId: "first", draggedMinX: 150, widths: widths, spacing: spacing, rightToLeft: true
        )
        #expect(moved == ["second", "first", "third"])
    }
}
