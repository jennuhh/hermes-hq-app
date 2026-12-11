import UIKit

/// Uses the bubble's tiles and file rows, including their existing local/uploaded media loader.
nonisolated struct ThreadPreviewLayout: @unchecked Sendable {
    var photos: [(MediaItem, CGRect)] = []
    var files: [FileRowLayout] = []
    var overflow = 0
    var height: CGFloat = 0

    init(_ preview: ThreadAttachmentPreview, context: MediaContext?, width: CGFloat, style: ChatStyle) {
        overflow = preview.overflow
        let side = MacIdiom.pt(48)
        let stripWidth = CGFloat(preview.visiblePhotos.count) * side + CGFloat(max(0, preview.visiblePhotos.count - 1)) * 6
        let stripX = preview.mine ? max(0, width - stripWidth) : 0
        for (i, photo) in preview.visiblePhotos.enumerated() {
            photos.append((MediaItem(attachment: photo, index: -1, context: context, label: "Photo, \(photo.name)"),
                           CGRect(x: stripX + CGFloat(i) * (side + 6), y: 4, width: side, height: side)))
        }
        if !photos.isEmpty { height = side + 4 }
        for file in preview.files {
            let item = FileItem(attachment: file, index: -1, context: context, detail: MediaKinds.detail(name: file.name, bytes: file.byteSize))
            let fileWidth = min(width, MediaLayout.naturalRowWidth(item, style: style))
            var row = MediaLayout.row(item, at: CGPoint(x: preview.mine ? width - fileWidth : 0, y: 0),
                                      width: fileWidth, mine: false, style: style)
            row.frame.origin.y = height
            files.append(row)
            height += row.frame.height
        }
    }
}

final class ThreadPreviewView: UIView {
    private var photos: [MediaTileView] = []
    private var files: [FileRowView] = []

    func configure(_ layout: ThreadPreviewLayout, style: ChatStyle) {
        while photos.count < layout.photos.count {
            let tile = MediaTileView()
            tile.isUserInteractionEnabled = false
            addSubview(tile)
            photos.append(tile)
        }
        for (i, tile) in photos.enumerated() {
            tile.isHidden = i >= layout.photos.count
            if !tile.isHidden {
                let (item, frame) = layout.photos[i]
                tile.configure(item, frame: frame, more: i == layout.photos.count - 1 ? layout.overflow : 0, card: 8)
            } else { tile.prepareForReuse() }
        }
        while files.count < layout.files.count {
            let row = FileRowView()
            row.isUserInteractionEnabled = false
            addSubview(row)
            files.append(row)
        }
        for (i, row) in files.enumerated() {
            row.isHidden = i >= layout.files.count
            if !row.isHidden { row.configure(layout.files[i], style: style, frame: layout.files[i].frame) }
            else { row.prepareForReuse() }
        }
    }
}