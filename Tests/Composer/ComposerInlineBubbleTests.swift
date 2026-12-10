import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite("Composer · inline reply snippet and attachments inside the bubble", .serialized)
struct ComposerInlineBubbleTests {

    private func host(width: CGFloat = 402) -> (UIWindow, ComposerView, () -> Void) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 874))
        let composer = ComposerView(frame: .zero)
        let plus = ComposerPlusButton()
        composer.leadingAccessories = [plus]
        composer.micAvailable = true
        composer.talkAvailable = true
        window.addSubview(composer)
        window.isHidden = false
        let fit = {
            let h = composer.intrinsicContentSize.height
            composer.frame = CGRect(x: 0, y: window.bounds.height - h - 34, width: width, height: h)
            window.layoutIfNeeded()
            composer.layoutIfNeeded()
        }
        composer.onHeightChange = fit
        fit()
        return (window, composer, fit)
    }

    private func samplePhoto(id: String = "photo-1") -> DraftAttachment {
        DraftAttachment(id: id, kind: .image, name: "photo.jpg", localFile: "\(id)/photo.jpg",
                        byteSize: 120_000, pixelWidth: 800, pixelHeight: 600,
                        typeIdentifier: "public.jpeg", upload: .uploaded(path: "/tmp/\(id).jpg", folder: "uploads"),
                        refText: "@file:photo.jpg")
    }

    @Test func replySnippetLivesInsideTheBubbleAboveTextInCompactAndClassic() {
        let prior = ComposerStyle.debugOverride
        defer { ComposerStyle.debugOverride = prior }

        for style in [ComposerStyle.compact, .classic] {
            ComposerStyle.debugOverride = style
            let (window, composer, fit) = host()
            let baseHeight = composer.intrinsicContentSize.height
            let reply = ComposerInlineReplyView.replying(to: "Otto", excerpt: "Option A is faster and uses less memory.")
            composer.replyBanner = reply
            fit()

            let bubble = composer.fieldFrame
            let replyInComposer = reply.convert(reply.bounds, to: composer)
            let textInComposer = composer.textView.convert(composer.textView.bounds, to: composer)

            #expect(composer.intrinsicContentSize.height > baseHeight + 40)
            #expect(bubble.contains(replyInComposer), "reply snippet \(replyInComposer) must be inside bubble \(bubble) in \(style)")
            #expect(replyInComposer.maxY <= textInComposer.minY + 0.5, "reply snippet \(replyInComposer) sits above text \(textInComposer)")
            #expect(replyInComposer.maxY <= composer.primaryView.frame.minY + 0.5, "reply snippet clears primary button")

            composer.replyBanner = nil
            fit()
            #expect(abs(composer.intrinsicContentSize.height - baseHeight) < 0.5, "clearing reply restores resting height")
            withExtendedLifetime(window) {}
        }
    }

    @Test func imageTrayLivesInsideTheBubbleAndStacksUnderReplySnippet() {
        let prior = ComposerStyle.debugOverride
        defer { ComposerStyle.debugOverride = prior }
        ComposerStyle.debugOverride = .compact

        let (window, composer, fit) = host()
        let baseHeight = composer.intrinsicContentSize.height
        let tray = AttachmentTrayView()
        composer.topAccessory = tray
        tray.update([samplePhoto(id: "p1"), samplePhoto(id: "p2")], staging: nil, animated: false)
        composer.attachmentCount = 2
        composer.topAccessoryHeight = AttachmentTrayView.height
        fit()

        let bubble = composer.fieldFrame
        let trayInComposer = tray.convert(tray.bounds, to: composer)
        let textInComposer = composer.textView.convert(composer.textView.bounds, to: composer)

        #expect(bubble.contains(trayInComposer), "image tray \(trayInComposer) must be inside bubble \(bubble)")
        #expect(trayInComposer.maxY <= textInComposer.minY + 0.5, "image tray sits above text")

        // Now add a reply snippet too: reply on top, images underneath, text at bottom — all inside the same bubble.
        let reply = ComposerInlineReplyView.replying(to: "Otto", excerpt: "Can you inspect this layout?")
        composer.replyBanner = reply
        fit()

        let combinedBubble = composer.fieldFrame
        let replyRect = reply.convert(reply.bounds, to: composer)
        let trayRect = tray.convert(tray.bounds, to: composer)
        let textRect = composer.textView.convert(composer.textView.bounds, to: composer)

        #expect(combinedBubble.contains(replyRect), "reply inside combined bubble")
        #expect(combinedBubble.contains(trayRect), "tray inside combined bubble")
        #expect(replyRect.maxY < trayRect.minY, "reply sits cleanly above image tray")
        #expect(trayRect.maxY <= textRect.minY + 0.5, "image tray sits cleanly above text")

        // Clearing both returns to the resting single-line bubble.
        composer.replyBanner = nil
        tray.update([], staging: nil, animated: false)
        composer.attachmentCount = 0
        composer.topAccessoryHeight = 0
        fit()
        #expect(abs(composer.intrinsicContentSize.height - baseHeight) < 0.5)
        withExtendedLifetime(window) {}
    }

    @Test func replyAndImagesLiveInsideDesktopBoxWhenOneBoxEnabled() {
        let desktop = ThemeResolver.resolve(ThemeState(skinID: "midnight", desktopLook: true, highContrast: false,
                                                       uiScalePercent: 100, desktopComposer: .box))
        ThemeTable.$testSet.withValue(desktop) {
            let (window, composer, fit) = host()
            let tray = AttachmentTrayView()
            composer.topAccessory = tray
            tray.update([samplePhoto()], staging: nil, animated: false)
            composer.attachmentCount = 1
            composer.topAccessoryHeight = AttachmentTrayView.height
            let reply = ComposerInlineReplyView.replying(to: "Ivy", excerpt: "Ship it after checking dark mode.")
            composer.replyBanner = reply
            fit()

            guard let box = composer.macBoxFrame else {
                Issue.record("expected desktopBox frame in oneBox mode")
                return
            }
            let replyRect = reply.convert(reply.bounds, to: composer)
            let trayRect = tray.convert(tray.bounds, to: composer)
            #expect(box.contains(replyRect), "reply \(replyRect) inside desktop box \(box)")
            #expect(box.contains(trayRect), "tray \(trayRect) inside desktop box \(box)")
            #expect(replyRect.maxY < trayRect.minY)
            withExtendedLifetime(window) {}
        }
    }
}
