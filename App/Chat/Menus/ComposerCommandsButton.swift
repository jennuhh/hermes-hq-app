import UIKit

/// The composer's ☰ commands button (spec 1x §7.1, spec 06 §4.3): SF `line.3.horizontal` in label-2 —
/// the same glyph size and weight as the + beside it (verify round 1: the 14-unit path drew ~12 pt lines next to a
/// ~19 pt +) — and a 48 pt touch target. Telegram's menu button; no haptic on tap (owner). [composer-bar] The composer
/// takes its glass away: it is a plain glyph on the bar, and a press shows the mic's soft 36 pt circle behind it.
final class ComposerGlassButton: UIVisualEffectView {
    var onTap: (() -> Void)?
    var isEnabled = true {
        didSet {
            alpha = isEnabled ? 1 : 0.4
            accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
        }
    }

    private let glyph = UIImageView()
    private var symbol: String
    /// [openclaw-look] The Approvals shield follows the gateway's policy: another symbol, and a colour of its own
    /// (nil: the bar's glyph colour, as ☰).
    private var tintOverride: UIColor?

    func setSymbol(_ name: String, tint: UIColor?) {
        guard name != symbol || tint != tintOverride else { return }
        symbol = name
        tintOverride = tint
        largeContentImage = UIImage(systemName: name)
        recolor()
    }
    /// [composer-expand] On a 36 pt glass disc like the +'s (the two-row bar's buttons), the glyph in label.
    var showsDisc = false { didSet { if showsDisc != oldValue { disc.isHidden = !showsDisc; recolor(); PointerEffects.outlineDidLayout(self) } } }
    private let disc: ComposerGlassDisc = {
        let view = ComposerGlassDisc()
        view.isHidden = true
        return view
    }()
    /// [composer-bar] The press, as the mic draws it (`MemoMicControl`): a Fill 3 circle 4 pt in from the slot.
    private let pressedCircle = ComposerGlassButton.makePressedCircle()

    static func makePressedCircle() -> UIView {
        let circle = UIView()
        circle.backgroundColor = ChatPalette.fill3
        circle.isUserInteractionEnabled = false
        circle.alpha = 0
        return circle
    }

    /// Shows or hides `circle` for a press. Only in the iOS look: the Desktop Look's box keeps its quiet icons.
    static func showPress(_ circle: UIView, _ down: Bool) {
        let show = down && !ComposerView.oneBox
        guard (circle.alpha > 0.5) != show else { return }
        UIView.animate(withDuration: show ? 0.08 : 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {   // motion-ok: opacity only
            circle.alpha = show ? 1 : 0
        }
    }

    /// [composer-bar] 20 pt regular, the mic's own glyph, so the three glyphs on the bar draw one weight (18 pt medium
    /// read heavier than the mic beside them); the Desktop Look's lighter 16 pt regular (the desktop's thin-line composer
    /// icons, owner 2026-10-15: the bold ☰ and + read cheap). Shared with the + button.
    static var glyphConfiguration: UIImage.SymbolConfiguration {
        // [mac] Stress test 2026-10-28 #69: the Mac's Desktop Look box is 51 pt tall (Grok Bot's), not the iPhone's 40,
        // and its 16 pt ☰ and + read as specks beside the 20 pt mic; they grow with the box (16 × 51 / 40 ≈ 20).
        ComposerView.oneBox ? UIImage.SymbolConfiguration(pointSize: MacIdiom.half(DeviceWord.isMac ? 20 : 16), weight: .regular)
                        : UIImage.SymbolConfiguration(pointSize: MacIdiom.half(20), weight: .regular)
    }

    /// On a disc: the +'s own 17 pt semibold.
    static var discConfiguration: UIImage.SymbolConfiguration { UIImage.SymbolConfiguration(pointSize: MacIdiom.half(17), weight: .semibold) }

    /// `symbol`: an SF Symbol drawn like the + button's (label-2, `glyphConfiguration`).
    init(symbol: String, label: String, identifier: String) {
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = true
        self.symbol = symbol
        super.init(effect: glass)
        cornerConfiguration = .capsule()
        glyph.contentMode = .center
        glyph.isUserInteractionEnabled = false
        contentView.addSubview(disc)
        contentView.addSubview(pressedCircle)
        contentView.addSubview(glyph)
        #if targetEnvironment(macCatalyst)
        // [mac] Feel list B (2026-11-13): ☰ answers the pointer as the + beside it does (it is not a control, so the
        // app's hover never found it): fitted to the glyph/disc instead of the full 54 pt slot so it never crowds +.
        MacHover.surface(self, shape: .button, above: disc, host: contentView)
        #endif
        PointerEffects.outline(self) { [weak self] in
            guard let self else { return nil }
            let box = self.contentView.bounds
            guard box.width > 0, box.height > 0 else { return nil }
            if self.showsDisc {
                let frame = self.convert(self.disc.frame, from: self.contentView)
                return PointerEffects.Outline(rect: frame, radius: frame.height / 2, plate: self.contentView)
            }
            let side = min(dp(30), min(box.width, box.height))
            let rect = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
            return PointerEffects.Outline(rect: self.convert(rect, from: self.contentView),
                                          radius: HQShape.radius(side / 2, .control), plate: self.contentView)
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = label
        accessibilityIdentifier = identifier
        // [a11y] The glyph keeps its size at the accessibility text sizes; a hold shows it large, named.
        showsLargeContentViewer = true
        largeContentTitle = label
        largeContentImage = UIImage(systemName: symbol)
        scalesLargeContentImage = true
        addInteraction(UILargeContentViewerInteraction())
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ComposerGlassButton, _) in view.recolor() }
        recolor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A 48 pt hit box around the 44 pt slot.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -dp(2), dy: -dp(2)).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glyph.frame = contentView.bounds
        pressedCircle.frame = contentView.bounds.insetBy(dx: dp(4), dy: dp(4))
        pressedCircle.layer.cornerRadius = pressedCircle.bounds.width / 2
        disc.bounds = CGRect(origin: .zero, size: pressedCircle.frame.size)   // (the press scales it: no frame)
        disc.center = CGPoint(x: pressedCircle.frame.midX, y: pressedCircle.frame.midY)
        PointerEffects.outlineDidLayout(self)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if isEnabled { press(true) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        press(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        press(false)
    }

    /// On its disc the glass sinks; a bare glyph shows the soft circle.
    private func press(_ down: Bool) {
        if showsDisc { disc.press(down) } else { Self.showPress(pressedCircle, down) }
        // [mac] The Desktop Look's box shows no circle (`showPress`): there the press is the hover's disc, deeper.
        if ComposerView.oneBox { PointerEffects.press(self, down) }
    }

    /// [portal] A bare glyph's size over the mic's 20 pt (the card's Dictate: `PortalComposer.micShare`); 1: the
    /// bar's shared `glyphConfiguration`.
    var glyphShare: CGFloat = 1 { didSet { if glyphShare != oldValue { recolor() } } }

    private func recolor() {
        pressedCircle.backgroundColor = ChatPalette.fill3
        glyph.tintColor = tintOverride ?? (showsDisc ? ChatPalette.label : ChatPalette.composerGlyph)
        let bare = glyphShare == 1 ? Self.glyphConfiguration
                                   : UIImage.SymbolConfiguration(pointSize: MacIdiom.half(20) * glyphShare, weight: .regular)
        glyph.image = UIImage(systemName: symbol, withConfiguration: showsDisc ? Self.discConfiguration : bare)
    }

    @objc private func tapped() {
        guard isEnabled else { return }
        onTap?()
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        onTap?()
        return true
    }
}

/// [composer-glass] The two-row bar's discs (+, ☰, the mic, Dictate) and its model bubble each stand on Liquid Glass of
/// their own (owner 2026-10-31: "all of the bubbles in the chat thing to be liquid glass"): a lens on the bar's glass,
/// whose edge catches the light. A press sinks it a little (it dims instead under Reduce Motion). `tint` colours the
/// glass: the bubble, while its panel is open. The Desktop Look never shows these.
final class ComposerGlassDisc: UIVisualEffectView {
    var tint: UIColor? { didSet { if tint != oldValue { glaze() } } }

    init() {
        super.init(effect: nil)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        cornerConfiguration = .capsule()
        glaze()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func glaze() {
        let glass = UIGlassEffect(style: .regular)
        glass.tintColor = tint
        effect = glass
    }

    func press(_ down: Bool) {
        HQMotion.spring(duration: 0.32, damping: 0.8, changes: {
            self.transform = down ? CGAffineTransform(scaleX: 0.9, y: 0.9) : .identity
        }, reduced: { self.alpha = down ? 0.6 : 1 })
    }
}
