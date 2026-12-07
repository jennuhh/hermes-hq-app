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

    @Test("OpenClaw stock capabilities omit Hermes-only config, voice, browser, kanban, push, and plugin surfaces")
    func openClawCapabilitiesOmitHermesOnlyFeatures() {
        let oc = GatewayCapabilities.openClawStock
        #expect(oc.contains(.profiles))
        #expect(oc.contains(.sessions))
        #expect(oc.contains(.chat))
        #expect(oc.contains(.execApprovals))
        #expect(oc.contains(.inlineAttachments))
        #expect(oc.contains(.cronJobs))

        // Hermes-only capabilities must stay excluded on stock OpenClaw.
        #expect(!oc.contains(.configEdit))
        #expect(!oc.contains(.passwordVault))
        #expect(!oc.contains(.voiceTalk))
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
        #expect(!oc.contains(.workspaceFiles))

        // Hermes retains every capability.
        #expect(GatewayCapabilities.allHermes.contains(.configEdit))
        #expect(GatewayCapabilities.allHermes.contains(.composio))
        #expect(GatewayCapabilities.allHermes.contains(.kanban))
        #expect(GatewayCapabilities.allHermes.contains(.voiceTalk))
    }

    @Test("Settings search excludes all Hermes-only entries on OpenClaw (connected or disconnected)")
    func settingsSearchFiltersHermesEntriesOnOpenClaw() {
        let all = SettingsSearch.index()
        let openClawIndex = all.filter(SettingsSearch.isAvailableOnOpenClaw)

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

        // Category column hides Hermes, Accounts & Keys, and Bots & Tools.
        #expect(SettingsCategory.openClawCases == [.general, .appearance, .chat, .about])
    }

    @Test("MoreSearch actions hide Hermes-only actions on OpenClaw")
    func moreSearchActionsSeparatedByEngine() {
        let openClawActions = MoreSearch.actions(.init(writable: true, kanban: true, commandCenter: true, version: "2026.4", openClaw: true))
        #expect(openClawActions.map(\.id) == ["new-chat"])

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
        #expect(ChatMenuModel.more(ocState).isEmpty)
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

    @Test("BotInfoModel hides Hermes Brain, Artifacts, and Voice/Screen actions on OpenClaw")
    func botInfoModelSeparatedByEngine() {
        let bot = Bot(id: "main", name: "Main", role: "Assistant", preview: nil, lastActive: nil,
                      isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil,
                      hidden: false, canonicalSessionId: nil, head: nil)
        let services = MockSeparationServices(account: makeOpenClawAccount(), connection: .offline(reason: "timeout"), bots: [bot])
        let model = BotInfoModel(botId: bot.id, fallback: bot, services: services)

        #expect(model.isOpenClaw == true)
        #expect(model.tabs == [BotInfoTab.about, BotInfoTab.chats, BotInfoTab.settings])
        #expect(!model.soulAvailable)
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

    @Test("PagesTabs and MorePages hide Marketplace, Kanban, Artifacts, and all Hermes More pages on disconnected OpenClaw")
    func pagesTabsAndMorePagesHiddenOnOpenClaw() {
        let ocAccount = makeOpenClawAccount()
        let services = MockSeparationServices(account: ocAccount, connection: .offline(reason: "timeout"))
        let client = MockOpenClawTestClient(account: ocAccount, capabilities: .openClawStock)
        services.gateway = client

        MorePages.installCommandCenter()
        let host = UITabBarController()
        let pages = PagesTabs(services: services, makeChat: { _ in UIViewController() }, host: host)

        #expect(pages.kanbanStore == nil)
        #expect(pages.artifactsStore == nil)
        #expect(pages.jobsStore?.readOnlyGateway == true)
        #expect(MorePages.shown.isEmpty)
        #expect(SettingsHooks.commandCenter?() == nil)

        // None of the Hermes-only More rows (Marketplace, Capabilities, Kanban, Artifacts, Tiles, MorePages) appear.
        let moreRowIDs = Set(pages.moreSections().flatMap { $0.rows() }.map(\.id))
        let forbidden: Set<String> = [
            "marketplace", "capabilities", "connectors", "composio", "passwords",
            "kanban", "artifacts", "pinned", "quick-actions",
            "profiles", "messaging", "files", "review", "tasks", "terminal",
            "command-center", "usage", "spawn-tree", "star-map", "webhooks", "import-sessions",
        ]
        let leaked = moreRowIDs.intersection(forbidden)
        #expect(leaked.isEmpty, "Disconnected OpenClaw More tab leaked Hermes rows: \(leaked)")

        // Tab 3 (Kanban/Artifacts) is not built on OpenClaw.
        #expect(!pages.tabs.contains(where: { $0.tabBarItem.tag == HQTab.workspace.rawValue }))
    }

    @Test("SessionFilterMenuModel hides Hermes Projects, Outside Chats, and Archived on OpenClaw")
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
        #expect(!ocIDs.contains("sessions.filter.archived"))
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
}
