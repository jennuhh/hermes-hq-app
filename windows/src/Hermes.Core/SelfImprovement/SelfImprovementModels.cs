using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.Model;
using Hermes.Core.Net;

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
        var stem = string.IsNullOrWhiteSpace(fallbackName) ? null : Path.GetFileNameWithoutExtension(fallbackName);
        var id = NonEmpty(obj.Str("id"))
            ?? NonEmpty(obj.Str("proposal_id"))
            ?? NonEmpty(stem)
            ?? NonEmpty(fallbackName)
            ?? Guid.NewGuid().ToString("N");

        var target = NonEmpty(obj.Str("target"))
            ?? NonEmpty(obj.Str("memory_type"))
            ?? NonEmpty(obj.Str("file"))
            ?? NonEmpty(obj.Str("section"))
            ?? "Memory";

        var action = NonEmpty(obj.Str("action"))
            ?? NonEmpty(obj.Str("operation"))
            ?? NonEmpty(obj.Str("op"))
            ?? "Add";

        var content = NonEmpty(obj.Str("content"))
            ?? NonEmpty(obj.Str("proposed"))
            ?? NonEmpty(obj.Str("new_content"))
            ?? NonEmpty(obj.Str("entry"))
            ?? NonEmpty(obj.Str("text"))
            ?? NonEmpty(obj.Str("value"))
            ?? NonEmpty(obj.Str("diff"))
            ?? raw;

        var previous = NonEmpty(obj.Str("previous_content"))
            ?? NonEmpty(obj.Str("previous"))
            ?? NonEmpty(obj.Str("old_content"))
            ?? NonEmpty(obj.Str("before"))
            ?? NonEmpty(obj.Str("old_text"));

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

public sealed record ProposalActionResult(bool Succeeded, bool EndpointUnavailable, string Message);

public static class SelfImprovementWire
{
    public const string PendingRelativePath = "~/.hermes/pending/memory";

    public static async Task<PendingLoadResult> LoadPendingAsync(GatewaySession session, CancellationToken ct)
    {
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

    public static async Task<ProposalActionResult> ApplyActionAsync(
        GatewaySession session,
        SelfImprovementProposal proposal,
        bool approve,
        CancellationToken ct)
    {
        var verb = approve ? "approve" : "discard";
        var route = $"/api/memory/pending/{Uri.EscapeDataString(proposal.Id)}/{verb}";
        var body = new JsonObject
        {
            ["id"] = proposal.Id,
            ["file_name"] = proposal.FileName,
        };
        if (proposal.FilePath != null) body["path"] = proposal.FilePath;

        try
        {
            var resp = await session.SendAsync(HttpMethod.Post, route, null, body, TimeSpan.FromSeconds(15), ct: ct);
            if (resp.Status is >= 200 and < 300)
                return new ProposalActionResult(true, false, approve ? "Proposal approved and applied." : "Proposal discarded.");
            if (resp.Status is 404 or 405 or 501)
            {
                return new ProposalActionResult(
                    false,
                    true,
                    "The gateway doesn't expose pending-memory approve/discard endpoints yet. Use /memory in chat or the CLI to apply or discard staged proposals.");
            }
            var err = J.Parse(resp.Body).Str("detail") ?? J.Parse(resp.Body).Str("error") ?? $"HTTP {resp.Status}";
            return new ProposalActionResult(false, false, $"Couldn't {verb} proposal: {err}");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return new ProposalActionResult(false, false, $"Couldn't reach the gateway to {verb} this proposal.");
        }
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
