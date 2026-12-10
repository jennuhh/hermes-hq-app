// [ssh] A stand-in SSH server for the unit tests (Tests/SSH/): this process only, 127.0.0.1, an OS-chosen port. It
// signs a user in by a known key or a known password, "runs" the one command the app ever sends (adding a key to
// `authorized_keys`, which here adds it to the keys it knows), and forwards `direct-tcpip` channels to this device's
// loopback, as `sshd` does. Debug builds only; it lives in the app target because the tests reach SwiftNIO through
// the app.

#if DEBUG
import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

nonisolated final class SSHStandIn: @unchecked Sendable {
    private let hostPrivateKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
    private let lock = NSLock()
    private var keys: Set<String> = []
    private var commandLog: [String] = []
    private var passwordSignIns = 0
    private var keySignIns = 0
    private var channel: Channel?
    let user: String
    /// nil: no password sign-in is offered at all.
    let password: String?

    init(user: String = "tester", password: String? = "open sesame") {
        self.user = user
        self.password = password
    }

    /// `ssh-ed25519 AAAA…`: what the app must come to trust.
    var hostKey: String { String(openSSHPublicKey: hostPrivateKey.publicKey) }
    var commands: [String] { lock.withLock { commandLog } }
    var signIns: (key: Int, password: Int) { lock.withLock { (keySignIns, passwordSignIns) } }
    var knownKeys: Set<String> { lock.withLock { keys } }

    /// Adds a key by hand, as pasting it into `authorized_keys` would.
    func authorize(_ publicLine: String) { lock.withLock { _ = keys.insert(SSHHostCheck.bare(publicLine)) } }

    func start() throws -> Int {
        let bound = try ServerBootstrap(group: SSHLoop.loop)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [self] channel in
                channel.eventLoop.makeCompletedFuture {
                    let ssh = NIOSSHHandler(
                        role: .server(.init(hostKeys: [hostPrivateKey], userAuthDelegate: Gate(self))),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: { [self] child, kind in open(child, kind) })
                    try channel.pipeline.syncOperations.addHandlers([ssh, CloseOnError()])
                }
            }
            .bind(host: "127.0.0.1", port: 0).wait()
        channel = bound
        return bound.localAddress?.port ?? 0
    }

    func stop() { try? channel?.close().wait() }

    private func open(_ child: Channel, _ kind: SSHChannelType) -> EventLoopFuture<Void> {
        switch kind {
        case .session:
            return child.eventLoop.makeCompletedFuture { try child.pipeline.syncOperations.addHandler(Shell(self)) }
        case .directTCPIP(let target):
            // Connect first: a port nothing listens on turns the channel down, which is what the app must hear.
            return ClientBootstrap(group: child.eventLoop).connect(host: target.targetHost, port: target.targetPort).flatMap { there in
                child.eventLoop.makeCompletedFuture {
                    let (near, far) = SSHGlue.pair()
                    try child.pipeline.syncOperations.addHandlers([SSHDataWrap(), near])
                    try there.pipeline.syncOperations.addHandler(far)
                }
            }
        case .forwardedTCPIP:
            return child.eventLoop.makeFailedFuture(SSHFailure.failed("not offered"))
        }
    }

    private func accepts(_ request: NIOSSHUserAuthenticationRequest) -> Bool {
        guard request.username == user else { return false }
        return lock.withLock {
            switch request.request {
            case .publicKey(let offered):
                guard keys.contains(SSHHostCheck.bare(String(openSSHPublicKey: offered.publicKey))) else { return false }
                keySignIns += 1
                return true
            case .password(let typed):
                guard let password, typed.password == password else { return false }
                passwordSignIns += 1
                return true
            default: return false
            }
        }
    }

    /// The app's one command: `… grep -qxF '<key line>' ~/.ssh/authorized_keys || printf … >> ~/.ssh/authorized_keys`.
    private func run(_ command: String) -> Int {
        lock.withLock { commandLog.append(command) }
        guard command.contains("authorized_keys"), let open = command.firstIndex(of: "'") else { return 1 }
        let rest = command[command.index(after: open)...]
        guard let close = rest.firstIndex(of: "'") else { return 1 }
        authorize(String(rest[..<close]))
        return 0
    }

    private final class Gate: NIOSSHServerUserAuthenticationDelegate {
        private let server: SSHStandIn
        init(_ server: SSHStandIn) { self.server = server }
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods {
            server.password == nil ? [.publicKey] : [.publicKey, .password]
        }
        func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            responsePromise.succeed(server.accepts(request) ? .success : .failure)
        }
    }

    private final class Shell: ChannelInboundHandler {
        typealias InboundIn = SSHChannelData
        private let server: SSHStandIn
        init(_ server: SSHStandIn) { self.server = server }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            guard let exec = event as? SSHChannelRequestEvent.ExecRequest else { return context.fireUserInboundEventTriggered(event) }
            let status = server.run(exec.command)
            if exec.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: status), promise: nil)
            context.close(promise: nil)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {}
    }

    private final class CloseOnError: ChannelInboundHandler {
        typealias InboundIn = Any
        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
    }
}
#endif
