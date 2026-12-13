import Foundation
import UIKit
import Testing
@testable import HermesHQNative

@MainActor @Suite("Transcript export", .serialized)
struct TranscriptExportTests {
    @Test func argumentsInAnyOrderAndAliases() throws {
        for arg in ["md notes.md redact", "redact notes.md markdown", "notes.md --redact MD"] {
            let request = try #require(TranscriptExportRequest(arg))
            #expect(request.format == "md")
            #expect(request.filename == "notes.md")
            #expect(request.redact)
        }
        #expect(TranscriptExportRequest("")?.format == "json")
        #expect(TranscriptExportRequest("snapshot")?.format == "json")
        #expect(TranscriptExportRequest("redact")?.redact == true)
        #expect(TranscriptExportRequest("notes.json")?.filename == "notes.json")
        #expect(TranscriptExportRequest("md html") == nil)
        #expect(TranscriptExportRequest("md a.md b.md redact") == nil)
        #expect(TranscriptExportRequest("--unknown") == nil)
    }

    @Test func namesAreConfinedAndDefaultsMatchGateway() throws {
        let plain = try #require(TranscriptExportRequest("html"))
        #expect(plain.outputFilename(serverFilename: nil, sessionId: "demo/../chat") == "hermes_session_demochat.html")
        #expect(plain.outputFilename(serverFilename: "../../demo.html", sessionId: "demo") == "demo.html")
        for path in ["../../notes.md", "folder\\notes.md"] {
            let request = try #require(TranscriptExportRequest("md \(path)"))
            #expect(request.outputFilename(serverFilename: "ignored.md", sessionId: "demo") == "notes.md")
        }
        #expect(plain.outputFilename(serverFilename: "..", sessionId: "demo") == "hermes_session_demo.html")
        #expect(plain.outputFilename(serverFilename: ".bad\u{0}:name.html", sessionId: "demo") == "badname.html")
        let long = String(repeating: "文", count: 200) + ".html"
        let bounded = plain.outputFilename(serverFilename: long, sessionId: "demo")
        #expect(bounded.utf8.count <= 240)
        #expect(bounded.hasSuffix(".html"))
    }

    @Test func exportParamsAndDeviceFile() async throws {
        for format in ["md", "html", "json"] {
            let f = MenusFixtureChat()
            f.script.on("session.export") { _, _ in ["filename": "server.json", "content": "Demo transcript — [REDACTED]"] }
            var shared: URL?
            f.session.slashHooks.shareExport = { shared = $0; return true }
            await f.session.performSlash("/save redact notes.\(format) \(format)", recordInput: true)
            let file = try #require(shared)
            defer { TranscriptExportRequest.removeStagedFile(file) }
            #expect(file.lastPathComponent == "notes.\(format)")
            #expect(try String(contentsOf: file, encoding: .utf8) == "Demo transcript — [REDACTED]")
            #expect(f.params("session.export") == [["session_id": .string(f.rid1), "profile": "default", "format": .string(format), "redact": true]])
            #expect(f.params("session.save").isEmpty)
            #expect(f.params("slash.exec").isEmpty)
        }
    }

    @Test func bareExportSendsExplicitDefaults() async throws {
        let f = MenusFixtureChat()
        f.script.on("session.export") { _, _ in ["filename": "hermes_session_demo.json", "content": "{}"] }
        var shared: URL?
        f.session.slashHooks.shareExport = { shared = $0; return true }
        await f.session.performSlash("/save", recordInput: true)
        let file = try #require(shared)
        defer { TranscriptExportRequest.removeStagedFile(file) }
        #expect(file.lastPathComponent == "hermes_session_demo.json")
        #expect(f.params("session.export").first?["redact"] == false)
        #expect(f.params("session.export").first?["format"] == "json")
    }

    @Test func missingExportNeverDowngradesRequestedOptions() async {
        for arg in ["redact", "json redact", "--redact json", "md", "html", "json notes.json", "notes.json"] {
            let f = MenusFixtureChat()
            f.script.on("session.export") { _, _ in throw RPCError(code: -32601, message: "unknown method", data: nil) }
            await f.session.performSlash("/save \(arg)", recordInput: true)
            #expect(f.params("session.save").isEmpty)
            #expect(f.params("slash.exec").isEmpty)
            #expect(f.session.messages.last?.plainText.contains(TranscriptExportRequest.legacyRefused) == true)
        }
    }

    @Test func bareLegacyRetainsExistingMessage() async {
        let f = MenusFixtureChat()
        f.script.on("session.export") { _, _ in throw RPCError(code: -32601, message: "unknown method", data: nil) }
        f.script.on("session.save") { _, _ in ["file": "/fixture/demo.json"] }
        await f.session.performSlash("/save", recordInput: true)
        #expect(f.params("session.save") == [["session_id": .string(f.rid1), "profile": "default"]])
        #expect(f.session.messages.last?.plainText == "slash:/save\nSaved transcript to /fixture/demo.json")
        #expect(f.params("slash.exec").isEmpty)
    }

    @Test func invalidResponseAndOtherErrorsNeverFallback() async {
        for code in [0, 4030, -32000] {
            let f = MenusFixtureChat()
            f.script.on("session.export") { _, _ in
                if code != 0 { throw RPCError(code: code, message: "Export refused", data: nil) }
                return ["filename": "demo.json"]
            }
            var shared = false
            f.session.slashHooks.shareExport = { _ in shared = true; return true }
            await f.session.performSlash("/save redact", recordInput: true)
            #expect(!shared)
            #expect(f.params("session.save").isEmpty)
        }
    }

    @Test func invalidArgumentsRunNoExport() async {
        let f = MenusFixtureChat()
        await f.session.performSlash("/save md html redact", recordInput: true)
        #expect(f.params("session.export").isEmpty)
        #expect(f.params("session.save").isEmpty)
        #expect(f.session.messages.last?.plainText.contains(TranscriptExportRequest.usage) == true)
    }

    @Test func legacyFailureNeverUsesGenericExecutor() async {
        let f = MenusFixtureChat()
        for method in ["session.export", "session.save"] {
            f.script.on(method) { _, _ in throw RPCError(code: -32601, message: "unknown method", data: nil) }
        }
        await f.session.performSlash("/save", recordInput: true)
        #expect(f.params("session.save").count == 1)
        #expect(f.params("slash.exec").isEmpty)
        #expect(f.params("command.dispatch").isEmpty)
    }

    @Test func rejectedPresentationRemovesStagedCopy() async throws {
        let f = MenusFixtureChat()
        f.script.on("session.export") { _, _ in ["content": "demo"] }
        var file: URL?
        f.session.slashHooks.shareExport = { file = $0; return false }
        await f.session.performSlash("/save", recordInput: true)
        let rejected = try #require(file)
        #expect(!FileManager.default.fileExists(atPath: rejected.path))
        #expect(f.params("session.save").isEmpty)
    }

    @Test func nativeSheetSharesFileAndCleansUp() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let f = MenusFixtureChat()
        f.session.title = "Demo export"
        f.session.messages = [
            ChatMessage(id: "demo-user", role: .user, parts: [.text("Export this demo conversation.")], timestamp: Date()),
            ChatMessage(id: "demo-assistant", role: .assistant, parts: [.text("Use /save md demo-transcript.md redact to share a redacted file.")], timestamp: Date())
        ]
        let screen = ChatViewController(session: f.session)
        ChatMenus.install(on: screen, account: f.session.account) {}
        let presentExport = f.session.slashHooks.shareExport
        var sharedFile: URL?
        f.session.slashHooks.shareExport = { file in sharedFile = file; return presentExport?(file) == true }
        let navigation = UINavigationController(rootViewController: screen)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // A newly attached window must finish appearing before UIKit can present a remote activity sheet.
        try await Task.sleep(for: .seconds(1))
        f.script.on("session.export") { _, _ in
            ["content": "# Demo transcript\n\nYou: Export this demo.\n\nHermes: [REDACTED]"]
        }
        await f.session.performSlash("/save md demo-transcript.md redact", recordInput: true)
        #expect(await waitUntil(timeout: .seconds(5)) {
            guard let sheet = MenusSheet.top(navigation) as? UIActivityViewController else { return false }
            return !sheet.isBeingPresented && sheet.viewIfLoaded?.window != nil
        })
        let sheet = try #require(MenusSheet.top(navigation) as? UIActivityViewController)
        let file = try #require(sharedFile)
        defer { TranscriptExportRequest.removeStagedFile(file) }
        #expect(FileManager.default.fileExists(atPath: file.path))
        sheet.completionWithItemsHandler?(nil, false, nil, nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await sheet.dismiss(animated: false)
    }
}
