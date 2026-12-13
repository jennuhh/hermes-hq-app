// Choose the layout of a section from its text, independently of the device and selected look.
// Measure before showing the rows. Measuring visible List cells after layout would change the
// section's height as longer values came on screen.
import SwiftUI
import UIKit

nonisolated struct HQFormMeasure {
    /// Space for a useful title and value, independent of unusually short current settings.
    static func inlineWidth(_ rows: [(String, String?)], font: UIFont, gap: CGFloat, minimum: CGFloat = 0) -> CGFloat {
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        return rows.reduce(minimum) { needed, row in
            guard let value = row.1, !value.isEmpty else { return needed }
            return max(needed, width(row.0) + gap + width(value))
        }
    }
}

private struct FormInlineWidth: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    fileprivate var formInlineWidth: CGFloat {
        get { self[FormInlineWidth.self] }
        set { self[FormInlineWidth.self] = newValue }
    }
}

private struct FormGroup: ViewModifier {
    var rows: [(String, String?)]
    var minimum: CGFloat
    @Environment(\.fontResolutionContext) private var context

    func body(content: Content) -> some View {
        let font = Font.hq(.body).resolve(in: context).ctFont as UIFont
        let width = HQFormMeasure.inlineWidth(rows, font: font, gap: dp(12), minimum: max(minimum, font.pointSize * 14))
        content.environment(\.formInlineWidth, width)
    }
}

extension View {
    /// Apply to a section of related settings. Each row compares the same requirement with
    /// its actual text column after icon and disclosure space are reserved.
    func hqFormGroup(_ rows: [(String, String?)], minimum: CGFloat = 0) -> some View {
        modifier(FormGroup(rows: rows, minimum: minimum))
    }
}

/// Only the words change arrangement. Keep the icon and the action outside this column.
struct HQFormRow<Title: View>: View {
    var value: String?
    var valueColor: Color?
    var valueFont: Font?
    var controlSuppliesValue = false
    @ViewBuilder var title: Title
    @Environment(\.formInlineWidth) private var groupWidth

    var body: some View {
        Group {
            if let value, !value.isEmpty {
                let detail = Text(value).font(valueFont ?? Font.hq(.body))
                    .foregroundStyle(valueColor ?? Color.hqLabel2)
                    .allowsHitTesting(!controlSuppliesValue)
                    .accessibilityHidden(controlSuppliesValue)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        title.fixedSize()
                        Spacer(minLength: dp(12))
                        detail.fixedSize()
                    }
                    .frame(minWidth: groupWidth)
                    VStack(alignment: .leading, spacing: dp(4)) {
                        title
                        detail
                    }
                }
            } else {
                title
            }
        }
        .lineLimit(nil)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}
