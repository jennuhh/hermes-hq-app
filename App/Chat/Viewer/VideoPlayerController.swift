// Native video playback (`AVPlayerViewController`) for full-window Mac file windows (`MacFileWindow`) and expanded
// chat video cards on iOS/iPadOS. Replaces Quick Look for playable videos on Mac Catalyst so videos play immediately
// without having to click "Open in QuickTime Player".

import AVFoundation
import AVKit
import UIKit

@MainActor final class VideoPlayerController: UIViewController {
    /// Extensions AVFoundation plays natively without needing Quick Look or an external app.
    nonisolated static let nativeExtensions: Set<String> = ["mp4", "mov", "m4v"]

    nonisolated static func handles(_ url: URL) -> Bool {
        nativeExtensions.contains(url.pathExtension.lowercased())
    }

    let url: URL
    private let initialStartTime: CMTime?
    private let autoPlay: Bool
    private let playerController = AVPlayerViewController()
    private var player: AVPlayer?

    init(url: URL, startTime: CMTime? = nil, autoPlay: Bool = true) {
        self.url = url
        self.initialStartTime = startTime
        self.autoPlay = autoPlay
        super.init(nibName: nil, bundle: nil)
        title = url.lastPathComponent
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        stopPlayback()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "video.window"

        VideoPlaybackCoordinator.shared.pauseAll()

        let player = AVPlayer(url: url)
        self.player = player
        playerController.player = player
        playerController.showsPlaybackControls = true
        playerController.allowsPictureInPicturePlayback = true
        playerController.updatesNowPlayingInfoCenter = false

        addChild(playerController)
        playerController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playerController.view)
        NSLayoutConstraint.activate([
            playerController.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            playerController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            playerController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        playerController.didMove(toParent: self)

        #if targetEnvironment(macCatalyst)
        let share = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), menu: UIMenu(children: [
            UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.share() },
            FileSaver.action { [weak self] in
                guard let self else { return }
                FileSaver.present(self.url, from: self)
            },
        ]))
        share.accessibilityLabel = "Share"
        var items = [share]
        if let app = MacFileWindow.defaultApp(for: url) {
            let open = UIBarButtonItem(title: "Open in \(app)", primaryAction: UIAction { [weak self] _ in self?.openInApp(app) })
            open.accessibilityIdentifier = "file.window.open-in"
            items.append(open)
        }
        navigationItem.rightBarButtonItems = items
        #endif

        if let initialStartTime, initialStartTime.isNumeric, CMTimeGetSeconds(initialStartTime) > 0 {
            player.seek(to: initialStartTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.autoPlay == true { self?.player?.play() }
                }
            }
        } else if autoPlay {
            player.play()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            stopPlayback()
        }
    }

    func seekAndPlay(to startTime: CMTime?) {
        VideoPlaybackCoordinator.shared.pauseAll()
        guard let player else { return }
        if let startTime, startTime.isNumeric, CMTimeGetSeconds(startTime) > 0 {
            player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                MainActor.assumeIsolated { self?.player?.play() }
            }
        } else {
            player.play()
        }
    }

    func stopPlayback() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        playerController.player = nil
    }

    #if targetEnvironment(macCatalyst)
    private func share() {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceItem = navigationItem.rightBarButtonItems?.first
        present(sheet, animated: true)
    }

    private func openInApp(_ app: String) {
        player?.pause()
        guard !MacFileWindow.openInDefaultApp(url) else { return }
        FilePreviewPresenter.alert("\(app) didn’t open it. Share… or Save As… still can.", on: self)
    }
    #endif

    /// Presents native full-screen video playback on iOS/iPadOS (and opens a native video window on Mac Catalyst).
    static func present(_ url: URL, startTime: CMTime? = nil, from host: UIViewController) {
        VideoPlaybackCoordinator.shared.pauseAll()
        #if targetEnvironment(macCatalyst)
        if MacFileWindow.open(url, startTime: startTime) { return }
        #else
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
        let player = AVPlayer(url: url)
        let vc = CleanAVPlayerViewController(fileURL: url)
        vc.player = player
        vc.showsPlaybackControls = true
        vc.allowsPictureInPicturePlayback = true
        vc.updatesNowPlayingInfoCenter = false
        host.present(vc, animated: true) {
            if let startTime, startTime.isNumeric, CMTimeGetSeconds(startTime) > 0 {
                player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                    MainActor.assumeIsolated { player.play() }
                }
            } else {
                player.play()
            }
        }
    }
}

#if targetEnvironment(macCatalyst)
extension VideoPlayerController: MacWindowPage {
    func windowClosed() {
        stopPlayback()
    }
}
#endif

/// `AVPlayerViewController` subclass that stops playback and purges oversized (> 64 MB) cached previews on dismiss.
private final class CleanAVPlayerViewController: AVPlayerViewController {
    private let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            MediaLoader.shared.purgeBigPreview(fileURL)
        }
    }
}
