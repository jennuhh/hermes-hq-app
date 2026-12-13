import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Bot drawer scopes and full-text search")
struct DrawerChatListTests {
    private func makeStore(_ client: BotsFakeGatewayClient = BotsFakeGatewayClient()) -> SessionStore {
        let store = SessionStore(client: client, account: client.account, cacheDirectory: BotsTest.tempDirectory(),
                                 timing: .fast, autoStart: false)
        store.archivedLoadState = .ready
        return store
    }

    private func row(_ id: String, _ profile: String = "ivy", at: Double = 100, source: String = "desktop",
                     folder: String? = nil, unread: Bool = false, archived: Bool = false) -> SidebarSessionRow {
        var row = SidebarSessionRow(id: id, profile: profile, title: id, source: source, lastActive: at, unread: unread)
        row.cwd = folder
        row.archived = archived
        return row
    }

    @Test func changingBotKeepsAttentionVisibleAndDoesNotChangeSessions() {
        let store = makeStore()
        defer { store.stop() }
        store.recents = [row("waiting", "otto"), row("reading", unread: true), row("thinking"), row("draft"),
                         row("undelivered"), row("tile"), row("Task: Example"), row("shared"), row("shared", "otto")]
        store.pendingLine = { _, id in
            SessionPending.pending(lost: id == "undelivered" ? "Try again" : nil, draft: id == "draft" ? "Hello" : nil)
        }
        store.setNeedsInput(["waiting", "tile", "Task: Example"])
        store.setRunning(["waiting", "thinking"])
        let prefs = store.view
        let list = DrawerChatList()
        let ivy = list.load(store: store, profile: "ivy", hidden: ["tile"])
        #expect(ivy.globalNeeds == 1)
        #expect(ivy.counts[.working] == 1)
        #expect(ivy.counts[.needsYou, default: 0] == 0)
        #expect(ivy.counts[.unread] == 1)
        #expect(ivy.counts[.drafts] == 2)
        #expect(ivy.rows.allSatisfy { $0.profile == "ivy" })
        #expect(ivy.rows.count == 5)
        #expect(list.load(store: store, filter: .needsYou, hidden: ["tile"]).rows.map(\.id) == ["waiting"])
        #expect(list.load(store: store, filter: .working).rows.map(\.id) == ["thinking"])
        #expect(list.load(store: store, filter: .unread).rows.map(\.id) == ["reading"])
        #expect(list.load(store: store, filter: .drafts).rows.map(\.id) == ["draft", "undelivered"])
        #expect(list.load(store: store).rows.filter { $0.id == "shared" }.count == 2)
        #expect(store.view == prefs && store.botFilter == nil && store.statusChip == nil)
    }

    @Test func projectHoldsSharedWorktreesAndKeepsLocalPinsOutOfDone() throws {
        let store = makeStore()
        defer { store.stop() }
        let key = "/w/site"
        store.projectsByProfile = ["ivy": [SessionProject(id: "site", label: "Website", root: key, paths: [key, "/w/lane"])]]
        store.recents = [row("local", folder: key), row("quiet", "otto", folder: "/w/lane/src"),
                         row("waiting", "otto", folder: key), row("outside", folder: "/w/another")]
        store.archivedRows = [row("old", folder: key, archived: true), row("new", folder: key, unread: true, archived: true)]
        store.setNeedsInput(["waiting"])
        store.setProjectKept(key, true)
        store.setProjectAutoDone(key, ProjectAutoDone(days: 3))
        let local = try #require(store.sessions.first { $0.id == "local" })
        store.setProjectPinned(local, project: key, true)
        let list = DrawerChatList()
        #expect(list.load(store: store).rows.map(\.id) == ["outside", "waiting"])
        let page = list.load(store: store, profile: "ivy", projectKey: key)
        #expect(page.rows.map(\.id) == ["local", "new", "waiting"])
        #expect(page.rows.first?.projectPinned == true)
        #expect(page.counts[.archived] == 2)
        #expect(page.counts[.unread] == 1)
        let done = list.load(store: store, projectKey: key, filter: .archived)
        #expect(done.rows.map(\.id) == ["old", "quiet"])
        #expect(done.rows.last?.archived == false)
        #expect(store.sessions.first { $0.id == "local" }?.projectPinned == false)
    }

    @Test func keptProjectExceptionBelongsOnlyToTheChatOnScreen() {
        let store = makeStore()
        defer { store.stop() }
        let key = "/w/site"
        store.projectsByProfile = ["ivy": [SessionProject(id: "site", label: "Site", root: key, paths: [key])]]
        store.recents = [row("same", "ivy", folder: key), row("same", "otto", folder: key)]
        store.rebuild()
        store.setProjectKept(key, true)
        let list = DrawerChatList()
        #expect(list.load(store: store, currentID: "same", currentProfile: "ivy").rows.map(\.profile) == ["ivy"])
        #expect(list.load(store: store, profile: "otto", currentID: "same", currentProfile: "ivy").rows.isEmpty)
        #expect(list.load(store: store, currentID: "same").rows.isEmpty)
        #expect(list.load(store: store, projectKey: key).rows.count == 2)
    }

    @Test func optInSourcesLeaveTheGatewayPreferencesAlone() {
        let store = makeStore()
        defer { store.stop() }
        store.recents = [row("recent"), row("helper", source: "subagent")]
        store.messaging = [row("outside", source: "telegram"), row("once", source: "oneshot"),
                           row("older", source: "telegram")]
        store.cron = [row("scheduled", source: "cron")]
        store.archivedRows = [row("older", source: "telegram", archived: true)]
        store.rebuild()
        let list = DrawerChatList()
        #expect(list.load(store: store).rows.map(\.id) == ["recent"])
        let outside = list.load(store: store, filter: .otherApps)
        #expect(outside.rows.map(\.id) == ["older", "outside"])
        #expect(outside.rows.first?.archived == true)
        #expect(list.load(store: store, filter: .runs).rows.map(\.id) == ["helper", "once", "scheduled"])
        store.hideForDelete(id: "helper", profile: "ivy")
        #expect(list.load(store: store, filter: .runs).rows.map(\.id) == ["once", "scheduled"])
        #expect(!store.showBackgroundRuns && !store.showOutsideChats && !store.view.showArchived)
    }

    @Test func savedManualOrderAndNumericalSort() {
        let store = makeStore()
        defer { store.stop() }
        var older = row("older")
        older.actualCostUsd = 1.5
        older.outputTokens = 120
        store.recents = [older, row("recent", at: 200)]
        store.rebuild()
        let list = DrawerChatList()
        #expect(list.load(store: store).rows.first?.id == "recent")
        #expect(!list.load(store: store).manualAvailable)
        store.device.chatOrder = store.sessions.reversed().map(SessionListPipeline.key)
        let manual = list.load(store: store, sort: .manual)
        #expect(manual.manualAvailable && manual.rows.first?.id == "older")
        #expect(list.load(store: store, sort: .cost).rows.first?.id == "older")
        #expect(list.load(store: store, sort: .tokens).rows.first?.id == "older")
        #expect(store.view.sortBy == .updated)
    }

    @Test func olderHitsUseTheirRealFolderAndHiddenRowsStayPrivate() async throws {
        let client = BotsFakeGatewayClient()
        client.onREST { _, path, query, _ in
            if path == "/api/sessions/search" {
                guard query.contains(URLQueryItem(name: "profile", value: "otto")) else { return Data(#"{"results":[]}"#.utf8) }
                return Data(#"{"results":[{"session_id":"older","snippet":"about >>>oranges<<<"},{"session_id":"wrong"},{"session_id":"secret","hidden":true}]}"#.utf8)
            }
            if path == "/api/sessions/older" { return Data(#"{"id":"older","title":"Shopping","cwd":"/w/site/out","archived":true}"#.utf8) }
            if path == "/api/sessions/wrong" { return Data(#"{"id":"wrong","title":"Shopping","cwd":"/w/other"}"#.utf8) }
            throw HTTPError(status: 404, body: nil)
        }
        let store = makeStore(client)
        defer { store.stop() }
        store.projectsByProfile = ["ivy": [SessionProject(id: "site", label: "Site", root: "/w/site", paths: ["/w/site"])]]
        store.recents = [row("oranges", folder: "/w/site")]
        store.rebuild()
        let list = DrawerChatList()
        func read() -> DrawerChatList.Result {
            list.load(store: store, botIDs: ["ivy", "otto"], profile: "ivy", projectKey: "/w/site", query: "oranges")
        }
        #expect(list.load(store: store, profile: "ivy", query: "/w/site").rows.map(\.id) == ["oranges"])
        #expect(read().rows.map(\.id) == ["oranges"])
        #expect(await BotsTest.waitUntil { !read().searching })
        let result = read()
        #expect(!result.failed)
        #expect(result.rows.map(\.id) == ["oranges", "older"])
        let older = try #require(result.rows.last)
        #expect(older.archived && older.profile == "otto")
        #expect(list.raw(older)?.cwd == "/w/site/out")
        #expect(SessionSearch.plain(older.searchSnippet ?? "") == "about oranges")
        #expect(!client.restCalls.contains { $0.path == "/api/sessions/secret" })
        #expect(client.restCalls.filter { $0.path == "/api/sessions/search" }.count == 2)
        list.invalidate(older)
        #expect(read().searching)
        #expect(read().rows.map(\.id) == ["oranges"])
        #expect(list.load(store: store, profile: "ivy").rows.map(\.id) == ["oranges"])
    }

    @Test func lateSearchCannotCrossAStoreBoundary() async {
        let firstClient = BotsFakeGatewayClient()
        firstClient.onREST { _, path, _, _ in
            if path == "/api/sessions/search" {
                try await Task.sleep(for: .seconds(2))
                return Data(#"{"results":[{"session_id":"other"}]}"#.utf8)
            }
            return Data(#"{"id":"other","profile":"ivy","title":"Receipt"}"#.utf8)
        }
        let first = makeStore(firstClient)
        let secondClient = BotsFakeGatewayClient()
        secondClient.onREST { _, _, _, _ in Data(#"{"results":[]}"#.utf8) }
        let second = makeStore(secondClient)
        defer { first.stop(); second.stop() }
        let list = DrawerChatList()
        #expect(list.load(store: first, profile: "ivy", query: "receipt").searching)
        #expect(await BotsTest.waitUntil { !firstClient.restCalls.isEmpty })
        func read() -> DrawerChatList.Result { list.load(store: second, profile: "ivy", query: "receipt") }
        #expect(await BotsTest.waitUntil { !read().searching })
        #expect(!read().failed && read().rows.isEmpty)
        #expect(secondClient.restCalls.count == 1)
    }

    @Test func openClawRetainsTheOriginalChatListWithoutHermesReads() {
        var account = GatewayAccount.botsTestAccount
        account.engine = .openclaw
        let client = BotsFakeGatewayClient(account: account)
        let store = makeStore(client)
        defer { store.stop() }
        store.recents = [row("other", "otto"), row("active"), row("hidden")]
        store.rebuild()
        let list = DrawerChatList()
        let result = list.load(store: store, profile: "ivy", query: "unrelated", hidden: ["hidden"])
        #expect(!result.searching)
        #expect(result.rows.map(\.id) == ["active"])
        #expect(client.restCalls.isEmpty)
    }

    @Test func retryDoesNotLoopAndChangingSearchCancelsTheOldRequest() async {
        let client = BotsFakeGatewayClient()
        let store = makeStore(client)
        defer { store.stop() }
        let list = DrawerChatList()
        func read(_ query: String) -> DrawerChatList.Result {
            list.load(store: store, profile: "ivy", query: query)
        }
        #expect(read("old").searching)
        #expect(read("new").searching)
        #expect(await BotsTest.waitUntil { read("new").failed })
        #expect(read("new").empty == SessionsSearchWords.failedTitle)
        #expect(client.restCalls.count == 1)
        client.onREST { _, _, _, _ in Data(#"{"results":[]}"#.utf8) }
        list.retry()
        #expect(await BotsTest.waitUntil { !read("new").searching })
        #expect(!read("new").failed)
        #expect(client.restCalls.count == 2)
        #expect(read("again").searching)
        list.cancel()
        #expect(!read("").searching)
    }

    @Test func requestArchiveOnceAndRetryAfterFailure() async {
        let client = BotsFakeGatewayClient()
        let store = makeStore(client)
        defer { store.stop() }
        store.archivedLoadState = .idle
        let list = DrawerChatList()
        func read() -> DrawerChatList.Result { list.load(store: store, filter: .archived) }
        #expect(read().searching)
        #expect(await BotsTest.waitUntil { read().failed })
        #expect(read().empty == SessionsLoadWords.archivedTitle)
        #expect(client.restCalls.count == 1)
        client.onREST { _, _, _, _ in Data(#"{"sessions":[{"id":"archive","profile":"ivy","archived":true}]}"#.utf8) }
        list.retry()
        #expect(await BotsTest.waitUntil { !read().searching })
        #expect(read().rows.map(\.id) == ["archive"])
        #expect(!read().failed)
        #expect(client.restCalls.count == 2)
    }
}
