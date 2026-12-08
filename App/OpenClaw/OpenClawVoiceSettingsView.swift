// OpenClaw-native Voice, TTS, Talk & Voice Wake settings backed by `tts.*`, `talk.*`, and `voicewake.*`,
// alongside device-local Phone Voice and Phone Calls settings.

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
        return page
    }
}

@MainActor @Observable
final class OpenClawVoiceModel {
    struct ProviderRow: Identifiable, Hashable {
        var id: String
        var label: String
        var configured: Bool
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var ttsEnabled = false
    var ttsProvider: String?
    var ttsPersona: String?
    var ttsProviders: [ProviderRow] = []
    var talkModes: [String] = []
    var talkActiveProvider: String?
    var talkRealtimeModel: String?
    var talkActiveSessionId: String?
    var testSpeakText = "Hello from OpenClaw."
    var wakeTriggersText = ""
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        if let st = try? await client.call("tts.status", .object([:]), timeout: .seconds(15)) {
            ttsEnabled = st["enabled"]?.bool ?? false
            ttsProvider = st["provider"]?.string
            ttsPersona = st["persona"]?.string
            ttsProviders = (st["providerStates"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return ProviderRow(
                    id: id,
                    label: p["label"]?.string ?? id.capitalized,
                    configured: p["configured"]?.bool ?? false
                )
            }
        }

        if let cat = try? await client.call("talk.catalog", .object([:]), timeout: .seconds(15)) {
            talkModes = cat["modes"]?.array?.compactMap(\.string) ?? []
            talkActiveProvider = cat["realtime"]?["activeProvider"]?.string ?? cat["speech"]?["activeProvider"]?.string
        }

        if let cfg = try? await client.call("talk.config", .object([:]), timeout: .seconds(15)) {
            talkRealtimeModel = cfg["config"]?["talk"]?["realtime"]?["model"]?.string
        }

        if let wake = try? await client.call("voicewake.get", .object([:]), timeout: .seconds(15)) {
            let triggers = wake["triggers"]?.array?.compactMap(\.string) ?? []
            wakeTriggersText = triggers.joined(separator: ", ")
        }
    }

    func setTTSEnabled(_ on: Bool) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call(on ? "tts.enable" : "tts.disable", .object([:]), timeout: .seconds(15))
            ttsEnabled = on
            noticeMessage = on ? "Gateway TTS enabled." : "Gateway TTS disabled."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveWakeTriggers() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        let items = wakeTriggersText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        do {
            let res = try await client.call("voicewake.set", .object([
                "triggers": .array(items.map { .string($0) }),
            ]), timeout: .seconds(15))
            let updated = res["triggers"]?.array?.compactMap(\.string) ?? items
            wakeTriggersText = updated.joined(separator: ", ")
            noticeMessage = "Saved voice wake triggers."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func testSpeak() async {
        let text = testSpeakText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("tts.speak", .object(["text": .string(text)]), timeout: .seconds(25))
            let prov = res["provider"]?.string ?? "gateway"
            noticeMessage = "Synthesized speech via \(prov)."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func toggleRealtimeTalk() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            if let sid = talkActiveSessionId {
                _ = try await client.call("talk.session.close", .object(["sessionId": .string(sid)]), timeout: .seconds(15))
                talkActiveSessionId = nil
                noticeMessage = "Closed realtime Talk session."
            } else {
                let res = try await client.call("talk.session.create", .object([:]), timeout: .seconds(20))
                talkActiveSessionId = res["sessionId"]?.string ?? res["id"]?.string ?? "active"
                noticeMessage = "Started realtime Talk session."
            }
        } catch { errorMessage = OpenClawErrors.message(for: error) }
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

            Section {
                Toggle("Gateway Text-to-Speech", isOn: Binding(
                    get: { model.ttsEnabled },
                    set: { on in Task { await model.setTTSEnabled(on) } }
                ))
                .font(Font.hq(.body))
                .disabled(model.busy)

                if let provider = model.ttsProvider, !provider.isEmpty {
                    LabeledContent("Active Provider") {
                        Text(provider).font(Font.hq(.body)).foregroundStyle(Color.hqLabel2)
                    }
                }
                if let persona = model.ttsPersona, !persona.isEmpty {
                    LabeledContent("Persona") {
                        Text(persona).font(Font.hq(.body)).foregroundStyle(Color.hqLabel2)
                    }
                }
                ForEach(model.ttsProviders) { p in
                    HStack {
                        Text(p.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                        Spacer()
                        Text(p.configured ? "Configured" : "Not Configured")
                            .font(Font.hq(.caption))
                            .foregroundStyle(p.configured ? Color.hqGreen : Color.hqLabel3)
                    }
                }
            } header: {
                HQSectionLabel { Text("OpenClaw Text-to-Speech") }
            }

            if !model.talkModes.isEmpty || model.talkActiveProvider != nil || model.talkRealtimeModel != nil {
                Section {
                    if let active = model.talkActiveProvider, !active.isEmpty {
                        LabeledContent("Talk Provider") {
                            Text(active).font(Font.hq(.body)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    if let rtModel = model.talkRealtimeModel, !rtModel.isEmpty {
                        LabeledContent("Realtime Model") {
                            Text(rtModel).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    if !model.talkModes.isEmpty {
                        LabeledContent("Supported Modes") {
                            Text(model.talkModes.joined(separator: ", "))
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                    Button(model.talkActiveSessionId != nil ? "End Realtime Talk Session" : "Start Realtime Talk Session") {
                        Task { await model.toggleRealtimeTalk() }
                    }
                    .disabled(model.busy)
                } header: {
                    HQSectionLabel { Text("Realtime Talk") }
                }
            }

            Section {
                HStack {
                    TextField("Test phrase", text: $model.testSpeakText).font(Font.hq(.body))
                    Button("Test TTS") { Task { await model.testSpeak() } }.disabled(model.busy)
                }
            } header: {
                HQSectionLabel { Text("Speech Test") }
            }

            Section {
                TextField("hey claw, openclaw", text: $model.wakeTriggersText)
                    .font(Font.hq(.body))
                Button(model.busy ? "Saving…" : "Save Wake Triggers") {
                    Task { await model.saveWakeTriggers() }
                }
                .disabled(model.busy)
            } header: {
                HQSectionLabel { Text("Voice Wake Triggers") }
            } footer: {
                Text("Comma-separated phrases that wake your OpenClaw gateway or nodes.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
    }
}
