// [all-gateways] Pure multi-gateway roster composition shared by the iOS/iPad Bots tab and the Mac sidebar / rail.
// Combines the primary gateway and every secondary gateway in `GatewayGroupPrefs.order`, gathers global Pinned items
// at the top with "Name · Gateway" disambiguation, keeps each gateway's remaining bots and group chats under its own
// collapsible header, and rolls hidden items into one Hidden section at the bottom.

import Foundation

/// Visual badge kind for a gateway header.
nonisolated enum GatewayKind: Hashable, Sendable {
    case standard
    case cloud
    case openclaw

    var symbolName: String? {
        switch self {
        case .standard: nil
        case .cloud: "cloud"
        case .openclaw: "bolt.horizontal.circle"
        }
    }
}

/// Header metadata for one gateway group.
nonisolated struct GatewaySectionMeta: Hashable, Sendable {
    var accountId: String
    var title: String
    var hostAndPort: String
    var kind: GatewayKind
    var tone: GatewayConnectionTone
    var statusLabel: String?
    var isPrimary: Bool
    var isHydrating: Bool
    /// Visible (non-hidden) bots and group chats under this gateway section.
    var itemCount: Int
}

/// One bot scoped to a specific gateway account.
nonisolated struct ScopedBotItem: Hashable, Sendable {
    var accountId: String
    var gatewayTitle: String
    var bot: Bot
    /// Global sections and same-name bots need the gateway even when a section header has scrolled away.
    var disambiguate: Bool

    var key: ScopedBotKey { ScopedBotKey(accountId: accountId, profile: bot.id) }
    var wireKey: String { key.wireKey }

    var gatewayTag: String? { disambiguate ? gatewayTitle : nil }
    var displayName: String {
        GatewayDisambiguation.label(name: bot.name, gateway: gatewayTag, multipleGateways: disambiguate)
    }

    /// A menu or confirmation no longer has a section header to identify the gateway.
    var actionName: String {
        GatewayDisambiguation.label(name: bot.name, gateway: gatewayTitle, multipleGateways: true)
    }
}

/// One group chat scoped to a specific gateway account.
nonisolated struct ScopedRoomItem: Hashable, Sendable {
    var accountId: String
    var gatewayTitle: String
    var room: GroupRowModel
    var disambiguate: Bool

    var key: ScopedRoomKey { ScopedRoomKey(accountId: accountId, roomId: room.id) }
    var wireKey: String { key.wireKey }
}

/// One row inside a gateway section (bots and group chats merged by recent activity).
nonisolated enum ScopedListRow: Hashable, Sendable {
    case bot(String)   // ScopedBotKey.wireKey
    case room(String)  // ScopedRoomKey.wireKey
}

/// One gateway's section in the unified Bots list / sidebar.
nonisolated struct GatewayRosterGroup: Hashable, Sendable {
    var meta: GatewaySectionMeta
    var bots: [ScopedBotItem]
    var rooms: [ScopedRoomItem]

    func mergedRows() -> [ScopedListRow] {
        if rooms.isEmpty { return bots.map { .bot($0.wireKey) } }
        var out: [ScopedListRow] = []
        var b = bots[...], r = rooms[...]
        while let bot = b.first, let room = r.first {
            let botTime = bot.bot.lastActive?.timeIntervalSince1970 ?? 0
            if botTime >= room.room.lastAt / 1000 {
                out.append(.bot(bot.wireKey)); b = b.dropFirst()
            } else {
                out.append(.room(room.wireKey)); r = r.dropFirst()
            }
        }
        return out + b.map { .bot($0.wireKey) } + r.map { .room($0.wireKey) }
    }
}

/// Full composed multi-gateway Bots roster snapshot.
nonisolated struct UnifiedGatewayRoster: Hashable, Sendable {
    var pinnedBots: [ScopedBotItem] = []
    var pinnedRooms: [ScopedRoomItem] = []
    var gateways: [GatewayRosterGroup] = []
    var hiddenBots: [ScopedBotItem] = []
    var hiddenRooms: [ScopedRoomItem] = []
    var searchBots: [ScopedBotItem] = []
    var searchRooms: [ScopedRoomItem] = []
    var isFiltered: Bool = false
    var botsByWireKey: [String: ScopedBotItem] = [:]
    var roomsByWireKey: [String: ScopedRoomItem] = [:]
    var metaByAccountId: [String: GatewaySectionMeta] = [:]

    var totalVisibleBots: Int {
        pinnedBots.count + gateways.reduce(0) { $0 + $1.bots.count } + hiddenBots.count
    }

    var totalVisibleRooms: Int {
        pinnedRooms.count + gateways.reduce(0) { $0 + $1.rooms.count } + hiddenRooms.count
    }

    var orderedAccountIds: [String] {
        gateways.map(\.meta.accountId)
    }
}

nonisolated enum GatewayRosterBuilder {
    struct Source: Hashable, Sendable {
        var accountId: String
        var title: String
        var hostAndPort: String
        var kind: GatewayKind
        var tone: GatewayConnectionTone
        var statusLabel: String?
        var isPrimary: Bool
        var isHydrating: Bool
        var bots: [Bot]
        var rooms: [GroupRowModel]
    }

    static func build(sources: [Source],
                      savedOrder: [String],
                      query: String = "",
                      activity: BotActivityFilter = .all,
                      kind: BotKindFilter = .all,
                      showHiddenInSearch: Bool = false) -> UnifiedGatewayRoster {
        let byId = Dictionary(sources.map { ($0.accountId, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedIds = GatewayDisambiguation.mergedOrder(saved: savedOrder, current: sources.map(\.accountId))
        let ordered = orderedIds.compactMap { byId[$0] }
        let multiple = ordered.count > 1

        // Compute collisions before filtering so opening Search or hiding a sibling never changes an identity.
        var seenNames = Set<String>(), sharedNames = Set<String>()
        var gatewayNames = Set<String>(), twins = Set<String>()
        if multiple {
            for source in ordered {
                let title = source.title.lowercased()
                if !gatewayNames.insert(title).inserted { twins.insert(title) }
                for name in Set(source.bots.map({ $0.name.lowercased() })) {
                    if !seenNames.insert(name).inserted { sharedNames.insert(name) }
                }
            }
        }

        var roster = UnifiedGatewayRoster()
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtering = !trimmedQuery.isEmpty || activity != .all
        roster.isFiltered = filtering

        var allBots: [ScopedBotItem] = []
        var allRooms: [ScopedRoomItem] = []

        for source in ordered {
            var seenBots = Set<String>()
            let uniqueBots = source.bots.filter { seenBots.insert($0.id).inserted }
            var seenRooms = Set<String>()
            let uniqueRooms = source.rooms.filter { seenRooms.insert($0.id).inserted }

            var groupBots: [ScopedBotItem] = []
            var groupRooms: [ScopedRoomItem] = []

            if kind != .groups {
                // Match the gateway switcher for identically named gateways. Never expose an account ID.
                let gateway = twins.contains(source.title.lowercased()) && !source.hostAndPort.isEmpty
                    ? "\(source.title) (\(source.hostAndPort))" : source.title
                for bot in uniqueBots {
                    let scoped = ScopedBotItem(
                        accountId: source.accountId,
                        gatewayTitle: gateway,
                        bot: bot,
                        disambiguate: multiple && (bot.pinned || bot.hidden || filtering || sharedNames.contains(bot.name.lowercased()))
                    )
                    roster.botsByWireKey[scoped.wireKey] = scoped
                    allBots.append(scoped)
                    if bot.hidden {
                        roster.hiddenBots.append(scoped)
                    } else if bot.pinned {
                        roster.pinnedBots.append(scoped)
                    } else {
                        groupBots.append(scoped)
                    }
                }
            }

            if kind != .bots {
                for room in uniqueRooms {
                    let isGlobal = room.pinned && !room.hidden
                    let scoped = ScopedRoomItem(
                        accountId: source.accountId,
                        gatewayTitle: source.title,
                        room: room,
                        disambiguate: multiple && (isGlobal || filtering)
                    )
                    roster.roomsByWireKey[scoped.wireKey] = scoped
                    allRooms.append(scoped)
                    if room.hidden {
                        roster.hiddenRooms.append(scoped)
                    } else if room.pinned {
                        roster.pinnedRooms.append(scoped)
                    } else {
                        groupRooms.append(scoped)
                    }
                }
            }

            let meta = GatewaySectionMeta(
                accountId: source.accountId,
                title: source.title,
                hostAndPort: source.hostAndPort,
                kind: source.kind,
                tone: source.tone,
                statusLabel: source.statusLabel,
                isPrimary: source.isPrimary,
                isHydrating: source.isHydrating,
                itemCount: groupBots.count + groupRooms.count
            )
            roster.metaByAccountId[source.accountId] = meta
            roster.gateways.append(GatewayRosterGroup(meta: meta, bots: groupBots, rooms: groupRooms))
        }

        if filtering {
            let needle = trimmedQuery.lowercased()
            if kind != .groups {
                roster.searchBots = allBots.filter { item in
                    guard showHiddenInSearch || !item.bot.hidden else { return false }
                    if !matchesActivity(item.bot, activity: activity) { return false }
                    if needle.isEmpty { return true }
                    return item.bot.name.lowercased().contains(needle)
                        || item.bot.id.lowercased().contains(needle)
                        || item.gatewayTitle.lowercased().contains(needle)
                        || (item.bot.preview?.lowercased().contains(needle) ?? false)
                }
            }
            if kind != .bots {
                roster.searchRooms = allRooms.filter { item in
                    guard showHiddenInSearch || !item.room.hidden else { return false }
                    if !matchesRoomActivity(item.room, activity: activity) { return false }
                    if needle.isEmpty { return true }
                    return item.room.name.lowercased().contains(needle)
                        || item.room.search.lowercased().contains(needle)
                        || item.gatewayTitle.lowercased().contains(needle)
                }
            }
        }

        return roster
    }

    private static func matchesActivity(_ bot: Bot, activity: BotActivityFilter) -> Bool {
        activity.matches(bot)
    }

    private static func matchesRoomActivity(_ room: GroupRowModel, activity: BotActivityFilter, now: Date = Date()) -> Bool {
        switch activity {
        case .all: return true
        case .active: return room.running
        case .recent, .older:
            let recent = room.time.map { now.timeIntervalSince($0) <= BotsBar.recentWindow } ?? false
            return activity == .recent ? recent : !recent
        }
    }
}
