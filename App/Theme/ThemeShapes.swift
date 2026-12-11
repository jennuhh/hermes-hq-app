// desktoplook: shapes and metrics that change with the Desktop Look (spec 3x-desktoplook §3.5, §5.1). Look off:
// the value passed in, untouched.

import SwiftUI
import UIKit

nonisolated enum HQShape {
    /// [portal] `surface` and `toolCard` are the redesigned desktop app's own steps (`portalRadius`); in any other look
    /// both are `card`, so a call that names one draws what it drew as a card. `pill` and `tag` are the two pills the
    /// desktop gives a corner of its own (the model pill, a badge); in any other look both are `capsule`.
    nonisolated enum Role: CaseIterable { case inline, control, card, bubble, field, capsule, pill, tag, tile, group, sheet, surface, toolCard }

    /// The desktop's corners scaled proportionally from `base` (default `ThemeTable.desktopRadius`, 4 pt by default,
    /// matching phone-ui-desktop.css:59-66 at 4 pt: inline 2, control/tile 3, card/bubble/field/capsule/group 4, sheet 8).
    /// [portal] With no `base` given, the redesigned desktop app's own corner for the role where they are drawn
    /// (`ThemeState.portalOwnShape`: Portal with Appearance › Corners left alone). A `base` given is always the scale.
    /// The desktop's corners are lengths measured on its screen (a 6 px code card, a 15 px settings card), so they
    /// are drawn as screen points (`ChatMetrics.portalPoints`): through `dp` the Mac drew each at 77 %.
    static func desktopRadius(_ role: Role, base: CGFloat? = nil) -> CGFloat {
        if base == nil, ThemeTable.portalOwnShape { return ChatMetrics.portalPoints(portalRadius(role)) }
        let r = max(0, base ?? CGFloat(ThemeTable.desktopRadius))
        // [mac-idiom] In design points: the corners were tuned on the iPad idiom's 77 %.
        switch role {
        case .inline: return dp((r * 0.5).rounded())
        case .control, .tile: return dp((r * 0.75).rounded())
        case .card, .bubble, .field, .capsule, .pill, .tag, .group, .surface, .toolCard: return dp(r)
        case .sheet: return dp(r == 0 ? 0 : (r <= 4 ? r * 2 : min(28, r + 4)))
        }
    }

    /// [portal] The redesigned desktop app's corner for a role, in its own pixels (app/redesign/tokens/shape.css; the
    /// rem values at the 16px root, styles.css:494). Chip, control, card and floating are what the look's scale gives
    /// at its 4 pt default; the rest are steps that scale has no place for.
    static func portalRadius(_ role: Role) -> CGFloat {
        switch role {
        case .inline, .tag: 2          // --portal-radius-chip, shape.css:6 (a badge: portal-controls.css:638-640)
        // --portal-radius-control, shape.css:8: "Buttons, inputs, selects" (:7). A form field is an input. `capsule`
        // is derived: the desktop has no one pill (a badge is 2 px, the model pill 8, an avatar fully round), and
        // what the app still draws with this role are its small buttons and status pills, the desktop's controls.
        case .control, .field, .capsule: 3
        case .card: 4                  // --portal-radius-card, shape.css:10
        case .bubble, .surface: 6      // --portal-radius-surface, shape.css:17 (redesign.css:666, :845, :1433, :1482)
        // --portal-radius-floating, shape.css:19; the composer's model and effort pills take it too
        // (portal-composer.css:1127-1131).
        case .sheet, .pill: 8
        case .tile, .toolCard: 12      // --portal-radius-tile, shape.css:13 (redesign.css:892, :1295, :1424)
        // --portal-radius-settings-card = --portal-radius-frame, shape.css:29-30: a grouped page's card
        // (`DesktopRows.groupRadius`).
        case .group: 15
        }
    }

    /// `standard` with the look off; the desktop's corner for the role with it on, never rounder than `standard`.
    static func radius(_ standard: CGFloat, _ role: Role) -> CGFloat {
        ThemeTable.desktopLook ? min(standard, desktopRadius(role)) : standard
    }

    /// Sand concentric nested radius (`outer - inset`, clamped to `minimum`): keeps inner cards, rows, and pills
    /// sharing the exact same corner center point as their parent container.
    static func concentric(outer: CGFloat, inset: CGFloat, minimum: CGFloat = 6) -> CGFloat {
        guard outer > 0 else { return 0 }
        return max(minimum, (outer - inset).rounded())
    }

    /// List and sheet gutter: 20 pt in the Desktop Look (phone-ui-desktop.css:349-351).
    static func gutter(_ standard: CGFloat) -> CGFloat { ThemeTable.current.state.desktopLook ? dp(20) : standard }

    /// A 1 pt line: on the Mac, on whole screen pixels (`line`). iPhone and iPad: 1.
    static var hairline: CGFloat { line(1) }

    // MARK: Lines on whole pixels

    // [Mac AAA 2026-11-16] Feel list D33. The iPad idiom drew the layout at 77 %, so a line given in the app's points
    // lands between pixels: an iPhone hairline (1 / displayScale) came out at 0.39 px on a 1× display and 0.77 px on a
    // Retina one, a 1 pt line at 0.77 / 1.54 px; side by side they read as blurred and uneven. These two are the one
    // way to size a line: `pixel` is the thinnest sharp line (exactly one screen pixel), `line` any other width snapped
    // to whole pixels. The window is drawn straight into AppKit's backing store, so the pixels per point that count
    // are the screen's (`NSScreen.backingScaleFactor`), not UIKit's `displayScale`. iPhone and iPad: unchanged.

    /// One screen pixel in the app's points: replaces `1 / max(1, traitCollection.displayScale)`. `scale`: the view's
    /// `displayScale` (what the iPhone and the iPad use; the Mac reads its screen).
    static func pixel(_ scale: CGFloat) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        return 1 / (MacTypeSteps.catalyst * macBacking)
        #else
        return 1 / max(1, scale)
        #endif
    }

    /// A line `points` wide (the app's points), on the Mac rounded to whole screen pixels and never under one.
    static func line(_ points: CGFloat) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        guard points > 0 else { return 0 }
        let perPoint = MacTypeSteps.catalyst * macBacking
        // [mac-idiom] `points` in design points (× 0.77 under the Mac idiom): the same pixels as in the iPad idiom.
        return max(1, (points * MacIdiom.design * perPoint).rounded()) / perPoint
        #else
        return points
        #endif
    }

    /// [mac-polish-1209] A one-pixel horizontal rule centred on `y` (in its own view's points). On the Mac its top is
    /// snapped to a whole screen pixel of that view, so it draws as one sharp row: placed at `y - pixel / 2` it
    /// straddled two rows at half strength on a 1x screen (table and list row lines). iPhone and iPad: unchanged.
    /// `view`: the view whose coordinates `y` is in. Given, the top snaps through the window's coordinates (as the
    /// message box does, `pixelNudge`), so a view whose own origin sits between pixels still gets one sharp row;
    /// without it, its own coordinates.
    @MainActor static func rule(x: CGFloat, y: CGFloat, width: CGFloat, scale: CGFloat, in view: UIView? = nil) -> CGRect {
        let hairline = pixel(scale)
        var top = y - hairline / 2
        #if targetEnvironment(macCatalyst)
        if let view, view.window != nil {
            top += pixelNudge(view.convert(CGPoint(x: x, y: top), to: nil).y)
        } else {
            let perPoint = MacTypeSteps.catalyst * macBacking
            top = (top * perPoint).rounded() / perPoint
        }
        #endif
        return CGRect(x: x, y: top, width: width, height: hairline)
    }

    #if targetEnvironment(macCatalyst)
    /// [Mac AAA 2026-11-16] How far to move a line whose edge is at `at` (window points) so it starts on a whole screen
    /// pixel: a point position lands at `at × 0.77 × backing` screen pixels, so a one-pixel line placed on UIKit's own
    /// grid (0.5 pt) mostly straddled two pixel rows and drew as a soft grey pair (Status & Maintenance's cards).
    static func pixelNudge(_ at: CGFloat) -> CGFloat {
        let perPoint = MacTypeSteps.catalyst * macBacking
        let pixels = at * perPoint
        return (pixels.rounded() - pixels) / perPoint
    }

    // [mac-polish-1209] `dp()`, `MacIdiom.half` and every hairline read this thousands of times per layout, so the
    // read is a plain load with no lock: the value is written only by `refreshMacBacking` (first use, and the screen /
    // backing notifications), and a whole CGFloat load or store is a single aligned 8-byte access. The lock serialises
    // the rare refresh only. It is no longer cleared on every app activation (the key window's screen moved it back and
    // forth mid-session).
    // Multi-display caveat: a Mac with a 1x and a Retina display can still change the value when a window moves between
    // them (NSWindowDidChangeBackingProperties). Sizes worked out after that use the new screen's pixels, while values
    // already frozen (static lets, constraint constants) keep the old ones until they are rebuilt or the app restarts;
    // at worst some edges land on half points on the 1x screen, as before this change. One display: never changes.
    nonisolated(unsafe) private static var cachedMacBacking: CGFloat = 0
    nonisolated(unsafe) private static var macBackingObserved = false
    private static let macBackingLock = NSLock()

    /// Screen pixels per Mac point where the app's windows are (1 on a 1080p display, 2 on a Retina one). Lock-free
    /// read of the cached value; computed once, refreshed only when the screens or a window's backing change.
    static var macBacking: CGFloat {
        let cached = cachedMacBacking
        if cached > 0 { return cached }
        return refreshMacBacking(window: nil)
    }

    /// [mac-polish-1209] Works out pixels per point (from `window`'s backing when a notification names one, else the
    /// main screen), stores it, and on first use installs the notifications that call it again.
    @discardableResult private static func refreshMacBacking(window: NSObject?) -> CGFloat {
        macBackingLock.lock()
        defer { macBackingLock.unlock() }
        if !macBackingObserved {
            macBackingObserved = true
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSApplicationDidChangeScreenParametersNotification"), object: nil,
                queue: nil) { _ in refreshMacBacking(window: nil) }
            NotificationCenter.default.addObserver(
                forName: Notification.Name("NSWindowDidChangeBackingPropertiesNotification"), object: nil,
                queue: nil) { note in refreshMacBacking(window: note.object as? NSObject) }
        }
        #if DEBUG
        // [mac-polish-1209] -HQDebugMacBacking 1: lay out for a 1x screen on a Retina one, so a capture shows the 1x
        // layout's half-point edges as odd pixel rows (checks on a machine without a 1x display).
        let forced = UserDefaults.standard.double(forKey: "HQDebugMacBacking")
        if forced >= 1 {
            cachedMacBacking = forced
            return forced
        }
        #endif
        var factor = (window?.value(forKey: "backingScaleFactor") as? NSNumber).map { CGFloat($0.doubleValue) }
        if factor == nil {
            let screens = NSClassFromString("NSScreen") as? NSObject.Type
            let screen = (screens?.value(forKey: "mainScreen") as? NSObject)
                ?? (screens?.value(forKey: "screens") as? [NSObject])?.first
            factor = (screen?.value(forKey: "backingScaleFactor") as? NSNumber).map { CGFloat($0.doubleValue) }
        }
        let scale = max(1, factor ?? 2)
        cachedMacBacking = scale
        return scale
    }
    #endif

    /// Bubbles carry no inline time; all dates and times sit in centered chat headers.
    static func showsTime(mine: Bool) -> Bool { false }

    /// A reply in the Desktop Look has no bubble: its text sits on the page margin, with no padding kept for a bubble
    /// that is not drawn and no face column beside it (owner, 2026-10-14: the reply looked indented). High Contrast
    /// boxes it like your own message (owner, 2026-10-26) unless Chat Bubbles › Reply Bubbles is off, so it keeps the
    /// bubble's padding only then. [plain-replies] In the iOS look, when Chat Bubbles › Reply Bubbles is off (owner 2026-11-15).
    static var plainReplies: Bool { ThemeTable.current.state.appliedPlainReplies }
}

/// Sand 3-layer elevation recipe: crisp translucent hairline rim + tight key shadow + soft ambient lift.
/// Automatically adapts between Dark and Light modes and stays flat in Desktop Look or High Contrast.
@MainActor enum HQElevation {
    enum Level { case inline, card, popover, modal }

    static func apply(_ level: Level, to view: UIView, radius: CGFloat, rim: UIColor? = nil) {
        let layer = view.layer
        let traits = view.traitCollection
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        if Theme.isDesktop || high {
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            return
        }
        let dark = traits.userInterfaceStyle == .dark
        let (opacity, blur, offsetY): (Float, CGFloat, CGFloat) = switch level {
        case .inline:  (dark ? 0.24 : 0.06, dark ? 4 : 3, 1)
        case .card:    (dark ? 0.28 : 0.075, dark ? 8 : 6, dark ? 2 : 1.5)
        case .popover: (dark ? 0.42 : 0.11, dark ? 16 : 12, dark ? 5 : 3)
        case .modal:   (dark ? 0.50 : 0.14, dark ? 22 : 18, dark ? 8 : 5)
        }
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = opacity
        layer.shadowRadius = blur
        layer.shadowOffset = CGSize(width: 0, height: offsetY)
        if view.bounds.width > 0 && view.bounds.height > 0 {
            layer.shadowPath = UIBezierPath(roundedRect: view.bounds, cornerRadius: radius).cgPath
        }
        if let rim {
            layer.borderWidth = HQShape.pixel(traits.displayScale)
            layer.borderColor = rim.resolvedColor(with: traits).cgColor
        }
    }

    static func clear(_ view: UIView) {
        view.layer.shadowOpacity = 0
        view.layer.shadowPath = nil
    }
}

/// Sand translucent semantic tint recipe: soft 10-12% color wash + 20-24% translucent hairline rim + calibrated ink.
nonisolated enum HQSemanticTint {
    static func fill(_ tone: UIColor) -> UIColor {
        UIColor { @Sendable traits in
            let dark = traits.userInterfaceStyle == .dark
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            let alpha: CGFloat = high ? (dark ? 0.20 : 0.16) : (dark ? 0.13 : 0.10)
            return tone.resolvedColor(with: traits).withAlphaComponent(alpha)
        }
    }

    static func border(_ tone: UIColor) -> UIColor {
        UIColor { @Sendable traits in
            let dark = traits.userInterfaceStyle == .dark
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            let alpha: CGFloat = high ? (dark ? 0.44 : 0.36) : (dark ? 0.24 : 0.20)
            return tone.resolvedColor(with: traits).withAlphaComponent(alpha)
        }
    }
}

/// [Mac AAA 2026-11-16] A pill: iOS's capsule with the look off; the Desktop Look's 4 pt box with it on (its brand is
/// square corners: round chips in it, as Marketplace's Install, read as borrowed from the iPhone).
nonisolated struct HQPill: InsettableShape {
    var desktop = ThemeTable.current.state.desktopLook
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: inset, dy: inset)
        return desktop
            ? RoundedRectangle(cornerRadius: HQShape.desktopRadius(.capsule), style: .continuous).path(in: box)
            : Capsule().path(in: box)
    }

    func inset(by amount: CGFloat) -> HQPill {
        var shape = self
        shape.inset += amount
        return shape
    }
}

/// [Mac AAA 2026-11-16] The app's one SwiftUI hairline: `HQShape.hairline` thick (one screen pixel on the Mac) and, on
/// the Mac, moved by under a pixel to where its edge lands on a whole screen pixel given where it really is in the
/// window. A line only one pixel wide that SwiftUI placed on the point grid still smeared over two pixel rows (R9).
/// `length`: a fixed length along the line (nil: what it is offered). `-HQDebugHairlines YES` (DEBUG) writes each
/// line's screen-pixel edge to the app's log. iPhone and iPad: the plain rectangle.
struct HQHairline: View {
    var axis: Axis = .horizontal
    var color = Color(uiColor: HQPalette.separator)
    var length: CGFloat?

    var body: some View {
        let width = axis == .vertical ? HQShape.hairline : length
        let height = axis == .horizontal ? HQShape.hairline : length
        #if targetEnvironment(macCatalyst)
        // The line is drawn inside a reader of its own place, moved there and then, with no state: a nudge kept in
        // state re-rendered the view, and in the Desktop Look's segment strip at 150 % that fed back into the strip's
        // own sizing and never settled.
        Color.clear
            .frame(width: width, height: height)
            .overlay {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .global)
                    let at = axis == .horizontal ? frame.minY : frame.minX
                    let nudge = HQShape.pixelNudge(at)
                    #if DEBUG
                    let _ = HQHairline.note(axis: axis, at: at, nudge: nudge)
                    #endif
                    Rectangle().fill(color)
                        .offset(x: axis == .vertical ? nudge : 0, y: axis == .horizontal ? nudge : 0)
                }
            }
            .accessibilityHidden(true)
        #else
        Rectangle().fill(color).frame(width: width, height: height).accessibilityHidden(true)
        #endif
    }

    #if DEBUG && targetEnvironment(macCatalyst)
    /// `-HQDebugHairlines YES`: each line's screen-pixel edge in the app's log (it must be whole, ± 0.01).
    static func note(axis: Axis, at: CGFloat, nudge: CGFloat) {
        guard UserDefaults.standard.bool(forKey: "HQDebugHairlines") else { return }
        let pixels = (at + nudge) * MacTypeSteps.catalyst * HQShape.macBacking
        let off = abs(pixels - pixels.rounded())
        AppLog.note("mac", String(format: "hairline %@ at %.3f pt → screen px %.3f (%@)", axis == .horizontal ? "y" : "x",
                                  at, pixels, off <= 0.01 ? "whole" : "OFF GRID"))
    }
    #endif
}
