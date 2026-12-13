// [offline] What the offline stream reads from the app model (docs/spec/3x-offline.md): the Bots list's slow, stale and
// failed states (§4), the launch screen's blocker (§3.2), the gateway named on the offline screen (§3.5) and the
// reconnect notice's inputs (§5.1).

import UIKit

extension AppModel: RosterStateServices {
    var rosterFailure: RosterFailure? {
        if case .failed(let failure) = botStore?.loadState { return failure }
        return nil
    }

    var rosterFailureWords: String? { botStore?.failureWords }
    var rosterUpdated: Date? { botStore?.lastUpdated }
    var rosterRefreshing: Bool { botStore?.isRefreshing ?? false }

    func retryRoster() {
        // §5.2: signed out and put off: nothing can load; say again why instead of a silent failure.
        if offlineHub.sessionEnded { offlineHub.remindSessionEnded(); return }
        refreshBots()
        if connection != .ready { client?.reconnectNow() }
    }
}

extension AppModel: LaunchContentSource {
    func retryFirstLaunchList() {
        guard launchNeedsSessions else { return retryRoster() }
        if offlineHub.sessionEnded { offlineHub.remindSessionEnded(); return }
        refreshSessions()
        if connection != .ready { client?.reconnectNow() }
    }

    /// Missing stores are unsafe. Missing rows only mean the mounted shell needs progress.
    var launchBlocker: LaunchBlocker? {
        if launchNeedsSessions {
            guard let sessionStore else { return .cover }
            if sessionStore.holdsRows { return nil }
            switch sessionStore.loadState {
            case .ready, .failed: return nil
            case .idle, .loading: return .loading
            }
        }
        guard let botStore else { return .cover }
        if !botStore.bots.isEmpty { return nil }
        switch botStore.loadState {
        case .ready: return nil
        case .failed: return connection == .ready && botStore.failurePredatesOpen ? .loading : nil
        case .idle, .loading: return .loading
        }
    }
}
nonisolated enum LaunchIdentity {
    static func matches(_ requested: String, saved: String?, activated: String?, live: Bool) -> Bool {
        requested == saved && requested == activated && live
    }
}

extension AppModel {
    func canRevealLaunch(_ requested: GatewayAccount) -> Bool {
        guard let client, botStore != nil, sessionStore != nil,
              signIn.store.storedCurrent?.hasSession == true else { return false }
        if case .signedOut = connection { return false }
        return LaunchIdentity.matches(requested.id, saved: signIn.store.current?.id, activated: account?.id,
                                      live: signIn.isActiveClient(client, for: requested))
    }
}
