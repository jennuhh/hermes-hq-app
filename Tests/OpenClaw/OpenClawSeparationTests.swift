// Unit tests ensuring the OpenClaw gateway experience is cleanly separated from Hermes-only surfaces
// (both when connected and when disconnected/offline) while preserving Hermes behavior intact.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
private final class MockSeparationServices: AppServices, PagesServices {
    var account: GatewayAccount?
    var connection: ConnectionState = .offline(reason: "timeout")
    var bots: [Bot] = []
    var sessions: [SessionSummary] = []
    var onBotsChange: (() -> Void)?
    var onSessionsChange: (() -> Void)?
    var onConnectionChange: (() -> Void)?
    var readOnlyGateway: Bool = false
    var gateway: (any GatewayClient)?
    var onSignOutPages: (() -> Void)?

    init(account: GatewayAccount?, connection: ConnectionState = .offline(reason: "timeout"), bots: [Bot] = []) {
        self.account = account
        self.connection = connection
        self.bots = bots
    }

    func refreshBots() {}
    func refreshSessions() {}
    func chat(for bot: Bot) -> ChatSessionModel { UnavailableChat(title: bot.name, profile: bot.id, head: nil) }
    func chat(for session: SessionSummary) -> ChatSessionModel { UnavailableChat(title: session.title, profile: session.profile, head: nil) }
    func markRead(_ bot: Bot) {}
    func signOut() {}
}

private nonisolated final class MockOpenClawTestClient: GatewayClient, Sendable {
    let account: GatewayAccount
    let capabilities: GatewayCapabilities

    init(account: GatewayAccount, capabilities: GatewayCapabilities) {
        self.account = account
        self.capabilities = capabilities
    }

    var state: ConnectionState { .offline(reason: "timeout") }
    var latestReady: JSONValue? { nil }
    var lastFailure: GatewayFailure? { nil }
    var nextRetry: Date? { nil }

    func events() -> AsyncStream<GatewayEvent> { AsyncStream { $0.finish() } }
    func events(matching types: Set<String>) -> AsyncStream<GatewayEvent> { AsyncStream { $0.finish() } }
    func events(where predicate: @escaping @Sendable (GatewayEvent) -> Bool) -> AsyncStream<GatewayEvent> { AsyncStream { $0.finish() } }
    func connectionStates() -> AsyncStream<ConnectionState> { AsyncStream { $0.finish() } }
    func retryChanges() -> AsyncStream<Date?> { AsyncStream { $0.finish() } }
    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        throw GatewayFailure.offline
    }
    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?, timeout: TimeInterval) async throws -> Data {
        throw GatewayFailure.offline
    }
    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        throw GatewayFailure.offline
    }
    func reconnectNow() {}
    func appDidBecomeActive() {}
    func appDidEnterBackground() {}
    func holdThroughBackground(_ on: Bool) {}
    func compatibility() async -> GatewayCompatibility { .compatible }
    func shutdown() {}
}

private func makeOpenClawAccount(id: String = "ws://127.0.0.1:18789|openclaw") -> GatewayAccount {
    GatewayAccount(
        id: id,
        baseURL: URL(string: "ws://127.0.0.1:18789")!,
        kind: .openclaw,
        username: nil,
        label: "Local OpenClaw",
        engine: .openclaw
    )
}

private func makeHermesAccount(id: String = "https://hermes.example|alice") -> GatewayAccount {
    GatewayAccount(
        id: id,
        baseURL: URL(string: "https://hermes.example")!,
        kind: .password,
        username: "alice",
        label: "My Hermes",
        engine: .hermes
    )
}

@Suite("OpenClaw vs Hermes Experience Separation")
@MainActor
struct OpenClawSeparationTests {

    @Test("OpenClaw stock capabilities include full OpenClaw RPCs and omit Hermes-only surfaces")
    func openClawCapabilitiesOmitHermesOnlyFeatures() {
        let oc = GatewayCapabilities.openClawStock
        #expect(oc.contains(.profiles))
        #expect(oc.contains(.profileConfigure))
        #expect(oc.contains(.sessions))
        #expect(oc.contains(.chat))
        #expect(oc.contains(.execApprovals))
        #expect(oc.contains(.inlineAttachments))
        #expect(oc.contains(.cronJobs))
        #expect(oc.contains(.skills))
        #expect(oc.contains(.channels))
        #expect(oc.contains(.configEdit))
        #expect(oc.contains(.workspaceFiles))
        #expect(oc.contains(.voiceTalk))

        // Hermes-only capabilities must stay excluded on stock OpenClaw.
        #expect(!oc.contains(.passwordVault))
        #expect(!oc.contains(.watchBrowser))
        #expect(!oc.contains(.botScreen))
        #expect(!oc.contains(.terminal))
        #expect(!oc.contains(.groupRooms))
        #expect(!oc.contains(.kanban))
        #expect(!oc.contains(.proactivity))
        #expect(!oc.contains(.pushRelay))
        #expect(!oc.contains(.hermesUpdate))
        #expect(!oc.contains(.uiPreferencesSync))
        #expect(!oc.contains(.composio))
        #expect(!oc.contains(.starMap))

        // Hermes retains every capability.
        #expect(GatewayCapabilities.allHermes.contains(.configEdit))
        #expect(GatewayCapabilities.allHermes.contains(.composio))
        #expect(GatewayCapabilities.allHermes.contains(.kanban))
        #expect(GatewayCapabilities.allHermes.contains(.voiceTalk))
    }

    @Test("Settings search excludes all Hermes-only entries on OpenClaw (connected or disconnected)")
    func settingsSearchFiltersHermesEntriesOnOpenClaw() {
        let all = SettingsSearch.index()
        // The index a search on an OpenClaw gateway is run on (`SettingsRootModel.searchResults`): that side's own rows.
        let openClawIndex = SettingsSearch.index(side: .openClaw).filter(SettingsSearch.isAvailableOnOpenClaw)

        let forbiddenQueries = [
            "capabilities",
            "providers",
            "passwords",
            "billing",
            "nous portal",
            "proactivity",
            "device access",
            "notifications",
            "composio",
            "sync with hermes desktop",
            "plugin updates",
            "files button",
            "message reactions",
            "new chat asks",
            "backup",
            "performance logs",
            "kanban",
        ]
        for query in forbiddenQueries {
            let hits = SettingsSearch.results(query, in: openClawIndex)
            #expect(hits.isEmpty, "OpenClaw Settings search should not return results for '\(query)' (got: \(hits.map(\.id)))")
        }

        // Core app & gateway settings remain searchable on OpenClaw.
        for query in ["gateway", "sign out", "theme", "diagnostics", "about", "completion sound"] {
            let hits = SettingsSearch.results(query, in: openClawIndex)
            #expect(!hits.isEmpty, "OpenClaw Settings search should still find '\(query)'")
        }

        // Hermes still finds Hermes-only entries.
        #expect(!SettingsSearch.results("capabilities", in: all).isEmpty)
        #expect(!SettingsSearch.results("providers", in: all).isEmpty)
        #expect(!SettingsSearch.results("passwords", in: all).isEmpty)
        #expect(!SettingsSearch.results("proactivity", in: all).isEmpty)
    }

    @Test("SettingsRootModel on a disconnected OpenClaw gateway labels OpenClaw and blocks Hermes search results")
    func disconnectedOpenClawSettingsRootModel() {
        let services = MockSeparationServices(account: makeOpenClawAccount(), connection: .offline(reason: "timeout"))
        let model = SettingsRootModel(services: services)

        #expect(model.isOpenClaw == true)
        #expect(model.configStore == nil)
        #expect(model.factPieces.contains("OpenClaw"))
        #expect(!model.factPieces.contains(where: { $0.contains("Hermes") }))

        // With a known server version, factPieces formats "OpenClaw <ver>".
        model.version = "2026.4.12"
        #expect(model.factPieces.contains("OpenClaw\u{00A0}2026.4.12"))
        #expect(!model.factPieces.contains(where: { $0.contains("Hermes") }))

        for q in ["marketplace", "nous portal", "capabilities", "providers", "passwords", "plugins", "proactivity", "sync with hermes desktop"] {
            model.query = q
            #expect(model.searchResults.isEmpty, "Disconnected OpenClaw SettingsRootModel returned \(model.searchResults.map(\.id)) for '\(q)'")
        }

        // Category column exposes OpenClaw gateway, secrets, and skills/channels categories with OpenClaw titles.
        #expect(SettingsCategory.openClawCases == [.general, .appearance, .chat, .gateway, .accounts, .tools, .about])
        #expect(SettingsCategory.gateway.title(isOpenClaw: true) == "OpenClaw")
        #expect(SettingsCategory.accounts.title(isOpenClaw: true) == "Secrets & Env")
        #expect(SettingsCategory.tools.title(isOpenClaw: true) == "Skills & Channels")
        #expect(SettingsCategory.gateway.title(isOpenClaw: false) == "Hermes")
    }

    @Test("MoreSearch actions hide Hermes-only actions on OpenClaw while allowing New Agent")
    func moreSearchActionsSeparatedByEngine() {
        let openClawActions = MoreSearch.actions(.init(writable: true, kanban: true, commandCenter: true, version: "2026.4", openClaw: true))
        #expect(openClawActions.map(\.id) == ["new-chat", "new-bot"])
        #expect(openClawActions.first(where: { $0.id == "new-bot" })?.title == "New Agent")

        let hermesActions = MoreSearch.actions(.init(writable: true, kanban: true, commandCenter: true, version: "0.24.0", openClaw: false))
        let hermesIDs = Set(hermesActions.map(\.id))
        #expect(hermesIDs.contains("new-chat"))
        #expect(hermesIDs.contains("new-bot"))
        #expect(hermesIDs.contains("new-task"))
        #expect(hermesIDs.contains("restart-gateway"))
        #expect(hermesIDs.contains("update-hermes"))
        #expect(hermesIDs.contains("perf-logs"))
    }

    @Test("ChatMenuModel omits Hermes-only session/workspace items on OpenClaw while keeping Hermes intact")
    func chatMenuModelSeparatedByEngine() {
        let ocState = ChatMenuState(pinned: false, unread: false, archived: false, botChat: false, taskChat: false, empty: false, offline: false, openClaw: true)
        #expect(!ChatMenuModel.rows(ocState).contains(where: { $0.id == .pin }))
        #expect(ChatMenuModel.rows(ocState).contains(where: { $0.id == .rename }))
        #expect(ChatMenuModel.rows(ocState).contains(where: { $0.id == .unread }))
        #expect(ChatMenuModel.more(ocState).map(\.id) == [.export])
        #expect(ChatMenuModel.danger(ocState).map(\.id) == [.delete])

        let hermesState = ChatMenuState(pinned: false, unread: false, archived: false, botChat: false, taskChat: false, empty: false, offline: false, openClaw: false)
        #expect(ChatMenuModel.rows(hermesState).contains(where: { $0.id == .pin }))
        #expect(ChatMenuModel.more(hermesState).map(\.id) == [.files, .changes, .branch, .export])
        #expect(ChatMenuModel.danger(hermesState).map(\.id) == [.archive, .delete])
    }

    @Test("Offline screens and reconnect notices use OpenClaw wording when disconnected on OpenClaw")
    func offlineAndReconnectCopySeparatedByEngine() {
        for reason in ["timeout", "tls", "host-rejected", "not-hermes", "blocked", "rate-limited", "gateway-outdated", "unknown"] {
            let screen = OfflineCopy.screen(reason: reason, hasAddress: true, engine: .openclaw)
            #expect(!screen.title.contains("Hermes"), "OpenClaw offline title for '\(reason)' should not say Hermes: \(screen.title)")
            #expect(!screen.recovery.contains("HERMES_DASHBOARD_PUBLIC_URL"))
            #expect(!screen.recovery.contains("~/.hermes"))
            #expect(screen.title.contains("OpenClaw"), "OpenClaw offline title for '\(reason)' should name OpenClaw: \(screen.title)")
        }

        let model = OfflineScreenModel()
        model.url = URL(string: "ws://127.0.0.1:18789")
        model.reason = "timeout"
        model.engine = .openclaw
        #expect(model.screen.title == "OpenClaw Isn’t Answering")

        let banner = ReconnectNotice.text(networkDown: false, reason: "timeout", failed: true, offline: true, engine: .openclaw)
        #expect(banner.contains("OpenClaw"))
        #expect(!banner.contains("computer running Hermes"))

        // Hermes offline copy stays unchanged.
        let hermesScreen = OfflineCopy.screen(reason: "timeout", hasAddress: true, engine: .hermes)
        #expect(hermesScreen.title == "Hermes Isn’t Answering")

        // LastGatewayHint round-trips engine and stays backward compatible with legacy JSON.
        let hint = LastGatewayHint(url: "ws://127.0.0.1:18789", accountName: "OpenClaw", label: "Mac", username: nil, engine: .openclaw)
        let encoded = try? JSONEncoder().encode(hint)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(LastGatewayHint.self, from: $0) }
        #expect(decoded?.engine == .openclaw)

        let legacyJSON = Data(#"{"url":"https://hermes.example","accountName":"alice"}"#.utf8)
        let legacyDecoded = try? JSONDecoder().decode(LastGatewayHint.self, from: legacyJSON)
        #expect(legacyDecoded?.engine == nil)
    }

    @Test("BotInfoModel enables Brain and SOUL on OpenClaw while hiding Hermes Artifacts and Voice/Screen actions")
    func botInfoModelSeparatedByEngine() {
        let bot = Bot(id: "main", name: "Main", role: "Assistant", preview: nil, lastActive: nil,
                      isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil,
                      hidden: false, canonicalSessionId: nil, head: nil)
        let ocAccount = makeOpenClawAccount()
        let services = MockSeparationServices(account: ocAccount, connection: .offline(reason: "timeout"), bots: [bot])
        services.gateway = MockOpenClawTestClient(account: ocAccount, capabilities: .openClawStock)
        let model = BotInfoModel(botId: bot.id, fallback: bot, services: services)

        #expect(model.isOpenClaw == true)
        #expect(model.tabs == [BotInfoTab.about, BotInfoTab.brain, BotInfoTab.chats, BotInfoTab.settings])
        #expect(model.soulAvailable)
        #expect(!model.modelPagesAvailable)
        #expect(!model.memoAvailable)
        #expect(!model.talkAvailable)
        #expect(!model.screenAvailable)
    }

    @Test("TabOrderPage never offers Kanban Tab on OpenClaw")
    func tabOrderHidesKanbanOnOpenClaw() {
        let previous = SettingsHooks.kanbanAvailability
        defer { SettingsHooks.kanbanAvailability = previous }
        SettingsHooks.kanbanAvailability = { _ in "on" }

        #expect(TabOrderPage.kanbanChoice(makeOpenClawAccount()) == nil)
        #expect(TabOrderPage.kanbanChoice(makeHermesAccount()) != nil)
    }

    @Test("PagesTabs and MorePages expose OpenClaw-native pages while hiding Hermes-only pages")
    func pagesTabsAndMorePagesHiddenOnOpenClaw() {
        let ocAccount = makeOpenClawAccount()
        let services = MockSeparationServices(account: ocAccount, connection: .offline(reason: "timeout"))
        let client = MockOpenClawTestClient(account: ocAccount, capabilities: .openClawStock)
        services.gateway = client

        MorePages.install()
        let host = UITabBarController()
        let pages = PagesTabs(services: services, makeChat: { _ in UIViewController() }, host: host)

        #expect(pages.kanbanStore == nil)
        #expect(pages.artifactsStore == nil)
        #expect(pages.jobsStore?.readOnlyGateway == false)
        #expect(Set(MorePages.shown.map(\.id)) == MorePages.openClawPageIDs)
        #expect(SettingsHooks.commandCenter?() != nil)

        // None of the Hermes-only More rows appear.
        let moreRowIDs = Set(pages.moreSections().flatMap { $0.rows() }.map(\.id))
        let forbidden: Set<String> = [
            "marketplace", "capabilities", "connectors", "composio", "passwords",
            "kanban", "artifacts", "pinned", "quick-actions",
            "review", "tasks", "terminal", "spawn-tree", "star-map", "webhooks",
        ]
        let leaked = moreRowIDs.intersection(forbidden)
        #expect(leaked.isEmpty, "OpenClaw More tab leaked Hermes rows: \(leaked)")

        // OpenClaw-native More pages are exposed.
        for expected in ["files", "messaging", "usage", "profiles", "command-center", "import-sessions"] {
            #expect(moreRowIDs.contains(expected), "OpenClaw More tab missing '\(expected)'")
        }

        // Tab 3 (Kanban/Artifacts) is not built on OpenClaw.
        #expect(!pages.tabs.contains(where: { $0.tabBarItem.tag == HQTab.workspace.rawValue }))
    }

    @Test("SessionFilterMenuModel hides Hermes Projects and Outside Chats on OpenClaw; Show › Archived stays (Option A)")
    func sessionFilterMenuSeparatedByEngine() {
        func flattenIDs(_ nodes: [SessionFilterNode]) -> Set<String> {
            var out = Set<String>()
            for node in nodes {
                out.insert(node.id)
                out.formUnion(flattenIDs(node.children))
            }
            return out
        }

        var ocState = SessionFilterState()
        ocState.openClaw = true
        ocState.projects = [SessionProjectEntry(key: "/repo", label: "Repo")]
        let ocIDs = flattenIDs(SessionFilterMenuModel.nodes(ocState))
        #expect(!ocIDs.contains("sessions.filter.project"))
        #expect(!ocIDs.contains("sessions.filter.project.new"))
        #expect(!ocIDs.contains("sessions.filter.group.project"))
        #expect(!ocIDs.contains("sessions.filter.projects"))
        #expect(!ocIDs.contains("sessions.filter.projectchats"))
        #expect(!ocIDs.contains("sessions.filter.outside"))
        #expect(ocIDs.contains("sessions.filter.archived"))   // build 1580 (Option A): Archive has its Show › Archived way back
        #expect(ocIDs.contains("sessions.filter.status"))
        #expect(ocIDs.contains("sessions.filter.runs"))
        #expect(!SessionFilterWords.groupOptions(ocState).contains(.project))

        // Hermes retains Projects, Outside Chats, and Archived.
        var hermesState = SessionFilterState()
        hermesState.openClaw = false
        hermesState.projects = [SessionProjectEntry(key: "/repo", label: "Repo")]
        let hermesIDs = flattenIDs(SessionFilterMenuModel.nodes(hermesState))
        #expect(hermesIDs.contains("sessions.filter.project"))
        #expect(hermesIDs.contains("sessions.filter.outside"))
        #expect(hermesIDs.contains("sessions.filter.archived"))
        #expect(SessionFilterWords.groupOptions(hermesState).contains(.project))
    }

    @Test("OpenClaw model catalog, model ref parsing, and thinking level mapping")
    func openClawModelAndThinkingTranslation() {
        let payload: JSONValue = [
            "models": [
                ["id": "claude-sonnet-4", "provider": "anthropic", "reasoning": true],
                ["id": "anthropic/claude-opus-4", "reasoning": true],
                ["id": "gpt-5", "provider": "openai", "reasoning": false],
            ],
        ]
        let raw = OpenClawTranslation.modelOptionsPayload(from: payload)
        let options = ModelOptions(json: raw)
        #expect(options.providers.count == 2)
        #expect(options.providers.first?.slug == "anthropic")
        #expect(options.providers.first?.models == ["claude-sonnet-4", "claude-opus-4"])
        #expect(options.providers.first?.capabilities["claude-sonnet-4"]?.fast == false)
        #expect(options.providers.first?.capabilities["claude-sonnet-4"]?.reasoning == true)
        #expect(options.providers.last?.slug == "openai")
        #expect(options.providers.last?.capabilities["gpt-5"]?.reasoning == false)

        #expect(OpenClawTranslation.openClawModelRef(fromConfigValue: "claude-sonnet-4 --provider anthropic") == "anthropic/claude-sonnet-4")
        #expect(OpenClawTranslation.openClawModelRef(fromConfigValue: "anthropic/claude-sonnet-4 --provider anthropic") == "anthropic/claude-sonnet-4")
        #expect(OpenClawTranslation.openClawModelRef(fromConfigValue: "local-llama --provider openclaw") == "local-llama")

        #expect(OpenClawTranslation.openClawThinkingLevel(from: "none") == "off")
        #expect(OpenClawTranslation.openClawThinkingLevel(from: "low") == "low")
        #expect(OpenClawTranslation.openClawThinkingLevel(from: "high") == "high")
        #expect(OpenClawTranslation.openClawThinkingLevel(from: "max") == "xhigh")
    }

    @Test("OpenClaw Cron CRUD, Skills array, Usage analytics, Logs, Workspace, and Catalog translations")
    func openClawFullRPCTranslations() {
        // Cron list -> CronJob decoding
        let cronRaw: JSONValue = [
            "jobs": [
                [
                    "id": "job-1",
                    "name": "Morning Digest",
                    "enabled": true,
                    "agentId": "main",
                    "schedule": ["kind": "cron", "expr": "0 8 * * *"],
                    "payload": ["kind": "agentTurn", "message": "Summarize news", "model": "anthropic/claude-sonnet-4"],
                    "delivery": ["mode": "announce", "channel": "telegram"],
                    "state": ["lastRunStatus": "ok", "nextRunAtMs": 1_765_000_000_000],
                ],
            ],
        ]
        let jobsJSON = OpenClawTranslation.cronJobsPayload(from: cronRaw)
        let decodedJobs = CronJob.list(jobsJSON)
        #expect(decodedJobs.count == 1)
        #expect(decodedJobs.first?.name == "Morning Digest")
        #expect(decodedJobs.first?.schedule?.expr == "0 8 * * *")
        #expect(decodedJobs.first?.prompt == "Summarize news")
        #expect(decodedJobs.first?.provider == "anthropic")
        #expect(decodedJobs.first?.model == "claude-sonnet-4")
        #expect(decodedJobs.first?.deliver == "telegram")
        #expect(decodedJobs.first?.lastStatus == "ok")

        // Cron add schedule parsing
        let addEvery = OpenClawTranslation.openClawCronAddParams(
            from: ["name": "Ping", "prompt": "Check health", "schedule": "every 30m", "deliver": "local"],
            profile: "ops"
        )
        #expect(addEvery["schedule"]?["kind"]?.string == "every")
        #expect(addEvery["schedule"]?["everyMs"]?.int == 1_800_000)
        #expect(addEvery["agentId"]?.string == "ops")
        #expect(addEvery["delivery"]?["mode"]?.string == "none")

        // Skills top-level array
        let skillsArr = OpenClawTranslation.skillsPayload(from: [
            "skills": [["name": "github", "skillKey": "github", "description": "GitHub CLI", "disabled": false, "eligible": true]],
        ])
        #expect(skillsArr.array?.count == 1)
        #expect(skillsArr.array?.first?["name"]?.string == "github")
        #expect(skillsArr.array?.first?["enabled"]?.bool == true)

        // Usage analytics -> UsageReport
        let usageJSON = OpenClawTranslation.usageAnalyticsPayload(
            costPayload: [
                "totals": ["input": 1000, "output": 500, "totalCost": 0.42],
                "daily": [["date": "2026-12-07", "input": 1000, "output": 500, "totalCost": 0.42]],
            ],
            sessionsUsagePayload: [
                "aggregates": [
                    "sessionCount": 3,
                    "byModel": [["model": "claude-sonnet-4", "count": 3, "totals": ["input": 1000, "output": 500, "totalCost": 0.42]]],
                    "tools": ["tools": [["name": "exec", "count": 7]]],
                ],
            ],
            days: 30
        )
        let report = UsageReport(json: usageJSON, asked: 30)
        #expect(report.tokens == 1500)
        #expect(report.sessions == 3)
        #expect(report.daily.count == 1)
        #expect(report.models.first?.id == "claude-sonnet-4")
        #expect(report.skills.first?.id == "exec")

        // Logs filtering
        let logsJSON = OpenClawTranslation.logsPayload(
            from: ["file": "gw.log", "lines": ["INFO ok", "WARN slow", "ERROR boom"]],
            levelFilter: "ERROR"
        )
        #expect(logsJSON["lines"]?.array?.count == 1)
        #expect(logsJSON["lines"]?.array?.first?.string == "ERROR boom")

        // Native OpenClaw RPC passthrough recognition
        for method in [
            "channels.status", "skills.search", "skills.proposals.list", "skills.library.list",
            "device.pair.list", "device.pair.setupCode", "device.token.rotate",
            "node.list", "node.pair.list", "exec.approvals.get", "exec.approval.grants.list",
            "approval.history", "secrets.store.list", "config.patch", "config.schema", "tts.status",
            "models.authStatus", "models.probe", "webSearch.status", "webSearch.test",
            "plugins.list", "plugins.catalog.browse", "mcp.app.discover",
            "memory.search", "doctor.memory.status", "wiki.overview", "migrations.memory.plan",
            "worktrees.list", "projects.list", "environments.list", "portal.list", "backup.status",
            "openclaw.chat", "transcripts.list", "logbook.status", "users.self", "artifacts.list",
            "diagnostics.lanes", "last-heartbeat", "system.info", "commands.list",
            "sessions.search", "sessions.diff", "sessions.github.publish", "sessions.companion.ask",
            "sessions.branches.list", "sessions.storage.status", "terminal.list", "browser.request", "desktop.observe",
            "workboard.cards.list", "workboard.boards.upsert", "workboard.cards.dispatch", "workboard.sessionsBoard.read",
            "board.get", "board.widget.grant", "skills.workshop.read", "skills.proposals.inspect", "skills.proposals.requestRevision",
            "audit.activity.list", "audit.run.inspect", "taskSuggestions.list", "claws.monitors",
        ] {
            #expect(OpenClawGatewayClient.isNativeOpenClawMethod(method), "Expected native OpenClaw method: \(method)")
        }
        #expect(!OpenClawGatewayClient.isNativeOpenClawMethod("vault.list"))
        #expect(!OpenClawGatewayClient.isNativeOpenClawMethod("plugins.manage"))

        // Transcript search translation
        let searchJSON = OpenClawTranslation.sessionSearchPayload(from: [
            "results": [["sessionKey": "agent:main:hq-1", "messageId": "m1", "role": "assistant", "snippet": "found it", "score": 0.91]],
        ])
        #expect(searchJSON["results"]?.array?.count == 1)
        #expect(searchJSON["results"]?.array?.first?["session_id"]?.string == "agent:main:hq-1")

        // All OpenClaw page IDs have stable TabChoice slots
        for id in [
            "openclaw-skills", "openclaw-config", "openclaw-secrets", "openclaw-approvals", "openclaw-voice",
            "openclaw-models", "openclaw-search", "openclaw-plugins", "openclaw-mcp", "openclaw-memory",
            "openclaw-systems", "openclaw-custodian", "openclaw-meetings", "openclaw-profile", "openclaw-debug", "openclaw-live",
            "openclaw-workboard", "openclaw-dreaming", "openclaw-skill-workshop", "openclaw-dashboards", "openclaw-activity", "openclaw-labs",
        ] {
            #expect(TabChoice.pageIDs.contains(id), "TabChoice.pageIDs missing \(id)")
        }
    }
}
