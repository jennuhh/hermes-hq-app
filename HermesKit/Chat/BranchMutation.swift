// [authority] Branching a chat on a gateway-hosted Hermes's session authority: the owner blocks legacy
// `session.branch` and `session.branch_stored` (`-32601 unknown_method`, `tui_gateway/ws_legacy_fallback.py`) because
// legacy branching mints a child without a local policy receipt. A branch on the authority is the revision- and
// generation-fenced
//
//     session.mutate {session_id, request_id, expected_revision, expected_generation, operation: "branch",
//                     payload: {[through_message_id, title]}}
//
// (Hermes desktop's `canonical-protocol.ts` `BRANCH_METHODS` / `branchBoundary`). The parent is resumed first with
// `omit_messages: true` so a compressed continuation segment resolves to its logical owner and a cold legacy session
// gets its local policy receipt; `revision` and `execution_generation` come off that snapshot (falling back to
// `GET /api/sessions/{id}/mutation-snapshot` if omitted). A lost reply keeps its identity (`request_id`, fences) so
// Try Again replays the same receipt instead of creating a duplicate branch; a fence conflict (`revision_conflict` /
// `stale_generation`) retries once at the fences the refusal names.

import Foundation

nonisolated enum BranchMutation {
    /// This socket's `gateway.ready` named the session authority: branch straight through `session.mutate`.
    static func isAuthority(_ client: any GatewayClient) -> Bool {
        client.latestReady?["session_authority"]?.bool == true
    }

    /// JSON-RPC refusal that the backend does not serve the legacy branch verb.
    static func isMissingMethod(_ error: RPCError) -> Bool {
        error.code == -32601
            || error.message.localizedCaseInsensitiveContains("method not found")
            || error.message.localizedCaseInsensitiveContains("unknown method")
    }

    /// Pending identities whose answer never arrived (timeout / lost connection), keyed by account, profile, parent
    /// owner id, boundary row id, and optional title.
    private static let pending = Locked<[String: SessionWrite.Identity]>([:])

    /// Clear any cached pending branch identity (tests).
    static func resetPending() { pending.mutate { $0.removeAll() } }

    /// Branches `sessionId` (whole chat when `throughMessageId == nil`, or through durable DB row `throughMessageId`)
    /// via canonical `session.mutate {operation: "branch"}`.
    static func send(_ client: any GatewayClient, sessionId: String, profile: String?,
                     throughMessageId: Int? = nil, title: String? = nil,
                     timeout: Duration = .seconds(60)) async throws -> ChatBranchResult {
        var resumeParams: [String: JSONValue] = ["session_id": .string(sessionId), "omit_messages": true]
        if let profile { resumeParams["profile"] = .string(profile) }
        let resumed = try await client.call("session.resume", .object(resumeParams), timeout: .seconds(20))
        let ownerId = resumed["session_id"]?.nonEmptyString ?? sessionId

        var payload: [String: JSONValue] = [:]
        if let throughMessageId, throughMessageId > 0 {
            payload["through_message_id"] = .number(Double(throughMessageId))
        }
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanTitle, !cleanTitle.isEmpty {
            payload["title"] = .string(cleanTitle)
        }

        let key = pendingKey(client, profile: profile, ownerId: ownerId, throughMessageId: throughMessageId, title: cleanTitle)
        var fences: SessionWrite.Identity
        if let kept = pending.value[key] {
            fences = kept
        } else {
            fences = try await resolveFences(client, ownerId: ownerId, profile: profile, resumed: resumed)
            pending.mutate { $0[key] = fences }
        }

        for attempt in 0..<2 {
            var params: [String: JSONValue] = [
                "session_id": .string(ownerId),
                "request_id": .string(fences.requestId),
                "expected_revision": .number(Double(fences.revision)),
                "operation": "branch",
                "payload": .object(payload),
            ]
            if let generation = fences.generation {
                params["expected_generation"] = .number(Double(generation))
            }
            if let profile { params["profile"] = .string(profile) }
            do {
                let answer = try await client.call("session.mutate", .object(params), timeout: timeout)
                pending.mutate { $0[key] = nil }
                // `session_id` in a `session.mutate` receipt is the PARENT; the new chat is `branched_session_id`.
                guard let childId = answer["branched_session_id"]?.nonEmptyString else {
                    AppLog.note("chat", "authority branch of \(AppLog.tag(ownerId)): answer had no branched_session_id")
                    throw MenusError("Hermes answered the branch in a shape this app doesn't read.")
                }
                return ChatBranchResult(storedId: childId, runtimeId: childId)
            } catch let error as RPCError where error.isTimeout || error.isConnectionLost {
                // Outcome unknown: keep `pending[key]` so Try Again replays the same `request_id` and fences.
                throw error
            } catch let error as RPCError where attempt == 0 && ModelMutation.isFenceRefusal(error) {
                pending.mutate { $0[key] = nil }
                fences = try await updatedFences(after: error, current: fences, client: client, ownerId: ownerId, profile: profile)
                pending.mutate { $0[key] = fences }
                AppLog.trace("chat", "authority branch of \(AppLog.tag(ownerId)): \(error.message), sent again at revision \(fences.revision)")
            } catch let error as RPCError {
                pending.mutate { $0[key] = nil }
                throw error
            } catch {
                throw error
            }
        }
        throw RPCError(code: 4001, message: "revision_conflict", data: nil)
    }

    private static func resolveFences(_ client: any GatewayClient, ownerId: String, profile: String?,
                                      resumed: JSONValue) async throws -> SessionWrite.Identity {
        var revision = whole(resumed["revision"])
        var generation = whole(resumed["execution_generation"])
        if revision == nil || generation == nil,
           case .identity(let snap) = try await SessionWrite.snapshot(client, id: ownerId, profile: profile) {
            revision = revision ?? snap.revision
            generation = generation ?? snap.generation
        }
        guard let revision, let generation else {
            throw MenusError("This chat isn’t ready to branch yet. Try again in a moment.")
        }
        return SessionWrite.Identity(requestId: UUID().uuidString.lowercased(), revision: revision, generation: generation)
    }

    private static func updatedFences(after error: RPCError, current: SessionWrite.Identity,
                                      client: any GatewayClient, ownerId: String, profile: String?) async throws -> SessionWrite.Identity {
        if let revision = whole(error.data?["revision"]) {
            let generation = whole(error.data?["execution_generation"]) ?? current.generation
            return SessionWrite.Identity(requestId: UUID().uuidString.lowercased(), revision: revision, generation: generation)
        }
        if case .identity(let snap) = try await SessionWrite.snapshot(client, id: ownerId, profile: profile),
           let generation = snap.generation {
            return SessionWrite.Identity(requestId: UUID().uuidString.lowercased(), revision: snap.revision, generation: generation)
        }
        throw error
    }

    private static func whole(_ value: JSONValue?) -> Int? {
        guard case .number(let n)? = value, n >= 0, n.rounded() == n, n < 9.007e15 else { return nil }
        return Int(n)
    }

    private static func pendingKey(_ client: any GatewayClient, profile: String?, ownerId: String,
                                   throughMessageId: Int?, title: String?) -> String {
        [client.account.id, profile ?? "", ownerId, throughMessageId.map(String.init) ?? "all", title ?? ""]
            .joined(separator: "\u{1F}")
    }
}
