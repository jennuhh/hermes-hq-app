import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite struct MoreLauncherTests {
    private func row(_ id: String) -> MoreRow {
        MoreRow(id: id, title: id, symbol: "folder.fill", image: nil, tile: .systemBlue) { nil }
    }

    @Test func layoutUsesOnlyTheAvailableWorkAndFileRows() {
        let tools = [row("files"), row("review"), row("terminal")]
        func style(_ group: String, _ rows: [MoreRow], grid: Bool = true) -> MoreLauncher.Section {
            MoreLauncher.presentation(id: group, rows: rows, grid: grid, compactAccount: false)
        }
        #expect(style("files", tools) == .tools(3))
        #expect(style("files", tools, grid: false) == .list)
        #expect(style("workspace", [row("tasks")]) == .tools(1))
        #expect(style("bots", tools) == .list)
        var disabled = row("terminal")
        disabled.dimmed = true
        #expect(style("files", [disabled]) == .list)
        #expect(MoreLauncher.Section.tools(3).wideRow(2))
        #expect(!MoreLauncher.Section.tools(3).wideRow(0))
        #expect(!MoreLauncher.Section.tools(2).wideRow(1))
    }

    @Test func preserveAccountWarningsAndAdditionalRows() {
        let gateway = row("gateway")
        var settings = row("settings")
        func layout(_ rows: [MoreRow]) -> MoreLauncher.Section {
            MoreLauncher.presentation(id: "account", rows: rows, grid: true, compactAccount: true)
        }
        #expect(layout([gateway, settings]) == .account)
        #expect(layout([gateway, settings, row("announcement")]) == .list)
        settings.badge = { (2, "2 warnings") }
        #expect(layout([gateway, settings]) == .list)
    }

    @Test(arguments: [320, 375, 402, 440])
    func pairsFitOnScreenAndAnOddLastToolSpansBothColumns(width: Int) throws {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            MoreLauncher.layout(.tools(3), width: environment.container.effectiveContentSize.width)
        }
        let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: width, height: 600), collectionViewLayout: layout)
        let cell = UICollectionView.CellRegistration<MoreToolCell, Int> { _, _, _ in }
        let header = UICollectionView.SupplementaryRegistration<MoreToolsHeader>(elementKind: MoreToolsHeader.kind) { _, _, _ in }
        let source = UICollectionViewDiffableDataSource<Int, Int>(collectionView: view) { collection, path, id in
            collection.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
        source.supplementaryViewProvider = { collection, _, path in
            collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
        snapshot.appendSections([0])
        snapshot.appendItems([0, 1, 2])
        source.applySnapshotUsingReloadData(snapshot)
        view.layoutIfNeeded()
        let frames = try (0...2).map { index in
            try #require(view.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
        }
        let pair = frames[0].union(frames[1])
        #expect(pair.maxX <= view.bounds.width - MoreLauncher.side + 0.5)
        #expect(pair.minX == MoreLauncher.side)
        #expect(!frames[0].intersects(frames[1]))
        #expect(frames[0].minY == frames[1].minY)
        #expect(frames[2].minY > pair.maxY)
        #expect(abs(frames[2].width - pair.width) < 1)
    }
}
