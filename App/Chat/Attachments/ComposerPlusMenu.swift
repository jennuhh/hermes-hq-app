import UIKit
import SwiftUI
import UniformTypeIdentifiers

// The composer's ordered context actions (docs/spec/1x-attachments.md §4.1). The sheet renders the same
// menu tree so existing providers keep their ordering, availability, and nested actions.

@MainActor final class ComposerPlusMenu {
    enum Slot: Int, Comparable {
        case pickers = 0, memo = 10, talk = 20, paste = 30, link = 40, folder = 50, snippets = 60, more = 70
        static func < (a: Slot, b: Slot) -> Bool { a.rawValue < b.rawValue }
    }

    /// A slot's elements, made each time the menu opens.
    typealias Provider = () -> [UIMenuElement]
    private var providers: [Slot: [Provider]] = [:]

    /// Adds a slot's items (other streams: Voice Memo, Talk, Link…, Folder…, Prompt Snippets…).
    func register(_ slot: Slot, _ provider: @escaping Provider) {
        providers[slot, default: []].append(provider)
    }

    /// The whole menu, slots in order.
    func makeMenu() -> UIMenu {
        var children: [UIMenuElement] = []
        for slot in providers.keys.sorted() {
            for provider in providers[slot] ?? [] { children += provider() }
        }
        return UIMenu(children: children)
    }

    /// [context-sheet] The sheet's two parts (owner 2026-11-18, the "quick tiles" design): the things reached for most
    /// as a row of tiles (the pickers, Voice Memo, Talk), and the rest as one card of rows (Paste Image, Link…, and
    /// whatever later fills folder, snippets and more). Nothing the bar or the ☰ already offers is repeated here.
    func makeSheetParts() -> (tiles: [UIMenuElement], rows: [UIMenuElement]) {
        func elements(_ slots: [Slot]) -> [UIMenuElement] {
            slots.flatMap { slot in (providers[slot] ?? []).flatMap { $0() } }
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
                a.subtitle = limitNote
            }
        } else if !hasCamera {
            cameraAction.attributes = .disabled
            cameraAction.subtitle = "Unavailable"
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
        if !enabled { paste.attributes = .disabled; paste.subtitle = limitNote }
        return [paste]
    }
}

/// [context-sheet] The phone's + opens a sheet (owner 2026-11-18, after Claude's "Add context"; the "quick tiles"
/// design): a close disc, the title, Photos (the whole library) on the right; recent photos in one tall row; a row of
/// tiles for Camera, Files, Voice Memo and Talk; then one card of rows for the rest. It is built from the same
/// elements the old popup showed, so providers keep their order, disabled states and submenus (a submenu opens as a
/// page inside the sheet). The Mac keeps the system menu.
@MainActor final class ComposerContextSheet: UIHostingController<ComposerContextSheet.Content> {
    let bridge: Bridge

    init(tiles: [UIMenuElement], rows: [UIMenuElement], canAttach: Bool, onPhoto: @escaping (NSItemProvider) -> Void) {
        let bridge = Bridge()
        self.bridge = bridge
        super.init(rootView: Content(tiles: tiles, rows: rows, canAttach: canAttach, bridge: bridge, onPhoto: onPhoto))
        bridge.controller = self
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false   // [popup-consistency] none, as Commands and every ChatSheet
            // No corner radius of its own (owner 2026-11-18: "the bottom isn't curved properly to work with the edges of
            // the iPhone"): a fixed 36 pt went on all four corners, tighter than the screen's, so the floating sheet's
            // bottom corners cut across the phone's. The system's own shape follows the screen's corners.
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
    private var watchesStyle = false

    @MainActor final class Bridge {
        weak var controller: UIViewController?
        var onCamera: (() -> Void)?
        weak var cameraTile: UIView?
        private(set) var fittedHeight: CGFloat = 500
        /// The sheet sizes to its content (up to the large detent), so nothing sits under its bottom edge.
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
        func select(_ provider: NSItemProvider, callback: @escaping (NSItemProvider) -> Void) {
            controller?.dismiss(animated: true) { callback(provider) }
        }
        func close() { controller?.dismiss(animated: true) }
    }

    struct Content: View {
        let tiles: [UIMenuElement]
        let rows: [UIMenuElement]
        let canAttach: Bool
        let bridge: Bridge
        let onPhoto: (NSItemProvider) -> Void
        @State private var submenu: UIMenu?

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

        var body: some View {
            VStack(spacing: dp(14)) {
                header.padding(.bottom, dp(2))
                if let submenu {
                    card(visible(submenu.children))
                } else {
                    if let photos {
                        if canAttach {
                            ComposerRecentPhotosView { provider in bridge.select(provider, callback: onPhoto) }
                                .frame(height: dp(148))
                                .clipShape(RoundedRectangle(cornerRadius: dp(28), style: .continuous))
                                .accessibilityIdentifier("composer.plus.recentPhotos")
                        } else if let note = photos.subtitle {
                            Text(note).font(Font(HQFont.style(.footnote))).foregroundStyle(Color.hqMuted)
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
                }
            }
            .padding(.horizontal, SheetCloseDisc.inset)
            .padding(.top, SheetCloseDisc.inset)
            .padding(.bottom, dp(20))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bridge.fit($0) }
            .frame(maxHeight: .infinity, alignment: .top)
            .hqGlassSheetPage()   // [glass-audit] the fitted (half-height) sheet sits on the app's glass
        }

        /// A tile's one word and its colour: the full title ("Talk with Hermes") is still what VoiceOver reads.
        private static func tileLook(_ id: String?, title: String) -> (word: String, ink: Color) {
            switch id {
            case "composer.plus.camera": return ("Camera", .hqTint)
            case "composer.plus.files": return ("Files", .hqGreen)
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
                    .accessibilityHint(action.subtitle ?? "")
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
            ZStack {
                Text(submenu.map { $0.title.isEmpty ? "Add context" : $0.title } ?? "Add context")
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

/// One presentation owns both Add context and its iPhone camera. The navigation bar stays hidden:
/// each page supplies its existing header, with Back replacing the camera's close control.
@MainActor final class ComposerContextNavigation: UINavigationController, UINavigationControllerDelegate {
    private let context: ComposerContextSheet
    private var showingCamera = false
    private static let contextID = UISheetPresentationController.Detent.Identifier("context-fit")
    private static let cameraID = UISheetPresentationController.Detent.Identifier("inline-camera-fit")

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
        // Geometry from the outgoing SwiftUI page can arrive during the camera push.
        guard !showingCamera else { return }
        resize(camera: false)
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        showingCamera = viewController is InlineCameraSheet
        resize(camera: showingCamera)
    }

    func navigationController(_ navigationController: UINavigationController,
                              animationControllerFor operation: UINavigationController.Operation,
                              from fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        guard fromVC is InlineCameraSheet || toVC is InlineCameraSheet else { return nil }
        return CameraTileAnimator(pushing: operation == .push, source: context.bridge.cameraTile,
                                  reduced: HQMotion.reduced)
    }

    private func resize(camera: Bool) {
        guard let sheet = sheetPresentationController else { return }
        let height = context.bridge.fittedHeight
        // The embedded camera is a portrait card; the standalone iPad/Mac presentation is unchanged.
        let cameraHeight = max(InlineCameraSheet.sheetHeight, view.bounds.width * 4 / 3 + dp(96))
        let changes = {
            sheet.detents = camera
                ? [.custom(identifier: Self.cameraID) { min(cameraHeight, $0.maximumDetentValue) }]
                : [.custom(identifier: Self.contextID) { min(height, $0.maximumDetentValue) }]
            sheet.selectedDetentIdentifier = camera ? Self.cameraID : Self.contextID
        }
        if HQMotion.reduced { UIView.performWithoutAnimation(changes) }
        else { sheet.animateChanges(changes) }
        sheet.hqGlassPage()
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
    private var usesDisc: Bool { !ComposerView.oneBox }   // [mac] the box's plain glyph on the Mac

    private var glyphImage: UIImage? {
        UIImage(systemName: "plus", withConfiguration: usesDisc ? ComposerGlassButton.discConfiguration : ComposerGlassButton.glyphConfiguration)
    }
    private var glyphColor: UIColor { usesDisc ? ChatPalette.label : ChatPalette.composerGlyph }

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: ChatMetrics.control, height: ChatMetrics.control))
        addSubview(glass)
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
        PointerEffects.outline(button) { [weak self] in
            guard let self else { return nil }
            let box = self.button.bounds
            guard box.width > 0, box.height > 0 else { return nil }
            if self.usesDisc {
                let frame = self.button.convert(self.disc.frame, from: self.glass.contentView)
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
        registerForTraitChanges([ThemeGenerationTrait.self]) { (view: ComposerPlusButton, _) in
            view.pressedCircle.backgroundColor = ChatPalette.fill3
            view.button.configuration?.image = view.glyphImage
            view.button.configuration?.baseForegroundColor = view.glyphColor
            view.setNeedsLayout()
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
