// [compact-composer] Settings › Chat › Message Bar (Compact default vs. Classic fallback): single-row Grok-style pill,
// deduplicated + sheet with 4 unique tiles and hero Model card, in-sheet Model push, and live switching.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct ComposerStyleTests {
    private func resetStyle() -> (saved: Any?, override: ComposerStyle?) {
        let saved = UserDefaults.standard.object(forKey: ComposerStyle.key)
        let override = ComposerStyle.debugOverride
        ComposerStyle.debugOverride = nil
        UserDefaults.standard.removeObject(forKey: ComposerStyle.key)
        return (saved, override)
    }

    private func restoreStyle(_ prior: (saved: Any?, override: ComposerStyle?)) {
        ComposerStyle.debugOverride = prior.override
        if let saved = prior.saved {
            UserDefaults.standard.set(saved, forKey: ComposerStyle.key)
        } else {
            UserDefaults.standard.removeObject(forKey: ComposerStyle.key)
        }
    }

    @Test func compactIsTheDefaultAndSwitchesToClassicWithNotification() {
        let prior = resetStyle()
        defer { restoreStyle(prior) }

        #expect(ComposerStyle.chosen == .compact)
        #expect(ComposerStyle.isCompact)

        UserDefaults.standard.set("invalid", forKey: ComposerStyle.key)
        #expect(ComposerStyle.chosen == .compact)

        var notifications = 0
        let token = NotificationCenter.default.addObserver(forName: ComposerStyle.didChange, object: nil, queue: .main) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        ComposerStyle.chosen = .classic
        #expect(ComposerStyle.chosen == .classic)
        #expect(!ComposerStyle.isCompact)
        #expect(notifications == 1)

        ComposerStyle.chosen = .compact
        #expect(ComposerStyle.isCompact)
        #expect(notifications == 2)
    }

    @Test func settingSyncsAcrossDevicesAndIsSearchable() {
        #expect(SyncedSettingKeys.settings.contains(ComposerStyle.key))
        #expect(ChatSettingsRows.contains(ChatSettingsRows.composerStyle))
        let entry = SettingsSearch.appRows.first { $0.id == "app:composer-style" }
        #expect(entry?.label == SettingsSearch.composerStyleLabel)
        #expect(entry?.target == .root(ChatSettingsRows.composerStyle))
    }

    @Test func compactBarIsSingleRowWithoutCommandsOrModelChipAndClassicRestoresBoth() {
        let prior = resetStyle()
        defer { restoreStyle(prior) }

        let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 390, height: 120))
        let plus = ComposerPlusButton()
        composer.leadingAccessories = [plus]
        composer.showsCommands = true
        composer.micAvailable = true
        composer.talkAvailable = true
        composer.onDictate = {}
        composer.modelChipTitle = { ModelChip.Title(name: "Opus 5.5", effort: "High") }
        composer.layoutIfNeeded()

        let compactHeight = composer.intrinsicContentSize.height
        #expect(abs(compactHeight - composer.minFieldHeight) < 0.5, "Compact bar uses its single-row pill height at rest (\(compactHeight) vs \(composer.minFieldHeight))")
        #expect(compactHeight > ChatMetrics.control, "Compact pill leaves vertical breathing room around its controls (\(compactHeight))")
        composer.frame = CGRect(x: 0, y: 0, width: 390, height: compactHeight)
        composer.layoutIfNeeded()
        #expect(abs(plus.center.y - compactHeight / 2) < 0.5, "+ stays vertically centred inside the taller Compact pill")
        #expect(abs(composer.primaryView.center.y - compactHeight / 2) < 0.5, "Primary button stays vertically centred inside the taller Compact pill")
        #expect(abs(composer.micCenter.y - compactHeight / 2) < 0.5, "Mic stays vertically centred inside the taller Compact pill")
        #expect(composer.commandsButton.isHidden, "Compact bar moves ☰ Commands into +")
        #expect(composer.modelChip.isHidden, "Compact bar moves the model pill into +")
        #expect(!plus.isHidden)

        // Typing in Compact keeps the Dictate button beside Send.
        composer.text = "Hello"
        composer.layoutIfNeeded()
        #expect(!composer.dictateButton.isHidden, "Compact bar keeps Dictate beside Send while typing")
        composer.text = ""
        composer.layoutIfNeeded()

        // Switching to Classic restores the two-row bar, ☰ Commands, and the centered Model pill live.
        ComposerStyle.chosen = .classic
        composer.layoutIfNeeded()
        let classicHeight = composer.intrinsicContentSize.height
        #expect(classicHeight > compactHeight + 20, "Classic bar restores two-row height (\(classicHeight) vs \(compactHeight))")
        #expect(!composer.commandsButton.isHidden, "Classic bar shows ☰ Commands")
        #expect(!composer.modelChip.isHidden, "Classic bar shows the model chip")
    }

    @Test func plusMenuDeduplicatesVoiceInCompactAndPreservesClassicOrder() {
        let menu = ComposerPlusMenu()
        menu.register(.pickers) {
            [ComposerPlusMenu.pickers(count: 0, camera: {}, photos: {}, files: {}, hasCamera: true)]
        }
        menu.register(.memo) {
            let item = UIAction(title: "Voice Memo") { _ in }
            item.accessibilityIdentifier = "composer.plus.memo"
            return [item]
        }
        menu.register(.talk) {
            let item = UIAction(title: "Talk with Hermes") { _ in }
            item.accessibilityIdentifier = "composer.plus.talk"
            return [item]
        }
        menu.register(.link) {
            let item = UIAction(title: "Link…") { _ in }
            item.accessibilityIdentifier = "composer.plus.link"
            return [item]
        }
        menu.register(.commands) {
            let item = UIAction(title: "Commands") { _ in }
            item.accessibilityIdentifier = "composer.plus.commands"
            return [item]
        }

        func flatIDs(_ elements: [UIMenuElement]) -> [String] {
            elements.flatMap { element -> [String] in
                if let group = element as? UIMenu { return flatIDs(group.children) }
                if let action = element as? UIAction { return [action.accessibilityIdentifier ?? ""] }
                return []
            }
        }

        let compact = menu.makeSheetParts(compact: true)
        let compactTileIDs = flatIDs(compact.tiles)
        #expect(compactTileIDs == ["composer.plus.camera", "composer.plus.photos", "composer.plus.files", "composer.plus.link", "composer.plus.commands"])
        #expect(!compactTileIDs.contains("composer.plus.memo"))
        #expect(!compactTileIDs.contains("composer.plus.talk"))
        #expect(flatIDs(compact.rows).isEmpty)

        let classic = menu.makeSheetParts(compact: false)
        let classicTileIDs = flatIDs(classic.tiles)
        #expect(classicTileIDs == ["composer.plus.camera", "composer.plus.photos", "composer.plus.files", "composer.plus.memo", "composer.plus.talk"])
        #expect(flatIDs(classic.rows) == ["composer.plus.link"])
    }

    @Test func modelCardFormatsSubtitlesAndOfflineState() {
        let online = ComposerModelCard(name: "Opus 5.5", provider: "Anthropic", thinkingLabel: "High",
                                       fastOn: true, yoloOn: true, contextSummary: "18% context",
                                       weeklySummary: "62% left", headRaw: nil, profile: "default", offline: false)
        #expect(online.subtitleText == "Anthropic · 18% context · 62% left")
        #expect(online.spokenLabel == "Model, Opus 5.5, High, Fast, YOLO")

        var offline = online
        offline.offline = true
        #expect(offline.subtitleText == "Offline")
        #expect(offline.spokenLabel.contains("Offline"))
    }

    @Test func modelCardPushesInsidePlusSheetNavigationWithBackAndRefreshesOnPop() async throws {
        let prior = resetStyle()
        defer { restoreStyle(prior) }

        let presenter = UIViewController()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let initialCard = ComposerModelCard(name: "Opus 5.5", provider: "Anthropic", thinkingLabel: "High",
                                            fastOn: false, yoloOn: false, contextSummary: "18% context",
                                            weeklySummary: "62% left", headRaw: nil, profile: "default", offline: false)
        let updatedCard = ComposerModelCard(name: "Sonnet 5", provider: "Anthropic", thinkingLabel: "Medium",
                                            fastOn: true, yoloOn: false, contextSummary: "18% context",
                                            weeklySummary: "62% left", headRaw: nil, profile: "default", offline: false)
        var currentCard = initialCard

        let context = ComposerContextSheet(tiles: [], rows: [], canAttach: false, compact: true, modelCard: initialCard) { _ in }
        context.bridge.modelCardProvider = { currentCard }
        let navigation = ComposerContextNavigation(context: context)

        var closedCount = 0
        context.bridge.onModel = { [weak navigation] in
            guard let navigation else { return }
            let actions = ModelPanelActions(
                state: { ModelPanelModel.debugSample },
                pick: { _ in },
                setEffort: { _ in },
                setFast: { _ in },
                setApprovalMode: { _ in },
                setYolo: { _ in },
                loadApprovals: {},
                openAll: {},
                allModels: { nil },
                closed: { _ in closedCount += 1 }
            )
            if let built = ModelPanelView.makeEmbeddedSheet(from: nil, face: (nil, "default"), actions: actions, onBack: { [weak navigation] in
                navigation?.popViewController(animated: true)
            }) {
                navigation.pushViewController(built.sheet, animated: true)
            }
        }

        presenter.present(navigation, animated: false)
        try await Task.sleep(for: .milliseconds(500))

        context.bridge.openModel()
        try await Task.sleep(for: .milliseconds(500))

        #expect(navigation.viewControllers.count == 2)
        let pushed = try #require(navigation.topViewController as? ModelCardSheet)
        #expect(navigation.sheetPresentationController?.selectedDetentIdentifier?.rawValue == "model-fit")

        func allButtons(in view: UIView) -> [UIButton] {
            ((view as? UIButton).map { [$0] } ?? []) + view.subviews.flatMap { allButtons(in: $0) }
        }
        let back = try #require(allButtons(in: pushed.view).first { $0.accessibilityIdentifier == "model.panel.back" })
        #expect(back.accessibilityLabel == "Back")

        // Simulate a model change before popping back to +; the card refreshes automatically.
        currentCard = updatedCard
        back.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(500))

        #expect(navigation.topViewController === context)
        #expect(navigation.sheetPresentationController?.selectedDetentIdentifier?.rawValue == "context-fit")
        #expect(context.bridge.modelCard == updatedCard)
        #expect(closedCount == 1)
    }
}
