import SwiftUI
import UIKit

struct PhoneCallView: View {
    enum Page: Hashable {
        case call(String)
        case transcript(String)
        case again(String, leave: Bool)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var path: [Page] = []
    @Environment(\.dynamicTypeSize) private var typeSize
    let accountID: String
    let sessionID: String
    let profile: String?
    var proposal: PhoneProposal? = nil
    var callID: String? = nil
    var matchingSessions: Set<String> = []
    var botName: String? = nil
    var chatContext: String? = nil

    private var controller: PhoneCallController { .shared(for: accountID) }
    private var mine: [PhoneCallRecord] {
        controller.calls.filter { $0.belongs(to: profile) && ($0.sessionID == sessionID || matchingSessions.contains($0.sessionID)) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let id = callID {
                    screen(id)
                } else {
                    newCall(prefill: proposal, suggested: proposal != nil)
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .call(let id):
                    screen(id)
                case .transcript(let id):
                    if let call = controller.call(id) {
                        VStack(spacing: dp(8)) {
                            let who = [call.name, phoneShown(call.to)].compactMap { $0 }.joined(separator: " · ")
                            PhoneScreenHeader(title: "Transcript", subtitle: typeSize.isAccessibilitySize ? nil : who,
                                              back: { if !path.isEmpty { path.removeLast() } })
                            PhoneConversation(lines: call.shownLines, catchingUp: false, readOnly: true,
                                              transcriptHeading: typeSize.isAccessibilitySize ? who : nil,
                                              botName: call.botName, calleeName: call.name,
                                              callingOwner: call.callingOwner == true)
                        }
                        .phonePage()
                        .toolbar(.hidden, for: .navigationBar)
                    }
                case .again(let id, let leave):
                    if let call = controller.call(id) {
                        newCall(prefill: call.repeatProposal(leave: leave), suggested: false, session: call.sessionID,
                                profile: call.profile, botName: call.botName ?? botName, canGoBack: true,
                                sendResult: call.result != .off)
                    }
                }
            }
        }
    }

    private func screen(_ id: String) -> some View {
        PhoneCallScreen(controller: controller, id: id, close: { dismiss() }, open: { path.append($0) })
            .toolbar(.hidden, for: .navigationBar)
    }

    private func newCall(prefill: PhoneProposal?, suggested: Bool, session: String? = nil, profile: String? = nil,
                         botName: String? = nil, canGoBack: Bool = false, sendResult: Bool = true) -> some View {
        PhoneNewCallView(controller: controller, sessionID: session ?? sessionID, profile: profile ?? self.profile,
                         botName: botName ?? self.botName, chatContext: chatContext,
                         recent: mine.filter { !$0.active }.reversed(), prefill: prefill, suggested: suggested,
                         sendResult: sendResult, close: { dismiss() }, back: canGoBack ? { if !path.isEmpty { path.removeLast() } } : nil,
                         open: { path.append(.call($0)) })
            .toolbar(.hidden, for: .navigationBar)
    }
}

private struct PhoneNewCallView: View {
    let controller: PhoneCallController
    let sessionID: String
    let profile: String?
    let botName: String?
    let chatContext: String?
    let recent: [PhoneCallRecord]
    let suggested: Bool
    let close: () -> Void
    let back: (() -> Void)?
    let open: (String) -> Void
    @State private var to: String
    @State private var name: String
    @State private var goal: String
    @State private var voicemail: PhoneVoicemailChoice
    @State private var callingOwner: Bool
    @State private var userPickedCallingOwner = false
    @State private var includeChatContext = false
    @State private var sendResult: Bool
    @State private var settings: PhoneSettingsDraft?
    @State private var editingGreeting = false
    @State private var customGreeting: String
    @State private var error: String?
    @State private var reviewed: PhoneStartIntent?
    private var confirming: Bool { reviewed != nil }
    @State private var busy = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var editing: Field?
    private enum Field: Hashable { case number, name, goal, greeting }

    init(controller: PhoneCallController, sessionID: String, profile: String?, botName: String?, chatContext: String?,
         recent: [PhoneCallRecord], prefill: PhoneProposal?, suggested: Bool, sendResult: Bool, close: @escaping () -> Void,
         back: (() -> Void)?, open: @escaping (String) -> Void) {
        self.controller = controller; self.sessionID = sessionID; self.profile = profile
        self.botName = botName; self.chatContext = chatContext; self.recent = recent
        self.suggested = suggested; self.close = close; self.back = back; self.open = open
        // Keep non-secret display values for typing. Review and dial each recheck the current credential.
        let setup = controller.setup
        _settings = State(initialValue: setup?.ready == true ? PhoneSettingsDraft(setup) : nil)
        _sendResult = State(initialValue: sendResult)
        let initialTo = prefill?.to ?? ""
        let initialName = prefill?.name ?? ""
        let initialGoal = prefill?.goal ?? ""
        let initialSelf = prefill?.callingOwner == true
            || PhoneAskOwner.infersCallingOwner(ownerName: setup?.name ?? "", calleeName: initialName,
                                                purpose: initialGoal)
        _to = State(initialValue: initialTo)
        _name = State(initialValue: initialName)
        _goal = State(initialValue: initialGoal)
        _voicemail = State(initialValue: prefill?.voicemail ?? .hangUp)
        _callingOwner = State(initialValue: initialSelf)
        _editingGreeting = State(initialValue: prefill?.greeting != nil)
        _customGreeting = State(initialValue: prefill?.greeting ?? "")
    }

    private var destination: String { phoneDestination(to, from: settings?.number) }
    private var purpose: String { goal.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var activeChatContext: String? { includeChatContext ? chatContext : nil }
    private var callerBotName: String { PhoneAskOwner.normalizedBotName(botName) }
    private var fieldProblem: String? {
        if !to.isEmpty && !phoneIsE164(destination) {
            return "Enter the full phone number, including the country code for international calls."
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).count > PhoneProposal.maxName {
            return "Shorten the name to \(PhoneProposal.maxName) characters."
        }
        if purpose.count > PhoneProposal.maxGoal { return "Shorten the purpose to \(PhoneProposal.maxGoal) characters." }
        if customGreeting.trimmingCharacters(in: .whitespacesAndNewlines).count > PhoneProposal.maxGreeting {
            return "Shorten the opening line to \(PhoneProposal.maxGreeting) characters."
        }
        return nil
    }

    private func beginReview() {
        guard !busy, let setup = controller.setup else { return }
        editing = nil
        error = nil
        do {
            reviewed = try PhoneStartIntent.review(setup: setup, session: sessionID, profile: profile, to: to,
                                                    purpose: purpose, voicemail: voicemail, name: name, botName: botName,
                                                    callingOwner: callingOwner, greeting: customGreeting,
                                                    chatContext: activeChatContext, sendResult: sendResult && setup.sendsResults,
                                                    setupRevision: controller.setupRevision)
            HQAnnounce.say("Review Call")
        } catch { self.error = phoneMessage(error) }
    }

    private func edit() {
        guard !busy else { return }
        reviewed = nil
        error = nil
    }

    var body: some View {
        VStack(spacing: dp(10)) {
            // [phone-review] Owner 2026-11-22: "That little pop up to confirm is awful ux." Review is a step of this
            // screen: the call laid out as it will be placed, a green Place call, and Edit to go back.
            PhoneScreenHeader(title: confirming ? "Review Call" : "New Call",
                              back: confirming ? edit : back, close: confirming ? nil : close)
                .disabled(busy)
            ScrollView {
                VStack(alignment: .leading, spacing: dp(12)) {
                    if let reviewed {
                        review(reviewed)
                    } else if let settings, !controller.setupNeedsAttention {
                        fields
                        let contextCopy = activeChatContext != nil
                            ? "The next screen shows the excerpts samplehost will receive."
                            : "No recent chat excerpts will be shared."
                        Text("\(contextCopy) Calling from \(phoneShown(settings.number)). \(PhoneLimits.stayCopy) Calls are billed to your samplehost account.")
                            .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        if !callingOwner, settings.ownerName.isEmpty {
                            Text("Add your name in Phone Calls settings so \(callerBotName) can say who it's calling for.")
                                .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                        if let fieldProblem {
                            Text(fieldProblem)
                                .foregroundStyle(Color.hqRed).accessibilityIdentifier("phone.to.hint")
                        }
                        if let error { Text(error).foregroundStyle(Color.hqRed).accessibilityIdentifier("phone.error") }
                        if controller.hasActiveCall && !busy {
                            Text("A call is already going. Hang it up before placing another.")
                                .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                        Button("Review Call", action: beginReview)
                            .buttonStyle(HQButtonStyle(.primary, size: .large, fullWidth: true, ink: Color(uiColor: PhoneCardColors.onAccent)))
                            .disabled(!phoneIsE164(destination) || purpose.isEmpty || fieldProblem != nil || busy || controller.hasActiveCall || controller.changingSetup)
                    } else {
                        VStack(alignment: .leading, spacing: dp(8)) {
                            Text("Connect samplehost in Settings › Voice & Calls › Phone Calls (Beta) to place calls.")
                                .font(Font.hq(.headline))
                            Text("Connect your samplehost key, then choose a number, Voice API connection and assistant. You can create missing items during setup.")
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                        }
                        .padding(dp(14))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .phoneCard(radius: 18)
                    }
                    if !recent.isEmpty, !confirming {
                        Text("Recent").font(Font.hq(.headline)).padding(.top, dp(10)).accessibilityAddTraits(.isHeader)
                        ForEach(recent) { call in
                            Button { open(call.id) } label: {
                                PhoneRecentRow(call: call).padding(dp(12)).phoneCard(radius: 18)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("phone.recent.row")
                        }
                    }
                }
                .padding(.horizontal, dp(16))
                .padding(.bottom, dp(16))
            }
            .scrollDismissesKeyboard(.interactively)
            .id(confirming)
        }
        .phonePage()
        .interactiveDismissDisabled(busy)
        .onChange(of: controller.setupRevision) { _, _ in
            let setup = controller.setup
            settings = setup?.ready == true ? PhoneSettingsDraft(setup) : nil
            if reviewed != nil {
                reviewed = nil
                error = "Phone settings changed. Review the call again before dialing."
            }
        }
        .onChange(of: to) { _, _ in includeChatContext = false }
        .onChange(of: name) { _, _ in syncAutoCallingOwner() }
        .onChange(of: goal) { _, _ in syncAutoCallingOwner() }
    }

    private func syncAutoCallingOwner() {
        guard !userPickedCallingOwner else { return }
        let inferred = PhoneAskOwner.infersCallingOwner(ownerName: settings?.ownerName ?? "",
                                                        calleeName: name, purpose: goal)
        if inferred != callingOwner {
            callingOwner = inferred
        }
    }

    /// The review step: who, why, what the assistant will say on pickup, and the one button that dials.
    private func review(_ intent: PhoneStartIntent) -> some View {
        let who = intent.name ?? ""
        let destination = intent.destination
        return VStack(alignment: .leading, spacing: dp(12)) {
            VStack(spacing: dp(6)) {
                PhoneMarkView(mark: .proposal, size: dp(54))
                Text(who.isEmpty ? phoneShown(destination) : who).font(Font.hq(.title2, weight: .bold))
                    .multilineTextAlignment(.center)
                if !who.isEmpty { Text(phoneShown(destination)).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2) }
            }
            .frame(maxWidth: .infinity).padding(dp(20)).phoneCard(radius: 22)
            .accessibilityElement(children: .combine).accessibilityIdentifier("phone.review.who")
            VStack(alignment: .leading, spacing: dp(6)) {
                Text("GOAL").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqLabel2)
                Text(intent.goal).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(dp(14)).phoneCard(radius: 18)
            .accessibilityElement(children: .combine).accessibilityIdentifier("phone.review.goal")
            VStack(alignment: .leading, spacing: dp(6)) {
                Text("OPENING LINE").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqLabel2)
                Text("“\(intent.openingLine)”").fixedSize(horizontal: false, vertical: true)
                Text("Your assistant says this when someone answers.").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(dp(14)).phoneCard(radius: 18)
            .accessibilityElement(children: .combine).accessibilityIdentifier("phone.review.greeting")
            VStack(spacing: dp(8)) {
                reviewRow("Calling As", PhoneAskOwner.normalizedBotName(intent.botName))
                if intent.callingOwner {
                    reviewRow("Calling", "You Directly")
                } else if !intent.settings.ownerName.isEmpty {
                    reviewRow("Calling For", intent.settings.ownerName)
                }
                reviewRow("From", phoneShown(intent.settings.number))
                reviewRow("If Voicemail Answers", intent.voicemail.title)
                reviewRow("Recording", intent.settings.recordCalls ? "On" : "Off")
                reviewRow("Billed To", "Your samplehost account")
            }
            .padding(dp(14)).phoneCard(radius: 18)
            if let context = intent.chatContext {
                VStack(alignment: .leading, spacing: dp(6)) {
                    Label("Shared with samplehost", systemImage: "text.bubble").font(Font.hq(.headline))
                    Text(context).font(Font.hq(.subheadline)).fixedSize(horizontal: false, vertical: true)
                    Button("Remove Chat Context") {
                        includeChatContext = false
                        reviewed?.chatContext = nil
                    }
                    .frame(minHeight: dp(44))
                    .disabled(busy)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(dp(14)).phoneCard(radius: 18)
                .accessibilityIdentifier("phone.review.context")
            }
            VStack(alignment: .leading, spacing: dp(6)) {
                if intent.settings.sendResults {
                    Toggle("Send Results to This Chat", isOn: Binding(get: { intent.sendResult }, set: { sendResult = $0; reviewed?.sendResult = $0 }))
                        .disabled(busy)
                        .accessibilityIdentifier("phone.review.results")
                }
                Text(intent.sendResult
                     ? "Your bot will receive the outcome, answers and transcript."
                     : "HQ won’t send this call’s results to chat. You can find them in Call History.")
                    .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(dp(14)).phoneCard(radius: 18)
            Text("Only call people who expect an AI call. Calls end after 30 minutes.")
                .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            if let error { Text(error).foregroundStyle(Color.hqRed).accessibilityIdentifier("phone.error") }
            Button { start(intent) } label: {
                Label(busy ? "Placing Call…" : "Place Call", systemImage: "phone.fill")
            }
            .buttonStyle(HQButtonStyle(.primary, size: .large, fullWidth: true, fill: .hqGreen,
                                       ink: Color(uiColor: PhoneCardColors.ink(on: PhoneMark.phone.uiColor, minimum: 3))))
            .disabled(busy || controller.hasActiveCall || controller.changingSetup)
            .accessibilityIdentifier("phone.place")
            Button("Edit", action: edit)
                .buttonStyle(PhoneCallButtons.quiet)
                .disabled(busy)
                .accessibilityIdentifier("phone.review.edit")
        }
    }

    private func reviewRow(_ title: String, _ value: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(4)))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: dp(12)))
        return layout {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(value).foregroundStyle(Color.hqLabel2).multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var fields: some View {
        let whoBinding = Binding<Bool>(
            get: { callingOwner },
            set: { next in
                userPickedCallingOwner = true
                callingOwner = next
            }
        )
        return VStack(alignment: .leading, spacing: dp(8)) {
            if suggested {
                Label("Suggested by your agent", systemImage: "sparkles")
                    .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    .accessibilityIdentifier("phone.suggested")
            }
            HQSegmentedPicker(
                "Who Is Being Called",
                options: [("Someone Else", false), ("Myself", true)],
                selection: whoBinding
            )
            .accessibilityIdentifier("phone.calling-who")
            TextField("Phone number with country code", text: $to)
                .keyboardType(.phonePad).textContentType(.telephoneNumber).focused($editing, equals: .number)
                .accessibilityLabel("Phone number with country code")
                .accessibilityIdentifier("phone.to")
                .padding(.horizontal, dp(12)).frame(minHeight: dp(44)).background(Color.hqGroupedPage, in: .rect(cornerRadius: dp(12)))
            TextField("Who is this? (optional)", text: $name)
                .focused($editing, equals: .name).accessibilityIdentifier("phone.name")
                .padding(.horizontal, dp(12)).frame(minHeight: dp(44)).background(Color.hqGroupedPage, in: .rect(cornerRadius: dp(12)))
            TextField("Purpose, context, and what to say or ask", text: $goal, axis: .vertical)
                .focused($editing, equals: .goal).accessibilityIdentifier("phone.purpose")
                .padding(dp(12)).frame(minHeight: dp(48)).background(Color.hqGroupedPage, in: .rect(cornerRadius: dp(12)))
            if editingGreeting {
                TextField("Opening line (optional)", text: $customGreeting, axis: .vertical)
                    .focused($editing, equals: .greeting)
                    .accessibilityIdentifier("phone.greeting")
                    .padding(dp(12)).frame(minHeight: dp(48)).background(Color.hqGroupedPage, in: .rect(cornerRadius: dp(12)))
                Button("Use Automatic Opening Line") { customGreeting = ""; editingGreeting = false }
                    .font(Font.hq(.subheadline)).frame(minHeight: dp(44))
            } else {
                Button("Customize Opening Line", systemImage: "pencil") {
                    editingGreeting = true
                    editing = .greeting
                }
                .font(Font.hq(.subheadline)).frame(minHeight: dp(44))
                .accessibilityIdentifier("phone.greeting.edit")
            }
            if chatContext != nil {
                Toggle("Share Recent Chat Context", isOn: $includeChatContext)
                    .font(Font.hq(.subheadline))
                    .padding(.horizontal, dp(12)).frame(minHeight: dp(44))
                    .accessibilityIdentifier("phone.include-context")
                if includeChatContext {
                    Text("You’ll see the exact excerpts on the review screen.")
                        .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                }
            }
            let voicemailLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: dp(8)))
            voicemailLayout {
                Text("If Voicemail Answers").foregroundStyle(Color.hqLabel2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
                Picker("If Voicemail Answers", selection: $voicemail) {
                    ForEach(PhoneVoicemailChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(minHeight: dp(44))
                .accessibilityIdentifier("phone.voicemail")
            }
            .padding(.leading, dp(12))
        }
        .padding(dp(14))
        .phoneCard(radius: 18)
    }

    private func start(_ intent: PhoneStartIntent) {
        guard !busy, reviewed == intent else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { open(try await controller.place(intent, suggested: suggested)) }
            catch {
                self.error = phoneMessage(error)
                HQAnnounce.say(phoneMessage(error))
            }
        }
    }
}

struct PhoneRecentRow: View {
    let call: PhoneCallRecord
    var body: some View {
        HStack(spacing: dp(12)) {
            PhoneMarkView(mark: call.active ? .phone : .outcome(call.outcome), size: dp(36))
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(call.name ?? phoneShown(call.to)).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                let details = [call.name.map { _ in phoneShown(call.to) }, call.statusText,
                               call.placedAt.formatted(date: .abbreviated, time: .shortened)]
                Text(details.compactMap { $0 }.joined(separator: " · "))
                    .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
        }
        .frame(minHeight: dp(44))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct PhoneScreenHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var back: (() -> Void)? = nil
    var close: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: dp(10)) {
            leading
            identity
            trailing().frame(minWidth: dp(44), minHeight: dp(44))
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(4))
    }

    private var identity: some View {
        VStack(spacing: dp(4)) {
            Text(title).font(Font.hq(.headline)).accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var leading: some View {
        if let back {
            SheetCloseDiscView(glyph: .back, action: back).frame(width: dp(44), height: dp(44))
        } else if let close {
            #if targetEnvironment(macCatalyst)
            Button("Close", action: close)
                .font(Font(MacCloseItem.font(semibold: false))).buttonStyle(.plain)
                .frame(minWidth: dp(44), minHeight: dp(44)).accessibilityIdentifier("phone.close")
            #else
            SheetCloseDiscView(identifier: "phone.close", action: close).frame(width: dp(44), height: dp(44))
            #endif
        } else {
            Color.clear.frame(width: dp(44), height: dp(44)).accessibilityHidden(true)
        }
    }
}

extension PhoneScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, back: (() -> Void)? = nil, close: (() -> Void)? = nil) {
        self.init(title: title, subtitle: subtitle, back: back, close: close) { EmptyView() }
    }
}

struct PhoneMarkView: View {
    let mark: PhoneMark
    let size: CGFloat

    var body: some View {
        Image(systemName: mark.symbol)
            .font(.system(size: size * 0.43, weight: .semibold))   // a11y-font-ok: symbol sized to its circle badge
            .foregroundStyle(Color(uiColor: PhoneCardColors.ink(on: mark.uiColor, minimum: 3)))
            .frame(width: size, height: size)
            .background(mark.color, in: .circle)
            .accessibilityHidden(true)
    }
}

extension PhoneMark {
    var color: Color {
        switch self {
        case .phone, .success: .hqGreen
        case .warning, .voicemail, .missed: Color(uiColor: PhoneCardColors.attention)
        case .failed: .hqRed
        case .proposal: .hqTint
        case .ended: .hqLabel2
        }
    }
}

/// A call page's actions are the button family's large ones, across the page (`HQButtonStyle`).
enum PhoneCallButtons {
    /// The quiet one (Edit, Share, Call Back): the call card's own fill with the tint's words.
    @MainActor static var quiet: HQButtonStyle { HQButtonStyle(.secondary, size: .large, fullWidth: true, fill: .phoneCardFill) }
}

extension View {
    func phonePage() -> some View {
        font(Font.hq(.body)).foregroundStyle(Color.hqLabel).tint(Color.hqTintText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.hqGroupedPage.ignoresSafeArea())
    }

    func phoneCard(radius: CGFloat) -> some View {
        background(Color.phoneCardFill, in: .rect(cornerRadius: HQShape.radius(radius, .card)))
    }
}

struct PhoneStoredResultView: View {
    let result: PhoneResultCard
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let who = [result.name, phoneShown(result.number)].compactMap { $0 }.joined(separator: " · ")
        VStack(spacing: dp(10)) {
            PhoneScreenHeader(title: typeSize.isAccessibilitySize ? "Summary" : "Call Summary", close: { dismiss() })
            ScrollView {
                VStack(spacing: dp(10)) {
                    VStack(spacing: dp(8)) {
                        PhoneMarkView(mark: result.mark, size: dp(54))
                        Text(result.outcomeTitle).font(Font.hq(.title2, weight: .bold))   // [phone-card] who is just below
                        Text(who).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(dp(20)).frame(maxWidth: .infinity)
                    .phoneCard(radius: 22)

                    if !result.goal.isEmpty {
                        sectionCard("GOAL") {
                            Text(result.goal).textSelection(.enabled)
                        }
                    }
                    if let summary = result.summary, !summary.isEmpty {
                        sectionCard("WHAT HAPPENED") {
                            Text(summary).textSelection(.enabled)
                        }
                    }
                    if !result.questions.isEmpty {
                        sectionCard("YOU WERE ASKED") {
                            VStack(alignment: .leading, spacing: dp(6)) {
                                ForEach(Array(result.questions.enumerated()), id: \.offset) { _, line in
                                    Text(line).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    sectionCard("TRANSCRIPT") {
                        if result.transcriptLines.isEmpty {
                            Text("Nothing was said.").foregroundStyle(Color.hqLabel2)
                        } else {
                            VStack(alignment: .leading, spacing: dp(8)) {
                                ForEach(Array(result.transcriptLines.enumerated()), id: \.offset) { _, line in
                                    Text(line).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, dp(16))
                .padding(.top, dp(4))
                .padding(.bottom, dp(16))
            }
        }
        .phonePage()
    }

    private func sectionCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Text(title).font(Font.hq(.caption, weight: .bold)).foregroundStyle(Color.hqLabel2)
                .accessibilityAddTraits(.isHeader)
            content().font(Font.hq(.subheadline)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(dp(14)).frame(maxWidth: .infinity, alignment: .leading).phoneCard(radius: 18)
    }
}


extension Color {
    static var phoneCardFill: Color { Color(uiColor: HQPalette.solidSheetCard) }
}
