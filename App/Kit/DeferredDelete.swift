// [undo-delete] Owner 2026-12-05 (Grok Bot design study): Delete Chat asks nothing and can be taken back. The row goes
// at once and "Chat Deleted · Undo" shows for about 8 s; the delete itself is sent only when the toast ends without
// Undo (its time runs out or it is explicitly dismissed). Undo puts the row back and sends
// nothing. If the app quits while the toast shows, nothing was sent: the chat is still there on the next launch.

import UIKit

@MainActor final class DeferredDelete {
    enum State: Equatable { case pending, undone, committing, done, failed }

    /// How long the toast waits (HQToast's clock holds it while touched, and longer at accessibility sizes).
    static let seconds: TimeInterval = 8

    private(set) var state: State = .pending
    /// The toast on show (nil once it is gone, or when there was nowhere to show it).
    private(set) weak var toast: HQToast?
    private let restore: () -> Void
    private let commit: () async throws -> Void
    private let failed: (Error) -> Void

    /// A single recovery action for consecutive chat deletions. Each write still owns its own failure and restoration.
    @MainActor final class Batch {
        private var items: [DeferredDelete]
        let groupable: Bool

        init(_ first: DeferredDelete, groupable: Bool) {
            items = [first]
            self.groupable = groupable
        }

        func append(_ item: DeferredDelete, to toast: HQToast) {
            items.append(item)
            item.toast = toast
            toast.updateChatDeletes(count: items.count)
        }

        func undo() { for item in items.reversed() { item.undo() } }
        func expire() { for item in items { item.expire() } }
    }

    /// Hides the row now (`hide`); `restore` brings it back (Undo, or the delete failing); `commit` sends the delete.
    init(hide: () -> Void, restore: @escaping () -> Void, commit: @escaping () async throws -> Void,
         failed: @escaping (Error) -> Void) {
        self.restore = restore
        self.commit = commit
        self.failed = failed
        hide()
    }

    /// Undo: the row comes back and nothing is sent.
    func undo() {
        guard state == .pending else { return }
        state = .undone
        restore()
    }

    /// The toast ended without Undo: the delete goes to the gateway now. A failure puts the row back and says why.
    @discardableResult
    func expire() -> Task<Void, Never>? {
        guard state == .pending else { return nil }
        state = .committing
        return Task { [self] in
            do {
                try await commit()
                state = .done
            } catch {
                state = .failed
                restore()
                failed(error)
            }
        }
    }

    /// Hides the row, shows "Chat Deleted · Undo" over `host` and sends the delete when it ends without Undo.
    @discardableResult
    static func run(label: String = "Chat Deleted", in host: UIViewController?, hide: () -> Void,
                    restore: @escaping () -> Void, commit: @escaping () async throws -> Void,
                    failed: @escaping (Error) -> Void) -> DeferredDelete {
        let pending = DeferredDelete(hide: hide, restore: restore, commit: commit, failed: failed)
        guard let view = HQToast.target(in: host)?.view, view.window != nil, !view.isHidden else {
            // No visible way back. Do not send a destructive request the person has no chance to undo.
            pending.undo()
            return pending
        }
        let groupable = label == "Chat Deleted"
        // A sheet may cover another host in the same window. Keep its Undo on the surface the person can reach.
        if groupable, let toast = HQToast.recovery(in: view), toast.superview === view,
           let batch = toast.chatDeletes, batch.groupable {
            batch.append(pending, to: toast)
            return pending
        }
        let batch = Batch(pending, groupable: groupable)
        pending.toast = HQToast.show(label: label, duration: seconds, in: host,
                                     onExpire: { batch.expire() }, onUndo: { batch.undo() })
        pending.toast?.chatDeletes = batch
        return pending
    }

    /// The toast went without ending (its screen was torn down): nothing was sent, so the row comes back.
    isolated deinit {
        if state == .pending { restore() }
    }
}
