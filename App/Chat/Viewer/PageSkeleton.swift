import UIKit

/// A page that hasn't drawn yet, as the shape of a page: a title bar, a few lines, a block. Shown where the page
/// will be (the chat's page card, the opened page) in place of a spinner or a grey glyph, so the wait reads as
/// "your page is coming" and the page arriving changes less of what is on screen. The one placeholder (`HQSkeleton`):
/// its light crosses the bars in step with every other placeholder; with Reduce Motion they hold still. It shows only
/// after a short wait (`appear`), so a page that draws at once never flashes it. Owner 2026-11-17 (Grok Bot's page
/// card does this).
final class PageSkeletonView: HQSkeletonView {
    private lazy var delayed = HQDelayedShow(after: 0.18, onShow: { [weak self] in self?.reveal() })
    /// Bars and gaps scaled to the room: a card's picture area is small, an opened page is large.
    var compact = true { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        alpha = 0
        for _ in 0..<6 { addBar() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutBars() {
        let k: CGFloat = compact ? 1 : 1.5
        let side: CGFloat = compact ? 16 : max(24, min(48, bounds.width * 0.06))
        let room = bounds.width - 2 * side
        var y: CGFloat = compact ? 16 : 28
        // A title, two lines, a block (the chart or table most pages lead with), a line.
        let line = HQSkeleton.radius, block = HQSkeleton.blockRadius
        let rows: [(width: CGFloat, height: CGFloat, gap: CGFloat, radius: CGFloat)] = [
            (0.46, 16 * k, 12 * k, line), (0.82, 9 * k, 7 * k, line), (0.64, 9 * k, 14 * k, line),
            (1.0, max(40, min(bounds.height * 0.42, 220 * k)), 12 * k, block), (0.72, 9 * k, 7 * k, line), (0.38, 9 * k, 0, line),
        ]
        for (bar, row) in zip(bars, rows) {
            bar.frame = CGRect(x: side, y: y, width: (room * row.width).rounded(), height: row.height)
            bar.layer.cornerRadius = row.radius
            bar.isHidden = bar.frame.maxY > bounds.height - dp(8)
            y = bar.frame.maxY + row.gap
        }
    }

    /// Shows after `delay` (a page that draws before then never shows it).
    func appear(after delay: TimeInterval = 0.18) {
        if delay != delayed.delay { delayed = HQDelayedShow(after: delay, onShow: { [weak self] in self?.reveal() }) }
        delayed.reset()
        delayed.arm()
    }

    private func reveal() {
        isHidden = false
        UIView.animate(withDuration: HQMotion.quick) { self.alpha = 1 }   // motion-ok: a fade
        syncShine()
    }

    /// Gone (faded, or at once).
    func vanish(animated: Bool = true) {
        delayed.reset()
        guard alpha > 0 else { isHidden = true; return }
        guard animated else { alpha = 0; isHidden = true; return }
        UIView.animate(withDuration: HQMotion.quick, animations: { self.alpha = 0 }) { _ in   // motion-ok: a fade
            if !self.delayed.isArmed { self.isHidden = true }
        }
    }
}
