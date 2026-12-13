import Foundation
import Testing
@testable import HermesHQNative

@MainActor
struct OpenClawBotPictureTests {
    @Test func uploadTargetsOnlyTheNamedAgentAndReadsItsImage() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("agents.update") { _, _ in ["ok": true, "agentId": "wren"] }
        client.on("agent.identity.get") { [photo = PhotoTest.photoA] _, _ in ["agentId": "wren", "avatar": .string(photo)] }
        let write: JSONValue = ["name": "wren", "asset": "avatar", "data": .string(PhotoTest.photoA)]
        let saved = try await OpenClawBotPicture.set(write, on: client, timeout: .seconds(2))
        #expect(saved["ok"] == true)
        let read = try await OpenClawBotPicture.get(["name": "wren", "asset": "avatar"], on: client, timeout: .seconds(2))
        #expect(read == ["found": true, "data": .string(PhotoTest.photoA)])
        let calls = client.recordedCalls
        #expect(calls.map(\.method) == ["agents.update", "agent.identity.get"])
        #expect(calls.first?.params == ["agentId": "wren", "avatar": .string(PhotoTest.photoA)])
        #expect(calls.last?.params == ["agentId": "wren"])
    }

    @Test func clearRestoresEmojiAndTextAndURLsAreNotImages() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("agent.identity.get") { [photo = PhotoTest.photoA] _, _ in ["name": "Wren", "emoji": "🧭", "avatar": .string(photo)] }
        client.on("agents.update") { _, _ in ["ok": true, "agentId": "wren"] }
        let clear: JSONValue = ["name": "wren", "asset": "avatar", "clear": true]
        _ = try await OpenClawBotPicture.set(clear, on: client, timeout: .seconds(2))
        #expect(client.recordedCalls.last?.params == ["agentId": "wren", "avatar": "🧭"])
        client.on("agent.identity.get") { _, _ in ["name": "/Wren"] }
        _ = try await OpenClawBotPicture.set(clear, on: client, timeout: .seconds(2))
        #expect(client.recordedCalls.last?.params == ["agentId": "wren", "avatar": "W"])
        for avatar in ["🧭", "W", "https://example.com/a.png", "avatars/wren.png"] {
            client.on("agent.identity.get") { _, _ in ["avatar": .string(avatar)] }
            let read = try await OpenClawBotPicture.get(["name": "wren", "asset": "avatar"], on: client, timeout: .seconds(2))
            #expect(read == ["found": false])
        }
        #expect(OpenClawBotPicture.imageDataURL(["avatarUrl": .string(PhotoTest.mirror)]) == PhotoTest.mirror)
    }

    @Test func invalidOrUnconfirmedUploadsCannotSucceed() async {
        let client = FakeOpenClawNativeClient()
        for params: JSONValue in [
            ["asset": "avatar", "data": .string(PhotoTest.photoA)],
            ["name": "wren", "asset": "other", "data": .string(PhotoTest.photoA)],
            ["name": "wren", "asset": "avatar", "data": "https://example.com/a.png"]
        ] {
            await #expect(throws: RPCError.self) { try await OpenClawBotPicture.set(params, on: client, timeout: .seconds(2)) }
        }
        #expect(client.recordedCalls.isEmpty)

        let write: JSONValue = ["name": "wren", "asset": "avatar", "data": .string(PhotoTest.photoA)]
        client.on("agents.update") { _, _ in ["ok": false] }
        await #expect(throws: RPCError.self) { try await OpenClawBotPicture.set(write, on: client, timeout: .seconds(2)) }
        client.on("agents.update") { _, _ in ["ok": true, "agentId": "otto"] }
        await #expect(throws: RPCError.self) { try await OpenClawBotPicture.set(write, on: client, timeout: .seconds(2)) }
    }

    @Test func openClawRefusalsDontSuggestUpdatingHermes() {
        let missing = OpenClawErrorPayload(code: "NOT_FOUND", message: "Agent not found", details: nil)
        let unsupported = OpenClawErrorPayload(code: "UNKNOWN_METHOD", message: "Unknown method", details: nil)
        let disabled = OpenClawErrorPayload(code: "FORBIDDEN", message: "Denied", details: ["code": "UPLOADS_DISABLED"])
        let restricted = OpenClawErrorPayload(code: "FORBIDDEN", message: "Denied", details: ["code": "MISSING_SCOPE"])
        #expect(BotPictureWords.reason(missing.toRPCError()) == "Agent not found")
        #expect(BotPictureWords.reason(unsupported.toRPCError()).contains("OpenClaw"))
        #expect(BotPictureWords.reason(disabled.toRPCError()).contains("turned off"))
        #expect(BotPictureWords.reason(restricted.toRPCError()).contains("admin access"))
    }

    @Test func rosterNoticesNewImageWithoutKeepingBase64OrRefetchingOwnUpload() async throws {
        let gateway = PhotoGateway(avatars: ["wren": PhotoTest.photoB])
        let store = BotPhotoStore(client: gateway.client, account: gateway.client.account, cacheDirectory: BotsTest.tempDirectory(), timing: .fast)
        store.start()
        defer { store.stop() }
        func rows(_ image: String) throws -> [RosterProfile] {
            let agent: JSONValue = ["id": "wren", "identity": ["avatarUrl": .string(image)]]
            return try RosterSnapshot.decode(OpenClawTranslation.profilesList(agentsPayload: ["agents": [agent]])).profiles
        }
        await store.adopt("wren", dataURL: PhotoTest.photoA)
        let first = try rows(PhotoTest.photoA)
        #expect(first.first?.raw["avatar_url"] == nil)
        #expect(first.first?.raw["avatar_fingerprint"]?.string == store.fingerprint(for: "wren"))
        store.rowsArrived(first, order: ["wren"], issuedAt: Date())
        #expect(store.isIdle)
        let next = try rows(PhotoTest.photoB)
        store.rowsArrived(next, order: ["wren"], issuedAt: Date())
        await BotsTest.waitUntil { store.isIdle }
        #expect(gateway.fetches == ["wren"])
        #expect(store.fingerprint(for: "wren") == next.first?.raw["avatar_fingerprint"]?.string)
    }
}
