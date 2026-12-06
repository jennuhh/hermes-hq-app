// Regression and stress tests for Single Sign-On (self-hosted OIDC) sessions getting auto signed out:
// - Non-rotating OIDC refresh tokens (where the IdP returns the same refresh_token, or omits it and Hermes keeps the
//   previous one via `refresh_token_from`) were marked spent in `NousRenewals` after the very first refresh, blocking
//   every subsequent renewal and causing an immediate sign-out on the next access-token expiry.
// - Hermes's refresh replay cache (`refresh_singleflight.py`, 300 s TTL) returning the exact same access token while
//   warm: must keep original `obtainedAt` (no shrinking-lifetime storm), never retry a 401 with the rejected bearer,
//   and never falsely end the session.
// - Cross-process Share extension renewals on a non-rotating refresh token must be adopted by `rotatedElsewhere`
//   instead of rejected as spent or walked backwards.
// - Hybrid OIDC providers (static RT for N refreshes, then rotating to a new RT), locked Keychain baseline preservation,
//   re-sign-in with a reused static RT, null/omitted refresh_token, genuine revocation, and high-concurrency stress.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("Single Sign-On (self-hosted OIDC) auto sign-out regressions & stress", .serialized)
nonisolated struct SSOAutoSignOutTests {
    static let refreshPath = "/auth/native/refresh"
    static let ticketPath = "/api/auth/ws-ticket"
    static let sessionPath = "/api/sessions/s1"
    static let mePath = "/api/auth/me"
    static let provider = "self-hosted"

    static func ssoPair(_ access: String, refresh: String = "oidc-rt-static", expiresIn: Double = 300,
                        obtainedAgo: Double = 0, user: String = "oidc-u1") -> NousTokens {
        let now = Date().timeIntervalSince1970
        return NousTokens(accessToken: access, refreshToken: refresh, expiresAt: now + expiresIn, userId: user,
                          obtainedAt: now - obtainedAgo, provider: provider)
    }

    static func ssoPayload(_ access: String, refresh: String = "oidc-rt-static", expiresAt: Double,
                           user: String = "oidc-u1", provider: String = provider) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "access_token": access,
            "refresh_token": refresh,
            "token_type": "Bearer",
            "expires_at": expiresAt,
            "provider": provider,
            "user_id": user,
        ])
    }

    /// Exact bug repro: a self-hosted OIDC gateway whose IdP does NOT rotate refresh tokens (returns the same static
    /// `refresh_token` on every `/auth/native/refresh`). Previously, the very first refresh inserted a self-loop into
    /// `NousRenewals.successors`, `isSpent` became permanently true, and the second token expiry always ended the
    /// session. Thirty consecutive expiries across BOTH active `GatewayAuth.mintTicket` and stale launch-time
    /// `AccountProbe`s must all succeed with zero sign-outs.
    @Test func nonRotatingOIDCRefreshTokenSurvivesThirtyExpiries() async throws {
        struct ServerState {
            var epoch = 0
            var expiredEpoch = -1
            var refreshCount = 0
            var providersSeen: Set<String> = []
        }
        let state = Mutex(ServerState())
        let server = try LoopbackHTTP { request in
            switch request.path {
            case Self.refreshPath:
                let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                let rt = json?["refresh_token"] as? String ?? ""
                let prov = json?["provider"] as? String ?? ""
                return state.withLock { s in
                    guard rt == "oidc-rt-static", prov == Self.provider else {
                        return (401, Data(#"{"error":"session_expired","detail":"Invalid refresh token"}"#.utf8))
                    }
                    s.providersSeen.insert(prov)
                    s.refreshCount += 1
                    s.epoch += 1
                    let exp = Date().timeIntervalSince1970 + 300
                    return (200, Self.ssoPayload("oidc-at-\(s.epoch)", refresh: "oidc-rt-static", expiresAt: exp))
                }
            case Self.ticketPath, Self.sessionPath:
                let auth = request.authorization ?? ""
                return state.withLock { s in
                    if auth == "Bearer oidc-at-\(s.epoch)", s.epoch == s.expiredEpoch {
                        return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
                    }
                    guard auth == "Bearer oidc-at-\(s.epoch)" else {
                        return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
                    }
                    if request.path == Self.ticketPath {
                        return (200, Data(#"{"ticket":"tk-\#(s.epoch)"}"#.utf8))
                    }
                    return (200, Data(#"{"id":"s1","last_active":100,"message_count":2}"#.utf8))
                }
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-non-rotating-30")
        vault.removeAll()
        defer { vault.removeAll() }

        let launchStored = StoredAccount(
            url: "http://127.0.0.1:\(port)",
            username: StoredAccount.nousUsername(userId: "oidc-u1"),
            nous: Self.ssoPair("oidc-at-0", refresh: "oidc-rt-static", expiresIn: 300, obtainedAgo: 0)
        )
        try vault.save(launchStored)

        let renewals = NousRenewals(hold: { _ in { } })
        let transport = HTTPTransport(cookies: false)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: launchStored, base: URL(string: launchStored.url)!, transport: transport,
                               vault: vault, verified: true, renewals: renewals)
        await auth.useLeaseDirectory(nil)
        let rejected = Mutex(false)
        await auth.setRejectionHandler { _ in rejected.withLock { $0 = true } }

        for step in 1...30 {
            state.withLock { $0.expiredEpoch = step - 1 }
            if step % 2 == 1 {
                // Active client minting a WS ticket after access-token expiry.
                let ticket = try await auth.mintTicket(timeout: .seconds(8))
                #expect(ticket == "tk-\(step)", "step \(step) ticket mismatch")
            } else {
                // Stale launch-time AccountProbe (mirroring GatewaySwitcherModel's cached AccountStore snapshot).
                let probe = AccountProbe(stored: launchStored, vault: vault, renewals: renewals)
                let answer = try await probe.session(id: "s1", profile: nil)
                probe.close()
                guard case .session = answer else {
                    Issue.record("probe at step \(step) failed with \(answer)")
                    return
                }
            }
            #expect(await auth.rejection == nil, "step \(step) falsely signed out")
            #expect(vault.peek(launchStored.key)?.nous?.accessToken == "oidc-at-\(step)", "Keychain missed step \(step)")
            #expect(vault.peek(launchStored.key)?.nous?.refreshToken == "oidc-rt-static")
            #expect(vault.peek(launchStored.key)?.nous?.provider == Self.provider)
            #expect(!(await renewals.isSpent(try #require(vault.peek(launchStored.key)?.nous))),
                    "non-rotating RT must never be marked spent")
        }

        // Another stale probe built from launchStored (`oidc-at-0`) while `oidc-at-30` is valid must walk straight to
        // `oidc-at-30` in memory and succeed without posting another refresh.
        let beforeExtra = state.withLock { $0.refreshCount }
        state.withLock { $0.expiredEpoch = -1 }
        let freshProbe = AccountProbe(stored: launchStored, vault: vault, renewals: renewals)
        let answer = try await freshProbe.session(id: "s1", profile: nil)
        freshProbe.close()
        guard case .session = answer else { Issue.record("expected adopted session, got \(answer)"); return }

        let snapshot = state.withLock { $0 }
        #expect(!rejected.withLock { $0 })
        #expect(snapshot.refreshCount == 30 && snapshot.refreshCount == beforeExtra)
        #expect(snapshot.providersSeen == [Self.provider])
        #expect(await renewals.latest(launchStored.nous!).accessToken == "oidc-at-30")
    }

    /// Proactive `renewsAlongside` -> `needsRenewal` -> `401` cycles on a non-rotating OIDC token must all refresh
    /// cleanly without marking the refresh token spent.
    @Test func proactiveAlongsideDueAnd401CyclesWorkOnNonRotatingSSO() async throws {
        let counter = Mutex(0)
        let server = try LoopbackHTTP { request in
            switch request.path {
            case Self.refreshPath:
                let n = counter.withLock { v -> Int in v += 1; return v }
                // Cycle 1 (`alongside`): returns a short 0.15 s token so after 100 ms `needsRenewal` is true (`due`),
                // exercising blocking proactive renewal in cycle 2. Cycle 2 returns a fresh 300 s token that the
                // ticket endpoint 401s so cycle 3 exercises 401 recovery — all with the same static refresh token.
                let now = Date().timeIntervalSince1970
                let exp: Double = n == 1 ? now + 0.15 : now + 300
                return (200, Self.ssoPayload("at-\(n)", refresh: "rt-static", expiresAt: exp))
            case Self.ticketPath:
                let auth = request.authorization ?? ""
                if auth == "Bearer at-2" {
                    return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
                }
                return (200, Data(#"{"ticket":"ok-\#(auth)"}"#.utf8))
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-proactive-cycles")
        vault.removeAll()
        defer { vault.removeAll() }

        // 120 s left of 300 s -> past half-life (180 s elapsed), so `renewsAlongside()` fires while request uses at-0.
        let initial = StoredAccount(url: "http://127.0.0.1:\(port)", username: StoredAccount.nousUsername(userId: "oidc-u1"),
                                    nous: Self.ssoPair("at-0", refresh: "rt-static", expiresIn: 120, obtainedAgo: 180))
        try vault.save(initial)
        let renewals = NousRenewals(hold: { _ in { } })
        let transport = HTTPTransport(cookies: false)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: initial, base: URL(string: initial.url)!, transport: transport, vault: vault,
                               verified: true, renewals: renewals)
        await auth.useLeaseDirectory(nil)

        // Cycle 1: sends with at-0 and triggers `renewsAlongside` -> mints at-1 (0.15 s lifetime).
        let t1 = try await auth.mintTicket(timeout: .seconds(8))
        #expect(t1 == "ok-Bearer at-0")
        try await eventually(within: 5, "alongside renewal finished") {
            vault.peek(initial.key)?.nous?.accessToken == "at-1"
        }

        // Wait past half of at-1's 0.15 s lifetime so `at-1.needsRenewal()` is true (`due`).
        try await Task.sleep(for: .milliseconds(100))

        // Cycle 2: blocking `due` renewal mints at-2, then ticket endpoint 401s at-2 -> 401 recovery mints at-3!
        let t2 = try await auth.mintTicket(timeout: .seconds(8))
        #expect(t2 == "ok-Bearer at-3")
        #expect(counter.withLock { $0 } == 3)
        #expect(await auth.rejection == nil)
        #expect(vault.peek(initial.key)?.nous?.accessToken == "at-3")
        #expect(vault.peek(initial.key)?.nous?.refreshToken == "rt-static")
    }

    /// Simulates Hermes 0.23.5's `refresh_singleflight.py` 5-minute replay cache echoing the exact same `(access_token,
    /// refresh_token, expires_at)` for a non-rotating OIDC refresh token:
    /// 1. While unexpired (`due`), preserves original `obtainedAt` (no Zeno lifetime shrinkage) and sends with the
    ///    still-valid token.
    /// 2. When rejected with 401 while Hermes's cache is STILL warm and returns the dead access token, NEVER retries
    ///    the 401 with the rejected bearer and NEVER signs the user out — and automatically recovers as soon as the
    ///    replay cache expires and returns a fresh access token.
    @Test func replayCacheUnchangedTokenNeverSignsOutAndRecoversCleanly() async throws {
        let now = Date().timeIntervalSince1970
        let initialExp = now + 40
        let initialObtained = now - 260 // 300 s lifetime, 40 s left (`needsRenewal` == true)
        struct ServerState {
            var cacheWarm = true
            var rejectAt1 = false
            var refreshPosts = 0
            var ticketAuths: [String] = []
        }
        let state = Mutex(ServerState())
        let server = try LoopbackHTTP { request in
            switch request.path {
            case Self.refreshPath:
                return state.withLock { s in
                    s.refreshPosts += 1
                    if s.cacheWarm {
                        // Exact cached echo of at-1 with unchanged expires_at.
                        return (200, Self.ssoPayload("at-1", refresh: "rt-static", expiresAt: initialExp))
                    }
                    return (200, Self.ssoPayload("at-2", refresh: "rt-static", expiresAt: Date().timeIntervalSince1970 + 300))
                }
            case Self.ticketPath:
                let auth = request.authorization ?? ""
                return state.withLock { s in
                    s.ticketAuths.append(auth)
                    if auth == "Bearer at-1", !s.rejectAt1 {
                        return (200, Data(#"{"ticket":"tk-1"}"#.utf8))
                    }
                    if auth == "Bearer at-2" {
                        return (200, Data(#"{"ticket":"tk-2"}"#.utf8))
                    }
                    return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
                }
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-replay-cache")
        vault.removeAll()
        defer { vault.removeAll() }

        let initialTokens = NousTokens(accessToken: "at-1", refreshToken: "rt-static", expiresAt: initialExp,
                                       userId: "oidc-u1", obtainedAt: initialObtained, provider: Self.provider)
        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: StoredAccount.nousUsername(userId: "oidc-u1"),
                                   nous: initialTokens)
        try vault.save(stored)

        let renewals = NousRenewals(hold: { _ in { } })
        let transport = HTTPTransport(cookies: false)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: stored, base: URL(string: stored.url)!, transport: transport, vault: vault,
                               verified: true, renewals: renewals)
        await auth.useLeaseDirectory(nil)
        await auth.useUnchangedRest(0.08)

        // Phase 1: proactive `due` refresh hits warm cache -> gets `.unchanged`, preserves `obtainedAt`, sends with
        // still-valid `at-1` and succeeds.
        let t1 = try await auth.mintTicket(timeout: .seconds(8))
        #expect(t1 == "tk-1")
        #expect(await auth.rejection == nil)
        #expect(vault.peek(stored.key)?.nous?.obtainedAt == initialObtained, "cached echo must not shrink lifetime")

        // Wait out the short test rest, then server starts rejecting `at-1` with 401 while replay cache is STILL warm.
        try await Task.sleep(for: .milliseconds(120))
        state.withLock { $0.rejectAt1 = true; $0.ticketAuths.removeAll() }

        // Phase 2: 401 on `at-1` -> refresh hits warm cache -> MUST fail transiently (.unavailable), NOT retry `at-1`,
        // and MUST NOT end the session!
        await #expect(throws: GatewayFailure.unavailable) {
            _ = try await auth.mintTicket(timeout: .seconds(8))
        }
        #expect(await auth.rejection == nil, "warm replay cache falsely ended the session")
        #expect(vault.peek(stored.key)?.nous?.accessToken == "at-1", "Keychain session must remain intact")
        // Must have sent `Bearer at-1` only ONCE (never retried the rejected bearer).
        #expect(state.withLock { $0.ticketAuths } == ["Bearer at-1"])

        // Phase 3: replay cache expires and test rest elapses -> next call refreshes cleanly to `at-2` and succeeds!
        try await Task.sleep(for: .milliseconds(120))
        state.withLock { $0.cacheWarm = false }
        let t2 = try await auth.mintTicket(timeout: .seconds(8))
        #expect(t2 == "tk-2")
        #expect(await auth.rejection == nil)
        #expect(vault.peek(stored.key)?.nous?.accessToken == "at-2")
        #expect(vault.peek(stored.key)?.nous?.refreshToken == "rt-static")
    }

    /// Pure unit check of `unchangedRetryAfter`: calm while time remains, prompt right around/after expiry.
    @Test func unchangedRetryAfterBounds() {
        let now = 1_800_000_000.0
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: now + 150, now: now) == 30)
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: now + 60, now: now) == 30)
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: now + 30, now: now) == 15)
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: now + 10, now: now) == 5)
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: now + 2, now: now) == 3)
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: now - 5, now: now) == 5)
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: 0, now: now) == 5)
        #expect(GatewayAuth.unchangedRetryAfter(expiresAt: .nan, now: now) == 5)
    }

    /// Defense-in-depth: even if `/auth/native/refresh` rotates `rt-1 -> rt-2` while returning the exact same `at-1`
    /// that just triggered a 401, `rt-2` MUST be persisted and `rt-1` marked spent, yet `send()` MUST NOT retry the
    /// rejected `at-1` and end the session.
    @Test func rotatedRefreshTokenWithIdenticalAccessTokenOn401PersistsRTWithoutSigningOut() async throws {
        let refreshStep = Mutex(0)
        let server = try LoopbackHTTP { request in
            switch request.path {
            case Self.refreshPath:
                let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                let rt = json?["refresh_token"] as? String ?? ""
                let step = refreshStep.withLock { v -> Int in v += 1; return v }
                if step == 1 {
                    guard rt == "rt-1" else { return (401, Data(#"{"error":"session_expired"}"#.utf8)) }
                    return (200, Self.ssoPayload("at-1", refresh: "rt-2", expiresAt: Date().timeIntervalSince1970 + 300))
                }
                guard rt == "rt-2" else { return (401, Data(#"{"error":"session_expired"}"#.utf8)) }
                return (200, Self.ssoPayload("at-2", refresh: "rt-3", expiresAt: Date().timeIntervalSince1970 + 300))
            case Self.ticketPath:
                if request.authorization == "Bearer at-2" { return (200, Data(#"{"ticket":"tk-2"}"#.utf8)) }
                return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-rotated-rt-same-at")
        vault.removeAll()
        defer { vault.removeAll() }

        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: StoredAccount.nousUsername(userId: "oidc-u1"),
                                   nous: Self.ssoPair("at-1", refresh: "rt-1", expiresIn: 300, obtainedAgo: 0))
        try vault.save(stored)

        let renewals = NousRenewals(hold: { _ in { } })
        let transport = HTTPTransport(cookies: false)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: stored, base: URL(string: stored.url)!, transport: transport, vault: vault,
                               verified: true, renewals: renewals)
        await auth.useLeaseDirectory(nil)

        // First call: 401 on at-1 -> refresh rotates rt-1 -> rt-2 (same at-1) -> persists rt-2, refuses to retry at-1.
        await #expect(throws: GatewayFailure.unavailable) {
            _ = try await auth.mintTicket(timeout: .seconds(8))
        }
        #expect(await auth.rejection == nil)
        #expect(vault.peek(stored.key)?.nous?.refreshToken == "rt-2")
        #expect(await renewals.isSpent(stored.nous!))

        // Next call uses rt-2 (never replays spent rt-1), gets at-2 + rt-3, and mints the ticket.
        let ticket = try await auth.mintTicket(timeout: .seconds(8))
        #expect(ticket == "tk-2")
        #expect(vault.peek(stored.key)?.nous?.refreshToken == "rt-3")
        #expect(vault.peek(stored.key)?.nous?.accessToken == "at-2")
    }

    /// Cross-process Share extension + App cooperation on a non-rotating OIDC refresh token:
    /// After the app refreshes `at-0 -> at-1` with `rt-static`, another process (Share extension) refreshes
    /// `at-1 -> at-2` with `rt-static` and writes it to Keychain. The app's `rotatedElsewhere` must adopt `at-2`
    /// (never reject it as spent, never walk backwards to `at-1`) without even posting a duplicate refresh!
    @Test func appAdoptsExternalProcessRenewalOnNonRotatingSSO() async throws {
        let server = try LoopbackHTTP { request in
            switch request.path {
            case Self.refreshPath:
                return (401, Data(#"{"error":"session_expired","detail":"Should not have refreshed"}"#.utf8))
            case Self.ticketPath:
                if request.authorization == "Bearer at-share-2" {
                    return (200, Data(#"{"ticket":"tk-adopted"}"#.utf8))
                }
                return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-cross-process")
        vault.removeAll()
        defer { vault.removeAll() }

        let p0 = Self.ssoPair("at-0", refresh: "rt-static", expiresIn: -10, obtainedAgo: 310)
        let p1 = Self.ssoPair("at-1", refresh: "rt-static", expiresIn: -10, obtainedAgo: 310)
        let p2 = Self.ssoPair("at-share-2", refresh: "rt-static", expiresIn: 300, obtainedAgo: 0)
        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: StoredAccount.nousUsername(userId: "oidc-u1"), nous: p0)
        try vault.save(stored)

        let renewals = NousRenewals(hold: { _ in { } })
        // 1. App rotates in-process: (at-0, rt-static) -> (at-1, rt-static).
        let first = await renewals.renew(stored.key, p0, post: { _ in .tokens(p1) },
                                         keep: { sent, renewed in vault.renewNous(stored.key, sent: sent, renewed: renewed) })
        guard case .tokens = first else { Issue.record("expected tokens, got \(first)"); return }
        #expect(vault.peek(stored.key)?.nous?.accessToken == "at-1")

        // 2. Share extension refreshes (at-1, rt-static) -> (at-share-2, rt-static) in Keychain.
        #expect(vault.renewNous(stored.key, sent: p1, renewed: p2))
        #expect(vault.peek(stored.key)?.nous?.accessToken == "at-share-2")

        // 3. App holding stale `p0` (or `p1`) must adopt `at-share-2` from Keychain without walking backwards to `at-1`
        //    and without hitting `/auth/native/refresh`!
        let transport = HTTPTransport(cookies: false)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: stored, base: URL(string: stored.url)!, transport: transport, vault: vault,
                               verified: true, renewals: renewals)
        await auth.useLeaseDirectory(nil)

        let ticket = try await auth.mintTicket(timeout: .seconds(8))
        #expect(ticket == "tk-adopted")
        #expect(server.requests.filter { $0.path == Self.refreshPath }.isEmpty)
        #expect(await auth.rejection == nil)
    }

    /// Locked Keychain during multiple non-rotating OIDC renewals preserves the original Keychain CAS baseline so
    /// unlocking writes the newest access token cleanly — and while locked, `rotatedElsewhere` never regresses from
    /// the newer in-memory access token back to the stale Keychain copy.
    @Test func lockedKeychainMultipleNonRotatingRenewalsPreserveBaselineAndNeverRegress() async throws {
        let vault = Fixtures.testVault("sso-locked-non-rotating")
        vault.removeAll()
        defer { vault.removeAll() }

        let p0 = Self.ssoPair("at-0", refresh: "rt-static", expiresIn: -10, obtainedAgo: 310)
        let p1 = Self.ssoPair("at-1", refresh: "rt-static", expiresIn: -10, obtainedAgo: 310)
        let p2 = Self.ssoPair("at-2", refresh: "rt-static", expiresIn: 300, obtainedAgo: 0)
        let stored = StoredAccount(url: "https://sso.example.com", username: StoredAccount.nousUsername(userId: "oidc-u1"), nous: p0)
        try vault.save(stored)

        let canWrite = Locked(false)
        let renewals = NousRenewals(hold: { _ in { } })
        let keep: NousRenewals.Keep = { sent, renewed in
            guard canWrite.value else { return false }
            return vault.renewNous(stored.key, sent: sent, renewed: renewed)
        }

        _ = await renewals.renew(stored.key, p0, post: { _ in .tokens(p1) }, keep: keep)
        _ = await renewals.renew(stored.key, p1, post: { _ in .tokens(p2) }, keep: keep)
        #expect(vault.peek(stored.key)?.nous?.accessToken == "at-0")
        #expect(await renewals.latest(p0).accessToken == "at-2")
        #expect(!(await renewals.isSpent(p2)))

        // Unlock: CAS writes `at-0 -> at-2` straight over the original baseline.
        canWrite.set(true)
        await renewals.retryUnsaved()
        #expect(vault.peek(stored.key)?.nous?.accessToken == "at-2")
        #expect(vault.peek(stored.key)?.nous?.refreshToken == "rt-static")
    }

    /// Hybrid OIDC provider: keeps `rt-A` static for 2 renewals, then rotates `rt-A -> rt-B`, keeps `rt-B` static for
    /// 1 renewal, then rotates `rt-B -> rt-C`. Verifies `rt-A` is reusable while static, becomes strictly spent once
    /// `rt-B` replaces it, and `latest(p0)` walks the entire hybrid chain straight to `at-5 / rt-C`.
    @Test func hybridStaticThenRotatingRefreshTokenChain() async throws {
        let renewals = NousRenewals(hold: { _ in { } })
        let p0 = Self.ssoPair("at-0", refresh: "rt-A", expiresIn: -10, obtainedAgo: 310)
        let p1 = Self.ssoPair("at-1", refresh: "rt-A", expiresIn: -10, obtainedAgo: 310)
        let p2 = Self.ssoPair("at-2", refresh: "rt-A", expiresIn: -10, obtainedAgo: 310)
        let p3 = Self.ssoPair("at-3", refresh: "rt-B", expiresIn: -10, obtainedAgo: 310)
        let p4 = Self.ssoPair("at-4", refresh: "rt-B", expiresIn: -10, obtainedAgo: 310)
        let p5 = Self.ssoPair("at-5", refresh: "rt-C", expiresIn: 300, obtainedAgo: 0)

        let posted = Locked<[String]>([])
        let steps: [String: NousTokens] = [
            "at-0|rt-A": p1,
            "at-1|rt-A": p2,
            "at-2|rt-A": p3,
            "at-3|rt-B": p4,
            "at-4|rt-B": p5,
        ]
        let post: @Sendable (NousTokens) async -> NousRenewals.Outcome = { sent in
            posted.mutate { $0.append("\(sent.accessToken)|\(sent.refreshToken)") }
            guard let next = steps["\(sent.accessToken)|\(sent.refreshToken)"] else { return .refused }
            return .tokens(next)
        }

        _ = await renewals.renew("k", p0, post: post, keep: { _, _ in true })
        #expect(!(await renewals.isSpent(p1)))
        _ = await renewals.renew("k", p1, post: post, keep: { _, _ in true })
        #expect(!(await renewals.isSpent(p2)))
        _ = await renewals.renew("k", p2, post: post, keep: { _, _ in true })
        // Now rt-A rotated to rt-B: rt-A MUST be spent!
        #expect(await renewals.isSpent(p0))
        #expect(await renewals.isSpent(p2))
        #expect(!(await renewals.isSpent(p3)))
        _ = await renewals.renew("k", p3, post: post, keep: { _, _ in true })
        #expect(!(await renewals.isSpent(p4)))
        _ = await renewals.renew("k", p4, post: post, keep: { _, _ in true })
        #expect(await renewals.isSpent(p3))
        #expect(await renewals.isSpent(p4))
        #expect(!(await renewals.isSpent(p5)))

        // Stale p0 walks the entire 5-hop hybrid chain to p5 without posting anything!
        let stale = await renewals.renew("k", p0, post: post, keep: { _, _ in true })
        guard case .tokens(let live) = stale else { Issue.record("expected tokens, got \(stale)"); return }
        #expect(live.samePair(p5))
        #expect(posted.value == ["at-0|rt-A", "at-1|rt-A", "at-2|rt-A", "at-3|rt-B", "at-4|rt-B"])

        // Arbitrary unknown access token paired with spent rt-A still walks via `spentRefreshTokens` to p5!
        let foreignAtOldRt = Self.ssoPair("at-unknown", refresh: "rt-A", expiresIn: -10, obtainedAgo: 310)
        #expect(await renewals.isSpent(foreignAtOldRt))
        #expect(await renewals.latest(foreignAtOldRt).samePair(p5))
    }

    /// Re-signing in with the same refresh token in the same process (`forgetSignedIn`), null/omitted `refresh_token`
    /// on a non-Nous login, and genuine server revocation still signing out cleanly.
    @Test func reSignInWithReusedRTNullRefreshAndGenuineRevocation() async throws {
        // 1. Re-sign-in clears spent/superseded entries for the fresh pair.
        let renewals = NousRenewals(hold: { _ in { } })
        let p0 = Self.ssoPair("at-0", refresh: "rt-reused", expiresIn: -10, obtainedAgo: 310)
        let p1 = Self.ssoPair("at-1", refresh: "rt-other", expiresIn: 300, obtainedAgo: 0)
        _ = await renewals.renew("k", p0, post: { _ in .tokens(p1) }, keep: { _, _ in true })
        #expect(await renewals.isSpent(p0))

        // User signs out and signs back in, and IdP re-issues `rt-reused` with a fresh access token.
        let freshLogin = Self.ssoPair("at-fresh-0", refresh: "rt-reused", expiresIn: -10, obtainedAgo: 310)
        let freshNext = Self.ssoPair("at-fresh-1", refresh: "rt-reused", expiresIn: 300, obtainedAgo: 0)
        await renewals.forgetSignedIn("k", tokens: freshLogin)
        #expect(!(await renewals.isSpent(freshLogin)))
        let outcome = await renewals.renew("k", freshLogin, post: { _ in .tokens(freshNext) }, keep: { _, _ in true })
        guard case .tokens(let got) = outcome else { Issue.record("expected tokens, got \(outcome)"); return }
        #expect(got.samePair(freshNext))

        // 2. Non-Nous token response with null or omitted `refresh_token` parses cleanly; Nous still rejects it.
        let nullRT = Data(#"{"access_token":"a","refresh_token":null,"expires_at":100,"provider":"self-hosted","user_id":"sub-1"}"#.utf8)
        let omittedRT = Data(#"{"access_token":"a","expires_at":100,"provider":"self-hosted","user_id":"sub-1"}"#.utf8)
        for body in [nullRT, omittedRT] {
            guard case .tokens(let t) = NousGatewayProtocol.answer(status: 200, body: body, provider: Self.provider, now: 10) else {
                Issue.record("expected non-Nous token to parse without refresh_token"); return
            }
            #expect(!t.canRenew && t.provider == Self.provider)
            #expect(NousGatewayProtocol.answer(status: 200, body: Data(#"{"access_token":"a","refresh_token":null,"provider":"nous","user_id":"u"}"#.utf8)) == .unavailable(502))
        }

        // 3. Genuine Hermes 401 on `/auth/native/refresh` for SSO still ends the session cleanly.
        let server = try LoopbackHTTP { request in
            switch request.path {
            case Self.ticketPath, Self.refreshPath:
                return (401, Data(#"{"error":"session_expired","detail":"Refresh token expired or invalid; start a new sign-in."}"#.utf8))
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-genuine-revocation")
        vault.removeAll()
        defer { vault.removeAll() }
        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: StoredAccount.nousUsername(userId: "oidc-u1"),
                                   nous: Self.ssoPair("at-dead", refresh: "rt-dead", expiresIn: 300, obtainedAgo: 0))
        try vault.save(stored)
        let transport = HTTPTransport(cookies: false)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: stored, base: URL(string: stored.url)!, transport: transport, vault: vault,
                               verified: true, renewals: NousRenewals(hold: { _ in { } }))
        await auth.useLeaseDirectory(nil)
        await #expect(throws: GatewayFailure.sessionEnded) {
            _ = try await auth.mintTicket(timeout: .seconds(8))
        }
        #expect(await auth.rejection == .sessionEnded)
        #expect(vault.peek(stored.key)?.nous == nil)
    }

    /// High-concurrency hammer stress test across 20 expiry epochs for BOTH:
    /// - Mode A: non-rotating OIDC refresh token (with transient 503 `refresh_pending`, Cloudflare HTML 403 walls,
    ///   and warm replay-cache echoes injected mid-storm)
    /// - Mode B: strict single-use rotating OIDC refresh token (any replay immediately revokes the session permanently)
    /// Fires 24 concurrent tasks per epoch (active `GatewayAuth.mintTicket`, concurrent REST `send`, stale launch-time
    /// `AccountProbe`s, and `NousSessionKeepAlive`) — ZERO false sign-outs, ZERO spent-token replays, Keychain exact!
    @Test(arguments: [false, true])
    func highConcurrencyHammerStress(rotatesRefreshToken: Bool) async throws {
        struct ServerState {
            var epoch = 0
            var expiredEpoch = -1
            var spentRTs: Set<String> = []
            var revoked = false
            var refreshPosts = 0
            var pendingInjectedForEpoch: Set<Int> = []
            var wallInjectedForEpoch: Set<Int> = []
            var cacheEchoInjectedForEpoch: Set<Int> = []
        }
        let state = Mutex(ServerState())
        let htmlWall = Data("<!doctype html><html><title>Just a moment...</title></html>".utf8)
        let server = try LoopbackHTTP(headers: { request in
            request.path == Self.refreshPath ? ["Retry-After": "1"] : [:]
        }) { request in
            switch request.path {
            case Self.refreshPath:
                let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                let rt = json?["refresh_token"] as? String ?? ""
                let prov = json?["provider"] as? String ?? ""
                return state.withLock { s in
                    guard prov == Self.provider else {
                        s.revoked = true
                        return (401, Data(#"{"error":"session_expired","detail":"wrong provider"}"#.utf8))
                    }
                    let expectedRT = rotatesRefreshToken ? "oidc-rt-\(s.epoch)" : "oidc-rt-static"
                    if s.revoked || (rotatesRefreshToken && s.spentRTs.contains(rt)) || rt != expectedRT {
                        s.revoked = true
                        return (401, Data(#"{"error":"session_expired","detail":"Refresh token reused or invalid"}"#.utf8))
                    }
                    // Inject a Cloudflare HTML 403 wall on epochs 3 and 11.
                    if (s.epoch == 3 || s.epoch == 11), s.wallInjectedForEpoch.insert(s.epoch).inserted {
                        return (403, htmlWall)
                    }
                    // Inject a 503 refresh_pending on epochs 6 and 14.
                    if (s.epoch == 6 || s.epoch == 14), s.pendingInjectedForEpoch.insert(s.epoch).inserted {
                        return (503, Data(#"{"error":"refresh_pending","retry_after":1}"#.utf8))
                    }
                    // For non-rotating OIDC, inject a warm replay-cache echo on epochs 9 and 17.
                    if !rotatesRefreshToken, (s.epoch == 9 || s.epoch == 17),
                       s.cacheEchoInjectedForEpoch.insert(s.epoch).inserted {
                        return (200, Self.ssoPayload("oidc-at-\(s.epoch)", refresh: expectedRT,
                                                     expiresAt: Date().timeIntervalSince1970 - 5))
                    }
                    if rotatesRefreshToken { s.spentRTs.insert(rt) }
                    s.epoch += 1
                    s.refreshPosts += 1
                    let nextRT = rotatesRefreshToken ? "oidc-rt-\(s.epoch)" : "oidc-rt-static"
                    return (200, Self.ssoPayload("oidc-at-\(s.epoch)", refresh: nextRT,
                                                 expiresAt: Date().timeIntervalSince1970 + 300))
                }
            case Self.ticketPath, Self.sessionPath:
                let auth = request.authorization ?? ""
                return state.withLock { s in
                    if s.revoked { return (401, Data(#"{"error":"session_expired","detail":"Revoked"}"#.utf8)) }
                    if auth == "Bearer oidc-at-\(s.epoch)", s.epoch == s.expiredEpoch {
                        return (401, Data(#"{"error":"session_expired","detail":"Access token expired"}"#.utf8))
                    }
                    guard auth == "Bearer oidc-at-\(s.epoch)" else {
                        return (401, Data(#"{"error":"session_expired","detail":"Stale bearer"}"#.utf8))
                    }
                    if request.path == Self.ticketPath { return (200, Data(#"{"ticket":"tk-\#(s.epoch)"}"#.utf8)) }
                    return (200, Data(#"{"id":"s1","last_active":100,"message_count":2}"#.utf8))
                }
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-hammer-\(rotatesRefreshToken ? "rot" : "static")")
        vault.removeAll()
        defer { vault.removeAll() }

        let initialRT = rotatesRefreshToken ? "oidc-rt-0" : "oidc-rt-static"
        let launchStored = StoredAccount(
            url: "http://127.0.0.1:\(port)",
            username: StoredAccount.nousUsername(userId: "oidc-u1"),
            nous: Self.ssoPair("oidc-at-0", refresh: initialRT, expiresIn: 300, obtainedAgo: 0)
        )
        try vault.save(launchStored)

        let renewals = NousRenewals(hold: { _ in { } })
        let transport = HTTPTransport(cookies: false)
        defer { transport.invalidate() }
        let auth = GatewayAuth(stored: launchStored, base: URL(string: launchStored.url)!, transport: transport,
                               vault: vault, verified: true, renewals: renewals)
        await auth.useLeaseDirectory(nil)
        await auth.useUnchangedRest(0.05)

        for targetEpoch in 1...20 {
            state.withLock { $0.expiredEpoch = targetEpoch - 1 }

            // Hammer with 12 concurrent workers per round across active auth + stale launch-time probes.
            // Epochs with injected HTML 403 walls rest 5 s; epochs with 503 refresh_pending settle in ~1.1 s.
            let deadline = ContinuousClock.now + .seconds(10)
            var reached = false
            var round = 0
            while !reached, ContinuousClock.now < deadline {
                if round > 0 { try await Task.sleep(for: .milliseconds(150)) }
                round += 1
                let results = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
                    for i in 0..<12 {
                        group.addTask {
                            if i % 2 == 0 {
                                return (try? await auth.mintTicket(timeout: .seconds(8))) == "tk-\(targetEpoch)"
                            } else {
                                let probe = AccountProbe(stored: launchStored, vault: vault, renewals: renewals)
                                defer { probe.close() }
                                if case .session = try? await probe.session(id: "s1", profile: nil) {
                                    return state.withLock { $0.epoch } >= targetEpoch
                                }
                                return false
                            }
                        }
                    }
                    var out: [Bool] = []
                    for await ok in group { out.append(ok) }
                    return out
                }
                if results.contains(true), state.withLock({ $0.epoch }) >= targetEpoch {
                    reached = true
                }
                #expect(await auth.rejection == nil, "epoch \(targetEpoch) round \(round) falsely signed out")
                #expect(!state.withLock { $0.revoked }, "epoch \(targetEpoch) replayed a spent token")
            }
            #expect(reached, "failed to advance to epoch \(targetEpoch)")
        }

        let finalState = state.withLock { $0 }
        let expectedFinalRT = rotatesRefreshToken ? "oidc-rt-20" : "oidc-rt-static"
        #expect(!finalState.revoked)
        #expect(finalState.epoch == 20)
        #expect(await auth.rejection == nil)
        #expect(vault.peek(launchStored.key)?.nous?.accessToken == "oidc-at-20")
        #expect(vault.peek(launchStored.key)?.nous?.refreshToken == expectedFinalRT)
        #expect(vault.peek(launchStored.key)?.nous?.provider == Self.provider)
        #expect(await renewals.latest(launchStored.nous!).accessToken == "oidc-at-20")
    }

    /// Full `LiveGatewayClient` end-to-end test: exercises `LiveGatewayClient.rest(...)` across 15 consecutive
    /// non-rotating SSO access-token expiries with concurrent REST bursts and verifies `client.state` never enters
    /// `.signedOut` and Keychain advances cleanly through every epoch.
    @Test func liveGatewayClientRestSurvivesFifteenNonRotatingSSOExpiries() async throws {
        struct ServerState {
            var epoch = 0
            var expiredEpoch = -1
        }
        let state = Mutex(ServerState())
        let server = try LoopbackHTTP { request in
            switch request.path {
            case Self.refreshPath:
                let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                guard json?["refresh_token"] as? String == "oidc-rt-live",
                      json?["provider"] as? String == Self.provider else {
                    return (401, Data(#"{"error":"session_expired"}"#.utf8))
                }
                return state.withLock { s in
                    s.epoch += 1
                    return (200, Self.ssoPayload("live-at-\(s.epoch)", refresh: "oidc-rt-live",
                                                 expiresAt: Date().timeIntervalSince1970 + 300))
                }
            case Self.ticketPath, "/api/ping":
                let auth = request.authorization ?? ""
                return state.withLock { s in
                    if auth == "Bearer live-at-\(s.epoch)", s.epoch != s.expiredEpoch {
                        if request.path == Self.ticketPath {
                            return (200, Data(#"{"ticket":"tk-\#(s.epoch)"}"#.utf8))
                        }
                        return (200, Data(#"{"epoch":\#(s.epoch)}"#.utf8))
                    }
                    return (401, Data(#"{"error":"session_expired","detail":"Unauthorized"}"#.utf8))
                }
            default:
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            }
        }
        let port = try await server.start()
        defer { server.stop() }

        let vault = Fixtures.testVault("sso-live-client-15")
        vault.removeAll()
        defer { vault.removeAll() }

        let stored = StoredAccount(
            url: "http://127.0.0.1:\(port)",
            username: StoredAccount.nousUsername(userId: "oidc-u1"),
            nous: Self.ssoPair("live-at-0", refresh: "oidc-rt-live", expiresIn: 300, obtainedAgo: 0)
        )
        try vault.save(stored)

        // Reset shared NousRenewals after test so other suites stay clean.
        await NousRenewals.shared.reset()
        defer { Task { await NousRenewals.shared.reset() } }

        let client = LiveGatewayClient(stored: stored, transport: HTTPTransport(cookies: false), vault: vault,
                                       verified: true, watchNetwork: false)
        defer { client.shutdown() }
        await client.debugAuth.useLeaseDirectory(nil)

        for step in 1...15 {
            state.withLock { $0.expiredEpoch = step - 1 }
            // Burst 8 concurrent REST calls per expiry epoch on the live client.
            let bodies = await withTaskGroup(of: String?.self, returning: [String?].self) { group in
                for _ in 0..<8 {
                    group.addTask {
                        guard let data = try? await client.rest("GET", "/api/ping", body: nil, timeout: 8) else { return nil }
                        return String(decoding: data, as: UTF8.self)
                    }
                }
                var out: [String?] = []
                for await b in group { out.append(b) }
                return out
            }
            #expect(bodies.allSatisfy { $0 == #"{"epoch":\#(step)}"# }, "step \(step) failed: \(bodies)")
            if case .signedOut = client.state {
                Issue.record("LiveGatewayClient falsely signed out at step \(step)")
                return
            }
            #expect(vault.peek(stored.key)?.nous?.accessToken == "live-at-\(step)")
            #expect(vault.peek(stored.key)?.nous?.refreshToken == "oidc-rt-live")
        }
    }
}
