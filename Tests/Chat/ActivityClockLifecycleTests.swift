import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("ActivityClock and ChatActivityController lifecycle", .serialized)
struct ActivityClockLifecycleTests {
    private final class Subscriber {}

    @Test(arguments: [Head.defaultShapeHead(profile: "ivy"), Head.defaultMatrixHead(profile: "ivy")])
    func headerFaceFollowsLiveWorkInLowPowerMode(head: Head) async throws {
        let power = PowerState.shared
        let originalPower = power.override, originalThermal = power.thermalOverride
        defer {
            power.thermalOverride = originalThermal
            power.override = originalPower
        }
        power.thermalOverride = .nominal
        power.override = true
        let session = ActivityLifecycleSession()
        let chat = ChatViewController(session: session)
        let face = HeadView(side: 34)
        face.configure(head: head, follows: session.profile)
        chat.titleAccessoryView = face
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()

        // Both styles animate their body on the first sublayer. Keyframes are built asynchronously.
        let body = try #require(face.layer.sublayers?.first)
        BotMoods.shared.started(session.profile)
        defer { BotMoods.shared.settle(session.profile) }
        try #require(face.chatHasLiveWork)
        if HQMotion.reduced {
            #expect(body.animation(forKey: "act") == nil)
            return
        }
        try #require(await waitUntil { body.animation(forKey: "act") != nil })
        let turn = try #require(body.animation(forKey: "act"))
        #expect(turn.repeatCount == .infinity)
        #expect(turn.preferredFrameRateRange.maximum == 30)
        power.override = false
        #expect(await waitUntil { body.animation(forKey: "act")?.preferredFrameRateRange.maximum == 60 })
        power.override = true
        #expect(await waitUntil { body.animation(forKey: "act")?.preferredFrameRateRange.maximum == 30 })

        let now = Date().timeIntervalSince1970
        session.activity.subagents = [
            SubagentProgress(id: "fixture-helper", goal: "Sort labels", status: .running,
                             taskCount: 1, taskIndex: 0, startedAt: now, updatedAt: now)
        ]
        session.onActivityChange?()
        session.isRunning = false
        chat.activity.stateChanged()
        BotMoods.shared.settle(session.profile)
        #expect(body.animation(forKey: "act") != nil, "The helper outlives the reply")

        power.thermalOverride = .serious
        #expect(body.animation(forKey: "act") == nil)
        func showsBitmap(_ layer: CALayer) -> Bool {
            !layer.isHidden && (layer.contents != nil || (layer.sublayers ?? []).contains(where: showsBitmap))
        }
        #expect(showsBitmap(body), "The animated outline must give way to the still face")
        power.thermalOverride = .nominal
        try #require(await waitUntil { body.animation(forKey: "act") != nil })
        session.activity.subagents[0].status = .completed
        session.onActivityChange?()
        #expect(body.animation(forKey: "act") == nil, "A finished helper can stay in the transcript without keeping the face moving")
    }

    @Test func headerFaceTracksBackgroundCommandsAfterTheReply() async throws {
        let harness = try ChatHarness()
        harness.setPage("24", rows: [])
        let session = harness.make()
        try #require(await harness.open())
        defer { session.stopObserving() }
        harness.client.onCall { method, _ in
            guard method == "process.list" else { return [:] }
            return ["processes": [["session_id": "job", "command": "sleep 10", "status": "running"]]]
        }
        let chat = ChatViewController(session: session)
        let face = HeadView(side: 34)
        face.configure(raw: session.head, profile: session.profile, follows: true)
        chat.titleAccessoryView = face
        chat.loadViewIfNeeded()
        #expect(!face.chatHasLiveWork)
        chat.activity.setAttached(true)
        defer { chat.activity.setAttached(false) }
        try #require(await waitUntil { face.chatHasLiveWork })

        // Returning to the chat refreshes the running commands immediately.
        chat.activity.setAttached(false)
        harness.client.onCall { _, _ in [:] }
        chat.activity.setAttached(true)
        #expect(await waitUntil { !face.chatHasLiveWork })
    }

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
