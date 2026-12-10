// [proactivity-beta] Settings › Proactivity (Beta): install, switch on (off by default), and manage Proactivity
// for any bot profile.
// [proactivity-settings] Organized around the four questions a person asks, one section each:
//   1. Is it on? The status card: bot picker, live headline, and the master switch.
//   2. Today: live numbers (Waiting, Open Items, Today, Last Looked), Check In Now, Open Dashboard.
//   3. When It Checks In: Pace, Morning, Midday, Daytime Looks, and Quiet Hours (so clashes sit together).
//   4. How It Reaches You: How It Speaks Up, Where It Tells You, Extra Messages.
//   5. What It Watches: What It May Read, Watch For & Leave Alone (+ the read-only promise).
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
        #if targetEnvironment(macCatalyst)
        page.view.backgroundColor = HQPalette.paneGroupedPage
        #else
        page.view.backgroundColor = HQPalette.page
        #endif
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

    /// The section (or subpage) a piece of feedback belongs to.
    enum Place: Equatable {
        case setup, main, rightNow, schedule, limits, sources, delivery, guidance, behavior
    }

    struct Feedback: Equatable {
        var words: String
        var isError: Bool
        var place: Place
    }

    private struct InFlightEdit {
        var id: Int
        var key: String
        var dispatched: Bool
        var apply: (inout ProactivityBeta.Status) -> Void
    }

    private struct PendingDebounce {
        var task: Task<Void, Never>
        var flush: () -> Void
    }

    var profile: String
    var phase: Phase = .loading
    /// Ref-counted in-flight keys ("enabled", "checkin_time", "checkin", "install", "restart", …) so overlapping
    /// requests on the same key never clear its busy state early.
    var pendingCounts: [String: Int] = [:]
    var feedback: Feedback?

    @ObservationIgnored let services: any AppServices
    @ObservationIgnored var dashboardPage: PluginDashboardPage?
    @ObservationIgnored var needsReturnRefresh = false
    @ObservationIgnored private var confirmedStatus: ProactivityBeta.Status?
    @ObservationIgnored private var inFlightEdits: [InFlightEdit] = []
    @ObservationIgnored private var debouncedEdits: [String: PendingDebounce] = [:]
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

    var isMainBot: Bool {
        profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "default"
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
        debouncedEdits.values.forEach { $0.task.cancel() }
        debouncedEdits = [:]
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
        setMany([key: value], pendingKey: key, at: place, note: note, debounceMs: debounceMs, apply: apply)
    }

    /// Saves a batch of fields atomically in one PATCH request through the same serial queue.
    func setMany(_ fields: [String: JSONValue], pendingKey: String, at place: Place, note: String? = nil,
                 debounceMs: UInt64 = 0, apply: @escaping (inout ProactivityBeta.Status) -> Void) {
        guard confirmedStatus != nil, let client else { return }
        if feedback?.isError == true { clearFeedback() }
        editSerial += 1
        let editID = editSerial
        if let pending = debouncedEdits.removeValue(forKey: pendingKey) {
            pending.task.cancel()
            inFlightEdits.removeAll { $0.key == pendingKey && !$0.dispatched }
        }
        inFlightEdits.append(InFlightEdit(id: editID, key: pendingKey, dispatched: debounceMs == 0, apply: apply))
        recomputePhase()
        let asked = profile

        let enqueue: () -> Void = { [weak self] in
            guard let self, self.profile == asked else { return }
            if let idx = self.inFlightEdits.firstIndex(where: { $0.id == editID }) {
                self.inFlightEdits[idx].dispatched = true
            }
            self.bumpPending(pendingKey, by: 1)
            let previous = self.saveChain
            self.saveChain = Task { @MainActor [weak self] in
                await previous?.value
                guard let self, self.profile == asked else { return }
                defer { self.bumpPending(pendingKey, by: -1) }
                do {
                    let updated = try await ProactivityBetaAPI.patchSettings(client, profile: asked, fields: fields)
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
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(debounceMs))
                guard !Task.isCancelled, let self else { return }
                self.debouncedEdits.removeValue(forKey: pendingKey)
                enqueue()
            }
            debouncedEdits[pendingKey] = PendingDebounce(task: task, flush: enqueue)
        } else {
            enqueue()
        }
    }

    /// Immediately dispatches any debounced edit waiting under `key` (for example when leaving a text subpage).
    func flushPending(_ key: String) {
        guard let pending = debouncedEdits.removeValue(forKey: key) else { return }
        pending.task.cancel()
        pending.flush()
    }

    func applyPace(_ pace: ProactivityBeta.Pace) {
        guard let fields = pace.fields else { return }
        setMany(fields, pendingKey: "pace", at: .schedule, note: "Pace set to \(pace.title).") { status in
            pace.apply(to: &status)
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
            topCardSection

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

    // MARK: Top Card (Identity + Master Switch)

    private var topCardSection: some View {
        Section {
            ProactivityHeaderRow(model: model)

            if case .ready(let status) = model.phase {
                Toggle(isOn: Binding(
                    get: { status.enabled },
                    set: { next in
                        Haptics.play(.selection)
                        model.set("enabled", .bool(next), at: .main,
                                  note: next ? "On for \(model.botName)." : "Off for \(model.botName).") { $0.enabled = next }
                    }
                )) {
                    SettingsRowLabel(
                        title: "On for \(model.botName)",
                        systemImage: ProactivityBeta.symbol,
                        subtitle: status.enabled ? nil : "Turn on to track open items and check in."
                    )
                }
                .accessibilityIdentifier("proactivity.enable-toggle")
            }
        } footer: {
            if case .ready(let status) = model.phase {
                ProactivitySectionFooter(model: model, place: .main) {
                    VStack(alignment: .leading, spacing: dp(6)) {
                        if status.enabled && ProactivityBeta.scheduleTrouble(status) {
                            HQSectionFooter {
                                Label {
                                    Text("Hermes couldn’t set its timer for a scheduled check-in. Check In Now still works.")
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle")
                                }
                                .foregroundStyle(Color.hqOrange)
                            }
                        }
                        if !status.enabled {
                            HQSectionFooter {
                                Label {
                                    Text("It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you.")
                                } icon: {
                                    Image(systemName: "checkmark.shield").foregroundStyle(Color.hqGreen)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Non-Ready Phases

    private var loadingSection: some View {
        Section {
            ForEach(0..<3, id: \.self) { _ in
                SettingsRowLabel(title: "Proactivity Setting", systemImage: "circle")
                    .redacted(reason: .placeholder)
            }
        }
        .accessibilityLabel("Checking Proactivity")
        .accessibilityIdentifier("proactivity.loading")
    }

    @ViewBuilder
    private var notInstalledSections: some View {
        pitchSection(header: "What It Does")

        Section {
            let installing = model.isPending("install")
            Button {
                Haptics.play(.light)
                Task { await model.install() }
            } label: {
                HStack(spacing: dp(8)) {
                    if installing { ProgressView() }
                    Text(installing ? "Installing…" : "Install for \(model.botName)").font(Font.hq(.body, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, dp(4))
            }
            .hqProminentButtonStyle()
            .buttonBorderShape(.capsule)
            .disabled(installing)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: dp(4), leading: 0, bottom: dp(4), trailing: 0))
            .hqDesktopBareRow()
            .accessibilityIdentifier("proactivity.install")
        } footer: {
            ProactivitySectionFooter(model: model, place: .setup) {
                HQSectionFooter { Text("Starts off by default. You choose when to turn it on.") }
            }
        }
    }

    private func pitchSection(header: String? = nil) -> some View {
        Section {
            ProactivityPitchRow(symbol: "list.bullet.clipboard", tint: .hqTint, title: "Keeps Track",
                                detail: "Notices what’s left open in your chats, like a reply you promised or a date to keep.")
            ProactivityPitchRow(symbol: "sun.horizon", tint: .hqOrange, title: "Morning Check-Ins",
                                detail: "One calm message in \(model.botName)’s chat each morning with what needs you.")
            ProactivityPitchRow(symbol: "checkmark.shield", tint: .hqGreen, title: "Read-Only, Always",
                                detail: "It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you.")
        } header: {
            if let header { HQSectionLabel { Text(header) } }
        }
    }

    private var restartSection: some View {
        Section {
            Text("Hermes needs a restart to finish installing.")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, dp(4))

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
            ProactivitySectionFooter(model: model, place: .setup) { EmptyView() }
        }
    }

    private func failedSection(_ message: String) -> some View {
        Section {
            VStack(spacing: dp(12)) {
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
            .padding(.vertical, dp(12))
        }
    }

    // MARK: Ready Sections

    @ViewBuilder
    private func readySections(_ status: ProactivityBeta.Status) -> some View {
        updateSection
        if status.enabled {
            let watches = status.hasSourcesSettings || status.hasGuidanceNotes
            todaySection(status)
            whenSection(status)
            reachSection(status, showsVersion: !watches)
            if watches {
                watchSection(status)
            }
        } else {
            offOverviewSections(status)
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
                    HStack(spacing: dp(12)) {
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

    @ViewBuilder
    private func offOverviewSections(_ status: ProactivityBeta.Status) -> some View {
        pitchSection(header: "What It Does")

        Section {
            ProactivityNavRow(
                title: "Open Proactivity Dashboard",
                systemImage: "rectangle.stack",
                subtitle: "View past items and check-in history"
            ) {
                openDashboard()
            }
            .accessibilityIdentifier("proactivity.open-page")
        } footer: {
            HQSectionFooter { Text("\(ProactivityBeta.pageLabel) \(status.version) · for \(model.botName)") }
                .accessibilityIdentifier("proactivity.version")
        }
    }

    // MARK: 1. Today

    private func todaySection(_ status: ProactivityBeta.Status) -> some View {
        let checking = model.isPending("checkin") || status.checkingInNow

        return Section {
            ProactivityMetricsStrip(status: status)

            Button {
                Haptics.play(.light)
                Task { await model.checkIn() }
            } label: {
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(
                        title: checking ? "Checking In…" : "Check In Now",
                        systemImage: "bolt",
                        subtitle: "Post a check-in in \(model.botName)’s chat right away"
                    )
                    Spacer(minLength: 12)
                    if checking { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hqMacFormRowHeight()
            .hqMacRowHover()
            .disabled(checking)
            .accessibilityIdentifier("proactivity.checkin-now")

            ProactivityNavRow(
                title: "Open Proactivity Dashboard",
                systemImage: "rectangle.stack",
                subtitle: "Open items, cards & history"
            ) {
                openDashboard()
            }
            .accessibilityIdentifier("proactivity.open-page")
        } header: {
            HQSectionLabel { Text(ProactivityBeta.SectionTitle.today) }
        } footer: {
            ProactivitySectionFooter(model: model, place: .rightNow) { EmptyView() }
        }
    }

    // MARK: 2. When It Checks In (times + quiet hours, so a clash shows next to both)

    private func whenSection(_ status: ProactivityBeta.Status) -> some View {
        let observeOnly = status.isObserveOnly
        let morningOverlap = status.morningCheckin && ProactivityBeta.isInQuietHours(status.checkinTime, quietStart: status.quietStart, quietEnd: status.quietEnd)
        let middayOverlap = status.middayCheckin && ProactivityBeta.isInQuietHours(status.middayTime, quietStart: status.quietStart, quietEnd: status.quietEnd)

        return Section {
            if status.hasScheduleSettings {
                if observeOnly {
                    pausedRows
                } else {
                    timingRows(status, morningOverlap: morningOverlap, middayOverlap: middayOverlap)
                }
            }

            ProactivityNavRow(
                title: "Quiet Hours",
                systemImage: "moon",
                subtitle: status.quietHoursActive
                    ? "Active until \(ProactivityBeta.clockWords(status.quietEnd))"
                    : nil,
                value: ProactivityBeta.quietHoursSummary(status),
                valueTint: (morningOverlap || middayOverlap) && !observeOnly ? Color.hqOrange : nil
            ) {
                Haptics.play(.light)
                router.push("Quiet Hours", ProactivityQuietHoursPage(model: model))
            }
            .accessibilityIdentifier("proactivity.quiet-hours-row")
        } header: {
            HQSectionLabel { Text(ProactivityBeta.SectionTitle.when) }
        } footer: {
            ProactivitySectionFooter(model: model, place: .schedule) {
                VStack(alignment: .leading, spacing: dp(6)) {
                    if let overlap = ProactivityBeta.quietOverlapNote(status) {
                        HQSectionFooter {
                            Label {
                                Text(overlap)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                            .foregroundStyle(Color.hqOrange)
                        }
                    }
                    HQSectionFooter {
                        Text(status.hasScheduleSettings && !observeOnly
                             ? "\(ProactivityBeta.clockZoneNote(status)) Nothing arrives during quiet hours."
                             : "Nothing arrives during quiet hours.")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var pausedRows: some View {
        HStack(spacing: dp(12)) {
            SettingsRowLabel(
                title: "Check-Ins Are Paused",
                systemImage: "pause.circle",
                subtitle: "How It Speaks Up is set to Keep Track Only."
            )
            Spacer(minLength: 8)
        }
        .accessibilityIdentifier("proactivity.observe-notice")

        Button {
            Haptics.play(.selection)
            model.set("autonomy_mode", .string("prep"), at: .schedule, note: "Scheduled check-ins resumed.") {
                $0.autonomyMode = "prep"
            }
        } label: {
            HStack {
                Text("Resume Scheduled Check-Ins")
                    .foregroundStyle(Color.hqTintText)
                Spacer()
                if model.isPending("autonomy_mode") { ProgressView().controlSize(.small) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hqMacFormRowHeight()
        .disabled(model.isPending("autonomy_mode"))
        .accessibilityIdentifier("proactivity.resume-checkins")
    }

    @ViewBuilder
    private func timingRows(_ status: ProactivityBeta.Status, morningOverlap: Bool, middayOverlap: Bool) -> some View {
        let currentPace = ProactivityBeta.pace(for: status)
        let paceOptions = currentPace == .custom ? ProactivityBeta.Pace.presets + [.custom] : ProactivityBeta.Pace.presets

        ProactivityChoiceRow(
            label: "Pace",
            symbol: "sparkles",
            subtitle: "Sets the times below",
            id: "proactivity.pace",
            selection: currentPace,
            options: paceOptions,
            title: { $0.title }
        ) { next in
            model.applyPace(next)
        }

        ProactivityNavRow(
            title: "Morning Check-In",
            systemImage: ProactivityBeta.symbol,
            value: ProactivityBeta.morningSummary(status),
            valueTint: morningOverlap ? Color.hqOrange : nil
        ) {
            Haptics.play(.light)
            router.push("Morning Check-In", ProactivityMorningPage(model: model))
        }
        .accessibilityIdentifier("proactivity.morning-row")

        ProactivityNavRow(
            title: "Midday Check-In",
            systemImage: "sun.max",
            value: ProactivityBeta.middaySummary(status),
            valueTint: middayOverlap ? Color.hqOrange : nil
        ) {
            Haptics.play(.light)
            router.push("Midday Check-In", ProactivityMiddayPage(model: model))
        }
        .accessibilityIdentifier("proactivity.midday-row")

        if !status.scoutToolsEnabled {
            ProactivityNavRow(
                title: "Daytime Looks",
                systemImage: "eye",
                subtitle: "Needs Connected Apps",
                value: "Off"
            ) {
                Haptics.play(.light)
                router.push("What It May Read", ProactivitySourcesPage(model: model))
            }
            .accessibilityIdentifier("proactivity.daytime-looks")
        } else {
            ProactivityChoiceRow(
                label: "Daytime Looks",
                symbol: "eye",
                subtitle: "Between check-ins",
                id: "proactivity.daytime-looks",
                selection: status.liveRadarHours,
                options: ProactivityBeta.lookChoices.map(\.value),
                title: { ProactivityBeta.looksWords($0) }
            ) { next in
                model.set("live_radar_hours", .number(Double(next)), at: .schedule) { $0.liveRadarHours = next }
            }
        }
    }

    // MARK: 3. How It Reaches You

    private func reachSection(_ status: ProactivityBeta.Status, showsVersion: Bool) -> some View {
        Section {
            ProactivityNavRow(
                title: "How It Speaks Up",
                systemImage: "slider.horizontal.3",
                value: ProactivityBeta.modeShortWords(status.autonomyMode)
            ) {
                Haptics.play(.light)
                router.push("How It Speaks Up", ProactivityBehaviorPage(model: model))
            }
            .accessibilityIdentifier("proactivity.behavior-row")

            if status.hasFindsGoTo {
                ProactivityNavRow(
                    title: "Where It Tells You",
                    systemImage: "bubble.left.and.text.bubble.right",
                    value: ProactivityBeta.placeWords(status.findsGoTo, botName: model.botName)
                ) {
                    Haptics.play(.light)
                    router.push("Where It Tells You", ProactivityDeliveryPage(model: model))
                }
                .accessibilityIdentifier("proactivity.delivery-row")
            }

            if status.hasScheduleSettings {
                Stepper(value: Binding(
                    get: { status.messagesLimit24h },
                    set: { next in
                        Haptics.play(.selection)
                        model.set("daily_message_budget", .number(Double(next)), at: .limits, debounceMs: 400) { $0.messagesLimit24h = next }
                    }
                ), in: 0...10) {
                    HStack(spacing: dp(10)) {
                        SettingsRowLabel(
                            title: "Extra Messages",
                            systemImage: "message",
                            subtitle: "Urgent nudges per day"
                        )
                        Spacer(minLength: 8)
                        Text(ProactivityBeta.messagesADayWords(status.messagesLimit24h))
                            .foregroundStyle(Color.hqLabel2)
                            .monospacedDigit()
                            .accessibilityIdentifier("proactivity.messages-a-day.value")
                    }
                }
                .hqRowPadding(4)
                .accessibilityIdentifier("proactivity.messages-a-day")
            }
        } header: {
            HQSectionLabel { Text(ProactivityBeta.SectionTitle.reach) }
        } footer: {
            ProactivitySectionFooter(model: model, place: .limits) {
                VStack(alignment: .leading, spacing: dp(6)) {
                    if status.hasScheduleSettings {
                        HQSectionFooter { Text("Scheduled check-ins don’t count toward Extra Messages.") }
                    }
                    if showsVersion { versionFooter(status) }
                }
            }
        }
    }

    // MARK: 4. What It Watches

    private func watchSection(_ status: ProactivityBeta.Status) -> some View {
        Section {
            if status.hasSourcesSettings {
                ProactivityNavRow(
                    title: "What It May Read",
                    systemImage: "doc.text.magnifyingglass",
                    subtitle: ProactivityBeta.sourcesList(status, isMainBot: model.isMainBot),
                    value: ProactivityBeta.sourcesSummary(status, isMainBot: model.isMainBot)
                ) {
                    Haptics.play(.light)
                    router.push("What It May Read", ProactivitySourcesPage(model: model))
                }
                .accessibilityIdentifier("proactivity.sources-row")
            }

            if status.hasGuidanceNotes {
                ProactivityNavRow(
                    title: "Watch For & Leave Alone",
                    systemImage: "list.bullet.clipboard",
                    subtitle: ProactivityBeta.guidanceSubtitle(status, botName: model.botName)
                ) {
                    Haptics.play(.light)
                    router.push("Watch For & Leave Alone", ProactivityGuidancePage(model: model))
                }
                .accessibilityIdentifier("proactivity.guidance-row")
            }
        } header: {
            HQSectionLabel { Text(ProactivityBeta.SectionTitle.watch) }
        } footer: {
            VStack(alignment: .leading, spacing: dp(6)) {
                HQSectionFooter {
                    Label {
                        Text("Read-only, always. Nothing is sent, booked, paid, posted or deleted without you.")
                    } icon: {
                        Image(systemName: "checkmark.shield").foregroundStyle(Color.hqGreen)
                    }
                }
                versionFooter(status)
            }
        }
    }

    private func versionFooter(_ status: ProactivityBeta.Status) -> some View {
        HQSectionFooter { Text("\(ProactivityBeta.pageLabel) \(status.version) · for \(model.botName)") }
            .accessibilityIdentifier("proactivity.version")
    }

    private func openDashboard() {
        if let controller = model.makeWebPageController() {
            Haptics.play(.light)
            router.push(controller)
        }
    }
}

// MARK: - Header & Metrics Strip

/// The top row of the page: the sunrise tile, name with Beta mark, live status line, and bot picker.
private struct ProactivityHeaderRow: View {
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
        HStack(alignment: .center, spacing: dp(14)) {
            RoundedRectangle(cornerRadius: dp(12), style: .continuous)
                .fill(look.ink.opacity(0.18))
                .frame(width: dp(44), height: dp(44))
                .overlay {
                    Image(systemName: look.glyph).font(Font.hqSystem(size: 21, weight: .semibold)).foregroundStyle(look.ink)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: dp(4)) {
                if forceStack {
                    VStack(alignment: .leading, spacing: dp(4)) {
                        titleRow
                        botMenu
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: dp(8)) {
                            titleRow
                            Spacer(minLength: 8)
                            botMenu
                        }
                        VStack(alignment: .leading, spacing: dp(4)) {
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
        .padding(.vertical, dp(6))
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: look.words)
    }

    private var titleRow: some View {
        HStack(spacing: dp(6)) {
            Text("Proactivity").font(Font.hq(.title3, weight: .hqBold)).foregroundStyle(Color.hqLabel)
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
                    HStack(spacing: dp(4)) {
                        Text(model.botName).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down").font(Font.hq(.caption2, weight: .semibold))
                    }
                    .font(Font.hq(.subheadline, weight: .medium))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: dp(160), minHeight: dp(32))
                    .padding(.horizontal, dp(10))
                    .background(Color.hqLabel.opacity(0.08), in: Capsule())
                    .contentShape(Rectangle())
                    .frame(minHeight: dp(44))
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

/// Compact 3-column live summary bar for Waiting, Open Items, and Today's Usage, plus a quiet Last Looked line.
/// Automatically falls back to stacked label/value rows at accessibility Dynamic Type sizes.
private struct ProactivityMetricsStrip: View {
    let status: ProactivityBeta.Status
    @Environment(\.dynamicTypeSize) private var typeSize

    private var waitingWords: String { status.waiting == 0 ? "0" : "\(status.waiting)" }
    private var lastLookedLine: String {
        var parts = ["Last looked \(ProactivityBeta.lastLookedWords(status.lastCheckAt))"]
        if status.snoozedLoops > 0 { parts.append("\(status.snoozedLoops) snoozed") }
        if let summary = status.lastCheckSummary, !summary.isEmpty { parts.append(summary) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: dp(8)) {
                stackedMetric("Waiting on You", value: status.waiting == 0 ? "None" : "\(status.waiting)",
                              tint: status.waiting > 0 ? .hqOrange : .hqLabel2, id: "proactivity.waiting")
                stackedMetric("Open Items", value: ProactivityBeta.openItemsWords(status), tint: .hqLabel2, id: "proactivity.open-items")
                stackedMetric(ProactivityBeta.usageTodayLabel(status), value: ProactivityBeta.messagesTodayWords(status), tint: .hqLabel2, id: "proactivity.messages-today")
                stackedMetric("Last Looked", value: ProactivityBeta.lastLookedWords(status.lastCheckAt), tint: .hqLabel2, id: "proactivity.last-looked")
            }
            .padding(.vertical, dp(4))
        } else {
            VStack(alignment: .leading, spacing: dp(10)) {
                HStack(spacing: 0) {
                    metricColumn(
                        value: waitingWords,
                        label: "Waiting",
                        valueColor: status.waiting > 0 ? .hqOrange : .hqLabel,
                        spokenLabel: "Waiting on You",
                        spokenValue: status.waiting == 0 ? "None" : "\(status.waiting)",
                        leading: 0, trailing: 10,
                        id: "proactivity.waiting"
                    )
                    divider
                    metricColumn(
                        value: "\(status.openLoops)",
                        label: "Open Items",
                        valueColor: .hqLabel,
                        spokenLabel: "Open Items",
                        spokenValue: ProactivityBeta.openItemsWords(status),
                        leading: 12, trailing: 10,
                        id: "proactivity.open-items"
                    )
                    divider
                    metricColumn(
                        value: ProactivityBeta.messagesTodayWords(status),
                        label: status.inboxToChat ? "Sent Today" : "Ideas Today",
                        valueColor: .hqLabel,
                        spokenLabel: ProactivityBeta.usageTodayLabel(status),
                        spokenValue: ProactivityBeta.messagesTodayWords(status),
                        leading: 12, trailing: 0,
                        id: "proactivity.messages-today"
                    )
                }

                HStack(spacing: dp(6)) {
                    Image(systemName: "clock")
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel3)
                        .accessibilityHidden(true)
                    Text(lastLookedLine)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Last Looked")
                .accessibilityValue(ProactivityBeta.lastLookedWords(status.lastCheckAt))
                .accessibilityIdentifier("proactivity.last-looked")
            }
            .padding(.vertical, dp(6))
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.hqStroke)
            .frame(width: 1, height: dp(28))
            .accessibilityHidden(true)
    }

    private func metricColumn(value: String, label: String, valueColor: Color,
                              spokenLabel: String, spokenValue: String,
                              leading: CGFloat, trailing: CGFloat, id: String) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(value)
                .font(Font.hq(.title3, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, leading)
        .padding(.trailing, trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityValue(spokenValue)
        .accessibilityIdentifier(id)
    }

    private func stackedMetric(_ label: String, value: String, tint: Color, id: String) -> some View {
        LabeledContent {
            Text(value).foregroundStyle(tint).monospacedDigit()
        } label: {
            Text(label).foregroundStyle(Color.hqLabel)
        }
        .accessibilityIdentifier(id)
    }
}

/// One line of what Proactivity does, for the page before it is installed or while it is switched off.
private struct ProactivityPitchRow: View {
    var symbol: String
    var tint: Color
    var title: String
    var detail: String
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = dp(28)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
            Image(systemName: symbol).font(Font.hq(.body, weight: .medium)).foregroundStyle(tint)
                .frame(width: column)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title).font(Font.hq(.body, weight: .semibold)).foregroundStyle(Color.hqLabel)
                Text(detail).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, dp(4))
        .accessibilityElement(children: .combine)
    }
}
