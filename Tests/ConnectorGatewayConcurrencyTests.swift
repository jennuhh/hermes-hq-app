import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@MainActor struct ConnectorGatewayConcurrencyTests {
    @Test func rapidToggleDiscoversOnlyAfterFinalEnableWithoutAView() async throws {
        let client = BotsFakeGatewayClient()
        let release = Gate()
        client.onREST { _, _, _, _ in
            _ = await release.wait()
            return Data("{}".utf8)
        }
        client.on("reload.mcp") { _ in [:] }
        client.on("mcp.servers.list") { _ in ["servers": [["name": "mail", "enabled": true]]] }
        client.on("mcp.servers.test") { _ in ["ok": true, "tools": [["name": "send"]]] }
        let parent = CapabilitiesModel(services: CapabilitiesFakeServices(CapabilitiesStore(client: client)),
                                       profile: "otto", tab: .connectors)
        let server = McpServer(name: "mail", transport: "http", enabled: true, source: "config", plugin: nil,
                               status: "connected", tools: 1, auth: nil, url: nil, command: nil, hasHeaders: false)
        parent.servers = [server]
        let page = ConnectorPageModel(parent: parent, server: server)
        page.setEnabled(false)
        let started = await eventually { !client.restCalls.isEmpty }
        #expect(started)
        page.setEnabled(true)
        page.setEnabled(false)
        page.setEnabled(true)
        #expect(!page.confirmedEnabled)
        #expect(client.calls("mcp.servers.test").isEmpty)
        release.open()
        let loaded = await eventually { page.toolsState == .loaded }
        #expect(loaded)
        let writes = try client.restCalls.compactMap { call -> Bool? in
            guard call.method == "PUT", let body = call.body else { return nil }
            return try JSONValue.parse(body)["enabled"]?.bool
        }
        #expect(writes == [false, true])
        #expect(client.calls("mcp.servers.test").count == 1)
        #expect(page.confirmedEnabled)
    }

    @Test func firstLoadFetchesOnlyTheSelectedPanel() async {
        let client = FakeOpenClawNativeClient()
        client.onAny { _, _, _ in [:] }
        let model = OpenClawGatewayControlModel(client: client, account: client.account, initialTab: .devices)
        await model.loadAll()
        #expect(client.recordedCalls.map(\.method).sorted() == ["device.pair.list", "node.list", "node.pair.list", "system-presence", "system.info"])
        client.resetCalls()
        model.tab = .status
        await model.loadAll()
        #expect(client.recordedCalls.map(\.method).sorted() == ["health", "status", "system.info", "usage.status"])
    }

    @Test func overviewEventsAndPollsShareThreeSlots() async {
        let client = FakeOpenClawNativeClient()
        let counts = Mutex((active: 0, peak: 0))
        let release = Gate()
        client.onAny { _, _, _ in
            counts.withLock { $0.active += 1; $0.peak = max($0.peak, $0.active) }
            _ = await release.wait()
            counts.withLock { $0.active -= 1 }
            return [:]
        }
        let model = OpenClawGatewayControlModel(client: client, account: client.account)
        let overview = Task { await model.loadAll() }
        let full = await eventually { client.recordedCalls.count >= 3 }
        #expect(full)
        let event = Task { await model.loadDevicesAndNodes() }
        let poll = Task { await model.pingLatencyOnce() }
        let refresh = Task { await model.loadStatusAndVitals(probeHealth: true) }
        try? await Task.sleep(for: .milliseconds(50))
        release.open()
        await overview.value
        await event.value
        await poll.value
        await refresh.value
        let peak = counts.withLock { $0.peak }
        #expect(peak == 3)
        #expect(model.latencySamplesMs.count == 1)
        #expect(client.recordedCalls.contains { $0.method == "system-presence" })
    }

    @Test func lateAndCancelledResponsesCannotPublish() async {
        let client = FakeOpenClawNativeClient()
        let release = Gate()
        let started = Gate()
        client.on("system.info") { _, _ in
            started.open()
            _ = await release.wait()
            return ["hostname": "old"]
        }
        let model = OpenClawGatewayControlModel(client: client, account: client.account)
        let old = Task { await model.pollSystemInfo() }
        _ = await started.wait()
        client.on("system.info") { _, _ in ["hostname": "new"] }
        await model.pollSystemInfo()
        release.open()
        await old.value
        #expect(model.gatewayHost?.hostname == "new")
        let pingStarted = Gate()
        client.on("last-heartbeat") { _, _ in
            pingStarted.open()
            try? await Task.sleep(for: .seconds(2))
            return [:]
        }
        let ping = Task { await model.pingLatencyOnce() }
        _ = await pingStarted.wait()
        ping.cancel()
        await ping.value
        #expect(model.latencySamplesMs.isEmpty)
    }
}
