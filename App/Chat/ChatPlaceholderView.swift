// What the transcript shows while it has no rows (spec 06 §4.2, spec 03 §4.7):
// - loading: a skeleton at the bottom of the transcript — one trailing 56 %-wide, 48 pt bubble and three leading 16 pt
//   lines in the one placeholder (`HQSkeleton`: its fill and its light; never a spinner on white);
// - failed: the reason and Retry (the composer stays);
// - empty: the bot's intro — an 80 pt head, the name in Title 2 and a line under it; [talk] its role and description
//   when the bot has them, and two tinted capsules, Talk and Bot Info (docs/spec/3x-talk.md §5.6); under them, while the
//   chat has no name of its own, a plain Name Chat (owner 2026-10-30: "a shortcut here to name the session").

import UIKit

final class ChatPlaceholderView: UIView, UITextFieldDelegate {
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
        /// Drafts offered on an idle, empty chat.
        var starters: [ChatStarter] = []
        var hasDraft = false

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
    var onStarter: ((ChatStarter) -> Void)?
    // [talk] The intro's two capsules.
    var onTalk: (() -> Void)?
    var onInfo: (() -> Void)?
    /// Name Chat: notified when the intro's Name Chat shortcut is tapped.
    var onName: (() -> Void)?
    /// Name Chat: commits a name typed inline in the intro's morphed field. When set, tapping Name Chat expands in place
    /// instead of opening a modal alert.
    var onCommitName: ((String) -> Void)?
    /// Whether the inline Name Chat field is currently open in the intro.
    var isNamingChat: Bool { !nameEditor.isHidden }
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
    private var starterList: ChatStartersView?
    private let capsules = UIStackView()
    private let talkButton = UIButton(configuration: .tinted()).hqPad()
    private let infoButton = UIButton(configuration: .tinted()).hqPad()
    private let nameButton = UIButton(configuration: .plain()).hqPad()
    private let nameEditor = UIView()
    private let nameField = UITextField()
    private let nameSaveButton = UIButton(type: .system)
    private let nameCancelButton = UIButton(type: .system)
    private var isCommittingName = false

    private let skeleton = HQSkeletonView()
    private lazy var bubble = skeleton.addBar()
    private var lines: [UIView] = []
    private let stack = UIStackView()
    /// [backdrop] Under the intro on a chat background: a glass card, so the role and the grey words stay readable.
    private let card = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let head = HeadView(side: 80)
    private let titleLabel = UILabel()
    #if targetEnvironment(macCatalyst)
    private let startGreeting = UILabel()
    #endif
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
        nameButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onName?()
            if self.onCommitName != nil { self.beginNamingChat() }
        }, for: .touchUpInside)
        nameButton.isHidden = true

        // Inline morph for Name Chat: replaces the button in place with a slim pill/rounded field, Save ✓ and Cancel ✕.
        nameEditor.translatesAutoresizingMaskIntoConstraints = false
        nameEditor.layer.cornerCurve = .continuous
        nameEditor.isHidden = true
        nameEditor.accessibilityIdentifier = "chat.intro.name.editor"

        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.placeholder = "Chat Name"
        nameField.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: HQFont.system(ofSize: 15, weight: .regular))
        nameField.adjustsFontForContentSizeCategory = true
        nameField.textColor = ChatPalette.label
        nameField.tintColor = ChatPalette.caret
        nameField.autocapitalizationType = .sentences
        nameField.autocorrectionType = .yes
        nameField.returnKeyType = .done
        nameField.delegate = self
        nameField.accessibilityLabel = "Chat Name"
        nameField.accessibilityIdentifier = "rename.field"
        nameField.addAction(UIAction { [weak self] _ in self?.updateNameSaveState() }, for: .editingChanged)

        nameSaveButton.translatesAutoresizingMaskIntoConstraints = false
        nameSaveButton.accessibilityLabel = "Save"
        nameSaveButton.accessibilityIdentifier = "chat.intro.name.save"
        nameSaveButton.addAction(UIAction { [weak self] _ in self?.commitNamingChat() }, for: .touchUpInside)

        nameCancelButton.translatesAutoresizingMaskIntoConstraints = false
        nameCancelButton.accessibilityLabel = "Cancel"
        nameCancelButton.accessibilityIdentifier = "chat.intro.name.cancel"
        nameCancelButton.addAction(UIAction { [weak self] _ in self?.cancelNamingChat() }, for: .touchUpInside)

        nameEditor.addSubview(nameField)
        nameEditor.addSubview(nameSaveButton)
        nameEditor.addSubview(nameCancelButton)

        let editorWidth = nameEditor.widthAnchor.constraint(equalToConstant: dp(300))
        editorWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            editorWidth,
            nameEditor.heightAnchor.constraint(equalToConstant: dp(44)),
            nameField.leadingAnchor.constraint(equalTo: nameEditor.leadingAnchor, constant: dp(16)),
            nameField.centerYAnchor.constraint(equalTo: nameEditor.centerYAnchor),
            nameField.trailingAnchor.constraint(equalTo: nameSaveButton.leadingAnchor, constant: -dp(6)),
            nameSaveButton.widthAnchor.constraint(equalToConstant: dp(30)),
            nameSaveButton.heightAnchor.constraint(equalToConstant: dp(30)),
            nameSaveButton.centerYAnchor.constraint(equalTo: nameEditor.centerYAnchor),
            nameSaveButton.trailingAnchor.constraint(equalTo: nameCancelButton.leadingAnchor, constant: -dp(4)),
            nameCancelButton.widthAnchor.constraint(equalToConstant: dp(30)),
            nameCancelButton.heightAnchor.constraint(equalToConstant: dp(30)),
            nameCancelButton.centerYAnchor.constraint(equalTo: nameEditor.centerYAnchor),
            nameCancelButton.trailingAnchor.constraint(equalTo: nameEditor.trailingAnchor, constant: -dp(8)),
        ])

        for view in [head, titleLabel, roleLabel, bodyLabel, capsules, nameButton, nameEditor, retryButton] as [UIView] {
            stack.addArrangedSubview(view)
        }
        #if targetEnvironment(macCatalyst)
        startGreeting.text = "Where should we start?"
        startGreeting.textColor = ChatPalette.label
        startGreeting.textAlignment = .center
        startGreeting.numberOfLines = 0
        startGreeting.adjustsFontForContentSizeCategory = true
        startGreeting.accessibilityIdentifier = "chat.start.greeting"
        startGreeting.accessibilityTraits.insert(.header)
        startGreeting.isHidden = true
        stack.insertArrangedSubview(startGreeting, at: 1)
        stack.setCustomSpacing(dp(8), after: startGreeting)
        #endif
        nameEditor.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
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
        stack.setCustomSpacing(dp(20), after: nameEditor)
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
    /// (the only round buttons left in a flat, square-cornered chat). Also styles the inline Name Chat editor.
    private func fitCapsuleCorners() {
        let desktop = Theme.isDesktop && DeviceWord.isMac
        for button in [talkButton, infoButton] {
            guard var config = button.configuration else { continue }
            config.cornerStyle = desktop ? .fixed : .capsule
            config.background.cornerRadius = desktop ? DesktopRows.radius : 0
            button.configuration = config
        }
        let editorDesktop = Theme.isDesktop
        nameEditor.backgroundColor = editorDesktop ? ChatPalette.editor : ChatPalette.elevated
        nameEditor.layer.cornerRadius = editorDesktop ? DesktopRows.radius + 3 : dp(22)
        nameEditor.layer.borderWidth = 1.5
        nameEditor.layer.borderColor = ChatPalette.tint.withAlphaComponent(0.68).resolvedColor(with: traitCollection).cgColor

        var cancel = UIButton.Configuration.plain()
        cancel.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cancel.baseForegroundColor = ChatPalette.label2
        cancel.cornerStyle = editorDesktop ? .fixed : .capsule
        cancel.background.cornerRadius = editorDesktop ? DesktopRows.radius + 1 : 0
        cancel.contentInsets = .zero
        nameCancelButton.configuration = cancel

        updateNameSaveState()
    }

    private func updateNameSaveState() {
        let trimmed = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let savable = !ChatMenus.isUnnamed(trimmed)
        nameSaveButton.isEnabled = savable
        let editorDesktop = Theme.isDesktop
        var save = UIButton.Configuration.filled()
        save.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        save.baseBackgroundColor = savable ? ChatPalette.tint : ChatPalette.fill3
        save.baseForegroundColor = savable ? ChatPalette.onTint : ChatPalette.label3
        save.cornerStyle = editorDesktop ? .fixed : .capsule
        save.background.cornerRadius = editorDesktop ? DesktopRows.radius + 1 : 0
        save.contentInsets = .zero
        nameSaveButton.configuration = save
    }

    /// Expands the intro's Name Chat button into the inline text field and focuses it.
    func beginNamingChat() {
        guard case .empty(_, _, _, let intro) = mode, intro.name, nameEditor.isHidden else { return }
        nameField.text = ""
        updateNameSaveState()
        let animate = window != nil && !HQMotion.reduced
        let show = {
            self.nameButton.isHidden = true
            self.nameEditor.isHidden = false
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
        if animate {
            nameEditor.alpha = 0
            nameEditor.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            show()
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {   // motion-ok: `animate` is false under Reduce Motion
                self.nameEditor.alpha = 1
                self.nameEditor.transform = .identity
            }
        } else {
            nameEditor.alpha = 1
            nameEditor.transform = .identity
            show()
        }
        nameField.becomeFirstResponder()
    }

    /// Collapses the inline Name Chat editor back to the plain Name Chat button without saving.
    func cancelNamingChat() {
        guard !nameEditor.isHidden else { return }
        endNaming(restoreButton: introAllowsNaming)
    }

    private var introAllowsNaming: Bool {
        if case .empty(_, _, _, let intro) = mode { return intro.name }
        return false
    }

    private func commitNamingChat() {
        let typed = nameField.text ?? ""
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ChatMenus.isUnnamed(trimmed), !isCommittingName else { return }
        isCommittingName = true
        endNaming(restoreButton: false)
        onCommitName?(typed)
        isCommittingName = false
    }

    private func endNaming(restoreButton: Bool) {
        if nameField.isFirstResponder { nameField.resignFirstResponder() }
        nameField.text = ""
        nameEditor.alpha = 1
        nameEditor.transform = .identity
        nameEditor.isHidden = true
        nameButton.isHidden = !restoreButton
        updateNameSaveState()
        setNeedsLayout()
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isNamingChat else { return nil }
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleInlineEscape))
        esc.wantsPriorityOverSystemBehavior = true
        return [esc]
    }

    @objc private func handleInlineEscape() { cancelNamingChat() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if nameSaveButton.isEnabled { commitNamingChat() }
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard !isCommittingName, !nameEditor.isHidden else { return }
        if (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cancelNamingChat()
        }
    }
    /// [settings] Whether the skeleton's light is running (tests).
    var isShimmering: Bool { skeleton.isShining }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// What the intro left out to fit its room (see layoutSubviews), shown again before each fitting.
    private var squeezed: [UIView] = []

    private func apply() {
        unsqueeze()
        starterList?.removeFromSuperview()
        starterList = nil
        titleLabel.accessibilityCustomActions = nil
        #if targetEnvironment(macCatalyst)
        startGreeting.isHidden = true
        #endif
        stack.setCustomSpacing(dp(10), after: roleLabel)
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
            endNaming(restoreButton: false)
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
            #if targetEnvironment(macCatalyst)
            // Keep the picker in place while the draft is edited and its suggestions are gone.
            if intro.start && IntroSplash.isOn && (!intro.starters.isEmpty || intro.hasDraft) {
                startGreeting.font = HQFont.preferred(.largeTitle).pagesWeight(.semibold)
                startGreeting.isHidden = false
                titleLabel.font = HQFont.preferred(.callout).pagesWeight(.medium)
            }
            #endif
            // [talk] Who the bot is, then the two ways to start (§5.6).
            let lines = Intro.lines(name: name, role: intro.role, about: intro.about)
            roleLabel.text = lines.role
            roleLabel.isHidden = lines.role == nil
            bodyLabel.text = lines.about ?? "No messages yet. Say hello."
            bodyLabel.isHidden = lines.about == nil && (intro.start || intro.hasDraft || !intro.starters.isEmpty)
            bodyLabel.font = HQFont.preferred(lines.about == nil ? .subheadline : .footnote)
            bodyLabel.numberOfLines = lines.about == nil ? 0 : 4
            stack.setCustomSpacing(lines.role == nil ? 10 : 4, after: titleLabel)
            if !intro.starters.isEmpty, !intro.start {
                titleLabel.text = "Where should we start?"
                titleLabel.font = HQFont.preferred(.title2).pagesWeight(.semibold)
                roleLabel.text = [name, lines.role].compactMap { $0 }.joined(separator: " · ")
                roleLabel.isHidden = false
                stack.setCustomSpacing(dp(4), after: titleLabel)
                stack.setCustomSpacing(dp(lines.about == nil ? 20 : 10), after: roleLabel)
                let list = ChatStartersView(intro.starters)
                list.onPick = { [weak self] in self?.onStarter?($0) }
                let index = stack.arrangedSubviews.firstIndex(of: capsules) ?? stack.arrangedSubviews.count
                stack.insertArrangedSubview(list, at: index)
                let width = list.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -dp(40))
                #if targetEnvironment(macCatalyst)
                // A regular empty chat keeps its composer at the foot and its actions with the intro.
                // Keep these rows readable across a wide pane; the launch page has its own cards.
                width.priority = .defaultHigh
                list.widthAnchor.constraint(lessThanOrEqualToConstant: dp(490)).isActive = true
                #endif
                width.isActive = true
                starterList = list
            }
            talkButton.isHidden = !intro.talk
            talkButton.accessibilityLabel = "Talk with \(name)"
            infoButton.isHidden = !intro.info
            capsules.isHidden = !intro.talk && !intro.info
            if !intro.name {
                endNaming(restoreButton: false)
            } else {
                nameButton.isHidden = isNamingChat
            }
        default:
            endNaming(restoreButton: false)
        }
        setNeedsLayout()
    }

    /// [portal] The desktop's greeting (app/discovery/discovery.css:909-1024): the display title at 40 pt, 30 in a
    /// pane under 640, over a 14 pt line in the tertiary ink.
    private func applyPortalStart(name: String, switches: Bool) {
        head.isHidden = true
        roleLabel.isHidden = true
        capsules.isHidden = true
        endNaming(restoreButton: false)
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
        // Short of room (the keys up on a new chat, the Talk tip over the composer), leave out the starters, the face,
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
                var optionalRows: [UIView?] = [starterList, head, bodyLabel, roleLabel]
                #if targetEnvironment(macCatalyst)
                optionalRows.append(startGreeting)
                #endif
                for case let view? in optionalRows where !view.isHidden && (fit.height > availableHeight || (view === starterList && isNamingChat)) {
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
        // VoiceOver can still reach the same editable drafts when large type leaves no room for the rows.
        if let starterList, starterList.isHidden, !isNamingChat, case .empty(_, _, _, let intro) = mode {
            if titleLabel.accessibilityCustomActions == nil {
                titleLabel.accessibilityCustomActions = intro.starters.map { starter in
                    UIAccessibilityCustomAction(name: "Insert draft for \(starter.title)") { [weak self] _ in
                        guard let self, let onStarter = self.onStarter else { return false }
                        onStarter(starter)
                        return true
                    }
                }
            }
        } else {
            titleLabel.accessibilityCustomActions = nil
        }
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
        // Only controls take touches. Let the transcript and keyboard dismissal work underneath.
        let hit = super.hitTest(point, with: event)
        guard let hit else { return nil }
        if let starterList, hit is UIButton, hit.isDescendant(of: starterList) { return hit }
        return [retryButton, talkButton, infoButton, nameButton, nameEditor, botButton].contains { hit.isDescendant(of: $0) } ? hit : nil
    }
}
