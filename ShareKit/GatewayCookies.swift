// Collects every live session cookie from an account's private jar that applies to a gateway's base URL or its routes
// (`/api/...`, `/auth/...`).
//
// `HTTPCookieStorage.cookies(for: base)` only returns cookies whose `Path` matches `base.path` itself. Since
// `GatewayAddress.validated` strips trailing slashes (`https://example.com/hermes`), a reverse proxy or gateway that
// scopes cookies to `Path=/hermes/`, `Path=/api`, or `Path=/auth` works during sign-in (`/hermes/api/auth/me` matches
// `/hermes/`) yet returns `[]` from `cookies(for: base)`, saving an empty cookie list to Keychain and signing the user
// out on every app restart.

import Foundation

nonisolated enum GatewayCookies {
    /// Every non-expired cookie in `storage` that belongs to `base`'s host/scheme and applies to `base` or routes
    /// beneath it (e.g. `Path=/`, `Path=/hermes`, `Path=/hermes/`, `Path=/api`, `Path=/auth`).
    static func matching(in storage: HTTPCookieStorage?, for base: URL, now: Date = Date()) -> [HTTPCookie] {
        guard let storage else { return [] }
        var seen: Set<String> = []
        var result: [HTTPCookie] = []
        func appendIfNew(_ cookie: HTTPCookie) {
            let key = "\(cookie.name)\u{0}\(cookie.domain.lowercased())\u{0}\(cookie.path)"
            if seen.insert(key).inserted { result.append(cookie) }
        }
        // Keep everything Foundation already matches for `base`, then add subpath/trailing-slash cookies from the
        // account's private jar that also apply to `base`'s routes.
        for cookie in storage.cookies(for: base) ?? [] where !isExpired(cookie, now: now) {
            appendIfNew(cookie)
        }
        for cookie in storage.cookies ?? [] where applies(cookie, to: base, now: now) {
            appendIfNew(cookie)
        }
        return result
    }

    /// True when `cookie` is non-expired, permitted for `base`'s scheme/host (RFC 6265 §5.1.3), and scoped to `base`,
    /// an ancestor path of `base`, or a subpath beneath `base` (including a trailing-slash proxy prefix).
    static func applies(_ cookie: HTTPCookie, to base: URL, now: Date = Date()) -> Bool {
        guard !isExpired(cookie, now: now) else { return false }
        let scheme = base.scheme?.lowercased() ?? ""
        if cookie.isSecure, scheme != "https" { return false }
        guard let rawHost = base.host(percentEncoded: false)?.lowercased(), !rawHost.isEmpty else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !domain.isEmpty else { return false }
        if domain.hasPrefix(".") {
            let suffix = String(domain.dropFirst())
            guard !suffix.isEmpty, host == suffix || host.hasSuffix("." + suffix) else { return false }
        } else {
            guard host == domain else { return false }
        }
        return pathApplies(cookiePath: cookie.path, basePath: base.path(percentEncoded: false))
    }

    static func pathApplies(cookiePath: String, basePath: String) -> Bool {
        let cp = normalizedPath(cookiePath)
        let bp = normalizedPath(basePath)
        if cp == "/" || bp == "/" || cp == bp { return true }
        return bp.hasPrefix(cp + "/") || cp.hasPrefix(bp + "/")
    }

    private static func normalizedPath(_ raw: String) -> String {
        var path = raw.isEmpty ? "/" : raw
        if !path.hasPrefix("/") { path = "/" + path }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func isExpired(_ cookie: HTTPCookie, now: Date) -> Bool {
        if let expires = cookie.expiresDate, expires <= now { return true }
        return false
    }
}
