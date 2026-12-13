import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct SendWhileBusyTests {
    @Test func autoInvitationIsLocalAndOnlyForTheOldImplicitDefault() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        SendWhileBusy.prepareForLaunch(returningUser: false, defaults: defaults)
        #expect(!SendWhileBusy.canInviteToAuto(in: defaults))
        defaults.removePersistentDomain(forName: name)
        SendWhileBusy.prepareForLaunch(returningUser: true, defaults: defaults)
        #expect(SendWhileBusy.canInviteToAuto(in: defaults))
        for mode in SendWhileBusy.allCases {
            defaults.set(mode.rawValue, forKey: SendWhileBusy.key)
            #expect(!SendWhileBusy.canInviteToAuto(in: defaults))
        }
        defaults.removeObject(forKey: SendWhileBusy.key)
        defaults.set(false, forKey: InAppTips.key)
        #expect(!SendWhileBusy.canInviteToAuto(in: defaults))
        defaults.set(true, forKey: InAppTips.key)
        #expect(SendWhileBusy.canInviteToAuto(in: defaults))
        defaults.set(true, forKey: SendWhileBusy.autoTipSeenKey)
        SendWhileBusy.prepareForLaunch(returningUser: true, defaults: defaults)
        #expect(!SendWhileBusy.canInviteToAuto(in: defaults))
        #expect(!SyncedSettingKeys.settings.contains(SendWhileBusy.autoTipSeenKey))
        #expect(SendWhileBusy.chosen(in: defaults) == .steer)
    }

    enum TipAction: CaseIterable { case dismiss, enableAndUndo, syncBeforeEnable, syncBeforeUndo, existingNotice }

    @Test(arguments: TipAction.allCases)
    func busyFollowUpInvitesOnceAndOnlyChangesFutureSendsOnRequest(_ choice: TipAction) async throws {
        let defaults = UserDefaults.standard
        let keys = [SendWhileBusy.key, SendWhileBusy.key + ".installDefault", SendWhileBusy.autoTipSeenKey, InAppTips.key]
        let previous = keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in previous { defaults.set(value, forKey: key) } }
        for key in keys { defaults.removeObject(forKey: key) }
        SendWhileBusy.prepareForLaunch(returningUser: true)

        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let live = h.make()
        #expect(await h.open())
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": return ["status": "streaming"]
            case "session.redirect": return ["status": "redirected"]
            default: return [:]
            }
        }
        let screen = ChatViewController(session: live)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let notice = try #require(screen.view.subviews.compactMap { $0 as? ChatNoticeToast }.first)
        func submit(_ text: String) {
            screen.composer.text = text
            screen.composer.submit()
        }
        submit("Compare the trails")
        await h.emit([h.event("message.start"), h.event("message.delta", ["text": "Checking the maps"])])
        #expect(!notice.isShowing && SendWhileBusy.canInviteToAuto())

        screen.composer.text = "Include distances"
        let modes = try #require(screen.composer.sendOptionsMenu()?.children as? [UIAction])
        let steer = try #require(modes.first { $0.accessibilityIdentifier == "composer.send.steer" })
        steer.performWithSender(nil, target: nil)
        await live.typedSteerChain?.value
        #expect(!notice.isShowing && SendWhileBusy.canInviteToAuto())

        if choice == .existingNotice {
            screen.showNotice("Checking the connection", duration: nil, spinner: true)
            submit("Include walking times")
            await live.typedSteerChain?.value
            await Task.yield()
            #expect(notice.accessibilityLabel == "Checking the connection")
            #expect(SendWhileBusy.canInviteToAuto())
            return
        }
        submit("Include walking times")
        #expect(await waitUntil { notice.isShowing })
        #expect(notice.accessibilityLabel == "Keep chatting while Hermes works.")
        #expect(SendWhileBusy.chosen == .steer && !SendWhileBusy.canInviteToAuto())
        if choice == .dismiss {
            #expect(notice.accessibilityPerformEscape())
            #expect(!notice.isShowing && SendWhileBusy.chosen == .steer)
            #expect(!SendWhileBusy.canInviteToAuto())
            return
        }
        func action(in view: UIView) -> UIButton? {
            if view.accessibilityIdentifier == "chat.notice.action" { return view as? UIButton }
            for child in view.subviews { if let found = action(in: child) { return found } }
            return nil
        }
        let button = try #require(action(in: notice))
        #expect(button.configuration?.title == "Turn On Auto")
        if choice == .syncBeforeEnable {
            defaults.set("steer", forKey: SendWhileBusy.key)
            button.sendActions(for: .primaryActionTriggered)
            #expect(defaults.string(forKey: SendWhileBusy.key) == "steer")
            #expect(!notice.isShowing)
            return
        }
        button.sendActions(for: .primaryActionTriggered)
        #expect(screen.composer.sendMode == .auto)
        #expect(button.configuration?.title == "Undo")
        #expect(h.client.calls("session.redirect").count == 2)
        if choice == .syncBeforeUndo {
            defaults.set("queue", forKey: SendWhileBusy.key)
            button.sendActions(for: .primaryActionTriggered)
            #expect(screen.composer.sendMode == .queue)
            return
        }
        button.sendActions(for: .primaryActionTriggered)
        #expect(screen.composer.sendMode == .steer && defaults.object(forKey: SendWhileBusy.key) == nil)
        submit("List shorter walks first")
        await live.typedSteerChain?.value
        #expect(!notice.isShowing && !SendWhileBusy.canInviteToAuto())
    }

    @Test func migrationKeepsAnExistingImplicitSteerAndNewUsersKeepAutoAcrossLaunches() throws {
        for returning in [false, true] {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let expected: SendWhileBusy = returning ? .steer : .auto
            SendWhileBusy.prepareForLaunch(returningUser: returning, defaults: defaults)
            #expect(SendWhileBusy.chosen(in: defaults) == expected)
            #expect(defaults.object(forKey: SendWhileBusy.key) == nil)
            SendWhileBusy.prepareForLaunch(returningUser: !returning, defaults: defaults)
            #expect(SendWhileBusy.chosen(in: defaults) == expected)
            defaults.set("nonsense", forKey: SendWhileBusy.key)
            #expect(SendWhileBusy.chosen(in: defaults) == expected)
        }
    }

    @Test func savedAndSyncedChoicesBeatTheInstallDefault() throws {
        for mode in SendWhileBusy.allCases {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            defaults.set(mode.rawValue, forKey: SendWhileBusy.key)
            SendWhileBusy.prepareForLaunch(returningUser: true, defaults: defaults)
            #expect(SendWhileBusy.chosen(in: defaults) == mode)
            defaults.set("auto", forKey: SendWhileBusy.key)
            #expect(SendWhileBusy.chosen(in: defaults) == .auto)
        }
    }

    @Test func tapAndKeyboardResolveAllThreeModes() {
        #expect(SendWhileBusy.allCases.map(\.title) == ["Auto", "Steer", "Queue"])
        for chosen in SendWhileBusy.allCases {
            #expect(SendWhileBusy.mode(chosen: chosen) == chosen)
            #expect(SendWhileBusy.mode(command: true, chosen: chosen) == (chosen == .queue ? .steer : .queue))
            for picked in SendWhileBusy.allCases {
                #expect(SendWhileBusy.mode(picked: picked, command: true, chosen: chosen) == picked)
                #expect(SendWhileBusy.queues(picked: picked, chosen: chosen) == (picked == .queue))
            }
        }
    }

    @Test func settingsExplainOnlyTheAvailableChoicesBeforeSelection() {
        let modes = SendWhileBusy.options(running: true, allowAuto: true)
        #expect(modes.map(\.pickerTitle) == ["Auto (recommended)", "Steer", "Queue"])
        #expect(modes.map(\.symbol) == ["sparkles", "arrow.turn.down.right", "clock"])
        #expect(modes.map(\.explanation) == [
            "Hermes can give longer tasks to a helper while you keep chatting.",
            "Add a detail or correction to guide the current reply.",
            "Send your message separately after the current reply finishes."
        ])
        let openClaw = SendWhileBusy.options(running: true, allowAuto: false)
        #expect(openClaw == [.steer, .queue])
        for saved in modes {
            #expect(openClaw.filter { $0 == saved.available(allowAuto: false) }.count == 1)
        }
        #expect(ChatRowNotes.sendOverride(mac: false).contains("Touch and hold Send"))
        #expect(ChatRowNotes.sendOverride(mac: true).contains("⌘Return"))
    }

    @Test func menuAndKeyboardOverridesApplyToOneSendOnly() throws {
        let key = SendWhileBusy.key
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        let composer = ComposerView(frame: .zero)
        composer.offersAuto = true
        var delivered: [SendWhileBusy] = []
        composer.onSend = { [weak composer] _ in
            if let composer { delivered.append(composer.sendMode) }
        }
        for choice in SendWhileBusy.allCases {
            SendWhileBusy.chosen = choice
            for busy in [false, true] {
                composer.isRunning = busy
                let expected: [SendWhileBusy] = busy ? [.auto, .steer, .queue] : [.auto, .steer]
                for mode in expected {
                    composer.text = "example"
                    let actions = try #require(composer.sendOptionsMenu()?.children as? [UIAction])
                    #expect(actions.map(\.accessibilityLabel) == expected.map { Optional($0.title) })
                    let action = try #require(actions.first { $0.accessibilityIdentifier == "composer.send." + mode.rawValue })
                    action.performWithSender(nil, target: nil)
                    #expect(delivered.last == mode)
                    #expect(composer.sendMode == choice && SendWhileBusy.chosen == choice)
                }
                composer.text = "alternate"
                composer.hardwareSend()
                #expect(delivered.last == (choice == .queue ? .steer : .queue))
                composer.text = "default"
                composer.submit()
                #expect(delivered.last == choice)
            }
        }
        #expect(delivered.count == 27)
    }

    @Test func unsupportedChatsAndAttachmentsKeepTheirExistingChoices() {
        #expect(SendWhileBusy.auto.available(allowAuto: false) == .steer)
        let composer = ComposerView(frame: .zero)
        composer.text = "question"
        #expect(composer.sendOptionsMenu() == nil)
        composer.isRunning = true
        #expect(composer.sendOptionsMenu()?.children.count == 2)
        composer.offersAuto = true
        composer.attachmentCount = 1
        #expect(composer.sendOptionsMenu() == nil)
        composer.attachmentCount = 0
        composer.text = "  /help"
        #expect(composer.sendOptionsMenu() == nil)
        composer.text = "/folder/item"
        #expect(composer.sendOptionsMenu()?.children.count == 3)
        composer.offersSteerQueue = false
        #expect(composer.sendOptionsMenu() == nil)
    }

    @Test func itFollowsTheOwnerToTheirOtherDevicesAndCanBeFound() {
        #expect(SyncedSettingKeys.settings.contains(SendWhileBusy.key))
        let entry = SettingsSearch.appRows.first { $0.id == "app:send-while-busy" }
        #expect(entry?.label == "Send While Replying")
        #expect(entry?.target == .root(ChatSettingsRows.sendWhileBusy))
        for query in ["auto", "follow up", "background work", "steer", "queue", "helper", "guide the current reply", "send separately"] {
            let matches = SettingsSearch.results(query, in: SettingsSearch.appRows).filter { $0.id == entry?.id }
            #expect(matches.count == 1)
        }
        let openClaw = SettingsSearch.appRows(for: .openClaw)
        for query in ["auto", "helper", "background work"] {
            #expect(!SettingsSearch.results(query, in: openClaw).contains { $0.id == entry?.id })
        }
        for query in ["correction", "separately"] {
            #expect(SettingsSearch.results(query, in: openClaw).contains { $0.id == entry?.id })
        }
    }
}
