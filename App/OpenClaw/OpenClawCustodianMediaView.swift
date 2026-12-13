// OpenClaw-native Custodian ("Ask OpenClaw" persistent sessions, sensitive-input masking, inline wizard steps,
// question cards, system-agent approvals, paginated changes ledger) and Meetings & Logbook (`transcripts.*`, `logbook.*`).

import Observation
import SwiftUI
import UIKit

// MARK: - Custodian ("Ask OpenClaw")

@MainActor
enum OpenClawCustodianScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawCustodianModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.custodian, identifier: "openclaw.custodian.page", OpenClawCustodianView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.refreshAll() } }
        page.onAppear = { [weak model] in Task { await model?.appear() } }
        if !DeviceWord.isMac {
            // On a phone the head has no room for Reset: the nav bar's ••• holds it (and New session again).
            let fresh = UIAction(title: "New session", image: UIImage(systemName: "plus")) { [weak model] _ in
                Task { await model?.createNewSession() }
            }
            let reset = UIAction(title: "Reset", image: UIImage(systemName: "arrow.counterclockwise")) { [weak model] _ in
                Task { await model?.resetSession() }
            }
            let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [fresh, reset]))
            more.accessibilityLabel = "More"
            more.accessibilityIdentifier = "openclaw.custodian.more"
            page.navigationItem.rightBarButtonItem = more
        }
        return page
    }
}

@MainActor @Observable
final class OpenClawCustodianModel {
    struct Turn: Identifiable, Hashable {
        var id: String
        var role: String // user | assistant | system
        var text: String
        var masked: Bool = false
        /// When it was said (shown beside OpenClaw's words).
        var at: Date? = nil
        /// A saved message from before this visit (drawn under the "Earlier" line).
        var earlier = false
    }

    struct QuestionOption: Identifiable, Hashable {
        var id: String { "\(label)-\(reply)" }
        var label: String
        var description: String?
        var recommended: Bool
        var reply: String
    }

    struct ChatQuestion: Identifiable, Hashable {
        var id: String
        /// The question's own short title; nil when the gateway sends none (the card then shows no label).
        var header: String?
        var question: String
        var options: [QuestionOption]
        var allowFreeText: Bool
        /// The web page answers a skipped "other" question with the words "Skip for now", any other with `cancel`.
        var isOther = false
        /// `skipAction == "exit"`: skipping leaves setup on the web page, which HQ has no twin of (no Skip is shown).
        var skipExits = false
    }

    struct HostedStepOption: Identifiable, Hashable {
        var id: String
        var label: String
        var hint: String?
        var rawValue: JSONValue
    }

    struct HostedStep: Identifiable, Hashable {
        var id: String
        var type: String // note | select | multiselect | text | confirm | progress | action
        var title: String
        var message: String
        var placeholder: String?
        var sensitive: Bool
        var externalUrl: String?
        var deviceCode: String?
        var options: [HostedStepOption]
    }

    struct SystemApproval: Identifiable, Hashable {
        var id: String
        var title: String
        var description: String
        var decisions: [String]
    }

    struct ChangeEntry: Identifiable, Hashable {
        var id: String
        var atMs: Double?
        var kind: String
        var source: String
        var summary: String
        var changedPaths: [String]
        var invalid: Bool
        var opaqueChange: Bool
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()
    @ObservationIgnored private var hasInitializedSession = false

    /// What the chat shows in place of a secret (the web page's wording).
    static let sensitiveReplyText = "Sensitive reply sent"

    var sessionIds: [String] = []
    var sessionId: String = ""
    var turns: [Turn] = []
    var sensitiveInput = false
    var activeQuestion: ChatQuestion?
    var activeStep: HostedStep?
    var stepTextDraft = ""
    var stepSelectedOptionId = ""
    var stepSelectedMultiIds: Set<String> = []
    var handoffBanner: String?
    var actionAgentId: String?

    var pendingApprovals: [SystemApproval] = []
    var changes: [ChangeEntry] = []
    var changesNextCursor: String?
    var loadingMoreChanges = false
    var changesError: String?

    var draft = ""
    var sending = false
    var loading = false
    var errorMessage: String?

    /// A session's name when the gateway gives one, and the day this device started it (the picker's words).
    var sessionLabels: [String: String] = [:]
    var sessionDates: [String: Double] = [:]

    private var defaultsKey: String { "openclaw.custodian.sessions.\(account.id)" }
    private var labelsKey: String { "openclaw.custodian.sessionLabels.\(account.id)" }
    private var datesKey: String { "openclaw.custodian.sessionDates.\(account.id)" }

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
        let saved = (UserDefaults.standard.stringArray(forKey: "openclaw.custodian.sessions.\(account.id)") ?? [])
            .filter { !$0.isEmpty }
        if saved.isEmpty {
            let fresh = "hq-custodian-\(UUID().uuidString.prefix(8).lowercased())"
            self.sessionIds = [fresh]
            self.sessionId = fresh
            UserDefaults.standard.set([fresh], forKey: "openclaw.custodian.sessions.\(account.id)")
        } else {
            self.sessionIds = Array(saved.prefix(8))
            self.sessionId = self.sessionIds[0]
        }
        sessionLabels = (UserDefaults.standard.dictionary(forKey: labelsKey) as? [String: String]) ?? [:]
        sessionDates = (UserDefaults.standard.dictionary(forKey: datesKey) as? [String: Double]) ?? [:]
        if saved.isEmpty { noteSessionStarted(sessionId) }
    }

    /// Remembers when this device started a session, and forgets the sessions the picker no longer holds.
    private func noteSessionStarted(_ id: String) {
        sessionDates[id] = Date().timeIntervalSince1970
        sessionDates = sessionDates.filter { sessionIds.contains($0.key) }
        sessionLabels = sessionLabels.filter { sessionIds.contains($0.key) }
        UserDefaults.standard.set(sessionDates, forKey: datesKey)
        UserDefaults.standard.set(sessionLabels, forKey: labelsKey)
    }

    /// The picker's words for a session: the gateway's name and the day ("Setup · today"); with no name, the day and
    /// time this device started it; for a session from before that was kept, its short id.
    func sessionName(_ id: String) -> String {
        let started = sessionDates[id].map { Date(timeIntervalSince1970: $0) }
        let day = started.map { date -> String in
            if Calendar.current.isDateInToday(date) { return "today" }
            if Calendar.current.isDateInYesterday(date) { return "yesterday" }
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        if let label = sessionLabels[id], !label.isEmpty {
            return day.map { "\(label) · \($0)" } ?? label
        }
        if let started, let day {
            return "\(day), \(started.formatted(date: .omitted, time: .shortened))"
        }
        let short = id.hasPrefix("hq-custodian-") ? String(id.dropFirst("hq-custodian-".count)) : id
        return short.isEmpty ? id : short
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "openclaw.chat")
    }

    var isSupported: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.supportsMethod("openclaw.chat")
    }

    var canApprove: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.approvals", method: "approval.resolve")
    }

    func openExternalURL(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    func openAgentSession(_ agentId: String) {
        NotificationHub.shared.openChat?("agent:\(agentId):main", agentId)
    }

    func appear() async {
        guard isAdmin && isSupported else { return }
        if !hasInitializedSession {
            hasInitializedSession = true
            await rejoinCurrentSession()
        }
        await loadApprovals()
        await loadChanges(append: false)
    }

    func refreshAll() async {
        guard isAdmin && isSupported else { return }
        await loadApprovals()
        await loadChanges(append: false)
    }

    func switchSession(to nextId: String) async {
        guard nextId != sessionId else { return }
        sessionId = nextId
        turns = []
        activeQuestion = nil
        activeStep = nil
        sensitiveInput = false
        handoffBanner = nil
        actionAgentId = nil
        await rejoinCurrentSession()
    }

    func createNewSession() async {
        let fresh = "hq-custodian-\(UUID().uuidString.prefix(8).lowercased())"
        var list = sessionIds.filter { $0 != fresh }
        list.insert(fresh, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        sessionIds = list
        sessionId = fresh
        UserDefaults.standard.set(list, forKey: defaultsKey)
        noteSessionStarted(fresh)
        turns = []
        activeQuestion = nil
        activeStep = nil
        sensitiveInput = false
        handoffBanner = nil
        actionAgentId = nil
        await rejoinCurrentSession()
    }

    func resetSession() async {
        sending = true
        errorMessage = nil
        defer { sending = false }
        turns = []
        activeQuestion = nil
        activeStep = nil
        sensitiveInput = false
        handoffBanner = nil
        actionAgentId = nil
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "reset": .bool(true),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadSavedHistory() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let hist = try await client.openClawNativeRequest("openclaw.chat.history", params: .object(["limit": .number(60)]), timeout: .seconds(15))
            turns = (hist["turns"]?.array ?? []).enumerated().compactMap { idx, t in
                guard let text = t["text"]?.string, !text.isEmpty else { return nil }
                let stamp = t["at"]?.double ?? 0
                let at: Date? = stamp > 0 ? Date(timeIntervalSince1970: stamp > 100_000_000_000 ? stamp / 1000.0 : stamp) : nil
                return Turn(id: "\(idx)-\(stamp)", role: t["role"]?.string ?? "assistant", text: text, at: at, earlier: true)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// Calls `openclaw.chat({ sessionId })` (no `message`) to receive caretaker welcome, rejoin active wizard, or surface setup errors.
    func rejoinCurrentSession() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// Answers the open question as skipped, the way the web page's "Skip for now" does: it sends `cancel` (or the
    /// words themselves for an "other" question) and shows "Skip for now" in the chat.
    func skipQuestion() async {
        guard let question = activeQuestion, !question.skipExits else { return }
        await send(question.isOther ? "Skip for now" : "cancel", display: "Skip for now")
    }

    /// `display`: what the chat shows for this message when it differs from what is sent (an option's name).
    func send(_ overrideMessage: String? = nil, display: String? = nil) async {
        let raw = overrideMessage ?? draft
        let msg = sensitiveInput ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        let wasSensitive = sensitiveInput
        if overrideMessage == nil { draft = "" }
        // SECURITY: Never echo plaintext secret into `turns` when `sensitive == true`!
        turns.append(Turn(
            id: UUID().uuidString,
            role: "user",
            text: wasSensitive ? Self.sensitiveReplyText : (display ?? msg),
            masked: wasSensitive,
            at: Date()
        ))
        sending = true
        errorMessage = nil
        defer { sending = false }
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "message": .string(msg),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
            await loadApprovals()
            await loadChanges(append: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func submitWizardStepAnswer(value: JSONValue?) async {
        guard let step = activeStep else { return }
        sending = true
        errorMessage = nil
        defer { sending = false }
        var ans: [String: JSONValue] = ["stepId": .string(step.id)]
        if let value { ans["value"] = value }
        if !step.sensitive, let s = value?.string, !s.isEmpty {
            turns.append(Turn(id: UUID().uuidString, role: "user", text: s, at: Date()))
        } else if step.sensitive {
            turns.append(Turn(id: UUID().uuidString, role: "user", text: Self.sensitiveReplyText, masked: true, at: Date()))
        }
        stepTextDraft = ""
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "wizardAnswer": .object(ans),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
            await loadApprovals()
            await loadChanges(append: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func cancelWizardStep() async {
        guard let step = activeStep else { return }
        sending = true
        errorMessage = nil
        defer { sending = false }
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "wizardCancel": .object(["stepId": .string(step.id)]),
            ]), timeout: .seconds(60))
            applyChatResponse(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadApprovals() async {
        guard canApprove else { return }
        do {
            let res = try await client.openClawNativeRequest("openclaw.approval.list", params: .object([:]), timeout: .seconds(12))
            let arr = res.array ?? res["approvals"]?.array ?? res["items"]?.array ?? []
            pendingApprovals = arr.compactMap { a in
                guard let id = RosterText.trimmed(a["id"]) else { return nil }
                let req = a["request"]
                let title = RosterText.trimmed(req?["title"]) ?? RosterText.trimmed(a["title"]) ?? RosterText.trimmed(req?["summary"]) ?? "System Approval"
                let desc = RosterText.trimmed(req?["description"]) ?? RosterText.trimmed(a["description"]) ?? RosterText.trimmed(req?["reason"]) ?? ""
                let decs = (req?["allowedDecisions"]?.array ?? a["allowedDecisions"]?.array ?? []).compactMap(\.string)
                return SystemApproval(id: id, title: title, description: desc, decisions: decs.isEmpty ? ["allow-once", "deny"] : decs)
            }
        } catch {}
    }

    func resolveApproval(_ approval: SystemApproval, decision: String) async {
        sending = true
        errorMessage = nil
        defer { sending = false }
        do {
            _ = try await client.openClawNativeRequest("approval.resolve", params: .object([
                "id": .string(approval.id),
                "kind": .string("system-agent"),
                "decision": .string(decision),
            ]), timeout: .seconds(20))
            await loadApprovals()
            await loadChanges(append: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadChanges(append: Bool) async {
        guard !loadingMoreChanges else { return }
        loadingMoreChanges = true
        changesError = nil
        defer { loadingMoreChanges = false }
        var params: [String: JSONValue] = ["limit": .number(30)]
        if append, let cur = changesNextCursor, !cur.isEmpty {
            params["beforeCursor"] = .string(cur)
        }
        do {
            let ch = try await client.openClawNativeRequest("openclaw.changes.list", params: .object(params), timeout: .seconds(15))
            let rows: [ChangeEntry] = (ch["entries"]?.array ?? []).compactMap { e in
                guard let id = e["id"]?.string, let sum = e["summary"]?.string else { return nil }
                return ChangeEntry(
                    id: id,
                    atMs: e["at"]?.double,
                    kind: e["kind"]?.string ?? "operation",
                    source: e["source"]?.string ?? "gateway",
                    summary: sum,
                    changedPaths: (e["changedPaths"]?.array ?? []).compactMap(\.string),
                    invalid: e["invalid"]?.bool ?? false,
                    opaqueChange: e["opaqueChange"]?.bool ?? false
                )
            }
            if append {
                let seen = Set(changes.map(\.id))
                changes.append(contentsOf: rows.filter { !seen.contains($0.id) })
            } else {
                changes = rows
            }
            changesNextCursor = RosterText.trimmed(ch["nextCursor"])
        } catch {
            guard !Task.isCancelled else { return }
            changesError = OpenClawErrors.message(for: error)
        }
    }

    private func applyChatResponse(_ res: JSONValue) {
        sensitiveInput = res["sensitive"]?.bool ?? false
        if let label = RosterText.trimmed(res["sessionTitle"]) ?? RosterText.trimmed(res["sessionLabel"])
            ?? RosterText.trimmed(res["session"]?["title"]) ?? RosterText.trimmed(res["session"]?["label"]),
           sessionLabels[sessionId] != label {
            sessionLabels[sessionId] = label
            UserDefaults.standard.set(sessionLabels, forKey: labelsKey)
        }
        if let reply = RosterText.trimmed(res["reply"]) {
            if turns.last?.role != "assistant" || turns.last?.text != reply {
                turns.append(Turn(id: UUID().uuidString, role: "assistant", text: reply, at: Date()))
            }
        }
        if let handoffKind = RosterText.trimmed(res["handoff"]?["kind"]) {
            handoffBanner = handoffKind == "model-accounts"
                ? "Finish model provider setup in Settings → \(OpenClawPageTitle.models)."
                : "Handoff requested: \(handoffKind)"
        } else {
            handoffBanner = nil
        }
        if res["action"]?.string == "open-agent" {
            actionAgentId = RosterText.trimmed(res["agentId"]) ?? "main"
        } else {
            actionAgentId = nil
        }

        // Structured Question Card
        if let q = res["question"], q.object != nil, let qid = RosterText.trimmed(q["id"]) {
            let opts: [QuestionOption] = (q["options"]?.array ?? []).compactMap { o in
                guard let label = RosterText.trimmed(o["label"]) else { return nil }
                return QuestionOption(
                    label: label,
                    description: RosterText.trimmed(o["description"]),
                    recommended: o["recommended"]?.bool ?? false,
                    reply: RosterText.trimmed(o["reply"]) ?? label
                )
            }
            activeQuestion = ChatQuestion(
                id: qid,
                header: RosterText.trimmed(q["header"]),
                question: RosterText.trimmed(q["question"]) ?? "",
                options: opts,
                allowFreeText: q["allowFreeText"]?.bool ?? true,
                isOther: q["isOther"]?.bool ?? false,
                skipExits: q["skipAction"]?.string == "exit"
            )
        } else {
            activeQuestion = nil
        }

        // Inline Hosted Wizard Step
        if let st = res["step"], st.object != nil, let sid = RosterText.trimmed(st["id"]) {
            let opts: [HostedStepOption] = (st["options"]?.array ?? []).enumerated().compactMap { idx, o in
                guard let label = RosterText.trimmed(o["label"]) else { return nil }
                let val = o["value"] ?? .string(label)
                let oid = val.string ?? "opt-\(idx)"
                return HostedStepOption(id: oid, label: label, hint: RosterText.trimmed(o["hint"]), rawValue: val)
            }
            activeStep = HostedStep(
                id: sid,
                type: st["type"]?.string ?? "note",
                title: RosterText.trimmed(st["title"]) ?? "Setup Step",
                message: st["message"]?.string ?? "",
                placeholder: RosterText.trimmed(st["placeholder"]),
                sensitive: st["sensitive"]?.bool ?? sensitiveInput,
                externalUrl: RosterText.trimmed(st["externalUrl"]) ?? RosterText.trimmed(st["deviceCode"]?["verificationUri"]),
                deviceCode: RosterText.trimmed(st["deviceCode"]?["code"]),
                options: opts
            )
            stepTextDraft = ""
            stepSelectedOptionId = opts.first?.id ?? ""
            stepSelectedMultiIds.removeAll()
        } else {
            activeStep = nil
        }
    }
}

// [openclaw-look] Ask OpenClaw is a chat, as the web page is: the mascot head, OpenClaw's words beside a small
// mascot, your own in a bubble at the right, questions / guided steps / approvals as cards in the conversation, and
// the message box pinned to the bottom. History opens Recent changes (a sheet on a phone, a side column when wide).
struct OpenClawCustodianView: View {
    @Bindable var model: OpenClawCustodianModel
    @Environment(\.horizontalSizeClass) var sizeClass
    @State var showChanges = false
    /// The bottom safe area the conversation was given (the tab bar, the home bar, or the keyboard).
    @State private var bottomSafe: CGFloat = 0

    private static let bottomID = "openclaw.custodian.bottom"
    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        Group {
            if !model.isSupported {
                gate(symbol: "wand.and.stars", title: "Custodian Unavailable",
                     message: "This OpenClaw gateway does not advertise the `openclaw.chat` Custodian API.")
            } else if !model.isAdmin {
                gate(symbol: "lock.shield", title: "Admin Scope Required",
                     message: "Ask OpenClaw (Custodian) requires `operator.admin` scope on this paired device.")
            } else {
                chat
            }
        }
        .onOpenClawEvents(client: model.client, matching: ["openclaw.approval.requested", "openclaw.approval.resolved", "config.changed"]) { _ in
            await model.refreshAll()
        }
    }

    private func gate(symbol: String, title: String, message: String) -> some View {
        OpenClawScopeGateView(symbol: symbol, title: title, message: message)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OCColor.page.ignoresSafeArea())
    }

    private var chat: some View {
        HStack(spacing: 0) {
            conversation
            if wide && showChanges {
                Rectangle().fill(OCColor.divider).frame(width: HQShape.hairline)
                OpenClawRecentChangesView(model: model, inSheet: false) { showChanges = false }
                    .environment(\.horizontalSizeClass, .compact)
                    .frame(width: dp(320))
            }
        }
        .background(OCColor.page.ignoresSafeArea())
        .sheet(isPresented: Binding(get: { showChanges && !wide }, set: { if !$0 { showChanges = false } })) {
            NavigationStack {
                OpenClawRecentChangesView(model: model, inSheet: true) { showChanges = false }
                    .navigationTitle("Recent changes")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showChanges = false }
                        }
                    }
            }
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            OCPage(maxWidth: dp(CustodianMetrics.column)) {
                CustodianHead(model: model, wide: wide, showChanges: $showChanges)
                CustodianTurns(model: model, wide: wide)
                CustodianPending(model: model, wide: wide)
                Color.clear.frame(height: 1).id(Self.bottomID)
            }
            .refreshable { await model.refreshAll() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                CustodianComposer(model: model, wide: wide).padding(.bottom, -barOverlap)
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafe = $0 }
            // The first words of a visit open at the top, under the head: only a conversation that grows follows its end.
            .onChange(of: model.turns.count) { old, _ in
                if old > 0 { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: model.sending) { _, _ in proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        }
    }

    /// The look's docked tab bar asks its pages to clear it, and on a phone the page can be handed more bottom room
    /// than the bar takes (the hidden system bar's as well), which left empty page between the message box and the
    /// bar. This is that extra room, so the box sits on the bar. Zero anywhere the room given is what the bar takes,
    /// and with the keyboard up.
    private var barOverlap: CGFloat {
        // [openclaw-look] The look's bar on an iPhone is the floating capsule: the room the drawn bar keeps (`roomHeight`).
        guard OCLook.on, !DeviceWord.isMac, let bar = DesktopTabBar.wanted, bar == .desktop || bar == .glass else { return 0 }
        let room = MainTabController.current?.desktopTabBar.roomHeight ?? bar.height
        let extra = bottomSafe - (DesktopTabBar.lastInset + room)
        return extra > 0.5 && extra <= room + dp(16) ? extra : 0
    }
}

private enum CustodianMetrics {
    /// The conversation's column in a wide pane, as on the web page.
    static let column: CGFloat = 760
}

private struct CustodianMascot: View {
    var size: CGFloat

    var body: some View {
        OpenClawMark()
            .frame(width: dp(size), height: dp(size))
            .accessibilityHidden(true)
    }
}

/// The head that scrolls with the chat: mascot, name, one line, History; the session picker, New session and Reset
/// beside History when wide, the picker and New session on their own row on a phone.
private struct CustodianHead: View {
    var model: OpenClawCustodianModel
    var wide: Bool
    @Binding var showChanges: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            HStack(alignment: .center, spacing: dp(12)) {
                CustodianMascot(size: 38)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text("OpenClaw")
                        .font(Font.hq(.title3, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .accessibilityAddTraits(.isHeader)
                    Text("System setup and care.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
                Spacer(minLength: 0)
                if wide {
                    sessionMenu(fill: false)
                    newSession.ocButton(.ghost)
                    Button("Reset") { Task { await model.resetSession() } }
                        .ocButton(.ghost)
                        .disabled(model.sending)
                        .accessibilityIdentifier("openclaw.custodian.reset")
                }
                Button("History") { showChanges.toggle() }
                    .ocButton(.ghost)
                    .accessibilityIdentifier("openclaw.custodian.history")
            }
            if !wide {
                HStack(spacing: dp(8)) {
                    sessionMenu(fill: true)
                    newSession.ocButton()
                }
            }
            OCDivider()
        }
    }

    private var newSession: some View {
        Button("New session") { Task { await model.createNewSession() } }
            .disabled(model.sending)
            .accessibilityIdentifier("openclaw.custodian.new-session")
    }

    private func sessionMenu(fill: Bool) -> some View {
        Menu {
            ForEach(model.sessionIds, id: \.self) { sid in
                Button {
                    Task { await model.switchSession(to: sid) }
                } label: {
                    if sid == model.sessionId {
                        Label(model.sessionName(sid), systemImage: "checkmark")
                    } else {
                        Text(model.sessionName(sid))
                    }
                }
            }
        } label: {
            HStack(spacing: dp(6)) {
                Text(fill ? "Session: \(model.sessionName(model.sessionId))" : model.sessionName(model.sessionId))
                    .lineLimit(1)
                if fill { Spacer(minLength: 0) }
                Image(systemName: "chevron.down")
                    .font(Font.hq(.caption2, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            }
            .ocField()
        }
        .disabled(model.sending)
        .accessibilityLabel("Session")
        .accessibilityValue(model.sessionName(model.sessionId))
        .accessibilityIdentifier("openclaw.custodian.session")
    }
}

/// The turns: OpenClaw's as plain words beside the mascot, yours in a bubble at the right. Saved messages from
/// before this visit come under the "Earlier" line.
private struct CustodianTurns: View {
    var model: OpenClawCustodianModel
    var wide: Bool

    var body: some View {
        let firstEarlier = model.turns.first(where: \.earlier)?.id
        if firstEarlier == nil {
            // Quiet, as the "Earlier" line it turns into once the saved messages are in.
            Button {
                Task { await model.loadSavedHistory() }
            } label: {
                CustodianEarlierLine(text: "Earlier messages")
                    .frame(minHeight: dp(28))
                    .contentShape(Rectangle())
            }
            .ocPress()
            .disabled(model.loading || model.sending)
            .accessibilityIdentifier("openclaw.custodian.earlier")
        }
        if model.turns.isEmpty {
            HStack(alignment: .top, spacing: dp(10)) {
                CustodianMascot(size: wide ? 30 : 26)
                Text(model.loading ? "Connecting to OpenClaw…" : "Ask OpenClaw's caretaker to configure channels, diagnose health, or update gateway settings.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        ForEach(model.turns) { turn in
            if turn.id == firstEarlier { CustodianEarlierLine() }
            CustodianTurnRow(turn: turn, wide: wide)
        }
    }
}

private struct CustodianEarlierLine: View {
    var text = "Earlier"

    var body: some View {
        HStack(spacing: dp(10)) {
            OCDivider()
            OCLabel(text).fixedSize()
            OCDivider()
        }
    }
}

private struct CustodianTurnRow: View {
    var turn: OpenClawCustodianModel.Turn
    var wide: Bool

    var body: some View {
        if turn.role == "user" { mine } else { theirs }
    }

    private var mine: some View {
        HStack(spacing: 0) {
            Spacer(minLength: dp(44))
            Group {
                if turn.masked {
                    HStack(spacing: dp(8)) {
                        Image(systemName: "lock").accessibilityHidden(true)
                        Text(turn.text)
                    }
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                } else {
                    Text(turn.text)
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqMeText)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, dp(14))
            .padding(.vertical, dp(10))
            .background(turn.masked ? OCColor.inset : Color.hqMeBubble, in: RoundedRectangle(cornerRadius: dp(18), style: .continuous))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(turn.text)")
    }

    private var theirs: some View {
        HStack(alignment: .top, spacing: dp(10)) {
            CustodianMascot(size: wide ? 30 : 26)
            VStack(alignment: .leading, spacing: dp(6)) {
                Text(LocalizedStringKey(turn.text))
                    .font(Font.hq(.body))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: dp(8)) {
                    Text("OpenClaw")
                    if let at = turn.at {
                        Text(at.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                    }
                    Button {
                        UIPasteboard.general.string = turn.text
                        Haptics.play(.selection)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy message")
                }
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqLabel3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What waits on you after OpenClaw's last words: the question, the guided step, approvals, the hand-off, the error.
private struct CustodianPending: View {
    @Bindable var model: OpenClawCustodianModel
    var wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            if let question = model.activeQuestion {
                CustodianQuestionCard(model: model, question: question, wide: wide)
            }
            if let step = model.activeStep {
                CustodianStepCard(model: model, step: step)
            }
            ForEach(model.pendingApprovals) { approval in
                CustodianApprovalCard(model: model, approval: approval)
            }
            if let handoff = model.handoffBanner {
                OCNotice(handoff, tone: .accent, systemImage: "arrow.triangle.turn.up.right.diamond.fill")
            }
            if let agentId = model.actionAgentId {
                Button {
                    model.openAgentSession(agentId)
                } label: {
                    Label("Open agent “\(agentId)” in chat", systemImage: "bubble.left.and.text.bubble.right")
                }
                .ocButton()
                .accessibilityIdentifier("openclaw.custodian.open-agent")
            }
            if let error = model.errorMessage {
                OCNotice(error, tone: .bad)
            }
        }
        .padding(.leading, dp(wide ? 40 : 36))
        if model.sending || (model.loading && !model.turns.isEmpty) {
            HStack(alignment: .center, spacing: dp(10)) {
                CustodianMascot(size: wide ? 30 : 26)
                Text("•••")
                    .font(Font.hq(.title3))
                    .tracking(dp(3))
                    .foregroundStyle(Color.hqLabel2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("OpenClaw is thinking")
        }
    }
}

/// A question with choices: its own short title, the options (one may be recommended), and Skip for now.
private struct CustodianQuestionCard: View {
    var model: OpenClawCustodianModel
    var question: OpenClawCustodianModel.ChatQuestion
    var wide: Bool

    var body: some View {
        OCCard {
            if let header = question.header { OCLabel(header) }
            if !question.question.isEmpty {
                Text(question.question)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if wide {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: dp(8), alignment: .top), GridItem(.flexible(), alignment: .top)],
                          alignment: .leading, spacing: dp(8)) { options }
            } else {
                VStack(spacing: dp(8)) { options }
            }
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                if question.allowFreeText {
                    // One line beside Skip: the hint takes the row's width first.
                    Text("Or type your own answer below.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
                if !question.skipExits {
                    Button {
                        Task { await model.skipQuestion() }
                    } label: {
                        Text("Skip for now")
                            .font(Font.hq(.footnote, weight: .semibold))
                            .foregroundStyle(OCLook.on ? Color.hqLabel : OCColor.accentText)
                            .lineLimit(1)
                            .fixedSize()
                            .frame(minHeight: dp(36))
                            .contentShape(Rectangle())
                    }
                    .ocPress()
                        .disabled(model.sending)
                        .accessibilityIdentifier("openclaw.custodian.question.skip")
                }
            }
        }
    }

    private var options: some View {
        ForEach(question.options) { option in
            Button {
                Task { await model.send(option.reply, display: option.label) }
            } label: {
                CustodianOptionTile(title: option.label, note: option.description, recommended: option.recommended)
            }
            .ocPress()
            .disabled(model.sending)
        }
    }
}

private struct CustodianOptionTile: View {
    var title: String
    var note: String?
    var recommended = false
    var picked: Bool?

    var body: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            if let picked {
                Image(systemName: picked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(picked ? OCColor.accentText : Color.hqLabel3)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title).font(Font.hq(.subheadline, weight: .medium)).foregroundStyle(Color.hqLabel)
                if let note, !note.isEmpty {
                    Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if recommended { OCChip("Recommended", tone: .accent) }
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, minHeight: dp(44), alignment: .leading)
        // The recommended choice: a faint wash of the accent under its accent edge.
        .background { if recommended { OCColor.accent.opacity(0.08) } }
        .ocCardBack(.control, fill: recommended && OCLook.on ? Color.clear : OCColor.inset)
        .overlay {
            if recommended {
                RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
                    .strokeBorder(OCColor.accent.opacity(0.56), lineWidth: HQShape.hairline)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked == true ? .isSelected : [])
    }
}

/// A guided setup step as one card: a device code, a link, a value, a secret, a yes / no, or a pick from a list.
private struct CustodianStepCard: View {
    @Bindable var model: OpenClawCustodianModel
    var step: OpenClawCustodianModel.HostedStep

    var body: some View {
        OCCard {
            OCLabel("Guided step · \(step.title)")
            if !step.message.isEmpty {
                Text(step.message)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let code = step.deviceCode {
                Text(code)
                    .font(Font.hqSystem(.title3, design: .monospaced).weight(.bold))
                    .tracking(dp(3))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, dp(12))
                    .ocCardBack(.control, fill: OCColor.inset)
                    .accessibilityLabel("Code \(code)")
            }
            links
            answer
            HStack {
                Spacer(minLength: 0)
                Button("Cancel") { Task { await model.cancelWizardStep() } }
                    .ocButton(.danger)
                    .disabled(model.sending)
                    .accessibilityIdentifier("openclaw.custodian.step.cancel")
            }
        }
    }

    @ViewBuilder private var links: some View {
        if step.externalUrl != nil || step.deviceCode != nil {
            HStack(spacing: dp(8)) {
                if let link = step.externalUrl {
                    Button {
                        model.openExternalURL(link)
                    } label: {
                        Label("Open authorization link", systemImage: "arrow.up.right.square")
                    }
                    .ocButton(.primary, fullWidth: true)
                }
                if let code = step.deviceCode {
                    Button {
                        UIPasteboard.general.string = code
                        Haptics.play(.selection)
                    } label: {
                        Label("Copy code", systemImage: "doc.on.doc")
                    }
                    .ocButton()
                }
            }
        }
    }

    @ViewBuilder private var answer: some View {
        switch step.type {
        case "text":
            HStack(spacing: dp(8)) {
                Group {
                    if step.sensitive {
                        SecureField(step.placeholder ?? "Enter sensitive value…", text: $model.stepTextDraft)
                    } else {
                        TextField(step.placeholder ?? "Enter value…", text: $model.stepTextDraft)
                            .autocorrectionDisabled()
                    }
                }
                .ocField()
                .submitLabel(.done)
                .onSubmit { submitText() }
                Button("Submit") { submitText() }
                    .ocButton(.primary)
                    .disabled(model.sending)
            }
        case "confirm":
            HStack(spacing: dp(8)) {
                Button("Confirm") { Task { await model.submitWizardStepAnswer(value: .bool(true)) } }
                    .ocButton(.primary)
                    .disabled(model.sending)
                Button("Decline") { Task { await model.submitWizardStepAnswer(value: .bool(false)) } }
                    .ocButton()
                    .disabled(model.sending)
            }
        case "select":
            VStack(spacing: dp(8)) {
                ForEach(step.options) { option in
                    Button {
                        Task { await model.submitWizardStepAnswer(value: option.rawValue) }
                    } label: {
                        CustodianOptionTile(title: option.label, note: option.hint)
                    }
                    .ocPress()
                    .disabled(model.sending)
                }
            }
        case "multiselect":
            VStack(spacing: dp(8)) {
                ForEach(step.options) { option in
                    let picked = model.stepSelectedMultiIds.contains(option.id)
                    Button {
                        if picked { model.stepSelectedMultiIds.remove(option.id) } else { model.stepSelectedMultiIds.insert(option.id) }
                    } label: {
                        CustodianOptionTile(title: option.label, note: option.hint, picked: picked)
                    }
                    .ocPress()
                }
            }
            Button("Continue (\(model.stepSelectedMultiIds.count) selected)") {
                let chosen = step.options.filter { model.stepSelectedMultiIds.contains($0.id) }.map(\.rawValue)
                Task { await model.submitWizardStepAnswer(value: .array(chosen)) }
            }
            .ocButton(.primary)
            .disabled(model.sending)
        default:
            Button("Continue") { Task { await model.submitWizardStepAnswer(value: nil) } }
                .ocButton(.primary)
                .disabled(model.sending)
        }
    }

    private func submitText() {
        guard !model.sending else { return }
        let value = model.stepTextDraft
        Task { await model.submitWizardStepAnswer(value: .string(value)) }
    }
}

private struct CustodianApprovalCard: View {
    var model: OpenClawCustodianModel
    var approval: OpenClawCustodianModel.SystemApproval

    var body: some View {
        OCCard {
            HStack(alignment: .firstTextBaseline) {
                // The kit draws the look; the page does not ask which look is on.
                OCChip("Approval needed", tone: .warn, dot: true)
                    .accessibilityLabel("Approval needed")
                Spacer(minLength: 0)
                OCHint("system-agent")
            }
            Text(approval.title)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            if !approval.description.isEmpty { OCHint(approval.description) }
            HStack(spacing: dp(8)) {
                Button("Approve once") { Task { await model.resolveApproval(approval, decision: "allow-once") } }
                    .ocButton(.primary)
                    .disabled(model.sending)
                Button("Deny") { Task { await model.resolveApproval(approval, decision: "deny") } }
                    .ocButton(.danger)
                    .disabled(model.sending)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous)
                .strokeBorder(Color.hqOrange.opacity(0.32), lineWidth: HQShape.hairline)
                .allowsHitTesting(false)
        }
    }
}

/// The message box pinned to the bottom. While OpenClaw waits for a secret it masks the typing and shows a lock.
private struct CustodianComposer: View {
    @Bindable var model: OpenClawCustodianModel
    var wide: Bool

    private var canSend: Bool {
        !model.sending && !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: dp(8)) {
            if model.sensitiveInput {
                Image(systemName: "lock.fill")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqOrange)
                    .accessibilityHidden(true)
                SecureField("Enter sensitive value…", text: $model.draft)
                    .accessibilityHint("Your entry is masked and is not shown in the chat")
            } else {
                TextField("Message OpenClaw…", text: $model.draft)
            }
            Button {
                Task { await model.send() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(canSend ? Color.hqOnTint : Color.hqLabel2)
                    .frame(width: dp(30), height: dp(30))
                    .background(canSend ? OCColor.accent : OCColor.inset, in: Circle())
                    // With nothing to send the disc still shows on the field: a hairline ring in the look.
                    .overlay { if !canSend && OCLook.on { Circle().strokeBorder(OCColor.strongEdge, lineWidth: HQShape.hairline) } }
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("openclaw.custodian.send")
        }
        .textFieldStyle(.plain)
        .font(Font.hq(.body))
        .foregroundStyle(Color.hqLabel)
        .submitLabel(.send)
        .onSubmit { if canSend { Task { await model.send() } } }
        .padding(.leading, dp(16))
        .padding(.trailing, dp(8))
        .frame(minHeight: dp(DeviceWord.isMac ? 44 : 48))
        .ocCardBack(.card, fill: OCColor.field)
        .frame(maxWidth: dp(CustodianMetrics.column))
        .padding(.horizontal, OCLook.gutter(wide))
        .padding(.top, dp(6))
        .padding(.bottom, dp(8))
        .frame(maxWidth: .infinity)
        .background(OCColor.page)
        .accessibilityIdentifier("openclaw.custodian.message")
    }
}

/// Recent changes: what changed on this system, newest first. A sheet on a phone, a side column in a wide pane.
private struct OpenClawRecentChangesView: View {
    var model: OpenClawCustodianModel
    var inSheet: Bool
    var close: () -> Void

    var body: some View {
        OCPage(maxWidth: .infinity) {
            if !inSheet {
                HStack(alignment: .center) {
                    Text("Recent changes")
                        .font(Font.hq(.headline))
                        .foregroundStyle(Color.hqLabel)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button(action: close) { Image(systemName: "xmark") }
                        .ocButton(.ghost, iconOnly: true)
                        .accessibilityLabel("Close")
                }
            }
            OCHint("What changed on this system, newest first.")
            if let error = model.changesError {
                OCNotice(error, tone: .bad) {
                    Button("Try again") { Task { await model.loadChanges(append: false) } }.ocButton()
                }
            }
            if model.changes.isEmpty {
                if model.loadingMoreChanges {
                    HQDelayedProgressView(label: "Loading changes…")
                } else if model.changesError == nil {
                    OCEmpty("No recorded changes yet", systemImage: "clock.arrow.circlepath")
                }
            } else {
                ForEach(model.changes) { change in
                    OCDivider()
                    CustodianChangeBlock(change: change)
                }
                if model.changesNextCursor != nil {
                    Button(model.loadingMoreChanges ? "Loading…" : "Load more") {
                        Task { await model.loadChanges(append: true) }
                    }
                    .ocButton(.secondary, fullWidth: inSheet)
                    .disabled(model.loadingMoreChanges)
                    .accessibilityIdentifier("openclaw.custodian.changes.more")
                }
            }
        }
        .refreshable { await model.loadChanges(append: false) }
        .accessibilityIdentifier("openclaw.custodian.changes")
    }
}

private struct CustodianChangeBlock: View {
    var change: OpenClawCustodianModel.ChangeEntry

    private var sourceName: String {
        switch change.source.lowercased() {
        case "manual", "manual-edit", "manual_edit": return "manual edit"
        case "plugin-install", "plugin_install": return "plugin install"
        case "cli": return "CLI"
        default: return change.source
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .center, spacing: dp(6)) {
                OCChip(sourceName)
                if change.kind != "operation", change.kind != change.source { OCChip(change.kind) }
                if change.opaqueChange { OCChip("external", tone: .warn) }
                if change.invalid { OCChip("invalid", tone: .bad) }
                Spacer(minLength: 0)
                if let ms = change.atMs, ms > 0 {
                    Text(Date(timeIntervalSince1970: ms / 1000.0).formatted(.relative(presentation: .named)))
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel2)
                }
            }
            Text(change.summary)
                .font(Font.hq(.footnote, weight: .medium))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            if change.invalid {
                Text("This manual edit did not pass configuration validation.")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if change.changedPaths.isEmpty {
                if change.opaqueChange {
                    OCHint("Formatting or comments changed without visible configuration path changes.")
                }
            } else {
                OCHint("Changed paths (\(change.changedPaths.count))")
                Text(change.changedPaths.joined(separator: "\n"))
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Meetings / Transcripts & Logbook

@MainActor
enum OpenClawMeetingsLogbookScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawMeetingsLogbookModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.meetings, identifier: "openclaw.meetings.page", OpenClawMeetingsLogbookView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        // Meeting capture has no page of its own in HQ yet: it opens the OpenClaw Config page.
        model.openMeetingCapture = { [weak page] in
            guard let nav = page?.navigationController else { return }
            nav.pushViewController(OpenClawConfigScreen.make(client: client, account: account), animated: true)
        }
        if !DeviceWord.isMac {
            // On a phone or iPad the two head actions live in the nav bar (the Mac draws them in the page's head).
            let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
                Task { await model?.load() }
            })
            refresh.accessibilityLabel = "Refresh"
            refresh.accessibilityIdentifier = "openclaw.meetings.refresh"
            let capture = UIBarButtonItem(image: UIImage(systemName: "gearshape"), primaryAction: UIAction { [weak model] _ in
                model?.openMeetingCapture?()
            })
            capture.accessibilityLabel = "Meeting capture"
            capture.accessibilityIdentifier = "openclaw.meetings.capture"
            page.navigationItem.rightBarButtonItems = [refresh, capture]
        }
        return page
    }
}

@MainActor @Observable
final class OpenClawMeetingsLogbookModel {
    enum Tab: String, CaseIterable, Identifiable {
        case meetings = "Meetings"
        case logbook = "Logbook"
        var id: String { rawValue }
    }

    struct ProviderStatus: Identifiable, Hashable {
        var id: String
        var name: String
        var availability: String
    }

    struct TranscriptRow: Identifiable, Hashable {
        var id: String
        var title: String
        var provider: String
        var startedAt: String
        var endedAt: String = ""
        var active: Bool
        var utteranceCount: Int
        var participants: [String]
        var hasSummary: Bool
        var overview: String?
    }

    struct Utterance: Identifiable, Hashable {
        var id: String
        var sequence: Int
        var speaker: String
        var startedAt: String?
        var text: String
    }

    /// The meetings of one day, under its heading.
    struct TranscriptDay: Identifiable, Hashable {
        var id: String
        var title: String
        var rows: [TranscriptRow]
    }

    typealias LogbookDay = OpenClawLogbookSupport.DayRow
    typealias LogbookCard = OpenClawLogbookSupport.TimelineCard
    typealias LogbookStats = OpenClawLogbookSupport.TimelineStats

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    /// Opens the page that holds meeting capture's settings (set by the screen, which owns the navigation).
    @ObservationIgnored var openMeetingCapture: (() -> Void)?

    var tab: Tab = .meetings

    // Meetings (`transcripts.*`)
    var transcriptProviders: [ProviderStatus] = []
    var activeCaptureCount = 0
    var transcripts: [TranscriptRow] = []
    var transcriptQuery = ""
    var transcriptsNextCursor: String?
    var transcriptsError: String?
    private var meetingsRead: UUID?
    var meetingsLoading: Bool { meetingsRead != nil }
    private(set) var appliedMeetingFilters: [String] = []
    /// The archive refused this operator (drawn as the "Transcript access is restricted" card).
    var transcriptsRestricted = false
    /// The page of meetings shown (Next page swaps the rows, as the web page does).
    var transcriptsPage = 1
    // The folded Filters group: exact-match ids and a started-at range (`yyyy-mm-dd`, UTC), sent with `transcripts.list`.
    var filtersOpen = false
    var filterProviderId = ""
    var filterAccountId = ""
    var filterAgentId = ""
    var filterStartedAfter = ""
    var filterStartedBefore = ""

    // Meeting Reader Sheet (`transcripts.get`, `transcripts.summarize`, `transcripts.export`)
    var readerRow: TranscriptRow?
    var readerSummaryMarkdown = ""
    var readerSummarySource = ""
    var readerDecisions: [String] = []
    var readerActionItems: [String] = []
    var readerUtterances: [Utterance] = []
    var readerUtteranceQuery = ""
    var readerUtteranceCursor: String?
    /// The search the lines shown were loaded with (its matches are tinted; "Clear search" empties it).
    var readerAppliedQuery = ""
    private var readerRead: UUID?
    var readerLoading: Bool { readerRead != nil }
    var readerError: String?

    // Logbook (`logbook.*`)
    var logbookDiagnostic: OpenClawLogbookSupport.EmptyDiagnostic = .none
    var logbookError: String?
    var logbookCaptureEnabled = false
    var logbookCapturePaused = false
    var logbookNodeName: String?
    var logbookNodeId: String?
    var logbookVisionModel: String?
    var logbookPendingFrames = 0
    var logbookAnalysisRunning = false
    var logbookLastCaptureError: String?
    var logbookCaptureIntervalSeconds: Int?
    /// `logbook.status` answered (so a missing vision model is a fact, not a page still loading).
    var logbookStatusLoaded = false
    var logbookToday = ""
    var selectedDay = "" {
        didSet {
            guard selectedDay != oldValue else { return }
            logbookCards = []
            logbookStats = nil
            standupText = ""
            askAnswer = ""
        }
    }
    private var timelineRead: UUID?
    var timelineLoading: Bool { timelineRead != nil }
    var generatingStandup = false
    var logbookDays: [LogbookDay] = []
    var logbookCards: [LogbookCard] = []
    var logbookStats: LogbookStats?
    var standupText = ""
    var askDraft = ""
    var askAnswer = ""

    // Keyframe preview (`logbook.frame`)
    var previewKeyframeImage: UIImage?
    var previewKeyframeTitle = ""
    var showKeyframeSheet = false

    var busy = false
    var noticeMessage: String?
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "plugins.setEnabled")
    }

    var canWrite: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "logbook.standup")
    }

    func load() async {
        errorMessage = nil
        async let meetings: Void = loadMeetings(append: false)
        await loadLogbook()
        await meetings
    }

    // MARK: Meetings (`transcripts.*`)

    var meetingFilters: [String] {
        [transcriptQuery, filterProviderId, filterAccountId, filterAgentId, filterStartedAfter, filterStartedBefore]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var hasMeetingFilters: Bool { meetingFilters.contains { !$0.isEmpty } }
    var meetingFiltersApplied: Bool { appliedMeetingFilters.contains { !$0.isEmpty } }
    var meetingFiltersChanged: Bool { !appliedMeetingFilters.isEmpty && meetingFilters != appliedMeetingFilters }

    func clearMeetingFilters() async {
        transcriptQuery = ""
        filterProviderId = ""
        filterAccountId = ""
        filterAgentId = ""
        filterStartedAfter = ""
        filterStartedBefore = ""
        await loadMeetings(append: false)
    }

    /// The rows grouped by the day they started, in the order the gateway sent them (newest first).
    var transcriptDays: [TranscriptDay] {
        var days: [TranscriptDay] = []
        let calendar = Calendar.current
        for row in transcripts {
            let started = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(row.startedAt))
                ?? (try? Date.ISO8601FormatStyle().parse(row.startedAt))
            let key: String
            let title: String
            if let started {
                let day = calendar.startOfDay(for: started)
                key = String(Int(day.timeIntervalSince1970))
                let short = day.formatted(.dateTime.month(.abbreviated).day())
                if calendar.isDateInToday(day) {
                    title = "Today · \(short)"
                } else if calendar.isDateInYesterday(day) {
                    title = "Yesterday · \(short)"
                } else {
                    title = "\(day.formatted(.dateTime.weekday(.wide))) · \(short)"
                }
            } else {
                key = "unknown"
                title = "Date unknown"
            }
            if let last = days.indices.last, days[last].id == key {
                days[last].rows.append(row)
            } else if let earlier = days.firstIndex(where: { $0.id == key }) {
                days[earlier].rows.append(row)
            } else {
                days.append(TranscriptDay(id: key, title: title, rows: [row]))
            }
        }
        return days
    }

    /// A date filter as the web page sends it: a bare `yyyy-mm-dd` becomes that day's start in UTC.
    static func meetingFilterDate(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        let bare = parts.count == 3 && parts[0].count == 4 && parts[1].count == 2 && parts[2].count == 2
            && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
        return bare ? "\(text)T00:00:00.000Z" : text
    }

    /// `append`: the next page. It replaces the rows shown (the page is "Page n", with First page / Next page).
    func loadMeetings(append: Bool) async {
        if append && (meetingsLoading || meetingFiltersChanged || (transcriptsNextCursor ?? "").isEmpty) { return }
        let id = UUID()
        meetingsRead = id
        defer { if meetingsRead == id { meetingsRead = nil } }
        transcriptsError = nil
        if !append, let st = try? await client.openClawNativeRequest("transcripts.status", params: .object([:]), timeout: .seconds(12)) {
            guard id == meetingsRead, !Task.isCancelled else { return }
            transcriptProviders = (st["providers"]?.array ?? []).compactMap { p in
                guard let pid = p["providerId"]?.string else { return nil }
                return ProviderStatus(id: pid, name: p["name"]?.string ?? pid, availability: p["availability"]?.string ?? "unknown")
            }
            activeCaptureCount = st["active"]?.array?.count ?? 0
        }

        guard id == meetingsRead, !Task.isCancelled else { return }
        let filters = meetingFilters
        var params: [String: JSONValue] = ["limit": .number(40)]
        let q = transcriptQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["query"] = .string(String(q.prefix(256))) }
        for (key, raw) in [("providerId", filterProviderId), ("accountId", filterAccountId), ("agentId", filterAgentId)] {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { params[key] = .string(value) }
        }
        if let after = Self.meetingFilterDate(filterStartedAfter) { params["startedAfter"] = .string(after) }
        if let before = Self.meetingFilterDate(filterStartedBefore) { params["startedBefore"] = .string(before) }
        if append, let cur = transcriptsNextCursor, !cur.isEmpty { params["cursor"] = .string(cur) }

        do {
            let tr = try await client.openClawNativeRequest("transcripts.list", params: .object(params), timeout: .seconds(15))
            guard id == meetingsRead, !Task.isCancelled else { return }
            transcriptsRestricted = false
            appliedMeetingFilters = filters
            let rows: [TranscriptRow] = (tr["sessions"]?.array ?? []).compactMap { s in
                guard let sel = s["selector"]?.string else { return nil }
                return TranscriptRow(
                    id: sel,
                    title: RosterText.trimmed(s["title"]) ?? sel,
                    provider: RosterText.trimmed(s["providerName"]) ?? RosterText.trimmed(s["providerId"]) ?? "transcript",
                    startedAt: s["startedAt"]?.string ?? "",
                    endedAt: s["endedAt"]?.string ?? s["stoppedAt"]?.string ?? "",
                    active: s["active"]?.bool ?? false,
                    utteranceCount: s["utteranceCount"]?.int ?? 0,
                    participants: (s["participants"]?.array ?? []).compactMap(\.string),
                    hasSummary: s["hasSummary"]?.bool ?? false,
                    overview: RosterText.trimmed(s["overview"])
                )
            }
            transcripts = rows
            transcriptsPage = append ? transcriptsPage + 1 : 1
            transcriptsNextCursor = RosterText.trimmed(tr["nextCursor"])
        } catch {
            guard id == meetingsRead, !Task.isCancelled else { return }
            if OpenClawErrors.isMissingScope(error) {
                transcriptsRestricted = true
                transcripts = []
                readerRow = nil
            } else if OpenClawErrors.isUnknownMethod(error) {
                transcriptsError = "This gateway doesn’t support meeting transcripts."
            } else {
                transcriptsError = OpenClawErrors.message(for: error)
            }
        }
    }

    func openReader(for row: TranscriptRow) {
        readerRow = row
        readerError = nil
        readerSummaryMarkdown = ""
        readerSummarySource = ""
        readerDecisions = []
        readerActionItems = []
        readerUtterances = []
        readerUtteranceQuery = ""
        readerAppliedQuery = ""
        readerUtteranceCursor = nil
        Task { await loadReader(appendUtterances: false) }
    }

    func loadReader(appendUtterances: Bool) async {
        guard let row = readerRow else { return }
        if appendUtterances && (readerLoading || readerUtteranceCursor == nil) { return }
        let id = UUID()
        readerRead = id
        readerError = nil
        defer { if id == readerRead { readerRead = nil } }
        var params: [String: JSONValue] = [
            "selector": .string(row.id),
            "includeUtterances": .bool(true),
            "limit": .number(100),
        ]
        let q = appendUtterances ? readerAppliedQuery : readerUtteranceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["query"] = .string(q) }
        if appendUtterances, let cur = readerUtteranceCursor, !cur.isEmpty {
            params["cursor"] = .string(cur)
        }
        do {
            let res = try await client.openClawNativeRequest("transcripts.get", params: .object(params), timeout: .seconds(20))
            guard id == readerRead, row.id == readerRow?.id, !Task.isCancelled else { return }
            applyReaderPayload(res, appendUtterances: appendUtterances)
            readerAppliedQuery = q
        } catch {
            guard id == readerRead, row.id == readerRow?.id, !Task.isCancelled else { return }
            readerError = OpenClawErrors.message(for: error)
        }
    }

    func summarizeReader() async {
        guard let row = readerRow else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            // Native client uses 120s timeout for LLM transcript summarization.
            let res = try await client.openClawNativeRequest("transcripts.summarize", params: .object([
                "selector": .string(row.id),
            ]), timeout: .seconds(120))
            guard row.id == readerRow?.id else { return }
            applyReaderPayload(res, appendUtterances: false)
            noticeMessage = "Summary generated."
        } catch {
            guard row.id == readerRow?.id else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func exportTranscript(format: String) async {
        guard let row = readerRow else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("transcripts.export", params: .object([
                "selector": .string(row.id),
                "format": .string(format),
            ]), timeout: .seconds(30))
            guard let b64 = res["data"]?.string, let data = await OpenClawShareHelper.decodeBase64(b64) else {
                errorMessage = "Export returned empty data."
                return
            }
            let filename = RosterText.trimmed(res["filename"]) ?? "transcript.\(format == "jsonl" ? "jsonl" : "md")"
            OpenClawShareHelper.share(data: data, filename: filename)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyReaderPayload(_ res: JSONValue, appendUtterances: Bool) {
        if let sum = res["summary"], sum.object != nil {
            readerSummaryMarkdown = sum["markdown"]?.string ?? sum["overview"]?.string ?? ""
            readerSummarySource = [RosterText.trimmed(sum["source"]), RosterText.trimmed(sum["model"])].compactMap { $0 }.joined(separator: " · ")
            readerDecisions = (sum["decisions"]?.array ?? []).compactMap(\.string)
            readerActionItems = (sum["actionItems"]?.array ?? []).compactMap(\.string)
        }
        let parsedUtts: [Utterance] = (res["utterances"]?.array ?? []).map { u in
            let seq = u["sequence"]?.int ?? 0
            return Utterance(
                id: u["id"]?.string ?? "u-\(seq)",
                sequence: seq,
                speaker: RosterText.trimmed(u["speakerLabel"]) ?? RosterText.trimmed(u["speakerId"]) ?? "Unknown speaker",
                startedAt: RosterText.trimmed(u["startedAt"]),
                text: u["text"]?.string ?? ""
            )
        }
        if appendUtterances {
            let seen = Set(readerUtterances.map(\.id))
            readerUtterances.append(contentsOf: parsedUtts.filter { !seen.contains($0.id) })
        } else if !parsedUtts.isEmpty || res["utterances"] != nil {
            readerUtterances = parsedUtts
        }
        readerUtteranceCursor = RosterText.trimmed(res["nextCursor"])
    }

    // MARK: Logbook (`logbook.*`)

    func loadLogbook() async {
        logbookError = nil
        logbookDiagnostic = .none

        var statusErr: Error?
        do {
            let lb = try await client.openClawNativeRequest("logbook.status", params: .object([:]), timeout: .seconds(15))
            logbookCaptureEnabled = lb["captureEnabled"]?.bool ?? false
            logbookCapturePaused = lb["capturePaused"]?.bool ?? false
            logbookNodeId = RosterText.trimmed(lb["nodeId"])
            logbookNodeName = RosterText.trimmed(lb["nodeName"])
            logbookVisionModel = RosterText.trimmed(lb["visionModel"])
            logbookPendingFrames = lb["pendingFrames"]?.int ?? 0
            logbookAnalysisRunning = lb["analysisRunning"]?.bool ?? false
            logbookLastCaptureError = RosterText.trimmed(lb["lastCaptureError"])
            logbookCaptureIntervalSeconds = lb["captureIntervalSeconds"]?.int
            logbookStatusLoaded = true
            logbookToday = RosterText.trimmed(lb["today"]) ?? logbookToday
            if selectedDay.isEmpty, !logbookToday.isEmpty { selectedDay = logbookToday }
        } catch {
            statusErr = error
            logbookError = OpenClawErrors.message(for: error)
        }

        if statusErr == nil {
            if let daysRes = try? await client.openClawNativeRequest("logbook.days", params: .object([:]), timeout: .seconds(12)) {
                logbookDays = OpenClawLogbookSupport.parseDays(daysRes["days"]?.array ?? [])
                if selectedDay.isEmpty, let first = logbookDays.first?.day { selectedDay = first }
            }
            await loadLogbookDay()
        } else {
            logbookCards = []
            logbookStats = nil
        }

        logbookDiagnostic = OpenClawLogbookSupport.classifyEmptyState(
            statusError: statusErr,
            captureEnabled: logbookCaptureEnabled,
            nodeId: logbookNodeId,
            nodeName: logbookNodeName,
            cardsCount: logbookCards.count
        )
    }

    func loadLogbookDay() async {
        let day = selectedDay
        let id = UUID()
        timelineRead = id
        logbookError = nil
        defer { if timelineRead == id { timelineRead = nil } }
        var params: [String: JSONValue] = [:]
        if !selectedDay.isEmpty { params["day"] = .string(selectedDay) }
        do {
            let tl = try await client.openClawNativeRequest("logbook.timeline", params: .object(params), timeout: .seconds(15))
            guard timelineRead == id, selectedDay == day, !Task.isCancelled else { return }
            logbookCards = OpenClawLogbookSupport.parseTimelineCards(tl["cards"]?.array ?? [])
            logbookStats = OpenClawLogbookSupport.parseStats(tl["stats"])
        } catch {
            guard timelineRead == id, selectedDay == day, !Task.isCancelled else { return }
            logbookError = OpenClawErrors.message(for: error)
            return
        }
        // Load cached standup first (refresh: false)
        if canWrite {
            var stParams: [String: JSONValue] = ["refresh": .bool(false)]
            if !selectedDay.isEmpty { stParams["day"] = .string(selectedDay) }
            if let st = try? await client.openClawNativeRequest("logbook.standup", params: .object(stParams), timeout: .seconds(15)) {
                guard timelineRead == id, selectedDay == day, !Task.isCancelled else { return }
                standupText = st["text"]?.string ?? ""
            }
        }
    }

    func enableLogbookPlugin() async {
        guard isAdmin else {
            errorMessage = "Enabling the Logbook plugin requires operator.admin scope."
            return
        }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("plugins.setEnabled", params: .object([
                "pluginId": .string("logbook"),
                "enabled": .bool(true),
            ]), timeout: .seconds(25))
            noticeMessage = "Enabled Logbook plugin. Reloading…"
            try? await Task.sleep(for: .milliseconds(800))
            await loadLogbook()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func setCapturePaused(_ paused: Bool) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("logbook.capture.set", params: .object([
                "paused": .bool(paused),
            ]), timeout: .seconds(15))
            logbookCapturePaused = res["capturePaused"]?.bool ?? paused
            noticeMessage = logbookCapturePaused ? "Screen capture paused." : "Screen capture resumed."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func analyzeNow() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("logbook.analyze.now", params: .object([:]), timeout: .seconds(20))
            let started = res["started"]?.bool ?? true
            noticeMessage = started ? "Started Logbook frame analysis." : (res["reason"]?.string ?? "Analysis did not start.")
            await loadLogbook()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadKeyframe(_ frameId: Int, title: String) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("logbook.frame", params: .object([
                "frameId": .number(Double(frameId)),
            ]), timeout: .seconds(20))
            guard let b64 = res["base64"]?.string,
                  let img = await OpenClawShareHelper.decodeImage(fromBase64: b64) else {
                errorMessage = "Could not decode keyframe screenshot."
                return
            }
            previewKeyframeImage = img
            previewKeyframeTitle = title
            showKeyframeSheet = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func regenerateStandup() async {
        let day = selectedDay
        generatingStandup = true
        busy = true
        errorMessage = nil
        defer {
            busy = false
            generatingStandup = false
        }
        var params: [String: JSONValue] = ["refresh": .bool(true)]
        if !selectedDay.isEmpty { params["day"] = .string(selectedDay) }
        do {
            let res = try await client.openClawNativeRequest("logbook.standup", params: .object(params), timeout: .seconds(45))
            guard selectedDay == day, !Task.isCancelled else { return }
            standupText = res["text"]?.string ?? ""
        } catch {
            guard selectedDay == day, !Task.isCancelled else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func askLogbook() async {
        let day = selectedDay
        let q = askDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = ["question": .string(q)]
        if !selectedDay.isEmpty { params["day"] = .string(selectedDay) }
        do {
            let res = try await client.openClawNativeRequest("logbook.ask", params: .object(params), timeout: .seconds(35))
            guard selectedDay == day, !Task.isCancelled else { return }
            askAnswer = res["answer"]?.string ?? ""
        } catch {
            guard selectedDay == day, !Task.isCancelled else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

// [openclaw-look] Meetings & Logbook, laid out once from the look kit. Meetings: capture chips, search and the folded
// filters, meetings grouped by day, and a reader with Summary and Transcript tabs (a sheet on a phone, the right-hand
// column in a wide pane). Logbook: the day bar and status chips, timeline cards, and the three side cards.
struct OpenClawMeetingsLogbookView: View {
    @Bindable var model: OpenClawMeetingsLogbookModel
    @Environment(\.horizontalSizeClass) var sizeClass

    private var wide: Bool { sizeClass == .regular }
    private var tabOptions: [(title: String, value: OpenClawMeetingsLogbookModel.Tab)] {
        OpenClawMeetingsLogbookModel.Tab.allCases.map { (title: $0.rawValue, value: $0) }
    }
    private var subtitle: String {
        model.tab == .meetings
            ? "Meeting notes and transcripts across this gateway."
            : "Screen timeline summaries, daily standups, and activity Q&A."
    }

    var body: some View {
        OCPage(subtitle: wide ? subtitle : nil, maxWidth: wide ? .infinity : 980,
               actions: { headActions }, content: { pageContent })
            .refreshable { await model.load() }
            .onChange(of: model.selectedDay) { old, _ in
                // loadLogbook() already fetches the first day after it resolves the default.
                if !old.isEmpty { Task { await model.loadLogbookDay() } }
            }
            .sheet(item: Binding(get: { wide ? nil : model.readerRow }, set: { if !wide { model.readerRow = $0 } })) { row in
                MeetingReaderSheet(model: model, row: row)
            }
            .sheet(isPresented: $model.showKeyframeSheet) {
                LogbookKeyframeSheet(model: model)
            }
    }

    @ViewBuilder private var headActions: some View {
        OCSeg("View", options: tabOptions, selection: $model.tab)
        if DeviceWord.isMac {
            if model.tab == .meetings, model.openMeetingCapture != nil {
                Button {
                    model.openMeetingCapture?()
                } label: {
                    Label("Meeting capture", systemImage: "gearshape")
                }
                .ocButton()
                .accessibilityIdentifier("openclaw.meetings.capture")
            }
            Button {
                Task { await model.load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .ocButton(.secondary, iconOnly: true)
            .accessibilityLabel("Refresh")
            .accessibilityIdentifier("openclaw.meetings.refresh")
        }
    }

    @ViewBuilder private var pageContent: some View {
        if !wide {
            OCSeg("View", options: tabOptions, selection: $model.tab, fills: true)
                .labelsHidden()
            Text(subtitle)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok)
        }
        if let error = model.errorMessage {
            OCNotice(error, tone: .bad)
        }
        switch model.tab {
        case .meetings: MeetingsTabView(model: model, wide: wide)
        case .logbook: LogbookTabView(model: model, wide: wide)
        }
    }
}

// MARK: Meetings tab

private enum MeetingsText {
    static let docs = URL(string: "https://docs.openclaw.ai/cli/transcripts")

    static func date(_ iso: String) -> Date? {
        guard !iso.isEmpty else { return nil }
        if let made = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso) { return made }
        return try? Date.ISO8601FormatStyle().parse(iso)
    }

    static func clock(_ iso: String) -> String {
        date(iso)?.formatted(date: .omitted, time: .shortened) ?? iso
    }

    /// "Today", "Yesterday", or the short date.
    static func dayWord(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// A day's heading: "Today · Dec 8", "Yesterday · Dec 7", "Monday · Dec 1".
    static func dayTitle(_ date: Date) -> String {
        let calendar = Calendar.current
        let short = date.formatted(.dateTime.month(.abbreviated).day())
        if calendar.isDateInToday(date) { return "Today · \(short)" }
        if calendar.isDateInYesterday(date) { return "Yesterday · \(short)" }
        return "\(date.formatted(.dateTime.weekday(.wide))) · \(short)"
    }

    static func length(from start: Date, to end: Date) -> String? {
        let minutes = Int((end.timeIntervalSince(start) / 60).rounded())
        guard minutes > 0 else { return nil }
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes) min"
    }

    /// The row's grey line: when, how long, where from, how much was saved.
    static func line(_ row: OpenClawMeetingsLogbookModel.TranscriptRow, range: Bool = false) -> String {
        var parts: [String] = []
        if let start = date(row.startedAt) {
            let clock = start.formatted(date: .omitted, time: .shortened)
            if row.active {
                parts.append("\(clock) – in progress")
            } else if range, let end = date(row.endedAt) {
                parts.append("\(dayWord(start)) \(clock) – \(end.formatted(date: .omitted, time: .shortened))")
            } else {
                parts.append(range ? "\(dayWord(start)) \(clock)" : clock)
                if let end = date(row.endedAt), let length = length(from: start, to: end) { parts.append(length) }
            }
        } else if row.active {
            parts.append("In progress")
        }
        parts.append(row.provider)
        parts.append(row.utteranceCount == 1 ? "1 line" : "\(row.utteranceCount.formatted()) lines")
        return parts.joined(separator: " · ")
    }
}

private struct MeetingsTabView: View {
    @Bindable var model: OpenClawMeetingsLogbookModel
    var wide: Bool

    var body: some View {
        MeetingsCaptureChips(model: model, wide: wide)
        if wide {
            HStack(alignment: .top, spacing: dp(16)) {
                VStack(alignment: .leading, spacing: dp(14)) {
                    MeetingsLibrary(model: model, wide: true)
                }
                .frame(width: dp(360))
                readerPane.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            MeetingsLibrary(model: model, wide: false)
        }
    }

    @ViewBuilder private var readerPane: some View {
        if let row = model.readerRow {
            OCCard(spacing: 12) {
                MeetingReaderContent(model: model, row: row, inSheet: false)
                    .id(row.id)
            }
        } else {
            OCCard {
                OCEmpty("Select a meeting", message: "Its summary and transcript open here.", systemImage: "text.bubble")
            }
        }
    }
}

/// Capture status as chips under the subtitle: live captures first, then one chip per transcript provider.
private struct MeetingsCaptureChips: View {
    var model: OpenClawMeetingsLogbookModel
    var wide: Bool

    var body: some View {
        if !model.transcriptProviders.isEmpty || model.activeCaptureCount > 0 {
            VStack(alignment: .leading, spacing: dp(8)) {
                if wide { OCLabel("Capture status") }
                OCChipFlow {
                    if model.activeCaptureCount > 0 {
                        OCChip(model.activeCaptureCount == 1 ? "1 live capture" : "\(model.activeCaptureCount) live captures",
                               tone: .bad, dot: true)
                    }
                    ForEach(model.transcriptProviders) { provider in
                        OCChip("\(provider.name) · \(provider.availability.capitalized)",
                               tone: MeetingsCaptureChips.tone(provider.availability), dot: true)
                    }
                }
            }
            .accessibilityIdentifier("openclaw.meetings.capture-status")
        }
    }

    /// A provider that is ready to capture reads green; one that is off or broken reads amber or red; anything else
    /// (unknown) stays grey.
    static func tone(_ availability: String) -> OCTone {
        switch availability.lowercased().trimmingCharacters(in: .whitespaces) {
        case "available", "enabled", "ready", "ok", "active", "configured", "connected", "running": .ok
        case "error", "failed", "unavailable", "broken": .bad
        case "disabled", "missing", "not_configured", "unconfigured", "needs_setup", "stopped": .warn
        default: .neutral
        }
    }
}

/// Search, the folded filters, and the meetings by day.
private struct MeetingsLibrary: View {
    @Bindable var model: OpenClawMeetingsLogbookModel
    var wide: Bool

    var body: some View {
        OCSearchField("Search meetings and transcripts", text: $model.transcriptQuery)
            .submitLabel(.search)
            .onSubmit { Task { await model.loadMeetings(append: false) } }
            .accessibilityIdentifier("openclaw.meetings.search")
        filters
        list
    }

    @ViewBuilder private var filters: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            OCChipFlow {
                let count = model.meetingFilters.dropFirst().filter { !$0.isEmpty }.count
                Button { model.filtersOpen.toggle() } label: {
                    Label(count == 0 ? "Filters" : "Filters · \(count)",
                          systemImage: model.filtersOpen ? "chevron.down" : "chevron.forward")
                }
                .ocButton(count > 0 ? OCButtonKind.secondary : OCButtonKind.ghost)
                .accessibilityValue(model.filtersOpen ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("openclaw.meetings.filters")
                if model.hasMeetingFilters || model.meetingFiltersApplied {
                    Button("Clear filters") { Task { await model.clearMeetingFilters() } }.ocButton(.ghost)
                }
                Button(model.meetingsLoading ? "Searching…" : "Search") {
                    Task { await model.loadMeetings(append: false) }
                }
                .ocButton(.primary)
                .disabled(model.meetingsLoading)
            }
            if model.filtersOpen {
                OCGrid(minimum: 140) {
                    field("Provider ID", text: $model.filterProviderId)
                    field("Account ID", text: $model.filterAccountId)
                    field("Agent ID", text: $model.filterAgentId)
                }
                OCGrid(minimum: 140) {
                    field("Started on or after", text: $model.filterStartedAfter, prompt: "yyyy-mm-dd")
                    field("Started before", text: $model.filterStartedBefore, prompt: "yyyy-mm-dd")
                }
                OCHint("Search titles, source IDs, saved summaries, and transcript text. Dates use UTC. Provider, account, and agent IDs are exact matches. Source meeting URLs and private source metadata are not searched.")
            }
            if model.meetingFiltersChanged && !model.meetingsLoading {
                OCHint("Search to apply your changes.")
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String = "") -> some View {
        OCFieldGroup(label) {
            TextField(prompt, text: text)
                .ocField()
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await model.loadMeetings(append: false) } }
                .accessibilityLabel(label)
        }
    }

    @ViewBuilder private var list: some View {
        if let error = model.transcriptsError {
            OCNotice(error, tone: .bad) {
                Button("Try again") { Task { await model.loadMeetings(append: false) } }.ocButton()
            }
        }
        if model.transcriptsRestricted {
            LogbookSetupCard(symbol: "lock", tone: .warn, title: "Transcript access is restricted",
                             message: "This connection needs operator read access and permission to read the shared archive. Ask a Gateway administrator to review your access.")
        } else if model.transcripts.isEmpty {
            if model.meetingsLoading {
                HQDelayedProgressView(label: "Loading meetings…")
            } else if model.transcriptsError == nil {
                empty
            }
        } else {
            ForEach(model.transcriptDays) { day in
                VStack(alignment: .leading, spacing: dp(8)) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(day.title)
                            .font(Font.hq(.footnote, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        Text(day.rows.count.formatted())
                            .font(Font.hq(.footnote))
                            .monospacedDigit()
                            .foregroundStyle(Color.hqLabel2)
                    }
                    OCRows {
                        ForEach(day.rows) { row in
                            Button {
                                model.openReader(for: row)
                            } label: {
                                MeetingRowView(row: row, selected: wide && model.readerRow?.id == row.id)
                            }
                            .ocPress()
                        }
                    }
                }
            }
        }
        if !model.transcriptsRestricted, model.transcriptsPage > 1 || model.transcriptsNextCursor != nil {
            HStack(spacing: dp(8)) {
                Text("Page \(model.transcriptsPage)")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                Spacer(minLength: 0)
                Button("First page") { Task { await model.loadMeetings(append: false) } }
                    .ocButton(.ghost)
                    .disabled(model.transcriptsPage <= 1)
                Button("Next page") { Task { await model.loadMeetings(append: true) } }
                    .ocButton()
                    .disabled(model.transcriptsNextCursor == nil || model.meetingFiltersChanged || model.meetingsLoading)
                    .accessibilityIdentifier("openclaw.meetings.next-page")
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if model.meetingFiltersApplied {
            OCEmpty("No matching meetings", message: "Try another search or remove a filter.", systemImage: "magnifyingglass")
        } else {
            OCEmpty("No meetings yet", message: "Connect a source to save meeting notes and transcripts.", systemImage: "text.bubble") {
                if let open = model.openMeetingCapture {
                    Button("Set up meeting capture", action: open).ocButton()
                } else if let docs = MeetingsText.docs {
                    Link("Set up meeting transcripts", destination: docs)
                }
            }
        }
    }
}

private struct MeetingRowView: View {
    var row: OpenClawMeetingsLogbookModel.TranscriptRow
    var selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(row.title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if row.active { OCChip("Live capture", tone: .bad, dot: true) }
            }
            Text(MeetingsText.line(row))
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if !row.participants.isEmpty {
                Text(row.participants.joined(separator: ", "))
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }
            if let overview = row.overview, !overview.isEmpty {
                Text(overview)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? OCColor.accent.opacity(0.12) : Color.clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(OCColor.accent).frame(width: dp(2)) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Meeting reader

private struct MeetingReaderSheet: View {
    var model: OpenClawMeetingsLogbookModel
    var row: OpenClawMeetingsLogbookModel.TranscriptRow

    var body: some View {
        NavigationStack {
            OCPage {
                MeetingReaderContent(model: model, row: row, inSheet: true)
            }
            .refreshable { await model.loadReader(appendUtterances: false) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MeetingDownloads(model: model, fullWidth: true)
                    .padding(.horizontal, dp(16))
                    .padding(.vertical, dp(8))
                    .background(OCColor.page)
            }
            .navigationTitle("Transcript reader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.readerRow = nil }
                }
            }
        }
    }
}

private struct MeetingDownloads: View {
    var model: OpenClawMeetingsLogbookModel
    var fullWidth: Bool

    var body: some View {
        HStack(spacing: dp(8)) {
            Button {
                Task { await model.exportTranscript(format: "markdown") }
            } label: {
                Label("Download Markdown", systemImage: "arrow.down.to.line")
            }
            .ocButton(.secondary, fullWidth: fullWidth)
            Button {
                Task { await model.exportTranscript(format: "jsonl") }
            } label: {
                Label("Download JSONL", systemImage: "arrow.down.to.line")
            }
            .ocButton(.secondary, fullWidth: fullWidth)
        }
        .disabled(model.busy)
    }
}

nonisolated private enum MeetingReaderTab: String, Hashable {
    case summary = "Summary"
    case transcript = "Transcript"
}

private struct MeetingReaderContent: View {
    @Bindable var model: OpenClawMeetingsLogbookModel
    var row: OpenClawMeetingsLogbookModel.TranscriptRow
    var inSheet: Bool
    @State var tab: MeetingReaderTab = .summary

    var body: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            head
            if let error = model.readerError {
                OCNotice(error, tone: .bad) {
                    Button("Try again") { Task { await model.loadReader(appendUtterances: false) } }.ocButton()
                }
            }
            if inSheet, let error = model.errorMessage {
                OCNotice(error, tone: .bad)
            }
            HStack(alignment: .center, spacing: dp(8)) {
                OCTabs([MeetingReaderTab.summary, .transcript], selection: $tab, identifier: "openclaw.meetings.reader.tabs") { $0.rawValue }
                if !inSheet { MeetingDownloads(model: model, fullWidth: false) }
            }
            switch tab {
            case .summary: MeetingSummaryTab(model: model)
            case .transcript: MeetingTranscriptTab(model: model)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(row.title)
                    .font(Font.hq(.title3, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if row.active { OCChip("Live capture", tone: .bad, dot: true) }
            }
            Text(MeetingsText.line(row, range: true))
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            if !row.participants.isEmpty {
                Text(row.participants.joined(separator: ", "))
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MeetingSummaryTab: View {
    var model: OpenClawMeetingsLogbookModel

    var body: some View {
        OCNotice("Check the transcript before relying on decisions or action items.")
        if model.readerSummaryMarkdown.isEmpty {
            OCHint(model.readerLoading ? "Loading summary…" : "No saved summary preview is available.")
        } else {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                OCChip("Model-generated notes")
                Spacer(minLength: 0)
                if !model.readerSummarySource.isEmpty { OCHint(model.readerSummarySource) }
            }
            Text(LocalizedStringKey(model.readerSummaryMarkdown))
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !model.readerDecisions.isEmpty { bullets("Decisions", model.readerDecisions) }
        if !model.readerActionItems.isEmpty { bullets("Action items", model.readerActionItems) }
        Button(model.busy ? "Summarizing…" : "Generate summary") {
            Task { await model.summarizeReader() }
        }
        .ocButton()
        .disabled(model.busy || !model.canWrite)
        .accessibilityIdentifier("openclaw.meetings.reader.summarize")
    }

    private func bullets(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            Text(title)
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            ForEach(items, id: \.self) { item in
                Text("• \(item)")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MeetingTranscriptTab: View {
    @Bindable var model: OpenClawMeetingsLogbookModel

    var body: some View {
        OCFieldGroup("Search within this transcript") {
            HStack(spacing: dp(8)) {
                OCSearchField("Find spoken words", text: $model.readerUtteranceQuery)
                    .submitLabel(.search)
                    .onSubmit { Task { await model.loadReader(appendUtterances: false) } }
                Button("Search") { Task { await model.loadReader(appendUtterances: false) } }
                    .ocButton()
            }
        }
        if !model.readerAppliedQuery.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                OCHint("Matching utterances for “\(model.readerAppliedQuery)” across this transcript, loaded in pages.")
                Button("Clear search") {
                    model.readerUtteranceQuery = ""
                    Task { await model.loadReader(appendUtterances: false) }
                }
                .buttonStyle(.plain)
                .font(Font.hq(.caption))
                .foregroundStyle(OCColor.accentText)
            }
        }
        if model.readerLoading && model.readerUtterances.isEmpty {
            HQDelayedProgressView(label: "Loading transcript…")
        } else if model.readerUtterances.isEmpty && model.readerError != nil {
            EmptyView()
        } else if model.readerUtterances.isEmpty {
            if !model.readerAppliedQuery.isEmpty {
                OCHint("No utterances matched.")
            } else if model.readerRow?.active == true {
                OCHint("Waiting for speech…")
            } else {
                OCHint("No speech captured")
            }
        } else {
            VStack(alignment: .leading, spacing: dp(10)) {
                ForEach(Array(model.readerUtterances.enumerated()), id: \.element.id) { index, utterance in
                    if index > 0 { OCDivider() }
                    line(utterance)
                }
            }
            if model.readerUtteranceCursor != nil {
                Button("Load more lines") { Task { await model.loadReader(appendUtterances: true) } }
                    .ocButton()
                    .disabled(model.readerLoading)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("openclaw.meetings.reader.more")
            }
        }
    }

    private func line(_ utterance: OpenClawMeetingsLogbookModel.Utterance) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                Text(utterance.speaker)
                    .font(Font.hq(.caption, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                if let started = utterance.startedAt {
                    Text(MeetingsText.clock(started))
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel3)
                }
            }
            Text(marked(utterance.text))
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The line with each match of the search in the accent colour.
    private func marked(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        let query = model.readerAppliedQuery
        guard !query.isEmpty else { return out }
        let ink = OCColor.accentText
        var from = out.startIndex
        while from < out.endIndex, let found = out[from...].range(of: query, options: .caseInsensitive) {
            out[found].swiftUI.foregroundColor = ink
            from = found.upperBound
        }
        return out
    }
}

// MARK: Logbook tab

private enum LogbookText {
    static func minutes(_ ms: Double) -> String {
        let mins = Int((ms / 60_000.0).rounded())
        if mins >= 60 { return "\(mins / 60)h \(String(format: "%02d", mins % 60))m" }
        return "\(mins)m"
    }

    static func clock(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000.0).formatted(date: .omitted, time: .shortened)
    }

    /// The day `count` days from `day` ("yyyy-MM-dd"), or nil when `day` is not a date.
    static func shift(_ day: String, by count: Int) -> String? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let moved = calendar.date(byAdding: .day, value: count, to: start) else { return nil }
        let made = calendar.dateComponents([.year, .month, .day], from: moved)
        return String(format: "%04d-%02d-%02d", made.year ?? 0, made.month ?? 0, made.day ?? 0)
    }

    /// A steady pick from the theme's tones for a category's name (the web page hashes the name to a hue).
    static func tone(_ category: String) -> OCTone {
        var hash: Int32 = 0
        for unit in category.lowercased().utf16 { hash = hash &* 31 &+ Int32(truncatingIfNeeded: unit) }
        let tones: [OCTone] = [.accent, .ok, .warn, .bad, .neutral]
        return tones[Int(hash.magnitude % UInt32(tones.count))]
    }
}

private struct LogbookTabView: View {
    @Bindable var model: OpenClawMeetingsLogbookModel
    var wide: Bool

    var body: some View {
        switch model.logbookDiagnostic {
        case .pluginDisabled:
            LogbookSetupCard(symbol: nil, tone: .neutral, title: "Logbook Plugin Disabled",
                             message: "Enable the bundled Logbook plugin to record screen timeline summaries, daily standups, and activity Q&A.",
                             actionTitle: model.isAdmin ? (model.busy ? "Enabling…" : "Enable Logbook") : nil,
                             actionDisabled: model.busy,
                             note: "Needs operator.admin scope",
                             action: { Task { await model.enableLogbookPlugin() } })
        case .serviceNotRunning:
            LogbookSetupCard(symbol: "pause.circle", tone: .warn, title: "Logbook Service Is Not Running",
                             message: model.logbookError ?? "The Logbook plugin is enabled, but its background capture/analysis service is currently stopped on the gateway.")
        case .noCaptureNode, .none:
            if model.logbookDiagnostic == .noCaptureNode {
                LogbookSetupCard(symbol: "exclamationmark.triangle", tone: .warn, title: "No macOS Capture Node Paired",
                                 message: "Logbook screen capture requires a paired macOS node with screen.snapshot permitted (not blocked by gateway.nodes.commands.deny).")
            } else if let error = model.logbookError {
                OCNotice(error, tone: .bad) {
                    Button("Try again") { Task { await model.loadLogbook() } }.ocButton()
                }
            }
            LogbookDayBar(model: model)
            LogbookStatusChips(model: model)
            if wide {
                HStack(alignment: .top, spacing: dp(16)) {
                    VStack(alignment: .leading, spacing: dp(10)) { LogbookTimeline(model: model) }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: dp(12)) {
                        LogbookGlanceCard(model: model, bars: true)
                        LogbookStandupCard(model: model)
                        LogbookAskCard(model: model)
                    }
                    .frame(width: dp(320))
                }
            } else {
                LogbookGlanceCard(model: model, bars: false)
                LogbookTimeline(model: model)
                LogbookStandupCard(model: model)
                LogbookAskCard(model: model)
            }
        }
    }
}

/// A setup or blocked state as its own card: an icon, the name, what to do, and the way forward when there is one.
private struct LogbookSetupCard: View {
    var symbol: String?
    var tone: OCTone
    var title: String
    var message: String
    var actionTitle: String?
    var actionDisabled = false
    var note: String?
    var action: (() -> Void)?

    var body: some View {
        OCCard(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(tone.color).accessibilityHidden(true)
                }
                Text(title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(message)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            if actionTitle != nil || note != nil {
                HStack(alignment: .center, spacing: dp(8)) {
                    if let actionTitle, let action {
                        Button(actionTitle, action: action)
                            .ocButton(.primary)
                            .disabled(actionDisabled)
                    }
                    Spacer(minLength: 0)
                    if let note { OCHint(note) }
                }
            }
        }
    }
}

/// The day bar: previous / next day around the date (its menu lists the days with their card counts), Today when on
/// an older day, then Pause / Resume and Analyze now.
private struct LogbookDayBar: View {
    @Bindable var model: OpenClawMeetingsLogbookModel

    private var onToday: Bool {
        model.logbookToday.isEmpty || model.selectedDay.isEmpty || model.selectedDay >= model.logbookToday
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: dp(8)) {
                days
                Spacer(minLength: dp(8))
                actions
            }
            VStack(alignment: .leading, spacing: dp(8)) {
                days
                actions
            }
        }
    }

    private var days: some View {
        HStack(spacing: dp(8)) {
            Button { step(-1) } label: { Image(systemName: "chevron.left") }
                .ocButton(.secondary, iconOnly: true)
                .disabled(model.selectedDay.isEmpty)
                .accessibilityLabel("Previous day")
            Menu {
                ForEach(model.logbookDays) { day in
                    Button("\(day.day) (\(day.cards) cards)") { model.selectedDay = day.day }
                }
            } label: {
                Text(model.selectedDay.isEmpty ? "Today" : model.selectedDay)
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                    .fixedSize()
            }
            .accessibilityLabel("Day")
            .accessibilityValue(model.selectedDay)
            .accessibilityIdentifier("openclaw.logbook.day")
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .ocButton(.secondary, iconOnly: true)
                .disabled(onToday)
                .accessibilityLabel("Next day")
            if !onToday {
                Button("Today") { model.selectedDay = model.logbookToday }
                    .ocButton(.ghost)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if model.canWrite {
            HStack(spacing: dp(8)) {
                Button(model.logbookCapturePaused ? "Resume" : "Pause") {
                    Task { await model.setCapturePaused(!model.logbookCapturePaused) }
                }
                .ocButton()
                .disabled(model.busy)
                .accessibilityIdentifier("openclaw.logbook.pause")
                Button("Analyze now") { Task { await model.analyzeNow() } }
                    .ocButton()
                    .disabled(model.busy)
                    .accessibilityIdentifier("openclaw.logbook.analyze")
            }
        }
    }

    private func step(_ count: Int) {
        guard let next = LogbookText.shift(model.selectedDay, by: count) else { return }
        if count > 0, !model.logbookToday.isEmpty, next > model.logbookToday { return }
        model.selectedDay = next
    }
}

/// Status chips, then the vision model and the last capture error as one caption line.
private struct LogbookStatusChips: View {
    var model: OpenClawMeetingsLogbookModel

    private var captureText: String {
        if model.logbookCapturePaused { return "Capture paused" }
        guard model.logbookCaptureEnabled else { return "Capture off" }
        if let seconds = model.logbookCaptureIntervalSeconds, seconds > 0 { return "Capturing every \(seconds)s" }
        return "Capturing"
    }

    var body: some View {
        let healthy = model.logbookCaptureEnabled && !model.logbookCapturePaused && model.logbookLastCaptureError == nil
        VStack(alignment: .leading, spacing: dp(6)) {
            OCChipFlow {
                OCChip(captureText, tone: healthy ? .ok : .warn, dot: true)
                if let node = model.logbookNodeName ?? model.logbookNodeId {
                    OCChip(node, systemImage: "desktopcomputer")
                }
                if model.logbookPendingFrames > 0 {
                    OCChip("\(model.logbookPendingFrames) frames queued")
                }
                if model.logbookAnalysisRunning { OCChip("Analyzing…", tone: .warn) }
                if model.logbookLastCaptureError != nil { OCChip("Capture error", tone: .bad) }
                if model.logbookStatusLoaded, model.logbookVisionModel == nil { OCChip("No vision model", tone: .warn) }
            }
            if let vision = model.logbookVisionModel {
                HStack(alignment: .firstTextBaseline, spacing: dp(4)) {
                    Text("Vision model:").font(Font.hq(.caption))
                    Text(vision).font(Font.hqSystem(.caption, design: .monospaced)).textSelection(.enabled)
                }
                .foregroundStyle(Color.hqLabel2)
            } else if model.logbookStatusLoaded {
                OCHint("Set plugins.entries.logbook.config.visionModel or configure tools.media models.")
            }
            if let error = model.logbookLastCaptureError {
                Text("Last capture error: \(error)")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("openclaw.logbook.status")
    }
}

private struct LogbookTimeline: View {
    var model: OpenClawMeetingsLogbookModel
    @State var open: Set<String> = []

    var body: some View {
        OCLabel("Timeline", count: model.logbookCards.count)
        if model.logbookCards.isEmpty {
            if model.timelineLoading || !model.logbookStatusLoaded && model.logbookError == nil {
                HQDelayedProgressView(label: "Loading timeline…")
            } else if model.logbookError == nil {
                OCCard {
                    OCEmpty("No timeline entries for this day", systemImage: "calendar")
                }
            }
        } else {
            ForEach(model.logbookCards) { card in
                LogbookTimelineCardView(model: model, card: card, open: open.contains(card.id)) {
                    if open.contains(card.id) { open.remove(card.id) } else { open.insert(card.id) }
                }
            }
        }
    }
}

/// One stretch of the day: the time range, a stripe in the category's colour, the title and one line, then the
/// category, app and length. Open, it shows the screen snapshot (tap for full size), the detail and distractions.
private struct LogbookTimelineCardView: View {
    var model: OpenClawMeetingsLogbookModel
    var card: OpenClawMeetingsLogbookModel.LogbookCard
    var open: Bool
    var toggle: () -> Void

    private var tone: OCTone { LogbookText.tone(card.category) }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            Button(action: toggle) { summary }
                .ocPress()
                .accessibilityValue(open ? "Open" : "Closed")
            if open { detail }
        }
        .padding(dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                if let start = card.startMs { Text(LogbookText.clock(start)) }
                if let end = card.endMs { Text(LogbookText.clock(end)) }
            }
            .font(Font.hqSystem(.caption2, design: .monospaced))
            .foregroundStyle(Color.hqLabel2)
            .frame(width: dp(58), alignment: .leading)
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(card.title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .multilineTextAlignment(.leading)
                if !card.summary.isEmpty {
                    Text(card.summary)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .multilineTextAlignment(.leading)
                        .lineLimit(open ? nil : 2)
                }
            }
            .padding(.leading, dp(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: dp(2), style: .continuous)
                    .fill(tone == .neutral ? Color.hqLabel3 : tone.color)
                    .frame(width: dp(3))
            }
            VStack(alignment: .trailing, spacing: dp(4)) {
                if !card.category.isEmpty { OCChip(card.category.capitalized, tone: tone) }
                if let app = card.appPrimary {
                    Text(app).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                }
                if let start = card.startMs, let end = card.endMs, end > start {
                    Text(LogbookText.minutes(end - start))
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                }
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var detail: some View {
        HStack(alignment: .top, spacing: dp(10)) {
            if let frameId = card.keyframeId, frameId > 0, model.canWrite {
                Button {
                    Task { await model.loadKeyframe(frameId, title: card.title) }
                } label: {
                    Image(systemName: "photo")
                        .font(Font.hq(.title3))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(width: dp(92), height: dp(60))
                        .ocCardBack(.control, fill: OCColor.inset)
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .accessibilityLabel("View screen snapshot")
            }
            VStack(alignment: .leading, spacing: dp(6)) {
                if !card.detail.isEmpty {
                    Text(card.detail)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !card.distractions.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                        OCLabel("Distractions")
                        Text(card.distractions.joined(separator: " · "))
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if card.detail.isEmpty && card.distractions.isEmpty {
                    OCHint("No more detail for this stretch.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, dp(68))
    }
}

private struct LogbookBar: View {
    var fraction: Double
    var color: Color

    var body: some View {
        Capsule()
            .fill(OCColor.inset)
            .frame(height: dp(6))
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    Capsule().fill(color).frame(width: box.size.width * CGFloat(min(1, max(0, fraction))))
                }
            }
            .accessibilityHidden(true)
    }
}

private struct LogbookGlanceCard: View {
    var model: OpenClawMeetingsLogbookModel
    /// A bar per category (the side column); one line of them on a phone.
    var bars: Bool

    var body: some View {
        if let stats = model.logbookStats, stats.trackedMs > 0 {
            let focus = max(0, stats.trackedMs - stats.distractionMs) / stats.trackedMs
            OCCard {
                Text("Day at a glance")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                LogbookBar(fraction: focus, color: Color.hqGreen)
                HStack {
                    Text("\(Int((focus * 100).rounded()))% focus")
                    Spacer(minLength: dp(8))
                    Text("\(LogbookText.minutes(stats.trackedMs)) tracked")
                }
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                if stats.distractionMs > 0 {
                    OCHint("Distractions \(LogbookText.minutes(stats.distractionMs))")
                }
                categories(stats)
                if !stats.apps.isEmpty {
                    OCChipFlow {
                        ForEach(stats.apps.prefix(6), id: \.domain) { app in
                            OCChip(app.domain)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func categories(_ stats: OpenClawMeetingsLogbookModel.LogbookStats) -> some View {
        let top = Array(stats.categories.prefix(5))
        if bars {
            let most = max(1, top.map(\.ms).max() ?? 1)
            ForEach(top, id: \.category) { item in
                let tone = LogbookText.tone(item.category)
                HStack(spacing: dp(8)) {
                    Text(item.category.capitalized)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                        .frame(width: dp(78), alignment: .leading)
                    LogbookBar(fraction: item.ms / most, color: tone == .neutral ? Color.hqLabel3 : tone.color)
                    Text(LogbookText.minutes(item.ms))
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(width: dp(58), alignment: .trailing)
                }
            }
        } else if !top.isEmpty {
            Text(top.map { "\($0.category.capitalized) \(LogbookText.minutes($0.ms))" }.joined(separator: " · "))
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LogbookStandupCard: View {
    var model: OpenClawMeetingsLogbookModel

    var body: some View {
        OCCard {
            HStack(alignment: .center, spacing: dp(8)) {
                Text("Daily standup")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                Spacer(minLength: 0)
                if model.canWrite {
                    Button(model.generatingStandup ? "Generating…" : (model.standupText.isEmpty ? "Generate" : "Regenerate")) {
                        Task { await model.regenerateStandup() }
                    }
                    .ocButton()
                    .disabled(model.busy || model.timelineLoading)
                    .accessibilityIdentifier("openclaw.logbook.standup")
                }
            }
            if model.standupText.isEmpty {
                OCHint("Summarize this day’s timeline for a standup update.")
            } else {
                Text(LocalizedStringKey(model.standupText))
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct LogbookAskCard: View {
    @Bindable var model: OpenClawMeetingsLogbookModel

    private var canAsk: Bool {
        !model.busy && model.canWrite && !model.askDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        OCCard {
            Text("Ask your day")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            HStack(spacing: dp(8)) {
                TextField("When did I review the gateway PR?", text: $model.askDraft)
                    .ocField()
                    .submitLabel(.send)
                    .onSubmit { if canAsk { Task { await model.askLogbook() } } }
                    .accessibilityIdentifier("openclaw.logbook.ask")
                Button("Ask") { Task { await model.askLogbook() } }
                    .ocButton()
                    .disabled(!canAsk)
            }
            if !model.askAnswer.isEmpty {
                Text(model.askAnswer)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct LogbookKeyframeSheet: View {
    var model: OpenClawMeetingsLogbookModel

    var body: some View {
        NavigationStack {
            Group {
                if let image = model.previewKeyframeImage {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(dp(12))
                            .accessibilityLabel("Screen snapshot from this activity")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OCColor.page.ignoresSafeArea())
            .navigationTitle(model.previewKeyframeTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.showKeyframeSheet = false }
                }
            }
        }
    }
}
