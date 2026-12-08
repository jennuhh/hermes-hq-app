// Unit tests for the OpenClaw-native workspace models, parser, tree builder, snooze presets, and store.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite("OpenClaw Workspace")
struct OpenClawWorkspaceTests {
    @Test("Identifies main, subagent, cron, and zone classifications")
    func sessionClassification() {
        #expect(OpenClawWorkspaceParser.isMainSessionKey("agent:main:main"))
        #expect(OpenClawWorkspaceParser.isMainSessionKey("agent:coder:main"))
        #expect(OpenClawWorkspaceParser.isMainSessionKey("main"))
        #expect(!OpenClawWorkspaceParser.isMainSessionKey("agent:main:webchat-abc"))

        #expect(OpenClawWorkspaceParser.isSubagentKey("agent:main:subagent:run-1"))
        #expect(OpenClawWorkspaceParser.isCronKey("agent:main:cron:daily"))

        #expect(OpenClawWorkspaceParser.classifyZone(key: "agent:main:webchat-1", row: .object([:])) == .other)
        #expect(OpenClawWorkspaceParser.classifyZone(key: "agent:main:telegram:group:123", row: .object([:])) == .groups)
        #expect(OpenClawWorkspaceParser.classifyZone(
            key: "agent:main:webchat-2",
            row: .object(["worktreePath": .string("/Users/me/repo")])
        ) == .coding)
    }

    @Test("Builds parent/child tree while hiding subagents and bubbling their status")
    func subagentBubblingAndNesting() {
        let payload: JSONValue = .object([
            "sessions": .array([
                .object([
                    "key": .string("agent:main:main"),
                    "label": .string("Main"),
                    "updatedAt": .number(1000),
                ]),
                .object([
                    "key": .string("agent:main:thread-1"),
                    "derivedTitle": .string("Feature work"),
                    "parentSessionKey": .string("agent:main:main"),
                    "updatedAt": .number(900),
                ]),
                .object([
                    "key": .string("agent:main:thread-1-fork"),
                    "derivedTitle": .string("Forked branch"),
                    "parentSessionKey": .string("agent:main:thread-1"),
                    "updatedAt": .number(850),
                ]),
                .object([
                    "key": .string("agent:main:subagent:worker-1"),
                    "parentSessionKey": .string("agent:main:thread-1"),
                    "isRunning": .bool(true),
                    "childFailure": .object(["title": .string("Worker timed out")]),
                ]),
            ]),
        ])

        let parsed = OpenClawWorkspaceParser.parseSessions(from: payload)
        let tree = OpenClawWorkspaceParser.buildTree(rows: parsed)

        // Subagent is excluded from roots and children; thread-1 stays a top-level root (Home is not a nested parent),
        // and thread-1-fork nests under thread-1.
        #expect(tree.roots.count == 2)
        #expect(tree.roots.contains { $0.key == "agent:main:main" && $0.isMain })
        let thread1 = tree.roots.first { $0.key == "agent:main:thread-1" }
        #expect(thread1 != nil)
        #expect(thread1?.subagentsWorking == true)
        #expect(thread1?.attention?.kind == .childFailure)
        #expect(thread1?.childCount == 1)

        let kids = tree.childrenByParent["agent:main:thread-1"] ?? []
        #expect(kids.count == 1)
        #expect(kids.first?.key == "agent:main:thread-1-fork")
    }

    @Test("Snooze presets compute wake times and omit Next Week on Sundays")
    func snoozePresets() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // Sunday 2026-12-06 10:00 UTC
        let sunday = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 0))!
        let sundayPresets = OpenClawSnoozePreset.availablePresets(from: sunday, calendar: cal)
        #expect(!sundayPresets.contains { $0.preset == .nextWeek })
        #expect(sundayPresets.contains { $0.preset == .thisEvening })

        // Monday 2026-12-07 17:30 UTC (within 1 hour of 18:00 -> omit This evening, include Next week)
        let mondayLate = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 17, minute: 30))!
        let mondayPresets = OpenClawSnoozePreset.availablePresets(from: mondayLate, calendar: cal)
        #expect(!mondayPresets.contains { $0.preset == .thisEvening })
        #expect(mondayPresets.contains { $0.preset == .nextWeek })
    }

    @Test("Fallback display names match OpenClaw key conventions")
    func fallbackDisplayNames() {
        #expect(OpenClawWorkspaceParser.fallbackDisplayName(forKey: "agent:main:main") == "Home")
        #expect(OpenClawWorkspaceParser.fallbackDisplayName(forKey: "agent:main:telegram:direct:12345") == "Telegram · 12345")
        #expect(OpenClawWorkspaceParser.fallbackDisplayName(forKey: "agent:main:discord:group:guild-9") == "Discord Group")
    }

    @Test("MainTabController uses unified Home tab inside native tab bar on OpenClaw accounts")
    @MainActor
    func mainTabControllerUsesUnifiedHomeTab() {
        let openClawAccount = GatewayAccount(
            id: "oc-test-1",
            baseURL: URL(string: "https://example.com")!,
            kind: .openclaw,
            username: nil,
            label: "Test OpenClaw"
        )
        let fakeServices = FakeOpenClawServices(account: openClawAccount)
        let tabs = MainTabController(services: fakeServices) { _ in UIViewController() }
        tabs.loadViewIfNeeded()
        tabs.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        tabs.view.layoutIfNeeded()

        #expect(tabs.openClawHomeController != nil)
        // Native tab bar stays intact (not hidden), with unified Home (tag 0) and no separate Sessions tab (tag 1).
        #expect(tabs.isTabBarHidden == false)
        let tags = (tabs.viewControllers ?? []).map(\.tabBarItem.tag)
        #expect(tags.contains(0))
        #expect(!tags.contains(1))
        let homeNav = tabs.viewControllers?.first(where: { $0.tabBarItem.tag == 0 }) as? UINavigationController
        #expect(homeNav?.viewControllers.first === tabs.openClawHomeController)
        #expect(homeNav?.tabBarItem.title == "Home")
        tabs.openClawHomeController?.store.stop()
    }
}

@MainActor
private final class FakeOpenClawServices: AppServices, PagesServices {
    var account: GatewayAccount?
    var gateway: (any GatewayClient)?
    var bots: [Bot] = []
    var sessions: [SessionSummary] = []
    var connection: ConnectionState = .ready
    var readOnlyGateway: Bool = false
    var onBotsChange: (() -> Void)?
    var onSessionsChange: (() -> Void)?
    var onConnectionChange: (() -> Void)?
    var onSignOutPages: (() -> Void)?

    init(account: GatewayAccount) {
        self.account = account
        self.gateway = PagesFakeClient { _ in .object([:]) }
    }

    func refreshBots() {}
    func refreshSessions() {}
    func chat(for bot: Bot) -> ChatSessionModel { UnavailableChat(title: bot.name, profile: bot.id, head: bot.head) }
    func chat(for session: SessionSummary) -> ChatSessionModel { UnavailableChat(title: session.title, profile: session.profile, head: nil) }
    func markRead(_ bot: Bot) {}
    func signOut() {}
}
