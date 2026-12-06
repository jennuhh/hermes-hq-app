// [undo-delete] Delete Chat with Undo (`DeferredDelete`): the row goes at once, the delete is sent only when the
// "Chat Deleted" toast ends without Undo.

import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite struct DeferredDeleteTests {
    private struct Refused: Error {}

    /// What a run did: hidden, put back, sent, failed.
    @MainActor private final class Ledger {
        var hidden = 0, restored = 0, sent = 0, failed = 0
    }

    private func buttons(in view: UIView) -> [UIButton] {
        if let button = view as? UIButton { return [button] }
        return view.subviews.flatMap(buttons)
    }

    private func host() -> (UIViewController, UIWindow) {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        return (host, window)
    }

    private func run(in host: UIViewController?, _ ledger: Ledger, refuse: Bool = false) -> DeferredDelete {
        DeferredDelete.run(in: host, hide: { ledger.hidden += 1 }, restore: { ledger.restored += 1 }, commit: {
            ledger.sent += 1
            if refuse { throw Refused() }
        }, failed: { _ in ledger.failed += 1 })
    }

    private func settle(_ pending: DeferredDelete) async {
        for _ in 0..<200 where pending.state == .pending || pending.state == .committing { await Task.yield() }
    }

    @Test func undoPutsTheRowBackAndSendsNothing() async {
        let (host, window) = host()
        defer { window.isHidden = true }
        let ledger = Ledger()
        let pending = run(in: host, ledger)
        #expect(ledger.hidden == 1, "the row goes at once")
        #expect(ledger.sent == 0, "nothing is sent while the toast shows")
        let toast = pending.toast
        #expect(toast != nil)
        let undo = toast.flatMap { buttons(in: $0).first { !$0.isHidden } }
        #expect(undo != nil, "the toast has Undo")
        undo?.sendActions(for: .primaryActionTriggered)
        toast?.dismiss(animated: false)   // the toast ending after Undo sends nothing either
        await settle(pending)
        #expect(pending.state == .undone)
        #expect(ledger.restored == 1)
        #expect(ledger.sent == 0)
    }

    @Test func theToastEndingWithoutUndoSendsTheDelete() async {
        let (host, window) = host()
        defer { window.isHidden = true }
        let ledger = Ledger()
        let pending = run(in: host, ledger)
        #expect(ledger.sent == 0)
        pending.toast?.dismiss(animated: false)   // its time ran out (or it was swiped away)
        await settle(pending)
        #expect(pending.state == .done)
        #expect(ledger.sent == 1)
        #expect(ledger.restored == 0, "the row stays gone")
        pending.undo()   // too late: nothing to take back
        #expect(ledger.restored == 0)
    }

    @Test func aRefusedDeletePutsTheRowBackAndSaysSo() async {
        let (host, window) = host()
        defer { window.isHidden = true }
        let ledger = Ledger()
        let pending = run(in: host, ledger, refuse: true)
        pending.toast?.dismiss(animated: false)
        await settle(pending)
        #expect(pending.state == .failed)
        #expect(ledger.sent == 1)
        #expect(ledger.restored == 1)
        #expect(ledger.failed == 1)
    }

    @Test func expiringTwiceSendsOnce() async {
        let ledger = Ledger()
        let pending = DeferredDelete(hide: { ledger.hidden += 1 }, restore: { ledger.restored += 1 },
                                     commit: { ledger.sent += 1 }, failed: { _ in ledger.failed += 1 })
        let first = pending.expire()
        #expect(pending.expire() == nil)
        await first?.value
        #expect(ledger.sent == 1)
        #expect(pending.state == .done)
    }
}
