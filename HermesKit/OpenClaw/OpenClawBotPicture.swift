// OpenClaw stores a bot picture on the agent's identity. users.setAvatar changes the signed-in person.

import Foundation

nonisolated enum OpenClawBotPicture {
    private static func agentID(_ params: JSONValue) throws -> String {
        guard let id = RosterText.nonBlank(params["name"]?.string), params["asset"] == "avatar" else {
            throw RPCError(code: -32602, message: "Expected an agent name and avatar asset.", data: nil)
        }
        return id
    }

    private static func identity(_ id: String, on client: any OpenClawNativeRPC, timeout: Duration) async throws -> JSONValue {
        let identity = try await client.openClawRequest("agent.identity.get", params: ["agentId": .string(id)],
                                                        timeout: timeout, requestId: nil)
        guard identity.object != nil, (identity["agentId"]?.string ?? id) == id else {
            throw RPCError(code: -32603, message: "OpenClaw didn’t return this agent’s identity.", data: nil)
        }
        return identity
    }

    /// Native clients get inline images, including for workspace files. Never follow an agent-provided URL or path.
    static func imageDataURL(_ identity: JSONValue?) -> String? {
        for key in ["avatar", "avatarUrl"] {
            if let value = identity?[key]?.string, value.hasPrefix("data:image/") { return value }
        }
        return nil
    }

    static func get(_ params: JSONValue, on client: any OpenClawNativeRPC, timeout: Duration) async throws -> JSONValue {
        let id = try agentID(params)
        let current = try await identity(id, on: client, timeout: timeout)
        guard let image = imageDataURL(current) else { return ["found": false] }
        return ["found": true, "data": .string(image)]
    }

    static func set(_ params: JSONValue, on client: any OpenClawNativeRPC, timeout: Duration) async throws -> JSONValue {
        let id = try agentID(params)
        let avatar: String
        let size: Int
        if params["clear"] == true {
            // OpenClaw ignores empty identity fields. Replace the image with its native text fallback so it
            // disappears from both the agent config and IDENTITY.md without changing the name or emoji.
            let current = try await identity(id, on: client, timeout: timeout)
            let emoji = RosterText.nonBlank(current["emoji"]?.string)
            let name = RosterText.nonBlank(current["name"]?.string) ?? id
            // A leading slash or tilde in a display name would be interpreted as a file path.
            avatar = String(HeadRecord.cleanGlyph(.string(emoji ?? name)).prefix(1))
            size = 0
        } else {
            guard let data = params["data"]?.string, data.hasPrefix("data:image/"),
                  let bytes = BotPicture.bytes(of: data), !bytes.isEmpty else {
                throw RPCError(code: 4070, message: "Expected a picture data URL.", data: nil)
            }
            guard bytes.count <= 2 * 1024 * 1024 else {
                throw RPCError(code: 4069, message: "The agent picture exceeds 2 MB.", data: nil)
            }
            avatar = data
            size = bytes.count
        }
        let reply = try await client.openClawRequest("agents.update", params: ["agentId": .string(id), "avatar": .string(avatar)],
                                                     timeout: timeout, requestId: nil)
        guard reply["ok"] == true, (reply["agentId"]?.string ?? id) == id else {
            throw RPCError(code: -32603, message: "OpenClaw didn’t confirm the picture change.", data: nil)
        }
        return ["ok": true, "asset": "avatar", "size": .number(Double(size))]
    }
}
