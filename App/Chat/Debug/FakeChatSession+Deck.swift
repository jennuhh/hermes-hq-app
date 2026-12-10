#if DEBUG
import Foundation

// [proactive-deck] `-HQDemoDeck`: a reply that holds the swipeable "Tasks I could help with:" deck (three cards the
// plugin admitted, one with a source caption). Made-up stand-ins only.

extension FakeChatSession {
    static var deckMessages: [ChatMessage] {
        func card(_ id: String, _ title: String, _ pitch: String, _ plan: String, icon: String, category: String,
                  source: String? = nil) -> JSONValue {
            var o: [String: JSONValue] = ["card_id": .string(id), "title": .string(title), "pitch": .string(pitch),
                                          "action_prompt": .string(plan), "icon": .string(icon), "category": .string(category)]
            if let source { o["source"] = .string(source) }
            return .object(o)
        }
        let cards: [JSONValue] = [
            card("pt-demo-agenda", "Draft the agenda for Thursday's review",
                 "Thursday's 10:00 review has no agenda yet, and three open items from last week fit it.",
                 "Read last week's notes and draft a one-page agenda.", icon: "draft", category: "prepared_draft",
                 source: "Calendar · Thu 10:00"),
            card("pt-demo-quotes", "Compare the two venue quotes",
                 "Both quotes for the spring offsite arrived this week. I can put them side by side with the totals.",
                 "Compare both quotes and summarise the differences.", icon: "compare", category: "research"),
            card("pt-demo-followup", "Follow up on the open invoice",
                 "The invoice from last month is still open, and the reminder you asked for is due today.",
                 "Draft a short, friendly follow-up about the open invoice.", icon: "followup", category: "prepared_draft"),
        ]
        let args: [String: JSONValue] = ["intro": .string("Tasks I could help with:"), "tasks": .array(cards)]
        let result: JSONValue = ["ok": true, "intro": "Tasks I could help with:", "shown": .number(Double(cards.count)),
                                 "tasks": .array(cards), "skipped": .array([])]
        var call = ToolCall(id: "deck-c1", name: ProactiveDeckCards.tool, title: "Tasks",
                            argsText: ProactiveDeckCards.wholeArgsText(name: ProactiveDeckCards.tool, args: args),
                            summary: nil, state: .done, durationSeconds: 0.1)
        call.card = ToolCards.card(name: ProactiveDeckCards.tool, args: args, result: result)
        let t = Date().addingTimeInterval(-60)
        return [
            ChatMessage(id: "deck-u1", role: .user, parts: [.text("Anything you could take off my plate this week?")],
                        timestamp: t, rowId: 9501),
            ChatMessage(id: "deck-a1", role: .assistant, parts: [.text("A few things came up that I can help with."), .tool(call)],
                        timestamp: t.addingTimeInterval(20), rowId: 9502),
        ]
    }
}
#endif
