// [design-system] Anti-flicker loading spinner (`HQDelayedProgressView`).
// Delays revealing an indeterminate `ProgressView` by `HQMotion.loadingRevealDelay` (350 ms) so quick
// reads never flash a spinner, while holding its layout footprint so surrounding rows never jump.

import SwiftUI

struct HQDelayedProgressView: View {
    var delay: TimeInterval = HQMotion.loadingRevealDelay
    var label: String? = nil
    var controlSize: ControlSize = .regular
    var labelFont: Font? = nil

    @State private var visible = false

    private var resolvedLabelFont: Font {
        labelFont ?? Font.hq(.subheadline)
    }

    var body: some View {
        let _ = Theme.touch()
        HStack(spacing: dp(HQSpace.s8)) {
            ProgressView()
                .controlSize(controlSize)
                .tint(Color.hqLabel2)
            if let label, !label.isEmpty {
                Text(label)
                    .font(resolvedLabelFont)
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .opacity(visible ? 1 : 0)
        .task(id: delay) {
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            HQMotion.withAnimation(.easeOut(duration: HQMotion.quick), fades: true) {
                visible = true
            }
        }
        .accessibilityElement(children: .combine)
    }
}
