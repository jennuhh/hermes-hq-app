// [offline] Polls that run only because something is on screen wait longer while the phone saves power, and never run
// faster than every 5 s (docs/spec/3x-offline.md §6.9): a port of the web app's `src/power-state.ts` (`SAVER_FACTOR`,
// `saverInterval`, `powerInterval`) and `src/visible-poll.ts` (`PHONE_POLL_FLOOR_MS`). A poll that follows an action
// the user just started is exempt: it keeps its own timing.

import Foundation
import UIKit   // [diagnostics] only for the became-active notification's name

/// Low Power Mode or a hot phone (thermal state serious or critical).
@MainActor final class PowerState {
    static let shared = PowerState(observing: true)
    static let changed = Notification.Name("hqn.power.changed")

    /// Tests and the DEBUG launch argument `-HQDebugPowerSaving YES|NO` set this; nil reads the phone.
    var override: Bool? { didSet { if oldValue != override { publish() } } }
    /// Tests may override thermal state independently to exercise `.fair` early-throttle paths.
    var thermalOverride: ProcessInfo.ThermalState? { didSet { if oldValue != thermalOverride { publish() } } }
    private(set) var saving = false
    /// Serious or critical heat can suspend work indicators even when Low Power Mode already limits them.
    private(set) var isHot = false
    /// Cached thermal state (updated on `thermalStateDidChangeNotification`) to avoid per-delta syscalls.
    private var cachedThermal: ProcessInfo.ThermalState = .nominal

    /// Low Power Mode, or a device that is warming up.
    /// On iOS, `.fair` already steps down frame rates and streaming cadence before `.serious` throttling.
    /// On Mac Catalyst, plugged-in Macs routinely report `.fair` during ordinary desktop use, so only Low Power Mode
    /// or `.serious`/`.critical` thermal pressure throttles interactive frame rates and streaming unless `thermalOverride`
    /// is explicitly set.
    var isWarmOrSaving: Bool {
        if let thermalOverride { return saving || Self.warmOrSaving(lowPower: false, thermal: thermalOverride) }
        if let override { return override }
        guard !observers.isEmpty else { return false }
        #if targetEnvironment(macCatalyst)
        return saving
        #else
        return saving || cachedThermal == .fair
        #endif
    }
    private var observers: [NSObjectProtocol] = []
    private var listeners: [UUID: @MainActor () -> Void] = [:]

    @discardableResult
    func addListener(_ block: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = block
        return id
    }

    func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    /// `shared` follows the phone. Any other instance is a test's own: it changes only through `override`, so a test
    /// never slows a poll some other test is timing.
    init(observing: Bool = false) {
        guard observing else { return }
        cachedThermal = ProcessInfo.processInfo.thermalState
        isHot = Self.saving(lowPower: false, thermal: cachedThermal)
        saving = Self.read()
        // Both are posted off the main thread: hop before touching anything. [diagnostics] §11.1: and on becoming
        // active, as the web shell does: iOS does not always post the power notification to an app that was suspended
        // when Low Power Mode changed (it turns itself off at 80 % charge). A re-read that changed nothing is dropped.
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification,
                     UIApplication.didBecomeActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                Task { @MainActor in PowerState.shared.publish() }
            })
        }
    }

    nonisolated static func read() -> Bool {
        let info = ProcessInfo.processInfo
        return saving(lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState)
    }

    /// [diagnostics] The rule itself: Low Power Mode, or a phone that is hot (serious or critical).
    nonisolated static func saving(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        lowPower || thermal == .serious || thermal == .critical
    }

    /// Low Power Mode, or any elevated thermal state (`.fair`, `.serious`, `.critical`).
    nonisolated static func warmOrSaving(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        saving(lowPower: lowPower, thermal: thermal) || thermal == .fair
    }

    /// [diagnostics] What the `power` log event carries: both readings, in the web shell's words.
    nonisolated struct PowerDetail: Sendable, Equatable {
        var lowPower: Bool
        var thermal: String   // nominal | fair | serious | critical
    }

    nonisolated static func detail() -> PowerDetail {
        let info = ProcessInfo.processInfo
        return PowerDetail(lowPower: info.isLowPowerModeEnabled, thermal: thermalWord(info.thermalState))
    }

    nonisolated static func thermalWord(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "nominal"
        }
    }

    /// [settings] DEBUG runs flip the state while the app is up (`notifyutil -p hqn.power.toggle`, OfflineDebug).
    func toggleOverride() { override = !saving }

    private func publish() {
        if !observers.isEmpty { cachedThermal = ProcessInfo.processInfo.thermalState }
        let now = override ?? (observers.isEmpty ? false : Self.read())
        let hot = Self.saving(lowPower: false, thermal: thermalOverride ?? cachedThermal)
        guard now != saving || hot != isHot else { return }
        isHot = hot
        if now != saving {
            saving = now
            for block in listeners.values { block() }
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

nonisolated enum PowerPolls {
    /// How much longer an optional poll waits while saving power.
    static let saverFactor = 3
    /// No visible poll runs faster than this on the phone.
    static let floor: Duration = .seconds(5)

    /// `max(floor, base)`, three times that while saving power, never past `cap`.
    static func period(_ base: Duration, floor: Duration = PowerPolls.floor, cap: Duration? = nil, saving: Bool) -> Duration {
        let floored = max(floor, base)
        guard saving else { return floored }
        let stretched = floored * saverFactor
        return cap.map { max(floored, min($0, stretched)) } ?? stretched
    }

    /// Coalescing tolerance for a timer/sleep wait of `seconds` (0 for sub-second test/animation waits; 20% capped at
    /// 10 s for real waits so macOS can coalesce wakeups and engage App Nap).
    static func tolerance(for seconds: TimeInterval) -> TimeInterval {
        guard seconds >= 1 else { return 0 }
        return min(10, seconds * 0.2)
    }

    static func tolerance(for duration: Duration) -> Duration {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let t = tolerance(for: seconds)
        return t > 0 ? .seconds(t) : .zero
    }

    /// The pure schedule behind `loop`: when the next run is due, and whether a power change makes it due now.
    struct Schedule: Sendable, Equatable {
        var base: Duration
        var floor: Duration
        var cap: Duration?
        /// Seconds on a steady clock.
        var lastRun: TimeInterval

        func period(saving: Bool) -> Duration { PowerPolls.period(base, floor: floor, cap: cap, saving: saving) }

        /// Seconds until the next run; 0 when the schedule left it overdue (leaving saver on a slow schedule).
        func wait(now: TimeInterval, saving: Bool) -> TimeInterval {
            let period = period(saving: saving)
            let seconds = Double(period.components.seconds) + Double(period.components.attoseconds) / 1e18
            return max(0, lastRun + seconds - now)
        }
    }

    /// Runs `work` every period while the returned task lives: sleeps one period, runs, repeats. A power or visibility
    /// change re-arms it with the new period; while occluded/hidden/away on Mac it suspends with zero wakeups.
    @MainActor static func loop(every base: Duration, floor: Duration = PowerPolls.floor, cap: Duration? = nil,
                                power: PowerState = .shared, visibility: AppVisibility? = nil,
                                _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let vis = visibility ?? (power === PowerState.shared ? AppVisibility.shared : nil)
        return Task { @MainActor in
            var schedule = Schedule(base: base, floor: floor, cap: cap, lastRun: ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled {
                if let vis, vis.isOccludedOrAway {
                    await Self.waitUntilVisible(vis)
                    if Task.isCancelled { return }
                }
                let effectiveSaving = power.saving || (vis?.isUnfocusedVisible ?? false)
                let wait = schedule.wait(now: ProcessInfo.processInfo.systemUptime, saving: effectiveSaving)
                if wait > 0 {
                    let changed = await Self.sleep(seconds: wait, power: power, visibility: vis)
                    if Task.isCancelled { return }
                    if changed { continue }
                }
                if let vis, vis.isOccludedOrAway { continue }
                schedule.lastRun = ProcessInfo.processInfo.systemUptime
                await work()
            }
        }
    }

    /// One period of a poll that exists because something is on screen, for loops that keep their own shape: sleeps
    /// `period(base)`, stretching while saving power or unfocused on Mac, and suspending completely while occluded,
    /// hidden, or away. Returns early when the task is cancelled.
    @MainActor static func wait(_ base: Duration, floor: Duration = PowerPolls.floor, cap: Duration? = nil,
                                power: PowerState = .shared, visibility: AppVisibility? = nil) async {
        let vis = visibility ?? (power === PowerState.shared ? AppVisibility.shared : nil)
        let schedule = Schedule(base: base, floor: floor, cap: cap, lastRun: ProcessInfo.processInfo.systemUptime)
        while !Task.isCancelled {
            if let vis, vis.isOccludedOrAway {
                await Self.waitUntilVisible(vis)
                if Task.isCancelled { return }
            }
            let effectiveSaving = power.saving || (vis?.isUnfocusedVisible ?? false)
            let wait = schedule.wait(now: ProcessInfo.processInfo.systemUptime, saving: effectiveSaving)
            if wait <= 0 { return }
            if await !Self.sleep(seconds: wait, power: power, visibility: vis) {
                if let vis, vis.isOccludedOrAway { continue }
                return
            }
        }
    }

    /// Suspends with zero timer wakeups until `visibility.isVisible` becomes true or the task is cancelled.
    @MainActor static func waitUntilVisible(_ visibility: AppVisibility = .shared) async {
        guard visibility.isOccludedOrAway, !Task.isCancelled else { return }
        let woke = PowerWake()
        let token = visibility.addListener {
            if visibility.isVisible { woke.fire() }
        }
        defer { visibility.removeListener(token) }
        if visibility.isVisible { return }
        _ = await withTaskCancellationHandler {
            await woke.wait()
        } onCancel: {
            Task { @MainActor in woke.finish() }
        }
    }

    /// Sleeps `seconds` (with coalescing tolerance); returns true when a power or visibility change cut it short.
    @MainActor private static func sleep(seconds: TimeInterval, power: PowerState, visibility: AppVisibility?) async -> Bool {
        let woke = PowerWake()
        let powerToken = power.addListener { woke.fire() }
        let visToken = visibility?.addListener { woke.fire() }
        defer {
            power.removeListener(powerToken)
            if let visToken { visibility?.removeListener(visToken) }
        }
        let tol = tolerance(for: seconds)
        let sleeper = Task { @MainActor in
            if tol > 0 {
                try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(tol))
            } else {
                try? await Task.sleep(for: .seconds(seconds))
            }
            woke.finish()
        }
        defer { sleeper.cancel() }
        return await withTaskCancellationHandler {
            await woke.wait()
        } onCancel: {
            Task { @MainActor in woke.finish() }
        }
    }
}

/// One wake-up: a power change (`fire`) or the end of the sleep (`finish`), whichever comes first.
@MainActor private final class PowerWake {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var result: Bool?

    func wait() async -> Bool {
        if let result { return result }
        return await withCheckedContinuation { continuation = $0 }
    }
    func fire() { settle(true) }
    func finish() { settle(false) }
    private func settle(_ value: Bool) {
        guard result == nil else { return }
        result = value
        continuation?.resume(returning: value)
        continuation = nil
    }
}
