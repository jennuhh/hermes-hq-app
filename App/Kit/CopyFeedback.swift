// A Copy button that says it worked: the app's one "Copied" toast (`HQToast.copied`) over the screen the button is
// on. Its title stays its own name (it used to read "Copied" for two seconds; owner 2026-12-05, Grok Bot design study:
// one "Copied" everywhere).

import UIKit

@MainActor enum CopyFeedback {
    /// The "Copied" toast over `button`'s screen. `title` is kept for callers (the button's name doesn't change).
    static func flash(_ button: UIButton, title: String = "Copy") {
        HQToast.copied(over: button)
    }
}
