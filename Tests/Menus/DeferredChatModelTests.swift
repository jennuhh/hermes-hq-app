import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("A task chat's default model", .serialized)
struct DeferredChatModelTests {
    func fixture() -> (LiveChatSession, FakeGatewayClient, MenusScript) {
        let client = FakeGatewayClient()
        let script = MenusScript()
        client.onCall { method, params in try await script.answer(method, params) }
        script.on("model.options") { _, _ in MenusFixtureChat.options }
        let account = GatewayAccount(id: "task-model-\(UUID().uuidString)", baseURL: URL(string: "http://127.0.0.1:9729")!,
                                     kind: .password, username: "tester", label: "fixture")
        let chat = LiveChatSession(client: client, account: account, profile: "ivy", storedSessionId: nil,
                                   title: "Plan a demo", head: nil, cache: makeTempCache(), resolveSessionId: nil,
                                   startsNew: true, frameMode: .manual)
        chat.opensOnFirstSend = true
        chat.connection = .ready
        return (chat, client, script)
    }

    @Test func openingWithoutASessionReadsTheProfileDefault() async {
        let (chat, client, _) = fixture()
        chat.start()
        await chat.menus.profileModelRead?.value
        #expect(chat.modelState.model == "claude-sonnet-5")
        #expect(chat.modelState.provider == "anthropic")
        let context = ModelMenuContext(chat: chat, prefs: ModelPrefs(accountId: chat.account.id))
        #expect(context.input().current.id == "claude-sonnet-5", "the composer reads the resolved default without a tap")
        #expect(client.calls("model.options").first?.params == ["profile": "ivy", "explicit_only": true])
        #expect(client.calls("session.create").isEmpty && client.calls("session.resume").isEmpty)
        #expect(client.calls("config.set").isEmpty && client.calls("prompt.submit").isEmpty)
        #expect(chat.storedSessionId == nil && chat.runtimeSessionId == nil)
        #expect(chat.menus.modelState.model.isEmpty, "a fallback must not become a session override")
        chat.stopObserving()
    }

    @Test func openingWhileConnectingReadsWhenTheLinkBecomesReady() async {
        let (chat, _, _) = fixture()
        chat.connection = .connecting
        chat.start()
        for _ in 0..<100 where chat.modelState.model.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(chat.modelState.model == "claude-sonnet-5")
        chat.stopObserving()
    }

    @Test func sessionModelWinsOverTheProfileDefault() async {
        let (chat, _, _) = fixture()
        chat.warmDeferredModel()
        await chat.menus.profileModelRead?.value
        chat.applyModelInfo(["model": "gpt-5.5", "provider": "openai-codex"])
        #expect(chat.modelState.model == "gpt-5.5" && chat.modelState.provider == "openai-codex")
    }

    @Test func aLateDefaultReadCannotReplaceAnExplicitPick() async {
        let (chat, _, script) = fixture()
        let gate = MenusGate()
        script.on("model.options") { _, _ in await gate.wait(); return MenusFixtureChat.options }
        chat.warmDeferredModel()
        chat.modelState = ChatModelState(model: "claude-haiku-4-5", provider: "anthropic")
        gate.release()
        await chat.menus.profileModelRead?.value
        #expect(chat.modelState.model == "claude-haiku-4-5" && chat.modelState.provider == "anthropic")
    }

    @Test func rosterDefaultShowsImmediatelyWithoutARead() {
        let (chat, client, _) = fixture()
        chat.modelName = "gpt-5.5"
        chat.warmDeferredModel()
        #expect(chat.modelState.model == "gpt-5.5")
        #expect(chat.menus.profileModelRead == nil && client.calls("model.options").isEmpty)
    }

    @Test func failedReadCanRetryAndDoesNotInventAModel() async {
        let (chat, client, script) = fixture()
        script.on("model.options") { _, _ in throw MenusError.offline }
        chat.warmDeferredModel()
        await chat.menus.profileModelRead?.value
        #expect(chat.modelState.model.isEmpty)
        script.on("model.options") { _, _ in MenusFixtureChat.options }
        chat.warmDeferredModel()
        await chat.menus.profileModelRead?.value
        #expect(chat.modelState.model == "claude-sonnet-5")
        #expect(client.calls("model.options").count == 2)
    }
}
