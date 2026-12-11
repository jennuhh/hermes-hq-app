import UIKit

// [proactive-deck] Prompt cell hosting for ProactiveDeckView, mirroring ChatPromptCell+Travel.swift.

@MainActor struct ProactiveDeckCellViews {
    var deck: ProactiveDeckView?
    var row: ProactiveDeckRow?
}

extension ChatPromptCell {
    func configureProactiveDeck(_ spec: PromptRow, _ l: PromptRowLayout) {
        guard case .proactiveDeck(let row) = spec.kind, let g = l.proactiveDeck else {
            proactiveDeckViews.deck?.isHidden = true
            proactiveDeckViews.row = nil
            return
        }
        let view = proactiveDeckViews.deck ?? makeProactiveDeckView()
        proactiveDeckViews.row = row
        view.isHidden = false
        view.frame = overlayFrame
        view.configure(row, g)
    }

    func proactiveDeckAccessibility() -> [Any]? {
        guard proactiveDeckViews.row != nil, let view = proactiveDeckViews.deck else { return nil }
        return [view]
    }

    /// This cell shows that deck's row right now.
    func showsProactiveDeck(_ row: ProactiveDeckRow) -> Bool {
        guard let shown = proactiveDeckViews.row else { return false }
        return shown.rowId == row.rowId && shown.deck.id == row.deck.id
    }

    func resetProactiveDeck() {
        proactiveDeckViews.deck?.reset()
        proactiveDeckViews.row = nil
    }

    private func makeProactiveDeckView() -> ProactiveDeckView {
        let view = ProactiveDeckView()
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // The row comes from the deck view (the one the card left), and counts only while this cell still shows it:
        // a cell handed to another row in the meantime sends nothing for the old one.
        view.onStart = { [weak self] row, task in
            guard let self, self.showsProactiveDeck(row) else { return false }
            return self.handler?.proactiveDeck(row, start: task) ?? false
        }
        view.onHide = { [weak self] row, task in
            guard let self, self.showsProactiveDeck(row) else { return false }
            return self.handler?.proactiveDeck(row, hide: task) ?? false
        }
        view.onUndoHide = { [weak self] row in
            guard let self, self.showsProactiveDeck(row) else { return }
            self.handler?.proactiveDeckUndoHide(row)
        }
        contentView.addSubview(view)
        proactiveDeckViews.deck = view
        return view
    }
}
