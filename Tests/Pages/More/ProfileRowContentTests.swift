import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct ProfileRowContentTests {
    @Test(arguments: ["claude-sonnet-5-5", "claude-opus-5-5"])
    func friendlyModelOnSecondLine(raw: String) {
        let row = ProfileRow(name: "otto", model: raw, provider: "anthropic", skillCount: 54)
        let content = ProfileRowContent(title: "Otto", row: row)
        let expected = raw.contains("sonnet") ? "Sonnet 5.5" : "Opus 5.5"
        #expect(content.lines == ["Otto", expected, "54 skills"])
        #expect(content.accessibilityLabel == "Otto, \(expected), 54 skills")
    }

    @Test func preservesConfiguredLabel() {
        let row = ProfileRow(name: "ivy", model: "claude-opus-5-5", skillCount: 1)
        #expect(ProfileRowContent(title: "Ivy", row: row, modelLabel: "My Model").lines == ["Ivy", "My Model", "1 skill"])
        #expect(ProfileRowContent(title: "Ivy", row: row, modelLabel: "").model == "Opus 5.5")
    }

    @Test func missingFieldsDoNotReserveLines() throws {
        let missing = try #require(ProfileRow(.object(["name": .string("wren")])))
        #expect(ProfileRowContent(title: "Wren", row: missing).lines == ["Wren"])
        var modelOnly = missing
        modelOnly.model = "claude-sonnet-5-5"
        #expect(ProfileRowContent(title: "Wren", row: modelOnly).lines == ["Wren", "Sonnet 5.5"])
        var skillsOnly = missing
        skillsOnly.hasSkillCount = true
        skillsOnly.skillCount = 1
        #expect(ProfileRowContent(title: "Wren", row: skillsOnly).lines == ["Wren", "1 skill"])
        skillsOnly.skillCount = 0
        skillsOnly.model = "  "
        #expect(ProfileRowContent(title: "Wren", row: skillsOnly).lines == ["Wren", "No skills"])
    }

    @Test func decodingKnownZeroAndStringCount() throws {
        for (value, expected) in [(JSONValue.number(0), "No skills"), (.string("54"), "54 skills")] {
            let row = try #require(ProfileRow(.object(["name": .string("juno"), "skill_count": value])))
            #expect(ProfileRowContent(title: "Juno", row: row).lines == ["Juno", expected])
        }
    }
}
