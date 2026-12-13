// [talk] A spoken request reaches the session past the composer; during a conversation its bubble brings the chat to
// the end and following again, as a typed send does (owner, build 409: "it isn't scrolling down to show all of what i
// said"). Outside a conversation a new row leaves the reader's place alone.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
private final class SpokenChat: ChatSessionModel, ChatVoiceTurns {
    let title = "Spoken"
    let profile = "ivy"
    let head: JSONValue? = nil
    var messages: [ChatMessage] = (0..<40).map { i in
        ChatMessage(id: "m\(i)", role: i % 2 == 0 ? .user : .assistant,
                    parts: [.text(String(repeating: "A long line of words for row \(i). ", count: 12))],
                    timestamp: Date(), rowId: i + 1)
    }
    var isRunning = false
    var hasOlder = false
    var isLoadingOlder = false
    var connection: ConnectionState = .ready
    var statusText: String? = nil
    var onChange: ((ChatChange) -> Void)?
    func start() {}
    func stopObserving() {}
    func loadOlder() {}
    func send(_ text: String) {}
    func stop() {}
    // ChatVoiceTurns
    var allowsTalk = true
    var memoScope = "acct|ivy|20260929_120000_aabbcc02"
    var newestReply: SpokenReply?
    var onVoiceChange: (() -> Void)?
    var voiceHold = false
    var storedSessionId: String? = "20260929_120000_aabbcc02"
    var canReopen = true
    let voiceClient: any GatewayClient = FakeGatewayClient()
    func sendSpoken(_ text: String, interrupted: Bool) {}
    func spokenText(messageId: String) -> SpokenReply? { nil }

    /// What `sendDelegated` does in the live session: an optimistic bubble of ours at the end.
    func ownBubble(_ text: String) {
        let id = "local-\(messages.count)"
        messages.append(ChatMessage(id: id, role: .user, parts: [.text(text)], timestamp: Date(), isPending: true))
        onChange?(.appended(ids: [id]))
    }
}

@MainActor @Suite(.serialized) struct SpokenSendScrollTests {
    // Layout and appearance callbacks need the main actor. A nested run loop can block both.
    private func settle(_ chat: ChatViewController, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(3)
        repeat {
            chat.view.layoutIfNeeded()
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < end
        try #require(done())
    }

    private func open(_ session: SpokenChat) async throws -> (ChatViewController, UIWindow) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let chat = ChatViewController(session: session)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.makeKeyAndVisible()
        chat.view.layoutIfNeeded()
        do {
            try await settle(chat) {
                chat.tableViewForTests.window != nil && chat.tableViewForTests.contentInset.top > 0 &&
                    chat.isAtBottomForTests && !chat.debugLayoutCorrectionPending
            }
        } catch {
            window.isHidden = true
            window.rootViewController = nil
            throw error
        }
        return (chat, window)
    }

    @Test func aSpokenRequestDuringAConversationBringsTheChatToTheEnd() async throws {
        let session = SpokenChat()
        let (chat, window) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }
        chat.debugScroll(by: 1200)
        #expect(!chat.isAtBottomForTests && !chat.followingForTests)
        session.voiceHold = true
        session.ownBubble("Sure, don't send anything to Melissa though, just do it and send it to me.")
        try await settle(chat) { chat.isAtBottomForTests && chat.followingForTests }
        #expect(chat.isAtBottomForTests, "the spoken bubble is on screen")
        #expect(chat.followingForTests, "the reply and its tool rows follow")
    }

    @Test func relayoutPreservesTheReadersLine() async throws {
        let (chat, window) = try await open(SpokenChat())
        defer { window.isHidden = true; window.rootViewController = nil }
        let table = chat.tableViewForTests
        // A placeholder's distance from the bottom is not comparable to the distance after layout.
        // Check the actual message and line as well as displacement once both viewports are measured.
        func visibleLine() throws -> (id: String, offset: CGFloat) {
            let line = table.bounds.maxY - table.contentInset.bottom
            let path = try #require(table.indexPathForRow(at: CGPoint(x: table.bounds.midX, y: line - 1)))
            let key = try #require(chat.debugLayouts[path.row].key)
            return (key.messageId, table.rectForRow(at: path).maxY - line)
        }
        chat.debugScroll(by: 800)
        let before = try visibleLine()
        let distance = chat.distanceFromBottomForTests
        #expect(distance > 100)
        chat.debugRelayout()
        try await settle(chat) { !chat.debugLayoutCorrectionPending }
        let after = try visibleLine()
        #expect(after.id == before.id)
        #expect(abs(after.offset - before.offset) <= 2)
        #expect(!chat.isAtBottomForTests && !chat.followingForTests)
        #expect(abs(chat.distanceFromBottomForTests - distance) <= 2)
    }

    @Test func outsideAConversationANewRowKeepsTheReadersPlace() async throws {
        let session = SpokenChat()
        let (chat, window) = try await open(session)
        defer { window.isHidden = true; window.rootViewController = nil }
        chat.debugScroll(by: 1200)
        session.ownBubble("typed elsewhere")
        let inserted = try #require(session.messages.last?.id)
        try await settle(chat) { chat.debugLayouts.contains { $0.key?.messageId == inserted } }
        #expect(!chat.isAtBottomForTests && !chat.followingForTests)
    }
}
