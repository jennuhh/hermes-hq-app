// [quick-actions] Unit tests for expanded Favorites: new live widget & shortcut kinds, full size vocabulary,
// responsive 2D Bento layout (`QuickTileLayout`), multi-page spaces, collapsible sections, presets, routines,
// gateway filtering, and cross-device sync (`FavoritesSync`).

import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

@Suite struct FavoritesExpandedModelTests {
    @Test func newKindsRoundTripThroughStore() throws {
        let box = IntentsDefaults()
        var list = QuickTileList()

        var tasks = QuickTile(id: "t-tasks", kind: .tasks, name: "Today", size: .large)
        tasks.taskView = "today"
        tasks.taskViewName = "Today"

        var goal = QuickTile(id: "t-goal", kind: .goal, name: "Ship v2", size: .wide)
        goal.goalId = "g1"
        goal.goalName = "Ship v2"

        var routine = QuickTile(id: "t-routine", kind: .routine, name: "Morning")
        routine.steps = [
            QuickRoutineStep(id: "s1", kind: .runJob, job: "otto|brief", jobName: "Brief"),
            QuickRoutineStep(id: "s2", kind: .openPage, page: "tasks", pageName: "Tasks"),
        ]

        var link = QuickTile(id: "t-link", kind: .link, name: "Docs", size: .mini)
        link.url = "https://example.com/docs"

        var sec = QuickTile(id: "t-sec", kind: .section, name: "Work")
        sec.collapsed = true

        var usage = QuickTile(id: "t-usage", kind: .usage, name: "Usage", size: .tallCard)
        usage.days = 30

        list.add(tasks)
        list.add(goal)
        list.add(routine)
        list.add(link)
        list.add(sec)
        list.add(usage)

        #expect(QuickTileStore.save(list, box.defaults))
        let back = QuickTileStore.load(box.defaults)
        #expect(back.tiles == list.tiles)
        #expect(back.tiles[0].effectiveSize == .large && back.tiles[0].wide)
        #expect(back.tiles[3].effectiveSize == .mini && !back.tiles[3].wide)
        #expect(back.tiles[4].collapsed == true)
        #expect(back.tiles[5].effectiveSize == .tallCard && back.tiles[5].days == 30)
        #expect(back.tiles[2].subtitle(botName: nil) == "2 steps")
        #expect(back.tiles[3].subtitle(botName: nil) == "example.com")
    }

    @Test func routesAndMissingRulesForNewKinds() {
        let world = QuickTileWorld(
            bots: ["otto": "Otto"],
            jobs: ["otto|brief"],
            pages: ["tasks": "Tasks"],
            pins: ["p1": "Revenue"],
            rooms: ["r1": "Design Team"],
            sessions: ["sess-1": "Sprint"],
            goals: ["g1": "Launch"],
            taskLists: ["l1": "Errands"],
            dashboardPages: ["main": "Main", "ops": "Ops"],
            boards: ["default": "Default"],
            tasksEnabled: true,
            currentGatewayId: "gw-1"
        )

        var tasksTile = QuickTile(kind: .tasks)
        tasksTile.taskView = "list:l1"
        tasksTile.taskViewName = "Errands"
        #expect(QuickTileRoute.make(tasksTile, world: world) == .tasksView(key: "list:l1"))

        tasksTile.taskView = "list:missing"
        #expect(QuickTileRules.missing(tasksTile, world: world) == "“Errands” isn’t on this gateway.")

        var goalTile = QuickTile(kind: .goal, name: "Launch")
        goalTile.goalId = "g1"
        goalTile.goalName = "Launch"
        #expect(QuickTileRoute.make(goalTile, world: world) == .goal(id: "g1"))

        var roomTile = QuickTile(kind: .groupChat, name: "Design Team")
        roomTile.roomKey = "r1"
        #expect(QuickTileRoute.make(roomTile, world: world) == .groupChat(key: "r1"))

        var cmdTile = QuickTile(kind: .slashCommand, name: "/usage")
        cmdTile.bot = "otto"
        cmdTile.command = "/usage"
        #expect(QuickTileRoute.make(cmdTile, world: world) == .slashCommand(profile: "otto", command: "/usage"))

        var linkTile = QuickTile(kind: .link, name: "Example")
        linkTile.url = "example.com/path"
        #expect(QuickTileRoute.make(linkTile, world: world) == .link(URL(string: "https://example.com/path")!))

        var folderTile = QuickTile(kind: .filesFolder, name: "Site")
        folderTile.folderPath = "/Users/me/site"
        #expect(QuickTileRoute.make(folderTile, world: world) == .filesFolder(profile: nil, path: "/Users/me/site"))

        var dashPage = QuickTile(kind: .dashboardPage, name: "Ops")
        dashPage.dashboardPageId = "ops"
        #expect(QuickTileRoute.make(dashPage, world: world) == .dashboardPage(id: "ops"))

        var bgRoutine = QuickTile(kind: .routine, name: "Daily")
        bgRoutine.steps = [QuickRoutineStep(kind: .runJob, job: "otto|brief", jobName: "Brief")]
        #expect(QuickTileRoute.make(bgRoutine, world: world).staysOnPage)

        bgRoutine.steps?.append(QuickRoutineStep(kind: .openPage, page: "tasks", pageName: "Tasks"))
        #expect(!QuickTileRoute.make(bgRoutine, world: world).staysOnPage)

        // Gateway scope filtering
        var otherGw = QuickTile(kind: .memo, name: "Memo")
        otherGw.bot = "otto"
        otherGw.gatewayId = "gw-2"
        #expect(QuickTileRules.isOtherGateway(otherGw, world: world))
        otherGw.gatewayId = "gw-1"
        #expect(!QuickTileRules.isOtherGateway(otherGw, world: world))
    }

    @Test func sizesRespectKindCapabilities() {
        var list = QuickTileList(tiles: [
            QuickTile(id: "action", kind: .memo),
            QuickTile(id: "widget", kind: .tasks),
            QuickTile(id: "pic", kind: .dashboardTile),
        ], seeded: true)

        list.setSize("action", .mini)
        #expect(list.tiles[0].effectiveSize == .mini)
        list.setSize("action", .large)   // actions cannot be 2×2
        #expect(list.tiles[0].effectiveSize == .mini)

        list.setSize("widget", .mini)    // widgets cannot be mini
        #expect(list.tiles[1].effectiveSize == .small)
        list.setSize("widget", .large)
        #expect(list.tiles[1].effectiveSize == .large && list.tiles[1].wide)
        list.setShort("widget", true)    // widgets are never Short
        #expect(!list.tiles[1].short)

        list.setSize("pic", .tallCard)
        #expect(list.tiles[2].effectiveSize == .tallCard && !list.tiles[2].wide)
    }

    @Test func pagesSectionsAndDuplicateWorkCleanly() {
        var list = QuickTileList(tiles: [
            QuickTile(id: "sec1", kind: .section, name: "Morning"),
            QuickTile(id: "a", kind: .search, name: "Search"),
            QuickTile(id: "b", kind: .addTask, name: "Task"),
            QuickTile(id: "sec2", kind: .section, name: "Later"),
            QuickTile(id: "c", kind: .needsYou, name: "Needs You"),
        ], seeded: true)

        #expect(list.sectionItemCount("sec1") == 2)
        #expect(list.visibleTiles().map(\.id) == ["sec1", "a", "b", "sec2", "c"])
        list.toggleSection("sec1")
        #expect(list.visibleTiles().map(\.id) == ["sec1", "sec2", "c"])
        #expect(list.visibleTiles(includeCollapsed: true).count == 5)

        let copy = list.duplicate("a")
        #expect(copy != nil && copy?.name == "Search Copy")

        let work = list.addPage(name: "Work", symbol: "briefcase.fill")
        #expect(list.hasMultiplePages && list.allPages.map(\.name) == ["Home", "Work"])
        list.moveTile("c", toPage: work.id)
        #expect(list.tiles(on: work.id).map(\.id) == ["c"])
        #expect(!list.tiles(on: FavoritePage.mainId).contains { $0.id == "c" })

        list.renamePage(work.id, name: "Deep Work")
        #expect(list.allPages.last?.name == "Deep Work")

        list.deletePage(work.id, deleteTiles: false)
        #expect(!list.hasMultiplePages)
        #expect(list.tiles(on: FavoritePage.mainId).contains { $0.id == "c" })
    }

    @Test func presetsProduceValidTiles() {
        for preset in FavoritePreset.allCases {
            let tiles = preset.tiles(bot: (profile: "otto", name: "Otto"), goal: (id: "g1", title: "Ship"))
            #expect(!tiles.isEmpty, "preset \(preset.rawValue) has tiles")
        }
    }

    @Test func favoritesV2LiveCardsRoundTripAndRoute() {
        let box = IntentsDefaults()
        var list = QuickTileList()

        let approvals = QuickTile(id: "t-app", kind: .approvals, name: "Approvals", size: .wide)
        let activeRuns = QuickTile(id: "t-act", kind: .activeRuns, name: "Active Now", size: .wide)
        var inlineAsk = QuickTile(id: "t-ask", kind: .inlineAsk, name: "Ask Otto", size: .wide)
        inlineAsk.bot = "otto"
        inlineAsk.botName = "Otto"
        var peek = QuickTile(id: "t-peek", kind: .livePeek, name: "Browser & Screen", size: .wide)
        peek.bot = "otto"
        peek.botName = "Otto"

        list.add(approvals)
        list.add(activeRuns)
        list.add(inlineAsk)
        list.add(peek)

        #expect(QuickTileStore.save(list, box.defaults))
        let back = QuickTileStore.load(box.defaults)
        #expect(back.tiles == list.tiles)
        #expect(QuickTileKind.approvals.isLiveCard && QuickTileKind.activeRuns.isLiveCard)
        #expect(QuickTileKind.inlineAsk.isLiveCard && QuickTileKind.inlineAsk.needsBot)
        #expect(QuickTileKind.livePeek.isLiveCard && !QuickTileKind.livePeek.needsBot)

        let world = QuickTileWorld(bots: ["otto": "Otto"], currentGatewayId: "gw-1")
        #expect(QuickTileRoute.make(approvals, world: world) == .approvals)
        #expect(QuickTileRoute.make(activeRuns, world: world) == .activeRuns)
        #expect(QuickTileRoute.make(inlineAsk, world: world) == .inlineAsk(profile: "otto"))
        #expect(QuickTileRoute.make(peek, world: world) == .livePeek(profile: "otto"))
    }

    @Test @MainActor func proactivityLiveCardRoundTripRoutesLayoutAndPriority() throws {
        let box = IntentsDefaults()
        var list = QuickTileList()

        let defaultPro = QuickTile(id: "t-pro-default", kind: .proactivity, size: .wide)
        var scopedPro = QuickTile(id: "t-pro-otto", kind: .proactivity, name: "Otto Proactivity", size: .large)
        scopedPro.bot = "otto"
        scopedPro.botName = "Otto"

        list.add(defaultPro)
        list.add(scopedPro)

        #expect(QuickTileStore.save(list, box.defaults))
        let back = QuickTileStore.load(box.defaults)
        #expect(back.tiles == list.tiles)
        #expect(QuickTileKind.proactivity.isLiveCard && QuickTileKind.proactivity.isWidget)
        #expect(!QuickTileKind.proactivity.needsBot)
        #expect(!QuickTileKind.proactivity.supportsMini && !QuickTileKind.proactivity.supportsShort)
        #expect(defaultPro.name == "Proactivity")
        #expect(defaultPro.symbol == ProactivityBeta.symbol)
        #expect(defaultPro.subtitle(botName: nil) == "check-ins")
        #expect(scopedPro.subtitle(botName: "Otto") == "Otto")

        let world = QuickTileWorld(bots: ["otto": "Otto"], currentGatewayId: "gw-1")
        #expect(QuickTileRoute.make(defaultPro, world: world) == .proactivity(profile: nil))
        #expect(QuickTileRoute.make(scopedPro, world: world) == .proactivity(profile: "otto"))
        #expect(!QuickTileRules.isOtherGateway(defaultPro, world: world))
        #expect(!QuickTileRules.isOtherGateway(scopedPro, world: world))

        var missingBotPro = QuickTile(id: "t-pro-ivy", kind: .proactivity, size: .wide)
        missingBotPro.bot = "ivy"
        missingBotPro.botName = "Ivy"
        #expect(QuickTileRules.missing(missingBotPro, world: world) == "Ivy isn’t on this gateway.")
        #expect(QuickTileRules.isOtherGateway(missingBotPro, world: world))

        // Uses list Wide height (224pt) and clean per-size row limits.
        #expect(QuickTileLayout.usesListWideHeight(defaultPro))
        #expect(!QuickTileLayout.usesCompactWideHeight(defaultPro))
        #expect(FavoriteProactivityCard.visibleLimit(for: 6, size: .small) == 1)
        #expect(FavoriteProactivityCard.visibleLimit(for: 6, size: .wide) == 3)
        #expect(FavoriteProactivityCard.visibleLimit(for: 6, size: .large) == 5)
        #expect(FavoriteProactivityCard.visibleLimit(for: 6, size: .tallCard) == 5)

        // Prioritizes offered tasks -> waiting finds -> open loops.
        let status = try ProactivityBeta.Status.parse(Data(#"{"enabled": true}"#.utf8))
        let overview = ProactivityBeta.Overview(
            status: status,
            pendingTasks: [.init(id: "pt-1234567890", title: "Task 1", pitch: "Pitch", actionPrompt: "Do it", icon: "draft", category: "draft")],
            waitingFinds: [.init(id: "f1", title: "Find 1", summary: "Sum", why: nil, category: "followup", tier: 2, deliveredTo: "page", saidAt: nil, hasDraft: false, createdAt: nil)],
            openLoops: [.init(id: "l1", kind: "commitment", title: "Loop 1", detail: nil, owner: "user", counterparty: nil, priority: 1, dueAt: nil, updatedAt: nil)],
            latestCheckIn: nil
        )
        let ordered = FavoriteProactivityCard.entries(from: overview)
        #expect(ordered.map(\.id) == ["task:pt-1234567890", "find:f1", "loop:l1"])
    }

    /// [proactivity-080] One row layout, a named action, the header's color, the usage metric and Check In Now's words.
    @Test @MainActor func proactivityLiveCardOneRowLayoutMetricAndHeader() throws {
        typealias Card = FavoriteProactivityCard
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let task = ProactiveDeckCards.Task(id: "pt-1234567890", title: "Draft the review agenda", pitch: "Three items are open.",
                                           actionPrompt: "Draft it.", icon: "draft", category: "prepared_draft",
                                           source: "Calendar · Thu 10:00")
        #expect(Card.look(.task(task), now: now) == Card.RowLook(symbol: "doc.text", tone: .waiting, title: "Draft the review agenda",
                                                                 detail: "Calendar · Thu 10:00", action: .start))
        var noSource = task
        noSource.source = nil
        #expect(Card.look(.task(noSource), now: now).detail == "Three items are open.")

        func find(tier: Int, deliveredTo: String?, saidAt: Date?, hasDraft: Bool, why: String? = nil) -> ProactivityBeta.Find {
            .init(id: "f1", title: "Renewal due Friday", summary: "Check the new terms.", why: why, category: "deadline", tier: tier,
                  deliveredTo: deliveredTo, saidAt: saidAt, hasDraft: hasDraft, createdAt: nil)
        }
        let quiet = Card.look(.find(find(tier: 1, deliveredTo: "page", saidAt: nil, hasDraft: false, why: "Due in 2 days")), now: now)
        #expect(quiet.action == .done && quiet.detail == "Due in 2 days" && quiet.tone == .info)
        let said = Card.look(.find(find(tier: 1, deliveredTo: "chat", saidAt: now, hasDraft: false)), now: now)
        #expect(said.action == .helpful && said.detail == "Sent to chat")
        let urgent = Card.look(.find(find(tier: 2, deliveredTo: "page", saidAt: nil, hasDraft: false)), now: now)
        #expect(urgent.tone == .waiting && urgent.detail == "Time-sensitive")
        #expect(Card.look(.find(find(tier: 1, deliveredTo: "page", saidAt: nil, hasDraft: true)), now: now).action == .open)
        #expect([Card.RowAction.start, .done, .helpful, .open].map(\.title) == ["Start", "Done", "Helpful", "Open"])

        let overdue = ProactivityBeta.OpenLoop(id: "l1", kind: "commitment", title: "Send the revised plan", detail: nil, owner: "user",
                                               counterparty: nil, priority: 1, dueAt: now.addingTimeInterval(-3600), updatedAt: nil)
        #expect(Card.look(.loop(overdue), zone: TimeZone(identifier: "UTC")!, now: now)
                == Card.RowLook(symbol: "exclamationmark.circle", tone: .overdue, title: "Send the revised plan", detail: "Overdue", action: .done))
        let waitingOn = ProactivityBeta.OpenLoop(id: "l2", kind: "waiting_on", title: "Hardware estimate", detail: nil, owner: "user",
                                                 counterparty: "Example Co", priority: 2, dueAt: nil, updatedAt: nil)
        #expect(Card.look(.loop(waitingOn), now: now).detail == "Waiting on Example Co")
        #expect(Card.look(.loop(waitingOn), now: now).tone == .quiet)

        // Orange only while something waits on you.
        #expect(Card.headerTone(enabled: true, checking: false, waiting: 0) == .muted)
        #expect(Card.headerTone(enabled: true, checking: false, waiting: 2) == .waiting)
        #expect(Card.headerTone(enabled: true, checking: true, waiting: 2) == .busy)
        #expect(Card.headerTone(enabled: false, checking: false, waiting: 3) == .muted)

        // "Nudges Today" counts against Extra Nudges a Day, from today's keys when the plugin sends them.
        let today = try JSONValue.parse(Data(#"""
        {"status": {"enabled": true, "inbox": {"goes_to": "chat", "to_chat": true},
          "budgets": {"messages_used_today": 1, "messages_limit_today": 2, "messages_used_24h": 0, "messages_limit_24h": 1}}}
        """#.utf8))
        let todayStatus = ProactivityBeta.Overview.decode(today).status
        let metric = Card.usageMetric(todayStatus)
        #expect(metric.label == "Nudges Today" && metric.value == "1 of 2")
        // An older plugin: the rolling keys.
        let older = try JSONValue.parse(Data(#"{"enabled": true, "budgets": {"messages_used_24h": 1, "messages_limit_24h": 3}}"#.utf8))
        let olderMetric = Card.usageMetric(ProactivityBeta.Status.decode(older))
        #expect(olderMetric.label == "Nudges Today" && olderMetric.value == "1 of 3")
        // Finds that stay off the chat count as suggestions.
        let page = try ProactivityBeta.Status.parse(Data(#"""
        {"enabled": true, "inbox": {"goes_to": "page", "to_chat": false},
         "budgets": {"offers_used_24h": 2, "offers_limit_24h": 6, "messages_used_today": 0, "messages_limit_today": 1}}
        """#.utf8))
        let pageMetric = Card.usageMetric(page)
        #expect(pageMetric.label == "Suggestions Today" && pageMetric.value == "2 of 6")

        // The same words as the Settings page (one name per thing).
        #expect(metric.label == ProactivityBeta.usageTodayLabel(todayStatus) && pageMetric.label == ProactivityBeta.suggestionsTodayLabel)
    }

    @Test @MainActor func proactivityLiveCardRendersAllSizesAndStates() throws {
        let model = FavoritesLiveModel()
        model.debugOnlineOverride = true

        let recentISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))
        let activeJSON = """
        {
          "status": {
            "version": "0.6.0-beta.7",
            "beta": true,
            "enabled": true,
            "autonomy_mode": "prep",
            "quiet_hours_active": false,
            "timezone": "UTC",
            "budgets": {"messages_used_24h": 1, "messages_limit_24h": 3},
            "counts": {"pending_offers": 1, "waiting_offers": 1, "pending_tasks": 2, "open_loops": 2},
            "last_check": {"at": "\(recentISO)"},
            "inbox": {"goes_to": "chat", "to_chat": true},
            "brief_job": "on",
            "next_checkin": {"at": "2026-12-04T08:00:00+00:00", "slot": "morning"},
            "settings": {"enabled": true, "morning_checkin": true, "checkin_time": "08:00", "quiet_start": "22:00", "quiet_end": "08:00"}
          },
          "deck_tasks": [
            {
              "card_id": "pt-1a2b3c4d5e",
              "title": "Draft agenda for design review",
              "pitch": "Summarize open decisions from yesterday's thread.",
              "action_prompt": "Draft the agenda.",
              "icon": "draft",
              "category": "prepared_draft",
              "source": "Calendar · Thu 10:00",
              "status": "pending"
            },
            {
              "card_id": "pt-2b3c4d5e6f",
              "title": "Compare vendor shipping quotes",
              "pitch": "Three replies arrived since Monday.",
              "action_prompt": "Build a quick comparison table.",
              "icon": "compare",
              "category": "research",
              "source": "Mail · 3 replies",
              "status": "pending"
            }
          ],
          "pending_offers": [
            {
              "id": "off-1",
              "title": "Contract renewal due Friday",
              "summary": "Review updated terms before auto-renewal.",
              "why": "Deadline in 2 days",
              "category": "deadline",
              "tier": 2,
              "delivered_to": "page"
            }
          ],
          "loops": [
            {
              "id": "loop-1",
              "kind": "commitment",
              "title": "Send revised specs to team",
              "owner": "user",
              "status": "open",
              "priority": 1,
              "due_at": "2026-12-01T17:00:00Z"
            },
            {
              "id": "loop-2",
              "kind": "waiting_on",
              "title": "Hardware estimate",
              "counterparty": "Acme Co",
              "owner": "user",
              "status": "open",
              "priority": 2
            }
          ]
        }
        """
        let activeOverview = try ProactivityBeta.Overview.parse(Data(activeJSON.utf8))

        let caughtUpJSON = """
        {
          "status": {
            "version": "0.6.0-beta.7",
            "enabled": true,
            "autonomy_mode": "prep",
            "quiet_hours_active": false,
            "timezone": "UTC",
            "budgets": {"messages_used_24h": 1, "messages_limit_24h": 3},
            "counts": {"waiting_offers": 0, "pending_tasks": 0, "open_loops": 0},
            "last_check": {"at": "\(recentISO)"},
            "inbox": {"goes_to": "chat", "to_chat": true},
            "brief_job": "on",
            "next_checkin": {"at": "2026-12-04T08:00:00+00:00", "slot": "morning"},
            "settings": {"enabled": true, "morning_checkin": true, "checkin_time": "08:00"}
          },
          "deck_tasks": [], "pending_offers": [], "loops": []
        }
        """
        let caughtUpOverview = try ProactivityBeta.Overview.parse(Data(caughtUpJSON.utf8))

        let quietJSON = """
        {
          "status": {
            "version": "0.6.0-beta.7",
            "enabled": true,
            "autonomy_mode": "prep",
            "quiet_hours_active": true,
            "timezone": "UTC",
            "budgets": {"messages_used_24h": 2, "messages_limit_24h": 3},
            "counts": {"waiting_offers": 0, "pending_tasks": 0, "open_loops": 1},
            "inbox": {"goes_to": "chat", "to_chat": true},
            "brief_job": "on",
            "next_checkin": {"at": "2026-12-04T08:00:00+00:00", "slot": "morning"},
            "settings": {"enabled": true, "morning_checkin": true, "checkin_time": "08:00", "quiet_start": "22:00", "quiet_end": "08:00"}
          },
          "deck_tasks": [], "pending_offers": [],
          "loops": [{"id": "loop-q", "kind": "followup", "title": "Confirm flight itinerary", "owner": "user", "status": "open", "priority": 2}]
        }
        """
        let quietOverview = try ProactivityBeta.Overview.parse(Data(quietJSON.utf8))

        let offOverview = try ProactivityBeta.Overview.parse(Data(#"{"status": {"enabled": false, "version": "0.6.0-beta.7"}}"#.utf8))

        model.setProactivityPhaseForPreview(.ready(activeOverview), for: "default")
        model.setProactivityPhaseForPreview(.ready(activeOverview), for: "otto")
        model.setProactivityPhaseForPreview(.ready(caughtUpOverview), for: "ivy")
        model.setProactivityPhaseForPreview(.ready(quietOverview), for: "wren")
        model.setProactivityPhaseForPreview(.ready(offOverview), for: "herald")
        model.setProactivityPhaseForPreview(.notInstalled, for: "juno")

        func makeTile(_ id: String, name: String, bot: String?, size: QuickTileSize) -> QuickTile {
            var t = QuickTile(id: id, kind: .proactivity, name: name, size: size)
            t.bot = bot
            t.botName = bot.map { $0.capitalized }
            return t
        }

        func cardView(_ tile: QuickTile) -> some View {
            FavoriteProactivityCard(
                tile: tile, model: model, size: tile.effectiveSize, dimmed: false,
                onOpenProactivity: { _ in }, onOpenSettings: { _ in }, onStartTask: { _, _ in },
                onCheckIn: { _ in }, onTurnOn: { _ in }
            )
            .background(RoundedRectangle(cornerRadius: QuickTileCell.radius, style: .continuous).fill(Color(uiColor: HQPalette.card)))
            .clipShape(RoundedRectangle(cornerRadius: QuickTileCell.radius, style: .continuous))
        }

        func render<V: View>(_ content: V, size: CGSize, style: UIUserInterfaceStyle) -> UIImage {
            let host = UIHostingController(rootView: HQScaledRoot(content))
            host.overrideUserInterfaceStyle = style
            host.view.frame = CGRect(origin: .zero, size: size)
            host.view.backgroundColor = HQPalette.paneGroupedPage
            let win = UIWindow(frame: CGRect(origin: .zero, size: size))
            win.overrideUserInterfaceStyle = style
            win.rootViewController = host
            win.makeKeyAndVisible()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
        }

        let wideTile = makeTile("p-wide", name: "Proactivity", bot: "otto", size: .wide)
        let smallActiveTile = makeTile("p-small-a", name: "Proactivity", bot: "otto", size: .small)
        let smallClearTile = makeTile("p-small-c", name: "Proactivity", bot: "ivy", size: .small)
        let largeTile = makeTile("p-large", name: "Proactivity", bot: "otto", size: .large)

        let metrics = QuickTileLayout.Metrics(
            width: 361, gap: 12, stacked: false, scale: 1,
            actionTallHeight: 120, actionShortHeight: 60, miniHeight: 74, sectionHeight: 34, dashboardNameHeight: 20
        )
        let showcaseTiles = [wideTile, smallActiveTile, smallClearTile, largeTile]
        let layout = QuickTileLayout.compute(showcaseTiles, metrics: metrics)

        let showcaseView = ZStack(alignment: .topLeading) {
            Color(uiColor: HQPalette.paneGroupedPage)
            VStack(alignment: .leading, spacing: 14) {
                Text("Favorites")
                    .font(Font.hq(.title2).weight(.bold))
                    .foregroundStyle(Color.hqLabel)
                    .padding(.top, 16)
                ZStack(alignment: .topLeading) {
                    ForEach(layout.placements, id: \.index) { p in
                        cardView(showcaseTiles[p.index])
                            .frame(width: p.frame.width, height: p.frame.height)
                            .offset(x: p.frame.minX, y: p.frame.minY)
                    }
                }
                .frame(width: 361, height: layout.totalHeight, alignment: .topLeading)
            }
            .padding(.horizontal, 16)
        }
        let showcaseSize = CGSize(width: 393, height: layout.totalHeight + 86)

        let lightImg = render(showcaseView, size: showcaseSize, style: .light)
        let darkImg = render(showcaseView, size: showcaseSize, style: .dark)
        #expect(lightImg.size.width == 393 && darkImg.size.width == 393)

        // Also render secondary states (All Caught Up, Quiet Hours, Off, Not Installed) + Gallery card.
        let stateTiles = [
            makeTile("s-clear", name: "Proactivity", bot: "ivy", size: .wide),
            makeTile("s-quiet", name: "Proactivity", bot: "wren", size: .wide),
            makeTile("s-off", name: "Proactivity", bot: "herald", size: .wide),
            makeTile("s-missing", name: "Proactivity", bot: "juno", size: .wide),
        ]
        let stateLayout = QuickTileLayout.compute(stateTiles, metrics: metrics)
        let statesView = ZStack(alignment: .topLeading) {
            Color(uiColor: HQPalette.paneGroupedPage)
            VStack(alignment: .leading, spacing: 14) {
                Text("Proactivity States")
                    .font(Font.hq(.title2).weight(.bold))
                    .foregroundStyle(Color.hqLabel)
                    .padding(.top, 16)
                ZStack(alignment: .topLeading) {
                    ForEach(stateLayout.placements, id: \.index) { p in
                        cardView(stateTiles[p.index])
                            .frame(width: p.frame.width, height: p.frame.height)
                            .offset(x: p.frame.minX, y: p.frame.minY)
                    }
                }
                .frame(width: 361, height: stateLayout.totalHeight, alignment: .topLeading)
            }
            .padding(.horizontal, 16)
        }
        let statesSize = CGSize(width: 393, height: stateLayout.totalHeight + 86)
        let statesDark = render(statesView, size: statesSize, style: .dark)
        #expect(statesDark.size.width == 393)

        if let outDir = ProcessInfo.processInfo.environment["HQN_RENDER_PROACTIVITY_SHOTS"], !outDir.isEmpty {
            let dir = URL(fileURLWithPath: outDir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try lightImg.pngData()?.write(to: dir.appendingPathComponent("proactivity-showcase-light.png"))
            try darkImg.pngData()?.write(to: dir.appendingPathComponent("proactivity-showcase-dark.png"))
            try statesDark.pngData()?.write(to: dir.appendingPathComponent("proactivity-states-dark.png"))

            // Render actual Add to Favorites gallery sheet too!
            let galleryNav = FavoriteGallerySheet.make(
                liveModel: model,
                pageId: FavoritePage.mainId,
                choices: { [] },
                tiles: [],
                source: nil,
                onAddTile: { _ in },
                onApplyPreset: { _, _ in },
                onCreateCustomTile: {}
            )
            let gSize = CGSize(width: 393, height: 740)
            galleryNav.overrideUserInterfaceStyle = .dark
            galleryNav.view.frame = CGRect(origin: .zero, size: gSize)
            let gWin = UIWindow(frame: CGRect(origin: .zero, size: gSize))
            gWin.overrideUserInterfaceStyle = .dark
            gWin.rootViewController = galleryNav
            gWin.makeKeyAndVisible()
            galleryNav.view.setNeedsLayout()
            galleryNav.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 3
            let gImg = UIGraphicsImageRenderer(size: gSize, format: fmt).image { _ in
                galleryNav.view.drawHierarchy(in: galleryNav.view.bounds, afterScreenUpdates: true)
            }
            try gImg.pngData()?.write(to: dir.appendingPathComponent("proactivity-gallery-dark.png"))

            // Render Set Up sheet for Proactivity too!
            let draft = QuickActionDraft(tile: wideTile, isNew: true, liveModel: model)
            let setupHost = QuickActionSetupHost(draft: draft) { _ in }
            let setupNav = ChatSheet.wrap(setupHost, title: "Set Up", detents: [.large()])
            let sSize = CGSize(width: 393, height: 680)
            setupNav.overrideUserInterfaceStyle = .dark
            setupNav.view.frame = CGRect(origin: .zero, size: sSize)
            let sWin = UIWindow(frame: CGRect(origin: .zero, size: sSize))
            sWin.overrideUserInterfaceStyle = .dark
            sWin.rootViewController = setupNav
            sWin.makeKeyAndVisible()
            setupNav.view.setNeedsLayout()
            setupNav.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let sImg = UIGraphicsImageRenderer(size: sSize, format: fmt).image { _ in
                setupNav.view.drawHierarchy(in: setupNav.view.bounds, afterScreenUpdates: true)
            }
            try sImg.pngData()?.write(to: dir.appendingPathComponent("proactivity-setup-dark.png"))
        }
    }
}

@Suite struct FavoritesBentoLayoutTests {
    private func metrics(width: CGFloat, stacked: Bool = false) -> QuickTileLayout.Metrics {
        QuickTileLayout.Metrics(
            width: width, gap: 12, stacked: stacked, scale: 1,
            actionTallHeight: 120, actionShortHeight: 60, miniHeight: 74, sectionHeight: 34, dashboardNameHeight: 20
        )
    }

    @Test func compactWideHeightEliminatesEmptyHoleOnHorizontalLiveCards() {
        var bot = QuickTile(id: "b", kind: .botCard, name: "Otto", size: .wide)
        bot.bot = "otto"
        var goal = QuickTile(id: "g", kind: .goal, name: "Launch", size: .wide)
        goal.goalId = "g1"
        var singleJob = QuickTile(id: "j1", kind: .jobCard, name: "Brief", size: .wide)
        singleJob.job = "otto|brief"
        let upcomingJobs = QuickTile(id: "j2", kind: .jobCard, name: "Upcoming", size: .wide)
        let today = QuickTile(id: "t", kind: .tasks, name: "Today", size: .wide)
        let inlineAsk = QuickTile(id: "ask", kind: .inlineAsk, name: "Ask Otto", size: .wide)
        let peek = QuickTile(id: "pk", kind: .livePeek, name: "Browser", size: .wide)
        let gwSmall = QuickTile(id: "gw", kind: .gatewayStatus, name: "Gateway", size: .small)

        #expect(QuickTileLayout.usesCompactWideHeight(bot))
        #expect(QuickTileLayout.usesCompactWideHeight(goal))
        #expect(QuickTileLayout.usesCompactWideHeight(singleJob))
        #expect(QuickTileLayout.usesCompactWideHeight(inlineAsk))
        #expect(QuickTileLayout.usesCompactWideHeight(peek))
        #expect(!QuickTileLayout.usesCompactWideHeight(upcomingJobs))
        #expect(!QuickTileLayout.usesCompactWideHeight(today))
        #expect(!QuickTileLayout.usesCompactWideHeight(gwSmall))

        let layout = QuickTileLayout.compute([bot, today, inlineAsk, gwSmall], metrics: metrics(width: 370))
        let hBot = layout.placements[0].frame.height
        let hToday = layout.placements[1].frame.height
        let hAsk = layout.placements[2].frame.height
        let hGw = layout.placements[3].frame.height
        #expect(hBot == 134, "compact Wide cards sit tightly at 134pt instead of 179pt square")
        #expect(hAsk == 108, "tight single-control Wide cards (Inline Ask / Live Peek) sit at 108pt with zero dead space")
        #expect(QuickTileLayout.usesListWideHeight(today) && QuickTileLayout.usesListWideHeight(upcomingJobs))
        #expect(!QuickTileLayout.usesListWideHeight(singleJob) && !QuickTileLayout.usesListWideHeight(bot))
        #expect(hToday == 224, "multi-row Wide list cards get 224pt so 2-line rows + footer never overflow")
        #expect(hGw > hBot + 30 && hGw < hToday, "Small 1x1 square widgets stay square")
    }

    @Test @MainActor func tasksCardPacksRowsToFitHeightBudgetWithoutOverflowOrVoid() {
        // 1-line tasks pack 5 rows + "+N more" inside a Wide 224pt card (no empty bottom void).
        #expect(FavoriteTasksCard.visibleRowCount(hasNotes: Array(repeating: false, count: 10), total: 22, size: .wide) == 5)
        // 2-line tasks with overflow pack 3 rows + "+N more" so the footer stays cleanly inside the card.
        #expect(FavoriteTasksCard.visibleRowCount(hasNotes: Array(repeating: true, count: 10), total: 17, size: .wide) == 3)
        // Exactly 4 two-line tasks fit all 4 rows cleanly when no "+N more" footer is needed.
        #expect(FavoriteTasksCard.visibleRowCount(hasNotes: Array(repeating: true, count: 4), total: 4, size: .wide) == 4)
        // Mixed 1-line and 2-line rows adapt dynamically.
        #expect(FavoriteTasksCard.visibleRowCount(hasNotes: [false, true, false, true, true], total: 12, size: .wide) == 4)
        // Small cards stay compact at 2 rows beneath the headline count.
        #expect(FavoriteTasksCard.visibleRowCount(hasNotes: Array(repeating: true, count: 6), total: 6, size: .small) == 2)
        // Large 2-row cards expand to 7 two-line or 10 one-line rows.
        #expect(FavoriteTasksCard.visibleRowCount(hasNotes: Array(repeating: true, count: 12), total: 17, size: .large) == 7)
        #expect(FavoriteTasksCard.visibleRowCount(hasNotes: Array(repeating: false, count: 15), total: 22, size: .large) == 10)
    }

    @Test func responsiveColumnCountsScaleAcrossDevices() {
        #expect(QuickTileLayout.columns(width: 370, gap: 12, stacked: true) == 1)
        #expect(QuickTileLayout.columns(width: 370, gap: 12, stacked: false) == 2)
        #expect(QuickTileLayout.columns(width: 720, gap: 12, stacked: false) == 3)
        #expect(QuickTileLayout.columns(width: 960, gap: 12, stacked: false) == 4)
        #expect(QuickTileLayout.columns(width: 1200, gap: 12, stacked: false) == 5)
    }

    @Test func miniStripPacksFourAcrossOnPhone() {
        let tiles = (0..<4).map { QuickTile(id: "m\($0)", kind: .memo, size: .mini) }
        let layout = QuickTileLayout.compute(tiles, metrics: metrics(width: 370))
        #expect(layout.placements.count == 4)
        #expect(Set(layout.placements.map { $0.frame.minY }).count == 1, "all 4 sit on one strip row")
        #expect(layout.placements[0].frame.height == 74)
    }

    @Test func tallCardPacksTwoSmallTilesBesideIt() {
        let tiles = [
            QuickTile(id: "tall", kind: .tasks, size: .tallCard),
            QuickTile(id: "s1", kind: .gatewayStatus, size: .small),
            QuickTile(id: "s2", kind: .usage, size: .small),
        ]
        let layout = QuickTileLayout.compute(tiles, metrics: metrics(width: 370))
        let fTall = layout.placements[0].frame
        let f1 = layout.placements[1].frame
        let f2 = layout.placements[2].frame
        #expect(fTall.minX == 0 && f1.minX > fTall.maxX && f2.minX > fTall.maxX)
        #expect(f1.minY == fTall.minY)
        #expect(f2.minY > f1.maxY && abs(f2.maxY - fTall.maxY) < 2)
    }

    @Test func standardShortTileRowPreservesExactOrderAndShortHeight() {
        var memo = QuickTile(id: "m", kind: .memo, wide: true)
        var talk = QuickTile(id: "t", kind: .talk)
        talk.short = true
        let chat = QuickTile(id: "c", kind: .newChat, wide: true)
        let search = QuickTile(id: "s", kind: .search)
        memo.wide = true
        let layout = QuickTileLayout.compute([memo, talk, chat, search], metrics: metrics(width: 370))
        // talk sits alone before chat (Wide) and keeps its Short height (60), never stretched by search below it.
        #expect(layout.placements[1].frame.height == 60)
        #expect(layout.placements[1].frame.minY < layout.placements[2].frame.minY)
        #expect(layout.placements[2].frame.minY < layout.placements[3].frame.minY)
    }

    @Test func shortTileSharingRowWithTallNeighborKeepsShortHeight() {
        let memo = QuickTile(id: "m", kind: .memo)
        var talk = QuickTile(id: "t", kind: .talk)
        talk.short = true
        let layout = QuickTileLayout.compute([memo, talk], metrics: metrics(width: 370))
        #expect(layout.placements[0].frame.minY == layout.placements[1].frame.minY)
        #expect(layout.placements[0].frame.height == 120)
        #expect(layout.placements[1].frame.height == 60)
    }
}

@MainActor @Suite struct FavoritesViewControllerTests {
    @Test func sidebarGridInstallsRefreshForCurrentPlatform() throws {
        func descendants(_ view: UIView) -> [UIView] {
            view.subviews + view.subviews.flatMap { descendants($0) }
        }

        let page = QuickActionsViewController(inSheet: false)
        page.loadViewIfNeeded()
        let grid = try #require(descendants(page.view).first { $0.accessibilityIdentifier == "quick-actions.grid" } as? UICollectionView)
        let refresh = try #require(grid.hqKeyRefresh)
        #expect(refresh.allControlEvents.contains(.valueChanged))
        #if targetEnvironment(macCatalyst)
        #expect(grid.refreshControl == nil)
        #expect(refresh.superview == nil)
        #else
        #expect(grid.refreshControl === refresh)
        #endif
    }
}

@MainActor @Suite struct FavoritesSyncTests {
    @Test func firstContactReplacesUneditedStarterAndRebaseMergesThreeWay() {
        let box = IntentsDefaults()
        let sync = FavoritesSync(defaults: box.defaults)

        // Unedited starter locally
        let starter = QuickTileList(tiles: QuickTileStore.starter(bot: "otto", name: "Otto"), seeded: true)
        QuickTileStore.save(starter, box.defaults, notifySync: false)

        // Remote has custom tiles + a Work page
        let remoteBox = IntentsDefaults()
        var remoteList = QuickTileList()
        let work = remoteList.addPage(name: "Work")
        var t1 = QuickTile(id: "custom-1", kind: .needsYou, name: "Needs You", wide: true)
        t1.pageId = work.id
        remoteList.add(t1)
        QuickTileStore.save(remoteList, remoteBox.defaults, notifySync: false)
        let remoteValue = FavoritesSync(defaults: remoteBox.defaults).syncValue()

        sync.adoptSynced(remoteValue, merge: .firstContact, base: nil)
        let afterFirst = QuickTileStore.load(box.defaults)
        #expect(afterFirst.tiles.map(\.id) == ["custom-1"])
        #expect(afterFirst.pages.map(\.name) == ["Home", "Work"])

        // Three-way rebase: local adds local-2, remote adds remote-2
        let baseValue = sync.syncValue()
        var localEdit = afterFirst
        localEdit.add(QuickTile(id: "local-2", kind: .usage, name: "Usage"))
        QuickTileStore.save(localEdit, box.defaults, notifySync: false)

        remoteList.add(QuickTile(id: "remote-2", kind: .gatewayStatus, name: "Status"))
        QuickTileStore.save(remoteList, remoteBox.defaults, notifySync: false)
        let nextRemote = FavoritesSync(defaults: remoteBox.defaults).syncValue()

        sync.adoptSynced(nextRemote, merge: .rebase, base: baseValue)
        let merged = QuickTileStore.load(box.defaults)
        #expect(Set(merged.tiles.map(\.id)) == Set(["custom-1", "local-2", "remote-2"]))
    }

    @Test func adoptSyncedDeduplicatesCorruptedDuplicateTileIDs() throws {
        let box = IntentsDefaults()
        let sync = FavoritesSync(defaults: box.defaults)
        let corrupted = try JSONValue.parse(Data("""
        {
          "tiles": [
            {"id":"t1","kind":"memo","name":"Memo","symbol":"mic.fill","color":"red"},
            {"id":"dup-pro","kind":"proactivity","name":"Proactivity","symbol":"sun.horizon","color":"orange","wide":true},
            {"id":"dup-pro","kind":"proactivity","name":"Proactivity","symbol":"sun.horizon","color":"orange","wide":true}
          ],
          "pages": []
        }
        """.utf8))
        sync.adoptSynced(corrupted, merge: .replace, base: nil)
        #expect(QuickTileStore.load(box.defaults).tiles.map(\.id) == ["t1", "dup-pro"])

        sync.adoptSynced(corrupted, merge: .firstContact, base: nil)
        #expect(QuickTileStore.load(box.defaults).tiles.map(\.id) == ["t1", "dup-pro"])

        sync.adoptSynced(corrupted, merge: .rebase, base: nil)
        #expect(QuickTileStore.load(box.defaults).tiles.map(\.id) == ["t1", "dup-pro"])
    }

    @Test func favoritesViewControllerLoadsCleanlyWhenStoredListHadDuplicateIDs() {
        let prior = UserDefaults.standard.data(forKey: QuickTileStore.key)
        let priorPage = UserDefaults.standard.string(forKey: QuickTileStore.currentPageKey)
        defer {
            if let prior { UserDefaults.standard.set(prior, forKey: QuickTileStore.key) }
            else { UserDefaults.standard.removeObject(forKey: QuickTileStore.key) }
            if let priorPage { UserDefaults.standard.set(priorPage, forKey: QuickTileStore.currentPageKey) }
            else { UserDefaults.standard.removeObject(forKey: QuickTileStore.currentPageKey) }
        }
        let corrupted = """
        {"version":1,"seeded":true,"tiles":[
          {"id":"t1","kind":"memo","name":"Memo","symbol":"mic.fill","color":"red"},
          {"id":"dup-pro","kind":"proactivity","name":"Proactivity","symbol":"sun.horizon","color":"orange","wide":true},
          {"id":"dup-pro","kind":"proactivity","name":"Proactivity","symbol":"sun.horizon","color":"orange","wide":true}
        ]}
        """
        UserDefaults.standard.set(Data(corrupted.utf8), forKey: QuickTileStore.key)
        UserDefaults.standard.set(FavoritePage.mainId, forKey: QuickTileStore.currentPageKey)

        let vc = QuickActionsViewController(inSheet: true)
        vc.loadViewIfNeeded()
        vc.reload()
        #expect(QuickTileStore.load().tiles.map(\.id) == ["t1", "dup-pro"])
    }
}
