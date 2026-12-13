// Authority rename is metadata-only: a revision fence, not a legacy session.title call.
import Foundation

nonisolated enum TitleMutation {
    private struct Scope: Hashable, Sendable {
        let account: String
        let profile: String?
        let owner: String
    }
    private struct Pending: Sendable {
        let title: String
        let identity: SessionWrite.Identity
    }

    private static let pending = Locked<[Scope: Pending]>([:])

    static func send(_ client: any GatewayClient, session: String, profile: String?, title: String) async throws -> JSONValue {
        var scope: [String: JSONValue] = ["session_id": .string(session), "omit_messages": true]
        if let profile { scope["profile"] = .string(profile) }
        let resumed = try await client.call("session.resume", .object(scope), timeout: .seconds(20))
        let owner = resumed["session_id"]?.nonEmptyString ?? session
        let key = Scope(account: client.account.id, profile: profile, owner: owner)
        let identity: SessionWrite.Identity
        if let kept = pending.value[key], kept.title == title {
            identity = kept.identity
        } else if let revision = whole(resumed["revision"]) {
            identity = SessionWrite.Identity(requestId: UUID().uuidString.lowercased(), revision: revision, generation: nil)
        } else if case .identity(let snapshot) = try await SessionWrite.snapshot(client, id: owner, profile: profile) {
            identity = snapshot
        } else {
            throw MenusError("This chat isn’t ready to rename yet. Try again in a moment.")
        }
        // A different rename supersedes the previous retry, even when the user later
        // changes back to its title. A late response cannot consume a newer retry.
        pending.mutate { $0[key] = Pending(title: title, identity: identity) }
        func clearPending() {
            pending.mutate { if $0[key]?.identity.requestId == identity.requestId { $0[key] = nil } }
        }
        var params: [String: JSONValue] = [
            "session_id": .string(owner), "request_id": .string(identity.requestId),
            "expected_revision": .number(Double(identity.revision)), "operation": "rename",
            "payload": ["title": .string(title)],
        ]
        if let profile { params["profile"] = .string(profile) }
        do {
            let receipt = try await client.call("session.mutate", .object(params), timeout: .seconds(30))
            clearPending()
            return receipt
        } catch let error as RPCError where error.isTimeout || error.isConnectionLost {
            // Retry the same intent and fence after an uncertain outcome, never apply it a second time.
            throw error
        } catch {
            clearPending()
            throw error
        }
    }

    private static func whole(_ value: JSONValue?) -> Int? {
        guard case .number(let n)? = value, n >= 0, n.rounded() == n, n < 9.007e15 else { return nil }
        return Int(n)
    }
}
