import CryptoKit
import UIKit
import WebKit

// The picture a page card shows in a reply (`PageCardView`): the bot's HTML page drawn off screen with its scripts, then
// photographed. The desktop runs the page live in the reply; a picture keeps a chat scrolling smoothly, and a tap opens
// the live page (`HTMLPageSheet`). One page draws at a time. Pictures are kept in memory per page, chat look and
// generation: a chat's turn ending (`turnEnded`) starts a new generation for its pages, since a bot answers a page's
// button by rewriting the file.
// [tiles-v2] Content-hash gating skips WebKit re-renders when the downloaded HTML bytes haven't changed, warm off-screen
// WKWebViews are reused per color scheme instead of spawning a fresh WebContent process per snapshot, and pages can
// signal early completion via `window.hermes.ready()` or `<html data-hq-ready>` instead of waiting the full 700 ms.

@MainActor final class PageSnapshots: NSObject {
    static let shared = PageSnapshots()

    nonisolated enum Priority: Int, Comparable, Sendable {
        case background = 0
        case foreground = 1

        static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    enum SnapshotResult {
        case image(UIImage)
        case failed
        case cancelled
    }

    /// Posted when a chat's turn ends; `object` is the chat's `MediaContext` (boxed). Open pages reload, pictures redraw.
    static let turnEnded = Notification.Name("hq.page.turnEnded")
    /// Posted when a page's title is read for the first time or has changed (`head`).
    static let headLearnt = Notification.Name("hq.page.headLearnt")

    /// The width a page is drawn at: a phone's column, so a page laid out for a phone pictures as it will open.
    static let drawWidth: CGFloat = 390
    /// The most of a page pictured (in page points): a little more than the card shows at its widest.
    static let pictureHeight: CGFloat = 300
    /// The height a page is drawn at (a phone's screen).
    static let drawHeight: CGFloat = 844
    /// The window a page is drawn in. A chat's card draws it a phone's screen tall; a pinned page's tile draws it the
    /// tile's shape, so a page made to fill its window (a widget in "100vw"/"100vh") lays out as the tile and pictures
    /// whole (owner 2026-11-02: a pinned dashboard.html drew phone-tall, its top third shrunk into a square tile).
    enum Shape: Hashable, Sendable {
        case phone
        /// A tile's or card's picture, this many times as wide as it is high (kept to a twentieth, so near shapes share
        /// a picture).
        case box(aspect: Double)
        /// A Grid tile's own size in points: the page lays out at the size it shows, as a Home Screen widget does, so
        /// "14px" reads as 14 pt in the tile (owner 2026-11-03: a Small tile drawn 390 wide showed its words at 45%).
        /// Kept to 5 pt, so near sizes share a picture. `zoom` (percent): the page drawn at the app's own scale (UI Scale ×
        /// the Mac's 115–130 %), so its "14px" grows as the app's text does (owner 2026-11-10, the Mac's Tiles: "our
        /// proportions are different", only Large tiles were easy to see).
        case frame(width: Int, height: Int, zoom: Int = 100)

        static func tile(width: CGFloat, height: CGFloat) -> Shape {
            guard width > 0, height > 0 else { return .box(aspect: 1) }
            return .box(aspect: max(0.4, min(3, (Double(width / height) * 20).rounded() / 20)))
        }

        static func frame(width: CGFloat, height: CGFloat, zoom: CGFloat = 1) -> Shape {
            func step(_ v: CGFloat) -> Int { Int((max(60, min(1600, v)) / 5).rounded()) * 5 }
            guard width > 0, height > 0 else { return .box(aspect: 1) }
            return .frame(width: step(width), height: step(height), zoom: Int((max(0.5, min(3, zoom)) * 20).rounded()) * 5)
        }

        /// The page's zoom in this shape (1 but in a zoomed Grid tile).
        var zoom: CGFloat {
            if case .frame(_, _, let zoom) = self { CGFloat(zoom) / 100 } else { 1 }
        }

        var size: CGSize {
            switch self {
            case .phone: CGSize(width: drawWidth, height: drawHeight)
            case .box(let aspect): CGSize(width: drawWidth, height: (drawWidth / aspect).rounded())
            case .frame(let width, let height, _): CGSize(width: width, height: height)
            }
        }

        var key: String {
            switch self {
            case .phone: "phone"
            case .box(let aspect): String(format: "box%.2f", aspect)
            case .frame(let width, let height, let zoom): "frame\(width)x\(height)" + (zoom == 100 ? "" : "z\(zoom)")
            }
        }
    }
    /// Ceiling for how long a page's scripts get after it loads before the picture is taken (unless `hermes.ready()` fires sooner).
    private static let settle: Duration = .milliseconds(700)
    /// Short paint grace after a page signals `hermes.ready()` / `data-hq-ready`.
    private static let readyMargin: Duration = .milliseconds(40)
    /// Quiet period without DOM mutations before snapshotting a scripted page with no canvas or finite animations.
    private static let scriptQuiet: Double = 150
    /// Bounded pool of off-screen WebViews rendering tile snapshots in parallel.
    private static var maxWorkers: Int {
        #if targetEnvironment(macCatalyst)
        4
        #else
        if PowerState.shared.saving { return 1 }
        return UIDevice.current.userInterfaceIdiom == .phone ? 2 : 3
        #endif
    }

    struct Ticket {
        let context: MediaContext
        let key: String
        let generation: Int
        let incarnation: UUID?
        let sequence: UInt64

        private var namespace: String { key + "|" + (incarnation?.uuidString ?? "") }
        func pictureKey(_ theme: String, _ shape: Shape) -> String { namespace + "|" + theme + "|" + shape.key }
    }

    enum ReadResult {
        case network(URL), kept(URL), missing, failed
        var url: URL? {
            switch self {
            case .network(let url), .kept(let url): url
            case .missing, .failed: nil
            }
        }
    }

    private var sequence: UInt64 = 0
    private var published: [String: UInt64] = [:]
    private var incarnations: [String: UUID] = [:]
    private let lastGood = NSCache<NSString, UIImage>()

    private struct SnapshotJob {
        let page: Ticket
        let key: String
        let contentKey: String?
        let url: URL
        let dark: Bool
        let themeKey: String
        let prelude: String
        let shape: Shape
        var priority: Priority
        var cancelOnModeChange: Bool
    }

    private let cache = NSCache<NSString, UIImage>()
    /// [tiles-v2] Rendered pictures keyed by `<sha256>|<themeKey>|<shape.key>` so unchanged HTML bytes skip WebKit.
    private let contentCache = NSCache<NSString, UIImage>()
    /// [tiles-v2] Last SHA-256 hash observed for each page (`headKey`).
    private var fileHashes: [String: String] = [:]
    /// Generation at which each page file was already fetched fresh from the gateway (`headKey`).
    private var freshReadAt: [String: Int] = [:]
    /// Reusable off-screen WebView workers.
    private var workers: [SnapshotWorker] = []
    /// [battery] Releases idle off-screen snapshot WebViews 20 s after the queue drains so WebContent processes don't stay alive.
    private var idleDropTask: Task<Void, Never>?
    private var generations: [MediaContext: Int] = [:]
    private var waiting: [String: [(SnapshotResult) -> Void]] = [:]
    private var waitingMeta: [String: (request: UUID, context: MediaContext, themeKey: String, priority: Priority, cancelOnModeChange: Bool)] = [:]
    /// Pages read and waiting to be drawn; foreground jobs run ahead of background pre-warming/widget jobs.
    private var queue: [SnapshotJob] = []
    private var inFlightKeys: Set<String> = []
    /// [tiles] Each page's title and job, as its last read said (`TileNames.head`), by account, bot, session and path.
    private var heads: [String: TileNames.Head] = [:]
    /// [tiles] Pages whose last read said the file is gone (`MediaLoadError.notFound`), by account, bot and path: a tile
    /// over one wears the failed mark instead of a grey chart that looked like one still drawing (Mac pass 2026-11-14).
    private var gone: Set<String> = []
    /// How long a page gets to load before it is pictured as not drawable.
    private static let loadLimit: Duration = .seconds(5)

    override private init() {
        super.init()
        lastGood.countLimit = 48
        lastGood.totalCostLimit = 32 << 20
        cache.countLimit = 64
        cache.totalCostLimit = 48 << 20
        contentCache.countLimit = 96
        contentCache.totalCostLimit = 64 << 20
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dropWarmWebs()
                self?.trimMetadata()
            }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropWarmWebs() }
        }
        center.addObserver(forName: AppVisibility.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if AppVisibility.shared.isOccludedOrAway { self?.dropWarmWebs() }
            }
        }
        center.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelStaleThemeRequests() }
        }
    }

    private func trimMetadata() {
        let cap = 512
        if fileHashes.count > cap { fileHashes.removeAll(keepingCapacity: true) }
        if freshReadAt.count > cap { freshReadAt.removeAll(keepingCapacity: true) }
        if heads.count > cap { heads.removeAll(keepingCapacity: true) }
        // Tombstones and generation fences are not disposable: resetting either can revive stale work.
        if published.count > cap { published = published.filter { heads[$0.key] != nil || gone.contains($0.key) } }
    }

    private func dropWarmWebs() {
        idleDropTask?.cancel()
        idleDropTask = nil
        for worker in workers where worker.busy { worker.dropWhenIdle = true }
        let idle = workers.filter { !$0.busy }
        workers.removeAll { !$0.busy }
        for worker in idle { worker.teardown() }
    }

    private func scheduleIdleDropIfDone() {
        guard queue.isEmpty, !workers.contains(where: \.busy), !workers.isEmpty else { return }
        idleDropTask?.cancel()
        idleDropTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20), tolerance: .seconds(4))
            guard !Task.isCancelled, let self, self.queue.isEmpty, !self.workers.contains(where: \.busy) else { return }
            self.dropWarmWebs()
        }
    }

    private func storeCache(_ image: UIImage, forKey key: String, in target: NSCache<NSString, UIImage>) {
        let pixels = image.size.width * image.size.height * image.scale * image.scale
        target.setObject(image, forKey: key as NSString, cost: max(1, Int(pixels * 4)))
    }

    static func traits(dark: Bool, highContrast: Bool = false) -> UITraitCollection {
        HTMLPageSheet.pageTraits(dark: dark, highContrast: highContrast)
    }

    static func themeKey(dark: Bool, highContrast: Bool = false) -> String {
        HTMLPageSheet.themeKey(traits(dark: dark, highContrast: highContrast))
    }

    static func themeKey(traits: UITraitCollection) -> String {
        HTMLPageSheet.themeKey(traits)
    }

    private static func validThemeKeys() -> Set<String> {
        var keys = Set<String>()
        for dark in [false, true] {
            for high in [false, true] {
                keys.insert(themeKey(dark: dark, highContrast: high))
            }
        }
        return keys
    }

    /// [tiles-v2] SHA-256 digest of a local file's bytes (pure, used for content-hash snapshot gating).
    nonisolated static func contentHash(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return contentHash(data)
    }

    nonisolated static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// [tiles-v2] Last SHA-256 content hash seen for `path` in `context`.
    func lastHash(path: String, context: MediaContext) -> String? {
        fileHashes[Self.headKey(path, context)]
    }

    /// [battery] Fetches the page file once per generation and hashes it off `@MainActor` so callers like
    /// `TileWidgetWriter` can skip off-screen `WKWebView` rendering entirely when HTML bytes are unchanged.
    func freshenAndHash(path: String, name: String, context: MediaContext) async -> String? {
        let page = ticket(path, context)
        let url: URL?
        if freshReadAt[page.key] == page.generation, let local = Self.cachedLocalFile(path: path, name: name, context: context) {
            url = local
        } else {
            let result = await Self.read(path: path, name: name, context: context)
            let head = await preparedHead(result, ticket: page)
            guard !Task.isCancelled, publish(result, ticket: page, prepared: head) else { return nil }
            url = result.url
        }
        guard let url else { return nil }
        let hash = await Task.detached(priority: .utility) { Self.contentHash(of: url) }.value
        guard !Task.isCancelled, current(page), !gone.contains(page.key),
              page.sequence >= published[page.key, default: 0] else { return nil }
        if let hash { fileHashes[page.key] = hash }
        return hash
    }

    /// A chat's turn ended: its pages may have changed.
    static func noteTurnEnded(_ context: MediaContext) {
        shared.freshen(context)
        NotificationCenter.default.post(name: turnEnded, object: ContextBox(context))
    }

    func key(path: String, context: MediaContext, dark: Bool, highContrast: Bool = false, shape: Shape = .phone) -> String {
        key(path: path, context: context, traits: Self.traits(dark: dark, highContrast: highContrast), shape: shape)
    }

    func key(path: String, context: MediaContext, traits: UITraitCollection, shape: Shape = .phone) -> String {
        let page = Self.headKey(path, context)
        return "\(page)|\(incarnations[page]?.uuidString ?? "")|\(generation(context))|\(Self.themeKey(traits: traits))"
            + (shape == .phone ? "" : "|" + shape.key)
    }

    /// The chat's page generation this run (0 until a turn of it ends).
    func generation(_ context: MediaContext) -> Int { generations[context] ?? 0 }

    /// [tile-widgets] A new generation for `context` alone, told to nobody: the Home Screen widgets' own context
    /// (`TileWidgetWriter`) reads its pages again without redrawing the chats' cards or the Tiles page.
    func freshen(_ context: MediaContext) {
        generations[context, default: 0] += 1
        let obsolete = Set(waitingMeta.compactMap { $0.value.context == context ? $0.key : nil })
        guard !obsolete.isEmpty else { return }
        queue.removeAll { obsolete.contains($0.key) }
        // Remove before calling out: a cell can synchronously ask for the new generation.
        // In-flight WebKit draws may finish, but must not replace the tile's kept picture.
        for key in obsolete {
            waitingMeta.removeValue(forKey: key)
            for callback in waiting.removeValue(forKey: key) ?? [] { callback(.cancelled) }
        }
        drainQueue()
    }

    /// [tile-widgets] A foreground page is drawing or waiting to: the widgets' pictures wait their turn behind the screen's.
    var isBusy: Bool {
        workers.contains(where: { $0.busy && $0.runningPriority == .foreground })
            || queue.contains(where: { $0.priority == .foreground })
    }

    func cached(path: String, context: MediaContext, dark: Bool, highContrast: Bool = false, shape: Shape = .phone) -> UIImage? {
        cached(path: path, context: context, traits: Self.traits(dark: dark, highContrast: highContrast), shape: shape)
    }

    func cached(path: String, context: MediaContext, traits: UITraitCollection, shape: Shape = .phone) -> UIImage? {
        cache.object(forKey: key(path: path, context: context, traits: traits, shape: shape) as NSString)
    }

    /// [tiles] What the page's head said when it was last read for a picture (nil before then).
    func head(path: String, context: MediaContext) -> TileNames.Head? { heads[Self.headKey(path, context)] }

    /// [tiles] The page's last read said it isn't on the gateway any more.
    func isGone(path: String, context: MediaContext) -> Bool { gone.contains(Self.headKey(path, context)) }

    private static func headKey(_ path: String, _ context: MediaContext) -> String {
        // Account ids themselves contain pipes. Length-prefix each component to avoid aliasing.
        [context.accountId, context.profile, context.storedSessionId.map { "+" + $0 } ?? "-", path]
            .map { "\($0.utf8.count):\($0)" }.joined()
    }

    func ticket(_ path: String, _ context: MediaContext) -> Ticket {
        sequence &+= 1
        let key = Self.headKey(path, context)
        return Ticket(context: context, key: key, generation: generation(context), incarnation: incarnations[key], sequence: sequence)
    }

    private func current(_ page: Ticket) -> Bool {
        generation(page.context) == page.generation && incarnations[page.key] == page.incarnation
    }

    func remember(_ image: UIImage, page: Ticket, theme: String, shape: Shape) {
        guard current(page), !gone.contains(page.key) else { return }
        storeCache(image, forKey: page.pictureKey(theme, shape), in: lastGood)
    }

    func fallback(_ page: Ticket, theme: String, shape: Shape) -> UIImage? {
        guard current(page), !gone.contains(page.key) else { return nil }
        return lastGood.object(forKey: page.pictureKey(theme, shape) as NSString)
    }

    // Only the caller knows whether its waiter is still registered. Check that before publishing.
    func publish(_ result: ReadResult, ticket page: Ticket, prepared head: TileNames.Head? = nil) -> Bool {
        guard current(page) else { return false }
        let key = page.key
        switch result {
        case .failed: return true
        case .kept(let url):
            guard !gone.contains(key) else { return false }
            if heads[key] == nil { learnHead(head ?? Self.readHead(url), key: key) }
            return true
        case .network, .missing: break
        }
        guard page.sequence >= published[key, default: 0] else {
            // Parallel shapes can share a successful download. Don't roll metadata back.
            if case .network = result { return !gone.contains(key) }
            return false
        }
        published[key] = page.sequence
        if case .network(let url) = result {
            freshReadAt[key] = page.generation
            gone.remove(key)
            learnHead(head ?? Self.readHead(url), key: key)
        } else {
            gone.insert(key)
            // Retire every shape/theme, including draws already handed to a worker.
            incarnations[key] = UUID()
            heads[key] = nil
            fileHashes[key] = nil
            freshReadAt[key] = nil
        }
        return true
    }

    private func preparedHead(_ result: ReadResult, ticket page: Ticket) async -> TileNames.Head? {
        guard current(page), let url = result.url else { return nil }
        if case .kept = result, heads[page.key] != nil { return nil }
        return await Task.detached(priority: .utility) { Self.readHead(url) }.value
    }

    private func learnHead(_ head: TileNames.Head, key: String) {
        let learnt = heads[key]?.title != head.title
        heads[key] = head
        if learnt { NotificationCenter.default.post(name: Self.headLearnt, object: nil) }
    }

    nonisolated private static func readHead(_ url: URL) -> TileNames.Head {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return TileNames.Head() }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 64_000)) ?? Data()
        return TileNames.head(String(decoding: data, as: UTF8.self))
    }

    private static func cachedLocalFile(path: String, name: String, context: MediaContext) -> URL? {
        #if DEBUG
        if context.accountId == MediaContext.demoAccount {
            guard !path.hasPrefix("http") else {
                guard let remote = URL(string: path) else { return nil }
                let local = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: remote.lastPathComponent)
                return FileManager.default.fileExists(atPath: local.path) ? local : nil
            }
            let local = URL(fileURLWithPath: path)
            return FileManager.default.fileExists(atPath: local.path) ? local : nil
        }
        #endif
        let store = MediaLoader.shared.store(for: context.accountId)
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        let fileName = MediaStore.fileName(name, path: path)
        return store.cachedFile(key, name: fileName)
    }

    /// Cancels queued and downloading jobs whose theme key is no longer valid after `Theme.didChange`.
    private func cancelStaleThemeRequests() {
        let valid = Self.validThemeKeys()
        var cancelledKeys: [String] = []
        queue.removeAll { job in
            guard !valid.contains(job.themeKey) else { return false }
            cancelledKeys.append(job.key)
            return true
        }
        for (k, meta) in waitingMeta where !valid.contains(meta.themeKey) && !inFlightKeys.contains(k) {
            if !cancelledKeys.contains(k) { cancelledKeys.append(k) }
        }
        for k in cancelledKeys where !inFlightKeys.contains(k) {
            waitingMeta.removeValue(forKey: k)
            for callback in waiting.removeValue(forKey: k) ?? [] { callback(.cancelled) }
        }
    }

    /// Cancels queued/downloading opposite-mode pre-warming jobs when the user switches appearance or leaves the page.
    func cancelPrewarm() {
        var cancelledKeys: [String] = []
        queue.removeAll { job in
            guard job.cancelOnModeChange else { return false }
            cancelledKeys.append(job.key)
            return true
        }
        for (k, meta) in waitingMeta where meta.cancelOnModeChange && !inFlightKeys.contains(k) {
            if !cancelledKeys.contains(k) { cancelledKeys.append(k) }
        }
        for k in cancelledKeys where !inFlightKeys.contains(k) {
            waitingMeta.removeValue(forKey: k)
            for callback in waiting.removeValue(forKey: k) ?? [] { callback(.cancelled) }
        }
    }

    /// The page's picture (nil when it can't be read or drawn). Calls back on the main actor.
    func picture(path: String, name: String, context: MediaContext, dark: Bool, highContrast: Bool = false, shape: Shape = .phone,
                 priority: Priority = .foreground, done: @escaping (UIImage?) -> Void) {
        picture(path: path, name: name, context: context, traits: Self.traits(dark: dark, highContrast: highContrast), shape: shape,
                priority: priority, done: done)
    }

    func picture(path: String, name: String, context: MediaContext, traits: UITraitCollection, shape: Shape = .phone,
                 priority: Priority = .foreground, done: @escaping (UIImage?) -> Void) {
        pictureResult(path: path, name: name, context: context, traits: traits, shape: shape, priority: priority) { result in
            switch result {
            case .image(let image): done(image)
            case .failed, .cancelled: done(nil)
            }
        }
    }

    /// Draws or returns a cached page snapshot, distinguishing failure from cancellation due to rapid theme/mode changes.
    func pictureResult(path: String, name: String, context: MediaContext, traits: UITraitCollection, shape: Shape = .phone,
                       priority: Priority = .foreground, localOnly: Bool = false, cancelOnModeChange: Bool = false,
                       done: @escaping (SnapshotResult) -> Void) {
        let dark = traits.userInterfaceStyle == .dark
        let theme = Self.themeKey(traits: traits)
        let k = key(path: path, context: context, traits: traits, shape: shape)
        if let hit = cache.object(forKey: k as NSString) { done(.image(hit)); return }
        if waiting[k] != nil {
            waiting[k]?.append(done)
            if priority == .foreground {
                waitingMeta[k]?.cancelOnModeChange = false
                waitingMeta[k]?.priority = .foreground
                for index in queue.indices where queue[index].key == k {
                    queue[index].priority = .foreground
                    queue[index].cancelOnModeChange = false
                }
            }
            return
        }

        let prelude = HTMLPageSheet.prelude(traits, talks: false)
        let page = ticket(path, context)
        let request = UUID()
        waiting[k] = [done]
        waitingMeta[k] = (request, context, theme, priority, cancelOnModeChange)
        // Download in parallel; only drawing waits for a worker. A cancelled prewarm may be
        // replaced under the very same key, so key membership alone cannot authorize a write.
        Task { [weak self] in
            guard let self, self.waitingMeta[k]?.request == request else { return }
            let result: ReadResult
            if !self.gone.contains(page.key), self.freshReadAt[page.key] == page.generation || localOnly,
               let local = Self.cachedLocalFile(path: path, name: name, context: context) {
                result = .kept(local)
            } else if localOnly {
                self.complete(k, .cancelled)
                return
            } else {
                result = await Self.read(path: path, name: name, context: context)
            }
            guard self.waitingMeta[k]?.request == request else { return }
            let head = await self.preparedHead(result, ticket: page)
            guard self.waitingMeta[k]?.request == request else { return }
            guard self.publish(result, ticket: page, prepared: head) else {
                self.complete(k, .cancelled)
                return
            }
            // Learning a title posts a synchronous notification; it can invalidate this waiter.
            guard self.waitingMeta[k]?.request == request else { return }
            guard let url = result.url else {
                let previous = self.fallback(page, theme: theme, shape: shape)
                self.complete(k, previous.map(SnapshotResult.image) ?? .failed)
                return
            }
            let hash = await Task.detached(priority: .utility) { Self.contentHash(of: url) }.value
            guard let meta = self.waitingMeta[k], meta.request == request else { return }
            guard self.current(page), !self.gone.contains(page.key) else {
                self.complete(k, .cancelled)
                return
            }
            if let hash, page.sequence >= self.published[page.key, default: 0] { self.fileHashes[page.key] = hash }
            let contentKey = hash.map { page.pictureKey(theme, shape) + "|" + $0 }
            if let contentKey, let hit = self.contentCache.object(forKey: contentKey as NSString) {
                self.storeCache(hit, forKey: k, in: self.cache)
                self.remember(hit, page: page, theme: theme, shape: shape)
                self.complete(k, .image(hit))
                return
            }
            self.enqueue(SnapshotJob(page: page, key: k, contentKey: contentKey, url: url, dark: dark, themeKey: theme,
                                     prelude: prelude, shape: shape, priority: meta.priority, cancelOnModeChange: meta.cancelOnModeChange))
        }
    }

    private func complete(_ key: String, _ result: SnapshotResult) {
        waitingMeta.removeValue(forKey: key)
        for callback in waiting.removeValue(forKey: key) ?? [] { callback(result) }
    }

    private func enqueue(_ job: SnapshotJob) {
        if let existing = queue.firstIndex(where: { $0.key == job.key }) {
            if job.priority > queue[existing].priority { queue[existing].priority = job.priority }
            if !job.cancelOnModeChange { queue[existing].cancelOnModeChange = false }
        } else {
            queue.append(job)
        }
        drainQueue()
    }

    /// No cache mutations here: a new generation can start during the download.
    private static func read(path: String, name: String, context: MediaContext) async -> ReadResult {
        do {
            let url = try await MediaLoader.shared.file(path: path, name: name, context: context,
                                                       progressKey: "page|" + path, fresh: true, keptOnFailure: false)
            return .network(url)
        } catch {
            AppLog.swallowed("chatui", "page card download", error)
            if error as? MediaLoadError == .notFound { return .missing }
            guard !(error is CancellationError), let url = cachedLocalFile(path: path, name: name, context: context) else {
                return .failed
            }
            return .kept(url)
        }
    }

    private func nextJobIndex() -> Int? {
        if let fg = queue.firstIndex(where: { $0.priority == .foreground }) { return fg }
        let backgroundRunning = workers.contains(where: { $0.busy && $0.runningPriority == .background })
        guard !backgroundRunning else { return nil }
        return queue.firstIndex(where: { $0.priority == .background })
    }

    private func worker(for job: SnapshotJob) -> SnapshotWorker? {
        if let exact = workers.first(where: { !$0.busy && $0.themeKey == job.themeKey && $0.dark == job.dark }) {
            return exact
        }
        if let idle = workers.first(where: { !$0.busy }) {
            idle.reconfigureIfNeeded(dark: job.dark, themeKey: job.themeKey, prelude: job.prelude)
            return idle
        }
        guard workers.count < Self.maxWorkers else { return nil }
        let created = SnapshotWorker(dark: job.dark, themeKey: job.themeKey, prelude: job.prelude)
        created.onTerminate = { [weak self] worker in
            self?.workers.removeAll { $0 === worker }
        }
        workers.append(created)
        return created
    }

    private func drainQueue() {
        idleDropTask?.cancel()
        idleDropTask = nil
        while let jobIndex = nextJobIndex(), let worker = worker(for: queue[jobIndex]) {
            let job = queue.remove(at: jobIndex)
            worker.busy = true
            worker.runningPriority = job.priority
            inFlightKeys.insert(job.key)
            Task { [weak self] in
                let image = await worker.draw(job.url, shape: job.shape)
                worker.busy = false
                guard let self else { return }
                self.inFlightKeys.remove(job.key)
                if worker.dropWhenIdle {
                    self.workers.removeAll { $0 === worker }
                    worker.teardown()
                }
                if self.waiting[job.key] != nil, self.current(job.page), !self.gone.contains(job.page.key) {
                    if let image {
                        self.storeCache(image, forKey: job.key, in: self.cache)
                        self.remember(image, page: job.page, theme: job.themeKey, shape: job.shape)
                        if let contentKey = job.contentKey { self.storeCache(image, forKey: contentKey, in: self.contentCache) }
                    }
                    let picture = image ?? self.fallback(job.page, theme: job.themeKey, shape: job.shape)
                    self.complete(job.key, picture.map(SnapshotResult.image) ?? .failed)
                } else {
                    self.complete(job.key, .cancelled)
                }
                self.drainQueue()
            }
        }
        scheduleIdleDropIfDone()
    }

    static func acceptsReady(_ message: Any, draw: UUID) -> Bool {
        message as? String == draw.uuidString
    }

    static func readyScript(draw: UUID) -> String {
        """
        (function(){window.hermes=window.hermes||{};\
        window.__hqLastMut=performance.now();\
        function watch(){try{if(window.__hqMutObs||!document.documentElement)return;\
        window.__hqMutObs=new MutationObserver(function(changes){window.__hqLastMut=performance.now();\
        if(changes.some(function(c){return c.attributeName==='data-hq-ready'&&\
        (c.target===document.documentElement||c.target===document.body)&&c.target.hasAttribute('data-hq-ready')}))window.hermes.ready()});\
        window.__hqMutObs.observe(document.documentElement,{subtree:true,childList:true,characterData:true,attributes:true})}catch(e){}}\
        watch();document.addEventListener('DOMContentLoaded',watch);\
        var signaled=false;window.hermes.ready=function(){if(signaled)return;signaled=true;\
        function painted(){requestAnimationFrame(function(){try{window.webkit.messageHandlers.hermesSnapReady.postMessage('\(draw.uuidString)')}catch(e){}})}\
        function ready(){if(document.fonts)document.fonts.ready.then(painted,painted);else painted()}\
        if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',ready,{once:true});else ready()};\
        document.addEventListener('DOMContentLoaded',function(){if(document.querySelector('html[data-hq-ready],body[data-hq-ready]'))window.hermes.ready()});})();
        """
    }

    @MainActor
    private final class SnapshotWorker: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let web: WKWebView
        var dark: Bool
        var themeKey: String
        var busy = false
        var runningPriority: Priority = .foreground
        var dropWhenIdle = false
        var onTerminate: ((SnapshotWorker) -> Void)?

        private var loaded: CheckedContinuation<Bool, Never>?
        private var readySignal: CheckedContinuation<Void, Never>?
        private var pageSignaledReady = false
        private var drawToken = UUID()
        private var prelude: String
        private var activeNavigation: WKNavigation?
        private var currentFile: URL?

        init(dark: Bool, themeKey: String, prelude: String) {
            self.dark = dark
            self.themeKey = themeKey
            self.prelude = prelude
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let content = config.userContentController
            WebSandboxPolicy.harden(content, addCSPScript: false)
            let web = WKWebView(frame: .zero, configuration: config)
            web.isOpaque = false
            web.backgroundColor = .clear
            web.scrollView.backgroundColor = .clear
            web.overrideUserInterfaceStyle = dark ? .dark : .light
            web.isUserInteractionEnabled = false
            web.scrollView.contentInsetAdjustmentBehavior = .never
            self.web = web
            super.init()
            content.add(PageSnapshotReadyHandler(self), name: "hermesSnapReady")
            web.navigationDelegate = self
        }

        func reconfigureIfNeeded(dark: Bool, themeKey: String, prelude: String) {
            guard self.themeKey != themeKey || self.dark != dark else { return }
            self.dark = dark
            self.themeKey = themeKey
            web.overrideUserInterfaceStyle = dark ? .dark : .light
            self.prelude = prelude
        }

        func teardown() {
            loaded?.resume(returning: false)
            loaded = nil
            readySignal?.resume()
            readySignal = nil
            web.stopLoading()
            web.pauseAllMediaPlayback()
            web.loadHTMLString("", baseURL: nil)
            web.removeFromSuperview()
            web.configuration.userContentController.removeAllScriptMessageHandlers()
        }

        func draw(_ url: URL, shape: Shape) async -> UIImage? {
            // [tile-widgets] In the background a scene may have no key window: its first window still paints a web view.
            guard let window = UIApplication.shared.connectedScenes.compactMap({ scene -> UIWindow? in
                guard let scene = scene as? UIWindowScene else { return nil }
                return scene.keyWindow ?? scene.windows.first
            }).first else { return nil }
            // Off screen but in a window: WebKit only paints a view that is in one.
            // A phone's screen tall: a page sized to the screen ("100vh", a widget centred in it) lays out as it opens.
            // [mac] Zoomed, the page lays out in the tile's size over its zoom and its picture is drawn at the tile's size
            // (`snapshotWidth`). Not `pageZoom`: on the Mac it magnifies without laying the page out again (a tile's
            // page came out wider than its tile), and CSS `zoom` grows "100vh" with the words.
            let zoom = shape.zoom
            web.frame = CGRect(origin: CGPoint(x: -10_000, y: 0),
                               size: CGSize(width: (shape.size.width / zoom).rounded(), height: (shape.size.height / zoom).rounded()))
            if web.superview !== window { window.addSubview(web) }
            defer {
                // [battery] Unload the snapshotted document immediately so its JS timers, CSS animations, and media stop
                // burning CPU in WebContent while the warm worker sits idle in the pool.
                activeNavigation = nil
                currentFile = nil
                web.stopLoading()
                web.pauseAllMediaPlayback()
                web.loadHTMLString("", baseURL: nil)
                web.removeFromSuperview()
            }
            drawToken = UUID()
            let thisDraw = drawToken
            let content = web.configuration.userContentController
            content.removeAllUserScripts()
            content.addUserScript(WebSandboxPolicy.cspMetaUserScript())
            content.addUserScript(WKUserScript(source: prelude, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            content.addUserScript(WKUserScript(source: PageSnapshots.readyScript(draw: thisDraw), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            pageSignaledReady = false
            readySignal = nil
            currentFile = url.resolvingSymlinksInPath().standardizedFileURL
            await WebSandboxPolicy.installEgressRuleList(on: web.configuration.userContentController)
            let bytes = await PageEncoding.prepare(url)
            guard !Task.isCancelled, drawToken == thisDraw else { return nil }
            let ok = await withCheckedContinuation { continuation in
                loaded = continuation
                activeNavigation = web.loadPageFile(url, utf8: bytes)
                guard activeNavigation != nil else { finishLoad(false); return }
                // [tiles] A page that never finishes loading (a picture or script from a server that never answers) is
                // given up on, so the line of pictures behind it keeps moving.
                Task { [weak self] in
                    try? await Task.sleep(for: PageSnapshots.loadLimit)
                    guard let self, self.drawToken == thisDraw, self.loaded != nil else { return }
                    self.dropWhenIdle = true
                    self.finishLoad(false)
                }
            }
            guard ok else { return nil }
            await waitForSettle(drawId: thisDraw)
            guard activeNavigation != nil, drawToken == thisDraw else { return nil }
            // A tile's shape: a page that fits its window (no scrolling) is pictured whole, edge to edge.
            if shape != .phone {
                // The layout viewport (clientWidth/Height), not innerWidth: a page sized "device-width" lays out at the
                // phone's width (402 on a Pro) and WebKit shrinks it into the 390 pt window. The height is kept to
                // innerHeight too: a page with no <!doctype> (quirks mode) reports its whole height as clientHeight.
                let fitsScript = "(function(){var d=document.documentElement;return d.scrollHeight<=Math.min(d.clientHeight,innerHeight)+1&&d.scrollWidth<=d.clientWidth+1})()"
                let fits = (try? await web.evaluateJavaScript(fitsScript)) as? Bool
                if fits == true {
                    let config = WKSnapshotConfiguration()
                    config.rect = web.bounds
                    if zoom != 1 { config.snapshotWidth = NSNumber(value: Double(shape.size.width)) }
                    config.afterScreenUpdates = true
                    return try? await web.takeSnapshot(configuration: config)
                }
                // [mac] Mac pass 2026-11-14: in the Desktop Look (UI Scale over 1) a Small page tile's page didn't fit the
                // tile's size over its zoom, so it fell to the phone's width below and its words came out half size, where
                // the same tile in the iOS look (zoom 1) read at full size. A page that fits the tile's own size is pictured
                // at that size before falling back.
                if zoom != 1 {
                    web.frame.size = shape.size
                    try? await Task.sleep(for: .milliseconds(50))
                    if (try? await web.evaluateJavaScript(fitsScript)) as? Bool == true {
                        let config = WKSnapshotConfiguration()
                        config.rect = web.bounds
                        config.afterScreenUpdates = true
                        return try? await web.takeSnapshot(configuration: config)
                    }
                }
                // A page not made for its tile (it scrolls at the tile's own size) lays out as it did before: a phone's
                // width, in the tile's shape, with the part worth showing found below.
                if case .frame(let width, let height, _) = shape {
                    web.frame.size = Shape.box(aspect: Double(width) / Double(height)).size
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            // The card shows the page's first chart (its first big drawing or table) whole, when it has one: the page's
            // title is already the card's name, and the top of a page is mostly its heading. Otherwise where the page's
            // content is: whole when it is about as tall as it is wide (a widget, a tile), else its top.
            // Owner 2026-11-02: a pinned dashboard.html (one square tile centred in "100vh", no chart) pictured the empty
            // page above the tile, a blank dark card.
            let probe = """
            (function(){var d=document.documentElement,h=Math.ceil(d.scrollHeight),w=d.clientWidth,y=window.scrollY;\
            var els=document.querySelectorAll('svg,canvas,img,table');for(var i=0;i<els.length;i++){var r=els[i].getBoundingClientRect();\
            if(r.width>=160&&r.height>=100)return [w,Math.max(0,r.left-8),Math.max(0,r.top+y-8),Math.min(w,r.width+16),r.height+16]}\
            var bg=[getComputedStyle(d).backgroundColor,getComputedStyle(document.body).backgroundColor];\
            var L=1e9,T=1e9,R=-1,B=-1,all=document.body.querySelectorAll('*');\
            for(var j=0;j<all.length;j++){var e=all[j],s=getComputedStyle(e);if(s.visibility==='hidden'||+s.opacity===0)continue;\
            var q=e.getBoundingClientRect();if(q.width<1||q.height<1)continue;\
            var text=false;for(var c=e.firstChild;c;c=c.nextSibling)if(c.nodeType===3&&c.nodeValue.trim()){text=true;break}\
            var fill=s.backgroundImage!=='none'||(!/rgba\\(.*, 0\\)$|transparent/.test(s.backgroundColor)&&bg.indexOf(s.backgroundColor)<0);\
            if(!text&&!fill&&!/^(IMG|SVG|CANVAS|VIDEO|INPUT|BUTTON|SELECT|TEXTAREA)$/i.test(e.tagName))continue;\
            if(fill&&!text&&q.width>=w-1&&q.height>=d.clientHeight-1)continue;\
            L=Math.min(L,q.left);T=Math.min(T,q.top+y);R=Math.max(R,q.right);B=Math.max(B,q.bottom+y)}\
            if(R<0)return [w,0,0,w,Math.min(h,260)];\
            L=Math.max(0,L-8);T=Math.max(0,T-8);R=Math.min(w,R+8);B=Math.min(h,B+8);\
            return [w,L,T,R-L,(B-T)<=(R-L)*1.25?B-T:Math.min(B-T,260)]})()
            """
            let found = (try? await web.evaluateJavaScript(probe)) as? [Double] ?? []
            guard found.count == 5, found[0] > 0 else { return nil }
            // Page pixels to the view's points: the Mac lays a page out at its own zoom, so they differ there.
            let k = web.bounds.width / found[0]
            var rect = CGRect(x: found[1] * k, y: found[2] * k, width: found[3] * k, height: min(found[4], PageSnapshots.pictureHeight * 2) * k)
            rect.size.width = min(rect.width, web.bounds.width - rect.minX)
            if rect.maxY > web.frame.height {
                web.frame.size.height = rect.maxY + 20   // WebKit paints only what the view covers
                try? await Task.sleep(for: .milliseconds(50))
            }
            let config = WKSnapshotConfiguration()
            config.rect = rect
            config.afterScreenUpdates = true
            return try? await web.takeSnapshot(configuration: config)
        }

        private static let settleProbeJS = """
        (function(){var d=document.documentElement,b=document.body;\
        if(document.fonts&&document.fonts.status==='loading')return 'full';\
        var hasCanvas=!!document.querySelector('canvas');\
        var anims=document.getAnimations?document.getAnimations():[];\
        var hasFiniteAnim=false;\
        for(var i=0;i<anims.length;i++){var a=anims[i];if(a.playState==='running'){\
        var it=a.effect&&a.effect.getTiming?a.effect.getTiming().iterations:1;\
        if(it!==Infinity){hasFiniteAnim=true;break}}}\
        if(!hasCanvas&&!hasFiniteAnim&&document.scripts.length===0)return 'static';\
        if(!hasCanvas&&!hasFiniteAnim)return 'scripted';\
        return 'full'})()
        """

        /// [tiles-v2] Adaptive settle: immediate for ready/static pages, quiet-period for scripted pages, 700 ms cap for canvases/animations.
        private func waitForSettle(drawId: UUID) async {
            if pageSignaledReady {
                try? await Task.sleep(for: PageSnapshots.readyMargin)
                return
            }
            let kind = (try? await web.evaluateJavaScript(Self.settleProbeJS)) as? String ?? "full"
            if pageSignaledReady {
                try? await Task.sleep(for: PageSnapshots.readyMargin)
                return
            }
            switch kind {
            case "static":
                try? await Task.sleep(for: .milliseconds(35))
            case "scripted":
                let start = ContinuousClock.now
                while drawToken == drawId && !pageSignaledReady {
                    let elapsed = ContinuousClock.now - start
                    if elapsed >= PageSnapshots.settle { break }
                    let quiet = (try? await web.evaluateJavaScript("performance.now() - (window.__hqLastMut || 0)")) as? Double
                    if let quiet, quiet >= PageSnapshots.scriptQuiet { break }
                    let remaining = max(0.03, (PageSnapshots.scriptQuiet - (quiet ?? 0)) / 1000)
                    let capRemaining = PageSnapshots.settle - elapsed
                    await waitReadySignal(for: min(Duration.seconds(remaining), capRemaining), drawId: drawId)
                    if pageSignaledReady {
                        try? await Task.sleep(for: PageSnapshots.readyMargin)
                        break
                    }
                }
            default:
                await waitReadySignal(for: PageSnapshots.settle, drawId: drawId)
                if pageSignaledReady { try? await Task.sleep(for: PageSnapshots.readyMargin) }
            }
        }

        private func waitReadySignal(for duration: Duration, drawId: UUID) async {
            guard !pageSignaledReady, drawToken == drawId else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                readySignal = continuation
                Task { [weak self] in
                    try? await Task.sleep(for: duration)
                    guard let self, self.drawToken == drawId else { return }
                    self.finishReady()
                }
            }
        }

        private func finishReady() {
            readySignal?.resume()
            readySignal = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "hermesSnapReady", message.frameInfo.isMainFrame, message.webView === web,
                  activeNavigation != nil, PageSnapshots.acceptsReady(message.body, draw: drawToken) else { return }
            pageSignaledReady = true
            finishReady()
        }

        private func finishLoad(_ ok: Bool) {
            loaded?.resume(returning: ok)
            loaded = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === activeNavigation else { return }
            finishLoad(true)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard navigation === activeNavigation else { return }
            finishLoad(false)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard navigation === activeNavigation else { return }
            finishLoad(false)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            activeNavigation = nil
            currentFile = nil
            onTerminate?(self)
            finishLoad(false)
            finishReady()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            // Allow the idle blank unload when no snapshot navigation is active.
            if activeNavigation == nil, url.absoluteString == "about:blank" { decisionHandler(.allow); return }
            // Only the exact page file itself (and its #anchors) may load; cancel all external/subframe navigations.
            if url.isFileURL, let target = currentFile,
               url.resolvingSymlinksInPath().standardizedFileURL.path == target.resolvingSymlinksInPath().standardizedFileURL.path {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}

private final class PageSnapshotReadyHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// A `MediaContext` as a notification's object.
final class ContextBox: NSObject {
    let context: MediaContext
    init(_ context: MediaContext) { self.context = context }
}

// MARK: - [utf8-pages] Loading a page's file

extension WKWebView {
    /// Loads a page's local file, reading it as UTF-8 when it says nothing of its encoding. WebKit reads a local file
    /// that declares no charset as Latin-1, so a bot's "·" or "—" showed as "Â·" / "â€”" in tiles and opened pages.
    /// Every page file the app shows (tile pictures, live tiles, the opened page, an HTML preview) loads here.
    @discardableResult
    func loadPageFile(_ file: URL, utf8: Data?) -> WKNavigation? {
        if let data = utf8 {
            // Keep the file's own URL as baseURL so the page's link guard recognizes #anchors on the page itself
            // without granting directory-wide file:// read access to sibling files.
            return load(data, mimeType: "text/html", characterEncodingName: "UTF-8", baseURL: file)
        }
        return loadFileURL(file, allowingReadAccessTo: file)
    }
}

enum PageEncoding {
    @concurrent static func prepare(_ file: URL) async -> Data? {
        guard !Task.isCancelled else { return nil }
        return utf8Undeclared(file)
    }

    /// An HTML file's bytes when they are valid UTF-8, hold some non-ASCII and declare no encoding (no BOM, no
    /// "charset" in the first 1024 bytes, as the HTML prescan reads); nil when WebKit's own reading is right.
    nonisolated static func utf8Undeclared(_ file: URL) -> Data? {
        guard ["html", "htm", "xhtml"].contains(file.pathExtension.lowercased()),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return needsUTF8(data) ? data : nil
    }

    nonisolated static func needsUTF8(_ data: Data) -> Bool {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) || data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE]) { return false }
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        if head.contains("charset") || head.contains("encoding=") { return false }   // <meta charset>, http-equiv, <?xml encoding?>
        guard data.contains(where: { $0 >= 0x80 }) else { return false }
        return String(data: data, encoding: .utf8) != nil
    }
}