#if DEBUG
import Foundation

// [alerts] `-HQDemoSlackAlert`: rich incoming Slack / channel notification card scenarios.
// - `-HQDemoSlackAlertMode default|channel|plain|stream|replied` picks the scenario:
//   - `default`: Rich Slack mention in #launch with attachments, reactions, thread, and Open in Slack + Reply
//   - `channel`: Compact Slack DM notification
//   - `plain`: Plain-text Slack notification from a bot (no tool call) upgraded automatically to a rich card
//   - `stream`: Mixed stream showing a replied Slack DM, a live Slack mention with reactions/attachments, and a Gmail alert
//   - `replied`: Slack notification already answered via quick Reply
// Made-up stand-in names and example.com / acme.slack.com links only.

extension FakeChatSession {
    static var alertMessages: [ChatMessage] {
        let t = Date().addingTimeInterval(-420)
        func call(_ id: String, _ name: String, _ args: [String: JSONValue], title: String) -> ChatPart {
            .tool(ToolCall(id: id, name: name, title: title, argsText: ChatJSON.stringify(.object(args)), summary: nil, state: .done,
                           durationSeconds: 0.1))
        }

        let launchMentionArgs: [String: JSONValue] = [
            "app": .string("Slack"),
            "workspace": .string("Acme"),
            "from": .string("Dana Reyes"),
            "where": .string("#launch"),
            "when": .string("11:03 AM"),
            "badge": .string("Mention"),
            "body": .string("@team We're ready to flip the feature flag for the pilot workspace before lunch. Rollback checklist is verified and staging metrics are green."),
            "attachments": .array([
                .object(["name": .string("Q3_Launch_Checklist.pdf"), "note": .string("2 pages")]),
            ]),
            "reactions": .array([
                .object(["emoji": .string("🚀"), "count": .number(3)]),
                .object(["emoji": .string("👀"), "count": .number(2)]),
                .object(["emoji": .string("✅"), "count": .number(1)]),
            ]),
            "thread": .array([
                .object(["from": .string("Alex Rivera"), "when": .string("10:51 AM"), "text": .string("Staging telemetry looks clean after the final migration.")]),
                .object(["from": .string("Dana Reyes"), "when": .string("11:03 AM"), "text": .string("@team We're ready to flip the feature flag for the pilot workspace before lunch.")]),
            ]),
            "link": .object(["title": .string("Open in Slack"), "url": .string("https://acme.slack.com/archives/C0123LAUNCH/p1700000000123456")]),
        ]

        let dmArgs: [String: JSONValue] = [
            "app": .string("Slack"),
            "from": .string("Marcus Chen"),
            "where": .string("DM"),
            "when": .string("10:42 AM"),
            "badge": .string("DM"),
            "body": .string("Landed early — want to sync on the mobile release notes at 2:30 PM instead of 4?"),
            "link": .object(["title": .string("Open DM in Slack"), "url": .string("https://acme.slack.com/archives/D0987MARCUS/p1700000000000222")]),
        ]

        switch ChatDemo.argument("-HQDemoSlackAlertMode") ?? "default" {
        case "channel":
            return [
                ChatMessage(id: "al-ch-u1", role: .user, parts: [.text("Let me know if Marcus pings me on Slack.")],
                            timestamp: t.addingTimeInterval(-120), rowId: 9411),
                ChatMessage(id: "al-ch-a1", role: .assistant, parts: [
                    call("al-ch-c1", MessageAlertCards.tool, dmArgs, title: "Slack notification"),
                ], timestamp: t, rowId: 9412),
            ]

        case "plain":
            let plainText = """
            Heads up — Dana pinged you while you were away:

            💬 **New Slack mention** from **Dana Reyes** in **#engineering** (11:18 AM)
            > @here Can someone double-check the iOS build signing profile before we cut the beta?
            [Open in Slack](https://acme.slack.com/archives/C0456ENG/p1700000000654321)
            """
            return [
                ChatMessage(id: "al-pl-u1", role: .user, parts: [.text("Watch #engineering for anything urgent.")],
                            timestamp: t.addingTimeInterval(-120), rowId: 9421),
                ChatMessage(id: "al-pl-a1", role: .assistant, parts: [.text(plainText)],
                            timestamp: t, rowId: 9422),
            ]

        case "replied":
            let alert = MessageAlertCards.parse(launchMentionArgs)!
            let replyWire = MessageAlertCards.replyMessage(alert, text: "Go ahead and flip the flag for the pilot group!")
            return [
                ChatMessage(id: "al-rp-a1", role: .assistant, parts: [
                    call("al-rp-c1", MessageAlertCards.tool, launchMentionArgs, title: "Slack notification"),
                ], timestamp: t.addingTimeInterval(-60), rowId: 9431),
                ChatMessage(id: "al-rp-u1", role: .user, parts: [.text(replyWire)],
                            timestamp: t.addingTimeInterval(-20), rowId: 9432),
                ChatMessage(id: "al-rp-a2", role: .assistant, parts: [.text("Sent your reply to Dana in #launch.")],
                            timestamp: t, rowId: 9433),
            ]

        case "stream":
            let dmAlert = MessageAlertCards.parse(dmArgs)!
            let dmReply = MessageAlertCards.replyMessage(dmAlert, text: "2:30 PM works great — see you then!")
            let gmailArgs: [String: JSONValue] = [
                "app": .string("Gmail"),
                "from": .string("Elena Vance"),
                "where": .string("Inbox"),
                "when": .string("11:10 AM"),
                "title": .string("Q4 Board Deck — Updated Pacing Numbers"),
                "body": .string("Swapped in the revised table on slide 8 so everything matches Finance's final sign-off."),
                "link": .object(["title": .string("Open in Gmail"), "url": .string("https://mail.google.com/mail/u/0/#inbox/demo")]),
            ]
            return [
                ChatMessage(id: "al-st-a1", role: .assistant, parts: [
                    call("al-st-c1", MessageAlertCards.tool, dmArgs, title: "Slack notification"),
                ], timestamp: t.addingTimeInterval(-300), rowId: 9441),
                ChatMessage(id: "al-st-u1", role: .user, parts: [.text(dmReply)],
                            timestamp: t.addingTimeInterval(-240), rowId: 9442),
                ChatMessage(id: "al-st-a2", role: .assistant, parts: [
                    .text("Two new updates just came in:"),
                    call("al-st-c2", MessageAlertCards.tool, launchMentionArgs, title: "Slack notification"),
                    call("al-st-c3", MessageAlertCards.tool, gmailArgs, title: "Message notification"),
                ], timestamp: t, rowId: 9443),
            ]

        default:
            return [
                ChatMessage(id: "al-d-u1", role: .user, parts: [.text("Keep an eye on #launch and notify me if Dana posts an update.")],
                            timestamp: t.addingTimeInterval(-90), rowId: 9401),
                ChatMessage(id: "al-d-a1", role: .assistant, parts: [
                    call("al-d-c1", MessageAlertCards.tool, launchMentionArgs, title: "Slack notification"),
                ], timestamp: t, rowId: 9402),
            ]
        }
    }
}
#endif
