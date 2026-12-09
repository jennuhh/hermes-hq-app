// Interactive OpenClaw Managed Browser viewer reusing HQ's `BrowserStageView` + off-main-thread `BrowserFrameDecoder`.
// Implements OpenClaw 2026.10.2 `browser.request` routes (`GET /`, `POST /start`, `POST /stop`, `GET /profiles`,
// `GET /tabs`, `POST /tabs/open`, `POST /tabs/focus`, `DELETE /tabs/:id`, `POST /navigate`, `POST /act`, `POST /screencast`)
// plus authenticated view-only screencast WebSocket (`/browser/screencast?token=...`, binary `[uint32be len][JSON][JPEG]`)
// that automatically re-requests a fresh single-use token on gateway reconnect and falls back to `POST /screenshot`.

import CoreGraphics
import Observation
import SwiftUI
import UIKit

@MainActor @Observable
final class OpenClawBrowserControllerModel: BrowserStageHost {
    struct TabItem: Identifiable, Hashable {
        var id: String
        var title: String
        var url: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var running = false
    var profiles: [String] = []
    var selectedProfile = ""
    var tabs: [TabItem] = []
    var activeTargetId: String?
    var addressDraft = ""
    var currentUrl = ""
    var interactiveControl = true
    var streaming = false
    var statusNote: String?
    var errorMessage: String?
    var busy = false
    var typeInputDraft = ""

    @ObservationIgnored private weak var stageView: BrowserStageView?
    @ObservationIgnored private var decoder: BrowserFrameDecoder?
    @ObservationIgnored private var wsTask: URLSessionWebSocketTask?
    @ObservationIgnored private var wsReceiveTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectWatchTask: Task<Void, Never>?
    @ObservationIgnored private var frameSeq = 0
    @ObservationIgnored private var pageCssSize = CGSize(width: 1280, height: 800)

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var stageHasControl: Bool { interactiveControl && running && activeTargetId != nil }

    func bindStage(_ stage: BrowserStageView) {
        self.stageView = stage
        stage.host = self
        stage.showsCursor = interactiveControl
    }

    func start() async {
        await refreshStatusAndTabs()
        if running && activeTargetId != nil {
            await connectScreencast()
        }
        // Screencast tokens are single-use and bound to the gateway WS connection — re-mint on reconnect!
        reconnectWatchTask?.cancel()
        if let native = client as? any OpenClawNativeRPC {
            reconnectWatchTask = Task { [weak self] in
                var first = true
                for await _ in native.handshakeUpdates() {
                    guard let self, !Task.isCancelled else { return }
                    if first { first = false; continue }
                    if self.running && self.activeTargetId != nil {
                        await self.connectScreencast()
                    }
                }
            }
        }
    }

    func stop() {
        reconnectWatchTask?.cancel(); reconnectWatchTask = nil
        disconnectScreencast()
    }

    private func browserRPC(method: String, path: String, body: JSONValue? = nil, timeout: Duration = .seconds(20)) async throws -> JSONValue {
        var params: [String: JSONValue] = [
            "method": .string(method),
            "path": .string(path),
        ]
        if let body { params["body"] = body }
        if !selectedProfile.isEmpty { params["profile"] = .string(selectedProfile) }
        return try await client.openClawNativeRequest("browser.request", params: .object(params), timeout: timeout)
    }

    func refreshStatusAndTabs() async {
        errorMessage = nil
        do {
            let st = try await browserRPC(method: "GET", path: "/", timeout: .seconds(12))
            running = st["running"]?.bool ?? false
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            return
        }

        if let profs = try? await browserRPC(method: "GET", path: "/profiles", timeout: .seconds(10)) {
            let arr = (profs["profiles"]?.array ?? profs.array ?? []).compactMap { p -> String? in
                if let s = p.string { return s }
                return RosterText.trimmed(p["name"]) ?? RosterText.trimmed(p["id"])
            }
            profiles = arr
            if selectedProfile.isEmpty, let first = arr.first { selectedProfile = first }
        }

        guard running else {
            tabs = []
            activeTargetId = nil
            disconnectScreencast()
            stageView?.clear()
            return
        }

        if let tabsRes = try? await browserRPC(method: "GET", path: "/tabs", timeout: .seconds(12)) {
            let rawTabs = tabsRes["tabs"]?.array ?? tabsRes.array ?? []
            tabs = rawTabs.compactMap { t in
                guard let id = RosterText.trimmed(t["targetId"]) ?? RosterText.trimmed(t["id"]) else { return nil }
                return TabItem(
                    id: id,
                    title: RosterText.trimmed(t["title"]) ?? RosterText.trimmed(t["url"]) ?? id,
                    url: t["url"]?.string ?? ""
                )
            }
            if activeTargetId == nil || !tabs.contains(where: { $0.id == activeTargetId }) {
                activeTargetId = tabs.first?.id
            }
            if let cur = tabs.first(where: { $0.id == activeTargetId }) {
                currentUrl = cur.url
                if addressDraft.isEmpty { addressDraft = cur.url }
            }
        }
    }

    func setBrowserRunning(_ start: Bool) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await browserRPC(method: "POST", path: start ? "/start" : "/stop", timeout: .seconds(25))
            await refreshStatusAndTabs()
            if start && activeTargetId != nil {
                await connectScreencast()
            }
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func openNewTab(url: String = "about:blank") async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await browserRPC(method: "POST", path: "/tabs/open", body: .object(["url": .string(url)]), timeout: .seconds(20))
            if let tid = RosterText.trimmed(res["targetId"]) ?? RosterText.trimmed(res["id"]) {
                activeTargetId = tid
            }
            await refreshStatusAndTabs()
            await connectScreencast()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func focusTab(_ tab: TabItem) async {
        activeTargetId = tab.id
        currentUrl = tab.url
        addressDraft = tab.url
        _ = try? await browserRPC(method: "POST", path: "/tabs/focus", body: .object(["targetId": .string(tab.id)]), timeout: .seconds(12))
        await connectScreencast()
    }

    func closeTab(_ tab: TabItem) async {
        let encoded = tab.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tab.id
        _ = try? await browserRPC(method: "DELETE", path: "/tabs/\(encoded)", timeout: .seconds(12))
        if activeTargetId == tab.id { activeTargetId = nil }
        await refreshStatusAndTabs()
        if activeTargetId != nil { await connectScreencast() }
    }

    func navigateToAddress() async {
        var target = addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        if !target.contains("://") { target = "https://\(target)" }
        addressDraft = target
        guard let tid = activeTargetId else {
            await openNewTab(url: target)
            return
        }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await browserRPC(method: "POST", path: "/navigate", body: .object([
                "targetId": .string(tid),
                "url": .string(target),
            ]), timeout: .seconds(25))
            currentUrl = target
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func historyAction(_ js: String) async {
        guard let tid = activeTargetId else { return }
        _ = try? await browserRPC(method: "POST", path: "/act", body: .object([
            "kind": .string("evaluate"),
            "targetId": .string(tid),
            "fn": .string(js),
        ]), timeout: .seconds(12))
    }

    func sendTypedText() async {
        let text = typeInputDraft
        guard !text.isEmpty, let tid = activeTargetId else { return }
        typeInputDraft = ""
        _ = try? await browserRPC(method: "POST", path: "/act", body: .object([
            "kind": .string("insertText"),
            "targetId": .string(tid),
            "text": .string(text),
        ]), timeout: .seconds(12))
    }

    // MARK: Authenticated View-Only Screencast WS (`/browser/screencast?token=...`)

    func connectScreencast() async {
        disconnectScreencast()
        guard running, let tid = activeTargetId else { return }

        statusNote = "Starting live screencast…"
        do {
            let res = try await browserRPC(method: "POST", path: "/screencast", body: .object([
                "targetId": .string(tid),
                "maxWidth": .number(1280),
                "maxHeight": .number(800),
                "quality": .number(72),
            ]), timeout: .seconds(15))

            let wsURL: URL?
            if let wsPath = RosterText.trimmed(res["wsPath"]) {
                wsURL = Self.resolveWebSocketURL(base: account.baseURL, pathOrURL: wsPath)
            } else if let token = RosterText.trimmed(res["token"]) {
                let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
                wsURL = Self.resolveWebSocketURL(base: account.baseURL, pathOrURL: "/browser/screencast?token=\(encoded)")
            } else {
                wsURL = nil
            }
            guard let wsURL else {
                statusNote = "Screencast unavailable; capturing screenshot."
                await captureScreenshotFallback()
                return
            }

            let dec = BrowserFrameDecoder(
                decoded: { [weak self] frame, cgImage in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.pageCssSize = CGSize(width: frame.width, height: frame.height)
                        self.stageView?.show(cgImage, pageSize: self.pageCssSize)
                    }
                },
                skipped: { _ in },
                failed: {}
            )
            self.decoder = dec

            var req = URLRequest(url: wsURL)
            for (k, v) in client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
            let task = URLSession.shared.webSocketTask(with: req)
            self.wsTask = task
            task.resume()
            streaming = true
            statusNote = nil

            wsReceiveTask = Task { [weak self] in
                await self?.receiveScreencastLoop(task: task)
            }
        } catch {
            statusNote = "Screencast unavailable (\(OpenClawErrors.message(for: error))); using screenshot."
            await captureScreenshotFallback()
        }
    }

    private func receiveScreencastLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled && task === wsTask {
            do {
                let msg = try await task.receive()
                guard !Task.isCancelled else { return }
                switch msg {
                case .data(let data):
                    if let parsed = OpenClawLiveSupport.parseScreencastBinaryFrame(data) {
                        if let u = parsed.url, !u.isEmpty, u != currentUrl {
                            currentUrl = u
                        }
                        frameSeq += 1
                        let bf = BrowserFrame(
                            seq: frameSeq,
                            tab: activeTargetId,
                            epoch: nil,
                            width: parsed.cssWidth,
                            height: parsed.cssHeight,
                            jpeg: parsed.jpeg
                        )
                        _ = decoder?.push(bf)
                    }
                case .string(let text):
                    // Text frames carry `{ type: "ready" | "meta" }`.
                    if let d = text.data(using: .utf8),
                       let obj = try? JSONDecoder().decode(JSONValue.self, from: d),
                       let u = RosterText.trimmed(obj["url"]) {
                        currentUrl = u
                    }
                @unknown default:
                    break
                }
            } catch {
                guard !Task.isCancelled, task === wsTask else { return }
                streaming = false
                statusNote = "Screencast disconnected. Tap Refresh to reconnect."
                return
            }
        }
    }

    func disconnectScreencast() {
        wsReceiveTask?.cancel(); wsReceiveTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil); wsTask = nil
        decoder?.close(); decoder = nil
        streaming = false
    }

    func captureScreenshotFallback() async {
        guard let tid = activeTargetId else { return }
        if let res = try? await browserRPC(method: "POST", path: "/screenshot", body: .object(["targetId": .string(tid)]), timeout: .seconds(15)),
           let b64 = RosterText.trimmed(res["base64"]) ?? RosterText.trimmed(res["data"]),
           let data = Data(base64Encoded: b64),
           let cg = BrowserFrameDecoder.decode(data) {
            let size = CGSize(width: CGFloat(cg.width), height: CGFloat(cg.height))
            pageCssSize = size
            stageView?.show(cg, pageSize: size)
        }
    }

    private static func resolveWebSocketURL(base: URL, pathOrURL: String) -> URL? {
        if pathOrURL.hasPrefix("ws://") || pathOrURL.hasPrefix("wss://") || pathOrURL.hasPrefix("http://") || pathOrURL.hasPrefix("https://") {
            guard var comps = URLComponents(string: pathOrURL) else { return nil }
            if comps.scheme?.lowercased() == "https" { comps.scheme = "wss" }
            else if comps.scheme?.lowercased() == "http" { comps.scheme = "ws" }
            return comps.url
        }
        // Preserve any base path prefix on the gateway URL (e.g. `https://host/gw` + `/browser/screencast?token=...`).
        guard var baseComps = URLComponents(url: base, resolvingAgainstBaseURL: true),
              let relComps = URLComponents(string: pathOrURL) else { return nil }
        if baseComps.scheme?.lowercased() == "https" { baseComps.scheme = "wss" }
        else if baseComps.scheme?.lowercased() == "http" { baseComps.scheme = "ws" }
        let prefix = baseComps.path.hasSuffix("/") ? String(baseComps.path.dropLast()) : baseComps.path
        let suffix = relComps.path.hasPrefix("/") ? relComps.path : "/\(relComps.path)"
        baseComps.path = prefix + suffix
        baseComps.percentEncodedQuery = relComps.percentEncodedQuery
        baseComps.fragment = nil
        return baseComps.url
    }

    // MARK: BrowserStageHost (Translates touches/scrolls on HQ's `BrowserStageView` into `browser.request POST /act`)

    func stageSend(_ input: BrowserInput) {
        guard let tid = activeTargetId else { return }
        let cssW = pageCssSize.width
        let cssH = pageCssSize.height
        switch input {
        case .tap(let nx, let ny):
            let x = (nx * cssW).rounded()
            let y = (ny * cssH).rounded()
            Task {
                _ = try? await browserRPC(method: "POST", path: "/act", body: .object([
                    "kind": .string("clickCoords"),
                    "targetId": .string(tid),
                    "x": .number(x),
                    "y": .number(y),
                ]), timeout: .seconds(10))
            }
        case .scroll(_, _, let dx, let dy):
            Task {
                _ = try? await browserRPC(method: "POST", path: "/act", body: .object([
                    "kind": .string("evaluate"),
                    "targetId": .string(tid),
                    "fn": .string("() => window.scrollBy(\(dx), \(dy))"),
                ]), timeout: .seconds(10))
            }
        case .key(let k):
            Task {
                _ = try? await browserRPC(method: "POST", path: "/act", body: .object([
                    "kind": .string("press"),
                    "targetId": .string(tid),
                    "key": .string(k),
                ]), timeout: .seconds(10))
            }
        case .text(let s):
            Task {
                _ = try? await browserRPC(method: "POST", path: "/act", body: .object([
                    "kind": .string("insertText"),
                    "targetId": .string(tid),
                    "text": .string(s),
                ]), timeout: .seconds(10))
            }
        default:
            break
        }
    }

    func stageWillTap() {}
    func stageZoomed() {}
    func stageWatchTap() {
        statusNote = "Enable Interactive Control to tap or scroll the live page."
    }
}

struct OpenClawInteractiveBrowserSheet: View {
    @Bindable var model: OpenClawBrowserControllerModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Address bar & Nav buttons
                HStack(spacing: 8) {
                    Button { Task { await model.historyAction("() => history.back()") } } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!model.running)

                    Button { Task { await model.historyAction("() => history.forward()") } } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!model.running)

                    TextField("https://example.com", text: $model.addressDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { Task { await model.navigateToAddress() } }

                    Button { Task { await model.historyAction("() => location.reload()") } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(!model.running)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.hqFill3)

                // Tab strip
                if !model.tabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.tabs) { t in
                                let active = t.id == model.activeTargetId
                                HStack(spacing: 4) {
                                    Button(t.title.isEmpty ? "Tab" : String(t.title.prefix(20))) {
                                        Task { await model.focusTab(t) }
                                    }
                                    .font(Font.hq(.caption2).weight(active ? .semibold : .regular))
                                    Button {
                                        Task { await model.closeTab(t) }
                                    } label: {
                                        Image(systemName: "xmark").font(Font.hq(.caption2))
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(active ? Color.hqTint.opacity(0.18) : Color.hqFill3, in: Capsule())
                            }
                            Button { Task { await model.openNewTab() } } label: {
                                Image(systemName: "plus").font(Font.hq(.caption))
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                    }
                }

                if let err = model.errorMessage {
                    Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed).padding(6)
                } else if let note = model.statusNote {
                    Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).padding(6)
                }

                // Live Browser Stage (HQ's hardware-accelerated CALayer `BrowserStageView`)
                OpenClawBrowserStageRepresentable(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Quick text entry bar
                HStack(spacing: 8) {
                    TextField("Type into focused browser input…", text: $model.typeInputDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(Font.hq(.caption))
                        .onSubmit { Task { await model.sendTypedText() } }
                    Button("Send") { Task { await model.sendTypedText() } }
                        .buttonStyle(.borderedProminent)
                        .font(Font.hq(.caption))
                        .disabled(model.typeInputDraft.isEmpty || !model.running)
                    Button("Enter") { model.stageSend(.key("Enter")) }
                        .buttonStyle(.bordered)
                        .font(Font.hq(.caption))
                        .disabled(!model.running)
                }
                .padding(8)
                .background(Color.hqFill3)
            }
            .navigationTitle("Live Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Toggle("Control", isOn: $model.interactiveControl)
                        .toggleStyle(.button)
                        .font(Font.hq(.caption))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.stop()
                        dismiss()
                    }
                }
            }
            .task { await model.start() }
            .onDisappear { model.stop() }
        }
    }
}

private struct OpenClawBrowserStageRepresentable: UIViewRepresentable {
    let model: OpenClawBrowserControllerModel

    func makeUIView(context: Context) -> BrowserStageView {
        let stage = BrowserStageView(frame: .zero)
        model.bindStage(stage)
        return stage
    }

    func updateUIView(_ uiView: BrowserStageView, context: Context) {
        uiView.showsCursor = model.interactiveControl
    }
}
