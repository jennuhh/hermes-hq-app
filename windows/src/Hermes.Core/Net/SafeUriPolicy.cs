using Hermes.Core.Transcripts;

namespace Hermes.Core.Net;

/// Centralized external URI validation policy (SEC-H13 / WUW-02):
/// allows only external `http`/`https` (or `https`-only for sensitive flows like OAuth and updaters),
/// uses `Uri.TryCreate` (never throws on malformed input), rejects `UserInfo`, rejects control characters,
/// and applies `LinkTargets.Target` loopback filtering.
public static class SafeUriPolicy
{
    /// Validates an external `http://` or `https://` URI string.
    /// When `allowDefaultHttpsPrefix` is true, bare host/path strings without any scheme colon or leading slash
    /// (e.g. `example.com/docs`) are prefixed with `https://`; strings with a colon (e.g. `ms-msdt:foo`,
    /// `file:/etc/passwd`, `javascript:alert(1)`) are NOT prefixed and are rejected.
    public static bool TryExternalHttp(string? raw, out Uri? uri, bool allowDefaultHttpsPrefix = false)
    {
        uri = null;
        if (!TryNormalizeInput(raw, allowDefaultHttpsPrefix, out var candidate)) return false;
        if (!Uri.TryCreate(candidate, UriKind.Absolute, out var parsed)) return false;
        return TryExternalHttp(parsed, out uri);
    }

    /// Validates an external `http://` or `https://` `Uri`.
    public static bool TryExternalHttp(Uri? candidate, out Uri? uri)
    {
        uri = null;
        if (!IsAllowedCore(candidate, httpsOnly: false)) return false;
        uri = candidate;
        return true;
    }

    /// Validates an external `https://`-only URI string (required for OAuth `AuthUrl`, updater `HtmlUrl`, etc.).
    public static bool TryExternalHttps(string? raw, out Uri? uri)
    {
        uri = null;
        if (!TryNormalizeInput(raw, allowDefaultHttpsPrefix: false, out var candidate)) return false;
        if (!Uri.TryCreate(candidate, UriKind.Absolute, out var parsed)) return false;
        return TryExternalHttps(parsed, out uri);
    }

    /// Validates an external `https://`-only `Uri`.
    public static bool TryExternalHttps(Uri? candidate, out Uri? uri)
    {
        uri = null;
        if (!IsAllowedCore(candidate, httpsOnly: true)) return false;
        uri = candidate;
        return true;
    }

    private static bool TryNormalizeInput(string? raw, bool allowDefaultHttpsPrefix, out string candidate)
    {
        candidate = "";
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var trimmed = raw.Trim();
        foreach (var c in trimmed)
        {
            if (char.IsControl(c)) return false;
        }

        if (allowDefaultHttpsPrefix
            && !trimmed.Contains(':')
            && !trimmed.StartsWith('/')
            && !trimmed.StartsWith('\\'))
        {
            candidate = "https://" + trimmed;
            return true;
        }

        candidate = trimmed;
        return true;
    }

    private static bool IsAllowedCore(Uri? candidate, bool httpsOnly)
    {
        if (candidate is not { IsAbsoluteUri: true }) return false;

        var scheme = candidate.Scheme;
        if (httpsOnly)
        {
            if (!scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return false;
        }
        else
        {
            if (!scheme.Equals(Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)
                && !scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
                return false;
        }

        if (!string.IsNullOrEmpty(candidate.UserInfo)) return false;
        if (string.IsNullOrEmpty(candidate.Host)) return false;

        // Reject loopback and malformed hosts via LinkTargets.
        var target = LinkTargets.Target(candidate);
        return target.Kind == LinkTargetKind.Page;
    }
}
