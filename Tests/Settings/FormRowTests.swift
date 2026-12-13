import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
struct FormRowTests {
    @Test func onlyRowsWithValuesSetTheGroupWidth() {
        let font = UIFont.preferredFont(forTextStyle: .body)
        let short = [("Model", "Sonnet" as String?)]
        let measured = HQFormMeasure.inlineWidth(short, font: font, gap: 12)
        let noDetails: [(String, String?)] = [("A long heading with no value", nil), ("Another title without a value", "")]
        #expect(HQFormMeasure.inlineWidth(short + noDetails, font: font, gap: 12) == measured)
        let longer = [("Utility Model", "Auto · Claude Haiku 4" as String?)]
        #expect(HQFormMeasure.inlineWidth(short + longer, font: font, gap: 12) > measured)
        #expect(HQFormMeasure.inlineWidth(longer + short, font: font, gap: 12)
                == HQFormMeasure.inlineWidth(short + longer, font: font, gap: 12))
        #expect(HQFormMeasure.inlineWidth(short, font: font, gap: 12, minimum: 520) == 520)
    }

    /// A short value must follow its longer neighbor, even though the short pair could fit.
    @Test func relatedValuesStackTogetherWhileMissingValuesKeepOneLine() {
        let other = String(repeating: "long ", count: 20)
        let width: CGFloat = 440
        let alone = height(value: "On", width: width)
        let grouped = height(value: "On", width: width, neighbor: other)
        #expect(grouped > alone)
        #expect(height(value: "On", width: 3_000, neighbor: other) == alone)
        #expect(height(value: nil, width: width, neighbor: other) < grouped)
        #expect(height(value: "", width: width, neighbor: other) == height(value: nil, width: width, neighbor: other))
    }

    #if !targetEnvironment(macCatalyst)
    @Test func settingsDirectorySummariesMatchPlainRowHeightUnlessUsingAccessibilityText() {
        let sound = "Two-Note Comfort"
        func rowHeight(_ title: String, _ value: String?, size: DynamicTypeSize = .large) -> CGFloat {
            let row = NavRow(title: title, systemImage: "speaker.wave.2", value: value) {}
                .environment(\.hqSourceListRows, true)
                .hqFormGroup([("Sounds & Haptics", sound), ("Notifications", "On")])
                .environment(\.dynamicTypeSize, size)
            let host = UIHostingController(rootView: row)
            let measured = host.sizeThatFits(in: CGSize(width: 300, height: 2_000))
            #expect(measured.width <= 301)
            return measured.height
        }

        let plain = rowHeight("Models", nil)
        #expect(rowHeight("Notifications", "On") == plain)
        #expect(rowHeight("Sounds & Haptics", sound) == plain)
        #expect(rowHeight("Appearance", String(repeating: "Long ", count: 15)) == plain)
        #expect(rowHeight("Sounds & Haptics", sound, size: .accessibility3)
                > rowHeight("Sounds & Haptics", nil, size: .accessibility3))
    }
    #endif

    @Test func longValuesWrapAndRemainInsideALargeTextPaneInBothDirections() {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let short = height(value: "On", width: 240, size: .accessibility5, direction: direction)
            let long = height(value: "A long provider and model name with a distinct version", width: 240,
                              size: .accessibility5, direction: direction)
            #expect(long > short)
        }
    }

    @Test func onlyDuplicateModelNamesNeedAProviderOrVersion() {
        let names = OpenClawModelsModel.displayNames([
            "a/sonnet": "Sonnet", "b/sonnet": "SONNET", "c/haiku": "Haiku",
            "a/mini-v1": "Mini", "a/mini-v2": "Mini"
        ])
        #expect(names["a/sonnet"] == "Sonnet · a")
        #expect(names["b/sonnet"] == "SONNET · b")
        #expect(names["c/haiku"] == "Haiku")
        #expect(names["a/mini-v1"] == "a/mini-v1")
        #expect(names["a/mini-v2"] == "a/mini-v2")
    }

    private func height(value: String?, width: CGFloat, neighbor: String? = nil,
                        size: DynamicTypeSize = .large, direction: LayoutDirection = .leftToRight) -> CGFloat {
        let row = HQFormRow(value: value) { Text("Chat").font(Font.hq(.body)) }
            .hqFormGroup([("Chat", value), ("Provider", neighbor)])
            .environment(\.dynamicTypeSize, size)
            .environment(\.layoutDirection, direction)
        let host = UIHostingController(rootView: row)
        let measured = host.sizeThatFits(in: CGSize(width: width, height: 2_000))
        #expect(measured.width <= width + 1)
        return measured.height
    }
}
