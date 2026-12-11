// Side Chat (/btw, /side, ⇧⌘S) rail & sheet for OpenClaw sessions:
// Answers questions about the active conversation and workspace without interrupting the main run
// or polluting chat.history.

import SwiftUI
import UIKit

@MainActor
final class OpenClawSideChatViewController: UIHostingController<OpenClawSideChatView> {
    let model: OpenClawSideChatModel

    init(model: OpenClawSideChatModel, onClose: @escaping () -> Void) {
        self.model = model
        super.init(rootView: OpenClawSideChatView(model: model, onClose: onClose))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

struct OpenClawSideChatView: View {
    @Bindable var model: OpenClawSideChatModel
    let onClose: () -> Void
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if let digest = model.headlineDigest, !digest.isEmpty {
                digestBanner(digest)
            }
            if let err = model.errorMessage, !err.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqRed)
                    Text(err)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqRed)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.hqRed.opacity(0.08))
            }
            Divider()
            transcriptArea
            Divider()
            composerArea
        }
        .background(Color.hqPage)
        .task {
            await model.loadHistory()
            inputFocused = true
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("Side Chat")
                        .font(Font.hq(.subheadline, weight: .semibold))
                    Text("BTW")
                        .font(Font.hq(.caption2, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.hqTint.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.hqTint)
                }
                Text("Not saved to chat history · \(model.sessionTitle)")
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !model.turns.isEmpty {
                Button {
                    Task { await model.clear() }
                } label: {
                    Image(systemName: "trash")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear side chat")
            }

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close side chat")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func digestBanner(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqTint)
            Text(text)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.hqGroupedCard)
    }

    private var transcriptArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if model.turns.isEmpty {
                    emptyState
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.turns) { turn in
                            turnCard(turn)
                                .id(turn.id)
                        }
                    }
                    .padding(14)
                }
            }
            .onChange(of: model.turns.count) { _, _ in
                if let lastId = model.turns.last?.id {
                    withAnimation(HQMotion.reduced ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo(lastId, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                .font(Font.hq(.title2))
                .foregroundStyle(Color.hqLabel2)
            Text("Ask a quick side question")
                .font(Font.hq(.subheadline, weight: .semibold))
            Text("Side chat reads this session and workspace without interrupting the active run or adding to the transcript.")
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func turnCard(_ turn: OpenClawSideChatTurn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let quote = turn.quotedSelection, !quote.isEmpty {
                Text(quote)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(3)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Color.hqTint.opacity(0.56))
                            .frame(width: 2)
                    }
            }

            Text(turn.question)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)

            if turn.isPending {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Thinking…")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
            } else if let answer = turn.answer {
                Text(answer)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(turn.isError ? .red : .primary)
                    .textSelection(.enabled)

                if turn.isError {
                    Button {
                        Task { await model.retry(turnId: turn.id) }
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .font(Font.hq(.caption, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(turn.isError ? Color.red.opacity(0.08) : Color.hqGroupedCard)
        )
    }

    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote = model.stagedQuote, !quote.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "text.quote")
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqTint)
                    Text(quote)
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        model.stagedQuote = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .trailing, spacing: 4) {
                    TextField("Ask about this session…", text: $model.draft, axis: .vertical)
                        .lineLimit(1...5)
                        .font(Font.hq(.subheadline))
                        .focused($inputFocused)
                        .onSubmit {
                            if model.canSendDraft { Task { await model.ask() } }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: 10))
                    if model.trimmedDraftUTF16Count > 280 {
                        Text("\(model.trimmedDraftUTF16Count)/\(OpenClawSideChatModel.maxQuestionUTF16)")
                            .font(Font.hq(.caption2).monospacedDigit())
                            .foregroundStyle(model.isDraftOverLimit ? Color.hqRed : Color.hqLabel2)
                    }
                }

                Button {
                    Task { await model.ask() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(Font.hq(.title2))
                        .foregroundStyle(
                            model.canSendDraft
                            ? Color.hqTint
                            : Color.secondary.opacity(0.4)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!model.canSendDraft)
                .accessibilityLabel("Ask side chat")
            }
        }
        .padding(12)
    }
}

extension Notification.Name {
    /// Posted when `/btw`, `/side`, or "Side Chat" is picked in an OpenClaw chat; MainTabController presents the sheet.
    /// `userInfo`: `["sessionKey": String, "title": String, "question": String?, "quote": String?]`.
    static let hqOpenClawOpenSideChat = Notification.Name("hq.openClaw.openSideChat")
}
