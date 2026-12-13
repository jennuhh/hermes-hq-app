// Security regressions for Wave 1 Apple App Logic findings:
// - SEC-H01 / PAR-01: Plugin update consent & TOCTOU fail-closed verification
// - SEC-H03 / AAD-02: samplehost sign-out cleanup & dictation takes clearing
// - SEC-H10 / AEI-01: Lock-screen authentication required on background App Intents & widget intents
// - SEC-M01 / AEI-05 + AAD-03: Strict HTTPS-only, no-userinfo OAuth URL validation

import AppIntents
import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Security app logic", .serialized) struct SecurityAppLogicTests {

    // MARK: - SEC-H01 / PAR-01: Plugin update consent & TOCTOU

    @Test func pluginUpdateConsentFailsClosedOnHeldAndChangedWithoutAutoEchoing() async {
        let heldCases: [(label: String, held: [String: Any])] = [
            ("changed packages", ["kind": "packages", "changed": true, "now": "tzdata, rogue-pkg"]),
            ("mismatched packages", ["kind": "packages", "changed": false, "now": "rogue-pkg"]),
            ("changed capabilities", ["kind": "capabilities", "changed": true, "now": ["Tools: exec_shell"]]),
            ("unapproved capabilities", ["kind": "capabilities", "changed": false, "now": ["Tools: read_files"]]),
            ("changed findings", ["kind": "findings", "changed": true, "now": [["high", "exec", "plugin.py", 10]]]),
            ("unapproved findings", ["kind": "findings", "changed": false, "now": [["medium", "env", "plugin.py", 4]]]),
            ("unknown held kind", ["kind": "unknown", "changed": true, "now": "anything"]),
        ]

        for entry in heldCases {
            var postBodies: [[String: Any]] = []
            let call: PushRegistrar.Call = { _, method, body in
                if method == "POST" {
                    if let body { postBodies.append(body) }
                    return (200, ["job": "job-\(postBodies.count)"])
                }
                return (200, ["state": "failed", "held": entry.held])
            }
            let approved = PluginUpdateConsent.Approved(packages: "tzdata")
            let outcome = await PluginUpdateConsent.applyChecked(
                profile: "default", name: "example-plugin", approved: approved, call: call,
                pollInterval: .milliseconds(2), retryDelay: .milliseconds(2), maxLooks: 5
            )
            #expect(outcome.result == .failed(PluginUpdateWords.changedSince), "must fail closed on \(entry.label)")
            #expect(!outcome.unchanged)
            #expect(postBodies.count == 1, "must never re-POST or echo server-returned held values for \(entry.label)")
            #expect((postBodies.first?["accept_capabilities"] as? Bool) == false)
            #expect((postBodies.first?["force"] as? Bool) == false)
        }
    }

    @Test func pluginUpdateOneDefaultsToUnapprovedCapabilitiesAndCaution() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sec-plugin-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let client = FakeGatewayClient()
        client.onCall { method, params in
            guard method == "plugins.manage", params["action"]?.string == "update" else { return .object(["ok": true]) }
            #expect(params["accept_capabilities"]?.bool != true, "must not auto-accept capabilities")
            #expect(params["force"]?.bool != true, "must not auto-force caution findings")
            return .object(["ok": false, "consent_required": true, "delta_lines": .array(["Tools: run_script"])])
        }
        let store = CapabilitiesStore(client: client)
        store.pluginLists = PluginListCache(root: root)
        let plugin = PluginInfo(name: "example-plugin", key: "example-plugin", version: "1.0.0", description: "",
                                source: "catalog", enabled: true, hasDesktopHalf: false, servers: [],
                                updateAvailable: true, catalogVersion: "1.1.0", catalogSha: nil, schema: [])
        let item = PluginUpdateFlow.Item(profile: "default", bot: "Otto", plugin: plugin)

        let result = await PluginUpdateFlow.updateOne(item, store: store, attempts: 1, retryDelay: .milliseconds(2))
        #expect(result == .consent(["Tools: run_script"]))
    }

    // MARK: - SEC-M01 / AEI-05 + AAD-03: OAuth URL validation

    @Test(arguments: [
        "javascript:alert(1)",
        "JAVASCRIPT:alert(1)",
        "file:///etc/passwd",
        "tel:+12125550100",
        "sms:+12125550100",
        "shortcuts://run-shortcut?name=test",
        "http://example.com/oauth/authorize",
        "http://127.0.0.1:8080/oauth/authorize",
        "https://",
        "https:///path-only",
        "https://user@example.com/oauth",
        "https://user:secret@example.com/oauth",
        "https://:secret@example.com/oauth",
        "https://@example.com/oauth",
        "https://example.com/oauth\nLocation: evil",
    ])
    func oauthStartSessionAndModelsRejectUnsafeURLs(_ badURL: String) {
        #expect(OAuthURLPolicy.validatedURL(badURL) == nil)
        #expect(OAuthStartSession(.object(["session_id": .string("s-1"), "auth_url": .string(badURL)])) == nil)
        #expect(OAuthStartSession(.object(["session_id": .string("s-1"), "verification_uri_complete": .string(badURL)])) == nil)
        #expect(OAuthStartSession(.object(["session_id": .string("s-1"), "verification_uri": .string(badURL)])) == nil)
        #expect(OAuthAccountLink(.object(["label": .string("Docs"), "url": .string(badURL)])) == nil)

        let disconnect = OAuthDisconnectResult(.object(["connections_url": .string(badURL)]),
                                               fallbackProvider: "example", fallbackMode: "disconnect")
        #expect(disconnect.connectionsURL == nil)

        let row = OAuthProviderRow(.object([
            "id": .string("example-oauth"),
            "docs_url": .string(badURL),
            "connections_url": .string(badURL),
            "links": .array([.object(["label": .string("Bad"), "url": .string(badURL)])]),
        ]))
        #expect(row != nil)
        #expect(row?.docsURL == nil)
        #expect(row?.connectionsURL == nil)
        #expect(row?.links.isEmpty == true)
    }

    @Test func oauthModelsAcceptValidHTTPSURLs() throws {
        let valid = "https://auth.example.com/oauth/authorize?client_id=demo&state=xyz"
        #expect(OAuthURLPolicy.validatedURL(valid)?.absoluteString == valid)

        let session = try #require(OAuthStartSession(.object(["session_id": .string("s-ok"), "auth_url": .string(valid)])))
        #expect(session.authURL == valid)

        let noURL = try #require(OAuthStartSession(.object(["session_id": .string("s-code"), "user_code": .string("ABCD-1234")])))
        #expect(noURL.authURL == nil && noURL.userCode == "ABCD-1234")

        let disconnect = OAuthDisconnectResult(.object(["connections_url": .string("https://example.com/connections")]),
                                               fallbackProvider: "example", fallbackMode: "disconnect")
        #expect(disconnect.connectionsURL == "https://example.com/connections")

        let row = try #require(OAuthProviderRow(.object([
            "id": .string("example-oauth"),
            "docs_url": .string("https://docs.example.com/oauth"),
            "connections_url": .string("https://example.com/connections"),
            "links": .array([.object(["label": .string("Account"), "url": .string("https://example.com/account")])]),
        ])))
        #expect(row.docsURL == "https://docs.example.com/oauth")
        #expect(row.connectionsURL == "https://example.com/connections")
        #expect(row.links.count == 1 && row.links.first?.url == "https://example.com/account")
    }

    // MARK: - SEC-H03 / AAD-02: samplehost sign-out & dictation takes cleanup

    @Test func phoneCallControllerSignOutClearsKeyHistoryAndCachedController() throws {
        let accountID = "sec-signout-\(UUID().uuidString)"
        let keyStore = PhoneKeyStore(service: "ai.hermes.test.samplehost.\(UUID().uuidString)")
        let historyDir = FileManager.default.temporaryDirectory.appending(path: "sec-phone-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            keyStore.removeAll()
            try? FileManager.default.removeItem(at: historyDir)
        }
        let historyStore = PhoneHistoryStore(directory: historyDir)

        try keyStore.save(
            PhoneSetup(apiKey: "KEYTEST-SIGN-OUT", fromNumber: "+12125550101", connectionID: "conn-1", assistantID: "asst-1"),
            for: accountID
        )
        let record = PhoneCallRecord(
            id: "call-1", sessionID: "sess-1", profile: "otto",
            to: "+12125550199", purpose: "Confirm appointment",
            placedAt: Date(timeIntervalSince1970: 1_700_000_000),
            hangupCommandID: "cmd-1"
        )
        historyStore.save([record], for: accountID)

        let controller = PhoneCallController(accountID: accountID, store: keyStore, history: historyStore)
        controller.autoPoll = false
        PhoneCallController.registerForTesting(controller)

        #expect(keyStore.load(for: accountID)?.apiKey == "KEYTEST-SIGN-OUT")
        #expect(historyStore.load(for: accountID).count == 1)
        #expect(controller.calls.count == 1)
        #expect(PhoneCallController.all.contains { $0.accountID == accountID })

        PhoneCallController.signOut(accountID: accountID, store: keyStore, history: historyStore)

        #expect(keyStore.load(for: accountID) == nil, "samplehost API key must be removed from Keychain on sign-out")
        #expect(historyStore.load(for: accountID).isEmpty, "Persisted call history must be deleted on sign-out")
        #expect(!FileManager.default.fileExists(atPath: historyStore.file(for: accountID).path))
        #expect(controller.calls.isEmpty, "In-memory calls must be cleared on sign-out")
        #expect(!PhoneCallController.all.contains { $0.accountID == accountID }, "Cached controller must be evicted on sign-out")
    }

    @Test func talkWiringAccountGoneClearsPendingTakesFolder() async throws {
        let folder = TalkCaptureCore.takesFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pending = folder.appending(path: "dictation-sec-test-\(UUID().uuidString).m4a")
        try Data("audio".utf8).write(to: pending)
        #expect(FileManager.default.fileExists(atPath: pending.path))

        TalkWiring.accountGone()

        // TalkCaptureCore.emptyTakesFolder() removes the folder asynchronously on AudioWork.
        for _ in 0..<50 where FileManager.default.fileExists(atPath: pending.path) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: pending.path), "Dictation takes folder must be emptied on account teardown")
    }

    // MARK: - SEC-H10 / AEI-01: Background App Intents require authentication

    @Test func backgroundAppIntentsRequireDeviceAuthentication() {
        #expect(AddTaskIntent.authenticationPolicy == .requiresAuthentication)
        #expect(GetTasksIntent.authenticationPolicy == .requiresAuthentication)
        #expect(CompleteTaskIntent.authenticationPolicy == .requiresAuthentication)
        #expect(RunJobIntent.authenticationPolicy == .requiresAuthentication)
        #expect(AskBotIntent.authenticationPolicy == .requiresAuthentication)
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 27.0, *) {
            #expect(CreateHQReminderIntent.authenticationPolicy == .requiresAuthentication)
        }
        #expect(TaskCheckOffIntent.authenticationPolicy == .requiresAuthentication)
        #endif
    }
}
