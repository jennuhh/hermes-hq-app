import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct LaunchResponsivenessTests {
    private final class State {
        var input = LaunchReadinessInput(target: .chat(hasCachedMessages: false, listDone: false,
            chatSettled: false, chatFinished: false, chatGone: false), offline: false, signedOut: false)
        var results: [LaunchReadinessGate.Outcome] = []
    }

    @Test(arguments: [0.1, 1.9, 2.8, 3.49])
    func cacheNeverExtendsOriginalDeadline(at arrival: TimeInterval) async {
        let clock = ReadFlightTests.FakeClock(), state = State()
        let gate = LaunchReadinessGate(clock: clock, input: { state.input }, finish: { state.results.append($0) })
        gate.start()
        await clock.advance(arrival)
        state.input.target = .chat(hasCachedMessages: true, listDone: false, chatSettled: false, chatFinished: false, chatGone: false)
        gate.start()
        gate.check()
        if arrival < 2 {
            #expect(state.results.isEmpty)
            await clock.advance(2.001 - arrival)
        }
        #expect(state.results == [.ready])
        await clock.advance(5)
        #expect(state.results == [.ready])
    }

    @Test func accountEndsAtDeadlineBeforeObserverRuns() async {
        let clock = ReadFlightTests.FakeClock(), state = State()
        let gate = LaunchReadinessGate(clock: clock, input: { state.input }, finish: { state.results.append($0) })
        gate.start()
        state.input.signedOut = true
        await clock.advance(3.5)
        gate.check()
        #expect(state.results == [.abort])
    }

    @Test func lateDeletionRequiresAnOwnedScreenAndAuthoritativeEvidence() {
        func result(_ owned: Bool, _ gone: Bool, _ listed: Bool?) -> Bool {
            LaunchCoordinator.shouldRetireRestoredChat(owned: owned, gone: gone, listed: listed)
        }
        #expect(!result(true, false, nil)) // cache, offline or failed list
        #expect(!result(true, false, true))
        #expect(result(true, true, true)) // definitive open after a stale roster
        #expect(result(true, false, false))
        #expect(!result(false, true, false)) // replaced root or chat
    }

    @Test func shellRequiresMatchingLiveAccount() {
        #expect(LaunchIdentity.matches("a", saved: "a", activated: "a", live: true))
        #expect(!LaunchIdentity.matches("a", saved: "b", activated: "a", live: true))
        #expect(!LaunchIdentity.matches("a", saved: nil, activated: "a", live: true))
        #expect(!LaunchIdentity.matches("a", saved: "a", activated: "b", live: true))
        #expect(!LaunchIdentity.matches("a", saved: "a", activated: "a", live: false))
    }

    @Test func authorizedShellNeedsNeitherFreshListNorHistory() {
        let state = State()
        state.input.shellAvailable = true
        for target: LaunchReadinessInput.Target in [state.input.target, .list(listDone: false),
            .chat(hasCachedMessages: true, listDone: false, chatSettled: true, chatFinished: true, chatGone: false),
            .chat(hasCachedMessages: false, listDone: true, chatSettled: false, chatFinished: false, chatGone: false)] {
            state.input.target = target
            #expect(LaunchReadinessGate.immediateOutcome(for: state.input) == .ready)
        }
        state.input.signedOut = true
        #expect(LaunchReadinessGate.immediateOutcome(for: state.input) == .abort)
    }

    @Test func fastKeychainRetryDoesNotWaitForLabel() async {
        let clock = ReadFlightTests.FakeClock()
        let state = State()
        let value = await KeychainRetry.read(clock: clock, current: { true }, connecting: { state.results.append(.ready) }) {
            await clock.advance(0.02)
            return "signed in"
        }
        #expect(value == "signed in")
        #expect(clock.now() == 0.02)
        await clock.advance(1)
        #expect(state.results.isEmpty)
    }

    @Test func keychainFailureCannotCrossAccountSwitch() async {
        let clock = ReadFlightTests.FakeClock()
        let state = State()
        let value = await KeychainRetry.read(clock: clock, current: { !state.input.signedOut },
                                            connecting: { state.results.append(.ready) }) {
            state.input.signedOut = true
            await clock.advance(1)
            return "failure"
        }
        #expect(value == nil)
        #expect(state.results.isEmpty)
    }
}
