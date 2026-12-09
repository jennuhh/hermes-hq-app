// Pure HermesKit support types for OpenClaw Domain 1 (Dreaming, Memory, Wiki, Memory Migrations & Session Backfill).
// Authoritative 2026.10.2 contracts:
// - `doctor.memory.status` (4 response shapes, single managed cron, `phaseSignalCount`, `embeddingRuntime`, entries)
// - `doctor.memory.dreamDiary` (`<!-- openclaw:dreaming:diary:start/end -->` marker splitting & date chips)
// - `plugins.slots.memory` precedence (`"none"` -> off, non-empty -> pinned, absent -> auto `"memory-core"`)
// - `migrations.memory.{plan,apply}` strict selectable-item filtering (`planned` or `overwrite && conflict`)
// - `memory.sessionBackfill.{preview,apply,rollback}` strict `assertOnlyKeys` + 14-day server-cursored loop.

import Foundation

// MARK: - Memory Slot Precedence

nonisolated enum OpenClawMemorySlot: Equatable, Sendable {
    case off
    case pinned(String)
    case auto(String)

    /// Mirrors OpenClaw `resolveSlotSelection("memory", plugins.slots.memory)`:
    /// `plugins.slots.memory` ALWAYS takes precedence over `plugins.entries["memory-core"]`.
    static func resolve(from effectiveConfig: JSONValue) -> OpenClawMemorySlot {
        if let raw = effectiveConfig["plugins"]?["slots"]?["memory"]?.string?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if raw.lowercased() == "none" { return .off }
            return .pinned(raw)
        }
        return .auto("memory-core")
    }

    var pluginId: String? {
        switch self {
        case .off: nil
        case .pinned(let id), .auto(let id): id
        }
    }

    var isOff: Bool {
        if case .off = self { return true }
        return false
    }
}

// MARK: - `doctor.memory.status` (All 4 Response Shapes)

nonisolated struct OpenClawEmbeddingRuntime: Equatable, Sendable {
    var engine: String?
    var backend: String?
    var buildInfo: String?
    var modelId: String?
    var endpoints: [String: String]
    var loadError: String?

    static func parse(_ raw: JSONValue?) -> OpenClawEmbeddingRuntime? {
        guard let obj = raw?.object else { return nil }
        var eps: [String: String] = [:]
        if let epObj = obj["endpoints"]?.object {
            for (k, v) in epObj {
                if let s = v.string, !s.isEmpty { eps[k] = s }
            }
        }
        let rt = OpenClawEmbeddingRuntime(
            engine: RosterText.trimmed(obj["engine"]),
            backend: RosterText.trimmed(obj["backend"]),
            buildInfo: RosterText.trimmed(obj["buildInfo"]),
            modelId: RosterText.trimmed(obj["model"]?["id"] ?? obj["model"]),
            endpoints: eps,
            loadError: RosterText.trimmed(obj["loadError"])
        )
        if rt.engine == nil && rt.backend == nil && rt.modelId == nil && rt.endpoints.isEmpty && rt.loadError == nil {
            return nil
        }
        return rt
    }

    var summaryLine: String {
        let parts = [engine, backend, modelId, buildInfo].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }
}

nonisolated struct OpenClawDreamingEntry: Identifiable, Equatable, Sendable {
    var id: String { key }
    var key: String
    var path: String
    var startLine: Int?
    var endLine: Int?
    var snippet: String
    var recallCount: Int
    var dailyCount: Int
    var groundedCount: Int
    var totalSignalCount: Int
    var lightHits: Int
    var remHits: Int
    var phaseHitCount: Int
    var lastRecalledAt: String?
    var promotedAt: String?

    enum Origin: String, Sendable {
        case dailyLog = "Daily Log"
        case live = "Live"
        case mixed = "Mixed"
    }

    var origin: Origin {
        if groundedCount > 0 && (recallCount > 0 || dailyCount > 0) { return .mixed }
        if groundedCount > 0 { return .dailyLog }
        return .live
    }

    static func parse(_ raw: JSONValue) -> OpenClawDreamingEntry? {
        guard let key = raw["key"]?.string, !key.isEmpty else { return nil }
        return OpenClawDreamingEntry(
            key: key,
            path: raw["path"]?.string ?? "",
            startLine: raw["startLine"]?.int,
            endLine: raw["endLine"]?.int,
            snippet: raw["snippet"]?.string ?? "",
            recallCount: raw["recallCount"]?.int ?? 0,
            dailyCount: raw["dailyCount"]?.int ?? 0,
            groundedCount: raw["groundedCount"]?.int ?? 0,
            totalSignalCount: raw["totalSignalCount"]?.int ?? 0,
            lightHits: raw["lightHits"]?.int ?? 0,
            remHits: raw["remHits"]?.int ?? 0,
            phaseHitCount: raw["phaseHitCount"]?.int ?? 0,
            lastRecalledAt: RosterText.trimmed(raw["lastRecalledAt"]),
            promotedAt: RosterText.trimmed(raw["promotedAt"])
        )
    }
}

nonisolated struct OpenClawDreamPhaseStatus: Identifiable, Equatable, Sendable {
    var id: String // "light" | "deep" | "rem"
    var title: String
    var enabled: Bool
    var cron: String?
    var managedCronPresent: Bool
    var nextRunAtMs: Double?
    var lookbackDays: Int?
    var limit: Int?
    var minScore: Double?
    var minRecallCount: Int?
    var minUniqueQueries: Int?
    var recencyHalfLifeDays: Int?
    var maxAgeDays: Int?
    var minPatternStrength: Double?

    var statusLabel: String {
        if !enabled { return "Off" }
        return managedCronPresent ? "Active" : "Not scheduled"
    }
}

nonisolated struct OpenClawDreamingPayload: Equatable, Sendable {
    var enabled: Bool
    var timezone: String?
    var verboseLogging: Bool
    var storageMode: String?
    var separateReports: Bool
    var shortTermCount: Int
    var recallSignalCount: Int
    var dailySignalCount: Int
    var groundedSignalCount: Int
    var totalSignalCount: Int
    var phaseSignalCount: Int
    var lightPhaseHitCount: Int
    var remPhaseHitCount: Int
    var promotedTotal: Int
    var promotedToday: Int
    var lastPromotedAt: String?
    var storeError: String?
    var phaseSignalError: String?
    var sharedCron: String?
    var sharedNextRunAtMs: Double?
    var sharedManagedCronPresent: Bool
    var phases: [OpenClawDreamPhaseStatus]
    var shortTermEntries: [OpenClawDreamingEntry]
    var signalEntries: [OpenClawDreamingEntry]
    var promotedEntries: [OpenClawDreamingEntry]

    static func parse(_ dream: JSONValue) -> OpenClawDreamingPayload {
        let enabled = dream["enabled"]?.bool ?? false
        let rawPhases = dream["phases"]?.object ?? [:]
        let order: [(String, String)] = [("light", "Light"), ("deep", "Deep"), ("rem", "REM")]
        var parsedPhases: [OpenClawDreamPhaseStatus] = []
        var sharedCron: String?
        var sharedNextRunAtMs: Double?
        var sharedManagedCronPresent = false

        for (key, title) in order {
            guard let p = rawPhases[key] else { continue }
            let pEnabled = p["enabled"]?.bool ?? enabled
            let cron = RosterText.trimmed(p["cron"])
            let managed = p["managedCronPresent"]?.bool ?? false
            let nextMs = p["nextRunAtMs"]?.double
            if sharedCron == nil, let cron { sharedCron = cron }
            if managed { sharedManagedCronPresent = true }
            if let nextMs, nextMs > 0 {
                if let existing = sharedNextRunAtMs {
                    sharedNextRunAtMs = min(existing, nextMs)
                } else {
                    sharedNextRunAtMs = nextMs
                }
            }
            parsedPhases.append(OpenClawDreamPhaseStatus(
                id: key,
                title: title,
                enabled: pEnabled,
                cron: cron,
                managedCronPresent: managed,
                nextRunAtMs: nextMs,
                lookbackDays: p["lookbackDays"]?.int,
                limit: p["limit"]?.int,
                minScore: p["minScore"]?.double,
                minRecallCount: p["minRecallCount"]?.int,
                minUniqueQueries: p["minUniqueQueries"]?.int,
                recencyHalfLifeDays: p["recencyHalfLifeDays"]?.int,
                maxAgeDays: p["maxAgeDays"]?.int,
                minPatternStrength: p["minPatternStrength"]?.double
            ))
        }

        return OpenClawDreamingPayload(
            enabled: enabled,
            timezone: RosterText.trimmed(dream["timezone"]),
            verboseLogging: dream["verboseLogging"]?.bool ?? false,
            storageMode: RosterText.trimmed(dream["storageMode"]),
            separateReports: dream["separateReports"]?.bool ?? false,
            shortTermCount: dream["shortTermCount"]?.int ?? 0,
            recallSignalCount: dream["recallSignalCount"]?.int ?? 0,
            dailySignalCount: dream["dailySignalCount"]?.int ?? 0,
            groundedSignalCount: dream["groundedSignalCount"]?.int ?? 0,
            totalSignalCount: dream["totalSignalCount"]?.int ?? 0,
            phaseSignalCount: dream["phaseSignalCount"]?.int ?? 0,
            lightPhaseHitCount: dream["lightPhaseHitCount"]?.int ?? 0,
            remPhaseHitCount: dream["remPhaseHitCount"]?.int ?? 0,
            promotedTotal: dream["promotedTotal"]?.int ?? 0,
            promotedToday: dream["promotedToday"]?.int ?? 0,
            lastPromotedAt: RosterText.trimmed(dream["lastPromotedAt"]),
            storeError: RosterText.trimmed(dream["storeError"]),
            phaseSignalError: RosterText.trimmed(dream["phaseSignalError"]),
            sharedCron: sharedCron,
            sharedNextRunAtMs: sharedNextRunAtMs,
            sharedManagedCronPresent: sharedManagedCronPresent,
            phases: parsedPhases,
            shortTermEntries: (dream["shortTermEntries"]?.array ?? []).compactMap(OpenClawDreamingEntry.parse),
            signalEntries: (dream["signalEntries"]?.array ?? []).compactMap(OpenClawDreamingEntry.parse),
            promotedEntries: (dream["promotedEntries"]?.array ?? []).compactMap(OpenClawDreamingEntry.parse)
        )
    }
}

/// Discriminated parser for all 4 `doctor.memory.status` response shapes in OpenClaw 2026.10.2.
nonisolated enum OpenClawMemoryStatus: Equatable, Sendable {
    struct BuiltIn: Equatable, Sendable {
        var agentId: String
        var provider: String
        var embeddingOK: Bool?
        var embeddingChecked: Bool
        var embeddingCached: Bool
        var embeddingError: String?
        var embeddingRuntime: OpenClawEmbeddingRuntime?
        var dreaming: OpenClawDreamingPayload?

        /// True ONLY when embedding was actually checked and failed (never when `checked == false`!).
        var hasEmbeddingFailure: Bool {
            embeddingChecked && embeddingOK == false
        }
    }

    struct ProviderRuntime: Equatable, Sendable {
        var agentId: String
        var provider: String
        var healthStatus: String // "ready" | "degraded" | "unavailable"
        var healthMessage: String?
    }

    case builtIn(BuiltIn)
    case providerRuntime(ProviderRuntime)
    case noSearchRuntime(agentId: String, error: String?)
    case probeError(agentId: String, message: String)

    var agentId: String {
        switch self {
        case .builtIn(let b): b.agentId
        case .providerRuntime(let p): p.agentId
        case .noSearchRuntime(let id, _): id
        case .probeError(let id, _): id
        }
    }

    var isProviderRuntime: Bool {
        if case .providerRuntime = self { return true }
        return false
    }

    static func parse(_ raw: JSONValue, fallbackAgentId: String = "main") -> OpenClawMemoryStatus {
        let agentId = RosterText.trimmed(raw["agentId"]) ?? fallbackAgentId
        let provider = RosterText.trimmed(raw["provider"]) ?? ""

        // Shape 1: Provider-runtime backend (`health` object present; `probe: true` is ignored by server)
        if let health = raw["health"]?.object {
            let status = RosterText.trimmed(health["status"])?.lowercased() ?? "unavailable"
            let message = RosterText.trimmed(health["message"])
            return .providerRuntime(ProviderRuntime(
                agentId: agentId,
                provider: provider,
                healthStatus: status,
                healthMessage: message
            ))
        }

        // Shape 2: No search runtime registered
        if raw["searchRuntimeRegistered"]?.bool == false {
            return .noSearchRuntime(
                agentId: agentId,
                error: RosterText.trimmed(raw["embedding"]?["error"]) ?? "Memory search runtime unavailable."
            )
        }

        let emb = raw["embedding"]
        let embOK = emb?["ok"]?.bool
        let embChecked: Bool = {
            if let c = emb?["checked"]?.bool { return c }
            if embOK == true { return true }
            return false
        }()
        let embError = RosterText.trimmed(emb?["error"])

        // Shape 4: Gateway probe error path without `dreaming` (`doctor-j6iQK6Zw.mjs:474-481`)
        if raw["dreaming"]?.object == nil, embOK == false, emb?["checked"]?.bool != false {
            return .probeError(agentId: agentId, message: embError ?? "Gateway memory probe failed.")
        }

        // Shape 3: Standard built-in / memory-core status
        let dreaming = raw["dreaming"]?.object != nil ? OpenClawDreamingPayload.parse(raw["dreaming"]!) : nil
        return .builtIn(BuiltIn(
            agentId: agentId,
            provider: provider,
            embeddingOK: embOK,
            embeddingChecked: embChecked,
            embeddingCached: emb?["cached"]?.bool ?? false,
            embeddingError: embError,
            embeddingRuntime: OpenClawEmbeddingRuntime.parse(raw["embeddingRuntime"]),
            dreaming: dreaming
        ))
    }
}

// MARK: - Dream Diary Parser (`DREAMS.md`)

nonisolated struct OpenClawDreamDiaryEntry: Identifiable, Equatable, Sendable {
    var id: String
    var dateLabel: String
    var bodyMarkdown: String
}

nonisolated enum OpenClawDreamDiaryParser {
    private static let startMarker = "<!-- openclaw:dreaming:diary:start -->"
    private static let endMarker = "<!-- openclaw:dreaming:diary:end -->"

    /// Extracts diary entries from `DREAMS.md`, newest first, stripping internal HTML comment markers.
    static func parse(_ raw: String) -> [OpenClawDreamDiaryEntry] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var slice = trimmed
        if let startRange = slice.range(of: startMarker) {
            slice = String(slice[startRange.upperBound...])
            if let endRange = slice.range(of: endMarker) {
                slice = String(slice[..<endRange.lowerBound])
            }
        } else {
            // Strip any standalone marker lines if present without a pair.
            slice = slice
                .replacingOccurrences(of: startMarker, with: "")
                .replacingOccurrences(of: endMarker, with: "")
        }

        // Strip internal HTML comments such as `<!-- openclaw:dreaming:backfill-entry day=... source=... -->`.
        slice = slice.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)

        // Split entries on horizontal rule lines (`---`).
        let lines = slice.components(separatedBy: .newlines)
        var blocks: [String] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                let text = current.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { blocks.append(text) }
                current = []
            } else {
                current.append(line)
            }
        }
        let tail = current.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { blocks.append(tail) }

        let entries: [OpenClawDreamDiaryEntry] = blocks.enumerated().map { idx, block in
            var blockLines = block.components(separatedBy: .newlines)
            var dateLabel = "Entry \(idx + 1)"
            if let firstIdx = blockLines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                let first = blockLines[firstIdx].trimmingCharacters(in: .whitespaces)
                if first.hasPrefix("*") && first.hasSuffix("*") && first.count > 2 {
                    dateLabel = String(first.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                    blockLines.remove(at: firstIdx)
                } else if first.hasPrefix("## ") || first.hasPrefix("### ") {
                    dateLabel = first.replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression)
                    blockLines.remove(at: firstIdx)
                }
            }
            let body = blockLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return OpenClawDreamDiaryEntry(
                id: "\(idx):\(dateLabel)",
                dateLabel: dateLabel,
                bodyMarkdown: body.isEmpty ? block : body
            )
        }
        // Newest first (DREAMS.md appends chronologically).
        return entries.reversed()
    }
}

// MARK: - Memory Migrations Item Selection

nonisolated enum OpenClawMigrationSelection {
    /// OpenClaw 2026.10.2 `migrations.memory.apply` rejects ANY item ID whose status is not `"planned"`
    /// (or `"conflict"` when `overwrite == true`). Never submit `"skipped"`, `"migrated"`, `"warning"`, or `"error"`.
    static func isSelectable(status: String, overwrite: Bool) -> Bool {
        switch status.lowercased() {
        case "planned": true
        case "conflict": overwrite
        default: false
        }
    }

    static func selectableItemIds(from items: [JSONValue], overwrite: Bool) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in items {
            guard let id = item["id"]?.string, !id.isEmpty,
                  let status = item["status"]?.string,
                  isSelectable(status: status, overwrite: overwrite) else { continue }
            if seen.insert(id).inserted {
                out.append(id)
            }
        }
        return out
    }
}

// MARK: - Session Backfill Runner (`memory.sessionBackfill.*`)

nonisolated struct OpenClawBackfillDay: Identifiable, Equatable, Sendable {
    var id: String { day }
    var day: String
    var candidateCount: Int
    var samples: [String]
}

nonisolated struct OpenClawBackfillPreview: Equatable, Sendable {
    var days: Int
    var candidates: Int
    var staged: Int
    var truncated: Bool
    var perDay: [OpenClawBackfillDay]
}

nonisolated struct OpenClawBackfillProgress: Equatable, Sendable {
    var batches: Int
    var uniqueDays: Int
    var totalCandidates: Int
    var totalStaged: Int
    var exhausted: Bool
    var warning: String?
}

nonisolated struct OpenClawBackfillRollbackResult: Equatable, Sendable {
    var removedDiaryEntries: Int
    var removedStagedEntries: Int
}

nonisolated enum OpenClawSessionBackfillRunner {
    static let defaultBatchDays = 14
    static let maxBatches = 100

    /// Strict `assertOnlyKeys` params builder (`agentId`, optional `from`, optional `to`, optional integer `limitDays`).
    static func buildParams(agentId: String, from: String? = nil, to: String? = nil, limitDays: Int? = defaultBatchDays) -> JSONValue {
        var p: [String: JSONValue] = ["agentId": .string(agentId)]
        if let from = from?.trimmingCharacters(in: .whitespacesAndNewlines), !from.isEmpty {
            p["from"] = .string(from)
        }
        if let to = to?.trimmingCharacters(in: .whitespacesAndNewlines), !to.isEmpty {
            p["to"] = .string(to)
        }
        if let limitDays, limitDays >= 1 {
            p["limitDays"] = .number(Double(limitDays))
        }
        return .object(p)
    }

    static func preview(
        client: any GatewayClient,
        agentId: String,
        from: String? = nil,
        to: String? = nil,
        limitDays: Int = defaultBatchDays
    ) async throws -> OpenClawBackfillPreview {
        let params = buildParams(agentId: agentId, from: from, to: to, limitDays: limitDays)
        let res = try await client.openClawNativeRequest("memory.sessionBackfill.preview", params: params, timeout: .seconds(45))
        let perDay: [OpenClawBackfillDay] = (res["perDay"]?.array ?? []).compactMap { row in
            guard let day = row["day"]?.string, !day.isEmpty else { return nil }
            let samples = (row["sample"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty }
            return OpenClawBackfillDay(
                day: day,
                candidateCount: row["candidateCount"]?.int ?? 0,
                samples: samples
            )
        }
        return OpenClawBackfillPreview(
            days: res["days"]?.int ?? perDay.count,
            candidates: res["candidates"]?.int ?? 0,
            staged: res["staged"]?.int ?? 0,
            truncated: res["truncated"]?.bool ?? false,
            perDay: perDay
        )
    }

    /// Drives the server-cursored 14-day loop until `candidates == 0 && cursor.exhausted == true`,
    /// enforcing OpenClaw's `cursor.advanced` invariant so a stalled cursor never loops infinitely.
    static func applyAll(
        client: any GatewayClient,
        agentId: String,
        from: String? = nil,
        to: String? = nil,
        limitDays: Int = defaultBatchDays,
        onBatch: (@MainActor @Sendable (OpenClawBackfillProgress) -> Void)? = nil
    ) async throws -> OpenClawBackfillProgress {
        var seenDays = Set<String>()
        var totalDaysFallback = 0
        var totalCandidates = 0
        var totalStaged = 0
        var batches = 0
        var exhausted = false
        var warning: String?

        while batches < maxBatches {
            try Task.checkCancellation()
            let params = buildParams(agentId: agentId, from: from, to: to, limitDays: limitDays)
            let chunk = try await client.openClawNativeRequest("memory.sessionBackfill.apply", params: params, timeout: .seconds(60))
            batches += 1

            let candidates = chunk["candidates"]?.int ?? 0
            let staged = chunk["staged"]?.int ?? 0
            let perDay = chunk["perDay"]?.array ?? []
            if perDay.isEmpty {
                totalDaysFallback += chunk["days"]?.int ?? 0
            } else {
                for row in perDay {
                    if let d = row["day"]?.string, !d.isEmpty { seenDays.insert(d) }
                }
            }
            totalCandidates += candidates
            totalStaged += staged

            let cursor = chunk["cursor"]?.object
            let advanced = cursor?["advanced"]?.bool == true
            let isExhausted = cursor?["exhausted"]?.bool == true

            if candidates > 0, !advanced {
                throw RPCError(
                    code: -32603,
                    message: "Session backfill cursor did not advance after \(batches) batch(es); stopping to avoid repeating work.",
                    data: nil
                )
            }

            if candidates == 0 {
                exhausted = isExhausted
                if !isExhausted {
                    warning = "Backfill returned 0 candidates before reporting cursor exhaustion."
                }
                let final = OpenClawBackfillProgress(
                    batches: batches,
                    uniqueDays: max(seenDays.count, totalDaysFallback),
                    totalCandidates: totalCandidates,
                    totalStaged: totalStaged,
                    exhausted: exhausted,
                    warning: warning
                )
                if let onBatch { await onBatch(final) }
                return final
            }

            exhausted = isExhausted
            let progress = OpenClawBackfillProgress(
                batches: batches,
                uniqueDays: max(seenDays.count, totalDaysFallback),
                totalCandidates: totalCandidates,
                totalStaged: totalStaged,
                exhausted: exhausted,
                warning: nil
            )
            if let onBatch { await onBatch(progress) }
            if exhausted {
                return progress
            }
        }

        return OpenClawBackfillProgress(
            batches: batches,
            uniqueDays: max(seenDays.count, totalDaysFallback),
            totalCandidates: totalCandidates,
            totalStaged: totalStaged,
            exhausted: false,
            warning: "Reached \(maxBatches)-batch safety cap; run Apply again to continue."
        )
    }

    /// Strict 1-key rollback (`{ "agentId": ... }` — server rejects any extra key!).
    static func rollback(client: any GatewayClient, agentId: String) async throws -> OpenClawBackfillRollbackResult {
        let res = try await client.openClawNativeRequest(
            "memory.sessionBackfill.rollback",
            params: .object(["agentId": .string(agentId)]),
            timeout: .seconds(45)
        )
        return OpenClawBackfillRollbackResult(
            removedDiaryEntries: res["removedDiaryEntries"]?.int ?? 0,
            removedStagedEntries: res["removedStagedEntries"]?.int ?? 0
        )
    }
}
