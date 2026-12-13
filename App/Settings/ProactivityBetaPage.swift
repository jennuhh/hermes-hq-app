// [proactivity-beta] Settings › Proactivity (Beta): install, switch on (off by default), and manage Proactivity
// for any bot profile.
// [proactivity-settings] Organized around the four questions a person asks, one section each:
//   1. Is it on? The status card: bot picker, live headline, and the master switch.
//   2. Today: live numbers (Waiting, Open Items, Nudges Today, Chats Scanned), Check In Now, Open Items & History.
//   3. When It Checks In: Speak Up (+ Pause Until Tomorrow), Pace, Morning, Midday, Night-Before, Daytime
//      Heads-Ups, Active Days, and Quiet Hours (so clashes sit together).
//   4. How It Reaches You: Where It Tells You, Extra Nudges a Day.
//   5. What It Watches: What It May Read, Watch For & Leave Alone (+ the read-only promise), then Advanced.
// Words come from `ProactivityBeta` (HermesKit/Plugins/ProactivityBeta.swift) so the tests hold them.
// [proactivity-080] Speak Up is one switch (How It Speaks Up is gone; Put Overdue Items First moved to Advanced),
// midday and the night-before heads-up are a switch and a time on their own rows, schedule trouble says which timer
// and offers Try Again, Check In Now offers Open Chat, and a plugin older than `ProactivityBeta.minimumVersion`
// shows one Update Proactivity state.

import Observation
import SwiftUI
import UIKit

@MainActor
enum ProactivityBetaPage {
    static let title = ProactivityBeta.pageLabel

    /// `open`: a subpage to show once the page has loaded (Settings search lands there).
    static func make(router: SettingsRouter, profile: String? = nil, open: ProactivitySubpage? = nil) -> UIViewController {
        let model = ProactivityBetaModel(services: router.services, initialProfile: profile)
        model.router = router
        model.pendingSubpage = open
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

/// [proactivity-080] The subpages Settings search can open ("proactivity-beta:<raw value>"); `history` is the web page.
enum ProactivitySubpage: String, CaseIterable, Sendable {
    case morning, quietHours = "quiet-hours", sources, delivery, guidance, advanced, history

    /// "proactivity-beta:advanced" → `.advanced`.
    static func from(rootID id: String) -> ProactivitySubpage? {
        guard id.hasPrefix(rootPrefix) else { return nil }
        return ProactivitySubpage(rawValue: String(id.dropFirst(rootPrefix.count)))
    }

    static let rootPrefix = "proactivity-beta:"
}

/// [proactivity-080] The last status seen per gateway and bot, for the Settings root row ("On · Next 8:00 AM",
/// "Paused", "Off"). Kept on the device so the row reads right after a relaunch; blank until a status is seen.
@MainActor @Observable
final class ProactivityRowCache {
    static let shared = ProactivityRowCache()
    private static let storeKey = "proactivity.rowSnapshots"

    private(set) var snapshots: [String: ProactivityBeta.RowSnapshot] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storeKey),
           let saved = try? JSONDecoder().decode([String: ProactivityBeta.RowSnapshot].self, from: data) {
            snapshots = saved
        }
    }

    static func key(account: String?, profile: String) -> String { "\(account ?? "")|\(profile)" }

    func note(_ status: ProactivityBeta.Status, account: String?, profile: String) {
        let key = Self.key(account: account, profile: profile)
        let snapshot = ProactivityBeta.RowSnapshot(status)
        guard snapshots[key] != snapshot else { return }
        snapshots[key] = snapshot
        if let data = try? JSONEncoder().encode(snapshots) { UserDefaults.standard.set(data, forKey: Self.storeKey) }
    }

    func value(account: String?, profile: String) -> String? {
        ProactivityBeta.rootRowValue(snapshots[Self.key(account: account, profile: profile)])
    }

    /// The root row's value for the bot the page opens on.
    func value(services: any AppServices) -> String? {
        value(account: (services as? AppModel)?.account?.id, profile: ProactivityBetaModel.defaultProfile(services))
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
        case setup, main, rightNow, schedule, limits, sources, delivery, guidance, advanced
    }

    /// [proactivity-080] A button a notice offers: Open Chat after Check In Now, Check In Now after turning it on,
    /// Try Again after Hermes refused a timer.
    enum FeedbackAction: Equatable {
        case openChat
        case checkInNow
        case retrySchedule(ProactivityBeta.ScheduleProblem)

        var title: String {
            switch self {
            case .openChat: return ProactivityBeta.openChatTitle
            case .checkInNow: return ProactivityBeta.checkInNowTitle
            case .retrySchedule: return ProactivityBeta.tryAgainTitle
            }
        }
    }

    struct Feedback: Equatable {
        var words: String
        var isError: Bool
        var place: Place
        var action: FeedbackAction? = nil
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
    @ObservationIgnored weak var router: SettingsRouter?
    /// A subpage to open once the status has loaded (from Settings search).
    @ObservationIgnored var pendingSubpage: ProactivitySubpage?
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
            self.profile = Self.defaultProfile(services)
        }
    }

    /// The bot the page opens on: the main bot, else the first one shown.
    static func defaultProfile(_ services: any AppServices) -> String {
        let bots = services.bots.filter { !$0.hidden }
        return bots.first(where: { $0.id == "default" })?.id ?? bots.first?.id ?? "default"
    }

    private var accountID: String? { (services as? AppModel)?.account?.id }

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
        ProactivityRowCache.shared.note(base, account: accountID, profile: profile)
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

    /// Says `words` under `place`. A notice clears itself after 4 seconds (10 with a button to reach); an error stays
    /// until the next action.
    func say(_ words: String, at place: Place, error: Bool = false, action: FeedbackAction? = nil) {
        feedbackSerial += 1
        let serial = feedbackSerial
        feedback = Feedback(words: words, isError: error, place: place, action: action)
        guard !error else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(action == nil ? 4 : 10))
            guard let self, self.feedbackSerial == serial else { return }
            self.feedback = nil
        }
    }

    /// The button on a notice.
    func perform(_ action: FeedbackAction) {
        Haptics.play(.light)
        switch action {
        case .openChat: openChat()
        case .checkInNow: Task { await checkIn() }
        case .retrySchedule(let problem): retrySchedule(problem)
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
            if let pages { PluginPagesMore.note(pages, profile: asked, account: client.account.id) }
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
            let result: PluginResult
            do {
                result = try await capabilities.plugin(
                    .install(identifier: ProactivityBeta.pluginSource, force: false, enable: true, ref: nil),
                    profile: profile
                )
            } catch where CapabilitiesStore.isCautionScanBlock(error) {
                AppLog.note("proactivity", "install: retrying first-party HQ plugin past caution scan")
                result = try await capabilities.plugin(
                    .install(identifier: ProactivityBeta.pluginSource, force: true, enable: true, ref: nil),
                    profile: profile
                )
            }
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
    /// to an unsaved optimistic state. `saved` runs with the gateway's answer (after `note`, in its place).
    func set(_ key: String, _ value: JSONValue, at place: Place, note: String? = nil,
             debounceMs: UInt64 = 0, saved: ((ProactivityBeta.Status) -> Void)? = nil,
             apply: @escaping (inout ProactivityBeta.Status) -> Void) {
        setMany([key: value], pendingKey: key, at: place, note: note, debounceMs: debounceMs, saved: saved, apply: apply)
    }

    /// Saves a batch of fields atomically in one PATCH request through the same serial queue.
    func setMany(_ fields: [String: JSONValue], pendingKey: String, at place: Place, note: String? = nil,
                 debounceMs: UInt64 = 0, saved: ((ProactivityBeta.Status) -> Void)? = nil,
                 apply: @escaping (inout ProactivityBeta.Status) -> Void) {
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
                    saved?(updated)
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

    /// Turns Proactivity on or off. On, it says when the first check-in is (and that the first scan started) and
    /// offers Check In Now.
    func setEnabled(_ next: Bool) {
        let name = botName
        set("enabled", .bool(next), at: .main, note: next ? nil : "Off for \(name).", saved: { [weak self] updated in
            guard let self, next, updated.enabled else { return }
            self.say(ProactivityBeta.turnedOnWords(updated, botName: name), at: .main,
                     action: updated.isObserveOnly ? nil : .checkInNow)
        }) { $0.enabled = next }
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
            say("\(ProactivityBeta.checkInStartedWords).", at: .rightNow, action: .openChat)
            if let fresh = try? await ProactivityBetaAPI.status(client, profile: asked), asked == profile {
                confirmedStatus = fresh
                recomputePhase()
            }
        } catch {
            guard asked == profile else { return }
            // [proactivity-080] A manual check-in is never retried, so its failure never says it will be.
            say(ProactivityBetaAPI.checkInErrorWords(error), at: .rightNow, error: true)
        }
    }

    // MARK: Speak Up & Pause

    private var speakUpKey: String { "proactivity.speakUpMode.\(accountID ?? "")|\(profile)" }

    /// The mode Speak Up puts back when turned on again: the last one it had ("prep" or "full"), kept on the device.
    var rememberedOnMode: String {
        let saved = UserDefaults.standard.string(forKey: speakUpKey)
        return saved == "full" ? "full" : "prep"
    }

    func setSpeakUp(_ on: Bool) {
        guard let status else { return }
        let mode: String
        if on {
            mode = rememberedOnMode
        } else {
            if !status.isObserveOnly { UserDefaults.standard.set(status.autonomyMode, forKey: speakUpKey) }
            mode = "observe"
        }
        set("autonomy_mode", .string(mode), at: .schedule) { $0.autonomyMode = mode }
    }

    func setOverdueFirst(_ on: Bool) {
        let mode = ProactivityBeta.speakUpMode(on: true, overdueFirst: on)
        UserDefaults.standard.set(mode, forKey: speakUpKey)
        set("autonomy_mode", .string(mode), at: .advanced) { $0.autonomyMode = mode }
    }

    func pauseUntilTomorrow() {
        guard let status else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ProactivityBeta.gatewayZone(status)
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))
        set("paused_until", .string("tomorrow"), at: .schedule) { $0.pausedUntil = midnight }
    }

    func resume() {
        set("paused_until", .string(""), at: .schedule) { $0.pausedUntil = nil }
    }

    /// Try Again on a refused timer: the same setting saved again, which makes the plugin set its timers again.
    func retrySchedule(_ problem: ProactivityBeta.ScheduleProblem) {
        guard let status else { return }
        let fields: [String: JSONValue]
        switch problem.job {
        case "midday": fields = ["midday_checkin": .bool(status.middayCheckin)]
        case "evening": fields = ["evening_lookahead": .bool(status.eveningLookahead)]
        case "radar": fields = ["live_radar_hours": .number(Double(status.liveRadarHours))]
        default: fields = ["morning_checkin": .bool(status.morningCheckin)]
        }
        setMany(fields, pendingKey: "schedule-retry", at: .main, saved: { [weak self] updated in
            guard let self else { return }
            if let still = ProactivityBeta.scheduleProblem(updated) {
                self.say("\(ProactivityBeta.scheduleTroubleWords(still))\(still.canRetry ? " again" : "").", at: .main, error: true)
            } else {
                self.say("Timer set.", at: .main)
            }
        }) { _ in }
    }

    /// Open Chat: Settings steps aside and the bot's chat opens (as the add-on update sheet opens the main bot's).
    func openChat() {
        let profile = self.profile
        let open: () -> Void = {
            guard let tabs = MainTabController.current else { return }
            tabs.select(.bots)
            tabs.botsViewController.navigationController?.popToRootViewController(animated: false)
            tabs.botsViewController.open(profile)
        }
        #if targetEnvironment(macCatalyst)
        if MacSettingsWindow.controller != nil {
            MacSettingsWindow.close()
            open()
            return
        }
        #endif
        if let navigation = router?.navigation, navigation.presentingViewController != nil {
            navigation.dismiss(animated: true) { open() }
        } else {
            open()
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
        let page = dashboardPage ?? ProactivityBeta.fallbackPage   // [proactivity-080] "Open Items & History"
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
        .task {
            await model.refresh()
            openPendingSubpage()
        }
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
                let enableHelp = "Turn on to track open items and check in."
                Toggle(isOn: Binding(
                    get: { status.enabled },
                    set: { next in
                        Haptics.play(.selection)
                        model.setEnabled(next)
                    }
                )) {
                    SettingsRowLabel(
                        title: "Proactivity for \(model.botName)",
                        systemImage: ProactivityBeta.symbol
                    )
                }
                .accessibilityHint(status.enabled ? "" : enableHelp)
                .help(enableHelp)
                .accessibilityIdentifier("proactivity.enable-toggle")
            }
        } footer: {
            if case .ready(let status) = model.phase {
                ProactivitySectionFooter(model: model, place: .main) {
                    VStack(alignment: .leading, spacing: dp(6)) {
                        if !status.enabled {
                            HQSectionFooter { Text("Turn on to track open items and check in.") }
                        }
                        if let problem = ProactivityBeta.scheduleProblem(status) {
                            HQSectionFooter {
                                Label {
                                    Text("\(ProactivityBeta.scheduleTroubleWords(problem)). Check In Now still works.")
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle")
                                }
                                .foregroundStyle(Color.hqOrange)
                            }
                            .accessibilityIdentifier("proactivity.schedule-trouble")
                            if problem.canRetry, model.feedback?.action == nil {
                                ProactivityFooterButton(title: ProactivityBeta.tryAgainTitle, busy: model.isPending("schedule-retry"),
                                                        id: "proactivity.schedule-retry") {
                                    model.perform(.retrySchedule(problem))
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

    /// What it does, then what it reads (the disclosure every turn-on screen shows).
    private func pitchSection(header: String? = nil) -> some View {
        Section {
            ProactivityPitchRow(symbol: "list.bullet.clipboard", tint: .hqTint, title: "Keeps Track",
                                detail: "Notices what you’ve left open in your chats: replies you owe, deadlines, trips.")
            ProactivityPitchRow(symbol: "sun.horizon", tint: .hqOrange, title: "Morning Check-Ins",
                                detail: "One calm message in \(model.botName)’s chat each morning with what needs you.")
            ProactivityPitchRow(symbol: "checkmark.shield", tint: .hqGreen, title: "Read-Only, Always",
                                detail: "It only reads; it never sends, books or changes anything for you.")
        } header: {
            if let header { HQSectionLabel { Text(header) } }
        } footer: {
            ProactivityDisclosureFooter()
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
        if ProactivityBeta.needsUpdate(status) {
            outdatedSection(status)
            offOverviewSections(status)
        } else {
            updateSection
            if status.enabled {
                todaySection(status)
                whenSection(status)
                reachSection(status)
                watchSection(status)
                advancedSection(status)
            } else {
                offOverviewSections(status)
            }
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

    /// [proactivity-080] A plugin older than `minimumVersion`: one way forward instead of settings it may not have.
    private func outdatedSection(_ status: ProactivityBeta.Status) -> some View {
        let updating = AddOnUpdate.shared.busy && AddOnUpdate.shared.pluginRun
        return Section {
            if let app = model.services as? AppModel {
                Button {
                    PluginUpdateFlow.shared.run(model: app, only: .init(profile: model.profile, name: ProactivityBeta.pluginName),
                                                preferCached: false, from: router.presenter)
                } label: {
                    HStack(spacing: dp(12)) {
                        SettingsRowLabel(title: updating ? "Updating Proactivity…" : ProactivityBeta.updateProactivityTitle,
                                         systemImage: "arrow.down.circle")
                        Spacer(minLength: 16)
                        if updating { ProgressView().controlSize(.small) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hqMacFormRowHeight()
                .hqMacRowHover()
                .accessibilityIdentifier("proactivity.update-needed")
            }
        } footer: {
            HQSectionFooter {
                Text("\(model.botName) has version \(status.version). These settings need Proactivity \(ProactivityBeta.minimumVersion) or newer. Until then, use its own page.")
            }
        }
    }

    @ViewBuilder
    private func offOverviewSections(_ status: ProactivityBeta.Status) -> some View {
        pitchSection(header: "What It Does")

        Section {
            openItemsRow(hint: "Past items and check-in history")
        } footer: {
            versionFooter(status)
        }
    }

    private func openItemsRow(hint: String) -> some View {
        ProactivityNavRow(
            title: ProactivityBeta.openItemsHistoryTitle,
            systemImage: "rectangle.stack",
            hint: hint
        ) {
            openDashboard()
        }
        .accessibilityIdentifier("proactivity.open-page")
    }

    // MARK: 1. Today

    private func todaySection(_ status: ProactivityBeta.Status) -> some View {
        let checking = model.isPending("checkin") || status.checkingInNow
        let checkInHelp = "Post a check-in in \(model.botName)’s chat right away"

        return Section {
            ProactivityMetricsStrip(status: status)

            Button {
                Haptics.play(.light)
                Task { await model.checkIn() }
            } label: {
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(
                        title: checking ? "Checking In…" : ProactivityBeta.checkInNowTitle,
                        systemImage: "bolt"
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
            .accessibilityHint(checkInHelp)
            .help(checkInHelp)
            .accessibilityIdentifier("proactivity.checkin-now")

            openItemsRow(hint: "Cards, open items and check-in history")
        } header: {
            HQSectionLabel { Text(ProactivityBeta.SectionTitle.today) }
        } footer: {
            ProactivitySectionFooter(model: model, place: .rightNow) {
                if let missed = status.missedCheckin {
                    HQSectionFooter { Text(ProactivityBeta.missedCheckinWords(missed)) }
                        .accessibilityIdentifier("proactivity.missed-checkin")
                }
            }
        }
    }

    // MARK: 2. When It Checks In (Speak Up, times + quiet hours, so a clash shows next to both)

    private func whenSection(_ status: ProactivityBeta.Status) -> some View {
        let speaking = !status.isObserveOnly
        let clashes = ProactivityBeta.quietClashes(status)
        let speakUpHelp = ProactivityBeta.speakUpSubtitle(status, botName: model.botName)

        return Section {
            Toggle(isOn: Binding(
                get: { speaking },
                set: { next in
                    Haptics.play(.selection)
                    model.setSpeakUp(next)
                }
            )) {
                SettingsRowLabel(
                    title: ProactivityBeta.speakUpTitle,
                    systemImage: "text.bubble"
                )
            }
            .accessibilityHint(speakUpHelp)
            .help(speakUpHelp)
            .accessibilityIdentifier("proactivity.speak-up")

            if speaking {
                if ProactivityBeta.supports(status, since: ProactivityBeta.pauseVersion) {
                    pauseRow(status)
                }
                timingRows(status, clashes: clashes)
            }

            ProactivityNavRow(
                title: "Quiet Hours",
                systemImage: "moon",
                hint: status.quietHoursActive ? "Active until \(ProactivityBeta.clockWords(status.quietEnd))" : nil,
                value: ProactivityBeta.quietHoursSummary(status),
                valueTint: clashes.any ? Color.hqOrange : nil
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
                    if speaking, clashes.any {
                        let clashLines = [
                            clashes.morning ? ProactivityBeta.quietClashWords(status, slot: "morning") : nil,
                            clashes.midday ? ProactivityBeta.quietClashWords(status, slot: "midday") : nil,
                            clashes.evening ? ProactivityBeta.quietClashWords(status, slot: "evening") : nil,
                        ].compactMap { $0 }.joined(separator: " ")
                        if !clashLines.isEmpty {
                            HQSectionFooter { Text(clashLines).foregroundStyle(Color.hqOrange) }
                        }
                    }
                    if status.quietHoursActive {
                        HQSectionFooter { Text("Quiet hours are active until \(ProactivityBeta.clockWords(status.quietEnd)).") }
                    }
                    HQSectionFooter {
                        Text(speaking
                             ? "\(ProactivityBeta.clockZoneNote(status)) Nothing arrives during quiet hours."
                             : ProactivityBeta.speakUpOffFooter)
                    }
                    .accessibilityIdentifier(speaking ? "proactivity.when-footer" : "proactivity.speak-up-off")
                }
            }
        }
    }

    /// Pause Until Tomorrow, or, while paused, the state and Resume.
    @ViewBuilder
    private func pauseRow(_ status: ProactivityBeta.Status) -> some View {
        let busy = model.isPending("paused_until")
        if let paused = ProactivityBeta.pausedWords(status) {
            HStack(spacing: dp(12)) {
                SettingsRowLabel(title: paused, systemImage: "pause.circle")
                Spacer(minLength: 8)
                Button {
                    Haptics.play(.selection)
                    model.resume()
                } label: {
                    HStack(spacing: dp(6)) {
                        if busy { ProgressView().controlSize(.small) }
                        Text(ProactivityBeta.resumeTitle)
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.hqTintText)
                .disabled(busy)
                .accessibilityIdentifier("proactivity.resume")
            }
            .hqMacFormRowHeight()
            .accessibilityIdentifier("proactivity.paused")
        } else {
            let pauseHelp = "Keeps track, posts nothing until midnight"
            Button {
                Haptics.play(.selection)
                model.pauseUntilTomorrow()
            } label: {
                HStack(spacing: dp(12)) {
                    SettingsRowLabel(title: ProactivityBeta.pauseUntilTomorrowTitle, systemImage: "pause.circle")
                    Spacer(minLength: 8)
                    if busy { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hqMacFormRowHeight()
            .hqMacRowHover()
            .disabled(busy)
            .accessibilityHint(pauseHelp)
            .help(pauseHelp)
            .accessibilityIdentifier("proactivity.pause")
        }
    }

    @ViewBuilder
    private func timingRows(_ status: ProactivityBeta.Status, clashes: ProactivityBeta.QuietClashes) -> some View {
        let currentPace = ProactivityBeta.pace(for: status)
        let paceOptions = currentPace == .custom ? ProactivityBeta.Pace.presets + [.custom] : ProactivityBeta.Pace.presets

        ProactivityChoiceRow(
            label: "Pace",
            symbol: "sparkles",
            hint: currentPace.detail,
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
            hint: clashes.morning ? ProactivityBeta.quietClashWords(status, slot: "morning") : nil,
            value: ProactivityBeta.morningSummary(status),
            valueTint: clashes.morning ? Color.hqOrange : nil
        ) {
            Haptics.play(.light)
            router.push("Morning Check-In", ProactivityMorningPage(model: model))
        }
        .accessibilityIdentifier("proactivity.morning-row")

        ProactivitySwitchTimeRow(
            title: "Midday Check-In",
            symbol: "sun.max",
            hint: clashes.midday ? ProactivityBeta.quietClashWords(status, slot: "midday") : nil,
            isOn: status.middayCheckin,
            time: status.middayTime,
            timeTint: clashes.midday ? Color.hqOrange : nil,
            id: "proactivity.midday",
            setOn: { next in model.set("midday_checkin", .bool(next), at: .schedule) { $0.middayCheckin = next } },
            setTime: { next in model.set("midday_time", .string(next), at: .schedule) { $0.middayTime = next } }
        )

        if ProactivityBeta.supports(status, since: ProactivityBeta.nightBeforeVersion) {
            ProactivitySwitchTimeRow(
                title: ProactivityBeta.nightBeforeTitle,
                symbol: "moon.stars",
                hint: clashes.evening ? ProactivityBeta.quietClashWords(status, slot: "evening") : "Only when something early tomorrow needs it",
                isOn: status.eveningLookahead,
                time: status.eveningTime,
                timeTint: clashes.evening ? Color.hqOrange : nil,
                id: "proactivity.night-before",
                setOn: { next in model.set("evening_lookahead", .bool(next), at: .schedule) { $0.eveningLookahead = next } },
                setTime: { next in model.set("evening_time", .string(next), at: .schedule) { $0.eveningTime = next } }
            )
        }

        if !status.scoutToolsEnabled {
            ProactivityNavRow(
                title: ProactivityBeta.daytimeHeadsUpsTitle,
                systemImage: "eye",
                hint: "Needs Connected Apps",
                value: "Off"
            ) {
                Haptics.play(.light)
                router.push("What It May Read", ProactivitySourcesPage(model: model))
            }
            .accessibilityIdentifier("proactivity.daytime-looks")
        } else {
            let held = status.liveRadarHours > 0 && (status.nudgesPausedUntil.map { $0 > Date() } ?? false)
            ProactivityChoiceRow(
                label: ProactivityBeta.daytimeHeadsUpsTitle,
                symbol: "eye",
                hint: held ? ProactivityBeta.pausedUntilTomorrowWords : "Between check-ins",
                id: "proactivity.daytime-looks",
                selection: status.liveRadarHours,
                options: ProactivityBeta.lookChoices.map(\.value),
                title: { ProactivityBeta.looksWords($0) }
            ) { next in
                model.set("live_radar_hours", .number(Double(next)), at: .schedule) { $0.liveRadarHours = next }
            }
        }

        ProactivityChoiceRow(
            label: ProactivityBeta.activeDaysTitle,
            symbol: "calendar",
            hint: "For every check-in and heads-up",
            id: "proactivity.checkin-days",
            selection: status.checkinDays,
            options: ProactivityBeta.dayChoices.map(\.value),
            title: { ProactivityBeta.daysWords($0) }
        ) { next in
            model.set("checkin_days", .string(next), at: .schedule) { $0.checkinDays = next }
        }
    }

    // MARK: 3. How It Reaches You

    private func reachSection(_ status: ProactivityBeta.Status) -> some View {
        let deliveryNote = model.isPending("finds_go_to") ? nil : ProactivityBeta.deliveryNote(status)
        return Section {
            ProactivityNavRow(
                title: "Where It Tells You",
                systemImage: "bubble.left.and.text.bubble.right",
                hint: deliveryNote,
                value: ProactivityBeta.placeWords(status.findsGoTo, botName: model.botName)
            ) {
                Haptics.play(.light)
                router.push("Where It Tells You", ProactivityDeliveryPage(model: model))
            }
            .accessibilityIdentifier("proactivity.delivery-row")

            Stepper(value: Binding(
                get: { status.messagesLimit24h },
                set: { next in
                    Haptics.play(.selection)
                    model.set("daily_message_budget", .number(Double(next)), at: .limits, debounceMs: 400) { $0.messagesLimit24h = next }
                }
            ), in: 0...10) {
                HStack(spacing: dp(10)) {
                    SettingsRowLabel(
                        title: ProactivityBeta.extraNudgesTitle,
                        systemImage: "message"
                    )
                    Spacer(minLength: 8)
                    Text(ProactivityBeta.messagesADayWords(status.messagesLimit24h))
                        .foregroundStyle(Color.hqLabel2)
                        .monospacedDigit()
                        .accessibilityIdentifier("proactivity.messages-a-day.value")
                }
            }
            .hqMacFormRowHeight()
            .accessibilityHint(ProactivityBeta.extraNudgesSubtitle)
            .help(ProactivityBeta.extraNudgesSubtitle)
            .accessibilityIdentifier("proactivity.messages-a-day")
        } header: {
            HQSectionLabel { Text(ProactivityBeta.SectionTitle.reach) }
        } footer: {
            ProactivitySectionFooter(model: model, place: .limits) {
                VStack(alignment: .leading, spacing: dp(6)) {
                    if let deliveryNote { HQSectionFooter { Text(deliveryNote) } }
                    HQSectionFooter { Text(ProactivityBeta.extraNudgesSubtitle) }
                }
            }
        }
    }

    // MARK: 4. What It Watches

    private func watchSection(_ status: ProactivityBeta.Status) -> some View {
        Section {
            ProactivityNavRow(
                title: "What It May Read",
                systemImage: "doc.text.magnifyingglass",
                hint: ProactivityBeta.sourcesList(status, isMainBot: model.isMainBot),
                value: ProactivityBeta.sourcesSummary(status, isMainBot: model.isMainBot)
            ) {
                Haptics.play(.light)
                router.push("What It May Read", ProactivitySourcesPage(model: model))
            }
            .accessibilityIdentifier("proactivity.sources-row")

            ProactivityNavRow(
                title: "Watch For & Leave Alone",
                systemImage: "list.bullet.clipboard",
                hint: ProactivityBeta.guidanceSubtitle(status, botName: model.botName)
            ) {
                Haptics.play(.light)
                router.push("Watch For & Leave Alone", ProactivityGuidancePage(model: model))
            }
            .accessibilityIdentifier("proactivity.guidance-row")
        } header: {
            HQSectionLabel { Text(ProactivityBeta.SectionTitle.watch) }
        } footer: {
            HQSectionFooter {
                Label {
                    Text("Read-only, always. It never sends, books or changes anything for you.")
                } icon: {
                    Image(systemName: "checkmark.shield").foregroundStyle(Color.hqGreen)
                }
            }
        }
    }

    // MARK: 5. Advanced

    private func advancedSection(_ status: ProactivityBeta.Status) -> some View {
        Section {
            ProactivityNavRow(
                title: "Advanced",
                systemImage: "gearshape.2",
                hint: "Overdue items, the hourly chat check, reading tools"
            ) {
                Haptics.play(.light)
                router.push("Advanced", ProactivityAdvancedPage(model: model))
            }
            .accessibilityIdentifier("proactivity.advanced-row")
        } footer: {
            versionFooter(status)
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

    /// Settings search asked for a subpage: open it over the page once the status is in.
    private func openPendingSubpage() {
        guard let subpage = model.pendingSubpage, model.status != nil else { return }
        model.pendingSubpage = nil
        switch subpage {
        case .morning: router.push("Morning Check-In", ProactivityMorningPage(model: model))
        case .quietHours: router.push("Quiet Hours", ProactivityQuietHoursPage(model: model))
        case .sources: router.push("What It May Read", ProactivitySourcesPage(model: model))
        case .delivery: router.push("Where It Tells You", ProactivityDeliveryPage(model: model))
        case .guidance: router.push("Watch For & Leave Alone", ProactivityGuidancePage(model: model))
        case .advanced: router.push("Advanced", ProactivityAdvancedPage(model: model))
        case .history: openDashboard()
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

/// Compact 3-column live summary bar for Waiting, Open Items, and Nudges Today, plus a quiet Chats Scanned line.
/// Automatically falls back to stacked label/value rows at accessibility Dynamic Type sizes.
private struct ProactivityMetricsStrip: View {
    let status: ProactivityBeta.Status
    @Environment(\.dynamicTypeSize) private var typeSize

    private var waitingWords: String { status.waiting == 0 ? "0" : "\(status.waiting)" }
    private var chatsScannedLine: String {
        var parts = [ProactivityBeta.chatsScannedWords(status.lastCheckAt)]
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
                stackedMetric(ProactivityBeta.chatsScannedLabel, value: ProactivityBeta.lastLookedWords(status.lastCheckAt), tint: .hqLabel2, id: "proactivity.chats-scanned")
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
                        label: ProactivityBeta.usageTodayLabel(status),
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
                    Text(chatsScannedLine)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(ProactivityBeta.chatsScannedLabel)
                .accessibilityValue(ProactivityBeta.lastLookedWords(status.lastCheckAt))
                .accessibilityIdentifier("proactivity.chats-scanned")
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
