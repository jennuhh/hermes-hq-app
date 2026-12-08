// Pure HermesKit support types & validators for OpenClaw Domain 2:
// - Secrets & Env validation (`^[A-Z][A-Z0-9_]{0,127}$`, 65,536-byte cap, placeholder rejection, `allowedHosts` secret-only, `.env` bulk parser)
// - Voice Wake validation (newline-delimited, max 32 phrases, max 64 UTF-16 code units per phrase)
// - Exec Approvals policy patcher (preserves unset/inherited defaults; never copies `resolvedDefaults` into `file.defaults`)
// - Web Search path patch builder & `webSearch.test` server-guard parameter builder
// - Config schema tree & `replacePaths` computation (<= 256) + `uiHints[path].help` lookup.

import Foundation

// MARK: - Secrets & Env Validation & Bulk `.env` Parser

nonisolated enum OpenClawSecretsValidator {
    static let maxValueBytes = 65_536
    static let maxAllowedHosts = 128
    static let maxHostLength = 253

    private static let nameRegex = try! NSRegularExpression(pattern: "^[A-Z][A-Z0-9_]{0,127}$")

    private static let sensitiveTokens = [
        "KEY", "TOKEN", "SECRET", "PASSWORD", "PASS", "CREDENTIAL", "AUTH",
        "PRIVATE", "CERT", "JWT", "COOKIE", "SIGNING", "PAT", "WEBHOOK",
    ]

    private static let placeholderLiterals: Set<String> = [
        "***", "****", "*****", "******", "••••••••", "********",
        "__openclaw_redacted__", "<redacted>", "[redacted]", "redacted", "changeme",
    ]

    static func normalizeName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    static func isValidName(_ name: String) -> Bool {
        let range = NSRange(location: 0, length: name.utf16.count)
        return nameRegex.firstMatch(in: name, options: [], range: range) != nil
    }

    static func isSensitiveEnvName(_ name: String) -> Bool {
        let up = normalizeName(name)
        return sensitiveTokens.contains { up.contains($0) }
    }

    static func isPlaceholderSecretValue(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if placeholderLiterals.contains(trimmed.lowercased()) { return true }
        // Repeated asterisks or bullet masks (`***`, `••••••`)
        if trimmed.count >= 3 && trimmed.allSatisfy({ $0 == "*" || $0 == "•" }) { return true }
        return false
    }

    static func parseAllowedHosts(_ raw: String) -> (hosts: [String], error: String?) {
        let tokens = raw
            .split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "\r" || $0 == " " || $0 == "\t" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        var out: [String] = []
        for host in tokens {
            if host.count > maxHostLength {
                return ([], "Allowed host exceeds \(maxHostLength) characters: \(host.prefix(24))…")
            }
            if seen.insert(host).inserted {
                out.append(host)
            }
        }
        if out.count > maxAllowedHosts {
            return ([], "At most \(maxAllowedHosts) unique allowed hosts are permitted (got \(out.count)).")
        }
        return (out, nil)
    }

    /// Validates inputs and builds exact `secrets.store.set` `closedObject` params.
    /// - Never sends `allowedHosts` when `kind == "env"` (server rejects it).
    /// - Allows empty values ONLY when `kind == "env"`.
    /// - Rejects masked placeholders like `***` when `kind == "secret"`.
    static func buildSetParams(
        name rawName: String,
        value: String,
        kind: String,
        allowedHostsRaw: String,
        includeAllowedHosts: Bool
    ) -> Result<JSONValue, ValidationError> {
        let name = normalizeName(rawName)
        guard isValidName(name) else {
            return .failure(.init("Name must match ^[A-Z][A-Z0-9_]{0,127}$ (uppercase letters, digits, underscores, starting with a letter)."))
        }
        guard kind == "secret" || kind == "env" else {
            return .failure(.init("Kind must be \"secret\" or \"env\"."))
        }
        if value.utf8.count > maxValueBytes {
            return .failure(.init("Value exceeds OpenClaw's \(maxValueBytes)-byte limit."))
        }
        if kind == "secret" {
            if value.isEmpty {
                return .failure(.init("Secret value cannot be empty."))
            }
            if isPlaceholderSecretValue(value) {
                return .failure(.init("Enter the real secret value rather than a masked placeholder."))
            }
        }
        var params: [String: JSONValue] = [
            "name": .string(name),
            "value": .string(value),
            "kind": .string(kind),
        ]
        if kind == "secret" && includeAllowedHosts {
            let parsed = parseAllowedHosts(allowedHostsRaw)
            if let err = parsed.error { return .failure(.init(err)) }
            if !parsed.hosts.isEmpty {
                params["allowedHosts"] = .array(parsed.hosts.map(JSONValue.string))
            }
        }
        return .success(.object(params))
    }

    struct ValidationError: Error, Equatable, Sendable {
        var message: String
        init(_ message: String) { self.message = message }
    }

    struct ParsedDotEnvEntry: Identifiable, Equatable, Sendable {
        var id: String { name }
        var name: String
        var value: String
        var kind: String // "secret" | "env"
        var rawLine: String
    }

    struct DotEnvParseResult: Equatable, Sendable {
        var entries: [ParsedDotEnvEntry]
        var invalidLines: [String]
    }

    /// Parses `.env` text (supporting `#` comments, `export KEY=VALUE`, single/double quotes, `\n` escapes).
    static func parseDotEnv(_ text: String) -> DotEnvParseResult {
        var byName: [String: Int] = [:]
        var entries: [ParsedDotEnvEntry] = []
        var invalid: [String] = []

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            var body = trimmed
            if body.hasPrefix("export ") {
                body = String(body.dropFirst("export ".count)).trimmingCharacters(in: .whitespaces)
            }
            guard let eq = body.firstIndex(of: "=") else {
                invalid.append(rawLine)
                continue
            }
            let key = normalizeName(String(body[..<eq]))
            guard isValidName(key) else {
                invalid.append(rawLine)
                continue
            }
            var val = String(body[body.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if val.count >= 2, val.hasPrefix("\""), val.hasSuffix("\"") {
                val = String(val.dropFirst().dropLast())
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\r", with: "\r")
                    .replacingOccurrences(of: "\\t", with: "\t")
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            } else if val.count >= 2, val.hasPrefix("'"), val.hasSuffix("'") {
                val = String(val.dropFirst().dropLast())
            } else if let hashIdx = val.range(of: " #")?.lowerBound {
                val = String(val[..<hashIdx]).trimmingCharacters(in: .whitespaces)
            }

            let kind = isSensitiveEnvName(key) ? "secret" : "env"
            if kind == "secret", (val.isEmpty || isPlaceholderSecretValue(val)) {
                invalid.append(rawLine)
                continue
            }
            if val.utf8.count > maxValueBytes {
                invalid.append(rawLine)
                continue
            }
            let parsed = ParsedDotEnvEntry(name: key, value: val, kind: kind, rawLine: rawLine)
            if let existingIdx = byName[key] {
                entries[existingIdx] = parsed
            } else {
                byName[key] = entries.count
                entries.append(parsed)
            }
        }
        return DotEnvParseResult(entries: entries, invalidLines: invalid)
    }
}

// MARK: - Voice Wake Validator

nonisolated enum OpenClawVoiceWakeValidator {
    static let maxPhrases = 32
    static let maxPhraseUTF16 = 64

    struct ValidationResult: Equatable, Sendable {
        var triggers: [String]
        var error: String?
        var willRestoreDefaults: Bool
    }

    static func parseLines(_ text: String) -> ValidationResult {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.count > maxPhrases {
            return ValidationResult(
                triggers: lines,
                error: "At most \(maxPhrases) wake phrases are allowed (you have \(lines.count)).",
                willRestoreDefaults: false
            )
        }
        if let tooLong = lines.first(where: { $0.utf16.count > maxPhraseUTF16 }) {
            return ValidationResult(
                triggers: lines,
                error: "Wake phrase \"\(tooLong.prefix(20))…\" exceeds \(maxPhraseUTF16) characters (\(tooLong.utf16.count) UTF-16).",
                willRestoreDefaults: false
            )
        }
        return ValidationResult(triggers: lines, error: nil, willRestoreDefaults: lines.isEmpty)
    }
}

// MARK: - Exec Approvals Policy Builder (Preserves Unset / Inherited Defaults)

nonisolated enum OpenClawExecPolicyBuilder {
    static let inheritSentinel = "__inherit__"

    /// Builds updated `ExecApprovalsFile` preserving unset/inherited defaults so saving never locks
    /// `resolvedDefaults` into `file.defaults`.
    static func buildUpdatedFile(
        existingFile: [String: JSONValue],
        securityChoice: String,
        askChoice: String,
        askFallbackChoice: String,
        autoAllowSkillsChoice: String // "__inherit__" | "on" | "off"
    ) -> [String: JSONValue] {
        var out = existingFile
        if out["version"] == nil { out["version"] = .number(1) }

        var defaults = out["defaults"]?.object ?? [:]
        if securityChoice == inheritSentinel {
            defaults.removeValue(forKey: "security")
        } else {
            defaults["security"] = .string(securityChoice)
        }
        if askChoice == inheritSentinel {
            defaults.removeValue(forKey: "ask")
        } else {
            defaults["ask"] = .string(askChoice)
        }
        if askFallbackChoice == inheritSentinel {
            defaults.removeValue(forKey: "askFallback")
        } else {
            defaults["askFallback"] = .string(askFallbackChoice)
        }
        switch autoAllowSkillsChoice {
        case "on": defaults["autoAllowSkills"] = .bool(true)
        case "off": defaults["autoAllowSkills"] = .bool(false)
        default: defaults.removeValue(forKey: "autoAllowSkills")
        }

        if defaults.isEmpty {
            out.removeValue(forKey: "defaults")
        } else {
            out["defaults"] = .object(defaults)
        }
        return out
    }
}

// MARK: - Web Search Path & Test Helpers

nonisolated enum OpenClawWebSearchSupport {
    static let maxQueryLength = 500

    /// Builds a nested JSON object placing `value` at a dot-separated path or array of segments.
    static func nestedPatch(segments: [String], value: JSONValue) -> JSONValue {
        let clean = segments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { return .object([:]) }
        var current = value
        for segment in clean.reversed() {
            current = .object([segment: current])
        }
        return current
    }

    static func nestedPatch(dotPath: String, value: JSONValue) -> JSONValue {
        nestedPatch(segments: dotPath.split(separator: ".").map(String.init), value: value)
    }

    /// Builds `webSearch.test` params adhering strictly to OpenClaw 2026.10.2 `web-search-BjfCGwGr.mjs`:
    /// - Returns `nil` error when allowed, else explains why testing is disabled.
    /// - Sends `providerId = testProviderId` ONLY when NOT a managed testable route (or omits when managed & testable).
    /// - Sends `modelProvider` and `modelId` TOGETHER or NEITHER.
    static func buildTestParams(
        query rawQuery: String,
        routeKind: String,
        routeTestable: Bool,
        testProviderId: String?,
        agentId: String?,
        modelProvider: String?,
        modelId: String?
    ) -> Result<JSONValue, OpenClawSecretsValidator.ValidationError> {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return .failure(.init("Enter a test query."))
        }
        guard q.utf16.count <= maxQueryLength else {
            return .failure(.init("Test query exceeds \(maxQueryLength) characters."))
        }
        let managedTestable = (routeKind == "managed" && routeTestable)
        guard managedTestable || (testProviderId?.isEmpty == false) else {
            return .failure(.init("Active search route (\(routeKind.isEmpty ? "unavailable" : routeKind)) does not support live gateway search tests."))
        }
        var params: [String: JSONValue] = ["query": .string(q)]
        if let aid = agentId?.trimmingCharacters(in: .whitespacesAndNewlines), !aid.isEmpty {
            params["agentId"] = .string(aid)
        }
        // Must send BOTH `modelProvider` and `modelId` together, or NEITHER.
        if let mp = modelProvider?.trimmingCharacters(in: .whitespacesAndNewlines), !mp.isEmpty,
           let mid = modelId?.trimmingCharacters(in: .whitespacesAndNewlines), !mid.isEmpty {
            params["modelProvider"] = .string(mp)
            params["modelId"] = .string(mid)
        }
        if !managedTestable, let tp = testProviderId, !tp.isEmpty {
            params["providerId"] = .string(tp)
        }
        return .success(.object(params))
    }
}

// MARK: - Config Schema Navigation & `replacePaths`

nonisolated enum OpenClawConfigSchemaSupport {
    static let redactedSentinel = "__OPENCLAW_REDACTED__"

    /// Curated OpenClaw Settings sections taxonomy mapping top-level schema keys to native groups.
    static let sectionGroups: [(title: String, keys: [String])] = [
        ("General & Appearance", ["ui", "meta", "env"]),
        ("Agents & Models", ["agents", "models", "session", "skills"]),
        ("Communications & Talk", ["channels", "messages", "tts", "talk", "transcripts"]),
        ("Tools, Memory & Search", ["tools", "memory", "mcp", "plugins"]),
        ("Automation", ["cron", "hooks", "commands", "bindings"]),
        ("Security & Approvals", ["security", "approvals", "auth"]),
        ("Infrastructure & Updates", ["gateway", "browser", "nodeHost", "discovery", "acp", "logging", "update"]),
    ]

    /// Reads a value at a segment path inside a JSONValue tree.
    static func value(at path: [String], in root: JSONValue) -> JSONValue? {
        var cur: JSONValue? = root
        for seg in path {
            cur = cur?[seg]
            if cur == nil { return nil }
        }
        return cur
    }

    /// Reads `uiHints[dotPath]` using OpenClaw's exact `help` key (NOT `description`!).
    static func hint(for dotPath: String, in uiHints: [String: JSONValue]) -> (label: String?, help: String?, advanced: Bool, sensitive: Bool, order: Int?, placeholder: String?) {
        let h = uiHints[dotPath]?.object
        return (
            label: RosterText.trimmed(h?["label"]),
            help: RosterText.trimmed(h?["help"]),
            advanced: h?["advanced"]?.bool ?? false,
            sensitive: h?["sensitive"]?.bool ?? false,
            order: h?["order"]?.int,
            placeholder: RosterText.trimmed(h?["placeholder"])
        )
    }

    /// Computes whether replacing an array at `dotPath` shrinks a previously non-empty array
    /// (requiring `replacePaths` in `config.patch` under OpenClaw 2026.10.2's destructive-array guard).
    static func needsReplacePath(original: JSONValue?, updatedArrayCount: Int) -> Bool {
        guard let oldArr = original?.array, !oldArr.isEmpty else { return false }
        return updatedArrayCount < oldArr.count
    }
}
