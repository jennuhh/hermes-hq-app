// [design-system] Source lint tests that enforce design-token hygiene across `App/Kit/UI/` (strict) and
// prevent new raw color literals from creeping into `App/` (ratcheted against the legacy baseline).

import Foundation
import Testing

@Suite struct UITokenLintTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func swiftFiles(under relativeFolder: String) -> [(file: String, lines: [String])] {
        let base = Self.root.appendingPathComponent(relativeFolder)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        var out: [(String, [String])] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let relative = url.path.replacingOccurrences(of: Self.root.path + "/", with: "")
            out.append((relative, text.components(separatedBy: "\n")))
        }
        return out
    }

    private func scan(_ files: [(file: String, lines: [String])],
                      pattern: String,
                      skipping: [String] = [],
                      ignoringLine: (String) -> Bool = { _ in false }) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        var found: [String] = []
        for (file, lines) in files where !skipping.contains(where: file.contains) {
            var inPreview = false
            for (index, raw) in lines.enumerated() {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#Preview") { inPreview = true }
                if inPreview || trimmed.hasPrefix("//") || trimmed.hasPrefix("///") { continue }
                if trimmed.contains("token-ok") || ignoringLine(raw) { continue }
                if regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil {
                    found.append("\(file):\(index + 1): \(trimmed.prefix(110))")
                }
            }
        }
        return found
    }

    /// Every primitive in `App/Kit/UI/` must use semantic `HQPalette` / `Color.hq*` tokens — never raw RGB/white literals.
    @Test func primitivesUseNoRawColorLiterals() {
        let files = swiftFiles(under: "App/Kit/UI")
        #expect(!files.isEmpty, "App/Kit/UI primitives exist")
        let found = scan(files, pattern: #"(?:UIColor|Color)\((?:red|white):"#)
        #expect(found.isEmpty, "Raw color literals in App/Kit/UI: \(found.joined(separator: "\n"))")
    }

    /// Every primitive in `App/Kit/UI/` must use `HQSpace` / `HQRadius` tokens rather than raw numeric padding/spacing/radius literals.
    @Test func primitivesUseTokenScalesForSpacingAndRadii() {
        let files = swiftFiles(under: "App/Kit/UI")
        #expect(!files.isEmpty, "App/Kit/UI primitives exist")
        let paddingHits = scan(files, pattern: #"\.padding\((?:\.[a-z]+,\s*)?[0-9]"#)
        let spacingHits = scan(files, pattern: #"spacing:\s*[1-9][0-9]*"#)
        let radiusHits = scan(files, pattern: #"cornerRadius:\s*[0-9]"#)
        #expect(paddingHits.isEmpty, "Literal .padding(...) in App/Kit/UI (use HQSpace): \(paddingHits.joined(separator: "\n"))")
        #expect(spacingHits.isEmpty, "Literal spacing: in App/Kit/UI (use HQSpace): \(spacingHits.joined(separator: "\n"))")
        #expect(radiusHits.isEmpty, "Literal cornerRadius: in App/Kit/UI (use HQRadius): \(radiusHits.joined(separator: "\n"))")
    }

    /// Ratchet against new raw RGB/white color literals outside `App/Theme/`, `App/Debug/`, and `App/Root/HQPalette.swift`.
    @Test func rawColorLiteralsOutsideThemeDoNotGrow() {
        let files = swiftFiles(under: "App")
        let found = scan(
            files,
            pattern: #"(?:UIColor|Color)\((?:red|white):"#,
            skipping: ["App/Theme/", "App/Debug/", "App/Root/HQPalette.swift"]
        )
        let ratchetCeiling = 204
        #expect(found.count <= ratchetCeiling,
                "Raw color literals outside App/Theme grew to \(found.count) (ceiling \(ratchetCeiling)). Use HQPalette / Color.hq* or mark `// token-ok: <why>`.")
    }
}
