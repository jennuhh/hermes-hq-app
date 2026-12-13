using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.Net;

namespace Hermes.Core.Settings;

/// How Hermes chooses between multiple accounts on the same provider (HermesKit/Settings/CredentialPool.swift).
public enum CredentialPoolStrategy
{
    FillFirst,
    RoundRobin,
    LeastUsed,
    Random,
}

public static class CredentialPoolStrategyText
{
    public static string WireName(this CredentialPoolStrategy s) => s switch
    {
        CredentialPoolStrategy.FillFirst => "fill_first",
        CredentialPoolStrategy.RoundRobin => "round_robin",
        CredentialPoolStrategy.LeastUsed => "least_used",
        CredentialPoolStrategy.Random => "random",
        _ => "fill_first",
    };

    public static string Title(this CredentialPoolStrategy s) => s switch
    {
        CredentialPoolStrategy.FillFirst => "Use one until it runs out",
        CredentialPoolStrategy.RoundRobin => "Alternate evenly",
        CredentialPoolStrategy.LeastUsed => "Least used first",
        CredentialPoolStrategy.Random => "Random",
        _ => "Use one until it runs out",
    };

    public static string Detail(this CredentialPoolStrategy s) => s switch
    {
        CredentialPoolStrategy.FillFirst =>
            "Recommended. Stays on one account until it hits a limit, then jumps to the next automatically. Keeps prompt caching warm.",
        CredentialPoolStrategy.RoundRobin =>
            "Cycles through your accounts in order on each request.",
        CredentialPoolStrategy.LeastUsed =>
            "Always picks the healthy account with the fewest requests so far.",
        CredentialPoolStrategy.Random =>
            "Spreads requests randomly across your healthy accounts.",
        _ => "",
    };

    public static CredentialPoolStrategy Parse(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "round_robin" => CredentialPoolStrategy.RoundRobin,
        "least_used" => CredentialPoolStrategy.LeastUsed,
        "random" => CredentialPoolStrategy.Random,
        _ => CredentialPoolStrategy.FillFirst,
    };

    public static readonly IReadOnlyList<(string Title, CredentialPoolStrategy Value)> PickerOptions =
    [
        (CredentialPoolStrategy.FillFirst.Title(), CredentialPoolStrategy.FillFirst),
        (CredentialPoolStrategy.RoundRobin.Title(), CredentialPoolStrategy.RoundRobin),
        (CredentialPoolStrategy.LeastUsed.Title(), CredentialPoolStrategy.LeastUsed),
        (CredentialPoolStrategy.Random.Title(), CredentialPoolStrategy.Random),
    ];
}

/// One redacted credential inside a provider's pool (`GET /api/credentials/pool`).
public sealed record CredentialPoolEntry(
    int Index,
    string Id,
    string Label,
    string AuthType,
    string Source = "",
    int Priority = 0,
    string? LastStatus = null,
    int RequestCount = 0,
    string TokenPreview = "",
    bool HasRefresh = false)
{
    public bool IsOAuth => string.Equals(AuthType, "oauth", StringComparison.OrdinalIgnoreCase);

    public static CredentialPoolEntry? Parse(JsonNode? json, int fallbackIndex)
    {
        if (json is not JsonObject) return null;
        var index = (int)(json.Int("index") ?? fallbackIndex);
        var id = (json.Str("id") ?? "").Trim();
        if (id.Length == 0) id = $"entry-{index}";
        return new CredentialPoolEntry(
            Index: index,
            Id: id,
            Label: (json.Str("label") ?? "").Trim(),
            AuthType: (json.Str("auth_type") ?? "api_key").Trim(),
            Source: (json.Str("source") ?? "").Trim(),
            Priority: (int)(json.Int("priority") ?? Math.Max(0, index - 1)),
            LastStatus: json.Str("last_status")?.Trim().ToLowerInvariant(),
            RequestCount: (int)(json.Int("request_count") ?? 0),
            TokenPreview: (json.Str("token_preview") ?? "").Trim(),
            HasRefresh: json.Bool("has_refresh") ?? false);
    }
}

/// One provider's credential pool from `GET /api/credentials/pool`.
public sealed record CredentialPoolProvider(string Provider, IReadOnlyList<CredentialPoolEntry> Entries)
{
    public static CredentialPoolProvider? Parse(JsonNode? json)
    {
        if (json is not JsonObject) return null;
        var provider = (json.Str("provider") ?? "").Trim().ToLowerInvariant();
        if (provider.Length == 0) return null;
        var entries = new List<CredentialPoolEntry>();
        var raw = json.Arr("entries");
        if (raw != null)
        {
            for (var i = 0; i < raw.Count; i++)
                if (CredentialPoolEntry.Parse(raw[i], i + 1) is { } entry)
                    entries.Add(entry);
        }
        return new CredentialPoolProvider(provider, entries);
    }

    public static IReadOnlyList<CredentialPoolProvider> ParseList(JsonNode? json) =>
        [.. (json.Arr("providers") ?? []).Select(Parse).OfType<CredentialPoolProvider>()];
}

public sealed record CredentialPoolAddResult(bool Ok, string Provider, int Count)
{
    public static CredentialPoolAddResult Parse(JsonNode? json) => new(
        Ok: json.Bool("ok") ?? true,
        Provider: (json.Str("provider") ?? "").Trim(),
        Count: (int)(json.Int("count") ?? 0));
}

public sealed record CredentialPoolRemoveResult(bool Ok, string Provider, int Count, IReadOnlyList<string> Cleaned, IReadOnlyList<string> Hints)
{
    public static CredentialPoolRemoveResult Parse(JsonNode? json) => new(
        Ok: json.Bool("ok") ?? true,
        Provider: (json.Str("provider") ?? "").Trim(),
        Count: (int)(json.Int("count") ?? 0),
        Cleaned: [.. (json.Arr("cleaned") ?? []).Select(J.AsString).OfType<string>()],
        Hints: [.. (json.Arr("hints") ?? []).Select(J.AsString).OfType<string>()]);
}

public enum CredentialPoolAccountTone { Ready, Warning, Limited, Expired }

/// Presentation state for one account inside Provider Accounts (pool entry + live usage).
public sealed record CredentialPoolAccountView(
    CredentialPoolEntry Entry,
    string DisplayName,
    string KindBadge,
    string DetailLine,
    CredentialPoolAccountTone Tone,
    double? LeftFraction,
    bool IsPrimary);

/// Pure rules, formatting, and safe CLI command generation (mirrors HermesKit/Settings/CredentialPool.swift).
public static class CredentialPoolSupport
{
    public static readonly HashSet<string> OAuthCapableProviders = new(StringComparer.OrdinalIgnoreCase)
    {
        "anthropic", "nous", "openai-codex", "xai-oauth", "qwen-oauth", "minimax-oauth", "openrouter",
    };

    public static readonly HashSet<string> ApiKeyExcludedProviders = new(StringComparer.OrdinalIgnoreCase)
    {
        "nous", "openai-codex", "xai-oauth", "qwen-oauth", "minimax-oauth", "copilot", "copilot-acp", "moa",
    };

    public static string PoolKey(string providerId)
    {
        var lower = (providerId ?? "").Trim().ToLowerInvariant();
        if (lower == "claude-code" || lower.StartsWith("claude-subscription", StringComparison.Ordinal)) return "anthropic";
        return lower;
    }

    public static bool SupportsOAuthAdd(string providerId) => OAuthCapableProviders.Contains(PoolKey(providerId));

    public static bool SupportsApiKeyAdd(string providerId)
    {
        var key = PoolKey(providerId);
        return key.Length > 0 && !ApiKeyExcludedProviders.Contains(key);
    }

    public static string ProviderDisplayTitle(string providerId)
    {
        var key = PoolKey(providerId);
        return key switch
        {
            "anthropic" => "Claude (Anthropic)",
            "openai-codex" => "ChatGPT / Codex",
            "openrouter" => "OpenRouter",
            "nous" => "Nous Portal",
            "openai" => "OpenAI",
            _ => ModelNames.ProviderDisplayName(key) is { Length: > 0 } name ? name : key,
        };
    }

    public static string OAuthAccountTitle(string providerId) => PoolKey(providerId) switch
    {
        "anthropic" => "Claude Account",
        "openai-codex" => "ChatGPT / Codex Account",
        "nous" => "Nous Account",
        "xai-oauth" => "xAI Grok Account",
        "qwen-oauth" => "Qwen Account",
        "minimax-oauth" => "MiniMax Account",
        "openrouter" => "OpenRouter Browser Sign-In",
        _ => "Provider Account",
    };

    public static string OAuthSignInDetail(string providerId) => PoolKey(providerId) switch
    {
        "anthropic" =>
            "Signs in to another Claude Pro or Max subscription via Hermes’s built-in OAuth flow. When one account hits its 5-hour or weekly limit, Hermes jumps straight to the next.",
        "openai-codex" =>
            "Signs in to another ChatGPT or Codex subscription. Hermes automatically switches when one hits a usage cap.",
        _ =>
            "Signs in to another account in Hermes’s Terminal so it joins this provider’s automatic rotation.",
    };

    /// Strips shell metacharacters, quotes, and control characters so labels are safe across sh, zsh, and PowerShell.
    public static string SanitizeLabel(string raw)
    {
        var sb = new StringBuilder();
        foreach (var ch in raw ?? "")
        {
            if (char.IsLetterOrDigit(ch) || ch is ' ' or '-' or '_' or '.')
                sb.Append(ch);
        }
        var collapsed = string.Join(' ', sb.ToString().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        return collapsed.Length > 40 ? collapsed[..40] : collapsed;
    }

    public static string OAuthAddCommand(string providerId, string? label = null)
    {
        var key = PoolKey(providerId);
        if (!OAuthCapableProviders.Contains(key))
            throw new ArgumentException($"Provider '{providerId}' does not support OAuth sign-in.", nameof(providerId));
        var cmd = $"hermes auth add {key} --type oauth";
        var safe = SanitizeLabel(label ?? "");
        if (safe.Length > 0)
            cmd += safe.Contains(' ') ? $" --label '{safe}'" : $" --label {safe}";
        return cmd;
    }

    /// Rejects newlines or null bytes for safe auto-run in the built-in Terminal.
    public static string? SanitizeTerminalCommand(string? raw)
    {
        var trimmed = (raw ?? "").Trim();
        if (trimmed.Length == 0) return null;
        foreach (var ch in trimmed)
            if (ch is '\r' or '\n' or '\0') return null;
        return trimmed;
    }

    public static string StrategyConfigKey(string providerId) => $"credential_pool_strategies.{PoolKey(providerId)}";

    public static CredentialPoolStrategy Strategy(string providerId, JsonNode? config) =>
        CredentialPoolStrategyText.Parse(ConfigPath.Get(config, StrategyConfigKey(providerId))?.AsValue()?.ToString());

    public static string DisplayName(CredentialPoolEntry entry, string providerId, int index)
    {
        var key = PoolKey(providerId);
        var raw = entry.Label.Trim();
        return raw.ToLowerInvariant() switch
        {
            "" or "hermes_pkce" or "anthropic_oauth" => key == "anthropic" ? $"Claude Account {index}" : $"Account {index}",
            "claude_code" => "Claude Code",
            "anthropic_api_key" => "Anthropic API Key",
            "openrouter_api_key" => "OpenRouter API Key",
            "openai_api_key" => "OpenAI API Key",
            "device_code" => key == "openai-codex" ? $"Codex Account {index}" : $"Account {index}",
            _ => raw,
        };
    }

    public static string SourceLabel(CredentialPoolEntry entry)
    {
        var src = entry.Source.ToLowerInvariant();
        if (src.StartsWith("env:", StringComparison.Ordinal)) return $"Environment key ({entry.Source[4..]})";
        if (src.Contains("claude_code", StringComparison.Ordinal)) return "Claude Code login";
        if (src.Contains("hermes_pkce", StringComparison.Ordinal)) return "Hermes sign-in";
        if (src.Contains("device_code", StringComparison.Ordinal)) return "Device sign-in";
        if (src.Contains("openrouter_pkce", StringComparison.Ordinal)) return "Browser sign-in";
        if (src == "manual") return entry.IsOAuth ? "Added account" : "Added API key";
        return entry.IsOAuth ? "Signed-in account" : "API key";
    }

    public static string ShortWindowTitle(string raw)
    {
        var name = raw.Trim();
        foreach (var lead in new[] { "Current ", "This " })
            if (name.StartsWith(lead, StringComparison.OrdinalIgnoreCase))
                name = name[lead.Length..];
        return name.ToLowerInvariant() switch
        {
            "session" or "5-hour" or "5 hour" or "5h" => "Session",
            "week" or "weekly" => "Weekly",
            "month" or "monthly" => "Monthly",
            "day" or "today" => "Today",
            "daily" => "Daily",
            _ => name.Length > 0 ? char.ToUpperInvariant(name[0]) + name[1..] : "Allowance",
        };
    }

    public static IReadOnlyList<CredentialPoolAccountView> AccountViews(
        string providerId,
        IReadOnlyList<CredentialPoolEntry> entries,
        IReadOnlyList<UsageAccount>? usageAccounts = null,
        DateTimeOffset? now = null)
    {
        var clock = now ?? DateTimeOffset.UtcNow;
        var key = PoolKey(providerId);
        var ordered = entries.OrderBy(e => e.Priority).ThenBy(e => e.Index).ToList();
        var usageList = usageAccounts ?? [];
        var matchedPrimary = false;
        var result = new List<CredentialPoolAccountView>(ordered.Count);

        for (var i = 0; i < ordered.Count; i++)
        {
            var entry = ordered[i];
            var usage = usageList.FirstOrDefault(u => u.Id == entry.Id)
                ?? usageList.FirstOrDefault(u => u.Label.Length > 0 && string.Equals(u.Label, entry.Label, StringComparison.OrdinalIgnoreCase));

            var name = DisplayName(entry, key, i + 1);
            var kindBadge = entry.IsOAuth ? (key == "anthropic" ? "Claude" : "Account") : "API Key";

            (UsageWindow Window, double Left)? tightest = null;
            if (usage != null)
            {
                foreach (var w in usage.Windows)
                {
                    var left = w.ResetsAt is { } r && r <= clock ? 1.0 : Math.Clamp(1.0 - w.UsedPercent / 100.0, 0.0, 1.0);
                    if (tightest == null || left < tightest.Value.Left) tightest = (w, left);
                }
            }

            var isExpired = entry.LastStatus == "dead" || usage?.State == UsageAccountState.Unavailable;
            var isLimited = !isExpired && (
                entry.LastStatus == "exhausted"
                || (usage?.State == UsageAccountState.Limited && (usage.ResetsAt == null || usage.ResetsAt > clock))
                || (tightest is { Left: <= 0.005 }));
            var isWarning = !isExpired && !isLimited && tightest is { Left: < 0.25 };

            CredentialPoolAccountTone tone;
            bool isPrimary;
            if (isExpired)
            {
                tone = CredentialPoolAccountTone.Expired;
                isPrimary = false;
            }
            else if (isLimited)
            {
                tone = CredentialPoolAccountTone.Limited;
                isPrimary = false;
            }
            else if (isWarning)
            {
                tone = CredentialPoolAccountTone.Warning;
                isPrimary = !matchedPrimary;
                if (isPrimary) matchedPrimary = true;
            }
            else
            {
                tone = CredentialPoolAccountTone.Ready;
                isPrimary = !matchedPrimary;
                if (isPrimary) matchedPrimary = true;
            }

            var parts = new List<string>();
            if (isExpired)
                parts.Add("Sign-in expired");
            else if (isLimited)
            {
                if (usage?.ResetsAt is { } ur && ur > clock)
                    parts.Add($"Cooling down · resets {UsageDates.Until(ur, clock)}");
                else if (tightest?.Window.ResetsAt is { } wr && wr > clock)
                    parts.Add($"Used up · resets {UsageDates.Until(wr, clock)}");
                else
                    parts.Add("Cooling down");
            }
            else if (tightest is { } t)
            {
                var line = $"{ShortWindowTitle(t.Window.Label)} {UsageLimitsModel.Percent(t.Left)} left";
                if (t.Window.ResetsAt is { } wr && wr > clock)
                    line += $" · resets {UsageDates.Until(wr, clock)}";
                parts.Add(line);
            }
            else
                parts.Add(isPrimary && ordered.Count > 1 ? "Active" : "Ready");

            parts.Add(entry.TokenPreview.Length > 0 ? entry.TokenPreview : SourceLabel(entry));

            result.Add(new CredentialPoolAccountView(
                Entry: entry,
                DisplayName: name,
                KindBadge: kindBadge,
                DetailLine: string.Join(" · ", parts),
                Tone: tone,
                LeftFraction: tightest?.Left,
                IsPrimary: isPrimary));
        }
        return result;
    }

    public static string? ProviderListBadge(int accountCount) =>
        accountCount > 1 ? $"{accountCount} accounts · Auto-switch" : null;

    public static string SectionFooter(string providerName, int count, string hostPhrase) => count switch
    {
        0 => $"Add accounts or API keys for {providerName}. With two or more, Hermes jumps to the next one automatically when one hits a limit.",
        1 => $"Add a second {providerName} account and Hermes will automatically jump to it if this one runs out. Stored on {hostPhrase}.",
        _ => $"Hermes automatically jumps to the next healthy account if one hits a rate limit or quota. Stored on {hostPhrase}.",
    };
}

/// REST client for `/api/credentials/pool` and `/api/model/options` usage overlay.
public interface ICredentialPoolApi
{
    Task<IReadOnlyList<CredentialPoolProvider>> ListPoolsAsync(CancellationToken ct = default);
    Task<CredentialPoolAddResult> AddApiKeyAsync(string provider, string apiKey, string? label = null, CancellationToken ct = default);
    Task<CredentialPoolRemoveResult> RemoveEntryAsync(string provider, int index, CancellationToken ct = default);
    Task<ModelOptions?> LoadUsageCatalogAsync(CancellationToken ct = default);
}

public sealed class CredentialPoolApi(GatewaySession session, string? profile = null) : ICredentialPoolApi
{
    private IEnumerable<KeyValuePair<string, string>>? Query =>
        string.IsNullOrEmpty(profile) ? null : [new("profile", profile)];

    public async Task<IReadOnlyList<CredentialPoolProvider>> ListPoolsAsync(CancellationToken ct = default)
    {
        var json = await session.GetJsonAsync("/api/credentials/pool", Query, ct: ct);
        return CredentialPoolProvider.ParseList(json);
    }

    public async Task<CredentialPoolAddResult> AddApiKeyAsync(string provider, string apiKey, string? label = null, CancellationToken ct = default)
    {
        var body = new JsonObject
        {
            ["provider"] = provider,
            ["api_key"] = apiKey,
        };
        var trimmed = (label ?? "").Trim();
        if (trimmed.Length > 0) body["label"] = trimmed;
        var a = await session.SendAsync(HttpMethod.Post, "/api/credentials/pool", Query, body, ct: ct);
        var answer = a.Ok && a.Body.Length == 0 ? new JsonObject() : GatewaySession.Require(a);
        if (answer is JsonObject o && o.Bool("ok") == false) throw new SettingsSaveRefused();
        return CredentialPoolAddResult.Parse(answer);
    }

    public async Task<CredentialPoolRemoveResult> RemoveEntryAsync(string provider, int index, CancellationToken ct = default)
    {
        var path = $"/api/credentials/pool/{Uri.EscapeDataString(provider)}/{index}";
        var a = await session.SendAsync(HttpMethod.Delete, path, Query, ct: ct);
        var answer = a.Ok && a.Body.Length == 0 ? new JsonObject() : GatewaySession.Require(a);
        if (answer is JsonObject o && o.Bool("ok") == false) throw new SettingsSaveRefused();
        return CredentialPoolRemoveResult.Parse(answer);
    }

    public async Task<ModelOptions?> LoadUsageCatalogAsync(CancellationToken ct = default)
    {
        var q = new List<KeyValuePair<string, string>> { new("explicit_only", "1") };
        if (!string.IsNullOrEmpty(profile)) q.Add(new("profile", profile));
        try
        {
            var json = await session.GetJsonAsync("/api/model/options", q, ct: ct);
            return ModelOptions.Parse(json);
        }
        catch (Exception)
        {
            return null;
        }
    }
}
