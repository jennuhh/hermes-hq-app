// Wave 3 tests: Domain 1 — Dreaming (4 status shapes, slot precedence, no `enabled` on schedule save, literal null clear,
// diary parser), Memory Search v1/v2 & Wiki error discrimination/pagination, Memory Import (lazy load, strict item selection,
// overwrite re-plan, idempotency retry), Session Backfill (14-day cursor loop, strict rollback), Agent Files (`agents.files.get`
// routing, `agent_file_conflict` overwrite, base64 image decode), and Agent Profiles translation.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Wave 3 Domain 1 (Dreaming, Memory, Wiki, Import, Agent Files, Profiles)")
struct OpenClawWave3Tests {

    private static let sampleAccount = GatewayAccount(
        id: "oc-w3",
        baseURL: URL(string: "https://example.com")!,
        kind: .openclaw,
        username: nil,
        label: "Demo",
        engine: .openclaw
    )

    // MARK: - Memory Slot Precedence & 4-Shape `doctor.memory.status`

    @Test("OpenClawMemorySlot honors plugins.slots.memory over entries['memory-core'] and detects 'none'")
    func memorySlotPrecedence() {
        let customPinned: JSONValue = .object([
            "plugins": .object([
                "slots": .object(["memory": .string("custom-mem")]),
                "entries": .object(["memory-core": .object(["enabled": .bool(true)])]),
            ]),
        ])
        #expect(OpenClawMemorySlot.resolve(from: customPinned) == .pinned("custom-mem"))

        let offSlot: JSONValue = .object([
            "plugins": .object([
                "slots": .object(["memory": .string("none")]),
                "entries": .object(["memory-core": .object(["enabled": .bool(true)])]),
            ]),
        ])
        #expect(OpenClawMemorySlot.resolve(from: offSlot) == .off)
        #expect(OpenClawMemorySlot.resolve(from: offSlot).pluginId == nil)

        let autoDefault: JSONValue = .object(["plugins": .object([:])])
        #expect(OpenClawMemorySlot.resolve(from: autoDefault) == .auto("memory-core"))
    }

    @Test("OpenClawMemoryStatus parses all 4 doctor.memory.status shapes without false unchecked warnings")
    func memoryStatusFourShapes() throws {
        // Shape 1: Built-in with `embedding.checked == false` must NOT trigger failure warning, and parses `phaseSignalCount`
        let builtInRaw: JSONValue = .object([
            "agentId": .string("otto"),
            "provider": .string("local"),
            "embedding": .object(["ok": .bool(false), "checked": .bool(false), "error": .string("not checked")]),
            "embeddingRuntime": .object([
                "engine": .string("llama.cpp"),
                "backend": .string("metal"),
                "model": .object(["id": .string("bge-small")]),
            ]),
            "dreaming": .object([
                "enabled": .bool(true),
                "timezone": .string("America/Chicago"),
                "phaseSignalCount": .number(17),
                "recallSignalCount": .number(9),
                "dailySignalCount": .number(5),
                "groundedSignalCount": .number(3),
                "totalSignalCount": .number(17),
                "phases": .object([
                    "light": .object(["enabled": .bool(true), "cron": .string("0 3 * * *"), "managedCronPresent": .bool(true), "nextRunAtMs": .number(1_800_000_000_000)]),
                    "deep": .object(["enabled": .bool(true), "cron": .string("0 3 * * *"), "managedCronPresent": .bool(false), "minScore": .number(0.75)]),
                ]),
                "shortTermEntries": .array([
                    .object(["key": .string("k1"), "path": .string("memory/2026-10-01.md"), "startLine": .number(4), "endLine": .number(9), "snippet": .string("Prefers terse logs"), "groundedCount": .number(2), "totalSignalCount": .number(4)]),
                ]),
            ]),
        ])
        let s1 = OpenClawMemoryStatus.parse(builtInRaw)
        guard case .builtIn(let b) = s1 else {
            Issue.record("Expected builtIn shape")
            return
        }
        #expect(b.embeddingChecked == false)
        #expect(b.hasEmbeddingFailure == false)
        #expect(b.embeddingRuntime?.summaryLine == "llama.cpp · metal · bge-small")
        #expect(b.dreaming?.phaseSignalCount == 17)
        #expect(b.dreaming?.sharedCron == "0 3 * * *")
        #expect(b.dreaming?.phases.first(where: { $0.id == "deep" })?.statusLabel == "Not scheduled")
        #expect(b.dreaming?.shortTermEntries.first?.origin == .dailyLog)

        // Shape 2: Provider-runtime
        let prRaw: JSONValue = .object([
            "agentId": .string("otto"),
            "provider": .string("ext-mem"),
            "health": .object(["status": .string("ready"), "message": .string("Connected")]),
            "embedding": .object(["ok": .bool(false), "checked": .bool(false)]),
        ])
        let s2 = OpenClawMemoryStatus.parse(prRaw)
        guard case .providerRuntime(let pr) = s2 else {
            Issue.record("Expected providerRuntime shape")
            return
        }
        #expect(pr.healthStatus == "ready")
        #expect(s2.isProviderRuntime == true)

        // Shape 3: No search runtime
        let noRtRaw: JSONValue = .object([
            "agentId": .string("otto"),
            "searchRuntimeRegistered": .bool(false),
            "embedding": .object(["ok": .bool(false), "error": .string("memory search unavailable")]),
        ])
        guard case .noSearchRuntime = OpenClawMemoryStatus.parse(noRtRaw) else {
            Issue.record("Expected noSearchRuntime shape")
            return
        }

        // Shape 4: Probe error without `dreaming`
        let errRaw: JSONValue = .object([
            "agentId": .string("otto"),
            "embedding": .object(["ok": .bool(false), "error": .string("gateway memory probe failed: timeout")]),
        ])
        guard case .probeError(_, let msg) = OpenClawMemoryStatus.parse(errRaw) else {
            Issue.record("Expected probeError shape")
            return
        }
        #expect(msg.contains("timeout"))
    }

    @Test("Dreaming saveSettings NEVER sends 'enabled', patches slot owner, and writes literal null when cleared")
    @MainActor
    func dreamingSettingsPatchSafety() async throws {
        let fake = FakeOpenClawNativeClient()
        let capturedRaw = Locked<String?>(nil)
        fake.on("config.get") { _, _ in
            .object([
                "hash": .string("hash-1"),
                "sourceConfig": .object([
                    "plugins": .object([
                        "slots": .object(["memory": .string("mem-alt")]),
                        "entries": .object(["memory-core": .object(["enabled": .bool(true)])]),
                    ]),
                ]),
            ])
        }
        fake.on("config.patch") { params, _ in
            #expect(params["baseHash"]?.string == "hash-1")
            capturedRaw.set(params["raw"]?.string)
            return .object(["ok": .bool(true), "hash": .string("hash-2")])
        }
        fake.on("agents.list") { _, _ in .object(["defaultId": .string("otto"), "agents": .array([.object(["id": .string("otto"), "name": .string("Otto")])])]) }
        fake.on("doctor.memory.status") { _, _ in .object(["agentId": .string("otto"), "dreaming": .object(["enabled": .bool(true)])]) }
        fake.on("doctor.memory.dreamDiary") { _, _ in .object(["found": .bool(false), "path": .string("DREAMS.md")]) }
        fake.on("config.schema.lookup") { _, _ in .object(["schema": .object(["properties": .object(["dreaming": .object([:])])])]) }

        let model = OpenClawDreamingModel(client: fake, account: Self.sampleAccount, bots: [])
        await model.load()
        #expect(model.memorySlot == .pinned("mem-alt"))
        model.draftFrequency = ""
        model.draftTimezone = ""
        model.draftModel = ""
        await model.saveSettings()

        let rawStr = try #require(capturedRaw.value)
        let parsed = try JSONValue.parseFast(Data(rawStr.utf8))
        let dreamPatch = try #require(parsed["plugins"]?["entries"]?["mem-alt"]?["config"]?["dreaming"]?.object)
        #expect(dreamPatch["enabled"] == nil)
        #expect(dreamPatch["frequency"]?.isNull == true)
        #expect(dreamPatch["timezone"]?.isNull == true)
        #expect(dreamPatch["model"]?.isNull == true)
        #expect(rawStr.contains("\"frequency\":null") || rawStr.contains("\"frequency\" : null"))
    }

    @Test("OpenClawDreamDiaryParser strips markers, splits entries, and orders newest first")
    func dreamDiaryParser() {
        let md = """
        <!-- openclaw:dreaming:diary:start -->
        <!-- openclaw:dreaming:backfill-entry day=2026-10-01 source=session -->
        *2026-10-01*
        First night summary.
        ---
        *2026-10-02*
        Second night summary.
        <!-- openclaw:dreaming:diary:end -->
        """
        let entries = OpenClawDreamDiaryParser.parse(md)
        #expect(entries.count == 2)
        #expect(entries[0].dateLabel == "2026-10-02")
        #expect(entries[0].bodyMarkdown == "Second night summary.")
        #expect(entries[1].dateLabel == "2026-10-01")
        #expect(!entries[1].bodyMarkdown.contains("backfill-entry"))
    }

    // MARK: - Memory Search v2, Lazy Import, Wiki Discrimination & Pagination

    @Test("Memory & Wiki NEVER calls migrations.memory.plan on load, auto-upgrades to v2 search, and paginates wiki.get")
    @MainActor
    func memoryWikiLazyAndV2AndPagination() async throws {
        let fake = FakeOpenClawNativeClient()
        let calledMigrations = Locked(false)
        fake.on("migrations.memory.plan") { _, _ in
            calledMigrations.set(true)
            return .object(["providers": .array([])])
        }
        fake.on("agents.list") { _, _ in .object(["defaultId": .string("otto"), "agents": .array([.object(["id": .string("otto"), "name": .string("Otto")])])]) }
        fake.on("doctor.memory.status") { _, _ in .object(["agentId": .string("otto"), "provider": .string("ext"), "health": .object(["status": .string("ready")])]) }
        fake.on("config.get") { _, _ in .object(["hash": .string("h1"), "config": .object([:])]) }
        fake.on("plugins.list") { _, _ in .object(["plugins": .array([.object(["id": .string("memory-wiki"), "enabled": .bool(true), "installed": .bool(true), "kind": .string("memory")])])]) }
        fake.on("memory.search") { params, _ in
            #expect(params["version"]?.int == 2)
            #expect(params["agentId"]?.string == "otto")
            return .object([
                "version": .number(2),
                "providerId": .string("ext"),
                "hits": .array([
                    .object([
                        "reference": .object(["providerId": .string("ext"), "id": .string("MEMORY.md")]),
                        "excerpt": .string("Prefers dark mode"),
                        "score": .number(0.91),
                        "source": .string("memory"),
                    ]),
                ]),
            ])
        }
        fake.on("wiki.overview") { _, _ in
            throw RPCError(code: -32602, message: "Wiki needs compile", data: .object(["state": .string("compile-required")]))
        }
        let getFromLines = Locked<[Int]>([])
        fake.on("wiki.get") { params, _ in
            let from = params["fromLine"]?.int ?? 0
            getFromLines.mutate { $0.append(from) }
            if from == 1 {
                return .object(["title": .string("Architecture"), "path": .string("synth/arch.md"), "content": .string("Part 1"), "fromLine": .number(1), "lineCount": .number(1000), "totalLines": .number(1400), "truncated": .bool(true)])
            }
            return .object(["title": .string("Architecture"), "path": .string("synth/arch.md"), "content": .string("Part 2"), "fromLine": .number(1001), "lineCount": .number(400), "totalLines": .number(1400), "truncated": .bool(false)])
        }

        let model = OpenClawMemoryWikiModel(client: fake, account: Self.sampleAccount, bots: [])
        await model.loadStatus()
        #expect(calledMigrations.value == false)

        model.query = "dark mode"
        await model.runSearch()
        #expect(model.searchProtocolVersion == 2)
        #expect(model.searchResults.count == 1)

        await model.loadWikiOverview()
        if case .compileRequired = model.wikiAvailability {
            // expected
        } else {
            Issue.record("Expected compileRequired state, got \(model.wikiAvailability)")
        }

        await model.openWikiPage(lookup: "synth/arch.md", fallbackTitle: "Architecture")
        #expect(model.activeWikiPage?.truncated == true)
        await model.loadMoreWikiPageLines()
        #expect(getFromLines.value == [1, 1001])
        #expect(model.activeWikiPage?.truncated == false)
        #expect(model.activeWikiPage?.content.contains("Part 2") == true)
    }

    // MARK: - Memory Migrations & Session Backfill Cursor Loop

    @Test("Memory Import strictly filters selectable items, re-plans on overwrite toggle, and reuses idempotencyKey on retry")
    @MainActor
    func memoryImportSelectionAndIdempotency() async throws {
        let items: [JSONValue] = [
            .object(["id": .string("a"), "status": .string("planned")]),
            .object(["id": .string("b"), "status": .string("conflict")]),
            .object(["id": .string("c"), "status": .string("skipped")]),
            .object(["id": .string("d"), "status": .string("error")]),
        ]
        #expect(OpenClawMigrationSelection.selectableItemIds(from: items, overwrite: false) == ["a"])
        #expect(OpenClawMigrationSelection.selectableItemIds(from: items, overwrite: true) == ["a", "b"])

        let fake = FakeOpenClawNativeClient()
        let planOverwrites = Locked<[Bool]>([])
        fake.on("agents.list") { _, _ in .object(["defaultId": .string("otto"), "agents": .array([.object(["id": .string("otto"), "name": .string("Otto")])])]) }
        fake.on("migrations.memory.plan") { params, _ in
            let ow = params["overwrite"]?.bool ?? false
            planOverwrites.mutate { $0.append(ow) }
            return .object([
                "agentId": .string("otto"),
                "providers": .array([
                    .object([
                        "providerId": .string("claude"),
                        "label": .string("Claude Code"),
                        "found": .bool(true),
                        "planFingerprint": .string(ow ? String(repeating: "b", count: 64) : String(repeating: "a", count: 64)),
                        "items": .array(items),
                    ]),
                ]),
            ])
        }
        let applyKeys = Locked<[String]>([])
        let applyAttempts = Locked(0)
        fake.on("migrations.memory.apply") { params, _ in
            if let k = params["idempotencyKey"]?.string {
                applyKeys.mutate { $0.append(k) }
            }
            let n = applyAttempts.mutate { c -> Int in c += 1; return c }
            if n == 1 {
                throw RPCError(code: -32603, message: "transient disconnect", data: nil)
            }
            return .object(["providerId": .string("claude"), "summary": .object(["migrated": .number(2), "conflicts": .number(0), "errors": .number(0), "skipped": .number(0)]), "items": .array([])])
        }

        let model = OpenClawMemoryImportModel(client: fake, account: Self.sampleAccount, bots: [])
        await model.loadPlan()
        let p0 = try #require(model.providers.first)
        #expect(model.selectedIds(in: p0) == ["a"])

        await model.toggleReplaceExisting(true)
        #expect(planOverwrites.value == [false, true])
        let p1 = try #require(model.providers.first)
        #expect(model.selectedIds(in: p1) == ["a", "b"])

        // First apply fails transiently; second retry MUST reuse the exact same idempotencyKey!
        await model.applySelected(for: p1)
        #expect(model.errorMessage != nil)
        await model.applySelected(for: p1)
        #expect(applyKeys.value.count == 2)
        #expect(applyKeys.value[0] == applyKeys.value[1])
    }

    @Test("Session backfill loops 14-day cursor chunks until exhausted, aborts on stalled cursor, and sends strict 1-key rollback")
    func sessionBackfillCursorAndRollback() async throws {
        let fake = FakeOpenClawNativeClient()
        let batchCount = Locked(0)
        fake.on("memory.sessionBackfill.apply") { params, _ in
            #expect(params["agentId"]?.string == "otto")
            #expect(params["limitDays"]?.int == 14)
            #expect(params["from"]?.string == "2026-09-01")
            #expect(Set(params.object?.keys.map { $0 } ?? []) == ["agentId", "from", "limitDays"])
            let n = batchCount.mutate { c -> Int in c += 1; return c }
            if n == 1 {
                return .object([
                    "days": .number(2),
                    "candidates": .number(5),
                    "staged": .number(4),
                    "perDay": .array([.object(["day": .string("2026-09-01")]), .object(["day": .string("2026-09-02")])]),
                    "cursor": .object(["advanced": .bool(true), "exhausted": .bool(false), "hasMore": .bool(true)]),
                ])
            }
            if n == 2 {
                return .object([
                    "days": .number(1),
                    "candidates": .number(2),
                    "staged": .number(2),
                    "perDay": .array([.object(["day": .string("2026-09-03")])]),
                    "cursor": .object(["advanced": .bool(true), "exhausted": .bool(false), "hasMore": .bool(false)]),
                ])
            }
            return .object([
                "days": .number(0),
                "candidates": .number(0),
                "staged": .number(0),
                "perDay": .array([]),
                "cursor": .object(["advanced": .bool(false), "exhausted": .bool(true), "hasMore": .bool(false)]),
            ])
        }
        fake.on("memory.sessionBackfill.rollback") { params, _ in
            #expect(Set(params.object?.keys.map { $0 } ?? []) == ["agentId"])
            return .object(["removedDiaryEntries": .number(3), "removedStagedEntries": .number(6)])
        }

        let res = try await OpenClawSessionBackfillRunner.applyAll(client: fake, agentId: "otto", from: "2026-09-01")
        #expect(res.batches == 3)
        #expect(res.uniqueDays == 3)
        #expect(res.totalCandidates == 7)
        #expect(res.totalStaged == 6)
        #expect(res.exhausted == true)

        let rb = try await OpenClawSessionBackfillRunner.rollback(client: fake, agentId: "otto")
        #expect(rb.removedDiaryEntries == 3)
        #expect(rb.removedStagedEntries == 6)

        // Missing or false `advanced` while `candidates > 0` MUST throw instead of infinite-looping
        fake.on("memory.sessionBackfill.apply") { _, _ in
            .object(["days": .number(1), "candidates": .number(3), "staged": .number(0), "cursor": .object(["exhausted": .bool(false)])])
        }
        await #expect(throws: Error.self) {
            _ = try await OpenClawSessionBackfillRunner.applyAll(client: fake, agentId: "otto")
        }
    }

    // MARK: - Agent Files (`agents.files.get` routing, `agent_file_conflict`, off-main image decode)

    @Test("Agent Files routes root bootstrap files through agents.files.get and recovers from agent_file_conflict")
    @MainActor
    func agentFilesBootstrapRoutingAndConflict() async throws {
        let fake = FakeOpenClawNativeClient()
        let oldHash = String(repeating: "1", count: 64)
        let newHash = String(repeating: "2", count: 64)
        let getCount = Locked(0)
        let setHashes = Locked<[String]>([])

        fake.on("agents.files.get") { params, _ in
            #expect(params["name"]?.string == "SOUL.md")
            let n = getCount.mutate { c -> Int in c += 1; return c }
            let h = n == 1 ? oldHash : newHash
            return .object(["file": .object(["name": .string("SOUL.md"), "missing": .bool(false), "hash": .string(h), "content": .string("Initial")])])
        }
        fake.on("agents.workspace.get") { _, _ in
            Issue.record("Root SOUL.md MUST NOT be opened via agents.workspace.get")
            return .object([:])
        }
        fake.on("agents.files.set") { params, _ in
            let eh = params["expectedHash"]?.string ?? ""
            #expect(params["expectedMissing"] == nil)
            setHashes.mutate { $0.append(eh) }
            if eh == oldHash {
                throw RPCError(code: -32602, message: "agent file changed", data: .object(["type": .string("agent_file_conflict"), "currentHash": .string(newHash)]))
            }
            return .object(["ok": .bool(true), "file": .object(["name": .string("SOUL.md"), "hash": .string(String(repeating: "3", count: 64))])])
        }
        fake.on("agents.files.list") { _, _ in .object(["workspace": .string("/Users/me/ws"), "files": .array([])]) }
        fake.on("agents.workspace.list") { _, _ in .object(["path": .string(""), "entries": .array([]), "totalEntries": .number(0), "offset": .number(0)]) }
        fake.on("agents.list") { _, _ in .object(["defaultId": .string("otto"), "agents": .array([.object(["id": .string("otto")])])]) }

        let model = OpenClawAgentFilesModel(client: fake, account: Self.sampleAccount, bots: [], initialAgentId: "otto")
        // Tap SOUL.md from workspace root -> must call `agents.files.get`, NOT `agents.workspace.get`
        await model.openWorkspaceFile(.init(name: "SOUL.md", path: "SOUL.md", isDirectory: false, size: 12, updatedAtMs: nil))
        #expect(model.editing?.hash == oldHash)
        model.editing?.content = "Updated locally"
        await model.saveEditing()
        #expect(model.conflictMessage != nil)
        #expect(model.editing != nil)

        // Overwrite re-fetches fresh hash and re-submits cleanly
        await model.overwriteConflictedFile()
        #expect(setHashes.value == [oldHash, newHash])
        #expect(model.conflictMessage == nil)
        #expect(model.editing == nil)
    }

    @Test("Agent Files and Jobs agree on effective ownership across pages, including paused and default jobs")
    @MainActor func paginatedAutomations() async throws {
        let fake = FakeOpenClawNativeClient()
        fake.on("cron.list") { params, _ in
            #expect(params["includeDisabled"] == true)
            if params["offset"] == nil {
                return ["jobs": [["id": "a", "effectiveAgentId": "ivy", "agentId": "otto"],
                                 ["id": "b", "owner": ["agentId": "ivy"]]], "hasMore": true, "nextOffset": 2]
            }
            #expect(params["offset"] == 2)
            return ["jobs": [["id": "b", "agentId": "ivy"], ["jobId": "c", "enabled": false],
                             ["id": "d", "displayName": "Morning news", "effectiveAgentId": "otto", "agentId": "ivy"]],
                    "hasMore": false]
        }
        let model = OpenClawAgentFilesModel(client: fake, account: fake.account, bots: [], initialAgentId: "otto")
        model.agentChoices = [.init(id: "otto", label: "Otto", isDefault: true), .init(id: "ivy", label: "Ivy")]
        await model.loadAutomations()
        #expect(model.automations.map(\.id) == ["c", "d"])
        #expect(model.automations.map(\.enabled) == [false, true])
        #expect(model.automations.last?.title == "Morning news")
        let all = try await fake.openClawCronJobs(timeout: .seconds(1))
        #expect(all.count == 4)
        let mapped = OpenClawTranslation.cronJobsPayload(from: .array(all), profileFilter: "otto", defaultAgentId: "otto")
        #expect(mapped["jobs"]?.array?.compactMap { $0["id"]?.string } == model.automations.map(\.id))
        fake.resetCalls()
        let first = try await fake.openClawCronJobs(timeout: .seconds(1), through: "a")
        #expect(first.count == 1)
        #expect(fake.recordedCalls.count == 1)
    }

    @Test("A stuck cron cursor surfaces a retryable error instead of partial jobs")
    @MainActor func badCronCursor() async {
        let fake = FakeOpenClawNativeClient()
        fake.on("cron.list") { _, _ in ["jobs": [["id": "one"]], "hasMore": true, "nextOffset": 0] }
        let model = OpenClawAgentFilesModel(client: fake, account: fake.account, bots: [])
        await model.loadAutomations()
        #expect(fake.recordedCalls.count == 1)
        #expect(model.automationsError != nil)
        #expect(!model.automationsLoading)
        fake.on("cron.list") { _, _ in [["id": "one"]] }
        await model.loadAutomations()
        #expect(model.automationsError == nil)
        #expect(model.automations.map(\.id) == ["one"])
    }

    @Test("Replacing a removed agent clears its directory and ignores late tool replies")
    @MainActor func replacedAgentHasIndependentFiles() async {
        let fake = FakeOpenClawNativeClient()
        let model = OpenClawAgentFilesModel(client: fake, account: fake.account, bots: [], initialAgentId: "otto")
        model.currentPath = "notes"
        model.workspaceRoot = "/Users/me/old"
        model.workspaceEntries = [.init(name: "old", path: "notes/old", isDirectory: false)]
        let (signal, sender) = AsyncStream.makeStream(of: Bool.self)
        let (gate, release) = AsyncStream.makeStream(of: Bool.self)
        fake.on("tools.catalog") { _, _ in
            sender.yield(true)
            for await _ in gate { break }
            return ["groups": [["id": "past", "tools": [["id": "old"]]]]]
        }
        fake.on("agents.list") { _, _ in ["agents": [["id": "ivy"]], "defaultId": "ivy"] }
        fake.on("agents.files.list") { params, _ in
            #expect(params["agentId"] == "ivy")
            return ["files": []]
        }
        fake.on("agents.workspace.list") { params, _ in
            #expect(params["path"] == nil)
            return ["entries": []]
        }
        let old = Task { await model.loadTools() }
        for await _ in signal { break }
        await model.load()
        release.yield(true)
        await old.value
        #expect(model.selectedAgentId == "ivy")
        #expect(model.toolGroups.isEmpty)
        #expect(!model.toolsLoading)
        #expect(model.workspaceRoot.isEmpty)
        #expect(model.workspaceEntries.isEmpty)
    }

    // MARK: - Profiles Translation Enrichment

    @Test("OpenClawTranslation.profilesList populates workspace path, provider, avatar metadata, and omits fake skill_count")
    func profilesListEnrichment() throws {
        let agents: JSONValue = .object([
            "defaultId": .string("otto"),
            "mainKey": .string("main"),
            "agents": .array([
                .object([
                    "id": .string("otto"),
                    "name": .string("Otto"),
                    "workspace": .string("/Users/me/otto"),
                    "model": .object(["primary": .string("anthropic/claude-sonnet-4-6"), "fallbacks": .array([.string("openai/gpt-5")])]),
                    "identity": .object(["name": .string("Otto Chief"), "emoji": .string("🧭"), "avatarUrl": .string("https://example.com/a.png")]),
                    "thinkingDefault": .string("medium"),
                ]),
            ]),
        ])
        let mapped = OpenClawTranslation.profilesList(agentsPayload: agents)
        let rows = ProfileRow.rows(from: mapped)
        let row = try #require(rows.first)
        #expect(row.name == "otto")
        #expect(row.displayName == "Otto Chief")
        #expect(row.path == "/Users/me/otto")
        #expect(row.provider == "anthropic")
        #expect(row.hasSkillCount == false)
    }
}
