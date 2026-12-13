import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct MoreTileDetailsTests {
    @Test func noGatewayHasNoDetails() {
        #expect(MoreTileDetails.snapshot(pages: nil).isEmpty)
    }

    @Test func favoritesSkipOtherGatewaysAndHeadings() {
        let world = QuickTileWorld(bots: ["otto": "Otto"], currentGatewayId: "studio")
        var other = QuickTile(kind: .search)
        other.gatewayId = "other"
        var absent = QuickTile(kind: .talk)
        absent.bot = "ivy"
        var list = QuickTileList(tiles: [other, absent, QuickTile(kind: .section)])
        #expect(MoreTileDetails.favorites(list, world: world) == nil)
        list.tiles.append(QuickTile(kind: .search))
        #expect(MoreTileDetails.favorites(list, world: world) == "1 saved")
        let starter = QuickTileStore.listToShow(QuickTileList(), firstBot: ("otto", "Otto")).list
        #expect(MoreTileDetails.favorites(starter, world: world) == "\(starter.tiles.count) actions")
    }

    @Test func dueTodayUsesTheLocalDayAndSkipsDoneTasks() {
        let now = Chicago.date(2026, 10, 4, 16)
        let list = [
            TodoTask(id: "draft", title: "Draft notes", due: "2026-11-04"),
            TodoTask(id: "publish", title: "Publish", due: "2026-11-05T03:00:00Z"),
            TodoTask(id: "review", title: "Review", status: "done", due: "2026-11-04"),
            TodoTask(id: "plan", title: "Plan")
        ]
        #expect(MoreTileDetails.tasks(list, now: now, calendar: Chicago.calendar) == "2 due today")
        let tomorrow = Chicago.date(2026, 10, 5)
        #expect(MoreTileDetails.tasks(list, now: tomorrow, calendar: Chicago.calendar) == "3 open")
        #expect(MoreTileDetails.tasks([], now: tomorrow, calendar: Chicago.calendar) == "0 open")
    }

    @Test func tileCountIncludesOnlyTheSelectedScope() {
        let pins = ["otto", "ivy"].map {
            ArtifactPin(kind: .file, value: "daily.html", label: "", profile: $0, sessionId: "demo", sessionTitle: "Daily")
        }
        #expect(MoreTileDetails.pinned(pins, scope: PagesScope.all) == "2 pinned")
        #expect(MoreTileDetails.pinned(pins, scope: "otto") == "1 pinned")
        #expect(MoreTileDetails.pinned(pins, scope: "wren") == "0 pinned")
    }
}
