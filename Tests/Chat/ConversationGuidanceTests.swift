import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct ConversationGuidanceTests {
    private func chat(_ id: String, authority: Bool = true, modern: Bool = true, queued: Bool = false) async throws -> ChatHarness {
        let h = try ChatHarness(stored: id, ready: ["session_authority": .bool(authority)])
        h.setPage("24", rows: [])
        let s = h.make()
        try #require(await h.open())
        if modern { s.applyServerQueue(from: ["queue_held": false, "pending": []]) }
        h.client.onCall { method, p in
            switch method {
            case "prompt.submit": return ["status": queued ? "queued" : "started", "admission_id": "run"]
            case "session.redirect": return ["status": "redirected", "text": p["text"] ?? ""]
            default: return [:]
            }
        }
        return h
    }

    @Test func restoredSteerShowsOnlyTheTypedWordsAndLeavesQuotedExamplesAlone() {
        let words = "Please use room B.\nKeep the same time."
        let envelope = "[OUT-OF-BAND USER MESSAGE — fixture]\n" + words + "\n[/OUT-OF-BAND USER MESSAGE]"
        let rows: [JSONValue] = [
            ["role": "user", "display_kind": "steer", "content": .string(envelope)],
            ["role": "user", "content": .string(envelope)],
            ["role": "user", "display_kind": "steer", "content": "Already clean"]
        ]
        #expect(Hydration.fold(rows).messages.map(\.plainText) == [words, envelope, "Already clean"])
    }

    @Test func oneModelNoteAcrossReopenAndNoNoteOnRedirect() async throws {
        let id = UUID().uuidString
        let h = try await chat(id, queued: true)
        let s = try #require(h.session)
        s.send("Compare the options", mode: .auto)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let first = try #require(h.client.calls("prompt.submit").first?.params)
        #expect(first["text"] == "Compare the options")
        #expect(first["api_text"]?.string?.hasPrefix("[Hermes HQ") == true)
        #expect(first["api_text"]?.string?.hasSuffix("\n\nCompare the options") == true)
        #expect(first["api_text"]?.string?.contains("delegate_task") == true)
        await h.emit([h.event("message.start", ["admission_id": "run"]), h.event("message.delta", ["text": "Working"])])
        s.send("Use the short list", mode: .auto)
        try #require(await waitUntil { h.client.calls("session.redirect").count == 1 })
        let redirect = try #require(h.client.calls("session.redirect").first?.params)
        #expect(redirect["text"] == "Use the short list")
        #expect(redirect["api_text"] == nil)
        #expect(s.messages.filter { $0.role == .user }.flatMap(\.parts).compactMap { part -> String? in
            if case .text(let t) = part { return t }
            return nil
        } == ["Compare the options", "Use the short list"])
        s.stopObserving()
        let reopened = try await chat(id)
        reopened.session.send("Any news?", mode: .auto)
        try #require(await waitUntil { reopened.client.calls("prompt.submit").count == 1 })
        #expect(reopened.client.calls("prompt.submit").first?.params["api_text"] == "[Hermes HQ Auto]\n\nAny news?")
        reopened.session.stopObserving()
    }

    @Test func compatibleAuthorityOnly() async throws {
        for (authority, modern) in [(false, true), (true, false)] {
            let h = try await chat(UUID().uuidString, authority: authority, modern: modern)
            h.session.send("Compare", mode: .auto)
            try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
            #expect(h.client.calls("prompt.submit").first?.params["api_text"] == nil)
            h.session.stopObserving()
        }
    }

    @Test func receiptIsScopedAndRecordedOnlyAfterAcceptance() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func scope(_ account: String, _ profile: String, _ id: String) -> ConversationGuidance {
            .init(account: account, profile: profile, session: id, defaults: defaults)
        }
        let note = scope("a", "p", "s")
        #expect(note.modelText("/help") == nil)
        #expect(note.modelText("    ") == nil)
        #expect(note.modelText(String(repeating: "🍏", count: 250_000)) == nil)
        #expect(note.modelText("First try") != nil)
        #expect(note.modelText("Retry") != nil)
        var admissions = ConversationGuidance.Admissions()
        admissions.submitted(note, ["status": "queued", "admission_id": "waiting"])
        admissions.submitted(note, ["status": "unknown"])
        admissions.submitted(note, ["status": "terminal", "outcome": "cancelled"])
        admissions.submitted(note, ["voice_stopped": true, "status": "started"])
        admissions.submitted(note, [:])
        admissions.started("another")
        #expect(note.modelText("After cancellation")?.contains("delegate_task") == true)
        admissions.started("waiting")
        #expect(scope("a", "p", "s").modelText("Again") == "[Hermes HQ Auto]\n\nAgain")
        let early = scope("a", "p", "early")
        admissions.started("early")
        admissions.submitted(early, ["status": "queued", "admission_id": "early"])
        #expect(early.modelText("Again") == "[Hermes HQ Auto]\n\nAgain")
        #expect(scope("a", "q", "s").modelText("Other bot") != nil)
        #expect(scope("b", "p", "s").modelText("Other account") != nil)
        #expect(scope("a", "p", "z").modelText("Other session") != nil)
    }

    @Test func explicitQueueLeavesTheNextOrdinarySendEligible() async throws {
        let h = try await chat(UUID().uuidString)
        let s = try #require(h.session)
        defer { s.stopObserving() }
        s.turnEndReadDelay = .seconds(30)
        s.queuesNextSend = true
        s.send("Send the agenda")
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        #expect(h.client.calls("prompt.submit").first?.params["api_text"] == nil)
        await h.emit([h.event("message.start"), h.event("message.complete", ["text": "Done.", "status": "complete"]),
                      h.event("session.info", ["running": false])])
        try #require(await waitUntil { !s.isRunning })
        s.send("Research the options", mode: .auto)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        #expect(h.client.calls("prompt.submit").last?.params["api_text"]?.string?.contains("delegate_task") == true)
    }

    @Test func switchingModesOnlyMarksAutoAndKeepsTheSameConversation() async throws {
        let h = try await chat(UUID().uuidString)
        let s = try #require(h.session)
        defer { s.stopObserving() }
        s.turnEndReadDelay = .seconds(30)
        let screen = ChatViewController(session: s)
        screen.loadViewIfNeeded()
        let key = SendWhileBusy.key
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        let choices: [SendWhileBusy] = [.steer, .queue, .auto, .steer, .queue, .auto]
        for (index, mode) in choices.enumerated() {
            let words = "Check room " + String(index)
            SendWhileBusy.chosen = mode
            screen.composer.text = words
            screen.composer.submit()
            try #require(await waitUntil { h.client.calls("prompt.submit").count == index + 1 })
            let prompt = try #require(h.client.calls("prompt.submit").last?.params)
            #expect(prompt["text"]?.string == words)
            if mode == .auto {
                let model = try #require(prompt["api_text"]?.string)
                #expect(model.hasPrefix("[Hermes HQ Auto]") && model.hasSuffix("\n\n" + words))
                #expect(model.contains("delegate_task") == (index == 2))
            } else {
                #expect(prompt["api_text"] == nil)
            }
            await h.emit([h.event("message.start"), h.event("message.complete", ["text": "Checked.", "status": "complete"]),
                          h.event("session.info", ["running": false])])
            try #require(await waitUntil { !s.isRunning })
        }
        #expect(Set(h.client.calls("prompt.submit").compactMap { $0.params["session_id"]?.string }).count == 1)
        #expect(h.client.calls("session.interrupt").isEmpty)
    }

    @Test(arguments: [SendWhileBusy.auto, .steer, .queue])
    func delayedFollowUpKeepsItsChoice(mode: SendWhileBusy) async throws {
        let h = try await chat(UUID().uuidString)
        let s = try #require(h.session)
        defer { s.stopObserving() }
        await h.emit([h.event("message.start", ["admission_id": "parent"]), h.event("message.delta", ["text": "Working"])])
        h.client.onCall { method, _ in
            if method == "session.redirect" { return ["status": "rejected", "delivered": false] }
            if method == "prompt.submit" { return ["status": "queued", "admission_id": "waiting"] }
            return [:]
        }
        s.send("Use room C", mode: mode)
        await s.typedSteerChain?.value
        try #require(await waitUntil { s.isServerQueueItem("waiting") })
        let prompt = try #require(h.client.calls("prompt.submit").first?.params)
        #expect(h.client.calls("session.redirect").count == (mode == .queue ? 0 : 1))
        #expect(prompt["text"] == "Use room C")
        #expect((prompt["api_text"] != nil) == (mode == .auto))
        #expect(s.inlineFollowUps.count == (mode == .queue ? 0 : 1))
        #expect(s.serverQueuedMessages.count == (mode == .queue ? 1 : 0))
    }

    @Test func busyChatKeepsTheComposerAndOneCopyOfEachMessage() async throws {
        let h = try await chat(UUID().uuidString)
        let s = try #require(h.session)
        defer { s.stopObserving() }
        s.turnEndReadDelay = .seconds(30)
        let screen = ChatViewController(session: s)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        window.rootViewController = UINavigationController(rootViewController: screen)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        screen.settleForInitialDisplay()
        let card = try #require(screen.view.subviews.compactMap { $0 as? ChatQueueCard }.first)
        let first = "Compare the venues for the workshop."
        let question = "What’s 15% of 140?"
        let correction = "Only include indoor venues."
        s.send(first, mode: .auto)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        await h.emit([h.event("message.start"), h.event("message.complete", ["status": "complete",
            "text": "I’m comparing the venues. I’ll post the results here."]), h.event("session.info", ["running": false])])
        try #require(await waitUntil { !s.isRunning })
        s.send(question, mode: .auto)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        #expect(h.client.calls("prompt.submit").last?.params["api_text"]?.string == "[Hermes HQ Auto]\n\n" + question)
        await h.emit([h.event("message.start"), h.event("message.delta", ["text": "That’s 21."])])
        s.send(correction, mode: .auto)
        await s.typedSteerChain?.value
        let internalRow: JSONValue = ["admission_id": "event", "status": "queued",
            "text": "[ASYNC DELEGATION COMPLETE — fixture]", "automation": true]
        await h.emit([h.event("session.info", ["running": true, "pending": [internalRow]])])
        screen.composer.textView.becomeFirstResponder()
        func userBubbles() -> [String] {
            screen.rows.compactMap { row in
                if case .bubble(let b) = row.kind, b.mine { return b.text }
                return nil
            }
        }
        try #require(await waitUntil { userBubbles().count == 3 })
        #expect(Set(userBubbles()) == Set([first, question, correction]))
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(s.isRunning && card.isHidden && screen.composer.textView.isEditable)
        await h.emit([h.event("message.delta", ["text": "I’ll keep the comparison to indoor venues."]),
                      h.event("message.complete", ["text": "I’ll keep the comparison to indoor venues.", "status": "complete"]),
                      h.event("session.info", ["running": false, "pending": []])])
        #expect(card.isHidden && userBubbles().count == 3)
    }
}
