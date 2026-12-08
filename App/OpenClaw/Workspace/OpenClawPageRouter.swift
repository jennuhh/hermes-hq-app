// Routes OpenClawGatewayPageID destinations from the OpenClaw sidebar to the native Gateway screens.

import UIKit

@MainActor
enum OpenClawPageRouter {
    static func makeViewController(
        for page: OpenClawGatewayPageID,
        store: OpenClawWorkspaceStore,
        services: any AppServices,
        onOpenAgentHome: @escaping (OpenClawAgentSummary) -> Void,
        onNewAgent: @escaping () -> Void
    ) -> UIViewController {
        let client = store.client
        let account = store.account
        let bots = services.bots

        switch page {
        case .automations:
            return OpenClawGatewayControlScreen.make(client: client, account: account, initialTab: .status)
        case .workboard:
            return OpenClawWorkboardScreen.make(client: client, account: account, bots: bots)
        case .activity:
            return OpenClawActivityScreen.make(client: client, account: account)
        case .skills:
            return OpenClawSkillsScreen.make(client: client, account: account, agentId: store.activeAgentId)
        case .skillWorkshop:
            return OpenClawSkillWorkshopScreen.make(client: client, account: account, bots: bots)
        case .channels:
            return OpenClawChannelsScreen.make(client: client, account: account)
        case .memoryWiki:
            return OpenClawMemoryWikiScreen.make(client: client, account: account, bots: bots)
        case .dreaming:
            return OpenClawDreamingScreen.make(client: client, account: account, bots: bots)
        case .systems:
            return OpenClawSystemsWorktreesScreen.make(client: client, account: account)
        case .models:
            return OpenClawModelsScreen.make(client: client, account: account)
        case .plugins:
            return OpenClawPluginsScreen.make(client: client, account: account)
        case .gatewayControl:
            return OpenClawGatewayControlScreen.make(client: client, account: account)
        case .configSecrets:
            return OpenClawConfigScreen.make(client: client, account: account)
        case .voice:
            return OpenClawVoiceSettingsScreen.make(client: client, account: account)
        case .debug:
            return OpenClawDebugScreen.make(client: client, account: account)
        case .agents:
            return OpenClawAgentsRosterScreen.make(
                store: store,
                onOpenAgentHome: onOpenAgentHome,
                onNewAgent: onNewAgent
            )
        }
    }
}
