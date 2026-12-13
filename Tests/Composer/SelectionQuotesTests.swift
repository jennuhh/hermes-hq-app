import Testing
import UIKit
@testable import HermesHQNative

struct SelectionQuotesTests {
    @MainActor @Test func shownBarUsesTheHouseButtonStyleAndPreservesTouchPressFeedback() throws {
        let (window, screen) = try hostedScreen()
        defer { window.isHidden = true }
        SelectionQuoteBar.show(fragment: "Demo quote", lines: [CGRect(x: 300, y: 200, width: 100, height: 20)], in: screen)
        let bar = try #require(SelectionQuoteBar.current)
        defer { bar.dismiss() }
        let quote = try #require(find("selection.quote", in: bar) as? UIButton)
        #expect(bar.superview === screen.view)
        #expect(!bar.isHidden && !quote.isHidden)
        #expect(quote.preferredBehavioralStyle == .pad)
        #expect(!(bar.gestureRecognizers ?? []).contains { $0 is UIHoverGestureRecognizer })
        quote.isHighlighted = true
        quote.configurationUpdateHandler?(quote)
        #expect(abs(quote.alpha - PointerEffects.dim(true, to: 0.7)) < 0.001)
        #expect(quote.transform == (DeviceWord.isMac ? .identity : CGAffineTransform(scaleX: 0.96, y: 0.96)))
        quote.isHighlighted = false
        quote.configurationUpdateHandler?(quote)
        #expect(quote.alpha == 1 && quote.transform == .identity)
    }

    #if DEBUG && targetEnvironment(macCatalyst)
    /// Same house-hover probe as PointerOutlineTests, after the production show path, not a bar-specific action seam.
    @MainActor @Test func shownQuoteRegistersHouseHoverSurfaceAndDeepensItsFillOnPress() throws {
        let (window, screen) = try hostedScreen()
        defer { window.isHidden = true }
        // Scan before showing the floating bar, as navigation does. No scan or scout may be needed afterward.
        PointerEffects.install(in: screen)
        SelectionQuoteBar.show(fragment: "Demo quote", lines: [CGRect(x: 300, y: 200, width: 100, height: 20)], in: screen)
        let bar = try #require(SelectionQuoteBar.current)
        defer { bar.dismiss() }
        let quote = try #require(find("selection.quote", in: bar) as? UIButton)
        let installed = MacHover.debugHoverReport(quote, in: bar)
        #expect(installed.hasPrefix("shape rounded(11.0)"))
        #expect((quote.gestureRecognizers ?? []).contains { $0 is UIHoverGestureRecognizer })
        // A later scout must not replace the explicit rounded surface with a generic button shape.
        PointerEffects.button(quote, discovered: true)
        #expect(MacHover.debugHoverReport(quote, in: bar) == installed)
        for style in [UIUserInterfaceStyle.light, .dark] {
            bar.overrideUserInterfaceStyle = style
            MacHover.debugHoverSurface(quote)
            let fill = try #require(quote.subviews.first { $0.backgroundColor == MacHover.rowFill })
            #expect(fill.frame == quote.bounds && fill.layer.cornerRadius == 11 && fill.alpha == 1)
            #expect(!fill.isUserInteractionEnabled)
            quote.isHighlighted = true
            quote.configurationUpdateHandler?(quote)
            #expect(fill.backgroundColor == MacHover.rowPressFill)
            #expect(quote.alpha == 1 && quote.transform == .identity)
            quote.isHighlighted = false
            #expect(fill.backgroundColor == MacHover.rowFill)
            UIView.performWithoutAnimation { MacHover.debugHoverSurface(quote, false) }
            #expect(fill.alpha == 0)
        }
        MacHover.debugHoverSurface(bar.field)
        let host = try #require(find("selection.field-highlight", in: bar))
        let fieldFill = try #require(host.subviews.first { $0.backgroundColor == MacHover.rowFill })
        #expect(fieldFill.frame == host.bounds && fieldFill.layer.cornerRadius == 11 && fieldFill.alpha == 1)
    }
    #endif

    @MainActor private func hostedScreen() throws -> (UIWindow, ChatViewController) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 800)
        let screen = ChatViewController(session: SpyChatSession())
        window.rootViewController = screen
        window.makeKeyAndVisible()
        screen.view.layoutIfNeeded()
        return (window, screen)
    }

    @MainActor private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        return view.subviews.lazy.compactMap { find(id, in: $0) }.first
    }

    @MainActor @Test func inlineSendUsesTheComposersPrimaryComponentAndDisabledState() throws {
        let bar = SelectionQuoteBar()
        func findSend(in view: UIView) -> PrimaryButton? {
            if let button = view as? PrimaryButton { return button }
            return view.subviews.lazy.compactMap { findSend(in: $0) }.first
        }
        let button = try #require(findSend(in: bar))
        let composer = ComposerView(frame: .zero)
        #expect(composer.primaryView is PrimaryButton)
        for text in ["reply", "  \n ", "another reply"] {
            bar.field.text = text
            bar.layoutContents(size: CGSize(width: 380, height: 34))
            let enabled = !SelectionQuotes.trim(text).isEmpty
            #expect(button.kind == (enabled ? .send : .disabled))
            #expect(button.isEnabled == enabled)
            #expect(button.accessibilityIdentifier == "selection.send")
        }
    }
    @MainActor @Test func floatingBarBacksGlassInBothAppearances() {
        let bar = SelectionQuoteBar(frame: .zero)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let backing = bar.backgroundColor?.resolvedColor(with: traits)
            #expect(backing?.cgColor.alpha == 1)
            #expect(backing == ChatPalette.page.resolvedColor(with: traits))
        }
        #expect(bar.subviews.contains { ($0 as? UIVisualEffectView)?.effect is UIGlassEffect })
        // Both the glass rim and the backing use half the 34-point minimum height.
        #expect(bar.layer.cornerRadius == 17)
        #expect(bar.layer.cornerCurve == .continuous)
        #expect(!bar.clipsToBounds)
        #expect(bar.layer.shadowOpacity > 0)
        #expect(bar.layer.shadowRadius == 8)
    }
    @Test func appendsWithExactlyTheRequiredSeparator() {
        for (draft, expected) in [("", "> quote\n\n"), ("text", "text\n\n> quote\n\n"),
                                  ("text\n", "text\n\n> quote\n\n"),
                                  ("text\n\n", "text\n\n> quote\n\n"),
                                  ("text\n\n\n", "text\n\n\n> quote\n\n")] {
            #expect(SelectionQuotes.appending(" quote ", to: draft) == expected)
        }
        #expect(SelectionQuotes.appending(" ", to: "draft") == "draft")
    }
    @Test func wideQuotedDraftFitsTwoBlocksWithoutChangingOtherDrafts() {
        #expect(SelectionQuotes.lineLimit(draft: "Text\n\n> quote", wide: true, normal: 6) == 10)
        #expect(SelectionQuotes.lineLimit(draft: "Text\n\n> quote", wide: false, normal: 6) == 6)
        #expect(SelectionQuotes.lineLimit(draft: "a > b", wide: true, normal: 6) == 6)
        #expect(SelectionQuotes.lineLimit(draft: "plain", wide: true, normal: 6) == 6)
    }
    @Test func multilineAndBlankLines() {
        #expect(SelectionQuotes.markdown(" first\r\n\r\nlast ") == "> first\n>\n> last")
    }
    @Test func handoffCompositionPreservesBothDraftsExactly() {
        #expect(SelectionQuotes.appending("first\n\nlast", to: "Existing", comment: "  inline\ntext  ")
                == "Existing\n\n> first\n>\n> last\n\n  inline\ntext  ")
    }
    @MainActor @Test func quotesAppendBetweenCommentsAndRepeat() {
        let composer = ComposerView(frame: .zero)
        composer.text = "Before"
        composer.addSelectionQuote("first", focus: false)
        composer.text += "Between"
        composer.addSelectionQuote("first", focus: false)
        #expect(composer.text == "Before\n\n> first\n\nBetween\n\n> first\n\n")
        #expect(composer.textView.selectedRange.location == (composer.text as NSString).length)
        composer.text += "After"
        var messages: [String] = []
        composer.onSend = { messages.append($0) }
        composer.submit()
        #expect(messages == ["Before\n\n> first\n\nBetween\n\n> first\n\nAfter"])
        #expect(composer.text.isEmpty)
    }
    @MainActor @Test func restoredDraftAppendsRatherThanDeduplicates() {
        let composer = ComposerView(frame: .zero)
        composer.text = "> first\n\ncomment"
        composer.addSelectionQuote("first", focus: false)
        #expect(composer.text == "> first\n\ncomment\n\n> first\n\n")
    }
    @MainActor @Test func stagedReplyDoesNotSendAndNotifiesDraftPersistence() {
        let composer = ComposerView(frame: .zero)
        composer.text = "Existing"
        var saved: [String] = []
        var sends = 0
        composer.onTextChange = { saved.append($0) }
        composer.onSend = { _ in sends += 1 }
        composer.stageSelectionReply("quote", comment: "Inline")
        #expect(saved.last == "Existing\n\n> quote\n\nInline")
        #expect(sends == 0)
        #expect(composer.textView.selectedRange.location == (composer.text as NSString).length)
    }
    @MainActor @Test func attachmentHandoffUsesNormalProviderPipelineOnce() {
        let inline = ComposerTextView()
        let composer = ComposerView(frame: .zero)
        composer.text = "Before"
        inline.text = "Inline comment"
        var handoffs = 0
        var images = 0
        let target = composer.textView as! ComposerTextView
        target.onPasteImages = { images += $0.count }
        inline.onAttachmentHandoff = {
            handoffs += 1
            composer.stageSelectionReply("quote", comment: inline.text)
            return target
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in UIColor.blue.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        inline.paste(itemProviders: [NSItemProvider(object: image)])
        #expect(handoffs == 1 && images == 1)
        #expect(composer.text == "Before\n\n> quote\n\nInline comment")
        #expect(composer.textView.selectedRange.location == (composer.text as NSString).length)
    }
    @MainActor @Test func fileHandoffAndPlainTextStaysInline() {
        let inline = ComposerTextView(), target = ComposerTextView()
        var handoffs = 0, files = 0
        inline.onAttachmentHandoff = { handoffs += 1; return target }
        target.onPasteFiles = { files += $0.count }
        inline.paste(itemProviders: [NSItemProvider(object: "plain text" as NSString)])
        #expect(handoffs == 0)
        let file = NSItemProvider(contentsOf: URL(fileURLWithPath: "/tmp/demo.txt"))
        // A declared file URL exercises routing without reading an actual user's file.
        let provider = file ?? NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: "public.file-url", visibility: .all) { completion in
            completion(Data("file:///tmp/demo.txt".utf8), nil); return nil
        }
        inline.paste(itemProviders: [provider])
        #expect(handoffs == 1 && files == 1)
    }
    @MainActor @Test func replyKeyboardUsesComposersQueuePreference() {
        let composer = ComposerView(frame: .zero)
        var decisions: [Bool] = []
        composer.onSend = { _ in decisions.append(composer.sendsToQueue) }
        composer.replyToSelection("first", comment: "reply", command: false)
        composer.replyToSelection("second", comment: "reply", command: true)
        #expect(decisions == [SendWhileBusy.queues(command: false, chosen: SendWhileBusy.chosen),
                              SendWhileBusy.queues(command: true, chosen: SendWhileBusy.chosen)])
        composer.onSend = nil
    }
    @MainActor @Test func replyKeepsTheExistingDraftBeforeNewQuotes() {
        let composer = ComposerView(frame: .zero)
        composer.text = "existing"
        composer.addSelectionQuote("first", focus: false)
        var message = ""
        composer.onSend = { message = $0 }
        composer.replyToSelection("second", comment: "comment")
        #expect(message == "existing\n\n> first\n\n> second\n\ncomment")
    }
    @MainActor @Test func blockedReplyPreservesDraft() {
        let composer = ComposerView(frame: .zero)
        composer.text = "draft"
        composer.isEnabled = false
        composer.replyToSelection("fragment", comment: "comment")
        #expect(composer.text == "draft")
    }
    @MainActor @Test func editedQuotesUseNormalHardwareReturnSend() throws {
        let composer = ComposerView(frame: .zero)
        composer.addSelectionQuote("original", focus: false)
        composer.text = "> edited\n\nreply"
        var messages: [String] = []
        composer.onSend = { messages.append($0) }
        let field = try #require(composer.textView as? ComposerTextView)
        field.onHardwareReturn?(false)
        #expect(messages == ["> edited\n\nreply"])
        #expect(composer.text.isEmpty)
        composer.addSelectionQuote("removed", focus: false)
        composer.text = ""
        field.onHardwareReturn?(false)
        #expect(messages.count == 1, "Deleted Markdown must not survive as hidden quote state")
    }
    @MainActor @Test func outgoingBubbleRendersInterleavedAndTrailingQuotes() {
        let text = "Before\n\n> first\n\nBetween a > b\n\n> second\n> line\n\nAfter\n\n> last"
        #expect(UserMarkdown.hasMarkup(text))
        #expect(!UserMarkdown.hasMarkup("a > b"))
        let rendered = MarkdownRenderer.renderUser(text, style: ChatStyleCache.shared.style(for: .large))
        let sequence = rendered.blocks.map { block -> String in
            switch block {
            case .quote(let words, _): return "quote:" + words.string
            case .text(let words): return "text:" + words.string
            default: return "unexpected"
            }
        }
        #expect(sequence == ["text:Before", "quote:first", "text:Between a > b", "quote:second\u{2028}line", "text:After", "quote:last"])
    }
    @Test func quotedMarkersAndFencedCodeStayLiteral() {
        let source = "Before\n\n> # literal\n\n```\n> code\n```"
        #expect(UserMarkdown.escapeBlocks(source) == "Before\n\n> \\# literal\n\n```\n> code\n```")
    }
    @MainActor @Test func quoteButtonFitsBesideTheInlineField() throws {
        let bar = SelectionQuoteBar()
        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { child in (child as? UIButton).map { [$0] } ?? buttons(in: child) }
        }
        let quote = try #require(buttons(in: bar).first { $0.configuration?.title == "Quote" })
        let fitted = quote.sizeThatFits(CGSize(width: 1000, height: 1000))
        #expect(fitted.width <= 92)
        #expect(fitted.height <= 28, "Quote fits inside the compact 34-point bar's 3-point insets")
        #expect(quote.configuration?.titleLineBreakMode == .byClipping)
    }
    @Test func aboveSelectionCenteredOnSelectedGlyphs() throws {
        let selection = CGRect(x: 350, y: 200, width: 120, height: 24)
        let origin = try #require(SelectionQuotePlacement.origin(selection: selection,
            container: CGRect(x: 16, y: 80, width: 768, height: 600), bar: CGSize(width: 300, height: 34)))
        #expect(origin == CGPoint(x: 260, y: 158))
        #expect(origin.x + 150 == selection.midX)
        #expect(origin.y + 34 < selection.minY)
    }
    @Test func multilineCentersOnFirstLineAboveAndLastLineBelow() throws {
        let lines = [CGRect(x: 400, y: 200, width: 80, height: 24),
                     CGRect(x: 180, y: 224, width: 420, height: 24),
                     CGRect(x: 180, y: 248, width: 40, height: 24)]
        let selection = lines.reduce(CGRect.null) { $0.union($1) }
        let bar = CGSize(width: 300, height: 34)
        let above = try #require(SelectionQuotePlacement.origin(selection: selection, lines: lines,
            container: CGRect(x: 16, y: 80, width: 768, height: 600), bar: bar))
        #expect(above.x + bar.width / 2 == lines[0].midX)
        #expect(above.y == selection.minY - 8 - bar.height)
        let below = try #require(SelectionQuotePlacement.origin(selection: selection, lines: Array(lines.reversed()),
            container: CGRect(x: 16, y: 180, width: 768, height: 600), bar: bar))
        #expect(below.x + bar.width / 2 == lines[2].midX)
        #expect(below.y == selection.maxY + 8)
    }
    @Test func flipsBelowHeaderAndMultilineSelection() throws {
        let selection = CGRect(x: 120, y: 90, width: 280, height: 72)
        let origin = try #require(SelectionQuotePlacement.origin(selection: selection,
            container: CGRect(x: 16, y: 80, width: 768, height: 600), bar: CGSize(width: 300, height: 34)))
        #expect(origin.y == 170)
        #expect(origin.y > selection.maxY)
    }
    @Test func clampsBothHorizontalEdgesAndHonorsContainerOrigin() throws {
        let container = CGRect(x: 100, y: 80, width: 500, height: 600)
        for (center, expectedX) in [(110.0, 100.0), (590.0, 300.0), (350.0, 200.0)] {
            let origin = try #require(SelectionQuotePlacement.origin(selection: CGRect(x: center - 10, y: 200, width: 20, height: 20),
                container: container, bar: CGSize(width: 300, height: 34)))
            #expect(abs(origin.x - CGFloat(expectedX)) < 0.01)
            #expect(container.contains(CGRect(origin: origin, size: CGSize(width: 300, height: 34))))
        }
    }
    @Test func expandedBarFlipsRatherThanCoveringSelection() throws {
        let selection = CGRect(x: 200, y: 160, width: 100, height: 48)
        let container = CGRect(x: 16, y: 80, width: 768, height: 500)
        let origin = try #require(SelectionQuotePlacement.origin(selection: selection,
            container: container, bar: CGSize(width: 380, height: 90)))
        #expect(origin.y == selection.maxY + 8)
    }
    @Test func impossiblePlacementDoesNotCoverSelectedText() {
        let container = CGRect(x: 16, y: 80, width: 300, height: 200)
        #expect(SelectionQuotePlacement.origin(selection: container, container: container,
            bar: CGSize(width: 300, height: 34)) == nil)
        #expect(SelectionQuotePlacement.origin(selection: .zero, container: container,
            bar: CGSize(width: 301, height: 34)) == nil)
    }
    @MainActor @Test func singleLineCentersAndMultilineKeepsTopInsetAndBottomSend() throws {
        let bar = SelectionQuoteBar()
        func find(_ id: String, in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == id { return view }
            return view.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        bar.field.text = "One line"
        bar.layoutContents(size: CGSize(width: 380, height: 34))
        let send = try #require(find("selection.send", in: bar))
        let line = ceil(try #require(bar.field.font).lineHeight)
        #expect(abs(bar.field.textContainerInset.top + line / 2 - 17) < 0.1)
        #expect(send.frame.midY == 17)
        #expect(!send.isHidden)
        bar.field.text = "First line\nSecond line\nThird line"
        bar.layoutContents(size: CGSize(width: 380, height: 72))
        #expect(bar.field.textContainerInset.top == 7)
        #expect(bar.field.textContainerInset.bottom == 7)
        #expect(send.frame.maxY == 69)
        #expect(send.frame.minX > bar.field.frame.maxX)
        bar.field.text = ""
        bar.layoutContents(size: CGSize(width: 300, height: 34))
        let quote = try #require(find("selection.quote", in: bar))
        #expect(quote.frame.minX > bar.field.frame.maxX + 7)
        #expect(quote.frame.maxY <= 34)
        #expect(send.isHidden && !quote.isHidden)
    }
    @Test func sameReturnPolicyAsComposer() {
        #expect(ReturnKey.decide(hardware: true, shift: false, option: false, marked: false, empty: false) == .send)
        #expect(ReturnKey.decide(hardware: true, shift: true, option: false, marked: false, empty: false) == .newline)
        #expect(ReturnKey.decide(hardware: true, shift: false, option: true, marked: false, empty: false) == .newline)
        #expect(ReturnKey.decide(hardware: true, shift: false, option: false, marked: true, empty: false) == .pass)
        #expect(ReturnKey.decide(hardware: false, shift: false, option: false, marked: false, empty: false) == .pass)
    }
}
