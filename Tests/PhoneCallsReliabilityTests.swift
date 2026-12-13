// All provider requests are intercepted by samplehostStub. No credentials or calls leave the test process.
import XCTest
@testable import HermesHQNative

extension PhoneCallsTests {
    nonisolated private final class SetupScript: @unchecked Sendable {
        let call = Script()
        var numberConnection = "conn-1"
        var profileEnabled = true
        var failLink = false
        var hasNumber = true
        var appStatus = 200

        func route(_ seen: samplehostStub.Seen) -> (Int, Any) {
            if seen.headers["Authorization"] == "Bearer KEYREJECTED" { return (401, [:]) }
            let number = ["id": "num-1", "phone_number": "+12125550100", "status": "active",
                          "connection_id": numberConnection, "country_iso_alpha2": "US"]
            switch (seen.method, seen.path) {
            case ("GET", "/v2/phone_numbers/num-1"):
                return (200, ["data": number])
            case ("GET", "/v2/phone_numbers"):
                return (200, ["data": hasNumber ? [number] : []])
            case ("GET", "/v2/call_control_applications"):
                return (appStatus, ["data": [["id": "conn-1", "application_name": "Example Voice", "active": true,
                                              "webhook_event_url": "https://example.com/voice",
                                              "outbound": ["outbound_voice_profile_id": "profile-1"]]]])
            case ("GET", "/v2/outbound_voice_profiles/profile-1"):
                return (200, ["data": ["id": "profile-1", "enabled": profileEnabled]])
            case ("GET", "/v2/ai/assistants"):
                return (200, ["data": [["id": "assistant-1", "name": "Example Assistant"]]])
            case ("PATCH", "/v2/phone_numbers/num-1"):
                if failLink { return (503, [:]) }
                numberConnection = seen.json["connection_id"] as? String ?? ""
                return (200, ["data": number.merging(["connection_id": numberConnection]) { _, new in new }])
            default: return call.route(seen)
            }
        }
    }

    @MainActor private func freshSettings(_ script: SetupScript) throws -> PhoneSettingsModel {
        samplehostStub.reset(script.route)
        let calls = try controller()
        store.delete(for: calls.accountID)
        return PhoneSettingsModel(controller: calls)
    }

    @MainActor func testResultWaitsForOriginalChatAndRefusalNeverCreatesAPromptShortcut() async throws {
        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let live = h.make()
        let opened = await h.open()
        XCTAssertTrue(opened)
        let id = h.client.account.id
        let folder = FileManager.default.temporaryDirectory.appending(path: "hq-phone-\(UUID().uuidString)")
        let history = PhoneHistoryStore(directory: folder)
        var call = PhoneChatTextTests.ended([.init(id: "1", speaker: .them, text: "Private appointment details")])
        call.sessionID = h.stored
        call.profile = h.profile
        call.result = .pending
        XCTAssertTrue(history.save([call], for: id))
        let calls = try controller(id, history: history)
        PhoneCallController.registerForTesting(calls)
        defer {
            PhoneCallController.signOut(accountID: id, store: store, history: history)
            try? FileManager.default.removeItem(at: folder)
        }
        let result = PhoneResultMessage(call)
        var moved = false, consumed = false
        live.shouldRouteToBusyThread = { true }
        live.onBusyThreadSend = { _ in moved = true; return true }
        live.consumeThreadContextNote = { consumed = true; return "Other thread" }
        live.queuesNextSend = true
        XCTAssertFalse(live.deliverToBusyThread(BusyThreadPayload(text: result.text, display: result.display)))
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError(code: 5000, message: "Refused", data: nil) }
            return [:]
        }
        PhoneChatDelivery.deliverWaiting(in: live, controller: calls)
        XCTAssertEqual(calls.calls.first?.result, .pending)
        XCTAssertTrue(h.client.calls("prompt.submit").isEmpty)
        XCTAssertTrue(live.queuedMessages.isEmpty)
        live.shouldRouteToBusyThread = { false }
        live.flushChanges()
        let refused = await waitUntil { calls.calls.first?.result == .failed }
        XCTAssertTrue(refused)
        XCTAssertFalse(moved)
        XCTAssertFalse(consumed)
        XCTAssertTrue(live.queuesNextSend)
        XCTAssertEqual(h.client.calls("prompt.submit").first?.params["text"]?.string, result.text)
        XCTAssertNil(LiveChatSession.sentTitles.prompt(forTitle: result.display))
        XCTAssertTrue(h.drafts.isEmpty)
        XCTAssertTrue(h.notices.last?.contains("Call History") == true)
        XCTAssertEqual(history.load(for: id).first?.result, .failed)
        PhoneChatDelivery.deliverWaiting(in: live, controller: calls)
        XCTAssertEqual(h.client.calls("prompt.submit").count, 1)
    }

    @MainActor func testUnwritableHistoryPausesDeliveryUntilADurableRetry() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hq-phone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = PhoneHistoryStore(directory: folder)
        var call = PhoneHistoryTests.call(1)
        call.result = .pending
        XCTAssertTrue(history.save([call], for: "acct"))
        let calls = try controller("acct", history: history)
        var deliveries = 0
        calls.chatSender = { _ in { _ in deliveries += 1 } }

        // A regular file in place of the folder fails writes even when running with elevated privileges.
        try FileManager.default.removeItem(at: folder)
        try Data([0]).write(to: folder)
        calls.deliverPending(matching: { _ in true }, send: { _ in deliveries += 1 })
        XCTAssertEqual(deliveries, 0)
        XCTAssertTrue(calls.historySaveFailed)
        XCTAssertEqual(calls.calls.first?.result, .pending)
        XCTAssertNil(calls.calls.first?.resultFingerprint)

        try FileManager.default.removeItem(at: folder)
        calls.retryHistorySave()
        calls.retryHistorySave()
        XCTAssertFalse(calls.historySaveFailed)
        XCTAssertEqual(deliveries, 1)
        XCTAssertEqual(history.load(for: "acct").first?.result, .sent)
        XCTAssertNotNil(history.load(for: "acct").first?.resultFingerprint)
    }

    @MainActor func testConnectIsReadOnlyAndSaveVerifiesTheSelection() async throws {
        let script = SetupScript()
        let model = try freshSettings(script)
        await model.connect("  KEYTEST\n")
        XCTAssertNil(model.error)
        XCTAssertEqual(model.status, "Finish Setup")
        XCTAssertEqual(model.draft.number, "+12125550100")
        XCTAssertEqual(model.draft.connection, "conn-1")
        XCTAssertEqual(model.draft.assistant, "assistant-1")
        XCTAssertFalse(model.controller.ready)
        XCTAssertTrue(model.canSave)
        XCTAssertTrue(samplehostStub.seen.allSatisfy { $0.method == "GET" })
        await model.save()
        XCTAssertTrue(model.ready)
        XCTAssertTrue(model.controller.ready)
        XCTAssertTrue(samplehostStub.seen.contains { $0.path.hasSuffix("outbound_voice_profiles/profile-1") })
        XCTAssertTrue(samplehostStub.seen.allSatisfy { $0.method == "GET" }, "An already matching setup needs no remote edits")
        let saved = try XCTUnwrap(model.saved)
        XCTAssertFalse(String(reflecting: saved).contains(Self.key))
        XCTAssertFalse(String(describing: Mirror(reflecting: saved).children.map(\.value)).contains(Self.key))
        script.profileEnabled = false
        await model.load(force: true)
        XCTAssertFalse(model.ready)
        XCTAssertFalse(model.controller.ready)
        XCTAssertEqual(model.status, "Setup Needs Attention")
        script.profileEnabled = true
        await model.load() // Returning after a repair rechecks a previously failed read.
        XCTAssertTrue(model.controller.ready)
    }

    @MainActor func testRejectedOrPartlyReadableReplacementKeepsWorkingKeyAndHistory() async throws {
        let script = SetupScript()
        let model = try freshSettings(script)
        await model.connect(Self.key)
        await model.save()
        let calls = model.controller
        let id = try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Ask")
        XCTAssertThrowsError(try calls.disconnect(try XCTUnwrap(model.saved)))
        await calls.hangup(id)
        let original = calls.setup
        await model.connect("KEYREJECTED")
        XCTAssertTrue(model.error?.contains("didn't accept") == true)
        XCTAssertEqual(calls.setup, original)
        XCTAssertTrue(calls.ready)
        script.appStatus = 403
        await model.connect("KEYRESTRICTED")
        XCTAssertTrue(model.error?.contains("permissions") == true)
        XCTAssertEqual(calls.setup, original)
        script.appStatus = 200
        script.hasNumber = false
        await model.connect("KEYNEWACCOUNT")
        XCTAssertEqual(calls.setup?.apiKey, "KEYNEWACCOUNT")
        XCTAssertNil(calls.setup?.fromNumber)
        XCTAssertFalse(calls.ready)
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(calls.calls.map(\.id), [id])
        model.disconnect()
        XCTAssertNil(calls.setup)
        XCTAssertTrue(calls.calls.isEmpty)
    }

    @MainActor func testUnreadableKeychainItemIsNotAnEmptyAccount() async throws {
        let script = SetupScript()
        let model = try freshSettings(script)
        let account = model.controller.accountID
        try store.save(PhoneSetup(apiKey: ""), for: account) // unreadable legacy item
        await model.load()
        XCTAssertTrue(model.keyUnavailable)
        XCTAssertFalse(model.canChange)
        await model.connect("KEYREPLACEMENT")
        XCTAssertTrue(samplehostStub.seen.isEmpty)
        XCTAssertThrowsError(try store.read(for: account))
        XCTAssertTrue(model.damagedSetup)
        try store.save(PhoneSetup(apiKey: Self.key), for: account)
        model.disconnect() // The item recovered while the confirmation was on screen.
        XCTAssertEqual(try store.read(for: account)?.apiKey, Self.key)
        await model.load(force: true)
        XCTAssertFalse(model.keyUnavailable)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.saved?.apiKey, Self.key)
        try store.save(PhoneSetup(apiKey: ""), for: account)
        await model.load(force: true)
        model.disconnect()
        XCTAssertNil(try store.read(for: account))
        XCTAssertEqual(model.status, "Not Connected")
    }

    @MainActor func testInvalidCredentialsAndPartialInventoryDoNotSaveOrOfferToCreate() async throws {
        let script = SetupScript()
        let model = try freshSettings(script)
        for key in ["  ", "Bearer KEYTEST", "KEYTEST\nNext", "KEYTEST\u{200b}"] {
            await model.connect(key)
            XCTAssertNotNil(model.error)
        }
        XCTAssertTrue(samplehostStub.seen.isEmpty)
        script.appStatus = 503
        await model.connect(Self.key)
        XCTAssertNil(model.resources)
        XCTAssertNil(model.controller.setup)
        XCTAssertFalse(model.ready)
        await model.configureConnection(repair: false)
        await model.createAssistant()
        XCTAssertTrue(samplehostStub.seen.allSatisfy { $0.method == "GET" })
    }

    @MainActor func testChangedRoutingRequiresARefreshAndAlreadyLinkedNumbersNeverGetPatched() async throws {
        let script = SetupScript()
        script.numberConnection = "previous"
        let model = try freshSettings(script)
        await model.connect(Self.key)
        XCTAssertTrue(model.needsLink)
        script.numberConnection = "changed"
        await model.save()
        XCTAssertTrue(model.error?.contains("routing changed") == true)
        XCTAssertFalse(model.ready)
        script.numberConnection = "conn-1"
        await model.save()
        XCTAssertTrue(model.ready)
        XCTAssertTrue(samplehostStub.seen.allSatisfy { $0.method == "GET" })
    }

    @MainActor func testNoLinkBeforePreflightAndNoReadyOnFailedLink() async throws {
        let script = SetupScript()
        script.numberConnection = "texml-1"
        let model = try freshSettings(script)
        await model.connect(Self.key)
        XCTAssertTrue(model.needsLink)
        model.draft.recordCalls = true
        script.profileEnabled = false
        await model.save()
        XCTAssertFalse(model.controller.ready)
        XCTAssertTrue(samplehostStub.seen.allSatisfy { $0.method == "GET" })
        script.profileEnabled = true
        script.failLink = true
        await model.save()
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.ready)
        XCTAssertNil(model.saved?.connectionID)
        XCTAssertEqual(samplehostStub.seen.filter { $0.method == "PATCH" }.count, 1)
        XCTAssertFalse(samplehostStub.seen.contains { $0.method == "POST" })
        script.failLink = false
        await model.save()
        XCTAssertTrue(model.ready)
        XCTAssertTrue(model.saved?.records == true)
        XCTAssertEqual(samplehostStub.seen.filter { $0.method == "PATCH" }.count, 2)
        XCTAssertEqual(samplehostStub.seen.filter { $0.method == "POST" }.count, 1)
    }

    @MainActor func testUnconfirmedRecordingChangeAndBadDialResponseAreNotSuccess() async throws {
        let script = Script()
        samplehostStub.reset { @Sendable seen in
            if seen.method == "POST" && seen.path.hasSuffix("/assistant-1") { return (200, [:]) }
            if seen.path == "/v2/calls" { return (200, ["data": ["call_control_id": " "]]) }
            return script.route(seen)
        }
        let calls = try controller()
        var setup = try XCTUnwrap(calls.setup)
        setup.recordCalls = true
        try calls.saveSetup(setup, replacing: calls.setup)
        do {
            try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Confirm")
            XCTFail("Dialed without verifying the assistant")
        } catch { XCTAssertTrue(phoneMessage(error).contains("confirm the recording")) }
        XCTAssertFalse(samplehostStub.seen.contains { $0.path == "/v2/calls" })
        setup.recordCalls = false
        try calls.saveSetup(setup, replacing: calls.setup)
        do {
            try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Confirm")
            XCTFail("Missing the call handle")
        } catch { XCTAssertEqual(error as? samplehostError, .unexpected(200)) }
        XCTAssertFalse(calls.hasActiveCall)
    }

    @MainActor func testInventoryPagesAndAuthoritativeCountryForSharedPrefix() async throws {
        samplehostStub.reset { @Sendable seen in
            let page = seen.query["page[number]"] ?? "1"
            let item: [String: Any]
            switch seen.path {
            case "/v2/phone_numbers":
                item = ["id": "n\(page)", "phone_number": "+1416555010\(page)", "country_iso_alpha2": "CA",
                        "status": page == "1" ? "pending" : "active"]
            case "/v2/call_control_applications": item = ["id": "c\(page)"]
            case "/v2/outbound_voice_profiles": item = ["id": "p\(page)"]
            default: return (404, [:])
            }
            return (200, ["data": [item], "meta": ["total_pages": 2]])
        }
        let api = api()
        let numbers = try await api.phoneNumbers()
        let apps = try await api.callControlApps()
        let profiles = try await api.voiceProfiles()
        XCTAssertEqual(numbers.map(\.id), ["n2"])
        XCTAssertEqual(numbers.first?.country, "CA")
        XCTAssertEqual(apps.map(\.id), ["c1", "c2"])
        XCTAssertEqual(profiles.compactMap(\.id), ["p1", "p2"])
    }

    @MainActor func testProvisionDoesNotGuessWhenReadsFailOrWebhookIsInvalid() async {
        samplehostStub.reset { @Sendable _ in (503, [:]) }
        for bad in ["http://example.com/hook", "https://name@example.com/hook", "https:///hook", "https://example.com/#fragment"] {
            do {
                _ = try await api().provisionVoiceConnection(for: nil, webhookURL: bad)
                XCTFail("Accepted \(bad)")
            } catch { XCTAssertTrue(phoneMessage(error).lowercased().contains("webhook")) }
        }
        XCTAssertTrue(samplehostStub.seen.isEmpty)
        do {
            _ = try await api().repairVoiceConnection(connectionID: "existing", for: nil)
            XCTFail("Network trouble is not a missing application")
        } catch { XCTAssertEqual(error as? samplehostError, .unexpected(503)) }
        do {
            _ = try await api().ensureVoiceProfile(country: "CA")
            XCTFail("Failed reads must never trigger creation")
        } catch { XCTAssertEqual(error as? samplehostError, .unexpected(503)) }
        XCTAssertTrue(samplehostStub.seen.allSatisfy { $0.method == "GET" })
    }

    @MainActor func testArbitraryHTTPSBaseCannotReceiveTheKey() async throws {
        samplehostStub.reset { @Sendable _ in (200, ["data": []]) }
        let other = samplehostAPI(key: Self.key, base: try XCTUnwrap(URL(string: "https://example.com/v2")), session: samplehostStub.session)
        do { _ = try await other.phoneNumbers(); XCTFail("Attempted to send the key") }
        catch { XCTAssertEqual(error as? samplehostError, .refusedURL) }
        XCTAssertTrue(samplehostStub.seen.isEmpty)
        XCTAssertEqual(api().failure(status: 429, Data()), .rateLimited)
    }

    @MainActor func testApprovedDetailsDriveTheExactDialAndPerCallOptOut() async throws {
        let script = Script()
        samplehostStub.reset(script.route)
        let setup = PhoneSetup(apiKey: Self.key, fromNumber: "+12125550100", connectionID: "conn-1",
                               assistantID: "assistant-1", ownerName: "Alex", recordCalls: true)
        let intent = try PhoneStartIntent.review(setup: setup, session: "shared", profile: "work", to: "(212) 555-0142",
                                                 purpose: " Ask for a copy ", voicemail: .leaveMessage, name: "Alex", botName: "Echo",
                                                 callingOwner: false, greeting: "I'm calling about the records.",
                                                 chatContext: nil, sendResult: false)
        XCTAssertFalse(intent.callingOwner, "Explicit Someone Else wins over a name match")
        XCTAssertTrue(intent.openingLine.contains("this call is being recorded"))
        let controller = try controller(setup: setup)
        let id = try await controller.place(intent, suggested: true)
        let dial = try XCTUnwrap(samplehostStub.seen.first { $0.path == "/v2/calls" })
        let assistant = try XCTUnwrap(dial.json["assistant"] as? [String: Any])
        XCTAssertEqual(assistant["greeting"] as? String, intent.openingLine)
        XCTAssertTrue((assistant["instructions"] as? String)?.contains("outbound phone call for Alex") == true)
        XCTAssertEqual(dial.json["to"] as? String, "+12125550142")
        XCTAssertEqual(controller.call(id)?.purpose, "Ask for a copy")
        XCTAssertEqual(controller.call(id)?.result, .off)
        let previous = try XCTUnwrap(controller.call(id))
        let restored = try JSONDecoder().decode(PhoneCallRecord.self, from: JSONEncoder().encode(previous))
        XCTAssertEqual(restored.repeatProposal(leave: false).greeting, intent.greeting)
        XCTAssertFalse(restored.repeatProposal(leave: false).greeting?.contains("being recorded") == true)
        XCTAssertEqual(restored.result, .off)
        XCTAssertEqual(controller.call(id)?.profile, "work")
        XCTAssertTrue(controller.call(id)?.belongs(to: "work") == true)
        XCTAssertFalse(controller.call(id)?.belongs(to: "personal") == true)
        controller.migrateSession(from: ["shared"], to: "wrong", profile: "personal")
        XCTAssertEqual(controller.call(id)?.sessionID, "shared")
        controller.migrateSession(from: ["shared"], to: "correct", profile: "work")
        XCTAssertEqual(controller.call(id)?.sessionID, "correct")
        await controller.endAll()
    }

    @MainActor func testReviewRefusesStaleSettingsAndOversizeEditsBeforeNetworking() async throws {
        samplehostStub.reset { @Sendable _ in (500, [:]) }
        let calls = try controller()
        var setup = try XCTUnwrap(calls.setup)
        func review(_ purpose: String, greeting: String? = nil) throws -> PhoneStartIntent {
            try PhoneStartIntent.review(setup: setup, session: "s1", profile: nil, to: "+12125550142", purpose: purpose,
                                        voicemail: .hangUp, name: nil, botName: nil, callingOwner: false,
                                        greeting: greeting, chatContext: nil, sendResult: true)
        }
        XCTAssertThrowsError(try review(String(repeating: "a", count: PhoneProposal.maxGoal + 1)))
        XCTAssertThrowsError(try review("Ask", greeting: String(repeating: "a", count: PhoneProposal.maxGreeting + 1)))
        var approved = try review("Ask")
        approved.setupRevision = calls.setupRevision
        setup.apiKey = "KEYROTATED"
        try calls.saveSetup(setup, replacing: calls.setup)
        do { try await calls.place(approved, suggested: false); XCTFail("Stale key with otherwise identical selections") }
        catch { XCTAssertTrue(phoneMessage(error).contains("review")) }
        let intent = try review("Ask")
        setup.recordCalls = true
        try calls.saveSetup(setup, replacing: calls.setup)
        do { try await calls.place(intent, suggested: false); XCTFail("Stale recording choice") }
        catch { XCTAssertTrue(phoneMessage(error).contains("review")) }
        XCTAssertTrue(samplehostStub.seen.isEmpty)
    }

    @MainActor func testTurningOffSharingCancelsWaitingResultsEvenWhenOffline() async throws {
        let script = Script()
        script.alive = false
        script.events = Self.events(answered: true)
        samplehostStub.reset(script.route)
        let calls = try controller()
        calls.resultQuiet = 0
        let id = try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Ask")
        await calls.refresh(id)
        XCTAssertEqual(calls.call(id)?.result, .pending)
        let settings = PhoneSettingsModel(controller: calls)
        samplehostStub.reset { @Sendable _ in (503, [:]) }
        await settings.load()
        XCTAssertNotNil(settings.error)
        let requestCount = samplehostStub.seen.count
        settings.setSharing(false)
        XCTAssertEqual(calls.call(id)?.result, .off)
        settings.setSharing(true)
        calls.deliverPending(matching: { _ in true }) { _ in XCTFail("Re-enabled sharing must not release a previous transcript") }
        XCTAssertEqual(samplehostStub.seen.count, requestCount)
    }

    @MainActor func testMissingCredentialBlocksPendingDelivery() async throws {
        let script = Script()
        script.alive = false
        script.events = Self.events(answered: true)
        samplehostStub.reset(script.route)
        let calls = try controller()
        calls.resultQuiet = 0
        let id = try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Ask")
        await calls.refresh(id)
        XCTAssertEqual(calls.call(id)?.result, .pending)
        store.delete(for: calls.accountID)
        calls.deliverPending(matching: { _ in true }) { _ in XCTFail("No permission to share") }
        XCTAssertEqual(calls.call(id)?.result, .pending)
    }

    @MainActor func testVerdictCanPrecedeLastWordsEvenWhenSharingIsOff() async throws {
        for sharing in [true, false] {
            let script = Script()
            script.alive = false
            script.events = Self.events(answered: true)
            script.messages = []
            samplehostStub.reset(script.route)
            var clock = Date(timeIntervalSince1970: 50_000)
            let setup = PhoneSetup(apiKey: Self.key, fromNumber: "+12125550100", connectionID: "conn-1",
                                   assistantID: "assistant-1", sendResults: sharing)
            let calls = try controller(setup: setup)
            calls.now = { clock }
            var sent: [PhoneResultMessage] = []
            calls.chatSender = { _ in { sent.append($0) } }
            let id = try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Check in")
            await calls.refresh(id)
            XCTAssertTrue(calls.call(id)?.settled == true)
            XCTAssertFalse(calls.call(id)?.done == true)
            clock.addTimeInterval(2.1)
            script.messages = [["role": "user", "text": "See you Thursday.", "created_at": "2026-01-01T00:00:04.000Z"]]
            await calls.refresh(id)
            XCTAssertTrue(sent.isEmpty)
            XCTAssertEqual(calls.call(id)?.theirLines.last, "See you Thursday.")
            clock.addTimeInterval(2.1)
            await calls.refresh(id)
            XCTAssertTrue(calls.call(id)?.done == true)
            XCTAssertEqual(sent.count, sharing ? 1 : 0)
            if sharing { XCTAssertTrue(sent.first?.text.contains("See you Thursday.") == true) }
        }
    }

    @MainActor func testFailedOrphanHangupStaysActiveAndRetriesTheSameCommand() async throws {
        let script = Script()
        script.events = [["name": "call.conversation.start_failed", "occurred_at": "2026-11-21 12:36:44.000000",
                          "payload": ["payload": ["error": "model unavailable"]]]]
        samplehostStub.reset { @Sendable request in
            if request.path.hasSuffix("/actions/hangup"), samplehostStub.seen.filter({ $0.path == request.path }).count == 1 {
                return (503, [:])
            }
            return script.route(request)
        }
        let calls = try controller()
        let id = try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Check in")
        await calls.refresh(id)
        XCTAssertTrue(calls.hasActiveCall)
        XCTAssertEqual(calls.call(id)?.failedAction, .hangUp)
        await calls.refresh(id)
        let commands = samplehostStub.seen.filter { $0.path.hasSuffix("/actions/hangup") }.compactMap { $0.json["command_id"] as? String }
        XCTAssertEqual(commands.count, 2)
        XCTAssertEqual(Set(commands).count, 1)
        XCTAssertEqual(calls.call(id)?.state, .ended)
    }

    @MainActor func testMalformedStatusDoesNotEndALiveCallOrAbandonFailedHangup() async throws {
        let script = Script()
        samplehostStub.reset { @Sendable seen in
            if seen.method == "GET", seen.path.hasPrefix("/v2/calls/") { return (200, ["data": [:]]) }
            if seen.path.hasSuffix("/actions/hangup") { return (503, [:]) }
            return script.route(seen)
        }
        let calls = try controller()
        let id = try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Check in")
        await calls.refresh(id)
        XCTAssertNotNil(calls.call(id)?.watchIssue)
        await calls.endAll()
        XCTAssertTrue(calls.hasActiveCall)
        XCTAssertEqual(calls.call(id)?.failedAction, .hangUp)
        calls.stopAndClear()
    }

    @MainActor func testAnswerAndWhisperRetriesUseIdsForExactlyOneIntent() async throws {
        let script = Script()
        samplehostStub.reset { @Sendable seen in
            seen.path.hasSuffix("/actions/ai_assistant_add_messages") ? (503, [:]) : script.route(seen)
        }
        let calls = try controller()
        let id = try await calls.place(sessionID: "s1", to: "+12125550142", purpose: "Check in")
        await calls.refresh(id)
        let question = try XCTUnwrap(calls.call(id)?.question)
        for text in ["Morning", "Morning", "Afternoon"] { await calls.answer(id, question: question, with: text) }
        XCTAssertEqual(calls.call(id)?.failedAction, .answer(question, "Afternoon"))
        for text in ["Ask now", "Ask now", "Wait"] { await calls.tell(id, text) }
        XCTAssertEqual(calls.call(id)?.failedAction, .tell("Wait"))
        let ids = addMessages.compactMap { $0.json["command_id"] as? String }
        XCTAssertEqual(ids.count, 6)
        if ids.count == 6 {
            XCTAssertEqual(ids[0], ids[1])
            XCTAssertEqual(ids[3], ids[4])
            XCTAssertEqual(Set(ids).count, 4)
        }
        await calls.endAll()
    }
}
