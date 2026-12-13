// OpenClaw-native Voice, TTS (`tts.*` config + `tts.status` + `tts.speak` played via `AudioSessionCoordinator`),
// Realtime Talk (`talk.catalog`, `talk.config`, `talk.voice.{get,set}` + `talk.realtime.*` config),
// and Voice Wake (`voicewake.{get,set}`, `voicewake.routing.get`, live WS sync).
//
// [openclaw-look] The page follows the web Talk page's order: Trigger words, Realtime voice, the Talk form, then HQ's
// own Text-to-speech and Speech preview, then Advanced settings. Nothing has a Save button: a pick saves when it
// changes, a field when it is left, trigger words a moment after typing stops; each card says Saving… then Saved.

import AVFoundation
import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawVoiceSettingsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawVoiceModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.voice, identifier: "openclaw.voice.page", OpenClawVoiceSettingsView(model: model))
        page.retained = [model]
        model.host = page
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        page.onDisappear = { [weak model] in model?.stopAudio() }
        if !DeviceWord.isMac {
            // The round refresh button: in the bar on a phone or an iPad, in the page's head on the Mac.
            let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
                Task { await model?.load() }
            })
            refresh.accessibilityLabel = "Refresh"
            page.navigationItem.rightBarButtonItem = refresh
        }
        return page
    }
}

/// Plays `tts.speak` `audioBase64` through HQ's `AudioSessionCoordinator` (never fighting GPT-Live / Grok Live).
@MainActor
private final class OpenClawTTSPreviewPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var audioGrant: Int?
    private var playToken = 0
    var onStateChange: ((Bool, String?) -> Void)?

    var isPlaying: Bool { player?.isPlaying == true }

    func play(data: Data) {
        stop()
        playToken += 1
        let token = playToken
        onStateChange?(true, nil)
        Task {
            let grant: Int
            do {
                grant = try await AudioSessionCoordinator.shared.acquire(.speech)
            } catch {
                if playToken == token {
                    onStateChange?(false, "Could not activate audio session: \(error.localizedDescription)")
                }
                return
            }
            guard playToken == token else {
                AudioSessionCoordinator.shared.releaseAbandoned(.speech, grant: grant)
                return
            }
            audioGrant = grant
            do {
                let made = try AVAudioPlayer(data: data)
                made.delegate = self
                player = made
                if !made.play() {
                    stop()
                    onStateChange?(false, "Audio player failed to start playback.")
                }
            } catch {
                stop()
                onStateChange?(false, "Could not decode synthesized audio: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        playToken += 1
        player?.stop()
        player = nil
        if let grant = audioGrant {
            audioGrant = nil
            AudioSessionCoordinator.shared.releaseAbandoned(.speech, grant: grant)
        }
        onStateChange?(false, nil)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            guard let current = self.player, ObjectIdentifier(current) == finished else { return }
            self.stop()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failed = ObjectIdentifier(player)
        Task { @MainActor in
            guard let current = self.player, ObjectIdentifier(current) == failed else { return }
            self.stop()
            self.onStateChange?(false, error?.localizedDescription ?? "Audio decode error.")
        }
    }
}

@MainActor @Observable
final class OpenClawVoiceModel {
    struct TTSProviderRow: Identifiable, Hashable {
        var id: String
        var label: String
        var configured: Bool
    }

    struct TTSPersonaRow: Identifiable, Hashable {
        var id: String
        var label: String
        var description: String
        var provider: String
    }

    struct RealtimeProviderInfo: Identifiable, Hashable {
        var id: String
        var label: String
        var configured: Bool
        var models: [String]
        var defaultModel: String?
        var voices: [String]
        var activeVoices: [String]
        var voicesByModel: [String: [String]]

        func voicesFor(model: String) -> [String] {
            if !model.isEmpty, let byM = voicesByModel[model], !byM.isEmpty { return byM }
            if !activeVoices.isEmpty { return activeVoices }
            return voices
        }
    }

    /// What a card says about its last save, beside its name.
    enum SaveMark: Equatable {
        case idle, saving, saved
        case failed(String)
    }

    /// One entry under `talk.providers` (the key itself is never read back, only whether there is one).
    struct TalkProviderEntry: Identifiable, Hashable {
        var id: String
        var hasKey: Bool
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let audioPlayer = OpenClawTTSPreviewPlayer()
    /// The page's controller: pushed pages (a Talk group on a phone, Config) go on its stack.
    @ObservationIgnored weak var host: UIViewController?
    /// Saves run one after another, so a second pick never writes against the first one's stale hash.
    @ObservationIgnored private var saveChain: Task<Void, Never>?
    /// The trigger list the gateway last gave or took: typing saves only when the list differs from it.
    @ObservationIgnored private var wakeSyncedTriggers: [String] = []

    var loading = false
    var busy = false
    var isPlayingAudio = false
    var synthesizing = false
    var errorMessage: String?
    var noticeMessage: String?

    // Per-section load errors (never silently swallowed via `try?`)
    var configError: String?
    var ttsError: String?
    var talkError: String?
    var wakeError: String?

    // Per-card save marks
    var wakeSave: SaveMark = .idle
    var realtimeSave: SaveMark = .idle
    var talkFormSave: SaveMark = .idle
    var ttsSave: SaveMark = .idle

    // TTS status & editable `tts.*` config (single source of truth; avoids conflicting prefs writes)
    var configBaseHash: String?
    var ttsAutoExplicitlySet = false
    var ttsAutoMode = "off" // off | always | inbound | tagged
    var ttsProviderDraft = "" // "" = default
    var ttsPersonaDraft = "" // "" = default
    var ttsEffectiveProvider: String?
    var ttsFallbackProviders: [String] = []
    var ttsProviders: [TTSProviderRow] = []
    var ttsPersonas: [TTSPersonaRow] = []
    var testSpeakText = "Hello from OpenClaw."
    /// "Playing synthesized preview from …" while the preview plays (the Speech preview card's last row).
    var previewNote: String?

    // Realtime Talk (`talk.catalog`, `talk.config`, `talk.voice.{get,set}`)
    var talkModes: [String] = []
    var talkRealtimeProviders: [RealtimeProviderInfo] = []
    var talkCatalogActiveProvider: String?
    /// `talk.catalog`'s `realtime.ready` (nil when the gateway did not say).
    var talkRealtimeReady: Bool?
    var talkProviderDraft = "" // "" = Auto
    var talkModelDraft = ""
    var talkSpeakerVoiceDraft = ""
    var liveSessionVoice: String?

    // The Talk form (`talk.provider`, `talk.providers.*`, `talk.realtime.{brain,mode}`, `talk.speechLocale`)
    var talkActiveProviderDraft = ""
    var talkSpeechLocaleDraft = ""
    var talkBrainDraft = "" // agent-consult | direct-tools | none ("" = unset)
    var talkModeDraft = "" // realtime | stt-tts | transcription ("" = unset)
    var talkProviderEntries: [TalkProviderEntry] = []
    var talkRealtimeProviderIds: [String] = []

    // Voice Wake (`voicewake.{get,set}`, `voicewake.routing.get`)
    var wakeLoaded = false
    var wakeTriggersText = ""
    var wakeRoutingSummary: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
        audioPlayer.onStateChange = { [weak self] playing, err in
            self?.isPlayingAudio = playing
            if !playing { self?.previewNote = nil }
            if let err { self?.errorMessage = err }
        }
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "config.patch")
    }

    var canEditConfig: Bool { isAdmin && configBaseHash != nil && configError == nil }

    var canWriteVoice: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "tts.speak")
    }

    var canControlTalk: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.talk", method: "talk.voice.set")
    }

    /// The active Talk session can take the picked voice now.
    var canApplyLiveVoice: Bool {
        canControlTalk && !talkSpeakerVoiceDraft.isEmpty && handshake?.supportsMethod("talk.voice.set") != false
    }

    var selectedRealtimeProvider: RealtimeProviderInfo? {
        let targetId = talkProviderDraft.isEmpty ? (talkCatalogActiveProvider ?? "") : talkProviderDraft
        return talkRealtimeProviders.first(where: { $0.id == targetId }) ?? talkRealtimeProviders.first
    }

    var availableRealtimeModels: [String] {
        selectedRealtimeProvider?.models ?? []
    }

    var availableRealtimeVoices: [String] {
        let m = talkModelDraft.isEmpty ? (selectedRealtimeProvider?.defaultModel ?? "") : talkModelDraft
        return selectedRealtimeProvider?.voicesFor(model: m) ?? []
    }

    var hasUnsupportedSpeakerVoice: Bool {
        guard !talkSpeakerVoiceDraft.isEmpty else { return false }
        let voices = availableRealtimeVoices
        return !voices.isEmpty && !voices.contains(talkSpeakerVoiceDraft)
    }

    /// Realtime voice can run: what the catalog says, or whether the provider in use has credentials.
    var realtimeReady: Bool {
        talkRealtimeReady ?? (selectedRealtimeProvider?.configured ?? false)
    }

    var wakeValidation: OpenClawVoiceWakeValidator.ValidationResult {
        OpenClawVoiceWakeValidator.parseLines(wakeTriggersText)
    }

    func stopAudio() {
        audioPlayer.stop()
    }

    // MARK: Pushed pages

    func push(_ controller: UIViewController) {
        host?.navigationController?.pushViewController(controller, animated: true)
    }

    /// The Config page, for the talk keys this page does not draw.
    func openConfig() {
        push(OpenClawConfigScreen.make(client: client, account: account))
    }

    // MARK: Loading

    func load() async {
        loading = true
        errorMessage = nil
        ttsError = nil
        talkError = nil
        wakeError = nil
        defer { loading = false }

        // Authoritative config (`tts.*` and `talk.*`)
        do {
            let snap = try await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12))
            configBaseHash = snap.hash
            configError = snap.hash == nil ? "Reload to get the latest voice configuration before editing." : nil
            let ttsCfg = snap.effectiveConfig["tts"]
            if let auto = RosterText.trimmed(ttsCfg?["auto"]) {
                ttsAutoMode = auto
                ttsAutoExplicitlySet = true
            } else if let enabled = ttsCfg?["enabled"]?.bool {
                ttsAutoMode = enabled ? "always" : "off"
                ttsAutoExplicitlySet = true
            } else {
                ttsAutoMode = "off"
                ttsAutoExplicitlySet = false
            }
            ttsProviderDraft = RosterText.trimmed(ttsCfg?["provider"]) ?? ""
            ttsPersonaDraft = RosterText.trimmed(ttsCfg?["persona"]) ?? ""

            let talkCfg = snap.effectiveConfig["talk"]
            let rtCfg = talkCfg?["realtime"]
            talkProviderDraft = RosterText.trimmed(rtCfg?["provider"]) ?? ""
            talkModelDraft = RosterText.trimmed(rtCfg?["model"]) ?? ""
            talkSpeakerVoiceDraft = RosterText.trimmed(rtCfg?["speakerVoice"]) ?? ""
            talkBrainDraft = RosterText.trimmed(rtCfg?["brain"]) ?? ""
            talkModeDraft = RosterText.trimmed(rtCfg?["mode"]) ?? ""
            talkActiveProviderDraft = RosterText.trimmed(talkCfg?["provider"]) ?? ""
            talkSpeechLocaleDraft = RosterText.trimmed(talkCfg?["speechLocale"]) ?? ""
            let entries = talkCfg?["providers"]?.object ?? [:]
            talkProviderEntries = entries.keys.sorted().map { id in
                let key = entries[id]?["apiKey"]
                return TalkProviderEntry(id: id, hasKey: key != nil && key?.isNull == false)
            }
            talkRealtimeProviderIds = (rtCfg?["providers"]?.object ?? [:]).keys.sorted()
        } catch {
            if !Task.isCancelled { configError = OpenClawErrors.message(for: error) }
        }

        // TTS runtime facts (`tts.status`)
        do {
            let st = try await client.openClawNativeRequest("tts.status", params: .object([:]), timeout: .seconds(15))
            if configBaseHash == nil, let auto = RosterText.trimmed(st["auto"]) {
                ttsAutoMode = auto
            }
            ttsEffectiveProvider = RosterText.trimmed(st["provider"])
            ttsFallbackProviders = (st["fallbackProviders"]?.array ?? []).compactMap(\.string)
            ttsProviders = (st["providerStates"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string, !id.isEmpty else { return nil }
                return TTSProviderRow(
                    id: id,
                    label: RosterText.trimmed(p["label"]) ?? id.capitalized,
                    configured: p["configured"]?.bool ?? false
                )
            }
            ttsPersonas = (st["personas"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string, !id.isEmpty else { return nil }
                return TTSPersonaRow(
                    id: id,
                    label: RosterText.trimmed(p["label"]) ?? id.capitalized,
                    description: RosterText.trimmed(p["description"]) ?? "",
                    provider: RosterText.trimmed(p["provider"]) ?? ""
                )
            }
        } catch {
            ttsError = OpenClawErrors.message(for: error)
        }

        // Talk catalog (`talk.catalog` needs only `operator.read`!) + `talk.config` + `talk.voice.get`
        do {
            let cat = try await client.openClawNativeRequest("talk.catalog", params: .object([:]), timeout: .seconds(15))
            talkModes = cat["modes"]?.array?.compactMap(\.string) ?? []
            talkRealtimeReady = cat["realtime"]?["ready"]?.bool
            talkCatalogActiveProvider = RosterText.trimmed(cat["realtime"]?["activeProvider"])
                ?? RosterText.trimmed(cat["speech"]?["activeProvider"])
            talkRealtimeProviders = (cat["realtime"]?["providers"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string, !id.isEmpty else { return nil }
                var byModel: [String: [String]] = [:]
                if let map = p["voicesByModel"]?.object {
                    for (mk, mv) in map {
                        byModel[mk] = (mv.array ?? []).compactMap(\.string)
                    }
                }
                return RealtimeProviderInfo(
                    id: id,
                    label: RosterText.trimmed(p["label"]) ?? id.capitalized,
                    configured: p["configured"]?.bool ?? false,
                    models: (p["models"]?.array ?? []).compactMap(\.string),
                    defaultModel: RosterText.trimmed(p["defaultModel"]),
                    voices: (p["voices"]?.array ?? []).compactMap(\.string),
                    activeVoices: (p["activeVoices"]?.array ?? []).compactMap(\.string),
                    voicesByModel: byModel
                )
            }
        } catch {
            talkError = OpenClawErrors.message(for: error)
        }

        if let cfg = try? await client.openClawNativeRequest("talk.config", params: .object([:]), timeout: .seconds(12)) {
            let rt = cfg["config"]?["talk"]?["realtime"]
            if talkProviderDraft.isEmpty, let p = RosterText.trimmed(rt?["provider"]) { talkProviderDraft = p }
            if talkModelDraft.isEmpty, let m = RosterText.trimmed(rt?["model"]) { talkModelDraft = m }
            if talkSpeakerVoiceDraft.isEmpty, let v = RosterText.trimmed(rt?["speakerVoice"]) { talkSpeakerVoiceDraft = v }
        }

        if canControlTalk, handshake?.supportsMethod("talk.voice.get") != false,
           let voiceRes = try? await client.openClawNativeRequest("talk.voice.get", params: .object([:]), timeout: .seconds(10)) {
            liveSessionVoice = RosterText.trimmed(voiceRes["voice"] ?? voiceRes["speakerVoice"])
        }

        // Voice Wake (`voicewake.get` + `voicewake.routing.get`)
        do {
            let wake = try await client.openClawNativeRequest("voicewake.get", params: .object([:]), timeout: .seconds(15))
            let triggers = wake["triggers"]?.array?.compactMap(\.string) ?? []
            // What is being typed stays: the box takes the gateway's list only while it holds no unsaved edit.
            let typed = wakeValidation.triggers
            if typed == wakeSyncedTriggers, typed != triggers || wakeTriggersText.isEmpty {
                wakeTriggersText = triggers.joined(separator: "\n")
            }
            wakeSyncedTriggers = triggers
            wakeLoaded = true
        } catch {
            wakeError = OpenClawErrors.message(for: error)
        }

        if handshake?.supportsMethod("voicewake.routing.get") != false,
           let routeRes = try? await client.openClawNativeRequest("voicewake.routing.get", params: .object([:]), timeout: .seconds(10)),
           let cfg = routeRes["config"]?.object {
            let mode = RosterText.trimmed(cfg["mode"]) ?? RosterText.trimmed(cfg["strategy"])
            let target = RosterText.trimmed(cfg["agentId"]) ?? RosterText.trimmed(cfg["defaultAgentId"])
            let summary = [mode.map { "Mode: \($0)" }, target.map { "Agent: \($0)" }].compactMap { $0 }.joined(separator: " · ")
            wakeRoutingSummary = summary.isEmpty ? nil : summary
        }
    }

    // MARK: Saving TTS & Talk via `config.patch` (`tts.*`, `talk.*`)

    private func queued(_ work: @escaping @MainActor @Sendable () async -> Void) async {
        let previous = saveChain
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        saveChain = task
        await task.value
    }

    /// One `config.patch`, then a fresh read. Returns the error's words when the gateway refused it.
    private func patchConfig(_ patchObject: JSONValue, note: String) async -> String? {
        busy = true
        defer { busy = false }
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patchObject, note: note, baseHash: configBaseHash)
            await load()
            return nil
        } catch {
            return OpenClawErrors.message(for: error)
        }
    }

    func saveTTSConfig() async {
        await queued { [self] in
            ttsSave = .saving
            var ttsObj: [String: JSONValue] = [
                "provider": ttsProviderDraft.isEmpty ? .null : .string(ttsProviderDraft),
                "persona": ttsPersonaDraft.isEmpty ? .null : .string(ttsPersonaDraft),
            ]
            if ttsAutoExplicitlySet || ttsAutoMode != "off" {
                ttsObj["auto"] = .string(ttsAutoMode)
            }
            let failure = await patchConfig(.object(["tts": .object(ttsObj)]), note: "tts: update auto/provider/persona")
            ttsSave = failure.map(SaveMark.failed) ?? .saved
        }
    }

    /// `talk.realtime.{provider,model,speakerVoice}`: the Realtime voice card's picks (and the same three fields of
    /// the Talk form, which then shows the mark).
    func saveTalkConfig(fromForm: Bool = false) async {
        await queued { [self] in
            if fromForm { talkFormSave = .saving } else { realtimeSave = .saving }
            let rtObj: [String: JSONValue] = [
                "provider": talkProviderDraft.isEmpty ? .null : .string(talkProviderDraft),
                "model": talkModelDraft.isEmpty ? .null : .string(talkModelDraft),
                "speakerVoice": talkSpeakerVoiceDraft.isEmpty ? .null : .string(talkSpeakerVoiceDraft),
            ]
            let failure = await patchConfig(.object(["talk": .object(["realtime": .object(rtObj)])]),
                                            note: "talk: update realtime provider/model/speakerVoice")
            let mark = failure.map(SaveMark.failed) ?? .saved
            if fromForm { talkFormSave = mark } else { realtimeSave = mark }
        }
    }

    /// Picking a provider drops the model and voice kept for the last one, as the web page does.
    func chooseRealtimeProvider(_ id: String) async {
        guard id != talkProviderDraft else { return }
        talkProviderDraft = id
        talkModelDraft = ""
        talkSpeakerVoiceDraft = ""
        await saveTalkConfig()
    }

    /// The Talk form's own keys: `talk.provider`, `talk.speechLocale`, `talk.realtime.brain`, `talk.realtime.mode`.
    func saveTalkForm() async {
        await queued { [self] in
            // Without the config in hand the fields are blank, and saving them would clear what is set.
            guard configBaseHash != nil else {
                talkFormSave = .failed("The gateway's config has not loaded yet. Refresh, then try again.")
                return
            }
            talkFormSave = .saving
            let provider = talkActiveProviderDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let locale = talkSpeechLocaleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let patch: JSONValue = .object(["talk": .object([
                "provider": provider.isEmpty ? .null : .string(provider),
                "speechLocale": locale.isEmpty ? .null : .string(locale),
                "realtime": .object([
                    "brain": talkBrainDraft.isEmpty ? .null : .string(talkBrainDraft),
                    "mode": talkModeDraft.isEmpty ? .null : .string(talkModeDraft),
                ]),
            ])])
            let failure = await patchConfig(patch, note: "talk: update provider/speechLocale/brain/mode")
            talkFormSave = failure.map(SaveMark.failed) ?? .saved
        }
    }

    /// Adds an entry under `talk.providers`, or gives one a new API key.
    func setTalkProviderKey(_ id: String, apiKey: String) async {
        let name = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !key.isEmpty else { return }
        await queued { [self] in
            talkFormSave = .saving
            let patch: JSONValue = .object(["talk": .object(["providers": .object([name: .object(["apiKey": .string(key)])])])])
            let failure = await patchConfig(patch, note: "talk: set provider entry \(name)")
            talkFormSave = failure.map(SaveMark.failed) ?? .saved
        }
    }

    func removeTalkProviderEntry(_ id: String) async {
        await queued { [self] in
            talkFormSave = .saving
            let patch: JSONValue = .object(["talk": .object(["providers": .object([id: .null])])])
            let failure = await patchConfig(patch, note: "talk: remove provider entry \(id)")
            talkFormSave = failure.map(SaveMark.failed) ?? .saved
        }
    }

    func setLiveTalkVoice(_ voice: String) async {
        let trimmed = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("talk.voice.set", params: .object([
                "voice": .string(trimmed),
            ]), timeout: .seconds(15))
            liveSessionVoice = trimmed
            noticeMessage = "Updated live Talk voice to \(trimmed)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: TTS Audio Preview (`tts.speak` -> `audioBase64` -> `AudioSessionCoordinator` + `AVAudioPlayer`)

    func testSpeak() async {
        if isPlayingAudio {
            stopAudio()
            return
        }
        let text = testSpeakText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !synthesizing else { return }
        synthesizing = true
        errorMessage = nil
        noticeMessage = nil
        defer { synthesizing = false }

        do {
            let res = try await client.openClawNativeRequest("tts.speak", params: .object([
                "text": .string(text),
            ]), timeout: .seconds(30))
            let prov = RosterText.trimmed(res["provider"]) ?? "gateway"
            guard let b64 = res["audioBase64"]?.string, !b64.isEmpty,
                  let audioData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  !audioData.isEmpty else {
                errorMessage = "Gateway (\(prov)) returned no playable audio data."
                return
            }
            audioPlayer.play(data: audioData)
            previewNote = "Playing synthesized preview from \(prov)…"
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Voice Wake (`voicewake.set`)

    /// A moment after typing stops: saves the list when it differs from the gateway's and passes HQ's checks.
    func autosaveWakeTriggers() async {
        guard canWriteVoice, wakeLoaded else { return }
        let checked = wakeValidation
        guard checked.error == nil, checked.triggers != wakeSyncedTriggers else { return }
        await queued { [self] in
            guard wakeValidation.triggers != wakeSyncedTriggers else { return }
            await saveWakeTriggers()
        }
    }

    func saveWakeTriggers() async {
        let checked = wakeValidation
        if let err = checked.error {
            wakeSave = .failed(err)
            return
        }
        wakeSave = .saving
        noticeMessage = nil
        do {
            let res = try await client.openClawNativeRequest("voicewake.set", params: .object([
                "triggers": .array(checked.triggers.map(JSONValue.string)),
            ]), timeout: .seconds(15))
            let updated = res["triggers"]?.array?.compactMap(\.string) ?? checked.triggers
            wakeSyncedTriggers = updated
            // The box is left alone while it says what was saved (a new line being typed stays); it takes the
            // gateway's list when that differs (the defaults coming back).
            if wakeValidation.triggers == checked.triggers, updated != checked.triggers {
                wakeTriggersText = updated.joined(separator: "\n")
            }
            wakeSave = wakeValidation.triggers == updated ? .saved : .idle
            if checked.willRestoreDefaults {
                noticeMessage = "The list was empty, so the gateway restored its default trigger words."
            }
        } catch {
            wakeSave = .failed(OpenClawErrors.message(for: error))
        }
    }
}

// MARK: - Page

struct OpenClawVoiceSettingsView: View {
    @Bindable var model: OpenClawVoiceModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var providerSettingsOpen = false
    @State private var realtimeOpen = false
    @State private var advancedOpen = false

    private var wide: Bool { sizeClass == .regular }

    private static let triggerRule: String = {
        let most = OpenClawVoiceWakeValidator.maxPhrases
        let longest = OpenClawVoiceWakeValidator.maxPhraseUTF16
        return "One per line, up to \(most) phrases of \(longest) characters each. All connected devices share this list. Clear it to restore defaults."
    }()
    private static let realtimeNote = "Choose the provider, model, and voice for live conversations with your agent."

    var body: some View {
        OCPage {
            OCPageHead(
                subtitle: "Configure realtime voice providers, models, and speaker voices.",
                learnMore: URL(string: "https://docs.openclaw.ai/nodes/talk"),
                helpIdentifier: "openclaw.voice.learnmore"
            ) {
                if DeviceWord.isMac {
                    Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
                        .ocButton(.secondary, iconOnly: true)
                        .accessibilityLabel("Refresh")
                }
            }
            strips
            triggerSection
            realtimeSection
            talkSection
            ttsSection
            previewSection
            OCFold("Advanced settings", isOpen: $advancedOpen) {
                Button { model.openConfig() } label: {
                    OCRow("Open Config", subtitle: "The other talk settings are on the Config page.", chevron: true)
                }
                .ocPress()
            }
        }
        .refreshable { await model.load() }
        .task(id: model.wakeTriggersText) {
            // Trigger words save on their own once typing has stopped for a moment.
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            Task { await model.autosaveWakeTriggers() }
        }
        .onOpenClawEvents(client: model.client, matching: [
            "voicewake.changed", "voicewake.routing.changed", "config.changed", "talk.mode", "talk.voice.change",
        ]) { _ in
            await model.load()
        }
    }

    @ViewBuilder private var strips: some View {
        if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
        if let err = model.errorMessage { OCNotice(err, tone: .bad) }
        if !model.isAdmin {
            OCNotice("Changing voice providers and speech settings requires admin access.", systemImage: "lock")
        } else if let error = model.configError {
            OCNotice(error, tone: .bad) {
                Button("Try Again") { Task { await model.load() } }.ocButton().disabled(model.loading)
            }
        }
    }

    // MARK: Trigger words

    private var triggerSection: some View {
        OCSection("Trigger words") {
            OCCard {
                OCHint(Self.triggerRule)
                if wide {
                    HStack(alignment: .center, spacing: dp(12)) {
                        triggerBox
                        VoiceSaveMark(state: model.wakeSave)
                    }
                } else {
                    triggerBox
                    VoiceSaveMark(state: model.wakeSave)
                }
                triggerProblems
                if let routing = model.wakeRoutingSummary { OCHint("Routing: \(routing)") }
            }
        }
    }

    /// The box hugs its lines: room for three, growing a line at a time to about eight, then it scrolls.
    private var triggerBoxHeight: CGFloat {
        let lines = model.wakeTriggersText.split(separator: "\n", omittingEmptySubsequences: false).count
        return dp(min(160, max(64, CGFloat(lines) * 18 + 22)))
    }

    private var triggerBox: some View {
        TextEditor(text: $model.wakeTriggersText)
            .font(OCLook.mono)
            .foregroundStyle(Color.hqLabel)
            .scrollContentBackground(.hidden)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(4))
            .frame(height: triggerBoxHeight)
            .ocFieldBack()
            .disabled(!model.canWriteVoice || !model.wakeLoaded)
            .accessibilityLabel("Trigger words")
            .accessibilityIdentifier("openclaw.voice.triggers")
    }

    @ViewBuilder private var triggerProblems: some View {
        let validation = model.wakeValidation
        if let problem = validation.error {
            VoiceRedLine(text: problem)
        } else if case .failed(let message) = model.wakeSave {
            VoiceRedLine(text: "Could not save. \(message)")
        }
        if let wakeErr = model.wakeError {
            VoiceRedLine(text: wakeErr)
            Button("Try Again") { Task { await model.load() } }.ocButton().disabled(model.loading)
        } else if model.loading && !model.wakeLoaded {
            ProgressView("Loading trigger words…").controlSize(.small)
        }
    }

    // MARK: Realtime voice

    private var realtimeSection: some View {
        VoiceSection(title: "Realtime voice", hint: Self.realtimeNote) {
            VoiceSaveMark(state: model.realtimeSave)
        } content: {
            OCRows {
                statusRow
                VoiceRow(title: "Provider", subtitle: "Auto picks the first provider with working credentials.", stacked: true) {
                    VoiceChoice(label: "Provider", options: realtimeProviderOptions, selection: realtimeProviderPick)
                        .disabled(!model.canEditConfig)
                }
                VoiceRow(title: "Model", subtitle: wide ? "Realtime voice model for browser Talk sessions." : nil, stacked: false) {
                    realtimeModelControl.disabled(!model.canEditConfig)
                }
                VoiceRow(title: "Speaker voice",
                         subtitle: wide ? "Voice used for spoken replies. GPT-Live locks the voice once a call starts."
                             : "GPT-Live locks the voice once a call starts.",
                         stacked: false) {
                    realtimeVoiceControl.disabled(!model.canEditConfig)
                }
                if model.hasUnsupportedSpeakerVoice {
                    VoiceCardLine(text: "The voice \"\(model.talkSpeakerVoiceDraft)\" is not supported by the chosen model or provider.",
                                  tone: .warn)
                }
                if !model.talkModes.isEmpty || model.liveSessionVoice != nil || model.canApplyLiveVoice {
                    liveVoiceRow
                }
                if case .failed(let message) = model.realtimeSave {
                    VoiceCardLine(text: "Could not save. \(message)", tone: .bad)
                }
                if let talkErr = model.talkError { VoiceCardLine(text: talkErr, tone: .bad) }
            }
        }
    }

    private var statusRow: some View {
        let checking = model.loading && model.talkCatalogActiveProvider == nil && model.talkError == nil
        let word = checking ? "Checking…" : (model.talkError != nil ? "Unavailable" : (model.realtimeReady ? "Ready" : "Not configured"))
        let tone: OCTone = checking || model.talkError != nil ? .neutral : (model.realtimeReady ? .ok : .warn)
        let line = model.talkCatalogActiveProvider.map { "Active provider: \($0)" }
        return OCRow("Status", subtitle: line, trailing: {
            HStack(spacing: dp(6)) {
                OCDot(tone)
                Text(word).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            }
        })
        .accessibilityElement(children: .combine)
    }

    private var realtimeProviderOptions: [VoiceOption] {
        var options: [VoiceOption] = model.talkRealtimeProviders.map { (title: $0.label, value: $0.id) }
        options.append((title: "Auto", value: ""))
        return options
    }

    private var realtimeModelOptions: [VoiceOption] {
        var options: [VoiceOption] = [(title: "Provider default", value: "")]
        let models = model.availableRealtimeModels
        options.append(contentsOf: models.map { (title: $0, value: $0) })
        let saved = model.talkModelDraft
        if !saved.isEmpty, !models.contains(saved) { options.append((title: saved, value: saved)) }
        return options
    }

    private var realtimeVoiceOptions: [VoiceOption] {
        var options: [VoiceOption] = [(title: "Provider default", value: "")]
        options.append(contentsOf: model.availableRealtimeVoices.map { (title: $0, value: $0) })
        if model.hasUnsupportedSpeakerVoice {
            options.append((title: "\(model.talkSpeakerVoiceDraft) (unsupported)", value: model.talkSpeakerVoiceDraft))
        }
        return options
    }

    private var ttsProviderOptions: [VoiceOption] {
        var options: [VoiceOption] = [(title: "Gateway default", value: "")]
        for provider in model.ttsProviders {
            options.append((title: provider.configured ? provider.label : "\(provider.label) (not configured)", value: provider.id))
        }
        return options
    }

    private var ttsPersonaOptions: [VoiceOption] {
        var options: [VoiceOption] = [(title: "Default", value: "")]
        options.append(contentsOf: model.ttsPersonas.map { (title: $0.label, value: $0.id) })
        return options
    }

    private static let ttsAutoOptions: [VoiceOption] = [
        (title: "Off", value: "off"), (title: "Always", value: "always"),
        (title: "Inbound", value: "inbound"), (title: "Tagged", value: "tagged"),
    ]

    private var realtimeProviderPick: Binding<String> {
        Binding(get: { model.talkProviderDraft }, set: { next in Task { await model.chooseRealtimeProvider(next) } })
    }

    @ViewBuilder private var realtimeModelControl: some View {
        if model.availableRealtimeModels.isEmpty {
            VoiceCommitField(prompt: "Provider default", text: $model.talkModelDraft, mono: true) {
                Task { await model.saveTalkConfig() }
            }
            .frame(width: dp(wide ? 220 : 150))
        } else {
            VoiceMenu(label: "Model", options: realtimeModelOptions,
                      selection: Binding(get: { model.talkModelDraft }, set: { next in
                          guard next != model.talkModelDraft else { return }
                          model.talkModelDraft = next
                          Task { await model.saveTalkConfig() }
                      }))
        }
    }

    @ViewBuilder private var realtimeVoiceControl: some View {
        if model.availableRealtimeVoices.isEmpty {
            VoiceCommitField(prompt: "Provider default", text: $model.talkSpeakerVoiceDraft, mono: false) {
                Task { await model.saveTalkConfig() }
            }
            .frame(width: dp(wide ? 220 : 150))
        } else {
            VoiceMenu(label: "Speaker voice", options: realtimeVoiceOptions,
                      selection: Binding(get: { model.talkSpeakerVoiceDraft }, set: { next in
                          guard next != model.talkSpeakerVoiceDraft else { return }
                          model.talkSpeakerVoiceDraft = next
                          Task { await model.saveTalkConfig() }
                      }))
        }
    }

    private var liveVoiceRow: some View {
        VoiceRow(title: "Active live voice",
                 subtitle: model.talkModes.isEmpty ? nil : "Supported modes: \(model.talkModes.joined(separator: ", "))",
                 stacked: !wide) {
            HStack(spacing: dp(10)) {
                if let voice = model.liveSessionVoice {
                    Text(voice).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                }
                if model.canApplyLiveVoice {
                    Button("Apply voice to active Talk session") {
                        Task { await model.setLiveTalkVoice(model.talkSpeakerVoiceDraft) }
                    }
                    .ocButton()
                    .disabled(model.busy)
                }
            }
        }
    }

    // MARK: The Talk form

    private var talkSection: some View {
        VoiceSection(title: "Talk", hint: "Voice and speech settings") {
            VoiceSaveMark(state: model.talkFormSave)
        } content: {
            OCRows {
                VoiceRow(title: "Talk Active Provider", subtitle: "Active Talk provider id (for example \"acme-speech\").", stacked: false) {
                    VoiceCommitField(prompt: "", text: $model.talkActiveProviderDraft, mono: false) {
                        Task { await model.saveTalkForm() }
                    }
                    .frame(width: dp(wide ? 240 : 112))
                    .disabled(!model.canEditConfig)
                }
                talkGroupHead(.providerSettings, isOpen: $providerSettingsOpen)
                if wide && providerSettingsOpen { VoiceTalkGroupRows(model: model, group: .providerSettings, indented: true, wide: true) }
                talkGroupHead(.realtime, isOpen: $realtimeOpen)
                if wide && realtimeOpen { VoiceTalkGroupRows(model: model, group: .realtime, indented: true, wide: true) }
                VoiceRow(title: "Talk Speech Locale",
                         subtitle: wide
                             ? "BCP 47 locale id for Talk speech recognition on device nodes, for example \"ru-RU\". Leave unset to use each device default."
                             : "BCP 47 locale id, for example \"ru-RU\".",
                         stacked: false) {
                    VoiceCommitField(prompt: wide ? "Device default" : "Default", text: $model.talkSpeechLocaleDraft, mono: false) {
                        Task { await model.saveTalkForm() }
                    }
                    .frame(width: dp(wide ? 240 : 112))
                    .disabled(!model.canEditConfig)
                }
                if case .failed(let message) = model.talkFormSave {
                    VoiceCardLine(text: "Could not save. \(message)", tone: .bad)
                }
            }
        }
    }

    /// A group of the form: it unfolds inside the card in a wide pane and opens as a pushed page on a phone.
    private func talkGroupHead(_ group: VoiceTalkGroup, isOpen: Binding<Bool>) -> some View {
        Button {
            if wide {
                if HQMotion.reduced { isOpen.wrappedValue.toggle() }
                else { withAnimation(.easeOut(duration: HQMotion.fade)) { isOpen.wrappedValue.toggle() } }
            } else {
                let page = MorePageController(title: group.title, identifier: group.identifier, VoiceTalkGroupPage(model: model, group: group))
                model.push(page)
            }
        } label: {
            OCRow(group.title, subtitle: wide ? group.wideNote : group.note, trailing: {
                Image(systemName: "chevron.right")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .rotationEffect(.degrees(wide && isOpen.wrappedValue ? 90 : 0))
                    .accessibilityHidden(true)
            })
        }
        .ocPress()
        .accessibilityValue(wide ? (isOpen.wrappedValue ? "Open" : "Closed") : "")
    }

    // MARK: Text-to-speech

    private var ttsSection: some View {
        OCSection("Text-to-speech") {
            VoiceSaveMark(state: model.ttsSave)
        } content: {
            OCRows {
                VoiceRow(title: "Auto mode",
                         subtitle: "When replies are spoken without being asked. Saving keeps the inbound and tagged modes.",
                         stacked: !wide) {
                    VoiceChoice(label: "Auto mode", options: Self.ttsAutoOptions, selection: ttsAutoPick)
                        .disabled(!model.canEditConfig)
                }
                VoiceRow(title: "Provider", subtitle: nil, stacked: false) {
                    VoiceMenu(label: "Provider", options: ttsProviderOptions, selection: ttsProviderPick)
                        .disabled(!model.canEditConfig)
                }
                if !model.ttsPersonas.isEmpty {
                    VoiceRow(title: "Persona", subtitle: nil, stacked: false) {
                        VoiceMenu(label: "Persona", options: ttsPersonaOptions, selection: ttsPersonaPick)
                            .disabled(!model.canEditConfig)
                    }
                }
                if model.ttsEffectiveProvider != nil || !model.ttsFallbackProviders.isEmpty {
                    OCRow("Effective provider",
                          subtitle: model.ttsFallbackProviders.isEmpty ? nil : "Fallbacks: \(model.ttsFallbackProviders.joined(separator: ", "))",
                          value: model.ttsEffectiveProvider)
                }
                if case .failed(let message) = model.ttsSave {
                    VoiceCardLine(text: "Could not save. \(message)", tone: .bad)
                }
                if let ttsErr = model.ttsError { VoiceCardLine(text: ttsErr, tone: .bad) }
            }
        }
    }

    // The text-to-speech picks: each saves as it changes.
    private var ttsAutoPick: Binding<String> {
        Binding(get: { model.ttsAutoMode }, set: { next in
            guard next != model.ttsAutoMode else { return }
            model.ttsAutoMode = next
            Task { await model.saveTTSConfig() }
        })
    }

    private var ttsProviderPick: Binding<String> {
        Binding(get: { model.ttsProviderDraft }, set: { next in
            guard next != model.ttsProviderDraft else { return }
            model.ttsProviderDraft = next
            Task { await model.saveTTSConfig() }
        })
    }

    private var ttsPersonaPick: Binding<String> {
        Binding(get: { model.ttsPersonaDraft }, set: { next in
            guard next != model.ttsPersonaDraft else { return }
            model.ttsPersonaDraft = next
            Task { await model.saveTTSConfig() }
        })
    }

    // MARK: Speech preview

    private var previewSection: some View {
        OCSection("Speech preview") {
            OCRows {
                VoiceRow(title: "Test phrase", subtitle: nil, stacked: !wide) {
                    TextField("Test phrase", text: $model.testSpeakText)
                        .ocField()
                        .frame(maxWidth: wide ? dp(340) : .infinity)
                        .accessibilityLabel("Test phrase")
                }
                OCRow("Hear these settings", trailing: {
                    Button { Task { await model.testSpeak() } } label: { previewButtonLabel }
                        .ocButton()
                        .disabled(model.synthesizing || !model.canWriteVoice
                            || (!model.isPlayingAudio && model.testSpeakText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                })
                if let note = model.previewNote { VoiceCardLine(text: note, tone: .neutral) }
            }
        }
    }

    @ViewBuilder private var previewButtonLabel: some View {
        if model.isPlayingAudio {
            Label("Stop Playback", systemImage: "stop.fill")
        } else if model.synthesizing {
            HStack(spacing: dp(6)) {
                ProgressView().controlSize(.small)
                Text("Synthesizing…")
            }
        } else {
            Label("Play preview", systemImage: "speaker.wave.2.fill")
        }
    }
}

// MARK: - The Talk form's groups

private typealias VoiceOption = (title: String, value: String)

private enum VoiceTalkGroup {
    case providerSettings, realtime

    var title: String {
        switch self {
        case .providerSettings: "Talk Provider Settings"
        case .realtime: "Talk Realtime"
        }
    }

    var note: String {
        switch self {
        case .providerSettings: "Provider-specific Talk settings keyed by provider id."
        case .realtime: "Provider, model, voice, mode, transport, and brain strategy."
        }
    }

    var wideNote: String {
        switch self {
        case .providerSettings: note
        case .realtime: "Realtime Talk provider, model, voice, mode, transport, and brain strategy."
        }
    }

    var identifier: String {
        switch self {
        case .providerSettings: "openclaw.voice.talk.providers.page"
        case .realtime: "openclaw.voice.talk.realtime.page"
        }
    }
}

/// A group of the Talk form as its own page (a phone, where the groups do not unfold in place).
private struct VoiceTalkGroupPage: View {
    @Bindable var model: OpenClawVoiceModel
    var group: VoiceTalkGroup

    var body: some View {
        OCPage(subtitle: group.wideNote) {
            VoiceSaveMark(state: model.talkFormSave)
        } content: {
            OCRows {
                VoiceTalkGroupRows(model: model, group: group, indented: false, wide: false)
                if case .failed(let message) = model.talkFormSave {
                    VoiceCardLine(text: "Could not save. \(message)", tone: .bad)
                }
            }
        }
        .refreshable { await model.load() }
    }
}

/// The rows of one group: indented under its head in a wide pane, plain on the pushed page.
private struct VoiceTalkGroupRows: View {
    @Bindable var model: OpenClawVoiceModel
    var group: VoiceTalkGroup
    var indented: Bool
    var wide: Bool
    @State private var addingEntry = false
    @State private var entryId = ""
    @State private var entryKey = ""
    @State private var removing: OpenClawVoiceModel.TalkProviderEntry?

    private var inset: CGFloat { indented ? dp(16) : 0 }
    /// A field's width: fixed beside the row's name in a wide pane, the row's own width under it on a phone.
    private var fieldMin: CGFloat? { wide ? dp(240) : nil }
    private var fieldMax: CGFloat { wide ? dp(240) : .infinity }

    var body: some View {
        switch group {
        case .providerSettings: providerRows
        case .realtime: realtimeRows
        }
    }

    @ViewBuilder private var providerRows: some View {
        OCRow("Custom entries", trailing: {
            Button("Add Entry") {
                entryId = ""
                entryKey = ""
                addingEntry = true
            }
            .ocButton()
            .disabled(!model.canEditConfig)
        })
        .padding(.leading, inset)
        .alert("Add Entry", isPresented: $addingEntry) {
            TextField("Provider id", text: $entryId)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API key", text: $entryKey)
            Button("Add") {
                let id = entryId, key = entryKey
                entryKey = ""
                Task { await model.setTalkProviderKey(id, apiKey: key) }
            }
            .disabled(entryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entryKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { entryKey = "" }
        } message: {
            Text("A provider id and its API key for Talk mode.")
        }
        .confirmationDialog("Remove this entry?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let entry = removing { Task { await model.removeTalkProviderEntry(entry.id) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        }
        ForEach(model.talkProviderEntries) { entry in
            VoiceRow(title: entry.id, subtitle: "Talk Provider API Key · Provider API key for Talk mode.", stacked: !wide) {
                HStack(spacing: dp(8)) {
                    VoiceKeyField(isSet: entry.hasKey) { key in
                        Task { await model.setTalkProviderKey(entry.id, apiKey: key) }
                    }
                    .frame(minWidth: fieldMin, maxWidth: fieldMax)
                    Button { removing = entry } label: { Image(systemName: "trash") }
                        .ocButton(.ghost, iconOnly: true)
                        .accessibilityLabel("Remove \(entry.id)")
                }
                .disabled(!model.canEditConfig)
            }
            .padding(.leading, inset)
        }
    }

    @ViewBuilder private var realtimeRows: some View {
        VoiceRow(title: "Talk Realtime Brain",
                 subtitle: "Talk reasoning strategy: agent-consult for Gateway-mediated agent help, direct-tools for local tool calls, or none.",
                 stacked: !wide) {
            VoiceChoice(label: "Talk Realtime Brain", options: Self.brainOptions, selection: brainPick)
        }
        .padding(.leading, inset)
        .disabled(!model.canEditConfig)
        VoiceRow(title: "Talk Realtime Mode", subtitle: "Talk execution mode: realtime, stt-tts, or transcription.", stacked: !wide) {
            VoiceChoice(label: "Talk Realtime Mode", options: Self.modeOptions, selection: modePick)
        }
        .padding(.leading, inset)
        .disabled(!model.canEditConfig)
        VoiceRow(title: "Talk Realtime Model",
                 subtitle: "Realtime provider model id override for browser or Gateway-owned Talk sessions.", stacked: !wide) {
            VoiceCommitField(prompt: "", text: $model.talkModelDraft, mono: true) { Task { await model.saveTalkConfig(fromForm: true) } }
                .frame(minWidth: fieldMin, maxWidth: fieldMax)
        }
        .padding(.leading, inset)
        .disabled(!model.canEditConfig)
        VoiceRow(title: "Talk Realtime Provider", subtitle: "Active realtime voice provider id, such as openai or google.", stacked: !wide) {
            VoiceCommitField(prompt: "", text: $model.talkProviderDraft, mono: true) { Task { await model.saveTalkConfig(fromForm: true) } }
                .frame(minWidth: fieldMin, maxWidth: fieldMax)
        }
        .padding(.leading, inset)
        .disabled(!model.canEditConfig)
        Button { model.openConfig() } label: {
            OCRow("Talk Realtime Provider Settings",
                  subtitle: "Provider-specific realtime voice settings keyed by provider id.",
                  value: model.talkRealtimeProviderIds.isEmpty ? nil : model.talkRealtimeProviderIds.joined(separator: ", "),
                  chevron: true)
        }
        .ocPress()
        .padding(.leading, inset)
        VoiceRow(title: "Talk Realtime Speaker Voice",
                 subtitle: "Realtime provider speaker voice name override for browser or Gateway-owned Talk sessions.", stacked: !wide) {
            VoiceCommitField(prompt: "", text: $model.talkSpeakerVoiceDraft, mono: false) { Task { await model.saveTalkConfig(fromForm: true) } }
                .frame(minWidth: fieldMin, maxWidth: fieldMax)
        }
        .padding(.leading, inset)
        .disabled(!model.canEditConfig)
    }

    private static let brainOptions: [VoiceOption] = [
        (title: "agent-consult", value: "agent-consult"), (title: "direct-tools", value: "direct-tools"),
        (title: "none", value: "none"),
    ]
    private static let modeOptions: [VoiceOption] = [
        (title: "realtime", value: "realtime"), (title: "stt-tts", value: "stt-tts"),
        (title: "transcription", value: "transcription"),
    ]

    private var brainPick: Binding<String> {
        Binding(get: { model.talkBrainDraft }, set: { next in
            guard next != model.talkBrainDraft else { return }
            model.talkBrainDraft = next
            Task { await model.saveTalkForm() }
        })
    }

    private var modePick: Binding<String> {
        Binding(get: { model.talkModeDraft }, set: { next in
            guard next != model.talkModeDraft else { return }
            model.talkModeDraft = next
            Task { await model.saveTalkForm() }
        })
    }
}

// MARK: - Pieces of this page

/// A section whose help line sits under its name, above the card (the web Talk page's sections), with the save mark at
/// the right of the name and help.
private struct VoiceSection<Trailing: View, Content: View>: View {
    var title: String
    var hint: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .bottom, spacing: dp(8)) {
                VStack(alignment: .leading, spacing: dp(4)) {
                    OCLabel(title)
                    OCHint(hint)
                }
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, dp(OCLook.on ? 2 : 16))
            content
        }
    }
}

/// Saving… or Saved, beside a card's name.
private struct VoiceSaveMark: View {
    var state: OpenClawVoiceModel.SaveMark

    var body: some View {
        switch state {
        case .saving:
            HStack(spacing: dp(6)) {
                ProgressView().controlSize(.small)
                Text("Saving…")
            }
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
        case .saved:
            HStack(spacing: dp(6)) {
                Image(systemName: "checkmark").foregroundStyle(Color.hqGreen).accessibilityHidden(true)
                Text("Saved")
            }
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
        case .idle, .failed:
            EmptyView()
        }
    }
}

/// A red line inside a loose card.
private struct VoiceRedLine: View {
    var text: String

    var body: some View {
        Text(text)
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqRed)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A card's last row: an error in red, a warning in amber, a note in grey.
private struct VoiceCardLine: View {
    var text: String
    var tone: OCTone

    var body: some View {
        Text(text)
            .font(Font.hq(.footnote))
            .foregroundStyle(tone.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(10))
    }
}

/// A setting: its name and help line, the control at the right, or under them when `stacked` (a wide control on a phone).
private struct VoiceRow<Control: View>: View {
    var title: String
    var subtitle: String?
    var stacked: Bool
    @ViewBuilder var control: Control
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if stacked || typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: dp(8)) {
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                control
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            OCRow(title, subtitle: subtitle, trailing: { control })
        }
    }
}

/// A short choice: segments while they fit the row, a pull-down when they do not (a narrow phone, long provider names).
private struct VoiceChoice: View {
    var label: String
    var options: [VoiceOption]
    @Binding var selection: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // Both looks: OCSeg keeps every label whole (with the look off it spreads to the row's width when its
            // labels need more than equal segments; inside this ViewThatFits UIKit's whole-label segments showed only
            // the chosen one).
            OCSeg(label, options: options, selection: $selection)
            VoiceMenu(label: label, options: options, selection: $selection)
        }
    }
}

/// A pull-down in a field's box.
private struct VoiceMenu: View {
    var label: String
    var options: [VoiceOption]
    @Binding var selection: String

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { option in Text(option.title).tag(option.value) }
            }
        } label: {
            OCMenuLabel(text: options.first { $0.value == selection }?.title ?? selection)
        }
        .accessibilityLabel(label)
    }
}

/// A field that saves when it is left (or on Return), and only when its text changed.
private struct VoiceCommitField: View {
    var prompt: String
    @Binding var text: String
    var mono: Bool
    var commit: () -> Void
    @FocusState private var focused: Bool
    @State private var atFocus = ""
    @State private var draft: String?

    var body: some View {
        TextField(prompt, text: Binding(
            get: { draft ?? text },
            set: { draft = $0 }
        ))
            .ocField(mono: mono)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($focused)
            .onSubmit { focused = false }
            .onChange(of: focused) { _, now in
                if now {
                    atFocus = text
                    draft = text
                } else {
                    defer { draft = nil }
                    guard let draft, draft != atFocus, draft != text else { return }
                    text = draft
                    commit()
                }
            }
    }
}

/// An API key: dots when one is set; a new key typed here is written when the field is left.
private struct VoiceKeyField: View {
    var isSet: Bool
    var commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        SecureField(isSet ? "••••••••" : "Not set", text: $text)
            .ocField(mono: true)
            .focused($focused)
            .onSubmit { focused = false }
            .onChange(of: focused) { _, now in
                guard !now else { return }
                let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
                text = ""
                if !key.isEmpty { commit(key) }
            }
            .accessibilityLabel("API key")
    }
}
