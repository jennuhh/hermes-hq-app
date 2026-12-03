// Regression tests for self-hosted password gateway cookie persistence across app restarts:
//   - reverse-proxy trailing-slash and subpath cookies (`Path=/hermes/`, `Path=/api`)
//   - retrying cookie persistence after a transient Keychain lock + flushing on backgrounding/teardown
//   - syncing `cookieLedger` when `performRefresh` adopts cookies rotated by another process
//   - persisting rotated cookies on `AccountREST` / restored `GatewayAuth(verified: false)` 2xx `/api/` responses
//   - persisting sliding-window cookie expiry extensions

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Password cookie persistence", .serialized)
struct PasswordCookiePersistenceTests {
    private static func makeCookie(name: String, value: String, domain: String, path: String = "/",
                                   secure: Bool = false, expires: Date? = Date(timeIntervalSinceNow: 3600)) -> HTTPCookie {
        var props: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if let expires { props[.expires] = expires }
        if secure { props[.secure] = "TRUE" }
        return HTTPCookie(properties: props)!
    }

    @Test func gatewayCookiesMatchSubpathsTrailingSlashesAndRespectIsolation() {
        let baseSubpath = URL(string: "https://hermes.example.com/hermes")!
        let baseRoot = URL(string: "https://hermes.example.com")!
        let httpLAN = URL(string: "http://192.168.1.50:8080")!
        let ipv6 = URL(string: "http://[fd7a:115c:a1e0::1]:8080")!

        // Trailing-slash reverse-proxy prefix, exact prefix, ancestor, and /api subpath all match.
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/hermes/", secure: true), to: baseSubpath))
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/hermes", secure: true), to: baseSubpath))
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/hermes/api", secure: true), to: baseSubpath))
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/", secure: true), to: baseSubpath))
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/api", secure: true), to: baseRoot))
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/auth", secure: true), to: baseRoot))

        // Unrelated sibling paths and prefix-collision paths never match.
        #expect(!GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/other", secure: true), to: baseSubpath))
        #expect(!GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/hermes2", secure: true), to: baseSubpath))

        // Domain rules (host-only, dot-prefixed wildcard, no suffix spoof).
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: ".example.com", path: "/", secure: true), to: baseRoot))
        #expect(!GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: ".example.com", path: "/", secure: true),
                                        to: URL(string: "https://notexample.com")!))
        #expect(!GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "other.example.com", path: "/", secure: true), to: baseRoot))

        // Secure cookies never match cleartext HTTP; IPv4 & IPv6 match their own hosts.
        #expect(!GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "192.168.1.50", path: "/", secure: true), to: httpLAN))
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "192.168.1.50", path: "/", secure: false), to: httpLAN))
        #expect(GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "fd7a:115c:a1e0::1", path: "/", secure: false), to: ipv6))

        // Expired cookies are excluded.
        #expect(!GatewayCookies.applies(Self.makeCookie(name: "at", value: "1", domain: "hermes.example.com", path: "/", secure: true,
                                                        expires: Date(timeIntervalSinceNow: -60)), to: baseRoot))
    }

    @Test func trailingSlashReverseProxyCookieSurvivesSignInAndColdRestart() async throws {
        let vault = Fixtures.testVault("pw-subpath")
        vault.removeAll()
        defer { vault.removeAll() }

        let server = try LoopbackHTTP(headers: { request in
            if request.method == "POST", request.path == "/hermes/auth/password-login" {
                return ["Set-Cookie": "hermes_session_at=at-subpath; Path=/hermes/; Max-Age=3600; HttpOnly; SameSite=Lax"]
            }
            return [:]
        }) { request in
            switch (request.method, request.path) {
            case ("GET", "/hermes/api/auth/providers"):
                return (200, Data(#"{"providers":[{"name":"basic","supports_password":true}]}"#.utf8))
            case ("POST", "/hermes/auth/password-login"):
                return (200, Data(#"{"ok":true}"#.utf8))
            case ("GET", "/hermes/api/auth/me"):
                guard request.headers["cookie"]?.contains("hermes_session_at=at-subpath") == true else {
                    return (401, Data(#"{"error":"unauthenticated","detail":"Unauthorized"}"#.utf8))
                }
                return (200, Data(#"{"user_id":"tester"}"#.utf8))
            case ("POST", "/hermes/api/auth/ws-ticket"):
                guard request.headers["cookie"]?.contains("hermes_session_at=at-subpath") == true else {
                    return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
                }
                return (200, Data(#"{"ticket":"tk-subpath"}"#.utf8))
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        // 1. Sign in against the subpath gateway (trailing slash stripped by GatewayAddress.validated).
        let address = "http://127.0.0.1:\(port)/hermes/"
        let firstLaunch = await MainActor.run { SignInService(store: AccountStore(vault: vault)) }
        let account = try await firstLaunch.signInWithPassword(address: address, username: "tester", password: "secret")
        #expect(account.baseURL.absoluteString == "http://127.0.0.1:\(port)/hermes")

        let saved = try #require(vault.peek())
        #expect(saved.hasSession)
        #expect(saved.cookies?.contains(where: { $0.name == "hermes_session_at" && $0.value == "at-subpath" && $0.path == "/hermes/" }) == true)

        // 2. Simulate a cold app restart: fresh SignInService restores `.signedIn`, fresh transport mints a ticket.
        let secondLaunch = await MainActor.run { SignInService(store: AccountStore(vault: vault)) }
        let restoredState = await secondLaunch.restoreState()
        #expect(restoredState == .signedIn(account))

        let restoredTransport = HTTPTransport(cookies: true)
        defer { restoredTransport.invalidate() }
        let restoredAuth = GatewayAuth(stored: saved, base: account.baseURL, transport: restoredTransport, vault: vault, verified: false)
        let ticket = try await restoredAuth.mintTicket(timeout: .seconds(5))
        #expect(ticket == "tk-subpath")
    }

    @Test func apiSubpathCookieSurvivesSignInAndColdRestart() async throws {
        let vault = Fixtures.testVault("pw-api-subpath")
        vault.removeAll()
        defer { vault.removeAll() }

        let server = try LoopbackHTTP(headers: { request in
            if request.method == "POST", request.path == "/auth/password-login" {
                return ["Set-Cookie": "hermes_session_at=at-api; Path=/api; Max-Age=3600; HttpOnly"]
            }
            return [:]
        }) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/auth/providers"):
                return (200, Data(#"{"providers":[{"name":"basic","supports_password":true}]}"#.utf8))
            case ("POST", "/auth/password-login"):
                return (200, Data(#"{"ok":true}"#.utf8))
            case ("GET", "/api/auth/me"):
                guard request.headers["cookie"]?.contains("hermes_session_at=at-api") == true else {
                    return (401, Data(#"{"error":"unauthenticated","detail":"Unauthorized"}"#.utf8))
                }
                return (200, Data(#"{"user_id":"tester"}"#.utf8))
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let service = await MainActor.run { SignInService(store: AccountStore(vault: vault)) }
        let account = try await service.signInWithPassword(address: "http://127.0.0.1:\(port)", username: "tester", password: "secret")
        let saved = try #require(vault.peek())
        #expect(saved.cookies?.contains(where: { $0.name == "hermes_session_at" && $0.value == "at-api" && $0.path == "/api" }) == true)

        let restarted = await MainActor.run { SignInService(store: AccountStore(vault: vault)) }
        #expect(await restarted.restoreState() == .signedIn(account))
    }

    @Test func persistCookiesRetriesAfterTransientKeychainLockAndFlushesForBackground() async throws {
        let locked = Locked(true)
        var vault = Fixtures.testVault("pw-lock-retry")
        vault.lockedForTests = { locked.value }
        vault.removeAll()
        defer {
            locked.set(false)
            vault.removeAll()
        }

        let server = try LoopbackHTTP(headers: { request in
            if request.path == "/api/sessions" {
                return ["Set-Cookie": "hermes_session_at=v2; Path=/; Max-Age=3600; HttpOnly"]
            }
            return [:]
        }) { request in
            request.path == "/api/sessions" ? (200, Data(#"{"sessions":[]}"#.utf8)) : (404, Data())
        }
        let port = try await server.start()
        defer { server.stop() }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let initial = [SavedCookie(name: "hermes_session_at", value: "v1", domain: "127.0.0.1", path: "/",
                                   expires: Date().timeIntervalSince1970 + 3600)]
        let stored = StoredAccount(url: base.absoluteString, username: "tester", cookies: initial, provider: "basic")
        locked.set(false)
        try vault.save(stored)
        locked.set(true)

        let transport = HTTPTransport(cookies: true)
        defer { transport.invalidate() }
        transport.installCookies(initial)
        let auth = GatewayAuth(stored: stored, base: base, transport: transport, vault: vault, verified: true)

        // Response rotates cookie v1 -> v2 while Keychain is locked; write fails transiently.
        let (_, response) = try await auth.send(URLRequest(url: base.appending(path: "/api/sessions")))
        #expect(response.statusCode == 200)
        await vault.flush()
        #expect(vault.peek()?.cookies?.first(where: { $0.name == "hermes_session_at" })?.value == "v1")

        // Once unlocked, persistForBackground() retries against the unchanged ledger and awaits flush.
        locked.set(false)
        await auth.persistForBackground()
        #expect(vault.peek()?.cookies?.first(where: { $0.name == "hermes_session_at" })?.value == "v2")
    }

    @Test func performRefreshAdoptsKeychainCookiesAndSyncsLedgerForSubsequentRotation() async throws {
        let vault = Fixtures.testVault("pw-adopt-ledger")
        vault.removeAll()
        defer { vault.removeAll() }

        let server = try LoopbackHTTP(headers: { request in
            // When /api/auth/me receives v2 (rotated by another process), rotate it further to v3.
            if request.path == "/api/auth/me", request.headers["cookie"]?.contains("sid=v2") == true {
                return ["Set-Cookie": "sid=v3; Path=/; Max-Age=3600; HttpOnly"]
            }
            return [:]
        }) { request in
            let cookie = request.headers["cookie"] ?? ""
            switch request.path {
            case "/api/sessions":
                if cookie.contains("sid=v3") { return (200, Data(#"{"sessions":[]}"#.utf8)) }
                return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
            case "/api/auth/me":
                if cookie.contains("sid=v2") { return (200, Data(#"{"user_id":"tester"}"#.utf8)) }
                return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
            default:
                return (404, Data())
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let v1 = [SavedCookie(name: "sid", value: "v1", domain: "127.0.0.1", path: "/", expires: Date().timeIntervalSince1970 + 3600)]
        let v2 = [SavedCookie(name: "sid", value: "v2", domain: "127.0.0.1", path: "/", expires: Date().timeIntervalSince1970 + 3600)]
        let stored = StoredAccount(url: base.absoluteString, username: "tester", cookies: v1, provider: "basic")
        try vault.save(stored)

        let transport = HTTPTransport(cookies: true)
        defer { transport.invalidate() }
        transport.installCookies(v1)
        let auth = GatewayAuth(stored: stored, base: base, transport: transport, vault: vault, verified: true)

        // Another process (e.g. Share extension) rotated Keychain from v1 -> v2.
        #expect(vault.swapCookies(stored.key, expected: v1, new: v2))

        // App hits 401 with v1 -> adopts v2 from Keychain -> server rotates v2 -> v3 -> persists v3 to Keychain!
        let (_, response) = try await auth.send(URLRequest(url: base.appending(path: "/api/sessions")))
        #expect(response.statusCode == 200)
        await vault.flush()
        #expect(vault.peek()?.cookies?.first(where: { $0.name == "sid" })?.value == "v3")
    }

    @Test func accountRESTPersistsRotatedCookiesBeforeTransportTeardown() async throws {
        let vault = Fixtures.testVault("pw-account-rest")
        vault.removeAll()
        defer { vault.removeAll() }

        let server = try LoopbackHTTP(headers: { request in
            if request.path == "/api/plugins/test/ping" {
                return ["Set-Cookie": "sid=rotated-by-rest; Path=/; Max-Age=3600; HttpOnly"]
            }
            return [:]
        }) { request in
            guard request.path == "/api/plugins/test/ping",
                  request.headers["cookie"]?.contains("sid=initial") == true else {
                return (401, Data(#"{"error":"unauthenticated","detail":"Unauthorized"}"#.utf8))
            }
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        let port = try await server.start()
        defer { server.stop() }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let initial = [SavedCookie(name: "sid", value: "initial", domain: "127.0.0.1", path: "/",
                                   expires: Date().timeIntervalSince1970 + 3600)]
        let stored = StoredAccount(url: base.absoluteString, username: "tester", cookies: initial, provider: "basic")
        try vault.save(stored)

        let answer = await AccountREST.call(stored, vault: vault, method: "GET", path: "/api/plugins/test/ping", body: nil)
        #expect(answer.status == 200)
        // Wait for AccountREST's settleRenewal + vault.flush().
        for _ in 0..<40 {
            await vault.flush()
            if vault.peek()?.cookies?.first(where: { $0.name == "sid" })?.value == "rotated-by-rest" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(vault.peek()?.cookies?.first(where: { $0.name == "sid" })?.value == "rotated-by-rest")
    }

    @Test func slidingWindowCookieExpiryExtensionPersistsToKeychain() async throws {
        let vault = Fixtures.testVault("pw-sliding-exp")
        vault.removeAll()
        defer { vault.removeAll() }

        let server = try LoopbackHTTP(headers: { request in
            if request.path == "/api/sessions" {
                return ["Set-Cookie": "sid=same-value; Path=/; Max-Age=7200; HttpOnly"]
            }
            return [:]
        }) { request in
            request.path == "/api/sessions" ? (200, Data(#"{"sessions":[]}"#.utf8)) : (404, Data())
        }
        let port = try await server.start()
        defer { server.stop() }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let shortExpiry = Date().timeIntervalSince1970 + 600
        let initial = [SavedCookie(name: "sid", value: "same-value", domain: "127.0.0.1", path: "/", expires: shortExpiry)]
        let stored = StoredAccount(url: base.absoluteString, username: "tester", cookies: initial, provider: "basic")
        try vault.save(stored)

        let transport = HTTPTransport(cookies: true)
        defer { transport.invalidate() }
        transport.installCookies(initial)
        let auth = GatewayAuth(stored: stored, base: base, transport: transport, vault: vault, verified: true)

        let (_, response) = try await auth.send(URLRequest(url: base.appending(path: "/api/sessions")))
        #expect(response.statusCode == 200)
        await auth.persistForBackground()

        let persistedExpiry = try #require(vault.peek()?.cookies?.first(where: { $0.name == "sid" })?.expires)
        #expect(persistedExpiry > shortExpiry + 3000)
    }

    @Test func shareKitMatchingCapturesSubpathCookieForKeychainUpdate() throws {
        let config = URLSessionConfiguration.ephemeral
        let jar = try #require(config.httpCookieStorage)
        let base = URL(string: "https://hermes.example.com/hermes")!
        jar.setCookie(Self.makeCookie(name: "__Secure-hermes_session_at", value: "s2", domain: "hermes.example.com",
                                      path: "/hermes/", secure: true))
        let encoded = GatewayCookies.matching(in: jar, for: base).map(ShareAccounts.encode)
        #expect(encoded.count == 1)
        #expect(encoded.first?["name"] as? String == "__Secure-hermes_session_at")
        #expect(encoded.first?["path"] as? String == "/hermes/")
    }
}
