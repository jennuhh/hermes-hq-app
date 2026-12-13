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
    var readOnly: Bool

    /// A mutation returns the active selection in `current`. Its `theme` describes the saved
    /// theme, which can be different when importing without applying. Keep the rest of the list.
    init(response: JSONValue, updating previous: Self? = nil) {
        func descriptor(_ row: JSONValue) -> OpenClawThemeDescriptor? {
            guard let id = RosterText.trimmed(row["id"]) else { return nil }
            let source = RosterText.trimmed(row["source"])
                ?? (id.hasPrefix("user/") ? "user" : id.contains("/") ? "plugin" : "builtin")
            return OpenClawThemeDescriptor(
                id: id, name: RosterText.trimmed(row["name"] ?? row["label"]) ?? id,
                source: source, description: RosterText.trimmed(row["description"])
            )
        }
        let current = response["current"]
        currentId = RosterText.trimmed(current?["id"]) ?? previous?.currentId
        currentMode = RosterText.trimmed(current?["mode"]) ?? previous?.currentMode
        readOnly = RosterText.trimmed(current?["scope"]).map { $0 == "gateway" } ?? previous?.readOnly ?? false
        var seen = Set<String>()
        themes = response["themes"]?.array?.compactMap(descriptor).filter { seen.insert($0.id).inserted }
            ?? previous?.themes ?? []
        if let saved = response["theme"].flatMap(descriptor) {
            if previous == nil, currentId == nil { currentId = saved.id }
            if let index = themes.firstIndex(where: { $0.id == saved.id }) {
                themes[index] = saved
            } else {
                themes.append(saved)
            }
        }
    }

    var localSkin: Skin? {
        guard let currentId,
              !themes.contains(where: { $0.id == currentId && $0.source != "builtin" }),
              let id = OpenClawThemeSync.matchingLocalSkinId(forGatewayThemeId: currentId) else { return nil }
        return SkinCatalog.skin(id, on: .openClaw)
    }

    var currentName: String? {
        themes.first { $0.id == currentId }?.name ?? localSkin?.label ?? currentId
    }
}

nonisolated enum OpenClawThemeSync {
    static let enabledDefaultsKey = "HQOpenClawThemeSyncEnabled"

    static var isSyncEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
    }

    static func list(client: any GatewayClient, timeout: Duration = .seconds(15)) async throws -> OpenClawThemeCatalog {
        let res = try await client.openClawNativeRequest("themes.list", params: .object([:]), timeout: timeout)
        return OpenClawThemeCatalog(response: res)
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

    static func importID(_ value: String) -> String? {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return id.range(of: #"^[a-z0-9][a-z0-9_-]{0,63}$"#, options: .regularExpression) == nil ? nil : id
    }

    static func importTheme(
        client: any GatewayClient,
        localId: String,
        definition: JSONValue,
        apply: Bool = true,
        mode: String? = nil,
        timeout: Duration = .seconds(20)
    ) async throws -> JSONValue {
        guard let cleaned = importID(localId) else {
            throw RPCError(code: -32602, message: "Use 1–64 letters or digits, with optional hyphens or underscores after the first character.", data: nil)
        }
        var params: [String: JSONValue] = [
            "id": .string(cleaned),
            "definition": definition,
            "apply": .bool(apply),
        ]
        // The gateway rejects a mode on a save-only import. Omit a mismatched mode on
        // one-palette imports so OpenClaw can choose the supported mode itself.
        if apply, let mode, mode == "system" || (["light", "dark"].contains(mode) && definition[mode]?.object != nil) {
            params["mode"] = .string(mode)
        }
        return try await client.openClawNativeRequest("themes.import", params: .object(params), timeout: timeout)
    }

    /// Maps an HQ OpenClaw skin ID (`"oc-claw"`) to OpenClaw Control UI theme ID (`"claw"`).
    static func gatewayThemeId(fromLocalSkinId skinId: String) -> String? {
        guard SkinCatalog.skin(skinId, on: .openClaw) != nil else { return nil }
        return String(skinId.dropFirst(3))
    }

    /// A profile change can also be a language, sound or notification preference.
    static func affectsTheme(_ event: OpenClawServerEvent) -> Bool {
        guard let keys = event.payload["keys"]?.array else { return true }
        return keys.compactMap(\.string).contains {
            $0 == "ui.theme" || $0 == "ui.themeMode" || $0.hasPrefix("ui.themeDefinition.")
        }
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
