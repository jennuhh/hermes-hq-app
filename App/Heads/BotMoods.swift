// [moods] What each bot is up to now, for its face to act out (BotMood): worked out from the gateway's turn events,
// which AppModel hands in with the bot each belongs to, and from "waits for your answer". Faces that follow a bot (its
// row, its tile, its chat's header) register here and are told when its mood changes, so nothing is rebuilt: the
// face swaps its act.
//
// [all-gateways] Moods can optionally be scoped by `accountId` so identically named bots on secondary gateways (such as
// "default") keep independent mood states and notify only their own `HeadView`s. Primary-account or unscoped callers
// keep bare profile keys so existing call sites and tests behave identically.
//
// A step's mood is held at least `BotMood.dwell` (most steps end in under a second); the end of a turn plays "done"
// or "failed" once. Events a reconnect replays are old news: only an ending counts, and quietly.

import UIKit

@MainActor final class BotMoods {
    static let shared = BotMoods()

    /// How long a working mood lasts with no word from its turn (a missed ending; a long command sends nothing while it
    /// runs, so this is generous). The turn's own end (`settle`) clears it sooner.
    static let stale: TimeInterval = 20 * 60

    /// The primary gateway's account id: callers passing `accountId == primaryAccountId` resolve to the same bare
    /// profile key as legacy unscoped callers (`accountId == nil`).
    var primaryAccountId: String?

    private struct State {
        var mood: BotMood
        /// When this mood began (a step's dwell counts from here).
        var since: CFTimeInterval
        /// The newest event behind it.
        var heard: CFTimeInterval
        /// A mood waiting for the dwell to end.
        var next: BotMood?
    }
    private var states: [String: State] = [:]
    private var asking: Set<String> = []
    private var timers: [String: Timer] = [:]
    private var views: [String: NSHashTable<HeadView>] = [:]
    /// Tests: the clock and whether timers are made (a test moves `clock` and calls `tick`).
    var clock: () -> CFTimeInterval = CACurrentMediaTime
    var usesTimers = true

    private func resolvedKey(_ profile: String, accountId: String?) -> String {
        guard let accountId, !accountId.isEmpty, accountId != primaryAccountId else { return profile }
        return ScopedBotKey(accountId: accountId, profile: profile).wireKey
    }

    /// What `profile`'s face acts out now: waiting for you first, then its turn's step, else nothing.
    func mood(for profile: String, accountId: String? = nil) -> BotMood? {
        let key = resolvedKey(profile, accountId: accountId)
        if asking.contains(key) { return .asking }
        return states[key]?.mood
    }

    /// When `profile`'s mood began: an act plays from there, so a face shown later (a row scrolled in, the chat opened)
    /// joins in step. nil while it asks.
    func since(_ profile: String, accountId: String? = nil) -> CFTimeInterval? {
        let key = resolvedKey(profile, accountId: accountId)
        return asking.contains(key) ? nil : states[key]?.since
    }

    // MARK: In

    /// A gateway event of `profile`'s (nil: nobody's we know).
    func handle(_ event: GatewayEvent, profile: String?, accountId: String? = nil) {
        guard let profile, !profile.isEmpty else { return }
        let key = resolvedKey(profile, accountId: accountId)
        if event.replayed {
            if event.type == "message.complete" || event.type == "error" { clear(key) }
            return
        }
        switch event.type {
        case "message.start", "thinking.delta", "reasoning.delta", "reasoning.available", "tool.complete":
            set(key, .thinking)
        case "tool.start", "tool.generating":
            if let mood = BotMood(tool: event.payload["name"]?.string) { set(key, mood) }
        case "message.delta":
            set(key, .replying)
        case "message.complete":
            let status = event.payload["status"]?.string ?? ""
            if status == "interrupted" { clear(key) } else { once(key, status.contains("error") ? .failed : .done) }
        case "error":
            once(key, .failed)
        case "session.interrupt":
            clear(key)
        default:
            break
        }
    }

    /// `profile`'s chat waits for an answer or an approval (or no longer does).
    func setAsking(_ profile: String, _ on: Bool, accountId: String? = nil) {
        let key = resolvedKey(profile, accountId: accountId)
        let before = asking.contains(key) ? .asking : states[key]?.mood
        if on { asking.insert(key) } else { asking.remove(key) }
        let after = asking.contains(key) ? .asking : states[key]?.mood
        if after != before { tell(key) }
    }

    /// A turn of `profile`'s started: thinking, unless its events already said more.
    func started(_ profile: String, accountId: String? = nil) {
        let key = resolvedKey(profile, accountId: accountId)
        guard states[key] == nil else { return }
        set(key, .thinking)
    }

    /// None of `profile`'s turns runs any more: a working mood goes (a "done" or "failed" plays out).
    func settle(_ profile: String, accountId: String? = nil) {
        let key = resolvedKey(profile, accountId: accountId)
        guard let state = states[key], !state.mood.once else { return }
        clear(key)
    }

    /// Clears moods for a single secondary gateway account without disturbing other gateways.
    func reset(accountId: String) {
        if accountId == primaryAccountId {
            let primaryKeys = Set(states.keys.filter { ScopedBotKey(wireKey: $0) == nil })
                .union(asking.filter { ScopedBotKey(wireKey: $0) == nil })
            for key in primaryKeys {
                states.removeValue(forKey: key)
                asking.remove(key)
                timers.removeValue(forKey: key)?.invalidate()
                tell(key)
            }
            return
        }
        let prefix = "\(accountId)\(ScopedBotKey.separator)"
        let matched = Set(states.keys.filter { $0.hasPrefix(prefix) })
            .union(asking.filter { $0.hasPrefix(prefix) })
        for key in matched {
            states.removeValue(forKey: key)
            asking.remove(key)
            timers.removeValue(forKey: key)?.invalidate()
            tell(key)
        }
    }

    /// Sign-out or another gateway: every mood goes.
    func reset() {
        let keys = Set(states.keys).union(asking)
        states = [:]
        asking = []
        for timer in timers.values { timer.invalidate() }
        timers = [:]
        for key in keys { tell(key) }
    }

    #if DEBUG
    /// DEBUG (`-HQDemoFaces`): `profile` is in `mood` now, as if its events said so.
    func show(_ mood: BotMood, for profile: String, accountId: String? = nil) {
        let key = resolvedKey(profile, accountId: accountId)
        let now = clock()
        states[key] = State(mood: mood, since: now, heard: now)
        changed(key)
    }
    #endif

    // MARK: Faces

    func register(_ view: HeadView, profile: String, accountId: String? = nil) {
        let key = resolvedKey(profile, accountId: accountId)
        let table = views[key] ?? {
            let made = NSHashTable<HeadView>.weakObjects()
            views[key] = made
            return made
        }()
        table.add(view)
    }

    func unregister(_ view: HeadView, profile: String, accountId: String? = nil) {
        let key = resolvedKey(profile, accountId: accountId)
        views[key]?.remove(view)
    }

    private func tell(_ key: String) {
        for view in views[key]?.allObjects ?? [] { view.moodChanged() }
    }

    // MARK: Rules

    private func set(_ key: String, _ mood: BotMood) {
        let now = clock()
        guard var state = states[key] else {
            states[key] = State(mood: mood, since: now, heard: now)
            changed(key)
            return
        }
        state.heard = now
        if state.mood == mood {
            state.next = nil
            states[key] = state
            plan(key)
            return
        }
        // A step shows its whole dwell before the next; a "done" still playing from an earlier turn gives way at once.
        if !state.mood.once, state.mood != .thinking || mood == .thinking, now - state.since < BotMood.dwell {
            state.next = mood
            states[key] = state
            plan(key)
            return
        }
        states[key] = State(mood: mood, since: now, heard: now)
        changed(key)
    }

    private func once(_ key: String, _ mood: BotMood) {
        let now = clock()
        states[key] = State(mood: mood, since: now, heard: now)
        changed(key)
    }

    private func clear(_ key: String) {
        guard states.removeValue(forKey: key) != nil else { return }
        timers.removeValue(forKey: key)?.invalidate()
        tell(key)
    }

    private func changed(_ key: String) {
        plan(key)
        tell(key)
    }

    /// When `key` next changes by itself: a held mood after its dwell, a once-only mood's end, a stale mood's end.
    private func due(_ state: State) -> CFTimeInterval {
        if state.mood.once { return state.since + state.mood.length }
        if state.next != nil { return state.since + BotMood.dwell }
        return state.heard + Self.stale
    }

    private func plan(_ key: String) {
        timers.removeValue(forKey: key)?.invalidate()
        guard usesTimers, let state = states[key] else { return }
        let wait = max(0.01, due(state) - clock())
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(key) }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        timers[key] = timer
    }

    /// Time has passed for `profile`: a held mood takes over, a once-only or stale mood ends.
    func tick(_ profile: String, accountId: String? = nil) {
        let key = resolvedKey(profile, accountId: accountId)
        timers[key] = nil
        guard let state = states[key] else { return }
        let now = clock()
        guard now >= due(state) - 0.02 else { plan(key); return }
        if let next = state.next {
            states[key] = State(mood: next, since: now, heard: state.heard)
            changed(key)
        } else {
            clear(key)
        }
    }
}
