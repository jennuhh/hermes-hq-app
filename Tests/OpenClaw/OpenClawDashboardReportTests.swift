import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw dashboard report formats")
struct OpenClawDashboardReportTests {
    @Test func metricsPreserveZeroUnitsAndDetails() {
        let data: JSONValue = ["type": "metrics", "items": [
            ["label": "Passed", "value": "18 of 20", "detail": "Two reviews left"],
            ["label": "New issues", "value": "0"],
            ["label": "New issues", "value": "0.00%"]
        ]]
        #expect(OpenClawReportBlock.decode(data) == .metrics([
            .init(label: "Passed", value: "18 of 20", detail: "Two reviews left"),
            .init(label: "New issues", value: "0"),
            .init(label: "New issues", value: "0.00%")
        ]))
        #expect(OpenClawReportBlock.decode(["type": "stat", "title": "Runs", "value": 0]) ==
                .metrics([.init(label: "Runs", value: "0")]))
    }

    @Test func tablesDoNotCollapseBlankOrMissingCells() {
        let data: JSONValue = ["type": "table", "columns": ["Name", "Count", "Note"],
                               "rows": [["First", nil, "Closed"], ["Second", 0], ["Last", "012", ""]]]
        #expect(OpenClawReportBlock.decode(data) == .table(columns: ["Name", "Count", "Note"],
                                                          rows: [["First", "", "Closed"], ["Second", "0", ""], ["Last", "012", ""]]))
    }

    @Test func chartPreservesPointOrderSignsAndRepeatedLabels() {
        let data: JSONValue = ["type": "chart", "style": "line", "points": [
            ["label": "Mon", "value": -2.5], ["label": "Tue", "value": 0],
            ["label": "Mon", "value": 1.2], ["label": "Invalid", "value": "nan"]
        ]]
        #expect(OpenClawReportBlock.decode(data) == .chart([
            .init(label: "Mon", value: -2.5), .init(label: "Tue", value: 0), .init(label: "Mon", value: 1.2)
        ], line: true))
    }

    @Test func linksAreExplicitWebDestinationsOnly() throws {
        let url = try #require(URL(string: "https://example.com/report"))
        let data: JSONValue = ["type": "links", "items": [
            ["label": "Report", "url": .string(url.absoluteString), "detail": "Weekly review"],
            ["label": "Unavailable", "url": "file:///example"]
        ]]
        #expect(OpenClawReportBlock.decode(data) == .links([
            .init(label: "Report", detail: "Weekly review", url: url), .init(label: "Unavailable")
        ]))
        #expect(OpenClawReportBlock.webURL("https://user@example.com") == nil)
        #expect(OpenClawReportBlock.webURL("http://example.com", website: true) == nil)
        #expect(OpenClawReportBlock.webURL("https://example.com/report", website: true) == url)
        #expect(OpenClawReportBlock.webURL("javascript:void(0)") == nil)
        #expect(OpenClawReportBlock.decode(["type": "html", "html": "<p>demo</p>"]) == nil)
    }
}
