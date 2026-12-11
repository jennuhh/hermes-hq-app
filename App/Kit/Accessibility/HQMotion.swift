// [a11y] One way to ask about motion and to animate (spec 3x-a11y §2.2). The rule is the web's
// (phone-transitions.ts:488-495, HermesUIChat.swift:105-110): under Reduce Motion nothing slides, scales, springs or
// glides. A thing that appears fades in over 0.2 s; a thing that moves is simply at its new place.

import SwiftUI
import UIKit

enum HQMotion {
    /// Reduce Motion (or the DEBUG `-HQA11yReduceMotion YES`). Safe from any thread.
    nonisolated static var reduced: Bool { HQAccessibility.reduceMotion }

    // [Mac AAA 2026-11-16] Feel list C27: the one scale of durations, shortest first. Every plain curve in the app uses
    // one of these five (a spring keeps its own, which is a feel, not a time); the fourteen literals found between
    // 0.06 and 0.35 s were moved to the nearest step, nothing else about what moves changed.
    //   hover 0.06  the pointer's fill coming and going
    //   quick 0.12  a thing that swaps in place, a press, a small fade (a place, a panel over the window)
    //   fade  0.2   a thing that shows or hides; also Reduce Motion's stand-in for anything that would move
    //   pane  0.22  an edge that travels a short way (the inspector, a list folding away, a bar sliding)
    //   move  0.3   a thing that crosses a larger distance or changes size a lot (a card, a drawer, a page band)
    nonisolated static let hover: TimeInterval = 0.06
    nonisolated static let fade: TimeInterval = 0.2

    /// [mac-feel] The shared scale for new motion: `quick` for a thing that swaps in place or fades (a place, a panel
    /// over the window), `pane` for an edge that travels (the inspector, a list folding away).
    nonisolated static let quick: TimeInterval = 0.12
    nonisolated static let micro: TimeInterval = 0.14
    nonisolated static let pane: TimeInterval = 0.22
    nonisolated static let move: TimeInterval = 0.3

    // [design-system] Perceptual anti-flicker hysteresis delays:
    //   loadingRevealDelay  0.35 s  wait before revealing a spinner so fast reads never flash
    //   activityShowDelay   0.75 s  wait before showing ambient "thinking/working" chrome
    //   activityExitDelay   0.50 s  hold briefly before tearing down activity chrome so back-to-back steps don't thrash
    nonisolated static let loadingRevealDelay: TimeInterval = 0.35
    nonisolated static let activityShowDelay: TimeInterval = 0.75
    nonisolated static let activityExitDelay: TimeInterval = 0.50

    /// [design-system] Named semantic spring physics presets so controls, pills, and panels share consistent feel.
    nonisolated enum Spring: CaseIterable, Sendable {
        case snappy
        case pill
        case sheet
        case gentle

        var response: Double {
            switch self {
            case .snappy: 0.28
            case .pill: 0.38
            case .sheet: 0.45
            case .gentle: 0.55
            }
        }

        var dampingFraction: Double {
            switch self {
            case .snappy: 0.86
            case .pill: 0.82
            case .sheet: 0.88
            case .gentle: 0.92
            }
        }

        /// SwiftUI spring animation (returns `nil` or a plain fade under Reduce Motion via `HQMotion.swiftUI`).
        func animation(fades: Bool = false) -> Animation? {
            HQMotion.swiftUI(.spring(response: response, dampingFraction: dampingFraction), fades: fades)
        }
    }

    /// Sand exponential ease-out (`cubic-bezier(0.2, 0, 0, 1)`): instant response, calm zero-bounce landing.
    static var sandCurve: UICubicTimingParameters {
        UICubicTimingParameters(controlPoint1: CGPoint(x: 0.2, y: 0), controlPoint2: CGPoint(x: 0, y: 1))
    }

    /// Sand crisp snap ease-out (`cubic-bezier(0.16, 1, 0.3, 1)`): for drawers, pills, and state morphs.
    static var sandSnap: UICubicTimingParameters {
        UICubicTimingParameters(controlPoint1: CGPoint(x: 0.16, y: 1), controlPoint2: CGPoint(x: 0.3, y: 1))
    }

    /// SwiftUI exponential ease-out matching Sand (`0.16, 1, 0.3, 1`), honoring Reduce Motion.
    nonisolated static func sandEase(_ duration: TimeInterval = pane, fades: Bool = false) -> Animation? {
        swiftUI(.timingCurve(0.16, 1, 0.3, 1, duration: duration), fades: fades)
    }

    /// Runs `changes` on Sand's exponential ease-out curve (`UIViewPropertyAnimator`); under Reduce Motion,
    /// settles immediately (or cross-fades `fading`).
    static func ease(_ duration: TimeInterval = pane, snap: Bool = true, fading: UIView? = nil,
                     changes: @escaping () -> Void, reduced reducedChanges: (() -> Void)? = nil,
                     completion: ((Bool) -> Void)? = nil) {
        guard !reduced else { return settle(fading: fading, changes: reducedChanges ?? changes, completion: completion) }
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: snap ? sandSnap : sandCurve)
        animator.isUserInteractionEnabled = true
        animator.addAnimations(changes)
        if let completion { animator.addCompletion { completion($0 == .end) } }
        animator.startAnimation()
    }

    /// [settings] Decorative loops (skeleton shimmer and pulse, idle heads) stop under Reduce Motion, while the
    /// phone saves power (Low Power Mode or heat, docs/spec/3x-settings.md §3), or when the app is occluded/away
    /// (`AppVisibility.shared.isOccludedOrAway`). Transitions, typing dots, spinners and voice surfaces keep asking
    /// `reduced`.
    static var decorativeStill: Bool { reduced || PowerState.shared.saving || AppVisibility.shared.isOccludedOrAway }

    /// Capped frame rate for slow decorative/status pulses, shimmers, working arcs, and glows on ProMotion displays
    /// so subtle opacity/gradient loops never hold an iPhone Pro panel at 120 Hz.
    nonisolated static let pulseFrameRate = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)

    /// Capped frame rate for smooth animations (animated bot heads, tab badge settling, warm glides) without 120 Hz.
    nonisolated static let smoothFrameRate = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)

    /// Frame rate for interactive scroll glides: 60 Hz when warm/saving (or unfocused on iOS), 120 Hz when active.
    /// On Mac Catalyst, scrolling an unfocused visible window with the trackpad is standard desktop behavior, so
    /// interactive motion stays at 120 Hz whenever not thermally throttled.
    static var interactiveFrameRate: CAFrameRateRange {
        #if targetEnvironment(macCatalyst)
        let cap = PowerState.shared.isWarmOrSaving
        #else
        let cap = PowerState.shared.isWarmOrSaving || AppVisibility.shared.isUnfocusedVisible
        #endif
        return cap ? smoothFrameRate : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    }

    /// Runs `changes` with the spring given; under Reduce Motion runs `reduced` (default: the same changes) at once,
    /// or in a 0.2 s cross-fade of `fading` when a view is given.
    static func spring(duration: TimeInterval = 0.4, damping: CGFloat = 0.82, velocity: CGFloat = 0, delay: TimeInterval = 0,
                       options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction],
                       fading: UIView? = nil, changes: @escaping () -> Void, reduced reducedChanges: (() -> Void)? = nil,
                       completion: ((Bool) -> Void)? = nil) {
        guard !reduced else { return settle(fading: fading, changes: reducedChanges ?? changes, completion: completion) }
        UIView.animate(withDuration: duration, delay: delay, usingSpringWithDamping: damping, initialSpringVelocity: velocity,
                       options: options, animations: changes, completion: completion)
    }

    /// The same for a plain curve.
    static func animate(_ duration: TimeInterval, delay: TimeInterval = 0,
                        options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction],
                        fading: UIView? = nil, changes: @escaping () -> Void, reduced reducedChanges: (() -> Void)? = nil,
                        completion: ((Bool) -> Void)? = nil) {
        guard !reduced else { return settle(fading: fading, changes: reducedChanges ?? changes, completion: completion) }
        UIView.animate(withDuration: duration, delay: delay, options: options, animations: changes, completion: completion)
    }

    private static func settle(fading: UIView?, changes: @escaping () -> Void, completion: ((Bool) -> Void)?) {
        if let fading {
            UIView.transition(with: fading, duration: fade, options: [.transitionCrossDissolve, .allowUserInteraction],
                              animations: { UIView.performWithoutAnimation(changes) }, completion: completion)
        } else {
            UIView.performWithoutAnimation(changes)
            completion?(true)
        }
    }

    /// SwiftUI: the animation to use for a change. `fades` says the change only shows or hides something (then it
    /// cross-fades in 0.2 s under Reduce Motion); anything that moves or resizes gets `nil` (at once).
    nonisolated static func swiftUI(_ animation: Animation?, fades: Bool = false) -> Animation? {
        guard reduced else { return animation }
        return fades ? .easeInOut(duration: fade) : nil
    }

    /// `withAnimation` that obeys the rule above.
    static func withAnimation<T>(_ animation: Animation? = .default, fades: Bool = false, _ body: () throws -> T) rethrows -> T {
        try SwiftUI.withAnimation(swiftUI(animation, fades: fades), body)
    }
}

extension AnyTransition {
    /// A transition that moves or scales, replaced by a plain fade under Reduce Motion.
    static func hqMotion(_ moving: AnyTransition) -> AnyTransition { HQMotion.reduced ? .opacity : moving }
}

extension UIView {
    /// [mac-feel] A short fade-in of the view's own, for a thing that is put on screen in one step (a panel presented
    /// without the system's transition, the composer's drawer). Drawn on the layer, so it plays where UIKit has view
    /// animations switched off (during key input), and the view itself is at full alpha from the start: nothing waits
    /// for the fade and nothing can be left half shown. Opacity only; nothing under Reduce Motion.
    func hqFadeIn(_ duration: TimeInterval = HQMotion.quick) {
        guard !HQMotion.reduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = layer.opacity
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "hqFade")
    }

    /// [mac-feel] The matching fade-out; `done` runs when it ends (at once under Reduce Motion). The view is left at
    /// alpha 0: for a view that is about to be dismissed or removed.
    func hqFadeOut(_ duration: TimeInterval = HQMotion.quick, then done: @escaping () -> Void) {
        guard !HQMotion.reduced else { alpha = 0; return done() }
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.toValue = 0
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(fade, forKey: "hqFade")
        UIView.performWithoutAnimation { alpha = 0 }
        CATransaction.commit()
    }

    /// Sand optical blur-dissolve state morph: cross-dissolves a button/icon/label state change with a subtle
    /// `0.86 → 1.0` optical settle on Sand's exponential ease-out curve. Under Reduce Motion, swaps immediately.
    func hqBlurMorph(_ duration: TimeInterval = 0.20, changes: @escaping () -> Void) {
        guard !HQMotion.reduced else {
            UIView.performWithoutAnimation(changes)
            return
        }
        let target: UIView = (self as? UIButton)?.imageView ?? self
        UIView.transition(with: self, duration: duration * 0.65,
                          options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                          animations: changes)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.84
        scale.toValue = 1.0
        scale.duration = duration
        scale.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.45
        fade.toValue = 1.0
        fade.duration = duration * 0.8
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = duration
        target.layer.add(group, forKey: "hqBlurMorph")
    }
}

/// Weak target proxy for `CADisplayLink` so display links never retain their owning view or controller and
/// automatically invalidate themselves if the owner deallocates.
final class HQDisplayLinkProxy: NSObject {
    private let onTick: @MainActor (CADisplayLink) -> Void

    init<Owner: AnyObject>(owner: Owner, _ handler: @escaping @MainActor (Owner, CADisplayLink) -> Void) {
        self.onTick = { [weak owner] link in
            guard let owner else { link.invalidate(); return }
            handler(owner, link)
        }
        super.init()
    }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated { onTick(link) }
    }
}

private struct HQAmbientMotionActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Subtree-scoped ambient motion flag (set `false` on off-screen tabs or hidden panels).
    var hqAmbientMotionActive: Bool {
        get { self[HQAmbientMotionActiveKey.self] }
        set { self[HQAmbientMotionActiveKey.self] = newValue }
    }
}

extension View {
    /// Marks whether ambient loops inside this subtree are allowed to run.
    func hqAmbientMotion(active: Bool) -> some View {
        environment(\.hqAmbientMotionActive, active)
    }
}
