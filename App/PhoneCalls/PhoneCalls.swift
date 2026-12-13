// Phone Calls (Beta) screens. App-only: requests go straight to samplehost (samplehostClient.swift) with the owner's key from
// this device's Keychain. Nothing here talks to the gateway. Each HQ account has its own key and its own calls
// (PhoneCallController.shared(for:), PhoneCallController.swift), so switching accounts never shows another account's
// key or calls. The controller watches every call; these screens only show it.

import SwiftUI

// MARK: - Settings › Phone Calls (Beta)

struct PhoneSettingsView: View {
    @State private var model: PhoneSettingsModel
    @State private var key = ""
    @State private var replacingKey = false
    @State private var confirmation: Confirmation?
    @FocusState private var typingKey: Bool

    init(accountID: String) {
        _model = State(initialValue: PhoneSettingsModel(controller: .shared(for: accountID)))
    }

    private enum Confirmation: String, Identifiable {
        case disconnect = "Disconnect samplehost?"
        case clear = "Clear Call History?"
        case link = "Change Number Routing?"
        case create = "Create and Link Voice Connection?"
        case repair = "Repair Voice Connection?"
        case optimize = "Optimize This Assistant?"
        var id: String { rawValue }
    }

    private var controller: PhoneCallController { model.controller }
    private var enteringKey: Bool { model.saved == nil || replacingKey }
    private var canConnect: Bool { PhoneSettingsModel.cleanedKey(key) != nil && model.canChange }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                connectionStatus.id("phone-top")
                if controller.historySaveFailed { PhoneHistoryWarning(controller: controller) }
                if model.keyUnavailable {
                    Button("Try Again") { Task { await model.load(force: true) } }
                        .accessibilityIdentifier("phone.settings.retry-keychain")
                    if model.damagedSetup {
                        Button("Disconnect", role: .destructive) { confirmation = .disconnect }
                            .disabled(model.busy || controller.hasActiveCall)
                    }
                } else if enteringKey {
                    credential
                } else {
                    if let resources = model.resources {
                        choices(resources)
                    }
                    preferences
                    tools
                    accountActions
                }
            }
            .hqGroupedPage()
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.error) { _, value in
                if let value {
                    proxy.scrollTo("phone-top", anchor: .top)
                    HQAnnounce.say(value)
                }
            }
            .onChange(of: model.notice) { _, value in
                if let value {
                    proxy.scrollTo("phone-top", anchor: .top)
                    HQAnnounce.say(value)
                }
            }
            .onChange(of: replacingKey) { _, value in
                proxy.scrollTo("phone-top", anchor: .top)
                typingKey = value
            }
        }
        .task { await model.load() }
        .onDisappear { key = "" }
        .alert(item: $confirmation) { choice in confirmationAlert(choice) }
    }

    private var connectionStatus: some View {
        Section {
            HStack(spacing: dp(12)) {
                Image(systemName: model.ready ? "checkmark.circle.fill" : model.saved == nil ? "key.fill" : "phone.fill")
                    .foregroundStyle(model.ready ? Color.hqGreen : Color.hqTintText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text(model.status)
                        .font(Font.hq(.headline))
                        .accessibilityIdentifier("phone.settings.status")
                    if let words = model.guidance, !replacingKey {
                        Text(words).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else if model.saved == nil && !model.keyUnavailable {
                        Text("Let an AI assistant place calls for you from chat. You review each call before it dials.")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                }
            }
            .padding(.vertical, dp(4))
            if let activity = model.activity {
                HStack { ProgressView(); Text(activity).font(Font.hq(.subheadline)) }
                    .accessibilityElement(children: .combine)
            }
            if let error = model.error {
                Text(error).foregroundStyle(Color.hqRed).accessibilityIdentifier("phone.settings.error")
            } else if let notice = model.notice, !replacingKey {
                Text(notice).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    .accessibilityIdentifier("phone.settings.notice")
            }
            if model.saved != nil && !model.keyUnavailable && !replacingKey {
                if controller.hasActiveCall {
                    Text("Finish the current call before changing setup or disconnecting.")
                        .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                }
                if model.saved?.ready == true {
                    NavigationLink {
                        PhoneSetupCheckView(accountID: controller.accountID) { Task { await model.load(force: true) } }
                            .navigationTitle("Check My Setup")
                    } label: { Label("Check My Setup", systemImage: "checklist") }
                    .accessibilityIdentifier("phone.settings.check")
                    .disabled(model.busy || model.changed && !controller.setupNeedsAttention)
                }
                if model.saved?.ready == true || !controller.calls.isEmpty {
                    NavigationLink {
                        PhoneHistoryView(accountID: controller.accountID).navigationTitle("Call History")
                    } label: { Label("Call History", systemImage: "clock") }
                    .accessibilityIdentifier("phone.settings.history")
                }
                Button { Task { await model.load(force: true) } } label: {
                    Label("Refresh from samplehost", systemImage: "arrow.clockwise")
                }
                .disabled(model.busy)
                .accessibilityIdentifier("phone.settings.refresh")
            }
        } header: { Text("samplehost") }
    }

    private var credential: some View {
        Group {
            Section {
                SecureField("samplehost API key", text: $key)
                    .textContentType(.password).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($typingKey).submitLabel(.go).onSubmit(connect)
                    .disabled(model.busy)
                if !key.isEmpty && PhoneSettingsModel.cleanedKey(key) == nil {
                    Text("Paste just the key, without spaces or the word Bearer.")
                        .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                }
                Button(replacingKey ? "Verify and Replace Key" : "Connect", action: connect)
                    .disabled(!canConnect)
                if replacingKey {
                    Button("Cancel", role: .cancel) { key = ""; replacingKey = false; model.clearFeedback() }
                        .disabled(model.busy)
                }
            } header: {
                Text(replacingKey ? "Replace API Key" : "Connect Your Account")
            } footer: {
                Text(replacingKey
                     ? "HQ checks the new key before replacing the old one. Local history stays here. If the account is different, review the number and assistant again."
                     : "HQ stores the key in this device’s Keychain for this account and sends it only to samplehost. Connecting checks your setup without making changes. samplehost bills your calls.")
            }
            Section {
                Text("You’ll need credit and an active voice number. In the samplehost portal, go to Keys & Credentials › API Keys.")
                    .font(Font.hq(.subheadline))
                portal
                guide
            } header: { Text("Getting Started") }
        }
    }

    private var portal: some View {
        Link(destination: URL(string: "https://portal.samplehost.invalid/")!) {
            Label("Open samplehost Portal", systemImage: "arrow.up.right.square")
        }
        .accessibilityIdentifier("phone.settings.portal")
    }

    private var guide: some View {
        NavigationLink { PhoneGuideView().navigationTitle("Setup & how to use") } label: {
            Label("Setup & how to use guide", systemImage: "book")
        }
        .accessibilityIdentifier("phone.settings.guide")
    }

    @ViewBuilder private func choices(_ resources: PhoneResources) -> some View {
        @Bindable var model = model
        Section {
            if resources.numbers.isEmpty { portal }
            else {
                Picker("From Number", selection: Binding(get: { model.draft.number }, set: model.chooseNumber)) {
                    Text("Select").tag("")
                    ForEach(resources.numbers) { Text($0.phone_number).tag($0.phone_number) }
                }
                .accessibilityIdentifier("phone.settings.from")
                if !resources.apps.isEmpty {
                    Picker("Voice Connection", selection: $model.draft.connection) {
                        Text("Select").tag("")
                        ForEach(PhoneConnectionResolver.options(apps: resources.apps)) {
                            Text($0.name).tag($0.id)
                        }
                    }
                    .accessibilityIdentifier("phone.settings.connection")
                }
                if let warning = PhoneConnectionResolver.nonCallControlWarning(selectedNumber: model.number,
                                                                               connectionID: model.draft.connection,
                                                                               apps: resources.apps) {
                    Text(warning).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                        .accessibilityIdentifier("phone.settings.texml-warning")
                }
                if resources.apps.isEmpty || model.needsFix {
                    connectionTools(create: resources.apps.isEmpty)
                }
                if model.needsLink && !model.needsFix {
                    Text("Linking \(phoneShown(model.draft.number)) changes how samplehost routes incoming calls to this number.")
                        .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                }
            }
        } header: { Text("Caller ID") }
        .disabled(!model.canChange)

        if !resources.numbers.isEmpty {
            Section {
                if !resources.assistants.isEmpty {
                    Picker("AI Assistant", selection: $model.draft.assistant) {
                        Text("Select").tag("")
                        ForEach(resources.assistants) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("phone.settings.assistant")
                }
                if !resources.assistants.contains(where: { $0.name == PhoneAskOwner.assistantName }) {
                    Button(resources.assistants.isEmpty ? "Create Assistant" : "Create Dedicated Assistant") {
                        Task { await model.createAssistant() }
                    }
                    .accessibilityIdentifier("phone.settings.create-assistant")
                }
                TextField("Your name (optional)", text: $model.draft.ownerName)
                    .textContentType(.name).autocorrectionDisabled()
                    .accessibilityIdentifier("phone.settings.name")
            } header: { Text("Who Speaks") } footer: {
                Text("The assistant can say who it’s calling for. A dedicated assistant keeps these settings separate from your other samplehost assistants.")
            }
            .disabled(!model.canChange)
        }
    }

    @ViewBuilder private func connectionTools(create: Bool) -> some View {
        @Bindable var model = model
        Text(create
             ? "HQ can create a Voice API connection and outbound profile, then link your number."
             : "HQ can repair the webhook and outbound profile on this samplehost connection.")
            .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
        if model.needsWebhook {
            TextField("Webhook URL (https://…)", text: $model.webhook)
                .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityIdentifier("phone.settings.webhook-url")
            Text("Use an HTTPS address you control. samplehost sends call events, including phone numbers, to this address.")
                .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
        }
        Button(create ? "Create Voice Connection" : "Fix Voice Connection") {
            if create, (model.number?.connection_id ?? "").isEmpty {
                Task { await model.configureConnection(repair: false) }
            } else {
                confirmation = create ? .create : .repair
            }
        }
        .disabled(model.number == nil || model.needsWebhook && !samplehostHasValidWebhookURL(model.webhook))
        .accessibilityIdentifier(create ? "phone.settings.create-connection" : "phone.settings.fix-connection")
    }

    @ViewBuilder private var preferences: some View {
        @Bindable var model = model
        if model.resources != nil {
            Section {
                Toggle("Record Calls", isOn: $model.draft.recordCalls).accessibilityIdentifier("phone.settings.record")
            } header: { Text("Privacy") } footer: {
                Text("Saving and placing calls syncs recording on the selected samplehost assistant wherever it’s used. Recordings stay in samplehost. When recording is on, the opening line says so.")
            }
            .disabled(!model.canChange)
            Section {
                Button(model.needsLink ? "Save and Link Number" : "Save") {
                    if model.needsLink { confirmation = .link }
                    else { Task { await model.save() } }
                }
                .disabled(!model.canSave)
                .accessibilityIdentifier("phone.settings.save")
            }
        }
        Section {
            Toggle("Send Call Results to the Chat", isOn: Binding(get: { model.draft.sendResults }, set: model.setSharing))
                .accessibilityIdentifier("phone.settings.results")
        } header: { Text("Chat Results") } footer: {
            Text("The original chat receives the outcome, answers and transcript. Turning this off takes effect immediately and cancels unsent results. You can also opt out when reviewing a call.")
        }
        .disabled(model.busy)
    }

    private var tools: some View {
        Section {
            guide
            if model.saved?.ready == true && !model.changed {
                Button("Optimize Assistant for Calls") { confirmation = .optimize }
                    .disabled(!model.canChange)
                    .accessibilityIdentifier("phone.settings.optimize")
            }
        } header: { Text("Help & Tools") } footer: {
            Text(PhoneLimits.stayCopy + " Calls are billed to your samplehost account.")
        }
    }

    private var accountActions: some View {
        Section {
            Button("Replace API Key") { key = ""; model.clearFeedback(); replacingKey = true }
                .disabled(!model.canChange)
                .accessibilityIdentifier("phone.settings.replace")
            if controller.calls.contains(where: { !$0.active }) {
                Button("Clear Call History", role: .destructive) { confirmation = .clear }
                    .disabled(model.busy).accessibilityIdentifier("phone.settings.clear-history")
            }
            Button("Disconnect", role: .destructive) { confirmation = .disconnect }
                .disabled(!model.canChange)
                .accessibilityIdentifier("phone.settings.disconnect")
        } header: { Text("This Device") }
    }

    private func connect() {
        guard canConnect else { return }
        typingKey = false
        let submitted = key
        Task {
            await model.connect(submitted)
            if model.error == nil { key = ""; replacingKey = false }
        }
    }

    private func confirmationAlert(_ action: Confirmation) -> Alert {
        let message: String
        let button: Alert.Button
        let routing = "This changes where samplehost routes incoming calls to \(phoneShown(model.draft.number))."
        switch action {
        case .disconnect:
            message = "Remove this account’s key, settings, call history and unsent results from this device. Calls already in chats and data in samplehost stay there."
            button = .destructive(Text("Disconnect")) { model.disconnect() }
        case .clear:
            message = "Ended calls, transcripts and unsent results leave this device. Nothing changes in samplehost or your chats."
            button = .destructive(Text("Clear Call History")) { controller.clearHistory() }
        case .create:
            message = "HQ will create a Voice API connection and link your number. " + routing
            button = .default(Text("Create and Link")) { Task { await model.configureConnection(repair: false) } }
        case .repair:
            message = "This updates the selected samplehost application and its outbound profile." + (model.needsLink ? " " + routing : "")
            button = .default(Text("Repair")) { Task { await model.configureConnection(repair: true) } }
        case .link:
            message = "Link the number to \(model.app?.application_name ?? "this connection")? " + routing
            button = .default(Text("Save and Link")) { Task { await model.save() } }
        case .optimize:
            message = PhoneSetupCheck.optimizationNotice
            button = .default(Text("Optimize")) { Task { await model.optimize() } }
        }
        return Alert(title: Text(action.rawValue), message: Text(message), primaryButton: button, secondaryButton: .cancel())
    }
}

// MARK: - Settings › Phone Calls › Call history

struct PhoneHistoryWarning: View {
    let controller: PhoneCallController

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Label("Call history couldn’t be saved", systemImage: "exclamationmark.triangle")
                .font(Font.hq(.headline))
            Text("Recent changes, including deletions, may be lost when you close HQ. Check available storage and try again.")
                .font(Font.hq(.footnote))
            Button("Retry Save") { controller.retryHistorySave() }
                .frame(minHeight: dp(44)).accessibilityIdentifier("phone.history.retry")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PhoneHistoryView: View {
    let accountID: String
    @State private var selected: PhoneCallRecord?
    @State private var query = ""
    private var controller: PhoneCallController { .shared(for: accountID) }

    var body: some View {
        let calls = controller.calls.filter { $0.matchesHistory(query) }.sorted { $0.placedAt > $1.placedAt }
        Form {
            if controller.historySaveFailed { PhoneHistoryWarning(controller: controller) }
            if controller.calls.isEmpty {
                Section { Text("No calls yet.").foregroundStyle(Color.hqLabel2) }
            } else if calls.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                Section {
                    ForEach(calls) { call in
                        Button { selected = call } label: { PhoneRecentRow(call: call) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("phone.history.row")
                    }
                } footer: {
                    Text("The newest \(PhoneHistoryStore.maxCalls) calls for this account are kept on this device.")
                }
            }
        }
        .hqGroupedPage()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Name, number, purpose, or outcome")
        .sheet(item: $selected) { call in
            PhoneCallView(accountID: accountID, sessionID: call.sessionID, profile: call.profile, callID: call.id)
        }
    }
}
