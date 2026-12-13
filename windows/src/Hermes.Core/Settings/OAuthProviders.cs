using System.Text.Json.Nodes;
using Hermes.Core.Net;

namespace Hermes.Core.Settings;

/// Validates external URLs returned by `/api/providers/oauth` endpoints: requires `https://`
/// with a non-empty host, empty `UserInfo`, and no control characters (matching `McpSignInRules.Accepts`).
public static class OAuthUrlRules
{
    public static string? ValidatedHttpsUrl(string? raw)
    {
        var trimmed = raw?.Trim();
        if (string.IsNullOrEmpty(trimmed)) return null;
        foreach (var ch in trimmed)
        {
            if (char.IsControl(ch) || char.IsWhiteSpace(ch)) return null;
        }
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)) return null;
        if (!string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return null;
        if (!string.IsNullOrEmpty(uri.UserInfo)) return null;
        if (string.IsNullOrWhiteSpace(uri.Host)) return null;

        // Also reject bare '@' in authority (e.g. "https://@example.com/auth") where Uri.UserInfo is empty.
        var schemeEnd = trimmed.IndexOf("://", StringComparison.Ordinal);
        if (schemeEnd >= 0)
        {
            var authStart = schemeEnd + 3;
            var authEnd = trimmed.IndexOfAny(['/', '?', '#'], authStart);
            var rawAuth = authEnd >= 0 ? trimmed[authStart..authEnd] : trimmed[authStart..];
            if (rawAuth.Contains('@')) return null;
        }
        return trimmed;
    }
}

/// [v0.23.6] External link declared by a provider profile's `account_card.links`.
public sealed record OAuthAccountLink(string Label, string Url)
{
    public static OAuthAccountLink? Parse(JsonNode? json)
    {
        var label = json.Str("label")?.Trim();
        var url = OAuthUrlRules.ValidatedHttpsUrl(json.Str("url"));
        if (string.IsNullOrEmpty(label) || url == null) return null;
        return new OAuthAccountLink(label, url);
    }
}

/// [v0.23.6] Response from `POST /api/providers/oauth/{id}/start`.
public sealed record OAuthStartSession(string SessionId, string Flow, string? AuthUrl, string? UserCode, int? ExpiresIn)
{
    public static OAuthStartSession? Parse(JsonNode? json)
    {
        var sid = json.Str("session_id")?.Trim();
        if (string.IsNullOrEmpty(sid)) return null;
        var flow = json.Str("flow")?.Trim() is { Length: > 0 } f ? f : "pkce";
        var rawAuthUrl = NonEmpty(json.Str("auth_url"))
            ?? NonEmpty(json.Str("verification_uri_complete"))
            ?? NonEmpty(json.Str("verification_uri"));
        var authUrl = OAuthUrlRules.ValidatedHttpsUrl(rawAuthUrl);
        var userCode = json.Str("user_code")?.Trim();
        var expires = json.Int("expires_in") is { } n ? (int)n : (int?)null;
        return new OAuthStartSession(sid, flow, authUrl,
            string.IsNullOrEmpty(userCode) ? null : userCode, expires);
    }

    private static string? NonEmpty(string? s) => s?.Trim() is { Length: > 0 } t ? t : null;
}

/// [v0.23.6] Response from `GET /api/providers/oauth/{id}/poll/{session_id}` or `POST .../submit`.
public sealed record OAuthPollResult(string Status, string? Error, string? Message)
{
    public bool IsApproved => Status is "approved" or "ok";
    public bool IsPending => Status == "pending";

    public static OAuthPollResult Parse(JsonNode? json)
    {
        var raw = json.Str("status")?.Trim().ToLowerInvariant();
        var status = !string.IsNullOrEmpty(raw) ? raw : (json.Bool("ok") == true ? "approved" : "error");
        var err = json.Str("error")?.Trim();
        var msg = json.Str("message")?.Trim() ?? json.Str("detail")?.Trim();
        return new OAuthPollResult(status, string.IsNullOrEmpty(err) ? null : err, string.IsNullOrEmpty(msg) ? null : msg);
    }
}

/// [v0.23.6] Response from `DELETE /api/providers/oauth/{id}`.
public sealed record OAuthDisconnectResult(
    string Provider,
    string Mode,
    bool Revoked,
    string? RevokeError,
    string? ConnectionsUrl,
    IReadOnlyList<string> RemovedSubs)
{
    public static OAuthDisconnectResult Parse(JsonNode? json, string fallbackProvider, string fallbackMode) => new(
        json.Str("provider")?.Trim() is { Length: > 0 } p ? p : fallbackProvider,
        json.Str("mode")?.Trim() is { Length: > 0 } m ? m : fallbackMode,
        json.Bool("revoked") ?? false,
        json.Str("revoke_error")?.Trim() is { Length: > 0 } re ? re : null,
        OAuthUrlRules.ValidatedHttpsUrl(json.Str("connections_url")),
        [.. (json.Arr("removed_subs") ?? []).Select(J.AsString).OfType<string>()]);
}

/// [v0.23.6] A provider sign-in row of `GET /api/providers/oauth` (PKCE, inherited status, disconnect hints,
/// saved_model completion, and provider-driven `account_card` presentation metadata).
public sealed record OAuthProviderRow
{
    public required string Id { get; init; }
    public required string Name { get; init; }
    public bool Connected { get; init; }
    public string? Detail { get; init; }
    public bool CanSignOut { get; init; }
    public string Flow { get; init; } = "external";
    public string? CliCommand { get; init; }
    public string? DocsUrl { get; init; }
    public string? DisconnectHint { get; init; }
    public string? DisconnectCommand { get; init; }
    public bool Inherited { get; init; }
    public string? Completion { get; init; }
    public bool SplitSignOut { get; init; }
    public string? Subtitle { get; init; }
    public string? PlanNotice { get; init; }
    public string? ConnectionsLabel { get; init; }
    public string? ConnectionsUrl { get; init; }
    public IReadOnlyList<OAuthAccountLink> Links { get; init; } = [];
    public string? SignInLabel { get; init; }
    public string? SignOutLabel { get; init; }
    public string? SignOutConfirm { get; init; }
    public string? DisconnectLabel { get; init; }
    public string? DisconnectConfirm { get; init; }

    public bool IsPkce => string.Equals(Flow, "pkce", StringComparison.OrdinalIgnoreCase);
    public bool IsSavedModelCompletion => string.Equals(Completion, "saved_model", StringComparison.OrdinalIgnoreCase);
    public string EffectiveSignInLabel => SignInLabel ?? "Sign In";
    public string EffectiveSignOutLabel => SignOutLabel ?? "Sign Out";
    public string EffectiveDisconnectLabel => DisconnectLabel ?? "Disconnect";

    public static OAuthProviderRow? Parse(JsonNode? json)
    {
        if (json is not JsonObject) return null;
        var id = json.Str("id")?.Trim() ?? json.Str("provider")?.Trim();
        if (string.IsNullOrEmpty(id)) return null;
        var name = Trim(json.Str("name")) ?? Trim(json.Str("label")) ?? id;
        var status = json.Obj("status");
        var connected = json.Bool("logged_in") ?? json.Bool("connected") ?? status?.Bool("logged_in") ?? false;
        var detail = Trim(json.Str("account")) ?? Trim(status?.Str("account_tier")) ?? Trim(json.Str("description"));
        var canSignOut = connected && json.Bool("disconnectable") == true;
        var connUrl = OAuthUrlRules.ValidatedHttpsUrl(json.Str("connections_url"));
        var docsUrl = OAuthUrlRules.ValidatedHttpsUrl(json.Str("docs_url"));
        return new OAuthProviderRow
        {
            Id = id,
            Name = name,
            Connected = connected,
            Detail = detail,
            CanSignOut = canSignOut,
            Flow = Trim(json.Str("flow")) ?? "external",
            CliCommand = Trim(json.Str("cli_command")),
            DocsUrl = docsUrl,
            DisconnectHint = Trim(json.Str("disconnect_hint")),
            DisconnectCommand = Trim(json.Str("disconnect_command")),
            Inherited = status?.Bool("inherited") ?? json.Bool("inherited") ?? false,
            Completion = Trim(json.Str("completion")),
            SplitSignOut = json.Bool("split_sign_out") == true,
            Subtitle = Trim(json.Str("subtitle")),
            PlanNotice = Trim(json.Str("plan_notice")),
            ConnectionsLabel = Trim(json.Str("connections_label")),
            ConnectionsUrl = connUrl,
            Links = [.. (json.Arr("links") ?? []).Select(OAuthAccountLink.Parse).OfType<OAuthAccountLink>()],
            SignInLabel = Trim(json.Str("sign_in_label")),
            SignOutLabel = Trim(json.Str("sign_out_label")),
            SignOutConfirm = Trim(json.Str("sign_out_confirm")),
            DisconnectLabel = Trim(json.Str("disconnect_label")),
            DisconnectConfirm = Trim(json.Str("disconnect_confirm")),
        };
    }

    private static string? Trim(string? s) => s?.Trim() is { Length: > 0 } t ? t : null;
}

/// REST client for Hermes v0.23.6 `/api/providers/oauth` (list, PKCE/device start, poll, submit, cancel, split disconnect).
public sealed class OAuthProvidersApi
{
    private readonly Func<HttpMethod, string, IReadOnlyList<(string, string)>?, JsonNode?, CancellationToken, Task<JsonNode>> _send;
    private readonly string? _profile;

    public OAuthProvidersApi(
        Func<HttpMethod, string, IReadOnlyList<(string, string)>?, JsonNode?, CancellationToken, Task<JsonNode>> send,
        string? profile = null)
    {
        _send = send;
        _profile = profile;
    }

    public OAuthProvidersApi(GatewaySession session, string? profile = null)
        : this(async (m, path, q, body, ct) => GatewaySession.Require(await session.SendAsync(
            m,
            path,
            q?.Select(kv => new KeyValuePair<string, string>(kv.Item1, kv.Item2)),
            body,
            ct: ct).ConfigureAwait(false)), profile) { }

    private List<(string, string)> Query(params (string Key, string? Value)[] extras)
    {
        var q = new List<(string, string)>();
        if (!string.IsNullOrWhiteSpace(_profile) && _profile != "default") q.Add(("profile", _profile));
        foreach (var (k, v) in extras)
            if (!string.IsNullOrWhiteSpace(v)) q.Add((k, v));
        return q;
    }

    public async Task<IReadOnlyList<OAuthProviderRow>> ListAsync(CancellationToken ct = default)
    {
        var res = await _send(HttpMethod.Get, "/api/providers/oauth", Query(), null, ct).ConfigureAwait(false);
        return [.. (res.Arr("providers") ?? []).Select(OAuthProviderRow.Parse).OfType<OAuthProviderRow>()];
    }

    public async Task<OAuthStartSession> StartAsync(string providerId, CancellationToken ct = default)
    {
        var path = $"/api/providers/oauth/{Uri.EscapeDataString(providerId)}/start";
        var res = await _send(HttpMethod.Post, path, Query(), new JsonObject(), ct).ConfigureAwait(false);
        return OAuthStartSession.Parse(res) ?? throw new InvalidOperationException("Gateway did not return an OAuth session id.");
    }

    public async Task<OAuthPollResult> PollAsync(string providerId, string sessionId, CancellationToken ct = default)
    {
        var path = $"/api/providers/oauth/{Uri.EscapeDataString(providerId)}/poll/{Uri.EscapeDataString(sessionId)}";
        var res = await _send(HttpMethod.Get, path, Query(), null, ct).ConfigureAwait(false);
        return OAuthPollResult.Parse(res);
    }

    public async Task<OAuthPollResult> SubmitAsync(string providerId, string sessionId, string code, CancellationToken ct = default)
    {
        var path = $"/api/providers/oauth/{Uri.EscapeDataString(providerId)}/submit";
        var body = new JsonObject { ["session_id"] = sessionId, ["code"] = code };
        var res = await _send(HttpMethod.Post, path, Query(), body, ct).ConfigureAwait(false);
        return OAuthPollResult.Parse(res);
    }

    public async Task CancelAsync(string sessionId, CancellationToken ct = default)
    {
        var path = $"/api/providers/oauth/sessions/{Uri.EscapeDataString(sessionId)}";
        try { await _send(HttpMethod.Delete, path, Query(), null, ct).ConfigureAwait(false); }
        catch (Exception) { }
    }

    public async Task<OAuthDisconnectResult> DisconnectAsync(string providerId, string? mode = null, string? sub = null, CancellationToken ct = default)
    {
        var path = $"/api/providers/oauth/{Uri.EscapeDataString(providerId)}";
        var res = await _send(HttpMethod.Delete, path, Query(("mode", mode), ("sub", sub)), null, ct).ConfigureAwait(false);
        if (res.Bool("ok") == false) throw new InvalidOperationException("Gateway refused disconnect.");
        return OAuthDisconnectResult.Parse(res, providerId, mode ?? "disconnect");
    }
}
