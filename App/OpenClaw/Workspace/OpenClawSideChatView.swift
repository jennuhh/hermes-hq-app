// OpenClaw's /btw and /side sheet. The Session Tools companion shares the same
// questions, confirmations and failure states.
import SwiftUI
import UIKit

@MainActor
final class OpenClawSideChatViewController: UIHostingController<HQScaledRoot<OpenClawSideChatView>> {
    let model: OpenClawSideChatModel

    init(model: OpenClawSideChatModel, onClose: @escaping () -> Void) {
        self.model = model
        super.init(rootView: HQScaledRoot(OpenClawSideChatView(model: model, onClose: onClose)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

struct OpenClawSideChatView: View {
    @Bindable var model: OpenClawSideChatModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: dp(8)) {
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text("Side Chat")
                        .font(Font.hq(.headline))
                        .foregroundStyle(Color.hqLabel)
                        .accessibilityAddTraits(.isHeader)
                    Text(model.sessionTitle)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                OpenClawCompanionClearButton(model: model)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                }
                .ocButton(iconOnly: true)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close side chat")
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            if let digest = model.headlineDigest, !digest.isEmpty {
                OCNotice(digest, tone: .accent, systemImage: "sparkles")
                    .padding(.horizontal, dp(16))
                    .padding(.bottom, dp(8))
            }
            OCDivider()
            transcript
            OCDivider()
            OpenClawCompanionComposer(model: model, inSheet: true)
                .padding(dp(12))
        }
        .background(OCColor.page.ignoresSafeArea())
        .tint(OCColor.accentText)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: dp(16)) {
                    OpenClawCompanionStatus(model: model)
                    if model.turns.isEmpty {
                        if !model.loadingHistory && model.unavailableReason == nil && model.errorMessage == nil {
                            OCEmpty("Ask a side question",
                                    message: "Ask about this conversation or its workspace. Your agent keeps working and the main transcript stays unchanged.",
                                    systemImage: "bubble.left.and.bubble.right")
                                .padding(.vertical, dp(32))
                        }
                    } else {
                        OCHint("Only visible in Side Chat. These questions stay out of the main transcript.")
                        ForEach(model.turns) { turn in
                            OpenClawCompanionTurnView(model: model, turn: turn)
                                .id(turn.id)
                        }
                    }
                }
                .padding(dp(16))
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onChange(of: model.turns.last) { old, last in
                guard let last else { return }
                withAnimation(HQMotion.reduced || old == nil ? nil : .easeOut(duration: HQMotion.quick)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }
}

struct OpenClawCompanionClearButton: View {
    let model: OpenClawSideChatModel
    @State private var confirming = false

    var body: some View {
        if !model.turns.isEmpty && model.canClear {
            Button {
                confirming = true
            } label: {
                Image(systemName: "trash")
            }
            .ocButton(iconOnly: true)
            .disabled(model.busy)
            .accessibilityLabel("Clear side chat")
            .confirmationDialog("Clear Side Chat?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Clear Side Chat", role: .destructive) { Task { await model.clear() } }
            } message: {
                Text("This removes the side questions and answers for this session from the gateway. Your main chat stays unchanged.")
            }
        }
    }
}

struct OpenClawCompanionStatus: View {
    let model: OpenClawSideChatModel

    var body: some View {
        if model.loadingHistory || model.clearing {
            ProgressView(model.clearing ? "Clearing side chat…" : "Loading side chat…")
                .font(Font.hq(.footnote))
                .controlSize(.small)
                .frame(maxWidth: .infinity)
        }
        if let reason = model.unavailableReason {
            OCNotice(reason, tone: .warn)
        } else if let error = model.errorMessage {
            OCNotice(error, tone: .bad)
            Button("Refresh Side Chat") { Task { await model.loadHistory() } }
                .ocButton()
                .disabled(model.busy)
        }
    }
}

struct OpenClawCompanionTurnView: View {
    let model: OpenClawSideChatModel
    let turn: OpenClawSideChatTurn

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            VStack(alignment: .leading, spacing: dp(6)) {
                if let quote = turn.quotedSelection {
                    Text(quote)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(3)
                        .padding(.leading, dp(8))
                        .overlay(alignment: .leading) {
                            Rectangle().fill(OCColor.accent).frame(width: dp(2))
                        }
                }
                Text(turn.question).foregroundStyle(Color.hqLabel)
            }
            .font(Font.hq(.subheadline))
            .textSelection(.enabled)
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(8))
            .ocCardBack(.control, fill: OCColor.accent.opacity(0.12))
            .padding(.leading, dp(32))
            .frame(maxWidth: .infinity, alignment: .trailing)

            VStack(alignment: .leading, spacing: dp(6)) {
                if turn.isPending {
                    HStack(spacing: dp(6)) {
                        ProgressView().controlSize(.small)
                        Text("Thinking…").foregroundStyle(Color.hqLabel2)
                    }
                } else if let answer = turn.answer {
                    Text(answer)
                        .foregroundStyle(turn.isError ? Color.hqRed : Color.hqLabel)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if turn.isError {
                        Button("Retry") { Task { await model.retry(turnId: turn.id) } }
                            .ocButton()
                            .disabled(model.busy || model.unavailableReason != nil)
                    }
                }
            }
            .font(Font.hq(.subheadline))
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(8))
            .ocCardBack(.control, fill: OCColor.inset)
            .padding(.trailing, dp(32))
        }
    }
}

struct OpenClawCompanionComposer: View {
    @Bindable var model: OpenClawSideChatModel
    var inSheet: Bool
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            if let quote = model.stagedQuote {
                HStack(spacing: dp(8)) {
                    Image(systemName: "text.quote").accessibilityHidden(true)
                    Text(quote).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.stagedQuote = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .ocButton(iconOnly: true)
                        .accessibilityLabel("Remove quote")
                }
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
            }

            HStack(alignment: .bottom, spacing: dp(8)) {
                TextField("Ask about this session…", text: $model.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .ocField()
                    .focused($inputFocused)
                    .submitLabel(.send)
                    .onSubmit { if model.canSendDraft { Task { await model.ask() } } }
                    .accessibilityIdentifier(inSheet ? "openclaw.side-chat.draft" : "openclaw.session-tools.companion-draft")
                Button {
                    Task { await model.ask() }
                } label: {
                    Image(systemName: "arrow.up")
                }
                .ocButton(.primary, iconOnly: true)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.canSendDraft)
                .accessibilityLabel("Ask side chat")
            }
            if model.trimmedDraftUTF16Count > 280 {
                Text("\(model.trimmedDraftUTF16Count)/\(OpenClawSideChatModel.maxQuestionUTF16)")
                    .font(Font.hq(.caption2).monospacedDigit())
                    .foregroundStyle(model.isDraftOverLimit ? Color.hqRed : Color.hqLabel2)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .onAppear { inputFocused = inSheet && model.unavailableReason == nil }
    }
}

extension Notification.Name {
    /// Posted when `/btw`, `/side`, or "Side Chat" is picked in an OpenClaw chat. MainTabController presents the sheet.
    /// `userInfo`: `["sessionKey": String, "title": String, "question": String?, "quote": String?]`.
    static let hqOpenClawOpenSideChat = Notification.Name("hq.openClaw.openSideChat")
}
