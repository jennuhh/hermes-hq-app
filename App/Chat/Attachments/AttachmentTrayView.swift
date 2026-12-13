import UIKit

// The attachment tray above the composer row (docs/spec/1x-attachments.md §6.2): a horizontal row of 64 pt tiles —
// photos as square thumbnails, files as cards with their kind, name and "PDF · 2.4 MB" — each with its upload state
// (preparing, waiting, uploading ring, failed) and a remove button. [glass-phone] The band is a native Liquid Glass
// panel (owner 2026-10-30: "more Liquid Glass"), a rounded card on the composer row's edges, 10 pt around the tiles.
// Every tile stays fully opaque (its card is the page colour, under the photo, the icon and the words): the owner saw
// the transcript "read straight through the tile and its name" on the web's see-through tray, and only the glass
// between the tiles may show it now. The Desktop Look has no glass: there the band is today's opaque page-colour strip
// (drawn here, so ThemeChrome leaves the panel alone).

@MainActor protocol AttachmentTrayDelegate: AnyObject {
    func trayRemove(_ id: String)
    func trayRetry(_ id: String)
    func trayOpen(_ id: String, from view: UIView)
}

final class AttachmentTrayView: UIView {
    static let tileHeight: CGFloat = MacIdiom.pt(64)
    /// The tray's height inside the composer bubble: just the tile row itself; the bubble provides surrounding padding.
    @MainActor static var height: CGFloat { tileHeight }

    weak var delegate: AttachmentTrayDelegate?
    /// Horizontal inset from the bubble's edges to the first and last tiles (set by `ComposerView`).
    var inlineSideInset: CGFloat = 10 { didSet { if abs(inlineSideInset - oldValue) > 0.25 { setNeedsLayout() } } }
    /// Concentric corner radius applied to tiles inside the composer bubble (set by `ComposerView`).
    var tileCornerRadius: CGFloat = 14 {
        didSet {
            guard abs(tileCornerRadius - oldValue) > 0.25 else { return }
            for tile in tiles.values { tile.tileCornerRadius = tileCornerRadius }
        }
    }
    /// Kept for callers that sync with the field's leading edge.
    var leadingInset: CGFloat = 26

    /// Kept for callers observing look changes.
    var onLookChange: (() -> Void)?

    private let scroll = UIScrollView()
    private var tiles: [String: TrayTileView] = [:]
    private var order: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.clipsToBounds = true
        scroll.backgroundColor = .clear
        scroll.accessibilityIdentifier = "composer.tray"
        addSubview(scroll)
        clipsToBounds = true
        registerForTraitChanges([ThemeGenerationTrait.self]) { (tray: AttachmentTrayView, _) in
            tray.setNeedsLayout()
            tray.onLookChange?()
        }
    }

    /// The scroll container's frame in the tray (tests).
    var panelFrame: CGRect { scroll.frame }
    /// Whether the tray renders its own separate glass card (false: it lives inside the composer bubble).
    var isGlass: Bool { false }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var isEmpty: Bool { order.isEmpty }

    /// Shows `attachments` in tray order (insertions and removals glide with the system spring).
    func update(_ attachments: [DraftAttachment], staging: AttachmentStaging?, animated: Bool, previews: [String: UIImage] = [:],
                directPhotosReady: Bool = false) {
        let ids = attachments.map(\.id)
        let removed = order.filter { !ids.contains($0) }
        for id in removed {
            guard let tile = tiles.removeValue(forKey: id) else { continue }
            tile.cancelThumbnail()
            if animated && !HQMotion.reduced {
                UIView.animate(withDuration: HQMotion.pane, animations: { tile.alpha = 0; tile.transform = CGAffineTransform(scaleX: 0.6, y: 0.6) },
                               completion: { _ in tile.removeFromSuperview() })
            } else {
                tile.removeFromSuperview()
            }
        }
        var inserted: [TrayTileView] = []
        for a in attachments {
            if let tile = tiles[a.id] {
                tile.update(a, staging: staging, preview: previews[a.id], directPhotosReady: directPhotosReady)
            } else {
                let tile = TrayTileView()
                tile.delegate = delegate
                tile.tileCornerRadius = tileCornerRadius
                tile.update(a, staging: staging, preview: previews[a.id], directPhotosReady: directPhotosReady)
                tiles[a.id] = tile
                scroll.addSubview(tile)
                inserted.append(tile)
            }
        }
        order = ids
        for (i, id) in order.enumerated() { tiles[id]?.index = i }
        if animated && !HQMotion.reduced {
            layoutTiles(placing: inserted)
            for t in inserted { t.alpha = 0; t.transform = CGAffineTransform(scaleX: 0.6, y: 0.6) }
            UIView.animate(withDuration: HQMotion.move, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                for t in inserted { t.alpha = 1; t.transform = .identity }
                self.layoutTiles(placing: [])
            }
        } else {
            layoutTiles(placing: [])
        }
        if animated, let last = inserted.last {
            scroll.scrollRectToVisible(last.frame.insetBy(dx: -dp(16), dy: 0), animated: !HQMotion.reduced)
        }
    }

    func tile(for id: String) -> UIView? { tiles[id] }

    /// The tiles on screen, in window coordinates (nil when none): where a send with attachments lifts from.
    func liftBox() -> CGRect? {
        guard window != nil, !order.isEmpty, bounds.height > 0 else { return nil }
        let visible = scroll.convert(scroll.bounds, to: nil)
        var box = CGRect.null
        for id in order {
            guard let tile = tiles[id] else { continue }
            let frame = scroll.convert(tile.frame, to: nil).intersection(visible)
            if !frame.isNull, frame.width > 0, frame.height > 0 { box = box.union(frame) }
        }
        return box.isNull ? nil : box
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        layoutTiles(placing: [])
    }

    private func layoutTiles(placing: [TrayTileView]) {
        let margin = inlineSideInset
        var x = margin
        let y = max(0, ((bounds.height - Self.tileHeight) / 2).rounded())
        for id in order {
            guard let tile = tiles[id] else { continue }
            let w = tile.preferredWidth
            let frame = CGRect(x: x, y: y, width: w, height: Self.tileHeight)
            if tile.transform == .identity || placing.contains(where: { $0 === tile }) {
                let t = tile.transform
                tile.transform = .identity
                tile.frame = frame
                tile.transform = t
            }
            x += w + 8
        }
        scroll.contentSize = CGSize(width: max(bounds.width, x - 8 + margin), height: bounds.height)
        if scroll.contentSize.width <= scroll.bounds.width + 0.5, scroll.contentOffset.x != 0 { scroll.contentOffset.x = 0 }
    }
}

/// One tray tile.
final class TrayTileView: UIView {
    weak var delegate: AttachmentTrayDelegate?
    var index = 0 { didSet { identify() } }
    var tileCornerRadius: CGFloat = 14 { didSet { card.layer.cornerRadius = tileCornerRadius } }

    private(set) var attachment: DraftAttachment?
    private var directPhoto = false
    private let card = UIView()
    private let thumb = UIImageView()
    private let iconBox = UIView()
    private let icon = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private let scrim = UIView()
    private let ring = ProgressRingView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let failedBadge = UIImageView()
    private let waitingBadge = UIImageView()
    private let removeButton = UIButton(type: .custom).hqPad()
    #if !targetEnvironment(macCatalyst)
    private let removeTip = UIToolTipInteraction()
    #endif
    /// The ✕ sits on the page colour: an opaque disc behind the symbol, never the photo showing through it.
    private let removeDisc = UIView()
    private let tapControl = UIButton(type: .custom).hqPad()
    private var progressToken: TransferProgressCenter.Token?
    private var thumbTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        card.clipsToBounds = true
        card.backgroundColor = ChatPalette.page
        card.layer.borderWidth = HQShape.line(0.5)
        card.layer.cornerCurve = .continuous
        addSubview(card)
        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.backgroundColor = ChatPalette.fill3
        card.addSubview(thumb)
        iconBox.backgroundColor = ChatPalette.fill3
        iconBox.layer.cornerRadius = HQShape.radius(10, .tile)
        iconBox.layer.cornerCurve = .continuous
        card.addSubview(iconBox)
        icon.contentMode = .center
        icon.tintColor = ChatPalette.label2
        iconBox.addSubview(icon)
        name.font = HQFont.scaled(15, weight: .semibold, like: .subheadline, cap: 22)
        name.adjustsFontForContentSizeCategory = true   // [a11y] follows a live text-size change
        name.textColor = ChatPalette.label
        name.lineBreakMode = .byTruncatingMiddle
        card.addSubview(name)
        // Capped as the name is, so the two lines stay inside the 64 pt tile at every text size.
        detail.font = HQFont.scaled(12, like: .caption1, cap: 18)
        detail.adjustsFontForContentSizeCategory = true   // [a11y] follows a live text-size change, as the name does
        detail.textColor = ChatPalette.label2
        card.addSubview(detail)
        scrim.backgroundColor = HQPalette.attachmentScrim
        scrim.isUserInteractionEnabled = false
        card.addSubview(scrim)
        card.addSubview(ring)
        spinner.hidesWhenStopped = true
        card.addSubview(spinner)
        failedBadge.image = UIImage(systemName: "exclamationmark.circle.fill",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(24), weight: .semibold))
        failedBadge.tintColor = ChatPalette.alertRed
        failedBadge.contentMode = .center
        failedBadge.backgroundColor = .clear
        card.addSubview(failedBadge)
        waitingBadge.image = UIImage(systemName: "clock.fill")
        waitingBadge.tintColor = ChatPalette.label2
        waitingBadge.backgroundColor = ChatPalette.page
        waitingBadge.layer.cornerRadius = dp(8)
        waitingBadge.clipsToBounds = true
        waitingBadge.contentMode = .scaleAspectFit
        card.addSubview(waitingBadge)
        tapControl.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        PointerEffects.outline(tapControl) { [weak self] in
            guard let self else { return nil }
            let box = self.tapControl.bounds
            guard box.width > 0, box.height > 0 else { return nil }
            return PointerEffects.Outline(rect: box, radius: self.card.layer.cornerRadius, strong: false, overlay: true)
        }
        addSubview(tapControl)
        let x = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(10), weight: .bold))
        removeButton.setImage(x, for: .normal)
        removeButton.tintColor = .white
        removeButton.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
        removeDisc.backgroundColor = HQPalette.attachmentBadge
        removeDisc.layer.borderWidth = HQShape.line(0.5)
        removeDisc.layer.borderColor = UIColor.white.withAlphaComponent(HQAlpha.borderStrong).cgColor
        removeDisc.isUserInteractionEnabled = false
        removeButton.insertSubview(removeDisc, at: 0)
        PointerEffects.outline(removeButton) { [weak self] in
            guard let self else { return nil }
            let frame = self.removeDisc.frame
            guard frame.width > 0, frame.height > 0 else { return nil }
            return PointerEffects.Outline(rect: frame, radius: frame.height / 2, overlay: true)
        }
        addSubview(removeButton)
        #if !targetEnvironment(macCatalyst)
        removeButton.addInteraction(removeTip)
        #endif
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: TrayTileView, _) in view.recolor() }
        // The two lines are placed from their fonts' heights: a live text-size change places them again.
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TrayTileView, _) in view.setNeedsLayout() }
        recolor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit { thumbTask?.cancel() }

    private func recolor() {
        card.layer.borderColor = ChatPalette.separator.resolvedColor(with: traitCollection).cgColor
    }

    var preferredWidth: CGFloat {
        guard let a = attachment, a.kind != .image else { return AttachmentTrayView.tileHeight }
        let nameW = ceil((a.name as NSString).size(withAttributes: [.font: name.font!]).width)
        var sizingDetail = detailText
        if a.kind == .file, case .uploading = a.upload { sizingDetail = "Uploading 100%" }
        let detailW = ceil((sizingDetail as NSString).size(withAttributes: [.font: detail.font!]).width)
        return min(240, max(160, 12 + 40 + 10 + max(nameW + Self.nameTrailing - dp(12), detailW) + 12))
    }

    /// Room after the name for the tucked-in ✕ badge at the tile's top-trailing corner (20 pt, 4 pt in).
    private static var nameTrailing: CGFloat { dp(20) + dp(4) + dp(6) }

    private var detailText: String {
        guard let a = attachment else { return "" }
        if a.kind == .link { return "Link" }
        if case .uploading = a.upload, let fraction = TransferProgressCenter.shared.fraction(a.id) {
            return "Uploading \(Int((fraction * 100).rounded()))%"
        }
        return MediaKinds.detail(name: a.name, bytes: a.byteSize > 0 ? a.byteSize : nil)
    }

    func update(_ a: DraftAttachment, staging: AttachmentStaging?, preview: UIImage? = nil, directPhotosReady: Bool = false) {
        directPhoto = directPhotosReady && a.kind == .image
        let firstTime = attachment?.id != a.id
        let finishedPreparing = attachment?.isPreparing == true && !a.isPreparing
        if firstTime { cancelThumbnail(); thumb.image = nil }
        if let preview { thumb.image = preview }
        attachment = a
        let isPhoto = a.kind == .image
        card.layer.cornerRadius = tileCornerRadius
        thumb.isHidden = !isPhoto
        iconBox.isHidden = isPhoto
        name.isHidden = isPhoto
        detail.isHidden = isPhoto
        if !isPhoto {
            icon.image = UIImage(systemName: a.kind == .link ? "link" : MediaKinds.glyph(MediaKinds.kind(ofName: a.name)),
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(18), weight: .medium))
            name.text = a.kind == .link ? LinkText.display(a.name) : a.name
            detail.text = detailText
        }
        if isPhoto, finishedPreparing || thumb.image == nil { loadThumb(a, staging: staging) }
        if firstTime {
            progressToken = TransferProgressCenter.shared.observe(a.id) { [weak self] fraction in
                guard let self, case .uploading? = self.attachment?.upload else { return }
                self.ring.progress = fraction ?? 0
                if self.attachment?.kind == .file { self.detail.text = self.detailText }
                self.applyAccessibility()
            }
        }
        applyState()
        identify()
        setNeedsLayout()
    }

    func cancelThumbnail() {
        thumbTask?.cancel()
        thumbTask = nil
    }

    private func loadThumb(_ a: DraftAttachment, staging: AttachmentStaging?) {
        if let hit = MediaMemoryCache.shared.image("l|" + a.id, bucket: 256) { thumb.image = hit; return }
        guard !a.isPreparing, thumbTask == nil, let staging, let lease = staging.lease(a.id) else { return }
        let scale = window?.windowScene?.screen.scale ?? 3
        thumbTask = Task { [weak self] in
            defer {
                lease.end()
                if !Task.isCancelled { self?.thumbTask = nil }
            }
            guard !Task.isCancelled else { return }
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                AttachmentImporter.thumbnail(a, staging: staging, scale: scale).map { UIImage(cgImage: $0) }
            }.value
            guard let self, let image, !Task.isCancelled, lease.canPublish, self.attachment?.id == a.id else { return }
            MediaMemoryCache.shared.set(image, key: "l|" + a.id, bucket: 256)
            self.thumb.image = image
        }
    }

    private func applyState() {
        guard let a = attachment else { return }
        var showRing = false, showScrim = false, showSpinner = false, waiting = false, failed = false
        var thumbAlpha: CGFloat = 1
        switch a.upload {
        case .preparing(let fraction):
            if let fraction { showRing = true; ring.progress = fraction }
            else { showSpinner = thumb.image == nil }
            thumb.backgroundColor = ChatPalette.fill3
        case .waiting:
            waiting = !directPhoto
            if waiting { thumbAlpha = 0.6 }
        case .uploading:
            showRing = true
            showScrim = a.kind == .image
            ring.progress = TransferProgressCenter.shared.fraction(a.id) ?? 0
        case .uploaded:
            break
        case .failed:
            failed = true
        }
        thumb.alpha = thumbAlpha
        iconBox.alpha = thumbAlpha
        scrim.isHidden = !showScrim
        ring.isHidden = !showRing
        // On a file card the ring sits on the icon (no scrim over words); white reads on the photo's scrim only.
        if a.kind != .image && showRing {
            ring.isHidden = true
            showSpinner = true
        }
        if showSpinner { spinner.startAnimating() } else { spinner.stopAnimating() }
        failedBadge.isHidden = !failed
        waitingBadge.isHidden = !waiting
        applyAccessibility()
        tapControl.menu = failed ? failureMenu(a) : nil
        tapControl.showsMenuAsPrimaryAction = failed
    }

    private func failureMenu(_ a: DraftAttachment) -> UIMenu {
        let id = a.id
        let remove = UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.delegate?.trayRemove(id)
        }
        // A final refusal (too big, refused) would only fail again: the menu offers Remove alone.
        guard a.offersRetry else { return UIMenu(title: a.failure?.reason ?? "Couldn’t upload", children: [remove]) }
        return UIMenu(title: a.failure?.reason ?? "Couldn’t upload", children: [
            UIAction(title: "Try Again", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.delegate?.trayRetry(id) },
            remove,
        ])
    }

    private func applyAccessibility() {
        guard let a = attachment else { return }
        tapControl.accessibilityLabel = (a.kind == .image ? "Photo, " : (a.kind == .link ? "Link, " : "File, ")) + a.name
        switch a.upload {
        case .preparing: tapControl.accessibilityValue = "Preparing"
        case .waiting: tapControl.accessibilityValue = directPhoto ? nil : "Waiting for connection"
        case .uploading: tapControl.accessibilityValue = "Uploading, \(Int((TransferProgressCenter.shared.fraction(a.id) ?? 0) * 100)) percent"
        case .uploaded: tapControl.accessibilityValue = nil
        case .failed: tapControl.accessibilityValue = "Couldn’t upload"
        }
        let removeTitle = "Remove \(a.kind == .link ? LinkText.display(a.name) : a.name)"
        removeButton.accessibilityLabel = removeTitle
        #if targetEnvironment(macCatalyst)
        removeButton.toolTip = a.kind == .link ? removeTitle : nil
        #else
        removeTip.defaultToolTip = a.kind == .link ? removeTitle : nil
        #endif
    }

    private func identify() {
        tapControl.accessibilityIdentifier = "composer.tray.tile.\(index)"
        removeButton.accessibilityIdentifier = "composer.tray.remove.\(index)"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = bounds
        thumb.frame = card.bounds
        scrim.frame = card.bounds
        iconBox.frame = CGRect(x: dp(12), y: (bounds.height - dp(40)) / 2, width: dp(40), height: dp(40))
        icon.frame = iconBox.bounds
        let textX: CGFloat = 12 + 40 + 10
        let nameH = ceil(name.font.lineHeight), detailH = ceil(detail.font.lineHeight)
        let top = (bounds.height - nameH - dp(2) - detailH) / 2
        name.frame = CGRect(x: textX, y: top, width: max(0, bounds.width - textX - Self.nameTrailing), height: nameH)
        detail.frame = CGRect(x: textX, y: top + nameH + dp(2), width: max(0, bounds.width - textX - 12), height: detailH)
        let ringCenter = attachment?.kind != .image ? CGPoint(x: iconBox.frame.midX, y: iconBox.frame.midY) : CGPoint(x: bounds.midX, y: bounds.midY)
        ring.frame = CGRect(x: ringCenter.x - 12, y: ringCenter.y - 12, width: dp(24), height: dp(24))
        spinner.center = ringCenter
        failedBadge.frame = attachment?.kind != .image ? iconBox.frame : card.bounds
        waitingBadge.frame = attachment?.kind == .image
            ? CGRect(x: dp(4), y: bounds.height - dp(20), width: dp(16), height: dp(16))
            : CGRect(x: iconBox.frame.maxX - dp(12), y: iconBox.frame.maxY - dp(12), width: dp(16), height: dp(16))
        tapControl.frame = bounds
        // Tucked inside the top-trailing corner of the tile so tiles sit flush inside the composer bubble without
        // clipping or wasting vertical space above them; keeps a generous 36 pt hit target centered on the 20 pt badge.
        let badge = dp(20)
        let hit = dp(36)
        let inset = dp(4)
        let cx = bounds.width - inset - badge / 2
        let cy = inset + badge / 2
        removeButton.frame = CGRect(x: (cx - hit / 2).rounded(), y: (cy - hit / 2).rounded(), width: hit, height: hit)
        removeDisc.frame = CGRect(x: ((hit - badge) / 2).rounded(), y: ((hit - badge) / 2).rounded(), width: badge, height: badge)
        removeDisc.layer.cornerRadius = badge / 2
        removeButton.sendSubviewToBack(removeDisc)
        PointerEffects.outlineDidLayout(tapControl)
        PointerEffects.outlineDidLayout(removeButton)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point) || removeButton.frame.contains(point)
    }

    @objc private func tapped() {
        guard let a = attachment, a.failure == nil, !a.isPreparing else { return }
        delegate?.trayOpen(a.id, from: thumb.isHidden ? self : thumb)
    }

    @objc private func removeTapped() {
        guard let a = attachment else { return }
        Haptics.play(.selection)
        delegate?.trayRemove(a.id)
    }
}
