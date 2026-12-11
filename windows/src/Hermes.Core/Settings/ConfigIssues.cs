using System.Text.Json.Nodes;
using Hermes.Core.Net;

namespace Hermes.Core.Settings;

/// [v1.0.0] Startup `config.yaml` validation issue returned by `GET /api/config/issues?profile=...`.
public sealed record ConfigIssue(string Severity, string Message, string? Hint)
{
    public bool IsError => Severity.Equals("error", StringComparison.OrdinalIgnoreCase);
    public bool IsWarning => Severity.Equals("warning", StringComparison.OrdinalIgnoreCase)
        || Severity.Equals("warn", StringComparison.OrdinalIgnoreCase);

    public static ConfigIssue? Read(JsonNode? node)
    {
        if (node is not JsonObject o) return null;
        var message = o.Str("message")?.Trim();
        if (string.IsNullOrEmpty(message)) return null;
        var severity = o.Str("severity")?.Trim();
        var hint = o.Str("hint")?.Trim();
        return new ConfigIssue(
            string.IsNullOrEmpty(severity) ? "warning" : severity,
            message,
            string.IsNullOrEmpty(hint) ? null : hint);
    }

    public static List<ConfigIssue> List(JsonNode? json) =>
        [.. (json.Arr("issues") ?? []).Select(Read).OfType<ConfigIssue>()];
}

/// Fetches startup `config.yaml` validation issues (`GET /api/config/issues?profile=...`), returning empty on 404.
public sealed class ConfigIssuesApi(GatewaySession session)
{
    public async Task<List<ConfigIssue>> FetchAsync(string? profile = null, CancellationToken ct = default)
    {
        var query = string.IsNullOrWhiteSpace(profile)
            ? Array.Empty<KeyValuePair<string, string>>()
            : [KeyValuePair.Create("profile", profile.Trim())];
        var answer = await session.SendAsync(HttpMethod.Get, "/api/config/issues", query, ct: ct).ConfigureAwait(false);
        if (answer.Status == 404) return [];
        if (!answer.Ok) throw GatewaySession.HttpError(answer);
        return ConfigIssue.List(answer.Json);
    }
}

/// [v1.0.0] Custom endpoint payload builder (`POST /api/providers/custom-endpoints`) supporting explicit
/// `context_length: null` to clear a stored context pin back to Auto (omitted key leaves an existing pin intact).
public sealed record CustomEndpointDraft(
    string? Id,
    string Name,
    string BaseUrl,
    string Model,
    string ApiMode = "",
    int? ContextLength = null,
    bool ClearContextLength = false,
    bool DiscoverModels = true,
    string? ApiKey = null,
    bool RemoveKey = false)
{
    public JsonObject ToBody()
    {
        var body = new JsonObject
        {
            ["name"] = Name.Trim(),
            ["base_url"] = BaseUrl.Trim().TrimEnd('/'),
            ["model"] = Model.Trim(),
            ["api_mode"] = ApiMode,
            ["discover_models"] = DiscoverModels,
            ["make_default"] = false,
        };
        if (!string.IsNullOrWhiteSpace(Id)) body["id"] = Id.Trim();
        var trimmedKey = ApiKey?.Trim() ?? "";
        if (trimmedKey.Length > 0) body["api_key"] = trimmedKey;
        else if (RemoveKey) body["api_key"] = "";

        if (ContextLength is > 0)
            body["context_length"] = ContextLength.Value;
        else if (ClearContextLength)
            body["context_length"] = null;

        return body;
    }
}
