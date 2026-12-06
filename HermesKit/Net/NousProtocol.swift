// Sign in with Nous, the parts that need no UI (spec 01 §6, §7): PKCE, the gateway's native authorize URL, the token
// answer, and the per-account renewal single flight with its successor map (refresh tokens rotate with reuse
// detection: sending a spent one revokes the whole session).

import CryptoKit
import Foundation
import os
import Security
import UIKit

nonisolated enum NousPKCE {
    static func randomURLSafe(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "No system randomness")
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// RFC 7636 S256: base64url(sha256(ascii(verifier))), no padding.
    static func challenge(for verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    /// A 64-byte verifier (86 characters) and its S256 challenge; a new pair per attempt.
    static func pair() -> (verifier: String, challenge: String) {
        let verifier = randomURLSafe(bytes: 64)
        return (verifier, challenge(for: verifier))
    }

    /// 32 random bytes, base64url.
    static func state() -> String { randomURLSafe(bytes: 32) }

    /// Constant-time comparison of the echoed state with the one this sign-in sent.
    static func sameState(_ a: String?, _ b: String) -> Bool {
        guard let a, !a.isEmpty, !b.isEmpty else { return false }
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// [own-login] A browser login a gateway offers that isn't Nous: its provider name on the wire, and what the gateway
/// calls it.
nonisolated struct BrowserLogin: Sendable, Equatable {
    var provider: String
    var displayName: String

    /// The button's words. The gateway's stock name for a self-hosted OIDC login is jargon; anything else it named
    /// itself is shown as named.
    var buttonTitle: String {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == "self-hosted" || name.isEmpty || name.count > 24 { return "Sign in with Single Sign-On" }
        return "Sign in with " + name
    }
}

nonisolated enum NousGatewayProtocol {
    /// `<gateway>/auth/native/authorize?provider=nous&code_challenge=…&code_challenge_method=S256&redirect_uri=…&state=…`
    /// `provider` is the gateway's name for the login it brokers: "nous", or its own (a self-hosted OIDC login).
    static func authorizeURL(gateway: URL, provider: String = nous, challenge: String, redirect: String, state: String) -> URL? {
        guard var parts = URLComponents(string: gateway.absoluteString + "/auth/native/authorize") else { return nil }
        parts.percentEncodedQuery = strictQuery([("provider", provider), ("code_challenge", challenge), ("code_challenge_method", "S256"),
                                                 ("redirect_uri", redirect), ("state", state)])
        return parts.url
    }

    /// A query whose names and values keep only letters, digits and "-._~"; everything else is percent-encoded.
    /// `URLQueryItem` leaves ":", "/" and "+" as they are, which is a valid URL but not a safe one to send: the
    /// gateway reads values form-encoded (a bare "+" is a space), and a reverse proxy's stock exploit filter refuses
    /// any query holding "=http://" (Nginx Proxy Manager's Block Common Exploits answered the loopback
    /// `redirect_uri` with 403 before the gateway saw it; a tester's report, 2026-11-12). The receiver decodes the
    /// same text either way.
    static func strictQuery(_ items: [(name: String, value: String)]) -> String {
        // Spelled out: `CharacterSet.alphanumerics` holds the letters and digits of every script.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func enc(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        return items.map { enc($0.name) + "=" + enc($0.value) }.joined(separator: "&")
    }

    static let nous = "nous"

    /// `/api/status` offers Nous to native apps: providers ∋ "nous" and flows ∋ "native_pkce".
    static func offersNous(status: JSONValue) -> Bool {
        let providers = status["auth_providers"]?.array?.compactMap(\.string) ?? []
        return providers.contains(nous) && offersBrowserSignIn(status: status)
    }

    /// `/api/status` offers some browser sign-in to native apps (flows ∋ "native_pkce").
    static func offersBrowserSignIn(status: JSONValue) -> Bool {
        (status["auth_flows"]?.array?.compactMap(\.string) ?? []).contains("native_pkce")
    }

    /// [own-login] The gateway's own browser login when it has no Nous one (a self-hosted OIDC provider: Authentik,
    /// Keycloak, Authelia…; tester Papy 2026-11-12), from `GET /api/auth/providers`: the first provider that signs in
    /// in a browser rather than with a typed password. The gateway's native sign-in brokers any such provider.
    static func ownLogin(providers body: JSONValue) -> BrowserLogin? {
        for entry in body["providers"]?.array ?? [] {
            guard let name = entry["name"]?.string, !name.isEmpty, name != nous, entry["supports_password"]?.bool != true else { continue }
            return BrowserLogin(provider: name, displayName: entry["display_name"]?.string ?? "")
        }
        return nil
    }

    enum Answer: Equatable, Sendable { case tokens(NousTokens), refused(String), unavailable(Int) }

    /// Whether a `/auth/native/refresh` response means Hermes is still rotating this refresh token upstream
    /// (`503 {"error":"refresh_pending", ...}`): the caller should retry the same pair after `retryAfter`.
    static func isRefreshPending(status: Int, body: Data) -> Bool {
        guard status == 503, let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return false }
        return object["error"] as? String == "refresh_pending"
    }

    /// Retry wait from a `Retry-After` header, falling back to a JSON `"retry_after"` number in the body.
    static func retryAfter(header: String?, body: Data) -> TimeInterval? {
        if let parsed = RetryLater.parse(header) { return parsed }
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let seconds = (object["retry_after"] as? NSNumber)?.doubleValue, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    /// The `/auth/native/token` or `/auth/native/refresh` answer (spec 01 §6.1 step 10).
    /// The pair must be for `provider`, the login this account signed in with.
    static func answer(status: Int, body: Data, provider: String = nous, now: Double = Date().timeIntervalSince1970) -> Answer {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        switch status {
        case 200:
            guard let object, let access = object["access_token"] as? String, !access.isEmpty,
                  let user = (object["user_id"] as? String) ?? (object["user_id"] as? NSNumber)?.stringValue, !user.isEmpty,
                  object["provider"] as? String == provider else { return .unavailable(502) }
            // [own-login] A self-hosted login may hand out no refresh token (no offline_access scope: empty, null, or
            // omitted): the session then lasts as long as its access token. Nous always sends a non-empty refresh token.
            let refresh: String
            if let raw = object["refresh_token"] as? String {
                guard !raw.isEmpty || provider != nous else { return .unavailable(502) }
                refresh = raw
            } else if provider != nous, object["refresh_token"] == nil || object["refresh_token"] is NSNull {
                refresh = ""
            } else {
                return .unavailable(502)
            }
            let rawExpires = (object["expires_at"] as? NSNumber)?.doubleValue ?? 0
            let expires = rawExpires.isFinite && rawExpires >= 0 && rawExpires <= 1e12 ? rawExpires : 0
            return .tokens(NousTokens(accessToken: access, refreshToken: refresh, expiresAt: expires, userId: user, obtainedAt: now,
                                      provider: provider == nous ? nil : provider))
        case 400, 401, 403:
            // [kept-session] A refusal counts only when Hermes (or the Nous edge) wrote it. A proxy's or Cloudflare's
            // page with the same status says nothing about the pair, which was never spent: keep the session.
            guard GatewayRefusal.isHermes(body) else { return .unavailable(status) }
            return .refused((object?["error"] as? String) ?? (status == 403 ? "not_authorized" : "session_expired"))
        default: return .unavailable(status)
        }
    }
}

/// One renewal per account at a time, shared by every client in this process; a pair already rotated past is swapped
/// for its successor instead of being sent again (spec 01 §7.3 rules 1–3, 5).
actor NousRenewals {
    static let shared = NousRenewals()

    /// `unavailable`: the gateway's status, the `Retry-After` it sent, and whether Hermes said `refresh_pending`
    /// (Portal is still rotating; the same pair must be collected after `retryAfter` so the rotated token isn't stranded).
    /// `unchanged`: the gateway echoed the exact same access token without extending its expiry (e.g. Hermes's refresh
    /// replay cache for a non-rotating OIDC refresh token): keep the existing pair's `obtainedAt` and retry later.
    enum Outcome: Sendable {
        case tokens(NousTokens)
        case unchanged(NousTokens)
        case refused
        case unavailable(Int, retryAfter: TimeInterval?, pending: Bool = false)
        case failed(GatewayFailure)
    }

    private struct FlightKey: Hashable, Sendable {
        let accountKey: String
        let userId: String
        let refreshToken: String
    }

    private struct PairKey: Hashable, Sendable {
        let userId: String
        let accessToken: String
        let refreshToken: String

        init(_ tokens: NousTokens) {
            userId = tokens.userId
            accessToken = tokens.accessToken
            refreshToken = tokens.refreshToken
        }
    }

    private var flights: [FlightKey: (id: UUID, task: Task<Outcome, Never>)] = [:]
    /// Refresh tokens rotated away to a *different* refresh token (`renewed.refreshToken != sent.refreshToken`),
    /// mapped to their successor. Non-rotating OIDC refresh tokens (`renewed.refreshToken == sent.refreshToken`) are
    /// never placed here: they remain reusable across every subsequent renewal.
    private var spentRefreshTokens: [String: NousTokens] = [:]
    /// Pairs replaced by a newer pair in this run (both rotating and non-rotating refresh tokens), keyed by
    /// `(userId, accessToken, refreshToken)` so stale launch-time snapshots advance to the live pair without walking
    /// backwards over a newer pair saved by another process.
    private var superseded: [PairKey: NousTokens] = [:]
    /// Rotations Keychain couldn't take yet (locked): written again by `retryUnsaved`, with the `keep` that failed.
    private var unsaved: [String: (sent: NousTokens, renewed: NousTokens, keep: Keep)] = [:]
    typealias Keep = @Sendable (_ sent: NousTokens, _ renewed: NousTokens) -> Bool
    private var watchingUnlock = false

    /// Keeps the app running while a rotation is out; answers the release. [n20 B1] Portal spends the refresh token the
    /// moment it answers: a suspension between its answer and the Keychain write would leave the saved copy spent.
    typealias Hold = @Sendable (String) async -> @Sendable () async -> Void
    private let hold: Hold

    /// iOS's background time (`BackgroundTime`), ended once the rotation is written or has failed.
    static let backgroundTime: Hold = { name in
        let time = await BackgroundTime.begin(name)
        return { await time.end() }
    }

    init(hold: @escaping Hold = NousRenewals.backgroundTime) { self.hold = hold }

    /// Acquires a background-time hold using this coordinator's hook (so tests stay off `UIApplication.shared`).
    func beginHold(_ name: String) async -> @Sendable () async -> Void { await hold(name) }

    /// True when the gateway returned the exact same pair without extending `expiresAt` (Hermes's refresh replay cache
    /// answering a non-rotating refresh token while the cached entry is still warm).
    nonisolated static func isUnchanged(sent: NousTokens, renewed: NousTokens) -> Bool {
        renewed.samePair(sent) && renewed.expiresAt <= sent.expiresAt
    }

    /// The newest pair this run has seen for `tokens`, walking the entire rotation/renewal chain with a cycle guard.
    /// Never cap by a small hop count: a long-lived app session easily exceeds 16 renewals in a few hours, and stopping
    /// early returns an already-spent rotating refresh token whose replay triggers reuse detection and signs the account
    /// out. For non-rotating OIDC refresh tokens, walks by `(userId, accessToken, refreshToken)` so stale snapshots
    /// advance without ever walking backwards over a newer pair saved by another process.
    func latest(_ tokens: NousTokens) -> NousTokens {
        var current = tokens
        var seen: Set<PairKey> = [PairKey(current)]
        while let next = superseded[PairKey(current)]
                  ?? (!current.refreshToken.isEmpty ? spentRefreshTokens[current.refreshToken] : nil) {
            guard seen.insert(PairKey(next)).inserted else { break }
            current = next
        }
        return current
    }

    /// Whether this refresh token was already rotated away to a different refresh token in this run.
    /// Always false for a non-rotating refresh token that stayed unchanged on refresh.
    func isSpent(_ tokens: NousTokens) -> Bool {
        !tokens.refreshToken.isEmpty && spentRefreshTokens[tokens.refreshToken] != nil
    }

    /// Renews `tokens` for `key`. Concurrent callers sharing the same `(key, userId, refreshToken)` share one flight;
    /// a caller holding a superseded pair gets the live one without a request; a fresh sign-in with a different refresh
    /// token never joins an older session's in-flight renewal. `keep` persists the renewed pair (Keychain
    /// compare-and-swap) the moment it lands; false means Keychain refused and the write is retried later.
    func renew(_ key: String, _ tokens: NousTokens,
               post: @escaping @Sendable (NousTokens) async -> Outcome,
               keep: @escaping @Sendable (_ sent: NousTokens, _ renewed: NousTokens) -> Bool) async -> Outcome {
        var tokens = tokens
        let live = latest(tokens)
        if !live.samePair(tokens) {
            // [phone-logs] The successor is handed over only while it is still good. A saved gateway's news check holds
            // the pair it read at launch: this run had rotated it 15+ minutes before, so the successor was itself
            // expired, and every news check after a break sent it, got a 401, and renewed again (53 in 3 days). A
            // successor that is due is renewed here instead: its refresh token is unspent, so that is no replay.
            guard live.needsRenewal() else { return .tokens(live) }
            tokens = live
        }
        let flightKey = FlightKey(accountKey: key, userId: tokens.userId, refreshToken: tokens.refreshToken)
        if let flight = flights[flightKey] { return await flight.task.value }
        // Hard guard: never post a rotating refresh token this process already rotated away (even if a cycle existed).
        // Non-rotating OIDC refresh tokens are never in `spentRefreshTokens`, so they always pass through.
        guard !isSpent(tokens) else { return .tokens(live) }
        let hold = self.hold
        let priorUnsaved = unsaved[key].flatMap { $0.renewed.samePair(tokens) ? $0.sent : nil }
        let flightID = UUID()
        let task = Task<Outcome, Never> {
            let release = await hold("Hermes HQ sign-in renewal")
            var outcome = await post(tokens)
            if case .tokens(let renewed) = outcome, renewed.userId == tokens.userId {
                if Self.isUnchanged(sent: tokens, renewed: renewed) {
                    // Cached identical answer: preserve `tokens`'s original `obtainedAt` and skip Keychain/map writes.
                    outcome = .unchanged(tokens)
                } else {
                    // If an earlier renewal could not reach Keychain, Keychain still holds `priorUnsaved`, not `tokens`.
                    // Compare-and-swap against `priorUnsaved` so unlocking writes the newest pair straight over it.
                    let expectedInVault = priorUnsaved ?? tokens
                    self.landed(key, sent: tokens, expectedInVault: expectedInVault, renewed: renewed, keep: keep,
                                saved: keep(expectedInVault, renewed))
                }
            }
            self.flightDone(flightKey, id: flightID)
            await release()
            return outcome
        }
        flights[flightKey] = (flightID, task)
        return await task.value
    }

    private func landed(_ key: String, sent: NousTokens, expectedInVault: NousTokens, renewed: NousTokens,
                        keep: @escaping Keep, saved: Bool) {
        if !renewed.samePair(sent) {
            superseded.removeValue(forKey: PairKey(renewed))
            superseded[PairKey(sent)] = renewed
        }
        if !sent.refreshToken.isEmpty, renewed.refreshToken != sent.refreshToken {
            spentRefreshTokens[sent.refreshToken] = renewed
            if !renewed.refreshToken.isEmpty {
                spentRefreshTokens.removeValue(forKey: renewed.refreshToken)
            }
        }
        if saved { unsaved[key] = nil; return }
        // A rotation while the device is locked (a Mac renewing in a dark wake) can't reach Keychain. The gateway
        // honours the spent token for only 5 minutes, so a relaunch after that (an update) read the spent pair back and
        // was signed out. Write it the moment the device unlocks, not only on the next trip to the background.
        unsaved[key] = (expectedInVault, renewed, keep)
        AppLog.note("auth", "rotated Nous pair not saved (Keychain locked); retrying when unlocked")
        watchUnlock()
    }

    /// Drops a pending unsaved rotation for `key` (after explicit sign-out or account removal).
    func forgetUnsaved(_ key: String) { unsaved[key] = nil }

    /// Drops pending unsaved rotations and any stale spent/superseded entries for a freshly signed-in pair (e.g. an
    /// OIDC provider that re-issues the same static refresh token across sign-ins in the same app run).
    func forgetSignedIn(_ key: String, tokens: NousTokens?) {
        unsaved[key] = nil
        guard let tokens else { return }
        if !tokens.refreshToken.isEmpty { spentRefreshTokens.removeValue(forKey: tokens.refreshToken) }
        superseded.removeValue(forKey: PairKey(tokens))
    }

    private func flightDone(_ flightKey: FlightKey, id: UUID) {
        if flights[flightKey]?.id == id { flights[flightKey] = nil }
    }

    /// Retries Keychain writes that failed (the app going to the background, spec 01 §13.7).
    func retryUnsaved(_ keep: @Sendable (_ key: String, _ sent: NousTokens, _ renewed: NousTokens) -> Bool) {
        for (key, pair) in unsaved where keep(key, pair.sent, pair.renewed) { unsaved[key] = nil }
    }

    /// Retries them with the `keep` each rotation came with (unlock, becoming active).
    func retryUnsaved() {
        for (key, pair) in unsaved where pair.keep(pair.sent, pair.renewed) {
            unsaved[key] = nil
            AppLog.note("auth", "rotated Nous pair saved after unlock")
        }
    }

    private func watchUnlock() {
        guard !watchingUnlock else { return }
        watchingUnlock = true
        let names = [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { await self?.retryUnsaved() }
            }
        }
    }

    #if DEBUG
    /// Tests: forget everything this run learned.
    func reset() { flights.removeAll(); spentRefreshTokens.removeAll(); superseded.removeAll(); unsaved.removeAll() }
    #endif
}
