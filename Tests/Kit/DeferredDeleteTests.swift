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

    private func host(_ host: UIViewController = UIViewController()) -> (UIViewController, UIWindow) {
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

    @Test func copyAndOtherNoticesDoNotExpireUndo() throws {
        let (host, window) = host()
        defer { window.isHidden = true }
        let ledger = Ledger()
        let pending = run(in: host, ledger)
        let toast = try #require(pending.toast)
        let clock = toast.clock
        let copied = HQToast.copied(in: host)
        #expect(copied?.isOnShow == true)
        #expect(HQToast.recovery(in: host.view) === toast)
        host.view.layoutIfNeeded()
        if let copied { #expect(copied.frame.maxY <= toast.frame.minY) }
        let notice = HQToast.show("Saved", in: host)
        #expect(pending.state == .pending && ledger.sent == 0)
        #expect(toast.clock == clock)
        toast.undoFromMenu()
        #expect(pending.state == .undone && ledger.restored == 1)
        notice?.dismiss(animated: false)
    }

    @Test func consecutiveDeletesRestartOneClockAndUndoTogether() throws {
        let (host, window) = host()
        defer { window.isHidden = true }
        let first = Ledger(), second = Ledger()
        let one = run(in: host, first)
        let toast = try #require(one.toast)
        toast.setHold(.voiceOver, true)
        let two = run(in: host, second)
        #expect(two.toast === toast)
        #expect(toast.clock.remaining >= DeferredDelete.seconds)
        #expect(toast.clock.holds.contains(.voiceOver) && !toast.clock.isRunning)
        let button = try #require(buttons(in: toast).first { $0.accessibilityIdentifier == "undo-pill.undo" })
        #expect(button.configuration?.title == "Undo All")
        if !DeviceWord.isMac {
            host.view.layoutIfNeeded()
            #expect(button.bounds.height >= 44 && button.bounds.width >= 44)
        }
        button.sendActions(for: .primaryActionTriggered)
        #expect(one.state == .undone && two.state == .undone)
        #expect(first.restored == 1 && second.restored == 1)
        #expect(first.sent == 0 && second.sent == 0)
    }

    @Test func batchRestoresOnlyFailedRows() async throws {
        let (host, window) = host()
        defer { window.isHidden = true }
        let first = Ledger(), second = Ledger()
        let one = run(in: host, first)
        let two = run(in: host, second, refuse: true)
        let toast = try #require(two.toast)
        toast.dismiss(animated: false)
        toast.dismiss(animated: false)
        await settle(one)
        await settle(two)
        #expect(first.sent == 1 && first.restored == 0 && one.state == .done)
        #expect(second.sent == 1 && second.restored == 1 && second.failed == 1 && two.state == .failed)
    }

    @Test func windowsAndDifferentActionsKeepIndependentRecovery() throws {
        let (firstHost, firstWindow) = host()
        let (secondHost, secondWindow) = host()
        defer { firstWindow.isHidden = true; secondWindow.isHidden = true }
        let first = run(in: firstHost, Ledger())
        let second = run(in: secondHost, Ledger())
        #expect(first.toast !== second.toast)
        var archived = true
        let archive = try #require(UndoPill.show(label: "Archived", in: firstHost) { archived = false })
        #expect(first.state == .pending && second.state == .pending)
        #expect(HQToast.recovery(in: firstHost.view) === archive)
        #expect(HQToast.recovery(in: secondHost.view) === second.toast)
        archive.undoFromMenu()
        #expect(!archived && HQToast.recovery(in: firstHost.view) === first.toast)
        first.toast?.undoFromMenu()
        #expect(first.state == .undone && second.state == .pending)
        second.toast?.undoFromMenu()
        #expect(second.state == .undone)
    }

    @Test func dismissingTheDrawerKeepsItsRecoveryOnTheSameWindowAndClock() throws {
        let (page, window) = host()
        defer { window.isHidden = true }
        let drawer = UIViewController()
        page.view.addSubview(drawer.view)
        let ledger = Ledger()
        let pending = run(in: drawer, ledger)
        let toast = try #require(pending.toast)
        toast.setHold(.voiceOver, true)
        let clock = toast.clock
        var archived = true
        let archive = try #require(UndoPill.show(label: "Archived", in: drawer) { archived = false })
        HQToast.moveRecovery(from: drawer, to: page)
        drawer.view.removeFromSuperview()
        page.view.layoutIfNeeded()
        #expect(toast.superview === page.view && archive.superview === page.view)
        #expect(archive.frame.maxY <= toast.frame.minY)
        #expect(toast.clock == clock)
        #expect(pending.state == .pending && ledger.sent == 0)
        archive.undoFromMenu()
        toast.undoFromMenu()
        #expect(!archived && pending.state == .undone)
        #expect(ledger.restored == 1 && ledger.sent == 0)
    }

    @Test func recoveryCannotBeMovedToADifferentWindow() throws {
        let (page, window) = host()
        let (other, another) = host()
        defer { window.isHidden = true; another.isHidden = true }
        let ledger = Ledger()
        let pending = run(in: page, ledger)
        let toast = try #require(pending.toast)
        HQToast.moveRecovery(from: page, to: other)
        #expect(toast.superview === page.view)
        toast.removeFromSuperview()
        #expect(pending.state == .undone && ledger.sent == 0)
    }

    @Test func losingTheHostNeverCommitsADelete() {
        let ledger = Ledger()
        let unavailable = run(in: nil, ledger)
        #expect(unavailable.state == .undone)
        let (host, window) = host()
        defer { window.isHidden = true }
        let pending = run(in: host, ledger)
        pending.toast?.removeFromSuperview()
        #expect(pending.state == .undone)
        #expect(ledger.restored == 2 && ledger.sent == 0)
    }

    @Test func leavingTheOriginatingTabKeepsHeldRecoveryInItsWindow() throws {
        let page = UIViewController(), next = UIViewController()
        let tabs = UITabBarController()
        tabs.viewControllers = [page, next]
        let (_, window) = host(tabs)
        let previous = HQToast.awayPillShowing
        defer { HQToast.awayPillShowing = previous; window.isHidden = true }
        HQToast.awayPillShowing = { true }
        let ledger = Ledger()
        let pending = run(in: page, ledger)
        let toast = try #require(pending.toast)
        #expect(toast.clock.holds.contains(.away))
        tabs.selectedViewController = next
        let notice = HQToast.copied(in: next)
        tabs.view.layoutIfNeeded()
        #expect(toast.frame.maxY <= tabs.contentLayoutGuide.layoutFrame.maxY)
        if let notice { #expect(notice.frame.maxY <= toast.frame.minY) }
        HQToast.awayPillShowing = { false }
        toast.awayChanged()
        #expect(toast.isOnShow && toast.clock.isRunning)
        #expect(HQToast.recovery(in: tabs.view) === toast)
        #expect(pending.state == .pending && ledger.sent == 0)
        toast.undoFromMenu()
        #expect(ledger.restored == 1 && ledger.sent == 0)
        notice?.dismiss(animated: false)
    }
}
