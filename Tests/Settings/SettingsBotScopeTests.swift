import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct SettingsBotScopeTests {
    private final class Base: GatewaySettingsServices {
        let configStore: GatewayConfigStore?
        let settingsAPI: GatewaySettingsAPI?
        let isReadOnlyGateway: Bool
        init(client: PagesFakeClient, readOnly: Bool = false) {
            settingsAPI = GatewaySettingsAPI(client: client)
            configStore = GatewayConfigStore(api: settingsAPI!, readOnly: readOnly)
            isReadOnlyGateway = readOnly
        }
    }

    @Test func defaultMapping() {
        #expect(SettingsBotScope.apiProfile("default") == nil)
        #expect(SettingsBotScope.apiProfile("") == nil)
        #expect(SettingsBotScope.apiProfile("ivy") == "ivy")
    }

    @Test func switchReloadsAndPendingSaveKeepsItsProfile() async throws {
        let client = PagesFakeClient { request in
            if request.path == "/api/config", request.method == "GET" {
                let profile = request.query["profile"] ?? "default"
                return ["agent": ["max_turns": profile == "ivy" ? 20 : 90]]
            }
            if request.path == "/api/config/schema" { return ["fields": [:]] }
            return ["ok": true]
        }
        let base = Base(client: client)
        let scope = SettingsBotScope(base: base)
        #expect(scope.configStore === base.configStore)
        scope.select("ivy")
        let ivy = try #require(scope.configStore)
        await ivy.load()
        #expect(ivy.value("agent.max_turns") == 20)
        ivy.set("agent.max_turns", 25)
        scope.select("wren")
        let wren = try #require(scope.configStore)
        #expect(ivy !== wren)
        await wren.load()
        #expect(wren.value("agent.max_turns") == 90)
        for _ in 0..<100 where !client.log.contains(where: { $0.method == "PUT" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let put = try #require(client.log.first { $0.method == "PUT" })
        #expect(put.path == "/api/config")
        #expect(put.query["profile"] == "ivy")
        #expect(put.body == ["config": ["agent": ["max_turns": 25]]])
        #expect(client.log.contains { $0.path == "/api/config/schema" && $0.query["profile"] == "wren" })
        scope.select("default")
        #expect(scope.configStore === base.configStore)
        #expect(scope.settingsAPI?.profile == nil)
    }

    @Test func schemaAndEnvironmentUseTheSelectedProfile() async throws {
        let client = PagesFakeClient { _ in ["ok": true, "value": "fixture-value"] }
        let api = GatewaySettingsAPI(client: client, profile: "ivy")
        _ = try await api.schema()
        _ = try await api.defaults()
        _ = try await api.env()
        try await api.setEnv("DEMO_KEY", value: "fixture-value")
        _ = try await api.revealEnv("DEMO_KEY")
        try await api.deleteEnv("DEMO_KEY")
        #expect(client.log.count == 6)
        #expect(client.log.allSatisfy { $0.query["profile"] == "ivy" })
    }

    @Test func readOnlyPropagates() {
        let scope = SettingsBotScope(base: Base(client: PagesFakeClient { _ in [:] }, readOnly: true))
        scope.select("ivy")
        #expect(scope.configStore?.readOnly == true)
    }
}
