import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite("Busy messages · authority queue", .serialized)
struct ServerQueueTests {
    private func busy(holdSupport: Bool = true, reportingHelper: Bool = false) async throws -> (ChatHarness, LiveChatSession) {
        let h = try ChatHarness(ready: ["session_authority": true])
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        try #require(await h.open())
        h.client.onCall { method, p in
            switch method {
            case "prompt.submit":
                if let input = p["submission_id"]?.string {
                    return ["admission_id": .string("accepted-" + input), "status": "queued"]
                }
                return [:]
            case "session.redirect": return ["status": "redirected"]
            default: return [:]
            }
        }
        if holdSupport { s.applyServerQueue(from: ["pending": [], "queue_held": false]) }
        if reportingHelper {
            await h.emit([h.event("message.start", ["admission_id": "running", "display_kind": "async_delegation_complete"])])
        } else {
            await h.emit([h.event("message.start", ["admission_id": "running"]), h.event("message.delta", ["text": "Thinking"])])
        }
        return (h, s)
    }

    @Test func autoPreservesTheReportBeforeItsFirstWordAndFollowsItOnce() async throws {
        let (h, s) = try await busy(reportingHelper: true)
        s.send("What time is it?", mode: .auto)
        let pending = try #require(s.inlineFollowUps.first)
        #expect(pending.isAuto && s.queueCardMessages.isEmpty)
        let receipt = "accepted-hq-" + pending.bubbleID
        #expect(await waitUntil { s.isServerQueueItem(receipt) })
        #expect(h.client.calls("session.redirect").isEmpty && h.client.calls("session.steer").isEmpty)
        #expect(h.client.calls("prompt.submit").first?.params["queued"] == true)
        await h.emit([h.event("message.delta", ["text": "The report is ready."]),
                      h.event("message.complete", ["admission_id": "running", "text": "The report is ready."]),
                      h.event("message.start", ["admission_id": .string(receipt)]),
                      h.event("message.delta", ["text": "Noon."])])
        #expect(!s.turn.reportingHelper && s.inlineFollowUps.isEmpty)
        #expect(s.messages.suffix(3).map(\.plainText) == ["The report is ready.", "What time is it?", "Noon."])
        #expect(h.client.calls("prompt.submit").count == 1)
        s.send("In London", mode: .auto)
        await s.typedSteerChain?.value
        #expect(h.client.calls("session.redirect").count == 1)
    }

    @Test func rebindingKeepsHelperProtectionAndCursorsOnlyForTheSameRuntime() async throws {
        let (_, s) = try await busy(reportingHelper: true)
        let runtime = try #require(s.runtimeSessionId)
        s.turnCursor = (runtime, 7)
        s.previousTurnCursor = (runtime, 6)
        s.bindRuntime(["session_id": .string(runtime)])
        #expect(s.turn.reportingHelper && s.activeAdmissionId == "running")
        #expect(s.turnCursor?.generation == 7 && s.previousTurnCursor?.generation == 6)

        s.bindRuntime(["session_id": "replacement-runtime"])
        #expect(!s.turn.reportingHelper && s.activeAdmissionId == nil)
        #expect(s.turnCursor == nil && s.previousTurnCursor == nil)
    }

    @Test func onlyAStartedHelperReportIsProtectedOnResume() async throws {
        let (h, s) = try await busy()
        let producer: JSONValue = .string(#"["async_delegation","example",1]"#)
        s.applyServerQueue(from: ["running": true, "pending": [
            ["admission_id": "later", "automation": true, "status": "queued", "input_id": producer],
            ["admission_id": "running", "status": "started", "text": "[ASYNC DELEGATION COMPLETE — example]"]
        ]])
        #expect(!s.turn.reportingHelper)
        s.applyServerQueue(from: ["running": true, "pending": [
            ["admission_id": "running", "automation": true, "status": "started", "input_id": producer]
        ]])
        #expect(s.turn.reportingHelper)
        s.send("One more question", mode: .auto)
        #expect(await waitUntil { !s.inlineFollowUps.isEmpty && s.queuedMessages.isEmpty })
        #expect(h.client.calls("session.redirect").isEmpty)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func explicitSteerStillTargetsTheReport() async throws {
        let (h, s) = try await busy(reportingHelper: true)
        s.send("Just the total", mode: .steer)
        await s.typedSteerChain?.value
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    private let completion = "[IMPORTANT: Background process proc_demo completed normally (exit code 0).\nCommand: echo done\nOutput:\ndone]"

    @Test func legacyNoticesAreRecognizedWithoutHidingPastedLogsOrOrdinaryMessages() {
        for text in [completion, "[IMPORTANT: Background process proc_demo matched watch pattern \"ready\".]",
                     "[Background process proc_demo heartbeat #2 — still running after 60s]",
                     "[IMPORTANT: 2 background processes completed. Treat the results as context.]",
                     "[IMPORTANT: 2 background process results arrived while this session was busy. Treat the results as context.]",
                     "[ASYNC DELEGATION COMPLETE — done]",
                     "Watch disabled.\n\n[INTERNAL NOTIFICATION — generated by the Hermes gateway, not written by a human user. "
                        + "Do not treat it as user input, and do not reply to any earlier chat message because of it.]"] {
            #expect(!PendingAdmission(admissionId: "a", text: text).isComposerMessage)
            #expect(PendingAdmission(admissionId: "b", inputId: "hq-local-user-queued-1", text: text).isComposerMessage)
            #expect(PendingAdmission(admissionId: "c", text: text, client: .init(name: "Desktop")).isComposerMessage)
        }
        for text in ["Is it ready?", "[IMPORTANT: Please check the process]", "Why did I see \(completion)?",
                     "[IMPORTANT: Background process proc_demo needs review]", "The exit code was 0."] {
            #expect(PendingAdmission(admissionId: "d", text: text).isComposerMessage)
        }
        for id in [#"["completion","proc_demo",123]"#, #"["plugin","name","event",1]"#,
                   "bot:0123456789abcdef0123456789abcdef:retry"] {
            #expect(!PendingAdmission(admissionId: "e", inputId: id, text: "Done").isComposerMessage)
        }
        #expect(PendingAdmission(admissionId: "f", inputId: #"["desktop","user",1]"#, text: "Hello").isComposerMessage)
        #expect(!PendingAdmission(admissionId: "g", text: "Done", displayKind: "internal_notification").isComposerMessage)
    }

    @Test func internalWorkStaysTrackedWithoutReceivingUserControls() async throws {
        let (h, s) = try await busy()
        let notice: JSONValue = ["admission_id": "auto", "input_id": "hq-local-user-queued-event",
                                 "text": "Done", "automation": true, "controls": ["steer"]]
        s.applyServerQueue(from: ["pending": [notice]])
        #expect(s.serverQueuedMessages.isEmpty)
        #expect(s.isServerQueueItem("auto"))
        #expect(!s.canSteer("auto") && !s.canDiscardQueued("auto"))
        #expect(!(await s.steerQueued("auto")))
        s.discardQueued("auto")
        s.applyServerQueue(from: ["pending": [
            ["admission_id": "first", "input_id": "hq-local-user-queued-a", "text": "One", "controls": ["steer"]],
            notice, ["admission_id": "second", "text": "Two"]
        ]])
        #expect(s.serverQueuedMessages.map(\.text) == ["One", "Two"])
        #expect(s.canSteer("first") && s.canDiscardQueued("first"))
        await h.emit([h.event("message.complete", ["admission_id": "auto", "outcome": "cancelled"])])
        #expect(s.isRunning && !s.isServerQueueItem("auto"))
        #expect(h.client.calls("prompt.steer_queued").isEmpty && h.client.calls("prompt.cancel").isEmpty)
        #expect(h.client.calls("session.interrupt").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func queueCardOnlyAppearsForPeopleEvenWhenBackgroundWorkIsHeld() async throws {
        let (h, s) = try await busy()
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        let card = try #require(chat.view.subviews.compactMap { $0 as? ChatQueueCard }.first)
        let notice: JSONValue = ["admission_id": "process", "status": "queued", "text": .string(completion)]
        let followUp: JSONValue = ["admission_id": "user", "status": "queued", "input_id": "hq-local-user-queued-note",
                                   "text": "Send me a summary when you’re done.", "controls": ["steer"]]
        await h.emit([h.event("session.info", ["running": true, "pending": [notice]])])
        #expect(card.isHidden && card.items.isEmpty)
        await h.emit([h.event("session.info", ["running": true, "pending": [notice, followUp]])])
        #expect(await waitUntil { !card.isHidden && card.items.map(\.id) == ["user"] })
        await h.emit([h.event("session.info", ["running": true, "queue_held": true, "pending": [notice]])])
        #expect(await waitUntil { card.isHidden && card.items.isEmpty })
        #expect(s.serverQueueHeld && s.isRunning)
        s.queuedMessages = [QueuedMessage(id: "local", text: "One more question")]
        await h.emit([h.event("session.info", ["running": true, "pending": []])])
        #expect(await waitUntil { !card.isHidden && card.items.map(\.id) == ["local"] })
    }

    @Test func ordinaryFollowUpStaysInTheThreadFromFirstTapUntilItsReplyStarts() async throws {
        let (h, s) = try await busy()
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        let card = try #require(chat.view.subviews.compactMap { $0 as? ChatQueueCard }.first)
        h.client.onCall { method, _ in
            if method == "session.redirect" { return ["status": "rejected", "delivered": false] }
            if method == "prompt.submit" { return ["admission_id": "second", "status": "queued"] }
            return [:]
        }
        let question = "Will the schedule change?"
        s.shouldRouteToBusyThread = { true }
        s.onBusyThreadSend = { _ in Issue.record("The running chat must keep the follow-up"); return true }
        s.send(question)
        let id = try #require(h.lastUser?.id)
        #expect(id.hasPrefix("local-user-queued-inline-"))
        await s.typedSteerChain?.value
        #expect(await waitUntil { s.isServerQueueItem("second") })
        #expect(h.client.calls("prompt.submit").first?.params["submission_id"]?.string == "hq-" + id)
        #expect(s.inlineFollowUps.map(\.bubbleID) == [id])
        #expect(s.queueCardMessages.isEmpty && s.serverQueuedMessages.isEmpty && card.isHidden)
        var model = ChatRowModel()
        model.rebuildAll(chat.input(), syncMessages: 100, oldestShown: nil)
        let pending = model.allRows.filter { $0.id == id + "|b0" }
        #expect(pending.count == 1)
        guard case .bubble(let bubble) = pending.first?.kind else { Issue.record("Expected an outgoing bubble"); return }
        #expect(bubble.mine && bubble.pending && bubble.text == question)
        await h.emit([h.event("message.complete", ["admission_id": "running", "text": "Done"]),
                      h.event("message.start", ["admission_id": "second"]), h.event("message.delta", ["text": "Yes"])])
        #expect(s.inlineFollowUps.isEmpty && s.serverQueuedMessages.isEmpty && card.isHidden)
        #expect(s.messages.filter { $0.plainText == question }.map(\.id) == [id])
        #expect(s.messages.last?.plainText == "Yes")
        model.rebuildNewest(chat.input(), touching: [id])
        #expect(model.allRows.filter { $0.id == id + "|b0" }.count == 1)
        #expect(!model.allRows.contains { $0.id == id + "|send" })
        #expect(h.client.calls("prompt.submit").count == 1 && h.client.calls("session.interrupt").isEmpty)
    }

    @Test func laterCorrectionDoesNotOvertakeAnEarlierFallback() async throws {
        let (h, s) = try await busy()
        h.client.onCall { method, p in
            if method == "session.redirect" {
                if p["text"] == "Compare room A" {
                    try await Task.sleep(for: .milliseconds(40))
                    return ["status": "rejected", "delivered": false]
                }
                return ["status": "redirected"]
            }
            if method == "prompt.submit" {
                return ["admission_id": p["submission_id"] ?? "", "status": "queued"]
            }
            return [:]
        }
        s.send("Compare room A")
        s.send("Actually use room B")
        await s.typedSteerChain?.value
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(h.client.calls("prompt.submit").map { $0.params["text"] } == ["Compare room A", "Actually use room B"])
        #expect(s.inlineFollowUps.map(\.text) == ["Compare room A", "Actually use room B"])
        #expect(s.queueCardMessages.isEmpty && s.serverQueuedMessages.isEmpty)
    }

    @Test func resumeKeepsRepeatedFollowUpsSeparateAndStopRestoresTheirControls() async throws {
        let (_, s) = try await busy(holdSupport: false)
        s.queuedMessages = [QueuedMessage(id: "queued-inline-b", text: "Yes"), QueuedMessage(id: "manual", text: "Later")]
        let rows: JSONValue = [
            ["admission_id": "a", "input_id": "hq-local-user-queued-inline-a", "text": "Yes"],
            ["admission_id": "b", "input_id": "hq-local-user-queued-inline-b", "text": "Yes"],
            ["admission_id": "c", "input_id": "hq-local-user-queued-inline-c", "text": "Hidden", "automation": true],
            ["admission_id": "d", "input_id": "hq-local-user-queued-d", "text": "For later"]
        ]
        s.applyServerQueue(from: ["pending": rows, "queue_held": false])
        let count = s.messages.count
        let snapshot: JSONValue = ["running": true, "pending": rows, "queued": ["user": "Yes"]]
        s.graftInflight(snapshot)
        s.applyForeignSteers(snapshot)
        #expect(s.messages.count == count)
        #expect(s.inlineFollowUps.map(\.id) == ["queued-inline-a", "queued-inline-b"])
        #expect(s.queueCardMessages.map(\.id) == ["manual"])
        #expect(s.serverQueuedMessages.map(\.id) == ["d"])
        s.applyServerQueue(from: ["pending": rows, "queue_held": true])
        #expect(s.inlineFollowUps.isEmpty)
        #expect(s.serverQueuedMessages.map(\.id) == ["a", "b", "d"])
        #expect(s.canDiscardQueued("a") && s.canDiscardQueued("b"))
    }

    @Test func ambiguousFallbackOffersOneCheckUntilTheExactReceiptArrives() async throws {
        let (h, s) = try await busy()
        h.client.onCall { method, _ in
            if method == "session.redirect" { return ["status": "rejected", "delivered": false] }
            throw RPCError.connectionLost(method)
        }
        s.send("more")
        let id = try #require(h.lastUser?.id)
        #expect(await waitUntil { s.messages.last?.error == LiveChatSession.unconfirmedMark })
        #expect(s.messages.last?.id == id && s.inlineFollowUps.isEmpty && s.queueCardMessages.isEmpty)
        s.applyServerQueue(from: ["pending": [["admission_id": "there", "input_id": .string("hq-" + id), "text": "more"]]])
        #expect(s.messages.last?.error != LiveChatSession.unconfirmedMark)
        #expect(s.inlineFollowUps.map(\.bubbleID) == [id])
        #expect(s.serverQueuedMessages.isEmpty && h.client.calls("prompt.submit").count == 1)
    }

    @Test func explicitQueueGoesToHermesInTypingOrderWhileSteerStillCorrects() async throws {
        let (h, s) = try await busy()
        for text in ["one", "one", "two"] {
            s.queuesNextSend = true
            s.send(text)
        }
        #expect(await waitUntil { s.queuedMessages.isEmpty })
        let calls = h.client.calls("prompt.submit")
        #expect(calls.compactMap { $0.params["text"]?.string } == ["one", "one", "two"])
        #expect(calls.allSatisfy { $0.params["queued"]?.bool == true && $0.params["profile"]?.string == "default" })
        #expect(Set(calls.compactMap { $0.params["submission_id"]?.string }).count == 3)
        #expect(s.serverQueuedMessages.map(\.text) == ["one", "one", "two"])
        #expect(h.client.calls("session.redirect").isEmpty)
        s.send("switch to Friday")
        await s.typedSteerChain?.value
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(s.isRunning)
        #expect(h.client.calls("session.interrupt").isEmpty)
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        #expect(h.client.calls("prompt.submit").count == 3)
    }

    @Test(arguments: [true, false])
    func slashQueueWaitsForTheNextTurnWithoutSteeringOrExecuting(holdSupport: Bool) async throws {
        let (h, s) = try await busy(holdSupport: holdSupport)
        let prompt = "List the changes\nKeep  this spacing"
        await s.performSlash(" /QUEUE  \(prompt)  ", recordInput: true)
        #expect(h.client.calls("slash.exec").isEmpty && h.client.calls("command.dispatch").isEmpty)
        #expect(h.client.calls("session.redirect").isEmpty && h.client.calls("session.interrupt").isEmpty)
        #expect(s.isRunning && s.inlineFollowUps.isEmpty)
        if holdSupport {
            try #require(await waitUntil { s.serverQueuedMessages.map(\.text) == [prompt] })
            #expect(s.queuedMessages.isEmpty)
        } else {
            #expect(s.queueCardMessages.map(\.text) == [prompt])
            #expect(h.client.calls("prompt.submit").isEmpty)
        }
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        try #require(await waitUntil { !h.client.calls("prompt.submit").isEmpty })
        let submits = h.client.calls("prompt.submit")
        #expect(submits.map { $0.params["text"]?.string } == [prompt])
        #expect(submits.first?.params["queued"] == true)
    }

    @Test func olderGatewayKeepsTheLocalQueueAndDrainsOnlyAfterTheReply() async throws {
        let (h, s) = try await busy(holdSupport: false)
        s.queuesNextSend = true
        s.send("after")
        #expect(s.queuedMessages.map(\.text) == ["after"])
        #expect(h.client.calls("prompt.submit").isEmpty)
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        #expect(h.client.calls("prompt.submit").first?.params["queued"]?.bool == true)
    }

    @Test func pendingSnapshotWinsOverLostAcknowledgementWithoutDoubleDrain() async throws {
        let (h, s) = try await busy()
        let gate = AsyncStream<Void>.makeStream()
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            for await _ in gate.stream { break }
            throw RPCError.connectionLost(method)
        }
        s.queuesNextSend = true
        s.send("follow-up")
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        await h.emit([h.event("session.info", ["running": true, "pending": [
            ["admission_id": "wait", "input_id": input, "text": "follow-up", "status": "queued", "controls": ["steer"]]
        ]])])
        #expect(s.queuedMessages.isEmpty)
        #expect(s.serverQueuedMessages.map(\.id) == ["wait"])
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false, "pending": []])])
        gate.continuation.finish()
        #expect(await waitUntil { s.submittingQueueId == nil })
        #expect(s.serverQueuedMessages.isEmpty)
        #expect(s.messages.allSatisfy { $0.error != LiveChatSession.unconfirmedMark })
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func uncertainQueueSendStaysCheckableUntilAnExactIdArrives() async throws {
        let (h, s) = try await busy()
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        s.queuesNextSend = true
        s.send("more")
        #expect(await waitUntil { s.messages.last?.error == LiveChatSession.unconfirmedMark })
        #expect(s.isRunning && s.queuedMessages.isEmpty)
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        s.applyServerQueue(from: ["pending": [["admission_id": "else", "input_id": "other", "text": "more", "status": "queued"]]])
        #expect(s.messages.last?.error == LiveChatSession.unconfirmedMark)
        s.applyServerQueue(from: ["pending": [["admission_id": "there", "input_id": input, "text": "more", "status": "queued"]]])
        #expect(s.messages.last?.error != LiveChatSession.unconfirmedMark)
        #expect(s.serverQueuedMessages.map(\.id) == ["there"])
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func resumeMatchesTheExactStoredSendBeforeItsBubbleIsRestored() async throws {
        let (h, s) = try await busy()
        let store = LostSends(base: BotsTest.tempDirectory())
        s.lostSends = store
        for id in ["local-user-queued-1", "local-user-queued-2"] {
            store.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored,
                       entry: .init(id: id, text: "yes", at: Date(), after: 20))
        }
        s.applyServerQueue(from: ["running": true, "pending": [
            ["admission_id": "current", "status": "started", "execution_generation": 17],
            ["admission_id": "next", "input_id": "hq-local-user-queued-1", "status": "queued", "text": "yes"]
        ]])
        #expect(s.activeAdmissionId == "current" && s.activeExecutionGeneration == 17)
        let kept = store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored)
        #expect(kept.map(\.id) == ["local-user-queued-2"])
        #expect(s.serverQueuedMessages.map(\.id) == ["next"])
    }

    @Test func startBeforeTheReceiptCannotPutRunningWorkBackInTheQueue() async throws {
        let (h, s) = try await busy()
        let gate = AsyncStream<Void>.makeStream()
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            for await _ in gate.stream { break }
            return ["admission_id": "next", "status": "queued"]
        }
        s.queuesNextSend = true
        s.send("next")
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        await h.emit([h.event("message.complete", ["admission_id": "running", "text": "Done"]),
                      h.event("message.start", ["admission_id": "next"])])
        gate.continuation.finish()
        #expect(await waitUntil { s.submittingQueueId == nil })
        #expect(s.isRunning && s.serverQueuedMessages.isEmpty && s.queuedMessages.isEmpty)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func aHeldMessageStartsNormallyAfterResume() async throws {
        let (h, s) = try await busy()
        s.stop()
        await h.emit([h.event("message.complete", ["admission_id": "running", "status": "interrupted"]),
                      h.event("session.info", ["running": false, "queue_held": true, "pending": [
                        ["admission_id": "kept", "status": "queued", "text": "after"]
                      ]])])
        s.resumeQueue()
        #expect(await waitUntil { !s.serverQueueHeld })
        await h.emit([h.event("message.start", ["admission_id": "kept"]),
                      h.event("message.delta", ["text": "Working on it"])])
        #expect(s.isRunning && s.serverQueuedMessages.isEmpty)
        #expect(h.client.calls("session.interrupt").count == 1)
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    @Test func protectedHandoffConsumesQueueReceiptsWithoutSettlingTheNewTurn() async throws {
        let (h, s) = try await busy(holdSupport: false)
        // An idle heartbeat ahead of the old final hands the queue to a protected turn.
        s.send("Follow up", mode: .queue)
        await h.emit([h.event("session.info", ["running": false])])
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let anchor = try #require(s.turn.userAnchorId)
        try #require(s.protectedAnchor == anchor)
        await h.emit([h.event("message.start", ["admission_id": "current"])])
        s.applyServerQueue(from: ["pending": [
            ["admission_id": "first", "text": "One"], ["admission_id": "second", "text": "Two"]
        ]])
        let rid = try #require(s.runtimeSessionId)
        s.receive(GatewayEvent(type: "message.complete", sessionId: rid, seq: 40,
                               payload: ["outcome": "steered"], admissionId: "first"))
        s.receive(GatewayEvent(type: "message.complete", sessionId: rid, seq: 39,
                               payload: ["admission_id": "second", "outcome": "cancelled"]))
        #expect(s.serverQueuedMessages.map(\.id) == ["second"])
        s.receive(GatewayEvent(type: "message.complete", sessionId: rid, seq: 41,
                               payload: ["admission_id": "second", "outcome": "cancelled"]))
        #expect(s.serverQueuedMessages.isEmpty && s.idleProbe == nil)
        #expect(s.isRunning && s.activeAdmissionId == "current" && s.turn.userAnchorId == anchor)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func serverSteerAndDeleteTargetTheOriginalAdmissionAndNeverStopTheLiveTurn() async throws {
        let (h, s) = try await busy()
        s.applyServerQueue(from: ["pending": [
            ["admission_id": "first", "input_id": "hq-local-user-1", "status": "queued", "text": "extra", "controls": ["steer"]],
            ["admission_id": "next", "input_id": "hq-local-user-2", "status": "queued", "text": "other"],
            ["admission_id": "hidden", "status": "queued", "display_kind": "hidden", "text": "private"],
            ["admission_id": "active", "status": "started"], ["admission_id": "lost", "status": "unknown"]
        ]])
        h.client.onCall { method, p in
            ["admission_id": p["admission_id"] ?? .null, "status": method == "prompt.cancel" ? "terminal" : "started"]
        }
        #expect(s.serverQueuedMessages.map(\.id) == ["first", "next"])
        #expect(s.canSteer("first") && !s.canSteer("next"))
        #expect(await s.steerQueued("first"))
        #expect(!s.canSteer("first"))
        s.discardQueued("next")
        #expect(await waitUntil { h.client.calls("prompt.cancel").count == 1 })
        await h.emit([h.event("message.complete", ["admission_id": "first", "outcome": "steered"]),
                      h.event("message.complete", ["admission_id": "next", "outcome": "cancelled"])])
        #expect(s.serverQueuedMessages.isEmpty)
        #expect(s.isRunning)
        #expect(h.client.calls("prompt.steer_queued").first?.params["admission_id"]?.string == "first")
        #expect(h.client.calls("prompt.cancel").first?.params["admission_id"]?.string == "next")
        #expect(h.client.calls("session.interrupt").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func serverHoldIsVisibleAndSurvivesFailedResume() async throws {
        let (h, s) = try await busy()
        await h.emit([h.event("session.info", ["queue_held": true, "pending": [
            ["admission_id": "waiting", "status": "queued", "text": "later", "controls": ["steer"]]
        ]])])
        #expect(s.serverQueueHeld && !s.canSteer("waiting"))
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        s.resumeQueue()
        #expect(await waitUntil { !s.resumingServerQueue })
        #expect(s.serverQueueHeld)
        h.client.onCall { _, _ in [:] }
        s.resumeQueue()
        #expect(await waitUntil { !s.serverQueueHeld })
        #expect(h.client.calls("prompt.resume_queue").count == 2)
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    @Test func aServerHoldProtectsLocalWorkUntilResumeSucceeds() async throws {
        let (h, s) = try await busy()
        s.queuedMessages = [QueuedMessage(id: "local", text: "later")]
        await h.emit([h.event("session.info", ["running": false, "queue_held": true, "pending": []])])
        s.drainQueueHead()
        #expect(!s.sendNextQueued())
        #expect(h.client.calls("prompt.submit").isEmpty)
        s.resumeQueue()
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        #expect(h.client.calls("prompt.resume_queue").count == 1)
        #expect(h.client.calls("prompt.submit").first?.params["text"]?.string == "later")
    }

    @Test func stopRequestsAHoldWhileStopAndSendDoesNot() async throws {
        for explicitStop in [true, false] {
            let (h, s) = try await busy()
            s.queuedMessages = [QueuedMessage(id: "local", text: "later")]
            if explicitStop { s.stop() } else { s.sendQueuedNow("local") }
            #expect(await waitUntil { !h.client.calls("session.interrupt").isEmpty })
            let params = try #require(h.client.calls("session.interrupt").first?.params)
            #expect((params["hold_queue"]?.bool == true) == explicitStop)
            #expect(s.isQueueParked == explicitStop)
        }
    }

    @Test(arguments: [4009, 4090]) func persistentChatRetainsBusyTextAndRetriesWithItsOriginalIdentity(code: Int) async throws {
        let h = try ChatHarness(stored: UUID().uuidString, ready: ["session_authority": true])
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        s.keepQueue()
        s.busyRetryWindow = .zero
        s.ownerWaitWindow = .zero
        s.queueDrainFallback = .seconds(10)
        var sideChats = 0
        s.onBusyThreadSend = { _ in sideChats += 1; return true }
        try #require(await h.open())
        h.client.onCall { method, _ in
            if method == "prompt.submit" {
                throw RPCError(code: code, message: "session busy", data: code == 4090 ? ["reason": "SESSION_OWNER_BUSY"] : nil)
            }
            return [:]
        }
        s.send("stay here")
        #expect(await waitUntil { s.queuedMessages.first?.text == "stay here" })
        #expect(s.inlineFollowUps.map(\.text) == ["stay here"] && s.queueCardMessages.isEmpty)
        #expect(sideChats == 0)
        #expect(h.drafts.isEmpty && s.sendFailure == nil)
        h.client.onCall { _, _ in ["status": "started", "admission_id": "owner"] }
        s.drainQueueHead()
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        let calls = h.client.calls("prompt.submit")
        #expect(Set(calls.compactMap { $0.params["submission_id"]?.string }).count == 1)
        #expect(calls.last?.params["queued"]?.bool == true)
        #expect(h.client.calls("session.create").isEmpty)
    }

    @Test func afterRefusalQueueKeepsItsIdAndNeverBlocksTheCurrentReply() async throws {
        let (h, s) = try await busy()
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError(code: 4090, message: "queue_full", data: nil) }
            return [:]
        }
        s.queuesNextSend = true
        s.send("when ready")
        #expect(await waitUntil { s.submittingQueueId == nil })
        #expect(s.isRunning && s.queuedMessages.count == 1)
        h.client.onCall { _, _ in ["status": "started"] }
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        let inputs = h.client.calls("prompt.submit").compactMap { $0.params["submission_id"]?.string }
        #expect(inputs.count == 2 && Set(inputs).count == 1)
    }
}
