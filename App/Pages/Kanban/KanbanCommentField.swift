import SwiftUI
import UIKit

/// Multi-line comment box for a Kanban task (`KanbanTaskView.comments(_:)`).
///
/// Backed by `KanbanCommentTextView` (`UITextView`) so hardware Return and Shift/Option-Return are distinguished at
/// key-event time (as `ComposerTextView` does in chat): plain Return posts the comment on Mac and hardware-keyboard
/// iPad, Shift-Return and Option-Return insert a line break without posting, pasted blocks keep every line break,
/// and the on-screen keyboard's Return adds a line break.
struct KanbanCommentField: View {
    var placeholder: String
    @Binding var text: String
    var panel: Bool
    var sending: Bool
    @Binding var focusRequested: Bool
    var onSubmit: () -> Void
    var onFocusChange: (Bool) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let _ = Theme.touch()
        KanbanCommentRepresentable(
            placeholder: placeholder,
            text: text,
            panel: panel,
            sending: sending,
            focusRequested: focusRequested,
            desktopLook: Theme.isDesktop,
            typeSize: typeSize,
            onTextChange: { text = $0 },
            onFocusHandled: { focusRequested = false },
            onSubmit: onSubmit,
            onFocusChange: onFocusChange
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, panel ? 0 : dp(1))
    }
}

private struct KanbanCommentRepresentable: UIViewRepresentable {
    var placeholder: String
    var text: String
    var panel: Bool
    var sending: Bool
    var focusRequested: Bool
    var desktopLook: Bool
    var typeSize: DynamicTypeSize
    var onTextChange: (String) -> Void
    var onFocusHandled: () -> Void
    var onSubmit: () -> Void
    var onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> KanbanCommentTextView {
        let view = KanbanCommentTextView()
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "kanban.task.comment"
        apply(to: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: KanbanCommentTextView, context: Context) {
        context.coordinator.parent = self
        apply(to: view, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: KanbanCommentTextView, context: Context) -> CGSize? {
        let proposed = proposal.width
        let width: CGFloat
        if let proposed, proposed.isFinite, proposed > 1 {
            width = proposed
        } else if uiView.bounds.width > 1 {
            width = uiView.bounds.width
        } else {
            width = 240
        }
        let height = uiView.measuredHeight(forWidth: width)
        let resolvedWidth = proposed.flatMap { $0.isFinite ? $0 : nil } ?? width
        return CGSize(width: resolvedWidth, height: height)
    }

    private func apply(to view: KanbanCommentTextView, coordinator: Coordinator) {
        view.isSending = sending
        view.onSubmit = onSubmit
        view.applyStyle(panel: panel, desktopLook: desktopLook)
        view.setPlaceholder(placeholder)
        view.accessibilityLabel = placeholder
        view.accessibilityHint = DeviceWord.isMac ? "Return posts the comment. Shift-Return adds a new line" : nil

        if view.markedTextRange == nil, view.text != text {
            coordinator.isSyncingFromModel = true
            view.text = text
            coordinator.isSyncingFromModel = false
            view.updatePlaceholderVisibility()
            view.updateScrollability()
            view.invalidateIntrinsicContentSize()
        }

        if focusRequested {
            let clear = onFocusHandled
            DispatchQueue.main.async { [weak view] in
                clear()
                guard let view, view.window != nil else { return }
                let end = (view.text as NSString?)?.length ?? 0
                view.selectedRange = NSRange(location: end, length: 0)
                view.becomeFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: KanbanCommentRepresentable
        var isSyncingFromModel = false

        init(parent: KanbanCommentRepresentable) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.onFocusChange(true)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.onFocusChange(false)
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isSyncingFromModel else { return }
            let next = textView.text ?? ""
            if let field = textView as? KanbanCommentTextView {
                field.updatePlaceholderVisibility()
                field.updateScrollability()
                field.invalidateIntrinsicContentSize()
                if field.isScrollEnabled {
                    DispatchQueue.main.async { [weak field] in
                        guard let field, field.isScrollEnabled, field.isFirstResponder else { return }
                        field.scrollRangeToVisible(field.selectedRange)
                    }
                }
            }
            parent.onTextChange(next)
        }

        #if targetEnvironment(macCatalyst)
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard let field = textView as? KanbanCommentTextView,
                  text == "\n",
                  !field.isInsertingNewline,
                  let keyEvent = KanbanCommentTextView.currentMacReturnEvent() else { return true }
            switch field.decideReturn(shift: keyEvent.shift, option: keyEvent.option, repeating: keyEvent.repeating) {
            case .send:
                field.onSubmit?()
                return false
            case .swallow:
                return false
            case .newline, .pass:
                return true
            }
        }
        #endif
    }
}

/// The `UITextView` inside `KanbanCommentField`: grows from 1 to `maxLines` lines, scrolls past that, and intercepts
/// hardware Return / Shift-Return / Option-Return / Command-Return through `KanbanCommentReturn`.
final class KanbanCommentTextView: UITextView {
    var isSending = false
    var onSubmit: (() -> Void)?
    var maxLines = 6
    fileprivate var isInsertingNewline = false

    private let placeholderLabel = UILabel()
    private var lastLayoutWidth: CGFloat = 0

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        backgroundColor = .clear
        textContainerInset = .zero
        self.textContainer.lineFragmentPadding = 0
        isScrollEnabled = false
        showsHorizontalScrollIndicator = false
        adjustsFontForContentSizeCategory = true
        keyboardType = .default
        returnKeyType = .default
        autocapitalizationType = .sentences
        autocorrectionType = .default
        spellCheckingType = .default
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)

        placeholderLabel.numberOfLines = 0
        placeholderLabel.lineBreakMode = .byWordWrapping
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.adjustsFontForContentSizeCategory = true
        addSubview(placeholderLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var minHeight: CGFloat { ceil(font?.lineHeight ?? 20) }
    var maxHeight: CGFloat { ceil((font?.lineHeight ?? 20) * CGFloat(maxLines)) }

    func applyStyle(panel: Bool, desktopLook: Bool) {
        let nextFont = panel ? InspectorLook.textFont : HQFont.preferred(.body)
        if font != nextFont {
            font = nextFont
            placeholderLabel.font = nextFont
            updateScrollability()
            setNeedsLayout()
        }
        textColor = HQPalette.label
        tintColor = HQPalette.tint
        placeholderLabel.textColor = panel
            ? (desktopLook ? HQPalette.label3 : HQPalette.label.withAlphaComponent(0.56))
            : HQPalette.label3
    }

    func setPlaceholder(_ value: String) {
        if placeholderLabel.text != value {
            placeholderLabel.text = value
            setNeedsLayout()
        }
        updatePlaceholderVisibility()
    }

    func updatePlaceholderVisibility() {
        let hidden = !(text ?? "").isEmpty
        if placeholderLabel.isHidden != hidden {
            placeholderLabel.isHidden = hidden
            if !hidden { setNeedsLayout() }
        }
    }

    func contentHeight(forWidth width: CGFloat) -> CGFloat {
        let measureWidth = max(width, 1)
        let textHeight = ceil(sizeThatFits(CGSize(width: measureWidth, height: .greatestFiniteMagnitude)).height)
        if (text ?? "").isEmpty, !(placeholderLabel.text ?? "").isEmpty {
            let placeholderHeight = ceil(placeholderLabel.sizeThatFits(CGSize(width: measureWidth, height: .greatestFiniteMagnitude)).height)
            return max(textHeight, placeholderHeight)
        }
        return textHeight
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        let wanted = contentHeight(forWidth: width)
        return min(max(wanted, minHeight), maxHeight)
    }

    func updateScrollability(width: CGFloat? = nil) {
        let measureWidth = width ?? bounds.width
        guard measureWidth > 1 else { return }
        let shouldScroll = contentHeight(forWidth: measureWidth) > maxHeight + 0.5
        if isScrollEnabled != shouldScroll {
            isScrollEnabled = shouldScroll
            if !shouldScroll { contentOffset = .zero }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1 else { return }
        if !placeholderLabel.isHidden {
            let h = ceil(placeholderLabel.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)
            placeholderLabel.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(h, bounds.height > 0 ? bounds.height : h))
        }
        if abs(bounds.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = bounds.width
            updateScrollability(width: bounds.width)
        }
    }

    // MARK: Hardware Return handling

    func decideReturn(shift: Bool, option: Bool, repeating: Bool = false) -> ReturnKey {
        KanbanCommentReturn.decide(
            draft: text ?? "",
            sending: isSending,
            hardware: true,
            shift: shift,
            option: option,
            marked: markedTextRange != nil,
            repeating: repeating
        )
    }

    @discardableResult
    func handleHardwareReturn(shift: Bool, option: Bool, repeating: Bool = false) -> Bool {
        switch decideReturn(shift: shift, option: option, repeating: repeating) {
        case .send:
            onSubmit?()
            return true
        case .swallow:
            return true
        case .newline:
            insertNewline()
            return true
        case .pass:
            return false
        }
    }

    private func insertNewline() {
        isInsertingNewline = true
        defer { isInsertingNewline = false }
        insertText("\n")
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter,
           handleHardwareReturn(shift: key.modifierFlags.contains(.shift),
                                option: key.modifierFlags.contains(.alternate)) {
            return
        }
        super.pressesBegan(presses, with: event)
    }

    #if targetEnvironment(macCatalyst)
    /// On Mac Catalyst the text system consumes Return before `pressesBegan`, so key commands claim it first.
    /// Shift-, Option-, Shift+Option-, and Command-Return each need their own entry because a plain `"\r"` command
    /// also matches modified presses on Catalyst (matching `ComposerTextView`).
    private lazy var macReturnKeys: [UIKeyCommand] = {
        let specs: [(UIKeyModifierFlags, Selector)] = [
            ([], #selector(macPlainReturn)),
            (.shift, #selector(macShiftReturn)),
            (.alternate, #selector(macOptionReturn)),
            ([.shift, .alternate], #selector(macShiftReturn)),
            (.command, #selector(macCommandReturn)),
        ]
        return specs.map { flags, action in
            let command = UIKeyCommand(input: "\r", modifierFlags: flags, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }()

    /// Active only while this field holds the keyboard so sheet-level `KeyCommands.saveCommand` never mistakes the
    /// comment box's ⌘Return for a sheet Save command.
    override var keyCommands: [UIKeyCommand]? {
        guard isFirstResponder else { return super.keyCommands }
        return (super.keyCommands ?? []) + macReturnKeys
    }

    @objc private func macPlainReturn() { macReturn(shift: false, option: false) }
    @objc private func macShiftReturn() { macReturn(shift: true, option: false) }
    @objc private func macOptionReturn() { macReturn(shift: false, option: true) }
    @objc private func macCommandReturn() { macReturn(shift: false, option: false) }

    private func macReturn(shift: Bool, option: Bool) {
        if markedTextRange != nil { unmarkText(); return }
        let repeating = Self.currentMacReturnEvent()?.repeating ?? false
        if !handleHardwareReturn(shift: shift, option: option, repeating: repeating) {
            insertNewline()
        }
    }

    /// Inspects the live AppKit key-down event when AppKit delivers Return directly to the text view (such as inside
    /// a Mac modal sheet's `_UIBridgedPresentationWindow`, where `keyCommands` may not fire).
    static func currentMacReturnEvent() -> (shift: Bool, option: Bool, repeating: Bool)? {
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let event = app.value(forKey: "currentEvent") as? NSObject,
              let type = (event.value(forKey: "type") as? NSNumber)?.uintValue, type == 10,
              let code = (event.value(forKey: "keyCode") as? NSNumber)?.uint16Value, code == 36 || code == 76
        else { return nil }
        let flags = (event.value(forKey: "modifierFlags") as? NSNumber)?.uintValue ?? 0
        let shift = (flags & (1 << 17)) != 0
        let option = (flags & (1 << 19)) != 0
        let repeating = (event.value(forKey: "isARepeat") as? Bool) == true
        return (shift, option, repeating)
    }
    #endif
}
