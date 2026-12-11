// [all-gateways] Pure status, dial policy, transient-failure carry-forward, and Cloud sleep tracking for
// secondary gateways kept in `MultiGatewayPool`. Kept UIKit-free so it is unit-tested directly.

import Foundation

/// Three-tone gateway status indicator matching Hermes Desktop's `SimplifiedGatewayHeader`.
nonisolated enum GatewayConnectionTone: Hashable, Sendable {
    case online     // green
    case pending    // orange (connecting / reconnecting / hydrating)
    case offline    // grey (offline / signed out / sleeping cloud)
}

/// Live or parked state of a non-primary saved gateway in All Gateways mode.
nonisolated enum SecondaryGatewayStatus: Hashable, Sendable {
    case online
    case connecting
    case offline
    /// Refused authentication or has no saved session: parked until the user signs in again.
    case signedOut
    /// Hermes Cloud agent known to be stopped/sleeping: never auto-dialed until the user taps/wakes it.
    case sleepingCloud

    var tone: GatewayConnectionTone {
        switch self {
        case .online: .online
        case .connecting: .pending
        case .offline, .signedOut, .sleepingCloud: .offline
        }
    }

    /// Short inline status text shown beside the gateway name when not online.
    var shortLabel: String? {
        switch self {
        case .online: nil
        case .connecting: "Connecting…"
        case .offline: "Offline"
        case .signedOut: "Signed Out"
        case .sleepingCloud: "Sleeping"
        }
    }

    /// True when automatic background redials must stay parked until the user takes action.
    var parksBackgroundDial: Bool {
        self == .signedOut || self == .sleepingCloud
    }
}

/// Pure rules governing when a secondary gateway may dial, what status it displays, and how cached bots carry forward.
nonisolated enum GatewayPoolPolicy {
    /// Whether `MultiGatewayPool` should open a live WebSocket for a secondary gateway.
    /// Never dials signed-out or auth-parked gateways; never auto-wakes sleeping Hermes Cloud machines unless `allowWake` is true.
    static func shouldDial(hasSession: Bool, isSleepingCloud: Bool, isParkedAuth: Bool, allowWake: Bool = false) -> Bool {
        guard hasSession, !isParkedAuth else { return false }
        if isSleepingCloud, !allowWake { return false }
        return true
    }

    /// Maps session/sleep/auth flags + live `ConnectionState` into a single `SecondaryGatewayStatus`.
    static func resolveStatus(hasSession: Bool, isSleepingCloud: Bool, isParkedAuth: Bool,
                              connection: ConnectionState?) -> SecondaryGatewayStatus {
        if !hasSession || isParkedAuth { return .signedOut }
        if isSleepingCloud, connection != .ready { return .sleepingCloud }
        guard let connection else { return .offline }
        switch connection {
        case .ready: return .online
        case .connecting, .reconnecting: return .connecting
        case .offline: return .offline
        case .signedOut: return .signedOut
        }
    }

    /// Transient failure resilience (matching upstream `reconcileFleetRoster`): keeps previously settled or
    /// disk-cached bots painted when a secondary gateway drops offline or is still hydrating, instead of flashing empty.
    static func settledBots(live: [Bot], cached: [Bot]) -> [Bot] {
        live.isEmpty ? cached : live
    }

    /// Synchronously decodes the last cached bot roster for `account` from `RosterDisk` without opening a client.
    static func cachedBots(for account: GatewayAccount, directory: URL,
                           modelLabel: (String) -> String = { ModelNames.displayModelName($0) }) -> [Bot] {
        guard let cached = RosterDisk.read(RosterCacheFile.self, from: RosterDisk.url(directory, RosterDisk.rosterKind, account)),
              !cached.profiles.isEmpty else { return [] }
        var seen = Set<String>()
        let profiles = cached.profiles.compactMap { RosterProfile(json: $0) }.filter { seen.insert($0.name).inserted }
        guard !profiles.isEmpty else { return [] }
        let device = RosterDisk.read(BotDeviceState.self, from: RosterDisk.url(directory, RosterDisk.botStateKind, account)) ?? BotDeviceState()
        var input = RosterBuilder.Input(profiles: profiles, meta: device.meta, sections: device.sections,
                                        pinOrder: device.pinOrder, unread: device.unread)
        input.rowOrder = device.rowOrder
        return RosterBuilder.build(input, model: modelLabel).layout.flat
    }
}

/// Tracks Hermes Cloud hosts currently known to be stopped or sleeping so `MultiGatewayPool` never auto-dials
/// (and accidentally wakes) them in the background. Updated whenever `CloudGatewayModel` refreshes Cloud agents.
@MainActor final class CloudSleepTracker {
    static let shared = CloudSleepTracker()
    static let didChange = Notification.Name("hqn.cloudSleep.didChange")

    private var sleepingHosts: Set<String> = []

    init() {}

    func isSleeping(_ url: URL) -> Bool {
        guard let host = Self.normalizedHost(url) else { return false }
        return sleepingHosts.contains(host)
    }

    func update(agents: [CloudAgent]) {
        var next = sleepingHosts
        for agent in agents {
            guard let url = agent.dashboardURL, let host = Self.normalizedHost(url) else { continue }
            if agent.isSleeping || agent.isStopped {
                next.insert(host)
            } else if agent.isRunning {
                next.remove(host)
            }
        }
        guard next != sleepingHosts else { return }
        sleepingHosts = next
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func markSleeping(_ url: URL) {
        guard let host = Self.normalizedHost(url) else { return }
        guard sleepingHosts.insert(host).inserted else { return }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func markAwake(_ url: URL) {
        guard let host = Self.normalizedHost(url) else { return }
        guard sleepingHosts.remove(host) != nil else { return }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func reset() {
        guard !sleepingHosts.isEmpty else { return }
        sleepingHosts.removeAll()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private static func normalizedHost(_ url: URL) -> String? {
        guard let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty else {
            return nil
        }
        return host
    }
}

/// [all-gateways] Decides which theme side (`openClaw: Bool`) `Theme.shared` should follow when the focused gateway
/// changes, preventing jarring full-window theme swaps while hopping between Hermes and OpenClaw bots in a mixed fleet.
nonisolated enum AllGatewaysThemePolicy {
    /// Returns the target `openClaw` theme side to apply, or `nil` to keep the current theme side stable.
    static func targetOpenClawSide(focusedIsOpenClaw: Bool,
                                   allGatewaysActive: Bool,
                                   savedOpenClawFlags: [Bool]) -> Bool? {
        guard allGatewaysActive, savedOpenClawFlags.count > 1 else {
            return focusedIsOpenClaw
        }
        let hasOpenClaw = savedOpenClawFlags.contains(true)
        let hasHermes = savedOpenClawFlags.contains(false)
        if hasOpenClaw && hasHermes {
            return nil
        }
        return hasOpenClaw
    }
}
