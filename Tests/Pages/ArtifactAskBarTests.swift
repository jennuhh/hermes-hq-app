import Testing
import UIKit
@testable import HermesHQNative

@Suite("Artifact Ask Bar & Duo layout")
struct ArtifactAskBarTests {
    @Test func messageFormatsPageAndTextArtifactPrompts() {
        let page = ArtifactAskBar.message("  Switch chart to weekly  ", file: "revenue.html", path: "reports/revenue.html", isPage: true)
        #expect(page.display == "On revenue.html:\nSwitch chart to weekly")
        #expect(page.text.contains("On revenue.html:\nSwitch chart to weekly"))
        #expect(page.text.contains("(File path: reports/revenue.html)"))
        #expect(page.text.contains("update the file in place"))

        let note = ArtifactAskBar.message("Summarize section 2", file: "plan.md", path: "plan.md", isPage: false)
        #expect(note.display == "On plan.md:\nSummarize section 2")
        #expect(note.text == note.display, "redundant path equal to file name and page-only instruction are omitted")
    }

    @Test func placeholderAdaptsToBotName() {
        #expect(ArtifactAskBar.placeholderText(for: "Otto") == "Ask Otto…")
        #expect(ArtifactAskBar.placeholderText(for: "  Ivy  ") == "Ask Ivy…")
        #expect(ArtifactAskBar.placeholderText(for: "the bot") == "Ask about this artifact…")
        #expect(ArtifactAskBar.placeholderText(for: nil) == "Ask about this artifact…")
    }

    @MainActor @Test func askBarSubmitsTrimmedTextAndClearsField() {
        let bar = ArtifactAskBar(botName: "Wren")
        var sent: [String] = []
        bar.onSend = { sent.append($0) }

        bar.text = "   "
        bar.submit()
        #expect(sent.isEmpty)

        bar.text = "  Make the header smaller  "
        bar.submit()
        #expect(sent == ["Make the header smaller"])
        #expect(bar.text.isEmpty)
    }

    @MainActor @Test func htmlPageSheetShowsAskBarWhenTalkableAndHidesWhenReadOnly() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ask-test-\(UUID().uuidString).html")
        try "<!doctype html><html><body><h1>Demo</h1></body></html>".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let readOnly = HTMLPageSheet(file: tmp, source: nil, tile: nil)
        readOnly.loadViewIfNeeded()
        #expect(findView("artifact.ask.bar", in: readOnly.view) == nil)

        var received: [(String, String)] = []
        let source = HTMLPageSheet.Source(
            path: "demo.html",
            context: MediaContext(accountId: "acc", profile: "otto", storedSessionId: "s1"),
            send: nil,
            botName: "Otto",
            comment: { text, display in received.append((text, display)) }
        )
        let talkable = HTMLPageSheet(file: tmp, source: source, tile: nil)
        talkable.loadViewIfNeeded()
        let bar = try #require(findView("artifact.ask.bar", in: talkable.view) as? ArtifactAskBar)
        bar.text = "Add a total row"
        bar.submit()
        #expect(received.count == 1)
        #expect(received[0].1.contains("Add a total row"))
    }

    @MainActor @Test func textViewerInstallsAskBarOnlyWhenHandlerProvided() throws {
        let plain = ArtifactTextViewController(title: "notes.md", markdown: true, language: nil) { "# Notes" }
        plain.loadViewIfNeeded()
        #expect(findView("artifact.ask.bar", in: plain.view) == nil)

        var received: [(String, String)] = []
        let interactive = ArtifactTextViewController(title: "notes.md", markdown: true, language: nil) { "# Notes" }
        interactive.askBotName = "Herald"
        interactive.askFilePath = "docs/notes.md"
        interactive.askHandler = { text, display in received.append((text, display)) }
        interactive.loadViewIfNeeded()
        let bar = try #require(findView("artifact.ask.bar", in: interactive.view) as? ArtifactAskBar)
        bar.text = "List open questions"
        bar.submit()
        #expect(received.count == 1)
        #expect(received[0].0.contains("docs/notes.md"))
        #expect(received[0].1 == "On notes.md:\nList open questions")
    }

    @MainActor @Test func openedArtifactsRespectIPhoneDuoSideSafeArea() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("duo-page-\(UUID().uuidString).html")
        try "<!doctype html><html><body><h1>Duo</h1></body></html>".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // iPhone Duo front screen: 466 × 678 pt with an 84 pt right vertical status/bar column.
        let duoFrame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let duoSafe = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 84)
        let usableWidth: CGFloat = 466 - 84

        let window: UIWindow = if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            UIWindow(windowScene: scene)
        } else {
            UIWindow(frame: duoFrame)
        }
        window.frame = duoFrame
        window.isHidden = false
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }
        let source = HTMLPageSheet.Source(
            path: "duo.html",
            context: MediaContext(accountId: "acc", profile: "otto", storedSessionId: "s1"),
            send: nil,
            botName: "Otto",
            comment: { _, _ in }
        )
        let page = HTMLPageSheet(file: tmp, source: source, tile: nil)
        page.additionalSafeAreaInsets = duoSafe
        window.rootViewController = page
        window.frame = duoFrame
        window.layoutIfNeeded()
        page.view.frame = duoFrame
        page.view.layoutIfNeeded()
        #expect(page.view.safeAreaInsets.right >= 84)
        let pageAsk = try #require(findView("artifact.ask.bar", in: page.view))
        #expect(pageAsk.frame.maxX <= usableWidth, "HTMLPageSheet Ask bar stays clear of the Duo's 84 pt side column")
        let web = try #require(findView("html.page", in: page.view))
        let webFrame = web.convert(web.bounds, to: page.view)
        #expect(webFrame.maxX <= usableWidth, "HTMLPageSheet web view stays clear of the Duo's 84 pt side column")
        #expect(webFrame.maxY <= pageAsk.frame.minY, "HTMLPageSheet web view sits above the Ask bar")

        let textVC = ArtifactTextViewController(title: "plan.md", markdown: true, language: nil) { "# Plan" }
        textVC.askBotName = "Otto"
        textVC.askHandler = { _, _ in }
        textVC.additionalSafeAreaInsets = duoSafe
        window.rootViewController = textVC
        window.frame = duoFrame
        window.layoutIfNeeded()
        textVC.view.frame = duoFrame
        textVC.view.layoutIfNeeded()
        #expect(textVC.view.safeAreaInsets.right >= 84)
        let textAsk = try #require(findView("artifact.ask.bar", in: textVC.view))
        let textBody = try #require(findView("artifact.text.body", in: textVC.view))
        #expect(textAsk.frame.maxX <= usableWidth, "ArtifactTextViewController Ask bar stays clear of the Duo's 84 pt side column")
        #expect(textBody.frame.maxX <= usableWidth, "ArtifactTextViewController body stays clear of the Duo's 84 pt side column")
        #expect(textBody.frame.maxY <= textAsk.frame.minY, "ArtifactTextViewController body sits above the Ask bar")
    }

    @MainActor private func findView(_ id: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == id { return root }
        for sub in root.subviews {
            if let hit = findView(id, in: sub) { return hit }
        }
        return nil
    }
}
