import UIKit

#if !targetEnvironment(macCatalyst)
/// One instance per drawer. It shares the row actions with Sessions, without selecting
/// a tab, loading a hidden controller or borrowing its current filters.
@MainActor final class DrawerActions {
    private let organizer: SessionsOrganizer
    var search: DrawerChatList? {
        get { organizer.drawerSearch }
        set { organizer.drawerSearch = newValue }
    }
    private weak var host: UIViewController?
    private var store: SessionStore? {
        guard let store = organizer.store, !store.account.isOpenClaw else { return nil }
        return store
    }

    init(app: AppModel, host: UIViewController, surface: UIView, open: @escaping (any ChatSessionModel) -> Void) {
        self.host = host
        organizer = SessionsOrganizer(host: host, services: app, sessionsServices: app, drawerSurface: surface, drawerOpen: open)
    }

    func menu(for chat: SessionSummary, anchor: UIView, projectKey: String? = nil) -> UIMenu {
        guard let store, !chat.isMainChat else { return UIMenu(children: []) }
        organizer.drawerProjectKey = projectKey
        var row = chat
        if let projectKey {
            row.projectPinned = store.projectPinKeys[projectKey]?.contains(SessionListPipeline.key(chat)) == true
        }
        return organizer.uiMenu(for: row, anchor: anchor)
    }

    /// AppModel marks listed chats when opening them. A hit beyond those pages has a row only here.
    func markOpened(_ chat: SessionSummary) {
        guard let store, let raw = search?.raw(chat), store.listedRow(id: chat.id, profile: chat.profile) == nil else { return }
        store.markOpened(chat, resolved: raw)
    }

    /// Nil means all bots on this gateway. A retry only addresses the failed session writes.
    func markAllRead(profile: String?) {
        guard let app = organizer.services as? AppModel, store != nil else { return }
        let profile = profile.map { $0.isEmpty ? "default" : $0 }
        if let profile {
            if let bot = app.botStore?.bot(named: profile), bot.unread { app.markRead(bot) }
        } else {
            app.markAllBotChatsRead()
        }
        markSessionsRead(profile: profile, only: nil)
    }

    private func markSessionsRead(profile: String?, only failed: [SessionWriteFailure]?) {
        guard let store else { return }
        Task { [weak self] in
            let failures = await store.markAllRead(profile: profile, only: failed)
            guard !failures.isEmpty, let self, self.store === store else { return }
            FailureAlert.present(title: "Couldn’t Mark All as Read", reason: SessionWriteFailure.alertReason(failures),
                                 from: self.host) { [weak self] in
                self?.markSessionsRead(profile: profile, only: failures)
            }
        }
    }

    func createProject(profile: String?) {
        guard let store, !store.readOnlyGateway else { return }
        organizer.newProjectFromFilter(profile: profile.map { $0.isEmpty ? "default" : $0 })
    }

    /// An explicit bot stays in its existing folder. Starting with a different bot
    /// is a deliberate choice from New Chat With… or the project's Default Bot.
    func compose(profile: String?, projectKey: String?) {
        guard let store, !store.readOnlyGateway else { return }
        let profile = profile.map { $0.isEmpty ? "default" : $0 }
        guard let key = projectKey, key != SessionProjects.homeKey else {
            organizer.compose(profile: profile)
            return
        }
        organizer.newChat(inProject: key, profile: profile)
    }

    func projectMenu(_ entry: SessionProjectEntry, preferredProfile: String? = nil) -> UIMenu {
        guard let store, entry.key != SessionProjects.homeKey else { return UIMenu(children: []) }
        let key = entry.key
        let archived = store.archivedProjects.contains(key)
        let favorite = store.favoriteProjects.contains(key)
        let online = store.client.connectionState == .ready && !store.client.isShutDown
        let choices = organizer.projectBotChoices(key: key)
        let usual = organizer.projectDefaultBot(key: key)
        let canStart = ProjectSheets.canStartChat(store: store, key: key, hasBots: !choices.isEmpty)
        var items: [UIMenuElement] = []
        if !archived {
            items.append(UIAction(title: "New Chat With…", image: UIImage(systemName: "square.and.pencil"),
                                  attributes: canStart ? [] : .disabled) { [weak self] _ in
                guard let self, self.store != nil else { return }
                self.organizer.newChat(inProject: key, asks: true)
            })
            if let profile = ProjectSheets.filesProfile(store: store, key: key, preferred: preferredProfile ?? usual,
                                                        choices: choices.map(\.id)) {
                items.append(UIAction(title: "Files", image: UIImage(systemName: "folder"),
                                      attributes: online ? [] : .disabled) { [weak self] _ in
                    guard let self, let store = self.store,
                          let sheet = ProjectSheets.files(store: store, key: key, profile: profile) else { return }
                    self.host?.present(sheet, animated: true)
                })
            }
            items.append(UIAction(title: favorite ? "Remove from Favorites" : "Add to Favorites",
                                  image: UIImage(systemName: favorite ? "star.slash" : "star")) { [weak self] _ in
                Haptics.play(.selection)
                self?.store?.setFavoriteProject(key, !favorite)
            })
            let bots = choices + [(id: ProjectDefaultBot.ask, name: "Ask Every Time")]
            let actions = bots.map { bot in
                UIAction(title: bot.name, state: (usual ?? ProjectDefaultBot.ask) == bot.id ? .on : .off) { [weak self] _ in
                    Haptics.play(.selection)
                    self?.store?.setProjectBotChoice(key, bot.id)
                }
            }
            items.append(UIMenu(title: "Default Bot", image: UIImage(systemName: "person.crop.circle.badge.checkmark"),
                                options: .singleSelection, children: actions))
        }
        items.append(UIAction(title: "Project Settings…", image: UIImage(systemName: "gearshape")) { [weak self] _ in
            guard let self, let store = self.store else { return }
            let bot = self.organizer.projectDefaultBot(key: key) ?? store.projectHolders(key: key).first?.profile ?? "default"
            let botName = choices.first { $0.id == bot }?.name ?? SessionsViewController.readableProfileName(bot)
            let sheet = ProjectSheets.settings(store: store, key: key, name: entry.label, usual: bot, botName: botName)
            self.host?.present(sheet, animated: true)
        })
        var edits: [UIMenuElement] = []
        if online, !store.readOnlyGateway {
            edits.append(UIAction(title: "Rename Project…", image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.organizer.renameProject(key: key, title: entry.label)
            })
        }
        edits.append(UIAction(title: archived ? "Restore Project" : "Archive Project",
                              image: UIImage(systemName: archived ? "tray.and.arrow.up" : "archivebox")) { [weak self] _ in
            Haptics.play(.selection)
            self?.store?.setArchivedProject(key, !archived)
        })
        if online, !store.readOnlyGateway, store.canDeleteProject(key: key) {
            edits.append(UIAction(title: "Remove Saved Project…", image: UIImage(systemName: "folder.badge.minus"),
                                  attributes: .destructive) { [weak self] _ in
                self?.organizer.deleteProject(key: key, title: entry.label, showFolder: true)
            })
        }
        items.append(UIMenu(options: .displayInline, children: edits))
        return UIMenu(title: entry.displayName, children: items)
    }
}
#endif
