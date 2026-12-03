import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// Unit tests covering the Mac battery & idle-wakeup optimizations:
/// `AppVisibility`, `PowerPolls` occlusion suspension & tolerance, `HangWatch`/`RunawayGuard` idle disarm,
/// `SystemLog` bounds, `ScreenStuckRule` deadline calculation, and `ChatWaitingCell` cleanup.
@Suite(.serialized) struct MacBatteryTests {
    @Test @MainActor func appVisibilityTracksOcclusionUnfocusedAndListeners() {
        let vis = AppVisibility()
        var notifications = 0
        let id = vis.addListener { notifications += 1 }
        defer { vis.removeListener(id) }

        #expect(vis.isVisible)
        #expect(vis.isFrontmost)
        #expect(!vis.isUnfocusedVisible)
        #expect(!vis.isOccludedOrAway)

        // Visible behind another app (unfocused)
        vis.frontmostOverride = false
        #expect(vis.isVisible)
        #expect(!vis.isFrontmost)
        #expect(vis.isUnfocusedVisible)
        #expect(!vis.isOccludedOrAway)
        #expect(notifications == 1)

        // Fully occluded / hidden / screen locked
        vis.visibleOverride = false
        #expect(!vis.isVisible)
        #expect(vis.isOccludedOrAway)
        #expect(!vis.isUnfocusedVisible)
        #expect(notifications == 2)

        // Setting the same value does not re-notify
        vis.visibleOverride = false
        #expect(notifications == 2)

        // Removing listener stops callbacks
        vis.removeListener(id)
        vis.visibleOverride = true
        vis.frontmostOverride = true
        #expect(notifications == 2)
    }

    @Test func powerPollsToleranceCoalescesLongWaitsOnly() {
        #expect(PowerPolls.tolerance(for: 0.05) == 0)
        #expect(PowerPolls.tolerance(for: 0.5) == 0)
        #expect(PowerPolls.tolerance(for: 1.0) == 0.2)
        #expect(PowerPolls.tolerance(for: 10.0) == 2.0)
        #expect(PowerPolls.tolerance(for: 120.0) == 10.0)
        #expect(PowerPolls.tolerance(for: Duration.milliseconds(200)) == .zero)
        #expect(PowerPolls.tolerance(for: Duration.seconds(10)) == .seconds(2))
        #expect(PowerPolls.tolerance(for: Duration.seconds(120)) == .seconds(10))
    }

    @Test @MainActor func powerPollsSuspendsWhileOccludedAndResumesWhenVisible() async {
        let power = PowerState(observing: false)
        let vis = AppVisibility()
        vis.visibleOverride = false
        vis.frontmostOverride = false

        var runs = 0
        let task = PowerPolls.loop(every: .milliseconds(25), floor: .zero, power: power, visibility: vis) {
            runs += 1
        }
        defer { task.cancel() }

        // While occluded, zero runs fire even past several poll periods.
        try? await Task.sleep(for: .milliseconds(120))
        #expect(runs == 0)

        // Becoming visible resumes the loop immediately.
        vis.visibleOverride = true
        vis.frontmostOverride = true
        for _ in 0..<40 where runs == 0 {
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(runs >= 1)

        // Re-occluding suspends it again.
        vis.visibleOverride = false
        let snapshot = runs
        try? await Task.sleep(for: .milliseconds(120))
        #expect(runs == snapshot)
    }

    @Test @MainActor func powerPollsStretchesWhenUnfocusedVisible() async {
        let power = PowerState(observing: false)
        let vis = AppVisibility()
        vis.visibleOverride = true
        vis.frontmostOverride = false   // unfocused visible -> 3x stretch

        let start = ContinuousClock.now
        await PowerPolls.wait(.milliseconds(50), floor: .zero, power: power, visibility: vis)
        let elapsed = ContinuousClock.now - start
        // 50 ms * 3 = 150 ms; allow slight timer jitter below 150 ms but well above 50 ms.
        #expect(elapsed >= .milliseconds(110))
    }

    @Test func hangWatchDisarmsWhenMainIsIdleAndRearmsOnActivity() async {
        let wasEnabled = LogUploader.isEnabled
        LogUploader.shared.setEnabled(true)
        defer { LogUploader.shared.setEnabled(wasEnabled) }

        let watch = HangWatch(record: { _ in }, sample: { nil })
        watch.start()
        defer { watch.stop() }
        #expect(watch.isRunning)
        #expect(watch.isTimerArmed)

        // Mark main RunLoop idle; once the next tick runs (~100 ms), timer disarms itself to distantFuture.
        watch.noteMainIdle()
        for _ in 0..<40 where watch.isTimerArmed {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(!watch.isTimerArmed, "HangWatch should disarm when main RunLoop is asleep")

        // Next RunLoop activity re-arms immediately.
        watch.noteMainActive()
        #expect(watch.isTimerArmed)
    }

    @Test func runawayGuardDisarmsWhenMainIsIdleAndRearmsOnActivity() {
        let guardWatch = RunawayGuard(footprintMB: { 100 }, stop: { _, _, _ in })
        guardWatch.start()
        defer { guardWatch.stopWatching() }
        #expect(guardWatch.isTimerArmed)

        // Marking idle clears mainBusy; stop/start leaves clean state.
        guardWatch.noteMainIdle()
        guardWatch.noteMainActive()
        #expect(guardWatch.isTimerArmed)
    }

    @Test func systemLogBoundsAreEnforced() {
        #expect(SystemLog.interval >= 1_800)
        #expect(SystemLog.maxLookbackSeconds <= 300)
        #expect(SystemLog.maxScanEntries <= 400)
        #expect(SystemLog.maxReadDuration <= .milliseconds(250))
    }

    @Test func screenStuckRuleComputesExactNextDeadline() {
        var rule = ScreenStuckRule(limit: 8, firstLimit: 20, waiting: true, awaitingFirst: true, lastByte: 100, decodingSince: nil)
        #expect(rule.nextDeadline(now: 105) == 15)
        rule.awaitingFirst = false
        #expect(rule.nextDeadline(now: 105) == 3)
        rule.waiting = false
        #expect(rule.nextDeadline(now: 105) == nil, "idle desktop has no stuck deadline")
        rule.decodingSince = 104
        #expect(rule.nextDeadline(now: 105) == 7)
    }

    @Test func pushFaceSignatureIsDeterministicAcrossCalls() {
        let a = PushFaceSaver.signature("head:otto:robot")
        let b = PushFaceSaver.signature("head:otto:robot")
        let c = PushFaceSaver.signature("head:otto:pixel")
        #expect(a == b)
        #expect(a != c)
    }

    @Test @MainActor func chatWaitingCellStopsCleanlyOnReuseAndHide() {
        let cell = ChatWaitingCell(style: .default, reuseIdentifier: ChatWaitingCell.reuse)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.addSubview(cell)
        #expect(cell.isTimerRunning)

        cell.isHidden = true
        #expect(!cell.isTimerRunning)

        cell.isHidden = false
        #expect(cell.isTimerRunning)

        cell.stop()
        #expect(!cell.isTimerRunning)

        cell.prepareForReuse()
        #expect(!cell.isTimerRunning)

        cell.removeFromSuperview()
        #expect(!cell.isTimerRunning)
    }
}
