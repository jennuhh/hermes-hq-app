// [ssh] A Hermes reached through an SSH tunnel (docs/spec/3x-onboarding.md §20): what is typed, this device's key
// and a computer's fingerprint as words; the saved record; the session of a Hermes without a sign-in gate; and the
// whole sign-in against `SSHStandIn` (an SSH server in this process) in front of `LoopbackHTTP` standing in for that
// Hermes. Everything stays on 127.0.0.1.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("SSH: what is typed and shown")
nonisolated struct SSHWordsTests {
    @Test func aHostIsTakenApartAsATerminalWouldReadIt() throws {
        let plain = try SSHTarget.parse(host: " server.example.com ", user: "me")
        #expect(plain == SSHTarget(host: "server.example.com", port: 22, user: "me", remotePort: 9119))
        #expect(try SSHTarget.parse(host: "me@server.example.com", user: "") == plain)
        #expect(try SSHTarget.parse(host: "ssh me@server.example.com", user: "") == plain)
        #expect(try SSHTarget.parse(host: "ssh://me@server.example.com:2222/", user: "").port == 2222)
        #expect(try SSHTarget.parse(host: "192.168.1.20:2200", user: "me").host == "192.168.1.20")
        #expect(try SSHTarget.parse(host: "[fd00::20]:2200", user: "me") == SSHTarget(host: "fd00::20", port: 2200, user: "me", remotePort: 9119))
        #expect(try SSHTarget.parse(host: "fd00::20", user: "me").port == 22)
        // The fields win over what was pasted with the host; blank ports are the defaults.
        #expect(try SSHTarget.parse(host: "other@server.example.com:2222", user: "me", port: "2022", remotePort: "9200")
                == SSHTarget(host: "server.example.com", port: 2022, user: "me", remotePort: 9200))
    }

    @Test func whatIsMissingOrWrongNamesItsField() {
        #expect(throws: SSHTarget.Problem.host) { try SSHTarget.parse(host: "  ", user: "me") }
        #expect(throws: SSHTarget.Problem.host) { try SSHTarget.parse(host: "server example", user: "me") }
        #expect(throws: SSHTarget.Problem.host) { try SSHTarget.parse(host: "server;rm", user: "me") }
        #expect(throws: SSHTarget.Problem.user) { try SSHTarget.parse(host: "server.example.com", user: "") }
        #expect(throws: SSHTarget.Problem.user) { try SSHTarget.parse(host: "server.example.com", user: "two words") }
        #expect(throws: SSHTarget.Problem.port) { try SSHTarget.parse(host: "server.example.com", user: "me", port: "ssh") }
        #expect(throws: SSHTarget.Problem.port) { try SSHTarget.parse(host: "server.example.com:0", user: "me") }
        #expect(throws: SSHTarget.Problem.remotePort) { try SSHTarget.parse(host: "server.example.com", user: "me", remotePort: "70000") }
        for problem in [SSHTarget.Problem.host, .user, .port, .remotePort] { #expect(!OnboardingCopy.SSH.problem(problem).isEmpty) }
    }

    /// A throw-away key made for this test; `ssh-keygen -lf` printed the fingerprint.
    static let privateKey = Data([0x40, 0x28, 0x69, 0x34, 0xab, 0x83, 0xa0, 0x97, 0x2e, 0x0f, 0x40, 0x62, 0xb7, 0x40, 0xc7, 0x6c,
                                  0x5a, 0x1b, 0x4e, 0x63, 0x67, 0xfb, 0x25, 0x46, 0x36, 0x18, 0xc0, 0x9b, 0x6d, 0x8c, 0xf0, 0x4a])
    static let publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBlBcIQnixzboELDOqGVBLWMr2zNiIOvYiXNDSqisvAC"

    @Test func thisDevicesKeyIsAnAuthorizedKeysLine() throws {
        #expect(SSHKey.publicLine(privateKey: Self.privateKey, comment: "") == Self.publicKey)
        #expect(SSHKey.publicLine(privateKey: Self.privateKey, comment: "hermes-hq-iphone") == Self.publicKey + " hermes-hq-iphone")
        #expect(SSHKey.publicLine(privateKey: Data([1, 2, 3])) == nil)
        let made = SSHKey.generate()
        #expect(made.count == 32 && SSHKey.publicLine(privateKey: made)?.hasPrefix("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI") == true)
        #expect(SSHKey.comment.hasPrefix("hermes-hq-") && !SSHKey.comment.contains(" "))
    }

    @Test func aFingerprintReadsAsSSHKeygenPrintsIt() {
        #expect(SSHKey.fingerprint(publicKey: Self.publicKey) == "SHA256:SxMd6xHp/RsFCwc5PD+fzoSD5W7qhJ+FbfolYsevQ1M")
        #expect(SSHKey.fingerprint(publicKey: Self.publicKey + " a comment") == "SHA256:SxMd6xHp/RsFCwc5PD+fzoSD5W7qhJ+FbfolYsevQ1M")
        #expect(SSHKey.fingerprint(publicKey: "not a key") == nil)
        #expect(SSHKey.kind(publicKey: Self.publicKey) == "ED25519")
        #expect(SSHKey.kind(publicKey: "ecdsa-sha2-nistp256 AAAA") == "ECDSA")
        let words = OnboardingCopy.SSH.trustMessage(host: "server.example.com", kind: "ED25519", fingerprint: "SHA256:abc")
        #expect(words.contains("server.example.com") && words.contains("SHA256:abc"))
    }

    @Test func theCommandThatAddsTheKeyHoldsNothingButTheKey() throws {
        let line = try #require(SSHKey.publicLine(privateKey: Self.privateKey, comment: "hermes-hq-iphone"))
        let command = try #require(SSHKey.installCommand(publicLine: line))
        #expect(command.contains("grep -qxF '\(line)' ~/.ssh/authorized_keys") && command.contains(">> ~/.ssh/authorized_keys"))
        #expect(command.filter { $0 == "'" }.count == 6)
        // A line that could end the quotes is never sent.
        #expect(SSHKey.installCommand(publicLine: line + "'; rm -rf ~") == nil)
        #expect(SSHKey.installCommand(publicLine: line + "\nother") == nil)
    }

    @MainActor @Test func everyFailureHasItsOwnPlainWords() {
        let failures: [SSHFailure] = [.unreachable, .timeout, .hostKeyChanged, .keyRefused(passwordAllowed: true), .keyRefused(passwordAllowed: false),
                                      .passwordRefused, .nothingListening, .portBusy, .keyNotInstalled, .failed("x")]
        let words = failures.map { GatewayFailure.ssh($0).message } + [GatewayFailure.sshGated.message]
        #expect(Set(words).count == words.count)
        for text in words {
            #expect(!text.isEmpty && !text.contains("Tailscale") && !text.contains("127.0.0.1"), "\(text)")
        }
        #expect(GatewayFailure.from(SSHFailure.hostKeyChanged) == .ssh(.hostKeyChanged))
        #expect(GatewayFailure.ssh(.keyRefused(passwordAllowed: true)).code == "ssh-key-refused")
        #expect(GatewayFailure.ssh(.passwordRefused).code == "ssh-password-refused")
        #expect(!GatewayFailure.ssh(.passwordRefused).isRejection && !GatewayFailure.sshGated.isRejection)
        // The form shows these words, not the ones written for a typed address.
        let shown = SignInServiceDriver.signInError(SSHFailure.nothingListening)
        #expect(SignInCopy.message(for: shown) == GatewayFailure.ssh(.nothingListening).message)
    }
}

@Suite("SSH: the saved gateway and its session")
nonisolated struct SSHSavedTests {
    static func tunnel(localPort: Int = 19119) -> SSHTunnel {
        SSHTunnel(host: "server.example.com", port: 22, user: "me", remotePort: 9119, localPort: localPort,
                  privateKey: SSHWordsTests.privateKey, hostKey: SSHWordsTests.publicKey)
    }

    @Test func theTunnelIsSavedWithTheGatewayAndOutlivesAnEndedSession() throws {
        let tunnel = Self.tunnel()
        #expect(tunnel.address == "http://127.0.0.1:19119" && tunnel.summary == "me@server.example.com")
        var other = tunnel
        other.port = 2222
        #expect(other.summary == "me@server.example.com:2222" && !other.sameTarget(tunnel))
        var moved = tunnel
        moved.localPort = 19120
        moved.host = "SERVER.example.com"
        #expect(moved.sameTarget(tunnel))
        let stored = StoredAccount(url: tunnel.address, username: StoredAccount.nousUsername(userId: LoopbackSession.userId),
                                   nous: LoopbackSession.tokens("tok-12345678"), ssh: tunnel)
        let back = try #require(SavedAccounts.decode(try SavedAccounts(current: stored.key, accounts: [stored]).encoded()))
        #expect(back.active?.ssh == tunnel && back.active?.hasSession == true)
        #expect(stored.withoutSession.ssh == tunnel && !stored.withoutSession.hasSession)
        // An item written before this field reads as no tunnel.
        let old = Data(#"{"current":"k","accounts":[{"url":"https://hermes.example.com","username":"me"}]}"#.utf8)
        #expect(SavedAccounts.decode(old)?.accounts.first?.ssh == nil)
    }

    @Test func theGatewayIsNamedAfterItsComputerNotThisDevicesLoopback() throws {
        let tunnel = Self.tunnel()
        let stored = StoredAccount(url: tunnel.address, username: StoredAccount.nousUsername(userId: LoopbackSession.userId),
                                   nous: LoopbackSession.tokens("tok-12345678"), ssh: tunnel)
        let account = try #require(stored.gatewayAccount)
        #expect(account.label == "server.example.com" && account.kind == .nous && account.provider == LoopbackSession.provider)
        #expect(GatewayNaming.accountName(account) == "SSH")
        var named = stored
        named.label = "Home Server"
        #expect(named.gatewayAccount?.label == "Home Server")
    }

    @Test func theSessionIsABearerWithNothingToRenew() {
        let tokens = LoopbackSession.tokens("tok-12345678", now: 1000)
        #expect(LoopbackSession.isLoopback(tokens) && !LoopbackSession.isLoopback(nil))
        #expect(!tokens.canRenew && !tokens.needsRenewal(now: 1_000_000) && !tokens.renewsAlongside(now: 1_000_000) && !tokens.needsKeepAlive(now: 1_000_000))
        #expect(tokens.accessToken == "tok-12345678" && tokens.userId == "local")
    }

    @Test func theTokenIsReadFromEitherOfHermessPages() {
        // `hermes serve`'s token-only page (json.dumps), and `hermes dashboard`'s index with the token injected.
        let serve = #"<!doctype html><html><head><script>window.__HERMES_SESSION_TOKEN__="aB3_-xYz0123456789";window.__HERMES_AUTH_REQUIRED__=false;</script></head><body>x</body></html>"#
        let dashboard = #"<script>window.__HERMES_BASE_PATH__="";window.__HERMES_SESSION_TOKEN__ = "Zz9-_token.value~1";</script><div id="root"></div>"#
        #expect(LoopbackSession.token(inPage: serve) == "aB3_-xYz0123456789")
        #expect(LoopbackSession.token(inPage: dashboard) == "Zz9-_token.value~1")
        // A gated Hermes prints none; neither does anything else.
        #expect(LoopbackSession.token(inPage: #"<script>window.__HERMES_AUTH_REQUIRED__=true;</script>"#) == nil)
        #expect(LoopbackSession.token(inPage: #"window.__HERMES_SESSION_TOKEN__="";"#) == nil)
        #expect(LoopbackSession.token(inPage: #"window.__HERMES_SESSION_TOKEN__="a b\"c<script>";"#) == nil)
    }

    @Test func aSocketCarriesTheTokenWhereAnotherCarriesATicket() throws {
        let base = try #require(URL(string: "http://127.0.0.1:19119"))
        let ticketed = try GatewayAddress.socketURL(base: base, profile: "default", ticket: "t-1")
        #expect(ticketed.absoluteString == "ws://127.0.0.1:19119/api/ws?profile=default&ticket=t-1")
        let loopback = try GatewayAddress.socketURL(base: base, profile: "default", ticket: LoopbackSession.ticket("tok-12345678"))
        #expect(loopback.absoluteString == "ws://127.0.0.1:19119/api/ws?profile=default&token=tok-12345678")
        let plugin = try #require(TerminalWire.socketURL(base: base, query: [URLQueryItem(name: "session", value: "s")],
                                                         ticket: LoopbackSession.ticket("tok-12345678")))
        #expect(plugin.query == "session=s&token=tok-12345678")
        #expect(LoopbackSession.socketItem("t-1") == URLQueryItem(name: "ticket", value: "t-1"))
    }

    @Test func onboardingOffersItBesideTheOtherWaysIn() {
        #expect(OnboardingStep.guide.contains(.ssh) && OnboardingStep.allCases.contains(.ssh))
        let copy = OnboardingCopy.SSH.self
        #expect(copy.title == "Over SSH" && copy.text.contains("No Tailscale"))
        // The computer and Hermes Cloud rows are untouched: this is one more row, not a replacement.
        #expect(OnboardingCopy.Start.choices(onMac: false).map(\.step) == [.hermes])
        #expect(!OnboardingCopy.Start.choices(onMac: true).contains { $0.step == .ssh })
    }
}

/// A Hermes with no sign-in gate, as an SSH tunnel finds it: it hands out the token of its current run on its page,
/// and takes it as a bearer. `restart()` gives it the next token, as a real restart does.
nonisolated final class UngatedHermes: Sendable {
    let token = Locked("tok-run-one-12345678")
    let gated = Locked(false)
    let server: LoopbackHTTP

    init() throws {
        let token = self.token, gated = self.gated
        server = try LoopbackHTTP { request in
            let now = token.value, gate = gated.value
            switch (request.method, request.path) {
            case ("GET", "/"):
                let script = gate ? "window.__HERMES_AUTH_REQUIRED__=true;" : "window.__HERMES_SESSION_TOKEN__=\"\(now)\";window.__HERMES_AUTH_REQUIRED__=false;"
                return (200, Data("<!doctype html><html><head><script>\(script)</script></head><body></body></html>".utf8))
            case ("GET", "/api/status"):
                return (200, Data(#"{"version":"1.0.0","auth_required":\#(gate),"auth_providers":[],"auth_flows":[]}"#.utf8))
            case ("GET", "/api/auth/me"), ("GET", "/api/sessions"):
                guard !gate, request.authorization == "Bearer " + now else { return (401, Data(#"{"detail":"Unauthorized"}"#.utf8)) }
                return (200, Data(#"{"user_id":"local","provider":"loopback"}"#.utf8))
            case ("POST", "/api/auth/ws-ticket"):
                return (401, Data(#"{"detail":"Unauthorized"}"#.utf8))      // no gate, no tickets
            default: return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
    }

    func restart() { token.set("tok-run-two-87654321") }
}

@Suite("SSH: signing in through the tunnel", .serialized)
struct SSHSignInTests {
    /// The stand-in computer: SSH in front, an ungated Hermes on its loopback.
    struct Bench {
        let ssh: SSHStandIn
        let hermes: UngatedHermes
        let target: SSHTarget
        let vault: AccountVault
        let tunnels: SSHTunnels
        let identity: SSHIdentity
        let service: SignInService

        @MainActor init(_ name: String, password: String? = "open sesame") async throws {
            ssh = SSHStandIn(password: password)
            hermes = try UngatedHermes()
            let hermesPort = try await hermes.server.start()
            target = SSHTarget(host: "127.0.0.1", port: try ssh.start(), user: "tester", remotePort: Int(hermesPort))
            vault = Fixtures.testVault("ssh-\(name)")
            vault.removeAll()
            tunnels = SSHTunnels(observesForeground: false)
            identity = SSHIdentity(service: "ai.hermes.hqnative.gateway.tests.ssh-\(name)")
            identity.remove()
            service = SignInService(store: AccountStore(vault: vault), tunnels: tunnels, identity: identity)
        }

        @MainActor func end() {
            service.signOut()
            tunnels.stopAll()
            ssh.stop()
            hermes.server.stop()
            vault.removeAll()
            identity.remove()
        }
    }

    @Test func theFirstSignInUsesThePasswordOnceAndLeavesThisDevicesKeyBehind() async throws {
        let bench = try await Bench("first")
        defer { bench.end() }
        let shown = try await bench.service.sshHostKey(bench.target)
        #expect(SSHHostCheck.bare(shown.key) == SSHHostCheck.bare(bench.ssh.hostKey) && !shown.known)
        let account = try await bench.service.signInOverSSH(bench.target, hostKey: shown.key, password: "open sesame", label: "Home Server")
        #expect(account.label == "Home Server" && account.kind == .nous && GatewayNaming.accountName(account) == "SSH")
        // The key this device shows is the key that computer now knows, added by the one command the app runs.
        let line = try #require(bench.service.sshPublicKey)
        #expect(bench.ssh.knownKeys == [SSHHostCheck.bare(line)])
        #expect(bench.ssh.commands.count == 1 && bench.ssh.commands[0] == SSHKey.installCommand(publicLine: line))
        #expect(bench.ssh.signIns.password == 1)
        // Saved: the tunnel, the token of Hermes's run, never the password.
        let saved = try #require(bench.vault.peek())
        let tunnel = try #require(saved.ssh)
        #expect(saved.url == tunnel.address && tunnel.host == "127.0.0.1" && tunnel.user == "tester" && tunnel.remotePort == bench.target.remotePort)
        #expect(SSHHostCheck.bare(tunnel.hostKey) == SSHHostCheck.bare(bench.ssh.hostKey))
        #expect(saved.nous?.accessToken == "tok-run-one-12345678" && LoopbackSession.isLoopback(saved.nous))
        let item = String(decoding: try SavedAccounts(current: saved.key, accounts: [saved]).encoded(), as: UTF8.self)
        #expect(!item.contains("open sesame"))
        // The app's own connection goes through the tunnel: the session check with the bearer, then the socket.
        try await eventually(within: 10, "the socket's handshake through the tunnel") {
            bench.hermes.server.requests.contains { $0.path == "/api/ws" }
        }
        #expect(bench.hermes.server.requests.contains { $0.path == "/api/auth/me" && $0.authorization == "Bearer tok-run-one-12345678" })
        #expect(!bench.hermes.server.requests.contains { $0.path == "/api/auth/ws-ticket" })
        // That computer is known now: a second look says so.
        #expect(try await bench.service.sshHostKey(bench.target).known)
    }

    @Test func afterThatTheKeyAloneGetsInAndTheSameGatewayIsSaved() async throws {
        let bench = try await Bench("again")
        defer { bench.end() }
        let hostKey = bench.ssh.hostKey
        let first = try await bench.service.signInOverSSH(bench.target, hostKey: hostKey, password: "open sesame")
        let port = try #require(bench.vault.peek()?.ssh?.localPort)
        #expect(first.label == "127.0.0.1")
        // Still connected: signing in again runs no second command and asks that computer nothing new.
        _ = try await bench.service.signInOverSSH(bench.target, hostKey: hostKey, password: "open sesame")
        #expect(bench.ssh.signIns == (key: 0, password: 1) && bench.ssh.commands.count == 1)
        // The connection gone (a return from the background): the key alone opens the next one.
        bench.tunnels.returned()
        let again = try await bench.service.signInOverSSH(bench.target, hostKey: hostKey, password: nil)
        #expect(again.id == first.id && bench.vault.peek()?.ssh?.localPort == port)
        #expect(try bench.vault.load()?.accounts.count == 1)
        #expect(bench.ssh.signIns == (key: 1, password: 1) && bench.ssh.commands.count == 1)
        #expect(bench.tunnels.localPorts == [port])
    }

    @Test func aKeyAddedByHandNeedsNoPasswordEvenWhereNoneIsTaken() async throws {
        let bench = try await Bench("by-hand", password: nil)
        defer { bench.end() }
        let hostKey = bench.ssh.hostKey
        // Not known yet, and that computer takes no passwords: the words say to add the key.
        await #expect(throws: GatewayFailure.ssh(.keyRefused(passwordAllowed: false))) {
            _ = try await bench.service.signInOverSSH(bench.target, hostKey: hostKey, password: "open sesame")
        }
        #expect(bench.vault.peek() == nil && bench.tunnels.localPorts.isEmpty)
        bench.ssh.authorize(try #require(bench.service.sshPublicKey))
        _ = try await bench.service.signInOverSSH(bench.target, hostKey: hostKey, password: nil)
        #expect(bench.ssh.commands.isEmpty && bench.ssh.signIns == (key: 1, password: 0))
        #expect(bench.vault.peek()?.ssh != nil)
    }

    @Test func whatGoesWrongSaysWhichPartAndSavesNothing() async throws {
        let bench = try await Bench("wrong")
        defer { bench.end() }
        let hostKey = bench.ssh.hostKey
        // No key there yet and no password typed: it could take one.
        await #expect(throws: GatewayFailure.ssh(.keyRefused(passwordAllowed: true))) {
            _ = try await bench.service.signInOverSSH(bench.target, hostKey: hostKey, password: nil)
        }
        await #expect(throws: GatewayFailure.ssh(.passwordRefused)) {
            _ = try await bench.service.signInOverSSH(bench.target, hostKey: hostKey, password: "wrong")
        }
        // Another computer answering at that name: refused before anything is sent to it.
        await #expect(throws: GatewayFailure.ssh(.hostKeyChanged)) {
            _ = try await bench.service.signInOverSSH(bench.target, hostKey: SSHWordsTests.publicKey, password: "open sesame")
        }
        #expect(bench.ssh.signIns == (key: 0, password: 0) && bench.ssh.commands.isEmpty)
        // Signed in, but nothing listens where Hermes should be.
        var elsewhere = bench.target
        elsewhere.remotePort = 9          // discard: nothing listens on it here
        await #expect(throws: GatewayFailure.ssh(.nothingListening)) {
            _ = try await bench.service.signInOverSSH(elsewhere, hostKey: hostKey, password: "open sesame")
        }
        // Nothing answering SSH at all.
        var nowhere = bench.target
        nowhere.port = 9
        await #expect(throws: GatewayFailure.ssh(.unreachable)) { _ = try await bench.service.sshHostKey(nowhere) }
        #expect(bench.vault.peek() == nil && bench.tunnels.localPorts.isEmpty)
    }

    @Test func aHermesWithItsOwnSignInIsSentToItsAddress() async throws {
        let bench = try await Bench("gated")
        defer { bench.end() }
        bench.hermes.gated.set(true)
        await #expect(throws: GatewayFailure.sshGated) {
            _ = try await bench.service.signInOverSSH(bench.target, hostKey: bench.ssh.hostKey, password: "open sesame")
        }
        #expect(bench.vault.peek() == nil && bench.tunnels.localPorts.isEmpty)
    }

    /// Hermes restarted: its token is another. The first request that is refused reads the page again, goes out
    /// again with the new token, and the Keychain holds it from then on. Nobody is asked to sign in.
    @Test func aRestartedHermesIsFollowedWithoutASignIn() async throws {
        let bench = try await Bench("restart")
        defer { bench.end() }
        _ = try await bench.service.signInOverSSH(bench.target, hostKey: bench.ssh.hostKey, password: "open sesame")
        let saved = try #require(bench.vault.peek())
        let base = try #require(URL(string: saved.url))
        let sshRoute = SSHTunnelRoute(tunnels: bench.tunnels, savedLocalPort: try #require(saved.ssh?.localPort))
        let transport = HTTPTransport(cookies: false, sshRoute: sshRoute)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: saved, base: base, transport: transport, vault: bench.vault, verified: true, tunnels: bench.tunnels)
        #expect(try await auth.mintTicket(timeout: .seconds(8)) == LoopbackSession.ticket("tok-run-one-12345678"))
        bench.hermes.restart()
        let request = URLRequest(url: try GatewayAddress.endpoint(base: base, path: "/api/sessions"), timeoutInterval: 8)
        let (_, response) = try await auth.send(request)
        #expect(response.statusCode == 200)
        #expect(await auth.stored.nous?.accessToken == "tok-run-two-87654321")
        #expect(await auth.rejection == nil)
        #expect(bench.vault.peek()?.nous?.accessToken == "tok-run-two-87654321")
        #expect(try await auth.mintTicket(timeout: .seconds(8)) == LoopbackSession.ticket("tok-run-two-87654321"))
        // Its gate turned on later: that session is over, and the tunnel stays saved for the way back in.
        bench.hermes.gated.set(true)
        await #expect(throws: GatewayFailure.sessionEnded) { _ = try await auth.mintTicket(timeout: .seconds(8)) }
        await bench.vault.flush()
        #expect(bench.vault.peek()?.hasSession == false && bench.vault.peek()?.ssh != nil)
    }

    /// The tunnel itself: a body far larger than one SSH window arrives whole, and a dropped SSH connection is
    /// dialed again by the next request without anyone asking.
    @Test func theTunnelCarriesLargeBodiesAndComesBackAfterADrop() async throws {
        let ssh = SSHStandIn()
        let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let hermes = try LoopbackHTTP { request in request.path == "/big" ? (200, big) : (200, Data("{}".utf8)) }
        let hermesPort = Int(try await hermes.start())
        let sshPort = try ssh.start()
        let tunnels = SSHTunnels(observesForeground: false)
        defer { tunnels.stopAll(); ssh.stop(); hermes.stop() }
        let key = SSHKey.generate()
        ssh.authorize(try #require(SSHKey.publicLine(privateKey: key)))
        let local = try #require(tunnels.freeLocalPort(avoiding: []))
        let tunnel = SSHTunnel(host: "127.0.0.1", port: sshPort, user: "tester", remotePort: hermesPort, localPort: local,
                               privateKey: key, hostKey: ssh.hostKey)
        try await tunnels.open(tunnel, password: nil)
        tunnels.settle(tunnel, saved: true)
        let bound = try #require(tunnels.boundPort(forSavedPort: local))
        #expect(!SSHTunnels.canBind(bound) && tunnels.freeLocalPort(avoiding: []) != local)
        let transport = HTTPTransport(cookies: false, sshRoute: SSHTunnelRoute(tunnels: tunnels, savedLocalPort: local))
        defer { transport.invalidate() }
        let (body, _) = try await transport.data(for: URLRequest(url: try #require(URL(string: tunnel.address + "/big"))),
                                                 pool: .bulk, ceiling: 10 << 20)
        #expect(body == big)
        let link = SSHLink(tunnel: tunnel, bindPort: bound)      // another link for the same bound port can't listen: the port is taken
        await #expect(throws: SSHFailure.portBusy) { try await link.listen().get() }
        // The saved list still names it: it stays. Dropped (a return from the background), it dials again.
        tunnels.sync([tunnel])
        #expect(tunnels.localPorts == [local])
        let before = ssh.signIns.key
        tunnels.sync([])
        #expect(tunnels.localPorts.isEmpty && SSHTunnels.canBind(bound))
        tunnels.sync([tunnel])
        let (again, _) = try await transport.data(for: URLRequest(url: try #require(URL(string: tunnel.address + "/status"))),
                                                  pool: .bulk, ceiling: 1 << 20)
        #expect(again == Data("{}".utf8) && ssh.signIns.key == before + 1)
    }
}

@Suite("SSH: the onboarding screen")
@MainActor struct SSHSetupModelTests {
    final class Driver: SignInDriving {
        var known = false
        var hostKeyFailure: SignInError?
        var signInFailure: SignInError?
        var asked: [SSHTarget] = []
        var signIns: [(target: SSHTarget, hostKey: String, password: String?, label: String?)] = []
        func probe(_ address: String) async -> SignInOptions { SignInOptions(reachable: false, offersNous: false, offersPassword: false) }
        func signInWithPassword(address: String, username: String, password: String) async throws {}
        func signInWithNous(address: String) async throws {}
        func sshPublicKey() -> String? { SSHWordsTests.publicKey + " hermes-hq-iphone" }
        func sshHostKey(_ target: SSHTarget) async throws -> (key: String, known: Bool) {
            asked.append(target)
            if let hostKeyFailure { throw hostKeyFailure }
            return (SSHWordsTests.publicKey, known)
        }
        func signInOverSSH(_ target: SSHTarget, hostKey: String, password: String?, label: String?) async throws {
            signIns.append((target, hostKey, password, label))
            if let signInFailure { throw signInFailure }
        }
    }

    private func make(_ driver: Driver, outcome: @escaping (SignInOutcome) -> Void = { _ in }) -> (SSHSetupModel, SignInModel, Locked<[String]>) {
        let copied = Locked<[String]>([])
        let actions = GuideActions(copy: { text in copied.set(copied.value + [text]); return true }, share: { _, _ in true },
                                   open: { _ in true }, announce: { _ in })
        let form = SignInModel(driver: driver, onOutcome: outcome)
        form.successHaptic = {}
        return (SSHSetupModel(form: form, actions: actions), form, copied)
    }

    @Test func aNewComputerIsShownForAYesBeforeTheSignIn() async throws {
        let driver = Driver()
        var entered = 0
        let (model, form, _) = make(driver) { if $0 == .enter { entered += 1 } }
        #expect(!model.canConnect)
        model.host = "me@server.example.com"
        model.password = "pw"
        model.name = "Home Server"
        #expect(model.canConnect)
        model.connect()
        #expect(model.checking && model.busy)
        await model.task?.value
        // Asked who it is; nothing signed in yet.
        #expect(driver.asked == [SSHTarget(host: "server.example.com", port: 22, user: "me", remotePort: 9119)])
        let confirm = try #require(model.confirm)
        #expect(!model.checking && driver.signIns.isEmpty && confirm.hostKey == SSHWordsTests.publicKey)
        model.trust(confirm)
        #expect(model.signingIn && model.confirm == nil)
        await form.attemptTask?.value
        #expect(driver.signIns.count == 1 && driver.signIns[0].password == "pw" && driver.signIns[0].label == "Home Server")
        #expect(driver.signIns[0].hostKey == SSHWordsTests.publicKey && entered == 1 && model.error.isEmpty)
    }

    @Test func aComputerAlreadyTrustedGoesStraightOnWithNoPasswordSent() async throws {
        let driver = Driver()
        driver.known = true
        let (model, form, _) = make(driver)
        model.host = "server.example.com"
        model.user = "me"
        model.port = "2222"
        model.connect()
        await model.task?.value
        await form.attemptTask?.value
        #expect(model.confirm == nil && driver.signIns.count == 1)
        #expect(driver.signIns[0].target.port == 2222 && driver.signIns[0].password == nil && driver.signIns[0].label == nil)
    }

    @Test func whatIsWrongIsSaidOnThisScreenAndTheFormStaysClean() async throws {
        let driver = Driver()
        let (model, form, _) = make(driver)
        model.host = "server.example.com"
        model.connect()
        #expect(model.invalid == .user && model.error == OnboardingCopy.SSH.userInvalid && driver.asked.isEmpty)
        model.user = "me"
        #expect(model.error.isEmpty && model.invalid == nil)
        // The computer can't be reached: its own words, no confirm.
        driver.hostKeyFailure = SignInServiceDriver.signInError(SSHFailure.unreachable)
        model.connect()
        await model.task?.value
        #expect(model.error == GatewayFailure.ssh(.unreachable).message && model.confirm == nil && !model.busy)
        // The key isn't known there: the password field is where to go, and the form behind shows nothing.
        driver.hostKeyFailure = nil
        driver.known = true
        driver.signInFailure = SignInServiceDriver.signInError(SSHFailure.keyRefused(passwordAllowed: true))
        model.connect()
        await model.task?.value
        await form.attemptTask?.value
        #expect(model.error == GatewayFailure.ssh(.keyRefused(passwordAllowed: true)).message && model.wantsPassword)
        #expect(form.error == nil && form.busy == nil && !model.busy)
        // A wrong password is cleared for the next try.
        model.password = "wrong"
        driver.signInFailure = SignInServiceDriver.signInError(SSHFailure.passwordRefused)
        model.connect()
        await model.task?.value
        await form.attemptTask?.value
        #expect(model.password.isEmpty && model.error == GatewayFailure.ssh(.passwordRefused).message)
    }

    @Test func leavingTheScreenDropsAnAnswerStillOnItsWay() async throws {
        let driver = Driver()
        let (model, _, _) = make(driver)
        model.host = "me@server.example.com"
        model.password = "pw"
        model.connect()
        model.left()
        await model.task?.value
        #expect(model.confirm == nil && !model.checking && model.password.isEmpty && driver.signIns.isEmpty)
    }

    @Test func thisDevicesKeyIsThereToCopy() {
        let (model, _, copied) = make(Driver())
        #expect(model.publicKey == SSHWordsTests.publicKey + " hermes-hq-iphone")
        model.copyKey()
        #expect(copied.value == [SSHWordsTests.publicKey + " hermes-hq-iphone"] && model.keyStatus == OnboardingCopy.SSH.keyCopied)
    }
}

@Suite("SSH: sharing from another app")
nonisolated struct SSHShareTests {
    /// The Share extension runs outside the app, where the tunnel is not: it says so at once. Inside the app (a
    /// shortcut asking a bot) the same account goes on as any other.
    @Test func theShareExtensionSaysOnlyTheAppCanReachIt() throws {
        let tunnel = SSHSavedTests.tunnel()
        let stored = StoredAccount(url: tunnel.address, username: StoredAccount.nousUsername(userId: LoopbackSession.userId),
                                   nous: LoopbackSession.tokens("tok-12345678"), ssh: tunnel)
        let item = try SavedAccounts(current: stored.key, accounts: [stored]).encoded()
        #expect(ShareAccounts.current(in: item)?.overSSH == true)
        let other = StoredAccount(url: "https://hermes.example.com", username: "me")
        let plain = try SavedAccounts(current: other.key, accounts: [other]).encoded()
        #expect(ShareAccounts.current(in: plain)?.overSSH == false)
        let keychain = MemoryShareKeychain(item)
        #expect(throws: ShareFailure.overSSH) { try ShareSender.account(keychain: keychain, roster: nil, inExtension: true) }
        #expect(throws: ShareFailure.noRoster) { try ShareSender.account(keychain: keychain, roster: nil, inExtension: false) }
        #expect(ShareFailure.overSSH.blocksSheet && !ShareFailure.overSSH.retryable && ShareFailure.named("overSSH") == .overSSH)
        #expect(ShareFailure.overSSH.message.contains("SSH") && !ShareFailure.overSSH.message.contains("Tailscale"))
    }
}
