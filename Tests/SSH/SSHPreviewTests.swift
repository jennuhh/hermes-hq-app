import Foundation
import Testing
import WebKit
@testable import HermesHQNative

@Suite("Development previews over SSH", .serialized)
@MainActor struct SSHPreviewTests {
    @Test func onlyExplicitLoopbackDevelopmentPortsAreEligible() throws {
        for raw in ["https://localhost:5173", "file:///tmp/site", "http://localhost", "http://localhost:0",
                    "http://localhost:65536", "http://127.0.0.1:22", "http://host.example.com:5173",
                    "http://localhost.example.com:5173", "http://me@localhost:5173", "http://app.localhost:5173"] {
            if let url = URL(string: raw) { #expect(SSHPreviewTarget(url) == nil) }
        }
        for host in ["localhost", "127.0.0.1", "[::1]", "0.0.0.0"] {
            let original = try #require(URL(string: "http://\(host):5173/item%20one?view=a%2Fb&n=1#water"))
            let target = try #require(SSHPreviewTarget(original))
            #expect(target.sshHost == (host == "[::1]" ? "::1" : "127.0.0.1"))
            let local = try #require(target.localURL(original, on: 49152))
            #expect(local.absoluteString == "http://127.0.0.1:49152/item%20one?view=a%2Fb&n=1#water")
            #expect(target.originalURL(local, on: 49152) == original)
            #expect(target.originalURL(local, on: 49153) == nil)
        }
    }

    @Test func previewAndGatewayCredentialsAreNeverInterchangeable() {
        let auth = "Basic test-token"
        let host = "Host: 127.0.0.1:49152"
        let headers = ["GET /project HTTP/1.1", host, "Authorization: \(auth)"]
        func forwarded(_ lines: [String]) -> String? {
            let data = Data(lines.joined(separator: "\r\n").utf8)
            return SSHTunnelAuth.authenticateAndStrip(head: data, expectedToken: auth, previewPort: 49152)
                .map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(forwarded(headers) == "GET /project HTTP/1.1\r\n\(host)\r\nConnection: close\r\n\r\n")
        #expect(forwarded(headers + ["Origin: http://127.0.0.1:49152", "Sec-Fetch-Site: same-origin"]) != nil)
        let socket = forwarded(headers + ["Upgrade: websocket", "Connection: Upgrade"])
        #expect(socket?.contains("Connection: Upgrade\r\n") == true && socket?.contains(auth) == false)
        #expect(forwarded(headers + ["Origin: https://example.com"]) == nil)
        #expect(forwarded(headers + ["Sec-Fetch-Site: cross-site"]) == nil)
        #expect(forwarded(headers + [host]) == nil)
        #expect(forwarded(headers + ["Authorization: \(auth)"]) == nil)
        #expect(forwarded(headers + ["X-Hermes-Tunnel-Auth: \(auth)"]) == nil)
        #expect(forwarded(["GET / HTTP/1.1", host, "X-Hermes-Tunnel-Auth: \(auth)"]) == nil)
        #expect(forwarded(["GET / HTTP/1.1", "Host: localhost:49152", "Authorization: \(auth)"]) == nil)
        #expect(forwarded(["CONNECT example.com HTTP/1.1", host, "Authorization: \(auth)"]) == nil)
        #expect(SSHTunnelAuth.authenticateAndStrip(head: Data(headers.joined(separator: "\r\n").utf8), expectedToken: auth) == nil)
    }

    @Test func noSilentDialOrFallbackToThisComputer() async throws {
        let tunnels = SSHTunnels(observesForeground: false)
        let slot = SSHSavedTests.tunnel()
        tunnels.sync([slot])
        defer { tunnels.stopAll() }
        let reach = PreviewReach(sshPort: slot.localPort, tunnels: tunnels)
        let web = try #require(URL(string: "https://example.com/"))
        #expect(try await reach.resolve(web) == web)
        await #expect(throws: PreviewReach.Failure.disconnected) {
            try await reach.resolve(URL(string: "http://localhost:5173/")!)
        }
        await #expect(throws: PreviewReach.Failure.unsupported) {
            try await reach.resolve(URL(string: "https://localhost:5173/")!)
        }
        reach.shutdown()
        await #expect(throws: CancellationError.self) { try await reach.resolve(web) }
    }

    private final class Navigation: NSObject, WKNavigationDelegate {
        let reach: PreviewReach
        init(_ reach: PreviewReach) { self.reach = reach }

        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard let credential = reach.credential(for: challenge) else { return (.performDefaultHandling, nil) }
            return (.useCredential, credential)
        }
    }

    @Test func webKitLoadsTheRemoteOriginOnOneAuthenticatedConnection() async throws {
        let gateway = try LoopbackHTTP { _ in (200, Data("gateway".utf8)) }
        let gwPort = Int(try await gateway.start())
        defer { gateway.stop() }
        let dev = try LoopbackHTTP { _ in (200, Data(#"{"view":"water"}"#.utf8)) }
        let devPort = Int(try await dev.start())
        defer { dev.stop() }
        let ssh = SSHStandIn()
        let sshPort = try ssh.start()
        defer { ssh.stop() }
        let tunnels = SSHTunnels(observesForeground: false)
        defer { tunnels.stopAll() }
        let key = SSHKey.generate()
        ssh.authorize(try #require(SSHKey.publicLine(privateKey: key)))
        let tunnel = SSHTunnel(host: "127.0.0.1", port: sshPort, user: ssh.user, remotePort: gwPort,
                               localPort: 19119, privateKey: key, hostKey: ssh.hostKey)
        try await tunnels.open(tunnel, password: nil)
        tunnels.settle(tunnel, saved: true)
        let reach = PreviewReach(sshPort: tunnel.localPort, tunnels: tunnels)
        defer { reach.shutdown() }
        for protectedPort in [gwPort, sshPort] {
            await #expect(throws: PreviewReach.Failure.disconnected) {
                try await reach.resolve(URL(string: "http://localhost:\(protectedPort)/")!)
            }
        }
        let original = try #require(URL(string: "http://localhost:\(devPort)/scene?mix=a%2Fb#water"))
        let local = try await reach.resolve(original)
        #expect(reach.isForwarded(local))
        #expect(reach.originalURL(for: local) == original)
        #expect(local.port != devPort)
        let variant = try #require(URL(string: "http://localhost:\(devPort)/scene?mix=2#light"))
        let next = try await reach.resolve(variant)
        #expect(local.port == next.port && local != next)
        let anonymous = URLSession(configuration: .ephemeral)
        defer { anonymous.invalidateAndCancel() }
        let (_, response) = try await anonymous.data(from: local)
        #expect((response as? HTTPURLResponse)?.statusCode == 401)
        #expect(dev.requests.isEmpty)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
        let navigation = Navigation(reach)
        defer { web.stopLoading(); withExtendedLifetime(navigation) {} }
        web.navigationDelegate = navigation
        web.load(URLRequest(url: local))
        let deadline = ContinuousClock.now + .seconds(15)
        while (web.isLoading || dev.requests.isEmpty) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(!web.isLoading && dev.requests.first?.path == "/scene")
        let actual = try await web.callAsyncJavaScript(
            "return location.search + location.hash + ':' + (await (await fetch('/asset.json')).json()).view",
            arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(actual == "?mix=a%2Fb#water:water")
        #expect(dev.requests.contains { $0.path == "/asset.json" })
        #expect(dev.requests.allSatisfy { $0.authorization == nil && $0.headers["x-hermes-tunnel-auth"] == nil })
        #expect(ssh.signIns == (key: 1, password: 0))
        #expect(gateway.requests.isEmpty)
        reach.shutdown()
        #expect(!reach.isForwarded(local))

        let short = PreviewReach(sshPort: tunnel.localPort, tunnels: tunnels, idleSeconds: 1)
        let expires = try await short.resolve(original)
        try await Task.sleep(for: .milliseconds(1300))
        #expect(!short.isForwarded(expires))
        #expect(short.originalURL(for: expires) == original)
        let renewed = try await short.resolve(original)
        #expect(short.isForwarded(renewed))
        tunnels.returned()
        let end = ContinuousClock.now + .seconds(3)
        while short.isForwarded(renewed) && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!short.isForwarded(renewed))
    }
}
