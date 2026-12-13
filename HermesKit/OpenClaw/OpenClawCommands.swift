// The gateway's text commands are scoped to the current OpenClaw session. Keep the native
// spellings and descriptions, including when a Hermes command has the same name.
import Foundation

nonisolated struct OpenClawCommands: Equatable, Sendable {
    private(set) var sections: [SlashCatalog.Section] = []
    private var takesArguments: Set<String> = []
    private var choices: [String: [ComposerDrawerModel.Item]] = [:]

    init(_ entries: [JSONValue]) {
        var seen = Set<String>()
        func add(_ command: String, _ description: String, group: String, arguments: Bool, skill: Bool = false, aliases: [String] = []) {
            guard seen.insert(command).inserted else { return }
            if arguments { takesArguments.insert(command) }
            let row = SlashCatalog.Row(command: command, description: description, skill: skill, aliases: aliases)
            if let index = sections.firstIndex(where: { $0.title == group }) {
                sections[index].rows.append(row)
            } else {
                sections.append(.init(title: group, rows: [row]))
            }
        }
        // These open HQ controls even on a gateway without commands.list.
        add("/new", "Start a new chat with this agent", group: "Chat", arguments: false)
        add("/model", "Choose a model for this chat", group: "Chat", arguments: false)
        add("/btw", "Ask a side question without interrupting the reply", group: "Chat", arguments: true)
        add("/stop", "Stop the current reply", group: "Chat", arguments: false)
        add("/help", SlashCatalog.helpDescription, group: "Chat", arguments: false)
        for entry in entries where entry["scope"]?.string != "native" {
            let spellings = entry["textAliases"]?.array?.compactMap(\.string) ?? []
            let aliases = (spellings.isEmpty ? [entry["name"]?.string].compactMap { $0 } : spellings).compactMap { raw -> String? in
                let name = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
                guard !name.isEmpty, name.count <= 200, !name.contains(where: { $0.isWhitespace || $0 == "/" }) else { return nil }
                return "/" + name.lowercased()
            }
            guard let command = aliases.first else { continue }
            guard !seen.contains(command), !["/commands", "/side", "/clear", "/reset"].contains(command) else { continue }
            let skill = entry["source"]?.string == "skill"
            let category = RosterText.trimmed(entry["category"])?.capitalized ?? "Commands"
            let args = entry["args"]?.array ?? []
            let description = RosterText.trimmed(entry["description"]) ?? RosterText.trimmed(entry["skillDisplayName"]) ?? ""
            add(command, description, group: skill ? "Skills" : category,
                arguments: skill || entry["acceptsArgs"]?.bool == true || !args.isEmpty, skill: skill, aliases: Array(aliases.dropFirst()))
            if let options = args.first?["choices"]?.array {
                let items = options.compactMap { option -> ComposerDrawerModel.Item? in
                    guard let value = RosterText.trimmed(option["value"]), !value.contains(where: \.isNewline) else { return nil }
                    let label = RosterText.trimmed(option["label"])
                    return .init(text: value, display: label, meta: label == value ? "" : value, kind: nil)
                }
                for alias in aliases where choices[alias] == nil { choices[alias] = items }
            }
        }
    }

    func pick(_ command: String) -> SlashCatalog.PickAction {
        if command == "/model" { return .models }
        return takesArguments.contains(command) ? .insert : .send
    }

    func options(for text: String) -> ComposerDrawerModel.Answer? {
        guard let space = text.firstIndex(where: \.isWhitespace),
              let options = choices[text[..<space].lowercased()] else { return nil }
        let argument = text[space...].trimmingCharacters(in: .whitespaces)
        guard !argument.contains(where: \.isWhitespace) else { return nil }
        let matches = options.filter { argument.isEmpty || $0.text.localizedCaseInsensitiveContains(argument)
            || $0.display?.localizedCaseInsensitiveContains(argument) == true }
        return .init(items: matches, replaceFrom: text[..<space].unicodeScalars.count + 1)
    }
}

extension LiveChatSession {
    func openClawCommands() async throws -> CommandsCatalog {
        var params: [String: JSONValue] = ["scope": "text", "includeArgs": true]
        if !profile.isEmpty { params["agentId"] = .string(profile) }
        if let key = readSessionId ?? storedSessionId ?? runtimeSessionId, !key.isEmpty {
            params["sessionKey"] = .string(key)
        }
        var catalog = CommandsCatalog()
        do {
            let result = try await client.openClawNativeRequest("commands.list", params: .object(params), timeout: .seconds(12))
            guard let commands = result["commands"]?.array else { throw MenusError("OpenClaw sent an unreadable command list.") }
            catalog.openClaw = OpenClawCommands(commands)
        } catch where OpenClawErrors.isUnknownMethod(error) {
            catalog.openClaw = OpenClawCommands([])
        }
        return catalog
    }
}
