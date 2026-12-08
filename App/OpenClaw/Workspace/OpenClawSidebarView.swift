// Unified OpenClaw-native sidebar (Chip Mode + Team Mode) matching OpenClaw 2026.10:
// Agent switcher chip, Home main session, Pinned sessions & Gateway pages, Sessions zones
// (Custom Groups / Other / Groups / Coding), nested children, compact single-line rows,
// attention previews, and Home Dock / Settings footer.

import SwiftUI
import UIKit

@MainActor
struct OpenClawSidebarActions {
    var onOpenSession: (String, String) -> Void       // (sessionKey, agentId)
    var onOpenPage: (OpenClawGatewayPageID) -> Void
    var onOpenAgentsRoster: () -> Void
    var onOpenHomeDock: (_ startOnAskOpenClaw: Bool) -> Void
    var onOpenSettings: () -> Void
    var onOpenGatewaySwitcher: () -> Void
    var onNewSession: (_ agentId: String?, _ groupId: String?) -> Void
    var onNewAgent: () -> Void
}

@MainActor
final class OpenClawSidebarViewController: UIHostingController<OpenClawSidebarView> {
    let store: OpenClawWorkspaceStore
    let actions: OpenClawSidebarActions

    init(store: OpenClawWorkspaceStore, actions: OpenClawSidebarActions) {
        self.store = store
        self.actions = actions
        super.init(rootView: OpenClawSidebarView(store: store, actions: actions))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.page
        navigationController?.setNavigationBarHidden(true, animated: false)
    }
}

struct OpenClawSidebarView: View {
    @Bindable var store: OpenClawWorkspaceStore
    let actions: OpenClawSidebarActions

    @State private var showFilterSheet = false
    @State private var showPinEditor = false
    @State private var showSearch = false
    @State private var renamingSession: OpenClawSessionRow?
    @State private var renameDraft = ""
    @State private var showNewGroupAlert = false
    @State private var newGroupName = ""
    @State private var deleteTarget: OpenClawSessionRow?
    @State private var attentionPopoverRow: OpenClawSessionRow?
    @State private var undoBanner: (message: String, undo: () -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if showSearch {
                searchBar
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    pagesSection
                    sessionsSection
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
            .refreshable {
                await store.refresh()
            }
            if let banner = undoBanner {
                undoBar(banner.message, undo: banner.undo)
            }
            Divider()
            footerBar
        }
        .background(Color.hqPage)
        .sheet(isPresented: $showFilterSheet) {
            OpenClawFilterSortSheet(store: store)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPinEditor) {
            OpenClawPinPagesSheet(store: store)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .alert("Rename Session", isPresented: Binding(
            get: { renamingSession != nil },
            set: { if !$0 { renamingSession = nil } }
        )) {
            TextField("Session name", text: $renameDraft)
            Button("Save") {
                if let target = renamingSession {
                    let name = renameDraft
                    Task { await store.renameSession(target.key, name: name) }
                }
                renamingSession = nil
            }
            Button("Clear Custom Name", role: .destructive) {
                if let target = renamingSession {
                    Task { await store.renameSession(target.key, name: nil) }
                }
                renamingSession = nil
            }
            Button("Cancel", role: .cancel) { renamingSession = nil }
        }
        .alert("New Group", isPresented: $showNewGroupAlert) {
            TextField("Group name", text: $newGroupName)
            Button("Create") {
                let name = newGroupName
                newGroupName = ""
                Task { await store.createGroup(name: name) }
            }
            Button("Cancel", role: .cancel) { newGroupName = "" }
        }
        .confirmationDialog(
            "Delete \"\(deleteTarget?.displayTitle ?? "session")\"?",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Session", role: .destructive) {
                if let target = deleteTarget {
                    Task { await store.deleteSession(target.key) }
                }
                deleteTarget = nil
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("This permanently deletes the conversation from your OpenClaw gateway.")
        }
        .sheet(item: $attentionPopoverRow) { row in
            if let att = row.attention {
                OpenClawAttentionPreviewSheet(row: row, attention: att) {
                    let targetKey = att.targetSessionKey ?? row.key
                    attentionPopoverRow = nil
                    actions.onOpenSession(targetKey, row.agentId)
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: Header (Agent Chip vs Workspace Header)

    private var headerBar: some View {
        HStack(spacing: 8) {
            if store.isTeamMode {
                workspaceHeaderMenu
            } else {
                agentSwitcherMenu
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(HQMotion.reduced ? nil : .easeInOut(duration: 0.16)) {
                    showSearch.toggle()
                    if !showSearch { store.searchQuery = "" }
                }
            } label: {
                Image(systemName: showSearch ? "magnifyingglass.circle.fill" : "magnifyingglass")
                    .font(Font.hq(.subheadline).weight(.medium))
                    .foregroundStyle(showSearch ? Color.hqTint : Color.hqLabel2)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search sessions")

            if store.isTeamMode {
                Menu {
                    ForEach(store.agents) { agent in
                        Button {
                            actions.onNewSession(agent.id, nil)
                        } label: {
                            Label(agent.displayName, systemImage: "square.and.pencil")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .frame(width: 28, height: 28)
                }
                .accessibilityLabel("New conversation")
            } else {
                Button {
                    actions.onNewSession(store.activeAgentId, nil)
                } label: {
                    Image(systemName: "plus")
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New session")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var agentSwitcherMenu: some View {
        let active = store.activeAgent
        return Menu {
            if store.agents.count > 1 {
                Section("Switch Agent") {
                    ForEach(store.agents) { agent in
                        Button {
                            store.activeAgentId = agent.id
                            actions.onOpenSession(agent.mainSessionKey, agent.id)
                        } label: {
                            HStack {
                                Text(agent.displayName)
                                if agent.id == store.activeAgentId {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    actions.onOpenAgentsRoster()
                } label: {
                    Label("All Agents", systemImage: "person.2")
                }

                Button {
                    store.isTeamMode = true
                } label: {
                    Label("Show All Agents (Team Mode)", systemImage: "rectangle.stack.person.crop")
                }

                Button {
                    actions.onNewAgent()
                } label: {
                    Label("New Agent…", systemImage: "person.badge.plus")
                }
            }

            Section {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        } label: {
            HStack(spacing: 8) {
                OpenClawAgentAvatarBadge(agent: active, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(active?.displayName ?? "Assistant")
                            .font(Font.hq(.subheadline).weight(.semibold))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(Font.hq(.caption2).weight(.semibold))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Agent switcher: \(active?.displayName ?? "Assistant")")
    }

    private var workspaceHeaderMenu: some View {
        Menu {
            Button {
                store.isTeamMode = false
            } label: {
                Label("Show One Agent (Chip Mode)", systemImage: "person.crop.circle")
            }

            Button {
                actions.onOpenAgentsRoster()
            } label: {
                Label("All Agents", systemImage: "person.2")
            }

            Button {
                actions.onNewAgent()
            } label: {
                Label("New Agent…", systemImage: "person.badge.plus")
            }

            Divider()

            Button {
                Task { await store.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.hqTint.opacity(0.18))
                        .frame(width: 26, height: 26)
                    Image(systemName: "sparkles")
                        .font(Font.hq(.caption).weight(.semibold))
                        .foregroundStyle(Color.hqTint)
                }
                HStack(spacing: 4) {
                    Text(store.account.label.isEmpty ? "OpenClaw" : store.account.label)
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(Font.hq(.caption2).weight(.semibold))
                        .foregroundStyle(Color.hqLabel2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Workspace menu")
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
            TextField("Filter sessions…", text: $store.searchQuery)
                .font(Font.hq(.subheadline))
                .textFieldStyle(.plain)
            if !store.searchQuery.isEmpty {
                Button {
                    store.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    // MARK: Pages Section (Home + Pinned Sessions + Gateway Pages)

    private var pagesSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("PAGES")
                    .font(Font.hq(.caption2).weight(.semibold))
                    .foregroundStyle(Color.hqLabel2)
                Spacer()
                Button {
                    showPinEditor = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit pinned pages")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)

            if !store.isTeamMode, let home = store.activeHomeRow {
                homeRowView(home)
            }

            ForEach(store.pinnedSessions) { row in
                sessionTreeRows(row, depth: 0, showAgentAvatar: store.isTeamMode)
            }

            ForEach(store.pinnedPages) { page in
                Button {
                    actions.onOpenPage(page)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: page.systemImage)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                            .frame(width: 20)
                        Text(page.title)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func homeRowView(_ home: OpenClawSessionRow) -> some View {
        let isSelected = store.selectedSessionKey == home.key
        return Button {
            store.selectedSessionKey = home.key
            actions.onOpenSession(home.key, home.agentId)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "house.fill" : "house")
                    .font(Font.hq(.subheadline).weight(.semibold))
                    .foregroundStyle(isSelected ? Color.hqTint : .primary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Home")
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    if store.showMessagePreview, let line = home.secondaryLine {
                        Text(line)
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                trailingIndicators(for: home)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.hqTint.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                Task { await store.compactSession(home.key) }
            } label: {
                Label("Compact Home", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            Button {
                Task { await store.resetSession(home.key) }
            } label: {
                Label("Reset Home Context…", systemImage: "arrow.counterclockwise")
            }
        }
        .accessibilityLabel("Home main conversation")
    }

    // MARK: Sessions Section

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(store.statusFilter == .active ? "SESSIONS" : "SESSIONS · \(store.statusFilter.title.uppercased())")
                    .font(Font.hq(.caption2).weight(.semibold))
                    .foregroundStyle(Color.hqLabel2)

                Spacer()

                Button {
                    showFilterSheet = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(store.hasActiveFilterChanges ? Color.hqTint : Color.hqLabel2)
                        if store.hasActiveFilterChanges {
                            Circle()
                                .fill(Color.hqTint)
                                .frame(width: 6, height: 6)
                                .offset(x: 2, y: -2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Filter and sort sessions")

                Button {
                    showNewGroupAlert = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New group")
            }
            .padding(.horizontal, 8)

            if store.loading && !store.hasLoadedOnce {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                ForEach(store.visibleSections) { section in
                    sectionView(section)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: OpenClawSidebarSection) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if section.showHeader {
                switch section.kind {
                case .agentTeam(let agent):
                    teamAgentHeader(agent: agent, section: section)
                case .customGroup(let group):
                    standardSectionHeader(section: section, customGroup: group)
                default:
                    standardSectionHeader(section: section, customGroup: nil)
                }
            }

            if !section.isCollapsed {
                if section.rows.isEmpty && !store.isTeamMode && section.kind != .flat {
                    Text("No sessions")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel3)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                } else {
                    ForEach(section.rows) { row in
                        sessionTreeRows(row, depth: 0, showAgentAvatar: false)
                    }
                }
            }
        }
    }

    private func teamAgentHeader(agent: OpenClawAgentSummary, section: OpenClawSidebarSection) -> some View {
        let isHomeSelected = store.selectedSessionKey == agent.mainSessionKey
        return HStack(spacing: 6) {
            Button {
                store.toggleSectionCollapsed(section.id)
            } label: {
                Image(systemName: section.isCollapsed ? "chevron.right" : "chevron.down")
                    .font(Font.hq(.caption2).weight(.semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: 16, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(section.isCollapsed ? "Expand \(agent.displayName)" : "Collapse \(agent.displayName)")

            Button {
                store.activeAgentId = agent.id
                store.selectedSessionKey = agent.mainSessionKey
                actions.onOpenSession(agent.mainSessionKey, agent.id)
            } label: {
                HStack(spacing: 8) {
                    OpenClawAgentAvatarBadge(agent: agent, size: 28)
                    Text(agent.displayName)
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if section.isCollapsed {
                collapsedSummaryBadges(section: section)
            } else if agent.isWorking {
                ProgressView()
                    .controlSize(.mini)
            }

            Button {
                actions.onNewSession(agent.id, nil)
            } label: {
                Image(systemName: "plus")
                    .font(Font.hq(.caption).weight(.semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New conversation with \(agent.displayName)")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHomeSelected ? Color.hqTint.opacity(0.12) : Color.clear)
        )
    }

    private func standardSectionHeader(section: OpenClawSidebarSection, customGroup: OpenClawCustomGroup?) -> some View {
        HStack(spacing: 6) {
            Button {
                store.toggleSectionCollapsed(section.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: section.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(Font.hq(.caption2).weight(.semibold))
                        .foregroundStyle(Color.hqLabel3)
                    Text(section.title)
                        .font(Font.hq(.caption).weight(.semibold))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                    if !section.rows.isEmpty {
                        Text("\(section.rows.count)")
                            .font(Font.hq(.caption2).monospacedDigit())
                            .foregroundStyle(Color.hqLabel3)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if section.isCollapsed {
                collapsedSummaryBadges(section: section)
            }

            if let group = customGroup {
                Button {
                    actions.onNewSession(store.activeAgentId, group.id)
                } label: {
                    Image(systemName: "plus")
                        .font(Font.hq(.caption2).weight(.semibold))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        Task { await store.deleteGroup(group.id) }
                    } label: {
                        Label("Delete Group", systemImage: "trash")
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func collapsedSummaryBadges(section: OpenClawSidebarSection) -> some View {
        HStack(spacing: 6) {
            if let att = section.hiddenAttention {
                Image(systemName: att.systemImage)
                    .font(Font.hq(.caption2))
                    .foregroundStyle(.orange)
            }
            if section.hiddenRunningCount > 0 {
                ProgressView()
                    .controlSize(.mini)
            }
            if section.hiddenUnreadCount > 0 {
                Circle()
                    .fill(Color.hqTint)
                    .frame(width: 7, height: 7)
            }
        }
    }

    // MARK: Session Rows & Nested Children

    private func sessionTreeRows(_ row: OpenClawSessionRow, depth: Int, showAgentAvatar: Bool) -> AnyView {
        let kids = store.children(of: row.key)
        let isExpanded = store.expandedParentSessionKeys.contains(row.key)
        return AnyView(
            VStack(alignment: .leading, spacing: 1) {
                sessionRowView(row, depth: depth, hasChildren: !kids.isEmpty || row.childCount > 0, isExpanded: isExpanded, showAgentAvatar: showAgentAvatar)
                if isExpanded {
                    ForEach(kids) { child in
                        sessionTreeRows(child, depth: depth + 1, showAgentAvatar: showAgentAvatar)
                    }
                }
            }
        )
    }

    private func sessionRowView(_ row: OpenClawSessionRow, depth: Int, hasChildren: Bool, isExpanded: Bool, showAgentAvatar: Bool) -> some View {
        let isSelected = store.selectedSessionKey == row.key
        return HStack(spacing: 6) {
            if depth > 0 {
                Spacer().frame(width: CGFloat(depth) * 16)
            }

            if hasChildren {
                Button {
                    store.toggleParentExpanded(row.key)
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(Font.hq(.caption2).weight(.semibold))
                        .foregroundStyle(Color.hqLabel3)
                        .frame(width: 14, height: 22)
                }
                .buttonStyle(.plain)
            }

            Button {
                if store.isTeamMode { store.activeAgentId = row.agentId }
                store.selectedSessionKey = row.key
                actions.onOpenSession(row.key, row.agentId)
            } label: {
                HStack(spacing: 8) {
                    if showAgentAvatar, let agent = store.agent(forId: row.agentId) {
                        OpenClawAgentAvatarBadge(agent: agent, size: 18)
                    } else {
                        Image(systemName: row.isArchived ? "archivebox" : (row.iconName ?? row.zone.systemImage))
                            .font(Font.hq(.caption))
                            .foregroundStyle(row.isArchived ? Color.hqLabel3 : Color.hqLabel2)
                            .frame(width: 16)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.displayTitle)
                            .font(Font.hq(.subheadline).weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(row.isArchived ? Color.hqLabel2 : Color.hqLabel)
                            .lineLimit(1)

                        if row.isSnoozed(), let wake = row.snoozedUntil {
                            Text("Wakes \(Date(timeIntervalSince1970: wake).formatted(date: .abbreviated, time: .shortened))")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        } else if (store.showMessagePreview || row.zone == .coding), let line = row.secondaryLine {
                            Text(line)
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    trailingIndicators(for: row)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.hqTint.opacity(0.12) : Color.clear)
        )
        .opacity(row.isArchived ? 0.65 : 1.0)
        .contextMenu { sessionContextMenu(for: row) }
    }

    @ViewBuilder
    private func trailingIndicators(for row: OpenClawSessionRow) -> some View {
        HStack(spacing: 6) {
            if row.hasDraft {
                Image(systemName: "pencil")
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel2)
            }

            if row.childCount > 0 && !store.expandedParentSessionKeys.contains(row.key) {
                Text("\(row.childCount)")
                    .font(Font.hq(.caption2).monospacedDigit())
                    .foregroundStyle(Color.hqLabel3)
            }

            if let att = row.attention {
                Button {
                    attentionPopoverRow = row
                } label: {
                    Image(systemName: att.systemImage)
                        .font(Font.hq(.caption))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(att.title)
            } else if row.isActiveWork {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel(row.subagentsWorking && !row.isRunning ? "Subagents working" : "Running")
            } else if row.isQueued {
                Image(systemName: "clock")
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel2)
            }

            if row.unreadCount > 0 && !row.isArchived {
                if row.unreadCount == 1 {
                    Circle()
                        .fill(Color.hqTint)
                        .frame(width: 7, height: 7)
                } else {
                    Text("\(row.unreadCount)")
                        .font(Font.hq(.caption2).weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.hqTint, in: Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private func sessionContextMenu(for row: OpenClawSessionRow) -> some View {
        if !row.isMain && !row.isSubagent {
            Button {
                Task { await store.setPinned(row.key, pinned: !row.isPinned) }
            } label: {
                Label(row.isPinned ? "Unpin" : "Pin", systemImage: row.isPinned ? "pin.slash" : "pin")
            }
        }

        Button {
            renameDraft = row.customName ?? row.displayTitle
            renamingSession = row
        } label: {
            Label("Rename…", systemImage: "pencil")
        }

        Button {
            Task { await store.markRead(row.key, unread: row.unreadCount == 0) }
        } label: {
            Label(row.unreadCount == 0 ? "Mark as Unread" : "Mark as Read",
                  systemImage: row.unreadCount == 0 ? "envelope.badge" : "envelope.open")
        }

        if !row.isMain && !row.isArchived {
            if row.isSnoozed() {
                Button {
                    Task { await store.snoozeSession(row.key, until: nil) }
                } label: {
                    Label("Wake Session", systemImage: "sun.max")
                }
            } else {
                Menu {
                    ForEach(OpenClawSnoozePreset.availablePresets(), id: \.preset.id) { item in
                        Button {
                            Task {
                                await store.snoozeSession(row.key, until: item.wakeAt)
                                showUndo("Snoozed \"\(row.displayTitle)\"") {
                                    Task { await store.snoozeSession(row.key, until: nil) }
                                }
                            }
                        } label: {
                            Text("\(item.preset.title) · \(item.wakeAt.formatted(date: .omitted, time: .shortened))")
                        }
                    }
                } label: {
                    Label("Snooze", systemImage: "moon.zzz")
                }
            }
        }

        if !row.isMain {
            Button {
                let targetArchive = !row.isArchived
                Task {
                    await store.setArchived(row.key, archived: targetArchive)
                    if targetArchive {
                        showUndo("Archived \"\(row.displayTitle)\"") {
                            Task { await store.setArchived(row.key, archived: false) }
                        }
                    }
                }
            } label: {
                Label(row.isArchived ? "Restore" : "Archive",
                      systemImage: row.isArchived ? "arrow.uturn.backward" : "archivebox")
            }
        }

        if !row.isMain {
            Menu {
                ForEach(store.customGroups) { group in
                    Button {
                        Task { await store.moveSession(row.key, toGroup: group.id) }
                    } label: {
                        HStack {
                            Text(group.name)
                            if row.customGroupId == group.id { Image(systemName: "checkmark") }
                        }
                    }
                }
                if row.customGroupId != nil {
                    Button {
                        Task { await store.moveSession(row.key, toGroup: nil) }
                    } label: {
                        Label("Remove from Group", systemImage: "folder.badge.minus")
                    }
                }
                Divider()
                Button {
                    showNewGroupAlert = true
                } label: {
                    Label("New Group…", systemImage: "folder.badge.plus")
                }
            } label: {
                Label("Move to Group", systemImage: "folder")
            }
        }

        Divider()

        Button {
            Task {
                if let forkedKey = try? await store.forkSession(row.key) {
                    actions.onOpenSession(forkedKey, row.agentId)
                }
            }
        } label: {
            Label("Fork Conversation", systemImage: "tuningfork")
        }

        Button {
            Task { await store.compactSession(row.key) }
        } label: {
            Label("Compact Session", systemImage: "arrow.down.right.and.arrow.up.left")
        }

        Button {
            Task { await store.resetSession(row.key) }
        } label: {
            Label("Reset Session", systemImage: "arrow.counterclockwise")
        }

        if !row.isMain {
            Divider()
            Button(role: .destructive) {
                deleteTarget = row
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    // MARK: Footer & Undo

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                actions.onOpenHomeDock(false)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(Font.hq(.subheadline))
                    Text("Home Dock")
                        .font(Font.hq(.caption).weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.hqGroupedCard, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Talk to your Home agent")

            Spacer(minLength: 4)

            Button {
                actions.onOpenGatewaySwitcher()
            } label: {
                Image(systemName: "server.rack")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch gateway")

            Button {
                actions.onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func undoBar(_ message: String, undo: @escaping () -> Void) -> some View {
        HStack {
            Text(message)
                .font(Font.hq(.caption))
                .lineLimit(1)
            Spacer()
            Button("Undo") {
                undo()
                undoBanner = nil
            }
            .font(Font.hq(.caption).weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.hqGroupedCard)
    }

    private func showUndo(_ message: String, undo: @escaping () -> Void) {
        undoBanner = (message, undo)
        Task {
            try? await Task.sleep(for: .seconds(5))
            if undoBanner?.message == message { undoBanner = nil }
        }
    }
}

// MARK: - Shared Small Components

struct OpenClawAgentAvatarBadge: View {
    let agent: OpenClawAgentSummary?
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.hqTint.opacity(0.18))
                .frame(width: size, height: size)
            Text(agent?.avatarGlyph ?? "A")
                .font(Font.hqSystem(size: size * 0.5, weight: .semibold))
                .foregroundStyle(Color.hqTint)
        }
        .accessibilityHidden(true)
    }
}

private struct OpenClawAttentionPreviewSheet: View {
    let row: OpenClawSessionRow
    let attention: OpenClawAttentionPreview
    let onOpen: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: attention.systemImage)
                        .font(Font.hq(.title3))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.displayTitle)
                            .font(Font.hq(.headline))
                        if attention.count > 1 {
                            Text("+\(attention.count - 1) more waiting")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
                Text(attention.title)
                    .font(Font.hq(.body))
                if let detail = attention.detail, !detail.isEmpty {
                    Text(detail)
                        .font(Font.hq(.caption).monospaced())
                        .foregroundStyle(Color.hqLabel2)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer()
                Button {
                    onOpen()
                } label: {
                    Text("Open Conversation")
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
            .navigationTitle("Needs Attention")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
