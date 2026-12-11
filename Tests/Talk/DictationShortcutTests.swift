import Testing
import UIKit
@testable import HermesHQNative

@Suite("Configurable dictation shortcut", .serialized)
@MainActor struct DictationShortcutTests {
    @Test func trashTurnsSetOff() {
        var editor = DictationShortcutEditor(value: .defaultValue)
        editor.turnOff()
        #expect(editor.value == nil)
        #expect(!editor.recording)
    }

    @Test func offRecordsAndSaves() throws {
        var editor = DictationShortcutEditor(value: nil)
        editor.begin()
        #expect(editor.recording)
        let accepted = editor.accept("j", flags: [.control, .alternate])
        #expect(accepted)
        #expect(editor.value?.display == "⌃⌥J")
        #expect(!editor.recording)
        #expect(editor.message == nil)
    }

    @Test func cancelRestoresSetAndOff() {
        for value: DictationShortcut? in [.defaultValue, nil] {
            var editor = DictationShortcutEditor(value: value)
            editor.begin()
            _ = editor.accept("n", flags: .command)
            editor.cancel()
            #expect(editor.value == value)
            #expect(!editor.recording)
            #expect(editor.message == nil)
        }
    }

    @Test func conflictKeepsRecordingAndPreviousValue() {
        var editor = DictationShortcutEditor(value: .defaultValue)
        editor.begin()
        let accepted = editor.accept("n", flags: .command)
        #expect(!accepted)
        #expect(editor.recording)
        #expect(editor.value == .defaultValue)
        #expect(editor.message == "Already used for New Chat. Choose another shortcut.")
    }

    @Test func restoreDefaultFromOffAndRecording() {
        var editor = DictationShortcutEditor(value: nil)
        editor.begin()
        _ = editor.accept("n", flags: .command)
        editor.restoreDefault()
        #expect(editor.value == .defaultValue)
        #expect(!editor.recording)
        #expect(editor.message == nil)
    }

    @Test func preferencesRoundTrip() throws {
        #expect(!SyncedSettingKeys.settings.contains(DictationShortcutPref.key))
        let name = "dictation-shortcut-tests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(DictationShortcutPref.read(from: defaults) == .defaultValue)
        let custom = try #require(DictationShortcut(input: "j", modifiers: [.control, .alternate]))
        DictationShortcutPref.write(custom, to: defaults)
        #expect(DictationShortcutPref.read(from: defaults) == custom)
        DictationShortcutPref.write(nil, to: defaults)
        #expect(defaults.string(forKey: DictationShortcutPref.key) == "")
        #expect(DictationShortcutPref.read(from: defaults) == nil)
        DictationShortcutPref.write(.defaultValue, to: defaults)
        #expect(DictationShortcutPref.read(from: defaults)?.display == "⇧⌘D")
    }

    @Test func parsingAndFormatting() throws {
        let value = try #require(DictationShortcut(input: "J", modifiers: [.control, .alternate, .shift, .command, .alphaShift]))
        #expect(value.display == "⌃⌥⇧⌘J")
        #expect(DictationShortcut(stored: value.stored) == value)
        #expect(DictationShortcut(stored: "not a shortcut") == nil)
        #expect(DictationShortcut(stored: "0:d") == nil)
        #expect(DictationShortcut(input: "d", modifiers: []) == nil)
        #expect(DictationShortcut(input: "d", modifiers: .shift) == nil)
        #expect(DictationShortcut(input: "\r", modifiers: .command) == nil)
        #expect(DictationShortcut(input: "", modifiers: .command) == nil)
        #expect(DictationShortcut(input: "two", modifiers: .command) == nil)
        let colon = try #require(DictationShortcut(input: ":", modifiers: [.control, .command]))
        #expect(DictationShortcut(stored: colon.stored) == colon)
    }

    @Test func conflictsUseCommandTableAndStandardEditing() throws {
        #expect(DictationShortcut.defaultValue.conflict == nil)
        #expect(DictationShortcut(input: "n", modifiers: .command)?.conflict == "New Chat")
        #expect(DictationShortcut(input: "t", modifiers: [.shift, .command])?.conflict == "Talk")
        #expect(DictationShortcut(input: ".", modifiers: .command)?.conflict != nil)
        #expect(DictationShortcut(input: "c", modifiers: .command)?.conflict == "Copy")
        #expect(DictationShortcut(input: "j", modifiers: [.control, .alternate])?.conflict == nil)
    }

    @Test func builderHasNoKeyWhenCleared() throws {
        #expect(DictationShortcutPref.command(for: nil) == nil)
        let command = try #require(DictationShortcutPref.command(for: .defaultValue))
        #expect(command.input == "d")
        #expect(command.modifierFlags == [.shift, .command])
        #expect(command.action == ChatMenuBar.dictate)
        #expect(command.title == "Dictate with Hermes")
        #expect(command.repeatBehavior == .nonRepeatable)
    }

    @Test func menuAndTooltipsFollowPreferenceImmediately() throws {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: DictationShortcutPref.key)
        defer {
            if let old { defaults.set(old, forKey: DictationShortcutPref.key) }
            else { defaults.removeObject(forKey: DictationShortcutPref.key) }
            KeyCommands.clearKeyCache()
            UIMenuSystem.main.setNeedsRebuild()
        }
        DictationShortcutPref.write(.defaultValue)
        #expect(KeyCommands.keys(for: ChatMenuBar.dictate) == "⇧⌘D")
        let custom = try #require(DictationShortcut(input: "j", modifiers: [.control, .alternate]))
        DictationShortcutPref.write(custom)
        #expect(KeyCommands.keys(for: ChatMenuBar.dictate) == "⌃⌥J")
        #expect(KeyCommands.tableCommands().filter { $0.command.action == ChatMenuBar.dictate }.count == 1)
        DictationShortcutPref.write(nil)
        #expect(KeyCommands.keys(for: ChatMenuBar.dictate) == nil)
        #expect(!KeyCommands.tableCommands().contains { $0.command.action == ChatMenuBar.dictate })
        func commands(_ elements: [UIMenuElement]) -> [UICommand] {
            elements.flatMap { element -> [UICommand] in
                if let menu = element as? UIMenu { return commands(menu.children) }
                return (element as? UICommand).map { [$0] } ?? []
            }
        }
        #expect(commands(ChatMenuBar.menu().children).contains { $0.action == ChatMenuBar.dictate && !($0 is UIKeyCommand) })
        #if targetEnvironment(macCatalyst)
        #expect(!KeyShortcutsSheet.sections().flatMap(\.rows).contains { $0.title == "Dictate with Hermes" })
        DictationShortcutPref.write(custom)
        #expect(KeyShortcutsSheet.sections().flatMap(\.rows).contains { $0.title == "Dictate with Hermes" && $0.keys == ["⌃⌥J"] })
        #endif
    }

    @Test func questionFocusResolvesOnlyItsOwnField() {
        let answer = DockTextField(placeholder: "Answer", accessibility: "Answer")
        #expect(ChatMenuBar.focusedAnswer(in: answer.textView) === answer)
        #expect(ChatMenuBar.focusedAnswer(in: UITextView()) == nil)
        #expect(ChatMenuBar.focusedAnswer(in: nil) == nil)
    }
}
