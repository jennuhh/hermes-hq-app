import UIKit

// [alerts] The prompt cell's side of a rich incoming Slack / channel notification card: hosts MessageAlertCardView,
// forwards Reply / Open / More / Show Thread taps, and provides long-press context menu actions.

@MainActor struct AlertCellViews {
    var view: MessageAlertCardView?
    var row: MessageAlertCardRow?
}

extension ChatPromptCell {
    func configureAlert(_ spec: PromptRow, _ l: PromptRowLayout) {
        guard case .alert(let row) = spec.kind, let g = l.alert else {
            alertViews.view?.isHidden = true
            alertViews.view?.cancelLoads()
            alertViews.row = nil
            return
        }
        let view = alertViews.view ?? makeAlertView()
        alertViews.row = row
        view.isHidden = false
        view.frame = overlayFrame
        // Sit right above `card` and below every TextDrawView so decorative fills paint behind crisp text.
        contentView.insertSubview(view, aboveSubview: askHostCard)
        view.configure(g)
    }

    func alertAccessibility(card: UIView) -> [Any]? {
        guard alertViews.row != nil, let view = alertViews.view else { return nil }
        card.accessibilityIdentifier = "alert.card"
        return [card] + view.ordered
    }

    func alertContextMenu() -> UIMenu? {
        guard let row = alertViews.row else { return nil }
        let alert = row.alert
        var actions: [UIAction] = [
            UIAction(title: "Copy Message", image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = alert.copyableText
                Haptics.play(.light)
            },
        ]
        if !alert.note.isEmpty && !alert.body.isEmpty {
            actions.append(UIAction(title: "Copy Bot Note", image: UIImage(systemName: "text.bubble")) { _ in
                UIPasteboard.general.string = alert.note
                Haptics.play(.light)
            })
        }
        if alert.action != .none && !alert.action.buttonTitle.isEmpty {
            let symbol = alert.action.symbolName.isEmpty ? "arrowshape.turn.up.left" : alert.action.symbolName
            actions.append(UIAction(title: alert.action.buttonTitle, image: UIImage(systemName: symbol)) { [weak self] _ in
                self?.handler?.alertCardReply(row)
            })
        }
        if let link = alert.link {
            let icon = alert.isMeetingLink ? "video.fill" : "arrow.up.right"
            actions.append(UIAction(title: link.title, image: UIImage(systemName: icon)) { [weak self] _ in
                self?.handler?.alertCardOpen(row)
            })
            actions.append(UIAction(title: "Copy Link", image: UIImage(systemName: "link")) { _ in
                UIPasteboard.general.string = link.url.absoluteString
                Haptics.play(.light)
            })
        }
        // [alerts] A card read from the bot's plain text can be wrong; this puts the bot's own words back.
        if let key = MessageAlertRowsInput.originalKey(rowId: row.rowId, messageId: row.messageId) {
            actions.append(UIAction(title: "Show Original", image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
                self?.handler?.alertCardToggle(rowId: row.rowId, key: key)
            })
        }
        return UIMenu(children: actions)
    }

    func resetAlert() {
        alertViews.view?.cancelLoads()
        alertViews.row = nil
    }

    private func makeAlertView() -> MessageAlertCardView {
        let view = MessageAlertCardView()
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.onReply = { [weak self] in
            guard let self, let row = self.alertViews.row, !row.replying else { return }
            self.handler?.alertCardReply(row)
        }
        view.onOpenLink = { [weak self] in
            guard let self, let row = self.alertViews.row else { return }
            self.handler?.alertCardOpen(row)
        }
        view.onBodyToggle = { [weak self] in
            guard let self, let row = self.alertViews.row else { return }
            self.handler?.alertCardToggle(rowId: row.rowId, key: MessageAlertRowsInput.bodyExpandKey(row.rowId))
        }
        view.onThread = { [weak self] in
            guard let self, let row = self.alertViews.row else { return }
            self.handler?.alertCardThread(row)
        }
        contentView.addSubview(view)
        alertViews.view = view
        return view
    }
}
