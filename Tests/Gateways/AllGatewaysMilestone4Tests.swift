// [all-gateways] Milestone 4 unit tests: cross-gateway workspace tabs, unified persistence & pruning,
// mixed Hermes/OpenClaw theme stability, cross-gateway Open Quickly search, and scoped notification/badge math.

import Foundation
import Testing
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct AllGatewaysMilestone4Tests {
    private func makeBot(_ id: String,
                         name: String? = nil,
                         unread: Bool = false,
                         hidden: Bool = false,
                         canonicalSessionId: String? = nil) -> Bot {
        Bot(
            id: id,
            name: name ?? id.capitalized,
            isWorking: false,
            unread: unread,
            pinned: false,
            hidden: hidden,
            canonicalSessionId: canonicalSessionId
        )
    }

    private func makeRoom(_ id: String,
                          name: String,
                          unread: Bool = false,
                          hidden: Bool = false) -> GroupRowModel {
        GroupRowModel(
            id: id,
            name: name,
            image: nil,
            faces: [],
            line: "hello",
            tone: .secondary,
            time: nil,
            unread: unread,
            pinned: false,
            muted: false,
            memberCount: 2,
            running: false,
            sectionId: nil,
            order: nil,
            pinnedAt: nil,
            lastAt: 0,
            search: name.lowercased(),
            online: true,
            hidden: hidden
        )
    }

    @Test func workspaceTabRecordTabIdBackwardCompatibilityAndScoping() throws {
        let legacyBot = WorkspaceTabRecord(kind: .bot, profile: "default", id: "default", title: "Hermes")
        #expect(legacyBot.tabId == "bot:default")

        let legacySession = WorkspaceTabRecord(kind: .session, profile: "otto", id: "s1", title: "Deploy")
        #expect(legacySession.tabId == "session:otto:s1")

        let gwABot = WorkspaceTabRecord(kind: .bot, profile: "default", id: "default", title: "Hermes", accountId: "gw-a")
        let gwBBot = WorkspaceTabRecord(kind: .bot, profile: "default", id: "default", title: "Hermes", accountId: "gw-b")
        #expect(gwABot.tabId == "gw:gw-a:bot:default")
        #expect(gwBBot.tabId == "gw:gw-b:bot:default")
        #expect(gwABot.tabId != gwBBot.tabId)

        // Legacy JSON without `accountId` decodes cleanly with nil accountId.
        let legacyJSON = Data(#"[{"kind":"bot","profile":"default","id":"default","title":"Hermes"}]"#.utf8)
        let decoded = try JSONDecoder().decode([WorkspaceTabRecord].self, from: legacyJSON)
        #expect(decoded.count == 1)
        #expect(decoded[0].accountId == nil)
        #expect(decoded[0].tabId == "bot:default")
    }

    @Test func workspaceTabListUnifiedPersistenceAndPruning() {
        let suiteName = "hq.test.unifiedTabs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var list = WorkspaceTabList()
        let a = WorkspaceTabRecord(kind: .bot, profile: "default", id: "default", title: "Hermes", accountId: "gw-a")
        let b = WorkspaceTabRecord(kind: .bot, profile: "default", id: "default", title: "Hermes", accountId: "gw-b")
        let c = WorkspaceTabRecord(kind: .session, profile: "ivy", id: "s9", title: "Notes", accountId: "gw-c")
        #expect(list.open(a) == true)
        #expect(list.open(b) == true)
        #expect(list.open(c) == true)
        #expect(list.tabs.count == 3)

        list.saveUnified(defaults: defaults)
        var loaded = WorkspaceTabList.loadUnified(defaults: defaults)
        #expect(loaded.tabs == [a, b, c])

        // Removing gw-c from saved accounts prunes only gw-c tabs.
        #expect(loaded.prune(keepingAccounts: ["gw-a", "gw-b"]) == true)
        #expect(loaded.tabs == [a, b])
        #expect(loaded.prune(keepingAccounts: ["gw-a", "gw-b"]) == false)
    }

    @Test func allGatewaysThemePolicyKeepsMixedFleetStable() {
        // Single-gateway mode always follows the focused account's engine.
        #expect(AllGatewaysThemePolicy.targetOpenClawSide(focusedIsOpenClaw: true, allGatewaysActive: false, savedOpenClawFlags: [false, true]) == true)
        #expect(AllGatewaysThemePolicy.targetOpenClawSide(focusedIsOpenClaw: false, allGatewaysActive: false, savedOpenClawFlags: [false, true]) == false)

        // All Gateways mode with homogeneous fleets follows that fleet's engine.
        #expect(AllGatewaysThemePolicy.targetOpenClawSide(focusedIsOpenClaw: false, allGatewaysActive: true, savedOpenClawFlags: [false, false]) == false)
        #expect(AllGatewaysThemePolicy.targetOpenClawSide(focusedIsOpenClaw: true, allGatewaysActive: true, savedOpenClawFlags: [true, true]) == true)

        // All Gateways mode with mixed Hermes + OpenClaw fleet keeps current theme side stable (nil).
        #expect(AllGatewaysThemePolicy.targetOpenClawSide(focusedIsOpenClaw: true, allGatewaysActive: true, savedOpenClawFlags: [false, true]) == nil)
        #expect(AllGatewaysThemePolicy.targetOpenClawSide(focusedIsOpenClaw: false, allGatewaysActive: true, savedOpenClawFlags: [false, true]) == nil)
    }

    @Test func moreSearchRanksCrossGatewayBotsWithoutCollision() {
        let studioDefault = MoreSearch.Item(
            id: ScopedBotKey(accountId: "gw-studio", profile: "default").wireKey,
            title: "Hermes",
            detail: "Bot · Mac Studio",
            keywords: ["default", "Mac Studio", "studio.example.com"],
            accountId: "gw-studio",
            profile: "default"
        )
        let cloudDefault = MoreSearch.Item(
            id: ScopedBotKey(accountId: "gw-cloud", profile: "default").wireKey,
            title: "Hermes",
            detail: "Bot · Cloud",
            keywords: ["default", "Cloud", "cloud.example.com"],
            accountId: "gw-cloud",
            profile: "default"
        )

        // Querying the shared name returns both gateways' bots without dropping either.
        let both = MoreSearch.rank([studioDefault, cloudDefault], query: "hermes")
        #expect(both.count == 2)
        #expect(Set(both.compactMap(\.accountId)) == ["gw-studio", "gw-cloud"])

        // Querying by gateway name narrows directly to that gateway's bot.
        let cloudOnly = MoreSearch.rank([studioDefault, cloudDefault], query: "cloud")
        #expect(cloudOnly.count == 1)
        #expect(cloudOnly[0].accountId == "gw-cloud")
        #expect(cloudOnly[0].profile == "default")
    }

    @Test func notificationLocalInfoAndSecondaryBadgeIdsStayScoped() {
        let primaryInfo = NotificationText.localInfo(session: "s1", stored: "s1", request: "", kind: "message.complete", profile: "otto")
        #expect(primaryInfo["gatewayAccountId"] == nil)

        let secondaryInfo = NotificationText.localInfo(session: "s1", stored: "s1", request: "", kind: "message.complete", profile: "otto", accountId: "gw-cloud")
        #expect(secondaryInfo["gatewayAccountId"] == "gw-cloud")

        let secA = (
            accountId: "gw-a",
            bots: [
                makeBot("default", unread: true, canonicalSessionId: "same-session"),
                makeBot("hidden-bot", unread: true, hidden: true),
                makeBot("read-bot", unread: false),
            ],
            rooms: [
                makeRoom("r1", name: "Team", unread: true),
                makeRoom("r2", name: "Muted", unread: true, hidden: true),
            ]
        )
        let secB = (
            accountId: "gw-b",
            bots: [makeBot("default", unread: true, canonicalSessionId: "same-session")],
            rooms: [GroupRowModel]()
        )

        let ids = BadgeMath.secondaryIds([secA, secB])
        #expect(ids.count == 3)
        #expect(ids.contains("gw:gw-a:same-session"))
        #expect(ids.contains("gw:gw-a:room:r1"))
        #expect(ids.contains("gw:gw-b:same-session"))
        #expect(!ids.contains { $0.contains("hidden-bot") || $0.contains("r2") })
    }
}
