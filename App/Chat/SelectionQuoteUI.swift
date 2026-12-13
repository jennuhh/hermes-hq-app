import UIKit

/// A nonmodal system-glass pill. It keeps selection visible while the person writes a comment.
final class SelectionQuoteBar: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    private static let minimumHeight: CGFloat = 34
    private(set) static weak var current: SelectionQuoteBar?
    let field = ComposerTextView()
    private let placeholder = UILabel()
    private let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let quote = UIButton(type: .system).hqPad()
    private let send = PrimaryButton()
    private let separator = UIView()
    private let fieldHighlight = UIView()
    private weak var screen: ChatViewController?
    private var fragment = ""
    private var selectionLines: [CGRect] = []
    private weak var anchorView: UIView?
    private var away: UITapGestureRecognizer?
    var onDismiss: (() -> Void)?

    static func show(fragment: String, lines: [CGRect], in screen: ChatViewController, anchorView: UIView? = nil) {
        current?.dismiss()
        guard screen.composer.viewOnlyReason == nil else { return }
        let bar = SelectionQuoteBar()
        bar.screen = screen; bar.fragment = fragment
        bar.anchorView = anchorView
        bar.selectionLines = lines.map { rect in anchorView.map { screen.view.convert(rect, to: $0) } ?? rect }
        current = bar
        screen.view.addSubview(bar)
        let away = UITapGestureRecognizer(target: bar, action: #selector(bar.clickedAway))
        away.cancelsTouchesInView = false; away.delegate = bar
        screen.view.addGestureRecognizer(away); bar.away = away
        bar.fit()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Like Find in Chat, back the system glass with the page surface: even a translucent
        // veil can let transcript glyphs compete with the reply field. Keep the glass rim and sheen.
        backgroundColor = ChatPalette.page
        let radius = Self.minimumHeight / 2
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        glass.cornerConfiguration = .corners(radius: .fixed(radius))
        addSubview(glass)
        fieldHighlight.isUserInteractionEnabled = false
        fieldHighlight.accessibilityIdentifier = "selection.field-highlight"
        fieldHighlight.layer.cornerRadius = 10
        glass.contentView.addSubview(fieldHighlight)
        field.backgroundColor = .clear
        #if targetEnvironment(macCatalyst)
        let font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: HQFont.system(ofSize: 13))
        #else
        let font = HQFont.preferred(.subheadline)
        #endif
        field.font = font
        field.adjustsFontForContentSizeCategory = true
        field.textColor = ChatPalette.label
        field.textContainer.lineFragmentPadding = 0
        field.textContainerInset = UIEdgeInsets(top: 7, left: 0, bottom: 7, right: 0)
        field.delegate = self
        field.accessibilityLabel = "Reply to this"
        field.accessibilityIdentifier = "selection.reply"
        ComposerKeyboard.apply(to: field)
        field.onAttachmentHandoff = { [weak self] in self?.handoffAttachments() }
        field.onHardwareReturn = { [weak self] command in self?.sendReply(command: command) }
        glass.contentView.addSubview(field)
        placeholder.text = "Reply to this"
        placeholder.font = font
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = ChatPalette.label.withAlphaComponent(0.8)
        placeholder.isUserInteractionEnabled = false
        glass.contentView.addSubview(placeholder)
        separator.backgroundColor = .separator
        glass.contentView.addSubview(separator)
        var configuration = UIButton.Configuration.plain()
        configuration.title = "Quote"
        configuration.image = UIImage(systemName: "text.quote")
        configuration.imagePadding = 5
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8)
        configuration.titleLineBreakMode = .byClipping
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: font.pointSize, weight: .medium)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attributes = incoming
            attributes.font = font
            return attributes
        }
        configuration.background.cornerRadius = 10
        configuration.baseForegroundColor = ChatPalette.label.withAlphaComponent(0.8)
        quote.configuration = configuration
        quote.configurationUpdateHandler = { button in
            // MacHover observes isHighlighted and deepens its fill; don't dim that fill on mouse-down.
            button.alpha = PointerEffects.dim(button.isHighlighted, to: 0.7)
            button.transform = !DeviceWord.isMac && button.isHighlighted
                ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
        }
        // This floating bar is added after the screen's pointer scan. Register its surfaces explicitly,
        // as the composer's glass controls do, instead of asking the Mac-style UIButton to paint a background.
        PointerEffects.surface(quote, radius: 10)
        PointerEffects.surface(field, radius: 10, host: fieldHighlight)
        quote.accessibilityIdentifier = "selection.quote"
        quote.addTarget(self, action: #selector(addQuote), for: .touchUpInside)
        updateSend()
        send.accessibilityLabel = "Send reply"
        send.accessibilityIdentifier = "selection.send"
        send.addTarget(self, action: #selector(tappedSend), for: .touchUpInside)
        glass.contentView.addSubview(quote); glass.contentView.addSubview(send)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func updateSend() {
        let allowed = screen.map { $0.composer.isEnabled && !$0.composer.attachmentsPreparing
            && $0.composer.viewOnlyReason == nil } ?? true
        send.set(allowed && !SelectionQuotes.trim(field.text ?? "").isEmpty ? .send : .disabled, animated: false)
        send.accessibilityLabel = "Send reply"
        send.accessibilityIdentifier = "selection.send"
    }

    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeBar))]
    }
    @objc private func closeBar() { dismiss() }
    @objc private func clickedAway() { dismiss() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === away else { return true }
        guard let view = touch.view else { return true }
        return !view.isDescendant(of: self)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func dismiss() {
        if let away { screen?.view.removeGestureRecognizer(away) }
        field.resignFirstResponder()
        removeFromSuperview()
        if Self.current === self { Self.current = nil }
        let completion = onDismiss
        onDismiss = nil
        completion?()
    }
    @objc private func addQuote() {
        let screen = screen, text = fragment
        dismiss()
        screen?.composer.addSelectionQuote(text)
    }
    @objc private func tappedSend() { sendReply(command: false) }

    /// Consume the inline draft once, then let the ordinary composer paste/drop pipeline own all providers.
    func handoffAttachments() -> ComposerTextView? {
        guard let screen, screen.composer.isEnabled, screen.composer.viewOnlyReason == nil,
              let target = screen.composer.textView as? ComposerTextView else { return nil }
        let text = fragment, comment = field.text ?? ""
        dismiss()
        screen.composer.stageSelectionReply(text, comment: comment)
        return target
    }

    func sendReply(command: Bool) {
        guard let screen, screen.composer.isEnabled, !screen.composer.attachmentsPreparing,
              !SelectionQuotes.trim(field.text).isEmpty else { return }
        let text = fragment, comment = field.text ?? ""
        dismiss()
        screen.composer.replyToSelection(text, comment: comment, command: command)
    }
    func textViewDidChange(_ textView: UITextView) { fit() }
    func textViewDidBeginEditing(_ textView: UITextView) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.fit() }
    }

    func refit(in screen: ChatViewController) {
        if self.screen === screen { fit() }
    }

    func fit() {
        guard let parent = superview else { return }
        let lines = selectionLines.map { anchorView?.convert($0, to: parent) ?? $0 }
        let selected = lines.reduce(CGRect.null) { $0.union($1) }
        let typing = !field.text.isEmpty
        let width = min(typing ? 380.0 : 300.0, parent.bounds.width - 32)
        // Measure with fixed insets first; centering insets must not feed back into the next measurement.
        field.textContainerInset.top = 7; field.textContainerInset.bottom = 7
        let quoteWidth = max(80, ceil(quote.sizeThatFits(CGSize(width: 1000, height: 1000)).width))
        let trailing = typing ? 44.0 : quoteWidth + 18
        let fieldWidth = width - 14 - trailing
        let height = max(Self.minimumHeight, min(132, ceil(field.sizeThatFits(CGSize(width: fieldWidth, height: 1000)).height)))
        let safe = parent.safeAreaInsets
        let bottom = min(screen?.composer.frame.minY ?? parent.bounds.height, parent.keyboardLayoutGuide.layoutFrame.minY)
        let container = CGRect(x: safe.left + 16, y: safe.top + 8,
                               width: parent.bounds.width - safe.left - safe.right - 32,
                               height: max(0, bottom - 12 - safe.top - 8))
        let size = CGSize(width: width, height: height)
        guard selected.intersects(container),
              let origin = SelectionQuotePlacement.origin(selection: selected, lines: lines, container: container, bar: size) else {
            isHidden = true
            return
        }
        isHidden = false
        frame = CGRect(origin: origin, size: size)
        layoutContents(size: size)
    }

    func layoutContents(size: CGSize) {
        updateSend()
        let width = size.width, height = size.height
        let typing = !field.text.isEmpty
        let quoteWidth = max(80, ceil(quote.sizeThatFits(CGSize(width: 1000, height: 1000)).width))
        let fieldWidth = width - 14 - (typing ? 44 : quoteWidth + 18)
        glass.frame = CGRect(origin: .zero, size: size)
        let line = ceil(field.font?.lineHeight ?? 18)
        let inset = max(0, (height - line) / 2)
        // Only a single line is centered; multiline text keeps a stable top/bottom inset.
        let singleLine = height <= max(Self.minimumHeight, line + 14)
        field.textContainerInset.top = singleLine ? inset : 7
        field.textContainerInset.bottom = singleLine ? inset : 7
        field.frame = CGRect(x: 14, y: 0, width: fieldWidth, height: height)
        field.isScrollEnabled = height >= 132
        fieldHighlight.frame = field.frame.insetBy(dx: -8, dy: 3)
        placeholder.frame = CGRect(x: 14, y: 0, width: fieldWidth, height: height)
        placeholder.isHidden = typing
        quote.frame = CGRect(x: width - quoteWidth - 5, y: 3, width: quoteWidth, height: height - 6)
        quote.isHidden = typing
        separator.frame = CGRect(x: quote.frame.minX - 7, y: 8, width: 1 / (window?.screen.scale ?? 2), height: height - 16)
        separator.isHidden = typing
        send.frame = CGRect(x: width - 38, y: singleLine ? (height - 32) / 2 : height - 35, width: 32, height: 32)
        send.isHidden = !typing
    }
}
