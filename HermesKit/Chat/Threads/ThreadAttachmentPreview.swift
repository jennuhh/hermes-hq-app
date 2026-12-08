import Foundation

/// Compact opening-message media, shared by every thread-start path and hydrated history.
nonisolated struct ThreadAttachmentPreview: Hashable, Sendable {
    var attachments: [MessageAttachment]
    var hasMemo: Bool
    var mine: Bool
    var photos: [MessageAttachment] { attachments.filter(\.isImage) }
    var visiblePhotos: [MessageAttachment] { Array(photos.prefix(3)) }
    var overflow: Int { max(0, photos.count - 3) }
    var files: [MessageAttachment] { attachments.filter { !$0.isImage } }
    var accessibilityText: String? {
        var words: [String] = []
        if !photos.isEmpty { words.append("\(photos.count) \(photos.count == 1 ? "photo" : "photos")") }
        if hasMemo { words.append("Voice Memo") }
        words += files.map { "File, \($0.name)" }
        return words.isEmpty ? nil : words.joined(separator: ", ")
    }

    init(_ thread: ChatThread) {
        let first = thread.spoken.first
        mine = first?.role == .user
        hasMemo = first.map { VoiceMemo.parse(ChatTranscript.messageText($0)) != nil } ?? false
        attachments = first
            .flatMap { thread.media.attachments[$0.id] } ?? []
    }
}