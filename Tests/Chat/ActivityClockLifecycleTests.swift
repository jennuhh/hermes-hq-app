import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("ActivityClock and ChatActivityController lifecycle", .serialized)
struct ActivityClockLifecycleTests {
    private final class Subscriber {}

    @Test func activityClockHoldsSubscribersWeaklyAndStopsTimerWhenEmpty() {
        let clock = ActivityClock()
        var ticks = 0
        weak var weakSubscriber: Subscriber?

        do {
            let subscriber = Subscriber()
            weakSubscriber = subscriber
            clock.subscribe(subscriber) { ticks += 1 }
            #expect(clock.isRunning)
            #expect(clock.subscriberCount == 1)

            clock.fireForTesting()
            #expect(ticks == 1)
        }

        #expect(weakSubscriber == nil, "ActivityClock must not strongly retain its subscriber")
        clock.fireForTesting()
        #expect(ticks == 1)
        #expect(clock.subscriberCount == 0)
        #expect(!clock.isRunning)
    }

    @Test func chatActivityControllerDeallocatesAfterClockSubscriptionAndSurvivesSettingsNotification() {
        let session = ActivityLifecycleSession()
        let now = Date().timeIntervalSince1970
        session.activity.subagents = [
            SubagentProgress(id: "fixture-helper-1", goal: "Check invented inventory", status: .running,
                             taskCount: 1, taskIndex: 0, startedAt: now - 5, updatedAt: now)
        ]

        weak var weakChat: ChatViewController?
        weak var weakActivity: ChatActivityController?

        autoreleasepool {
            let chat = ChatViewController(session: session)
            weakChat = chat
            weakActivity = chat.activity
            chat.loadViewIfNeeded()
            chat.activity.setAttached(true)
            chat.activity.shelf.onToggle?()
            chat.activity.shelf.pieces[.subagents]?.onToggle?()
            #expect(ActivityClock.shared.isRunning)
        }

        #expect(weakChat == nil, "ChatViewController should deallocate once dropped")
        #expect(weakActivity == nil, "ChatActivityController must not leak via ActivityClock")

        ActivityClock.shared.fireForTesting()
        NotificationCenter.default.post(name: ToolCallSettings.didChange, object: nil)
    }

    @Test func lingeringChatActivityControllerDoesNotTrapWhenChatDeallocatesBeforeSettingsNotification() {
        let session = ActivityLifecycleSession()
        weak var weakChat: ChatViewController?
        var lingering: ChatActivityController?

        autoreleasepool {
            let chat = ChatViewController(session: session)
            weakChat = chat
            chat.loadViewIfNeeded()
            lingering = chat.activity
        }

        #expect(weakChat == nil)
        #expect(lingering?.chat == nil)

        NotificationCenter.default.post(name: ToolCallSettings.didChange, object: nil)
        lingering?.updateShelf(animated: false)
        _ = lingering?.rowsInput()
    }

    @Test func detachingUnsubscribesFromActivityClock() {
        let session = ActivityLifecycleSession()
        let now = Date().timeIntervalSince1970
        session.activity.subagents = [
            SubagentProgress(id: "fixture-helper-2", goal: "Sort invented labels", status: .running,
                             taskCount: 1, taskIndex: 0, startedAt: now - 3, updatedAt: now)
        ]

        let baseline = ActivityClock.shared.subscriberCount
        let chat = ChatViewController(session: session)
        chat.loadViewIfNeeded()
        chat.activity.setAttached(true)
        chat.activity.shelf.onToggle?()
        chat.activity.shelf.pieces[.subagents]?.onToggle?()
        #expect(ActivityClock.shared.subscriberCount == baseline + 1)

        chat.activity.setAttached(false)
        #expect(ActivityClock.shared.subscriberCount == baseline)
    }
}

@MainActor
private final class ActivityLifecycleSession: ChatSessionModel, ChatActivityProviding {
    let title = "Invented lifecycle"
    let profile = "lifecycle-fixture"
    let head: JSONValue? = nil
    var messages: [ChatMessage] = []
    var isRunning = true
    var hasOlder = false
    var isLoadingOlder = false
    var connection: ConnectionState = .ready
    var statusText: String? = "Working"
    var onChange: ((ChatChange) -> Void)?
    var activity = ChatActivity()
    var onActivityChange: (() -> Void)?
    var liveStep: ToolLine? { nil }
    var statusIsWorking: Bool { true }
    var providerWait: String? { nil }
    var displayFlags: DisplayFlags { DisplayFlags() }
    var activityStore: ActivityStore?
    var activityRuntimeId: String? { "fixture-runtime" }
    var hiddenTurnAnchor: String? { nil }
    var revealedSteps: Set<String> = []
    func start() {}
    func stopObserving() {}
    func loadOlder() {}
    func send(_ text: String) {}
    func stop() {}
    func sendHidden(_ text: String, display: String?) {}
    func reasoningSeconds(messageId: String) -> [Int: Double] { [:] }
    func setActivityVisible(_ visible: Bool, openSubagent: String?) {}
}
