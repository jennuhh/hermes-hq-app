// Persistent WebSocket connection to an OpenClaw Gateway (Protocol v4):
//   connect.challenge -> signed connect -> hello-ok -> multiplexed req/res + event stream,
// with automatic reconnect backoff, liveness pings, background grace, and one-shot sign-in verification.

import Foundation

actor OpenClawConnection {
    struct Timing: Sendable {
        var handshakeTimeout: Duration = .seconds(12)
        var pingInterval: Duration = .seconds(25)
        var maxReconnectSeconds: Double = 30
        var baseReconnectSeconds: Double = 1.0
        var backgroundGrace: TimeInterval = 25
        static let standard = Timing()
    }

    struct Callbacks: Sendable {
        var onReady: @Sendable (OpenClawHandshakeResult) -> Void
        var onEvent: @Sendable (String, JSONValue, Int?) -> Void
        var onState: @Sendable (ConnectionState) -> Void
        var onFailure: @Sendable (GatewayFailure?) -> Void
        var onRetryDue: @Sendable (Date?) -> Void
        var onDeviceToken: @Sendable (String) -> Void
    }

    private struct Pending {
        let method: String
        let targetDeviceId: String?
        let continuation: CheckedContinuation<JSONValue, Error>
        var timer: Task<Void, Never>?
    }

    private struct Waiter {
        let continuation: CheckedContinuation<Void, Never>
        var timer: Task<Void, Never>?
    }

    let base: URL
    private var credentials: OpenClawCredentials
    private let accessHeaders: [String: String]
    private let appVersion: String
    private let timing: Timing
    private let callbacks: Callbacks

    private let transport: HTTPTransport
    private var socket: URLSessionWebSocketTask?
    private var socketEpoch = 0
    private var ready = false
    private var stopped = false
    private var paused = false
    private var holdBackground = false
    private var attempt = 0
    private var nextReqSeq = 0

    private var pending: [String: Pending] = [:]
    private var waiters: [Int: Waiter] = [:]
    private var nextWaiterId = 0

    private var receiveTask: Task<Void, Never>?
    private var handshakeTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var backgroundTask: Task<Void, Never>?
    private var lastFailureValue: GatewayFailure?

    init(base: URL, credentials: OpenClawCredentials, accessHeaders: [String: String] = [:],
         appVersion: String = OpenClawConnection.defaultAppVersion,
         timing: Timing = .standard, callbacks: Callbacks) {
        self.base = base
        self.credentials = credentials
        self.accessHeaders = accessHeaders
        self.appVersion = appVersion
        self.timing = timing
        self.callbacks = callbacks
        self.transport = HTTPTransport(cookies: false, headers: accessHeaders)
    }

    static var defaultAppVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    // MARK: Lifecycle

    func start() {
        guard !stopped else { return }
        dial()
    }

    func reconnectNow() {
        guard !stopped else { return }
        paused = false
        retryTask?.cancel(); retryTask = nil
        callbacks.onRetryDue(nil)
        if !ready {
            closeSocket(reason: "manual reconnect", notifyFailure: nil)
            attempt = 0
            dial()
        }
    }

    func becameActive() {
        guard !stopped else { return }
        backgroundTask?.cancel(); backgroundTask = nil
        paused = false
        if !ready, socket == nil {
            retryTask?.cancel(); retryTask = nil
            callbacks.onRetryDue(nil)
            attempt = 0
            dial()
        }
    }

    func enteredBackground() {
        guard !stopped, !holdBackground else { return }
        backgroundTask?.cancel()
        let grace = timing.backgroundGrace
        backgroundTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(grace))
            guard !Task.isCancelled else { return }
            await self?.pauseForBackground()
        }
    }

    func setHoldBackground(_ hold: Bool) {
        holdBackground = hold
        if hold {
            backgroundTask?.cancel(); backgroundTask = nil
        }
    }

    private func pauseForBackground() {
        guard !stopped, !holdBackground else { return }
        paused = true
        retryTask?.cancel(); retryTask = nil
        callbacks.onRetryDue(nil)
        closeSocket(reason: "background pause", notifyFailure: .paused)
        callbacks.onState(.offline(reason: GatewayFailure.paused.code))
    }

    func shutdown() {
        guard !stopped else { return }
        stopped = true
        backgroundTask?.cancel(); backgroundTask = nil
        retryTask?.cancel(); retryTask = nil
        callbacks.onRetryDue(nil)
        closeSocket(reason: "shutdown", notifyFailure: .connectionChanged)
        failAllWaiters()
        transport.invalidate()
    }

    // MARK: RPC

    func request(_ method: String, params: JSONValue = .object([:]), timeout: Duration = .seconds(30),
                 requestId: String? = nil) async throws -> JSONValue {
        if let blocked = OpenClawSafetyPolicy.denylistedReason(method: method, params: params) {
            throw RPCError(
                code: -32601,
                message: blocked,
                data: nil,
                openClaw: OpenClawErrorMeta(code: "CLIENT_BLOCKED", detailCode: "CLIENT_BLOCKED")
            )
        }
        if stopped { throw RPCError.notSent(.connectionChanged) }
        if !ready {
            let becameReady = await waitForReady(timeout: min(timeout, .seconds(15)))
            if !becameReady {
                if stopped { throw RPCError.notSent(.connectionChanged) }
                throw RPCError.notSent(lastFailureValue ?? (paused ? .paused : .socketDead))
            }
        }
        guard let socket, ready else {
            throw RPCError.notSent(lastFailureValue ?? .socketDead)
        }
        nextReqSeq += 1
        let trimmedOverride = requestId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (trimmedOverride?.isEmpty == false) ? trimmedOverride! : "hq-\(socketEpoch)-\(nextReqSeq)"
        if pending[id] != nil {
            throw RPCError(
                code: -32602,
                message: "Duplicate in-flight OpenClaw requestId: \(id)",
                data: nil,
                openClaw: OpenClawErrorMeta(code: "INVALID_REQUEST", detailCode: "DUPLICATE_REQUEST_ID")
            )
        }
        let encoded: String
        do {
            encoded = try OpenClawFrame.encodeRequest(id: id, method: method, params: params)
        } catch {
            throw RPCError(code: -32603, message: "failed to encode \(method)", data: nil)
        }

        let targetDeviceId = method == "device.token.rotate"
            ? params["deviceId"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let currentEpoch = socketEpoch
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    await self?.timeoutRequest(id: id, epoch: currentEpoch, after: timeout)
                }
                pending[id] = Pending(method: method, targetDeviceId: targetDeviceId, continuation: continuation, timer: timer)
                socket.send(.string(encoded)) { [weak self] error in
                    if let error {
                        Task { await self?.sendFailed(id: id, epoch: currentEpoch, error: error) }
                    }
                }
            }
        } onCancel: {
            Task { await self.cancelRequest(id: id) }
        }
    }

    // MARK: Dial & Handshake

    private func dial() {
        guard !stopped, !paused else { return }
        guard GatewayAddress.reachable(base) else {
            let failure = GatewayFailure.tailscaleOff
            lastFailureValue = failure
            callbacks.onFailure(failure)
            callbacks.onState(.offline(reason: failure.code))
            scheduleReconnect()
            return
        }
        let wsURL: URL
        do {
            wsURL = try GatewayAddress.openClawSocketURL(base: base)
        } catch {
            lastFailureValue = error
            callbacks.onFailure(error)
            callbacks.onState(.offline(reason: error.code))
            return
        }

        socketEpoch += 1
        let epoch = socketEpoch
        ready = false
        callbacks.onState(attempt == 0 ? .connecting : .reconnecting(attempt: attempt))

        var request = URLRequest(url: wsURL, timeoutInterval: 15)
        for (k, v) in accessHeaders { request.setValue(v, forHTTPHeaderField: k) }

        let task: URLSessionWebSocketTask
        do {
            task = try transport.webSocketTask(with: request)
        } catch {
            let failure = GatewayFailure.from(error)
            lastFailureValue = failure
            callbacks.onFailure(failure)
            callbacks.onState(.offline(reason: failure.code))
            scheduleReconnect()
            return
        }
        task.maximumMessageSize = 64 << 20
        socket = task
        task.resume()

        let handshakeLimit = timing.handshakeTimeout
        handshakeTask?.cancel()
        handshakeTask = Task { [weak self] in
            try? await Task.sleep(for: handshakeLimit)
            guard !Task.isCancelled else { return }
            await self?.handshakeTimedOut(epoch: epoch)
        }

        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task, epoch: epoch)
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask, epoch: Int) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                guard epoch == socketEpoch, !stopped else { return }
                let frame: OpenClawInboundFrame
                switch message {
                case .string(let text): frame = OpenClawFrame.decode(text)
                case .data(let data): frame = OpenClawFrame.decode(data)
                @unknown default: frame = .unknown
                }
                handleFrame(frame, task: task, epoch: epoch)
            } catch {
                guard epoch == socketEpoch else { return }
                handleSocketClosed(error: error, epoch: epoch)
                return
            }
        }
    }

    private func handleFrame(_ frame: OpenClawInboundFrame, task: URLSessionWebSocketTask, epoch: Int) {
        switch frame {
        case .event(let name, let payload, let seq):
            if name == "connect.challenge", !ready {
                handleChallenge(payload: payload, task: task, epoch: epoch)
                return
            }
            if ready {
                callbacks.onEvent(name, payload, seq)
            }

        case .response(let id, let ok, let payload, let error):
            if id == "connect-\(epoch)", !ready {
                handleConnectResponse(ok: ok, payload: payload, error: error, epoch: epoch)
                return
            }
            guard let entry = pending.removeValue(forKey: id) else { return }
            entry.timer?.cancel()
            if ok {
                let resultPayload = payload ?? .null
                // A4: When rotating THIS device's own operator token, the gateway disconnects every client
                // of this device immediately after the reply. Atomically update live credentials + persist
                // to Keychain inside the actor BEFORE resuming the caller so any reconnect uses the new token.
                // Never adopt a rotated token unless both the request target and (if present) response deviceId
                // match this client's own Ed25519 deviceId.
                let selfDeviceId = (try? OpenClawDeviceIdentity(privateKeyData: credentials.devicePrivateKey))?.deviceId
                if let rotated = Self.shouldAdoptRotatedOperatorToken(
                    method: entry.method,
                    targetDeviceId: entry.targetDeviceId,
                    selfDeviceId: selfDeviceId,
                    resultPayload: resultPayload
                ) {
                    credentials.deviceToken = rotated
                    credentials.bootstrapToken = nil
                    callbacks.onDeviceToken(rotated)
                }
                entry.continuation.resume(returning: resultPayload)
            } else {
                let rpcError = error?.toRPCError() ?? RPCError(code: 5000, message: "request failed", data: nil)
                entry.continuation.resume(throwing: rpcError)
            }

        case .unknown:
            break
        }
    }

    nonisolated static func shouldAdoptRotatedOperatorToken(method: String, targetDeviceId: String?,
                                                            selfDeviceId: String?, resultPayload: JSONValue) -> String? {
        guard method == "device.token.rotate",
              let selfDeviceId, !selfDeviceId.isEmpty,
              let targetDeviceId, !targetDeviceId.isEmpty,
              targetDeviceId == selfDeviceId,
              resultPayload["tokenDelivery"]?.string == "in-band",
              resultPayload["role"]?.string == "operator",
              let rotated = resultPayload["token"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rotated.isEmpty else {
            return nil
        }
        if let rawResponseDeviceId = resultPayload["deviceId"], rawResponseDeviceId != .null {
            guard let responseDeviceId = rawResponseDeviceId.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  responseDeviceId == selfDeviceId else {
                return nil
            }
        }
        return rotated
    }

    private func handleChallenge(payload: JSONValue, task: URLSessionWebSocketTask, epoch: Int) {
        guard let nonce = payload["nonce"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !nonce.isEmpty else {
            handleHandshakeFailure(.gatewayError("connect challenge missing nonce"), epoch: epoch, fatal: false)
            return
        }
        let challengeTs: Int64
        switch OpenClawFrame.evaluateChallengeTimestamp(payload["ts"]) {
        case .accept(let ts), .useLocalClock(let ts):
            challengeTs = ts
        case .reject(let reason):
            handleHandshakeFailure(.gatewayError(reason), epoch: epoch, fatal: true)
            return
        }
        do {
            let params = try OpenClawFrame.connectParams(
                credentials: credentials,
                nonce: nonce,
                challengeTs: challengeTs,
                appVersion: appVersion
            )
            let connectText = try OpenClawFrame.encodeRequest(id: "connect-\(epoch)", method: "connect", params: params)
            task.send(.string(connectText)) { [weak self] error in
                if let error {
                    Task { await self?.handleHandshakeFailure(GatewayFailure.from(error), epoch: epoch, fatal: false) }
                }
            }
        } catch {
            handleHandshakeFailure(.gatewayError("failed to sign connect challenge"), epoch: epoch, fatal: true)
        }
    }

    private func handleConnectResponse(ok: Bool, payload: JSONValue?, error: OpenClawErrorPayload?, epoch: Int) {
        guard epoch == socketEpoch else { return }
        handshakeTask?.cancel(); handshakeTask = nil
        guard ok else {
            let failure = error?.toGatewayFailure() ?? .authRejected
            let fatal = failure.isRejection || failure == .bootstrapTokenInvalid || { if case .pairingRequired = failure { return true }; return false }()
            handleHandshakeFailure(failure, epoch: epoch, fatal: fatal)
            return
        }

        let hello = payload ?? .object([:])
        let deviceToken = OpenClawFrame.extractDeviceToken(from: hello)
        if let deviceToken, !deviceToken.isEmpty, deviceToken != credentials.deviceToken {
            credentials.deviceToken = deviceToken
            credentials.bootstrapToken = nil
            callbacks.onDeviceToken(deviceToken)
        }

        let serverVersion = hello["server"]?["version"]?.string ?? ""
        let connId = hello["server"]?["connId"]?.string ?? ""
        let methods = Set(hello["features"]?["methods"]?.array?.compactMap(\.string) ?? [])
        let events = Set(hello["features"]?["events"]?.array?.compactMap(\.string) ?? [])
        let result = OpenClawHandshakeResult(
            serverVersion: serverVersion,
            connId: connId,
            deviceToken: deviceToken,
            methods: methods,
            events: events,
            rawHello: hello
        )

        ready = true
        attempt = 0
        lastFailureValue = nil
        callbacks.onFailure(nil)
        callbacks.onRetryDue(nil)
        callbacks.onState(.ready)
        wakeWaiters()
        startPings(epoch: epoch)
        callbacks.onReady(result)
    }

    private func handshakeTimedOut(epoch: Int) {
        guard epoch == socketEpoch, !ready, !stopped else { return }
        handleHandshakeFailure(.timeout, epoch: epoch, fatal: false)
    }

    private func handleHandshakeFailure(_ failure: GatewayFailure, epoch: Int, fatal: Bool) {
        guard epoch == socketEpoch else { return }
        lastFailureValue = failure
        callbacks.onFailure(failure)
        closeSocket(reason: failure.code, notifyFailure: failure)
        if fatal {
            callbacks.onState(.signedOut(reason: failure.code))
            failAllWaiters()
        } else {
            callbacks.onState(.offline(reason: failure.code))
            scheduleReconnect()
        }
    }

    private func handleSocketClosed(error: Error, epoch: Int) {
        guard epoch == socketEpoch, !stopped, !paused else { return }
        let failure = GatewayFailure.from(error)
        lastFailureValue = failure
        callbacks.onFailure(failure)
        closeSocket(reason: "closed", notifyFailure: failure)
        callbacks.onState(.offline(reason: failure.code))
        scheduleReconnect()
    }

    private func startPings(epoch: Int) {
        pingTask?.cancel()
        let interval = timing.pingInterval
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.sendPing(epoch: epoch)
            }
        }
    }

    private func sendPing(epoch: Int) {
        guard epoch == socketEpoch, ready, let socket else { return }
        socket.sendPing { [weak self] error in
            if let error {
                Task { await self?.handleSocketClosed(error: error, epoch: epoch) }
            }
        }
    }

    private func scheduleReconnect() {
        guard !stopped, !paused else { return }
        retryTask?.cancel()
        attempt += 1
        let exp = min(timing.maxReconnectSeconds, timing.baseReconnectSeconds * pow(2.0, Double(min(attempt - 1, 6))))
        let jitter = Double.random(in: 0.75...1.25)
        let delay = max(0.5, exp * jitter)
        let due = Date().addingTimeInterval(delay)
        callbacks.onRetryDue(due)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.dial()
        }
    }

    private func closeSocket(reason: String, notifyFailure: GatewayFailure?) {
        socketEpoch += 1
        ready = false
        handshakeTask?.cancel(); handshakeTask = nil
        pingTask?.cancel(); pingTask = nil
        receiveTask?.cancel(); receiveTask = nil
        socket?.cancel(with: .goingAway, reason: Data(reason.utf8))
        socket = nil

        let inFlight = pending
        pending.removeAll()
        for (_, entry) in inFlight {
            entry.timer?.cancel()
            entry.continuation.resume(throwing: RPCError.connectionLost(entry.method))
        }
        if let notifyFailure, notifyFailure.isRejection {
            failAllWaiters()
        }
    }

    private func timeoutRequest(id: String, epoch: Int, after timeout: Duration) {
        guard epoch == socketEpoch, let entry = pending.removeValue(forKey: id) else { return }
        entry.continuation.resume(throwing: RPCError.timedOut(entry.method, after: timeout))
    }

    private func sendFailed(id: String, epoch: Int, error: Error) {
        guard epoch == socketEpoch, let entry = pending.removeValue(forKey: id) else { return }
        entry.timer?.cancel()
        entry.continuation.resume(throwing: RPCError.connectionLost(entry.method))
    }

    private func cancelRequest(id: String) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.timer?.cancel()
        entry.continuation.resume(throwing: CancellationError())
    }

    private func waitForReady(timeout: Duration) async -> Bool {
        if ready { return true }
        if stopped || paused { return false }
        nextWaiterId += 1
        let wid = nextWaiterId
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                await self?.finishWaiter(wid)
            }
            waiters[wid] = Waiter(continuation: continuation, timer: timer)
        }
        return ready
    }

    private func finishWaiter(_ id: Int) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timer?.cancel()
        waiter.continuation.resume()
    }

    private func wakeWaiters() {
        let all = waiters
        waiters.removeAll()
        for (_, w) in all {
            w.timer?.cancel()
            w.continuation.resume()
        }
    }

    private func failAllWaiters() {
        wakeWaiters()
    }

    // MARK: One-shot sign-in verification

    /// Performs a single OpenClaw handshake (`connect.challenge` -> signed `connect` -> `hello-ok`) without retries.
    /// Used by `SignInService` to validate the address, credentials, and pairing status before saving to Keychain.
    static func verifyHandshake(base: URL, credentials: OpenClawCredentials, headers: [String: String] = [:],
                                appVersion: String = defaultAppVersion,
                                timeout: Duration = .seconds(12)) async throws -> OpenClawHandshakeResult {
        guard GatewayAddress.reachable(base) else { throw GatewayFailure.tailscaleOff }
        let wsURL = try GatewayAddress.openClawSocketURL(base: base)
        let transport = HTTPTransport(cookies: false, headers: headers)
        defer { transport.invalidate() }

        var request = URLRequest(url: wsURL, timeoutInterval: 12)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let task = try transport.webSocketTask(with: request)
        task.maximumMessageSize = 16 << 20
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        let timedOut = Locked(false)
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            timedOut.set(true)
            task.cancel(with: .goingAway, reason: nil)
        }
        defer { timer.cancel() }

        do {
            // 1. Expect connect.challenge
            let challengeMsg = try await task.receive()
            let challengeFrame: OpenClawInboundFrame = switch challengeMsg {
            case .string(let s): OpenClawFrame.decode(s)
            case .data(let d): OpenClawFrame.decode(d)
            @unknown default: .unknown
            }
            guard case .event(let name, let payload, _) = challengeFrame,
                  name == "connect.challenge",
                  let nonce = payload["nonce"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !nonce.isEmpty else {
                throw GatewayFailure.notOpenClaw
            }
            let challengeTs: Int64
            switch OpenClawFrame.evaluateChallengeTimestamp(payload["ts"]) {
            case .accept(let ts), .useLocalClock(let ts):
                challengeTs = ts
            case .reject(let reason):
                throw GatewayFailure.gatewayError(reason)
            }

            // 2. Send signed connect request
            let params = try OpenClawFrame.connectParams(
                credentials: credentials,
                nonce: nonce,
                challengeTs: challengeTs,
                appVersion: appVersion
            )
            let connectId = "verify-connect"
            let wire = try OpenClawFrame.encodeRequest(id: connectId, method: "connect", params: params)
            try await task.send(.string(wire))

            // 3. Wait for matching res frame
            while true {
                let replyMsg = try await task.receive()
                let frame: OpenClawInboundFrame = switch replyMsg {
                case .string(let s): OpenClawFrame.decode(s)
                case .data(let d): OpenClawFrame.decode(d)
                @unknown default: .unknown
                }
                if case .response(let id, let ok, let resPayload, let err) = frame, id == connectId {
                    guard ok else {
                        throw err?.toGatewayFailure() ?? GatewayFailure.authRejected
                    }
                    let hello = resPayload ?? .object([:])
                    return OpenClawHandshakeResult(
                        serverVersion: hello["server"]?["version"]?.string ?? "",
                        connId: hello["server"]?["connId"]?.string ?? "",
                        deviceToken: OpenClawFrame.extractDeviceToken(from: hello),
                        methods: Set(hello["features"]?["methods"]?.array?.compactMap(\.string) ?? []),
                        events: Set(hello["features"]?["events"]?.array?.compactMap(\.string) ?? []),
                        rawHello: hello
                    )
                }
            }
        } catch {
            if timedOut.value { throw GatewayFailure.timeout }
            throw GatewayFailure.from(error)
        }
    }
}
