// Unit tests for the OpenClaw-native workspace models, parser, tree builder, snooze presets, and store.

import Foundation
import Testing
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
}
