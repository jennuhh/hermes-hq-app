// [quick-thinking] Unit tests for ThinkingBar external scrubbing, QuickThinkingOverlay release classification &
// non-thinking/offline states, and ComposerView's upward pull gate.

import UIKit
import Testing
@testable import HermesHQNative

@Suite("Menus · quick thinking")
struct QuickThinkingTests {
    private static func makeState(efforts: [String] = ["none", "low", "medium", "high", "ultra"],
                                  effort: String = "medium",
                                  offline: Bool = false) -> ModelPanelState {
        ModelPanelState(
            name: "Opus 5.5",
            tag: nil,
            provider: "anthropic",
            facts: [],
            efforts: efforts,
            effort: effort,
            fastSupported: true,
            fastOn: false,
            approvalMode: "smart",
            yolo: false,
            favorites: [],
            recents: [],
            offline: offline
        )
    }

    @MainActor @Test func externalScrubMovesStopAndCommits() {
        let bar = ThinkingBar(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        bar.stops = ["none", "low", "medium", "high", "ultra"]
        bar.setStop(1, animated: false)
        bar.layoutIfNeeded()

        var valueChanges = 0
        var commits = 0
        bar.addAction(UIAction { _ in valueChanges += 1 }, for: .valueChanged)
        bar.addAction(UIAction { _ in commits += 1 }, for: .primaryActionTriggered)

        bar.beginExternalScrub()
        bar.scrubExternal(byDeltaX: 160)
        #expect(bar.stop > 1, "dragging right advances the thinking level")
        #expect(valueChanges >= 1)
        #expect(commits == 0, "does not commit until finger lifts")

        let chosen = bar.stop
        bar.endExternalScrub(commit: true)
        #expect(bar.stop == chosen)
        #expect(commits == 1, "commits once on release")
    }

    @MainActor @Test func externalScrubCancelRevertsToStartStop() {
        let bar = ThinkingBar(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        bar.stops = ["none", "low", "medium", "high", "ultra"]
        bar.setStop(2, animated: false)
        bar.layoutIfNeeded()

        var commits = 0
        bar.addAction(UIAction { _ in commits += 1 }, for: .primaryActionTriggered)

        bar.beginExternalScrub()
        bar.scrubExternal(byDeltaX: 180)
        #expect(bar.stop != 2)

        bar.endExternalScrub(commit: false)
        #expect(bar.stop == 2, "cancel restores the original level")
        #expect(commits == 0, "cancel does not commit")
    }

    @MainActor @Test func externalScrubTracksOverscrollAndReturnsThroughBothEndpoints() {
        let bar = ThinkingBar(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        bar.stops = ["none", "low", "medium", "high", "ultra"]
        bar.setStop(0, animated: false)
        bar.layoutIfNeeded()

        bar.beginExternalScrub()
        #expect(bar.scrubExternal(byDeltaX: -40) < 0)
        #expect(bar.level == "none")
        #expect(bar.scrubExternal(byDeltaX: 20) < 0, "easing back still bends the card until the finger reaches Off")
        #expect(bar.scrubExternal(byDeltaX: 20) == 0)
        #expect(bar.scrubExternal(byDeltaX: 320) > 0)
        #expect(bar.level == "ultra")
        #expect(bar.scrubExternal(byDeltaX: -170) == 0)
        #expect(bar.level == "high")
        bar.endExternalScrub(commit: false)
        #expect(bar.level == "none")
    }

    @Test func releaseClassifierSeparatesHoldSlideFromQuickFlick() {
        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: true, didScrubHorizontally: true, stopChanged: true, holdDuration: 0.8
        ) == .cancelAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: true, stopChanged: false, holdDuration: 0.15
        ) == .commitAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: false, stopChanged: true, holdDuration: 0.12
        ) == .commitAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: false, stopChanged: false, holdDuration: QuickThinkingOverlay.holdThreshold
        ) == .commitAndClose)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, didScrubHorizontally: false, stopChanged: false, holdDuration: 0.12
        ) == .pinOpen)

        #expect(QuickThinkingOverlay.classifyRelease(
            cancelled: false, pulledBack: true, didScrubHorizontally: true, stopChanged: true, holdDuration: 0.8
        ) == .cancelAndClose)
    }

    @Test func horizontalHandoffKeepsEarlyTravelAndReachesFullSensitivity() {
        let threshold = QuickThinkingOverlay.horizontalDeadzone
        let offset = QuickThinkingOverlay.scrubOffset(threshold)
        #expect(offset > 0 && offset < threshold)
        #expect(QuickThinkingOverlay.scrubOffset(-threshold) == -offset)
        #expect(QuickThinkingOverlay.scrubOffset(2 * threshold) == 2 * threshold)
    }

    @Test func pinnedDismissContinuesDownFromDragPosition() {
        #expect(QuickThinkingOverlay.dismissTarget(from: 80) > 80)
        #expect(QuickThinkingOverlay.dismissTarget(from: -12) > 0)
    }

    @MainActor @Test func returningToTheComposerCancelsAnActiveScrub() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let composer = UIView(frame: CGRect(x: 0, y: 740, width: 390, height: 64))
        host.addSubview(composer)
        let overlay = QuickThinkingOverlay.present(
            in: host, under: composer, state: Self.makeState(), modelId: "anthropic/opus-5-5",
            pinned: false, floor: { composer.frame.minY - 12 },
            actions: .init(setEffort: { _ in true }, closed: {})
        )
        var commits = 0
        overlay.thinking.addAction(UIAction { _ in commits += 1 }, for: .primaryActionTriggered)
        let pan = TestPan()
        let origin = CGPoint(x: 120, y: 760)

        pan.move(.began, to: CGPoint(x: origin.x, y: origin.y - 12))
        overlay.updateExternalPan(pan, origin: origin)
        pan.move(.changed, to: CGPoint(x: origin.x + 150, y: origin.y - 70))
        overlay.updateExternalPan(pan)
        #expect(overlay.thinking.level == "ultra")
        pan.move(.ended, to: CGPoint(x: origin.x + 150, y: origin.y + 4))
        overlay.updateExternalPan(pan)
        #expect(overlay.thinking.level == "medium")
        #expect(!overlay.isPinned)
        #expect(commits == 0)
    }

    private final class TestPan: UIPanGestureRecognizer {
        private var point: CGPoint = .zero
        private var phase: State = .possible

        override var state: State {
            get { phase }
            set { phase = newValue }
        }

        func move(_ phase: State, to point: CGPoint) {
            self.point = point
            self.phase = phase
        }

        override func location(in view: UIView?) -> CGPoint { point }
        override func translation(in view: UIView?) -> CGPoint { .zero }
        override func velocity(in view: UIView?) -> CGPoint { .zero }
    }

    @MainActor @Test func composerThinkingPullGateRules() {
        let defaults = UserDefaults.standard
        let key = QuickThinkingSwipePref.key
        let savedPreference = defaults.object(forKey: key)
        defer { defaults.set(savedPreference, forKey: key) }
        defaults.removeObject(forKey: key)

        let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 390, height: 64))
        composer.layoutIfNeeded()
        let centerInSelf = CGPoint(x: composer.bounds.midX, y: composer.bounds.midY)
        let centerInText = composer.convert(centerInSelf, to: composer.textView)

        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "disabled when no handler is installed")

        composer.onThinkingPull = { _ in }
        #expect(composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "steep upward pull on message box begins by default")

        var accessibilityActionCalled = false
        composer.onQuickThinkingAction = { accessibilityActionCalled = true }
        defaults.set(false, forKey: key)
        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "turning the preference off blocks the next swipe")
        let action = composer.textView.accessibilityCustomActions?.first { $0.name == "Adjust Thinking Level" }
        if let action {
            #expect(action.actionHandler?(action) == true)
        }
        #expect(accessibilityActionCalled, "VoiceOver can still open the slider")
        defaults.set(true, forKey: key)
        #expect(composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "turning it back on restores the swipe on the same composer")

        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: 400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "downward pull is reserved for keyboard dismiss")

        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 350, y: -120), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "mostly horizontal drag does not begin")

        composer.memoActive = true
        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "blocked while a voice memo is active")
        composer.memoActive = false

        composer.dictating = true
        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: centerInSelf, locationInTextView: centerInText),
                "blocked while dictating")
        composer.dictating = false

        let primaryCenter = CGPoint(x: composer.primaryView.frame.midX, y: composer.primaryView.frame.midY)
        #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: primaryCenter, locationInTextView: composer.convert(primaryCenter, to: composer.textView)),
                "blocked when starting on the primary button")

        composer.micAvailable = true
        composer.layoutIfNeeded()
        if !composer.mic.isHidden {
            let micCenter = CGPoint(x: composer.mic.frame.midX, y: composer.mic.frame.midY)
            #expect(!composer.canBeginThinkingPull(velocity: CGPoint(x: 0, y: -400), locationInSelf: micCenter, locationInTextView: composer.convert(micCenter, to: composer.textView)),
                    "blocked when starting on the mic button")
        }
    }

    @MainActor private static func slider(_ saves: QuickThinkingSaves, effort: String = "medium",
                                            save: @escaping (String) async -> Bool) -> QuickThinkingOverlay {
        let overlay = QuickThinkingOverlay(state: makeState(effort: effort), modelId: "demo", floor: { 700 },
                                           actions: .init(saves: saves, setEffort: save, closed: {}))
        overlay.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        overlay.layoutIfNeeded()
        return overlay
    }

    @MainActor @Test func failedSaveRestoresLastConfirmedStopAndAllowsRetry() async {
        let saves = QuickThinkingSaves()
        var attempts: [String] = []
        let overlay = Self.slider(saves) { level in
            attempts.append(level)
            return attempts.count == 2
        }
        overlay.thinking.accessibilityIncrement()
        await saves.task?.value
        #expect(overlay.thinking.level == "medium")
        overlay.thinking.accessibilityIncrement()
        await saves.task?.value
        #expect(overlay.thinking.level == "high")
        overlay.thinking.accessibilityIncrement()
        await saves.task?.value
        #expect(overlay.thinking.level == "high")
        #expect(attempts == ["high", "high", "ultra"])
    }

    @MainActor @Test func rapidChangesSerializeAndRollbackToTheLastSuccess() async {
        let saves = QuickThinkingSaves()
        var attempts: [String] = []
        let overlay = Self.slider(saves) { level in
            attempts.append(level)
            if level == "high" {
                // While High is in flight the user tries Medium, then Low.
                saves.overlay?.thinking.accessibilityDecrement()
                saves.overlay?.thinking.accessibilityDecrement()
                #expect(saves.overlay?.thinking.level == "low")
                return true
            }
            return false
        }
        overlay.thinking.accessibilityIncrement()
        await saves.task?.value
        #expect(attempts == ["high", "low"])
        #expect(overlay.thinking.level == "high")
    }

    @MainActor @Test func revertingWhileSavingStillWritesTheInitialChoice() async {
        let saves = QuickThinkingSaves()
        var attempts: [String] = []
        let overlay = Self.slider(saves) { level in
            attempts.append(level)
            if level == "high" { saves.overlay?.thinking.accessibilityDecrement() }
            return true
        }
        overlay.thinking.accessibilityIncrement()
        await saves.task?.value
        #expect(attempts == ["high", "medium"])
        #expect(overlay.thinking.level == "medium")
    }

    @MainActor @Test func failureReachesTheReopenedCardEvenAfterTheOriginalCloses() async {
        let saves = QuickThinkingSaves()
        let original = Self.slider(saves) { _ in false }
        original.thinking.accessibilityIncrement()
        original.close()
        // ModelSwitcher paints High before the gateway replies.
        let reopened = Self.slider(saves, effort: "high") { _ in true }
        await saves.task?.value
        #expect(reopened.thinking.level == "medium")
        reopened.thinking.accessibilityIncrement()
        await saves.task?.value
        #expect(reopened.thinking.level == "high")
    }

    @MainActor @Test func failureDuringNextScrubLeavesTheFingerInControl() async {
        let saves = QuickThinkingSaves()
        let overlay = Self.slider(saves) { _ in false }
        overlay.thinking.accessibilityIncrement()
        overlay.thinking.beginExternalScrub()
        overlay.thinking.scrubExternal(byDeltaX: 300)
        await saves.task?.value
        #expect(overlay.thinking.level == "ultra")
        overlay.thinking.endExternalScrub(commit: false)
        #expect(overlay.thinking.level == "medium")
    }

    @MainActor @Test func overlayHandlesNoThinkingModelAndOfflineState() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let composer = UIView(frame: CGRect(x: 0, y: 740, width: 390, height: 64))
        host.addSubview(composer)

        let noThinking = QuickThinkingOverlay.present(
            in: host,
            under: composer,
            state: Self.makeState(efforts: [], effort: "none", offline: false),
            modelId: "anthropic/opus-5-5",
            pinned: true,
            floor: { composer.frame.minY - 12 },
            actions: .init(setEffort: { _ in true }, closed: {})
        )
        noThinking.layoutIfNeeded()
        #expect(noThinking.thinking.stops.isEmpty)
        #expect(noThinking.isPinned)
        noThinking.removeFromSuperview()

        let offline = QuickThinkingOverlay.present(
            in: host,
            under: composer,
            state: Self.makeState(offline: true),
            modelId: "anthropic/opus-5-5",
            pinned: true,
            floor: { composer.frame.minY - 12 },
            actions: .init(setEffort: { _ in true }, closed: {})
        )
        offline.layoutIfNeeded()
        #expect(!offline.thinking.isEnabled)
        offline.thinking.accessibilityIncrement()
        #expect(offline.thinking.level == "medium")
        offline.removeFromSuperview()
    }
}
