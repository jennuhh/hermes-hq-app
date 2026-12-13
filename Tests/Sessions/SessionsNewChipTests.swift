import Testing
import SwiftUI
import UIKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor
struct SessionsNewChipTests {
    @Test(arguments: [0, 1, 2, 99, 100, 128])
    func visibleCaption(count: Int) {
        let expected: String? = switch count {
        case 0: nil
        case 100, 128: "99+ New"
        default: "\(count) New"
        }
        #expect(SessionsNewChip.caption(count) == expected)
        let model = SessionsHeaderModel()
        model.statusChips = [.new: count]
        #expect(model.showsInlineNew == (count > 0))
    }

    @Test func hidesEmptySelectionAndArchivedSide() {
        let model = SessionsHeaderModel()
        model.status = .new
        #expect(!model.showsInlineNew)
        model.statusChips = [.new: 128]
        #expect(model.showsInlineNew)
        model.archiveSwitch = true
        model.status = .done
        #expect(!model.showsInlineNew)
    }

    @Test(arguments: [1, 2, 9, 10, 99, 100, 128], [DynamicTypeSize.large, .accessibility1])
    func intrinsicChipAtTrailingMargin(count: Int, type: DynamicTypeSize) async throws {
        let frames = Frames()
        let row = SessionsInlineNewLayout(spacing: 8, showsNew: true) {
            Text("Research and Quarterly Planning Assistant for Every Project")
                .lineLimit(1).truncationMode(.tail)
                .padding(.horizontal, 12)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.filter = $0 }
            pill(SessionsNewChip.reservedCaption)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.reserved = $0 }
                .hidden()
            pill(SessionsNewChip.caption(count)!)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.chip = $0 }
        }
        .font(.subheadline.weight(.medium)).dynamicTypeSize(type)
        .padding(.horizontal, 16)
        let host = UIHostingController(rootView: row)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 100))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let chip = try #require(frames.chip)
        let filter = try #require(frames.filter)
        let reserved = try #require(frames.reserved)
        let intrinsic = UIHostingController(rootView: pill(SessionsNewChip.caption(count)!)
            .font(.subheadline.weight(.medium)).dynamicTypeSize(type))
            .sizeThatFits(in: CGSize(width: 1000, height: 100))
        #expect(abs(chip.width - intrinsic.width) < 1)
        #expect(abs(chip.maxX - 304) < 1)
        #expect(abs(filter.minX - 16) < 1)
        let budget = SessionsInlineNewLayout(spacing: 8, showsNew: true)
            .filterBudget(rowWidth: 288, reservedWidth: reserved.width)
        #expect(budget == 288 - 8 - reserved.width)
        #expect(filter.width <= budget + 1)
        #expect(filter.maxX + 8 <= chip.minX + 1)
        #expect(abs(filter.midY - chip.midY) < 1)
        if count < 10 { #expect(chip.width < reserved.width) }
    }

    @Test func noNewLeavesWholeFilterBudget() {
        let layout = SessionsInlineNewLayout(spacing: 8, showsNew: false)
        #expect(layout.filterBudget(rowWidth: 288, reservedWidth: 108) == 288)
    }

    @Test func phoneHasNoSecondTriageRow() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let model = SessionsHeaderModel()
        model.statusChips = [.working: 2, .needsYou: 1]
        #expect(!model.hasRail, "Working and Needs You never open a header rail row on iPhone")
        model.statusChips[.new] = 1
        #expect(model.hasRail, "Inline New still shows on Row 1")
    }

    private final class Frames {
        var filter: CGRect?
        var reserved: CGRect?
        var chip: CGRect?
    }

    private func pill(_ caption: String) -> some View {
        HStack(spacing: 6) {
            Circle().frame(width: 7, height: 7)
            Text(caption).monospacedDigit().lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 4).frame(minHeight: 44).fixedSize()
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func reservationFitsEveryVisibleCount(category: UIContentSizeCategory) {
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let preferred = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        let font = UIFont.monospacedDigitSystemFont(ofSize: preferred.pointSize, weight: .medium)
        let reserved = (SessionsNewChip.reservedCaption as NSString).size(withAttributes: [.font: font]).width
        for count in 1...128 {
            let caption = SessionsNewChip.caption(count)!
            let width = (caption as NSString).size(withAttributes: [.font: font]).width
            #expect(width <= reserved)
        }
    }
}
