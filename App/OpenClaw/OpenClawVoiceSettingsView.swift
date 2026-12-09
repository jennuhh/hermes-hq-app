// OpenClaw-native Voice, TTS (`tts.*` config + `tts.status` + `tts.speak` played via `AudioSessionCoordinator`),
// Realtime Talk (`talk.catalog`, `talk.config`, `talk.voice.{get,set}` + `talk.realtime.*` config),
// and Voice Wake (`voicewake.{get,set}`, `voicewake.routing.get`, live WS sync).

import AVFoundation
import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawVoiceSettingsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawVoiceModel(client: client, account: account)
        let page = MorePageController(title: "Voice & Speech", identifier: "openclaw.voice.page", OpenClawVoiceSettingsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        page.onDisappear = { [weak model] in model?.stopAudio() }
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

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let audioPlayer = OpenClawTTSPreviewPlayer()

    var loading = false
    var busy = false
    var isPlayingAudio = false
    var errorMessage: String?
    var noticeMessage: String?

    // Per-section load errors (never silently swallowed via `try?`)
    var ttsError: String?
    var talkError: String?
    var wakeError: String?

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

    // Realtime Talk (`talk.catalog`, `talk.config`, `talk.voice.{get,set}`)
    var talkModes: [String] = []
    var talkRealtimeProviders: [RealtimeProviderInfo] = []
    var talkCatalogActiveProvider: String?
    var talkProviderDraft = "" // "" = Auto
    var talkModelDraft = ""
    var talkSpeakerVoiceDraft = ""
    var liveSessionVoice: String?

    // Voice Wake (`voicewake.{get,set}`, `voicewake.routing.get`)
    var wakeTriggersText = ""
    var wakeRoutingSummary: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
        audioPlayer.onStateChange = { [weak self] playing, err in
            self?.isPlayingAudio = playing
            if let err { self?.errorMessage = err }
        }
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "config.patch")
    }

    var canWriteVoice: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "tts.speak")
    }

    var canControlTalk: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.talk", method: "talk.voice.set")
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

    var wakeValidation: OpenClawVoiceWakeValidator.ValidationResult {
        OpenClawVoiceWakeValidator.parseLines(wakeTriggersText)
    }

    func stopAudio() {
        audioPlayer.stop()
    }

    // MARK: Loading

    func load() async {
        loading = true
        errorMessage = nil
        ttsError = nil
        talkError = nil
        wakeError = nil
        defer { loading = false }

        // Authoritative config (`tts.*` and `talk.realtime.*`)
        if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12)) {
            configBaseHash = snap.hash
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

            let rtCfg = snap.effectiveConfig["talk"]?["realtime"]
            talkProviderDraft = RosterText.trimmed(rtCfg?["provider"]) ?? ""
            talkModelDraft = RosterText.trimmed(rtCfg?["model"]) ?? ""
            talkSpeakerVoiceDraft = RosterText.trimmed(rtCfg?["speakerVoice"]) ?? ""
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
            wakeTriggersText = triggers.joined(separator: "\n")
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

    // MARK: Saving TTS & Talk via `config.patch` (`tts.*`, `talk.realtime.*`)

    func saveTTSConfig() async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }

        var ttsObj: [String: JSONValue] = [
            "provider": ttsProviderDraft.isEmpty ? .null : .string(ttsProviderDraft),
            "persona": ttsPersonaDraft.isEmpty ? .null : .string(ttsPersonaDraft),
        ]
        if ttsAutoExplicitlySet || ttsAutoMode != "off" {
            ttsObj["auto"] = .string(ttsAutoMode)
        }
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: .object(["tts": .object(ttsObj)]),
                note: "tts: update auto/provider/persona",
                baseHash: configBaseHash
            )
            noticeMessage = "Saved TTS configuration (`tts.*`)."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveTalkConfig() async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }

        let rtObj: [String: JSONValue] = [
            "provider": talkProviderDraft.isEmpty ? .null : .string(talkProviderDraft),
            "model": talkModelDraft.isEmpty ? .null : .string(talkModelDraft),
            "speakerVoice": talkSpeakerVoiceDraft.isEmpty ? .null : .string(talkSpeakerVoiceDraft),
        ]
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: .object(["talk": .object(["realtime": .object(rtObj)])]),
                note: "talk: update realtime provider/model/speakerVoice",
                baseHash: configBaseHash
            )
            noticeMessage = "Saved Realtime Talk configuration."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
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
        guard !text.isEmpty else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }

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
            noticeMessage = "Playing synthesized preview from \(prov)…"
            audioPlayer.play(data: audioData)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Voice Wake (`voicewake.set`)

    func saveWakeTriggers() async {
        let checked = wakeValidation
        if let err = checked.error {
            errorMessage = err
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("voicewake.set", params: .object([
                "triggers": .array(checked.triggers.map(JSONValue.string)),
            ]), timeout: .seconds(15))
            let updated = res["triggers"]?.array?.compactMap(\.string) ?? checked.triggers
            wakeTriggersText = updated.joined(separator: "\n")
            noticeMessage = checked.willRestoreDefaults
                ? "Empty trigger list sent — gateway restored default wake phrases."
                : "Saved \(updated.count) voice wake trigger(s)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawVoiceSettingsView: View {
    @Bindable var model: OpenClawVoiceModel

    var body: some View {
        List {
            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }

            // Text-to-Speech (`tts.*`)
            Section {
                if let ttsErr = model.ttsError {
                    Label(ttsErr, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }

                Picker("Auto Mode (`tts.auto`)", selection: $model.ttsAutoMode) {
                    Text("Off").tag("off")
                    Text("Always").tag("always")
                    Text("Inbound Voice Notes").tag("inbound")
                    Text("Tagged Replies").tag("tagged")
                }
                .disabled(!model.isAdmin)

                Picker("Provider (`tts.provider`)", selection: $model.ttsProviderDraft) {
                    Text("Gateway Default").tag("")
                    ForEach(model.ttsProviders) { p in
                        Text(p.configured ? p.label : "\(p.label) (Not configured)").tag(p.id)
                    }
                }
                .disabled(!model.isAdmin)

                if !model.ttsPersonas.isEmpty {
                    Picker("Persona (`tts.persona`)", selection: $model.ttsPersonaDraft) {
                        Text("Default").tag("")
                        ForEach(model.ttsPersonas) { p in
                            Text(p.label).tag(p.id)
                        }
                    }
                    .disabled(!model.isAdmin)
                }

                if let eff = model.ttsEffectiveProvider {
                    LabeledContent("Effective Provider", value: eff)
                }
                if !model.ttsFallbackProviders.isEmpty {
                    LabeledContent("Fallbacks", value: model.ttsFallbackProviders.joined(separator: ", "))
                }

                Button(model.busy ? "Saving…" : "Save TTS Settings") {
                    Task { await model.saveTTSConfig() }
                }
                .disabled(model.busy || !model.isAdmin)
            } header: {
                HQSectionLabel { Text("Text-to-Speech (`tts.*`)") }
            } footer: {
                HQSectionFooter {
                    Text("Saves directly to `tts.*` config so `inbound` and `tagged` modes are never overwritten.")
                }
            }

            // TTS Audio Preview (`tts.speak` + `AudioSessionCoordinator`)
            Section {
                TextField("Test phrase", text: $model.testSpeakText)
                    .font(Font.hq(.body))
                HStack(spacing: 12) {
                    Button {
                        Task { await model.testSpeak() }
                    } label: {
                        Label(
                            model.isPlayingAudio ? "Stop Playback" : (model.busy ? "Synthesizing…" : "Play Speech Preview"),
                            systemImage: model.isPlayingAudio ? "stop.fill" : "speaker.wave.2.fill"
                        )
                    }
                    .disabled((model.busy && !model.isPlayingAudio) || !model.canWriteVoice || model.testSpeakText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                HQSectionLabel { Text("Speech Preview") }
            }

            // Realtime Talk (`talk.catalog`, `talk.config`, `talk.realtime.*`)
            Section {
                if let talkErr = model.talkError {
                    Label(talkErr, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }

                Picker("Realtime Provider", selection: $model.talkProviderDraft) {
                    Text(model.talkCatalogActiveProvider.map { "Auto (\($0))" } ?? "Auto").tag("")
                    ForEach(model.talkRealtimeProviders) { p in
                        Text(p.configured ? p.label : "\(p.label) (Not configured)").tag(p.id)
                    }
                }
                .disabled(!model.isAdmin)

                if !model.availableRealtimeModels.isEmpty {
                    Picker("Realtime Model", selection: $model.talkModelDraft) {
                        Text("Provider Default").tag("")
                        ForEach(model.availableRealtimeModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    .disabled(!model.isAdmin)
                } else {
                    TextField("Realtime Model (blank = default)", text: $model.talkModelDraft)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(!model.isAdmin)
                }

                if !model.availableRealtimeVoices.isEmpty {
                    Picker("Speaker Voice", selection: $model.talkSpeakerVoiceDraft) {
                        Text("Default").tag("")
                        ForEach(model.availableRealtimeVoices, id: \.self) { v in
                            Text(v).tag(v)
                        }
                        if model.hasUnsupportedSpeakerVoice {
                            Text("\(model.talkSpeakerVoiceDraft) (Unsupported)").tag(model.talkSpeakerVoiceDraft)
                        }
                    }
                    .disabled(!model.isAdmin)
                } else {
                    TextField("Speaker Voice (blank = default)", text: $model.talkSpeakerVoiceDraft)
                        .font(Font.hq(.body))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(!model.isAdmin)
                }

                if model.hasUnsupportedSpeakerVoice {
                    Label("Selected voice \"\(model.talkSpeakerVoiceDraft)\" is not supported by the chosen model/provider.", systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }

                if !model.talkModes.isEmpty {
                    LabeledContent("Supported Modes", value: model.talkModes.joined(separator: ", "))
                }
                if let liveVoice = model.liveSessionVoice {
                    LabeledContent("Active Live Voice", value: liveVoice)
                }

                Button(model.busy ? "Saving…" : "Save Talk Settings") {
                    Task { await model.saveTalkConfig() }
                }
                .disabled(model.busy || !model.isAdmin)

                if model.canControlTalk && !model.talkSpeakerVoiceDraft.isEmpty && model.handshake?.supportsMethod("talk.voice.set") != false {
                    Button("Apply Voice to Active Talk Session") {
                        Task { await model.setLiveTalkVoice(model.talkSpeakerVoiceDraft) }
                    }
                    .disabled(model.busy)
                }
            } header: {
                HQSectionLabel { Text("Realtime Talk (`talk.realtime.*`)") }
            }

            // Voice Wake (`voicewake.{get,set}`, `voicewake.routing.get`)
            Section {
                if let wakeErr = model.wakeError {
                    Label(wakeErr, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
                if let routing = model.wakeRoutingSummary {
                    LabeledContent("Routing", value: routing)
                }
                TextEditor(text: $model.wakeTriggersText)
                    .font(Font.hqSystem(.body, design: .monospaced))
                    .frame(minHeight: 110)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .disabled(!model.canWriteVoice)

                let validation = model.wakeValidation
                if let vErr = validation.error {
                    Label(vErr, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqRed)
                } else if validation.willRestoreDefaults {
                    Text("Saving an empty list restores OpenClaw's default wake phrases.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }

                Button(model.busy ? "Saving…" : "Save Wake Triggers (\(validation.triggers.count)/\(OpenClawVoiceWakeValidator.maxPhrases))") {
                    Task { await model.saveWakeTriggers() }
                }
                .disabled(model.busy || !model.canWriteVoice || validation.error != nil)
            } header: {
                HQSectionLabel { Text("Voice Wake Triggers") }
            } footer: {
                HQSectionFooter {
                    Text("One wake phrase per line (max \(OpenClawVoiceWakeValidator.maxPhrases) phrases, max \(OpenClawVoiceWakeValidator.maxPhraseUTF16) characters each).")
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: [
            "voicewake.changed", "voicewake.routing.changed", "config.changed", "talk.mode", "talk.voice.change",
        ]) { _ in
            await model.load()
        }
    }
}
