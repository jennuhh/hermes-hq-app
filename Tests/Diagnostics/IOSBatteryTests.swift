import Foundation
import Synchronization
import Testing
import UIKit
@testable import HermesHQNative

/// Unit tests covering the iOS battery, thermal, and heat optimizations:
/// `PowerState.isWarmOrSaving`, adaptive chat streaming layout throttling, `HQMotion` ProMotion frame-rate caps,
/// `ParakeetLiveWords` RMS silence gating, `KeepAwake` screen owner coexistence, `PinPictures.edgeColor` 1x1 sampling
/// and caching, `LogUploader.isEnabled` cache synchronization, `LiveActivityCenter` step-only update coalescing,
/// `TabIcons.jobsRunning` compact frame count, and `WorkingLedgerWatch` poke debouncing.
@Suite(.serialized) struct IOSBatteryTests {
    @Test @MainActor func powerStateWarmOrSavingTriggersAtFairThermalState() {
        #expect(!PowerState.warmOrSaving(lowPower: false, thermal: .nominal))
        #expect(!PowerState.saving(lowPower: false, thermal: .fair))
        #expect(PowerState.warmOrSaving(lowPower: false, thermal: .fair))
        #expect(PowerState.warmOrSaving(lowPower: false, thermal: .serious))
        #expect(PowerState.warmOrSaving(lowPower: true, thermal: .nominal))

        let power = PowerState(observing: false)
        #expect(!power.saving)
        #expect(!power.isWarmOrSaving)
        power.thermalOverride = .fair
        #expect(!power.saving)
        #expect(power.isWarmOrSaving)
        power.thermalOverride = nil
        power.override = true
        #expect(power.saving)
        #expect(power.isWarmOrSaving)
    }

    @Test func chatStreamingApplyIntervalAdaptsToCostAndThermalState() {
        #expect(ChatViewController.streamApplyInterval(cost: 500, warmOrSaving: false) == 0.05)
        #expect(ChatViewController.streamApplyInterval(cost: 2_500, warmOrSaving: false) == 0.09)
        #expect(ChatViewController.streamApplyInterval(cost: 8_000, warmOrSaving: false) == 0.15)
        #expect(ChatViewController.streamApplyInterval(cost: 500, warmOrSaving: true) == 0.14)
        #expect(ChatViewController.streamApplyInterval(cost: 8_000, warmOrSaving: true) == 0.20)
    }

    @Test @MainActor func motionFrameRateCapsStayBelowProMotion120Hz() {
        #expect(HQMotion.pulseFrameRate.maximum <= 30)
        #expect(HQMotion.smoothFrameRate.maximum <= 60)

        let priorOverride = PowerState.shared.override
        let priorThermal = PowerState.shared.thermalOverride
        defer {
            PowerState.shared.override = priorOverride
            PowerState.shared.thermalOverride = priorThermal
        }

        PowerState.shared.override = false
        PowerState.shared.thermalOverride = .fair
        #expect(HQMotion.interactiveFrameRate.maximum == 60)
    }

    @Test func parakeetLiveWordsSkipsSilentPeeksButStillTranscribesOnFinish() async {
        final class CountingHearing: ParakeetHearing, @unchecked Sendable {
            let calls = Mutex<[Int]>([])
            func words(_ samples: [Float]) async -> String? {
                calls.withLock { $0.append(samples.count) }
                return "hello"
            }
        }

        let hearing = CountingHearing()
        let live = ParakeetLiveWords(hearing: hearing, onText: { _ in })

        // Feed 2 seconds of pure silence: past least (0.8 s) and step (0.5 s), yet 0 intermediate .peek passes should fire.
        let silentChunk = [Int16](repeating: 0, count: ParakeetCut.rate / 2)
        for _ in 0..<4 {
            silentChunk.withUnsafeBufferPointer { live.feed($0) }
        }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(hearing.calls.withLock { $0.count } == 0, "pure silence should skip intermediate Core ML peeks")

        // Feed 0.6 seconds of speech (RMS ~0.244 >> 0.004): triggers a .peek pass.
        let speechChunk = [Int16](repeating: 8_000, count: ParakeetCut.rate * 6 / 10)
        speechChunk.withUnsafeBufferPointer { live.feed($0) }
        for _ in 0..<40 where hearing.calls.withLock({ $0.isEmpty }) {
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(hearing.calls.withLock { $0.count } >= 1, "audible speech should resume intermediate peeks")

        // Finalizing always runs the final .last pass and returns the transcript.
        let finalText = await live.finish()
        #expect(finalText == "hello")
    }

    @Test @MainActor func keepAwakeScreenOwnerCoexistsWithVoiceWithoutStickingIdleTimer() {
        let prevApply = KeepAwake.apply
        let prevRead = KeepAwake.read
        var idleDisabled = false
        KeepAwake.reset()
        KeepAwake.apply = { idleDisabled = $0 }
        KeepAwake.read = { idleDisabled }
        defer {
            KeepAwake.reset()
            KeepAwake.apply = prevApply
            KeepAwake.read = prevRead
        }

        KeepAwake.hold(.screen)
        #expect(idleDisabled)
        KeepAwake.hold(.conversation)
        #expect(idleDisabled)
        KeepAwake.release(.screen)
        #expect(idleDisabled, "releasing screen viewer must not clear an active voice hold")
        KeepAwake.release(.conversation)
        #expect(!idleDisabled, "releasing the last hold restores idle timer cleanly")
    }

    @Test @MainActor func pinPicturesEdgeColorSamplesTopLeftPixelAndCachesResult() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { ctx in
            UIColor(red: 0.95, green: 0.1, blue: 0.15, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        let first = try #require(PinPictures.edgeColor(image))
        let second = try #require(PinPictures.edgeColor(image))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        first.getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(r > 0.85 && g < 0.25 && b < 0.25)
        #expect(first === second, "repeated edgeColor queries for the same UIImage should hit the cache")
    }

    @Test func logUploaderIsEnabledCacheSyncsWithUserDefaultsAndSetEnabled() {
        let hadPrior = UserDefaults.standard.object(forKey: LogUploader.enabledKey)
        defer {
            if let hadPrior {
                UserDefaults.standard.set(hadPrior, forKey: LogUploader.enabledKey)
            } else {
                UserDefaults.standard.removeObject(forKey: LogUploader.enabledKey)
            }
            LogUploader.reloadEnabledFromDefaults()
        }

        LogUploader.shared.setEnabled(false)
        #expect(!LogUploader.isEnabled)
        LogUploader.shared.setEnabled(true)
        #expect(LogUploader.isEnabled)

        UserDefaults.standard.set(false, forKey: LogUploader.enabledKey)
        LogUploader.reloadEnabledFromDefaults()
        #expect(!LogUploader.isEnabled)
    }

    @Test @MainActor func liveActivityCenterThrottlesStepOnlyUpdatesAndFlushesOnEnd() {
        @MainActor final class RecordingDriver: LiveActivityDriver {
            var isOffered = true
            var isAllowed = true
            var onPushToken: (@MainActor (LiveActivitySubject, String, String) -> Void)?
            var updates: [String] = []
            var ends: [String] = []

            func start(_ start: LiveActivityStart) -> Bool { true }
            func update(_ subject: LiveActivitySubject, _ content: LiveActivityContent) {
                updates.append("\(subject.id):\(content.step ?? "-")")
            }
            func end(_ subject: LiveActivitySubject, _ content: LiveActivityContent?, _ dismissal: LiveActivityDismissal) {
                ends.append("\(subject.id):\(content?.phase.rawValue ?? "none")")
            }
            func startGroup(_ content: LiveGroupedContent) -> Bool { true }
            func updateGroup(_ content: LiveGroupedContent) {}
            func endGroup(_ content: LiveGroupedContent?, _ dismissal: LiveActivityDismissal) {}
            func endLeftovers() {}
            func clearFinished() {}
        }

        let driver = RecordingDriver()
        let center = LiveActivityCenter(driver: driver, enabled: true, grouped: false, stepUpdateInterval: 3.0)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        center.now = { clock }
        center.appActive = { false }

        func makeBot(working: Bool, step: String?) -> Bot {
            var b = Bot(id: "otto", name: "Otto", role: nil, preview: nil, lastActive: nil, isWorking: working,
                        unread: false, pinned: false, pinOrder: nil, sectionName: nil, hidden: false,
                        canonicalSessionId: "s-otto", head: nil)
            b.step = step
            return b
        }

        center.botsChanged([makeBot(working: true, step: "reading config")])
        clock = clock.addingTimeInterval(2)
        center.appLeaving()
        #expect(driver.updates.isEmpty)

        // Three rapid step changes within 1 second should all be deferred behind the 3 s throttle.
        clock = clock.addingTimeInterval(0.3)
        center.botsChanged([makeBot(working: true, step: "step 1")])
        clock = clock.addingTimeInterval(0.3)
        center.botsChanged([makeBot(working: true, step: "step 2")])
        clock = clock.addingTimeInterval(0.3)
        center.botsChanged([makeBot(working: true, step: "step 3")])
        #expect(driver.updates.isEmpty, "rapid step-only updates within the 3 s window should coalesce")

        // Past the 3 s window, the next step update passes straight through.
        clock = clock.addingTimeInterval(3.0)
        center.botsChanged([makeBot(working: true, step: "step 4")])
        #expect(driver.updates == ["otto:step 4"])

        // Ending the turn flushes immediately regardless of throttle cooldown.
        clock = clock.addingTimeInterval(0.2)
        center.botsChanged([makeBot(working: false, step: nil)])
        #expect(driver.ends == ["otto:done"])
    }

    @Test @MainActor func tabIconsJobsRunningUsesCompactFrameCountOnIOS() {
        let image = TabIcons.jobsRunning(pointSize: 22)
        let frameCount = image.images?.count ?? 1
        #expect(frameCount <= 24, "jobs running spinner should use <= 24 frames instead of 120")
    }
}
