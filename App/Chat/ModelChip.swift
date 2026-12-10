// [composer-expand] The two-row bar's model bubble: the model's name alone ("Opus 5.5") on a 36 pt capsule of Liquid
// Glass ([composer-glass], like the bar's discs), only as wide as the name (owner 2026-11-01, picking it over a bubble
// across the whole room: "the bubble width is small and it only shows the model name"). The effort lives in the panel.
// The composer centres it in the room between ☰ and the mic, so the gaps either side are always even (owner 2026-10-31:
// "more white space to the right … That can never happen"). The words always fit on one line, whatever the model is
// called (owner 2026-10-31: "guarantee this works no matter the model and provider someone uses"; two lines in the
// bubble "would be busy"): a name too long for the room takes all of it, then gives way to its form without the tag
// ("Preview", "Free"), then without its filler words ("Instruct", "2507", "FP8"); each may shrink a little first. Only
// then does the type shrink further. Nothing ends in "…" ("We do not allow that here"). A tap opens the model panel
// (`ModelPanelView`).

import UIKit

final class ModelChip: UIControl {
    /// The bubble's words: the model's name; its effort, when the model has one, is only spoken (VoiceOver, the large
    /// content viewer).
    struct Title: Equatable {
        var name: String
        var effort: String?
        /// The name without its tag ("Gemini 3 Pro" for "Gemini 3 Pro Preview"), for when even the name alone doesn't fit.
        var bareName: String? = nil
    }

    var title: Title? { didSet { if title != oldValue { relabel() } } }
    var onTap: (() -> Void)?

    private let fill = ComposerGlassDisc()
    private let label = FitLabel()
    /// [mac] In the one bordered box (`ComposerView.oneBox`) the bubble is a quiet capsule of the look's fill:
    /// glass on the box's solid surface drew nothing (owner 2026-11-08: "work in the model selector").
    /// [refine 2026-12-08] On the Mac the name is plain words on the box's own fill, with no grey plate behind it at
    /// rest: it read without one, and the reference chat apps show the model that way. The pointer still lights its
    /// shape (`PointerEffects.surface`) and a click deepens that. The iPhone's Desktop text box keeps the capsule.
    var plain = false { didSet { if plain != oldValue { setNeedsLayout() } } }
    private let plainFill = UIView()
    private static let size: CGFloat = 15
    /// [portal] The desktop card's model pill (`ComposerView.portalCard`): 14 pt semibold at ink 90 %
    /// (`PortalComposer.pillSize`, `modelInk`). Every other look keeps its 15 pt name in the text colour.
    var portalPill = false { didSet { if portalPill != oldValue { relabel(); setNeedsLayout() } } }
    /// [portal] The effort beside the name at ink 72 %, where the desktop's card shows its effort pill. One control
    /// still: a tap opens the model panel, which holds the effort. The first thing to go when the words don't fit.
    var showsEffort = false { didSet { if showsEffort != oldValue { relabel(); setNeedsLayout() } } }
    private var wordsFont: UIFont {
        portalPill ? HQFont.system(ofSize: PortalComposer.pillSize, weight: .semibold) : HQFont.system(ofSize: Self.size)
    }
    /// The effort to draw, nil where it is only spoken.
    private var drawnEffort: String? {
        guard portalPill, showsEffort, let effort = title?.effort, !effort.isEmpty else { return nil }
        return effort
    }
    /// Room either side of the words in a bubble fitted to them (its label sits 12 pt in, so the words get 10 more).
    /// [portal] Portal's plain model pill uses compact 8 screen-pt padding so it packs tightly beside the mic.
    private static let fittedPad: CGFloat = MacIdiom.pt(22)
    private var horizontalPad: CGFloat { portalPill ? ChatMetrics.portalPoints(8) : Self.fittedPad }
    private var labelInset: CGFloat { portalPill ? ChatMetrics.portalPoints(8) : dp(12) }

    /// The bubble's width in `room` at `height`: the name plus padding either side, never narrower than a capsule twice
    /// as long as it is high outside Portal (or `height` in Portal's compact pill), never wider than the room.
    /// A name that doesn't fit takes the whole room and its shorter forms (`relabel`).
    func fittedWidth(in room: CGFloat, height: CGFloat) -> CGFloat {
        guard let title, room > 0 else { return 0 }
        let words = ceil(TextFit.oneLineWidth(attributed(title.name, wordsFont, effort: drawnEffort)))
        let floor = portalPill ? height : 2 * height
        return min(room, max(floor, words + 2 * horizontalPad)).rounded()
    }

    /// [Mac AAA 2026-11-16] The narrowest bubble whose words keep their full size: the shortest of the name's forms
    /// (`relabel`) and the label's padding either side. The Mac's box hides the bubble when it has less room (a narrow chat
    /// pane beside an open task drew the name at a fraction of its size), rather than shrinking or cutting the words.
    func fullSizeWidth() -> CGFloat {
        guard let title else { return 0 }
        let font = wordsFont
        var names = [title.name]
        if let bare = title.bareName, !bare.isEmpty { names.append(bare) }
        names.append(ModelNames.compactModelName(title.bareName.flatMap { $0.isEmpty ? nil : $0 } ?? title.name))
        let narrowest = names.map { ceil(TextFit.oneLineWidth(attributed($0, font))) }.min() ?? 0
        return narrowest + 2 * labelInset + 2
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        plainFill.isUserInteractionEnabled = false
        plainFill.isHidden = true
        addSubview(plainFill)
        addSubview(fill)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "Model"
        accessibilityIdentifier = "composer.model"
        showsLargeContentViewer = true
        addInteraction(UILargeContentViewerInteraction())
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        // [mac] Feel list B: the bubble is wider than the app's hover reaches (72 pt); its own capsule, lit.
        // [Mac AAA 2026-11-17] Q21: a pill, so the Desktop Look's pill corner, [portal] and the desktop's 8 pt model
        // pill in Portal (`MacHover.Shape.modelPill`).
        PointerEffects.surface(self, modelPill: true, above: fill)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (chip: ModelChip, _) in
            chip.relabel()
            chip.setNeedsLayout()   // Q21: the fill's corners follow the look
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if plain { plainFill.alpha = PointerEffects.dim(isHighlighted, to: 0.6); return }
            fill.press(isHighlighted)
        }
    }

    /// While the model panel is open its words take the tint, as the thing the panel came out of. The glass stays
    /// as it is: filled with the tint it was a second blue mass beside Send (owner 2026-10-31: "too visually heavy").
    override var isSelected: Bool { didSet { if isSelected != oldValue { recolor() } } }

    private func recolor() {
        UIView.transition(with: label, duration: HQMotion.fade, options: [.transitionCrossDissolve, .allowUserInteraction]) {   // motion-ok: a cross-fade
            self.relabel()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fill.bounds = CGRect(origin: .zero, size: bounds.size)
        fill.center = CGPoint(x: bounds.midX, y: bounds.midY)
        fill.isHidden = plain
        plainFill.isHidden = !plain || DeviceWord.isMac
        if !plainFill.isHidden {
            plainFill.frame = bounds
            // [Mac AAA 2026-11-17] Q21, owner: the Desktop Look's box corner, not a round pill (`HQShape.radius`), as
            // its hover; [portal] the desktop's 8 pt model pill in Portal.
            plainFill.layer.cornerRadius = HQShape.radius(bounds.height / 2, .pill)
            plainFill.layer.cornerCurve = .continuous
            plainFill.backgroundColor = ChatPalette.fill3
        }
        let inset = labelInset
        label.frame = bounds.insetBy(dx: inset, dy: 0)
        relabel()
    }

    /// The first of these that fits on one line, each shrinking to 86 % at most: the name, the name without its tag,
    /// the name without its filler words. Failing all, the last shrinks as far as it must.
    private func relabel() {
        guard let title else { label.attributedText = nil; accessibilityValue = nil; return }
        let font = wordsFont
        let room = max(0, bounds.width - 2 * labelInset)
        var tries: [NSAttributedString] = [attributed(title.name, font)]
        if let effort = drawnEffort { tries.insert(attributed(title.name, font, effort: effort), at: 0) }   // [portal]
        if let bare = title.bareName, !bare.isEmpty, bare != title.name { tries.append(attributed(bare, font)) }
        let plain = title.bareName.flatMap { $0.isEmpty ? nil : $0 } ?? title.name
        let compact = ModelNames.compactModelName(plain)
        if compact != plain { tries.append(attributed(compact, font)) }
        var text = tries[tries.count - 1]
        // [Mac AAA 2026-11-16] The Mac's box takes the first form that fits at full size (its bubble is never narrower).
        let floor = self.plain ? 1 : TextFit.oneLineFloor
        if room > 0, let fits = tries.first(where: { TextFit.oneLineWidth($0) * floor <= room }) { text = fits }
        label.attributedText = text
        accessibilityValue = [title.name, title.effort].compactMap { $0 }.joined(separator: ", ")
        largeContentTitle = [title.name, title.effort].compactMap { $0 }.joined(separator: " ")
    }

    private func attributed(_ name: String, _ font: UIFont, effort: String? = nil) -> NSAttributedString {
        guard portalPill else {
            return NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: isSelected ? ChatPalette.tint : ChatPalette.label])
        }
        // [portal] Resolved here: the chip relabels on every change of light, dark and theme.
        let ink = ChatPalette.label.resolvedColor(with: traitCollection)
        let nameInk = isSelected ? ChatPalette.tint.resolvedColor(with: traitCollection) : ink.withAlphaComponent(PortalComposer.modelInk)
        let words = NSMutableAttributedString(string: name, attributes: [.font: font, .foregroundColor: nameInk])
        guard let effort else {
            words.append(caret(effort: false, font: font, ink: ink))
            return words
        }
        // 18 pt between the two, as between the desktop's pills' words (6 + 2 + 10, portal-composer.css:1089, :1129).
        let gap = max(0, ChatMetrics.portalPoints(18) - ceil((" " as NSString).size(withAttributes: [.font: font]).width))
        words.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: gap]))
        // The pills are Medium; only the model's own label is 600 (portal-composer.css:1135; measurements :100).
        let quiet = HQFont.system(ofSize: font.pointSize, weight: .medium)
        words.append(NSAttributedString(string: effort, attributes: [.font: quiet, .foregroundColor: ink.withAlphaComponent(PortalComposer.effortInk)]))
        words.append(caret(effort: true, font: font, ink: ink))
        return words
    }

    /// [portal] The lane's one caret after its last word (`PortalComposer.caret`): the chip opens the model panel,
    /// which holds the effort, so it is a menu's trigger as the desktop's pills are. The symbol's point size is 0.7
    /// of the desktop's glyph box: its chevron's ink is 0.6 of the box (6 px in the 10 px one, desktop-02a) and the
    /// symbol's 0.86 of its size.
    private func caret(effort: Bool, font: UIFont, ink: UIColor) -> NSAttributedString {
        let spec = PortalComposer.caret(effort: effort)
        let config = UIImage.SymbolConfiguration(pointSize: ChatMetrics.portalPoints(spec.box) * 0.7, weight: .medium)
        guard let image = UIImage(systemName: "chevron.down", withConfiguration: config)?
            .withTintColor(ink.withAlphaComponent(spec.ink), renderingMode: .alwaysOriginal) else { return NSAttributedString() }
        let out = NSMutableAttributedString()
        // A no-break space, so the caret never wraps away from its word.
        let space = "\u{00A0}"
        let gap = max(0, ChatMetrics.portalPoints(PortalComposer.caretGap) - ceil((space as NSString).size(withAttributes: [.font: font]).width))
        out.append(NSAttributedString(string: space, attributes: [.font: font, .kern: gap]))
        let mark = NSTextAttachment()
        mark.image = image
        mark.bounds = CGRect(x: 0, y: ((font.xHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
        let drawn = NSMutableAttributedString(attachment: mark)
        drawn.addAttribute(.font, value: font, range: NSRange(location: 0, length: drawn.length))
        out.append(drawn)
        return out
    }

    #if DEBUG
    /// Tests: the words as drawn.
    var debugLabel: FitLabel { label }

    /// [Mac AAA 2026-11-17] `-HQDebugHoverModelChip YES`: the chip drawn hovered once it has been on screen 5 s (tours
    /// can't move the pointer), to photograph its hover's shape.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if targetEnvironment(macCatalyst)
        guard window != nil, UserDefaults.standard.bool(forKey: "HQDebugHoverModelChip") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.window != nil else { return }
            MacHover.debugHoverSurface(self)
        }
        #endif
    }
    #endif

    @objc private func tapped() {
        Haptics.play(.selection)
        onTap?()
    }
}
