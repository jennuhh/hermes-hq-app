using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Net;
using Hermes.Core.Rpc;

namespace Hermes.Core.Workspace;

/// [v1.0.0] One git worktree associated with a session (`SessionWorktree` in OpenRPC `session.worktrees`).
public sealed record SessionWorktree(string Path, string? Branch, string Repo, string? SubagentId, string? Goal)
{
    public static SessionWorktree? Read(JsonNode? node)
    {
        if (node is not JsonObject o) return null;
        var path = o.Text("path");
        var repo = o.Text("repo");
        if (string.IsNullOrEmpty(path) || string.IsNullOrEmpty(repo)) return null;
        return new SessionWorktree(path, o.Text("branch"), repo, o.Text("subagent_id"), o.Text("goal"));
    }
}

/// RPC wrapper for `session.worktrees` (returns empty cleanly on pre-v1.0.0 gateways returning `-32601`).
public sealed class SessionWorktreesApi(Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> call)
{
    public SessionWorktreesApi(RpcConnection rpc) : this((m, p, t, c) => rpc.RequestAsync(m, p, t, c)) { }

    public async Task<List<SessionWorktree>> FetchAsync(string sessionId, string? profile = null, CancellationToken ct = default)
    {
        var p = new JsonObject { ["session_id"] = sessionId };
        if (!string.IsNullOrWhiteSpace(profile)) p["profile"] = profile.Trim();
        try
        {
            var res = await call("session.worktrees", p, TimeSpan.FromSeconds(15), ct).ConfigureAwait(false);
            return [.. (res.Arr("worktrees") ?? []).Select(SessionWorktree.Read).OfType<SessionWorktree>()];
        }
        catch (GatewayException e) when (e.Code == "rpc" && e.RpcCode == -32601)
        {
            return [];
        }
    }
}

/// [v1.0.0] Lightweight file change metadata returned by `GET /api/fs/stat`.
public sealed record FsStatResult(string Path, long Size, string Stamp, double? MtimeMs)
{
    public static FsStatResult? Read(JsonNode? node)
    {
        if (node is not JsonObject o) return null;
        var path = o.Text("path");
        var stamp = o.Text("stamp");
        if (string.IsNullOrEmpty(path) || string.IsNullOrEmpty(stamp)) return null;
        return new FsStatResult(path, Math.Max(0, o.Int("size") ?? 0), stamp, o.Num("mtimeMs") ?? o.Num("mtime_ms"));
    }
}

/// [v1.0.0] Filesystem rename support advertised by `GET /api/status` (`fs_rename`, `fs_rename_pending`).
public sealed record FsRenameCapability(bool Supported, bool Pending)
{
    public static readonly FsRenameCapability Unsupported = new(false, false);

    public static FsRenameCapability Read(JsonNode? status) =>
        new(status.Bool("fs_rename") ?? false, status.Bool("fs_rename_pending") ?? false);
}

/// [v1.0.0] Downloadable `.tar.gz` profile archive returned by `POST /api/profiles/{name}/export/download`.
public sealed record ProfileExportArchive(string Filename, byte[] Data);

public static class ProfileExportApi
{
    public static async Task<ProfileExportArchive> DownloadAsync(GatewaySession session, string profileName,
        IReadOnlyList<string>? extraFiles = null, CancellationToken ct = default)
    {
        var payload = new JsonObject();
        if (extraFiles is { Count: > 0 })
            payload["extra_files"] = new JsonArray([.. extraFiles.Select(f => (JsonNode)JsonValue.Create(f)!)]);
        var bytes = Encoding.UTF8.GetBytes(payload.ToJsonString());
        var encoded = Uri.EscapeDataString(profileName);
        var answer = await session.SendBytesAsync(HttpMethod.Post, $"/api/profiles/{encoded}/export/download",
            null, bytes, "application/json", TimeSpan.FromMinutes(2), ct).ConfigureAwait(false);
        if (!answer.Ok)
            throw new GatewayException("http", $"The gateway answered {answer.Status}.", answer.Status, Encoding.UTF8.GetString(answer.Body));
        string? headerName = null;
        if (answer.Headers.TryGetValues("Content-Disposition", out var cdValues))
        {
            var rawCd = cdValues.FirstOrDefault();
            if (!string.IsNullOrWhiteSpace(rawCd)
                && System.Net.Http.Headers.ContentDispositionHeaderValue.TryParse(rawCd, out var cd))
            {
                headerName = cd.FileNameStar ?? cd.FileName?.Trim('"');
            }
        }
        var safeProfile = string.IsNullOrWhiteSpace(profileName) ? "profile" : profileName.Trim();
        var filename = string.IsNullOrWhiteSpace(headerName) ? $"{safeProfile}-export.tar.gz" : headerName;
        return new ProfileExportArchive(filename, answer.Body);
    }
}
