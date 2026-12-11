// Tests for `browser.use_real_profile` ("Use My Real Browser Profile") conflict detection and automatic clearing of
// HQ's managed loopback `browser.cdp_url` so Hermes can snapshot the user's default Chromium browser (such as Brave,
// Chrome, Edge, or Chromium) with their logins instead of staying attached to HQ's empty managed Chrome.

import Foundation
import Testing
@testable import HermesHQNative

@Suite struct RealBrowserProfileRuleTests {
    @Test func identifiesManagedLocalCdpDiscoveryRootsOnly() {
        #expect(RealBrowserProfile.isManagedLocalCDP("http://127.0.0.1:9222"))
        #expect(RealBrowserProfile.isManagedLocalCDP("http://127.0.0.1:9223/"))
        #expect(RealBrowserProfile.isManagedLocalCDP("ws://localhost:9222"))
        #expect(RealBrowserProfile.isManagedLocalCDP("http://[::1]:9222"))
        #expect(!RealBrowserProfile.isManagedLocalCDP(""))
        #expect(!RealBrowserProfile.isManagedLocalCDP("http://127.0.0.1"))
        #expect(!RealBrowserProfile.isManagedLocalCDP("ws://127.0.0.1:9222/devtools/browser/abc"))
        #expect(!RealBrowserProfile.isManagedLocalCDP("http://192.0.2.10:9222"))
        #expect(!RealBrowserProfile.isManagedLocalCDP("https://browser.example.com:9222"))
    }

    @Test func detectsConflictsOnlyWhenRealProfileIsEnabled() {
        let off: JSONValue = ["browser": ["use_real_profile": false, "cdp_url": "http://127.0.0.1:9222"]]
        #expect(RealBrowserProfile.conflict(in: off) == nil)

        let managed: JSONValue = ["browser": ["use_real_profile": true, "cdp_url": "http://127.0.0.1:9222"]]
        #expect(RealBrowserProfile.conflict(in: managed) == .managedLocalCDP("http://127.0.0.1:9222"))

        let custom: JSONValue = ["browser": ["use_real_profile": true, "cdp_url": "http://192.0.2.10:9222"]]
        #expect(RealBrowserProfile.conflict(in: custom) == .customCDP("http://192.0.2.10:9222"))

        let fixed: JSONValue = ["browser": ["use_real_profile": true, "cdp_url": "ws://127.0.0.1:9222/devtools/browser/abc"]]
        #expect(RealBrowserProfile.conflict(in: fixed) == .customCDP("ws://127.0.0.1:9222/devtools/browser/abc"))

        let cloud: JSONValue = ["browser": ["use_real_profile": true, "cdp_url": "", "cloud_provider": "hq-browser-use"]]
        #expect(RealBrowserProfile.conflict(in: cloud) == .cloudProvider("hq-browser-use"))

        let localProvider: JSONValue = ["browser": ["use_real_profile": true, "cdp_url": "", "cloud_provider": "local"]]
        #expect(RealBrowserProfile.conflict(in: localProvider) == nil)

        let lightpanda: JSONValue = ["browser": ["use_real_profile": true, "cdp_url": "", "engine": "lightpanda"]]
        #expect(RealBrowserProfile.conflict(in: lightpanda) == .lightpanda)

        let clear: JSONValue = ["browser": ["use_real_profile": true, "cdp_url": ""]]
        #expect(RealBrowserProfile.conflict(in: clear) == nil)
    }
}

@MainActor @Suite(.serialized) struct RealBrowserProfileStoreTests {
    private func makeStore(_ initial: JSONValue) -> (GatewayConfigStore, PagesFakeClient) {
        let client = PagesFakeClient { request in
            switch (request.method, request.path) {
            case ("GET", "/api/config"): initial
            case ("GET", "/api/config/schema"): ["fields": ["browser.use_real_profile": ["type": "boolean"]]]
            case ("GET", "/api/config/defaults"): ["browser": ["use_real_profile": false]]
            default: ["ok": true]
            }
        }
        let store = GatewayConfigStore(api: GatewaySettingsAPI(client: client))
        store.debounce = .milliseconds(20)
        return (store, client)
    }

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func enablingRealProfileClearsManagedLoopbackCdpAndDisablingRestoresIt() async {
        let (store, client) = makeStore([
            "browser": ["use_real_profile": false, "cdp_url": "http://127.0.0.1:9222"],
        ])
        await store.load()

        store.set(RealBrowserProfile.key, .bool(true))
        #expect(store.value(RealBrowserProfile.key) == true)
        #expect(store.value(RealBrowserProfile.cdpURLKey) == "")
        #expect(RealBrowserProfile.conflict(in: store.config) == nil)

        await waitFor { client.log.filter { $0.method == "PUT" }.count == 1 }
        #expect(client.log.first { $0.method == "PUT" }?.body == [
            "config": ["browser": ["use_real_profile": true, "cdp_url": ""]],
        ])

        store.set(RealBrowserProfile.key, .bool(false))
        #expect(store.value(RealBrowserProfile.key) == false)
        #expect(store.value(RealBrowserProfile.cdpURLKey) == "http://127.0.0.1:9222")

        await waitFor { client.log.filter { $0.method == "PUT" }.count == 2 }
        #expect(client.log.filter { $0.method == "PUT" }.last?.body == [
            "config": ["browser": ["use_real_profile": false, "cdp_url": "http://127.0.0.1:9222"]],
        ])
    }

    @Test func enablingRealProfileKeepsCustomRemoteCdpAndSurfacesConflict() async {
        let (store, client) = makeStore([
            "browser": ["use_real_profile": false, "cdp_url": "http://192.0.2.10:9222"],
        ])
        await store.load()

        store.set(RealBrowserProfile.key, .bool(true))
        #expect(store.value(RealBrowserProfile.cdpURLKey) == "http://192.0.2.10:9222")
        #expect(RealBrowserProfile.conflict(in: store.config) == .customCDP("http://192.0.2.10:9222"))

        await waitFor { client.log.filter { $0.method == "PUT" }.count == 1 }
        #expect(client.log.first { $0.method == "PUT" }?.body == [
            "config": ["browser": ["use_real_profile": true]],
        ])
    }

    @Test func resolvingAlreadyEnabledConflictClearsStaleManagedCdpImmediately() async {
        let (store, client) = makeStore([
            "browser": ["use_real_profile": true, "cdp_url": "http://127.0.0.1:9222"],
        ])
        await store.load()

        let conflict = RealBrowserProfile.conflict(in: store.config)
        #expect(conflict == .managedLocalCDP("http://127.0.0.1:9222"))

        ConfigToggleAction.resolve(.managedLocalCDP("http://127.0.0.1:9222"), store: store)
        await waitFor { client.log.filter { $0.method == "PUT" }.count == 1 }
        #expect(client.log.first { $0.method == "PUT" }?.body == [
            "config": ["browser": ["cdp_url": ""]],
        ])
        #expect(RealBrowserProfile.conflict(in: store.config) == nil)
    }
}
