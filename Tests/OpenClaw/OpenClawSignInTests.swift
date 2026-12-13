// Unit tests for Phase 3 OpenClaw sign-in UX: engine picker, probe auto-detect, ws(s):// auto-select,
// device-pairing approval flow with Ed25519 keypair reuse, auth rejection copy, and GatewayNaming.

import Foundation
import Testing
@testable import HermesHQNative

@MainActor
private final class FakeOpenClawSignInDriver: SignInDriving {
    var probeHandler: (String) async -> SignInOptions = { _ in
        SignInOptions(reachable: false, offersNous: false, offersPassword: false)
    }
    var openClawHandler: (_ address: String, _ token: String?, _ bootstrapToken: String?, _ password: String?, _ label: String?, _ existingKey: Data?) async throws -> Void = { _, _, _, _, _, _ in }

    var accessByAddress: [String: CloudflareAccess] = [:]
    private(set) var selectedAccess: CloudflareAccess?
    func savedAccess(for address: String) -> CloudflareAccess? { accessByAddress[address] }
    func useAccess(_ access: CloudflareAccess?) { selectedAccess = access }

    private(set) var recordedOpenClawCalls: [(address: String, token: String?, bootstrapToken: String?, password: String?, label: String?, key: Data?, limitedAccess: Bool)] = []

    func probe(_ address: String) async -> SignInOptions {
        await probeHandler(address)
    }

    func signInWithPassword(address: String, username: String, password: String) async throws {}
    func signInWithNous(address: String) async throws {}

    func signInWithOpenClaw(address: String, token: String?, password: String?, label: String?, existingKey: Data?) async throws {
        try await signInWithOpenClaw(address: address, token: token, bootstrapToken: nil, password: password, label: label, existingKey: existingKey)
    }

    func signInWithOpenClaw(address: String, token: String?, bootstrapToken: String?, password: String?,
                            label: String?, existingKey: Data?, limitedAccess: Bool = false) async throws {
        recordedOpenClawCalls.append((address, token, bootstrapToken, password, label, existingKey, limitedAccess))
        try await openClawHandler(address, token, bootstrapToken, password, label, existingKey)
    }
}

@Suite("OpenClaw Sign-In UI")
@MainActor
struct OpenClawSignInTests {

    @Test("Probe auto-detects OpenClaw and switches engine; reachable Hermes switches back")
    func probeAutoDetectsEngine() async {
        let driver = FakeOpenClawSignInDriver()
        driver.probeHandler = { address in
            if address.contains("18789") {
                return SignInOptions(reachable: true, offersNous: false, offersPassword: false, isOpenClaw: true)
            }
            return SignInOptions(reachable: true, offersNous: true, offersPassword: true, isOpenClaw: false)
        }

        let model = SignInModel(driver: driver, onOutcome: { _ in })
        model.delay = .milliseconds(5)
        #expect(model.engine == .hermes)

        model.address = "127.0.0.1:18789"
        model.ask()
        await model.probeTask?.value

        #expect(model.engine == .openclaw)
        #expect(model.openClawDetected == true)
        #expect(model.note == nil)

        // Switching to a Hermes address flips back cleanly
        model.address = "hermes.example.com"
        model.ask()
        await model.probeTask?.value

        #expect(model.engine == .hermes)
        #expect(model.openClawDetected == false)
    }

    @Test("Typing ws:// or wss:// auto-selects OpenClaw and passes looksLikeAddress")
    func wsSchemeSelectsOpenClaw() {
        let driver = FakeOpenClawSignInDriver()
        let model = SignInModel(driver: driver, onOutcome: { _ in })
        model.delay = .seconds(60)

        #expect(SignInAddress.looksLikeAddress("ws://127.0.0.1:18789"))
        #expect(SignInAddress.looksLikeAddress("wss://claw.example.com:18789"))
        #expect(SignInAddress.looksLikeAddress("localhost:18789"))

        model.address = "wss://claw.example.com:18789"
        #expect(model.engine == .openclaw)
    }

    @Test("Device pairing prompt shows approve command and reuses the same Ed25519 key on retry")
    func pairingPromptReusesKeypair() async throws {
        let driver = FakeOpenClawSignInDriver()
        var attempt = 0
        driver.openClawHandler = { _, _, _, _, _, _ in
            attempt += 1
            if attempt == 1 {
                throw SignInError("pairing-required", detail: "approve device", pairingRequestId: "pair-77")
            }
        }

        var outcomes: [SignInOutcome] = []
        let model = SignInModel(driver: driver, onOutcome: { outcomes.append($0) })
        model.delay = .seconds(60)
        model.successHaptic = {}
        model.engine = .openclaw
        model.address = "127.0.0.1:18789"
        model.openClawSecret = "tok-abc"
        model.name = "My Claw"

        // First attempt triggers pairing prompt (no red error)
        model.signInWithOpenClaw()
        await model.attemptTask?.value

        #expect(model.error == nil)
        #expect(model.pendingPairing?.requestId == "pair-77")
        #expect(model.pendingPairing?.command == "openclaw devices approve pair-77")
        #expect(outcomes.isEmpty)
        let firstKey = try #require(driver.recordedOpenClawCalls.first?.key)
        #expect(firstKey.count == 32)
        #expect(driver.recordedOpenClawCalls.first?.token == "tok-abc")
        #expect(driver.recordedOpenClawCalls.first?.password == nil)
        #expect(driver.recordedOpenClawCalls.first?.label == "My Claw")

        // Second attempt ("I've Approved It") reuses the exact same Ed25519 key and succeeds
        model.signInWithOpenClaw()
        await model.attemptTask?.value

        #expect(driver.recordedOpenClawCalls.count == 2)
        #expect(driver.recordedOpenClawCalls[1].key == firstKey)
        #expect(model.pendingPairing == nil)
        #expect(model.openClawSecret.isEmpty)
        #expect(outcomes == [.enter])
    }

    @Test("OpenClaw auth rejection shows OpenClaw copy and marks secret field invalid")
    func openClawAuthRejection() async {
        let driver = FakeOpenClawSignInDriver()
        driver.openClawHandler = { _, _, _, _, _, _ in
            throw SignInError("auth-rejected", detail: "bad token")
        }
        let model = SignInModel(driver: driver, onOutcome: { _ in })
        model.delay = .seconds(60)
        model.engine = .openclaw
        model.openClawAuthMode = .password
        model.address = "claw.example.com:18789"
        model.openClawSecret = "wrong-pass"

        model.signInWithOpenClaw()
        await model.attemptTask?.value

        #expect(model.error == SignInCopy.OpenClaw.authRejected)
        #expect(model.passwordInvalid == true)
        #expect(driver.recordedOpenClawCalls.first?.token == nil)
        #expect(driver.recordedOpenClawCalls.first?.password == "wrong-pass")
    }

    @Test("GatewayNaming labels OpenClaw accounts cleanly in rows")
    func gatewayNamingOpenClaw() throws {
        let url = try #require(URL(string: "http://127.0.0.1:18789"))
        let account = GatewayAccount(id: "http://127.0.0.1:18789|openclaw", baseURL: url, kind: .openclaw,
                                     username: nil, label: "Studio Claw", engine: .openclaw)
        let name = GatewayNaming.accountName(account)
        #expect(name == "OpenClaw")
        let row = GatewayNaming.row(url: url, label: "Studio Claw", accountName: name, hasSession: true)
        #expect(row.title == "Studio Claw")
        #expect(row.subtitle == "127.0.0.1:18789 · OpenClaw")
    }

    @Test("Applying a /pair qr setup code extracts URL and bootstrapToken and connects immediately")
    func setupCodeAppliesBootstrapTokenAndConnects() async throws {
        let driver = FakeOpenClawSignInDriver()
        var outcomes: [SignInOutcome] = []
        let model = SignInModel(driver: driver, onOutcome: { outcomes.append($0) })
        model.delay = .seconds(60)
        model.successHaptic = {}
        model.engine = .openclaw

        let json = #"{"url":"wss://claw.tail1234.ts.net","bootstrapToken":"boot-pair-88"}"#
        let code = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        model.openClawSetupCodeInput = "Setup code: \(code)"
        let ok = model.applyOpenClawSetupCodeInput(connectImmediately: true)
        #expect(ok == true)
        await model.attemptTask?.value

        #expect(driver.recordedOpenClawCalls.count == 1)
        #expect(driver.recordedOpenClawCalls[0].address == "https://claw.tail1234.ts.net")
        #expect(driver.recordedOpenClawCalls[0].bootstrapToken == "boot-pair-88")
        #expect(driver.recordedOpenClawCalls[0].token == nil)
        #expect(outcomes == [.enter])
    }

    @Test("Pasting a setup code into the Hermes address field auto-switches to OpenClaw and connects")
    func pastingSetupCodeInAddressAutoSwitches() async throws {
        let driver = FakeOpenClawSignInDriver()
        var outcomes: [SignInOutcome] = []
        let model = SignInModel(driver: driver, onOutcome: { outcomes.append($0) })
        model.delay = .seconds(60)
        model.successHaptic = {}
        #expect(model.engine == .hermes)

        let json = #"{"url":"ws://127.0.0.1:18789","bootstrapToken":"boot-local-11"}"#
        let code = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        model.address = code
        await model.attemptTask?.value

        #expect(model.engine == .openclaw)
        #expect(driver.recordedOpenClawCalls.count == 1)
        #expect(driver.recordedOpenClawCalls[0].address == "http://127.0.0.1:18789")
        #expect(driver.recordedOpenClawCalls[0].bootstrapToken == "boot-local-11")
        #expect(outcomes == [.enter])
    }

    @Test("Expired bootstrap token shows setup-code-expired copy and clears stored bootstrapToken")
    func expiredBootstrapTokenShowsClearCopy() async {
        let driver = FakeOpenClawSignInDriver()
        driver.openClawHandler = { _, _, _, _, _, _ in
            throw SignInError("bootstrap-token-invalid", detail: "expired")
        }
        let model = SignInModel(driver: driver, onOutcome: { _ in })
        model.delay = .seconds(60)
        let link = OpenClawSetupLink(host: "claw.tail1234.ts.net", port: 443, tls: true,
                                     bootstrapToken: "boot-old", token: nil, password: nil)
        model.applyOpenClawSetupLink(link, connectImmediately: true)
        await model.attemptTask?.value

        #expect(model.error == SignInCopy.OpenClaw.bootstrapTokenInvalid)
        #expect(model.openClawBootstrapToken == nil)
    }

    @Test("Pairing auto-retry silently polls with same keypair and throttles rapid repeats")
    func pairingAutoRetryReusesKeyAndThrottles() async throws {
        let driver = FakeOpenClawSignInDriver()
        var attempts = 0
        driver.openClawHandler = { _, _, _, _, _, _ in
            attempts += 1
            if attempts <= 2 {
                throw SignInError("pairing-required", detail: "pending", pairingRequestId: "pair-auto-9")
            }
        }
        var outcomes: [SignInOutcome] = []
        let model = SignInModel(driver: driver, onOutcome: { outcomes.append($0) })
        model.delay = .seconds(60)
        model.successHaptic = {}
        model.engine = .openclaw
        model.address = "ws://127.0.0.1:18789"

        model.signInWithOpenClaw()
        await model.attemptTask?.value
        #expect(model.pendingPairing?.requestId == "pair-auto-9")
        let key1 = try #require(driver.recordedOpenClawCalls.first?.key)

        let t0 = Date(timeIntervalSince1970: 1_000)
        model.retryPendingOpenClawPairingIfNeeded(now: t0)
        await model.attemptTask?.value
        #expect(driver.recordedOpenClawCalls.count == 2)
        #expect(driver.recordedOpenClawCalls[1].key == key1)
        #expect(model.pendingPairing?.requestId == "pair-auto-9")

        // Within 6s throttle window: no-op
        model.retryPendingOpenClawPairingIfNeeded(now: t0.addingTimeInterval(2))
        #expect(driver.recordedOpenClawCalls.count == 2)

        // Past 6s throttle window: retries and succeeds
        model.retryPendingOpenClawPairingIfNeeded(now: t0.addingTimeInterval(7))
        await model.attemptTask?.value
        #expect(driver.recordedOpenClawCalls.count == 3)
        #expect(driver.recordedOpenClawCalls[2].key == key1)
        #expect(model.pendingPairing == nil)
        #expect(outcomes == [.enter])
    }

    @Test("CLI JSON, oc-pair, QR and pasted messages keep the embedded route, credential and access")
    func modernPairingInputs() async throws {
        let payload = #"{"url":"wss://claw.example.com/Team%20One/socket/","bootstrapToken":"demo-code","expiresAtMs":4000000000000}"#
        let code = OpenClawDeviceIdentity.base64URL(Data(payload.utf8))
        let wrapper = #"{"setupCode":"\#(code)","gatewayUrl":"wss://other.example.com","access":"limited"}"#
        let message = "Setup code: " + code + "\nGateway: wss://claw.example.com/Team%20One/socket/"
        let link = try OpenClawSetupCode.parse("oc-pair://" + code).get()
        #expect(link.addressString == "wss://claw.example.com/Team%20One/socket")
        #expect(link.websocketURL?.path(percentEncoded: true) == "/Team%20One/socket")
        #expect(link.bootstrapToken == "demo-code")
        #expect(OpenClawSetupCode.parseStructured(SignInAddress.pasted(message)) == link)
        #expect(try OpenClawSetupCode.parse(#"{"host":"claw.example.com","tls":true}"#).get().port == 443)
        let driver = FakeOpenClawSignInDriver()
        let address = "https://claw.example.com/Team%20One/socket"
        let access = try #require(CloudflareAccess(clientId: "demo.access", clientSecret: "demo-secret"))
        driver.accessByAddress[address] = access
        let model = SignInModel(driver: driver, onSignedIn: {})
        model.delay = .seconds(60)
        model.successHaptic = {}
        model.openClawSetupCodeInput = wrapper
        #expect(model.applyOpenClawSetupCodeInput())
        await model.attemptTask?.value
        let attempt = try #require(driver.recordedOpenClawCalls.first)
        #expect(attempt.address == address)
        #expect(attempt.bootstrapToken == "demo-code")
        #expect(attempt.limitedAccess)
        #expect(driver.selectedAccess == access)
    }

    @Test("An expired code in a message never becomes a bare URL probe or a sign-in")
    func expiredBeforeDial() {
        let code = OpenClawDeviceIdentity.base64URL(Data(#"{"url":"wss://claw.example.com","bootstrapToken":"demo","expiresAtMs":1}"#.utf8))
        let message = "Setup code: \(code)\nGateway: wss://claw.example.com"
        #expect(OpenClawSetupCode.parse(message) == .failure(.expired))
        #expect(OpenClawSetupCode.parseStructured(message) == nil)
        let model = SignInModel(driver: FakeOpenClawSignInDriver(), onSignedIn: {})
        model.fill(address: SignInAddress.pasted(message))
        #expect(model.engine == .openclaw && model.openClawEntry == .setupCode)
        #expect(model.openClawSetupCodeError == OpenClawSetupCodeError.expired.userMessage)
        #expect(model.address.isEmpty && model.openClawBootstrapToken == nil)
        #expect(model.attemptTask == nil && model.probeTask == nil)
    }

    @Test("A gateway or auth method change cannot send the previous secret to a different destination")
    func manualAddressAndCredentials() async throws {
        let driver = FakeOpenClawSignInDriver()
        let model = SignInModel(driver: driver, address: "wss://Claw.example.com/Team", onSignedIn: {})
        await model.probeTask?.value
        #expect(model.engine == .openclaw && model.openClawEntry == .manual)
        model.heading = OnboardingCopy.addHeading
        #expect(model.displayHeading.contains("OpenClaw") && !model.displayHeading.contains("Hermes"))
        model.delay = .seconds(60)
        model.openClawSecret = "demo-token"
        model.accessId = "demo.access"
        model.accessSecret = "demo-access"
        model.address = "https://claw.example.com/Team/"
        #expect(model.openClawSecret == "demo-token" && model.access != nil)
        model.address = "wss://claw.example.com/team"
        #expect(model.openClawSecret.isEmpty && model.access == nil)
        model.openClawSecret = "demo-token"
        model.openClawAuthMode = .password
        #expect(model.openClawSecret.isEmpty)
        model.openClawSecret = "demo-password"
        model.address = "ws://other.example.com"
        model.signInWithOpenClaw()
        #expect(model.openClawSecret.isEmpty && model.addressInvalid)
        #expect(model.error == SignInCopy.OpenClaw.message(for: "insecure-url"))
        #expect(driver.recordedOpenClawCalls.isEmpty && model.attemptTask == nil)
        model.address = "wss://other.example.com:65536"
        model.signInWithOpenClaw()
        #expect(model.error == SignInCopy.OpenClaw.message(for: "invalid-url"))
        #expect(driver.recordedOpenClawCalls.isEmpty)
        model.engine = .hermes
        #expect(model.displayHeading == OnboardingCopy.addHeading)
    }

    @Test("Approval copies the exact request into chat and terminal only when it is one safe argument")
    func approvalCommands() {
        let commands = SignInCopy.OpenClaw.self
        #expect(commands.pairingChatCommand(requestId: "pair-77") == "/pair approve pair-77")
        #expect(commands.approveCommand(requestId: "pair-77") == "openclaw devices approve pair-77")
        for invalid in ["--latest", "latest", "pair one", "pair\nother", "pair;other", String(repeating: "a", count: 129)] {
            #expect(commands.approveCommand(requestId: invalid) == "openclaw devices list")
            #expect(commands.pairingChatCommand(requestId: invalid) == "/pair approve")
        }
    }

    @Test("Automatic pairing survives an outage, stops on expiry and keeps identity on rescan")
    func pairingRecoversAndStops() async throws {
        let driver = FakeOpenClawSignInDriver()
        var failures = ["pairing-required", "timeout", "bootstrap-token-invalid"]
        driver.openClawHandler = { _, _, _, _, _, _ in
            if !failures.isEmpty { throw SignInError(failures.removeFirst(), pairingRequestId: "pair-9") }
        }
        let model = SignInModel(driver: driver, onSignedIn: {})
        model.delay = .seconds(60)
        model.successHaptic = {}
        let link = OpenClawSetupLink(host: "claw.example.com", port: 443, tls: true, bootstrapToken: "code-one")
        model.applyOpenClawSetupLink(link)
        await model.attemptTask?.value
        let key = try #require(driver.recordedOpenClawCalls.first?.key)
        let start = Date()
        model.retryPendingOpenClawPairingIfNeeded(now: start)
        await model.attemptTask?.value
        #expect(model.pendingPairing?.requestId == "pair-9")
        #expect(model.error == SignInCopy.OpenClaw.message(for: "timeout"))
        model.retryPendingOpenClawPairingIfNeeded(now: start.addingTimeInterval(8))
        await model.attemptTask?.value
        #expect(model.pendingPairing == nil && model.openClawEntry == .setupCode)
        #expect(model.openClawBootstrapToken == nil && model.error == SignInCopy.OpenClaw.bootstrapTokenInvalid)
        model.retryPendingOpenClawPairingIfNeeded(now: start.addingTimeInterval(16))
        #expect(driver.recordedOpenClawCalls.count == 3)
        var fresh = link
        fresh.bootstrapToken = "code-two"
        model.applyOpenClawSetupLink(fresh)
        await model.attemptTask?.value
        #expect(driver.recordedOpenClawCalls.last?.key == key)
        #expect(driver.recordedOpenClawCalls.last?.bootstrapToken == "code-two")
    }

    @Test("Scope, signing key and device token stay bound to one gateway, including after restart")
    func reuseApprovedDeviceAndLimitScopes() throws {
        let vault = Fixtures.testVault("openclaw-pairing-\(UUID().uuidString)")
        defer { vault.removeAll() }
        let store = AccountStore(vault: vault)
        let service = SignInService(store: store)
        let base = try #require(URL(string: "https://claw.example.com/one"))
        let savedKey = OpenClawDeviceIdentity.generatePrivateKey()
        let newKey = OpenClawDeviceIdentity.generatePrivateKey()
        var saved = OpenClawCredentials(deviceToken: "device-one", devicePrivateKey: savedKey, clientId: "openclaw-ios")
        saved.operatorScopes = OpenClawFrame.limitedScopes
        let account = StoredAccount(url: base.absoluteString, username: StoredAccount.openClawUsername, engine: .openclaw, openclaw: saved)
        try store.save(account)
        let same = service.openClawSignInCredentials(base: base, token: nil, bootstrapToken: nil, password: nil, pendingKey: newKey)
        #expect(same == saved)
        let explicit = service.openClawSignInCredentials(base: base, token: "new", bootstrapToken: nil, password: nil, pendingKey: newKey)
        #expect(explicit.deviceToken == nil && explicit.token == "new" && explicit.devicePrivateKey == savedKey)
        let other = try #require(URL(string: "https://claw.example.com/two"))
        let fresh = service.openClawSignInCredentials(base: other, token: nil, bootstrapToken: nil, password: nil, pendingKey: newKey)
        #expect(fresh.deviceToken == nil && fresh.devicePrivateKey == newKey)
        let lan = try #require(URL(string: "http://gateway.local:18789"))
        let limited = service.openClawSignInCredentials(base: lan, token: nil, bootstrapToken: "code", password: nil, pendingKey: newKey)
        let wire = try OpenClawFrame.connectParams(credentials: limited, nonce: "n", challengeTs: nil, appVersion: "1")
        #expect(wire["scopes"]?.array?.compactMap(\.string) == OpenClawFrame.limitedScopes)
        #expect(!OpenClawFrame.limitedScopes.contains("operator.admin"))
        let hello: JSONValue = ["auth": ["role": "node", "deviceToken": "node-only", "deviceTokens": [
            ["role": "operator", "deviceToken": "operator-only"]
        ]]]
        #expect(OpenClawFrame.extractDeviceToken(from: hello) == "operator-only")
        try store.save(account.withoutSession)
        let prefill = SignInService.Prefill(address: base.absoluteString, username: nil, engine: .openclaw)
        #expect(service.restoreStateNow() == .signedOut(prefill: prefill))
    }
}
