// [proactivity-beta] Settings › Proactivity (Beta): install, switch on (off by default), and open the full
// Proactivity page for any bot profile.
// [proactivity-settings] The front door: one header that says what state it is in, the switch and the way into the
// Proactivity page right under it, the everyday check-in settings (each saves as you change it), what is waiting right
// now with Check In Now, and feedback said under the section it belongs to rather than as rows that push the page down.
// Words come from `ProactivityBeta` (HermesKit/Plugins/ProactivityBeta.swift) so the tests hold them.

import Observation
import SwiftUI
import UIKit

@MainActor
enum ProactivityBetaPage {
    static let title = ProactivityBeta.pageLabel

    static func make(router: SettingsRouter, profile: String? = nil) -> UIViewController {
        let model = ProactivityBetaModel(services: router.services, initialProfile: profile)
        let page = SettingsPageController(title: title, ProactivityBetaView(model: model, router: router))
        page.view.accessibilityIdentifier = "settings.proactivity-beta-page"
        page.view.backgroundColor = HQPalette.page
        return page
    }
}

@MainActor @Observable
final class ProactivityBetaModel {
    enum Phase: Equatable {
        case loading
        case notInstalled
        case needsRestart
        case ready(ProactivityBeta.Status)
        case failed(String)
    }

    /// The section a piece of feedback is said under.
    enum Place: Equatable { case setup, main, checkins, rightNow }

    struct Feedback: Equatable {
        var words: String
        var isError: Bool
        var place: Place
    }

    var profile: String
    var phase: Phase = .loading
    /// Ref-counted in-flight keys ("enabled", "checkin_time", "checkin", "install", "restart") so overlapping requests
    /// on the same key never clear its busy state early.
    var pendingCounts: [String: Int] = [:]
    var feedback: Feedback?

    @ObservationIgnored let services: any AppServices
    @ObservationIgnored var dashboardPage: PluginDashboardPage?
    @ObservationIgnored var needsReturnRefresh = false
    @ObservationIgnored private var confirmedStatus: ProactivityBeta.Status?
    @ObservationIgnored private var inFlightEdits: [(id: Int, key: String, apply: (inout ProactivityBeta.Status) -> Void)] = []
    @ObservationIgnored private var debouncedTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var saveChain: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var feedbackSerial = 0
    @ObservationIgnored private var editSerial = 0

    init(services: any AppServices, initialProfile: String? = nil) {
        self.services = services
        let bots = services.bots.filter { !$0.hidden }
        if let initialProfile, !initialProfile.isEmpty, bots.contains(where: { $0.id == initialProfile }) {
            self.profile = initialProfile
        } else {
            self.profile = bots.first(where: { $0.id == "default" })?.id ?? bots.first?.id ?? "default"
        }
    }

    var botChoices: [(id: String, name: String)] {
        let visible = services.bots.filter { !$0.hidden }.map { ($0.id, $0.name) }
        return visible.isEmpty ? [("default", "Hermes")] : visible
    }

    var botName: String {
        botChoices.first { $0.id == profile }?.name ?? DisplayName.title(profile)
    }

    var status: ProactivityBeta.Status? {
        if case .ready(let status) = phase { return status }
        return nil
    }

    private var capabilities: CapabilitiesStore? {
        (services as? SettingsServices)?.capabilities as? CapabilitiesStore
    }

    var client: (any GatewayClient)? {
        capabilities?.client ?? (services as? AppModel)?.client
    }

    var canAskRestart: Bool {
        guard let app = services as? AppModel else { return false }
        return !CloudGatewayFlow.isCloud(app.account?.baseURL) && (try? MainBotRequest.mainBot(app.bots)) != nil
    }

    var mainBotName: String {
        guard let app = services as? AppModel, let bot = try? MainBotRequest.mainBot(app.bots) else { return "Your Main Bot" }
        return bot.name
    }

    func isPending(_ key: String) -> Bool { (pendingCounts[key] ?? 0) > 0 }

    private func bumpPending(_ key: String, by delta: Int) {
        let next = max(0, (pendingCounts[key] ?? 0) + delta)
        if next == 0 { pendingCounts.removeValue(forKey: key) } else { pendingCounts[key] = next }
    }

    private func recomputePhase() {
        guard var base = confirmedStatus else { return }
        for edit in inFlightEdits { edit.apply(&base) }
        phase = .ready(base)
        syncCheckinPoll(base)
    }

    private func syncCheckinPoll(_ status: ProactivityBeta.Status?) {
        guard let status, status.checkingInNow else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }
        let asked = profile
        pollTask = Task { [weak self] in
            defer { self?.pollTask = nil }
            for _ in 0..<36 {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.profile == asked, let client = self.client else { return }
                guard let fresh = try? await ProactivityBetaAPI.status(client, profile: asked),
                      !Task.isCancelled, self.profile == asked else { continue }
                self.confirmedStatus = fresh
                self.recomputePhase()
                if !fresh.checkingInNow { return }
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    // MARK: Feedback

    /// Says `words` under `place`. A notice clears itself after 4 seconds; an error stays until the next action.
    func say(_ words: String, at place: Place, error: Bool = false) {
        feedbackSerial += 1
        let serial = feedbackSerial
        feedback = Feedback(words: words, isError: error, place: place)
        guard !error else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.feedbackSerial == serial else { return }
            self.feedback = nil
        }
    }

    func clearFeedback() {
        feedbackSerial += 1
        feedback = nil
    }

    // MARK: Loading

    func selectProfile(_ next: String) {
        guard next != profile else { return }
        profile = next
        dashboardPage = nil
        pendingCounts = [:]
        confirmedStatus = nil
        inFlightEdits = []
        debouncedTasks.values.forEach { $0.cancel() }
        debouncedTasks = [:]
        stopPolling()
        clearFeedback()
        phase = .loading
        Task { await refresh() }
    }

    /// Reads the status again. The page only blanks to loading the first time (or for another bot): a pull to refresh
    /// keeps what is shown until the answer comes.
    func refresh() async {
        guard let client else {
            phase = .failed("Sign in to a gateway to set up Proactivity.")
            return
        }
        let asked = profile
        if case .ready = phase { } else if case .loading = phase { } else { phase = .loading }

        do {
            let status = try await ProactivityBetaAPI.status(client, profile: asked)
            guard asked == profile else { return }
            confirmedStatus = status
            recomputePhase()
            let pages = try? await DashboardPagesAPI.list(client, profile: asked)
            guard asked == profile else { return }
            dashboardPage = pages?.first { $0.name == ProactivityBeta.pluginName }
            if let pages { PluginPagesMore.note(pages, profile: asked) }
            return
        } catch {
            guard asked == profile else { return }
            if !ProactivityBetaAPI.isRouteMissing(error) {
                if case .ready = phase {
                    say(ProactivityBetaAPI.errorWords(error), at: .main, error: true)
                } else {
                    phase = .failed(ProactivityBetaAPI.errorWords(error))
                }
                return
            }
        }

        // Route returned 404 Not Found: check whether the plugin is already installed (needs restart) or absent.
        if let capabilities {
            let installed = (try? await capabilities.plugins(asked)) ?? []
            guard asked == profile else { return }
            if let found = installed.first(where: { $0.name == ProactivityBeta.pluginName || $0.catalogName == ProactivityBeta.pluginName }) {
                if !found.enabled {
                    _ = try? await capabilities.plugin(.toggle(key: found.key ?? found.name, enable: true), profile: asked)
                }
                phase = .needsRestart
                return
            }
        }
        phase = .notInstalled
    }

    // MARK: Actions

    func install() async {
        guard !isPending("install") else { return }
        guard let capabilities else {
            say("This gateway can’t install add-ons from the app.", at: .setup, error: true)
            return
        }
        bumpPending("install", by: 1)
        clearFeedback()
        defer { bumpPending("install", by: -1) }
        do {
            let result = try await capabilities.plugin(
                .install(identifier: ProactivityBeta.pluginSource, force: false, enable: true, ref: nil),
                profile: profile
            )
            if result.consentRequired {
                say("Hermes asks to confirm this one in its terminal: hermes plugins install \(ProactivityBeta.pluginSource) --enable",
                    at: .setup, error: true)
                return
            }
            if !result.ok && result.name == nil {
                say(result.warnings.first ?? "Couldn’t install Proactivity.", at: .setup, error: true)
                return
            }
            if let client {
                await DashboardPagesAPI.rescan(client, profile: profile)
            }
            await refresh()
            say("Installed for \(botName). It starts off, so turn it on when you’re ready.", at: phase == .needsRestart ? .setup : .main)
        } catch {
            say(ProactivityBetaAPI.errorWords(error, fallback: "Couldn’t install Proactivity."), at: .setup, error: true)
        }
    }

    /// Saves one setting through a single serial queue so concurrent taps never reorder on the gateway or roll back
    /// to an unsaved optimistic state.
    func set(_ key: String, _ value: JSONValue, at place: Place, note: String? = nil,
             debounceMs: UInt64 = 0, apply: @escaping (inout ProactivityBeta.Status) -> Void) {
        guard confirmedStatus != nil, let client else { return }
        if feedback?.isError == true { clearFeedback() }
        editSerial += 1
        let editID = editSerial
        // Replace any previous un-dispatched debounced edit for the same key.
        debouncedTasks[key]?.cancel()
        if debounceMs > 0 {
            inFlightEdits.removeAll { $0.key == key && debouncedTasks[key] != nil }
        }
        inFlightEdits.append((id: editID, key: key, apply: apply))
        recomputePhase()
        let asked = profile

        let enqueue: () -> Void = { [weak self] in
            guard let self, self.profile == asked else { return }
            self.bumpPending(key, by: 1)
            let previous = self.saveChain
            self.saveChain = Task { @MainActor [weak self] in
                await previous?.value
                guard let self, self.profile == asked else { return }
                defer { self.bumpPending(key, by: -1) }
                do {
                    let updated = try await ProactivityBetaAPI.patchSettings(client, profile: asked, fields: [key: value])
                    guard asked == self.profile else { return }
                    self.confirmedStatus = updated
                    self.inFlightEdits.removeAll { $0.id == editID }
                    self.recomputePhase()
                    if let note { self.say(note, at: place) }
                } catch {
                    guard asked == self.profile else { return }
                    self.inFlightEdits.removeAll { $0.id == editID }
                    self.recomputePhase()
                    self.say(ProactivityBetaAPI.errorWords(error, fallback: "Couldn’t save that change."), at: place, error: true)
                }
            }
        }

        if debounceMs > 0 {
            debouncedTasks[key] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(debounceMs))
                guard !Task.isCancelled, let self else { return }
                self.debouncedTasks.removeValue(forKey: key)
                enqueue()
            }
        } else {
            enqueue()
        }
    }

    func checkIn() async {
        guard !isPending("checkin"), let client else { return }
        bumpPending("checkin", by: 1)
        if feedback?.isError == true { clearFeedback() }
        defer { bumpPending("checkin", by: -1) }
        let asked = profile
        do {
            _ = try await ProactivityBetaAPI.checkIn(client, profile: asked)
            guard asked == profile else { return }
            say("Check-in started. Look in \(botName)’s chat.", at: .rightNow)
            if let fresh = try? await ProactivityBetaAPI.status(client, profile: asked), asked == profile {
                confirmedStatus = fresh
                recomputePhase()
            }
        } catch {
            guard asked == profile else { return }
            say(ProactivityBetaAPI.errorWords(error, fallback: "Couldn’t start a check-in."), at: .rightNow, error: true)
        }
    }

    func askToRestart() async {
        guard !isPending("restart"), let app = services as? AppModel else { return }
        do {
            try app.canAskMainBot()
        } catch {
            say((error as? LocalizedError)?.errorDescription ?? MainBotRequest.couldNotSend, at: .setup, error: true)
            return
        }
        bumpPending("restart", by: 1)
        clearFeedback()
        defer { bumpPending("restart", by: -1) }
        let prompt = PluginPageRestart.prompt(label: ProactivityBeta.pageLabel, plugin: ProactivityBeta.pluginName, bot: botName)
        do {
            try await MainBotRequest.queue(
                text: prompt,
                title: PluginPageRestart.title(page: ProactivityBeta.pageLabel),
                linkReady: { [weak app] in app?.connection == .ready }
            )
            say("Asked \(mainBotName) to restart Hermes. \(DeviceWord.Tap) Check Again once it’s back.", at: .setup)
        } catch {
            say((error as? LocalizedError)?.errorDescription ?? MainBotRequest.couldNotSend, at: .setup, error: true)
        }
    }

    func makeWebPageController() -> UIViewController? {
        guard let client else { return nil }
        needsReturnRefresh = true
        let page = dashboardPage ?? ProactivityBeta.fallbackPage
        let controller = PluginWebPageController(
            page: page,
            profile: profile,
            botName: botName,
            client: client,
            services: services as? AppModel
        )
        controller.navigationItem.largeTitleDisplayMode = .never
        return controller
    }
}

struct ProactivityBetaView: View {
    @Bindable var model: ProactivityBetaModel
    let router: SettingsRouter

    var body: some View {
        List { Group {
            ProactivityHeader(model: model)

            switch model.phase {
            case .loading:
                loadingSection
            case .notInstalled:
                notInstalledSections
            case .needsRestart:
                restartSection
            case .failed(let message):
                failedSection(message)
            case .ready(let status):
                readySections(status)
            }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.feedback)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.status?.enabled)
        .accessibilityIdentifier("settings.proactivity-beta-list")
        .task { await model.refresh() }
        .onAppear {
            if model.needsReturnRefresh {
                model.needsReturnRefresh = false
                Task { await model.refresh() }
            }
        }
        .onDisappear { model.stopPolling() }
        .refreshable { await model.refresh() }
    }

    // MARK: Footers

    /// Keeps the section's standing footer steady and adds any inline notice or error directly beneath it.
    @ViewBuilder
    private func footer(_ place: ProactivityBetaModel.Place, @ViewBuilder standing: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            standing()
            if let feedback = model.feedback, feedback.place == place {
                HQSectionFooter {
                    Label {
                        Text(feedback.words)
                    } icon: {
                        Image(systemName: feedback.isError ? "exclamationmark.circle" : "checkmark.circle")
                    }
                    .foregroundStyle(feedback.isError ? Color.hqRed : Color.hqLabel2)
                    .accessibilityIdentifier(feedback.isError ? "proactivity.error" : "proactivity.notice")
                }
                .transition(.opacity)
            }
        }
    }

    // MARK: Phases

    private var loadingSection: some View {
        Section {
            ForEach(0..<3, id: \.self) { _ in
                SettingsRowLabel(title: "Proactivity setting", systemImage: "circle")
                    .redacted(reason: .placeholder)
            }
        }
        .accessibilityLabel("Checking Proactivity")
        .accessibilityIdentifier("proactivity.loading")
    }

    @ViewBuilder
    private var notInstalledSections: some View {
        Section {
            ProactivityPitchRow(symbol: "list.bullet.clipboard", tint: .hqTint, title: "Keeps track",
                                detail: "Notices what’s left open in your chats, like a reply you promised or a date to keep.")
            ProactivityPitchRow(symbol: "sun.horizon", tint: .hqOrange, title: "Morning check-ins",
                                detail: "One calm message in \(model.botName)’s chat each morning with what needs you.")
            ProactivityPitchRow(symbol: "checkmark.shield", tint: .hqGreen, title: "Read-only, always",
                                detail: "It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you.")
        }

        Section {
            let installing = model.isPending("install")
            Button {
                Haptics.play(.light)
                Task { await model.install() }
            } label: {
                HStack(spacing: 8) {
                    if installing { ProgressView() }
                    Text(installing ? "Installing…" : "Install for \(model.botName)").font(Font.hq(.body).weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .hqProminentButtonStyle()
            .buttonBorderShape(.capsule)
            .disabled(installing)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .hqDesktopBareRow()
            .accessibilityIdentifier("proactivity.install")
        } footer: {
            footer(.setup) {
                HQSectionFooter { Text("Starts off by default. You choose when to turn it on.") }
            }
        }
    }

    private var restartSection: some View {
        Section {
            Text("Hermes needs a restart to finish installing.")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)

            if model.canAskRestart {
                Button {
                    Haptics.play(.light)
                    Task { await model.askToRestart() }
                } label: {
                    HStack {
                        Text("Ask \(model.mainBotName) to Restart Hermes")
                        Spacer()
                        if model.isPending("restart") { ProgressView().controlSize(.small) }
                    }
                    .contentShape(Rectangle())
                }
                .disabled(model.isPending("restart"))
                .accessibilityIdentifier("proactivity.ask-restart")
            }

            Button("Check Again") {
                Haptics.play(.selection)
                Task { await model.refresh() }
            }
            .accessibilityIdentifier("proactivity.check-again")
        } footer: {
            footer(.setup) { EmptyView() }
        }
    }

    private func failedSection(_ message: String) -> some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark").font(Font.hq(.title2)).foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
                Text(message).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") {
                    Haptics.play(.selection)
                    Task { await model.refresh() }
                }
                .hqBorderedButtonStyle()
                .accessibilityIdentifier("proactivity.retry")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    // MARK: Ready

    @ViewBuilder
    private func readySections(_ status: ProactivityBeta.Status) -> some View {
        updateSection
        mainSection(status, showVersion: !status.enabled)
        if status.enabled {
            if status.hasScheduleSettings {
                checkinsSection(status)
            }
            rightNowSection(status)
        }
    }

    @ViewBuilder
    private var updateSection: some View {
        if let app = model.services as? AppModel,
           PluginUpdateReminder.shared.saved.items[model.profile]?.contains(where: { $0.name == ProactivityBeta.pluginName }) == true {
            let updating = AddOnUpdate.shared.busy && AddOnUpdate.shared.pluginRun
            Section {
                Button {
                    PluginUpdateFlow.shared.run(model: app, only: .init(profile: model.profile, name: ProactivityBeta.pluginName), preferCached: true, from: router.presenter)
                } label: {
                    HStack(spacing: 12) {
                        SettingsRowLabel(title: updating ? "Updating Proactivity…" : "Update Available", systemImage: "arrow.down.circle")
                        Spacer(minLength: 16)
                        if updating { ProgressView().controlSize(.small) } else { CountBadgeView(count: 1) }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("proactivity.update")
            } footer: {
                HQSectionFooter {
                    Text("A newer Proactivity is ready for \(model.botName). \(DeviceWord.Tap) to see what’s changing before you update.")
                }
            }
        }
    }

    private func mainSection(_ status: ProactivityBeta.Status, showVersion: Bool) -> some View {
        Section {
            Toggle(isOn: Binding(
                get: { status.enabled },
                set: { next in
                    Haptics.play(.selection)
                    model.set("enabled", .bool(next), at: .main,
                              note: next ? "On for \(model.botName)." : "Off for \(model.botName).") { $0.enabled = next }
                }
            )) {
                SettingsRowLabel(title: "On for \(model.botName)", systemImage: ProactivityBeta.symbol,
                                 subtitle: "Keeps track and checks in. Read-only.")
            }
            .accessibilityIdentifier("proactivity.enable-toggle")

            Button {
                if let controller = model.makeWebPageController() {
                    Haptics.play(.light)
                    router.push(controller)
                }
            } label: {
                HStack(spacing: 12) {
                    SettingsRowLabel(title: "Open Proactivity", systemImage: "rectangle.stack",
                                     subtitle: ProactivityBeta.bridgeSummary(status))
                    Spacer(minLength: 8)
                    SettingsChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("proactivity.open-page")
        } footer: {
            footer(.main) {
                VStack(alignment: .leading, spacing: 6) {
                    if status.enabled && ProactivityBeta.scheduleTrouble(status) {
                        HQSectionFooter {
                            Label {
                                Text("Hermes couldn’t set its timer for the morning check-in. Check In Now still works.")
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                            .foregroundStyle(Color.hqOrange)
                        }
                    }
                    HQSectionFooter {
                        Label {
                            Text("It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you.")
                        } icon: {
                            Image(systemName: "checkmark.shield").foregroundStyle(Color.hqGreen)
                        }
                    }
                    if showVersion {
                        HQSectionFooter { Text("\(ProactivityBeta.pageLabel) \(status.version) · for \(model.botName)") }
                            .accessibilityIdentifier("proactivity.version")
                    }
                }
            }
        }
    }

    private func checkinsSection(_ status: ProactivityBeta.Status) -> some View {
        let observeOnly = status.isObserveOnly
        return Section {
            Toggle(isOn: Binding(
                get: { status.morningCheckin },
                set: { next in
                    Haptics.play(.selection)
                    model.set("morning_checkin", .bool(next), at: .checkins) { $0.morningCheckin = next }
                }
            )) {
                SettingsRowLabel(title: "Morning Check-In", systemImage: ProactivityBeta.symbol)
            }
            .disabled(observeOnly)
            .accessibilityIdentifier("proactivity.morning-checkin")

            if status.morningCheckin && !observeOnly {
                choiceRow("Time", symbol: "clock", id: "proactivity.checkin-time",
                          selection: status.checkinTime, options: ProactivityBeta.halfHours(including: status.checkinTime),
                          title: { ProactivityBeta.clockWords($0) }) { next in
                    model.set("checkin_time", .string(next), at: .checkins) { $0.checkinTime = next }
                }
                choiceRow("Days", symbol: "calendar", id: "proactivity.checkin-days",
                          selection: status.checkinDays, options: ProactivityBeta.dayChoices.map(\.value),
                          title: { ProactivityBeta.daysWords($0) }) { next in
                    model.set("checkin_days", .string(next), at: .checkins) { $0.checkinDays = next }
                }
            }

            if !status.scoutToolsEnabled {
                HStack(spacing: 12) {
                    SettingsRowLabel(title: "Daytime Looks", systemImage: "eye", subtitle: "Needs Connected apps")
                    Spacer(minLength: 12)
                    Text("Off").foregroundStyle(Color.hqLabel2)
                }
                .opacity(0.6)
                .accessibilityIdentifier("proactivity.daytime-looks")
            } else {
                choiceRow("Daytime Looks", symbol: "eye", id: "proactivity.daytime-looks",
                          selection: status.liveRadarHours, options: ProactivityBeta.lookChoices.map(\.value),
                          title: { ProactivityBeta.looksWords($0) }) { next in
                    model.set("live_radar_hours", .number(Double(next)), at: .checkins) { $0.liveRadarHours = next }
                }
                .disabled(observeOnly)
            }

            choiceRow("Quiet From", symbol: "moon", id: "proactivity.quiet-start",
                      selection: status.quietStart, options: ProactivityBeta.halfHours(including: status.quietStart),
                      title: { ProactivityBeta.clockWords($0) }) { next in
                model.set("quiet_start", .string(next), at: .checkins) { $0.quietStart = next }
            }
            choiceRow("Quiet Until", symbol: "sunrise", id: "proactivity.quiet-end",
                      selection: status.quietEnd, options: ProactivityBeta.halfHours(including: status.quietEnd),
                      title: { ProactivityBeta.clockWords($0) }) { next in
                model.set("quiet_end", .string(next), at: .checkins) { $0.quietEnd = next }
            }

            Stepper(value: Binding(
                get: { status.messagesLimit24h },
                set: { next in
                    Haptics.play(.selection)
                    model.set("daily_message_budget", .number(Double(next)), at: .checkins, debounceMs: 400) { $0.messagesLimit24h = next }
                }
            ), in: 0...10) {
                HStack(spacing: 12) {
                    SettingsRowLabel(title: "Messages a Day", systemImage: "message")
                    Spacer(minLength: 12)
                    Text(ProactivityBeta.messagesADayWords(status.messagesLimit24h))
                        .foregroundStyle(Color.hqLabel2).monospacedDigit()
                        .accessibilityIdentifier("proactivity.messages-a-day.value")
                }
            }
            .hqRowPadding(4)
            .accessibilityIdentifier("proactivity.messages-a-day")
        } header: { HQSectionLabel { Text("Check-ins") } } footer: {
            footer(.checkins) {
                HQSectionFooter {
                    Text(observeOnly
                         ? "Set to keep track only. Change it on the Proactivity page."
                         : "Nothing arrives in quiet hours. Daytime looks check for anything new between check-ins.")
                }
            }
        }
    }

    private func rightNowSection(_ status: ProactivityBeta.Status) -> some View {
        let checking = model.isPending("checkin") || status.checkingInNow
        return Section {
            infoRow("Waiting on You", value: status.waiting == 0 ? "None" : "\(status.waiting)", id: "proactivity.waiting")
            infoRow("Open Items", value: ProactivityBeta.openItemsWords(status), id: "proactivity.open-items")
            infoRow(ProactivityBeta.usageTodayLabel(status), value: ProactivityBeta.messagesTodayWords(status), id: "proactivity.messages-today")
            infoRow("Last Looked", value: ProactivityBeta.lastLookedWords(status.lastCheckAt), id: "proactivity.last-looked")

            Button {
                Haptics.play(.light)
                Task { await model.checkIn() }
            } label: {
                HStack {
                    Text(checking ? "Checking In…" : "Check In Now")
                    Spacer()
                    if checking { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
            }
            .disabled(checking)
            .accessibilityIdentifier("proactivity.checkin-now")
        } header: { HQSectionLabel { Text("Right Now") } } footer: {
            footer(.rightNow) {
                VStack(alignment: .leading, spacing: 6) {
                    HQSectionFooter {
                        Text("Posts a check-in in \(model.botName)’s chat right away. More settings live on the Proactivity page.")
                    }
                    HQSectionFooter { Text("\(ProactivityBeta.pageLabel) \(status.version) · for \(model.botName)") }
                        .accessibilityIdentifier("proactivity.version")
                }
            }
        }
    }

    // MARK: Rows

    private func infoRow(_ label: String, value: String, id: String) -> some View {
        LabeledContent {
            Text(value).foregroundStyle(Color.hqLabel2).monospacedDigit()
        } label: {
            Text(label).foregroundStyle(Color.hqLabel)
        }
        .accessibilityIdentifier(id)
    }

    /// A row that picks one of `options`: a pop-up button on the Mac, a menu on the iPhone and iPad, as Settings ›
    /// Chat draws its choices.
    @ViewBuilder
    private func choiceRow<Value: Hashable>(_ label: String, symbol: String, id: String, selection: Value, options: [Value],
                                            title: @escaping (Value) -> String, set: @escaping (Value) -> Void) -> some View {
        let binding = Binding(get: { selection }, set: { (next: Value) in
            guard next != selection else { return }
            Haptics.play(.selection)
            set(next)
        })
        if DeviceWord.isMac {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SettingsRowLabel(title: label, systemImage: symbol)
                Spacer(minLength: 16)
                MacPopUp(label: label, selection: binding, options: options, title: title)
                    .accessibilityIdentifier(id)
                    .hqMacSettingsControl()
            }
        } else {
            SettingsMenuRowFace(label: SettingsRowLabel(title: label, systemImage: symbol), value: title(selection))
                .overlay {
                    Menu {
                        Picker(label, selection: binding) {
                            ForEach(options, id: \.self) { Text(title($0)).tag($0) }
                        }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .accessibilityLabel(label)
                    .accessibilityValue(title(selection))
                    .accessibilityIdentifier(id)
                }
        }
    }
}

/// The top of the page: the sunrise tile, the name with its Beta mark, the state in plain words, and which bot.
private struct ProactivityHeader: View {
    @Bindable var model: ProactivityBetaModel
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Look {
        var glyph: String
        var ink: Color
        var words: String
        var tone: ConnectorTone
    }

    private var look: Look {
        switch model.phase {
        case .loading:
            return Look(glyph: "sun.horizon", ink: .hqLabel3, words: "Checking…", tone: .busy)
        case .notInstalled:
            return Look(glyph: "sun.horizon.fill", ink: .hqOrange, words: "Not installed", tone: .quiet)
        case .needsRestart:
            return Look(glyph: "sun.horizon.fill", ink: .hqOrange, words: "Almost ready", tone: .warn)
        case .failed:
            return Look(glyph: "sun.horizon", ink: .hqLabel3, words: "Can’t check right now", tone: .bad)
        case .ready(let status):
            let headline = ProactivityBeta.headline(status)
            switch headline.tone {
            case .off: return Look(glyph: "sun.horizon", ink: .hqLabel3, words: headline.words, tone: .quiet)
            case .warn: return Look(glyph: "exclamationmark.triangle.fill", ink: .hqOrange, words: headline.words, tone: .warn)
            case .quiet: return Look(glyph: "moon.fill", ink: .hqTint, words: headline.words, tone: .quiet)
            case .busy: return Look(glyph: "sun.horizon.fill", ink: .hqOrange, words: headline.words, tone: .busy)
            case .on: return Look(glyph: "sun.horizon.fill", ink: .hqOrange, words: headline.words, tone: .good)
            }
        }
    }

    var body: some View {
        let look = look
        let forceStack = typeSize.isAccessibilitySize
        Section {
            HStack(alignment: .center, spacing: 14) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(look.ink.opacity(0.15))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: look.glyph).font(Font.hqSystem(size: 21, weight: .semibold)).foregroundStyle(look.ink)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    if forceStack {
                        VStack(alignment: .leading, spacing: 4) {
                            titleRow
                            botMenu
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 8) {
                                titleRow
                                Spacer(minLength: 8)
                                botMenu
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                titleRow
                                botMenu
                            }
                        }
                    }
                    ConnectorStatusLine(words: look.words, tone: look.tone)
                        .accessibilityIdentifier("proactivity.status")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
            .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: look.words)
        }
    }

    private var titleRow: some View {
        HStack(spacing: 6) {
            Text("Proactivity").font(Font.hq(.title3).weight(.hqBold)).foregroundStyle(Color.hqLabel)
                .lineLimit(1)
            ConnectorStateBadge(words: "Beta", tone: .quiet)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var botMenu: some View {
        if model.botChoices.count > 1 {
            let selection = Binding(get: { model.profile }, set: { next in
                Haptics.play(.selection)
                model.selectProfile(next)
            })
            if DeviceWord.isMac {
                MacPopUp(label: "Bot", selection: selection, options: model.botChoices.map(\.id)) { id in
                    model.botChoices.first { $0.id == id }?.name ?? DisplayName.title(id)
                }
                .accessibilityIdentifier("proactivity.bot-picker")
            } else {
                Menu {
                    Picker("Bot", selection: selection) {
                        ForEach(model.botChoices, id: \.id) { bot in Text(bot.name).tag(bot.id) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 4) {
                        Text(model.botName).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down").font(Font.hq(.caption2).weight(.semibold))
                    }
                    .font(Font.hq(.subheadline).weight(.medium))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: 160, minHeight: 32)
                    .padding(.horizontal, 10)
                    .background(Color.hqLabel.opacity(0.08), in: Capsule())
                    .contentShape(Rectangle())
                    .frame(minHeight: 44)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Bot")
                .accessibilityValue(model.botName)
                .accessibilityIdentifier("proactivity.bot-picker")
            }
        }
    }
}

/// One line of what Proactivity does, for the page before it is installed.
private struct ProactivityPitchRow: View {
    var symbol: String
    var tint: Color
    var title: String
    var detail: String
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 28

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).font(Font.hq(.body).weight(.medium)).foregroundStyle(tint)
                .frame(width: column)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Font.hq(.body).weight(.semibold)).foregroundStyle(Color.hqLabel)
                Text(detail).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
