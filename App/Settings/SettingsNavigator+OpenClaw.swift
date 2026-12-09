// OpenClaw Settings root-target routing extension keeping `SettingsNavigator.swift` minimal and Hermes-safe.

import UIKit

@MainActor
extension SettingsNavigator {
    static func openClawCategory(of id: String) -> SettingsCategory? {
        switch id {
        case "openclaw:models", "openclaw:search", "openclaw:config", "openclaw:approvals", "openclaw:questions",
             "openclaw:voice", "openclaw:devices", "openclaw:status", "openclaw:labs", "openclaw:debug", "openclaw:about":
            return .gateway
        case "openclaw:secrets", "openclaw:profile":
            return .accounts
        case "openclaw:skills", "openclaw:skill-workshop", "openclaw:plugins", "openclaw:mcp",
             "openclaw:channels", "openclaw:dreaming", "openclaw:memory", "openclaw:memory-import", "openclaw:workboard",
             "openclaw:dashboards", "openclaw:activity", "openclaw:systems", "openclaw:portals", "openclaw:live",
             "openclaw:custodian", "openclaw:meetings", "openclaw:files":
            return .tools
        default:
            return nil
        }
    }

    /// The page behind an `openclaw:` route id (nil for an unknown id, or when no OpenClaw gateway is signed in).
    static func openClawPage(_ id: String, app: AppModel) -> UIViewController? {
        guard let client = app.gateway, let account = app.account, account.isOpenClaw else { return nil }
        return switch id {
        case "openclaw:models": OpenClawModelsScreen.make(client: client, account: account)
        case "openclaw:search": OpenClawWebSearchScreen.make(client: client, account: account)
        case "openclaw:config": OpenClawConfigScreen.make(client: client, account: account)
        case "openclaw:approvals": OpenClawExecApprovalsScreen.make(client: client, account: account)
        case "openclaw:questions": OpenClawQuestionsScreen.make(client: client, account: account)
        case "openclaw:voice": OpenClawVoiceSettingsScreen.make(client: client, account: account)
        case "openclaw:devices": OpenClawGatewayControlScreen.make(client: client, account: account, initialTab: .devices)
        case "openclaw:status": OpenClawGatewayControlScreen.make(client: client, account: account, initialTab: .status)
        case "openclaw:labs": OpenClawLabsScreen.make(client: client, account: account)
        case "openclaw:debug": OpenClawDebugScreen.make(client: client, account: account)
        case "openclaw:about": OpenClawAboutScreen.make(client: client, account: account)
        case "openclaw:secrets": OpenClawSecretsScreen.make(client: client, account: account)
        case "openclaw:profile": OpenClawProfileActivityScreen.make(client: client, account: account, bots: app.bots)
        case "openclaw:skills": OpenClawSkillsScreen.make(client: client, account: account)
        case "openclaw:skill-workshop": OpenClawSkillWorkshopScreen.make(client: client, account: account, bots: app.bots)
        case "openclaw:plugins": OpenClawPluginsScreen.make(client: client, account: account)
        case "openclaw:mcp": OpenClawMCPScreen.make(client: client, account: account)
        case "openclaw:channels": OpenClawChannelsScreen.make(client: client, account: account)
        case "openclaw:dreaming": OpenClawDreamingScreen.make(client: client, account: account, bots: app.bots)
        case "openclaw:memory": OpenClawMemoryWikiScreen.make(client: client, account: account, bots: app.bots)
        case "openclaw:memory-import": OpenClawMemoryImportScreen.make(client: client, account: account, bots: app.bots)
        case "openclaw:workboard": OpenClawWorkboardScreen.make(client: client, account: account, bots: app.bots)
        case "openclaw:dashboards": OpenClawDashboardsScreen.make(client: client, account: account)
        case "openclaw:activity": OpenClawActivityScreen.make(client: client, account: account)
        case "openclaw:systems": OpenClawSystemsWorktreesScreen.make(client: client, account: account)
        case "openclaw:portals": OpenClawSystemsWorktreesScreen.make(client: client, account: account, initialTab: .portals)
        case "openclaw:live": OpenClawLiveWorkspaceScreen.make(client: client, account: account)
        case "openclaw:custodian": OpenClawCustodianScreen.make(client: client, account: account)
        case "openclaw:meetings": OpenClawMeetingsLogbookScreen.make(client: client, account: account)
        case "openclaw:files": OpenClawAgentFilesScreen.make(client: client, account: account, bots: app.bots)
        default: nil
        }
    }

    static func openOpenClawRoot(_ id: String, router: SettingsRouter) -> Bool {
        guard let app = router.services as? AppModel, let page = openClawPage(id, app: app) else { return false }
        page.navigationItem.largeTitleDisplayMode = .never
        router.push(page)
        return true
    }
}
