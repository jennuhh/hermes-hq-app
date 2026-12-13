#if targetEnvironment(macCatalyst)
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct MacChatStartersTests {
    @Test func cardRowTracksTheBoxAndFitsSmallWindows() throws {
        let items = ChatStarter.suggestions(bot: "Ivy", role: "Engineering", about: nil, inProject: false)
        let row = MacChatStarters(items)
        let room = CGRect(x: 0, y: 0, width: 1000, height: 900)
        let box = CGRect(x: 160, y: 385, width: 680, height: 60)
        row.place(below: box, in: room)
        row.layoutIfNeeded()
        let cards = row.subviews.compactMap { $0 as? UIButton }
        #expect(cards.count == 3)
        #expect(!row.isHidden && row.frame.minY > box.maxY)
        #expect(row.frame.minX == box.minX && row.frame.width == box.width)
        #expect(Set(cards.map { $0.frame.minY }).count == 1)
        var picked: ChatStarter?
        row.onPick = { picked = $0 }
        for (index, button) in cards.enumerated() {
            #expect(button.accessibilityLabel == items[index].title)
            #expect(row.hitTest(button.center, with: nil) === button)
            #expect(row.bounds.contains(button.frame))
            button.sendActions(for: .primaryActionTriggered)
            #expect(picked == items[index])
        }
        let narrow = CGRect(x: 12, y: 300, width: 290, height: 60)
        row.place(below: narrow, in: room)
        row.layoutIfNeeded()
        #expect(!row.isHidden && cards.allSatisfy { $0.bounds.width == narrow.width })
        for (first, next) in zip(cards, cards.dropFirst()) { #expect(first.frame.maxY < next.frame.minY) }
        row.place(below: narrow, in: CGRect(x: 0, y: 0, width: 320, height: 395))
        #expect(row.isHidden)
        row.place(below: box, in: room)
        #expect(!row.isHidden && row.frame.width == box.width)
    }

    #if DEBUG
    private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        return view.subviews.lazy.compactMap { find(id, in: $0) }.first
    }

    @Test func startKeepsBotPickerAndWaitsForSend() throws {
        let previous = IntroSplash.isOn
        defer { IntroSplash.isOn = previous }
        IntroSplash.isOn = true
        let session = FakeChatSession(count: 0, title: "Otto")
        let chat = ChatViewController(session: session)
        chat.startPage = true
        chat.startBotMenu = { UIMenu(children: [UIAction(title: "Otto") { _ in }, UIAction(title: "Ivy") { _ in }]) }
        chat.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 900)
        chat.view.layoutIfNeeded()
        let picker = try #require(find("chat.start.bot", in: chat.view))
        #expect(!picker.isHidden)
        let greeting = try #require(find("chat.start.greeting", in: chat.view))
        let portal = PortalComposer.drawsCard(ThemeTable.current.state)
        #expect(greeting.isHidden == portal)
        let id = "chat.intro.starter.0"
        let stale = try #require(find(id, in: chat.view) as? UIButton)
        chat.composer.text = "My unfinished note"
        stale.sendActions(for: .primaryActionTriggered)
        #expect(chat.composer.text == "My unfinished note")
        #expect(greeting.isHidden == portal)
        #expect(find(id, in: chat.view) == nil)
        chat.composer.text = ""
        chat.view.layoutIfNeeded()
        let card = try #require(find(id, in: chat.view) as? UIButton)
        let frame = card.convert(card.bounds, to: chat.view)
        #expect(frame.minY > chat.composer.frame.maxY)
        card.sendActions(for: .primaryActionTriggered)
        #expect(chat.composer.text == ChatStarter.suggestions(bot: "Otto", role: nil, about: nil, inProject: false).first?.draft)
        #expect(chat.isUntouchedStartPage && chat.startLifted && session.messages.isEmpty)
        #expect(find(id, in: chat.view) == nil)
    }

    @Test func introOffKeepsTheLiftedComposerButOffersNoDrafts() {
        let previous = IntroSplash.isOn
        defer { IntroSplash.isOn = previous }
        IntroSplash.isOn = false
        let chat = ChatViewController(session: FakeChatSession(count: 0, title: "Otto"))
        chat.startPage = true
        chat.loadViewIfNeeded()
        #expect(chat.startLifted)
        #expect(find("chat.intro.starter.0", in: chat.view) == nil)
    }
    #endif
}
#endif
