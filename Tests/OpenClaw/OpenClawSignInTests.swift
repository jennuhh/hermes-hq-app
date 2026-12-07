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

    private(set) var recordedOpenClawCalls: [(address: String, token: String?, bootstrapToken: String?, password: String?, label: String?, key: Data?)] = []

    func probe(_ address: String) async -> SignInOptions {
        await probeHandler(address)
    }

    func signInWithPassword(address: String, username: String, password: String) async throws {}
    func signInWithNous(address: String) async throws {}

    func signInWithOpenClaw(address: String, token: String?, password: String?, label: String?, existingKey: Data?) async throws {
        try await signInWithOpenClaw(address: address, token: token, bootstrapToken: nil, password: password, label: label, existingKey: existingKey)
    }

    func signInWithOpenClaw(address: String, token: String?, bootstrapToken: String?, password: String?, label: String?, existingKey: Data?) async throws {
        recordedOpenClawCalls.append((address, token, bootstrapToken, password, label, existingKey))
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
}
