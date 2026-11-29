import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite struct KanbanCommentReturnTests {
    @Test func hardwareReturnPostsWhenDraftHasWords() {
        #expect(KanbanCommentReturn.decide(draft: "Ship it", sending: false, hardware: true, shift: false, option: false, marked: false) == .send)
        #expect(KanbanCommentReturn.decide(draft: "Line one\nLine two", sending: false, hardware: true, shift: false, option: false, marked: false) == .send)
    }

    @Test func shiftOrOptionReturnAddsNewlineWithoutSubmitting() {
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: true, shift: true, option: false, marked: false) == .newline)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: true, shift: false, option: true, marked: false) == .newline)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: true, shift: true, option: true, marked: false) == .newline)
        #expect(KanbanCommentReturn.decide(draft: "", sending: false, hardware: true, shift: true, option: false, marked: false) == .newline)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: true, hardware: true, shift: true, option: false, marked: false) == .newline)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: true, shift: true, option: false, marked: false, repeating: true) == .newline)
    }

    @Test func blankSendingOrRepeatingHardwareReturnIsSwallowed() {
        #expect(KanbanCommentReturn.decide(draft: "", sending: false, hardware: true, shift: false, option: false, marked: false) == .swallow)
        #expect(KanbanCommentReturn.decide(draft: "  \n\t\n ", sending: false, hardware: true, shift: false, option: false, marked: false) == .swallow)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: true, hardware: true, shift: false, option: false, marked: false) == .swallow)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: true, shift: false, option: false, marked: false, repeating: true) == .swallow)
    }

    @Test func imeCompositionAndOnScreenKeyboardPassThrough() {
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: true, shift: false, option: false, marked: true) == .pass)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: true, shift: true, option: false, marked: true) == .pass)
        #expect(KanbanCommentReturn.decide(draft: "Line one", sending: false, hardware: false, shift: false, option: false, marked: false) == .pass)
        #expect(KanbanCommentReturn.decide(draft: "", sending: false, hardware: false, shift: false, option: false, marked: false) == .pass)
    }

    @Test func canSendRequiresNonBlankAndNotSending() {
        #expect(KanbanCommentReturn.canSend("First\nSecond", sending: false))
        #expect(!KanbanCommentReturn.canSend("", sending: false))
        #expect(!KanbanCommentReturn.canSend(" \n \t ", sending: false))
        #expect(!KanbanCommentReturn.canSend("First\nSecond", sending: true))
    }
}

@MainActor private final class KanbanCommentFakePages: PagesServices {
    let client: PagesFakeClient
    init(_ client: PagesFakeClient) { self.client = client }
    var account: GatewayAccount? { client.account }
    var gateway: (any GatewayClient)? { client }
    var bots: [Bot] { [] }
    var readOnlyGateway: Bool { false }
    func chat(for session: SessionSummary) -> ChatSessionModel { fatalError("not opened here") }
    var onSignOutPages: (() -> Void)?
}

@MainActor
@Suite struct KanbanCommentTextViewTests {
    private func makeField(panel: Bool = true) -> KanbanCommentTextView {
        let field = KanbanCommentTextView(frame: CGRect(x: 0, y: 0, width: 260, height: 30))
        field.applyStyle(panel: panel, desktopLook: false)
        field.setPlaceholder("Add a comment")
        return field
    }

    @Test func shiftReturnInsertsNewlineAtCaretWithoutSubmitting() {
        let field = makeField()
        var submissions = 0
        field.onSubmit = { submissions += 1 }
        field.text = "First line"
        field.selectedRange = NSRange(location: (field.text as NSString).length, length: 0)

        let handled = field.handleHardwareReturn(shift: true, option: false)
        #expect(handled)
        #expect(submissions == 0)
        #expect(field.text == "First line\n")

        field.insertText("Second line")
        #expect(field.text == "First line\nSecond line")
        #expect(submissions == 0)
    }

    @Test func optionReturnInsertsNewlineMidTextWithoutSubmitting() {
        let field = makeField()
        var submissions = 0
        field.onSubmit = { submissions += 1 }
        field.text = "HelloWorld"
        field.selectedRange = NSRange(location: 5, length: 0)

        let handled = field.handleHardwareReturn(shift: false, option: true)
        #expect(handled)
        #expect(submissions == 0)
        #expect(field.text == "Hello\nWorld")
    }

    @Test func plainReturnSubmitsEvenWhenCaretIsInMiddleOfMultilineComment() {
        let field = makeField()
        var submitted: [String] = []
        field.onSubmit = { submitted.append(field.text ?? "") }
        field.text = "First line\nSecond line"
        field.selectedRange = NSRange(location: 5, length: 0)

        let handled = field.handleHardwareReturn(shift: false, option: false)
        #expect(handled)
        #expect(submitted == ["First line\nSecond line"])
        #expect(field.text == "First line\nSecond line", "plain Return must not split the line")
    }

    @Test func plainReturnDoesNothingWhenEmptyOrSendingOrRepeating() {
        let field = makeField()
        var submissions = 0
        field.onSubmit = { submissions += 1 }

        field.text = "  \n  "
        #expect(field.handleHardwareReturn(shift: false, option: false))
        #expect(submissions == 0)
        #expect(field.text == "  \n  ")

        field.text = "Ready"
        field.isSending = true
        #expect(field.handleHardwareReturn(shift: false, option: false))
        #expect(submissions == 0)

        field.isSending = false
        #expect(field.handleHardwareReturn(shift: false, option: false, repeating: true))
        #expect(submissions == 0)
    }

    @Test func heightGrowsForTrailingNewlineAndCapsAtSixLinesWithScrolling() {
        let field = makeField(panel: false)
        field.text = "Line 1"
        field.updateScrollability(width: 240)
        let oneLine = field.measuredHeight(forWidth: 240)
        #expect(!field.isScrollEnabled)

        field.text = "Line 1\n"
        field.updateScrollability(width: 240)
        let twoLines = field.measuredHeight(forWidth: 240)
        #expect(twoLines > oneLine + 4, "trailing newline must expand the box onto a second line")
        #expect(!field.isScrollEnabled)

        field.text = (1...9).map { "Line \($0)" }.joined(separator: "\n")
        field.updateScrollability(width: 240)
        let capped = field.measuredHeight(forWidth: 240)
        #expect(capped == field.maxHeight)
        #expect(field.isScrollEnabled, "past six lines the box scrolls internally")

        field.text = ""
        field.updateScrollability(width: 240)
        #expect(!field.isScrollEnabled)
        #expect(field.measuredHeight(forWidth: 240) >= field.minHeight)
    }

    @Test func multilineCommentPostsIntactThroughKanbanTaskModel() async throws {
        let client = PagesFakeClient { request in
            switch (request.method, request.path) {
            case ("GET", "/api/plugins/kanban/tasks/t_multi"):
                return [
                    "task": ["id": "t_multi", "title": "Check multi-line comments", "status": "ready"],
                    "comments": [],
                    "events": [],
                    "runs": [],
                ]
            case ("POST", "/api/plugins/kanban/tasks/t_multi/comments"):
                return ["ok": true]
            case ("GET", "/api/plugins/kanban/board"):
                return KanbanStoreTests.boardJSON([("t_multi", "Check multi-line comments", "ready")])
            default:
                return ["ok": true]
            }
        }
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil)
        let services = KanbanCommentFakePages(client)
        let model = KanbanTaskModel(taskId: "t_multi", store: store, services: services)
        await model.read()

        model.comment = "\nFirst paragraph\nSecond line\n\n- bullet one\n- bullet two\n"
        model.sendComment(requeue: false)

        for _ in 0..<40 where model.busy.contains("comment") {
            try await Task.sleep(for: .milliseconds(25))
        }
        let post = try #require(client.log.first { $0.method == "POST" && $0.path.hasSuffix("/comments") })
        #expect(post.body?["author"]?.string == "desktop")
        #expect(post.body?["body"]?.string == "First paragraph\nSecond line\n\n- bullet one\n- bullet two")
        #expect(model.comment == "")
    }

    @Test func sendCommentDoesNotDoublePostWhileRequeueIsBusy() async throws {
        let client = PagesFakeClient { request in
            switch (request.method, request.path) {
            case ("GET", "/api/plugins/kanban/tasks/t_busy"):
                return [
                    "task": ["id": "t_busy", "title": "Busy guard", "status": "running"],
                    "comments": [],
                    "events": [],
                    "runs": [],
                ]
            case ("POST", "/api/plugins/kanban/tasks/t_busy/comments"):
                return ["ok": true]
            default:
                return ["ok": true]
            }
        }
        let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil)
        let services = KanbanCommentFakePages(client)
        let model = KanbanTaskModel(taskId: "t_busy", store: store, services: services)
        await model.read()

        model.comment = "Line 1\nLine 2"
        model.busy.insert("requeue")
        model.sendComment(requeue: false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(client.log.filter { $0.method == "POST" && $0.path.hasSuffix("/comments") }.isEmpty)
        #expect(model.comment == "Line 1\nLine 2")
    }
}
