// Protocol v4's chat stream can alternate incremental text and complete snapshots.
// Keep their state with the run, separate from the lifetime of any particular chat screen.

import Foundation
import UniformTypeIdentifiers

nonisolated struct OpenClawChatRuns {
    private struct Run {
        var session: String
        var started = false
        var text = ""
        var taggedText: String?
        var lastSequence: Int?
        var startedAt: Double?

        mutating func delta(_ event: JSONValue) -> Update? {
            let replace = event["replace"]?.bool == true
            let chunk = event["deltaText"]?.string
            // A v4 delta may carry both a suffix and the full message. A dropped frame
            // makes the suffix insufficient, so use the snapshot whenever it is present.
            let raw: String
            if replace, let chunk {
                raw = chunk
            } else if let snapshot = OpenClawTranslation.replyContent(event["message"]), !snapshot.isEmpty {
                raw = snapshot
            } else if let chunk, !chunk.isEmpty {
                if taggedText == nil, !chunk.contains("[") {
                    text.append(chunk)
                    return Update(type: "message.delta", payload: ["text": .string(chunk)])
                }
                raw = (taggedText ?? text) + chunk
            } else if replace {
                raw = ""
            } else {
                return nil
            }

            taggedText = raw.contains("[[") || raw.hasSuffix("[") ? raw : nil
            let full = taggedText == nil ? raw : OpenClawTranslation.streamingText(raw)
            guard full != text else { return nil }
            defer { text = full }
            if full.hasPrefix(text) {
                let suffix = String(full.dropFirst(text.count))
                return Update(type: "message.delta", payload: ["text": .string(suffix)])
            }
            return Update(type: "message.delta", payload: ["text": .string(full), "openclaw_replace": true])
        }
    }

    struct Update {
        var type: String
        var payload: JSONValue = [:]
    }

    private var runs: [String: Run] = [:]
    private(set) var active: [String: String] = [:]
    // A fast reply can finish before the task awaiting chat.send resumes. Its late ack, or a
    // duplicate final on a reconnect, must never reopen it and steal the next Stop.
    private var finished: [String] = []

    func session(for runID: String) -> String? { runs[runID]?.session }

    mutating func acknowledge(_ runID: String, session: String) {
        guard !runID.isEmpty, runs[runID] == nil, !finished.contains(runID) else { return }
        runs[runID] = Run(session: session)
        active[session] = runID
    }

    /// chat.history owns the active-run state on v4. Resume from the same text we
    /// graft into the transcript so the next full-frame delta adds only its suffix.
    mutating func restore(_ history: JSONValue?, session: String) -> JSONValue {
        if let current = history?["runId"]?.nonEmptyString, !finished.contains(current) {
            if let previous = active[session], previous != current { runs[previous] = nil }
            var run = runs[current] ?? Run(session: session)
            if let raw = history?["text"]?.nonEmptyString {
                let shown = OpenClawTranslation.streamingText(raw)
                if shown.hasPrefix(run.text) {
                    run.text = shown
                    run.taggedText = raw == shown ? nil : raw
                }
            }
            run.started = true
            run.startedAt = OpenClawTranslation.unixSeconds(history?["startedAt"]) ?? run.startedAt
            runs[current] = run
            active[session] = current
        } else if history?["hasActiveRun"]?.bool == false, let previous = active.removeValue(forKey: session) {
            runs[previous] = nil
        }
        guard let current = active[session], let run = runs[current] else { return ["running": false] }
        var fields: [String: JSONValue] = ["running": true]
        if !run.text.isEmpty { fields["inflight"] = ["assistant": .string(run.text)] }
        if let startedAt = run.startedAt { fields["turn_started_at"] = .number(startedAt) }
        return .object(fields)
    }

    mutating func receive(_ payload: JSONValue, session: String) -> [Update] {
        guard let state = payload["state"]?.string,
              ["status", "delta", "final", "aborted", "error"].contains(state) else { return [] }
        let id = payload["runId"]?.nonEmptyString ?? session
        guard !finished.contains(id) else { return [] }
        var run = runs.removeValue(forKey: id) ?? Run(session: session)
        let terminal = state != "status" && state != "delta"
        if !terminal, let seq = payload["seq"]?.int {
            if let last = run.lastSequence, seq <= last {
                runs[id] = run
                return []
            }
            run.lastSequence = seq
        }
        var updates: [Update] = []
        if !run.started, state != "error" {
            updates.append(Update(type: "message.start"))
            run.started = true
        }
        if terminal {
            if active[session] == id { active[session] = nil }
            if id != session {
                finished.append(id)
                if finished.count > 128 { finished.removeFirst() }
            }
            var text = OpenClawTranslation.replyText(payload["message"])
            if text.isEmpty, let raw = run.taggedText, raw.hasSuffix("[") {
                text = MessageThreading.strippingReplyTags(raw).text
            }
            if state == "error" {
                let message = payload["errorMessage"]?.nonEmptyString ?? "OpenClaw couldn’t finish this reply."
                updates.append(Update(type: "error", payload: ["message": .string(message)]))
            } else {
                var completion: [String: JSONValue] = [:]
                if !text.isEmpty { completion["text"] = .string(text) }
                if state == "aborted" { completion["status"] = "interrupted" }
                if let usage = Self.usage(payload) { completion["usage"] = usage }
                updates.append(Update(type: "message.complete", payload: .object(completion)))
            }
            return updates
        }

        active[session] = id
        if state == "status" {
            if let status = Self.status(payload) {
                updates.append(Update(type: "thinking.delta", payload: ["openclaw_status": .string(status)]))
            }
        } else {
            if let delta = run.delta(payload) { updates.append(delta) }
            if let usage = Self.usage(payload) {
                updates.append(Update(type: "session.usage", payload: ["usage": usage]))
            }
        }
        runs[id] = run
        return updates
    }

    private static func status(_ payload: JSONValue) -> String? {
        if let retry = payload["retry"], retry["reason"]?.string == "rate_limit",
           let attempt = retry["attempt"]?.positiveInt, let count = retry["maxAttempts"]?.positiveInt {
            return "Rate limited. Retrying \(attempt) of \(count)…"
        }
        return switch payload["phase"]?.string {
        case "waiting_for_state": "Waiting for the session…"
        case "preparing_workspace": "Preparing the workspace…"
        case "naming_worktree": "Naming the worktree…"
        case "creating_worktree": "Creating the worktree…"
        case "running_setup": "Running setup…"
        case "provisioning_environment": "Setting up the environment…"
        case "preparing_context": "Preparing context…"
        case "memory_flushing": "Saving memory…"
        case "starting_model": "Starting the model…"
        default: nil
        }
    }

    private static func usage(_ payload: JSONValue) -> JSONValue? {
        guard let value = payload["usage"] ?? payload["message"]?["usage"] else { return nil }
        var counts: [String: JSONValue] = [:]
        counts["input"] = value["input"] ?? value["inputTokens"]
        counts["output"] = value["output"] ?? value["outputTokens"]
        counts["total"] = value["totalTokens"] ?? value["total"]
        counts["reasoning"] = value["reasoningTokens"]
        counts["cost_usd"] = value["cost"]?["total"] ?? value["costUsd"]
        return counts.isEmpty ? nil : .object(counts)
    }
}

nonisolated extension OpenClawTranslation {
    /// Keep the data needed to restore the live reply, without copying the tool
    /// event backlog or any other session metadata into every HQ history page.
    static func activeRun(_ history: JSONValue) -> JSONValue? {
        let run = history["inFlightRun"]
        var fields: [String: JSONValue] = [:]
        fields["hasActiveRun"] = history["sessionInfo"]?["hasActiveRun"]
        fields["runId"] = run?["runId"]
        fields["text"] = run?["text"]
        fields["startedAt"] = run?["startedAt"]
        return fields.isEmpty ? nil : .object(fields)
    }

    /// Don't turn internal metadata, a thought, or a tool block into the visible reply.
    static func replyText(_ message: JSONValue?) -> String {
        MessageThreading.strippingReplyTags(replyContent(message) ?? "").text
    }

    fileprivate static func replyContent(_ message: JSONValue?) -> String? {
        guard let message else { return nil }
        let content = message["openclawDisplayContent"] ?? message["content"] ?? message["text"] ?? message
        let text: String
        if let blocks = content.array {
            text = blocks.compactMap { block -> String? in
                switch block["type"]?.string?.lowercased() {
                case nil, "text", "output_text", "input_text": return block.string ?? block["text"]?.string
                default: return nil
                }
            }.joined(separator: "\n")
        } else {
            text = content.string ?? content["text"]?.string ?? ""
        }
        return text
    }

    /// Hold back only a possible trailing reply directive, including one split between
    /// the two closing brackets. Ordinary Markdown brackets pass through as soon as known.
    fileprivate static func streamingText(_ raw: String) -> String {
        let tail = raw.suffix(512)
        var cut = raw.endIndex
        if let start = tail.range(of: "[[", options: .backwards)?.lowerBound {
            let body = raw[raw.index(start, offsetBy: 2)...].trimmingCharacters(in: .whitespaces).lowercased()
            if "reply_to_current]]".hasPrefix(body) || "reply_to:".hasPrefix(body)
                || (body.hasPrefix("reply_to") && !body.contains("]]") && !body.contains("\n")) {
                cut = start
            }
        }
        if cut == raw.endIndex, raw.hasSuffix("[") { cut = raw.index(before: cut) }
        return MessageThreading.strippingReplyTags(String(raw[..<cut])).text
    }

    static func imageURL(_ block: JSONValue) -> String? {
        let url = block["image_url"]?["url"]?.string ?? block["image_url"]?.string
            ?? block["url"]?.string ?? block["source"]?["url"]?.string
        if let url, url.hasPrefix("https://") || url.hasPrefix("data:image/") { return url }
        guard let mime = block["mimeType"]?.string ?? block["source"]?["media_type"]?.string,
              mime.range(of: #"^image/[A-Za-z0-9.+-]+$"#, options: .regularExpression) != nil,
              let bytes = block["data"]?.nonEmptyString ?? block["source"]?["data"]?.nonEmptyString else { return nil }
        return "data:\(mime);base64,\(bytes)"
    }

    /// Tool results can be text blocks, a structured result, or a bare error. Give the
    /// live step and its reloaded copy the same readable output and failure state.
    static func toolResult(_ source: JSONValue) -> JSONValue? {
        let result = source["result"] ?? source["output"] ?? source["content"] ?? source["text"]
        let value = result?["content"] ?? result
        let body: JSONValue? = value?.array != nil ? .string(extractText(value)) : value
        let error = source["error"]?.nonEmptyString ?? result?["error"]?.nonEmptyString
        guard error != nil || source["isError"]?.bool == true || source["is_error"]?.bool == true
            || result?["isError"]?.bool == true else { return body }
        let reason = error ?? body?.nonEmptyString ?? "Tool failed."
        var failure: [String: JSONValue] = ["success": false, "error": .string(reason)]
        if let body, body.string != reason { failure["output"] = body }
        return .object(failure)
    }

    static func chatSendParams(session: String, prompt: JSONValue, attachments: [JSONValue]) -> JSONValue {
        let key = prompt["submission_id"]?.nonEmptyString ?? UUID().uuidString
        var send: [String: JSONValue] = [
            "sessionKey": .string(session),
            "message": prompt["text"] ?? prompt["prompt"] ?? prompt["message"] ?? "",
            "idempotencyKey": .string(key),
        ]
        if let profile = prompt["profile"]?.nonEmptyString { send["agentId"] = .string(profile) }
        if !attachments.isEmpty { send["attachments"] = .array(attachments) }
        return .object(send)
    }
}

/// OpenClaw accepts a single chat.send frame with all attachments. No upload folder or
/// path goes to the server. The local key lets HQ reuse its normal sent-media cache.
nonisolated enum OpenClawChatAttachments {
    static func cacheKey(_ draft: DraftAttachment) -> String {
        "openclaw-attachment://\(draft.id)/\(draft.name)"
    }

    static func budget(_ policy: OpenClawHandshakeInfo) -> Int {
        // Gateway's decoded-size budget: reserve space for the envelope before expanding to base64.
        let frame = min(policy.maxPayload ?? (25 << 20), 64 << 20)
        return max(0, frame - (256 << 10)) * 3 / 4
    }

    @concurrent
    static func encode(_ draft: DraftAttachment, at url: URL, policy: OpenClawHandshakeInfo,
                       remaining: Int) async throws -> JSONValue {
        let maxFile = policy.maxAttachmentBytes ?? (20 << 20)
        let maxImage = policy.maxImageBytes ?? (6 << 20)
        let maxItem = draft.kind == .image ? min(maxFile, maxImage) : maxFile
        let missing = AttachmentUploadError(kind: .final, reason: "Couldn’t read “\(draft.name)”. Attach it again.")
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { throw missing }
        guard size <= maxItem else { throw AttachmentUploadError.tooBig(draft.name) }
        guard size <= remaining else {
            throw AttachmentUploadError(kind: .final, reason: "These attachments are too large to send together. Try fewer files.")
        }
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe), bytes.count == size else { throw missing }
        let mime = UTType(draft.typeIdentifier)?.preferredMIMEType
            ?? UTType(filenameExtension: MediaKinds.ext(draft.name))?.preferredMIMEType
            ?? (draft.kind == .image ? "image/jpeg" : "application/octet-stream")
        var attachment: [String: JSONValue] = [
            "type": draft.kind == .image ? "image" : "file",
            "origin": "file",
            "fileName": .string(draft.name),
            "mimeType": .string(mime),
            "content": .string(bytes.base64EncodedString()),
            "sizeBytes": .number(Double(size)),
        ]
        if let width = draft.pixelWidth { attachment["width"] = .number(Double(width)) }
        if let height = draft.pixelHeight { attachment["height"] = .number(Double(height)) }
        return .object(attachment)
    }
}
