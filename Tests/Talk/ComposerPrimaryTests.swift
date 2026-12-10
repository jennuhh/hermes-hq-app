// The composer's primary circle (docs/spec/3x-talk.md §5.1): which of Send, Stop, Stop Dictation and Talk shows.
// First match wins, in the table's order.

import Testing
import UIKit
@testable import HermesHQNative

@Suite("Composer primary circle")
struct ComposerPrimaryTests {
    private func pick(memoSend: Bool? = nil, enabled: Bool = true, preparing: Bool = false, hasText: Bool = false, attachments: Int = 0,
                      memoChip: Bool = false, dictating: Bool = false, running: Bool = false, talk: Bool = true,
                      editingQueued: Bool = false, allowsDeferredSend: Bool = false) -> ComposerView.Primary {
        ComposerView.choosePrimary(memoSend: memoSend, enabled: enabled, preparing: preparing, hasText: hasText, attachments: attachments,
                                   memoChip: memoChip, dictating: dictating, running: running, talkAvailable: talk,
                                   editingQueued: editingQueued, allowsDeferredSend: allowsDeferredSend)
    }

    @Test func talkShowsOnlyWithNothingToSendAndNothingRunning() {
        #expect(pick() == .talk)
        #expect(pick(talk: false) == .disabled)
        #expect(pick(hasText: true) == .send)
        #expect(pick(attachments: 1) == .send)
        #expect(pick(memoChip: true) == .send)
        #expect(pick(running: true) == .stop)
    }

    @Test func aMemoTakeDecidesFirst() {
        #expect(pick(memoSend: true) == .send)
        #expect(pick(memoSend: false) == .disabled)
        #expect(pick(memoSend: false, hasText: true, running: true) == .disabled)
    }

    @Test func aDisabledComposerShowsNoTalk() {
        #expect(pick(enabled: false) == .disabled)
        #expect(pick(enabled: false, hasText: true) == .disabled)
    }

    @Test func attachmentsStillPreparingHoldTheSend() {
        #expect(pick(preparing: true, attachments: 2) == .disabled)
        #expect(pick(preparing: true, hasText: true) == .disabled)
        // Nothing to send yet: the preparing flag alone does not hide Talk.
        #expect(pick(preparing: true) == .talk)
    }

    // Unified dictation row: primary circle is Send (↑) to finish and send immediately (matching hands-free Voice Memo),
    // while red Stop (■) inside the dictation row inserts words to edit. Still holds off when offline/preparing, and
    // stays Stop Dictation while editing a queued message.
    @Test func dictationShowsSendWhenSendableAndHoldsOffWhenBlocked() {
        #expect(pick(dictating: true) == .send)
        #expect(pick(attachments: 1, dictating: true) == .send)
        #expect(pick(hasText: true, dictating: true, running: true) == .send)
        #expect(pick(hasText: true, attachments: 2, memoChip: true, dictating: true) == .send)
        #expect(pick(dictating: true, running: true) == .send)
        // Preparing attachments or offline without deferred send dims Send (Stop ■ in the row still stops into draft).
        #expect(pick(preparing: true, attachments: 1, dictating: true) == .disabled)
        #expect(pick(enabled: false, dictating: true) == .disabled)
        #expect(pick(enabled: false, dictating: true, allowsDeferredSend: true) == .send)
        #expect(pick(enabled: false, memoChip: true, dictating: true, allowsDeferredSend: true) == .disabled)
        // Editing a queued message keeps Stop Dictation (✓) so words insert into the edit instead of sending.
        #expect(pick(dictating: true, editingQueued: true) == .stopDictation)
        // A memo take still decides first.
        #expect(pick(memoSend: false, dictating: true) == .disabled)
    }

    @MainActor @Test func micModeControlsComposerMicAvailabilityAndLabels() {
        let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 390, height: 100))
        composer.micAvailable = true
        composer.micMode = .memo
        composer.layoutIfNeeded()
        #expect(!composer.mic.isHidden)
        #expect(composer.mic.accessibilityLabel == "Record Voice Memo")

        composer.text = "Hello"
        composer.layoutIfNeeded()
        #expect(composer.mic.isHidden == !ComposerView.oneBox, "The desk keeps Voice Memo beside Send while typing")

        composer.micMode = .dictate
        composer.layoutIfNeeded()
        #expect(composer.mic.accessibilityLabel == "Dictate")
        if !ComposerView.oneBox {
            #expect(!composer.mic.isHidden, "Dictate mode keeps the mic in the two-row bar while typing")
        }

        // Hold-to-dictate hides the primary circle under the floating red circle.
        composer.dictating = true
        composer.dictationPrimaryHidden = true
        #expect(composer.primaryView.alpha == 0)
        #expect(!composer.primaryView.isUserInteractionEnabled)
        composer.dictationPrimaryHidden = false
        #expect(composer.primaryView.alpha == 1)
        #expect(composer.primaryView.accessibilityLabel == "Send Dictation")
    }

    @Test(arguments: [false, true], [MicButtonMode.memo, .dictate])
    func micAndPrimaryWithEveryDraft(desk: Bool, mode: MicButtonMode) {
        for (text, images) in [(false, 0), (true, 0), (false, 1), (true, 1)] {
            let mic = ComposerView.offersMic(hasText: text, attachments: images, mode: mode,
                                            desk: desk, barAcceptsDictate: !desk)
            #expect(mic == (desk || mode == .dictate || (!text && images == 0)))
            #expect(pick(hasText: text, attachments: images) == (text || images > 0 ? .send : .talk))
        }
    }

    @MainActor @Test func dictatedWordsAppendWithoutDroppingThePhotoOrDraft() {
        let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 900, height: 100))
        composer.text = "Look at this"
        composer.attachmentCount = 1
        composer.textView.selectedRange = NSRange(location: (composer.text as NSString).length, length: 0)
        composer.insertDictation("and compare the colours", focus: false)
        #expect(composer.text == "Look at this and compare the colours")
        #expect(composer.attachmentCount == 1)
        #expect(composer.primary == .send)
        #expect(composer.textView.selectedRange.location == (composer.text as NSString).length)
    }

    @Test func aRunningReplyBeatsTalk() {
        #expect(pick(running: true, talk: true) == .stop)
    }

    // Stress round 1: a double tap on End ended the conversation and its second tap started a hands-free memo, because
    // the mic came back under the same finger.

    @MainActor @Test func aTouchRightAfterACardLeavesReachesNeitherTheMicNorTheCircle() {
        let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 390, height: 60))
        let field = composer.textView, circle = composer.primaryView
        #expect(composer.target(for: composer.mic, touchTime: 100) === composer.mic, "nothing is quiet until a card leaves")
        composer.quietActions(now: 100)
        #expect(composer.quietUntil == 100 + ComposerView.quietAfterDock)
        // The second tap of a double tap (its timestamp is the finger's, however late the app gets to it).
        #expect(composer.target(for: composer.mic, touchTime: 100.2) === composer, "the mic records nothing")
        #expect(composer.target(for: circle, touchTime: 100.2) === composer, "the circle starts or sends nothing")
        #expect(composer.target(for: field, touchTime: 100.2) === field, "the field is not affected")
        #expect(composer.target(for: composer.commandsButton, touchTime: 100.2) === composer.commandsButton)
        #expect(composer.target(for: nil, touchTime: 100.2) == nil)
        // A moment later everything works again: no control is left dead.
        let after = 100 + ComposerView.quietAfterDock
        #expect(composer.target(for: composer.mic, touchTime: after) === composer.mic)
        #expect(composer.target(for: circle, touchTime: after + 0.01) === circle)
        // A shorter request never cuts a running one short.
        composer.quietActions(for: 0.1, now: 100.1)
        #expect(composer.quietUntil == 100 + ComposerView.quietAfterDock)
        #expect(ComposerView.quietAfterDock >= 0.5 && ComposerView.quietAfterDock <= 1, "longer than a double tap, short enough not to be felt")
    }

    @MainActor @Test func theCircleTellsAccessibilityItsTouchSize() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let composer = ComposerView(frame: CGRect(x: 0, y: 300, width: 390, height: 60))
        window.addSubview(composer)
        composer.talkAvailable = true
        composer.layoutIfNeeded()
        let frame = composer.primaryView.accessibilityFrame
        #expect(composer.primaryView.bounds.width == 44, "the circle's slot is the bar's height (the circle is drawn 36 in it)")
        #expect(frame.width >= 44 && frame.height >= 44, "\(frame)")
    }

    /// The wiring on a real chat screen: any card leaving the composer's place (the voice dock on End, a notice on
    /// Done, an answered question) makes the mic and the circle quiet for a moment, and only for a moment.
    @MainActor @Test func aCardLeavingTheChatScreenQuietsTheMicAndTheCircle() {
        let chat = ChatViewController(session: SpyChatSession())
        chat.loadViewIfNeeded()
        let composer = chat.composer, mic = composer.mic, circle = composer.primaryView
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        #expect(composer.target(for: mic, touchTime: now()) === mic, "a chat that never had a card is not quiet")
        let dock = TalkBarView(name: "Ivy")
        chat.setDock(dock, for: .voice, animated: false)
        #expect(composer.quietUntil == 0, "a card arriving quiets nothing")
        let before = now()
        chat.setDock(nil, for: .voice, animated: false)   // what End does
        let after = now()
        #expect(composer.quietUntil >= before + ComposerView.quietAfterDock && composer.quietUntil <= after + ComposerView.quietAfterDock)
        // The second tap of a double tap on End: a touch that began a fifth of a second after the first.
        #expect(composer.target(for: mic, touchTime: after + 0.2) === composer, "the mic under End takes no touch")
        #expect(composer.target(for: circle, touchTime: after + 0.2) === composer, "nor does the circle")
        #expect(composer.target(for: composer.textView, touchTime: after + 0.2) === composer.textView)
        #expect(composer.target(for: mic, touchTime: after + ComposerView.quietAfterDock + 0.01) === mic, "and it works again right after")
    }

    /// Issue #521: Memo review keeps `+` visible so photos can be attached after recording, holds Send while preparing,
    /// and renders combined memo + photo messages without leaking raw MEDIA: syntax.
    @MainActor @Test func memoReviewKeepsPlusButtonAndRendersCombinedMemoAndAttachment() {
        #expect(pick(memoSend: true, preparing: true) == .disabled)
        #expect(pick(memoSend: true, preparing: false) == .send)

        let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 390, height: 60))
        let plus = UIButton(type: .system)
        composer.leadingAccessories = [plus]
        let review = UIView()
        composer.recorderKeepsPlus = true
        composer.recorderContent = review
        composer.layoutIfNeeded()
        #expect(!plus.isHidden, "plus button must stay visible in memo review")
        #expect(composer.commandsButton.isHidden, "commands button stays hidden during memo review")

        composer.recorderKeepsPlus = false
        composer.layoutIfNeeded()
        #expect(plus.isHidden, "plus button hides while actively recording")

        // Rendering a user message containing both a voice memo and a photo attachment produces two clean bubbles.
        let memoText = #"MEDIA:"/tmp/memo.m4a""# + "\n\nHere is the receipt"
        let msg = ChatMessage(id: "m1", role: .user, parts: [.text(memoText)], timestamp: Date(), rowId: 1)
        var input = ChatRowBuilder.Input(messages: [msg], isRunning: false, botName: "Ivy", expanded: [], scope: "s")
        let photo = MessageAttachment(kind: .image, source: .gateway(path: "/tmp/receipt.jpg"), name: "receipt.jpg", byteSize: 1024)
        input.media.attachments["m1"] = [photo]
        let rows = ChatRowBuilder.build(input).filter(\.isBubble)
        #expect(rows.count == 2)
        if case .bubble(let b0) = rows[0].kind {
            #expect(b0.memo != nil)
        } else {
            Issue.record("expected memo bubble first")
        }
        if case .bubble(let b1) = rows[1].kind {
            #expect(b1.media.count == 1)
            #expect(!b1.text.contains("MEDIA:"), "raw MEDIA directive must not leak into attachment bubble")
            #expect(b1.text == "Here is the receipt")
        } else {
            Issue.record("expected attachment bubble second")
        }
    }
}
