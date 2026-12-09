// [openclaw-look] The chat's Task progress card (owner, 2026-12-08): OpenClaw's progress card for the chat's own
// session, docked above the message box the way the queue card is. One layout, two skins: a hairline card with a
// ruled Item / State table in the OpenClaw Look, a filled round card with an inset list in the Native look. Folded to
// one line on the iPhone ("Task progress  3 of 5 · Build the Mac download"), open on the Mac ("3 of 5 · Updated 2m
// ago", the notes, then the table), with refresh, dismiss and fold buttons when open.
//
// It reads the same `progressCard` state the Dashboards page loads and listens to (`progressCard.get`,
// `progressCard.refresh`, the live `progressCard.changed` event), parsed by the one function below.

import UIKit

extension OpenClawDashboardsModel {
    /// A `progressCard.get` / `progressCard.put` reply as the card's state (nil when the session has no card).
    /// Shared by the Dashboards page and the chat's Task progress card.
    static func progressCardState(from res: JSONValue) -> ProgressCardState? {
        guard let card = res["card"], card.object != nil else { return nil }
        let steps: [ProgressStep] = (card["steps"]?.array ?? []).enumerated().compactMap { idx, st in
            guard let text = RosterText.trimmed(st["step"]) else { return nil }
            return ProgressStep(index: idx, step: text, status: st["status"]?.string ?? "pending")
        }
        return ProgressCardState(
            revision: max(1, card["revision"]?.int ?? 1),
            updatedAtMs: card["updatedAt"]?.double ?? 0,
            markdown: card["markdown"]?.string ?? "",
            steps: steps
        )
    }
}

/// The card's words (the web's: "Task progress", "3 of 5", "Updated 2m ago", Item / State).
enum ChatProgressWords {
    typealias Step = OpenClawDashboardsModel.ProgressStep

    static let title = "Task progress"

    /// "3 of 5": the steps done out of all of them (nil with no steps).
    static func count(_ steps: [Step]) -> String? {
        guard !steps.isEmpty else { return nil }
        return "\(steps.filter { $0.status == "completed" }.count) of \(steps.count)"
    }

    /// The step in hand for the folded line: the one being worked on, else the next one not started, else "Done".
    static func current(_ steps: [Step]) -> String? {
        guard !steps.isEmpty else { return nil }
        if let now = steps.first(where: { $0.status == "in_progress" }) { return now.step }
        if let next = steps.first(where: { $0.status != "completed" }) { return next.step }
        return "Done"
    }

    static func state(_ status: String) -> String {
        switch status {
        case "completed": return "Done"
        case "in_progress": return "In progress"
        default: return "Not started"
        }
    }

    /// "Updated 2m ago" (nil when the gateway gave no time).
    static func updated(_ ms: Double, now: Date = Date()) -> String? {
        guard ms > 0 else { return nil }
        return "Updated \(OpenClawActivityWords.ago(ms, now: now))"
    }

    /// The one line beside the title: "3 of 5 · Build the Mac download" folded, "3 of 5 · Updated 2m ago" open.
    static func line(_ card: OpenClawDashboardsModel.ProgressCardState, open: Bool, now: Date = Date()) -> String {
        let second = open ? updated(card.updatedAtMs, now: now) : current(card.steps)
        return [count(card.steps), second].compactMap { $0 }.joined(separator: " · ")
    }

    /// The card's notes without what the table already shows: checklist lines and headings are left out, and the
    /// rest reads as plain sentences.
    static func notes(_ markdown: String) -> String {
        markdown.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                guard !line.isEmpty, !line.hasPrefix("#") else { return false }
                let item = line.drop { "-*+ ".contains($0) }
                return !(item.hasPrefix("[") && item.dropFirst(2).hasPrefix("]"))
            }
            .map { $0.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "") }
            .joined(separator: " ")
    }
}

/// The chat's progress card as the gateway has it: read once, read again on `progressCard.changed` and on every
/// reconnect. Only an OpenClaw gateway keeps one; the chat screen makes this store for those chats alone.
@MainActor
final class ChatProgressStore {
    typealias Card = OpenClawDashboardsModel.ProgressCardState

    let sessionKey: String
    private let client: any GatewayClient
    private let agentId: String?
    private(set) var card: Card?
    private(set) var refreshing = false
    /// The gateway keeps no progress cards (an older OpenClaw): nothing is asked again.
    private var unsupported = false
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?
    private var watches: [Task<Void, Never>] = []

    /// Cards closed with ✕, by session: the revision that was closed. A newer revision shows the card again.
    private static var dismissed: [String: Int] = [:]

    init(client: any GatewayClient, sessionKey: String, agentId: String?) {
        self.client = client
        self.sessionKey = sessionKey
        self.agentId = agentId.flatMap { $0.isEmpty ? nil : $0 }
    }

    isolated deinit { watches.forEach { $0.cancel() } }

    /// The card to draw: nil while it is closed, empty or not there.
    var shownCard: Card? {
        guard let card, !card.steps.isEmpty || !ChatProgressWords.notes(card.markdown).isEmpty,
              Self.dismissed[sessionKey] != card.revision else { return nil }
        return card
    }

    /// Whether this device may ask the bot to write the card again (the Dashboards page's rule).
    var canRefresh: Bool {
        guard let h = client.openClawHandshakeInfo, h.isPopulated else { return true }
        return h.supportsMethod("progressCard.refresh") && h.hasScope("operator.write", method: "progressCard.refresh")
    }

    func start() {
        guard watches.isEmpty else { return }
        #if DEBUG
        if let sample = Self.debugSample {
            card = sample
            onChange?()
            return
        }
        #endif
        let key = sessionKey
        if let native = client as? any OpenClawNativeRPC {
            // The handshake arrives at once and again on every reconnect: the card is read each time.
            watches.append(Task { [weak self] in
                for await _ in native.handshakeUpdates() {
                    if Task.isCancelled { break }
                    await self?.load()
                }
            })
            watches.append(Task { [weak self] in
                for await event in native.openClawEvents(matching: ["progressCard.changed"]) {
                    if Task.isCancelled { break }
                    let named = event.payload["sessionKey"]?.string ?? ""
                    guard named.isEmpty || named == key else { continue }
                    await self?.load()
                }
            })
        } else {
            watches.append(Task { [weak self] in
                await self?.load()
                guard let client = self?.client else { return }
                for await event in client.events(matching: ["openclaw.event.progressCard.changed"]) {
                    if Task.isCancelled { break }
                    let named = event.payload["sessionKey"]?.string ?? ""
                    guard named.isEmpty || named == key else { continue }
                    await self?.load()
                }
            })
        }
    }

    func stop() {
        watches.forEach { $0.cancel() }
        watches = []
    }

    private var params: [String: JSONValue] {
        var out: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if let agentId { out["agentId"] = .string(agentId) }
        return out
    }

    func load() async {
        guard !unsupported else { return }
        if let h = client.openClawHandshakeInfo, h.isPopulated, !h.supportsMethod("progressCard.get") {
            unsupported = true
            set(nil)
            return
        }
        do {
            let res = try await client.openClawNativeRequest("progressCard.get", params: .object(params), timeout: .seconds(12))
            set(OpenClawDashboardsModel.progressCardState(from: res))
        } catch {
            // A failed read keeps what is shown (the gateway dropped for a moment); only "no such method" clears it.
            if OpenClawErrors.isUnknownMethod(error) {
                unsupported = true
                set(nil)
            }
        }
    }

    private func set(_ next: Card?) {
        guard next != card else { return }
        card = next
        onChange?()
    }

    /// Refresh: asks the bot to write the card again, then reads it.
    func refresh() async {
        guard !refreshing, !unsupported else { return }
        refreshing = true
        onChange?()
        defer {
            refreshing = false
            onChange?()
        }
        var asked = params
        asked["idempotencyKey"] = .string(UUID().uuidString)
        do {
            _ = try await client.openClawNativeRequest("progressCard.refresh", params: .object(asked), timeout: .seconds(20))
            await load()
        } catch {
            onError?(OpenClawErrors.message(for: error))
        }
    }

    /// ✕: the card goes away on this device until the bot changes it.
    func dismiss() {
        guard let card else { return }
        Self.dismissed[sessionKey] = card.revision
        onChange?()
    }

    #if DEBUG
    /// `-HQDebugProgressCard YES`: the mockup's five steps, for looking at the card without a gateway that has one.
    static var debugOn: Bool { UserDefaults.standard.bool(forKey: "HQDebugProgressCard") }

    private static var debugSample: Card? {
        guard debugOn else { return nil }
        let steps: [(String, String)] = [
            ("Version set to 0.9.90", "completed"), ("Unit tests", "completed"), ("Leak check", "completed"),
            ("Build the Mac download", "in_progress"), ("Publish release notes", "pending"),
        ]
        return Card(revision: 1, updatedAtMs: (Date().timeIntervalSince1970 - 120) * 1000,
                    markdown: "Status: waiting on the owner. Two images need a look before the build.",
                    steps: steps.enumerated().map { .init(index: $0.offset, step: $0.element.0, status: $0.element.1) })
    }
    #endif
}

/// The card's fill, from the theme's tokens.
private nonisolated enum ProgressFill {
    /// The OpenClaw Look's card (the pages' card colour).
    static let card = ThemedColor.make(\.groupedCard)
    /// The Native look's fill: the grouped page's grey in light (a white card on the white chat page would not
    /// read), the grouped card's in dark.
    static let native = UIColor { @Sendable traits in
        (traits.userInterfaceStyle == .dark ? card : ChatPalette.grouped).resolvedColor(with: traits)
    }
}

/// The docked card. The chat screen feeds it (`update`), folds it while something else is up over the message box
/// (`held`), and lays the dock out again when it opens or folds (`onResize`).
final class ChatProgressCard: UIView {
    typealias Card = OpenClawDashboardsModel.ProgressCardState

    var onRefresh: (() -> Void)?
    var onDismiss: (() -> Void)?
    /// The card's height changed by itself (opened, folded): the screen lays the dock out again.
    var onResize: (() -> Void)?

    private(set) var card: Card?
    private var refreshing = false
    private var canRefresh = false
    /// An approval, a question, the reply banner or a memo recording is up: the card keeps to its one line.
    var held = false {
        didSet {
            // No card (every Hermes chat): nothing to fold, so no rebuild and no dock layout.
            guard held != oldValue, card != nil else { return }
            let was = oldValue ? false : wantsOpen
            if was != open { rebuild(); onResize?() } else if card != nil { syncHeader() }
        }
    }
    /// The person's own choice (remembered); until they make one, folded on the iPhone and open on the Mac.
    private var wantsOpen: Bool {
        get { (UserDefaults.standard.object(forKey: Self.openKey) as? Bool) ?? DeviceWord.isMac }
        set { UserDefaults.standard.set(newValue, forKey: Self.openKey) }
    }
    private static let openKey = "chat.progress.open"
    var open: Bool { wantsOpen && !held }
    var hasContent: Bool { card != nil }

    private let box = UIView()
    private let stack = UIStackView()
    private let header = ProgressHeader()
    private let headerRow = UIStackView()
    private let ring = ProgressRing()
    private let titleLabel = UILabel()
    private let lineLabel = UILabel()
    private lazy var refreshButton = iconButton("arrow.clockwise", label: "Refresh task progress", id: "chat.progress.refresh") { [weak self] in
        self?.onRefresh?()
    }
    private lazy var dismissButton = iconButton("xmark", label: "Dismiss task progress", id: "chat.progress.dismiss") { [weak self] in
        self?.onDismiss?()
    }
    private let chevron = UIImageView()
    private var bodyHeight: NSLayoutConstraint?
    private var clock: Timer?
    private var themeWatch: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "chat.progress"
        box.translatesAutoresizingMaskIntoConstraints = false
        box.layer.cornerCurve = .continuous
        box.clipsToBounds = true   // folded to zero height by the screen, the rows are cut here
        addSubview(box)
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)

        titleLabel.text = ChatProgressWords.title
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ChatPalette.label
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        lineLabel.adjustsFontForContentSizeCategory = true
        lineLabel.textColor = ChatPalette.label2
        lineLabel.lineBreakMode = .byTruncatingTail
        lineLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        lineLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chevron.tintColor = ChatPalette.label2
        chevron.contentMode = .center
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        ring.setContentHuggingPriority(.required, for: .horizontal)

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = dp(8)
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        for part in [ring, titleLabel, lineLabel, refreshButton, dismissButton, chevron] as [UIView] { headerRow.addArrangedSubview(part) }
        headerRow.setCustomSpacing(dp(2), after: refreshButton)
        headerRow.setCustomSpacing(dp(4), after: dismissButton)
        header.addSubview(headerRow)
        header.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .touchUpInside)
        header.addInteraction(UIContextMenuInteraction(delegate: self))
        header.accessibilityIdentifier = "chat.progress.header"
        stack.addArrangedSubview(header)

        let top = stack.topAnchor.constraint(equalTo: box.topAnchor)
        top.priority = .init(999)
        // Collapsed to zero height while there is no card: the content gives way instead of fighting the collapse.
        let bottom = stack.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        bottom.priority = .init(999)
        let headerBottom = headerRow.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -dp(4))
        headerBottom.priority = .init(999)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            top, bottom,
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            headerRow.topAnchor.constraint(equalTo: header.topAnchor, constant: dp(4)),
            headerBottom,
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: dp(12)),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -dp(10)),
            headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: dp(30)),
            ring.widthAnchor.constraint(equalToConstant: dp(14)),
            ring.heightAnchor.constraint(equalToConstant: dp(14)),
            chevron.widthAnchor.constraint(equalToConstant: dp(22)),
        ])
        applyLook()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (card: ChatProgressCard, _) in
            card.applyLook()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (card: ChatProgressCard, _) in
            guard card.card != nil else { return }
            card.rebuild()
            card.onResize?()
        }
        // The look's switch, a skin or Corners changed: the outline, the corners and the table follow.
        themeWatch = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.card == nil { self.applyLook(); return }   // a Hermes chat's empty card: no dock layout
                self.rebuild()
                self.onResize?()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved),
                                               name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        clock?.invalidate()
        if let themeWatch { NotificationCenter.default.removeObserver(themeWatch) }
    }

    @objc private func keyboardMoved() { if bodyHeight != nil { setNeedsLayout() } }

    // MARK: State

    /// Shows `card` (nil = no card). Returns whether anything changed.
    @discardableResult
    func update(_ card: Card?, refreshing: Bool, canRefresh: Bool) -> Bool {
        guard card != self.card || refreshing != self.refreshing || canRefresh != self.canRefresh else { return false }
        let onlyBusy = card == self.card && canRefresh == self.canRefresh
        self.card = card
        self.refreshing = refreshing
        self.canRefresh = canRefresh
        if onlyBusy { syncHeader() } else { rebuild() }
        return true
    }

    private func toggle() {
        // Held to its one line (a question, an approval or the reply banner is up): it opens again by itself after.
        guard !held, card != nil else { return }
        Haptics.play(.selection)
        wantsOpen.toggle()
        rebuild()
        onResize?()
        HQAnnounce.say(open ? "Task progress opened" : "Task progress folded")
    }

    // MARK: Look

    private func applyLook() {
        let look = Theme.isDesktop
        box.backgroundColor = look ? ProgressFill.card : ProgressFill.native
        box.layer.cornerRadius = look ? OCLook.radius(.card) : dp(DeviceWord.isMac ? 16 : 20)
        box.layer.borderWidth = look ? 1 : 0
        box.layer.borderColor = look ? ChatPalette.strokePrimary.resolvedColor(with: traitCollection).cgColor : nil
        for case let table as ProgressTable in stack.arrangedSubviews.flatMap(Self.tables) { table.applyLook(traitCollection) }
    }

    private static func tables(_ view: UIView) -> [UIView] {
        view is ProgressTable ? [view] : view.subviews.flatMap(tables)
    }

    private func syncHeader() {
        guard let card else { return }
        let open = self.open
        // `face`, not `system`: a preferred font's size already carries UI Scale (`system` would scale it twice).
        titleLabel.font = HQFont.face(ofSize: HQFont.preferred(.subheadline).pointSize, weight: .semibold)
        lineLabel.font = HQFont.preferred(.footnote)
        lineLabel.text = ChatProgressWords.line(card, open: open)
        let done = card.steps.filter { $0.status == "completed" }.count
        ring.fraction = card.steps.isEmpty ? 0 : CGFloat(done) / CGFloat(card.steps.count)
        ring.isHidden = card.steps.isEmpty
        refreshButton.isHidden = !open || !canRefresh
        refreshButton.isEnabled = !refreshing
        refreshButton.alpha = refreshing ? 0.4 : 1
        dismissButton.isHidden = !open
        // Folded, the card opens upwards; open, it folds down to its line.
        chevron.image = UIImage(systemName: open ? "chevron.down" : "chevron.up",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(12), weight: .semibold))
        chevron.alpha = held ? 0.4 : 1
        header.accessibilityLabel = [ChatProgressWords.title, lineLabel.text ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        header.accessibilityValue = open ? "Open" : "Folded"
        header.accessibilityHint = held ? nil : (open ? "Folds the card to one line" : "Shows every step")
    }

    private func rebuild() {
        for view in stack.arrangedSubviews.dropFirst() { view.removeFromSuperview() }
        bodyHeight = nil
        applyLook()
        guard let card else { return }
        syncHeader()
        guard open else { return }

        let body = UIStackView()
        body.axis = .vertical
        body.spacing = dp(8)
        body.isLayoutMarginsRelativeArrangement = true
        body.directionalLayoutMargins = NSDirectionalEdgeInsets(top: dp(2), leading: dp(12), bottom: dp(12), trailing: dp(12))
        body.translatesAutoresizingMaskIntoConstraints = false
        let notes = ChatProgressWords.notes(card.markdown)
        if !notes.isEmpty {
            let label = UILabel()
            label.font = HQFont.preferred(.subheadline)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = ChatPalette.label
            label.numberOfLines = 4
            label.text = notes
            label.accessibilityIdentifier = "chat.progress.notes"
            body.addArrangedSubview(label)
        }
        if !card.steps.isEmpty {
            let table = ProgressTable(steps: card.steps, look: Theme.isDesktop)
            table.applyLook(traitCollection)
            body.addArrangedSubview(table)
        }
        // The body scrolls inside a capped height, so a long card never takes the chat.
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.addSubview(body)
        let fit = scroll.heightAnchor.constraint(equalTo: body.heightAnchor)
        fit.priority = .defaultHigh
        let cap = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: bodyCap)
        bodyHeight = cap
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            body.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
            fit, cap,
        ])
        stack.addArrangedSubview(scroll)
    }

    /// The most the open body takes before it scrolls: 40 % of the room above the keyboard (120 pt at least).
    private var bodyCap: CGFloat {
        let most = dp(DeviceWord.isMac ? 320 : 280)
        guard let host = superview else { return most }
        let room = host.keyboardLayoutGuide.layoutFrame.minY - host.safeAreaInsets.top
        return room > 0 ? min(most, max(dp(120), room * 0.4)) : most
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let bodyHeight else { return }
        let cap = bodyCap
        guard abs(bodyHeight.constant - cap) > 0.5 else { return }
        bodyHeight.constant = cap
        DispatchQueue.main.async { [weak self] in self?.onResize?() }
    }

    /// "Updated 2m ago" keeps the time while the card is on screen.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        clock?.invalidate()
        clock = nil
        guard window != nil else { return }
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.open, !self.isHidden else { return }
                self.syncHeader()
            }
        }
    }

    private func iconButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(13), weight: .medium))
        config.baseForegroundColor = ChatPalette.label2
        config.contentInsets = .zero
        let button = ProgressIconButton(configuration: config, primaryAction: UIAction { _ in
            Haptics.play(.selection)
            action()
        }).hqPad()
        button.accessibilityLabel = label
        button.accessibilityIdentifier = id
        button.widthAnchor.constraint(equalToConstant: dp(28)).isActive = true
        button.heightAnchor.constraint(equalToConstant: dp(28)).isActive = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }
}

// The card's hold menu: what the open card's buttons do, reachable while it is folded too.
extension ChatProgressCard: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard card != nil else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var children: [UIMenuElement] = []
            if self.canRefresh {
                children.append(UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise"),
                                         attributes: self.refreshing ? .disabled : []) { [weak self] _ in self?.onRefresh?() })
            }
            children.append(UIAction(title: "Dismiss", image: UIImage(systemName: "xmark")) { [weak self] _ in self?.onDismiss?() })
            return UIMenu(children: children)
        }
    }
}

/// The header as one button (fold / open); its refresh and dismiss buttons keep their own taps.
private final class ProgressHeader: UIControl {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return hit is UIButton ? hit : self
    }

    override var isHighlighted: Bool {
        didSet { subviews.first?.alpha = isHighlighted ? 0.6 : 1 }
    }

    /// VoiceOver: the line as one button, then the two small buttons.
    override var accessibilityElements: [Any]? {
        get {
            let buttons = (subviews.first as? UIStackView)?.arrangedSubviews.filter { $0 is UIButton && !$0.isHidden } ?? []
            return [line] + buttons
        }
        set { _ = newValue }
    }

    private lazy var line: UIAccessibilityElement = {
        let element = ProgressHeaderLine(accessibilityContainer: self)
        element.host = self
        return element
    }()
}

private final class ProgressHeaderLine: UIAccessibilityElement {
    weak var host: ProgressHeader?
    override var accessibilityLabel: String? { get { host?.accessibilityLabel } set { _ = newValue } }
    override var accessibilityValue: String? { get { host?.accessibilityValue } set { _ = newValue } }
    override var accessibilityHint: String? { get { host?.accessibilityHint } set { _ = newValue } }
    override var accessibilityTraits: UIAccessibilityTraits { get { .button } set { _ = newValue } }
    override var accessibilityIdentifier: String? { get { "chat.progress.line" } set { _ = newValue } }
    override var accessibilityFrameInContainerSpace: CGRect {
        get { host?.bounds ?? .zero }
        set { _ = newValue }
    }
    override func accessibilityActivate() -> Bool {
        host?.sendActions(for: .touchUpInside)
        return host != nil
    }
}

/// A small header button whose touch target reaches 44 pt around its 28 pt glyph box.
private final class ProgressIconButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - dp(40)) / 2), dy: min(0, (bounds.height - dp(44)) / 2)).contains(point)
    }
}

/// The progress ring beside the title: the share of steps done, in the look's accent.
private final class ProgressRing: UIView {
    var fraction: CGFloat = 0 { didSet { if fraction != oldValue { setNeedsLayout() } } }
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for line in [track, arc] {
            line.fillColor = nil
            line.lineCap = .round
            layer.addSublayer(line)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (ring: ProgressRing, _) in
            ring.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(1.5, bounds.width / 8)
        let radius = (min(bounds.width, bounds.height) - width) / 2
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let start = -CGFloat.pi / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for line in [track, arc] {
            line.frame = bounds
            line.lineWidth = width
        }
        track.path = UIBezierPath(arcCenter: centre, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath
        track.strokeColor = ChatPalette.fill2OnPage.resolvedColor(with: traitCollection).cgColor
        let shown = min(1, max(0, fraction))
        arc.isHidden = shown <= 0
        arc.path = UIBezierPath(arcCenter: centre, radius: radius, startAngle: start, endAngle: start + 2 * .pi * shown, clockwise: true).cgPath
        arc.strokeColor = ChatPalette.tint.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
}

/// Item / State. OpenClaw Look: a ruled box, small-capital heads and a column rule. Native look: an inset list with
/// sentence-case heads and the state at the trailing edge in grey.
private final class ProgressTable: UIView {
    private let look: Bool
    private let rows = UIStackView()
    private var rules: [UIView] = []
    private let columnRule = UIView()
    /// The State column's share of the width.
    private static let stateShare: CGFloat = 0.4

    init(steps: [OpenClawDashboardsModel.ProgressStep], look: Bool) {
        self.look = look
        super.init(frame: .zero)
        accessibilityIdentifier = "chat.progress.table"
        rows.axis = .vertical
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        if !stacked { rows.addArrangedSubview(row(item: look ? "ITEM" : "Item", state: look ? "STATE" : "State", status: nil, stacked: false)) }
        for step in steps {
            let rule = UIView()
            rule.translatesAutoresizingMaskIntoConstraints = false
            rule.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)).isActive = true
            rules.append(rule)
            rows.addArrangedSubview(rule)
            rows.addArrangedSubview(row(item: step.step, state: ChatProgressWords.state(step.status), status: step.status, stacked: stacked))
        }
        if look {
            layer.cornerCurve = .continuous
            layer.cornerRadius = OCLook.radius(.small)
            layer.borderWidth = 1
            clipsToBounds = true
            if !stacked {
                columnRule.translatesAutoresizingMaskIntoConstraints = false
                addSubview(columnRule)
                // The rule stands at the State column's leading edge.
                let itemColumn = UILayoutGuide()
                addLayoutGuide(itemColumn)
                NSLayoutConstraint.activate([
                    itemColumn.leadingAnchor.constraint(equalTo: leadingAnchor),
                    itemColumn.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 1 - Self.stateShare),
                    columnRule.leadingAnchor.constraint(equalTo: itemColumn.trailingAnchor),
                    columnRule.topAnchor.constraint(equalTo: topAnchor),
                    columnRule.bottomAnchor.constraint(equalTo: bottomAnchor),
                    columnRule.widthAnchor.constraint(equalToConstant: 1),
                ])
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func applyLook(_ traits: UITraitCollection) {
        let line = ChatPalette.separator.resolvedColor(with: traits)
        rules.forEach { $0.backgroundColor = line }
        columnRule.backgroundColor = line
        layer.borderColor = look ? ChatPalette.strokeSecondary.resolvedColor(with: traits).cgColor : nil
    }

    /// One line of the table; `status` nil is the head.
    private func row(item: String, state: String, status: String?, stacked: Bool) -> UIView {
        let head = status == nil
        let itemLabel = UILabel()
        itemLabel.text = item
        itemLabel.numberOfLines = head ? 1 : (stacked ? 0 : 2)
        itemLabel.adjustsFontForContentSizeCategory = true
        let stateLabel = UILabel()
        stateLabel.text = state
        stateLabel.numberOfLines = head ? 1 : (stacked ? 0 : 2)
        stateLabel.adjustsFontForContentSizeCategory = true
        if head {
            let font = look ? HQFont.face(ofSize: HQFont.preferred(.caption2).pointSize, weight: .semibold) : HQFont.preferred(.footnote)
            for label in [itemLabel, stateLabel] {
                label.font = font
                label.textColor = ChatPalette.label2
            }
        } else {
            itemLabel.font = HQFont.preferred(.subheadline)
            itemLabel.textColor = status == "pending" ? ChatPalette.label2 : ChatPalette.label
            stateLabel.font = HQFont.preferred(.subheadline)
            stateLabel.textColor = look && status != "pending" ? ChatPalette.label : ChatPalette.label2
        }
        var leading: [UIView] = []
        if let status {
            let dot = UIView()
            dot.backgroundColor = status == "completed" ? ChatPalette.green : (status == "in_progress" ? ChatPalette.orange : ChatPalette.label3)
            dot.layer.cornerRadius = dp(4)
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: dp(8)).isActive = true
            dot.heightAnchor.constraint(equalToConstant: dp(8)).isActive = true
            leading.append(dot)
        }
        let itemSide = UIStackView(arrangedSubviews: leading + [itemLabel])
        itemSide.axis = .horizontal
        itemSide.alignment = .center
        itemSide.spacing = dp(8)
        let side = look ? dp(10) : 0
        let line: UIStackView
        if stacked {
            // Accessibility text sizes: the state goes under its item.
            let words = UIStackView(arrangedSubviews: [itemSide, stateLabel])
            words.axis = .vertical
            words.spacing = dp(2)
            line = words
        } else {
            line = UIStackView(arrangedSubviews: [itemSide, stateLabel])
            line.axis = .horizontal
            line.alignment = .center
            line.spacing = dp(10)
            if look {
                // Two ruled columns: the state starts at the column rule.
                stateLabel.widthAnchor.constraint(equalTo: line.widthAnchor, multiplier: Self.stateShare, constant: -2 * side).isActive = true
            } else {
                stateLabel.textAlignment = .right
                stateLabel.setContentHuggingPriority(.required, for: .horizontal)
                stateLabel.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
                stateLabel.widthAnchor.constraint(lessThanOrEqualTo: line.widthAnchor, multiplier: 0.5).isActive = true
            }
        }
        line.isLayoutMarginsRelativeArrangement = true
        line.directionalLayoutMargins = NSDirectionalEdgeInsets(top: dp(head ? 6 : 7), leading: side, bottom: dp(head ? 6 : 7), trailing: side)
        line.isAccessibilityElement = !head
        line.accessibilityLabel = item
        line.accessibilityValue = head ? nil : state
        line.accessibilityIdentifier = head ? "chat.progress.head" : "chat.progress.step"
        return line
    }
}
