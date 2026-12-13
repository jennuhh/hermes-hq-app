import Foundation
import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite("OpenClaw layouts and usage reports")
struct OpenClawLookTests {
    @Test("A split pane reserves space for titles before adding another column")
    func paneColumns() {
        #expect(OCPaneLayout.columns(width: dp(440), regular: true, accessibility: false) == 1)
        #expect(OCPaneLayout.columns(width: dp(800), regular: true, accessibility: false) == 2)
        #expect(OCPaneLayout.columns(width: dp(1100), regular: true, accessibility: false) == 3)
        #expect(OCPaneLayout.columns(width: dp(1100), regular: true, accessibility: true) == 1)
        #expect(OCPaneLayout.columns(width: dp(800), regular: false, accessibility: false) == 1)
    }

    @Test("A pinned OpenClaw page uses one tab header and keeps its original route")
    func pinnedPageBar() throws {
        let row = MoreRow(id: "openclaw-dashboards", title: "Dashboards", symbol: nil, image: nil, tile: .clear) {
            MorePageController(title: "Dashboards", identifier: "openclaw.dashboards.page", EmptyView())
        }
        let nav = try #require(PagesTabs.pageTab(row, openClaw: true))
        let root = try #require(nav.viewControllers.first)
        let item = root.navigationItem
        #expect(nav.tabBarItem.tag == TabChoice.page(row.id).tag)
        #expect(nav.tabBarItem.accessibilityIdentifier == "tab-page-openclaw-dashboards")
        #expect(root.title == row.title)
        #if targetEnvironment(macCatalyst)
        #expect(!OCLookBar.isTab(item))
        #expect(item.largeTitleDisplayMode == .never)
        #else
        // Simulate both a SwiftUI page joining its stack and its owner marking the bar again.
        OCLookBar.markOwner(of: root.view)
        OCLookBar.mark(item)
        #expect(OCLookBar.isTab(item))
        #expect(!OCLookBar.isMarked(item))
        #expect(!OCLookBar.isRound(item))
        #expect(item.largeTitleDisplayMode == .inline)
        #expect(ListBarAppearance.owns(item))
        let reference = try #require(root.contentScrollView(for: .top))
        #expect(!reference.isScrollEnabled)
        #expect(reference.superview == nil)
        #expect(item.scrollEdgeAppearance?.backgroundColor != nil)
        OCLookBar.applyTabBar(to: item)
        #expect(item.standardAppearance?.backgroundColor == HQPalette.page)
        #endif
        let pushed = try #require(row.make())
        #expect(!OCLookBar.isTab(pushed.navigationItem))
        #expect(OCLookBar.isMarked(pushed.navigationItem))
        #expect(pushed.navigationItem.largeTitleDisplayMode == .never)
    }

    @Test("Switching extension pages cannot replace a pinned Skills tab")
    func skillsHubTabHistory() throws {
        let fake = FakeOpenClawNativeClient()
        let row = MoreRow(id: "openclaw-skills", title: "Skills", symbol: nil, image: nil, tile: .clear) {
            OpenClawSkillsScreen.make(client: fake, account: fake.account)
        }
        let nav = try #require(PagesTabs.pageTab(row, openClaw: true))
        let original = try #require(nav.topViewController)
        for choice in [OCSkillsHubTab.plugins, .workshop, .skills] {
            OCSkillsHub.open(choice, from: nav.topViewController, client: fake, account: fake.account)
            #expect(nav.viewControllers.first === original)
            #expect(nav.topViewController?.title == choice.title)
            #expect(nav.viewControllers.count == (choice == .skills ? 1 : 2))
        }
        #expect(nav.topViewController === original)
    }

    @Test("Shared More pages use the current account's bar and preserve custom title views")
    func sharedPageBars() throws {
        let usage = MoreRow(id: "usage", title: "Usage", symbol: nil, image: nil, tile: .clear) {
            MorePageController(title: "Usage", identifier: "more-usage.page", EmptyView())
        }
        let hermes = try #require(PagesTabs.pageTab(usage, openClaw: false)?.viewControllers.first)
        #expect(!OCLookBar.isTab(hermes.navigationItem))
        #expect(hermes.navigationItem.largeTitleDisplayMode == .never)

        let claw = try #require(PagesTabs.pageTab(usage, openClaw: true)?.viewControllers.first)
        #expect(OCLookBar.isTab(claw.navigationItem) == !DeviceWord.isMac)
        let custom = try #require(usage.make())
        let titleView = UIView()
        custom.navigationItem.titleView = titleView
        OCLookBar.stylePinnedPage(custom)
        #expect(!OCLookBar.isTab(custom.navigationItem))
        #expect(custom.navigationItem.titleView === titleView)
        #expect(custom.navigationItem.largeTitleDisplayMode == .never)
    }

    @Test func dailyTotalsNeedNotContainTokenTypes() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("sessions.usage") { _, _ in
            ["aggregates": [
                "costDaily": [["date": "2026-10-01", "totalCost": 1.2]],
                "daily": [["date": "2026-10-01", "tokens": 820, "cost": 1.2]]
            ]]
        }
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        await report.loadAll()
        #expect(report.hasCurrentReport)
        #expect(!report.hasDailyBreakdown)
        #expect(report.daily.first?.totalTokens == 820)
        #expect(report.daily.first?.cost == 1.2)
        client.on("sessions.usage") { _, _ in
            ["costDaily": [["date": "2026-10-01", "input": 700, "output": 120]]]
        }
        await report.loadAll()
        #expect(report.hasDailyBreakdown)
        #expect(report.daily.first?.totalTokens == 820)
    }

    @Test func failedRangeChangeDoesNotRelabelEarlierNumbers() async {
        let client = FakeOpenClawNativeClient()
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        client.on("sessions.usage") { _, _ in ["totals": ["totalTokens": 120]] }
        await report.loadAll()
        client.on("sessions.usage") { _, _ in throw URLError(.notConnectedToInternet) }
        await report.loadAll()
        #expect(report.hasCurrentReport)
        #expect(report.errorMessage != nil)
        report.selectedRange = "7d"
        await report.loadAll()
        #expect(!report.hasCurrentReport)
        #expect(report.errorMessage != nil)
    }

    @Test func newestReportWinsAndFinishesItsOwnRefresh() async {
        let client = FakeOpenClawNativeClient()
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, gate) = AsyncStream<Void>.makeStream()
        client.on("sessions.usage") { params, _ in
            if params["range"]?.string == "30d" {
                signal.finish()
                for await _ in resume {}
                return ["totals": ["totalTokens": 900]]
            }
            return ["totals": ["totalTokens": 55]]
        }
        let first = Task { await report.loadAll() }
        for await _ in started {}
        report.selectedRange = "7d"
        await report.loadAll()
        #expect(!report.loading)
        gate.finish()
        await first.value
        #expect(report.hasCurrentReport)
        #expect(report.totalTokens == 55)
    }

    @Test func pinnedSessionFiltersFollowEditsAndClearing() {
        let client = FakeOpenClawNativeClient()
        let id = UUID().uuidString
        let report = OpenClawUsageExtraModel(client: client, pinScope: id)
        report.togglePinnedView()
        defer { report.togglePinnedView() }
        report.filterText = "agent:otto"
        report.filterChannel = "web"
        let reopened = OpenClawUsageExtraModel(client: client, pinScope: id)
        #expect(reopened.filterText == "agent:otto")
        #expect(reopened.filterChannel == "web")
        reopened.clearFilters()
        #expect(!OpenClawUsageExtraModel(client: client, pinScope: id).hasFilters)
    }

    @Test func scratchpadRequiresSuccessfulLoadAndGuardsByteLimit() async {
        let client = FakeOpenClawNativeClient()
        let notes = OpenClawCronScratchpadModel(client: client, jobId: "release", jobTitle: "Release")
        client.on("cron.scratch.get") { _, _ in throw URLError(.notConnectedToInternet) }
        await notes.load()
        await notes.save(clear: true)
        #expect(!client.recordedCalls.contains { $0.method == "cron.scratch.set" })
        client.on("cron.scratch.get") { _, _ in ["scratch": ["content": "Hi"], "currentRevision": 1, "maxBytes": 4] }
        await notes.load()
        notes.content = "Hi 🏡"
        #expect(notes.overLimit)
        await notes.save()
        #expect(!client.recordedCalls.contains { $0.method == "cron.scratch.set" })
        notes.content = "🏡"
        #expect(!notes.overLimit)
        client.on("cron.scratch.set") { params, _ in
            #expect(params["expectedRevision"]?.int == 1)
            return ["ok": true, "currentRevision": 2]
        }
        await notes.save()
        #expect(notes.content == "🏡")
        #expect(!notes.isDirty)
        #expect(notes.revision == 2)
        let readOnly = OpenClawCronScratchpadModel(client: client, jobId: "release", jobTitle: "Release", readOnly: true)
        await readOnly.load()
        await readOnly.save(clear: true)
        #expect(client.recordedCalls.filter { $0.method == "cron.scratch.set" }.count == 1)
    }

    @Test func configNeedsConfirmationToReplaceADraft() async {
        let client = FakeOpenClawNativeClient()
        let config = OpenClawConfigModel(client: client, account: client.account)
        config.originalText = "{}"
        config.rawText = "{ tools: {} }"
        await config.load()
        await config.requestReload()
        #expect(config.confirmReload)
        #expect(config.isDirty)
        #expect(client.recordedCalls.isEmpty)
        client.on("config.get") { _, _ in throw URLError(.notConnectedToInternet) }
        await config.requestReload(discardDraft: true)
        #expect(config.errorMessage != nil)
        #expect(config.rawText == "{ tools: {} }")
        client.on("config.get") { _, _ in ["raw": "{}", "valid": true, "hash": "updated"] }
        client.on("config.schema") { _, _ in ["schema": [:]] }
        await config.requestReload(discardDraft: true)
        #expect(!config.isDirty)
        #expect(config.hasSnapshot)
        #expect(config.baseHash == "updated")
    }

    @Test func mcpArgumentBoundariesSurviveEditingWithoutAppearingInList() async throws {
        let client = FakeOpenClawNativeClient()
        let arguments = ["--directory", "Demo folder", "", "a'b", "quoted \"hello\"", "a\\b", "a\tb"]
        client.on("config.get") { _, _ in
            let server: JSONValue = ["command": "demo-server", "args": .array(arguments.map(JSONValue.string))]
            return ["sourceConfig": ["mcp": ["servers": ["files": server]]]]
        }
        let model = OpenClawMCPModel(client: client, account: client.account)
        await model.load()
        let row = try #require(model.servers.first)
        #expect(row.displayTarget == "demo-server")
        model.beginEdit(row)
        #expect(OpenClawMCPSupport.splitShellArgs(model.draftArgs) == arguments)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func narrowPaneKeepsDetailsVisible(size: DynamicTypeSize) {
        let width: CGFloat = 272
        func measure(_ content: some View) -> CGSize {
            let host = UIHostingController(rootView: content.environment(\.dynamicTypeSize, size))
            return host.sizeThatFits(in: CGSize(width: width, height: 5000))
        }
        let short = measure(OCRow("Branch", value: "main", monoValue: true))
        let long = measure(OCRow("Branch", value: "feature/prepare-for-the-annual-workspace-migration → origin/main", monoValue: true))
        #expect(long.width <= width + 1)
        #expect(long.height > short.height)
        let track = measure(OCSeg("Access", options: [("Current instance", 0), ("All shared workspaces", 1),
                                                     ("Historical lineage", 2)], selection: .constant(1)))
        #expect(track.width <= width + 1)
        #expect(track.height >= 32)
    }
}
