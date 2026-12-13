import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct PerformancePipelineTests {
    @Test func snapshotSurvivesRemovalAndSlimReadPublishesOnce() async throws {
        let client = BotsFakeGatewayClient()
        let directory = BotsTest.tempDirectory()
        let account = client.account
        let rows = [BotsTest.row("ivy")]
        let url = RosterDisk.url(directory, RosterDisk.rosterKind, account)
        try JSONEncoder().encode(RosterCacheFile(at: 1000, profiles: rows)).write(to: url)
        let seed = await LaunchStoreSnapshot.load(account: account, directory: directory)
        try FileManager.default.removeItem(at: url)
        let store = BotStore(client: client, account: account, cacheDirectory: directory,
                             timing: .fast, autoStart: false, snapshot: seed)
        defer { store.stop() }
        #expect(store.phase == .cache)
        #expect(store.bots.first?.id == "ivy")
        #expect(!seed.matches(account, BotsTest.tempDirectory()))
        var slim = 0
        store.onSlimReady = { slim += 1 }
        client.on("profiles.list") { _ in BotsTest.profilesResult(rows) }
        store.start()
        #expect(await BotsTest.waitUntil { store.phase == .full })
        #expect(slim == 1)
    }

    @Test func previewWindowPausesAndCachesValidEmptyTails() async throws {
        let client = BotsFakeGatewayClient()
        let activity = Mutex((current: 0, high: 0))
        client.onREST { _, path, _, _ in
            guard path.hasSuffix("/messages") else { throw CancellationError() }
            activity.withLock { state in
                state.current += 1
                state.high = max(state.current, state.high)
            }
            defer { activity.withLock { $0.current -= 1 } }
            try await Task.sleep(for: .milliseconds(3))
            return Data(#"{"messages":[]}"#.utf8)
        }
        var timing = SessionStoreTiming.fast
        timing.readsLatest = true
        let store = SessionStore(client: client, account: client.account, cacheDirectory: BotsTest.tempDirectory(),
                                 timing: timing, autoStart: false)
        defer { store.stop() }
        store.recents = (0..<500).map { SidebarSessionRow(id: "chat-\($0)", profile: "ivy", source: "desktop",
                                                          lastActive: Double(500 - $0), messageCount: 2) }
        store.rebuild()
        store.setListVisible(false)
        store.refreshLatest()
        #expect(store.latestReads.isEmpty && store.latestQueue.isEmpty)
        store.setListVisible(true)
        #expect(store.latestReads.count + store.latestQueue.count <= SessionLatestRules.window)
        #expect(await BotsTest.waitUntil { store.latestReads.isEmpty && store.latestQueue.isEmpty })
        #expect(activity.withLock { $0.high } <= SessionLatestRules.parallel)
        let before = client.restCalls.count
        #expect(before == SessionLatestRules.window)
        for _ in 0..<10 { store.refreshLatest() }
        #expect(store.latestQueue.isEmpty && store.latestReads.isEmpty)
        store.recents[0].messageCount = 3
        store.rebuild()
        store.refreshLatest()
        #expect(await BotsTest.waitUntil { client.restCalls.count > before && store.latestReads.isEmpty })
        #expect(client.restCalls.count == before + 1)
        store.appDidEnterBackground()
        store.latestMisses.removeAll()
        store.refreshLatest()
        #expect(store.latestQueue.isEmpty && store.latestReads.isEmpty)
    }

    @Test func projectResolutionInvalidatesWhenLinksOrFoldersChange() {
        let client = BotsFakeGatewayClient()
        let store = SessionStore(client: client, account: client.account, cacheDirectory: BotsTest.tempDirectory(),
                                 timing: .fast, autoStart: false)
        defer { store.stop() }
        let directory = "/demo/project/src"
        func key() -> String { store.projectKeyFor(cwd: directory, profile: "ivy") }
        #expect(key() == SessionProjects.homeKey)
        let project = SessionProject(id: "sample", label: "Sample", root: "/demo/project", paths: ["/demo/project"])
        store.projectsByProfile = ["otto": [project]]
        let expected = SessionProjects.keyAcrossProfiles(cwd: directory, profile: "ivy", projectsByProfile: store.projectsByProfile)
        #expect(expected != SessionProjects.homeKey)
        for _ in 0..<1000 { #expect(key() == expected) }
        store.projectsByProfile.removeAll()
        #expect(key() == SessionProjects.homeKey)
        store.prRepos = [SessionPRRepo(["project": "sample", "path": "/demo/project"])!]
        #expect(key() == "sample")
        store.prRepos = nil
        #expect(key() == SessionProjects.homeKey)
    }

    @Test func boundedRemoteSearchPublishesAndMaintainsRanking() async {
        let client = BotsFakeGatewayClient()
        let activity = Mutex((current: 0, high: 0))
        client.onREST { _, _, query, _ in
            activity.withLock { state in
                state.current += 1
                state.high = max(state.current, state.high)
            }
            defer { activity.withLock { $0.current -= 1 } }
            try await Task.sleep(for: .milliseconds(6))
            let profile = query.first { $0.name == "profile" }?.value ?? "none"
            let page: JSONValue = ["results": [["session_id": .string(profile), "snippet": "hello"]]]
            return try page.encoded()
        }
        let store = SessionStore(client: client, account: client.account, cacheDirectory: BotsTest.tempDirectory(),
                                 timing: .fast, autoStart: false)
        defer { store.stop() }
        let profiles = (0..<64).map { "demo-\($0)" }
        var publications: [Int] = []
        let result = await store.searchReporting("hello", profiles: profiles + profiles) { publications.append($0.count) }
        #expect(publications.first == 1)
        #expect(!result.failed && result.hits.count == profiles.count)
        #expect(Set(result.hits.map(\.profile)) == Set(profiles))
        #expect(client.restCalls.count == profiles.count)
        let peak = activity.withLock { $0.high }
        #expect(peak > 0 && peak <= 4)
    }

    @Test func fastLedgerDoesNotWaitForBackgroundRosterOrRestartIt() async throws {
        let client = BotsFakeGatewayClient()
        client.onREST { _, _, _, _ in Data(#"{"sessions":[{"id":"busy","profile":"ivy"}]}"#.utf8) }
        let ready = Mutex(false)
        client.on("subagent.roster") { _ in
            while !ready.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
            return [:]
        }
        let watch = WorkingLedgerWatch(client: client)
        watch.profiles = { ["ivy", "otto", "herald", "wren"] }
        watch.setWanted(true)
        defer { ready.withLock { $0 = true }; watch.stop() }
        #expect(await BotsTest.waitUntil { watch.storedIds.contains("busy") && client.calls("subagent.roster").count == 2 })
        for _ in 0..<1000 { watch.poke() }
        #expect(client.calls("subagent.roster").count == 2)
        ready.withLock { $0 = true }
        #expect(await BotsTest.waitUntil { client.calls("subagent.roster").count == 4 })
    }

    @Test func retryOnlyOnSchemaRejection() {
        #expect(OpenClawGatewayClient.shouldRetryList(RPCError(code: -32602, message: "invalid params", data: nil)))
        for code in [401, 403, 429, 500, -32601] {
            #expect(!OpenClawGatewayClient.shouldRetryList(RPCError(code: code, message: "unavailable", data: nil)))
        }
    }

    @Test func sidebarFastDecodeMatchesTypedMapAcrossScalars() async throws {
        let data = Data(#"{"recents":{"sessions":[{"id":"s","title":"🌱","profile":"ivy","message_count":7,"unread":true,"pinned":false,"last_active":10.5,"preview":null}]},"messaging":{"sessions":[]},"cron":{"sessions":[]}}"#.utf8)
        let before = try SidebarPayload.decode(JSONValue.parse(data))
        let after = try await SidebarPayload.decode(data: data)
        #expect(before == after)
        await #expect(throws: (any Error).self) { try await SidebarPayload.decode(data: Data("[bad".utf8)) }
    }
}
