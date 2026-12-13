// Capabilities › Connectors (docs/spec/3x-capabilities.md §5): the list, and a page per connector with its status,
// sign-in, its tools (a draft saved as tool rules) and Advanced.

import SwiftUI
import UIKit

// [directory] The tab's sections (ConnectorsSections) live in ConnectorDirectory.swift.

struct ConnectorRow: View {
    let server: McpServer
    var title: String? = nil   // [directory] the catalog's name for it ("Linear"), else the config key
    var entry: McpCatalogEntry? = nil
    let busy: Bool
    let readOnly: Bool
    let toggle: (Bool) -> Void
    let open: () -> Void

    /// A plugin's connector is switched with its plugin, not here.
    private var viaPlugin: Bool { server.source == "plugin" }

    /// [connectors-ux] "Connected · 12 tools", "Off", "Needs sign-in"; a plugin's ends "· Plugin" (its page names it).
    static func words(_ server: McpServer) -> String {
        var line = CapabilitiesModel.statusLine(server)
        if server.source == "plugin", let cut = line.range(of: " · Added by the ") { line = String(line[..<cut.lowerBound]) + " · Plugin" }
        return line
    }

    /// [connector-rows] Owner 2026-11-10 (design pick 26): the row drops the word "Connected" (its green dot says
    /// it) and starts at the tool count, "12 tools · Plugin". Every other state keeps its words; VoiceOver, which
    /// has no dot, still hears the whole line.
    static func shownWords(_ server: McpServer) -> String {
        let line = words(server)
        return line.hasPrefix("Connected · ") ? String(line.dropFirst("Connected · ".count)) : line
    }

    var body: some View {
        // [mac] Stress test 2026-10-28 #22, #92, and [connectors-ux] on every device: a row carries a switch or a chevron,
        // not both (the whole row opens the page). A plugin's connector has no switch here at all: it was a dimmed one
        // with a line under it saying why ("Turned on and off with its plugin."), which read as broken in dark. Its
        // page says which plugin and opens Plugins.
        let switchable = !readOnly && !viaPlugin
        HStack(spacing: dp(16)) {
            Button(action: open) {
                HStack(spacing: dp(12)) {
                    CatalogLogo(server: server, entry: entry, size: 34)   // [directory]
                    VStack(alignment: .leading, spacing: dp(2)) {
                        Text(title ?? server.name).font(Font.hq(.body, weight: SkillRowMetrics.titleWeight)).foregroundStyle(Color.hqLabel)   // [mac] regular on the Mac, as Skills' names (Mac polish #95)
                        ConnectorStatusLine(words: Self.shownWords(server), tone: ConnectorTone.of(server))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Self.words(server))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !switchable {
                        SettingsChevron()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("connector-row-\(server.name)")
            if switchable {
                Toggle("", isOn: Binding(get: { server.enabled }, set: { toggle($0) }))
                    .labelsHidden()
                    .hqMacRowSwitch()   // [mac] Stress test 2026-10-28 round 6
                    .disabled(busy)
                    .accessibilityLabel(title ?? server.name)
                    .accessibilityIdentifier("mcp-switch-\(server.name)")
            }
        }
        .padding(.vertical, Theme.isDesktop ? dp(4) : 0) // [compact] iOS look: the list row's own inset only
    }
}

// MARK: - Page model

@MainActor @Observable
final class ConnectorPageModel {
    let parent: CapabilitiesModel
    let name: String
    let profile: String
    let bot: String
    @ObservationIgnored weak var presenter: UIViewController?
    @ObservationIgnored var onGone: (() -> Void)?

    enum ToolsState: Equatable { case idle, reading, failed, loaded }
    var toolsState = ToolsState.idle
    var tools: [McpTool] = []
    /// The saved entry's rules (nil until read) and the draft of names switched off.
    var entry: JSONValue?
    var entryRead = false
    var redacted = false
    var savedOff: Set<String> = []
    var draftOff: Set<String> = []
    /// Each tool's level (`Always allow`, `Auto-review`, `Needs approval`, `Blocked`): the saved one and the draft.
    var savedPermissions: [String: McpToolPermission] = [:]
    var draftPermissions: [String: McpToolPermission] = [:]
    /// The level a tool had before it was switched off in this draft: switching it back on brings that back.
    var lastEnabledPermission: [String: McpToolPermission] = [:]
    var permissionFilter: McpToolPermission? = nil
    /// Whether this computer's add-on enforces the asking levels (`CapabilitiesStore.addOnEnforcesToolLevels`).
    /// While it doesn't, the page offers on and off only: a level nobody enforces would be a promise the app
    /// can't keep. Levels already stored are left as they are.
    var levels = false
    /// False when that computer's Hermes is too old to ask: a tool set to ask is refused there, and the page says so.
    var levelsCanAsk = true
    var saving = false
    var checking = false
    var signingIn = false
    var probeError: String?
    var needsAuthProbe = false
    var search = ""
    /// Kept on screen when a save lost the connector, so the owner can read what it was (§5.5-b step 5).
    var lostEntry: JSONValue?
    /// Back was tapped while a Save was on its way: the page leaves when the gateway has answered (3x §17.5 f).
    @ObservationIgnored var leaveAfterSave = false
    @ObservationIgnored var onSaved: (() -> Void)?
    /// The draft or a save changed: the page re-reads whether swipe-back is allowed.
    @ObservationIgnored var lockChanged: (() -> Void)?
    @ObservationIgnored private var signIn: McpSignIn?

    init(parent: CapabilitiesModel, server: McpServer) {
        self.parent = parent
        name = server.name
        profile = parent.profile
        bot = parent.botName
    }

    var store: CapabilitiesStore? { parent.store }
    var server: McpServer? { parent.profile == profile ? parent.servers?.first { $0.name == name } : nil }
    var isPlugin: Bool { server?.source == "plugin" }
    var readOnly: Bool { parent.readOnly }
    var canEditTools: Bool { !isPlugin && !readOnly && !redacted && entry != nil }
    var dirty: Bool { draftOff != savedOff || draftPermissions != savedPermissions }

    enum Status { case ok, probing, off, needsAuth, error, unknown }
    var status: Status {
        guard let server else { return .unknown }
        if !server.enabled { return .off }
        if needsAuthProbe || ServerIssues.kind(of: server) == .needsAuth { return .needsAuth }
        switch server.status {
        case "connected": return .ok
        case "connecting": return .probing
        case "failed": return .error
        default: return .unknown
        }
    }

    /// True when the server connected anonymously for public tools (e.g. Shop Pay catalog search) and has no saved OAuth token yet.
    var needsOptionalSignIn: Bool {
        guard let server else { return false }
        return status == .ok && McpCatalog.supportsOptionalSignIn(server.name, url: server.url) && server.oauthTokensPresent != true
    }

    /// `canAuthenticate`: a URL server without custom headers, signed in with OAuth (or with no sign-in set, when it asks).
    var canAuthenticate: Bool {
        guard let server, !isPlugin, !readOnly, server.url != nil || server.transport == "http", !server.hasHeaders else { return false }
        if server.auth == "oauth" {
            return status == .needsAuth || status == .error || needsOptionalSignIn
        }
        return (server.auth ?? "").isEmpty && status == .needsAuth
    }

    var reason: String? {
        guard let server else { return nil }
        switch status {
        case .off: return "Turn it on to read the tools it brings."
        case .needsAuth: return "Sign in to let this server answer."
        case .ok where needsOptionalSignIn:
            return "Catalog search works without signing in. Sign in to your Shop account for saved addresses, Shop Pay checkout, and order tracking."
        case .error: return ConnectorTitle.failureDetail(probeError ?? "", hasCommand: server.command != nil || server.transport == "stdio",
                                                         hasURL: server.url != nil || server.transport == "http")
        default: return nil
        }
    }

    var confirmedEnabled: Bool {
        server?.enabled == true && !parent.mcpToggling.contains(name)
    }

    @ObservationIgnored private var probeGeneration = 0
    @ObservationIgnored private var probeTask: Task<Void, Never>?

    private(set) var desiredEnabled: Bool?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var appearance = 0

    func appear() {
        active = true
        appearance &+= 1
        let generation = appearance
        Task {
            guard generation == appearance else { return }
            await readLevels()
            guard !Task.isCancelled, generation == appearance else { return }
            await readEntry()
            guard !Task.isCancelled, generation == appearance else { return }
            if confirmedEnabled && toolsState == .idle { await readTools() }
        }
    }

    private func readLevels() async {
        #if DEBUG
        // Simulator and UI tests: `-HQDebugToolLevels YES` shows the levels without an add-on behind them.
        if UserDefaults.standard.bool(forKey: "HQDebugToolLevels") { levels = true; return }
        #endif
        guard let store, !isPlugin else { return }
        let generation = appearance
        let answer = await store.addOnToolLevels()
        guard !Task.isCancelled, generation == appearance else { return }
        levels = answer.enforced
        levelsCanAsk = answer.asks
        if !answer.enforced { permissionFilter = nil }
    }

    func disappear() {
        active = false
        appearance &+= 1
        invalidateProbe()
        cancelSignIn()
    }

    private func invalidateProbe() {
        probeGeneration &+= 1
        probeTask?.cancel()
        if toolsState == .reading { toolsState = .idle }
        probeTask = nil
    }

    private func cancelSignIn() {
        signIn?.cancel()
        signIn = nil
        signingIn = false
    }

    func readEntry() async {
        let generation = appearance
        guard let store, !isPlugin else { entryRead = true; return }
        do {
            let value = try await store.mcpEntry(name, profile: profile)
            guard !Task.isCancelled, generation == appearance else { return }
            entry = value
            redacted = value.map(McpToolFilter.looksRedacted) ?? false
            entryRead = true
            applyRules()
        } catch {
            guard !Task.isCancelled, generation == appearance else { return }
            entryRead = true
        }
    }

    private func applyRules() {
        let names = tools.map(\.name)
        let perms = McpToolFilter.permissions(entry, discovered: names)
        let off = Set(names.filter { perms[$0] == .blocked })
        let wasDirty = dirty
        savedOff = off
        savedPermissions = perms
        if !wasDirty {
            draftOff = off
            draftPermissions = perms
        }
    }

    func readTools(refresh: Bool = false) async {
        guard !Task.isCancelled, active, let store, confirmedEnabled, !signingIn,
              refresh || status != .needsAuth, toolsState != .reading else { return }
        let generation = probeGeneration
        toolsState = .reading
        let task = Task { await self.probe(store, generation: generation, refresh: refresh) }
        probeTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if generation == probeGeneration {
            probeTask = nil
            if toolsState == .reading { toolsState = .idle }
        }
    }

    private func probe(_ store: CapabilitiesStore, generation: Int, refresh: Bool) async {
        guard !Task.isCancelled, generation == probeGeneration, confirmedEnabled else { return }
        let start = ContinuousClock.now
        do {
            let probe = try await store.mcpTest(name, profile: profile, refresh: refresh)
            guard !Task.isCancelled, generation == probeGeneration, confirmedEnabled else { return }
            if probe.needsSignIn {
                needsAuthProbe = true; toolsState = .idle
                AppLog.trace("connect", "connector \(name) probe: needs auth")
                return
            }
            needsAuthProbe = false
            if probe.ok {
                tools = probe.tools
                probeError = nil
                toolsState = .loaded
                applyRules()
                ServerIssues.shared.clear(profile: profile, name: name)
                AppLog.trace("connect", "connector \(name) probe ok in \(AppLog.ms(since: start)) ms: \(probe.tools.count) tools")
            } else {
                probeError = probe.error
                toolsState = .failed
                AppLog.note("connect", "connector \(name) probe failed in \(AppLog.ms(since: start)) ms: \(probe.error ?? "")")
            }
        } catch {
            guard !Task.isCancelled, generation == probeGeneration, confirmedEnabled else { return }
            probeError = CapabilitiesStore.detail(error)
            toolsState = .failed
            AppLog.note("connect", "connector \(name) probe errored after \(AppLog.ms(since: start)) ms: \(probeError ?? "")")
        }
    }

    /// "Try Again" / "Check Now": probe, then re-read the status.
    func check() {
        guard !checking else { return }
        checking = true
        let generation = probeGeneration
        Task {
            defer { checking = false }
            guard generation == probeGeneration else { return }
            await readTools()
            guard !Task.isCancelled, generation == probeGeneration, confirmedEnabled else { return }
            await parent.reloadServers()
        }
    }

    // Keep the switch responsive, but serialize writes. Only the final acknowledged
    // state can start discovery, even if SwiftUI never rendered the intermediate off.
    func setEnabled(_ on: Bool) {
        guard let server, let service = parent.service, !isPlugin, !readOnly,
              desiredEnabled != nil || !parent.mcpToggling.contains(name) else { return }
        Haptics.play(.selection)
        let writing = desiredEnabled != nil
        desiredEnabled = on
        invalidateProbe()
        cancelSignIn()
        if !on {
            ServerIssues.shared.clear(profile: profile, name: name)
            tools = []; toolsState = .idle; needsAuthProbe = false
        }
        guard !writing else { return }
        parent.mcpToggling.insert(name)
        Task {
            while let target = desiredEnabled, parent.profile == profile {
                do {
                    try await service.setMcp(name, enabled: target, profile: profile)
                    if parent.profile == profile, let index = parent.servers?.firstIndex(where: { $0.name == name }) {
                        parent.servers?[index].enabled = target
                    }
                } catch {
                    guard desiredEnabled == target else { continue }
                    if active, parent.profile == profile {
                        FailureAlert.present(title: "Couldn’t Change \(name)", reason: CapabilitiesStore.detail(error),
                                             detail: "\(error)", from: presenter) { [weak self] in self?.setEnabled(target) }
                    }
                    break
                }
                guard desiredEnabled == target, parent.profile == profile else { continue }
                await parent.reloadServers()
                if desiredEnabled == target { break }
            }
            desiredEnabled = nil
            parent.mcpToggling.remove(name)
            if active, confirmedEnabled, toolsState == .idle { await readTools() }
        }
    }

    func startSignIn() {
        guard let store, confirmedEnabled, !signingIn else { return }
        signingIn = true
        let flow = McpSignIn(store: store)
        signIn = flow
        let start = ContinuousClock.now
        AppLog.trace("connect", "connector \(name) sign-in started")
        Task {
            guard signIn === flow else { return }
            guard confirmedEnabled else { cancelSignIn(); return }
            let outcome = await flow.run(server: name, profile: profile, serverURL: server?.url, window: presenter?.view.window)
            guard signIn === flow else { return }
            defer { if signIn === flow { cancelSignIn() } }
            guard !Task.isCancelled, confirmedEnabled else { return }
            switch outcome {
            case .signedIn:
                AppLog.trace("connect", "connector \(name) sign-in ok in \(AppLog.ms(since: start)) ms")
                Haptics.play(.success)
                needsAuthProbe = false
                ServerIssues.shared.clear(profile: profile, name: name)
                invalidateProbe()
                toolsState = .idle
                let generation = probeGeneration
                await store.reloadMcp()
                guard !Task.isCancelled, generation == probeGeneration, confirmedEnabled else { return }
                await parent.reloadServers()
                guard !Task.isCancelled, generation == probeGeneration, confirmedEnabled else { return }
                cancelSignIn()
                await readTools(refresh: true)
            case .cancelled:
                AppLog.trace("connect", "connector \(name) sign-in cancelled after \(AppLog.ms(since: start)) ms")
            case .failed(let reason):
                AppLog.note("connect", "connector \(name) sign-in failed after \(AppLog.ms(since: start)) ms: \(reason)")
                FailureAlert.present(title: "Couldn’t Sign In to \(name)", reason: reason, from: presenter)
            }
        }
    }

    // MARK: Tool rules & per-tool levels (a draft)

    var shownTools: [McpTool] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return tools.filter { tool in
            if let filter = permissionFilter, permission(for: tool.name) != filter { return false }
            guard !q.isEmpty else { return true }
            return tool.name.localizedCaseInsensitiveContains(q) || tool.description.localizedCaseInsensitiveContains(q)
        }
    }

    func permission(for tool: String) -> McpToolPermission {
        if let draft = draftPermissions[tool] { return draft }
        if draftOff.contains(tool) { return .blocked }
        return McpToolFilter.permission(entry, tool)
    }

    func count(for level: McpToolPermission) -> Int {
        tools.reduce(0) { $0 + (permission(for: $1.name) == level ? 1 : 0) }
    }

    var changedCount: Int {
        tools.reduce(0) { count, tool in
            let saved = savedPermissions[tool.name] ?? (savedOff.contains(tool.name) ? .blocked : .alwaysAllow)
            return count + (permission(for: tool.name) != saved ? 1 : 0)
        }
    }

    /// The bar's line. With levels: what the draft asks for, "2 changes · 1 asks every time, 3 blocked". Without:
    /// the words the page has always used, "3 tools off, none back on".
    var draftSummary: String {
        let blocked = draftOff.count
        guard levels else {
            let back = savedOff.subtracting(draftOff).count
            return "\(CapabilitiesModel.plural(blocked, "tool", "tools")) off, \(back == 0 ? "none" : String(back)) back on"
        }
        let approval = count(for: .needsApproval), auto = count(for: .autoReview)
        var parts: [String] = []
        if approval > 0 { parts.append("\(approval) \(approval == 1 ? "asks" : "ask") every time") }
        if auto > 0 { parts.append("\(auto) auto-review") }
        if blocked > 0 { parts.append("\(blocked) blocked") }
        if parts.isEmpty { parts.append("all run without asking") }
        return "\(CapabilitiesModel.plural(changedCount, "change", "changes")) · " + parts.joined(separator: ", ")
    }

    /// What a tool comes back as when it is switched on again: the level it had before it was switched off in
    /// this draft, else the level stored under it. Never `.blocked`.
    private func restoredLevel(_ tool: String) -> McpToolPermission {
        let level = lastEnabledPermission[tool] ?? McpToolFilter.storedLevel(entry, tool)
        return level == .blocked ? .alwaysAllow : level
    }

    private func put(_ level: McpToolPermission, for tool: String) {
        let current = permission(for: tool)
        if level == .blocked {
            if current != .blocked { lastEnabledPermission[tool] = current }
            draftOff.insert(tool)
        } else {
            lastEnabledPermission[tool] = level
            draftOff.remove(tool)
        }
        draftPermissions[tool] = level
    }

    func setPermission(_ level: McpToolPermission, for tool: String) {
        guard !saving else { return }
        Haptics.play(.selection)
        put(level, for: tool)
        lockChanged?()
    }

    func setAllPermissions(_ level: McpToolPermission) {
        guard !saving else { return }
        Haptics.play(.selection)
        for tool in tools { put(level, for: tool.name) }
        lockChanged?()
    }

    func setTool(_ tool: String, on: Bool) {
        setPermission(on ? restoredLevel(tool) : .blocked, for: tool)
    }

    /// The All Tools switch. On brings back only the tools that are off, each at its own level: it never wipes the
    /// levels of the tools that were already on.
    func setAll(_ on: Bool) {
        guard !saving else { return }
        Haptics.play(.selection)
        for tool in tools {
            if !on { put(.blocked, for: tool.name) }
            else if permission(for: tool.name) == .blocked { put(restoredLevel(tool.name), for: tool.name) }
        }
        lockChanged?()
    }

    func discard() {
        draftOff = savedOff
        draftPermissions = savedPermissions
        lastEnabledPermission = [:]
        lockChanged?()
    }

    func save() {
        guard let store, dirty, !saving, canEditTools else { return }
        saving = true
        let discovered = tools.map(\.name)
        var policies: [String: McpToolPermission] = [:]
        for name in discovered { policies[name] = permission(for: name) }
        let disabled = discovered.filter { policies[$0] == .blocked }
        let before = entry
        lockChanged?()
        let start = ContinuousClock.now
        Task {
            var saved = false
            defer {
                saving = false
                lockChanged?()
                if leaveAfterSave { leaveAfterSave = false; if saved { onSaved?() } }
            }
            do {
                switch try await store.saveToolPolicies(name, permissions: policies, discovered: discovered, profile: profile) {
                case .saved, .unchanged:
                    Haptics.play(.success)
                    savedOff = draftOff
                    savedPermissions = draftPermissions
                    lastEnabledPermission = [:]
                    saved = true
                    await readEntry()
                    await parent.reloadServers()
                    AppLog.trace("connect", "connector \(name) tool policies saved in \(AppLog.ms(since: start)) ms, \(disabled.count) blocked of \(discovered.count)")
                case .gone:
                    AppLog.note("connect", "connector \(name) tool rules save: connector gone")
                    FailureAlert.present(title: "Couldn’t Save", reason: "This connector is no longer on your gateway.", from: presenter)
                    await parent.reloadServers()
                    onGone?()
                case .rolledBack(let reason):
                    AppLog.note("connect", "connector \(name) tool rules save rolled back: \(McpEntryMask.phone.text(reason))")
                    FailureAlert.present(title: "Couldn’t Save", reason: "Those tool rules were not saved. \(McpEntryMask.phone.text(reason))", from: presenter)
                    await parent.reloadServers()
                case .lost(let reason):
                    lostEntry = before
                    AppLog.note("connect", "connector \(name) tool rules save lost the entry: \(McpEntryMask.phone.text(reason))")
                    FailureAlert.present(title: "Couldn’t Save",
                                         reason: "\(name) was taken off \(bot) while saving and could not be put back. Add it again under Connectors.",
                                         detail: McpEntryMask.phone.text(reason), from: presenter)
                    await parent.reloadServers()
                }
            } catch let error as BotWriteError {
                if error.reason.contains("can be changed on the computer running Hermes") { redacted = true }
                AppLog.note("connect", "connector \(name) tool rules save failed after \(AppLog.ms(since: start)) ms: \(error.reason)")
                FailureAlert.present(title: "Couldn’t Save", reason: error.reason, from: presenter)
            } catch {
                let reason = McpEntryMask.phone.text(CapabilitiesStore.detail(error))
                AppLog.note("connect", "connector \(name) tool rules save failed after \(AppLog.ms(since: start)) ms: \(reason)")
                FailureAlert.present(title: "Couldn’t Save", reason: "Those tool rules were not saved. \(reason)",
                                     from: presenter)
            }
        }
    }

    func remove(then done: @escaping () -> Void) {
        guard let store else { return }
        let start = ContinuousClock.now
        Task {
            do {
                try await store.mcpRemove(name, profile: profile)
                await store.reloadMcp()
                ServerIssues.shared.clear(profile: profile, name: name)
                await parent.reloadServers()
                AppLog.trace("connect", "connector \(name) removed in \(AppLog.ms(since: start)) ms")
                Haptics.play(.success)
                done()
            } catch {
                let reason = McpEntryMask.phone.text(CapabilitiesStore.detail(error))
                AppLog.note("connect", "connector \(name) remove failed after \(AppLog.ms(since: start)) ms: \(reason)")
                FailureAlert.present(title: "Couldn’t Remove \(name)", reason: reason, from: presenter)
            }
        }
    }
}

// MARK: - Page

final class ConnectorPageController: UIHostingController<HQScaledRoot<ConnectorPageView>> {
    let page: ConnectorPageModel

    init(model: CapabilitiesModel, server: McpServer, router: SettingsRouter) {
        page = ConnectorPageModel(parent: model, server: server)
        super.init(rootView: HQScaledRoot(ConnectorPageView(page: page, router: router)))
        title = model.title(of: server)
        navigationItem.largeTitleDisplayMode = .never
        page.presenter = self
        page.onGone = { [weak self] in
            guard let self, let navigation = self.navigationController, let index = navigation.viewControllers.firstIndex(of: self), index > 0 else { return }
            navigation.popToViewController(navigation.viewControllers[index - 1], animated: true)
        }
        let refresh = UIAction(title: "Refresh Tools", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.page.check() }
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [refresh]))
        item.accessibilityLabel = "More"
        item.accessibilityIdentifier = "connector.more"
        navigationItem.rightBarButtonItem = item
        // [capabilities] 3x §17.5 f: leaving with unsaved tool changes asks first; while a Save is on its way, Back waits.
        navigationItem.backAction = UIAction { [weak self] _ in self?.leave() }
        page.onSaved = { [weak self] in self?.pop() }
        page.lockChanged = { [weak self] in self?.updateLock() }
    }

    private func pop() { hqBackOut() }

    /// Back: the question when there are unsaved changes (the words the plugin page uses), else straight back.
    func leave() {
        if page.saving { page.leaveAfterSave = true; return }
        guard page.dirty, page.canEditTools else { pop(); return }
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Discard Changes?", message: "Your changes to \(page.name)’s tools haven’t been saved.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Discard Changes", style: .destructive) { [weak self] _ in
            guard let self, !self.page.saving else { return }
            self.page.discard()
            self.pop()
        })
        alert.addAction(UIAlertAction(title: "Keep Editing", style: .cancel))
        present(alert, animated: true)
    }

    /// Swipe-back is held while there are unsaved changes or a Save is on its way (the app's rule for editors,
    /// `EditingPage.updateModalLock`): the Back button is then the one way out, and it asks.
    private func updateLock() {
        guard let navigation = navigationController, navigation.topViewController === self else { return }
        let free = !(page.dirty && page.canEditTools) && !page.saving
        navigation.interactivePopGestureRecognizer?.isEnabled = free
        navigation.interactiveContentPopGestureRecognizer?.isEnabled = free
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateLock()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // The recognizers belong to the stack: the next page gets them back.
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = true
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        page.appear()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || navigationController == nil { page.disappear() }
    }
}

struct ConnectorPageView: View {
    @Bindable var page: ConnectorPageModel
    let router: SettingsRouter

    var body: some View {
        List {
            if let server = page.server {
                header(server)
                status(server)
                if !page.readOnly, !page.isPlugin {
                    Section {
                        Toggle("On for \(page.bot)", isOn: Binding(get: { page.desiredEnabled ?? server.enabled }, set: { page.setEnabled($0) }))
                            .disabled(page.desiredEnabled == nil && page.parent.mcpToggling.contains(server.name))
                            .accessibilityIdentifier("connector-page-switch")
                    }
                }
                tools(server)
                Section {
                    Button {
                        router.push(ConnectorAdvancedController(page: page, router: router))
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: dp(4)) {
                                Text("Advanced").foregroundStyle(Color.hqLabel)
                                Text("The configuration and logs").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                            }
                            Spacer()
                            SettingsChevron()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("connector-advanced")
                    if page.isPlugin {
                        // [cap-pages] Plugins is its own page now: it opens over this one, for the same bot.
                        Button("Open Plugins") {
                            router.push(CapabilitiesViewController(services: page.parent.services, profile: page.profile, tab: .plugins))
                        }
                        .accessibilityIdentifier("connector-open-plugins")
                    }
                } footer: { HQSectionFooter {
                    if page.isPlugin, let plugin = server.plugin { Text("Provided by the \(plugin) plugin.") }
                } }
            } else {
                Section { Text("This connector is no longer on your gateway.").foregroundStyle(Color.hqLabel2).padding(.vertical, dp(12)) }
            }
        }
        .hqGroupedPage()   // [desktoplook] the page follows the skin
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("connector-page")
        .hqMacForm(settings: page.parent.settingsPage)   // [macpass-settings2] the list's column, not the pane's width
        .safeAreaInset(edge: .bottom) {
            if page.dirty {
                HStack(spacing: dp(12)) {
                    Text(page.draftSummary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("mcp-tools-summary")
                    Button("Discard") { page.discard() }.hqBorderedButtonStyle().disabled(page.saving)
                        .accessibilityIdentifier("mcp-tools-discard")
                    Button(page.saving ? "Saving…" : "Save") { page.save() }.hqProminentButtonStyle().disabled(page.saving)
                        .accessibilityIdentifier("mcp-tools-save")
                }
                .padding(.horizontal, dp(16)).padding(.vertical, dp(10))
                .hqGlassEffect(in: .rect(cornerRadius: dp(22)))
                .padding(.horizontal, dp(12)).padding(.bottom, dp(6))
            }
        }
    }

    /// [connectors-ux] The header every Connectors page has: the logo and the catalog's name (it had none; the page
    /// opened on a dot and "Connected · 12 tools"), the state as a badge, where it runs, what it does.
    private func header(_ server: McpServer) -> some View {
        let entry = page.parent.catalogEntry(for: server)
        let kind = page.isPlugin ? server.plugin.map { "From the \(DisplayName.title($0)) plugin" } : server.url.flatMap { URL(string: $0)?.host }
        return ConnectorHeader(title: page.parent.title(of: server), state: (words(page.status, server), tone(page.status)), kind: kind,
                               description: entry?.description ?? "", stateID: "connector-page-status") {
            CatalogLogo(server: server, entry: entry, size: 56)
        }
    }

    /// Why it isn't working and what to do: only when there is something to say or tap.
    @ViewBuilder private func status(_ server: McpServer) -> some View {
        let state = page.status
        let optionalAuth = page.needsOptionalSignIn && page.canAuthenticate
        let signIn = (state == .needsAuth || (state == .error && page.canAuthenticate) || optionalAuth) && (page.canAuthenticate || state == .needsAuth)
            && !page.readOnly && !page.isPlugin
        let retry = state == .error || state == .unknown
        if page.reason != nil || signIn || retry {
            Section {
                if let reason = page.reason {
                    Text(reason).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, dp(4))
                        .accessibilityIdentifier("connector-page-reason")
                }
                if signIn {
                    Button(page.signingIn ? "Signing in…" : (optionalAuth ? "Sign In to Shop Account" : "Sign In")) { page.startSignIn() }
                        .disabled(page.signingIn)
                        .accessibilityIdentifier("connector-signin")
                }
                if retry {
                    Button(page.checking ? "Checking…" : (state == .error ? "Try Again" : "Check Now")) { page.check() }
                        .disabled(page.checking)
                        .accessibilityIdentifier("connector-retry")
                }
            }
        }
    }

    private func tone(_ state: ConnectorPageModel.Status) -> ConnectorTone {
        switch state {
        case .ok: .good
        case .probing, .unknown: .busy
        case .off: .quiet
        case .needsAuth: .warn
        case .error: .bad
        }
    }

    private func words(_ state: ConnectorPageModel.Status, _ server: McpServer) -> String {
        switch state {
        case .ok: "Connected · \(CapabilitiesModel.plural(server.tools ?? page.tools.count, "tool", "tools"))"
        case .probing: "Connecting…"
        case .off: "Off"
        case .needsAuth: "Needs sign-in"
        case .error: "Couldn’t connect"
        case .unknown: "Starts when needed"
        }
    }

    @ViewBuilder private func tools(_ server: McpServer) -> some View {
        Section {
            if !server.enabled {
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text("\(page.parent.title(of: server)) is off.").foregroundStyle(Color.hqLabel)
                    Text("Turn it on with the switch above to read the tools it brings.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
                .padding(.vertical, dp(4))
            } else if page.status == .needsAuth {
                Text("Sign in to \(page.parent.title(of: server)) to read its tools.").foregroundStyle(Color.hqLabel2).padding(.vertical, dp(4))
            } else {
                switch page.toolsState {
                case .idle, .reading:
                    HQDelayedProgressView(label: "Reading the tool list", labelFont: Font.hq(.body))
                case .failed:
                    VStack(alignment: .leading, spacing: dp(8)) {
                        Text("Tool list unavailable.").foregroundStyle(Color.hqLabel2)
                        Button("Try Again") { page.check() }.hqBorderedButtonStyle().accessibilityIdentifier("mcp-tools-retry")
                    }
                    .padding(.vertical, dp(4))
                case .loaded:
                    toolRows
                }
            }
        } header: { HQSectionLabel {
            Text(page.toolsState == .loaded && server.enabled ? CapabilitiesModel.plural(page.tools.count, "Tool", "Tools") : "Tools")
        } } footer: { HQSectionFooter {
            if page.redacted { Text("This connector’s tool list can be changed on \(HostWord.phrase).") }
            else if page.levels, page.canEditTools, page.toolsState == .loaded, server.enabled, !page.tools.isEmpty {
                if page.levelsCanAsk {
                    Text("Auto-review asks before a call that changes something. Needs approval asks every time. \(page.bot) waits for your answer.")
                } else {
                    Text("Hermes on \(HostWord.phrase) is too old to ask you. Until it is updated, a tool set to Auto-review or Needs approval is refused when it would have asked.")
                }
            }
        } }
    }

    @ViewBuilder private var toolRows: some View {
        let editable = page.canEditTools
        let levels = page.levels
        if page.tools.count > 8 {
            TextField("Search \(page.tools.count) tools", text: $page.search)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("mcp-tools-search")
        }
        if levels, page.tools.count > 3 || page.tools.contains(where: { page.permission(for: $0.name) != .alwaysAllow }) {
            let filterChips = Group {
                filterChip(title: "All (\(page.tools.count))", active: page.permissionFilter == nil, id: "mcp-filter-all") {
                    page.permissionFilter = nil
                }
                ForEach(McpToolPermission.allCases, id: \.self) { level in
                    let c = page.count(for: level)
                    filterChip(title: "\(level.shortTitle) (\(c))", active: page.permissionFilter == level, id: "mcp-filter-\(level.rawValue)") {
                        page.permissionFilter = page.permissionFilter == level ? nil : level
                    }
                }
            }
            #if targetEnvironment(macCatalyst)
            PagesFlowLayout(spacing: dp(8), lineSpacing: 8) {
                filterChips
            }
            .padding(.vertical, dp(2))
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: dp(6), leading: dp(16), bottom: dp(6), trailing: dp(16)))
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: dp(8)) {
                    filterChips
                }
                .padding(.vertical, dp(2))
            }
            .listRowInsets(EdgeInsets(top: dp(6), leading: dp(16), bottom: dp(6), trailing: dp(16)))
            #endif
        }
        if editable, page.search.isEmpty, page.permissionFilter == nil, !page.tools.isEmpty {
            if levels {
                HStack(spacing: dp(12)) {
                    Text("All Tools").font(Font.hq(.body, weight: .semibold)).foregroundStyle(Color.hqLabel)
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(McpToolPermission.allCases, id: \.self) { level in
                            Button {
                                page.setAllPermissions(level)
                            } label: {
                                Label(level.title, systemImage: level.symbol)
                            }
                        }
                    } label: {
                        HStack(spacing: dp(4)) {
                            Text("Set All")
                            Image(systemName: "chevron.up.chevron.down").font(Font.hq(.caption2))
                        }
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(Color.hqTint)
                        .padding(.horizontal, dp(10)).padding(.vertical, dp(6))
                        .background(Color.hqTint.opacity(0.12), in: .capsule)
                    }
                    .disabled(page.saving)
                    .accessibilityLabel("Set permission for all tools")
                    .accessibilityIdentifier("mcp-tools-policy-all")
                    Toggle("", isOn: Binding(get: { page.draftOff.isEmpty }, set: { page.setAll($0) }))
                        .labelsHidden()
                        .hqMacRowSwitch()
                        .disabled(page.saving)
                        .accessibilityLabel("All Tools")
                        .accessibilityHint("Turn every tool on or off")
                        .accessibilityIdentifier("mcp-tool-switch-all")
                }
            } else {
                Toggle(isOn: Binding(get: { page.draftOff.isEmpty }, set: { page.setAll($0) })) {
                    Text("All Tools").font(Font.hq(.body, weight: .semibold))
                }
                .disabled(page.saving)
                .accessibilityHint("Turn every tool on or off")
                .accessibilityIdentifier("mcp-tool-switch-all")
            }
        }
        if page.shownTools.isEmpty {
            Text(page.tools.isEmpty ? "This connector brings no tools." : "No tool matches these filters.").foregroundStyle(Color.hqLabel2)
        }
        ForEach(page.shownTools) { tool in
            let current = page.permission(for: tool.name)
            HStack(spacing: dp(12)) {
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text(tool.name).font(Font.hqMono(.body)).foregroundStyle(current == .blocked ? Color.hqLabel2 : Color.hqLabel)
                    if !tool.description.isEmpty {
                        Text(tool.description).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                    }
                    if levels, editable {
                        Menu {
                            ForEach(McpToolPermission.allCases, id: \.self) { level in
                                Button {
                                    page.setPermission(level, for: tool.name)
                                } label: {
                                    VStack(alignment: .leading) {
                                        Label(level.title, systemImage: level == current ? "checkmark" : level.symbol)
                                        Text(level.subtitle)
                                    }
                                }
                            }
                        } label: {
                            permissionBadge(current, interactive: true)
                        }
                        .disabled(page.saving)
                        .accessibilityLabel("\(tool.name), \(current.title)")
                        .accessibilityHint(current.subtitle)
                        .accessibilityIdentifier("mcp-tool-permission-\(tool.name)")
                    } else if levels {
                        permissionBadge(current, interactive: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if editable {
                    Toggle("", isOn: Binding(get: { current != .blocked }, set: { page.setTool(tool.name, on: $0) }))
                        .labelsHidden()
                        .hqMacRowSwitch()   // [mac] Stress test 2026-10-28 round 6
                        .disabled(page.saving)
                        .accessibilityLabel(tool.name)
                        .accessibilityIdentifier("mcp-tool-switch-\(tool.name)")
                } else if !levels, current == .blocked {
                    Text("Off").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
            .padding(.vertical, levels ? dp(4) : dp(4))
        }
    }

    private func filterChip(title: String, active: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.play(.selection)
            action()
        } label: {
            Text(title)
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(active ? Color.hqOnTintFill : Color.hqLabel2)
                .padding(.horizontal, dp(10)).padding(.vertical, dp(6))
                .background(active ? Color.hqTintFill : Color.hqFill3, in: .capsule)
                .hqPointerFill(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func permissionBadge(_ level: McpToolPermission, interactive: Bool) -> some View {
        let tint: Color = switch level {
        case .alwaysAllow: Color.hqLabel2
        case .autoReview: Color.hqTint
        case .needsApproval: Color.hqOrange
        case .blocked: Color.hqRed
        }
        return HStack(spacing: dp(4)) {
            Image(systemName: level.symbol).font(Font.hq(.caption2))
            Text(level.title).font(Font.hq(.caption, weight: .semibold))
            if interactive {
                Image(systemName: "chevron.up.chevron.down").font(Font.hq(.caption2))
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, dp(8)).padding(.vertical, dp(4))
        .background(tint.opacity(0.12), in: .capsule)
    }
}