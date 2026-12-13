// Wave 2 Apple Networking, OpenClaw, and Terminal security regression tests:
// - SEC-M12 (AWP-07 + OpenClawTerminalView): OSC 52/8/title limits & sanitization, multi-line paste confirmation
// - SEC-M13 (ANA-04): PublicHostPolicy port/NAT64/Teredo/no-positive-cache, RemoteImageLoad peer-IP enforcement
// - SEC-M14 (ANA-06): OpenClawDiscovery strict Bonjour TXT validation & SignInModel cleartext ws:// confirmation
// - SEC-M15 (ANA-07): OpenClawConnection cross-device device.token.rotate non-overwrite
// - SEC-M16 (ANA-08 + sibling Int64(double) sites): connect.challenge overflow no-crash + future timestamp rejection

import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
import UIKit
@testable import HermesHQNative

@Suite("Security Wave 2: Net, OpenClaw, Terminal", .serialized)
struct SecurityWave2NetOpenClawTests {

    // MARK: - SEC-M13: PublicHostPolicy & RemoteImageLoad

    @Test("PublicHostPolicy restricts ports to 443 and blocks RFC 8215 NAT64 and Teredo")
    func publicHostPolicyPortsAndIPv6Ranges() {
        #expect(PublicHostPolicy.publicHTTPS(URL(string: "https://cdn.example.com/a.png")))
        #expect(PublicHostPolicy.publicHTTPS(URL(string: "https://cdn.example.com:443/a.png")))
        #expect(!PublicHostPolicy.publicHTTPS(URL(string: "https://cdn.example.com:8443/a.png")))
        #expect(!PublicHostPolicy.publicHTTPS(URL(string: "https://cdn.example.com:8080/a.png")))
        #expect(!PublicHostPolicy.publicHTTPS(URL(string: "https://93.184.216.34:444/a.png")))

        // RFC 8215 local-use NAT64: 64:ff9b:1::/48 must always be blocked even with a public embedded IPv4
        let nat64LocalPublic = PublicHostPolicy.addressBytes("64:ff9b:1::93.184.216.34")!
        let nat64Local = PublicHostPolicy.addressBytes("64:ff9b:1::1")!
        #expect(!PublicHostPolicy.publicAddress(nat64LocalPublic))
        #expect(!PublicHostPolicy.publicAddress(nat64Local))

        // Well-known NAT64 64:ff9b::/96 still judges by embedded IPv4
        #expect(PublicHostPolicy.publicAddress(PublicHostPolicy.addressBytes("64:ff9b::93.184.216.34")!))
        #expect(!PublicHostPolicy.publicAddress(PublicHostPolicy.addressBytes("64:ff9b::10.0.0.1")!))

        // Teredo 2001::/32 must be blocked
        let teredo = PublicHostPolicy.addressBytes("2001:0:4136:e378:8000:63bf:3fff:fdd2")!
        #expect(!PublicHostPolicy.publicAddress(teredo))

        // Global unicast IPv6 outside blocked ranges still allowed
        #expect(PublicHostPolicy.publicAddress(PublicHostPolicy.addressBytes("2606:2800:220:1:248:1893:25c8:1946")!))
    }

    @Test("PublicHosts does not cache positive DNS verdicts across rebinding")
    func publicHostsRefusesReboundDNS() async {
        let count = Mutex(0)
        let hosts = PublicHostPolicy.PublicHosts { _ in
            let n = count.withLock { c -> Int in
                c += 1
                return c
            }
            return n == 1 ? [[93, 184, 216, 34]] : [[10, 0, 0, 5]]
        }
        let url = URL(string: "https://rebind.example.com/photo.png")!
        #expect(await PublicHostPolicy.allowed(url, hosts: hosts))
        #expect(!(await PublicHostPolicy.allowed(url, hosts: hosts)), "rebound private IP must not hit a stale positive cache")
    }

    @Test("PublicHostPolicy.evaluatePeerAddresses enforces public peer IPs and fails closed on missing")
    func evaluatePeerAddressesVerdicts() {
        #expect(PublicHostPolicy.evaluatePeerAddresses(["93.184.216.34"]) == .allPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses(["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"]) == .allPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses(["93.184.216.34", "10.0.0.5"]) == .nonPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses(["127.0.0.1"]) == .nonPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses(["100.64.0.1"]) == .nonPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses(["64:ff9b:1::1"]) == .nonPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses(["2001:0:4136:e378:8000:63bf:3fff:fdd2"]) == .nonPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses(["not-an-ip"]) == .nonPublic)
        #expect(PublicHostPolicy.evaluatePeerAddresses([]) == .missing)
        #expect(PublicHostPolicy.evaluatePeerAddresses([nil, ""]) == .missing)
    }

    @Test("RemoteImageLoad rejects private peer IPs and missing peer metrics, accepts verified public peer")
    func remoteImageLoadPeerIPChecks() async throws {
        let png = Self.oneByOnePNG()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubImageURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        StubImageURLProtocol.body.withLock { $0 = png }

        func runLoad(reportedAddresses: [String?]?) async throws -> Data {
            let extractor: RemoteImageLoad.PeerAddressExtractor = if let addresses = reportedAddresses {
                { @Sendable _ in addresses }
            } else {
                { @Sendable metrics in metrics.transactionMetrics.map(\.remoteAddress) }
            }
            let load = RemoteImageLoad(ceiling: 1024 * 64, checksPeer: true, extractPeerAddresses: extractor) { _, _ in true }
            let request = URLRequest(url: URL(string: "https://cdn.example.com/pixel.png")!)
            return try await withCheckedThrowingContinuation { continuation in
                load.start(request, on: session, continuation)
            }
        }

        // Private IPv4 peer rejected
        await #expect(throws: RemoteImageFetch.Refused.self) {
            _ = try await runLoad(reportedAddresses: ["10.0.0.5"])
        }
        // Loopback peer rejected
        await #expect(throws: RemoteImageFetch.Refused.self) {
            _ = try await runLoad(reportedAddresses: ["127.0.0.1"])
        }
        // Tailscale CGNAT peer rejected
        await #expect(throws: RemoteImageFetch.Refused.self) {
            _ = try await runLoad(reportedAddresses: ["100.100.100.100"])
        }
        // Real URLProtocol transaction metrics with no remoteAddress fail closed
        await #expect(throws: RemoteImageFetch.Refused.self) {
            _ = try await runLoad(reportedAddresses: nil)
        }
        // Missing address in metrics fails closed
        await #expect(throws: RemoteImageFetch.Refused.self) {
            _ = try await runLoad(reportedAddresses: [])
        }
        // Public peer IP succeeds and returns decoded PNG bytes
        let data = try await runLoad(reportedAddresses: ["93.184.216.34"])
        #expect(data == png)
    }

    // MARK: - SEC-M14: OpenClawDiscovery Bonjour TXT validation & cleartext confirmation

    @Test("OpenClawDiscovery rejects malicious TXT records and sanitizes display names")
    func openClawDiscoveryTXTValidation() throws {
        // Valid tailnetDns
        let ts = try #require(OpenClawDiscovery.parseTXT(
            name: "mac-studio",
            type: "_openclaw-gw._tcp",
            domain: "local.",
            txt: ["tailnetDns": "studio.tail1234.ts.net", "gatewayPort": "443", "displayName": "Studio\u{202E}Mac\n\u{0007}HQ"]
        ))
        #expect(ts.address == "wss://studio.tail1234.ts.net")
        #expect(!ts.isCleartext)
        #expect(ts.name == "StudioMac HQ")

        // Valid .local and RFC 1918 lanHost
        let localWS = try #require(OpenClawDiscovery.parseTXT(
            name: "studio",
            type: "_openclaw-gw._tcp",
            domain: "local.",
            txt: ["lanHost": "studio.local", "gatewayTls": "0", "gatewayPort": "18789"]
        ))
        #expect(localWS.address == "ws://studio.local:18789")
        #expect(localWS.isCleartext)

        let rfc1918 = try #require(OpenClawDiscovery.parseTXT(
            name: "lan",
            type: "_openclaw-gw._tcp",
            domain: "local.",
            txt: ["lanHost": "192.168.1.42", "gatewayTls": "1", "gatewayPort": "18789"]
        ))
        #expect(rfc1918.address == "wss://192.168.1.42:18789")
        #expect(!rfc1918.isCleartext)

        // Malicious tailnetDns values rejected
        for badTailnet in [
            "evil.example.com",
            "box.ts.net.evil.example.com",
            "user@box.tail1234.ts.net",
            "box.tail1234.ts.net/inject",
            "box.tail1234.ts.net?x=1",
            "box.tail1234.ts.net#frag",
            "ts.net",
            ".ts.net",
            "-bad.tail1234.ts.net",
        ] {
            #expect(OpenClawDiscovery.parseTXT(name: "x", type: "_openclaw-gw._tcp", domain: "local.",
                                               txt: ["tailnetDns": badTailnet]) == nil,
                    "must reject tailnetDns: \(badTailnet)")
        }

        // Malicious lanHost values rejected (public domains/IPs, loopback, link-local, URL delimiters)
        for badLan in [
            "evil.example.com",
            "8.8.8.8",
            "127.0.0.1",
            "169.254.169.254",
            "100.64.0.1",
            "user@studio.local",
            "studio.local/path",
            "studio.local:9999",
            ".local",
            "010.0.0.1",
        ] {
            #expect(OpenClawDiscovery.parseTXT(name: "x", type: "_openclaw-gw._tcp", domain: "local.",
                                               txt: ["lanHost": badLan]) == nil,
                    "must reject lanHost: \(badLan)")
        }

        // Invalid ports rejected
        for badPort in ["0", "65536", "-1", "abc", "18789/foo"] {
            #expect(OpenClawDiscovery.parseTXT(name: "x", type: "_openclaw-gw._tcp", domain: "local.",
                                               txt: ["lanHost": "studio.local", "gatewayPort": badPort]) == nil,
                    "must reject port: \(badPort)")
        }

        // Long displayName capped
        let longName = String(repeating: "A", count: 120)
        let capped = try #require(OpenClawDiscovery.parseTXT(
            name: "s", type: "_openclaw-gw._tcp", domain: "local.",
            txt: ["lanHost": "10.0.0.5", "displayName": longName]
        ))
        #expect(capped.name.count == OpenClawDiscovery.maxDisplayNameLength)
    }

    @MainActor
    @Test("SignInModel gates cleartext ws:// discovered gateways behind confirmation")
    func signInModelCleartextDiscoveredConfirmation() async {
        let driver = StubOpenClawSignInDriver()
        let model = SignInModel(driver: driver, onOutcome: { _ in })
        model.delay = .seconds(60)

        let cleartext = DiscoveredOpenClawGateway(
            id: "lan-1",
            name: "LAN Claw",
            address: "ws://192.168.1.42:18789",
            detail: "192.168.1.42:18789",
            isLocalMachine: false
        )
        model.connectDiscoveredOpenClaw(cleartext)
        #expect(model.pendingCleartextGateway == cleartext)
        #expect(driver.addresses.isEmpty, "cleartext ws:// must wait for explicit confirmation")

        model.cancelCleartextDiscoveredOpenClaw()
        #expect(model.pendingCleartextGateway == nil)
        #expect(driver.addresses.isEmpty)

        model.connectDiscoveredOpenClaw(cleartext)
        model.confirmCleartextDiscoveredOpenClaw()
        await model.attemptTask?.value
        #expect(model.pendingCleartextGateway == nil)
        #expect(driver.addresses == ["http://192.168.1.42:18789"])

        let encryptedDriver = StubOpenClawSignInDriver()
        let encryptedModel = SignInModel(driver: encryptedDriver, onOutcome: { _ in })
        encryptedModel.delay = .seconds(60)
        let encrypted = DiscoveredOpenClawGateway(
            id: "ts-1",
            name: "Tailnet Claw",
            address: "wss://box.tail1234.ts.net",
            detail: "box.tail1234.ts.net",
            isLocalMachine: false
        )
        encryptedModel.connectDiscoveredOpenClaw(encrypted)
        await encryptedModel.attemptTask?.value
        #expect(encryptedModel.pendingCleartextGateway == nil)
        #expect(encryptedDriver.addresses == ["https://box.tail1234.ts.net"])
    }

    // MARK: - SEC-M15: Cross-device device.token.rotate non-overwrite

    @Test("device.token.rotate adopts token only when target and response deviceId match self")
    func deviceTokenRotateOwnershipPolicy() {
        let selfId = "dev-self-111"
        let otherId = "dev-other-222"
        let inBandOperator: JSONValue = [
            "tokenDelivery": "in-band",
            "role": "operator",
            "token": "tok-rotated",
        ]
        let inBandWithSelfId: JSONValue = [
            "deviceId": .string(selfId),
            "tokenDelivery": "in-band",
            "role": "operator",
            "token": "tok-rotated",
        ]
        let inBandWithOtherId: JSONValue = [
            "deviceId": .string(otherId),
            "tokenDelivery": "in-band",
            "role": "operator",
            "token": "tok-other",
        ]

        // Cross-device target must NEVER overwrite self token
        #expect(OpenClawConnection.shouldAdoptRotatedOperatorToken(
            method: "device.token.rotate", targetDeviceId: otherId, selfDeviceId: selfId, resultPayload: inBandOperator
        ) == nil)
        // Missing targetDeviceId fails closed
        #expect(OpenClawConnection.shouldAdoptRotatedOperatorToken(
            method: "device.token.rotate", targetDeviceId: nil, selfDeviceId: selfId, resultPayload: inBandOperator
        ) == nil)
        // Self target but response payload names another deviceId fails closed
        #expect(OpenClawConnection.shouldAdoptRotatedOperatorToken(
            method: "device.token.rotate", targetDeviceId: selfId, selfDeviceId: selfId, resultPayload: inBandWithOtherId
        ) == nil)
        // Self target with matching or omitted response deviceId succeeds
        #expect(OpenClawConnection.shouldAdoptRotatedOperatorToken(
            method: "device.token.rotate", targetDeviceId: selfId, selfDeviceId: selfId, resultPayload: inBandOperator
        ) == "tok-rotated")
        #expect(OpenClawConnection.shouldAdoptRotatedOperatorToken(
            method: "device.token.rotate", targetDeviceId: selfId, selfDeviceId: selfId, resultPayload: inBandWithSelfId
        ) == "tok-rotated")
    }

    @Test("OpenClawConnection ignores cross-device in-band operator rotation over loopback WebSocket")
    func crossDeviceRotateDoesNotOverwriteOwnTokenOverWire() async throws {
        let server = try Wave2LoopbackWSServer(challengeTSJSON: "\(Int64(Date().timeIntervalSince1970 * 1000))")
        defer { server.stop() }

        let persisted = Locked<[String]>([])
        let ready = Locked(0)
        let creds = OpenClawCredentials(
            token: nil,
            bootstrapToken: nil,
            password: nil,
            deviceToken: "tok-own-initial",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-ios"
        )
        let conn = OpenClawConnection(
            base: URL(string: "http://127.0.0.1:\(server.port)")!,
            credentials: creds,
            timing: OpenClawConnection.Timing(handshakeTimeout: .seconds(5), pingInterval: .seconds(60),
                                              maxReconnectSeconds: 1, baseReconnectSeconds: 0.15, backgroundGrace: 60),
            callbacks: OpenClawConnection.Callbacks(
                onReady: { _ in ready.mutate { $0 += 1 } },
                onEvent: { _, _, _ in },
                onState: { _ in },
                onFailure: { _ in },
                onRetryDue: { _ in },
                onDeviceToken: { tok in persisted.mutate { $0.append(tok) } }
            )
        )
        defer { Task { await conn.shutdown() } }
        await conn.start()

        for _ in 0..<60 where ready.value < 1 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(ready.value >= 1)

        // Rotate another device's operator token; mock server returns in-band token
        let res = try await conn.request("device.token.rotate", params: .object([
            "deviceId": .string("other-device-999"),
            "role": .string("operator"),
        ]), timeout: .seconds(5))
        #expect(res["token"]?.string == "tok-other-device")
        #expect(persisted.value.isEmpty, "cross-device rotation must never persist over this device's operator token")
    }

    // MARK: - SEC-M16: connect.challenge overflow no-crash + future skew rejection + sibling safe conversions

    @Test("OpenClawFrame handles ts: 1e20 without crashing and rejects future-dated challenges")
    func connectChallengeTimestampSafety() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMs: Int64 = 1_800_000_000_000

        // Overflow / non-finite / negative values never crash and return nil / reject
        #expect(OpenClawFrame.safeChallengeTimestampMs(from: .number(1e20)) == nil)
        #expect(OpenClawFrame.safeChallengeTimestampMs(from: .number(1e308)) == nil)
        #expect(OpenClawFrame.safeChallengeTimestampMs(from: .number(.infinity)) == nil)
        #expect(OpenClawFrame.safeChallengeTimestampMs(from: .number(.nan)) == nil)
        #expect(OpenClawFrame.safeChallengeTimestampMs(from: .number(-10)) == nil)
        #expect(OpenClawFrame.safeChallengeTimestampMs(from: .string("1700000000000")) == nil)

        if case .reject = OpenClawFrame.evaluateChallengeTimestamp(.number(1e20), now: now) {
            // expected
        } else {
            Issue.record("expected .reject for 1e20")
        }

        // Future timestamp beyond +5 minutes is rejected (prevents pre-signed future assertions)
        let futureMs = Double(nowMs + OpenClawFrame.maxChallengeClockSkewMs + 60_000)
        if case .reject = OpenClawFrame.evaluateChallengeTimestamp(.number(futureMs), now: now) {
            // expected
        } else {
            Issue.record("expected .reject for future-dated challenge timestamp")
        }

        // Timestamp within ±5 minutes is accepted
        #expect(OpenClawFrame.evaluateChallengeTimestamp(.number(Double(nowMs + 30_000)), now: now) == .accept(nowMs + 30_000))
        #expect(OpenClawFrame.evaluateChallengeTimestamp(.number(Double(nowMs - 30_000)), now: now) == .accept(nowMs - 30_000))

        // Past timestamp beyond 5 minutes falls back to local clock
        let stalePastMs = Double(nowMs - OpenClawFrame.maxChallengeClockSkewMs - 60_000)
        #expect(OpenClawFrame.evaluateChallengeTimestamp(.number(stalePastMs), now: now) == .useLocalClock(nowMs))

        // Omitted timestamp uses local clock
        #expect(OpenClawFrame.evaluateChallengeTimestamp(nil, now: now) == .useLocalClock(nowMs))
    }

    @Test("OpenClawConnection.verifyHandshake refuses ts: 1e20 and future timestamps without crashing or signing")
    func verifyHandshakeRejectsOverflowAndFutureTimestamps() async throws {
        let creds = OpenClawCredentials(
            token: "tok-test",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-ios"
        )

        // 1. Overflow ts: 1e20 -> fails cleanly without fatal Int64 trap or sending connect
        let overflowServer = try Wave2LoopbackWSServer(challengeTSJSON: "1e20")
        defer { overflowServer.stop() }
        await #expect(throws: GatewayFailure.self) {
            _ = try await OpenClawConnection.verifyHandshake(
                base: URL(string: "http://127.0.0.1:\(overflowServer.port)")!,
                credentials: creds,
                timeout: .seconds(5)
            )
        }
        #expect(overflowServer.receivedConnectCount == 0, "must not emit signed connect on overflow ts")

        // 2. Wildly future timestamp (+1 hour) -> fails cleanly without signing
        let futureMs = Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000
        let futureServer = try Wave2LoopbackWSServer(challengeTSJSON: "\(futureMs)")
        defer { futureServer.stop() }
        await #expect(throws: GatewayFailure.self) {
            _ = try await OpenClawConnection.verifyHandshake(
                base: URL(string: "http://127.0.0.1:\(futureServer.port)")!,
                credentials: creds,
                timeout: .seconds(5)
            )
        }
        #expect(futureServer.receivedConnectCount == 0, "must not sign wildly future-dated challenge")
    }

    @MainActor
    @Test("Sibling Double-to-Int64/Int formatting helpers handle 1e20, NaN, and negatives without crashing")
    func siblingSafeIntConversions() {
        #expect(OCSystemsText.bytes(1e20) == "?")
        #expect(OCSystemsText.bytes(.nan) == "?")
        #expect(OCSystemsText.bytes(.infinity) == "?")
        #expect(OCSystemsText.bytes(-1024) == "?")
        #expect(OCSystemsText.bytes(1024) != "?")
        #expect(OCSystemsText.span(1e20) != nil)
        #expect(OCSystemsText.span(.nan) == nil)
        #expect(OCSystemsText.span(.infinity) == nil)

        #expect(OpenClawGatewayText.bytes(1e20) == "?")
        #expect(OpenClawGatewayText.bytes(.nan) == "?")
        #expect(OpenClawGatewayText.bytes(.infinity) == "?")
        #expect(OpenClawGatewayText.bytes(-1) == "?")
        #expect(OpenClawGatewayText.bytes(1024) != "?")
        #expect(OpenClawGatewayText.usedOfTotal(used: 1e20, total: 1e20) == "? / ?")
    }

    // MARK: - SEC-M12: Terminal OSC & Paste Guard

    @MainActor
    @Test("TerminalOSCPolicy bounds OSC bytes, sanitizes titles, validates links, caps OSC 52, and checks multi-line paste")
    func terminalOSCPolicyGuards() {
        #expect(TerminalOSCPolicy.maximumOscBytes == 128 * 1024)
        #expect(TerminalOSCPolicy.maximumClipboardBytes == 64 * 1024)
        #expect(TerminalOSCPolicy.maximumTitleLength == 120)

        // HQTerminalView initializes cleanly with hardened options
        let view = HQTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), font: nil)
        #expect(view.bounds.width == 320)

        // Title sanitization: strips control, bidi, invisible chars, collapses whitespace, caps length
        let dirtyTitle = "  \u{001B}[31mzsh\u{202E}evil\u{200B}\u{FEFF}\n\t—  shell\u{0007}  "
        #expect(TerminalOSCPolicy.sanitizeTitle(dirtyTitle) == "[31mzshevil — shell")
        let hugeTitle = String(repeating: "x", count: 250)
        #expect(TerminalOSCPolicy.sanitizeTitle(hugeTitle).count == 120)

        // OSC 52 clipboard payload cap
        let validPayload = Data("hello world".utf8)
        #expect(TerminalOSCPolicy.validatedClipboardPayload(validPayload) == "hello world")
        #expect(TerminalOSCPolicy.validatedClipboardPayload(Data()) == nil)
        let exactLimit = Data(repeating: 0x61, count: TerminalOSCPolicy.maximumClipboardBytes)
        #expect(TerminalOSCPolicy.validatedClipboardPayload(exactLimit)?.count == TerminalOSCPolicy.maximumClipboardBytes)
        let overLimit = Data(repeating: 0x61, count: TerminalOSCPolicy.maximumClipboardBytes + 1)
        #expect(TerminalOSCPolicy.validatedClipboardPayload(overLimit) == nil)
        let invalidUTF8 = Data([0xFF, 0xFE, 0xFD])
        #expect(TerminalOSCPolicy.validatedClipboardPayload(invalidUTF8) == nil)

        // OSC 8 link validation
        #expect(TerminalOSCPolicy.validatedOpenLink("https://docs.example.com/guide")?.host == "docs.example.com")
        #expect(TerminalOSCPolicy.validatedOpenLink("http://example.com/path")?.scheme == "http")
        #expect(TerminalOSCPolicy.validatedOpenLink("javascript:alert(1)") == nil)
        #expect(TerminalOSCPolicy.validatedOpenLink("file:///etc/passwd") == nil)
        #expect(TerminalOSCPolicy.validatedOpenLink("data:text/html,hi") == nil)
        #expect(TerminalOSCPolicy.validatedOpenLink("https://trusted.example.com@evil.example.com/") == nil)
        #expect(TerminalOSCPolicy.validatedOpenLink("https://example.com/\u{202E}spoof") == nil)

        // Multi-line paste guard
        #expect(TerminalOSCPolicy.pasteLineCountNeedingConfirmation("ls -la", bracketedPasteMode: false) == nil)
        #expect(TerminalOSCPolicy.pasteLineCountNeedingConfirmation("ls -la\n", bracketedPasteMode: false) == 1)
        #expect(TerminalOSCPolicy.pasteLineCountNeedingConfirmation("echo 1\necho 2\necho 3", bracketedPasteMode: false) == 3)
        #expect(TerminalOSCPolicy.pasteLineCountNeedingConfirmation("echo 1\necho 2", bracketedPasteMode: true) == nil)
    }

    // MARK: - Helpers

    private static func oneByOnePNG() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        return renderer.pngData { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }
}

private nonisolated final class StubImageURLProtocol: URLProtocol, @unchecked Sendable {
    static let body = Mutex<Data>(Data())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = Self.body.withLock { $0 }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://cdn.example.com/pixel.png")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png", "Content-Length": "\(data.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private final class StubOpenClawSignInDriver: SignInDriving {
    private(set) var addresses: [String] = []
    func probe(_ address: String) async -> SignInOptions {
        SignInOptions(reachable: false, offersNous: false, offersPassword: false)
    }
    func signInWithPassword(address: String, username: String, password: String) async throws {}
    func signInWithNous(address: String) async throws {}
    func signInWithOpenClaw(address: String, token: String?, password: String?, label: String?, existingKey: Data?) async throws {
        addresses.append(address)
    }
    func signInWithOpenClaw(address: String, token: String?, bootstrapToken: String?, password: String?, label: String?, existingKey: Data?) async throws {
        addresses.append(address)
    }
}

/// Minimal loopback RFC6455 server for testing challenge timestamp handling and cross-device rotation.
private nonisolated final class Wave2LoopbackWSServer: @unchecked Sendable {
    var port: UInt16 = 0
    private let challengeTSJSON: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "openclaw.test.wave2")
    private let connectCounter = Mutex(0)
    private var connections: [NWConnection] = []

    var receivedConnectCount: Int { connectCounter.withLock { $0 } }

    init(challengeTSJSON: String) throws {
        self.challengeTSJSON = challengeTSJSON
        let params = NWParameters.tcp
        listener = try NWListener(using: params, on: .any)
        let readySem = DispatchSemaphore(value: 0)
        let boundPort = Locked<UInt16>(0)
        listener.stateUpdateHandler = { [weak listener] state in
            if case .ready = state {
                boundPort.set(listener?.port?.rawValue ?? 0)
                readySem.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 5)
        self.port = boundPort.value
        if boundPort.value == 0 { throw GatewayFailure.offline }
    }

    func stop() {
        listener.cancel()
        queue.sync {
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func handle(_ conn: NWConnection) {
        connections.append(conn)
        conn.start(queue: queue)
        receiveHTTP(conn, buffer: Data())
    }

    private func receiveHTTP(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil else { conn.cancel(); return }
            var buf = buffer + data
            guard let range = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if !isComplete { self.receiveHTTP(conn, buffer: buf) }
                return
            }
            let head = String(decoding: buf[..<range.lowerBound], as: UTF8.self)
            var wsKey = ""
            for line in head.split(separator: "\r\n") {
                if line.lowercased().hasPrefix("sec-websocket-key:") {
                    wsKey = line.split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
                }
            }
            let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            let resp = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                self.sendWS(conn, text: #"{"type":"event","event":"connect.challenge","payload":{"nonce":"n-wave2","ts":\#(self.challengeTSJSON)}}"#)
                buf.removeSubrange(..<range.upperBound)
                self.receiveWS(conn, buffer: buf)
            })
        }
    }

    private func receiveWS(_ conn: NWConnection, buffer: Data) {
        var buf = buffer
        while let (opcode, payload, consumed) = decodeFrame(buf) {
            buf.removeFirst(consumed)
            if opcode == 0x8 { conn.cancel(); return }
            if opcode == 0x1, let root = try? JSONValue.parseFast(payload), root["type"]?.string == "req" {
                let id = root["id"]?.string ?? ""
                let method = root["method"]?.string ?? ""
                if method == "connect" {
                    connectCounter.withLock { $0 += 1 }
                    let reply = #"{"type":"res","id":"\#(id)","ok":true,"payload":{"type":"hello-ok","protocol":4,"server":{"version":"2026.10.2","connId":"c1"},"features":{"methods":["device.token.rotate"],"events":[]},"auth":{"method":"token","role":"operator","scopes":["operator.admin"]}}}"#
                    sendWS(conn, text: reply)
                } else if method == "device.token.rotate" {
                    let reply = #"{"type":"res","id":"\#(id)","ok":true,"payload":{"token":"tok-other-device","role":"operator","tokenDelivery":"in-band"}}"#
                    sendWS(conn, text: reply)
                }
            }
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil, !isComplete else { conn.cancel(); return }
            self.receiveWS(conn, buffer: buf + data)
        }
    }

    private func decodeFrame(_ data: Data) -> (UInt8, Data, Int)? {
        guard data.count >= 2 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        var len = Int(b1 & 0x7F)
        var offset = 2
        if len == 126 {
            guard data.count >= 4 else { return nil }
            len = (Int(data[data.startIndex + 2]) << 8) | Int(data[data.startIndex + 3])
            offset = 4
        } else if len == 127 {
            guard data.count >= 10 else { return nil }
            var acc: UInt64 = 0
            for i in 0..<8 { acc = (acc << 8) | UInt64(data[data.startIndex + 2 + i]) }
            len = Int(acc)
            offset = 10
        }
        let maskLen = masked ? 4 : 0
        guard data.count >= offset + maskLen + len else { return nil }
        var payload = Data(data[(data.startIndex + offset + maskLen)..<(data.startIndex + offset + maskLen + len)])
        if masked {
            let maskStart = data.startIndex + offset
            for i in 0..<payload.count {
                payload[i] ^= data[maskStart + (i % 4)]
            }
        }
        return (opcode, payload, offset + maskLen + len)
    }

    private func sendWS(_ conn: NWConnection, text: String) {
        let payload = Data(text.utf8)
        var frame = Data([0x81])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count < 65536 {
            frame.append(126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        } else {
            frame.append(127)
            let len = UInt64(payload.count)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((len >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        conn.send(content: frame, completion: .contentProcessed { _ in })
    }
}
