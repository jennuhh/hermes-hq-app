// Security regression tests for Wave 1 Apple Networking, SSH, Cloudflare Sign-In, and Grok Live Voice fixes:
// - SEC-H05 / ANA-01: SSH local loopback hop auth, OS-chosen ephemeral port, fail-closed listener ownership.
// - SEC-H06 / ANA-02: Cloudflare Access cross-origin header stripping, exact loopback redirect pinning, no-redirect delivery.
// - SEC-H02 / AAD-01: Grok Live wss:// + api.x.ai host pinning + userinfo rejection + ephemeral no-redirect URLSession.

import CryptoKit
import Foundation
import Network
import Testing
@testable import HermesHQNative

// MARK: - SEC-H05 / ANA-01: SSH local loopback hop auth, ephemeral port, fail-closed ownership

@Suite("Security: SSH local loopback auth & ownership", .serialized)
struct SecuritySSHTests {
    @Test func tunnelAuthStripsValidHeaderAndRejectsInvalidOrSmuggledHeads() throws {
        let token = SSHTunnelAuth.makeToken()
        #expect(token.count == 64)
        #expect(SSHTunnelAuth.makeToken() != token)

        // Valid HTTP/1.1 request: case-insensitive header name is verified and stripped, Connection: close added.
        let validHead = Data("GET /api/status HTTP/1.1\r\nHost: 127.0.0.1:54321\r\nx-hermes-tunnel-auth:  \(token) \r\nAccept: application/json\r\nConnection: keep-alive".utf8)
        let stripped = try #require(SSHTunnelAuth.authenticateAndStrip(head: validHead, expectedToken: token))
        let strippedText = String(decoding: stripped, as: UTF8.self)
        #expect(strippedText.hasPrefix("GET /api/status HTTP/1.1\r\n"))
        #expect(strippedText.hasSuffix("\r\n\r\n"))
        #expect(!strippedText.localizedCaseInsensitiveContains(SSHTunnelAuth.headerName))
        #expect(!strippedText.contains(token))
        #expect(strippedText.contains("Accept: application/json\r\n"))
        #expect(strippedText.contains("Connection: close\r\n"))
        #expect(!strippedText.localizedCaseInsensitiveContains("keep-alive"))

        // WebSocket upgrade: strips auth header while preserving Upgrade and Connection: Upgrade.
        let wsHead = Data("GET /api/ws?token=abc HTTP/1.1\r\nHost: 127.0.0.1:54321\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nX-Hermes-Tunnel-Auth: \(token)".utf8)
        let wsStripped = try #require(SSHTunnelAuth.authenticateAndStrip(head: wsHead, expectedToken: token))
        let wsText = String(decoding: wsStripped, as: UTF8.self)
        #expect(!wsText.localizedCaseInsensitiveContains(SSHTunnelAuth.headerName))
        #expect(wsText.contains("Upgrade: websocket\r\n"))
        #expect(wsText.contains("Connection: Upgrade\r\n"))
        #expect(wsText.contains("Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"))

        // Missing header, wrong token, duplicate headers, bare LF smuggling, obs-fold, bad request line -> rejected.
        let missing = Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:54321".utf8)
        let wrong = Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:54321\r\nX-Hermes-Tunnel-Auth: 0000".utf8)
        let duplicate = Data("GET / HTTP/1.1\r\nX-Hermes-Tunnel-Auth: \(token)\r\nX-Hermes-Tunnel-Auth: \(token)".utf8)
        let bareLF = Data("GET / HTTP/1.1\nX-Hermes-Tunnel-Auth: \(token)".utf8)
        let obsFold = Data("GET / HTTP/1.1\r\nX-Hermes-Tunnel-Auth: \(token)\r\n folded: value".utf8)
        let badProto = Data("PRI * HTTP/2.0\r\nX-Hermes-Tunnel-Auth: \(token)".utf8)
        let spaceBeforeColon = Data("GET / HTTP/1.1\r\nX-Hermes-Tunnel-Auth : \(token)".utf8)

        for bad in [missing, wrong, duplicate, bareLF, obsFold, badProto, spaceBeforeColon, Data()] {
            #expect(SSHTunnelAuth.authenticateAndStrip(head: bad, expectedToken: token) == nil)
        }
    }

    @Test func localLoopbackRejectsUnauthorizedAndStripsTokenOnAuthorizedHTTP() async throws {
        let ssh = SSHStandIn()
        let hermes = try LoopbackHTTP { request in
            (200, Data(#"{"ok":true,"path":"\#(request.path)"}"#.utf8))
        }
        let hermesPort = Int(try await hermes.start())
        let sshPort = try ssh.start()
        let tunnels = SSHTunnels(observesForeground: false)
        defer { tunnels.stopAll(); ssh.stop(); hermes.stop() }

        let key = SSHKey.generate()
        ssh.authorize(try #require(SSHKey.publicLine(privateKey: key)))
        // Saved account uses legacy fixed port 19119; listener must bind an OS-chosen ephemeral port instead.
        let tunnel = SSHTunnel(host: "127.0.0.1", port: sshPort, user: "tester", remotePort: hermesPort,
                               localPort: 19119, privateKey: key, hostKey: ssh.hostKey)
        try await tunnels.open(tunnel, password: nil)
        tunnels.settle(tunnel, saved: true)

        let boundPort = try #require(tunnels.boundPort(forSavedPort: 19119))
        #expect(boundPort > 0 && boundPort != 19119)

        // Unauthenticated local request directly to the bound ephemeral port must receive 403 Forbidden and never reach remote Hermes.
        let rawSession = URLSession(configuration: .ephemeral)
        defer { rawSession.invalidateAndCancel() }
        let directURL = try #require(URL(string: "http://127.0.0.1:\(boundPort)/"))
        let (_, noAuthResponse) = try await rawSession.data(from: directURL)
        #expect((noAuthResponse as? HTTPURLResponse)?.statusCode == 403)
        #expect(hermes.requests.isEmpty)

        // Wrong token must also receive 403 Forbidden and never reach remote Hermes.
        var badReq = URLRequest(url: directURL)
        badReq.setValue("deadbeef", forHTTPHeaderField: SSHTunnelAuth.headerName)
        let (_, wrongAuthResponse) = try await rawSession.data(for: badReq)
        #expect((wrongAuthResponse as? HTTPURLResponse)?.statusCode == 403)
        #expect(hermes.requests.isEmpty)

        // Authorized request via HTTPTransport targeting logical saved URL http://127.0.0.1:19119 routes to boundPort,
        // succeeds, and the remote Hermes server never sees X-Hermes-Tunnel-Auth.
        let transport = HTTPTransport(cookies: false, sshRoute: SSHTunnelRoute(tunnels: tunnels, savedLocalPort: 19119))
        defer { transport.invalidate() }
        let logicalURL = try #require(URL(string: "http://127.0.0.1:19119/api/status"))
        let (data, okResponse) = try await transport.data(for: URLRequest(url: logicalURL), pool: .bulk, ceiling: 1 << 20)
        #expect(okResponse.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("/api/status"))
        #expect(hermes.requests.count == 1)
        #expect(hermes.requests[0].headers["x-hermes-tunnel-auth"] == nil)
    }

    @Test func webSocketUpgradeAuthenticatesStripsHeaderAndEchoesThroughTunnel() async throws {
        let ssh = SSHStandIn()
        let wsServer = try LoopbackWebSocketEcho()
        let wsPort = Int(try await wsServer.start())
        let sshPort = try ssh.start()
        let tunnels = SSHTunnels(observesForeground: false)
        defer { tunnels.stopAll(); ssh.stop(); wsServer.stop() }

        let key = SSHKey.generate()
        ssh.authorize(try #require(SSHKey.publicLine(privateKey: key)))
        let tunnel = SSHTunnel(host: "127.0.0.1", port: sshPort, user: "tester", remotePort: wsPort,
                               localPort: 19125, privateKey: key, hostKey: ssh.hostKey)
        try await tunnels.open(tunnel, password: nil)
        tunnels.settle(tunnel, saved: true)

        let boundPort = try #require(tunnels.boundPort(forSavedPort: 19125))
        #expect(boundPort != 19125)

        // Unauthenticated WebSocket upgrade directly to boundPort must fail and never reach the remote WS server.
        let rawSession = URLSession(configuration: .ephemeral)
        defer { rawSession.invalidateAndCancel() }
        let unauthTask = rawSession.webSocketTask(with: try #require(URL(string: "ws://127.0.0.1:\(boundPort)/api/ws")))
        unauthTask.resume()
        await #expect(throws: Error.self) {
            _ = try await unauthTask.receive()
        }
        #expect(wsServer.upgradeHeaders.isEmpty)

        // Authenticated WebSocket upgrade via HTTPTransport targeting logical port 19125 succeeds and strips auth header.
        let transport = HTTPTransport(cookies: false, sshRoute: SSHTunnelRoute(tunnels: tunnels, savedLocalPort: 19125))
        defer { transport.invalidate() }
        let authTask = try transport.webSocketTask(with: URLRequest(url: try #require(URL(string: "ws://127.0.0.1:19125/api/ws?profile=default"))))
        authTask.resume()
        defer { authTask.cancel(with: .normalClosure, reason: nil) }
        try await authTask.send(.string("hello-ssh-ws"))
        let received = try await authTask.receive()
        guard case .string(let echoed) = received else {
            Issue.record("expected text WebSocket frame")
            return
        }
        #expect(echoed == "echo:hello-ssh-ws")
        #expect(wsServer.upgradeHeaders.count == 1)
        #expect(wsServer.upgradeHeaders[0]["x-hermes-tunnel-auth"] == nil)
    }

    @MainActor @Test func failClosedOwnershipAndEphemeralRebindNeverTouchRogueSavedPort() async throws {
        // Start a rogue local HTTP server pretending to hijack the saved port before our app launches/restores.
        let rogue = try LoopbackHTTP { _ in (200, Data(#"{"hijacked":true}"#.utf8)) }
        let roguePort = Int(try await rogue.start())
        defer { rogue.stop() }

        let ssh = SSHStandIn()
        let hermes = try UngatedHermes()
        let hermesPort = Int(try await hermes.server.start())
        let sshPort = try ssh.start()
        defer { ssh.stop(); hermes.server.stop() }

        let key = SSHKey.generate()
        ssh.authorize(try #require(SSHKey.publicLine(privateKey: key)))

        // Saved account whose historical saved `localPort` matches the port currently held by `rogue`.
        let savedTunnel = SSHTunnel(host: "127.0.0.1", port: sshPort, user: "tester", remotePort: hermesPort,
                                    localPort: roguePort, privateKey: key, hostKey: ssh.hostKey)
        let stored = StoredAccount(url: savedTunnel.address, username: StoredAccount.nousUsername(userId: LoopbackSession.userId),
                                   nous: LoopbackSession.tokens("tok-run-one-12345678"), ssh: savedTunnel)
        let expectedAccountID = stored.gatewayAccount?.id
        let base = try #require(URL(string: stored.url))

        // 1. Before any tunnel is owned by this process, HTTPTransport, webSocketTask, and GatewayAuth MUST fail closed
        // with `.ssh(.portBusy)` and NEVER touch `rogue`.
        let tunnels = SSHTunnels(observesForeground: false)
        defer { tunnels.stopAll() }
        let sshRoute = SSHTunnelRoute(tunnels: tunnels, savedLocalPort: roguePort)
        let transport = HTTPTransport(cookies: false, sshRoute: sshRoute)
        defer { transport.invalidate() }

        await #expect(throws: GatewayFailure.ssh(.portBusy)) {
            _ = try await transport.data(for: URLRequest(url: base.appending(path: "/api/status")), pool: .bulk, ceiling: 1 << 20)
        }
        #expect(throws: GatewayFailure.ssh(.portBusy)) {
            _ = try transport.webSocketTask(with: URLRequest(url: try #require(URL(string: "ws://127.0.0.1:\(roguePort)/api/ws"))))
        }
        let vault = Fixtures.testVault("sec-ssh-fail-closed")
        vault.removeAll()
        defer { vault.removeAll() }
        try vault.save(stored)
        let auth = GatewayAuth(stored: stored, base: base, transport: transport, vault: vault, verified: true, tunnels: tunnels)
        await #expect(throws: GatewayFailure.ssh(.portBusy)) {
            _ = try await auth.send(URLRequest(url: base.appending(path: "/api/auth/me")))
        }
        #expect(rogue.requests.isEmpty)

        // 2. Restore via AccountStore: binds an OS-chosen ephemeral port (NOT roguePort), preserves account ID/key,
        // and routes traffic through SSH to remote Hermes while `rogue` receives zero requests.
        let store = AccountStore(vault: vault, tunnels: tunnels)
        _ = try store.reload()
        #expect(store.current?.id == expectedAccountID)
        let ephemeralPort = try #require(tunnels.boundPort(forSavedPort: roguePort))
        #expect(ephemeralPort != roguePort && ephemeralPort > 0)
        let (_, response) = try await auth.send(URLRequest(url: base.appending(path: "/api/auth/me")))
        #expect(response.statusCode == 200)
        #expect(rogue.requests.isEmpty)
        #expect(hermes.server.requests.contains { $0.path == "/api/auth/me" && $0.headers["x-hermes-tunnel-auth"] == nil })

        // 3. After stopping tunnels, ownership drops and requests immediately fail closed again.
        tunnels.stopAll()
        #expect(!tunnels.isOwned(savedLocalPort: roguePort))
        await #expect(throws: GatewayFailure.ssh(.portBusy)) {
            _ = try await auth.send(URLRequest(url: base.appending(path: "/api/auth/me")))
        }
        #expect(rogue.requests.isEmpty)
    }
}

// MARK: - SEC-H06 / ANA-02: Cloudflare Access header stripping & pinned loopback delivery

@Suite("Security: Cloudflare Access sign-in navigation", .serialized)
struct SecurityCloudflareSignInTests {
    private let gateway = URL(string: "https://hermes.example.com/auth/native/authorize?provider=nous")!
    private let pinnedRedirect = URL(string: "http://127.0.0.1:53124/callback")!
    private let accessHeaders = CloudflareAccess(clientId: "abc.access", clientSecret: "secret-val")!.headers

    @Test func crossOriginCarryingAccessHeadersIsStrippedOnMainFrameAndCancelledOnSubframe() {
        let idp = URL(string: "https://idp.example.com/oauth/authorize?client_id=1")!
        let subdomain = URL(string: "https://auth.hermes.example.com/login")!
        let wrongPort = URL(string: "https://hermes.example.com:8443/auth/callback")!
        let httpDowngrade = URL(string: "http://hermes.example.com/auth/callback")!

        for offOrigin in [idp, subdomain, wrongPort, httpDowngrade] {
            // Both headers present (e.g. copied across 302 redirect)
            #expect(CloudflareSignIn.step(url: offOrigin, mainFrame: true, carriesToken: true, carriesAnyHeader: true,
                                          gateway: gateway, redirectURI: pinnedRedirect) == .strip)
            // Even a single access header key present
            #expect(CloudflareSignIn.step(url: offOrigin, mainFrame: true, carriesToken: false, carriesAnyHeader: true,
                                          gateway: gateway, redirectURI: pinnedRedirect) == .strip)
            // Subframe carrying sensitive headers cannot be reloaded safely -> cancel
            #expect(CloudflareSignIn.step(url: offOrigin, mainFrame: false, carriesToken: false, carriesAnyHeader: true,
                                          gateway: gateway, redirectURI: pinnedRedirect) == .cancel)
            // Clean off-origin navigation without sensitive headers -> allow
            #expect(CloudflareSignIn.step(url: offOrigin, mainFrame: true, carriesToken: false, carriesAnyHeader: false,
                                          gateway: gateway, redirectURI: pinnedRedirect) == .allow)
        }
    }

    @Test func carriesAnyAndStrippingAreCaseInsensitiveAndPreserveOtherHeaders() {
        var req = URLRequest(url: URL(string: "https://idp.example.com/login")!)
        req.setValue("abc.access", forHTTPHeaderField: "cf-access-client-id")
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        #expect(CloudflareSignIn.carriesAny(req, headers: accessHeaders))
        #expect(!CloudflareSignIn.carries(req, headers: accessHeaders))

        let clean = CloudflareSignIn.stripping(req, headers: accessHeaders)
        #expect(!CloudflareSignIn.carriesAny(clean, headers: accessHeaders))
        #expect(clean.value(forHTTPHeaderField: "CF-Access-Client-Id") == nil)
        #expect(clean.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil)
        #expect(clean.value(forHTTPHeaderField: "Accept") == "text/html")
    }

    @Test func nonHTTPSchemesAndUnpinnedLoopbackDestinationsAreRejected() {
        // Non-http/https schemes must be cancelled.
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,<h1>x</h1>", "tel:5550100", "custom-app://open", "about:srcdoc"] {
            #expect(CloudflareSignIn.step(url: URL(string: bad)!, mainFrame: true, carriesToken: false,
                                          gateway: gateway, redirectURI: pinnedRedirect) == .cancel, "\(bad)")
        }
        #expect(CloudflareSignIn.step(url: URL(string: "about:blank")!, mainFrame: true, carriesToken: false,
                                      gateway: gateway, redirectURI: pinnedRedirect) == .allow)
        #expect(CloudflareSignIn.step(url: URL(string: "about:blank")!, mainFrame: true, carriesToken: false, carriesAnyHeader: true,
                                      gateway: gateway, redirectURI: pinnedRedirect) == .cancel)

        // Exact pinned redirect URI matches.
        #expect(CloudflareSignIn.step(url: URL(string: "http://127.0.0.1:53124/callback?code=c&state=s")!, mainFrame: true,
                                      carriesToken: false, gateway: gateway, redirectURI: pinnedRedirect) == .loopback)
        #expect(CloudflareSignIn.step(url: URL(string: "http://127.0.0.1:53124/callback?code=c&state=s")!, mainFrame: false,
                                      carriesToken: false, gateway: gateway, redirectURI: pinnedRedirect) == .cancel)

        // Any other loopback port, scheme, host, path, userinfo, or missing redirectURI must be cancelled (never .loopback or .allow).
        let unpinned = [
            "http://127.0.0.1:19119/callback?code=c",
            "https://127.0.0.1:53124/callback?code=c",
            "http://[::1]:53124/callback?code=c",
            "http://localhost:53124/callback?code=c",
            "http://127.0.0.1:53124/other",
            "http://user@127.0.0.1:53124/callback?code=c",
            "http://127.0.0.1:19119/api/status",
        ]
        for target in unpinned {
            #expect(CloudflareSignIn.step(url: URL(string: target)!, mainFrame: true, carriesToken: false,
                                          gateway: gateway, redirectURI: pinnedRedirect) == .cancel, "\(target)")
        }
        // Without a pinned redirectURI, even 127.0.0.1/callback fails closed.
        #expect(CloudflareSignIn.step(url: URL(string: "http://127.0.0.1:53124/callback?code=c")!, mainFrame: true,
                                      carriesToken: false, gateway: gateway, redirectURI: nil) == .cancel)
    }

    @Test func loopbackDeliverySessionRefusesRedirectsAndDisablesSharedState() async throws {
        let target = try LoopbackHTTP { _ in (200, Data("redirected".utf8)) }
        let targetPort = try await target.start()
        defer { target.stop() }
        let redirector = try LoopbackHTTP(headers: { _ in ["Location": "http://127.0.0.1:\(targetPort)/secret"] }) { _ in
            (302, Data())
        }
        let redirectorPort = try await redirector.start()
        defer { redirector.stop() }

        let session = CloudflareSignIn.makeLoopbackSession()
        defer { session.invalidateAndCancel() }
        #expect(session.configuration.httpCookieStorage == nil)
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.urlCredentialStorage == nil)
        #expect(session.configuration.httpShouldSetCookies == false)

        let (_, response) = try await session.data(from: try #require(URL(string: "http://127.0.0.1:\(redirectorPort)/callback?code=1")))
        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(target.requests.isEmpty)
    }
}

// MARK: - SEC-H02 / AAD-01: Grok Live Voice WebSocket TLS, host pinning, ephemeral session

@Suite("Security: Grok Live voice transport", .serialized)
struct SecurityGrokLiveTests {
    private func sessionJSON(url: String) -> JSONValue? {
        try? JSONValue.parse(Data(#"{"ok":true,"client_secret":"sec_123","url":"\#(url)"}"#.utf8))
    }

    @Test func grokLiveSessionEnforcesWSSPinnedToApiXAIWithoutUserinfo() throws {
        // Allowed: wss://api.x.ai (default or explicit 443)
        let ok = try #require(GrokLiveSession(json: sessionJSON(url: "wss://api.x.ai/v1/realtime?model=grok")))
        #expect(ok.url.host == "api.x.ai")
        #expect(GrokLiveSession(json: sessionJSON(url: "wss://API.X.AI:443/v1/realtime")) != nil)

        // Rejected: cleartext ws://, arbitrary/lookalike hosts, non-443 ports, userinfo, non-ws schemes
        let rejected = [
            "ws://api.x.ai/v1/realtime",
            "ws://127.0.0.1:9119/v1/realtime",
            "ws://localhost:9119/v1/realtime",
            "wss://127.0.0.1/v1/realtime",
            "wss://evil.example.com/v1/realtime",
            "wss://api.x.ai.evil.example.com/v1/realtime",
            "wss://sub.api.x.ai/v1/realtime",
            "wss://api.x.ai:8443/v1/realtime",
            "wss://user@api.x.ai/v1/realtime",
            "wss://user:pass@api.x.ai/v1/realtime",
            "wss://@api.x.ai/v1/realtime",
            "https://api.x.ai/v1/realtime",
            "http://api.x.ai/v1/realtime",
        ]
        for url in rejected {
            #expect(GrokLiveSession(json: sessionJSON(url: url)) == nil, "should reject \(url)")
        }
    }

    @Test func grokLiveURLSessionIsEphemeralCookielessAndRefusesRedirects() async throws {
        let target = try LoopbackHTTP { _ in (200, Data("redirected".utf8)) }
        let targetPort = try await target.start()
        defer { target.stop() }
        let redirector = try LoopbackHTTP(headers: { _ in ["Location": "http://127.0.0.1:\(targetPort)/steal"] }) { _ in
            (302, Data())
        }
        let redirectorPort = try await redirector.start()
        defer { redirector.stop() }

        let session = GrokLiveVoice.makeURLSession()
        defer { session.invalidateAndCancel() }
        #expect(session.configuration.httpCookieStorage == nil)
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.urlCredentialStorage == nil)
        #expect(session.configuration.httpShouldSetCookies == false)
        #expect(session.configuration.httpCookieAcceptPolicy == .never)

        let (_, response) = try await session.data(from: try #require(URL(string: "http://127.0.0.1:\(redirectorPort)/v1/realtime")))
        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(target.requests.isEmpty)
    }
}

// MARK: - Minimal RFC 6455 loopback WebSocket echo server for SSH tunnel tests

private nonisolated final class LoopbackWebSocketEcho: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "hqn.tests.loopback-ws-echo")
    private let lock = NSLock()
    private var started = false
    private var seenHeaders: [[String: String]] = []

    var upgradeHeaders: [[String: String]] { lock.withLock { seenHeaders } }

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self, listener] state in
                guard let self else { return }
                let first: Bool = self.lock.withLock {
                    guard !self.started else { return false }
                    switch state {
                    case .ready, .failed, .cancelled:
                        self.started = true
                        return true
                    default:
                        return false
                    }
                }
                guard first else { return }
                switch state {
                case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): continuation.resume(throwing: error)
                case .cancelled: continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.serve(conn) }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        readHandshake(conn, buffer: Data())
    }

    private func readHandshake(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            let sep = Data([13, 10, 13, 10])
            if let range = buf.range(of: sep) {
                let head = String(decoding: buf[..<range.lowerBound], as: UTF8.self)
                let remainder = Data(buf[range.upperBound...])
                var headers: [String: String] = [:]
                for line in head.components(separatedBy: "\r\n").dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        headers[name] = value
                    }
                }
                self.lock.withLock { self.seenHeaders.append(headers) }
                guard let key = headers["sec-websocket-key"] else { conn.cancel(); return }
                let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
                let reply = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
                conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in
                    self.readFrame(conn, buffer: remainder)
                })
                return
            }
            if done || error != nil { conn.cancel(); return }
            self.readHandshake(conn, buffer: buf)
        }
    }

    private func readFrame(_ conn: NWConnection, buffer: Data) {
        if let (payload, used) = Self.decodeTextFrame(buffer) {
            let reply = Self.encodeTextFrame("echo:" + payload)
            let rest = Data(buffer.dropFirst(used))
            conn.send(content: reply, completion: .contentProcessed { [weak self] _ in
                self?.readFrame(conn, buffer: rest)
            })
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let (payload, used) = Self.decodeTextFrame(buf) {
                let reply = Self.encodeTextFrame("echo:" + payload)
                let rest = Data(buf.dropFirst(used))
                conn.send(content: reply, completion: .contentProcessed { _ in
                    self.readFrame(conn, buffer: rest)
                })
                return
            }
            if done || error != nil { conn.cancel(); return }
            self.readFrame(conn, buffer: buf)
        }
    }

    private static func decodeTextFrame(_ data: Data) -> (String, Int)? {
        guard data.count >= 2 else { return nil }
        let bytes = [UInt8](data)
        let opcode = bytes[0] & 0x0F
        let masked = (bytes[1] & 0x80) != 0
        let len = Int(bytes[1] & 0x7F)
        guard opcode == 0x1, masked, len < 126 else { return nil }
        let total = 2 + 4 + len
        guard bytes.count >= total else { return nil }
        let mask = Array(bytes[2..<6])
        var unmasked = [UInt8](repeating: 0, count: len)
        for i in 0..<len { unmasked[i] = bytes[6 + i] ^ mask[i % 4] }
        return (String(decoding: unmasked, as: UTF8.self), total)
    }

    private static func encodeTextFrame(_ text: String) -> Data {
        let payload = [UInt8](text.utf8)
        precondition(payload.count < 126)
        return Data([0x81, UInt8(payload.count)] + payload)
    }
}
