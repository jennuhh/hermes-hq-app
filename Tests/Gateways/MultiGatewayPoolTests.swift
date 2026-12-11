// [all-gateways] Milestone 2 unit tests: GatewayPoolPolicy, CloudSleepTracker, SignInService client pooling,
// MultiGatewayPool guardrails (off=0 sockets, sleeping Cloud, auth park, wake, promote/demote), and
// GatewaySwitcherModel skipAccounts + liveUnreadCount integration.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

/// Lightweight scripted GatewayClient for multi-gateway pool tests.
nonisolated final class PoolFakeClient: GatewayClient, Sendable {
    private struct State: Sendable {
        var connection: ConnectionState = .ready
        var shutDown = false
        var shutdownCount = 0
        var powerSaving = false
        var backgroundCount = 0
        var foregroundCount = 0
        var events: [UUID: AsyncStream<GatewayEvent>.Continuation] = [:]
        var states: [UUID: AsyncStream<ConnectionState>.Continuation] = [:]
        var profiles: [JSONValue] = []
    }

    let account: GatewayAccount
    private let state = Mutex(State())

    init(account: GatewayAccount, initialConnection: ConnectionState = .ready, profiles: [JSONValue] = []) {
        self.account = account
        state.withLock {
            $0.connection = initialConnection
            $0.profiles = profiles
        }
    }

    var connectionState: ConnectionState { state.withLock { $0.connection } }
    var isShutDown: Bool { state.withLock { $0.shutDown } }
    var shutdownCount: Int { state.withLock { $0.shutdownCount } }
    var powerSaving: Bool { state.withLock { $0.powerSaving } }
    var backgroundCount: Int { state.withLock { $0.backgroundCount } }
    var foregroundCount: Int { state.withLock { $0.foregroundCount } }
    var latestReady: JSONValue? { ["heartbeat": true, "change_events": true] }

    func emitConnection(_ next: ConnectionState) {
        let streams = state.withLock { s -> [AsyncStream<ConnectionState>.Continuation] in
            s.connection = next
            return Array(s.states.values)
        }
        for c in streams { c.yield(next) }
    }

    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        Data("{}".utf8)
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        if method == "profiles.list" {
            let rows = state.withLock { $0.profiles }
            return .object(["profiles": .array(rows)])
        }
        if method == "session.active_list" {
            return .object(["sessions": .array([])])
        }
        return .object([:])
    }

    func events() -> AsyncStream<GatewayEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            state.withLock { $0.events[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.events.removeValue(forKey: id) }
            }
        }
    }

    func connectionStates() -> AsyncStream<ConnectionState> {
        let id = UUID()
        let current = connectionState
        return AsyncStream { continuation in
            state.withLock { $0.states[id] = continuation }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.states.removeValue(forKey: id) }
            }
        }
    }

    func appDidBecomeActive() { state.withLock { $0.foregroundCount += 1 } }
    func appDidEnterBackground() { state.withLock { $0.backgroundCount += 1 } }
    func setPowerSaving(_ saving: Bool) { state.withLock { $0.powerSaving = saving } }
    func reconnectNow() {}
    func shutdown() {
        let (events, states) = state.withLock { s -> ([AsyncStream<GatewayEvent>.Continuation], [AsyncStream<ConnectionState>.Continuation]) in
            s.shutDown = true
            s.shutdownCount += 1
            let e = Array(s.events.values); s.events.removeAll()
            let st = Array(s.states.values); s.states.removeAll()
            return (e, st)
        }
        for c in events { c.finish() }
        for c in states { c.finish() }
    }
}

/// Counting probe to verify `GatewaySwitcherModel.skipAccounts` skips pooled live gateways.
nonisolated final class CountingParkedReader: ParkedAccountReading, Sendable {
    private let reads = Mutex(0)
    var count: Int { reads.withLock { $0 } }
    func read(id: String, profile: String?) async throws -> AccountProbe.Answer {
        reads.withLock { $0 += 1 }
        return .missing
    }
    func keepAlive(olderThan age: TimeInterval) async throws -> AccountProbe.Answer { .session(.null) }
    func finish() {}
}

@MainActor
@Suite(.serialized)
struct MultiGatewayPoolTests {
    private func makeStore(_ accounts: [StoredAccount]) throws -> (AccountStore, AccountVault) {
        let vault = AccountVault(
            service: "hqn.tests.pool.\(UUID().uuidString)",
            signedOutKey: "hqn.tests.pool.signedOut.\(UUID().uuidString)"
        )
        let store = AccountStore(vault: vault)
        for account in accounts {
            try store.save(account)
        }
        return (store, vault)
    }

    // MARK: - Pure Policy & CloudSleepTracker

    @Test func policyRespectsSessionSleepAndAuthPark() {
        #expect(GatewayPoolPolicy.shouldDial(hasSession: true, isSleepingCloud: false, isParkedAuth: false))
        #expect(!GatewayPoolPolicy.shouldDial(hasSession: false, isSleepingCloud: false, isParkedAuth: false))
        #expect(!GatewayPoolPolicy.shouldDial(hasSession: true, isSleepingCloud: false, isParkedAuth: true))
        #expect(!GatewayPoolPolicy.shouldDial(hasSession: true, isSleepingCloud: true, isParkedAuth: false, allowWake: false))
        #expect(GatewayPoolPolicy.shouldDial(hasSession: true, isSleepingCloud: true, isParkedAuth: false, allowWake: true))

        #expect(GatewayPoolPolicy.resolveStatus(hasSession: true, isSleepingCloud: false, isParkedAuth: false, connection: .ready).tone == .online)
        #expect(GatewayPoolPolicy.resolveStatus(hasSession: true, isSleepingCloud: false, isParkedAuth: false, connection: .connecting).tone == .pending)
        #expect(GatewayPoolPolicy.resolveStatus(hasSession: true, isSleepingCloud: true, isParkedAuth: false, connection: nil) == .sleepingCloud)
        #expect(GatewayPoolPolicy.resolveStatus(hasSession: true, isSleepingCloud: false, isParkedAuth: true, connection: .ready) == .signedOut)
    }

    @Test func settledBotsCarryForwardCachedRosterWhenLiveIsEmpty() {
        let cached = [Bot(id: "default", name: "Hermes", isWorking: false, unread: false, pinned: false, hidden: false)]
        #expect(GatewayPoolPolicy.settledBots(live: [], cached: cached) == cached)
        let fresh = [Bot(id: "otto", name: "Otto", isWorking: false, unread: false, pinned: false, hidden: false)]
        #expect(GatewayPoolPolicy.settledBots(live: fresh, cached: cached) == fresh)
    }

    @Test func cloudSleepTrackerTracksSleepingAndAwakeHosts() {
        let tracker = CloudSleepTracker()
        let sleepURL = URL(string: "https://sleepy.example.com")!
        let awakeURL = URL(string: "https://awake.example.com")!

        tracker.update(agents: [
            CloudAgent(id: "1", name: "Sleepy", status: "running", dashboardURL: sleepURL, gatewayState: "active", isSleeping: true),
            CloudAgent(id: "2", name: "Awake", status: "running", dashboardURL: awakeURL, gatewayState: "active", isSleeping: false),
        ])
        #expect(tracker.isSleeping(sleepURL))
        #expect(!tracker.isSleeping(awakeURL))

        tracker.markAwake(sleepURL)
        #expect(!tracker.isSleeping(sleepURL))
    }

    // MARK: - SignInService multi-client pool

    @Test func signInServicePoolsAndPromotesClientsWithoutTeardown() throws {
        let a = StoredAccount(url: "http://127.0.0.1:9801", username: "qa", cookies: [SavedCookie(name: "s", value: "1", domain: "127.0.0.1")])
        let b = StoredAccount(url: "http://127.0.0.1:9802", username: "qa", cookies: [SavedCookie(name: "s", value: "2", domain: "127.0.0.1")])
        let (store, vault) = try makeStore([a, b])
        defer { vault.removeAll() }

        let accA = try #require(a.gatewayAccount)
        let accB = try #require(b.gatewayAccount)
        let signIn = SignInService(store: store)
        defer { signIn.releaseAllPooledClients() }

        let clientB = signIn.client(for: accB)
        let clientA = signIn.pooledClient(for: accA)
        #expect(!clientB.isShutDown)
        #expect(!clientA.isShutDown)
        #expect(signIn.pooledAccountIDs == [accA.id])

        // Promote A while demoting B: neither socket is shut down.
        #expect(try signIn.promotePooledClient(for: accA, demotingCurrent: true))
        #expect(!clientA.isShutDown)
        #expect(!clientB.isShutDown)
        #expect(signIn.isActiveClient(clientA, for: accA))
        #expect(signIn.pooledAccountIDs == [accB.id])
        #expect((signIn.existingPooledClient(accountId: accB.id) as AnyObject?) === (clientB as AnyObject))

        // Releasing all pooled clients closes B while leaving active A intact.
        signIn.releaseAllPooledClients()
        #expect(clientB.isShutDown)
        #expect(!clientA.isShutDown)
        clientA.shutdown()
    }

    // MARK: - MultiGatewayPool guardrails

    @Test func poolRespectsOffStateSleepingCloudAuthParkAndWake() async throws {
        let primaryStored = StoredAccount(url: "http://127.0.0.1:9811", username: "qa",
                                          cookies: [SavedCookie(name: "s", value: "1", domain: "127.0.0.1")], label: "Mac Studio")
        let awakeStored = StoredAccount(url: "http://127.0.0.1:9812", username: "qa",
                                        cookies: [SavedCookie(name: "s", value: "2", domain: "127.0.0.1")], label: "Home Server")
        let cloudStored = StoredAccount(url: "https://sleepy-agent.example.com", username: "qa",
                                        cookies: [SavedCookie(name: "s", value: "3", domain: "sleepy-agent.example.com")], label: "Cloud Agent")
        let (store, vault) = try makeStore([awakeStored, cloudStored, primaryStored])
        defer { vault.removeAll(); BotFaces.shared.use(nil) }

        let primaryAcc = try #require(primaryStored.gatewayAccount)
        let awakeAcc = try #require(awakeStored.gatewayAccount)
        let cloudAcc = try #require(cloudStored.gatewayAccount)

        // Seed cached roster for the sleeping Cloud gateway so it still renders bots while asleep.
        let dir = BotsTest.tempDirectory()
        let cloudRoster = RosterCacheFile(at: 1000, profiles: [["name": "otto", "display_name": "Otto"]])
        try JSONEncoder().encode(cloudRoster).write(to: RosterDisk.url(dir, RosterDisk.rosterKind, cloudAcc))

        let signIn = SignInService(store: store)
        let pool = MultiGatewayPool(signIn: signIn, cacheDirectory: dir)
        defer { pool.tearDownAll() }

        var createdClients: [String: PoolFakeClient] = [:]
        var sleepingSet: Set<String> = ["sleepy-agent.example.com"]
        pool.isCloudURL = { $0.host == "sleepy-agent.example.com" }
        pool.isSleepingCloud = { $0.host.map { sleepingSet.contains($0) } ?? false }
        pool.makeClient = { account in
            let fake = PoolFakeClient(account: account, profiles: [["name": "default", "display_name": "Hermes"]])
            createdClients[account.id] = fake
            return fake
        }

        // 1. Off: 0 secondary contexts, 0 clients dialed.
        pool.reconcile(primaryId: primaryAcc.id, enabled: false)
        #expect(pool.contexts.isEmpty)
        #expect(createdClients.isEmpty)

        // 2. On: awake secondary dials; sleeping Cloud stays parked with cached bots.
        pool.reconcile(primaryId: primaryAcc.id, enabled: true)
        #expect(pool.contexts.count == 2)
        #expect(pool.context(for: awakeAcc.id)?.hasLiveClient == true)
        #expect(pool.context(for: awakeAcc.id)?.status == .online)
        #expect(pool.context(for: cloudAcc.id)?.hasLiveClient == false)
        #expect(pool.context(for: cloudAcc.id)?.status == .sleepingCloud)
        #expect(pool.context(for: cloudAcc.id)?.bots.map(\.id) == ["otto"])
        #expect(createdClients[cloudAcc.id] == nil)

        // 3. Explicit wake dials the sleeping Cloud gateway.
        sleepingSet.remove("sleepy-agent.example.com")
        pool.wakeAndConnect(accountId: cloudAcc.id)
        #expect(pool.context(for: cloudAcc.id)?.hasLiveClient == true)
        #expect(createdClients[cloudAcc.id] != nil)

        // 4. Auth rejection parks the secondary gateway so reconcile will not redial it.
        let awakeClient = try #require(createdClients[awakeAcc.id])
        awakeClient.emitConnection(.signedOut(reason: "session expired"))
        await BotsTest.waitUntil(.seconds(2)) { pool.parkedAuthAccounts.contains(awakeAcc.id) }
        #expect(awakeClient.isShutDown)
        #expect(pool.context(for: awakeAcc.id)?.status == .signedOut)

        let dialsBefore = createdClients.count
        pool.reconcile(primaryId: primaryAcc.id, enabled: true)
        #expect(pool.context(for: awakeAcc.id)?.hasLiveClient == false)
        #expect(createdClients.count == dialsBefore)

        // 5. Turning All Gateways off tears down every secondary context and shuts down clients.
        pool.reconcile(primaryId: primaryAcc.id, enabled: false)
        #expect(pool.contexts.isEmpty)
        #expect(createdClients[cloudAcc.id]?.isShutDown == true)
    }

    @Test func switcherSkipsRestProbesForLivePooledGatewaysAndReadsLiveUnread() async throws {
        let a = StoredAccount(url: "http://127.0.0.1:9821", username: "qa", cookies: [SavedCookie(name: "s", value: "1", domain: "127.0.0.1")])
        let b = StoredAccount(url: "http://127.0.0.1:9822", username: "qa", cookies: [SavedCookie(name: "s", value: "2", domain: "127.0.0.1")])
        let (store, vault) = try makeStore([a, b])
        defer { vault.removeAll() }

        let accA = try #require(a.gatewayAccount)
        let accB = try #require(b.gatewayAccount)
        let dir = BotsTest.tempDirectory()
        let roster = RosterCacheFile(at: 0, profiles: [
            ["name": "ivy", "canonical_session": ["id": "s-ivy", "last_active": 100, "message_count": 6]],
        ])
        try JSONEncoder().encode(roster).write(to: RosterDisk.url(dir, RosterDisk.rosterKind, accA))

        let reader = CountingParkedReader()
        let switcher = GatewaySwitcherModel(store: store, directory: dir)
        switcher.currentId = { accB.id }
        switcher.skipAccounts = { [accA.id] }
        switcher.liveUnreadCount = { $0 == accA.id ? 3 : nil }
        switcher.makeProbe = { _ in reader }

        await switcher.check()
        #expect(reader.count == 0)
        #expect(switcher.otherNews == 3)
    }

    @Test func poolExcludesOpenClawGatewaysAndTearsDownWhenFocusedOnOpenClaw() throws {
        let hermesA = StoredAccount(url: "https://a.example.com", username: "qa", cookies: [SavedCookie(name: "s", value: "1", domain: "a.example.com")], label: "Studio", engine: .hermes)
        let hermesB = StoredAccount(url: "https://b.example.com", username: "qa", cookies: [SavedCookie(name: "s", value: "2", domain: "b.example.com")], label: "Home", engine: .hermes)
        var openClaw = StoredAccount(url: "https://oc.example.com", username: "qa", cookies: nil, label: "OpenClaw Lab", engine: .openclaw)
        openClaw.openclaw = OpenClawCredentials(token: "demo", devicePrivateKey: Data(repeating: 1, count: 32), clientId: "test")
        let (store, vault) = try makeStore([hermesA, hermesB, openClaw])
        defer { vault.removeAll() }

        let accA = try #require(hermesA.gatewayAccount)
        let accB = try #require(hermesB.gatewayAccount)
        let accOC = try #require(openClaw.gatewayAccount)

        let signIn = SignInService(store: store)
        let pool = MultiGatewayPool(signIn: signIn, cacheDirectory: BotsTest.tempDirectory())
        var dialed: [String: PoolFakeClient] = [:]
        pool.makeClient = { account in
            let fake = PoolFakeClient(account: account)
            dialed[account.id] = fake
            return fake
        }

        // Focused on Hermes A: only Hermes B is pooled; OpenClaw is never dialed.
        pool.reconcile(primaryId: accA.id, enabled: true)
        #expect(Set(pool.contexts.keys) == [accB.id])
        #expect(dialed[accB.id] != nil)
        #expect(dialed[accOC.id] == nil)

        // Switching focus to OpenClaw tears down the secondary Hermes pool cleanly.
        pool.reconcile(primaryId: accOC.id, enabled: true)
        #expect(pool.contexts.isEmpty)
        #expect(dialed[accB.id]?.isShutDown == true)
    }
}
