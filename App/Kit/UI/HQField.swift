// [design-system] Unified form field wrapper (`HQField`) and container-width-adaptive row (`HQResponsiveRow`).
// `HQField` standardizes label, required marker, helper description, and inline error styling.
// `HQResponsiveRow` uses `ViewThatFits` (SwiftUI's native equivalent of CSS `@container` queries) so
// label + trailing controls sit side-by-side when wide and stack vertically in narrow panes or AX text sizes.

import SwiftUI

struct HQField<Control: View>: View {
    var label: String
    var description: String? = nil
    var error: String? = nil
    var required: Bool = false
    /// Grouped forms already render a section header for the control.
    var showsLabel = true
    @ViewBuilder var control: () -> Control

    var body: some View {
        let _ = Theme.touch()
        VStack(alignment: .leading, spacing: dp(HQSpace.s6)) {
            if showsLabel {
                HStack(spacing: dp(HQSpace.s4)) {
                    Text(label)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    if required {
                        Text("*")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqRed)
                            .accessibilityLabel("required")
                    }
                }
            }

            control()
                .hqFieldValidity(invalid: error?.isEmpty == false, message: error)
                .onChange(of: error) { _, message in
                    HQAnnounce.say(message, priority: .high, coalesce: true)
                }

            if let error, !error.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: dp(HQSpace.s4)) {
                    Image(systemName: HQTone.danger.defaultSymbolName)
                        .font(Font.hq(.caption))
                        .accessibilityHidden(true)
                    Text(error)
                        .font(Font.hq(.footnote))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Color.hqRed)
                .padding(.horizontal, showsLabel ? 0 : dp(HQSpace.s16))
                .accessibilityAddTraits(.isStaticText)
            } else if let description, !description.isEmpty {
                Text(description)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Adapts between a horizontal leading/trailing row and a vertical stack based on actual available container width.
struct HQResponsiveRow<Leading: View, Trailing: View>: View {
    var spacing: CGFloat = dp(HQSpace.s12)
    var verticalSpacing: CGFloat = dp(HQSpace.s8)
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: spacing) {
                leading()
                Spacer(minLength: spacing)
                trailing()
            }
            VStack(alignment: .leading, spacing: verticalSpacing) {
                leading()
                trailing()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
