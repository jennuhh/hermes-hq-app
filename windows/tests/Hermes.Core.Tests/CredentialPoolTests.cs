using System.Net;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Composer;
using Hermes.Core.Net;
using Hermes.Core.Settings;

namespace Hermes.Core.Tests;

/// Multi-account credential pools (HermesKit/Settings/CredentialPool.swift, windows/src/Hermes.Core/Settings/CredentialPool.cs):
/// parsing `/api/credentials/pool`, merging live usage accounts, strategy persistence, shell-safe CLI command sanitization,
/// Settings search discovery, and REST API round-trips.
public class CredentialPoolTests
{
    private sealed class PoolHandler : HttpMessageHandler
    {
        public readonly List<(string Method, string Path, string Body)> Requests = [];
        public JsonObject PoolResponse = new()
        {
            ["providers"] = new JsonArray
            {
                new JsonObject
                {
                    ["provider"] = "anthropic",
                    ["entries"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["index"] = 1, ["id"] = "acc1", ["label"] = "Personal",
                            ["auth_type"] = "oauth", ["source"] = "manual:hermes_pkce",
                            ["priority"] = 0, ["last_status"] = "ok", ["request_count"] = 24,
                            ["token_preview"] = "…a1b2", ["has_refresh"] = true,
                        },
                        new JsonObject
                        {
                            ["index"] = 2, ["id"] = "acc2", ["label"] = "Work",
                            ["auth_type"] = "oauth", ["source"] = "manual:hermes_pkce",
                            ["priority"] = 1, ["last_status"] = "ok", ["request_count"] = 8,
                            ["token_preview"] = "…c3d4", ["has_refresh"] = true,
                        },
                    },
                },
            },
        };

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var body = request.Content == null ? "" : await request.Content.ReadAsStringAsync(ct);
            var path = request.RequestUri!.AbsolutePath;
            lock (Requests) Requests.Add((request.Method.Method, path, body));
            if (request.Method == HttpMethod.Get && path == "/api/credentials/pool")
                return Json(200, PoolResponse.DeepClone());
            if (request.Method == HttpMethod.Post && path == "/api/credentials/pool")
                return Json(200, new JsonObject { ["ok"] = true, ["provider"] = "anthropic", ["count"] = 3 });
            if (request.Method == HttpMethod.Delete && path == "/api/credentials/pool/anthropic/2")
                return Json(200, new JsonObject { ["ok"] = true, ["provider"] = "anthropic", ["count"] = 1, ["cleaned"] = new JsonArray(), ["hints"] = new JsonArray() });
            return Json(404, new JsonObject { ["detail"] = "Not Found" });
        }

        private static HttpResponseMessage Json(int status, JsonNode body) =>
            new((HttpStatusCode)status) { Content = new StringContent(body.ToJsonString(), System.Text.Encoding.UTF8, "application/json") };
    }

    private static (CredentialPoolApi Api, PoolHandler Handler) MakeApi()
    {
        var handler = new PoolHandler();
        var session = new GatewaySession(GatewayAddress.Validated("http://127.0.0.1:9"),
            new StoredAccount("http://127.0.0.1:9", "qa"), new MemoryTokenStore(), handler);
        return (new CredentialPoolApi(session), handler);
    }

    [Fact]
    public async Task ListsAddsAndRemovesPoolEntriesOverRest()
    {
        var (api, handler) = MakeApi();
        var pools = await api.ListPoolsAsync();
        var claude = Assert.Single(pools);
        Assert.Equal("anthropic", claude.Provider);
        Assert.Equal(2, claude.Entries.Count);
        Assert.Equal("Personal", claude.Entries[0].Label);
        Assert.True(claude.Entries[0].IsOAuth);

        var added = await api.AddApiKeyAsync("anthropic", "sk-ant-api03-test", "Backup Key");
        Assert.True(added.Ok);
        Assert.Equal(3, added.Count);
        var post = Assert.Single(handler.Requests, r => r.Method == "POST");
        Assert.Contains("\"provider\":\"anthropic\"", post.Body);
        Assert.Contains("\"label\":\"Backup Key\"", post.Body);

        var removed = await api.RemoveEntryAsync("anthropic", 2);
        Assert.True(removed.Ok);
        Assert.Equal(1, removed.Count);
        Assert.Contains(handler.Requests, r => r.Method == "DELETE" && r.Path == "/api/credentials/pool/anthropic/2");
    }

    [Fact]
    public void MergesUsageAndPromotesHealthySpareToActive()
    {
        var now = new DateTimeOffset(2026, 11, 28, 12, 0, 0, TimeSpan.Zero);
        var entries = new[]
        {
            new CredentialPoolEntry(1, "acc1", "Personal", "oauth", "manual:hermes_pkce", 0, "exhausted", 40, "…a1b2", true),
            new CredentialPoolEntry(2, "acc2", "Work", "oauth", "manual:hermes_pkce", 1, "ok", 10, "…c3d4", true),
        };
        var usage = new[]
        {
            new UsageAccount("acc1", "Personal", [new UsageWindow("Current session", 100, now.AddHours(2))], UsageAccountState.Limited, now.AddHours(2)),
            new UsageAccount("acc2", "Work", [new UsageWindow("Current session", 18, now.AddHours(4))], UsageAccountState.Ready, null),
        };

        var views = CredentialPoolSupport.AccountViews("anthropic", entries, usage, now);
        Assert.Equal(2, views.Count);

        Assert.Equal(CredentialPoolAccountTone.Limited, views[0].Tone);
        Assert.False(views[0].IsPrimary);
        Assert.Contains("Cooling down", views[0].DetailLine);

        Assert.Equal(CredentialPoolAccountTone.Ready, views[1].Tone);
        Assert.True(views[1].IsPrimary);
        Assert.Contains("Session 82% left", views[1].DetailLine);
        Assert.Equal("Claude", views[1].KindBadge);
    }

    [Fact]
    public void SanitizesLabelsAndTerminalCommands()
    {
        Assert.Equal("hermes auth add anthropic --type oauth --label Work",
            CredentialPoolSupport.OAuthAddCommand("anthropic", "Work"));
        Assert.Equal("hermes auth add anthropic --type oauth --label 'Team Claude'",
            CredentialPoolSupport.OAuthAddCommand("anthropic", "Team Claude"));
        Assert.Equal("hermes auth add anthropic --type oauth",
            CredentialPoolSupport.OAuthAddCommand("claude-subscription", "   "));

        var hostile = CredentialPoolSupport.OAuthAddCommand("anthropic", "Work; rm -rf / && $(whoami)");
        Assert.DoesNotContain(";", hostile);
        Assert.DoesNotContain("&", hostile);
        Assert.DoesNotContain("$", hostile);
        Assert.DoesNotContain("(", hostile);
        Assert.DoesNotContain("/", hostile);

        Assert.Null(CredentialPoolSupport.SanitizeTerminalCommand("hermes auth add anthropic\nrm -rf /"));
        Assert.Equal("hermes auth add anthropic --type oauth",
            CredentialPoolSupport.SanitizeTerminalCommand("  hermes auth add anthropic --type oauth  "));
    }

    [Fact]
    public void StrategyReadsFromConfigAndDefaultsToFillFirst()
    {
        Assert.Equal(CredentialPoolStrategy.FillFirst, CredentialPoolSupport.Strategy("anthropic", null));
        var config = JsonNode.Parse("""{"credential_pool_strategies":{"anthropic":"round_robin","openrouter":"least_used"}}""");
        Assert.Equal(CredentialPoolStrategy.RoundRobin, CredentialPoolSupport.Strategy("anthropic", config));
        Assert.Equal(CredentialPoolStrategy.LeastUsed, CredentialPoolSupport.Strategy("openrouter", config));
        Assert.Equal(CredentialPoolStrategy.FillFirst, CredentialPoolSupport.Strategy("openai", config));
        Assert.Equal("credential_pool_strategies.anthropic", CredentialPoolSupport.StrategyConfigKey("claude-code"));
    }

    [Fact]
    public void SettingsSearchFindsProviderAccounts()
    {
        var claudeHits = SettingsSearch.Results("claude accounts", SettingsSearch.Index);
        var entry = Assert.Single(claudeHits, e => e.Target == "provider-accounts");
        Assert.Equal(SettingsCategory.Accounts, SettingsSearch.Category(entry.Target));

        var spareHits = SettingsSearch.Results("second account", SettingsSearch.Index);
        Assert.Contains(spareHits, e => e.Target == "provider-accounts");
    }
}
