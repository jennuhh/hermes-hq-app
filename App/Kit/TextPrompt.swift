// A one-field prompt (`nativePrompt`): Name/Rename Chat, New Section, Rename Section, Rename Gateway. The action is
// enabled only while the text is acceptable (non-blank unless blank is allowed; changed when `requireChange`; `isValid`
// passes; no `problem` with it, whose words then stand in for the message).
//
// On Mac Catalyst, `UIAlertController` with a text field draws oversized stacked pills off-axis from the chat; Mac uses
// `TextPromptDialogController` instead — a compact, centred dialog with a slim field and side-by-side Cancel / action
// buttons, Escape to cancel and Return to submit. iOS keeps the native alert.

import UIKit

enum TextPrompt {
    static func present(title: String, message: String? = nil, text: String = "", placeholder: String? = nil,
                        action: String, maxLength: Int? = nil, allowBlank: Bool = false, requireChange: Bool = false,
                        identifier: String? = nil, selectText: Bool = false,
                        autocapitalization: UITextAutocapitalizationType = .words, autocorrection: UITextAutocorrectionType = .default,
                        secondary: (title: String, action: () -> Void)? = nil, problem: ((String) -> String?)? = nil,
                        isValid: ((String) -> Bool)? = nil,
                        from presenter: UIViewController?, done: @escaping (String) -> Void) {
        guard let host = FailureAlert.topmost(presenter) else { return }
        #if targetEnvironment(macCatalyst)
        let dialog = TextPromptDialogController(
            title: title, message: message, text: text, placeholder: placeholder, action: action,
            maxLength: maxLength, allowBlank: allowBlank, requireChange: requireChange, identifier: identifier,
            selectText: selectText, autocapitalization: autocapitalization, autocorrection: autocorrection,
            secondary: secondary, problem: problem, isValid: isValid, done: done
        )
        host.present(dialog, animated: true)
        #else
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        weak let shown = alert
        let confirm = UIAlertAction(title: action, style: .default) { [weak alert] _ in
            var value = alert?.textFields?.first?.text ?? ""
            if let maxLength { value = String(value.prefix(maxLength)) }
            done(value)
        }
        func check(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let changed = trimmed != text.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = problem?(trimmed)
            let valid = isValid?(trimmed) ?? true
            confirm.isEnabled = (allowBlank || !trimmed.isEmpty) && (!requireChange || changed) && reason == nil && valid
            if problem != nil, shown?.message != (reason ?? message) { shown?.message = reason ?? message }
        }
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholder
            field.autocapitalizationType = autocapitalization
            field.autocorrectionType = autocorrection
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
            field.accessibilityIdentifier = identifier ?? "prompt.field"
            field.addAction(UIAction { [weak field] _ in
                guard let field else { return }
                if let maxLength, (field.text ?? "").count > maxLength { field.text = String((field.text ?? "").prefix(maxLength)) }
                check(field.text ?? "")
            }, for: .editingChanged)
        }
        // [provider-manager] A second way out (Reset to Original), between Cancel and the action.
        if let secondary { alert.addAction(UIAlertAction(title: secondary.title, style: .default) { _ in secondary.action() }) }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(confirm)
        alert.preferredAction = confirm
        check(text)
        host.present(alert, animated: true) { [weak alert] in
            // `selectText`: the text starts selected, so typing replaces it (Rename Chat).
            guard selectText, let field = alert?.textFields?.first else { return }
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        }
        #endif
    }

    /// A destructive confirmation (`nativeConfirm`).
    static func confirm(title: String, message: String?, action: String, style: UIAlertController.Style = .alert,
                        from presenter: UIViewController?, sourceView: UIView? = nil, sourceRect: CGRect? = nil,
                        done: @escaping () -> Void) {
        guard let host = FailureAlert.topmost(presenter) else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: style)
        alert.addAction(UIAlertAction(title: action, style: .destructive) { _ in done() })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = sourceView ?? host.view
            if let sourceRect, sourceView != nil { popover.sourceRect = sourceRect }
            if sourceView == nil { popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.maxY, width: 0, height: 0) }
        }
        host.present(alert, animated: true)
    }
}

// MARK: - Compact Mac one-field dialog

/// Compact modal dialog used by `TextPrompt.present` on Mac Catalyst (also directly unit-testable on iOS).
@MainActor final class TextPromptDialogController: UIViewController, UITextFieldDelegate {
    private let promptTitle: String
    private let baseMessage: String?
    private let initialText: String
    private let placeholderText: String?
    private let actionTitle: String
    private let maxLength: Int?
    private let allowBlank: Bool
    private let requireChange: Bool
    private let fieldIdentifier: String
    private let selectText: Bool
    private let autocapitalization: UITextAutocapitalizationType
    private let autocorrection: UITextAutocorrectionType
    private let secondary: (title: String, action: () -> Void)?
    private let problem: ((String) -> String?)?
    private let isValid: ((String) -> Bool)?
    private let done: (String) -> Void

    private let scrim = UIControl()
    let card = UIView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let fieldContainer = UIView()
    let field = UITextField()
    private let secondaryButton = UIButton(type: .system)
    let cancelButton = UIButton(type: .system)
    let confirmButton = UIButton(type: .system)
    private var didSubmit = false

    init(title: String, message: String? = nil, text: String = "", placeholder: String? = nil,
         action: String, maxLength: Int? = nil, allowBlank: Bool = false, requireChange: Bool = false,
         identifier: String? = nil, selectText: Bool = false,
         autocapitalization: UITextAutocapitalizationType = .words, autocorrection: UITextAutocorrectionType = .default,
         secondary: (title: String, action: () -> Void)? = nil, problem: ((String) -> String?)? = nil,
         isValid: ((String) -> Bool)? = nil, done: @escaping (String) -> Void) {
        self.promptTitle = title
        self.baseMessage = message
        self.initialText = text
        self.placeholderText = placeholder
        self.actionTitle = action
        self.maxLength = maxLength
        self.allowBlank = allowBlank
        self.requireChange = requireChange
        self.fieldIdentifier = identifier ?? "prompt.field"
        self.selectText = selectText
        self.autocapitalization = autocapitalization
        self.autocorrection = autocorrection
        self.secondary = secondary
        self.problem = problem
        self.isValid = isValid
        self.done = done
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var keyCommands: [UIKeyCommand]? {
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelTapped))
        esc.wantsPriorityOverSystemBehavior = true
        return [esc]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true

        scrim.translatesAutoresizingMaskIntoConstraints = false
        scrim.addAction(UIAction { [weak self] _ in self?.cancelTapped() }, for: .touchUpInside)
        view.addSubview(scrim)

        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer.cornerCurve = .continuous
        card.accessibilityIdentifier = "prompt.dialog"
        view.addSubview(card)

        titleLabel.text = promptTitle
        titleLabel.font = HQFont.preferred(.headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ChatPalette.label
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header

        messageLabel.font = HQFont.preferred(.footnote)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textColor = ChatPalette.label2
        messageLabel.numberOfLines = 0
        messageLabel.text = baseMessage
        messageLabel.isHidden = (baseMessage ?? "").isEmpty

        fieldContainer.translatesAutoresizingMaskIntoConstraints = false
        fieldContainer.layer.cornerCurve = .continuous

        field.translatesAutoresizingMaskIntoConstraints = false
        field.text = initialText
        field.placeholder = placeholderText
        field.font = HQFont.preferred(.body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = ChatPalette.label
        field.tintColor = ChatPalette.caret
        field.autocapitalizationType = autocapitalization
        field.autocorrectionType = autocorrection
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.delegate = self
        field.accessibilityIdentifier = fieldIdentifier
        field.addAction(UIAction { [weak self] _ in self?.textDidChange() }, for: .editingChanged)
        fieldContainer.addSubview(field)

        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: fieldContainer.leadingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: fieldContainer.trailingAnchor, constant: -8),
            field.topAnchor.constraint(equalTo: fieldContainer.topAnchor, constant: 7),
            field.bottomAnchor.constraint(equalTo: fieldContainer.bottomAnchor, constant: -7),
            fieldContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])

        cancelButton.accessibilityLabel = "Cancel"
        cancelButton.accessibilityIdentifier = "prompt.cancel"
        cancelButton.addAction(UIAction { [weak self] _ in self?.cancelTapped() }, for: .touchUpInside)

        confirmButton.accessibilityLabel = actionTitle
        confirmButton.accessibilityIdentifier = "prompt.confirm"
        confirmButton.addAction(UIAction { [weak self] _ in self?.confirmTapped() }, for: .touchUpInside)

        let actions = UIStackView()
        actions.axis = .horizontal
        actions.alignment = .center
        actions.spacing = 8

        if let secondary {
            secondaryButton.accessibilityLabel = secondary.title
            secondaryButton.addAction(UIAction { [weak self] _ in
                self?.dismiss(animated: true) { secondary.action() }
            }, for: .touchUpInside)
            actions.addArrangedSubview(secondaryButton)
        }
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actions.addArrangedSubview(spacer)
        actions.addArrangedSubview(cancelButton)
        actions.addArrangedSubview(confirmButton)

        for button in [secondaryButton, cancelButton, confirmButton] {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        }

        let content = UIStackView(arrangedSubviews: [titleLabel, messageLabel, fieldContainer, actions])
        content.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 12
        content.setCustomSpacing(4, after: titleLabel)
        content.setCustomSpacing(14, after: fieldContainer)
        card.addSubview(content)

        let preferredWidth = card.widthAnchor.constraint(equalToConstant: 340)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scrim.topAnchor.constraint(equalTo: view.topAnchor),
            scrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            preferredWidth,
            card.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -40),
            card.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: -18),

            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (vc: TextPromptDialogController, _) in
            vc.applyLook()
        }
        applyLook()
        validate(initialText)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
        if selectText {
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        }
        applyLook()
    }

    private func applyLook() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let desktop = Theme.isDesktop
        scrim.backgroundColor = UIColor.black.withAlphaComponent(dark ? 0.44 : 0.22)

        card.backgroundColor = ChatPalette.elevated
        card.layer.cornerRadius = desktop ? DesktopRows.radius + 4 : 14
        card.layer.borderWidth = desktop ? 1 : HQShape.hairline
        card.layer.borderColor = (desktop ? ChatPalette.strokeSecondary : ChatPalette.separator)
            .resolvedColor(with: traitCollection).cgColor
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = desktop ? (dark ? 0.28 : 0.14) : (dark ? 0.36 : 0.18)
        card.layer.shadowRadius = desktop ? 16 : 24
        card.layer.shadowOffset = CGSize(width: 0, height: 10)

        fieldContainer.backgroundColor = desktop ? ChatPalette.editor : ChatPalette.page
        fieldContainer.layer.cornerRadius = desktop ? DesktopRows.radius + 2 : 8
        let focused = field.isFirstResponder
        fieldContainer.layer.borderWidth = focused ? 1.5 : 1
        fieldContainer.layer.borderColor = (focused ? ChatPalette.tint.withAlphaComponent(0.68) : ChatPalette.separator)
            .resolvedColor(with: traitCollection).cgColor

        func style(_ button: UIButton, title: String, kind: MacPushKind) {
            var config = MacPush.configuration(kind)
            config.title = title
            config.cornerStyle = .fixed
            config.background.cornerRadius = desktop ? DesktopRows.radius + 2 : 8
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
            button.configuration = config
            button.configurationUpdateHandler = { btn in
                btn.alpha = btn.isEnabled ? 1 : 0.42
            }
        }
        style(cancelButton, title: "Cancel", kind: .plain)
        style(confirmButton, title: actionTitle, kind: .prominent)
        if let secondary { style(secondaryButton, title: secondary.title, kind: .plain) }
    }

    private func textDidChange() {
        if let maxLength, (field.text ?? "").count > maxLength {
            field.text = String((field.text ?? "").prefix(maxLength))
        }
        validate(field.text ?? "")
    }

    func validate(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = trimmed != initialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = problem?(trimmed)
        let valid = isValid?(trimmed) ?? true
        confirmButton.isEnabled = (allowBlank || !trimmed.isEmpty) && (!requireChange || changed) && reason == nil && valid
        confirmButton.alpha = confirmButton.isEnabled ? 1 : 0.42
        if problem != nil {
            let shown = reason ?? baseMessage
            messageLabel.text = shown
            messageLabel.textColor = reason != nil ? ChatPalette.red : ChatPalette.label2
            messageLabel.isHidden = (shown ?? "").isEmpty
        }
    }

    @objc func cancelTapped() {
        field.resignFirstResponder()
        dismiss(animated: true)
    }

    @objc func confirmTapped() {
        guard confirmButton.isEnabled, !didSubmit else { return }
        didSubmit = true
        var value = field.text ?? ""
        if let maxLength { value = String(value.prefix(maxLength)) }
        field.resignFirstResponder()
        let onDone = done
        if presentingViewController != nil {
            dismiss(animated: true) { onDone(value) }
        } else {
            onDone(value)
        }
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { applyLook() }
    func textFieldDidEndEditing(_ textField: UITextField) { applyLook() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if confirmButton.isEnabled { confirmTapped() }
        return false
    }
}

// MARK: - [mac] Escape in a typing alert

/// [mac] Audit 2026-11-02 #17: an alert answers Return with its preferred action and Escape with Cancel on its own,
/// except while its text field has the keyboard: the field kept Escape, so Rename, New Section, Add Goal and the rest
/// stayed up. The app's Escape (View › Stop or Close) closes such an alert as its Cancel does (`AlertCancel.close`),
/// running a Cancel made with `UIAlertAction.hqCancel` (a page's prompt that must hear "no"). A plain Cancel has nothing
/// to run. Every other alert keeps the system's own keys.
@MainActor enum AlertCancel {
    private static let handlerKey = malloc(1)!

    fileprivate static func store(_ handler: @escaping () -> Void, on action: UIAlertAction) {
        objc_setAssociatedObject(action, handlerKey, handler, .OBJC_ASSOCIATION_RETAIN)
    }

    /// An alert whose text field holds the keyboard (the only kind the system's Escape misses) and that has a Cancel.
    static func typing(_ top: UIViewController?) -> UIAlertController? {
        guard let alert = top as? UIAlertController, !alert.isBeingDismissed,
              alert.textFields?.contains(where: \.isFirstResponder) == true,
              alert.actions.contains(where: { $0.style == .cancel }) else { return nil }
        return alert
    }

    /// Closes `alert` as its Cancel button would.
    static func close(_ alert: UIAlertController) {
        let cancel = alert.actions.first { $0.style == .cancel }
        let handler = cancel.flatMap { objc_getAssociatedObject($0, handlerKey) as? () -> Void }
        alert.dismiss(animated: true) { handler?() }
    }
}

extension UIAlertAction {
    /// A Cancel whose handler also runs when Escape closes the alert from its text field (`AlertCancel`).
    static func hqCancel(_ title: String = "Cancel", handler: @escaping () -> Void) -> UIAlertAction {
        let action = UIAlertAction(title: title, style: .cancel) { _ in handler() }
        AlertCancel.store(handler, on: action)
        return action
    }
}
