import UIKit

/// Inline bottom "Ask" bar for opened artifacts (`HTMLPageSheet`, `ArtifactTextViewController`): lets the user ask a
/// question or request an edit about the open artifact without leaving it or entering element-picker Comment mode.
/// Respects horizontal safe areas (iPhone Duo's vertical status/bar column) and follows the keyboard.
final class ArtifactAskBar: UIView, UITextViewDelegate {
    var onSend: ((String) -> Void)?

    private let backdrop = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let desktopPlate = UIView()
    private let field = UITextView()
    private let placeholder = UILabel()
    private let sendButton = UIButton(type: .system).hqPad()
    private var fieldHeight: NSLayoutConstraint!
    private var themeObserver: NSObjectProtocol?

    private static let minFieldHeight: CGFloat = MacIdiom.pt(28)
    private static let maxLines: CGFloat = 4
    private static let sendSide: CGFloat = MacIdiom.pt(30)

    /// Formats the user's question/edit request for the artifact's bot, plus the shorter chat bubble display text.
    nonisolated static func message(_ question: String, file: String, path: String? = nil, isPage: Bool) -> (text: String, display: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = "On \(file):\n\(trimmed)"
        var extra: [String] = []
        if let path, !path.isEmpty, path != file {
            extra.append("(File path: \(path))")
        }
        if isPage {
            extra.append("If this asks to change the page, update the file in place.")
        }
        let text = extra.isEmpty ? display : display + "\n" + extra.joined(separator: "\n")
        return (text, display)
    }

    init(botName: String?) {
        super.init(frame: .zero)
        accessibilityIdentifier = "artifact.ask.bar"

        backdrop.translatesAutoresizingMaskIntoConstraints = false
        backdrop.cornerConfiguration = .corners(radius: .fixed(dp(22)))
        addSubview(backdrop)

        desktopPlate.translatesAutoresizingMaskIntoConstraints = false
        desktopPlate.layer.cornerCurve = .continuous
        desktopPlate.layer.cornerRadius = HQShape.radius(14, .card)
        desktopPlate.layer.borderWidth = HQShape.hairline
        addSubview(desktopPlate)

        field.translatesAutoresizingMaskIntoConstraints = false
        field.font = HQFont.preferred(.body)
        field.adjustsFontForContentSizeCategory = true
        field.backgroundColor = .clear
        field.textColor = ChatPalette.label
        field.tintColor = ChatPalette.caret
        field.textContainerInset = UIEdgeInsets(top: dp(4), left: 0, bottom: dp(4), right: 0)
        field.textContainer.lineFragmentPadding = 0
        field.isScrollEnabled = false
        field.delegate = self
        field.accessibilityLabel = Self.placeholderText(for: botName)
        field.accessibilityIdentifier = "artifact.ask.field"
        addSubview(field)

        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.text = Self.placeholderText(for: botName)
        placeholder.font = field.font
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = ChatPalette.label3
        placeholder.lineBreakMode = .byTruncatingTail
        placeholder.isAccessibilityElement = false
        addSubview(placeholder)

        var look = UIButton.Configuration.filled()
        look.image = UIImage(systemName: "arrow.up",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(13), weight: .bold))
        look.cornerStyle = .capsule
        look.baseBackgroundColor = ChatPalette.tintFill
        look.baseForegroundColor = ChatPalette.onTintFill
        look.contentInsets = .zero
        sendButton.configuration = look
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.isEnabled = false
        sendButton.accessibilityLabel = "Send"
        sendButton.accessibilityIdentifier = "artifact.ask.send"
        sendButton.addAction(UIAction { [weak self] _ in self?.submit() }, for: .primaryActionTriggered)
        #if targetEnvironment(macCatalyst)
        PointerEffects.surface(sendButton, capsule: true)
        #endif
        addSubview(sendButton)

        fieldHeight = field.heightAnchor.constraint(equalToConstant: Self.minFieldHeight)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            desktopPlate.topAnchor.constraint(equalTo: topAnchor),
            desktopPlate.bottomAnchor.constraint(equalTo: bottomAnchor),
            desktopPlate.leadingAnchor.constraint(equalTo: leadingAnchor),
            desktopPlate.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.topAnchor.constraint(equalTo: topAnchor, constant: dp(6)),
            field.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(6)),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(14)),
            field.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -dp(8)),
            fieldHeight,
            placeholder.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: field.trailingAnchor),
            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(6)),
            sendButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(6)),
            sendButton.widthAnchor.constraint(equalToConstant: Self.sendSide),
            sendButton.heightAnchor.constraint(equalToConstant: Self.sendSide),
        ])

        applyLook()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self,
                                 UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (bar: ArtifactAskBar, _) in
            bar.applyLook()
            bar.refit()
        }
        themeObserver = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyLook() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
    }

    var text: String {
        get { field.text ?? "" }
        set {
            field.text = newValue
            textViewDidChange(field)
        }
    }

    var isInputFocused: Bool { field.isFirstResponder }

    func dismissKeyboard() {
        if field.isFirstResponder { field.resignFirstResponder() }
    }

    static func placeholderText(for botName: String?) -> String {
        let name = (botName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.lowercased() == "the bot" { return "Ask about this artifact…" }
        return "Ask \(name)…"
    }

    private func applyLook() {
        let desktop = Theme.isDesktop
        backdrop.isHidden = desktop
        desktopPlate.isHidden = !desktop
        if desktop {
            desktopPlate.backgroundColor = ChatPalette.editor
            desktopPlate.layer.borderColor = HQPalette.separator.resolvedColor(with: traitCollection).cgColor
        } else {
            let effect = UIGlassEffect(style: .regular)
            if traitCollection.userInterfaceStyle == .dark {
                effect.tintColor = UIColor.black.withAlphaComponent(0.32)
            }
            backdrop.effect = effect
        }
        field.textColor = ChatPalette.label
        field.tintColor = ChatPalette.caret
        placeholder.textColor = ChatPalette.label3
        var look = sendButton.configuration
        look?.baseBackgroundColor = ChatPalette.tintFill
        look?.baseForegroundColor = ChatPalette.onTintFill
        sendButton.configuration = look
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refit()
    }

    private func refit() {
        let width = field.bounds.width
        guard width > 0 else { return }
        let lineHeight = field.font?.lineHeight ?? 20
        let maxHeight = ceil(lineHeight * Self.maxLines + field.textContainerInset.top + field.textContainerInset.bottom)
        let needed = ceil(field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let clamped = max(Self.minFieldHeight, min(needed, maxHeight))
        field.isScrollEnabled = needed > maxHeight
        if abs(fieldHeight.constant - clamped) > 0.5 {
            fieldHeight.constant = clamped
            invalidateIntrinsicContentSize()
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        let trimmed = (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        placeholder.isHidden = !(textView.text ?? "").isEmpty
        sendButton.isEnabled = !trimmed.isEmpty
        refit()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        #if targetEnvironment(macCatalyst)
        // Return sends on Mac; Shift+Return inserts a newline (matches PageCommentBox and ComposerView).
        if text == "\n", !UIKeyModifierFlags.shiftPressedNow {
            submit()
            return false
        }
        #endif
        return true
    }

    override var keyCommands: [UIKeyCommand]? {
        #if targetEnvironment(macCatalyst)
        let send = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(submitFromKey))
        send.wantsPriorityOverSystemBehavior = true
        return [send]
        #else
        return [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(submitFromKey))]
        #endif
    }

    @objc private func submitFromKey() { submit() }

    func submit() {
        let trimmed = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Haptics.play(.light)
        field.text = ""
        textViewDidChange(field)
        field.resignFirstResponder()
        onSend?(trimmed)
    }
}

#if targetEnvironment(macCatalyst)
private extension UIKeyModifierFlags {
    /// True when Shift is held during a Return key press on Mac Catalyst.
    static var shiftPressedNow: Bool {
        // Fallback: allow UIKeyCommand / standard UITextView newline when shift is pressed via hardware keyboard.
        guard let nsEvent = NSClassFromString("NSEvent") as? NSObject.Type,
              let flags = nsEvent.value(forKey: "modifierFlags") as? UInt else { return false }
        return (flags & (1 << 17)) != 0
    }
}
#endif
