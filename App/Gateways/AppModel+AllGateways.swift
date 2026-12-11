// [all-gateways] AppModel helpers for assembling the unified multi-gateway roster and opening bots / group chats
// belonging to another gateway with seamless pool promotion, Cloud wake, or re-sign-in prompts.

import UIKit

extension AppModel {
    /// True when the optional All Gateways Together toggle is on, at least two Hermes gateways are saved,
    /// and the currently focused gateway is a Hermes gateway (OpenClaw stays separate).
    var isAllGatewaysActive: Bool {
        AllGatewaysMode.effective(accounts: signIn.store.accounts, activeAccount: account)
    }

    /// Assembles the unified roster across the primary gateway and every secondary gateway in `gatewayPool`.
    func unifiedRoster(query: String = "",
                       activity: BotActivityFilter = .all,
                       kind: BotKindFilter = .all,
                       showHiddenInSearch: Bool = false) -> UnifiedGatewayRoster {
        let rows = settingsHub.accounts
        let rowsById = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let saved = AllGatewaysMode.eligibleAccounts(signIn.store.accounts)
        let primaryId = account?.id

        var sources: [GatewayRosterBuilder.Source] = []
        sources.reserveCapacity(saved.count)

        for acc in saved {
            let row = rowsById[acc.id]
            let title = row?.title ?? GatewayNaming.title(url: acc.baseURL, label: acc.label)
            let hostAndPort = row?.hostAndPort ?? GatewayNaming.host(acc.baseURL, port: true)
            let gatewayKind: GatewayKind = if CloudGatewayFlow.isCloud(acc.baseURL) {
                .cloud
            } else if acc.isOpenClaw {
                .openclaw
            } else {
                .standard
            }

            if acc.id == primaryId {
                let tone: GatewayConnectionTone = switch connection {
                case .ready: .online
                case .connecting, .reconnecting: .pending
                case .offline, .signedOut: .offline
                }
                let statusLabel: String? = switch connection {
                case .ready: nil
                case .connecting, .reconnecting: "Connecting…"
                case .offline: "Offline"
                case .signedOut: "Signed Out"
                }
                sources.append(GatewayRosterBuilder.Source(
                    accountId: acc.id,
                    title: title,
                    hostAndPort: hostAndPort,
                    kind: gatewayKind,
                    tone: tone,
                    statusLabel: statusLabel,
                    isPrimary: true,
                    isHydrating: !botsLoaded && bots.isEmpty,
                    bots: bots,
                    rooms: groupStore?.rows() ?? []
                ))
            } else if let ctx = gatewayPool.context(for: acc.id) {
                sources.append(GatewayRosterBuilder.Source(
                    accountId: acc.id,
                    title: title,
                    hostAndPort: hostAndPort,
                    kind: gatewayKind,
                    tone: ctx.tone,
                    statusLabel: ctx.status.shortLabel,
                    isPrimary: false,
                    isHydrating: ctx.isHydrating && ctx.bots.isEmpty,
                    bots: ctx.bots,
                    rooms: ctx.rooms
                ))
            } else {
                let hasSession = settingsHub.switcher.hasUsableSession(acc)
                let sleeping = gatewayKind == .cloud && CloudSleepTracker.shared.isSleeping(acc.baseURL)
                let status = GatewayPoolPolicy.resolveStatus(
                    hasSession: hasSession,
                    isSleepingCloud: sleeping,
                    isParkedAuth: gatewayPool.parkedAuthAccounts.contains(acc.id),
                    connection: nil
                )
                let cached = GatewayPoolPolicy.cachedBots(for: acc, directory: Self.listsCacheDirectory)
                sources.append(GatewayRosterBuilder.Source(
                    accountId: acc.id,
                    title: title,
                    hostAndPort: hostAndPort,
                    kind: gatewayKind,
                    tone: status.tone,
                    statusLabel: status.shortLabel,
                    isPrimary: false,
                    isHydrating: false,
                    bots: cached,
                    rooms: []
                ))
            }
        }

        return GatewayRosterBuilder.build(
            sources: sources,
            savedOrder: GatewayGroupPrefs.order,
            query: query,
            activity: activity,
            kind: kind,
            showHiddenInSearch: showHiddenInSearch
        )
    }

    /// Focuses `accountId` (if not already primary) preserving the unified Bots list, then runs `openTarget` on the
    /// newly focused gateway. Handles sleeping Cloud wake and signed-out re-auth prompts gracefully.
    func focusGatewayForUnifiedOpen(accountId: String,
                                    from presenter: UIViewController?,
                                    openTarget: @escaping @MainActor () -> Void) {
        if accountId == account?.id {
            openTarget()
            return
        }
        guard let targetAccount = signIn.store.accounts.first(where: { $0.id == accountId }) else { return }
        let title = settingsHub.accounts.first(where: { $0.id == accountId })?.title
            ?? GatewayNaming.title(url: targetAccount.baseURL, label: targetAccount.label)

        // Signed out or auth-parked: jump straight into prefilled sign-in.
        if !settingsHub.switcher.hasUsableSession(targetAccount) || gatewayPool.parkedAuthAccounts.contains(accountId) {
            AddGatewayFlow.present(from: presenter, services: self, prefill: targetAccount)
            return
        }

        // Sleeping Cloud machine: wake before promoting.
        if gatewayPool.context(for: accountId)?.status == .sleepingCloud {
            gatewayPool.wakeAndConnect(accountId: accountId)
        }

        GatewaySwitchGuard.confirm(switchingTo: title, from: presenter) { [weak self, weak presenter] in
            guard let self else { return }
            Task { @MainActor [weak self, weak presenter] in
                guard let self else { return }
                do {
                    try await self.settingsHub.switchTo(accountId, preserveLists: true)
                    openTarget()
                } catch GatewaySwitchError.needsSignIn(let needsAccount) {
                    AddGatewayFlow.present(from: presenter, services: self, prefill: needsAccount)
                } catch {
                    FailureAlert.present(
                        title: "Couldn’t Switch to \(title)",
                        reason: GatewaySwitchError.reason(switchingTo: title),
                        detail: "\(error)",
                        from: presenter
                    )
                }
            }
        }
    }

    /// Context menu actions for a gateway group header (shared by iOS/iPad Bots tab and Mac sidebar).
    func gatewayHeaderMenu(for meta: GatewaySectionMeta,
                           orderedIds: [String],
                           from presenter: UIViewController?) -> UIMenu {
        var actions: [UIAction] = []
        let index = orderedIds.firstIndex(of: meta.accountId)

        if let status = meta.statusLabel {
            if status == "Signed Out", let acc = signIn.store.accounts.first(where: { $0.id == meta.accountId }) {
                actions.append(UIAction(title: "Sign In Again…", image: UIImage(systemName: "person.badge.key")) { [weak self, weak presenter] _ in
                    guard let self else { return }
                    AddGatewayFlow.present(from: presenter, services: self, prefill: acc)
                })
            } else if status == "Sleeping" {
                actions.append(UIAction(title: "Wake Gateway", image: UIImage(systemName: "bolt.fill")) { [weak self] _ in
                    self?.gatewayPool.wakeAndConnect(accountId: meta.accountId)
                })
            } else if status == "Offline" {
                actions.append(UIAction(title: "Reconnect", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                    if meta.isPrimary {
                        self?.client?.reconnectNow()
                        self?.refreshBots()
                    } else {
                        self?.gatewayPool.wakeAndConnect(accountId: meta.accountId)
                    }
                })
            }
        }

        actions.append(UIAction(title: "Focus Only \(meta.title)", image: UIImage(systemName: "scope")) { [weak self, weak presenter] _ in
            guard let self else { return }
            AllGatewaysMode.isOn = false
            if meta.accountId != self.account?.id {
                self.focusGatewayForUnifiedOpen(accountId: meta.accountId, from: presenter, openTarget: {})
            }
        })

        var reorderActions: [UIAction] = []
        if let index, orderedIds.count > 1 {
            reorderActions.append(UIAction(
                title: "Move Up",
                image: UIImage(systemName: "arrow.up"),
                attributes: index > 0 ? [] : .disabled
            ) { _ in
                Haptics.play(.selection)
                GatewayGroupPrefs.move(meta.accountId, by: -1, among: orderedIds)
            })
            reorderActions.append(UIAction(
                title: "Move Down",
                image: UIImage(systemName: "arrow.down"),
                attributes: index < orderedIds.count - 1 ? [] : .disabled
            ) { _ in
                Haptics.play(.selection)
                GatewayGroupPrefs.move(meta.accountId, by: 1, among: orderedIds)
            })
        }

        let manage = UIAction(title: "Manage Gateways…", image: UIImage(systemName: "gearshape")) { [weak self, weak presenter] _ in
            guard let self, let presenter else { return }
            SettingsScreens.presentGateways(from: presenter, services: self)
        }

        var groups: [UIMenuElement] = [UIMenu(options: .displayInline, children: actions)]
        if !reorderActions.isEmpty {
            groups.append(UIMenu(options: .displayInline, children: reorderActions))
        }
        groups.append(UIMenu(options: .displayInline, children: [manage]))
        return UIMenu(title: "\(meta.title) · \(meta.hostAndPort)", children: groups)
    }
}
