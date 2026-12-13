#if targetEnvironment(macCatalyst)
import ObjectiveC
import os
import UIKit

/// Unified frosted-glass outer window shell for the Mac app.
/// Bridges via ObjC runtime to the backing AppKit `NSWindow` to enable true behind-window
/// translucency (`NSVisualEffectView` with `.behindWindow` blending), window dragging from custom
/// chrome strips, and exact traffic-light geometry alignment.
@MainActor
enum MacGlassShell {
    /// Inset between the floating content canvas card and the window's trailing/bottom edges (app pts; ≈ 7.7 screen pts).
    /// [mac-polish-1209] Owner, after build 1630: keep this lip. The canvas sits a little inside the see-through window
    /// on every side; running it flush to the right and bottom edges (choice B, 1630) was undone.
    static let canvasInset: CGFloat = MacIdiom.pt(10)
    /// Continuous corner radius of the floating content canvas card (app pts; ≈ 11.5 screen pts, concentric with macOS window corners).
    static let canvasCornerRadius: CGFloat = MacCanvas.cornerRadius
    /// Top safe-area inset inside `macCanvas` so navigation bars (which UIKit otherwise pins at y = 10 pt) breathe
    /// cleanly below the 15 pt top corner border while keeping left list, chat, and inspector headers level (app pts).
    static let canvasTopInset: CGFloat = MacCanvas.topInset
    /// Unified leading inset for list-pane titles inside `macCanvas` (matches `ListGutter.side` so titles and rows share one rail).
    static let canvasTitleLeading: CGFloat = MacCanvas.leading
    /// Height of the unified top chrome / workspace tab bar aligned dead-center with the traffic lights (app pts; ≈ 35.4 screen pts).
    static let topBarHeight: CGFloat = MacIdiom.pt(46)

    /// UserDefaults key for opting out of Mac window translucency (defaults to `true` when unset).
    nonisolated static let transparencyKey = "hqn.macWindowTransparency"
    /// Posted on main whenever the user toggles Window Transparency in Settings › Appearance.
    nonisolated static let transparencyDidChange = Notification.Name("hq.macGlassShell.transparencyDidChange")
    nonisolated private static let transparencyCache = OSAllocatedUnfairLock<Bool?>(initialState: nil)

    /// User preference for Mac window transparency (`true` unless explicitly turned off in Settings › Appearance).
    nonisolated static var userTransparencyEnabled: Bool {
        transparencyCache.withLock { cached in
            if let cached { return cached }
            let defaults = UserDefaults.standard
            let value = defaults.object(forKey: transparencyKey) == nil || defaults.bool(forKey: transparencyKey)
            cached = value
            return value
        }
    }

    /// Updates the user's Window Transparency preference and refreshes every open Mac window immediately.
    static func setUserTransparencyEnabled(_ enabled: Bool) {
        transparencyCache.withLock { $0 = enabled }
        UserDefaults.standard.set(enabled, forKey: transparencyKey)
        NotificationCenter.default.post(name: transparencyDidChange, object: nil)
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for window in ws.windows { apply(to: window) }
        }
    }

    /// Whether live behind-window glass and subtle canvas translucency are active right now.
    nonisolated static var isTransparencyEnabled: Bool {
        !HQAccessibility.reduceTransparency && userTransparencyEnabled
    }

    private static var effectViewKey: UInt8 = 0
    private static var configuredKey: UInt8 = 0
    private static var nsWindowCacheKey: UInt8 = 0
    private static var trafficMetricsCacheKey: UInt8 = 0
    private static var followingSystemAppearance = false

    /// Maps UIKit's explicit window appearance override to an AppKit `NSAppearance` name.
    /// Returns `nil` for `.unspecified` (System) so `NSWindow.appearance = nil` inherits macOS's
    /// live system appearance and updates automatically whenever the Mac switches Light ↔ Dark.
    nonisolated static func nsAppearanceName(for overrideStyle: UIUserInterfaceStyle) -> String? {
        switch overrideStyle {
        case .dark: "NSAppearanceNameDarkAqua"
        case .light: "NSAppearanceNameAqua"
        case .unspecified: nil
        @unknown default: nil
        }
    }

    private static func followSystemAppearance() {
        guard !followingSystemAppearance else { return }
        followingSystemAppearance = true
        guard let center = (NSClassFromString("NSDistributedNotificationCenter") as? NSObject.Type)?
            .value(forKey: "defaultCenter") as? NotificationCenter else { return }
        center.addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { _ in
            Task { @MainActor in
                // macOS updates AppKit's effectiveAppearance asynchronously right after the distributed notice.
                for delayMs in [0, 180] {
                    if delayMs > 0 { try? await Task.sleep(for: .milliseconds(delayMs)) }
                    for scene in UIApplication.shared.connectedScenes {
                        guard let ws = scene as? UIWindowScene else { continue }
                        for window in ws.windows {
                            if window.rootViewController is RootSplitController { apply(to: window) }
                            window.updateTraitsIfNeeded()
                            UINavigationBar.hqSyncPinnedStyles(in: window)
                        }
                    }
                }
            }
        }
    }

    private final class TrafficMetricsCache {
        var windowSize: CGSize
        var scale: CGFloat
        var midY: CGFloat
        var maxX: CGFloat
        init(windowSize: CGSize, scale: CGFloat, midY: CGFloat, maxX: CGFloat) {
            self.windowSize = windowSize; self.scale = scale; self.midY = midY; self.maxX = maxX
        }
    }

    private final class WeakNSObjectBox {
        weak var value: NSObject?
        init(_ value: NSObject) { self.value = value }
    }

    /// Applies behind-window vibrancy to the backing AppKit `NSWindow` of `window`, and synchronizes
    /// its appearance and transparency state. Safe to call repeatedly on trait/theme/setting changes.
    static func apply(to window: UIWindow?) {
        guard let window else { return }
        // [transparency-off-blank] Owner 2026-12-01 ("The app crashes when you turn off transparency mode"): the
        // switch painted every window of the scene solid, the system's own overlay window (text effects, above the
        // app's) among them, so the whole app sat under one flat sheet until the next launch. Only the app's own
        // windows are painted; the system's stay clear.
        guard window.windowLevel == .normal, !NSStringFromClass(type(of: window)).hasPrefix("UIText") else { return }
        followSystemAppearance()
        let solid = !isTransparencyEnabled
        let overrideStyle = window.overrideUserInterfaceStyle
        let effectiveTraits = overrideStyle == .unspecified
            ? window.traitCollection
            : window.traitCollection.modifyingTraits { $0.userInterfaceStyle = overrideStyle }
        let dark = effectiveTraits.userInterfaceStyle == .dark

        window.isOpaque = solid
        window.backgroundColor = solid ? fallbackShellColor.resolvedColor(with: effectiveTraits) : .clear
        window.layer.isOpaque = solid
        window.layer.backgroundColor = (solid ? fallbackShellColor.resolvedColor(with: effectiveTraits) : UIColor.clear).cgColor

        guard let nsWindow = nsWindow(for: window) else {
            // The AppKit NSWindow attaches slightly after `willConnectTo`; retry shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak window] in
                guard let window else { return }
                Self.applyIfWindowPresent(window, attempt: 1)
            }
            return
        }
        configure(nsWindow: nsWindow, for: window, dark: dark, solid: solid)
    }

    private static func applyIfWindowPresent(_ window: UIWindow, attempt: Int) {
        guard window.windowScene != nil else { return }
        if let nsWindow = nsWindow(for: window) {
            let overrideStyle = window.overrideUserInterfaceStyle
            let dark = (overrideStyle == .unspecified ? window.traitCollection.userInterfaceStyle : overrideStyle) == .dark
            configure(nsWindow: nsWindow, for: window, dark: dark, solid: !isTransparencyEnabled)
            NotificationCenter.default.post(name: didAttachWindow, object: window)
        } else if attempt < 10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak window] in
                guard let window else { return }
                Self.applyIfWindowPresent(window, attempt: attempt + 1)
            }
        }
    }

    /// Posted once the backing `NSWindow` is located so chrome bars can snap to exact traffic-light coordinates.
    static let didAttachWindow = Notification.Name("hq.macGlassShell.didAttachWindow")

    /// Queries the exact vertical midpoint and trailing edge of the native macOS traffic-light buttons in `window` points.
    /// Cached per window for a given `(bounds.size, displayScale)` so `layoutSubviews()` on top bars never runs 3× AppKit KVC lookups per frame.
    static func trafficLightsMetrics(in window: UIWindow?) -> (midY: CGFloat, maxX: CGFloat) {
        guard let window, window.bounds.width > 0 else { return (25, 92) }
        let displayScale = window.traitCollection.displayScale
        if let cached = objc_getAssociatedObject(window, &trafficMetricsCacheKey) as? TrafficMetricsCache,
           cached.windowSize == window.bounds.size, abs(cached.scale - displayScale) < 0.01 {
            return (cached.midY, cached.maxX)
        }
        guard let nsWindow = nsWindow(for: window),
              let frame = (nsWindow.value(forKey: "frame") as? NSValue)?.cgRectValue,
              frame.width > 0 else {
            return (25, 92)
        }
        let buttonSel = NSSelectorFromString("standardWindowButton:")
        let convertSel = NSSelectorFromString("convertRect:toView:")
        guard nsWindow.responds(to: buttonSel) else { return (25, 92) }
        typealias ButtonFn = @convention(c) (NSObject, Selector, Int) -> NSObject?
        typealias ConvertFn = @convention(c) (NSObject, Selector, CGRect, NSObject?) -> CGRect
        let getButton = unsafeBitCast(nsWindow.method(for: buttonSel), to: ButtonFn.self)
        let scale = window.bounds.width / frame.width
        var midYs: [CGFloat] = []
        var maxX: CGFloat = 0
        for kind in 0...2 {
            guard let btn = getButton(nsWindow, buttonSel, kind),
                  btn.responds(to: convertSel),
                  let local = (btn.value(forKey: "bounds") as? NSValue)?.cgRectValue else { continue }
            let rect = unsafeBitCast(btn.method(for: convertSel), to: ConvertFn.self)(btn, convertSel, local, nil)
            let top = (frame.height - rect.maxY) * scale
            let height = rect.height * scale
            midYs.append(top + height / 2)
            maxX = max(maxX, rect.maxX * scale)
        }
        guard !midYs.isEmpty else { return (25, 92) }
        let avgMidY = midYs.reduce(0, +) / CGFloat(midYs.count)
        let resultMaxX = max(84, maxX)
        objc_setAssociatedObject(
            window,
            &trafficMetricsCacheKey,
            TrafficMetricsCache(windowSize: window.bounds.size, scale: displayScale, midY: avgMidY, maxX: resultMaxX),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return (avgMidY, resultMaxX)
    }

    /// [mac-crisp] The vertical middle the top chrome's buttons and tabs share, in `view`'s points: the window buttons'
    /// own middle (measured, not `topBarHeight / 2`, which sat about 2 screen pt below them), clamped inside `height`.
    /// Before the NSWindow is found it is `height / 2`; views relayout on `didAttachWindow`.
    static func chromeMidY(in view: UIView, height: CGFloat) -> CGFloat {
        guard let window = view.window, nsWindow(for: window) != nil else { return height / 2 }
        let metrics = trafficLightsMetrics(in: window)
        let local = view.convert(CGPoint(x: 0, y: metrics.midY), from: window).y
        guard local.isFinite else { return height / 2 }
        return min(max(local, height * 0.3), height * 0.7)
    }

    /// Starts a native macOS window drag using AppKit's `performWindowDragWithEvent:` and the current mouse event.
    static func beginWindowDrag(for window: UIWindow?) {
        guard let window, let nsWindow = nsWindow(for: window),
              let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let event = app.value(forKey: "currentEvent") as? NSObject else { return }
        let sel = NSSelectorFromString("performWindowDragWithEvent:")
        guard nsWindow.responds(to: sel) else { return }
        _ = nsWindow.perform(sel, with: event)
    }

    /// Soft neutral fallback color when Reduce Transparency is active (or during offscreen UIKit-only snapshots).
    /// Matches Sand's sidebar step (`#0E0E0E` dark / `#F5F5F5` light) so the outer chrome stays grounded and achromatic.
    /// [portal] Portal's frame is the desktop's window canvas (`ThemeResolver.portalCanvas`).
    nonisolated static let fallbackShellColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if set.isPortalDesktop { return ThemeResolver.portalCanvas(dark: dark).uiColor }
        if let palette = set.macSidebarPalette(dark: dark) { return palette.frame.uiColor }
        if set.isDefaultSkin {
            return dark ? UIColor(white: 14 / 255, alpha: 1)
                        : UIColor(white: 245 / 255, alpha: 1)
        }
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let page = set.tokens(dark: dark, increaseContrast: high).page.uiColor
        return adjusted(page, delta: dark ? -0.04 : -0.055)
    }

    /// Pure achromatic translucent veil over behind-window vibrancy so the outer sidebar & top chrome stay anchored
    /// on Sand's `#0E0E0E` (dark) / `#F5F5F5` (light) step without muddying into wallpaper color casts.
    /// [portal] Portal's veil is the desktop's window canvas, whole. The desktop thins its canvas to 71 % over its own
    /// window material (app/redesign/tokens/color.css:498-500; apps/shared/src/translucency.ts:136-137, :425-426), and
    /// what its running window then paints is the canvas itself: #0D0D1B in dark, #F2F2F2 in light (on-screen
    /// captures, 2026-12-10). The app's behind-window material is lighter: at the 80 % this veil had, the frame and
    /// the sidebar came out grey, #1D1D28, with no navy left (owner 2026-12-10: "does not look like the app"). So in
    /// Portal the frame is the canvas at full strength, and Window Transparency shows only through the card
    /// (`canvasSurfaceColor`, the stage's veil). Every other look keeps its share. Decided in one place,
    /// `PortalChrome.solidFrame`, which is waiting on the owner.
    nonisolated static let glassVeilColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if set.isPortalDesktop {
            let canvas = ThemeResolver.portalCanvas(dark: dark).uiColor
            return PortalChrome.solidFrame(set.state) ? canvas : canvas.withAlphaComponent(PortalChrome.frameVeil(dark: dark))
        }
        if let palette = set.macSidebarPalette(dark: dark) { return palette.frame.uiColor.withAlphaComponent(dark ? 0.8 : 0.92) }
        if set.isDefaultSkin {
            return dark ? UIColor(white: 14 / 255, alpha: 0.8)
                        : UIColor(white: 245 / 255, alpha: 0.92)
        }
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let page = set.tokens(dark: dark, increaseContrast: high).page.uiColor
        if dark {
            // A skin's frame is the skin's colour first and the desktop second, so it stays one piece with its canvas.
            return adjusted(page, delta: -0.02).withAlphaComponent(0.56)
        }
        return page.withAlphaComponent(0.56)
    }

    /// Opaque base tone of the floating content canvas (Sand pane: `#161616` dark / `#FFFFFF` light on default skins).
    /// [portal] Portal's is its page token, the desktop's stage.
    nonisolated static let canvasBaseColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let page = set.tokens(dark: dark, increaseContrast: high).page.uiColor
        if set.isPortalDesktop { return page }
        if set.isDefaultSkin {
            return dark ? UIColor(white: 22 / 255, alpha: 1) : .white
        }
        return dark ? adjusted(page, delta: 0.010) : page
    }

    /// Unified crisp surface for the floating content canvas (`RootSplitController.macCanvas`).
    /// Preserves Sand's clean figure-ground luminance separation (sidebar `#0E0E0E` -> pane `#161616` dark;
    /// sidebar `#F5F5F5` -> pane `#FFFFFF` light) while letting a subtle hint of vibrancy breathe through.
    /// [portal] Portal's is the veil the desktop lays over its canvas inside a conversation, about 94 % opaque in dark
    /// and 96 % in light (`ThemeResolver.portalStageVeil`).
    nonisolated static let canvasSurfaceColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if !isTransparencyEnabled {
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            return set.tokens(dark: dark, increaseContrast: high).page.uiColor
        }
        if set.isPortalDesktop { return ThemeResolver.portalStageVeil(dark: dark).uiColor }
        let base = canvasBaseColor.resolvedColor(with: traits)
        if clearCanvas(traits) {
            if set.state.desktopLook { return base.withAlphaComponent(dark ? 0.94 : 0.96) }
            return base.withAlphaComponent(dark ? 0.92 : 0.96)
        }
        if set.isDefaultSkin {
            return base.withAlphaComponent(dark ? 0.94 : 0.97)
        }
        return base.withAlphaComponent(dark ? 0.84 : 0.90)
    }

    /// [mac-inside-glass] Whether the card is the half-clear one: Window Transparency on, no skin, and either the
    /// Hermes Look (its words sit on a slightly firmer card) or replies in bubbles (with Reply Bubbles off in the
    /// plain look the words would stand on the desktop's colour with nothing behind them).
    /// [portal] Never in Portal, under Nous or Hermes Portal alike: its card is the desktop's stage, near solid
    /// (`canvasSurfaceColor`), so its box, cards and Settings column keep Portal's own surfaces.
    nonisolated static func clearCanvas(_ traits: UITraitCollection) -> Bool {
        guard isTransparencyEnabled else { return false }
        if traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast { return false }
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if set.isPortalDesktop { return false }
        // [mac-ui-audit 2026-12-04] Owner: the Hermes look is "all see-through, like Native" too. Its replies are
        // plain words, so its card keeps a little more body (`canvasSurfaceColor`).
        let noSkin = set.state.skinID == SkinCatalog.defaultID || set.state.skinID == SkinCatalog.iosID
        return noSkin && (set.state.desktopLook || !set.state.appliedPlainReplies)
    }

    /// [mac-inside-glass] [type-mac-light] A whisper-light neutral reply tint on the Mac canvas: softly separates bot
    /// replies from the page without drawing heavy grey slabs (dark `#1B1B1B` @ 80 % over `#161616`, light `#F7F7F7` @
    /// 92 % over `#FFFFFF` on default skins; softened `botBubble` on custom skins). Drawn in the Native Look only: the
    /// Hermes Look writes a reply straight on the page.
    nonisolated static let replyFrostColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if !set.usesDefaultNeutrals {
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            return set.tokens(dark: dark, increaseContrast: high).botBubble.uiColor.withAlphaComponent(dark ? 0.80 : 0.92)
        }
        return dark ? UIColor(white: 27 / 255, alpha: 0.80)
                    : UIColor(white: 247 / 255, alpha: 0.92)
    }
    /// [type-mac-light] Borderless on default skins at normal contrast so bot bubbles stay airy instead of boxed;
    /// custom skins keep a whisper hairline. [portal] So does Portal, under Nous and Hermes Portal alike: where its
    /// High Contrast boxes a reply, the box's line is the desktop app's hairline (`strokeTertiary`).
    nonisolated static let replyFrostEdge = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if !set.usesDefaultNeutrals {
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            return set.tokens(dark: dark, increaseContrast: high).strokeTertiary.uiColor
        }
        return .clear
    }
    /// Elevated composer input surface (`#1F1F1F` dark / `#FFFFFF` light on default skins; `elevated` on custom skins).
    /// The box takes it on the half-clear card only (`clearCanvas`), so never in Portal, whose box is its `editor` token.
    nonisolated static let composerFrostColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if !set.usesDefaultNeutrals {
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            return set.tokens(dark: dark, increaseContrast: high).elevated.uiColor.withAlphaComponent(dark ? 0.92 : 0.96)
        }
        return dark ? UIColor(white: 31 / 255, alpha: 0.92)
                    : UIColor(white: 1, alpha: 1.0)
    }

    /// [mac-inside-glass] The Settings column's surface: none on the half-clear card, the card's base otherwise.
    nonisolated static let settingsColumnColor = UIColor { @Sendable traits in
        clearCanvas(traits) ? .clear : canvasBaseColor.resolvedColor(with: traits)
    }

    // [refine 2026-12-08] `canvasBarVeilColor`, a veil for the top of the chat that nothing drew, is deleted: the
    // chat's bar has no band, and no token waits here to bring one back.

    /// The backing a titled page's bar takes inside the glass canvas once rows scroll under it (`MacWindow.pageBar`;
    /// at rest that bar has no background, so the header is the page itself with no strip). At 0.42 a
    /// row's label showed through under the title; this is near solid, as a bar over rows is. The base alone made a
    /// white strip over a light page (ten steps brighter, the canvas lets a little desktop through and a grouped page
    /// adds its tint), so it is nudged to where such a page lands.
    /// [portal] In Portal a page's band is the window canvas, as the desktop paints it (portal-artwork.css:323-329).
    nonisolated static let canvasPageBarVeilColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        if ThemeTable.set(generation: traits[ThemeGenerationTrait.self]).isPortalDesktop {
            return ThemeResolver.portalCanvas(dark: dark).uiColor
        }
        return adjusted(canvasBaseColor.resolvedColor(with: traits), delta: dark ? 0.03 : -0.04).withAlphaComponent(0.92)
    }

    /// Crisp hairline seam separating the floating canvas card from the outer shell (Sand secondary border: 10% dark / 10% light).
    /// [portal] Portal's is the desktop frame's one-pixel hairline (portal-shell.css:157-161), the tertiary stroke.
    nonisolated static let canvasBorderColor = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        if set.isPortalDesktop {
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            return set.tokens(dark: dark, increaseContrast: high).strokeTertiary.uiColor
        }
        if !set.isDefaultSkin {
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            return set.tokens(dark: dark, increaseContrast: high).strokeSecondary.uiColor
        }
        return dark ? UIColor(white: 245 / 255, alpha: 0.08) : UIColor(white: 28 / 255, alpha: 0.10)
    }

    nonisolated private static func adjusted(_ color: UIColor, delta: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
        return UIColor(red: min(max(r + delta, 0), 1),
                       green: min(max(g + delta, 0), 1),
                       blue: min(max(b + delta, 0), 1),
                       alpha: a)
    }

    #if DEBUG
    /// [mac-inside-glass] The stand-in desktop of `-HQDebugGlassDesk` (see `MacShellBackdrop.refresh`): drawn soft and
    /// pulled toward light or dark, roughly as the window's material leaves a desktop, with the frame's veil over it.
    static func debugDesk(_ name: String, dark: Bool, veil: UIColor) -> UIImage {
        let size = CGSize(width: dp(1600), height: dp(1000))
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor { UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
        let (base, blobs, count, radius): (UIColor, [UIColor], Int, ClosedRange<CGFloat>) = switch name {
        case "vivid": (rgb(27, 20, 64), [rgb(122, 60, 255), rgb(10, 166, 201), rgb(31, 174, 90), rgb(224, 161, 26)], 9, 420...700)
        case "busy": (rgb(40, 60, 90), [rgb(250, 90, 60), rgb(255, 220, 80), rgb(60, 160, 250), rgb(250, 250, 250), rgb(20, 20, 30), rgb(80, 200, 120)], 70, 90...220)
        case "white": (.white, [], 0, 1...2)
        case "yellow": (rgb(245, 205, 40), [], 0, 1...2)
        default: (rgb(233, 228, 245), [rgb(255, 179, 209), rgb(154, 208, 255), rgb(255, 210, 138), rgb(182, 240, 196)], 9, 420...700)
        }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            base.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            for index in 0..<count {
                let colour = blobs[index % blobs.count]
                let centre = CGPoint(x: next() * size.width, y: next() * size.height)
                let reach = radius.lowerBound + next() * (radius.upperBound - radius.lowerBound)
                guard let gradient = CGGradient(colorsSpace: nil, colors: [colour.cgColor, colour.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) else { continue }
                cg.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: reach, options: [])
            }
            (dark ? rgb(28, 29, 33).withAlphaComponent(0.56) : rgb(236, 236, 238).withAlphaComponent(0.56)).setFill()
            context.fill(CGRect(origin: .zero, size: size), blendMode: .normal)
            veil.setFill()
            context.fill(CGRect(origin: .zero, size: size), blendMode: .normal)
        }
    }
    #endif

    // MARK: - AppKit Bridge

    private static func configure(nsWindow: NSObject, for uiWindow: UIWindow, dark: Bool, solid: Bool) {
        // 1. Window transparency & transparent titlebar.
        setBool(nsWindow, selector: "setOpaque:", value: solid)
        setBool(nsWindow, selector: "setTitlebarAppearsTransparent:", value: true)
        if let nsColorClass = NSClassFromString("NSColor") as? NSObject.Type,
           let clearColor = nsColorClass.perform(NSSelectorFromString("clearColor"))?.takeUnretainedValue() as? NSObject {
            let bgSel = NSSelectorFromString("setBackgroundColor:")
            if nsWindow.responds(to: bgSel) { _ = nsWindow.perform(bgSel, with: clearColor) }
        }

        // 2. Match AppKit NSAppearance to UIKit's explicit Light/Dark override, and clear it (`nil`) in System mode
        // so `NSWindow` inherits macOS's live system appearance when the computer switches Light ↔ Dark.
        let setAppSel = NSSelectorFromString("setAppearance:")
        if nsWindow.responds(to: setAppSel) {
            var appearance: NSObject?
            if let name = nsAppearanceName(for: uiWindow.overrideUserInterfaceStyle),
               let appearanceClass = NSClassFromString("NSAppearance") as? NSObject.Type {
                let namedSel = NSSelectorFromString("appearanceNamed:")
                if appearanceClass.responds(to: namedSel) {
                    appearance = appearanceClass.perform(namedSel, with: name as NSString)?.takeUnretainedValue() as? NSObject
                }
            }
            typealias SetAppearanceFn = @convention(c) (NSObject, Selector, NSObject?) -> Void
            unsafeBitCast(nsWindow.method(for: setAppSel), to: SetAppearanceFn.self)(nsWindow, setAppSel, appearance)
        }

        // 3. Install or update the behind-window NSVisualEffectView inside NSWindow.contentView.
        guard let contentView = nsWindow.value(forKey: "contentView") as? NSObject else { return }
        let effectView = existingOrNewEffectView(in: contentView, for: uiWindow)
        if let effectView {
            // NSVisualEffectBlendingModeBehindWindow = 0
            setInt(effectView, selector: "setBlendingMode:", value: 0)
            // NSVisualEffectMaterialPopover (6) delivers rich, luminous behind-window frosted translucency
            // in both Dark and Light appearances without washing out grey like .hudWindow (13) or flattening
            // into opaque grey like .sidebar (7) in Light Mode.
            setInt(effectView, selector: "setMaterial:", value: 6)
            // NSVisualEffectStateFollowsWindowActiveState = 0: the glass goes quiet when the window is in the background,
            // as every Mac window's does (Inactive = 2 when transparency is off).
            setInt(effectView, selector: "setState:", value: solid ? 2 : 0)
            setBool(effectView, selector: "setHidden:", value: solid)
        }

        // 4. Ensure Catalyst's hosting layer doesn't paint an opaque background over the NSVisualEffectView.
        clearHostingBackgrounds(in: contentView, excluding: effectView)

        if objc_getAssociatedObject(uiWindow, &configuredKey) == nil {
            objc_setAssociatedObject(uiWindow, &configuredKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            let subviewNames = ((contentView.value(forKey: "subviews") as? [NSObject]) ?? []).map { NSStringFromClass(type(of: $0)) }
            AppLog.note("mac", "glass shell attached to NSWindow (dark=\(dark), solid=\(solid), subviews=\(subviewNames.joined(separator: ",")))")
        }
    }

    private static func existingOrNewEffectView(in contentView: NSObject, for uiWindow: UIWindow) -> NSObject? {
        if let existing = objc_getAssociatedObject(uiWindow, &effectViewKey) as? NSObject {
            if let bounds = (contentView.value(forKey: "bounds") as? NSValue)?.cgRectValue {
                setRect(existing, selector: "setFrame:", value: bounds)
            }
            return existing
        }
        guard let effectClass = NSClassFromString("NSVisualEffectView") as? NSObject.Type else { return nil }
        let bounds = (contentView.value(forKey: "bounds") as? NSValue)?.cgRectValue ?? .zero
        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("initWithFrame:")
        guard let initMethod = class_getInstanceMethod(effectClass, initSel),
              let allocated = (effectClass as AnyObject).perform(allocSel)?.takeUnretainedValue() else { return nil }
        typealias InitFrameFn = @convention(c) (AnyObject, Selector, CGRect) -> Unmanaged<AnyObject>?
        let initFn = unsafeBitCast(method_getImplementation(initMethod), to: InitFrameFn.self)
        guard let view = initFn(allocated, initSel, bounds)?.takeRetainedValue() as? NSObject else { return nil }
        // NSViewWidthSizable (2) | NSViewHeightSizable (16) = 18
        setUInt(view, selector: "setAutoresizingMask:", value: 18)
        setBool(view, selector: "setWantsLayer:", value: true)

        let subviews = (contentView.value(forKey: "subviews") as? [NSObject]) ?? []
        let addPosSel = NSSelectorFromString("addSubview:positioned:relativeTo:")
        if let first = subviews.first, contentView.responds(to: addPosSel) {
            typealias AddPosFn = @convention(c) (NSObject, Selector, NSObject, Int, NSObject?) -> Void
            // NSWindowBelow = -1
            unsafeBitCast(contentView.method(for: addPosSel), to: AddPosFn.self)(contentView, addPosSel, view, -1, first)
        } else {
            let addSel = NSSelectorFromString("addSubview:")
            if contentView.responds(to: addSel) { _ = contentView.perform(addSel, with: view) }
        }
        objc_setAssociatedObject(uiWindow, &effectViewKey, view, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return view
    }

    private static func clearHostingBackgrounds(in view: NSObject, excluding effectView: NSObject?, depth: Int = 0) {
        guard depth < 4 else { return }
        if view === effectView { return }
        if let layer = view.value(forKey: "layer") as? CALayer {
            layer.isOpaque = false
            layer.backgroundColor = nil
        }
        guard let subviews = view.value(forKey: "subviews") as? [NSObject] else { return }
        for sub in subviews where sub !== effectView {
            let cls = NSStringFromClass(type(of: sub))
            if cls.contains("UINS") || cls.contains("Scene") || cls.contains("Catalyst") || cls.contains("Hosting") {
                clearHostingBackgrounds(in: sub, excluding: effectView, depth: depth + 1)
            }
        }
    }

    static func nsWindow(for window: UIWindow) -> NSObject? {
        if let box = objc_getAssociatedObject(window, &nsWindowCacheKey) as? WeakNSObjectBox,
           let cached = box.value {
            return cached
        }
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return nil }
        let uiWindowsSel = NSSelectorFromString("uiWindows")
        guard let found = windows.first(where: {
            $0.responds(to: uiWindowsSel) && (($0.value(forKey: "uiWindows") as? [UIWindow])?.contains { $0 === window } ?? false)
        }) else { return nil }
        objc_setAssociatedObject(window, &nsWindowCacheKey, WeakNSObjectBox(found), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return found
    }

    private static func setBool(_ target: NSObject, selector: String, value: Bool) {
        let sel = NSSelectorFromString(selector)
        guard target.responds(to: sel) else { return }
        typealias Fn = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(target.method(for: sel), to: Fn.self)(target, sel, value)
    }

    private static func setInt(_ target: NSObject, selector: String, value: Int) {
        let sel = NSSelectorFromString(selector)
        guard target.responds(to: sel) else { return }
        typealias Fn = @convention(c) (NSObject, Selector, Int) -> Void
        unsafeBitCast(target.method(for: sel), to: Fn.self)(target, sel, value)
    }

    private static func setUInt(_ target: NSObject, selector: String, value: UInt) {
        let sel = NSSelectorFromString(selector)
        guard target.responds(to: sel) else { return }
        typealias Fn = @convention(c) (NSObject, Selector, UInt) -> Void
        unsafeBitCast(target.method(for: sel), to: Fn.self)(target, sel, value)
    }

    private static func setRect(_ target: NSObject, selector: String, value: CGRect) {
        let sel = NSSelectorFromString(selector)
        guard target.responds(to: sel) else { return }
        typealias Fn = @convention(c) (NSObject, Selector, CGRect) -> Void
        unsafeBitCast(target.method(for: sel), to: Fn.self)(target, sel, value)
    }
}

/// UIKit backdrop placed behind all subviews of `RootSplitController` on Mac.
/// Stays whisper-translucent over the AppKit `NSVisualEffectView`, switching to a solid calm surface
/// under Reduce Transparency.
final class MacShellBackdrop: UIView {
    private var themeToken: NSObjectProtocol?
    private var a11yToken: NSObjectProtocol?
    private var prefToken: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isOpaque = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) {
            (view: MacShellBackdrop, _) in view.refresh()
        }
        themeToken = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        a11yToken = NotificationCenter.default.addObserver(forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        prefToken = NotificationCenter.default.addObserver(forName: MacGlassShell.transparencyDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        if let themeToken { NotificationCenter.default.removeObserver(themeToken) }
        if let a11yToken { NotificationCenter.default.removeObserver(a11yToken) }
        if let prefToken { NotificationCenter.default.removeObserver(prefToken) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    #if DEBUG
    private var debugDeskView: UIImageView?
    override func layoutSubviews() {
        super.layoutSubviews()
        debugDeskView?.frame = bounds
    }
    #endif

    func refresh() {
        let solid = !MacGlassShell.isTransparencyEnabled
        backgroundColor = solid ? MacGlassShell.fallbackShellColor : MacGlassShell.glassVeilColor
        #if DEBUG
        // [mac-inside-glass] `-HQDebugGlassDesk pastel|vivid|busy|white|yellow`: a stand-in desktop under the frame's
        // veil, for pictures of the see-through window (a capture of one window leaves the real desktop out, and the
        // app's sandbox reads no picture file).
        if !solid, let name = UserDefaults.standard.string(forKey: "HQDebugGlassDesk") {
            let dark = traitCollection.userInterfaceStyle == .dark
            let veil = MacGlassShell.glassVeilColor.resolvedColor(with: traitCollection)
            let desk = debugDeskView ?? {
                let view = UIImageView()
                view.contentMode = .scaleAspectFill
                view.clipsToBounds = true
                addSubview(view)
                debugDeskView = view
                return view
            }()
            let picture = MacGlassShell.debugDesk(name, dark: dark, veil: veil)
            desk.image = picture
            desk.frame = bounds
            desk.isHidden = false
        } else {
            debugDeskView?.isHidden = true
        }
        #endif
        MacGlassShell.apply(to: window)
    }
}
#endif
