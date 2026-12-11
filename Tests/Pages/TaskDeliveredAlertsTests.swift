import Testing
@testable import HermesHQNative

struct TaskDeliveredAlertsTests {
    private typealias Alert = (identifier: String, userInfo: [AnyHashable: Any])

    @Test func scopedAndLegacyReminders() {
        let alerts: [Alert] = [
            ("hq.task.demo.t_done", ["kind": "task", "task_id": "t_done"]),
            ("hq.task.t_done", [:]),
            ("hq.task.other.t_done", ["kind": "task", "task_id": "t_done"])
        ]
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: ["t_done"], account: "demo") ==
                ["hq.task.demo.t_done", "hq.task.t_done"])
    }

    @Test func pushedTaskAlertsUseRequestNotIdentifier() {
        let alerts: [Alert] = [
            ("push-one", ["dispatch": ["kind": "task", "request": "t_done"]]),
            ("push-two", ["dispatch": ["kind": "task", "request": "t_done"]]),
            ("push-open", ["dispatch": ["kind": "task", "request": "t_open"]])
        ]
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: ["t_done"], account: "demo") ==
                ["push-one", "push-two"])
    }

    @Test func otherKindsAndMalformedPushesStay() {
        let alerts: [Alert] = [
            ("reply", ["dispatch": ["kind": "turnDone", "request": "t_done"]]),
            ("approval", ["dispatch": ["kind": "approval", "request": "t_done"]]),
            ("missing-kind", ["dispatch": ["request": "t_done"]]),
            ("missing-request", ["dispatch": ["kind": "task"]]),
            ("wrong-request-type", ["dispatch": ["kind": "task", "request": 12]]),
            ("hq.task.demo.t_done", ["kind": "reminder"])
        ]
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: ["t_done"], account: "demo").isEmpty)
    }

    @Test func openTasksAndUnrelatedLocalAlertsStay() {
        let alerts: [Alert] = [
            ("hq.task.demo.t_open", ["kind": "task", "task_id": "t_open"]),
            ("hq.task.t_open", [:]),
            ("calendar", ["task_id": "t_done"]),
            ("unrelated", ["kind": "task", "task_id": "t_done"])
        ]
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: ["t_done"], account: "demo").isEmpty)
    }

    @Test func emptyDoneSetAfterUndoKeepsEverything() {
        let alerts: [Alert] = [
            ("hq.task.demo.t_done", ["kind": "task", "task_id": "t_done"]),
            ("push", ["dispatch": ["kind": "task", "request": "t_done"]])
        ]
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: [], account: "demo").isEmpty)
    }

    @Test func unscopedAccountUsesLegacyIdentifiers() {
        let alerts: [Alert] = [("hq.task.t_done", [:]), ("hq.task.demo.t_done", [:])]
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: ["t_done"], account: nil) == ["hq.task.t_done"])
    }
}
