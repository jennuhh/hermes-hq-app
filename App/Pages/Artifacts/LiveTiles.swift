import SwiftUI
import UIKit
import WebKit

// [live-tiles] Tester 2026-11-05 on Tiles: "Next step is making it more interactive like home screen widgets. Refreshing
// data automatically, invoking JavaScript actions directly from the widget", as the desktop's `::preview` widgets do
// (`V:components/assistant-ui/inline-preview-directive.tsx`: a live frame, `window.hermes.send(prompt)` and
// `data-hermes-send="prompt"` buttons that message the bot with no bubble).
//
// A tile was a picture of its page (PageSnapshots), so nothing on it could be pressed and it changed only when redrawn.
// Now a page that has something to press or asks to be read again runs live in its Grid tile (`TileNames.Head.live`):
//   • its scripts run (a clock ticks, a chart animates, tabs switch);
//   • its buttons (`data-hermes-send`, `hermes.send`) go to the tile's bot as a hidden turn (`TileMaker.act`), the Tiles
//     page shows "Updating <tile>…" and the tile reads its file again when the bot is done;
//   • `<meta name="hq-tile-refresh" content="300">` reads its file again that often while the Tiles page shows (30 s at
//     the least), and `hermes.refresh()` does it at once;
//   • a tap on nothing pressable opens the tile, as before; holding still gives its menu.
// Every other tile stays a picture (most tiles are read-only charts, and a web view each would cost memory and scrolling).
// At most `limit` run at once, the oldest shown giving way. Edit Tiles shows pictures: the wiggle, drag and resize stay.

@MainActor
final class LiveTiles: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    /// Live web views at once (each is a web content process' worth of memory).
    /// [battery] iPhone keeps a tighter WebContent budget (3 active, 0 warm across tab switches) to prevent
    /// dual-pool WebKit process bloat and thermal throttling.
    static var limit: Int {
        #if targetEnvironment(macCatalyst)
        8
        #else
        UIDevice.current.userInterfaceIdiom == .phone ? 3 : 6
        #endif
    }
    /// [tiles-v2] Live views kept warm across tab switches (released on backgrounding or memory pressure).
    static var warmLimit: Int {
        #if targetEnvironment(macCatalyst)
        4
        #else
        UIDevice.current.userInterfaceIdiom == .phone ? 0 : 2
        #endif
    }

    // Pin titles, layout and learnt metadata can change without replacing the page.
    struct Source: Equatable {
        let id, path, profile, session: String
        let pinnedAt: Double
        let context: MediaContext

        init(_ pin: ArtifactPin, _ context: MediaContext) {
            id = pin.id
            path = pin.gatewayPath ?? pin.value
            profile = pin.profile
            session = pin.sessionId
            pinnedAt = pin.pinnedAt
            self.context = context
        }
    }

    struct Reads {
        private var active: [String: (source: Source, token: UUID)] = [:]
        func contains(_ id: String) -> Bool { active[id] != nil }
        mutating func start(_ source: Source) -> UUID? {
            guard active[source.id]?.source != source else { return nil }
            let token = UUID()
            active[source.id] = (source, token)
            return token
        }
        mutating func finish(_ source: Source, token: UUID) -> Bool {
            guard active[source.id]?.token == token else { return false }
            active[source.id] = nil
            return true
        }
        mutating func cancel(_ id: String) { active[id] = nil }
        mutating func cancelAll() { active.removeAll() }
    }

    struct Document {
        let token = UUID()
        var committed = false
        var finished = false
        var interrupted = false
        func address(_ channel: String) -> String {
            channel + "_" + token.uuidString.replacingOccurrences(of: "-", with: "")
        }
        func scope(_ script: String, channel: String) -> String {
            script.replacingOccurrences(of: "window.webkit.messageHandlers.\(channel).postMessage",
                                        with: "window.webkit.messageHandlers.\(address(channel)).postMessage")
        }
        func accepts(_ candidate: UUID) -> Bool { committed && candidate == token }
    }

    private struct Live {
        let source: Source
        let web: WKWebView
        var file: URL
        /// The theme the page was drawn with (a change of look or mode updates it).
        var themeKey: String
        var readAt = Date()
        var lastIntent = Date.distantPast
        var document = Document()
        var navigation: WKNavigation?
        var queued: UILabel?
        var shownAt = Date()
        /// The page's buttons by their words, as last drawn (VoiceOver presses them from the tile's actions).
        var buttons: [String] = []
    }

    private var tiles: [String: Live] = [:]
    private var reading = Reads()
    private var readTasks: [String: Task<Void, Never>] = [:]
    private var loading: [String: Task<Void, Never>] = [:]
    private var suspended = true
    private var active: Bool { !suspended && canRun() }
    /// Retain only identities, never files or web views, when a visible request is interrupted.
    private var requested: [String: Source] = [:]
    private var needsFreshRead: Set<String> = []

    private func source(_ id: String) -> Source? {
        guard let pin = pin?(id), pin.isPage, pin.gatewayPath != nil,
              let context = context?(pin), !context.accountId.isEmpty else { return nil }
        return Source(pin, context)
    }

    private func accepts(_ id: String, _ token: UUID) -> Bool {
        guard active, !reading.contains(id), let live = tiles[id], live.document.accepts(token),
              live.source == source(id), let pin = pin?(id) else { return false }
        return isLive(pin)
    }
    private var watch: Task<Void, Never>?
    /// [battery] Releases kept warm live tile WebViews shortly after leaving the Tiles page on Mac.
    private var idleDropTask: Task<Void, Never>?
    private weak var host: UIViewController?
    private var lifecycleObservers: [NSObjectProtocol] = []

    /// Opens the tile (a tap on nothing pressable).
    var open: ((String) -> Void)?
    /// A button's prompt for the tile's bot (pin id, prompt): false when it can't be sent.
    var send: ((String, String) -> Bool)?
    /// [tiles-v2] Whether a bot turn is already running on this tile (blocks duplicate button taps while updating).
    var isWorking: ((String) -> Bool)?
    /// The pin, by id (its path, bot and refresh are read from it each time).
    var pin: ((String) -> ArtifactPin?)?
    /// The page's file was read recently enough to reuse. Nil, or false: read it again (the copy on disk can be hours old).
    var fileIsFresh: ((ArtifactPin) -> Bool)?
    /// Where the pin's page lives (account, bot, chat).
    var context: ((ArtifactPin) -> MediaContext)?
    /// The cell is drawn again (the live view is ready, or gone).
    var onChange: ((String) -> Void)?
    /// The pins whose tiles are on screen now. Only a tile off screen gives way to a new one: with more live tiles on
    /// screen than `limit`, giving way to each other redrew one another's cells, which asked for their views again (a
    /// reload loop, every tile blinking). The rest stay pictures.
    var onScreen: (() -> Set<String>)?

    private let canRun: () -> Bool
    private let loadFile: (ArtifactPin, MediaContext, Bool) async throws -> URL
    private let makeWeb: (WKWebViewConfiguration) -> WKWebView
    private let pageHead: (String, MediaContext) -> TileNames.Head?

    init(host: UIViewController,
         canRun: @escaping () -> Bool = { UIApplication.shared.applicationState == .active && AppVisibility.shared.isVisible },
         loadFile: @escaping (ArtifactPin, MediaContext, Bool) async throws -> URL = { pin, context, fresh in
             guard let path = pin.gatewayPath else { throw URLError(.badURL) }
             return try await MediaLoader.shared.file(path: path, name: pin.label, context: context,
                                                      progressKey: "live-tile|" + path, fresh: fresh)
         },
         makeWeb: @escaping (WKWebViewConfiguration) -> WKWebView = { LiveTileWeb(frame: .zero, configuration: $0) },
         pageHead: @escaping (String, MediaContext) -> TileNames.Head? = { PageSnapshots.shared.head(path: $0, context: $1) }) {
        self.host = host
        self.canRun = canRun
        self.loadFile = loadFile
        self.makeWeb = makeWeb
        self.pageHead = pageHead
        super.init()
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropAll() }
        })
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropAll() }
        })
        lifecycleObservers.append(center.addObserver(forName: AppVisibility.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if AppVisibility.shared.isOccludedOrAway { self?.dropAll() }
                else { self?.recoverVisible() }
            }
        })
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.recoverVisible() }
        })
    }

    isolated deinit {
        readTasks.values.forEach { $0.cancel() }
        loading.values.forEach { $0.cancel() }
        watch?.cancel()
        idleDropTask?.cancel()
        for live in tiles.values {
            live.queued?.removeFromSuperview()
            live.web.stopLoading()
            live.web.pauseAllMediaPlayback()
            live.web.loadHTMLString("", baseURL: nil)
            live.web.removeFromSuperview()
            live.web.configuration.userContentController.removeAllScriptMessageHandlers()
        }
        for observer in lifecycleObservers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Which tiles run live

    /// Whether the pin's tile runs live: a page whose head says so (read when its picture was drawn).
    func isLive(_ pin: ArtifactPin) -> Bool {
        guard pin.isPage, let path = pin.gatewayPath, let context = context?(pin) else { return false }
        return pageHead(path, context)?.live == true
    }

    /// Its live view is up (it takes the tile's taps then).
    func isRunning(_ id: String) -> Bool {
        guard let live = tiles[id] else { return false }
        return live.source == source(id)
    }

    /// [tiles-v2] True when this tile wants to run live but is currently shown as a static picture because the
    /// `limit` (8) live web views on screen are full.
    func isCapped(_ pin: ArtifactPin) -> Bool {
        isLive(pin) && !isRunning(pin.id) && !reading.contains(pin.id) && !hasRoom()
    }

    /// The live web view for a tile (made and loaded the first time), or nil while its page is read.
    func view(for pin: ArtifactPin, traits: UITraitCollection) -> WKWebView? {
        guard let context = context?(pin), let expected = source(pin.id), expected == Source(pin, context) else { return nil }
        if requested[pin.id] != expected || !isLive(pin) {
            requested[pin.id] = nil
            needsFreshRead.remove(pin.id)
            drop(pin.id, notify: false)
        }
        guard isLive(pin) else { return nil }
        requested[pin.id] = expected
        guard active else { return nil }
        if var live = tiles[pin.id] {
            live.shownAt = Date()
            let themeKey = HTMLPageSheet.themeKey(traits)
            let changed = live.themeKey != themeKey
            if changed { live.themeKey = themeKey }
            tiles[pin.id] = live
            if needsFreshRead.contains(pin.id) { read(pin, fresh: true) }
            // UIKit may report no visible cells until after the tab's appearance callback.
            else if live.document.interrupted { replaceDocument(pin.id, file: live.file, traits: traits) }
            else if changed { applyTheme(id: pin.id, live: live, traits: traits) }
            return live.web
        }
        guard hasRoom() else { return nil }
        // Reuse the kept file only when this page was pictured recently (`fileIsFresh`). Otherwise that copy is from
        // the last time the app read it, which is what a tile kept showing after the app sat open.
        read(pin, fresh: needsFreshRead.contains(pin.id) || fileIsFresh?(pin) != true)
        return nil
    }

    /// Updates every running live tile to match `traits` in place, falling back to reload only when scripts/canvases need it.
    func updateTheme(_ traits: UITraitCollection) {
        guard active else { return }
        let themeKey = HTMLPageSheet.themeKey(traits)
        for id in Array(tiles.keys) {
            guard var live = tiles[id], live.themeKey != themeKey else { continue }
            live.themeKey = themeKey
            tiles[id] = live
            applyTheme(id: id, live: live, traits: traits)
        }
    }

    private func applyTheme(id: String, live: Live, traits: UITraitCollection) {
        let web = live.web
        let expectedKey = live.themeKey
        let file = live.file
        let token = live.document.token
        web.overrideUserInterfaceStyle = traits.userInterfaceStyle == .dark ? .dark : .light
        guard !web.isLoading, web.alpha >= 0.01 else {
            replaceDocument(id, file: file, traits: traits)
            return
        }
        web.evaluateJavaScript(HTMLPageSheet.applyThemeScript(traits)) { [weak self, weak web] value, error in
            guard let self, let web, self.tiles[id]?.web === web, self.accepts(id, token), self.tiles[id]?.themeKey == expectedKey else { return }
            if error != nil || (value as? String) == "reload" || (value as? Bool) == true {
                self.replaceDocument(id, file: self.tiles[id]?.file ?? file, traits: traits)
            }
        }
    }

    /// Room for one more live view: under the limit, or one off screen to give way.
    private func hasRoom() -> Bool { tiles.count < Self.limit || leastRecent() != nil }

    /// The live tile shown longest ago, among those off screen and not drawn in the last 2 s (a cell UIKit readied
    /// ahead counts as off screen: two of them must not take turns).
    private func leastRecent() -> String? {
        let shown = onScreen?() ?? []
        let now = Date()
        return tiles.filter { !shown.contains($0.key) && now.timeIntervalSince($0.value.shownAt) >= 2 }
            .min(by: { $0.value.shownAt < $1.value.shownAt })?.key
    }

    /// Reads the page's file (again) and loads it in its web view, making one when there is none.
    private func read(_ pin: ArtifactPin, fresh: Bool) {
        guard let context = context?(pin), let expected = source(pin.id), requested[pin.id] == expected,
              expected == Source(pin, context), isLive(pin) else { return }
        if fresh { needsFreshRead.insert(pin.id) }
        guard active, let token = reading.start(expected) else { return }
        let loadFile = self.loadFile
        let document = tiles[pin.id]?.document.token
        readTasks[pin.id]?.cancel()
        readTasks[pin.id] = Task { [weak self] in
            guard !Task.isCancelled, self?.active == true else {
                if self?.reading.finish(expected, token: token) == true { self?.readTasks[pin.id] = nil }
                return
            }
            let url = try? await loadFile(pin, context, fresh)
            guard let self, self.reading.finish(expected, token: token) else { return }
            self.readTasks[pin.id] = nil
            guard !Task.isCancelled, self.active,
                  self.source(pin.id) == expected, self.tiles[pin.id]?.document.token == document, self.isLive(pin) else { return }
            guard let url else { AppLog.note("pages", "live tile not read"); return }
            if fresh { self.needsFreshRead.remove(pin.id) }
            if var live = self.tiles[pin.id], live.source == expected {
                live.file = url
                live.readAt = Date()
                self.tiles[pin.id] = live
                self.replaceDocument(pin.id, file: url)
                return
            }
            self.drop(pin.id, notify: false)
            self.make(expected, file: url)
        }
    }

    private func make(_ expected: Source, file: URL) {
        let id = expected.id
        // The oldest shown off screen gives way past the limit; with every live tile on screen this one stays a picture.
        while tiles.count >= Self.limit {
            guard let oldest = leastRecent() else { return }
            drop(oldest)
        }
        let traits = host?.traitCollection ?? HTMLPageSheet.pageTraits(dark: false)
        let themeKey = HTMLPageSheet.themeKey(traits)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        guard source(id) == expected, active else { return }
        WebSandboxPolicy.harden(config.userContentController, addCSPScript: false)
        let web = makeWeb(config)
        (web as? LiveTileWeb)?.openTile = { [weak self, weak web] in
            guard let self, let web, self.tiles[id]?.web === web, self.isRunning(id), self.active else { return }
            self.open?(id)
        }
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false            // the Tiles page scrolls, not the tile
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.allowsLinkPreview = false
        web.overrideUserInterfaceStyle = traits.userInterfaceStyle == .dark ? .dark : .light
        web.alpha = 0                                     // the picture shows until the page has drawn
        web.navigationDelegate = self
        web.accessibilityIdentifier = "live-tile"
        tiles[id] = Live(source: expected, web: web, file: file, themeKey: themeKey)
        replaceDocument(id, file: file, traits: traits)
        AppLog.trace("pages", "live tile started (\(tiles.count) live)")
        onChange?(id)
    }

    private func replaceDocument(_ id: String, file: URL, traits: UITraitCollection? = nil) {
        guard active, var live = tiles[id], live.source == source(id) else { return }
        live.queued?.removeFromSuperview()
        live.queued = nil
        live.buttons = []
        live.document = Document()
        live.navigation = nil
        tiles[id] = live
        let web = live.web
        let traits = traits ?? host?.traitCollection ?? web.traitCollection
        let content = web.configuration.userContentController
        content.removeAllUserScripts()
        content.removeAllScriptMessageHandlers()
        content.addUserScript(WebSandboxPolicy.cspMetaUserScript())
        // A queued message from the old JS world can arrive even *after* the new navigation commits.
        // Give each document its own bridge addresses, never stamped with the receiver's current token.
        for (channel, script) in [("hermes", HTMLPageSheet.prelude(traits, talks: true)), ("hermesTile", Self.tileScript)] {
            let name = live.document.address(channel)
            content.add(LiveTileHandler(self), name: name)
            let stamp = "window.__hqTileDocument='\(live.document.token.uuidString)';"
            let scoped = stamp + live.document.scope(script, channel: channel)
            content.addUserScript(WKUserScript(source: scoped, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let token = live.document.token
        loading[id]?.cancel()
        loading[id] = Task { [weak self] in
            let bytes = await PageEncoding.prepare(file)
            guard !Task.isCancelled, let self, let current = self.tiles[id], current.document.token == token else { return }
            self.loading[id] = nil
            guard self.active,
                  current.source == self.source(id), current.file == file else { return }
            self.tiles[id]?.navigation = current.web.loadPageFile(file, utf8: bytes)
        }
    }

    private func stopReads() {
        reading.cancelAll()
        readTasks.values.forEach { $0.cancel() }
        readTasks.removeAll()
    }

    private func drop(_ id: String, notify: Bool = true) {
        reading.cancel(id)
        readTasks.removeValue(forKey: id)?.cancel()
        loading.removeValue(forKey: id)?.cancel()
        guard let live = tiles.removeValue(forKey: id) else { return }
        live.queued?.removeFromSuperview()
        live.web.navigationDelegate = nil
        live.web.stopLoading()
        live.web.pauseAllMediaPlayback()
        live.web.loadHTMLString("", baseURL: nil)
        live.web.removeFromSuperview()
        live.web.configuration.userContentController.removeAllScriptMessageHandlers()
        if notify { onChange?(id) }
    }

    /// The tile's file read again and drawn (its bot answered a button, its job ran, the person pulled to refresh).
    func reload(_ id: String) {
        guard requested[id] != nil, let pin = pin?(id) else { return }
        read(pin, fresh: true)
    }

    /// The app came back, or the link did, with these tiles still up. Reads a page whose own refresh is due, and any
    /// page last read longer ago than `olderThan` (it has no refresh tag, so the schedule never asked). One read each.
    /// True when a read was started. Starts the schedule if it had stopped.
    @discardableResult
    func catchUp(olderThan seconds: TimeInterval, appearing: Bool = false, now: Date = Date()) -> Bool {
        if appearing { watch(true) }
        guard active else { return false }
        let refreshed = refreshDue(now: now, olderThan: seconds)
        return recoverVisible() || refreshed
    }

    /// A recent local file may still have an interrupted navigation. Retry only the
    /// visible, requested source, using the same guarded UTF-8 loader as a new document.
    @discardableResult
    func recoverVisible() -> Bool {
        guard active else { return false }
        if watch == nil { watch(true) }
        var recovered = false
        for id in onScreen?() ?? [] {
            guard let expected = requested[id] else { continue }
            guard source(id) == expected, let pin = pin?(id), isLive(pin) else {
                requested[id] = nil
                needsFreshRead.remove(id)
                drop(id)
                continue
            }
            guard !reading.contains(id) else { continue }
            if needsFreshRead.contains(id) || tiles[id] == nil {
                guard tiles[id] != nil || hasRoom() else { continue }
                read(pin, fresh: needsFreshRead.contains(id) || fileIsFresh?(pin) != true)
                recovered = true
            } else if let live = tiles[id], live.source == expected, loading[id] == nil, !live.document.finished {
                replaceDocument(id, file: live.file)
                recovered = true
            }
        }
        return recovered
    }

    // MARK: While the Tiles page shows

    /// The Tiles page shows: pages that ask for it are read again on their schedule.
    /// [tiles-v2] On tab switch (`on == false`), keep up to `warmLimit` recently visible live views warm instead of
    /// tearing down every WebContent process; `dropAll()` releases all on backgrounding or memory warnings.
    func watch(_ on: Bool) {
        watch?.cancel()
        watch = nil
        idleDropTask?.cancel()
        idleDropTask = nil
        suspended = !on
        guard on else {
            stopReads()
            // A partially prepared page has no committed document to keep warm.
            for id in Array(loading.keys) { drop(id, notify: false) }
            let ranked = tiles.sorted { $0.value.shownAt > $1.value.shownAt }.map(\.key)
            for id in ranked.dropFirst(Self.warmLimit) { drop(id) }
            for id in ranked.prefix(Self.warmLimit) where tiles[id]?.document.finished == false {
                tiles[id]?.document.interrupted = true
            }
            for live in tiles.values {
                live.web.pauseAllMediaPlayback()
                live.web.setAllMediaPlaybackSuspended(true)
            }
            // [battery] Keep warm views briefly for fast back-and-forth tab switches, then release WebContent processes.
            if !tiles.isEmpty {
                idleDropTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(15), tolerance: .seconds(3))
                    guard !Task.isCancelled else { return }
                    self?.dropAll()
                }
            }
            return
        }
        for live in tiles.values { live.web.setAllMediaPlaybackSuspended(false) }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                await PowerPolls.wait(.seconds(15), floor: .zero)
                guard !Task.isCancelled, let self else { return }
                self.refreshDue()
            }
        }
    }

    /// Releases every live web view (called on app backgrounding, Mac occlusion, idle timeout, or memory warnings).
    func dropAll() {
        stopReads()
        let wasSuspended = suspended
        suspended = true
        defer { suspended = wasSuspended }
        watch?.cancel()
        watch = nil
        idleDropTask?.cancel()
        idleDropTask = nil
        for id in Array(tiles.keys) { drop(id) }
    }

    @discardableResult
    private func refreshDue(now: Date = Date(), olderThan: TimeInterval? = nil) -> Bool {
        guard active else { return false }
        var any = false
        for (id, live) in tiles {
            guard let pin = pin?(id), source(id) == live.source, !reading.contains(id) else { continue }
            let age = now.timeIntervalSince(live.readAt)
            let asked = refreshSeconds(pin).map { age >= TimeInterval($0) } ?? false
            let old = olderThan.map { age >= $0 } ?? false
            guard asked || old else { continue }
            read(pin, fresh: true)
            any = true
        }
        return any
    }

    private func refreshSeconds(_ pin: ArtifactPin) -> Int? {
        guard let path = pin.gatewayPath, let context = context?(pin) else { return nil }
        return pageHead(path, context)?.refreshSeconds
    }

    // MARK: The page talks

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let web = message.webView,
              let id = tiles.first(where: { $0.value.web === web })?.key else { return }
        let body = message.body as? [String: Any] ?? [:]
        guard let bridge = tiles[id]?.document, accepts(id, bridge.token) else { return }
        let document = bridge.token
        if message.name == bridge.address("hermesTile") {
            if body["open"] as? Bool == true { open?(id) }
            if body["refresh"] as? Bool == true { reload(id) }
            return
        }
        guard message.name == bridge.address("hermes"), let intent = body["id"] as? Int else { return }
        let prompt = (body["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ack: (Bool, String?) -> Void = { [weak self] ok, error in
            guard self?.accepts(id, document) == true else { return }
            let result = ok ? "{ok:true}" : "{ok:false,error:'\(error ?? "undelivered")'}"
            web.evaluateJavaScript("window.__hqTileDocument==='\(document.uuidString)' && window.__hermesAck && window.__hermesAck(\(intent), \(result))")
        }
        guard !prompt.isEmpty else { ack(false, "empty"); return }
        // Refuse internal card-approval and system wire prefixes so a live tile can never spoof approvals or system notes.
        if HTMLPageSheet.isForbiddenPrompt(prompt) {
            ack(false, "refused")
            return
        }
        // Rejected, never cut, as the opened page does (HTMLPageSheet): a sentence at human speed.
        guard prompt.count <= HTMLPageSheet.maxIntentLength else { ack(false, "too_long"); return }
        // [tiles-v2] Block duplicate live-tile actions while a turn is already running on this tile.
        if isWorking?(id) == true { PagesHaptics.error(); ack(false, "busy"); return }
        guard !confirmingPrompt else { PagesHaptics.error(); ack(false, "busy"); return }
        guard let live = tiles[id] else { ack(false, "undelivered"); return }
        // One a second: a second tap sooner waits out the second (one at most; any more are refused with a buzz).
        guard live.queued == nil else { PagesHaptics.error(); ack(false, "throttled"); return }
        let wait = 1 - Date().timeIntervalSince(live.lastIntent)
        guard wait > 0 else { confirmAndDeliver(id, prompt, web: web, ack: ack); return }
        // Native feedback only: the page's promise remains unresolved through confirmation.
        let badge = Self.showQueued(on: web)
        tiles[id]?.queued = badge
        let complete: (Bool, String?) -> Void = { [weak self] ok, error in
            badge.removeFromSuperview()
            if self?.tiles[id]?.queued === badge { self?.tiles[id]?.queued = nil }
            ack(ok, error)
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.accepts(id, document), self.tiles[id]?.queued === badge else {
                complete(false, "undelivered"); return
            }
            guard self.isWorking?(id) != true else { PagesHaptics.error(); complete(false, "busy"); return }
            self.confirmAndDeliver(id, prompt, web: web, ack: complete)
        }
    }

    static func showQueued(on web: WKWebView) -> UILabel {
        let badge = UILabel()
        badge.text = "  Queued…  "
        badge.font = HQFont.preferred(.caption1)
        badge.backgroundColor = .secondarySystemBackground
        badge.textColor = HQPalette.label
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        web.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: web.centerXAnchor),
            badge.bottomAnchor.constraint(equalTo: web.bottomAnchor, constant: -6)
        ])
        HQAnnounce.say(badge.text)
        return badge
    }

    private var confirmingPrompt = false

    /// SECURITY: Requires an explicit native confirmation alert showing the exact prompt text and tile/bot context
    /// before dispatching `window.hermes.send(...)` from a live tile.
    private func confirmAndDeliver(_ id: String, _ prompt: String, web: WKWebView, ack: @escaping (Bool, String?) -> Void) {
        guard !confirmingPrompt else { PagesHaptics.error(); ack(false, "busy"); return }
        guard let presenter = FailureAlert.topmost(host), presenter.presentedViewController == nil else {
            ack(false, "undelivered")
            return
        }
        guard let document = tiles[id]?.document.token, accepts(id, document) else { ack(false, "undelivered"); return }
        confirmingPrompt = true
        let tilePin = pin?(id)
        let tileLabel = (tilePin?.label.isEmpty == false ? tilePin?.label : nil) ?? "This tile"
        let botContext: String
        if let profile = tilePin?.profile, !profile.isEmpty, profile != "default" {
            botContext = profile
        } else {
            botContext = "the bot"
        }
        let alert = UIAlertController(
            title: "Send Message to \(botContext)?",
            message: "“\(tileLabel)” wants to send this message:\n\n\(prompt)",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.confirmingPrompt = false
            ack(false, "declined")
        })
        alert.addAction(UIAlertAction(title: "Send", style: .default) { [weak self] _ in
            guard let self else { ack(false, "undelivered"); return }
            self.confirmingPrompt = false
            guard self.tiles[id]?.web === web, self.accepts(id, document) else { ack(false, "undelivered"); return }
            guard self.isWorking?(id) != true else { PagesHaptics.error(); ack(false, "busy"); return }
            self.deliver(id, prompt, ack: ack)
        })
        presenter.present(alert, animated: true)
    }

    /// The prompt goes to the tile's bot (`send` says why when it can't, with an error buzz).
    private func deliver(_ id: String, _ prompt: String, ack: (Bool, String?) -> Void) {
        tiles[id]?.lastIntent = Date()
        guard send?(id, prompt) == true else { ack(false, "undelivered"); return }
        Haptics.play(.light)
        ack(true, nil)
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        guard let (id, live) = tiles.first(where: { $0.value.web === webView }), live.source == source(id),
              action.targetFrame?.isMainFrame == true else { decisionHandler(.cancel); return }
        let file = live.file
        if url.isFileURL, !live.document.committed || (url.fragment != nil && url.query == webView.url?.query),
           url.resolvingSymlinksInPath().standardizedFileURL.path == file.resolvingSymlinksInPath().standardizedFileURL.path {
            decisionHandler(.allow)
            return
        }
        if action.navigationType == .linkActivated, accepts(id, live.document.token), let host { LinkOpener.open(url, from: host) }
        // Disallow all non-allowlisted subframe navigations (blocks loopback, LAN, data:, javascript:, and external URLs).
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // A same-file reload initiated by the page can reuse the entire WKWebView.
        guard let (id, live) = tiles.first(where: { $0.value.web === webView }), let navigation else { return }
        guard live.navigation === navigation, live.source == source(id) else { return }
        tiles[id]?.document.committed = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let (id, live) = tiles.first(where: { $0.value.web === webView }), let navigation,
              live.navigation === navigation, live.source == source(id), live.document.committed else { return }
        guard active else { return }
        tiles[id]?.document.finished = true
        tiles[id]?.document.interrupted = false
        readButtons(webView, id: id, token: live.document.token)
        fitZoom(webView)
        guard webView.alpha < 1 else { return }
        UIView.animate(withDuration: HQMotion.reduced ? 0 : 0.2) { webView.alpha = 1 }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(webView, navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failed(webView, navigation)
    }

    private func failed(_ webView: WKWebView, _ navigation: WKNavigation?) {
        guard let navigation, let (id, live) = tiles.first(where: { $0.value.web === webView }),
              live.navigation === navigation, live.source == source(id) else { return }
        tiles[id]?.document = Document()
        tiles[id]?.document.interrupted = true
        tiles[id]?.navigation = nil
        AppLog.note("pages", "live tile load failed")
    }

    /// [mac-tiles] As the tile's picture (`PageSnapshots.draw`): a page that doesn't fit its tile over the zoom is shown
    /// at the tile's own size, not grown and cut off. The box asks again when its size or zoom changes.
    private func fitZoom(_ webView: WKWebView) {
        guard let web = webView as? LiveTileWeb, let box = web.superview as? LiveTileBox else { return }
        box.checkFit(web)
    }

    // MARK: VoiceOver

    /// The tile is one element for VoiceOver (its name, its menu's actions): the page's buttons are actions on it too.
    func buttons(_ id: String) -> [String] { isRunning(id) ? tiles[id]?.buttons ?? [] : [] }

    /// Presses the page's button with these words, as a tap on it would.
    func press(_ id: String, button words: String) {
        guard let live = tiles[id], accepts(id, live.document.token) else { return }
        let web = live.web
        web.callAsyncJavaScript("if(window.__hqTileDocument!==token)return false;" + Self.pressScript,
                                arguments: ["words": words, "token": live.document.token.uuidString], in: nil, in: .page) { _ in }
    }

    private func readButtons(_ web: WKWebView, id: String, token: UUID) {
        web.evaluateJavaScript(Self.buttonsScript) { [weak self, weak web] value, _ in
            guard let self, let web, self.tiles[id]?.web === web, self.accepts(id, token) else { return }
            let words = value as? [String] ?? []
            guard self.tiles[id]?.buttons != words else { return }
            self.tiles[id]?.buttons = words
            self.onChange?(id)
        }
    }

    private static let buttonSelector = "[data-hermes-send],button,[role=button],input[type=button],input[type=submit]"
    private static let buttonWords = #"function w(e){return (e.getAttribute('aria-label')||e.innerText||e.value||e.title||'').trim().replace(/\s+/g,' ').slice(0,60)}"#
    /// The page's buttons' words (twelve at most, each once).
    static let buttonsScript = "(function(){" + buttonWords + "var l=document.querySelectorAll('" + buttonSelector + "'),o=[];"
        + "for(var i=0;i<l.length&&o.length<12;i++){var t=w(l[i]);if(t&&o.indexOf(t)<0)o.push(t)}return o})()"
    /// The first button with `words` clicked (a function body: `callAsyncJavaScript` hands it `words`).
    static let pressScript = buttonWords + "var l=document.querySelectorAll('" + buttonSelector + "');"
        + "for(var i=0;i<l.length;i++){if(w(l[i])===words){l[i].click();return true}}return false;"

    /// The web content process went away (memory): the tile shows its picture until it's read again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let id = tiles.first(where: { $0.value.web === webView })?.key else { return }
        AppLog.note("pages", "live tile's page process ended")
        drop(id)
        if active, onScreen?().contains(id) == true, let pin = pin?(id), hasRoom() {
            read(pin, fresh: needsFreshRead.contains(id) || fileIsFresh?(pin) != true)
        }
    }

    // MARK: The tile's own script

    /// After the theme prelude: no text selection or callout (a hold is the tile's menu), a tap on nothing pressable
    /// opens the tile, and `hermes.refresh()`. Pressable: links, form controls, `data-hermes-send`, `[onclick]`,
    /// `[role=button]`, `[data-hq-tap]`, or anything the page styles with a pointer cursor.
    static let tileScript = """
    (function(){var s=document.createElement('style');\
    s.textContent=':where(html,body){-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;overflow:hidden}';\
    (document.head||document.documentElement).appendChild(s);\
    function post(m){try{window.webkit.messageHandlers.hermesTile.postMessage(m)}catch(e){}}\
    window.hermes=window.hermes||{};window.hermes.refresh=function(){post({refresh:true})};\
    function pressable(t){for(var e=t;e&&e.nodeType===1;e=e.parentElement){\
    if(e.matches('a[href],button,input,select,textarea,label,summary,details,[data-hermes-send],[onclick],[role=button],[data-hq-tap]'))return true;\
    if(getComputedStyle(e).cursor==='pointer')return true}return false}\
    document.addEventListener('click',function(e){if(e.defaultPrevented||pressable(e.target))return;post({open:true})},false);})();
    """
}

/// The tiles' message handler without the web views keeping LiveTiles alive.
private final class LiveTileHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// A live tile's web view in its Grid cell (the view moves to whichever cell shows the tile now).
struct LiveTileHost: UIViewRepresentable {
    let web: WKWebView
    /// [mac-tiles] The tile's zoom (`ArtifactsViewController.tileZoom`).
    var zoom: CGFloat = 1

    func makeUIView(context: Context) -> LiveTileBox {
        let box = LiveTileBox()
        box.backgroundColor = .clear
        box.clipsToBounds = true
        return box
    }

    func updateUIView(_ box: LiveTileBox, context: Context) {
        box.zoom = zoom
        box.setNeedsLayout()
        guard web.superview !== box else { return }
        web.removeFromSuperview()
        box.addSubview(web)
    }
}

/// [mac] The live tile's box: its page lays out in the box's size over the app's scale and is drawn grown by it, as
/// its picture is (`PageSnapshots.Shape.frame`'s zoom), so its words are the size of the app's own. At 1 (a phone at
/// 100 %) the page fills the box as before.
final class LiveTileBox: UIView {
    /// The page's zoom, as its picture's (`PageSnapshots.Shape.frame`).
    var zoom: CGFloat = 1

    override func layoutSubviews() {
        super.layoutSubviews()
        // [mac-tiles] A new size or zoom (the tile's size changed, the window's width moved the zoom): the page is tried
        // over the zoom again, as its picture is drawn again for the new shape.
        let shape = FitShape(size: bounds.size, zoom: zoom)
        let changed = shape != fitShape
        if changed {
            fitShape = shape
            for case let web as LiveTileWeb in subviews { web.unzoomed = false }
        }
        defer { if changed { for case let web as LiveTileWeb in subviews { checkFit(web) } } }
        for web in subviews {
            let zoom = (web as? LiveTileWeb)?.unzoomed == true ? 1 : max(0.5, self.zoom)
            web.transform = .identity
            web.frame = CGRect(x: 0, y: 0, width: (bounds.width / zoom).rounded(), height: (bounds.height / zoom).rounded())
            web.transform = zoom == 1 ? .identity : CGAffineTransform(scaleX: zoom, y: zoom)
            web.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    private struct FitShape: Equatable { var size: CGSize; var zoom: CGFloat }
    private var fitShape: FitShape?

    /// [mac-tiles] Does the page fit the tile over the zoom? Asked once the page has laid out at the new size, and once
    /// more for a page that builds itself from script after it loads. A page that doesn't fit is shown at the tile's
    /// own size (`LiveTileWeb.unzoomed`), as `PageSnapshots.draw` pictures it; only a new size or zoom tries again.
    func checkFit(_ web: LiveTileWeb) {
        guard zoom != 1, !bounds.isEmpty, !web.unzoomed, let shape = fitShape else { return }
        let fits = "(function(){var d=document.documentElement;return d.scrollHeight<=Math.min(d.clientHeight,innerHeight)+1&&d.scrollWidth<=d.clientWidth+1})()"
        for delay in [0.25, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak web] in
                guard let self, let web, web.superview === self, self.fitShape == shape, !web.unzoomed, !web.isLoading else { return }
                web.evaluateJavaScript(fits) { [weak self, weak web] value, _ in
                    guard let self, let web, value as? Bool == false, web.superview === self, self.fitShape == shape else { return }
                    web.unzoomed = true
                    self.setNeedsLayout()
                }
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        #if targetEnvironment(macCatalyst)
        /// [mac] A right-click (or Control-click) on a live tile is the tile's, not its page's: the web view's own menu
        /// (Cut, Copy, Paste, Speech) came up where the tile's (Open, Size, Move to Page…) belongs. The box takes the
        /// click, so the Tiles page's context menu answers it; left clicks still reach the page's buttons.
        if let event, event.buttonMask.contains(.secondary) || event.modifierFlags.contains(.control),   // system-ink-ok: the mouse's right button, not a colour
           hit != nil, hit !== self { return self }
        #endif
        return hit
    }

    /// Mac pass round 4: until its page has drawn, the web view is see-through (the picture shows) and UIKit skips it,
    /// so the empty box took the click and nothing opened: after launch, after a scroll that remade the view, or while a
    /// page still fetched a script, font or picture, clicks on the tile did nothing. A click then opens the tile.
    private lazy var openTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(openUndrawn))
        tap.cancelsTouchesInView = false   // a drawn page's own buttons keep their clicks
        addGestureRecognizer(tap)
        return tap
    }()

    private var undrawn: LiveTileWeb? {
        (subviews.first { $0 is LiveTileWeb } as? LiveTileWeb).flatMap { $0.alpha < 0.01 ? $0 : nil }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer === openTap ? undrawn != nil : super.gestureRecognizerShouldBegin(recognizer)
    }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        _ = openTap
        // [mac-tiles] A page moved in from another box (a reused cell, Favorites) is tried over the zoom afresh here.
        if subview is LiveTileWeb { fitShape = nil; setNeedsLayout() }
    }

    @objc private func openUndrawn() {
        undrawn?.openTile?()
    }
}

/// [live-tiles] A live tile's web view: it knows how to open its tile (a click before its page has drawn).
final class LiveTileWeb: WKWebView {
    var openTile: (() -> Void)?
    /// [mac-tiles] Its page doesn't fit the tile over the zoom: shown at the tile's own size (`LiveTileBox.checkFit`).
    var unzoomed = false
}
