// Dictation in Kanban comments: starting from the comment box's mic, live words, inserting into the comment draft with
// spacing, cancelling cleanly on task switch / leaving / archive, persistent failure notices with Retry / Voice
// Settings / Open Settings, blocking comment sends while dictating, read-only & offline handling, and single app-wide
// dictation isolation.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite("Kanban comment dictation", .serialized)
@MainActor
struct KanbanCommentDictationTests {
    private final class FakeServices: PagesServices {
        var account: GatewayAccount?
        var gateway: (any GatewayClient)?
        let bots: [Bot] = []
        var readOnlyGateway = false
        var onSignOutPages: (() -> Void)?

        init(client: PagesFakeClient?, readOnly: Bool = false) {
            self.account = client?.account
            self.gateway = client
            self.readOnlyGateway = readOnly
        }

        func chat(for session: SessionSummary) -> ChatSessionModel {
            UnavailableChat(title: "Chat", profile: "default", head: nil)
        }
    }

    private final class Rig {
        let controller: DictationController
        let recorder: FakeDictationRecorder
        let client: PagesFakeClient
        let store: KanbanStore
        let services: FakeServices
        let model: KanbanTaskModel
        let host: UIViewController
        let window: UIWindow
        var postedComments: [(taskId: String, body: String)] {
            client.log.compactMap { req in
                guard req.method == "POST", req.path.hasSuffix("/comments") else { return nil }
                let parts = req.path.split(separator: "/")
                let id = parts.count >= 2 ? String(parts[parts.count - 2]) : ""
                return (id, req.body?["body"]?.string ?? "")
            }
        }
        var openedVoiceSettings = 0

        init(
            taskId: String = "t_dictate_1",
            readOnly: Bool = false,
            withGateway: Bool = true,
            config: TalkConfig = TalkConfig(),
            result: Result<String, VoiceFailure> = .success("  check the build log  ")
        ) {
            KeepAwake.reset()
            AudioSessionCoordinator.shared.reset()
            let recorder = FakeDictationRecorder()
            let controller = DictationController()
            controller.makeRecorder = { recorder }
            controller.loadConfig = { _ in config }
            controller.transcribe = { _, _ in
                try? await Task.sleep(for: .milliseconds(20))
                return result
            }
            // No local words in this rig: check gateway STT even on hosts with Live Words ready.
            controller.canListenLocally = { false }
            controller.makeWords = { _ in nil }
            controller.holdsLeases = false
            controller.haptics = false
            controller.isOnScreen = { true }

            let client = PagesFakeClient { req in
                if req.method == "GET", req.path.contains("/tasks/") {
                    return Self.taskDetailJSON(id: taskId)
                }
                if req.method == "GET", req.path.contains("/board") {
                    return .object(["slug": .string("default"), "columns": .array([])])
                }
                return .object(["ok": .bool(true)])
            }
            self.controller = controller
            self.recorder = recorder
            self.client = client
            let store = KanbanStore(api: KanbanAPI(client: client), account: client.account, directory: nil)
            store.readOnlyGateway = readOnly
            self.store = store
            let services = FakeServices(client: withGateway ? client : nil, readOnly: readOnly)
            self.services = services
            let model = KanbanTaskModel(taskId: taskId, store: store, services: services, dictationController: controller)
            model.dictation.prepareWords = {}
            self.model = model
            self.host = UIViewController()
            self.window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            self.window.rootViewController = host
            self.window.isHidden = false
            model.controller = host
            model.dictation.onOpenVoiceSettings = { [weak self] in self?.openedVoiceSettings += 1 }
            model.detail = Self.detail(id: taskId, status: "ready")
        }

        func close() {
            model.stop()
            controller.resetForTests()
            window.isHidden = true
            window.rootViewController = nil
        }

        static func detail(id: String, status: String) -> KanbanTaskDetail {
            KanbanTaskDetail(json: taskDetailJSON(id: id, status: status))!
        }

        nonisolated static func taskDetailJSON(id: String, status: String = "ready") -> JSONValue {
            .object([
                "task": .object([
                    "id": .string(id),
                    "title": .string("Verify release checklist"),
                    "status": .string(status),
                    "assignee": .string("ivy"),
                    "priority": .number(1),
                    "comment_count": .number(0),
                ]),
                "comments": .array([]),
                "events": .array([]),
                "runs": .array([]),
                "parents": .array([]),
                "children": .array([]),
                "attachments": .array([]),
            ])
        }
    }

    @Test func lateWordsRespectCommentEditsEvenAfterUndo() async {
        let rig = Rig(result: .success("late"))
        defer { rig.close() }
        rig.model.comment = "original"
        rig.model.dictation.begin()
        #expect(await waitUntil { rig.controller.phase == .recording })
        rig.model.dictation.done()
        rig.model.comment = "new comment"
        rig.model.comment = "original"
        #expect(await waitUntil { !rig.controller.isActive })
        #expect(rig.model.comment == "original")
        #expect(rig.model.commentFocusRequest == 0)
        #expect(rig.controller.delivered == 0)
    }

    @Test func dictatesIntoEmptyAndExistingCommentsWithProperSpacing() async {
        let rig = Rig(result: .success("  check the build log  "))
        defer { rig.close() }

        #expect(rig.model.canDictateComment)
        #expect(rig.model.dictation.canBegin)
        #expect(rig.model.dictation.micEnabled)

        // First take into an empty comment box.
        rig.model.dictation.begin()
        #expect(rig.model.dictation.isActive)
        #expect(await waitUntil { rig.model.dictation.phase == .recording })
        #expect(rig.model.dictation.showsRow)
        #expect(!rig.model.dictation.micEnabled)

        rig.model.dictation.done()
        #expect(await waitUntil { !rig.controller.isActive })
        #expect(rig.model.comment == "check the build log")
        #expect(rig.model.commentFocusRequest == 1)
        #expect(!rig.model.dictation.showsRow)
        #expect(rig.model.dictation.micEnabled)
        #expect(rig.postedComments.isEmpty, "dictation never posts the comment automatically")
        #expect(!KeepAwake.isHeld(.dictation))

        // Second take appends after a space.
        rig.controller.transcribe = { _, _ in .success("for otto") }
        rig.model.dictation.begin()
        #expect(await waitUntil { rig.model.dictation.phase == .recording })
        rig.model.dictation.done()
        #expect(await waitUntil { !rig.controller.isActive })
        #expect(rig.model.comment == "check the build log for otto")
        #expect(rig.model.commentFocusRequest == 2)
    }

    @Test func insertHelperHandlesWhitespaceAndNewlines() {
        #expect(KanbanCommentDictation.insert("hello", into: "") == "hello")
        #expect(KanbanCommentDictation.insert("  hello  ", into: "Note:") == "Note: hello")
        #expect(KanbanCommentDictation.insert("hello", into: "Note: ") == "Note: hello")
        #expect(KanbanCommentDictation.insert("next line", into: "First line\n") == "First line\nnext line")
        #expect(KanbanCommentDictation.insert("   \n ", into: "Keep me") == "Keep me")
    }

    @Test func liveWordsAppearWhileRecordingAndSkipGatewayTranscription() async {
        let rig = Rig()
        defer { rig.close() }
        rig.controller.tapsMicrophone = false
        rig.controller.makeWords = { ScriptedLiveWords(script: "Ship after green checks", onText: $0) }

        rig.model.dictation.begin()
        #expect(await waitUntil { rig.model.dictation.phase == .recording })
        #expect(rig.model.dictation.heard?.listening == true)
        #expect(await waitUntil(timeout: .seconds(3)) { rig.model.dictation.heard?.words.whole.hasPrefix("Ship after") == true })

        let parts = KanbanCommentDictation.liveWordsParts(LiveWordsText(settled: "Ship", pending: "after green checks"))
        #expect(parts.firm == "Ship after")
        #expect(parts.fresh == "green checks")

        rig.model.dictation.done()
        #expect(await waitUntil { !rig.controller.isActive })
        #expect(rig.model.comment == "Ship after green checks")
        #expect(rig.controller.heardHere == 1)
        #expect(rig.model.dictation.heard == nil)
    }

    @Test func cancelThrowsAudioAwayAndPreservesTypedDraft() async {
        let rig = Rig(result: .success("never inserted"))
        defer { rig.close() }
        rig.model.comment = "Already typed"

        rig.model.dictation.begin()
        #expect(await waitUntil { rig.model.dictation.phase == .recording })
        rig.model.dictation.cancel(why: "cancelled")

        #expect(!rig.controller.isActive)
        #expect(rig.recorder.cancelled == 1)
        #expect(rig.model.comment == "Already typed")
        #expect(rig.model.dictation.notice == nil)
        #expect(!KeepAwake.isHeld(.dictation))
    }

    @Test func sendCommentIsBlockedWhileDictating() async {
        let rig = Rig(result: .success("more words"))
        defer { rig.close() }
        rig.model.comment = "Half a thought"

        rig.model.dictation.begin()
        #expect(await waitUntil { rig.model.dictation.phase == .recording })

        rig.model.sendComment(requeue: false)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(rig.postedComments.isEmpty, "cannot post comment while dictation is active")

        rig.model.dictation.done()
        #expect(await waitUntil { !rig.controller.isActive })
        #expect(rig.model.comment == "Half a thought more words")

        rig.model.sendComment(requeue: false)
        #expect(await waitUntil { rig.postedComments.count == 1 })
        #expect(rig.postedComments[0].body == "Half a thought more words")
    }

    @Test func openingLinkedTaskOrStoppingCancelsDictationAndClearsNotice() async {
        let rig = Rig(result: .success("stale words"))
        defer { rig.close() }

        rig.model.dictation.notice = DictationController.noSpeech
        rig.model.dictation.begin()
        #expect(await waitUntil { rig.model.dictation.phase == .recording })

        // Opening a linked task cancels the active take and clears notices.
        rig.model.open("t_dictate_2")
        #expect(!rig.controller.isActive)
        #expect(rig.model.dictation.notice == nil)
        #expect(rig.model.comment == "")
        rig.model.stop()

        // Stopping the task sheet also cancels active dictation.
        rig.model.detail = Rig.detail(id: "t_dictate_2", status: "ready")
        rig.model.dictation.begin()
        #expect(await waitUntil { rig.model.dictation.phase == .recording })
        rig.model.stop()
        #expect(!rig.controller.isActive)
        #expect(rig.model.comment == "")
    }

    @Test func failureNoticesLandOnKanbanDictationWithWorkingActions() async {
        // 1. Speech to Text off -> voiceSettings action
        var off = TalkConfig()
        off.sttEnabled = false
        let offRig = Rig(config: off)
        defer { offRig.close() }
        offRig.model.dictation.begin()
        #expect(await waitUntil { offRig.model.dictation.notice != nil })
        #expect(offRig.model.dictation.notice == DictationController.speechToTextOff)
        offRig.model.dictation.handleNoticeAction(.voiceSettings)
        #expect(offRig.model.dictation.notice == nil)
        #expect(offRig.openedVoiceSettings == 1)

        // 2. Empty transcript -> noSpeech notice + retryDictation starts again
        let emptyRig = Rig(result: .success("   "))
        defer { emptyRig.close() }
        emptyRig.model.dictation.begin()
        #expect(await waitUntil { emptyRig.model.dictation.phase == .recording })
        emptyRig.model.dictation.done()
        #expect(await waitUntil { emptyRig.model.dictation.notice == DictationController.noSpeech })

        emptyRig.controller.transcribe = { _, _ in .success("worked on retry") }
        emptyRig.model.dictation.handleNoticeAction(.retryDictation)
        #expect(emptyRig.model.dictation.notice == nil)
        #expect(await waitUntil { emptyRig.model.dictation.phase == .recording })
        emptyRig.model.dictation.done()
        #expect(await waitUntil { !emptyRig.controller.isActive })
        #expect(emptyRig.model.comment == "worked on retry")

        // 3. Transcription failure -> error notice with dismiss
        let failRig = Rig(result: .failure(VoiceFailure(reason: "Gateway timeout", detail: "HTTP 504")))
        defer { failRig.close() }
        failRig.model.dictation.begin()
        #expect(await waitUntil { failRig.model.dictation.phase == .recording })
        failRig.model.dictation.done()
        #expect(await waitUntil { failRig.model.dictation.notice?.title == "Voice Transcription Failed" })
        failRig.model.dictation.dismissNotice()
        #expect(failRig.model.dictation.notice == nil)
    }

    @Test func oneDictationAppWideDimsKanbanMicAndLeavesOtherTakesAlone() async {
        let rig = Rig()
        defer { rig.close() }

        let otherChat = FakeTalkChat(profile: "wren")
        rig.controller.start(in: otherChat) { _ in }
        #expect(rig.model.dictation.otherActive)
        #expect(!rig.model.dictation.micEnabled)
        #expect(!rig.model.dictation.canBegin)

        rig.model.dictation.begin()
        #expect(!rig.model.dictation.isActive)
        #expect(rig.controller.isActive(in: otherChat, for: nil))

        // Kanban cancel must not disturb the chat's dictation.
        rig.model.dictation.cancel(why: "test")
        #expect(rig.controller.isActive(in: otherChat))

        rig.controller.cancel()
        #expect(!rig.model.dictation.otherActive)
        #expect(rig.model.dictation.micEnabled)
        #expect(rig.model.dictation.canBegin)
    }

    @Test func readOnlyOrMissingGatewayDisablesDictation() {
        let readOnlyRig = Rig(readOnly: true)
        defer { readOnlyRig.close() }
        #expect(!readOnlyRig.model.canDictateComment)
        #expect(!readOnlyRig.model.dictation.canBegin)
        readOnlyRig.model.dictation.begin()
        #expect(!readOnlyRig.model.dictation.isActive)

        let noGatewayRig = Rig(withGateway: false)
        defer { noGatewayRig.close() }
        #expect(!noGatewayRig.model.canDictateComment)
        #expect(!noGatewayRig.model.dictation.canBegin)
        noGatewayRig.model.dictation.begin()
        #expect(!noGatewayRig.model.dictation.isActive)
    }

    @Test func dictateCommentSwitchesFeedBackToCommentsAndStarts() async {
        let rig = Rig()
        defer { rig.close() }
        rig.model.feed = .activity
        rig.model.dictateComment()
        #expect(rig.model.feed == .comments)
        #expect(await waitUntil { rig.model.dictation.phase == .recording })
        rig.model.dictation.cancel(why: "done test")
    }
}
