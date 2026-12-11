import UIKit

/// One transaction owns sheet removal, the photo flight, and the composer's new attachment row.
@MainActor enum CameraCaptureHandoff {
    static func duration(reduced: Bool) -> TimeInterval { reduced ? 0.18 : 0.36 }

    static func run(image: UIImage, camera: InlineCameraSheet, host: UIView,
                    composer: ComposerView, stage: @escaping () -> UIView?) {
        guard let window = camera.view.window else { _ = stage(); return }
        let presentation = camera.navigationController ?? camera
        let source = camera.captureFrame(in: window)
        // Freeze the complete presentation, including its dimming and the scaled chat. UIKit may finish
        // dismantling a page sheet later even with animated:false; none of those changes may get a head start.
        let cover = window.snapshotView(afterScreenUpdates: false)
        cover?.frame = window.bounds
        if let cover { window.addSubview(cover) }
        let photo = UIImageView(image: image)
        photo.contentMode = .scaleAspectFill
        photo.clipsToBounds = true
        photo.layer.cornerCurve = .continuous
        photo.layer.cornerRadius = dp(28)
        photo.frame = source
        window.addSubview(photo)
        presentation.dismiss(animated: false) {
            // Measure in the restored chat, not the scaled/translated presenting view under a page sheet.
            host.layoutIfNeeded()
            composer.attachmentHandoffInProgress = true
            let tile = stage()
            tile?.alpha = 0
            let reduced = HQMotion.reduced
            UIView.animate(withDuration: duration(reduced: reduced), delay: 0,
                           usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.curveEaseInOut]) {
                host.layoutIfNeeded()
                if let tile, !reduced {
                    photo.frame = tile.convert(tile.bounds, to: window)
                    photo.layer.cornerRadius = (tile as? TrayTileView)?.tileCornerRadius ?? dp(10)
                }
                cover?.alpha = 0
                if reduced || tile == nil { photo.alpha = 0 }
            } completion: { _ in
                // Reveal the already drawn preview in the very same frame the flying copy leaves.
                tile?.alpha = 1
                photo.removeFromSuperview()
                cover?.removeFromSuperview()
                composer.attachmentHandoffInProgress = false
            }
        }
    }
}
