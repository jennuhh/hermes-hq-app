import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct FailedThreadRemovalTests {
    @Test func removingLocalFailureReturnsTextAndNotifiesItsParent() async throws {
        let model = AppModel()
        let store = ThreadStore(model: model)
        let h = try ChatHarness(stored: "demo-parent")
        let parent = h.make()
        let other = try ChatHarness(stored: "demo-other").make()
        let bot = Bot(id: "default", name: "Otto", role: nil, preview: nil, lastActive: nil,
                      isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil,
                      hidden: false, canonicalSessionId: "demo-parent", head: nil)
        let key = try #require(store.start(text: "Keep the blue kite", in: parent, bot: bot, anchor: nil))
        // No connected client: a local failed line, not a stored session to delete.
        let failed = try #require(store.threads(profile: "default", parentIds: ["demo-parent"], isBotChat: false).first)
        #expect(failed.storedId == nil && failed.problem != nil)
        #expect(store.removeFailed(key, in: other) == nil)
        // Let the start notification drain before watching removal.
        try await Task.sleep(for: .milliseconds(50))
        let owner = NSObject()
        var changes = 0
        store.observe(profile: "default", owner: owner) { changes += 1 }
        #expect(store.removeFailed(key, in: parent) == "Keep the blue kite")
        #expect(store.threads(profile: "default", parentIds: ["demo-parent"], isBotChat: false).isEmpty)
        #expect(await waitUntil { changes == 1 })
        #expect(store.removeFailed(key, in: parent) == nil)
    }
}
