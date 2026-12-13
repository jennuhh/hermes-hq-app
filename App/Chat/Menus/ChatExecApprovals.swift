import UIKit

// [openclaw-look] The gateway's exec-approval policy, as a chat shows and sets it (owner 2026-12-08: the Mac message
// box's shield and the Models pop-over's Approvals row "read and write the gateway's real exec-approval policy", in
// OpenClaw's words Off / On miss / Always). One store per account, so the shield, the row and the Approvals page's
// requests all speak of the same file. It reuses the Approvals page's own model for the reads and the writes
// (`exec.approvals.get` / `exec.approvals.set` with the file and its hash): only the "ask" default changes, every
// other key in the file is sent back as it was read.

@MainActor final class ChatExecApprovals {
    /// When the gateway asks before a command runs (`defaults.ask` in the policy file).
    enum Ask: String, CaseIterable {
        case off
        case onMiss = "on-miss"
        case always

        /// OpenClaw's own word for it (its Approvals page).
        var title: String {
            switch self {
            case .off: "Off"
            case .onMiss: "On miss"
            case .always: "Always"
            }
        }

        /// What it does, under the word in the menu.
        var line: String {
            switch self {
            case .off: "Never ask before a command runs"
            case .onMiss: "Ask when a command is not on the allowlist"
            case .always: "Ask before every command"
            }
        }
    }

    /// Posted when what the store knows changed (a read, a save, an error).
    static let didChange = Notification.Name("hq.chat.exec-approvals.changed")

    private static var stores: [String: ChatExecApprovals] = [:]

    /// The store for an OpenClaw account's gateway; nil for a Hermes gateway, which has no such policy.
    static func shared(for client: any GatewayClient) -> ChatExecApprovals? {
        let account = client.account
        guard account.isOpenClaw else { return nil }
        if let store = stores[account.id], store.client === client { return store }
        let store = ChatExecApprovals(client: client, account: account)
        stores[account.id] = store
        return store
    }

    /// Evicts cached exec-approval state for a signed-out or removed account.
    static func forget(accountId: String) {
        stores[accountId] = nil
    }

    /// Whether a cached store currently exists for `accountId` (used by isolation tests).
    static func hasCachedStore(for accountId: String) -> Bool {
        stores[accountId] != nil
    }

    private let client: any GatewayClient
    private let model: OpenClawExecApprovalsModel
    /// The mode in effect: the file's own when it sets one, else the gateway's default. nil until read.
    private(set) var ask: Ask?
    /// The file sets the mode itself (not the gateway's default).
    private(set) var explicit = false
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var saving = false
    /// Why the last read or save failed, in plain words; nil once one works.
    private(set) var error: String?
    private var readAt: Date?

    private init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        model = OpenClawExecApprovalsModel(client: client, account: account)
    }

    /// This device may change the policy (the gateway's admin scope).
    var canEdit: Bool { model.isAdmin }

    /// "On miss", "Off", "Always"; nil while not known.
    var value: String? { ask?.title }

    /// The row's and the shield's words: "Ask: On miss".
    var summary: String {
        if let ask { return "Ask: \(ask.title)" }
        if error != nil { return "Not read" }
        return loading ? "Reading…" : "Ask: …"
    }

    /// Reads the policy. A read under half a minute old is kept unless `force`.
    func load(force: Bool = false) async {
        guard !loading, !saving else { return }
        if !force, loaded, let readAt, Date().timeIntervalSince(readAt) < 30 { return }
        loading = true
        changed()
        model.selectedNodeId = ""
        model.errorMessage = nil
        await model.loadPolicy()
        loading = false
        if model.policyLoaded {
            read()
        } else {
            error = "Couldn’t read the approval policy. " + (model.errorMessage ?? "The gateway did not answer.")
            AppLog.note("chat", "exec approvals: read failed")
        }
        changed()
    }

    /// Sets when the gateway asks. The file is read again first, so the save carries its newest hash and keeps every
    /// other setting in it. Returns whether the gateway took it; `error` says why not.
    @discardableResult
    func set(_ next: Ask) async -> Bool {
        // A read in flight shares the Approvals page's model: saving over it could send a half-read file back.
        guard !saving, !loading else { return false }
        guard canEdit else {
            error = "This device can’t change the approval policy. It needs the gateway’s admin scope."
            changed()
            return false
        }
        saving = true
        error = nil
        changed()
        model.selectedNodeId = ""
        model.errorMessage = nil
        await model.loadPolicy()
        guard model.policyLoaded else {
            saving = false
            error = "Couldn’t change approvals. " + (model.errorMessage ?? "The gateway did not answer.")
            changed()
            return false
        }
        model.askChoice = next.rawValue
        let saved = await model.savePolicy()
        saving = false
        if saved {
            read()
            AppLog.note("chat", "exec approvals: ask set to \(next.rawValue)")
        } else {
            error = "Couldn’t change approvals. " + (model.errorMessage ?? "The gateway refused the change.")
            // The unsaved choice is not the policy: the next read shows what the gateway holds.
            loaded = false
            AppLog.note("chat", "exec approvals: save failed")
        }
        changed()
        return saved
    }

    private func read() {
        let inherit = OpenClawExecPolicyBuilder.inheritSentinel
        explicit = model.askChoice != inherit
        ask = Ask(rawValue: explicit ? model.askChoice : model.resolvedAsk)
        loaded = true
        readAt = Date()
        error = ask == nil ? "The gateway’s approval mode is one this app does not know." : nil
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: The menu (the Mac pop-over's row and the iPhone card's row)

    /// Off / On miss / Always, the one in effect ticked. A pick saves it; `done` hears whether the gateway took it (`error` holds the reason when it did not).
    func menuItems(then done: @escaping (_ saved: Bool) -> Void) -> [UIMenuElement] {
        let modes = Ask.allCases.map { mode in
            let action = UIAction(title: mode.title, subtitle: mode.line, state: ask == mode ? .on : .off) { [weak self] _ in
                guard let self, mode != self.ask else { return }
                Task { @MainActor in done(await self.set(mode)) }
            }
            if !canEdit || saving || loading { action.attributes = .disabled }
            action.accessibilityIdentifier = "model.panel.exec.\(mode.rawValue)"
            return action
        }
        let title = canEdit ? "When the gateway asks before a command runs" : "Only an admin device can change this"
        return [UIMenu(title: title, options: .displayInline, children: modes)]
    }

    // MARK: The shield

    /// The shield's symbol and whether it warns: nothing asks first (Off), or the policy could not be read.
    var shield: (symbol: String, warning: Bool) {
        if error != nil { return ("exclamationmark.shield", true) }
        switch ask {
        case .off: return ("exclamationmark.shield", true)
        case .always: return ("lock.shield", false)
        case .onMiss, nil: return ("checkmark.shield", false)
        }
    }
}
