// desktoplook2: grouped lists in the Desktop Look (phone-ui-desktop.css:139-155): a group of rows is a flat 4 pt
// outlined box on the page ([portal] 15 pt in Portal, the desktop's settings card: `DesktopRows.groupRadius`, and its
// fill with no line round it: `HQPalette.groupStroke`), not a filled iOS card. One mechanism for the app's own UIKit lists and SwiftUI's List /
// Form (whose sections cannot be reshaped from outside): the rows draw no card (clear background, the press as the
// desktop's inset box) and one stroke per section is laid over the list, following its items' frames as it scrolls.
// Public API only (layout attributes, cell background configurations, KVO on the scroll view). Nothing here is
// attached with the look off, and turning the look off takes it away again.

import ObjectiveC
import SwiftUI
import UIKit

@MainActor final class DesktopListOutliner: NSObject {
    private weak var list: UICollectionView?
    private let stroke = CAShapeLayer()
    private var watches: [NSKeyValueObservation] = []
    private var scheduled = false
    private var lastStrokeBoxes: [CGRect] = []
    private var lastStrokeContentSize: CGSize = .zero
    private var lastStrokeColor: CGColor?
    private var lastRadius: CGFloat?

    // More and Settings use UIKit lists. On the OpenClaw side their outlines and
    // pressed rows follow the same card corners and neutral hairline as OCPage.
    private static var openClaw: Bool { !DeviceWord.isMac && Theme.shared.state.side == .openClaw }
    static var cardRadius: CGFloat { openClaw ? OCLook.radius(.card) : DesktopRows.groupRadius }
    /// SwiftUI's cells: their rows are drawn by SwiftUI, only their background is ours to clear.
    private let foreign: Bool
    /// Which sections are boxed (a page mixing a chip strip with grouped rows boxes only the rows).
    var boxes: (Int) -> Bool = { _ in true }
    private static let key = malloc(1)!

    private init(list: UICollectionView) {
        self.list = list
        // A UIKit diffable data source lives in UIKit's bundle too, so a list the app drives through its delegate is ours.
        foreign = Bundle(for: type(of: list)) != .main && !(list.dataSource.map { Bundle(for: type(of: $0)) == .main } ?? false)
            && !(list.delegate.map { Bundle(for: type(of: $0)) == .main } ?? false)
        super.init()
        stroke.name = "hq.desktop.outline"
        stroke.fillColor = nil
        stroke.lineWidth = HQShape.hairline
        stroke.zPosition = 50
        stroke.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()]
        list.layer.addSublayer(stroke)
        watches = [
            list.observe(\.contentSize, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.schedule() } },
            list.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.schedule() } },
            list.observe(\.bounds, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.schedule() } },
        ]
        update()
    }

    /// Attaches (once) to a list while the look is on.
    @discardableResult static func attach(to list: UICollectionView) -> DesktopListOutliner? {
        guard Theme.isDesktop else { return nil }
        if let existing = objc_getAssociatedObject(list, key) as? DesktopListOutliner { existing.schedule(); return existing }
        let outliner = DesktopListOutliner(list: list)
        objc_setAssociatedObject(list, key, outliner, .OBJC_ASSOCIATION_RETAIN)
        return outliner
    }

    /// Every list in the window after a theme change: lists whose outliner is attached redraw or go away.
    static func refreshAll(in root: UIView) {
        if let list = root as? UICollectionView, let outliner = objc_getAssociatedObject(list, key) as? DesktopListOutliner {
            outliner.update()
        }
        if let table = root as? UITableView { DesktopTableOutliner.refresh(table) }
        for child in root.subviews { refreshAll(in: child) }
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduled = false
                self?.update()
            }
        }
    }

    private func detach() {
        guard let list else { return }
        stroke.removeFromSuperlayer()
        watches.removeAll()
        if foreign { for cell in list.visibleCells { cell.setNeedsUpdateConfiguration() } }
        objc_setAssociatedObject(list, Self.key, nil, .OBJC_ASSOCIATION_RETAIN)
    }

    func update() {
        guard let list else { return }
        guard Theme.isDesktop else { detach(); return }
        // First, so a row SwiftUI drew clear is known bare before the boxes are drawn (after, its first pass boxed it).
        if foreign { clearCards(in: list) }
        #if !targetEnvironment(macCatalyst)
        // [press-corners] The app's own lists too (More, Tasks, Jobs…): their rows clip to the outline's corners.
        if !foreign {
            for cell in list.visibleCells { DesktopCardCorners.fitLater(cell, bare: (cell as? UICollectionViewListCell)?.hqBareRow ?? false) }
        }
        #endif
        let visible = list.bounds.insetBy(dx: 0, dy: -dp(400))
        var strokeBoxes: [CGRect] = []
        let layout = list.collectionViewLayout
        let sectionCount = list.numberOfSections
        strokeBoxes.reserveCapacity(sectionCount)
        for section in 0..<sectionCount {
            let count = list.numberOfItems(inSection: section)
            guard count > 0, boxes(section),
                  let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: section)),
                  let last = layout.layoutAttributesForItem(at: IndexPath(item: count - 1, section: section)) else { continue }
            var box = first.frame.union(last.frame)
            guard box.intersects(visible), box.height > 1 else { continue }
            if Self.isBare(section: section, in: list, count: count) { continue }
            box = box.insetBy(dx: 0.5, dy: 0.5)
            strokeBoxes.append(box)
        }
        let contentSize = list.contentSize
        let radius = Self.cardRadius
        let ink = Self.openClaw ? HQPalette.label.withAlphaComponent(HQAlpha.border) : HQPalette.groupStroke
        let color = ink.resolvedColor(with: list.traitCollection).cgColor
        if strokeBoxes != lastStrokeBoxes || contentSize != lastStrokeContentSize || radius != lastRadius {
            lastRadius = radius
            lastStrokeBoxes = strokeBoxes
            lastStrokeContentSize = contentSize
            let path = UIBezierPath()
            for box in strokeBoxes {
                path.append(UIBezierPath(roundedRect: box, cornerRadius: radius))
            }
            stroke.frame = CGRect(origin: .zero, size: contentSize)
            stroke.path = path.cgPath
        }
        if lastStrokeColor != color {
            lastStrokeColor = color
            stroke.strokeColor = color
        }
        #if DEBUG
        // [press-corners] UI tests (`-HQDebugDesktopPress YES`): each boxed section's first and last row drawn pressed,
        // so a screenshot shows the press box against the outline's corners.
        if UserDefaults.standard.bool(forKey: "HQDebugDesktopPress") {
            for section in 0..<list.numberOfSections where boxes(section) {
                let count = list.numberOfItems(inSection: section)
                for item in Set([0, max(0, count - 1)]) where count > 0 {
                    guard let cell = list.cellForItem(at: IndexPath(item: item, section: section)) as? UICollectionViewListCell,
                          !cell.hqBareRow, !cell.isHighlighted else { continue }
                    cell.isHighlighted = true
                }
            }
        }
        #endif
    }

    /// A section whose rows all draw nothing behind them (a grid, a button standing alone, a page's title over its
    /// action tiles) gets no box. 2026-10-30: only a one-row section was looked at, so a job page's title and Run Now /
    /// Pause tiles (two clear rows) were boxed together, the tiles pressed against the box's sides.
    private static func isBare(section: Int, in list: UICollectionView, count: Int) -> Bool {
        guard count <= 8 else { return false }
        for item in 0..<count {
            guard let cell = list.cellForItem(at: IndexPath(item: item, section: section)) as? UICollectionViewListCell,
                  cell.hqBareRow else { return false }
        }
        return true
    }

    /// SwiftUI's grouped panes take the look's `editor` surface inside their outline stroke so panes visibly separate
    /// from the page background; bare rows stay clear, and a press draws the desktop's inset box.
    private func clearCards(in list: UICollectionView) {
        for cell in list.visibleCells {
            guard let cell = cell as? UICollectionViewListCell else { continue }
            var background = cell.backgroundConfiguration ?? UIBackgroundConfiguration.listCell()
            let pressed = cell.isHighlighted || cell.isSelected
            // A row SwiftUI drew clear on purpose (listRowBackground(Color.clear)) stays bare.
            // Checked before fitting corners so the very first pass leaves bare rows unclipped.
            if background.backgroundColor == .clear, background.customView == nil, !cell.hqDesktopCleared {
                cell.hqBareRow = true
            }
            BareRowCorners.apply(cell)
            #if targetEnvironment(macCatalyst)
            // [mac] Stress test 2026-10-28 round 8: the rows clip to the outline's 4 pt corners, not the system card's
            // large ones (which cut the ends off a segmented strip standing in a one-row section: Import Sessions, and
            // Command Center while it had tabs); a bare row isn't clipped.
            // Mac download 447 crash: this runs on every scroll, inside the list's layout pass; the write waits for it.
            MacSelection.fitCardCornersLater(cell, bare: cell.hqBareRow)
            #else
            // 2026-10-30 (job page): a bare row keeps the list's 26 pt card ends as a clip, which cut the first glyph of
            // a title on the first row and the outer corners of action tiles on the last. Bare rows aren't clipped;
            // [press-corners] the others clip to the outline's 4 pt.
            DesktopCardCorners.fitLater(cell, bare: cell.hqBareRow)
            #endif
            let boxed = list.indexPath(for: cell).map { boxes($0.section) } ?? true
            let fillPane = boxed && !cell.hqBareRow
            let wanted: UIColor = pressed ? HQPalette.cellPressed : (fillPane ? HQPalette.card : .clear)
            let insetPress = pressed && !(DeviceWord.isMac && fillPane)
            let targetRadius: CGFloat = insetPress ? DesktopRows.radius : 0
            let targetInsets: NSDirectionalEdgeInsets = insetPress ? DesktopRows.pressInset : .zero
            if background.backgroundColor !== wanted || background.cornerRadius != targetRadius || background.backgroundInsets != targetInsets {
                background.backgroundColor = wanted
                background.backgroundColorTransformer = nil
                background.cornerRadius = targetRadius
                background.backgroundInsets = targetInsets
                background.visualEffect = nil
                cell.backgroundConfiguration = background
                cell.hqDesktopCleared = true
            }
        }
    }
}

/// [press-corners] Owner 2026-11-19 (Desktop Look on the iPhone, More › Settings pressed: "get all of this fixed"): a
/// grouped list's rows keep iOS's ~26 pt card ends as their clip, and that clip cut the look's 4 pt press box into a
/// lopsided blob (round on one side, nicked on the other). Every row of an outlined list gets the outline's corners
/// instead, as the Mac's `MacSelection.fitCardCornersLater` gives them: a corner iOS rounded becomes the outline's
/// 4 pt; a bare row (no box) is not clipped at all; a corner iOS left square stays square, so plain lists are untouched.
/// Written after the list's layout pass, only when it differs; a cell the list keeps taking back is left with the
/// list's corners (Mac download 447).
@MainActor enum DesktopCardCorners {
    static func fitLater(_ cell: UIView, bare: Bool) {
        guard !cell.hqCornerFitPending else { return }
        cell.hqCornerFitPending = true
        DispatchQueue.main.async { [weak cell] in
            MainActor.assumeIsolated {
                guard let cell else { return }
                cell.hqCornerFitPending = false
                guard Theme.isDesktop, cell.window != nil else { return }
                fit(cell, bare: bare)
            }
        }
    }

    static func fit(_ cell: UIView, bare: Bool) {
        let corners: [UIRectCorner] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
        let now = corners.map { cell.effectiveRadius(corner: $0) }
        let target = DesktopListOutliner.cardRadius
        let want: [CGFloat]
        if bare {
            want = [0, 0, 0, 0]
        } else if let outer = sectionOuterCorners(of: cell), cell.hqCornerFitApplied || now.contains(where: { $0 > 0.01 }) {
            want = corners.map { outer.contains($0) ? target : 0 }
        } else {
            want = now.map { $0 > 0.01 ? min($0, target) : 0 }
        }
        guard zip(now, want).contains(where: { abs($0 - $1) > 0.01 }) else { return }
        let time = CACurrentMediaTime()
        var budget = cell.hqCornerFitBudget
        if time - budget.since > 2 { budget = (time, 0) }
        budget.count += 1
        cell.hqCornerFitBudget = budget
        guard budget.count <= 8 else { return }
        cell.hqCornerFitApplied = true
        cell.cornerConfiguration = .corners(topLeftRadius: .fixed(want[0]), topRightRadius: .fixed(want[1]),
                                            bottomLeftRadius: .fixed(want[2]), bottomRightRadius: .fixed(want[3]))
    }

    private static func sectionOuterCorners(of cell: UIView) -> UIRectCorner? {
        if let item = cell as? UICollectionViewCell,
           let list = sequence(first: item.superview, next: { $0?.superview }).lazy.compactMap({ $0 as? UICollectionView }).first,
           let path = list.indexPath(for: item), path.section < list.numberOfSections {
            var out: UIRectCorner = []
            if path.item == 0 { out.formUnion([.topLeft, .topRight]) }
            if path.item == list.numberOfItems(inSection: path.section) - 1 { out.formUnion([.bottomLeft, .bottomRight]) }
            return out
        }
        if let row = cell as? UITableViewCell,
           let table = sequence(first: row.superview, next: { $0?.superview }).lazy.compactMap({ $0 as? UITableView }).first,
           let path = table.indexPath(for: row), path.section < table.numberOfSections {
            var out: UIRectCorner = []
            if path.row == 0 { out.formUnion([.topLeft, .topRight]) }
            if path.row == table.numberOfRows(inSection: path.section) - 1 { out.formUnion([.bottomLeft, .bottomRight]) }
            return out
        }
        return nil
    }
}

private let cornerFitPendingKey = malloc(1)!
private let cornerFitBudgetKey = malloc(1)!
private let cornerFitAppliedKey = malloc(1)!
extension UIView {
    fileprivate var hqCornerFitPending: Bool {
        get { (objc_getAssociatedObject(self, cornerFitPendingKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, cornerFitPendingKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
    fileprivate var hqCornerFitApplied: Bool {
        get { (objc_getAssociatedObject(self, cornerFitAppliedKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, cornerFitAppliedKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
    fileprivate var hqCornerFitBudget: (since: CFTimeInterval, count: Int) {
        get { (objc_getAssociatedObject(self, cornerFitBudgetKey) as? [Double]).map { ($0[0], Int($0[1])) } ?? (0, 0) }
        set { objc_setAssociatedObject(self, cornerFitBudgetKey, [newValue.since, Double(newValue.count)], .OBJC_ASSOCIATION_RETAIN) }
    }
}

private let clearedKey = malloc(1)!
private let bareKey = malloc(1)!
extension UICollectionViewListCell {
    var hqDesktopCleared: Bool {
        get { (objc_getAssociatedObject(self, clearedKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, clearedKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
    /// Set by `.hqDesktopBareRow()` (or found by the outliner): the section draws no box.
    var hqBareRow: Bool {
        get { (objc_getAssociatedObject(self, bareKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, bareKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
}

/// Put behind a SwiftUI List / Form in the look (GroupedPageModifier): finds the list it sits beside and attaches
/// the outliner.
struct DesktopListProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView { ProbeView() }
    func updateUIView(_ view: ProbeView, context: Context) { view.find() }

    final class ProbeView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            find()
        }

        func find() {
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.window != nil else { return }
                    var ancestor = self.superview
                    for _ in 0..<6 {
                        guard let current = ancestor else { return }
                        if let list = Self.firstList(in: current, depth: 6) {
                            DesktopListOutliner.attach(to: list)
                            return
                        }
                        ancestor = current.superview
                    }
                }
            }
        }

        private static func firstList(in view: UIView, depth: Int) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            guard depth > 0 else { return nil }
            for child in view.subviews { if let found = firstList(in: child, depth: depth - 1) { return found } }
            return nil
        }
    }
}

/// `.hqDesktopBareRow()`: marks the list cell it sits in as bare.
struct DesktopBareRowMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ view: Marker, context: Context) { view.mark() }

    final class Marker: UIView {
        private var retries = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            retries = 0
            mark()
        }

        /// Mac pass 2026-11-14: the job editor's bot strip opened boxed in the look (one outline across the sheet) until
        /// the first click. On the first pass the marker's host is in the window before SwiftUI has put it in its list
        /// cell, so no cell was found and nothing asked again until the next SwiftUI update. It now asks again on the
        /// next layout and, a few times, on the next turn of the run loop.
        override func layoutSubviews() {
            super.layoutSubviews()
            mark()
        }

        func mark() {
            guard window != nil else { return }
            var view = superview
            while let current = view {
                if let cell = current as? UICollectionViewListCell {
                    guard !cell.hqBareRow else { return }
                    cell.hqBareRow = true
                    BareRowCorners.apply(cell)
                    // The list's outline may already be drawn round this row: draw it again without.
                    var up = cell.superview
                    while let next = up, !(next is UICollectionView) { up = next.superview }
                    if let list = up as? UICollectionView { DesktopListOutliner.attach(to: list) }
                    return
                }
                view = current.superview
            }
            guard retries < 6 else { return }
            retries += 1
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.mark() } }
        }
    }
}

/// Stress test 2026-10-28 #56: the same outlined groups for the app's grouped UITableViews (Chat Info, the Files and
/// Changes sheet, More › Files and Changes), which kept iOS's grey 20 pt cards beside the look's outlined boxes. The
/// rows draw no card (the desktop's inset box when pressed) and one 1 pt stroke goes round each section's rows. Attach
/// from the page's `viewDidLayoutSubviews` (it also catches rows drawn after a reload); with the look off nothing is
/// attached, and the look going off puts every row's own background back.
@MainActor final class DesktopTableOutliner: NSObject {
    private weak var table: UITableView?
    private let stroke = CAShapeLayer()
    private var watches: [NSKeyValueObservation] = []
    private var scheduled = false
    private var lastStrokeBoxes: [CGRect] = []
    private var lastStrokeContentSize: CGSize = .zero
    private var lastStrokeColor: CGColor?
    private static let key = malloc(1)!
    private static let cellKey = malloc(1)!

    private init(table: UITableView) {
        self.table = table
        super.init()
        stroke.name = "hq.desktop.outline"
        stroke.fillColor = nil
        stroke.lineWidth = HQShape.hairline
        stroke.zPosition = 50
        stroke.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()]
        table.layer.addSublayer(stroke)
        // Mac polish 2026-11-06 #127: every change the table reports redraws a moment later, never at once. The table
        // moves its offset while it is laying out its rows (a reload, a height settling), and reading its rows then is
        // refused (UIKit's "visibleCells while they were in the process of being updated", 90 times in a tour). The
        // stroke is in the table's content, so it scrolls with the rows meanwhile, and boxes are drawn 400 pt past what
        // shows, so one drawn a moment late is never seen.
        watches = [
            table.observe(\.contentSize, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.schedule() } },
            table.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.schedule() } },
            table.observe(\.bounds, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.schedule() } },
        ]
    }

    /// Attaches (once) while the look is on; again later only redraws.
    /// [mac] Stress test 2026-10-28 #9: `bare` names the sections that stand on the page with no box (an empty or error
    /// state, which read as a card near the top in the look while the iOS look drew none).
    static func attach(to table: UITableView, bare: ((Int) -> Bool)? = nil) {
        #if targetEnvironment(macCatalyst)
        MacTableRounder.attach(to: table)   // [mac-ui-issues] the iOS look's cards as Mac group boxes
        #endif
        if let existing = objc_getAssociatedObject(table, key) as? DesktopTableOutliner {
            if let bare { existing.bareSection = bare }
            // #127 (review): the page's layout pass comes after the table's, which made the rows a scroll brought in, so
            // reading them here is allowed and they lose iOS's grey card before they are drawn (a moment later, they
            // showed it for a frame). Only a table with updates still pending waits for the moment after.
            if table.hasUncommittedUpdates { existing.schedule() } else { existing.update() }
            return
        }
        guard Theme.isDesktop else { return }
        let outliner = DesktopTableOutliner(table: table)
        outliner.bareSection = bare ?? { _ in false }
        objc_setAssociatedObject(table, key, outliner, .OBJC_ASSOCIATION_RETAIN)
        // The first drawing at once (pages attach from `viewDidLayoutSubviews`, once the table has laid out its rows), so
        // the rows never show iOS's grey cards for a frame. #127: only here, once the bare sections are known (`init` drew
        // too, before them).
        outliner.update()
    }

    /// Sections drawn with no box and no row card.
    private var bareSection: (Int) -> Bool = { _ in false }

    /// After a theme change (`DesktopListOutliner.refreshAll`): an attached table redraws, or lets go.
    static func refresh(_ table: UITableView) {
        (objc_getAssociatedObject(table, key) as? DesktopTableOutliner)?.update()
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduled = false
                self?.update()
            }
        }
    }

    func update() {
        guard let table else { return }
        let desktop = Theme.isDesktop
        for cell in table.visibleCells {
            // A bare section's row keeps the clear background its page gave it (#9).
            if desktop, let path = table.indexPath(for: cell), bareSection(path.section) { continue }
            Self.bare(cell, desktop: desktop)
            if desktop { DesktopCardCorners.fitLater(cell, bare: false) }   // [press-corners]
        }
        guard desktop else {
            stroke.removeFromSuperlayer()
            watches.removeAll()
            objc_setAssociatedObject(table, Self.key, nil, .OBJC_ASSOCIATION_RETAIN)
            return
        }
        let visible = table.bounds.insetBy(dx: 0, dy: -dp(400))
        var strokeBoxes: [CGRect] = []
        let sectionCount = table.numberOfSections
        strokeBoxes.reserveCapacity(sectionCount)
        for section in 0..<sectionCount {
            let count = table.numberOfRows(inSection: section)
            guard count > 0, !bareSection(section) else { continue }
            let box = table.rectForRow(at: IndexPath(row: 0, section: section))
                .union(table.rectForRow(at: IndexPath(row: count - 1, section: section)))
            guard box.intersects(visible), box.height > 1 else { continue }
            strokeBoxes.append(box.insetBy(dx: 0.5, dy: 0.5))
        }
        let contentSize = table.contentSize
        let color = HQPalette.groupStroke.resolvedColor(with: table.traitCollection).cgColor   // [portal] as the list's
        if strokeBoxes != lastStrokeBoxes || contentSize != lastStrokeContentSize {
            lastStrokeBoxes = strokeBoxes
            lastStrokeContentSize = contentSize
            let path = UIBezierPath()
            for box in strokeBoxes {
                path.append(UIBezierPath(roundedRect: box, cornerRadius: DesktopRows.groupRadius))
            }
            stroke.frame = CGRect(origin: .zero, size: contentSize)
            stroke.path = path.cgPath
        }
        if lastStrokeColor != color {
            lastStrokeColor = color
            stroke.strokeColor = color
        }
    }

    /// A row's card: none in the look (the inset box when pressed), its own background again with the look off.
    private static func bare(_ cell: UITableViewCell, desktop: Bool) {
        let marked = objc_getAssociatedObject(cell, cellKey) != nil
        if desktop, !marked {
            let own = cell.backgroundConfiguration
            objc_setAssociatedObject(cell, cellKey, true, .OBJC_ASSOCIATION_RETAIN)
            cell.configurationUpdateHandler = { cell, state in
                if Theme.isDesktop {
                    cell.backgroundConfiguration = DesktopLayout.rowBackground(state, filled: true)
                } else {
                    cell.backgroundConfiguration = own?.updated(for: state)
                }
            }
            cell.setNeedsUpdateConfiguration()
            return
        }
        if !desktop, marked {
            cell.setNeedsUpdateConfiguration()
        }
    }
}

extension UICollectionView {
    /// [lists] Mac pass round 6: a row whose SwiftUI element is pressed through accessibility (VoiceOver, Voice Control,
    /// Full Keyboard Access) opens the way a click does. The element carried the button trait with no action of its
    /// own, so the press did nothing on Jobs and Tasks. Goes through the list's own select path.
    func pressRow(at path: IndexPath?) {
        guard let path, delegate?.collectionView?(self, shouldSelectItemAt: path) ?? true else { return }
        selectItem(at: path, animated: false, scrollPosition: [])
        delegate?.collectionView?(self, didSelectItemAt: path)
    }
}
