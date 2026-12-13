// More reads the same local state as the destination. No page is opened or refreshed to fill a tile.
import UIKit

@MainActor enum MoreTileDetails {
    static let changeNotifications: [Notification.Name] = [
        QuickTileStore.didChange, ArtifactPins.didChange, ArtifactHidden.didChange,
        TasksHub.listDidChange, UIApplication.significantTimeChangeNotification
    ]

    static func snapshot(pages: PagesTabs?) -> [String: String] {
        guard let pages, let account = pages.account, !account.isOpenClaw,
              let context = MorePages.context, context.account.id == account.id,
              let services = pages.services, services === context.pages, services.account?.id == account.id,
              services.gateway === context.client else { return [:] }
        var details: [String: String] = [:]

        // Match the first visit to Favorites, including the starter set, without saving the list.
        let bots = context.bots
        let first = bots.first.map { (profile: $0.id, name: $0.name) }
        let names = Dictionary(bots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let world = QuickTileWorld(bots: context.services.botsLoaded ? names : nil, currentGatewayId: account.id)
        let data = UserDefaults.standard.data(forKey: QuickTileStore.key)
        if let stored = data == nil ? QuickTileList() : data.flatMap(QuickTileStore.decode) {
            let shown = QuickTileStore.listToShow(stored, firstBot: first).list
            details[QuickTileStore.rowID] = favorites(shown, world: world)
        }
        if let list = TasksHub.loadedTasks(in: context) { details["tasks"] = tasks(list) }

        if let artifacts = pages.artifactsStore, artifacts.client === context.client {
            let scope = pages.scope?.effective(bots: bots) ?? PagesScope.all
            let pins = ArtifactPins.of(accountId: account.id)
            details["pinned"] = pinned(artifacts.hidden.visible(pins.pins), scope: scope)
            // The index is intentionally loaded by Artifacts only. A new scope may not have drawn yet.
            if artifacts.scope == scope, artifacts.loaded != nil {
                let count = artifacts.artifacts.count
                details["artifacts"] = count == 1 ? "1 item" : "\(count) items"
            }
        }

        // No file or change count is cached. Only hint at an explicit choice, keeping paths private.
        let profile = MoreBotChoice.read("workspace", context: context)
        if let saved = UserDefaults.standard.string(forKey: MoreBotChoice.key("workspace", account)),
           saved == profile, saved != "default", let name = names[saved], !name.isEmpty {
            details["files"] = name
            details["review"] = name
        }
        if MoreWorkspaceRoot.chosen(account: account.id, profile: profile) != nil { details["files"] = "Custom folder" }
        return details
    }

    static func favorites(_ list: QuickTileList, world: QuickTileWorld) -> String? {
        let count = list.tiles.count { $0.known != .section && !QuickTileRules.isOtherGateway($0, world: world) }
        guard count > 0 else { return nil }
        if QuickTileStore.isUneditedStarter(list) { return count == 1 ? "1 action" : "\(count) actions" }
        return "\(count) saved"
    }

    static func tasks(_ tasks: [TodoTask], now: Date = Date(), calendar: Calendar = .current) -> String {
        var open = 0, due = 0
        for task in tasks where !task.isDone {
            open += 1
            if let deadline = TodoDates.due(task.due, calendar: calendar), calendar.isDate(deadline.date, inSameDayAs: now) {
                due += 1
            }
        }
        return due > 0 ? "\(due) due today" : "\(open) open"
    }

    static func pinned(_ pins: [ArtifactPin], scope: String) -> String {
        let count = pins.count { scope == PagesScope.all || $0.profile == scope }
        return "\(count) pinned"
    }
}
