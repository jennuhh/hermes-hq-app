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

    @Test func favoriteLabelsDisambiguateDuplicateNamesAndFollowVisibilityRules() {
        let opusStd = ModelChoice(id: "claude-opus-5-5", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic")
        let opus1M = ModelChoice(id: "claude-opus-5-5[1m]", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic")
        let sonnetDirect = ModelChoice(id: "claude-sonnet-5", name: "Sonnet 5", provider: "anthropic", providerName: "Anthropic")
        let sonnetOR = ModelChoice(id: "anthropic/claude-sonnet-5", name: "Sonnet 5", provider: "openrouter", providerName: "OpenRouter")
        let gpt = ModelChoice(id: "gpt-5.4", name: "GPT-5.4", provider: "openai", providerName: "OpenAI")

        let rows = [
            ModelPanelState.Row(model: opusStd, name: "Opus 5.5", tag: nil, provider: "Anthropic", current: true),
            ModelPanelState.Row(model: opus1M, name: "Opus 5.5", tag: "1M", provider: "Anthropic", current: false),
            ModelPanelState.Row(model: sonnetDirect, name: "Sonnet 5", tag: nil, provider: "Anthropic", current: false),
            ModelPanelState.Row(model: sonnetOR, name: "Sonnet 5", tag: nil, provider: "OpenRouter", current: false),
            ModelPanelState.Row(model: gpt, name: "GPT-5.4", tag: "400K", provider: "OpenAI", current: false),
        ]
        let favorites = ComposerModelCard.makeFavorites(from: rows)
        #expect(favorites.map(\.label) == [
            "Opus 5.5",
            "Opus 5.5 1M",
            "Sonnet 5 · Anthropic",
            "Sonnet 5 · OpenRouter",
            "GPT-5.4",
        ])

        var card = ComposerModelCard(name: "Opus 5.5", provider: "Anthropic", thinkingLabel: "High",
                                     fastOn: false, yoloOn: true, contextSummary: "18% context",
                                     weeklySummary: "62% left", headRaw: nil, profile: "default", offline: false,
                                     favorites: [])
        #expect(!card.showsFavoriteStrip, "Zero favorites hides the strip")

        card.favorites = [favorites[0]]
        #expect(!card.showsFavoriteStrip, "Single active favorite hides the strip")

        card.favorites = [favorites[4]]
        #expect(card.showsFavoriteStrip, "Single inactive favorite still offers a 1-tap switch back")

        card.favorites = [favorites[0], favorites[4]]
        #expect(card.showsFavoriteStrip, "Two or more favorites show the strip")
        #expect(card.compactStatusSummary == "Opus 5.5 · High · YOLO")

        card.offline = true
        #expect(!card.showsFavoriteStrip, "Offline hides the favorite switch strip")
    }

    @Test func selectingFavoritePillTriggersSwitchAndAutoDismisses() async throws {
        let prior = resetStyle()
        defer { restoreStyle(prior) }

        let presenter = UIViewController()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let opus = ModelChoice(id: "claude-opus-5-5", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic")
        let sonnet = ModelChoice(id: "claude-sonnet-5", name: "Sonnet 5", provider: "anthropic", providerName: "Anthropic")
        let favOpus = ComposerModelCard.Favorite(model: opus, label: "Opus 5.5", provider: "Anthropic", current: true)
        let favSonnet = ComposerModelCard.Favorite(model: sonnet, label: "Sonnet 5", provider: "Anthropic", current: false)

        let card = ComposerModelCard(name: "Opus 5.5", provider: "Anthropic", thinkingLabel: "High",
                                     fastOn: false, yoloOn: false, contextSummary: nil, weeklySummary: nil,
                                     headRaw: nil, profile: "default", offline: false,
                                     favorites: [favOpus, favSonnet])
        let context = ComposerContextSheet(tiles: [], rows: [], canAttach: false, compact: true, modelCard: card) { _ in }
        var picked: [ModelChoice] = []
        context.bridge.onSelectFavorite = { picked.append($0) }
        let navigation = ComposerContextNavigation(context: context)

        func waitUntilDismissed(_ presenter: UIViewController) async throws {
            for _ in 0..<40 {
                if presenter.presentedViewController == nil { return }
                try await Task.sleep(for: .milliseconds(50))
            }
        }

        presenter.present(navigation, animated: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(presenter.presentedViewController === navigation)

        context.bridge.selectFavorite(favSonnet)
        // A rapid second tap while confirming is ignored.
        context.bridge.selectFavorite(favOpus)
        #expect(context.bridge.selectingModelKey == favSonnet.id)
        #expect(picked == [sonnet])

        try await waitUntilDismissed(presenter)
        #expect(presenter.presentedViewController == nil, "Selecting a favorite auto-dismisses the + sheet")

        // Selecting the already-active favorite dismisses without firing a redundant switch RPC.
        let context2 = ComposerContextSheet(tiles: [], rows: [], canAttach: false, compact: true, modelCard: card) { _ in }
        var pickedAgain = 0
        context2.bridge.onSelectFavorite = { _ in pickedAgain += 1 }
        let nav2 = ComposerContextNavigation(context: context2)
        presenter.present(nav2, animated: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(presenter.presentedViewController === nav2)
        context2.bridge.selectFavorite(favOpus)
        try await waitUntilDismissed(presenter)
        #expect(pickedAgain == 0)
        #expect(presenter.presentedViewController == nil)
    }

    @Test func macPlusMenuExposesTopLevelFavoritesWithOverflowSubmenu() throws {
        func makeFav(_ i: Int, current: Bool = false) -> ComposerModelCard.Favorite {
            let choice = ModelChoice(id: "model-\(i)", name: "Model \(i)", provider: "anthropic", providerName: "Anthropic")
            return ComposerModelCard.Favorite(model: choice, label: "Model \(i)", provider: "Anthropic", current: current)
        }

        let noFavCard = ComposerModelCard(name: "Opus 5.5", provider: "Anthropic", thinkingLabel: "High",
                                          fastOn: false, yoloOn: false, contextSummary: nil, weeklySummary: nil,
                                          headRaw: nil, profile: "default", offline: false, favorites: [])
        let emptyItems = ComposerPlusMenu.macModelMenuItems(card: noFavCard, pick: { _ in }, openPanel: {})
        #expect(emptyItems.count == 1)
        #expect((emptyItems.first as? UIAction)?.title == "Opus 5.5")

        let eightFavs = (1...8).map { makeFav($0, current: $0 == 8) }
        let manyCard = ComposerModelCard(name: "Model 8", provider: "Anthropic", thinkingLabel: "Medium",
                                         fastOn: true, yoloOn: false, contextSummary: nil, weeklySummary: nil,
                                         headRaw: nil, profile: "default", offline: false, favorites: eightFavs)
        let items = ComposerPlusMenu.macModelMenuItems(card: manyCard, inlineLimit: 6, pick: { _ in }, openPanel: {})
        #expect(items.count == 2)
        let favGroup = try #require(items[0] as? UIMenu)
        #expect(favGroup.title == "Favorite Models")
        let topActions = favGroup.children.compactMap { $0 as? UIAction }
        #expect(topActions.count == 6)
        #expect(topActions.contains { $0.title == "Model 8" && $0.state == .on }, "Active favorite stays visible at top level")
        let overflowMenu = try #require(favGroup.children.compactMap { $0 as? UIMenu }.first)
        #expect(overflowMenu.title == "More Favorites")
        #expect(overflowMenu.children.count == 2)

        let allRow = try #require(items[1] as? UIAction)
        #expect(allRow.title == "All Models & Thinking…")
        #expect(allRow.subtitle == "Model 8 · Medium · Fast")
    }

    @Test func everyHermesProviderResolvesAndRendersAVectorLogo() {
        for slug in ModelNames.hermesProviderNames.keys where slug != "custom" {
            let brand = ProviderBrand.resolve(provider: slug)
            #expect(brand != .custom, "Expected a dedicated logo for Hermes provider '\(slug)'")
            let lightImg = ProviderLogo.image(provider: slug, size: 14, dark: false)
            let darkImg = ProviderLogo.image(provider: slug, size: 14, dark: true)
            #expect(lightImg.size == CGSize(width: 14, height: 14))
            #expect(darkImg.size == CGSize(width: 14, height: 14))
        }
        // Fallback inference when provider slug is empty.
        #expect(ProviderBrand.resolve(provider: "", modelId: "claude-opus-5-5") == .anthropic)
        #expect(ProviderBrand.resolve(provider: "", modelId: "gpt-5.4") == .openai)
        #expect(ProviderBrand.resolve(provider: "", modelId: "gemini-3-pro") == .google)
        #expect(ProviderBrand.resolve(provider: "", modelId: "grok-4") == .xai)
        #expect(ProviderBrand.resolve(provider: "custom", modelId: "my-local-model") == .custom)
    }

    @Test func titleViewDrawsProviderLogoUnderBotNameAndTopMenuCombinesFavoritesModelAndInfo() throws {
        let title = ChatTitleView()
        title.title = "Hermes"
        title.subtitleModel = ChatModelBadge(providerSlug: "anthropic", modelId: "claude-opus-5-5", name: "Opus 5.5")
        #expect(title.subtitleHasAttachment, "Model subtitle draws the vector provider logo inline")
        #expect(title.shownSubtitleText?.contains("Opus 5.5") == true)
        #expect(title.accessibilityLabel == "Hermes, Opus 5.5")

        let opus = ModelChoice(id: "claude-opus-5-5", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic")
        let gpt = ModelChoice(id: "gpt-5.4", name: "GPT-5.4", provider: "openai", providerName: "OpenAI")
        let gemini = ModelChoice(id: "gemini-3-pro", name: "Gemini 3 Pro", provider: "gemini", providerName: "Google AI Studio")
        let card = ComposerModelCard(
            name: "Opus 5.5", provider: "Anthropic", providerSlug: "anthropic", modelId: "claude-opus-5-5",
            thinkingLabel: "High", fastOn: false, yoloOn: true,
            contextSummary: "18% context", weeklySummary: "62% left",
            headRaw: nil, profile: "default", offline: false,
            favorites: [
                .init(model: opus, label: "Opus 5.5", provider: "Anthropic", current: true),
                .init(model: gpt, label: "GPT-5.4", provider: "OpenAI", current: false),
                .init(model: gemini, label: "Gemini 3 Pro", provider: "Google AI Studio", current: false),
            ]
        )

        let items = ComposerPlusMenu.titleMenuItems(card: card, infoTitle: "Bot Info", pick: { _ in }, openModel: {}, openInfo: {})
        #expect(items.count == 2)
        let favGroup = try #require(items[0] as? UIMenu)
        #expect(favGroup.title == "Favorite Models")
        let favActions = favGroup.children.compactMap { $0 as? UIAction }
        #expect(favActions.count == 3)
        #expect(favActions.allSatisfy { $0.image != nil }, "Every favorite action carries its provider logo")
        #expect(favActions[0].state == .on)

        let footer = try #require(items[1] as? UIMenu)
        let footerActions = footer.children.compactMap { $0 as? UIAction }
        #expect(footerActions.map(\.title) == ["Model & Thinking…", "Bot Info"])
        #expect(footerActions[0].subtitle == "Opus 5.5 · High · YOLO")
        #expect(footerActions[0].image != nil)

        title.showsMenuChevron = false
        title.menu = UIMenu(children: items)
        #expect(title.menu != nil)
    }
}
