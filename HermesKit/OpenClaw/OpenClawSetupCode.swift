// Parser for OpenClaw mobile pairing setup codes, QR images, deep links, and copied `/pair qr` messages.
// Matches OpenClawKit's `GatewayConnectDeepLink.fromSetupInput` and `openclaw qr` payload shapes.

import CoreImage
import Foundation

nonisolated struct OpenClawSetupLink: Sendable, Equatable {
    var host: String
    var port: Int
    var tls: Bool
    var bootstrapToken: String?
    var token: String?
    var password: String?
    /// Reverse proxies can expose several gateways on one host. Keep the original path and its escaping.
    var percentEncodedPath = ""
    var expiresAtMs: Int64?
    var limitedAccess = false

    /// WebSocket URL for connecting (`wss://` or `ws://`).
    var websocketURL: URL? {
        guard OpenClawSetupCode.isValidHost(host),
              OpenClawSetupCode.isValidPort(port),
              tls || OpenClawSetupCode.allowsCleartextHost(host) else {
            return nil
        }
        let scheme = tls ? "wss" : "ws"
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard percentEncodedPath.isEmpty || percentEncodedPath.hasPrefix("/"),
              let url = URL(string: "\(scheme)://\(formattedHost):\(port)\(percentEncodedPath)"),
              url.query == nil, url.fragment == nil, url.path(percentEncoded: true) == percentEncodedPath else { return nil }
        return url
    }

    /// The WebSocket address shown in the form, without credentials.
    var addressString: String {
        let scheme = tls ? "wss" : "ws"
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let isDefaultPort = (tls && port == 443) || (!tls && port == 80)
        let authority = isDefaultPort ? formattedHost : "\(formattedHost):\(port)"
        return "\(scheme)://\(authority)\(percentEncodedPath)"
    }
}

nonisolated enum OpenClawSetupCodeError: Error, Sendable, Equatable {
    case empty
    case unreadableImage
    case noQRCodeFound
    case insecureWebSocketURL
    case expired
    case notOpenClawSetupCode

    var userMessage: String {
        switch self {
        case .empty:
            "Paste a setup code from /pair qr or openclaw qr to continue."
        case .unreadableImage:
            "Couldn’t read the selected image."
        case .noQRCodeFound:
            "No QR code found in that image."
        case .insecureWebSocketURL:
            "This setup code uses an unencrypted ws:// address on a public host. Use wss://, a local network address, or generate a fresh code with /pair qr."
        case .expired:
            "This setup code expired. Get a new code with /pair qr or openclaw qr."
        case .notOpenClawSetupCode:
            "That isn’t an OpenClaw setup code. Run /pair qr in your OpenClaw chat or openclaw qr in your terminal."
        }
    }
}

nonisolated enum OpenClawSetupCode {
    private struct SetupPayload: Decodable {
        let url: String?
        let host: String?
        let port: Int?
        let tls: Bool?
        let bootstrapToken: String?
        let token: String?
        let password: String?
        let expiresAtMs: Int64?
        let setupCode: String?
        let access: String?
    }

    /// Parse any OpenClaw setup input:
    /// - base64url-encoded setup JSON, `oc-pair://` links or the `openclaw qr --json` envelope
    /// - raw setup JSON (`{url|host, port?, tls?, bootstrapToken?, token?, password?}`)
    /// - copied chat or terminal text containing a `Setup code:` line or base64url token
    /// - `openclaw://gateway?host=...&port=...&tls=...&token=...&password=...`
    /// - raw `wss://`, `ws://`, `https://`, or `http://` URL
    static func parse(_ input: String) -> Result<OpenClawSetupLink, OpenClawSetupCodeError> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }

        if let result = structuredResult(trimmed) { return result }
        if let link = parseGatewayURL(trimmed, bootstrapToken: nil, token: nil, password: nil) {
            return .success(link)
        }
        if looksInsecure(trimmed) {
            return .failure(.insecureWebSocketURL)
        }
        return .failure(.notOpenClawSetupCode)
    }

    /// Strict parser that matches ONLY structured OpenClaw setup payloads (base64url JSON, raw JSON, copied
    /// message with embedded setup code, or `openclaw://gateway?...`) — never plain `https://` URLs.
    /// Useful for auto-detecting a pasted OpenClaw setup code even while the Hermes tab is selected.
    static func parseStructured(_ input: String) -> OpenClawSetupLink? {
        try? structuredResult(input)?.get()
    }

    /// Distinguish an expired pairing message from a plain address, even when the message includes both.
    static func structuredResult(_ input: String) -> Result<OpenClawSetupLink, OpenClawSetupCodeError>? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let link = parseSetupCodeOnly(trimmed) ?? parseDeepLink(trimmed) else { return nil }
        if let expiry = link.expiresAtMs, Double(expiry) <= Date().timeIntervalSince1970 * 1_000 {
            return .failure(.expired)
        }
        return .success(link)
    }

    /// Decode an OpenClaw QR setup code from raw image data (Photos picker or screenshot file).
    static func decodeImage(_ imageData: Data) -> Result<OpenClawSetupLink, OpenClawSetupCodeError> {
        guard let ciImage = CIImage(data: imageData) else { return .failure(.unreadableImage) }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) ?? []
        let payloads = features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        guard !payloads.isEmpty else { return .failure(.noQRCodeFound) }

        var rejection: OpenClawSetupCodeError = .notOpenClawSetupCode
        for payload in payloads {
            switch parse(payload) {
            case .success(let link): return .success(link)
            case .failure(.insecureWebSocketURL): rejection = .insecureWebSocketURL
            case .failure(.expired): rejection = .expired
            case .failure: continue
            }
        }
        return .failure(rejection)
    }

    // MARK: - Internals

    private static func parseSetupCodeOnly(_ trimmed: String) -> OpenClawSetupLink? {
        if let link = decodeSetupPayload(from: Data(trimmed.utf8)) {
            return link
        }
        if let data = decodeBase64URL(trimmed), let link = decodeSetupPayload(from: data) {
            return link
        }
        for candidate in setupCodeCandidates(in: trimmed) where candidate != trimmed {
            if let data = decodeBase64URL(candidate), let link = decodeSetupPayload(from: data) {
                return link
            }
        }
        return nil
    }

    private static func parseDeepLink(_ trimmed: String) -> OpenClawSetupLink? {
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "openclaw",
              url.host?.lowercased() == "gateway",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            if let value = item.value { query[item.name] = value }
        }
        guard let host = clean(query["host"]), isValidHost(host) else {
            return nil
        }
        let port: Int
        if let rawPort = clean(query["port"]) {
            guard let parsedPort = Int(rawPort), isValidPort(parsedPort) else { return nil }
            port = parsedPort
        } else {
            port = 18789
        }
        let tlsRaw = query["tls"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tls = tlsRaw == "1" || tlsRaw == "true" || tlsRaw == "yes"
        return validatedLink(
            host: host,
            port: port,
            tls: tls,
            bootstrapToken: clean(query["bootstrapToken"]),
            token: clean(query["token"]),
            password: clean(query["password"])
        )
    }

    private static func decodeSetupPayload(from data: Data) -> OpenClawSetupLink? {
        guard var payload = try? JSONDecoder().decode(SetupPayload.self, from: data) else { return nil }
        let envelopeAccess = payload.access
        if let code = clean(payload.setupCode) {
            // Only the encoded payload owns the address and credential, never the envelope's display fields.
            guard let decoded = decodeBase64URL(code),
                  let nested = try? JSONDecoder().decode(SetupPayload.self, from: decoded),
                  nested.setupCode == nil else { return nil }
            payload = nested
        }
        guard var link = link(from: payload) else { return nil }
        link.expiresAtMs = payload.expiresAtMs
        link.limitedAccess = envelopeAccess == "limited" || payload.access == "limited"
        return link
    }

    private static func link(from payload: SetupPayload) -> OpenClawSetupLink? {
        if let urlString = clean(payload.url) {
            return parseGatewayURL(
                urlString,
                bootstrapToken: clean(payload.bootstrapToken),
                token: clean(payload.token),
                password: clean(payload.password)
            )
        }
        guard let host = clean(payload.host), isValidHost(host) else { return nil }
        let tls = payload.tls ?? true
        let port = payload.port ?? (tls ? 443 : 18789)
        guard isValidPort(port) else { return nil }
        return validatedLink(
            host: host,
            port: port,
            tls: tls,
            bootstrapToken: clean(payload.bootstrapToken),
            token: clean(payload.token),
            password: clean(payload.password)
        )
    }

    private static func parseGatewayURL(_ urlString: String, bootstrapToken: String?, token: String?, password: String?) -> OpenClawSetupLink? {
        guard let parsed = URLComponents(string: urlString),
              let hostname = parsed.host, !hostname.isEmpty,
              parsed.user == nil, parsed.password == nil,
              parsed.query == nil, parsed.fragment == nil,
              isValidHost(hostname) else { return nil }
        let scheme = (parsed.scheme ?? "").lowercased()
        guard scheme == "ws" || scheme == "wss" || scheme == "http" || scheme == "https" else { return nil }
        let tls = scheme == "wss" || scheme == "https"
        let port = parsed.port ?? (tls ? 443 : 18789)
        guard isValidPort(port) else { return nil }
        guard let base = try? GatewayAddress.validated(GatewayAddress.normalizeOpenClawTyped(urlString)) else {
            return nil
        }
        return validatedLink(
            host: hostname,
            port: port,
            tls: tls,
            bootstrapToken: bootstrapToken,
            token: token,
            password: password,
            percentEncodedPath: base.path(percentEncoded: true)
        )
    }

    private static func validatedLink(host: String, port: Int, tls: Bool, bootstrapToken: String?,
                                      token: String?, password: String?, percentEncodedPath: String = "") -> OpenClawSetupLink? {
        guard isValidHost(host), isValidPort(port) else { return nil }
        if !tls && !allowsCleartextHost(host) { return nil }
        let link = OpenClawSetupLink(
            host: host,
            port: port,
            tls: tls,
            bootstrapToken: bootstrapToken,
            token: token,
            password: password,
            percentEncodedPath: percentEncodedPath
        )
        guard let wsURL = link.websocketURL,
              let validated = try? GatewayAddress.validated(GatewayAddress.normalizeOpenClawTyped(wsURL.absoluteString)) else {
            return nil
        }
        let expectedHost = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let actualHost = validated.host(percentEncoded: false)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard actualHost == expectedHost, validated.port == port else { return nil }
        return link
    }

    static func isValidPort(_ port: Int) -> Bool {
        (1...65535).contains(port)
    }

    static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let forbidden: Set<Unicode.Scalar> = ["@", "/", "\\", "?", "#"]
        for scalar in host.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F
                || forbidden.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar) {
                return false
            }
        }
        if host.contains("[") || host.contains("]") {
            guard host.hasPrefix("["), host.hasSuffix("]"), host.count > 2 else { return false }
            let inner = host.dropFirst().dropLast()
            guard inner.contains(":"), !inner.contains("["), !inner.contains("]") else { return false }
        }
        return true
    }

    private static func looksInsecure(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        if lower.hasPrefix("ws://") || lower.hasPrefix("http://") { return true }
        if lower.hasPrefix("openclaw://gateway"), lower.contains("tls=0") || lower.contains("tls=false") { return true }
        if jsonTextLooksInsecure(raw) { return true }
        if let data = decodeBase64URL(raw), let decoded = String(data: data, encoding: .utf8), jsonTextLooksInsecure(decoded) {
            return true
        }
        for candidate in setupCodeCandidates(in: raw) where candidate != raw {
            if let data = decodeBase64URL(candidate), let decoded = String(data: data, encoding: .utf8), jsonTextLooksInsecure(decoded) {
                return true
            }
        }
        return false
    }

    private static func jsonTextLooksInsecure(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        if let url = object["url"] as? String {
            let low = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if low.hasPrefix("ws://") || low.hasPrefix("http://") { return true }
        }
        if let tls = object["tls"] as? Bool, !tls { return true }
        return false
    }

    /// Delegates to `GatewayAddress.cleartextAllowed(host:)` as the single source of truth for cleartext hosts.
    static func allowsCleartextHost(_ host: String) -> Bool {
        GatewayAddress.cleartextAllowed(host: host)
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func rawSetupCode(_ text: String) -> String {
        let prefix = "oc-pair://"
        return text.prefix(prefix.count).lowercased() == prefix ? String(text.dropFirst(prefix.count)) : text
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var base64 = rawSetupCode(input)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64.append(contentsOf: String(repeating: "=", count: 4 - remainder)) }
        return Data(base64Encoded: base64)
    }

    private static func setupCodeCandidates(in input: String) -> [String] {
        let punctuation = CharacterSet(charactersIn: "`'\"“”‘’()[]{}<>.,;:")
        return input
            .components(separatedBy: .whitespacesAndNewlines)
            .map { rawSetupCode($0.trimmingCharacters(in: .whitespacesAndNewlines.union(punctuation))) }
            .filter { candidate in
                guard candidate.count >= 20 else { return false }
                return candidate.allSatisfy { ch in
                    ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "="
                }
            }
    }
}
