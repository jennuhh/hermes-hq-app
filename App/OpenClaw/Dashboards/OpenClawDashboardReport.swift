// OpenClaw's session:report is data, separate from the ticketed HTML widget host.
// Keep the ordered rows and labels, including repeated labels and blank table cells.
import Charts
import SwiftUI

nonisolated enum OpenClawReportBlock: Equatable {
    struct Metric: Equatable {
        var label: String
        var value: String
        var detail: String?
    }

    struct Point: Equatable {
        var label: String
        var value: Double
    }

    struct Entry: Equatable {
        var label: String
        var detail: String?
        var url: URL?
    }

    case text(String)
    case metrics([Metric])
    case table(columns: [String], rows: [[String]])
    case chart([Point], line: Bool)
    case links([Entry])
    case list([Entry])

    static func webURL(_ raw: String?, website: Bool = false) -> URL? {
        guard let raw, raw.utf8.count <= 2048,
              OpenClawDashboardsSupport.isAllowedExternalWidgetLink(raw),
              let url = URL(string: raw), url.host?.isEmpty == false, url.user == nil, url.password == nil,
              !website || url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    private static func scalar(_ value: JSONValue?) -> String? {
        if let text = value?.string { return text }
        guard let n = value?.double, n.isFinite else { return nil }
        return n.formatted(.number.precision(.significantDigits(1...15)))
    }

    static func decode(_ block: JSONValue) -> Self? {
        guard let kind = block["type"]?.string else { return nil }
        switch kind {
        case "text":
            guard let text = RosterText.trimmed(block["text"]) else { return nil }
            return .text(text)
        case "metrics", "stat", "metric", "kpi", "number":
            let items = kind == "metrics" ? (block["items"]?.array ?? []) : [block]
            let metrics = items.prefix(8).compactMap { item -> Metric? in
                guard let label = RosterText.trimmed(item["label"]) ?? RosterText.trimmed(item["title"]),
                      let value = scalar(item["value"]), !value.isEmpty else { return nil }
                return Metric(label: label, value: value, detail: RosterText.trimmed(item["detail"]))
            }
            return metrics.isEmpty ? nil : .metrics(metrics)
        case "chart":
            let points = (block["points"]?.array ?? []).prefix(40).compactMap { item -> Point? in
                guard let label = RosterText.trimmed(item["label"]), let n = item["value"]?.double,
                      n.isFinite, abs(n) <= 9_007_199_254_740_991 else { return nil }
                return Point(label: label, value: n)
            }
            return points.isEmpty ? nil : .chart(points, line: block["style"]?.string == "line")
        case "table":
            guard let names = block["columns"]?.array, (1...8).contains(names.count),
                  let data = block["rows"]?.array else { return nil }
            let columns = names.compactMap { RosterText.trimmed($0) }
            guard columns.count == names.count else { return nil }
            let rows = data.prefix(40).compactMap { row -> [String]? in
                guard let cells = row.array else { return nil }
                return columns.indices.map { cells.indices.contains($0) ? scalar(cells[$0]) ?? "" : "" }
            }
            return .table(columns: columns, rows: rows)
        case "links", "list":
            let items = (block["items"]?.array ?? []).prefix(20).compactMap { item -> Entry? in
                guard let label = RosterText.trimmed(item["label"]) ?? RosterText.trimmed(item) else { return nil }
                let url = kind == "links" ? webURL(item["url"]?.string) : nil
                return Entry(label: label, detail: RosterText.trimmed(item["detail"]), url: url)
            }
            guard !items.isEmpty else { return nil }
            return kind == "links" ? .links(items) : .list(items)
        default:
            return nil
        }
    }
}

struct OpenClawDashboardReport: View {
    let title: String
    let blocks: [JSONValue]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            ForEach(blocks.prefix(24).indices, id: \.self) { index in
                let raw = blocks[index]
                VStack(alignment: .leading, spacing: dp(8)) {
                    if let heading = RosterText.trimmed(raw["title"]), heading != title,
                       !["stat", "metric", "number", "kpi"].contains(raw["type"]?.string ?? "") {
                        Text(heading)
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let block = OpenClawReportBlock.decode(raw) {
                        content(block)
                    } else {
                        OCHint("This part of the report isn’t available in HQ.")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color.hqLabel)
        .font(Font.hq(.subheadline))
    }

    @ViewBuilder private func content(_ block: OpenClawReportBlock) -> some View {
        switch block {
        case .text(let text):
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .metrics(let metrics):
            let size: GridItem.Size = typeSize.isAccessibilitySize || metrics.count == 1
                ? .flexible() : .adaptive(minimum: dp(132))
            LazyVGrid(columns: [GridItem(size, spacing: dp(8), alignment: .top)], spacing: dp(8)) {
                ForEach(metrics.indices, id: \.self) { index in
                    let item = metrics[index]
                    VStack(alignment: .leading, spacing: dp(4)) {
                        Text(item.label).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                        Text(item.value).font(Font.hq(.title3, weight: .semibold)).monospacedDigit()
                        if let detail = item.detail { OCHint(detail) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(dp(12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .ocCardBack(.control, fill: OCColor.inset)
                    .accessibilityElement(children: .combine)
                }
            }
        case let .table(columns, rows):
            ReportTable(columns: columns, rows: rows)
        case let .chart(points, line):
            ReportChart(points: points, line: line)
        case .links(let entries), .list(let entries):
            ForEach(entries.indices, id: \.self) { index in
                let entry = entries[index]
                if index > 0 { OCDivider() }
                if let url = entry.url {
                    Button { OpenClawWebSurfacePolicy.openExternalLink(url) } label: {
                        HStack(spacing: dp(8)) {
                            entryLabel(entry)
                            Image(systemName: "arrow.up.right").accessibilityHidden(true)
                        }
                        .foregroundStyle(OCColor.accentText)
                        .frame(minHeight: dp(DeviceWord.isMac ? 28 : 44))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    entryLabel(entry)
                }
            }
        }
    }

    private func entryLabel(_ entry: OpenClawReportBlock.Entry) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(entry.label)
            if let detail = entry.detail { OCHint(detail) }
            if let host = entry.url?.host { OCHint(host) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Use a single grid for header and data. Wide tables can pan as a unit instead of truncating cells.
private struct ReportTable: View {
    let columns: [String]
    let rows: [[String]]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid
            ScrollView(.horizontal) { grid }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        if rows.isEmpty { OCHint("No rows to display.") }
    }

    private var grid: some View {
        Grid(alignment: .topLeading, horizontalSpacing: dp(16), verticalSpacing: dp(10)) {
            GridRow {
                ForEach(columns.indices, id: \.self) { col in
                    Text(columns[col])
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: dp(210), alignment: .leading)
                }
            }
            ForEach(rows.indices, id: \.self) { index in
                OCDivider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(columns.indices, id: \.self) { col in
                        let cell = rows[index][col]
                        Text(cell.isEmpty ? "—" : cell)
                            .font(Font.hq(.footnote)).monospacedDigit()
                            .frame(maxWidth: dp(210), alignment: .leading)
                            .accessibilityLabel("\(columns[col]), \(cell.isEmpty ? "Empty" : cell)")
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
    }
}

/// Index the marks by position. Grouping by a label such as "Mon" would merge different weeks.
private struct ReportChart: View {
    let points: [OpenClawReportBlock.Point]
    let line: Bool

    var body: some View {
        Chart(points.indices, id: \.self) { index in
            let point = points[index]
            if line {
                LineMark(x: .value("Position", index), y: .value("Value", point.value))
                    .symbol(.circle)
                    .accessibilityLabel(point.label)
                    .accessibilityValue(point.value.formatted())
            } else {
                BarMark(x: .value("Position", index), y: .value("Value", point.value))
                    .cornerRadius(dp(4))
                    .accessibilityLabel(point.label)
                    .accessibilityValue(point.value.formatted())
            }
        }
        .foregroundStyle(OCColor.accent)
        .chartXScale(domain: -0.5...(Double(points.count) - 0.5))
        .chartXAxis {
            AxisMarks(values: Array(points.indices)) { mark in
                if let i = mark.as(Int.self), points.indices.contains(i) {
                    AxisValueLabel(centered: false, anchor: .top) { Text(points[i].label).font(Font.hq(.caption2)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(OCColor.divider)
                AxisValueLabel().font(Font.hq(.caption2))
            }
        }
        .frame(height: dp(164))
        DisclosureGroup("Chart values") {
            ForEach(points.indices, id: \.self) { i in
                LabeledContent(points[i].label, value: points[i].value.formatted(.number.precision(.significantDigits(1...17))))
                    .monospacedDigit()
                    .padding(.vertical, dp(4))
            }
        }
        .font(OCLook.rowNote)
    }
}
