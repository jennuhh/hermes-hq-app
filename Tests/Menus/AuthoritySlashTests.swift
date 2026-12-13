import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Authority slash routes", .serialized)
struct AuthoritySlashTests {
    private func catalog(authority: Bool = true) -> CommandsCatalog {
        var c = CommandsCatalog(json: [
            "pairs": [["/agents", "Agents"], ["/config", "Config"], ["/history", "History"], ["/rollback", "Rollback"],
                      ["/backup", "Backup"], ["/palette", "Palette"], ["/logs", "Logs"], ["/mouse", "Mouse"],
                      ["/density", "Density"], ["/details", "Details"], ["/timestamps", "Timestamps"],
                      ["/steer", "Steer"], ["/title", "Title"], ["/skills", "Skills"], ["/usage", "Usage"],
                      ["/suggestions", "Suggestions"], ["/demo-skill", "Skill"], ["/quick", "Quick"],
                      ["/alias", "Alias"], ["/exec-demo", "Exec"], ["/plugin-demo", "Plugin"]],
            "canon": ["/s": "/steer", "/tasks": "/agents", "/suggest": "/suggestions"],
            "commands": ["/agents": ["slash_exec": false], "/config": ["slash_exec": false],
                         "/history": ["slash_exec": false], "/rollback": ["slash_exec": false],
                         "/backup": ["slash_exec": false, "desktop_subcommands": ["export", "import"]],
                         "/palette": ["slash_exec": false], "/timestamps": ["slash_exec": false],
                         "/steer": ["slash_exec": false], "/title": ["slash_exec": true],
                         "/skills": ["slash_exec": true, "desktop_subcommands": ["pending", "approve", "reject", "diff", "approval"]],
                         "/usage": ["slash_exec": true], "/suggestions": ["slash_exec": true],
                         "/plugin-demo": ["argument_mode": "text"]]
        ])
        c.sessionAuthority = authority
        return c
    }

    private func fixture(authority: Bool = true) -> MenusFixtureChat {
        let f = MenusFixtureChat()
        f.client.setReady(["session_authority": .bool(authority)])
        CommandsCatalogCache.shared.store(catalog(authority: authority), for: f.session.commandsCatalogKey, profile: "default")
        return f
    }

    @Test func menuKeepsDedicatedAndDynamicRoutes() {
        let c = catalog()
        #expect(CommandRevision(c) != CommandRevision(catalog(authority: false)))
        let names = SlashCatalog.sections(c).flatMap(\.rows).map(\.command)
        for name in ["/agents", "/config", "/history", "/rollback", "/backup", "/palette", "/logs", "/mouse", "/density", "/details", "/timestamps"] {
            #expect(!names.contains(name))
        }
        for name in ["/steer", "/title", "/skills", "/usage", "/demo-skill", "/quick", "/alias", "/exec-demo", "/plugin-demo"] {
            #expect(names.contains(name))
        }
        let old = SlashCatalog.sections(catalog(authority: false)).flatMap(\.rows).map(\.command)
        #expect(old.contains("/agents") && old.contains("/logs") && old.contains("/backup"))
    }

    @Test func completionsFilterCommandAndArgumentStages() {
        let c = catalog()
        let remote = ComposerDrawerModel.Answer(items: ["agents", "logs", "demo-skill", "plugin-demo"].map {
            ComposerDrawerModel.Item(text: $0, display: nil, meta: "", kind: nil)
        }, replaceFrom: 1)
        let names = ComposerDrawerModel.remoteCommandSections(remote, catalog: c, isBotChat: false).flatMap(\.rows).map(\.title)
        #expect(names == ["/demo-skill", "/plugin-demo"])
        for (text, options, expected) in [("/skills ", ["install", "pending", "diff"], ["pending", "diff"]),
                                          ("/usage ", ["reset"], []), ("/suggest ", ["accept", "dismiss"], [])] {
            let answer = ComposerDrawerModel.Answer(items: options.map {
                ComposerDrawerModel.Item(text: $0, display: nil, meta: "", kind: nil)
            }, replaceFrom: text.unicodeScalars.count)
            let rows = ComposerDrawerModel.slashSections(text: text, catalog: c, catalogLoading: false, isBotChat: false,
                                                         remote: answer, recent: [])?.flatMap(\.rows).map(\.title) ?? []
            #expect(rows == expected)
            let old = ComposerDrawerModel.slashSections(text: text, catalog: catalog(authority: false), catalogLoading: false,
                                                        isBotChat: false, remote: answer, recent: [])?.flatMap(\.rows).map(\.title)
            #expect(old == options)
        }
    }

    @Test func invocationGuardAndLegacyCompatibility() async {
        let blocked = ["/agents", "/tasks", "/backup export", "/palette", "/logs", "/mouse", "/density", "/details",
                       "/timestamps", "/skills install demo", "/usage reset --force", "/suggest accept demo"]
        let f = fixture()
        for command in blocked { await f.session.performSlash(command, recordInput: true) }
        #expect(f.client.calls("slash.exec").isEmpty)
        #expect(f.client.calls("command.dispatch").isEmpty)
        #expect(f.session.messages.count == blocked.count)
        f.script.on("slash.exec") { _, _ in ["output": "ok"] }
        for command in ["/skills pending", "/usage", "/suggestions", "/demo-skill", "/quick", "/alias", "/exec-demo", "/plugin-demo"] {
            await f.session.performSlash(command, recordInput: true)
        }
        #expect(f.client.calls("slash.exec").count == 8)
        let old = fixture(authority: false)
        old.script.on("slash.exec") { _, _ in ["output": "legacy"] }
        for command in blocked + ["/steer words", "/s words"] { await old.session.performSlash(command, recordInput: true) }
        #expect(old.client.calls("slash.exec").count == blocked.count + 2)
        #expect(old.client.calls("session.steer").isEmpty)
    }

    @Test func coldInvocationDiscoversPermissionWithoutDelayingLocalControls() async {
        let f = MenusFixtureChat()
        f.client.setReady(["session_authority": true])
        var opened = false
        f.session.slashHooks.openCommands = { opened = true }
        await f.session.performSlash("/help", recordInput: true)
        #expect(opened && f.client.calls("commands.catalog").isEmpty)
        f.script.on("commands.catalog") { _, _ in ["commands": ["/config": ["slash_exec": false]]] }
        await f.session.performSlash("/config", recordInput: true)
        #expect(f.client.calls("commands.catalog").count == 1)
        #expect(f.client.calls("slash.exec").isEmpty && f.client.calls("command.dispatch").isEmpty)
    }

    @Test func titleMutationAndBotGuard() async throws {
        let f = fixture()
        f.script.on("session.resume") { _, _ in ["session_id": "owner-demo", "revision": 17, "execution_generation": 3] }
        f.script.on("session.mutate") { _, _ in ["status": "committed", "title": "New title"] }
        await f.session.performSlash("/title New title", recordInput: true)
        let sent = try #require(f.params("session.mutate").first)
        #expect(sent["session_id"] == "owner-demo")
        #expect(sent["operation"] == "rename")
        #expect(sent["payload"] == ["title": "New title"])
        #expect(sent["expected_revision"] == 17)
        #expect(sent["profile"] == "default")
        #expect(UUID(uuidString: sent["request_id"]?.string ?? "") != nil)
        #expect(f.session.title == "New title")
        #expect(f.client.calls("session.title").isEmpty)
        f.session.menus.isBotChat = true
        await f.session.performSlash("/title forbidden", recordInput: true)
        #expect(f.client.calls("session.mutate").count == 1)
        let old = fixture(authority: false)
        old.script.on("session.title") { p, _ in ["title": p["title"] ?? ""] }
        await old.session.performSlash("/title Old path", recordInput: true)
        #expect(old.params("session.title").first?["title"] == "Old path")
        #expect(old.client.calls("session.mutate").isEmpty)
    }

    @Test func titleSnapshotFallbackAndUncertainRetry() async throws {
        let f = fixture()
        f.client.onRest { _, _ in Data(#"{"exists":true,"runtime_revision":23}"#.utf8) }
        f.script.on("session.mutate") { _, attempt in
            if attempt == 1 { throw RPCError.connectionLost("session.mutate") }
            return ["status": "committed", "title": "Retry title"]
        }
        await f.session.performSlash("/title Retry title", recordInput: true)
        await f.session.performSlash("/title Retry title", recordInput: true)
        let sent = f.params("session.mutate")
        #expect(sent.count == 2)
        #expect(sent.first?["expected_revision"] == 23)
        #expect(sent.first == sent.last)
    }

    @Test func newTitleSupersedesAnyUncertainRename() async {
        let f = fixture()
        f.script.on("session.resume") { _, attempt in ["session_id": "title-demo", "revision": .number(Double(attempt))] }
        f.script.on("session.mutate") { _, attempt in
            if attempt == 1 { throw RPCError.connectionLost("session.mutate") }
            return ["status": "committed"]
        }
        for text in ["First", "Second", "First"] {
            await f.session.performSlash("/title " + text, recordInput: true)
        }
        let calls = f.params("session.mutate")
        #expect(calls.count == 3)
        #expect(calls.first?["request_id"] != calls.last?["request_id"])
        #expect(calls.last?["expected_revision"] == 3)
    }

    @Test func lostSteeringReceiptKeepsCorrectionInsideTheOriginalTurn() async throws {
        let f = fixture()
        f.session.turn.busy = true
        f.session.activeExecutionGeneration = 3
        f.script.on("session.steer") { _, _ in throw RPCError.connectionLost("session.steer") }
        await f.session.performSlash("/s update", recordInput: true)
        let correction = try #require(f.session.messages.first(where: { $0.role == .user }))
        #expect(f.session.turn.correctionIds.contains(correction.id))
        #expect(!correction.isPending)
        #expect(correction.error == LiveChatSession.unconfirmedMark)
        #expect(f.params("session.steer").count == 1 && f.params("prompt.submit").isEmpty)
    }

    @Test func steeringNeverRebindsToAnotherRunningReply() async {
        let f = fixture()
        f.session.turn.busy = true
        await f.session.performSlash("/s first", recordInput: true)
        #expect(f.client.calls("session.steer").isEmpty)
        f.session.activeExecutionGeneration = 7
        f.script.on("session.steer") { _, _ in throw RPCError(code: 4001, message: "stale_generation", data: nil) }
        await f.session.performSlash("/steer second", recordInput: true)
        #expect(f.params("session.steer").map { $0["execution_generation"] } == [7])
        #expect(f.client.calls("session.resume").isEmpty)
        #expect(f.client.calls("prompt.submit").isEmpty)
        #expect(f.session.turn.correctionIds.isEmpty)
        #expect(f.session.messages.last?.plainText.contains("/steer second") == true)
    }

    @Test func steerRunningAliasesAndIdlePrompt() async throws {
        let f = fixture()
        f.session.turn.busy = true
        f.session.activeExecutionGeneration = 7
        f.script.on("session.steer") { _, _ in ["status": "queued"] }
        for command in ["/steer Keep it brief", "/s Add examples"] { await f.session.performSlash(command, recordInput: true) }
        let calls = f.params("session.steer")
        #expect(calls.count == 2)
        #expect(calls.first == ["session_id": .string(f.rid1), "profile": "default", "text": "Keep it brief", "execution_generation": 7])
        // FakeGatewayClient records pre-wire calls. Exercise the same boundary used by GatewayConnection.
        let wire = AuthorityWire.adapt("session.steer", .object(try #require(calls.last)), authority: true, generation: 9)
        #expect(wire.params == ["session_id": .string(f.rid1), "profile": "default", "text": "Add examples", "execution_generation": 7])
        #expect(f.client.calls("session.redirect").isEmpty && f.client.calls("slash.exec").isEmpty)
        #expect(f.session.queuedMessages.isEmpty)
        await f.session.performSlash("/steer   ", recordInput: true)
        #expect(f.client.calls("session.steer").count == 2)
        let idle = fixture()
        idle.script.on("prompt.submit") { _, _ in ["status": "streaming"] }
        await idle.session.performSlash("/s Next question", recordInput: true)
        #expect(await waitUntil { !idle.client.calls("prompt.submit").isEmpty })
        #expect(idle.params("prompt.submit").first?["text"] == "Next question")
        #expect(idle.client.calls("session.steer").isEmpty && idle.client.calls("slash.exec").isEmpty)
    }
}
