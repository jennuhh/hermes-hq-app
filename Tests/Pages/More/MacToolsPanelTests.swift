#if targetEnvironment(macCatalyst)
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite struct MacToolsPanelTests {
    private func row(_ id: String, title: String) -> MoreRow {
        MoreRow(id: id, title: title, symbol: "star", image: nil, tile: HQPalette.tint) {
            Issue.record("Opening All Tools should not instantiate any pages")
            return nil
        }
    }

    @Test func followsOnlyTheActiveSidebarInItsOrder() {
        let pages = [row("files", title: "Files"), row("tasks", title: "Tasks"), row("settings", title: "Settings"),
                     row("plugin-example", title: "Reports"), row("files", title: "Duplicate")]
        let tools = MacTool.tools(ids: ["plugin-example", "files", "missing", "files"],
                                  sections: [MoreSection(id: "files", header: "Files & Terminal") { pages }],
                                  details: ["files": "Custom folder"], movable: ["files"], current: PagesTabs.placeTag("files"))
        #expect(tools.map(\.title) == ["Reports", "Files"])
        #expect(tools.map(\.movable) == [false, true])
        #expect(tools.map(\.current) == [false, true])
        #expect(tools.last?.status?.text == "Custom folder")
        #expect(MacTool.matching(tools, query: "tasks").isEmpty)
        #expect(MacTool.matching(tools, query: "  ").map(\.id) == tools.map(\.id))
    }

    @Test func directMatchPrecedesAliasesAndMissingPagesKeepTheirExplanation() {
        var changes = row("review", title: "Changes")
        changes.dimmed = true
        changes.status = { MoreRowStatus(text: "Update Hermes", isIssue: false, spoken: "Upgrade required") }
        let pages = [changes, row("plugin-git", title: "Git"), row("files", title: "Agent Files")]
        let tools = MacTool.tools(ids: pages.map(\.id), sections: [MoreSection(id: "files", header: "Files & Terminal") { pages }],
                                  details: ["review": "Custom folder"], movable: [], current: nil)
        #expect(MacTool.matching(tools, query: "GIT").map(\.id) == ["plugin-git", "review"])
        #expect(MacTool.matching(tools, query: "diff").first?.status?.spoken == "Upgrade required")
        #expect(MacTool.matching(tools, query: "folder agent").map(\.id) == ["files"])
        #expect(tools.first?.dimmed == true)
    }

    @Test func openClawTermsFollowTheGateway() {
        let files = row("files", title: "Agent Files")
        for openClaw in [false, true] {
            let tools = MacTool.tools(ids: ["files"], sections: [MoreSection(id: "files") { [files] }],
                                      details: [:], movable: [], current: nil, openClaw: openClaw)
            #expect(MacTool.matching(tools, query: "bootstrap").count == (openClaw ? 1 : 0))
        }
    }
}
#endif
