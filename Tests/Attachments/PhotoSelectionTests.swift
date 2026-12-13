import Testing
import SwiftUI
import UIKit
@preconcurrency import PhotosUI
@testable import HermesHQNative

struct PhotoSelectionTests {
    @Test func togglesAndPreservesTapOrder() {
        var selection = PhotoSelection(remaining: 16)
        let chart = selection.toggle("chart")
        let landscape = selection.toggle("landscape")
        let food = selection.toggle("food")
        #expect(chart && landscape && food)
        #expect(selection.identifiers == ["chart", "landscape", "food"])
        #expect(selection.number(for: "landscape") == 2)
        #expect(selection.buttonTitle == "Attach 3 items")
    }

    @Test func deselectRenumbersAndReselectAppends() {
        var selection = PhotoSelection(remaining: 16)
        selection.reconcile(["chart", "landscape", "food"])
        selection.toggle("landscape")
        #expect(selection.number(for: "food") == 2)
        #expect(selection.number(for: "landscape") == nil)
        selection.toggle("landscape")
        #expect(selection.identifiers == ["chart", "food", "landscape"])
        selection.reconcile([])
        #expect(selection.identifiers.isEmpty)
    }

    @Test func capsToRemainingAndAllowsDeselectAtCap() {
        var selection = PhotoSelection(remaining: 1)
        let first = selection.toggle("chart")
        let rejected = selection.toggle("food")
        #expect(first)
        #expect(!rejected)
        #expect(selection.buttonTitle == "Attach 1 photo")
        let removed = selection.toggle("chart")
        let replacement = selection.toggle("food")
        #expect(removed && replacement)
        #expect(selection.identifiers == ["food"])
        #expect(PhotoSelection(remaining: 16).limit == AttachmentStaging.maxPerPick)
        var full = PhotoSelection(remaining: 0)
        let acceptedWhenFull = full.toggle("chart")
        #expect(!acceptedWhenFull)
        #expect(PhotoSelection(remaining: -1).limit == 0)
    }

    @Test func continuousSnapshotsDoNotDuplicateOrReorderRetainedItems() {
        var selection = PhotoSelection(remaining: 3)
        selection.reconcile(["b", "a", "b", "c", "d"])
        #expect(selection.identifiers == ["b", "a", "c"])
        selection.reconcile(["b", "c"])
        #expect(selection.identifiers == ["b", "c"])
        selection.reconcile(["b", "c", "a"])
        #expect(selection.identifiers == ["b", "c", "a"])
    }

    @MainActor @Test func scrollingConfirmationIsPhoneOnly() {
        #expect(ComposerContextSheet.Content.usesScrollingConfirmation(for: .phone))
        for idiom: UIUserInterfaceIdiom in [.pad, .mac, .tv, .carPlay, .vision, .unspecified] {
            #expect(!ComposerContextSheet.Content.usesScrollingConfirmation(for: idiom))
        }
    }

    @MainActor @Test func confirmationReservesSpaceAndThinkingRemainsReachable() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let container = UIViewController()
        window.rootViewController = container
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func descendant<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
            if let match = view as? T { return match }
            for child in view.subviews {
                if let match = descendant(type, in: child) { return match }
            }
            return nil
        }

        for (size, bottomInset) in [
            (CGSize(width: 375, height: 647), CGFloat(0)),
            (CGSize(width: 375, height: 647), CGFloat(34)),
            (CGSize(width: 430, height: 760), CGFloat(0)),
            (CGSize(width: 430, height: 760), CGFloat(34))
        ] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                for count in [0, 1, AttachmentStaging.maxPerPick] {
                    let bridge = ComposerContextSheet.Bridge()
                    bridge.setInitialModelCard(ComposerModelCard(
                        name: "Opus 5.5", provider: "Anthropic", thinkingLabel: "High",
                        fastOn: false, yoloOn: false, contextSummary: "1M context", weeklySummary: "62% left",
                        headRaw: nil, profile: "default", offline: false,
                        efforts: ["low", "medium", "high"], effort: "high"))
                    var selection = PhotoSelection(remaining: AttachmentStaging.maxPerPick)
                    selection.reconcile((0..<count).map { "demo-\($0)" })
                    let rows = (0..<5).map { index in UIAction(title: "Demo action \(index)") { _ in } }
                    let host = UIHostingController(rootView: ComposerContextSheet.Content(
                        tiles: [], rows: rows, canAttach: true, compact: true, bridge: bridge, onPhoto: { _ in },
                        selection: selection, selectedProviders: (0..<count).map { _ in NSItemProvider() }))
                    bridge.controller = host
                    container.addChild(host)
                    container.view.addSubview(host.view)
                    host.didMove(toParent: container)
                    host.traitOverrides.preferredContentSizeCategory = category
                    host.additionalSafeAreaInsets.bottom = bottomInset
                    host.view.frame = CGRect(origin: .zero, size: size)
                    try await Task.sleep(for: .milliseconds(150))
                    host.view.layoutIfNeeded()

                    let scroll = try #require(descendant(UIScrollView.self, in: host.view))
                    let viewport = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: host.view)
                    let safeBottom = host.view.safeAreaLayoutGuide.layoutFrame.maxY
                    #expect(abs(host.view.bounds.width - size.width) < 1)
                    #expect(scroll.bounds.height > 100)
                    #expect(abs(bridge.fittedHeight - bridge.contentHeight - bridge.attachmentHeight) < 1)
                    #expect(count == 0 ? bridge.attachmentHeight == 0 : bridge.attachmentHeight >= 60)
                    #expect(abs(viewport.maxY + bridge.attachmentHeight - safeBottom) < 1,
                            "The accessory is anchored to the bottom safe area without another bottom inset")
                    #expect(viewport.maxY <= safeBottom - bridge.attachmentHeight + 1,
                            "The entire accessory, including its limit note, must be outside the content viewport")

                    scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top,
                        scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)), animated: false)
                    try await Task.sleep(for: .milliseconds(50))
                    let thinking = try #require(descendant(ThinkingBar.self, in: host.view))
                    let thinkingFrame = thinking.convert(thinking.bounds, to: host.view)
                    #expect(thinkingFrame.height > 0)
                    #expect(thinkingFrame.minY >= viewport.minY - 1)
                    #expect(thinkingFrame.maxY <= viewport.maxY + 1,
                            "Scrolling to the bottom reveals the full Thinking row above Attach")
                    host.willMove(toParent: nil)
                    host.view.removeFromSuperview()
                    host.removeFromParent()
                }
            }
        }
    }

    @MainActor @Test func compactPickerUsesBoundedOrderedPhotoSelection() {
        let config = ComposerRecentPhotosView.configuration(limit: 3)
        #expect(config.selectionLimit == 3)
        #expect(config.selection == .continuousAndOrdered)
        let compact = PHPickerMode.compact
        #expect(config.mode == compact)
        #expect(config.filter == .any(of: [.images, .videos]))
        #expect(config.preferredAssetRepresentationMode == .current)
    }
}
