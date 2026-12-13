// [plugin-updates] Owner 2026-11-11: "When plugins have an update available I want that to show just like an update
// for the HQ plugin shows." A plugin's update showed only as a small "Update available" line in Capabilities › Plugins,
// under the one bot being looked at; nobody who didn't open that list knew. Now it shows as the add-on's does:
//  - a red count on the tab that holds Settings and on More's Settings row (beside the add-on's);
//  - a "Plugin Update Available" row at the top of Settings, under the add-on's, saying which plugins;
//  - the same update sheet (AddOnUpdate): Check Hermes, Install the update (naming the plugin and the bot), Restart
//    Hermes (the main bot from its chat, or "I'll Restart Hermes Myself"), Check it's on. A plugin page's "Update to…"
//    opens that sheet for the one plugin.
// What has an update is whatever Hermes's own list says (`plugins.manage list`: a catalog install behind its pin, a Git
// install the gateway's daily check found behind). Every list the app reads reports here; a quiet read after launch
// asks the bots not read in the last six hours. The app's own add-ons (hermes-hq-push, hermes-hq-browser) are left to
// the add-on update, which knows the version a build needs.

import Observation
import SwiftUI
import UIKit

// MARK: - What has an update

@MainActor @Observable final class PluginUpdateReminder {
    static let shared = PluginUpdateReminder()

    nonisolated struct Item: Codable, Equatable, Sendable {
        var name: String
        var from: String
        var to: String?
    }

    /// One account's reminder: each bot's plugins with an update, and when that bot's list was last read.
    nonisolated struct Saved: Codable, Equatable, Sendable {
        var items: [String: [Item]] = [:]
        var read: [String: Double] = [:]
        /// [plugin-update-run] Plugin → the version Hermes would only take on its computer (it adds Python packages):
        /// not counted, since there is nothing to tap here for it, until a newer version is out.
        var computer: [String: String]? = nil
        /// [plugin-updates] Profile → (Plugin → target version/SHA) where Hermes's `plugins.manage update`
        /// confirmed the copy is already at the latest revision (`unchanged: true`) while `plugins.manage list`
        /// still reported a stale `update_available` marker for that same target. Cleared automatically once
        /// `update_available` turns false, the plugin is removed, or a different target version/SHA appears.
        var confirmedCurrent: [String: [String: String]]? = nil
    }

    /// An update found `name`'s new version (`to`) is one only Hermes's computer can approve.
    func noteNeedsComputer(account: String, name: String, to: String?) {
        guard !account.isEmpty else { return }
        use(account: account)
        var next = saved
        var all = next.computer ?? [:]
        all[name] = to ?? ""
        next.computer = all
        store(next, account)
        show(next)
    }

    func needsComputer(_ name: String, to: String?) -> Bool {
        guard let held = saved.computer?[name] else { return false }
        return held == (to ?? "")
    }

    /// Clears cached computer-only holds (all of them when `names` is nil, or only the named plugins).
    func clearNeedsComputer(account: String, names: [String]? = nil) {
        guard !account.isEmpty else { return }
        use(account: account)
        guard var all = saved.computer, !all.isEmpty else { return }
        if let names {
            for name in names { all[name] = nil }
        } else {
            all = [:]
        }
        var next = saved
        next.computer = all.isEmpty ? nil : all
        guard next != saved else { return }
        store(next, account)
        show(next)
    }

    /// Records that Hermes confirmed `name` on `profile` is already at the latest revision (`unchanged: true`) for
    /// target `to`, suppressing stale `update_available` markers for that same target until Hermes clears the flag or
    /// reports a different target version/SHA.
    func noteConfirmedCurrent(account: String, profile: String, name: String, to: String?) {
        noteConfirmedCurrent(account: account, entries: [(profile, name, to)])
    }

    func noteConfirmedCurrent(account: String, entries: [(profile: String, name: String, to: String?)]) {
        guard !account.isEmpty, !entries.isEmpty else { return }
        use(account: account)
        var next = saved
        var confirmed = next.confirmedCurrent ?? [:]
        for entry in entries {
            guard !entry.profile.isEmpty, !entry.name.isEmpty else { continue }
            let target = entry.to ?? ""
            var byPlugin = confirmed[entry.profile] ?? [:]
            byPlugin[entry.name] = target
            confirmed[entry.profile] = byPlugin
            if var list = next.items[entry.profile] {
                list.removeAll { $0.name == entry.name && ($0.to ?? "") == target }
                next.items[entry.profile] = list.isEmpty ? nil : list
            }
        }
        next.confirmedCurrent = confirmed.isEmpty ? nil : confirmed
        guard next != saved else { return }
        store(next, account)
        show(next)
    }

    /// True when Hermes already confirmed `name` on `profile` is at the latest revision for target `to`.
    func isConfirmedCurrent(profile: String, name: String, to: String?) -> Bool {
        Self.isConfirmedCurrent(profile: profile, name: name, to: to, in: saved)
    }

    private nonisolated static func isConfirmedCurrent(profile: String, name: String, to: String?, in saved: Saved) -> Bool {
        guard let held = saved.confirmedCurrent?[profile]?[name] else { return false }
        return held == (to ?? "")
    }

    /// True when `plugin` on `profile` should show as having an available update in plugin lists and detail pages.
    func showsUpdate(profile: String, plugin: PluginInfo) -> Bool {
        plugin.updateAvailable && !isConfirmedCurrent(profile: profile, name: plugin.name, to: plugin.newVersion)
    }

    /// Clears cached reminder entries for updated copies on profiles whose post-update list read failed, marking those
    /// profiles stale so the next check re-reads them live rather than leaving a pre-update badge stuck.
    func clearUpdatedUnread(account: String, targets: [PluginUpdateFlow.Target]) {
        guard !account.isEmpty, !targets.isEmpty else { return }
        use(account: account)
        var next = saved
        for target in targets {
            if var list = next.items[target.profile] {
                list.removeAll { $0.name == target.name }
                next.items[target.profile] = list.isEmpty ? nil : list
            }
            next.read[target.profile] = nil
        }
        guard next != saved else { return }
        store(next, account)
        show(next)
    }

    /// How long a bot's list stands before the launch check asks it again (PluginListCache's own keep).
    nonisolated static let keep: TimeInterval = 6 * 3600

    private(set) var saved = Saved()
    @ObservationIgnored private var account = ""
    @ObservationIgnored private var sweeps: [String: Int] = [:]
    @ObservationIgnored private var pendingSaves: [String: Saved] = [:]

    func beginSweep(_ account: String) { sweeps[account, default: 0] += 1 }

    func endSweep(_ account: String) {
        if let depth = sweeps[account], depth > 1 { sweeps[account] = depth - 1; return }
        sweeps[account] = nil
        if let value = pendingSaves.removeValue(forKey: account) { write(value, account) }
    }

    func flushPending() {
        let pending = pendingSaves
        pendingSaves.removeAll()
        for (account, value) in pending { write(value, account) }
    }
    @ObservationIgnored var defaults: UserDefaults = .standard
    @ObservationIgnored var now: () -> Date = Date.init

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ account: String) -> String { "plugins.updateReminder.\(account)" }

    /// The app's own add-ons, updated by the add-on sheet.
    nonisolated static let ownAddOns: Set<String> = [PushPolicy.pluginName, PushSetupOffer.browserPlugin, "dispatch-push", "dispatch-browser"]

    /// A plugin this reminder counts: Hermes says it has an update, and it isn't one of the app's add-ons.
    nonisolated static func counts(_ plugin: PluginInfo) -> Bool { plugin.updateAvailable && !ownAddOns.contains(plugin.name) }

    /// The signed-in account's reminder; "" (signed out) has none.
    func use(account: String) {
        guard account != self.account else { return }
        self.account = account
        #if DEBUG
        // UI tests (`-HQDebugResetAccounts YES`) start with nothing kept from the run before.
        if !account.isEmpty, defaults.bool(forKey: "HQDebugResetAccounts") { defaults.removeObject(forKey: key(account)) }
        #endif
        show(account.isEmpty ? Saved() : load(account))
    }

    private func load(_ account: String) -> Saved {
        if let pending = pendingSaves[account] { return pending }
        return defaults.data(forKey: key(account)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    private func store(_ value: Saved, _ account: String) {
        if sweeps[account] != nil { pendingSaves[account] = value; return }
        write(value, account)
    }

    private func write(_ value: Saved, _ account: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key(account)) }
    }

    /// One bot's list, just read: its plugins with an update take the place of what was kept for it.
    func report(account: String, profile: String, list: [PluginInfo]) {
        guard !account.isEmpty else { return }
        use(account: account)
        var next = saved
        if var confirmed = next.confirmedCurrent, var byPlugin = confirmed[profile] {
            let present = Set(list.map(\.name))
            byPlugin = byPlugin.filter { present.contains($0.key) }
            for plugin in list {
                guard let held = byPlugin[plugin.name] else { continue }
                if !plugin.updateAvailable || held != (plugin.newVersion ?? "") {
                    byPlugin[plugin.name] = nil
                }
            }
            confirmed[profile] = byPlugin.isEmpty ? nil : byPlugin
            next.confirmedCurrent = confirmed.isEmpty ? nil : confirmed
        }
        let items = list.filter {
            Self.counts($0) && !Self.isConfirmedCurrent(profile: profile, name: $0.name, to: $0.newVersion, in: next)
        }.map { Item(name: $0.name, from: $0.version, to: $0.newVersion) }
        next.items[profile] = items.isEmpty ? nil : items
        next.read[profile] = now().timeIntervalSince1970
        if var computer = next.computer {
            for plugin in list where !plugin.updateAvailable { computer[plugin.name] = nil }
            next.computer = computer.isEmpty ? nil : computer
        }
        store(next, account)
        show(next)
    }

    /// The bots there are now: one that's gone takes its updates with it.
    func keep(account: String, profiles: [String]) {
        guard !account.isEmpty, account == self.account else { return }
        var next = saved
        let known = Set(profiles)
        next.items = next.items.filter { known.contains($0.key) }
        next.read = next.read.filter { known.contains($0.key) }
        if var confirmed = next.confirmedCurrent {
            confirmed = confirmed.filter { known.contains($0.key) }
            next.confirmedCurrent = confirmed.isEmpty ? nil : confirmed
        }
        guard next != saved else { return }
        store(next, account)
        show(next)
    }

    /// The bot's list was read within `keep`.
    func isFresh(_ profile: String) -> Bool {
        guard let at = saved.read[profile] else { return false }
        let age = now().timeIntervalSince1970 - at
        return age >= 0 && age < Self.keep
    }

    /// Signing out of an account forgets its reminder.
    func signOut(account: String) {
        pendingSaves[account] = nil
        defaults.removeObject(forKey: key(account))
        if account == self.account { show(Saved()) }
    }

    // MARK: Automatic checks

    /// Account → true where automatic plugin-update checks after launch are turned off.
    nonisolated static let autoCheckOffKey = "plugins.updateCheck.autoOff"

    /// Whether this gateway checks for plugin updates automatically after launch (on by default).
    nonisolated static func isAutomatic(account: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let account, !account.isEmpty else { return true }
        return defaults.dictionary(forKey: autoCheckOffKey)?[account] as? Bool != true
    }

    nonisolated static func setAutomatic(_ on: Bool, account: String?, defaults: UserDefaults = .standard) {
        guard let account, !account.isEmpty else { return }
        var all = defaults.dictionary(forKey: autoCheckOffKey) ?? [:]
        all[account] = on ? nil : true
        defaults.set(all.isEmpty ? nil : all, forKey: autoCheckOffKey)
    }

    /// Settings footer for the automatic plugin update checks section.
    nonisolated static let autoCheckFooter = "Checks your bots for plugin updates after launch. Turn off on slow gateways to check only when you ask or open Plugins."

    private func show(_ value: Saved) {
        guard value != saved else { return }
        if saved.items == value.items, saved.computer == value.computer, saved.confirmedCurrent == value.confirmedCurrent {
            saved = value
            return
        }
        let before = names
        saved = value
        // The tab's count, More's Settings row and the Mac's gear follow the add-on reminder's notice.
        if names != before { NotificationCenter.default.post(name: AddOnReminder.didChange, object: nil) }
    }

    // MARK: Words

    /// The plugins with an update, each once (a plugin three bots have is one update), A to Z.
    var names: [String] {
        Array(Set(saved.items.flatMap { profile, list in
            list.filter { !needsComputer($0.name, to: $0.to) && !isConfirmedCurrent(profile: profile, name: $0.name, to: $0.to) }.map(\.name)
        })).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var count: Int { names.count }
    var badged: Bool { count > 0 }

    /// The row at the top of Settings.
    var title: String? {
        switch count {
        case 0: nil
        case 1: "Plugin Update Available"
        default: "\(count) Plugin Updates Available"
        }
    }

    /// Under the row: which ones.
    var footer: String? {
        // [tiles] Friendly names ("Web Clipper", "Proactivity (Beta)"), not folder slugs.
        let names = names.map(AddOnChanges.displayTitle)
        guard !names.isEmpty else { return nil }
        return names.count == 1 ? "\(names[0]) has a newer version." : "\(AddOnReminder.names(names)) have newer versions."
    }

    /// For VoiceOver on the tab and More's Settings row.
    var spoken: String? {
        switch count {
        case 0: nil
        case 1: "Plugin update available"
        default: "\(count) plugin updates available"
        }
    }

    /// Capabilities' Plugins row.
    var hubValue: String? {
        switch count {
        case 0: nil
        case 1: "1 Update"
        default: "\(count) Updates"
        }
    }
}

// MARK: - The sheet's words for a plugin update

nonisolated enum PluginUpdateWords {
    /// "web-clipper", "3 plugins".
    static func subject(_ names: [String]) -> String { names.count == 1 ? names[0] : "\(names.count) plugins" }

    static func asking(_ names: [String]) -> String {
        names.count == 1 ? "Update \(names[0])?" : "Update \(names.count) Plugins?"
    }

    static func why(_ names: [String]) -> String {
        names.count == 1 ? "A newer version of \(names[0]) is out for Hermes." : "Newer versions of \(names.count) plugins are out for Hermes."
    }

    static func headline(_ end: AddOnUpdate.End, _ names: [String]) -> String {
        switch end {
        case .on: names.count == 1 ? "\(names[0]) Is Updated" : names.isEmpty ? "Plugins Are Updated" : "\(names.count) Plugins Are Updated"
        case .upToDate: "Plugins Are Up to Date"
        case .notOut, .unreachable, .slow, .yours, .failed, .more: AddOnUpdate.headline(end, setUp: false)
        }
    }

    /// The line under the headline; nil where the add-on's own words fit (couldn't reach Hermes, a slow restart).
    static func line(_ end: AddOnUpdate.End, _ names: [String]) -> String? {
        switch end {
        case .on: names.count == 1 ? "Hermes has the newest \(names[0])." : "Hermes has the newest version of each."
        case .upToDate: "Every plugin on Hermes is at its newest version. Nothing to do."
        case .yours:
            "\(names.count == 1 ? "The update is" : "The updates are") installed. Now restart Hermes on its computer (hermes dashboard or hermes serve, and the gateway if it runs on its own). The app finishes once it’s back."
        case .notOut, .unreachable, .slow, .failed, .more: nil
        }
    }

    static func couldnt(_ names: [String]) -> String {
        names.count == 1 ? "Couldn’t Update \(DisplayName.title(names[0]))" : "Couldn’t Update \(names.count) Plugins"
    }

    static func stillBehind(_ names: [String]) -> String {
        names.count == 1 ? "\(DisplayName.title(names[0])) Still Needs Its Update" : "\(names.count) Plugins Still Need Their Update"
    }

    /// [update-consent-match] The add-on found the plugin's new version asking for more than the owner approved.
    static let changedSince = "The plugin changed after you approved it, so nothing changed. Try again to see what the new version asks for."
    static let scanBlocked = "Hermes’s security scan stopped the update, and nothing changed. Look at what it found on Hermes’s computer (hermes plugins update)."
    static let checking = "Checking the plugins"
    /// [plugin-update-run] The install step's line while the gateway is out of reach (the app was in the background).
    static let paused = "Paused. Carries on when Hermes is back in reach."
    static let awayTooLong = "Hermes stayed out of reach. Try again."

    /// Hermes's refusal for an update that adds Python packages: only `hermes plugins update` on its computer shows
    /// them for review, so nothing the app sends can apply it.
    static func isForComputer(_ message: String) -> Bool { message.contains("declares new Python dependencies") }

    /// The packages Hermes's refusal names: "… new Python dependencies (tzdata; platform_system == 'Windows'); run …".
    static func packages(in message: String) -> String {
        guard let open = message.range(of: "dependencies ("), let close = message.range(of: "); run", range: open.upperBound..<message.endIndex) else { return "" }
        return String(message[open.upperBound..<close.lowerBound])
    }

    /// Their names alone, for the sheet: "tzdata", "phone-harness" (no version pins or platform markers).
    static func packageNames(_ specs: [String]) -> [String] {
        var seen = Set<String>()
        return specs.flatMap { $0.components(separatedBy: ", ") }.compactMap { spec in
            let name = String(spec.trimmingCharacters(in: .whitespaces).prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." })
            return name.isEmpty || !seen.insert(name).inserted ? nil : name
        }
    }

    /// [plugin-ask-bot] Owner 2026-11-11, on "Run hermes plugins update homeassistant there" with a Try Again button:
    /// "Fix this." The ending hands the rest to the main bot instead: what the plugins add, and one button.
    static func needsBot(_ names: [String], packages: [String], bot: String) -> String {
        let one = names.count == 1
        let added = packageNames(packages)
        let what = added.isEmpty ? "Python packages" : "Python packages (\(AddOnReminder.names(added)))"
        return "\(AddOnReminder.names(names)) \(one ? "adds" : "add") \(what), which Hermes only installs when asked on its own computer. \(bot) can do that from its chat."
    }

    static func askBot(_ bot: String, count: Int) -> String { "Ask \(bot) to Update \(count == 1 ? "It" : "Them")" }

    static func addsPackages(_ names: [String]) -> String {
        names.count == 1 ? "\(DisplayName.title(names[0])) Adds Python Packages" : "\(names.count) Plugins Add Python Packages"
    }

    /// The request in the main bot's chat. `rows`: each plugin, what it adds, and the profiles that have it.
    static func botUpdatePrompt(_ rows: [(name: String, packages: String, profiles: [String])]) -> String {
        let app = AppIdentity.current.displayName
        let list = rows.map { row in
            "- \(row.name)\(row.packages.isEmpty ? "" : " (adds: \(row.packages))"), for \(row.profiles.count == 1 ? "the profile" : "the profiles") \(row.profiles.joined(separator: ", "))"
        }.joined(separator: "\n")
        return """
        This is from me, through \(app), the \(DeviceWord.name) app I'm chatting with you in; it connects to this Hermes's web dashboard. I asked it to update my Hermes plugins. Hermes refused \(rows.count == 1 ? "this one" : "these") from the app, because the new \(rows.count == 1 ? "version adds" : "versions add") Python packages, which it only installs when asked in a terminal:

        \(list)

        I've seen those packages in \(app) and I approve them. Please update \(rows.count == 1 ? "it" : "each one") with your terminal tools: hermes plugins update <name> for the default profile, hermes -p <profile> plugins update <name> for another. If the command stops to ask about the Python packages, answer yes for me (for example: yes | hermes plugins update <name>). If it still refuses without a terminal, tell me what it said and stop; don't get around it another way. Don't restart anything unless the command says a restart is needed, and then tell me first.

        When you're done, tell me in a sentence or two which ones updated.
        """
    }

    static func botUpdateTitle(_ names: [String]) -> String {
        "Update \(AddOnReminder.names(names)) on this Hermes."
    }

    static func needsComputer(_ names: [String]) -> String {
        let one = names.count == 1
        return "\(AddOnReminder.names(names)) \(one ? "adds" : "add") Python packages, which Hermes only lets you approve on its computer. Run hermes plugins update \(names[0]) there\(one ? "" : ", and the same for the \(names.count == 2 ? "other" : "others")")."
    }
    static let othersWentIn = "The other updates went in."

    /// The restart, asked of the main bot. `profiles`: the bots' profile ids, when not only the main one's.
    static func restartPrompt(_ names: [String], profiles: [String]) -> String {
        let app = AppIdentity.current.displayName
        let what = names.count == 1 ? "the plugin \(names[0])" : "these plugins: \(AddOnReminder.names(names))"
        let whose = profiles.contains { $0 != "default" } ? " (for the profiles \(profiles.joined(separator: ", ")))" : ""
        return """
        This is from me, through \(app), the \(DeviceWord.name) app I'm chatting with you in; it connects to this Hermes's web dashboard. \(app) has just updated \(what)\(whose) through Hermes's own plugin manager (plugins.manage), the same update hermes plugins update makes, so nothing is left to install.

        \(PushSetupOffer.restartStep)

        When you're done, tell me in a sentence what you did. \(app) checks the \(names.count == 1 ? "plugin" : "plugins") itself.
        """
    }

    static func restartTitle(_ names: [String]) -> String {
        "Restart Hermes so the updated \(names.count == 1 ? "plugin loads" : "plugins load")."
    }
}

// MARK: - Running the update

@MainActor final class PluginUpdateFlow {
    static let shared = PluginUpdateFlow()

    /// One bot's copy of one plugin (a plugin page's Update).
    struct Target: Hashable, Sendable {
        var profile: String
        var name: String
    }

    struct Item: Equatable, Sendable {
        var profile: String
        var bot: String
        var plugin: PluginInfo
    }

    /// The restart request that wasn't sent ([manual-restart]), kept for "Ask <bot> Instead", with what was updated.
    private struct Pending {
        var bot: Bot?
        var done: [Item]
        /// Copies Hermes confirmed were already at the latest revision (`unchanged: true`), so stale cadence flags don't fail verify.
        var unchanged: Set<Target> = []
        var failure: String?
        var failureTitle: String? = nil
        /// [plugin-ask-bot] The ending hands plugins to the main bot (`HandOff`), not "failed".
        var handsOn = false
    }

    /// [plugin-ask-bot] The plugins the main bot is asked to update from its chat, kept for the ending's button.
    struct HandOff {
        var bot: Bot
        var rows: [(name: String, packages: String, profiles: [String])]
    }
    private var handOff: HandOff?

    var handOffButton: String {
        PluginUpdateWords.askBot(handOff?.bot.name ?? "Hermes", count: handOff?.rows.count ?? 2)
    }

    /// The ending's button: the sheet closes, the main bot's chat opens with the request (sent at once when it's free).
    func askBotToFinish() {
        guard let handOff else { return }
        self.handOff = nil
        let update = AddOnUpdate.shared
        let names = handOff.rows.map(\.name)
        AppLog.note("plugins", "update: \(names.count) plugin(s) asked of the bot")
        Task { @MainActor in
            update.reset()
            do {
                try await MainBotRequest.queue(text: PluginUpdateWords.botUpdatePrompt(handOff.rows), title: PluginUpdateWords.botUpdateTitle(names),
                                               retryHint: "Try again from Settings.")
            } catch {
                AppLog.note("plugins", "update: bot request not queued")
                FailureAlert.present(title: "Couldn’t Ask \(handOff.bot.name)", reason: (error as? LocalizedError)?.errorDescription ?? "\(error)",
                                     from: MainTabController.current)
            }
        }
    }

    /// After an update went in (or a check found the lists changed): open plugin lists read theirs again.
    static let didChange = Notification.Name("plugins.updateFlow.didChange")

    private var running = false
    private var watch: Task<Void, Never>?
    private var watchToken: UUID?
    private var launchCheck: Task<Void, Never>?
    private var pending: Pending?
    private weak var pendingModel: AppModel?
    private var lastTarget: Target?

    /// A sign-out or switch: nothing pending for the old account (PushSetupOffer.reset closes the sheet).
    func reset() {
        cancelLaunchCheck()
        watch?.cancel(); watch = nil; watchToken = nil
        pending = nil
        running = false
    }

    /// Stops any launch-time plugin-update check currently waiting or running.
    func cancelLaunchCheck() {
        launchCheck?.cancel(); launchCheck = nil
    }

    // MARK: The quiet read after launch

    /// Once the roster is there, and the launch's own reads have had their turn: the bots whose plugin list wasn't
    /// read in the last six hours are asked, one at a time, unless automatic checks are off for this gateway.
    func afterLaunch(model: AppModel) {
        cancelLaunchCheck()
        guard let initialAccount = model.account?.id, !model.readOnlyGateway,
              PluginUpdateReminder.isAutomatic(account: initialAccount) else { return }
        launchCheck = Task { @MainActor [weak model] in
            await model?.waitForDiscoveryRoster()
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let model, model.botsLoaded, let account = model.account?.id, account == initialAccount,
                  let store = model.settingsHub.capabilitiesStore else { return }
            let profiles = model.bots.map(\.id)
            await Self.checkStale(account: account, profiles: profiles, store: store,
                                  reminder: PluginUpdateReminder.shared,
                                  isConnected: { [weak model] in model?.connection == .ready })
        }
    }

    /// Reads each stale bot's plugin list one at a time unless automatic checks are turned off, the gateway is
    /// read-only, or a plugin list read timed out (in which case the sweep stops early so slow backends aren't
    /// saturated). Returns how many profiles were queried.
    @discardableResult
    static func checkStale(account: String, profiles: [String], store: CapabilitiesStore,
                           reminder: PluginUpdateReminder, defaults: UserDefaults = .standard,
                           isConnected: () -> Bool = { true }) async -> Int {
        guard !account.isEmpty, !store.readOnlyGateway,
              PluginUpdateReminder.isAutomatic(account: account, defaults: defaults) else { return 0 }
        reminder.use(account: account)
        reminder.keep(account: account, profiles: profiles)
        guard !store.pluginListTimedOutRecently() else {
            AppLog.note("plugins", "update check: skipped after a recent plugin list timeout")
            return 0
        }
        let stale = profiles.filter { !reminder.isFresh($0) }
        guard !stale.isEmpty else { return 0 }
        AppLog.trace("plugins", "update check: reading \(stale.count) of \(profiles.count) bots' plugin lists")
        reminder.beginSweep(account)
        defer { reminder.endSweep(account) }
        var checked = 0
        for profile in stale {
            guard !Task.isCancelled, isConnected(),
                  PluginUpdateReminder.isAutomatic(account: account, defaults: defaults) else { return checked }
            if reminder.isFresh(profile) { continue }
            if store.pluginListTimedOutRecently() { return checked }
            checked += 1
            do {
                _ = try await store.plugins(profile)   // the store reports each list to the reminder
            } catch {
                if QueryRetry.timedOut(error) {
                    AppLog.note("plugins", "update check: stopped after timeout")
                    return checked
                }
            }
        }
        AppLog.note("plugins", "update check: \(reminder.count) plugin(s) with an update")
        return checked
    }

    // MARK: The update

    /// A tap on Settings' row (every plugin with an update, for every bot) or a plugin page's Update (`only`).
    /// `preferCached`: when opening from an already-known update row or plugin page, reuse fresh per-bot lists instead
    /// of blocking on re-reading every bot first. Explicit "Check for Plugin Updates" passes `false`.
    func run(model: AppModel, only target: Target? = nil, preferCached: Bool = false, from presenter: UIViewController?) {
        Task { @MainActor in await self.update(model: model, only: target, preferCached: preferCached, from: presenter) }
    }

    /// Try Again: the same update from the start, always checking Hermes fresh, in the same sheet.
    func retry(model: AppModel, from presenter: UIViewController?) {
        run(model: model, only: lastTarget, preferCached: false, from: presenter)
    }

    /// Reconstructs a lightweight `PluginInfo` from a fresh `PluginUpdateReminder.Item` when the full in-memory
    /// list isn't populated yet (e.g. immediately after a cold launch).
    nonisolated static func cachedPluginInfo(from item: PluginUpdateReminder.Item) -> PluginInfo {
        PluginInfo(name: item.name, key: item.name, version: item.from, description: "", source: "catalog",
                   enabled: true, hasDesktopHalf: false, servers: [], updateAvailable: true,
                   catalogVersion: nil, catalogSha: nil, schema: [], updateTarget: item.to)
    }

    /// Collects already-fresh plugin lists for `profiles` from in-memory `CapabilitiesStore.recentPluginLists` or
    /// fresh `PluginUpdateReminder` entries, returning both the lists found and the profiles that still need a live read.
    static func cachedLists(store: CapabilitiesStore, account: String?, profiles: [String], target: Target?,
                            reminder: PluginUpdateReminder) -> (lists: [String: [PluginInfo]], missing: [String]) {
        if let account, !account.isEmpty { reminder.use(account: account) }
        var lists: [String: [PluginInfo]] = [:]
        var missing: [String] = []
        for profile in profiles {
            if let recent = store.recentPlugins(profile) {
                lists[profile] = recent
            } else if reminder.isFresh(profile) {
                let items = (reminder.saved.items[profile] ?? []).map(Self.cachedPluginInfo(from:))
                if let target, !items.contains(where: { $0.name == target.name }) {
                    missing.append(profile)
                } else {
                    lists[profile] = items
                }
            } else {
                missing.append(profile)
            }
        }
        return (lists, missing)
    }

    private func update(model: AppModel, only target: Target?, preferCached: Bool, from presenter: UIViewController?) async {
        let update = AddOnUpdate.shared
        // A tap while an update (the add-on's too) is under way brings its sheet back.
        if update.busy || running {
            update.show(from: presenter)
            return
        }
        running = true
        defer { running = false }
        // Don't let an automatic background launch sweep compete with a user-initiated check/update.
        cancelLaunchCheck()
        lastTarget = target
        update.beginPlugins(model: model)
        guard let store = model.settingsHub.capabilitiesStore else {
            update.show(from: presenter)
            update.end(.unreachable)
            return
        }
        let names = Dictionary(model.bots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let profiles = target.map { [$0.profile] } ?? (model.bots.isEmpty ? ["default"] : model.bots.map(\.id))
        if target == nil, let account = model.account?.id, !model.bots.isEmpty {
            PluginUpdateReminder.shared.use(account: account)
            PluginUpdateReminder.shared.keep(account: account, profiles: profiles)
        }

        // If the gateway is momentarily connecting/reconnecting (e.g. just woke from background), wait briefly so
        // tapping Update Plugins doesn't immediately flash "Couldn't Reach Hermes".
        if Self.isConnecting(model.connection) {
            update.detail(.check, "Waiting for Hermes to connect…")
            update.show(from: presenter)
            await Self.waitForInitialConnection(model)
        }

        // If older runs recorded computer-only holds before hermes-hq-push supported automatic package updates (or
        // during a transient /status hiccup), clear them once the add-on confirms it can apply them.
        if let account = model.account?.id,
           model.connection == .ready,
           !(PluginUpdateReminder.shared.saved.computer ?? [:]).isEmpty,
           await PluginUpdateConsent.available(waitReady: { model.connection == .ready }) {
            PluginUpdateReminder.shared.clearNeedsComputer(account: account)
        }

        func itemsFrom(_ lists: [String: [PluginInfo]]) -> [Item] {
            profiles.flatMap { profile in
                (lists[profile] ?? []).filter {
                    guard PluginUpdateReminder.counts($0) else { return false }
                    // A plugin's own page tries it whatever was found before; an update of them all leaves out the ones
                    // Hermes sent to its computer or already confirmed unchanged at this target (until a newer version is out).
                    if let target { return $0.name == target.name }
                    return !PluginUpdateReminder.shared.needsComputer($0.name, to: $0.newVersion)
                        && !PluginUpdateReminder.shared.isConfirmedCurrent(profile: profile, name: $0.name, to: $0.newVersion)
                }
                    .map { Item(profile: profile, bot: names[profile] ?? profile, plugin: $0) }
            }
        }

        var lists: [String: [PluginInfo]] = [:]
        var toFetch = profiles
        if preferCached, model.connection == .ready {
            let cached = Self.cachedLists(store: store, account: model.account?.id, profiles: profiles, target: target,
                                          reminder: PluginUpdateReminder.shared)
            lists = cached.lists
            toFetch = cached.missing
            // Never claim "up to date" solely from cache: if nothing looks updatable, re-verify live.
            if toFetch.isEmpty, itemsFrom(lists).isEmpty {
                lists = [:]
                toFetch = profiles
            }
        }
        if !toFetch.isEmpty {
            if toFetch.count > 1 { update.detail(.check, "Checking \(toFetch.count) bots…") }
            update.show(from: presenter)
            let read = await Self.readListsWithErrors(store: store, profiles: toFetch, width: Self.foregroundListReadWidth) { done, total in
                guard total > 1 else { return }
                update.detail(.check, "Checking \(done) of \(total) bots…")
            }
            if read.unknownMethod {
                update.end(.failed(title: "Update Hermes First",
                                   reason: "This Hermes is too old to update plugins from your \(DeviceWord.name). Update Hermes on \(HostWord.updateTarget), then try again."))
                return
            }
            lists.merge(read.lists) { _, fresh in fresh }
            if lists.isEmpty {
                if let error = read.firstError {
                    AppLog.note("plugins", "update: list not read (\(CapabilitiesStore.detail(error)))")
                }
                update.end(.unreachable)
                return
            }
        }
        let items = itemsFrom(lists)
        guard !items.isEmpty else {
            AppLog.note("plugins", "update: nothing to update")
            update.show(from: presenter)
            update.end(.upToDate)
            NotificationCenter.default.post(name: Self.didChange, object: nil)
            return
        }
        let plugins = Self.distinct(items.map(\.plugin.name))
        let mainBot = PushSetupOffer.setupBot(model.bots)
        let several = model.bots.count > 1
        let cards = plugins.map { name -> AddOnUpdate.Changing in
            let copies = items.filter { $0.plugin.name == name }
            let rawFrom = copies.first?.plugin.version ?? ""
            let from = rawFrom.isEmpty ? nil : rawFrom
            let rawTo = copies.first?.plugin.newVersion
            let note = several ? "For " + AddOnReminder.names(copies.map(\.bot)) : nil
            let description = copies.first?.plugin.description
            if AddOnChanges.isHQPlugin(name) {
                let builtIn = AddOnChanges.builtInChanges(plugin: name, after: from, limit: 25)
                let bestTo = AddOnChanges.bestTargetVersion(liveNewest: AddOnChanges.newest(builtIn), fallbackTo: rawTo, plugin: name)
                return AddOnUpdate.Changing(
                    plugin: name,
                    title: AddOnChanges.displayTitle(for: name),
                    from: from,
                    to: bestTo,
                    lines: builtIn,
                    loading: true,
                    note: note,
                    fallback: AddOnChanges.fallbackSummary(plugin: name, from: from, to: bestTo, setUp: false, botsNote: note, description: description)
                )
            }
            return AddOnUpdate.Changing(
                plugin: name,
                title: DisplayName.title(name),
                from: from,
                to: rawTo,
                loading: false,
                note: note,
                fallback: description.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            )
        }
        let titles = plugins.map(AddOnChanges.displayTitle)   // [tiles] friendly names ("Web Clipper", "Proactivity (Beta)")
        update.foundPlugins(titles, why: PluginUpdateWords.why(titles), bot: mainBot?.name ?? "the main bot", installNote: nil, cards: cards)
        for name in plugins where AddOnChanges.isHQPlugin(name) {
            let copies = items.filter { $0.plugin.name == name }
            let rawFrom = copies.first?.plugin.version ?? ""
            update.loadPluginChanges(
                for: name,
                from: rawFrom.isEmpty ? nil : rawFrom,
                targetVersion: copies.first?.plugin.newVersion,
                description: copies.first?.plugin.description
            )
        }
        let go = await update.ask(presenting: update.shownSheet == nil ? presenter : nil)
        AppLog.note("plugins", go ? "update asked: \(items.count) cop\(items.count == 1 ? "y" : "ies") of \(plugins.count) plugin(s)" : "update declined")
        guard go else { return }
        update.work()
        update.step(.install, .active)

        // [plugin-update-run] The bots' copies go in two bots at a time, transient timeouts/disconnects retry once the
        // gateway is back, and any new capabilities, caution scan findings, or Python packages require explicit user
        // confirmation once per plugin before sending `accept_capabilities: true`, `force: true`, or `packages`.
        var outcomes = await install(items, store: store, model: model, several: several)
        let asking = outcomes.compactMap { outcome -> (Item, [String])? in
            if case .consent(let lines) = outcome.result { return (outcome.item, lines) } else { return nil }
        }
        var accepted = Set<String>()
        // [update-consent-match] What the owner was shown for each plugin: the add-on (0.9.58+) says yes to Hermes's
        // own question only when Hermes asks about exactly this, and fails closed if anything changed.
        var acceptedLines: [String: [String]] = [:]
        for name in Self.distinct(asking.map(\.0.plugin.name)) {
            let lines = asking.first { $0.0.plugin.name == name }?.1 ?? []
            if await Self.consent(name, bot: nil, lines: lines) { accepted.insert(name); acceptedLines[name] = lines }
        }
        let again = asking.map(\.0).filter { accepted.contains($0.plugin.name) }
        if !again.isEmpty {
            let second = await install(again, accept: accepted, store: store, model: model, several: several)
            outcomes = outcomes.filter { !again.contains($0.item) } + second
        }
        // [plugin-consent] Caution scan findings require explicit review before retrying with `findings` / `force`.
        let cautions = outcomes.compactMap { outcome -> (Item, [String], [PluginScanFinding])? in
            if case .caution(let findings, let found) = outcome.result { return (outcome.item, findings, found) } else { return nil }
        }
        var forced = Set<String>()
        var approvedFindings: [String: [PluginScanFinding]] = [:]
        for name in Self.distinct(cautions.map(\.0.plugin.name)) {
            guard let shown = cautions.first(where: { $0.0.plugin.name == name }) else { continue }
            if await Self.cautionConsent(name, findings: shown.1) { forced.insert(name); approvedFindings[name] = shown.2 }
        }
        let forcedItems = cautions.map(\.0).filter { forced.contains($0.plugin.name) }
        var support = PluginUpdateConsent.Support()
        if !forcedItems.isEmpty, await Self.linkReady(model) {
            support = await PluginUpdateConsent.support(waitReady: { await Self.linkReady(model) })
        }
        if !forcedItems.isEmpty, support.checked {
            // [update-consent-match] Not blindly forced: the add-on checks that the scan finds just what the owner was
            // shown and fails closed on any mismatch. A copy that also adds Python packages comes back as `.computer`
            // and is confirmed interactively below.
            for (index, item) in forcedItems.enumerated() {
                guard await Self.linkReady(model) else {
                    if let at = outcomes.firstIndex(where: { $0.item == item }) { outcomes[at].result = .failed(PluginUpdateWords.awayTooLong) }
                    continue
                }
                let name = item.plugin.name
                let display = AddOnChanges.displayTitle(for: name)
                update.detail(.install, AddOnUpdate.installing(several ? "\(display) for \(item.bot)" : display, index + 1, of: forcedItems.count))
                let applied = await PluginUpdateConsent.applyOutcome(
                    profile: item.profile,
                    name: name,
                    approved: .init(
                        findings: approvedFindings[name] ?? [],
                        capabilities: acceptedLines[name],
                        acceptCapabilities: accepted.contains(name),
                        force: forced.contains(name)
                    ),
                    waitReady: { await Self.linkReady(model) }
                )
                store.invalidatePluginListFlight(item.profile)
                store.pluginLists.forget(account: store.client.account, profile: item.profile)
                if let at = outcomes.firstIndex(where: { $0.item == item }) {
                    outcomes[at].result = applied.result
                    outcomes[at].unchanged = applied.unchanged
                }
            }
        } else if !forcedItems.isEmpty {
            // An older add-on (or none): Hermes's own update, forced only for the plugins whose cautions the owner approved.
            let third = await install(forcedItems, accept: accepted, force: forced, store: store, model: model, several: several)
            outcomes = outcomes.filter { !forcedItems.contains($0.item) } + third
        }
        let held = outcomes.compactMap { outcome -> (Item, String)? in
            if case .computer(let packages) = outcome.result { return (outcome.item, packages) } else { return nil }
        }
        if !held.isEmpty, await Self.linkReady(model),
           await PluginUpdateConsent.available(waitReady: { await Self.linkReady(model) }) {
            var approved = Set<String>()
            var approvedPackages: [String: String] = [:]
            for name in Self.distinct(held.map(\.0.plugin.name)) {
                let packages = held.first { $0.0.plugin.name == name }?.1 ?? ""
                if await Self.packagesConsent(name, packages: packages) {
                    approved.insert(name)
                    approvedPackages[name] = packages
                }
            }
            for (index, (item, _)) in held.enumerated() {
                let name = item.plugin.name
                let display = AddOnChanges.displayTitle(for: name)
                var appliedResult = CopyResult.declined
                var appliedUnchanged = false
                if approved.contains(name) {
                    if await Self.linkReady(model) {
                        update.detail(.install, AddOnUpdate.installing("\(several ? "\(display) for \(item.bot)" : display), with its packages", index + 1, of: held.count))
                        let outcome = await PluginUpdateConsent.applyOutcome(
                            profile: item.profile,
                            name: name,
                            approved: .init(
                                packages: approvedPackages[name],
                                findings: approvedFindings[name],
                                capabilities: acceptedLines[name],
                                acceptCapabilities: accepted.contains(name),
                                force: forced.contains(name)
                            ),
                            waitReady: { await Self.linkReady(model) }
                        )
                        appliedResult = outcome.result
                        appliedUnchanged = outcome.unchanged
                        store.invalidatePluginListFlight(item.profile)
                        store.pluginLists.forget(account: store.client.account, profile: item.profile)
                    } else {
                        appliedResult = .failed(PluginUpdateWords.awayTooLong)
                    }
                }
                if let at = outcomes.firstIndex(where: { $0.item == item }) {
                    outcomes[at].result = appliedResult
                    outcomes[at].unchanged = appliedUnchanged
                }
            }
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        let doneOutcomes = outcomes.filter { $0.result == .done || $0.result == .doneNeedsRestart }
        let done = doneOutcomes.map(\.item)
        let unchangedTargets = Set(doneOutcomes.filter(\.unchanged).map { Target(profile: $0.item.profile, name: $0.item.plugin.name) })
        let restart = outcomes.contains { $0.result == .doneNeedsRestart }
        let tally = Tally(outcomes, plugins: plugins)
        // Clear stale computer-only holds for updated plugins; suppress stale cadence targets Hermes confirmed
        // unchanged; record holds only for plugins genuinely stuck on computer.
        if let account = model.account?.id {
            if !done.isEmpty {
                PluginUpdateReminder.shared.clearNeedsComputer(account: account, names: Self.distinct(done.map(\.plugin.name)))
            }
            let unchangedEntries = doneOutcomes.filter(\.unchanged).map {
                (profile: $0.item.profile, name: $0.item.plugin.name, to: $0.item.plugin.newVersion)
            }
            if !unchangedEntries.isEmpty {
                PluginUpdateReminder.shared.noteConfirmedCurrent(account: account, entries: unchangedEntries)
            }
            for name in tally.computer {
                PluginUpdateReminder.shared.noteNeedsComputer(account: account, name: name, to: items.first { $0.plugin.name == name }?.plugin.newVersion)
            }
        }
        AppLog.note("plugins", "update: \(done.count) of \(items.count) copies installed; \(tally.updated.count) of \(plugins.count) plugin(s) whole, \(tally.computer.count) for Hermes's computer, \(tally.failed.count) failed, \(tally.declined.count) declined, restart \(restart ? "needed" : "not needed")")
        // [plugin-ask-bot] What only Hermes's computer can approve is the main bot's to do, on the owner's tap.
        handOff = nil
        var handsOn = false
        var title = tally.title, reason = tally.reason
        if !tally.computer.isEmpty, let mainBot {
            handsOn = true
            handOff = HandOff(bot: mainBot, rows: tally.computer.map { name in
                (name, tally.packages[name] ?? "", Self.distinct(items.filter { $0.plugin.name == name }.map(\.profile)))
            })
            if tally.updated.isEmpty { title = PluginUpdateWords.addsPackages(tally.computer) }
            var parts = [PluginUpdateWords.needsBot(tally.computer, packages: tally.computer.compactMap { tally.packages[$0] }, bot: mainBot.name)]
            if let first = tally.firstFailure { parts.append("\(AddOnReminder.names(tally.failed)): \(first)") }
            reason = parts.joined(separator: " ")
        }
        guard !done.isEmpty else {
            // Nothing went in: said why, or (every one turned down at its question) nothing more to say.
            if let reason { update.end(handsOn ? .more(title: title, reason: reason) : .failed(title: title, reason: reason)) } else { update.reset() }
            return
        }
        let failure: String? = reason == nil ? nil : title
        let leftover = reason
        update.step(.install, .done)
        guard restart else {
            update.step(.restart, .skipped, detail: AddOnUpdate.notNeeded)
            update.step(.verify, .active, detail: PluginUpdateWords.checking)
            await finish(done: done, unchanged: unchangedTargets, failureTitle: failure, failure: leftover, handsOn: handsOn, bot: mainBot?.name, store: store, model: model)
            return
        }
        let waiting = Pending(bot: mainBot, done: done, unchanged: unchangedTargets, failure: leftover, failureTitle: failure, handsOn: handsOn)
        let dropStart = model.connectionDropGeneration
        // [manual-restart] The owner restarts Hermes themselves (or there is no main bot to ask): the sheet says what's left.
        guard !update.byHand, let mainBot else {
            leaveRestart(waiting, model: model, dropStart: dropStart)
            return
        }
        update.step(.restart, .active, detail: AddOnUpdate.botRestarts(mainBot.name))
        guard await ask(bot: mainBot, done: done) else { return }
        watchForRestart(waiting, model: model, dropStart: dropStart)
    }

    /// Installed, and the restart is the owner's: the sheet ends on "Restart Hermes to Finish" and the app watches.
    private func leaveRestart(_ waiting: Pending, model: AppModel, dropStart: UInt64) {
        let update = AddOnUpdate.shared
        AppLog.note("plugins", "update: restart left to the owner")
        pending = waiting
        pendingModel = model
        update.step(.restart, .active, detail: AddOnUpdate.youRestart)
        update.end(.yours)
        update.show(from: nil)
        watchForRestart(waiting, model: model, dropStart: dropStart, byHand: true, deadline: Date().addingTimeInterval(PushSetupOffer.byHandWatch))
    }

    /// "Ask <bot> Instead": the kept request goes to the main bot's chat, and the watch starts over as the bot's.
    func askBotInstead() {
        guard let waiting = pending, let bot = waiting.bot else { return }
        pending = nil
        let update = AddOnUpdate.shared
        AppLog.note("plugins", "update: restart asked of the bot instead")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let dropStart = self.pendingModel?.connectionDropGeneration ?? 0
            update.work()
            update.step(.restart, .active, detail: AddOnUpdate.botRestarts(bot.name))
            guard await self.ask(bot: bot, done: waiting.done) else { return }
            self.watchForRestart(waiting, model: self.pendingModel, dropStart: dropStart)
        }
    }

    /// Queues the restart request in the main bot's chat with the sheet kept over it; a failure ends the sheet in words.
    private func ask(bot: Bot, done: [Item]) async -> Bool {
        let update = AddOnUpdate.shared
        let names = Self.distinct(done.map(\.plugin.name))
        do {
            try await MainBotRequest.queue(text: PluginUpdateWords.restartPrompt(names, profiles: Self.distinct(done.map(\.profile))),
                                           title: PluginUpdateWords.restartTitle(names), retryHint: "Try again from Settings.",
                                           keeping: update.shownSheet)
        } catch {
            AppLog.note("plugins", "update: restart request not queued")
            update.end(.failed(title: "Couldn’t Ask \(bot.name)", reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"))
            update.show(from: nil)
            return false
        }
        update.show(from: nil)
        return true
    }

    /// Hermes restarting is seen as the connection dropping and coming back with the lists readable again (as the
    /// add-on's watch sees a restart that only other bots' copies needed). Tracking `connectionDropGeneration` ensures
    /// even sub-second restarts or background reconnects are never missed between polling ticks.
    private func watchForRestart(_ waiting: Pending, model: AppModel?, dropStart: UInt64, byHand: Bool = false,
                                 deadline: Date = Date().addingTimeInterval(15 * 60)) {
        watch?.cancel()
        let update = AddOnUpdate.shared, token = UUID()
        watchToken = token
        update.watch(true)
        let botName = waiting.bot?.name
        watch = Task { @MainActor [weak self, weak model] in
            defer { if self?.watchToken == token { update.watch(false) } }
            let began = Date()
            let fastUntil = began.addingTimeInterval(4 * 60)
            var dropped = false, toldSlow = false
            while Date() < deadline, !Task.isCancelled {
                for _ in 0..<PushSetupOffer.watchTicks(since: began) {
                    try? await Task.sleep(for: .milliseconds(500))
                    if let model, model.connection != .ready || model.connectionDropGeneration != dropStart { dropped = true }
                }
                guard !Task.isCancelled else { return }
                if Date() >= fastUntil, !toldSlow, update.phase == .working {
                    toldSlow = true
                    update.end(.slow)
                }
                guard dropped, let model, model.connection == .ready, let store = model.settingsHub.capabilitiesStore,
                      (try? await store.plugins(waiting.done[0].profile)) != nil else { continue }
                guard !Task.isCancelled else { return }
                AppLog.note("plugins", "update: Hermes is back after the restart")
                self?.pending = nil
                update.complete([.install, .restart])
                update.work()
                update.step(.verify, .active, detail: PluginUpdateWords.checking)
                await self?.finish(done: waiting.done, unchanged: waiting.unchanged, failureTitle: waiting.failureTitle,
                                   failure: waiting.failure, handsOn: waiting.handsOn, bot: botName, store: store, model: model)
                return
            }
            guard !Task.isCancelled else { return }
            self?.pending = nil
            AppLog.note("plugins", "update: no restart seen in time")
            let title = "Hermes Hasn’t Restarted Yet"
            let reason = byHand || botName == nil
                ? "The update is installed, and loads once Hermes restarts. Restart it on its computer."
                : "The update is installed, and loads once Hermes restarts. Check \(botName ?? "")’s chat, or restart it on its computer."
            let shown = update.shownSheet != nil
            update.end(.failed(title: title, reason: reason))
            if !shown { FailureAlert.present(title: title, reason: reason, from: MainTabController.current, whole: true) }
        }
    }

    /// Re-reads updated profiles, retries once on post-restart lag (for both still-behind and unreadable profiles),
    /// runs one quiet recovery attempt when needed, and reconciles `PluginUpdateReminder` so copies Hermes confirmed
    /// unchanged never leave a stuck update badge behind. Returns any copies still behind.
    static func verifyUpdated(
        done: [Item],
        unchanged: Set<Target>,
        store: CapabilitiesStore,
        reminder: PluginUpdateReminder = .shared,
        account: String? = nil,
        settleDelay: Duration = .seconds(2),
        waitReady: @escaping () async -> Bool = { true }
    ) async -> [Item] {
        let accountId = account ?? store.client.account.id
        var knownUnchanged = unchanged
        var lists = await Self.readLists(store: store, profiles: Self.distinct(done.map(\.profile)), concurrent: true)
        func stillBehind(in lists: [String: [PluginInfo]]) -> [Item] {
            done.filter { item in
                guard !knownUnchanged.contains(Target(profile: item.profile, name: item.plugin.name)) else { return false }
                guard let list = lists[item.profile] else { return false }   // not read: no claim on a guess
                return list.first { $0.name == item.plugin.name }?.updateAvailable ?? true
            }
        }
        var behind = stillBehind(in: lists)
        let unread = Self.distinct(done.map(\.profile)).filter { lists[$0] == nil }
        if !behind.isEmpty || !unread.isEmpty {
            // Post-restart settle: wait briefly and re-read profiles still reporting an update or unreadable.
            if settleDelay > .zero { try? await Task.sleep(for: settleDelay) }
            let profilesToRecheck = Self.distinct(behind.map(\.profile) + unread)
            for profile in profilesToRecheck {
                store.invalidatePluginListFlight(profile)
                store.pluginLists.forget(account: store.client.account, profile: profile)
            }
            let refreshed = await Self.readLists(store: store, profiles: profilesToRecheck, concurrent: true)
            lists.merge(refreshed) { _, fresh in fresh }
            behind = stillBehind(in: lists)
        }
        if !behind.isEmpty {
            // One quiet recovery attempt for any copy that didn't stick on the first pass (never forces consent/caution).
            for item in behind {
                let recovered = await Self.updateOneOutcome(item, accept: false, force: false, store: store, attempts: 2,
                                                            waitReady: waitReady)
                if recovered.unchanged { knownUnchanged.insert(Target(profile: item.profile, name: item.plugin.name)) }
            }
            let profilesToRecheck = Self.distinct(behind.map(\.profile))
            let refreshed = await Self.readLists(store: store, profiles: profilesToRecheck, concurrent: true)
            lists.merge(refreshed) { _, fresh in fresh }
            behind = stillBehind(in: lists)
        }
        if !accountId.isEmpty {
            var staleConfirmed: [(profile: String, name: String, to: String?)] = []
            var unreadUpdated: [Target] = []
            for item in done {
                let target = Target(profile: item.profile, name: item.plugin.name)
                if let list = lists[item.profile] {
                    if knownUnchanged.contains(target),
                       let fresh = list.first(where: { $0.name == item.plugin.name }),
                       fresh.updateAvailable {
                        staleConfirmed.append((item.profile, item.plugin.name, fresh.newVersion ?? item.plugin.newVersion))
                    }
                } else if knownUnchanged.contains(target) {
                    staleConfirmed.append((item.profile, item.plugin.name, item.plugin.newVersion))
                } else {
                    unreadUpdated.append(target)
                }
            }
            if !staleConfirmed.isEmpty {
                reminder.noteConfirmedCurrent(account: accountId, entries: staleConfirmed)
            }
            if !unreadUpdated.isEmpty {
                reminder.clearUpdatedUnread(account: accountId, targets: unreadUpdated)
            }
        }
        return behind
    }

    /// "Check it's on": each updated copy's list is read again. Retries once on post-restart lag and ignores copies
    /// Hermes already confirmed were unchanged so stale cadence markers never cause a false failure.
    private func finish(done: [Item], unchanged: Set<Target>, failureTitle: String?, failure: String?,
                        handsOn: Bool = false, bot: String?, store: CapabilitiesStore, model: AppModel?) async {
        let update = AddOnUpdate.shared
        if let model { _ = await Self.linkReady(model) }
        let behind = await Self.verifyUpdated(
            done: done,
            unchanged: unchanged,
            store: store,
            account: model?.account?.id ?? store.client.account.id,
            waitReady: { if let model { await Self.linkReady(model) } else { true } }
        )
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        if !behind.isEmpty {
            AppLog.note("plugins", "update: \(behind.count) cop\(behind.count == 1 ? "y" : "ies") still behind")
            let ask = bot.map { ", or ask \($0) in its chat" } ?? ""
            update.end(.failed(title: PluginUpdateWords.stillBehind(Self.distinct(behind.map(\.plugin.name))),
                               reason: "Hermes still lists an update for \(behind.count == 1 ? "it" : "them"). Try again\(ask)."))
            return
        }
        if let failure {
            update.step(.verify, .done)
            let title = failureTitle ?? "Some Updates Didn’t Go In"
            update.end(handsOn ? .more(title: title, reason: failure) : .failed(title: title, reason: failure))
            return
        }
        update.step(.verify, .done)
        update.end(.on(version: nil))
    }

    // MARK: Installing ([plugin-update-run])

    /// How one copy's update went.
    enum CopyResult: Equatable, Sendable {
        case done, doneNeedsRestart
        /// The new version does more than the installed one (its lines): applied only on the owner's word.
        case consent([String])
        /// [plugin-consent] Hermes's security scan said "caution" (what it found, a line each, and as Hermes reported
        /// it for the add-on to check again: [update-consent-match]): applied only on the owner's word.
        case caution([String], found: [PluginScanFinding] = [])
        /// The owner said no to that question.
        case declined
        /// Hermes only lets this update be approved on its computer (it adds Python packages: `packages`, as Hermes
        /// names them).
        case computer(packages: String)
        case failed(String)
    }

    struct Outcome: Equatable, Sendable {
        var item: Item
        var result: CopyResult
        var unchanged: Bool = false
    }

    /// What a whole run came to, by plugin: a plugin is updated when every copy of it went in.
    struct Tally: Equatable {
        var total: Int
        var updated: [String] = []
        var computer: [String] = []
        var declined: [String] = []
        var failed: [String] = []
        var firstFailure: String?
        /// Plugin → the Python packages its update adds, as Hermes named them.
        var packages: [String: String] = [:]

        init(_ outcomes: [Outcome], plugins: [String]) {
            total = plugins.count
            for name in plugins {
                let results = outcomes.filter { $0.item.plugin.name == name }.map(\.result)
                if let added = results.compactMap({ result -> String? in if case .computer(let packages) = result { packages } else { nil } }).first {
                    computer.append(name)
                    packages[name] = added
                }
                else if let reason = results.compactMap({ result -> String? in if case .failed(let reason) = result { reason } else { nil } }).first {
                    failed.append(name)
                    if firstFailure == nil { firstFailure = reason }
                }
                else if results.contains(where: { result in
                    switch result {
                    case .consent, .caution, .declined: true
                    default: false
                    }
                }) { declined.append(name) }
                else if !results.isEmpty { updated.append(name) }
            }
        }

        /// "Updated 3 of 5 Plugins", or "Couldn't Update …" when none went in whole.
        var title: String {
            updated.isEmpty ? PluginUpdateWords.couldnt(computer + failed + declined) : "Updated \(updated.count) of \(total) Plugins"
        }

        /// Why the rest didn't; nil when nothing failed (all updated, or only turned down at the question).
        var reason: String? {
            var parts: [String] = []
            if !computer.isEmpty { parts.append(PluginUpdateWords.needsComputer(computer)) }
            if let firstFailure {
                parts.append(failed.count == 1 && computer.isEmpty && updated.isEmpty ? firstFailure : "\(AddOnReminder.names(failed)): \(firstFailure)")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
    }

    /// How many bots' copies go in at once: bounded at 2 to avoid saturating Hermes's Python security scanner and
    /// gateway reload control socket during heavy multi-bot updates (a bot's own copies still run serially).
    static let installWidth = 2
    /// How many bots' plugin lists are read at once during an explicit foreground check or post-install verification
    /// (leaves half of Hermes's 8-worker RPC pool free for chats).
    static let foregroundListReadWidth = 4
    private var installed = 0
    private var installTotal = 0
    /// Plugins Hermes sent to its computer for one bot: the other bots' copies get the same answer without asking.
    private var computerOnly: [String: String] = [:]

    private func install(_ items: [Item], accept: Set<String> = [], force: Set<String> = [], store: CapabilitiesStore, model: AppModel, several: Bool) async -> [Outcome] {
        installed = 0
        installTotal = items.count
        computerOnly = [:]
        if let first = items.first {
            let title = AddOnChanges.displayTitle(for: first.plugin.name)
            AddOnUpdate.shared.detail(.install, AddOnUpdate.installing(several ? "\(title) for \(first.bot)" : title, 1, of: items.count))
        }
        var byBot: [[Item]] = []
        for profile in Self.distinct(items.map(\.profile)) { byBot.append(items.filter { $0.profile == profile }) }
        var out: [Outcome] = []
        await withChildTasks(of: [Outcome].self) { group in
            var queue = byBot.makeIterator()
            for _ in 0..<Self.installWidth {
                guard let next = queue.next() else { break }
                group.addTask { await self.install(bot: next, accept: accept, force: force, store: store, model: model, several: several) }
            }
            while let results = await group.next() {
                out += results
                if let next = queue.next() { group.addTask { await self.install(bot: next, accept: accept, force: force, store: store, model: model, several: several) } }
            }
        }
        // In the order asked, whatever order the bots finished in.
        return items.compactMap { item in out.first { $0.item == item } }
    }

    private func install(bot items: [Item], accept: Set<String>, force: Set<String>, store: CapabilitiesStore, model: AppModel, several: Bool) async -> [Outcome] {
        var out: [Outcome] = []
        for item in items {
            let name = item.plugin.name
            let title = AddOnChanges.displayTitle(for: name)
            AddOnUpdate.shared.detail(.install, AddOnUpdate.installing(several ? "\(title) for \(item.bot)" : title, min(installed + 1, installTotal), of: installTotal))
            let outcome: Outcome
            if let packages = computerOnly[name] {
                outcome = Outcome(item: item, result: .computer(packages: packages))
            } else {
                outcome = await Self.updateOneOutcome(item, accept: accept.contains(name), force: force.contains(name), store: store, waitReady: { await Self.linkReady(model) })
            }
            if case .computer(let packages) = outcome.result { computerOnly[name] = packages }
            installed += 1
            out.append(outcome)
        }
        return out
    }

    /// True when Hermes refused an update only because another process (or a just-timed-out call) still holds that
    /// plugin's update lock.
    nonisolated static func isUpdateLockBusy(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("already being updated by another hermes process") || lower.contains("plugin update busy")
    }

    /// True when Hermes reported a transient upstream network/git flake (e.g. GitHub 502/503, connection reset, DNS
    /// hiccup, early EOF, rate limit) that succeeds on retry, rather than a permanent refusal.
    nonisolated static func isTransientServerError(_ message: String) -> Bool {
        guard !PluginUpdateWords.isForComputer(message) else { return false }
        let lower = message.lowercased()
        if isUpdateLockBusy(lower) { return true }
        let markers = [
            "timed out", "timeout", "connection reset", "connection refused", "connection closed",
            "broken pipe", "could not resolve host", "temporary failure in name resolution",
            "unable to access", "remote end hung up", "empty reply from server",
            "early eof", "rpc failed", "http 502", "http 503", "http 504",
            "502 bad gateway", "503 service", "504 gateway", "temporarily unavailable",
            "rate limit", "http 429", "429 too many requests",
            "tls handshake", "ssl error", "ssl_error", "ssl connect",
            "eof occurred in violation of protocol", "unexpected eof",
        ]
        return markers.contains { lower.contains($0) }
    }

    /// True when an error from `plugins.manage update` is transient (timeout, dropped socket, offline/not-sent except
    /// auth rejections, update lock contention, or upstream git/network flake) rather than a permanent refusal.
    nonisolated static func isRetryableUpdateError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let rpc = error as? RPCError {
            if rpc.isTimeout || rpc.isConnectionLost { return true }
            if rpc.isNotConnected { return rpc.notSentBecause?.isRejection != true }
            return isTransientServerError(rpc.message)
        }
        if let failure = error as? GatewayFailure { return !failure.isRejection }
        return true
    }

    /// One copy's update. A call the connection dropped under, that timed out while Hermes was busy, that hit a
    /// temporary plugin lock, or that hit a transient git/network flake is retried once the gateway is back:
    /// `plugins.manage update` is idempotent and answers `unchanged` if the earlier attempt landed.
    static func updateOne(_ item: Item, accept: Bool = false, force: Bool = false, store: CapabilitiesStore,
                          attempts: Int = 4, retryDelay: Duration = .seconds(2),
                          waitReady: () async -> Bool = { true }) async -> CopyResult {
        await updateOneOutcome(item, accept: accept, force: force, store: store, attempts: attempts, retryDelay: retryDelay, waitReady: waitReady).result
    }

    static func updateOneOutcome(_ item: Item, accept: Bool = false, force: Bool = false, store: CapabilitiesStore,
                                 attempts: Int = 4, retryDelay: Duration = .seconds(2),
                                 waitReady: () async -> Bool = { true }) async -> Outcome {
        let name = item.plugin.name
        var lastError = ""
        for attempt in 0..<max(1, attempts) {
            guard await waitReady() else { return Outcome(item: item, result: .failed(PluginUpdateWords.awayTooLong)) }
            do {
                let result = try await store.plugin(.update(name: name, accept: accept, force: force), profile: item.profile)
                if result.consentRequired {
                    if !accept { return Outcome(item: item, result: .consent(result.deltaLines)) }
                    return Outcome(item: item, result: .failed("Hermes didn’t apply the update."))
                }
                if result.scanBlocked {
                    return Outcome(item: item, result: result.scanVerdict == "caution" && !force ? .caution(result.scanFindings, found: result.scanFound) : .failed(PluginUpdateWords.scanBlocked))
                }
                guard result.ok else { return Outcome(item: item, result: .failed("Hermes didn’t apply the update.")) }
                return Outcome(item: item, result: result.needsRestart ? .doneNeedsRestart : .done, unchanged: result.unchanged)
            } catch {
                if !Self.isRetryableUpdateError(error) {
                    if let refusal = error as? RPCError {
                        AppLog.note("plugins", "update: \(name) refused (\(refusal.message))")
                        if PluginUpdateWords.isForComputer(refusal.message) {
                            return Outcome(item: item, result: .computer(packages: PluginUpdateWords.packages(in: refusal.message)))
                        }
                    }
                    return Outcome(item: item, result: .failed(McpEntryMask.phone.text(CapabilitiesStore.detail(error))))
                }
                lastError = McpEntryMask.phone.text(CapabilitiesStore.detail(error))
                AppLog.note("plugins", "update: \(name) transient failure (\(lastError)), try \(attempt + 1) of \(attempts)")
                if attempt + 1 < attempts {
                    let isLockOrTimeout = (error as? RPCError).map { $0.isTimeout || Self.isUpdateLockBusy($0.message) } ?? false
                    try? await Task.sleep(for: isLockOrTimeout ? retryDelay * 2 : retryDelay)
                }
            }
        }
        return Outcome(item: item, result: .failed(lastError))
    }

    private nonisolated static func isConnecting(_ state: ConnectionState) -> Bool {
        switch state {
        case .connecting, .reconnecting: true
        default: false
        }
    }

    /// Brief wait while the gateway finishes an in-progress initial connect/reconnect (up to 8 s) before checking.
    private static func waitForInitialConnection(_ model: AppModel) async {
        for _ in 0..<32 where Self.isConnecting(model.connection) {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Waits for the gateway's connection (up to ten minutes awake; time in the background doesn't count, the app
    /// isn't running then), saying so in the sheet. False when it never came back.
    private static func linkReady(_ model: AppModel) async -> Bool {
        guard model.connection != .ready else { return true }
        let update = AddOnUpdate.shared
        let before = update.steps.first { $0.id == .install }?.detail
        update.detail(.install, PluginUpdateWords.paused)
        for _ in 0..<1200 where model.connection != .ready { try? await Task.sleep(for: .milliseconds(500)) }
        guard model.connection == .ready else { return false }
        update.detail(.install, before)
        return true
    }

    // MARK: Pieces

    struct ListReadBatch {
        var lists: [String: [PluginInfo]] = [:]
        var firstError: Error? = nil
        var unknownMethod = false
    }

    private struct ListReadOne: Sendable {
        var profile: String
        var list: [PluginInfo]?
        var error: (any Error)?
    }

    /// Reads the requested bots' plugin lists with bounded concurrency (`width`), retrying transient errors once per
    /// profile, and returns any errors encountered. Stops early if Hermes reports `plugins.manage` is unknown.
    static func readListsWithErrors(store: CapabilitiesStore, profiles: [String],
                                    width: Int = foregroundListReadWidth,
                                    progress: (@MainActor (Int, Int) -> Void)? = nil) async -> ListReadBatch {
        guard !profiles.isEmpty else { return ListReadBatch() }
        let concurrent = width > 1
        var batch = ListReadBatch()
        let total = profiles.count
        var done = 0
        await withChildTasks(of: ListReadOne.self) { group in
            var queue = profiles.makeIterator()
            func enqueue() -> Bool {
                guard let id = queue.next() else { return false }
                group.addTask {
                    var lastError: (any Error)?
                    for attempt in 0..<2 {
                        do {
                            let list = try await store.plugins(id, concurrent: concurrent)
                            return ListReadOne(profile: id, list: list, error: nil)
                        } catch {
                            lastError = error
                            if CapabilitiesStore.isUnknownMethod(error) || !Self.isRetryableUpdateError(error) || attempt == 1 || Task.isCancelled {
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(1500))
                        }
                    }
                    return ListReadOne(profile: id, list: nil, error: lastError)
                }
                return true
            }
            for _ in 0..<max(1, width) {
                if !enqueue() { break }
            }
            while let one = await group.next() {
                done += 1
                if let list = one.list {
                    batch.lists[one.profile] = list
                } else if let error = one.error {
                    if batch.firstError == nil { batch.firstError = error }
                    if CapabilitiesStore.isUnknownMethod(error) {
                        batch.unknownMethod = true
                        group.cancelAll()
                        break
                    }
                }
                progress?(done, total)
                if !Task.isCancelled { _ = enqueue() }
            }
        }
        return batch
    }

    /// Reads the bots' plugin lists (concurrently up to `foregroundListReadWidth` when `concurrent` is true, or one at
    /// a time when false); a list that can't be read is left out.
    static func readLists(store: CapabilitiesStore, profiles: [String], concurrent: Bool = true) async -> [String: [PluginInfo]] {
        await readListsWithErrors(store: store, profiles: profiles, width: concurrent ? foregroundListReadWidth : 1).lists
    }

    /// Each once, in the order first seen.
    nonisolated static func distinct(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    /// [plugin-consent] The update adds Python packages (as Hermes names them): shown over the sheet; installed and
    /// the update applied only on "Install and Update".
    private static func packagesConsent(_ name: String, packages: String) async -> Bool {
        let names = PluginUpdateWords.packageNames([packages])
        let list = names.isEmpty ? "The new version adds Python packages to Hermes." : "The new version adds to Hermes:\n" + names.joined(separator: "\n")
        return await ask(title: "\(AddOnChanges.displayTitle(for: name)) adds Python packages",
                         message: "\(list)\nInstall \(names.count == 1 ? "it" : "them") only if you trust the plugin.",
                         yes: "Install and Update")
    }

    /// [plugin-consent] Hermes's security scan flagged the update ("caution"): what it found, and Update Anyway.
    private static func cautionConsent(_ name: String, findings: [String]) async -> Bool {
        var shown = Array(findings.prefix(8))
        if findings.count > 8 { shown.append("and \(findings.count - 8) more") }
        let found = shown.isEmpty ? "" : ":\n" + shown.joined(separator: "\n")
        return await ask(title: "Hermes’s scan flagged \(AddOnChanges.displayTitle(for: name))",
                         message: "Its security scan of the new version said caution\(found)\nUpdate only if you trust the plugin.",
                         yes: "Update Anyway")
    }

    /// Waits for any previous alert dismissal animation to settle so consecutive consent prompts in a multi-plugin
    /// update are never silently dropped by UIKit.
    private static func waitForFreePresenter() async -> UIViewController? {
        for _ in 0..<60 {
            let host = AddOnUpdate.shared.shownSheet ?? FailureAlert.topmost(MainTabController.current)
            if let host, host.presentedViewController == nil, !host.isBeingDismissed, !host.isBeingPresented {
                return host
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return AddOnUpdate.shared.shownSheet ?? FailureAlert.topmost(MainTabController.current)
    }

    private static func ask(title: String, message: String, yes: String) async -> Bool {
        guard let host = await waitForFreePresenter() else { return false }
        return await withCheckedContinuation { continuation in
            let answer = AlertAnswer(continuation, unanswered: false)
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in answer.answer(false) })
            alert.addAction(UIAlertAction(title: yes, style: .default) { _ in answer.answer(true) })
            host.present(alert, animated: true)
        }
    }

    /// The new version adds things the installed one doesn't have (tools, hooks): shown over the sheet, and applied
    /// only on "Apply Update". False for Cancel, or an alert that went away unanswered.
    private static func consent(_ name: String, bot: String?, lines: [String]) async -> Bool {
        var shown = Array(lines.prefix(12))
        if lines.count > 12 { shown.append("and \(lines.count - 12) more") }
        return await ask(title: "\(AddOnChanges.displayTitle(for: name)) asks for more",
                         message: "The new version\(bot.map { " for \($0)" } ?? "") adds things the installed one does not have. Apply it only if you trust them:\n"
                            + shown.joined(separator: "\n"),
                         yes: "Apply Update")
    }
}

// MARK: - The add-on applies what Hermes holds for a terminal ([plugin-consent])

/// hermes-hq-push 0.9.52+ (`pluginUpdates` in its status): POST /plugins/update runs Hermes's own `hermes plugins update`
/// on its computer and answers only the exact questions the owner approved in the app; GET /plugins/update/<job> says
/// how it went. An older add-on, or Hermes on Windows, doesn't offer it, and the ending hands on to the main bot.
@MainActor enum PluginUpdateConsent {
    static let path = "/plugins/update"

    nonisolated static func offered(_ status: [String: Any]?) -> Bool { (status?["pluginUpdates"] as? NSNumber)?.boolValue == true }
    /// [update-consent-match] hermes-hq-push 0.9.58+ answers Hermes's questions only when they ask about what the app
    /// sent (`packages`, `findings`, `capabilities`).
    nonisolated static func checked(_ status: [String: Any]?) -> Bool { (status?["pluginUpdatesChecked"] as? NSNumber)?.boolValue == true }

    struct Support: Equatable, Sendable { var offered = false, checked = false }

    nonisolated static func isTransientStatus(_ status: Int) -> Bool {
        status == 0 || status == 502 || status == 503 || status == 504
    }

    static func support(call: PushRegistrar.Call? = nil, attempts: Int = 3, retryDelay: Duration = .seconds(1),
                        waitReady: () async -> Bool = { true }) async -> Support {
        guard let call = call ?? PushRegistrar.shared.call else { return Support() }
        for attempt in 0..<max(1, attempts) {
            guard await waitReady() else { return Support() }
            let status = await call(PushPolicy.route + "/status", "GET", nil)
            if status.status == 200 {
                return Support(offered: offered(status.body), checked: offered(status.body) && checked(status.body))
            }
            guard isTransientStatus(status.status), attempt + 1 < attempts, !Task.isCancelled else { return Support() }
            try? await Task.sleep(for: retryDelay)
        }
        return Support()
    }

    static func available(waitReady: () async -> Bool = { true }) async -> Bool {
        await support(waitReady: waitReady).offered
    }

    /// [update-consent-match] What the update approves; nil where nothing was supplied yet. `acceptCapabilities` and
    /// `force` are for an add-on older than 0.9.58, which reads only them.
    nonisolated struct Approved: Sendable, Equatable {
        var packages: String?
        var findings: [PluginScanFinding]?
        var capabilities: [String]?
        var acceptCapabilities = false
        var force = false

        init(packages: String? = nil, findings: [PluginScanFinding]? = nil, capabilities: [String]? = nil,
             acceptCapabilities: Bool? = nil, force: Bool? = nil) {
            self.packages = packages
            self.findings = findings
            self.capabilities = capabilities
            self.acceptCapabilities = acceptCapabilities ?? (capabilities != nil)
            self.force = force ?? (findings != nil)
        }

        func body(profile: String, name: String) -> [String: Any] {
            var out: [String: Any] = ["profile": profile, "name": name, "accept_capabilities": acceptCapabilities, "force": force]
            if let packages { out["packages"] = packages }
            if let findings { out["findings"] = findings.map(\.body) }
            if let capabilities { out["capabilities"] = capabilities }
            return out
        }
    }

    /// Structured representation of a `held` prompt returned by hermes-hq-push 0.9.58+.
    nonisolated enum HeldPrompt: Equatable, Sendable {
        case packages(String, changed: Bool)
        case findings([PluginScanFinding], changed: Bool)
        case capabilities([String], changed: Bool)
        case other
    }

    nonisolated enum JobOutcome: Equatable, Sendable {
        case done(unchanged: Bool)
        case held(HeldPrompt)
        case failed(String)
        case restarted
    }

    nonisolated static func parseHeld(_ held: [String: Any]) -> HeldPrompt {
        let changed = (held["changed"] as? NSNumber)?.boolValue == true
        switch held["kind"] as? String {
        case "packages":
            if let now = (held["now"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !now.isEmpty {
                return .packages(now, changed: changed)
            }
            return .other
        case "capabilities":
            if let raw = held["now"] as? [Any] {
                let lines = raw.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !lines.isEmpty { return .capabilities(lines, changed: changed) }
            }
            return .other
        case "findings":
            if let raw = held["now"] as? [Any] {
                let parsed: [PluginScanFinding] = raw.compactMap { entry in
                    if let arr = entry as? [Any], arr.count >= 4 {
                        let severity = (arr[0] as? String) ?? ""
                        let category = (arr[1] as? String) ?? ""
                        let file = (arr[2] as? String) ?? ""
                        let rawLine = (arr[3] as? NSNumber)?.intValue
                        let line = rawLine.flatMap { $0 >= 0 ? $0 : nil }
                        return PluginScanFinding(severity: severity, category: category, file: file, line: line)
                    }
                    if let dict = entry as? [String: Any] {
                        let severity = (dict["severity"] as? String) ?? ""
                        let category = (dict["category"] as? String) ?? ""
                        let file = (dict["file"] as? String) ?? ""
                        let rawLine = (dict["line"] as? NSNumber)?.intValue
                        let line = rawLine.flatMap { $0 >= 0 ? $0 : nil }
                        return PluginScanFinding(severity: severity, category: category, file: file, line: line)
                    }
                    return nil
                }
                if !parsed.isEmpty { return .findings(parsed, changed: changed) }
            }
            return .other
        default:
            return .other
        }
    }

    /// Parses a job response into a structured outcome; nil while still running.
    nonisolated static func parseJob(_ job: [String: Any]?) -> JobOutcome? {
        switch job?["state"] as? String {
        case "done":
            return .done(unchanged: (job?["unchanged"] as? NSNumber)?.boolValue == true)
        case "failed":
            if let held = job?["held"] as? [String: Any] {
                return .held(parseHeld(held))
            }
            let said = (job?["output"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failed(said.isEmpty ? "Hermes didn’t apply the update." : said)
        default:
            return nil
        }
    }

    /// How the job went, from its answer; nil while it runs.
    nonisolated static func result(_ job: [String: Any]?) -> PluginUpdateFlow.CopyResult? {
        guard let parsed = parseJob(job) else { return nil }
        switch parsed {
        case .done(let unchanged): return unchanged ? .done : .doneNeedsRestart
        case .held(.packages(let now, changed: false)): return .computer(packages: now)
        case .held: return .failed(PluginUpdateWords.changedSince)
        case .failed(let reason): return .failed(reason)
        case .restarted: return .failed("Hermes restarted before the update finished. Try again.")
        }
    }

    /// Runs a single POST + poll job against the add-on.
    private static func runSingleJob(profile: String, name: String, approved: Approved, call: PushRegistrar.Call,
                                     pollInterval: Duration = .seconds(2), maxLooks: Int = 180,
                                     waitReady: () async -> Bool = { true }) async -> JobOutcome {
        let payload = approved.body(profile: profile, name: name)
        var job: String?
        var lastStart: (status: Int, body: [String: Any]?) = (0, nil)
        for attempt in 0..<4 {
            guard await waitReady() else { return .failed(PluginUpdateWords.awayTooLong) }
            let started = await call(PushPolicy.route + path, "POST", payload)
            lastStart = started
            if started.status == 200, let id = started.body?["job"] as? String {
                job = id
                break
            }
            guard isTransientStatus(started.status), attempt < 3, !Task.isCancelled else { break }
            try? await Task.sleep(for: pollInterval)
        }
        guard let job else {
            AppLog.note("plugins", "update: add-on didn't start \(name) (\(lastStart.status))")
            return .failed((lastStart.body?["detail"] as? String) ?? "Hermes’s add-on couldn’t start the update.")
        }
        var looks = 0, misses = 0
        while looks < maxLooks, misses < 150, !Task.isCancelled {
            try? await Task.sleep(for: pollInterval)
            guard !Task.isCancelled else { break }
            guard await waitReady() else { return .failed(PluginUpdateWords.awayTooLong) }
            let answer = await call(PushPolicy.route + path + "/" + job, "GET", nil)
            if answer.status == 404 { return .restarted }
            guard answer.status == 200 else { misses += 1; continue }   // no answer: bounded retries
            misses = 0
            looks += 1
            if let outcome = parseJob(answer.body) {
                return outcome
            }
        }
        if misses >= 150 { return .failed(PluginUpdateWords.awayTooLong) }
        return .failed("The update is taking too long. Look at it on Hermes’s computer.")
    }

    /// Applies a user-approved update via the add-on, retrying only genuine transient lock/network/restart errors
    /// with the exact user-approved payload. Never auto-echoes server-returned `held` prompts or mutates `approved`;
    /// fails closed with `PluginUpdateWords.changedSince` whenever the server holds for unapproved or changed
    /// capabilities, scan findings, or packages (except newly discovered `packages` with `changed == false` when no
    /// packages were approved yet, which returns `.computer(packages:)` for interactive confirmation).
    static func applyChecked(profile: String, name: String, approved: Approved, call: PushRegistrar.Call,
                             pollInterval: Duration = .seconds(2), retryDelay: Duration = .seconds(2),
                             maxLooks: Int = 180,
                             waitReady: () async -> Bool = { true }) async -> (result: PluginUpdateFlow.CopyResult, unchanged: Bool) {
        var transientRetries = 0
        for _ in 0..<6 {
            let outcome = await runSingleJob(profile: profile, name: name, approved: approved, call: call,
                                             pollInterval: pollInterval, maxLooks: maxLooks, waitReady: waitReady)
            switch outcome {
            case .done(let unchanged):
                AppLog.note("plugins", "update: add-on applied \(name)")
                return (unchanged ? .done : .doneNeedsRestart, unchanged)
            case .held(let prompt):
                switch prompt {
                case .packages(let pkgs, changed: false) where approved.packages == nil:
                    AppLog.note("plugins", "update: add-on held \(name) for interactive package confirmation")
                    return (.computer(packages: pkgs), false)
                case .packages(_, let changed):
                    AppLog.note("plugins", "update: add-on held \(name) on packages (changed=\(changed))")
                    return (.failed(PluginUpdateWords.changedSince), false)
                case .capabilities(_, let changed):
                    AppLog.note("plugins", "update: add-on held \(name) on capabilities (changed=\(changed))")
                    return (.failed(PluginUpdateWords.changedSince), false)
                case .findings(_, let changed):
                    AppLog.note("plugins", "update: add-on held \(name) on findings (changed=\(changed))")
                    return (.failed(PluginUpdateWords.changedSince), false)
                case .other:
                    AppLog.note("plugins", "update: add-on held \(name) on unknown prompt")
                    return (.failed(PluginUpdateWords.changedSince), false)
                }
            case .restarted:
                if transientRetries < 2, !Task.isCancelled {
                    transientRetries += 1
                    try? await Task.sleep(for: retryDelay)
                    continue
                }
                return (.failed("Hermes restarted before the update finished. Try again."), false)
            case .failed(let reason):
                if PluginUpdateFlow.isTransientServerError(reason), transientRetries < 3, !Task.isCancelled {
                    transientRetries += 1
                    AppLog.note("plugins", "update: add-on transient failure for \(name) (\(reason)), retry \(transientRetries)")
                    try? await Task.sleep(for: retryDelay * 2)
                    continue
                }
                AppLog.note("plugins", "update: add-on couldn't apply \(name)")
                return (.failed(reason), false)
            }
        }
        return (.failed(PluginUpdateWords.changedSince), false)
    }

    /// Starts the update and looks every two seconds until it's over (six minutes of looking; transient start/poll
    /// hiccups are retried since the add-on deduplicates running `(profile, name)` jobs), returning both result and
    /// whether Hermes confirmed the plugin was unchanged.
    static func applyOutcome(profile: String, name: String, approved: Approved,
                             waitReady: () async -> Bool = { true }) async -> (result: PluginUpdateFlow.CopyResult, unchanged: Bool) {
        guard let call = PushRegistrar.shared.call else { return (.failed("Hermes’s add-on didn’t answer."), false) }
        return await applyChecked(profile: profile, name: name, approved: approved, call: call, waitReady: waitReady)
    }

    /// Starts the update and looks every two seconds until it's over.
    static func apply(profile: String, name: String, approved: Approved) async -> PluginUpdateFlow.CopyResult {
        await applyOutcome(profile: profile, name: name, approved: approved).result
    }
}
