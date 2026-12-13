import Foundation

/// Owned by a single preview tab. WebKit sees an ephemeral listener. History, bookmarks, the address
/// field and the chat keep using the actual development URL, including its query and fragment.
@MainActor final class PreviewReach {
    private let sshPort: Int?
    private let tunnels: SSHTunnels
    private let idleSeconds: Int
    private var forward: SSHPreviewForward?
    private var generation = 0
    private var closed = false
    private var history: [(localPort: Int, target: SSHPreviewTarget)] = []

    init(sshPort: Int?, tunnels: SSHTunnels = .shared, idleSeconds: Int = 15 * 60) {
        self.sshPort = sshPort
        self.tunnels = tunnels
        self.idleSeconds = idleSeconds
    }

    isolated deinit { forward?.close() }

    enum Failure: LocalizedError {
        case unsupported, disconnected

        var errorDescription: String? {
            switch self {
            case .unsupported:
                "For an SSH preview, use an HTTP address like http://localhost:5173 on the remote computer."
            case .disconnected:
                "Couldn’t open this preview through SSH. Check the gateway connection and the development server’s port, then try again."
            }
        }
    }

    /// Only Mac tabs with a saved SSH gateway supply sshPort. A missing or disconnected tunnel must
    /// never turn a remote localhost request into a request to this computer.
    func resolve(_ url: URL) async throws -> URL {
        guard !closed else { throw CancellationError() }
        generation += 1
        let request = generation
        guard let sshPort, let host = url.host, PreviewTarget.isLoopback(host) else {
            forward?.close()
            forward = nil
            return url
        }
        guard let target = SSHPreviewTarget(url) else { throw Failure.unsupported }
        if let forward, forward.target == target, let port = forward.localPort,
           let local = target.localURL(url, on: port) { return local }
        forward?.close()
        forward = nil
        let opened: SSHPreviewForward
        do {
            opened = try await tunnels.openPreview(target, forSavedPort: sshPort, idleSeconds: idleSeconds)
        } catch { throw Failure.disconnected }
        guard !Task.isCancelled, request == generation, !closed else {
            opened.close()
            throw CancellationError()
        }
        guard let port = opened.localPort, let local = target.localURL(url, on: port) else {
            opened.close()
            throw Failure.disconnected
        }
        forward = opened
        history.append((port, target))
        if history.count > 64 { history.removeFirst() }
        return local
    }

    func isForwarded(_ url: URL) -> Bool {
        guard let forward, let port = forward.localPort else { return false }
        return forward.target.originalURL(url, on: port) != nil
    }

    func originalURL(for url: URL) -> URL {
        guard let port = url.port, let entry = history.last(where: { $0.localPort == port }) else { return url }
        return entry.target.originalURL(url, on: port) ?? url
    }

    func credential(for challenge: URLAuthenticationChallenge) -> URLCredential? {
        forward?.credential(for: challenge)
    }

    func shutdown() {
        closed = true
        generation += 1
        forward?.close()
        forward = nil
        history.removeAll()
    }
}
