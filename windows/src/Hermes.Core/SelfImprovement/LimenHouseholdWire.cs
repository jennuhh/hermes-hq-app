using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.Briefs;
using Hermes.Core.Net;

namespace Hermes.Core.SelfImprovement;

public sealed record HouseholdCap(int Limit, int Used);

public sealed record HouseholdStatus(
    bool Ok,
    string Plugin,
    string Version,
    HouseholdCap? MemoryCap,
    HouseholdCap? UserCap,
    int LiveClaimsCount,
    int StagedCount,
    int BriefsTriagedCount,
    bool WriteEnabled);

public sealed record HouseholdClaimCard(
    int Index,
    string Target,
    int Chars,
    string ClaimId,
    IReadOnlyList<string> SupersedesChain,
    bool Protected,
    string Text);

public sealed record HouseholdLineageEntry(
    string Id,
    string? Timestamp,
    string? Action,
    string? Supersedes,
    string? Content,
    string? Note);

public sealed record HouseholdBriefTriage(
    string BriefId,
    string? Path,
    string? ReviewedAt,
    string? Verdict,
    bool Flagged)
{
    public bool IsReviewed => !string.IsNullOrWhiteSpace(ReviewedAt) || !string.IsNullOrWhiteSpace(Verdict);
}

public sealed record HouseholdWriteResult(
    bool Succeeded,
    bool WriteDisabled,
    bool PreflightFailed,
    bool EndpointUnavailable,
    string Message,
    string? Detail = null,
    HouseholdBriefTriage? BriefRow = null);

/// Client for the live `limen-household` dashboard plugin (`/api/plugins/limen-household/*`).
/// Shares the app's existing gateway session cookie auth; never fabricates rows when offline or 404.
public static class LimenHouseholdWire
{
    public const string BaseRoute = "/api/plugins/limen-household";

    public static async Task<HouseholdStatus?> GetStatusAsync(GatewaySession session, CancellationToken ct = default)
    {
        try
        {
            var resp = await session.SendAsync(HttpMethod.Get, $"{BaseRoute}/status", timeout: TimeSpan.FromSeconds(20), ct: ct);
            if (resp.Status is 404 or 405 or 501) return null;
            if (resp.Status is < 200 or >= 300) return null;
            return ParseStatus(J.Parse(resp.Body));
        }
        catch (OperationCanceledException) { throw; }
        catch { return null; }
    }

    public static async Task<IReadOnlyList<HouseholdClaimCard>?> GetClaimsAsync(
        GatewaySession session,
        string target = "all",
        CancellationToken ct = default)
    {
        var cleanTarget = target is "memory" or "user" ? target : "all";
        try
        {
            var resp = await session.SendAsync(
                HttpMethod.Get,
                $"{BaseRoute}/claims",
                [new("target", cleanTarget)],
                null,
                TimeSpan.FromSeconds(15),
                ct: ct);
            if (resp.Status is 404 or 405 or 501) return null;
            if (resp.Status is < 200 or >= 300) return null;
            return ParseClaims(J.Parse(resp.Body));
        }
        catch (OperationCanceledException) { throw; }
        catch { return null; }
    }

    public static async Task<IReadOnlyList<HouseholdLineageEntry>?> GetLineageAsync(
        GatewaySession session,
        string claimId,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(claimId)) return null;
        try
        {
            var resp = await session.SendAsync(
                HttpMethod.Get,
                $"{BaseRoute}/claims/lineage",
                [new("id", claimId.Trim())],
                null,
                TimeSpan.FromSeconds(15),
                ct: ct);
            if (resp.Status == 404) return [];
            if (resp.Status is 405 or 501) return null;
            if (resp.Status is < 200 or >= 300) return null;
            return ParseLineage(J.Parse(resp.Body));
        }
        catch (OperationCanceledException) { throw; }
        catch { return null; }
    }

    public static async Task<IReadOnlyList<SelfImprovementProposal>?> GetPendingAsync(
        GatewaySession session,
        bool full = true,
        CancellationToken ct = default)
    {
        try
        {
            var resp = await session.SendAsync(
                HttpMethod.Get,
                $"{BaseRoute}/pending",
                [new("full", full ? "1" : "0")],
                null,
                TimeSpan.FromSeconds(12),
                ct: ct);
            if (resp.Status is 404 or 405 or 501) return null;
            if (resp.Status is < 200 or >= 300) return null;
            return ParsePending(J.Parse(resp.Body));
        }
        catch (OperationCanceledException) { throw; }
        catch { return null; }
    }

    public static async Task<IReadOnlyList<HouseholdBriefTriage>?> GetBriefsAsync(
        GatewaySession session,
        CancellationToken ct = default)
    {
        try
        {
            var resp = await session.SendAsync(HttpMethod.Get, $"{BaseRoute}/briefs", timeout: TimeSpan.FromSeconds(12), ct: ct);
            if (resp.Status is 404 or 405 or 501) return null;
            if (resp.Status is < 200 or >= 300) return null;
            return ParseBriefs(J.Parse(resp.Body));
        }
        catch (OperationCanceledException) { throw; }
        catch { return null; }
    }

    public static async Task<HouseholdWriteResult> ApplyPendingAsync(
        GatewaySession session,
        string id,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(id))
            return new HouseholdWriteResult(false, false, false, false, "Proposal id is missing.");
        try
        {
            var route = $"{BaseRoute}/pending/{Uri.EscapeDataString(id.Trim())}/apply";
            var resp = await session.SendAsync(HttpMethod.Post, route, null, new JsonObject(), TimeSpan.FromSeconds(25), ct: ct);
            return ParsePendingApplyResponse(resp.Status, resp.Body);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return new HouseholdWriteResult(false, false, false, false, $"Couldn't reach the household plugin: {ex.Message}");
        }
    }

    public static async Task<HouseholdWriteResult> DiscardPendingAsync(
        GatewaySession session,
        string id,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(id))
            return new HouseholdWriteResult(false, false, false, false, "Proposal id is missing.");
        try
        {
            var route = $"{BaseRoute}/pending/{Uri.EscapeDataString(id.Trim())}/discard";
            var resp = await session.SendAsync(HttpMethod.Post, route, null, new JsonObject(), TimeSpan.FromSeconds(15), ct: ct);
            return ParsePendingDiscardResponse(resp.Status, resp.Body);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return new HouseholdWriteResult(false, false, false, false, $"Couldn't reach the household plugin: {ex.Message}");
        }
    }

    public static async Task<HouseholdWriteResult> MarkBriefAsync(
        GatewaySession session,
        string briefId,
        string verdict,
        bool flagged,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(briefId))
            return new HouseholdWriteResult(false, false, false, false, "Brief id is missing.");
        try
        {
            var body = new JsonObject
            {
                ["brief_id"] = briefId.Trim(),
                ["verdict"] = verdict?.Trim() ?? "",
                ["flagged"] = flagged,
            };
            var resp = await session.SendAsync(HttpMethod.Post, $"{BaseRoute}/briefs/mark", null, body, TimeSpan.FromSeconds(12), ct: ct);
            return ParseBriefMarkResponse(resp.Status, resp.Body);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return new HouseholdWriteResult(false, false, false, false, $"Couldn't reach the household plugin: {ex.Message}");
        }
    }

    // ------------------------------------------------------------------ Pure parsers (unit-tested)

    public static HouseholdStatus? ParseStatus(JsonNode? node)
    {
        if (node is not JsonObject obj) return null;
        var caps = obj.Obj("caps");
        var counts = obj.Obj("counts");
        return new HouseholdStatus(
            Ok: obj.Bool("ok") ?? true,
            Plugin: obj.Str("plugin") ?? "limen-household",
            Version: obj.Str("version") ?? "",
            MemoryCap: ParseCap(caps?.Obj("memory")),
            UserCap: ParseCap(caps?.Obj("user")),
            LiveClaimsCount: (int)(counts?.Int("live_claims") ?? 0),
            StagedCount: (int)(counts?.Int("staged") ?? 0),
            BriefsTriagedCount: (int)(counts?.Int("briefs_triaged") ?? 0),
            WriteEnabled: obj.Bool("write_enabled") ?? false);
    }

    private static HouseholdCap? ParseCap(JsonObject? obj)
    {
        if (obj == null) return null;
        var limit = (int)(obj.Int("limit") ?? 0);
        var used = (int)(obj.Int("used") ?? 0);
        return limit > 0 ? new HouseholdCap(limit, used) : null;
    }

    public static IReadOnlyList<HouseholdClaimCard> ParseClaims(JsonNode? node)
    {
        var arr = node as JsonArray ?? node?.Arr("cards") ?? node?.Arr("claims") ?? node?.Arr("items");
        if (arr == null) return [];

        var list = new List<HouseholdClaimCard>(arr.Count);
        foreach (var item in arr)
        {
            if (item is not JsonObject obj) continue;
            var text = obj.Str("text") ?? "";
            var chain = new List<string>();
            if (obj.Arr("supersedes_chain") is { } chainArr)
            {
                foreach (var c in chainArr)
                {
                    if (c is JsonValue v && v.TryGetValue(out string? s) && !string.IsNullOrWhiteSpace(s))
                        chain.Add(s.Trim());
                }
            }
            list.Add(new HouseholdClaimCard(
                Index: (int)(obj.Int("index") ?? (list.Count + 1)),
                Target: (obj.Str("target") ?? "memory").Trim().ToLowerInvariant(),
                Chars: (int)(obj.Int("chars") ?? text.Length),
                ClaimId: obj.Str("claim_id")?.Trim() ?? "",
                SupersedesChain: chain,
                Protected: obj.Bool("protected") ?? false,
                Text: text));
        }
        return list;
    }

    public static IReadOnlyList<HouseholdLineageEntry> ParseLineage(JsonNode? node)
    {
        var arr = node as JsonArray ?? node?.Arr("lineage") ?? node?.Arr("chain") ?? node?.Arr("items");
        if (arr == null) return [];

        var list = new List<HouseholdLineageEntry>(arr.Count);
        foreach (var item in arr)
        {
            if (item is not JsonObject obj) continue;
            var id = obj.Str("id")?.Trim() ?? obj.Str("claim_id")?.Trim() ?? "";
            if (id.Length == 0) continue;
            list.Add(new HouseholdLineageEntry(
                Id: id,
                Timestamp: obj.Str("timestamp") ?? obj.Str("at"),
                Action: obj.Str("action"),
                Supersedes: obj.Str("supersedes"),
                Content: obj.Str("content") ?? obj.Str("text"),
                Note: obj.Str("note")));
        }
        return list;
    }

    public static IReadOnlyList<SelfImprovementProposal> ParsePending(JsonNode? node)
    {
        var arr = node as JsonArray ?? node?.Arr("pending") ?? node?.Arr("items") ?? node?.Arr("proposals");
        if (arr == null) return [];

        var list = new List<SelfImprovementProposal>(arr.Count);
        foreach (var item in arr)
        {
            if (item is not JsonObject obj) continue;
            // If `full=1` included `payload`, feed the combined object into SelfImprovementProposal.ParseJsonNode
            // while preserving plugin-specific fields (`staged_at`, `targets`, `summary`, `protected_hint`).
            var cloned = (JsonObject)obj.DeepClone();
            if (cloned["created_at"] == null && cloned["staged_at"] != null)
                cloned["created_at"] = cloned["staged_at"]!.DeepClone();
            if (cloned["target"] == null && cloned["targets"] is JsonArray tArr && tArr.Count > 0)
                cloned["target"] = string.Join(", ", tArr.Select(x => x?.GetValue<string>()).Where(s => !string.IsNullOrWhiteSpace(s)));
            if (cloned["title"] == null && cloned["summary"] != null)
                cloned["title"] = cloned["summary"]!.DeepClone();
            if (cloned["reason"] == null && obj.Bool("protected_hint") == true)
                cloned["reason"] = "Contains protected material (server stoplist hint).";

            if (SelfImprovementProposal.ParseJsonNode(cloned) is { } parsed)
                list.Add(parsed);
        }
        return list;
    }

    public static IReadOnlyList<HouseholdBriefTriage> ParseBriefs(JsonNode? node)
    {
        var arr = node as JsonArray ?? node?.Arr("briefs") ?? node?.Arr("items");
        if (arr == null) return [];

        var list = new List<HouseholdBriefTriage>(arr.Count);
        foreach (var item in arr)
        {
            if (ParseBriefRow(item) is { } row)
                list.Add(row);
        }
        return list;
    }

    public static HouseholdBriefTriage? ParseBriefRow(JsonNode? node)
    {
        if (node is not JsonObject obj) return null;
        var id = obj.Str("brief_id")?.Trim() ?? obj.Str("id")?.Trim() ?? "";
        if (id.Length == 0) return null;
        return new HouseholdBriefTriage(
            BriefId: id,
            Path: obj.Str("path"),
            ReviewedAt: obj.Str("reviewed_at"),
            Verdict: obj.Str("verdict"),
            Flagged: obj.Bool("flagged") ?? false);
    }

    public static HouseholdWriteResult ParsePendingApplyResponse(int statusCode, string? body)
    {
        var parsed = TryParseObj(body);
        var errorCode = parsed?.Str("error");

        if (statusCode is 404 or 405 or 501)
        {
            if (string.Equals(errorCode, "pending_not_found", StringComparison.OrdinalIgnoreCase))
                return new HouseholdWriteResult(false, false, false, false, "Proposal was not found (it may have already been applied or discarded).");
            return new HouseholdWriteResult(false, false, false, true, "Household plugin endpoint unavailable.");
        }

        if (statusCode == 409)
        {
            if (string.Equals(errorCode, "write_disabled", StringComparison.OrdinalIgnoreCase))
            {
                return new HouseholdWriteResult(
                    Succeeded: false,
                    WriteDisabled: true,
                    PreflightFailed: false,
                    EndpointUnavailable: false,
                    Message: "Claims writes are currently locked on the server (write_disabled). Direct .md writes are blocked so hourly drift-remedy cannot revert changes.");
            }
            if (string.Equals(errorCode, "preflight_failed", StringComparison.OrdinalIgnoreCase))
            {
                var reason = parsed?.Str("reason") ?? "Projection does not match claims ledger.";
                return new HouseholdWriteResult(
                    Succeeded: false,
                    WriteDisabled: false,
                    PreflightFailed: true,
                    EndpointUnavailable: false,
                    Message: $"Drift preflight refused apply: {reason}",
                    Detail: reason);
            }
            return new HouseholdWriteResult(false, false, false, false, $"Server refused apply (HTTP 409): {errorCode ?? body}");
        }

        if (statusCode is >= 200 and < 300)
        {
            var opsCount = parsed?.Arr("applied_ops")?.Count ?? 0;
            var publish = parsed?.Str("publish") ?? "ok";
            var verify = parsed?.Str("verify") ?? "clean";
            var backups = parsed?.Str("backups");
            var msg = opsCount > 0
                ? $"Applied {opsCount} claim op{(opsCount == 1 ? "" : "s")} · publish: {publish} · verify: {verify}."
                : $"Proposal applied via claims ledger · publish: {publish} · verify: {verify}.";
            return new HouseholdWriteResult(true, false, false, false, msg, Detail: backups);
        }

        return new HouseholdWriteResult(false, false, false, false, $"Household plugin returned HTTP {statusCode}: {errorCode ?? "apply failed"}");
    }

    public static HouseholdWriteResult ParsePendingDiscardResponse(int statusCode, string? body)
    {
        var parsed = TryParseObj(body);
        var errorCode = parsed?.Str("error");

        if (statusCode == 404 && string.Equals(errorCode, "pending_not_found", StringComparison.OrdinalIgnoreCase))
            return new HouseholdWriteResult(false, false, false, false, "Proposal was not found (already applied or discarded).");

        if (statusCode is 404 or 405 or 501)
            return new HouseholdWriteResult(false, false, false, true, "Household plugin endpoint unavailable.");

        if (statusCode == 409 && string.Equals(errorCode, "write_disabled", StringComparison.OrdinalIgnoreCase))
        {
            return new HouseholdWriteResult(
                Succeeded: false,
                WriteDisabled: true,
                PreflightFailed: false,
                EndpointUnavailable: false,
                Message: "Claims writes are currently locked on the server (write_disabled). Discard will work once Limen enables writes.");
        }

        if (statusCode is >= 200 and < 300)
        {
            var rejectedPath = parsed?.Str("path");
            var msg = !string.IsNullOrWhiteSpace(rejectedPath)
                ? $"Proposal discarded to {rejectedPath} (recoverable)."
                : "Proposal moved to rejected/ (recoverable).";
            return new HouseholdWriteResult(true, false, false, false, msg, Detail: rejectedPath);
        }

        return new HouseholdWriteResult(false, false, false, false, $"Household plugin returned HTTP {statusCode}: {errorCode ?? "discard failed"}");
    }

    public static HouseholdWriteResult ParseBriefMarkResponse(int statusCode, string? body)
    {
        var parsed = TryParseObj(body);
        var errorCode = parsed?.Str("error");

        if (statusCode is 404 or 405 or 501)
            return new HouseholdWriteResult(false, false, false, true, "Household briefs endpoint unavailable.");

        if (statusCode == 409 && string.Equals(errorCode, "write_disabled", StringComparison.OrdinalIgnoreCase))
        {
            return new HouseholdWriteResult(
                Succeeded: false,
                WriteDisabled: true,
                PreflightFailed: false,
                EndpointUnavailable: false,
                Message: "Brief triage writes are locked on the server (write_disabled).");
        }

        if (statusCode is >= 200 and < 300)
        {
            var row = ParseBriefRow(parsed);
            return new HouseholdWriteResult(true, false, false, false, "Brief triage saved.", BriefRow: row);
        }

        return new HouseholdWriteResult(false, false, false, false, $"Brief triage mark failed (HTTP {statusCode}): {errorCode ?? "unknown error"}");
    }

    private static JsonObject? TryParseObj(string? body)
    {
        if (string.IsNullOrWhiteSpace(body)) return null;
        try { return JsonNode.Parse(body) as JsonObject; }
        catch (JsonException) { return null; }
    }
}

/// Pure helpers for rendering long supersedes chains safely (e.g. card #1's ~756-claim history)
/// and matching server brief triage records onto local `BriefEntry` rows.
public static class HouseholdViewHelpers
{
    public const int DefaultLineagePageSize = 15;

    public static string FormatChainBadge(int priorCount) =>
        priorCount <= 0 ? ""
            : priorCount == 1 ? "1 prior claim"
            : $"{priorCount:N0} prior claims";

    /// Slices an oldest→newest lineage array into newest-first display window so 750+ claim chains never freeze UI.
    public static (IReadOnlyList<HouseholdLineageEntry> Visible, int HiddenOlderCount, HouseholdLineageEntry? Oldest)
        SliceLineageNewestFirst(IReadOnlyList<HouseholdLineageEntry> oldestToNewest, int takeNewest = DefaultLineagePageSize)
    {
        if (oldestToNewest.Count == 0) return ([], 0, null);
        var limit = Math.Max(1, takeNewest);
        var newestFirst = oldestToNewest.Reverse().Take(limit).ToList();
        var hidden = Math.Max(0, oldestToNewest.Count - newestFirst.Count);
        var oldest = hidden > 0 ? oldestToNewest[0] : null;
        return (newestFirst, hidden, oldest);
    }

    public static string CanonicalBriefId(BriefEntry entry)
    {
        if (!string.IsNullOrWhiteSpace(entry.DocumentPath))
        {
            var fileName = Path.GetFileNameWithoutExtension(entry.DocumentPath.Trim());
            if (!string.IsNullOrWhiteSpace(fileName)) return fileName;
        }
        return entry.Id;
    }

    public static HouseholdBriefTriage? MatchBrief(BriefEntry entry, IReadOnlyList<HouseholdBriefTriage> triages)
    {
        if (triages.Count == 0) return null;
        var canonical = CanonicalBriefId(entry);
        var docPath = entry.DocumentPath?.Replace('\\', '/').Trim();

        foreach (var t in triages)
        {
            if (string.Equals(t.BriefId, entry.Id, StringComparison.OrdinalIgnoreCase)
                || string.Equals(t.BriefId, canonical, StringComparison.OrdinalIgnoreCase))
                return t;

            if (!string.IsNullOrWhiteSpace(docPath) && !string.IsNullOrWhiteSpace(t.Path))
            {
                var tNorm = t.Path.Replace('\\', '/').Trim();
                if (string.Equals(tNorm, docPath, StringComparison.OrdinalIgnoreCase)
                    || docPath.EndsWith("/" + tNorm.TrimStart('/'), StringComparison.OrdinalIgnoreCase)
                    || tNorm.EndsWith("/" + Path.GetFileName(docPath), StringComparison.OrdinalIgnoreCase))
                    return t;
            }
        }
        return null;
    }

    public static string FormatTimestampShort(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        if (DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var dto))
            return dto.ToLocalTime().ToString("MMM d, h:mm tt", CultureInfo.CurrentCulture);
        return raw.Trim();
    }
}
