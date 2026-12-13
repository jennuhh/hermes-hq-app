import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Menus · compression on the session authority", .serialized)
struct CompressMutationTests {
    func fixture(fences: Bool = true) -> MenusFixtureChat {
        CompressMutation.resetPending()
        let f = MenusFixtureChat()
        f.client.setReady(BranchMutationTests.authorityReady)
        f.script.on("session.resume") { _, attempt in
            var result: [String: JSONValue] = ["session_id": "local-compress-owner", "stored_session_id": "compress-tip",
                "info": ["usage": ["input": 21000, "output": 10, "total": 21010, "context_used": 21000, "context_max": 400000]]]
            if fences {
                result["revision"] = .number(Double(attempt == 1 ? 4 : 5))
                result["execution_generation"] = .number(Double(attempt == 1 ? 2 : 3))
            }
            return .object(result)
        }
        f.script.on("session.mutate") { p, _ in
            ["session_id": p["session_id"] ?? "", "operation": "compress", "revision": 5, "execution_generation": 3,
             "target_session_id": "compress-tip", "previous_target_session_id": "compress-old-tip", "message_count": 12,
             "summary": ["headline": "Compressed: 52 → 12 messages", "token_line": "Approx request size: ~187,000 → ~21,000 tokens"]]
        }
        return f
    }

    func output(_ f: MenusFixtureChat) -> String { f.session.messages.map(\.plainText).joined(separator: "\n") }

    @Test(arguments: ["/compress", "/compact", "/compress focus x", "/compact here 5", "/compress here"])
    func rawArgumentsAndFences(command: String) async throws {
        let f = fixture()
        await f.session.performSlash(command, recordInput: true)
        let sent = try #require(f.params("session.mutate").first)
        let argument = SlashCommand.parse(command).1
        #expect(sent["session_id"] == "local-compress-owner")
        #expect(sent["profile"] == "default")
        #expect(sent["operation"] == "compress")
        #expect(sent["payload"] == (argument.isEmpty ? [:] : ["focus": .string(argument)]))
        #expect(sent["expected_revision"] == 4 && sent["expected_generation"] == 2)
        #expect(UUID(uuidString: sent["request_id"]?.string ?? "") != nil)
        #expect(f.params("session.compress").isEmpty)
        #expect(f.params("slash.exec").isEmpty && f.params("session.command").isEmpty && f.params("command.dispatch").isEmpty)
        #expect(output(f).contains("Compressed: 52 → 12 messages\nApprox request size: ~187,000 → ~21,000 tokens"))
        #expect(f.session.menus.usage?.contextUsed == 21000)
        #expect(f.session.runtimeSessionId == "local-compress-owner")
        #expect(f.session.readSessionId == "compress-tip")
        #expect(!f.session.menus.compressing)
    }

    @Test(arguments: ["--preview", "--dry-run"])
    func previewIsReadOnly(flag: String) async throws {
        let f = fixture()
        let before = f.session.readSessionId
        f.script.on("session.mutate") { _, _ in
            ["session_id": "local-compress-owner", "operation": "compress", "status": "preview",
             "lines": ["Preview — no changes made.", "Would compress 30 messages."]]
        }
        await f.session.performSlash("/compact here 5 \(flag)", recordInput: true)
        #expect(f.params("session.mutate").first?["payload"] == ["focus": .string("here 5 \(flag)")])
        #expect(output(f).contains("Preview — no changes made.\nWould compress 30 messages."))
        #expect(f.params("session.resume").count == 1, "no post-commit refresh for a read-only report")
        #expect(f.session.readSessionId == before && f.session.menus.usage == nil)
    }

    @Test func snapshotFallback() async {
        let f = fixture(fences: false)
        f.client.onRest { path, _ in
            #expect(path == "/api/sessions/local-compress-owner/mutation-snapshot")
            return encodeJSON(["exists": true, "runtime_revision": 8, "runtime_generation": 6])
        }
        await f.session.performSlash("/compress", recordInput: true)
        #expect(f.params("session.mutate").first?["expected_revision"] == 8)
        #expect(f.params("session.mutate").first?["expected_generation"] == 6)
    }

    @Test(arguments: ["session_busy", "revision_conflict", "stale_generation", "unsupported_compress_options", "permission_denied", "missing"])
    func refusalsNeverRunCommand(reason: String) async {
        let f = fixture()
        let error = RPCError(code: reason == "missing" ? -32601 : 4001, message: reason, data: ["reason": .string(reason)])
        f.script.on("session.mutate") { _, _ in throw error }
        await f.session.performSlash("/compress --aggressive", recordInput: true)
        #expect(output(f).contains(SlashResults.compressError(error)))
        #expect(f.params("session.mutate").count == 1)
        #expect(f.params("session.compress").isEmpty && f.params("slash.exec").isEmpty && f.params("session.command").isEmpty)
        #expect(f.params("command.dispatch").isEmpty && !f.session.menus.compressing)
    }

    @Test func lostReceiptReusesIdentity() async {
        let f = fixture()
        f.script.on("session.mutate") { _, attempt in
            if attempt == 1 { throw RPCError.timedOut("session.mutate", after: SlashResults.compressTimeout) }
            return ["session_id": "local-compress-owner", "operation": "compress", "summary": ["headline": "Compressed context"]]
        }
        await f.session.performSlash("/compress", recordInput: true)
        await f.session.performSlash("/compact", recordInput: true)
        let sent = f.params("session.mutate")
        #expect(sent.count == 2 && sent[0] == sent[1])
        #expect(output(f).contains(SlashResults.compressTimedOut))
    }

    @Test func refreshFailureKeepsCommittedReceiptAndTip() async {
        let f = fixture()
        f.script.on("session.resume") { _, attempt in
            if attempt > 1 { throw RPCError.timedOut("session.resume", after: .seconds(20)) }
            return ["session_id": "local-compress-owner", "revision": 4, "execution_generation": 2]
        }
        await f.session.performSlash("/compress", recordInput: true)
        #expect(output(f).contains("Compressed: 52 → 12 messages"))
        #expect(f.session.runtimeSessionId == "local-compress-owner", "the receipt binds the owner even when refresh fails")
        #expect(f.session.readSessionId == "compress-tip")
        #expect(f.params("session.mutate").count == 1)
    }

    @Test func missingFencesRefusesBeforeMutation() async {
        let f = fixture(fences: false)
        await f.session.performSlash("/compress", recordInput: true)
        #expect(output(f).contains("This chat isn’t ready to compress yet. Try again in a moment."))
        #expect(f.params("session.mutate").isEmpty && f.params("slash.exec").isEmpty)
    }

    @Test func namedErrorsUsePlainWords() {
        #expect(SlashResults.compressError(RPCError(code: 4001, message: "refused", data: ["reason": "session_busy"])) == SlashResults.compressWait)
        #expect(SlashResults.compressError(RPCError(code: 4001, message: "refused", data: ["reason": "revision_conflict"])) == "This chat changed while compressing. Try again.")
        #expect(SlashResults.compressError(RPCError(code: 4001, message: "unsupported_compress_options", data: nil))
            == "Couldn’t compress: these options aren’t supported by your gateway. Use /compress here [N] instead.")
    }

    @Test func receiptUsageFallback() async {
        let f = fixture()
        f.script.on("session.resume") { _, _ in ["session_id": "local-compress-owner", "revision": 4, "execution_generation": 2] }
        f.script.on("session.mutate") { _, _ in
            ["session_id": "local-compress-owner", "summary": ["headline": "Compressed context"],
             "usage": ["context_used": 9000, "context_max": 400000]]
        }
        await f.session.performSlash("/compress", recordInput: true)
        #expect(f.session.menus.usage?.contextUsed == 9000)
    }

    @Test func guardsAndConcurrentCompression() async {
        let f = fixture()
        f.session.turn.busy = true
        await f.session.performSlash("/compress", recordInput: true)
        #expect(output(f).contains(SlashResults.compressWait))
        #expect(f.params("session.mutate").isEmpty)
        f.session.turn.busy = false
        let gate = MenusGate()
        f.script.on("session.mutate") { _, _ in await gate.wait(); return ["status": "noop", "summary": ["noop": true, "headline": "Nothing to compress."]] }
        let first = Task { await f.session.performSlash("/compress", recordInput: true) }
        #expect(await waitUntil { !f.client.calls("session.mutate").isEmpty })
        await f.session.performSlash("/compact", recordInput: true)
        #expect(f.params("session.mutate").count == 1 && f.session.menus.compressing)
        gate.release()
        await first.value
        #expect(!f.session.menus.compressing)
    }

    @Test func readyArrivesDuringLegacyCall() async {
        let f = fixture()
        f.client.setReady([:])
        f.script.on("session.compress") { _, _ in
            f.client.setReady(BranchMutationTests.authorityReady)
            throw RPCError(code: -32601, message: "unknown_method", data: nil)
        }
        await f.session.performSlash("/compact focus x", recordInput: true)
        #expect(f.params("session.mutate").first?["payload"] == ["focus": "focus x"])
        #expect(f.params("slash.exec").isEmpty)
    }
}
