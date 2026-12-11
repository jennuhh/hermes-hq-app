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

        let mode = ChatDemo.argument("-HQDemoAlertsMode") ?? ChatDemo.argument("-HQDemoSlackAlertMode") ?? "default"
        switch mode {
        case "showcase":
            let gmailArgs: [String: JSONValue] = [
                "app": .string("Gmail"),
                "from": .string("Elena Vance"),
                "where": .string("Inbox"),
                "when": .string("11:10 AM"),
                "title": .string("Q4 Board Deck — Updated Pacing Numbers"),
                "body": .string("Swapped in the revised table on slide 8 so everything matches Finance's final sign-off before tomorrow's rehearsal."),
                "attachments": .array([
                    .object(["name": .string("Q4_Board_Deck_v4.pdf"), "note": .string("3.4 MB")]),
                ]),
                "link": .object(["title": .string("Open in Gmail"), "url": .string("https://mail.google.com/mail/u/0/#inbox/demo")]),
            ]
            let calendarArgs: [String: JSONValue] = [
                "app": .string("Google Calendar"),
                "from": .string("Dana Reyes"),
                "where": .string("Conference Room B"),
                "when": .string("2:00 PM – 2:30 PM"),
                "badge": .string("Reminder"),
                "title": .string("Mobile Release Design Review"),
                "body": .string("Walkthrough of the updated card surfaces, dark-mode contrast checks, and launch checklist."),
                "attendees": .array([.string("Dana Reyes"), .string("Alex Rivera"), .string("Sam Patel")]),
                "link": .object(["title": .string("Join Zoom"), "url": .string("https://zoom.us/j/1234567890")]),
            ]
            let githubArgs: [String: JSONValue] = [
                "app": .string("GitHub"),
                "from": .string("Sam Patel"),
                "where": .string("acme/ios-app#412"),
                "when": .string("11:14 AM"),
                "badge": .string("Review"),
                "title": .string("Fix dark mode card elevation and shadow clipping"),
                "body": .string("Ready for another pass — tightened the hairline divider contrast and added Dynamic Type stacking tests."),
                "branch": .string("fix/card-elevation"),
                "status": .string("Checks passing"),
                "link": .object(["title": .string("Open in GitHub"), "url": .string("https://github.com/acme/ios-app/pull/412")]),
            ]
            let sentryArgs: [String: JSONValue] = [
                "app": .string("Sentry"),
                "workspace": .string("Production"),
                "where": .string("ios-gateway"),
                "when": .string("3m ago"),
                "badge": .string("Incident"),
                "title": .string("TypeError: Cannot read properties of undefined"),
                "body": .string("Spike started right after build 482 rolled out to 25% of traffic on /v2/sessions/sync."),
                "events": .number(42),
                "env": .string("prod-us-east"),
                "link": .object(["title": .string("Open in Sentry"), "url": .string("https://acme.sentry.io/issues/99123")]),
            ]
            let stripeArgs: [String: JSONValue] = [
                "app": .string("Stripe"),
                "from": .string("Northwind Labs"),
                "when": .string("10:55 AM"),
                "badge": .string("Dispute"),
                "body": .string("Cardholder reported an unrecognized charge on the annual team plan invoice."),
                "amount": .string("$149.00"),
                "due": .string("Dec 14"),
                "link": .object(["title": .string("Open in Stripe"), "url": .string("https://dashboard.stripe.com/disputes/dp_demo")]),
            ]
            return [
                ChatMessage(id: "al-sc-a1", role: .assistant, parts: [
                    call("al-sc-c1", MessageAlertCards.tool, gmailArgs, title: "Email notification"),
                    call("al-sc-c2", "calendar_alert", calendarArgs, title: "Calendar alert"),
                ], timestamp: t.addingTimeInterval(-180), rowId: 9451),
                ChatMessage(id: "al-sc-a2", role: .assistant, parts: [
                    call("al-sc-c3", "github_notification", githubArgs, title: "GitHub notification"),
                    call("al-sc-c4", "incident_alert", sentryArgs, title: "Sentry incident"),
                    call("al-sc-c5", MessageAlertCards.tool, stripeArgs, title: "Stripe alert"),
                ], timestamp: t, rowId: 9452),
            ]

        case "urgent":
            let summaryBubble = """
            Morning inbox check: **Team 7 unread, Billing 4, Support 1.** Support came down from 34 open threads yesterday, and all remaining items are tagged for Friday.

            Everything with a follow-up flag is still tracked in your queue so nothing slips through after archiving.
            """
            let urgentSlackWithPreview = """
            ⚡ Dana Reyes is waiting on Slack for the **staging webhook token** before the **3:30pm partner demo**. Jordan Park rotated the sandbox credentials this morning, so she may already have the latest value ready to share.
            > "Hey — do you have that staging webhook token handy? We're starting the partner demo at 3:30 and need to swap it in before we go live."
            [Open DM](https://acme.slack.com/archives/D0123DANA/p1700000000123456)
            """
            let structuredArgs: [String: JSONValue] = [
                "app": .string("Gmail"),
                "from": .string("Elena Vance"),
                "where": .string("Inbox"),
                "when": .string("2:18 PM"),
                "badge": .string("Urgent"),
                "title": .string("Re: Q4 board deck sign-off"),
                "note": .string("Elena asked for final numbers before **4:00pm**. The updated revenue table is already in your **Finance** folder if you want me to attach it."),
                "body": .string("Hi — could you send over the final Q4 sign-off and revised margin slide before 4pm? We're locking the board packet right after."),
                "url": .string("https://mail.google.com/mail/u/0/#inbox/abc123"),
                "link_title": .string("Open in Gmail"),
            ]
            let numberedHeaderAlert = """
            ⚡ #1920 · Sam Patel · Acme Slack
            Sam is waiting on the **final staging URL** before **4pm** so QA can start the smoke pass.
            [Open DM](https://acme.slack.com/archives/D0999SAM/p1700000000999999)
            """
            var cron = ChatMessage(id: "al-ug-cr1", role: .user, parts: [.text("2 priority alerts waiting on a reply.")],
                                   timestamp: t.addingTimeInterval(-60), rowId: 9471)
            cron.sender = ChatSender(key: "cron:herald", name: "Herald", head: nil, profile: "herald", colorHex: nil)
            cron.job = "Priority check"
            return [
                ChatMessage(id: "al-ug-a0", role: .assistant, parts: [.text(summaryBubble)],
                            timestamp: t.addingTimeInterval(-180), rowId: 9470),
                cron,
                ChatMessage(id: "al-ug-a1", role: .assistant, parts: [.text(urgentSlackWithPreview)],
                            timestamp: t.addingTimeInterval(-30), rowId: 9472),
                ChatMessage(id: "al-ug-a2", role: .assistant, parts: [
                    call("al-ug-c1", MessageAlertCards.tool, structuredArgs, title: "Gmail alert"),
                ], timestamp: t.addingTimeInterval(-15), rowId: 9473),
                ChatMessage(id: "al-ug-a3", role: .assistant, parts: [.text(numberedHeaderAlert)],
                            timestamp: t, rowId: 9474),
            ]

        case "digest":
            let digestText = """
            While you were away — 3 new notifications:

            [Discord] Maya Lin in #design (11:05 AM): Uploaded the refreshed app icons and dark-mode contrast sheet.
            https://discord.com/channels/100/200/300

            ---

            **Linear Assigned** — ENG-204 by Priya Shah
            Priority: High
            > Clean up notification card shadow clipping at Accessibility XXXL.
            https://linear.app/acme/issue/ENG-204

            ---

            💬 **New iMessage** from Jordan Kim (11:19 AM): Running 5 minutes late — grab me an iced oat latte?
            """
            return [
                ChatMessage(id: "al-dg-u1", role: .user, parts: [.text("Catch me up on anything that came in across my apps.")],
                            timestamp: t.addingTimeInterval(-120), rowId: 9461),
                ChatMessage(id: "al-dg-a1", role: .assistant, parts: [.text(digestText)],
                            timestamp: t, rowId: 9462),
            ]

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
