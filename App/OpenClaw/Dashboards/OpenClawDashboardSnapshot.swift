// Decode the same board.get response for the gallery and the full board. A data-only
// session:report carries its content in props.blocks and usually has no live frame.
import Foundation

extension OpenClawDashboardsModel {
    struct BoardSnapshot {
        var revision: Int
        var tabs: [BoardTab]
        var widgets: [WidgetItem]
        var initialTabId: String
        var preview: GalleryPreview

        init(_ snapshot: JSONValue, sessionKey: String, agentId: String?) throws {
            guard let rawWidgets = snapshot["widgets"]?.array,
                  OpenClawDashboardsModel.matches(snapshot["sessionKey"], sessionKey: sessionKey, agentId: agentId) else {
                throw MenusError("OpenClaw didn’t return this dashboard. Try refreshing.")
            }
            revision = snapshot["revision"]?.int ?? 0
            let rawTabs = snapshot["tabs"]?.array ?? []
            let tabs = rawTabs.enumerated().compactMap { idx, tab -> BoardTab? in
                guard let id = RosterText.trimmed(tab["tabId"]) else { return nil }
                return BoardTab(tabId: id, title: RosterText.trimmed(tab["title"]) ?? id,
                                position: tab["position"]?.int ?? idx, chatDock: tab["chatDock"]?.string ?? "right")
            }.sorted { $0.position < $1.position }
            self.tabs = tabs
            let first = tabs.first?.tabId ?? ""
            let widgets = rawWidgets.enumerated().compactMap { idx, row -> WidgetItem? in
                guard let name = RosterText.trimmed(row["name"]) else { return nil }
                let declared = row["declared"]
                let state = row["grantState"]?.string ?? "none"
                let readable = state == "none" || state == "granted"
                return WidgetItem(
                    name: name,
                    tabId: RosterText.trimmed(row["tabId"]) ?? first,
                    title: RosterText.trimmed(row["title"]) ?? name,
                    contentKind: row["contentKind"]?.string ?? "html",
                    kindLabel: RosterText.trimmed(row["kindLabel"]),
                    pluginKind: RosterText.trimmed(row["pluginKind"]),
                    sizeW: row["sizeW"]?.int ?? 6,
                    sizeH: row["sizeH"]?.int ?? 4,
                    position: row["position"]?.int ?? idx,
                    grantState: state,
                    revision: max(1, row["revision"]?.int ?? 1),
                    instanceId: RosterText.trimmed(row["instanceId"]),
                    declaredSummary: (row["declaredSummary"]?.array ?? []).compactMap(\.string),
                    declaredTools: (declared?["tools"]?.array ?? []).compactMap(\.string),
                    declaredNetOrigins: (declared?["netOrigins"]?.array ?? []).compactMap(\.string),
                    frameUrl: readable ? RosterText.trimmed(row["frameUrl"]) : nil,
                    viewTicket: readable ? RosterText.trimmed(row["viewTicket"]) : nil,
                    viewTicketTtlMs: row["viewTicketTtlMs"]?.int,
                    viewGeneration: RosterText.trimmed(row["viewGeneration"]),
                    sandboxUrl: RosterText.trimmed(row["sandboxUrl"]),
                    sandboxOrigin: RosterText.trimmed(row["sandboxOrigin"]),
                    sandboxPort: row["sandboxPort"]?.int,
                    props: readable ? row["props"] : nil,
                    presentation: RosterText.trimmed(row["presentation"]),
                    heightMode: RosterText.trimmed(row["heightMode"])
                )
            }.sorted { $0.position < $1.position }
            self.widgets = widgets
            let readable = widgets.filter { $0.grantState == "none" || $0.grantState == "granted" }
            let populated = Set(widgets.map(\.tabId))
            let leadTab = tabs.first { populated.contains($0.tabId) } ?? tabs.first
            initialTabId = leadTab?.tabId ?? ""
            let visible = readable.filter { leadTab == nil || $0.tabId == leadTab?.tabId }
            preview = Self.preview(snapshot, visible: visible, widgetCount: widgets.count, tabCount: tabs.count)
        }

        private static func preview(_ snapshot: JSONValue, visible: [WidgetItem], widgetCount: Int, tabCount: Int) -> GalleryPreview {
            let lead = visible.first { !$0.blocks.isEmpty } ?? visible.first
            let title = RosterText.trimmed(snapshot["title"]) ?? lead?.title ?? ""
            var text = RosterText.trimmed(snapshot["description"])
            var summary: String?
            var stats: [GalleryPreview.Stat] = []
            var bars: [Double] = []
            for widget in visible {
                for raw in widget.blocks.prefix(24) {
                    guard let block = OpenClawReportBlock.decode(raw) else { continue }
                    switch block {
                    case .text(let words): text = text ?? words
                    case .metrics(let items):
                        for item in items where stats.count < 2 {
                            stats.append(.init(label: item.label, value: item.value))
                        }
                    case .chart(let points, _):
                        if bars.isEmpty {
                            bars = points.suffix(12).map(\.value)
                            if let point = points.last, summary == nil {
                                let name = RosterText.trimmed(raw["title"])
                                let value = point.value.formatted(.number.precision(.significantDigits(1...15)))
                                let description = "\(point.label) · \(value)"
                                summary = name.flatMap { $0 == title ? nil : "\($0) · \(description)" } ?? description
                            }
                        }
                    case .list(let entries), .links(let entries):
                        if let first = entries.first {
                            summary = summary ?? [first.label, first.detail].compactMap { $0 }.joined(separator: " · ")
                        }
                    case .table(_, let rows):
                        if let first = rows.first {
                            let cells = first.filter { !$0.isEmpty }.prefix(4)
                            if !cells.isEmpty { summary = summary ?? cells.joined(separator: " · ") }
                        }
                    }
                }
            }
            return GalleryPreview(title: title, text: text ?? summary ?? "", widgetCount: widgetCount,
                                  tabCount: tabCount, stats: stats, bars: bars)
        }
    }

    /// OpenClaw scopes an unqualified session key to its agent when projecting board and progress events.
    static func matches(_ value: JSONValue?, sessionKey: String, agentId: String?) -> Bool {
        guard let key = RosterText.trimmed(value) else { return true }
        if key == sessionKey { return true }
        guard let agentId else { return false }
        return OpenClawTranslation.canonicalSessionKey(agentId: agentId, mainKey: key)
            == OpenClawTranslation.canonicalSessionKey(agentId: agentId, mainKey: sessionKey)
    }
}

extension OpenClawDashboardsModel.DashboardSession {
    static func parse(_ row: JSONValue, defaultAgentId: String) -> Self? {
        guard row["hasBoard"]?.bool != false,
              let key = RosterText.trimmed(row["key"]) ?? RosterText.trimmed(row["sessionKey"]) else { return nil }
        let agent = RosterText.trimmed(row["agentId"]) ?? OpenClawTranslation.agentId(fromSessionKey: key, fallback: defaultAgentId)
        let actors = [row["createdActor"], row["owner"]?["actor"]]
        let author = actors.lazy.compactMap { actor in
            RosterText.trimmed(actor?["label"]) ?? RosterText.trimmed(actor?["id"]) ?? RosterText.trimmed(actor)
        }.first ?? agent
        let titles = ["customName", "label", "displayName", "derivedTitle", "subject", "title"]
        let title = titles.lazy.compactMap { RosterText.trimmed(row[$0]) }.first { $0 != key }
        let updated = OpenClawTranslation.unixSeconds(row["updatedAt"] ?? row["lastActivityAt"]) ?? 0
        let status = OpenClawTranslation.isRunningRow(row) ? "running" : row["status"]?.string?.lowercased() ?? "idle"
        let archived = row["archived"]?.bool == true || row["isArchived"]?.bool == true ||
            status == "archived" || (row["archivedAt"]?.double ?? 0) > 0
        return Self(sessionKey: key, title: title ?? OpenClawWorkspaceParser.fallbackDisplayName(forKey: key),
                    agentId: agent, author: author, status: status, updatedAtMs: updated * 1000, archived: archived,
                    lastMessagePreview: RosterText.trimmed(row["lastMessagePreview"]) ?? "")
    }
}
