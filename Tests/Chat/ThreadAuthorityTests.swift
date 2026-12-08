import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct ThreadAuthorityTests {
    private let seed = [ThreadSeed.Row(role: .user, text: "The demo plan uses a blue kite."),
                        ThreadSeed.Row(role: .assistant, text: "Keep the kite blue.")]

    @Test(arguments: [true, false]) func seedTransport(authority: Bool) async throws {
        let client = FakeGatewayClient(ready: ["session_authority": .bool(authority)])
        client.onCall { method, _ in
            switch method {
            case "session.create": return ["session_id": "thread-demo"]
            case "session.resume": return ["session_id": "thread-demo", "stored_session_id": "thread-demo", "messages": [], "info": [:]]
            case "prompt.submit": return ["status": "streaming", "user_row_id": 12]
            default: return [:]
            }
        }
        let seed = self.seed
        let chat = LiveChatSession(client: client, account: client.account, profile: "default", storedSessionId: nil,
                                   title: "Thread", head: nil, cache: makeTempCache(), resolveSessionId: {
            let made = try await SessionCreate.call(client, profile: "default", ["idempotency_key": "thread-demo"],
                                                     timeout: .seconds(2), threadSeed: seed)
            return made["session_id"]!.string!
        }, startsNew: true, frameMode: .manual)
        chat.pendingThreadSeed = seed
        defer { chat.stopObserving(); chat.stopListening() }
        chat.start()
        chat.send("Which color?", display: nil)
        #expect(await waitUntil { chat.acceptedSends == 1 })
        let create = try #require(client.calls("session.create").first?.params)
        let wire = AuthorityWire.adapt("session.create", create, authority: authority).params
        let submit = try #require(client.calls("prompt.submit").first?.params)
        #expect(submit["text"]?.string == "Which color?")
        if authority {
            #expect(wire["messages"] == nil)
            #expect(wire["request_id"]?.string == "thread-demo")
            #expect(wire["source"]?.string == "gui")
            #expect(submit["api_text"]?.string == ThreadSeed.apiText("Which color?", rows: seed))
        } else {
            #expect(create["messages"] == .array(ThreadSeed.params(seed)))
            #expect(submit["api_text"] == nil)
        }
        #expect(chat.messages.filter { $0.role == .user }.map(\.plainText) == ["Which color?"])
        #expect(chat.pendingThreadSeed.isEmpty)
    }

    @Test func refusedCreateIsNotRetriedAndReturnsDraft() async throws {
        let client = FakeGatewayClient(ready: ["session_authority": true])
        client.onCall { _, _ in
            throw RPCError(code: 4001, message: "invalid_params", data: ["reason": "invalid_params", "field": "params.messages", "detail": "unknown create field"])
        }
        let chat = LiveChatSession(client: client, account: client.account, profile: "demo-thread", storedSessionId: nil,
                                   title: "Thread", head: nil, cache: makeTempCache(), resolveSessionId: {
            _ = try await SessionCreate.call(client, profile: "demo-thread", [:], timeout: .seconds(2))
            return "unexpected"
        }, startsNew: true, frameMode: .manual)
        var returned: [String] = []
        chat.onDraftReturned = { text, _ in returned.append(text) }
        defer { chat.stopObserving(); chat.stopListening() }
        chat.start()
        chat.send("Keep this demo draft", display: nil)
        #expect(await waitUntil { !returned.isEmpty })
        for _ in 0..<35 { _ = await chat.ensureStoredId(); chat.beginOpen(failedOpen: true) }
        client.setConnection(.offline(reason: "demo"))
        client.setConnection(.ready)
        try await Task.sleep(for: .milliseconds(150))
        #expect(client.calls("session.create").count == 1)
        #expect(client.calls("prompt.submit").isEmpty)
        #expect(returned == ["Keep this demo draft"])
        #expect(chat.threadProblem != nil)
        #expect(chat.createRefusal?.data?["field"]?.string == "params.messages")
    }

    @Test func invalidParamsDoesNotRetryWithoutDefaultFolder() async throws {
        let client = FakeGatewayClient()
        DefaultProjectFolder.set("/demo/missing", account: client.account.id, profile: "demo-thread")
        DefaultProjectFolder.activeAccount = client.account.id
        defer {
            DefaultProjectFolder.set(nil, account: client.account.id, profile: "demo-thread")
            DefaultProjectFolder.activeAccount = nil
        }
        client.onCall { _, _ in throw RPCError(code: 4001, message: "invalid_params", data: nil) }
        do {
            _ = try await SessionCreate.call(client, profile: "demo-thread", [:], timeout: .seconds(1))
            Issue.record("create should refuse")
        } catch { #expect(SessionCreate.isInvalidParams(try #require(error as? RPCError))) }
        #expect(client.calls("session.create").count == 1)
    }

    @Test func failureDiagnosticsContainMetadataNotSeedOrParameterValues() {
        let error = RPCError(code: 4001, message: "invalid_params", data: ["field": "params.messages", "detail": "unknown create field"])
        let log = SessionCreate.failureMetadata(params: ["messages": .array(ThreadSeed.params(seed)), "api_key": "demo-secret"], seed: seed, error: error)
        #expect(log.contains("keys=[api_key,messages]"))
        #expect(log.contains("seed_rows=2 roles=[user,assistant]"))
        #expect(log.contains("field=params.messages detail=unknown create field"))
        #expect(!log.contains("kite") && !log.contains("demo-secret"))
    }
}
