// Settings › Chat, grouped by what each control changes (matching AppearancePage):
//   Conversation Display  Tool Calls, File Changes, Message Reactions, Show Task Progress, Greeting on Empty Chats
//   Toolbar & Navigation  Message Bar, Quick Swipe to Thinking, Files Button in Chats, Other Chats at the Top, Open Links In
//   Send While Replying   Auto (Hermes), Steer, Queue
//   Sending & New Chats   New Chat Asks for a Project, (offline Largest Attachment), (Mac ⌘N)
//   Startup & Models      (iOS: Reopen Last Chat on Launch, In-App Tips), Favorites Wait for Models, Clear Favorites
// On the Mac, the Chat category pane renders these groups directly (while Reopen Last Chat & In-App Tips live in General).
// On iPhone and iPad, they live on a dedicated page behind one Chat row on the Settings root.

import SwiftUI
import UIKit

/// Root-style row IDs rendered inside Chat (`row:<id>`).
enum ChatSettingsRows {
    static let dictationShortcut = "row:dictation-shortcut"
    static let showFileChanges = "row:show-file-changes"
    static let showTaskProgress = "row:show-task-progress"
    static let newChatAsksProject = "row:new-chat-asks-project"
    static let waitForModels = "row:wait-for-models"
    static let desktopModelSync = "row:desktop-model-sync"
    static let attachmentLimit = "row:attachment-limit"
    static let sendWhileBusy = "row:send-while-busy"
    static let openLinksIn = "row:open-links-in"
    static let newChatMode = "row:new-chat-mode"
    static let newChatKey = "row:new-chat-key"
    static let newChatProject = "row:new-chat-project"
    static let shortcutDefaultBot = "row:shortcut-default-bot"
    static let resumeLastChat = "row:resume-last-chat"
    static let tips = "row:tips"
    static let introSplash = "row:intro-splash"
    static let fileBrowser = "row:file-browser"
    static let sessionStrip = "row:session-strip"
    static let messageReactions = "row:message-reactions"
    static let composerStyle = "row:composer-style"
    static let swipeLeft = "row:swipe-left"
    static let quickThinkingSwipe = "row:quick-thinking-swipe"

    static func contains(_ row: String) -> Bool {
        switch row {
        case dictationShortcut, showFileChanges, showTaskProgress, newChatAsksProject, waitForModels, desktopModelSync, attachmentLimit,
             sendWhileBusy, openLinksIn, newChatMode, newChatKey, newChatProject, shortcutDefaultBot,
             resumeLastChat, tips, introSplash, fileBrowser, sessionStrip, messageReactions, composerStyle, swipeLeft,
             quickThinkingSwipe:
            true
        default:
            false
        }
    }
}

enum ChatSettingsPage {
    static let title = "Chat"

    static func showsCameraSection(idiom: UIUserInterfaceIdiom) -> Bool {
        idiom == .phone
    }

    static func make(model: SettingsRootModel, router: SettingsRouter, actions: SettingsFileActions, reveal: String? = nil) -> UIViewController {
        let page = SettingsPageController(title: title, ChatSettingsPageView(model: model, router: router, actions: actions, reveal: reveal))
        page.view.accessibilityIdentifier = "settings.chat-page"
        #if targetEnvironment(macCatalyst)
        page.view.backgroundColor = HQPalette.paneGroupedPage
        #else
        page.view.backgroundColor = HQPalette.page
        #endif
        return page
    }
}

struct ChatSettingsPageView: View {
    @Bindable var model: SettingsRootModel
    let router: SettingsRouter
    let actions: SettingsFileActions
    var reveal: String?
    @State private var revealed: String?

    var body: some View {
        ScrollViewReader { proxy in
            List { Group {
                ChatSections(model: model, router: router, actions: actions, revealed: revealed, includeAppStartup: true)
            }.hqMacSettingsRowInsets() }
            .hqMacForm(settings: true)
            .hqGroupedPage()
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("settings.chat-list")
            .onAppear { model.refresh() }
            .task {
                guard let reveal else { return }
                try? await Task.sleep(for: .milliseconds(350))
                HQMotion.withAnimation { proxy.scrollTo(reveal, anchor: .center) }
                revealed = reveal
                try? await Task.sleep(for: .seconds(1.4))
                revealed = nil
            }
        }
    }
}

/// Chat's grouped sections, shared by iPhone's ChatSettingsPage and Mac's Chat category pane.
struct ChatSections: View {
    @Bindable var model: SettingsRootModel
    @AppStorage(QuickThinkingSwipePref.key) private var quickThinkingSwipe = QuickThinkingSwipePref.defaultValue
    let router: SettingsRouter
    let actions: SettingsFileActions
    var revealed: String?
    /// True on iPhone/iPad (where Reopen Last Chat & In-App Tips live under Chat › Startup & Models);
    /// false in Mac two-column mode (where they live under General › App & Sharing).
    var includeAppStartup = true

    @AppStorage(CameraPreferences.rememberFlashKey) private var rememberFlash = false
    @AppStorage(ChatProgressPreference.key) private var showTaskProgress = true
    @AppStorage(SendWhileBusy.key) private var savedSendMode: SendWhileBusy?

    private var notes: Bool { DeviceWord.isMac }

    var body: some View {
        conversationDisplaySection
        toolbarAndNavigationSection
        if !DeviceWord.isMac { swipeLeftSection }
        if ChatSettingsPage.showsCameraSection(idiom: UIDevice.current.userInterfaceIdiom) {
            cameraSection
        }
        sendWhileReplyingSection
        sendingAndNewChatsSection
        startupAndModelsSection
    }

    // MARK: 1. Conversation Display

    private var conversationDisplaySection: some View {
        Section {
            if let screen = SettingsHooks.toolCallsScreen {
                NavRow(title: SettingsHooks.toolCallsTitle, systemImage: "wrench.and.screwdriver", value: model.toolCallsSummary) {
                    router.push(screen())
                }
            }
            if model.isOpenClaw {
                let hint = DeviceWord.isMac ? "Show the task plan in the Info panel." : "Show active task progress above the message bar."
                Toggle(isOn: Binding(get: { showTaskProgress }, set: { ChatProgressPreference.isEnabled = $0 })) {
                    SettingsRowLabel(title: SettingsSearch.showTaskProgressLabel, systemImage: "checklist")
                }
                .help(hint)
                .accessibilityHint(Text(hint))
                .accessibilityIdentifier("settings.show-task-progress")
                .revealRow(ChatSettingsRows.showTaskProgress, revealed)
            } else {
                let fileChanges = Binding(get: { model.fileChanges }, set: { (value: FileChangesLook) in
                    Haptics.play(.selection)
                    model.fileChanges = value
                    ToolCallSettings.fileChanges = value
                    AppLog.note("settings", "File Changes set to \(value.rawValue)")
                })
                if DeviceWord.isMac {
                    HStack(spacing: dp(12)) {
                        SettingsRowLabel(title: "File Changes", systemImage: "doc.badge.ellipsis")
                        Spacer(minLength: 16)
                        MacPopUp(label: "File Changes", selection: fileChanges, options: FileChangesLook.allCases) { $0.title }
                            .accessibilityIdentifier("settings.show-file-changes")
                            .hqMacSettingsControl()
                    }
                    .help(ChatRowNotes.showFileChanges)
                    .revealRow(ChatSettingsRows.showFileChanges, revealed)
                } else {
                    SettingsMenuRowFace(title: "File Changes", systemImage: "doc.badge.ellipsis", value: model.fileChanges.title)
                    .overlay {
                        Menu {
                            Picker("File Changes", selection: fileChanges) {
                                ForEach(FileChangesLook.allCases) { Text($0.title).tag($0) }
                            }
                        } label: {
                            Color.clear.frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("File Changes")
                        .accessibilityValue(model.fileChanges.title)
                        .accessibilityIdentifier("settings.show-file-changes")
                    }
                    .revealRow(ChatSettingsRows.showFileChanges, revealed)
                }
                Toggle(isOn: Binding(get: { model.messageReactions }, set: { on in
                    model.messageReactions = on
                    MessageReactionsPref.isOn = on
                })) {
                    SettingsRowLabel(title: "Message Reactions", systemImage: "face.smiling")
                }
                .help(ChatRowNotes.messageReactions)
                .accessibilityIdentifier("settings.message-reactions")
                .revealRow(ChatSettingsRows.messageReactions, revealed)
            }
            Toggle(isOn: Binding(get: { model.introSplash }, set: { on in
                model.introSplash = on
                IntroSplash.isOn = on
            })) {
                SettingsRowLabel(title: SettingsSearch.introSplashLabel, systemImage: "hand.wave")
            }
            .accessibilityIdentifier("settings.intro-splash")
            .revealRow(ChatSettingsRows.introSplash, revealed)
        } header: { HQSectionLabel { Text("Conversation Display") } }
        .hqFormGroup([
            (SettingsHooks.toolCallsTitle, model.toolCallsSummary),
            ("File Changes", model.isOpenClaw ? nil : model.fileChanges.title)
        ])
    }

    // MARK: 2. Toolbar & Navigation

    private var toolbarAndNavigationSection: some View {
        Section {
            let composerStyle = Binding(get: { model.composerStyle }, set: { (value: ComposerStyle) in
                Haptics.play(.selection)
                model.composerStyle = value
                ComposerStyle.chosen = value
            })
            if DeviceWord.isMac {
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(title: SettingsSearch.composerStyleLabel, systemImage: "text.bubble")
                    Spacer(minLength: 16)
                    MacPopUp(label: SettingsSearch.composerStyleLabel, selection: composerStyle, options: ComposerStyle.allCases) { $0.title }
                        .accessibilityIdentifier("settings.composer-style")
                        .hqMacSettingsControl()
                }
                .help(ChatRowNotes.composerStyle(mac: true))
                .revealRow(ChatSettingsRows.composerStyle, revealed)
            } else {
                SettingsMenuRowFace(title: SettingsSearch.composerStyleLabel, systemImage: "text.bubble", value: model.composerStyle.title)
                .overlay {
                    Menu {
                        Picker(SettingsSearch.composerStyleLabel, selection: composerStyle) {
                            ForEach(ComposerStyle.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Color.clear.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(SettingsSearch.composerStyleLabel)
                    .accessibilityValue(model.composerStyle.title)
                    .accessibilityIdentifier("settings.composer-style")
                }
                .revealRow(ChatSettingsRows.composerStyle, revealed)
            }
            if !DeviceWord.isMac {
                Toggle(isOn: $quickThinkingSwipe) {
                    SettingsRowLabel(title: SettingsSearch.quickThinkingSwipeLabel, systemImage: "hand.draw")
                }
                .accessibilityIdentifier("settings.quick-thinking-swipe")
                .revealRow(ChatSettingsRows.quickThinkingSwipe, revealed)
            }
            if !model.isOpenClaw {
                Toggle(isOn: Binding(get: { model.fileBrowser }, set: { on in
                    model.fileBrowser = on
                    FileBrowserPref.isOn = on
                })) {
                    SettingsRowLabel(title: SettingsSearch.fileBrowserLabel, systemImage: "folder")
                }
                .accessibilityIdentifier("settings.file-browser")
                .revealRow(ChatSettingsRows.fileBrowser, revealed)
            }
            Toggle(isOn: Binding(get: { model.sessionStrip }, set: { on in
                model.sessionStrip = on
                SessionStripPref.isOn = on
            })) {
                SettingsRowLabel(title: "Other Chats at the Top", systemImage: "capsule")
            }
            .accessibilityIdentifier("settings.session-strip")
            .revealRow(ChatSettingsRows.sessionStrip, revealed)
            let linkChoice = Binding(get: { model.linkChoice }, set: { (value: LinkBrowserChoice) in
                Haptics.play(.selection)
                model.linkChoice = value
                LinkBrowserChoice.stored = value
                AppLog.note("settings", "Open Links In set to \(value.saved)")
            })
            let linkChoices = LinkOpener.choices(installed: model.linkBrowsers)
            if DeviceWord.isMac {
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(title: SettingsSearch.openLinksInLabel, systemImage: "safari")
                    Spacer(minLength: 16)
                    MacPopUp(label: SettingsSearch.openLinksInLabel, selection: linkChoice, options: linkChoices) {
                        $0.title(installed: model.linkBrowsers)
                    }
                    .accessibilityIdentifier("settings.open-links-in")
                    .hqMacSettingsControl()
                }
                .help("Web links without an installed app of their own open in this browser. Pages and files your bots make always open in the app.")
                .revealRow(ChatSettingsRows.openLinksIn, revealed)
            } else {
                SettingsMenuRowFace(title: SettingsSearch.openLinksInLabel, systemImage: "safari", value: model.linkChoice.title(installed: model.linkBrowsers))
                .overlay {
                    Menu {
                        Picker(SettingsSearch.openLinksInLabel, selection: linkChoice) {
                            ForEach(linkChoices, id: \.self) { Text($0.title(installed: model.linkBrowsers)).tag($0) }
                        }
                    } label: {
                        Color.clear.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(SettingsSearch.openLinksInLabel)
                    .accessibilityValue(model.linkChoice.title(installed: model.linkBrowsers))
                    .accessibilityIdentifier("settings.open-links-in")
                }
                .revealRow(ChatSettingsRows.openLinksIn, revealed)
            }
        } header: { HQSectionLabel { Text("Toolbar & Navigation") } }
        .hqFormGroup([
            (SettingsSearch.composerStyleLabel, model.composerStyle.title),
            (SettingsSearch.openLinksInLabel, model.linkChoice.title(installed: model.linkBrowsers))
        ])
    }

    // MARK: 2b. Swipe Left in a Bot's Chat (iPhone and iPad)

    private var swipeLeftSection: some View {
        Section {
            ChatSwipeLeftPicker(revealed: revealed == ChatSettingsRows.swipeLeft, openClaw: model.isOpenClaw)
        } header: {
            HQSectionLabel { Text(SettingsSearch.swipeLeftLabel) }
        } footer: {
            Text("Swiping in from the right edge of a bot's chat opens this. So does a tap on the small tab at that edge.")
        }
    }

    // MARK: 3. Sending & New Chats

    private var sendWhileReplyingSection: some View {
        let modes = SendWhileBusy.options(running: true, allowAuto: !model.isOpenClaw)
        let chosen = (savedSendMode ?? SendWhileBusy.chosen).available(allowAuto: !model.isOpenClaw)
        return Section {
            ForEach(modes) { mode in
                ChatChoiceRow(title: mode.pickerTitle, symbol: mode.symbol, subtitle: mode.explanation, selected: mode == chosen) {
                    guard mode != chosen else { return }
                    Haptics.play(.selection)
                    SendWhileBusy.chosen = mode
                }
                .accessibilityIdentifier("settings.send-while-busy.\(mode.rawValue)")
                .modifier(RevealMark(on: revealed == ChatSettingsRows.sendWhileBusy))
                // Keep the original search target even where Auto is unavailable.
                .id(mode == modes.first ? ChatSettingsRows.sendWhileBusy : "send-while-busy.\(mode.rawValue)")
            }
        } header: {
            HQSectionLabel { Text(SettingsSearch.sendWhileBusyLabel) }
                .accessibilityIdentifier("settings.send-while-busy")
        } footer: {
            Text(ChatRowNotes.sendOverride())
        }
    }

    private var sendingAndNewChatsSection: some View {
        Section {
            if !model.isOpenClaw {
                Toggle(isOn: Binding(get: { model.newChatAsksProject }, set: { on in
                    model.newChatAsksProject = on
                    NewChatProjectChoice.isOn = on
                })) {
                    SettingsRowLabel(title: "New Chat Asks for a Project", systemImage: "folder")
                }
                .help(ChatRowNotes.newChatAsksProject)
                .accessibilityIdentifier("settings.new-chat-asks-project")
                .revealRow(ChatSettingsRows.newChatAsksProject, revealed)
            }
            // With a gateway connected, Largest Attachment lives in Chat Behavior › Attachments on both iOS and Mac.
            if model.configStore == nil {
                if DeviceWord.isMac {
                    HStack(spacing: dp(12)) {
                        SettingsRowLabel(title: "Largest Attachment", systemImage: "paperclip")
                        Spacer(minLength: 16)
                        MacIntField(value: Binding(get: { model.attachmentLimit }, set: { value in
                            AttachmentLimit.megabytes = value
                            model.attachmentLimit = value
                        }), range: AttachmentLimit.range, unit: "MB", label: "Largest Attachment")
                    }
                    .help(AttachmentLimit.footer())
                    .accessibilityIdentifier("settings.attachment-limit")
                    .revealRow(ChatSettingsRows.attachmentLimit, revealed)
                } else {
                    NavRow(title: "Largest Attachment", systemImage: "paperclip", value: "\(model.attachmentLimit) MB") {
                        router.push("Largest Attachment", AttachmentLimitPage { model.attachmentLimit = $0 })
                    }
                    .accessibilityIdentifier("settings.attachment-limit")
                    .revealRow(ChatSettingsRows.attachmentLimit, revealed)
                }
            }
            if DeviceWord.isMac {
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(title: "⌘N Opens", systemImage: "command")
                    Spacer(minLength: 16)
                    MacPopUp(label: "⌘N Opens", selection: Binding(get: { model.newChatKeyMode }, set: { mode in
                        NewChatKeyBot.mode = mode
                        model.newChatKeyMode = mode
                    }), options: NewChatKeyBot.Mode.allCases) { $0.title }
                        .accessibilityIdentifier("settings.new-chat-mode")
                        .hqMacSettingsControl()
                }
                .help(ChatRowNotes.newChatMode(botChat: model.newChatKeyMode == .botChat))
                .revealRow(ChatSettingsRows.newChatMode, revealed)
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(title: "⌘N Bot", systemImage: "square.and.pencil")
                    Spacer(minLength: 16)
                    MacPopUp(label: "⌘N Bot", selection: Binding(get: { model.newChatKeyBot }, set: { id in
                        NewChatKeyBot.chosen = id
                        model.newChatKeyBot = id
                    }), options: model.newChatKeyOptions, title: model.newChatKeyTitle)
                        .accessibilityIdentifier("settings.new-chat-key")
                        .hqMacSettingsControl()
                }
                .revealRow(ChatSettingsRows.newChatKey, revealed)
                if !model.isOpenClaw, model.newChatKeyMode == .session, model.newChatKeyProjects.count > 1 {
                    HStack(spacing: dp(12)) {
                        SettingsRowLabel(title: "⌘N Project", systemImage: "folder.badge.plus")
                        Spacer(minLength: 16)
                        MacPopUp(label: "⌘N Project", selection: Binding(get: { model.newChatKeyProject }, set: { key in
                            NewChatKeyBot.project = key.isEmpty ? nil : key
                            model.newChatKeyProject = key
                        }), options: model.newChatKeyProjects, title: model.newChatKeyProjectTitle)
                            .accessibilityIdentifier("settings.new-chat-project")
                            .hqMacSettingsControl()
                    }
                    .revealRow(ChatSettingsRows.newChatProject, revealed)
                }
            } else {
                Picker(selection: Binding(get: { model.shortcutDefaultBot }, set: { id in
                    Haptics.play(.selection)
                    ShortcutDefaultBot.setProfile(id.isEmpty ? nil : id)
                    model.shortcutDefaultBot = id
                })) {
                    ForEach(model.shortcutDefaultBotOptions, id: \.self) { id in
                        Text(model.shortcutDefaultBotTitle(id)).tag(id)
                    }
                } label: {
                    SettingsRowLabel(title: "Side Button Bot", systemImage: "button.programmable",
                                     subtitle: notes ? "Default bot for Action Button and Shortcuts. Ask Every Time keeps the picker." : nil)
                }
                .accessibilityIdentifier("settings.shortcut-default-bot")
                .revealRow(ChatSettingsRows.shortcutDefaultBot, revealed)
            }
        } header: { HQSectionLabel { Text("Sending & New Chats") } }
        .hqFormGroup([
            ("Largest Attachment", model.configStore == nil ? "\(model.attachmentLimit) MB" : nil)
        ])
    }

    private var cameraSection: some View {
        Section {
            Toggle(isOn: $rememberFlash) {
                SettingsRowLabel(title: "Remember Flash Setting", systemImage: "bolt.badge.automatic")
            }
            .accessibilityIdentifier("settings.remember-flash")
        } header: { HQSectionLabel { Text("Camera") } }
        footer: {
            Text("When off, the camera always opens with flash on Auto. This setting applies only to this device.")
        }
    }

    // MARK: 4. Startup & Models

    @ViewBuilder private var startupAndModelsSection: some View {
        DictationShortcutSection().id(ChatSettingsRows.dictationShortcut)
        Section {
            if includeAppStartup {
                // [start-page] The Mac opens on a new chat; off, the last chat reopens as the switch under it says.
                if DeviceWord.isMac {
                    Toggle(isOn: Binding(get: { model.launchStartPage }, set: { on in
                        Haptics.play(.selection)
                        model.launchStartPage = on
                        LaunchStartPage.chosen = on
                    })) {
                        SettingsRowLabel(title: "Open on a New Chat", systemImage: "square.and.pencil")
                    }
                    .help("The app opens ready for a message. Off, it reopens the last chat if the switch below is on.")
                    .accessibilityIdentifier("settings.launch-start-page")
                }
                if model.configStore != nil {
                    Toggle(isOn: Binding(get: { model.resumeLastSession }, set: { model.setResumeLastSession($0) })) {
                        SettingsRowLabel(title: "Reopen Last Chat on Launch", systemImage: "arrow.counterclockwise")
                    }
                    .help(ChatRowNotes.resumeLastChat)
                    .disabled(DeviceWord.isMac && model.launchStartPage)
                    .accessibilityIdentifier("settings.resume-last-chat")
                    .revealRow(ChatSettingsRows.resumeLastChat, revealed)
                }
                Toggle(isOn: Binding(get: { model.inAppTips }, set: { on in
                    Haptics.play(.selection)
                    model.inAppTips = on
                    InAppTips.isOn = on
                })) {
                    SettingsRowLabel(title: "In-App Tips", systemImage: "lightbulb")
                }
                .accessibilityIdentifier("settings.tips")
                .revealRow(ChatSettingsRows.tips, revealed)
                #if targetEnvironment(macCatalyst)
                let shareHelp = "To send files, links and text to a bot from other apps' Share menus, switch on HQ in System Settings › General › Login Items & Extensions › Sharing."
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(title: "Share Menu", systemImage: "square.and.arrow.up")
                    Spacer(minLength: 16)
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.share-services") {
                            UIApplication.shared.open(url)
                        }
                    }
                    .hqMacPushButton()
                    .fixedSize()
                    .accessibilityIdentifier("settings.share-menu")
                }
                .help(shareHelp)
                .hqMacFormRowHeight()
                .revealRow("row:share-menu", revealed)
                #endif
            }
            Toggle(isOn: Binding(get: { model.waitForModels }, set: { on in
                model.waitForModels = on
                ModelPrefs.waitForModels = on
            })) {
                SettingsRowLabel(title: "Favorites Wait for Models", systemImage: "star.slash")
            }
            .accessibilityIdentifier("settings.wait-for-models")
            .revealRow(ChatSettingsRows.waitForModels, revealed)
            #if targetEnvironment(macCatalyst)
            if !model.isOpenClaw {
                let desktopSyncHelp = model.desktopSyncFolder.map {
                    "Syncing model lists and favorites with \($0) (and to your other HQ devices)."
                } ?? "Choose your ~/.hermes folder to sync model lists and favorites with Hermes Desktop on this Mac. Hermes Cloud and Webapp gateways sync automatically."
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(title: "Sync with Hermes Desktop", systemImage: "arrow.triangle.2.circlepath")
                    Spacer(minLength: 16)
                    if model.desktopSyncFolder != nil {
                        Button("Disconnect") { actions.disconnectDesktopHermesFolder() }
                            .hqMacPushButton()
                            .fixedSize()
                            .accessibilityIdentifier("settings.desktop-model-sync.disconnect")
                    }
                    Button(model.desktopSyncFolder == nil ? "Choose Folder…" : "Change…") { actions.pickDesktopHermesFolder() }
                        .hqMacPushButton()
                        .fixedSize()
                        .accessibilityIdentifier("settings.desktop-model-sync.choose")
                }
                .help(desktopSyncHelp)
                .hqMacFormRowHeight()
                .revealRow(ChatSettingsRows.desktopModelSync, revealed)
            }
            #endif
            if model.services.account != nil {
                if DeviceWord.isMac {
                    HStack(spacing: dp(12)) {
                        SettingsRowLabel(title: "Favorite & Recent Models", systemImage: "star")
                        Spacer(minLength: 16)
                        Button("Clear Model Favorites…") { actions.confirmClearModels() }
                            .hqMacPushButton()
                            .fixedSize()
                            .accessibilityIdentifier("settings.clear-models")
                    }
                    .hqMacFormRowHeight()
                } else {
                    Button("Clear Favorite & Recent Models…") { actions.confirmClearModels() }
                        .accessibilityIdentifier("settings.clear-models")
                }
            }
        } header: { HQSectionLabel { Text(includeAppStartup ? "Startup & Models" : "Models") } }
    }
}

/// [swipe-left] Settings › Chat › Swipe Left in a Bot's Chat: native checkmark rows matching the rest of the page.
struct ChatSwipeLeftPicker: View {
    var revealed = false
    var openClaw = false
    @State private var chosen = ChatSwipeLeft.chosen

    var body: some View {
        ForEach(ChatSwipeLeft.allCases) { option in
            row(option)
        }
        .onReceive(NotificationCenter.default.publisher(for: ChatSwipeLeft.didChange)) { _ in chosen = ChatSwipeLeft.chosen }
    }

    private func row(_ option: ChatSwipeLeft) -> some View {
        let selected = option == chosen
        let subtitle = openClaw && option == .chats ? "Other chats with this bot" : option.subtitle
        return ChatChoiceRow(title: option.title, symbol: option.symbol, subtitle: subtitle, selected: selected) {
            Haptics.play(.selection)
            chosen = option
            ChatSwipeLeft.chosen = option
        }
        .modifier(RevealMark(on: revealed && option == .chats))
        .id(option == .chats ? ChatSettingsRows.swipeLeft : "swipe-left.\(option.rawValue)")
        .accessibilityIdentifier("settings.swipe-left.\(option.rawValue)")
    }
}

private struct ChatChoiceRow: View {
    let title: String
    let symbol: String
    let subtitle: String
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: dp(12)) {
                SettingsRowLabel(title: title, systemImage: symbol, subtitle: subtitle)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Keep the available text width stable when the checkmark moves.
                Image(systemName: "checkmark")
                    .font(Font.hq(.body, weight: .semibold))
                    .foregroundStyle(Color.hqTint)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
        .accessibilityValue(selected ? "Selected" : "")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
