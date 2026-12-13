// [design-system] Async-safe confirmation dialog primitive (`HQConfirmDialog`).
// Prevents double-submission while `onConfirm` is awaiting, blocks accidental dismissal while pending
// unless `dismissWhilePending` is enabled, uses `HQButtonStyle` + `HQAsyncButton`, and adapts cleanly
// across iPhone, iPad, and Mac Catalyst.

import SwiftUI

struct HQConfirmDialogSheet: View {
    var title: String
    var message: String
    var confirmTitle: String
    var pendingTitle: String? = nil
    var cancelTitle: String = "Cancel"
    var tone: HQTone = .danger
    var dismissWhilePending: Bool = false
    var onConfirm: () async -> Bool
    var onDismiss: () -> Void

    @State private var pending = false

    private var confirmRole: HQButtonRole {
        tone == .danger ? .destructive : .primary
    }

    var body: some View {
        let _ = Theme.touch()
        ScrollView {
            VStack(alignment: .leading, spacing: dp(HQSpace.s16)) {
                HStack(alignment: .top, spacing: dp(HQSpace.s12)) {
                    Image(systemName: tone.defaultSymbolName)
                        .font(Font.hq(.title3, weight: .semibold))
                        .foregroundStyle(tone.foregroundColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: dp(HQSpace.s6)) {
                        Text(title)
                            .font(Font.hq(.headline))
                            .foregroundStyle(Color.hqLabel)
                        Text(message)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: dp(HQSpace.s8)) {
                        Spacer(minLength: 0)
                        cancelButton()
                        confirmButton()
                    }
                    VStack(spacing: dp(HQSpace.s8)) {
                        confirmButton(fullWidth: true)
                        cancelButton(fullWidth: true)
                    }
                }
            }
            .padding(dp(HQSpace.s20))
            .frame(maxWidth: HQContainerWidth.medium, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(uiColor: HQPalette.sheetPage))
        .hqGlassSheetPage()
        .interactiveDismissDisabled(pending && !dismissWhilePending)
    }

    private func cancelButton(fullWidth: Bool = false) -> some View {
        Button(cancelTitle) {
            Haptics.play(.selection)
            onDismiss()
        }
        .buttonStyle(HQButtonStyle(.secondary, size: .regular, fullWidth: fullWidth))
        .disabled(pending && !dismissWhilePending)
    }

    private func confirmButton(fullWidth: Bool = false) -> some View {
        HQAsyncButton(
            confirmTitle,
            role: confirmRole,
            size: .regular,
            fullWidth: fullWidth,
            isLoading: pending,
            loadingTitle: pendingTitle ?? "\(confirmTitle)…"
        ) {
            guard !pending else { return }
            pending = true
            let shouldClose = await onConfirm()
            pending = false
            if shouldClose { onDismiss() }
        }
    }
}

extension View {
    /// Presents an async-safe confirmation sheet with built-in pending lock and stable button widths.
    func hqConfirmDialog(isPresented: Binding<Bool>,
                         title: String,
                         message: String,
                         confirmTitle: String,
                         pendingTitle: String? = nil,
                         cancelTitle: String = "Cancel",
                         tone: HQTone = .danger,
                         dismissWhilePending: Bool = false,
                         onConfirm: @escaping () async -> Bool) -> some View {
        sheet(isPresented: isPresented) {
            HQConfirmDialogSheet(
                title: title,
                message: message,
                confirmTitle: confirmTitle,
                pendingTitle: pendingTitle,
                cancelTitle: cancelTitle,
                tone: tone,
                dismissWhilePending: dismissWhilePending,
                onConfirm: onConfirm,
                onDismiss: { isPresented.wrappedValue = false }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}
