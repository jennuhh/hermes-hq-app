import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// Owner 2026-12-05 (Grok Bot design study, step 4): small behaviours that make the app feel thought-through.
/// The approval receipts' words, the live line's words, and the one command table every tooltip reads.
@MainActor struct ThoughtThroughTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    // MARK: Approval receipts

    @Test func receiptTextPerDecision() {
        func line(_ outcome: ApprovalReceiptRow.Outcome, _ subject: String) -> String {
            ApprovalReceiptRow(id: "a", outcome: outcome, subject: subject).text
        }
        #expect(line(.once, "rm -rf build/") == "Allowed Once · rm -rf build/")
        #expect(line(.session, "npm test") == "Allowed for This Chat · npm test")
        #expect(line(.always, "npm test") == "Always Allowed · npm test")
        #expect(line(.denied, "curl example.com") == "Denied · curl example.com")
        #expect(line(.expired, "make deploy") == "Approval Expired · make deploy")
        #expect(line(.elsewhere, "ls") == "Answered Elsewhere · ls")
        #expect(line(.closed, "ls") == "Approval Closed · ls")
        #expect(line(.expired, "") == "Approval Expired")
    }

    @Test func receiptOutcomeFromWhatWasSeen() {
        #expect(ApprovalReceipts.outcome(choice: .once, expired: false, turnRunning: true) == .once)
        #expect(ApprovalReceipts.outcome(choice: .session, expired: false, turnRunning: true) == .session)
        #expect(ApprovalReceipts.outcome(choice: .always, expired: false, turnRunning: false) == .always)
        #expect(ApprovalReceipts.outcome(choice: .deny, expired: true, turnRunning: true) == .denied)   // the sent choice wins
        #expect(ApprovalReceipts.outcome(choice: nil, expired: true, turnRunning: true) == .expired)
        #expect(ApprovalReceipts.outcome(choice: nil, expired: false, turnRunning: true) == .elsewhere)
        #expect(ApprovalReceipts.outcome(choice: nil, expired: false, turnRunning: false) == .closed)
    }

    @Test func receiptSubjectIsOneLine() {
        let r = ApprovalReceiptRow(id: "a", outcome: .once, subject: "\n  echo one\necho two")
        #expect(!r.subject.contains("\n"))
        #expect(r.subject.hasPrefix("echo one"))
        #expect(r.allowed)
        #expect(!ApprovalReceiptRow(id: "b", outcome: .denied, subject: "x").allowed)
    }

    @Test func receiptGoesUnderItsMessage() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let messages = [
            ChatMessage(id: "u1", role: .user, parts: [.text("hi")], timestamp: t0, rowId: nil),
            ChatMessage(id: "a1", role: .assistant, parts: [.text("ok")], timestamp: t0.addingTimeInterval(10), rowId: nil),
            ChatMessage(id: "u2", role: .user, parts: [.text("more")], timestamp: t0.addingTimeInterval(60), rowId: nil),
        ]
        let anchored = ApprovalReceiptRow(id: "x", outcome: .once, subject: "ls", anchor: "a1", seen: t0)
        let lost = ApprovalReceiptRow(id: "y", outcome: .denied, subject: "rm", anchor: "gone", seen: t0.addingTimeInterval(30))
        let places = PromptRows.receiptPlaces([anchored, lost], messages: messages)
        // Its anchor; else the last message from before the card showed.
        #expect(places[1]?.map(\.id) == ["x", "y"])
        let rows = PromptRows.receiptRows(places[1] ?? [], under: messages[1], scope: "s")
        #expect(rows.map(\.id) == ["a1|receipt|x", "a1|receipt|y"])
    }

    // MARK: The live line

    @Test func liveLineNamesTheStep() {
        #expect(ToolNowRows.liveLine(step: "reading package.json") == "Reading package.json…")
        #expect(ToolNowRows.liveLine(step: "searching the web") == "Searching the web…")
        #expect(ToolNowRows.liveLine(step: "Running npm test…") == "Running npm test…")
        #expect(ToolNowRows.liveLine(step: nil, thinking: true) == "Thinking…")
        #expect(ToolNowRows.liveLine(step: "  ", thinking: false) == "Working…")
        #expect(ToolNowRows.liveLine(step: nil) == "Working…")
    }

    @Test func liveLineFromARunningCall() {
        let call = ToolCall(id: "t1", name: "read_file", title: "read_file", argsText: #"{"path":"package.json"}"#,
                            summary: nil, state: .running, durationSeconds: nil)
        let words = ToolNowRows.liveLine(step: ToolNowRows.phrase(call, bots: []))
        #expect(words.hasSuffix("…"))
        #expect(words != "Working…")
        #expect(words.contains("package.json"))
    }

    // MARK: One command table

    @Test func tooltipsReadTheTable() {
        #expect(KeyCommands.tooltip("New Chat", for: KeyCommands.newChat) == "New Chat (⌘N)")
        #expect(KeyCommands.tooltip("Settings", for: KeyCommands.settings) == "Settings (⌘,)")
        #expect(KeyCommands.keys(for: KeyCommands.openQuickly) == "⌘K")
        // An action the table has no key for names none.
        #expect(KeyCommands.tooltip("Forward", for: #selector(UIResponder.becomeFirstResponder)) == "Forward")
    }

    /// Every tooltip that names a key builds it from the table (`KeyCommands.tooltip`), and every action such a tooltip
    /// names has a key there: no hand-typed "(⌘…)" left in a tooltip, and no tooltip for a key the menus lack.
    @Test func everyTooltipShortcutIsInTheTable() throws {
        let table = try String(contentsOf: Self.repo.appending(path: "App/Root/KeyCommands.swift"), encoding: .utf8)
            + (try String(contentsOf: Self.repo.appending(path: "App/Root/ChatMenuBar.swift"), encoding: .utf8))
        let tableRange = NSRange(table.startIndex..., in: table)
        let handTyped = try NSRegularExpression(pattern: #"(toolTip\s*=|tip:)[^\n]*"[^"\n]*\([⌃⌥⇧]*⌘[^)]*\)"#)
        let built = try NSRegularExpression(pattern: #"KeyCommands\.tooltip\([^\n]*?for:\s*KeyCommands\.(\w+)"#)
        var named = 0
        let files = FileManager.default.enumerator(at: Self.repo.appending(path: "App"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in handTyped.matches(in: text, range: range) {
                Issue.record("\(file.lastPathComponent): a tooltip types its key by hand: \((text as NSString).substring(with: match.range))")
            }
            for match in built.matches(in: text, range: range) {
                let action = (text as NSString).substring(with: match.range(at: 1))
                named += 1
                if action == "selectTab" {   // ⌘1…⌘9 are made in a loop over the places
                    #expect(table.contains("selectTab"))
                    continue
                }
                let keyed = try NSRegularExpression(pattern: #"command\("[^"]*",\s*\#(action),"#)
                #expect(keyed.firstMatch(in: table, range: tableRange) != nil,
                        "\(file.lastPathComponent): \(action) has no key in the command table")
            }
        }
        #expect(named >= 8)
    }
}
