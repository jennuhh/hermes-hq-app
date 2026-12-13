// The slash dispatcher (spec 1x §8): a sent "/command" runs here instead of `prompt.submit` — the web's `runSlash`,
// `runExec`, `runRpc` and the action handlers (V:app/session/hooks/use-prompt-actions/slash.ts:230-1320), with the
// phone's decisions (§8.2): /help opens the Commands sheet, /model the Models sheet, desktop-only actions answer
// "isn't available in HQ Native yet". Output lands as slash rows (LiveChatSession+Menus.swift); /btw and /bg results
// land later (SideTasks.swift).

import Foundation

nonisolated enum SlashResults {
    /// `renderRpcResult` (V:…/use-prompt-actions/utils.ts:525-600) for the RPCs the phone routes to.
    static func render(_ response: JSONValue) -> String {
        guard let r = response.object else { return "" }
        if let summary = r["summary"]?.object, let headline = summary["headline"]?.string, !headline.isEmpty {
            var lines = ["\(summary["noop"]?.bool == true ? "" : "✓ ")\(headline)"]
            if let token = summary["token_line"]?.nonEmptyString { lines.append("  \(token)") }
            if let note = summary["note"]?.nonEmptyString { lines.append("  \(note)") }
            return lines.joined(separator: "\n")
        }
        if let status = r["status"]?.string, status == "queued" || status == "rejected" {
            let text = r["text"]?.string ?? ""
            if status == "queued" { return text.isEmpty ? "Steered next tool call" : "Steered · \"\(text)\" queued for next tool call" }
            return "Steer rejected — agent declined input"
        }
        if case .number(let killed)? = r["killed"] {
            let n = Int(killed)
            return n > 0 ? "Stopped \(n) background process\(n == 1 ? "" : "es")." : "No background processes to stop."
        }
        if let file = r["file"]?.string, !file.isEmpty { return "Saved transcript to \(file)" }
        if let output = r["output"]?.string, !output.isEmpty { return output }
        if r["total"] != nil || r["input"] != nil || r["output"] != nil || r["calls"] != nil {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            func n(_ key: String) -> String { f.string(from: NSNumber(value: r[key]?.double ?? 0)) ?? "0" }
            var lines = ["Usage: \(n("calls")) calls · \(n("input")) in / \(n("output")) out · \(n("total")) total"]
            for extra in [r["account_lines"], r["credits_lines"]] {
                for line in extra?.array ?? [] { if let s = line.string?.trimmingCharacters(in: .whitespaces), !s.isEmpty { lines.append(s) } }
            }
            return lines.joined(separator: "\n")
        }
        return ""
    }

    /// `/reasoning <arg>`'s `config.set` value and scope (V:lib/reasoning-slash.ts:20-41); nil = nothing to set.
    static func reasoningParams(_ arg: String) -> (value: String, scope: String?)? {
        var scope: String?
        var values: [String] = []
        for part in arg.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            switch part.lowercased() {
            case "--global", "-g", "global": scope = "global"
            case "--session", "-s", "session": scope = "session"
            default: values.append(part)
            }
        }
        return values.isEmpty ? nil : (values.joined(separator: " "), scope)
    }

    /// `parseCommandDispatch` (SH:slash.ts:85-116): a directive, or nil for a malformed or plain answer.
    static func directive(_ raw: JSONValue) -> JSONValue? {
        guard let row = raw.object, let type = row["type"]?.string else { return nil }
        switch type {
        case "alias": return row["target"]?.string != nil ? raw : nil
        case "exec", "plugin": return raw
        case "prefill", "send": return row["message"]?.string != nil ? raw : nil
        case "skill": return row["name"]?.string != nil ? raw : nil
        default: return nil
        }
    }

    static func isMissingMethod(_ error: any Error) -> Bool { (error as? RPCError)?.code == -32601 }

    static let notACommand = try! NSRegularExpression(pattern: #"not a quick/plugin/(?:bundle/)?skill command"#, options: [.caseInsensitive])
    static let queuedLine = "session busy — message queued to send when the current turn finishes"
    static let botChatTitle = "A bot's own chat keeps its name. Rename the bot instead."

    // MARK: /new, /compress (docs/spec/3x-composer.md §8.2, §8.3)

    static let newChatFailed = "Couldn’t start a new chat with this bot."
    static let compressWait = "Wait for this reply to finish, then compress."
    static let compressPending = "Compression is still running in the background."
    static let compressTimedOut = "Couldn’t compress: your gateway didn’t answer in time."
    /// Above the gateway's own wait for a compute host's compress (its ceiling + 30 s, capped at 630 s), after which it
    /// answers `pending` rather than an error; the desktop waits as long (V:…/use-prompt-actions/slash.ts:88-95).
    static let compressTimeout: Duration = .seconds(660)

    /// The running row: "Compressing context…" or "Compressing context for: <topic>…".
    static func compressing(topic: String) -> String {
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return topic.isEmpty ? "Compressing context…" : "Compressing context for: \(topic)…"
    }

    /// `session.compress`'s answer as the result row (H:tui_gateway/methods_session.py `_compress_live`,
    /// `_compress_via_compute_host`; the summary from agent/manual_compression_feedback.py).
    static func compressText(_ result: JSONValue) -> String {
        let r = result.object ?? [:]
        let status = r["status"]?.string
        if status == "pending" { return compressPending }
        if status == "preview" { return (r["lines"]?.array ?? []).compactMap(\.string).joined(separator: "\n") }
        if r["lock_held"]?.bool == true { return r["message"]?.nonEmptyString ?? "Another compression is already running for this chat." }
        let summary = r["summary"]?.object
        let headline = summary?["headline"]?.nonEmptyString
        if status == "aborted" || summary?["aborted"]?.bool == true { return headline ?? "Compression was stopped." }
        let removed = r["removed"]?.int
        if summary?["noop"]?.bool == true || (headline == nil && removed == 0) { return headline ?? "Nothing to compress." }
        if let headline {
            return [headline, summary?["token_line"]?.nonEmptyString, summary?["note"]?.nonEmptyString].compactMap { $0 }.joined(separator: "\n")
        }
        if let output = r["host_ack"]?["output"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty { return output }
        let n = removed ?? 0
        return n > 0 ? "Compressed \(n) message\(n == 1 ? "" : "s")." : "Nothing to compress."
    }

    /// A failed `session.compress` (−32601 goes to the exec path before this).
    static func compressError(_ error: any Error) -> String {
        if let rpc = error as? RPCError {
            if rpc.code == 4009 || SessionWrite.isBusy(rpc) { return compressWait }
            if rpc.isTimeout { return compressTimedOut }
            if ModelMutation.isFenceRefusal(rpc) { return "This chat changed while compressing. Try again." }
            if (rpc.data?["reason"]?.string ?? rpc.message) == "unsupported_compress_options" {
                return "Couldn’t compress: these options aren’t supported by your gateway. Use /compress here [N] instead."
            }
        }
        let message = MenusError.text(error)
        return "Couldn’t compress: \(message.count > 160 ? String(message.prefix(159)) + "…" : message)"
    }
}

extension LiveChatSession: ChatSlashRunning {
    var slashHooks: ChatSlashHooks {
        get { menus.hooks }
        set { menus.hooks = newValue }
    }

    func runSlash(_ text: String) {
        Task { [weak self] in await self?.performSlash(text, recordInput: true) }
    }

    /// The whole dispatcher: resolve the command's surface, then act on it (spec 1x §8.2). `recordInput` false for an
    /// alias's re-run: its output rows carry no command.
    func performSlash(_ commandText: String, recordInput: Bool) async {
        let command = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        let (name, arg) = SlashCommand.parse(command)
        guard !name.isEmpty else {
            // "/" or "/ words": hand the words back, and say why nothing ran.
            if !command.drop(while: { $0 == "/" }).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                menus.hooks.prefill?(command)
            }
            appendSlashRow(command: nil, output: "empty slash command")
            return
        }
        let shown: String? = recordInput ? "/\(name)" : nil
        // Keep HQ's navigation and side-chat actions. Other OpenClaw text commands are
        // real chat sends, including skills and /status, /think, /reasoning and /usage.
        // A same-named Hermes action could otherwise change an unrelated setting.
        if client.account.isOpenClaw {
            switch name {
            case "btw", "side", "new", "clear", "reset", "stop", "help", "commands", "title": break
            case "model" where arg.isEmpty, "compact" where arg.isEmpty, "compress" where arg.isEmpty: break
            default:
                send(command)
                return
            }
        }
        var catalog = latestCommandsCatalog
        if !account.isOpenClaw, ModelMutation.isAuthority(client) {
            // Local controls (especially Stop) must not wait for command discovery.
            if catalog == nil, SlashCatalog.resolve(command, catalog: nil) == nil,
               name != "steer", name != "s", !AuthorityConvenienceSlash.commands.contains("/" + name) {
                catalog = try? await loadCommandsCatalog()
            }
            if catalog == nil { catalog = CommandsCatalog() }
            catalog?.sessionAuthority = true
        }
        // [v0.23.6] Retired commands answer the backend's redirect notice and run nothing.
        if let retiredNotice = SlashCatalog.retiredNotice("/\(name)", catalog: catalog) {
            appendSlashRow(command: shown, output: retiredNotice)
            return
        }
        if catalog?.sessionAuthority == true {
            let canonical = SlashCatalog.canonical(command, catalog: catalog)
            // A catalog alias must obey the same read-only verbs as its canonical command.
            let route = AuthorityConvenienceSlash.commands.contains("/" + name) ? "/" + name : canonical
            if AuthorityConvenienceSlash.commands.contains(route),
               await performAuthorityConvenience(route + (arg.isEmpty ? "" : " " + arg), shown: shown) { return }
        }
        if SlashCatalog.nativeUnsupported.contains(name) {
            appendSlashRow(command: shown, output: "/\(name) isn't available in \(AppIdentity.current.displayName) yet.")
            return
        }
        // A bot's own chat keeps its "Bot Chat" title: renaming it would start the bot over in a new, empty chat (the
        // reason ⋯ offers no Rename there, spec 1x §4.1).
        if SlashCatalog.canonical(command, catalog: catalog) == "/title", !arg.isEmpty, isBotChat {
            appendSlashRow(command: shown, output: SlashResults.botChatTitle)
            return
        }
        if let refusal = SlashCatalog.authorityRefusal(command, catalog: catalog) {
            appendSlashRow(command: shown, output: refusal)
            return
        }
        if catalog?.sessionAuthority == true, name == "steer" || name == "s" || SlashCatalog.canonical(command, catalog: catalog) == "/steer" {
            await slashAuthoritySteer(arg, shown: shown)
            return
        }
        let spec = SlashCatalog.resolve("/\(name)", catalog: catalog)
        let label = spec != nil ? "/\(name)" : "an unknown command"
        AppLog.trace("chat", "slash \(label) in \(logIds): surface \(spec.map { "\($0.surface)" } ?? "exec"), arg \(arg.isEmpty ? "none" : "\(arg.count) chars")")
        switch spec?.surface {
        case .unavailable(let reason)?:
            appendSlashRow(command: shown, output: SlashCatalog.unavailableMessage(reason, command: SlashCatalog.canonical("/\(name)", catalog: catalog)))
            return
        case .picker("model")?:
            menus.hooks.openModels?(arg.isEmpty ? nil : arg)
            return
        case .action("help")?:
            menus.hooks.openCommands?()
            return
        case .action("queue")?:
            slashQueue(arg, shown: shown)
            return
        case .action("btw")? where client.account.isOpenClaw:
            let targetKey = readSessionId ?? storedSessionId ?? runtimeSessionId ?? ""
            NotificationCenter.default.post(
                name: Notification.Name("hq.openClaw.openSideChat"),
                object: client,
                userInfo: [
                    "sessionKey": targetKey,
                    "title": title,
                    "question": arg,
                ]
            )
            return
        case .action("btw")? where arg.isEmpty:
            appendSlashRow(command: shown, output: SideTaskKind.btw.usage)
            return
        case .action("background")? where arg.isEmpty:
            appendSlashRow(command: shown, output: SideTaskKind.background.usage)
            return
        case .action("new")?:
            // A new chat with this bot in this one's place, the words after the command in its field; no output row.
            if menus.hooks.newChat?(arg) != true {
                appendSlashRow(command: shown, output: SlashResults.newChatFailed)
            }
            return
        case .action("compress")? where isRunning:
            appendSlashRow(command: shown, output: SlashResults.compressWait)
            return
        case .action("compress")? where menus.compressing:
            AppLog.trace("chat", "slash /\(name) in \(logIds): a compress is already running here; ignored")
            return
        case .picker?, .action("branch")?, .action("profile")?, .action("skin")?,
             .action("wake")?, .action("handoff")?, .action("browser")?, .action("journey")?, .action("pet")?, .action("hatch")?:
            appendSlashRow(command: shown, output: "/\(name) isn't available in \(AppIdentity.current.displayName) yet.")
            return
        default:
            break
        }
        let isExtension = SlashCatalog.isExtension("/\(name)", catalog: catalog)
        let compress = spec?.surface == .action("compress")
        if compress { menus.compressing = true }
        defer { if compress { menus.compressing = false } }
        let out = SlashOutput(session: self, command: shown, placeholderAfter: menus.runningPlaceholderAfter,
                              running: compress ? SlashResults.compressing(topic: arg) : SlashOutput.running,
                              isExtension: isExtension)
        out.logLabel = label
        // Every path from here talks to the chat's live session: resume it first (spec 1x §8.1).
        if runtimeSessionId == nil {
            do { try await resumeNow() } catch {
                AppLog.note("chat", "slash \(label): resume failed (\(LiveChatSession.logError(error)))")
                out.finish("error: Couldn’t reach this chat.")
                return
            }
        }
        switch spec?.surface {
        case .action("save")?: await slashSave(arg, out)
        case .action("stop")?: await slashStop(out)
        case .action("title")? where !arg.isEmpty: await slashTitle(arg, out)
        case .action("reasoning")?: await slashReasoning(name: name, arg: arg, command: command, out)
        case .action("yolo")?: await slashYolo(out)
        case .action("btw")?: await slashSide(.btw, name: name, arg: arg, command: command, out)
        case .action("background")?: await slashSide(.background, name: name, arg: arg, command: command, out)
        case .action("compress")?: await slashCompress(name: name, arg: arg, command: command, out)
        case .rpc(let method)?: await slashRPC(method, name: name, arg: arg, command: command, out)
        default: await runExec(name: name, arg: arg, command: command, out)
        }
    }

    /// /queue belongs to the composer. A gateway can list it without accepting it through slash.exec.
    private func slashQueue(_ arg: String, shown: String?) {
        // Keep CLI controls out of the bot's input. Ordinary requests like "list the files" stay intact.
        let words = arg.split(maxSplits: 3, whereSeparator: \.isWhitespace)
        let verb = words.first?.lowercased()
        let parameters = words.dropFirst()
        func isIndex(_ word: Substring) -> Bool { word.allSatisfy(\.isNumber) }
        let manage = switch verb {
        case "clear": parameters.isEmpty
        case "rm": parameters.count <= 1 && parameters.allSatisfy(isIndex)
        case "move": parameters.count <= 2 && parameters.allSatisfy(isIndex)
        case "edit": parameters.first.map(isIndex) ?? true
        default: false
        }
        let status = words.isEmpty || (verb == "list" && parameters.isEmpty)
        guard status || manage else {
            send(arg, mode: .queue)
            return
        }

        let count = serverQueuedMessages.count + queueCardMessages.count
        let summary = count == 0 ? "The queue is empty." : QueueWords.spokenHeader(count: count, paused: showsPausedQueue, running: isRunning) + "."
        if status {
            appendSlashRow(command: shown, output: summary + " Type /queue followed by a message.")
        } else {
            appendSlashRow(command: shown, output: count == 0 ? summary : "Manage queued messages above the message field.")
        }
    }

    // MARK: exec (`runExec`)

    func runExec(name: String, arg: String, command: String, _ out: SlashOutput) async {
        // Dedicated commands can reach this fallback after a missing RPC. The gateway's
        // executor permission still applies, including to the bare /title command.
        if let catalog = latestCommandsCatalog, catalog.sessionAuthority,
           SlashCatalog.catalogMeta(command, catalog: catalog)?.slashExec == false {
            out.finish("/\(name) isn’t available through the command executor on this gateway.")
            return
        }
        var execError: (any Error)?
        do {
            let line = String(command.drop(while: { $0 == "/" }))
            let askOwner = "slash:\(UUID().uuidString.lowercased())"
            let result = try await sessionCall("slash.exec", timeout: .seconds(60), runtime: .resumeFirst) { _ in
                ["command": .string(line), "ask_owner": .string(askOwner)]
            }
            if let directive = SlashResults.directive(result) {
                await handleDirective(directive, name: name, arg: arg, out)
                return
            }
            let output = result["output"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "/\(name): no output"
            if let warning = result["warning"]?.string, !warning.isEmpty {
                out.finish("warning: \(warning)\n\(output)")
            } else {
                out.finish(output)
            }
            return
        } catch {
            // Fall back to command.dispatch for skill/send/alias directives, keeping slash.exec's error.
            AppLog.trace("chat", "slash exec failed (\(LiveChatSession.logError(error))); trying command.dispatch")
            execError = error
        }
        do {
            let raw = try await sessionCall("command.dispatch", timeout: .seconds(60), runtime: .resumeFirst) { _ in
                ["name": .string(name), "arg": .string(arg)]
            }
            guard let directive = SlashResults.directive(raw) else {
                out.finish("error: invalid response: command.dispatch")
                return
            }
            await handleDirective(directive, name: name, arg: arg, out)
        } catch {
            let message = MenusError.text(error)
            if let execError, Rx.matches(SlashResults.notACommand, message) {
                out.finish("error: /\(name) failed: \(MenusError.text(execError))")
            } else {
                out.finish("error: \(message)")
            }
        }
    }

    private func handleDirective(_ d: JSONValue, name: String, arg: String, _ out: SlashOutput) async {
        let type = d["type"]?.string ?? ""
        AppLog.trace("chat", "slash directive: \(type.isEmpty ? "-" : type)")
        switch type {
        case "exec", "plugin":
            out.finish(d["output"]?.string ?? "(no output)")
            return
        case "alias":
            out.cancel()
            let target = d["target"]?.string ?? name
            await performSlash("/\(target)\(arg.isEmpty ? "" : " " + arg)", recordInput: false)
            return
        default:
            break
        }
        var noticed = false
        if type == "send" || type == "prefill", let notice = d["notice"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !notice.isEmpty {
            out.finish(notice)
            noticed = true
        }
        let message = (d["message"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if type == "prefill" {
            if !noticed { out.cancel() }
            if !message.isEmpty { menus.hooks.prefill?(message) }
            return
        }
        guard !message.isEmpty else {
            out.finish("/\(name): \(type == "skill" ? "skill payload missing message" : "empty message")")
            return
        }
        // The expanded skill body is model-facing: the bubble shows the invocation (projected, or read back from it).
        let projected = d["display"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let display = projected.isEmpty ? Hydration.skillInvocationText(message) : projected
        let queues = isRunning || (!queuedMessages.isEmpty && !isQueueParked)
        queuesNextSend = true      // a command's message waits behind a running reply; it is never steered into it
        send(message, display: display)
        if queues {
            out.finish(SlashResults.queuedLine)
        } else if !noticed {
            out.cancel()
        }
    }

    // MARK: rpc (`runRpc`)

    private func slashRPC(_ method: String, name: String, arg: String, command: String, _ out: SlashOutput) async {
        do {
            let result = try await sessionCall(method, timeout: .seconds(30), runtime: .resumeFirst) { _ in [:] }
            let body = SlashResults.render(result)
            out.finish(body.isEmpty ? "/\(name): no output" : body)
        } catch {
            if SlashResults.isMissingMethod(error) {
                await runExec(name: name, arg: arg, command: command, out)
                return
            }
            out.finish("error: \(MenusError.text(error))")
        }
    }

    // MARK: Actions

    private func slashSave(_ arg: String, _ out: SlashOutput) async {
        guard let request = TranscriptExportRequest(arg) else {
            out.finish(TranscriptExportRequest.usage)
            return
        }
        let result: JSONValue
        do {
            result = try await sessionCall("session.export", timeout: .seconds(60), runtime: .resumeFirst) { _ in request.params }
        } catch {
            guard SlashResults.isMissingMethod(error) else {
                out.finish("Couldn’t export: \(MenusError.text(error))")
                return
            }
            // Never send a requested redaction/format/name to the unredacted host-only writer.
            guard request.allowsLegacySave else {
                out.finish(TranscriptExportRequest.legacyRefused)
                return
            }
            do {
                let saved = try await sessionCall("session.save", timeout: .seconds(30), runtime: .resumeFirst) { _ in [:] }
                let message = SlashResults.render(saved)
                out.finish(message.isEmpty ? "The gateway returned no saved file." : message)
            } catch {
                out.finish("Couldn’t save: \(MenusError.text(error))")
            }
            return
        }
        do {
            let file = try request.stage(result, sessionId: runtimeSessionId ?? storedSessionId ?? "session")
            guard menus.hooks.shareExport?(file) == true else {
                TranscriptExportRequest.removeStagedFile(file)
                out.finish("Couldn’t open the share sheet. Reopen this chat and try /save again.")
                return
            }
            // Opening a sheet is not proof the user saved a copy.
            out.finish("Transcript ready to share: \(file.lastPathComponent)")
        } catch {
            out.finish("Couldn’t export: \(MenusError.text(error))")
        }
    }

    /// The Stop button's own path for the turn, then `process.stop` (spec 1x §8.2).
    private func slashStop(_ out: SlashOutput) async {
        if client.account.isOpenClaw {
            if isRunning { stop(); out.finish("Stop requested.") }
            else { out.finish("There’s no reply to stop.") }
            return
        }
        var lines: [String] = []
        if isRunning {
            stop()
            lines.append("Stopped the active turn.")
        } else {
            do {
                _ = try await sessionCall("session.interrupt", timeout: interruptTimeout, runtime: .resumeFirst) { _ in [:] }
                lines.append("Stopped the active turn.")
            } catch {
                lines.append("Couldn’t stop the active turn: \(MenusError.text(error))")
            }
        }
        do {
            let result = try await sessionCall("process.stop", timeout: .seconds(30), runtime: .resumeFirst) { _ in [:] }
            let text = SlashResults.render(result)
            if !text.isEmpty { lines.append(text) }
        } catch {
            lines.append("Couldn’t stop background processes: \(MenusError.text(error))")
        }
        out.finish(lines.joined(separator: "\n"))
    }

    /// `/title <name>`: `session.title`, then the title shows like a rename.
    private func slashTitle(_ arg: String, _ out: SlashOutput) async {
        do {
            var queued = false
            let final = try await titleWrites.rename(to: arg) { [self] in
                if ModelMutation.isAuthority(client) {
                    guard let session = runtimeSessionId else { throw MenusError.loading }
                    let result = try await TitleMutation.send(client, session: session, profile: profileParam, title: arg)
                    return result["title"]?.string ?? arg
                }
                let result = try await sessionCall("session.title", timeout: .seconds(30), runtime: .resumeFirst) { _ in
                    ["title": .string(arg)]
                }
                queued = result["pending"]?.bool == true
                return (result["title"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? arg).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !final.isEmpty { menus.hooks.titleApplied?(final) }
            out.finish(final.isEmpty ? "Session title cleared."
                       : "Session title set: \(final)\(queued ? " (queued while session initializes)" : "")")
        } catch {
            out.finish("error: \(MenusError.text(error))")
        }
    }

    private func slashReasoning(name: String, arg: String, command: String, _ out: SlashOutput) async {
        let params = SlashResults.reasoningParams(arg)
        do {
            guard let params else {
                let current = try await sessionCall("config.get", timeout: .seconds(15), runtime: .resumeFirst) { _ in ["key": "reasoning"] }
                let value = current["value"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "medium"
                let display = current["display"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "hide"
                out.finish("reasoning: \(value) · display \(display)")
                return
            }
            let result = try await sessionCall("config.set", timeout: .seconds(15), runtime: .resumeFirst) { _ in
                var p: [String: JSONValue] = ["key": "reasoning", "value": .string(params.value)]
                if let scope = params.scope { p["scope"] = .string(scope) }
                return p
            }
            let value = result["value"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? params.value
            if ModelNames.reasoningEffortValues.contains(value.lowercased()) { modelState.reasoningEffort = value.lowercased() }
            out.finish("reasoning: \(value)")
        } catch {
            if SlashResults.isMissingMethod(error) {
                await runExec(name: name, arg: arg, command: command, out)
                return
            }
            out.finish("error: \(MenusError.text(error))")
        }
    }

    /// `/btw <question>`, `/bg <prompt>` (docs/spec/3x-composer.md §8.4): the task starts beside the turn and its result
    /// lands later (SideTasks.swift). Typed while a reply runs, it runs at once like every slash command.
    private func slashSide(_ kind: SideTaskKind, name: String, arg: String, command: String, _ out: SlashOutput) async {
        do {
            let result = try await sessionCall(kind.method, timeout: .seconds(30), runtime: .resumeFirst) { _ in
                ["text": .string(arg)]
            }
            guard let taskId = result["task_id"]?.nonEmptyString else {
                AppLog.trace("chat", "side task \(kind.rawValue) started in \(logIds) without a task id (result won't be matched)")
                out.finish(kind.started)
                return
            }
            AppLog.trace("chat", "side task \(kind.rawValue) \(AppLog.tag(taskId)) started in \(logIds)\(menus.sideDone.contains(taskId) ? ", its result already landed" : "")")
            // The result can beat the answer to the call: then it is already on screen and no start line is owed.
            if menus.sideDone.contains(taskId) {
                out.cancel()
                return
            }
            out.finish(kind.started)
            menus.sideTasks[taskId] = SideTask(kind: kind, asked: arg, startRowId: out.rowId, command: out.command, startedAt: Date())
        } catch {
            if SlashResults.isMissingMethod(error) {
                await runExec(name: name, arg: arg, command: command, out)
                return
            }
            out.finish(kind.couldNotStart(MenusError.text(error)))
        }
    }

    /// `/compress` and `/compact`: canonical mutation on the authority, legacy session.compress otherwise.
    /// Keep the visible transcript (include_compacted), and refresh the meter from the owner's post-commit snapshot.
    private func slashCompress(name: String, arg: String, command: String, _ out: SlashOutput) async {
        let topic = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result: JSONValue
            if ModelMutation.isAuthority(client) {
                result = try await authorityCompress(topic)
            } else {
                do {
                    result = try await sessionCall("session.compress", timeout: SlashResults.compressTimeout, runtime: .resumeFirst) { _ in
                        topic.isEmpty ? [:] : ["focus_topic": .string(topic)]
                    }
                } catch where SlashResults.isMissingMethod(error) && ModelMutation.isAuthority(client) {
                    // gateway.ready may have arrived while the legacy call was in flight.
                    result = try await authorityCompress(topic)
                }
            }
            AppLog.trace("chat", "compress \(logIds): status \(result["status"]?.string ?? "-"), removed \(result["removed"]?.int.map(String.init) ?? "-"), before \(result["before_messages"]?.int.map(String.init) ?? "-") → after \(result["after_messages"]?.int.map(String.init) ?? "-") messages")
            // A preview is a read-only report: don't clear the current estimate or change lineage.
            if result["status"]?.string != "preview" {
                if result["info"]?.object != nil {
                    applyModelInfo(result["info"])
                } else if let usage = SessionUsage.decode(result["usage"]) {
                    menus.usage = usage
                }
                menus.contextEstimate = nil
                changes.markState()
            }
            out.finish(SlashResults.compressText(result))
        } catch {
            if SlashResults.isMissingMethod(error), !ModelMutation.isAuthority(client) {
                await runExec(name: name, arg: arg, command: command, out)
                return
            }
            out.finish(SlashResults.compressError(error))
        }
    }

    private func authorityCompress(_ argument: String) async throws -> JSONValue {
        guard let id = runtimeSessionId ?? readSessionId else { throw MenusError("This chat is still loading.") }
        let receipt = try await CompressMutation.send(client, sessionId: id, profile: profileParam, argument: argument)
        guard receipt["status"]?.string != "preview" else { return receipt }
        // session_id is the logical owner, NOT target_session_id (the physical compression segment).
        // Keep runtime routing on the owner and move history reads to the new tip, as bindRuntime does on resume.
        bindRuntime(receipt)
        if let target = receipt["target_session_id"]?.nonEmptyString { resolvedStoredId = target }
        var scope: [String: JSONValue] = ["session_id": receipt["session_id"] ?? .string(id), "omit_messages": true]
        if let profileParam { scope["profile"] = .string(profileParam) }
        var result = receipt.object ?? [:]
        do {
            let snapshot = try await client.call("session.resume", .object(scope), timeout: .seconds(20))
            bindRuntime(snapshot)
            if let info = snapshot["info"], info.object != nil { result["info"] = info }
            if let usage = snapshot["usage"] { result["usage"] = usage }
            // Canonical snapshots name the stored tip separately from the owner's runtime id.
            if let target = snapshot["stored_session_id"]?.nonEmptyString { resolvedStoredId = target }
        } catch {
            // Compression already committed. A failed meter refresh must not report it as failed or re-run it.
            AppLog.note("chat", "compressed context; snapshot refresh failed (\(LiveChatSession.logError(error)))")
        }
        return .object(result)
    }

    /// `/yolo`: the session's approval bypass, toggled (V:lib/yolo-session.ts:11-27).
    private func slashYolo(_ out: SlashOutput) async {
        let next = !modelState.yolo
        do {
            let result = try await sessionCall("config.set", timeout: .seconds(15), runtime: .resumeFirst) { _ in
                ["key": "yolo", "value": .string(next ? "1" : "0")]
            }
            let active = result["value"]?.string == "1"
            modelState.yolo = active
            out.finish("YOLO \(active ? "on" : "off") for this session")
        } catch {
            out.cancel()
            menus.hooks.alert?("YOLO", "Couldn’t turn YOLO on or off.")
        }
    }
}
