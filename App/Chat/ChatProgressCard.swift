// OpenClaw keeps session progress independently of the transcript. Only a live checklist belongs
// over the composer. Saved notes, waiting plans and past work are still available in Chat Info.
import SwiftUI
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

enum ChatProgressWords {
    typealias Step = OpenClawDashboardsModel.ProgressStep

    static let title = "Task progress"

    /// "3 of 5": the steps done out of all of them (nil with no steps).
    static func count(_ steps: [Step]) -> String? {
        guard !steps.isEmpty else { return nil }
        return "\(steps.filter { $0.status == "completed" }.count) of \(steps.count)"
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

    /// Keep standalone Markdown checklists readable in Info, including when the agent supplied
    /// no structured steps. Only omit items that would repeat an existing checklist row.
    static func notes(_ card: OpenClawDashboardsModel.ProgressCardState) -> String {
        let steps = Set(card.steps.map(\.step))
        return card.markdown.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            let line = raw.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            guard !line.isEmpty else { return nil }
            let item = line.drop { "-*+ ".contains($0) }
            if item.hasPrefix("[ ] ") || item.hasPrefix("[x] ") || item.hasPrefix("[X] ") {
                let text = item.dropFirst(4).trimmingCharacters(in: .whitespaces)
                guard !steps.contains(text) else { return nil }
                return (item.hasPrefix("[ ]") ? "☐ " : "☑ ") + text
            }
            return line.hasPrefix("#") ? String(line.drop { "# ".contains($0) }) : line
        }.joined(separator: "\n")
    }
}

/// The chat's progress card as the gateway has it: read once, read again on `progressCard.changed` and on every
/// reconnect. Only an OpenClaw gateway keeps one; the chat screen makes this store for those chats alone.
@MainActor
final class ChatProgressStore: ObservableObject {
    typealias Card = OpenClawDashboardsModel.ProgressCardState

    let sessionKey: String
    private let client: any GatewayClient
    private let agentId: String?
    private(set) var card: Card?
    private var refreshID: UUID?
    var refreshing: Bool { refreshID != nil }
    /// The gateway keeps no progress cards (an older OpenClaw): nothing is asked again.
    private var unsupported = false
    var onChange: (() -> Void)?
    private(set) var refreshError: String?
    private var watches: [Task<Void, Never>] = []
    private var observers: [UUID: () -> Void] = [:]
    private var preferenceObserver: NSObjectProtocol?
    private var completion: Task<Void, Never>?
    private var loadID = 0

    private struct Scope: Hashable {
        let account: String
        let agent: String?
        let session: String
    }
    private var scope: Scope { Scope(account: client.account.id, agent: agentId, session: sessionKey) }
    private static var dismissed: [Scope: Int] = [:]

    init(client: any GatewayClient, sessionKey: String, agentId: String?) {
        self.client = client
        self.sessionKey = sessionKey
        self.agentId = agentId.flatMap { $0.isEmpty ? nil : $0 }
        preferenceObserver = NotificationCenter.default.addObserver(
            forName: ChatProgressPreference.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    isolated deinit {
        stop()
        if let preferenceObserver { NotificationCenter.default.removeObserver(preferenceObserver) }
    }

    func addObserver(_ block: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = block
        return id
    }

    func removeObserver(_ id: UUID) { observers[id] = nil }

    private func changed() {
        objectWillChange.send()
        onChange?()
        for observer in observers.values { observer() }
    }

    var savedCard: Card? {
        guard let card, !card.steps.isEmpty || !card.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return card
    }

    var isDismissed: Bool {
        guard let card else { return false }
        return Self.dismissed[scope] == card.revision
    }

    /// A note can say anything in any language. Only an explicit step state signals active work.
    var shownCard: Card? {
        guard ChatProgressPreference.isEnabled, let card, !isDismissed,
              completion != nil || card.steps.contains(where: { $0.status == "in_progress" }) else { return nil }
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
            set(sample)
            return
        }
        #endif
        let key = sessionKey, agent = agentId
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
                    guard OpenClawDashboardsModel.matches(event.payload["sessionKey"], sessionKey: key, agentId: agent) else { continue }
                    await self?.load()
                }
            })
        } else {
            watches.append(Task { [weak self] in
                await self?.load()
                guard let client = self?.client else { return }
                for await event in client.events(matching: ["openclaw.event.progressCard.changed"]) {
                    if Task.isCancelled { break }
                    guard OpenClawDashboardsModel.matches(event.payload["sessionKey"], sessionKey: key, agentId: agent) else { continue }
                    await self?.load()
                }
            })
        }
    }

    func stop() {
        watches.forEach { $0.cancel() }
        watches = []
        loadID += 1
        refreshID = nil
        completion?.cancel()
        completion = nil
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
        loadID += 1
        let request = loadID
        do {
            let res = try await client.openClawNativeRequest("progressCard.get", params: .object(params), timeout: .seconds(12))
            guard request == loadID, !Task.isCancelled,
                  let value = res["card"], value.isNull || value.object != nil,
                  OpenClawDashboardsModel.matches(value["sessionKey"], sessionKey: sessionKey, agentId: agentId) else { return }
            set(OpenClawDashboardsModel.progressCardState(from: res))
        } catch {
            // A failed read keeps what is shown (the gateway dropped for a moment); only "no such method" clears it.
            if request == loadID, OpenClawErrors.isUnknownMethod(error) {
                unsupported = true
                set(nil)
            }
        }
    }

    private func set(_ next: Card?) {
        guard next != card else { return }
        // Flash completion only when observing an active plan finish. Opening a conversation
        // with a historical completed card (or reconnecting to it) must never flash a pill.
        let wasActive = shownCard != nil && completion == nil
        completion?.cancel()
        completion = nil
        if let revision = Self.dismissed[scope], next?.revision != revision { Self.dismissed[scope] = nil }
        card = next
        refreshError = nil
        if wasActive, let next, !next.steps.isEmpty, next.steps.allSatisfy({ $0.status == "completed" }) {
            completion = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                self?.completion = nil
                self?.changed()
            }
        }
        changed()
    }

    /// Refresh: asks the bot to write the card again, then reads it.
    func refresh() async {
        guard !refreshing, !unsupported, canRefresh, let baseline = card?.revision else { return }
        let request = UUID()
        refreshID = request
        refreshError = nil
        changed()
        defer {
            if refreshID == request {
                refreshID = nil
                changed()
            }
        }
        var asked = params
        asked["idempotencyKey"] = .string(request.uuidString)
        do {
            _ = try await client.openClawNativeRequest("progressCard.refresh", params: .object(asked), timeout: .seconds(20))
            // The acknowledgement can arrive before the agent saves the replacement.
            // Live events also reload the card while we wait.
            for delay in [0, 1, 2, 4, 8] {
                guard refreshID == request, card?.revision == baseline else { return }
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                guard refreshID == request, card?.revision == baseline else { return }
                await load()
            }
            if refreshID == request, card?.revision == baseline { refreshError = "No update yet. Try again in a moment." }
        } catch {
            if refreshID == request, !Task.isCancelled { refreshError = OpenClawErrors.message(for: error) }
        }
    }

    /// ✕: the card goes away on this device until the bot changes it.
    func dismiss() {
        guard let card else { return }
        Self.dismissed[scope] = card.revision
        changed()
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

/// The composer reserves one line. Only the visible capsule is tappable, so the transcript
/// can still receive gestures on either side of it.
final class ChatProgressCard: UIView {
    var onOpen: (() -> Void)?
    private let button = UIControl()
    private let capsule = UIStackView()
    private let ring = ProgressRing()
    private let label = UILabel()
    private let count = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.forward"))
    private var displayed: ChatProgressStore.Card?

    override init(frame: CGRect) {
        super.init(frame: frame)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isAccessibilityElement = true
        button.accessibilityTraits = .button
        button.accessibilityIdentifier = "chat.progress.line"
        button.accessibilityHint = "Opens the checklist and notes"
        button.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .touchUpInside)
        button.addAction(UIAction { [weak self] _ in self?.capsule.alpha = 0.68 }, for: [.touchDown, .touchDragEnter])
        button.addAction(UIAction { [weak self] _ in self?.capsule.alpha = 1 }, for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
        addSubview(button)

        capsule.translatesAutoresizingMaskIntoConstraints = false
        capsule.isUserInteractionEnabled = false
        capsule.alignment = .center
        capsule.isLayoutMarginsRelativeArrangement = true
        capsule.layer.cornerCurve = .continuous
        capsule.layer.masksToBounds = true
        button.addSubview(capsule)
        for view in [ring, label, count, chevron] as [UIView] { capsule.addArrangedSubview(view) }
        label.textColor = ChatPalette.label
        count.textColor = ChatPalette.label2
        chevron.tintColor = ChatPalette.label2
        for view in [ring, count, chevron] as [UIView] {
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let height = heightAnchor.constraint(equalTo: button.heightAnchor)
        height.priority = UILayoutPriority(999)   // Collapsing the dock takes precedence.
        let tight = button.heightAnchor.constraint(equalTo: capsule.heightAnchor)
        tight.priority = .defaultLow
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor), height,
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.heightAnchor.constraint(greaterThanOrEqualTo: capsule.heightAnchor), tight,
            capsule.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            capsule.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            capsule.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            ring.widthAnchor.constraint(equalToConstant: dp(16)),
            ring.heightAnchor.constraint(equalTo: ring.widthAnchor),
        ])
        registerForTraitChanges([ThemeGenerationTrait.self, UITraitUserInterfaceStyle.self,
                                 UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (view: ChatProgressCard, _) in
            view.applyLook()
        }
        applyLook()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        capsule.layer.cornerRadius = capsule.bounds.height / 2
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point) && button.frame.contains(point)
    }

    private func applyLook() {
        capsule.backgroundColor = Theme.isDesktop ? ProgressFill.card : ProgressFill.native
        capsule.layer.borderWidth = traitCollection.accessibilityContrast == .high ? 1 : HQShape.hairline
        capsule.layer.borderColor = ChatPalette.strokeSecondary.resolvedColor(with: traitCollection).cgColor
        capsule.spacing = dp(8)
        capsule.directionalLayoutMargins = .init(top: dp(8), leading: dp(12), bottom: dp(8), trailing: dp(12))
        let size = min(HQFont.preferred(.subheadline, compatibleWith: traitCollection).pointSize, 22)
        label.font = HQFont.face(ofSize: size, weight: .semibold)
        count.font = HQFont.face(ofSize: size, weight: .regular)
        chevron.preferredSymbolConfiguration = .init(pointSize: size * 0.7, weight: .semibold)
    }

    func update(_ card: ChatProgressStore.Card?) -> Bool {
        guard card != displayed else { return false }
        displayed = card
        guard let card else { return true }
        let done = card.steps.filter { $0.status == "completed" }.count
        let complete = done == card.steps.count
        ring.fraction = CGFloat(done) / CGFloat(max(1, card.steps.count))
        label.text = complete ? "Task complete" : ChatProgressWords.title
        count.text = ChatProgressWords.count(card.steps)
        button.accessibilityLabel = label.text
        button.accessibilityValue = [count.text, card.steps.first(where: { $0.status == "in_progress" })?.step]
            .compactMap { $0 }.joined(separator: ", ")
        if complete, window != nil { HQAnnounce.say("Task complete") }
        return true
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
