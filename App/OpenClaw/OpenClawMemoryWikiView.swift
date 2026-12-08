// OpenClaw-native Memory, Dreaming, Wiki & Memory Import/Backfill backed by `memory.search`, `doctor.memory.*`,
// `wiki.*`, `migrations.memory.*`, and `memory.sessionBackfill.*`.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawMemoryWikiScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawMemoryWikiModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: "Memory & Wiki", identifier: "openclaw.memory.page", OpenClawMemoryWikiView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadStatus() } }
        page.onAppear = { [weak model] in Task { await model?.loadStatus() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawMemoryWikiModel {
    enum Tab: String, CaseIterable, Identifiable {
        case search = "Search"
        case dreaming = "Dreaming"
        case wiki = "Wiki"
        case backfill = "Import"
        var id: String { rawValue }
    }

    struct SearchResult: Identifiable, Hashable {
        var id: String
        var title: String
        var snippet: String
        var score: Double?
    }

    struct WikiItem: Identifiable, Hashable {
        var id: String { pagePath }
        var pagePath: String
        var title: String
        var kind: String
        var snippet: String?
        var claimCount: Int
    }

    struct MigrationProvider: Identifiable, Hashable {
        var id: String
        var label: String
        var found: Bool
        var total: Int
        var planned: Int
        var planFingerprint: String?
        var itemIds: [String]
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let bots: [Bot]

    var selectedAgentId: String
    var tab: Tab = .search
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Search
    var query = ""
    var searchResults: [SearchResult] = []
    var searchProvider = ""

    // Dreaming & Doctor
    var embeddingOk = false
    var embeddingProvider = ""
    var dreamingEnabled = false
    var shortTermCount = 0
    var promotedTotal = 0
    var dreamDiaryText = ""
    var showingDiary = false

    // Wiki
    var wikiTotalPages = 0
    var wikiTotalClaims = 0
    var wikiItems: [WikiItem] = []
    var openedWikiTitle = ""
    var openedWikiContent = ""
    var showingWikiPage = false

    // Import & Session Backfill
    var migrationProviders: [MigrationProvider] = []
    var backfillPreviewSummary: String?

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        self.bots = bots
        self.selectedAgentId = bots.first(where: { $0.id == "main" || $0.id == "default" })?.id ?? bots.first?.id ?? "main"
    }

    func loadStatus() async {
        loading = true; errorMessage = nil; defer { loading = false }
        let p: JSONValue = .object(["agentId": .string(selectedAgentId)])

        if let st = try? await client.call("doctor.memory.status", p, timeout: .seconds(20)) {
            embeddingProvider = st["provider"]?.string ?? ""
            embeddingOk = st["embedding"]?["ok"]?.bool ?? false
            dreamingEnabled = st["dreaming"]?["enabled"]?.bool ?? false
            shortTermCount = st["dreaming"]?["shortTermCount"]?.int ?? 0
            promotedTotal = st["dreaming"]?["promotedTotal"]?.int ?? 0
        }

        if let wk = try? await client.call("wiki.overview", p, timeout: .seconds(20)) {
            wikiTotalPages = wk["totalPages"]?.int ?? 0
            wikiTotalClaims = wk["totalClaims"]?.int ?? 0
            var rows: [WikiItem] = []
            for cluster in wk["clusters"]?.array ?? [] {
                for item in cluster["items"]?.array ?? [] {
                    guard let path = item["pagePath"]?.string, let title = item["title"]?.string else { continue }
                    rows.append(WikiItem(
                        pagePath: path,
                        title: title,
                        kind: item["kind"]?.string ?? cluster["label"]?.string ?? "page",
                        snippet: item["snippet"]?.string,
                        claimCount: item["claimCount"]?.int ?? 0
                    ))
                }
            }
            wikiItems = rows
        }

        if let plan = try? await client.call("migrations.memory.plan", .object(["agentId": .string(selectedAgentId)]), timeout: .seconds(20)) {
            migrationProviders = (plan["providers"]?.array ?? []).compactMap { pr in
                guard let id = pr["providerId"]?.string else { return nil }
                let ids = (pr["items"]?.array ?? []).compactMap { $0["id"]?.string }
                return MigrationProvider(
                    id: id,
                    label: pr["label"]?.string ?? id.capitalized,
                    found: pr["found"]?.bool ?? false,
                    total: pr["summary"]?["total"]?.int ?? ids.count,
                    planned: pr["summary"]?["planned"]?.int ?? 0,
                    planFingerprint: pr["planFingerprint"]?.string,
                    itemIds: ids
                )
            }
        }
    }

    func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("memory.search", .object([
                "query": .string(q),
                "agentId": .string(selectedAgentId),
                "maxResults": .number(25),
            ]), timeout: .seconds(20))
            searchProvider = res["provider"]?.string ?? ""
            searchResults = (res["results"]?.array ?? []).enumerated().compactMap { idx, r in
                let text = r["snippet"]?.string ?? r["text"]?.string ?? r["content"]?.string ?? ""
                let title = r["path"]?.string ?? r["title"]?.string ?? r["source"]?.string ?? "Match #\(idx + 1)"
                guard !text.isEmpty || !title.isEmpty else { return nil }
                return SearchResult(id: "\(idx)-\(title)", title: title, snippet: text, score: r["score"]?.double)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openDreamDiary() async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("doctor.memory.dreamDiary", .object(["agentId": .string(selectedAgentId)]), timeout: .seconds(20))
            dreamDiaryText = res["content"]?.string ?? (res["found"]?.bool == true ? "" : "No dream diary entries yet.")
            showingDiary = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runDreamAction(_ method: String, label: String) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call(method, .object(["agentId": .string(selectedAgentId)]), timeout: .seconds(30))
            noticeMessage = "\(label) completed."
            await loadStatus()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openWikiPage(_ item: WikiItem) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("wiki.get", .object([
                "lookup": .string(item.pagePath),
                "agentId": .string(selectedAgentId),
            ]), timeout: .seconds(20))
            openedWikiTitle = res["title"]?.string ?? item.title
            openedWikiContent = res["content"]?.string ?? ""
            showingWikiPage = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func applyMigration(_ provider: MigrationProvider) async {
        guard let fp = provider.planFingerprint, !provider.itemIds.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("migrations.memory.apply", .object([
                "idempotencyKey": .string(UUID().uuidString),
                "agentId": .string(selectedAgentId),
                "providerId": .string(provider.id),
                "planFingerprint": .string(fp),
                "itemIds": .array(provider.itemIds.map { .string($0) }),
            ]), timeout: .seconds(45))
            let migrated = res["summary"]?["migrated"]?.int ?? 0
            noticeMessage = "Imported \(migrated) memory item(s) from \(provider.label)."
            await loadStatus()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func previewBackfill() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("memory.sessionBackfill.preview", .object([
                "agentId": .string(selectedAgentId),
                "limitDays": .number(30),
            ]), timeout: .seconds(30))
            let days = res["days"]?.int ?? 0
            let cand = res["candidates"]?.int ?? 0
            backfillPreviewSummary = "\(cand) candidate memory item(s) across \(days) day(s)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func applyBackfill() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("memory.sessionBackfill.apply", .object([
                "agentId": .string(selectedAgentId),
                "limitDays": .number(30),
            ]), timeout: .seconds(45))
            let staged = res["staged"]?.int ?? 0
            noticeMessage = "Staged \(staged) session backfill item(s)."
            await loadStatus()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawMemoryWikiView: View {
    @Bindable var model: OpenClawMemoryWikiModel

    var body: some View {
        List {
            if model.bots.count > 1 {
                Section {
                    Picker("Agent", selection: $model.selectedAgentId) {
                        ForEach(model.bots) { b in Text(b.name).tag(b.id) }
                    }
                    .font(Font.hq(.body))
                    .onChange(of: model.selectedAgentId) { _, _ in Task { await model.loadStatus() } }
                }
            }

            Section {
                HQSegmentedPicker("View", options: OpenClawMemoryWikiModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }

            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed)
                }
            }

            switch model.tab {
            case .search:
                Section {
                    HStack {
                        TextField("Search agent memories…", text: $model.query)
                            .font(Font.hq(.body))
                            .submitLabel(.search)
                            .onSubmit { Task { await model.runSearch() } }
                        Button("Search") { Task { await model.runSearch() } }
                            .font(Font.hq(.subheadline))
                            .disabled(model.busy)
                    }
                }
                Section {
                    if model.searchResults.isEmpty {
                        Text("Enter a query to search semantic and full-text memory on your OpenClaw gateway.")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.searchResults) { hit in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(hit.title).font(Font.hq(.subheadline).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Spacer()
                                    if let score = hit.score {
                                        Text(String(format: "%.2f", score)).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                Text(hit.snippet).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    HQSectionLabel { Text(model.searchProvider.isEmpty ? "Results" : "Results (\(model.searchProvider))") }
                }

            case .dreaming:
                Section {
                    LabeledContent("Embeddings") {
                        Text(model.embeddingOk ? "Healthy" : "Unavailable")
                            .font(Font.hq(.body))
                            .foregroundStyle(model.embeddingOk ? Color.hqGreen : Color.hqOrange)
                    }
                    if !model.embeddingProvider.isEmpty {
                        LabeledContent("Provider", value: model.embeddingProvider)
                    }
                    LabeledContent("Dreaming") {
                        Text(model.dreamingEnabled ? "Enabled" : "Disabled")
                            .font(Font.hq(.body))
                            .foregroundStyle(model.dreamingEnabled ? Color.hqGreen : Color.hqLabel2)
                    }
                    LabeledContent("Short-Term Signals", value: "\(model.shortTermCount)")
                    LabeledContent("Promoted Memories", value: "\(model.promotedTotal)")
                } header: {
                    HQSectionLabel { Text("Memory & Dreaming Status") }
                }
                Section {
                    Button("Read Dream Diary (DREAMS.md)") { Task { await model.openDreamDiary() } }.disabled(model.busy)
                    Button("Backfill Dream Diary") { Task { await model.runDreamAction("doctor.memory.backfillDreamDiary", label: "Dream Diary backfill") } }.disabled(model.busy)
                    Button("Deduplicate Dream Diary") { Task { await model.runDreamAction("doctor.memory.dedupeDreamDiary", label: "Dream Diary deduplication") } }.disabled(model.busy)
                    Button("Repair Dreaming Artifacts") { Task { await model.runDreamAction("doctor.memory.repairDreamingArtifacts", label: "Artifact repair") } }.disabled(model.busy)
                    Button("Reset Dream Diary", role: .destructive) { Task { await model.runDreamAction("doctor.memory.resetDreamDiary", label: "Dream Diary reset") } }.disabled(model.busy)
                } header: {
                    HQSectionLabel { Text("Maintenance") }
                }

            case .wiki:
                Section {
                    LabeledContent("Wiki Pages", value: "\(model.wikiTotalPages)")
                    LabeledContent("Claims", value: "\(model.wikiTotalClaims)")
                } header: {
                    HQSectionLabel { Text("Memory Wiki") }
                }
                Section {
                    if model.wikiItems.isEmpty {
                        Text("No wiki pages found (enable the memory-wiki plugin on OpenClaw to synthesize wiki pages).")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.wikiItems) { item in
                            Button { Task { await model.openWikiPage(item) } } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(item.title).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                        Spacer()
                                        Text(item.kind).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                    if let snippet = item.snippet, !snippet.isEmpty {
                                        Text(snippet).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Pages") }
                }

            case .backfill:
                Section {
                    if model.migrationProviders.isEmpty {
                        Text("No external memory sources detected (Claude Code / Codex).")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.migrationProviders) { p in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    Text(p.found ? "\(p.planned) ready to import (\(p.total) total)" : "Not found")
                                        .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                Spacer()
                                if p.found, p.planned > 0 {
                                    Button("Import") { Task { await model.applyMigration(p) } }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(model.busy)
                                }
                            }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Memory Migrations") }
                }
                Section {
                    if let summary = model.backfillPreviewSummary {
                        Text(summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                    }
                    Button("Preview Session Backfill (30 Days)") { Task { await model.previewBackfill() } }.disabled(model.busy)
                    Button("Apply Session Backfill") { Task { await model.applyBackfill() } }.disabled(model.busy)
                } header: {
                    HQSectionLabel { Text("Session Backfill") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadStatus() }
        .sheet(isPresented: $model.showingDiary) {
            NavigationStack {
                ScrollView {
                    Text(model.dreamDiaryText)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .background(Color.hqGroupedPage)
                .navigationTitle("Dream Diary")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showingDiary = false } } }
            }
        }
        .sheet(isPresented: $model.showingWikiPage) {
            NavigationStack {
                ScrollView {
                    Text(model.openedWikiContent)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .background(Color.hqGroupedPage)
                .navigationTitle(model.openedWikiTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showingWikiPage = false } } }
            }
        }
    }
}
