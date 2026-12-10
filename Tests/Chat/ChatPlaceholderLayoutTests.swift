import UIKit
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct ChatPlaceholderLayoutTests {
    @Test func cardKeepsItsVerticalInsetsWhenKeyboardLeavesLittleRoom() throws {
        let backdrop = Backdrop.chats
        let oldSource = backdrop.source
        let oldSame = backdrop.sameAsApp
        // This suite runs on a dedicated simulator; do not replace a saved photo.
        if case .photo = oldSource { Issue.record("Requires a simulator without a saved photo"); return }
        defer {
            if case .preset(let preset) = oldSource { backdrop.setPreset(preset) } else { backdrop.clear() }
            backdrop.setSameAsApp(oldSame)
        }
        backdrop.setPreset(.aurora)
        #expect(backdrop.shows)
        for height: CGFloat in [310, 330, 350, 400, 600] {
            let view = ChatPlaceholderView(frame: CGRect(x: 0, y: 0, width: 402, height: height))
            view.mode = .empty(name: "Scout", head: nil, profile: "scout",
                               intro: .init(role: "Helping with your projects and keeping the details in order.",
                                            talk: true, info: true, name: true))
            view.layoutIfNeeded()
            let stack = try #require(view.subviews.first { $0 is UIStackView } as? UIStackView)
            let card = try #require(view.subviews.first { $0 is UIVisualEffectView })
            let frames = stack.arrangedSubviews.filter { !$0.isHidden }.map { stack.convert($0.frame, to: view) }
            let content = try #require(frames.first).union(frames.dropFirst().reduce(CGRect.null) { $0.union($1) })
            #expect(!card.isHidden)
            #expect(content.minY - card.frame.minY >= 19.5, "top inset at height \(height)")
            #expect(card.frame.maxY - content.maxY >= 19.5, "bottom inset at height \(height)")
            #expect(view.bounds.contains(card.frame), "card fits at height \(height)")
            for id in ["chat.intro.talk", "chat.intro.info", "chat.intro.name"] {
                func find(_ root: UIView) -> UIView? {
                    if root.accessibilityIdentifier == id { return root }
                    return root.subviews.lazy.compactMap { find($0) }.first
                }
                let button = try #require(find(stack))
                #expect(view.bounds.contains(button.convert(button.bounds, to: view)), "\(id) fits at \(height)")
            }
        }
    }

    /// [start-page] The Mac's start page: only the face and the name (no "No messages yet", no capsules), resting on the
    /// message box under it, and a button over them that opens the bots' menu.
    @Test func startPageIntroRestsOnTheBoxAndSaysOnlyWhoItIs() throws {
        let backdrop = Backdrop.chats
        let oldSource = backdrop.source
        let oldSame = backdrop.sameAsApp
        if case .photo = oldSource { Issue.record("Requires a simulator without a saved photo"); return }
        defer {
            if case .preset(let preset) = oldSource { backdrop.setPreset(preset) } else { backdrop.clear() }
            backdrop.setSameAsApp(oldSame)
        }
        backdrop.clear()
        func find(_ id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            return root.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        let view = ChatPlaceholderView(frame: CGRect(x: 0, y: 0, width: 900, height: 400))
        view.botMenu = { UIMenu(children: [UIAction(title: "Scout") { _ in }, UIAction(title: "Otto") { _ in }]) }
        view.mode = .empty(name: "Scout", head: nil, profile: "scout", intro: .init(start: true))
        view.layoutIfNeeded()
        let stack = try #require(view.subviews.first { $0 is UIStackView } as? UIStackView)
        #expect(stack.arrangedSubviews.filter { !$0.isHidden }.count == 2, "the face and the name")
        #expect(abs(view.bounds.height - stack.frame.maxY - dp(ChatPlaceholderView.startGap)) < 1.5, "rests on the box")
        let button = try #require(find("chat.start.bot", in: view))
        #expect(!button.isHidden)
        let face = try #require(stack.arrangedSubviews.first)
        #expect(button.frame.contains(stack.convert(face.frame, to: view)))
        #expect(view.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY), with: nil) === button)

        // With no other bot to change to, the name is plain words; a bot's description still shows.
        view.botMenu = nil
        view.mode = .empty(name: "Scout", head: nil, profile: "scout", intro: .init(about: "Keeps the details in order.", start: true))
        view.layoutIfNeeded()
        #expect(button.isHidden)
        #expect(stack.arrangedSubviews.filter { !$0.isHidden }.count == 3, "the face, the name and the description")

        // Any other empty chat is as it was: in the middle of its room, with its words.
        view.mode = .empty(name: "Scout", head: nil, profile: "scout")
        view.layoutIfNeeded()
        #expect(stack.arrangedSubviews.filter { !$0.isHidden }.count == 3, "the face, the name and No messages yet")
        #expect(view.bounds.height - stack.frame.maxY > 60)
    }

    @Test func introRestoresFaceWhenRoomReturnsWithoutABackground() throws {
        let backdrop = Backdrop.chats
        let oldSource = backdrop.source
        let oldSame = backdrop.sameAsApp
        if case .photo = oldSource { Issue.record("Requires a simulator without a saved photo"); return }
        defer {
            if case .preset(let preset) = oldSource { backdrop.setPreset(preset) } else { backdrop.clear() }
            backdrop.setSameAsApp(oldSame)
        }
        backdrop.clear()
        let view = ChatPlaceholderView(frame: CGRect(x: 0, y: 0, width: 390, height: 150))
        view.mode = .empty(name: "Scout", head: nil, profile: "scout", intro: .init(talk: true, info: true, name: true))
        view.layoutIfNeeded()
        let stack = try #require(view.subviews.first { $0 is UIStackView } as? UIStackView)
        let face = try #require(stack.arrangedSubviews.first)
        #expect(face.isHidden)
        view.frame.size.height = 600
        view.setNeedsLayout()
        view.layoutIfNeeded()
        #expect(!face.isHidden)
        #expect(try #require(view.subviews.first { $0 is UIVisualEffectView }).isHidden)
    }

    /// The keyboard lays the intro out inside its own animation. The face must fade as it folds away (and fade back in),
    /// not stay drawn whole above the shrinking card until the keys settle; a pass that changes nothing animates nothing.
    @Test func faceFadesWithTheKeyboardInsteadOfPopping() throws {
        let backdrop = Backdrop.chats
        let oldSource = backdrop.source
        let oldSame = backdrop.sameAsApp
        if case .photo = oldSource { Issue.record("Requires a simulator without a saved photo"); return }
        defer {
            if case .preset(let preset) = oldSource { backdrop.setPreset(preset) } else { backdrop.clear() }
            backdrop.setSameAsApp(oldSame)
        }
        backdrop.setPreset(.aurora)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let view = ChatPlaceholderView(frame: CGRect(x: 0, y: 0, width: 402, height: 600))
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        view.mode = .empty(name: "Scout", head: nil, profile: "scout",
                           intro: .init(role: "Helping with your projects.", talk: true, info: true, name: true))
        view.layoutIfNeeded()
        let stack = try #require(view.subviews.first { $0 is UIStackView } as? UIStackView)
        let face = try #require(stack.arrangedSubviews.first)
        #expect(!face.isHidden && face.alpha == 1)

        func keyboard(_ height: CGFloat) {
            UIView.animate(withDuration: 0.3) {
                view.frame.size.height = height
                view.layoutIfNeeded()
            }
        }
        keyboard(300)
        #expect(face.isHidden)
        #expect(face.alpha == 0)
        #expect(face.layer.animation(forKey: "opacity") != nil, "the face fades out with the keys")
        face.layer.removeAllAnimations()

        keyboard(300)   // the same room again: nothing changes, nothing animates
        #expect(face.layer.animation(forKey: "opacity") == nil)

        keyboard(600)
        #expect(!face.isHidden)
        #expect(face.alpha == 1)
        #expect(face.layer.animation(forKey: "opacity") != nil, "the face fades back in as the keys leave")
    }
}
