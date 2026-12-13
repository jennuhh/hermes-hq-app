import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("OpenClaw session and command flows")
struct OpenClawExperienceTests {
    @Test func directoryKeepsFullInventoryAndScopesSearch() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("sessions.list") { params, _ in
            #expect(params["archived"]?.string == "all")
            if params["offset"]?.int == 2 {
                return ["sessions": [
                    ["key": "agent:otto:build", "label": "Duplicate"],
                    ["key": "agent:wren:archive", "label": "Garden", "archived": true, "totalTokens": 450],
                ], "hasMore": false]
            }
            return ["defaults": ["contextTokens": 8192], "sessions": [
                ["key": "agent:otto:main", "totalTokens": 0],
                ["key": "agent:otto:build", "model": "demo-model", "label": "Build report", "status": "running",
                 "totalTokens": 100, "totalTokensFresh": false, "category": "Work"],
            ], "hasMore": true]
        }
        let model = OpenClawSessionDirectory(client: client)
        await model.load()
        #expect(model.hasMore)
        await model.load(more: true)
        #expect(!model.hasMore)
        #expect(model.rows.count == 3)
        model.sort = .tokens
        #expect(model.filtered.compactMap(\.tokens) == [450, 100, 0])
        model.scope = .archived
        #expect(model.filtered.map(\.title) == ["Garden"])
        model.scope = .working
        model.query = "WORK otto demo-MODEL"
        let running = try #require(model.filtered.first)
        #expect(running.title == "Build report")
        #expect(running.capacity == 8192)
        #expect(running.estimated)
        #expect(running.chat.openClawGroupId == "Work")
        model.scope = .open
        model.query = ""
        #expect(model.filtered.count == 2)
        client.on("sessions.list") { _, _ in throw MenusError("Try again") }
        await model.load()
        #expect(model.loadError != nil)
        #expect(model.rows.count == 3)
    }

    @Test func archiveBatchKeepsFailuresSelectedAndProtectsMainChats() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("sessions.list") { _, _ in ["sessions": [
            ["key": "agent:otto:main"],
            ["key": "agent:otto:a", "sessionId": "session-a"],
            ["key": "agent:otto:b", "sessionId": "session-b"],
        ]] }
        client.on("sessions.patchMany") { params, _ in
            #expect(params["patch"]?["archived"] == true)
            #expect(params["targets"]?.array?.compactMap { $0["expectedSessionId"]?.string }.sorted() == ["session-a", "session-b"])
            return ["outcomes": [
                ["ok": true, "key": "agent:otto:a"],
                ["ok": false, "key": "agent:otto:b", "error": ["message": "Busy"]],
            ]]
        }
        let model = OpenClawSessionDirectory(client: client)
        await model.load()
        model.beginSelection()
        for item in model.rows { model.toggle(item) }
        #expect(model.selected.count == 2)
        await model.applyArchive()
        #expect(model.selected == ["agent:otto:b"])
        #expect(model.selectionError == "Busy")
        model.scope = .archived
        #expect(model.filtered.map(\.id) == ["agent:otto:a"])
        #expect(!model.selecting)
    }

    @Test func sessionPatchesStayScopedAndKeepLastGoodValue() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("sessions.list") { _, _ in
            ["sessions": [["key": "agent:otto:main", "sessionId": "old", "thinkingLevel": "high"]]]
        }
        client.on("sessions.patch") { params, _ in
            #expect(params["expectedSessionId"]?.string == "old")
            #expect(params["key"]?.string == "agent:otto:main")
            if params["thinkingLevel"]?.isNull == true { return ["ok": true] }
            throw MenusError("Unsupported level")
        }
        var updates = 0
        let model = OpenClawSessionDirectory(client: client) { updates += 1 }
        await model.load()
        let first = try #require(model.rows.first)
        await model.set(.thinkingLevel, to: "low", for: first)
        #expect(model.saveError != nil)
        #expect(model.rows.first?.overrides["thinkingLevel"] == "high")
        await model.set(.thinkingLevel, to: .null, for: first)
        #expect(model.saveError == nil)
        #expect(model.rows.first?.overrides["thinkingLevel"] == nil)
        #expect(updates == 1)
        client.on("sessions.list") { _, _ in ["sessions": [["key": "agent:otto:main", "sessionId": "new"]]] }
        await model.load()
        await model.set(.thinkingLevel, to: "high", for: first)
        #expect(client.recordedCalls.filter { $0.method == "sessions.patch" }.count == 2)
    }

    @Test func limitedScopesNeverOfferAdministrativeSettings() async throws {
        let client = FakeOpenClawNativeClient()
        var info = client.openClawHandshake
        info.grantedScopes = ["operator.read"]
        client.updateHandshake(info)
        #expect(!OpenClawSessionOption.thinkingLevel.permitted(by: info))
        let groups = OpenClawGroupsManagerModel(client: client, onChanged: {})
        client.on("sessions.groups.list") { _, _ in ["groups": []] }
        await groups.load()
        groups.newGroupName = "Demo"
        await groups.addGroup()
        #expect(client.recordedCalls.map(\.method) == ["sessions.groups.list"])
        info.grantedScopes = ["operator.write"]
        #expect(OpenClawSessionOption.thinkingLevel.permitted(by: info))
        #expect(!OpenClawSessionOption.reasoningLevel.permitted(by: info))
        info.advertisedMethods = ["sessions.list"]
        #expect(!OpenClawSessionOption.fastMode.permitted(by: info))
    }

    @Test func incompleteGroupReadCannotReplaceGroupCatalog() async {
        let client = FakeOpenClawNativeClient()
        client.on("sessions.groups.list") { _, _ in ["groups": [["name": "Work"], ["position": 2]]] }
        let model = OpenClawGroupsManagerModel(client: client, onChanged: {})
        model.newGroupName = "Trips"
        await model.addGroup()
        await model.load()
        await model.addGroup()
        #expect(!model.loaded)
        #expect(model.errorMessage != nil)
        #expect(model.newGroupName == "Trips")
        #expect(!client.recordedCalls.contains { $0.method == "sessions.groups.put" })
    }

    @Test func partialRenameCanRetryWithoutRenamingTwice() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("sessions.groups.list") { _, _ in ["groups": [["name": "A"]]] }
        client.on("sessions.groups.defaults") { _, _ in ["defaults": []] }
        client.on("sessions.groups.rename") { _, _ in ["ok": true] }
        client.on("sessions.groups.update") { _, _ in throw MenusError("Try again") }
        let model = OpenClawGroupsManagerModel(client: client, onChanged: {})
        await model.load()
        model.beginEditing(try #require(model.groups.first))
        model.renameDraft = "B"
        model.cwdDraft = "/demo"
        await model.saveEdits()
        #expect(model.errorMessage != nil)
        #expect(model.editingGroup?.name == "B")
        #expect(model.cwdDraft == "/demo")
        client.on("sessions.groups.list") { _, _ in ["groups": [["name": "B"]]] }
        client.on("sessions.groups.update") { params, _ in
            #expect(params["name"] == "B")
            #expect(params["cwd"] == "/demo")
            return ["ok": true]
        }
        await model.saveEdits()
        #expect(model.editingGroup == nil)
        #expect(model.errorMessage == nil)
        #expect(client.recordedCalls.filter { $0.method == "sessions.groups.rename" }.count == 1)
    }

    @Test func groupedChatKeepsIdentityAndDefaults() {
        let key = UUID().uuidString
        let input: JSONValue = ["idempotency_key": .string(key), "category": "Work", "cwd": "/old"]
        let defaults: JSONValue = ["name": "Work", "cwd": "/demo", "worktree": true]
        let params = OpenClawGatewayClient.newSessionParams(profile: "otto", params: input, groupDefaults: defaults)
        #expect(params["key"]?.string == "agent:otto:hq-\(key.lowercased())")
        #expect(params["idempotencyKey"]?.string == key)
        #expect(params["category"] == "Work")
        #expect(params["cwd"] == "/demo")
        #expect(params["worktree"] == true)
    }

    @Test func commandsUseTextAliasesSkillsAndArgumentChoices() throws {
        var catalog = CommandsCatalog()
        catalog.openClaw = OpenClawCommands([
            ["name": "thinking", "textAliases": ["/think", "/t"], "category": "session",
             "args": [["name": "level", "choices": [["value": "high", "label": "High"], ["value": "off"]]]]],
            ["name": "agent-only", "scope": "native"],
            ["name": "report", "source": "skill", "description": "Prepare a report"],
            ["name": "stop"], ["name": "bad name"],
        ])
        let sections = SlashCatalog.sections(catalog)
        let rows = sections.flatMap(\.rows)
        #expect(rows.filter { $0.command == "/stop" }.count == 1)
        #expect(!rows.contains { ["/agent-only", "/bad name", "/yolo", "/help"].contains($0.command) })
        #expect(rows.contains { $0.command == "/report" && $0.skill })
        let think = try #require(rows.first { $0.command == "/think" })
        #expect(SlashCatalog.pickAction(think, catalog: catalog) == .insert)
        let options = ComposerDrawerModel.slashSections(text: "/think hi", catalog: catalog, catalogLoading: false,
                                                       isBotChat: false, remote: nil, recent: [])
        #expect(options?.first?.rows.first?.action == .option(prefix: "/think ", text: "high"))
        #expect(catalog.openClaw?.options(for: "/t of")?.items.first?.text == "off")
    }
}
