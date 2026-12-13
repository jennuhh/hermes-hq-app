// Session-authority conveniences. Legacy dispatch remains in SlashRunner.
import Foundation

nonisolated enum AuthorityConvenienceSlash {
    static let commands: Set<String> = ["/branch", "/fork", "/resume", "/tools", "/reload",
                                        "/fast", "/insights", "/toolsets", "/cron", "/kanban", "/curator"]
    static let executor: Set<String> = ["/fast", "/insights", "/toolsets", "/cron", "/kanban", "/curator"]

    static func refusal(_ name: String, arg: String) -> String? {
        let words = arg.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        switch name {
        case "/tools": return words.isEmpty || words == ["list"] ? nil : "Use /tools list here. Tool changes aren’t available through slash commands."
        case "/reload": return words == ["skills"] || words == ["mcp"] ? nil : "Use /reload skills or /reload mcp here."
        case "/cron": return words.isEmpty || words == ["list"] ? nil : "Use /cron list here. Scheduled-task changes aren’t available through slash commands."
        case "/curator": return words.isEmpty || words == ["status"] ? nil : "Use /curator status here. Maintenance changes aren’t available through slash commands."
        case "/kanban":
            // Deliberately conservative: accept only explicit read verbs, never guess through flags or quoting.
            let reads: Set<String> = ["help", "--help", "-h", "?", "list", "ls", "show", "stats", "assignees", "context", "runs", "log", "diagnostics", "diag"]
            return words.isEmpty || reads.contains(words[0]) ? nil : "Only read-only /kanban commands are available here."
        default: return nil
        }
    }

    static func surface(_ command: String, catalog: CommandsCatalog?) -> SlashSpec? {
        guard catalog?.sessionAuthority == true else { return nil }
        let name = SlashCatalog.normalize(command)
        guard commands.contains(name) else { return nil }
        if executor.contains(name) {
            guard SlashCatalog.catalogMeta(name, catalog: catalog)?.slashExec == true else { return nil }
            return SlashSpec(name: name, surface: .exec)
        }
        return SlashSpec(name: name, surface: .action("authorityConvenience"), argumentMode: "text")
    }

    static func render(_ result: JSONValue, method: String) -> String {
        if method == "tools.show", let sections = result["sections"]?.array {
            var lines = ["Tools: \(result["total"]?.int ?? 0)"]
            for section in sections {
                lines.append(section["name"]?.string ?? "Tools")
                for tool in section["tools"]?.array ?? [] {
                    lines.append("  \(tool["name"]?.string ?? "") — \(tool["description"]?.string ?? "")")
                }
            }
            return lines.joined(separator: "\n")
        }
        if method == "reload.mcp" {
            if let message = result["message"]?.nonEmptyString { return message }
            if let status = result["status"]?.nonEmptyString { return "MCP reload: \(status)." }
        }
        let text = SlashResults.render(result)
        if !text.isEmpty { return text }
        if let message = result["message"]?.nonEmptyString { return message }
        if let status = result["status"]?.nonEmptyString { return status }
        return "\(method): no output"
    }
}

extension LiveChatSession {
    /// True only for commands this authority-specific dispatcher owns; never falls back to the executor.
    func performAuthorityConvenience(_ command: String, shown: String?) async -> Bool {
        guard !account.isOpenClaw, ModelMutation.isAuthority(client) else { return false }
        let (rawName, arg) = SlashCommand.parse(command)
        let name = "/" + rawName
        guard AuthorityConvenienceSlash.commands.contains(name) else { return false }
        if let refusal = AuthorityConvenienceSlash.refusal(name, arg: arg) {
            appendSlashRow(command: shown, output: refusal)
            return true
        }
        switch name {
        case "/branch", "/fork":
            guard !isRunning else {
                appendSlashRow(command: shown, output: "Wait for this reply to finish, then branch.")
                return true
            }
            guard let branch = menus.hooks.branch else {
                appendSlashRow(command: shown, output: "Couldn’t open a branched chat.")
                return true
            }
            await branch(arg.isEmpty ? nil : arg)
            return true
        case "/resume":
            if menus.hooks.openSessions?() != true {
                appendSlashRow(command: shown, output: "Couldn’t open the session picker.")
            }
            return true
        default: break
        }
        let out = SlashOutput(session: self, command: shown, placeholderAfter: menus.runningPlaceholderAfter,
                              running: SlashOutput.running, isExtension: false)
        do {
            let method: String
            var params: [String: JSONValue] = [:]
            switch name {
            case "/tools": method = "tools.show"
            case "/reload":
                method = arg == "skills" ? "skills.reload" : "reload.mcp"
                if arg == "mcp" { params["confirm"] = true }
            default:
                // Permission must come from this runtime. The profile's last catalog is
                // useful for offline discovery but may describe an entirely different chat.
                if runtimeSessionId == nil { try await resumeNow() }
                let key = commandsCatalogKey
                let catalog: CommandsCatalog
                if let cached = CommandsCatalogCache.shared.fresh(key), cached.sessionAuthority {
                    catalog = cached
                } else {
                    catalog = try await requestCommandsCatalog()
                    guard key == commandsCatalogKey, !Task.isCancelled else { throw CancellationError() }
                    CommandsCatalogCache.shared.store(catalog, for: key, profile: profile)
                }
                guard catalog.sessionAuthority, ModelMutation.isAuthority(client),
                      SlashCatalog.retiredNotice(name, catalog: catalog) == nil,
                      SlashCatalog.catalogMeta(name, catalog: catalog)?.slashExec == true else {
                    out.finish("\(name) isn’t allowed by this gateway’s command catalog.")
                    return true
                }
                if let refusal = SlashCatalog.authorityRefusal(command, catalog: catalog) {
                    out.finish(refusal)
                    return true
                }
                // Commands already offered as exec use the existing dispatcher unchanged.
                if SlashCatalog.resolve(name, catalog: catalog)?.surface == .exec,
                   SlashCatalog.catalogMeta(name, catalog: catalog)?.desktop == nil {
                    await runExec(name: rawName, arg: arg, command: command, out)
                    return true
                }
                method = "slash.exec"
                params["command"] = .string(String(command.dropFirst()))
                params["ask_owner"] = .string("slash:\(UUID().uuidString.lowercased())")
            }
            let request = params
            let result = try await sessionCall(method, timeout: .seconds(60), runtime: .resumeFirst) { _ in request }
            out.finish(AuthorityConvenienceSlash.render(result, method: method))
            if name == "/reload" {
                CommandsCatalogCache.shared.forget(account: account.id)
                _ = try? await loadCommandsCatalog(fresh: true)
            }
        } catch {
            out.finish("error: \(MenusError.text(error))")
        }
        return true
    }
}
