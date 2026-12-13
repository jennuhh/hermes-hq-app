import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Task progress in OpenClaw chat")
struct ChatProgressTests {
    private func make(_ client: FakeOpenClawNativeClient, key: String = "agent:otto:main") -> ChatProgressStore {
        ChatProgressStore(client: client, sessionKey: key, agentId: "otto")
    }

    private func serve(_ client: FakeOpenClawNativeClient, statuses: [String], revision: Int = 1,
                       note: String = "", session: String = "agent:otto:main") {
        let steps: [JSONValue] = statuses.enumerated().map { index, status in
            ["step": .string("Step \(index + 1)"), "status": .string(status)]
        }
        client.on("progressCard.get") { _, _ in
            ["card": ["revision": .number(Double(revision)), "sessionKey": .string(session),
                      "markdown": .string(note), "steps": .array(steps)]]
        }
    }

    @Test func idleNotesAndHistoricalChecklistsStayInInfo() async {
        let client = FakeOpenClawNativeClient()
        let store = make(client)
        for statuses in [[], ["pending"], ["completed", "pending"], ["completed"]] {
            serve(client, statuses: statuses, note: "A quiet update.")
            await store.load()
            #expect(store.savedCard?.markdown == "A quiet update.")
            #expect(store.shownCard == nil)
        }
        serve(client, statuses: [])
        await store.load()
        #expect(store.savedCard == nil)
        #expect(store.shownCard == nil)
    }

    @Test func standaloneMarkdownChecklistStaysReadableInInfo() async throws {
        let client = FakeOpenClawNativeClient()
        let store = make(client)
        let note = "# Review\n- [x] Step 1\n- [ ] Check images"
        serve(client, statuses: [], note: note)
        await store.load()
        let saved = try #require(store.savedCard)
        #expect(ChatProgressWords.notes(saved) == "Review\n☑ Step 1\n☐ Check images")
        #expect(store.shownCard == nil)
        serve(client, statuses: ["in_progress"], revision: 2, note: note)
        await store.load()
        let active = try #require(store.shownCard)
        #expect(ChatProgressWords.notes(active) == "Review\n☐ Check images")
    }

    @Test func progressFollowsStepsAndIgnoresOtherSessions() async {
        let client = FakeOpenClawNativeClient()
        let store = make(client)
        serve(client, statuses: ["completed", "in_progress", "pending"], note: "Saved notes.")
        await store.load()
        #expect(ChatProgressWords.count(store.shownCard?.steps ?? []) == "1 of 3")
        serve(client, statuses: ["completed"], revision: 2, session: "agent:wren:other")
        await store.load()
        #expect(store.shownCard?.revision == 1)
        client.on("progressCard.get") { _, _ in ["card": .null] }
        await store.load()
        #expect(store.savedCard == nil)
        #expect(store.shownCard == nil)
    }

    @Test func onlyLiveCompletionAppearsTemporarily() async throws {
        let client = FakeOpenClawNativeClient()
        let store = make(client)
        serve(client, statuses: ["in_progress"])
        await store.load()
        serve(client, statuses: ["completed"], revision: 2)
        await store.load()
        #expect(store.shownCard?.revision == 2)
        await store.load()
        #expect(store.shownCard?.revision == 2)
        try await Task.sleep(for: .milliseconds(3200))
        #expect(store.shownCard == nil)
        #expect(store.savedCard?.revision == 2)
        await store.load()
        #expect(store.shownCard == nil)
    }

    @Test func dismissalIsLocalAndRevisionsRestoreThePill() async {
        let client = FakeOpenClawNativeClient()
        let key = "agent:otto:release"
        let store = make(client, key: key)
        serve(client, statuses: ["in_progress"], session: key)
        await store.load()
        var notifications = 0
        let observer = store.addObserver { notifications += 1 }
        store.dismiss()
        store.removeObserver(observer)
        #expect(store.isDismissed)
        #expect(store.shownCard == nil)
        #expect(store.savedCard != nil)
        #expect(client.recordedCalls.map(\.method) == ["progressCard.get"])
        var other = client.account
        other.id = "another-gateway"
        let second = FakeOpenClawNativeClient(account: other)
        serve(second, statuses: ["in_progress"], session: key)
        let otherStore = make(second, key: key)
        await otherStore.load()
        #expect(otherStore.shownCard != nil)
        serve(client, statuses: ["in_progress"], revision: 2, session: key)
        await store.load()
        #expect(store.shownCard?.revision == 2)
        #expect(notifications == 1)
    }

    @Test func switchingChatsDuringRefreshStopsPollingThePreviousSession() async {
        let client = FakeOpenClawNativeClient()
        let store = make(client)
        serve(client, statuses: ["in_progress"])
        await store.load()
        client.on("progressCard.refresh") { _, _ in
            await store.stop()
            return ["status": "accepted"]
        }
        serve(client, statuses: ["completed"], revision: 2)
        await store.refresh()
        #expect(client.recordedCalls.map(\.method) == ["progressCard.get", "progressCard.refresh"])
        #expect(store.savedCard?.revision == 1)
        #expect(!store.refreshing && store.refreshError == nil)
    }

    @Test func refreshChecksWriteAccessAndReadsTheNewRevision() async {
        let client = FakeOpenClawNativeClient()
        let store = make(client)
        serve(client, statuses: [], note: "Waiting")
        await store.load()
        var hello = client.openClawHandshake
        hello.grantedScopes = ["operator.read"]
        client.updateHandshake(hello)
        await store.refresh()
        #expect(client.recordedCalls.count == 1)
        hello.grantedScopes = ["operator.read", "operator.write"]
        client.updateHandshake(hello)
        client.on("progressCard.refresh") { params, _ in
            #expect(params["agentId"] == "otto")
            #expect(params["sessionKey"] == "agent:otto:main")
            #expect(params["idempotencyKey"]?.string?.isEmpty == false)
            return ["status": "accepted", "revision": 1]
        }
        serve(client, statuses: ["in_progress"], revision: 2)
        await store.refresh()
        #expect(store.shownCard?.revision == 2)
        #expect(!store.refreshing)
        #expect(store.refreshError == nil)
    }
}
