// [skeleton] Owner 2026-12-05 (Grok Bot design study, step 2): one loading placeholder for the whole app. Before it
// there were six skeleton types (Pages, More, Capabilities, Bots, the Menus sheets, the page card), three shimmers
// (the chat's, a rendering image's, a page card's) and two pulses, each with its own fill, corner and timing, and four
// copies of "show the skeleton after a moment". Now:
//   - one fill (the theme's Fill 3) and one bar corner (`HQRadius.chip`);
//   - one shine: a soft light that crosses every placeholder left to right on one clock, so all of them on screen
//     shine together, as Grok Bot's do. It stops under Reduce Motion and while the phone saves power
//     (`HQMotion.decorativeStill`), and starts again when saving ends;
//   - one delayed show (`HQDelayedShow`): a quick read never flashes its placeholder.
// Each page keeps its own row shapes; only the pieces they are drawn with are shared.
//
// UIKit: `HQSkeletonView` (bars added with `addBar`, placed by the owner or a subclass's `layoutBars`).
// SwiftUI: `HQSkeletonBar`, `HQSkeletonCircle`, and `.hqSkeletonShine()` on the rows' container.

import SwiftUI
import UIKit

enum HQSkeleton {
    /// A text line's corner.
    static let radius: CGFloat = HQRadius.chip
    /// A larger block's corner (a picture, a chart).
    static let blockRadius: CGFloat = HQRadius.control
    /// The bars' fill: the theme's Fill 3 (it follows the skin).
    static var fill: UIColor { HQPalette.fill3 }
    /// The light that crosses the bars: strong on the light look's grey, faint on the dark one's.
    static let shine = UIColor { @Sendable traits in
        UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.08 : 0.56)
    }
    /// One pass of the light, in seconds. Every placeholder is at the same point of it.
    nonisolated static let period: CFTimeInterval = 2
    /// The light's width, as a share of the placeholder's.
    nonisolated static let band: CGFloat = 0.4

    /// Where the pass is now, 0…1 (the same for every placeholder: they shine together).
    nonisolated static func phase(at time: CFTimeInterval = CACurrentMediaTime()) -> CGFloat {
        CGFloat(fmod(time, period) / period)
    }

    /// The light's leading edge at `phase`, as a share of the width: off the leading side at 0, off the trailing side
    /// at 1.
    nonisolated static func lead(at phase: CGFloat) -> CGFloat { -band + phase * (1 + band) }

    /// Whether a loop may run on `view` now: not decoration-still, the app on show, the view in a window and drawn.
    @MainActor static func mayShine(_ view: UIView) -> Bool {
        !HQMotion.decorativeStill && AppVisibility.shared.isVisible && view.window != nil && !view.isHidden && view.alpha > 0.01
    }

    /// Runs (or stops) the light on `light`, a horizontal gradient the size of the placeholder, lined up with every
    /// other placeholder's light. Adding it again while it runs changes nothing.
    @MainActor static func shine(_ light: CAGradientLayer, on: Bool) {
        guard on else { light.removeAnimation(forKey: key); return }
        guard light.animation(forKey: key) == nil else { return }
        let from = lead(at: 0), to = lead(at: 1)
        let move = CABasicAnimation(keyPath: "locations")   // motion-ok: decorative, stopped under decorativeStill (mayShine)
        move.fromValue = [from, from + band / 2, from + band].map { NSNumber(value: Double($0)) }
        move.toValue = [to, to + band / 2, to + band].map { NSNumber(value: Double($0)) }
        move.duration = period
        move.repeatCount = .infinity
        move.timeOffset = fmod(CACurrentMediaTime(), period)   // in step with the clock, not with when it was added
        move.isRemovedOnCompletion = false
        move.preferredFrameRateRange = HQMotion.pulseFrameRate
        light.add(move, forKey: key)
    }

    /// The light's colours over a placeholder (clear, the shine, clear), resolved for `traits`.
    @MainActor static func shineColors(_ traits: UITraitCollection, shine: UIColor = HQSkeleton.shine) -> [CGColor] {
        let lit = shine.resolvedColor(with: traits)
        return [lit.withAlphaComponent(0).cgColor, lit.cgColor, lit.withAlphaComponent(0).cgColor]
    }

    private static let key = "hq.skeleton.shine"
}

// MARK: - UIKit

/// A placeholder of bars with the one fill and the one light. The owner adds bars (`addBar`, `addCircle`) and places
/// them, in its own layout followed by `setNeedsLayout()` here, or in a subclass's `layoutBars()`.
class HQSkeletonView: UIView {
    private(set) var bars: [UIView] = []
    private var circles: Set<ObjectIdentifier> = []
    private let barHost = UIView()
    private let light = CAGradientLayer()
    private let lightMask = CALayer()
    private var observers: [NSObjectProtocol] = []

    /// The colour behind the bars when it is not the app's page (a page's own background on its card): the bars and
    /// the light take a black or white ink that reads on it. Nil: the theme's fill.
    var over: UIColor? { didSet { tone() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        barHost.isUserInteractionEnabled = false
        addSubview(barHost)
        light.startPoint = CGPoint(x: 0, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 0.5)
        light.locations = [0, 0, 0]
        light.mask = lightMask
        layer.addSublayer(light)   // over the bars
        tone()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: HQSkeletonView, _) in view.tone() }
        // [settings] Saving power stops the light; it starts again when saving ends (3x-settings §3). [battery] And
        // while the app (the Mac's window) is out of sight.
        for name in [PowerState.changed, AppVisibility.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncShine() }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// A bar (a line of text, a block): placed by the owner.
    @discardableResult
    func addBar(radius: CGFloat = HQSkeleton.radius) -> UIView {
        let bar = UIView()
        bar.layer.cornerRadius = radius
        bar.layer.cornerCurve = .continuous
        bar.backgroundColor = barColor
        barHost.addSubview(bar)
        bars.append(bar)
        return bar
    }

    /// A circle (a face): fully round whatever its size.
    @discardableResult
    func addCircle() -> UIView {
        let bar = addBar(radius: 0)
        circles.insert(ObjectIdentifier(bar))
        return bar
    }

    /// Whether the light is running (tests).
    var isShining: Bool { light.animation(forKey: "hq.skeleton.shine") != nil }

    /// Subclasses place their bars here.
    func layoutBars() {}

    override func layoutSubviews() {
        super.layoutSubviews()
        barHost.frame = bounds
        layoutBars()
        for bar in bars where circles.contains(ObjectIdentifier(bar)) { bar.layer.cornerRadius = min(bar.bounds.width, bar.bounds.height) / 2 }
        // The light shows only on the bars.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.frame = bounds
        lightMask.frame = bounds
        lightMask.sublayers = nil
        for bar in bars where !bar.isHidden {
            let piece = CALayer()
            piece.frame = bar.frame
            piece.cornerRadius = bar.layer.cornerRadius
            piece.cornerCurve = .continuous
            piece.backgroundColor = UIColor.black.cgColor
            lightMask.addSublayer(piece)
        }
        CATransaction.commit()
        syncShine()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncShine()
    }

    override var isHidden: Bool { didSet { if isHidden != oldValue { syncShine() } } }

    /// Starts or stops the light for what is true now (shown, in a window, not decoration-still).
    func syncShine() {
        HQSkeleton.shine(light, on: HQSkeleton.mayShine(self) && bounds.width > 0)
    }

    private var barColor: UIColor {
        guard let over else { return HQSkeleton.fill }
        var white: CGFloat = traitCollection.userInterfaceStyle == .dark ? 0 : 1
        over.resolvedColor(with: traitCollection).getWhite(&white, alpha: nil)
        return white > 0.5 ? UIColor(white: 0, alpha: 0.06) : UIColor(white: 1, alpha: 0.08)
    }

    private func tone() {
        let color = barColor
        for bar in bars { bar.backgroundColor = color }
        var shine = HQSkeleton.shine
        if let over {
            var white: CGFloat = 1
            over.resolvedColor(with: traitCollection).getWhite(&white, alpha: nil)
            shine = white > 0.5 ? UIColor(white: 0, alpha: 0.04) : UIColor(white: 1, alpha: 0.08)
        }
        light.colors = HQSkeleton.shineColors(traitCollection, shine: shine)
    }
}

// MARK: - SwiftUI

/// A placeholder bar: one line of text, or a block with `radius` `HQSkeleton.blockRadius`. A nil `width` fills.
struct HQSkeletonBar: View {
    var width: CGFloat?
    var height: CGFloat
    var radius: CGFloat = HQSkeleton.radius

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.hqFill3)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

/// A placeholder circle (a face).
struct HQSkeletonCircle: View {
    var size: CGFloat

    var body: some View {
        Circle().fill(Color.hqFill3).frame(width: size, height: size)
    }
}

extension View {
    /// The one light across this placeholder's bars, on the app's one clock (`HQSkeleton`). Put it on the rows'
    /// container: the light crosses the container, drawn only where its bars are. Hidden from VoiceOver.
    func hqSkeletonShine() -> some View { modifier(HQSkeletonShine()) }
}

private struct HQSkeletonShine: ViewModifier {
    @State private var still = HQMotion.decorativeStill

    func body(content: Content) -> some View {
        content
            .overlay {
                if !still {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in   // the pulse frame rate (HQMotion.pulseFrameRate)
                        GeometryReader { geo in
                            let width = geo.size.width, band = width * HQSkeleton.band
                            LinearGradient(colors: [Color(uiColor: HQSkeleton.shine).opacity(0), Color(uiColor: HQSkeleton.shine),
                                                    Color(uiColor: HQSkeleton.shine).opacity(0)],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: band, height: geo.size.height)
                                .offset(x: HQSkeleton.lead(at: HQSkeleton.phase()) * width)
                        }
                    }
                    .mask { content }
                    .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
            .onReceive(NotificationCenter.default.publisher(for: PowerState.changed)) { _ in still = HQMotion.decorativeStill }
    }
}

// MARK: - Delayed show

/// "Nothing for a moment, then the placeholder": a read that answers before `delay` never flashes one. While the
/// caller is `waiting` the clock runs once; when it runs out the thing shows (`isShown`) and `onShow` runs. Waiting
/// ending resets it, so the next wait starts over. Also the "slow after 15 s" clocks (`SlowLoadClock`, the Bots list).
@MainActor
final class HQDelayedShow {
    let delay: TimeInterval
    /// Shown: the clock ran out while waiting.
    private(set) var isShown = false
    /// Runs when it shows.
    var onShow: (() -> Void)?
    /// Asked when the clock runs out: false leaves it unshown (the wait ended without anyone saying so).
    var stillWaiting: (() -> Bool)?
    private var timer: Timer?

    init(after delay: TimeInterval, while stillWaiting: (() -> Bool)? = nil, onShow: (() -> Void)? = nil) {
        self.delay = delay
        self.stillWaiting = stillWaiting
        self.onShow = onShow
    }

    /// The clock is running.
    var isArmed: Bool { timer != nil }

    /// Call on every redraw: arms once while `waiting`; otherwise resets.
    func update(waiting: Bool) {
        if waiting { arm() } else { reset() }
    }

    /// Starts the clock unless it runs or has shown.
    func arm() {
        guard timer == nil, !isShown else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops the clock and takes the shown state away (Try Again starts the wait over).
    func reset() {
        timer?.invalidate()
        timer = nil
        isShown = false
    }

    private func fire() {
        timer = nil
        guard stillWaiting?() ?? true else { return }
        isShown = true
        onShow?()
    }

    isolated deinit { timer?.invalidate() }
}
