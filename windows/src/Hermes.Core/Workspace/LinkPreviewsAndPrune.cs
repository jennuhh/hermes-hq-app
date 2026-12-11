using System.Text.Json.Nodes;
using Hermes.Core.Net;
using Hermes.Core.Rpc;

namespace Hermes.Core.Workspace;

/// [v1.0.0] Live GitHub pull-request preview returned by `GET /api/git/github-pr`.
public sealed record GitHubPRPreview(
    string Owner,
    string Repo,
    int Number,
    string Title,
    string State,
    bool Draft,
    bool Merged,
    string? Url,
    string? Author,
    string? HeadBranch,
    string? BaseBranch,
    int? Additions,
    int? Deletions,
    int? ChangedFiles,
    string? ReviewDecision)
{
    public static GitHubPRPreview? Read(JsonNode? node, string fallbackOwner = "", string fallbackRepo = "", int fallbackNumber = 0)
    {
        if (node is not JsonObject o) return null;
        var number = o.Int("number") is { } n ? (int)n : fallbackNumber;
        var owner = o.Text("owner") ?? fallbackOwner;
        var repo = o.Text("repo") ?? fallbackRepo;
        var title = o.Text("title") ?? "";
        if (number <= 0 && title.Length == 0) return null;
        var state = o.Text("state") ?? "open";
        return new GitHubPRPreview(
            owner,
            repo,
            number,
            title,
            state,
            o.Bool("draft") ?? o.Bool("is_draft") ?? false,
            o.Bool("merged") ?? state.Equals("merged", StringComparison.OrdinalIgnoreCase),
            o.Text("url") ?? o.Text("html_url"),
            o.Text("author") ?? o.Obj("author").Text("login"),
            o.Text("head_branch") ?? o.Text("head"),
            o.Text("base_branch") ?? o.Text("base"),
            o.Int("additions") is { } a ? (int)a : null,
            o.Int("deletions") is { } d ? (int)d : null,
            o.Int("changed_files") is { } cf ? (int)cf : null,
            o.Text("review_decision") ?? o.Text("reviewDecision"));
    }
}

/// [v1.0.0] Live Linear issue preview returned by `GET /api/linear/issue`.
public sealed record LinearIssuePreview(
    string Workspace,
    string Identifier,
    string Title,
    string State,
    string? StateType,
    int? Priority,
    string? PriorityLabel,
    string? Assignee,
    string? Team,
    string? Url,
    IReadOnlyList<string> Labels)
{
    public static LinearIssuePreview? Read(JsonNode? node, string fallbackWorkspace = "", string fallbackIdentifier = "")
    {
        if (node is not JsonObject o) return null;
        var identifier = o.Text("identifier") ?? fallbackIdentifier;
        var title = o.Text("title") ?? "";
        if (identifier.Length == 0 && title.Length == 0) return null;
        var state = o.Text("state") ?? o.Obj("state").Text("name") ?? "";
        var stateType = o.Text("state_type") ?? o.Obj("state").Text("type");
        var labels = (o.Arr("labels") ?? [])
            .Select(item => J.AsString(item)?.Trim() ?? item.Text("name"))
            .Where(s => !string.IsNullOrEmpty(s))
            .OfType<string>()
            .ToList();
        return new LinearIssuePreview(
            o.Text("workspace") ?? fallbackWorkspace,
            identifier,
            title,
            state,
            stateType,
            o.Int("priority") is { } p ? (int)p : null,
            o.Text("priority_label") ?? o.Text("priorityLabel"),
            o.Text("assignee") ?? o.Obj("assignee").Text("name"),
            o.Text("team") ?? o.Obj("team").Text("name"),
            o.Text("url"),
            labels);
    }
}

/// REST client for v1.0.0 inline link preview routes (`/api/git/github-pr`, `/api/linear/issue`).
public sealed class LinkPreviewApi(GatewaySession session)
{
    public async Task<GitHubPRPreview?> GetGitHubPRAsync(string owner, string repo, int number,
        string? profile = null, CancellationToken ct = default)
    {
        var q = new List<KeyValuePair<string, string>>
        {
            new("owner", owner),
            new("repo", repo),
            new("number", number.ToString()),
        };
        if (!string.IsNullOrWhiteSpace(profile)) q.Add(new("profile", profile.Trim()));
        var a = await session.SendAsync(HttpMethod.Get, "/api/git/github-pr", q, ct: ct).ConfigureAwait(false);
        if (a.Status == 404) return null;
        if (!a.Ok) throw GatewaySession.HttpError(a);
        return GitHubPRPreview.Read(a.Json, owner, repo, number);
    }

    public async Task<LinearIssuePreview?> GetLinearIssueAsync(string workspace, string identifier,
        string? profile = null, CancellationToken ct = default)
    {
        var q = new List<KeyValuePair<string, string>>
        {
            new("workspace", workspace),
            new("identifier", identifier),
        };
        if (!string.IsNullOrWhiteSpace(profile)) q.Add(new("profile", profile.Trim()));
        var a = await session.SendAsync(HttpMethod.Get, "/api/linear/issue", q, ct: ct).ConfigureAwait(false);
        if (a.Status == 404) return null;
        if (!a.Ok) throw GatewaySession.HttpError(a);
        return LinearIssuePreview.Read(a.Json, workspace, identifier);
    }
}

/// [v1.0.0] Result of `session.prune` (`SessionPruneResult`), including `skipped_ids`.
public sealed record SessionPruneResult(int Deleted, int? RoutingDeleted, int? Skipped, IReadOnlyList<string> SkippedIds)
{
    public static SessionPruneResult Read(JsonNode? node) => new(
        (int)Math.Max(0, node.Int("deleted") ?? 0),
        node.Int("routing_deleted") is { } r ? (int)r : null,
        node.Int("skipped") is { } s ? (int)s : null,
        [.. (node.Arr("skipped_ids") ?? []).Select(J.AsString).OfType<string>()]);
}

/// [v1.0.0] Bulk session cleanup via `session.prune` (`ids`, `empty`, `never_active_days`, `filters`).
public sealed class SessionPruneApi(Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> call)
{
    public SessionPruneApi(RpcConnection rpc) : this((m, p, t, c) => rpc.RequestAsync(m, p, t, c)) { }

    public async Task<SessionPruneResult> PruneAsync(IReadOnlyList<string>? ids = null, bool? empty = null,
        double? neverActiveDays = null, JsonObject? filters = null, CancellationToken ct = default)
    {
        var p = new JsonObject();
        if (ids != null) p["ids"] = new JsonArray([.. ids.Select(id => (JsonNode)JsonValue.Create(id)!)]);
        if (empty != null) p["empty"] = empty.Value;
        if (neverActiveDays != null) p["never_active_days"] = neverActiveDays.Value;
        if (filters != null) p["filters"] = filters.DeepClone();
        var res = await call("session.prune", p, TimeSpan.FromSeconds(60), ct).ConfigureAwait(false);
        return SessionPruneResult.Read(res);
    }
}
