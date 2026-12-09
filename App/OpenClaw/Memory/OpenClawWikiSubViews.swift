// Wiki sub-tabs (Overview, Import Insights, Wiki Search, Vault & Tools), Wiki Page Reader with pagination,
// and Memory Search File Preview sheet with line highlighting.

import SwiftUI

struct OpenClawWikiTabSections: View {
    @Bindable var model: OpenClawMemoryWikiModel

    var body: some View {
        switch model.wikiAvailability {
        case .pluginDisabled:
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Memory Wiki Plugin Disabled", systemImage: "book.closed")
                        .font(Font.hq(.headline))
                    Text("Enable the `memory-wiki` plugin on your OpenClaw gateway to synthesize and browse wiki pages.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                    if model.isAdmin {
                        Button(model.busy ? "Enabling…" : "Enable Memory Wiki") {
                            Task { await model.setPluginEnabled(pluginId: "memory-wiki", enabled: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy)
                    }
                }
                .padding(.vertical, 4)
            }

        case .compileRequired(let msg):
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Vault Needs Compilation", systemImage: "hammer.fill")
                        .font(Font.hq(.headline))
                        .foregroundStyle(Color.hqOrange)
                    Text(msg)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                    Button(model.busy ? "Compiling…" : "Compile Vault Now") {
                        Task { await model.runWikiAction("wiki.compile", label: "Compile Vault") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || !model.canWriteWiki)
                }
                .padding(.vertical, 4)
            }

        case .rebuilding(let waitMs, let attempt):
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wiki dashboard is rebuilding…").font(Font.hq(.subheadline).weight(.medium))
                        Text("Retrying automatically (attempt \(attempt), \(waitMs) ms)…")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                Button("Retry Now") {
                    Task { await model.loadWikiOverview(rebuildAttempt: 0) }
                }
                .font(Font.hq(.footnote))
            }

        case .failed(let msg):
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Memory Wiki Unavailable", systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.headline))
                        .foregroundStyle(Color.hqRed)
                    Text(msg).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    HStack(spacing: 12) {
                        Button("Retry") { Task { await model.loadWikiOverview() } }
                            .buttonStyle(.borderedProminent)
                        if model.canWriteWiki {
                            Button("Init Vault") { Task { await model.runWikiAction("wiki.init", label: "Initialize Vault") } }
                                .buttonStyle(.bordered)
                        }
                        Button("Doctor") { Task { await model.runWikiAction("wiki.doctor", label: "Wiki Doctor") } }
                            .buttonStyle(.bordered)
                    }
                    .disabled(model.busy)
                }
                .padding(.vertical, 4)
            }

        case .idle, .loading, .ready:
            Section {
                HQSegmentedPicker(
                    "Wiki Section",
                    options: OpenClawMemoryWikiModel.WikiSubTab.allCases.map { ($0.rawValue, $0) },
                    selection: $model.wikiSubTab
                )
                .labelsHidden()
                .onChange(of: model.wikiSubTab) { _, next in
                    if next == .insights, model.wikiInsightClusters.isEmpty {
                        Task { await model.loadWikiInsights() }
                    } else if next == .tools, model.wikiStatus == nil {
                        Task { await model.loadWikiTools() }
                    }
                }
            }

            switch model.wikiSubTab {
            case .overview:
                overviewSections
            case .insights:
                insightsSections
            case .search:
                wikiSearchSections
            case .tools:
                vaultToolsSections
            }
        }
    }

    // MARK: Overview

    @ViewBuilder private var overviewSections: some View {
        if model.wikiAvailability == .loading && model.wikiOverview == nil {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading wiki overview…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else if let ov = model.wikiOverview {
            Section {
                LabeledContent("Pages", value: "\(ov.totalPages)")
                LabeledContent("Claims", value: "\(ov.totalClaims)")
                LabeledContent("Open Questions", value: "\(ov.totalQuestions)")
                LabeledContent("Contradictions", value: "\(ov.totalContradictions)")
                if !ov.pageCounts.isEmpty {
                    Text(ov.pageCounts.map { "\($0.label): \($0.count)" }.joined(separator: " · "))
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
                if ov.truncated {
                    Label("Overview results are truncated to gateway display bounds.", systemImage: "info.circle")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }
            } header: {
                HQSectionLabel { Text("Vault Summary") }
            }

            if !ov.clusters.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ov.clusters) { cl in
                                let active = cl.key == model.selectedWikiClusterKey
                                Button("\(cl.label) (\(cl.itemCount))") {
                                    model.selectedWikiClusterKey = cl.key
                                }
                                .font(Font.hq(.caption).weight(active ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? Color.hqTint.opacity(0.18) : Color.hqFill3)
                                .foregroundStyle(active ? Color.hqTint : Color.hqLabel)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if let activeCluster = ov.clusters.first(where: { $0.key == model.selectedWikiClusterKey }) ?? ov.clusters.first {
                        ForEach(activeCluster.items) { item in
                            wikiItemRow(item)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Pages by Kind") }
                }
            }
        }
    }

    private func wikiItemRow(_ item: OpenClawMemoryWikiModel.WikiItem) -> some View {
        let expanded = model.expandedWikiItemPaths.contains(item.pagePath)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                    Text(item.pagePath).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                }
                Spacer()
                Text(item.kind.capitalized).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
            }
            if let snippet = item.snippet, !snippet.isEmpty {
                Text(snippet).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(expanded ? nil : 2)
            }
            HStack(spacing: 12) {
                if item.claimCount > 0 { Text("\(item.claimCount) claims") }
                if item.questionCount > 0 { Text("\(item.questionCount) questions") }
                if item.contradictionCount > 0 { Text("\(item.contradictionCount) contradictions").foregroundStyle(Color.hqOrange) }
                Spacer()
                if !item.claims.isEmpty || !item.questions.isEmpty || !item.contradictions.isEmpty {
                    Button(expanded ? "Hide Details" : "Details") {
                        if expanded { model.expandedWikiItemPaths.remove(item.pagePath) } else { model.expandedWikiItemPaths.insert(item.pagePath) }
                    }
                    .font(Font.hq(.caption))
                }
                Button("Open Page") {
                    Task { await model.openWikiPage(lookup: item.pagePath, fallbackTitle: item.title) }
                }
                .font(Font.hq(.caption).weight(.semibold))
            }
            .font(Font.hq(.caption2))
            .foregroundStyle(Color.hqLabel2)

            if expanded {
                if !item.claims.isEmpty {
                    Text("Claims").font(Font.hq(.caption2).weight(.semibold)).foregroundStyle(Color.hqLabel2)
                    ForEach(item.claims.prefix(6), id: \.self) { c in
                        Text("• \(c)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel)
                    }
                }
                if !item.questions.isEmpty {
                    Text("Open Questions").font(Font.hq(.caption2).weight(.semibold)).foregroundStyle(Color.hqLabel2)
                    ForEach(item.questions.prefix(6), id: \.self) { q in
                        Text("? \(q)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel)
                    }
                }
                if !item.contradictions.isEmpty {
                    Text("Contradictions").font(Font.hq(.caption2).weight(.semibold)).foregroundStyle(Color.hqOrange)
                    ForEach(item.contradictions.prefix(6), id: \.self) { c in
                        Text("! \(c)").font(Font.hq(.caption2)).foregroundStyle(Color.hqOrange)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: Import Insights (`wiki.importInsights`)

    @ViewBuilder private var insightsSections: some View {
        if model.loadingInsights && model.wikiInsightClusters.isEmpty {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading import insights…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else if model.wikiInsightClusters.isEmpty {
            Section {
                Text("No imported conversation insights found in the wiki vault.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                Button("Refresh Insights") { Task { await model.loadWikiInsights() } }
            }
        } else {
            Section {
                if model.wikiInsightsTruncated {
                    Label("Import insights are bounded to top clusters.", systemImage: "info.circle")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.wikiInsightClusters) { cl in
                            let active = cl.key == model.selectedInsightClusterKey
                            Button("\(cl.label) (\(cl.itemCount))") {
                                model.selectedInsightClusterKey = cl.key
                            }
                            .font(Font.hq(.caption).weight(active ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(active ? Color.hqTint.opacity(0.18) : Color.hqFill3)
                            .foregroundStyle(active ? Color.hqTint : Color.hqLabel)
                            .clipShape(Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if let active = model.wikiInsightClusters.first(where: { $0.key == model.selectedInsightClusterKey }) ?? model.wikiInsightClusters.first {
                    ForEach(active.items) { item in
                        let expanded = model.expandedInsightPaths.contains(item.pagePath)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.title).font(Font.hq(.subheadline).weight(.medium))
                                Spacer()
                                let badge = item.digestStatus == "withheld" ? "Needs Review" : item.riskLevel.capitalized
                                Text(badge)
                                    .font(Font.hq(.caption2).weight(.semibold))
                                    .foregroundStyle(item.digestStatus == "withheld" || item.riskLevel == "high" ? Color.hqOrange : Color.hqLabel2)
                            }
                            if !item.summary.isEmpty {
                                Text(item.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(expanded ? nil : 3)
                            }
                            HStack(spacing: 10) {
                                Text("\(item.userMessages) user · \(item.assistantMessages) assistant")
                                Spacer()
                                Button(expanded ? "Less" : "Signals") {
                                    if expanded { model.expandedInsightPaths.remove(item.pagePath) } else { model.expandedInsightPaths.insert(item.pagePath) }
                                }
                                Button("Open Source") {
                                    Task { await model.openWikiPage(lookup: item.pagePath, fallbackTitle: item.title) }
                                }
                                .fontWeight(.semibold)
                            }
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)

                            if expanded {
                                if let first = item.firstUserLine {
                                    Text("First: \(first)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                                }
                                if let last = item.lastUserLine {
                                    Text("Last: \(last)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                                }
                                ForEach(item.preferenceSignals.prefix(4), id: \.self) { s in
                                    Text("★ \(s)").font(Font.hq(.caption2)).foregroundStyle(Color.hqTint)
                                }
                                ForEach(item.correctionSignals.prefix(4), id: \.self) { s in
                                    Text("↺ \(s)").font(Font.hq(.caption2)).foregroundStyle(Color.hqOrange)
                                }
                                ForEach(item.candidateSignals.prefix(4), id: \.self) { s in
                                    Text("• \(s)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } header: {
                HQSectionLabel { Text("Import Insights") }
            }
        }
    }

    // MARK: Wiki Search (`wiki.search`)

    @ViewBuilder private var wikiSearchSections: some View {
        Section {
            HStack {
                TextField("Search wiki corpus…", text: $model.wikiQuery)
                    .font(Font.hq(.body))
                    .submitLabel(.search)
                    .onSubmit { Task { await model.runWikiSearch() } }
                Button(model.busy ? "…" : "Search") {
                    Task { await model.runWikiSearch() }
                }
                .disabled(model.busy)
            }
            Picker("Corpus", selection: $model.wikiSearchCorpus) {
                Text("Wiki").tag("wiki")
                Text("Memory").tag("memory")
                Text("All").tag("all")
            }
            Picker("Backend", selection: $model.wikiSearchBackend) {
                Text("Shared").tag("shared")
                Text("Local").tag("local")
            }
        }

        Section {
            if model.wikiSearchHits.isEmpty {
                Text("Search pages, claims, and sources inside Memory Wiki.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.wikiSearchHits) { hit in
                    Button {
                        Task { await model.openWikiPage(lookup: hit.lookup, fallbackTitle: hit.title) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(hit.title).font(Font.hq(.subheadline).weight(.medium)).foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text("\(hit.corpus) · \(hit.kind)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                            }
                            if !hit.snippet.isEmpty {
                                Text(hit.snippet).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(3)
                            }
                            if let prov = hit.provenanceLabel {
                                Text(prov).font(Font.hq(.caption2)).foregroundStyle(Color.hqTint)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            HQSectionLabel { Text("Wiki Search Results (\(model.wikiSearchHits.count))") }
        }
    }

    // MARK: Vault & Tools (`wiki.status`, `doctor`, `compile`, `lint`, `bridge.import`, `importRuns`)

    @ViewBuilder private var vaultToolsSections: some View {
        if let st = model.wikiStatus {
            Section {
                LabeledContent("Vault Scope", value: st.vaultScope)
                LabeledContent("Vault Mode", value: st.vaultMode)
                LabeledContent("Render Mode", value: st.renderMode)
                LabeledContent("Vault Exists", value: st.vaultExists ? "Yes" : "No")
                if let path = st.vaultPath {
                    Text(path).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                }
                ForEach(st.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }
            } header: {
                HQSectionLabel { Text("Vault Status") }
            }
        }

        Section {
            Button {
                Task { await model.runWikiAction("wiki.compile", label: "Compile Vault") }
            } label: {
                Label("Compile Vault", systemImage: "hammer")
            }
            .disabled(model.busy || !model.canWriteWiki)

            Button {
                Task { await model.runWikiAction("wiki.lint", label: "Lint Vault") }
            } label: {
                Label("Lint Vault", systemImage: "checkmark.seal")
            }
            .disabled(model.busy || !model.canWriteWiki)

            Button {
                Task { await model.runWikiAction("wiki.doctor", label: "Wiki Doctor") }
            } label: {
                Label("Run Wiki Doctor", systemImage: "stethoscope")
            }
            .disabled(model.busy)

            Button {
                Task { await model.runWikiAction("wiki.bridge.import", label: "Sync Memory Bridge") }
            } label: {
                Label("Sync Memory Bridge", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.busy || !model.canWriteWiki)

            if model.wikiStatus?.vaultExists == false {
                Button {
                    Task { await model.runWikiAction("wiki.init", label: "Initialize Vault") }
                } label: {
                    Label("Initialize Vault", systemImage: "folder.badge.plus")
                }
                .disabled(model.busy || !model.canWriteWiki)
            }
        } header: {
            HQSectionLabel { Text("Vault Maintenance") }
        }

        if !model.wikiDoctorFixes.isEmpty {
            Section {
                ForEach(model.wikiDoctorFixes, id: \.self) { fix in
                    Text("• \(fix)").font(Font.hq(.footnote))
                }
            } header: {
                HQSectionLabel { Text("Doctor Suggestions") }
            }
        }

        if !model.wikiLintIssues.isEmpty {
            Section {
                ForEach(model.wikiLintIssues) { issue in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(issue.category.capitalized).font(Font.hq(.caption).weight(.semibold))
                            Spacer()
                            Text(issue.severity.uppercased())
                                .font(Font.hq(.caption2))
                                .foregroundStyle(issue.severity == "error" ? Color.hqRed : Color.hqOrange)
                        }
                        if let path = issue.path {
                            Text(path).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                        }
                        Text(issue.message).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                HQSectionLabel { Text("Lint Issues (\(model.wikiLintIssues.count))") }
            }
        }

        if !model.wikiImportRuns.isEmpty {
            Section {
                ForEach(model.wikiImportRuns) { run in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(run.importType.capitalized).font(Font.hq(.subheadline).weight(.medium))
                            Spacer()
                            Text(run.status).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                        }
                        Text("\(run.conversationCount) chats · +\(run.createdCount) created · \(run.updatedCount) updated · \(run.skippedCount) skipped")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                        if let at = run.appliedAt {
                            Text(at).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                HQSectionLabel { Text("Wiki Import Runs") }
            }
        }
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
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(doc.path)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel2)
                                let meta = [
                                    doc.kind?.capitalized,
                                    doc.provenanceLabel,
                                    doc.updatedAt,
                                    "Lines 1–\(min(doc.loadedEndLine, max(doc.totalLines, 1))) of \(doc.totalLines)",
                                ].compactMap { $0 }.joined(separator: " · ")
                                Text(meta)
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                            Divider()
                            Text(doc.content)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .foregroundStyle(Color.hqLabel)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)

                            if doc.truncated {
                                Button {
                                    Task { await model.loadMoreWikiPageLines() }
                                } label: {
                                    HStack {
                                        if model.loadingMoreWikiLines { ProgressView().controlSize(.small) }
                                        Text(model.loadingMoreWikiLines ? "Loading More Lines…" : "Load More Lines (\(doc.loadedEndLine) / \(doc.totalLines))")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.loadingMoreWikiLines)
                            }
                        }
                        .padding(16)
                    }
                    .background(Color.hqGroupedPage)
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

struct OpenClawMemoryFilePreviewSheet: View {
    let preview: OpenClawMemoryWikiModel.FilePreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let sub = preview.subtitle {
                        Text(sub)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .padding(.bottom, 6)
                    }
                    ForEach(Array(preview.lines.enumerated()), id: \.offset) { offset, line in
                        let lineNum = preview.startLineNumber + offset
                        let highlighted = preview.highlightRange?.contains(lineNum) == true
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(lineNum)")
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .foregroundStyle(highlighted ? Color.hqTint : Color.hqLabel3)
                                .frame(width: 36, alignment: .trailing)
                            Text(line.isEmpty ? " " : line)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .foregroundStyle(Color.hqLabel)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 1)
                        .padding(.horizontal, 4)
                        .background(highlighted ? Color.hqTint.opacity(0.18) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    if preview.truncated {
                        Text("Preview truncated to 250 lines.")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel3)
                            .padding(.top, 8)
                    }
                }
                .padding(12)
            }
            .background(Color.hqGroupedPage)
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
