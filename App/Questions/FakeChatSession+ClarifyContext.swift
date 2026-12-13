#if DEBUG
import Foundation

// [clarify-context] `-HQDemoClarifyContext running|settled|media`: a reply whose clarify call carries a `context`, so a
// screenshot shows the context as a bot bubble right above the question. `running` pairs with `-HQDemoPrompts ask`
// (the dock under the bubble); `settled` is the stored call with its answered card; `media` adds a file and a list.
// Made-up demo words only.

extension FakeChatSession {
    static var clarifyContextMessages: [ChatMessage] {
        let mode = ChatDemo.argument("-HQDemoClarifyContext") ?? "running"
        let t = Date().addingTimeInterval(-300)
        let question = "Which branch should I deploy?"
        var context = "Both branches build, but they differ:\n\n- **main** has the reviewed changes\n- **staging** also has last week's unreviewed fix\n\nI'd go with `main` unless you need the fix today."
        if mode == "media" {
            context = "Here is the release checklist I would follow:\n\n1. Build `main`\n2. Run the smoke tests\n3. Tag the release\n\nMEDIA:/Users/me/demo/release-checklist.pdf"
        }
        let args: [String: JSONValue] = ["context": .string(context),
                                         "questions": [["qid": "q0", "question": .string(question),
                                                        "choices": ["main (Recommended)", "staging"]]]]
        var call = ToolCall(id: "ctx-demo-call", name: "clarify", title: "Asked a question", argsText: ChatJSON.stringify(.object(args)),
                            summary: nil, state: .running, durationSeconds: nil)
        if mode == "settled" {
            let result: JSONValue = ["responses": [["question": .string(question), "choices_offered": ["main (Recommended)", "staging"],
                                                     "status": "answered", "user_response": "main (Recommended)"]], "outcome": "submitted"]
            call.state = .done
            call.durationSeconds = 12
            call.summary = ClarifySettled.summary(name: "clarify", result: result, fallback: nil)
        }
        return [
            ChatMessage(id: "ctx-demo-u1", role: .user, parts: [.text("Deploy the new build.")],
                        timestamp: t.addingTimeInterval(-60), rowId: 9501),
            ChatMessage(id: "ctx-demo-a1", role: .assistant, parts: [.tool(call)], timestamp: t, rowId: 9502),
        ]
    }
}
#endif
