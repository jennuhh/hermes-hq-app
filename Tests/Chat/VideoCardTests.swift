import AVFoundation
import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite("Inline video cards & native playback")
struct VideoCardTests {
    private let style = ChatStyleCache.shared.style(for: .large)

    private func videoCards(_ markdown: String) -> [MediaRef] {
        MarkdownRenderer.render(markdown, style: style, filePaths: true, pageCards: true).blocks.compactMap {
            if case .videoCard(let ref) = $0 { return ref } else { return nil }
        }
    }

    private func text(_ markdown: String) -> String {
        MarkdownRenderer.render(markdown, style: style, filePaths: true, pageCards: true).blocks.compactMap {
            if case .text(let s) = $0 { return s.string } else { return nil }
        }.joined(separator: "\n")
    }

    @Test func bareAndBacktickedVideoPathsBecomeVideoCards() {
        let cases: [(String, String)] = [
            ("/Users/me/workspace/out/demo.mp4", "/Users/me/workspace/out/demo.mp4"),
            ("`/Users/me/workspace/out/demo.mp4`", "/Users/me/workspace/out/demo.mp4"),
            ("`/Users/me/My Videos/cut 2.mov`", "/Users/me/My Videos/cut 2.mov"),
            ("~/Movies/clip.m4v", "~/Movies/clip.m4v"),
            ("C:\\Users\\ivy\\Videos\\take.mp4", "C:\\Users\\ivy\\Videos\\take.mp4"),
            ("MEDIA:/tmp/render.mp4", "/tmp/render.mp4"),
            ("[Watch demo](/tmp/demo.mp4)", "/tmp/demo.mp4"),
        ]
        for (line, expectedPath) in cases {
            let cards = videoCards(line)
            #expect(cards.count == 1, "\(line)")
            #expect(cards.first?.kind == .video, "\(line)")
            #expect(cards.first?.attachment.gatewayPath == expectedPath, "\(line)")
            #expect(!text(line).contains("/Users/me"), "no raw path left: \(line)")
        }
    }

    @Test func backtickedVideoAfterSentenceBecomesInlineCard() {
        let sameLine = "I rendered the demo (45s). `/Users/me/workspace/out/demo.mp4`\n\n**What it shows:**\n1. First step"
        let sameCards = videoCards(sameLine)
        #expect(sameCards.count == 1)
        #expect(sameCards.first?.attachment.gatewayPath == "/Users/me/workspace/out/demo.mp4")
        #expect(!text(sameLine).contains("/Users/me/workspace"))
        #expect(text(sameLine).contains("demo.mp4"))

        let nextLine = "I rendered the demo (45s).\n`/Users/me/workspace/out/demo.mp4`\n\n**What it shows:**"
        let nextCards = videoCards(nextLine)
        #expect(nextCards.count == 1)
        #expect(nextCards.first?.attachment.gatewayPath == "/Users/me/workspace/out/demo.mp4")
        #expect(!text(nextLine).contains("/Users/me/workspace"))
    }

    @Test func videoPathsInListsPromoteCleanly() {
        let list = "- `/Users/me/out/a.mp4`\n- `/Users/me/out/b.mov`"
        let cards = videoCards(list)
        #expect(cards.map(\.attachment.gatewayPath) == ["/Users/me/out/a.mp4", "/Users/me/out/b.mov"])
        #expect(!text(list).contains("/Users/me"))
    }

    @Test func nonVideoCodeAndRemoteURLsStayText() {
        for line in [
            "See https://example.com/clips/a.mp4 now",
            "Run `ffmpeg -i /tmp/a.mp4 /tmp/b.mp4` first",
            "out/demo.mp4 is relative",
            "```\n/tmp/demo.mp4\n```",
        ] {
            #expect(videoCards(line).isEmpty, "\(line)")
        }
    }

    @Test func mixedParagraphSplitsImagesAndVideos() {
        let md = "MEDIA:/tmp/thumb.png MEDIA:/tmp/clip.mp4"
        let blocks = MarkdownRenderer.render(md, style: style, pageCards: true).blocks
        #expect(blocks.count == 2)
        if case .media(let refs) = blocks[0] {
            #expect(refs.count == 1 && refs[0].kind == .image)
        } else {
            Issue.record("expected .media first, got \(blocks)")
        }
        if case .videoCard(let ref) = blocks[1] {
            #expect(ref.attachment.gatewayPath == "/tmp/clip.mp4")
        } else {
            Issue.record("expected .videoCard second, got \(blocks)")
        }
    }

    @Test func voiceOverReadsVideoNameNotPath() {
        let spoken = SpokenMarkdown.plain(MediaTags.forSpeech("Rendered it:\n`/Users/me/workspace/out/demo.mp4`"))
        #expect(!spoken.contains("/Users/me"), "\(spoken)")
        #expect(spoken.contains("demo.mp4"), "\(spoken)")
    }

    @Test func durationAndDetailFormatting() {
        #expect(VideoThumbnails.formatDuration(0) == "0:00")
        #expect(VideoThumbnails.formatDuration(45) == "0:45")
        #expect(VideoThumbnails.formatDuration(125) == "2:05")
        #expect(VideoThumbnails.formatDuration(3661) == "1:01:01")
        let meta = VideoMeta(duration: 45, pixelWidth: 1920, pixelHeight: 1080, byteSize: 4_200_000, playable: true)
        let detail = VideoThumbnails.detail(name: "demo.mp4", meta: meta)
        #expect(detail.contains("MP4") && detail.contains("0:45"))
        #expect(VideoPlayerController.handles(URL(fileURLWithPath: "/tmp/demo.mp4")))
        #expect(VideoPlayerController.handles(URL(fileURLWithPath: "/tmp/demo.MOV")))
        #expect(VideoPlayerController.handles(URL(fileURLWithPath: "/tmp/demo.m4v")))
        #expect(!VideoPlayerController.handles(URL(fileURLWithPath: "/tmp/demo.webm")))
        #expect(!VideoPlayerController.handles(URL(fileURLWithPath: "/tmp/doc.pdf")))
    }

    @Test func inspectsRealVideoForPosterAndMetadata() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hq-video-card-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let movie = dir.appending(path: "sample.mov")
        try ShareTestMedia.movie(at: movie, location: nil, seconds: 1)

        let inspected = await VideoThumbnails.inspect(url: movie)
        #expect(inspected.meta.playable == true)
        #expect((inspected.meta.duration ?? 0) >= 0.8)
        #expect(inspected.meta.pixelWidth == 320 && inspected.meta.pixelHeight == 240)
        #expect((inspected.meta.byteSize ?? 0) > 0)
        #expect(inspected.image != nil)
    }

    @Test func textLayoutPlacesVideoCardBlock() {
        let reply = "Rendered:\n`/Users/me/out/demo.mp4`"
        let b = BubbleRow(mine: false, text: reply, markdown: true, partIndex: 0, joinsAbove: false, joinsBelow: false,
                          tail: true, time: nil, pending: false, streaming: false)
        let row = ChatRow(id: "m1|b0", messageId: "m1", scope: "video-card-tests",
                          fingerprint: reply.hashValue, kind: .bubble(b), gapAbove: 6, variant: 0)
        let layout = TextLayout.layout(row, width: 500, style: style)
        guard case .bubble(let bubble) = layout.content else { Issue.record("not bubble"); return }
        let videoBlock = bubble.blocks.first { if case .videoCard = $0.block { return true } else { return false } }
        #expect(videoBlock != nil)
        #expect((videoBlock?.frame.height ?? 0) > 150)
    }

    @MainActor @Test func accessiblePlayAndCancelActWithoutWaitingForStageGestures() throws {
        let card = VideoCardView(frame: CGRect(x: 0, y: 0, width: 340, height: 240))
        defer { card.reset() }
        let ref = try #require(videoCards("/tmp/clip.mp4").first)
        card.configure(ref, context: MediaContext(accountId: UUID().uuidString, profile: "default"), style: style)
        card.layoutIfNeeded()
        func findAction(_ view: UIView) -> UIButton? {
            if view.accessibilityIdentifier == "chat.video.action" { return view as? UIButton }
            for child in view.subviews { if let button = findAction(child) { return button } }
            return nil
        }
        let button = try #require(findAction(card))
        #expect(button.isAccessibilityElement && button.accessibilityTraits.contains(.button))
        #expect(button.accessibilityLabel == "Play video")
        // No touch event or run-loop turn: exercise the same target as assistive activation.
        button.sendActions(for: .touchUpInside)
        #expect(button.accessibilityLabel == "Cancel video download")
        button.sendActions(for: .touchUpInside)
        #expect(button.accessibilityLabel == "Download and play video")
    }

    @Test func videoCardUsesPadBehavioralStyleForCustomControls() {
        let card = VideoCardView(frame: CGRect(x: 0, y: 0, width: 340, height: 240))
        card.layoutIfNeeded()

        func allDescendants(of view: UIView) -> [UIView] {
            view.subviews + view.subviews.flatMap { allDescendants(of: $0) }
        }
        let descendants = allDescendants(of: card)
        let sliders = descendants.compactMap { $0 as? UISlider }
        let buttons = descendants.compactMap { $0 as? UIButton }

        #expect(sliders.count == 1)
        for slider in sliders {
            #expect(slider.preferredBehavioralStyle == .pad)
        }
        #expect(buttons.count == 4)
        let action = buttons.first { $0.accessibilityIdentifier == "chat.video.action" }
        #expect(action?.accessibilityLabel == "Play video")
        #expect(action?.bounds.width == 54)
        for button in buttons {
            #expect(button.preferredBehavioralStyle == .pad)
        }
    }
}
