// Authority compression follows Desktop's canonical-protocol.ts: the raw slash argument is payload.focus.
// The owner parses here [N] and --preview/--dry-run; do not turn those into a literal focus topic locally.
// Contract: gateway/session_mutation_compress.py and persistence/sqlite/authority/_mutation_publish.py.
import Foundation

nonisolated enum CompressMutation {
    private static let pending = Locked<[String: SessionWrite.Identity]>([:])

    static func resetPending() { pending.mutate { $0.removeAll() } }

    static func send(_ client: any GatewayClient, sessionId: String, profile: String?, argument: String) async throws -> JSONValue {
        var scope: [String: JSONValue] = ["session_id": .string(sessionId), "omit_messages": true]
        if let profile { scope["profile"] = .string(profile) }
        // As with branch, resume first: a continuation id resolves to the logical owner and cold history gets a policy.
        let resumed = try await client.call("session.resume", .object(scope), timeout: .seconds(20))
        let owner = resumed["session_id"]?.nonEmptyString ?? sessionId
        let key = [client.account.id, profile ?? "", owner, argument].joined(separator: "\u{1F}")
        let identity: SessionWrite.Identity
        if let kept = pending.value[key] {
            identity = kept
        } else {
            var revision = whole(resumed["revision"])
            var generation = whole(resumed["execution_generation"])
            if revision == nil || generation == nil,
               case .identity(let snapshot) = try await SessionWrite.snapshot(client, id: owner, profile: profile) {
                revision = revision ?? snapshot.revision
                generation = generation ?? snapshot.generation
            }
            guard let revision, let generation else {
                throw MenusError("This chat isn’t ready to compress yet. Try again in a moment.")
            }
            identity = SessionWrite.Identity(requestId: UUID().uuidString.lowercased(), revision: revision, generation: generation)
            pending.mutate { $0[key] = identity }
        }
        var params: [String: JSONValue] = [
            "session_id": .string(owner), "request_id": .string(identity.requestId),
            "expected_revision": .number(Double(identity.revision)), "operation": "compress",
            "payload": argument.isEmpty ? [:] : ["focus": .string(argument)],
        ]
        if let generation = identity.generation { params["expected_generation"] = .number(Double(generation)) }
        if let profile { params["profile"] = .string(profile) }
        do {
            let answer = try await client.call("session.mutate", .object(params), timeout: SlashResults.compressTimeout)
            pending.mutate { $0[key] = nil }
            return answer
        } catch let error as RPCError where error.isTimeout || error.isConnectionLost {
            // Unknown outcome: an explicit retry replays the same receipt, not another summarization.
            throw error
        } catch {
            pending.mutate { $0[key] = nil }
            // Unlike a value pick, compression is snapshot-derived. A fence refusal asks the user to try again.
            throw error
        }
    }

    private static func whole(_ value: JSONValue?) -> Int? {
        guard case .number(let n)? = value, n >= 0, n.rounded() == n, n < 9.007e15 else { return nil }
        return Int(n)
    }
}
