using System.Text.RegularExpressions;
using Hermes.Core.Capabilities;

namespace Hermes.Core.Net;

/// Pure security policies for all Windows WebView2 surfaces (SEC-H14/WUW-04, SEC-H04/WUW-05, SEC-M17/WUW-06):
/// artifact virtual-host isolation + CSP, tile navigation/CSP guards, plugin origin/egress/CSP guards,
/// and preview-tab navigation guards.
public static partial class WebViewSecurityPolicy
{
    public enum ResourceAction
    {
        ServeDocument,
        AllowInlineMedia,
        Block,
    }

    /// Isolated virtual host for HTML artifacts (never resolves on the network; replaces raw `file:///`).
    public const string ArtifactVirtualHost = "hqartifact.invalid";
    public const string ArtifactVirtualOrigin = "https://hqartifact.invalid";
    public const string ArtifactPageUri = "https://hqartifact.invalid/page.html";

    /// Strict CSP for untrusted HTML artifacts (off-screen PagePictures and on-screen ArtifactHtmlView).
    public const string ArtifactCsp =
        "default-src 'none'; style-src 'unsafe-inline'; img-src data: blob:; script-src 'unsafe-inline'; font-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; object-src 'none'";

    /// Strict CSP for HTML tiles rendered via `NavigateToString` (meta tag omits `frame-ancestors`).
    public const string TileMetaCsp =
        "default-src 'none'; style-src 'unsafe-inline'; img-src data: blob:; script-src 'unsafe-inline'; font-src data:; base-uri 'none'; form-action 'none'; object-src 'none'";

    /// Restrictive CSP for sandboxed dashboard plugin pages on `https://hqplugin.invalid`.
    public const string PluginCsp =
        "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'; frame-src 'none'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'";

    /// Allows only the exact artifact page URI (or an in-page `#fragment` on that exact page).
    /// Rejects prefix collisions (`page.html.evil`), query tampering, other paths, and non-virtual schemes.
    public static bool IsExactPageNavigation(string? candidateUri, string expectedPageUri)
    {
        if (string.IsNullOrWhiteSpace(candidateUri) || string.IsNullOrWhiteSpace(expectedPageUri)) return false;
        if (!Uri.TryCreate(candidateUri, UriKind.Absolute, out var candidate)) return false;
        if (!Uri.TryCreate(expectedPageUri, UriKind.Absolute, out var expected)) return false;

        if (!string.IsNullOrEmpty(candidate.UserInfo)) return false;
        if (!string.Equals(candidate.Scheme, expected.Scheme, StringComparison.OrdinalIgnoreCase)) return false;
        if (!string.Equals(candidate.Host, expected.Host, StringComparison.OrdinalIgnoreCase)) return false;
        if (candidate.Port != expected.Port) return false;
        if (!string.Equals(candidate.AbsolutePath, expected.AbsolutePath, StringComparison.Ordinal)) return false;
        if (!string.Equals(candidate.Query, expected.Query, StringComparison.Ordinal)) return false;
        return true;
    }

    /// Classifies a `WebResourceRequested` URI inside an HTML artifact WebView2:
    /// serves the artifact document only for exact `expectedPageUri`, permits inline `data:`/`blob:` images,
    /// and blocks all external, `file://`, loopback, and unexpected virtual-host requests with 403.
    public static ResourceAction ClassifyArtifactResource(string? requestUri, string expectedPageUri, bool isImageContext)
    {
        if (IsExactPageNavigation(requestUri, expectedPageUri))
            return ResourceAction.ServeDocument;

        if (isImageContext && IsInlineMediaUri(requestUri))
            return ResourceAction.AllowInlineMedia;

        return ResourceAction.Block;
    }

    /// Allowlists ONLY `about:blank` and `data:` for `TileWeb` top-level `NavigationStarting`
    /// (`NavigateToString` loads on `about:blank` / `data:`). All other schemes (`http:`, `https:`, `file:`,
    /// `ms-msdt:`, `search-ms:`, `javascript:`, `mailto:`, etc.) are cancelled.
    public static bool IsAllowedTileNavigation(string? uri)
    {
        if (string.IsNullOrWhiteSpace(uri)) return false;
        var trimmed = uri.Trim();
        if (trimmed.Equals("about:blank", StringComparison.OrdinalIgnoreCase)) return true;
        if (trimmed.StartsWith("data:", StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    /// Classifies a `WebResourceRequested` URI inside a Tile WebView2:
    /// blocks all network/file/loopback subresources (403); allows only inline `data:`/`blob:` images if intercepted.
    public static ResourceAction ClassifyTileSubresource(string? requestUri, bool isImageContext)
    {
        if (isImageContext && IsInlineMediaUri(requestUri))
            return ResourceAction.AllowInlineMedia;
        return ResourceAction.Block;
    }

    /// Prepends a strict `<meta http-equiv="Content-Security-Policy">` tag to tile HTML so CSP applies
    /// even when rendered via `NavigateToString`.
    public static string WithTileCsp(string html)
    {
        var meta = $"<meta http-equiv=\"Content-Security-Policy\" content=\"{TileMetaCsp}\">";
        var headMatch = HeadOpenRx().Match(html);
        if (headMatch.Success)
            return html.Insert(headMatch.Index + headMatch.Length, meta);
        var htmlMatch = HtmlOpenRx().Match(html);
        if (htmlMatch.Success)
            return html.Insert(htmlMatch.Index + htmlMatch.Length, "<head>" + meta + "</head>");
        return meta + html;
    }

    /// Verifies that a URI strictly belongs to the plugin virtual origin (`https://hqplugin.invalid/...`),
    /// rejecting scheme mismatches, host prefix collisions (`hqplugin.invalid.evil.com`), non-default ports, and `UserInfo`.
    public static bool IsPluginVirtualOriginUri(string? rawUri)
    {
        if (string.IsNullOrWhiteSpace(rawUri)) return false;
        if (!Uri.TryCreate(rawUri, UriKind.Absolute, out var uri)) return false;
        if (!uri.Scheme.Equals(Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return false;
        if (!string.Equals(uri.Host, PluginPageBridge.VirtualHost, StringComparison.OrdinalIgnoreCase)) return false;
        if (!uri.IsDefaultPort) return false;
        if (!string.IsNullOrEmpty(uri.UserInfo)) return false;
        return true;
    }

    /// Classifies a `WebResourceRequested` URI inside `PluginWebPage`:
    /// only `https://hqplugin.invalid/*` is handled by the plugin virtual host; inline `data:`/`blob:` images
    /// may load; all external/file/loopback requests are blocked with 403.
    public static ResourceAction ClassifyPluginResource(string? requestUri, bool isImageContext)
    {
        if (IsPluginVirtualOriginUri(requestUri))
            return ResourceAction.ServeDocument;

        if (isImageContext && IsInlineMediaUri(requestUri))
            return ResourceAction.AllowInlineMedia;

        return ResourceAction.Block;
    }

    /// PreviewTabWindow navigation allowlist: external HTTP(S) only (no loopback, no UserInfo, no file/custom schemes).
    public static bool IsAllowedPreviewNavigation(string? rawUri) =>
        SafeUriPolicy.TryExternalHttp(rawUri, out _);

    /// PreviewTabWindow subframe allowlist: external HTTP(S) or `about:blank`.
    public static bool IsAllowedPreviewSubframe(string? rawUri)
    {
        if (string.IsNullOrWhiteSpace(rawUri)) return false;
        if (rawUri.Trim().Equals("about:blank", StringComparison.OrdinalIgnoreCase)) return true;
        return SafeUriPolicy.TryExternalHttp(rawUri, out _);
    }

    private static bool IsInlineMediaUri(string? uri) =>
        !string.IsNullOrWhiteSpace(uri)
        && (uri.StartsWith("data:", StringComparison.OrdinalIgnoreCase)
            || uri.StartsWith("blob:", StringComparison.OrdinalIgnoreCase));

    [GeneratedRegex(@"<head(?:\s[^>]*)?>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex HeadOpenRx();

    [GeneratedRegex(@"<html(?:\s[^>]*)?>", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex HtmlOpenRx();
}
