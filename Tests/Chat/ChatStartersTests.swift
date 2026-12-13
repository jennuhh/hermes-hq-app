import UIKit
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct ChatStartersTests {
    private func find(_ id: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == id { return root }
        return root.subviews.lazy.compactMap { find(id, in: $0) }.first
    }

    @Test func suggestionsUseTheCurrentBotOrProjectWithoutQuotingPrivateDetails() {
        let welcome = ChatStarter.suggestions(bot: "Otto", role: "Planning and writing", about: nil, inProject: false)
        let project = ChatStarter.suggestions(bot: "Otto", role: "Planning and writing", about: nil, inProject: true)
        let code = ChatStarter.suggestions(bot: "Ivy", role: "Software developer", about: "Private details", inProject: false)
        let research = ChatStarter.suggestions(bot: "Ivy", role: nil, about: "Research", inProject: false)
        #expect(welcome.first?.title == "Plan my day")
        #expect(project != welcome)
        #expect(code.first?.title == "Review recent changes")
        #expect(research != code)
        for group in [welcome, project, code, research] {
            #expect(group.count == 3)
            #expect(Set(group.map(\.title)).count == 3)
            #expect(group.allSatisfy { !$0.draft.isEmpty && !$0.draft.contains("Private details") })
        }
    }

    @Test func rowsTakeTapsAndMakeRoomForTheKeyboardAndIntroControls() throws {
        let view = ChatPlaceholderView(frame: CGRect(x: 0, y: 0, width: 375, height: 620))
        let items = ChatStarter.suggestions(bot: "Otto", role: nil, about: nil, inProject: false)
        var picked: ChatStarter?
        view.onStarter = { picked = $0 }
        view.mode = .empty(name: "Otto", head: nil, profile: "otto",
                           intro: .init(role: "Planning", talk: true, info: true, name: true, starters: items))
        view.layoutIfNeeded()
        for (index, item) in items.enumerated() {
            let button = try #require(find("chat.intro.starter.\(index)", in: view) as? UIButton)
            let frame = button.convert(button.bounds, to: view)
            #expect(frame.height >= 44)
            #expect(view.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) === button)
            #expect(button.accessibilityLabel == item.title)
            button.sendActions(for: .touchUpInside)
            #expect(picked == item)
        }
        let list = try #require(find("chat.intro.starter.0", in: view)?.superview?.superview as? ChatStartersView)
        view.frame.size.height = 260
        view.layoutIfNeeded()
        #expect(list.isHidden)
        let title = try #require(find("chat.intro.title", in: view))
        #expect(title.accessibilityCustomActions?.count == 3)
        for id in ["chat.intro.talk", "chat.intro.info", "chat.intro.name"] {
            let button = try #require(find(id, in: view))
            #expect(view.bounds.contains(button.convert(button.bounds, to: view)))
        }
        view.frame.size.height = 620
        view.layoutIfNeeded()
        #expect(!list.isHidden)
        #expect(title.accessibilityCustomActions == nil)
        view.mode = .blank
        #expect(find("chat.intro.starter.0", in: view) == nil)
    }

    @Test func starterRequiresAnEmptyEditableComposer() {
        let composer = ComposerView()
        #expect(composer.canInsertStarter)
        composer.text = "  "
        #expect(!composer.canInsertStarter)
        composer.text = ""
        composer.attachmentCount = 1
        #expect(!composer.canInsertStarter)
        composer.attachmentCount = 0
        composer.dictating = true
        #expect(!composer.canInsertStarter)
        composer.dictating = false
        composer.viewOnlyReason = "Busy"
        #expect(!composer.canInsertStarter)
        composer.viewOnlyReason = nil
        composer.isEnabled = false
        #expect(!composer.canInsertStarter)
        composer.isEnabled = true
        #expect(composer.canInsertStarter)
    }

    #if DEBUG
    @Test func tapFillsTheExistingComposerWithoutSendingOrReplacingADraft() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let previous = IntroSplash.isOn
        defer { IntroSplash.isOn = previous }
        IntroSplash.isOn = true
        let session = FakeChatSession(count: 0, title: "Otto")
        let chat = ChatViewController(session: session)
        chat.loadViewIfNeeded()
        let id = "chat.intro.starter.0"
        let first = try #require(find(id, in: chat.view) as? UIButton)
        chat.composer.text = "My draft"
        #expect(find(id, in: chat.view) == nil)
        first.sendActions(for: .touchUpInside)
        #expect(chat.composer.text == "My draft")
        chat.composer.text = ""
        chat.sessionProject = ChatProjectBadge(name: "Sample")
        let button = try #require(find(id, in: chat.view) as? UIButton)
        button.sendActions(for: .touchUpInside)
        let project = ChatStarter.suggestions(bot: "Otto", role: nil, about: nil, inProject: true)
        #expect(chat.composer.text == project.first?.draft)
        #expect(session.messages.isEmpty)
        #expect(find(id, in: chat.view) == nil)
    }
    #endif
}
