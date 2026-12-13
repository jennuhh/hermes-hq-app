// Loading chat media (docs/spec/1x-attachments.md §8.2–§8.4): gateway images over `GET /api/fs/download` with the
// account's auth (`session_id` only for relative paths, A8), at most 3 downloads per account at once, written to the
// media store (never buffered in memory) with a 32 MB ceiling; https images through `RemoteImageFetcher`; decoded
// `data:` parts from the inline store; your own sends from their phone copy. Decoding is ImageIO thumbnailing at the
// display size on a detached task — never `UIImage(contentsOfFile:)` on the main thread — and images over 100 MP are
// refused. File previews download the same way with a 512 MB ceiling.

import Foundation
import Synchronization
import UIKit

nonisolated enum MediaLoadError: Error, Equatable, Sendable {
    case notFound          // 404 "File not found"
    case forbidden         // 403 sensitive file
    case tooLarge          // past the ceiling, > 100 MP, or a known `.tooLarge` attachment
    case unreachable       // network / gateway error (retryable)
    case notImage
    case unavailable       // no client for the account (signed out)

    var fileMessage: String {
        switch self {
        case .notFound: return "This file isn’t on your gateway anymore."
        case .forbidden: return "Your gateway keeps this file private."
        case .tooLarge: return "This file is larger than 512 MB, the most \(AppIdentity.current.displayName) can open."
        default: return "Couldn’t reach your gateway. Try again."
        }
    }
}

/// A limit on concurrent work (downloads per account). Waiters are served newest first — the photo just scrolled
/// onto the screen goes before rows long gone (spec §8.2) — and a cancelled waiter leaves the line at once.
actor AsyncLimiter {
    private let limit: Int
    private var running = 0
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Bool, Never>)] = []
    private var nextId: UInt64 = 0

    init(limit: Int) { self.limit = limit }

    /// Takes a slot (waiting for one). Throws `CancellationError` when the caller is cancelled first; then no slot was
    /// taken and `release()` must not be called.
    func acquire() async throws {
        if running < limit { running += 1; return }
        nextId &+= 1
        let id = nextId
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled { continuation.resume(returning: false); return }
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        if !granted { throw CancellationError() }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }

    /// Hands the slot to the newest waiter, or frees it.
    func release() {
        if let next = waiters.popLast() { next.continuation.resume(returning: true) } else { running -= 1 }
    }

    var debugWaiting: Int { waiters.count }
}

@MainActor final class MediaLoader {
    static let shared = MediaLoader()

    /// Image downloads (inline display and the viewer).
    /// [settings] Never past Settings › Largest Attachment: a picture over it shows "Photo too large to load".
    nonisolated static var imageCeiling: Int64 { min(32 << 20, AttachmentLimit.bytes) }
    /// File preview / share downloads.
    nonisolated static let fileCeiling: Int64 = 512 << 20
    /// Auto-prefetch ceiling for inline video cards (matches `MediaStore.keepFileLimit`; larger videos download on click).
    nonisolated static let videoPrefetchCeiling: Int64 = MediaStore.keepFileLimit

    private var stores: [String: MediaStore] = [:]
    private var limiters: [String: AsyncLimiter] = [:]
    private var videoLimiters: [String: AsyncLimiter] = [:]
    /// Image downloads in flight, by media key, with who waits for them: when the last waiter goes (its tile was
    /// reused or left the screen), the download is cancelled and its partial file deleted (spec §8.2). One already
    /// moving bytes is kept for `orphanGrace` first, so a tile that comes back (a scroll, the viewer closing, the Mac
    /// window shown again) picks it up instead of starting over. On a slow link a 1.7 MB screenshot restarted every
    /// few seconds and never arrived (owner, Mac, 2026-10-30).
    private final class Flight {
        let id = UUID()
        let accountId: String
        let task: Task<URL, Error>
        let started: FlightStarted
        var waiters: Set<UUID> = []
        /// Counts the times its last waiter went, so only the newest grace period can end it.
        var orphaned = 0
        init(accountId: String, task: Task<URL, Error>, started: FlightStarted) {
            self.accountId = accountId
            self.task = task
            self.started = started
        }
    }
    @MainActor private final class FileFlight {
        let accountId: String
        let task: Task<URL, Error>
        let speculative: Bool
        var waiters: [UUID: CheckedContinuation<URL, Error>] = [:]

        init(accountId: String, speculative: Bool, task: Task<URL, Error>) {
            self.accountId = accountId
            self.speculative = speculative
            self.task = task
        }
    }

    /// One completion observer per transfer. Each caller can resume independently,
    /// even if another caller still needs a transport that has stopped responding.
    private func waitForFile(_ key: String, flight: FileFlight) async throws -> URL {
        let waiter = UUID()
        do {
            let url: URL = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    flight.waiters[waiter] = continuation
                    if Task.isCancelled {
                        cancelWaiter(key, flight: flight, waiter: waiter)
                    } else if flight.waiters.count == 1 {
                        Task { @MainActor in
                            let result = await flight.task.result
                            finishFile(key, flight: flight, result: result)
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in self.cancelWaiter(key, flight: flight, waiter: waiter) }
            }
            try Task.checkCancellation()
            return url
        } catch {
            // A cancellation racing a failed refresh must never select the kept copy.
            try Task.checkCancellation()
            throw error
        }
    }

    private func cancelWaiter(_ key: String, flight: FileFlight, waiter: UUID) {
        guard let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        guard flight.waiters.isEmpty else { return }
        flight.task.cancel()
        if fileFlights[key] === flight { fileFlights[key] = nil }
    }

    private func finishFile(_ key: String, flight: FileFlight, result: Result<URL, Error>) {
        if fileFlights[key] === flight { fileFlights[key] = nil }
        let waiters = flight.waiters.values
        flight.waiters.removeAll()
        for continuation in waiters { continuation.resume(with: result) }
    }

    /// Set once a flight has its download slot (still waiting in line, it goes at once when nobody wants it).
    nonisolated final class FlightStarted: Sendable {
        private let flag = Mutex(false)
        func mark() { flag.withLock { $0 = true } }
        var value: Bool { flag.withLock { $0 } }
    }
    /// How long a started download nobody waits for keeps going.
    static var orphanGrace: Duration = .seconds(10)
    private var inflight: [String: Flight] = [:]
    private var fileFlights: [String: FileFlight] = [:]
    private struct DecodeKey: Hashable {
        let account: String
        let key: String
        let bucket: Int
    }
    private final class DecodeFlight {
        let task: Task<(CGImage, Int, Int), Error>
        var waiters = Set<UUID>()
        init(url: URL, bucket: Int, priority: TaskPriority) {
            task = Task.detached(priority: priority) {
                try Task.checkCancellation()
                guard let (w, h) = PhotoNormalizer.pixelSize(of: url) else { throw MediaLoadError.notImage }
                guard RemoteImagePolicy.withinPixelLimit(w, h) else { throw MediaLoadError.tooLarge }
                try Task.checkCancellation()
                guard let image = PhotoNormalizer.thumbnail(url, maxPixel: bucket) else { throw MediaLoadError.notImage }
                return (image, w, h)
            }
        }
    }
    private var decoding: [DecodeKey: DecodeFlight] = [:]

    private func leaveDecode(_ key: DecodeKey, flight: DecodeFlight, waiter: UUID) {
        guard flight.waiters.remove(waiter) != nil, flight.waiters.isEmpty else { return }
        flight.task.cancel()
        if decoding[key] === flight { decoding[key] = nil }
    }
    private nonisolated let purgeGenerations = Mutex<[String: Int]>([:])
    /// Gateway keys whose original was seeded from a phone copy this run (your sent photos).
    private var seeded: Set<String> = []

    private nonisolated func purgeGeneration(for accountId: String) -> Int {
        purgeGenerations.withLock { $0[accountId] ?? 0 }
    }

    func markSeeded(_ key: String) { seeded.insert(key) }

    func isCurrent(_ store: MediaStore, for accountId: String) -> Bool { stores[accountId] === store }

    func store(for accountId: String) -> MediaStore {
        if let known = stores[accountId] { return known }
        let made = MediaStore(accountId: accountId)
        stores[accountId] = made
        DispatchQueue.global(qos: .utility).async { made.removeStalePartials() }
        return made
    }

    private func limiter(for accountId: String) -> AsyncLimiter {
        if let known = limiters[accountId] { return known }
        let made = AsyncLimiter(limit: 3)
        limiters[accountId] = made
        return made
    }

    private func videoLimiter(for accountId: String) -> AsyncLimiter {
        if let known = videoLimiters[accountId] { return known }
        let made = AsyncLimiter(limit: 2)
        videoLimiters[accountId] = made
        return made
    }

    /// Sign-out: this account's media goes (originals, previews and decoded inline parts: they all live under its
    /// folder), and so does anything the older shared inline folder still holds.
    func purge(accountId: String) {
        purgeGenerations.withLock { $0[accountId, default: 0] += 1 }
        for (key, flight) in inflight where flight.accountId == accountId {
            flight.task.cancel()
            inflight[key] = nil
        }
        for (key, flight) in fileFlights where flight.accountId == accountId {
            flight.task.cancel()
            finishFile(key, flight: flight, result: .failure(CancellationError()))
        }
        for (key, flight) in decoding where key.account == accountId {
            flight.task.cancel()
            decoding[key] = nil
        }
        let prefix = "g|\(accountId)|"
        seeded = seeded.filter { !$0.hasPrefix(prefix) }
        store(for: accountId).retire()
        stores[accountId] = nil
        InlineMediaStore.shared.purge()
        MediaMemoryCache.shared.removeAll()
        VideoThumbnails.shared.clearMemory()
        ArtifactOriginals.shared.purge(accountId: accountId)
    }

    /// Joins (or starts, with `make`) the flight for `key`; the caller's cancellation leaves it, and the last one to
    /// leave cancels it (after `orphanGrace` once it has started).
    private func join(_ key: String, accountId: String, make: (FlightStarted) -> Task<URL, Error>) async throws -> URL {
        let flight: Flight
        if let known = inflight[key] {
            flight = known
        } else {
            let started = FlightStarted()
            flight = Flight(accountId: accountId, task: make(started), started: started)
            inflight[key] = flight
            let task = flight.task, flightId = flight.id
            Task { [weak self] in
                _ = try? await task.value
                if self?.inflight[key]?.id == flightId { self?.inflight[key] = nil }
            }
        }
        let waiter = UUID()
        flight.waiters.insert(waiter)
        let task = flight.task
        defer { leave(key, flight: flight, waiter: waiter) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor in MediaLoader.shared.leave(key, flight: flight, waiter: waiter) }
        }
    }

    private func leave(_ key: String, flight: Flight, waiter: UUID) {
        guard flight.waiters.remove(waiter) != nil, flight.waiters.isEmpty else { return }
        guard flight.started.value else { return drop(key, flight) }
        flight.orphaned += 1
        let grace = Self.orphanGrace, turn = flight.orphaned
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard flight.waiters.isEmpty, flight.orphaned == turn else { return }   // a tile came back for it
            self?.drop(key, flight)
        }
    }

    private func drop(_ key: String, _ flight: Flight) {
        flight.task.cancel()
        if inflight[key]?.id == flight.id { inflight[key] = nil }
    }

    var debugInflight: Int { inflight.count }
    var debugFileFlights: Int { fileFlights.count }
    func debugFileWaiters(path: String, context: MediaContext) -> Int {
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        return fileFlights[key]?.waiters.count ?? 0
    }
    func debugIsSeeded(_ key: String) -> Bool { seeded.contains(key) }

    // MARK: Keys

    /// The media key for an attachment in a chat (nil for one with no bytes to show).
    func key(_ a: MessageAttachment, _ context: MediaContext) -> String? {
        switch a.source {
        case .gateway(let path): return MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        case .inline(let key): return key
        case .remote(let url): return MediaStore.remoteKey(url)
        case .local(let draftId):
            // Seeded under its gateway path once known; until then the phone copy.
            if let path = a.uploadedPath {
                let gateway = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
                if seeded.contains(gateway) { return gateway }
            }
            return "l|" + draftId
        case .tooLarge: return nil
        }
    }

    /// A decoded image already in memory (no flash on reuse).
    func cachedImage(_ a: MessageAttachment, context: MediaContext, maxPixel: Int) -> UIImage? {
        guard let key = key(a, context) else { return nil }
        if let hit = MediaMemoryCache.shared.image(key, bucket: MediaMemoryCache.bucket(maxPixel)) { return hit }
        // Your sent photo: its tile thumbnail was seeded under the gateway key, or still sits under the draft id.
        if case .local(let id) = a.source { return MediaMemoryCache.shared.image("l|" + id, bucket: 256) }
        return nil
    }

    struct Loaded {
        var image: UIImage
        /// The original's displayed pixel size (for write-back, spec §8.3).
        var pixelWidth: Int
        var pixelHeight: Int
    }

    /// Loads and decodes `a` at `maxPixel` (display points × scale). Throws `MediaLoadError`.
    /// `visible`: a tile on screen (or the viewer) — its download goes at high priority; a look-ahead goes low.
    /// `cache`: false for the viewer's big decodes, which its page keeps itself (one 4096 bitmap would evict the chat's tiles).
    func image(_ a: MessageAttachment, context: MediaContext, maxPixel: Int, priority: TaskPriority = .userInitiated,
               visible: Bool = true, cache: Bool = true) async throws -> Loaded {
        guard let key = key(a, context) else { throw MediaLoadError.tooLarge }
        let bucket = MediaMemoryCache.bucket(maxPixel)
        let generation = purgeGeneration(for: context.accountId)
        if cache, let hit = MediaMemoryCache.shared.loaded(key, bucket: bucket) { return hit }
        let url = try await original(a, context: context, visible: visible)
        try Task.checkCancellation()
        guard purgeGeneration(for: context.accountId) == generation else { throw CancellationError() }
        if cache, let hit = MediaMemoryCache.shared.loaded(key, bucket: bucket) { return hit }
        let id = DecodeKey(account: context.accountId, key: key, bucket: bucket)
        let flight = decoding[id] ?? DecodeFlight(url: url, bucket: bucket, priority: priority)
        decoding[id] = flight
        let waiter = UUID()
        flight.waiters.insert(waiter)
        defer { leaveDecode(id, flight: flight, waiter: waiter) }
        let (cg, w, h) = try await withTaskCancellationHandler {
            try await flight.task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.leaveDecode(id, flight: flight, waiter: waiter) }
        }
        try Task.checkCancellation()
        guard purgeGeneration(for: context.accountId) == generation else { throw CancellationError() }
        let image = UIImage(cgImage: cg)
        if cache { MediaMemoryCache.shared.set(image, key: key, bucket: bucket, dimensions: (w, h)) }
        return Loaded(image: image, pixelWidth: w, pixelHeight: h)
    }

    /// The full original on the phone (the viewer, Save, Share): from the store, the phone copy, or downloaded.
    func original(_ a: MessageAttachment, context: MediaContext, visible: Bool = true) async throws -> URL {
        switch a.source {
        case .tooLarge:
            throw MediaLoadError.tooLarge
        case .inline(let key):
            // The account's own folder; the older shared one for parts decoded before it existed.
            for store in [InlineMediaStore.forAccount(context.accountId), InlineMediaStore.shared] {
                if let url = store.cachedURL(forKey: key) { return url }
            }
            throw MediaLoadError.notFound
        case .local(let draftId):
            if let path = a.uploadedPath,
               let seeded = store(for: context.accountId).cachedOriginal(MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)) {
                return seeded
            }
            if let center = AttachmentCenter.existing(context.accountId), let item = center.items[draftId],
               let url = center.staging.url(for: item), FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            if let path = a.uploadedPath { return try await gatewayOriginal(path: path, context: context, visible: visible) }
            throw MediaLoadError.notFound
        case .gateway(let path):
            return try await gatewayOriginal(path: path, context: context, visible: visible)
        case .remote(let url):
            let store = store(for: context.accountId)
            let key = MediaStore.remoteKey(url)
            let hit = await store.lookupOriginal(key)
            try Task.checkCancellation()
            guard stores[context.accountId] === store else { throw CancellationError() }
            if let hit { return hit }
            let accountId = context.accountId
            let purgeGen = purgeGeneration(for: accountId)
            return try await join(key, accountId: accountId) { started in
                started.mark()
                let target = store.partialURL(key)
                return Task.detached(priority: visible ? .userInitiated : .utility) { [self] () async throws -> URL in
                    do {
                        let got = try await RemoteImageFetcher.shared.fetch(url, to: target)
                        if Task.isCancelled || self.purgeGeneration(for: accountId) != purgeGen {
                            try? FileManager.default.removeItem(at: got)
                            throw CancellationError()
                        }
                        guard let adopted = store.adoptDownloaded(got, as: key) else { throw MediaLoadError.unreachable }
                        return adopted
                    } catch let error as RemoteImageError {
                        try? FileManager.default.removeItem(at: target)
                        AppLog.note("media", "remote image fetch refused: \(error)")
                        switch error {
                        case .tooLarge: throw MediaLoadError.tooLarge
                        case .notImage: throw MediaLoadError.notImage
                        case .refused: throw MediaLoadError.forbidden
                        case .failed: throw MediaLoadError.unreachable
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: target)
                        if !(error is CancellationError) { AppLog.swallowed("media", "fetch a remote image", error) }
                        throw error
                    }
                }
            }
        }
    }

    /// The download query (spec §8.2): `session_id` only for a relative path.
    nonisolated static func downloadQuery(path: String, profile: String, sessionId: String?) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "path", value: path)]
        if !profile.isEmpty { query.append(URLQueryItem(name: "profile", value: profile)) }
        if let sessionId, !sessionId.isEmpty, isRelative(path) { query.append(URLQueryItem(name: "session_id", value: sessionId)) }
        return query
    }

    /// Doesn't start with `/`, `~`, `file:` or a drive letter.
    nonisolated static func isRelative(_ path: String) -> Bool {
        if path.hasPrefix("/") || path.hasPrefix("~") || path.lowercased().hasPrefix("file:") || path.hasPrefix("\\\\") { return false }
        if path.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil { return false }
        return true
    }

    private func gatewayOriginal(path: String, context: MediaContext, visible: Bool) async throws -> URL {
        #if DEBUG
        if context.accountId == MediaContext.demoAccount { return URL(fileURLWithPath: path) }   // -HQDemoPhotos: this Mac's file
        #endif
        let store = store(for: context.accountId)
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        let hit = await store.lookupOriginal(key)
        try Task.checkCancellation()
        guard stores[context.accountId] === store else { throw CancellationError() }
        if let hit { return hit }
        if inflight[key] == nil, !(AttachmentCenter.existing(context.accountId)?.client is GatewayFileTransfers) {
            throw MediaLoadError.unavailable
        }
        let accountId = context.accountId
        let purgeGen = purgeGeneration(for: accountId)
        return try await join(key, accountId: accountId) { started in
            let client = AttachmentCenter.existing(accountId)?.client as? GatewayFileTransfers
            let limiter = limiter(for: accountId)
            let query = Self.downloadQuery(path: path, profile: context.profile, sessionId: context.storedSessionId)
            let partial = store.partialURL(key)
            let priority = visible ? URLSessionTask.highPriority : URLSessionTask.lowPriority
            // Off the main thread (the store's moves are file work); cancelled by its flight, never by the caller.
            return Task.detached(priority: visible ? .userInitiated : .utility) { [self] () async throws -> URL in
                guard let client else { throw MediaLoadError.unavailable }
                // Waiting for one of the account's 3 slots; a load nobody wants any more leaves the line.
                try await limiter.acquire()
                defer { Task { await limiter.release() } }
                started.mark()
                var retried = false
                while true {
                    do {
                        try Task.checkCancellation()
                        _ = try await client.download("/api/fs/download", query: query, to: partial, ceiling: MediaLoader.imageCeiling,
                                                      priority: priority, progress: nil)
                        break
                    } catch {
                        try? FileManager.default.removeItem(at: partial)     // a cancelled partial file never stays
                        if error is CancellationError || Task.isCancelled { throw CancellationError() }
                        // [reconnect] Right after app-active the network may not be up yet: the bulk session fails at once
                        // (no waitsForConnectivity). One retry ~400 ms later usually lands; server errors never retry.
                        if !retried, MediaLoader.retriesOnce(error) {
                            retried = true
                            AppLog.trace("media", "image download not ready yet; retrying once")
                            try await Task.sleep(for: MediaLoader.notReadyRetryDelay)
                            continue
                        }
                        let mapped = MediaLoader.map(error)
                        if mapped == .unreachable { AppLog.swallowed("media", "download a gateway image", error) }
                        throw mapped
                    }
                }
                if Task.isCancelled || self.purgeGeneration(for: accountId) != purgeGen {
                    try? FileManager.default.removeItem(at: partial)
                    throw CancellationError()
                }
                guard let adopted = store.adoptDownloaded(partial, as: key) else { throw MediaLoadError.unreachable }
                return adopted
            }
        }
    }

    // MARK: Files (Quick Look, spec §10)

    /// The file behind a path, downloaded (512 MB ceiling) into the media store, with progress under `progressKey`.
    /// `fresh` downloads again even when a copy is kept (a page a bot rewrites in place), and falls back to the copy
    /// when the download fails, unless `keptOnFailure` is false: a caller already showing the copy (an opened tile) wants
    /// the failure, to say the copy may be old.
    func file(path: String, name: String, context: MediaContext, progressKey: String, fresh: Bool = false,
              keptOnFailure: Bool = true) async throws -> URL {
        let name = MediaStore.fileName(name, path: path)
        #if DEBUG
        if context.accountId == MediaContext.demoAccount {   // -HQDemoPage: this Mac's file, or a local server's (the Mac app's sandbox)
            guard path.hasPrefix("http"), let remote = URL(string: path) else { return URL(fileURLWithPath: path) }
            let (data, _) = try await URLSession.shared.data(from: remote)
            let local = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: remote.lastPathComponent)
            try data.write(to: local)
            return local
        }
        #endif
        let store = store(for: context.accountId)
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        let keptFile = await store.lookupFile(key, name: name)
        try Task.checkCancellation()
        guard stores[context.accountId] === store else { throw CancellationError() }
        if fresh, let kept = keptFile {
            do {
                return try await download(path: path, name: name, context: context, progressKey: progressKey, key: key, store: store)
            } catch is CancellationError {
                throw CancellationError()
            } catch where !keptOnFailure {
                throw error
            } catch {
                AppLog.swallowed("media", "fresh download of a kept file, using the kept copy", error)
                return kept
            }
        }
        if let keptFile { return keptFile }
        return try await download(path: path, name: name, context: context, progressKey: progressKey, key: key, store: store)
    }

    private func download(path: String, name: String, context: MediaContext, progressKey: String, key: String,
                          store: MediaStore, speculative: Bool = false) async throws -> URL {
        let existing = fileFlights[key]
        if let existing, speculative || !existing.speculative {
            return try await waitForFile(key, flight: existing)
        }
        guard let client = AttachmentCenter.existing(context.accountId)?.client as? GatewayFileTransfers else { throw MediaLoadError.unavailable }
        // A task's transport ceiling cannot change in place. Publish the replacement
        // before suspending, then drain the old writer before starting the new one.
        let previous = existing?.task
        previous?.cancel()
        let query = Self.downloadQuery(path: path, profile: context.profile, sessionId: context.storedSessionId)
        let accountId = context.accountId
        let purgeGen = purgeGeneration(for: accountId)
        let limiter = speculative ? videoLimiter(for: accountId) : nil
        let task = Task.detached(priority: speculative ? .utility : .userInitiated) { [self] () async throws -> URL in
            if let previous, let finished = try? await previous.value { return finished }
            try Task.checkCancellation()
            try await limiter?.acquire()
            defer {
                if let limiter { Task { await limiter.release() } }
                TransferProgressCenter.finish(progressKey)
            }
            let partial = store.partialURL(key)
            do {
                try Task.checkCancellation()
                _ = try await client.download("/api/fs/download", query: query, to: partial,
                                              ceiling: speculative ? Self.videoPrefetchCeiling : Self.fileCeiling,
                                              priority: speculative ? URLSessionTask.lowPriority : URLSessionTask.highPriority,
                                              progress: { got, expected in TransferProgressCenter.report(progressKey, sent: got, total: expected) })
            } catch {
                try? FileManager.default.removeItem(at: partial)
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                let mapped = Self.map(error)
                if mapped == .unreachable { AppLog.swallowed("media", "download a gateway file", error) }
                throw mapped
            }
            if Task.isCancelled || self.purgeGeneration(for: accountId) != purgeGen {
                try? FileManager.default.removeItem(at: partial)
                throw CancellationError()
            }
            let adopted = store.adoptDownloadedFile(partial, as: key, name: name)
            guard !Task.isCancelled, self.purgeGeneration(for: accountId) == purgeGen else { throw CancellationError() }
            guard let adopted else { throw MediaLoadError.unreachable }
            return adopted
        }
        let flight = FileFlight(accountId: accountId, speculative: speculative, task: task)
        fileFlights[key] = flight
        return try await waitForFile(key, flight: flight)
    }

    /// The cached file on disk for `path`, if already downloaded (synchronous; no network).
    func cachedFile(path: String, name: String, context: MediaContext) -> URL? {
        let name = MediaStore.fileName(name, path: path)
        #if DEBUG
        if context.accountId == MediaContext.demoAccount, !path.hasPrefix("http") {
            let local = URL(fileURLWithPath: path)
            return FileManager.default.fileExists(atPath: local.path) ? local : nil
        }
        #endif
        let store = store(for: context.accountId)
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        return store.cachedFile(key, name: name)
    }

    /// Background prefetch for an inline video card (capped at `videoPrefetchCeiling` so giant recordings wait for a tap).
    func prefetchVideo(path: String, name: String, context: MediaContext, progressKey: String? = nil) async throws -> URL {
        let name = MediaStore.fileName(name, path: path)
        #if DEBUG
        if context.accountId == MediaContext.demoAccount, !path.hasPrefix("http") {
            return URL(fileURLWithPath: path)
        }
        #endif
        let store = store(for: context.accountId)
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        let hit = await store.lookupFile(key, name: name)
        try Task.checkCancellation()
        guard stores[context.accountId] === store else { throw CancellationError() }
        if let hit { return hit }
        return try await download(path: path, name: name, context: context,
                                  progressKey: progressKey ?? FilePreviewPresenter.progressKey(path),
                                  key: key, store: store, speculative: true)
    }

    /// The wait before the one retry of a download that failed because the network wasn't up.
    nonisolated static let notReadyRetryDelay: Duration = .milliseconds(400)

    /// A raw "no network yet" failure, worth one quick retry. Gated on the URLError, never on the mapped
    /// `.unreachable`: HTTP 5xx maps there too and must not double requests.
    nonisolated static func retriesOnce(_ error: any Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .dataNotAllowed].contains(code)
    }

    nonisolated static func map(_ error: any Error) -> MediaLoadError {
        if let mapped = error as? MediaLoadError { return mapped }
        if let http = error as? HTTPError {
            switch http.status {
            case 404: return .notFound
            case 403: return .forbidden
            case 400, 409: return .notFound
            default: return .unreachable
            }
        }
        if let failure = error as? GatewayFailure, failure == .responseTooLarge { return .tooLarge }
        return .unreachable
    }

    // MARK: Seam for other streams (spec §13.4: activity cards)

    /// A gateway image at `maxPixel`: `sessionId` is used only for relative paths.
    static func image(path: String, profile: String, sessionId: String?, accountId: String, maxPixel: Int) async throws -> UIImage {
        let attachment = MessageAttachment(kind: .image, source: .gateway(path: path), name: MediaKinds.name(ofPath: path, image: true))
        return try await shared.image(attachment, context: MediaContext(accountId: accountId, profile: profile, storedSessionId: sessionId),
                                      maxPixel: maxPixel).image
    }

    /// [load-cache] The same picture's original on the phone (kept in the store, else downloaded): the activity cards'
    /// full-size viewer.
    static func original(path: String, profile: String, sessionId: String?, accountId: String) async throws -> URL {
        let attachment = MessageAttachment(kind: .image, source: .gateway(path: path), name: MediaKinds.name(ofPath: path, image: true))
        return try await shared.original(attachment, context: MediaContext(accountId: accountId, profile: profile, storedSessionId: sessionId))
    }
}
