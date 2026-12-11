// [design-system] Width-stable label primitive (inspired by OpenBot's `StableLabel`).
// Reserves the width of the widest candidate string in a hidden layer so toggling between
// e.g. "Save" / "Saving…" or "Subscribe" / "Subscribed" never shifts button width or reflows siblings.

import SwiftUI

struct HQStableLabel: View {
    var active: String
    var candidates: [String]
    var alignment: Alignment = .center

    init(active: String, candidates: [String], alignment: Alignment = .center) {
        self.active = active
        self.candidates = candidates.contains(active) ? candidates : candidates + [active]
        self.alignment = alignment
    }

    var body: some View {
        ZStack(alignment: alignment) {
            ForEach(candidates, id: \.self) { candidate in
                Text(candidate)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            Text(active)
        }
    }
}
