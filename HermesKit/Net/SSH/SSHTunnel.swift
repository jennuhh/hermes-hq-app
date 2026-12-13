// [ssh] A gateway reached through an SSH tunnel (owner 2026-12-09: "an ssh only option" beside the Tailscale ones). The
// computer running Hermes needs nothing but SSH: Hermes keeps listening on its own loopback (127.0.0.1:9119, what
// `hermes serve` and `hermes dashboard` do with no settings), and the app opens an SSH connection to that computer and
// forwards a port on this device's loopback to it (`ssh -L`, done in-process: SSHLink.swift). The gateway's saved
// address is that local port, so every request, socket and transfer of the app goes through the tunnel unchanged.
//
// This file is the saved record and the pure parts: what was typed, this device's key as an `authorized_keys` line, a
// host key's fingerprint. Nothing here touches the network.

import CryptoKit
import Foundation
import Security

/// The tunnel saved with a gateway (`StoredAccount.ssh`), in the sign-in's Keychain item with the rest of the account.
nonisolated struct SSHTunnel: Codable, Sendable, Hashable {
    /// The computer running Hermes, as typed: a name or an address SSH can reach.
    var host: String
    var port: Int
    var user: String
    /// Where Hermes listens on that computer's own loopback.
    var remotePort: Int
    /// The port on this device's loopback that leads there. Part of the gateway's saved address, so it never changes.
    var localPort: Int
    /// This device's Ed25519 private key (raw, 32 bytes). Its public half is the line added to `authorized_keys`.
    var privateKey: Data
    /// That computer's host key as first trusted (`ssh-ed25519 AAAA…`). A different one later is refused.
    var hostKey: String

    static let defaultPort = 22
    static let defaultRemotePort = 9119
    /// Local ports are picked from here up: below the system's own range for outgoing connections (49152…), so a
    /// saved port is not taken by one of those the next time the app starts.
    static let firstLocalPort = 19119
    static let localPortCount = 400

    /// The gateway's address as the rest of the app knows it. "127.0.0.1", never "localhost": Hermes turns away a
    /// Host it isn't bound to, and takes its loopback's own number with any port.
    var address: String { Self.address(localPort: localPort) }
    static func address(localPort: Int) -> String { "http://127.0.0.1:\(localPort)" }

    /// "me@server" (with ":2222" for another port): what Settings and the logs' owner sees. Never logged.
    var summary: String { "\(user)@\(host)" + (port == Self.defaultPort ? "" : ":\(port)") }

    /// The same connection (who, where, to which Hermes), whatever key or local port goes with it.
    func sameTarget(_ other: SSHTunnel) -> Bool {
        host.lowercased() == other.host.lowercased() && port == other.port && user == other.user && remotePort == other.remotePort
    }
}

/// [ssh] Per-launch authentication for the local loopback hop (`X-Hermes-Tunnel-Auth`).
///
/// The app injects a 32-byte random hex secret onto every HTTP and WebSocket request targeting an owned SSH tunnel.
/// `SSHLink` verifies that exact header in constant time on the initial HTTP request head of every local TCP
/// connection and strips it before forwarding bytes over SSH `direct-tcpip`. Any local connection missing or mismatching
/// the header is rejected immediately with `403 Forbidden` without touching the SSH connection.
nonisolated enum SSHTunnelAuth {
    static let headerName = "X-Hermes-Tunnel-Auth"
    private static let lowerHeaderName = "x-hermes-tunnel-auth"

    /// Generates a 32-byte cryptographically random secret encoded as 64 lowercase hex characters.
    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison of two non-empty UTF-8 tokens.
    static func matches(_ presented: String?, expected: String) -> Bool {
        guard let presented else { return false }
        let a = Array(presented.utf8), b = Array(expected.utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for index in 0..<a.count { diff |= a[index] ^ b[index] }
        return diff == 0
    }

    /// Validates an HTTP/1.x request head (bytes preceding `\r\n\r\n`), requiring exactly one `X-Hermes-Tunnel-Auth`
    /// header matching `expectedToken`, and returns the sanitized head (including the trailing `\r\n\r\n`) with that
    /// header removed. Returns `nil` for malformed heads, bare CR/LF smuggling, obs-fold lines, missing/wrong/duplicate
    /// auth headers, or non-HTTP/1.x request lines.
    /// WebKit cannot attach a custom header to subresources. A preview instead challenges for a separate, short-lived
    /// HTTP Basic credential, scoped to its exact listening origin. Never accept either credential in the other mode.
    static func authenticateAndStrip(head: Data, expectedToken: String, previewPort: Int? = nil) -> Data? {
        guard !head.isEmpty, !expectedToken.isEmpty else { return nil }
        guard !head.contains(0x00) else { return nil }
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard lines.count >= 2 else { return nil }
        // Reject bare CR or LF inside any line (request smuggling).
        for line in lines {
            if line.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) { return nil }
        }
        // Validate HTTP/1.x request line: METHOD SP TARGET SP HTTP/1.x
        let requestLine = lines[0]
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3,
              isValidMethod(parts[0]),
              !parts[1].isEmpty,
              parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0"
        else { return nil }

        var kept: [String] = []
        kept.reserveCapacity(lines.count)
        var authMatches = 0
        var authValid = false
        var isUpgrade = false
        let previewHost = previewPort.map { "127.0.0.1:\($0)" }
        let authHeader = previewHost == nil ? lowerHeaderName : "authorization"
        var sawHost = false
        if previewHost != nil, !parts[1].hasPrefix("/") || parts[0] == "CONNECT" { return nil }

        for line in lines.dropFirst() {
            // Reject empty lines and obs-fold continuations (leading SP/HTAB).
            guard let first = line.first, first != " ", first != "\t" else { return nil }
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let rawName = line[..<colon]
            guard isValidHeaderName(rawName) else { return nil }
            let value = trimOWS(line[line.index(after: colon)...])
            let lowerName = rawName.lowercased()
            if lowerName == authHeader {
                authMatches += 1
                authValid = (authMatches == 1) && matches(String(value), expected: expectedToken)
                continue
            }
            if let previewHost {
                switch lowerName {
                case "host":
                    guard !sawHost, value == previewHost else { return nil }
                    sawHost = true
                case "origin":
                    guard value == "http://" + previewHost else { return nil }
                case "sec-fetch-site":
                    guard value == "none" || value == "same-origin" else { return nil }
                case lowerHeaderName, "proxy-authorization": return nil
                default: break
                }
            }
            if lowerName == "upgrade", !value.isEmpty { isUpgrade = true }
            kept.append(line)
        }

        guard authMatches == 1, authValid, previewHost == nil || sawHost else { return nil }

        var outLines: [String] = [requestLine]
        if isUpgrade {
            outLines.append(contentsOf: kept)
        } else {
            // Close non-Upgrade HTTP/1.1 connections after one response so every subsequent request opens a fresh
            // local hop that is individually authenticated and stripped before reaching the remote server.
            for line in kept {
                if let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == "connection" { continue }
                outLines.append(line)
            }
            outLines.append("Connection: close")
        }
        return Data((outLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private static func isValidMethod(_ method: Substring) -> Bool {
        !method.isEmpty && isValidHeaderName(method)
    }

    private static func isValidHeaderName(_ name: Substring) -> Bool {
        guard !name.isEmpty else { return false }
        for byte in name.utf8 {
            let isAlphaNum = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
            let isTokenPunct: Bool = switch byte {
            case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E: true
            default: false
            }
            if !isAlphaNum && !isTokenPunct { return false }
        }
        return true
    }

    private static func trimOWS(_ value: Substring) -> Substring {
        var start = value.startIndex
        var end = value.endIndex
        while start < end, value[start] == " " || value[start] == "\t" { start = value.index(after: start) }
        while end > start {
            let prev = value.index(before: end)
            if value[prev] == " " || value[prev] == "\t" { end = prev } else { break }
        }
        return value[start..<end]
    }
}

/// Identifies a saved SSH tunnel slot and the `SSHTunnels` owner managing its live ephemeral listener.
nonisolated struct SSHTunnelRoute: Sendable {
    let tunnels: SSHTunnels
    let savedLocalPort: Int
}

/// What the SSH screen's fields hold, checked and tidied (pure; tested).
nonisolated struct SSHTarget: Sendable, Hashable {
    var host: String
    var port: Int
    var user: String
    var remotePort: Int

    enum Problem: Error, Sendable, Equatable { case host, user, port, remotePort }

    /// - Parameters:
    ///   - host: a name or address. "me@server", "ssh me@server", "ssh://me@server:2222" and "server:2222" are taken
    ///     apart, so pasting what one types into a terminal works.
    ///   - user: the user name field; a user typed in front of the host wins only when this is blank.
    ///   - port / remotePort: blank means the default (22, 9119).
    static func parse(host rawHost: String, user rawUser: String, port rawPort: String = "", remotePort rawRemote: String = "") throws(Problem) -> SSHTarget {
        var text = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("ssh://") { text = String(text.dropFirst(6)) }
        else if text.lowercased().hasPrefix("ssh ") { text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        while text.hasSuffix("/") { text.removeLast() }
        var user = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
        if let at = text.lastIndex(of: "@") {
            let typed = String(text[..<at])
            if user.isEmpty { user = typed }
            text = String(text[text.index(after: at)...])
        }
        var port: Int?
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            // [IPv6]:port
            let rest = text[text.index(after: close)...]
            if rest.hasPrefix(":") { port = Int(rest.dropFirst()) ; if port == nil { throw .port } }
            text = String(text[text.index(after: text.startIndex)..<close])
        } else if text.filter({ $0 == ":" }).count == 1, let colon = text.firstIndex(of: ":") {
            guard let typed = Int(text[text.index(after: colon)...]) else { throw .port }
            port = typed
            text = String(text[..<colon])
        }
        let typedPort = rawPort.trimmingCharacters(in: .whitespaces)
        if !typedPort.isEmpty {
            guard let value = Int(typedPort) else { throw .port }
            port = value
        }
        let typedRemote = rawRemote.trimmingCharacters(in: .whitespaces)
        var remote = SSHTunnel.defaultRemotePort
        if !typedRemote.isEmpty {
            guard let value = Int(typedRemote) else { throw .remotePort }
            remote = value
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:%"))
        guard !text.isEmpty, text.count <= 253, text.unicodeScalars.allSatisfy(allowed.contains) else { throw .host }
        // A user name goes into nothing but the SSH sign-in itself; still, no spaces or control characters.
        guard !user.isEmpty, user.count <= 64, !user.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7f }) else { throw .user }
        guard (1...65535).contains(port ?? SSHTunnel.defaultPort) else { throw .port }
        guard (1...65535).contains(remote) else { throw .remotePort }
        return SSHTarget(host: text, port: port ?? SSHTunnel.defaultPort, user: user, remotePort: remote)
    }
}

/// This device's SSH key and the words made from keys (pure; tested).
nonisolated enum SSHKey {
    static let algorithm = "ssh-ed25519"
    /// The comment at the end of the `authorized_keys` line, so the owner can tell whose key it is and remove it.
    static var comment: String { "hermes-hq-" + DeviceWord.name.lowercased() }

    static func generate() -> Data { Curve25519.Signing.PrivateKey().rawRepresentation }

    /// `ssh-ed25519 AAAA… hermes-hq-iphone`: the line for `~/.ssh/authorized_keys` on the computer running Hermes.
    /// nil for bytes that are not an Ed25519 private key.
    static func publicLine(privateKey: Data, comment: String = SSHKey.comment) -> String? {
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: privateKey) else { return nil }
        let blob = wireString(Data(algorithm.utf8)) + wireString(key.publicKey.rawRepresentation)
        return "\(algorithm) \(blob.base64EncodedString())" + (comment.isEmpty ? "" : " " + comment)
    }

    /// `SHA256:…` as `ssh-keygen -lf` prints it, for an OpenSSH public key (`type base64 [comment]`). nil when the
    /// text isn't one.
    static func fingerprint(publicKey: String) -> String? {
        let parts = publicKey.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    /// The kind of a host key in plain words ("ED25519", "ECDSA"), beside its fingerprint.
    static func kind(publicKey: String) -> String {
        let type = publicKey.split(separator: " ").first.map(String.init) ?? ""
        if type == algorithm { return "ED25519" }
        if type.hasPrefix("ecdsa-") { return "ECDSA" }
        return type.uppercased()
    }

    /// The shell line that adds this device's key on the computer running Hermes (the one-time password sign-in runs
    /// it; never twice the same line). The key line is base64, spaces and the comment's letters only, so single quotes
    /// hold it.
    static func installCommand(publicLine: String) -> String? {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " +/=-_."))
        guard publicLine.unicodeScalars.allSatisfy(safe.contains) else { return nil }
        return "umask 077; mkdir -p ~/.ssh && { grep -qxF '\(publicLine)' ~/.ssh/authorized_keys 2>/dev/null"
            + " || printf '%s\\n' '\(publicLine)' >> ~/.ssh/authorized_keys; }"
    }

    private static func wireString(_ bytes: Data) -> Data {
        var length = UInt32(bytes.count).bigEndian
        return Data(bytes: &length, count: 4) + bytes
    }
}

/// Why the tunnel is not up. `GatewayFailure` carries the words (`GatewayFailure.ssh`).
nonisolated enum SSHFailure: Error, Sendable, Hashable {
    /// Nothing answered at that name and port (wrong name, the computer is off, SSH is not on, no network path).
    case unreachable
    case timeout
    /// The computer answered with another host key than the one trusted when this gateway was added.
    case hostKeyChanged
    /// It took neither this device's key nor (when one was typed) the password. `passwordAllowed`: it offers
    /// password sign-in at all.
    case keyRefused(passwordAllowed: Bool)
    case passwordRefused
    /// Signed in, but the tunnel to Hermes's port was turned down: Hermes is not running there (or not on that port),
    /// or that SSH server does not allow forwarding.
    case nothingListening
    /// The saved local port is in use by something else on this device.
    case portBusy
    /// The key was not added (the one-time password sign-in's command failed).
    case keyNotInstalled
    /// Anything else: no common algorithms, a broken handshake. The detail is for the log, never an address.
    case failed(String)
}
