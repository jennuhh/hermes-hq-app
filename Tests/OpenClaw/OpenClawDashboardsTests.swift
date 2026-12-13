import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("OpenClaw dashboard data and refresh")
struct OpenClawDashboardsTests {
    @Test func galleryUsesSessionMetadataAndTheOwningAgent() async throws {
        let client = FakeOpenClawNativeClient()
        let model = OpenClawDashboardsModel(client: client, account: client.account)
        client.on("sessions.list") { params, _ in
            #expect(params["hasBoard"] == true)
            #expect(params["includeDerivedTitles"] == true)
            if params["offset"] == 3 {
                return ["sessions": [
                    ["key": "agent:wren:weekly", "label": "Duplicate"],
                    ["key": "agent:otto:release", "owner": ["actor": ["label": "Otto"]], "archived": true],
                ], "hasMore": false]
            }
            return ["sessions": [
                ["key": "agent:wren:weekly", "displayName": "Weekly report",
                 "createdActor": ["id": "author", "label": "Wren"], "hasActiveRun": true,
                 "lastMessagePreview": "Garden supplies"],
                ["key": "agent:wren:weekly", "label": "Duplicate"],
                ["key": "agent:wren:empty", "hasBoard": false],
            ], "hasMore": true]
        }
        await model.load()
        let session = try #require(model.sessions.first)
        #expect(model.sessions.count == 1)
        #expect(session.title == "Weekly report")
        #expect(session.agentId == "wren")
        #expect(session.status == "running")
        #expect(session.author == "Wren")
        #expect(model.nextOffset == 3)
        await model.load(appendSessions: true)
        #expect(model.sessions.count == 2)
        #expect(model.sessions.last?.archived == true)
        #expect(model.availableAuthors == ["Otto", "Wren"])
        model.gallerySearch = "garden"
        #expect(model.filteredSessions == [session])
        client.on("board.get") { params, _ in
            #expect(params["agentId"] == "wren")
            #expect(params["sessionKey"] == "agent:wren:weekly")
            return ["tabs": [], "widgets": []]
        }
        await model.loadPreview(for: session)
        #expect(model.selectedSessionKey.isEmpty)
        #expect(model.previews[session.id]?.widgetCount == 0)
    }
    @Test func dataOnlyReportsKeepActualBlocksInGalleryAndBoard() async throws {
        let client = FakeOpenClawNativeClient()
        let model = OpenClawDashboardsModel(client: client, account: client.account)
        let session = try #require(OpenClawDashboardsModel.DashboardSession.parse(
            ["key": "agent:wren:weekly", "label": "Weekly report"], defaultAgentId: "otto"))
        let blocks: JSONValue = [
            ["type": "text", "text": "Review ready"],
            ["type": "metrics", "items": [
                ["label": "Planned", "value": "6 / 9", "detail": "This week"],
                ["label": "Pending", "value": "0"],
            ]],
            ["type": "chart", "style": "line", "points": [["label": "Mon", "value": -4], ["label": "Tue", "value": 0]]],
        ]
        client.on("board.get") { _, _ in
            ["sessionKey": "agent:wren:weekly", "revision": 2,
             "tabs": [["tabId": "details", "position": 2], ["tabId": "empty", "position": 0], ["tabId": "home", "position": 1]],
             "widgets": [
                ["name": "later", "tabId": "details", "props": ["blocks": [["type": "text", "text": "Details"]]]],
                ["name": "preview", "tabId": "home", "title": "Summary", "contentKind": "plugin", "pluginKind": "session:report",
                 "grantState": "none", "presentation": "card", "heightMode": "auto", "props": ["blocks": blocks]],
             ]]
        }
        model.sessions = [session]
        await model.loadPreview(for: session)
        let preview = try #require(model.previews[session.id])
        #expect(preview.title == "Summary")
        #expect(preview.text == "Review ready")
        #expect(preview.stats.map(\.value) == ["6 / 9", "0"])
        #expect(preview.bars == [-4, 0])
        #expect(model.widgets.isEmpty)
        model.selectedSessionKey = session.id
        await model.loadBoard(sessionKey: session.id)
        #expect(model.selectedTabId == "home")
        let widget = try #require(model.activeTabWidgets.first)
        #expect(widget.blocks == blocks.array)
        #expect(widget.heightMode == "auto")
        #expect(widget.presentation == "card")
        #expect(model.widgetDescriptor(for: widget) == nil)
        model.selectedTabId = "details"
        #expect(model.activeTabWidgets.map(\.name) == ["later"])
    }

    @Test func permissionGatedAndForeignDataCannotAppearOnCards() throws {
        let response: JSONValue = [
            "sessionKey": "agent:wren:weekly", "tabs": [], "widgets": [
                ["name": "first", "grantState": "pending", "viewTicket": "demo", "frameUrl": "/example",
                 "props": ["blocks": [["type": "text", "text": "Not granted"]]]],
                ["name": "second", "grantState": "rejected", "props": ["blocks": [["type": "text", "text": "Rejected"]]]],
                ["name": "table", "grantState": "granted", "props": ["blocks": [
                    ["type": "table", "columns": ["Bot", "Tasks"], "rows": [["Wren", "12"]]],
                ]]],
            ],
        ]
        let snapshot = try OpenClawDashboardsModel.BoardSnapshot(response, sessionKey: "weekly", agentId: "wren")
        #expect(snapshot.widgets.first?.props == nil)
        #expect(snapshot.widgets.first?.viewTicket == nil)
        #expect(snapshot.widgets[1].blocks.isEmpty)
        #expect(snapshot.preview.title == "table")
        #expect(snapshot.preview.text == "Wren · 12")
        #expect(throws: MenusError.self) {
            try OpenClawDashboardsModel.BoardSnapshot(response, sessionKey: "weekly", agentId: "otto")
        }
    }

    @Test func previewErrorsCanRetryAndRefreshAndBoardEventsInvalidateCachedData() async throws {
        let client = FakeOpenClawNativeClient()
        let model = OpenClawDashboardsModel(client: client, account: client.account)
        client.on("sessions.list") { _, _ in ["sessions": [["key": "agent:wren:weekly"]]] }
        await model.load()
        let session = try #require(model.sessions.first)
        let original = model.previewGeneration
        client.on("board.get") { _, _ in throw MenusError("Retry") }
        await model.loadPreview(for: session)
        #expect(model.previewFailures.contains(session.id))
        client.on("board.get") { _, _ in ["widgets": [["name": "first"]]] }
        await model.loadPreview(for: session)
        #expect(model.previews[session.id]?.title == "first")
        #expect(model.previewFailures.isEmpty)
        await model.load()
        #expect(model.previewGeneration != original)
        #expect(model.previews.isEmpty)
        await model.loadPreview(for: session)
        client.on("board.get") { _, _ in
            ["widgets": [["name": "updated", "props": ["blocks": [
                ["type": "list", "items": [["label": "Review", "detail": "Tomorrow"]]],
            ]]]]]
        }
        await model.handleGalleryEvent(.init(name: "board.changed", payload: ["sessionKey": "agent:wren:weekly"],
                                             seq: nil, receivedAt: Date()))
        #expect(model.previews[session.id]?.text == "Review · Tomorrow")
        #expect(model.selectedSessionKey.isEmpty)
    }

    @Test func mutationFetchesMissingTicketAndOldBoardCannotOverwriteIt() async throws {
        let client = FakeOpenClawNativeClient()
        let model = OpenClawDashboardsModel(client: client, account: client.account)
        model.selectedSessionKey = "agent:wren:weekly"
        client.on("board.update") { _, _ in
            ["revision": 9, "tabs": [], "widgets": [["name": "daily", "contentKind": "html"]]]
        }
        client.on("board.get") { _, _ in
            ["revision": 9, "tabs": [], "widgets": [
                ["name": "daily", "contentKind": "html", "viewTicket": "demo", "frameUrl": "/example"],
            ]]
        }
        await model.applyBoardOps([["kind": "widget_resize", "name": "daily", "sizeW": 6, "sizeH": 4]], successMessage: "Updated")
        let widget = try #require(model.widgets.first)
        #expect(model.widgetDescriptor(for: widget)?.viewTicket == "demo")
        client.on("board.get") { _, _ in ["revision": 8, "tabs": [], "widgets": []] }
        await model.loadBoard(sessionKey: model.selectedSessionKey)
        #expect(model.widgets == [widget])
        #expect(model.boardRevision == 9)
    }

    @Test func linkedWidgetsKeepOtherTasksProgressSeparateAndNotesKeepSteps() async throws {
        let client = FakeOpenClawNativeClient()
        let model = OpenClawDashboardsModel(client: client, account: client.account)
        model.selectedSessionKey = "agent:otto:weekly"
        client.on("board.get") { _, _ in
            ["revision": 1, "tabs": [], "widgets": [
                ["name": "tasks", "pluginKind": "session:progress", "props": ["sessionKey": "agent:wren:release"]],
                ["name": "copy", "pluginKind": "session:progress", "props": ["sessionKey": "agent:wren:release"]],
                ["name": "hidden", "pluginKind": "session:progress", "grantState": "pending", "props": ["sessionKey": "agent:ivy:main"]],
            ]]
        }
        let steps: JSONValue = [["step": "Review", "status": "in_progress"]]
        client.on("progressCard.get") { params, _ in
            if params["sessionKey"] == "agent:wren:release" {
                #expect(params["agentId"] == "wren")
                return ["card": ["sessionKey": "agent:wren:release", "revision": 1, "markdown": "Draft"]]
            }
            #expect(params["sessionKey"] == "agent:otto:weekly")
            return ["card": ["sessionKey": "agent:otto:weekly", "revision": 4, "markdown": "Ready", "steps": steps]]
        }
        await model.reloadBoard()
        let linked = try #require(model.widgets.first)
        #expect(model.linksOtherProgress(linked))
        #expect(model.linkedProgress(for: linked)?.markdown == "Draft")
        #expect(model.progressCard?.markdown == "Ready")
        #expect(client.recordedCalls.filter { $0.method == "progressCard.get" }.count == 2)
        client.on("progressCard.get") { _, _ in ["card": ["revision": 2, "markdown": "Done"]] }
        await model.handleLiveEvent(.init(name: "progressCard.changed", payload: ["sessionKey": "agent:wren:release"],
                                          seq: nil, receivedAt: Date()))
        #expect(model.linkedProgress(for: linked)?.markdown == "Done")
        #expect(model.progressCard?.markdown == "Ready")
        client.on("progressCard.put") { params, _ in
            #expect(params["sessionKey"] == "agent:otto:weekly")
            #expect(params["expectedRevision"] == 4)
            #expect(params["plan"] == steps)
            return ["card": ["revision": 5, "markdown": "Edited", "steps": steps]]
        }
        model.draftProgressMarkdown = "Edited"
        await model.saveProgressCardMarkdown()
        #expect(model.progressCard?.steps.first?.step == "Review")
        #expect(model.progressCard?.markdown == "Edited")
    }
}
