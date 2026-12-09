// Interactive OpenClaw Live Terminal view reusing HQ's SwiftTerm `HQTerminalView`.
// Implements OpenClaw 2026.10.2 admin-only PTY contract:
// - `terminal.open` / `terminal.attach` / `terminal.input` (checking `ok`) / `terminal.resize` (checking `ok`) / `terminal.close`
// - Live `terminal.data` fed exclusively via `OpenClawNativeRPC.terminalDataStream()` (off Debug ring & eventHub)
// - UTF-16 `seq` gap detection (`OpenClawTerminalSeqTracker`) triggering automatic re-attach if `dropIfSlow` drops chunks
// - Graceful `terminal.exit { reason: "detached" }` banner distinguishing operator takeover from shell exit.
// - `terminal.upload { sessionId, name, contentBase64 }` for the paperclip (the answered path is typed into the shell).
// [openclaw-look] The terminal is a pane the Live Workspace page embeds (`OpenClawTerminalPane`); the sheet wraps it.

import SwiftTerm
import SwiftUI
import UIKit

@MainActor @Observable
final class OpenClawTerminalSessionModel {
    @ObservationIgnored let client: any GatewayClient
    var sessionId: String
    var title: String
    var shell: String
    var cwd: String

    var statusBanner: String?
    var detachedByOtherOperator = false
    var exited = false
    var errorMessage: String?
    var attaching = false
    var needsKeyboard = false
    /// A bot opened this shell (the gateway's `owner` starts with "agent:").
    var agentOwned = false
    /// The tab's state once the shell is gone or taken: "exited (0)", "exited (signal 9)", "detached".
    var exitLabel: String?
    var uploading = false

    /// The web caps each uploaded file at 16 MiB.
    static let uploadLimit = 16 * 1024 * 1024

    @ObservationIgnored private var tracker = OpenClawTerminalSeqTracker(attachSeq: nil)
    @ObservationIgnored private var dataTask: Task<Void, Never>?
    @ObservationIgnored private var exitTask: Task<Void, Never>?
    @ObservationIgnored private weak var terminalView: HQTerminalView?
    @ObservationIgnored private var lastCols = 80
    @ObservationIgnored private var lastRows = 24

    init(client: any GatewayClient, sessionId: String, title: String, shell: String = "", cwd: String = "") {
        self.client = client
        self.sessionId = sessionId
        self.title = title
        self.shell = shell
        self.cwd = cwd
    }

    func bindTerminalView(_ view: HQTerminalView) {
        self.terminalView = view
    }

    func startAndAttach() async {
        startSubscriptions()
        await attachAndReplay()
    }

    func stop() {
        dataTask?.cancel(); dataTask = nil
        exitTask?.cancel(); exitTask = nil
    }

    private func startSubscriptions() {
        dataTask?.cancel()
        exitTask?.cancel()

        if let native = client as? any OpenClawNativeRPC {
            let sid = sessionId
            dataTask = Task { [weak self] in
                for await chunk in native.terminalDataStream() {
                    guard let self, !Task.isCancelled else { return }
                    guard chunk.sessionId == sid else { continue }
                    self.handleDataChunk(chunk)
                }
            }
            exitTask = Task { [weak self] in
                for await ev in native.openClawEvents(matching: ["terminal.exit"]) {
                    guard let self, !Task.isCancelled else { return }
                    guard ev.payload["sessionId"]?.string == sid else { continue }
                    self.handleExitEvent(ev.payload)
                }
            }
        }
    }

    func attachAndReplay() async {
        attaching = true
        errorMessage = nil
        detachedByOtherOperator = false
        exited = false
        exitLabel = nil
        statusBanner = nil
        defer { attaching = false }
        do {
            let res = try await client.openClawNativeRequest("terminal.attach", params: .object([
                "sessionId": .string(sessionId),
            ]), timeout: .seconds(15))
            if let t = RosterText.trimmed(res["title"]) { title = t }
            if let s = RosterText.trimmed(res["shell"]) { shell = s }
            if let c = RosterText.trimmed(res["cwd"]) { cwd = c }
            let seq = res["seq"]?.int
            tracker.reset(attachSeq: seq)
            let buffer = res["buffer"]?.string ?? ""
            // Clear screen + scrollback before replaying exact buffer snapshot.
            terminalView?.feed(text: "\u{1b}c\u{1b}[3J")
            if !buffer.isEmpty {
                let bytes = Array(buffer.utf8)
                terminalView?.feed(byteArray: bytes[...])
            }
            if lastCols > 0 && lastRows > 0 {
                await sendResize(cols: lastCols, rows: lastRows)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func handleDataChunk(_ chunk: OpenClawTerminalDataChunk) {
        switch tracker.receive(data: chunk.data, seq: chunk.seq) {
        case .duplicate:
            break
        case .emit(let text):
            let bytes = Array(text.utf8)
            terminalView?.feed(byteArray: bytes[...])
        case .needsReattach:
            // `terminal.data` uses `dropIfSlow: true`; recover seamlessly with single-flight re-attach!
            guard !attaching else { return }
            statusBanner = "Resyncing terminal output…"
            Task { await attachAndReplay() }
        }
    }

    private func handleExitEvent(_ payload: JSONValue) {
        let reason = RosterText.trimmed(payload["reason"])?.lowercased()
        if reason == "detached" {
            detachedByOtherOperator = true
            exitLabel = "detached"
            statusBanner = "Detached by another operator."
        } else {
            exited = true
            let code = payload["exitCode"]?.int
            let sig = payload["signal"]?.int.map(String.init) ?? RosterText.trimmed(payload["signal"])
            let err = RosterText.trimmed(payload["error"])
            if let code {
                exitLabel = "exited (\(code))"
            } else if let sig {
                exitLabel = "exited (signal \(sig))"
            } else {
                exitLabel = "exited"
            }
            if let err {
                statusBanner = "Terminal ended: \(err)"
            } else if let code {
                statusBanner = "Shell exited with code \(code)."
            } else if let sig {
                statusBanner = "Shell terminated by signal \(sig)."
            } else {
                statusBanner = "Terminal session ended."
            }
        }
    }

    func sendInput(_ text: String) {
        guard !text.isEmpty, !detachedByOtherOperator, !exited else { return }
        let sid = sessionId
        Task { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.client.openClawNativeRequest("terminal.input", params: .object([
                    "sessionId": .string(sid),
                    "data": .string(text),
                ]), timeout: .seconds(10))
                if res["ok"]?.bool == false {
                    self.errorMessage = "Terminal write rejected (session may be detached or closed)."
                }
            } catch {
                self.errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func sendResize(cols: Int, rows: Int) async {
        let clampedCols = max(2, min(500, cols))
        let clampedRows = max(2, min(200, rows))
        lastCols = clampedCols
        lastRows = clampedRows
        guard !detachedByOtherOperator, !exited else { return }
        do {
            let res = try await client.openClawNativeRequest("terminal.resize", params: .object([
                "sessionId": .string(sessionId),
                "cols": .number(Double(clampedCols)),
                "rows": .number(Double(clampedRows)),
            ]), timeout: .seconds(10))
            if res["ok"]?.bool == false {
                statusBanner = "Terminal resize ignored by gateway."
            }
        } catch {}
    }

    /// The paperclip: sends each file to the gateway (`terminal.upload`), then types the paths it answers into the shell.
    func uploadFiles(_ urls: [URL]) async {
        guard !urls.isEmpty, !uploading, !detachedByOtherOperator, !exited else { return }
        uploading = true
        errorMessage = nil
        defer { uploading = false }
        var paths: [String] = []
        for url in urls {
            let name = url.lastPathComponent
            let scoped = url.startAccessingSecurityScopedResource()
            let data = await Task.detached { try? Data(contentsOf: url) }.value
            if scoped { url.stopAccessingSecurityScopedResource() }
            guard let data else {
                errorMessage = "Could not read \(name)."
                return
            }
            guard data.count <= Self.uploadLimit else {
                errorMessage = "File exceeds the 16 MiB terminal upload limit: \(name)"
                return
            }
            do {
                let res = try await client.openClawNativeRequest("terminal.upload", params: .object([
                    "sessionId": .string(sessionId),
                    "name": .string(name),
                    "contentBase64": .string(data.base64EncodedString()),
                ]), timeout: .seconds(120))
                guard let path = RosterText.trimmed(res["path"]) else {
                    errorMessage = "Upload failed: the gateway did not return a path for \(name)."
                    return
                }
                switch Self.shellQuoted(path, shell: shell, style: RosterText.trimmed(res["uploadPathStyle"])) {
                case .success(let quoted):
                    paths.append(quoted)
                case .failure(let problem):
                    errorMessage = problem.message
                    return
                }
            } catch {
                errorMessage = OpenClawErrors.message(for: error)
                return
            }
        }
        sendInput(paths.joined(separator: " "))
    }

    struct UploadPathProblem: Error {
        var message: String
    }

    /// A path as one word for the shell in front, as the web's terminal does it: a native path in double quotes
    /// (a Windows drive or share path as it is, any other absolute path with \ " $ ` escaped); otherwise by the shell's
    /// name: PowerShell single quotes, cmd.exe double quotes (no % or !), a POSIX shell single quotes unless every
    /// character is plain. Any other shell is refused.
    static func shellQuoted(_ path: String, shell: String, style: String?) -> Result<String, UploadPathProblem> {
        let nativeProblem = UploadPathProblem(message: "Cannot safely insert the uploaded native file path")
        if style == "native" {
            guard !path.isEmpty, !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                return .failure(nativeProblem)
            }
            if path.range(of: #"^(?:[A-Za-z]:[\\/]|\\\\)"#, options: .regularExpression) != nil {
                return path.contains("\"") ? .failure(nativeProblem) : .success("\"\(path)\"")
            }
            guard path.hasPrefix("/") else { return .failure(nativeProblem) }
            var escaped = ""
            for character in path {
                if "\\\"$`".contains(character) { escaped.append("\\") }
                escaped.append(character)
            }
            return .success("\"\(escaped)\"")
        }
        let name = (shell.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "").lowercased()
        if name.range(of: #"^(?:pwsh|powershell)(?:\.exe)?$"#, options: .regularExpression) != nil {
            return .success("'" + path.replacingOccurrences(of: "'", with: "''") + "'")
        }
        if name.range(of: #"^cmd(?:\.exe)?$"#, options: .regularExpression) != nil {
            if path.contains("%") || path.contains("!") {
                return .failure(UploadPathProblem(message: "Cannot safely insert an uploaded path containing % or ! into cmd.exe"))
            }
            return .success("\"" + path.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
        }
        // An unknown shell name (the gateway sent none) is treated as POSIX, as HQ did before.
        if !name.isEmpty, name.range(of: #"^(?:(?:ba|da|a|k|z)?sh|fish)(?:\.exe)?$"#, options: .regularExpression) == nil {
            return .failure(UploadPathProblem(message: "Cannot safely insert an uploaded path into unsupported shell: \(name)"))
        }
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")
        let isPlain = !path.isEmpty && path.unicodeScalars.allSatisfy { plain.contains($0) }
        return .success(isPlain ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'")
    }

    func closeSession() async {
        stop()
        _ = try? await client.openClawNativeRequest("terminal.close", params: .object([
            "sessionId": .string(sessionId),
        ]), timeout: .seconds(12))
    }
}

/// One terminal on a page: the thin strips (taken over, resyncing, an error), the screen, and the iPhone's key bar.
/// The Live Workspace page shows one per open session; the full-screen sheet wraps one too.
struct OpenClawTerminalPane: View {
    @Bindable var model: OpenClawTerminalSessionModel
    /// The key bar under the screen (the page hides it for the sessions behind the one in front).
    var showsKeys = true

    var body: some View {
        VStack(spacing: 0) {
            strips
            OpenClawSwiftTermRepresentable(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(TerminalViewController.background))
            if showsKeys && !DeviceWord.isMac { keyBar }
        }
        .task { await model.startAndAttach() }
        .onDisappear { model.stop() }
    }

    @ViewBuilder private var strips: some View {
        if model.statusBanner != nil || model.errorMessage != nil || model.uploading {
            VStack(spacing: dp(6)) {
                if let banner = model.statusBanner {
                    OCNotice(banner, tone: .warn, systemImage: model.detachedByOtherOperator ? "person.2.slash" : "info.circle") {
                        if model.detachedByOtherOperator {
                            Button("Re-attach") { Task { await model.attachAndReplay() } }
                                .ocButton(.primary)
                        }
                    }
                }
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
                if model.uploading {
                    OCNotice("Uploading files…")
                }
            }
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(8))
            .frame(maxWidth: .infinity)
            .background(OCColor.page)
        }
    }

    /// Quick keys a phone keyboard lacks (Ctrl+C, Esc, Tab, arrows) and Paste.
    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: dp(6)) {
                termKey("Ctrl+C", "\u{03}")
                termKey("Esc", "\u{1b}")
                termKey("Tab", "\t")
                termKey("↑", "\u{1b}[A", spoken: "Up")
                termKey("↓", "\u{1b}[B", spoken: "Down")
                termKey("←", "\u{1b}[D", spoken: "Left")
                termKey("→", "\u{1b}[C", spoken: "Right")
                Button {
                    if let s = UIPasteboard.general.string, !s.isEmpty {
                        model.sendInput(s)
                    }
                } label: {
                    Text("Paste").font(Font.hqSystem(.caption, design: .monospaced))
                }
                .ocButton()
            }
            .padding(.horizontal, dp(10))
            .padding(.vertical, dp(6))
        }
        .background(Color(TerminalViewController.background))
    }

    private func termKey(_ label: String, _ seq: String, spoken: String? = nil) -> some View {
        Button { model.sendInput(seq) } label: {
            Text(label).font(Font.hqSystem(.caption, design: .monospaced))
        }
        .ocButton()
        .accessibilityLabel(spoken ?? label)
    }
}

/// One tab of a strip above a live view (a shell on the Terminal tab, a page on the Browser tab): its name, a small
/// badge, a state, and a close mark.
struct OpenClawLiveTabChip: View {
    var title: String
    var systemImage: String
    var badge: String?
    var status: String?
    var selected: Bool
    var closeLabel: String
    var onSelect: () -> Void
    var onClose: (() -> Void)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.small), style: .continuous)
        // A phone gets 44 pt to tap (the chip and its ✕); the chip's box stays 36 pt tall inside that.
        let hit = dp(DeviceWord.isMac ? 30 : 44)
        let inset = DeviceWord.isMac ? CGFloat(0) : dp(4)
        HStack(spacing: dp(8)) {
            Button(action: onSelect) {
                HStack(spacing: dp(6)) {
                    Image(systemName: systemImage)
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel3)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .foregroundStyle(selected ? Color.hqLabel : Color.hqLabel2)
                        .lineLimit(1)
                        .frame(maxWidth: dp(160), alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                    if let badge { OCChip(badge, tone: .ok) }
                    if let status {
                        Text(status)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel3)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: hit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(Font.hq(.caption2).weight(.semibold))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(minWidth: dp(DeviceWord.isMac ? 20 : 32), minHeight: hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(closeLabel)
            }
        }
        .padding(.horizontal, dp(10))
        .background { shape.fill(selected ? OCColor.inset : Color.clear).padding(.vertical, inset) }
        .overlay {
            if selected && OCLook.on {
                shape.strokeBorder(OCColor.strongEdge, lineWidth: HQShape.hairline).padding(.vertical, inset)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// A square icon button's face on a live view's toolbar (a `Menu` label too, which takes no button style).
struct OpenClawLiveIconFace: View {
    var systemName: String
    var on = false

    var body: some View {
        Image(systemName: systemName)
            .font(Font.hq(.subheadline).weight(.medium))
            .foregroundStyle(on ? OCColor.accentText : Color.hqLabel)
            .frame(width: dp(34), height: dp(34))
            .ocCardBack(.control, fill: OCColor.inset)
            .contentShape(Rectangle())
    }
}

/// The terminal alone on a full screen (kept for callers that present one session over a page).
struct OpenClawInteractiveTerminalSheet: View {
    @Bindable var model: OpenClawTerminalSessionModel
    var onDismiss: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OpenClawTerminalPane(model: model)
                .navigationTitle(model.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(model.needsKeyboard ? "Hide Keys" : "Keyboard") {
                            model.needsKeyboard.toggle()
                        }
                        .font(Font.hq(.caption))
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            model.stop()
                            onDismiss()
                            dismiss()
                        }
                    }
                }
        }
    }
}

struct OpenClawSwiftTermRepresentable: UIViewRepresentable {
    let model: OpenClawTerminalSessionModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> HQTerminalView {
        let view = HQTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), font: TerminalSettings.font())
        TerminalSettings.applyFont(to: view)
        view.nativeBackgroundColor = TerminalViewController.background
        view.nativeForegroundColor = TerminalViewController.foreground
        view.terminalDelegate = context.coordinator
        view.onPaste = { [weak model] text in model?.sendInput(text) }
        view.showsKeyboard = model.needsKeyboard
        model.bindTerminalView(view)
        return view
    }

    func updateUIView(_ uiView: HQTerminalView, context: Context) {
        uiView.showsKeyboard = model.needsKeyboard
        if model.needsKeyboard && !uiView.isFirstResponder {
            uiView.becomeFirstResponder()
        } else if !model.needsKeyboard && uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate {
        let model: OpenClawTerminalSessionModel
        init(model: OpenClawTerminalSessionModel) { self.model = model }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let text = String(decoding: data, as: UTF8.self)
            model.sendInput(text)
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            Task { await model.sendResize(cols: newCols, rows: newRows) }
        }

        func setTerminalTitle(source: TerminalView, title: String) {
            if !title.isEmpty { model.title = title }
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            UIApplication.shared.open(url)
        }

        func clipboardCopy(source: TerminalView, content: Data) {
            if let text = String(data: content, encoding: .utf8), !text.isEmpty {
                UIPasteboard.general.string = text
            }
        }
    }
}
