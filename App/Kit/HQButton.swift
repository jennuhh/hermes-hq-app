// [buttons] Owner 2026-12-05 (Grok Bot design study, step 2): one shared implementation of each common UI part, so
// every screen agrees. The app had 25 `ButtonStyle`s and about ten `UIButton.Configuration` factories, each drawing its
// own capsule, corner, padding and press. This is the one family:
//
//   role   primary (the accent), secondary (the quiet one beside it), plain (words only), destructive (red words),
//          icon (a glyph alone, round)
//   size   small (a card's or a row's buttons, 28 pt), regular (the default, 32 pt), large (a sheet's action, 44 pt)
//   look   Native (the iPhone look), the Desktop Look (`Theme.isDesktop`), the Mac (its push button, both looks)
//
// SwiftUI: `.hqButton(role, size:, glass:)`, or `HQButtonStyle` where a style value is needed. UIKit:
// `UIButton.Configuration.hq(role, size:, glass:)`. A button that floats over content (a photo, a call, the Terminal's
// keys) passes `glass: true` and keeps its glass everywhere, on the Mac too. A whole card or row that is a button is
// not one of these: it presses with `HQPressStyle`.
//
// The older names (`hqProminentButtonStyle`, `MacPushButtonStyle`, `hqGlass()`, `hqSheetAction()` …) forward here.

import SwiftUI
import UIKit

enum HQButtonRole: Equatable {
    case primary, secondary, plain, destructive, icon
}

enum HQButtonSize: Equatable {
    case small, regular, large

    /// The pill's least height, in design points: on the spacing scale (28, 32) or the touch target (44).
    var height: CGFloat {
        switch self {
        case .small: dp(28)
        case .regular: dp(32)
        case .large: GlassSheetKit.actionHeight
        }
    }

    /// The words' room either side and above and under.
    var insets: EdgeInsets {
        switch self {
        case .small, .regular: EdgeInsets(top: dp(6), leading: dp(12), bottom: dp(6), trailing: dp(12))
        case .large: EdgeInsets(top: GlassSheetKit.actionInsets.top, leading: GlassSheetKit.actionInsets.leading,
                                bottom: GlassSheetKit.actionInsets.bottom, trailing: GlassSheetKit.actionInsets.trailing)
        }
    }

    var textStyle: UIFont.TextStyle {
        switch self {
        case .small: .footnote
        case .regular: .subheadline
        case .large: .body
        }
    }

    @MainActor var font: Font {
        switch self {
        case .small: Font.hq(.footnote, weight: .semibold)
        case .regular: Font.hq(.subheadline, weight: .semibold)
        case .large: Font.hq(.body, weight: .semibold)
        }
    }
    @MainActor var uiFont: UIFont { HQFont.preferred(textStyle).pagesWeight(.semibold) }
}

/// Which drawing a button takes.
enum HQButtonLook: Equatable {
    case native, desktop, mac

    @MainActor static var current: HQButtonLook { DeviceWord.isMac ? .mac : Theme.isDesktop ? .desktop : .native }

    /// A glass button keeps its glass on the Mac (it floats over content); the Desktop Look still has no glass.
    @MainActor static func current(glass: Bool) -> HQButtonLook {
        glass ? (Theme.isDesktop ? .desktop : .native) : current
    }
}

enum HQButtonMetrics {
    /// The touch target's least height around a small or regular pill on the iPhone (stress round 1: 34 pt targets
    /// were too small).
    static let touchHeight: CGFloat = MacIdiom.pt(44)
    /// How far that target reaches past a regular pill, above and below. A one-line row pulls in by this much so the
    /// target overlaps the row's own padding rather than making the row taller.
    static let targetOverhang: CGFloat = MacIdiom.pt(10)
    static let pressedAlpha: CGFloat = HQAlpha.secondary
    static let disabledAlpha: CGFloat = HQAlpha.disabled
}

// MARK: - SwiftUI

/// The family's drawing in SwiftUI. `look` nil: the look in use.
struct HQButtonStyle: ButtonStyle {
    var role: HQButtonRole
    var size: HQButtonSize = .regular
    var look: HQButtonLook? = nil
    /// Native: interactive Liquid Glass under the words (a capsule standing in a header, over a photo).
    var glass = false
    /// The button stands on a solid card (never card-coloured; large only).
    var onCard = false
    /// Fills its row's width (a call page's actions).
    var fullWidth = false
    /// A fill or ink of the screen's own (a call's green Call, red End Call); nil: the role's.
    var fill: Color? = nil
    var ink: Color? = nil

    init(_ role: HQButtonRole, size: HQButtonSize = .regular, look: HQButtonLook? = nil, glass: Bool = false,
         onCard: Bool = false, fullWidth: Bool = false, fill: Color? = nil, ink: Color? = nil) {
        self.role = role; self.size = size; self.look = look; self.glass = glass; self.onCard = onCard
        self.fullWidth = fullWidth; self.fill = fill; self.ink = ink
    }

    func makeBody(configuration: Configuration) -> some View {
        HQButtonBody(style: self, label: configuration.label, pressed: configuration.isPressed,
                     destructiveRole: configuration.role == .destructive)
    }
}

/// A view, so the environment (enabled, font, glass sheet) is read where the button stands, also when an older style
/// forwards here.
private struct HQButtonBody<Label: View>: View {
    var style: HQButtonStyle
    var label: Label
    var pressed: Bool
    var destructiveRole: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.font) private var font
    @Environment(\.hqGlassSheet) private var onGlassSheet
    @Environment(\.dynamicTypeSize) private var typeSize

    private var role: HQButtonRole { destructiveRole && style.role != .primary ? .destructive : style.role }

    var body: some View {
        let _ = Theme.touch()
        if DeviceWord.isMac {
            drawing
        } else {
            // Allocate the target in layout, outside the painted shape. Adjacent targets never overlap.
            drawing
                .frame(minWidth: HQButtonMetrics.touchHeight, minHeight: HQButtonMetrics.touchHeight)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder private var drawing: some View {
        switch style.look ?? .current(glass: style.glass) {
        case .mac: mac
        case .desktop: desktop
        case .native: native
        }
    }

    // MARK: Native

    private var nativeFill: AnyShapeStyle {
        if let fill = style.fill { return AnyShapeStyle(fill) }
        switch role {
        case .primary: return AnyShapeStyle(Color.hqTintFill)
        case .plain: return AnyShapeStyle(Color.clear)
        case .secondary, .icon, .destructive:
            if style.size == .large {
                // `HQPalette.sheetActionFill`: the card on the glass, the role's colour at 12 % on anything opaque.
                if onGlassSheet && !style.onCard { return AnyShapeStyle(Color(uiColor: HQPalette.sheetCard)) }
                return AnyShapeStyle((role == .destructive ? Color.hqRed : Color.hqTint).opacity(0.12))
            }
            return role == .destructive ? AnyShapeStyle(Color.hqRed.opacity(0.12)) : AnyShapeStyle(Color.hqFill3)
        }
    }

    private var nativeInk: Color {
        if let ink = style.ink { return ink }
        switch role {
        case .primary: return .hqOnTintFill
        case .destructive: return .hqRed
        case .icon: return style.fill == nil ? .hqLabel : .hqOnTintFill
        case .secondary where style.glass: return .hqLabel
        case .secondary, .plain: return .hqTintText
        }
    }

    @ViewBuilder private var native: some View {
        let large = style.size == .large
        let words = label
            .font(large ? style.size.font : (font ?? style.size.font))
            .foregroundStyle(nativeInk)
            .multilineTextAlignment(.center)
            .lineLimit(large || typeSize.isAccessibilitySize || style.fullWidth ? nil : 1)
        if role == .icon {
            words
                .frame(minWidth: style.size.height, minHeight: style.size.height)
                .background { if style.glass { Color.clear.hqPickGlass(false, in: Circle()) } else { Circle().fill(nativeFill) } }
                .opacity(pressed ? HQButtonMetrics.pressedAlpha : enabled ? 1 : HQButtonMetrics.disabledAlpha)
                .contentShape(Circle())
        } else {
            words
                .padding(style.size.insets)
                .frame(maxWidth: style.fullWidth ? .infinity : nil, minHeight: style.size.height)
                .background {
                    if style.glass { Color.clear.hqPickGlass(false, in: Capsule()) } else { Capsule().fill(nativeFill) }
                }
                .overlay {
                    if large && onGlassSheet && !style.onCard && role != .primary && style.fill == nil {
                        Capsule().strokeBorder(Color(uiColor: HQPalette.cardEdge), lineWidth: HQShape.hairline)
                    }
                }
                .opacity(pressed ? HQButtonMetrics.pressedAlpha : enabled ? 1 : HQButtonMetrics.disabledAlpha)
                .contentShape(Capsule())
        }
    }

    // MARK: Desktop Look

    /// The desktop's buttons (phone-ui-desktop.css:352-354): the accent square-cornered, the others a 1 pt outline
    /// with no fill at rest and the active-row fill pressed. No glass.
    /// [portal] In Portal the outlined ones are the desktop's secondary button: the control fill inside its own line on
    /// a 3 pt corner (portal-controls.css:11-13, :38-46).
    @ViewBuilder private var desktop: some View {
        let shape = RoundedRectangle(cornerRadius: DesktopRows.controlRadius)
        let portal = PortalChrome.drawsControls(ThemeTable.current.state)
        let small = style.size == .small
        let ink: Color = style.ink ?? (role == .primary ? .hqOnTintFill : role == .destructive ? .hqRed : role == .plain ? .hqTintText : .hqLabel)
        let rest: Color = style.fill ?? (role == .primary ? Color.hqTintFill : .clear)
        label
            .font(small ? style.size.font : font)
            .foregroundStyle(ink)
            .lineLimit(small && !typeSize.isAccessibilitySize && !style.fullWidth ? 1 : nil)
            .padding(.horizontal, role == .primary && !small ? dp(14) : dp(12))
            .padding(.vertical, small ? dp(6) : dp(8))
            .frame(maxWidth: style.fullWidth ? .infinity : nil, minHeight: small ? style.size.height : nil)
            .background {
                if role == .primary || style.fill != nil {
                    shape.fill(rest.opacity(pressed ? 0.80 : 1))
                } else if pressed {
                    shape.fill(Color(uiColor: HQPalette.cellPressed))
                } else if portal, role != .plain {
                    shape.fill(Color(uiColor: HQPalette.fill3))
                }
            }
            .overlay {
                if role != .primary && role != .plain && style.fill == nil {
                    shape.strokeBorder(portal ? Color(uiColor: HQPalette.controlStroke) : Color.hqStroke, lineWidth: HQShape.hairline)
                }
            }
            .opacity(enabled ? 1 : HQButtonMetrics.disabledAlpha)
            .contentShape(shape)
    }

    // MARK: Mac

    /// [mac] #55 (round 6): the Mac's one push button in both looks. Regular and large are its own (body words, its
    /// insets); small is a card's (footnote, semibold).
    @ViewBuilder private var mac: some View {
        let shape = RoundedRectangle(cornerRadius: MacPush.shapeRadius, style: .continuous)
        let small = style.size == .small
        let prominent = role == .primary
        let bare = role == .plain
        let ink: Color = style.ink ?? (prominent ? .hqOnTintFill : role == .destructive ? .hqRed : bare ? .hqTintText : .hqLabel)
        label
            .font(small ? style.size.font : Font.hq(.body))
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .lineLimit(small && !typeSize.isAccessibilitySize && !style.fullWidth ? 1 : nil)
            .padding(.horizontal, MacPush.insets.leading)
            .padding(.vertical, small ? dp(6) : MacPush.insets.top)
            .frame(maxWidth: style.fullWidth ? .infinity : nil)
            .background { if !bare { shape.fill(style.fill ?? (prominent ? Color.hqTintFill : MacPush.fillColor)) } }
            .overlay { if !prominent && !bare && style.fill == nil { shape.strokeBorder(MacPush.strokeColor, lineWidth: HQShape.hairline) } }
            .overlay { if pressed { shape.fill(Color.hqLabel.opacity(0.10)) } }
            .opacity(enabled ? 1 : HQButtonMetrics.disabledAlpha)
            .contentShape(shape)
    }
}

extension View {
    /// The family's button for the look in use. On the iPhone a regular button is iOS's own (`.borderedProminent`,
    /// `.bordered`, `.glass` …), so `.controlSize` and `.buttonBorderShape` still shape it; small and large are drawn
    /// here. The Desktop Look and the Mac always draw here.
    @ViewBuilder func hqButton(_ role: HQButtonRole, size: HQButtonSize = .regular, glass: Bool = false) -> some View {
        let look = HQButtonLook.current(glass: glass)
        if look != .native || size != .regular {
            self.buttonStyle(HQButtonStyle(role, size: size, look: look, glass: glass && look == .native))
        } else {
            switch role {
            case .primary:
                if glass && !Theme.solidChrome { self.buttonStyle(.glassProminent).hqInkLabel() }   // glass-ok: the button family's own glass
                else { self.buttonStyle(.borderedProminent).hqInkLabel() }   // [paper-solid] Paper: no glass
            case .secondary, .icon:
                if glass && Theme.solidChrome { self.buttonStyle(.bordered).tint(Color.hqLabel) }   // [paper-solid] a soft grey pill
                else if glass { self.buttonStyle(.glass) }   // glass-ok
                else { self.buttonStyle(.bordered) }
            case .destructive:
                self.buttonStyle(.bordered).tint(Color.hqRed)
            case .plain:
                self.buttonStyle(.borderless)
            }
        }
    }
}

// MARK: - Press (a whole card or row that is a button)

/// A card, tile or row that is a button: it answers a press without drawing a button's pill. One style for them all:
/// it dims, may shrink a little (never under Reduce Motion), and may lay a fill under itself, at rest and pressed.
struct HQPressStyle: ButtonStyle {
    /// The opacity while pressed (1: none).
    var dim: CGFloat = 1
    /// The scale while pressed (1: none).
    var shrink: CGFloat = 1
    /// A fill under the content at rest and while pressed (nil: nothing).
    var rest: Color? = nil
    var pressedFill: Color? = nil
    var radius: CGFloat = 0
    /// How far the fill reaches past the content (negative: further out).
    var inset = EdgeInsets()
    /// A hairline around the fill.
    var edge: Color? = nil
    /// The opacity while disabled (1: unchanged).
    var disabled: CGFloat = 1
    /// The Mac's press is its pointer fill, so the dim is the iPhone's only (`PointerEffects.dim`).
    var dimOffMac = false

    func makeBody(configuration: Configuration) -> some View {
        HQPressBody(style: self, label: configuration.label, pressed: configuration.isPressed)
    }

    /// A card that is a button (Hermes Cloud's plans, a call's choices): dims a little and gives a hair.
    static let card = HQPressStyle(dim: HQAlpha.secondary, shrink: 0.985)
    /// A tile (Tasks' smart lists, Arrival's cards): shrinks a little more.
    static let tile = HQPressStyle(dim: 0.80, shrink: 0.975)
    /// A list row: the row's own pressed fill, edge to edge.
    static let row = HQPressStyle(pressedFill: Color(uiColor: HQPalette.cellPressed))
    /// Only dims (a goal shelf's card, a pop-up's face).
    static func dims(_ alpha: CGFloat, offMac: Bool = false) -> HQPressStyle { HQPressStyle(dim: alpha, dimOffMac: offMac) }
}

private struct HQPressBody<Label: View>: View {
    var style: HQPressStyle
    var label: Label
    var pressed: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
        let alpha = style.dimOffMac ? PointerEffects.dim(pressed, to: style.dim) : (pressed ? style.dim : 1)
        label
            .opacity(enabled ? 1 : style.disabled)
            .background {
                if let fill = pressed ? (style.pressedFill ?? style.rest) : style.rest {
                    shape.fill(fill).padding(style.inset)
                }
            }
            .overlay { if let edge = style.edge { shape.strokeBorder(edge, lineWidth: HQShape.hairline).padding(style.inset) } }
            .opacity(alpha)
            .scaleEffect(pressed && !HQMotion.reduced ? style.shrink : 1)
            .animation(style.shrink == 1 ? nil : HQMotion.swiftUI(.smooth(duration: HQMotion.quick)), value: pressed)
    }
}

// MARK: - UIKit

extension UIButton.Configuration {
    /// The family's button in UIKit, made when the button is (it follows the look it was made in).
    @MainActor static func hq(_ role: HQButtonRole, size: HQButtonSize = .regular, glass: Bool = false,
                              onCard: Bool = false) -> UIButton.Configuration {
        switch HQButtonLook.current(glass: glass) {
        case .mac: return macConfig(role, size: size)
        case .desktop: return desktopConfig(role, size: size)
        case .native: return nativeConfig(role, size: size, glass: glass, onCard: onCard)
        }
    }

    @MainActor private static func macConfig(_ role: HQButtonRole, size: HQButtonSize) -> UIButton.Configuration {
        var config = MacPush.configuration(role == .primary ? .prominent : role == .destructive ? .destructive : .plain)
        if role == .plain {
            config.background.backgroundColor = .clear
            config.background.strokeColor = nil
            config.baseForegroundColor = HQPalette.tintText
        }
        if size == .small { config.hqWords(size.uiFont); config.contentInsets.top = dp(6); config.contentInsets.bottom = dp(6) }
        return config
    }

    @MainActor private static func desktopConfig(_ role: HQButtonRole, size: HQButtonSize) -> UIButton.Configuration {
        var config: UIButton.Configuration
        switch role {
        case .primary:
            config = .filled()
            config.baseBackgroundColor = HQPalette.tintFill
            config.baseForegroundColor = HQPalette.onTintFill
        case .plain:
            config = .plain()
            config.baseForegroundColor = HQPalette.tintText
        case .secondary, .icon, .destructive:
            config = .plain()
            config.baseForegroundColor = role == .destructive ? HQPalette.red : HQPalette.label
            // [portal] The desktop's secondary button (`HQButtonBody.desktop`).
            let portal = PortalChrome.drawsControls(ThemeTable.current.state)
            config.background.strokeColor = portal ? HQPalette.controlStroke : ChatPalette.strokeSecondary
            config.background.strokeWidth = 1
            config.background.backgroundColor = portal ? HQPalette.fill3 : .clear
        }
        config.cornerStyle = .fixed
        config.background.cornerRadius = DesktopRows.controlRadius
        if size == .small { config.hqWords(size.uiFont) }
        return config
    }

    @MainActor private static func nativeConfig(_ role: HQButtonRole, size: HQButtonSize, glass: Bool,
                                                onCard: Bool) -> UIButton.Configuration {
        if glass {
            if Theme.solidChrome {
                // [paper-solid] Paper: a solid capsule in the theme's ink, not glass.
                var config: UIButton.Configuration = role == .primary ? .filled() : .gray()
                if role == .primary { config.baseBackgroundColor = HQPalette.tintFill }
                config.baseForegroundColor = role == .primary ? HQPalette.onTintFill : role == .destructive ? HQPalette.red : HQPalette.label
                config.cornerStyle = .capsule
                return config
            }
            var config: UIButton.Configuration = role == .primary ? .prominentGlass() : .glass()
            if role == .primary, Theme.inkIcons != nil { config.baseForegroundColor = HQPalette.onTint }   // [paper-ink]
            if role == .destructive { config.baseForegroundColor = HQPalette.red }
            return config
        }
        if size == .large {
            // [glass-design] A sheet's action: a card-coloured capsule (on the glass) with the tint's words, 44 pt tall,
            // never glass on the glass; the one prominent verb the accent.
            var config = UIButton.Configuration.filled()
            if role == .primary {
                config.baseBackgroundColor = HQPalette.tintFill
                config.baseForegroundColor = HQPalette.onTintFill
            } else {
                config.baseBackgroundColor = HQPalette.sheetActionFill(destructive: role == .destructive, onCard: onCard)
                // Rule 5: on the glass the capsule has the cards' thin edge (nothing on a card or an opaque page).
                if !onCard { config.background.strokeColor = HQPalette.glassEdge; config.background.strokeWidth = 1 }
                config.baseForegroundColor = role == .destructive ? HQPalette.red : HQPalette.tintText
            }
            config.cornerStyle = .capsule
            config.contentInsets = GlassSheetKit.actionInsets
            config.imagePadding = dp(6)
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body, scale: .medium)
            config.titleLineBreakMode = .byWordWrapping
            config.hqWords(GlassSheetKit.actionFont)
            return config
        }
        var config: UIButton.Configuration
        switch role {
        case .primary:
            config = .filled()
            if Theme.inkIcons != nil { config.baseForegroundColor = HQPalette.onTint }   // [paper-ink]
        case .secondary, .icon: config = .gray(); config.baseForegroundColor = HQPalette.tintText
        case .destructive: config = .tinted(); config.baseBackgroundColor = HQPalette.red; config.baseForegroundColor = HQPalette.red
        case .plain: config = .plain()
        }
        config.cornerStyle = .capsule
        if size == .small {
            config.hqWords(size.uiFont)
            config.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(12), bottom: dp(6), trailing: dp(12))
        }
        return config
    }

    /// The words' font, through the configuration's transformer.
    mutating func hqWords(_ font: UIFont) {
        titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a; a.font = font; return a
        }
    }

    /// An empty state's or a failure's action (Try Again, Show All): the accent capsule; the Mac's plain push button,
    /// since it isn't the page's one default action ([mac] stress test 2026-10-28 #55, round 6).
    @MainActor static func hqEmptyAction() -> UIButton.Configuration {
        DeviceWord.isMac ? hq(.secondary) : hq(.primary)   // system-ink-ok: a button role, not a colour
    }
}
