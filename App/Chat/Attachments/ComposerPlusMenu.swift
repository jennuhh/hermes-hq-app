import UIKit
import SwiftUI
import UniformTypeIdentifiers

// The composer's ordered context actions (docs/spec/1x-attachments.md §4.1). The sheet renders the same
// menu tree so existing providers keep their ordering, availability, and nested actions.

@MainActor final class ComposerPlusMenu {
    enum Slot: Int, Comparable {
        case pickers = 0, memo = 10, talk = 20, paste = 30, link = 40, commands = 45, folder = 50, snippets = 60, more = 70, model = 80
        static func < (a: Slot, b: Slot) -> Bool { a.rawValue < b.rawValue }
    }

    /// A slot's elements, made each time the menu opens.
    typealias Provider = () -> [UIMenuElement]
    private var providers: [Slot: [Provider]] = [:]

    /// Adds a slot's items (other streams: Voice Memo, Talk, Link…, Commands, Model, Folder…, Prompt Snippets…).
    func register(_ slot: Slot, _ provider: @escaping Provider) {
        providers[slot, default: []].append(provider)
    }

    /// The whole menu, slots in order. In Compact mode on Mac, Commands and Model sit in cleanly separated inline groups
    /// and duplicate Memo/Talk items are omitted by their providers.
    func makeMenu() -> UIMenu {
        var children: [UIMenuElement] = []
        let compact = ComposerStyle.isCompact
        for slot in providers.keys.sorted() {
            if !compact && (slot == .commands || slot == .model) { continue }
            let items = (providers[slot] ?? []).flatMap { $0() }
            guard !items.isEmpty else { continue }
            if compact && slot == .model {
                children.append(UIMenu(title: "", options: .displayInline, children: items))
            } else {
                children += items
            }
        }
        return UIMenu(children: children)
    }

    /// [compact-composer] Shared builder for top-level 1-click favorited model actions (with proper vector provider
    /// logos, checkmark on active, active always kept visible within `inlineLimit`, and overflow in "More Favorites").
    private static func favoriteSectionMenu(card: ComposerModelCard,
                                            inlineLimit: Int = 6,
                                            traits: UITraitCollection = .current,
                                            pick: @escaping (ModelChoice) -> Void) -> UIMenu? {
        guard !card.offline, !card.favorites.isEmpty else { return nil }
        let limit = max(1, inlineLimit)
        var shown = Array(card.favorites.prefix(limit))
        var overflow = Array(card.favorites.dropFirst(limit))
        if let activeIndex = overflow.firstIndex(where: \.current), !shown.isEmpty {
            let active = overflow.remove(at: activeIndex)
            let displaced = shown.removeLast()
            shown.append(active)
            overflow.insert(displaced, at: 0)
        }

        let iconSize: CGFloat = dp(18)
        func makeFavoriteAction(_ fav: ComposerModelCard.Favorite) -> UIAction {
            let logo = ProviderLogo.image(provider: fav.model.provider, modelId: fav.model.id, size: iconSize, traits: traits)
            let action = UIAction(title: fav.label, image: logo, state: fav.current ? .on : .off) { _ in
                guard !fav.current else { return }
                pick(fav.model)
            }
            if !fav.provider.isEmpty { action.accessibilityHint = fav.provider }
            action.accessibilityIdentifier = "composer.plus.favorite"
            return action
        }

        var favoriteItems: [UIMenuElement] = shown.map(makeFavoriteAction)
        if !overflow.isEmpty {
            let more = UIMenu(title: "More Favorites", image: UIImage(systemName: "star"),
                              children: overflow.map(makeFavoriteAction))
            favoriteItems.append(more)
        }
        return UIMenu(title: "Favorite Models", options: .displayInline, children: favoriteItems)
    }

    /// [compact-composer] Builds the Mac + menu's Model section: top-level 1-click favorited models (with provider
    /// logos and checkmark on the active one, capped cleanly with overflow in a submenu) followed by "All Models &
    /// Thinking…". Falls back to a single model row when no favorites are starred or the gateway is offline.
    static func macModelMenuItems(card: ComposerModelCard,
                                  inlineLimit: Int = 6,
                                  traits: UITraitCollection = .current,
                                  pick: @escaping (ModelChoice) -> Void,
                                  openPanel: @escaping () -> Void) -> [UIMenuElement] {
        guard let favoritesSection = favoriteSectionMenu(card: card, inlineLimit: inlineLimit, traits: traits, pick: pick) else {
            let logo = card.offline ? UIImage(systemName: "cpu")
                : ProviderLogo.image(provider: card.providerSlug, modelId: card.modelId, size: dp(18), traits: traits)
            let item = UIAction(title: card.name, image: logo) { _ in openPanel() }
            if !card.subtitleText.isEmpty { item.accessibilityHint = card.subtitleText }
            item.accessibilityIdentifier = "composer.plus.model"
            return [item]
        }

        let summary = card.compactStatusSummary
        let openAll = UIAction(title: "All Models & Thinking…",
                               image: UIImage(systemName: "slider.horizontal.3")) { _ in openPanel() }
        if !summary.isEmpty { openAll.accessibilityHint = summary }
        openAll.accessibilityIdentifier = "composer.plus.model"
        return [favoritesSection, openAll]
    }

    /// [compact-composer] Summary for the "Chats with <Bot>" entry in the Top Bot Pill glass menu (and ⋯ menu).
    struct BotChatsItem: Equatable {
        var title: String
        var subtitle: String?

        static func summary(botName: String, chats: [SessionSummary]) -> BotChatsItem {
            let trimmed = botName.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? "Chats" : "Chats with \(trimmed)"
            let total = chats.count
            guard total > 0 else { return BotChatsItem(title: title, subtitle: nil) }
            let needsInput = chats.filter { $0.status == .needsInput }.count
            let working = chats.filter { $0.status != .needsInput && ($0.isRunning || $0.status == .working) }.count
            let unread = chats.filter { $0.unread && $0.status != .needsInput && !($0.isRunning || $0.status == .working) }.count
            var parts: [String] = []
            if needsInput > 0 { parts.append("\(needsInput) needs input") }
            if working > 0 { parts.append("\(working) working") }
            if unread > 0 { parts.append("\(unread) unread") }
            parts.append(total == 1 ? "1 chat" : "\(total) chats")
            return BotChatsItem(title: title, subtitle: parts.joined(separator: " · "))
        }
    }

    /// [compact-composer] Builds the iOS/iPad top header pill's native glass menu: 1-tap Favorite Models (with proper
    /// provider logos) + All Models… (direct 2-tap catalog search), followed by Chats with <Bot> (in bot chats),
    /// Thinking & Controls…, and Bot/Chat Info. Every row is strictly 1-line; summaries live in accessibility hints.
    static func titleMenuItems(card: ComposerModelCard?,
                               infoTitle: String,
                               botChats: BotChatsItem? = nil,
                               inlineLimit: Int = 6,
                               traits: UITraitCollection = .current,
                               pick: @escaping (ModelChoice) -> Void,
                               openAllModels: @escaping () -> Void,
                               openBotChats: (() -> Void)? = nil,
                               openModel: @escaping () -> Void,
                               openInfo: @escaping () -> Void) -> [UIMenuElement] {
        var sections: [UIMenuElement] = []
        if let card {
            let allModelsAction = UIAction(title: "All Models…",
                                           image: UIImage(systemName: "magnifyingglass")) { _ in openAllModels() }
            allModelsAction.accessibilityHint = "Browse & search every provider"
            allModelsAction.accessibilityIdentifier = "chat.title.allModels"
            if let favoritesSection = favoriteSectionMenu(card: card, inlineLimit: inlineLimit, traits: traits, pick: pick) {
                sections.append(UIMenu(title: favoritesSection.title, options: .displayInline,
                                       children: favoritesSection.children + [allModelsAction]))
            } else {
                sections.append(UIMenu(title: "", options: .displayInline, children: [allModelsAction]))
            }
        }
        var footer: [UIMenuElement] = []
        if let botChats, let openBotChats {
            let chatsAction = UIAction(title: botChats.title,
                                       image: UIImage(systemName: "bubble.left.and.bubble.right")) { _ in openBotChats() }
            if let detail = botChats.subtitle, !detail.isEmpty { chatsAction.accessibilityHint = detail }
            chatsAction.accessibilityIdentifier = "chat.title.botChats"
            footer.append(chatsAction)
        }
        if let card {
            let summary = card.controlsSummary
            let modelAction = UIAction(title: "Thinking & Controls…",
                                       image: UIImage(systemName: "slider.horizontal.3")) { _ in openModel() }
            if !summary.isEmpty { modelAction.accessibilityHint = summary }
            modelAction.accessibilityIdentifier = "chat.title.model"
            footer.append(modelAction)
        }
        let infoAction = UIAction(title: infoTitle, image: UIImage(systemName: "info.circle")) { _ in openInfo() }
        infoAction.accessibilityIdentifier = "chat.title.info"
        footer.append(infoAction)
        sections.append(UIMenu(title: "", options: .displayInline, children: footer))
        return sections
    }

    /// [context-sheet] The sheet's two parts:
    /// - Compact (default): 4 unique tiles (Camera, Files, Link, Commands — no duplicate Memo/Talk) + conditional rows
    ///   (Paste Image, folder, snippets, more), paired with the hero Model card at the foot of the sheet.
    /// - Classic: original quick tiles (Camera, Files, Memo, Talk) + rows (Paste Image, Link…, folder, snippets, more).
    func makeSheetParts(compact: Bool = ComposerStyle.isCompact) -> (tiles: [UIMenuElement], rows: [UIMenuElement]) {
        func elements(_ slots: [Slot]) -> [UIMenuElement] {
            slots.flatMap { slot in (providers[slot] ?? []).flatMap { $0() } }
        }
        if compact {
            return (elements([.pickers, .link, .commands]), elements([.paste, .folder, .snippets, .more]))
        }
        return (elements([.pickers, .memo, .talk]), elements([.paste, .link, .folder, .snippets, .more]))
    }

    /// The inline row of three pickers (spec §4.1): Camera "Unavailable" without a camera; all "Up to 16 per message" at 16.
    /// [mac] A Mac with no camera (a Mac mini, a Mac Studio, a closed laptop on a display) has no Camera at all: a row
    /// that can never work is left out, not greyed. With a camera (the built-in one, or an iPhone as Continuity Camera
    /// webcam, which macOS lists as a camera) the system's picker takes the photo, as on a phone. "Take Photo" from a
    /// nearby iPhone (AppKit's Import from iPhone) is an NSResponder service with no UIKit form under Catalyst.
    static func pickers(count: Int, camera: @escaping () -> Void, photos: @escaping () -> Void, files: @escaping () -> Void,
                        hasCamera: Bool = AttachmentPickerCoordinator.cameraAvailable) -> UIMenu {
        let full = count >= AttachmentStaging.maxPerMessage
        let cameraAction = UIAction(title: "Camera", image: UIImage(systemName: "camera")) { _ in camera() }
        cameraAction.accessibilityIdentifier = "composer.plus.camera"
        let photosAction = UIAction(title: "Photos", image: UIImage(systemName: "photo.on.rectangle")) { _ in photos() }
        photosAction.accessibilityIdentifier = "composer.plus.photos"
        let filesAction = UIAction(title: "Files", image: UIImage(systemName: "doc")) { _ in files() }
        filesAction.accessibilityIdentifier = "composer.plus.files"
        if full {
            for a in [cameraAction, photosAction, filesAction] {
                a.attributes = .disabled
                a.accessibilityHint = limitNote
            }
        } else if !hasCamera {
            cameraAction.attributes = .disabled
            cameraAction.accessibilityHint = "Unavailable"
        }
        let shown = DeviceWord.isMac && !hasCamera ? [photosAction, filesAction] : [cameraAction, photosAction, filesAction]
        let row = UIMenu(title: "", options: .displayInline, children: shown)
        row.preferredElementSize = .medium
        return row
    }

    /// Under a source the tray is full for: the limit itself (removing a tile frees a place).
    static var limitNote: String { "Up to \(AttachmentStaging.maxPerMessage) per message" }

    /// Paste Image, present only when the pasteboard holds an image (checked without a paste prompt). Read as the menu
    /// opens (the + button's menu is itself made on open), never as a deferred element of its own: [Mac full pass
    /// 2026-11-14] one nested inside the button's deferred menu was never filled on the Mac and the menu kept a grey
    /// "Loading…" row between Talk and Link….
    static func paste(enabled: Bool, action: @escaping () -> Void) -> [UIMenuElement] {
        guard UIPasteboard.general.hasImages else { return [] }
        let paste = UIAction(title: "Paste Image", image: UIImage(systemName: "doc.on.clipboard")) { _ in action() }
        paste.accessibilityIdentifier = "composer.plus.paste"
        if !enabled { paste.attributes = .disabled; paste.accessibilityHint = limitNote }
        return [paste]
    }
}

/// [compact-composer] The active model card shown at the foot of the Compact + sheet (prime thumb zone): tapping the
/// left summary pushes Thinking & Controls in place on iPhone (or opens the model panel on iPad), the trailing
/// All Models pill opens the full searchable catalog in 2 taps, and the Thinking slider underneath lets you adjust
/// reasoning effort inline.
struct ComposerModelCard: Equatable {
    struct Favorite: Equatable, Identifiable {
        var model: ModelChoice
        var label: String
        var provider: String
        var current: Bool
        var id: String { model.key }
    }

    var name: String
    var provider: String
    var providerSlug: String = ""
    var modelId: String = ""
    var thinkingLabel: String?
    var fastOn: Bool
    var yoloOn: Bool
    var contextSummary: String?
    var weeklySummary: String?
    var headRaw: JSONValue?
    var profile: String
    var offline: Bool
    var favorites: [Favorite] = []
    var efforts: [String] = []
    var effort: String = ""

    /// Shown under the model info row whenever the active model offers multiple thinking levels to slide between.
    var showsThinkingSlider: Bool { efforts.count > 1 }

    var subtitleText: String {
        if offline { return "Offline" }
        return [provider, contextSummary, weeklySummary].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    /// Short status line used under "All Models & Thinking…" in the Mac + menu ("Opus 5.5 · High · Fast · YOLO").
    var compactStatusSummary: String {
        if offline { return "Offline" }
        var parts = [name]
        if let thinkingLabel, !thinkingLabel.isEmpty { parts.append(thinkingLabel) }
        if fastOn { parts.append("Fast") }
        if yoloOn { parts.append("YOLO") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Short controls status line used under "Thinking & Controls…" in the top pill menu ("High · YOLO · 18% context").
    var controlsSummary: String {
        if offline { return "Offline" }
        var parts: [String] = []
        if let thinkingLabel, !thinkingLabel.isEmpty { parts.append(thinkingLabel) }
        if fastOn { parts.append("Fast") }
        if yoloOn { parts.append("YOLO") }
        if let contextSummary, !contextSummary.isEmpty { parts.append(contextSummary) }
        return parts.isEmpty ? name : parts.joined(separator: " · ")
    }

    /// Turns `ModelPanelState.Row` favorites into clean pill labels, disambiguating only when two favorites share the
    /// same short display name (first by tag such as "1M", then by provider name).
    static func makeFavorites(from rows: [ModelPanelState.Row]) -> [Favorite] {
        var nameCounts: [String: Int] = [:]
        for row in rows {
            nameCounts[row.name.lowercased(), default: 0] += 1
        }
        var taggedLabels: [String] = rows.map { row in
            guard (nameCounts[row.name.lowercased()] ?? 0) > 1, let tag = row.tag, !tag.isEmpty else {
                return row.name
            }
            return "\(row.name) \(tag)"
        }
        var labelCounts: [String: Int] = [:]
        for label in taggedLabels {
            labelCounts[label.lowercased(), default: 0] += 1
        }
        for index in rows.indices where (labelCounts[taggedLabels[index].lowercased()] ?? 0) > 1 {
            let provider = rows[index].provider
            if !provider.isEmpty {
                taggedLabels[index] = "\(taggedLabels[index]) · \(provider)"
            }
        }
        return zip(rows, taggedLabels).map { row, label in
            Favorite(model: row.model, label: label, provider: row.provider, current: row.current)
        }
    }

    var spokenLabel: String {
        var parts = ["Model", name]
        if let thinkingLabel, !thinkingLabel.isEmpty { parts.append(thinkingLabel) }
        if fastOn { parts.append("Fast") }
        if yoloOn { parts.append("YOLO") }
        if offline { parts.append("Offline") }
        return parts.joined(separator: ", ")
    }
}

/// [context-sheet] The phone's + opens a sheet: a close disc, the title, Photos on the right; recent photos in one tall
/// row; a row of 4 tiles (Compact: Camera, Files, Link, Commands; Classic: Camera, Files, Memo, Talk); conditional rows
/// (e.g. Paste Image); and in Compact mode the hero Model card at the foot that pushes Model controls in place.
@MainActor final class ComposerContextSheet: UIHostingController<ComposerContextSheet.Content> {
    let bridge: Bridge

    init(tiles: [UIMenuElement], rows: [UIMenuElement], canAttach: Bool,
         compact: Bool = ComposerStyle.isCompact, modelCard: ComposerModelCard? = nil,
         remaining: Int = AttachmentStaging.maxPerPick,
         onPhoto: @escaping ([NSItemProvider]) -> Void) {
        let bridge = Bridge()
        bridge.setInitialModelCard(modelCard)
        self.bridge = bridge
        super.init(rootView: Content(tiles: tiles, rows: rows, canAttach: canAttach, compact: compact, bridge: bridge, onPhoto: onPhoto,
                                    selection: PhotoSelection(remaining: remaining)))
        bridge.controller = self
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false   // [popup-consistency] none, as Commands and every ChatSheet
        }
    }

    @objc required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// [popup-consistency] Owner 2026-11-19: "The + has a solid background and the others are transparent." A hosting
    /// controller's view is the system background (white, or black in Dark) unless told otherwise, so this sheet stood
    /// opaque over its own glass. The sheets' page colour (`sheetPage`, as Commands, Models and New Job have): clear on
    /// the glass, the look's grouped page where there is none (the Desktop Look). Then, of + / the model sheet / Commands
    /// in Dark: every pop-up is "lighter grey glass, like Commands", so there is no page-colour wash in Dark either.
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.sheetPage
    }

    /// On the app's plain glass, as Commands (the sheet's own traits are known by now; a Light/Dark switch with it open
    /// applies it again).
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard let sheet = sheetPresentationController else { return }
        sheet.hqGlassPage()
        if !watchesStyle {
            watchesStyle = true
            registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (page: ComposerContextSheet, _) in
                page.sheetPresentationController?.hqGlassPage()
            }
        }
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        backdropVisible = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        backdropVisible = false
        if let sky = backdrop {
            backdrop = nil
            HQMotion.animate(HQMotion.fade, changes: { sky.alpha = 0 }, completion: { _ in sky.removeFromSuperview() })
        }
    }

    /// [thinking-drive] Places and updates the drive's sky right behind the + sheet while dragging the inline Thinking bar.
    func driveMoved(_ frame: ThinkingFrame, _ beat: ThinkingBeat?, from bar: ThinkingBar) {
        guard backdropVisible, !isBeingDismissed, !(navigationController?.isBeingDismissed ?? false) else { return }
        guard bar.drive != .calm, !Theme.isDesktop else { return }
        if backdrop == nil {
            let activeSheet = navigationController?.sheetPresentationController ?? sheetPresentationController
            guard let container = activeSheet?.containerView else { return }
            var top: UIView = navigationController?.view ?? view
            while let above = top.superview, above !== container { top = above }
            guard top.superview === container else { return }
            let sky = ThinkingBackdrop(drive: bar.drive)
            sky.extendedRange = false
            sky.frame = container.bounds
            sky.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.insertSubview(sky, belowSubview: top)
            backdrop = sky
        }
        guard let backdrop, backdrop.window != nil else { return }
        if let beat { return backdrop.beat(beat, frame) }
        let sheetView = navigationController?.view ?? view!
        backdrop.render(frame,
                        knob: bar.convert(frame.knob, to: backdrop),
                        card: sheetView.convert(sheetView.bounds, to: backdrop),
                        cardRadius: ModelCardSheet.radius)
    }

    private var watchesStyle = false
    private var backdrop: ThinkingBackdrop?
    private var backdropVisible = false

    @MainActor @Observable final class Bridge {
        @ObservationIgnored weak var controller: UIViewController?
        @ObservationIgnored var onCamera: (() -> Void)?
        @ObservationIgnored var onModel: (() -> Void)?
        @ObservationIgnored var onAllModels: (() -> Void)?
        @ObservationIgnored var onSetEffort: ((String) async -> Void)?
        @ObservationIgnored var modelCardProvider: (() -> ComposerModelCard?)?
        @ObservationIgnored weak var cameraTile: UIView?
        @ObservationIgnored private(set) var fittedHeight: CGFloat = 500
        @ObservationIgnored private var effortGeneration = 0
        @ObservationIgnored private var committedEffort: String?
        var modelCard: ComposerModelCard?

        func setInitialModelCard(_ card: ComposerModelCard?) {
            modelCard = card
            committedEffort = card?.effort
        }
        func refreshModelCard() {
            if let next = modelCardProvider?() {
                modelCard = next
                committedEffort = next.effort
            }
        }
        func previewEffort(_ level: String) {
            guard var card = modelCard else { return }
            card.effort = level
            card.thinkingLabel = (!card.efforts.isEmpty && !level.isEmpty && level != "none")
                ? ModelNames.effortLabel(level) : nil
            modelCard = card
        }
        func commitEffort(_ level: String) {
            previewEffort(level)
            guard level != committedEffort, let onSetEffort else { return }
            committedEffort = level
            effortGeneration += 1
            let generation = effortGeneration
            Task { @MainActor [weak self] in
                await onSetEffort(level)
                guard let self, self.effortGeneration == generation else { return }
                self.refreshModelCard()
            }
        }
        func driveMoved(_ frame: ThinkingFrame, _ beat: ThinkingBeat?, from bar: ThinkingBar) {
            (controller as? ComposerContextSheet)?.driveMoved(frame, beat, from: bar)
        }
        func openModel() {
            Haptics.play(.selection)
            onModel?()
        }
        func openAllModels() {
            Haptics.play(.selection)
            onAllModels?()
        }
        @ObservationIgnored private(set) var contentHeight: CGFloat = 0
        @ObservationIgnored private(set) var attachmentHeight: CGFloat = 0

        func fitContent(_ height: CGFloat) {
            contentHeight = height
            fit(contentHeight + attachmentHeight)
        }

        func fitAttachment(_ height: CGFloat) {
            attachmentHeight = height
            fit(contentHeight + attachmentHeight)
        }

        /// Include the bottom accessory in the detent; when capped, the content scrolls above it.
        func fit(_ height: CGFloat) {
            guard height > 0 else { return }
            fittedHeight = height
            if let navigation = controller?.navigationController as? ComposerContextNavigation {
                navigation.fitContext()
                return
            }
            guard let sheet = controller?.sheetPresentationController else { return }
            let fitted = UISheetPresentationController.Detent.custom(identifier: .init("fit")) { ctx in
                min(height, ctx.maximumDetentValue)
            }
            sheet.animateChanges { sheet.detents = [fitted] }
        }
        func perform(_ action: UIAction) {
            guard !action.attributes.contains(.disabled), let controller else { return }
            if action.accessibilityIdentifier == "composer.plus.camera", let onCamera {
                onCamera()
                return
            }
            // Other actions keep their existing dismiss-then-present behaviour.
            controller.dismiss(animated: true) {
                let control = UIButton(type: .system).hqPad()
                control.addAction(action, for: .touchUpInside)
                control.sendActions(for: .touchUpInside)
            }
        }
        func select(_ providers: [NSItemProvider], callback: @escaping ([NSItemProvider]) -> Void) {
            (controller?.navigationController ?? controller)?.dismiss(animated: true) { callback(providers) }
        }
        func close() { (controller?.navigationController ?? controller)?.dismiss(animated: true) }
    }

    struct Content: View {
        let tiles: [UIMenuElement]
        let rows: [UIMenuElement]
        let canAttach: Bool
        let compact: Bool
        let bridge: Bridge
        let onPhoto: ([NSItemProvider]) -> Void
        @State var selection: PhotoSelection
        @State private var selectedProviders: [NSItemProvider] = []
        @State private var attaching = false
        @State private var submenu: UIMenu?

        init(tiles: [UIMenuElement], rows: [UIMenuElement], canAttach: Bool, compact: Bool,
             bridge: Bridge, onPhoto: @escaping ([NSItemProvider]) -> Void,
             selection: PhotoSelection, selectedProviders: [NSItemProvider] = []) {
            self.tiles = tiles
            self.rows = rows
            self.canAttach = canAttach
            self.compact = compact
            self.bridge = bridge
            self.onPhoto = onPhoto
            _selection = State(initialValue: selection)
            _selectedProviders = State(initialValue: selectedProviders)
        }

        /// The tiles' and the card's fill and thin edge: the sheets' frosted card (`HQPalette.sheetCard`, `glassEdge`), as
        /// Commands' rows ([popup-consistency] owner 2026-11-19: every pop-up the lighter grey glass of Commands).
        private var cardFill: Color { Color(uiColor: HQPalette.sheetCard) }
        static let cardEdge = Color(uiColor: HQPalette.glassEdge)

        static let photosID = "composer.plus.photos"

        private var photos: UIAction? {
            func find(_ elements: [UIMenuElement]) -> UIAction? {
                for element in elements {
                    if let action = element as? UIAction, action.accessibilityIdentifier == Self.photosID { return action }
                    if let group = element as? UIMenu, let found = find(group.children) { return found }
                }
                return nil
            }
            return find(tiles)
        }

        static func usesScrollingConfirmation(for idiom: UIUserInterfaceIdiom) -> Bool { idiom == .phone }

        var body: some View {
            Group {
                if Self.usesScrollingConfirmation(for: UIDevice.current.userInterfaceIdiom) {
                    VStack(spacing: 0) {
                        ScrollView {
                            sheetContent
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        attachmentConfirmation
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bridge.fitAttachment($0) }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    // Preserve the existing iPad sheet; Mac continues to use its native menu.
                    sheetContent
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .bottom) { attachmentConfirmation }
                }
            }
            // Do not clip the root at its safe-area bounds: that cuts off the confirmation
            // background's bottom extension and exposes a separate band below the accessory.
            // ScrollView clips its own content; the presentation clips the sheet's corners.
            .hqGlassSheetPage()
        }

        private var sheetContent: some View {
            VStack(spacing: dp(14)) {
                header.padding(.bottom, dp(2))
                if let submenu {
                    card(visible(submenu.children))
                } else {
                    if let photos {
                        if canAttach {
                            ComposerRecentPhotosView(limit: selection.limit) { identifiers, providers in
                                withAnimation(HQMotion.reduced ? nil : .snappy) {
                                    selection.reconcile(identifiers)
                                    selectedProviders = providers
                                }
                                Haptics.play(.selection)
                            }
                                .frame(height: dp(148))
                                .clipShape(RoundedRectangle(cornerRadius: dp(28), style: .continuous))
                                .accessibilityIdentifier("composer.plus.recentPhotos")
                        } else {
                            Text(ComposerPlusMenu.limitNote).font(Font(HQFont.style(.footnote))).foregroundStyle(Color.hqMuted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, dp(4))
                        }
                    }
                    let quick = visible(tiles)
                    if !quick.isEmpty {
                        HStack(spacing: dp(10)) {
                            ForEach(Array(quick.enumerated()), id: \.offset) { _, element in tile(element) }
                        }
                    }
                    let rest = visible(rows)
                    if !rest.isEmpty { card(rest) }
                    if compact, let model = bridge.modelCard {
                        modelEntryCard(model)
                    }
                }
            }
            .padding(.horizontal, SheetCloseDisc.inset)
            .padding(.top, SheetCloseDisc.inset)
            .padding(.bottom, dp(20))
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bridge.fitContent($0) }
        }

        private var selectionTitle: String {
            selection.buttonTitle(videoCount: selectedProviders.filter { AttachmentPickerCoordinator.isMovie($0) }.count)
        }

        /// A layout sibling, never an overlay: its full measured height reduces the scroll viewport.
        private var attachmentConfirmation: some View {
            VStack(spacing: 0) {
                if !selectedProviders.isEmpty {
                    VStack(spacing: dp(6)) {
                        if selection.identifiers.count == selection.limit {
                            Text("Up to \(selection.limit) items at a time")
                                .font(Font(HQFont.style(.footnote)))
                                .foregroundStyle(Color.hqMuted)
                        }
                        Button {
                            guard !attaching else { return }
                            attaching = true
                            bridge.select(selectedProviders, callback: onPhoto)
                        } label: {
                            Text(selectionTitle)
                                .font(Font(HQFont.style(.headline)))
                                .frame(maxWidth: .infinity, minHeight: dp(44))
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(attaching)
                        .accessibilityLabel(selectionTitle)
                        .accessibilityIdentifier("composer.plus.attachPhotos")
                    }
                    .padding(.horizontal, SheetCloseDisc.inset)
                    .padding(.vertical, dp(12))
                    .background { Color(uiColor: HQPalette.sheetCard).ignoresSafeArea(edges: .bottom) }
                    .transition(HQMotion.reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }

        /// [compact-composer] Model card at the foot of the + sheet: header row pairs the bot face, model name (and
        /// active non-redundant badges) with the trailing All Models pill; full-width metadata underneath keeps long
        /// provider, context, and plan details from truncating behind All Models; and the inline Thinking slider
        /// underneath adjusts reasoning effort without leaving the sheet.
        @ViewBuilder private func modelEntryCard(_ model: ComposerModelCard) -> some View {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: dp(8)) {
                    Button { bridge.openModel() } label: {
                        HStack(spacing: dp(10)) {
                            HeadImage(raw: model.headRaw, profile: model.profile, size: dp(32))
                            HStack(spacing: dp(4)) {
                                Text(model.name)
                                    .font(Font(HQFont.style(.headline, cap: 22)))
                                    .foregroundStyle(Color.hqLabel)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !model.showsThinkingSlider, let thinking = model.thinkingLabel, !thinking.isEmpty, !model.offline {
                                    modelBadge(thinking, ink: .hqTint)
                                }
                                if model.fastOn, !model.offline {
                                    modelBadge("Fast", ink: .hqTint)
                                }
                                if model.yoloOn, !model.offline {
                                    modelBadge("YOLO", ink: .hqOrange)
                                }
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.leading, dp(14))
                        .padding(.trailing, dp(4))
                        .padding(.top, dp(12))
                        .padding(.bottom, model.subtitleText.isEmpty ? dp(12) : dp(6))
                        .frame(maxWidth: .infinity, minHeight: dp(48), alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HQPressStyle(pressedFill: .hqFill3, disabled: 0.40))
                    .accessibilityLabel(model.spokenLabel)
                    .accessibilityHint("Opens thinking and model controls")
                    .accessibilityIdentifier("composer.plus.model")

                    Button { bridge.openAllModels() } label: {
                        HStack(spacing: dp(4)) {
                            Image(systemName: "magnifyingglass")
                                .font(Font(HQFont.style(.footnote, weight: .semibold, cap: 15)))
                            Text("All Models")
                                .font(Font(HQFont.style(.footnote, weight: .semibold, cap: 16)))
                                .lineLimit(1)
                        }
                        .foregroundStyle(model.offline ? Color.hqMuted : Color.hqTintText)
                        .padding(.horizontal, dp(10))
                        .padding(.vertical, dp(8))
                        .frame(minHeight: dp(34))
                        .contentShape(Capsule())
                    }
                    .fixedSize()
                    .buttonStyle(HQPressStyle(shrink: 0.96,
                                              rest: model.offline ? Color.hqFill3.opacity(0.56) : Color.hqTint.opacity(0.18),
                                              pressedFill: Color.hqTint.opacity(0.32),
                                              radius: HQRadius.pill,
                                              edge: model.offline ? Content.cardEdge : Color.hqTint.opacity(0.32),
                                              disabled: 0.40))
                    .padding(.trailing, dp(12))
                    .padding(.top, dp(12))
                    .padding(.bottom, model.subtitleText.isEmpty ? dp(12) : dp(6))
                    .accessibilityLabel("All Models")
                    .accessibilityHint("Browse and search every available model")
                    .accessibilityIdentifier("composer.plus.allModels")
                }

                if !model.subtitleText.isEmpty {
                    Button { bridge.openModel() } label: {
                        HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                            if !model.offline {
                                ProviderLogoView(provider: model.providerSlug, modelId: model.modelId, size: dp(13))
                                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - dp(2) }
                            }
                            Text(model.subtitleText)
                                .font(Font(HQFont.style(.footnote, cap: 17)))
                                .foregroundStyle(model.offline ? Color.hqOrange : Color.hqMuted)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, dp(14))
                        .padding(.top, dp(2))
                        .padding(.bottom, dp(12))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HQPressStyle(pressedFill: .hqFill3, disabled: 0.40))
                    .accessibilityHidden(true)
                }

                if model.showsThinkingSlider {
                    Rectangle()
                        .fill(Content.cardEdge)
                        .frame(height: HQShape.hairline)
                        .padding(.horizontal, dp(14))

                    ComposerThinkingBarView(
                        stops: model.efforts,
                        effort: model.effort,
                        isEnabled: !model.offline,
                        onPreview: { level in bridge.previewEffort(level) },
                        onCommit: { level in bridge.commitEffort(level) },
                        onDrive: { frame, beat, bar in bridge.driveMoved(frame, beat, from: bar) }
                    )
                    .padding(.horizontal, dp(14))
                    .padding(.top, dp(12))
                    .padding(.bottom, dp(14))
                }
            }
            .background(cardFill, in: RoundedRectangle(cornerRadius: dp(24), style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: dp(24), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: dp(24), style: .continuous)
                .strokeBorder(Content.cardEdge, lineWidth: HQShape.hairline))
        }

        private func modelBadge(_ text: String, ink: Color) -> some View {
            Text(text)
                .font(Font(HQFont.style(.caption2, weight: .semibold, cap: 14)))
                .foregroundStyle(ink)
                .padding(.horizontal, dp(8))
                .padding(.vertical, dp(2))
                .background(ink.opacity(0.18), in: Capsule())
                .fixedSize()
        }

        /// A tile's one word and its colour: the full title ("Talk with Hermes") is still what VoiceOver reads.
        private static func tileLook(_ id: String?, title: String) -> (word: String, ink: Color) {
            switch id {
            case "composer.plus.camera": return ("Camera", .hqTint)
            case "composer.plus.files": return ("Files", .hqGreen)
            case "composer.plus.link": return ("Link", .cyan)
            case "composer.plus.commands": return ("Commands", .hqOrange)
            case "composer.plus.memo": return ("Memo", .hqOrange)
            case "composer.plus.talk": return ("Talk", .purple)
            default: return (title, .hqLabel)
            }
        }

        @ViewBuilder private func tile(_ element: UIMenuElement) -> some View {
            let look = Self.tileLook((element as? UIAction)?.accessibilityIdentifier, title: element.title)
            let face = VStack(spacing: dp(8)) {
                if let image = element.image {
                    Image(uiImage: image.withRenderingMode(.alwaysTemplate))
                        .font(Font(HQFont.scaled(24, like: .body, cap: 30)))
                        .foregroundStyle(look.ink)
                        .frame(height: dp(30))
                }
                Text(look.word)
                    .font(Font(HQFont.style(.footnote, weight: .medium, cap: 17)))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: dp(86))
            .contentShape(Rectangle())
            if let action = element as? UIAction {
                Button { bridge.perform(action) } label: { face }
                    .buttonStyle(HQPressStyle(rest: cardFill, pressedFill: .hqFill3, radius: dp(24), edge: Content.cardEdge, disabled: 0.40))
                    .disabled(action.attributes.contains(.disabled))
                    .accessibilityLabel(action.title)
                    .accessibilityHint(action.accessibilityHint ?? action.subtitle ?? "")
                    .accessibilityIdentifier(action.accessibilityIdentifier ?? "")
                    .background {
                        if action.accessibilityIdentifier == "composer.plus.camera" {
                            CameraTileAnchor(bridge: bridge).allowsHitTesting(false)
                        }
                    }
            } else if let group = element as? UIMenu {
                Button { withAnimation(HQMotion.reduced ? nil : .snappy) { submenu = group } } label: { face }
                    .buttonStyle(HQPressStyle(rest: cardFill, pressedFill: .hqFill3, radius: dp(24), edge: Content.cardEdge, disabled: 0.40))
                    .accessibilityLabel(group.title)
            }
        }

        /// [popup-consistency] The sheets' one ✕ (`SheetCloseDisc`, the bar's glyph, 44 pt, 16 pt in from the top and
        /// leading edges; ‹ Back inside a submenu) and the bar's title: the glass button style drew a 56 pt disc with a
        /// smaller glyph, 6 pt lower and further in than every other sheet's, and an outlined box in the Desktop Look.
        private var header: some View {
            let rootTitle = compact ? "Add" : "Add context"
            return ZStack {
                Text(submenu.map { $0.title.isEmpty ? rootTitle : $0.title } ?? rootTitle)
                    .font(Font(SheetCloseDisc.titleFont))
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    SheetCloseDiscView(glyph: submenu == nil ? .close : .back) {
                        if submenu != nil { withAnimation(HQMotion.reduced ? nil : .snappy) { submenu = nil } } else { bridge.close() }
                    }
                    .frame(width: SheetCloseDisc.side, height: SheetCloseDisc.side)
                    Spacer()
                    if submenu == nil, let photos {
                        Button("Photos") { bridge.perform(photos) }
                            .font(Font(HQFont.style(.body, weight: .medium)))
                            .foregroundStyle(Color.hqLabel)
                            .disabled(photos.attributes.contains(.disabled))
                            .accessibilityIdentifier(Self.photosID)
                    }
                }
            }
        }

        /// A slot's elements with inline groups opened up, hidden ones and the Photos row (it lives in the header) out.
        private func visible(_ elements: [UIMenuElement]) -> [UIMenuElement] {
            elements.flatMap { element -> [UIMenuElement] in
                if let group = element as? UIMenu, group.options.contains(.displayInline) { return visible(group.children) }
                if let action = element as? UIAction {
                    if action.attributes.contains(.hidden) || action.accessibilityIdentifier == Self.photosID { return [] }
                }
                return [element]
            }
        }

        private func card(_ items: [UIMenuElement]) -> some View {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, element in
                    if index > 0 { Divider().padding(.leading, dp(62)).padding(.trailing, dp(20)) }
                    rowButton(element)
                }
            }
            .background(cardFill, in: RoundedRectangle(cornerRadius: dp(28), style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: dp(28), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: dp(28), style: .continuous)
                .strokeBorder(Self.cardEdge, lineWidth: HQShape.hairline))
        }

        @ViewBuilder private func rowButton(_ element: UIMenuElement) -> some View {
            if let action = element as? UIAction {
                Button { bridge.perform(action) } label: {
                    row(title: action.title, subtitle: action.subtitle, image: action.image,
                        trailing: action.state == .on ? "checkmark" : nil)
                }
                .buttonStyle(HQPressStyle(pressedFill: .hqFill3, disabled: 0.40))
                .disabled(action.attributes.contains(.disabled))
                .foregroundStyle(action.attributes.contains(.destructive) ? Color.hqRed : Color.hqLabel)
                .accessibilityIdentifier(action.accessibilityIdentifier ?? "")
            } else if let group = element as? UIMenu {
                Button { withAnimation(HQMotion.reduced ? nil : .snappy) { submenu = group } } label: {
                    row(title: group.title, subtitle: group.subtitle, image: group.image, trailing: "chevron.right")
                }
                .buttonStyle(HQPressStyle(pressedFill: .hqFill3, disabled: 0.40))
                .foregroundStyle(Color.hqLabel)
            }
        }

        private func row(title: String, subtitle: String?, image: UIImage?, trailing: String?) -> some View {
            HStack(spacing: dp(16)) {
                if let image {
                    Image(uiImage: image.withRenderingMode(.alwaysTemplate))
                        .font(Font(HQFont.scaled(20, like: .body)))
                        .frame(width: dp(30))
                }
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(title).font(Font(HQFont.scaled(19, like: .body)))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(Font(HQFont.style(.footnote))).foregroundStyle(Color.hqMuted)
                    }
                }
                Spacer(minLength: 8)
                if let trailing {
                    Image(systemName: trailing).font(Font(HQFont.scaled(15, weight: .semibold, like: .body))).foregroundStyle(Color.hqMuted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: dp(60), alignment: .leading)
            .padding(.horizontal, dp(16))
            .contentShape(Rectangle())
        }

    }
}

/// One presentation owns Add (+), its iPhone camera, and (in Compact mode) the pushed Model controls sheet.
/// The navigation bar stays hidden: each page supplies its own header with Back replacing Close on pushed pages.
@MainActor final class ComposerContextNavigation: UINavigationController, UINavigationControllerDelegate {
    private enum Page { case context, camera, model }
    private let context: ComposerContextSheet
    private var activePage: Page = .context
    private var modelHeight: CGFloat = 520
    private static let contextID = UISheetPresentationController.Detent.Identifier("context-fit")
    private static let cameraID = UISheetPresentationController.Detent.Identifier("inline-camera-fit")
    private static let modelID = UISheetPresentationController.Detent.Identifier("model-fit")

    init(context: ComposerContextSheet) {
        self.context = context
        super.init(rootViewController: context)
        modalPresentationStyle = .pageSheet
        setNavigationBarHidden(true, animated: false)
        delegate = self
        sheetPresentationController?.prefersGrabberVisible = false
        fitContext()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func fitContext() {
        // Geometry from the outgoing SwiftUI page can arrive during a camera or model push.
        guard activePage == .context else { return }
        resize(to: .context)
    }

    func fitModel(_ height: CGFloat) {
        guard height > 0 else { return }
        modelHeight = height
        guard activePage == .model else { return }
        resize(to: .model)
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        if viewController is InlineCameraSheet {
            activePage = .camera
            resize(to: .camera)
        } else if let model = viewController as? ModelCardSheet {
            activePage = .model
            model.embeddedFitHandler = { [weak self] h in self?.fitModel(h) }
            modelHeight = model.estimatedHeight(width: view.bounds.width)
            resize(to: .model)
        } else {
            activePage = .context
            context.bridge.refreshModelCard()
            resize(to: .context)
        }
    }

    func navigationController(_ navigationController: UINavigationController,
                              animationControllerFor operation: UINavigationController.Operation,
                              from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        guard fromVC is InlineCameraSheet || toVC is InlineCameraSheet else { return nil }
        return CameraTileAnimator(pushing: operation == .push, source: context.bridge.cameraTile,
                                  reduced: HQMotion.reduced)
    }

    private func resize(to page: Page) {
        guard let sheet = sheetPresentationController else { return }
        let height: CGFloat
        let id: UISheetPresentationController.Detent.Identifier
        switch page {
        case .context:
            height = context.bridge.fittedHeight
            id = Self.contextID
        case .camera:
            // The embedded camera is a portrait card; the standalone iPad/Mac presentation is unchanged.
            height = max(InlineCameraSheet.sheetHeight, view.bounds.width * 4 / 3 + dp(96))
            id = Self.cameraID
        case .model:
            height = modelHeight
            id = Self.modelID
        }
        let changes = {
            sheet.detents = [.custom(identifier: id) { min(height, $0.maximumDetentValue) }]
            sheet.selectedDetentIdentifier = id
        }
        if HQMotion.reduced { UIView.performWithoutAnimation(changes) }
        else { sheet.animateChanges(changes) }
        sheet.hqGlassPage()
    }
}

/// Hosts `ThinkingBar` inside the SwiftUI `+` sheet's Model card so it keeps the exact track, knob,
/// comets, Thinking Drive shaders, haptics, and sheet-pan arbitration as `ModelPanelView`.
private struct ComposerThinkingBarView: UIViewRepresentable {
    let stops: [String]
    let effort: String
    let isEnabled: Bool
    let onPreview: (String) -> Void
    let onCommit: (String) -> Void
    let onDrive: (ThinkingFrame, ThinkingBeat?, ThinkingBar) -> Void

    final class Coordinator: NSObject {
        var onPreview: (String) -> Void
        var onCommit: (String) -> Void
        var onDrive: (ThinkingFrame, ThinkingBeat?, ThinkingBar) -> Void

        init(onPreview: @escaping (String) -> Void,
             onCommit: @escaping (String) -> Void,
             onDrive: @escaping (ThinkingFrame, ThinkingBeat?, ThinkingBar) -> Void) {
            self.onPreview = onPreview
            self.onCommit = onCommit
            self.onDrive = onDrive
        }

        @objc func levelChanged(_ sender: ThinkingBar) {
            guard let level = sender.level else { return }
            onPreview(level)
        }

        @objc func levelCommitted(_ sender: ThinkingBar) {
            guard let level = sender.level else { return }
            onCommit(level)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPreview: onPreview, onCommit: onCommit, onDrive: onDrive)
    }

    func makeUIView(context: Context) -> ThinkingBar {
        let bar = ThinkingBar()
        bar.accessibilityIdentifier = "composer.plus.thinking"
        bar.stops = stops
        bar.setStop(stops.firstIndex(of: effort) ?? 0, animated: false)
        bar.isEnabled = isEnabled
        bar.addTarget(context.coordinator, action: #selector(Coordinator.levelChanged(_:)), for: .valueChanged)
        bar.addTarget(context.coordinator, action: #selector(Coordinator.levelCommitted(_:)), for: .primaryActionTriggered)
        bar.onDrive = { [weak coordinator = context.coordinator, weak bar] frame, beat in
            guard let coordinator, let bar else { return }
            coordinator.onDrive(frame, beat, bar)
        }
        return bar
    }

    func updateUIView(_ uiView: ThinkingBar, context: Context) {
        context.coordinator.onPreview = onPreview
        context.coordinator.onCommit = onCommit
        context.coordinator.onDrive = onDrive
        if uiView.stops != stops {
            uiView.stops = stops
            uiView.invalidateIntrinsicContentSize()
        }
        if uiView.isEnabled != isEnabled {
            uiView.isEnabled = isEnabled
        }
        let targetIndex = stops.firstIndex(of: effort) ?? 0
        if !uiView.isTracking, uiView.stop != targetIndex {
            uiView.setStop(targetIndex, animated: uiView.window != nil)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ThinkingBar, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        return CGSize(width: width, height: uiView.preferredHeight(width: width))
    }
}

/// A UIKit anchor laid out by the actual SwiftUI Camera tile, not a guessed menu rectangle.
private struct CameraTileAnchor: UIViewRepresentable {
    let bridge: ComposerContextSheet.Bridge
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        bridge.cameraTile = view
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { bridge.cameraTile = uiView }
}

@MainActor final class CameraTileAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let pushing: Bool
    weak var source: UIView?
    let reduced: Bool

    init(pushing: Bool, source: UIView?, reduced: Bool) {
        self.pushing = pushing
        self.source = source
        self.reduced = reduced
    }

    func sourceRect(in container: UIView) -> CGRect? {
        guard let source, source.bounds.width > 0, source.bounds.height > 0 else { return nil }
        return source.convert(source.bounds, to: container)
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        reduced ? 0.18 : 0.36
    }

    func tileTransform(tile: CGRect, frame: CGRect) -> CGAffineTransform {
        guard !reduced else { return .identity }
        return CGAffineTransform(translationX: tile.midX - frame.midX, y: tile.midY - frame.midY)
            .scaledBy(x: tile.width / max(frame.width, 1), y: tile.height / max(frame.height, 1))
    }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        guard let from = transitionContext.viewController(forKey: .from),
              let to = transitionContext.viewController(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        let container = transitionContext.containerView
        to.view.frame = transitionContext.finalFrame(for: to)
        if pushing { container.addSubview(to.view) }
        else { container.insertSubview(to.view, belowSubview: from.view) }
        to.view.layoutIfNeeded()
        let camera = pushing ? to.view! : from.view!
        let menu = pushing ? from.view! : to.view!
        let final = camera.frame
        let tile = sourceRect(in: container) ?? final
        let transform = tileTransform(tile: tile, frame: final)
        camera.clipsToBounds = true
        camera.layer.cornerCurve = .continuous
        camera.layer.cornerRadius = 28
        if pushing {
            camera.transform = reduced ? .identity : transform
            camera.alpha = 0
        } else { menu.alpha = 0 }
        UIView.animate(withDuration: transitionDuration(using: transitionContext), delay: 0,
                       usingSpringWithDamping: reduced ? 1 : 0.88, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .curveEaseInOut]) {
            camera.transform = self.pushing || self.reduced ? .identity : transform
            camera.alpha = self.pushing ? 1 : 0
            menu.alpha = self.pushing ? 0 : 1
        } completion: { _ in
            camera.transform = .identity
            camera.alpha = 1
            menu.alpha = 1
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
    }
}

/// The + button opens the context sheet. [composer-bar]
/// The composer takes its glass away (a plain glyph on the bar); a press shows the mic's soft circle behind it.
final class ComposerPlusButton: UIView {
    let button = UIButton(type: .system).hqPad()
    private let pressedCircle = ComposerGlassButton.makePressedCircle()
    private let glass: UIVisualEffectView = {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        view.cornerConfiguration = .capsule()
        return view
    }()

    /// [context-sheet] The phone: a tap opens the Add context sheet (built as it opens).
    var onTap: (() -> Void)?
    /// [mac] The Mac keeps the system menu, asked each time it opens (the count, the pasteboard). Setting it makes the
    /// menu the button's primary action.
    var menuProvider: (() -> UIMenu)? {
        didSet {
            guard menuProvider != nil, button.menu == nil else { return }
            let deferred = UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.menuProvider?().children ?? [])
            }
            button.menu = UIMenu(children: [deferred])
            button.showsMenuAsPrimaryAction = true
        }
    }

    /// [composer-plus] In the iOS look the + stands on a 36 pt disc (owner 2026-10-31: the thin + "looks cheap"), its
    /// glyph 17 pt semibold in label; the Desktop Look keeps the plain glyph. [composer-glass] The disc is Liquid Glass.
    private let disc = ComposerGlassDisc()
    /// [compact-composer] On Mac Compact, + wears a quiet circular disc inside the Grok pill.
    private let macBoxDisc: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }()
    private var usesDisc: Bool { !ComposerView.oneBox }   // [mac] the box's plain glyph on the Mac
    private var usesMacBoxDisc: Bool { ComposerView.macPlainBox && ComposerStyle.isCompact }

    /// [portal] In the desktop's card the + is a 2 px stroke in the secondary ink: its arm is 4 px deep at 2x in
    /// desktop-02a-composer-rest-*.png and paints #B0B0B8 on the #171730 card (ink 70 %) and #454547 on white
    /// (80 %), where the app's regular + drew 1.5 pt at the tertiary ink. Medium is the weight that draws 2 pt.
    private var portalGlyph: Bool { ComposerView.portalCard && !usesDisc && !usesMacBoxDisc }
    private var glyphImage: UIImage? {
        let bare = portalGlyph ? ComposerGlassButton.glyphConfiguration.applying(UIImage.SymbolConfiguration(weight: .medium))
                               : ComposerGlassButton.glyphConfiguration
        return UIImage(systemName: "plus", withConfiguration: usesDisc ? ComposerGlassButton.discConfiguration : bare)
    }
    private var glyphColor: UIColor {
        (usesDisc || usesMacBoxDisc) ? ChatPalette.label : portalGlyph ? ChatPalette.label2 : ChatPalette.composerGlyph
    }

    func refreshComposerStyle() {
        button.configuration?.image = glyphImage
        button.configuration?.baseForegroundColor = glyphColor
        updateMacBoxDisc()
        setNeedsLayout()
    }

    private func updateMacBoxDisc() {
        macBoxDisc.isHidden = !usesMacBoxDisc
        macBoxDisc.backgroundColor = ChatPalette.fill3
    }

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: ChatMetrics.control, height: ChatMetrics.control))
        addSubview(glass)
        glass.contentView.addSubview(macBoxDisc)
        glass.contentView.addSubview(pressedCircle)
        glass.contentView.addSubview(disc)
        var config = UIButton.Configuration.plain()
        config.image = glyphImage
        config.baseForegroundColor = glyphColor
        config.contentInsets = .zero
        button.configuration = config
        button.showsMenuAsPrimaryAction = false
        button.addAction(UIAction { [weak self] _ in
            guard let self, self.menuProvider == nil else { return }
            self.onTap?()
        }, for: .touchUpInside)
        button.accessibilityLabel = "Attach"
        button.accessibilityIdentifier = "composer.plus"
        // [a11y] A hold at the accessibility text sizes shows the + large, named (the menu opens on a tap).
        button.showsLargeContentViewer = true
        button.largeContentTitle = "Attach"
        button.largeContentImage = UIImage(systemName: "plus")
        button.scalesLargeContentImage = true
        button.addInteraction(UILargeContentViewerInteraction())
        glass.contentView.addSubview(button)
        updateMacBoxDisc()
        PointerEffects.outline(button) { [weak self] in
            guard let self else { return nil }
            let box = self.button.bounds
            guard box.width > 0, box.height > 0 else { return nil }
            if self.usesDisc {
                let frame = self.button.convert(self.disc.frame, from: self.glass.contentView)
                return PointerEffects.Outline(rect: frame, radius: frame.height / 2)
            }
            if self.usesMacBoxDisc {
                let frame = self.button.convert(self.macBoxDisc.frame, from: self.glass.contentView)
                return PointerEffects.Outline(rect: frame, radius: frame.height / 2)
            }
            let side = min(dp(30), min(box.width, box.height))
            let rect = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
            return PointerEffects.Outline(rect: rect, radius: HQShape.radius(side / 2, .control))
        }
        button.configurationUpdateHandler = { [weak self] button in
            guard let self else { return }
            if self.usesDisc {
                self.disc.press(button.isHighlighted)
            } else {
                ComposerGlassButton.showPress(self.pressedCircle, button.isHighlighted)
            }
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ComposerPlusButton, _) in
            view.pressedCircle.backgroundColor = ChatPalette.fill3
            view.refreshComposerStyle()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        button.frame = glass.contentView.bounds
        pressedCircle.frame = glass.contentView.bounds.insetBy(dx: dp(4), dy: dp(4))
        pressedCircle.layer.cornerRadius = pressedCircle.bounds.width / 2
        disc.isHidden = !usesDisc
        let discSide: CGFloat = dp(36)
        disc.bounds = CGRect(x: 0, y: 0, width: discSide, height: discSide)   // (the press scales it: no frame)
        disc.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let macSide = MacMessageBox.circle
        macBoxDisc.isHidden = !usesMacBoxDisc
        macBoxDisc.frame = CGRect(x: (bounds.width - macSide) / 2, y: (bounds.height - macSide) / 2, width: macSide, height: macSide)
        macBoxDisc.layer.cornerRadius = macSide / 2
        PointerEffects.outlineDidLayout(button)
    }

    /// A 48 pt hit box around the 44 pt slot.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -dp(2), dy: -dp(2)).contains(point)
    }

    var isEnabledForAttaching: Bool {
        get { button.isEnabled }
        set { button.isEnabled = newValue; alpha = newValue ? 1 : 0.4 }
    }
}
