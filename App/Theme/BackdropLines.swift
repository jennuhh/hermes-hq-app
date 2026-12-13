// [openclaw-chat] The OpenClaw Look's chat background (owner 2026-12-08, from the Main chat mock-up): faint contour
// lines behind every chat on an OpenClaw gateway while the OpenClaw Look is on. On until the person turns them off
// (Settings › Appearance › Chats › Chat Background). The Native look and the Hermes side never
// draw them.
//
// - A chat background, drawn through the chats' own `BackdropView` (`Backdrop.drawsLines`, `Backdrop.picture(for:)`),
//   so the small lines of a chat (the work line, "Replying to", the source line, a side-chat link) take HQ's frosted
//   pills over them as over any chat background (`ChatBaseCell.placeBacking`).
// - Drawn in code: rings around two points off the page's corners, in the theme's own ink (`HQPalette.label`) on no
//   ground, so the page colour, a skin and the Mac's Window Transparency all show as they do without them.
// - Not a picture: the bubbles stay as the look draws them (no Tinted or Card fill), the message bar keeps its plain
//   glass, and the page lays no Dim over them (`Backdrop.showsPicture`, `Backdrop.shownDim`).

import UIKit

nonisolated enum BackdropLines {
    static func name(_ lines: Bool) -> String { lines ? "Contour Lines" : "Plain" }
    static let note = "Choose a plain background or faint contour lines for all OpenClaw chats on this device. Saved pictures appear in the Native look."

    /// Only the OpenClaw Look draws the lines.
    @MainActor static var offered: Bool { Theme.isDesktop && Theme.shared.state.side == .openClaw }

    /// How strong the ink is: fainter on the Mac, whose replies stand straight on the lines across a wide page.
    static var alpha: Double { DeviceWord.isMac ? 0.07 : 0.12 }
    /// The lines need no more detail than this on their long side (a 5K display's own size is 59 MB decoded).
    static let maxPixel = 2560

    /// The lines as drawn for `traits`: the theme's ink in Light or Dark, at the screen's shape.
    @MainActor static func picture(_ traits: UITraitCollection) -> BackdropPicture {
        let canvas = BackdropPicture.canvasSize
        let scale = min(1, Double(maxPixel) / Double(max(canvas.width, canvas.height, 1)))
        let width = max(1, Int((Double(canvas.width) * scale).rounded())), height = max(1, Int((Double(canvas.height) * scale).rounded()))
        let ink = BackdropPicture.ink(HQPalette.label.resolvedColor(with: traits))
        return BackdropPicture(kind: .lines(ink: ink, alpha: alpha, width: width, height: height), blur: false)
    }

    /// The sheet the rings are set out on, filled from its centre as the picture fills the chat.
    private static let sheet = CGSize(width: 1000, height: 800)
    /// The two points the rings run around, off the sheet's top trailing and bottom leading corners, with each one's
    /// first ring and how many follow it. Every ring is `step` wider than the one inside it.
    private static let rings: [(center: CGPoint, first: Double, count: Int)] = [
        (CGPoint(x: 1060, y: 120), 150, 13),
        (CGPoint(x: -80, y: 900), 120, 9),
    ]
    private static let step = 62.0

    /// Draws the lines `width`×`height` pixels on a clear ground. Returns nil only if Core Graphics fails.
    static func render(width: Int, height: Int, ink: BackdropPreset.Ink, alpha: Double) -> CGImage? {
        guard width > 0, height > 0, let ctx = BackdropCanvas.context(width: width, height: height) else { return nil }
        let scale = max(Double(width) / sheet.width, Double(height) / sheet.height)
        let shiftX = (Double(width) - sheet.width * scale) / 2, shiftY = (Double(height) - sheet.height * scale) / 2
        ctx.setStrokeColor(ink.cg(alpha: alpha))
        ctx.setLineWidth(max(1, scale))
        for ring in rings {
            let center = CGPoint(x: shiftX + ring.center.x * scale, y: shiftY + ring.center.y * scale)
            for index in 0..<ring.count {
                let radius = (ring.first + Double(index) * step) * scale
                ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            }
        }
        return ctx.makeImage()
    }
}
