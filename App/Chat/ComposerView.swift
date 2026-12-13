import GameController
import UIKit

/// [composer] A view over the composer (an edit's banner) that follows the field's words.
protocol ComposerFieldWatching: AnyObject {
    func composerTextChanged(_ text: String)
}

/// The composer row (spec 06 §4.3): one growing glass bar holding ☰, +, the field, the mic and the primary circle
/// (Talk / Send / Stop). Telegram's placement: glass 26 pt from the screen's sides and 29 pt above its bottom with the
/// keyboard down, 8 pt from the sides and above the keys with it up. The view controller pins this view to the keyboard
/// layout guide; the side inset follows the row's own distance from the screen bottom, so it changes inside the
/// keyboard's animation.
final class ComposerView: UIView, UITextViewDelegate, HoldsOwnGlass, KeepsKeyboardOnTap {
    /// VOICE: `.talk` starts a live conversation and `.stopDictation` ends a dictation (docs/spec/3x-talk.md §5.1, §8).
    enum Primary: Equatable { case send, stop, disabled, talk, stopDictation }

    var onSend: ((String) -> Void)?
    /// Quotes live only in the persisted, editable Markdown draft; never regroup or deduplicate them.
    func addSelectionQuote(_ fragment: String, focus: Bool = true) {
        guard viewOnlyReason == nil else { return }
        text = SelectionQuotes.appending(fragment, to: text)
        focusSelectionEnd(focus: focus)
    }

    func stageSelectionReply(_ fragment: String, comment: String) {
        guard isEnabled, viewOnlyReason == nil else { return }
        text = SelectionQuotes.appending(fragment, to: text, comment: comment)
        focusSelectionEnd()
    }

    private func focusSelectionEnd(focus: Bool = true) {
        textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        if focus { textView.becomeFirstResponder() }
        layoutIfNeeded()
        textView.scrollRangeToVisible(textView.selectedRange)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.textView.scrollRangeToVisible(self.textView.selectedRange)
        }
    }

    func replyToSelection(_ fragment: String, comment: String, command: Bool = false) {
        guard isEnabled, !attachmentsPreparing, viewOnlyReason == nil else { return }
        addSelectionQuote(fragment, focus: false)
        let clean = SelectionQuotes.trim(comment)
        if !clean.isEmpty { text += (text.isEmpty || text.hasSuffix("\n\n") ? "" : "\n\n") + clean }
        textView.becomeFirstResponder()
        send(command: command)
    }
    /// Scoped to the synchronous submit callback. Holding Send or pressing ⌘Return never
    /// changes the saved choice or the next message.
    private(set) var pickedSendMode: SendWhileBusy?
    var sendMode: SendWhileBusy {
        (pickedSendMode ?? SendWhileBusy.chosen).available(allowAuto: offersAuto)
    }
    var sendsToQueue: Bool { sendMode == .queue }
    var onStop: (() -> Void)?
    /// How a composer height change should be animated by the host screen.
    enum HeightChangeStyle {
        /// Normal typing growth/shrink (1 line at a time): quick fade curve (`HQMotion.fade`).
        case line
        /// [mac] Expand / collapse toggle: silky, interruptible spring with frame-locked masks & shadow.
        case expandToggle
        /// [mac] Top-edge drag resize: immediate 1:1 pointer tracking.
        case interactive
    }
    /// Asked before the field takes focus (coast catch: a tap that stops a flick must not raise the keyboard).
    var shouldBeginEditing: (() -> Bool)?
    /// Called once the field takes focus (before the keyboard rises).
    var onBeginEditing: (() -> Void)?
    /// Called when the row's height changes (the field grew or shrank).
    var onHeightChange: (() -> Void)?
    /// The transition style for the latest height change (`ChatViewController` reads it inside `onHeightChange`).
    private(set) var heightChangeStyle: HeightChangeStyle = .line
    /// [mac] Vertical room (points) between the chat's top chrome and the composer's bottom, for capping expanded height.
    var macAvailableHeight: (() -> CGFloat)?
    /// [attachments] The field's text changed (typed or set): the chat's draft keeps it (docs/spec/1x-attachments.md §6.6).
    var onTextChange: ((String) -> Void)?
    /// Unlike Send, a starter needs a completely untouched draft, including whitespace and attachments.
    var canInsertStarter: Bool {
        isEnabled && !isRunning && viewOnlyReason == nil && textView.textStorage.length == 0
            && textView.markedTextRange == nil && attachmentCount == 0 && !attachmentsPreparing
            && !editingQueued && editBanner == nil && !dictating && !memoActive && memoChip == nil && recorderContent == nil
    }
    var onStarterAvailabilityChange: (() -> Void)? {
        didSet { starterAvailable = canInsertStarter }
    }
    private var starterAvailable = false
    private func updateStarterAvailability() {
        guard let onStarterAvailabilityChange else { return }
        let available = canInsertStarter
        guard starterAvailable != available else { return }
        starterAvailable = available
        onStarterAvailabilityChange()
    }
    /// [composer-drawers] The text or the caret moved: the slash / @ drawer follows (docs/spec/3x-composer.md §9, §10).
    var onDrawerInput: (() -> Void)?

    var placeholder: String = "Message" { didSet { if viewOnlyReason == nil { placeholderLabel.text = placeholder }; setNeedsLayout() } }
    /// [v0.23.6] View-only lock for still-running Cron Inbox items; clears automatically once finished so replies work in place.
    var viewOnlyReason: String? {
        didSet {
            guard viewOnlyReason != oldValue else { return }
            let locked = viewOnlyReason != nil
            textView.isEditable = !locked
            textView.isSelectable = !locked
            textView.alpha = locked ? 0.55 : 1
            if locked {
                textView.resignFirstResponder()
                if isMacExpanded { setMacExpanded(false, animated: false) }
            }
            placeholderLabel.text = viewOnlyReason ?? placeholder
            placeholderLabel.isHidden = !textView.text.isEmpty && !locked
            updatePrimary(animated: false)
            setNeedsLayout()
        }
    }

    /// [a11y] What the field shows for `placeholder` in `width`: the whole line when it fits at its full size, else
    /// plain "Message" for a "Message <name>" that would be cut ("Message Her…" at the largest sizes).
    static func shownPlaceholder(_ placeholder: String, font: UIFont, width: CGFloat) -> String {
        guard placeholder.hasPrefix("Message "), width > 0 else { return placeholder }
        let needed = ceil((placeholder as NSString).size(withAttributes: [.font: font]).width)
        return needed > width ? "Message" : placeholder
    }
    var isRunning = false { didSet { if isRunning != oldValue { updatePrimary(animated: true) } } }
    /// Rooms, unanswered prompts and paused queues can limit which overrides apply.
    var offersSteerQueue = true { didSet { if offersSteerQueue != oldValue { updatePrimary(animated: false) } } }
    var offersAuto = false { didSet { if offersAuto != oldValue { updatePrimary(animated: false) } } }
    /// Sending allowed (the field stays editable either way, so a draft can be typed while reconnecting).
    var isEnabled = true { didSet { updatePrimary(animated: false); updateMic() } }   // VOICE: the mic dims too
    var allowsDeferredSend = false { didSet { if oldValue != allowsDeferredSend { updatePrimary(animated: false) } } }

    // MENUS (spec 1x §7.1): the ☰ commands button at the bar's leading end (the attachments stream's + goes between it
    // and the text). Hidden until the chat screen shows it (1:1 chats on iPhone).
    var onCommands: (() -> Void)? { didSet { commandsButton.onTap = onCommands } }
    var showsCommands = false { didSet { setNeedsLayout() } }
    private var commandsInRow: Bool { showsCommands && !ComposerStyle.isCompact }
    var commandsEnabled = true { didSet { commandsButton.isEnabled = commandsEnabled } }
    let commandsButton = ComposerGlassButton(symbol: "line.3.horizontal", label: "Commands", identifier: "composer.commands")
    // [openclaw-look] The Approvals shield (owner 2026-12-08): in the Mac's message box on an OpenClaw gateway, after ☰
    // and +. Its symbol and colour say what the gateway's exec-approval policy is (orange while nothing asks first or
    // the policy could not be read) and it takes the look's accent while an approval waits. A click opens the model
    // selector at its Approvals row. nil (every Hermes chat, the iPhone): no shield.
    struct ApprovalsShield: Equatable {
        var symbol: String
        var warning: Bool
        /// A live approval waits for an answer.
        var waiting: Bool
        /// What VoiceOver and the tool tip say: "Ask: On miss", "An approval is waiting", or why the policy is not known.
        var words: String
    }
    var approvalsShield: ApprovalsShield? {
        didSet {
            guard approvalsShield != oldValue else { return }
            if let shield = approvalsShield {
                let tint: UIColor? = shield.waiting ? ChatPalette.tint : (shield.warning ? ChatPalette.orange : nil)
                shieldButton.setSymbol(shield.waiting ? shield.symbol + ".fill" : shield.symbol, tint: tint)
                shieldButton.accessibilityValue = shield.words
                #if targetEnvironment(macCatalyst)
                // The glass button is a UIVisualEffectView, which has no `toolTip`; one interaction carries the words.
                let tip = "Approvals · \(shield.words)"
                if let held = shieldButton.interactions.compactMap({ $0 as? UIToolTipInteraction }).first {
                    held.defaultToolTip = tip
                } else {
                    shieldButton.addInteraction(UIToolTipInteraction(defaultToolTip: tip))
                }
                #endif
            }
            setNeedsLayout()
        }
    }
    var onApprovals: (() -> Void)? { didSet { shieldButton.onTap = onApprovals } }
    let shieldButton = ComposerGlassButton(symbol: "checkmark.shield", label: "Approvals", identifier: "composer.approvals")
    private var shieldInRow: Bool { DeviceWord.isMac && Self.oneBox && approvalsShield != nil }
    /// [compact-composer] The + button when installed, used as popover anchor in Compact mode.
    var plusAnchor: UIView? { leadingAccessories.first { $0 is ComposerPlusButton } ?? leadingAccessories.first }

    // MARK: [attachments] docs/spec/1x-attachments.md §4.1, §6.2

    /// Buttons left of the text after ☰ (the + menu; spec 06 §4.3 order `[☰][+][field][primary]`), plain glyphs on the
    /// bar in 44 pt slots 36 pt apart. Setting it never removes ☰.
    var leadingAccessories: [UIView] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            leadingAccessories.forEach { glassContainer.contentView.addSubview($0) }
            setNeedsLayout()
        }
    }
    /// A view hosted inside the top of the composer bubble (the attachment tray); `topAccessoryHeight` is its height (0 = none).
    var topAccessory: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let topAccessory {
                inlineHeaderHost.addSubview(topAccessory)
                topAccessory.isHidden = topAccessoryHeight <= 0
            }
            recomputeHeight(notify: window != nil)
            setNeedsLayout()
        }
    }
    /// Swipe to Reply's quoted message snippet, hosted inside the top of the composer bubble (nil = not replying).
    var replyBanner: ComposerInlineReplyView? {
        didSet {
            guard replyBanner !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let replyBanner { inlineHeaderHost.addSubview(replyBanner) }
            recomputeHeight(notify: window != nil)
            setNeedsLayout()
        }
    }
    /// Where inline bubble headers (reply snippet and attachments) live: inside `field`'s glass surface in `barMode`,
    /// or spanning `desktopBox`'s full width in `glassContainer.contentView` in `oneBox`.
    private var inlineHeaderHost: UIView { Self.oneBox ? glassContainer.contentView : field.contentView }
    private var hasInlineHeader: Bool { replyBanner != nil || (topAccessory != nil && topAccessoryHeight > 0) }
    private var inlineSidePad: CGFloat { barMode ? barScaled(10) : dp(10) }
    private var inlineTopPad: CGFloat { barMode ? barScaled(10) : dp(10) }
    private var inlineItemGap: CGFloat { dp(8) }
    private var inlineBottomGap: CGFloat {
        guard hasInlineHeader else { return 0 }
        if expanded { return 0 }
        return barMode ? barScaled(2) : dp(4)
    }
    private func inlineTopHeight(forBubbleWidth bubbleW: CGFloat) -> CGFloat {
        let hasReply = replyBanner != nil
        let hasTray = topAccessory != nil && topAccessoryHeight > 0
        guard hasReply || hasTray else { return 0 }
        var h: CGFloat = inlineTopPad
        if let replyBanner {
            let contentW = max(80, bubbleW - 2 * inlineSidePad)
            h += replyBanner.height(for: contentW)
        }
        if hasReply && hasTray { h += inlineItemGap }
        if hasTray { h += topAccessoryHeight }
        h += inlineBottomGap
        return h
    }
    private func bubbleWidth(rowWidth: CGFloat, side: CGFloat, fieldW: CGFloat) -> CGFloat {
        if Self.oneBox { return max(0, rowWidth - 2 * side + 2 * boxOutset) }
        return fieldW
    }
    /// [composer] A queued message's words are in the field for an edit: the circle is Save (`choosePrimary`).
    var editingQueued = false { didSet { if editingQueued != oldValue { updatePrimary(animated: true); updateMic() } } }
    /// MENUS: Edit's banner ("Editing Message" and its ✕) over everything else in the composer (nil = not editing).
    var editBanner: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let editBanner { addSubview(editBanner) }
            reservedBannerHeight = editBannerHeight
            updateStarterAvailability()
            invalidateIntrinsicContentSize(); onHeightChange?(); setNeedsLayout()
        }
    }
    /// The banner's height the composer's own height makes room for. Measured when the banner arrives, then again each
    /// layout: before its first layout a wrapping title measures as one line (44 pt), and the owner's 2026-11-23
    /// "Answering: …" strip, three lines (59 pt) once laid out, hung 7 pt over the message field.
    private var reservedBannerHeight: CGFloat = 0
    /// The banner's height at the row's width: at least 44 (its ✕'s tap target), more when its words wrap at the
    /// largest text sizes. A text-size change re-measures it through `recomputeHeight`.
    private var editBannerHeight: CGFloat {
        guard let editBanner else { return 0 }
        let width = bounds.width > 0 ? max(0, bounds.width - 2 * (currentSideInset - bannerOutset)) : 320
        let fitted = editBanner.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        return max(44, ceil(fitted.height))
    }
    /// [Mac AAA 2026-11-17] On the Mac 8 pt clear of the box's own line (it rises over the row), as the activity pill
    /// and the arrow: the banner stood 6 pt over it.
    private var editExtra: CGFloat {
        editBanner == nil ? 0 : reservedBannerHeight + (DeviceWord.isMac ? ChatMetrics.macFloatGap + boxRise : 8)
    }
    /// An attachment handoff owns the surrounding animation transaction.
    var attachmentHandoffInProgress = false
    var topAccessoryHeight: CGFloat = 0 {
        didSet {
            if topAccessoryHeight != oldValue {
                topAccessory?.isHidden = topAccessoryHeight <= 0
                recomputeHeight(notify: window != nil)
                setNeedsLayout()
            }
        }
    }
    /// Attachments in the tray: Send works without text; none may still be preparing.
    private var updatingAttachmentState = false
    var attachmentCount = 0 { didSet { if attachmentCount != oldValue && !updatingAttachmentState { updatePrimary(animated: true); updateMic() } } }
    var attachmentsPreparing = false { didSet { if attachmentsPreparing != oldValue && !updatingAttachmentState { updatePrimary(animated: false) } } }

    func setAttachmentState(count: Int, preparing: Bool) {
        guard attachmentCount != count || attachmentsPreparing != preparing else { return }
        updatingAttachmentState = true
        attachmentCount = count
        attachmentsPreparing = preparing
        updatingAttachmentState = false
        updatePrimary(animated: false)
        updateMic()
    }
    /// The field's leading edge in the composer's coordinates (the tray's first tile lines up with it).
    private(set) var fieldLeading: CGFloat = 0 {
        // Verify round 3: the tray follows the field when its side inset changes with the keyboard (26 ↔ 8 pt), in the
        // same layout pass (and so the same animation), not only when its tiles change.
        didSet { if abs(fieldLeading - oldValue) > 0.25 { onFieldLeadingChange?(fieldLeading) } }
    }
    /// The field's leading edge moved ([attachments]: the tray's first tile).
    var onFieldLeadingChange: ((CGFloat) -> Void)?
    /// The tray's tiles in window coordinates (nil when empty): a send with attachments lifts out of them and the
    /// text box together (spec §6.4 step 2).
    var accessoryLiftBox: (() -> CGRect?)?

    let textView: UITextView = ComposerTextView()
    /// What sits left of the field, in order: ☰ (when shown), then the accessories.
    /// [composer-expand] The bar puts + first, on its disc at the round end, and ☰ after it: the mirror of the mic and
    /// the circle at the other end.
    private var leadingViews: [UIView] {
        let commands: [UIView] = commandsInRow ? [commandsButton] : []
        let shield: [UIView] = shieldInRow ? [shieldButton] : []   // [openclaw-look] last of the leading buttons
        return barMode ? leadingAccessories + commands + shield : commands + leadingAccessories + shield
    }
    private let glassContainer: UIVisualEffectView = {
        if ComposerView.oneBox { return UIVisualEffectView(effect: nil) }
        let container = UIGlassContainerEffect()
        container.spacing = ChatMetrics.glassSpacing
        return UIVisualEffectView(effect: container)
    }()
    private let field: UIVisualEffectView = {
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = true
        let view = UIVisualEffectView(effect: glass)
        view.cornerConfiguration = .corners(radius: .fixed(ChatMetrics.fieldRadius))
        return view
    }()
    private let placeholderLabel = UILabel()
    private let primaryButton = PrimaryButton()
    private var fieldHeight: CGFloat = ChatMetrics.control
    private(set) var primary: Primary = .disabled

    // MARK: VOICE (spec 1x-voice §3.1, §3.5, §3.6): the mic in the field, the recorder's row, the draft chip

    /// What the primary does while a memo is on screen: the composer's own rule, hidden (holding), or Send.
    enum MemoPrimary: Equatable { case normal, hidden, send(enabled: Bool) }
    /// The 44 pt mic at the field's trailing end (also beside Send in the desk layout).
    let mic = MemoMicControl()
    /// Voice is wired for this chat (a live chat with an account).
    var micAvailable = false { didSet { if micAvailable != oldValue { updateMic(); setNeedsLayout() } } }
    /// What the composer mic button starts (Voice Memo or Dictate).
    var micMode: MicButtonMode = .memo {
        didSet {
            guard micMode != oldValue else { return }
            mic.mode = micMode
            updateMic()
            setNeedsLayout()
        }
    }
    /// A take runs in this chat: the mic gives way to the recorder.
    var memoActive = false { didSet { if memoActive != oldValue { updateMic(); updateStarterAvailability(); setNeedsLayout() } } }
    var memoPrimary: MemoPrimary = .normal { didSet { if memoPrimary != oldValue { updatePrimary(animated: true) } } }
    /// Send while the recorder shows Send, or with a draft chip (the field's words go with the memo).
    var onMemoSend: (() -> Void)?
    // [talk] Talk in the circle (docs/spec/3x-talk.md §5.1). `ChatVoiceHost` says when a conversation could start here.
    var talkAvailable = false { didSet { if talkAvailable != oldValue { updatePrimary(animated: true) } } }
    var talkName = "Hermes" { didSet { if talkName != oldValue { primaryButton.talkName = talkName; updatePrimary(animated: false) } } }
    var onTalk: (() -> Void)?
    /// [talk] The circle became something else (the Talk tip steps aside when it is no longer Talk).
    var onPrimaryChange: (() -> Void)?
    /// The voice options menu shown when Talk is held (nil: no menu).
    var talkMenu: (() -> UIMenu?)? { didSet { primaryButton.menuProvider = talkMenu } }
    /// VoiceOver's "Voice options" action on Talk (the same menu, as a list).
    var onTalkOptions: (() -> Void)? { didSet { primaryButton.onOptions = onTalkOptions } }
    func refreshTalkMenu() { primaryButton.refreshVisibleMenu() }
    /// A dictation records or transcribes: the circle is Send (or Stop Dictation while editing a queued message).
    var dictating = false { didSet { if dictating != oldValue { updatePrimary(animated: true); updateMic() } } }
    /// [talk] The words are being fetched: Send is dimmed while transcribing (trash still cancels).
    var dictationBusy = false { didSet { if dictationBusy != oldValue { updatePrimary(animated: true) } } }
    /// Hold-to-dictate hides the primary circle underneath the floating red circle (as held voice memos do).
    var dictationPrimaryHidden = false { didSet { if dictationPrimaryHidden != oldValue { updatePrimary(animated: true) } } }
    var onStopDictation: (() -> Void)?
    var onSendDictation: (() -> Void)?
    /// The primary circle (the Talk tip points at it).
    var primaryView: UIView { primaryButton }

    // [talk] A card that stood in the composer's place just left (End on the voice dock, an answered question). The
    // mic and the circle come back under the very finger that dismissed it, so the second tap of a double tap on End
    // used to start a hands-free memo (stress round 1). Touches that began before `quietUntil` (the same clock as a
    // touch's timestamp) are taken by the composer itself and do nothing: no recording, no conversation, no send. The
    // field, ☰ and + are not affected, and neither is VoiceOver's activation (it never asks which view was hit).
    static let quietAfterDock: TimeInterval = 0.8
    private(set) var quietUntil: TimeInterval = 0
    func quietActions(for seconds: TimeInterval = ComposerView.quietAfterDock, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        quietUntil = max(quietUntil, now + seconds)
    }

    /// What a touch that began at `time` on `hit` reaches: the composer itself (nothing) for the mic or the circle
    /// while it is quiet, otherwise `hit`.
    func target(for hit: UIView?, touchTime time: TimeInterval) -> UIView? {
        guard let hit, time < quietUntil else { return hit }
        return hit.isDescendant(of: mic) || hit.isDescendant(of: primaryButton) ? self : hit
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard let event, event.type == .touches else { return hit }
        return target(for: hit, touchTime: event.timestamp)
    }
    /// The draft chip above the field (nil = none). The row grows by its height plus 8 pt.
    var memoChip: UIView? {
        didSet {
            guard memoChip !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let memoChip { glassContainer.contentView.addSubview(memoChip) }
            refitForRows(animated: false)   // [composer-expand] a draft memo has the bar in one row, as before
            updateMic()
            updatePrimary(animated: true)
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            onHeightChange?()
        }
    }
    /// [ui-sizing 2026-11-09] At least 44, and room for the chip's title over its status: a fixed 44 held them
    /// touching at 100 % and clipped them from about 125 % (UI Scale or a larger text size).
    static var memoChipHeight: CGFloat {
        max(44, ceil(HQFont.preferred(.subheadline).lineHeight + HQFont.preferred(.caption1).lineHeight) + MacIdiom.pt(10))
    }
    private var chipExtra: CGFloat { memoChip == nil ? 0 : Self.memoChipHeight + dp(8) }
    /// The recorder's row, inside the field's glass (the field keeps its height; the text view goes invisible).
    var recorderContent: UIView? {
        didSet {
            guard recorderContent !== oldValue else { return }
            updateStarterAvailability()
            if recorderContent != nil, isMacExpanded { setMacExpanded(false, animated: false) }
            defer { if heard != nil { heardChanged() } }   // [live words] the words row comes and goes with the recorder
            oldValue?.removeFromSuperview()
            if let recorderContent { field.contentView.addSubview(recorderContent) }
            let showText = recorderContent == nil
            textView.alpha = showText ? 1 : 0
            placeholderLabel.alpha = showText ? 1 : 0
            textView.accessibilityElementsHidden = !showText
            setNeedsLayout()
            refitForRows(animated: false)   // [composer-expand] the recorder's row stands in for the two rows (animated below)
            // Integration (verify round 1): the recorder takes the whole row, as Telegram's does: ☰ and + give way (and
            // in the Desktop Look the field widens over them), so "‹ Slide to cancel" and review's waveform get the room
            // the voice spec drew them for (~304 pt, not the ~212 pt the old row left beside ☰ and +).
            guard (oldValue == nil) != (recorderContent == nil) else { return }
            leadingRevealToken += 1
            let wide = recorderContent != nil
            guard window != nil, !HQMotion.reduced else { leadingHeld = false; return }
            if wide {
                for view in leadingViews where !(recorderKeepsPlus && view !== commandsButton && view !== shieldButton) {
                    view.isHidden = true
                }
            }
            // Verify round 2: closing, ☰ and + stay hidden (at their own places) while the field narrows back, and fade
            // in as it reaches them — never un-hidden at once on top of a field that is still wide.
            if !wide { leadingHeld = true }
            recorderContent?.frame = field.contentView.bounds
            recorderContent?.layoutIfNeeded()
            UIView.animate(withDuration: HQMotion.pane, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {   // motion-ok: Reduce Motion returned in the guard above
                self.layoutIfNeeded()
            }
            if !wide { revealLeading(after: 0.15, token: leadingRevealToken) }
        }
    }
    /// The recorder shows: it has the whole row (☰ and + hidden), except in memo review where + stays available so the
    /// user can still attach a photo after recording a voice note (#521).
    var recorderKeepsPlus = false {
        didSet { if recorderKeepsPlus != oldValue { setNeedsLayout() } }
    }
    private var recorderTakesRow: Bool { recorderContent != nil }
    /// ☰ and + wait hidden while the field narrows back after the recorder closed.
    private var leadingHeld = false {
        didSet {
            // Layout restores the model selector too; it isn't one of the buttons faded in by revealLeading.
            if leadingHeld != oldValue { setNeedsLayout() }
        }
    }
    private var leadingRevealToken = 0

    private func revealLeading(after delay: TimeInterval, token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, token == self.leadingRevealToken, self.leadingHeld, !self.recorderTakesRow else { return }
            self.leadingHeld = false
            for view in self.leadingViews {
                let target = view.alpha          // ☰ dims itself while disabled
                view.alpha = 0
                view.isHidden = false
                UIView.animate(withDuration: HQMotion.quick, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) { view.alpha = target }   // motion-ok: opacity only
            }
        }
    }

    // MARK: [live words] The words as you speak, where typed words go (docs/spec/3x-live-words.md §4)

    /// What the person is saying while a memo records or waits in review.
    struct Heard: Equatable {
        var words: LiveWordsText
        /// Still listening: with no words yet, "Listening…" holds their place.
        var listening: Bool
        /// The words can be fixed (a memo in review): a tap puts a caret in them.
        var editable = false
    }
    /// The heard words were fixed in review (every change).
    var onHeardEdited: ((String) -> Void)?
    /// The words row (nil: none). With the recorder on the bar, the bar grows to two rows as it does for typing: the
    /// words on top, where typed words go, and the recorder's row under them, where the buttons go. The recorder's row
    /// keeps its place and the bar grows upward, so nothing moves under a finger holding the mic.
    var heard: Heard? {
        didSet {
            guard heard != oldValue else { return }
            if let heard { heardView.update(heard.words, listening: heard.listening) }
            heardView.editable = heard?.editable ?? false
            heardChanged()
        }
    }
    /// While a memo is held the words stop at this x (in this view): clear of the lock and the halo above the
    /// recorder's circle. Nil: the field's own width.
    /// Set from the screen's layout pass: the next layout measures the bar again (`measureWidth`).
    var heardLimitX: CGFloat? { didSet { if heardLimitX != oldValue, heardShown { setNeedsLayout() } } }
    let heardView = LiveWordsView()
    /// The words row shows: the recorder has the bar and there are words (or the device is listening for them).
    private var heardShown: Bool { recorderContent != nil && heard != nil }
    /// The words row is showing or on its way in.
    private var heardVisible = false
    /// Armed just before a memo sends so the words row hides in the same frame the lifting bubble takes over (no fade ghost).
    private var snapHeardOut = false

    /// Where the memo (live words + recorder row, or draft chip) sits in window coordinates for the send lift.
    func memoLiftBox() -> CGRect? {
        guard window != nil else { return nil }
        if let recorder = recorderContent, recorder.superview != nil, recorder.bounds.width > 0, recorder.bounds.height > 0 {
            var box = recorder.convert(recorder.bounds, to: nil)
            if heardShown, !heardView.isHidden, heardView.bounds.width > 0, heardView.bounds.height > 0 {
                box = box.union(heardView.convert(heardView.bounds, to: nil))
            }
            return box
        }
        if let chip = memoChip, chip.superview != nil, chip.bounds.width > 0, chip.bounds.height > 0 {
            return chip.convert(chip.bounds, to: nil)
        }
        return nil
    }

    /// Captures the memo's lift source right before a send clears the recorder, snapping the words row out cleanly.
    func takeMemoLiftSource() -> CGRect? {
        let box = memoLiftBox()
        if heardShown { snapHeardOut = true }
        return box
    }

    func cancelMemoLiftSnap() { snapHeardOut = false }

    private func heardChanged() {
        let shown = heardShown
        heardView.maxLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 3 : 4
        recomputeHeight(notify: true)
        setNeedsLayout()
        guard shown != heardVisible else {
            if !shown { snapHeardOut = false }
            return
        }
        heardVisible = shown
        if !shown, snapHeardOut {
            snapHeardOut = false
            heardView.layer.removeAllAnimations()
            heardView.alpha = 0
            heardView.isHidden = true
            return
        }
        if shown, heardView.isHidden {
            // In place before it fades in: it rides up with the top of the growing bar, never out of a zero frame.
            heardView.alpha = 0
            heardView.isHidden = false
            let side = window == nil ? ChatMetrics.composerSideDown : sideInset.rounded()
            let bubbleW = bubbleWidth(rowWidth: bounds.width, side: side, fieldW: field.bounds.width)
            let inlineTop = inlineTopHeight(forBubbleWidth: bubbleW)
            UIView.performWithoutAnimation { heardView.frame = heardFrame(fieldW: field.bounds.width, fieldX: fieldFrame.minX, inlineTop: inlineTop) }
        }
        HQMotion.animate(shown ? 0.2 : 0.12, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.heardView.alpha = shown ? 1 : 0
        } completion: { _ in
            if !self.heardVisible { self.heardView.isHidden = true }
        }
    }

    /// The words' frame in a field `fieldW` wide whose leading edge is at `fieldX` (in this view): where typed words
    /// start, above the recorder's row.
    private func heardFrame(fieldW: CGFloat, fieldX: CGFloat, inlineTop: CGFloat = 0) -> CGRect {
        let lead = barMode ? barScaled(16) : ChatMetrics.fieldPadH
        var right = fieldW - lead
        if let heardLimitX { right = min(right, heardLimitX - fieldX) }
        let width = max(60, right - lead)
        return CGRect(x: lead, y: inlineTop + heardTop, width: width, height: heardView.height(for: width))
    }

    /// Above the words: as far as typed words sit from the top of the two-row bar (the one-line inset in the Desktop
    /// Look's box).
    private var heardTop: CGFloat {
        if barMode { return barScaled(16) }
        let line = textView.font?.lineHeight ?? 20
        return max(8, ((ChatMetrics.control - line) / 2).rounded(.down))
    }
    /// Between the words and the recorder's row (its own 44 pt keeps ~12 pt above its timer).
    private var heardGap: CGFloat { barMode ? barScaled(4) : 4 }
    /// A held memo just sent with the keyboard down: programmatic focus waits until then (spec §3.8). A tap on the
    /// field always focuses it.
    var focusSuppressedUntil: CFTimeInterval = 0
    /// The field's frame in this view (the recorder lays its rows out against it).
    var fieldFrame: CGRect { field.frame.offsetBy(dx: glassContainer.frame.minX, dy: glassContainer.frame.minY) }
    /// The mic's centre in this view.
    var micCenter: CGPoint {
        // [desktoplook] The Desktop Look keeps the mic 36 pt from the primary circle, as close as ☰ and + sit.
        // [mac] Owner 2026-10-28: centred on the field's one-line height (the control's), as the send/voice circle is,
        // and so on its line when the field grows. A fixed 20 was half the iPhone's 40 pt control, so on the Mac
        // (51 / 54) the mic sat 5–7 pt low.
        // [composer-bar] In the bar the mic's disc sits 8 pt before the circle.
        // [live words] From the row's own bottom, never the field's last frame: the screen asks while the bar is growing
        // to two rows, before the field has moved, and the recorder's circle drew 22 pt above its row.
        let y = bounds.height - ChatMetrics.control / 2 - controlPad
        if Self.oneBox {
            // [portal] The desktop's mic is a 36 pt button 2 pt before the circle (`PortalComposer.controlGap`).
            let step: CGFloat = Self.portalCard ? ChatMetrics.portalPoints(PortalComposer.controlSide + PortalComposer.controlGap)
                : Self.macPlainBox && ComposerStyle.isCompact ? dp(44) : dp(36)
            return CGPoint(x: primaryButton.frame.midX - step, y: y)
        }
        let p = primaryButton.frame
        switch micPlacement {
        case .disc: return CGPoint(x: p.minX - barScaled(22), y: y)   // its disc 8 pt before the circle
        case .field: return CGPoint(x: p.minX - barScaled(14), y: y)
        }
    }
    /// The mic's square: 44 pt as a glyph, the bar's button size on a disc (so its disc matches the +'s on the Mac too).
    private var micSide: CGFloat { micPlacement == .disc ? ChatMetrics.control : 44 }
    /// The mic disc's radius (its control inset 4 pt each side).
    private var micDiscRadius: CGFloat { (ChatMetrics.control - 8) / 2
    }

    /// [composer-expand] Two rows: the text across the whole bar, the buttons in a row of their own below it. Used in
    /// Classic mode in the iOS look; Compact mode keeps the single-row Grok-style pill (growing vertically on wrap).
    private var expanded: Bool {
        !ComposerStyle.isCompact && barMode && recorderContent == nil && memoChip == nil
    }
    /// [compact-composer] Single-row pill (Compact) or two-row bar (Classic) in the iOS look, with no recorder/chip.
    private var barAcceptsDictate: Bool {
        expanded || (ComposerStyle.isCompact && barMode && recorderContent == nil && memoChip == nil)
    }
    /// [model-panel] Set while the model panel has the keyboard's place. The bar is two rows anyway now (and keeps the
    /// chip the panel grew out of); a change only refits it.
    var holdsRows = false {
        didSet {
            guard holdsRows != oldValue else { return }
            refitForRows()
            if !holdsRows { setNeedsLayout() }
        }
    }
    /// [composer-expand] While typing in the iOS bar the mic stays, as Dictate (the words go in at the cursor).
    let dictateButton = ComposerGlassButton(symbol: "mic", label: "Dictate", identifier: "composer.dictate")
    var onDictate: (() -> Void)? { didSet { dictateButton.onTap = onDictate; setNeedsLayout() } }
    private var dictateShown: Bool {
        (barAcceptsDictate && onDictate != nil && !micShown && !dictating && !memoActive && isEnabled) || cardDictateShown
    }
    /// [portal] In the desktop's card the mic stays while words are typed (`PortalComposer.keepsMic`), as Dictate:
    /// the Voice Memo mic still shows only on an empty box (spec 1x-voice V5).
    private var cardDictateShown: Bool {
        PortalComposer.keepsMic(card: Self.portalCard, canDictate: onDictate != nil && micAvailable && isEnabled, micShown: micShown,
                                busy: dictating || memoActive || memoChip != nil || recorderContent != nil || editingQueued)
    }
    /// [composer-expand] The model's name ("Opus 5.5") on a 36 pt glass capsule like the + disc (Classic mode only;
    /// in Compact mode the model selector lives inside the + sheet).
    let modelChip = ModelChip()
    var modelChipTitle: (() -> ModelChip.Title?)? { didSet { refreshModelChip() } }
    /// Whether the Mac's one-box composer shows and reserves trailing room for the inline model chip.
    nonisolated static func showsMacBoxChip(mac: Bool, oneBox: Bool, portalCard: Bool, compactBar: Bool,
                                            hasRecorder: Bool, hasMemoChip: Bool) -> Bool {
        mac && oneBox && !hasRecorder && !hasMemoChip
            && PortalComposer.namesModel(card: portalCard, mac: mac, compactBar: compactBar)
    }

    private var modelChipShown: Bool {
        PortalComposer.namesModel(card: Self.portalCard, mac: DeviceWord.isMac, compactBar: ComposerStyle.isCompact)
            && (expanded || macBoxChip) && modelChip.title != nil
    }
    /// [mac] Owner 2026-11-08 ("work in the model selector and have the pop up function the same in Mac as it does iOS"):
    /// in the Mac's one box the model's name sits at the box's trailing end, before the mic (or the circle), and opens
    /// the same model panel as the iPhone's bubble. Not while the recorder or a draft memo has the box, and not while
    /// Compact mode hides the chip inside + (otherwise `macChipWidth` would still reserve empty space past the text).
    private var macBoxChip: Bool {
        Self.showsMacBoxChip(mac: DeviceWord.isMac, oneBox: Self.oneBox, portalCard: Self.portalCard,
                             compactBar: ComposerStyle.isCompact, hasRecorder: recorderContent != nil,
                             hasMemoChip: memoChip != nil)
    }
    /// [portal] The desktop's model pill is 32 pt in its 36 pt row (`PortalComposer.pillHeight`).
    private static var macChipHeight: CGFloat {
        portalCard ? ChatMetrics.portalPoints(PortalComposer.pillHeight) : MacIdiom.pt(28)
    }
    private var macChipWidthCache: (title: ModelChip.Title?, fieldW: CGFloat, micInset: CGFloat, fontSize: CGFloat, width: CGFloat)?

    /// The Mac chip's width in a field `fieldW` wide (0 when it doesn't show or has no room).
    private func macChipWidth(fieldW: CGFloat) -> CGFloat {
        guard macBoxChip, let title = modelChip.title, !recorderTakesRow, !leadingHeld else { return 0 }
        let font = textView.font ?? HQFont.preferred(.body)
        if let c = macChipWidthCache, c.title == title, abs(c.fieldW - fieldW) < 0.25,
           abs(c.micInset - micInset) < 0.25, abs(c.fontSize - font.pointSize) < 0.1 {
            return c.width
        }
        // [macpass-chat r4] The chip leaves the text room for a whole "Message" (a long model name in a 900 pt window
        // cut the placeholder to "Mes…"): it narrows to what is left, and steps aside when that is under 56 pt.
        let word = ceil(("Message" as NSString).size(withAttributes: [.font: font]).width) + dp(4)
        let left = fieldW - 2 * ChatMetrics.fieldPadH - micInset - dp(10) - word
        let w = modelChip.fittedWidth(in: min(dp(240), fieldW * 0.4, max(0, left)), height: Self.macChipHeight)
        // [Mac AAA 2026-11-16] Never narrower than its words at full size: it steps aside instead (⋯ › Model stays).
        let result = w >= max(dp(56), modelChip.fullSizeWidth()) ? w : 0
        macChipWidthCache = (title, fieldW, micInset, font.pointSize, result)
        return result
    }

    /// Reads the title again (after a switch, and each time the bar grows to two rows). A bubble on screen eases to
    /// the new name's width.
    func refreshModelChip() {
        let title = modelChipTitle?().flatMap { $0.name.isEmpty ? nil : $0 }
        guard title != modelChip.title else { return }
        let resizes = modelChip.title != nil && !modelChip.isHidden && window != nil && appliedSide >= 0 && UIView.areAnimationsEnabled && !HQMotion.reduced
        modelChip.title = title
        setNeedsLayout()
        guard resizes else { return }
        UIView.animate(withDuration: HQMotion.pane, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {   // motion-ok: Reduce Motion skips it (above)
            self.layoutIfNeeded()
        }
    }

    /// The row of buttons under the text while `expanded` (the bar's height in one row).
    var toolbarHeight: CGFloat { expanded ? ChatMetrics.control + toolbarPad : 0 }
    /// [composer-expand] In two rows the buttons sit 4 pt further in from the card's edges (8 pt to the discs' edges),
    /// and the card's corner grows by as much, so the discs stay concentric with it and don't crowd its corners.
    private var toolbarPad: CGFloat { expanded ? barScaled(4) : 0 }
    /// [compact-composer] Extra breathing room around the Compact single-row pill: 4 pt per side in the iOS glass bar
    /// (52 pt pill, 8 pt clear around every 36 pt disc and concentric 26 pt corners) and 2 design points on Mac.
    private var compactPad: CGFloat {
        guard ComposerStyle.isCompact else { return 0 }
        if barMode { return barScaled(4) }
        if Self.macPlainBox { return dp(2) }
        return 0
    }
    /// Vertical and horizontal inset of the control row from the pill's outer edges.
    private var controlPad: CGFloat { expanded ? toolbarPad : compactPad }
    /// Single-line floor height for the composer bar (52 pt on iPhone Compact, 44 pt in one-row Classic).
    var minFieldHeight: CGFloat { ChatMetrics.control + 2 * compactPad }
    /// Where the mic sits: a glyph in the field beside the circle (the Desktop Look), or [composer-expand] on its own
    /// disc 8 pt before the circle (the iOS look's bar, in one row or two). Owner 2026-10-31: ☰ and the mic gaining
    /// their glass only when the field was tapped "feels wrong", so the bar's buttons wear it from the start.
    enum MicPlacement { case field, disc }
    /// A touch it is tracking, or a take starting or on screen, keeps it where it began.
    var micPlacement: MicPlacement {
        if mic.isTracking || mic.pressed || memoActive || dictating { return mic.placement }
        return barMode ? .disc : .field
    }
    /// The desk's one-box layout keeps voice beside Send, including with words or a photo (#772).
    /// The phone bar keeps its existing memo / dictation policy.
    nonisolated static func offersMic(hasText: Bool, attachments: Int, mode: MicButtonMode,
                                     desk: Bool, barAcceptsDictate: Bool) -> Bool {
        desk || (!hasText && attachments == 0) || (mode == .dictate && barAcceptsDictate)
    }

    private var micShown: Bool {
        let roomForMode = Self.offersMic(hasText: !textView.text.isEmpty, attachments: attachmentCount,
                                        mode: micMode, desk: Self.oneBox, barAcceptsDictate: barAcceptsDictate)
        return micAvailable && !memoActive && !dictating && memoChip == nil && roomForMode
            && !editingQueued   // [composer] a memo or hold-to-dictate isn't a queued message's new words
            && viewOnlyReason == nil
    }

    /// The mic stays in place under a finger still holding it (hiding a tracking control would drop its touch); its
    /// glyph gives way to the recorder.
    func updateMic() {
        let shown = micShown
        let holding = (memoActive || dictating) && mic.isTracking
        // [perf] The row lays out again only when the mic comes or goes (its inset narrows the text), not per keystroke.
        let changed = mic.isHidden != !(shown || holding) || lastMicShown != shown
        lastMicShown = shown
        mic.isHidden = !(shown || holding)
        mic.contentHidden = !shown
        syncMicPlacement()
        mic.isEnabled = isEnabled || holding
        mic.alpha = isEnabled || holding ? 1 : 0.4
        if changed { setNeedsLayout() }
    }
    /// `micShown` as of the last `updateMic` (the text view's `micInset` follows it).
    private var lastMicShown: Bool?

    /// [composer-voice] The mic takes its place and its look.
    private func syncMicPlacement() {
        let placement = micPlacement
        let macCompactDisc = Self.macPlainBox && ComposerStyle.isCompact
        if mic.placement != placement {
            mic.placement = placement
            mic.onDisc = placement == .disc
            setNeedsLayout()
        }
        if mic.compactBoxDisc != macCompactDisc {
            mic.compactBoxDisc = macCompactDisc
            setNeedsLayout()
        }
    }

    /// [keyboard] The pull down on the message box that puts the keyboard away (see `init`).
    private let pullGate = ComposerPullGate()
    /// [quick-thinking] The pull up on the message box that opens and scrubs the quick thinking slider (see `init`).
    var onThinkingPull: ((UIPanGestureRecognizer) -> Void)?
    /// [quick-thinking] VoiceOver action to open the pinned quick thinking slider.
    var onQuickThinkingAction: (() -> Void)? { didSet { syncThinkingAccessibilityAction() } }
    private let thinkingPullGate = ComposerThinkingPullGate()

    /// Downward, steeper than it is sideways, while the field has the keys and no memo holds the circle; in a field
    /// with more lines than it shows, only from its first line (further down the drag scrolls the words).
    private func pullMayBegin(_ pan: UIPanGestureRecognizer) -> Bool {
        guard textView.isFirstResponder, memoPrimary == .normal else { return false }
        let v = pan.velocity(in: self)
        guard v.y > 0, v.y > abs(v.x) * 1.5 else { return false }
        let scrolls = textView.contentSize.height > textView.bounds.height + 1
        return !scrolls || textView.contentOffset.y <= 0 || !textView.bounds.contains(pan.location(in: textView))
    }

    /// Upward, steeper than it is sideways, while no voice memo / dictation owns the bar and not starting on the mic
    /// or primary button (so hold-and-slide-up-to-lock voice memos never conflict). In a scrollable multi-line field,
    /// only once scrolled to the bottom (or when starting outside the text view), mirroring `pullMayBegin`.
    func canBeginThinkingPull(velocity: CGPoint, locationInSelf: CGPoint, locationInTextView: CGPoint) -> Bool {
        guard QuickThinkingSwipePref.isOn, onThinkingPull != nil else { return false }
        guard memoPrimary == .normal, !memoActive, recorderContent == nil, memoChip == nil, !dictating else { return false }
        guard velocity.y < 0, -velocity.y > abs(velocity.x) * 1.35 else { return false }
        if !mic.isHidden, mic.alpha > 0.01, mic.frame.insetBy(dx: -dp(6), dy: -dp(6)).contains(locationInSelf) { return false }
        if !primaryButton.isHidden, primaryButton.alpha > 0.01, primaryButton.frame.contains(locationInSelf) { return false }
        if !dictateButton.isHidden, dictateButton.alpha > 0.01, dictateButton.frame.contains(locationInSelf) { return false }
        let scrolls = textView.contentSize.height > textView.bounds.height + 1
        let atBottom = textView.contentOffset.y >= textView.contentSize.height - textView.bounds.height - 1
        return !scrolls || atBottom || !textView.bounds.contains(locationInTextView)
    }

    private func thinkingPullMayBegin(_ pan: UIPanGestureRecognizer) -> Bool {
        let start = thinkingPullGate.touchOrigin ?? pan.location(in: self)
        return canBeginThinkingPull(
            velocity: pan.velocity(in: self),
            locationInSelf: start,
            locationInTextView: convert(start, to: textView)
        )
    }

    func thinkingPullOrigin(in view: UIView) -> CGPoint? {
        thinkingPullGate.touchOrigin.map { convert($0, to: view) }
    }

    @objc private func pulledUpForThinking(_ pan: UIPanGestureRecognizer) {
        onThinkingPull?(pan)
    }

    private func syncThinkingAccessibilityAction() {
        var actions = (textView.accessibilityCustomActions ?? []).filter { $0.name != "Adjust Thinking Level" }
        if let handler = onQuickThinkingAction {
            actions.append(UIAccessibilityCustomAction(name: "Adjust Thinking Level") { _ in
                handler()
                return true
            })
        }
        textView.accessibilityCustomActions = actions.isEmpty ? nil : actions
    }

    @objc private func pulledDown(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .changed, pan.translation(in: self).y > 16, textView.isFirstResponder else { return }
        AppLog.trace("chatui", "keyboard put away by a pull down on the message box")
        textView.resignFirstResponder()
        pan.isEnabled = false   // ends this pull
        pan.isEnabled = true
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        desktopBox.isUserInteractionEnabled = false      // [desktoplook2] the one-box composer's box
        desktopBoxShadow.isUserInteractionEnabled = false
        desktopBoxShadow.backgroundColor = .clear
        desktopBoxShadow.isHidden = true
        addSubview(desktopBoxShadow)
        #if targetEnvironment(macCatalyst)
        desktopBox.clipsToBounds = true
        DesktopLayout.keepOwnLook(desktopBox)
        desktopBox.contentView.addSubview(portalEdge)
        #else
        desktopBox.addSubview(portalEdge)
        #endif
        desktopBox.isHidden = true
        addSubview(desktopBox)
        addSubview(glassContainer)
        glassContainer.contentView.addSubview(field)
        commandsButton.isHidden = true                 // MENUS
        glassContainer.contentView.addSubview(commandsButton)
        shieldButton.isHidden = true                   // [openclaw-look]
        glassContainer.contentView.addSubview(shieldButton)

        let style = ChatStyleCache.shared.style(for: traitCollection.preferredContentSizeCategory)
        textView.backgroundColor = .clear
        textView.font = composerFont(style)
        textView.textColor = ChatPalette.label
        textView.tintColor = ChatPalette.caret
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.delegate = self
        // [m9/ipad] A hardware keyboard's Return does what the Send button would do right now (never Stop).
        (textView as? ComposerTextView)?.onHardwareReturn = { [weak self] command in
            guard let self, self.primary == .send else { return }
            if self.dictating {
                self.primaryTapped()
                return
            }
            self.send(command: command)
        }
        // [m9/composer] Return in the empty field: the chat sends a waiting queue row (docs/spec/3x-composer.md §1.2).
        // Never while dictation is active or a memo holds the circle.
        (textView as? ComposerTextView)?.onHardwareReturnEmpty = { [weak self] in
            guard let self, !self.dictating, self.primary != .stopDictation, self.memoPrimary == .normal, self.memoChip == nil else { return }
            self.onHardwareReturnEmpty?()
        }
        (textView as? ComposerTextView)?.hasMoreToSend = { [weak self] in (self?.attachmentCount ?? 0) > 0 || self?.memoChip != nil }
        textView.keyboardDismissMode = .none
        // [keyboard] Tester 2026-11-09: "dismissing the keyboard is not very responsive. I have to swipe down quickly above
        // the keyboard". The chat follows a finger dragged from the messages into the keys, which has the whole message
        // box to cross first. A short pull down that starts on the box itself now puts the keys away too.
        if !DeviceWord.isMac {
            let pull = UIPanGestureRecognizer(target: self, action: #selector(pulledDown(_:)))
            pull.cancelsTouchesInView = false
            pull.delegate = pullGate
            pullGate.begins = { [weak self] pan in self?.pullMayBegin(pan) ?? false }
            addGestureRecognizer(pull)

            let upPull = UIPanGestureRecognizer(target: self, action: #selector(pulledUpForThinking(_:)))
            upPull.cancelsTouchesInView = true
            upPull.maximumNumberOfTouches = 1
            upPull.delegate = thinkingPullGate
            thinkingPullGate.begins = { [weak self] pan in self?.thinkingPullMayBegin(pan) ?? false }
            addGestureRecognizer(upPull)
        }
        // [m9/composer] The keyboard behaves as in Messages (web `autocorrect-gates.ts`; docs/spec/3x-composer.md §2.2).
        // Set one by one so a later change cannot drop them without a test noticing (`ComposerKeyboard`).
        ComposerKeyboard.apply(to: textView)
        textView.accessibilityLabel = "Message"
        textView.accessibilityIdentifier = "composer.text"
        textView.showsVerticalScrollIndicator = false
        field.contentView.addSubview(textView)

        placeholderLabel.text = placeholder
        placeholderLabel.font = textView.font
        placeholderLabel.textColor = placeholderInk
        // One line, clipped (spec 06 §4.3); at the largest sizes it shrinks a little before it clips.
        placeholderLabel.adjustsFontSizeToFitWidth = true
        placeholderLabel.minimumScaleFactor = 0.7
        placeholderLabel.isUserInteractionEnabled = false
        field.contentView.addSubview(placeholderLabel)
        heardView.isHidden = true                      // [live words]
        heardView.baseFont = textView.font ?? heardView.baseFont
        heardView.onEdited = { [weak self] words in self?.onHeardEdited?(words) }
        heardView.onHardwareReturn = { [weak self] command in
            guard let self, self.primary == .send else { return }
            self.send(command: command)
        }
        heardView.onResize = { [weak self] in
            guard let self, self.heardShown else { return }
            self.recomputeHeight(notify: true)
            self.setNeedsLayout()
        }
        field.contentView.addSubview(heardView)

        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        primaryButton.sendMenuProvider = { [weak self] in self?.sendOptionsMenu() }
        addSubview(primaryButton)
        // VOICE: the mic above the field's glass. A recording keeps the page behind the bar as it was: no solid dock
        // (owner 2026-11-01: a white band filled the whole bottom over the chat background while a memo recorded).
        dictateButton.isHidden = true      // [composer-expand]
        dictateButton.showsDisc = true
        addSubview(dictateButton)
        modelChip.isHidden = true
        addSubview(modelChip)
        mic.isHidden = true
        mic.onTrackingEnded = { [weak self] in DispatchQueue.main.async { self?.updateMic() } }
        addSubview(mic)
        updatePrimary(animated: false)
        lastExpanded = expanded   // [composer-expand] two rows from the start in the iOS look
        recomputeHeight(notify: false)

        // [composer-expand] A switch between the looks: two rows in the iOS look, one in the Desktop Look.
        registerForTraitChanges([ThemeGenerationTrait.self]) { (view: ComposerView, _) in
            view.refitForRows()
            // Mac polish #81: the look's text and the bar's height again once the switch has settled (the next turn
            // of the run loop). Measured inside it, the first switch kept the old look's height: 3 pt off on the Mac.
            DispatchQueue.main.async { [weak view] in view?.restyleText() }
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: ComposerView, _) in view.restyleText() }
        // [Mac AAA 2026-11-17] The line's colour is resolved once (a layer colour): a switch between light and dark
        // draws it again.
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ComposerView, _) in
            view.restrokeBox()
            view.setNeedsLayout()   // [bar-over-picture] the bar's glass tint follows Light and Dark
        }
        // [bar-over-picture] A chat background picked or removed while the chat is open: the bar's glass follows.
        NotificationCenter.default.addObserver(self, selector: #selector(backdropChanged), name: Backdrop.didChange, object: nil)
        // [compact-composer] Live switch between Compact (Grok pill) and Classic (two-row bar).
        NotificationCenter.default.addObserver(self, selector: #selector(composerStyleChanged), name: ComposerStyle.didChange, object: nil)
        // At accessibility sizes the line cap follows the keyboard (`maxLines`): measure again once it has come or gone.
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardSettled), name: UIResponder.keyboardDidShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardSettled), name: UIResponder.keyboardDidHideNotification, object: nil)
        #if targetEnvironment(macCatalyst)
        macExpandButton.isHidden = true
        macExpandButton.alpha = 0
        macExpandButton.onTap = { [weak self] in self?.toggleMacExpanded() }
        addSubview(macExpandButton)
        macResizeGrip.isHidden = true
        macResizeGrip.onDragBegan = { [weak self] in self?.macResizeDragBegan() }
        macResizeGrip.onDragChanged = { [weak self] deltaUp in self?.macResizeDragChanged(deltaUp: deltaUp) }
        macResizeGrip.onDragEnded = { [weak self] velocityY in self?.macResizeDragEnded(velocityY: velocityY) }
        macResizeGrip.onDoubleTap = { [weak self] in self?.toggleMacExpanded() }
        addSubview(macResizeGrip)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(boxHovered(_:))))
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// [Mac AAA 2026-11-16] The plain box answers the pointer as a Mac text field does: its line steps up a little while
    /// the pointer is over it (`MacMessageBox.lineHover`), and the I-beam is already there. It looked dead until clicked.
    private var boxHovering = false
    @objc private func boxHovered(_ recognizer: UIHoverGestureRecognizer) {
        let inside = (recognizer.state == .began || recognizer.state == .changed)
            && !desktopBox.isHidden && desktopBox.frame.contains(recognizer.location(in: self))
        guard inside != boxHovering else { return }
        boxHovering = inside
        restrokeBox()
    }
    #endif

    /// [portal] The text has held focus and given it up (`PortalComposer.drawsFocused`).
    private var leftFocus = false

    /// [chat-refine] Owner chose the stronger hint, in both appearances. [portal] The desktop's card sets its own:
    /// ink 64 % in dark and 72 % in light (`--portal-composer-prompt-ink`; measurements :97, :388), the look's
    /// tertiary ink.
    private var placeholderInk: UIColor { Self.portalCard ? ChatPalette.label3 : ChatPalette.label2 }

    /// The one box's line for its state: at rest, under the pointer (Mac), typing.
    private func restrokeBox() {
        guard Self.oneBox, !desktopBox.isHidden else { return }
        let focused = textView.isFirstResponder
        #if targetEnvironment(macCatalyst)
        let hover = boxHovering
        #else
        let hover = false
        #endif
        // [portal] The desktop's card and its edge answer focus alone: neither has a `:hover` rule
        // (portal-composer.css:831-834, :152-154), so the pointer steps the line up in every look but Portal. The
        // desktop counts focus anywhere in the composer; here it is the text view's, the one part that takes it.
        // The desktop's editor holds focus from the start, so the box opens as the focused card and steps down once
        // focus has left it (`PortalComposer.drawsFocused`).
        let state = ThemeTable.current.state
        let portal = PortalComposer.showsEdge(state)
        let lit = PortalComposer.drawsFocused(state, focused: focused, leftFocus: leftFocus)
        let stepped = lit || (hover && !portal)
        let line = Self.macPlainBox ? (focused ? MacMessageBox.lineTyping : hover ? MacMessageBox.lineHover : MacMessageBox.line)
                                    : (stepped ? ChatPalette.composerBorder : ChatPalette.composerRest)
        desktopBox.layer.borderColor = line.resolvedColor(with: traitCollection).cgColor
        portalEdge.isHidden = !portal
        if portal { portalEdge.setStrength(PortalComposer.edgeOpacity(focused: lit)) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func keyboardSettled() { refitAtAccessibilitySizes() }

    /// The text in the chat's body size for the text size and the look in use, and the bar measured for it.
    private func restyleText() {
        let style = ChatStyleCache.shared.style(for: traitCollection.preferredContentSizeCategory)
        textView.font = composerFont(style)
        placeholderLabel.font = textView.font
        heardView.baseFont = textView.font ?? heardView.baseFont   // [live words]
        if heard != nil { heardChanged() }
        recomputeHeight(notify: true)
        setNeedsLayout()
    }

    /// Body, kept between 16 and 28 pt (spec 06 §10: the composer's text at accessibility sizes is capped at 28).
    /// [portal] The desktop's composer type in its card: 15 pt (`PortalComposer.textSize`) at its weight 500, which
    /// is what `.regular` asks Mona Sans for (`HQFont.portalWeight`), through the look's Dynamic Type × UI Scale,
    /// under the same 28 pt cap.
    private func composerFont(_ style: ChatStyle) -> UIFont {
        if Self.portalCard {
            let size = MacTypeSteps.whole(HQFont.legible(PortalComposer.textSize * HQFont.factor(traitCollection)))
            return HQFont.portalSans(size: min(dp(28), size), weight: .regular)
        }
        return style.body.withSize(min(dp(28), max(dp(16), style.body.pointSize)))
    }

    var text: String {
        get { textView.text }
        set { textView.text = newValue; textChanged() }
    }

    // [attachments] + [reply] live inside `fieldHeight`; VOICE: + the draft chip; MENUS: + Edit's banner
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: fieldHeight + chipExtra + editExtra)
    }

    // MARK: Layout

    /// The row's side inset: 26 pt resting, 8 pt with the keyboard up, interpolated by how far the row sits above
    /// the screen bottom (so an interactive keyboard dismissal moves it continuously).
    private var sideInset: CGFloat {
        // [breathing-room] The Mac has no on-screen keyboard: the row sat a little above the window's bottom, read
        // that as "keys up" and shrank to the 8 pt keyboard inset, so the box stood 7 pt left of the messages.
        guard let window, !DeviceWord.isMac else { return ChatMetrics.composerSideDown + columnMargin }
        let bottom = convert(bounds, to: window).maxY
        let gap = window.bounds.height - bottom
        let progress = min(1, max(0, (gap - ChatMetrics.composerBottomDown) / 40))
        return ChatMetrics.composerSideDown - (ChatMetrics.composerSideDown - ChatMetrics.composerSideUp) * progress + columnMargin
    }

    /// [m9/ipad] In a pane wider than the readable column the row keeps to the column: this much more on each side.
    var columnMargin: CGFloat = 0 { didSet { if columnMargin != oldValue { setNeedsLayout() } } }

    /// The side inset the row was last laid out with.
    private var appliedSide: CGFloat = -1
    /// The row's current side inset (26 pt resting, 8 pt over the keys): the cards docked above it share its edges.
    var currentSideInset: CGFloat { appliedSide < 0 ? sideInset.rounded() : appliedSide }
    /// [desktoplook2] How far the look's one box reaches past the row on each side (`layoutDesktopBox`): the cards
    /// docked above it reach as far, so their edges line up with the box's.
    var boxOutset: CGFloat { Self.oneBox ? dp(4) : 0 }
    /// [Mac AAA rest 2026-11-17] How far the reply / edit banner reaches past the row: to the box's edges on the Mac
    /// only; the iPhone's and iPad's Desktop Look box keeps its banner 4 pt inside, as before the Mac polish.
    private var bannerOutset: CGFloat { DeviceWord.isMac ? boxOutset : 0 }
    /// How far that box rises over the composer's own top (`layoutDesktopBox`: 3 pt above the row): a card resting on
    /// the composer keeps its gap from the box, not from the bounds hidden under it.
    var boxRise: CGFloat { Self.oneBox ? dp(3) - boxTrim : 0 }

    /// [Mac AAA 2026-11-16] The plain box's top comes down by what one line of text measures over the 54 pt control
    /// row, so the box is even round the ☰, +, model name, mic and circle: one line measured 56, the box was centred on
    /// the text's 56 while the buttons stand on the 54 at its foot, and the circle sat 13 px under the box's top edge
    /// and 11 px over its bottom one.
    var boxTrim: CGFloat {
        guard Self.macPlainBox, !expanded, !hasInlineHeader else { return 0 }
        let inset = compactTextInsets
        let font = textView.font ?? HQFont.preferred(.body)
        let key = "\(font.fontName)-\(font.pointSize)-\(inset.top)-\(inset.bottom)"
        if oneLineFit?.key != key {
            let probe = UITextView()
            probe.font = font
            probe.textContainerInset = inset
            probe.textContainer.lineFragmentPadding = 0
            probe.isScrollEnabled = false
            probe.text = "Message"
            oneLineFit = (key, ceil(probe.sizeThatFits(CGSize(width: dp(400), height: CGFloat.greatestFiniteMagnitude)).height))
        }
        return max(0, min(dp(3), (oneLineFit?.height ?? 0) - minFieldHeight))
    }
    private var oneLineFit: (key: String, height: CGFloat)?

    /// The row moved without changing size (the keyboard layout guide carries it, so `layoutSubviews` doesn't run):
    /// lay it out again when its side inset changed, inside whatever animation moved it. The screen calls this from
    /// its own layout pass, so a swipe-down dismissal narrows and widens the row with the keys (spec 06 §4.3;
    /// verification round 3 saw it wait for the field to resign and then jump).
    func followPosition() {
        guard window != nil, abs(sideInset.rounded() - appliedSide) > 0.25 else { return }
        setNeedsLayout()
        layoutIfNeeded()
    }

    #if DEBUG
    private static let traceLayout = ProcessInfo.processInfo.arguments.contains("-HQDemoTraceComposer")
    #endif

    override func layoutSubviews() {
        super.layoutSubviews()
        // [composer-bar] ☰ and the mic on their discs whenever the bar is (also after a switch of look).
        commandsButton.showsDisc = barMode
        syncMicPlacement()
        let side = sideInset.rounded()
        #if DEBUG
        if Self.traceLayout, side != appliedSide, let window {
            NSLog("[Composer] side %.0f -> %.0f bottomGap %.1f", appliedSide, side, window.bounds.height - convert(bounds, to: window).maxY)
        }
        #endif
        appliedSide = side
        // [portal] The model's name as the desktop's pill, with its effort beside it while the card is wide enough.
        let card = Self.portalCard
        let effort = card && bounds.width - 2 * side + 2 * boxOutset >= ChatMetrics.portalPoints(PortalComposer.effortMinCard)
        if modelChip.portalPill != card || modelChip.showsEffort != effort {
            modelChip.portalPill = card
            modelChip.showsEffort = effort
            macChipWidthCache = nil
        }
        let c = ChatMetrics.control
        let geometry = rowGeometry(width: bounds.width, side: side)
        let lead = geometry.lead, fieldW = geometry.fieldW
        // Verify round 2: the field's height is measured at the width its text gets now. The width changes with the
        // keyboard (the side inset 26 ↔ 8 pt) and when ☰ and + give way to the recorder, and a draft restored before the
        // first layout was measured at a guess: a draft's last line hid, or an empty line was left.
        // On the very first layout (`measuredWidth < 0`), update intrinsic height quietly without scheduling an animated
        // bounce on the next turn of the run loop.
        let wasMeasured = measuredWidth >= 0
        let bubbleW = bubbleWidth(rowWidth: bounds.width, side: side, fieldW: fieldW)
        let currentInlineTop = inlineTopHeight(forBubbleWidth: bubbleW)
        if abs(measureWidth(fieldW: fieldW, fieldX: lead) - measuredWidth) > 0.5 || abs(currentInlineTop - measuredInlineTop) > 0.5 {
            recomputeHeight(notify: wasMeasured && window != nil && UIView.areAnimationsEnabled, fromLayout: true)
            if !wasMeasured { superview?.setNeedsLayout() }
        }
        // [attachments] + [reply] sit inside the top of the bubble; ☰ and + at the row's leading end. VOICE: the draft chip above the field.
        let chip = chipExtra
        let rowTop = max(0, bounds.height - fieldHeight - chip)
        let inlineTop = inlineTopHeight(forBubbleWidth: bubbleW)
        // MENUS. [Mac AAA 2026-11-16] Edge to edge with the one box under it (it stood 4 pt inside the box's edges).
        let bannerSide = side - bannerOutset
        if editBanner != nil {
            let measured = editBannerHeight
            if abs(measured - reservedBannerHeight) > 0.5 {   // its words wrapped differently at this width: grow (or shrink) to fit
                reservedBannerHeight = measured
                invalidateIntrinsicContentSize()
                DispatchQueue.main.async { [weak self] in self?.onHeightChange?() }
            }
        }
        editBanner?.frame = CGRect(x: bannerSide, y: 0, width: max(0, bounds.width - 2 * bannerSide), height: reservedBannerHeight)
        // [composer-bar] The bar's trailing end: the circle is drawn 4 pt in from the bar's edge.
        let pad = controlPad
        primaryButton.frame = CGRect(x: bounds.width - side - c - primaryInset - pad, y: bounds.height - c - pad, width: c, height: c)
        // MENUS: ☰ then the accessories (+) at the leading edge, bottom-aligned with the primary button. Hidden for the
        // recorder, they keep their own places (verify round 2: both sat at the leading edge, on top of each other, and
        // + slid out from under ☰ when they came back).
        if !commandsInRow, !commandsButton.isHidden { commandsButton.isHidden = true }   // in the row the loop below shows it
        if !shieldInRow, !shieldButton.isHidden { shieldButton.isHidden = true }           // [openclaw-look]
        var slot = side + pad
        let keepsPlusInRecorder = recorderTakesRow && recorderKeepsPlus && !leadingHeld
        let hideLeading = (recorderTakesRow && !keepsPlusInRecorder) || leadingHeld
        for accessory in leadingViews {
            if keepsPlusInRecorder {
                let hide = accessory === commandsButton || accessory === shieldButton
                accessory.frame = CGRect(x: slot, y: chip + fieldHeight - c - pad, width: c, height: c)
                if accessory.isHidden != hide { accessory.isHidden = hide }
                if !hide { slot += leadingStep }
            } else {
                accessory.frame = CGRect(x: slot, y: chip + fieldHeight - c - pad, width: c, height: c)
                if accessory.isHidden != hideLeading { accessory.isHidden = hideLeading }
                slot += leadingStep
            }
        }
        fieldLeading = lead
        glassContainer.frame = CGRect(x: 0, y: rowTop, width: bounds.width, height: chip + fieldHeight)
        // VOICE: the draft chip sits above the field (leading-aligned, as wide as its content); the field below it.
        field.frame = CGRect(x: lead, y: chip, width: fieldW, height: fieldHeight)
        if let memoChip {
            // Integration: with ☰ and + before the field, the field is too narrow for "Voice Memo 0:12": the chip may
            // use the whole row, starting at the field's edge when it fits there and sliding left when it doesn't.
            let rowW = primaryButton.frame.maxX - side
            let w = min(rowW, memoChip.sizeThatFits(CGSize(width: rowW, height: Self.memoChipHeight)).width)
            let x = max(side, min(lead, primaryButton.frame.maxX - w))
            memoChip.frame = CGRect(x: x, y: 0, width: w, height: Self.memoChipHeight)
        }
        // VOICE: the text's trailing inset makes room for the mic while it shows.
        let text = textSpan(fieldW: fieldW)
        let bottomControls = max(toolbarHeight, macExpandedToolbarHeight)
        textView.frame = CGRect(x: text.lead, y: inlineTop, width: text.width, height: max(0, fieldHeight - inlineTop - bottomControls))
        let inset = textInsets
        // [portal] The placeholder stands 4 pt past the caret, as the desktop's (`PortalComposer.placeholderLead`).
        let hint = card ? ChatMetrics.portalPoints(PortalComposer.placeholderLead) : 0
        placeholderLabel.frame = CGRect(x: text.lead + hint, y: inlineTop + inset.top, width: max(0, text.width - hint), height: ceil(textView.font?.lineHeight ?? 20))
        let shown = Self.shownPlaceholder(placeholder, font: placeholderLabel.font, width: placeholderLabel.bounds.width)
        if placeholderLabel.text != shown { placeholderLabel.text = shown }
        if abs(textView.textContainerInset.top - inset.top) > 0.1 || abs(textView.textContainerInset.bottom - inset.bottom) > 0.1 {
            textView.textContainerInset = inset
        }
        if let targetOffset = pendingScrollOffset {
            pendingScrollOffset = nil
            textView.contentOffset.y = targetOffset
        }
        let micHalf = micSide / 2
        mic.frame = CGRect(x: micCenter.x - micHalf, y: micCenter.y - micHalf, width: micSide, height: micSide)
        // [composer-expand] Dictate stands where the mic stood, on a disc the mic's size.
        let dictate = dictateShown
        if dictateButton.isHidden == dictate { dictateButton.isHidden = !dictate }
        // [portal] In the card it is the mic's own glyph in the mic's place, with no disc; the card's mic is the
        // desktop's size and its placeholder the desktop's ink.
        if dictateButton.showsDisc == card { dictateButton.showsDisc = !card }
        dictateButton.glyphShare = card ? PortalComposer.micShare : 1
        mic.portalGlyph = card
        if placeholderLabel.textColor != placeholderInk { placeholderLabel.textColor = placeholderInk }
        if dictate {
            let half = c / 2
            dictateButton.frame = card ? CGRect(x: micCenter.x - half, y: micCenter.y - half, width: c, height: c)
                : CGRect(x: primaryButton.frame.minX - barScaled(22) - half, y: primaryButton.frame.midY - half, width: c, height: c)
        }
        // [composer-expand] The model chip sits centred in the room between ☰'s disc and the next disc (the mic,
        // Dictate, or Send when neither stands there), at least 8 pt from each, so the gaps either side are the same.
        let compactFieldW = compactRowGeometry(width: bounds.width, side: side).fieldW
        let macChip = barMode ? 0 : macChipWidth(fieldW: compactFieldW)
        let chipShown = modelChipShown && !hideLeading && (barMode || macChip > 0)
        if modelChip.isHidden == chipShown { modelChip.isHidden = !chipShown }
        modelChip.plain = !barMode
        if chipShown, !barMode {
            // [mac] Before the mic's glyph (or the circle while Send shows), 8 pt clear, on the circle's line.
            let p = primaryButton.frame
            // [Mac AAA 2026-11-16] Clear of the circle's own edge (its 36 pt, not 28): beside Send the chip stood 5 px
            // from the circle, against 13 from the mic's glyph.
            let circleHalf = Self.macPlainBox ? MacMessageBox.circle / 2
                : card ? ChatMetrics.portalPoints(PortalComposer.controlSide) / 2 : dp(14)   // [portal] its 36 pt circle
            let end: CGFloat
            if card {
                // [portal] Pack the model pill tightly beside the 36 pt mic button (or primary circle) with the
                // desktop's 2 px tool gap (`PortalComposer.controlGap`).
                let gap = ChatMetrics.portalPoints(PortalComposer.controlGap)
                let micEdge = micCenter.x - ChatMetrics.portalPoints(PortalComposer.controlSide) / 2
                end = (micShown || cardDictateShown ? micEdge : p.midX - circleHalf) - gap
            } else {
                end = (micShown || cardDictateShown ? micCenter.x - dp(12) : p.midX - circleHalf) - dp(8)
            }
            let h = Self.macChipHeight
            modelChip.frame = CGRect(x: (end - macChip).rounded(), y: (p.midY - h / 2).rounded(), width: macChip, height: h)
        } else if chipShown, let last = leadingViews.last {
            let gap = barScaled(8)
            let start = last.frame.maxX - (last.frame.width * 4 / 44).rounded() + gap
            let p = primaryButton.frame
            let nextDisc = micShown || dictate ? p.minX - barScaled(22) - micDiscRadius : p.minX + (p.width * 4 / 44).rounded()
            let h = barScaled(36)
            let room = max(0, nextDisc - gap - start)
            let w = modelChip.fittedWidth(in: room, height: h)
            modelChip.frame = CGRect(x: (start + (room - w) / 2).rounded(), y: (p.midY - h / 2).rounded(), width: w, height: h)
        }
        // [composer-bar] The recorder keeps clear of the circle at the bar's end, as it did beside the old field.
        let recorderLead: CGFloat = barMode && keepsPlusInRecorder ? pad + leadingStep : 0
        let recorderTrail = barMode ? c + pad + barScaled(2) : 0
        // [live words] Under the words the recorder has the bar's bottom row, where it sat before the bar grew.
        let recorderHeight = heardShown ? c : max(c, field.bounds.height - inlineTop)
        let recorderY = heardShown ? field.bounds.height - recorderHeight - pad : inlineTop
        recorderContent?.frame = CGRect(x: recorderLead, y: recorderY,
                                        width: max(0, field.bounds.width - recorderLead - recorderTrail), height: recorderHeight)
        if heardShown { heardView.frame = heardFrame(fieldW: fieldW, fieldX: lead, inlineTop: inlineTop) }
        applySurfaces(side: side, rowTop: rowTop + chip)
        layoutInlineHeader(side: side, chip: chip, bubbleW: bubbleW)
        layoutMacExpandControls(side: side, rowTop: rowTop + chip, inlineTop: inlineTop)
    }

    private func layoutInlineHeader(side: CGFloat, chip: CGFloat, bubbleW: CGFloat) {
        let host = inlineHeaderHost
        if let replyBanner, replyBanner.superview !== host { host.addSubview(replyBanner) }
        if let topAccessory, topAccessory.superview !== host { host.addSubview(topAccessory) }
        let hasReply = replyBanner != nil
        let hasTray = topAccessory != nil && topAccessoryHeight > 0
        guard hasReply || hasTray else {
            topAccessory?.isHidden = true
            topAccessory?.frame = .zero
            return
        }
        let oneBox = Self.oneBox
        let outerRadius: CGFloat = oneBox
            ? (Theme.isDesktop ? min(ChatMetrics.composerRadius, (fieldHeight + dp(6)) / 2)
                : (ComposerStyle.isCompact ? min((fieldHeight + dp(6)) / 2, dp(32)) : Self.macBoxRadius))
            : barRadius
        let sidePad = inlineSidePad
        let innerRadius = max(dp(8), min(dp(16), outerRadius - sidePad))
        let originX: CGFloat = oneBox ? (side - boxOutset) : 0
        let originY: CGFloat = oneBox ? (chip - dp(3)) : 0
        var y = originY + inlineTopPad
        if let replyBanner {
            let replyW = max(0, bubbleW - 2 * sidePad)
            let replyH = replyBanner.height(for: replyW)
            replyBanner.cornerRadius = innerRadius
            replyBanner.frame = CGRect(x: originX + sidePad, y: y, width: replyW, height: replyH)
            y += replyH
            if hasTray { y += inlineItemGap }
        }
        if let topAccessory {
            if hasTray {
                topAccessory.isHidden = false
                let borderInset: CGFloat = oneBox ? HQShape.pixel(traitCollection.displayScale) : 0
                if let tray = topAccessory as? AttachmentTrayView {
                    tray.inlineSideInset = max(0, sidePad - borderInset)
                    tray.tileCornerRadius = max(dp(10), min(dp(14), innerRadius))
                }
                topAccessory.frame = CGRect(x: originX + borderInset, y: y, width: max(0, bubbleW - 2 * borderInset), height: topAccessoryHeight)
            } else {
                topAccessory.isHidden = true
                topAccessory.frame = .zero
            }
        }
    }

    // MARK: [composer-bar] One surface. Look off: ☰, +, the field, the mic and the circle share one glass bar, round at
    // one line (radius = half its 44 pt height) and a rounded rectangle as it grows; ☰, + and the mic are plain glyphs
    // on it (no glass on glass) and the circle is solid. It replaced four glass shapes side by side, which squeezed the
    // field to ~212 pt on a 402 pt phone and left the circle smaller than the buttons beside it.
    // [desktoplook2] Look on, one box (phone-ui-desktop.css:253-266): the same parts in a single bordered box on the
    // editor surface, square-cornered; the field draws nothing of its own. Send keeps its round accent button, as the
    // desktop's.

    private let desktopBoxShadow = UIView()
    /// [portal] The spectrum edge along the foot of the redesigned desktop app's composer card (`PortalComposer`,
    /// portal-composer.css:127-158), drawn only as Portal. The desktop lays it over the bottom 2 px of the card's
    /// padding box, inside the 1 px border, cut by the card's 12 px corners (`overflow: hidden`, :818), and ends the
    /// card's fill above it so the stage shows under it (:99-101). Here it is a view in the box, placed inside the
    /// box's line and cut by the box's corners in the same way (`applySurfaces`). Two things differ, both because the
    /// app's box floats over the transcript where the desktop's card sits on the bare stage: the edge backs itself
    /// with the page colour (a gap in the fill would show messages scrolling through it), and the 2 pt it takes come
    /// out of the 3 pt the box already reaches below its row, where the desktop adds 2 px of padding for it.
    /// A view, not a bare layer, so it rides the box's frame through an animated change of height: both frames are
    /// set in the same layout pass and animate together. Every change that can show, hide or restyle it reaches
    /// `restrokeBox`: light or dark and any theme change (look, skin, side, High Contrast, Corners) through the trait
    /// registration in `init`, which also lays out again; focus through `textViewDidBeginEditing` and
    /// `textViewDidEndEditing` (a layout, then `applySurfaces`); the bar's style through `composerStyleChanged`.
    private let portalEdge = PortalSpectrumEdgeView()
    #if targetEnvironment(macCatalyst)
    private let desktopBox = UIVisualEffectView()
    #else
    private let desktopBox = UIView()
    #endif
    /// [mac-inside-glass] The Mac's message box takes the replies' frost while the window's card is the half-clear one.
    private var macFrostBox: Bool {
        #if targetEnvironment(macCatalyst)
        return Self.macPlainBox && traitCollection[MacGlassCanvasTrait.self] && MacGlassShell.clearCanvas(traitCollection)
        #else
        return false
        #endif
    }
    /// [Mac AAA 2026-11-17] The box's right end (its circle): where a panel for the model's name hangs while the name has
    /// stepped aside in a narrow pane.
    var macTrailingAnchor: UIView { primaryButton }
    /// [mac-ui-issues] The one box's frame (in the composer), nil while the bar isn't the box.
    var macBoxFrame: CGRect? { desktopBox.isHidden || desktopBox.frame.isEmpty ? nil : desktopBox.frame }
    /// [mac-message-box] The Mac's message box in the iOS look: a plain surface, not glass. It has been three things.
    /// Owner 2026-11-08: the iPhone's glass bar "didn't even try to make it look right on a Mac app", so it became the
    /// one box. Owner 2026-11-09 asked for Liquid Glass on it. Owner 2026-11-11: "ours looks like it almost doesn't
    /// belong somehow... it's like the lines and shadows aren't done right", pointing at another Mac chat app's box.
    /// Measured on the glass box: a fill four times the page's brightness (48 against 13), a bright line along its top
    /// and bottom and none down its sides, 14 pt corners on a 61 pt box, the chat smeared through it, and the hint
    /// 3 pt above the line the ☰, +, model and mic stand on. The other app's box is its page one step lighter, one
    /// faint line all round, rounder corners and no shadow. This is that recipe in the look's own colours
    /// (`MacMessageBox`). The Desktop Look keeps its own box.
    static var macPlainBox: Bool { DeviceWord.isMac && !Theme.isDesktop }
    /// [refine 2026-12-08] Where the transcript's rows end behind the Mac's message box, in composer coordinates: just
    /// inside the box's bottom edge, above its corners' curve, where the box is still its full width. The owner's
    /// picture: words showing in the gap under the box. The box's bottom is the composer's own plus the 3 pt it
    /// reaches below the row (`applySurfaces`), so this needs no layout pass of the composer's. Nil: no box.
    /// A frosted box (`macFrostBox`) shows the rows softened through it, so a cut part-way down it would show as a
    /// straight line inside the box: there the rows run to the box's bottom edge, and only its corners' curve lets a
    /// little through, blurred.
    var macBoxClipLine: CGFloat? {
        guard DeviceWord.isMac, Self.oneBox, !desktopBox.isHidden, !desktopBox.frame.isEmpty else { return nil }
        if macFrostBox { return bounds.maxY + dp(3) }
        return bounds.maxY + dp(3) - min(desktopBox.layer.cornerRadius, desktopBox.frame.height / 2)
    }
    /// [mac] The iOS look's one box: rounded, not the Desktop Look's square corners.
    static let macBoxRadius: CGFloat = MacMessageBox.radius
    private var appliedFieldRadius: CGFloat = -1
    /// [bar-over-picture] The bar's glass tint as last applied (`ChatBarGlass`).
    private var appliedBarTint: UIColor?

    /// True in the iOS look on the iPhone and iPad: the field's glass is the whole row's bar. [desktop-composer] In the
    /// iPhone's Desktop Look too, unless Theme › Text Box › Desktop is picked.
    private var barMode: Bool { !Self.oneBox }
    /// [desktop-composer] The Desktop Look leaves the bar's glass alone (`ThemeChrome.solidify`).
    var holdsOwnGlass: Bool { barMode && !Theme.solidChrome }   // [paper-solid] Paper's bar is solid too

    /// The one bordered box (the Desktop Look's), not the glass bar: the Desktop Look with Text Box › Desktop
    /// (`Theme.boxComposer`), and [mac] the Mac in either look. Owner 2026-11-08: "The text input section in the chats
    /// looks like we just took what was Liquid Glass from iOS and didn't even try to make it look right on a Mac app."
    /// The box takes the look's own colours.
    static var oneBox: Bool { Theme.boxComposer || DeviceWord.isMac }
    /// [portal] That box drawn as the redesigned desktop app's composer card (`PortalComposer.drawsCard`): 54 pt at one
    /// line, +, the words from 48 pt, the model's name, the mic and a 36 pt round button 8 pt from its end.
    static var portalCard: Bool { ThemeTable.portalCard }

    /// `points` at the iPhone's 44 pt bar, scaled to this bar's height (the Mac's is 54).
    private func barScaled(_ points: CGFloat) -> CGFloat { (points * ChatMetrics.control / 44).rounded() }

    private var lastShadowBounds: CGRect = .zero
    private var lastShadowRadius: CGFloat = -1

    #if targetEnvironment(macCatalyst)
    /// [mac-polish-1209] `rect` (in `host`'s points) with each edge moved to the nearest whole screen pixel, measured
    /// where it lands in the window, so a one-pixel border draws as one sharp row and column.
    private static func macPixelSnapped(_ rect: CGRect, in host: UIView) -> CGRect {
        let onWindow = host.convert(rect, to: nil)
        let left = HQShape.pixelNudge(onWindow.minX), right = HQShape.pixelNudge(onWindow.maxX)
        let top = HQShape.pixelNudge(onWindow.minY), bottom = HQShape.pixelNudge(onWindow.maxY)
        return CGRect(x: rect.minX + left, y: rect.minY + top,
                      width: max(0, rect.width - left + right), height: max(0, rect.height - top + bottom))
    }
    #endif

    private func applySurfaces(side: CGFloat, rowTop: CGFloat) {
        let desktop = Self.oneBox
        if desktop {
            if glassContainer.effect != nil { glassContainer.effect = nil }
        } else if glassContainer.effect == nil {
            let container = UIGlassContainerEffect()
            container.spacing = ChatMetrics.glassSpacing
            glassContainer.effect = container
        }
        desktopBox.isHidden = !desktop
        // [refine 2026-12-08] Owner: the Mac "should look and feel the same quality" as the reference chat apps. The
        // Mac's message box draws no drop shadow in either look: the 2026-11-11 recipe above was already "one faint
        // line all round ... and no shadow", and the box stands off the page by its fill and its line. The iPhone's
        // Desktop text box keeps its shadow.
        desktopBoxShadow.isHidden = !desktop || DeviceWord.isMac
        // ☰ and + never draw glass of their own: they sit on the bar or in the box. [desktoplook3] A leading button that
        // holds its glass inside (the + circle) is flattened too.
        let leadingGlass = leadingViews.flatMap { view -> [UIVisualEffectView] in
            if let glass = view as? UIVisualEffectView { return [glass] }
            return view.subviews.compactMap { $0 as? UIVisualEffectView }
        }
        // [composer-glass] In the iOS look they hold glass discs, which draw only inside a glass container.
        for part in leadingGlass { flatten(part, holdsGlass: !desktop) }
        flatten(dictateButton, holdsGlass: !desktop)   // [composer-expand] a glyph on the bar
        if desktop {
            flatten(field)
            let trim = boxTrim
            var box = CGRect(x: side - boxOutset, y: rowTop - dp(3) + trim, width: bounds.width - 2 * side + 2 * boxOutset, height: fieldHeight + dp(6) - trim)
            #if targetEnvironment(macCatalyst)
            // [mac-polish-1209] Both looks: every edge of the box on a whole screen pixel. Its top landed half a pixel
            // down and its one-pixel line smeared over two rows at half strength on a 1x screen.
            box = Self.macPixelSnapped(box, in: self)
            #endif
            desktopBox.frame = box
            let plainBox = Self.macPlainBox
            let fill = plainBox ? MacMessageBox.fill : ChatPalette.editor
            #if targetEnvironment(macCatalyst)
            // Soften scrolling text only inside the rounded input, so it stays distinct from the draft.
            if macFrostBox {
                if desktopBox.effect == nil { desktopBox.effect = UIBlurEffect(style: .systemThinMaterial) }
                desktopBox.contentView.backgroundColor = MacGlassShell.composerFrostColor
            } else {
                if desktopBox.effect != nil { desktopBox.effect = nil }
                desktopBox.contentView.backgroundColor = fill
            }
            #else
            desktopBox.backgroundColor = fill
            #endif
            // [mac] The iOS look's box rounder, as a Mac text field in Messages is; Compact uses a full Grok pill.
            // [portal] The text box's own corner (`ChatMetrics.composerRadius`): the bubbles' in every look but
            // Portal, where it is the desktop's composer card unless Corners or Chat Bubbles › Corners was moved.
            let cornerR = Theme.isDesktop
                ? min(ChatMetrics.composerRadius, box.height / 2)
                : (ComposerStyle.isCompact ? min(box.height / 2, dp(32)) : Self.macBoxRadius)
            desktopBox.layer.cornerRadius = cornerR
            desktopBox.layer.cornerCurve = .continuous
            let border = HQShape.pixel(traitCollection.displayScale)
            desktopBox.layer.borderWidth = border
            let portal = ThemeTable.portalDesktop
            #if !targetEnvironment(macCatalyst)
            // [portal] The box's corners cut the edge, as the desktop's card cuts its own. Nothing else is ever in
            // the box, so no other look clips it (the Mac's box always has).
            if desktopBox.clipsToBounds != portal { desktopBox.clipsToBounds = portal }
            #endif
            if portal {
                let edge = PortalComposer.edgeFrame(box: box.size, border: border, height: HQShape.line(PortalComposer.edgeHeight))
                // Its first frame is not a change to animate: only a later one moves with the box.
                if portalEdge.frame.isEmpty { UIView.performWithoutAnimation { portalEdge.frame = edge } } else { portalEdge.frame = edge }
            }
            if !desktopBoxShadow.isHidden {   // [refine 2026-12-08] never on the Mac
                let dark = traitCollection.userInterfaceStyle == .dark
                // [portal] The desktop's card casts its own faint shadow in light and none in dark.
                let own = portal ? PortalComposer.shadow(dark: dark) : nil
                desktopBoxShadow.frame = box
                desktopBoxShadow.layer.shadowColor = UIColor.black.cgColor
                desktopBoxShadow.layer.shadowOpacity = own?.opacity ?? (dark ? 0.34 : 0.085)
                desktopBoxShadow.layer.shadowRadius = own?.radius ?? (dark ? 10 : 8)
                desktopBoxShadow.layer.shadowOffset = own?.offset ?? CGSize(width: 0, height: dark ? 3 : 2)
                if desktopBoxShadow.bounds != lastShadowBounds || abs(cornerR - lastShadowRadius) > 0.1 {
                    lastShadowBounds = desktopBoxShadow.bounds
                    lastShadowRadius = cornerR
                    desktopBoxShadow.layer.shadowPath = CGPath(roundedRect: desktopBoxShadow.bounds, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
                }
            }
            // The desktop's surface keeps its quiet line (styles.css:1997, stroke-secondary); typing steps it up to the
            // bar's own outline, never the accent (a blue ring read as a web form field, owner 2026-10-15).
            // [mac-message-box] The iOS look's box: one even line all round, a step stronger while typing.
            restrokeBox()
        } else if field.effect == nil || appliedBarTint != ChatBarGlass.tint(traitCollection) {
            let tint = ChatBarGlass.tint(traitCollection)
            appliedBarTint = tint
            field.effect = ChatBarGlass.effect(traitCollection, interactive: true)
            field.backgroundColor = nil
        }
        let radius = desktop ? (Theme.isDesktop ? ChatMetrics.fieldRadius : Self.macBoxRadius) : barRadius
        if radius != appliedFieldRadius {
            appliedFieldRadius = radius
            field.cornerConfiguration = .corners(radius: .fixed(radius))
        }
    }

    /// [composer-bar] The bar's corner: half the 44 pt control, plus the two-row inset so the discs stay concentric.
    /// [desktop-corners] In the Desktop Look it follows the look's Corners, so the bar and your messages' boxes round
    /// alike (owner 2026-11-08: "have the radius that the user picks for the chat bubble affect it"): 4 pt above them,
    /// as the discs sit 8 pt in, up to the iOS look's own corner at the slider's end. [portal] From the text box's own
    /// corner (`ChatMetrics.composerRadius`), which is the messages' in every look but Portal.
    private var barRadius: CGFloat {
        let round = ChatMetrics.control / 2 + controlPad
        guard Theme.isDesktop else { return round }
        return min(round, ChatMetrics.composerRadius + controlPad)
    }

    @objc private func backdropChanged() { setNeedsLayout() }

    @objc private func composerStyleChanged() {
        macChipWidthCache = nil
        refitForRows(animated: true)
        updateMic()
        updatePrimary(animated: false)
        primaryButton.refreshStyle()
        for view in leadingAccessories {
            (view as? ComposerPlusButton)?.refreshComposerStyle()
        }
        restrokeBox()
        recomputeHeight(notify: true)
        setNeedsLayout()
    }

    /// `holdsGlass`: a container effect instead of none (it draws nothing itself, and lets a glass disc inside draw).
    private func flatten(_ part: UIVisualEffectView, holdsGlass: Bool = false) {
        DesktopLayout.keepOwnLook(part)
        if holdsGlass {
            if !(part.effect is UIGlassContainerEffect) { part.effect = UIGlassContainerEffect() }
        } else if part.effect != nil {
            part.effect = nil
        }
        part.backgroundColor = .clear
        part.layer.borderWidth = 0
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        if ComposerKeyboard.followsSystem { ComposerKeyboard.apply(to: textView) }
        #if targetEnvironment(macCatalyst)
        ChatTextSelector.putAwayActive()   // [Mac UI check 2026-11-13] V21: one selection at a time
        #endif
        if Self.oneBox { setNeedsLayout() }   // [desktoplook2] focus ring
        refitAtAccessibilitySizes()
        if expanded { refreshModelChip() }   // the catalog may have named the model better since
        refitForRows()
        onBeginEditing?()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        leftFocus = true
        if Self.oneBox { setNeedsLayout() }
        refitAtAccessibilitySizes()
        refitForRows()
    }

    /// [composer-expand] The rows changed: the recorder or a draft memo took the bar or gave it back, or the look
    /// changed. (Focus no longer does: the iOS look's bar is two rows from the start.) `animated` false when the caller
    /// animates the layout itself.
    private var lastExpanded = false
    private func refitForRows(animated: Bool = true) {
        guard expanded != lastExpanded else { return }
        lastExpanded = expanded
        if expanded { refreshModelChip() }
        syncMicPlacement()
        recomputeHeight(notify: true)
        setNeedsLayout()
        guard animated, window != nil, !HQMotion.reduced else { return }
        UIView.animate(withDuration: HQMotion.pane, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {   // motion-ok: Reduce Motion returned in the guard above
            self.layoutIfNeeded()
        }
    }

    /// At accessibility sizes the line cap follows the keyboard (`maxLines`): the field is measured again on focus and
    /// once the keyboard has settled (`keyboardSettled`), never at a fixed delay that a slower keyboard outruns.
    private func refitAtAccessibilitySizes() {
        guard traitCollection.preferredContentSizeCategory.isAccessibilityCategory else { return }
        recomputeHeight(notify: true)
    }

    /// [desktoplook] VOICE: the text view's trailing inset grows while the mic shows.
    private var micInset: CGFloat {
        guard micShown || cardDictateShown else { return 0 }   // [portal] the card's mic stays while words are typed
        if Self.portalCard {
            // [portal] Clear of the mic's 36 pt button, which stands 2 pt before the 36 pt circle (`micCenter`).
            let reach = ChatMetrics.portalPoints(1.5 * PortalComposer.controlSide + PortalComposer.controlGap)
            return max(dp(20), reach - ChatMetrics.control / 2 - ChatMetrics.composerGap + dp(4))
        }
        return Self.macPlainBox && ComposerStyle.isCompact ? dp(38) : dp(20)
    }

    /// [desktoplook] The primary slot moves 4 pt in so its smaller circle sits as far from the box's edge as ☰ does.
    /// [portal] The 36 pt circle 8 pt from the card's end (`PortalComposer.controlInset`), the card reaching
    /// `boxOutset` past the row.
    private var primaryInset: CGFloat {
        guard Self.oneBox else { return 0 }
        guard Self.portalCard else { return dp(4) }
        let slack = (ChatMetrics.control - ChatMetrics.portalPoints(PortalComposer.controlSide)) / 2
        return ChatMetrics.portalPoints(PortalComposer.controlInset) - boxOutset - slack
    }

    /// Where the field starts and how wide it is in a row `width` wide at side inset `side`. [composer-bar] The bar
    /// spans the row. [desktoplook] ☰ and + before the field, unless the recorder has the whole row.
    /// [mac] While expanded, the text spans the full width of the box above the bottom controls row.
    private func rowGeometry(width: CGFloat, side: CGFloat) -> (lead: CGFloat, fieldW: CGFloat) {
        if barMode || macBoxExpanded { return (side, max(0, width - 2 * side)) }
        return compactRowGeometry(width: width, side: side)
    }

    private func compactRowGeometry(width: CGFloat, side: CGFloat) -> (lead: CGFloat, fieldW: CGFloat) {
        let c = ChatMetrics.control
        let leadCount: CGFloat
        if recorderTakesRow {
            leadCount = recorderKeepsPlus ? CGFloat(leadingAccessories.count) : 0
        } else {
            leadCount = CGFloat(leadingViews.count)
        }
        let pad = controlPad
        let lead = side + pad + leadCount * leadingStep
        return (lead, max(0, width - side - c - ChatMetrics.composerGap - lead - primaryInset - pad))
    }

    /// From one leading button (+, ☰) to the next. [desktoplook] 32 pt apart, close like the
    /// desktop's composer icons (24 px, 4 px apart; owner 2026-10-15), and the field starts one step after the last.
    /// [compact-composer] On Mac Compact, + wears a 36 pt disc inside the pill, so the field begins clear of its rim.
    /// [composer-expand] On their discs (in one row or two) they stand 8 pt apart, a 44 pt step.
    private var leadingStep: CGFloat {
        guard Self.oneBox else { return barScaled(44) }
        // [portal] The words start 48 pt into the card past its one leading button (`PortalComposer.textLead`).
        if Self.portalCard { return ChatMetrics.portalPoints(PortalComposer.textLead) - boxOutset - ChatMetrics.fieldPadH }
        return Self.macPlainBox && ComposerStyle.isCompact ? dp(44) : dp(32)
    }

    /// Where the text starts in a field `fieldW` wide and how wide it is. [composer-bar] It starts 10 pt past the last
    /// leading disc and ends 8 pt clear of the circle, or 10 pt clear of the mic's disc while the mic shows.
    private func textSpan(fieldW: CGFloat) -> (lead: CGFloat, width: CGFloat) {
        let padH = ChatMetrics.fieldPadH
        if macBoxExpanded {
            // Leave a clean right column aligned above the Send circle for the top-right collapse button.
            let trail = ceil(ChatMetrics.control / 2) + primaryInset + controlPad + dp(24)
            return (padH, max(40, fieldW - padH - trail))
        }
        guard barMode else {
            let chip = macChipWidth(fieldW: fieldW)
            return (padH, max(0, fieldW - 2 * padH - micInset - (chip > 0 ? chip + dp(10) : 0)))
        }
        // [composer-expand] Two rows: the text has the whole top row, in line with the + disc's edge.
        if expanded { return (barScaled(16), max(0, fieldW - 2 * barScaled(16))) }
        let c = ChatMetrics.control
        let pad = controlPad
        let count = CGFloat(leadingViews.count)
        // [composer-plus] The text keeps 10 pt clear of the last disc's edge (+ or ☰), and of the mic / dictate disc.
        let lead = count > 0 ? pad + (count - 1) * leadingStep + c + 6 : padH + 2
        let micRoom = barScaled(22) + micDiscRadius + 10
        let trail = pad + c + (micShown || dictateShown ? micRoom : barScaled(4))
        return (lead, max(0, fieldW - lead - trail))
    }

    /// The text view's width in a field `fieldW` wide.
    private func textWidth(fieldW: CGFloat) -> CGFloat { max(40, textSpan(fieldW: fieldW).width) }

    /// The width the field's height is measured at: the words row's while it shows ([live words]), else the text's.
    private func measureWidth(fieldW: CGFloat, fieldX: CGFloat) -> CGFloat {
        heardShown ? heardFrame(fieldW: fieldW, fieldX: fieldX).width : textWidth(fieldW: fieldW)
    }

    private var compactTextInsets: UIEdgeInsets {
        let line = textView.font?.lineHeight ?? 20
        let v = max(dp(8), ((minFieldHeight - line) / 2).rounded(.down))
        // [mac-message-box] The words' capitals stand above the middle of their line, so centred by the line they sat
        // 3 pt above the ☰, +, model name and mic (measured: capitals' middle 987.5, the glyphs' 990.5). One line only.
        let drop: CGFloat = Self.macPlainBox && !expanded ? min(MacMessageBox.textDrop, v - dp(8)) : 0
        if drop > 0 { return UIEdgeInsets(top: v + drop, left: 0, bottom: v - drop, right: 0) }
        // [composer-expand] Two rows: the buttons' row below keeps its own room.
        // Owner 2026-10-31 ("it feels cluttered"): 16 pt above the text and 12 pt between it and the discs.
        let topPad = expanded ? (hasInlineHeader ? barScaled(10) : barScaled(16)) : v
        return UIEdgeInsets(top: topPad, left: 0, bottom: expanded ? barScaled(12) : v, right: 0)
    }

    private var textInsets: UIEdgeInsets {
        if macBoxExpanded { return UIEdgeInsets(top: dp(14), left: 0, bottom: dp(10), right: 0) }
        return compactTextInsets
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // [portal] The card lights again each time its chat is shown (`PortalComposer.relights`).
        if window != nil, PortalComposer.relights(leftFocus: leftFocus, focused: textView.isFirstResponder) {
            leftFocus = false
            restrokeBox()
        }
        setNeedsLayout()
    }

    // MARK: Height

    private var maxLines: Int {
        guard traitCollection.preferredContentSizeCategory.isAccessibilityCategory else {
            // Wide quote/comment drafts need room for two quote blocks and the caret below them.
            // Narrow screens keep the existing cap and scroll to the insertion point.
            return SelectionQuotes.lineLimit(draft: text, wide: traitCollection.horizontalSizeClass == .regular,
                                             normal: ChatMetrics.fieldMaxLines)
        }
        // Accessibility sizes: 3 lines, and while typing up to 5 as long as they take at most 40 % of the room above the
        // keyboard (at the largest sizes that stays 3).
        guard textView.isFirstResponder, let window else { return 3 }
        // Only once the keyboard is on screen: on focus the guide still sits at the window's foot, the room is nearly the
        // whole window, and the field would grow to 5 lines and shrink back as the keys came up.
        guard window.keyboardLayoutGuide.layoutFrame.height > window.safeAreaInsets.bottom + 1 else { return 3 }
        let room = window.keyboardLayoutGuide.layoutFrame.minY - window.safeAreaInsets.top
        let line = textView.font?.lineHeight ?? 20
        let fits = Int(((room * 0.4 - textInsets.top - textInsets.bottom) / line).rounded(.down))
        return min(5, max(3, fits))
    }

    /// The text width the field's height was last measured at.
    private var measuredWidth: CGFloat = -1
    private var measuredFit: (width: CGFloat, font: UIFont?, inset: UIEdgeInsets, padding: CGFloat, height: CGFloat)?

    private func fittedDraftHeight(width: CGFloat) -> CGFloat {
        let inset = textView.textContainerInset, padding = textView.textContainer.lineFragmentPadding
        if let fit = measuredFit, fit.width == width, fit.font == textView.font,
           fit.inset == inset, fit.padding == padding, textView.markedTextRange == nil { return fit.height }
        let height = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        measuredFit = textView.markedTextRange == nil ? (width, textView.font, inset, padding, height) : nil
        return height
    }
    private var measuredInlineTop: CGFloat = 0
    private var lastOverflowWidth: CGFloat = -1
    private var lastOverflowUTF16Count: Int = .max
    private var dragCachedExpandedFit: CGFloat?

    /// `fromLayout`: called inside `layoutSubviews` (the screen hears of a new height on the next turn of the run loop,
    /// never from inside its own layout pass).
    private func recomputeHeight(notify: Bool, fromLayout: Bool = false, style: HeightChangeStyle = .line) {
        // [perf] Set only when it moved: each assignment invalidates the text container's layout (every keystroke).
        let inset = textInsets
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        // The row's own width once laid out; before that the screen's (the row spans it), never a fixed guess.
        let rowWidth = bounds.width > 0 ? bounds.width : (superview?.bounds.width ?? window?.bounds.width ?? 0)
        let side = window == nil ? ChatMetrics.composerSideDown : sideInset.rounded()
        let geometry = rowGeometry(width: rowWidth, side: side)
        let bubbleW = rowWidth > 0 ? bubbleWidth(rowWidth: rowWidth, side: side, fieldW: geometry.fieldW) : 320
        let inlineTop = inlineTopHeight(forBubbleWidth: bubbleW)
        measuredInlineTop = inlineTop
        if heardShown, rowWidth > 0 {
            // [live words] The words, then the recorder's one-row height under them.
            let words = heardFrame(fieldW: geometry.fieldW, fieldX: geometry.lead, inlineTop: inlineTop)
            measuredWidth = bounds.width > 0 ? words.width : -1
            lastOverflowUTF16Count = .max
            setFieldHeight(words.maxY + heardGap + ChatMetrics.control + controlPad, notify: notify, fromLayout: fromLayout, style: style)
            return
        }
        let width = rowWidth > 0 ? textWidth(fieldW: geometry.fieldW) : 280 - 2 * ChatMetrics.fieldPadH
        measuredWidth = bounds.width > 0 ? width : -1
        let line = textView.font?.lineHeight ?? 20
        let compactInset = compactTextInsets
        let compactMaxH = ceil(line * CGFloat(maxLines) + compactInset.top + compactInset.bottom)
        let utf16Count = textView.textStorage.length
        // Fast path: once a compact draft has already overflowed `compactMaxH` at this width and only grew, its
        // height stays capped at `compactMaxH`, avoiding full-document TextKit 2 layout on every keystroke.
        if !macBoxExpanded, textView.isScrollEnabled, style == .line,
           abs(width - lastOverflowWidth) < 0.25, utf16Count >= lastOverflowUTF16Count {
            let maxH = compactMaxH
            let h = inlineTop + max(expanded ? 0 : minFieldHeight, maxH) + toolbarHeight
            if DeviceWord.isMac && Self.oneBox {
                updateMacExpandOffered(viewOnlyReason == nil && !recorderTakesRow)
            }
            applyScrollEnabled(true, showIndicator: false)
            setFieldHeight(h, notify: notify, fromLayout: fromLayout, style: style)
            return
        }
        let fitting = fittedDraftHeight(width: width)
        if macBoxExpanded {
            lastOverflowUTF16Count = .max
            let heightBounds = macHeightBounds(compactMaxH: compactMaxH + inlineTop)
            let result = MacComposerExpandRules.expandedFieldHeight(textFitting: fitting, toolbarHeight: macExpandedToolbarHeight + inlineTop,
                                                                    customHeight: macCustomExpandedHeight, bounds: heightBounds)
            updateMacExpandOffered(true)
            applyScrollEnabled(result.scrolls, showIndicator: result.scrolls)
            setFieldHeight(result.height, notify: notify, fromLayout: fromLayout, style: style)
            return
        }
        let maxH = compactMaxH
        // [composer-expand] Two rows: the text's row is as tall as its lines (no 44 pt floor), so one short line doesn't
        // leave an empty band above the buttons.
        let h = inlineTop + max(expanded ? 0 : minFieldHeight, min(ceil(fitting), maxH)) + toolbarHeight
        let scrolls = fitting > maxH + 0.5
        if scrolls {
            lastOverflowWidth = width
            lastOverflowUTF16Count = utf16Count
        } else {
            lastOverflowUTF16Count = .max
        }
        if DeviceWord.isMac && Self.oneBox {
            let offered = viewOnlyReason == nil && MacComposerExpandRules.offersExpand(
                compactFitting: fitting, lineHeight: line, verticalInsets: compactInset.top + compactInset.bottom,
                compactMaxHeight: compactMaxH, isExpanded: false, recorderActive: recorderTakesRow
            )
            updateMacExpandOffered(offered)
        }
        applyScrollEnabled(scrolls, showIndicator: false)
        setFieldHeight(h, notify: notify, fromLayout: fromLayout, style: style)
    }

    private func applyScrollEnabled(_ scrolls: Bool, showIndicator: Bool) {
        if textView.showsVerticalScrollIndicator { textView.showsVerticalScrollIndicator = false }
        // While a spring expand/collapse is in flight, defer disabling scroll until completion so contentOffset can
        // animate smoothly to zero instead of snapping on frame 0.
        if !scrolls, textView.isScrollEnabled, (textView as? ComposerTextView)?.isAnimatingHeight == true {
            pendingScrollEnabled = false
            return
        }
        pendingScrollEnabled = nil
        if textView.isScrollEnabled != scrolls { textView.isScrollEnabled = scrolls }
    }

    private func setFieldHeight(_ h: CGFloat, notify: Bool, fromLayout: Bool, style: HeightChangeStyle = .line) {
        let changed = abs(h - fieldHeight) > 0.5
        guard changed || style == .expandToggle else { return }
        fieldHeight = h
        heightChangeStyle = style
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        guard notify else { return }
        if fromLayout {
            DispatchQueue.main.async { [weak self] in self?.onHeightChange?() }
        } else {
            onHeightChange?()
        }
    }

    // MARK: [mac] Inline smooth expand & top-edge resize

    /// Whether the Mac message box is currently expanded into its spacious full-width editor view.
    private(set) var isMacExpanded = false
    /// Whether the Mac composer can be expanded right now (for menu bar validation and shortcuts).
    var canToggleMacExpand: Bool { DeviceWord.isMac && Self.oneBox && recorderContent == nil && viewOnlyReason == nil && !isHidden }
    private var macBoxExpanded: Bool { DeviceWord.isMac && Self.oneBox && isMacExpanded && recorderContent == nil && viewOnlyReason == nil }
    private var macExpandedToolbarHeight: CGFloat { macBoxExpanded ? ChatMetrics.control + controlPad : 0 }
    private var macCustomExpandedHeight: CGFloat?
    private var macExpandOffered = false
    private var pendingScrollEnabled: Bool?
    private var pendingScrollOffset: CGFloat?
    private weak var reflowSnapshot: UIView?
    #if targetEnvironment(macCatalyst)
    private let macExpandButton = MacComposerExpandButton()
    private let macResizeGrip = MacComposerResizeGrip()
    private var dragStartHeight: CGFloat = 0
    private var dragStartedExpanded = false
    private var dragCompactHeight: CGFloat = 0
    #endif

    /// Toggles the Mac composer between its compact box and its expanded full-width editor.
    func toggleMacExpanded() {
        guard canToggleMacExpand else { return }
        setMacExpanded(!isMacExpanded, animated: true)
    }

    /// Collapses the expanded Mac composer if open (e.g., on Escape). Returns true if it was expanded.
    @discardableResult
    func collapseMacExpanded(animated: Bool = true) -> Bool {
        guard isMacExpanded else { return false }
        setMacExpanded(false, animated: animated)
        return true
    }

    /// Re-clamps expanded height when the chat pane's vertical height changes (e.g. Mac window resized shorter).
    func refitMacExpandedIfNeeded() {
        guard macBoxExpanded else { return }
        recomputeHeight(notify: true, fromLayout: true, style: .interactive)
    }

    /// Called by `ChatViewController` right as a spring expand/collapse animation begins.
    func beginHeightAnimation() {
        (textView as? ComposerTextView)?.isAnimatingHeight = true
    }

    /// Called by `ChatViewController`'s 120 Hz `CADisplayLink` each frame during a spring expand/collapse animation.
    /// Keeps both the text inset clip mask and the box drop shadow locked to live presentation bounds.
    func syncLiveAnimationLayers() {
        (textView as? ComposerTextView)?.syncLiveEdgeFade()
        if !desktopBoxShadow.isHidden, let liveBounds = desktopBoxShadow.layer.presentation()?.bounds, !liveBounds.isEmpty {
            let liveRadius = desktopBox.layer.presentation()?.cornerRadius ?? desktopBox.layer.cornerRadius
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            desktopBoxShadow.layer.shadowPath = UIBezierPath(roundedRect: liveBounds, cornerRadius: liveRadius).cgPath
            CATransaction.commit()
        }
    }

    /// Called by `ChatViewController` when the spring expand/collapse animation settles.
    func finishHeightAnimation() {
        (textView as? ComposerTextView)?.isAnimatingHeight = false
        if !desktopBoxShadow.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            desktopBoxShadow.layer.shadowPath = UIBezierPath(roundedRect: desktopBoxShadow.bounds, cornerRadius: desktopBox.layer.cornerRadius).cgPath
            CATransaction.commit()
        }
        if let pending = pendingScrollEnabled {
            pendingScrollEnabled = nil
            if textView.isScrollEnabled != pending { textView.isScrollEnabled = pending }
        }
    }

    private func collapseMacExpandForSend() {
        isMacExpanded = false
        macCustomExpandedHeight = nil
        pendingScrollOffset = 0
        #if targetEnvironment(macCatalyst)
        macExpandButton.setExpanded(false, animated: true)
        macResizeGrip.showsRestingPill = false
        #endif
    }

    private func macHeightBounds(compactMaxH: CGFloat) -> MacComposerExpandRules.HeightBounds {
        let room = macAvailableHeight?() ?? max(dp(360), (superview?.bounds.height ?? window?.bounds.height ?? 720) - dp(100))
        return MacComposerExpandRules.heightBounds(availableRoom: room, extraHeight: chipExtra + editExtra,
                                                   compactMaxHeight: compactMaxH, controlHeight: ChatMetrics.control)
    }

    private func updateMacExpandOffered(_ offered: Bool) {
        guard offered != macExpandOffered else { return }
        macExpandOffered = offered
        #if targetEnvironment(macCatalyst)
        let animate = window != nil && !HQMotion.reduced
        if offered {
            macExpandButton.isHidden = false
            macResizeGrip.isHidden = false
            if animate {
                macExpandButton.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
                UIView.animate(withDuration: HQMotion.quick, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {   // motion-ok: guarded by !HQMotion.reduced
                    self.macExpandButton.alpha = 1
                    self.macExpandButton.transform = .identity
                }
            } else {
                macExpandButton.alpha = 1
                macExpandButton.transform = .identity
            }
        } else {
            macResizeGrip.isHidden = true
            if animate {
                UIView.animate(withDuration: HQMotion.quick, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseIn]) {   // motion-ok: guarded by !HQMotion.reduced
                    self.macExpandButton.alpha = 0
                    self.macExpandButton.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
                } completion: { _ in
                    if !self.macExpandOffered {
                        self.macExpandButton.isHidden = true
                        self.macExpandButton.transform = .identity
                    }
                }
            } else {
                macExpandButton.alpha = 0
                macExpandButton.isHidden = true
                macExpandButton.transform = .identity
            }
        }
        #endif
    }

    private func layoutMacExpandControls(side: CGFloat, rowTop: CGFloat, inlineTop: CGFloat = 0) {
        #if targetEnvironment(macCatalyst)
        guard DeviceWord.isMac, Self.oneBox, !recorderTakesRow, viewOnlyReason == nil else {
            macExpandButton.isHidden = true
            macResizeGrip.isHidden = true
            return
        }
        let boxTop = rowTop - dp(3) + boxTrim
        let btnSize = dp(30)
        let bx = (primaryButton.frame.midX - btnSize / 2).rounded()
        let by = (inlineTop > 0 ? rowTop + inlineTop + dp(4) : boxTop + dp(10)).rounded()
        macExpandButton.frame = CGRect(x: bx, y: by, width: btnSize, height: btnSize)
        let gripLead = side - boxOutset + dp(24)
        let gripTrail = macExpandButton.frame.minX - dp(10)
        macResizeGrip.frame = CGRect(x: gripLead, y: boxTop - dp(4), width: max(0, gripTrail - gripLead), height: dp(12))
        macResizeGrip.showsRestingPill = macBoxExpanded
        #endif
    }

    /// Smoothly switches the Mac composer between compact and expanded states while preserving scroll position & caret.
    func setMacExpanded(_ want: Bool, animated: Bool, customHeight: CGFloat? = nil) {
        guard DeviceWord.isMac, Self.oneBox else { return }
        if want, recorderTakesRow || viewOnlyReason != nil { return }
        let targetCustom = want ? customHeight : nil
        guard want != isMacExpanded || targetCustom != macCustomExpandedHeight else { return }

        let widthChanging = want != isMacExpanded
        let oldOffset = textView.contentOffset.y
        let oldContentH = textView.contentSize.height
        let oldViewportH = textView.bounds.height
        let lineH = textView.font?.lineHeight ?? 20
        let wasAtBottom = oldContentH > oldViewportH + 1 && (oldContentH - oldViewportH - oldOffset) <= max(dp(24), lineH * 1.2)
        let oldRatio: CGFloat = {
            let oldMax = max(0, oldContentH - oldViewportH)
            return oldMax > 0.5 ? min(1, max(0, oldOffset / oldMax)) : 0
        }()

        // Capture a lightweight snapshot when the text column changes width so the reflow cross-dissolves seamlessly.
        reflowSnapshot?.removeFromSuperview()
        reflowSnapshot = nil
        var fadeSnapshot: UIView?
        if animated && widthChanging && window != nil && !HQMotion.reduced && !textView.text.isEmpty,
           let snap = textView.snapshotView(afterScreenUpdates: false) {
            snap.isUserInteractionEnabled = false
            snap.frame = textView.convert(textView.bounds, to: glassContainer.contentView)
            glassContainer.contentView.addSubview(snap)
            reflowSnapshot = snap
            fadeSnapshot = snap
        }

        isMacExpanded = want
        macCustomExpandedHeight = targetCustom
        #if targetEnvironment(macCatalyst)
        macExpandButton.setExpanded(want, animated: animated)
        macResizeGrip.showsRestingPill = macBoxExpanded
        #endif

        if animated && window != nil && !HQMotion.reduced {
            (textView as? ComposerTextView)?.isAnimatingHeight = true
        }
        recomputeHeight(notify: false, style: animated ? .expandToggle : .line)

        // Compute the smooth target scroll offset for the new viewport size and width so the user keeps their place.
        let rowWidth = bounds.width > 0 ? bounds.width : (superview?.bounds.width ?? window?.bounds.width ?? 0)
        let side = window == nil ? ChatMetrics.composerSideDown : sideInset.rounded()
        let geometry = rowGeometry(width: rowWidth, side: side)
        let newTextW = rowWidth > 0 ? textWidth(fieldW: geometry.fieldW) : 280 - 2 * ChatMetrics.fieldPadH
        let newContentH = fittedDraftHeight(width: newTextW)
        let newViewportH = max(1, fieldHeight - measuredInlineTop - max(toolbarHeight, macExpandedToolbarHeight))
        let newMaxOffset = max(0, newContentH - newViewportH)
        let caretRect = textView.selectedTextRange.map { textView.caretRect(for: $0.end) }
        let approxOffset = widthChanging ? oldRatio * newMaxOffset : oldOffset
        let inset = textInsets
        pendingScrollOffset = MacComposerExpandRules.targetScrollOffset(
            currentOffset: approxOffset, contentHeight: newContentH, viewportHeight: newViewportH,
            caretMinY: widthChanging ? nil : caretRect?.minY, caretMaxY: widthChanging ? nil : caretRect?.maxY,
            topInset: inset.top, bottomInset: inset.bottom, wasAtBottom: wasAtBottom
        )

        heightChangeStyle = animated ? .expandToggle : .line
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        if let onHeightChange {
            onHeightChange()
        } else {
            layoutIfNeeded()
            finishHeightAnimation()
        }

        if let snap = fadeSnapshot {
            textView.alpha = 0.25
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {   // motion-ok: opacity cross-dissolve, guarded by !HQMotion.reduced
                snap.alpha = 0
            } completion: { [weak self, weak snap] _ in
                snap?.removeFromSuperview()
                if self?.reflowSnapshot === snap { self?.reflowSnapshot = nil }
            }
            UIView.animate(withDuration: 0.18, delay: 0.02, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {   // motion-ok: opacity cross-dissolve, guarded by !HQMotion.reduced
                self.textView.alpha = 1
            }
        }
    }

    #if targetEnvironment(macCatalyst)
    private func macResizeDragBegan() {
        dragStartHeight = fieldHeight
        dragStartedExpanded = isMacExpanded
        // Measure current compact height so dragging back down knows where compact rests.
        let rowWidth = bounds.width > 0 ? bounds.width : (superview?.bounds.width ?? window?.bounds.width ?? 0)
        let side = window == nil ? ChatMetrics.composerSideDown : sideInset.rounded()
        let compactGeo = compactRowGeometry(width: rowWidth, side: side)
        let compactChip = macChipWidth(fieldW: compactGeo.fieldW)
        let compactTextW = max(40, compactGeo.fieldW - 2 * ChatMetrics.fieldPadH - micInset - (compactChip > 0 ? compactChip + dp(10) : 0))
        let line = textView.font?.lineHeight ?? 20
        let compactInset = compactTextInsets
        let compactMaxH = ceil(line * CGFloat(maxLines) + compactInset.top + compactInset.bottom)
        dragCachedExpandedFit = nil
        if isMacExpanded {
            let text = textView.text ?? ""
            let font = textView.font ?? HQFont.preferred(.body)
            let measured = (text as NSString).boundingRect(
                with: CGSize(width: compactTextW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font],
                context: nil
            ).height
            let fit = max(line, ceil(measured)) + compactInset.top + compactInset.bottom
            dragCompactHeight = measuredInlineTop + max(minFieldHeight, min(ceil(fit), compactMaxH))
            let geo = rowGeometry(width: rowWidth, side: side)
            dragCachedExpandedFit = fittedDraftHeight(width: textWidth(fieldW: geo.fieldW))
        } else {
            dragCompactHeight = fieldHeight
        }
    }

    private func macResizeDragChanged(deltaUp: CGFloat) {
        let line = textView.font?.lineHeight ?? 20
        let compactInset = compactTextInsets
        let compactMaxH = ceil(line * CGFloat(maxLines) + compactInset.top + compactInset.bottom)
        let heightBounds = macHeightBounds(compactMaxH: compactMaxH + measuredInlineTop)
        let desired = dragStartHeight + deltaUp

        if !isMacExpanded {
            if deltaUp >= MacComposerExpandRules.dragEnterThreshold {
                isMacExpanded = true
                macCustomExpandedHeight = min(heightBounds.maxDrag, max(heightBounds.minDrag, desired))
                macExpandButton.setExpanded(true, animated: true)
                macResizeGrip.showsRestingPill = true
                recomputeHeight(notify: true, style: .interactive)
                let rowWidth = bounds.width > 0 ? bounds.width : (superview?.bounds.width ?? window?.bounds.width ?? 0)
                let side = window == nil ? ChatMetrics.composerSideDown : sideInset.rounded()
                let geo = rowGeometry(width: rowWidth, side: side)
                dragCachedExpandedFit = fittedDraftHeight(width: textWidth(fieldW: geo.fieldW))
            } else {
                let clamped = max(dragCompactHeight, min(dragCompactHeight + MacComposerExpandRules.dragEnterThreshold, desired))
                setFieldHeight(clamped, notify: true, fromLayout: false, style: .interactive)
            }
            return
        }

        let clamped = floor(max(dragCompactHeight, min(heightBounds.maxDrag, desired)))
        macCustomExpandedHeight = clamped
        let textArea = max(0, clamped - measuredInlineTop - macExpandedToolbarHeight)
        let fit: CGFloat
        if let cached = dragCachedExpandedFit {
            fit = cached
        } else {
            let rowWidth = bounds.width > 0 ? bounds.width : (superview?.bounds.width ?? window?.bounds.width ?? 0)
            let side = window == nil ? ChatMetrics.composerSideDown : sideInset.rounded()
            let geometry = rowGeometry(width: rowWidth, side: side)
            fit = fittedDraftHeight(width: textWidth(fieldW: geometry.fieldW))
            dragCachedExpandedFit = fit
        }
        let scrolls = fit > textArea + 0.5
        applyScrollEnabled(scrolls, showIndicator: scrolls)
        setFieldHeight(clamped, notify: true, fromLayout: false, style: .interactive)
    }

    private func macResizeDragEnded(velocityY: CGFloat) {
        let line = textView.font?.lineHeight ?? 20
        let compactInset = compactTextInsets
        let compactMaxH = ceil(line * CGFloat(maxLines) + compactInset.top + compactInset.bottom)
        let heightBounds = macHeightBounds(compactMaxH: compactMaxH + measuredInlineTop)
        let outcome = MacComposerExpandRules.dragOutcome(height: fieldHeight, velocityY: velocityY,
                                                         compactHeight: dragCompactHeight,
                                                         startedExpanded: dragStartedExpanded, bounds: heightBounds)
        switch outcome {
        case .collapse:
            if isMacExpanded {
                setMacExpanded(false, animated: true)
            } else {
                recomputeHeight(notify: true, style: .expandToggle)
            }
        case .expand(let customHeight):
            if isMacExpanded {
                let target = customHeight ?? MacComposerExpandRules.expandedFieldHeight(
                    textFitting: fittedDraftHeight(width: max(40, textView.bounds.width)),
                    toolbarHeight: macExpandedToolbarHeight + measuredInlineTop, customHeight: nil, bounds: heightBounds
                ).height
                macCustomExpandedHeight = customHeight
                if abs(target - fieldHeight) > 0.5 {
                    recomputeHeight(notify: true, style: .expandToggle)
                }
            } else {
                setMacExpanded(true, animated: true, customHeight: customHeight)
            }
        }
    }
    #endif

    // MARK: Text

    func textViewDidChange(_ textView: UITextView) { textChanged() }
    func textViewDidChangeSelection(_ textView: UITextView) {
        #if targetEnvironment(macCatalyst)
        // [Mac UI check 2026-11-13] V21: a click that moves the caret in a focused box puts a bubble's selection away too.
        if textView.isFirstResponder { ChatTextSelector.putAwayActive() }
        #endif
        onDrawerInput?()   // [composer-drawers]
    }

    /// Whether the chat's latest assistant message is asking for a one-time verification code: while the composer is
    /// empty, tag `textView` with `.oneTimeCode` so tapping the regular message box also surfaces OTP AutoFill.
    private var oneTimeCodeHint = false

    func setOneTimeCodeHint(_ on: Bool) {
        oneTimeCodeHint = on
        applyOneTimeCodeHint()
    }

    private func applyOneTimeCodeHint() {
        let wanted: UITextContentType? = (oneTimeCodeHint && textView.text.isEmpty) ? .oneTimeCode : nil
        guard textView.textContentType != wanted else { return }
        textView.textContentType = wanted
        if textView.isFirstResponder { textView.reloadInputViews() }
    }

    private func textChanged(style: HeightChangeStyle = .line) {
        measuredFit = nil
        // [m9/composer] A field holding nothing but leftover line breaks is blank again: the placeholder shows and Send
        // is off (web `return-line-break`; any number of stray Returns, docs/spec/3x-composer.md §2.2). Never while an
        // input method is composing.
        if textView.markedTextRange == nil, ComposerKeyboard.isLeftoverLineBreaks(textView.text ?? "") { textView.text = "" }
        applyOneTimeCodeHint()
        placeholderLabel.isHidden = !textView.text.isEmpty
        recomputeHeight(notify: true, style: style)
        updatePrimary(animated: true)
        onTextChange?(textView.text)
        (editBanner as? ComposerFieldWatching)?.composerTextChanged(textView.text)   // [composer] Save off while blank
        onDrawerInput?()
        updateMic()   // VOICE: the desk keeps its mic beside Send; the phone follows its voice-mode rule
        refitForRows()   // [composer-expand] a draft set from outside (restored, cleared on send)
    }

    func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
        shouldBeginEditing?() ?? true
    }

    /// MENUS (spec 1x §7.4): a picked command that takes more goes ahead of the draft ("/cmd " + draft), the caret after
    /// it, and the keyboard comes up.
    func insertCommand(_ command: String) {
        let result = Self.commandInsert(command, into: text)
        text = result.text
        textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: result.caret, length: 0)
    }

    /// "/cmd " + draft, and where the caret goes (UTF-16). A draft that already starts with a command ("/goal x") has
    /// that command replaced, so picking /compress gives "/compress x", never "/compress /goal x" (spec 1x §8.1's
    /// `^/[^\s/]*(\s|$)`: "/home/me" is a path, not a command).
    nonisolated static func commandInsert(_ command: String, into draft: String) -> (text: String, caret: Int) {
        let prefix = command + " "
        var rest = Substring(draft)
        if rest.first == "/" {
            let name = rest.prefix(while: { !$0.isWhitespace })
            if !name.dropFirst().contains("/") {
                rest = rest.dropFirst(name.count).drop(while: { $0 == " " || $0 == "\t" })
            }
        }
        return (prefix + rest, (prefix as NSString).length)
    }

    /// ⋯ › Prompts: a picked prompt fills an empty field, else goes in at the cursor as dictated words do; the keyboard
    /// comes up with the caret after it.
    func insertPrompt(_ prompt: String) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = prompt
            textView.becomeFirstResponder()
            textView.selectedRange = NSRange(location: (prompt as NSString).length, length: 0)
        } else {
            insertDictation(prompt)
        }
    }

    /// [talk] Dictated words go in at the cursor, with a space before them when the text there does not end in white
    /// space. `focus` brings up the keyboard (false when sending immediately with the keyboard down).
    func insertDictation(_ words: String, focus: Bool = true) {
        let result = Self.dictationInsert(into: textView.text ?? "", selection: textView.selectedRange, words: words)
        text = result.text
        if focus { textView.becomeFirstResponder() }
        textView.selectedRange = NSRange(location: result.caret, length: 0)
    }

    /// The field's text with `words` at the selection, and where the caret goes (UTF-16 offsets).
    nonisolated static func dictationInsert(into text: String, selection: NSRange, words: String) -> (text: String, caret: Int) {
        let whole = text as NSString
        let start = max(0, min(selection.location == NSNotFound ? whole.length : selection.location, whole.length))
        let length = max(0, min(selection.length, whole.length - start))
        let before = whole.substring(to: start)
        let spaced = before.isEmpty || before.last?.isWhitespace == true || before.last?.isNewline == true
        let insert = (spaced ? "" : " ") + words
        return (whole.replacingCharacters(in: NSRange(location: start, length: length), with: insert), start + (insert as NSString).length)
    }

    // MARK: Primary

    private func updatePrimary(animated: Bool) {
        updateStarterAvailability()
        let first = textView.text?.first { !$0.isWhitespace }
        let textPresent = first != nil
        let next: Primary
        // VOICE: the recorder hides the primary while held and shows Send when locked or in review; a draft chip sends.
        let busy = dictating && dictationBusy   // [talk]
        // [talk] The order of docs/spec/3x-talk.md §5.1, as one pure choice (`ComposerPrimaryTests`).
        let memoSend: Bool? = { if case .send(let enabled) = memoPrimary { return enabled } else { return nil } }()
        if viewOnlyReason != nil {
            next = .disabled
        } else {
            next = Self.choosePrimary(memoSend: memoSend, enabled: isEnabled, preparing: attachmentsPreparing, hasText: textPresent,
                                      attachments: attachmentCount, memoChip: memoChip != nil, dictating: dictating, running: isRunning,
                                      talkAvailable: talkAvailable, editingQueued: editingQueued,
                                      allowsDeferredSend: allowsDeferredSend)
        }
        // [Mac AAA 2026-11-16] Reconnecting… with nothing typed there is nothing to send: the circle stays Talk, dimmed,
        // as it will be once the chat is back (it turned into a dim send arrow). Still `.disabled` underneath: nothing
        // starts from it, and the Talk tip and its listeners see no Talk.
        // [Mac AAA rest 2026-11-17] Mac only, as its commit said: the iPhone and iPad keep their dim send arrow.
        let dimTalk = DeviceWord.isMac && next == .disabled && !isEnabled && talkAvailable && !textPresent && attachmentCount == 0 && memoChip == nil
            && memoSend == nil && !editingQueued && !dictating
        let drawn: Primary = dimTalk ? .talk : next
        let hidden = memoPrimary == .hidden || dictationPrimaryHidden
        primaryButton.alpha = hidden ? 0 : busy || dimTalk ? 0.45 : 1
        primaryButton.isUserInteractionEnabled = !hidden && !busy && !dimTalk
        defer {
            if busy || dimTalk { primaryButton.accessibilityTraits.insert(.notEnabled) } else { primaryButton.accessibilityTraits.remove(.notEnabled) }
        }
        // [composer] While a queued message is edited the circle is its Save (spec 3x-composer §15.5).
        defer {
            if memoSend == nil, drawn == .send || drawn == .disabled {
                if dictating && drawn == .send {
                    primaryButton.accessibilityLabel = "Send Dictation"
                } else {
                    primaryButton.accessibilityLabel = editingQueued ? "Save" : "Send"
                }
            }
        }
        defer { if case .send = memoPrimary { primaryButton.accessibilityLabel = "Send Voice Memo" } }   // VOICE
        // The first message can opt into or out of Auto. Queue is useful only during a reply.
        let canPick = isEnabled && next == .send && offersSteerQueue && textPresent && attachmentCount == 0
            && memoPrimary == .normal && memoChip == nil && !editingQueued && !dictating
            && (first != "/" || !SteerRule.isSlashCommand(ChatText.trimmed(text)))
        primaryButton.sendOptions = canPick ? SendWhileBusy.options(running: isRunning, allowAuto: offersAuto) : []
        let saveCheck = editingQueued && memoSend == nil && (drawn == .send || drawn == .disabled)
        guard next != primary || primaryButton.kind != drawn || primaryButton.showsSaveCheck != saveCheck else { return }
        primary = next
        primaryButton.set(drawn, animated: animated && window != nil && UIView.areAnimationsEnabled, saveCheck: saveCheck)
        if dimTalk { primaryButton.isEnabled = false }
        syncMicPlacement()   // [composer-voice]
        onPrimaryChange?()   // [talk]
    }

    /// What the circle is, first match wins (docs/spec/3x-talk.md §5.1).
    nonisolated static func choosePrimary(memoSend: Bool?, enabled: Bool, preparing: Bool, hasText: Bool, attachments: Int, memoChip: Bool,
                                          dictating: Bool, running: Bool, talkAvailable: Bool, editingQueued: Bool = false,
                                          allowsDeferredSend: Bool = false) -> Primary {
        if let memoSend { return (memoSend && !preparing) ? .send : .disabled }
        // Dictation matches hands-free Voice Memo: the row's red Stop (■) inserts the words to edit, and the primary
        // circle is Send (↑) to finish, merge with any text/attachments, and send immediately (unless editing a queued
        // message, preparing attachments, or unable to send right now).
        if dictating {
            if editingQueued { return .stopDictation }
            if preparing { return .disabled }
            return (enabled || (allowsDeferredSend && !memoChip)) ? .send : .disabled
        }
        // [composer] Editing a queued message: the circle is Save (off while blank), Stop waits behind it, and the
        // queue is the phone's own, so it saves offline too (docs/spec/3x-composer.md §15.5).
        if editingQueued { return hasText ? .send : .disabled }
        if !enabled {
            return allowsDeferredSend && !preparing && !memoChip && (hasText || attachments > 0) ? .send : .disabled
        }
        if preparing && (hasText || attachments > 0) { return .disabled }      // [attachments]
        if hasText || attachments > 0 || memoChip { return .send }
        if running { return .stop }
        if talkAvailable { return .talk }
        return .disabled
    }

    /// Where the draft's own text was drawn when it was sent (window coordinates; its lines, not the field around them),
    /// readable from `onSend`: the sent bubble lifts out of it (spec 06 §5.2).
    private(set) var liftSource: CGRect?

    /// [m9/composer] A hardware Return with nothing in the field (see `EmptyReturn`).
    var onHardwareReturnEmpty: (() -> Void)?

    /// Sends the field's text (what the Send button does).
    func submit() {
        // [m9/composer] Public API only: tells the keyboard the selection is about to move, which lets it settle a
        // pending correction of the last word before the text is read (docs/spec/3x-composer.md §2.2; never private
        // keyboard API, never resigning the field).
        if textView.isFirstResponder, textView.markedTextRange == nil {
            textView.inputDelegate?.selectionWillChange(textView)
            textView.inputDelegate?.selectionDidChange(textView)
        }
        let text = ComposerKeyboard.sendText(textView.text ?? "")
        // [attachments] Never while a tile is still preparing (its import may yet fail and leave the send waiting).
        guard (!text.isEmpty || attachmentCount > 0) && !attachmentsPreparing else { return }
        Haptics.play(.light)
        let boxes = [draftTextBox(), attachmentCount > 0 ? accessoryLiftBox?() : nil].compactMap { $0 }
        liftSource = boxes.isEmpty ? nil : boxes.dropFirst().reduce(boxes[0]) { $0.union($1) }
        defer { liftSource = nil }
        let wasMacExpanded = isMacExpanded
        if wasMacExpanded { collapseMacExpandForSend() }
        textView.text = ""
        // Clearing a field mid-autocorrect leaves the keyboard's suggestion state stale; reset it.
        textView.unmarkText()
        textChanged(style: wasMacExpanded ? .expandToggle : .line)
        onSend?(text)
    }

    /// The box around the draft's visible lines, in window coordinates (nil when nothing is drawn).
    /// Queries only the visible range so sending a long multi-paragraph paste never computes selection rects over
    /// hundreds of off-screen lines.
    private func draftTextBox() -> CGRect? {
        guard window != nil else { return nil }
        let visibleBounds = textView.bounds
        let start = textView.closestPosition(to: CGPoint(x: visibleBounds.minX, y: visibleBounds.minY)) ?? textView.beginningOfDocument
        let end = textView.closestPosition(to: CGPoint(x: visibleBounds.maxX, y: visibleBounds.maxY)) ?? textView.endOfDocument
        guard let range = textView.textRange(from: start, to: end)
                ?? textView.textRange(from: textView.beginningOfDocument, to: textView.endOfDocument) else { return nil }
        var box = CGRect.null
        for rect in textView.selectionRects(for: range) where rect.rect.width > 0.5 && rect.rect.height > 0.5 {
            box = box.union(rect.rect)
        }
        box = box.intersection(visibleBounds)
        guard !box.isNull, box.width > 0, box.height > 0 else { return nil }
        return textView.convert(box, to: nil)
    }

    func sendOptionsMenu() -> UIMenu? {
        let modes = primaryButton.sendOptions
        guard !modes.isEmpty else { return nil }
        let chosen = SendWhileBusy.chosen.available(allowAuto: offersAuto)
        let alternate = SendWhileBusy.mode(command: true, chosen: chosen)
        let showsShortcuts = DeviceWord.isMac || GCKeyboard.coalesced != nil
        let actions = modes.map { mode in
            let shortcut = mode == chosen ? " ↩" : mode == alternate ? " ⌘↩" : ""
            let title = mode.title + (showsShortcuts ? shortcut : "")
            let detail: String
            switch mode {
            case .auto: detail = "Let Hermes use a helper if needed"
            case .steer: detail = isRunning ? "Guide the current reply" : "Send directly"
            case .queue: detail = "Send when this reply finishes"
            }
            let action = UIAction(title: title, subtitle: detail, image: UIImage(systemName: mode.symbol)) { [weak self] _ in
                guard let self, self.primary == .send else { return }
                self.send(mode: mode)
            }
            action.accessibilityLabel = mode.title
            action.accessibilityIdentifier = "composer.send." + mode.rawValue
            return action
        }
        return UIMenu(children: actions)
    }

    private func send(command: Bool) {
        if command { send(mode: SendWhileBusy.mode(command: true, chosen: SendWhileBusy.chosen)) }
        else { primaryTapped() }
    }

    private func send(mode: SendWhileBusy) {
        pickedSendMode = mode
        defer { pickedSendMode = nil }
        primaryTapped()
    }

    @objc private func primaryTapped() {
        switch primary {
        case .send:
            if dictating {
                Haptics.play(.light)
                onSendDictation?()
                return
            }
            // VOICE: the recorder's Send, or a draft chip's (with the field's words).
            if memoPrimary != .normal || memoChip != nil {
                Haptics.play(.light)
                onMemoSend?()
                return
            }
            submit()
        case .stop:
            Haptics.play(.rigid)
            onStop?()
        case .stopDictation:
            Haptics.play(.rigid)
            onStopDictation?()
        case .talk:
            // [talk] `W:src/ui-voice/voice-menu.ts:27`: a light tap, then the intro once, then the conversation.
            Haptics.play(.light)
            onTalk?()
        case .disabled:
            break
        }
    }
}

/// [portal] The composer's spectrum edge (`ComposerView.portalEdge`, `PortalComposer`): the desktop's gradient over a
/// backing in the page colour, the opacity for the composer's state on the gradient alone.
final class PortalSpectrumEdgeView: UIView {
    private final class Spectrum: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
    }

    private let gradient = Spectrum()
    private(set) var strength = PortalComposer.edgeRest

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = true
        // Rides the box's foot and width through any change of the box's bounds.
        autoresizingMask = [.flexibleWidth, .flexibleTopMargin]
        backgroundColor = ChatPalette.page
        gradient.frame = bounds
        gradient.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        gradient.alpha = CGFloat(strength)
        if let layer = gradient.layer as? CAGradientLayer {
            layer.colors = PortalComposer.edgeColours.map { $0.uiColor.cgColor }
            layer.locations = PortalComposer.edgeStops.map { NSNumber(value: $0) }
            layer.startPoint = CGPoint(x: 0, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 0.5)
        }
        addSubview(gradient)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The gradient's opacity, eased over the desktop's own time and curve; at once under Reduce Motion, off a
    /// window, and whatever animation the caller is inside (a change of the bar's height must not stretch it).
    func setStrength(_ value: Double) {
        guard value != strength else { return }
        strength = value
        guard window != nil, !HQAccessibility.reduceMotion else {
            UIView.performWithoutAnimation { gradient.alpha = CGFloat(value) }
            return
        }
        let ease = PortalComposer.edgeEase
        UIViewPropertyAnimator(duration: PortalComposer.edgeFade, controlPoint1: CGPoint(x: ease.x1, y: ease.y1),
                               controlPoint2: CGPoint(x: ease.x2, y: ease.y2)) { [gradient] in
            gradient.alpha = CGFloat(value)
        }.startAnimation()
    }
}

/// The primary circle, drawn 36 pt (owner, 2026-10-14: 40 looked too big; 2026-10-24: 32 "is too small") inside the
/// bar's trailing end: Send (tint, white arrow), Stop (label circle, page-colour square), disabled Send. In the iOS
/// look each is a Liquid Glass disc, tinted in that colour (owner 2026-10-31: the blue Talk circle "isn't in Liquid
/// Glass"; Send and Talk at 70 % so the glass shows); disabled Send is plain glass, as the bar's other discs.
/// [desktoplook] The Desktop Look draws it 28 pt and in the text colour for every state, as the desktop's composer
/// (control-classes.ts PRIMARY_ICON_BTN: foreground circle, background glyph; disabled at 30 %; owner 2026-10-15).
final class PrimaryButton: UIControl {
    /// The iOS look's glass (the circle's colour is its tint); the Desktop Look draws `circle` instead.
    private let disc = ComposerGlassDisc()
    private let circle = CAShapeLayer()
    private let glyph = CAShapeLayer()
    /// [talk] Talk's glyph: Apple's waveform symbol, masked so it takes `onTint` (owner, 2026-10-14: the five
    /// hand-drawn bars read as crude blobs).
    private let symbol = CALayer()
    private let symbolMask = CALayer()
    private(set) var kind: ComposerView.Primary = .disabled
    private(set) var showsSaveCheck = false
    // [talk] Talk's name, its hold menu and VoiceOver's way to it (docs/spec/3x-talk.md §5.1).
    var talkName = "Hermes"
    var menuProvider: (() -> UIMenu?)? { didSet { applyTalkExtras() } }
    var onOptions: (() -> Void)? { didSet { applyTalkExtras() } }
    var sendMenuProvider: (() -> UIMenu?)?
    // VoiceOver actions must also change when Queue becomes available mid-draft.
    var sendOptions: [SendWhileBusy] = [] { didSet { if sendOptions != oldValue { applyTalkExtras() } } }
    private var offersSendOptions: Bool { !sendOptions.isEmpty }
    private var holdsMenu: Bool { (kind == .talk && menuProvider != nil) || (kind == .send && offersSendOptions && sendMenuProvider != nil) }
    private let largeContentViewer = UILargeContentViewerInteraction()

    /// The large-content title follows the label as it changes ("Send Voice Memo" is set after the extras run).
    override var accessibilityLabel: String? { didSet { largeContentTitle = accessibilityLabel } }

    /// Held, Talk opens the voice options menu; VoiceOver reaches it through a custom action.
    private func applyTalkExtras() {
        isContextMenuInteractionEnabled = holdsMenu
        // [a11y] A hold at the accessibility text sizes shows the circle's glyph large, named; not where a hold opens
        // Talk's voice options. The viewer's own hold is taken off there too: present, it wins the press over the menu.
        showsLargeContentViewer = !isContextMenuInteractionEnabled
        if showsLargeContentViewer, largeContentViewer.view == nil { addInteraction(largeContentViewer) }
        if !showsLargeContentViewer, largeContentViewer.view != nil { removeInteraction(largeContentViewer) }
        largeContentTitle = accessibilityLabel
        largeContentImage = UIImage(systemName: showsSaveCheck ? "checkmark" : Self.largeSymbol(kind))
        if kind == .talk && onOptions != nil {
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Voice options") { [weak self] _ in self?.onOptions?(); return true }]
        } else if kind == .send && offersSendOptions, let menu = sendMenuProvider?() {
            // VoiceOver exposes the same choices as the hold menu.
            accessibilityCustomActions = menu.children.compactMap { $0 as? UIAction }.map { action in
                UIAccessibilityCustomAction(name: action.accessibilityLabel ?? action.title) { _ in action.performWithSender(nil, target: nil); return true }
            }
        } else {
            accessibilityCustomActions = nil
        }
    }

    /// An item that keeps the menu open changed what the menu shows (Read Replies Aloud's checkmark).
    func refreshVisibleMenu() {
        contextMenuInteraction?.updateVisibleMenu { [weak self] current in
            guard let self, let menu = self.menuProvider?() else { return current }
            return current.replacingChildren(menu.children)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(disc)
        layer.addSublayer(circle)
        layer.addSublayer(glyph)
        layer.addSublayer(symbol)
        symbol.mask = symbolMask
        glyph.lineCap = .round
        glyph.lineJoin = .round
        isAccessibilityElement = true
        accessibilityTraits = .button
        // The disabled Send it starts as (`set` returns early for an unchanged kind, so it never named this one).
        accessibilityLabel = "Send"
        accessibilityIdentifier = "composer.send"
        isEnabled = false
        scalesLargeContentImage = true
        applyTalkExtras()
        PointerEffects.outline(self) { [weak self] in
            guard let self else { return nil }
            let circle = self.drawn
            guard circle.width > 0, circle.height > 0 else { return nil }
            return PointerEffects.Outline(rect: circle, radius: circle.height / 2, overlay: true)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (view: PrimaryButton, _) in view.setNeedsLayout(); view.applyColors() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A 48 pt hit box around the 44 pt slot.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -dp(2), dy: -dp(2)).contains(point)
    }

    /// [talk] Accessibility is told the size that takes the touch (44 pt), not the drawn circle's 40 (stress round 1).
    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: -dp(2), dy: -dp(2)), in: self) }
        set { super.accessibilityFrame = newValue }
    }

    override var isHighlighted: Bool {
        didSet {
            // [a11y] The press shrinks the circle; under Reduce Motion it dims instead.
            let down = isHighlighted
            if HQMotion.reduced {
                transform = .identity
                UIView.animate(withDuration: HQMotion.quick) { self.alpha = down ? 0.6 : 1 }
            } else {
                UIView.animate(withDuration: HQMotion.quick) { self.transform = down ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity }
            }
        }
    }

    func set(_ kind: ComposerView.Primary, animated: Bool, saveCheck: Bool = false) {
        let changedShape = Self.shape(kind) != Self.shape(self.kind) || showsSaveCheck != saveCheck
        showsSaveCheck = saveCheck
        self.kind = kind
        isEnabled = kind != .disabled
        switch kind {
        case .stop: accessibilityLabel = "Stop"; accessibilityIdentifier = "composer.stop"
        case .stopDictation: accessibilityLabel = "Stop Dictation"; accessibilityIdentifier = "composer.stop-dictation"
        case .talk: accessibilityLabel = "Talk with \(talkName)"; accessibilityIdentifier = "composer.talk"
        case .send, .disabled: accessibilityLabel = "Send"; accessibilityIdentifier = "composer.send"
        }
        applyTalkExtras()   // [talk]
        // The circle's colour and its glyph change together (the circle used to turn at once while the old arrow faded
        // out on it: a dark circle with Send's arrow for a few frames). Animated properties, not a snapshot cross-fade:
        // the row may be moving at the same time (a multi-line field shrinking on send).
        let oldFill = circle.presentation()?.fillColor ?? circle.fillColor
        if animated && changedShape, !HQMotion.reduced, !ComposerView.oneBox {
            let tint = discTint()
            UIView.animate(withDuration: HQMotion.quick) { self.disc.tint = tint }   // motion-ok: guarded by HQMotion.reduced
        }
        setNeedsLayout()
        if changedShape { layoutIfNeeded() }
        applyColors()
        if animated && changedShape, !HQMotion.reduced {
            let fill = CABasicAnimation(keyPath: "fillColor")
            fill.fromValue = oldFill
            fill.toValue = circle.fillColor
            fill.duration = 0.15
            circle.add(fill, forKey: "fill")
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 0
            show.toValue = 1
            show.duration = 0.15
            glyph.add(show, forKey: "show")
            symbol.add(show, forKey: "show")
        }
    }

    /// The symbol the large content viewer shows for each kind (the circle itself is drawn in layers).
    private static func largeSymbol(_ kind: ComposerView.Primary) -> String {
        switch kind {
        case .stop: "stop.fill"
        case .stopDictation: "checkmark"
        case .talk: "waveform"
        case .send, .disabled: "arrow.up"
        }
    }

    /// [portal] The arrow last laid out is the desktop's filled one, not the stroked path.
    private var filledArrow = false
    private enum Shape { case arrow, square, bars, check }
    private static func shape(_ kind: ComposerView.Primary) -> Shape {
        switch kind {
        case .stop: .square
        // [talk] A dictation's Stop keeps the words, as Done does: a tick, so it never reads as discard (✕ cancels).
        case .stopDictation: .check
        case .talk: .bars
        case .send, .disabled: .arrow
        }
    }

    // [talk] The voice options menu, anchored to the circle with a circular preview so no rectangle flashes (DECISION T8).
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        let menu = kind == .talk ? menuProvider?() : kind == .send && offersSendOptions ? sendMenuProvider?() : nil
        guard let menu else { return nil }
        if kind == .send { Haptics.play(.light) }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        circlePreview()
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        circlePreview()
    }

    /// The circle as drawn: 36 pt, 4 pt in from the bar's end in its 44 pt slot (the touch takes 48), so its curve
    /// runs parallel to the bar's (radius 18 inside 22). The Mac's 54 pt bar: 44 pt, 5 pt in.
    private var drawn: CGRect {
        if ComposerView.oneBox {
            // [mac-talk-glyph] The Mac's plain box: a 36 pt circle, the box's one filled button (28 in the Desktop Look).
            // [portal] The desktop card's 36 pt circle (`PortalComposer.controlSide`).
            let side: CGFloat = ComposerView.macPlainBox ? MacMessageBox.circle
                : ComposerView.portalCard ? ChatMetrics.portalPoints(PortalComposer.controlSide) : dp(28)
            return bounds.insetBy(dx: (bounds.width - side) / 2, dy: (bounds.height - side) / 2)
        }
        let inset = (bounds.width * 4 / 44).rounded()
        return bounds.insetBy(dx: inset, dy: inset)
    }

    private var primaryShapePath: UIBezierPath {
        // [portal] Round, as the desktop's (`--portal-radius-round`, portal-composer.css:1202, :1223), while the
        // desktop's own corners are drawn; Appearance › Corners moved puts the look's corner back.
        if Theme.isDesktop, !PortalComposer.roundPrimary(ThemeTable.current.state) {
            let r = min(drawn.width / 2, max(dp(5), DesktopRows.radius))
            return UIBezierPath(roundedRect: drawn, cornerRadius: r)
        }
        return UIBezierPath(ovalIn: drawn)
    }

    private func circlePreview() -> UITargetedPreview? {
        guard window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = primaryShapePath
        return UITargetedPreview(view: self, parameters: parameters)
    }

    private static let checkGlyphBasePath = SVGPath.parse("M5 12.5 9.5 17 19 7")
    private static let arrowGlyphBasePath = SVGPath.parse("M12 20V5M5.5 11.5 12 5l6.5 6.5")
    private struct WaveformCacheKey: Hashable {
        let pointSize: Int
        let bold: Bool
        let scale: Int
    }
    private static var waveformCache: [WaveformCacheKey: (image: CGImage, size: CGSize)] = [:]

    private static func cachedWaveform(pointSize: CGFloat, bold: Bool, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        let key = WaveformCacheKey(pointSize: Int((pointSize * 10).rounded()), bold: bold, scale: Int((scale * 10).rounded()))
        if let hit = waveformCache[key] { return hit }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: bold ? .bold : .semibold)
        guard let image = UIImage(systemName: "waveform", withConfiguration: config) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, scale)
        format.opaque = false
        guard let cg = UIGraphicsImageRenderer(size: image.size, format: format).image(actions: { _ in image.draw(at: .zero) }).cgImage else { return nil }
        let entry = (cg, image.size)
        waveformCache[key] = entry
        return entry
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        disc.frame = drawn
        disc.isHidden = ComposerView.oneBox || paperSolidTalk || compactMonochrome
        circle.frame = bounds
        circle.path = primaryShapePath.cgPath
        glyph.frame = bounds
        let s = bounds.width
        // The 36 pt circle's glyphs (owner 2026-10-24: "too small"); the Desktop Look's 28 pt circle keeps the smaller ones.
        let desk = ComposerView.oneBox
        let macTalk = ComposerView.macPlainBox
        symbol.isHidden = kind != .talk
        filledArrow = false
        if kind == .talk {
            glyph.path = nil
            let deskMac = desk && !macTalk && DeviceWord.isMac
            let pointSize: CGFloat = macTalk ? MacMessageBox.talkSymbol : (deskMac ? MacIdiom.half(15) : MacIdiom.half(desk ? 13 : 17))
            let bold = macTalk || deskMac
            let scale = window?.screen.scale ?? traitCollection.displayScale
            if let wf = Self.cachedWaveform(pointSize: pointSize, bold: bold, scale: scale) {
                let size = wf.size
                symbol.frame = CGRect(x: ((s - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(),
                                      width: size.width, height: size.height)
                symbolMask.frame = symbol.bounds
                if symbolMask.contents as AnyObject !== wf.image as AnyObject { symbolMask.contents = wf.image }
                symbolMask.contentsScale = scale
            }
        } else if kind == .stop {
            let side: CGFloat = desk ? dp(9) : dp(12)
            glyph.path = CGPath(roundedRect: CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side),
                                cornerWidth: dp(2), cornerHeight: dp(2), transform: nil)
            glyph.lineWidth = 0
        } else if kind == .stopDictation || showsSaveCheck {
            // A 20 pt tick (15 in the look), drawn like the arrow: a 24-unit path at stroke 2.6.
            let glyphSize: CGFloat = desk ? dp(15) : dp(20), scale = glyphSize / 24
            var t = CGAffineTransform(translationX: (s - glyphSize) / 2, y: (s - glyphSize) / 2).scaledBy(x: scale, y: scale)
            glyph.path = Self.checkGlyphBasePath.copy(using: &t)
            glyph.lineWidth = 2.6 * scale
        } else if ComposerView.portalCard {
            // [portal] The desktop's arrow, filled: a solid head on a thin stem (`PortalComposer.arrow`).
            let arrow = PortalComposer.arrow(side: s, unit: ChatMetrics.portalPoints(100) / 100)
            let path = CGMutablePath()
            path.addLines(between: [arrow.apex, arrow.right, arrow.left])
            path.closeSubpath()
            path.addRect(arrow.stem)
            glyph.path = path
            glyph.lineWidth = 0
            filledArrow = true
        } else {
            // A 20 pt arrow (15 in the look): the 24-unit path at stroke 2.6, scaled to it.
            let glyphSize: CGFloat = desk ? dp(15) : dp(20), scale = glyphSize / 24
            var t = CGAffineTransform(translationX: (s - glyphSize) / 2, y: (s - glyphSize) / 2).scaledBy(x: scale, y: scale)
            glyph.path = Self.arrowGlyphBasePath.copy(using: &t)
            glyph.lineWidth = 2.6 * scale
        }
        CATransaction.commit()
        applyColors()
        PointerEffects.outlineDidLayout(self)
    }

    /// [compact-composer] Compact uses Grok Bot's high-contrast monochrome primary circle (white in Dark, ink in Light)
    /// across Talk, Send, and Stop, with no tinted glass wash.
    private var compactMonochrome: Bool { ComposerStyle.isCompact && !Theme.boxComposer }

    func refreshStyle() {
        setNeedsLayout()
        applyColors()
    }

    /// Paper's Talk circle is opaque rather than the iOS glass tint; other states and skins keep their own treatment.
    private var paperSolidTalk: Bool {
        ThemeTable.current.state.skinID == "paper" && !Theme.boxComposer && kind == .talk
    }

    private func applyColors() {
        let t = traitCollection
        CATransaction.begin(); CATransaction.setDisableActions(true)
        disc.isHidden = ComposerView.oneBox || paperSolidTalk || compactMonochrome
        if compactMonochrome {
            let ink = ChatPalette.label.resolvedColor(with: t)
            let ground = ChatPalette.page.resolvedColor(with: t).cgColor
            let disabledGlyph = ChatPalette.label3.resolvedColor(with: t).cgColor
            circle.fillColor = (kind == .disabled ? ink.withAlphaComponent(0.18) : ink).cgColor
            let active = kind != .disabled
            glyph.fillColor = (kind == .stop || kind == .talk) ? ground : nil
            glyph.strokeColor = (kind == .send || kind == .disabled || kind == .stopDictation) ? (active ? ground : disabledGlyph) : nil
            symbol.backgroundColor = ground
            CATransaction.commit()
            return
        }
        if paperSolidTalk && !ComposerView.oneBox {
            circle.fillColor = ChatPalette.tint.resolvedColor(with: t).cgColor
            glyph.fillColor = ChatPalette.onTint.resolvedColor(with: t).cgColor
            glyph.strokeColor = nil
            symbol.backgroundColor = ChatPalette.onTint.resolvedColor(with: t).cgColor
            CATransaction.commit()
            return
        }
        if ComposerView.oneBox && !Theme.isDesktop {
            // [mac] The iOS look's box: the accent circle with a white glyph, as Messages on the Mac (no glass disc).
            let tint = ChatPalette.tint.resolvedColor(with: t), white = ChatPalette.onTint.resolvedColor(with: t).cgColor
            switch kind {
            case .disabled: circle.fillColor = tint.withAlphaComponent(0.32).cgColor
            case .stop, .stopDictation: circle.fillColor = ChatPalette.label.resolvedColor(with: t).cgColor
            default: circle.fillColor = tint.cgColor
            }
            let ground = kind == .stop || kind == .stopDictation ? ChatPalette.page.resolvedColor(with: t).cgColor : white
            glyph.fillColor = kind == .stop || kind == .talk ? ground : nil
            glyph.strokeColor = kind == .send || kind == .disabled || kind == .stopDictation ? ground : nil
            symbol.backgroundColor = ground
            CATransaction.commit()
            return
        }
        if Theme.boxComposer, ThemeTable.portalDesktop, kind == .send || kind == .disabled {
            // [portal] Send is the desktop's brand circle under the ink on it, at 40 % with nothing to send
            // (portal-composer.css:1198-1215, tokens/color.css:15-16; --portal-opacity-disabled). Talk and Stop stay
            // the high-contrast ink below, as the desktop's.
            let fill = ChatPalette.tintFill.resolvedColor(with: t)
            circle.fillColor = (kind == .disabled ? fill.withAlphaComponent(PortalComposer.disabledOpacity) : fill).cgColor
            let ink = ChatPalette.onTintFill.resolvedColor(with: t).cgColor
            glyph.fillColor = filledArrow ? ink : nil
            glyph.strokeColor = filledArrow ? nil : ink
            CATransaction.commit()
            return
        }
        if Theme.boxComposer {
            // [portal] Talk and Stop: the ink at 90 % under the card's own fill (`PortalComposer.ctaFill`; measured
            // #DCDCDF in dark, #2E2E30 in light). Increase Contrast keeps the whole ink.
            let portal = ThemeTable.portalDesktop
            let full = !portal || t.accessibilityContrast == .high
            let ink = ChatPalette.label.resolvedColor(with: t)
            let ground = (portal ? ChatPalette.editor : ChatPalette.page).resolvedColor(with: t).cgColor
            circle.fillColor = (kind == .disabled ? ink.withAlphaComponent(0.32) : full ? ink : ink.withAlphaComponent(PortalComposer.ctaFill)).cgColor
            glyph.fillColor = kind == .stop || kind == .talk ? ground : nil
            glyph.strokeColor = kind == .send || kind == .disabled || kind == .stopDictation ? ground : nil
            symbol.backgroundColor = ground
            CATransaction.commit()
            return
        }
        circle.fillColor = nil
        disc.tint = discTint()
        switch kind {
        case .send:
            glyph.strokeColor = ChatPalette.onTint.resolvedColor(with: t).cgColor
            glyph.fillColor = nil
        case .talk:
            glyph.fillColor = ChatPalette.onTint.resolvedColor(with: t).cgColor
            glyph.strokeColor = nil
            symbol.backgroundColor = ChatPalette.onTint.resolvedColor(with: t).cgColor
        case .stop:
            glyph.fillColor = ChatPalette.page.resolvedColor(with: t).cgColor
            glyph.strokeColor = nil
        case .stopDictation:
            glyph.strokeColor = ChatPalette.page.resolvedColor(with: t).cgColor
            glyph.fillColor = nil
        case .disabled:
            glyph.strokeColor = ChatPalette.label3.resolvedColor(with: t).cgColor
            glyph.fillColor = nil
        }
        CATransaction.commit()
    }

    /// The glass's tint in the iOS look: Send and Talk in the theme's colour, Stop in the text colour.
    private func discTint() -> UIColor? {
        switch kind {
        // At 70 % the glass shows through and the white glyph still reads (3.5:1 light, 4.5:1 dark; 50 % fell to 2.4).
        // Increase Contrast takes the full colour.
        case .send, .talk:
            ChatPalette.tint.resolvedColor(with: traitCollection)
                .withAlphaComponent(traitCollection.accessibilityContrast == .high ? 1 : 0.7)
        case .stop, .stopDictation: ChatPalette.label.resolvedColor(with: traitCollection)
        case .disabled: nil
        }
    }
}

/// [keyboard] Lets the message box's pull-down run beside the field's own scrolling and the buttons' touches, and
/// asks the box whether a drag is that pull (`ComposerView.pullMayBegin`).
final class ComposerPullGate: NSObject, UIGestureRecognizerDelegate {
    var begins: ((UIPanGestureRecognizer) -> Bool)?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        (gestureRecognizer as? UIPanGestureRecognizer).flatMap { begins?($0) } ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// [quick-thinking] Gates the message box's pull-up for the quick thinking slider: once it claims an upward pull,
/// simultaneous scrolling in the text view or transcript stays off so the finger cleanly scrubs the slider.
final class ComposerThinkingPullGate: NSObject, UIGestureRecognizerDelegate {
    var begins: ((UIPanGestureRecognizer) -> Bool)?
    private(set) var touchOrigin: CGPoint?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchOrigin = touch.location(in: gestureRecognizer.view)
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        (gestureRecognizer as? UIPanGestureRecognizer).flatMap { begins?($0) } ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
}

/// [bar-over-picture] Owner 2026-11-18, on a chat in Dark over a picture that glows bright behind the message bar: "the
/// bottom section looks washed out". Plain Liquid Glass shows the picture through it, so a bright patch there turned the
/// bar (and the Talk tip over it) a pale wash, the hint and the model pill faint on it. In Dark over a chat background
/// the glass is tinted with the page colour at 60 % (the owner's pick, option C of four renders, over B at 35 % and a
/// shade behind the bar); it still reads as glass but as the dark surface the mode promises. Light and a chat without a
/// picture keep the plain glass, as the owner asked ("only when it has a background pic and the phone is in dark mode").
@MainActor enum ChatBarGlass {
    static let alpha: CGFloat = 0.6

    /// The tint the bar's glass takes for `traits`; nil for plain glass.
    static func tint(_ traits: UITraitCollection) -> UIColor? {
        guard traits.userInterfaceStyle == .dark, Backdrop.chats.showsPicture else { return nil }
        return ChatPalette.page.resolvedColor(with: traits).withAlphaComponent(alpha)
    }

    static func effect(_ traits: UITraitCollection, interactive: Bool) -> UIGlassEffect {
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = interactive
        glass.tintColor = tint(traits)
        return glass
    }
}

/// Swipe to Reply's quoted message snippet hosted directly inside the composer bubble: a soft tinted card with a
/// leading accent bar, "Replying to <sender>", one line of the quoted message, and a trailing ✕ button.
final class ComposerInlineReplyView: UIView {
    var onCancel: (() -> Void)?
    var cornerRadius: CGFloat = 14 {
        didSet {
            guard abs(cornerRadius - oldValue) > 0.25 else { return }
            layer.cornerRadius = cornerRadius
        }
    }

    private let accentBar = UIView()
    private let titleLabel = UILabel()
    private let excerptLabel = UILabel()
    private let cancelButton = UIButton(type: .custom).hqPad()

    static func replying(to sender: String, excerpt: String) -> ComposerInlineReplyView {
        ComposerInlineReplyView(title: "Replying to \(sender)", excerpt: excerpt,
                                cancelLabel: "Cancel Reply", identifier: "composer.replying")
    }

    init(title: String, excerpt: String, cancelLabel: String, identifier: String) {
        super.init(frame: .zero)
        accessibilityIdentifier = identifier
        clipsToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = cornerRadius

        accentBar.backgroundColor = ChatPalette.tint
        accentBar.layer.cornerCurve = .continuous
        accentBar.isUserInteractionEnabled = false
        addSubview(accentBar)

        titleLabel.text = title
        titleLabel.font = .menusFont(.footnote, weight: .semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ChatPalette.tintText
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        excerptLabel.text = excerpt
        excerptLabel.font = HQFont.preferred(.footnote)
        excerptLabel.adjustsFontForContentSizeCategory = true
        excerptLabel.textColor = ChatPalette.label2
        excerptLabel.numberOfLines = 1
        excerptLabel.lineBreakMode = .byTruncatingTail
        excerptLabel.accessibilityIdentifier = "\(identifier).note"
        addSubview(excerptLabel)

        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(12), weight: .semibold))
        config.baseForegroundColor = ChatPalette.label2
        config.contentInsets = .zero
        cancelButton.configuration = config
        cancelButton.accessibilityLabel = cancelLabel
        cancelButton.accessibilityIdentifier = "\(identifier).cancel"
        cancelButton.addAction(UIAction { [weak self] _ in
            Haptics.play(.selection)
            self?.onCancel?()
        }, for: .primaryActionTriggered)
        PointerEffects.outline(cancelButton) { [weak cancelButton] in
            guard let cancelButton else { return nil }
            let box = cancelButton.bounds.insetBy(dx: dp(7), dy: dp(7))
            guard box.width > 0, box.height > 0 else { return nil }
            return PointerEffects.Outline(rect: box, radius: box.height / 2, overlay: true)
        }
        addSubview(cancelButton)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (view: ComposerInlineReplyView, _) in
            view.applyColors()
        }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @discardableResult
    func update(title: String, excerpt: String) -> Bool {
        guard titleLabel.text != title || excerptLabel.text != excerpt else { return false }
        titleLabel.text = title
        excerptLabel.text = excerpt
        setNeedsLayout()
        return true
    }

    func height(for width: CGFloat) -> CGFloat {
        let titleH = ceil(titleLabel.font.lineHeight)
        let hasExcerpt = !(excerptLabel.text ?? "").isEmpty
        let excerptH = hasExcerpt ? dp(2) + ceil(excerptLabel.font.lineHeight) : 0
        return max(dp(44), titleH + excerptH + dp(14))
    }

    private func applyColors() {
        let t = traitCollection
        let high = t.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let dark = t.userInterfaceStyle == .dark
        let alpha: CGFloat = dark ? (high ? HQAlpha.pressed : 0.10) : (high ? HQAlpha.border : HQAlpha.hover)
        backgroundColor = ChatPalette.label.resolvedColor(with: t).withAlphaComponent(alpha)
        layer.borderWidth = high ? HQShape.line(0.75) : 0
        layer.borderColor = high ? ChatPalette.separator.resolvedColor(with: t).cgColor : nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let w = bounds.width
        let barW = dp(3)
        let barX = dp(10)
        let barPadY = dp(8)
        accentBar.frame = CGRect(x: barX, y: barPadY, width: barW, height: max(0, h - 2 * barPadY))
        accentBar.layer.cornerRadius = barW / 2

        let closeSize = min(dp(40), h)
        let closeX = max(barX + barW + dp(8), w - closeSize - dp(2))
        cancelButton.frame = CGRect(x: closeX, y: ((h - closeSize) / 2).rounded(), width: closeSize, height: closeSize)

        let textX = barX + barW + dp(8)
        let textW = max(0, cancelButton.frame.minX - textX - dp(4))
        let titleH = ceil(titleLabel.font.lineHeight)
        let hasExcerpt = !(excerptLabel.text ?? "").isEmpty
        if hasExcerpt {
            let excerptH = ceil(excerptLabel.font.lineHeight)
            let gap = dp(2)
            let totalH = titleH + gap + excerptH
            let top = ((h - totalH) / 2).rounded()
            titleLabel.frame = CGRect(x: textX, y: top, width: textW, height: titleH)
            excerptLabel.isHidden = false
            excerptLabel.frame = CGRect(x: textX, y: top + titleH + gap, width: textW, height: excerptH)
        } else {
            titleLabel.frame = CGRect(x: textX, y: ((h - titleH) / 2).rounded(), width: textW, height: titleH)
            excerptLabel.isHidden = true
            excerptLabel.frame = .zero
        }
        PointerEffects.outlineDidLayout(cancelButton)
    }
}
