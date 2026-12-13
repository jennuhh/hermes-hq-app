// [ssh] Every tunnel of this app, by its local port: one `SSHLink` per saved SSH gateway, listening from the moment
// the saved accounts are read (launch, a sign-in, a switch), so the gateway's address answers before anything asks.
// The SSH connection behind a listener is made on first use (SSHLink.swift).
//
// Also here: this device's one SSH key (its own Keychain item, so the key shown on the SSH screen is the key a later
// sign-in uses), and the first sign-in's steps as one call.

import Foundation
import NIOCore
import Security
import UIKit

nonisolated final class SSHTunnels: @unchecked Sendable {
    static let shared = SSHTunnels()

    private let lock = NSLock()
    /// Active tunnel links keyed by each saved tunnel's stable logical `localPort` identifier.
    /// Every link binds an OS-chosen ephemeral loopback port (`port: 0`) on each launch/rebind and requires `authToken`.
    private var links: [Int: SSHLink] = [:]
    /// Ports of a sign-in in progress: not yet saved, so the saved list must not end them.
    private var pending: Set<Int> = []
    private var observer: (any NSObjectProtocol)?
    /// Per-launch random secret required on `X-Hermes-Tunnel-Auth` for every local loopback request to this owner.
    let authToken: String

    init(observesForeground: Bool = true, authToken: String = SSHTunnelAuth.makeToken()) {
        self.authToken = authToken
        guard observesForeground else { return }
        // Back from the background: iOS may have closed the listener's socket, and the SSH connection is likely dead
        // without knowing it. Listen again and let the next request dial afresh.
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.returned()
        }
    }

    // MARK: The saved list

    /// The saved accounts' tunnels, as just read from the Keychain: new ones start listening (before this returns:
    /// the first request may follow at once), changed ones are replaced, and ones no longer saved end.
    func sync(_ tunnels: [SSHTunnel]) {
        var start: [SSHLink] = [], stop: [SSHLink] = []
        lock.withLock {
            let wanted = Dictionary(tunnels.map { ($0.localPort, $0) }, uniquingKeysWith: { first, _ in first })
            for (port, link) in links where wanted[port] == nil && !pending.contains(port) {
                stop.append(link)
                links[port] = nil
            }
            for (port, tunnel) in wanted where !pending.contains(port) {
                if let link = links[port], link.tunnel == tunnel {
                    if link.boundPort == nil { start.append(link) }
                    continue
                }
                if let old = links[port] { stop.append(old) }
                let link = SSHLink(tunnel: tunnel, bindPort: 0, authToken: authToken)
                links[port] = link
                start.append(link)
            }
        }
        // Old ones first: a replaced tunnel must end cleanly before its successor starts.
        for link in stop { try? link.stop().wait() }
        for link in start {
            do { try link.listen().wait() }
            catch { AppLog.note("ssh", "tunnel could not listen on an ephemeral loopback port; requests will fail closed") }
        }
        if !start.isEmpty || !stop.isEmpty { AppLog.note("ssh", "tunnels: \(start.count) started, \(stop.count) ended") }
    }

    /// Back from the background (also what a test calls for "the connection went away").
    func returned() {
        let all = lock.withLock { Array(links.values) }
        for link in all {
            link.drop()
            link.listen().whenFailure { _ in AppLog.note("ssh", "tunnel could not listen again after the return; requests will fail closed") }
        }
    }

    /// Live listener ownership lookup for a saved SSH tunnel's logical `localPort`.
    /// Returns `(boundPort, authToken)` ONLY while this process actively owns a bound listener for that tunnel.
    func liveEndpoint(forSavedPort savedLocalPort: Int) -> (port: Int, token: String)? {
        lock.withLock {
            guard let link = links[savedLocalPort], let port = link.boundPort else { return nil }
            return (port, link.authToken)
        }
    }

    /// True only when this process currently owns an active bound loopback listener for `savedLocalPort`.
    func isOwned(savedLocalPort: Int) -> Bool { liveEndpoint(forSavedPort: savedLocalPort) != nil }

    /// The live OS-assigned ephemeral loopback port currently bound for `savedLocalPort`, or `nil` if not listening.
    func boundPort(forSavedPort savedLocalPort: Int) -> Int? { liveEndpoint(forSavedPort: savedLocalPort)?.port }

    /// All live OS-assigned ephemeral loopback ports currently bound by this manager.
    var activeBoundPorts: Set<Int> {
        lock.withLock { Set(links.values.compactMap(\.boundPort)) }
    }

    /// Limit a development preview to this saved gateway's established SSH transport. Never transfer an
    /// in-flight request to a new account if the same logical port is reassigned while binding.
    func openPreview(_ target: SSHPreviewTarget, forSavedPort savedPort: Int, idleSeconds: Int) async throws -> SSHPreviewForward {
        func owner() -> SSHLink? { lock.withLock { pending.contains(savedPort) ? nil : links[savedPort] } }
        guard let link = owner() else { throw SSHFailure.unreachable }
        let forward = try await link.openPreview(target, idleSeconds: idleSeconds)
        guard owner() === link, !Task.isCancelled else {
            forward.close()
            throw SSHFailure.unreachable
        }
        return forward
    }

    /// Verifies this process actively owns the tunnel for `savedLocalPort`, rewrites the loopback request URL onto the
    /// live OS-chosen ephemeral port, and attaches the per-launch `X-Hermes-Tunnel-Auth` secret header.
    /// Fails closed with `.ssh(.portBusy)` whenever the listener is missing, unbound, or the URL targets anything else.
    func authorizeRequest(_ request: URLRequest, forSavedPort savedLocalPort: Int) throws(GatewayFailure) -> URLRequest {
        guard let endpoint = liveEndpoint(forSavedPort: savedLocalPort) else {
            throw .ssh(.portBusy)
        }
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "ws",
              url.host?.lowercased() == "127.0.0.1",
              url.user == nil, url.password == nil,
              url.port == savedLocalPort || url.port == endpoint.port
        else {
            throw .ssh(.portBusy)
        }
        var updated = request
        if url.port != endpoint.port {
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw .invalidURL
            }
            parts.port = endpoint.port
            guard let rewritten = parts.url else { throw .invalidURL }
            updated.url = rewritten
        }
        updated.setValue(endpoint.token, forHTTPHeaderField: SSHTunnelAuth.headerName)
        return updated
    }

    /// Allocates an unused logical port identifier for a newly saved SSH tunnel (avoiding `taken` and any live slots).
    /// Listeners always bind an OS-chosen ephemeral port (`port: 0`) at runtime; this value only anchors the stable
    /// saved account identity across launches.
    func freeLocalPort(avoiding taken: Set<Int>) -> Int? {
        let busy = lock.withLock { Set(links.keys).union(pending).union(links.values.compactMap(\.boundPort)) }.union(taken)
        let candidates = Array(SSHTunnel.firstLocalPort..<(SSHTunnel.firstLocalPort + SSHTunnel.localPortCount))
        for port in candidates.shuffled() where !busy.contains(port) {
            return port
        }
        return nil
    }

    static func canBind(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        // As the listener binds it: a port whose last connections are still winding down is free, one something
        // listens on is not.
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    // MARK: Signing in

    /// The host key the computer shows (`type base64`), before anything else is sent to it.
    func hostKey(host: String, port: Int) async throws(SSHFailure) -> String {
        do { return try await SSHLink.hostKey(host: host, port: port).get() }
        catch { throw error as? SSHFailure ?? .unreachable }
    }

    /// A sign-in's tunnel, brought all the way up: listening here, signed in there (with this device's key, or once
    /// with `password`, which then adds the key so the next connection needs none), and Hermes's port answering.
    /// The tunnel stays up and unsaved until `settle` says how the sign-in ended.
    func open(_ tunnel: SSHTunnel, password: String?) async throws(SSHFailure) {
        let (link, old): (SSHLink, SSHLink?) = lock.withLock {
            pending.insert(tunnel.localPort)
            let old = links[tunnel.localPort]
            if let old, old.tunnel == tunnel { return (old, nil) }
            let link = SSHLink(tunnel: tunnel, bindPort: 0, authToken: authToken)
            links[tunnel.localPort] = link
            return (link, old)
        }
        do {
            if let old { try await old.stop().get() }
            try await link.listen().get()
            if try await link.connect(password: password).get() {
                guard let line = SSHKey.publicLine(privateKey: tunnel.privateKey), let command = SSHKey.installCommand(publicLine: line),
                      try await link.run(command).get() == 0 else { throw SSHFailure.keyNotInstalled }
                AppLog.note("ssh", "signed in with the password once and added this device's key")
            }
            try await link.checkRemote().get()
        } catch {
            throw error as? SSHFailure ?? .unreachable
        }
    }

    /// The sign-in that opened `tunnel` ended. `saved`: its account is in the Keychain now (the next `sync` keeps the
    /// tunnel); otherwise the tunnel ends, unless a saved account already used it.
    func settle(_ tunnel: SSHTunnel, saved: Bool, keep: Bool = false) {
        let link: SSHLink? = lock.withLock {
            pending.remove(tunnel.localPort)
            if saved || keep { return nil }
            return links.removeValue(forKey: tunnel.localPort)
        }
        _ = link?.stop()
    }

    /// Tests: ends everything.
    func stopAll() {
        let all = lock.withLock { () -> [SSHLink] in
            defer { links = [:]; pending = [] }
            return Array(links.values)
        }
        for link in all { try? link.stop().wait() }
    }

    var localPorts: Set<Int> { lock.withLock { Set(links.keys) } }
}

/// This device's SSH key: made the first time the SSH screen shows it, kept in its own Keychain item, and used by
/// every SSH gateway added afterwards (each saved gateway also carries the key it signed in with).
nonisolated struct SSHIdentity: Sendable {
    let service: String
    static let app = SSHIdentity(service: AppIdentity.current.keychainService)
    static let account = "ssh-key"
    private static let keyLock = NSLock()

    private var query: [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: Self.account, kSecAttrSynchronizable as String: false]
        KeychainGroups.apply(.app, to: &q)
        return q
    }

    /// The saved key, or a new one saved now. nil only when the Keychain can't be read or written (the phone is
    /// locked before its first unlock).
    func key() -> Data? {
        Self.keyLock.lock()
        defer { Self.keyLock.unlock() }
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, SSHKey.publicLine(privateKey: data) != nil { return data }
        guard status == errSecItemNotFound || status == errSecSuccess else { return nil }
        let made = SSHKey.generate()
        SecItemDelete(query as CFDictionary)
        let add = query.merging([kSecValueData as String: made,
                                 kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, new in new }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? made : nil
    }

    func remove() {
        Self.keyLock.lock()
        defer { Self.keyLock.unlock() }
        SecItemDelete(query as CFDictionary)
    }
}
