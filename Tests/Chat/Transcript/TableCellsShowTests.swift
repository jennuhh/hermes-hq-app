import Testing
import UIKit
@testable import HermesHQNative

/// Owner 2026-11-17: a table in a reply showed its header band and row lines with no words in them,
/// and its Expand page showed every cell. A bubble reused from a reply taller than the screen kept that reply's
/// visible area, and the table's cells (the only text drawn in many pieces) were culled against it.
@Suite("A table's cells show in a reused bubble")
@MainActor
struct TableCellsShowTests {
    private let style = ChatStyleCache.shared.style(for: .large)
    private let width: CGFloat = 600

    private func row(_ id: String, _ markdown: String) -> (ChatRow, RowLayout) {
        var bubble = BubbleRow(mine: false, text: markdown, markdown: true, partIndex: 0, joinsAbove: false, joinsBelow: false,
                               tail: true, time: nil, pending: false, streaming: false, speaker: "Ivy", expanded: true)
        bubble.senderInset = false
        let row = ChatRow(id: "\(id)|b0", messageId: id, scope: "", fingerprint: 1, kind: .bubble(bubble), gapAbove: 0, variant: 0)
        return (row, TextLayout.make(row, width: width, style: style))
    }

    private func blockViews(_ view: UIView) -> [BlockView] {
        view.subviews.flatMap { ($0 as? BlockView).map { [$0] } ?? blockViews($0) }
    }

    /// The tall reply read at its start, then at its end (the chat's table is upside down, as in the app).
    @Test(arguments: [false, true])
    func aTablesCellsDrawAfterTheBubbleHeldATallerReply(readAtFoot: Bool) throws {
        let table = UITableView(frame: CGRect(x: 0, y: 0, width: width, height: 800))
        table.transform = CGAffineTransform(scaleX: 1, y: -1)
        let cell = ChatBubbleCell(style: .default, reuseIdentifier: nil)
        table.addSubview(cell)

        // A reply taller than the screen, its second block a long table (many pieces, so it draws only near the screen).
        let long = "| Day | Spent |\n|---|---:|\n" + (1...300).map { "| Day \($0) | $\($0 * 7) |" }.joined(separator: "\n")
        let (tall, tallLayout) = row("tall", "Intro.\n\n" + long)
        #expect(tallLayout.height > 3 * table.bounds.height)
        let y = readAtFoot ? 0 : table.bounds.height - tallLayout.height
        cell.frame = CGRect(x: 0, y: y, width: width, height: tallLayout.height)
        cell.contentView.frame = cell.bounds
        cell.configure(tall, layout: tallLayout)
        cell.layoutIfNeeded()
        cell.updateWindowRect(in: table)   // what scrolling does for a cell taller than the screen
        let longTable = try #require(blockViews(cell).first { !$0.isHidden && $0.pieceTexts.count > 100 })
        #expect(longTable.drawnPieces.count < longTable.pieceTexts.count, "the long table draws only near the screen")

        // The same cell, reused for a short reply with a table (no window update: it fits the screen).
        let finance = """
        **Here is the summary.** The figures below are rounded.

        | Item | Amount |
        |---|---:|
        | Rent | $1,000 |
        | Groceries | $400 |
        | Transit | $120 |
        | Insurance | $90 |
        | Utilities | $150 |
        | Gym | $40 |
        | **Total** | **$1,800** |

        That's all of it.
        """
        let (short, shortLayout) = row("short", finance)
        #expect(shortLayout.height < table.bounds.height)
        cell.prepareForReuse()
        cell.frame = CGRect(x: 0, y: 0, width: width, height: shortLayout.height)
        cell.contentView.frame = cell.bounds
        cell.configure(short, layout: shortLayout)
        cell.layoutIfNeeded()

        let tableBlock = try #require(blockViews(cell).first { !$0.isHidden && $0.pieceTexts.count == 16 }, "the table's block")
        #expect(tableBlock.drawnPieces.count == 16, "every cell of the table is drawn (8 rows × 2 columns)")
        let words = tableBlock.drawnPieces.compactMap { $0.textKit?.text.string }
        #expect(words.contains("Rent"))
    }

    @Test func findInWideCodeRevealsTheMatchAndOnlyTheSameChatKeepsItsOffset() throws {
        let code = "first " + String(repeating: "column ", count: 24) + "target"
        let text = NSAttributedString(string: code, attributes: [.font: style.code])
        let size = TextKitLayout(text, width: nil).size
        let viewport = CGRect(x: 0, y: 0, width: 110, height: size.height)
        let placed = PlacedBlock(block: .code(label: nil, code: code, text: text, lineCount: 1),
                                 frame: viewport, textFrame: viewport, contentWidth: size.width, contentHeight: size.height,
                                 layoutWidth: nil, pieces: [TextPiece(text: text, frame: CGRect(origin: .zero, size: size))])
        let view = BlockView()
        view.configure(placed, mine: false, rowID: "m1", scope: "chat-A")
        let scroll = try #require(view.subviews.compactMap { $0 as? UIScrollView }.first)
        #expect(view.setFind("target", current: 0) == 1)
        let match = try #require(view.currentFindRect())
        let offset = scroll.contentOffset.x
        #expect(offset > 0 && match.minX >= viewport.minX && match.maxX <= viewport.maxX + 1)
        view.configure(placed, mine: false, rowID: "m1", scope: "chat-A")
        #expect(scroll.contentOffset.x == offset)
        view.configure(placed, mine: false, rowID: "m1", scope: "chat-B")
        #expect(scroll.contentOffset.x == 0)
    }

    #if !targetEnvironment(macCatalyst)
    @Test func collapsedCodeDisplaysItsRemainingLinesOnTheTouchTarget() throws {
        let lines = (1...36).map { "print(\($0))" }.joined(separator: "\n")
        let (_, layout) = row("many-lines", "```swift\n" + lines + "\n```")
        guard case .bubble(let bubble) = layout.content else {
            Issue.record("Expected a code bubble")
            return
        }
        var block = try #require(bubble.blocks.first { $0.codeOpen == false })
        let view = BlockView()
        view.configure(block, mine: false)
        let button = try #require(view.subviews.compactMap { $0 as? UIButton }.first { $0.configuration?.title != nil })
        let caption = try #require(button.configuration?.title)
        let count = try #require(Int(caption.components(separatedBy: " ").first ?? ""))
        #expect((1..<36).contains(count))
        #expect(caption == "\(count) more lines")
        #expect(button.accessibilityLabel == "Show " + caption)
        #expect(button.frame.width > 44 && view.bounds.contains(button.frame))
        block.codeOpen = true
        view.configure(block, mine: false)
        #expect(button.configuration?.title == nil && button.accessibilityLabel == "Show Less Code")
    }
    #endif
}
