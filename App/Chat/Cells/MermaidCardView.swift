// [mermaid] Inline Mermaid diagram card inside a chat bubble: crisp vector preview, header with kind label,
// Copy Image (PNG) button, Expand button, tap to open MermaidSheetController, and right-click/long-press Copy Image.

import UIKit

final class MermaidCardView: UIView, UIContextMenuInteractionDelegate {
    static let headerHeight: CGFloat = MacIdiom.pt(34)

    var onExpand: ((MermaidDiagram) -> Void)?
    private var diagram: MermaidDiagram?
    private let header = UIView()
    private let titleLabel = UILabel()
    private let copyButton = UIButton(type: .system).hqPad()
    private let expandButton = UIButton(type: .system).hqPad()
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let tapControl = UIControl()
    /// Puts the copy glyph back after its checkmark.
    private var copyReset: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        // The enclosing BlockView owns the concentric corner radius, fill, and border.
        backgroundColor = .clear

        addSubview(header)
        titleLabel.font = HQFont.scaled(12, weight: .semibold, like: .caption1, cap: 20)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ChatPalette.label2
        // [mermaid-a11y] The reply's words already say "Flowchart diagram"; Copy and Expand are the card's stops.
        titleLabel.isAccessibilityElement = false
        header.addSubview(titleLabel)

        var copyCfg = UIButton.Configuration.plain()
        copyCfg.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(12), weight: .regular))
        copyCfg.baseForegroundColor = ChatPalette.label2
        copyButton.configuration = copyCfg
        copyButton.accessibilityLabel = "Copy Image"
        copyButton.accessibilityIdentifier = "mermaid.card.copy"
        copyButton.addAction(UIAction { [weak self] _ in self?.copyPNG() }, for: .primaryActionTriggered)
        header.addSubview(copyButton)

        var expCfg = UIButton.Configuration.plain()
        expCfg.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(12), weight: .regular))
        expCfg.baseForegroundColor = ChatPalette.label2
        expandButton.configuration = expCfg
        expandButton.accessibilityLabel = "Expand Diagram"
        expandButton.accessibilityIdentifier = "mermaid.card.expand"
        expandButton.addAction(UIAction { [weak self] _ in
            guard let self, let diagram = self.diagram else { return }
            self.onExpand?(diagram)
        }, for: .primaryActionTriggered)
        header.addSubview(expandButton)

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.canCancelContentTouches = true
        #if targetEnvironment(macCatalyst)
        scrollView.delaysContentTouches = false
        #endif
        addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = false
        scrollView.addSubview(imageView)

        // [mermaid-a11y] Not a stop of its own: it does what Expand does.
        tapControl.isAccessibilityElement = false
        tapControl.accessibilityIdentifier = "mermaid.card"
        tapControl.addTarget(self, action: #selector(cardTapped), for: .touchUpInside)
        tapControl.addInteraction(UIContextMenuInteraction(delegate: self))
        scrollView.addSubview(tapControl)

        #if targetEnvironment(macCatalyst)
        PointerEffects.button(copyButton)
        PointerEffects.button(expandButton)
        // [refine 2026-12-08] Removed the fill that greyed the whole drawing under the pointer. The header's Expand
        // button answers the pointer; the scout gives the drawing no fill of its own.
        MacHover.drawsOwnHover(tapControl)
        copyButton.toolTip = "Copy Image"
        expandButton.toolTip = "Expand Diagram"
        #endif

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (view: MermaidCardView, _) in
            view.redraw()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ diagram: MermaidDiagram, size: CGSize) {
        let sameDiagram = self.diagram?.source == diagram.source
        self.diagram = diagram
        titleLabel.text = diagram.kindLabel   // "Flowchart": the syntax's name means nothing to most readers
        let w = size.width
        let h = size.height
        header.frame = CGRect(x: 0, y: 0, width: w, height: Self.headerHeight)
        expandButton.frame = CGRect(x: w - dp(38), y: 0, width: dp(34), height: Self.headerHeight)
        copyButton.frame = CGRect(x: w - dp(74), y: 0, width: dp(34), height: Self.headerHeight)
        titleLabel.frame = CGRect(x: dp(12), y: 0, width: max(40, w - dp(90)), height: Self.headerHeight)
        let viewport = CGRect(x: dp(8), y: Self.headerHeight, width: max(40, w - dp(16)), height: max(40, h - Self.headerHeight - dp(8)))
        scrollView.frame = viewport
        let sized = MermaidRenderer.inlineCanvasSize(for: diagram, maxWidth: viewport.width)
        let canvasSize = CGSize(width: max(viewport.width, sized.canvas.width), height: viewport.height)
        imageView.frame = CGRect(origin: .zero, size: canvasSize)
        tapControl.frame = imageView.frame
        scrollView.contentSize = canvasSize
        scrollView.isScrollEnabled = canvasSize.width > viewport.width + 1
        if !sameDiagram { scrollView.contentOffset = .zero }
        redraw()
    }

    func reset() {
        diagram = nil
        imageView.image = nil
        scrollView.contentOffset = .zero
        copyReset?.cancel()
        copyReset = nil
        setCopyGlyph(copied: false)
    }

    /// [mermaid-5] Copy answers a 44 pt square around its glyph (the header is 34 pt tall), without taking Expand's.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let f = copyButton.frame
        let area = f.insetBy(dx: min(0, (f.width - dp(44)) / 2), dy: min(0, (f.height - dp(44)) / 2))
        if !copyButton.isHidden, area.contains(point), !expandButton.frame.contains(point), self.point(inside: point, with: event) {
            return copyButton
        }
        return super.hitTest(point, with: event)
    }

    private func setCopyGlyph(copied: Bool) {
        var cfg = copyButton.configuration
        cfg?.image = UIImage(systemName: copied ? "checkmark" : "doc.on.doc",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(12), weight: copied ? .semibold : .regular))
        copyButton.configuration = cfg
    }

    private func redraw() {
        guard let diagram, imageView.bounds.width > 10, imageView.bounds.height > 10 else { return }
        imageView.image = MermaidRenderer.renderImage(
            diagram: diagram,
            size: imageView.bounds.size,
            traits: traitCollection,
            scale: max(2, traitCollection.displayScale)
        )
    }

    @objc private func cardTapped() {
        guard let diagram else { return }
        Haptics.play(.selection)
        onExpand?(diagram)
    }

    private func copyPNG() {
        guard let diagram, let png = MermaidRenderer.pngData(for: diagram, traits: traitCollection, scale: 3),
              UIImage(data: png) != nil else { return }
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        Haptics.play(.success)
        HQAnnounce.say("Diagram image copied")
        setCopyGlyph(copied: true)
        copyReset?.cancel()
        copyReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.setCopyGlyph(copied: false)
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let diagram else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let expand = UIAction(title: "Expand Diagram", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in
                self?.onExpand?(diagram)
            }
            let copyImg = UIAction(title: "Copy Image", image: UIImage(systemName: "doc.on.doc")) { _ in
                self?.copyPNG()
            }
            let copySrc = UIAction(title: "Copy Mermaid Source", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { _ in
                UIPasteboard.general.string = diagram.source
                Haptics.play(.success)
                HQAnnounce.say("Mermaid source copied")
            }
            return UIMenu(children: [expand, copyImg, copySrc])
        }
    }
}
