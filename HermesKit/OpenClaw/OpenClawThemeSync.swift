// Pure OpenClaw 2026.10.2 Themes RPC client (`themes.list`, `themes.get`, `themes.set`, `themes.import`).
// Sync is strictly opt-in (`isSyncEnabled` defaults to `false`) so HQ never unexpectedly overwrites the owner's
// Control UI theme on other devices.

import Foundation

nonisolated struct OpenClawThemeDescriptor: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var source: String // "builtin" | "plugin" | "user"
    var description: String?
}

nonisolated struct OpenClawThemeCatalog: Equatable, Sendable {
    var currentId: String?
    var currentMode: String?
    var themes: [OpenClawThemeDescriptor]
}

nonisolated enum OpenClawThemeSync {
    static let enabledDefaultsKey = "HQOpenClawThemeSyncEnabled"

    static var isSyncEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
    }

    static func list(client: any GatewayClient, timeout: Duration = .seconds(15)) async throws -> OpenClawThemeCatalog {
        let res = try await client.openClawNativeRequest("themes.list", params: .object([:]), timeout: timeout)
        let currentId = RosterText.trimmed(res["current"]?["id"] ?? res["theme"]?["id"])
        let currentMode = RosterText.trimmed(res["current"]?["mode"])
        let themes: [OpenClawThemeDescriptor] = (res["themes"]?.array ?? []).compactMap { row in
            guard let id = RosterText.trimmed(row["id"]), !id.isEmpty else { return nil }
            let name = RosterText.trimmed(row["name"] ?? row["label"]) ?? id
            let source = RosterText.trimmed(row["source"]) ?? (id.hasPrefix("user/") ? "user" : "builtin")
            return OpenClawThemeDescriptor(
                id: id,
                name: name,
                source: source,
                description: RosterText.trimmed(row["description"])
            )
        }
        return OpenClawThemeCatalog(currentId: currentId, currentMode: currentMode, themes: themes)
    }

    static func get(client: any GatewayClient, id: String, timeout: Duration = .seconds(15)) async throws -> JSONValue {
        try await client.openClawNativeRequest("themes.get", params: .object(["id": .string(id)]), timeout: timeout)
    }

    static func set(
        client: any GatewayClient,
        id: String? = nil,
        mode: String? = nil,
        accent: String? = nil,
        fontUi: String? = nil,
        fontChat: String? = nil,
        timeout: Duration = .seconds(15)
    ) async throws -> JSONValue {
        var params: [String: JSONValue] = [:]
        if let id, !id.isEmpty { params["id"] = .string(id) }
        if let mode, ["system", "light", "dark"].contains(mode) { params["mode"] = .string(mode) }
        var appearance: [String: JSONValue] = [:]
        if let accent { appearance["accent"] = accent.isEmpty ? .null : .string(accent) }
        if let fontUi { appearance["fontUi"] = fontUi.isEmpty ? .null : .string(fontUi) }
        if let fontChat { appearance["fontChat"] = fontChat.isEmpty ? .null : .string(fontChat) }
        if !appearance.isEmpty { params["appearance"] = .object(appearance) }
        return try await client.openClawNativeRequest("themes.set", params: .object(params), timeout: timeout)
    }

    static func importTheme(
        client: any GatewayClient,
        localId: String,
        definition: JSONValue,
        apply: Bool = true,
        mode: String? = nil,
        timeout: Duration = .seconds(20)
    ) async throws -> JSONValue {
        let cleaned = localId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleaned.range(of: #"^[a-z0-9][a-z0-9_-]{0,63}$"#, options: .regularExpression) != nil else {
            throw RPCError(code: -32602, message: "Theme ID must match ^[a-z0-9][a-z0-9_-]*$ (1–64 chars).", data: nil)
        }
        var params: [String: JSONValue] = [
            "id": .string(cleaned),
            "definition": definition,
            "apply": .bool(apply),
        ]
        if let mode, ["system", "light", "dark"].contains(mode) {
            params["mode"] = .string(mode)
        }
        return try await client.openClawNativeRequest("themes.import", params: .object(params), timeout: timeout)
    }

    /// Maps an HQ OpenClaw skin ID (`"oc-claw"`) to OpenClaw Control UI theme ID (`"claw"`).
    static func gatewayThemeId(fromLocalSkinId skinId: String) -> String {
        if skinId.hasPrefix("oc-") { return String(skinId.dropFirst(3)) }
        return skinId
    }

    /// Maps an OpenClaw Control UI theme ID (`"claw"`) to matching local HQ skin ID (`"oc-claw"`).
    static func matchingLocalSkinId(forGatewayThemeId gatewayId: String) -> String? {
        let bare = gatewayId.hasPrefix("oc-") ? String(gatewayId.dropFirst(3)) : gatewayId
        let candidates = [gatewayId, "oc-\(bare)", bare]
        return SkinCatalog.list(for: .openClaw).first(where: { skin in
            candidates.contains(where: { $0.caseInsensitiveCompare(skin.id) == .orderedSame || $0.caseInsensitiveCompare(skin.label) == .orderedSame })
        })?.id
    }
}
