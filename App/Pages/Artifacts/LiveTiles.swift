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

    private struct Live {
        let web: WKWebView
        var file: URL
        /// The theme the page was drawn with (a change of look or mode updates it).
        var themeKey: String
        var readAt = Date()
        var lastIntent = Date.distantPast
        var shownAt = Date()
        /// The page's buttons by their words, as last drawn (VoiceOver presses them from the tile's actions).
        var buttons: [String] = []
    }

    private var tiles: [String: Live] = [:]
    private var reading: Set<String> = []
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

    init(host: UIViewController) {
        self.host = host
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
            }
        })
    }

    isolated deinit {
        watch?.cancel()
        idleDropTask?.cancel()
        for live in tiles.values {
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
        return PageSnapshots.shared.head(path: path, context: context)?.live == true
    }

    /// Its live view is up (it takes the tile's taps then).
    func isRunning(_ id: String) -> Bool { tiles[id] != nil }

    /// [tiles-v2] True when this tile wants to run live but is currently shown as a static picture because the
    /// `limit` (8) live web views on screen are full.
    func isCapped(_ pin: ArtifactPin) -> Bool {
        isLive(pin) && !isRunning(pin.id) && !reading.contains(pin.id) && !hasRoom()
    }

    /// The live web view for a tile (made and loaded the first time), or nil while its page is read.
    func view(for pin: ArtifactPin, traits: UITraitCollection) -> WKWebView? {
        guard isLive(pin) else { return nil }
        if var live = tiles[pin.id] {
            live.shownAt = Date()
            let themeKey = HTMLPageSheet.themeKey(traits)
            let changed = live.themeKey != themeKey
            if changed { live.themeKey = themeKey }
            tiles[pin.id] = live
            if changed { applyTheme(id: pin.id, live: live, traits: traits) }
            return live.web
        }
        guard hasRoom() else { return nil }
        // Reuse the kept file only when this page was pictured recently (`fileIsFresh`). Otherwise that copy is from
        // the last time the app read it, which is what a tile kept showing after the app sat open.
        read(pin, fresh: fileIsFresh?(pin) != true)
        return nil
    }

    /// Updates every running live tile to match `traits` in place, falling back to reload only when scripts/canvases need it.
    func updateTheme(_ traits: UITraitCollection) {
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
        web.overrideUserInterfaceStyle = traits.userInterfaceStyle == .dark ? .dark : .light
        handTheme(web, traits: traits)
        guard !web.isLoading, web.alpha >= 0.01 else {
            web.loadPageFile(file)
            return
        }
        web.evaluateJavaScript(HTMLPageSheet.applyThemeScript(traits)) { [weak self, weak web] value, error in
            guard let self, let web, self.tiles[id]?.web === web, self.tiles[id]?.themeKey == expectedKey else { return }
            if error != nil || (value as? String) == "reload" || (value as? Bool) == true {
                web.loadPageFile(self.tiles[id]?.file ?? file)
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
        guard let path = pin.gatewayPath, let context = context?(pin), reading.insert(pin.id).inserted else { return }
        Task { [weak self] in
            let url = try? await MediaLoader.shared.file(path: path, name: pin.label, context: context,
                                                         progressKey: "live-tile|" + path, fresh: fresh)
            guard let self else { return }
            self.reading.remove(pin.id)
            guard let url else { AppLog.note("pages", "live tile not read"); return }
            if var live = self.tiles[pin.id] {
                live.file = url
                live.readAt = Date()
                self.tiles[pin.id] = live
                live.web.loadPageFile(url)
                return
            }
            self.make(pin.id, file: url)
        }
    }

    private func make(_ id: String, file: URL) {
        // The oldest shown off screen gives way past the limit; with every live tile on screen this one stays a picture.
        while tiles.count >= Self.limit {
            guard let oldest = leastRecent() else { return }
            drop(oldest)
        }
        let traits = host?.traitCollection ?? HTMLPageSheet.pageTraits(dark: false)
        let themeKey = HTMLPageSheet.themeKey(traits)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(LiveTileHandler(self), name: "hermes")
        config.userContentController.add(LiveTileHandler(self), name: "hermesTile")
        let web = LiveTileWeb(frame: .zero, configuration: config)
        web.openTile = { [weak self] in self?.open?(id) }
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
        handTheme(web, traits: traits)
        tiles[id] = Live(web: web, file: file, themeKey: themeKey)
        web.loadPageFile(file)
        AppLog.trace("pages", "live tile started (\(tiles.count) live)")
        onChange?(id)
    }

    private func handTheme(_ web: WKWebView, traits: UITraitCollection) {
        let content = web.configuration.userContentController
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: HTMLPageSheet.prelude(traits, talks: true), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: Self.tileScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    private func drop(_ id: String) {
        guard let live = tiles.removeValue(forKey: id) else { return }
        live.web.stopLoading()
        live.web.pauseAllMediaPlayback()
        live.web.loadHTMLString("", baseURL: nil)
        live.web.removeFromSuperview()
        live.web.configuration.userContentController.removeAllScriptMessageHandlers()
        onChange?(id)
    }

    /// The tile's file read again and drawn (its bot answered a button, its job ran, the person pulled to refresh).
    func reload(_ id: String) {
        guard tiles[id] != nil, let pin = pin?(id) else { return }
        read(pin, fresh: true)
    }

    /// The app came back, or the link did, with these tiles still up. Reads a page whose own refresh is due, and any
    /// page last read longer ago than `olderThan` (it has no refresh tag, so the schedule never asked). One read each.
    /// True when a read was started. Starts the schedule if it had stopped.
    @discardableResult
    func catchUp(olderThan seconds: TimeInterval, now: Date = Date()) -> Bool {
        let any = refreshDue(now: now, olderThan: seconds)
        if watch == nil { watch(true) }
        return any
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
        guard on else {
            let ranked = tiles.sorted { $0.value.shownAt > $1.value.shownAt }.map(\.key)
            for id in ranked.dropFirst(Self.warmLimit) { drop(id) }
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
        watch?.cancel()
        watch = nil
        idleDropTask?.cancel()
        idleDropTask = nil
        for id in Array(tiles.keys) { drop(id) }
    }

    @discardableResult
    private func refreshDue(now: Date = Date(), olderThan: TimeInterval? = nil) -> Bool {
        var any = false
        for (id, live) in tiles {
            guard let pin = pin?(id) else { continue }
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
        return PageSnapshots.shared.head(path: path, context: context)?.refreshSeconds
    }

    // MARK: The page talks

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let web = message.webView,
              let id = tiles.first(where: { $0.value.web === web })?.key else { return }
        let body = message.body as? [String: Any] ?? [:]
        if message.name == "hermesTile" {
            if body["open"] as? Bool == true { open?(id) }
            if body["refresh"] as? Bool == true { reload(id) }
            return
        }
        guard message.name == "hermes", let intent = body["id"] as? Int else { return }
        let prompt = (body["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ack: (Bool, String?) -> Void = { ok, error in
            let result = ok ? "{ok:true}" : "{ok:false,error:'\(error ?? "undelivered")'}"
            web.evaluateJavaScript("window.__hermesAck && window.__hermesAck(\(intent), \(result))")
        }
        guard !prompt.isEmpty else { ack(false, "empty"); return }
        // Rejected, never cut, as the opened page does (HTMLPageSheet): a sentence at human speed.
        guard prompt.count <= HTMLPageSheet.maxIntentLength else { ack(false, "too_long"); return }
        // [tiles-v2] Block duplicate live-tile actions while a turn is already running on this tile.
        if isWorking?(id) == true { PagesHaptics.error(); ack(false, "busy"); return }
        guard let live = tiles[id] else { ack(false, "undelivered"); return }
        // One a second: a second tap sooner waits out the second (one at most; any more are refused with a buzz).
        let wait = 1 - Date().timeIntervalSince(live.lastIntent)
        guard wait > 0 else { deliver(id, prompt, ack: ack); return }
        guard !waiting.contains(id) else { PagesHaptics.error(); ack(false, "throttled"); return }
        waiting.insert(id)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self else { return }
            self.waiting.remove(id)
            guard self.tiles[id]?.web === web else { ack(false, "undelivered"); return }
            guard self.isWorking?(id) != true else { PagesHaptics.error(); ack(false, "busy"); return }
            self.deliver(id, prompt, ack: ack)
        }
    }

    /// Tiles with a button's prompt waiting out the one-a-second limit.
    private var waiting: Set<String> = []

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
        let file = tiles.first(where: { $0.value.web === webView })?.value.file
        if url.isFileURL, url.path == file?.path { decisionHandler(.allow); return }
        if action.navigationType == .linkActivated, let host { LinkOpener.open(url, from: host) }
        decisionHandler(action.targetFrame?.isMainFrame == false && !url.isFileURL ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        readButtons(webView)
        fitZoom(webView)
        guard webView.alpha < 1 else { return }
        UIView.animate(withDuration: HQMotion.reduced ? 0 : 0.2) { webView.alpha = 1 }
    }

    /// [mac-tiles] As the tile's picture (`PageSnapshots.draw`): a page that doesn't fit its tile over the zoom is shown
    /// at the tile's own size, not grown and cut off. The box asks again when its size or zoom changes.
    private func fitZoom(_ webView: WKWebView) {
        guard let web = webView as? LiveTileWeb, let box = web.superview as? LiveTileBox else { return }
        box.checkFit(web)
    }

    // MARK: VoiceOver

    /// The tile is one element for VoiceOver (its name, its menu's actions): the page's buttons are actions on it too.
    func buttons(_ id: String) -> [String] { tiles[id]?.buttons ?? [] }

    /// Presses the page's button with these words, as a tap on it would.
    func press(_ id: String, button words: String) {
        guard let web = tiles[id]?.web else { return }
        web.callAsyncJavaScript(Self.pressScript, arguments: ["words": words], in: nil, in: .page) { _ in }
    }

    private func readButtons(_ web: WKWebView) {
        web.evaluateJavaScript(Self.buttonsScript) { [weak self, weak web] value, _ in
            guard let self, let web, let id = self.tiles.first(where: { $0.value.web === web })?.key else { return }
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
