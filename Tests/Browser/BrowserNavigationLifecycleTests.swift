import Foundation
import Testing
import WebKit
@testable import HermesHQNative

@MainActor
struct BrowserNavigationLifecycleTests {
    @Test func wakeDuringReadSkipsBackoffAndCoalesces() async {
        let wake = BrowserViewerController.DiscoveryWake()
        let read = wake.generation
        wake.signal()
        wake.signal()
        let skipped = await wake.wait(after: read, seconds: 2)
        #expect(skipped)
        let next = wake.generation
        let sleeper = Task { await wake.wait(after: next, seconds: 2) }
        await Task.yield()
        wake.signal()
        let woke = await sleeper.value
        #expect(woke)
    }

    @Test func bufferedCommitCannotBecomeSuccessForAnotherDocument() async throws {
        let web = WKWebView(frame: .zero)
        let tab = PreviewTabController.BrowserTab(url: nil, label: "", webView: web)
        let navigation = try #require(web.loadHTMLString("<p>fixture</p>", baseURL: nil))
        let wait = PreviewTabController.NavigationWait(navigation, target: nil, generation: 0)
        tab.pendingNavigation = wait
        tab.documentGeneration = 1
        wait.resolve(.committed, in: tab)
        tab.documentGeneration = 2
        let buffered = await wait.value(in: tab)
        #expect(buffered?.generation == 1)
        #expect(!wait.isCurrent(in: tab))
        tab.documentGeneration = 1
        wait.invalidate()
        #expect(!wait.isCurrent(in: tab))
        web.stopLoading()
    }

    @Test func supersededBeforeResolutionCannotBeRevived() async {
        let tab = PreviewTabController.BrowserTab(url: nil, label: "", webView: WKWebView(frame: .zero))
        let wait = PreviewTabController.NavigationWait(nil, target: nil, generation: 0)
        tab.pendingNavigation = wait
        wait.invalidate()
        wait.resolve(.committed, in: tab)
        let result = await wait.value(in: tab)
        #expect(result == nil)
        #expect(!wait.isCurrent(in: tab))
    }

    @Test func releasingBackgroundPageEndsNavigationWithoutReportingSuccess() async {
        let tab = PreviewTabController.BrowserTab(url: nil, label: "", webView: WKWebView(frame: .zero))
        let wait = PreviewTabController.NavigationWait(nil, target: nil, generation: 0)
        tab.pendingNavigation = wait
        tab.webView = nil
        tab.checkHistory()
        wait.resolve(.committed, in: tab)
        let result = await wait.value(in: tab)
        #expect(result == nil)
        #expect(!wait.isCurrent(in: tab))
    }

    @Test func sameURLHistoryWorksWithoutURLOrLoadingNotifications() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        // Use a real document navigation: loadHTMLString's substitute data need not
        // create a native history entry, even when the base URL is visible.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        try "<p>fixture</p>".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let tab = PreviewTabController.BrowserTab(url: url, label: "", webView: web)
        let list = web.backForwardList
        _ = try #require(web.loadFileURL(url, allowingReadAccessTo: url))
        let limit = ContinuousClock.now + .seconds(15)
        while web.isLoading || list.currentItem?.url != url {
            try #require(ContinuousClock.now < limit)
            try await Task.sleep(for: .milliseconds(25))
        }
        let target = try #require(list.currentItem)

        // The JavaScript reply can precede the UI process's back/forward list update.
        @MainActor func pushSameURL() async throws {
            _ = try await web.evaluateJavaScript("history.pushState({step: 1}, ''); true")
            let deadline = ContinuousClock.now + .seconds(5)
            while list.backItem !== target || list.currentItem == nil || list.currentItem === target {
                try #require(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(list.currentItem?.url == target.url)
            try #require(web.url == target.url)
        }
        try await pushSameURL()
        let navigation = web.go(to: target)
        let wait = PreviewTabController.NavigationWait(navigation, target: target, generation: 0)
        tab.pendingNavigation = wait
        // No delegate or KVO installed: only WebKit's native list can confirm traversal.
        let result = await wait.value(in: tab)
        #expect(result?.outcome == .history)
        #expect(result?.url == url)
        #expect(web.backForwardList.currentItem === target)
        #expect(wait.isCurrent(in: tab))
        try await pushSameURL()
        #expect(!wait.isCurrent(in: tab))
    }
}
