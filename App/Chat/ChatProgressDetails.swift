// One live view of the saved plan for the iPhone/iPad sheet and the Mac Info inspector.
import SwiftUI
import UIKit

enum ChatProgressDetails {
    static func make(store: ChatProgressStore) -> UIViewController {
        let frame = ProgressSheetFrame()
        let host = UIHostingController(rootView: ProgressDetailsView(store: store, frame: frame))
        host.view.backgroundColor = HQPalette.sheetPage
        let fit = UISheetPresentationController.Detent.custom(identifier: .init("chat.progress.fit")) { context in
            min(context.maximumDetentValue, frame.fittingHeight)
        }
        let sheet = ChatSheet.wrap(host, title: ChatProgressWords.title, detents: [fit, .large()])
        frame.controller = sheet
        return sheet
    }

    static func inline(store: ChatProgressStore) -> some View {
        ProgressDetailsView(store: store, frame: nil)
    }
}

/// Short plans fit above the keyboard. Long ones scroll at the largest detent.
private final class ProgressSheetFrame {
    weak var controller: UINavigationController?
    private var height: CGFloat = 0
    var fittingHeight: CGFloat {
        guard height > 0 else { return 520 }
        return max(220, height + (controller?.navigationBar.bounds.height ?? 54) + 12)
    }

    func resize(to value: CGFloat) {
        guard abs(value - height) > 1 else { return }
        height = value.rounded(.up)
        guard let sheet = controller?.sheetPresentationController else { return }
        if HQMotion.reduced { sheet.invalidateDetents() }
        else { sheet.animateChanges { sheet.invalidateDetents() } }
    }
}

private struct ProgressDetailsView: View {
    @ObservedObject var store: ChatProgressStore
    let frame: ProgressSheetFrame?
    private var inline: Bool { frame == nil }

    var body: some View {
        if inline {
            content.padding(dp(14))
        } else {
            ScrollView {
                content
                    .padding(.horizontal, dp(20))
                    .padding(.vertical, dp(12))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { frame?.resize(to: $0) }
            }
            .background(Color(uiColor: HQPalette.sheetPage).ignoresSafeArea())
        }
    }

    @ViewBuilder private var content: some View {
        if let card = store.savedCard {
            VStack(alignment: .leading, spacing: dp(inline ? 12 : 16)) {
                if inline {
                    Text(ChatProgressWords.title).font(Font.hq(.headline)).accessibilityAddTraits(.isHeader)
                }
                summary(card)
                if !card.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(card.steps) { step in
                            if step.index != card.steps.first?.index {
                                Divider().padding(.leading, dp(32))
                            }
                            stepRow(step)
                        }
                    }
                    .padding(.horizontal, inline ? 0 : dp(16))
                    .background {
                        if !inline {
                            RoundedRectangle(cornerRadius: GlassSheetKit.cardRadius, style: .continuous)
                                .fill(Color(uiColor: HQPalette.sheetCard))
                                .overlay {
                                    RoundedRectangle(cornerRadius: GlassSheetKit.cardRadius, style: .continuous)
                                        .strokeBorder(Color(uiColor: HQPalette.cardEdge), lineWidth: HQShape.hairline)
                                }
                        }
                    }
                }
                let notes = ChatProgressWords.notes(card)
                if !notes.isEmpty {
                    VStack(alignment: .leading, spacing: dp(6)) {
                        Text("Notes").font(Font.hq(.subheadline, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Text(notes)
                            .font(Font.hq(inline ? .footnote : .subheadline))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("chat.progress.notes")
                    }
                }
                if let error = store.refreshError {
                    Text(error).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        .accessibilityIdentifier("chat.progress.error")
                }
                if store.canRefresh || canHide {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: dp(10)) { actions }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: dp(8)) { actions }
                    }
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(inline ? .regular : .large)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color.hqLabel)
            .tint(Color.hqTint)
        } else {
            ContentUnavailableView("No saved progress", systemImage: "checklist")
        }
    }

    private func summary(_ card: ChatProgressStore.Card) -> some View {
        let done = card.steps.filter { $0.status == "completed" }.count
        return VStack(alignment: .leading, spacing: dp(10)) {
            if let count = ChatProgressWords.count(card.steps) {
                Text(done == card.steps.count ? "Task complete" : "\(count) steps complete")
                    .font(Font.hq(inline ? .subheadline : .title3, weight: .semibold))
                    .accessibilityIdentifier("chat.progress.summary")
                ProgressView(value: Double(done), total: Double(card.steps.count))
                    .tint(done == card.steps.count ? Color.hqGreen : Color.hqTint)
                    .accessibilityHidden(true)
            }
            if card.updatedAtMs > 0 {
                TimelineView(.periodic(from: .now, by: 60)) { time in
                    Text(ChatProgressWords.updated(card.updatedAtMs, now: time.date) ?? "")
                        .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                }
            }
        }
    }

    private func stepRow(_ step: ChatProgressWords.Step) -> some View {
        let done = step.status == "completed"
        let current = step.status == "in_progress"
        return HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
            Image(systemName: done ? "checkmark.circle.fill" : current ? "circle.inset.filled" : "circle")
                .font(Font.hq(inline ? .subheadline : .body, weight: .medium))
                .foregroundStyle(done ? Color.hqGreen : current ? Color.hqTintText : Color.hqLabel3)
                .frame(minWidth: dp(20))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(step.step).font(Font.hq(inline ? .footnote : .body, weight: current ? .semibold : .regular))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(done ? Color.hqLabel2 : Color.hqLabel)
                if current {
                    Text("In progress").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqTintText)
                }
            }
        }
        .padding(.vertical, dp(inline ? 8 : 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.step)
        .accessibilityValue(ChatProgressWords.state(step.status))
        .accessibilityIdentifier("chat.progress.step.\(step.index)")
    }

    private var canHide: Bool {
        inline || (DeviceWord.isMac ? !store.isDismissed && ChatProgressPreference.isEnabled : store.shownCard != nil)
    }

    @ViewBuilder private var actions: some View {
        if store.canRefresh {
            Button {
                Task { await store.refresh() }
            } label: {
                Label(store.refreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
            }
            .accessibilityIdentifier("chat.progress.refresh")
            .disabled(store.refreshing)
        }
        if canHide {
            Button {
                store.dismiss()
                frame?.controller?.dismiss(animated: true)
            } label: {
                Label("Dismiss", systemImage: "eye.slash")
            }
            .tint(Color.hqLabel2)
            .accessibilityIdentifier("chat.progress.dismiss")
            .accessibilityHint("Hides this update and keeps it in Chat Info")
        }
    }
}
