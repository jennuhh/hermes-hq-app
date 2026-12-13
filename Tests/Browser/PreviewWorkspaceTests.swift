import Foundation
import Testing
import WebKit
@testable import HermesHQNative

@MainActor
struct PreviewWorkspaceTests {
    private let views = [
        "http://127.0.0.1:4173/?mode=one#top",
        "http://127.0.0.1:4173/?mode=two#top",
        "http://127.0.0.1:4173/?mode=two#bottom",
        "http://127.0.0.1:4174/?mode=two#bottom",
    ].map { URL(string: $0)! }

    @Test func addressesKeepOriginPathQueryAndFragment() {
        for a in views {
            for b in views { #expect(PreviewAddress.same(a, b) == (a == b)) }
        }
        let base = URL(string: "https://example.com")!
        #expect(PreviewAddress.same(base, URL(string: "https://EXAMPLE.com/")!))
        for variant in ["http://example.com", "https://example.com/a", "https://example.com:444/"] {
            #expect(!PreviewAddress.same(base, URL(string: variant)!))
        }
        #expect(!PreviewAddress.same(URL(string: "https://example.com/a%2Fb")!, URL(string: "https://example.com/a/b")!))
        #expect(!PreviewAddress.same(URL(string: "https://example.com/a/")!, URL(string: "https://example.com/a")!))
        #expect(!PreviewAddress.restorable(URL(string: "https://test:demo@example.com/")!))
        #expect(!PreviewAddress.restorable(URL(string: "file:///tmp/sample.html")!))
    }

    @Test func loopbackNeedsLocalOrForwardedGateway() {
        for raw in ["127.0.0.2", "127.1", "2130706433", "localhost.", "app.localhost", "[::1]", "[::ffff:127.0.0.1]"] {
            let url = "http://\(raw):4173/index"
            #expect(PreviewTarget(url, allowLoopback: false) == .unreachable(url))
        }
        #expect(PreviewTarget("localhost:4173", allowLoopback: true) == .page(URL(string: "http://localhost:4173")!))
    }

    @Test func pinsAndSelectionSurviveRestorationWithoutCrossingAccountsOrProfiles() throws {
        var history = PreviewHistory()
        let a = PreviewHistory.Scope(profile: "otto", chat: "one")
        let b = PreviewHistory.Scope(profile: "otto", chat: "two")
        let draft = PreviewHistory.Scope(profile: "otto", chat: nil)
        let other = PreviewHistory.Scope(profile: "ivy", chat: "one")
        history.save(a, pages: views, active: views[2])
        history.pin(views[0], profile: "otto", enabled: true)
        history.save(b, pages: [views[3]], active: views[3])
        history.save(draft, pages: [views[2]], active: views[2])
        history = try JSONDecoder().decode(PreviewHistory.self, from: JSONEncoder().encode(history))
        #expect(history.restore(a, limit: 8).pages == views)
        #expect(history.restore(a, limit: 8).active == views[2])
        #expect(history.restore(other, limit: 8).pages.isEmpty)
        #expect(history.restore(b, limit: 8).pages == [views[0], views[3]])
        #expect(history.restore(draft, limit: 8).pages == [views[0]])
        #expect(PreviewWorkspace.storeID("one") != PreviewWorkspace.storeID("two"))
        history.remove(profile: "otto", chat: "one")
        #expect(history.restore(a, limit: 8).pages == [views[0]])
        history.pin(views[0], profile: "otto", enabled: false)
        #expect(history.restore(a, limit: 8).pages.isEmpty)
        history.remove(profile: "otto")
        #expect(history.groups.isEmpty)
    }

    @Test func aNewPinDoesNotDisplaceTheSelectedPage() {
        var history = PreviewHistory()
        let scope = PreviewHistory.Scope(profile: "otto", chat: "one")
        history.save(scope, pages: Array(views[1...]), active: views[3])
        history.pin(views[0], profile: scope.profile, enabled: true)
        let restored = history.restore(scope, limit: 3)
        #expect(restored.pages == [views[0], views[1], views[3]])
        #expect(restored.active == views[3])
    }

    @Test func tabLifecycleAndAgentCloseUseTheWholeAddress() throws {
        let browser = PreviewTabController(initialURL: nil, label: "", botName: "otto", allowLoopback: true)
        defer { browser.teardownAllTabs() }
        browser.loadViewIfNeeded()
        #expect(browser.workspaceTabs.count == 1)
        // Locally supplied HTML avoids reaching any real server, even on a developer's machine.
        for url in views {
            browser.debugOpenDemoTab(html: "<p>sample</p>", baseURL: url, label: "sample")
        }
        let ids = browser.workspaceTabs.map(\.id)
        #expect(Set(ids).count == 4)
        browser.openOrFocus(url: views[1], label: "Second")
        #expect(browser.workspaceTabs.count == 4)
        #expect(browser.workspaceTabs.first(where: \.selected)?.id == ids[1])
        browser.closeMatching(views[3].absoluteString)
        #expect(browser.workspaceTabs.map(\.id) == Array(ids.prefix(3)))
        browser.selectWorkspaceTab(ids[0])
        #expect(browser.debugActiveURL == views[0])
        browser.closeWorkspaceTab(ids[0])
        #expect(browser.debugActiveURL == views[1])
        browser.newWorkspaceTab()
        #expect(browser.debugActiveURL == nil)
        #expect(browser.debugTabCount == 3)
    }

    @Test func memoryPressureKeepsTheTabStripAndOnlyReleasesBackgroundPages() {
        let browser = PreviewTabController(initialURL: nil, label: "", botName: "ivy", allowLoopback: true)
        defer { browser.teardownAllTabs() }
        let blank = URL(string: "about:blank")!
        browser.debugOpenDemoTab(html: "<p>A</p>", baseURL: blank, label: "A")
        browser.debugOpenDemoTab(html: "<p>B</p>", baseURL: views[1], label: "B")
        let ids = browser.workspaceTabs.map(\.id)
        let foreground = browser.debugActiveWebView
        #expect(browser.debugLiveTabCount == 2)
        browser.trimInactiveTabs()
        #expect(browser.workspaceTabs.map(\.id) == ids)
        #expect(browser.debugLiveTabCount == 1)
        #expect(browser.debugActiveWebView === foreground)
        browser.selectWorkspaceTab(ids[0])
        #expect(browser.debugActiveURL == blank)
        #expect(browser.debugLiveTabCount == 2)
        browser.selectWorkspaceTab(ids[1])
        #expect(browser.debugActiveWebView === foreground)
    }

    @Test func liveTabsPreservePageStateAndOnlyReadSelectedPage() async throws {
        let browser = PreviewTabController(initialURL: nil, label: "", botName: "ivy", allowLoopback: true)
        defer { browser.teardownAllTabs() }
        for index in 0..<2 {
            browser.debugOpenDemoTab(html: "<title>Page \(index)</title><div id='sample'>View \(index)</div>",
                                     baseURL: views[index], label: "")
            let web = try #require(browser.debugActiveWebView)
            let deadline = ContinuousClock.now + .seconds(12)
            while try await web.evaluateJavaScript("!!document.querySelector('#sample')") as? Bool != true {
                guard ContinuousClock.now < deadline else { Issue.record("HTML fixture timed out"); return }
                try await Task.sleep(for: .milliseconds(40))
            }
            _ = try await web.evaluateJavaScript("window.distinct = \(index)")
        }
        for index in [1, 0, 1] {
            browser.debugSelectTab(at: index)
            let page = await browser.readPage()
            #expect(page.text == "View \(index)")
            #expect(page.url == views[index].absoluteString)
            let web = try #require(browser.debugActiveWebView)
            let state = try await web.evaluateJavaScript("window.distinct") as? Int
            #expect(state == index)
        }
    }
}
