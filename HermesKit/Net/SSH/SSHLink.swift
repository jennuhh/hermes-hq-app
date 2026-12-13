// [ssh] The tunnel itself: `ssh -L <local>:127.0.0.1:<remote> user@host`, in-process, on SwiftNIO SSH.
//
// One `SSHLink` per saved tunnel. It listens on this device's loopback at the tunnel's local port; every connection
// the app makes there (a request, a socket, a transfer) becomes one `direct-tcpip` channel on a single SSH connection
// to the computer running Hermes, aimed at Hermes's own loopback port. The SSH connection is made when the first
// connection arrives and again whenever it has gone (the app was suspended, the network changed), so nothing else in
// the app has to know there is a tunnel: a request that finds it down waits for it like for any slow first byte.
//
// Signing in is this device's Ed25519 key, and only once a typed password (to add that key). The host key seen when
// the gateway was added is the only one taken afterwards. Everything here runs on one event loop thread; the classes
// are `@unchecked Sendable` because their state is touched on that loop alone.

import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import Synchronization

nonisolated enum SSHLoop {
    /// One thread for every tunnel: the listener, the SSH connection and their channels share its loop, so the glue
    /// between an accepted connection and its SSH channel never crosses threads.
    static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    static var loop: EventLoop { group.next() }

    static let connectTimeout: TimeAmount = .seconds(10)
    static let signInTimeout: TimeAmount = .seconds(20)
    static let channelTimeout: TimeAmount = .seconds(15)
    /// After a failed connection, the next one waits this long, so a burst of the app's requests against a computer
    /// that is off dials it once, not once per request.
    static let restAfterFailure: TimeAmount = .milliseconds(1500)
}

// MARK: - Signing in

/// Offers this device's key, then the typed password if there is one, each once.
nonisolated final class SSHAuth: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let user: String
    private let key: NIOSSHPrivateKey
    private let password: String?
    private(set) var offeredKey = false
    private(set) var offeredPassword = false
    /// The server lists password sign-in among what it still takes after turning the key down.
    private(set) var passwordAllowed = false
    private(set) var exhausted = false
    var onExhausted: (() -> Void)?

    init(user: String, key: NIOSSHPrivateKey, password: String?) {
        self.user = user; self.key = key
        self.password = password?.isEmpty == false ? password : nil
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        if !offeredKey, availableMethods.contains(.publicKey) {
            offeredKey = true
            nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: key))))
            return
        }
        if offeredKey { passwordAllowed = availableMethods.contains(.password) }
        if let password, !offeredPassword, availableMethods.contains(.password) {
            offeredPassword = true
            nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .password(.init(password: password))))
            return
        }
        exhausted = true
        nextChallengePromise.succeed(nil)
        onExhausted?()
    }

    var refusal: SSHFailure { offeredPassword ? .passwordRefused : .keyRefused(passwordAllowed: passwordAllowed) }
}

/// Takes the host key trusted when the gateway was added and no other. With none to expect it only notes the key the
/// computer shows and ends the connection there (the sign-in's first look, before anything is sent).
nonisolated final class SSHHostCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    struct Learned: Error {}
    private let expected: String?
    private(set) var seen: String?
    private(set) var mismatch = false
    /// The key was not taken (another one than expected, or none was expected): the attempt ends here, without
    /// waiting for the handshake to notice.
    var onRefused: (() -> Void)?

    init(expected: String?) { self.expected = expected.map(Self.bare) }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let shown = Self.bare(String(openSSHPublicKey: hostKey))
        seen = shown
        if let expected, shown == expected { return validationCompletePromise.succeed(()) }
        mismatch = expected != nil
        validationCompletePromise.fail(expected == nil ? Learned() as any Error : SSHFailure.hostKeyChanged)
        onRefused?()
    }

    /// `type base64`, without a comment.
    static func bare(_ key: String) -> String { key.split(separator: " ").prefix(2).joined(separator: " ") }
}

/// One attempt to bring the SSH connection up: resolves once signed in, fails with the reason otherwise.
nonisolated private final class SSHAttempt: @unchecked Sendable {
    let auth: SSHAuth
    let host: SSHHostCheck
    private var promise: EventLoopPromise<Channel>?
    private var error: (any Error)?
    let ready: EventLoopFuture<Channel>

    init(loop: EventLoop, auth: SSHAuth, host: SSHHostCheck) {
        self.auth = auth; self.host = host
        let promise = loop.makePromise(of: Channel.self)
        self.promise = promise
        ready = promise.futureResult
    }

    func note(_ error: any Error) { if self.error == nil { self.error = error } }

    func succeed(_ channel: Channel) {
        promise?.succeed(channel)
        promise = nil
    }

    func fail(_ late: (any Error)? = nil) {
        guard let promise else { return }
        self.promise = nil
        promise.fail(failure(late ?? error))
    }

    private func failure(_ error: (any Error)?) -> SSHFailure {
        if host.mismatch { return .hostKeyChanged }
        if auth.exhausted { return auth.refusal }
        switch error {
        case let failure as SSHFailure: return failure
        case let ssh as NIOSSHError: return .failed("ssh \(ssh.type)")
        case let channel as ChannelError:
            if case .connectTimeout = channel { return .timeout }
            return .unreachable
        case is NIOConnectionError, is IOError, is SocketAddressError: return .unreachable
        case nil: return .unreachable            // closed before it signed in, with nothing said
        case let other?: return .failed(String(describing: type(of: other)))
        }
    }
}

/// Sits behind the SSH handler on the TCP connection: says when the sign-in is through, and why it ended if it never was.
nonisolated private final class SSHWatcher: ChannelInboundHandler {
    typealias InboundIn = Any
    private let attempt: SSHAttempt

    init(_ attempt: SSHAttempt) { self.attempt = attempt }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { attempt.succeed(context.channel) }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        attempt.note(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        attempt.fail()
        context.fireChannelInactive()
    }
}

// MARK: - Channels

/// Bytes ⇄ SSH channel data, at the head of a forwarded channel.
nonisolated final class SSHDataWrap: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        // Only the channel's own stream is forwarded; a TCP forward has no stderr.
        guard case .channel = message.type, case .byteBuffer(let bytes) = message.data else { return }
        context.fireChannelRead(wrapInboundOut(bytes))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))), promise: promise)
    }
}

/// Two halves, one in the accepted local connection and one in its SSH channel: what one reads the other writes, a
/// close on one closes the other, and neither reads faster than the other can write.
nonisolated final class SSHGlue: ChannelDuplexHandler {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    private var other: SSHGlue?
    private var context: ChannelHandlerContext?
    private var readHeld = false

    static func pair() -> (SSHGlue, SSHGlue) {
        let a = SSHGlue(), b = SSHGlue()
        a.other = b; b.other = a
        return (a, b)
    }

    private var canTake: Bool { context?.channel.isWritable ?? false }

    private func otherCanTake() {
        guard readHeld else { return }
        readHeld = false
        context?.read()
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        if context.channel.isWritable { other?.otherCanTake() }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        other = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) { other?.context?.write(data, promise: nil) }
    func channelReadComplete(context: ChannelHandlerContext) { other?.context?.flush() }

    func channelInactive(context: ChannelHandlerContext) {
        other?.context?.close(promise: nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        other?.context?.close(promise: nil)
        context.close(promise: nil)
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { other?.otherCanTake() }
        context.fireChannelWritabilityChanged()
    }

    func read(context: ChannelHandlerContext) {
        if let other, other.canTake { context.read() } else { readHeld = true }
    }
}

/// Runs one command on a session channel and reports its exit status. What it prints is dropped.
nonisolated private final class SSHExec: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = ByteBuffer

    private let command: String
    private var done: EventLoopPromise<Int>?
    private var status: Int?

    init(command: String, done: EventLoopPromise<Int>) { self.command = command; self.done = done }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {}

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let exit as SSHChannelRequestEvent.ExitStatus:
            status = exit.exitStatus
            context.close(promise: nil)
        case is ChannelFailureEvent:
            finish(nil)
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }

    func channelInactive(context: ChannelHandlerContext) {
        finish(status)
        context.fireChannelInactive()
    }

    private func finish(_ status: Int?) {
        guard let done else { return }
        self.done = nil
        if let status { done.succeed(status) } else { done.fail(SSHFailure.keyNotInstalled) }
    }
}

// MARK: - Local hop authentication gate

/// Sits at the head of every accepted local TCP connection on `SSHLink`'s loopback listener.
///
/// Buffers the initial HTTP/1.x request head (bounded by `maxHeaderBytes` and `headerTimeout`), verifies the per-launch
/// `X-Hermes-Tunnel-Auth` header in constant time, strips it before forwarding, and only then triggers SSH
/// `direct-tcpip` channel creation. Any unauthorized, malformed, oversized, or timed-out local connection receives
/// a 403 (or a preview-only 401 for WebKit) and is closed without touching the remote SSH connection.
/// All callbacks run on the channel's event loop.
nonisolated final class SSHTunnelAuthGate: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private static let maxHeaderBytes = 64 * 1024
    private static let headerTimeout: TimeAmount = .seconds(10)
    private static let forbiddenResponse = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"

    private enum State {
        case readingHead(buffer: ByteBuffer, timeout: Scheduled<Void>?)
        case connecting(pending: [ByteBuffer], readHeld: Bool)
        case passthrough
        case rejected
    }

    private let expectedToken: String
    private let previewRealm: String?
    private let onAuthorized: (Channel, SSHTunnelAuthGate) -> Void
    private var state: State = .readingHead(buffer: ByteBuffer(), timeout: nil)
    private var context: ChannelHandlerContext?

    init(expectedToken: String, previewRealm: String? = nil, onAuthorized: @escaping (Channel, SSHTunnelAuthGate) -> Void) {
        self.expectedToken = expectedToken
        self.previewRealm = previewRealm
        self.onAuthorized = onAuthorized
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        if case .readingHead(_, let timeout) = state { timeout?.cancel() }
        self.context = nil
    }

    func channelActive(context: ChannelHandlerContext) {
        if case .readingHead(let buffer, nil) = state {
            let timeout = context.eventLoop.scheduleTask(in: Self.headerTimeout) { [weak self] in
                guard let self, let ctx = self.context, case .readingHead = self.state else { return }
                self.reject(context: ctx)
            }
            state = .readingHead(buffer: buffer, timeout: timeout)
        }
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch state {
        case .passthrough:
            context.fireChannelRead(data)
        case .rejected:
            return
        case .connecting(var pending, let readHeld):
            pending.append(unwrapInboundIn(data))
            state = .connecting(pending: pending, readHeld: readHeld)
        case .readingHead(var buffer, let timeout):
            var chunk = unwrapInboundIn(data)
            buffer.writeBuffer(&chunk)
            if let end = Self.findHeaderEnd(in: buffer, maxOffset: Self.maxHeaderBytes) {
                timeout?.cancel()
                guard end <= Self.maxHeaderBytes,
                      let headBytes = buffer.readBytes(length: end)
                else {
                    reject(context: context)
                    return
                }
                buffer.moveReaderIndex(forwardBy: 4)
                let previewPort = previewRealm == nil ? nil : context.channel.localAddress?.port
                guard previewRealm == nil || previewPort != nil,
                      let sanitized = SSHTunnelAuth.authenticateAndStrip(head: Data(headBytes), expectedToken: expectedToken,
                                                                       previewPort: previewPort) else {
                    reject(context: context)
                    return
                }
                var rewritten = context.channel.allocator.buffer(capacity: sanitized.count + buffer.readableBytes)
                rewritten.writeBytes(sanitized)
                if buffer.readableBytes > 0 { rewritten.writeBuffer(&buffer) }
                state = .connecting(pending: [rewritten], readHeld: false)
                onAuthorized(context.channel, self)
            } else if buffer.readableBytes > Self.maxHeaderBytes {
                timeout?.cancel()
                reject(context: context)
            } else {
                state = .readingHead(buffer: buffer, timeout: timeout)
            }
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        if case .passthrough = state { context.fireChannelReadComplete() }
    }

    func read(context: ChannelHandlerContext) {
        switch state {
        case .readingHead, .passthrough:
            context.read()
        case .connecting(let pending, _):
            state = .connecting(pending: pending, readHeld: true)
        case .rejected:
            return
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if case .readingHead(_, let timeout) = state { timeout?.cancel() }
        state = .rejected
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if case .readingHead(_, let timeout) = state { timeout?.cancel() }
        state = .rejected
        context.close(promise: nil)
    }

    /// Called on the event loop once the SSH `direct-tcpip` channel and `SSHGlue` are attached behind this handler.
    func activateForwarding() {
        guard let context, case .connecting(let pending, let readHeld) = state else { return }
        state = .passthrough
        for chunk in pending { context.fireChannelRead(wrapInboundOut(chunk)) }
        context.fireChannelReadComplete()
        if readHeld { context.channel.read() }
    }

    /// Called on the event loop if bringing up the SSH `direct-tcpip` channel fails after local auth succeeded.
    func failForwarding() {
        state = .rejected
        context?.close(promise: nil)
    }

    private func reject(context: ChannelHandlerContext) {
        state = .rejected
        let denial = previewRealm.map {
            "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"\($0)\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        } ?? Self.forbiddenResponse
        let response = context.channel.allocator.buffer(string: denial)
        context.writeAndFlush(wrapOutboundOut(response)).whenComplete { [channel = context.channel] _ in
            channel.close(promise: nil)
        }
    }

    private static func findHeaderEnd(in buffer: ByteBuffer, maxOffset: Int) -> Int? {
        let view = buffer.readableBytesView
        let limit = min(view.count, maxOffset + 4)
        guard limit >= 4 else { return nil }
        let start = view.startIndex
        var offset = 0
        while offset <= limit - 4 {
            let i0 = view.index(start, offsetBy: offset)
            let i1 = view.index(after: i0)
            let i2 = view.index(after: i1)
            let i3 = view.index(after: i2)
            if view[i0] == 0x0D && view[i1] == 0x0A && view[i2] == 0x0D && view[i3] == 0x0A {
                return offset
            }
            offset += 1
        }
        return nil
    }
}

// MARK: - The link

nonisolated final class SSHLink: @unchecked Sendable {
    let tunnel: SSHTunnel
    let authToken: String
    private let bindPort: Int
    private let loop: EventLoop
    /// The actual OS-assigned bound loopback port while `listener` is active; `nil` whenever not owned/listening.
    private let boundPortState = Mutex<Int?>(nil)

    // On `loop`.
    private var listener: Channel?
    private var binding: EventLoopFuture<Void>?
    private var attempt: SSHAttempt?
    private var session: Channel?
    private var restsUntil: NIODeadline?
    private var lastFailure: SSHFailure?
    private var stopped = false

    init(tunnel: SSHTunnel, bindPort: Int = 0, authToken: String = SSHTunnelAuth.makeToken(), loop: EventLoop = SSHLoop.loop) {
        self.tunnel = tunnel
        self.bindPort = bindPort
        self.authToken = authToken
        self.loop = loop
    }

    /// The live loopback port owned by this listener (`nil` if not currently bound and active).
    var boundPort: Int? { boundPortState.withLock { $0 } }

    // MARK: Listening

    /// Listens on an OS-chosen ephemeral loopback port by default (`bindPort == 0`; done already: nothing).
    /// Fails with `.portBusy`.
    func listen() -> EventLoopFuture<Void> {
        loop.flatSubmit { [self] in
            if stopped { return loop.makeFailedFuture(SSHFailure.unreachable) }
            if let listener, listener.isActive, boundPort != nil { return loop.makeSucceededVoidFuture() }
            if let binding { return binding }
            let bound = ServerBootstrap(group: loop)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
                .childChannelInitializer { [weak self] inbound in
                    guard let self else { return inbound.eventLoop.makeFailedFuture(SSHFailure.unreachable) }
                    return self.installGate(on: inbound)
                }
                .bind(host: "127.0.0.1", port: bindPort)
                .flatMapThrowing { [self] channel in
                    binding = nil
                    if stopped {
                        boundPortState.withLock { $0 = nil }
                        channel.close(promise: nil)
                        throw SSHFailure.unreachable
                    }
                    guard let actualPort = channel.localAddress?.port, actualPort > 0 else {
                        boundPortState.withLock { $0 = nil }
                        channel.close(promise: nil)
                        throw SSHFailure.portBusy
                    }
                    listener = channel
                    boundPortState.withLock { $0 = actualPort }
                    channel.closeFuture.whenComplete { [weak self] _ in
                        if let self, self.listener === channel {
                            self.listener = nil
                            self.boundPortState.withLock { $0 = nil }
                        }
                    }
                }
                .flatMapErrorThrowing { [self] error in
                    binding = nil
                    boundPortState.withLock { $0 = nil }
                    if let failure = error as? SSHFailure { throw failure }
                    throw SSHFailure.portBusy
                }
            binding = bound
            return bound
        }
    }

    var isListening: EventLoopFuture<Bool> { loop.submit { [self] in listener?.isActive == true && boundPort != nil } }

    // MARK: The SSH connection

    /// The signed-in SSH connection: the live one, the one being made, or a new one. `password` is offered once if
    /// the key is turned down (the first sign-in only). True when this call signed in with that password: a
    /// connection that was already up, or one the key opened, answers false.
    func connect(password: String? = nil) -> EventLoopFuture<Bool> {
        loop.flatSubmit { [self] in
            let wasUp = session?.isActive == true
            return connected(password: password).map { [self] _ in
                !wasUp && password?.isEmpty == false && attempt?.auth.offeredPassword == true
            }
        }
    }

    private func connected(password: String? = nil) -> EventLoopFuture<Channel> {
        loop.assertInEventLoop()
        if stopped { return loop.makeFailedFuture(SSHFailure.unreachable) }
        if let session, session.isActive { return loop.makeSucceededFuture(session) }
        // One attempt at a time: later connections join it. A typed password starts its own (the one in flight has none).
        if password == nil, let attempt, session == nil { return attempt.ready }
        if password == nil, let restsUntil, NIODeadline.now() < restsUntil, let lastFailure { return loop.makeFailedFuture(lastFailure) }
        session = nil
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: tunnel.privateKey) else {
            return loop.makeFailedFuture(SSHFailure.failed("unreadable key"))
        }
        let auth = SSHAuth(user: tunnel.user, key: NIOSSHPrivateKey(ed25519Key: key), password: password)
        let attempt = SSHAttempt(loop: loop, auth: auth, host: SSHHostCheck(expected: tunnel.hostKey))
        self.attempt = attempt
        Self.dial(host: tunnel.host, port: tunnel.port, attempt: attempt, loop: loop)
        attempt.ready.whenComplete { [weak self] result in
            guard let self, self.attempt === attempt else {
                // Replaced meanwhile (a password sign-in took over, or the link was dropped): not kept.
                if case .success(let channel) = result { channel.close(promise: nil) }
                return
            }
            switch result {
            case .success(let channel):
                self.session = channel
                self.restsUntil = nil
                self.lastFailure = nil
                channel.closeFuture.whenComplete { [weak self] _ in
                    guard let self, self.session === channel else { return }
                    self.session = nil
                    self.attempt = nil
                }
            case .failure(let error):
                self.attempt = nil
                self.lastFailure = error as? SSHFailure ?? .unreachable
                self.restsUntil = .now() + SSHLoop.restAfterFailure
            }
        }
        return attempt.ready
    }

    /// Dials and signs in; `attempt` resolves either way, within the connect and sign-in limits.
    fileprivate static func dial(host: String, port: Int, attempt: SSHAttempt, loop: EventLoop) {
        attempt.auth.onExhausted = { [weak attempt] in attempt?.fail() }
        attempt.host.onRefused = { [weak attempt] in attempt?.fail() }
        let made = ClientBootstrap(group: loop)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let ssh = NIOSSHHandler(role: .client(.init(userAuthDelegate: attempt.auth, serverAuthDelegate: attempt.host)),
                                            allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(SSHWatcher(attempt))
                }
            }
            .connectTimeout(SSHLoop.connectTimeout)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .connect(host: host, port: port)
        made.whenFailure { attempt.fail($0) }
        made.whenSuccess { channel in
            // Whatever ends the attempt without a sign-in (refused, the wrong host key, the limit below) ends the
            // connection with it.
            attempt.ready.whenFailure { _ in channel.close(promise: nil) }
            let limit = loop.scheduleTask(in: SSHLoop.signInTimeout) { attempt.fail(SSHFailure.timeout) }
            attempt.ready.whenComplete { _ in limit.cancel() }
        }
    }

    /// The host key the computer at `host:port` shows, as `type base64`. Nothing is sent to it but the handshake.
    static func hostKey(host: String, port: Int, loop: EventLoop = SSHLoop.loop) -> EventLoopFuture<String> {
        loop.flatSubmit {
            let check = SSHHostCheck(expected: nil)
            let auth = SSHAuth(user: "", key: NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()), password: nil)
            let attempt = SSHAttempt(loop: loop, auth: auth, host: check)
            dial(host: host, port: port, attempt: attempt, loop: loop)
            return attempt.ready.flatMapThrowing { channel -> String in
                channel.close(promise: nil)
                throw SSHFailure.failed("no host key")
            }.flatMapErrorThrowing { error in
                if let seen = check.seen { return seen }
                throw error
            }
        }
    }

    // MARK: Forwarding

    /// Installs the per-launch `X-Hermes-Tunnel-Auth` gate on an accepted local connection. The SSH `direct-tcpip`
    /// channel is opened only after the local peer presents the exact secret token in its initial HTTP request head.
    private func installGate(on inbound: Channel) -> EventLoopFuture<Void> {
        let gate = SSHTunnelAuthGate(expectedToken: authToken) { [weak self] channel, gate in
            self?.connectAndGlue(channel, gate: gate)
        }
        return inbound.eventLoop.makeCompletedFuture {
            try inbound.pipeline.syncOperations.addHandler(gate)
        }
    }

    /// An authorized local connection: one channel to Hermes's port over the SSH connection, glued behind `gate`.
    private func connectAndGlue(_ inbound: Channel, gate: SSHTunnelAuthGate, preview: SSHPreviewForward? = nil) {
        let connection = preview.map { loop.makeSucceededFuture($0.ssh) } ?? connected()
        connection.flatMap { [self] ssh -> EventLoopFuture<Channel> in
            guard inbound.isActive, ssh.isActive, !stopped, preview == nil || session === ssh else {
                return loop.makeFailedFuture(SSHFailure.unreachable)
            }
            return channel(on: ssh, from: inbound.remoteAddress, preview: preview?.target) { child in
                let (near, far) = SSHGlue.pair()
                try child.pipeline.syncOperations.addHandlers([SSHDataWrap(), far])
                try inbound.pipeline.syncOperations.addHandler(near)
            }
        }.whenComplete { result in
            switch result {
            case .success(let child):
                if inbound.isActive {
                    gate.activateForwarding()
                } else {
                    child.close(promise: nil)
                }
            case .failure:
                gate.failForwarding()
            }
        }
    }

    /// A preview may borrow an already authenticated connection only. It cannot start or replace one, run a
    /// command, or use the gateway's own loopback port (which can return its bearer token without signing in).
    func openPreview(_ target: SSHPreviewTarget, idleSeconds: Int) async throws -> SSHPreviewForward {
        try await loop.flatSubmit { [self] in
            guard !stopped, listener?.isActive == true, let session, session.isActive,
                  target.port != tunnel.remotePort, target.port != tunnel.port else {
                return loop.makeFailedFuture(SSHFailure.unreachable)
            }
            return SSHPreviewForward(ssh: session, target: target, idleSeconds: idleSeconds).start { [weak self] inbound, gate, preview in
                guard let self else { gate.failForwarding(); return }
                self.connectAndGlue(inbound, gate: gate, preview: preview)
            }
        }.get()
    }

    /// Signed in: is Hermes's port answering there? Opens a channel to it and closes it again.
    func checkRemote() -> EventLoopFuture<Void> {
        loop.flatSubmit { [self] in
            connected().flatMap { [self] ssh in channel(on: ssh, from: nil) { _ in } }.map { $0.close(promise: nil) }
        }
    }

    private func channel(on ssh: Channel, from origin: SocketAddress?, preview: SSHPreviewTarget? = nil,
                         setup: @escaping (Channel) throws -> Void) -> EventLoopFuture<Channel> {
        let promise = loop.makePromise(of: Channel.self)
        do {
            let handler = try ssh.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
            let from = try origin ?? SocketAddress(ipAddress: "127.0.0.1", port: 0)
            let target = SSHChannelType.DirectTCPIP(targetHost: preview?.sshHost ?? "127.0.0.1",
                                                     targetPort: preview?.port ?? tunnel.remotePort, originatorAddress: from)
            handler.createChannel(promise, channelType: .directTCPIP(target)) { child, kind in
                guard case .directTCPIP = kind else { return child.eventLoop.makeFailedFuture(SSHFailure.failed("channel kind")) }
                return child.eventLoop.makeCompletedFuture { try setup(child) }
            }
        } catch {
            promise.fail(error)
        }
        // A connection that died without a word (the app was suspended) never answers: give up and dial again next time.
        let limit = loop.scheduleTask(in: SSHLoop.channelTimeout) { [weak self] in
            promise.fail(SSHFailure.timeout)
            // One slow development server must never take down the signed-in gateway.
            guard preview == nil else { return }
            ssh.close(promise: nil)
            if let self, self.session === ssh { self.session = nil; self.attempt = nil }
        }
        promise.futureResult.whenComplete { _ in limit.cancel() }
        return promise.futureResult.flatMapErrorThrowing { error in
            if let failure = error as? SSHFailure { throw failure }
            // The server turned the channel down: nothing listens on that port there, or forwarding is off.
            if let ssh = error as? NIOSSHError, ssh.type == .channelSetupRejected { throw SSHFailure.nothingListening }
            throw SSHFailure.unreachable
        }
    }

    /// Runs `command` on that computer (signed in already); its exit status.
    func run(_ command: String) -> EventLoopFuture<Int> {
        loop.flatSubmit { [self] in
            connected().flatMap { [self] ssh in
                let done = loop.makePromise(of: Int.self)
                let made = loop.makePromise(of: Channel.self)
                do {
                    let handler = try ssh.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                    handler.createChannel(made, channelType: .session) { child, _ in
                        child.eventLoop.makeCompletedFuture {
                            try child.pipeline.syncOperations.addHandler(SSHExec(command: command, done: done))
                        }
                    }
                } catch {
                    made.fail(error)
                }
                made.futureResult.whenFailure { _ in done.fail(SSHFailure.keyNotInstalled) }
                let limit = loop.scheduleTask(in: SSHLoop.channelTimeout) { done.fail(SSHFailure.timeout) }
                done.futureResult.whenComplete { _ in limit.cancel() }
                return done.futureResult
            }
        }
    }

    // MARK: Ending

    /// Ends the SSH connection and keeps listening: the next connection dials again. For a return from the
    /// background, when the old connection is likely dead without knowing it.
    func drop() {
        loop.execute { [self] in
            session?.close(promise: nil)
            session = nil
            attempt = nil
            restsUntil = nil
            lastFailure = nil
        }
    }

    /// Ends the link; resolves once its local port is free again.
    @discardableResult func stop() -> EventLoopFuture<Void> {
        loop.flatSubmit { [self] in
            stopped = true
            boundPortState.withLock { $0 = nil }
            session?.close(promise: nil)
            session = nil
            attempt = nil
            guard let listener else { return binding ?? loop.makeSucceededVoidFuture() }
            self.listener = nil
            return listener.close().flatMapErrorThrowing { _ in }
        }
    }
}
