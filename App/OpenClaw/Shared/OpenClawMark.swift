import SwiftUI

/// The same gateway identity on the account card, in Ask OpenClaw, and on About.
/// Draw at the requested size, using the current skin for both the face and eyes.
struct OpenClawMark: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let ink = OCColor.accent
            ZStack {
                // Antennae: two short strokes leaning out from the top of the body.
                Path { path in
                    path.move(to: CGPoint(x: side * 0.42, y: side * 0.22))
                    path.addLine(to: CGPoint(x: side * 0.36, y: side * 0.08))
                    path.move(to: CGPoint(x: side * 0.58, y: side * 0.22))
                    path.addLine(to: CGPoint(x: side * 0.64, y: side * 0.08))
                }
                .stroke(ink, style: StrokeStyle(lineWidth: side * 0.05, lineCap: .round))
                // Claws at mid-height, half tucked behind the body.
                Circle().fill(ink).frame(width: side * 0.2, height: side * 0.2).position(x: side * 0.12, y: side * 0.56)
                Circle().fill(ink).frame(width: side * 0.2, height: side * 0.2).position(x: side * 0.88, y: side * 0.56)
                // Body
                Circle().fill(ink).frame(width: side * 0.7, height: side * 0.7).position(x: side * 0.5, y: side * 0.56)
                // Eyes in the upper half: the page's colour with a small glint.
                ForEach([0.4, 0.6], id: \.self) { x in
                    Circle().fill(OCColor.page).frame(width: side * 0.13, height: side * 0.13)
                        .overlay(alignment: .topTrailing) {
                            Circle().fill(Color.hqLabel).frame(width: side * 0.045, height: side * 0.045)
                                .offset(x: -side * 0.015, y: side * 0.015)
                        }
                        .position(x: side * x, y: side * 0.46)
                }
            }
            .frame(width: side, height: side)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}
