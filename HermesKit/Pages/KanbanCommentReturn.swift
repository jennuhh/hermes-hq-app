import Foundation

/// Return-key and sendability rules for a Kanban task's comment box (`App/Pages/Kanban/KanbanCommentField.swift`),
/// matching the chat composer (`ReturnKey`) and Windows parity (`KanbanCommentDraft`):
/// - Hardware Return (Mac, or iPad with a hardware keyboard) posts the comment, except when Shift or Option is held
///   (adds a line break without submitting), when an input method is composing (passes through to confirm composition),
///   or when the draft is blank, already sending, or auto-repeating (swallowed without adding a stray line break).
/// - On-screen keyboard Return always adds a line break.
nonisolated enum KanbanCommentReturn {
    static func canSend(_ draft: String, sending: Bool) -> Bool {
        !sending && !draft.pgTrim.isEmpty
    }

    static func decide(
        draft: String,
        sending: Bool,
        hardware: Bool,
        shift: Bool,
        option: Bool,
        marked: Bool,
        repeating: Bool = false
    ) -> ReturnKey {
        guard hardware, !marked else { return .pass }
        if shift || option { return .newline }
        if repeating || !canSend(draft, sending: sending) { return .swallow }
        return .send
    }
}
