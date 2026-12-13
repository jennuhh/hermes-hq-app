import Foundation

extension LiveChatSession {
    /// Typed /steer uses the correction bubble's existing seal/unseal path, but never session.redirect:
    /// redirect's queued response means a new turn; steer's queued response joins the running reply.
    func slashAuthoritySteer(_ text: String, shown: String?) async {
        guard !text.isEmpty else {
            appendSlashRow(command: shown, output: "Use /steer TEXT to guide the current reply.")
            return
        }
        guard isRunning else {
            // Desktop keeps idle /steer words as a normal next prompt, not an executor command.
            queuesNextSend = true
            send(text)
            appendSlashRow(command: shown, output: "No reply was running. Sent your words as the next message.")
            return
        }
        guard let session = runtimeSessionId, let generation = activeExecutionGeneration, generation > 0,
              !turn.interrupted, !turn.stopTerminalPending, !turn.submitHeld, !chatGone,
              !serverQueueHeld, prompts.isEmpty else {
            appendSlashRow(command: shown, output: "Couldn’t identify the running reply. Your update wasn’t sent.\n\n/steer \(text)")
            return
        }
        let steer = beginSteer(shown: text)
        // Pin the generation before the first suspension. A stale runtime must never
        // be rebound and retried against a different reply by sessionCall.
        var params: [String: JSONValue] = [
            "session_id": .string(session), "execution_generation": .number(Double(generation)), "text": .string(text),
        ]
        if let profileParam { params["profile"] = .string(profileParam) }
        let outcome: ReplySteerOutcome
        do {
            let result = try await client.call("session.steer", .object(params), timeout: .seconds(20))
            switch result["status"]?.string {
            case "queued", "redirected": outcome = .redirected
            default: outcome = result["delivered"]?.bool == false ? .failed : .unconfirmed
            }
        } catch let error as RPCError where error.code == 4001 || error.isNotConnected {
            outcome = .failed
        } catch {
            outcome = .unconfirmed
        }
        // Use the same correction boundaries and Check action as typed steering.
        switch applySteerOutcome(outcome, to: steer) {
        case .redirected:
            appendSlashRow(command: shown, output: "Steered next tool call.")
        case .failed:
            appendSlashRow(command: shown, output: "This reply didn’t accept the update. Your update wasn’t sent.\n\n/steer \(text)")
        case .unconfirmed, .nextTurn:
            appendSlashRow(command: shown, output: "Couldn’t confirm steering. Check the message before trying again.")
        }
    }
}
