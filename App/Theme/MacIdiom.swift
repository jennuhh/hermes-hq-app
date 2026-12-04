// [mac-idiom] The Mac app draws with the Mac idiom ("Optimize Interface for Mac", UIDeviceFamily 6): the window at
// 100 % on whole pixels, where the iPad idiom drew the iPad layout scaled to 77 % and every edge landed between pixels.
// The app's sizes were tuned on that 77 %, so `MacIdiom.design` turns one of those "design points" into a point on
// the screen: 0.77 under the Mac idiom, 1 everywhere else (the iPhone, the iPad, and a Mac build in the iPad idiom).

import SwiftUI
import UIKit

extension UIUserInterfaceIdiom {
    /// The iPad's layout: the iPad, and the Mac drawn with the Mac idiom, which answers `.mac` where the iPad idiom
    /// answered `.pad`.
    nonisolated var hqPadLike: Bool { self == .pad || self == .mac }
}

/// [mac-idiom] `value` design points in this window's points: × 0.77 on a half point under the Mac idiom, exactly
/// `value` on the iPhone and iPad. Every fixed length the app was laid out with (paddings, gaps, frames, corners,
/// constraint constants, literal font sizes) goes through here, so the Mac draws it at the size it had at 77 %.
@inline(__always) nonisolated func dp(_ value: CGFloat) -> CGFloat {
    MacIdiom.on ? (value * MacIdiom.design * 2).rounded() / 2 : value
}

nonisolated enum MacIdiom {
    /// The Mac idiom is on (`ThemeState.macIdiom`, read from Info.plist). Always false on the iPhone and iPad.
    static var on: Bool { ThemeState.macIdiom }
    /// A size tuned on the iPad idiom's 77 % window, in today's points: × 0.77 under the Mac idiom, else × 1.
    static let design: CGFloat = ThemeState.macIdiom ? 0.77 : 1
    /// `value` design points, on a whole point (lengths and gaps) under the Mac idiom; unchanged elsewhere.
    static func pt(_ value: CGFloat) -> CGFloat { on ? (value * design).rounded() : value }
    /// `value` design points, on a half point (paddings that want the finer step).
    static func half(_ value: CGFloat) -> CGFloat { on ? (value * design * 2).rounded() / 2 : value }
}

#if targetEnvironment(macCatalyst)
/// The app draws its own bars and buttons: under the Mac idiom they keep the iPad's behaviour rather than AppKit's.
/// Switches, sliders, segmented controls and SwiftUI's controls keep the Mac's own look.
@MainActor enum MacIdiomStyle {
    /// Navigation bars, through their appearance proxy, set once at launch before any window: each bar takes the iPad
    /// style as it joins a window, before its first layout. In the Mac style a bar moves its title and buttons into the
    /// window's NSToolbar (the app has none, `MacWindow`), so the chat lost its title. Buttons can't take it this way
    /// (a button whose style changes drops the image it was given): each is made with `hqPad()`.
    static func install() {
        guard MacIdiom.on else { return }
        UINavigationBar.appearance().preferredBehavioralStyle = .pad
        // An empty state's buttons (`UIContentUnavailableConfiguration.button`) are made inside the system's view, out
        // of reach of `hqPad()`: in the Mac style they dropped their configuration's fill and edge (Terminal's Turn On,
        // Jobs' New Job… came out as bare words). They are configuration buttons, which keep their look through the
        // change.
        UIButton.appearance(whenContainedInInstancesOf: [UIContentUnavailableView.self]).preferredBehavioralStyle = .pad
    }
}
#endif

/// [mac-idiom] Saved pane widths are kept in the window's own points. Under the Mac idiom those are screen points, so
/// each width has a key of its own there (`key`), filled once from the iPad idiom's key × 0.77 (`migrate`): the same
/// width on the screen, and the old key is left as it was for a build still in the iPad idiom (Debug copies share one
/// defaults file). On the iPhone and iPad, and a build in the iPad idiom, a key is itself.
nonisolated enum MacSavedWidth {
    /// Every saved width, by its iPad-idiom key.
    static let legacyKeys = [
        "HQListPaneWidth", "HQListPaneWidthNarrow", "HQMacInspectorWidth", "HQMacBrowserPaneWidth",
        "HQMacKanbanPanelWidth", "HQMacSidebarOpenWidth", "HQMacTasksWindowListWidth", "HQMacTasksSidebarWidth",
    ]
    static let suffix = ".macpt"
    static let migratedKey = "HQMacSavedWidthsInMacPoints"

    /// The key a width is kept under in this build.
    static func key(_ legacy: String) -> String { MacIdiom.on ? legacy + suffix : legacy }

    /// Once: the widths saved in the iPad idiom, carried over in screen points. Call before any width is read. A width
    /// put back to its default since (its key removed) stays removed.
    static func migrate(_ defaults: UserDefaults = .standard) {
        guard MacIdiom.on, !defaults.bool(forKey: migratedKey) else { return }
        for legacy in legacyKeys {
            let old = defaults.double(forKey: legacy)
            if old > 0, defaults.object(forKey: legacy + suffix) == nil {
                defaults.set((old * Double(MacIdiom.design)).rounded(), forKey: legacy + suffix)
            }
        }
        defaults.set(true, forKey: migratedKey)
    }
}

extension UIButton {
    /// [mac-idiom] One of the app's own buttons: the iPad's behaviour on the Mac too (Mac-style, a menu button draws
    /// AppKit's pop-up chevron and a configured one AppKit's push button). Asked for as the button is made: changed
    /// later, a button drops the image it was already given. A no-op on the iPhone and iPad.
    @discardableResult func hqPad() -> Self {
        preferredBehavioralStyle = .pad
        return self
    }
}

extension UIHostingConfiguration {
    /// [mac-idiom] The system's side margins (20 pt) in design points: the Mac idiom draws them at 100 %, where the iPad
    /// idiom's 77 % made them 15.4 pt on the screen, so every hosted card and row stood about 5 pt further in. Set first,
    /// so a site's own `.margins` still wins. Unchanged on the iPhone and iPad. `side`: the iPad idiom's own margin
    /// there, 16 in a grouped list's card (More's cards).
    func hqMargins(_ side: CGFloat = 20) -> Self {
        MacIdiom.on ? margins(.horizontal, side * MacIdiom.design) : self
    }
}

/// [mac-idiom] An empty state that stacks its two buttons, as the iPad idiom drew them: under the Mac idiom the system
/// set them side by side (Terminal's Turn On and Not Now). After the system's own layout, the second button goes under
/// the first with the iPad idiom's gaps, both centred, and the whole column moves so it stays centred. A plain
/// `UIContentUnavailableView` on the iPhone and iPad.
final class HQStackedEmptyStateView: UIContentUnavailableView {
    override func layoutSubviews() {
        super.layoutSubviews()
        guard MacIdiom.on, let column = subviews.first(where: { $0 is UIScrollView }) else { return }
        column.layoutIfNeeded()
        let buttons = column.subviews.compactMap { $0 as? UIButton }.filter { !$0.isHidden }
        guard buttons.count == 2 else { return }
        let first = buttons[0].frame, second = buttons[1].frame
        guard abs(first.minY - second.minY) < 1 else { return }  // Already stacked.
        let config = configuration as? UIContentUnavailableConfiguration
        let others = column.subviews.filter { ($0 is UILabel || $0 is UIImageView) && !$0.isHidden && $0.alpha > 0 }
        guard let words = others.map(\.frame.maxY).max(), let top = others.map(\.frame.minY).min() else { return }
        // The iPad idiom's gaps on the screen, measured against it (points, as drawn): the Mac idiom's own defaults,
        // which `hqScaled()` carried over, left 3.5 pt less above the buttons, and its push buttons' frames stand 1 pt
        // outside the bezel, so 10.5 here shows the iPad idiom's 11 pt between them.
        let above = (config?.textToButtonPadding ?? 8) + 3.5, between: CGFloat = 10.5
        let height = words - top + above + first.height + between + second.height
        let middle = (top + max(first.maxY, second.maxY)) / 2   // The system's own centre for the column.
        let shift = (middle - height / 2 - top).rounded()
        for view in others { view.frame.origin.y += shift }
        let x = column.bounds.midX
        buttons[0].frame.origin = CGPoint(x: (x - first.width / 2).rounded(), y: words + shift + above)
        buttons[1].frame.origin = CGPoint(x: (x - second.width / 2).rounded(), y: buttons[0].frame.maxY + between)
    }
}

/// [mac-idiom] SwiftUI's `.borderedProminent` and `.bordered` as the iPad idiom drew them (a tinted capsule): under the
/// Mac idiom they turned into AppKit push buttons, grey whenever the window wasn't in front. The button's `.tint` still
/// colours it. In design points.
struct HQPadBorderedStyle: ButtonStyle {
    var prominent: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, dp(14))
            .padding(.vertical, dp(7))
            .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint))
            .background(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(.tint.opacity(0.15)), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : (enabled ? 1 : 0.45))
            .contentShape(Capsule())
    }
}

extension View {
    /// `.buttonStyle(.borderedProminent)` (or `.bordered`), kept in the iPad's look under the Mac idiom (`HQPadBorderedStyle`).
    @ViewBuilder func hqBorderedButtonStyle(prominent: Bool) -> some View {
        if MacIdiom.on {
            buttonStyle(HQPadBorderedStyle(prominent: prominent))
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}
