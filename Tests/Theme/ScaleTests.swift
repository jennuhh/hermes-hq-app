// [scale] Owner 2026-12-05 (Grok Bot design study, step 1): the steps in App/Theme/HQScale.swift and the ones
// scripts/scale-check.py enforces on every commit are the same lists.

import Foundation
import UIKit
import Testing
@testable import HermesHQNative

@Suite struct ScaleTests {
    private static func scriptSteps(_ name: String) throws -> [CGFloat] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("scripts/scale-check.py"), encoding: .utf8)
        let line = try #require(text.components(separatedBy: "\n").first { $0.hasPrefix("\(name) = [") })
        let inside = line.drop { $0 != "[" }.dropFirst().prefix { $0 != "]" }
        return inside.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)).map { CGFloat($0) } }
    }

    @Test func theCheckerAndTheAppShareOneScale() throws {
        #expect(try Self.scriptSteps("SPACING") == HQSpace.steps)
        #expect(try Self.scriptSteps("RADIUS") == HQRadius.steps)
        #expect(try Self.scriptSteps("TEXT") == HQTextSize.steps)
        #expect(try Self.scriptSteps("ALPHA") == HQAlpha.steps)
    }

    @Test func macMetadataFloorIsAppliedAfterSnapping() {
        for desktop in [false, true] {
            for style in [UIFont.TextStyle.footnote, .caption1, .caption2] {
                for factor in [CGFloat(0.9), 1, 1.5] {
                    let step = MacTypeSteps.step(style, desktopLook: desktop) ?? 0
                    let actual = MacTypeSteps.screenPoints(style, desktopLook: desktop, factor: factor)
                    #expect(actual == max(12, (step * factor).rounded()))
                }
            }
            #expect(MacTypeSteps.screenPoints(.body, desktopLook: desktop, factor: 1) == 15)
            #expect(MacTypeSteps.screenPoints(.caption2, desktopLook: desktop, factor: 0.9) == 12)
        }
    }

    @Test func stepsClimb() {
        for steps in [HQSpace.steps, HQRadius.steps, HQTextSize.steps, HQAlpha.steps] {
            #expect(steps == steps.sorted() && Set(steps).count == steps.count)
        }
        #expect(HQRadius.pill > HQRadius.steps.last!)
        #expect(HQTextSize.display > HQTextSize.steps.last!)
    }
}
