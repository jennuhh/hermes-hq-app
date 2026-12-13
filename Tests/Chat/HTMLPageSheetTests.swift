import Foundation
import UIKit
import Testing
@testable import HermesHQNative

// Owner, 2026-10-31: a bot's ::preview page opens live, and its buttons message the bot (the desktop's talk-back).
@Suite("HTML page sheet") @MainActor
struct HTMLPageSheetTests {
    /// The page in a window on the app's screen: it loads only once it appears (it takes the app's look first), and a
    /// window with no scene never appears.
    private func open(_ html: String, sent: @escaping (String) -> Void) throws -> (page: HTMLPageSheet, window: UIWindow) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("page-\(UUID().uuidString).html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        let source = HTMLPageSheet.Source(path: "/tmp/page.html", context: MediaContext(accountId: "t", profile: "default"),
                                          send: sent, botName: "Otto")
        let page = HTMLPageSheet(file: url, source: source)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = page
        window.isHidden = false
        return (page, window)
    }

    @Test func pageLoadsAndAsksForConfirmationOnlyForAValidPrompt() async throws {
        var prompts: [String] = []
        // Exercise the actual bridge after the off-main file read. The button click happens only if the
        // oversized message was rejected intact. A valid request still needs the owner's confirmation.
        let html = """
        <html><body><button id=b data-hermes-send="Show only Facebook">F</button>
        <script>window.addEventListener('load', async function() {
            const result = await window.hermes.send('x'.repeat(600));
            document.title = result.error || 'accepted';
            if (!result.ok && result.error === 'too_long') document.getElementById('b').click();
        })</script></body></html>
        """
        let shown = try open(html) { prompts.append($0) }
        defer { shown.window.isHidden = true }
        for _ in 0..<60 {
            if shown.page.presentedViewController is UIAlertController, shown.page.debugWebTitle == "too_long" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(shown.page.debugWebTitle == "too_long", "a 600-character prompt is refused, not cut")
        #expect(prompts.isEmpty, "a scripted click cannot authorize a hidden turn")
        let alert = try #require(shown.page.presentedViewController as? UIAlertController)
        #expect(alert.title == "Send Message to Otto?")
        #expect(alert.message?.hasSuffix("\n\nShow only Facebook") == true)
        #expect(alert.actions.map(\.title) == ["Cancel", "Send"])
        #expect(alert.actions.contains { $0.style == .cancel })
        #expect(alert.actions.contains { $0.style == .default && $0.title == "Send" })
    }

    @Test func pagesAreHTMLByName() {
        #expect(HTMLPageSheet.opens(name: "chart.html") && HTMLPageSheet.opens(name: "A.HTM"))
        #expect(!HTMLPageSheet.opens(name: "notes.md"))
    }

    @Test func aLonePageInASettledReplyIsAPageCard() {
        let style = ChatStyleCache.shared.style(for: .large)
        let blocks = MarkdownRenderer.render("Here.\n\n::preview{file=\"/a/chart.html\"}\n\nDone.", style: style, linkChips: true).blocks
        let cards = blocks.compactMap { if case .pageCard(let r) = $0 { return r } else { return nil } }
        #expect(cards.count == 1 && cards.first?.attachment.gatewayPath == "/a/chart.html")
        // While it streams (no chips) it is the file's row; another file is never a page card.
        let streaming = MarkdownRenderer.render("::preview{file=\"/a/chart.html\"}", style: style).blocks
        #expect(!streaming.contains { if case .pageCard = $0 { return true } else { return false } })
        let pdf = MarkdownRenderer.render("MEDIA:/a/report.pdf", style: style, linkChips: true).blocks
        #expect(!pdf.contains { if case .pageCard = $0 { return true } else { return false } })
    }
}
