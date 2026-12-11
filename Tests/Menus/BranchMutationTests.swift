// [authority] Branching a chat on a gateway-hosted Hermes's session authority: the owner blocks legacy
// `session.branch` and `session.branch_stored` (-32601 unknown_method). Branches travel as revision- and
// generation-fenced `session.mutate {operation: "branch"}` with optional `through_message_id`.

import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Menus · branching on the session authority", .serialized)
struct BranchMutationTests {
    nonisolated static let authorityReady: JSONValue = ["heartbeat": true, "replay_epoch": "fixture-epoch", "session_authority": true]

    func fixture(authority: Bool = true, ownerId: String = "local-parent-01", revision: Int = 4, generation: Int = 2,
                 omitResumeFences: Bool = false) -> MenusFixtureChat {
        BranchMutation.resetPending()
        let f = MenusFixtureChat()
        if authority { f.client.setReady(Self.authorityReady) }
        f.script.on("session.resume") { _, _ in
            var answer: [String: JSONValue] = [
                "session_id": .string(ownerId),
                "stored_session_id": .string(ownerId),
                "info": ["model": "claude-sonnet-5", "provider": "anthropic"],
            ]
            if !omitResumeFences {
                answer["revision"] = .number(Double(revision))
                answer["execution_generation"] = .number(Double(generation))
            }
            return .object(answer)
        }
        f.client.onRest { path, _ in
            guard path.hasSuffix("/mutation-snapshot") else { return Data("{}".utf8) }
            return encodeJSON(["session_id": .string(ownerId), "exists": true,
                               "runtime_revision": .number(Double(revision)),
                               "runtime_generation": .number(Double(generation))])
        }
        return f
    }

    @Test func messageBranchSendsThroughMessageIdAndUsesBranchedSessionId() async throws {
        let f = fixture(ownerId: "local-parent-01", revision: 7, generation: 3)
        // Folded assistant bubble spanning rows 11 (tool call), 12 (tool result), and 13 (final answer).
        let user = ChatMessage(id: "stored-row-10-user", role: .user, parts: [.text("Plan a trip")], timestamp: Date(), rowId: 10)
        let reply = ChatMessage(id: "stored-row-11-assistant", role: .assistant, parts: [.text("Here is a plan.")], timestamp: Date(), rowId: 11)
        var meta = MessageMeta()
        meta.firstRowId = 11
        meta.lastRowId = 13
        f.session.messages = [user, reply]
        f.session.metaById[reply.id] = meta
        f.session.rebuildIndex()
        f.session.hasOlder = true // must not need a full REST transcript fetch on the authority

        f.script.on("session.mutate") { p, _ in
            // Real authority returns parent `session_id` alongside the new `branched_session_id`.
            ["session_id": p["session_id"] ?? "", "operation": "branch", "revision": 8,
             "branched_session_id": "local-child-99", "copied_messages": 4]
        }

        let result = try await f.session.branch(fromMessage: reply.id)
        #expect(result == ChatBranchResult(storedId: "local-child-99", runtimeId: "local-child-99"))
        #expect(f.params("session.branch").isEmpty, "legacy session.branch is never sent to an authority")
        let sent = try #require(f.params("session.mutate").first)
        #expect(sent["session_id"] == "local-parent-01")
        #expect(sent["profile"] == "default")
        #expect(sent["operation"] == "branch")
        #expect(sent["expected_revision"]?.int == 7)
        #expect(sent["expected_generation"]?.int == 3)
        #expect(sent["payload"] == ["through_message_id": 13], "uses highest folded row, not first row")
        #expect(UUID(uuidString: sent["request_id"]?.string ?? "") != nil)
    }

    @Test func wholeChatBranchOnAuthorityUsesSessionMutateWithoutCreateFallback() async throws {
        let f = fixture(ownerId: "local-parent-02", revision: 5, generation: 1)
        f.script.on("session.mutate") { p, _ in
            ["session_id": p["session_id"] ?? "", "operation": "branch", "revision": 6,
             "branched_session_id": "local-child-whole", "copied_messages": 10]
        }

        let result = try await f.session.branch(fromMessage: nil)
        #expect(result == ChatBranchResult(storedId: "local-child-whole", runtimeId: "local-child-whole"))
        #expect(f.params("session.branch_stored").isEmpty)
        #expect(f.params("session.create").isEmpty)
        let sent = try #require(f.params("session.mutate").first)
        #expect(sent["session_id"] == "local-parent-02")
        #expect(sent["operation"] == "branch")
        #expect(sent["payload"] == [:])
        #expect(sent["expected_revision"]?.int == 5 && sent["expected_generation"]?.int == 1)
    }

    @Test func missingMethodFallsBackToAuthorityOnceReadyArrives() async throws {
        // Starts with `latestReady == nil`, then gateway.ready advertises session_authority before -32601 returns.
        let f = fixture(authority: false, ownerId: "local-parent-cold", revision: 2, generation: 1)
        f.session.hasOlder = false
        f.session.messages = [
            ChatMessage(id: "stored-row-20-user", role: .user, parts: [.text("Hello")], timestamp: Date(), rowId: 20),
            ChatMessage(id: "stored-row-21-assistant", role: .assistant, parts: [.text("Hi")], timestamp: Date(), rowId: 21),
        ]
        f.session.rebuildIndex()
        f.client.onRest { path, _ in
            if path.hasSuffix("/mutation-snapshot") {
                return encodeJSON(["session_id": "local-parent-cold", "exists": true, "runtime_revision": 2, "runtime_generation": 1])
            }
            return Data(#"{"messages":[{"id":20,"role":"user","content":"Hello"},{"id":21,"role":"assistant","content":"Hi"}],"pagination":{"limit":500,"offset":0,"returned":2}}"#.utf8)
        }
        f.script.on("session.branch") { _, _ in
            f.client.setReady(Self.authorityReady)
            throw RPCError(code: -32601, message: "unknown method: session.branch — not available on this Hermes backend", data: nil)
        }
        f.script.on("session.mutate") { p, _ in
            ["session_id": p["session_id"] ?? "", "operation": "branch", "revision": 3,
             "branched_session_id": "local-child-cold", "copied_messages": 2]
        }

        let result = try await f.session.branch(fromMessage: "stored-row-21-assistant")
        #expect(result == ChatBranchResult(storedId: "local-child-cold", runtimeId: "local-child-cold"))
        #expect(f.params("session.mutate").first?["payload"] == ["through_message_id": 21])
    }

    @Test func wholeChatMissingMethodFallsBackToAuthorityInsteadOfCreate() async throws {
        let f = fixture(authority: false, ownerId: "local-parent-whole-cold", revision: 6, generation: 2)
        f.script.on("session.branch_stored") { _, _ in
            f.client.setReady(Self.authorityReady)
            throw RPCError(code: -32601, message: "unknown method: session.branch_stored — not available on this Hermes backend", data: nil)
        }
        f.script.on("session.mutate") { p, _ in
            ["session_id": p["session_id"] ?? "", "operation": "branch", "revision": 7,
             "branched_session_id": "local-child-whole-cold", "copied_messages": 5]
        }

        let result = try await f.session.branch(fromMessage: nil)
        #expect(result == ChatBranchResult(storedId: "local-child-whole-cold", runtimeId: "local-child-whole-cold"))
        #expect(f.params("session.create").isEmpty)
    }

    @Test func fenceConflictRetriesOnceAtFreshFencesWithNewRequestId() async throws {
        let f = fixture(ownerId: "local-parent-03", revision: 4, generation: 2)
        f.script.on("session.mutate") { p, attempt in
            if attempt == 1 {
                throw RPCError(code: 4001, message: "revision_conflict",
                               data: ["reason": "revision_conflict", "revision": 9, "execution_generation": 5])
            }
            return ["session_id": p["session_id"] ?? "", "operation": "branch", "revision": 10,
                    "branched_session_id": "local-child-retried", "copied_messages": 3]
        }

        let result = try await f.session.branch(fromMessage: nil)
        #expect(result.storedId == "local-child-retried")
        let calls = f.params("session.mutate")
        #expect(calls.count == 2)
        #expect(calls[0]["expected_revision"]?.int == 4 && calls[0]["expected_generation"]?.int == 2)
        #expect(calls[1]["expected_revision"]?.int == 9 && calls[1]["expected_generation"]?.int == 5)
        #expect(calls[0]["request_id"] != calls[1]["request_id"])
    }

    @Test func lostReplyReplaysSameRequestIdOnRetry() async throws {
        let f = fixture(ownerId: "local-parent-04", revision: 4, generation: 2)
        f.script.on("session.mutate") { p, attempt in
            if attempt == 1 { throw RPCError.timedOut("session.mutate", after: .seconds(60)) }
            return ["session_id": p["session_id"] ?? "", "operation": "branch", "revision": 5,
                    "branched_session_id": "local-child-replayed", "copied_messages": 3]
        }

        await #expect(throws: RPCError.self) { _ = try await f.session.branch(fromMessage: nil) }
        let retry = try await f.session.branch(fromMessage: nil)
        #expect(retry.storedId == "local-child-replayed")
        let calls = f.params("session.mutate")
        #expect(calls.count == 2)
        #expect(calls[0]["request_id"] == calls[1]["request_id"], "exact retry replays the durable receipt")
        #expect(calls[0]["expected_revision"] == calls[1]["expected_revision"])
        #expect(calls[0]["expected_generation"] == calls[1]["expected_generation"])
    }

    @Test func readsMutationSnapshotWhenResumeOmitsFences() async throws {
        let f = fixture(ownerId: "local-parent-05", revision: 11, generation: 4, omitResumeFences: true)
        f.script.on("session.mutate") { p, _ in
            ["session_id": p["session_id"] ?? "", "operation": "branch", "revision": 12,
             "branched_session_id": "local-child-snap", "copied_messages": 1]
        }

        let result = try await f.session.branch(fromMessage: nil)
        #expect(result.storedId == "local-child-snap")
        let sent = try #require(f.params("session.mutate").first)
        #expect(sent["expected_revision"]?.int == 11 && sent["expected_generation"]?.int == 4)
        #expect(f.client.restLog.contains { $0.path == "/api/sessions/local-parent-05/mutation-snapshot" })
    }

    @Test func unsavedMessageIsRefusedLocallyOnAuthority() async throws {
        let f = fixture(ownerId: "local-parent-06", revision: 4, generation: 2)
        let local = ChatMessage(id: "local-user-1", role: .user, parts: [.text("Unsaved")], timestamp: Date(), rowId: nil)
        f.session.messages = [local]
        f.session.rebuildIndex()

        await #expect(throws: MenusError("This message isn't saved on your gateway yet.")) {
            _ = try await f.session.branch(fromMessage: local.id)
        }
        #expect(f.params("session.mutate").isEmpty, "must never fall back to a whole-chat branch")
    }

    @Test func busyRefusalReadsInPlainWords() {
        let err = RPCError(code: 4001, message: "session busy", data: ["reason": "session_busy"])
        #expect(MenusError.text(err) == SessionWrite.busyWords)
        #expect(SessionActionText.reason(err) == SessionWrite.busyWords)
    }
}
