import SwiftUI
import UIKit

// [browser] Watch Browser's hooks into the app: the account's browser service, the chat's card and ⋯ › Watch Browser,
// the Bots row menu's Watch Browser, and "Ask Hermes to Install It" (the main bot's chat with the request typed).

extension AppModel {
    /// The scope a chat's card and Watch Browser use: the card matches only the chat driving the browser now
    /// (`BrowserScope.drivenRow`, a Bot Chat's earlier `ownChats` included); the viewer prefers this chat's own
    /// browser and falls back to the bot's browser (`BrowserScope.viewerRow`).
    func browserScope(for model: any ChatSessionModel) -> BrowserScope {
        let live = model as? LiveChatSession
        let profile = model.profile.isEmpty ? "default" : model.profile
        let name = live?.botName ?? botStore?.bot(named: profile)?.name ?? model.title
        let ids = Array(Set([live?.storedSessionId, live?.resolvedStoredId, live?.pageSessionId, live?.runtimeSessionId]
            .compactMap { $0 }.filter { !$0.isEmpty })).sorted()
        if live?.isBotChat ?? false {
            let own = botStore?.ownChatIds(profile) ?? []
            return BrowserScope(profile: profile, title: name, ownChats: Array(Set(ids).union(own)).sorted())
        }
        return BrowserScope(profile: profile, sessionIds: ids, title: name, chatOnly: true)
    }

    func openBrowser(_ scope: BrowserScope, from presenter: UIViewController) {
        guard let browser else { return }
        // [presence] Its notice has nothing left to offer once its viewer is up.
        PresenceNotice.shared.dismiss(about: scope.profile)
        // [presence] "Ask Hermes to Install It" queues the request in the main bot's chat (spec 3x-presence §10): sent at
        // once when the bot is free, after its reply otherwise. Nothing is typed for the person to send.
        BrowserViewerController.present(scope: scope, service: browser, from: presenter,
                                        canAsk: { [weak self] in try self?.canAskMainBot() },
                                        askToInstall: { [weak self] prompt in
            try await MainBotRequest.queue(text: prompt, title: prompt == BrowserSetupPrompt.update ? MainBotRequest.browserUpdateTitle : MainBotRequest.browserTitle,
                                           linkReady: { self?.connection == .ready })
        }, openPlugins: { [weak self] in
            self.map { CapabilitiesViewController(services: $0, profile: scope.profile, tab: .plugins) }
        }, helper: (try? MainBotRequest.mainBot(bots))?.name, cloudGateway: CloudGatewayFlow.isCloud(account?.baseURL),
           // [browser-update] "Update the Add-on": the same sheet as Settings' "Add-on Update Available" row.
           updateAddOn: PushRegistrar.available ? { [weak self] in
            guard let self else { return }
            Task { @MainActor in _ = await PushSetupOffer.shared.check(model: self, fromSettings: true, from: nil) }
        } : nil)
    }

    /// Browser is a local, collaborative preview. Watch Browser is the separate browser on the bot's computer.
    func installBrowser(on screen: ChatViewController, menus: ChatMenus) {
        guard account?.isOpenClaw != true else { return }
        if let previewTabs {
            previewTabs.register(screen)
            screen.onOpenPreviewSuggestion = { [weak previewTabs, weak screen] target in
                guard let screen else { return }
                previewTabs?.openSuggestion(target, on: screen)
            }
            #if targetEnvironment(macCatalyst)
            screen.onNewBrowserTab = { [weak previewTabs, weak screen] in
                guard let screen else { return }
                previewTabs?.newTab(on: screen)
            }
            screen.isInAppBrowserOpen = { [weak previewTabs, weak screen] in
                guard let screen else { return false }
                return previewTabs?.isOpen(for: screen) == true
            }
            screen.onToggleInAppBrowser = { [weak previewTabs, weak screen] in
                guard let screen else { return }
                previewTabs?.toggleBrowser(for: screen)
            }
            #endif
        }
        if browser != nil {
            screen.onWatchAgentBrowser = { [weak self, weak screen] in
                guard let self, let screen else { return }
                #if targetEnvironment(macCatalyst)
                if let inspector = MacInspector.beside(screen), inspector.shownBrowser is BrowserViewerController {
                    if inspector.isShowingBrowser { inspector.closeBrowser() }
                    else { inspector.selectDynamicTab(.browser) }
                    return
                }
                #endif
                self.openBrowser(self.browserScope(for: screen.session), from: screen)
            }
            if screen.onToggleInAppBrowser == nil {
                screen.onToggleInAppBrowser = screen.onWatchAgentBrowser
                screen.isInAppBrowserOpen = { [weak screen] in
                    guard let screen else { return false }
                    return BrowserViewerController.isWatching(profile: screen.session.profile.isEmpty ? "default" : screen.session.profile)
                }
            }
        }
        menus.slotItems[.browser] = { [weak screen, weak menus] in
            guard let screen else { return [] }
            var items: [UIMenuElement] = []
            #if targetEnvironment(macCatalyst)
            if screen.onNewBrowserTab != nil, let toggle = screen.onToggleInAppBrowser {
                let action = UIAction(title: screen.isInAppBrowserOpen?() == true ? "Hide Browser" : "Browser",
                                      image: UIImage(systemName: "globe")) { _ in toggle() }
                action.accessibilityIdentifier = "chat.more.preview"
                items.append(action)
            }
            #endif
            if let watch = screen.onWatchAgentBrowser {
                let rule = BrowserMenuRule.chatItem(offline: menus?.offline ?? false)
                let item = UIAction(title: DeviceWord.isMac ? "Watch Browser" : BrowserMenuRule.title,
                                    subtitle: rule.subtitle, image: UIImage(systemName: "safari"),
                                    attributes: rule.disabled ? .disabled : []) { _ in watch() }
                if rule.disabled { item.accessibilityHint = "Offline" }
                item.accessibilityIdentifier = "chat.more.browser"
                items.append(item)
            }
            return items
        }
        guard let browser else { return }
        let model = screen.session
        let fallback = browserScope(for: model)
        // [presence] An ask notice about this bot is old news once its chat (and the card saying the same) is up.
        PresenceNotice.shared.dismissAsk(about: fallback.profile)
        BrowserChatCard.install(on: screen, service: browser, scope: { [weak self, weak model] in
            guard let self, let model else { return fallback }
            return self.browserScope(for: model)
        }) { [weak self] scope, presenter in
            self?.openBrowser(scope, from: presenter)
        }
    }

    private static var browserInfoInstalled = false

    /// Bots › a bot's menu › More › Watch Browser, and Bot Info's Computer group ([presence]: Watch Browser, Profile and
    /// Window, the alert switch and the screen stream's row; App/Presence/ComputerInfoSection.swift).
    func registerBrowserMenu() {
        if !Self.browserInfoInstalled {
            Self.browserInfoInstalled = true
            BotInfoHooks.sections.append { [weak self] bot, host in
                guard self?.account?.isOpenClaw != true else { return nil }
                return self?.computerInfoSection(bot, host: host)
            }
        }
        BotMenuHooks.providers[.watchBrowser] = { [weak self] bot, host in
            guard self?.account?.isOpenClaw != true else { return nil }
            guard self?.browser != nil else { return nil }
            return .action("Watch Browser", "safari") { [weak self, weak host] in
                guard let self, let host else { return }
                self.openBrowser(BrowserScope(profile: bot.id, title: bot.name), from: host)
            }
        }
    }

}
