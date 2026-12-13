using System.Globalization;
using System.Text.Json.Nodes;
using Hermes.Core.Rpc;
using Hermes.Core.Shell;
using Xunit;

namespace Hermes.Core.Tests;

public class StatusBarTests
{
    [Fact]
    public void FormatContext_FormatsEstimatedAndExactTokenCounts()
    {
        var estimated = new SessionUsageSnapshot(
            ContextUsed: 127_500,
            ContextMax: 1_000_000,
            ContextPercent: 12.4,
            ContextEstimated: true,
            CacheHitPct: null,
            CacheWarmUntil: null,
            Model: null);
        var seg = StatusBarFormatter.FormatContext(estimated);
        Assert.NotNull(seg);
        Assert.Equal("~127.5k/1M (~12%)", seg.Text);
        Assert.Contains("127,500", seg.Tooltip);
        Assert.Contains("1,000,000", seg.Tooltip);

        var exact = new SessionUsageSnapshot(200_000, 1_000_000, null, false, null, null, null);
        var exactSeg = StatusBarFormatter.FormatContext(exact);
        Assert.NotNull(exactSeg);
        Assert.Equal("200k/1M (20%)", exactSeg.Text);

        Assert.Null(StatusBarFormatter.FormatContext(new SessionUsageSnapshot(100, 0, null, false, null, null, null)));
        Assert.Null(StatusBarFormatter.FormatContext(null));
    }

    [Fact]
    public void CacheCountdown_ReanchorsOnEachMessageAndStopsWhenExpired()
    {
        var t0 = DateTimeOffset.FromUnixTimeSeconds(1_760_000_000);
        var warmFirst = t0.ToUnixTimeSeconds() + 29 * 60 + 20;

        var firstPayload = new JsonObject
        {
            ["context_used"] = 127_500,
            ["context_max"] = 1_000_000,
            ["context_estimated"] = true,
            ["cache_hit_pct"] = 95,
            ["cache_warm_until"] = warmFirst,
        };

        var snap = SessionUsageSnapshot.Merge(null, firstPayload);
        Assert.NotNull(snap);

        var live = StatusBarFormatter.FormatCacheCountdown(snap.CacheWarmUntil, t0, CultureInfo.InvariantCulture);
        Assert.NotNull(live);
        Assert.Equal("Cache live · 29m", live.Text);
        Assert.Contains("prompt cache is live until", live.Tooltip);
        Assert.Contains("reduce cost and start faster", live.Tooltip);

        // Two minutes of quiet ticks down from 29m to 27m.
        var afterQuiet = StatusBarFormatter.FormatCacheCountdown(snap.CacheWarmUntil, t0.AddMinutes(2), CultureInfo.InvariantCulture);
        Assert.NotNull(afterQuiet);
        Assert.Equal("Cache live · 27m", afterQuiet.Text);

        // Sending a new message re-anchors the TTL forward again to ~29m.
        var reanchoredAt = t0.AddMinutes(2);
        var reanchorPayload = new JsonObject
        {
            ["usage"] = new JsonObject
            {
                ["context_used"] = 141_400,
                ["context_max"] = 1_000_000,
                ["cache_warm_until"] = reanchoredAt.ToUnixTimeSeconds() + 29 * 60 + 15,
            },
        };
        snap = SessionUsageSnapshot.Merge(snap, reanchorPayload);
        Assert.NotNull(snap);
        Assert.Equal(141_400, snap.ContextUsed);
        Assert.Equal(95, snap.CacheHitPct);

        var afterMessage = StatusBarFormatter.FormatCacheCountdown(snap.CacheWarmUntil, reanchoredAt, CultureInfo.InvariantCulture);
        Assert.NotNull(afterMessage);
        Assert.Equal("Cache live · 29m", afterMessage.Text);

        // When silent past expiry, never fabricate a countdown.
        Assert.Null(StatusBarFormatter.FormatCacheCountdown(snap.CacheWarmUntil, reanchoredAt.AddMinutes(31), CultureInfo.InvariantCulture));
        Assert.Null(StatusBarFormatter.FormatCacheCountdown(null, reanchoredAt, CultureInfo.InvariantCulture));
    }

    [Fact]
    public void FormatCacheHitRate_FormatsPercentageAndCostTooltip()
    {
        var snap = new SessionUsageSnapshot(null, null, null, false, 94.8, null, null);
        var seg = StatusBarFormatter.FormatCacheHitRate(snap);
        Assert.NotNull(seg);
        Assert.Equal("95%", seg.Text);
        Assert.Contains("Prompt cache hit rate this session", seg.Tooltip);
        Assert.Contains("higher is cheaper", seg.Tooltip);

        Assert.Null(StatusBarFormatter.FormatCacheHitRate(new SessionUsageSnapshot(100, 1000, null, false, null, null, null)));
    }

    [Fact]
    public void HostRam_ParsesRealStatusFieldsAndReturnsNullWhenAbsent()
    {
        var emptyStatus = new JsonObject
        {
            ["version"] = "1.0.0",
            ["gateway_running"] = true,
        };
        Assert.Null(HostRamSnapshot.TryParseFromStatus(emptyStatus));

        var withRam = new JsonObject
        {
            ["version"] = "1.0.0",
            ["host_ram_used_gb"] = 8,
            ["host_ram_total_gb"] = 15,
        };
        var ram = HostRamSnapshot.TryParseFromStatus(withRam);
        Assert.NotNull(ram);
        var seg = StatusBarFormatter.FormatHostRam(ram);
        Assert.NotNull(seg);
        Assert.Equal("8G/15G", seg.Text);

        var withBytes = new JsonObject
        {
            ["system"] = new JsonObject
            {
                ["memory_used_bytes"] = 8L * 1024L * 1024L * 1024L,
                ["memory_total_bytes"] = 16L * 1024L * 1024L * 1024L,
            },
        };
        var byteSeg = StatusBarFormatter.FormatHostRam(HostRamSnapshot.TryParseFromStatus(withBytes));
        Assert.NotNull(byteSeg);
        Assert.Equal("8G/16G", byteSeg.Text);
    }

    [Fact]
    public void ConnectionFolderAndVersions_FormatCleanly()
    {
        var conn = StatusBarFormatter.FormatConnection("gateway.example.com:9119", ConnectionState.Open);
        Assert.Equal("gateway.example.com:9119 · Backend ready", conn.Text);
        Assert.Equal(ConnectionState.Open, conn.State);

        var folder = StatusBarFormatter.FormatFolder("/home/otto/workspace/");
        Assert.NotNull(folder);
        Assert.Equal("workspace", folder.Text);
        Assert.Contains("/home/otto/workspace/", folder.Tooltip);

        var versions = StatusBarFormatter.FormatVersions("1.0.3", clientUpdate: true, "1.0.0", backendUpdate: false);
        Assert.NotNull(versions);
        Assert.Equal("client v1.0.3 · backend v1.0.0 (update)", versions.Value.Text);
        Assert.True(versions.Value.HasUpdate);

        var upToDate = StatusBarFormatter.FormatVersions("v1.0.3", false, "v1.0.0", false);
        Assert.NotNull(upToDate);
        Assert.Equal("client v1.0.3 · backend v1.0.0", upToDate.Value.Text);
        Assert.False(upToDate.Value.HasUpdate);
    }
}
