// [clarify-context] The optional `context` a bot gives its clarify call (Markdown and MEDIA, like a reply). The core's
// clarify request has no field for it, so the app reads it from the call's own arguments: the live `tool.start`'s
// `args` (sent before the question card's request) and a stored call's `function.arguments`. It draws as an ordinary
// bot bubble right above the question (ChatRowBuilder, hook marked [clarify-context]).

import Foundation

nonisolated enum ClarifyContext {
    static let tool = "clarify"
    /// A call's arguments are kept whole up to this size, so a long context isn't clipped to 1,024 characters.
    static let maxArgsBytes = 256_000

    /// The call's arguments as JSON, whole, when it is a clarify call that carries a context. Nil for any other call
    /// (the usual bounded text applies).
    static func wholeArgsText(name: String, args: [String: JSONValue]) -> String? {
        guard name == tool, text(args: args) != nil else { return nil }
        let full = ChatJSON.stringify(.object(args))
        return full.utf8.count <= maxArgsBytes ? full : nil
    }

    /// The context a clarify call carries: trimmed, nil when absent, empty, blank or not a string.
    static func text(args: [String: JSONValue]) -> String? {
        guard let raw = args["context"]?.string else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func text(_ call: ToolCall) -> String? {
        guard call.name == tool, let argsText = call.argsText, argsText.contains("\"context\""),
              let object = ChatJSON.parse(string: argsText)?.object else { return nil }
        return text(args: object)
    }

    /// The context of the newest clarify call still running in the live turn's last messages.
    static func running(in messages: [ChatMessage]) -> String? {
        for m in messages.suffix(3).reversed() where m.role == .assistant {
            for part in m.parts.reversed() {
                if case .tool(let c) = part, c.name == tool, c.state == .running { return text(c) }
            }
        }
        return nil
    }

    /// A gateway-forwarded card carries the context in front of its question (`"<context>\n\n<question>"`). With the
    /// context drawn as its own bubble, the question keeps only its own words. Anything that isn't exactly that
    /// prefix, or would leave nothing, is returned as it was.
    static func strip(_ question: String, context: String?) -> String {
        guard let context, !context.isEmpty else { return question }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(context) else { return question }
        let rest = trimmed.dropFirst(context.count)
        guard rest.first?.isNewline == true else { return question }
        let own = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return own.isEmpty ? question : own
    }

    static func strip(_ prompt: ClarifyPrompt, context: String?) -> ClarifyPrompt {
        guard context != nil else { return prompt }
        var out = prompt
        out.questions = prompt.questions.map { q in
            var q = q
            q.question = strip(q.question, context: context)
            return q
        }
        return out
    }
}
