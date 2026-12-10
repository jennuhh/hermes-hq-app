import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct CameraCaptureHandoffTests {
    private func image() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 32, height: 48)).image { _ in
            UIColor.systemTeal.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 32, height: 48))
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    @Test func capturedPreviewExistsOnTheFirstPreparingRender() throws {
        let id = UUID().uuidString
        let captured = image()
        MediaMemoryCache.shared.removeAll() // Captured previews must not depend on an evictable cache.
        let draft = AttachmentImporter.placeholder(id: id, kind: .image, name: "camera.jpg")
        let tile = TrayTileView()
        tile.update(draft, staging: nil, preview: captured)
        let views = descendants(tile)
        #expect(views.compactMap { ($0 as? UIImageView)?.image }.contains { $0 === captured })
        #expect(!views.compactMap { $0 as? UIActivityIndicatorView }.contains { $0.isAnimating })
        #expect(draft.isPreparing, "A preview does not mark unnormalized bytes ready to send")
        MediaMemoryCache.shared.removeAll()
        tile.update(draft, staging: nil)
        #expect(descendants(tile).compactMap { ($0 as? UIImageView)?.image }.contains { $0 === captured },
                "A later preparation notification cannot replace the retained image with a placeholder")
        #expect(!descendants(tile).compactMap { $0 as? UIActivityIndicatorView }.contains { $0.isAnimating })
    }

    @Test func libraryPreparationStillShowsItsProgressIndicator() {
        let tile = TrayTileView()
        tile.update(AttachmentImporter.placeholder(id: UUID().uuidString, kind: .image, name: "photo.jpg"), staging: nil)
        #expect(descendants(tile).compactMap { $0 as? UIActivityIndicatorView }.contains { $0.isAnimating })
    }

    @Test func sendStateChangesAtomicallyForPreparingAndReadyAttachments() {
        let composer = ComposerView()
        var changes: [ComposerView.Primary] = []
        composer.onPrimaryChange = { changes.append(composer.primary) }
        composer.setAttachmentState(count: 1, preparing: true)
        #expect(!changes.contains(.send), "No intermediate enabled Send while publishing a preparing attachment")
        #expect(composer.primary == .disabled)
        composer.text = "Review the demo photo."
        #expect(composer.primary == .disabled)
        composer.setAttachmentState(count: 1, preparing: false)
        #expect(composer.primary == .send)
        changes.removeAll()
        composer.setAttachmentState(count: 2, preparing: true)
        #expect(changes == [.disabled])
        composer.setAttachmentState(count: 1, preparing: false)
        #expect(composer.primary == .send)
        composer.text = ""
        composer.setAttachmentState(count: 0, preparing: false)
        #expect(composer.attachmentCount == 0)
        #expect(!composer.attachmentsPreparing)
    }

    @Test func captureDeliveryIsOneShotAndStartsBeforeDismissal() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let presenter = UIViewController()
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let context = ComposerContextSheet(tiles: [], rows: [], canAttach: true) { _ in }
        let nav = ComposerContextNavigation(context: context)
        let camera = InlineCameraSheet(onCaptured: { _ in Issue.record("must use the handoff") }, onOpenFullCamera: {}, onError: { _ in })
        var calls = 0
        camera.onCaptureHandoff = { _, _ in
            calls += 1
            #expect(presenter.presentedViewController === nav)
        }
        nav.setViewControllers([context, camera], animated: false)
        presenter.present(nav, animated: false)
        try await Task.sleep(for: .milliseconds(200))
        camera.finishCapture(image())
        camera.finishCapture(image())
        #expect(calls == 1)
        presenter.dismiss(animated: false)
    }

    @Test func flightAndComposerGrowthShareTheSameTransaction() async throws {
        UserDefaults.standard.set(true, forKey: "HQDebugInlineCameraPreview")
        defer { UserDefaults.standard.removeObject(forKey: "HQDebugInlineCameraPreview") }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let presenter = UIViewController()
        let composer = ComposerView()
        let tray = AttachmentTrayView()
        tray.tileCornerRadius = 19
        presenter.view.addSubview(composer)
        composer.translatesAutoresizingMaskIntoConstraints = false
        composer.topAccessory = tray
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: presenter.view.leadingAnchor),
            composer.trailingAnchor.constraint(equalTo: presenter.view.trailingAnchor),
            composer.bottomAnchor.constraint(equalTo: presenter.view.safeAreaLayoutGuide.bottomAnchor),
        ])
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        presenter.view.layoutIfNeeded()
        let shortHeight = composer.bounds.height
        let context = ComposerContextSheet(tiles: [], rows: [], canAttach: true) { _ in }
        let nav = ComposerContextNavigation(context: context)
        let camera = InlineCameraSheet(onCaptured: { _ in }, onOpenFullCamera: {}, onError: { _ in })
        nav.setViewControllers([context, camera], animated: false)
        presenter.present(nav, animated: false)
        try await Task.sleep(for: .milliseconds(200))
        let id = UUID().uuidString
        let captured = image()
        var slot: UIView?
        CameraCaptureHandoff.run(image: captured, camera: camera, host: presenter.view, composer: composer) {
            #expect(composer.attachmentHandoffInProgress)
            tray.update([AttachmentImporter.placeholder(id: id, kind: .image, name: "camera.jpg")],
                        staging: nil, animated: false, previews: [id: captured])
            composer.setAttachmentState(count: 1, preparing: true)
            composer.topAccessoryHeight = AttachmentTrayView.height
            slot = tray.tile(for: id)
            return slot
        }
        // Page-sheet teardown may deliver its completion on a later turn even for animated:false.
        // Observe the actual staging boundary rather than assuming it completed in 30 ms.
        for _ in 0..<200 {
            if slot != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let tile = try #require(slot)
        let flight = try #require(window.subviews.compactMap { $0 as? UIImageView }.first { $0.image === captured })
        #expect(composer.bounds.height > shortHeight)
        #expect(flight.frame == tile.convert(tile.bounds, to: window), "Flight uses the laid-out real slot, not a guessed screen coordinate")
        #expect((tile as? TrayTileView)?.tileCornerRadius == tray.tileCornerRadius)
        #expect(flight.layer.cornerRadius == tray.tileCornerRadius, "Flight matches the inline bubble's concentric tile corners")
        #expect(tile.alpha == 0, "Only one copy of the photo is drawn during flight")
        #expect(composer.primary == .disabled)
        try await Task.sleep(for: .seconds(1))
        #expect(tile.alpha == 1)
        #expect(flight.superview == nil)
        #expect(!composer.attachmentHandoffInProgress)
        #expect(presenter.presentedViewController == nil)
    }

    @Test func motionPolicyUsesOneDurationAndReducedCrossFade() {
        #expect(CameraCaptureHandoff.duration(reduced: false) == 0.36)
        #expect(CameraCaptureHandoff.duration(reduced: true) == 0.18)
    }
}
