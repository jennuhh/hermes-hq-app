// [cmd-hold] Owner 2026-12-05 (Grok Bot design study, step 4): hold ⌘ to see the numbers. With ⌘ held on its own for
// a moment in the main window (it has the keyboard, no field has the caret, nothing is over it), each sidebar place
// that ⌘1…⌘9 picks today shows its number in a small badge (`MacSidebar`); letting go of ⌘, or pressing any other key,
// takes them away. ⌘1…⌘9 themselves are unchanged (View's items, `KeyCommands.viewItems`).
//
// The main window's `sendEvent` hands every key press here (`MeteredWindow`): a modifier pressed alone arrives as a
// press of its own (left or right GUI), which the menu bar's key commands never see.

import UIKit

#if targetEnvironment(macCatalyst)
@MainActor enum MacCommandHold {
    /// Posted when the badges come or go; read `showing`.
    static let changed = Notification.Name("hq.mac.commandHold")
    /// How long ⌘ is held alone before the numbers show (a quick ⌘K never flashes them).
    static let delay: TimeInterval = 0.4
    private(set) static var showing = false
    private static var pending: DispatchWorkItem?
    private static var watching = false

    /// From the main window's `sendEvent`.
    static func event(_ event: UIEvent, in window: UIWindow) {
        guard let presses = (event as? UIPressesEvent)?.allPresses, !presses.isEmpty else { return }
        for press in presses {
            guard let key = press.key else { continue }
            let command = isCommandKey(key.keyCode)
            switch press.phase {
            case .began:
                if command, onlyCommand(key.modifierFlags), allowed(in: window) { arm() } else { cancel() }
            case .ended, .cancelled:
                if command { cancel() }
            default:
                break
            }
        }
    }

    static func isCommandKey(_ code: UIKeyboardHIDUsage) -> Bool { code == .keyboardLeftGUI || code == .keyboardRightGUI }

    /// ⌘ and nothing else held (Caps Lock and the Fn key don't count).
    static func onlyCommand(_ flags: UIKeyModifierFlags) -> Bool {
        flags.intersection([.shift, .control, .alternate]).isEmpty
    }

    /// The main window has the keyboard, nothing is over it, and no field takes typing.
    private static func allowed(in window: UIWindow) -> Bool {
        guard window.isKeyWindow, let root = KeyCommands.root, root.view.window === window,
              KeyCommands.presented(root) == nil, KeyCommands.settingsInFront == nil else { return false }
        return !KeyCommands.typing(root)
    }

    private static func arm() {
        watchOnce()
        pending?.cancel()
        let work = DispatchWorkItem { set(true) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// ⌘ let go, another key, a tab picked, the app or window losing the keyboard: the numbers go.
    static func cancel() {
        pending?.cancel()
        pending = nil
        set(false)
    }

    private static func set(_ show: Bool) {
        guard show != showing else { return }
        showing = show
        if show { AppLog.trace("keys", "command held: tab numbers on") }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static func watchOnce() {
        guard !watching else { return }
        watching = true
        for name in [UIApplication.willResignActiveNotification, UIWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cancel() }
            }
        }
    }
}

/// The number on a sidebar place while ⌘ is held: a small pill in the theme's ink, the page's colour for the digit.
final class MacCommandNumberBadge: UILabel {
    init(number: Int) {
        super.init(frame: .zero)
        text = String(number)
        font = HQFont.face(ofSize: dp(11), weight: .semibold)
        textAlignment = .center
        textColor = HQPalette.page
        backgroundColor = HQPalette.label.withAlphaComponent(0.80)   // the ink, a touch soft
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false   // the row's tooltip and View's menu already name the key
        alpha = 0
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize {
        let line = ceil(font.lineHeight) + 2 * dp(HQSpace.s1)
        let width = ceil(super.intrinsicContentSize.width) + 2 * dp(HQSpace.s4)
        return CGSize(width: max(line, width), height: line)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    /// Fades in or out over HQMotion.quick (at once under Reduce Motion).
    func show(_ on: Bool) {
        guard on != (alpha > 0 && !isHidden) else { return }
        if on {
            isHidden = false
            alpha = 1
            hqFadeIn(HQMotion.quick)
        } else {
            hqFadeOut(HQMotion.quick) { [weak self] in
                guard let self, self.alpha == 0 else { return }
                self.isHidden = true
            }
        }
    }
}
#endif
