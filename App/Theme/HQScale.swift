// [scale] Owner 2026-12-05 (Grok Bot design study, step 1): one scale per kind of number. The study counted 47 font
// sizes, 40 corner radii, 157 spacing values and about 60 transparencies across the app, where Grok Bot uses 8 text
// sizes, a handful of nested radii and one ink at fixed steps. Every gap, corner, literal text size and transparency
// in App/ is now one of the steps below, in design points (they still go through `dp()` for the Mac).
//
// `scripts/scale-check.py` (run by lint-check.py on every commit) holds the same lists and refuses a number off them.
// A number that must stay off the scale says why on its line: `scale-ok: <reason>`. Keep both lists the same
// (`ScaleTests` compares them).

import CoreGraphics

/// The steps, in design points. Gaps up to 16 move by 2, then by 4 and 8. From 30 up a length is a size (a row's
/// height, a column's width), not a gap, and is not held to the scale.
nonisolated enum HQSpace {
    static let steps: [CGFloat] = [0, 1, 2, 4, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96]

    /// Hairline nudges only.
    static let s1: CGFloat = 1
    /// Between a title and its caption, an icon and its badge.
    static let s2: CGFloat = 2
    static let s4: CGFloat = 4
    static let s6: CGFloat = 6
    /// Between items in a row; a control's vertical padding.
    static let s8: CGFloat = 8
    static let s10: CGFloat = 10
    /// A card's or row's inner padding.
    static let s12: CGFloat = 12
    static let s14: CGFloat = 14
    /// A page's side margin on the iPhone; between cards.
    static let s16: CGFloat = 16
    static let s20: CGFloat = 20
    /// Between sections.
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32
    static let s40: CGFloat = 40
    static let s48: CGFloat = 48
}

/// Corner radii. Nest them: an inner shape's radius is the outer one less the padding between them
/// (`HQShape.concentric`), as Grok Bot's 16-radius menu with 6 padding holds 10-radius rows. Above 40 means "fully
/// round" (a pill or a circle). An odd radius that was half a dot's side moved up: a larger radius is clamped to
/// the same circle.
nonisolated enum HQRadius {
    static let steps: [CGFloat] = [0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 28, 32, 40]
    /// Above 40: fully round (a pill or a circle), any value.
    static let pill: CGFloat = 41

    /// A badge, a tag, a code span.
    static let chip: CGFloat = 6
    /// A button, a field, a segmented control's thumb, a menu row.
    static let control: CGFloat = 10
    /// A card, a grouped list's section, a tile.
    static let card: CGFloat = 14
    /// A chat bubble (the user's Bubble Corners setting is the live value).
    static let bubble: CGFloat = 18
    /// A sheet's or popover's outer corner.
    static let sheet: CGFloat = 22
}

/// Literal text sizes. Text styles (`HQFont.preferred`) already sit on the ramp, and the Mac snaps them to whole
/// points (`MacTypeSteps`); this is for the few places that name a size. 40 and up is a display glyph (a face, an emoji,
/// a hero number): any size.
nonisolated enum HQTextSize {
    static let steps: [CGFloat] = [9, 10, 11, 12, 13, 14, 15, 17, 20, 22, 26, 28, 34]
    static let display: CGFloat = 40
}

/// Transparency. One ink at fixed steps, as Grok Bot draws text, icons, borders and fills from one colour:
///   fills    0.04 / 0.06 / 0.08 / 0.10 / 0.12 / 0.18   (hover, selected, pressed)
///   borders  0.06 / 0.08 / 0.12 / 0.24
///   ink      0.32 / 0.40 / 0.56 / 0.68 / 0.80 / 0.92   (faint icon … strong secondary text)
/// A colour that already carries its role (`hqLabel2`, `hqFill3`) needs no extra opacity on top.
nonisolated enum HQAlpha {
    static let steps: [CGFloat] = [0, 0.04, 0.06, 0.08, 0.10, 0.12, 0.18, 0.24, 0.32, 0.40, 0.56, 0.68, 0.80, 0.92, 1]

    static let hover: CGFloat = 0.06
    static let selected: CGFloat = 0.08
    static let pressed: CGFloat = 0.18
    static let border: CGFloat = 0.12
    static let borderStrong: CGFloat = 0.24
    /// A disabled control or a placeholder.
    static let disabled: CGFloat = 0.40
    static let secondary: CGFloat = 0.68
}
