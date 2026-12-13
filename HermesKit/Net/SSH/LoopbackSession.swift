// [ssh] The session of a Hermes that has no sign-in gate: one that listens only on its own computer's loopback, which
// is what an SSH tunnel reaches. Such a Hermes asks for no account. It hands the token of its current run to whoever
// loads its page from that loopback (`window.__HERMES_SESSION_TOKEN__`, on `hermes dashboard`'s page and on `hermes
// serve`'s token-only one), takes it as `Authorization: Bearer` on every request, and as `?token=` on a socket (it
// mints no tickets). The token lasts until Hermes restarts; then the page has the next one.
//
// So the app keeps it as a bearer pair with no refresh token (`NousTokens`, provider "loopback"): requests carry it
// like any bearer, and where another session would renew or mint a ticket, this one reads the page again
// (`GatewayAuth`). Being able to reach that loopback at all, through the SSH sign-in, is the credential.

import Foundation

nonisolated enum LoopbackSession {
    /// What Hermes itself calls this identity (`/api/auth/me` answers provider "loopback", user "local").
    static let provider = "loopback"
    static let userId = "local"

    static func isLoopback(_ tokens: NousTokens?) -> Bool { tokens?.provider == provider }

    /// The bearer pair for a token read from the page: nothing to renew with, no expiry.
    static func tokens(_ token: String, now: Double = Date().timeIntervalSince1970) -> NousTokens {
        NousTokens(accessToken: token, refreshToken: "", expiresAt: 0, userId: userId, obtainedAt: now, provider: provider)
    }

    /// The token in Hermes's page (pure; tested). nil when the page carries none: a gated Hermes never prints it.
    static func token(inPage html: String) -> String? {
        guard let match = html.firstMatch(of: /__HERMES_SESSION_TOKEN__\s*=\s*"([A-Za-z0-9_\-.~+\/=]{8,512})"/) else { return nil }
        return String(match.1)
    }

    /// Reads the page at the gateway's root for its token. nil: Hermes answered without one (its gate is on).
    /// Throws when nothing answered, or what answered isn't a page at all.
    static func read(base: URL, transport: HTTPTransport, sshRoute: SSHTunnelRoute? = nil, timeout: TimeInterval = 15) async throws -> String? {
        var request = URLRequest(url: try GatewayAddress.endpoint(base: base, path: "/"), timeoutInterval: timeout)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        if let sshRoute {
            request = try sshRoute.tunnels.authorizeRequest(request, forSavedPort: sshRoute.savedLocalPort)
        }
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport.data(for: request, pool: .bulk, ceiling: 4 << 20) }
        catch { throw GatewayFailure.from(error) }
        guard response.statusCode == 200 else {
            if (300..<400).contains(response.statusCode) || response.statusCode == 401 { return nil }   // its login page
            throw GatewayFailure.from(status: response.statusCode, body: nil)
        }
        return token(inPage: String(decoding: data, as: UTF8.self))
    }

    // MARK: Sockets

    private static let marker = "hermes-loopback-token:"

    /// What `GatewayAuth.mintTicket` hands back for this kind of session: the token, marked so the socket's address
    /// carries it as `token=` (`socketItem`). A real ticket never starts like this.
    static func ticket(_ token: String) -> String { marker + token }

    /// The query item a socket's address ends with: `ticket=<ticket>`, or `token=<token>` for a loopback session.
    static func socketItem(_ ticket: String) -> URLQueryItem {
        ticket.hasPrefix(marker) ? URLQueryItem(name: "token", value: String(ticket.dropFirst(marker.count)))
            : URLQueryItem(name: "ticket", value: ticket)
    }
}
