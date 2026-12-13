// Interactive OpenClaw Managed Browser viewer reusing HQ's `BrowserStageView` + off-main-thread `BrowserFrameDecoder`.
// Implements OpenClaw 2026.10.2 `browser.request` routes (`GET /`, `POST /start`, `POST /stop`, `GET /profiles`,
// `GET /tabs`, `POST /tabs/open`, `POST /tabs/focus`, `DELETE /tabs/:id`, `POST /navigate`, `POST /act`, `POST /screencast`)
// plus authenticated view-only screencast WebSocket (`/browser/screencast?token=...`, binary `[uint32be len][JSON][JPEG]`)
// that automatically re-requests a fresh single-use token on gateway reconnect and falls back to `POST /screenshot`.
// [openclaw-look] The browser is a pane the Live Workspace page's Browser tab embeds (`OpenClawBrowserPane`): the web
// panel's toolbar order, page tabs as the same chips the Terminal strip uses, the Control switch on the pane.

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
    var connecting = false
    var statusNote: String?
    var errorMessage: String?
    var busy = false
    var typeInputDraft = ""
    var sendingText = false
    @ObservationIgnored private var streamGeneration = 0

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
        guard !Task.isCancelled else { return }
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
            currentUrl = ""
            addressDraft = ""
            typeInputDraft = ""
            statusNote = nil
            disconnectScreencast()
            stageView?.clear()
            return
        }

        do {
            let tabsRes = try await browserRPC(method: "GET", path: "/tabs", timeout: .seconds(12))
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
                updateURL(cur.url)
            } else {
                currentUrl = ""
                addressDraft = ""
                typeInputDraft = ""
                statusNote = nil
                disconnectScreencast()
                stageView?.clear()
            }
        } catch {
            if !Task.isCancelled { errorMessage = OpenClawErrors.message(for: error) }
        }
    }

    private func updateURL(_ url: String) {
        if addressDraft == currentUrl || addressDraft.isEmpty { addressDraft = url == "about:blank" ? "" : url }
        currentUrl = url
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
        guard !busy, interactiveControl, running else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await browserRPC(method: "POST", path: "/tabs/open", body: .object(["url": .string(url)]), timeout: .seconds(20))
            if let tid = RosterText.trimmed(res["targetId"]) ?? RosterText.trimmed(res["id"]) {
                activeTargetId = tid
                addressDraft = ""
                typeInputDraft = ""
            }
            await refreshStatusAndTabs()
            await connectScreencast()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func focusTab(_ tab: TabItem) async {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            if interactiveControl {
                _ = try await browserRPC(method: "POST", path: "/tabs/focus", body: .object(["targetId": .string(tab.id)]), timeout: .seconds(12))
            }
            activeTargetId = tab.id
            addressDraft = ""
            typeInputDraft = ""
            updateURL(tab.url)
            await connectScreencast()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func closeTab(_ tab: TabItem) async {
        guard !busy, interactiveControl else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        let encoded = tab.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tab.id
        do {
            _ = try await browserRPC(method: "DELETE", path: "/tabs/\(encoded)", timeout: .seconds(12))
            if activeTargetId == tab.id {
                activeTargetId = nil
                typeInputDraft = ""
                addressDraft = ""
                disconnectScreencast()
                stageView?.clear()
            }
            await refreshStatusAndTabs()
            if activeTargetId != nil { await connectScreencast() }
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func navigateToAddress() async {
        guard !busy, interactiveControl, running else { return }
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
        guard stageHasControl, let tid = activeTargetId else { return }
        do {
            _ = try await browserRPC(method: "POST", path: "/act", body: .object([
                "kind": .string("evaluate"),
                "targetId": .string(tid),
                "fn": .string(js),
            ]), timeout: .seconds(12))
            errorMessage = nil
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func sendTypedText() async {
        let text = typeInputDraft
        guard stageHasControl, !sendingText, !text.isEmpty, let tid = activeTargetId else { return }
        sendingText = true
        defer { sendingText = false }
        do {
            _ = try await browserRPC(method: "POST", path: "/act", body: .object([
                "kind": .string("insertText"),
                "targetId": .string(tid),
                "text": .string(text),
            ]), timeout: .seconds(12))
            if activeTargetId == tid, typeInputDraft == text { typeInputDraft = "" }
            errorMessage = nil
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    // MARK: Authenticated View-Only Screencast WS (`/browser/screencast?token=...`)

    func connectScreencast() async {
        disconnectScreencast()
        guard running, let tid = activeTargetId else { return }

        let generation = streamGeneration
        connecting = true
        defer { if streamGeneration == generation { connecting = false } }
        statusNote = "Starting live screencast…"
        do {
            let res = try await browserRPC(method: "POST", path: "/screencast", body: .object([
                "targetId": .string(tid),
                "maxWidth": .number(1280),
                "maxHeight": .number(800),
                "quality": .number(72),
            ]), timeout: .seconds(15))

            guard !Task.isCancelled, streamGeneration == generation, tid == activeTargetId else { return }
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
                statusNote = "Live view unavailable. Capturing a screenshot…"
                await captureScreenshotFallback()
                return
            }

            let dec = BrowserFrameDecoder(
                decoded: { [weak self] frame, cgImage in
                    Task { @MainActor [weak self] in
                        guard let self, self.streamGeneration == generation else { return }
                        self.pageCssSize = CGSize(width: frame.width, height: frame.height)
                        self.stageView?.show(cgImage, pageSize: self.pageCssSize)
                    }
                },
                skipped: { _ in },
                failed: {}
            )
            self.decoder = dec

            var req = URLRequest(url: wsURL)
            if Self.isSameWebSocketOrigin(wsURL, gatewayBaseURL: account.baseURL) {
                for (k, v) in client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
            }
            let task = OpenClawWebSurfacePolicy.noRedirectSession.webSocketTask(with: req)
            self.wsTask = task
            task.resume()
            streaming = true
            statusNote = nil

            wsReceiveTask = Task { [weak self] in
                await self?.receiveScreencastLoop(task: task)
            }
        } catch {
            guard !Task.isCancelled, streamGeneration == generation else { return }
            statusNote = "Live view unavailable. Capturing a screenshot…"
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
                            updateURL(u)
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
                        updateURL(u)
                    }
                @unknown default:
                    break
                }
            } catch {
                guard !Task.isCancelled, task === wsTask else { return }
                streaming = false
                statusNote = "Live view disconnected."
                return
            }
        }
    }

    func disconnectScreencast() {
        streamGeneration += 1
        connecting = false
        wsReceiveTask?.cancel(); wsReceiveTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil); wsTask = nil
        decoder?.close(); decoder = nil
        streaming = false
    }

    func captureScreenshotFallback() async {
        guard let tid = activeTargetId else { return }
        let generation = streamGeneration
        if let res = try? await browserRPC(method: "POST", path: "/screenshot", body: .object(["targetId": .string(tid)]), timeout: .seconds(15)),
           generation == streamGeneration, tid == activeTargetId,
           let b64 = RosterText.trimmed(res["base64"]) ?? RosterText.trimmed(res["data"]),
           let data = Data(base64Encoded: b64),
           let cg = BrowserFrameDecoder.decode(data) {
            let size = CGSize(width: CGFloat(cg.width), height: CGFloat(cg.height))
            pageCssSize = size
            stageView?.show(cg, pageSize: size)
            statusNote = "Live view unavailable. Showing a screenshot."
        } else if generation == streamGeneration {
            statusNote = "Couldn’t load the browser view."
        }
    }

    nonisolated static func isSameWebSocketOrigin(_ wsURL: URL, gatewayBaseURL base: URL) -> Bool {
        let expectedScheme: String
        switch (base.scheme ?? "").lowercased() {
        case "https", "wss": expectedScheme = "wss"
        case "http", "ws": expectedScheme = "ws"
        default: return false
        }
        guard let wsScheme = wsURL.scheme?.lowercased(), wsScheme == expectedScheme,
              let baseHost = base.host?.lowercased(), !baseHost.isEmpty,
              let wsHost = wsURL.host?.lowercased(), wsHost == baseHost,
              wsURL.user == nil, wsURL.password == nil else {
            return false
        }
        let defaultPort = expectedScheme == "wss" ? 443 : 80
        let basePort = base.port ?? defaultPort
        let wsPort = wsURL.port ?? defaultPort
        return wsPort == basePort
    }

    /// Resolves a server-supplied screencast WebSocket path or URL strictly within `base`'s origin
    /// (matching scheme without `https` -> `ws` downgrade, matching host, and matching port).
    nonisolated static func resolveWebSocketURL(base: URL, pathOrURL: String) -> URL? {
        let trimmed = pathOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        let expectedScheme: String
        switch (base.scheme ?? "").lowercased() {
        case "https", "wss": expectedScheme = "wss"
        case "http", "ws": expectedScheme = "ws"
        default: return nil
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("ws://") || lower.hasPrefix("wss://") || lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard var comps = URLComponents(string: trimmed),
                  comps.user == nil, comps.password == nil else { return nil }
            let s = (comps.scheme ?? "").lowercased()
            if s == "https" { comps.scheme = "wss" }
            else if s == "http" { comps.scheme = "ws" }
            else { comps.scheme = s }
            guard let resolved = comps.url,
                  isSameWebSocketOrigin(resolved, gatewayBaseURL: base) else {
                return nil
            }
            return resolved
        }
        // Reject scheme-relative (`//host`), backslash, or explicit-authority strings.
        guard !trimmed.hasPrefix("//"), !trimmed.contains("\\"),
              var baseComps = URLComponents(url: base, resolvingAgainstBaseURL: true),
              let relComps = URLComponents(string: trimmed),
              relComps.scheme == nil, relComps.host == nil,
              relComps.user == nil, relComps.password == nil, relComps.port == nil else {
            return nil
        }
        baseComps.scheme = expectedScheme
        let prefix = baseComps.path.hasSuffix("/") ? String(baseComps.path.dropLast()) : baseComps.path
        let suffix = relComps.path.hasPrefix("/") ? relComps.path : "/\(relComps.path)"
        baseComps.path = prefix + suffix
        baseComps.percentEncodedQuery = relComps.percentEncodedQuery
        baseComps.fragment = nil
        guard let resolved = baseComps.url,
              isSameWebSocketOrigin(resolved, gatewayBaseURL: base) else {
            return nil
        }
        return resolved
    }

    // MARK: BrowserStageHost (Translates touches/scrolls on HQ's `BrowserStageView` into `browser.request POST /act`)

    func stageSend(_ input: BrowserInput) {
        guard stageHasControl, let tid = activeTargetId else { return }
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
        statusNote = "Turn on Control to interact with this page."
    }
}

/// The browser on a page: the status line, the web panel's toolbar (back, forward, reload, address, open in your
/// browser, more actions), the strip of page tabs, the live picture and the type bar. The Live Workspace page's Browser
/// tab hosts it; the sheet wraps it. Whoever hosts it starts and stops the model.
struct OpenClawBrowserPane: View {
    @Bindable var model: OpenClawBrowserControllerModel
    /// Starts or stops the gateway's browser (the page passes its own, which also says so in its notice strip).
    var setRunning: ((Bool) async -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL
    /// Start or Stop is on its way (the page's own call does not touch the browser model's `busy`).
    @State private var switching = false

    init(model: OpenClawBrowserControllerModel, setRunning: ((Bool) async -> Void)? = nil) {
        self.model = model
        self.setRunning = setRunning
    }

    private var wide: Bool { sizeClass == .regular }
    private var working: Bool { model.busy || switching }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            statusLine
            if model.running {
                toolbar
                tabStrip
            }
            note
            page
            if model.stageHasControl { typeBar }
        }
        .onChange(of: model.interactiveControl) { _, enabled in
            if enabled && model.streaming { model.statusNote = nil }
        }
    }

    // MARK: Status line

    private var statusLine: some View {
        HStack(spacing: dp(10)) {
            OCChip(model.running ? "Running" : "Stopped", tone: model.running ? .ok : .neutral, dot: true)
            profile
            Spacer(minLength: 0)
            if !wide && model.running { controlSwitch }
            if model.running && model.interactiveControl {
                Button(wide ? "Stop browser" : "Stop") { Task { await run(false) } }
                    .ocButton(.danger)
                    .disabled(working)
            }
        }
    }

    @ViewBuilder private var profile: some View {
        if !model.selectedProfile.isEmpty {
            let words = wide ? "Browser profile: \(model.selectedProfile)" : "Profile: \(model.selectedProfile)"
            if model.profiles.count > 1 {
                Menu {
                    ForEach(model.profiles, id: \.self) { name in
                        Button {
                            guard name != model.selectedProfile else { return }
                            model.selectedProfile = name
                            Task { await model.start() }
                        } label: {
                            if name == model.selectedProfile { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                } label: {
                    OCMenuLabel(text: words, bare: true)
                }
                .accessibilityLabel("Browser profile")
                .accessibilityValue(model.selectedProfile)
            } else {
                Text(words)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }
        }
    }

    /// Off means watch only; on means taps and typing are sent to the page.
    private var controlSwitch: some View {
        HStack(spacing: dp(8)) {
            Text("Control")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel)
                .accessibilityHidden(true)
            Toggle("Control", isOn: $model.interactiveControl)
                .labelsHidden()
                .ocSwitch()
                .accessibilityLabel("Control")
                .accessibilityHint("Off means watch only")
        }
        .fixedSize()
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: dp(8)) {
            iconButton("chevron.left", "Back") { Task { await model.historyAction("() => history.back()") } }
                .disabled(!model.stageHasControl)
            iconButton("chevron.right", "Forward") { Task { await model.historyAction("() => history.forward()") } }
                .disabled(!model.stageHasControl)
            if model.busy && model.running {
                iconButton("xmark", "Stop loading") { Task { await model.historyAction("() => window.stop()") } }
                    .disabled(!model.stageHasControl)
            } else {
                iconButton("arrow.clockwise", "Reload") { Task { await model.historyAction("() => location.reload()") } }
                    .disabled(!model.stageHasControl)
            }
            TextField("Address", text: $model.addressDraft)
                .ocField()
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.go)
                .onSubmit { Task { await model.navigateToAddress() } }
                .accessibilityLabel("Address")
                .disabled(!model.interactiveControl)
            Menu {
                Section("More actions") {
                    Button {
                        if let url = currentWebURL { openURL(url) }
                    } label: {
                        Label("Open in your browser", systemImage: "arrow.up.forward.square")
                    }
                    .disabled(currentWebURL == nil)
                    Button {
                        UIPasteboard.general.string = model.currentUrl
                    } label: {
                        Label("Copy URL", systemImage: "square.on.square")
                    }
                    .disabled(model.currentUrl.isEmpty)
                }
            } label: {
                OpenClawLiveIconFace(systemName: "ellipsis")
            }
            .accessibilityLabel("More actions")
            if wide { controlSwitch }
        }
    }

    private var currentWebURL: URL? {
        let text = model.currentUrl.isEmpty ? model.addressDraft : model.currentUrl
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { OpenClawLiveIconFace(systemName: symbol) }
            .ocPress()
            .accessibilityLabel(label)
    }

    // MARK: Page tabs

    private var tabStrip: some View {
        HStack(spacing: dp(6)) {
            OpenClawLiveTabs(selection: model.activeTargetId) {
                ForEach(model.tabs) { tab in
                    OpenClawLiveTabChip(
                        title: tab.title.isEmpty ? "New tab" : tab.title,
                        systemImage: "globe",
                        selected: tab.id == model.activeTargetId,
                        closeLabel: "Close tab \(tab.title)",
                        onSelect: { Task { await model.focusTab(tab) } },
                        onClose: model.interactiveControl ? { Task { await model.closeTab(tab) } } : nil
                    )
                    .id(tab.id)
                }
            }
            if model.interactiveControl {
                iconButton("plus", "New tab") { Task { await model.openNewTab() } }
            }
        }
        .disabled(working)
    }

    // MARK: Page

    @ViewBuilder private var note: some View {
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        } else if let status = model.statusNote {
            OCNotice(status) {
                if model.running, model.activeTargetId != nil, !model.streaming, !model.connecting {
                    Button("Reconnect") { Task { await model.connectScreencast() } }.ocButton()
                }
            }
        } else if model.busy && model.running {
            OCNotice("Loading page…")
        }
    }

    @ViewBuilder private var page: some View {
        if model.running && model.activeTargetId == nil {
            OCEmpty("No browser tabs", message: model.interactiveControl ? "Use the plus button to open a tab." : "Turn on Control to open a tab.", systemImage: "rectangle.on.rectangle")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ocCardBack()
        } else if model.running {
            // The live picture of the gateway's browser (`BrowserStageView`): taps and scrolls on it go to the real page.
            OpenClawBrowserStageRepresentable(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ocCardBack()
        } else {
            OCEmpty("The gateway browser is not running.", systemImage: "globe") {
                Button(working ? "Starting…" : "Start browser") { Task { await run(true) } }
                    .ocButton(.primary)
                    .disabled(working)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ocCardBack()
        }
    }

    /// A phone keyboard cannot type straight into a picture, so text goes through this bar.
    private var typeBar: some View {
        HStack(spacing: dp(8)) {
            TextField("Type on the page", text: $model.typeInputDraft)
                .ocField()
                .onSubmit { Task { await model.sendTypedText() } }
            Button("Send") { Task { await model.sendTypedText() } }
                .ocButton()
                .disabled(model.typeInputDraft.isEmpty || model.sendingText)
            Button("Enter") { model.stageSend(.key("Enter")) }
                .ocButton()
                .disabled(!model.stageHasControl)
        }
    }

    private func run(_ start: Bool) async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        if let setRunning { await setRunning(start) } else { await model.setBrowserRunning(start) }
    }
}

/// The browser alone on a full screen (kept for callers that present it over a page).
struct OpenClawInteractiveBrowserSheet: View {
    @Bindable var model: OpenClawBrowserControllerModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OpenClawBrowserPane(model: model)
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(10))
                .background(OCColor.page.ignoresSafeArea())
                .tint(OCColor.accentText)
                .navigationTitle("Live Browser")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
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
