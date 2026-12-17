using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.Model;
using Hermes.Core.Net;
using Hermes.Core.Rpc;

namespace Hermes.Core.SelfImprovement;

public enum SelfImprovementKind
{
    MemoryUpdated,
    PendingApproval,
    SkillUpdated,
}

public sealed record SelfImprovementTurnSummary(
    string ChipLabel,
    string Detail,
    SelfImprovementKind Kind,
    IReadOnlyList<string> Tools,
    DateTimeOffset? At);

/// Detects completed assistant turns that performed self-improvement writes (memory or skill edits)
/// or staged proposals for human review.
public static class SelfImprovementDetector
{
    private static readonly HashSet<string> MemoryWriteTools = new(StringComparer.OrdinalIgnoreCase)
    {
        "memory",
        "memory_write",
        "memory_update",
        "memory_add",
        "memory_replace",
        "memory_remove",
        "save_memory",
        "memory_propose",
        "memory_stage",
        "self_improvement",
        "self_improve",
        "refine_memory",
    };

    private static readonly HashSet<string> ReadOnlyActions = new(StringComparer.OrdinalIgnoreCase)
    {
        "read",
        "list",
        "get",
        "search",
        "view",
        "show",
        "status",
        "inspect",
    };

    private static readonly HashSet<string> SkillWriteActions = new(StringComparer.OrdinalIgnoreCase)
    {
        "create",
        "edit",
        "patch",
        "write",
        "update",
        "add",
        "append",
        "replace",
        "save",
    };

    public static SelfImprovementTurnSummary? Detect(ChatMessage? message)
    {
        if (message == null || message.Role != Role.Assistant || message.IsStreaming)
            return null;

        var matchedTools = new List<string>();
        var touchedMemory = false;
        var pending = false;
        string? detail = null;

        foreach (var call in message.Tools)
        {
            var name = call.Name?.Trim() ?? "";
            if (name.Length == 0) continue;

            var action = ExtractAction(call.ArgsJson);
            if (MemoryWriteTools.Contains(name))
            {
                if (action != null && ReadOnlyActions.Contains(action)) continue;
                touchedMemory = true;
                matchedTools.Add(name);
                detail ??= FirstDetail(call);
            }
            else if (string.Equals(name, "skill_manage", StringComparison.OrdinalIgnoreCase))
            {
                if (action == null || !SkillWriteActions.Contains(action)) continue;
                matchedTools.Add(name);
                detail ??= FirstDetail(call);
            }
            else
            {
                continue;
            }

            if (HasPendingMarker(call.ArgsJson) || HasPendingMarker(call.ResultText) || HasPendingMarker(call.Summary))
                pending = true;
        }

        if (matchedTools.Count == 0) return null;

        var kind = pending
            ? SelfImprovementKind.PendingApproval
            : touchedMemory
                ? SelfImprovementKind.MemoryUpdated
                : SelfImprovementKind.SkillUpdated;

        var chip = kind switch
        {
            SelfImprovementKind.PendingApproval => "Self-improvement review · Pending approval",
            SelfImprovementKind.SkillUpdated => "Self-improvement review · Skill updated",
            _ => "Self-improvement review · Memory updated",
        };

        var distinctTools = matchedTools.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var summaryDetail = detail ?? string.Join(", ", distinctTools);
        var at = message.LatestTimestamp ?? message.Timestamp;
        return new SelfImprovementTurnSummary(chip, summaryDetail, kind, distinctTools, at);
    }

    private static string? ExtractAction(string? argsJson)
    {
        if (string.IsNullOrWhiteSpace(argsJson)) return null;
        try
        {
            var node = JsonNode.Parse(argsJson);
            return node.Str("action") ?? node.Str("op") ?? node.Str("operation") ?? node.Str("mode");
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static string? FirstDetail(ToolCall call)
    {
        if (!string.IsNullOrWhiteSpace(call.Summary))
            return ToolCall.FirstLine(call.Summary, 140);
        if (!string.IsNullOrWhiteSpace(call.ArgsText))
            return ToolCall.FirstLine(call.ArgsText, 140);
        if (!string.IsNullOrWhiteSpace(call.ArgsJson))
        {
            try
            {
                var node = JsonNode.Parse(call.ArgsJson);
                var snippet = node.Str("content")
                    ?? node.Str("new_text")
                    ?? node.Str("entry")
                    ?? node.Str("target")
                    ?? node.Str("name");
                if (!string.IsNullOrWhiteSpace(snippet))
                    return ToolCall.FirstLine(snippet, 140);
            }
            catch (JsonException) { }
        }
        return null;
    }

    private static bool HasPendingMarker(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return false;
        return text.Contains("pending/memory", StringComparison.OrdinalIgnoreCase)
            || text.Contains("needs_review", StringComparison.OrdinalIgnoreCase)
            || text.Contains("awaiting review", StringComparison.OrdinalIgnoreCase)
            || text.Contains("staged for review", StringComparison.OrdinalIgnoreCase)
            || text.Contains("staged", StringComparison.OrdinalIgnoreCase);
    }
}

public sealed record SelfImprovementProposal(
    string Id,
    string FileName,
    string? FilePath,
    string Title,
    string Target,
    string Action,
    string Content,
    string? PreviousContent,
    string? Reason,
    string? SourceSessionId,
    string? Profile,
    DateTimeOffset? CreatedAt,
    bool NeedsReview,
    string RawJson)
{
    public static SelfImprovementProposal Parse(string filePath, string fileName, string rawJson)
    {
        try
        {
            var node = JsonNode.Parse(rawJson);
            if (ParseJsonNode(node, filePath, fileName, rawJson) is { } parsed)
                return parsed;
        }
        catch (JsonException) { }

        var fallbackId = Path.GetFileNameWithoutExtension(fileName);
        if (string.IsNullOrWhiteSpace(fallbackId)) fallbackId = fileName;
        return new SelfImprovementProposal(
            Id: fallbackId,
            FileName: fileName,
            FilePath: filePath,
            Title: fallbackId,
            Target: "Memory",
            Action: "Propose",
            Content: rawJson,
            PreviousContent: null,
            Reason: null,
            SourceSessionId: null,
            Profile: null,
            CreatedAt: null,
            NeedsReview: true,
            RawJson: rawJson);
    }

    public static SelfImprovementProposal? ParseJsonNode(
        JsonNode? node,
        string? fallbackPath = null,
        string? fallbackName = null,
        string? rawJsonOverride = null)
    {
        if (node is not JsonObject obj) return null;

        var raw = rawJsonOverride ?? obj.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
        var payload = obj.Obj("payload");
        var stem = string.IsNullOrWhiteSpace(fallbackName) ? null : Path.GetFileNameWithoutExtension(fallbackName);
        var id = NonEmpty(obj.Str("id"))
            ?? NonEmpty(obj.Str("proposal_id"))
            ?? NonEmpty(stem)
            ?? NonEmpty(fallbackName)
            ?? Guid.NewGuid().ToString("N");

        var rawTarget = NonEmpty(obj.Str("target"))
            ?? NonEmpty(payload?.Str("target"))
            ?? NonEmpty(obj.Str("memory_type"))
            ?? NonEmpty(obj.Str("file"))
            ?? NonEmpty(obj.Str("section"));
        var target = FormatTargetLabel(rawTarget);

        var action = NonEmpty(obj.Str("action"))
            ?? NonEmpty(payload?.Str("action"))
            ?? NonEmpty(obj.Str("operation"))
            ?? NonEmpty(obj.Str("op"))
            ?? "Add";

        var topContent = NonEmpty(obj.Str("content"))
            ?? NonEmpty(obj.Str("proposed"))
            ?? NonEmpty(obj.Str("new_content"))
            ?? NonEmpty(obj.Str("entry"))
            ?? NonEmpty(obj.Str("text"))
            ?? NonEmpty(obj.Str("value"))
            ?? NonEmpty(obj.Str("diff"));

        var previous = NonEmpty(obj.Str("previous_content"))
            ?? NonEmpty(obj.Str("previous"))
            ?? NonEmpty(obj.Str("old_content"))
            ?? NonEmpty(obj.Str("before"))
            ?? NonEmpty(obj.Str("old_text"));

        string? content = topContent;
        if (content == null && payload != null)
        {
            var ops = payload.Arr("operations");
            if (ops is { Count: 1 } && ops[0] is JsonObject singleOp)
            {
                previous ??= NonEmpty(singleOp.Str("old_text"))
                    ?? NonEmpty(singleOp.Str("previous_content"))
                    ?? NonEmpty(singleOp.Str("matched_entry"));
                var opAction = NonEmpty(singleOp.Str("action")) ?? action;
                content = NonEmpty(singleOp.Str("content"))
                    ?? NonEmpty(singleOp.Str("new_content"))
                    ?? (opAction.Equals("remove", StringComparison.OrdinalIgnoreCase)
                        || opAction.Equals("delete", StringComparison.OrdinalIgnoreCase)
                        ? "(Remove matching entry)"
                        : null);
                if (rawTarget == null && NonEmpty(singleOp.Str("target")) is { } opTarget)
                    target = FormatTargetLabel(opTarget);
            }
            else if (ops is { Count: > 1 })
            {
                var sb = new StringBuilder();
                for (var i = 0; i < ops.Count; i++)
                {
                    if (ops[i] is not JsonObject opObj) continue;
                    if (sb.Length > 0) sb.Append("\n\n");
                    var opAction = NonEmpty(opObj.Str("action")) ?? "update";
                    var opTarget = NonEmpty(opObj.Str("target"));
                    sb.Append(opTarget != null ? $"[{i + 1}] {opAction} ({FormatTargetLabel(opTarget)})" : $"[{i + 1}] {opAction}");
                    if ((NonEmpty(opObj.Str("old_text")) ?? NonEmpty(opObj.Str("matched_entry"))) is { } oldTxt)
                        sb.Append($"\nCurrent: {oldTxt}");
                    if ((NonEmpty(opObj.Str("content")) ?? NonEmpty(opObj.Str("new_content"))) is { } newTxt)
                        sb.Append($"\nProposed: {newTxt}");
                }
                if (sb.Length > 0) content = sb.ToString();
            }
            else
            {
                previous ??= NonEmpty(payload.Str("previous_content"))
                    ?? NonEmpty(payload.Str("old_text"))
                    ?? NonEmpty(payload.Str("matched_entry"));
                var payloadAction = NonEmpty(payload.Str("action")) ?? action;
                content = NonEmpty(payload.Str("content"))
                    ?? NonEmpty(payload.Str("new_content"))
                    ?? NonEmpty(payload.Str("entry"))
                    ?? NonEmpty(payload.Str("text"))
                    ?? (payloadAction.Equals("remove", StringComparison.OrdinalIgnoreCase)
                        || payloadAction.Equals("delete", StringComparison.OrdinalIgnoreCase)
                        ? "(Remove matching entry)"
                        : null);
            }
        }
        content ??= raw;

        var title = NonEmpty(obj.Str("title"))
            ?? NonEmpty(obj.Str("summary"))
            ?? NonEmpty(obj.Str("label"))
            ?? $"{CultureInfo.CurrentCulture.TextInfo.ToTitleCase(action.ToLowerInvariant())} {target}";

        var reason = NonEmpty(obj.Str("reason"))
            ?? NonEmpty(obj.Str("rationale"))
            ?? NonEmpty(obj.Str("note"));

        var sessionId = NonEmpty(obj.Str("session_id")) ?? NonEmpty(obj.Str("source_session_id"));
        var profile = NonEmpty(obj.Str("profile")) ?? NonEmpty(obj.Str("bot"));
        var status = NonEmpty(obj.Str("status"));
        var needsReview = obj.Bool("needs_review")
            ?? (status == null || status.Equals("pending", StringComparison.OrdinalIgnoreCase)
                || status.Equals("needs_review", StringComparison.OrdinalIgnoreCase));

        var createdAt = ParseTimestamp(obj.Get("created_at") ?? obj.Get("timestamp") ?? obj.Get("at"));

        return new SelfImprovementProposal(
            Id: id,
            FileName: fallbackName ?? $"{id}.json",
            FilePath: NonEmpty(obj.Str("path")) ?? fallbackPath,
            Title: title,
            Target: target,
            Action: action,
            Content: content,
            PreviousContent: previous,
            Reason: reason,
            SourceSessionId: sessionId,
            Profile: profile,
            CreatedAt: createdAt,
            NeedsReview: needsReview,
            RawJson: raw);
    }

    private static string FormatTargetLabel(string? rawTarget)
    {
        if (string.IsNullOrWhiteSpace(rawTarget)) return "Memory";
        var t = rawTarget.Trim();
        if (t.Equals("user", StringComparison.OrdinalIgnoreCase)) return "USER.md";
        if (t.Equals("memory", StringComparison.OrdinalIgnoreCase)) return "MEMORY.md";
        return t;
    }

    private static DateTimeOffset? ParseTimestamp(JsonNode? node)
    {
        if (node is not JsonValue jv) return null;
        if (jv.TryGetValue(out double epoch) && double.IsFinite(epoch) && epoch > 0)
        {
            if (epoch > 1e12) return DateTimeOffset.FromUnixTimeMilliseconds((long)epoch);
            return DateTimeOffset.FromUnixTimeSeconds((long)epoch);
        }
        if (jv.TryGetValue(out string? text) && DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var dto))
            return dto;
        return null;
    }

    private static string? NonEmpty(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
}

public sealed record SelfImprovementUpdateEntry(
    string Id,
    string Profile,
    string SessionId,
    string SessionTitle,
    string Label,
    string Detail,
    SelfImprovementKind Kind,
    DateTimeOffset At);

public enum PendingLoadSource
{
    GatewayApi,
    FilesystemFallback,
    Empty,
    Offline,
    Error,
}

public sealed record PendingLoadResult(
    IReadOnlyList<SelfImprovementProposal> Proposals,
    IReadOnlyList<SelfImprovementUpdateEntry> ServerRecent,
    PendingLoadSource Source,
    string? Note);

public sealed record ProposalActionResult(
    bool Succeeded,
    bool EndpointUnavailable,
    string Message,
    IReadOnlyList<MemoryFileDelta>? AppliedChanges = null);

public sealed record MemoryProposalOperation(
    string Action,
    string TargetFileName,
    string? Content,
    string? OldText,
    string? MatchedEntry);

/// Pure, deterministic applier for Hermes staged memory proposals (`~/.hermes/pending/memory/*.json`)
/// targeting `~/.hermes/memories/USER.md` and `~/.hermes/memories/MEMORY.md` using Hermes's `\n§\n` entry delimiter.
public static class MemoryProposalApplier
{
    public const string EntryDelimiter = "\n§\n";

    public static (IReadOnlyList<MemoryProposalOperation>? Operations, string? Error) ParseOperations(SelfImprovementProposal proposal)
    {
        JsonNode? parsed;
        try
        {
            parsed = JsonNode.Parse(proposal.RawJson);
        }
        catch (JsonException)
        {
            return (null, "Staged proposal file does not contain valid JSON.");
        }

        if (parsed is not JsonObject root)
            return (null, "Staged proposal JSON must be an object.");

        var subsystem = NonEmpty(root.Str("subsystem"));
        if (subsystem != null && !subsystem.Equals("memory", StringComparison.OrdinalIgnoreCase))
            return (null, $"Only memory proposals can be applied directly without gateway approval endpoints (got '{subsystem}').");

        var payload = root.Obj("payload") ?? root;
        var defaultTarget = NonEmpty(payload.Str("target"))
            ?? NonEmpty(root.Str("target"))
            ?? NonEmpty(root.Str("memory_type"))
            ?? NonEmpty(root.Str("file"))
            ?? NonEmpty(proposal.Target);

        var topAction = NonEmpty(payload.Str("action"))
            ?? NonEmpty(root.Str("action"))
            ?? NonEmpty(root.Str("operation"))
            ?? NonEmpty(root.Str("op"))
            ?? NonEmpty(proposal.Action);

        var opsArray = payload.Arr("operations") ?? root.Arr("operations");
        var list = new List<MemoryProposalOperation>();

        if (opsArray != null)
        {
            if (opsArray.Count == 0)
                return (null, "Staged batch proposal contains no operations.");

            foreach (var item in opsArray)
            {
                if (item is not JsonObject opObj)
                    return (null, "Staged batch proposal contains an invalid operation entry.");
                var (op, err) = ParseSingleOp(opObj, defaultTarget, fallbackAction: null);
                if (err != null) return (null, err);
                list.Add(op!);
            }
            return (list, null);
        }

        var (single, singleErr) = ParseSingleOp(payload, defaultTarget, fallbackAction: topAction);
        if (singleErr != null) return (null, singleErr);
        list.Add(single!);
        return (list, null);
    }

    private static (MemoryProposalOperation? Op, string? Error) ParseSingleOp(
        JsonObject opObj,
        string? defaultTarget,
        string? fallbackAction)
    {
        var rawAction = NonEmpty(opObj.Str("action"))
            ?? NonEmpty(opObj.Str("operation"))
            ?? NonEmpty(opObj.Str("op"))
            ?? fallbackAction;
        if (rawAction == null)
            return (null, "Staged memory proposal is missing an action.");

        var action = rawAction.ToLowerInvariant() switch
        {
            "add" => "add",
            "patch" => "patch",
            "replace" => "replace",
            "remove" or "delete" => "remove",
            _ => null,
        };
        if (action == null)
            return (null, $"Unsupported memory proposal action '{rawAction}'.");

        var rawTarget = NonEmpty(opObj.Str("target"))
            ?? NonEmpty(opObj.Str("memory_type"))
            ?? NonEmpty(opObj.Str("file"))
            ?? defaultTarget;
        var targetFile = ResolveMemoryFileName(rawTarget);
        if (targetFile == null)
            return (null, $"Unsupported memory target '{rawTarget ?? "(none)"}'.");

        var content = opObj.Str("content")
            ?? opObj.Str("proposed")
            ?? opObj.Str("new_content")
            ?? opObj.Str("entry")
            ?? opObj.Str("text")
            ?? opObj.Str("value");

        var oldText = NonEmpty(opObj.Str("old_text"))
            ?? NonEmpty(opObj.Str("previous_content"))
            ?? NonEmpty(opObj.Str("previous"))
            ?? NonEmpty(opObj.Str("old_content"))
            ?? NonEmpty(opObj.Str("before"));

        var matchedEntry = NonEmpty(opObj.Str("matched_entry"));

        return (new MemoryProposalOperation(action, targetFile, content, oldText, matchedEntry), null);
    }

    public static string? ResolveMemoryFileName(string? target)
    {
        if (string.IsNullOrWhiteSpace(target)) return null;
        var t = target.Trim();
        if (t.Equals("user", StringComparison.OrdinalIgnoreCase)
            || t.Equals("user.md", StringComparison.OrdinalIgnoreCase))
            return "USER.md";
        if (t.Equals("memory", StringComparison.OrdinalIgnoreCase)
            || t.Equals("memory.md", StringComparison.OrdinalIgnoreCase))
            return "MEMORY.md";
        return null;
    }

    public static List<string> SplitEntries(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return [];
        var normalized = NormalizeNewlines(text);
        var parts = normalized.Split(EntryDelimiter, StringSplitOptions.None);
        var entries = new List<string>(parts.Length);
        foreach (var part in parts)
        {
            var trimmed = part.Trim();
            if (trimmed.Length > 0) entries.Add(trimmed);
        }
        return entries;
    }

    public static string JoinEntries(IReadOnlyList<string> entries) =>
        entries.Count == 0 ? "" : string.Join(EntryDelimiter, entries);

    public static (string? UpdatedContent, string? Error) ApplyToMarkdown(
        string? existingContent,
        IReadOnlyList<MemoryProposalOperation> operations)
    {
        var entries = SplitEntries(existingContent);

        foreach (var op in operations)
        {
            switch (op.Action)
            {
                case "add":
                {
                    var content = NormalizeNewlines(op.Content ?? "").Trim();
                    if (content.Length == 0)
                        return (null, "Memory add operation is missing content.");
                    if (!entries.Any(e => string.Equals(e, content, StringComparison.Ordinal)))
                        entries.Add(content);
                    break;
                }

                case "patch":
                {
                    var oldText = NormalizeNewlines(op.OldText ?? "");
                    if (string.IsNullOrEmpty(oldText))
                        return (null, "Memory patch operation is missing old_text.");
                    if (op.Content == null)
                        return (null, "Memory patch operation is missing content.");
                    var newText = NormalizeNewlines(op.Content);
                    var matchedEntry = op.MatchedEntry != null ? NormalizeNewlines(op.MatchedEntry).Trim() : null;

                    var idx = FindEntryIndex(entries, matchedEntry, oldText, out var findErr);
                    if (idx < 0)
                    {
                        if (!string.IsNullOrEmpty(newText) && entries.Any(e => e.Contains(newText, StringComparison.Ordinal)))
                            break; // already applied
                        return (null, findErr ?? $"Couldn't find the target entry in {op.TargetFileName} to patch.");
                    }

                    var entry = entries[idx];
                    var first = entry.IndexOf(oldText, StringComparison.Ordinal);
                    if (first < 0)
                    {
                        if (!string.IsNullOrEmpty(newText) && entry.Contains(newText, StringComparison.Ordinal))
                            break; // already applied
                        return (null, $"Couldn't find old_text inside the matched entry in {op.TargetFileName}.");
                    }
                    var second = entry.IndexOf(oldText, first + oldText.Length, StringComparison.Ordinal);
                    if (second >= 0)
                        return (null, $"old_text matched multiple spans in {op.TargetFileName}; couldn't patch safely.");

                    var patched = (entry[..first] + newText + entry[(first + oldText.Length)..]).Trim();
                    if (patched.Length == 0)
                        entries.RemoveAt(idx);
                    else
                        entries[idx] = patched;
                    break;
                }

                case "replace":
                {
                    var content = NormalizeNewlines(op.Content ?? "").Trim();
                    if (content.Length == 0)
                        return (null, "Memory replace operation is missing content.");
                    var oldText = op.OldText != null ? NormalizeNewlines(op.OldText) : null;
                    var matchedEntry = op.MatchedEntry != null ? NormalizeNewlines(op.MatchedEntry).Trim() : null;

                    var idx = FindEntryIndex(entries, matchedEntry, oldText, out var findErr);
                    if (idx < 0)
                    {
                        if (entries.Any(e => string.Equals(e, content, StringComparison.Ordinal)))
                            break; // already applied
                        return (null, findErr ?? $"Couldn't find the target entry in {op.TargetFileName} to replace.");
                    }
                    entries[idx] = content;
                    break;
                }

                case "remove":
                {
                    var oldText = op.OldText != null ? NormalizeNewlines(op.OldText)
                        : op.Content != null ? NormalizeNewlines(op.Content)
                        : null;
                    var matchedEntry = op.MatchedEntry != null ? NormalizeNewlines(op.MatchedEntry).Trim() : null;

                    var idx = FindEntryIndex(entries, matchedEntry, oldText, out var findErr);
                    if (idx < 0)
                        return (null, findErr ?? $"Couldn't find the target entry in {op.TargetFileName} to remove.");
                    entries.RemoveAt(idx);
                    break;
                }

                default:
                    return (null, $"Unsupported memory proposal action '{op.Action}'.");
            }
        }

        return (JoinEntries(entries), null);
    }

    public static string? DeriveHermesHome(string? proposalFilePath)
    {
        if (string.IsNullOrWhiteSpace(proposalFilePath)) return null;
        var raw = proposalFilePath.Trim();
        var useBackslash = raw.Length >= 3 && char.IsLetter(raw[0]) && raw[1] == ':' && raw[2] == '\\' && !raw.Contains('/');
        var norm = raw.Replace('\\', '/');
        const string marker = "/pending/memory/";
        var idx = norm.LastIndexOf(marker, StringComparison.OrdinalIgnoreCase);
        if (idx <= 0) return null;
        var home = norm[..idx];
        return useBackslash ? home.Replace('/', '\\') : home;
    }

    public static string CombineMemoryPath(string hermesHome, string memoryFileName)
    {
        var trimmed = hermesHome.TrimEnd('/', '\\');
        var useBackslash = trimmed.Length >= 3 && char.IsLetter(trimmed[0]) && trimmed[1] == ':' && trimmed[2] == '\\' && !trimmed.Contains('/');
        var sep = useBackslash ? '\\' : '/';
        return $"{trimmed}{sep}memories{sep}{memoryFileName}";
    }

    private static int FindEntryIndex(List<string> entries, string? matchedEntry, string? oldText, out string? error)
    {
        error = null;
        if (!string.IsNullOrWhiteSpace(matchedEntry))
        {
            for (var i = 0; i < entries.Count; i++)
            {
                if (string.Equals(entries[i], matchedEntry, StringComparison.Ordinal))
                    return i;
            }
            var normTarget = CollapseSpaces(matchedEntry);
            for (var i = 0; i < entries.Count; i++)
            {
                if (string.Equals(CollapseSpaces(entries[i]), normTarget, StringComparison.Ordinal))
                    return i;
            }
        }

        if (!string.IsNullOrWhiteSpace(oldText))
        {
            var hits = new List<int>();
            for (var i = 0; i < entries.Count; i++)
            {
                if (entries[i].Contains(oldText, StringComparison.Ordinal))
                    hits.Add(i);
            }
            if (hits.Count == 1) return hits[0];
            if (hits.Count > 1)
            {
                error = "Multiple memory entries matched old_text; couldn't apply safely.";
                return -1;
            }
        }

        error = "Couldn't find the matching memory entry (it may have already been edited or removed).";
        return -1;
    }

    private static string CollapseSpaces(string s) =>
        string.Join(' ', s.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    private static string NormalizeNewlines(string s) =>
        s.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');

    private static string? NonEmpty(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
}

public static class SelfImprovementWire
{
    public const string PendingRelativePath = "~/.hermes/pending/memory";

    public static async Task<PendingLoadResult> LoadPendingAsync(GatewaySession session, CancellationToken ct)
    {
        // 0. Prefer the live `limen-household` plugin when mounted (`/api/plugins/limen-household/pending?full=1`).
        var householdPending = await LimenHouseholdWire.GetPendingAsync(session, full: true, ct);
        if (householdPending != null)
        {
            return new PendingLoadResult(householdPending, [], PendingLoadSource.GatewayApi, null);
        }

        // 1. Prefer dedicated gateway endpoint when installed.
        try
        {
            var apiResp = await session.SendAsync(HttpMethod.Get, "/api/memory/pending", timeout: TimeSpan.FromSeconds(12), ct: ct);
            if (apiResp.Status is >= 200 and < 300)
            {
                var root = J.Parse(apiResp.Body);
                var items = root.Arr("proposals") ?? root.Arr("items") ?? root.Arr("pending") ?? (root as JsonArray);
                var proposals = new List<SelfImprovementProposal>();
                if (items != null)
                {
                    foreach (var item in items)
                    {
                        if (SelfImprovementProposal.ParseJsonNode(item) is { } p)
                            proposals.Add(p);
                    }
                }
                var recent = ParseRecentEntries(root.Arr("recent") ?? root.Arr("updated"));
                return new PendingLoadResult(proposals, recent, PendingLoadSource.GatewayApi, null);
            }
            if (apiResp.Status is not (404 or 405 or 501))
            {
                return new PendingLoadResult([], [], PendingLoadSource.Error, $"Gateway returned HTTP {apiResp.Status} while reading pending memory proposals.");
            }
        }
        catch (OperationCanceledException) { throw; }
        catch (GatewayException) { }
        catch (Exception ex) when (ex is HttpRequestException or JsonException)
        {
            return new PendingLoadResult([], [], PendingLoadSource.Error, $"Couldn't read pending memory proposals: {ex.Message}");
        }

        // 2. Fallback: inspect staged ~/.hermes/pending/memory/*.json via existing /api/fs/list + /api/fs/read-text.
        var candidateDirs = new List<string> { PendingRelativePath };
        try
        {
            var status = await session.GetJsonAsync("/api/status", timeout: TimeSpan.FromSeconds(8), ct: ct);
            if (status.Str("hermes_home") is { Length: > 0 } hh)
                candidateDirs.Add($"{hh.TrimEnd('/', '\\')}/pending/memory");
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        try
        {
            var cwdResp = await session.GetJsonAsync("/api/fs/default-cwd", timeout: TimeSpan.FromSeconds(8), ct: ct);
            if (InferHomePendingPath(cwdResp.Str("cwd")) is { } homeDir && !candidateDirs.Contains(homeDir, StringComparer.Ordinal))
                candidateDirs.Add(homeDir);
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        JsonNode? listJson = null;
        string? listError = null;
        foreach (var dir in candidateDirs)
        {
            try
            {
                var resp = await session.SendAsync(HttpMethod.Get, "/api/fs/list", [new("path", dir)], null, TimeSpan.FromSeconds(10), ct: ct);
                if (resp.Status is >= 200 and < 300)
                {
                    var parsed = J.Parse(resp.Body);
                    if (parsed.Str("error") is { Length: > 0 } err)
                    {
                        listError = err;
                        continue;
                    }
                    listJson = parsed;
                    break;
                }
            }
            catch (OperationCanceledException) { throw; }
            catch (GatewayException ex) { listError = ex.Message; }
        }

        if (listJson == null)
        {
            // Missing folder on gateway means zero staged files — never fabricate entries.
            var note = listError != null && !listError.Contains("ENOENT", StringComparison.OrdinalIgnoreCase) && !listError.Contains("not found", StringComparison.OrdinalIgnoreCase)
                ? $"No staged proposals loaded ({listError})."
                : null;
            return new PendingLoadResult([], [], PendingLoadSource.Empty, note);
        }

        var entries = listJson.Arr("entries") ?? [];
        var jsonFiles = new List<(string Name, string Path)>();
        foreach (var entry in entries)
        {
            if (entry.Bool("isDirectory") == true) continue;
            var name = entry.Str("name");
            var path = entry.Str("path");
            if (string.IsNullOrWhiteSpace(name) || string.IsNullOrWhiteSpace(path)) continue;
            if (!name.EndsWith(".json", StringComparison.OrdinalIgnoreCase)) continue;
            jsonFiles.Add((name, path));
        }

        if (jsonFiles.Count == 0)
            return new PendingLoadResult([], [], PendingLoadSource.Empty, null);

        var loaded = new List<SelfImprovementProposal>(jsonFiles.Count);
        foreach (var (name, path) in jsonFiles)
        {
            try
            {
                var fileResp = await session.SendAsync(HttpMethod.Get, "/api/fs/read-text", [new("path", path)], null, TimeSpan.FromSeconds(10), ct: ct);
                if (fileResp.Status is < 200 or >= 300) continue;
                var fileJson = J.Parse(fileResp.Body);
                var text = fileJson.Str("text");
                if (string.IsNullOrWhiteSpace(text)) continue;
                loaded.Add(SelfImprovementProposal.Parse(path, name, text));
            }
            catch (OperationCanceledException) { throw; }
            catch { }
        }

        loaded.Sort((a, b) => Nullable.Compare(b.CreatedAt, a.CreatedAt));
        return new PendingLoadResult(
            loaded,
            [],
            loaded.Count > 0 ? PendingLoadSource.FilesystemFallback : PendingLoadSource.Empty,
            loaded.Count > 0 ? "Showing staged proposals from ~/.hermes/pending/memory." : null);
    }

    public static Task<ProposalActionResult> ApplyActionAsync(
        GatewaySession session,
        SelfImprovementProposal proposal,
        bool approve,
        CancellationToken ct) =>
        ApplyActionAsync(session, proposal, approve, rpcCall: null, sessionHint: null, forceFilesystemApply: false, ct: ct);

    public static Task<ProposalActionResult> ApplyActionAsync(
        HermesClient client,
        SelfImprovementProposal proposal,
        bool approve,
        string? fallbackSessionId = null,
        string? fallbackProfile = null,
        bool forceFilesystemApply = false,
        CancellationToken ct = default)
    {
        Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>>? rpcCall =
            client.Rpc.State == ConnectionState.Open
                ? (m, p, t, c) => client.Rpc.RequestAsync(m, p, t, c)
                : null;

        var defaultBot = client.Bots?.FirstOrDefault(b => b.IsDefault) ?? client.Bots?.FirstOrDefault();
        var profile = !string.IsNullOrWhiteSpace(proposal.Profile) ? proposal.Profile.Trim()
            : !string.IsNullOrWhiteSpace(fallbackProfile) ? fallbackProfile.Trim()
            : defaultBot?.Name ?? "default";
        var matchedBot = client.Bots?.FirstOrDefault(b => string.Equals(b.Name, profile, StringComparison.OrdinalIgnoreCase))
            ?? defaultBot;
        var sessionId = !string.IsNullOrWhiteSpace(proposal.SourceSessionId) ? proposal.SourceSessionId.Trim()
            : !string.IsNullOrWhiteSpace(fallbackSessionId) ? fallbackSessionId.Trim()
            : matchedBot?.Canonical?.OpenId ?? defaultBot?.Canonical?.OpenId;

        (string SessionId, string Profile)? hint = !string.IsNullOrWhiteSpace(sessionId)
            ? (sessionId, profile)
            : null;

        return ApplyActionAsync(client.Session, proposal, approve, rpcCall, hint, forceFilesystemApply, ct);
    }

    /// 3-tier approve/discard flow:
    /// 1. Dedicated REST endpoint (`POST /api/memory/pending/{id}/{approve|discard}`) when exposed by the gateway.
    /// 2. Official gateway slash command (`slash.exec` `memory approve|reject|discard <id>`) when RPC is open.
    /// 3. Direct gateway filesystem fallback (`/api/fs/read-text`, `/api/fs/write-text`, `DELETE /api/files` or
    ///    `POST /api/fs/rename`) for gateways that don't expose pending-memory endpoints, hit the v1.0.0
    ///    `slash_worker` memory-store bug, or when applying an inline-edited proposal (`forceFilesystemApply: true`).
    public static Task<ProposalActionResult> ApplyActionAsync(
        GatewaySession session,
        SelfImprovementProposal proposal,
        bool approve,
        Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>>? rpcCall,
        (string SessionId, string Profile)? sessionHint,
        CancellationToken ct) =>
        ApplyActionAsync(session, proposal, approve, rpcCall, sessionHint, forceFilesystemApply: false, ct: ct);

    public static async Task<ProposalActionResult> ApplyActionAsync(
        GatewaySession session,
        SelfImprovementProposal proposal,
        bool approve,
        Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>>? rpcCall,
        (string SessionId, string Profile)? sessionHint,
        bool forceFilesystemApply,
        CancellationToken ct)
    {
        // Tier 0: `limen-household` plugin endpoints (`/api/plugins/limen-household/pending/{id}/{apply|discard}`).
        // Respects the Phase-2 Architecture Guard: if the plugin is mounted and returns `write_disabled` or
        // `preflight_failed`, surface that directly and NEVER fall back to bare `.md` writes.
        if (!forceFilesystemApply || !approve)
        {
            var hh = approve
                ? await LimenHouseholdWire.ApplyPendingAsync(session, proposal.Id, ct)
                : await LimenHouseholdWire.DiscardPendingAsync(session, proposal.Id, ct);
            if (!hh.EndpointUnavailable)
                return new ProposalActionResult(hh.Succeeded, false, hh.Message);
        }

        if (forceFilesystemApply && approve)
            return await ApplyViaFilesystemAsync(session, proposal, approve: true, ct);

        var verb = approve ? "approve" : "discard";
        var route = $"/api/memory/pending/{Uri.EscapeDataString(proposal.Id)}/{verb}";
        var body = new JsonObject
        {
            ["id"] = proposal.Id,
            ["file_name"] = proposal.FileName,
        };
        if (proposal.FilePath != null) body["path"] = proposal.FilePath;

        // Tier 1: Dedicated REST endpoint (future-proof when gateway exposes it).
        try
        {
            var resp = await session.SendAsync(HttpMethod.Post, route, null, body, TimeSpan.FromSeconds(15), ct: ct);
            if (resp.Status is >= 200 and < 300)
                return new ProposalActionResult(true, false, approve ? "Proposal approved and applied." : "Proposal discarded.");
            if (resp.Status is not (404 or 405 or 501))
            {
                var err = ExtractHttpError(resp.Body, resp.Status);
                return new ProposalActionResult(false, false, $"Couldn't {verb} proposal: {err}");
            }
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return new ProposalActionResult(false, false, $"Couldn't reach the gateway to {verb} this proposal.");
        }

        // Tier 2: Official gateway slash command (`slash.exec`).
        if (rpcCall != null && sessionHint is { } hint && !string.IsNullOrWhiteSpace(hint.SessionId))
        {
            var slashResult = await TryApplyViaSlashExecAsync(session, rpcCall, hint.SessionId, hint.Profile, proposal, approve, ct);
            if (slashResult != null) return slashResult;
        }

        // Tier 3: Direct gateway filesystem fallback (`/api/fs/*`).
        return await ApplyViaFilesystemAsync(session, proposal, approve, ct);
    }

    private static async Task<ProposalActionResult?> TryApplyViaSlashExecAsync(
        GatewaySession session,
        Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> rpcCall,
        string storedSessionId,
        string profile,
        SelfImprovementProposal proposal,
        bool approve,
        CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(proposal.Id) || proposal.Id.Any(char.IsWhiteSpace))
            return null;

        string runtimeId;
        try
        {
            var resumed = await rpcCall("session.resume", new JsonObject
            {
                ["session_id"] = storedSessionId,
                ["profile"] = profile,
                ["omit_messages"] = true,
            }, TimeSpan.FromSeconds(10), ct);
            runtimeId = resumed.Text("session_id") ?? storedSessionId;
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception)
        {
            return null;
        }

        var commands = approve
            ? new[] { $"memory approve {proposal.Id}" }
            : new[] { $"memory reject {proposal.Id}", $"memory discard {proposal.Id}" };

        foreach (var cmd in commands)
        {
            try
            {
                var res = await rpcCall("slash.exec", new JsonObject
                {
                    ["session_id"] = runtimeId,
                    ["profile"] = profile,
                    ["command"] = cmd,
                }, TimeSpan.FromSeconds(20), ct);

                var output = res.Str("output") ?? "";
                if (SlashOutputIndicatesFailure(output))
                    continue;

                if (!string.IsNullOrWhiteSpace(proposal.FilePath)
                    && await IsProposalFilePresentAsync(session, proposal.FilePath, ct))
                {
                    // Staged file is still present on disk — slash command did not actually consume it.
                    continue;
                }

                return new ProposalActionResult(true, false, approve ? "Proposal approved and applied." : "Proposal discarded.");
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception)
            {
                // Fall through to next command candidate or filesystem fallback.
            }
        }

        return null;
    }

    internal static bool SlashOutputIndicatesFailure(string? output)
    {
        if (string.IsNullOrWhiteSpace(output)) return true;
        var text = output.Trim();
        string[] failureMarkers =
        [
            "memory store unavailable",
            "not found",
            "no pending",
            "unknown command",
            "unknown subcommand",
            "unknown action",
            "usage:",
            "error:",
            "failed",
            "could not",
            "couldn't",
            "cannot ",
            "unavailable",
            "invalid ",
            "denied",
        ];
        foreach (var marker in failureMarkers)
        {
            if (text.Contains(marker, StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    private static async Task<bool> IsProposalFilePresentAsync(GatewaySession session, string filePath, CancellationToken ct)
    {
        try
        {
            var statResp = await session.SendAsync(HttpMethod.Get, "/api/fs/stat", [new("path", filePath)], null, TimeSpan.FromSeconds(8), ct: ct);
            if (statResp.Status is >= 200 and < 300)
            {
                var statJson = J.Parse(statResp.Body);
                if (statJson.Str("error") == null && statJson.Text("path") != null)
                    return true;
            }
            else if (statResp.Status == 404)
            {
                return false;
            }
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        try
        {
            var readResp = await session.SendAsync(HttpMethod.Get, "/api/fs/read-text", [new("path", filePath)], null, TimeSpan.FromSeconds(8), ct: ct);
            if (readResp.Status is >= 200 and < 300)
            {
                var parsed = J.Parse(readResp.Body);
                return parsed.Str("error") == null && parsed.Str("text") != null;
            }
            if (readResp.Status == 404) return false;
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        return false;
    }

    private static async Task<ProposalActionResult> ApplyViaFilesystemAsync(
        GatewaySession session,
        SelfImprovementProposal proposal,
        bool approve,
        CancellationToken ct)
    {
        var proposalPath = !string.IsNullOrWhiteSpace(proposal.FilePath)
            ? proposal.FilePath
            : await ResolveProposalFilePathAsync(session, proposal, ct);

        if (!approve)
        {
            if (string.IsNullOrWhiteSpace(proposalPath))
            {
                return new ProposalActionResult(
                    false,
                    true,
                    "The gateway doesn't expose pending-memory discard endpoints and the staged proposal path couldn't be resolved.");
            }
            var (retired, unavailable, retireErr) = await RetireProposalFileAsync(session, proposalPath, proposal.FileName, approve: false, ct);
            return retired
                ? new ProposalActionResult(true, false, "Proposal discarded.")
                : new ProposalActionResult(false, unavailable, $"Couldn't discard proposal: {retireErr}");
        }

        // Approve: parse operations, apply to target memory file(s) in-memory first, then write & retire staged file.
        var (ops, parseErr) = MemoryProposalApplier.ParseOperations(proposal);
        if (parseErr != null || ops == null || ops.Count == 0)
            return new ProposalActionResult(false, false, parseErr ?? "Couldn't parse staged memory proposal.");

        var hermesHome = MemoryProposalApplier.DeriveHermesHome(proposalPath)
            ?? await ResolveHermesHomeAsync(session, ct);
        if (string.IsNullOrWhiteSpace(hermesHome))
        {
            return new ProposalActionResult(
                false,
                true,
                "Couldn't determine the gateway's Hermes home folder to apply this staged proposal.");
        }

        // Group operations by target file while preserving order.
        var grouped = new List<(string FileName, string TargetPath, List<MemoryProposalOperation> Ops)>();
        foreach (var op in ops)
        {
            var group = grouped.FirstOrDefault(g => string.Equals(g.FileName, op.TargetFileName, StringComparison.OrdinalIgnoreCase));
            if (group.Ops == null)
            {
                group = (op.TargetFileName, MemoryProposalApplier.CombineMemoryPath(hermesHome, op.TargetFileName), new List<MemoryProposalOperation>());
                grouped.Add(group);
            }
            group.Ops.Add(op);
        }

        // Phase 1: Read and compute every target file update before writing anything.
        var writes = new List<(string FileName, string TargetPath, string ExistingContent, string UpdatedContent)>(grouped.Count);
        foreach (var (fileName, targetPath, fileOps) in grouped)
        {
            var (existingText, readErr) = await ReadFileTextAsync(session, targetPath, ct);
            if (readErr != null)
                return new ProposalActionResult(false, false, $"Couldn't read {fileName} on the gateway: {readErr}");

            var (updated, applyErr) = MemoryProposalApplier.ApplyToMarkdown(existingText, fileOps);
            if (applyErr != null || updated == null)
                return new ProposalActionResult(false, false, applyErr ?? $"Couldn't apply proposal to {fileName}.");

            writes.Add((fileName, targetPath, existingText ?? "", updated));
        }

        // Phase 2: Write updated memory file(s) via POST /api/fs/write-text.
        var writtenFiles = new List<string>(writes.Count);
        var deltas = new List<MemoryFileDelta>(writes.Count);
        foreach (var (fileName, targetPath, existingContent, updatedContent) in writes)
        {
            var (wrote, writeUnavailable, writeErr) = await WriteFileTextAsync(session, targetPath, updatedContent, ct);
            if (!wrote)
            {
                return new ProposalActionResult(
                    false,
                    writeUnavailable,
                    writeUnavailable
                        ? "The gateway doesn't expose pending-memory or file-write endpoints yet. Use /memory in chat or the CLI to apply staged proposals."
                        : $"Couldn't write {fileName}: {writeErr}",
                    deltas.Count > 0 ? deltas : null);
            }
            writtenFiles.Add(fileName);
            deltas.Add(new MemoryFileDelta(fileName, targetPath, existingContent, updatedContent));
        }

        var targetSummary = string.Join(" and ", writtenFiles);

        // Phase 3: Retire the staged proposal file so it leaves ~/.hermes/pending/memory/*.json.
        if (!string.IsNullOrWhiteSpace(proposalPath))
        {
            var (retired, _, retireErr) = await RetireProposalFileAsync(session, proposalPath, proposal.FileName, approve: true, ct);
            if (!retired)
            {
                return new ProposalActionResult(
                    false,
                    false,
                    $"Applied to {targetSummary}, but couldn't remove staged file {proposal.FileName} ({retireErr}).",
                    deltas);
            }
        }

        return new ProposalActionResult(true, false, $"Proposal approved and applied to {targetSummary}.", deltas);
    }

    private static async Task<(string? Text, string? Error)> ReadFileTextAsync(
        GatewaySession session,
        string path,
        CancellationToken ct)
    {
        try
        {
            var resp = await session.SendAsync(HttpMethod.Get, "/api/fs/read-text", [new("path", path)], null, TimeSpan.FromSeconds(12), ct: ct);
            if (resp.Status == 404) return ("", null);
            if (resp.Status is >= 200 and < 300)
            {
                var parsed = J.Parse(resp.Body);
                if (parsed.Str("error") is { Length: > 0 } err)
                {
                    if (IsMissingFileMessage(err)) return ("", null);
                    return (null, err);
                }
                if (parsed.Bool("truncated") == true)
                {
                    var dl = await session.SendAsync(HttpMethod.Get, "/api/fs/download", [new("path", path)], null, TimeSpan.FromSeconds(20), ct: ct);
                    if (dl.Status is >= 200 and < 300) return (dl.Body, null);
                    return (null, ExtractHttpError(dl.Body, dl.Status));
                }
                return (parsed.Str("text") ?? "", null);
            }
            var detail = ExtractHttpError(resp.Body, resp.Status);
            if (IsMissingFileMessage(detail)) return ("", null);
            return (null, detail);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return (null, ex.Message);
        }
    }

    internal static Task<(bool Ok, bool EndpointUnavailable, string? Error)> WriteFileTextDirectAsync(
        GatewaySession session,
        string path,
        string content,
        CancellationToken ct) =>
        WriteFileTextAsync(session, path, content, ct);

    private static async Task<(bool Ok, bool EndpointUnavailable, string? Error)> WriteFileTextAsync(
        GatewaySession session,
        string path,
        string content,
        CancellationToken ct)
    {
        async Task<HttpAnswer> PostWriteAsync() =>
            await session.SendAsync(
                HttpMethod.Post,
                "/api/fs/write-text",
                null,
                new JsonObject { ["path"] = path, ["content"] = content },
                TimeSpan.FromSeconds(20),
                ct: ct);

        try
        {
            var resp = await PostWriteAsync();
            if (resp.Status == 400 && ParentDirMissing(resp.Body))
            {
                var parent = ParentDirectory(path);
                if (!string.IsNullOrWhiteSpace(parent))
                {
                    await session.SendAsync(
                        HttpMethod.Post,
                        "/api/files/mkdir",
                        null,
                        new JsonObject { ["path"] = parent },
                        TimeSpan.FromSeconds(12),
                        ct: ct);
                    resp = await PostWriteAsync();
                }
            }

            if (resp.Status is 404 or 405 or 501)
                return (false, true, ExtractHttpError(resp.Body, resp.Status));
            if (resp.Status is < 200 or >= 300)
                return (false, false, ExtractHttpError(resp.Body, resp.Status));

            var parsed = J.Parse(resp.Body);
            if (parsed is JsonObject obj && (obj.Bool("ok") == false || obj.Str("error") is { Length: > 0 }))
                return (false, false, obj.Str("error") ?? obj.Str("detail") ?? "Gateway refused to write the file.");

            return (true, false, null);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return (false, false, ex.Message);
        }
    }

    private static async Task<(bool Retired, bool EndpointUnavailable, string? Error)> RetireProposalFileAsync(
        GatewaySession session,
        string proposalPath,
        string? proposalFileName,
        bool approve,
        CancellationToken ct)
    {
        var unavailableCount = 0;
        string? lastErr = null;

        // 1. Try DELETE /api/files (removes the file cleanly when allowed by gateway).
        try
        {
            var delResp = await session.SendAsync(
                HttpMethod.Delete,
                "/api/files",
                null,
                new JsonObject { ["path"] = proposalPath, ["recursive"] = false },
                TimeSpan.FromSeconds(12),
                ct: ct);
            if (delResp.Status is >= 200 and < 300 or 404)
                return (true, false, null);
            if (delResp.Status is 405 or 501) unavailableCount++;
            lastErr = ExtractHttpError(delResp.Body, delResp.Status);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            lastErr = ex.Message;
        }

        // 2. Fallback: POST /api/fs/rename to `<name>.approved` / `<name>.discarded` so it no longer matches `*.json`.
        var fileName = ExtractFileName(proposalFileName, proposalPath);
        if (string.IsNullOrWhiteSpace(fileName))
            return (false, unavailableCount > 0, lastErr ?? "Missing staged proposal file name.");

        var suffix = approve ? "approved" : "discarded";
        var candidates = new[]
        {
            $"{fileName}.{suffix}",
            $"{fileName}.{suffix}-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}",
        };

        foreach (var newName in candidates)
        {
            try
            {
                var renResp = await session.SendAsync(
                    HttpMethod.Post,
                    "/api/fs/rename",
                    null,
                    new JsonObject { ["path"] = proposalPath, ["name"] = newName },
                    TimeSpan.FromSeconds(12),
                    ct: ct);

                if (renResp.Status == 404)
                    return (true, false, null); // already removed
                if (renResp.Status is >= 200 and < 300)
                {
                    var parsed = J.Parse(renResp.Body);
                    if (parsed is JsonObject obj && obj.Bool("ok") == false && obj.Str("error") is { Length: > 0 } err)
                    {
                        lastErr = err;
                        continue;
                    }
                    return (true, false, null);
                }
                if (renResp.Status == 409)
                {
                    lastErr = ExtractHttpError(renResp.Body, renResp.Status);
                    continue; // try timestamped suffix
                }
                if (renResp.Status is 405 or 501) unavailableCount++;
                lastErr = ExtractHttpError(renResp.Body, renResp.Status);
                break;
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex) when (ex is GatewayException or HttpRequestException)
            {
                lastErr = ex.Message;
                break;
            }
        }

        return (false, unavailableCount >= 2, lastErr ?? "Couldn't retire staged proposal file.");
    }

    private static async Task<string?> ResolveHermesHomeAsync(GatewaySession session, CancellationToken ct)
    {
        try
        {
            var status = await session.GetJsonAsync("/api/status", timeout: TimeSpan.FromSeconds(8), ct: ct);
            if (status.Str("hermes_home") is { Length: > 0 } hh)
                return hh.TrimEnd('/', '\\');
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        try
        {
            var cwdResp = await session.GetJsonAsync("/api/fs/default-cwd", timeout: TimeSpan.FromSeconds(8), ct: ct);
            if (InferHomePendingPath(cwdResp.Str("cwd")) is { } pendingDir)
                return MemoryProposalApplier.DeriveHermesHome(pendingDir + "/x.json");
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        return null;
    }

    private static async Task<string?> ResolveProposalFilePathAsync(
        GatewaySession session,
        SelfImprovementProposal proposal,
        CancellationToken ct)
    {
        var hermesHome = await ResolveHermesHomeAsync(session, ct);
        if (string.IsNullOrWhiteSpace(hermesHome)) return null;
        var fileName = ExtractFileName(proposal.FileName, null) ?? $"{proposal.Id}.json";
        var sep = hermesHome.Length >= 3 && char.IsLetter(hermesHome[0]) && hermesHome[1] == ':' && hermesHome[2] == '\\' && !hermesHome.Contains('/')
            ? '\\' : '/';
        return $"{hermesHome.TrimEnd('/', '\\')}{sep}pending{sep}memory{sep}{fileName}";
    }

    private static string? ExtractFileName(string? fileName, string? filePath)
    {
        if (!string.IsNullOrWhiteSpace(fileName))
        {
            var trimmed = fileName.Trim();
            if (!trimmed.Contains('/') && !trimmed.Contains('\\')) return trimmed;
        }
        if (string.IsNullOrWhiteSpace(filePath)) return null;
        var norm = filePath.Replace('\\', '/').TrimEnd('/');
        var slash = norm.LastIndexOf('/');
        var name = slash >= 0 ? norm[(slash + 1)..] : norm;
        return string.IsNullOrWhiteSpace(name) ? null : name;
    }

    private static string? ParentDirectory(string path)
    {
        var trimmed = path.TrimEnd('/', '\\');
        var idx = trimmed.LastIndexOfAny(['/', '\\']);
        return idx > 0 ? trimmed[..idx] : null;
    }

    private static bool ParentDirMissing(string body) =>
        body.Contains("Parent directory does not exist", StringComparison.OrdinalIgnoreCase)
        || body.Contains("ENOENT", StringComparison.OrdinalIgnoreCase)
        || body.Contains("No such file or directory", StringComparison.OrdinalIgnoreCase);

    private static bool IsMissingFileMessage(string text) =>
        text.Contains("ENOENT", StringComparison.OrdinalIgnoreCase)
        || text.Contains("not found", StringComparison.OrdinalIgnoreCase)
        || text.Contains("does not exist", StringComparison.OrdinalIgnoreCase)
        || text.Contains("No such file", StringComparison.OrdinalIgnoreCase);

    private static string ExtractHttpError(string body, int status)
    {
        try
        {
            var parsed = J.Parse(body);
            var msg = parsed.Str("detail") ?? parsed.Str("error") ?? parsed.Str("message");
            if (!string.IsNullOrWhiteSpace(msg)) return msg;
        }
        catch { }
        return $"HTTP {status}";
    }

    internal static string? InferHomePendingPath(string? cwd)
    {
        if (string.IsNullOrWhiteSpace(cwd)) return null;
        var norm = cwd.Replace('\\', '/').TrimEnd('/');
        if (norm.StartsWith("/root", StringComparison.Ordinal))
            return "/root/.hermes/pending/memory";
        foreach (var prefix in new[] { "/home/", "/Users/" })
        {
            if (norm.StartsWith(prefix, StringComparison.Ordinal))
            {
                var rest = norm[prefix.Length..];
                var slash = rest.IndexOf('/');
                var user = slash >= 0 ? rest[..slash] : rest;
                if (user.Length > 0) return $"{prefix}{user}/.hermes/pending/memory";
            }
        }
        return null;
    }

    private static IReadOnlyList<SelfImprovementUpdateEntry> ParseRecentEntries(JsonArray? arr)
    {
        if (arr == null) return [];
        var list = new List<SelfImprovementUpdateEntry>();
        foreach (var item in arr)
        {
            if (item is not JsonObject obj) continue;
            var id = obj.Str("id") ?? Guid.NewGuid().ToString("N");
            var label = obj.Str("label") ?? "Self-improvement review · Memory updated";
            var detail = obj.Str("detail") ?? obj.Str("summary") ?? "";
            var profile = obj.Str("profile") ?? "default";
            var sessionId = obj.Str("session_id") ?? "";
            var sessionTitle = obj.Str("session_title") ?? "Chat";
            var at = DateTimeOffset.TryParse(obj.Str("at"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var parsed)
                ? parsed
                : DateTimeOffset.UtcNow;
            list.Add(new SelfImprovementUpdateEntry(id, profile, sessionId, sessionTitle, label, detail, SelfImprovementKind.MemoryUpdated, at));
        }
        return list;
    }
}
