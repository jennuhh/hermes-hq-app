import Foundation

nonisolated struct LaunchReadinessInput: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        /// Cold launch is reopening a remembered chat.
        case chat(hasCachedMessages: Bool, listDone: Bool, chatSettled: Bool, chatFinished: Bool, chatGone: Bool)
        /// Cold launch is opening a list tab (Bots or Sessions) that already has cached rows.
        case list(listDone: Bool)
    }

    var target: Target
    /// True when the gateway link has reported itself offline (excluding a background `.paused` pause).
    var offline: Bool
    /// True when the gateway ended the saved session (`.signedOut`).
    var signedOut: Bool
    /// Only after storage, saved session and live account identity have been checked.
    var shellAvailable = false
}

@MainActor final class LaunchReadinessGate {
    nonisolated enum Outcome: Equatable, Sendable {
        /// Ready to lift the launch cover and show the app.
        case ready
        /// Session ended; stop waiting without showing the app.
        case abort
    }

    nonisolated struct Timing: Equatable, Sendable {
        /// Maximum wait for a remembered chat that already has cached messages on disk.
        var cachedChat: TimeInterval = 2.0
        /// Maximum wait for a remembered chat with no cached messages yet (avoids flashing a loading skeleton).
        var uncachedChat: TimeInterval = 3.5
        /// Maximum wait for a cold launch onto Bots or Sessions with cached rows.
        var cachedList: TimeInterval = 1.2

        static let standard = Timing()
    }

    private let timing: Timing
    private let clock: any FlightClock
    private let input: @MainActor () -> LaunchReadinessInput
    private let finish: @MainActor (Outcome) -> Void

    private var deadlineTimer: (any FlightTimer)?
    private var startedAt: TimeInterval?
    private var deadline: TimeInterval?
    private(set) var finished = false

    init(timing: Timing = .standard,
         clock: (any FlightClock)? = nil,
         input: @escaping @MainActor () -> LaunchReadinessInput,
         finish: @escaping @MainActor (Outcome) -> Void) {
        self.timing = timing
        self.clock = clock ?? LiveFlightClock.shared
        self.input = input
        self.finish = finish
    }

    /// Begins watching for fresh launch readiness; may finish synchronously if already satisfied or offline.
    func start() {
        guard !finished, startedAt == nil else { return }
        startedAt = clock.now()
        check()
    }

    /// Re-evaluates readiness after a store, connection, or prepared chat state change.
    func check() {
        guard !finished else { return }
        let current = input()
        if let outcome = Self.immediateOutcome(for: current) {
            complete(outcome)
            return
        }
        guard let startedAt else { return }
        let next = min(deadline ?? .infinity, startedAt + budget(for: current.target))
        let remaining = next - clock.now()
        guard remaining > 0 else { return complete(.ready) }
        guard next != deadline else { return }
        deadlineTimer?.cancel()
        deadline = next
        deadlineTimer = clock.schedule(after: remaining) { [weak self] in
            guard let self, !self.finished, self.deadline == next else { return }
            self.complete(self.input().signedOut ? .abort : .ready)
        }
    }

    /// Stops waiting without invoking `finish`.
    func cancel() {
        guard !finished else { return }
        finished = true
        deadlineTimer?.cancel()
        deadlineTimer = nil
    }

    private func budget(for target: LaunchReadinessInput.Target) -> TimeInterval {
        switch target {
        case .chat(let hasCached, _, _, _, _):
            return hasCached ? timing.cachedChat : timing.uncachedChat
        case .list:
            return timing.cachedList
        }
    }

    private func complete(_ outcome: Outcome) {
        guard !finished else { return }
        finished = true
        deadlineTimer?.cancel()
        deadlineTimer = nil
        finish(outcome)
    }

    /// A quick relaunch can present a populated account-scoped list while it refreshes.
    /// Remembered chats still need deletion and identity checks before presentation.
    nonisolated static func isRecentList(_ updated: Date?, now: Date = Date()) -> Bool {
        guard let updated else { return false }
        return (0...30).contains(now.timeIntervalSince(updated))
    }

    /// Pure decision rule for whether the gate can settle right now without waiting for its deadline.
    nonisolated static func immediateOutcome(for input: LaunchReadinessInput) -> Outcome? {
        if input.signedOut { return .abort }
        if input.shellAvailable || input.offline { return .ready }
        switch input.target {
        case .chat(let hasCachedMessages, let listDone, let chatSettled, let chatFinished, let chatGone):
            if chatGone { return .ready }
            if chatSettled && listDone { return .ready }
            if chatFinished && !chatSettled && hasCachedMessages { return .ready }
            return nil
        case .list(let listDone):
            return listDone ? .ready : nil
        }
    }
}