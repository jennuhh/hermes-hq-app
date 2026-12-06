// [mac-tasks-window] Pure layout and initial-frame rules for the standalone Mac Tasks window.

import CoreGraphics

nonisolated enum TasksWindowLayout {
    /// Default window size in screen points (wide enough for the Tasks sidebar + list, or list + detail side-by-side).
    static let defaultSize = CGSize(width: 1040, height: 720)
    /// Smallest size the window can be resized to (UIKit points, compact enough to park beside a chat).
    static let minimumSize = CGSize(width: MacIdiom.pt(520), height: MacIdiom.pt(500))
    /// Smallest valid saved frame (screen points) accepted from UserDefaults.
    static let minimumSavedSize = CGSize(width: 360, height: 320)

    /// Minimum total window width (UIKit points) where list and open task/goal detail sit side-by-side.
    static let splitThreshold: CGFloat = MacIdiom.pt(760)
    static let defaultListWidth: CGFloat = MacIdiom.pt(420)
    static let minListWidth: CGFloat = MacIdiom.pt(340)
    static let maxListWidth: CGFloat = MacIdiom.pt(640)
    static let minDetailWidth: CGFloat = MacIdiom.pt(360)

    struct Panes: Equatable {
        var listFrame: CGRect
        var detailFrame: CGRect
        var dividerX: CGFloat?
        var showsList: Bool
        var showsDetail: Bool
        var isSplit: Bool
    }

    /// Computes where the Tasks window should open (screen points): the saved frame if valid, else offset from
    /// `main`, else centred in `visible`, always fitted inside `visible`.
    static func initialFrame(saved: String?, main: CGRect?, visible: CGRect?) -> CGRect? {
        if let kept = WindowFit.decode(saved, minimum: minimumSavedSize) {
            return WindowFit.inside(kept, visible: visible)
        }
        if let main, !main.isEmpty {
            let asked = CGRect(x: main.minX + 48, y: main.minY + 36, width: defaultSize.width, height: defaultSize.height)
            return WindowFit.inside(asked, visible: visible)
        }
        if let visible, !visible.isEmpty {
            let asked = CGRect(
                x: (visible.midX - defaultSize.width / 2).rounded(),
                y: (visible.midY - defaultSize.height / 2).rounded(),
                width: defaultSize.width,
                height: defaultSize.height
            )
            return WindowFit.inside(asked, visible: visible)
        }
        return nil
    }

    /// Clamps the user's preferred list column width so neither the list nor the detail pane is crushed.
    static func clampedListWidth(_ wanted: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let maxFit = max(minListWidth, min(maxListWidth, totalWidth - minDetailWidth))
        return min(max(wanted, minListWidth), maxFit).rounded()
    }

    /// Computes pane frames for the Tasks window given its current `bounds` and whether a task/goal detail is open.
    static func panes(
        bounds: CGRect,
        hasDetail: Bool,
        wantedListWidth: CGFloat,
        rtl: Bool = false,
        scale: CGFloat = 2
    ) -> Panes {
        guard hasDetail else {
            return Panes(
                listFrame: bounds,
                detailFrame: .zero,
                dividerX: nil,
                showsList: true,
                showsDetail: false,
                isSplit: false
            )
        }
        guard bounds.width >= splitThreshold else {
            return Panes(
                listFrame: bounds,
                detailFrame: bounds,
                dividerX: nil,
                showsList: false,
                showsDetail: true,
                isSplit: false
            )
        }
        let pixel = 1 / max(scale, 1)
        let listWidth = clampedListWidth(wantedListWidth, totalWidth: bounds.width)
        let detailWidth = max(0, bounds.width - listWidth - pixel)
        if rtl {
            let detailFrame = CGRect(x: bounds.minX, y: bounds.minY, width: detailWidth, height: bounds.height)
            let listFrame = CGRect(x: bounds.minX + detailWidth + pixel, y: bounds.minY, width: listWidth, height: bounds.height)
            return Panes(
                listFrame: listFrame,
                detailFrame: detailFrame,
                dividerX: bounds.minX + detailWidth,
                showsList: true,
                showsDetail: true,
                isSplit: true
            )
        } else {
            let listFrame = CGRect(x: bounds.minX, y: bounds.minY, width: listWidth, height: bounds.height)
            let detailFrame = CGRect(x: bounds.minX + listWidth + pixel, y: bounds.minY, width: detailWidth, height: bounds.height)
            return Panes(
                listFrame: listFrame,
                detailFrame: detailFrame,
                dividerX: bounds.minX + listWidth,
                showsList: true,
                showsDetail: true,
                isSplit: true
            )
        }
    }
}
