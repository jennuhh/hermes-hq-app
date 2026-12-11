import UIKit
@testable import HermesHQNative

@MainActor final class QueueThreadHost: ChatThreadsHost {
    var onChange: (() -> Void)?
    var tint: ThreadTint { .label2 }
    var received: QueuedMessage?
    var anchor: ChatMessage?
    var accepted = true
    func threads() -> [ChatThread] { [] }
    func start(text: String, under anchor: ChatMessage?) -> String? { nil }
    func startQueued(_ item: QueuedMessage, under anchor: ChatMessage?) async -> Bool {
        received = item
        self.anchor = anchor
        return accepted
    }
    func open(_ key: String, from screen: ChatViewController) {}
    func markSeen(_ keys: [String]) {}
}
