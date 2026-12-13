// [design-system] Unified inline status/error banner (`HQBanner`) and copyable error reference codes (`HQErrorReference`).
// Renders scrubbed plain-word errors, attaches a deterministic copyable reference code (`ERR-XXXXXX`) when detail
// exists, adapts to narrow panes via `ViewThatFits`, copies via `HQToast.copied()`, and automatically records shown
// warning/danger banners into `KeptErrors`.

import CryptoKit
import SwiftUI
import UIKit

/// Produces a short, deterministic, scrubbed reference code (e.g. `ERR-A4F9C2`) from raw error detail
/// so support/diagnostics logs can correlate a user-visible banner without dumping secrets into the UI.
nonisolated enum HQErrorReference {
    static func code(for detail: String) -> String? {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(trimmed.utf8))
        let hex = digest.prefix(3).map { String(format: "%02X", $0) }.joined()
        return "ERR-\(hex)"
    }
}

struct HQBanner: View {
    var tone: HQTone
    var title: String
    var message: String? = nil
    var symbol: String? = nil
    /// Optional raw diagnostics detail; scrubbed and collapsed into a compact copyable reference code.
    var detail: String? = nil
    /// Screen/feature route recorded alongside warning/danger diagnostics in `KeptErrors`.
    var route: String? = nil
    var recordError: Bool = true
    var actionTitle: String? = nil
    var actionRole: HQButtonRole = .secondary
    var actionIdentifier: String? = nil
    var onAction: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @State private var recorded = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var scrubbedDetail: String? {
        detail.map { PageStates.scrubbed($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    private var referenceCode: String? {
        scrubbedDetail.flatMap(HQErrorReference.code(for:))
    }

    private var radius: CGFloat {
        HQShape.radius(dp(HQRadius.card), .card)
    }

    var body: some View {
        let _ = Theme.touch()
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize { horizontalLayout }
            verticalLayout
        }
        .padding(dp(HQSpace.s12))
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(tone.softFillColor))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(tone.borderColor, lineWidth: HQShape.hairline))
        .onAppear(perform: recordIfNeeded)
        .accessibilityElement(children: .contain)
    }

    private var horizontalLayout: some View {
        HStack(alignment: .top, spacing: dp(HQSpace.s12)) {
            leadingIcon
            copyBlock
            Spacer(minLength: dp(HQSpace.s4))
            trailingControls
        }
    }

    private var verticalLayout: some View {
        VStack(alignment: .leading, spacing: dp(HQSpace.s8)) {
            HStack(alignment: .top, spacing: dp(HQSpace.s12)) {
                if !typeSize.isAccessibilitySize { leadingIcon }
                copyBlock
                if let onDismiss {
                    Spacer(minLength: dp(HQSpace.s4))
                    dismissButton(onDismiss)
                }
            }
            if let actionTitle, let onAction {
                actionButton(actionTitle, fullWidth: true, action: onAction)
            }
        }
    }

    private var leadingIcon: some View {
        Image(systemName: symbol ?? tone.defaultSymbolName)
            .font(Font.hq(.body, weight: .semibold))
            .foregroundStyle(tone.foregroundColor)
            .accessibilityHidden(true)
    }

    private var copyBlock: some View {
        VStack(alignment: .leading, spacing: dp(HQSpace.s4)) {
            Text(title)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            if let message, !message.isEmpty {
                Text(message)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let code = referenceCode {
                Button {
                    UIPasteboard.general.string = code
                    Haptics.play(.selection)
                    HQToast.copied()
                } label: {
                    HStack(spacing: dp(HQSpace.s4)) {
                        Image(systemName: "doc.on.doc")
                            .font(Font.hq(.caption2))
                            .accessibilityHidden(true)
                        Text(code)
                            .font(Font.hqMono(.caption2))
                    }
                    .foregroundStyle(Color.hqLabel2)
                    .frame(minWidth: target, minHeight: target)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy error reference \(code)")
            }
        }
    }

    @ViewBuilder private var trailingControls: some View {
        HStack(spacing: dp(HQSpace.s4)) {
            if let actionTitle, let onAction {
                actionButton(actionTitle, fullWidth: false, action: onAction)
            }
            if let onDismiss {
                dismissButton(onDismiss)
            }
        }
    }

    private func actionButton(_ title: String, fullWidth: Bool, action: @escaping () -> Void) -> some View {
        Button(title) {
            Haptics.play(actionRole.defaultHaptic)
            action()
        }
        .buttonStyle(HQButtonStyle(actionRole, size: .small, fullWidth: fullWidth))
        .accessibilityIdentifier(actionIdentifier ?? "")
    }

    private var target: CGFloat {
        DeviceWord.isMac ? MacCanvas.accessoryTargetSize : HQButtonMetrics.touchHeight
    }

    private func dismissButton(_ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.play(.selection)
            action()
        } label: {
            Image(systemName: "xmark")
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
                .frame(minWidth: target,
                       minHeight: target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }

    private func recordIfNeeded() {
        guard recordError, !recorded, tone == .danger || tone == .warning else { return }
        recorded = true
        let summary = [referenceCode, title, message].compactMap { $0 }.joined(separator: " — ")
        KeptErrors.shared.keep(message: PageStates.scrubbed(summary), route: route)
    }
}
