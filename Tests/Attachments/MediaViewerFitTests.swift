import Testing
import UIKit
@testable import HermesHQNative

/// Regression: opening a photo in `MediaViewerController` shows the cached 256 px thumbnail first,
/// which sets `scroll.minimumZoomScale > 1`; when the full-size decode lands, `fit()` tried `scroll.zoomScale = 1`
/// before resetting `minimumZoomScale`, so `zoomScale` stayed clamped and `imageView.frame = ...` shrunk `bounds`,
/// leaving the preview tiny.
@MainActor struct MediaViewerFitTests {
    private func makePNG(width: Int, height: Int, color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.pngData()!
    }

    private func makeUIImage(width: Int, height: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func runFitCheck(viewport: CGSize) async throws {
        let accountId = "viewer-fit-\(UUID().uuidString)"
        let inlineStore = InlineMediaStore.forAccount(accountId)
        defer {
            inlineStore.purge()
            MediaMemoryCache.shared.removeAll()
        }

        // Store a full-size 1600x1200 photo on disk.
        let key = inlineStore.store(makePNG(width: 1600, height: 1200, color: .systemGreen))

        // Seed the small thumbnail in MediaMemoryCache (192x144, bucket 256), as the tray / chat cell does.
        let thumb = makeUIImage(width: 192, height: 144)
        MediaMemoryCache.shared.set(thumb, key: key, bucket: 256)

        let context = MediaContext(accountId: accountId, profile: "default")
        let attachment = MessageAttachment(kind: .image, source: .inline(mediaKey: key), name: "photo.png", pixelWidth: 1600, pixelHeight: 1200)
        let item = MediaItem(attachment: attachment, index: -1, context: context, label: "Photo, photo.png")

        let page = MediaPageController(item: item, index: 0)
        page.view.frame = CGRect(origin: .zero, size: viewport)
        page.view.layoutIfNeeded()   // fits the 192x144 cached thumbnail first (sets minimumZoomScale > 1)

        let scroll = try #require(page.view.subviews.first { $0 is UIScrollView } as? UIScrollView)
        let imageView = try #require(scroll.subviews.first { $0 is UIImageView } as? UIImageView)

        // Wait for the full-size image decode to arrive.
        let deadline = Date().addingTimeInterval(5)
        while (imageView.image?.size.width ?? 0) < 1000 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect((imageView.image?.size.width ?? 0) >= 1000, "full-size image should load")

        page.view.layoutIfNeeded()

        // Expected aspect-fit size in the viewport for 1600x1200 (4:3).
        let scale = min(viewport.width / 1600.0, viewport.height / 1200.0)
        let expectedWidth = 1600.0 * scale
        let expectedHeight = 1200.0 * scale

        #expect(abs(imageView.frame.width - expectedWidth) < 2,
                "expected fitted width ~\(expectedWidth), got \(imageView.frame.width) (zoomScale=\(scroll.zoomScale), min=\(scroll.minimumZoomScale))")
        #expect(abs(imageView.frame.height - expectedHeight) < 2,
                "expected fitted height ~\(expectedHeight), got \(imageView.frame.height) (zoomScale=\(scroll.zoomScale), min=\(scroll.minimumZoomScale))")
    }

    @Test func stagedPhotoPreviewFillsPhoneViewportAfterThumbnail() async throws {
        try await runFitCheck(viewport: CGSize(width: 393, height: 852))
    }

    @Test func stagedPhotoPreviewFillsDesktopViewportAfterThumbnail() async throws {
        try await runFitCheck(viewport: CGSize(width: 1200, height: 800))
    }
}
