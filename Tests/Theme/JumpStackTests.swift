// Jump button placement: sits horizontally centred above the composer when nothing competes for the centre space;
// when centred floating bubbles appear (tucked-prompt chip, folded activity pill, read-aloud strip, group paused
// or continue capsule, away voice pill), matches the pill's visible height and centres the `[ bubble ] + gap + [ jump ]`
// pair as one combined entity while the jump button is shown (leaving the bubble dead-centred when hidden), stepping
// above all bubbles centred if the pair doesn't fit.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
private final class StillChat: ChatSessionModel {
    let title = "Still"
    let profile = "still"
    let head: JSONValue? = nil
    var messages: [ChatMessage] = [ChatMessage(id: "u", role: .user, parts: [.text("hi")], timestamp: Date(), rowId: 1)]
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
}

private func set(look: Bool) -> ThemeSet {
    ThemeResolver.resolve(ThemeState(skinID: "slate", desktopLook: look, highContrast: false, uiScalePercent: 100))
}

/// A 34 pt tall pill matching the maximum width of the prompts controller (256 pt).
private final class WidestChip: UIView {
    override var intrinsicContentSize: CGSize { CGSize(width: 256, height: 34) }
}

/// A 44 pt tall centred chip (like "Password requested").
private final class NarrowChip: UIView {
    override var intrinsicContentSize: CGSize { CGSize(width: 160, height: 44) }
}

@MainActor @Suite(.serialized) struct JumpStackTests {
    @Test(arguments: [true, false]) func soloJumpSitsCentredAboveComposer(look: Bool) throws {
        try ThemeTable.$testSet.withValue(set(look: look)) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let chat = ChatViewController(session: StillChat())
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.rootViewController = UINavigationController(rootViewController: chat)
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            defer { window.isHidden = true; window.rootViewController = nil }
            chat.view.layoutIfNeeded()
            chat.setJumpShownForTests(true)
            let jump = chat.jumpFrameForTests
            #expect(jump.width == ChatMetrics.jumpSize && jump.height == ChatMetrics.jumpSize, "got \(jump)")
            #expect(abs(jump.midX - chat.view.bounds.midX) <= 1, "centred when alone: \(jump) in \(chat.view.bounds)")
            for (name, frame) in chat.jumpNeighboursForTests {
                #expect(!jump.intersects(frame), "the jump \(jump) meets the \(name) \(frame)")
            }
        }
    }

    @Test(arguments: [true, false]) func pairCentresAsOneEntityWhenJumpShownAndChipRecentresWhenHidden(look: Bool) throws {
        try ThemeTable.$testSet.withValue(set(look: look)) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let chat = ChatViewController(session: StillChat())
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.rootViewController = UINavigationController(rootViewController: chat)
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            defer { window.isHidden = true; window.rootViewController = nil }

            let chip = NarrowChip()
            chat.installPromptChip(chip)
            chat.promptChipChanged()
            chat.view.layoutIfNeeded()

            // Jump button hidden: chip alone stays dead-centred.
            let chipAlone = try #require(chat.jumpNeighboursForTests["chip"])
            #expect(abs(chipAlone.midX - chat.view.bounds.midX) <= 1, "chip stays centred when jump is hidden: \(chipAlone)")

            // Jump button shown: chip shifts left, jump sits right of it, combined pair is centred, same height.
            chat.setJumpShownForTests(true)
            let chipPaired = try #require(chat.jumpNeighboursForTests["chip"])
            let jumpVisible = chat.jumpVisibleFrameForTests
            let jumpFrame = chat.jumpFrameForTests
            #expect(chipPaired.midX < chipAlone.midX - 10, "chip shifts left to share centre: alone=\(chipAlone) paired=\(chipPaired)")
            #expect(abs((jumpVisible.minX - chipPaired.maxX) - ChatMetrics.jumpBubbleGap) <= 1.5,
                    "8 pt visual gap between chip and jump: chip=\(chipPaired) jump=\(jumpVisible)")
            #expect(abs(jumpVisible.height - chipPaired.height) <= 1,
                    "same visible height as the pill: chip=\(chipPaired.height) jump=\(jumpVisible.height)")
            let pairMidX = (chipPaired.minX + jumpVisible.maxX) / 2
            #expect(abs(pairMidX - chat.view.bounds.midX) <= 1.5,
                    "combined pair is centred: pairMidX=\(pairMidX) screenMidX=\(chat.view.bounds.midX)")
            for (name, frame) in chat.jumpNeighboursForTests {
                #expect(!jumpFrame.intersects(frame), "the jump \(jumpFrame) meets the \(name) \(frame)")
            }

            // Jump hides again: chip returns to dead-centre.
            chat.setJumpShownForTests(false)
            let chipRestored = try #require(chat.jumpNeighboursForTests["chip"])
            #expect(abs(chipRestored.midX - chat.view.bounds.midX) <= 1, "chip recentres when jump hides: \(chipRestored)")

            // Chip hides while jump is shown: jump returns to dead-centre.
            chat.setJumpShownForTests(true)
            chip.isHidden = true
            chat.promptChipChanged()
            chat.view.layoutIfNeeded()
            let jumpSolo = chat.jumpFrameForTests
            #expect(abs(jumpSolo.midX - chat.view.bounds.midX) <= 1, "jump returns to centre when chip hides: \(jumpSolo)")
        }
    }

    @Test(arguments: [true, false]) func jumpMatches34ptPillHeightAndCentresPairWithWidestChip(look: Bool) throws {
        try ThemeTable.$testSet.withValue(set(look: look)) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let chat = ChatViewController(session: StillChat())
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.rootViewController = UINavigationController(rootViewController: chat)
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            defer { window.isHidden = true; window.rootViewController = nil }

            chat.installPromptChip(WidestChip())
            chat.promptChipChanged()
            chat.setJumpShownForTests(true)

            let jumpFrame = chat.jumpFrameForTests
            let jumpVisible = chat.jumpVisibleFrameForTests
            let neighbours = chat.jumpNeighboursForTests
            let chipFrame = try #require(neighbours["chip"], "the chip is up")
            #expect(jumpFrame.width == ChatMetrics.jumpSize && jumpFrame.height == ChatMetrics.jumpSize, "keeps 44×44 touch target")
            #expect(abs(jumpVisible.height - 34) <= 1 && abs(jumpVisible.width - 34) <= 1,
                    "matches 34 pt pill height: \(jumpVisible)")
            let pairMidX = (chipFrame.minX + jumpVisible.maxX) / 2
            #expect(abs(pairMidX - chat.view.bounds.midX) <= 1.5,
                    "combined pair is centred: pairMidX=\(pairMidX) screenMidX=\(chat.view.bounds.midX)")
            #expect(abs((jumpVisible.minX - chipFrame.maxX) - ChatMetrics.jumpBubbleGap) <= 1.5,
                    "8 pt visual gap: chip=\(chipFrame) jump=\(jumpVisible)")
            for (name, frame) in neighbours {
                #expect(!jumpFrame.intersects(frame), "the jump \(jumpFrame) meets the \(name) \(frame)")
            }
        }
    }

    @Test func solverCentresPairsMatchesHeightAndFallsBackWhenOverflowing() {
        let solo = JumpButtonLayout.solve(
            columnCenterX: 201, minLeadingX: 16, maxTrailingX: 386,
            jumpWidth: 44, jumpHeight: 44, defaultCircleInset: 0, isCapsule: false, jumpShown: true,
            soloBottomGap: 16, aboveBubbleGap: 8, floorAboveNotice: 0, bubbles: []
        )
        #expect(solo == JumpButtonLayout.Result(
            centerXOffset: 0, bottomAboveNotice: 16,
            pairedBubbleID: nil, pairedBubbleShiftX: 0, matchedVisualHeight: nil
        ))

        let pill = JumpButtonLayout.Bubble(
            id: .activityShelf, naturalCenterX: 201, width: 164,
            bottomAboveNotice: 6, height: 44, visualHeight: 34, topAboveNotice: 50
        )
        let pairedShown = JumpButtonLayout.solve(
            columnCenterX: 201, minLeadingX: 16, maxTrailingX: 386,
            jumpWidth: 44, jumpHeight: 44, defaultCircleInset: 0, isCapsule: false, jumpShown: true,
            soloBottomGap: 16, aboveBubbleGap: 8, floorAboveNotice: 0, bubbles: [pill]
        )
        #expect(pairedShown == JumpButtonLayout.Result(
            centerXOffset: 86, bottomAboveNotice: 6,
            pairedBubbleID: .activityShelf, pairedBubbleShiftX: -21, matchedVisualHeight: 34
        ))

        let pairedHidden = JumpButtonLayout.solve(
            columnCenterX: 201, minLeadingX: 16, maxTrailingX: 386,
            jumpWidth: 44, jumpHeight: 44, defaultCircleInset: 0, isCapsule: false, jumpShown: false,
            soloBottomGap: 16, aboveBubbleGap: 8, floorAboveNotice: 0, bubbles: [pill]
        )
        #expect(pairedHidden == JumpButtonLayout.Result(
            centerXOffset: 86, bottomAboveNotice: 6,
            pairedBubbleID: .activityShelf, pairedBubbleShiftX: 0, matchedVisualHeight: 34
        ))

        let chip = JumpButtonLayout.Bubble(
            id: .promptChip, naturalCenterX: 201, width: 188,
            bottomAboveNotice: 8, height: 44, visualHeight: 44, topAboveNotice: 52
        )
        let pairedChip = JumpButtonLayout.solve(
            columnCenterX: 201, minLeadingX: 16, maxTrailingX: 386,
            jumpWidth: 44, jumpHeight: 44, defaultCircleInset: 0, isCapsule: false, jumpShown: true,
            soloBottomGap: 16, aboveBubbleGap: 8, floorAboveNotice: 0, bubbles: [chip]
        )
        #expect(pairedChip == JumpButtonLayout.Result(
            centerXOffset: 98, bottomAboveNotice: 8,
            pairedBubbleID: .promptChip, pairedBubbleShiftX: -26, matchedVisualHeight: 44
        ))

        let huge = JumpButtonLayout.Bubble(
            id: .activityShelf, naturalCenterX: 201, width: 340,
            bottomAboveNotice: 6, height: 44, visualHeight: 44, topAboveNotice: 50
        )
        let aboveHuge = JumpButtonLayout.solve(
            columnCenterX: 201, minLeadingX: 16, maxTrailingX: 386,
            jumpWidth: 44, jumpHeight: 44, defaultCircleInset: 0, isCapsule: false, jumpShown: true,
            soloBottomGap: 16, aboveBubbleGap: 8, floorAboveNotice: 0, bubbles: [huge]
        )
        #expect(aboveHuge == JumpButtonLayout.Result(
            centerXOffset: 0, bottomAboveNotice: 58,
            pairedBubbleID: nil, pairedBubbleShiftX: 0, matchedVisualHeight: nil
        ))

        let aboveExpanded = JumpButtonLayout.solve(
            columnCenterX: 201, minLeadingX: 16, maxTrailingX: 386,
            jumpWidth: 44, jumpHeight: 44, defaultCircleInset: 0, isCapsule: false, jumpShown: true,
            soloBottomGap: 16, aboveBubbleGap: 8, floorAboveNotice: 226, bubbles: []
        )
        #expect(aboveExpanded == JumpButtonLayout.Result(
            centerXOffset: 0, bottomAboveNotice: 242,
            pairedBubbleID: nil, pairedBubbleShiftX: 0, matchedVisualHeight: nil
        ))
    }
}
