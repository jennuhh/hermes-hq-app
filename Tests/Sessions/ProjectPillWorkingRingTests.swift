import QuartzCore
import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct ProjectPillWorkingRingTests {
    @Test func orbitRingShowsOnlyForLiveWorkingProjects() {
        #expect(ProjectPillMark.showsOrbitRing(state: .working, archived: false))
        #expect(!ProjectPillMark.showsOrbitRing(state: .working, archived: true))
        #expect(!ProjectPillMark.showsOrbitRing(state: .quiet, archived: false))
        #expect(!ProjectPillMark.showsOrbitRing(state: .ready, archived: false))
        #expect(!ProjectPillMark.showsOrbitRing(state: .needsYou, archived: false))
    }

    @Test func concentricLeadPreservesHorizontalRealEstate() {
        let iosDiameter = ProjectPillMark.orbitDiameter(desktop: false, scale: 1)
        let iosLead = ProjectPillMark.pillLead(state: .working, archived: false, pillHeight: 34, orbitDiameter: iosDiameter)
        #expect(iosDiameter == 22)
        #expect(iosLead == 6, "22 pt ring in 34 pt capsule sits 6 pt from top, bottom and leading edges")
        #expect(iosLead + iosDiameter == 28, "matches quiet 12 pt lead + ~16 pt folder width without widening the pill")

        let deskDiameter = ProjectPillMark.orbitDiameter(desktop: true, scale: 1)
        let deskLead = ProjectPillMark.pillLead(state: .working, archived: false, pillHeight: 28, orbitDiameter: deskDiameter)
        #expect(deskDiameter == 20)
        #expect(deskLead == 4, "20 pt ring in 28 pt Desktop pill sits 4 pt from top, bottom and leading edges")

        for state in [SessionProjectState.quiet, .ready, .needsYou] {
            #expect(ProjectPillMark.pillLead(state: state, archived: false, pillHeight: 34, orbitDiameter: iosDiameter) == 12)
        }
        #expect(ProjectPillMark.pillLead(state: .working, archived: true, pillHeight: 34, orbitDiameter: iosDiameter) == 12)
    }

    @Test func nestedIconClearsOrbitStrokeInBothLooks() {
        for desktop in [false, true] {
            let diameter = ProjectPillMark.orbitDiameter(desktop: desktop, scale: 1)
            let lineWidth = ProjectPillMark.orbitLineWidth(desktop: desktop)
            let innerDiameter = diameter - 2 * lineWidth
            let nestedDisc = ProjectPillMark.orbitIconSize(desktop: desktop) + 4
            #expect(innerDiameter - nestedDisc >= 2.0, "at least 1 pt radial clearance between icon disc and ring stroke")
        }
    }

    @Test func ringViewSpinsInWindowAndStopsUnderReduceMotion() {
        let priorVisibility = AppVisibility.shared.visibleOverride
        AppVisibility.shared.visibleOverride = true
        defer { AppVisibility.shared.visibleOverride = priorVisibility }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let view = ProjectWorkingRingView(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
        view.layoutIfNeeded()

        #expect(!view.isSpinning, "detached view does not spin")
        #expect(view.trackLayer.path != nil)
        #expect(view.arcLayer.path != nil)
        #expect(view.arcLayer.position == CGPoint(x: 11, y: 11))

        window.addSubview(view)
        view.syncAnimation(reduced: false)
        #expect(view.isSpinning, "attached view spins with Reduce Motion off")

        view.syncAnimation(reduced: true)
        #expect(!view.isSpinning, "Reduce Motion stops rotation while keeping the visible arc")
        #expect(view.arcLayer.path != nil)

        view.syncAnimation(reduced: false)
        #expect(view.isSpinning, "turning Reduce Motion back off resumes rotation")

        view.removeFromSuperview()
        #expect(!view.isSpinning, "detaching removes the rotation animation")
    }

    @Test func ringViewRepaintsForPickedAndSoftPaperStates() {
        let view = ProjectWorkingRingView(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
        view.picked = false
        view.softPaperPicked = false
        view.paint()
        let tintColor = HQPalette.tint.resolvedColor(with: view.traitCollection).cgColor
        #expect(view.arcLayer.strokeColor == tintColor)

        view.picked = true
        let onTintColor = HQPalette.onTint.resolvedColor(with: view.traitCollection).cgColor
        #expect(view.arcLayer.strokeColor == onTintColor)

        view.softPaperPicked = true
        let labelColor = HQPalette.label.resolvedColor(with: view.traitCollection).cgColor
        #expect(view.arcLayer.strokeColor == labelColor)
    }

    @Test func workingPillPreservesMeasuredSwiftUIGeometry() {
        let purple = ProjectLook(color: 5)
        let rocket = ProjectLook(emoji: "🚀", color: 2)
        let plain = ProjectLook()

        func measuredSize(state: SessionProjectState, look: ProjectLook, picked: Bool = false) -> CGSize {
            let lead = ProjectPillMark.pillLead(state: state, archived: false)
            let pill = SessionPill(caption: "Website", name: "Website", picked: picked,
                                   identifier: "test.pill", hasFace: true, lead: lead) {} face: {
                ProjectPillMark(state: state, archived: false, picked: picked, look: look)
            }
            let host = UIHostingController(rootView: pill)
            host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 60)
            return host.sizeThatFits(in: CGSize(width: 320, height: 60))
        }

        let quietFolder = measuredSize(state: .quiet, look: purple)
        let workingFolder = measuredSize(state: .working, look: purple)
        #expect(abs(workingFolder.width - quietFolder.width) <= 2.5,
                "colored folder working width (\(workingFolder.width)) stays within ~2 pt of quiet (\(quietFolder.width))")
        #expect(abs(workingFolder.height - quietFolder.height) <= 0.5)

        let quietPlain = measuredSize(state: .quiet, look: plain)
        let workingPlain = measuredSize(state: .working, look: plain)
        #expect(workingPlain.width <= quietPlain.width + 2.0,
                "default folder working width (\(workingPlain.width)) never expands past quiet (\(quietPlain.width))")
        #expect(abs(workingPlain.width - quietPlain.width) <= 3.5)

        let quietEmoji = measuredSize(state: .quiet, look: rocket)
        let workingEmoji = measuredSize(state: .working, look: rocket)
        #expect(workingEmoji.width <= quietEmoji.width + 1.0,
                "emoji working width (\(workingEmoji.width)) never exceeds quiet (\(quietEmoji.width))")
    }
}
