import SwiftUI

struct ConfigBotPageContent: View {
    let page: ConfigPage
    let router: SettingsRouter
    let store: GatewayConfigStore

    @ViewBuilder var body: some View {
        switch page.key {
        case "model.main": MainModelView(store: store, router: router)
        case "model.context": ContextWindowView(store: store, router: router, botName: router.defaultBotName)
        case "model.fallbacks": FallbackModelsView(store: store, router: router, botName: router.defaultBotName)
        case "model.auxiliary": AuxiliaryModelsView(router: router, botName: router.defaultBotName)
        case "model.moa": MixtureOfAgentsView(router: router)
        case "advanced.delegation": SubagentsView(store: store, router: router, botName: router.defaultBotName)
        default: ConfigPageView(page: page, store: store, router: router)
        }
    }
}
