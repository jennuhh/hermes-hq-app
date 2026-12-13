import UIKit

// One file in a bubble or a reply (docs/spec/1x-attachments.md §7.3, §10): a 40 pt circle with the kind's glyph
// (white 22 % in your bubble, tint 15 % in a bot's), the name (up to 2 lines, middle-truncated) and a detail line
// ("PDF · 2.4 MB", "Downloading… 40 %", "Cancelled", "Uploading… 40 %"), 12 pt above and below (owner: wrapping rows
// get real padding). A tap opens it (download, then Quick Look); a second tap while it downloads cancels.

@MainActor protocol FileRowHost: AnyObject {
    func fileRowTapped(_ row: FileRowView)
    func fileRowMenu(_ row: FileRowView) -> UIMenu?
}

final class FileRowView: UIControl {
    weak var host: FileRowHost?
    private(set) var item: FileItem?
    private(set) var layout: FileRowLayout?

    private let circle = UIView()
    private let glyph = UIImageView()
    private let paperSheet = PaperAttachmentThumb()
    private let name = UILabel()
    private let detail = UILabel()
    private var progressToken: TransferProgressCenter.Token?
    private var downloadToken: TransferProgressCenter.Token?
    private var itemObservation: AttachmentCenter.Observation?
    private var resetWork: DispatchWorkItem?
    /// "Downloading… 40 %" (set by the preview presenter) or "Cancelled".
    private var override: String?
    private var sendStage: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        circle.isUserInteractionEnabled = false
        circle.layer.cornerCurve = .continuous
        addSubview(circle)
        glyph.contentMode = .center
        glyph.isUserInteractionEnabled = false
        addSubview(glyph)
        paperSheet.isHidden = true
        addSubview(paperSheet)
        name.numberOfLines = 2
        name.lineBreakMode = .byTruncatingMiddle
        name.isUserInteractionEnabled = false
        addSubview(name)
        detail.numberOfLines = 1
        detail.lineBreakMode = .byTruncatingTail
        detail.isUserInteractionEnabled = false
        addSubview(detail)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        #if targetEnvironment(macCatalyst)
        // [refine 2026-12-08] Removed the row-wide fill under the pointer ([mac] Feel list B). The detail line lifts
        // to the name's ink instead (`recolor`) and a press dims the row; the scout gives it no fill of its own.
        MacHover.drawsOwnHover(self)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        #endif
        isContextMenuInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: FileRowView, _) in view.recolor() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: isHighlighted ? 0 : 0.15) { /* motion-ok: opacity only */
                // [refine 2026-12-08] The Mac dims too now: its press was the hover fill going deeper, and that fill is gone.
                self.alpha = self.isHighlighted ? 0.55 : 1
            }
        }
    }

    /// [refine 2026-12-08] The Mac's pointer over the row. Always false on the iPhone and iPad.
    private var hovering = false

    #if targetEnvironment(macCatalyst)
    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        let over = recognizer.state == .began || recognizer.state == .changed
        guard over != hovering else { return }
        hovering = over
        recolor()
    }
    #endif

    func configure(_ row: FileRowLayout, style: ChatStyle, frame: CGRect) {
        self.frame = frame
        let changed = item?.attachment != row.item.attachment
        item = row.item
        layout = row
        if changed { override = nil; resetWork?.cancel() }
        circle.frame = row.circle
        circle.layer.cornerRadius = row.circle.height / 2
        glyph.frame = row.circle
        let linkRow = row.item.attachment.kind == .link
        let folderRow = row.item.attachment.kind == .folder
        let kind: MediaKinds.Kind = folderRow ? .folder : MediaKinds.kind(ofName: row.item.attachment.name)
        let usesPaper = !linkRow && !folderRow && !Theme.isDesktop
        circle.isHidden = usesPaper
        glyph.isHidden = usesPaper
        paperSheet.isHidden = !usesPaper
        if usesPaper {
            let sheetH = min(row.circle.height - 2, dp(36))
            let sheetW = (sheetH * 0.80).rounded()
            paperSheet.frame = CGRect(
                x: row.circle.midX - sheetW / 2,
                y: row.circle.midY - sheetH / 2,
                width: sheetW,
                height: sheetH
            ).integral
            paperSheet.configure(fileName: row.item.attachment.name, kind: kind)
        } else {
            glyph.image = UIImage(systemName: linkRow ? "link" : MediaKinds.glyph(kind), withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(17), weight: .medium))
        }
        name.font = MediaLayout.nameFont(style)
        name.text = row.item.attachment.name
        name.numberOfLines = row.nameLines
        name.frame = row.name
        detail.font = MediaLayout.detailFont(style)
        detail.frame = row.detail
        isEnabled = row.item.attachment.kind != .folder
        recolor()
        observeUpload(row.item)
        observeDownload(row.item, changed: changed)
        refreshDetail()
        accessibilityIdentifier = nil
    }

    func prepareForReuse() {
        progressToken = nil
        downloadToken = nil
        itemObservation = nil
        resetWork?.cancel()
        override = nil
        item = nil
    }

    private func recolor() {
        guard let layout else { return }
        if layout.mine {
            // [paper-ink] Your words' own ink: white on a tint bubble, dark on a light one (Paper's paper box).
            circle.backgroundColor = ChatPalette.meText.resolvedColor(with: traitCollection).withAlphaComponent(0.24)
            glyph.tintColor = ChatPalette.meText
            name.textColor = ChatPalette.meText
            detail.textColor = hovering ? ChatPalette.meText : ChatPalette.meTime
        } else {
            circle.backgroundColor = ChatPalette.tint.withAlphaComponent(0.18)
            glyph.tintColor = ChatPalette.tintText
            name.textColor = ChatPalette.label
            detail.textColor = hovering ? ChatPalette.label : ChatPalette.label2
        }
    }

    private var baseDetail: String { item?.detail ?? "" }

    private func refreshDetail() {
        let text = sendStage ?? override ?? baseDetail
        detail.text = text
        guard let item else { return }
        let link = item.attachment.kind == .link
        let kind = link ? "Link" : (item.attachment.kind == .folder ? "Folder" : "File")
        accessibilityLabel = link ? "Link, \(item.attachment.gatewayPath ?? item.attachment.name)" : "\(kind), \(item.attachment.name), \(text)"
        accessibilityHint = link ? "Opens the page" : (item.attachment.kind == .folder ? nil : "Opens the file")
    }

    // MARK: Download / upload words

    /// "Downloading… 40 %" while a preview downloads (nil fraction ends it).
    func showDownload(_ fraction: Double?) {
        resetWork?.cancel()
        override = fraction.map { "Downloading… \(Int($0 * 100)) %" }
        refreshDetail()
    }

    /// "Cancelled" for 1.5 s, then the normal detail.
    func showCancelled() {
        override = "Cancelled"
        refreshDetail()
        let work = DispatchWorkItem { [weak self] in
            self?.override = nil
            self?.refreshDetail()
        }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    var isDownloading: Bool { override?.hasPrefix("Downloading") == true }

    private func observeUpload(_ item: FileItem) {
        sendStage = nil
        guard case .local(let draftId) = item.attachment.source, let context = item.context,
              let center = AttachmentCenter.existing(context.accountId) else {
            progressToken = nil
            itemObservation = nil
            return
        }
        let update: () -> Void = { [weak self, weak center] in
            guard let self, let center else { return }
            self.sendStage = center.sendStage[draftId]
            switch center.items[draftId]?.upload {
            case .uploading?:
                let f = TransferProgressCenter.shared.fraction(draftId) ?? 0
                self.override = "Uploading… \(Int(f * 100)) %"
            case .waiting?:
                // Not started yet: offline, or behind another upload (spec §6.3 one at a time); no "0 %" that never moves.
                self.override = "Waiting to upload"
            default:
                if self.override.map({ $0.hasPrefix("Uploading") || $0 == "Waiting to upload" }) == true { self.override = nil }
            }
            self.refreshDetail()
        }
        itemObservation = center.observeItems { id in if id == draftId { update() } }
        progressToken = TransferProgressCenter.shared.observe(draftId) { _ in update() }
        update()
    }

    /// A preview download of this file (keyed by its gateway path) shows here whichever row draws the file now, so a
    /// row reused for another file never shows this one's progress, and scrolling back finds it again.
    private func observeDownload(_ item: FileItem, changed: Bool) {
        guard let path = item.attachment.gatewayPath else { downloadToken = nil; return }
        guard changed || downloadToken == nil else { return }
        downloadToken = TransferProgressCenter.shared.observe(FilePreviewPresenter.progressKey(path)) { [weak self] fraction in
            guard let self, self.item?.attachment.gatewayPath == path else { return }
            if let fraction {
                self.showDownload(fraction)
            } else if self.isDownloading {
                self.showDownload(nil)
            }
        }
    }

    /// [mac] The Mac's accessibility press does not send a plain control's touch-up: "Opens the file" opened nothing.
    override func accessibilityActivate() -> Bool { tapped(); return true }

    @objc private func tapped() { host?.fileRowTapped(self) }

    // MARK: Menu

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = host?.fileRowMenu(self) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
}

/// Sand miniature paper-sheet thumbnail for file/document attachments (`--sand-fill-attachment-paper`):
/// crisp white page with subtle hairline border, contact shadow, faint ink lines, and a compact file-type tag.
private final class PaperAttachmentThumb: UIView {
    private let lines: [UIView] = (0..<3).map { _ in UIView() }
    private let badge = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor.white
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor(red: 28 / 255, green: 28 / 255, blue: 28 / 255, alpha: 0.18).cgColor
        // [refine 2026-12-08] Mac: the paper thumbnail keeps its hairline as its one edge; the contact shadow under
        // it is not drawn there. The iPhone keeps both.
        if !DeviceWord.isMac {
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.18
            layer.shadowRadius = 2.5
            layer.shadowOffset = CGSize(width: 0, height: 1)
        }
        for line in lines {
            line.backgroundColor = UIColor(red: 28 / 255, green: 28 / 255, blue: 28 / 255, alpha: 0.24)
            line.layer.cornerRadius = 2
            line.isUserInteractionEnabled = false
            addSubview(line)
        }
        badge.font = HQFont.face(ofSize: 7, weight: .bold)
        badge.textAlignment = .left
        badge.lineBreakMode = .byClipping
        badge.isUserInteractionEnabled = false
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(fileName: String, kind: MediaKinds.Kind) {
        let ext = (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let tag: String
        if !ext.isEmpty && ext.count <= 4 {
            tag = ext
        } else {
            switch kind {
            case .pdf: tag = "PDF"
            case .text: tag = "TXT"
            case .table: tag = "CSV"
            case .audio: tag = "AUD"
            case .video: tag = "VID"
            case .archive: tag = "ZIP"
            case .image: tag = "IMG"
            default: tag = "DOC"
            }
        }
        badge.text = tag
        badge.textColor = switch kind {
        case .pdf: UIColor(red: 0.85, green: 0.17, blue: 0.22, alpha: 1)
        case .archive: UIColor(red: 0.78, green: 0.43, blue: 0.05, alpha: 1)
        case .audio, .video: UIColor(red: 0.49, green: 0.30, blue: 0.87, alpha: 1)
        default: UIColor(red: 0.07, green: 0.44, blue: 0.83, alpha: 1)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        let padX: CGFloat = 4
        let innerW = max(0, w - 2 * padX)
        let widths: [CGFloat] = [0.88, 0.68, 0.78]
        var y: CGFloat = 5
        for (i, line) in lines.enumerated() {
            line.frame = CGRect(x: padX, y: y, width: (innerW * widths[i]).rounded(), height: 2)
            y += 4.5
        }
        badge.frame = CGRect(x: padX, y: max(y, h - 12), width: innerW, height: 9)
    }
}
