import Testing
import UIKit
@testable import HermesHQNative

@MainActor
private final class NewChatMenuHost: ChatMenuHosting {
    var enabled: Bool? = true
    var openedProfiles: [String] = []
    var openedDrafts: [String] = []
    var next: ChatViewController?
    func newChatEnabled(for chat: any ChatSessionModel) -> Bool? { enabled }
    func menuState(for chat: any ChatSessionModel) -> ChatMenuState { ChatMenuState() }
    func setPinned(_ pinned: Bool, chat: any ChatSessionModel) async throws {}
    func setUnread(_ unread: Bool, chat: any ChatSessionModel) async throws {}
    func chatArchived(_ chat: any ChatSessionModel) {}
    func chatUnarchived(_ chat: any ChatSessionModel) {}
    func chatDeleted(_ chat: any ChatSessionModel) {}
    func openBranch(_ result: ChatBranchResult, of chat: any ChatSessionModel, replacing screen: UIViewController) {}
    func openNewChat(like chat: any ChatSessionModel, draft: String, replacing screen: UIViewController) -> Bool {
        openedProfiles.append(chat.profile)
        openedDrafts.append(draft)
        guard let navigation = screen.navigationController else { return false }
        let client = FakeGatewayClient()
        let session = LiveChatSession(client: client, account: client.account, profile: chat.profile,
                                      storedSessionId: nil, title: "New Chat", head: nil, cache: makeTempCache(),
                                      resolveSessionId: nil, frameMode: .manual)
        let fresh = ChatViewController(session: session)
        next = fresh
        AppModel.placeNewChat(fresh, on: navigation, stack: [navigation.viewControllers[0], fresh], draft: draft)
        return true
    }
}

@MainActor
@Suite("In-chat New Chat", .serialized)
struct ChatMenuNewChatTests {
    private func screen(botChat: Bool) -> ChatViewController {
        let client = FakeGatewayClient()
        let session = LiveChatSession(client: client, account: client.account, profile: "ivy",
                                      storedSessionId: botChat ? nil : "demo-session", title: "Ivy", head: nil,
                                      cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        session.menus.isBotChat = botChat
        return ChatViewController(session: session)
    }

    private func flattenedRows(_ menus: ChatMenus) -> [UIMenuElement] {
        let elements = menus.moreMenuElements()
        #if targetEnvironment(macCatalyst)
        return elements.flatMap { ($0 as? UIMenu)?.children ?? [$0] }
        #else
        return elements
        #endif
    }

    @Test(arguments: [true, false]) func newChatAboveModel(botChat: Bool) throws {
        let priorStyle = ComposerStyle.debugOverride
        ComposerStyle.debugOverride = .classic
        defer { ComposerStyle.debugOverride = priorStyle }
        let chat = screen(botChat: botChat)
        let host = NewChatMenuHost()
        let menus = ChatMenus.install(on: chat, account: nil, info: {})
        menus.host = host
        let rows = flattenedRows(menus)
        let index = try #require(rows.firstIndex { ($0 as? UIAction)?.accessibilityIdentifier == "chat.more.newChat" })
        let model = try #require(rows.firstIndex { ($0 as? UIAction)?.accessibilityIdentifier == "chat.more.model" })
        #expect(index + 1 == model)
        #if !targetEnvironment(macCatalyst)
        #expect(index == 1) // First row immediately after the top icon group.
        #endif
        #expect(rows[index].title == "New Chat")
        #expect((rows[index] as? UIAction)?.attributes.contains(.disabled) == false)
        #expect(host.openedProfiles.isEmpty)
    }

    @Test(arguments: [true, false]) func startsEmptySameBotWithFocus(botChat: Bool) async throws {
        let chat = screen(botChat: botChat)
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.setViewControllers([navigation.viewControllers[0], chat], animated: false)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true; window.rootViewController = nil }
        let host = NewChatMenuHost()
        let menus = ChatMenus.install(on: chat, account: nil, info: {})
        menus.host = host
        menus.startNewChat()
        #expect(host.openedProfiles == ["ivy"])
        #expect(host.openedDrafts == [""])
        let fresh = try #require(host.next)
        let end = ContinuousClock.now + .seconds(2)
        while !fresh.composer.textView.isFirstResponder, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(fresh.composer.textView.isFirstResponder)
        #expect(fresh.composer.text.isEmpty)
        #expect(fresh.session.messages.isEmpty)
        #expect(navigation.topViewController === fresh)
    }

    @Test func unavailableOrReadOnlyCannotStart() {
        let chat = screen(botChat: true)
        let host = NewChatMenuHost()
        let menus = ChatMenus.install(on: chat, account: nil, info: {})
        #expect(!flattenedRows(menus).contains { $0.title == "New Chat" })
        menus.host = host
        host.enabled = nil
        #expect(!flattenedRows(menus).contains { $0.title == "New Chat" })
        menus.startNewChat()
        host.enabled = false
        let row = flattenedRows(menus).compactMap { $0 as? UIAction }.first { $0.title == "New Chat" }
        #expect(row?.attributes.contains(.disabled) == true)
        menus.startNewChat()
        #expect(host.openedProfiles.isEmpty)
        host.enabled = true
        menus.isTaskChat = true
        #expect(!flattenedRows(menus).contains { $0.title == "New Chat" })
        menus.startNewChat()
        #expect(host.openedProfiles.isEmpty)
    }
}
