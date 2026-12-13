import Testing
import UIKit
@testable import HermesHQNative

struct RouteAndDrawerResponsivenessTests {
    @Test func tasksDoubleClickNeverRoutesTheMainWindow() {
        #expect(TasksClick.action(count: 1, changesPlace: true) == .waitForSecondClick)
        #expect(TasksClick.action(count: 2, changesPlace: true) == .handledByDoubleClick)
        #expect(TasksClick.action(count: 0, changesPlace: true) == .activate)
        #expect(TasksClick.action(count: 1, changesPlace: false) == .activate)
    }

    @Test func newestTapOnlyAndOnlyOnTheOriginalGateway() {
        let first = AlertRouteTicket(account: "A")
        let second = AlertRouteTicket(account: "A")
        #expect(!first.accepts(current: second, account: "A"))
        #expect(!second.accepts(current: second, account: "B"))
        #expect(!second.accepts(current: second, account: nil))
        #expect(second.accepts(current: second, account: "A"))
    }

    @Test func safeDisplayDoesNotWaitForHistory() {
        #expect(IntentDisplay.result(visible: true, gone: false) == .opened)
        #expect(IntentDisplay.result(visible: false, gone: false) == nil)
        #expect(IntentDisplay.result(visible: true, gone: true) == .gone)
    }

    @Test func scrollDefersAllRevisionsAndConsumesLatestOnce() {
        var refresh = DrawerRefresh()
        let invalidations = [refresh.invalidate(), refresh.invalidate()]
        let consumed = [refresh.consume(busy: true), refresh.consume(busy: false), refresh.consume(busy: false)]
        #expect(invalidations == [true, false])
        #expect(consumed == [false, true, false])
    }

    @Test func threadReorderKeepsAnchorAndDoesNotReplaceUnchangedRows() {
        let diff = DrawerListDiff(old: ["threads"], new: ["threads"], before: [["a", "b", "c"]], after: [["c", "a", "b"]])
        #expect(diff.removals.count == 1 && diff.insertions.count == 1)
        #expect(diff.destination(section: 0, row: 1)?.row == 2)
    }

    @Test func movedChatUsesNewGroupAndNoRowEditsWithinInsertedSections() {
        let diff = DrawerListDiff(old: ["bot", "today"], new: ["bot", "pinned", "today"],
                                  before: [[""], ["a", "b"]], after: [[""], ["a"], ["b"]])
        #expect(diff.removals.count == 1 && diff.insertions.isEmpty)
        #expect(diff.added.contains(1))
        #expect(diff.destination(section: 1, row: 0)?.section == 1)
        #expect(diff.destination(section: 1, row: 1)?.section == 2)
    }

    @MainActor @Test func droppingProjectsKeepsTheRightSharedChatAnchored() {
        func key(_ profile: String) -> String {
            let chat = SessionSummary(id: "shared", profile: profile, title: "Chat", preview: nil, lastActive: nil,
                                      source: "desktop", unread: false, isRunning: false, archived: false, cwd: "/w/site")
            return SessionListPipeline.key(chat)
        }
        let mine = key("otto"), shared = key("ivy")
        let diff = DrawerListDiff(old: ["", "Projects", "Pinned", "Today"], new: ["", "Pinned", "Today"],
                                  before: [["bot"], ["project:site"], [mine], [shared]],
                                  after: [["bot"], [mine, shared], []])
        #expect(diff.removed == IndexSet(integer: 1))
        #expect(diff.removals == [IndexPath(row: 0, section: 3)])
        #expect(diff.insertions == [IndexPath(row: 1, section: 1)])
        #expect(diff.destination(section: 3, row: 0) == IndexPath(row: 1, section: 1))
        #expect(diff.destination(section: 1, row: 0) == nil)
    }
}

@MainActor struct ColdTapAndDrawerFocusTests {
    #if DEBUG
    @Test func handlerInstallationOrderDoesNotReplayAnOlderTask() {
        let hub = NotificationHub()
        var opened: [String] = []
        hub.queueTask("task", profile: nil)
        hub.queueOpen("chat", profile: nil)
        hub.openChat = { id, _ in opened.append(id) }
        hub.openTask = { id, _ in opened.append(id) }
        #expect(opened == ["chat"])
    }

    @Test func newestTaskSupersedesColdChat() {
        let hub = NotificationHub()
        var opened: [String] = []
        hub.queueOpen("chat", profile: nil)
        hub.queueTask("task", profile: nil)
        hub.openChat = { id, _ in opened.append(id) }
        hub.openTask = { id, _ in opened.append(id) }
        #expect(opened == ["task"])
    }
    #endif

    @Test func newChatFocusIsNotTransferredOnRapidBack() {
        let original = ChatViewController(session: UnavailableChat(title: "Bot", profile: "bot", head: nil))
        let next = ChatViewController(session: UnavailableChat(title: "New", profile: "bot", head: nil))
        let stack = UINavigationController(rootViewController: original)
        // Off-window: appearance has not consumed the request yet.
        AppModel.placeNewChat(next, on: stack, stack: [original, next], draft: "")
        #expect(next.focusesOnAppear)
        stack.popViewController(animated: false)
        #expect(stack.topViewController === original)
        #expect(!original.focusesOnAppear)
    }
}
