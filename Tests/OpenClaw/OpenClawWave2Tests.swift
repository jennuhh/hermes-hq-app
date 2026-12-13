// Wave 2 unit tests: Unified Approvals & Questions, Side Chat (/btw Companion), Sessions (archive, snooze,
// whole-session fork, custom groups), Cron Jobs (old-cache Codable compatibility, main/systemEvent preservation,
// model null clear, cron.runs unique IDs + timestamps), Usage (cache tokens, usage.status refreshing),
// Import Sessions (structured base64url + legacy handles, catalog.read preview), and Opt-In Themes Sync.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Wave 2 Core Bridged Pages")
struct OpenClawWave2Tests {

    // MARK: - Unified Approvals & Questions

    @Test("pendingApprovalRow never offers session choice and filters allow-always by allowedDecisions & system-agent")
    func approvalRowChoiceFiltering() throws {
        let execRestricted: JSONValue = .object([
            "id": .string("apr-1"),
            "sessionKey": .string("agent:main:main"),
            "allowedDecisions": .array([.string("allow-once"), .string("deny")]),
            "request": .object([
                "commandText": .string("rm -rf /tmp/demo"),
                "commandAnalysis": .object(["warningLines": .array([.string("Deletes files")])]),
            ]),
        ])
        let mappedExec = try #require(OpenClawTranslation.pendingApprovalRow(from: execRestricted, defaultKind: "exec"))
        #expect(mappedExec.kind == "exec")
        #expect(mappedExec.row["allow_session"]?.bool == false)
        #expect(mappedExec.row["allow_permanent"]?.bool == false)
        #expect(mappedExec.row["choices"]?.array?.compactMap(\.string) == ["once", "deny"])
        #expect(mappedExec.row["risk"]?.string == "Deletes files")

        // system-agent approvals never offer allow-always even if allowedDecisions omitted
        let sysAgent: JSONValue = .object([
            "id": .string("apr-sys"),
            "sessionKey": .string("agent:main:main"),
            "title": .string("Apply config change"),
        ])
        let mappedSys = try #require(OpenClawTranslation.pendingApprovalRow(from: sysAgent, defaultKind: "system-agent"))
        #expect(mappedSys.kind == "system-agent")
        #expect(mappedSys.row["allow_session"]?.bool == false)
        #expect(mappedSys.row["allow_permanent"]?.bool == false)
        #expect(mappedSys.row["choices"]?.array?.compactMap(\.string) == ["once", "deny"])

        // Decision mapping never upgrades "session" to persistent "allow-always"
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "session") == "allow-once")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "once") == "allow-once")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "always") == "allow-always")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "deny") == "deny")
    }

    @Test("QuestionRecord translates non-secret questions into Clarify params and skips secret-store questions from plain dock")
    func questionClarifyTranslationAndModel() async throws {
        let normalRecord: JSONValue = .object([
            "id": .string("q-10"),
            "status": .string("pending"),
            "sessionKey": .string("agent:main:main"),
            "questions": .array([
                .object([
                    "questionId": .string("env"),
                    "header": .string("Environment"),
                    "question": .string("Which targets?"),
                    "multiSelect": .bool(true),
                    "isOther": .bool(true),
                    "options": .array([
                        .object(["label": .string("Staging"), "value": .string("stg")]),
                        .object(["label": .string("Prod"), "value": .string("prd")]),
                    ]),
                ]),
            ]),
        ])
        let mapped = try #require(OpenClawTranslation.clarifyParams(fromQuestionRecord: normalRecord))
        #expect(mapped.id == "q-10")
        #expect(mapped.multiSelectIds == ["env"])
        let resolved = OpenClawTranslation.openClawQuestionAnswerArray(
            rawAnswer: #"["Staging","Prod"]"#,
            isMultiSelect: true,
            valueByLabel: mapped.optionValueByLabel["env"] ?? [:]
        )
        #expect(resolved == ["stg", "prd"])

        // Closed-option (isOther omitted/false), form, and resource-picker questions also defer to OpenClaw Questions view.
        let closedOptionRecord: JSONValue = .object([
            "id": .string("q-closed"),
            "status": .string("pending"),
            "sessionKey": .string("agent:main:main"),
            "questions": .array([
                .object([
                    "questionId": .string("pick"),
                    "question": .string("Choose one"),
                    "options": .array([.object(["label": .string("A")]), .object(["label": .string("B")])]),
                ]),
            ]),
        ])
        #expect(OpenClawTranslation.clarifyParams(fromQuestionRecord: closedOptionRecord) == nil)
        let parsedClosed = try #require(OpenClawQuestionRecord.parse(closedOptionRecord))
        #expect(parsedClosed.questions.first?.isOther == false)

        let formRecord: JSONValue = .object([
            "id": .string("q-form"),
            "status": .string("pending"),
            "sessionKey": .string("agent:main:main"),
            "presentation": .string("form"),
            "questions": .array([
                .object(["questionId": .string("f1"), "question": .string("Token"), "options": .array([])]),
            ]),
        ])
        #expect(OpenClawTranslation.clarifyParams(fromQuestionRecord: formRecord) == nil)

        // Secret-store questions must NOT enter plain clarify dock
        let secretRecord: JSONValue = .object([
            "id": .string("q-sec"),
            "status": .string("pending"),
            "sessionKey": .string("agent:main:main"),
            "questions": .array([
                .object([
                    "questionId": .string("k1"),
                    "header": .string("API Key"),
                    "question": .string("Enter token"),
                    "options": .array([]),
                    "secretStore": .object(["name": .string("DEMO_API_KEY"), "kind": .string("secret"), "allowedHosts": .array([.string("api.example.com")])]),
                ]),
            ]),
        ])
        #expect(OpenClawTranslation.clarifyParams(fromQuestionRecord: secretRecord) == nil)
        let parsed = try #require(OpenClawQuestionRecord.parse(secretRecord))
        #expect(parsed.questions.first?.isSecret == true)
        #expect(parsed.questions.first?.secretStore?.name == "DEMO_API_KEY")

        // Verify OpenClawQuestionsModel preserves secret whitespace, sends secretStoreAllowedHosts, and clears drafts on submit
        let fake = FakeOpenClawNativeClient()
        fake.on("question.list") { _, _ in .object(["questions": .array([secretRecord])]) }
        fake.on("question.get") { _, _ in .object(["question": secretRecord]) }
        fake.on("question.resolve") { params, _ in
            #expect(params["id"]?.string == "q-sec")
            #expect(params["answers"]?["answers"]?["k1"]?.array?.first?.string == " demo-val ")
            #expect(params["secretStoreAllowedHosts"]?.array?.compactMap(\.string) == ["api.example.com", "alt.example.com"])
            return .object(["ok": .bool(true)])
        }
        let account = GatewayAccount(id: "oc-1", baseURL: URL(string: "https://example.com")!, kind: .openclaw, username: nil, label: "Demo", engine: .openclaw)
        await MainActor.run {
            // instantiate on MainActor
            _ = account
        }
        let model = await MainActor.run { OpenClawQuestionsModel(client: fake, account: account) }
        await model.load()
        let first = try #require(await MainActor.run { model.records.first })
        await model.openRecord(first)
        await MainActor.run {
            model.textDrafts["k1"] = " demo-val "
            model.allowedHostsDraft = "api.example.com, alt.example.com"
        }
        await model.submitSelected()
        let remainingDrafts = await MainActor.run { model.textDrafts }
        #expect(remainingDrafts.isEmpty)
        #expect(await MainActor.run { model.errorMessage } == nil)
    }

    // MARK: - Side Chat (/btw Companion)

    @Test("Side Chat uses sessions.companion.{state,ask,reset}, sends selectionContext separately, and enforces 400-char limit")
    @MainActor
    func sideChatCompanionContract() async throws {
        let fake = FakeOpenClawNativeClient()
        fake.on("sessions.companion.state") { params, _ in
            #expect(params["sessionKey"]?.string == "agent:main:main")
            return .object([
                "exchanges": .array([
                    .object(["question": .string("Earlier?"), "answer": .string("Yes."), "ts": .number(1_700_000_000_000)]),
                ]),
            ])
        }
        let askCalls = Locked(0)
        fake.on("sessions.companion.ask") { params, _ in
            let n = askCalls.mutate { v -> Int in v += 1; return v }
            #expect(params["sessionKey"]?.string == "agent:main:main")
            #expect(params["question"]?.string == "Explain this")
            #expect(params["selectionContext"]?.string == "let x = 42")
            #expect(params["key"] == nil)
            #expect(params["quote"] == nil)
            if n == 1 {
                throw RPCError(code: -32000, message: "busy", data: nil,
                               openClaw: OpenClawErrorMeta(code: "UNAVAILABLE", detailCode: "SESSION_COMPANION_BUSY", retryable: true))
            }
            return .object(["answer": .string("It sets x to 42."), "ts": .number(1_700_000_001_000)])
        }
        fake.on("sessions.companion.reset") { params, _ in
            #expect(params["sessionKey"]?.string == "agent:main:main")
            return .object(["ok": .bool(true)])
        }

        let model = OpenClawSideChatModel(client: fake, sessionKey: "agent:main:main", sessionTitle: "Main")
        await model.loadHistory()
        #expect(model.turns.count == 1)
        #expect(model.turns[0].answer == "Yes.")

        // Staging quote must NOT inflate draft!
        model.stageSelection("let x = 42")
        #expect(model.draft.isEmpty)
        #expect(model.stagedQuote == "let x = 42")

        // Over 400 UTF-16 chars is blocked cleanly
        model.draft = String(repeating: "a", count: 401)
        #expect(model.isDraftOverLimit == true)
        #expect(model.canSendDraft == false)

        // First ask hits SESSION_COMPANION_BUSY -> retryable error, then retry succeeds
        model.draft = "Explain this"
        await model.ask()
        let busyTurn = try #require(model.turns.last)
        #expect(busyTurn.isError == true)
        #expect(busyTurn.isBusyRetryable == true)

        await model.retry(turnId: busyTurn.id)
        let okTurn = try #require(model.turns.last)
        #expect(okTurn.isError == false)
        #expect(okTurn.answer == "It sets x to 42.")

        await model.clear()
        #expect(model.turns.isEmpty)
        #expect(!fake.recordedCalls.contains(where: { $0.method.hasPrefix("sessions.sideChat") || $0.method == "chat.btw" }))
    }

    // MARK: - Sessions (Archive tiers, Groups CRUD)

    @Test("sessionsListParams puts archived: true in every tier 0..4 and never sends includeArchived")
    func sessionsListParamsArchivedEveryTier() {
        for tier in 0...4 {
            let p = OpenClawGatewayClient.sessionsListParams(tier: tier, archivedOnly: true)
            #expect(p["archived"]?.bool == true)
            #expect(p["includeArchived"] == nil)

            let active = OpenClawGatewayClient.sessionsListParams(tier: tier, archivedOnly: false)
            #expect(active["archived"] == nil)
            #expect(active["includeArchived"] == nil)
        }
    }

    @Test("OpenClawGroupsManagerModel calls exact sessions.groups.{put,rename,delete,update} contracts")
    @MainActor
    func groupsManagerExactContracts() async throws {
        let fake = FakeOpenClawNativeClient()
        let refreshed = Locked(0)
        fake.on("sessions.groups.list") { _, _ in
            .object(["groups": .array([.object(["name": .string("Alpha"), "position": .number(0)])])])
        }
        fake.on("sessions.groups.defaults") { _, _ in
            .object(["defaults": .array([.object(["name": .string("Alpha"), "cwd": .string("/Users/me/alpha"), "worktree": .bool(true)])])])
        }
        fake.on("sessions.groups.rename") { params, _ in
            #expect(params["name"]?.string == "Alpha")
            #expect(params["to"]?.string == "Beta")
            #expect(params["oldName"] == nil)
            return .object(["ok": .bool(true)])
        }
        fake.on("sessions.groups.update") { params, _ in
            #expect(params["name"]?.string == "Beta")
            #expect(params["cwd"]?.isNull == true)
            #expect(params["worktree"]?.bool == false)
            return .object(["ok": .bool(true)])
        }
        fake.on("sessions.groups.delete") { params, _ in
            #expect(params["name"]?.string == "Alpha")
            #expect(params["id"] == nil)
            return .object(["ok": .bool(true)])
        }

        let model = OpenClawGroupsManagerModel(client: fake, onChanged: { refreshed.mutate { $0 += 1 } })
        await model.load()
        let first = try #require(model.groups.first)
        #expect(first.cwd == "/Users/me/alpha")
        #expect(first.worktree == true)

        model.beginEditing(first)
        model.renameDraft = "Beta"
        model.cwdDraft = ""
        model.worktreeDraft = false
        await model.saveEdits()
        #expect(refreshed.value == 1)

        await model.deleteGroup(first)
        #expect(refreshed.value == 2)
    }

    // MARK: - Cron Jobs (Old-Cache Codable, main/systemEvent, model null clear, unique run IDs)

    @Test("CronJob decodes legacy Hermes cached JSON without any oc_* keys")
    func cronJobOldCacheCodableBackwardsCompat() throws {
        let legacyJSON = """
        {
          "id": "job-legacy-1",
          "name": "Morning Digest",
          "prompt": "Summarize overnight updates",
          "noAgent": false,
          "enabled": true,
          "state": "active",
          "deliver": "local",
          "profile": "default"
        }
        """
        let decoded = try JSONDecoder().decode(CronJob.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == "job-legacy-1")
        #expect(decoded.name == "Morning Digest")
        #expect(decoded.ocSessionTarget == nil)
        #expect(decoded.ocConfigRevision == nil)
    }

    @Test("Cron patch preserves main/systemEvent, supports explicit model: null clear, and cronRunsPayload gives unique IDs")
    func cronPatchAndRunsParity() throws {
        // Main-target job edit MUST send payload.kind == "systemEvent" + text, NEVER agentTurn, and preserve string configRevision
        let rawJob: JSONValue = .object([
            "id": .string("j1"),
            "name": .string("Check inbox"),
            "configRevision": .string("rev-abc123"),
            "sessionTarget": .string("main"),
            "payload": .object(["kind": .string("systemEvent"), "text": .string("Check inbox")]),
        ])
        let mappedJob = try #require(OpenClawTranslation.cronJobObject(from: rawJob))
        let parsedJob = try #require(CronJob(json: mappedJob))
        #expect(parsedJob.ocConfigRevision == "rev-abc123")

        let (mainPatch, rev) = OpenClawTranslation.openClawCronUpdatePatch(from: .object([
            "updates": .object([
                "prompt": .string("Check inbox"),
                "oc_session_target": .string("main"),
                "oc_payload_kind": .string("systemEvent"),
                "oc_config_revision": .string("rev-abc123"),
            ]),
        ]))
        #expect(rev == "rev-abc123")
        #expect(mainPatch["payload"]?["kind"]?.string == "systemEvent")
        #expect(mainPatch["payload"]?["text"]?.string == "Check inbox")
        #expect(mainPatch["payload"]?["message"] == nil)

        // Clearing pinned model sends explicit `model: null`
        let (clearPatch, _) = OpenClawTranslation.openClawCronUpdatePatch(from: .object([
            "updates": .object([
                "model": .null,
                "provider": .null,
                "oc_payload_kind": .string("agentTurn"),
            ]),
        ]))
        #expect(clearPatch["payload"]?["kind"]?.string == "agentTurn")
        #expect(clearPatch["payload"]?["model"]?.isNull == true)

        // Runs with shared sessionKey and skipped runs must get unique, index-independent stable IDs & timestamps
        let entry1: JSONValue = .object(["jobId": .string("j1"), "sessionKey": .string("agent:main:main"), "runAtMs": .number(1_700_000_000_000), "ts": .number(1_700_000_005_000), "durationMs": .number(5000), "status": .string("ok"), "usage": .object(["cache_write_tokens": .number(120), "total_tokens": .number(500)])])
        let entry2: JSONValue = .object(["jobId": .string("j1"), "sessionKey": .string("agent:main:main"), "runAtMs": .number(1_700_000_060_000), "ts": .number(1_700_000_062_000), "durationMs": .number(2000), "status": .string("ok")])
        let entry3: JSONValue = .object(["jobId": .string("j1"), "ts": .number(1_700_000_120_000), "status": .string("skipped"), "summary": .string("Already running")])
        let entryNew: JSONValue = .object(["jobId": .string("j1"), "runId": .string("run-newest"), "runAtMs": .number(1_700_000_180_000), "ts": .number(1_700_000_181_000), "status": .string("ok")])

        let mapped = OpenClawTranslation.cronRunsPayload(from: .object(["entries": .array([entry1, entry2, entry3])]), jobId: "j1")
        let runs = CronRun.list(mapped)
        #expect(runs.count == 3)
        #expect(Set(runs.map(\.id)).count == 3)
        #expect(runs[0].ocCacheWriteTokens == 120)
        #expect(runs[0].endedAt != nil)
        #expect(runs[2].ocStatus == "skipped")

        // Prepending a newer run must keep older run IDs completely stable
        let mappedAfterPrepend = OpenClawTranslation.cronRunsPayload(from: .object(["entries": .array([entryNew, entry1, entry2, entry3])]), jobId: "j1")
        let runsAfter = CronRun.list(mappedAfterPrepend)
        #expect(runsAfter.count == 4)
        #expect(runsAfter[1].id == runs[0].id)
        #expect(runsAfter[2].id == runs[1].id)
        #expect(runsAfter[3].id == runs[2].id)
    }

    @Test("OpenClawCronScratchpadModel parses nested scratch + currentRevision and reloads on revision-conflict")
    func cronScratchpadWireAndConflict() async throws {
        let fake = FakeOpenClawNativeClient()
        let loadCalls = Locked(0)
        fake.on("cron.scratch.get") { params, _ in
            #expect(params["id"]?.string == "j1")
            let count = loadCalls.mutate { c -> Int in c += 1; return c }
            return .object([
                "scratch": .object([
                    "content": .string(count == 1 ? "Initial note" : "Updated on another device"),
                    "revision": .number(Double(count == 1 ? 3 : 4)),
                    "updatedAtMs": .number(1_700_000_000_000),
                ]),
                "currentRevision": .number(Double(count == 1 ? 3 : 4)),
                "maxBytes": .number(262_144),
            ])
        }
        fake.on("cron.scratch.set") { params, _ in
            #expect(params["expectedRevision"]?.int == 3)
            return .object([
                "ok": .bool(false),
                "reason": .string("revision-conflict"),
                "currentRevision": .number(4),
            ])
        }

        let model = await MainActor.run { OpenClawCronScratchpadModel(client: fake, jobId: "j1", jobTitle: "Digest") }
        await model.load()
        let initial = await MainActor.run { (model.content, model.revision, model.maxBytes) }
        #expect(initial.0 == "Initial note")
        #expect(initial.1 == 3)
        #expect(initial.2 == 262_144)

        await MainActor.run { model.content = "Local edit" }
        await model.save(clear: false)
        let afterConflict = await MainActor.run { (model.content, model.revision, model.errorMessage, model.noticeMessage) }
        #expect(afterConflict.0 == "Updated on another device")
        #expect(afterConflict.1 == 4)
        #expect(afterConflict.2?.contains("revision-conflict") == true)
        #expect(afterConflict.3 == nil)
        await MainActor.run {
            #expect(model.recoveredDraft == "Local edit")
            model.restoreDraft()
            #expect(model.content == "Local edit")
            #expect(model.revision == 4)
            #expect(model.isDirty)
        }
    }

    // MARK: - Usage & Quotas

    @MainActor @Test("Usage asks for local day boundaries explicitly and keeps UTC calendar dates")
    func usageDayBoundaries() async throws {
        let client = FakeOpenClawNativeClient()
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        client.on("sessions.usage") { _, _ in ["startDate": "2026-11-01", "endDate": "2026-11-02"] }
        await report.loadAll()
        let local = try #require(client.recordedCalls.first { $0.method == "sessions.usage" }?.params)
        #expect(local["mode"]?.string == "specific")
        #expect(local["timeZone"]?.string == TimeZone.current.identifier)
        #expect(report.isoDay(report.customStart) == "2026-11-01")
        report.selectedRange = "custom"
        report.utc = true
        report.customStart = try #require(report.parseDay("2026-11-01"))
        report.customEnd = try #require(report.parseDay("2026-11-02"))
        await report.loadAll()
        let utc = try #require(client.recordedCalls.last { $0.method == "sessions.usage" }?.params)
        #expect(utc["mode"]?.string == "utc")
        #expect(utc["timeZone"] == nil)
        #expect(utc["startDate"]?.string == "2026-11-01")
        #expect(utc["endDate"]?.string == "2026-11-02")
    }

    @MainActor @Test("Usage matches every active day and includes cached tokens, context and original creator choices")
    func usageActiveDatesAndCreatorOptions() async throws {
        let client = FakeOpenClawNativeClient()
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        report.selectedCreator = "first"
        client.on("sessions.usage") { _, _ in
            ["creatorOptions": [["key": "first", "actor": ["id": "otto"]], ["key": "second", "actor": ["label": "Wren"]]],
             "aggregates": ["byCreator": [["key": "first", "actor": ["id": "otto"]]],
                            "costDaily": [["date": "2026-10-02", "totalCost": 1.25]],
                            "daily": [["date": "2026-10-02", "input": 30, "output": 10, "cacheRead": 20, "cacheWrite": 15]]],
             "sessions": [["key": "agent:otto:main",
                           "contextWeight": ["systemPrompt": ["chars": 400], "skills": ["promptChars": 120],
                                             "tools": ["schemaChars": 80], "injectedWorkspaceFiles": [
                                                ["injectedChars": 40], ["injectedChars": 10, "injectionStatus": "native_unverified"]]],
                           "usage": ["input": 30, "output": 10, "cacheRead": 20, "cacheWrite": 15,
                                     "activityDates": ["2026-10-01", "2026-10-02"],
                                     "dailyBreakdown": [["date": "2026-10-02"]],
                                     "dailyMessageCounts": [["date": "2026-10-03"]]]]]]
        }
        await report.loadAll()
        #expect(report.availableCreators.map(\.label) == ["otto", "Wren"])
        #expect(report.byCreator.map(\.label) == ["otto"])
        #expect(report.totalCost == 1.25)
        #expect(report.totalTokens == 75)
        #expect(report.hasDailyBreakdown)
        #expect(report.sessions.first?.contextTokens == 160)
        for day in ["2026-10-01", "2026-10-02", "2026-10-03"] {
            report.filterDay = day
            #expect(report.filteredSessions.first?.tokens == 75)
        }
        report.filterDay = "2026-10-04"
        #expect(report.filteredSessions.isEmpty)
    }

    @MainActor @Test("Incomplete usage is marked pending and refresh replaces it without inventing zeroes")
    func usageIncompleteCache() async throws {
        let client = FakeOpenClawNativeClient()
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        client.on("sessions.usage") { _, _ in
            ["cacheStatus": ["status": "stale", "pendingFiles": 1],
             "sessions": [["key": "agent:otto:main", "computing": true, "usage": .null]]]
        }
        await report.loadAll()
        #expect(report.awaitingUsage)
        #expect(report.cacheStatusNote != nil)
        let export = try JSONValue.parse(report.jsonExport.build())
        #expect(export["sessions"]?[0]?["computing"]?.bool == true)
        #expect(export["sessions"]?[0]?["totalTokens"] == nil)
        client.on("sessions.usage") { _, _ in
            ["cacheStatus": ["status": "partial"], "totals": ["totalTokens": 4000],
             "sessions": [["key": "agent:otto:main", "usage": ["durationMs": 60000, "totalTokens": 320]]]]
        }
        await report.loadAll()
        #expect(!report.awaitingUsage)
        #expect(report.cacheStatusNote != nil)
        #expect(report.throughput == 320)
        client.on("sessions.usage") { _, _ in ["cacheStatus": ["status": "fresh"], "totals": ["totalTokens": 4000]] }
        await report.loadAll()
        #expect(report.cacheStatusNote == nil)
    }

    @Test("Usage top rows switch ordering and bar units when showing cost")
    func usageRankingUnits() {
        let rows = [OpenClawUsageBreakdownRow(id: "first", label: "Otto", tokens: 800, cost: 0.12),
                    OpenClawUsageBreakdownRow(id: "second", label: "Wren", tokens: 100, cost: 0.48)]
        let byCost = OpenClawUsageBreakdownRow.ranked(rows, showsCost: true)
        #expect(byCost.map(\.label) == ["Wren", "Otto"])
        #expect(byCost.first?.amount(showsCost: true) == 0.48)
        #expect(OpenClawUsageBreakdownRow.ranked(byCost, showsCost: false) == rows)
    }

    @Test("usageAnalyticsPayload includes cacheRead/cacheWrite/totalTokens and usage.status converts to UsageBlocks")
    func usageCacheTokensAndQuotas() {
        let cost: JSONValue = .object([
            "totals": .object([
                "input": .number(100),
                "output": .number(50),
                "cacheRead": .number(800),
                "cacheWrite": .number(50),
                "totalTokens": .number(1000),
                "totalCost": .number(0.25),
            ]),
            "daily": .array([
                .object(["date": .string("2026-12-01"), "input": .number(100), "cacheRead": .number(800), "cacheWrite": .number(50), "output": .number(50)]),
            ]),
        ])
        let translated = OpenClawTranslation.usageAnalyticsPayload(costPayload: cost, sessionsUsagePayload: nil, days: 7)
        let report = UsageReport(json: translated, asked: 7)
        #expect(report.tokens == 1000)
        #expect(report.cacheReadTokens == 800)
        #expect(report.cacheWriteTokens == 50)

        let statusPayload: JSONValue = .object([
            "refreshing": .bool(true),
            "providers": .array([
                .object([
                    "provider": .string("anthropic"),
                    "displayName": .string("Anthropic"),
                    "plan": .string("Max"),
                    "windows": .array([
                        .object(["label": .string("Session"), "usedPercent": .number(35)]),
                    ]),
                ]),
            ]),
        ])
        let snap = OpenClawUsageStatusSnapshot.parse(statusPayload)
        #expect(snap.refreshing == true)
        let blocks = snap.toUsageBlocks()
        #expect(blocks.count == 1)
        #expect(abs((blocks[0].gauges.first?.left ?? 0) - 0.65) < 0.001)
    }

    // MARK: - Import Sessions Catalog

    @Test("CatalogHandle supports base64url JSON with pipe characters AND legacy pipe handles, plus catalog.read preview")
    func catalogHandlesAndPreview() throws {
        let handle = OpenClawTranslation.CatalogHandle(
            catalogId: "codex",
            hostId: "host|one",
            threadId: "thread|42",
            sourceHomeId: "/Users/me/home",
            sessionKey: "agent:main:imported-1",
            cwd: "/Users/me/repo",
            canContinue: true,
            canArchive: true,
            canOpenTerminal: true,
            archived: false
        )
        let encoded = handle.encode()
        #expect(encoded.hasPrefix("occat:"))
        let decoded = try #require(OpenClawTranslation.CatalogHandle.decode(encoded))
        #expect(decoded == handle)

        // Backwards compatibility with legacy pipe handles
        let legacy = try #require(OpenClawTranslation.CatalogHandle.decode("codex|h1|t1|home1"))
        #expect(legacy.catalogId == "codex")
        #expect(legacy.hostId == "h1")
        #expect(legacy.threadId == "t1")
        #expect(legacy.sourceHomeId == "home1")

        // Preview maps sessions.catalog.read items & already_imported from handle.sessionKey
        let readRes: JSONValue = .object([
            "hostId": .string("host|one"),
            "threadId": .string("thread|42"),
            "items": .array([
                .object(["type": .string("userMessage"), "text": .string("Fix the bug")]),
                .object(["type": .string("toolCall"), "name": .string("bash")]),
                .object(["type": .string("agentMessage"), "text": .string("Done.")]),
            ]),
            "nextCursor": .string("cur-2"),
        ])
        let previewJSON = OpenClawTranslation.foreignSessionPreviewPayload(from: readRes, handle: handle)
        let preview = try ForeignPreview(previewJSON)
        #expect(preview.messages.count == 3)
        #expect(preview.messages[0].isUser == true)
        #expect(preview.truncated == true)
        #expect(preview.alreadyImported == "agent:main:imported-1")
    }

    // MARK: - Opt-In Themes Sync

    @Test("OpenClawThemeSync defaults OFF and validates theme import IDs")
    func themeSyncOptInAndValidation() async throws {
        UserDefaults.standard.removeObject(forKey: OpenClawThemeSync.enabledDefaultsKey)
        #expect(OpenClawThemeSync.isSyncEnabled == false)
        #expect(OpenClawThemeSync.gatewayThemeId(fromLocalSkinId: "oc-claw") == "claw")

        let fake = FakeOpenClawNativeClient()
        do {
            _ = try await OpenClawThemeSync.importTheme(client: fake, localId: "Bad Theme!", definition: .object([:]))
            Issue.record("Expected invalid theme ID to fail")
        } catch let rpc as RPCError {
            #expect(rpc.code == -32602)
        }
    }
}
