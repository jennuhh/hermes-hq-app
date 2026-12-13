// OpenClaw’s full session inventory. Keep the everyday Chats list focused on conversations.
import SwiftUI
import UIKit

@MainActor enum OpenClawManageSessions {
    static func present(from host: SessionsViewController, services: any AppServices) {
        guard let pages = services as? PagesServices, let client = pages.gateway,
              client.account.isOpenClaw, client.account.id == services.account?.id else { return }
        let model = OpenClawSessionDirectory(client: client, bots: pages.bots, readOnly: pages.readOnlyGateway) { [weak services] in
            guard services?.account?.id == client.account.id else { return }
            services?.refreshSessions()
        }
        let navigation = UINavigationController()
        let page = MorePageController(title: "Manage Sessions", identifier: "openclaw.manage.page",
            SessionDirectoryView(model: model) { [weak navigation, weak host, weak services] session in
                model.clearSaveError()
                let detail = ManagedSessionDetail(model: model, session: session) { [weak navigation, weak host, weak services] in
                    navigation?.dismiss(animated: true) { [weak host, weak services] in
                        guard let services, services.account?.id == client.account.id else { return }
                        let summary = services.sessions.first { $0.id == session.id && $0.profile == session.row.agentId }
                        host?.openChat(summary ?? session.chat)
                    }
                } tools: { [weak navigation] in
                    navigation?.pushViewController(OpenClawSessionWorkspaceScreen.make(
                        client: client, account: client.account, sessionKey: session.id, title: session.title), animated: true)
                }
                let controller = MorePageController(title: "Session", identifier: "openclaw.manage.detail", detail)
                navigation?.pushViewController(controller, animated: true)
            })
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        let close = UIBarButtonItem.hqClose(action: UIAction { [weak navigation] _ in navigation?.dismiss(animated: true) })
        close.accessibilityIdentifier = "sheet.close"
        page.navigationItem.hqPlaceClose(close)
        navigation.setViewControllers([page], animated: false)
        SheetStyle.apply(navigation, from: host, detents: [.large()])
        host.present(navigation, animated: true)
    }
}

private struct SessionDirectoryView: View {
    @Bindable var model: OpenClawSessionDirectory
    let select: (OpenClawManagedSession) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showProgress = false
    @State private var changes = 0

    var body: some View {
        let matches = model.filtered
        OCPage {
            OCSearchField("Search names, keys or models", text: $model.query)
                .disabled(model.applying)
                .accessibilityIdentifier("openclaw.manage.search")
            OCSeg("Sessions", options: OpenClawSessionDirectory.Scope.allCases.map { ($0.rawValue, $0) },
                  selection: $model.scope, fills: true)
            .disabled(model.applying)
            if let error = model.selectionError { OCNotice(error, tone: .warn) }
            if let error = model.loadError {
                OCNotice(model.loaded ? "Showing saved sessions. \(error)" : error, tone: .warn) {
                    Button("Try Again") { Task { await model.load() } }.ocButton(.outline).disabled(model.loading)
                }
            }
            if model.loaded {
                OCSection(model.scope == .all ? "Sessions" : model.scope.rawValue, count: matches.count) {
                    if model.selecting || (model.canSelect && matches.contains { !$0.row.isMain }) {
                        Button(model.selecting ? "Cancel" : "Select") {
                            if model.selecting { model.endSelection() } else { model.beginSelection() }
                        }
                        .accessibilityIdentifier("openclaw.manage.select")
                        .font(OCLook.rowNote).frame(minHeight: dp(DeviceWord.isMac ? 28 : 44))
                        .disabled(model.applying)
                    }
                    Menu {
                        Picker("Sort by", selection: $model.sort) {
                            ForEach(OpenClawSessionDirectory.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        HStack(spacing: dp(4)) {
                            Image(systemName: "arrow.up.arrow.down")
                            if !typeSize.isAccessibilitySize { Text(model.sort.rawValue) }
                        }
                        .font(OCLook.rowNote).frame(minHeight: dp(DeviceWord.isMac ? 28 : 44))
                    }
                    .accessibilityLabel("Sort by \(model.sort.rawValue)")
                } content: {
                    if !matches.isEmpty {
                        let repeated = Dictionary(grouping: matches, by: { $0.title.lowercased() }).filter { $0.value.count > 1 }
                        LazyVStack(spacing: 0) {
                            ForEach(matches) { session in
                                if session.id != matches.first?.id { OCDivider() }
                                directoryButton(session, showKey: !model.query.isEmpty || repeated[session.title.lowercased()] != nil)
                            }
                        }.ocCardBack()
                    } else if model.rows.isEmpty {
                        OCCard { OCEmpty("No sessions yet", message: "Chats and automation runs on this gateway will appear here.", systemImage: "bubble.left.and.bubble.right") }
                    } else {
                        OCCard {
                            OCEmpty("No matching sessions", message: model.hasMore ? "Search covers the sessions loaded so far." : nil,
                                    systemImage: "magnifyingglass") {
                                if !model.query.isEmpty {
                                    Button("Clear Search") { model.query = "" }.ocButton()
                                } else {
                                    Button("Show All Sessions") { model.scope = .all }.ocButton()
                                }
                            }
                        }
                    }
                    if model.hasMore {
                        Button("Load More Sessions") { Task { await model.load(more: true) } }
                            .ocButton(.secondary, fullWidth: true).disabled(model.loading)
                    }
                }
            } else if showProgress && model.loading {
                MoreSkeleton(label: "Loading sessions…")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.selecting {
                VStack(spacing: dp(8)) {
                    if model.selected.isEmpty {
                        Text("Select up to 100 open or archived sessions. Main chats stay open.")
                            .font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                    } else {
                        let action = model.restoring ? "Unarchive" : "Archive"
                        Button {
                            Task { await model.applyArchive() }
                        } label: {
                            if model.applying { ProgressView() }
                            Text("\(action) Selected (\(model.selected.count))")
                        }
                        .ocButton(.primary, fullWidth: true)
                        .disabled(model.applying || model.loading)
                        .accessibilityIdentifier("openclaw.manage.archive")
                    }
                }
                .frame(maxWidth: .infinity).padding(dp(16)).background(.regularMaterial)
            }
        }
        .task { await model.load() }
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { showProgress = true }
        }
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["sessions.changed"]) { _ in changes &+= 1 }
        .task(id: changes) {
            guard changes != 0 else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await model.load() }
        }
    }

    private func directoryButton(_ session: OpenClawManagedSession, showKey: Bool) -> some View {
        let selected = model.selected.contains(session.id)
        return Button {
            if model.selecting { model.toggle(session) } else { select(session) }
        } label: {
            SessionDirectoryRow(session: session, agent: model.agent(session), head: model.head(session),
                                showKey: showKey, selecting: model.selecting, selected: selected)
        }
        .ocPress()
        .disabled(model.selecting && !model.canToggle(session))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("openclaw.manage.session.\(session.id)")
    }
}

private struct SessionDirectoryRow: View {
    let session: OpenClawManagedSession
    let agent: String
    let head: JSONValue?
    let showKey: Bool
    let selecting: Bool
    let selected: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let expanded = typeSize.isAccessibilitySize
        HStack(spacing: dp(12)) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? OCColor.accentText : Color.hqLabel2).accessibilityHidden(true)
            } else if !expanded {
                HeadImage(raw: head, profile: session.row.agentId, size: dp(28))
                    .frame(width: dp(28), height: dp(28))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: dp(4)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text(session.title).font(OCLook.rowTitle.weight(.medium)).foregroundStyle(Color.hqLabel)
                        .lineLimit(expanded ? nil : 2).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if !expanded, let time = session.row.updatedAt {
                        Text(Date(timeIntervalSince1970: time), format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                            .font(OCLook.rowNote).monospacedDigit().foregroundStyle(Color.hqLabel2)
                    }
                }
                if showKey && session.title != session.id {
                    Text(session.id).font(OCLook.mono).lineLimit(expanded ? nil : 2).truncationMode(.middle)
                        .foregroundStyle(Color.hqLabel2)
                }
                if expanded, let time = session.row.updatedAt {
                    Text(Date(timeIntervalSince1970: time), format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                        .font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                }
                OCChipFlow {
                    let summary = [agent, session.kind, session.tokenText].compactMap { $0 }.joined(separator: " · ")
                    Text(summary).monospacedDigit().foregroundStyle(Color.hqLabel2)
                    if session.status != "Idle" { OCChip(session.status, tone: session.tone, dot: session.working) }
                }.font(OCLook.rowNote)
            }
            if !expanded && !selecting {
                Image(systemName: "chevron.right").font(OCLook.rowNote).foregroundStyle(Color.hqLabel3).accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, dp(16)).padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private extension OpenClawManagedSession {
    var tone: OCTone {
        if status == "Needs you" { return .warn }
        if ["Failed", "Error"].contains(status) { return .bad }
        return working && !row.isArchived ? .ok : .neutral
    }

    var tokenText: String? {
        guard let tokens else { return nil }
        let amount = tokens.formatted(.number.notation(.compactName))
        return "\(estimated ? "≈" : "")\(amount) tokens"
    }
}

private struct ManagedSessionDetail: View {
    @Bindable var model: OpenClawSessionDirectory
    let session: OpenClawManagedSession
    let openChat: () -> Void
    let tools: () -> Void
    @State private var copied = false

    var body: some View {
        let current = model.rows.first { $0.id == session.id && $0.sessionId == session.sessionId }
        OCPage {
            if let current {
                OCPageHead(title: current.title, subtitle: "\(model.agent(current)) · \(current.kind)") {
                    OCChip(current.status, tone: current.tone)
                }
                VStack(alignment: .leading, spacing: dp(8)) {
                    Text(current.id).font(OCLook.mono).textSelection(.enabled).foregroundStyle(Color.hqLabel2)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: dp(8)) { actions.fixedSize() }
                        VStack(alignment: .leading, spacing: dp(8)) { actions }
                    }
                }
                OCSection("Session details") {
                    OCRows {
                        if let model = current.model { OCRow("Model", value: model) }
                        if let group = current.row.customGroupId { OCRow("Group", value: group) }
                        if let channel = current.row.channelSource { OCRow("Channel", value: channel) }
                        if let updated = current.row.updatedAt {
                            OCRow("Updated", value: Date(timeIntervalSince1970: updated).formatted(date: .abbreviated, time: .shortened))
                        }
                        if let path = current.row.workspacePath { OCRow("Workspace", subtitle: path) }
                        if let used = current.tokens {
                            VStack(alignment: .leading, spacing: dp(6)) {
                                let capacity = current.capacity.map { " of \($0.formatted())" } ?? ""
                                Text("\(current.estimated ? "About " : "")\(used.formatted())\(capacity) tokens")
                                    .font(OCLook.rowTitle).monospacedDigit().foregroundStyle(Color.hqLabel)
                                if let total = current.capacity {
                                    ProgressView(value: min(1, Double(used) / Double(total))).accessibilityHidden(true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(dp(16))
                        }
                    }
                }
                if let error = model.saveError { OCNotice(error, tone: .bad) }
                OCSection("Session settings", hint: model.allows(.thinkingLevel)
                          ? "Changes apply to this session. Default uses the gateway setting." : "This connection can view session settings only.") {
                    OCRows {
                        ForEach(OpenClawSessionOption.allCases, id: \.self) { field in
                            option(field, current: current)
                        }
                    }
                }
            } else {
                OCCard { OCEmpty("This session changed", message: "Go back to the list to open the latest session.", systemImage: "arrow.clockwise") }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Open Chat", action: openChat).ocButton(.primary)
        Button("Session Tools", action: tools).ocButton()
        Button {
            UIPasteboard.general.string = session.id
            copied = true
            Haptics.play(.success)
            HQAnnounce.say("Session key copied")
        } label: { Label(copied ? "Copied" : "Copy Key", systemImage: copied ? "checkmark" : "doc.on.doc").labelStyle(.iconOnly) }
        .ocButton(.secondary, iconOnly: true)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    @ViewBuilder private func option(_ field: OpenClawSessionOption, current: OpenClawManagedSession) -> some View {
        let value = current.overrides[field.rawValue] ?? .null
        let name = field.choices.first { $0.value == value }?.title ?? value.string ?? "Default"
        if model.allows(field) {
            Menu {
                ForEach(field.choices, id: \.title) { choice in
                    Button {
                        Task { await model.set(field, to: choice.value, for: current) }
                    } label: {
                        if choice.value == value { Label(choice.title, systemImage: "checkmark") }
                        else { Text(choice.title) }
                    }
                }
            } label: {
                OCRow(field.title, trailing: {
                    if model.saving == field { ProgressView() }
                    Text(name).foregroundStyle(OCColor.accentText)
                    Image(systemName: "chevron.up.chevron.down").font(OCLook.rowNote)
                })
            }
            .accessibilityLabel(field.title).accessibilityValue(name)
            .accessibilityIdentifier("openclaw.manage.option.\(field.rawValue)")
            .disabled(model.saving != nil || model.loading)
        } else {
            OCRow(field.title, value: name)
        }
    }
}
