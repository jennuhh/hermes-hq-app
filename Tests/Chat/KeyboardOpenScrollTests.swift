import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
private final class KeyboardScrollTestSession: ChatSessionModel, ChatActivityProviding {
    let title = "Otto"
    let profile = "otto"
    let head: JSONValue? = nil
    var messages: [ChatMessage]
    var isRunning = false
    var hasOlder = false
    var isLoadingOlder = false
    var connection: ConnectionState = .ready
    var statusText: String? = nil
    var onChange: ((ChatChange) -> Void)?
    var activity = ChatActivity()
    var onActivityChange: (() -> Void)?
    var liveStep: ToolLine? { nil }
    var statusIsWorking: Bool { false }
    var providerWait: String? { nil }
    var displayFlags: DisplayFlags { DisplayFlags() }
    var activityStore: ActivityStore? = nil
    var activityRuntimeId: String? { nil }
    var hiddenTurnAnchor: String? { nil }
    var revealedSteps: Set<String> = []

    init(messages: [ChatMessage]) {
        self.messages = messages
    }

    func start() {}
    func stopObserving() {}
    func loadOlder() {}
    func stop() { isRunning = false; onChange?(.state) }
    func sendHidden(_ text: String, display: String?) {}
    func reasoningSeconds(messageId: String) -> [Int: Double] { [:] }
    func setActivityVisible(_ visible: Bool, openSubagent: String?) {}

    func send(_ text: String) {
        let id = "user-\(messages.count)"
        messages.append(ChatMessage(id: id, role: .user, parts: [.text(text)], timestamp: Date(), rowId: messages.count + 1))
        isRunning = true
        onChange?(.appended(ids: [id]))
        onChange?(.state)
    }

    func deliverReply(_ text: String, finish: Bool = true) {
        let id = "assistant-\(messages.count)"
        messages.append(ChatMessage(id: id, role: .assistant, parts: [.text(text)], timestamp: Date(), rowId: messages.count + 1))
        if finish { isRunning = false }
        onChange?(.appended(ids: [id]))
        onChange?(.state)
    }
}

@MainActor @Suite(.serialized) struct KeyboardOpenScrollTests {
    private func settle(_ chat: ChatViewController, seconds: TimeInterval = 0.25, until done: (() -> Bool)? = nil) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            chat.view.layoutIfNeeded()
            if let done, done() { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        chat.view.layoutIfNeeded()
    }

    private func makeHistory(count: Int) -> [ChatMessage] {
        (0..<count).map { i in
            ChatMessage(id: "hist-\(i)", role: i % 2 == 0 ? .user : .assistant,
                        parts: [.text(String(repeating: "Sample conversation line \(i). ", count: 6))],
                        timestamp: Date(timeIntervalSince1970: 1_790_000_000 + Double(i) * 60), rowId: i + 1)
        }
    }

    private func open(_ session: KeyboardScrollTestSession) async throws -> (ChatViewController, UIWindow, NSLayoutConstraint) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let chat = ChatViewController(session: session)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.makeKeyAndVisible()
        chat.view.layoutIfNeeded()
        await settle(chat, seconds: 1.5) { chat.isAtBottomForTests }
        // Drives the composer's real Auto Layout constraints up as an iPhone software keyboard does (336 pt tall).
        let keyboardLift = chat.composer.bottomAnchor.constraint(lessThanOrEqualTo: chat.view.bottomAnchor,
                                                                 constant: -(336 + ChatMetrics.composerBottomUp))
        return (chat, window, keyboardLift)
    }

    private func raiseKeyboard(_ chat: ChatViewController, lift: NSLayoutConstraint, focusComposer: Bool = true) async {
        if focusComposer { chat.focusComposer() }
        lift.isActive = true
        chat.view.setNeedsLayout()
        chat.view.layoutIfNeeded()
        await settle(chat, seconds: 0.15)
    }

    private func lowerKeyboard(_ chat: ChatViewController, lift: NSLayoutConstraint) async {
        chat.view.endEditing(true)
        lift.isActive = false
        chat.view.setNeedsLayout()
        chat.view.layoutIfNeeded()
        await settle(chat, seconds: 0.15)
    }

    /// Reproduces the everyday iPhone case: sending with the keyboard up leaves ~284 pt of room above the composer,
    /// so a medium reply (~380 pt) engages the top hold (`following = false`). Closing the keyboard lets the whole
    /// reply fit on screen at the bottom; reopening the keyboard must then move the chat to the bottom rather than
    /// staying frozen behind the keys.
    @Test func reopeningKeyboardAfterMediumReplySentWithKeyboardUpMovesToBottom() async throws {
        let session = KeyboardScrollTestSession(messages: makeHistory(count: 24))
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        await raiseKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests && chat.followingForTests)

        chat.composer.text = "Summarize the status."
        chat.debugSendComposer()
        await settle(chat, seconds: 0.5)

        // ~380 pt reply: overflows the ~284 pt keyboard-up viewport, fits comfortably in the ~600 pt keyboard-down room.
        let mediumReply = (1...11).map { "Line \($0): concise status update." }.joined(separator: "\n")
        session.deliverReply(mediumReply)
        await settle(chat, seconds: 1.0) { chat.holdingAnchorForTests }
        #expect(chat.holdingAnchorForTests, "the medium reply engages the top hold while the keyboard is up")
        #expect(!chat.followingForTests)
        #expect(!chat.isAtBottomForTests)

        // Dismiss the keyboard to read: the reply now fits and the chat clamps back to the newest end.
        await lowerKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests, "closing the keyboard reveals the full reply at the bottom")
        #expect(chat.followingForTests, "returning to the bottom resumes following")
        #expect(!chat.holdingAnchorForTests, "the top hold clears once the reply fits at the bottom")

        // Tap the composer to open the keyboard again: the chat must rise to stay at the bottom.
        await raiseKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests, "reopening the keyboard keeps the newest message above the composer")
        #expect(chat.followingForTests)
    }

    /// After a short reply (`anchorMessageId` set, hold never engaged), drifting slightly off bottom (for example
    /// stopping with only the 44 pt actions row below the fold) must not freeze the chat behind a rising keyboard.
    @Test func openingKeyboardAfterShortReplyAndNearBottomDriftMovesToBottom() async throws {
        let session = KeyboardScrollTestSession(messages: makeHistory(count: 24))
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        chat.composer.text = "Quick check"
        chat.debugSendComposer()
        await settle(chat, seconds: 0.4)
        session.deliverReply("All good on this end.")
        await settle(chat, seconds: 0.5) { chat.debugVisibleRowIds.contains { $0.hasPrefix("assistant-25") } }
        #expect(chat.debugVisibleRowIds.contains { $0.hasPrefix("assistant-25") })
        #expect(!chat.holdingAnchorForTests)

        // Stop 44 pt short of the bottom (the actions row's height).
        chat.debugScroll(by: 44)
        #expect(!chat.followingForTests && !chat.isAtBottomForTests)

        await raiseKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests, "opening the keyboard near the bottom snaps cleanly to the newest end")
        #expect(chat.followingForTests)
    }

    /// Manually scrolling away from a held long reply clears the hold: stopping near the bottom lets the rising
    /// keyboard snap to the end, and scrolling further up still shifts the visible messages up with the keyboard.
    @Test func manualScrollAwayFromHeldLongReplyUnblocksKeyboardMovement() async throws {
        let session = KeyboardScrollTestSession(messages: makeHistory(count: 24))
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        chat.composer.text = "Give me the full breakdown."
        chat.debugSendComposer()
        await settle(chat, seconds: 0.4)
        let longReply = (1...45).map { "Section \($0): detailed notes covering item \($0) in full." }.joined(separator: "\n")
        session.deliverReply(longReply)
        await settle(chat, seconds: 1.0) { chat.holdingAnchorForTests }
        #expect(chat.holdingAnchorForTests && !chat.followingForTests)

        // Simulate the reader manually dragging to read earlier history (400 pt above bottom).
        let table = chat.tableViewForTests
        chat.scrollViewWillBeginDragging(table)
        #expect(!chat.holdingAnchorForTests, "dragging away from a held reply releases the hold")
        chat.debugScroll(by: 400 - chat.distanceFromBottomForTests)
        chat.scrollViewDidEndDragging(table, willDecelerate: false)

        await raiseKeyboard(chat, lift: lift)
        #expect(abs(chat.distanceFromBottomForTests - 400) < 4,
                "messages above the composer lift with the keyboard instead of getting covered behind it (\(chat.distanceFromBottomForTests))")

        // Now lower, scroll down to 40 pt from bottom (last text visible, actions row below fold), and reopen keyboard.
        await lowerKeyboard(chat, lift: lift)
        chat.scrollViewWillBeginDragging(table)
        chat.debugScroll(by: 40 - chat.distanceFromBottomForTests)
        chat.scrollViewDidEndDragging(table, willDecelerate: false)

        await raiseKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests && chat.followingForTests,
                "opening the keyboard after reading down to the end of a long reply moves cleanly to the bottom")
    }

    /// Opening a chat from a notification sets a 12-second reply-landing window. Tapping the composer within that
    /// window must end the landing hold instead of letting `landOnReplyIfAsked` yank the chat upward when the keyboard
    /// reduces the viewport height.
    @Test func openingKeyboardDuringNotificationLandingWindowStaysAtBottom() async throws {
        var history = makeHistory(count: 16)
        let mediumReply = (1...11).map { "Reply line \($0): short line." }.joined(separator: "\n")
        history.append(ChatMessage(id: "latest-reply", role: .assistant, parts: [.text(mediumReply)], timestamp: Date(), rowId: 99))
        let session = KeyboardScrollTestSession(messages: history)
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        chat.landOnNewestReply()
        await settle(chat, seconds: 0.2)
        #expect(chat.isAtBottomForTests && chat.followingForTests, "reply fits on screen before keyboard opens")

        await raiseKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests, "opening the keyboard within the landing window stays at the bottom")
        #expect(chat.followingForTests)
        #expect(!chat.holdingAnchorForTests)
    }

    /// On a short-to-medium chat that fits with the keyboard down but scrolls with the keyboard up, scrolling up while
    /// the keyboard is up and then dismissing the keyboard must clamp cleanly to the bottom and resume following.
    @Test func closingKeyboardOnShortChatClampsAndResumesFollowing() async throws {
        let shortMessages = (0..<6).map { i in
            ChatMessage(id: "short-\(i)", role: i % 2 == 0 ? .user : .assistant,
                        parts: [.text("Short exchange message \(i) with a couple of words.")],
                        timestamp: Date(timeIntervalSince1970: 1_790_000_000 + Double(i) * 60), rowId: i + 1)
        }
        let session = KeyboardScrollTestSession(messages: shortMessages)
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        await raiseKeyboard(chat, lift: lift)
        chat.debugScroll(by: 120)
        #expect(!chat.followingForTests)

        await lowerKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests, "closing the keyboard on a short chat clamps cleanly to the bottom")
        #expect(chat.followingForTests, "following resumes once the entire chat is back at the bottom")

        await raiseKeyboard(chat, lift: lift)
        #expect(chat.isAtBottomForTests && chat.followingForTests)
    }

    /// Spec 06 §4.3 / §5.3: while a genuinely tall reply is actively held at the top bar and the reader has not
    /// scrolled, opening the keyboard keeps the held reply's top in place under the bar.
    @Test func openingKeyboardKeepsActivelyHeldTallReplyPinnedAtBar() async throws {
        let session = KeyboardScrollTestSession(messages: makeHistory(count: 20))
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        chat.composer.text = "Write a long report."
        chat.debugSendComposer()
        await settle(chat, seconds: 0.4)
        let tallReply = (1...45).map { "Paragraph \($0): keeping this reply taller than the full screen." }.joined(separator: "\n")
        session.deliverReply(tallReply)
        await settle(chat, seconds: 1.0) { chat.holdingAnchorForTests }
        #expect(chat.holdingAnchorForTests && !chat.followingForTests)

        let topBefore = try #require(chat.debugAnchorRowTop)
        await raiseKeyboard(chat, lift: lift)
        let topAfter = try #require(chat.debugAnchorRowTop)
        #expect(abs(topAfter - topBefore) < 2, "an actively held tall reply stays pinned at the bar (\(topBefore) -> \(topAfter))")
        #expect(chat.holdingAnchorForTests)
    }

    /// Even when a newly arrived reply overflows the viewport by less than the 80 pt near-bottom snap distance, an
    /// active top hold (`holdingAnchor == true`) keeps the reply's top pinned under the bar when opening the keyboard.
    @Test func openingKeyboardKeepsBarelyOverflowingHeldReplyPinnedAtBar() async throws {
        let session = KeyboardScrollTestSession(messages: makeHistory(count: 20))
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        chat.composer.text = "Give me a medium-long list."
        chat.debugSendComposer()
        await settle(chat, seconds: 0.4)
        // ~640 pt reply: overflows the ~590 pt keyboard-down viewport by ~40 pt (< 80 pt).
        let barelyTallReply = (1...25).map { "Item \($0): short status line." }.joined(separator: "\n")
        session.deliverReply(barelyTallReply)
        await settle(chat, seconds: 1.0) { chat.holdingAnchorForTests }
        #expect(chat.holdingAnchorForTests && !chat.followingForTests)
        #expect(chat.distanceFromBottomForTests < 80, "verify this exercises the <80 pt overflow edge case (\(chat.distanceFromBottomForTests))")

        let topBefore = try #require(chat.debugAnchorRowTop)
        await raiseKeyboard(chat, lift: lift)
        let topAfter = try #require(chat.debugAnchorRowTop)
        #expect(abs(topAfter - topBefore) < 2, "a barely-overflowing held reply stays pinned at the bar (\(topBefore) -> \(topAfter))")
        #expect(chat.holdingAnchorForTests)
    }

    /// When an expanded activity shelf card shrinks its max height as the keyboard rises, `activity.layoutChanged()`
    /// must not swallow the keyboard's inset increase via `shelfChanging`.
    @Test func openingKeyboardWithExpandedActivityShelfMovesToBottom() async throws {
        let session = KeyboardScrollTestSession(messages: makeHistory(count: 24))
        let now = Date().timeIntervalSince1970
        session.activity.subagents = (1...6).map { i in
            SubagentProgress(id: "helper-\(i)", goal: "Run sample check \(i)", status: .running,
                             taskCount: 6, taskIndex: i - 1, startedAt: now - 10, updatedAt: now)
        }
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        chat.activity.shelf.onToggle?()
        chat.activity.shelf.pieces[.subagents]?.onToggle?()
        await settle(chat, seconds: 0.25)
        let shelfBefore = chat.activity.shelf.bounds.height
        #expect(shelfBefore > 100, "expanded activity card is tall enough to shrink when the keyboard opens")

        // Slightly off bottom (40 pt) with an expanded shelf card that will shrink on keyboard rise.
        chat.debugScroll(by: 40)
        #expect(!chat.followingForTests && !chat.isAtBottomForTests)

        await raiseKeyboard(chat, lift: lift)
        #expect(chat.activity.shelf.bounds.height < shelfBefore, "shelf card shrinks to fit above the keyboard")
        #expect(chat.isAtBottomForTests && chat.followingForTests,
                "keyboard rise still moves the chat to the bottom instead of being swallowed by shelfChanging")
    }

    /// Opening Find raises the keyboard for searching, not for replying at the bottom, so it must not snap a scrolled
    /// reader to the bottom.
    @Test func openingFindBarDoesNotSnapNearBottomReaderToBottom() async throws {
        let session = KeyboardScrollTestSession(messages: makeHistory(count: 24))
        let (chat, window, lift) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }

        chat.debugScroll(by: 44)
        #expect(!chat.followingForTests && !chat.isAtBottomForTests)

        chat.showFind()
        await settle(chat, seconds: 0.2)
        await raiseKeyboard(chat, lift: lift, focusComposer: false)
        #expect(!chat.followingForTests, "Find taking the keyboard does not force following")
        #expect(chat.distanceFromBottomForTests > 30, "Find keeps the reader's position instead of snapping to bottom")
    }
}
