// One development server, reached through a gateway's existing SSH transport. No listener or credential
// survives the tab, an idle timeout or the authenticated SSH channel that owns it.
import Foundation
import NIOCore
import NIOPosix
import Synchronization

/// There is no general-purpose forwarding API here. SSH may only dial the remote machine's own loopback.
/// HTTPS cannot be re-hosted under another origin without changing trust, so never downgrade it to HTTP.
nonisolated struct SSHPreviewTarget: Equatable, Sendable {
    let host: String
    let port: Int
    var sshHost: String { host == "[::1]" ? "::1" : "127.0.0.1" }

    init?(_ url: URL) {
        // URL.host may drop IPv6 brackets. URLComponents.host also accepts this form when restoring.
        guard url.scheme?.lowercased() == "http", url.user == nil, url.password == nil,
              let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host?.lowercased(),
              ["localhost", "127.0.0.1", "0.0.0.0", "[::1]"].contains(host),
              let port = url.port, (1024...65535).contains(port) else { return nil }
        self.host = host
        self.port = port
    }

    func localURL(_ url: URL, on localPort: Int) -> URL? {
        guard SSHPreviewTarget(url) == self, (1...65535).contains(localPort),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "http"
        parts.host = "127.0.0.1"
        parts.port = localPort
        return parts.url
    }

    func originalURL(_ url: URL, on localPort: Int) -> URL? {
        guard url.scheme?.lowercased() == "http", url.host == "127.0.0.1", url.port == localPort,
              url.user == nil, url.password == nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.host = host
        parts.port = port
        return parts.url
    }
}

/// WebKit repeats the challenge for resources on the same origin. The private credential never appears in
/// an address or the DOM. The gate removes it before opening an SSH direct-tcpip channel.
nonisolated final class SSHPreviewForward: @unchecked Sendable {
    let ssh: Channel
    let target: SSHPreviewTarget
    private let realm = "HQ Preview " + UUID().uuidString
    private let secret = SSHTunnelAuth.makeToken()
    private let idle: TimeAmount
    private let port = Mutex<Int?>(nil)
    var localPort: Int? { port.withLock { $0 } }

    // Only accessed on the SSH event loop, shared by the listener and both sides of the relay.
    private var listener: Channel?
    private var peers: [ObjectIdentifier: Channel] = [:]
    private var expiry: Scheduled<Void>?

    init(ssh: Channel, target: SSHPreviewTarget, idleSeconds: Int) {
        self.ssh = ssh
        self.target = target
        self.idle = .seconds(Int64(max(1, idleSeconds)))
    }

    func credential(for challenge: URLAuthenticationChallenge) -> URLCredential? {
        let space = challenge.protectionSpace
        guard challenge.previousFailureCount == 0, !space.isProxy(),
              space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic,
              space.protocol == "http", space.host == "127.0.0.1", space.port == localPort, space.realm == realm else { return nil }
        return URLCredential(user: "preview", password: secret, persistence: .none)
    }

    typealias Relay = @Sendable (Channel, SSHTunnelAuthGate, SSHPreviewForward) -> Void

    func start(relay: @escaping Relay) -> EventLoopFuture<SSHPreviewForward> {
        ssh.eventLoop.assertInEventLoop()
        let expected = "Basic " + Data("preview:\(secret)".utf8).base64EncodedString()
        return ServerBootstrap(group: ssh.eventLoop)
            .childChannelInitializer { [weak self] peer in
                peer.eventLoop.makeCompletedFuture { [weak self] in
                    guard let self, localPort != nil, ssh.isActive, peers.count < 64 else { throw SSHFailure.unreachable }
                    let key = ObjectIdentifier(peer)
                    peers[key] = peer
                    peer.closeFuture.whenComplete { [weak self] _ in self?.peers[key] = nil }
                    let gate = SSHTunnelAuthGate(expectedToken: expected, previewRealm: realm) { [weak self] channel, gate in
                        guard let self, localPort != nil, ssh.isActive else { gate.failForwarding(); return }
                        renew()
                        relay(channel, gate, self)
                    }
                    try peer.pipeline.syncOperations.addHandler(gate)
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .flatMapThrowing { [self] listener in
                guard ssh.isActive, let actual = listener.localAddress?.port, actual > 0 else {
                    listener.close(promise: nil)
                    throw SSHFailure.unreachable
                }
                self.listener = listener
                port.withLock { $0 = actual }
                ssh.closeFuture.whenComplete { [weak self] _ in self?.end() }
                listener.closeFuture.whenComplete { [weak self] _ in self?.end() }
                renew()
                return self
            }
    }

    private func renew() {
        expiry?.cancel()
        expiry = ssh.eventLoop.scheduleTask(in: idle) { [weak self] in self?.end() }
    }

    func close() {
        // Revoke challenge responses immediately, including while the NIO loop is busy.
        port.withLock { $0 = nil }
        ssh.eventLoop.execute { [self] in end() }
    }

    private func end() {
        guard let listener else { return }
        self.listener = nil
        port.withLock { $0 = nil }
        expiry?.cancel()
        expiry = nil
        listener.close(promise: nil)
        let active = peers
        peers.removeAll()
        for peer in active.values { peer.close(promise: nil) }
    }
}
