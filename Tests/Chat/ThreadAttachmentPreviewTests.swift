import Testing
import UIKit
@testable import HermesHQNative

@MainActor struct ThreadAttachmentPreviewTests {
    private func thread(_ attachments: [MessageAttachment]) -> ChatThread {
        let first = ChatMessage(id: "opening", role: .user, parts: [.text("Garden notes")], timestamp: nil, rowId: nil)
        let later = ChatMessage(id: "later", role: .user, parts: [.text("Another question")], timestamp: nil, rowId: nil)
        var media = ChatMediaSnapshot()
        media.attachments[first.id] = attachments
        media.attachments[later.id] = [.init(kind: .file, source: .gateway(path: "/demo/later.txt"), name: "later.txt")]
        return ChatThread(id: "demo-thread", startedAt: .distantPast, messages: [first, later], running: false, scope: "demo", media: media)
    }

    private func photo(_ n: Int) -> MessageAttachment {
        .init(kind: .image, source: .local(draftId: "demo-\(n)"), name: "garden-\(n).png")
    }

    @Test func openingAttachmentsAreRetainedNotTheLatestMessages() {
        let file = MessageAttachment(kind: .file, source: .gateway(path: "/demo/notes.pdf"), name: "notes.pdf")
        let preview = ThreadAttachmentPreview(thread([photo(1), file]))
        #expect(preview.attachments == [photo(1), file])
        #expect(preview.files == [file])
        #expect(preview.accessibilityText == "1 photo, File, notes.pdf")
    }

    @Test func fourPhotosShowThreeAndOneMore() {
        let preview = ThreadAttachmentPreview(thread((1...4).map(photo)))
        #expect(preview.visiblePhotos == (1...3).map(photo))
        #expect(preview.overflow == 1)
        #expect(preview.accessibilityText == "4 photos")
        let layout = ThreadPreviewLayout(preview, context: nil, width: 320, style: .make(category: .large))
        #expect(layout.photos.count == 3)
        #expect(layout.overflow == 1)
        #expect(layout.height <= 64)
    }

    @Test func emptyAndSinglePhotoHaveNoOverflow() {
        #expect(ThreadAttachmentPreview(thread([])).accessibilityText == nil)
        #expect(ThreadAttachmentPreview(thread([photo(1)])).overflow == 0)
        #expect(ThreadAttachmentPreview(thread([photo(1)])).accessibilityText == "1 photo")
    }

    @Test func openAndFoldedRowsKeepPreviewAndVoiceOverCounts() throws {
        let value = thread((1...4).map(photo))
        let anchor = ChatMessage(id: "anchor", role: .user, parts: [.text("Plan the garden")], timestamp: nil, rowId: nil)
        for open in [true, false] {
            var input = ChatRowBuilder.Input(messages: [anchor], isRunning: false, botName: "Ivy", expanded: [])
            input.threads[anchor.id] = [.init(thread: value, open: open)]
            let row = try #require(ChatRowBuilder.build(input).first { ThreadRows.isThread($0) })
            guard case .thread(let payload) = row.kind else { Issue.record("Missing media preview"); return }
            #expect(payload.preview?.overflow == 1)
            if !open { #expect(payload.inner.isEmpty) }
            let layout = TextLayout.layout(row, width: 402, style: .make(category: .large))
            let cell = ChatThreadCell(style: .default, reuseIdentifier: nil)
            cell.configure(row, layout: layout)
            #expect(cell.accessibilityLabel?.contains("4 photos") == true)
        }
    }

    @Test func memoUsesTheExistingAudioBubbleEvenAfterAFollowUp() throws {
        var value = thread([])
        value.messages[0].parts = [.text("MEDIA:\"/demo/voice-memo.wav\"\nVoice memo transcript: Garden notes.")]
        #expect(ThreadAttachmentPreview(value).hasMemo)
        #expect(ThreadAttachmentPreview(value).accessibilityText == "Voice Memo")
        let anchor = ChatMessage(id: "anchor", role: .user, parts: [.text("Plan")], timestamp: nil, rowId: nil)
        var input = ChatRowBuilder.Input(messages: [anchor], isRunning: false, botName: "Ivy", expanded: [])
        input.threads[anchor.id] = [.init(thread: value, open: false)]
        let row = try #require(ChatRowBuilder.build(input).first { ThreadRows.isThread($0) })
        guard case .thread(let payload) = row.kind else { Issue.record("Missing memo preview"); return }
        #expect(payload.inner.contains { if case .bubble(let b) = $0.kind { return b.memo != nil }; return false })
    }

    @Test func attachmentStripFollowsTheOpeningSpeakerAndCaptionSpacing() throws {
        let style = ChatStyle.make(category: .large)
        for mine in [true, false] {
            var value = thread((1...4).map(photo))
            value.messages = [value.messages[0]]
            value.messages[0].role = mine ? .user : .assistant
            let preview = ThreadAttachmentPreview(value)
            #expect(preview.mine == mine)
            #expect(preview.visiblePhotos.count == 3)
            let anchor = ChatMessage(id: "anchor", role: .user, parts: [.text("Plan")], timestamp: nil, rowId: nil)
            var input = ChatRowBuilder.Input(messages: [anchor], isRunning: false, botName: "Ivy", expanded: [])
            input.threads[anchor.id] = [.init(thread: value, open: true)]
            let row = try #require(ChatRowBuilder.build(input).first { ThreadRows.isThread($0) })
            let layout = TextLayout.layout(row, width: 402, style: style)
            guard case .thread(let frames) = layout.content else { Issue.record("Missing thread layout"); return }
            let strip = try #require(frames.preview)
            let opener = try #require(frames.inner.first)
            guard case .bubble(let bubble) = opener.layout.content else { Issue.record("Missing opener bubble"); return }
            let first = try #require(strip.photos.first).1.offsetBy(dx: frames.previewFrame.minX, dy: frames.previewFrame.minY)
            let last = try #require(strip.photos.last).1.offsetBy(dx: frames.previewFrame.minX, dy: frames.previewFrame.minY)
            let text = bubble.frame.offsetBy(dx: opener.frame.minX, dy: opener.frame.minY)
            if mine { #expect(last.maxX == text.maxX) }
            else { #expect(first.minX == text.minX) }
            #expect(text.minY - first.maxY == AttachmentBubbleLayout.captionGap)
            #expect(strip.overflow == 1)
        }
    }

    @Test func historyRetainsOpeningMedia() {
        let result = ThreadFetch.read(rows: [
            .object(["role": .string("user"), "content": .string("@file:/demo/notes.pdf\n\nGarden notes\n@image:/demo/garden.png"), "id": .number(1)])
        ])
        var value = thread([])
        value.messages = result.messages
        value.media = result.media
        let preview = ThreadAttachmentPreview(value)
        #expect(preview.photos.count == 1)
        #expect(preview.files.map(\.name) == ["notes.pdf"])
    }
}
