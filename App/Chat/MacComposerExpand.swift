// [mac] Inline smooth expansion for the Mac message box when composing longer text: a subtle top-right expand/collapse
// button and a top-edge resize grip that glide the box into a spacious, full-width writing view above the bottom
// controls row. Pure height/snap math lives in `MacComposerExpandRules` so unit tests can exercise every boundary.

import UIKit

/// Pure sizing and drag-snap rules for the Mac composer's expanded state.
nonisolated enum MacComposerExpandRules {
    /// Minimum number of compact lines before the expand affordance appears on Mac (leaves everyday 1–3 line chats clean).
    static let offerLines: CGFloat = 4
    /// Minimum vertical margin reserved above the expanded composer so the chat header and recent messages stay visible.
    static var minTranscriptRoom: CGFloat { dp(160) }
    /// Minimum vertical margin reserved even while dragging to maximum height.
    static var minDragTranscriptRoom: CGFloat { dp(112) }
    /// Default expanded height cap as a share of available chat pane height.
    static let defaultMaxShare: CGFloat = 0.62
    /// Default expanded height floor as a share of `maxDefault` so clicking Expand always opens a noticeably roomy view.
    static let defaultFloorShare: CGFloat = 0.62
    /// Minimum lift above compact max height when expanded by button tap (when room allows).
    static var minExpandGain: CGFloat { dp(110) }
    /// Upward drag distance past compact height required to enter expanded mode.
    static var dragEnterThreshold: CGFloat { dp(26) }
    /// Flick velocity (pt/s; positive = downward, negative = upward) that snaps collapse or expand on release.
    static let flickVelocity: CGFloat = 420

    struct HeightBounds: Equatable, Sendable {
        /// Minimum spacious height when expanded via button/shortcut.
        var minDefault: CGFloat
        /// Maximum auto-growing height when expanded via button/shortcut.
        var maxDefault: CGFloat
        /// Maximum height reachable via manual top-edge drag.
        var maxDrag: CGFloat
        /// Minimum height while holding an expanded drag before snapping back to compact.
        var minDrag: CGFloat
    }

    enum DragOutcome: Equatable, Sendable {
        case collapse
        case expand(customHeight: CGFloat?)
    }

    /// Whether the Mac expand/collapse affordance should show in the top-right corner of the box.
    static func offersExpand(compactFitting: CGFloat, lineHeight: CGFloat, verticalInsets: CGFloat,
                             compactMaxHeight: CGFloat, isExpanded: Bool, recorderActive: Bool) -> Bool {
        guard !recorderActive else { return false }
        if isExpanded { return true }
        let line = max(12, lineHeight)
        let fourLines = ceil(line * (offerLines - 0.35) + verticalInsets)
        return compactFitting >= fourLines || compactFitting > compactMaxHeight + 0.5
    }

    /// Expanded field height limits for a chat pane with `availableRoom` vertical points between top chrome and composer
    /// bottom, `extraHeight` already taken inside the composer (tray, edit banner, memo chip), and `compactMaxHeight`.
    static func heightBounds(availableRoom: CGFloat, extraHeight: CGFloat, compactMaxHeight: CGFloat,
                             controlHeight: CGFloat) -> HeightBounds {
        let floorCap = max(compactMaxHeight + dp(60), controlHeight * 3)
        let usableDefault = max(floorCap, min(availableRoom * defaultMaxShare, availableRoom - minTranscriptRoom) - extraHeight)
        let usableDrag = max(usableDefault, (availableRoom - minDragTranscriptRoom) - extraHeight)
        let maxDefault = floor(usableDefault)
        let maxDrag = floor(usableDrag)
        let minDefault = floor(min(maxDefault, max(compactMaxHeight + minExpandGain, maxDefault * defaultFloorShare)))
        let minDrag = floor(min(minDefault, compactMaxHeight + dp(36)))
        return HeightBounds(minDefault: minDefault, maxDefault: maxDefault, maxDrag: maxDrag, minDrag: minDrag)
    }

    /// Target `fieldHeight` and scrollability while expanded.
    static func expandedFieldHeight(textFitting: CGFloat, toolbarHeight: CGFloat, customHeight: CGFloat?,
                                    bounds: HeightBounds) -> (height: CGFloat, scrolls: Bool) {
        let contentNeed = ceil(textFitting) + toolbarHeight
        let height: CGFloat
        if let customHeight {
            height = floor(min(bounds.maxDrag, max(bounds.minDrag, customHeight)))
        } else {
            height = floor(min(bounds.maxDefault, max(bounds.minDefault, contentNeed)))
        }
        let textArea = max(0, height - toolbarHeight)
        let scrolls = textFitting > textArea + 0.5
        return (height, scrolls)
    }

    /// Decides whether releasing a top-edge drag collapses back to compact or settles in expanded mode.
    /// `velocityY` is in UIKit coordinates (negative = dragged upward, positive = dragged downward).
    static func dragOutcome(height: CGFloat, velocityY: CGFloat, compactHeight: CGFloat,
                            startedExpanded: Bool, bounds: HeightBounds) -> DragOutcome {
        if velocityY > flickVelocity { return .collapse }
        if velocityY < -flickVelocity {
            let target = height > bounds.minDefault ? min(bounds.maxDrag, height) : nil
            return .expand(customHeight: target)
        }
        let collapseCutoff = startedExpanded ? compactHeight + dp(48) : compactHeight + dragEnterThreshold
        if height <= collapseCutoff { return .collapse }
        let clamped = floor(min(bounds.maxDrag, max(bounds.minDrag, height)))
        return .expand(customHeight: clamped)
    }

    /// Keeps the caret (or bottom of draft when scrolled to the foot) smoothly anchored when the text viewport resizes.
    static func targetScrollOffset(currentOffset: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat,
                                   caretMinY: CGFloat?, caretMaxY: CGFloat?, topInset: CGFloat, bottomInset: CGFloat,
                                   wasAtBottom: Bool) -> CGFloat {
        let maxOffset = max(0, contentHeight - viewportHeight)
        guard maxOffset > 0.5 else { return 0 }
        if wasAtBottom { return maxOffset }
        var offset = min(max(0, currentOffset), maxOffset)
        if let caretMinY, let caretMaxY {
            let visibleTop = offset + topInset
            let visibleBottom = offset + viewportHeight - bottomInset
            if caretMaxY > visibleBottom {
                offset = min(maxOffset, caretMaxY - viewportHeight + bottomInset + 6)
            } else if caretMinY < visibleTop {
                offset = max(0, caretMinY - topInset - 6)
            }
        }
        return min(max(0, offset), maxOffset)
    }
}

/// [mac] Top-right Expand / Collapse button inside the Mac message box.
final class MacComposerExpandButton: UIControl {
    var onTap: (() -> Void)?
    private let iconView = UIImageView()
    private(set) var isExpandedState = false
    private let largeContentViewer = UILargeContentViewerInteraction()
    #if targetEnvironment(macCatalyst)
    private let tooltip = UIToolTipInteraction()
    #endif

    private static var symbolConfig: UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(pointSize: dp(14.5), weight: .medium)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.contentMode = .center
        iconView.isUserInteractionEnabled = false
        addSubview(iconView)
        #if targetEnvironment(macCatalyst)
        MacHover.surface(self, shape: .button)
        tooltip.defaultToolTip = "Expand Message Field (⌃⌘E)"
        addInteraction(tooltip)
        #endif
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "composer.expand"
        showsLargeContentViewer = true
        scalesLargeContentImage = true
        addInteraction(largeContentViewer)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: MacComposerExpandButton, _) in
            view.recolor()
        }
        setExpanded(false, animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Generous hit box around the visual button so clicking the top-right corner feels effortless.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -dp(6), dy: -dp(6)).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.frame = bounds
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        let changed = expanded != isExpandedState
        isExpandedState = expanded
        let symbol = expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let label = expanded ? "Collapse Message Field" : "Expand Message Field"
        accessibilityLabel = label
        largeContentTitle = label
        largeContentImage = UIImage(systemName: symbol)
        #if targetEnvironment(macCatalyst)
        tooltip.defaultToolTip = "\(label) (⌃⌘E)"
        #endif
        guard let image = UIImage(systemName: symbol, withConfiguration: Self.symbolConfig) else { return }
        if animated && changed && !HQMotion.reduced {
            iconView.setSymbolImage(image, contentTransition: .replace)
        } else {
            iconView.image = image
        }
        recolor()
    }

    private func recolor() {
        iconView.tintColor = ChatPalette.composerGlyph
    }

    @objc private func tapped() {
        onTap?()
    }
}

#if targetEnvironment(macCatalyst)
/// [mac] Subtle top-edge drag handle on the Mac message box: shows `resizeUpDownCursor` on hover, reveals a quiet
/// centered grabber pill, tracks vertical drags 1:1 with `MacGripPan`, and double-clicks to toggle expand/collapse.
final class MacComposerResizeGrip: UIView {
    var onDragBegan: (() -> Void)?
    var onDragChanged: ((_ deltaUp: CGFloat) -> Void)?
    var onDragEnded: ((_ velocityY: CGFloat) -> Void)?
    var onDoubleTap: (() -> Void)?

    /// Whether the box is currently expanded (keeps the quiet grabber pill subtly visible).
    var showsRestingPill = false {
        didSet { if showsRestingPill != oldValue { updatePill(animated: true) } }
    }

    private let pill = UIView()
    private var hovering = false
    private var dragging = false
    private lazy var pan = MacGripPan(target: self, action: #selector(dragged(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        pill.isUserInteractionEnabled = false
        pill.layer.cornerCurve = .continuous
        pill.alpha = 0
        addSubview(pill)

        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        addGestureRecognizer(hover)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: MacComposerResizeGrip, _) in
            view.recolor()
        }
        recolor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = dp(32), h = dp(4)
        pill.layer.cornerRadius = h / 2
        pill.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded() + dp(1), width: w, height: h)
    }

    private func recolor() {
        pill.backgroundColor = ChatPalette.label3
    }

    private func updatePill(animated: Bool) {
        let target: CGFloat = dragging ? 0.65 : hovering ? 0.5 : showsRestingPill ? 0.28 : 0
        guard abs(pill.alpha - target) > 0.01 else { return }
        if animated && !HQMotion.reduced {
            UIView.animate(withDuration: HQMotion.hover, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {   // motion-ok: opacity only
                self.pill.alpha = target
            }
        } else {
            pill.alpha = target
        }
    }

    private func updateCursor() {
        MacWindow.cursor(hovering || dragging ? "resizeUpDownCursor" : "arrowCursor")
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        let inside = recognizer.state == .began || recognizer.state == .changed
        guard inside != hovering else { return }
        hovering = inside
        updateCursor()
        updatePill(animated: true)
    }

    @objc private func dragged(_ recognizer: MacGripPan) {
        switch recognizer.state {
        case .began:
            dragging = true
            updateCursor()
            updatePill(animated: true)
            onDragBegan?()
        case .changed:
            let dy = recognizer.travel(in: window).y
            onDragChanged?(-dy)
        case .ended, .cancelled, .failed:
            let velocityY = recognizer.velocity(in: window).y
            dragging = false
            updateCursor()
            updatePill(animated: true)
            onDragEnded?(velocityY)
        default:
            break
        }
    }

    @objc private func doubleTapped() {
        onDoubleTap?()
    }

    override var isHidden: Bool {
        didSet {
            if isHidden, hovering || dragging {
                hovering = false
                dragging = false
                MacWindow.cursor("arrowCursor")
                pill.alpha = 0
            }
        }
    }
}
#endif
