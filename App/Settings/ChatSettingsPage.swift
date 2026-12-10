// Settings › Chat, grouped by what each control changes (matching AppearancePage):
//   Conversation Display  Tool Calls, File Changes, Message Reactions, Greeting on Empty Chats
//   Toolbar & Navigation  Files Button in Chats, Other Chats at the Top, Open Links In
//   Sending & New Chats   Send While Replying, New Chat Asks for a Project, (offline Largest Attachment), (Mac ⌘N)
//   Startup & Models      (iOS: Reopen Last Chat on Launch, In-App Tips), Favorites Wait for Models, Clear Favorites
// On the Mac, the Chat category pane renders these groups directly (while Reopen Last Chat & In-App Tips live in General).
// On iPhone and iPad, they live on a dedicated page behind one Chat row on the Settings root.

import SwiftUI
import UIKit

/// Root-style row IDs rendered inside Chat (`row:<id>`).
enum ChatSettingsRows {
    static let showFileChanges = "row:show-file-changes"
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

    static func contains(_ row: String) -> Bool {
        switch row {
        case showFileChanges, newChatAsksProject, waitForModels, desktopModelSync, attachmentLimit,
             sendWhileBusy, openLinksIn, newChatMode, newChatKey, newChatProject, shortcutDefaultBot,
             resumeLastChat, tips, introSplash, fileBrowser, sessionStrip, messageReactions, composerStyle, swipeLeft:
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
    let router: SettingsRouter
    let actions: SettingsFileActions
    var revealed: String?
    /// True on iPhone/iPad (where Reopen Last Chat & In-App Tips live under Chat › Startup & Models);
    /// false in Mac two-column mode (where they live under General › App & Sharing).
    var includeAppStartup = true

    @AppStorage(CameraPreferences.rememberFlashKey) private var rememberFlash = false

    private var notes: Bool { DeviceWord.isMac }

    var body: some View {
        conversationDisplaySection
        toolbarAndNavigationSection
        if !DeviceWord.isMac { swipeLeftSection }
        if ChatSettingsPage.showsCameraSection(idiom: UIDevice.current.userInterfaceIdiom) {
            cameraSection
        }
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
            if !model.isOpenClaw {
                let fileChanges = Binding(get: { model.fileChanges }, set: { (value: FileChangesLook) in
                    Haptics.play(.selection)
                    model.fileChanges = value
                    ToolCallSettings.fileChanges = value
                    AppLog.note("settings", "File Changes set to \(value.rawValue)")
                })
                if DeviceWord.isMac {
                    HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                        SettingsRowLabel(title: "File Changes", systemImage: "doc.badge.ellipsis", subtitle: ChatRowNotes.showFileChanges)
                        Spacer(minLength: 16)
                        MacPopUp(label: "File Changes", selection: fileChanges, options: FileChangesLook.allCases) { $0.title }
                            .accessibilityIdentifier("settings.show-file-changes")
                            .hqMacSettingsControl()
                    }
                    .revealRow(ChatSettingsRows.showFileChanges, revealed)
                } else {
                    SettingsMenuRowFace(label: SettingsRowLabel(title: "File Changes", systemImage: "doc.badge.ellipsis"),
                                        value: model.fileChanges.title)
                    .overlay {
                        Menu {
                            Picker("File Changes", selection: fileChanges) {
                                ForEach(FileChangesLook.allCases) { Text($0.title).tag($0) }
                            }
                        } label: {
                            Color.clear.contentShape(Rectangle())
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
                    SettingsRowLabel(title: "Message Reactions", systemImage: "face.smiling", subtitle: notes ? ChatRowNotes.messageReactions : nil)
                }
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
                HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                    SettingsRowLabel(title: SettingsSearch.composerStyleLabel, systemImage: "text.bubble",
                                     subtitle: ChatRowNotes.composerStyle(mac: true))
                    Spacer(minLength: 16)
                    MacPopUp(label: SettingsSearch.composerStyleLabel, selection: composerStyle, options: ComposerStyle.allCases) { $0.title }
                        .accessibilityIdentifier("settings.composer-style")
                        .hqMacSettingsControl()
                }
                .revealRow(ChatSettingsRows.composerStyle, revealed)
            } else {
                SettingsMenuRowFace(label: SettingsRowLabel(title: SettingsSearch.composerStyleLabel, systemImage: "text.bubble"),
                                    value: model.composerStyle.title)
                .overlay {
                    Menu {
                        Picker(SettingsSearch.composerStyleLabel, selection: composerStyle) {
                            ForEach(ComposerStyle.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .accessibilityLabel(SettingsSearch.composerStyleLabel)
                    .accessibilityValue(model.composerStyle.title)
                    .accessibilityIdentifier("settings.composer-style")
                }
                .revealRow(ChatSettingsRows.composerStyle, revealed)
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
                HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                    SettingsRowLabel(title: SettingsSearch.openLinksInLabel, systemImage: "safari", subtitle: ChatRowNotes.openLinksIn)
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
                SettingsMenuRowFace(label: SettingsRowLabel(title: SettingsSearch.openLinksInLabel, systemImage: "safari"),
                                    value: model.linkChoice.title(installed: model.linkBrowsers))
                .overlay {
                    Menu {
                        Picker(SettingsSearch.openLinksInLabel, selection: linkChoice) {
                            ForEach(linkChoices, id: \.self) { Text($0.title(installed: model.linkBrowsers)).tag($0) }
                        }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .accessibilityLabel(SettingsSearch.openLinksInLabel)
                    .accessibilityValue(model.linkChoice.title(installed: model.linkBrowsers))
                    .accessibilityIdentifier("settings.open-links-in")
                }
                .revealRow(ChatSettingsRows.openLinksIn, revealed)
            }
        } header: { HQSectionLabel { Text("Toolbar & Navigation") } }
    }

    // MARK: 2b. Swipe Left in a Bot's Chat (iPhone and iPad)

    private var swipeLeftSection: some View {
        Section {
            ChatSwipeLeftPicker()
                .revealRow(ChatSettingsRows.swipeLeft, revealed)
        } header: {
            HQSectionLabel { Text(SettingsSearch.swipeLeftLabel) }
        } footer: {
            Text("Swiping in from the right edge of a bot's chat opens this. So does a tap on the small tab at that edge.")
        }
    }

    // MARK: 3. Sending & New Chats

    private var sendingAndNewChatsSection: some View {
        Section {
            let sendWhileBusy = Binding(get: { model.sendWhileBusy }, set: { (value: SendWhileBusy) in
                Haptics.play(.selection)
                model.sendWhileBusy = value
                SendWhileBusy.chosen = value
            })
            if DeviceWord.isMac {
                HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                    SettingsRowLabel(title: SettingsSearch.sendWhileBusyLabel, systemImage: "text.line.last.and.arrowtriangle.forward",
                                     subtitle: ChatRowNotes.sendWhileBusy(mac: true))
                    Spacer(minLength: 16)
                    MacPopUp(label: SettingsSearch.sendWhileBusyLabel, selection: sendWhileBusy, options: SendWhileBusy.allCases) { $0.title }
                        .accessibilityIdentifier("settings.send-while-busy")
                        .hqMacSettingsControl()
                }
                .revealRow(ChatSettingsRows.sendWhileBusy, revealed)
            } else {
                SettingsMenuRowFace(label: SettingsRowLabel(title: SettingsSearch.sendWhileBusyLabel, systemImage: "text.line.last.and.arrowtriangle.forward"),
                                    value: model.sendWhileBusy.title)
                .overlay {
                    Menu {
                        Picker(SettingsSearch.sendWhileBusyLabel, selection: sendWhileBusy) {
                            ForEach(SendWhileBusy.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .accessibilityLabel(SettingsSearch.sendWhileBusyLabel)
                    .accessibilityValue(model.sendWhileBusy.title)
                    .accessibilityIdentifier("settings.send-while-busy")
                }
                .revealRow(ChatSettingsRows.sendWhileBusy, revealed)
            }
            if !model.isOpenClaw {
                Toggle(isOn: Binding(get: { model.newChatAsksProject }, set: { on in
                    model.newChatAsksProject = on
                    NewChatProjectChoice.isOn = on
                })) {
                    SettingsRowLabel(title: "New Chat Asks for a Project", systemImage: "folder", subtitle: notes ? ChatRowNotes.newChatAsksProject : nil)
                }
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
                HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                    SettingsRowLabel(title: "⌘N Opens", systemImage: "command",
                                     subtitle: ChatRowNotes.newChatMode(botChat: model.newChatKeyMode == .botChat))
                    Spacer(minLength: 16)
                    MacPopUp(label: "⌘N Opens", selection: Binding(get: { model.newChatKeyMode }, set: { mode in
                        NewChatKeyBot.mode = mode
                        model.newChatKeyMode = mode
                    }), options: NewChatKeyBot.Mode.allCases) { $0.title }
                        .accessibilityIdentifier("settings.new-chat-mode")
                        .hqMacSettingsControl()
                }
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

    private var startupAndModelsSection: some View {
        Section {
            if includeAppStartup {
                // [start-page] The Mac opens on a new chat; off, the last chat reopens as the switch under it says.
                if DeviceWord.isMac {
                    Toggle(isOn: Binding(get: { model.launchStartPage }, set: { on in
                        Haptics.play(.selection)
                        model.launchStartPage = on
                        LaunchStartPage.chosen = on
                    })) {
                        SettingsRowLabel(title: "Open on a New Chat", systemImage: "square.and.pencil",
                                         subtitle: "The app opens ready for a message. Off, it reopens the last chat if the switch below is on.")
                    }
                    .accessibilityIdentifier("settings.launch-start-page")
                }
                if model.configStore != nil {
                    Toggle(isOn: Binding(get: { model.resumeLastSession }, set: { model.setResumeLastSession($0) })) {
                        SettingsRowLabel(title: "Reopen Last Chat on Launch", systemImage: "arrow.counterclockwise", subtitle: notes ? ChatRowNotes.resumeLastChat : nil)
                    }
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
                HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                    SettingsRowLabel(
                        title: "Share Menu",
                        systemImage: "square.and.arrow.up",
                        subtitle: "To send files, links and text to a bot from other apps' Share menus, switch on HQ in System Settings › General › Login Items & Extensions › Sharing."
                    )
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
                HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                    SettingsRowLabel(
                        title: "Sync with Hermes Desktop",
                        systemImage: "arrow.triangle.2.circlepath",
                        subtitle: model.desktopSyncFolder.map {
                            "Syncing model lists and favorites with \($0) (and to your other HQ devices)."
                        } ?? "Choose your ~/.hermes folder to sync model lists and favorites with Hermes Desktop on this Mac. Hermes Cloud and Webapp gateways sync automatically."
                    )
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

/// [swipe-left] Settings › Chat › Swipe Left in a Bot's Chat: a row of small pictures of what the swipe brings in.
struct ChatSwipeLeftPicker: View {
    @State private var chosen = ChatSwipeLeft.chosen

    var body: some View {
        HStack(alignment: .top, spacing: dp(6)) {
            ForEach(ChatSwipeLeft.allCases) { option in
                tile(option)
            }
        }
        .hqRowPadding(6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.swipe-left")
        .onReceive(NotificationCenter.default.publisher(for: ChatSwipeLeft.didChange)) { _ in chosen = ChatSwipeLeft.chosen }
    }

    private func tile(_ option: ChatSwipeLeft) -> some View {
        let selected = option == chosen
        return Button {
            Haptics.play(.selection)
            chosen = option
            ChatSwipeLeft.chosen = option
        } label: {
            VStack(spacing: dp(6)) {
                ChatSwipeLeftPicture(option: option)
                    .frame(height: dp(46))
                    .overlay(
                        RoundedRectangle(cornerRadius: dp(10), style: .continuous)
                            .strokeBorder(selected ? Color.hqTint : Color.hqStroke, lineWidth: selected ? dp(2) : HQShape.hairline)
                    )
                Text(option.title)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(Font.hq(.body))
                    .foregroundStyle(selected ? Color.hqTint : Color.hqLabel3)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)   // several buttons in one List row: each takes its own taps
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityValue(selected ? "Selected" : "")
        .accessibilityIdentifier("settings.swipe-left.\(option.rawValue)")
    }
}

/// A tiny chat with what slides in over its right side.
private struct ChatSwipeLeftPicture: View {
    let option: ChatSwipeLeft

    var body: some View {
        GeometryReader { box in
            let w = box.size.width, h = box.size.height
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqGroupedCard)
                // The chat underneath: two bot lines and one of yours.
                VStack(alignment: .leading, spacing: dp(4)) {
                    line(w * (option == .off ? 0.5 : 0.3), Color.hqLabel3)
                    HStack { Spacer(minLength: 0); line(w * 0.28, Color.hqTint.opacity(0.68)) }
                        .frame(width: option == .off ? w * 0.8 : w * 0.42)
                    line(w * (option == .off ? 0.4 : 0.24), Color.hqLabel3)
                }
                .padding(.leading, dp(6))
                if option != .off {
                    panel(w: w, h: h)
                        .frame(width: w * 0.5, height: h - dp(6))
                        .offset(x: w * 0.5 - dp(3))
                }
            }
        }
    }

    private func line(_ width: CGFloat, _ color: Color) -> some View {
        Capsule().fill(color).frame(width: width, height: dp(3.5))
    }

    @ViewBuilder private func panel(w: CGFloat, h: CGFloat) -> some View {
        let card = RoundedRectangle(cornerRadius: dp(8), style: .continuous)
        ZStack(alignment: .topLeading) {
            card.fill(Color.hqLabel.opacity(0.08))
                .overlay(card.strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline))
            switch option {
            case .chats:
                VStack(alignment: .leading, spacing: dp(4)) {
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: dp(2)) {
                            Circle().fill(i == 0 ? Color.hqTint : .clear).frame(width: dp(3), height: dp(3))
                            line(w * (i == 0 ? 0.26 : 0.2), Color.hqLabel2.opacity(0.68))
                        }
                    }
                }
                .padding(dp(6))
            case .threads:
                HStack(alignment: .top, spacing: dp(4)) {
                    Capsule().fill(Color.hqTint.opacity(0.68)).frame(width: dp(2), height: h * 0.55)
                    VStack(alignment: .leading, spacing: dp(4)) {
                        line(w * 0.22, Color.hqLabel2.opacity(0.68))
                        line(w * 0.16, Color.hqLabel3)
                        line(w * 0.2, Color.hqLabel2.opacity(0.68))
                    }
                }
                .padding(dp(6))
            case .sideQuestion:
                VStack(alignment: .trailing, spacing: dp(4)) {
                    Text("?").font(Font.hq(.caption2, weight: .bold)).foregroundStyle(Color.hqTint)
                        .frame(width: dp(14), height: dp(12))
                        .background(Capsule().fill(Color.hqTint.opacity(0.18)))
                    line(w * 0.24, Color.hqLabel2.opacity(0.68))
                    line(w * 0.18, Color.hqLabel3)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(dp(6))
            case .browser:
                VStack(spacing: dp(4)) {
                    Capsule().fill(Color.hqLabel3).frame(height: dp(4))
                    RoundedRectangle(cornerRadius: dp(4), style: .continuous).fill(Color.hqLabel3.opacity(0.56))
                }
                .padding(dp(6))
            case .off:
                EmptyView()
            }
        }
    }
}
