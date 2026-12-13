// Rich inline video card for chat replies (`MarkdownBlock.videoCard`): shows a cached poster thumbnail, duration pill,
// and play button inside a 16:9 stage with a compact footer; clicking plays inline right inside the chat bubble with
// scrub/mute/expand controls, and Expand (or clicking the footer / double-clicking) hands off to the native full player
// at the exact same timestamp.

import AVFoundation
import UIKit

/// Ensures at most one inline chat video plays at a time (and pauses inline playback when a full player opens).
@MainActor final class VideoPlaybackCoordinator {
    static let shared = VideoPlaybackCoordinator()
    private weak var active: VideoCardView?

    private init() {}

    func willPlay(_ card: VideoCardView) {
        if let active, active !== card { active.pauseInline() }
        active = card
    }

    func didPause(_ card: VideoCardView) {
        if active === card { active = nil }
    }

    func pauseAll() {
        active?.pauseInline()
        active = nil
    }
}

/// Lightweight host view backed directly by `AVPlayerLayer` (no child view controller needed inside recycled cells).
final class VideoPlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

final class VideoCardView: UIView {
    #if targetEnvironment(macCatalyst)
    nonisolated static let widest: CGFloat = 480
    nonisolated static let minStageHeight: CGFloat = 180
    nonisolated static let maxStageHeight: CGFloat = 270
    #else
    nonisolated static let widest: CGFloat = 340
    nonisolated static let minStageHeight: CGFloat = 150
    nonisolated static let maxStageHeight: CGFloat = 200
    #endif
    nonisolated static let padH: CGFloat = 12
    nonisolated static let padV: CGFloat = 9

    nonisolated static func width(maxText: CGFloat) -> CGFloat { min(maxText, widest) }

    nonisolated static func stageHeight(forWidth width: CGFloat) -> CGFloat {
        min(maxStageHeight, max(minStageHeight, (width * 9 / 16).rounded()))
    }

    nonisolated static func footerHeight(style: ChatStyle) -> CGFloat {
        padV + style.bodyLineHeight + 2 + style.timeLineHeight + padV
    }

    nonisolated static func height(maxText: CGFloat, style: ChatStyle) -> CGFloat {
        stageHeight(forWidth: width(maxText: maxText)) + footerHeight(style: style)
    }

    /// Expand to full native player (passes cached local URL if already downloaded, the ref, and current timestamp).
    var onExpand: ((URL?, MediaRef, CMTime?) -> Void)?
    /// The card's `#media:` link (a right-click / hold opens the video's menu: Open, Pin, Share…, Save As…, Copy Path).
    var link: URL? { ref.flatMap(MarkdownMedia.linkURL) }

    private enum State: Equatable {
        case idle
        case loadingPoster
        case ready
        case downloading(Double)
        case playing
        case paused
        case needsTapToLoad      // > 64 MB prefetch cap: wait for explicit tap
        case unplayable          // e.g. .webm/.mkv: open via Quick Look / share / default app
        case unavailable(String) // 404 / 403
        case failed
    }

    private var ref: MediaRef?
    private var context: MediaContext?
    private var building = false
    private var state: State = .idle
    private var fileURL: URL?
    private var meta: VideoMeta?

    private var posterTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var progressToken: TransferProgressCenter.Token?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var isScrubbing = false
    private var isHoveringStage = false
    private var hideControlsWork: DispatchWorkItem?
    private var controlsVisible = false

    // MARK: Subviews

    private let stageView = UIView()
    private let backdropView = UIImageView()
    private let backdropBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let posterView = UIImageView()
    private let playerView = VideoPlayerLayerView()
    private let skeleton = PageSkeletonView()

    private let badgeButton = UIButton(type: .custom).hqPad()
    private let playBadge = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let playGlyph = UIImageView()
    private let downloadRing = ProgressRingView()

    private let durationPill = UIView()
    private let durationLabel = UILabel()
    private let pinBadge = UIImageView(image: UIImage(systemName: "pin.fill"))

    private let controlsBar = UIView()
    private let controlsGradient = CAGradientLayer()
    private let playPauseButton = UIButton(type: .system).hqPad()
    private let scrubber = UISlider().hqPad()
    private let timeLabel = UILabel()
    private let muteButton = UIButton(type: .system).hqPad()
    private let expandStageButton = UIButton(type: .system).hqPad()

    private let rule = UIView()
    private let footerButton = UIControl()
    private let glyph = UIImageView(image: UIImage(systemName: "film"))
    private let nameLabel = UILabel()
    private let detailLabel = UILabel()
    private let openGlyph = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        accessibilityIdentifier = "chat.video-card"

        // Stage
        stageView.clipsToBounds = true
        stageView.backgroundColor = ChatPalette.fill3
        addSubview(stageView)

        backdropView.contentMode = .scaleAspectFill
        backdropView.clipsToBounds = true
        backdropView.isHidden = true
        backdropBlur.isUserInteractionEnabled = false
        backdropBlur.isHidden = true
        stageView.addSubview(backdropView)
        stageView.addSubview(backdropBlur)

        posterView.contentMode = .scaleAspectFit
        posterView.clipsToBounds = true
        posterView.accessibilityIgnoresInvertColors = true
        stageView.addSubview(posterView)

        playerView.isHidden = true
        playerView.isUserInteractionEnabled = false
        stageView.addSubview(playerView)

        skeleton.isUserInteractionEnabled = false
        stageView.addSubview(skeleton)

        // Center play / progress badge
        playBadge.clipsToBounds = true
        playBadge.layer.borderWidth = 1
        playBadge.layer.borderColor = UIColor.white.withAlphaComponent(HQAlpha.borderStrong).cgColor
        playBadge.isUserInteractionEnabled = true
        stageView.addSubview(playBadge)

        playGlyph.contentMode = .center
        playGlyph.tintColor = .white
        playGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        playGlyph.image = UIImage(systemName: "play.fill")
        playBadge.contentView.addSubview(playGlyph)

        downloadRing.isHidden = true
        downloadRing.isUserInteractionEnabled = false
        playBadge.contentView.addSubview(downloadRing)
        badgeButton.accessibilityIdentifier = "chat.video.action"
        badgeButton.isAccessibilityElement = true
        badgeButton.accessibilityTraits.insert(.button)
        badgeButton.accessibilityLabel = "Play video"
        badgeButton.addTarget(self, action: #selector(badgePressed(_:event:)), for: .touchUpInside)
        playBadge.contentView.addSubview(badgeButton)

        // Duration pill
        durationPill.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        durationPill.layer.cornerRadius = 6
        durationPill.layer.cornerCurve = .continuous
        durationPill.isHidden = true
        durationPill.isUserInteractionEnabled = false
        stageView.addSubview(durationPill)

        durationLabel.textColor = .white
        durationLabel.font = HQFont.digits(11, weight: .semibold, like: .caption2, cap: 15)
        durationLabel.textAlignment = .center
        durationPill.addSubview(durationLabel)

        // Pin badge
        pinBadge.contentMode = .center
        pinBadge.tintColor = .white
        pinBadge.backgroundColor = ChatPalette.orange
        pinBadge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        pinBadge.clipsToBounds = true
        pinBadge.isHidden = true
        pinBadge.isUserInteractionEnabled = false
        stageView.addSubview(pinBadge)

        // Inline playback controls bar
        controlsBar.alpha = 0
        controlsBar.isHidden = true
        controlsGradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.80).cgColor]
        controlsGradient.locations = [0, 1]
        controlsBar.layer.addSublayer(controlsGradient)
        stageView.addSubview(controlsBar)

        let controlConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        playPauseButton.tintColor = .white
        playPauseButton.setImage(UIImage(systemName: "pause.fill", withConfiguration: controlConfig), for: .normal)
        playPauseButton.accessibilityLabel = "Play or pause"
        playPauseButton.addTarget(self, action: #selector(togglePlayPauseTapped), for: .touchUpInside)
        // Pause stays reachable even after the scrubber and its gradient fade away.
        playPauseButton.isHidden = true
        playPauseButton.layer.shadowColor = UIColor.black.cgColor
        playPauseButton.layer.shadowOpacity = 0.85
        playPauseButton.layer.shadowRadius = 2
        playPauseButton.layer.shadowOffset = .zero
        stageView.addSubview(playPauseButton)

        scrubber.minimumValue = 0
        scrubber.maximumValue = 1
        scrubber.minimumTrackTintColor = .white
        scrubber.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.32)
        scrubber.setThumbImage(Self.makeThumbImage(), for: .normal)
        scrubber.accessibilityLabel = "Video position"
        scrubber.addTarget(self, action: #selector(scrubberDown), for: .touchDown)
        scrubber.addTarget(self, action: #selector(scrubberChanged), for: .valueChanged)
        scrubber.addTarget(self, action: #selector(scrubberUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        controlsBar.addSubview(scrubber)

        timeLabel.textColor = .white
        timeLabel.font = HQFont.digits(11, weight: .medium, like: .caption2, cap: 14)
        timeLabel.textAlignment = .right
        timeLabel.text = "0:00"
        controlsBar.addSubview(timeLabel)

        muteButton.tintColor = .white
        muteButton.setImage(UIImage(systemName: "speaker.wave.2.fill", withConfiguration: controlConfig), for: .normal)
        muteButton.accessibilityLabel = "Mute"
        muteButton.addTarget(self, action: #selector(toggleMuteTapped), for: .touchUpInside)
        controlsBar.addSubview(muteButton)

        expandStageButton.tintColor = .white
        expandStageButton.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: controlConfig), for: .normal)
        expandStageButton.accessibilityLabel = "Open video in player"
        expandStageButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        controlsBar.addSubview(expandStageButton)

        // Stage gestures
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(stageDoubleTapped))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        stageView.addGestureRecognizer(doubleTap)

        let tap = UITapGestureRecognizer(target: self, action: #selector(stageTapped))
        tap.require(toFail: doubleTap)
        tap.delegate = self
        stageView.addGestureRecognizer(tap)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(stageHovered(_:)))
        stageView.addGestureRecognizer(hover)

        // Footer bar
        rule.backgroundColor = ChatPalette.separator
        rule.isUserInteractionEnabled = false
        addSubview(rule)

        footerButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        footerButton.isAccessibilityElement = true
        footerButton.accessibilityTraits = .button
        footerButton.accessibilityHint = "Opens video in full player"
        PointerEffects.surface(footerButton)
        addSubview(footerButton)

        glyph.contentMode = .scaleAspectFit
        glyph.tintColor = ChatPalette.label2
        nameLabel.textColor = ChatPalette.label
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.textColor = ChatPalette.label2
        detailLabel.lineBreakMode = .byTruncatingMiddle
        openGlyph.contentMode = .center
        openGlyph.tintColor = ChatPalette.label3
        openGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        for v in [glyph, nameLabel, detailLabel, openGlyph] as [UIView] {
            v.isUserInteractionEnabled = false
            footerButton.addSubview(v)
        }

        NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: ArtifactPins.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        teardownPlayer()
        posterTask?.cancel()
        downloadTask?.cancel()
    }

    private static func makeThumbImage() -> UIImage {
        let size = CGSize(width: 12, height: 12)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, state == .playing {
            pauseInline()
        }
    }

    // MARK: Configuration

    func configure(_ ref: MediaRef, context: MediaContext?, style: ChatStyle, building: Bool = false) {
        layer.cornerRadius = HQShape.radius(12, .surface)
        layer.cornerCurve = .continuous
        nameLabel.font = style.bodyBold
        detailLabel.font = style.time

        let same = self.ref == ref && self.context == context && self.building == building
        self.building = building
        nameLabel.text = ref.attachment.name
        setNeedsLayout()

        if same {
            showPinned()
            return
        }

        let sameSource = self.ref?.attachment.gatewayPath == ref.attachment.gatewayPath && self.context == context
        self.ref = ref
        self.context = context
        showPinned()

        if !sameSource {
            resetMediaState()
        }

        if building {
            state = .loadingPoster
            updateVisuals()
            return
        }

        if sameSource, (state == .ready || state == .playing || state == .paused) {
            updateVisuals()
            return
        }

        loadPoster()
    }

    func reset() {
        posterTask?.cancel()
        posterTask = nil
        downloadTask?.cancel()
        downloadTask = nil
        progressToken = nil
        teardownPlayer()
        ref = nil
        context = nil
        building = false
        fileURL = nil
        meta = nil
        state = .idle
        posterView.image = nil
        backdropView.image = nil
        backdropView.isHidden = true
        backdropBlur.isHidden = true
        pinBadge.isHidden = true
        durationPill.isHidden = true
        skeleton.vanish(animated: false)
    }

    private func resetMediaState() {
        posterTask?.cancel()
        posterTask = nil
        downloadTask?.cancel()
        downloadTask = nil
        progressToken = nil
        teardownPlayer()
        fileURL = nil
        meta = nil
        state = .idle
        posterView.image = nil
        backdropView.image = nil
        backdropView.isHidden = true
        backdropBlur.isHidden = true
        durationPill.isHidden = true
    }

    @objc private func pinsChanged() { showPinned() }

    private func showPinned() {
        guard let context, let path = ref?.attachment.gatewayPath else { pinBadge.isHidden = true; return }
        let pinned = ArtifactPins.of(accountId: context.accountId).isPinned(profile: context.profile, value: path)
        pinBadge.isHidden = !pinned
    }

    // MARK: Poster loading

    private func loadPoster() {
        guard let ref, let context, let path = ref.attachment.gatewayPath else {
            state = .failed
            updateVisuals()
            return
        }
        let name = ref.attachment.name
        if let hit = VideoThumbnails.shared.cached(path: path, name: name, context: context) {
            applyPoster(hit)
            if hit.fileURL != nil { return }
        } else {
            state = .loadingPoster
            updateVisuals()
        }

        posterTask?.cancel()
        posterTask = Task { [weak self] in
            do {
                let poster = try await VideoThumbnails.shared.load(path: path, name: name, context: context, prefetch: true)
                guard let self, !Task.isCancelled, self.ref?.attachment.gatewayPath == path else { return }
                self.applyPoster(poster)
                if poster.fileURL == nil, (poster.meta.byteSize ?? 0) <= MediaLoader.videoPrefetchCeiling,
                   let url = try? await MediaLoader.shared.prefetchVideo(path: path, name: name, context: context),
                   !Task.isCancelled, self.ref?.attachment.gatewayPath == path {
                    self.fileURL = url
                }
            } catch is CancellationError {
            } catch let error as MediaLoadError {
                guard let self, !Task.isCancelled, self.ref?.attachment.gatewayPath == path else { return }
                switch error {
                case .tooLarge:
                    // Bigger than the 64 MB prefetch ceiling: stay clean and wait for an explicit tap.
                    self.state = .needsTapToLoad
                case .forbidden:
                    self.state = .unavailable("Video · your gateway keeps this file private")
                case .notFound:
                    self.state = .unavailable("Video · not on your gateway")
                default:
                    self.state = .failed
                }
                self.updateVisuals()
            } catch {
                guard let self, !Task.isCancelled, self.ref?.attachment.gatewayPath == path else { return }
                self.state = .failed
                self.updateVisuals()
            }
        }
    }

    private func applyPoster(_ poster: VideoPoster) {
        meta = poster.meta
        if let url = poster.fileURL { fileURL = url }
        if let image = poster.image {
            posterView.image = image
            backdropView.image = image
            let portrait = image.size.height > image.size.width * 0.9
            backdropView.isHidden = !portrait
            backdropBlur.isHidden = !portrait
            stageView.backgroundColor = .black
        }
        if !poster.meta.playable {
            state = .unplayable
        } else if state != .playing && state != .paused {
            state = .ready
        }
        updateVisuals()
    }

    // MARK: Inline playback

    @objc private func stageTapped() {
        switch state {
        case .playing:
            pauseInline()
            showControls(autoHide: false)
        case .paused:
            resumeInline()
        case .downloading:
            cancelDownload()
        case .unplayable:
            expandTapped()
        case .unavailable:
            break
        case .ready, .idle, .loadingPoster, .needsTapToLoad, .failed:
            startOrDownloadToPlay()
        }
    }

    @objc private func badgePressed(_ button: UIButton, event: UIEvent?) {
        // A rapid second release on the same button must not undo a just-started download.
        guard (event?.allTouches?.first?.tapCount ?? 1) <= 1 else { return }
        stageTapped()
    }

    @objc private func stageDoubleTapped() {
        // Only expand a local video. A double tap is not permission to fetch or cancel.
        if case .downloading = state { return }
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        expandTapped()
    }

    @objc private func togglePlayPauseTapped() {
        if state == .playing {
            pauseInline()
            showControls(autoHide: false)
        } else if state == .paused {
            resumeInline()
        }
    }

    @objc private func toggleMuteTapped() {
        guard let player else { return }
        player.isMuted.toggle()
        updateMuteGlyph()
        scheduleControlsAutoHide()
    }

    @objc private func expandTapped() {
        guard let ref else { return }
        let current = player?.currentTime()
        let validTime: CMTime? = {
            guard let current, current.isNumeric, CMTimeGetSeconds(current) > 0.25 else { return nil }
            return current
        }()
        pauseInline()
        onExpand?(fileURL, ref, validTime)
    }

    private func startOrDownloadToPlay() {
        if let url = fileURL, FileManager.default.fileExists(atPath: url.path) {
            beginInlinePlayback(url: url)
            return
        }
        guard let ref, let context, let path = ref.attachment.gatewayPath else { return }
        let name = ref.attachment.name
        if let cached = MediaLoader.shared.cachedFile(path: path, name: name, context: context) {
            fileURL = cached
            beginInlinePlayback(url: cached)
            return
        }
        // Cancel low-priority prefetch and download at high priority (up to 512 MB ceiling).
        posterTask?.cancel()
        posterTask = nil
        let pKey = FilePreviewPresenter.progressKey(path)
        state = .downloading(0)
        updateVisuals()
        progressToken = TransferProgressCenter.shared.observe(pKey) { [weak self] fraction in
            guard let self, let fraction else { return }
            self.state = .downloading(fraction)
            self.updateVisuals()
        }
        downloadTask = Task { [weak self] in
            do {
                let url = try await MediaLoader.shared.file(path: path, name: name, context: context, progressKey: pKey)
                guard let self, !Task.isCancelled, self.ref?.attachment.gatewayPath == path else { return }
                self.progressToken = nil
                self.fileURL = url
                self.downloadTask = nil
                // As on a cache hit, start playback before generating a poster.
                self.beginInlinePlayback(url: url)
                self.posterTask = Task { [weak self] in
                    let poster = await VideoThumbnails.shared.extract(from: url, path: path, context: context)
                    guard let self, !Task.isCancelled, self.ref?.attachment.gatewayPath == path else { return }
                    self.posterTask = nil
                    self.applyPoster(poster)
                    if !poster.meta.playable { self.expandTapped() }
                }
            } catch is CancellationError {
            } catch let error as MediaLoadError {
                guard let self, !Task.isCancelled, self.ref?.attachment.gatewayPath == path else { return }
                self.progressToken = nil
                self.downloadTask = nil
                switch error {
                case .forbidden: self.state = .unavailable("Video · your gateway keeps this file private")
                case .notFound: self.state = .unavailable("Video · not on your gateway")
                case .tooLarge: self.state = .unavailable("Video · larger than 512 MB")
                default: self.state = .failed
                }
                self.updateVisuals()
            } catch {
                guard let self, !Task.isCancelled, self.ref?.attachment.gatewayPath == path else { return }
                self.progressToken = nil
                self.downloadTask = nil
                self.state = .failed
                self.updateVisuals()
            }
        }
    }

    private func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        progressToken = nil
        state = fileURL != nil ? .ready : .needsTapToLoad
        updateVisuals()
    }

    private func beginInlinePlayback(url: URL) {
        VideoPlaybackCoordinator.shared.willPlay(self)
        #if !targetEnvironment(macCatalyst)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
        if player == nil {
            let item = AVPlayerItem(url: url)
            let p = AVPlayer(playerItem: item)
            p.actionAtItemEnd = .pause
            playerView.playerLayer.player = p
            player = p

            let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
            timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated { self?.updateTimeReadout(current: time) }
            }
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.playbackFinished() }
            }
        } else if let p = player, let duration = p.currentItem?.duration, duration.isNumeric {
            let cur = CMTimeGetSeconds(p.currentTime())
            let tot = CMTimeGetSeconds(duration)
            if tot > 0 && cur >= tot - 0.15 {
                p.seek(to: .zero)
            }
        }
        stageView.backgroundColor = .black
        playerView.isHidden = false
        player?.play()
        state = .playing
        updateMuteGlyph()
        updateVisuals()
        showControls(autoHide: true)
    }

    private func resumeInline() {
        guard let player else {
            if let fileURL { beginInlinePlayback(url: fileURL) }
            return
        }
        VideoPlaybackCoordinator.shared.willPlay(self)
        if let duration = player.currentItem?.duration, duration.isNumeric {
            let cur = CMTimeGetSeconds(player.currentTime())
            let tot = CMTimeGetSeconds(duration)
            if tot > 0 && cur >= tot - 0.15 {
                player.seek(to: .zero)
            }
        }
        player.play()
        state = .playing
        updateVisuals()
        showControls(autoHide: true)
    }

    func pauseInline() {
        guard state == .playing || player?.rate ?? 0 > 0 else { return }
        player?.pause()
        VideoPlaybackCoordinator.shared.didPause(self)
        if state == .playing {
            state = .paused
            updateVisuals()
        }
    }

    private func playbackFinished() {
        VideoPlaybackCoordinator.shared.didPause(self)
        state = .paused
        updateVisuals()
        showControls(autoHide: false)
    }

    private func teardownPlayer() {
        hideControlsWork?.cancel()
        hideControlsWork = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        playerView.playerLayer.player = nil
        playerView.isHidden = true
        controlsBar.isHidden = true
        playPauseButton.isHidden = true
        controlsBar.alpha = 0
        controlsVisible = false
        scrubber.value = 0
        VideoPlaybackCoordinator.shared.didPause(self)
    }

    // MARK: Scrubber & controls visibility

    @objc private func scrubberDown() {
        isScrubbing = true
        hideControlsWork?.cancel()
    }

    @objc private func scrubberChanged() {
        guard let player, let total = currentDurationSeconds(), total > 0 else { return }
        let target = Double(scrubber.value) * total
        timeLabel.text = "\(VideoThumbnails.formatDuration(target)) / \(VideoThumbnails.formatDuration(total))"
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    @objc private func scrubberUp() {
        isScrubbing = false
        if state == .playing { scheduleControlsAutoHide() }
    }

    private func currentDurationSeconds() -> Double? {
        if let d = player?.currentItem?.duration, d.isNumeric {
            let s = CMTimeGetSeconds(d)
            if s.isFinite && s > 0 { return s }
        }
        if let d = meta?.duration, d.isFinite && d > 0 { return d }
        return nil
    }

    private func updateTimeReadout(current: CMTime) {
        guard !isScrubbing else { return }
        let cur = max(0, CMTimeGetSeconds(current))
        guard cur.isFinite else { return }
        if let total = currentDurationSeconds(), total > 0 {
            scrubber.value = Float(min(1, max(0, cur / total)))
            timeLabel.text = "\(VideoThumbnails.formatDuration(cur)) / \(VideoThumbnails.formatDuration(total))"
        } else {
            timeLabel.text = VideoThumbnails.formatDuration(cur)
        }
    }

    private func updateMuteGlyph() {
        let muted = player?.isMuted ?? false
        let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        muteButton.setImage(UIImage(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill", withConfiguration: cfg), for: .normal)
        muteButton.accessibilityLabel = muted ? "Unmute" : "Mute"
    }

    @objc private func stageHovered(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            isHoveringStage = true
            if state == .playing || state == .paused {
                showControls(autoHide: false)
            } else {
                HQMotion.animate(HQMotion.micro) { self.playBadge.transform = CGAffineTransform(scaleX: 1.07, y: 1.07) }
            }
        case .ended, .cancelled:
            isHoveringStage = false
            HQMotion.animate(HQMotion.micro) { self.playBadge.transform = .identity }
            if state == .playing { scheduleControlsAutoHide() }
        default:
            break
        }
    }

    private func showControls(autoHide: Bool) {
        hideControlsWork?.cancel()
        controlsBar.isHidden = false
        controlsVisible = true
        HQMotion.animate(HQMotion.fade) { self.controlsBar.alpha = 1 }
        if autoHide && !isHoveringStage && !isScrubbing {
            scheduleControlsAutoHide()
        }
    }

    private func scheduleControlsAutoHide() {
        hideControlsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .playing, !HQAccessibility.voiceOver, !self.isHoveringStage, !self.isScrubbing else { return }
            self.controlsVisible = false
            HQMotion.animate(HQMotion.fade, changes: { self.controlsBar.alpha = 0 }, completion: { _ in
                if !self.controlsVisible { self.controlsBar.isHidden = true }
            })
        }
        hideControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    // MARK: Visual state

    private func updateVisuals() {
        let file = ref?.attachment.name ?? "Video"
        let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)

        switch state {
        case .loadingPoster:
            if posterView.image == nil { skeleton.appear() } else { skeleton.vanish(animated: false) }
            playBadge.isHidden = building
            playGlyph.isHidden = false
            playGlyph.image = UIImage(systemName: "play.fill")
            downloadRing.isHidden = true
            detailLabel.text = building ? "Preparing video…" : VideoThumbnails.detail(name: file, meta: meta)
        case .idle, .ready:
            skeleton.vanish(animated: posterView.image != nil)
            playBadge.isHidden = false
            playBadge.alpha = 1
            playGlyph.isHidden = false
            playGlyph.image = UIImage(systemName: "play.fill")
            downloadRing.isHidden = true
            detailLabel.text = VideoThumbnails.detail(name: file, meta: meta)
        case .needsTapToLoad:
            skeleton.vanish(animated: false)
            playBadge.isHidden = false
            playBadge.alpha = 1
            playGlyph.isHidden = false
            playGlyph.image = UIImage(systemName: "arrow.down")
            downloadRing.isHidden = true
            let base = MediaKinds.typeWord(file) ?? "Video"
            #if targetEnvironment(macCatalyst)
            detailLabel.text = "\(base) · Click to load"
            #else
            detailLabel.text = "\(base) · Tap to load"
            #endif
        case .downloading(let fraction):
            skeleton.vanish(animated: false)
            playBadge.isHidden = false
            playBadge.alpha = 1
            playGlyph.isHidden = false
            playGlyph.image = UIImage(systemName: "stop.fill", withConfiguration: cfg)
            downloadRing.isHidden = false
            downloadRing.progress = fraction
            let pct = Int((fraction * 100).rounded())
            detailLabel.text = pct > 0 ? "Downloading… \(pct)%" : "Downloading…"
        case .playing:
            skeleton.vanish(animated: false)
            playBadge.isHidden = true
            downloadRing.isHidden = true
            playPauseButton.setImage(UIImage(systemName: "pause.fill", withConfiguration: cfg), for: .normal)
            detailLabel.text = VideoThumbnails.detail(name: file, meta: meta)
        case .paused:
            skeleton.vanish(animated: false)
            playBadge.isHidden = false
            playBadge.alpha = 0.92
            playGlyph.isHidden = false
            playGlyph.image = UIImage(systemName: "play.fill")
            downloadRing.isHidden = true
            playPauseButton.setImage(UIImage(systemName: "play.fill", withConfiguration: cfg), for: .normal)
            detailLabel.text = VideoThumbnails.detail(name: file, meta: meta)
        case .unplayable:
            skeleton.vanish(animated: false)
            playBadge.isHidden = false
            playBadge.alpha = 1
            playGlyph.isHidden = false
            playGlyph.image = UIImage(systemName: "arrow.up.right.square")
            downloadRing.isHidden = true
            let base = VideoThumbnails.detail(name: file, meta: meta)
            #if targetEnvironment(macCatalyst)
            detailLabel.text = "\(base) · Click to open"
            #else
            detailLabel.text = "\(base) · Tap to open"
            #endif
        case .unavailable(let reason):
            skeleton.vanish(animated: false)
            playBadge.isHidden = true
            downloadRing.isHidden = true
            detailLabel.text = reason
        case .failed:
            skeleton.vanish(animated: false)
            playBadge.isHidden = false
            playBadge.alpha = 1
            playGlyph.isHidden = false
            playGlyph.image = UIImage(systemName: "arrow.clockwise")
            downloadRing.isHidden = true
            detailLabel.text = "Couldn’t load video · Retry"
        }

        // Duration pill shows when idle/ready and we know the duration (hidden while inline controls are active).
        let showDuration = (state == .ready || state == .idle) && (meta?.duration ?? 0) > 0
        if showDuration, let d = meta?.duration {
            durationLabel.text = VideoThumbnails.formatDuration(d)
            durationPill.isHidden = false
        } else {
            durationPill.isHidden = true
        }

        badgeButton.accessibilityLabel = switch state {
        case .downloading: "Cancel video download"
        case .needsTapToLoad: "Download and play video"
        case .unplayable: "Open video in player"
        case .failed: "Retry video"
        default: "Play video"
        }
        playPauseButton.isHidden = state != .playing && state != .paused
        playPauseButton.accessibilityLabel = state == .playing ? "Pause video" : "Play video"
        footerButton.accessibilityLabel = "Video, \(file), \(detailLabel.text ?? "")"
        setNeedsLayout()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let stageH = Self.stageHeight(forWidth: w)
        stageView.frame = CGRect(x: 0, y: 0, width: w, height: stageH)
        let sb = stageView.bounds
        backdropView.frame = sb
        backdropBlur.frame = sb
        posterView.frame = sb
        playerView.frame = sb
        skeleton.frame = sb

        let badgeSize: CGFloat = 54
        playBadge.bounds = CGRect(x: 0, y: 0, width: badgeSize, height: badgeSize)
        playBadge.layer.cornerRadius = badgeSize / 2
        playBadge.center = CGPoint(x: sb.midX, y: sb.midY)
        badgeButton.frame = playBadge.bounds
        let showsPlayTriangle = state == .loadingPoster || state == .idle || state == .ready || state == .paused
        let opticalX: CGFloat = showsPlayTriangle ? 1.5 : 0
        playGlyph.frame = playBadge.contentView.bounds.offsetBy(dx: opticalX, dy: 0)
        downloadRing.frame = CGRect(x: (badgeSize - 28) / 2, y: (badgeSize - 28) / 2, width: 28, height: 28)

        if !durationPill.isHidden {
            let textSize = durationLabel.sizeThatFits(CGSize(width: 120, height: 24))
            let pw = ceil(textSize.width) + 12
            let ph = ceil(textSize.height) + 6
            durationPill.frame = CGRect(x: sb.width - pw - 10, y: sb.height - ph - 10, width: pw, height: ph)
            durationLabel.frame = durationPill.bounds
        }

        pinBadge.frame = CGRect(x: sb.width - 30, y: 8, width: 22, height: 22)
        pinBadge.layer.cornerRadius = pinBadge.bounds.width / 2

        // Controls bar (44 pt tall at bottom of stage)
        let barH: CGFloat = 44
        controlsBar.frame = CGRect(x: 0, y: sb.height - barH, width: sb.width, height: barH)
        controlsGradient.frame = controlsBar.bounds

        let btnW: CGFloat = 32
        let btnH: CGFloat = 32
        let btnY = (barH - btnH) / 2 + 2
        playPauseButton.frame = CGRect(x: 0, y: controlsBar.frame.minY, width: barH, height: barH)
        expandStageButton.frame = CGRect(x: sb.width - btnW - 6, y: btnY, width: btnW, height: btnH)
        muteButton.frame = CGRect(x: expandStageButton.frame.minX - btnW - 2, y: btnY, width: btnW, height: btnH)

        let timeW: CGFloat = 68
        timeLabel.frame = CGRect(x: muteButton.frame.minX - timeW - 4, y: btnY, width: timeW, height: btnH)
        let scrubX = playPauseButton.frame.maxX + 4
        let scrubW = max(30, timeLabel.frame.minX - scrubX - 6)
        scrubber.frame = CGRect(x: scrubX, y: btnY, width: scrubW, height: btnH)

        // Footer
        let px = HQShape.pixel(traitCollection.displayScale)
        rule.frame = CGRect(x: 0, y: stageH, width: w, height: px)
        footerButton.frame = CGRect(x: 0, y: stageH, width: w, height: max(0, bounds.height - stageH))
        let fb = footerButton.bounds
        let iconSize: CGFloat = 20
        let openSize: CGFloat = 14
        let x = Self.padH + iconSize + 10
        let textW = max(0, fb.width - x - Self.padH - openSize - 8)
        let nameH = ceil(nameLabel.font.lineHeight)
        let detailH = ceil(detailLabel.font.lineHeight)
        nameLabel.frame = CGRect(x: x, y: Self.padV, width: textW, height: nameH)
        detailLabel.frame = CGRect(x: x, y: nameLabel.frame.maxY + 2, width: textW, height: detailH)
        glyph.frame = CGRect(x: Self.padH, y: (fb.height - iconSize) / 2, width: iconSize, height: iconSize)
        openGlyph.frame = CGRect(x: fb.width - Self.padH - openSize, y: (fb.height - openSize) / 2, width: openSize, height: openSize)
    }
}

extension VideoCardView: UIGestureRecognizerDelegate {
    /// Let the playback controls bar (scrubber & buttons) receive touches without the stage tap swallowing them.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let view = touch.view, view.isDescendant(of: playBadge) || view.isDescendant(of: playPauseButton) { return false }
        if !controlsBar.isHidden && controlsBar.alpha > 0.05 {
            let p = touch.location(in: controlsBar)
            if controlsBar.bounds.contains(p) { return false }
        }
        return true
    }
}
