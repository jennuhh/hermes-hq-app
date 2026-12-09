// Interactive OpenClaw Live Terminal view reusing HQ's SwiftTerm `HQTerminalView`.
// Implements OpenClaw 2026.10.2 admin-only PTY contract:
// - `terminal.open` / `terminal.attach` / `terminal.input` (checking `ok`) / `terminal.resize` (checking `ok`) / `terminal.close`
// - Live `terminal.data` fed exclusively via `OpenClawNativeRPC.terminalDataStream()` (off Debug ring & eventHub)
// - UTF-16 `seq` gap detection (`OpenClawTerminalSeqTracker`) triggering automatic re-attach if `dropIfSlow` drops chunks
// - Graceful `terminal.exit { reason: "detached" }` banner distinguishing operator takeover from shell exit.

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
            statusBanner = "Detached — another operator took over this terminal."
        } else {
            exited = true
            let code = payload["exitCode"]?.int
            let sig = payload["signal"]?.int.map(String.init) ?? RosterText.trimmed(payload["signal"])
            let err = RosterText.trimmed(payload["error"])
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

    func closeSession() async {
        stop()
        _ = try? await client.openClawNativeRequest("terminal.close", params: .object([
            "sessionId": .string(sessionId),
        ]), timeout: .seconds(12))
    }
}

struct OpenClawInteractiveTerminalSheet: View {
    @Bindable var model: OpenClawTerminalSessionModel
    var onDismiss: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let banner = model.statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: model.detachedByOtherOperator ? "person.2.slash" : "info.circle")
                            .foregroundStyle(Color.hqOrange)
                        Text(banner).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel)
                        Spacer()
                        if model.detachedByOtherOperator {
                            Button("Re-attach") { Task { await model.attachAndReplay() } }
                                .buttonStyle(.borderedProminent)
                                .font(Font.hq(.caption2))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.hqFill3)
                }

                if let err = model.errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.hqRed)
                        Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.hqFill3)
                }

                OpenClawSwiftTermRepresentable(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(TerminalViewController.background))

                // Quick terminal control strip (Ctrl+C, Esc, Tab, Arrows, Paste, Keyboard)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        termKey("Ctrl+C", "\u{03}")
                        termKey("Esc", "\u{1b}")
                        termKey("Tab", "\t")
                        termKey("↑", "\u{1b}[A")
                        termKey("↓", "\u{1b}[B")
                        termKey("←", "\u{1b}[D")
                        termKey("→", "\u{1b}[C")
                        Button("Paste") {
                            if let s = UIPasteboard.general.string, !s.isEmpty {
                                model.sendInput(s)
                            }
                        }
                        .buttonStyle(.bordered)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .background(Color(TerminalViewController.background))
            }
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
            .task { await model.startAndAttach() }
            .onDisappear { model.stop() }
        }
    }

    private func termKey(_ label: String, _ seq: String) -> some View {
        Button(label) { model.sendInput(seq) }
            .buttonStyle(.bordered)
            .font(Font.hqSystem(.caption, design: .monospaced))
    }
}

private struct OpenClawSwiftTermRepresentable: UIViewRepresentable {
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
