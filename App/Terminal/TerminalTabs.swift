// [terminal] The Terminal page's tabs (a tester, Discord 2026-11-04: "adding multiple shells would be neat (tabs
// etc.)"). Each tab is one shell on the computer: its own screen, its own socket, its own 32-hex session name (kept in
// TerminalSettings, so the tabs come back with their shells within the computer's 15 minutes). The strip shows once
// there are two: tap a tab to bring it in front, ✕ on the one in front (or hold any tab) to close it.
// a tester again (2026-11-05): "possibility to name tabs" and "to reorder tabs". Hold a tab for Rename Tab…, Move Left and
// Move Right.

import SwiftTerm
import UIKit

@MainActor final class TerminalTab {
    var session: String
    let view: HQTerminalView
    var connection: TerminalConnection?
    /// Nil until it first dials.
    var phase: TerminalConnection.Phase?
    /// End Shell was chosen here: the card says so rather than the exit code the hang-up gave.
    var endedHere = false
    /// New Shell while one is open: the next shell starts once this one has ended.
    var newAfterEnd = false
    /// Close Tab: the tab goes once its shell has ended.
    var closing = false
    /// What the program in it called the window (OSC 0/2), as the page's subtitle shows.
    var title = ""
    /// What the person named it (hold › Rename Tab…), "" when it goes by `name`.
    var customName = ""
    /// A command queued to run once this tab connects to a fresh shell (nil once sent or cleared).
    var pendingCommand: String?
    /// Delayed dispatch waiting for the fresh shell's initial prompt before sending `pendingCommand`.
    var commandTask: Task<Void, Never>?
    /// Whether this tab's current connection has emitted any shell output yet.
    var sawOutput = false

    init(session: String, customName: String = "") {
        self.session = session
        self.customName = customName
        view = HQTerminalView(frame: CGRect(x: 0, y: 0, width: dp(320), height: dp(480)), font: TerminalSettings.font())
        TerminalSettings.applyFont(to: view)
    }

    /// The name its program or shell gives it: the program's title, else the shell's ("zsh"), else nil.
    var name: String? {
        let title = title.trimmingCharacters(in: .whitespaces)
        if !title.isEmpty { return title }
        let shell = connection?.shell ?? ""
        return shell.isEmpty ? nil : (shell as NSString).lastPathComponent
    }

    /// What follows starts again from the top of what the computer kept (or a new shell): an empty screen first. Fed,
    /// so it lands in order with the output (RIS, then erase saved lines).
    func clearScreen() {
        view.feed(text: "\u{1b}c\u{1b}[3J")
    }
}

/// The row of tabs over the screens, on the panel's dark grey. The tab in front is filled and carries ✕.
final class TerminalTabStrip: UIView {
    static let height: CGFloat = dp(44)
    /// The row's room at its ends: the Mac's reading edge, 8 pt on the iPhone and iPad.
    static var side: CGFloat { DeviceWord.isMac ? MacCanvas.readingLeading : 8 }

    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onRename: ((Int) -> Void)?
    /// A tab moved: from its place to its place among the others (the index it has once moved).
    var onMove: ((_ from: Int, _ to: Int) -> Void)?

    private let scroll = UIScrollView()
    private let row = UIStackView()
    private var shown: (titles: [String], current: Int)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "terminal.tabs"
        clipsToBounds = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        SideWheel.install(on: scroll)   // feel list D32: a plain mouse's wheel reaches the tabs past the edge
        addSubview(scroll)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = dp(6)
        row.alignment = .center
        scroll.addSubview(row)
        let rule = UIView()
        rule.translatesAutoresizingMaskIntoConstraints = false
        rule.backgroundColor = UIColor(white: 1, alpha: 0.1)
        addSubview(rule)
        // [mac] Mac polish 2026-11-06 #121: a pixel of the window's own display, kept right when the window moves to a
        // display of another scale (as the Helpers divider, Mac audit #12); UIScreen.main's scale was the main display's.
        let ruleHeight = rule.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale))
        registerForTraitChanges([UITraitDisplayScale.self]) { (strip: TerminalTabStrip, _) in
            ruleHeight.constant = HQShape.pixel(strip.traitCollection.displayScale)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: Self.side),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -Self.side),
            scroll.contentLayoutGuide.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            row.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor),
            ruleHeight,
        ])
        themeObserver = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.shown else { return }
                self.shown = nil
                self.update(titles: current.titles, current: current.current)
                self.invalidateIntrinsicContentSize()
            }
        }
    }

    private var themeObserver: NSObjectProtocol?

    isolated deinit {
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: max(Self.height, HQFont.scaled(Self.height).rounded()))
    }

    @MainActor required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(titles: [String], current: Int) {
        if let shown, shown.titles == titles, shown.current == current { return }
        let preserveOffset = shown?.current == current && shown?.titles.count == titles.count
        let previousX = scroll.contentOffset.x
        shown = (titles, current)
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, title) in titles.enumerated() {
            row.addArrangedSubview(chip(title, index: index, count: titles.count, front: index == current))
        }
        layoutIfNeeded()
        if preserveOffset {
            scroll.contentOffset.x = min(max(0, previousX), max(0, scroll.contentSize.width - scroll.bounds.width))
        } else if row.arrangedSubviews.indices.contains(current) {
            let front = row.arrangedSubviews[current]
            scroll.scrollRectToVisible(front.convert(front.bounds, to: scroll).insetBy(dx: -Self.side, dy: 0), animated: false)
        }
    }

    private func chip(_ title: String, index: Int, count: Int, front: Bool) -> UIView {
        let desktop = Theme.isDesktop
        var config = front ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
        config.title = title
        config.baseBackgroundColor = UIColor(white: 1, alpha: 0.16)
        config.baseForegroundColor = front ? .white : UIColor(white: 1, alpha: 0.62)
        config.cornerStyle = desktop ? .fixed : .capsule
        config.background.cornerRadius = desktop ? DesktopRows.radius : 0
        config.titleLineBreakMode = .byTruncatingTail
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: DeviceWord.isMac ? HQFont.scaled(36).rounded() : max(44, HQFont.scaled(36).rounded()))
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = HQFont.mono(ofSize: 13)   // The fill marks the selected tab without changing its measurements.
            return attributes
        }
        let button = UIButton(configuration: config).hqPad()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityIdentifier = "terminal.tab.\(index + 1)"
        button.accessibilityLabel = title
        button.accessibilityValue = "Tab \(index + 1) of \(count)"
        if front { button.accessibilityTraits.insert(.selected) }
        button.addAction(UIAction { [weak self] _ in self?.onSelect?(index) }, for: .primaryActionTriggered)
        // Hold a tab to name, move or close it (any tab, not only the one in front). The button's own menu: a context
        // menu interaction (the only hold a drag can start from) puts the keyboard away while it's up.
        let first = index == 0, last = index == count - 1
        button.menu = menu(index, count: count)
        var actions = [UIAccessibilityCustomAction(name: "Rename") { [weak self] _ in self?.onRename?(index); return true }]
        if !first { actions.append(UIAccessibilityCustomAction(name: "Move Left") { [weak self] _ in self?.onMove?(index, index - 1); return true }) }
        if !last { actions.append(UIAccessibilityCustomAction(name: "Move Right") { [weak self] _ in self?.onMove?(index, index + 1); return true }) }
        button.accessibilityCustomActions = actions
        let stripH = max(Self.height, HQFont.scaled(Self.height).rounded())
        NSLayoutConstraint.activate([
            // [ui-sizing] At least 32: its label follows UI Scale, and at 150 % it was cut in a fixed 32 pt chip.
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: HQFont.scaled(32).rounded()),
            button.widthAnchor.constraint(lessThanOrEqualToConstant: HQFont.scaled(220).rounded()),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: HQFont.scaled(88).rounded()),
        ])
        guard front else {
            PointerEffects.outline(button) { [weak button] in
                guard let button, button.bounds.width > 0, button.bounds.height > 0 else { return nil }
                let r = Theme.isDesktop ? DesktopRows.radius : button.bounds.height / 2
                return PointerEffects.Outline(rect: button.bounds, radius: r, strong: false)
            }
            return button
        }
        let box = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(button)
        var x = UIButton.Configuration.plain()
        x.image = UIImage(systemName: "xmark", withConfiguration: DeviceWord.isMac ? MacGlyph.close() : UIImage.SymbolConfiguration(pointSize: HQFont.scaled(10), weight: .bold))
        x.baseForegroundColor = UIColor(white: 1, alpha: 0.8)
        x.contentInsets = .zero
        let close = UIButton(configuration: x).hqPad()
        close.translatesAutoresizingMaskIntoConstraints = false
        close.accessibilityLabel = "Close Tab"
        close.accessibilityIdentifier = "terminal.tab.close"
        close.addAction(UIAction { [weak self] _ in self?.onClose?(index) }, for: .primaryActionTriggered)
        PointerEffects.outline(close) { [weak close] in
            guard let close, close.bounds.width > 0, close.bounds.height > 0 else { return nil }
            let side = min(close.bounds.width, close.bounds.height, HQFont.scaled(22).rounded())
            let rect = CGRect(x: (close.bounds.width - side) / 2, y: (close.bounds.height - side) / 2, width: side, height: side)
            return PointerEffects.Outline(rect: rect, radius: HQShape.radius(side / 2, .control))
        }
        box.addSubview(close)
        let closeSide = DeviceWord.isMac ? HQFont.scaled(32).rounded() : 44
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            box.heightAnchor.constraint(equalToConstant: stripH),
            close.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: DeviceWord.isMac ? dp(-4) : 0),
            close.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: closeSide),
            close.heightAnchor.constraint(equalToConstant: closeSide),
        ])
        return box
    }
}

// MARK: Holding a tab

extension TerminalTabStrip {
    private func menu(_ index: Int, count: Int) -> UIMenu {
        let first = index == 0, last = index == count - 1
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [
                UIAction(title: "Rename Tab…", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.onRename?(index) },
                UIAction(title: "Move Left", image: UIImage(systemName: "arrow.left"), attributes: first ? .disabled : []) { [weak self] _ in
                    self?.onMove?(index, index - 1)
                },
                UIAction(title: "Move Right", image: UIImage(systemName: "arrow.right"), attributes: last ? .disabled : []) { [weak self] _ in
                    self?.onMove?(index, index + 1)
                },
            ]),
            UIAction(title: "Close Tab", image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in
                self?.onClose?(index)
            },
        ])
    }
}
