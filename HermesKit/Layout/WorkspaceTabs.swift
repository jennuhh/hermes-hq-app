import CoreGraphics
import Foundation

/// Pure state & persistence rules for browser-style workspace tabs on Mac:
/// - Opened sessions and bot chats append on the right and stay until explicitly closed (no auto-eviction cap).
/// - Tabs can be reordered by dragging or moving left/right, and their order persists per gateway across launches.
/// - Closing the active tab selects the neighboring tab (right if present, otherwise left; nil if last tab).
/// - Closing an inactive tab leaves the current view untouched.
/// - Open tabs persist per gateway account across app launches.
nonisolated public struct WorkspaceTabRecord: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case session
        case bot
    }

    public var kind: Kind
    public var profile: String
    public var id: String
    public var title: String
    /// [all-gateways] Gateway account owning this tab in unified All Gateways mode; nil in per-gateway mode.
    public var accountId: String?

    public init(kind: Kind, profile: String, id: String, title: String, accountId: String? = nil) {
        self.kind = kind
        self.profile = profile
        self.id = id
        self.title = title
        self.accountId = accountId
    }

    public var tabId: String {
        let base: String = switch kind {
        case .session: "session:\(profile):\(id)"
        case .bot: "bot:\(id)"
        }
        guard let accountId, !accountId.isEmpty else { return base }
        return "gw:\(accountId):\(base)"
    }
}

nonisolated public struct WorkspaceTabList: Equatable, Sendable {
    public private(set) var tabs: [WorkspaceTabRecord]

    public init(tabs: [WorkspaceTabRecord] = []) {
        self.tabs = tabs
    }

    /// Ensures `record` is present in the strip. If already open, updates its title in place without moving it;
    /// otherwise appends it on the right (stable spatial order, no cap).
    @discardableResult
    public mutating func open(_ record: WorkspaceTabRecord) -> Bool {
        if let idx = tabs.firstIndex(where: { $0.tabId == record.tabId }) {
            if !record.title.isEmpty, tabs[idx].title != record.title {
                tabs[idx].title = record.title
                return true
            }
            return false
        }
        tabs.append(record)
        return true
    }

    /// Updates title in place for an already-open tab. Returns true if changed.
    @discardableResult
    public mutating func updateTitle(tabId: String, title: String) -> Bool {
        guard !title.isEmpty, let idx = tabs.firstIndex(where: { $0.tabId == tabId }), tabs[idx].title != title else {
            return false
        }
        tabs[idx].title = title
        return true
    }

    /// Closes the tab with `tabId`. When closing the active tab, returns the adjacent tab to activate next
    /// (the tab that shifts into the same slot on the right, or the tab to its left if it was rightmost, or nil if empty).
    public mutating func close(tabId: String, activeTabId: String?) -> (removed: Bool, nextActive: WorkspaceTabRecord?) {
        guard let idx = tabs.firstIndex(where: { $0.tabId == tabId }) else {
            return (false, nil)
        }
        tabs.remove(at: idx)
        guard activeTabId == tabId else {
            return (true, nil)
        }
        guard !tabs.isEmpty else {
            return (true, nil)
        }
        let nextIdx = idx < tabs.count ? idx : tabs.count - 1
        return (true, tabs[nextIdx])
    }

    /// Closes every tab except `tabId`. Returns true if any tab was removed.
    @discardableResult
    public mutating func closeOthers(keeping tabId: String) -> Bool {
        let before = tabs.count
        tabs.removeAll { $0.tabId != tabId }
        return tabs.count != before
    }

    /// Closes every tab to the right of `tabId`. Returns true if any tab was removed.
    @discardableResult
    public mutating func closeToRight(of tabId: String) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.tabId == tabId }), idx + 1 < tabs.count else {
            return false
        }
        tabs.removeSubrange((idx + 1)...)
        return true
    }

    /// Closes all open tabs. Returns true if any tab was removed.
    @discardableResult
    public mutating func closeAll() -> Bool {
        guard !tabs.isEmpty else { return false }
        tabs.removeAll()
        return true
    }

    /// [all-gateways] Drops tabs whose `accountId` is no longer in `keepingAccounts`. Tabs with `accountId == nil` are kept.
    @discardableResult
    public mutating func prune(keepingAccounts validAccountIds: Set<String>) -> Bool {
        let before = tabs.count
        tabs.removeAll { record in
            guard let accountId = record.accountId, !accountId.isEmpty else { return false }
            return !validAccountIds.contains(accountId)
        }
        return tabs.count != before
    }

    /// Moves `tabId` to `targetIndex` (clamped to valid bounds). Returns true if the tab's position changed.
    @discardableResult
    public mutating func move(tabId: String, toIndex targetIndex: Int) -> Bool {
        guard let from = tabs.firstIndex(where: { $0.tabId == tabId }) else { return false }
        let to = max(0, min(targetIndex, tabs.count - 1))
        guard from != to else { return false }
        let moved = tabs.remove(at: from)
        tabs.insert(moved, at: to)
        return true
    }

    /// Moves `tabId` by `offset` slots (`-1` left, `+1` right). Returns true if the move stayed in bounds and changed order.
    @discardableResult
    public mutating func move(tabId: String, by offset: Int) -> Bool {
        guard offset != 0, let from = tabs.firstIndex(where: { $0.tabId == tabId }) else { return false }
        let to = from + offset
        guard tabs.indices.contains(to) else { return false }
        return move(tabId: tabId, toIndex: to)
    }

    /// Reorders existing tabs to match `tabIds` (ignoring unknown/duplicate ids and preserving any tabs not listed
    /// at the end in their current relative order). Returns true if the order changed.
    @discardableResult
    public mutating func reorder(tabIds: [String]) -> Bool {
        guard tabs.count > 1 else { return false }
        let byId = Dictionary(uniqueKeysWithValues: tabs.map { ($0.tabId, $0) })
        var seen = Set<String>()
        var next: [WorkspaceTabRecord] = []
        next.reserveCapacity(tabs.count)
        for id in tabIds where seen.insert(id).inserted {
            if let record = byId[id] { next.append(record) }
        }
        for record in tabs where !seen.contains(record.tabId) {
            next.append(record)
        }
        guard next != tabs else { return false }
        tabs = next
        return true
    }

    // MARK: - Drag-reorder geometry

    /// Total width occupied by `order` with `spacing` between adjacent tabs.
    public static func totalWidth(for order: [String], widths: [String: CGFloat], spacing: CGFloat) -> CGFloat {
        guard !order.isEmpty else { return 0 }
        let sum = order.reduce(CGFloat(0)) { $0 + (widths[$1] ?? 0) }
        return sum + spacing * CGFloat(order.count - 1)
    }

    /// Leading x-coordinate of each tab in strip coordinates for `order`.
    /// In right-to-left layout, logical index 0 sits at the rightmost edge and visual order runs reversed.
    public static func slotStarts(
        for order: [String],
        widths: [String: CGFloat],
        spacing: CGFloat,
        rightToLeft: Bool = false
    ) -> [String: CGFloat] {
        let visual = rightToLeft ? Array(order.reversed()) : order
        var starts: [String: CGFloat] = [:]
        starts.reserveCapacity(visual.count)
        var x: CGFloat = 0
        for id in visual {
            starts[id] = x
            x += (widths[id] ?? 0) + spacing
        }
        return starts
    }

    /// Clamps a dragged tab's leading edge so it stays inside `[0, totalWidth - draggedWidth]`.
    public static func clampedDragMinX(_ proposed: CGFloat, draggedWidth: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let maxX = max(0, totalWidth - draggedWidth)
        return min(maxX, max(0, proposed))
    }

    /// Returns the updated logical tab order while `draggedId` is positioned at `draggedMinX` (in visual strip x).
    /// A neighbor swaps as soon as the dragged tab's leading or trailing edge crosses that neighbor's midpoint;
    /// with non-negative `spacing`, this has natural hysteresis and never oscillates for variable tab widths.
    public static func reorderedDuringDrag(
        order: [String],
        draggedId: String,
        draggedMinX: CGFloat,
        widths: [String: CGFloat],
        spacing: CGFloat,
        rightToLeft: Bool = false
    ) -> [String] {
        guard order.count > 1, order.contains(draggedId) else { return order }
        var visual = rightToLeft ? Array(order.reversed()) : order
        let draggedWidth = widths[draggedId] ?? 0
        let leading = draggedMinX
        let trailing = draggedMinX + draggedWidth

        for _ in visual {
            guard let index = visual.firstIndex(of: draggedId) else { break }
            let starts = slotStarts(for: visual, widths: widths, spacing: spacing, rightToLeft: false)
            if index + 1 < visual.count {
                let nextId = visual[index + 1]
                let nextMid = (starts[nextId] ?? 0) + (widths[nextId] ?? 0) / 2
                if trailing > nextMid {
                    visual.swapAt(index, index + 1)
                    continue
                }
            }
            if index > 0 {
                let prevId = visual[index - 1]
                let prevMid = (starts[prevId] ?? 0) + (widths[prevId] ?? 0) / 2
                if leading < prevMid {
                    visual.swapAt(index, index - 1)
                    continue
                }
            }
            break
        }
        return rightToLeft ? Array(visual.reversed()) : visual
    }

    /// The slot Show Next Tab (`step` 1) or Show Previous Tab (`step` -1) lands on in a row of `count` tabs, the one at
    /// `active` being on show: the neighbour, wrapping round at either end as Safari's ⌃Tab does. With no tab on show
    /// (a page that has no tab of its own) the walk starts at the row's first tab, or its last going backwards. Nil
    /// when there is nowhere else to go: one tab or none, or no step.
    public static func cycledIndex(count: Int, active: Int?, step: Int) -> Int? {
        guard count > 0, step != 0 else { return nil }
        guard let active, (0..<count).contains(active) else { return step > 0 ? 0 : count - 1 }
        guard count > 1 else { return nil }
        let next = ((active + step) % count + count) % count
        return next == active ? nil : next
    }

    // MARK: - Persistence (per gateway & unified All Gateways)

    public static let storagePrefix = "HQMacWorkspaceTabs."
    public static let unifiedStorageKey = "HQMacWorkspaceTabs.all-gateways"

    public static func storageKey(for gatewayId: String?) -> String {
        let clean = (gatewayId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return storagePrefix + (clean.isEmpty ? "default" : clean)
    }

    public static func load(gatewayId: String?, defaults: UserDefaults = .standard) -> WorkspaceTabList {
        load(storageKey: storageKey(for: gatewayId), defaults: defaults)
    }

    public static func loadUnified(defaults: UserDefaults = .standard) -> WorkspaceTabList {
        load(storageKey: unifiedStorageKey, defaults: defaults)
    }

    private static func load(storageKey key: String, defaults: UserDefaults) -> WorkspaceTabList {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([WorkspaceTabRecord].self, from: data) else {
            return WorkspaceTabList()
        }
        // Deduplicate defensively while preserving order.
        var seen = Set<String>()
        let unique = decoded.filter { seen.insert($0.tabId).inserted }
        return WorkspaceTabList(tabs: unique)
    }

    public func save(gatewayId: String?, defaults: UserDefaults = .standard) {
        save(storageKey: Self.storageKey(for: gatewayId), defaults: defaults)
    }

    public func saveUnified(defaults: UserDefaults = .standard) {
        save(storageKey: Self.unifiedStorageKey, defaults: defaults)
    }

    private func save(storageKey key: String, defaults: UserDefaults) {
        if tabs.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(tabs) {
            defaults.set(data, forKey: key)
        }
    }
}
