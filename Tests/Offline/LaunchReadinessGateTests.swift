import Foundation
import Testing
@testable import HermesHQNative

/// Cold-launch fresh-content readiness gate (`HermesKit/Offline/LaunchReadinessGate.swift`): verifies that a returning
/// launch with cached content catches up its opening chat or list behind the launch cover before revealing, releases
/// immediately when fresh or offline, aborts on sign-out, and never exceeds its tight ceiling.
@MainActor @Suite struct LaunchReadinessGateTests {
    typealias Clock = ReadFlightTests.FakeClock

    final class Probe {
        var input: LaunchReadinessInput
        var outcomes: [LaunchReadinessGate.Outcome] = []

        init(_ input: LaunchReadinessInput) {
            self.input = input
        }
    }

    private func make(_ probe: Probe, clock: Clock, timing: LaunchReadinessGate.Timing = .standard) -> LaunchReadinessGate {
        LaunchReadinessGate(timing: timing, clock: clock, input: { probe.input }, finish: { probe.outcomes.append($0) })
    }

    @Test func settledChatAndFreshListReleasesImmediatelyOnStart() {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: true, listDone: true, chatSettled: true, chatFinished: true, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        #expect(probe.outcomes == [.ready])
        #expect(gate.finished)
    }

    @Test func cachedChatWaitsUntilBothChatAndListSettle() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: false, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        await clock.advance(0.1)
        #expect(probe.outcomes.isEmpty)

        // Chat finishes first while roster/sessions list is still in flight.
        probe.input.target = .chat(hasCachedMessages: true, listDone: false, chatSettled: true, chatFinished: true, chatGone: false)
        gate.check()
        #expect(probe.outcomes.isEmpty)

        // List answers shortly after -> releases immediately.
        probe.input.target = .chat(hasCachedMessages: true, listDone: true, chatSettled: true, chatFinished: true, chatGone: false)
        gate.check()
        #expect(probe.outcomes == [.ready])
        _ = gate
    }

    @Test func cachedChatCapsWaitAtCachedChatCeiling() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: false, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        await clock.advance(1.9)
        #expect(probe.outcomes.isEmpty)
        await clock.advance(0.15)
        #expect(probe.outcomes == [.ready])
        _ = gate
    }

    @Test func uncachedChatWaitsUpToUncachedCeilingToAvoidSkeletonFlash() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: false, listDone: true, chatSettled: false, chatFinished: false, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        await clock.advance(2.1)
        #expect(probe.outcomes.isEmpty, "uncached chat keeps waiting past the 2 s cached budget so fresh rows land before reveal")
        await clock.advance(1.45)
        #expect(probe.outcomes == [.ready])
        _ = gate
    }

    @Test func uncachedChatTightensBudgetOnceCachedMessagesArrive() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: false, listDone: false, chatSettled: false, chatFinished: false, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        await clock.advance(0.1)
        probe.input.target = .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: false, chatGone: false)
        gate.check()
        await clock.advance(2.05)
        #expect(probe.outcomes == [.ready], "budget tightened from 3.5 s to 2.0 s once cached messages became available")
        _ = gate
    }

    @Test func tighteningNeverExtendsTheOriginalDeadline() async {
        for ms in stride(from: 0, through: 3499, by: 17) {
            let clock = Clock()
            let arrival = Double(ms) / 1000
            let probe = Probe(.init(target: .chat(hasCachedMessages: false, listDone: false,
                chatSettled: false, chatFinished: false, chatGone: false), offline: false, signedOut: false))
            let gate = make(probe, clock: clock)
            gate.start()
            await clock.advance(arrival)
            gate.start()
            probe.input.target = .chat(hasCachedMessages: true, listDone: false,
                                       chatSettled: false, chatFinished: false, chatGone: false)
            for _ in 0..<10 { gate.check() }
            if arrival < 2 {
                #expect(probe.outcomes.isEmpty)
                await clock.advance(2.0001 - arrival)
            }
            #expect(probe.outcomes == [.ready])
            await clock.advance(6)
            #expect(probe.outcomes.count == 1)
        }
    }

    @Test func recentListRequiresAValidClockAndCache() {
        let now = Date(timeIntervalSince1970: 100)
        #expect(LaunchReadinessGate.isRecentList(now.addingTimeInterval(-30), now: now))
        #expect(!LaunchReadinessGate.isRecentList(now.addingTimeInterval(-31), now: now))
        #expect(!LaunchReadinessGate.isRecentList(now.addingTimeInterval(1), now: now))
        #expect(!LaunchReadinessGate.isRecentList(nil, now: now))
    }

    @Test func offlineReleasesImmediatelyWithCachedContent() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: false, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        await clock.advance(0.05)
        probe.input.offline = true
        gate.check()
        #expect(probe.outcomes == [.ready])
        _ = gate
    }

    @Test func failedOpenWithCachedMessagesReleasesImmediately() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: false, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        await clock.advance(0.1)
        probe.input.target = .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: true, chatGone: false)
        gate.check()
        #expect(probe.outcomes == [.ready])
        _ = gate
    }

    @Test func failedOpenWithoutCachedMessagesWaitsUntilSettledOrCeiling() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: false, listDone: false, chatSettled: false, chatFinished: true, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        #expect(probe.outcomes.isEmpty)
        await clock.advance(3.55)
        #expect(probe.outcomes == [.ready])
        _ = gate
    }

    @Test func deletedOrGoneChatReleasesImmediately() {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: true, listDone: true, chatSettled: false, chatFinished: false, chatGone: true),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        #expect(probe.outcomes == [.ready])
    }

    @Test func signedOutAbortsWithoutReleasingApp() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(
            target: .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: false, chatGone: false),
            offline: false,
            signedOut: false
        ))
        let gate = make(probe, clock: clock)
        gate.start()
        probe.input.signedOut = true
        gate.check()
        #expect(probe.outcomes == [.abort])
        await clock.advance(5.0)
        #expect(probe.outcomes == [.abort], "deadline never fires after abort")
        _ = gate
    }

    @Test func cachedListReleasesOnFreshOrCapsAtListCeiling() async {
        let clock1 = Clock()
        let probe1 = Probe(LaunchReadinessInput(target: .list(listDone: false), offline: false, signedOut: false))
        let gate1 = make(probe1, clock: clock1)
        gate1.start()
        await clock1.advance(0.15)
        probe1.input.target = .list(listDone: true)
        gate1.check()
        #expect(probe1.outcomes == [.ready])
        _ = gate1

        let clock2 = Clock()
        let probe2 = Probe(LaunchReadinessInput(target: .list(listDone: false), offline: false, signedOut: false))
        let gate2 = make(probe2, clock: clock2)
        gate2.start()
        await clock2.advance(1.1)
        #expect(probe2.outcomes.isEmpty)
        await clock2.advance(0.15)
        #expect(probe2.outcomes == [.ready])
        _ = gate2
    }

    @Test func cancelSuppressesDeadlineAndFurtherChecks() async {
        let clock = Clock()
        let probe = Probe(LaunchReadinessInput(target: .list(listDone: false), offline: false, signedOut: false))
        let gate = make(probe, clock: clock)
        gate.start()
        gate.cancel()
        probe.input.target = .list(listDone: true)
        gate.check()
        await clock.advance(5.0)
        #expect(probe.outcomes.isEmpty)
        _ = gate
    }
}
