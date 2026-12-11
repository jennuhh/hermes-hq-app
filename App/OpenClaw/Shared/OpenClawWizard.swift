// Shared interactive OpenClaw Setup Wizard (`wizard.start`, `wizard.next`, `wizard.cancel`) used by
// Model Providers, Channels, and MCP/Setup flows.
// Implements full OpenClaw 2026.10.2 contract:
// - Auto-polls `executor == "gateway"` and `type == "progress"` steps via `wizard.next({ sessionId })` with NO `answer`
//   and >= 180s timeout (NEVER calls `wizard.status`, which deletes the gateway wizard session!).
// - Preserves user drafts on same-step validation errors; initializes `select`/`multiselect` from `initialValue`.
// - Supports `text` (with `sensitive` -> `SecureField`, `format: "plain"`), `select`, `multiselect`, `confirm`,
//   `note`, `action`, `progress`, `deviceCode`, `externalUrl` (via `OpenClawAuthBrowser` keeping HQ in foreground +
//   copy/Safari fallback), `accounts` handoff (e.g. WhatsApp QR), and accurate `done` / `error` / `cancelled` states.
// - Always cancels with `{ sessionId, closeInput: true }` on cancel OR swipe-down dismissal.

import Observation
import SwiftUI
import UIKit

@MainActor @Observable
final class OpenClawWizardModel {
    struct Option: Identifiable, Hashable {
        var id: String
        var label: String
        var hint: String?
        var rawValue: JSONValue
    }

    struct Step: Identifiable {
        var id: String
        var type: String
        var title: String
        var message: String
        var executor: String
        var format: String?
        var options: [Option]
        var placeholder: String
        var sensitive: Bool
        var externalUrl: String?
        var deviceCode: String?
        var deviceCodeMessage: String?
        var deviceVerificationUri: String?
        var actionLabel: String?
    }

    @ObservationIgnored let client: any GatewayClient
    let flow: String
    let channel: String?
    let customTitle: String?
    @ObservationIgnored private let startMethod: String?
    @ObservationIgnored private let startParams: JSONValue?
    @ObservationIgnored private let initialResult: JSONValue?

    var sessionId: String?
    var step: Step?
    var done = false
    var status = "idle"
    var textDraft = ""
    var selectedOptionId = ""
    var multiSelectedIds: Set<String> = []
    var busy = false
    var pollingGatewayStep = false
    var errorMessage: String?
    var summaryMessage: String?
    var handoffAccounts: [JSONValue] = []

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var cancelledSession = false
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()

    init(
        client: any GatewayClient,
        flow: String = "setup",
        channel: String? = nil,
        title: String? = nil,
        startMethod: String? = nil,
        startParams: JSONValue? = nil,
        initialResult: JSONValue? = nil
    ) {
        self.client = client
        self.flow = flow
        self.channel = channel
        self.customTitle = title
        self.startMethod = startMethod
        self.startParams = startParams
        self.initialResult = initialResult
    }

    var navigationTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return flow == "channels" ? "Channel Setup" : "OpenClaw Setup"
    }

    var isFinishedWithSuccess: Bool {
        done && status != "error" && status != "cancelled"
    }

    var isFinishedWithError: Bool {
        done && status == "error"
    }

    var isFinishedCancelled: Bool {
        done && status == "cancelled"
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        busy = true
        errorMessage = nil
        done = false
        cancelledSession = false
        defer { busy = false }

        if let initialResult {
            sessionId = initialResult["sessionId"]?.string
            applyResult(initialResult)
            return
        }

        let method = startMethod ?? "wizard.start"
        let params: JSONValue
        if let startParams {
            params = startParams
        } else {
            var p: [String: JSONValue] = ["flow": .string(flow)]
            if let channel, !channel.isEmpty { p["channel"] = .string(channel) }
            params = .object(p)
        }

        do {
            let res = try await client.openClawNativeRequest(method, params: params, timeout: .seconds(45))
            sessionId = res["sessionId"]?.string
            applyResult(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func submit(value: JSONValue? = nil) async {
        guard let sessionId, let current = step else { return }
        pollTask?.cancel()
        pollTask = nil
        busy = true
        errorMessage = nil
        defer { busy = false }

        var answer: [String: JSONValue] = ["stepId": .string(current.id)]
        if let value {
            answer["value"] = value
        } else {
            switch current.type {
            case "text":
                answer["value"] = .string(textDraft)
            case "select":
                if let opt = current.options.first(where: { $0.id == selectedOptionId }) {
                    answer["value"] = opt.rawValue
                }
            case "multiselect":
                let vals = current.options.filter { multiSelectedIds.contains($0.id) }.map(\.rawValue)
                answer["value"] = .array(vals)
            case "confirm":
                answer["value"] = .bool(true)
            default:
                break
            }
        }

        do {
            let res = try await client.openClawNativeRequest(
                "wizard.next",
                params: .object([
                    "sessionId": .string(sessionId),
                    "answer": .object(answer),
                ]),
                timeout: .seconds(180)
            )
            applyResult(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openExternalURL(_ urlString: String) {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    func cancel() async {
        pollTask?.cancel()
        pollTask = nil
        pollingGatewayStep = false
        authBrowser.cancel()
        guard let sessionId, !done, !cancelledSession else { return }
        cancelledSession = true
        _ = try? await client.openClawNativeRequest(
            "wizard.cancel",
            params: .object([
                "sessionId": .string(sessionId),
                "closeInput": .bool(true),
            ]),
            timeout: .seconds(10)
        )
    }

    func cleanupOnDisappear() {
        pollTask?.cancel()
        pollTask = nil
        pollingGatewayStep = false
        authBrowser.cancel()
        guard let sessionId, !done, !cancelledSession else { return }
        cancelledSession = true
        let client = self.client
        Task {
            _ = try? await client.openClawNativeRequest(
                "wizard.cancel",
                params: .object([
                    "sessionId": .string(sessionId),
                    "closeInput": .bool(true),
                ]),
                timeout: .seconds(10)
            )
        }
    }

    func retryGatewayStep() {
        errorMessage = nil
        scheduleGatewayPollIfNeeded()
    }

    private func scheduleGatewayPollIfNeeded() {
        pollTask?.cancel()
        pollTask = nil
        guard !done, let sessionId, let current = step else {
            pollingGatewayStep = false
            return
        }
        let isGatewayOwned = current.executor == "gateway" || current.type == "progress"
        guard isGatewayOwned else {
            pollingGatewayStep = false
            return
        }

        pollingGatewayStep = true
        pollTask = Task { [weak self] in
            guard let self else { return }
            // Wait a beat so the UI renders any externalUrl / deviceCode before long-polling.
            try? await Task.sleep(for: .milliseconds(150))
            while !Task.isCancelled {
                do {
                    // Poll with `wizard.next({ sessionId })` and NO `answer` (NEVER `wizard.status`, which deletes the session!).
                    let res = try await self.client.openClawNativeRequest(
                        "wizard.next",
                        params: .object(["sessionId": .string(sessionId)]),
                        timeout: .seconds(180)
                    )
                    guard !Task.isCancelled else { return }
                    self.pollingGatewayStep = false
                    self.errorMessage = nil
                    self.applyResult(res)
                    return
                } catch is CancellationError {
                    self.pollingGatewayStep = false
                    return
                } catch let rpc as RPCError where rpc.isTimeout {
                    // Slow OAuth / install steps can exceed 180s; keep polling the same sessionId without dropping it.
                    continue
                } catch {
                    guard !Task.isCancelled else { return }
                    self.pollingGatewayStep = false
                    self.errorMessage = OpenClawErrors.message(for: error)
                    return
                }
            }
            self.pollingGatewayStep = false
        }
    }

    func applyResult(_ res: JSONValue) {
        if let sid = res["sessionId"]?.string, !sid.isEmpty {
            sessionId = sid
        }
        if let accts = res["accounts"]?.array, !accts.isEmpty {
            handoffAccounts = accts
        }
        let nextDone = res["done"]?.bool ?? false
        let nextStatus = res["status"]?.string?.lowercased() ?? (nextDone ? "done" : "running")
        done = nextDone
        status = nextStatus

        if let err = res["error"]?.string, !err.isEmpty {
            errorMessage = err
        }

        if done {
            pollTask?.cancel()
            pollTask = nil
            pollingGatewayStep = false
            authBrowser.cancel()
            step = nil
            if status == "error" {
                summaryMessage = errorMessage ?? "Setup failed."
            } else if status == "cancelled" {
                summaryMessage = "Setup cancelled."
            } else if let ref = res["preparedModelRef"]?.string, !ref.isEmpty {
                summaryMessage = "Configured model: \(ref)"
            } else if let chs = res["channels"]?.array?.compactMap(\.string), !chs.isEmpty {
                summaryMessage = "Configured channels: \(chs.joined(separator: ", "))"
            } else if let msg = res["message"]?.string, !msg.isEmpty {
                summaryMessage = msg
            } else {
                summaryMessage = "Setup complete."
            }
            return
        }

        guard let s = res["step"]?.object, let id = s["id"]?.string else {
            step = nil
            return
        }

        let isSameStep = step?.id == id
        let opts: [Option] = (s["options"]?.array ?? []).enumerated().compactMap { idx, o in
            guard let label = o["label"]?.string else { return nil }
            let raw = o["value"] ?? .string(label)
            let oid = "\(idx):\(raw.string ?? label)"
            return Option(id: oid, label: label, hint: o["hint"]?.string, rawValue: raw)
        }

        let devObj = s["deviceCode"]?.object
        let next = Step(
            id: id,
            type: s["type"]?.string ?? "note",
            title: s["title"]?.string ?? "Setup",
            message: s["message"]?.string ?? "",
            executor: (s["executor"]?.string ?? "client").lowercased(),
            format: s["format"]?.string,
            options: opts,
            placeholder: s["placeholder"]?.string ?? "",
            sensitive: s["sensitive"]?.bool ?? false,
            externalUrl: s["externalUrl"]?.string ?? devObj?["verificationUriComplete"]?.string ?? devObj?["verificationUri"]?.string,
            deviceCode: devObj?["code"]?.string ?? devObj?["userCode"]?.string,
            deviceCodeMessage: devObj?["message"]?.string,
            deviceVerificationUri: devObj?["verificationUri"]?.string,
            actionLabel: s["actionLabel"]?.string ?? s["confirmLabel"]?.string
        )
        step = next

        // Preserve user drafts when the gateway re-delivers the same step (e.g. validation error).
        if !isSameStep {
            textDraft = s["initialValue"]?.string ?? ""
            if let initial = s["initialValue"], let match = opts.first(where: { $0.rawValue == initial || $0.id == initial.string }) {
                selectedOptionId = match.id
            } else {
                selectedOptionId = opts.first?.id ?? ""
            }
            if let initialArr = s["initialValue"]?.array {
                let matched = opts.filter { opt in initialArr.contains(where: { $0 == opt.rawValue || $0.string == opt.id }) }.map(\.id)
                multiSelectedIds = Set(matched)
            } else {
                multiSelectedIds = []
            }
        }

        scheduleGatewayPollIfNeeded()
    }
}

struct OpenClawWizardSheet: View {
    @Bindable var model: OpenClawWizardModel
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if let err = model.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }
                if model.done {
                    Section {
                        if model.isFinishedWithError {
                            Label(model.summaryMessage ?? "Setup failed.", systemImage: "xmark.circle.fill")
                                .font(Font.hq(.body))
                                .foregroundStyle(Color.hqRed)
                        } else if model.isFinishedCancelled {
                            Label(model.summaryMessage ?? "Setup cancelled.", systemImage: "minus.circle.fill")
                                .font(Font.hq(.body))
                                .foregroundStyle(Color.hqLabel2)
                        } else {
                            Label(model.summaryMessage ?? "Setup complete.", systemImage: "checkmark.circle.fill")
                                .font(Font.hq(.body))
                                .foregroundStyle(Color.hqGreen)
                        }
                    }
                } else if let step = model.step {
                    Section {
                        if !step.message.isEmpty {
                            if step.format == "plain" {
                                Text(step.message)
                                    .font(Font.hqSystem(.footnote, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel)
                                    .textSelection(.enabled)
                            } else {
                                Text(step.message)
                                    .font(Font.hq(.subheadline))
                                    .foregroundStyle(Color.hqLabel)
                            }
                        }

                        if let code = step.deviceCode, !code.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(code)
                                    .font(Font.hqSystem(.title3, design: .monospaced).weight(.semibold))
                                    .foregroundStyle(Color.hqTint)
                                    .textSelection(.enabled)
                                if let msg = step.deviceCodeMessage, !msg.isEmpty {
                                    Text(msg).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                Button("Copy Code") {
                                    UIPasteboard.general.string = code
                                    HQToast.copied()
                                }
                                .font(Font.hq(.footnote))
                            }
                        }

                        if let urlStr = step.externalUrl, !urlStr.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    model.openExternalURL(urlStr)
                                } label: {
                                    Label("Open Sign-In Page", systemImage: "safari")
                                        .font(Font.hq(.body))
                                }
                                Button("Copy Sign-In Link") {
                                    UIPasteboard.general.string = urlStr
                                    HQToast.copied()
                                }
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                            }
                        }

                        if step.type == "text" {
                            if step.sensitive {
                                SecureField(step.placeholder.isEmpty ? "Enter secret" : step.placeholder, text: $model.textDraft)
                                    .font(Font.hq(.body))
                            } else {
                                TextField(step.placeholder.isEmpty ? "Enter value" : step.placeholder, text: $model.textDraft)
                                    .font(Font.hq(.body))
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                            }
                        } else if step.type == "select" {
                            ForEach(step.options) { opt in
                                Button {
                                    model.selectedOptionId = opt.id
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(opt.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                            if let hint = opt.hint, !hint.isEmpty {
                                                Text(hint).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                            }
                                        }
                                        Spacer()
                                        if model.selectedOptionId == opt.id {
                                            Image(systemName: "checkmark").foregroundStyle(Color.hqTint)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                            }
                        } else if step.type == "multiselect" {
                            ForEach(step.options) { opt in
                                Button {
                                    if model.multiSelectedIds.contains(opt.id) {
                                        model.multiSelectedIds.remove(opt.id)
                                    } else {
                                        model.multiSelectedIds.insert(opt.id)
                                    }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(opt.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                            if let hint = opt.hint, !hint.isEmpty {
                                                Text(hint).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: model.multiSelectedIds.contains(opt.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(model.multiSelectedIds.contains(opt.id) ? Color.hqTint : Color.hqLabel3)
                                    }
                                    .contentShape(Rectangle())
                                }
                            }
                        } else if model.pollingGatewayStep || step.type == "progress" || step.executor == "gateway" {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Waiting for gateway to complete this step…")
                                    .font(Font.hq(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                        }
                    } header: {
                        HQSectionLabel { Text(step.title) }
                    }

                    if step.executor == "gateway" || step.type == "progress" {
                        if !model.pollingGatewayStep {
                            Section {
                                Button("Retry Waiting for Gateway") {
                                    model.retryGatewayStep()
                                }
                            }
                        }
                    } else {
                        Section {
                            if step.type == "confirm" {
                                Button(model.busy ? "Working…" : (step.actionLabel ?? "Yes, Continue")) {
                                    Task { await model.submit(value: .bool(true)) }
                                }
                                .disabled(model.busy)
                                Button("No") {
                                    Task { await model.submit(value: .bool(false)) }
                                }
                                .disabled(model.busy)
                            } else if step.type == "action" {
                                Button(model.busy ? "Working…" : (step.actionLabel ?? "Run Action")) {
                                    Task { await model.submit(value: .bool(true)) }
                                }
                                .disabled(model.busy)
                            } else {
                                Button(model.busy ? "Working…" : "Continue") {
                                    Task { await model.submit() }
                                }
                                .disabled(model.busy)
                            }
                        }
                    }
                } else {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Starting OpenClaw setup wizard…")
                                .font(Font.hq(.subheadline))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(model.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(!model.done && model.sessionId != nil)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.done ? "Done" : "Cancel") {
                        Task {
                            if !model.done { await model.cancel() }
                            onClose()
                        }
                    }
                }
            }
            .task { await model.start() }
            .onDisappear { model.cleanupOnDisappear() }
        }
    }
}
