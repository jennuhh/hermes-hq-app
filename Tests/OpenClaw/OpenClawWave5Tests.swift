// Unit tests for OpenClaw Wave 5 (Shared WebSurface Policy + Domain 3: Workboard, Dashboards, Progress Cards,
// Activity/Audit/Task Suggestions/Artifacts, Labs Engine, Custodian, Logbook, Profile/GitHub).

import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Wave 5 Domain 3 (Workboard, Dashboards, Activity, Labs, Custodian, Logbook, Profile)")
struct OpenClawWave5Tests {

    @Test("Workboard parses metadata paths, board archivedAt vs archived count, flat sessionsBoard, and unique board IDs")
    func workboardParsingAndContracts() {
        // Board archived is a COUNT (int); archive state is `archivedAt`.
        let boards = OpenClawWorkboardSupport.parseBoards([
            .object(["id": .string("default"), "name": .string("Default"), "kind": .string("cards"), "total": .number(5), "active": .number(3), "archived": .number(2)]),
            .object(["id": .string("old"), "name": .string("Old"), "kind": .string("cards"), "total": .number(1), "active": .number(0), "archived": .number(1), "archivedAt": .number(1_700_000_000_000)]),
        ])
        #expect(boards.count == 2)
        #expect(boards[0].archived == false)
        #expect(boards[0].archivedCount == 2)
        #expect(boards[1].archived == true)

        // Card metadata paths: boardId, archivedAt, labels, metadata.comments (numeric createdAt), attempts, failureCount, execution.sessionKey
        let card = OpenClawWorkboardSupport.parseCard(.object([
            "id": .string("card-1"),
            "title": .string("Ship parity"),
            "status": .string("running"),
            "priority": .string("high"),
            "labels": .array([.string("ios"), .string("openclaw")]),
            "execution": .object(["sessionKey": .string("agent:otto:card-1"), "status": .string("running")]),
            "metadata": .object([
                "archivedAt": .number(1_700_000_000_000),
                "automation": .object(["boardId": .string("eng-board")]),
                "comments": .array([
                    .object(["id": .string("cm-1"), "body": .string("Looks good"), "createdAt": .number(1_700_000_010_000)]),
                ]),
                "attempts": .array([.object(["id": .string("a1")]), .object(["id": .string("a2")])]),
                "failureCount": .number(1),
            ]),
        ]))
        #expect(card?.boardId == "eng-board")
        #expect(card?.archived == true)
        #expect(card?.labels == ["ios", "openclaw"])
        #expect(card?.sessionKey == "agent:otto:card-1")
        #expect(card?.comments.count == 1)
        #expect(card?.comments.first?.createdAtMs == 1_700_000_010_000)
        #expect(card?.attemptCount == 2)
        #expect(card?.failureCount == 1)

        // `sessionsBoard.read` params NEVER send `includeAll`, and flat sessions[] group by columnId
        let sbParams = OpenClawWorkboardSupport.sessionsBoardReadParams(boardId: "sb-1", includePeople: true, involvingMe: true)
        #expect(sbParams["view"]?["includeAll"] == nil)
        #expect(sbParams["view"]?["includePeople"]?.bool == true)
        #expect(sbParams["view"]?["involvingMe"]?.bool == true)

        let snap = OpenClawWorkboardSupport.parseSessionsBoard(.object([
            "columns": .array([
                .object(["id": .string("working"), "label": .string("Working")]),
                .object(["id": .string("done"), "label": .string("Done")]),
            ]),
            "sessions": .array([
                .object(["key": .string("agent:otto:s1"), "columnId": .string("working"), "label": .string("PR #42"), "agentId": .string("otto"), "run": .string("running")]),
            ]),
            "warning": .string("Stale digest"),
        ]))
        #expect(snap.columns[0].sessions.count == 1)
        #expect(snap.columns[0].sessions[0].title == "PR #42")
        #expect(snap.columns[1].sessions.isEmpty)
        #expect(snap.warning == "Stale digest")

        // Unique board ID prevents overwriting existing board and enforces <= 80 chars regex
        let unique = OpenClawWorkboardSupport.uniqueBoardId(fromName: "Core Board", existingIds: ["core-board"])
        #expect(unique == "core-board-2")
        #expect(OpenClawWorkboardSupport.isValidBoardId(unique))
        let longUnique = OpenClawWorkboardSupport.uniqueBoardId(fromName: String(repeating: "a", count: 120), existingIds: [])
        #expect(longUnique.count <= 80)
        #expect(OpenClawWorkboardSupport.isValidBoardId(longUnique))

        // Conflict detected structurally by details.type == workboard_card_conflict
        let conflictErr = RPCError(
            code: 5000,
            message: "Conflict",
            data: .object(["type": .string("workboard_card_conflict")]),
            openClaw: OpenClawErrorMeta(code: "workboard_conflict")
        )
        #expect(OpenClawWorkboardSupport.isCardConflict(conflictErr))
    }

    @Test("Dashboards grant enforces granted/rejected, revision >= 1, required instanceId, and WebSurface strips portal tokens")
    func dashboardsGrantAndWebSurfacePolicy() {
        let missingInst = OpenClawDashboardsSupport.buildGrantParams(
            sessionKey: "agent:otto:main", agentId: "otto", widgetName: "w1", allow: true, revision: 1, instanceId: nil
        )
        if case .success = missingInst { Issue.record("Expected failure when instanceId is nil") }

        let badRev = OpenClawDashboardsSupport.buildGrantParams(
            sessionKey: "agent:otto:main", agentId: "otto", widgetName: "w1", allow: true, revision: 0, instanceId: "inst-1"
        )
        if case .success = badRev { Issue.record("Expected failure when revision < 1") }

        let valid = OpenClawDashboardsSupport.buildGrantParams(
            sessionKey: "agent:otto:main", agentId: "otto", widgetName: "w1", allow: false, revision: 2, instanceId: "inst-1"
        )
        switch valid {
        case .failure(let e): Issue.record("Unexpected failure: \(e.message)")
        case .success(let p):
            #expect(p["decision"]?.string == "rejected")
            #expect(p["revision"]?.int == 2)
            #expect(p["instanceId"]?.string == "inst-1")
        }

        // Same-origin frameUrl check rejects external origins
        let gw = URL(string: "https://gw.example.com:8443")!
        #expect(OpenClawDashboardsSupport.resolveSameOriginFrameURL(frameUrl: "/__openclaw__/board/s/w/index.html?bt=abc", gatewayBaseURL: gw) != nil)
        #expect(OpenClawDashboardsSupport.resolveSameOriginFrameURL(frameUrl: "https://evil.example.net/x.html", gatewayBaseURL: gw) == nil)

        // Token stripping for portal/widget URLs
        let portalURL = URL(string: "https://gw.example.com/portal/abc?openclaw_portal=secret123&view=1&bt=ticket99")!
        let clean = OpenClawWebSurfacePolicy.sanitizedDisplayURL(portalURL)
        #expect(!clean.absoluteString.contains("secret123"))
        #expect(!clean.absoluteString.contains("ticket99"))
        #expect(clean.absoluteString.contains("view=1"))
    }

    @Test("Activity parses AuditActivityEventV1, sends taskId on suggestions, and guards artifacts.list query constraints")
    func activityAndArtifactsContracts() {
        let ev = OpenClawActivitySupport.parseAuditEvent(.object([
            "eventId": .string("ev-42"),
            "kind": .string("tool_action"),
            "action": .string("tool.action.finished"),
            "toolName": .string("exec"),
            "status": .string("failed"),
            "errorCode": .string("tool_blocked"),
            "occurredAt": .number(1_700_000_000_000),
            "durationMs": .number(320),
            "runId": .string("run-9"),
        ]), fallbackIndex: 0)
        #expect(ev.id == "ev-42")
        #expect(ev.title == "exec · tool.action.finished")
        #expect(ev.occurredAtMs == 1_700_000_000_000)
        #expect(ev.durationMs == 320)
        #expect(ev.detail.contains("tool_blocked"))

        let accept = OpenClawActivitySupport.buildTaskAcceptParams(taskId: "t-1", mode: "worktree", cwd: "/Users/me/repo")
        #expect(accept["taskId"]?.string == "t-1")
        #expect(accept["id"] == nil)
        #expect(accept["mode"]?.string == "worktree")

        // Artifacts MUST reject agentId-only (no sessionKey/runId), and only pass limit <= 4 when imagesOnly == true
        #expect(OpenClawActivitySupport.buildArtifactsListParams(sessionKey: nil, runId: nil, agentId: "otto") == nil)
        let filesQ = OpenClawActivitySupport.buildArtifactsListParams(sessionKey: "agent:otto:main", runId: nil, imagesOnly: false, limit: 50)
        #expect(filesQ?["sessionKey"]?.string == "agent:otto:main")
        #expect(filesQ?["limit"] == nil)
        let imgQ = OpenClawActivitySupport.buildArtifactsListParams(sessionKey: "agent:otto:main", runId: nil, imagesOnly: true, limit: 50)
        #expect(imgQ?["type"]?.string == "image")
        #expect(imgQ?["limit"]?.int == 4)
    }

    @Test("Labs engine matches labs-registry.ts semantics for empty objects, null resets, codeMode executor, and toolSearch mode")
    func labsEngineSemantics() {
        // Empty `{}` for codeMode and toolSearch reads as FALSE (whereas absent reads as TRUE!)
        let emptyCfg: JSONValue = .object([:])
        #expect(OpenClawLabsEngine.resolveState(config: emptyCfg, feature: .codeMode).enabled == true)
        #expect(OpenClawLabsEngine.resolveState(config: emptyCfg, feature: .toolSearch).enabled == true)

        let emptyObjs: JSONValue = .object(["tools": .object(["codeMode": .object([:]), "toolSearch": .object([:])])])
        #expect(OpenClawLabsEngine.resolveState(config: emptyObjs, feature: .codeMode).enabled == false)
        #expect(OpenClawLabsEngine.resolveState(config: emptyObjs, feature: .toolSearch).enabled == false)

        // Disabling toolSearch NEVER sends `mode: "tools"`; enabling writes `mode: "tools"` (or null reset if returning to default)
        let disableTS = OpenClawLabsEngine.mergePatch(feature: .toolSearch, enabled: false)
        #expect(disableTS["tools"]?["toolSearch"]?["enabled"]?.bool == false)
        #expect(disableTS["tools"]?["toolSearch"]?["mode"] == nil)

        let enableTS = OpenClawLabsEngine.mergePatch(feature: .toolSearch, enabled: true)
        #expect(enableTS["tools"]?["toolSearch"]?["enabled"]?.bool == true)
        #expect(enableTS["tools"]?["toolSearch"]?["mode"]?.string == "tools")

        // Toggling toolSearch back to default ON resets parent (`tools.toolSearch: null`)!
        let disabledCfg: JSONValue = .object(["tools": .object(["toolSearch": .object(["enabled": .bool(false)])])])
        let resetTS = OpenClawLabsEngine.togglePatch(config: disabledCfg, feature: .toolSearch, targetEnabled: true)
        #expect(resetTS["tools"]?["toolSearch"]?.isNull == true)

        // `hostDesktop` has `resetScope: .none`, so turning back off writes explicit `false`, never `null`
        let hostOnCfg: JSONValue = .object(["desktop": .object(["host": .object(["enabled": .bool(true)])])])
        let hostOff = OpenClawLabsEngine.togglePatch(config: hostOnCfg, feature: .hostDesktop, targetEnabled: false)
        #expect(hostOff["desktop"]?["host"]?["enabled"]?.bool == false)

        // When `tools.codeMode` is unset, switching to quickjs MUST write `enabled: "auto"` so Code Mode stays enabled!
        let unsetExecPatch = OpenClawLabsEngine.codeModeExecutorPatch(config: .object([:]), executor: "quickjs")
        #expect(unsetExecPatch["tools"]?["codeMode"]?["enabled"]?.string == "auto")
        #expect(unsetExecPatch["tools"]?["codeMode"]?["executor"]?.string == "quickjs")

        // `codeModeExecutorPatch` preserves `enabled: true` shorthand instead of clobbering to `"auto"`!
        let boolTrueCfg: JSONValue = .object(["tools": .object(["codeMode": .bool(true)])])
        let execPatch = OpenClawLabsEngine.codeModeExecutorPatch(config: boolTrueCfg, executor: "quickjs")
        #expect(execPatch["tools"]?["codeMode"]?["enabled"]?.bool == true)
        #expect(execPatch["tools"]?["codeMode"]?["executor"]?.string == "quickjs")

        // When `codeMode` is already an object `{ enabled: true }`, executor patch omits `enabled` to preserve it!
        let objTrueCfg: JSONValue = .object(["tools": .object(["codeMode": .object(["enabled": .bool(true)])])])
        let execObjPatch = OpenClawLabsEngine.codeModeExecutorPatch(config: objTrueCfg, executor: "quickjs")
        #expect(execObjPatch["tools"]?["codeMode"]?["enabled"] == nil)
        #expect(execObjPatch["tools"]?["codeMode"]?["executor"]?.string == "quickjs")
    }

    @Test("Logbook parses integer SQLite card IDs, logbook.days cards count, and classifies all 3 empty states")
    func logbookParsingAndEmptyStates() {
        let cards = OpenClawLogbookSupport.parseTimelineCards([
            .object(["id": .number(42), "day": .string("2026-10-02"), "title": .string("Deep work"), "summary": .string("Swift coding"), "category": .string("coding"), "keyframeId": .number(7)]),
        ])
        #expect(cards.count == 1)
        #expect(cards[0].id == "42")
        #expect(cards[0].keyframeId == 7)

        let days = OpenClawLogbookSupport.parseDays([
            .object(["day": .string("2026-10-02"), "cards": .number(12), "firstMs": .number(100), "lastMs": .number(200)]),
        ])
        #expect(days.count == 1)
        #expect(days[0].cards == 12)

        let unknownErr = RPCError(code: -32601, message: "unknown method: logbook.status", data: nil)
        #expect(OpenClawLogbookSupport.classifyEmptyState(statusError: unknownErr, captureEnabled: false, nodeId: nil, nodeName: nil, cardsCount: 0) == .pluginDisabled)

        let stoppedErr = RPCError(code: 5000, message: "Logbook service is not running", data: nil)
        #expect(OpenClawLogbookSupport.classifyEmptyState(statusError: stoppedErr, captureEnabled: false, nodeId: nil, nodeName: nil, cardsCount: 0) == .serviceNotRunning)

        #expect(OpenClawLogbookSupport.classifyEmptyState(statusError: nil, captureEnabled: false, nodeId: nil, nodeName: nil, cardsCount: 0) == .noCaptureNode)
    }

    @Test("Profile strictly separates personal GitHub from gateway system credential and bases connected strictly on state")
    func profileGitHubSeparation() {
        let res: JSONValue = .object([
            "personal": .object(["state": .string("disconnected"), "account": .null, "refreshState": .string("not_applicable"), "pending": .null]),
            "system": .object(["source": .string("system-detected"), "credentialKind": .string("native"), "credentialState": .string("available"), "account": .object(["login": .string("bot-system-acct")])]),
        ])
        // Even if `users.self.githubIdentity` still holds an old public login, `state == "disconnected"` MUST read as disconnected!
        let selfProfile: JSONValue = .object([
            "id": .string("u-1"),
            "githubIdentity": .object(["login": .string("stale-public"), "profileUrl": .string("https://github.com/stale-public")]),
        ])
        let parsed = OpenClawProfileSupport.parseGitHubStatus(res, selfProfile: selfProfile)
        #expect(parsed.personal.state == "disconnected")
        #expect(parsed.personal.connected == false)
        #expect(parsed.personal.login == nil)
        #expect(parsed.personal.profileUrl == "https://github.com/stale-public")
        #expect(parsed.system?.login == "bot-system-acct")
    }

    @Test("Custodian masks sensitive input instead of echoing plaintext into turns and skips post-send history clobber")
    @MainActor
    func custodianSensitiveInputAndSessionPersistence() async {
        let acct = GatewayAccount(id: "test-custodian-\(UUID().uuidString)", baseURL: URL(string: "https://gw.example.com")!, kind: .openclaw, username: nil, label: "Test", engine: .openclaw)
        let fake = FakeOpenClawNativeClient(account: acct)
        fake.on("openclaw.chat") { params, _ in
            if params["message"] == nil {
                return .object(["sessionId": params["sessionId"] ?? .string("s"), "reply": .string("Please paste your API key."), "sensitive": .bool(true)])
            }
            return .object(["sessionId": params["sessionId"] ?? .string("s"), "reply": .string("Key stored."), "sensitive": .bool(false)])
        }
        fake.on("openclaw.changes.list") { _, _ in .object(["entries": .array([])]) }
        fake.on("openclaw.approval.list") { _, _ in .array([]) }

        let model = OpenClawCustodianModel(client: fake, account: acct)
        await model.appear()
        #expect(model.sensitiveInput == true)

        model.draft = "sk-super-secret-value"
        await model.send()

        #expect(!model.turns.contains(where: { $0.text.contains("sk-super-secret-value") }))
        #expect(model.turns.contains(where: { $0.masked }))
        #expect(!fake.recordedCalls.contains(where: { $0.method == "openclaw.chat.history" }))
    }
}
