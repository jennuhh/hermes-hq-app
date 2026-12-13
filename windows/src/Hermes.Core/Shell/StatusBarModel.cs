using System.Globalization;
using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.Net;
using Hermes.Core.Rpc;

namespace Hermes.Core.Shell;

/// Live per-chat usage, context window, and prompt-cache state parsed from `session.info`, `session.usage`,
/// and `message.complete` payloads for the bottom status bar.
public sealed record SessionUsageSnapshot(
    long? ContextUsed,
    long? ContextMax,
    double? ContextPercent,
    bool ContextEstimated,
    double? CacheHitPct,
    double? CacheWarmUntil,
    string? Model)
{
    private static long? NonNegInt(JsonNode? node, string key) =>
        node.Num(key) is { } n && double.IsFinite(n) && n >= 0 ? (long)Math.Round(n) : null;

    private static double? FiniteNum(JsonNode? node, string key) =>
        node.Num(key) is { } n && double.IsFinite(n) ? n : null;

    public static SessionUsageSnapshot? Parse(JsonNode? payload)
    {
        if (payload == null) return null;
        var u = payload.Obj("usage") ?? payload as JsonObject;
        if (u == null) return null;

        var used = NonNegInt(u, "context_used") ?? NonNegInt(payload, "context_used");
        var max = NonNegInt(u, "context_max") ?? NonNegInt(payload, "context_max");
        var pct = FiniteNum(u, "context_percent") ?? FiniteNum(payload, "context_percent");
        var estimated = (u.Bool("context_estimated") ?? payload.Bool("context_estimated")) == true;
        var cacheHit = FiniteNum(u, "cache_hit_pct") ?? FiniteNum(payload, "cache_hit_pct");
        var warmUntil = PromptCacheClock.ExtractWarmUntil(payload);
        var model = payload.Str("model") is { Length: > 0 } pm ? pm
            : u.Str("model") is { Length: > 0 } um ? um : null;

        if (used == null && max == null && pct == null && cacheHit == null && warmUntil == null && model == null)
            return null;

        return new SessionUsageSnapshot(used, max, pct, estimated, cacheHit, warmUntil, model);
    }

    /// Merges an incoming `session.info`, `session.usage`, or `message.complete` payload into the current snapshot.
    /// Prompt-cache expiry is re-anchored via `PromptCacheClock.MergeWarmUntil` so every active turn extends TTL.
    public static SessionUsageSnapshot? Merge(SessionUsageSnapshot? current, JsonNode? payload)
    {
        if (payload == null) return current;
        var incoming = Parse(payload);
        var mergedWarm = PromptCacheClock.MergeWarmUntil(current?.CacheWarmUntil, payload);
        if (incoming == null && mergedWarm == current?.CacheWarmUntil) return current;
        if (current == null)
        {
            return incoming == null
                ? null
                : incoming with { CacheWarmUntil = mergedWarm };
        }
        return new SessionUsageSnapshot(
            ContextUsed: incoming?.ContextUsed ?? current.ContextUsed,
            ContextMax: incoming?.ContextMax ?? current.ContextMax,
            ContextPercent: incoming?.ContextPercent ?? current.ContextPercent,
            ContextEstimated: incoming != null && (incoming.ContextUsed != null || incoming.ContextMax != null || incoming.ContextPercent != null)
                ? incoming.ContextEstimated
                : current.ContextEstimated,
            CacheHitPct: incoming?.CacheHitPct ?? current.CacheHitPct,
            CacheWarmUntil: mergedWarm,
            Model: incoming?.Model ?? current.Model);
    }
}

/// Real backend host RAM reading parsed from `/api/status` when the gateway reports it (never fabricated).
public sealed record HostRamSnapshot(double UsedGb, double TotalGb)
{
    private const double BytesPerGib = 1024.0 * 1024.0 * 1024.0;

    public static HostRamSnapshot? TryParseFromStatus(JsonNode? statusJson)
    {
        if (statusJson is not JsonObject obj) return null;
        return TryRead(obj)
            ?? TryRead(obj.Obj("host"))
            ?? TryRead(obj.Obj("system"))
            ?? TryRead(obj.Obj("memory"))
            ?? TryRead(obj.Obj("ram"));
    }

    private static HostRamSnapshot? TryRead(JsonObject? obj)
    {
        if (obj == null) return null;

        (string Used, string Total, double Scale)[] pairs =
        [
            ("host_ram_used_bytes", "host_ram_total_bytes", 1.0 / BytesPerGib),
            ("ram_used_bytes", "ram_total_bytes", 1.0 / BytesPerGib),
            ("memory_used_bytes", "memory_total_bytes", 1.0 / BytesPerGib),
            ("mem_used_bytes", "mem_total_bytes", 1.0 / BytesPerGib),
            ("host_ram_used_mb", "host_ram_total_mb", 1.0 / 1024.0),
            ("ram_used_mb", "ram_total_mb", 1.0 / 1024.0),
            ("memory_used_mb", "memory_total_mb", 1.0 / 1024.0),
            ("host_ram_used_gb", "host_ram_total_gb", 1.0),
            ("ram_used_gb", "ram_total_gb", 1.0),
            ("memory_used_gb", "memory_total_gb", 1.0),
            ("used_bytes", "total_bytes", 1.0 / BytesPerGib),
            ("used_gb", "total_gb", 1.0),
        ];

        foreach (var (usedKey, totalKey, scale) in pairs)
        {
            if (obj.Num(usedKey) is { } u && double.IsFinite(u) && u >= 0
                && obj.Num(totalKey) is { } t && double.IsFinite(t) && t > 0)
            {
                return new HostRamSnapshot(u * scale, t * scale);
            }
        }
        return null;
    }
}

public sealed record StatusBarSegment(string Text, string Tooltip);

public static class StatusBarFormatter
{
    public static StatusBarSegment? FormatContext(SessionUsageSnapshot? usage)
    {
        if (usage?.ContextMax is not { } max || max <= 0) return null;
        if (usage.ContextUsed is not { } used || used < 0) return null;

        var clampedUsed = Math.Min(used, max);
        var rawPct = usage.ContextPercent is { } p && double.IsFinite(p)
            ? p
            : clampedUsed * 100.0 / max;
        var pct = Math.Clamp((int)Math.Round(rawPct, MidpointRounding.AwayFromZero), 0, 100);
        var prefix = usage.ContextEstimated ? "~" : "";
        var text = $"{prefix}{FormatCompactTokens(clampedUsed)}/{FormatCompactTokens(max)} ({prefix}{pct}%)";
        var tooltip = string.Create(
            CultureInfo.InvariantCulture,
            $"Live context window usage for this chat ({clampedUsed:N0} / {max:N0} tokens, {Math.Clamp(rawPct, 0, 100):0.#}%)");
        return new StatusBarSegment(text, tooltip);
    }

    public static StatusBarSegment? FormatCacheCountdown(double? warmUntil, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        var current = now ?? DateTimeOffset.UtcNow;
        if (warmUntil is not { } until || PromptCacheClock.IsLive(until, current) != true)
            return null;

        var label = PromptCacheClock.Label(until, current);
        if (label == null) return null;
        var untilText = PromptCacheClock.UntilLabel(until, culture);
        var tooltip = $"The prompt cache is live until {untilText} and the next message will reuse it to reduce cost and start faster.";
        return new StatusBarSegment(label, tooltip);
    }

    public static StatusBarSegment? FormatCacheHitRate(SessionUsageSnapshot? usage)
    {
        if (usage?.CacheHitPct is not { } raw || !double.IsFinite(raw) || raw < 0)
            return null;

        var pct = Math.Clamp((int)Math.Round(raw, MidpointRounding.AwayFromZero), 0, 100);
        var text = string.Create(CultureInfo.InvariantCulture, $"{pct}%");
        const string tooltip = "Prompt cache hit rate this session — cached tokens cost less, so higher is cheaper.";
        return new StatusBarSegment(text, tooltip);
    }

    public static (string Text, string Tooltip, ConnectionState State) FormatConnection(string? hostPort, ConnectionState state)
    {
        var stateWords = state switch
        {
            ConnectionState.Open => "Backend ready",
            ConnectionState.Connecting => "Connecting…",
            ConnectionState.SignedOut => "Signed out",
            _ => "Offline",
        };
        var host = hostPort?.Trim();
        var text = string.IsNullOrEmpty(host) ? stateWords : $"{host} · {stateWords}";
        var tooltip = string.IsNullOrEmpty(host)
            ? $"Gateway connection: {stateWords}"
            : $"Connected gateway: {host} ({stateWords})";
        return (text, tooltip, state);
    }

    public static StatusBarSegment? FormatFolder(string? cwd)
    {
        var trimmed = cwd?.Trim().TrimEnd('/', '\\');
        if (string.IsNullOrEmpty(trimmed)) return null;
        var sep = Math.Max(trimmed.LastIndexOf('/'), trimmed.LastIndexOf('\\'));
        var leaf = sep >= 0 && sep + 1 < trimmed.Length ? trimmed[(sep + 1)..] : trimmed;
        if (string.IsNullOrEmpty(leaf)) leaf = trimmed;
        return new StatusBarSegment(leaf, $"Working folder: {cwd}");
    }

    public static StatusBarSegment? FormatHostRam(HostRamSnapshot? ram)
    {
        if (ram == null || ram.TotalGb <= 0 || ram.UsedGb < 0) return null;
        static string FormatGb(double gb)
        {
            var rounded = Math.Round(gb, 1, MidpointRounding.AwayFromZero);
            return Math.Abs(rounded - Math.Round(rounded)) < 0.05 || rounded >= 10
                ? string.Create(CultureInfo.InvariantCulture, $"{Math.Round(gb, MidpointRounding.AwayFromZero):0}G")
                : string.Create(CultureInfo.InvariantCulture, $"{rounded:0.0}G");
        }
        var text = $"{FormatGb(ram.UsedGb)}/{FormatGb(ram.TotalGb)}";
        var tooltip = string.Create(CultureInfo.InvariantCulture, $"Backend host RAM: {ram.UsedGb:0.#} GiB / {ram.TotalGb:0.#} GiB");
        return new StatusBarSegment(text, tooltip);
    }

    public static (string Text, string Tooltip, bool HasUpdate)? FormatVersions(
        string? clientVersion,
        bool clientUpdate,
        string? backendVersion,
        bool backendUpdate)
    {
        static string? Clean(string? v) =>
            string.IsNullOrWhiteSpace(v) ? null : v.Trim().TrimStart('v', 'V');

        var c = Clean(clientVersion);
        var b = Clean(backendVersion);
        if (c == null && b == null) return null;

        var parts = new List<string>(2);
        if (c != null) parts.Add($"client v{c}");
        if (b != null) parts.Add($"backend v{b}");
        var hasUpdate = clientUpdate || backendUpdate;
        var text = string.Join(" · ", parts) + (hasUpdate ? " (update)" : "");

        var tipParts = new List<string>();
        if (c != null) tipParts.Add($"Client v{c}" + (clientUpdate ? " (update available)" : ""));
        if (b != null) tipParts.Add($"Backend v{b}" + (backendUpdate ? " (update available)" : ""));
        var tooltip = string.Join(" · ", tipParts);
        return (text, tooltip, hasUpdate);
    }

    public static string FormatCompactTokens(long tokens)
    {
        if (tokens < 1_000) return tokens.ToString(CultureInfo.InvariantCulture);
        if (tokens < 1_000_000)
        {
            var k = tokens / 1_000.0;
            return k >= 100 && tokens % 1_000 == 0
                ? string.Create(CultureInfo.InvariantCulture, $"{tokens / 1_000}k")
                : FormatScaled(k, "k");
        }
        return FormatScaled(tokens / 1_000_000.0, "M");
    }

    private static string FormatScaled(double value, string suffix)
    {
        var rounded = Math.Round(value, 1, MidpointRounding.AwayFromZero);
        if (Math.Abs(rounded - Math.Round(rounded)) < 0.05)
            return string.Create(CultureInfo.InvariantCulture, $"{(long)Math.Round(rounded)}{suffix}");
        return string.Create(CultureInfo.InvariantCulture, $"{rounded:0.0}{suffix}");
    }
}
