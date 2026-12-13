// [all-gateways] Milestone 3 unit tests: GatewayRosterBuilder composition, global Pinned disambiguation,
// stable gateway ordering, hidden roll-up, activity-merged rows, and cross-gateway search/filtering.

import Foundation
import Testing
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct GatewayRosterModelTests {
    private func makeBot(_ id: String,
                         name: String? = nil,
                         pinned: Bool = false,
                         hidden: Bool = false,
                         unread: Bool = false,
                         working: Bool = false,
                         lastActive: Date? = nil,
                         preview: String? = nil) -> Bot {
        Bot(
            id: id,
            name: name ?? id.capitalized,
            preview: preview,
            lastActive: lastActive,
            isWorking: working,
            unread: unread,
            pinned: pinned,
            hidden: hidden
        )
    }

    private func makeRoom(_ id: String,
                          name: String,
                          pinned: Bool = false,
                          hidden: Bool = false,
                          unread: Bool = false,
                          running: Bool = false,
                          lastAtMs: Double = 0) -> GroupRowModel {
        GroupRowModel(
            id: id,
            name: name,
            image: nil,
            faces: [],
            line: "hello",
            tone: .secondary,
            time: lastAtMs > 0 ? Date(timeIntervalSince1970: lastAtMs / 1000) : nil,
            unread: unread,
            pinned: pinned,
            muted: false,
            memberCount: 2,
            running: running,
            sectionId: nil,
            order: nil,
            pinnedAt: nil,
            lastAt: lastAtMs,
            search: name.lowercased(),
            online: true,
            hidden: hidden
        )
    }

    @Test func buildsGatewayGroupsWithDistinctDuplicateProfilesAndGlobalPinned() {
        let sourceA = GatewayRosterBuilder.Source(
            accountId: "gw-mac",
            title: "Mac Studio",
            hostAndPort: "mac.example.com:9119",
            kind: .standard,
            tone: .online,
            statusLabel: nil,
            isPrimary: true,
            isHydrating: false,
            bots: [
                makeBot("default", name: "Hermes", pinned: true),
                makeBot("otto", name: "Otto"),
                makeBot("secret", name: "Secret", hidden: true),
            ],
            rooms: []
        )
        let sourceB = GatewayRosterBuilder.Source(
            accountId: "gw-cloud",
            title: "Cloud",
            hostAndPort: "cloud.example.com",
            kind: .cloud,
            tone: .pending,
            statusLabel: "Connecting…",
            isPrimary: false,
            isHydrating: false,
            bots: [
                makeBot("default", name: "Hermes", pinned: true),
                makeBot("wren", name: "Wren"),
            ],
            rooms: []
        )

        // Saved order places Cloud first and Mac Studio second.
        let roster = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: ["gw-cloud", "gw-mac"])

        #expect(roster.orderedAccountIds == ["gw-cloud", "gw-mac"])
        #expect(roster.pinnedBots.count == 2)
        #expect(roster.pinnedBots[0].displayName == "Hermes · Cloud")
        #expect(roster.pinnedBots[1].displayName == "Hermes · Mac Studio")
        #expect(roster.pinnedBots[0].wireKey != roster.pinnedBots[1].wireKey)

        // Non-pinned non-hidden bots stay under their respective gateway groups without repeating the gateway suffix.
        #expect(roster.gateways[0].meta.title == "Cloud")
        #expect(roster.gateways[0].meta.tone == .pending)
        #expect(roster.gateways[0].meta.statusLabel == "Connecting…")
        #expect(roster.gateways[0].bots.map(\.displayName) == ["Wren"])
        #expect(roster.gateways[0].meta.itemCount == 1)

        #expect(roster.gateways[1].meta.title == "Mac Studio")
        #expect(roster.gateways[1].bots.map(\.displayName) == ["Otto"])
        #expect(roster.gateways[1].meta.itemCount == 1)

        // Hidden bots roll up cleanly at the bottom.
        #expect(roster.hiddenBots.map(\.bot.id) == ["secret"])
    }

    @Test func mergesBotsAndRoomsByRecentActivityInsideGateway() {
        let source = GatewayRosterBuilder.Source(
            accountId: "gw-mac",
            title: "Mac Studio",
            hostAndPort: "mac.example.com",
            kind: .standard,
            tone: .online,
            statusLabel: nil,
            isPrimary: true,
            isHydrating: false,
            bots: [
                makeBot("otto", lastActive: Date(timeIntervalSince1970: 300)),
                makeBot("ivy", lastActive: Date(timeIntervalSince1970: 100)),
            ],
            rooms: [
                makeRoom("room-1", name: "Ops", lastAtMs: 200_000),
            ]
        )
        let roster = GatewayRosterBuilder.build(sources: [source], savedOrder: [])
        let rows = roster.gateways[0].mergedRows()
        #expect(rows == [
            .bot(ScopedBotKey(accountId: "gw-mac", profile: "otto").wireKey),
            .room(ScopedRoomKey(accountId: "gw-mac", roomId: "room-1").wireKey),
            .bot(ScopedBotKey(accountId: "gw-mac", profile: "ivy").wireKey),
        ])
    }

    @Test func sameNameBotsKeepIdentityOnTheRowTileAndDeleteConfirmation() {
        func source(_ id: String, title: String, pinned: Bool = false) -> GatewayRosterBuilder.Source {
            .init(accountId: id, title: title, hostAndPort: "\(id).example.com", kind: .standard, tone: .online,
                  statusLabel: nil, isPrimary: id == "first", isHydrating: false,
                  bots: [makeBot("ivy", name: "Ivy", pinned: pinned, unread: true, preview: "Ready")], rooms: [])
        }
        let sources = [source("first", title: "Work"), source("second", title: "Home", pinned: true)]
        let list = GatewayRosterBuilder.build(sources: sources, savedOrder: [])
        let items = list.gateways.flatMap(\.bots) + list.pinnedBots
        #expect(items.map(\.displayName) == ["Ivy · Work", "Ivy · Home"])
        #expect(items.map(\.actionName) == items.map(\.displayName))
        let speech = items.map { BotList.accessibilityLabel($0.bot, time: "", gatewayTag: $0.gatewayTag) }
        #expect(speech == ["Ivy · Work. Ready. Unread", "Ivy · Home. Ready. Unread. Pinned"])
        #expect(items.allSatisfy { BotExtrasRules.deleteTitle($0.actionName).contains($0.displayName) })
        let twins = GatewayRosterBuilder.build(sources: [source("first", title: "Work"), source("second", title: "Work")],
                                               savedOrder: [], query: "Ivy")
        #expect(twins.searchBots.map(\.displayName) == ["Ivy · Work (first.example.com)", "Ivy · Work (second.example.com)"])
    }

    @Test func searchAndActivityFilterSpanAllGatewaysWithDisambiguation() {
        let sourceA = GatewayRosterBuilder.Source(
            accountId: "gw-mac",
            title: "Mac Studio",
            hostAndPort: "mac.example.com",
            kind: .standard,
            tone: .online,
            statusLabel: nil,
            isPrimary: true,
            isHydrating: false,
            bots: [
                makeBot("otto", name: "Otto", unread: true, preview: "Build passed"),
                makeBot("ivy", name: "Ivy", working: true),
            ],
            rooms: [makeRoom("r1", name: "Launch", running: true)]
        )
        let sourceB = GatewayRosterBuilder.Source(
            accountId: "gw-cloud",
            title: "Cloud",
            hostAndPort: "cloud.example.com",
            kind: .cloud,
            tone: .online,
            statusLabel: nil,
            isPrimary: false,
            isHydrating: false,
            bots: [
                makeBot("otto", name: "Otto", working: true),
            ],
            rooms: []
        )

        // Query matches identically named bots on both gateways with gateway disambiguation.
        let byName = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], query: "otto")
        #expect(byName.isFiltered)
        #expect(byName.searchBots.map(\.displayName) == ["Otto · Mac Studio", "Otto · Cloud"])

        // Query matching gateway name surfaces that gateway's bots.
        let byGateway = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], query: "cloud")
        #expect(byGateway.searchBots.map(\.accountId) == ["gw-cloud"])

        // Active activity filter spans both gateways.
        let working = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], activity: .active)
        #expect(working.searchBots.map(\.bot.id) == ["ivy", "otto"])

        // Kind filter `.groups` returns only rooms.
        let groupsOnly = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], activity: .active, kind: .groups)
        #expect(groupsOnly.searchBots.isEmpty)
        #expect(groupsOnly.searchRooms.map(\.room.id) == ["r1"])
    }
}
