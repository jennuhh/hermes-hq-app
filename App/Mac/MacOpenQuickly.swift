// [mac] Stress test 2026-10-28 #61: Open Quickly (⌘K) as a Mac's own: a panel floating in the middle of the window, not
// More's search field dropped over the list (it covered the gateway card, sat 10–12 pt left of the cards, had no focus
// ring in the Desktop Look and showed nothing until something was typed). The latest chats show before typing; typing
// searches what More's search finds (sessions, pages, bots, Settings, actions). ↑ and ↓ move the mark, Return opens the
// marked row, Esc or a click outside closes. A result opens as it does from More's search (`MoreSearchUI.open`).
// [mac-audit G] Owner 2026-11-02 (Mac audit #15): the panel leaves the tab on show alone until a result is picked, and a
// chat, a bot or a tab result opens on its own tab (`openOnOwnTab`), not on More. The panel stands near the window's
// top, a palette over the whole window. [keys] Mac UI check 2026-11-13 (K4): pages open as their Tool, settings in the
// Settings window, actions where their own key or button runs them; only what has no such home opens on More's stack.

import UIKit

#if targetEnvironment(macCatalyst)
@MainActor final class MacOpenQuickly: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let search: MoreSearchUI
    /// Picks More and its first page, as the tab click did, before a result opens from its stack.
    private let showMore: () -> Void
    /// Opens a result on its own tab (a chat on Sessions, a bot on Bots); false: it opens from More's stack.
    private let ownTab: (MoreSearch.Kind, MoreSearch.Item) -> Bool
    private let panel = UIView()
    /// [glass-mac] Owner 2026-10-30 "more Liquid Glass": in the iOS look the panel is glass, as Spotlight's is; the
    /// Desktop Look keeps its solid editor panel (`applyLook`).
    private let glassBack = UIVisualEffectView()
    /// [keys] Mac UI check 2026-11-13 (L13): a veil of the page's colour over the glass, as the app's pop-overs have
    /// (`SheetStyle`): glass alone let the page's words show through the card and the marked row.
    private let veil = UIView()
    private let fieldBox = UIView()
    private let glass = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let field = UITextField()
    /// [macpass] Grouped, not plain: a plain table pins its headings, so a result scrolled under "Go To" showed its
    /// blue mark through the heading (2026-11-14 Mac pass). The grouped style's own room above and below a section
    /// is taken out in viewDidLoad.
    private let table = UITableView(frame: .zero, style: .grouped)
    private var groups: [MoreSearch.Group] = []
    /// [one-table] The menu bar's commands as they stood when the panel opened (named and dimmed by `validate`),
    /// found by name as the other results are, each with its key.
    private let commands: [(menu: String, command: UIKeyCommand)]
    private var queryTerms: [String] = []
    private var marked = IndexPath(row: 0, section: 0)
    private var tableHeight: NSLayoutConstraint!
    private var lastHeight: CGFloat = 0

    private static weak var shown: MacOpenQuickly?
    /// [mac] Stress test 2026-10-28 round 6: the panel's top, a fifth of the way down the window (see viewDidLoad).
    /// [mac-audit G] Mac audit #15: a tenth, just under the panes' bars, so it reads as the window's palette and not a
    /// drop-down hung off a list row.
    private var topFromWindow: NSLayoutConstraint?
    private var lastShadowBounds: CGRect = .zero
    private var lastShadowRadius: CGFloat = -1
    /// [mac-crisp] 2026-12-04: the window's tab bar and a chat's chip row made the bars taller, and at 72 pt the field
    /// sat over the chat's title, cutting its model line in half. 156 clears the title and the chip row.
    private static func topRoom(_ height: CGFloat) -> CGFloat { max(156, (height * 0.1).rounded()) }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wanted = Self.topRoom(view.bounds.height)
        if let topFromWindow, topFromWindow.constant != wanted { topFromWindow.constant = wanted }
        if abs(view.bounds.height - lastHeight) > 0.5 {
            lastHeight = view.bounds.height
            sizeTable()
        }
        if panel.layer.shadowOpacity > 0 {
            let bounds = panel.bounds
            let radius = panel.layer.cornerRadius
            if bounds != lastShadowBounds || radius != lastShadowRadius {
                lastShadowBounds = bounds
                lastShadowRadius = radius
                panel.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
            }
        } else if panel.layer.shadowPath != nil {
            panel.layer.shadowPath = nil
            lastShadowBounds = .zero
        }
    }

    static func refocusIfShown() -> Bool {
        guard let shown, !shown.closing else { return false }
        shown.field.becomeFirstResponder()
        return true
    }

    /// Opens the panel over the window (once: ⌘K again while it's up puts the caret back in its field).
    static func present(from host: UIViewController, search: MoreSearchUI,
                        ownTab: @escaping (MoreSearch.Kind, MoreSearch.Item) -> Bool, showMore: @escaping () -> Void) {
        if let shown {
            guard shown.closing else { shown.field.becomeFirstResponder(); return }
            shown.dismiss(animated: false)   // [mac-feel] fading out after Esc: gone now, a fresh panel takes its place
        }
        let panel = MacOpenQuickly(search: search, ownTab: ownTab, showMore: showMore, commands: commandList())
        shown = panel
        host.hqShowPanel(panel)
    }

    private init(search: MoreSearchUI, ownTab: @escaping (MoreSearch.Kind, MoreSearch.Item) -> Bool, showMore: @escaping () -> Void,
                 commands: [(menu: String, command: UIKeyCommand)]) {
        self.commands = commands
        self.search = search
        self.ownTab = ownTab
        self.showMore = showMore
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let outside = UITapGestureRecognizer(target: self, action: #selector(tappedOutside(_:)))
        outside.cancelsTouchesInView = false
        view.addGestureRecognizer(outside)

        panel.layer.cornerCurve = .continuous
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowRadius = dp(24)
        panel.layer.shadowOffset = CGSize(width: 0, height: dp(10))
        panel.translatesAutoresizingMaskIntoConstraints = false
        glassBack.isUserInteractionEnabled = false
        glassBack.cornerConfiguration = .corners(radius: .fixed(Self.glassRadius))
        glassBack.translatesAutoresizingMaskIntoConstraints = false
        DesktopLayout.keepOwnLook(glassBack)   // the look's panel is `panel`'s own solid fill (`applyLook`)
        panel.addSubview(glassBack)
        veil.isUserInteractionEnabled = false
        veil.layer.cornerRadius = Self.glassRadius
        veil.layer.cornerCurve = .continuous
        veil.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(veil)
        panel.accessibilityIdentifier = "open-quickly"
        panel.accessibilityViewIsModal = true
        view.addSubview(panel)

        // The field in its own box, ringed in the accent while it has the caret (both looks).
        fieldBox.layer.cornerCurve = .continuous
        fieldBox.layer.borderWidth = HQShape.line(2)
        fieldBox.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(fieldBox)
        glass.tintColor = HQPalette.label2
        glass.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: HQFont.preferred(.body))
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.setContentHuggingPriority(.required, for: .horizontal)
        fieldBox.addSubview(glass)
        field.font = HQFont.preferred(.body)
        field.textColor = HQPalette.label
        // [mac] Mac polish #69: the hint in the look's label 2, not the system's faint placeholder grey (about 2:1).
        field.attributedPlaceholder = NSAttributedString(string: MoreSearch.placeholder,
                                                         attributes: [.foregroundColor: HQPalette.label2, .font: HQFont.preferred(.body)])
        field.accessibilityLabel = "Open Quickly"
        field.accessibilityIdentifier = "open-quickly.field"
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .go
        field.clearButtonMode = .whileEditing
        field.borderStyle = .none
        field.translatesAutoresizingMaskIntoConstraints = false
        field.addAction(UIAction { [weak self] _ in self?.typed() }, for: .editingChanged)
        field.addAction(UIAction { [weak self] _ in self?.openMarked() }, for: .primaryActionTriggered)
        field.addAction(UIAction { [weak self] _ in self?.ring() }, for: .editingDidBegin)
        field.addAction(UIAction { [weak self] _ in self?.ring() }, for: .editingDidEnd)
        fieldBox.addSubview(field)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.sectionHeaderTopPadding = 6
        table.sectionFooterHeight = .leastNormalMagnitude
        table.estimatedSectionFooterHeight = 0
        table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNormalMagnitude))
        table.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNormalMagnitude))
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 52
        // [rest-hands 2026-11-17] With more results than fit, the last row scrolled to the table's foot and its mark sat
        // 6 px over the panel's edge against 12 at the sides (real pointer, ↓ to the end). The room it scrolls into:
        // the same 6 the table's height already adds, so the foot is 12 whether the list scrolls or not.
        table.contentInset.bottom = 6
        table.accessibilityIdentifier = "open-quickly.results"
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        // Feel list B (2026-11-13): the pointer moves the mark, as in Commands and Models. It drew a grey bar of its
        // own while the blue mark stayed where the keys left it: two rows marked at once.
        MacHover.drawsOwnHover(table)
        table.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        table.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(table)

        tableHeight = table.heightAnchor.constraint(equalToConstant: 0)
        let width = panel.widthAnchor.constraint(equalToConstant: dp(640))
        width.priority = .defaultHigh
        // [mac] Stress test 2026-10-28 round 6: the panel was already centred on the window, but 90 pt under the top it
        // sat level with More's gateway card, its field beside the card, and read as a popover hung off the list
        // column. It now stands a fifth of the way down the window, as Spotlight's does, centred on the window.
        let top = panel.topAnchor.constraint(equalTo: view.topAnchor)
        top.priority = .defaultHigh
        topFromWindow = top
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            top,
            panel.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: dp(60)),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -dp(16)),
            width,
            panel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -dp(80)),
            glassBack.topAnchor.constraint(equalTo: panel.topAnchor), glassBack.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            glassBack.leadingAnchor.constraint(equalTo: panel.leadingAnchor), glassBack.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            veil.topAnchor.constraint(equalTo: panel.topAnchor), veil.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            veil.leadingAnchor.constraint(equalTo: panel.leadingAnchor), veil.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            fieldBox.topAnchor.constraint(equalTo: panel.topAnchor, constant: dp(12)),
            fieldBox.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: dp(12)),
            fieldBox.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -dp(12)),
            glass.leadingAnchor.constraint(equalTo: fieldBox.leadingAnchor, constant: dp(12)),
            glass.centerYAnchor.constraint(equalTo: fieldBox.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: dp(8)),
            field.trailingAnchor.constraint(equalTo: fieldBox.trailingAnchor, constant: -dp(8)),
            field.topAnchor.constraint(equalTo: fieldBox.topAnchor, constant: dp(10)),
            field.bottomAnchor.constraint(equalTo: fieldBox.bottomAnchor, constant: -dp(10)),
            table.topAnchor.constraint(equalTo: fieldBox.bottomAnchor, constant: dp(6)),
            // [macpass-popups] The rows (and the marked row's box) line up with the field's box, 12 pt in: at 6 pt the
            // blue mark ran 5 px from the panel's rounded edge while the field sat 9 px in.
            table.leadingAnchor.constraint(equalTo: fieldBox.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: fieldBox.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -dp(6)),
            tableHeight,
        ])
        applyLook()
        typed()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (panel: MacOpenQuickly, _) in panel.recolor() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
        if !fadedIn { fadedIn = true; hqPanelAppeared() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if Self.shown === self { Self.shown = nil }
    }

    /// Light or dark changed, or the Desktop Look or UI Scale changed: the panel follows.
    private func recolor() {
        applyLook()
        let body = HQFont.preferred(.body)
        field.font = body
        glass.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: body)
        field.attributedPlaceholder = NSAttributedString(string: MoreSearch.placeholder,
                                                         attributes: [.foregroundColor: HQPalette.label2, .font: body])
        table.reloadData()
        sizeTable()
    }

    /// The panel's corners in the iOS look: the field's 8 pt box 12 pt inside it, concentric.
    private static let glassRadius: CGFloat = MacIdiom.pt(20)

    /// The iOS look: a glass panel (the system's own shadow and edge) under the page-coloured veil, with the field a
    /// faint well on it. The Desktop
    /// Look: the solid editor panel with its line and drawn shadow, as before.
    private func applyLook() {
        let desktop = Theme.isDesktop
        if desktop { if glassBack.effect != nil { glassBack.effect = nil } } else if !(glassBack.effect is UIGlassEffect) {
            glassBack.effect = UIGlassEffect(style: .regular)
        }
        glassBack.isHidden = desktop
        veil.isHidden = desktop   // L13: the Desktop Look's panel is solid already
        veil.backgroundColor = ChatPalette.popupVeil
        // [mac] Stress test 2026-10-31: the Desktop Look's panel is the raised surface with the stronger line, over a
        // shadow dark enough to read on a dark page. In the editor colour with the pane line it was the page's own
        // colour, so the panel had no edge over the page behind it.
        let dark = traitCollection.userInterfaceStyle == .dark
        panel.backgroundColor = desktop ? ChatPalette.elevated : .clear
        panel.layer.cornerRadius = desktop ? HQShape.desktopRadius(.sheet) : Self.glassRadius
        // [macpass] 2026-11-14: in the iOS look the glass under a 94 % page-coloured veil had no edge at all on a dark
        // page (black on black): the results seemed to float, a heading at the foot hung in the air. The sidebar's
        // glass panel has the same hairline (`MacSidebar`, `cardEdge`).
        panel.layer.borderWidth = desktop ? 1 : HQShape.pixel(traitCollection.displayScale)
        panel.layer.borderColor = (desktop ? ChatPalette.strokePrimary : HQPalette.cardEdge).resolvedColor(with: traitCollection).cgColor
        panel.layer.shadowOpacity = desktop ? (dark ? 0.6 : 0.25) : 0   // under see-through glass a drawn shadow would darken it
        fieldBox.backgroundColor = desktop ? ChatPalette.editor : Self.well
        fieldBox.layer.cornerRadius = desktop ? DesktopRows.radius : 8
        ring()
    }

    /// The field's well on the glass: a shade, so the box reads as a field without a solid grey slab.
    private nonisolated static let well = UIColor { @Sendable traits in
        UIColor.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.1 : 0.05)
    }

    /// The field's edge, as the app's other search fields draw theirs (`DesktopSearch`): the Desktop Look's 1 pt line,
    /// and in the iOS look the well alone. [keys] Mac UI check 2026-11-13 (V35, L13): the 2 pt accent ring while it
    /// had the caret (always, while the panel is up) was the hardest line on the window; the caret says where typing goes.
    private func ring() {
        let desktop = Theme.isDesktop
        fieldBox.layer.borderColor = ChatPalette.strokeSecondary.resolvedColor(with: traitCollection).cgColor
        fieldBox.layer.borderWidth = desktop ? HQShape.hairline : 0
    }

    // MARK: Results

    private func sizeTable() {
        let topOffset = max(Self.topRoom(view.bounds.height), view.safeAreaInsets.top + dp(60))
        let fieldH = max(fieldBox.bounds.height, ceil(HQFont.preferred(.body).lineHeight) + MacIdiom.pt(20))
        let chrome = topOffset + 12 + fieldH + 6 + 6 + max(view.safeAreaInsets.bottom, 0) + 16
        let room = min(max(view.bounds.height - chrome, 100), 460)
        tableHeight.constant = groups.isEmpty ? dp(80) : min(room, table.contentSize.height + dp(6))
    }

    private func typed(expandingSessions: Bool = false) {
        let query = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        queryTerms = MoreSearch.normalize(query).split(separator: " ").map(String.init)
        let previous = marked
        groups = search.distinguishingSessionTimes(in: query.isEmpty ? search.recent() : search.results(for: query, allSessions: expandingSessions))
        if !query.isEmpty { groups = Self.withCommands(groups, commands: commands, query: query) }   // [one-table]
        let start = MoreSearch.startRow(groups, query: query)   // [Mac AAA 2026-11-16] an exact name first
        marked = IndexPath(row: start.row, section: start.section)
        if expandingSessions, groups.indices.contains(previous.section),
           groups[previous.section].kind == .sessions, groups[previous.section].rows.indices.contains(previous.row) {
            marked = previous
        }
        table.reloadData()
        table.backgroundView = groups.isEmpty ? emptyNote(query) : nil
        sizeTable()
        view.layoutIfNeeded()
        sizeTable()
        if !groups.isEmpty { table.scrollToRow(at: marked, at: .none, animated: false) }
    }

    private func emptyNote(_ query: String) -> UIView {
        let note = UILabel()
        note.text = query.isEmpty ? "No recent chats" : "No results for \u{201C}\(query)\u{201D}"
        note.font = HQFont.preferred(.callout)
        note.textColor = HQPalette.label2
        note.textAlignment = .center
        return note
    }

    func numberOfSections(in tableView: UITableView) -> Int { groups.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let group = groups[section]
        return group.rows.count + (group.showAll == nil ? 0 : 1)
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { .leastNormalMagnitude }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Recent" : groups[section].kind.title
    }

    /// [mac] Mac polish #63: a heading is the look's section label: the Desktop Look's tracked capitals, as every other
    /// heading in that look, and More's search headings (`hqMacSectionHeader`) in the iOS look.
    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let header = view as? UITableViewHeaderFooterView,
              let title = self.tableView(tableView, titleForHeaderInSection: section) else { return }
        header.contentConfiguration = HQSectionHeaderStyle.content(title)   // [design-study step 2] the one section header
        header.accessibilityLabel = title
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        let group = groups[indexPath.section]
        var content = UIListContentConfiguration.subtitleCell().hqScaled()
        if group.rows.indices.contains(indexPath.row) {
            let item = group.rows[indexPath.row]
            content.attributedText = MoreSearchUI.emphasized(item.title, terms: queryTerms, font: HQFont.preferred(.body), weight: .semibold)
            content.textProperties.color = HQPalette.label
            if !item.detail.isEmpty { content.secondaryAttributedText = MoreSearchUI.emphasized(item.detail, terms: queryTerms, font: HQFont.preferred(.footnote), weight: .semibold) }
            content.secondaryTextProperties.color = HQPalette.label2
            content.secondaryTextProperties.numberOfLines = 1
            let picture = search.quickPicture(group.kind, item, side: 24, traits: tableView.traitCollection)
            content.image = picture.image
            if picture.glyph { content.imageProperties.tintColor = HQPalette.label2 }
            cell.accessibilityIdentifier = "open-quickly.\(group.kind.rawValue).\(item.id)"
        } else {
            content.text = "Show all \(group.total) sessions"
            content.textProperties.font = HQFont.preferred(.body)
            content.textProperties.color = HQPalette.tintText
            content.image = UIImage(systemName: "ellipsis")
            content.imageProperties.tintColor = HQPalette.tintText
            cell.accessibilityIdentifier = "open-quickly.sessions.show-all"
        }
        // [one-table] A command's key (and an action's, New Chat's ⌘N) as a keycap at the row's end.
        let keys = group.rows.indices.contains(indexPath.row) ? group.rows[indexPath.row].keys : nil
        if let keys {
            let cap = (cell.accessoryView as? MacKeycap) ?? MacKeycap()
            cap.keys = keys
            cell.accessoryView = cap
        } else {
            cell.accessoryView = nil
        }
        content.imageProperties.maximumSize = CGSize(width: dp(24), height: dp(24))
        content.imageProperties.reservedLayoutSize = CGSize(width: dp(24), height: dp(24))
        content.imageToTextPadding = dp(12)
        cell.contentConfiguration = content
        mark(cell, selected: indexPath == marked)
        return cell
    }

    private func mark(_ cell: UITableViewCell?, selected: Bool) {
        guard let cell else { return }
        cell.backgroundConfiguration = rowBackground(selected)
        if selected { cell.accessibilityTraits.insert(.selected) } else { cell.accessibilityTraits.remove(.selected) }
    }

    /// The marked row: the window's selection (`MacSelection`), in the accent, as the field has the focus.
    private func rowBackground(_ marked: Bool) -> UIBackgroundConfiguration {
        var background = UIBackgroundConfiguration.clear()
        if marked {
            background.backgroundColor = MacSelection.accent
            background.cornerRadius = MacSelection.radius
        }
        return background
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        marked = indexPath
        openMarked()
    }

    // MARK: Keys

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(moveUp)),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(moveDown)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close)),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }   // before the field's own caret moves
        return commands
    }

    /// Only a pointer that moved: the panel opening under a resting pointer leaves the first result marked.
    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer.state == .changed, let path = table.indexPathForRow(at: recognizer.location(in: table)),
              path != marked else { return }
        let old = marked
        marked = path
        for p in [old, path] { mark(table.cellForRow(at: p), selected: p == path) }
    }

    @objc private func moveUp() { move(by: -1) }
    @objc private func moveDown() { move(by: 1) }

    private func move(by step: Int) {
        guard groups.indices.contains(marked.section) else { return }
        var section = marked.section
        var row = marked.row + step
        if row < 0 {
            guard section > 0 else { return }
            section -= 1
            row = table.numberOfRows(inSection: section) - 1
        } else if row >= table.numberOfRows(inSection: section) {
            guard section + 1 < groups.count else { return }
            section += 1
            row = 0
        }
        let next = IndexPath(row: row, section: section)
        let old = marked
        marked = next
        for path in [old, next] { mark(table.cellForRow(at: path), selected: path == next) }
        let group = groups[next.section]
        let words: [String]
        if group.rows.indices.contains(next.row) {
            let item = group.rows[next.row]
            words = [item.title, item.detail, "\(next.row + 1) of \(group.total)"]
        } else {
            words = ["Show all \(group.total) sessions"]
        }
        HQAnnounce.say(words.filter { !$0.isEmpty }.joined(separator: ", "))
        table.scrollToRow(at: next, at: .none, animated: false)
    }

    private func openMarked() {
        guard groups.indices.contains(marked.section) else { return }
        let group = groups[marked.section]
        guard group.rows.indices.contains(marked.row) else {
            if group.showAll != nil { typed(expandingSessions: true) }
            return
        }
        let kind = groups[marked.section].kind
        let item = groups[marked.section].rows[marked.row]
        AppLog.note("keys", "open quickly: \(kind.rawValue)")
        if kind == .commands, let index = Int(item.id.dropFirst(Self.commandPrefix.count)), commands.indices.contains(index) {
            let command = commands[index].command
            dismiss(animated: false) { Self.run(command) }
            return
        }
        dismiss(animated: false) { [search, showMore, ownTab] in   // [mac-feel] at once: Return no longer waits for a fade-out
            if ownTab(kind, item) { return }
            showMore()
            search.open(kind, item)
        }
    }

    #if DEBUG
    /// MacShots' nav tour: the panel on show opens its marked row, as Return would.
    static func debugOpenMarked() { shown?.openMarked() }
    /// [all-gateways] Demo capture helper: fills the search field and refreshes results.
    static func debugSetQuery(_ text: String) {
        guard let shown else { return }
        shown.field.text = text
        shown.typed()
    }
    #endif

    /// [mac-feel] Fading out after Esc or a click outside (`hqHidePanel`).
    private var closing = false
    /// [mac-feel] The fade-in played (once: not again when a sheet over the panel goes).
    private var fadedIn = false

    @objc private func close() {
        guard !closing else { return }
        closing = true
        hqHidePanel()
    }

    @objc private func tappedOutside(_ recognizer: UITapGestureRecognizer) {
        if !panel.bounds.contains(recognizer.location(in: panel)) { close() }
    }
}
#endif

#if targetEnvironment(macCatalyst)
extension MacOpenQuickly {
    static let commandPrefix = "command-"

    /// [one-table] Owner 2026-12-05 (Grok Bot design study, step 4): the menu bar's commands (`KeyCommands.table`),
    /// named for this moment by `validate`, the ones it hides or dims left out. Not Open Quickly itself, and not
    /// Escape's (it names the step it would take with the panel up).
    static func commandList() -> [(menu: String, command: UIKeyCommand)] {
        let delegate = UIApplication.shared.delegate as? AppDelegate
        return KeyCommands.tableCommands().filter { entry in
            let command = entry.command
            guard command.action != KeyCommands.openQuickly, command.action != KeyCommands.escape else { return false }
            delegate?.validate(command)
            return !command.attributes.contains(.hidden) && !command.attributes.contains(.disabled)
                && !command.title.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// The results with the commands that match `query` after them ("Commands"), each with its key; an action that
    /// is also a command (New Chat) shows its key on its own row and is not listed twice.
    static func withCommands(_ groups: [MoreSearch.Group], commands: [(menu: String, command: UIKeyCommand)],
                             query: String) -> [MoreSearch.Group] {
        var out = groups
        func keys(_ command: UIKeyCommand) -> String? { command.input.map { KeyCommands.keyName($0, command.modifierFlags) } }
        var shown = Set<String>()
        for g in out.indices {
            for r in out[g].rows.indices {
                let title = MoreSearch.normalize(out[g].rows[r].title)
                shown.insert(title)
                guard out[g].kind == .actions, out[g].rows[r].keys == nil,
                      let match = commands.first(where: { MoreSearch.normalize($0.command.title.replacingOccurrences(of: "…", with: "")) == title })
                else { continue }
                out[g].rows[r].keys = keys(match.command)
            }
        }
        let items = commands.enumerated().compactMap { n, entry -> MoreSearch.Item? in
            let title = entry.command.title
            guard !shown.contains(MoreSearch.normalize(title.replacingOccurrences(of: "…", with: ""))) else { return nil }
            return MoreSearch.Item(id: commandPrefix + String(n), title: title, detail: entry.menu,
                                   keywords: [entry.menu], symbol: "command", keys: keys(entry.command))
        }
        let ranked = MoreSearch.rank(items, query: query)
        if !ranked.isEmpty {
            out.append(MoreSearch.Group(kind: .commands, rows: Array(ranked.prefix(MoreSearch.limit)), total: ranked.count))
        }
        return out
    }

    /// Runs a command as its menu item would: up the responder chain from the window's first responder, the item
    /// itself the sender (a tab's number and a Chat menu row ride on its `propertyList`).
    static func run(_ command: UIKeyCommand) {
        guard let action = command.action else { return }
        AppLog.note("keys", "open quickly: command \(NSStringFromSelector(action))")
        UIApplication.shared.sendAction(action, to: nil, from: command, for: nil)
    }
}

/// [one-table] A key drawn as a keycap ("⇧⌘L") at the end of an Open Quickly row: the label-2 ink on a faint fill.
final class MacKeycap: UILabel {
    var keys: String = "" {
        didSet {
            text = keys
            accessibilityLabel = KeyShortcutsSheet.spokenKey(keys)
            sizeToFit()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = HQFont.preferred(.footnote)
        textColor = HQPalette.label2
        textAlignment = .center
        backgroundColor = HQPalette.label.withAlphaComponent(HQAlpha.selected)
        layer.cornerRadius = HQRadius.chip
        layer.cornerCurve = .continuous
        clipsToBounds = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (cap: MacKeycap, _) in
            cap.backgroundColor = HQPalette.label.withAlphaComponent(HQAlpha.selected)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: ceil(size.width) + 2 * dp(HQSpace.s6), height: ceil(size.height) + 2 * dp(HQSpace.s2))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { intrinsicContentSize }
}

extension MacOpenQuickly {
    /// [mac-audit G] Mac audit #15: a chat result opens from Sessions (its row marked there), a bot from Bots, a tab
    /// result shows that tab, each picked as a sidebar click picks it (the right pane follows). False: a page, a
    /// setting, an action, or a list hidden from the sidebar (Settings › Tabs): it opens from More's stack as before.
    static func openOnOwnTab(_ root: MainTabController, _ kind: MoreSearch.Kind, _ item: MoreSearch.Item) -> Bool {
        func pick(_ tab: UIViewController) {
            guard root.selectedViewController !== tab else { return }
            if let split = root.split { split.switchPlace(to: tab) { root.pick(tab) } } else { root.pick(tab) }
        }
        switch kind {
        case .sessions:
            guard let tab = root.controller(for: .sessions),
                  let session = root.services.sessions.first(where: { $0.profile + "|" + $0.id == item.id }) else { return false }
            pick(tab)
            root.sessionsViewController.openChat(session)
            return true
        case .bots:
            let profile = item.profile ?? ScopedBotKey(wireKey: item.id)?.profile ?? item.id
            if let accountId = item.accountId, let appModel = root.services as? AppModel, accountId != appModel.account?.id {
                appModel.focusGatewayForUnifiedOpen(accountId: accountId, from: root) {
                    if let tab = root.controller(for: .bots) { pick(tab) }
                    root.botsViewController.open(profile)
                }
                return true
            }
            guard let tab = root.controller(for: .bots), root.services.bots.contains(where: { $0.id == profile }) else { return false }
            pick(tab)
            root.botsViewController.open(profile)
            return true
        case .goTo:
            if item.id.hasPrefix("tab-"), let index = Int(item.id.dropFirst(4)), root.placedTabs.indices.contains(index) {
                pick(root.placedTabs[index])
                return true
            }
            // [keys] Mac UI check 2026-11-13 (K4): More is out of sight on the Mac, so a page opened on its stack showed
            // with no sidebar row marked. A page that is a Tool (or a place) opens as its sidebar row's click opens it; a
            // page that lives in the Settings window opens there, as its row in that window does.
            if let tab = toolTab(root, item.id) {
                pick(tab)
                (tab as? UINavigationController)?.popToRootViewController(animated: false)
                return true
            }
            guard let page = settingsWindowPage(root, item.id) else { return false }
            if let section = page.section { return MacSettingsWindow.open(section: section, then: page.open) }
            return MacSettingsWindow.open()
        case .settings:
            // K4: a setting opens in-window Settings (⌘,), as Settings' own search opens it: a row on its
            // page is scrolled to and marked, any other setting's page opens in the detail pane.
            guard let entry = SettingsSearch.index().first(where: { $0.id == item.id }) else { return false }
            return MacSettingsWindow.open { router in
                if let controller = MacSettingsWindow.controller {
                    controller.open(target: entry.target)
                    return
                }
                let target: SettingsSearchEntry.Target
                if entry.target == .root("attachment-limit") {
                    target = .root("row:attachment-limit")
                } else if entry.target == .root("sound-picker") {
                    let soundOn = MacSettingsWindow.root?.model.completionSound ?? false
                    target = .root(soundOn ? "row:sound" : "row:completion-sound")
                } else {
                    target = entry.target
                }
                if case .root(let id) = target, id.hasPrefix("row:") {
                    MacSettingsWindow.root?.reveal(id)
                } else {
                    SettingsNavigator.open(target, router: router, actions: SettingsFileActions(router: router))
                }
            }
        case .actions:
            return runAction(root, item.id, pick: pick)
        case .commands:
            return false   // run by the panel itself (`run`)
        }
    }

    /// The Tool (or place) showing More page `id`, as the sidebar lists it (`PagesTabs.pageTabs`).
    private static func toolTab(_ root: MainTabController, _ id: String) -> UIViewController? {
        root.placedTabs.first { $0.tabBarItem.accessibilityIdentifier == "tab-page-\(id)" }
    }

    /// A More page that lives in Settings on the Mac: its sidebar section and any child push. Nil for any other page.
    static func settingsWindowPage(_ root: MainTabController, _ id: String)
        -> (section: MacSettingsSection?, open: ((SettingsRouter) -> Void)?)? {
        switch id {
        case PagesTabs.settingsRowID:
            return (nil, nil)
        case "passwords":
            return (.passwords, nil)
        case "capabilities":
            return (.capabilities, nil)
        case "connectors", ComposioRow.id:
            return (.capabilities, { SettingsNavigator.openRoot(id, router: $0) })
        case "profiles", "messaging", "webhooks", "import-sessions":
            guard root.pages?.moreSections().flatMap({ $0.rows() }).contains(where: { $0.id == id }) == true else { return nil }
            return (.more(id), nil)
        default:
            if root.pages?.account?.isOpenClaw == true,
               SettingsRootView.movedFromMore().contains(where: { $0.id == id }) {
                return (.more(id), nil)
            }
            return nil
        }
    }

    /// K3, K4: an action result run where its own key, button or sidebar row runs it, not from More's hidden stack.
    /// False: More's own (`MoreSearchUI.run`).
    private static func runAction(_ root: MainTabController, _ id: String, pick: (UIViewController) -> Void) -> Bool {
        switch id {
        case "new-chat":
            // File › New Chat (⌘N): its bot and project, the right pane following (the result used the first bot).
            guard let app = UIApplication.shared.delegate as? AppDelegate else { return false }
            app.hqNewChat(nil)
            return true
        case "new-bot":
            // The sidebar's + New Bot.
            guard let organizer = root.botsViewController.organizer else { return false }
            organizer.newBot()
            return true
        case "new-task":
            guard let tab = root.placedTabs.first(where: { ($0 as? UINavigationController)?.viewControllers.first is KanbanViewController }),
                  let stack = tab as? UINavigationController, let board = stack.viewControllers.first as? KanbanViewController else { return false }
            pick(tab)
            stack.popToRootViewController(animated: false)
            DispatchQueue.main.async { board.newTask() }
            return true
        case "restart-gateway", "update-hermes":
            // Status & Maintenance, the sidebar's Tool, where both are.
            guard let tab = toolTab(root, "command-center") else { return false }
            pick(tab)
            (tab as? UINavigationController)?.popToRootViewController(animated: false)
            return true
        case "perf-logs":
            return MacSettingsWindow.open(section: .about)
        default:
            return false
        }
    }
}
#endif

#if targetEnvironment(macCatalyst)
extension UIViewController {
    /// [mac-feel] Shows a Mac panel over the window (⌘K, Commands, Models). It is presented at once, so its field has
    /// the caret from the first frame and a key typed straight after the shortcut lands in it; the panel fades in on
    /// its own once it is on screen (`hqPanelAppeared`). The system's cross-dissolve gave the caret only when it ended and dropped the keys typed before then.
    func hqShowPanel(_ panel: UIViewController) {
        present(panel, animated: false)
    }

    /// [mac-feel] From the panel's `viewDidAppear`: its short fade-in. On what the panel holds, where the layers are in
    /// the window (a fade added before that never played) and UIKit's own end of the presentation leaves them alone.
    func hqPanelAppeared() {
        view.subviews.forEach { $0.hqFadeIn() }
    }

    /// [mac-feel] The panel on show goes without a pick (Esc, a click outside): a short fade of its own, taking no more
    /// clicks. A pick does not come here: it dismisses at once, so what was picked opens without waiting for a fade.
    func hqHidePanel(then done: (() -> Void)? = nil) {
        view.isUserInteractionEnabled = false
        view.hqFadeOut {
            guard self.presentingViewController != nil, !self.isBeingDismissed else { done?(); return }
            self.dismiss(animated: false, completion: done)
        }
    }
}
#endif
