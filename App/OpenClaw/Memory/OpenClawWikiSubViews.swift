// Wiki sub-tabs (Pages, Insights, Search, Vault), the wiki page reader with pagination, and the memory search file
// preview with line highlighting. [openclaw-look] Laid out once from the look kit's pieces; the small pieces the
// Memory pages share (section head with its help line, callout, line-numbered text) live here too.

import SwiftUI

// MARK: - Pieces the Memory pages share

@MainActor enum OCMemoryText {
    /// "1 claim" / "4 claims".
    static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number.formatted()) \(number == 1 ? one : many)"
    }

    private static func date(_ raw: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: raw) { return date }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: raw)
    }

    /// "6 hr. ago" from the gateway's timestamp; the gateway's own words when it is not a timestamp.
    static func ago(_ raw: String) -> String {
        guard let date = date(raw) else { return raw }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// "Dec 6" from the gateway's timestamp.
    static func day(_ raw: String) -> String {
        guard let date = date(raw) else { return raw }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// The text with the query's words in the accent.
    static func tinted(_ text: String, query: String) -> AttributedString {
        let words = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 1 }
        var marks: [Range<String.Index>] = []
        for word in words {
            var from = text.startIndex
            while from < text.endIndex,
                  let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                marks.append(range)
                from = range.upperBound
            }
        }
        marks.sort { $0.lowerBound < $1.lowerBound }
        var out = AttributedString()
        var cursor = text.startIndex
        for range in marks where range.lowerBound >= cursor {
            out.append(AttributedString(String(text[cursor..<range.lowerBound])))
            var piece = AttributedString(String(text[range]))
            piece.swiftUI.foregroundColor = OCColor.accentText
            out.append(piece)
            cursor = range.upperBound
        }
        out.append(AttributedString(String(text[cursor...])))
        return out
    }

    /// Facts joined by a middle dot, the last ones in a warning colour ("4 claims · 1 open question · 1 contradiction").
    static func facts(_ plain: [String], warning: [String] = []) -> AttributedString {
        var out = AttributedString(plain.joined(separator: " · "))
        for item in warning {
            if !out.characters.isEmpty { out.append(AttributedString(" · ")) }
            var piece = AttributedString(item)
            piece.swiftUI.foregroundColor = Color.hqOrange
            out.append(piece)
        }
        return out
    }
}

/// Opening and closing a folding row: the kit's fold motion, none when Reduce Motion is on.
@MainActor enum OCMemoryMotion {
    static func fold(_ change: () -> Void) {
        if HQMotion.reduced { change() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { change() } }
    }
}

/// The page's head with the web's intro line and its "Learn more" link.
struct OCMemoryPageHead<Actions: View>: View {
    var title: String
    var intro: String
    var link: String
    @ViewBuilder var actions: Actions

    /// Built as a plain String first: a key made from an interpolated literal formats the link after Markdown is
    /// read, so "Learn more" would not be a link.
    private var markdown: String { intro + " [Learn more](" + link + ")" }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCPageHead(title: title, subtitle: nil) { actions }
            Text(LocalizedStringKey(markdown))
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A named section whose help line sits under the name, above the card (the web's Memory pages).
struct OCMemorySection<Trailing: View, Content: View>: View {
    var title: String
    var count: Int?
    var help: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(_ title: String, count: Int? = nil, help: String? = nil,
         @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.help = help
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    OCLabel(title, count: count)
                    Spacer(minLength: 0)
                    trailing
                }
                if let help { OCHint(help) }
            }
            // The name lines up with the page title and the cards' edge in both looks (the Native sheets: "Dreaming status"
            // sits on the card's edge; a 16 pt Native inset left the left edges ragged under the title).
            .padding(.horizontal, dp(OCLook.on ? 2 : 0))
            content
        }
    }
}

extension OCMemorySection where Trailing == EmptyView {
    init(_ title: String, count: Int? = nil, help: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, count: count, help: help, trailing: { EmptyView() }, content: content)
    }
}

/// A tinted card that stands in for content: an icon, a title, a grey line, and the ways forward.
struct OCMemoryCallout<Buttons: View>: View {
    var title: String
    var text: String?
    var tone: OCTone
    var systemImage: String
    var working = false
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .top, spacing: dp(10)) {
                if working {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(Font.hq(.body))
                        .foregroundStyle(tone.color)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(title)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    if let text, !text.isEmpty {
                        Text(text)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            OCChipFlow { buttons }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(.card, fill: tone == .neutral ? nil : tone.color.opacity(0.1))
    }
}

/// Text in the code face with its line numbers; the lines in `highlight` are tinted.
struct OCMemoryLineList: View {
    var lines: [String]
    var firstNumber: Int
    var highlight: ClosedRange<Int>?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
                let number = firstNumber + offset
                let marked = highlight?.contains(number) == true
                HStack(alignment: .top, spacing: dp(8)) {
                    Text("\(number)")
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(marked ? OCColor.accentText : Color.hqLabel3)
                        .frame(width: dp(36), alignment: .trailing)
                        .accessibilityHidden(true)
                    Text(line.isEmpty ? " " : line)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(.vertical, dp(1))
                .padding(.horizontal, dp(4))
                .background(marked ? OCColor.accent.opacity(0.18) : Color.clear)
            }
        }
        .padding(.vertical, dp(8))
        .padding(.horizontal, dp(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(.control, fill: OCColor.inset)
    }
}

/// Rows in one card, or in two cards side by side in a wide pane.
struct OCMemoryRowColumns<Item: Identifiable, Row: View>: View {
    var items: [Item]
    var two: Bool
    @ViewBuilder var row: (Item) -> Row

    var body: some View {
        if two && items.count > 1 {
            let half = (items.count + 1) / 2
            HStack(alignment: .top, spacing: dp(16)) {
                OCRows { ForEach(Array(items.prefix(half))) { row($0) } }
                OCRows { ForEach(Array(items.dropFirst(half))) { row($0) } }
            }
        } else {
            OCRows { ForEach(items) { row($0) } }
        }
    }
}

/// A row's room for a view that lays out its own inside.
private struct OCMemoryRowRoom: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
}

extension View {
    func ocMemoryRowRoom() -> some View { modifier(OCMemoryRowRoom()) }
}

// MARK: - Wiki tab

struct OpenClawWikiTabSections: View {
    @Bindable var model: OpenClawMemoryWikiModel
    /// A wide pane (Mac, iPad): the Refresh button sits beside the views' switch.
    var wide: Bool
    /// Room for two cards of rows side by side.
    var twoColumns: Bool

    var body: some View {
        switch model.wikiAvailability {
        case .pluginDisabled:
            OCMemoryCallout(
                title: "Memory Wiki is not enabled",
                text: "Enable the memory-wiki plugin on your OpenClaw gateway to synthesize and browse wiki pages.",
                tone: .neutral, systemImage: "book.closed"
            ) {
                if model.isAdmin {
                    Button(model.busy ? "Enabling…" : "Enable Memory Wiki") {
                        Task { await model.setPluginEnabled(pluginId: "memory-wiki", enabled: true) }
                    }
                    .ocButton(.primary)
                    .disabled(model.busy)
                }
            }

        case .rebuilding(let waitMs, let attempt):
            OCMemoryCallout(
                title: "Wiki dashboard is rebuilding…",
                text: "Retrying automatically (attempt \(attempt), \(waitMs) ms)…",
                tone: .neutral, systemImage: "arrow.triangle.2.circlepath", working: true
            ) {
                Button("Retry Now") { Task { await model.loadWikiOverview(rebuildAttempt: 0) } }
                    .ocButton()
            }

        case .failed(let message):
            OCMemoryCallout(title: "Memory Wiki unavailable", text: message, tone: .bad,
                            systemImage: "exclamationmark.triangle.fill") {
                Button("Retry") { Task { await model.loadWikiOverview() } }
                    .ocButton()
                    .disabled(model.busy)
                if model.canWriteWiki {
                    Button("Init Vault") { Task { await model.runWikiAction("wiki.init", label: "Initialize Vault") } }
                        .ocButton()
                        .disabled(model.busy)
                }
                Button("Doctor") { Task { await model.runWikiAction("wiki.doctor", label: "Wiki Doctor") } }
                    .ocButton()
                    .disabled(model.busy)
            }
            if !model.wikiDoctorFixes.isEmpty { doctorSuggestions }

        case .compileRequired(let message):
            OCMemoryCallout(title: "Vault needs compilation", text: message, tone: .warn, systemImage: "hammer.fill") {
                Button(model.busy ? "Compiling…" : "Compile Vault Now") {
                    Task { await model.runWikiAction("wiki.compile", label: "Compile Vault") }
                }
                .ocButton(.primary)
                .disabled(model.busy || !model.canWriteWiki)
            }
            wikiViews

        case .idle, .loading, .ready:
            wikiViews
        }
    }

    // MARK: The four views

    @ViewBuilder private var wikiViews: some View {
        HStack(spacing: dp(8)) {
            OCSeg("Wiki section",
                  options: OpenClawMemoryWikiModel.WikiSubTab.allCases.map { ($0.rawValue, $0) },
                  selection: $model.wikiSubTab)
            Spacer(minLength: 0)
            if wide { refreshButton }
        }
        .onChange(of: model.wikiSubTab) { _, next in
            if next == .insights, model.wikiInsightClusters.isEmpty {
                Task { await model.loadWikiInsights() }
            } else if next == .tools, model.wikiStatus == nil {
                Task { await model.loadWikiTools() }
            }
        }

        switch model.wikiSubTab {
        case .overview: pagesView
        case .insights: insightsView
        case .search: wikiSearchView
        case .tools: vaultView
        }
    }

    @ViewBuilder private var refreshButton: some View {
        switch model.wikiSubTab {
        case .insights:
            Button(model.loadingInsights ? "Refreshing…" : "Refresh Insights") { Task { await model.loadWikiInsights() } }
                .ocButton()
                .disabled(model.loadingInsights)
        case .tools:
            Button("Refresh") { Task { await model.loadWikiTools() } }
                .ocButton()
                .disabled(model.busy)
        case .overview, .search:
            Button("Refresh") { Task { await model.loadWikiOverview() } }
                .ocButton()
                .disabled(model.wikiAvailability == .loading)
        }
    }

    private func loadingCard(_ text: String) -> some View {
        OCCard {
            HStack(spacing: dp(10)) {
                ProgressView().controlSize(.small)
                Text(text).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            }
        }
    }

    private func bullets(_ name: String, mark: String, lines: [String], tone: OCTone = .neutral) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            Text(name)
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(tone == .neutral ? Color.hqLabel2 : tone.color)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text("\(mark) \(line)")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(tone == .neutral ? Color.hqLabel : tone.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func foldMark(_ open: Bool) -> some View {
        Image(systemName: "chevron.right")
            .font(Font.hq(.footnote, weight: .semibold))
            .foregroundStyle(Color.hqLabel3)
            .rotationEffect(.degrees(open ? 90 : 0))
            .accessibilityHidden(true)
    }

    // MARK: Pages (`wiki.overview`)

    @ViewBuilder private var pagesView: some View {
        OCHint("This is the compiled memory wiki surface the system can search and reason over; use it to inspect actual memory pages, claims, open questions, and contradictions rather than raw imported source chats.")

        if model.wikiAvailability == .loading && model.wikiOverview == nil {
            loadingCard("Loading wiki pages…")
        } else if let overview = model.wikiOverview {
            if overview.totalPages == 0 && overview.clusters.isEmpty {
                OCCard {
                    OCEmpty("Memory wiki is not populated yet",
                            message: "Compile the vault or import memory to fill it.", systemImage: "book.closed")
                }
            } else {
                pagesSummary(overview)
                pagesList(overview)
            }
        }
    }

    @ViewBuilder private func pagesSummary(_ overview: OpenClawMemoryWikiModel.WikiOverviewData) -> some View {
        OCGrid(minimum: 150) {
            OCStat("Pages", value: overview.totalPages.formatted())
            OCStat("Claims", value: overview.totalClaims.formatted())
            OCStat("Open questions", value: overview.totalQuestions.formatted())
            OCStat("Contradictions", value: overview.totalContradictions.formatted(),
                   tone: overview.totalContradictions > 0 ? .warn : .neutral)
        }
        if overview.truncated {
            OCNotice("The gateway sent only part of the wiki. Some pages are not listed.", tone: .warn)
        }
        if overview.clusters.isEmpty {
            if !overview.pageCounts.isEmpty {
                OCChipFlow {
                    ForEach(Array(overview.pageCounts.enumerated()), id: \.offset) { _, entry in
                        OCChip("\(entry.label) · \(entry.count.formatted())")
                    }
                }
            }
        } else {
            OCChipFlow {
                ForEach(overview.clusters) { cluster in
                    let chosen = cluster.key == activePagesCluster(overview)?.key
                    Button {
                        model.selectedWikiClusterKey = cluster.key
                    } label: {
                        OCChip("\(cluster.label) · \(cluster.itemCount.formatted())", tone: chosen ? .accent : .neutral)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }

    private func activePagesCluster(_ overview: OpenClawMemoryWikiModel.WikiOverviewData) -> OpenClawMemoryWikiModel.WikiCluster? {
        overview.clusters.first(where: { $0.key == model.selectedWikiClusterKey }) ?? overview.clusters.first
    }

    @ViewBuilder private func pagesList(_ overview: OpenClawMemoryWikiModel.WikiOverviewData) -> some View {
        if let cluster = activePagesCluster(overview) {
            OCMemorySection(cluster.label, count: cluster.itemCount) {
                if cluster.items.isEmpty {
                    OCCard { OCHint("No pages of this kind yet.") }
                } else {
                    OCMemoryRowColumns(items: cluster.items, two: twoColumns) { item in
                        wikiItemRow(item)
                    }
                }
            }
        }
    }

    private func wikiItemFacts(_ item: OpenClawMemoryWikiModel.WikiItem) -> AttributedString {
        var plain: [String] = []
        if item.claimCount > 0 { plain.append(OCMemoryText.count(item.claimCount, "claim", "claims")) }
        if item.questionCount > 0 { plain.append(OCMemoryText.count(item.questionCount, "open question", "open questions")) }
        let warning = item.contradictionCount > 0
            ? [OCMemoryText.count(item.contradictionCount, "contradiction", "contradictions")] : []
        return OCMemoryText.facts(plain, warning: warning)
    }

    private func wikiItemRow(_ item: OpenClawMemoryWikiModel.WikiItem) -> some View {
        let open = model.expandedWikiItemPaths.contains(item.pagePath)
        let facts = wikiItemFacts(item)
        let place = [item.pagePath, item.updatedAt.map { "updated \(OCMemoryText.ago($0))" }].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: dp(8)) {
            Button {
                OCMemoryMotion.fold { if open { model.expandedWikiItemPaths.remove(item.pagePath) } else { model.expandedWikiItemPaths.insert(item.pagePath) } }
            } label: {
                HStack(alignment: .top, spacing: dp(10)) {
                    VStack(alignment: .leading, spacing: dp(4)) {
                        HStack(spacing: dp(8)) {
                            Text(item.title).font(OCLook.rowTitle.weight(.medium)).foregroundStyle(Color.hqLabel)
                                .multilineTextAlignment(.leading)
                            OCChip(item.kind.lowercased())
                        }
                        if !facts.characters.isEmpty {
                            Text(facts).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                        Text(place)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel3)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    foldMark(open)
                }
                .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityValue(open ? "Open" : "Closed")

            if open {
                if let snippet = item.snippet, !snippet.isEmpty {
                    Text(snippet).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !item.claims.isEmpty { bullets("Claims", mark: "•", lines: Array(item.claims.prefix(6))) }
                if !item.questions.isEmpty { bullets("Open questions", mark: "?", lines: Array(item.questions.prefix(6))) }
                if !item.contradictions.isEmpty {
                    bullets("Contradictions", mark: "!", lines: Array(item.contradictions.prefix(6)), tone: .warn)
                }
                Button("Open wiki page") {
                    Task { await model.openWikiPage(lookup: item.pagePath, fallbackTitle: item.title) }
                }
                .ocButton()
                .disabled(model.busy)
            }
        }
        .ocMemoryRowRoom()
    }

    // MARK: Insights (`wiki.importInsights`)

    @ViewBuilder private var insightsView: some View {
        OCHint("These are imported insights clustered from external history; use them to review what imports surfaced before any of it graduates into durable memory.")

        if model.loadingInsights && model.wikiInsightClusters.isEmpty {
            loadingCard("Loading imported insights…")
        } else if model.wikiInsightClusters.isEmpty {
            OCCard {
                OCEmpty("No imported insights yet",
                        message: "Insights show up after a chat export is imported into the wiki.",
                        systemImage: "tray") {
                    Button("Refresh Insights") { Task { await model.loadWikiInsights() } }
                        .ocButton()
                }
            }
        } else {
            let active = model.wikiInsightClusters.first(where: { $0.key == model.selectedInsightClusterKey })
                ?? model.wikiInsightClusters.first
            OCChipFlow {
                ForEach(model.wikiInsightClusters) { cluster in
                    let chosen = cluster.key == active?.key
                    Button {
                        model.selectedInsightClusterKey = cluster.key
                    } label: {
                        OCChip("\(cluster.label) (\(cluster.itemCount.formatted()))", tone: chosen ? .accent : .neutral)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            if let note = insightsNote(active) {
                OCNotice(note, tone: .warn)
            }
            if let active {
                OCMemoryRowColumns(items: active.items, two: twoColumns) { item in
                    insightRow(item)
                }
            }
        }
    }

    /// One amber line: digests held back for review, and a list the gateway cut short.
    private func insightsNote(_ cluster: OpenClawMemoryWikiModel.WikiInsightCluster?) -> String? {
        var parts: [String] = []
        if let cluster, cluster.withheldCount > 0 {
            parts.append(cluster.withheldCount == 1
                ? "1 digest was withheld pending review."
                : "\(cluster.withheldCount.formatted()) digests were withheld pending review.")
        }
        if let cluster, cluster.itemCount > cluster.items.count {
            parts.append("Showing the newest \(cluster.items.count.formatted()) of \(cluster.itemCount.formatted()) items.")
        } else if model.wikiInsightsTruncated {
            parts.append("Showing the newest items only.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func insightRisk(_ item: OpenClawMemoryWikiModel.WikiInsightItem) -> (text: String, tone: OCTone) {
        if item.digestStatus == "withheld" { return ("needs review", .warn) }
        switch item.riskLevel.lowercased() {
        case "high": return ("high risk", .bad)
        case "medium": return ("medium risk", .warn)
        case "low": return ("low risk", .ok)
        default: return ("\(item.riskLevel.lowercased()) risk", .neutral)
        }
    }

    private func insightRow(_ item: OpenClawMemoryWikiModel.WikiInsightItem) -> some View {
        let open = model.expandedInsightPaths.contains(item.pagePath)
        let risk = insightRisk(item)
        let total = item.userMessages + item.assistantMessages
        let useful = Array((item.preferenceSignals + item.candidateSignals).prefix(8))
        let corrections = Array(item.correctionSignals.prefix(4))
        return VStack(alignment: .leading, spacing: dp(8)) {
            Button {
                OCMemoryMotion.fold { if open { model.expandedInsightPaths.remove(item.pagePath) } else { model.expandedInsightPaths.insert(item.pagePath) } }
            } label: {
                HStack(alignment: .top, spacing: dp(10)) {
                    VStack(alignment: .leading, spacing: dp(4)) {
                        HStack(spacing: dp(8)) {
                            Text(item.title).font(OCLook.rowTitle.weight(.medium)).foregroundStyle(Color.hqLabel)
                                .multilineTextAlignment(.leading)
                            OCChip(risk.text, tone: risk.tone)
                        }
                        Text("\(OCMemoryText.count(total, "message", "messages")) · \(item.userMessages.formatted()) user · \(item.assistantMessages.formatted()) assistant")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                        if !item.summary.isEmpty {
                            Text(item.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                .multilineTextAlignment(.leading)
                                .lineLimit(open ? nil : 2)
                        }
                    }
                    Spacer(minLength: 0)
                    foldMark(open)
                }
                .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityValue(open ? "Open" : "Closed")

            if open {
                bullets("Potentially useful signals", mark: "★", lines: useful.isEmpty ? ["None found."] : useful)
                bullets("Corrections or revisions", mark: "↺", lines: corrections.isEmpty ? ["None found."] : corrections)
                if item.firstUserLine != nil || item.lastUserLine != nil {
                    VStack(alignment: .leading, spacing: dp(4)) {
                        Text("Import details").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqLabel2)
                        if let first = item.firstUserLine {
                            Text("Started with: “\(first)”").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let last = item.lastUserLine {
                            Text("Ended on: “\(last)”").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Button("Open source page") {
                    Task { await model.openWikiPage(lookup: item.pagePath, fallbackTitle: item.title) }
                }
                .ocButton()
                .disabled(model.busy)
            }
        }
        .ocMemoryRowRoom()
    }

    // MARK: Search (`wiki.search`)

    @ViewBuilder private var wikiSearchView: some View {
        HStack(spacing: dp(8)) {
            OCSearchField("Search the wiki", text: $model.wikiQuery)
                .submitLabel(.search)
                .onSubmit { Task { await model.runWikiSearch() } }
            Button(model.busy ? "Searching…" : "Search") { Task { await model.runWikiSearch() } }
                .ocButton(.primary)
                .disabled(model.busy)
        }

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: dp(16)) {
                corpusPicker
                backendPicker
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: dp(10)) {
                corpusPicker
                backendPicker
            }
        }

        OCMemorySection("Wiki search results", count: model.wikiSearchHits.isEmpty ? nil : model.wikiSearchHits.count) {
            if model.wikiSearchHits.isEmpty {
                OCCard {
                    Text("Search pages, claims, and sources inside Memory Wiki.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                }
            } else {
                OCRows {
                    ForEach(model.wikiSearchHits) { hit in
                        Button {
                            Task { await model.openWikiPage(lookup: hit.lookup, fallbackTitle: hit.title) }
                        } label: {
                            wikiHitRow(hit)
                        }
                        .ocPress()
                        .disabled(model.busy)
                    }
                }
            }
        }
    }

    private var corpusPicker: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCHint("Corpus")
            OCSeg("Corpus", options: [("Wiki", "wiki"), ("Memory", "memory"), ("All", "all")], selection: $model.wikiSearchCorpus)
        }
    }

    private var backendPicker: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCHint("Backend")
            OCSeg("Backend", options: [("Shared", "shared"), ("Local", "local")], selection: $model.wikiSearchBackend)
        }
    }

    private func wikiHitRow(_ hit: OpenClawMemoryWikiModel.WikiSearchHit) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(hit.title).font(OCLook.rowTitle.weight(.medium)).foregroundStyle(Color.hqLabel)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text("\(hit.corpus) · \(hit.kind)")
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
            }
            if !hit.snippet.isEmpty {
                Text(OCMemoryText.tinted(hit.snippet, query: model.wikiQuery))
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
            }
            if let provenance = hit.provenanceLabel {
                Text(provenance).font(Font.hq(.caption)).foregroundStyle(OCColor.accentText)
            }
        }
        .ocMemoryRowRoom()
    }

    // MARK: Vault (`wiki.status`, `doctor`, `compile`, `lint`, `bridge.import`, `importRuns`)

    @ViewBuilder private var vaultView: some View {
        if let status = model.wikiStatus {
            OCMemorySection("Vault status") {
                OCRows {
                    OCRow("Vault scope", value: status.vaultScope)
                    OCRow("Vault mode", value: status.vaultMode)
                    OCRow("Render mode", value: status.renderMode)
                    OCRow("Vault exists", value: status.vaultExists ? "Yes" : "No")
                    if let path = status.vaultPath {
                        Text(path)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .textSelection(.enabled)
                            .ocMemoryRowRoom()
                    }
                }
            }
            ForEach(Array(status.warnings.enumerated()), id: \.offset) { _, warning in
                OCNotice(warning, tone: .warn)
            }
        } else if model.busy {
            loadingCard("Loading vault status…")
        }

        OCMemorySection("Vault maintenance") {
            OCChipFlow {
                vaultButton("Compile Vault", "hammer", method: "wiki.compile", needsWrite: true)
                vaultButton("Lint Vault", "checkmark.seal", method: "wiki.lint", needsWrite: true)
                vaultButton("Run Wiki Doctor", "stethoscope", method: "wiki.doctor", needsWrite: false, label: "Wiki Doctor")
                vaultButton("Sync Memory Bridge", "arrow.triangle.2.circlepath", method: "wiki.bridge.import", needsWrite: true)
                if model.wikiStatus?.vaultExists == false {
                    vaultButton("Initialize Vault", "folder.badge.plus", method: "wiki.init", needsWrite: true)
                }
            }
        }

        if !model.wikiDoctorFixes.isEmpty { doctorSuggestions }

        if !model.wikiLintIssues.isEmpty {
            OCMemorySection("Lint issues", count: model.wikiLintIssues.count) {
                OCRows {
                    ForEach(model.wikiLintIssues) { issue in lintRow(issue) }
                }
            }
        }

        if !model.wikiImportRuns.isEmpty {
            OCMemorySection("Wiki import runs") {
                OCRows {
                    ForEach(model.wikiImportRuns) { run in
                        let name = [run.appliedAt.map { OCMemoryText.day($0) }, run.importType.replacingOccurrences(of: "-", with: " ")]
                            .compactMap { $0 }.joined(separator: " · ")
                        OCRow(name,
                              subtitle: "\(OCMemoryText.count(run.conversationCount, "chat", "chats")) · +\(run.createdCount.formatted()) created · \(run.updatedCount.formatted()) updated · \(run.skippedCount.formatted()) skipped",
                              trailing: { OCChip(run.status, tone: run.status.lowercased() == "applied" ? .ok : .neutral) })
                    }
                }
            }
        }
    }

    private func vaultButton(_ title: String, _ symbol: String, method: String, needsWrite: Bool, label: String? = nil) -> some View {
        Button {
            Task { await model.runWikiAction(method, label: label ?? title) }
        } label: {
            Label(title, systemImage: symbol)
        }
        .ocButton()
        .disabled(model.busy || (needsWrite && !model.canWriteWiki))
    }

    private var doctorSuggestions: some View {
        OCMemorySection("Doctor suggestions", count: model.wikiDoctorFixes.count) {
            OCRows {
                ForEach(Array(model.wikiDoctorFixes.enumerated()), id: \.offset) { _, fix in
                    OCRow(fix)
                }
            }
        }
    }

    private func lintRow(_ issue: OpenClawMemoryWikiModel.WikiLintIssue) -> some View {
        let place = [issue.category, issue.path].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                OCChip(issue.severity.lowercased(), tone: issue.severity.lowercased() == "error" ? .bad : .warn)
                Text(place)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
            }
            Text(issue.message).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .ocMemoryRowRoom()
    }
}

// MARK: - Wiki Page Reader (`wiki.get` with pagination)

struct OpenClawWikiPageSheet: View {
    @Bindable var model: OpenClawMemoryWikiModel

    var body: some View {
        NavigationStack {
            Group {
                if let doc = model.activeWikiPage {
                    ScrollView {
                        VStack(alignment: .leading, spacing: dp(10)) {
                            VStack(alignment: .leading, spacing: dp(4)) {
                                Text(doc.path)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel2)
                                    .textSelection(.enabled)
                                OCHint([
                                    doc.kind?.capitalized,
                                    doc.provenanceLabel,
                                    doc.updatedAt.map { "updated \(OCMemoryText.ago($0))" },
                                    "Lines 1–\(min(doc.loadedEndLine, max(doc.totalLines, 1))) of \(doc.totalLines)",
                                ].compactMap { $0 }.joined(separator: " · "))
                            }
                            OCMemoryLineList(lines: doc.content.components(separatedBy: .newlines), firstNumber: 1, highlight: nil)

                            if doc.truncated {
                                Button {
                                    Task { await model.loadMoreWikiPageLines() }
                                } label: {
                                    HStack(spacing: dp(8)) {
                                        if model.loadingMoreWikiLines { ProgressView().controlSize(.small) }
                                        Text(model.loadingMoreWikiLines ? "Loading More Lines…" : "Load More Lines (\(doc.loadedEndLine) / \(doc.totalLines))")
                                    }
                                }
                                .ocButton(fullWidth: true)
                                .disabled(model.loadingMoreWikiLines)
                            }
                        }
                        .padding(dp(16))
                    }
                    .background(OCColor.page.ignoresSafeArea())
                    .tint(OCColor.accentText)
                    .navigationTitle(doc.title)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.activeWikiPage = nil }
                }
            }
        }
    }
}

// MARK: - Memory Search Backing File Preview with Line Highlight

/// The preview's inside: the source line, the numbered text with the matched lines tinted, the cut-off note. The
/// sheet shows it on a phone; the Memories tab shows it in a side pane in a wide window.
struct OpenClawMemoryFilePreviewBody: View {
    let preview: OpenClawMemoryWikiModel.FilePreview

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            if let sub = preview.subtitle {
                Text(sub)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .textSelection(.enabled)
            }
            OCMemoryLineList(lines: preview.lines, firstNumber: preview.startLineNumber, highlight: preview.highlightRange)
            if preview.truncated {
                OCHint("Preview truncated to 250 lines.")
            }
        }
    }
}

struct OpenClawMemoryFilePreviewSheet: View {
    let preview: OpenClawMemoryWikiModel.FilePreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                OpenClawMemoryFilePreviewBody(preview: preview)
                    .padding(dp(12))
            }
            .background(OCColor.page.ignoresSafeArea())
            .tint(OCColor.accentText)
            .navigationTitle(preview.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
