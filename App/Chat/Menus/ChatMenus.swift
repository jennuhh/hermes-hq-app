import UIKit
import SwiftUI

/// The chat screen's menus (spec 1x): the ⋯ menu (Share and Info tiles, Model ▸, Rename…, fixed slots for later
/// streams), the Model switcher's alerts and notices, the Models and Commands sheets, the slash dispatcher's hooks, and
/// the message hold menus. Installed by the app model on each chat screen (`install(on:account:info:)`).
final class ChatMenus: NSObject, ModelSwitchUI {
    /// The ⋯ rows in their fixed order (spec 1x §4.1). Later streams fill their slot through `slotItems` without moving
    /// the others.
    enum Slot: Int, CaseIterable {
        case tiles = 0, model = 10, openClaw = 12, tools = 15, pin = 20, unread = 30, rename = 40, phone = 45, readAloud = 50, more = 60, danger = 70, browser = 80, screen = 90
    }

    private(set) weak var screen: ChatViewController?
    let session: any ChatSessionModel
    var live: LiveChatSession? { session as? LiveChatSession }
    /// For logs: the same scope `ChatViewController` tags itself with.
    var logScope: String { (session as? ChatSessionDetails)?.layoutScope ?? "\(session.profile)|\(session.title)" }
    /// The app's side of the ⋯'s list actions (pin and unread state, opening a branch, leaving after Archive/Delete).
    weak var host: (any ChatMenuHosting)?
    /// [tasks] The chat is a task's own, on its page (TaskPage): the ⋯ leaves out what would cut it from the task.
    var isTaskChat = false {
        didSet {
            if isTaskChat != oldValue { screen?.refreshModelChrome() }
        }
    }
    /// One Branch, Export or Delete at a time (a second tap meanwhile does nothing).
    var actionInFlight = false
    let prefs: ModelPrefs?
    let context: ModelMenuContext?
    private(set) var switcher: ModelSwitcher?
    let info: () -> Void
    /// Rows other streams add at their slot (pin, unread, read aloud, more, archive/delete, Watch Browser).
    var slotItems: [Slot: () -> [UIMenuElement]] = [:]
    var preparingShare = false

    private init(screen: ChatViewController, account: GatewayAccount?, info: @escaping () -> Void) {
        self.screen = screen
        self.session = screen.session
        self.info = info
        if let live = screen.session as? LiveChatSession {
            let prefs = ModelPrefs(accountId: (account ?? live.account).id)
            self.prefs = prefs
            self.context = ModelMenuContext(chat: live, prefs: prefs)
        } else {
            prefs = nil
            context = nil
        }
        super.init()
        if let context { switcher = ModelSwitcher(context: context, ui: self) }
    }

    /// Puts the menus on a chat screen: the ⋯ menu, ☰ (1:1 chats on iPhone), the dispatcher's hooks, hold menus.
    @discardableResult
    static func install(on screen: ChatViewController, account: GatewayAccount?, info: @escaping () -> Void) -> ChatMenus {
        let menus = ChatMenus(screen: screen, account: account, info: info)
        screen.menus = menus
        screen.moreMenu = menus.makeMoreMenu()
        if let live = menus.live {
            if !live.client.account.isOpenClaw {
                // [phone-calls] Phone Call sits in the ⋯ (owner 2026-11-21: not its own bar button), only with a connected
                // samplehost key for this account; checked each time the menu opens.
                menus.slotItems[.phone] = { [weak screen, weak live] in
                    guard let screen, let live, PhoneCallController.shared(for: live.client.account.id).ready,
                          let id = PhoneCallChat.key(live) else { return [] }
                    let call = UIAction(title: "Phone Call", image: UIImage(systemName: "phone")) { [weak screen, weak live] _ in
                        guard let screen, let live else { return }
                        PhoneCallChat.present(account: live.client.account.id, session: id, profile: live.profile, from: screen)
                    }
                    call.accessibilityIdentifier = "chat.phone-calls"
                    return [call]
                }
                PhoneChatChip.install(on: screen, live: live)   // [phone-calls] a call on shows on the chat's shelf
            }
            menus.installApprovalsShield()         // [openclaw-look] the Mac box's shield on an OpenClaw gateway
            screen.composer.showsCommands = true   // [m9/ipad] D12: iPad has the same one composer, so ☰ shows there too
            screen.composer.onCommands = { [weak screen] in screen?.presentCommandsSheet() }
            // [composer-expand] The two-row bar's model chip; [model-panel] a tap opens the model panel.
            if let context = menus.context, menus.switcher != nil {
                // The model's name (a "provider/model" id shows its model part); its effort is only spoken.
                screen.composer.modelChipTitle = { [weak context] in
                    #if DEBUG
                    if let name = UserDefaults.standard.string(forKey: "HQDebugModelChipName") {   // screenshots of long names
                        let effort = UserDefaults.standard.string(forKey: "HQDebugModelChipEffort") ?? "xhigh"
                        return ModelChip.Title(name: name, effort: ModelNames.effortLabel(effort),
                                               bareName: UserDefaults.standard.string(forKey: "HQDebugModelChipBare"))
                    }
                    #endif
                    guard let input = context?.input() else { return nil }
                    let name = input.current.name.split(separator: "/").last.map(String.init) ?? ""
                    let thinks = !input.offline && !input.reasoningLevels.isEmpty
                    let bare = ModelNames.modelDisplayParts(input.current.id.isEmpty ? name : input.current.id).name
                    return ModelChip.Title(name: name, effort: thinks ? ModelNames.effortLabel(input.reasoningCurrent) : nil,
                                           bareName: bare == name ? nil : bare)
                }
                screen.composer.modelChip.onTap = { [weak menus] in menus?.presentModelPanel() }
                if !DeviceWord.isMac {
                    screen.composer.onThinkingPull = { [weak menus] pan in menus?.handleThinkingPull(pan) }
                    screen.composer.onQuickThinkingAction = { [weak menus] in menus?.presentQuickThinking(pinned: true) }
                }
            }
            live.menus.transcriptUserLine = ChatTranscriptText.userLine
            live.slashHooks = ChatSlashHooks(
                branch: { [weak menus] title in menus?.branch(fromMessage: nil, title: title) },
                openSessions: { UIApplication.shared.sendAction(KeyCommands.searchSessions, to: nil, from: nil, for: nil) },
                prefill: { [weak screen] text in
                    guard let screen else { return }
                    screen.composer.text = text
                    screen.focusComposer()
                },
                openModels: { [weak screen] query in screen?.presentModelSheet(query: query) },
                openCommands: { [weak screen] in screen?.presentCommandsSheet() },
                alert: { [weak menus] title, message in menus?.alert(title: title, message: message) },
                titleApplied: nil,
                newChat: { [weak screen, weak menus] draft in
                    guard let screen, let menus, let host = menus.host else { return false }
                    return host.openNewChat(like: menus.session, draft: draft, replacing: screen)
                },
                shareExport: { [weak screen] file in
                    guard let screen else { return false }
                    return TranscriptExportSheet.present(file, from: screen, sourceItem: screen.moreBarItem)
                })
        }
        return menus
    }

    // MARK: - ⋯ (spec 1x §4)

    /// One deferred, uncached element: every open reads the current state (offline, model, favourites, title) with no
    /// network wait (spec 1x §4.2).
    func makeMoreMenu() -> UIMenu {
        UIMenu(identifier: Self.moreMenuIdentifier, children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.moreMenuElements() ?? [])
        }])
    }

    /// [talk] Names the ⋯ menu, so an open one can be redrawn in place (`ChatViewController.refreshVisibleMoreMenu`).
    static let moreMenuIdentifier = UIMenu.Identifier("hq.chat.more")

    var offline: Bool { session.connection != .ready }

    /// The chat's ⋯: a fresh chat with its bot sits immediately below the top actions, before Model.
    /// Both the compact mobile menu and Catalyst's grouped menu use the same New Chat action.
    func moreMenuElements() -> [UIMenuElement] {
        context?.warmUp()
        let state = menuState()
        let rows = ChatMenuModel.rows(state)
        let actions = session as? ChatSessionMoreActions
        var bySlot: [Slot: [UIMenuElement]] = [:]
        for slot in Slot.allCases {
            var out: [UIMenuElement] = []
            switch slot {
            case .tiles: out.append(tiles(state))
            case .model:
                if let row = newChatRow() { out.append(row) }
                #if targetEnvironment(macCatalyst)
                if let screen, let strip = screen.topAccessory as? SessionStripController, strip.besideOwnProject {
                    let chats = UIAction(title: "Chats with \(screen.botName)", image: UIImage(systemName: "bubble.left.and.bubble.right")) { [weak strip] _ in
                        strip?.showAll()
                    }
                    chats.accessibilityIdentifier = "chat.more.bot-chats"
                    out.append(chats)
                }
                #endif
                if let row = modelRow() { out.append(row) }
            case .tools: out += toolRows()
            case .openClaw: out += openClawRows()
            case .pin: if actions != nil, let row = rows.first(where: { $0.id == .pin }) { out.append(menuAction(row)) }
            case .unread: if actions != nil, let row = rows.first(where: { $0.id == .unread }) { out.append(menuAction(row)) }
            case .rename: if session is ChatSessionActions, let row = rows.first(where: { $0.id == .rename }) { out.append(menuAction(row)) }
            case .more:
                if actions != nil {
                    let moreItems = ChatMenuModel.more(state).map(menuAction)
                    if !moreItems.isEmpty {
                        out.append(UIMenu(title: "More", image: UIImage(systemName: "ellipsis.circle"), children: moreItems))
                    }
                }
                // [activity] DEBUG items other streams add here (Tool Calls) stay in the ⋯ itself, after More.
                out += slotItems[.more]?() ?? []
            case .danger:
                if actions != nil {
                    let danger = ChatMenuModel.danger(state).map(menuAction)
                    if !danger.isEmpty { out.append(UIMenu(title: "", options: .displayInline, children: danger)) }
                }
            default: out += slotItems[slot]?() ?? []
            }
            bySlot[slot] = out
        }
        #if targetEnvironment(macCatalyst)
        return Self.macSections(bySlot)
        #else
        return compactElements(state, bySlot)
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    /// [menu-tidy] Owner 2026-11-15: the iPhone's ⋯ had grown a row per feature (3 tiles and 12 rows) until Archive sat
    /// below the fold. Now it is ordered by use and fits without scrolling: Find · Pin · Archive tiles (`ChatMenuModel
    /// .compact`); Model, Prompts, Usage & Limits, Model Prices, Read Replies Aloud, Watch Browser and Rename…; then
    /// More ▸ with Mark as Unread, Share and Info, the workspace (Files, Changes, Branch, Export), and Delete Chat last
    /// in red, short enough that it never scrolls. Info is also the title's tap. The Mac keeps its own sections (`macSections`).
    private func compactElements(_ state: ChatMenuState, _ bySlot: [Slot: [UIMenuElement]]) -> [UIMenuElement] {
        let menu = ChatMenuModel.compact(state, listActions: session is ChatSessionMoreActions)
        var out: [UIMenuElement] = [
            UIMenu(title: "", options: .displayInline, preferredElementSize: .medium, children: menu.tiles.map(menuAction)),
        ]
        out += bySlot[.model] ?? []
        out += bySlot[.openClaw] ?? []   // [openclaw-from] Side Chat, and the chat a side chat came from
        // Owner 2026-11-15, round 2: "so that More doesn't have to scroll": Prompts, Usage & Limits and Model Prices
        // sit under Model (their subtitles read the model), which leaves More ▸ short enough to show whole.
        out += bySlot[.tools] ?? []
        out += bySlot[.readAloud] ?? []
        out += bySlot[.browser] ?? []
        out += bySlot[.screen] ?? []
        out += bySlot[.phone] ?? []   // [phone-calls] Phone Call, with a connected samplehost key
        // Always offer the bot's full chat list in a bot chat, regardless of whether the top strip is turned on.
        if let botChats = botChatsEntry() {
            let chats = UIAction(title: botChats.item.title,
                                 image: UIImage(systemName: "bubble.left.and.bubble.right")) { _ in
                botChats.open()
            }
            if let detail = botChats.item.subtitle, !detail.isEmpty { chats.accessibilityHint = detail }
            chats.accessibilityIdentifier = "chat.more.bot-chats"
            out.append(chats)
        }
        if session is ChatSessionActions, let rename = menu.rename { out.append(menuAction(rename)) }
        var more: [UIMenuElement] = []
        let sections: [[UIMenuElement]] = [menu.chat.map(menuAction), menu.workspace.map(menuAction),
                                           menu.delete.map { [menuAction($0)] } ?? []]
        for section in sections where !section.isEmpty {
            more.append(UIMenu(title: "", options: .displayInline, children: section))
        }
        if !more.isEmpty { out.append(UIMenu(title: "More", image: UIImage(systemName: "ellipsis.circle"), children: more)) }
        // [activity] DEBUG items other streams add here (Tool Calls) stay in the ⋯ itself, after More.
        out += slotItems[.more]?() ?? []
        return out
    }
    #endif

    #if targetEnvironment(macCatalyst)
    /// [mac-audit] Owner 2026-11-02 (Mac audit #16): on the Mac the ⋯ is a real menu of up to 19 rows, and as one flat
    /// list in the web's order it read as a wall. It is grouped the way a Mac menu is, by separators (no section
    /// headings: the owner hates clutter): Share · Find · Info; the chat itself (Model, Pin, Unread, Rename…); what it
    /// does as you watch (Read Replies Aloud, Watch Browser); its tools (Prompts, Usage & Limits, Model Prices, More ▸);
    /// and Archive and Delete Chat last, Delete in red. Every row is still there. The iPhone keeps the web's order.
    static func macSections(_ bySlot: [Slot: [UIMenuElement]]) -> [UIMenuElement] {
        func section(_ slots: [Slot]) -> UIMenuElement? {
            let children = slots.flatMap { bySlot[$0] ?? [] }.flatMap { element -> [UIMenuElement] in
                // An untitled inline group inside a section would only add a second separator: its rows join it.
                if let menu = element as? UIMenu, menu.options.contains(.displayInline), menu.title.isEmpty { return menu.children }
                return [element]
            }
            return children.isEmpty ? nil : UIMenu(title: "", options: .displayInline, children: children)
        }
        let groups = [section([.model, .openClaw, .pin, .unread, .rename]), section([.readAloud, .browser, .screen, .phone]), section([.tools, .more]),
                      section([.danger])]
        return (bySlot[.tiles] ?? []) + groups.compactMap { $0 }
    }
    #endif

    /// [openclaw-from] OpenClaw chats: Side Chat (/btw) asks about this chat without interrupting it, and a side chat
    /// opens the chat it came from. Nothing on Hermes accounts.
    private func openClawRows() -> [UIMenuElement] {
        guard let live, live.client.account.isOpenClaw, !isTaskChat, !(session is ChatRoomSurface) else { return [] }
        var out: [UIMenuElement] = []
        let key = live.readSessionId ?? live.storedSessionId ?? live.runtimeSessionId ?? ""
        let available: UIMenuElement.Attributes = key.isEmpty ? .disabled : []
        let side = UIAction(title: "Side Chat", image: UIImage(systemName: "bubble.left.and.text.bubble.right"),
                            attributes: available) { [weak live, weak screen] _ in
            guard let live else { return }
            var info = ["sessionKey": key, "title": live.title]
            #if targetEnvironment(macCatalyst)
            info["quote"] = ChatTextSelector.selectedText(in: screen?.viewIfLoaded)
            #endif
            NotificationCenter.default.post(name: .hqOpenClawOpenSideChat, object: live.client, userInfo: info)
        }
        side.accessibilityHint = "Ask without interrupting (/btw)"
        side.accessibilityIdentifier = "chat.more.sideChat"
        out.append(side)
        let tools = UIAction(title: "Session Tools", image: UIImage(systemName: "wrench.and.screwdriver"),
                             attributes: available) { [weak live, weak screen] _ in
            guard let live, let screen else { return }
            screen.stowKeys()
            let page = OpenClawSessionWorkspaceScreen.make(client: live.client, account: live.account, sessionKey: key, title: live.title)
            screen.present(ChatSheet.wrap(page, title: "Session Tools", detents: [.large()]), animated: true)
        }
        tools.accessibilityIdentifier = "chat.more.sessionTools"
        out.append(tools)
        if live.openClawParentId != nil, let screen, let app = host as? AppModel {
            let title = live.openClawParentTitle ?? "Main chat"
            let back = UIAction(title: "Open \(title)", image: UIImage(systemName: "arrow.turn.up.left")) { [weak live, weak screen, weak app] _ in
                guard let live, let screen, let app else { return }
                app.openOpenClawParent(of: live, replacing: screen)
            }
            back.accessibilityIdentifier = "chat.more.openParent"
            out.append(back)
        }
        return out
    }

    /// Reuses /new's navigation and focus path; opening a menu never creates a session.
    private func newChatRow() -> UIAction? {
        guard !isTaskChat, !(session is ChatRoomSurface), let enabled = host?.newChatEnabled(for: session) else { return nil }
        let row = UIAction(title: "New Chat", image: UIImage(systemName: "square.and.pencil"),
                           attributes: enabled ? [] : .disabled) { [weak self] _ in
            self?.startNewChat()
        }
        row.accessibilityIdentifier = "chat.more.newChat"
        return row
    }

    func startNewChat() {
        guard !isTaskChat, !(session is ChatRoomSurface), let screen, let host,
              host.newChatEnabled(for: session) == true else { return }
        _ = host.openNewChat(like: session, draft: "", replacing: screen)
    }

    private func tiles(_ state: ChatMenuState) -> UIMenu {
        var tiles = ChatMenuModel.tiles(state)
        // Find needs the screen's transcript; the demo's fake session has no other actions to offer either.
        if session as? ChatSessionMoreActions == nil { tiles.removeAll { $0.id == .find } }
        return UIMenu(title: "", options: .displayInline, preferredElementSize: .medium, children: tiles.map(menuAction))
    }

    /// One ⋯ row as a UIAction ("chat.more.<id>").
    func menuAction(_ row: ChatMenuRow) -> UIAction {
        var attributes: UIMenuElement.Attributes = row.disabled ? .disabled : []
        if row.destructive { attributes.insert(.destructive) }
        // [Mac AAA 2026-11-16] A Mac menu row that asks for more before it acts ends in "…", as Share… does: Find opens
        // the find bar for the words to look for.
        let title = DeviceWord.isMac && row.id == .find && !row.title.hasSuffix("…") ? row.title + "…" : row.title
        let action = UIAction(title: title, subtitle: row.subtitle, image: UIImage(systemName: row.symbol), attributes: attributes) { [weak self] _ in
            if row.id == .delete { Haptics.play(.warning) } else { Haptics.play(.selection) }
            self?.perform(row.id)
        }
        action.accessibilityIdentifier = "chat.more.\(row.id.rawValue)"
        return action
    }

    func perform(_ id: ChatMenuItemID) {
        AppLog.trace("chatui", "menu action chosen \(AppLog.tag(logScope)): \(id.rawValue)")
        switch id {
        case .share: shareTranscript()
        case .find: screen?.showFind()
        case .info:
            #if targetEnvironment(macCatalyst)
            if let screen, let inspector = MacInspector.beside(screen), screen.makeInfoContent != nil { inspector.show(.info); return }   // [mac-layout]
            #endif
            info()
        case .rename: promptRename()
        default: performListAction(id)
        }
    }

    // MARK: Model (spec 1x §4.6)

    /// One row, the model and its thinking under "Model", that opens the panel the bubble opens.
    /// [compact-composer] In Compact mode Model lives inside + instead, so ⋯ omits the duplicate row.
    private func modelRow() -> UIAction? {
        guard !ComposerStyle.isCompact, let context, switcher != nil else { return nil }
        let node = ModelMenuModel.build(context.input())
        let row = UIAction(title: node.title, image: UIImage(systemName: "cpu")) { [weak self] _ in
            Haptics.play(.selection)
            // After the ⋯ has gone, so the bar grows into its two rows with nothing over it.
            DispatchQueue.main.async { self?.presentModelPanel() }
        }
        if !node.subtitle.isEmpty { row.accessibilityHint = node.subtitle }
        row.accessibilityIdentifier = "chat.more.model"
        return row
    }

    /// [compact-composer] Summary shown on the Model card inside the Compact + sheet (and in the Mac + menu).
    func composerModelCard() -> ComposerModelCard? {
        context?.warmUp()
        guard let screen, switcher != nil, let state = modelPanelState() else { return nil }
        let current = context?.input().current
        let providerSlug = current?.provider ?? live?.modelState.provider ?? ""
        let modelId = current?.id ?? live?.modelState.model ?? ""
        let thinking: String? = (!state.efforts.isEmpty && !state.effort.isEmpty && state.effort != "none")
            ? ModelNames.effortLabel(state.effort) : nil
        let usedFact = state.facts.first { $0.title == ModelPanelState.Fact.usedTitle }
        let contextSummary: String? = usedFact.map { "\($0.value) context" }
            ?? state.facts.first { $0.title == ModelPanelState.Fact.contextTitle }.map { "\($0.value) context" }
        let weeklySummary = state.facts.first { $0.title == "Plan" }?.value
        return ComposerModelCard(name: state.name, provider: state.provider,
                                 providerSlug: providerSlug, modelId: modelId,
                                 thinkingLabel: thinking,
                                 fastOn: state.fastSupported && state.fastOn, yoloOn: state.yolo,
                                 contextSummary: contextSummary, weeklySummary: weeklySummary,
                                 headRaw: screen.session.head, profile: screen.session.profile, offline: state.offline,
                                 favorites: ComposerModelCard.makeFavorites(from: state.favorites),
                                 efforts: state.efforts, effort: state.effort)
    }

    /// [compact-composer] Summary and opener for "Chats with <Bot>" in a bot's own chat on iPhone/iPad (available even
    /// when the optional top session strip is off).
    private func botChatsEntry() -> (item: ComposerPlusMenu.BotChatsItem, open: () -> Void)? {
        #if targetEnvironment(macCatalyst)
        return nil
        #else
        guard !isTaskChat, let live, live.isBotChat,
              !(session is ChatRoomSurface), let screen, let app = host as? AppModel else { return nil }
        let profile = session.profile.isEmpty ? "default" : session.profile
        let name = app.botStore?.bot(named: profile)?.name ?? session.title
        let chats = SessionStrip.phoneChats(app: app, model: session)
        let item = ComposerPlusMenu.BotChatsItem.summary(botName: name, chats: chats)
        return (item, { [weak screen, weak app] in
            guard let screen, let app else { return }
            Haptics.play(.selection)
            DispatchQueue.main.async { PhoneBotChats.present(from: screen, app: app) }
        })
        #endif
    }

    /// [compact-composer] Native glass menu attached to the iOS/iPad full-capsule chat header pill: 1-tap Favorite
    /// Models (with provider logos) + All Models… (direct 2-tap catalog search), Chats with <Bot> (in bot chats),
    /// Thinking & Controls…, and Bot/Chat Info.
    func makeTitleMenu(infoTitle: String, onInfo: @escaping () -> Void) -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { completion([]); return }
            let traits = self.screen?.traitCollection ?? .current
            let botChats = self.botChatsEntry()
            let items = ComposerPlusMenu.titleMenuItems(
                card: self.composerModelCard(),
                infoTitle: infoTitle,
                botChats: botChats?.item,
                traits: traits,
                pick: { [weak self] model in self?.pickFavoriteModel(model) },
                openAllModels: { [weak self] in
                    Haptics.play(.selection)
                    DispatchQueue.main.async { self?.presentModelSheet(query: nil) }
                },
                openBotChats: botChats?.open,
                openModel: { [weak self] in
                    Haptics.play(.selection)
                    DispatchQueue.main.async { self?.presentModelPanel() }
                },
                openInfo: onInfo
            )
            completion(items)
        }])
    }

    /// [compact-composer] Ensures the chat's model catalog is fresh when + opens so favorited models hydrate live.
    func warmUpModels(onReady: @escaping @MainActor () -> Void) {
        guard let context else { return }
        context.warmUp()
        guard !context.offline, context.cache.fresh(context.key) == nil else { return }
        Task { @MainActor in
            _ = try? await context.load()
            onReady()
        }
    }

    /// [compact-composer] One-click model switch from the + sheet's favorite pills or Mac + menu.
    func pickFavoriteModel(_ model: ModelChoice) {
        guard let switcher, let screen else { return }
        Task { @MainActor [weak screen] in
            _ = await switcher.switchModel(model)
            screen?.composer.refreshModelChip()
            screen?.refreshModelChrome()
        }
    }

    /// [compact-composer] Sets this chat's thinking effort directly from the + sheet's Thinking slider.
    func setEffort(_ level: String) async {
        guard let switcher, let screen else { return }
        await quickThinkingSaves?.saves.task?.value
        let saved = await switcher.setReasoning(level)
        #if DEBUG
        if saved { Self.debugSampleEffort = level }
        #endif
        screen.composer.refreshModelChip()
        screen.refreshModelChrome()
    }

    /// [compact-composer] Pushes the full Model controls sheet inside the + sheet's navigation container on iPhone.
    func pushModelSheet(in navigation: ComposerContextNavigation) {
        quickThinking?.close()
        guard modelPanel == nil, let screen, let switcher, context != nil else { return }
        if let context, !context.offline, context.cache.fresh(context.key) == nil {
            Task { _ = try? await context.load() }
        }
        let actions = modelPanelActions(screen: screen, switcher: switcher, closed: { [weak self] _ in
            self?.modelPanel = nil
        })
        guard let built = ModelPanelView.makeEmbeddedSheet(from: screen.composer.modelChip,
                                                           face: (screen.session.head, screen.session.profile),
                                                           actions: actions,
                                                           onBack: { [weak navigation] in
                                                               navigation?.popViewController(animated: true)
                                                           }) else { return }
        modelPanel = built.panel
        navigation.pushViewController(built.sheet, animated: true)
        AppLog.trace("chatui", "model panel pushed inside + sheet \(AppLog.tag(logScope))")
        Task { _ = await ModelsDevCache.shared.load() }
    }

    // MARK: Model panel (owner 2026-10-31)

    private weak var modelPanel: ModelPanelView?
    private weak var quickThinking: QuickThinkingOverlay?
    private var quickThinkingSaves: (key: String, saves: QuickThinkingSaves)?

    /// What the panel shows now: the ⋯ › Model input with this chat's context window, the price and what is left.
    private func modelPanelState() -> ModelPanelState? {
        #if DEBUG
        let sample = UserDefaults.standard.string(forKey: "HQDebugModelPanelCase").flatMap(ModelPanelModel.debugCase)
            ?? (UserDefaults.standard.bool(forKey: "HQDebugModelPanelSample") ? ModelPanelModel.debugSample : nil)
        if var sample {
            // The approvals the stand-in gateway reports once one is picked, so a pick shows.
            if let state = live?.modelState, !state.approvalMode.isEmpty {
                sample.approvalMode = state.approvalMode
                sample.yolo = state.yolo
            }
            // [Mac model selector] A level set in this run shows (the sample otherwise puts the knob back on High).
            if let effort = Self.debugSampleEffort, sample.efforts.contains(effort) { sample.effort = effort }
            return sample
        }
        #endif
        guard let context else { return nil }
        let input = context.input()
        let current = input.current
        let options = context.options
        let listed = ModelsDevCache.shared.stored()
        let isOpenClaw = live?.client.account.isOpenClaw == true
        var built = ModelPanelModel.build(input, contextMax: live?.menus.usage?.contextMax, contextUsed: live?.menus.usage?.contextUsed,
                                          listedContext: listed?.contextWindow(provider: current.provider, model: current.id),
                                          compressions: live?.menus.usage?.compressions,
                                          price: isOpenClaw ? nil : ModelPricesModel.menuSubtitle(options, model: current.id, provider: current.provider, fallback: listed),
                                          limit: isOpenClaw ? nil : UsageLimitsModel.menuSubtitle(options, provider: current.provider))
        if isOpenClaw {
            built.fastSupported = false
            built.fastOn = false
            built.approvalMode = ""
            built.yolo = false
            built.showsSettings = false
        }
        return built
    }

    /// Opens the panel out of the composer's model bubble (the bubble, or ⋯ › Model). It takes the keyboard's place: the
    /// keys go down, the bar keeps its two rows (growing into them first when it was one), and the caret comes back when
    /// the panel closes (if it was in the field). The Desktop Look's bar has no bubble: the card rises in place.
    func presentModelPanel() {
        #if targetEnvironment(macCatalyst)
        // Owner 2026-11-17: on the Mac this card "is not a good UX for Mac at all"; he chose design B, the Models list
        // as the one selector with the card's settings at its foot (`presentMacModelPicker`). This reverses his
        // 2026-11-08 ask for the card centred on the Mac. The card below stays the iPhone's and iPad's.
        if DeviceWord.isMac { presentMacModelPicker(query: nil); return }
        #endif
        if let quickThinking {
            quickThinking.close { [weak self] in self?.presentModelPanel() }
            return
        }
        guard modelPanel == nil, let screen, let switcher, context != nil else { return }
        // [ghost-stars] The catalog is read as the panel opens (when the one in memory isn't fresh), so Switch Model's
        // Favorites are the bot's own by the time the menu is opened, not the last read's.
        if let context, !context.offline, context.cache.fresh(context.key) == nil {
            Task { _ = try? await context.load() }
        }
        let composer = screen.composer
        let hadFocus = composer.textView.isFirstResponder
        composer.holdsRows = true
        screen.view.endEditing(true)
        let host: UIView = screen.view
        // A one-row bar has just been told to grow: settle it now, so the floor and the bubble are where they'll be.
        host.layoutIfNeeded()
        // Where the card's bottom rests: above the bar once the keys are down (the bar's bottom 29 pt above the
        // screen's, or 8 pt above the home indicator's area, whichever is higher).
        let keysDownBottom = min(host.bounds.maxY - ChatMetrics.composerBottomDown,
                                 host.bounds.maxY - host.safeAreaInsets.bottom - ChatMetrics.composerBottomUp)
        // A "Replying to …" or "Editing Message" banner rides on top of the field: the card rests above it, not on it.
        // [Mac full pass 2026-11-14] So does the attachment tray (a link or file waiting to go): the card sat behind it,
        // its foot (Approval Mode, YOLO) cut off by the tray's band.
        let tray = composer.topAccessoryHeight > 0 ? composer.topAccessory?.frame.minY : nil
        let restsOn = min(composer.fieldFrame.minY, composer.editBanner?.frame.minY ?? .infinity, tray ?? .infinity)
        let floor = keysDownBottom - composer.bounds.height + restsOn - 12
        let actions = modelPanelActions(screen: screen, switcher: switcher, closed: { [weak screen] handingOff in
            guard let screen else { return }
            screen.composer.holdsRows = false
            // [keys-return] Back to the keys it opened over; All Models brings them back when it closes instead.
            guard hadFocus else { return }
            if handingOff { screen.oweKeys() } else { screen.focusComposer() }
        })
        AppLog.trace("chatui", "model panel opened \(AppLog.tag(logScope))")
        // [model-sheet] Owner 2026-11-18: on the iPhone the card is a sheet from the bottom, as the +'s Add context is.
        // The iPad keeps the card over the message box.
        if screen.traitCollection.userInterfaceIdiom == .phone {
            modelPanel = ModelPanelView.presentSheet(over: screen, from: composer.modelChip,
                                                     face: (screen.session.head, screen.session.profile), actions: actions)
            if modelPanel == nil { composer.holdsRows = false }
        } else {
            modelPanel = ModelPanelView.present(in: host, under: composer, from: composer.modelChip, floor: floor,
                                                face: (screen.session.head, screen.session.profile), actions: actions)
            if let modelPanel { screen.tuckJumpButton(under: modelPanel) } else { composer.holdsRows = false }
        }
        // A context window models.dev lists shows on the next open once its copy is fetched (a day old at most).
        Task { _ = await ModelsDevCache.shared.load() }
    }

    /// What the model card and the Mac's selector read and do: the switcher's switch, thinking, Fast, approvals and
    /// YOLO, the catalog, the stars, and the pages its facts and its bot open. Built once, for whichever shows it.
    private func modelPanelActions(screen: ChatViewController, switcher: ModelSwitcher,
                                   closed: @escaping (_ handingOff: Bool) -> Void) -> ModelPanelActions {
        ModelPanelActions(
            state: { [weak self] in self?.modelPanelState() },
            pick: { [weak screen] model in
                _ = await switcher.switchModel(model)
                screen?.composer.refreshModelChip()
                screen?.refreshModelChrome()
            },
            setEffort: { [weak self] level in
                await self?.setEffort(level)
            },
            setFast: { [weak screen] on in
                _ = await switcher.setFast(on)
                screen?.composer.refreshModelChip()
                screen?.refreshModelChrome()
            },
            setApprovalMode: { [weak self] mode in
                do { try await switcher.setApprovalMode(mode) } catch {
                    Haptics.play(.error)
                    self?.failure(title: "Couldn’t Change Approvals", reason: MenusError.text(error), retry: nil)
                }
            },
            setYolo: { [weak self, weak screen] on in
                do {
                    try await switcher.setYolo(on)
                    screen?.refreshModelChrome()
                } catch {
                    Haptics.play(.error)
                    self?.failure(title: on ? "Couldn’t Turn On YOLO" : "Couldn’t Turn Off YOLO", reason: MenusError.text(error), retry: nil)
                }
            },
            loadApprovals: { await switcher.loadApprovalMode() },
            openAll: { [weak self] in self?.presentModelSheet(query: nil) },
            toggleFavorite: { [weak context] in
                guard let context else { return }
                let current = context.current()
                guard !current.id.isEmpty else { return }
                let provider = context.canonicalProvider(current.provider)
                context.prefs.toggleFavorite(provider: provider, model: current.id)
            },
            allModels: { [weak context] in
                #if DEBUG
                let defaults = UserDefaults.standard
                if defaults.string(forKey: "HQDebugModelPanelCase") != nil || defaults.bool(forKey: "HQDebugModelPanelSample") {
                    let opus = ModelPanelModel.debugCatalog[0]
                    return ModelPanelModel.groups(ModelPanelModel.debugCatalog, current: opus)
                }
                #endif
                guard let context else { return nil }
                let catalog = (try? await context.load()) ?? context.models()
                return catalog.isEmpty ? nil : ModelPanelModel.groups(catalog, current: context.current())
            },
            reloadModels: { [weak context] in _ = try? await context?.load(refresh: true) },
            closed: closed,
            // The facts' Price and Plan open the ⋯'s pages; the face opens the bot's Bot Info.
            openUsage: { [weak self] in
                guard self?.live?.client.account.isOpenClaw != true else { return }
                self?.presentUsage()
            },
            openPrices: { [weak self] in
                guard self?.live?.client.account.isOpenClaw != true else { return }
                self?.presentPrices()
            },
            openContextWindow: live?.client.account.isOpenClaw == true ? nil : self.host?.contextWindow(for: screen.session, over: screen).map { open in
                { [weak screen] in
                    screen?.stowKeys()
                    open()
                }
            },
            bot: Self.debugBot(self.host?.botInfo(for: screen.session, over: screen)),
            execApprovals: execApprovals)
    }

    // MARK: Approvals on an OpenClaw gateway [openclaw-look]

    /// The chat's gateway's exec-approval policy (the shield in the Mac's message box, the Approvals row of the model
    /// selector and card); nil on a Hermes gateway.
    var execApprovals: ChatExecApprovals? { live.flatMap { ChatExecApprovals.shared(for: $0.client) } }

    private var execWatch: NSObjectProtocol?

    isolated deinit {
        if let execWatch { NotificationCenter.default.removeObserver(execWatch) }
    }

    /// The shield in the Mac's message box: it follows the gateway's policy and the chat's waiting approvals.
    private func installApprovalsShield() {
        guard DeviceWord.isMac, execWatch == nil, let store = execApprovals, let screen else { return }
        screen.composer.onApprovals = { [weak self] in self?.presentExecApprovals() }
        execWatch = NotificationCenter.default.addObserver(forName: ChatExecApprovals.didChange, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncApprovalsShield() }
        }
        syncApprovalsShield()
        Task { @MainActor in await store.load() }
    }

    /// The policy was read or saved, or the chat's open approvals changed: the shield's symbol, colour and words.
    func syncApprovalsShield() {
        guard DeviceWord.isMac, let screen, let store = execApprovals else { return }
        let waiting = screen.promptsUI?.prompts.approvals.contains { !$0.leaving } ?? false
        let shield = store.shield
        let words = waiting ? "An approval is waiting" : (store.error ?? store.summary)
        screen.composer.approvalsShield = .init(symbol: shield.symbol, warning: shield.warning, waiting: waiting, words: words)
    }

    /// The shield: the Mac's model selector opens with the Approvals row's choices out. (The iPhone has no shield; its
    /// model card carries the row.)
    func presentExecApprovals() {
        guard execApprovals != nil else { return }
        #if targetEnvironment(macCatalyst)
        presentMacModelPicker(query: nil)
        // Once the pop-over has come up: a menu asked of a button that is not in a window yet does not open. It is
        // asked again every 0.1 s for up to 1.5 s, so a slow first layout still opens it.
        openExecApprovalsWhenShown(tries: 15)
        #else
        presentModelPanel()
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private func openExecApprovalsWhenShown(tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, let models = self.macModels else { return }
            if !models.openExecApprovals(), tries > 1 { self.openExecApprovalsWhenShown(tries: tries - 1) }
        }
    }
    #endif

    /// [Mac model selector] Screenshots of a long bot name (`-HQDebugModelPanelBotName <name>`); otherwise as given.
    private static func debugBot(_ bot: (name: String, open: () -> Void)?) -> (name: String, open: () -> Void)? {
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "HQDebugModelPanelBotName"), let bot { return (name, bot.open) }
        #endif
        return bot
    }

    #if targetEnvironment(macCatalyst)
    /// [Mac model selector] The Mac's one model selector (owner 2026-11-17, design B): the Models pop-over hung off the
    /// model's name in the message box (else off the box's ☰, when the name has stepped aside), the caret in its
    /// search field, the card's settings and facts at its foot. The name, ⋯ › Model, Chat › Choose Model… (⌃⌘M),
    /// ☰ › Models and `/model <query>` all open it; a second open while it is up gives its field the caret back.
    func presentMacModelPicker(query: String?) {
        guard let context, let switcher, let screen else { return }
        if let shown = macPicker, shown.presentingViewController != nil, !shown.isBeingDismissed {
            if let query, !query.isEmpty { shown.setQuery(query); shown.onQuery?(query) }
            shown.field.becomeFirstResponder()
            return
        }
        // [ghost-stars] The catalog is read as it opens when the one in memory isn't fresh (as the card did).
        if !context.offline, context.cache.fresh(context.key) == nil { Task { _ = try? await context.load() } }
        screen.stowKeys()
        let chip = screen.composer.modelChip
        let onChip = chip.window != nil && !chip.isHidden && chip.alpha > 0.01
        // [Mac AAA 2026-11-17] With the name stepped aside (a narrow pane beside a task, the inspector open) the panel
        // hung off ☰ at the box's other end, over the column's middle: it hangs off the box's right end, where the name
        // stands, with no pointer (there is no name to point at).
        let circle = screen.composer.macTrailingAnchor
        var atEnd = circle.window != nil && !circle.isHidden
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HQDebugModelAnchorOld") { atEnd = false }   // the 1081 placing, for a before picture
        #endif
        let plus = ComposerStyle.isCompact ? screen.composer.plusAnchor : nil
        let anchor = onChip ? chip : (plus ?? (atEnd ? circle : Self.composerAnchor(screen)))
        let bot = host?.botInfo(for: screen.session, over: screen)
        let actions = modelPanelActions(screen: screen, switcher: switcher, closed: { _ in })
        let picker = MacModelsPanel(anchor: anchor, clearOf: screen.composer, context: context, query: query, bot: bot?.name,
                                    selector: .init(actions: actions, head: (screen.session.head, screen.session.profile), chip: onChip ? chip : nil),
                                    onPick: { _ in }, onCancel: { [weak screen] in screen?.focusComposer() })
        if let top = MenusSheet.top(screen), MacPickPanel.present(picker.panel, from: top) { macPicker = picker.panel; macModels = picker }
        AppLog.trace("chatui", "model selector opened \(AppLog.tag(logScope))")
        // A context window models.dev lists shows on the next open once its copy is fetched (a day old at most).
        Task { _ = await ModelsDevCache.shared.load() }
    }

    private weak var macPicker: MacPickPanel?
    /// [openclaw-look] The selector's own object, for the shield (it opens the foot's Approvals choices).
    private weak var macModels: MacModelsPanel?
    #endif

    /// [Mac model selector] Chat › Choose Model… can open the selector: a live chat whose model can be switched.
    var canChooseModel: Bool { context != nil && switcher != nil && screen != nil }

    var modelPanelOpen: Bool {
        #if targetEnvironment(macCatalyst)
        if macPicker?.presentingViewController != nil { return true }
        #endif
        return modelPanel != nil || quickThinking != nil
    }

    /// Closes the model panel (or quick thinking overlay) if open (a send: the chat moves on, the settings already took).
    func closeModelPanel() {
        modelPanel?.close()
        quickThinking?.close()
        #if targetEnvironment(macCatalyst)
        macPicker?.close()
        #endif
    }

    // MARK: Quick thinking slider ([quick-thinking])

    /// Drives the compact thinking slider from `ComposerView`'s upward pan gesture (iOS/iPad).
    func handleThinkingPull(_ pan: UIPanGestureRecognizer) {
        if let quickThinking {
            quickThinking.updateExternalPan(pan)
            return
        }
        guard pan.state == .began, let screen else { return }
        presentQuickThinking(pinned: false)
        guard let quickThinking else { return }
        quickThinking.updateExternalPan(pan, origin: screen.composer.thinkingPullOrigin(in: quickThinking))
    }

    /// Presents the compact floating thinking slider above the composer without dismissing the keyboard.
    func presentQuickThinking(pinned: Bool) {
        guard !DeviceWord.isMac, !modelPanelOpen, let screen, let switcher,
              screen.presentedViewController == nil, screen.drawer?.isOpen != true,
              let state = modelPanelState() else { return }
        let model = switcher.context.current()
        let saves: QuickThinkingSaves
        if let pending = quickThinkingSaves, pending.key == model.key {
            saves = pending.saves
        } else {
            saves = QuickThinkingSaves()
            quickThinkingSaves = (model.key, saves)
        }
        let floor: () -> CGFloat = { [weak screen] in
            guard let screen else { return 0 }
            let composer = screen.composer
            let tray = composer.topAccessoryHeight > 0 ? composer.topAccessory?.frame.minY : nil
            let restsOn = min(composer.fieldFrame.minY, composer.editBanner?.frame.minY ?? .infinity, tray ?? .infinity)
            return composer.frame.minY + restsOn - dp(12)
        }
        let actions = QuickThinkingOverlay.Actions(
            saves: saves,
            setEffort: { [weak screen, weak self] level in
                guard switcher.context.current().key == model.key else { return false }
                let saved = await switcher.setReasoning(level)
                #if DEBUG
                if saved { Self.debugSampleEffort = level }
                #endif
                screen?.composer.refreshModelChip()
                screen?.refreshModelChrome()
                self?.modelPanel?.refresh()
                return saved
            },
            openFullPanel: { [weak self] in
                self?.presentModelPanel()
            },
            closed: { [weak self] in
                self?.quickThinking = nil
            }
        )
        AppLog.trace("chatui", "quick thinking opened \(AppLog.tag(logScope)) pinned=\(pinned)")
        let overlay = QuickThinkingOverlay.present(
            in: screen.view,
            under: screen.composer,
            messageField: screen.composer.textView,
            state: state,
            modelId: model.id,
            pinned: pinned,
            floor: floor,
            actions: actions
        )
        quickThinking = overlay
        screen.tuckJumpButton(under: overlay)
    }

    #if DEBUG
    /// [Mac model selector] The level last set while the debug sample stands in for the chat's state.
    static var debugSampleEffort: String?
    func debugHoldModelPanelDial(at position: CGFloat) { modelPanel?.debugHoldDial(at: position) }
    func debugSweepModelPanelDial() { modelPanel?.debugSweepDial() }
    func debugCloseModelPanel() { modelPanel?.close() }
    func debugModelPanelAllModels() { modelPanel?.debugAllModels() }
    func debugOpenModelPanelApprovals() { modelPanel?.debugOpenApprovals() }
    func debugOpenModelPanelFact(_ title: String) { modelPanel?.debugOpenFact(title) }   // [context-window]
    func debugOpenModelPanelMenu() { modelPanel?.debugOpenMenu() }
    func debugWarpModelPanelDial() { modelPanel?.debugWarpDial() }
    #endif

    // MARK: Prompts · Usage & Limits · Model Prices (TestFlight feedback 2026-10-24)

    /// Under Model ▸, in a bot's chat and any other: the prompt library, what is left on your plans, and what each model
    /// costs. The last two read the gateway (offline: off, "Offline"); their subtitles come from the cached catalog.
    private func toolRows() -> [UIMenuElement] {
        guard live != nil, let context else { return [] }
        let options = context.options
        let current = context.current()
        func row(_ id: String, _ title: String, _ hint: String?, _ symbol: String, needsGateway: Bool,
                 _ open: @escaping (ChatMenus) -> Void) -> UIAction {
            let off = needsGateway && offline
            let action = UIAction(title: title, image: UIImage(systemName: symbol),
                                  attributes: off ? .disabled : []) { [weak self] _ in
                Haptics.play(.selection)
                if let self { open(self) }
            }
            if let note = off ? "Offline" : hint { action.accessibilityHint = note }
            action.accessibilityIdentifier = "chat.more.\(id)"
            return action
        }
        let count = PromptLibrary.shared.prompts.count
        let prompts = row("prompts", "Prompts", count == 0 ? nil : count == 1 ? "1 saved" : "\(count) saved", "text.book.closed",
                          needsGateway: false) { $0.presentPrompts() }
        // [compact-composer] In Compact mode, Usage & Limits and Model Prices live inside + › Model's stat tiles.
        // Stock OpenClaw gateways do not expose Hermes plan usage or model price catalogs.
        if ComposerStyle.isCompact || live?.client.account.isOpenClaw == true { return [prompts] }
        return [
            prompts,
            row("usage", "Usage & Limits", UsageLimitsModel.menuSubtitle(options, provider: current.provider),
                "gauge.with.dots.needle.33percent", needsGateway: true) { $0.presentUsage() },
            row("prices", "Model Prices", ModelPricesModel.menuSubtitle(options, model: current.id, provider: current.provider,
                                                                        fallback: ModelsDevCache.shared.stored()),
                "dollarsign.circle", needsGateway: true) { $0.presentPrices() },
        ]
    }

    /// [mac] Stress test 2026-10-31: the menu bar's Chat menu offers the same three rows (`ChatMenuBar`).
    enum ToolRow: String { case prompts, usage, prices }

    /// Whether the ⋯ would offer the row now and not dim it: Prompts in any chat (a group room's ⋯ has it too); Usage
    /// and Prices in a live chat with a model list, with the gateway.
    func canOpen(_ row: ToolRow) -> Bool {
        if row == .prompts { return screen != nil }
        guard let live, context != nil, !live.client.account.isOpenClaw else { return false }
        return !offline
    }

    func open(_ row: ToolRow) {
        switch row {
        case .prompts: presentPrompts()
        case .usage: presentUsage()
        case .prices: presentPrices()
        }
    }

    func presentPrompts() {
        guard let screen else { return }
        let draft = screen.composer.text
        screen.stowKeys()
        // [ipad-polish] Under ⋯ in two panes.
        let bar = screen.navigationController?.navigationBar
        PanePopover.hangNext(on: bar, rect: bar?.hqTrailingButtonRect, arrow: .up, from: screen)
        let sheet = PromptsSheet.make(draft: draft) { [weak screen] text in
            screen?.composer.insertPrompt(text)
        }
        MenusSheet.top(screen)?.present(sheet, animated: true)
    }

    func presentUsage() {
        guard let screen, let context, let live else { return }
        screen.stowKeys()
        MenusSheet.top(screen)?.present(UsageLimitsSheet.make(context: context, chat: live), animated: true)
    }

    func presentPrices() {
        guard let screen, let context else { return }
        screen.stowKeys()
        MenusSheet.top(screen)?.present(ModelPricesSheet.make(context: context), animated: true)
    }

    // MARK: ModelSwitchUI (spec 1x §5)

    struct ModelPresentationGate {
        private var pending = true
        mutating func begin(cancelled: Bool) -> Bool {
            defer { pending = false }
            return pending && !cancelled
        }
    }

    /// Weak ownership preserves AlertAnswer's unanswered fallback when UIKit removes the alert.
    @MainActor final class ModelConfirmation {
        private var gate = ModelPresentationGate()
        private weak var alert: UIAlertController?
        private weak var answer: AlertAnswer<Bool>?
        private var cancelled = false

        func wait(message: String, configure: (UIAlertController, AlertAnswer<Bool>) -> Void) async -> Bool {
            let accepted: Bool = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let once = AlertAnswer(continuation, unanswered: false)
                    let alert = UIAlertController(title: "Change Model?", message: message.isEmpty ? nil : message, preferredStyle: .alert)
                    self.answer = once
                    self.alert = alert
                    guard !cancelled, !Task.isCancelled else { cancel(); return }
                    configure(alert, once)
                }
            } onCancel: {
                Task { @MainActor in self.cancel() }
            }
            return accepted && !Task.isCancelled
        }

        func begin(cancelled: Bool) -> Bool { gate.begin(cancelled: cancelled || self.cancelled) }

        func cancel() {
            cancelled = true
            _ = begin(cancelled: true)
            answer?.answer(false)
            guard let alert, let presenter = alert.presentingViewController,
                  presenter.presentedViewController === alert, alert.presentedViewController == nil,
                  !alert.isBeingDismissed else { return }
            alert.dismiss(animated: false)
        }
    }

    func confirmModelChange(_ message: String) async -> Bool {
        guard !Task.isCancelled, let top = MenusSheet.top(screen) else { return false }
        let request = ModelConfirmation()
        return await request.wait(message: message) { alert, once in
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in once.answer(false) })
            let change = UIAlertAction(title: "Change Model", style: .default) { _ in once.answer(true) }
            alert.addAction(change)
            alert.preferredAction = change
            // Never time out a visible alert (including while VoiceOver reads it).
            Task { @MainActor [weak alert] in
                try? await Task.sleep(for: .seconds(3))
                if alert?.presentingViewController == nil { request.cancel() }
            }
            let present: @MainActor (Bool) -> Void = { [weak self, weak top] cancelled in
                guard request.begin(cancelled: cancelled), let top, top === MenusSheet.top(self?.screen),
                      top.viewIfLoaded?.window != nil, !top.isBeingDismissed, top.presentedViewController == nil else {
                    once.answer(false)
                    return
                }
                top.present(alert, animated: true)
            }
            let closing = top.presentedViewController
            if let coordinator = closing?.transitionCoordinator ?? top.transitionCoordinator {
                let registered = coordinator.animate(alongsideTransition: nil) { context in
                    let cancelled = context.isCancelled
                    // UIKit clears the presentation relationship after completion callbacks.
                    Task { @MainActor in present(cancelled) }
                }
                if !registered { present(true) }
            } else {
                present(closing != nil)
            }
        }
    }

    func modelChangeFailed(_ reason: String) {
        Haptics.play(.error)
        failure(title: "Couldn’t Change Model", reason: reason, retry: nil)
    }

    func switchNotice(_ text: String, duration: TimeInterval?, spinner: Bool) {
        screen?.showNotice(text, duration: duration, spinner: spinner)
    }

    func hideSwitchNotice() { screen?.hideNotice() }

    // MARK: Alerts

    /// For logs only: a quoted title or file name inside a UI string is not the app's own words.
    private static func logSafe(_ text: String) -> String {
        text.replacingOccurrences(of: "“[^”]*”|\"[^\"]*\"", with: "“…”", options: .regularExpression)
    }

    /// A failure with its reason: Show Details · (Try Again) · OK (S:ui-kit/native-alert.ts:103-121).
    func failure(title: String, reason: String, retry: (() -> Void)?) {
        AppLog.note("chatui", "failure alert shown \(AppLog.tag(logScope)): \(Self.logSafe(title)), retry offered: \(retry != nil)")
        let alert = UIAlertController(title: title, message: reason, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Show Details", style: .default) { [weak self] _ in
            guard let top = MenusSheet.top(self?.screen) else { return }
            top.present(ChatErrorDetailsSheet.make(details: reason), animated: true)
        })
        if let retry, !SessionActionText.isRefusal(reason) {
            let again = UIAlertAction(title: "Try Again", style: .default) { _ in retry() }
            alert.addAction(again)
            alert.preferredAction = again
        }
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        MenusSheet.top(screen)?.present(alert, animated: true)
    }

    func alert(title: String, message: String) {
        Haptics.play(.error)
        AppLog.note("chatui", "alert shown \(AppLog.tag(logScope)): \(Self.logSafe(title))")
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        MenusSheet.top(screen)?.present(alert, animated: true)
    }

    // MARK: Share (spec 1x §4.4)

    func shareTranscript() {
        guard !preparingShare, let screen else { return }
        guard let actions = session as? ChatSessionActions, let live else {
            present(text: ChatTranscriptText.make(session))
            return
        }
        preparingShare = true
        let fetches = live.hasOlder || live.openPhase != .open
        if fetches { screen.showNotice("Preparing transcript…", duration: nil, spinner: false) }
        Task { [weak self] in
            do {
                let text = try await actions.transcriptText()
                guard let self else { return }
                self.preparingShare = false
                if fetches { self.screen?.hideNotice() }
                self.present(text: text)
            } catch {
                guard let self else { return }
                self.preparingShare = false
                if fetches { self.screen?.hideNotice() }
                Haptics.play(.error)
                self.failure(title: "Couldn’t Share Chat", reason: MenusError.text(error)) { [weak self] in self?.shareTranscript() }
            }
        }
    }

    private func present(text: String) {
        guard let screen else { return }
        let messages = session.messages.contains { ($0.role == .user || $0.role == .assistant) && !ChatTranscript.blocks($0).isEmpty }
        guard messages || text.split(separator: "\n").count > 1 else {
            AppLog.trace("chatui", "share chat \(AppLog.tag(logScope)) skipped: nothing to share")
            screen.showNotice("Nothing to share yet.")
            return
        }
        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        DebugHooks.recordText(text, as: "share.txt")
        #endif
        let share = UIActivityViewController(activityItems: [TranscriptShareItem(text: text, title: title.isEmpty ? "Chat" : title)],
                                             applicationActivities: nil)
        share.popoverPresentationController?.sourceItem = screen.moreBarItem
        AppLog.trace("chatui", "share chat \(AppLog.tag(logScope)) sheet shown: \(text.count) characters")
        MenusSheet.top(screen)?.present(share, animated: true)
    }

    // MARK: Rename (spec 1x §4.5)

    /// The titles a chat has before anyone names it: a new chat's "New Chat", a cleared title's "Untitled Chat".
    static func isUnnamed(_ title: String) -> Bool {
        ["", "new chat", "untitled chat"].contains(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// The empty chat's Name Chat shortcut shows: the ⋯ would offer Rename… and the chat has no name of its own yet.
    var canName: Bool {
        guard let actions = session as? ChatSessionActions, !actions.isBotChat else { return false }
        return Self.isUnnamed(session.title)
    }

    /// An unnamed chat's field opens empty (not "New Chat" to delete first) and Save waits for a name.
    func promptRename(_ prefill: String? = nil) {
        guard let actions = session as? ChatSessionActions else { return }
        let current = session.title
        let unnamed = Self.isUnnamed(current)
        let initial = prefill ?? (unnamed ? "" : current)
        TextPrompt.present(
            title: unnamed ? "Name Chat" : "Rename Chat",
            text: initial,
            placeholder: unnamed ? "Chat Name" : "Untitled Chat",
            action: "Save",
            allowBlank: !unnamed,
            requireChange: false,
            identifier: "rename.field",
            selectText: !unnamed && prefill == nil,
            autocapitalization: .sentences,
            autocorrection: .yes,
            isValid: { trimmed in trimmed != current && !(unnamed && Self.isUnnamed(trimmed)) },
            from: MenusSheet.top(screen)
        ) { [weak self] typed in
            self?.rename(actions, to: typed)
        }
    }

    /// Commits a name typed inline in the empty chat's intro (`ChatPlaceholderView`).
    func renameChat(to typed: String) {
        guard let actions = session as? ChatSessionActions else { return }
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != session.title, !Self.isUnnamed(trimmed) else { return }
        rename(actions, to: typed)
    }

    private func rename(_ actions: ChatSessionActions, to typed: String) {
        Task { [weak self] in
            do {
                try await actions.rename(to: typed)
                Haptics.play(.success)   // as a rename from Sessions
                // Never the new title: just that it took.
                if let self { AppLog.trace("chatui", "rename chat \(AppLog.tag(self.logScope)) succeeded") }
            } catch {
                Haptics.play(.error)
                if let self { AppLog.note("chatui", "rename chat \(AppLog.tag(self.logScope)) failed") }
                self?.failure(title: "Couldn’t Rename Chat", reason: SessionActionText.plain(MenusError.text(error), owner: self?.menuState().owner)) { [weak self] in self?.rename(actions, to: typed) }
            }
        }
    }

    // MARK: Sheets

    /// More Models… (spec 1x §6); `query` fills its search field (`/model <query>`).
    func presentModelSheet(query: String?) {
        #if targetEnvironment(macCatalyst)
        // [mac-popups] A pop-over hung off the composer's ☰, not a window-tall form sheet; the caret goes back to the
        // field when it closes, whichever way.
        // [Mac UI check 2026-11-13] V22: off the box's model pill when it shows (the model is what it picks), else the ☰.
        // [Mac model selector] Owner 2026-11-17 (design B): this list is the Mac's one model selector now, with the
        // model card's settings at its foot; ☰ › Models and `/model <query>` open it as the name in the box does.
        presentMacModelPicker(query: query)
        #else
        guard let context, let switcher, let screen else { return }
        screen.stowKeys()
        let bot = host?.botInfo(for: screen.session, over: screen)?.name   // [model-scope] for "Change <Bot>'s default…"
        let anchor: UIView = ComposerStyle.isCompact ? (screen.composer.plusAnchor ?? screen.composer) : screen.composer.modelChip
        PanePopover.hangNext(on: anchor, arrow: .down, from: screen)   // [ipad-polish] off + (Compact) or model pill (Classic)
        let sheet = ModelSheetViewController.make(context: context, query: query, bot: bot) { [weak screen] model in
            Task { @MainActor in
                _ = await switcher.switchModel(model)
                screen?.composer.refreshModelChip()
                screen?.refreshModelChrome()
            }
        }
        MenusSheet.top(screen)?.present(sheet, animated: true)
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// What the Mac's composer pop-overs hang off: + in Compact mode, ☰ in Classic mode, else the composer box.
    static func composerAnchor(_ screen: ChatViewController) -> UIView {
        if ComposerStyle.isCompact, let plus = screen.composer.plusAnchor, !plus.isHidden, plus.window != nil { return plus }
        let button = screen.composer.commandsButton
        return button.isHidden || button.window == nil ? screen.composer : button
    }
    #endif

    /// The ☰ commands sheet (spec 1x §7): the keyboard goes down for it; nothing touches the field until a pick.
    func presentCommandsSheet() {
        guard let live, let screen else { return }
        screen.stowKeys()
        let scope = CommandScope(live)
        let cached = scope.cached(live)
        var displayed = cached.map(CommandRevision.init)
        let current: () -> Bool = { [weak live] in
            guard let live, let displayed, scope == CommandScope(live) else { return false }
            return scope.cached(live).map(CommandRevision.init) == displayed
        }
        let loader: (Bool) async throws -> CommandsCatalog = { [weak live] fresh in
            guard let live else { throw CancellationError() }
            let catalog = try await scope.load(live, fresh: fresh)
            guard !Task.isCancelled, scope == CommandScope(live) else { throw CancellationError() }
            displayed = CommandRevision(catalog)
            return catalog
        }
        // [mac-popups] The Mac gives the caret back to the field after a pick (and after an Esc), as a pop-over does.
        let refocus = DeviceWord.isMac
        let onPick: (SlashCatalog.Row, SlashCatalog.PickAction) -> Void = { [weak self, weak screen, weak live] row, action in
            guard current() else { return }
            switch action {
            case .send:
                guard let screen else { return }
                // /yolo, /pause and /undo ask first (they change the session at once); everything else sends.
                guard let confirm = SlashCatalog.confirmation(row.command, yoloOn: live?.modelState.yolo ?? false) else {
                    screen.runCommand(row.command)
                    if refocus { screen.focusComposer() }
                    return
                }
                let alert = UIAlertController(title: confirm.title, message: confirm.message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak screen] _ in
                    if refocus { screen?.focusComposer() }
                })
                alert.addAction(UIAlertAction(title: confirm.button, style: .destructive) { [weak screen] _ in
                    guard current() else { return }
                    screen?.runCommand(row.command)
                    if refocus { screen?.focusComposer() }
                })
                MenusSheet.top(screen)?.present(alert, animated: true)
            case .models: self?.presentModelSheet(query: nil)
            case .insert: screen?.composer.insertCommand(row.command)
            }
        }
        #if targetEnvironment(macCatalyst)
        // [mac-popups] Owner 2026-10-31: the ☰ opened an iPhone form sheet. On the Mac it is a pop-over hung off the ☰.
        let panel = MacCommandsPanel(anchor: Self.composerAnchor(screen), clearOf: screen.composer, cached: cached, isBotChat: live.isBotChat,
                                     favorites: CommandFavorites(accountId: live.account.id), loader: loader, onPick: onPick,
                                     onCancel: { [weak screen] in screen?.focusComposer() })
        if let host = MenusSheet.top(screen) { _ = MacPickPanel.present(panel.panel, from: host) }
        #else
        // This scope's list paints at once when one was read before (then the fresh answer replaces it).
        let anchor: UIView = ComposerStyle.isCompact ? (screen.composer.plusAnchor ?? screen.composer) : screen.composer.commandsButton
        PanePopover.hangNext(on: anchor, arrow: .down, from: screen)   // [ipad-polish] off + (Compact) or ☰ (Classic)
        let sheet = CommandsSheetViewController.make(cached: cached, isBotChat: live.isBotChat,
                                                     favorites: CommandFavorites(accountId: live.account.id), loader: loader, onPick: onPick)
        MenusSheet.top(screen)?.present(sheet, animated: true)
        #endif
    }

    // MARK: Hold menus (spec 1x §9)

    func messageMenu(rowId: String, source: UIView) -> UIMenu? {
        let messageId = String(rowId.prefix { $0 != "|" })
        guard let message = session.messages.last(where: { $0.id == messageId }), message.role != .system else { return nil }
        // [groups] A delivery from another bot is not your message (§7.12): a reply's items without Branch and
        // Regenerate, its sender in the title, its text without the prefix.
        var delivery: (name: String, body: String)?
        if message.role == .user, case .text(let text)? = message.parts.first, DeliveryMessages.mayBeDelivery(text),
           let parsed = DeliverySender.parse(text) {
            delivery = (DeliveryMessages.sender(for: parsed, roster: DeliveryRoster.seats).name, parsed.body)
        }
        let you = message.role == .user && delivery == nil
        let bot = ((session as? ChatSessionDetails)?.botName ?? session.title).trimmingCharacters(in: .whitespaces)
        let sender = delivery?.name ?? (you ? "You" : (bot.isEmpty ? "Hermes" : bot))
        let markdown = delivery?.body ?? Self.copyText(message)
        let actions = session as? ChatSessionMoreActions
        var ctx = MessageMenuContext()
        ctx.streaming = message.isStreaming
        ctx.running = session.isRunning
        ctx.offline = offline
        if you {
            // [cards] A card's answer has no Edit or Rewind to Here: rerun, it would answer the card again (a second Pay).
            let cardAnswer = CardWire.isAnswer(ChatTranscript.messageText(message))
            ctx.canEdit = !cardAnswer && (actions?.canRewind(messageId) ?? false)
            ctx.canRewind = ctx.canEdit
            ctx.undelivered = actions != nil && message.error != nil && !message.isPending
        } else {
            ctx.latest = actions != nil && latestReplyId == messageId
            ctx.reading = screen?.voice.talkIsReading(messageId: messageId)   // [talk] the Read Aloud tile
        }
        let kind: MessageMenuKind = you ? .you : .reply
        var tiles = MessageMenuModel.tiles(kind, ctx)
        var rows = MessageMenuModel.rows(kind, ctx)
        // Branch from a reply asks the live chat; a chat without the actions keeps Copy, Share and Select Text.
        if actions == nil { rows.removeAll { $0.id == .branch || $0.id == .regenerate } ; tiles.removeAll { $0.id == .edit } }
        if delivery != nil { rows.removeAll { $0.id == .branch || $0.id == .regenerate } }   // [groups]
        func item(_ row: MessageMenuRow, tile: Bool = false) -> UIAction {
            var attributes: UIMenuElement.Attributes = row.disabled ? .disabled : []
            if row.destructive { attributes.insert(.destructive) }
            // [talk] "Stop Reading" is wider than a tile: it breaks at its space, where the system would hyphenate it
            // ("Stop Read-ing").
            let title = tile && row.id == .readAloud && row.title.count > 10 ? row.title.replacingOccurrences(of: " ", with: "\n") : row.title
            let action = UIAction(title: title, subtitle: row.subtitle, image: UIImage(systemName: row.symbol), attributes: attributes) {
                [weak self, weak source] _ in
                self?.performMessage(row.id, messageId: messageId, markdown: markdown, source: source)
            }
            action.accessibilityIdentifier = "message.\(row.id == .selectText ? "select" : row.id.rawValue)"
            return action
        }
        var children: [UIMenuElement] = [UIMenu(title: "", options: .displayInline, preferredElementSize: .medium,
                                                children: tiles.map { item($0, tile: true) })]
        children += rows.map { item($0) }
        // Reply (Swipe to Reply's menu twin, and the Mac's way in): first under the tiles.
        if delivery == nil, let screen, screen.chatCellCanReply(rowId: rowId) {
            let reply = UIAction(title: "Reply", image: UIImage(systemName: "arrowshape.turn.up.left")) { [weak self] _ in
                self?.beginReply(messageId)
            }
            reply.accessibilityIdentifier = "message.reply"
            children.insert(reply, at: 1)
        }
        if let live, live.account.isOpenClaw, !message.isPending, message.error == nil, !markdown.isEmpty,
           let key = live.readSessionId ?? live.storedSessionId ?? live.runtimeSessionId, !key.isEmpty {
            let side = UIAction(title: "Ask in Side Chat", image: UIImage(systemName: "bubble.left.and.text.bubble.right")) { [weak live] _ in
                guard let live else { return }
                NotificationCenter.default.post(name: .hqOpenClawOpenSideChat, object: live.client,
                    userInfo: ["sessionKey": key, "title": live.title, "quote": markdown])
            }
            side.accessibilityIdentifier = "message.sideChat"
            children.insert(side, at: min(2, children.count))
        }
        // [threads] Reply in Thread, in a bot's own chat: the next message starts a thread hung under this one
        // (the way in when the bot is idle; while it works the thread button stands before Send).
        if delivery == nil, let screen, screen.canThread(under: message) {
            let thread = UIAction(title: "Reply in Thread", image: UIImage(systemName: "bubble.left.and.bubble.right")) { [weak screen] _ in
                screen?.beginThreadReply(messageId)
            }
            thread.accessibilityIdentifier = "message.thread"
            let at = children.firstIndex { ($0 as? UIAction)?.accessibilityIdentifier == "message.reply" }.map { $0 + 1 } ?? 1
            children.insert(thread, at: min(at, children.count))
        }
        // [activity] Show / Hide Steps on a reply that has steps (docs/spec/1x-activity.md §10.5; spec 1x §9 table).
        if !you, let screen, let steps = StepsMenu.item(forMessage: messageId, in: screen) {
            let at = children.firstIndex { ($0 as? UIAction)?.accessibilityIdentifier == "message.rewind" } ?? children.count
            children.insert(steps, at: at)
        }
        // Message Reactions (Settings, default Off): the six Tapbacks, after Select Text. Yours is ticked; picking it
        // again takes it off.
        if delivery == nil, let react = reactMenu(messageId: messageId, current: message.reactions.first(where: \.isMine)?.emoji) {
            let at = children.firstIndex { ($0 as? UIAction)?.accessibilityIdentifier == "message.select" }.map { $0 + 1 }
                ?? min(1, children.count)
            children.insert(react, at: at)
        }
        // Your message into ⋯ › Prompts (before Delete and the other red rows).
        let words = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if you, !words.isEmpty {
            let saved = PromptLibrary.shared.contains(text: words)
            let save = UIAction(title: saved ? "Saved to Prompts" : "Save as Prompt", image: UIImage(systemName: "text.book.closed"),
                                attributes: saved ? .disabled : []) { [weak self] _ in
                PromptLibrary.shared.add(text: words)
                Haptics.play(.success)
                MenusHUD.show("Saved to Prompts", in: self?.screen?.view)
            }
            save.accessibilityIdentifier = "message.savePrompt"
            let at = children.firstIndex { ($0 as? UIAction)?.attributes.contains(.destructive) == true } ?? children.count
            children.insert(save, at: at)
        }
        // "<sender> · <when>" (the model joins it only when a reply's own model differs from the chat's; the transcript
        // this app reads doesn't carry a reply's model).
        let title = MessageMenuModel.title(sender: sender, model: nil, currentModel: nil, when: ChatTranscript.when(message.timestamp))
        return UIMenu(title: title, children: children)
    }

    /// React › the six Tapbacks; nil when this chat can't take one now (the switch is off, an older Hermes, offline, a
    /// message not stored yet).
    private func reactMenu(messageId: String, current: String?) -> UIMenu? {
        guard let live = session as? LiveChatSession, live.canReact(to: messageId) else { return nil }
        let items = MessageReactions.quick.map { emoji in
            let action = UIAction(title: "\(emoji)  \(MessageReactions.name(emoji))", state: emoji == current ? .on : .off) { [weak self] _ in
                self?.react(live, messageId: messageId, emoji: emoji)
            }
            action.accessibilityLabel = MessageReactions.name(emoji)
            action.accessibilityIdentifier = "message.react.\(MessageReactions.quick.firstIndex(of: emoji) ?? 0)"
            return action
        }
        let menu = UIMenu(title: "React", image: UIImage(systemName: "face.smiling"), children: items)
        menu.accessibilityIdentifier = "message.react"
        return menu
    }

    private func react(_ live: LiveChatSession, messageId: String, emoji: String) {
        Haptics.play(.selection)
        Task { [weak self] in
            do {
                try await live.react(to: messageId, emoji: emoji)
            } catch LiveChatSession.ReactError.unsupported {
                FailureAlert.present(title: "Reactions Aren’t Available", reason: "This Hermes doesn’t support reactions yet.",
                                     from: self?.screen)
            } catch LiveChatSession.ReactError.failed(let reason) {
                FailureAlert.present(title: "Couldn’t React", reason: reason, from: self?.screen)
            } catch {
                FailureAlert.present(title: "Couldn’t React", reason: MenusError.text(error), from: self?.screen)
            }
        }
    }

    /// Your badge tapped: it comes off (as picking it again in React does).
    func removeReaction(messageId: String) {
        guard let live = session as? LiveChatSession, live.canReact(to: messageId),
              let mine = live.messages.last(where: { $0.id == messageId })?.reactions.first(where: \.isMine) else { return }
        react(live, messageId: messageId, emoji: mine.emoji)
    }

    /// The newest reply that shows words (Regenerate is offered on it).
    var latestReplyId: String? {
        session.messages.last { $0.role == .assistant && !ChatTranscript.blocks($0).isEmpty }?.id
    }

    private func performMessage(_ id: MessageMenuItemID, messageId: String, markdown: String, source: UIView?) {
        switch id {
        case .copy:
            UIPasteboard.general.string = markdown
            #if DEBUG
            DebugHooks.recordText(UIPasteboard.general.string ?? "", as: "copy.txt")
            #endif
            Haptics.play(.success)
            HQToast.copied(over: screen?.view)
        case .share: shareMessage(markdown, from: source)
        case .selectText: selectText(markdown)
        case .steps: break   // the [activity] stream's own item
        case .readAloud: screen?.voice.talkToggleRead(messageId: messageId)   // [talk]
        default: performMessageAction(id, messageId: messageId)
        }
    }

    func selectText(_ markdown: String) {
        guard let screen, let top = MenusSheet.top(screen) else { return }
        let sheet = SelectTextViewController.make(text: ChatTranscript.readableText(markdown)) { [weak screen] selected in
            screen?.showFind(selectedText: selected)
        }
        top.present(sheet, animated: true)
    }

    /// What Copy, Share and Select Text take from a message: its Markdown; for your voice memo, the words said and
    /// anything typed with it, never the `MEDIA:` directive and the gateway's file path (M1's Copy, ChatRow.swift).
    /// A reply's hidden thinking (`<think>…</think>` written into its words) is never copied or shared. [cards] Your
    /// answer to a card is what its bubble says ("Pay $140.39"), never its wire text.
    static func copyText(_ message: ChatMessage) -> String {
        let markdown = ChatTranscript.messageText(message)
        if message.role == .assistant { return ReasoningTags.strip(markdown) }
        guard message.role == .user else { return markdown }
        if let memo = VoiceMemo.parse(markdown) { return memo.copyText }
        return RosterPreview.cardBubbleWords(markdown) ?? markdown
    }

    func shareMessage(_ markdown: String, from source: UIView?) {
        guard let screen else { return }
        let share = UIActivityViewController(activityItems: [ChatTranscript.readableText(markdown)], applicationActivities: nil)
        if let source {
            share.popoverPresentationController?.sourceItem = source
        } else if let popover = share.popoverPresentationController {
            // [m9/ipad] Never without an anchor on iPad (it crashes): the screen's centre, no arrow.
            popover.sourceView = screen.view
            popover.sourceRect = CGRect(x: screen.view.bounds.midX, y: screen.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        MenusSheet.top(screen)?.present(share, animated: true)
    }
}

/// The transcript for the share sheet, titled with the chat's title.
final class TranscriptShareItem: NSObject, UIActivityItemSource {
    let text: String
    let title: String

    init(text: String, title: String) {
        self.text = text
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { text }

    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        text
    }

    func activityViewController(_ activityViewController: UIActivityViewController, subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        title
    }
}

// MARK: - The chat screen's menu entry points

extension ChatViewController {
    /// More Models… from anywhere (the ⋯, `/model`, later the error banner's "Choose a model").
    func presentModelSheet(query: String? = nil) { menus?.presentModelSheet(query: query) }

    /// The ☰ commands sheet.
    func presentCommandsSheet() { menus?.presentCommandsSheet() }

    func chatCellMenu(rowId: String, source: UIView) -> UIMenu? {
        if let roomChrome { return roomChrome.messageMenu(rowId: rowId, source: source) }   // [groups] Copy · Reply · Mention (Read Aloud joins with voice)
        return menus?.messageMenu(rowId: rowId, source: source)
    }

    /// A folded row held (UX study 2026-10-19): a delivery or a finished subagent / background task offers Copy, Read
    /// Aloud and Share of its words; a tool row of one step, Copy Command and Copy Output. The row stays folded.
    func chatCellRowMenu(rowId: String, source: UIView) -> UIMenu? {
        if let key = ThreadRows.key(inRowId: rowId) { return failedThreadMenu(key: key) }
        guard let row = activityRow(id: rowId) else { return nil }
        func copy(_ title: String, _ text: String, id: String) -> UIAction {
            let action = UIAction(title: title, image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                UIPasteboard.general.string = text
                Haptics.play(.success)
                HQToast.copied(over: self?.view)
            }
            action.accessibilityIdentifier = id
            return action
        }
        switch row.kind {
        case .backgroundResult(let result):
            guard (result.group?.count ?? 1) == 1 else { return nil }   // [updates] a group's line: its members have menus
            let text = RowHoldMenu.resultText(title: result.title, result: result.result, delivery: result.delivery || result.cron)
            guard !text.isEmpty else { return nil }
            var children: [UIMenuElement] = [copy("Copy", text, id: "row.copy")]
            if voice.talkReadsAloud {
                let reading = voice.talkIsReading(messageId: row.messageId) == true
                let read = UIAction(title: reading ? "Stop Reading" : "Read Aloud",
                                    image: UIImage(systemName: reading ? "stop.circle" : "speaker.wave.2")) { [weak self] _ in
                    self?.voice.talkToggleRead(messageId: row.messageId, text: text)
                }
                read.accessibilityIdentifier = "row.readAloud"
                children.append(read)
            }
            let share = UIAction(title: MenuWords.share, image: UIImage(systemName: "square.and.arrow.up")) { [weak self, weak source] _ in
                self?.menus?.shareMessage(text, from: source)
            }
            share.accessibilityIdentifier = "row.share"
            children.append(share)
            return UIMenu(children: children)
        case .toolRun(let run):
            guard run.line == nil, !run.live, run.tools.count == 1, let call = run.tools.first else { return nil }
            let detail = (session as? ChatToolDetails)?.toolDetail(messageId: row.messageId, toolId: call.id)
            let copies = RowHoldMenu.copies(detail)
            var children: [UIMenuElement] = []
            if let command = copies.command { children.append(copy("Copy Command", command, id: "row.copyCommand")) }
            if let output = copies.output { children.append(copy("Copy Output", output, id: "row.copyOutput")) }
            return children.isEmpty ? nil : UIMenu(children: children)
        default:
            return nil
        }
    }

    func chatCellRemoveReaction(rowId: String) {
        menus?.removeReaction(messageId: String(rowId.prefix { $0 != "|" }))
    }

    /// Swipe to Reply: a member's message in a group room (its own thread reply), else either author in a live chat.
    func chatCellCanReply(rowId: String) -> Bool {
        if roomChrome != nil { return true }
        guard menus != nil, session is LiveChatSession else { return false }
        let messageId = String(rowId.prefix { $0 != "|" })
        guard let message = session.messages.last(where: { $0.id == messageId }) else { return false }
        return ChatMenus.replyQuote(message: message) != nil
    }

    func chatCellReply(rowId: String) {
        if let roomChrome {
            if roomChrome.reply(rowId: rowId) { Haptics.play(.selection) }
            return
        }
        menus?.beginReply(String(rowId.prefix { $0 != "|" }))
    }

    /// MENUS: the latest reply's action row (Regenerate · More) in a chat that has them.
    var chatCellOffersRegenerate: Bool { menus?.offersReplyActions ?? false }
    func chatCellReplyMore(rowId: String, source: UIView) -> UIMenu? { menus?.replyMoreMenu(rowId: rowId, source: source) }
    func chatCellRegenerate(rowId: String) { menus?.confirmRegenerate() }

    /// [transcript] A held link's menu (docs/spec/3x-transcript.md L492, L568): the whole address as its title, then Open
    /// (as a tap does), Open in Safari for a web page, Copy Link and Share…; a file path, Open and Copy Path. An
    /// attachment's `#media:` link keeps the message's menu, except a page's ([pins] Open, Pin, Share…, Copy Path).
    func chatCellLinkMenu(url: URL, source: UIView) -> UIMenu? {
        if let ref = MarkdownMedia.ref(fromLink: url) { return pageCardMenu(ref, url: url) }
        let open = UIAction(title: "Open", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
            self?.chatCellOpen(url: url)
        }
        open.accessibilityIdentifier = "link.open"
        // A file path a bot names (`FileLinks`): the path itself as the title and on the clipboard, not its `#file:`
        // link, which titled the menu in percent escapes and copied as one (stress test 2026-10-31: a right-click is
        // how a Mac copies a path).
        if let path = FileLinks.path(fromLink: url) {
            let copy = UIAction(title: "Copy Path", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                UIPasteboard.general.string = path
                Haptics.play(.success)
                HQToast.copied(over: self?.view)
            }
            copy.accessibilityIdentifier = "link.copy-path"
            let pin = pinAction(path: path, name: (path as NSString).lastPathComponent)   // [pins]
            return UIMenu(title: path, children: [open] + (pin.map { [$0] } ?? []) + [copy])
        }
        var children: [UIMenuElement] = [open]
        #if targetEnvironment(macCatalyst)
        if let preview = onOpenPreviewSuggestion, PreviewAddress.restorable(url) {
            let action = UIAction(title: "Open in HQ Browser", image: UIImage(systemName: "globe")) { _ in
                preview(url.absoluteString)
            }
            action.accessibilityIdentifier = "link.open-preview"
            children.append(action)
        }
        #endif
        if case .page(let page) = LinkTargets.target(url) {
            let safari = UIAction(title: LinkOpener.outsideTitle, image: UIImage(systemName: "safari")) { _ in LinkOpener.openOutside(page) }   // [links-browser]
            safari.accessibilityIdentifier = "link.safari-open"
            children.append(safari)
        }
        let copy = UIAction(title: "Copy Link", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            UIPasteboard.general.url = url
            Haptics.play(.success)
            HQToast.copied(over: self?.view)
        }
        copy.accessibilityIdentifier = "link.copy"
        let share = UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self, weak source] _ in
            guard let self else { return }
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceItem = source ?? self.view
            MenusSheet.top(self)?.present(sheet, animated: true)
        }
        share.accessibilityIdentifier = "link.share"
        children += [copy, share]
        return UIMenu(title: url.absoluteString, children: children)
    }

    /// A long opened One Line card's "Show All N Steps": the reply's turn in the Steps sheet.
    func chatCellShowAllSteps(rowId: String) {
        guard let row = activityRow(id: rowId) else { return }
        activity.openStepsSheet(forMessage: row.messageId)
    }

    /// The thinking row tapped: the running turn's steps, live (owner, 2026-10-29: "aren't clickable").
    func chatCellShowLiveSteps() {
        activity.openStepsSheet(forMessage: nil)
    }
}