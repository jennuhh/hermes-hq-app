// [battery] Unified visibility, frontmost-focus, and away/sleep state for Mac Catalyst and iOS.
//
// On iOS the system suspends a backgrounded app seconds after the user leaves it. On Mac Catalyst a window covered by
// another app, moved to another Space, hidden (⌘H), minimized, or left behind a locked/sleeping display never posts
// `UIApplication.didEnterBackgroundNotification`, and `UIApplication.shared.applicationState` even stays `.active`
// while another app is in front (ViewingBeat.swift, MacTrail.swift). Every animation, watchdog, poll, and WebView pool
// that only listened to `didEnterBackground` kept burning CPU, GPU, and radio all day.
//
// This coordinator merges AppKit's application/window occlusion, hide, and active notifications with NSWorkspace sleep,
// display-sleep, user-switch, and screen-lock notices into one observable state so all subsystems can throttle while
// unfocused and suspend completely while occluded, hidden, minimized, or away.

import Foundation
import Synchronization
import UIKit

@MainActor final class AppVisibility {
    static let shared = AppVisibility()
    nonisolated static let didChange = Notification.Name("hqn.appVisibility.changed")
    /// Lock-protected mirror of `shared.isOccludedOrAway` for nonisolated background queues (`LogUploader`, etc.).
    private nonisolated static let atomicOccluded = Mutex(false)
    nonisolated static var isOccludedOrAwayNow: Bool { atomicOccluded.withLock { $0 } }

    /// Test overrides (nil reads live system state).
    var visibleOverride: Bool? { didSet { if oldValue != visibleOverride { recompute() } } }
    var frontmostOverride: Bool? { didSet { if oldValue != frontmostOverride { recompute() } } }

    /// At least one app window is visibly on screen (not backgrounded, not fully occluded, not hidden via ⌘H, and user
    /// is at the computer — screen unlocked, displays awake, Mac awake, active console user).
    private(set) var isVisible: Bool = true
    /// The app is both visible and currently frontmost (`NSApplication.isActive` on Mac, `.active` on iOS).
    private(set) var isFrontmost: Bool = true
    /// Nobody is at the computer (screen locked, displays asleep, system sleeping, or switched to another user).
    private(set) var isUserAway: Bool = false

    /// Window is visible on screen (peeking beside/behind another app), but another app is currently frontmost.
    var isUnfocusedVisible: Bool { isVisible && !isFrontmost }
    /// App is hidden, fully occluded, minimized, backgrounded, or user is away (screen locked/asleep/system sleeping).
    var isOccludedOrAway: Bool { !isVisible }

    private var installed = false
    private var backgrounded = false
    private var appOccluded = false
    private var appHidden = false
    private var appActive = true
    private var screensAsleep = false
    private var systemSleeping = false
    private var screenLocked = false
    private var otherUser = false
    private var observers: [NSObjectProtocol] = []
    private var listeners: [UUID: @MainActor () -> Void] = [:]

    init() {}

    /// Lightweight O(1) subscription for high-frequency callers (`PowerPolls`) to avoid per-sleep NotificationCenter churn.
    @discardableResult
    func addListener(_ block: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = block
        return id
    }

    func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    /// Install UIKit + AppKit + NSWorkspace observers once at launch.
    func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default

        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.backgrounded = true
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.backgrounded = false
                self?.syncFromAppKit()
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.backgrounded = false
                #if !targetEnvironment(macCatalyst)
                self?.appActive = true
                #else
                self?.syncFromAppKit()
                #endif
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                #if !targetEnvironment(macCatalyst)
                self?.appActive = false
                #else
                self?.syncFromAppKit()
                #endif
                self?.recompute()
            }
        })

        #if targetEnvironment(macCatalyst)
        // AppKit application visibility & active notifications (via name, as HangWatch & ViewingBeat reach AppKit).
        observers.append(center.addObserver(forName: Notification.Name("NSApplicationDidChangeOcclusionStateNotification"), object: nil, queue: .main) { [weak self] note in
            let state = (note.object as? NSObject)?.value(forKey: "occlusionState") as? UInt ?? 2
            MainActor.assumeIsolated {
                self?.appOccluded = (state & 2) == 0
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: Notification.Name("NSApplicationDidHideNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appHidden = true
                self?.appActive = false
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: Notification.Name("NSApplicationDidUnhideNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appHidden = false
                self?.syncFromAppKit()
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: Notification.Name("NSApplicationDidResignActiveNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appActive = false
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: Notification.Name("NSApplicationDidBecomeActiveNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appActive = true
                self?.appHidden = false
                self?.syncFromAppKit()
                self?.recompute()
            }
        })
        observers.append(center.addObserver(forName: Notification.Name("NSWindowWillCloseNotification"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.syncFromAppKit()
                    self?.recompute()
                }
            }
        })

        // NSWorkspace sleep, screen-sleep, and fast-user-switching notifications.
        if let type = NSClassFromString("NSWorkspace") as? NSObject.Type,
           let workspace = type.value(forKey: "sharedWorkspace") as? NSObject,
           let wsCenter = workspace.value(forKey: "notificationCenter") as? NotificationCenter {
            let names = [
                "NSWorkspaceWillSleepNotification",
                "NSWorkspaceDidWakeNotification",
                "NSWorkspaceScreensDidSleepNotification",
                "NSWorkspaceScreensDidWakeNotification",
                "NSWorkspaceSessionDidResignActiveNotification",
                "NSWorkspaceSessionDidBecomeActiveNotification",
            ]
            for name in names {
                observers.append(wsCenter.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        switch name {
                        case "NSWorkspaceWillSleepNotification": self.systemSleeping = true
                        case "NSWorkspaceDidWakeNotification": self.systemSleeping = false
                        case "NSWorkspaceScreensDidSleepNotification": self.screensAsleep = true
                        case "NSWorkspaceScreensDidWakeNotification": self.screensAsleep = false
                        case "NSWorkspaceSessionDidResignActiveNotification": self.otherUser = true
                        case "NSWorkspaceSessionDidBecomeActiveNotification": self.otherUser = false
                        default: break
                        }
                        self.recompute()
                    }
                })
            }
        }

        // Screen lock / unlock distributed notifications.
        if let distributed = (NSClassFromString("NSDistributedNotificationCenter") as? NSObject.Type)?
            .value(forKey: "defaultCenter") as? NotificationCenter {
            for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
                observers.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.screenLocked = locked
                        self?.recompute()
                    }
                })
            }
        }
        syncFromAppKit()
        recompute()
        #endif
    }

    private func syncFromAppKit() {
        #if targetEnvironment(macCatalyst)
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject else { return }
        if let active = app.value(forKey: "isActive") as? Bool { appActive = active }
        if let hidden = app.value(forKey: "isHidden") as? Bool { appHidden = hidden }
        if let windows = app.value(forKey: "windows") as? [NSObject], !windows.isEmpty,
           let state = app.value(forKey: "occlusionState") as? UInt {
            appOccluded = (state & 2) == 0
        }
        #endif
    }

    private func recompute() {
        let away = screenLocked || screensAsleep || systemSleeping || otherUser
        let computedVisible = visibleOverride ?? (!backgrounded && !appHidden && !appOccluded && !away)
        let computedFrontmost = frontmostOverride ?? (computedVisible && appActive)
        let changed = (away != isUserAway) || (computedVisible != isVisible) || (computedFrontmost != isFrontmost)
        isUserAway = away
        isVisible = computedVisible
        isFrontmost = computedFrontmost
        if self === Self.shared { Self.atomicOccluded.withLock { $0 = !computedVisible } }
        guard changed else { return }
        AppLog.trace("mac", "visibility: visible=\(isVisible) front=\(isFrontmost) away=\(isUserAway) occ=\(appOccluded) hidden=\(appHidden)")
        for block in listeners.values { block() }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: Per-window & per-view checks

    /// True if `window` is visibly on screen (checks global visibility + on Mac, the backing `NSWindow`'s own
    /// `occlusionState` and `isMiniaturized`).
    static func isWindowVisible(_ window: UIWindow?) -> Bool {
        guard shared.isVisible, let window else { return false }
        #if targetEnvironment(macCatalyst)
        guard let nsWindow = backingNSWindow(for: window) else { return true }
        if (nsWindow.value(forKey: "isMiniaturized") as? Bool) == true { return false }
        if let state = nsWindow.value(forKey: "occlusionState") as? UInt, (state & 2) == 0 { return false }
        return true
        #else
        return !window.isHidden
        #endif
    }

    /// True if `view` is attached to a visible window and neither `view` nor any ancestor is hidden.
    static func isViewVisiblyOnScreen(_ view: UIView) -> Bool {
        guard shared.isVisible, let window = view.window, !view.isHidden else { return false }
        var cur = view.superview
        while let v = cur {
            if v.isHidden { return false }
            cur = v.superview
        }
        return isWindowVisible(window)
    }

    /// Observes global visibility changes AND (on Mac) per-window occlusion/miniaturization for `window`.
    static func observeWindow(_ window: UIWindow?, handler: @escaping @MainActor () -> Void) -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        tokens.append(center.addObserver(forName: didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        })
        #if targetEnvironment(macCatalyst)
        if let window, let nsWindow = backingNSWindow(for: window) {
            let names = [
                "NSWindowDidChangeOcclusionStateNotification",
                "NSWindowDidMiniaturizeNotification",
                "NSWindowDidDeminiaturizeNotification",
            ]
            for name in names {
                tokens.append(center.addObserver(forName: Notification.Name(name), object: nsWindow, queue: .main) { _ in
                    MainActor.assumeIsolated { handler() }
                })
            }
        }
        #endif
        return tokens
    }

    #if targetEnvironment(macCatalyst)
    private static var backingWindowCacheKey: UInt8 = 0
    private final class WeakNSWindowBox {
        weak var value: NSObject?
        init(_ value: NSObject) { self.value = value }
    }

    private static func backingNSWindow(for window: UIWindow) -> NSObject? {
        if let box = objc_getAssociatedObject(window, &backingWindowCacheKey) as? WeakNSWindowBox,
           let cached = box.value {
            return cached
        }
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return nil }
        let uiWindowsSel = NSSelectorFromString("uiWindows")
        guard let found = windows.first(where: {
            $0.responds(to: uiWindowsSel) && (($0.value(forKey: "uiWindows") as? [UIWindow])?.contains { $0 === window } ?? false)
        }) else { return nil }
        objc_setAssociatedObject(window, &backingWindowCacheKey, WeakNSWindowBox(found), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return found
    }
    #endif
}
