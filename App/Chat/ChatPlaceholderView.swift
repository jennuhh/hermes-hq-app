// What the transcript shows while it has no rows (spec 06 §4.2, spec 03 §4.7):
// - loading: a skeleton at the bottom of the transcript — one trailing 56 %-wide, 48 pt bubble and three leading 16 pt
//   lines in the one placeholder (`HQSkeleton`: its fill and its light; never a spinner on white);
// - failed: the reason and Retry (the composer stays);
// - empty: the bot's intro — an 80 pt head, the name in Title 2 and a line under it; [talk] its role and description
//   when the bot has them, and two tinted capsules, Talk and Bot Info (docs/spec/3x-talk.md §5.6); under them, while the
//   chat has no name of its own, a plain Name Chat (owner 2026-10-30: "a shortcut here to name the session").

import UIKit

final class ChatPlaceholderView: UIView {
    enum Mode: Equatable {
        case loading
        case failed(String)
        case empty(name: String, head: JSONValue?, profile: String, intro: Intro = Intro())
        /// [settings] An empty chat with Intro Splash off: nothing drawn; VoiceOver still hears "No messages yet".
        case blank
    }

    /// [talk] What an empty chat adds under the name (docs/spec/3x-talk.md §5.6).
    struct Intro: Equatable {
        var role: String?
        var about: String?
        var talk = false
        var info = false
        /// Name Chat under the capsules: the chat can be renamed and is still "New Chat".
        var name = false
        /// [start-page] The Mac's start page: the intro sits just above the message box in the middle of the pane,
        /// says nothing where the bot has no description, and its face and name open the bots' menu (`botMenu`).
        var start = false

        /// The role shows only when it differs from the name; the description only when it differs from the role
        /// (`W:src/ui-bots/bot-intro.tsx`).
        static func lines(name: String, role: String?, about: String?) -> (role: String?, about: String?) {
            let title = (role ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let shownRole = !title.isEmpty && title.lowercased() != name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ? title : nil
            let text = (about ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (shownRole, !text.isEmpty && text != shownRole ? text : nil)
        }
    }

    var mode: Mode? { didSet { if mode != oldValue { apply() } } }
    var onRetry: (() -> Void)?
    // [talk] The intro's two capsules.
    var onTalk: (() -> Void)?
    var onInfo: (() -> Void)?
    /// Name Chat: the Rename Chat prompt, its field empty.
    var onName: (() -> Void)?
    /// [start-page] The bots the start page can change to (nil: the name is plain words). Asked for as the menu opens.
    var botMenu: (() -> UIMenu?)? { didSet { if case .empty = mode { apply() } } }
    private let botButton = UIButton(type: .custom)
    /// [portal] The start page as the desktop's empty chat (`PortalComposer.greeting`): "Welcome back." in the display
    /// face and a grey line asking what the bot should work on, left-aligned over the card's own column, 16 pt above
    /// it. No face; the line opens the bots' menu the face and name open in every other look.
    private var portalStart: Bool {
        guard case .empty(_, _, _, let intro) = mode else { return false }
        return intro.start && PortalComposer.drawsCard(ThemeTable.current.state)
    }
    /// [portal] The pane is under the desktop's 640 px, where its headline steps down (an unsized view is not).
    private var portalIsCompact: Bool {
        bounds.width > 0 && bounds.width * ChatMetrics.portalScreen < PortalComposer.greetingCompactBelow
    }
    private var portalCompact = false
    /// [portal] The card's column in this view: where `ChatViewController` puts the message box on the start page.
    private var portalColumn: (x: CGFloat, width: CGFloat) {
        let screen = ChatMetrics.portalScreen
        let width = PortalComposer.cardWidth(pane: bounds.width * screen, landing: true) / screen
        let x = max(((bounds.width - width) / 2).rounded(), ChatMetrics.composerSideDown - dp(4))
        return (x, max(0, min(width, bounds.width - 2 * x)))
    }
    /// [start-page] The gap between the intro and the message box under it.
    static let startGap: CGFloat = 28
    /// Room kept above the intro while the status pill shows over it ("Waking up…" on a new chat): squeezed by the keys,
    /// the intro's name sat 12 pt under the pill and read as part of it (owner 2026-11-22).
    var topClearance: CGFloat = 0 { didSet { if topClearance != oldValue { setNeedsLayout() } } }
    private let roleLabel = UILabel()
    private let capsules = UIStackView()
    private let talkButton = UIButton(configuration: .tinted()).hqPad()
    private let infoButton = UIButton(configuration: .tinted()).hqPad()
    private let nameButton = UIButton(configuration: .plain()).hqPad()

    private let skeleton = HQSkeletonView()
    private lazy var bubble = skeleton.addBar()
    private var lines: [UIView] = []
    private let stack = UIStackView()
    /// [backdrop] Under the intro on a chat background: a glass card, so the role and the grey words stay readable.
    private let card = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let head = HeadView(side: 80)
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let retryButton = UIButton(configuration: .hqPush()).hqPad()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        backgroundColor = .clear
        addSubview(skeleton)
        _ = bubble
        lines = (0..<3).map { _ in skeleton.addBar(radius: dp(8)) }
        skeleton.accessibilityElementsHidden = false
        skeleton.isAccessibilityElement = true
        skeleton.accessibilityLabel = "Loading messages"
        skeleton.accessibilityTraits = .updatesFrequently

        card.isUserInteractionEnabled = false
        card.isHidden = true
        card.cornerConfiguration = .corners(radius: .fixed(dp(24)))
        addSubview(card)
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = dp(10)
        addSubview(stack)
        head.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([head.widthAnchor.constraint(equalToConstant: dp(80)), head.heightAnchor.constraint(equalToConstant: dp(80))])
        titleLabel.font = HQFont.preferred(.title2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ChatPalette.label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityIdentifier = "chat.intro.title"
        bodyLabel.font = HQFont.preferred(.subheadline)
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyLabel.textColor = ChatPalette.label2
        bodyLabel.textAlignment = .center
        bodyLabel.numberOfLines = 0
        var retry = UIButton.Configuration.hqPush()
        retry.title = "Try Again"
        retry.image = UIImage(systemName: "arrow.clockwise")
        retry.imagePadding = 6
        retryButton.configuration = retry
        retryButton.accessibilityIdentifier = "chat.retry-open"
        retryButton.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
        // [talk] The role under the name and the two capsules under the text.
        roleLabel.font = HQFont.preferred(.subheadline)
        roleLabel.adjustsFontForContentSizeCategory = true
        roleLabel.textColor = ChatPalette.label2
        roleLabel.textAlignment = .center
        roleLabel.numberOfLines = 2
        roleLabel.isHidden = true
        func capsule(_ button: UIButton, _ title: String, _ symbol: String, _ id: String, _ run: @escaping () -> Void) {
            var config = UIButton.Configuration.tinted()
            config.title = title
            // Body-sized (17 pt at the default size) and growing with the title, as a fixed 17 pt did not.
            config.image = UIImage(systemName: symbol)
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
                .applying(UIImage.SymbolConfiguration(weight: .medium))
            config.imagePadding = 6
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: dp(10), leading: dp(20), bottom: dp(10), trailing: dp(20))
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: HQFont.system(ofSize: 15, weight: .semibold))
                return outgoing
            }
            button.configuration = config
            button.accessibilityIdentifier = id
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: dp(44)).isActive = true
            button.addAction(UIAction { _ in run() }, for: .touchUpInside)
        }
        capsule(talkButton, "Talk", "waveform", "chat.intro.talk") { [weak self] in self?.onTalk?() }
        capsule(infoButton, "Bot Info", "info.circle", "chat.intro.info") { [weak self] in self?.onInfo?() }
        capsules.spacing = dp(10)
        capsules.addArrangedSubview(talkButton)
        capsules.addArrangedSubview(infoButton)
        capsules.isHidden = true
        // Quieter than the capsules: tint text, no fill, the same 44 pt touch height.
        var name = UIButton.Configuration.plain()
        name.title = "Name Chat"
        name.image = UIImage(systemName: "pencil")
        name.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .subheadline)
            .applying(UIImage.SymbolConfiguration(weight: .medium))
        name.imagePadding = 5
        name.contentInsets = NSDirectionalEdgeInsets(top: dp(10), leading: dp(14), bottom: dp(10), trailing: dp(14))
        name.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: HQFont.system(ofSize: 15, weight: .medium))
            return outgoing
        }
        nameButton.configuration = name
        nameButton.accessibilityIdentifier = "chat.intro.name"
        // Its label is its title, so "Tap Name Chat" (Voice Control) finds it; the hint says what it names.
        nameButton.accessibilityHint = "Names this chat"
        nameButton.heightAnchor.constraint(greaterThanOrEqualToConstant: dp(44)).isActive = true
        nameButton.addAction(UIAction { [weak self] _ in self?.onName?() }, for: .touchUpInside)
        nameButton.isHidden = true
        for view in [head, titleLabel, roleLabel, bodyLabel, capsules, nameButton, retryButton] as [UIView] { stack.addArrangedSubview(view) }
        // [start-page] Over the face and the name: a click opens the bots' menu.
        botButton.showsMenuAsPrimaryAction = true
        botButton.isHidden = true
        botButton.accessibilityIdentifier = "chat.start.bot"
        botButton.accessibilityHint = "Chooses another bot"
        botButton.layer.cornerRadius = dp(14)
        botButton.layer.cornerCurve = .continuous
        botButton.addInteraction(UIPointerInteraction())
        botButton.addAction(UIAction { [weak self] _ in self?.botButton.backgroundColor = nil }, for: .menuActionTriggered)
        addSubview(botButton)
        stack.setCustomSpacing(dp(16), after: head)
        stack.setCustomSpacing(dp(4), after: titleLabel)
        stack.setCustomSpacing(dp(16), after: bodyLabel)
        stack.setCustomSpacing(dp(4), after: capsules)
        stack.setCustomSpacing(dp(20), after: nameButton)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ChatPlaceholderView, _) in
            view.fitCapsuleCorners()
            if case .empty = view.mode { view.apply() }   // [portal] the start page's words follow the look
            view.setNeedsLayout()
        }
        fitCapsuleCorners()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: ChatPlaceholderView, _) in
            view.arrangeCapsules()
            if view.portalStart { view.apply() }   // [portal] the greeting's fonts are built in `apply`
        }
        arrangeCapsules()
    }

    /// [Mac AAA 2026-11-16] Talk and Bot Info in the Desktop Look on the Mac: the look's 4 pt corners, not iOS's capsule
    /// (the only round buttons left in a flat, square-cornered chat).
    private func fitCapsuleCorners() {
        let desktop = Theme.isDesktop && DeviceWord.isMac
        for button in [talkButton, infoButton] {
            guard var config = button.configuration else { continue }
            config.cornerStyle = desktop ? .fixed : .capsule
            config.background.cornerRadius = desktop ? DesktopRows.radius : 0
            button.configuration = config
        }
    }
    /// [settings] Whether the skeleton's light is running (tests).
    var isShimmering: Bool { skeleton.isShining }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// What the intro left out to fit its room (see layoutSubviews), shown again before each fitting.
    private var squeezed: [UIView] = []

    private func apply() {
        unsqueeze()
        let loading = mode == .loading
        let portal = portalStart
        stack.alignment = portal ? .leading : .center
        for label in [titleLabel, roleLabel, bodyLabel] { label.textAlignment = portal ? .natural : .center }
        bodyLabel.textColor = portal ? ChatPalette.label3 : ChatPalette.label2
        skeleton.isHidden = !loading
        stack.isHidden = loading || mode == nil || mode == .blank
        // [settings] Intro Splash off: the area is empty, but not silent.
        isAccessibilityElement = mode == .blank
        accessibilityLabel = mode == .blank ? "No messages yet" : nil
        accessibilityIdentifier = mode == .blank ? "chat.intro.off" : nil
        switch mode {
        case .failed(let reason):
            head.isHidden = true
            titleLabel.text = "Couldn’t Load This Chat"
            titleLabel.font = HQFont.preferred(.title2)
            bodyLabel.text = reason
            bodyLabel.font = HQFont.preferred(.subheadline)
            bodyLabel.numberOfLines = 0
            retryButton.isHidden = false
            roleLabel.isHidden = true
            capsules.isHidden = true
            nameButton.isHidden = true
            stack.setCustomSpacing(dp(10), after: titleLabel)
            bodyLabel.isHidden = false
            botButton.isHidden = true
        case .empty(let name, let raw, let profile, let intro):
            head.isHidden = false
            head.configure(raw: raw, profile: profile)
            // [start-page] The name with a small chevron while it opens the bots' menu.
            let switches = intro.start && botMenu != nil
            if switches {
                let words = NSMutableAttributedString(string: name + " ")
                if let mark = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)) {
                    let attachment = NSTextAttachment(image: mark.withRenderingMode(.alwaysTemplate))
                    attachment.bounds = CGRect(x: 0, y: 1, width: 12, height: 7)
                    let chevron = NSMutableAttributedString(attachment: attachment)
                    chevron.addAttribute(.foregroundColor, value: ChatPalette.label3, range: NSRange(location: 0, length: chevron.length))
                    words.append(chevron)
                }
                titleLabel.attributedText = words
            } else {
                titleLabel.attributedText = nil
                titleLabel.text = name
            }
            // The bot's name in Title 2. [portal] Portal's start page replaces it with the desktop's greeting
            // (`applyPortalStart`), which brings its own display font.
            titleLabel.font = HQFont.preferred(.title2)
            botButton.isHidden = !switches
            botButton.accessibilityLabel = name
            botButton.menu = switches ? UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.botMenu?()?.children ?? [])
            }]) : nil
            retryButton.isHidden = true
            if portal {
                applyPortalStart(name: name, switches: switches)
                break
            }
            // [talk] Who the bot is, then the two ways to start (§5.6).
            let lines = Intro.lines(name: name, role: intro.role, about: intro.about)
            roleLabel.text = lines.role
            roleLabel.isHidden = lines.role == nil
            bodyLabel.text = lines.about ?? "No messages yet. Say hello."
            bodyLabel.isHidden = intro.start && lines.about == nil
            bodyLabel.font = HQFont.preferred(lines.about == nil ? .subheadline : .footnote)
            bodyLabel.numberOfLines = lines.about == nil ? 0 : 4
            stack.setCustomSpacing(lines.role == nil ? 10 : 4, after: titleLabel)
            talkButton.isHidden = !intro.talk
            talkButton.accessibilityLabel = "Talk with \(name)"
            infoButton.isHidden = !intro.info
            capsules.isHidden = !intro.talk && !intro.info
            nameButton.isHidden = !intro.name
        default:
            break
        }
        setNeedsLayout()
    }

    /// [portal] The desktop's greeting (app/discovery/discovery.css:909-1024): the display title at 40 pt, 30 in a
    /// pane under 640, over a 14 pt line in the tertiary ink.
    private func applyPortalStart(name: String, switches: Bool) {
        head.isHidden = true
        roleLabel.isHidden = true
        capsules.isHidden = true
        nameButton.isHidden = true
        portalCompact = portalIsCompact
        let size = portalCompact ? PortalComposer.greetingCompactSize : PortalComposer.greetingSize
        let font = HQFont.displayTitle(size) ?? HQFont.preferred(.title2)
        titleLabel.attributedText = NSAttributedString(string: PortalComposer.greeting, attributes: [
            .font: font, .kern: HQFont.portalDisplayKern, .foregroundColor: ChatPalette.label,
        ])
        // Through Dynamic Type as the line it replaces was (Subheadline), not UI Scale alone.
        let lineFont = HQFont.scaled(PortalComposer.greetingLineSize, like: .subheadline)
        let line = NSMutableAttributedString(string: PortalComposer.greetingLine(bot: name), attributes: [.font: lineFont])
        if switches, let mark = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)) {
            let attachment = NSTextAttachment(image: mark.withRenderingMode(.alwaysTemplate))
            attachment.bounds = CGRect(x: 0, y: 1, width: 11, height: 6)
            line.append(NSAttributedString(string: " "))
            line.append(NSAttributedString(attachment: attachment))
        }
        line.addAttribute(.foregroundColor, value: ChatPalette.label3, range: NSRange(location: 0, length: line.length))
        bodyLabel.attributedText = line
        bodyLabel.isHidden = false
        bodyLabel.numberOfLines = 0
        stack.setCustomSpacing(ChatMetrics.portalPoints(PortalComposer.greetingGap), after: titleLabel)
        botButton.accessibilityLabel = name
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let portal = portalStart
        if portal, portalIsCompact != portalCompact { apply() }   // the headline's size follows the pane
        let side = portal ? portalColumn.x : ChatMetrics.sideInset
        let column = portal ? portalColumn.width : bounds.width - 2 * side
        // [Mac AAA 2026-11-16] The skeleton keeps to the reading column the rows will draw in (centred, at most
        // `ReadableColumn.maxWidth`), its lines no wider than a reply and its bubble no wider than yours: in a wide
        // window they ran from edge to edge of the pane, wider than anything that then took their place.
        let reading = DeviceWord.isMac ? ReadableColumn.fit(pane: bounds.width) : (width: bounds.width, margin: 0)
        let start = reading.margin + side, end = reading.margin + reading.width - side
        let lineRoom = min(end - start, ChatMetrics.replyMaxWidth)
        let bubbleRoom = DeviceWord.isMac ? min(end - start, ChatMetrics.userMaxWidth) : end - start
        // The skeleton sits at the transcript's bottom, where the newest messages will be.
        let lineH: CGFloat = 16, lineGap: CGFloat = 10
        let widths: [CGFloat] = [0.78, 0.64, 0.4]
        var y = bounds.height
        for (i, line) in lines.enumerated().reversed() {
            y -= lineH
            line.frame = CGRect(x: start, y: y, width: (lineRoom * widths[i]).rounded(), height: lineH)
            if i > 0 { y -= lineGap }
        }
        y -= 18 + 48
        let bubbleW = (bubbleRoom * 0.56).rounded()
        bubble.frame = CGRect(x: end - bubbleW, y: y, width: bubbleW, height: dp(48))
        bubble.layer.cornerRadius = ChatMetrics.bubbleRadius   // here, not once: it follows Theme › Bubble Corners
        skeleton.frame = bounds
        skeleton.setNeedsLayout()   // its light follows the bars just placed
        // Short of room (the keys up on a new chat, the Talk tip over the composer), the intro leaves out the face, then
        // the words about the bot, then its role, so its buttons stay above what's docked under it and take taps.
        // [motion] This pass runs inside the keyboard's animation. Measure without animating, then change only the rows
        // whose state really changes: a row leaving fades as the stack folds it away (and one coming back fades in as it
        // opens), in the same curve as the card. Hiding the face with no fade left it drawn whole above the shrinking card
        // until the keys settled, then it vanished.
        let verticalInset: CGFloat = Backdrop.chats.showsPicture ? 20 : 0
        let topInset = verticalInset + topClearance
        let availableHeight = max(0, bounds.height - verticalInset - topInset)
        var fit: CGSize = .zero
        var drop: [UIView] = []
        let was = squeezed
        UIView.performWithoutAnimation {
            let fitting = { self.stack.systemLayoutSizeFitting(CGSize(width: column, height: UIView.layoutFittingCompressedSize.height),
                                                               withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel) }
            was.forEach { $0.isHidden = false }
            fit = fitting()
            if case .empty = mode {
                for view in [head, bodyLabel, roleLabel] as [UIView] where fit.height > availableHeight && !view.isHidden {
                    view.isHidden = true
                    drop.append(view)
                    fit = fitting()
                }
            }
            // Back to what's on screen, so the changes below are the only ones the keyboard's curve sees.
            drop.forEach { $0.isHidden = false }
            was.forEach { $0.isHidden = true }
        }
        // The fade runs on its own short clock: out before the card's edge reaches the folding row, back in once the
        // row has mostly opened, so nothing is drawn past the card mid-motion. The fold itself rides the keyboard.
        let fade: UIView.AnimationOptions = [.overrideInheritedDuration, .overrideInheritedCurve, .beginFromCurrentState, .allowUserInteraction]
        for view in was where !drop.contains(view) {
            view.isHidden = false
            UIView.animate(withDuration: 0.18, delay: 0.12, options: fade.union(.curveEaseIn)) { view.alpha = 1 }   // motion-ok: opacity only
        }
        for view in drop where !was.contains(view) {
            UIView.animate(withDuration: 0.1, delay: 0, options: fade.union(.curveEaseOut)) { view.alpha = 0 }   // motion-ok: opacity only
            view.isHidden = true
        }
        squeezed = drop
        var starts = false
        if case .empty(_, _, _, let intro) = mode { starts = intro.start }
        // [start-page] On the start page the intro rests on the message box under it, not in the middle of its room.
        // [portal] 16 pt over the card, which stands `dp(3)` above the message box's own top.
        let startGap = portal ? ChatMetrics.portalPoints(PortalComposer.greetingGap) + dp(3) : dp(Self.startGap)
        let top = starts ? bounds.height - fit.height - startGap : (bounds.height - fit.height) / 2 - 20
        stack.frame = CGRect(x: side, y: max(topInset, top.rounded()), width: column, height: fit.height.rounded(.up))
        placeCard()
        if !botButton.isHidden {
            stack.layoutIfNeeded()
            // [portal] Over the line that names the bot (the headline when the line was left out for room).
            let parts: [UIView] = portal ? [bodyLabel.isHidden ? titleLabel : bodyLabel] : [head, titleLabel]
            let shown = parts.filter { !$0.isHidden }.map { $0.convert($0.bounds, to: self) }
            let pad: (x: CGFloat, y: CGFloat) = portal ? (dp(8), dp(12)) : (dp(18), dp(10))
            botButton.frame = shown.dropFirst().reduce(shown.first ?? .zero) { $0.union($1) }.insetBy(dx: -pad.x, dy: -pad.y)
        }
    }

    private func unsqueeze() {
        squeezed.forEach { $0.isHidden = false; $0.alpha = 1 }
        squeezed = []
    }

    /// [backdrop] The card hugs what the intro shows (the stack spans the column; its rows are centred in it), 20 pt
    /// around it. Only on a chat background: on the page the intro stays as it was.
    private func placeCard() {
        card.isHidden = stack.isHidden || !Backdrop.chats.showsPicture
        guard !card.isHidden else { return }
        stack.layoutIfNeeded()
        let shown = stack.arrangedSubviews.filter { !$0.isHidden }.map(\.frame)
        guard let first = shown.first else { return card.isHidden = true }
        let content = shown.dropFirst().reduce(first) { $0.union($1) }.offsetBy(dx: stack.frame.minX, dy: stack.frame.minY)
        card.frame = content.insetBy(dx: -dp(20), dy: -dp(20)).intersection(bounds.insetBy(dx: dp(8), dy: 0))
    }

    /// [talk] Side by side; one above the other at accessibility text sizes.
    private func arrangeCapsules() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        capsules.axis = large ? .vertical : .horizontal
        capsules.alignment = large ? .fill : .center
        setNeedsLayout()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Only Retry, the intro's two capsules and Name Chat take touches; the rest lets the transcript (and keyboard
        // dismissal) work underneath.
        let hit = super.hitTest(point, with: event)
        guard let hit else { return nil }
        return [retryButton, talkButton, infoButton, nameButton, botButton].contains { hit.isDescendant(of: $0) } ? hit : nil
    }
}
