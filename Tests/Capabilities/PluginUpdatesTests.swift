// [plugin-updates] A plugin's update shows as the add-on's does: what counts (Hermes's own flag, never the app's
// add-ons), the reminder's count and words per gateway, the version an update brings, and the update sheet's words
// and steps when it runs a plugin update.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@MainActor @Suite("Plugin updates", .serialized) struct PluginUpdatesTests {
    private static func plugin(_ name: String, version: String = "1.0.0", update: Bool = true, to: String? = "1.1.0") -> PluginInfo {
        PluginInfo(name: name, key: name, version: version, description: "", source: "catalog", enabled: true, hasDesktopHalf: false,
                   servers: [], updateAvailable: update, catalogVersion: to, catalogSha: nil, schema: [])
    }

    private static func row(_ object: [String: Any]) throws -> JSONValue {
        try JSONValue.parse(JSONSerialization.data(withJSONObject: object))
    }

    // MARK: What Hermes says

    @Test func listRowCarriesWhatTheUpdateBrings() throws {
        let catalog = try #require(PluginInfo.read(try Self.row(["name": "web-clipper", "version": "1.4.2", "source": "catalog",
                                                                  "update_available": true, "catalog_version": "1.5.0",
                                                                  "catalog_sha": "9f2c1ab04d11aa"])))
        #expect(catalog.updateAvailable && catalog.newVersion == "1.5.0")
        let pinned = try #require(PluginInfo.read(try Self.row(["name": "notes", "version": "0.8.0", "update_available": true,
                                                                 "catalog_sha": "9f2c1ab04d11aa"])))
        #expect(pinned.newVersion == "9f2c1ab", "a commit is shown short")
        let git = try #require(PluginInfo.read(try Self.row(["name": "mine", "version": "2.0", "source": "git", "update_available": true,
                                                              "update_target": "0123456789abcdef0123456789abcdef01234567"])))
        #expect(git.updateTarget != nil && git.newVersion == "0123456", "a Git install the gateway's check found behind")
        let feed = try #require(PluginInfo.read(try Self.row(["name": "fed", "version": "2.0", "update_available": true, "update_target": "2.1.0"])))
        #expect(feed.newVersion == "2.1.0", "a feed's version as it is")
        let none = try #require(PluginInfo.read(try Self.row(["name": "calm", "version": "2.0"])))
        #expect(!none.updateAvailable && none.newVersion == nil)
    }

    @Test func updateResultSaysAScanStoppedIt() throws {
        let blocked = PluginResult.read(try Self.row(["ok": false, "scan_blocked": true, "scan_verdict": "caution"]))
        #expect(blocked.scanBlocked && !blocked.ok)
        let fine = PluginResult.read(try Self.row(["ok": true, "restart_required": true, "gateway_reloaded": false]))
        #expect(!fine.scanBlocked && fine.needsRestart)
        #expect(!PluginResult.read(try Self.row(["ok": true, "restart_required": true, "gateway_reloaded": true])).needsRestart)
    }

    // MARK: The reminder

    @Test func theAppsOwnAddOnsAreNotCounted() {
        #expect(PluginUpdateReminder.counts(Self.plugin("web-clipper")))
        #expect(!PluginUpdateReminder.counts(Self.plugin("web-clipper", update: false)))
        for own in [PushPolicy.pluginName, PushSetupOffer.browserPlugin, PushSetupOffer.oldPlugin, "dispatch-browser"] {
            #expect(!PluginUpdateReminder.counts(Self.plugin(own)), "\(own) is the add-on update's")
        }
    }

    @Test func countsEachPluginOnceAcrossBots() throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-updates-\(UUID().uuidString)"))
        let reminder = PluginUpdateReminder(defaults: defaults)
        #expect(reminder.title == nil && reminder.footer == nil && !reminder.badged && reminder.hubValue == nil)
        reminder.report(account: "A", profile: "default", list: [Self.plugin("web-clipper"), Self.plugin("calm", update: false),
                                                                  Self.plugin(PushPolicy.pluginName)])
        #expect(reminder.count == 1 && reminder.badged)
        #expect(reminder.title == "Plugin Update Available")
        #expect(reminder.footer == "Web Clipper has a newer version.", "the name as Marketplace shows it")
        #expect(reminder.spoken == "Plugin update available" && reminder.hubValue == "1 Update")
        // Another bot's copy of the same plugin is the same update; a second plugin is a second one.
        reminder.report(account: "A", profile: "finance", list: [Self.plugin("web-clipper"), Self.plugin("field-notes")])
        #expect(reminder.count == 2 && reminder.names == ["field-notes", "web-clipper"])
        #expect(reminder.title == "2 Plugin Updates Available")
        #expect(reminder.footer == "Field Notes and Web Clipper have newer versions.")
        #expect(reminder.spoken == "2 plugin updates available" && reminder.hubValue == "2 Updates")
        // A bot's list read again takes the place of what was kept for it.
        reminder.report(account: "A", profile: "finance", list: [Self.plugin("web-clipper", update: false)])
        #expect(reminder.names == ["web-clipper"], "the main bot's copy still has its update")
        reminder.report(account: "A", profile: "default", list: [])
        #expect(reminder.count == 0 && reminder.title == nil)
        // HQ plugins outside ownAddOns (like Proactivity Beta) show their friendly title in the reminder footer.
        reminder.report(account: "A", profile: "default", list: [Self.plugin(ProactivityBeta.pluginName, version: "0.3.0-beta.3", to: "0e31cd2")])
        #expect(reminder.count == 1 && reminder.footer == "Proactivity (Beta) has a newer version.")
    }

    @Test func keptPerGatewayAndForgottenOnSignOut() throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-updates-\(UUID().uuidString)"))
        let reminder = PluginUpdateReminder(defaults: defaults)
        reminder.report(account: "A", profile: "default", list: [Self.plugin("web-clipper")])
        reminder.use(account: "B")
        #expect(reminder.count == 0, "another gateway has its own")
        let later = PluginUpdateReminder(defaults: defaults)
        later.use(account: "A")
        #expect(later.count == 1, "there the moment the app opens")
        #expect(later.saved.items["default"] == [.init(name: "web-clipper", from: "1.0.0", to: "1.1.0")])
        // A bot that's gone takes its updates with it.
        later.report(account: "A", profile: "gone", list: [Self.plugin("field-notes")])
        #expect(later.count == 2)
        later.keep(account: "A", profiles: ["default"])
        #expect(later.names == ["web-clipper"])
        later.signOut(account: "A")
        #expect(later.count == 0 && defaults.data(forKey: "plugins.updateReminder.A") == nil)
        later.use(account: "")
        later.report(account: "", profile: "default", list: [Self.plugin("web-clipper")])
        #expect(later.count == 0, "signed out: nothing kept")
    }

    @Test func aListStandsForSixHours() throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-updates-\(UUID().uuidString)"))
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let reminder = PluginUpdateReminder(defaults: defaults)
        reminder.now = { clock }
        reminder.use(account: "A")
        #expect(!reminder.isFresh("default"), "never read")
        reminder.report(account: "A", profile: "default", list: [])
        #expect(reminder.isFresh("default") && !reminder.isFresh("finance"))
        clock = clock.addingTimeInterval(PluginUpdateReminder.keep - 60)
        #expect(reminder.isFresh("default"))
        clock = clock.addingTimeInterval(120)
        #expect(!reminder.isFresh("default"), "asked again after six hours")
        clock = clock.addingTimeInterval(-10 * 3600)
        #expect(!reminder.isFresh("default"), "a time ahead of the clock is stale")
    }

    // MARK: The sheet's words

    @Test func wordsNameThePluginOrTheCount() {
        let one = ["web-clipper"], three = ["web-clipper", "field-notes", "spotify"]
        #expect(PluginUpdateWords.asking(one) == "Update web-clipper?")
        #expect(PluginUpdateWords.asking(three) == "Update 3 Plugins?")
        #expect(PluginUpdateWords.headline(.on(version: nil), one) == "web-clipper Is Updated")
        #expect(PluginUpdateWords.headline(.on(version: nil), three) == "3 Plugins Are Updated")
        #expect(PluginUpdateWords.headline(.upToDate, []) == "Plugins Are Up to Date")
        #expect(PluginUpdateWords.headline(.unreachable, one) == "Couldn’t Reach Hermes", "the add-on's own words where they fit")
        #expect(PluginUpdateWords.headline(.yours, one) == "Restart Hermes to Finish")
        #expect(PluginUpdateWords.headline(.failed(title: "T", reason: "R"), one) == "T")
        #expect(PluginUpdateWords.line(.yours, one)?.hasPrefix("The update is installed. Now restart Hermes") == true)
        #expect(PluginUpdateWords.line(.yours, three)?.hasPrefix("The updates are installed.") == true)
        #expect(PluginUpdateWords.line(.slow, one) == nil && PluginUpdateWords.line(.unreachable, one) == nil)
        #expect(PluginUpdateWords.couldnt(one) == "Couldn’t Update Web Clipper")
        #expect(PluginUpdateWords.couldnt(three) == "Couldn’t Update 3 Plugins")
        #expect(PluginUpdateFlow.distinct(["a", "b", "a", "c", "b"]) == ["a", "b", "c"])
    }

    @Test func restartRequestSaysWhatWasUpdatedAndNothingToInstall() {
        let one = PluginUpdateWords.restartPrompt(["web-clipper"], profiles: ["default"])
        #expect(one.contains("has just updated the plugin web-clipper through Hermes's own plugin manager"))
        #expect(!one.contains("for the profiles"), "only the main bot's: no profile list")
        #expect(one.contains(PushSetupOffer.restartStep), "the same once-only restart the add-on asks for")
        let more = PluginUpdateWords.restartPrompt(["web-clipper", "spotify"], profiles: ["default", "finance"])
        #expect(more.contains("these plugins: web-clipper and spotify (for the profiles default, finance)"))
        #expect(PluginUpdateWords.restartTitle(["a"]) == "Restart Hermes so the updated plugin loads.")
        #expect(PluginUpdateWords.restartTitle(["a", "b"]) == "Restart Hermes so the updated plugins load.")
    }

    // MARK: A run's ending ([plugin-update-run])

    private static func outcome(_ name: String, _ profile: String, _ result: PluginUpdateFlow.CopyResult) -> PluginUpdateFlow.Outcome {
        .init(item: .init(profile: profile, bot: profile.capitalized, plugin: plugin(name)), result: result)
    }

    /// The owner's run, 2026-11-11: five plugins on twelve bots, two of them only Hermes's computer can approve.
    @Test func endingSaysWhatWentInAndWhatNeedsTheComputer() {
        let refusal = "The update declares new Python dependencies (tzdata; platform_system == 'Windows'); run `hermes plugins update homeassistant` in a terminal to review them."
        #expect(PluginUpdateWords.isForComputer(refusal))
        #expect(!PluginUpdateWords.isForComputer("plugin not found"))
        let names = ["claude-sdk", "homeassistant", "honcho", "memory-wiki", "phone-harness"]
        let tally = PluginUpdateFlow.Tally([
            Self.outcome("claude-sdk", "default", .done), Self.outcome("claude-sdk", "finance", .done),
            Self.outcome("homeassistant", "default", .computer(packages: "tzdata; platform_system == 'Windows'")), Self.outcome("homeassistant", "finance", .computer(packages: "tzdata; platform_system == 'Windows'")),
            Self.outcome("honcho", "default", .doneNeedsRestart),
            Self.outcome("memory-wiki", "default", .done),
            Self.outcome("phone-harness", "default", .computer(packages: "tzdata; platform_system == 'Windows'")),
        ], plugins: names)
        #expect(tally.updated == ["claude-sdk", "honcho", "memory-wiki"])
        #expect(tally.computer == ["homeassistant", "phone-harness"])
        #expect(tally.title == "Updated 3 of 5 Plugins")
        #expect(tally.reason == "homeassistant and phone-harness add Python packages, which Hermes only lets you approve on its computer. Run hermes plugins update homeassistant there, and the same for the other.")

        // [plugin-ask-bot] The ending hands those to the main bot: what they add, in plain names, and one button.
        #expect(PluginUpdateWords.packages(in: refusal) == "tzdata; platform_system == 'Windows'")
        #expect(PluginUpdateWords.packages(in: "something else") == "")
        #expect(PluginUpdateWords.packageNames(["tzdata; platform_system == 'Windows'", "phone-harness==0.3.3, requests>=2", "tzdata"]) == ["tzdata", "phone-harness", "requests"])
        #expect(tally.packages["homeassistant"] == "tzdata; platform_system == 'Windows'")
        #expect(PluginUpdateWords.needsBot(tally.computer, packages: ["tzdata; platform_system == 'Windows'", "phone-harness==0.3.3"], bot: "Hermes")
                == "homeassistant and phone-harness add Python packages (tzdata and phone-harness), which Hermes only installs when asked on its own computer. Hermes can do that from its chat.")
        #expect(PluginUpdateWords.askBot("Hermes", count: 2) == "Ask Hermes to Update Them" && PluginUpdateWords.askBot("Otto", count: 1) == "Ask Otto to Update It")
        #expect(PluginUpdateWords.addsPackages(["a"]) == "A Adds Python Packages")
        let prompt = PluginUpdateWords.botUpdatePrompt([("homeassistant", "tzdata; platform_system == 'Windows'", ["default", "finance"]),
                                                        ("phone-harness", "phone-harness==0.3.3", ["default"])])
        #expect(prompt.contains("- homeassistant (adds: tzdata; platform_system == 'Windows'), for the profiles default, finance"))
        #expect(prompt.contains("- phone-harness (adds: phone-harness==0.3.3), for the profile default"))
        #expect(prompt.contains("I approve them") && prompt.contains("don't get around it another way"))
        #expect(PluginUpdateWords.botUpdateTitle(["homeassistant", "phone-harness"]) == "Update homeassistant and phone-harness on this Hermes.")
        #expect(AddOnUpdate.headline(.more(title: "Updated 3 of 5 Plugins", reason: "R"), setUp: false) == "Updated 3 of 5 Plugins")
        #expect(AddOnUpdate.line(.more(title: "T", reason: "R"), bot: "Hermes") == "R")

        let all = PluginUpdateFlow.Tally([Self.outcome("a", "default", .done), Self.outcome("a", "x", .done)], plugins: ["a"])
        #expect(all.updated == ["a"] && all.reason == nil, "every copy in: nothing to explain")
        let part = PluginUpdateFlow.Tally([Self.outcome("a", "default", .done), Self.outcome("a", "x", .failed("No room."))], plugins: ["a"])
        #expect(part.updated.isEmpty && part.failed == ["a"], "a plugin with a copy left behind isn't updated")
        #expect(part.title == "Couldn’t Update A" && part.reason == "No room.")
        let one = PluginUpdateFlow.Tally([Self.outcome("a", "default", .computer(packages: "tzdata; platform_system == 'Windows'"))], plugins: ["a"])
        #expect(one.reason == "a adds Python packages, which Hermes only lets you approve on its computer. Run hermes plugins update a there.")
        let no = PluginUpdateFlow.Tally([Self.outcome("a", "default", .declined), Self.outcome("b", "default", .done)], plugins: ["a", "b"])
        #expect(no.declined == ["a"] && no.reason == nil, "turned down at its question: not a failure")
        let mixed = PluginUpdateFlow.Tally([Self.outcome("a", "default", .done), Self.outcome("b", "default", .failed("No room.")),
                                            Self.outcome("c", "default", .computer(packages: "tzdata; platform_system == 'Windows'"))], plugins: ["a", "b", "c"])
        #expect(mixed.title == "Updated 1 of 3 Plugins")
        #expect(mixed.reason?.hasSuffix("b: No room.") == true)
    }

    @Test func aPluginForTheComputerStopsCountingUntilANewerVersion() throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-updates-\(UUID().uuidString)"))
        let reminder = PluginUpdateReminder(defaults: defaults)
        reminder.report(account: "A", profile: "default", list: [Self.plugin("homeassistant"), Self.plugin("honcho")])
        #expect(reminder.count == 2)
        reminder.noteNeedsComputer(account: "A", name: "homeassistant", to: "1.1.0")
        #expect(reminder.names == ["honcho"] && reminder.title == "Plugin Update Available")
        #expect(reminder.needsComputer("homeassistant", to: "1.1.0") && !reminder.needsComputer("honcho", to: "1.1.0"))
        let later = PluginUpdateReminder(defaults: defaults)
        later.use(account: "A")
        #expect(later.names == ["honcho"], "kept across launches")
        later.report(account: "A", profile: "default", list: [Self.plugin("homeassistant", to: "1.2.0")])
        #expect(later.names == ["homeassistant"], "a newer version is asked about again")
        // A reminder saved before this field existed still reads.
        let old = try JSONDecoder().decode(PluginUpdateReminder.Saved.self, from: Data(#"{"items":{},"read":{}}"#.utf8))
        #expect(old.computer == nil)
    }

    // MARK: What Hermes holds for a person's word ([plugin-consent])

    @Test func theAddOnAppliesAnUpdateTheOwnerApproved() throws {
        #expect(PluginUpdateConsent.offered(["pluginUpdates": true]))
        #expect(!PluginUpdateConsent.offered(["pluginUpdates": false]) && !PluginUpdateConsent.offered([:]) && !PluginUpdateConsent.offered(nil),
                "an older add-on, or Hermes on Windows: the main bot is asked instead")
        #expect(PluginUpdateConsent.result(["state": "running"]) == nil)
        #expect(PluginUpdateConsent.result(["state": "done", "unchanged": false]) == .doneNeedsRestart, "new code on disk: Hermes restarts to load it")
        #expect(PluginUpdateConsent.result(["state": "done", "unchanged": true]) == .done)
        #expect(PluginUpdateConsent.result(["state": "failed", "output": "Error: no room\n"]) == .failed("Error: no room"))
        #expect(PluginUpdateConsent.result(["state": "failed", "output": ""]) == .failed("Hermes didn’t apply the update."))
    }

    /// The app asks for the add-on that can (0.9.52): one that doesn't say `pluginUpdates` is offered its update; one
    /// that says false (Hermes on Windows) is current, not offered an update it can never satisfy.
    @Test func theAppAsksForTheAddOnThatAppliesUpdates() {
        #expect(PushPolicy.versionAtLeast(PushPolicy.wantedVersion, "0.9.52"), "the main bot's copy serves it; no bot needs its own for this")
        #expect(!PushPolicy.pluginUpdatesKnown(["draftCards": true]) && !PushPolicy.pluginUpdatesKnown(nil))
        #expect(PushPolicy.pluginUpdatesKnown(["pluginUpdates": true]) && PushPolicy.pluginUpdatesKnown(["pluginUpdates": false]))
        #expect(!PushPolicy.current(["pluginUpdates": true]), "still needs every older flag")
    }

    @Test func aCautionScanCanBeForcedAndADangerousOneCannot() throws {
        let caution = PluginResult.read(try Self.row(["ok": false, "scan_blocked": true, "scan_verdict": "caution",
                                                      "scan_findings": [["description": "reads environment variables", "file": "tools.py", "line": 12],
                                                                        ["category": "network"]]]))
        #expect(caution.scanBlocked && caution.scanVerdict == "caution")
        #expect(caution.scanFindings == ["reads environment variables (tools.py)", "network"])
        #expect(PluginAction.update(name: "x", accept: true, force: true).params(profile: "default")["force"]?.bool == true)
        #expect(PluginAction.update(name: "x", accept: false).params(profile: "default")["force"] == nil, "never forced unasked")
        let tally = PluginUpdateFlow.Tally([Self.outcome("a", "default", .caution(["x"]))], plugins: ["a"])
        #expect(tally.declined == ["a"] && tally.reason == nil, "left as it was at the owner's Cancel: not a failure")
    }

    /// [update-consent-match] hermes-plugins#3: the add-on (0.9.58) gets what the owner was shown, and answers Hermes's
    /// own question yes only when Hermes asks about exactly that; a caution scan is no longer forced through.
    @Test func theAddOnIsToldWhatTheOwnerWasShown() throws {
        #expect(PluginUpdateConsent.checked(["pluginUpdates": true, "pluginUpdatesChecked": true]))
        #expect(!PluginUpdateConsent.checked(["pluginUpdates": true]), "0.9.52 to 0.9.57: Hermes's own update, forced, as before")
        let caution = PluginResult.read(try Self.row(["ok": false, "scan_blocked": true, "scan_verdict": "caution",
                                                      "scan_findings": [["severity": "high", "category": "network", "file": "clip/fetch.py", "line": 12,
                                                                         "description": "posts data"]]]))
        let found = PluginScanFinding(severity: "high", category: "network", file: "clip/fetch.py", line: 12)
        #expect(caution.scanFound == [found])

        let packages = PluginUpdateConsent.Approved(packages: "tzdata, requests>=2.31", findings: [found], capabilities: ["Tools: clip_page"])
            .body(profile: "finance", name: "clip")
        #expect(packages["packages"] as? String == "tzdata, requests>=2.31", "as Hermes's refusal named them, versions and all")
        #expect((packages["findings"] as? [[String: Any]])?.first?["line"] as? Int == 12)
        #expect(packages["capabilities"] as? [String] == ["Tools: clip_page"])
        #expect(packages["profile"] as? String == "finance" && packages["name"] as? String == "clip")

        let plain = PluginUpdateConsent.Approved(packages: "tzdata").body(profile: "default", name: "x")
        #expect(plain["findings"] == nil && plain["capabilities"] == nil, "nothing shown: nothing approved")
        #expect(plain["force"] as? Bool == false && plain["accept_capabilities"] as? Bool == false)
    }

    @Test func aPluginThatChangedSinceTheOwnerLookedIsNotInstalled() {
        let changed = PluginUpdateConsent.result(["state": "failed", "output": "Update declined.",
                                                  "held": ["kind": "packages", "now": "tzdata, numpy", "changed": true]])
        #expect(changed == .failed(PluginUpdateWords.changedSince))
        let scan = PluginUpdateConsent.result(["state": "failed", "held": ["kind": "findings", "now": [] as [Any], "changed": false]])
        #expect(scan == .failed(PluginUpdateWords.changedSince), "a scan finding the owner never saw")
        let new = PluginUpdateConsent.result(["state": "failed", "held": ["kind": "packages", "now": "tzdata", "changed": false]])
        #expect(new == .computer(packages: "tzdata"), "packages behind a caution the owner accepted: asked about next")
    }

    // MARK: The sheet itself

    @Test func theAddOnSheetRunsAPluginUpdate() {
        let update = AddOnUpdate.shared
        update.reset()
        defer { update.reset() }
        #expect(update.demo("plugin-asking", bot: "Hermes", model: nil))
        #expect(update.pluginRun && update.plugins == ["web-clipper"])
        #expect(update.headline == "Update web-clipper?")
        #expect(update.line == "A newer version of web-clipper is out for Hermes.")
        #expect(update.steps.map(\.title) == ["Check Hermes", "Install the update", "Restart Hermes", "Check it’s on"])
        #expect(update.changes.map(\.title) == ["web-clipper"] && update.changes.first?.from == "1.4.2" && update.changes.first?.to == "1.5.0")
        #expect(update.showsChanges && update.fillsHeight, "as tall as the add-on's, so the steps never sit under Update")
        #expect(update.hasAction && update.offersRestartChoice)

        #expect(update.demo("plugins-installing", bot: "Hermes", model: nil))
        #expect(update.plugins.count == 3 && update.busy)
        #expect(update.rowLabel == "Updating Plugins…")
        #expect(update.rowStatus == "Install the updates: field-notes for Hermes · 3 of 4")
        #expect(update.steps.last?.title == "Check they’re on")

        #expect(update.demo("plugin-on", bot: "Hermes", model: nil))
        #expect(update.headline == "web-clipper Is Updated" && update.line == "Hermes has the newest web-clipper.")
        #expect(!update.busy)

        #expect(update.demo("plugins-yours", bot: "Hermes", model: nil))
        #expect(update.headline == "Restart Hermes to Finish" && update.busy, "watched until Hermes is back")
        #expect(update.line?.hasPrefix("The updates are installed.") == true)

        #expect(update.demo("plugin-uptodate", bot: "Hermes", model: nil))
        #expect(update.headline == "Plugins Are Up to Date" && !update.showsSteps)

        // The add-on's own run is as it was.
        #expect(update.demo("asking", bot: "Hermes", model: nil))
        #expect(!update.pluginRun && update.headline == "Update the Add-on?" && update.fillsHeight)
        #expect(update.demo("installing", bot: "Hermes", model: nil))
        #expect(update.rowLabel == AddOnUpdate.rowTitle)
    }

    // MARK: Automatic checks opt-out and timeout protection

    @Test func automaticPluginUpdateChecksDefaultOnAndOptOutPerGateway() throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-auto-\(UUID().uuidString)"))
        #expect(PluginUpdateReminder.isAutomatic(account: "A", defaults: defaults))
        #expect(PluginUpdateReminder.isAutomatic(account: nil, defaults: defaults))
        #expect(PluginUpdateReminder.isAutomatic(account: "", defaults: defaults))

        PluginUpdateReminder.setAutomatic(false, account: "A", defaults: defaults)
        #expect(!PluginUpdateReminder.isAutomatic(account: "A", defaults: defaults))
        #expect(PluginUpdateReminder.isAutomatic(account: "B", defaults: defaults), "per gateway")

        PluginUpdateReminder.setAutomatic(true, account: "A", defaults: defaults)
        #expect(PluginUpdateReminder.isAutomatic(account: "A", defaults: defaults))
        #expect(defaults.dictionary(forKey: PluginUpdateReminder.autoCheckOffKey) == nil)
    }

    @Test func launchSweepRespectsOptOutReadOnlyAndTimeoutBackoff() async throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-sweep-\(UUID().uuidString)"))
        let root = FileManager.default.temporaryDirectory.appending(path: "plugin-sweep-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        final class StateBox: Sendable {
            let state = Mutex((failing: Set<String>(), out: 0, most: 0))
        }
        final class MockGateway: Sendable {
            let client = FakeGatewayClient()
            let box = StateBox()
            init() {
                client.onCall { [box] method, params in
                    guard method == "plugins.manage", params["action"]?.string == "list", let profile = params["profile"]?.string else {
                        return .object(["ok": true])
                    }
                    let shouldFail = box.state.withLock { s -> Bool in s.out += 1; s.most = max(s.most, s.out); return s.failing.contains(profile) }
                    try? await Task.sleep(for: .milliseconds(10))
                    box.state.withLock { $0.out -= 1 }
                    if shouldFail { throw URLError(.timedOut) }
                    return .object(["plugins": .array([.object(["name": "web-clipper", "version": "1.0.0", "status": "enabled",
                                                                "update_available": true, "catalog_version": "1.1.0"])])])
                }
            }
            var asked: [String] { client.calls("plugins.manage").compactMap { $0.params["profile"]?.string } }
        }

        let gateway = MockGateway()
        let store = CapabilitiesStore(client: gateway.client)
        store.pluginLists = PluginListCache(root: root)
        let reminder = PluginUpdateReminder(defaults: defaults)
        let account = gateway.client.account.id

        // Opted out: sends no requests at all.
        PluginUpdateReminder.setAutomatic(false, account: account, defaults: defaults)
        let optedOut = await PluginUpdateFlow.checkStale(account: account, profiles: ["default", "otto", "ivy"],
                                                         store: store, reminder: reminder, defaults: defaults)
        #expect(optedOut == 0 && gateway.asked.isEmpty)

        // Read-only gateway: sends no requests.
        PluginUpdateReminder.setAutomatic(true, account: account, defaults: defaults)
        store.readOnlyGateway = true
        let readOnly = await PluginUpdateFlow.checkStale(account: account, profiles: ["default", "otto"],
                                                         store: store, reminder: reminder, defaults: defaults)
        #expect(readOnly == 0 && gateway.asked.isEmpty)
        store.readOnlyGateway = false

        // Timeout on the first stale bot stops the sweep immediately instead of piling up requests.
        gateway.box.state.withLock { $0.failing = ["otto"] }
        let hitTimeout = await PluginUpdateFlow.checkStale(account: account, profiles: ["otto", "ivy", "wren"],
                                                           store: store, reminder: reminder, defaults: defaults)
        #expect(hitTimeout == 1 && gateway.asked == ["otto"])
        #expect(store.pluginListTimedOutRecently())

        // A subsequent automatic sweep skips while in timeout backoff.
        let skipped = await PluginUpdateFlow.checkStale(account: account, profiles: ["ivy", "wren"],
                                                        store: store, reminder: reminder, defaults: defaults)
        #expect(skipped == 0 && gateway.asked == ["otto"])

        // A manual list read that succeeds clears the timeout backoff.
        gateway.box.state.withLock { $0.failing = [] }
        _ = try await store.plugins("default")
        #expect(!store.pluginListTimedOutRecently())
        reminder.report(account: account, profile: "default", list: [])

        // Now the automatic sweep checks only the remaining stale bots, one at a time.
        let resumed = await PluginUpdateFlow.checkStale(account: account, profiles: ["default", "otto", "ivy"],
                                                        store: store, reminder: reminder, defaults: defaults)
        #expect(resumed == 2)
        #expect(gateway.asked == ["otto", "default", "otto", "ivy"])
        #expect(gateway.box.state.withLock { $0.most } == 1)
    }

    @Test func settingsSearchFindsPluginUpdateControls() {
        let index = SettingsSearch.index()
        let auto = SettingsSearch.results("automatic plugin update", in: index)
        #expect(auto.contains { $0.id == "app:plugin-update-checks" && $0.target == .root("row:plugin-update-checks") })
        let manual = SettingsSearch.results("check for plugin updates", in: index)
        #expect(manual.contains { $0.id == "app:check-plugin-updates" && $0.target == .root("row:check-plugin-updates") })
        #expect(SettingsRootModel.category(ofRow: "row:plugin-update-checks") == .tools)
        #expect(SettingsRootModel.category(ofRow: "row:check-plugin-updates") == .tools)
    }

    // MARK: Speed and reliability

    @Test func updateActionHasExtendedTimeoutAndRetryableErrorClassification() {
        #expect(PluginAction.update(name: "web-clipper", accept: false).timeout == .seconds(180))
        #expect(PluginAction.install(identifier: "a/b", force: false, enable: true, ref: nil).timeout == .seconds(120))
        #expect(PluginAction.remove(name: "web-clipper").timeout == .seconds(60))

        // Client transport RPCErrors and Hermes update lock contention are retryable.
        #expect(PluginUpdateFlow.isRetryableUpdateError(RPCError.timedOut("plugins.manage", after: .seconds(180))))
        #expect(PluginUpdateFlow.isRetryableUpdateError(RPCError.connectionLost("plugins.manage")))
        #expect(PluginUpdateFlow.isRetryableUpdateError(RPCError.notSent(.socketDead)))
        #expect(PluginUpdateFlow.isRetryableUpdateError(RPCError(code: 4021, message: "Plugin 'web-clipper' is already being updated by another Hermes process; nothing was changed.", data: nil)))

        // Auth rejections, real refusals, and cancellation are never retried.
        #expect(!PluginUpdateFlow.isRetryableUpdateError(RPCError.notSent(.sessionEnded)))
        #expect(!PluginUpdateFlow.isRetryableUpdateError(RPCError(code: 4021, message: "Plugin 'web-clipper' is pinned to abc123", data: nil)))
        #expect(!PluginUpdateFlow.isRetryableUpdateError(RPCError(code: 4021, message: "The update declares new Python dependencies (tzdata); run `hermes plugins update web-clipper` in a terminal to review them.", data: nil)))
        #expect(!PluginUpdateFlow.isRetryableUpdateError(CancellationError()))
    }

    @Test func updateOneRetriesTransientRPCTimeoutsDisconnectsAndLocks() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "plugin-retry-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let client = FakeGatewayClient()
        let attempts = Mutex(0)
        client.onCall { method, params in
            guard method == "plugins.manage", params["action"]?.string == "update" else { return .object(["ok": true]) }
            let n = attempts.withLock { c -> Int in c += 1; return c }
            switch n {
            case 1: throw RPCError.timedOut("plugins.manage", after: .seconds(180))
            case 2: throw RPCError.connectionLost("plugins.manage")
            case 3: throw RPCError(code: 4021, message: "Plugin 'web-clipper' is already being updated by another Hermes process; nothing was changed.", data: nil)
            default: return .object(["ok": true, "unchanged": true])
            }
        }
        let store = CapabilitiesStore(client: client)
        store.pluginLists = PluginListCache(root: root)
        let item = PluginUpdateFlow.Item(profile: "default", bot: "Hermes", plugin: Self.plugin("web-clipper"))

        let result = await PluginUpdateFlow.updateOne(item, accept: false, store: store, attempts: 4, retryDelay: .milliseconds(5))
        #expect(result == .done)
        #expect(attempts.withLock { $0 } == 4)

        // A real gateway refusal stops on the first try without retrying.
        let refusalAttempts = Mutex(0)
        client.onCall { method, _ in
            guard method == "plugins.manage" else { return .object(["ok": true]) }
            refusalAttempts.withLock { $0 += 1 }
            throw RPCError(code: 4021, message: "Plugin 'web-clipper' is pinned to abc123", data: nil)
        }
        let refused = await PluginUpdateFlow.updateOne(item, accept: false, store: store, attempts: 4, retryDelay: .milliseconds(5))
        #expect(refused == .failed("Plugin 'web-clipper' is pinned to abc123"))
        #expect(refusalAttempts.withLock { $0 } == 1)

        // Python dependencies refusal returns `.computer` immediately without retrying.
        let depAttempts = Mutex(0)
        client.onCall { method, _ in
            guard method == "plugins.manage" else { return .object(["ok": true]) }
            depAttempts.withLock { $0 += 1 }
            throw RPCError(code: 4021, message: "The update declares new Python dependencies (tzdata); run `hermes plugins update web-clipper` in a terminal to review them.", data: nil)
        }
        let computer = await PluginUpdateFlow.updateOne(item, accept: false, store: store, attempts: 4, retryDelay: .milliseconds(5))
        #expect(computer == .computer(packages: "tzdata"))
        #expect(depAttempts.withLock { $0 } == 1)
    }

    @Test func foregroundListReadsRunConcurrentlyAndReportProgress() async {
        let root = FileManager.default.temporaryDirectory.appending(path: "plugin-concurrent-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let state = Mutex((out: 0, most: 0))
        let client = FakeGatewayClient()
        client.onCall { method, params in
            guard method == "plugins.manage", params["action"]?.string == "list" else { return .object(["ok": true]) }
            state.withLock { s in s.out += 1; s.most = max(s.most, s.out) }
            try? await Task.sleep(for: .milliseconds(40))
            state.withLock { $0.out -= 1 }
            return .object(["plugins": .array([.object(["name": "web-clipper", "version": "1.0.0", "status": "enabled",
                                                        "update_available": true, "catalog_version": "1.1.0"])])])
        }
        let store = CapabilitiesStore(client: client)
        store.pluginLists = PluginListCache(root: root)

        let profiles = ["default", "otto", "herald", "ivy", "wren", "juno"]
        var ticks: [(Int, Int)] = []
        let batch = await PluginUpdateFlow.readListsWithErrors(store: store, profiles: profiles, width: PluginUpdateFlow.foregroundListReadWidth) { done, total in
            ticks.append((done, total))
        }
        #expect(batch.lists.count == profiles.count && !batch.unknownMethod)
        #expect(ticks.count == profiles.count && ticks.last?.0 == profiles.count && ticks.last?.1 == profiles.count)
        let peak = state.withLock { $0.most }
        #expect(peak > 1 && peak <= PluginUpdateFlow.foregroundListReadWidth, "foreground checks run up to \(PluginUpdateFlow.foregroundListReadWidth) bots at once")
    }

    @Test func cachedListsReuseFreshMemoryAndReminderEntriesAndInvalidateOnMutation() async throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-cached-\(UUID().uuidString)"))
        let root = FileManager.default.temporaryDirectory.appending(path: "plugin-cached-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let client = FakeGatewayClient()
        client.onCall { method, params in
            guard method == "plugins.manage" else { return .object(["ok": true]) }
            if params["action"]?.string == "list" {
                return .object(["plugins": .array([.object(["name": "web-clipper", "version": "1.0.0", "description": "Clip pages",
                                                            "status": "enabled", "update_available": true, "catalog_version": "1.1.0"])])])
            }
            return .object(["ok": true])
        }
        let store = CapabilitiesStore(client: client)
        store.pluginLists = PluginListCache(root: root)
        let reminder = PluginUpdateReminder(defaults: defaults)
        let account = client.account.id

        // Read "default" live (populates recentPluginLists), report "otto" fresh in reminder only, leave "ivy" stale.
        _ = try await store.plugins("default")
        reminder.report(account: account, profile: "otto", list: [Self.plugin("field-notes", version: "2.0.0", to: "2.1.0")])

        let cached = PluginUpdateFlow.cachedLists(store: store, account: account, profiles: ["default", "otto", "ivy"], target: nil, reminder: reminder)
        #expect(cached.lists["default"]?.first?.description == "Clip pages", "uses full in-memory list when available")
        #expect(cached.lists["otto"]?.first?.name == "field-notes" && cached.lists["otto"]?.first?.newVersion == "2.1.0", "falls back to fresh reminder entry")
        #expect(cached.missing == ["ivy"], "only stale profiles need a live read")

        // A plugin mutation invalidates the in-memory list for that profile.
        _ = try await store.plugin(.update(name: "web-clipper", accept: false), profile: "default")
        #expect(store.recentPlugins("default") == nil)
    }

    @Test func checkingPhaseShowsStepDetailAsLine() {
        let update = AddOnUpdate.shared
        update.reset()
        defer { update.reset() }
        let app = AppModel()
        update.beginPlugins(model: app)
        #expect(update.phase == .checking && update.line == nil)
        update.detail(.check, "Checking 3 of 12 bots…")
        #expect(update.line == "Checking 3 of 12 bots…")
    }

    @Test func ownAddOnPluginPagesRouteToTheirAddOnAndNeverShowCommitSHAs() {
        #expect(PluginPageModel.requestedAddOn(for: "hermes-hq-push") == .push)
        #expect(PluginPageModel.requestedAddOn(for: "dispatch-push") == .push)
        #expect(PluginPageModel.requestedAddOn(for: "hermes-hq-browser") == .browser)
        #expect(PluginPageModel.requestedAddOn(for: "dispatch-browser") == .browser)
        #expect(PluginPageModel.requestedAddOn(for: "hermes-hq-proactive") == nil)
        #expect(PluginPageModel.requestedAddOn(for: "web-clipper") == nil)

        #expect(PluginPageModel.updateButtonVersionLabel(for: Self.plugin("hermes-hq-push", version: "0.9.88", to: "d73b1f2")) == PushPolicy.wantedVersion)
        #expect(PluginPageModel.updateButtonVersionLabel(for: Self.plugin("hermes-hq-push", version: PushPolicy.wantedVersion, to: "d73b1f2")) == "the Latest Version",
                "raw commit SHA must never appear in the Update button once at or past wantedVersion")
        #expect(PluginPageModel.updateButtonVersionLabel(for: Self.plugin("hermes-hq-push", version: "0.9.94", to: "0.9.96")) == "0.9.96")
        #expect(PluginPageModel.updateButtonVersionLabel(for: Self.plugin("hermes-hq-browser", version: "3.10.0", to: "d73b1f2")) == BrowserAddOn.wantedVersion)
        #expect(PluginPageModel.updateButtonVersionLabel(for: Self.plugin("hermes-hq-browser", version: BrowserAddOn.wantedVersion, to: "d73b1f2")) == "the Latest Version")
    }

    // MARK: Explicit consent, fail-closed TOCTOU, and transient retries

    @Test func updateOneDefaultsToExplicitConsentAndRetriesTransientGitErrors() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "plugin-smooth-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let client = FakeGatewayClient()
        let seenParams = Mutex<[(accept: Bool?, force: Bool?)]>([])
        let attempts = Mutex(0)
        client.onCall { method, params in
            guard method == "plugins.manage", params["action"]?.string == "update" else { return .object(["ok": true]) }
            seenParams.withLock { $0.append((params["accept_capabilities"]?.bool, params["force"]?.bool)) }
            let n = attempts.withLock { c -> Int in c += 1; return c }
            switch n {
            case 1: throw RPCError(code: 4021, message: "git pull failed: fatal: unable to access 'https://github.com/example/plugin.git/': Connection reset by peer", data: nil)
            case 2: throw RPCError(code: 4021, message: "git fetch failed: RPC failed; HTTP 503 curl 22", data: nil)
            default: return .object(["ok": true, "unchanged": false, "restart_required": false, "gateway_reloaded": true])
            }
        }
        let store = CapabilitiesStore(client: client)
        store.pluginLists = PluginListCache(root: root)
        let item = PluginUpdateFlow.Item(profile: "default", bot: "Hermes", plugin: Self.plugin("web-clipper"))

        let result = await PluginUpdateFlow.updateOne(item, store: store, attempts: 4, retryDelay: .milliseconds(5))
        #expect(result == .done)
        #expect(attempts.withLock { $0 } == 3)
        let recorded = seenParams.withLock { $0 }
        #expect(recorded.count == 3 && recorded.allSatisfy { $0.accept != true && $0.force != true },
                "never sends accept_capabilities or force blindly before explicit user consent")

        // When Hermes asks for capability consent on pass 1, updateOne surfaces `.consent` rather than forcing through.
        client.onCall { method, _ in
            guard method == "plugins.manage" else { return .object(["ok": true]) }
            return .object(["ok": false, "consent_required": true, "delta_lines": .array(["Tools: shell_exec"])])
        }
        let consent = await PluginUpdateFlow.updateOne(item, store: store, attempts: 4, retryDelay: .milliseconds(5))
        #expect(consent == .consent(["Tools: shell_exec"]))

        // When Hermes flags a caution scan on pass 1, updateOne surfaces `.caution` rather than forcing through.
        client.onCall { method, _ in
            guard method == "plugins.manage" else { return .object(["ok": true]) }
            return .object(["ok": false, "scan_blocked": true, "scan_verdict": "caution",
                            "scan_findings": .array([.object(["severity": "medium", "category": "network", "file": "clip.py", "line": 7, "description": "posts data"])])])
        }
        let caution = await PluginUpdateFlow.updateOne(item, store: store, attempts: 4, retryDelay: .milliseconds(5))
        #expect(caution == .caution(["posts data (clip.py)"], found: [PluginScanFinding(severity: "medium", category: "network", file: "clip.py", line: 7)]))

        // Dangerous scans remain blocked even when force is true.
        client.onCall { method, _ in
            guard method == "plugins.manage" else { return .object(["ok": true]) }
            return .object(["ok": false, "scan_blocked": true, "scan_verdict": "dangerous"])
        }
        let blocked = await PluginUpdateFlow.updateOne(item, accept: true, force: true, store: store, attempts: 4, retryDelay: .milliseconds(5))
        #expect(blocked == .failed(PluginUpdateWords.scanBlocked))

        // Transient server error classification never retries permanent refusals.
        #expect(PluginUpdateFlow.isTransientServerError("fatal: unable to access 'https://example.com': Early EOF"))
        #expect(PluginUpdateFlow.isTransientServerError("HTTP 429 Too Many Requests"))
        #expect(!PluginUpdateFlow.isTransientServerError("Plugin 'x' is pinned to abc123"))
        #expect(!PluginUpdateFlow.isTransientServerError("The update declares new Python dependencies (tzdata); run `hermes plugins update x` in a terminal to review them."))
    }

    @Test func addOnConsentFailsClosedOnHeldAndRetriesOnlyTransientErrors() async {
        // parseHeld decodes all three prompt kinds from hermes-hq-push 0.9.58+.
        #expect(PluginUpdateConsent.parseHeld(["kind": "capabilities", "changed": false, "now": ["Tools: clip_page"]])
                == .capabilities(["Tools: clip_page"], changed: false))
        #expect(PluginUpdateConsent.parseHeld(["kind": "findings", "changed": false, "now": [["high", "network", "clip/fetch.py", 12]]])
                == .findings([PluginScanFinding(severity: "high", category: "network", file: "clip/fetch.py", line: 12)], changed: false))
        #expect(PluginUpdateConsent.parseHeld(["kind": "packages", "changed": true, "now": "tzdata"])
                == .packages("tzdata", changed: true))

        // Transient errors (503 start, lock busy, 404 restart) retry with the exact user-approved payload.
        var step = 0
        var postedBodies: [[String: Any]] = []
        let transientCall: PushRegistrar.Call = { path, method, body in
            if method == "POST", path == PushPolicy.route + PluginUpdateConsent.path {
                step += 1
                if let body { postedBodies.append(body) }
                if step == 1 { return (503, nil) }
                return (200, ["job": "job-\(step)"])
            }
            if method == "GET", path.hasPrefix(PushPolicy.route + PluginUpdateConsent.path + "/") {
                let jobId = String(path.split(separator: "/").last ?? "")
                switch jobId {
                case "job-2":
                    return (200, ["state": "failed", "output": "Plugin 'clip' is already being updated by another Hermes process; nothing was changed."])
                case "job-3":
                    return (404, nil)
                default:
                    return (200, ["state": "done", "unchanged": false])
                }
            }
            return (404, nil)
        }
        let approved = PluginUpdateConsent.Approved(packages: "tzdata")
        let retried = await PluginUpdateConsent.applyChecked(
            profile: "default", name: "clip", approved: approved, call: transientCall,
            pollInterval: .milliseconds(2), retryDelay: .milliseconds(2), maxLooks: 10
        )
        #expect(retried.result == .doneNeedsRestart && !retried.unchanged)
        #expect(postedBodies.allSatisfy { ($0["accept_capabilities"] as? Bool) == false && ($0["force"] as? Bool) == false && ($0["packages"] as? String) == "tzdata" },
                "transient retries never mutate or escalate user-approved consent")

        // Every held prompt (capabilities, findings, or changed packages) fails closed on the first job with zero re-POSTs.
        for heldPayload: [String: Any] in [
            ["kind": "capabilities", "changed": false, "now": ["Tools: clip_page"]],
            ["kind": "capabilities", "changed": true, "now": ["Tools: shell_exec"]],
            ["kind": "findings", "changed": false, "now": [["medium", "env", "clip.py", 9]]],
            ["kind": "findings", "changed": true, "now": [["high", "exec", "clip.py", 12]]],
            ["kind": "packages", "changed": true, "now": "tzdata, evilpkg"],
            ["kind": "packages", "changed": false, "now": "evilpkg"],
        ] {
            var posts = 0
            let heldCall: PushRegistrar.Call = { _, method, _ in
                if method == "POST" { posts += 1; return (200, ["job": "held-\(posts)"]) }
                return (200, ["state": "failed", "held": heldPayload])
            }
            let stopped = await PluginUpdateConsent.applyChecked(
                profile: "default", name: "clip", approved: PluginUpdateConsent.Approved(packages: "tzdata"),
                call: heldCall, pollInterval: .milliseconds(2), retryDelay: .milliseconds(2), maxLooks: 5
            )
            #expect(stopped.result == .failed(PluginUpdateWords.changedSince))
            #expect(posts == 1, "must fail closed immediately without echoing server-returned held values")
        }

        // Newly discovered packages (changed == false) when no packages were approved yet return `.computer` for interactive UI consent.
        var pkgPosts = 0
        let discoveredPkgCall: PushRegistrar.Call = { _, method, _ in
            if method == "POST" { pkgPosts += 1; return (200, ["job": "pkg-1"]) }
            return (200, ["state": "failed", "held": ["kind": "packages", "changed": false, "now": "tzdata"]])
        }
        let needsPkgPrompt = await PluginUpdateConsent.applyChecked(
            profile: "default", name: "clip",
            approved: PluginUpdateConsent.Approved(findings: [PluginScanFinding(severity: "medium", category: "env", file: "clip.py", line: 9)]),
            call: discoveredPkgCall, pollInterval: .milliseconds(2), retryDelay: .milliseconds(2), maxLooks: 5
        )
        #expect(needsPkgPrompt.result == .computer(packages: "tzdata"))
        #expect(pkgPosts == 1)

        // Support check retries transient HTTP 503 before reporting availability.
        var statusTries = 0
        let statusCall: PushRegistrar.Call = { _, _, _ in
            statusTries += 1
            return statusTries == 1 ? (503, nil) : (200, ["pluginUpdates": true, "pluginUpdatesChecked": true])
        }
        let support = await PluginUpdateConsent.support(call: statusCall, attempts: 3, retryDelay: .milliseconds(2))
        #expect(support == .init(offered: true, checked: true) && statusTries == 2)
    }

    @Test func reminderClearsComputerHoldsOnUpdateOrClear() throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-clear-\(UUID().uuidString)"))
        let reminder = PluginUpdateReminder(defaults: defaults)
        reminder.report(account: "A", profile: "default", list: [Self.plugin("homeassistant"), Self.plugin("honcho")])
        reminder.noteNeedsComputer(account: "A", name: "homeassistant", to: "1.1.0")
        reminder.noteNeedsComputer(account: "A", name: "honcho", to: "1.1.0")
        #expect(reminder.count == 0)

        // Reporting a plugin as up to date clears its computer hold automatically.
        reminder.report(account: "A", profile: "default", list: [Self.plugin("homeassistant", update: false), Self.plugin("honcho")])
        #expect(!reminder.needsComputer("homeassistant", to: "1.1.0"))
        #expect(reminder.needsComputer("honcho", to: "1.1.0"))

        // Explicit clear restores remaining plugins once add-on support is confirmed.
        reminder.clearNeedsComputer(account: "A")
        #expect(!reminder.needsComputer("honcho", to: "1.1.0") && reminder.names == ["honcho"])
    }

    @Test func confirmedCurrentSuppressesStaleUpdateMarkerUntilTargetChangesOrClears() throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-confirmed-\(UUID().uuidString)"))
        let reminder = PluginUpdateReminder(defaults: defaults)
        let staleGit = PluginInfo(name: "next-prompt", key: "git:next-prompt", version: "0.5.0", description: "",
                                  source: "git", enabled: true, hasDesktopHalf: true, servers: [],
                                  updateAvailable: true, catalogVersion: nil, catalogSha: nil, schema: [],
                                  updateTarget: "75ad1f0a9c8b7d6e5f4a3b2c1d0e9f8a7b6c5d4e")

        reminder.report(account: "A", profile: "delfinio", list: [staleGit])
        reminder.report(account: "A", profile: "lake-city", list: [staleGit])
        #expect(reminder.count == 1 && reminder.names == ["next-prompt"])
        #expect(reminder.showsUpdate(profile: "delfinio", plugin: staleGit))
        #expect(reminder.showsUpdate(profile: "lake-city", plugin: staleGit))

        // Confirming delfinio clears only delfinio; lake-city still counts until confirmed too.
        reminder.noteConfirmedCurrent(account: "A", profile: "delfinio", name: "next-prompt", to: staleGit.newVersion)
        #expect(reminder.count == 1 && reminder.names == ["next-prompt"])
        #expect(!reminder.showsUpdate(profile: "delfinio", plugin: staleGit))
        #expect(reminder.showsUpdate(profile: "lake-city", plugin: staleGit))

        // Confirming lake-city clears the reminder completely.
        reminder.noteConfirmedCurrent(account: "A", profile: "lake-city", name: "next-prompt", to: staleGit.newVersion)
        #expect(reminder.count == 0 && !reminder.badged && reminder.title == nil)
        #expect(!reminder.showsUpdate(profile: "lake-city", plugin: staleGit))

        // Subsequent live list reads returning the exact same stale update_target stay suppressed and persist across launches.
        reminder.report(account: "A", profile: "delfinio", list: [staleGit])
        reminder.report(account: "A", profile: "lake-city", list: [staleGit])
        #expect(reminder.count == 0 && reminder.saved.items.isEmpty)

        let relaunched = PluginUpdateReminder(defaults: defaults)
        relaunched.use(account: "A")
        #expect(relaunched.count == 0 && !relaunched.showsUpdate(profile: "delfinio", plugin: staleGit))

        // A newer upstream commit SHA immediately clears the suppression and re-badges.
        var newerCommit = staleGit
        newerCommit.updateTarget = "99bc2e1a9c8b7d6e5f4a3b2c1d0e9f8a7b6c5d4e"
        relaunched.report(account: "A", profile: "delfinio", list: [newerCommit])
        #expect(relaunched.count == 1 && relaunched.names == ["next-prompt"])
        #expect(relaunched.showsUpdate(profile: "delfinio", plugin: newerCommit))
        #expect(!relaunched.isConfirmedCurrent(profile: "delfinio", name: "next-prompt", to: staleGit.newVersion))

        // When Hermes clears update_available: false, confirmedCurrent clears so a future update_available: true re-shows.
        var cleared = staleGit
        cleared.updateAvailable = false
        cleared.updateTarget = nil
        relaunched.report(account: "A", profile: "lake-city", list: [cleared])
        #expect(!relaunched.isConfirmedCurrent(profile: "lake-city", name: "next-prompt", to: staleGit.newVersion))
        relaunched.report(account: "A", profile: "lake-city", list: [staleGit])
        #expect(relaunched.showsUpdate(profile: "lake-city", plugin: staleGit))

        // Deleted profiles are pruned from confirmedCurrent as well.
        relaunched.noteConfirmedCurrent(account: "A", profile: "gone", name: "next-prompt", to: "75ad1f0")
        relaunched.keep(account: "A", profiles: ["delfinio", "lake-city"])
        #expect(!relaunched.isConfirmedCurrent(profile: "gone", name: "next-prompt", to: "75ad1f0"))

        // Older persisted reminder payloads without confirmedCurrent still decode cleanly.
        let legacy = try JSONDecoder().decode(PluginUpdateReminder.Saved.self, from: Data(#"{"items":{},"read":{}}"#.utf8))
        #expect(legacy.confirmedCurrent == nil)
    }

    @Test func verifyUpdatedClearsStaleReminderWhenRecoveryReturnsUnchangedOrListFails() async throws {
        let defaults = try #require(UserDefaults(suiteName: "plugin-verify-\(UUID().uuidString)"))
        let root = FileManager.default.temporaryDirectory.appending(path: "plugin-verify-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let staleRow: JSONValue = .object([
            "name": "next-prompt", "key": "git:next-prompt", "version": "0.5.0",
            "source": "git", "status": "enabled", "update_available": true,
            "update_target": "75ad1f0a9c8b7d6e5f4a3b2c1d0e9f8a7b6c5d4e",
        ])
        let stalePlugin = try #require(PluginInfo.read(staleRow))

        // Scenario 1: pass 1 ran with unchanged=false, post-update list still reports stale update_available=true,
        // recovery update answers unchanged=true -> verifyUpdated returns [] and suppresses the stale marker in reminder.
        let client = FakeGatewayClient()
        client.onCall { method, params in
            guard method == "plugins.manage" else { return .object(["ok": true]) }
            if params["action"]?.string == "list" {
                return .object(["plugins": .array([staleRow])])
            }
            if params["action"]?.string == "update" {
                return .object(["ok": true, "unchanged": true, "restart_required": false])
            }
            return .object(["ok": true])
        }
        let store = CapabilitiesStore(client: client)
        store.pluginLists = PluginListCache(root: root)
        let reminder = PluginUpdateReminder(defaults: defaults)
        let account = client.account.id
        reminder.report(account: account, profile: "delfinio", list: [stalePlugin])
        #expect(reminder.count == 1)

        let item = PluginUpdateFlow.Item(profile: "delfinio", bot: "Delfinio", plugin: stalePlugin)
        let behind = await PluginUpdateFlow.verifyUpdated(
            done: [item],
            unchanged: [],
            store: store,
            reminder: reminder,
            account: account,
            settleDelay: .zero
        )
        #expect(behind.isEmpty)
        #expect(reminder.count == 0, "stale cadence marker is suppressed so the plugin update badge clears")
        #expect(reminder.isConfirmedCurrent(profile: "delfinio", name: "next-prompt", to: "75ad1f0"))
        // Subsequent list read with the same stale SHA keeps the badge cleared.
        reminder.report(account: account, profile: "delfinio", list: [stalePlugin])
        #expect(reminder.count == 0)

        // Scenario 2: post-update list read fails on every try -> stale pre-update reminder item is cleared and profile marked stale.
        let failingClient = FakeGatewayClient()
        failingClient.onCall { method, params in
            if method == "plugins.manage", params["action"]?.string == "list" {
                throw RPCError.connectionLost("plugins.manage")
            }
            return .object(["ok": true])
        }
        let failingStore = CapabilitiesStore(client: failingClient)
        failingStore.pluginLists = PluginListCache(root: root)
        let reminder2 = PluginUpdateReminder(defaults: defaults)
        let account2 = failingClient.account.id + "-unread"
        let webClipper = Self.plugin("web-clipper", version: "1.4.0", to: "1.5.0")
        reminder2.report(account: account2, profile: "default", list: [webClipper])
        #expect(reminder2.count == 1 && reminder2.isFresh("default"))

        let behind2 = await PluginUpdateFlow.verifyUpdated(
            done: [PluginUpdateFlow.Item(profile: "default", bot: "Hermes", plugin: webClipper)],
            unchanged: [],
            store: failingStore,
            reminder: reminder2,
            account: account2,
            settleDelay: .zero
        )
        #expect(behind2.isEmpty)
        #expect(reminder2.count == 0, "unreadable post-update profile does not leave a stale pre-update badge stuck")
        #expect(!reminder2.isFresh("default"), "unreadable profile is marked stale so the next check re-reads live")
    }
}
