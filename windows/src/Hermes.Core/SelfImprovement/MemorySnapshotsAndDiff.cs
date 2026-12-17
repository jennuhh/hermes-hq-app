using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.BotPages;
using Hermes.Core.Net;

namespace Hermes.Core.SelfImprovement;

public sealed record MemoryFileDelta(
    string FileName,
    string GatewayPath,
    string BeforeContent,
    string AfterContent);

public sealed record MemorySnapshot(
    string Id,
    string FileName,
    string GatewayPath,
    string Profile,
    string Reason,
    string BeforeContent,
    string AfterContent,
    DateTimeOffset CreatedAt);

public enum MemoryDiffKind
{
    Unchanged,
    Removed,
    Added,
}

public sealed record MemoryDiffLine(MemoryDiffKind Kind, string Text);

/// Line-level LCS diff with optional context collapsing for memory and SOUL.md previews.
public static class MemoryTextDiff
{
    private const int MaxLcsLines = 450;

    public static IReadOnlyList<MemoryDiffLine> ComputeLines(string? before, string? after, int contextLines = 2)
    {
        var a = SplitLines(before);
        var b = SplitLines(after);

        if (a.Length == 0 && b.Length == 0) return [];

        List<MemoryDiffLine> raw;
        if (a.Length * b.Length <= MaxLcsLines * MaxLcsLines)
        {
            raw = ComputeLcsDiff(a, b);
        }
        else
        {
            raw = ComputePrefixSuffixDiff(a, b);
        }

        if (contextLines < 0) return raw;
        return CollapseContext(raw, contextLines);
    }

    private static List<MemoryDiffLine> ComputeLcsDiff(string[] a, string[] b)
    {
        int n = a.Length, m = b.Length;
        var dp = new int[n + 1, m + 1];
        for (var i = n - 1; i >= 0; i--)
        {
            for (var j = m - 1; j >= 0; j--)
            {
                dp[i, j] = string.Equals(a[i], b[j], StringComparison.Ordinal)
                    ? dp[i + 1, j + 1] + 1
                    : Math.Max(dp[i + 1, j], dp[i, j + 1]);
            }
        }

        var result = new List<MemoryDiffLine>(n + m);
        int x = 0, y = 0;
        while (x < n && y < m)
        {
            if (string.Equals(a[x], b[y], StringComparison.Ordinal))
            {
                result.Add(new MemoryDiffLine(MemoryDiffKind.Unchanged, a[x]));
                x++;
                y++;
            }
            else if (dp[x + 1, y] >= dp[x, y + 1])
            {
                result.Add(new MemoryDiffLine(MemoryDiffKind.Removed, a[x]));
                x++;
            }
            else
            {
                result.Add(new MemoryDiffLine(MemoryDiffKind.Added, b[y]));
                y++;
            }
        }
        while (x < n) result.Add(new MemoryDiffLine(MemoryDiffKind.Removed, a[x++]));
        while (y < m) result.Add(new MemoryDiffLine(MemoryDiffKind.Added, b[y++]));
        return result;
    }

    private static List<MemoryDiffLine> ComputePrefixSuffixDiff(string[] a, string[] b)
    {
        var prefix = 0;
        var minLen = Math.Min(a.Length, b.Length);
        while (prefix < minLen && string.Equals(a[prefix], b[prefix], StringComparison.Ordinal))
            prefix++;

        var suffix = 0;
        while (suffix < minLen - prefix
            && string.Equals(a[a.Length - 1 - suffix], b[b.Length - 1 - suffix], StringComparison.Ordinal))
            suffix++;

        var result = new List<MemoryDiffLine>(a.Length + b.Length);
        for (var i = 0; i < prefix; i++)
            result.Add(new MemoryDiffLine(MemoryDiffKind.Unchanged, a[i]));
        for (var i = prefix; i < a.Length - suffix; i++)
            result.Add(new MemoryDiffLine(MemoryDiffKind.Removed, a[i]));
        for (var i = prefix; i < b.Length - suffix; i++)
            result.Add(new MemoryDiffLine(MemoryDiffKind.Added, b[i]));
        for (var i = a.Length - suffix; i < a.Length; i++)
            result.Add(new MemoryDiffLine(MemoryDiffKind.Unchanged, a[i]));
        return result;
    }

    private static List<MemoryDiffLine> CollapseContext(List<MemoryDiffLine> raw, int context)
    {
        var keep = new bool[raw.Count];
        var anyChange = false;
        for (var i = 0; i < raw.Count; i++)
        {
            if (raw[i].Kind == MemoryDiffKind.Unchanged) continue;
            anyChange = true;
            var start = Math.Max(0, i - context);
            var end = Math.Min(raw.Count - 1, i + context);
            for (var k = start; k <= end; k++) keep[k] = true;
        }
        if (!anyChange) return [];

        var collapsed = new List<MemoryDiffLine>();
        var skipped = false;
        for (var i = 0; i < raw.Count; i++)
        {
            if (keep[i])
            {
                if (skipped && collapsed.Count > 0)
                    collapsed.Add(new MemoryDiffLine(MemoryDiffKind.Unchanged, "…"));
                skipped = false;
                collapsed.Add(raw[i]);
            }
            else
            {
                skipped = true;
            }
        }
        return collapsed;
    }

    private static string[] SplitLines(string? text)
    {
        if (string.IsNullOrEmpty(text)) return [];
        var norm = text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        return norm.Split('\n');
    }
}

/// File-backed local snapshot store for USER.md, MEMORY.md, and SOUL.md edits and approvals.
public sealed class MemorySnapshotStore
{
    public const int MaxSnapshots = 80;
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true };

    private readonly string _path;
    private readonly object _gate = new();
    private List<MemorySnapshot>? _cache;

    public MemorySnapshotStore(string filePath)
    {
        _path = filePath;
    }

    public IReadOnlyList<MemorySnapshot> List()
    {
        lock (_gate)
        {
            EnsureLoadedLocked();
            return [.. _cache!];
        }
    }

    public MemorySnapshot Record(
        string fileName,
        string gatewayPath,
        string profile,
        string reason,
        string beforeContent,
        string afterContent,
        DateTimeOffset? at = null)
    {
        var snap = new MemorySnapshot(
            Id: Guid.NewGuid().ToString("N")[..10],
            FileName: fileName,
            GatewayPath: gatewayPath,
            Profile: string.IsNullOrWhiteSpace(profile) ? "default" : profile.Trim(),
            Reason: reason,
            BeforeContent: beforeContent,
            AfterContent: afterContent,
            CreatedAt: at ?? DateTimeOffset.UtcNow);

        lock (_gate)
        {
            EnsureLoadedLocked();
            _cache!.Insert(0, snap);
            if (_cache.Count > MaxSnapshots)
                _cache.RemoveRange(MaxSnapshots, _cache.Count - MaxSnapshots);
            SaveLocked();
        }
        return snap;
    }

    public bool Delete(string id)
    {
        lock (_gate)
        {
            EnsureLoadedLocked();
            var removed = _cache!.RemoveAll(s => string.Equals(s.Id, id, StringComparison.Ordinal)) > 0;
            if (removed) SaveLocked();
            return removed;
        }
    }

    private void EnsureLoadedLocked()
    {
        if (_cache != null) return;
        try
        {
            if (File.Exists(_path))
            {
                var json = File.ReadAllText(_path);
                _cache = JsonSerializer.Deserialize<List<MemorySnapshot>>(json) ?? [];
                return;
            }
        }
        catch { }
        _cache = [];
    }

    private void SaveLocked()
    {
        try
        {
            var dir = Path.GetDirectoryName(_path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = _path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(_cache, JsonOpts));
            File.Move(tmp, _path, overwrite: true);
        }
        catch { }
    }
}

/// Pure helpers for inline Edit-Before-Approve on staged self-improvement proposals.
public static class SelfImprovementProposalEditor
{
    public sealed record EditableProposalText(string Text, bool IsRawJson, string Hint);

    public static EditableProposalText GetEditableText(SelfImprovementProposal proposal)
    {
        try
        {
            if (JsonNode.Parse(proposal.RawJson) is JsonObject root)
            {
                var payload = root.Obj("payload");
                if (payload?.Arr("operations") is { } ops)
                {
                    if (ops.Count == 1 && ops[0] is JsonObject singleOp)
                    {
                        var opAction = singleOp.Str("action")?.Trim() ?? "";
                        if (!opAction.Equals("remove", StringComparison.OrdinalIgnoreCase)
                            && !opAction.Equals("delete", StringComparison.OrdinalIgnoreCase))
                        {
                            var text = singleOp.Str("content") ?? singleOp.Str("new_content") ?? proposal.Content;
                            return new EditableProposalText(text, IsRawJson: false, Hint: "Editing proposed text for this entry.");
                        }
                    }
                    return new EditableProposalText(
                        root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }),
                        IsRawJson: true,
                        Hint: "Editing raw proposal JSON.");
                }

                var targetObj = payload ?? root;
                var action = targetObj.Str("action")?.Trim() ?? proposal.Action;
                if (!action.Equals("remove", StringComparison.OrdinalIgnoreCase)
                    && !action.Equals("delete", StringComparison.OrdinalIgnoreCase)
                    && TryFindContentKey(targetObj, out var key))
                {
                    return new EditableProposalText(
                        targetObj.Str(key) ?? proposal.Content,
                        IsRawJson: false,
                        Hint: "Editing proposed text.");
                }
            }
        }
        catch (JsonException) { }

        return new EditableProposalText(proposal.RawJson, IsRawJson: true, Hint: "Editing raw proposal JSON.");
    }

    public static (SelfImprovementProposal? Proposal, string? Error) WithEditedText(
        SelfImprovementProposal original,
        string editedText,
        bool isRawJson)
    {
        if (isRawJson)
        {
            try
            {
                var parsed = JsonNode.Parse(editedText);
                if (parsed is not JsonObject obj)
                    return (null, "Edited JSON must be a JSON object.");
                var formatted = obj.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
                var rebuilt = SelfImprovementProposal.Parse(original.FilePath ?? "", original.FileName, formatted);
                return (rebuilt with
                {
                    Id = original.Id,
                    FilePath = original.FilePath,
                    FileName = original.FileName,
                    Profile = original.Profile ?? rebuilt.Profile,
                    SourceSessionId = original.SourceSessionId ?? rebuilt.SourceSessionId,
                }, null);
            }
            catch (JsonException ex)
            {
                return (null, $"Invalid JSON: {ex.Message}");
            }
        }

        if (string.IsNullOrWhiteSpace(editedText))
            return (null, "Proposed text can't be empty.");

        try
        {
            if (JsonNode.Parse(original.RawJson) is not JsonObject root)
                return (null, "Original proposal JSON couldn't be edited.");

            var payload = root.Obj("payload");
            if (payload?.Arr("operations") is { Count: 1 } ops && ops[0] is JsonObject singleOp)
            {
                var key = singleOp.ContainsKey("content") ? "content"
                    : singleOp.ContainsKey("new_content") ? "new_content"
                    : "content";
                singleOp[key] = editedText;
            }
            else
            {
                var targetObj = payload ?? root;
                var key = TryFindContentKey(targetObj, out var found) ? found : "content";
                targetObj[key] = editedText;
            }

            var updatedJson = root.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
            var updated = SelfImprovementProposal.Parse(original.FilePath ?? "", original.FileName, updatedJson);
            return (updated with
            {
                Id = original.Id,
                FilePath = original.FilePath,
                FileName = original.FileName,
                Profile = original.Profile ?? updated.Profile,
                SourceSessionId = original.SourceSessionId ?? updated.SourceSessionId,
            }, null);
        }
        catch (JsonException ex)
        {
            return (null, $"Couldn't update proposal JSON: {ex.Message}");
        }
    }

    private static bool TryFindContentKey(JsonObject obj, out string key)
    {
        foreach (var candidate in new[] { "content", "proposed", "new_content", "entry", "text", "value" })
        {
            if (obj.ContainsKey(candidate))
            {
                key = candidate;
                return true;
            }
        }
        key = "content";
        return false;
    }
}

public sealed record LiveMemoryDocument(
    string Profile,
    string FileName,
    string GatewayPath,
    string Content,
    int? CharLimit,
    bool Exists);

public sealed record LiveMemoryLoadResult(
    IReadOnlyList<ProfileRow> Profiles,
    string ActiveProfile,
    string? HermesHome,
    LiveMemoryDocument? UserDoc,
    LiveMemoryDocument? MemoryDoc,
    LiveMemoryDocument? SoulDoc,
    string? Error);

/// Reads and writes live USER.md, MEMORY.md, and SOUL.md files and memory budgets on the gateway.
public static class LiveMemoryWire
{
    public const int DefaultUserCharLimit = 1375;
    public const int DefaultMemoryCharLimit = 2200;

    public static async Task<LiveMemoryLoadResult> LoadAsync(
        GatewaySession session,
        string? requestedProfile = null,
        string? hermesHomeHint = null,
        CancellationToken ct = default)
    {
        IReadOnlyList<ProfileRow> profiles = [];
        try
        {
            var resp = await session.SendAsync(HttpMethod.Get, "/api/profiles", timeout: TimeSpan.FromSeconds(10), ct: ct);
            if (resp.Status is >= 200 and < 300)
                profiles = ProfileRow.Rows(J.Parse(resp.Body));
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        ProfileRow? selectedRow = null;
        if (!string.IsNullOrWhiteSpace(requestedProfile))
            selectedRow = profiles.FirstOrDefault(p => string.Equals(p.Name, requestedProfile.Trim(), StringComparison.OrdinalIgnoreCase));
        selectedRow ??= profiles.FirstOrDefault(p => p.IsDefault) ?? profiles.FirstOrDefault();

        var activeProfile = selectedRow?.Name
            ?? (!string.IsNullOrWhiteSpace(requestedProfile) ? requestedProfile.Trim() : "default");

        var hermesHome = !string.IsNullOrWhiteSpace(selectedRow?.Path) ? selectedRow.Path.TrimEnd('/', '\\')
            : !string.IsNullOrWhiteSpace(hermesHomeHint) ? hermesHomeHint.TrimEnd('/', '\\')
            : await ResolveHomeAsync(session, ct);

        var (userLimit, memoryLimit) = await ReadMemoryLimitsAsync(session, activeProfile, ct);

        if (string.IsNullOrWhiteSpace(hermesHome))
        {
            // Still try SOUL.md via profile endpoint even if filesystem home couldn't be resolved.
            var soulOnly = await ReadSoulAsync(session, activeProfile, null, ct);
            return new LiveMemoryLoadResult(
                profiles,
                activeProfile,
                null,
                null,
                null,
                soulOnly,
                "Couldn't determine the gateway's Hermes home folder to read USER.md and MEMORY.md.");
        }

        var userPath = MemoryProposalApplier.CombineMemoryPath(hermesHome, "USER.md");
        var memoryPath = MemoryProposalApplier.CombineMemoryPath(hermesHome, "MEMORY.md");
        var sep = hermesHome.Length >= 3 && char.IsLetter(hermesHome[0]) && hermesHome[1] == ':' && hermesHome[2] == '\\' && !hermesHome.Contains('/')
            ? '\\' : '/';
        var soulPath = $"{hermesHome}{sep}SOUL.md";

        var userTask = ReadMemoryFileAsync(session, activeProfile, "USER.md", userPath, userLimit, ct);
        var memoryTask = ReadMemoryFileAsync(session, activeProfile, "MEMORY.md", memoryPath, memoryLimit, ct);
        var soulTask = ReadSoulAsync(session, activeProfile, soulPath, ct);

        await Task.WhenAll(userTask, memoryTask, soulTask);

        var (userDoc, userErr) = userTask.Result;
        var (memoryDoc, memoryErr) = memoryTask.Result;
        var soulDoc = soulTask.Result;

        var err = userErr ?? memoryErr;
        return new LiveMemoryLoadResult(profiles, activeProfile, hermesHome, userDoc, memoryDoc, soulDoc, err);
    }

    public static async Task<(bool Ok, string Message)> SaveAsync(
        GatewaySession session,
        LiveMemoryDocument doc,
        string newContent,
        CancellationToken ct = default)
    {
        if (string.Equals(doc.FileName, "SOUL.md", StringComparison.OrdinalIgnoreCase))
        {
            // Prefer the gateway's dedicated PUT /api/profiles/{name}/soul endpoint when available.
            try
            {
                var route = $"/api/profiles/{Uri.EscapeDataString(doc.Profile)}/soul";
                var resp = await session.SendAsync(
                    HttpMethod.Put,
                    route,
                    null,
                    new JsonObject { ["content"] = newContent },
                    TimeSpan.FromSeconds(30),
                    ct: ct);
                if (resp.Status is >= 200 and < 300)
                    return (true, "Saved SOUL.md.");
                if (resp.Status is not (404 or 405 or 501))
                    return (false, $"Couldn't save SOUL.md: {ExtractDetail(resp.Body, resp.Status)}");
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex) when (ex is GatewayException or HttpRequestException)
            {
                if (string.IsNullOrWhiteSpace(doc.GatewayPath))
                    return (false, $"Couldn't reach the gateway to save SOUL.md: {ex.Message}");
            }
        }

        if (string.IsNullOrWhiteSpace(doc.GatewayPath))
            return (false, $"Missing gateway file path for {doc.FileName}.");

        var (ok, _, err) = await SelfImprovementWire.WriteFileTextDirectAsync(session, doc.GatewayPath, newContent, ct);
        return ok
            ? (true, $"Saved {doc.FileName}.")
            : (false, $"Couldn't save {doc.FileName}: {err}");
    }

    private static async Task<(LiveMemoryDocument? Doc, string? Error)> ReadMemoryFileAsync(
        GatewaySession session,
        string profile,
        string fileName,
        string path,
        int charLimit,
        CancellationToken ct)
    {
        try
        {
            var resp = await session.SendAsync(HttpMethod.Get, "/api/fs/read-text", [new("path", path)], null, TimeSpan.FromSeconds(12), ct: ct);
            if (resp.Status == 404)
                return (new LiveMemoryDocument(profile, fileName, path, "", charLimit, Exists: false), null);
            if (resp.Status is >= 200 and < 300)
            {
                var parsed = J.Parse(resp.Body);
                if (parsed.Str("error") is { Length: > 0 } err)
                {
                    if (IsMissing(err))
                        return (new LiveMemoryDocument(profile, fileName, path, "", charLimit, Exists: false), null);
                    return (null, $"Couldn't read {fileName}: {err}");
                }
                if (parsed.Bool("truncated") == true)
                {
                    var dl = await session.SendAsync(HttpMethod.Get, "/api/fs/download", [new("path", path)], null, TimeSpan.FromSeconds(20), ct: ct);
                    if (dl.Status is >= 200 and < 300)
                        return (new LiveMemoryDocument(profile, fileName, path, dl.Body, charLimit, Exists: true), null);
                    return (null, $"Couldn't download {fileName}: {ExtractDetail(dl.Body, dl.Status)}");
                }
                return (new LiveMemoryDocument(profile, fileName, path, parsed.Str("text") ?? "", charLimit, Exists: true), null);
            }
            var detail = ExtractDetail(resp.Body, resp.Status);
            if (IsMissing(detail))
                return (new LiveMemoryDocument(profile, fileName, path, "", charLimit, Exists: false), null);
            return (null, $"Couldn't read {fileName}: {detail}");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) when (ex is GatewayException or HttpRequestException)
        {
            return (null, $"Couldn't reach the gateway to read {fileName}.");
        }
    }

    private static async Task<LiveMemoryDocument?> ReadSoulAsync(
        GatewaySession session,
        string profile,
        string? fallbackPath,
        CancellationToken ct)
    {
        try
        {
            var route = $"/api/profiles/{Uri.EscapeDataString(profile)}/soul";
            var resp = await session.SendAsync(HttpMethod.Get, route, timeout: TimeSpan.FromSeconds(12), ct: ct);
            if (resp.Status is >= 200 and < 300)
            {
                var soul = SoulDocument.From(J.Parse(resp.Body));
                return new LiveMemoryDocument(profile, "SOUL.md", fallbackPath ?? "", soul.Content, CharLimit: null, soul.Exists);
            }
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        if (string.IsNullOrWhiteSpace(fallbackPath)) return null;
        var (doc, _) = await ReadMemoryFileAsync(session, profile, "SOUL.md", fallbackPath, 0, ct);
        return doc == null ? null : doc with { CharLimit = null };
    }

    private static async Task<(int UserLimit, int MemoryLimit)> ReadMemoryLimitsAsync(
        GatewaySession session,
        string profile,
        CancellationToken ct)
    {
        var userLimit = DefaultUserCharLimit;
        var memoryLimit = DefaultMemoryCharLimit;
        try
        {
            var query = string.IsNullOrWhiteSpace(profile) || profile == "default"
                ? null
                : new[] { new KeyValuePair<string, string>("profile", profile) };
            var resp = await session.SendAsync(HttpMethod.Get, "/api/config", query, null, TimeSpan.FromSeconds(8), ct: ct);
            if (resp.Status is >= 200 and < 300)
            {
                var root = J.Parse(resp.Body);
                var cfg = root.Obj("config") ?? (root as JsonObject);
                var mem = cfg?.Obj("memory");
                if (mem?.Int("user_char_limit") is { } ul and > 0) userLimit = (int)ul;
                if (mem?.Int("memory_char_limit") is { } ml and > 0) memoryLimit = (int)ml;
            }
        }
        catch (OperationCanceledException) { throw; }
        catch { }
        return (userLimit, memoryLimit);
    }

    private static async Task<string?> ResolveHomeAsync(GatewaySession session, CancellationToken ct)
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
            if (SelfImprovementWire.InferHomePendingPath(cwdResp.Str("cwd")) is { } pendingDir)
                return MemoryProposalApplier.DeriveHermesHome(pendingDir + "/x.json");
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        return null;
    }

    private static bool IsMissing(string text) =>
        text.Contains("ENOENT", StringComparison.OrdinalIgnoreCase)
        || text.Contains("not found", StringComparison.OrdinalIgnoreCase)
        || text.Contains("does not exist", StringComparison.OrdinalIgnoreCase)
        || text.Contains("No such file", StringComparison.OrdinalIgnoreCase);

    private static string ExtractDetail(string body, int status)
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
}
