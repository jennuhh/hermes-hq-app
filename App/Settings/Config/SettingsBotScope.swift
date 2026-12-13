import Observation
import SwiftUI

/// A page owns its immutable API/store pair. Switching never retargets an in-flight write.
@MainActor @Observable final class SettingsBotScope: GatewaySettingsServices {
    private(set) var profile: String
    private(set) var configStore: GatewayConfigStore?
    var settingsAPI: GatewaySettingsAPI? { configStore?.api }
    let isReadOnlyGateway: Bool
    @ObservationIgnored private let base: any GatewaySettingsServices

    init(base: any GatewaySettingsServices, profile: String = "default") {
        self.base = base
        self.profile = profile
        isReadOnlyGateway = base.isReadOnlyGateway
        configStore = Self.store(base: base, profile: profile)
    }

    nonisolated static func apiProfile(_ profile: String) -> String? {
        BotModelPages.isDefault(profile) ? nil : profile
    }

    private static func store(base: any GatewaySettingsServices, profile: String) -> GatewayConfigStore? {
        guard let profile = apiProfile(profile) else { return base.configStore }
        return base.settingsAPI.map { GatewayConfigStore(api: GatewaySettingsAPI(client: $0.client, profile: profile), readOnly: base.isReadOnlyGateway) }
    }

    func select(_ profile: String) {
        guard profile != self.profile else { return }
        configStore?.flush()
        self.profile = profile
        configStore = Self.store(base: base, profile: profile)
    }
}

/// Scopes a Models or Advanced settings page to the selected bot; the page renders `SettingsBotSection(router:)`
/// inline as its first List section so it scrolls naturally with the form (just like Capabilities) instead of
/// floating over scrolled rows.
struct SettingsBotPage<Content: View>: View {
    let router: SettingsRouter
    let content: (SettingsRouter, GatewayConfigStore) -> Content
    @State private var scope: SettingsBotScope?

    init(router: SettingsRouter, @ViewBuilder content: @escaping (SettingsRouter, GatewayConfigStore) -> Content) {
        self.router = router
        self.content = content
        let base = router.services as? GatewaySettingsServices
        _scope = State(initialValue: base.map { SettingsBotScope(base: $0, profile: router.botSettingsOverride?.profile ?? "default") })
    }

    var body: some View {
        if let scope, let store = scope.configStore {
            let scoped = router.copy(botSettingsOverride: scope)
            content(scoped, store)
                .id(scope.profile)
                .onDisappear { store.flush() }
        }
    }
}

/// Inline top List section for the selected bot when wrapped by `SettingsBotPage`; renders nothing when opened
/// directly for a specific bot (e.g. Bot Info › Brain or More › Bot Profiles).
struct SettingsBotSection: View {
    let router: SettingsRouter

    var body: some View {
        if let scope = router.botSettingsOverride {
            Section {
                MoreBotPicker(bots: router.services.bots, selection: Binding(get: { scope.profile }, set: {
                    Haptics.play(.selection)
                    scope.select($0)
                }), identifier: "settings.bot")
            }
        }
    }
}
