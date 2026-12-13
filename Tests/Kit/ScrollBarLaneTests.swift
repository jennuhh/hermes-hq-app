import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

/// Scroll bars are hidden globally (`ScrollBarHider.install()`), so scroll views keep indicators hidden while
/// preserving scrolling overflow and reserving zero scrollbar gutter.
@MainActor @Suite struct ScrollBarLaneTests {
    let style = ChatStyle.make(category: .large)

    @Test func scrollBarsStayHiddenGlobally() throws {
        ScrollBarHider.install()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for height in [CGFloat(30), 120] {
            let scroll = UIScrollView(frame: CGRect(x: 20, y: 100, width: 300, height: height))
            scroll.contentSize = CGSize(width: 900, height: height * 4)
            window.rootViewController?.view.addSubview(scroll)
            scroll.showsHorizontalScrollIndicator = true
            scroll.showsVerticalScrollIndicator = true
            scroll.layoutIfNeeded()
            scroll.flashScrollIndicators()
            scroll.layoutIfNeeded()
            #expect(!scroll.showsHorizontalScrollIndicator)
            #expect(!scroll.showsVerticalScrollIndicator)
            #expect(ScrollBarLane.height == 0)
            scroll.removeFromSuperview()
        }
    }

    /// `UICollectionView` overrides `didMoveToWindow` without calling `UIScrollView.didMoveToWindow`, so primary
    /// list pages (Bots, Sessions, Jobs, Tasks, Artifacts, More) and SwiftUI `List`/`ScrollView` must hide
    /// indicators from init and after window attachment without anyone explicitly touching the setter.
    @Test func collectionTableTextAndSwiftUIScrollViewsHideBarsWithoutExplicitSetter() throws {
        ScrollBarHider.install()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 400, height: 800),
                                          collectionViewLayout: UICollectionViewFlowLayout())
        let table = UITableView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), style: .insetGrouped)
        let text = UITextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let views: [UIScrollView] = [collection, table, text]
        for view in views {
            #expect(!view.showsVerticalScrollIndicator)
            #expect(!view.showsHorizontalScrollIndicator)
            root.view.addSubview(view)
            view.layoutIfNeeded()
            #expect(!view.showsVerticalScrollIndicator)
            #expect(!view.showsHorizontalScrollIndicator)
            view.removeFromSuperview()
        }

        let host = UIHostingController(rootView: List(0..<30, id: \.self) { Text("Row \($0)") })
        host.view.frame = window.bounds
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        host.view.layoutIfNeeded()
        var foundScroll = false
        func check(_ view: UIView) {
            if let sv = view as? UIScrollView {
                foundScroll = true
                #expect(!sv.showsVerticalScrollIndicator)
                #expect(!sv.showsHorizontalScrollIndicator)
            }
            for child in view.subviews { check(child) }
        }
        check(host.view)
        #expect(foundScroll)
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
    }

    @Test func webPageThemesHideScrollBars() {
        let traits = UITraitCollection(userInterfaceStyle: .dark)
        let htmlCSS = HTMLPageSheet.preludeCSS(traits)
        let pluginCSS = PluginPageTheme.css(traits)
        #expect(htmlCSS.contains("scrollbar-width:none"))
        #expect(htmlCSS.contains("::-webkit-scrollbar"))
        #expect(pluginCSS.contains("scrollbar-width:none"))
        #expect(pluginCSS.contains("::-webkit-scrollbar"))
    }

    /// A code line wider than the card still scrolls sideways and keeps symmetric vertical padding with no empty
    /// scrollbar lane under the last line.
    @Test func wideCodeScrollsWithoutScrollbarLane() throws {
        let wide = String(repeating: "let value = compute(alpha, beta, gamma) ", count: 6)
        let cases: [(String, Bool)] = [
            ("```swift\n\(wide)\nlet b = 2\nlet c = 3\n```", true),
            ("```\n\(wide)\n```", true),
            ("```swift\nlet a = 1\nlet b = 2\nlet c = 3\n```", false),
        ]
        for (index, (text, shouldScroll)) in cases.enumerated() {
            let row = ChatRow(id: "m\(index)|b0", messageId: "m\(index)", scope: "s", fingerprint: index,
                              kind: .bubble(BubbleRow(mine: false, text: text, markdown: true, partIndex: 0, joinsAbove: false,
                                                      joinsBelow: false, tail: false, time: nil, pending: false, streaming: false,
                                                      speaker: nil)),
                              gapAbove: 0, variant: 0)
            guard case .bubble(let b) = TextLayout.make(row, width: 402, style: style).content else {
                Issue.record("not a bubble"); continue
            }
            let placed = try #require(b.blocks.first { if case .code = $0.block { return true } else { return false } })
            let firstTop = placed.pieces.map(\.frame.minY).min() ?? 0
            let lastLine = placed.pieces.map(\.frame.maxY).max() ?? 0
            if index == 1 {
                // Compact 1-line code centres vertically inside its min-height box with no bottom scrollbar lane.
                let bottomPad = placed.textFrame.height - lastLine
                #expect(abs(firstTop - bottomPad) <= 1.0, "case 1 centred: top \(firstTop) vs bottom \(bottomPad)")
            } else {
                let below = placed.contentHeight - lastLine
                #expect(abs(below - ChatMetrics.codePadV) < 0.5, "case \(index): \(below) pt under the last line, wants \(ChatMetrics.codePadV)")
            }
            #expect((placed.contentWidth > placed.textFrame.width + 0.5) == shouldScroll, "case \(index) scrolls")
        }
    }
}

/// [mac] The up-and-down lane (owner 2026-11-22): the iPhone's and iPad's 3 pt bar floats over the page's margin, so
/// their lists keep their width; a soft card's edges are where they were.
@MainActor @Suite struct ScrollBarListLaneTests {
    @Test func noLaneOffTheMac() {
        #expect(ScrollBarLane.listTrailing == 0)
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44)), subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        BackdropCards.card(section, on: true)
        #expect(section.contentInsets.trailing == BackdropCards.side)
        #expect(section.decorationItems.first?.contentInsets.trailing == BackdropCards.side)
    }
}
