import Foundation

/// The CLI's whitespace-separated format aliases and redact/--redact words, accepted in any order.
/// Filenames are device-local names, never paths on the gateway or outside our staging directory.
nonisolated struct TranscriptExportRequest: Equatable, Sendable {
    var format = "json"
    var filename: String?
    var redact = false

    static let usage = "Usage: /save [md|html|json] [filename] [redact]"
    static let legacyRefused = "This gateway doesn’t support transcript export. Update it to save a format, filename or redacted transcript on this device. Nothing was saved."

    init?(_ argument: String) {
        var hasFormat = false
        for word in argument.split(whereSeparator: \.isWhitespace).map(String.init) {
            switch word.lowercased() {
            case "redact", "--redact": redact = true
            case "json", "snapshot", "md", "markdown", "html":
                guard !hasFormat else { return nil }
                hasFormat = true
                format = ["snapshot": "json", "markdown": "md"][word.lowercased()] ?? word.lowercased()
            default:
                guard filename == nil, !word.hasPrefix("--") else { return nil }
                filename = word
            }
        }
    }

    var params: [String: JSONValue] { ["format": .string(format), "redact": .bool(redact)] }
    var allowsLegacySave: Bool { !redact && format == "json" && filename == nil }

    func defaultFilename(sessionId: String) -> String {
        let safe = sessionId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "hermes_session_\(safe.isEmpty ? "session" : safe).\(format)"
    }

    func outputFilename(serverFilename: String?, sessionId: String) -> String {
        let fallback = defaultFilename(sessionId: sessionId)
        let raw = filename ?? serverFilename ?? fallback
        // Drop path components from either platform; strip controls, hidden-file prefixes and reserved characters.
        let leaf = raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        let safe = String(leaf.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet(charactersIn: ":*?\"<>|").contains($0)
        }).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // Bound by UTF-8 bytes (APFS's component limit), retaining the extension.
        guard !safe.isEmpty else { return fallback }
        guard safe.utf8.count > 240 else { return safe }
        let ext = (safe as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 16 ? "" : ".\(ext)"
        var stem = (safe as NSString).deletingPathExtension
        while (stem + suffix).utf8.count > 240 { stem.removeLast() }
        return stem + suffix
    }

    func stage(_ response: JSONValue, sessionId: String) throws -> URL {
        guard let content = response["content"]?.string else {
            throw TranscriptExportError.noContent
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(outputFilename(serverFilename: response["filename"]?.string, sessionId: sessionId))
        do {
            try Data(content.utf8).write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
            return file
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    static func removeStagedFile(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}

nonisolated enum TranscriptExportError: LocalizedError {
    case noContent
    var errorDescription: String? { "The gateway returned no transcript export. Nothing was saved." }
}
