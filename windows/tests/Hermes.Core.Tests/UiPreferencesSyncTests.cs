using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.Insights;
using Hermes.Core.Net;
using Hermes.Core.Settings;
using Xunit;

namespace Hermes.Core.Tests;

public sealed class UiPreferencesSyncTests
{
    private static string TempDir()
    {
        var dir = Path.Combine(Path.GetTempPath(), "hq-uiprefs-test-" + Guid.NewGuid().ToString("n"));
        Directory.CreateDirectory(dir);
        return dir;
    }

    private static List<ModelProviderRow> SampleProviders() =>
    [
        new ModelProviderRow
        {
            Slug = "openai-codex",
            Name = "ChatGPT or Codex Subscription",
            Models = ["gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-sol-fast", "gpt-6.2-astra", "gpt-6-luna"],
            Aliases = ["codex"],
        },
        new ModelProviderRow
        {
            Slug = "openrouter",
            Name = "OpenRouter",
            Models = ["deepseek/deepseek-v4", "qwen/qwen3-coder"],
        },
        new ModelProviderRow
        {
            Slug = "cursor",
            Name = "Cursor Subscription",
            Models = ["composer-2.5", "opus-5.5", "sonnet-5.5"],
        },
    ];

    /// Fake `profiles.list` + `profiles.configure` server with per-key `ui_meta` revisions.
    private sealed class FakeUiMetaServer
    {
        private readonly object _lock = new();
        private readonly Dictionary<string, JsonNode> _meta = new(StringComparer.Ordinal);
        private readonly Dictionary<string, int> _revisions = new(StringComparer.Ordinal);
        public int Writes { get; private set; }

        public void Put(string key, JsonNode value)
        {
            lock (_lock)
            {
                _meta[key] = value.DeepClone();
                _revisions[key] = _revisions.GetValueOrDefault(key) + 1;
            }
        }

        public JsonNode? Get(string key)
        {
            lock (_lock) return _meta.TryGetValue(key, out var v) ? v.DeepClone() : null;
        }

        public Task<JsonNode> HandleAsync(string method, JsonObject parameters, TimeSpan _, CancellationToken __)
        {
            lock (_lock)
            {
                if (method == "profiles.list")
                {
                    var uiMeta = new JsonObject();
                    foreach (var (k, v) in _meta) uiMeta[k] = v.DeepClone();
                    var revs = new JsonObject();
                    foreach (var (k, v) in _revisions) revs[k] = v;
                    var row = new JsonObject
                    {
                        ["name"] = "default",
                        ["is_default"] = true,
                        ["ui_meta"] = uiMeta,
                        ["ui_meta_revisions"] = revs,
                    };
                    return Task.FromResult<JsonNode>(new JsonObject { ["profiles"] = new JsonArray(row) });
                }
                if (method == "profiles.configure")
                {
                    var incoming = parameters.Obj("ui_meta") ?? [];
                    if (parameters.Obj("ui_meta_expected_revisions") is { } expected)
                    {
                        foreach (var (k, _) in incoming)
                        {
                            if ((expected.Int(k) ?? 0) != _revisions.GetValueOrDefault(k))
                                return Task.FromResult<JsonNode>(new JsonObject
                                {
                                    ["applied"] = new JsonObject
                                    {
                                        ["ui_meta"] = false,
                                        ["ui_meta_conflicts"] = new JsonObject { [k] = true },
                                    },
                                });
                        }
                    }
                    var applied = new JsonObject();
                    foreach (var (k, v) in incoming)
                    {
                        if (v == null) continue;
                        _meta[k] = v.DeepClone();
                        _revisions[k] = _revisions.GetValueOrDefault(k) + 1;
                        applied[k] = _revisions[k];
                    }
                    Writes++;
                    return Task.FromResult<JsonNode>(new JsonObject
                    {
                        ["applied"] = new JsonObject
                        {
                            ["ui_meta"] = true,
                            ["ui_meta_revisions"] = applied,
                        },
                    });
                }
                return Task.FromResult<JsonNode>(new JsonObject());
            }
        }
    }

    // ------------------------------------------------------------------ 1. Cross-bot favorites consistency

    [Fact]
    public void HiddenModelsStillResolveIdenticalFavoritesAcrossBotsAndDefaultProfile()
    {
        var saved = ProviderPrefs.Active;
        try
        {
            var pp = new ProviderPrefs();
            pp.SetHidden(true, "openai-codex", "gpt-6.1-terra");
            pp.SetHidden(true, "openai-codex", "gpt-6.2-sol");
            ProviderPrefs.SetActive(pp);

            var cache = new ModelCatalogCache();
            var rawOtto = new ModelOptions(SampleProviders(), "gpt-6.1-terra", "openai-codex");
            var rawHerald = new ModelOptions(SampleProviders(), "gpt-6.2-astra", "openai-codex");
            var rawIvy = new ModelOptions(SampleProviders(), "composer-2.5", "cursor");

            var keyOtto = new ModelCatalogCache.Key("acct", "", "rt-1");
            var keyDefaultAlias = new ModelCatalogCache.Key("acct", "default", "rt-2");
            var keyHerald = new ModelCatalogCache.Key("acct", "herald", "rt-3");
            var keyIvy = new ModelCatalogCache.Key("acct", "ivy", "rt-4");

            cache.Store(rawOtto, keyOtto);
            cache.Store(rawHerald, keyHerald);
            cache.Store(rawIvy, keyIvy);

            var favKeys = new[] { "openai-codex::gpt-6.1-terra", "codex::gpt-6.2-sol", "openai-codex::gpt-6.2-astra" };
            var ottoFavs = ModelSheetModel.FavoriteRows(cache.FavoriteCatalog(keyOtto)!, favKeys).Select(m => m.Key).ToList();
            var defaultSiblingFavs = ModelSheetModel.FavoriteRows(cache.SiblingFavoriteCatalog(keyDefaultAlias)!, favKeys).Select(m => m.Key).ToList();
            var heraldFavs = ModelSheetModel.FavoriteRows(cache.FavoriteCatalog(keyHerald)!, favKeys).Select(m => m.Key).ToList();
            var ivyFavs = ModelSheetModel.FavoriteRows(cache.FavoriteCatalog(keyIvy)!, favKeys).Select(m => m.Key).ToList();

            var expected = new[]
            {
                "openai-codex::gpt-6.1-terra",
                "openai-codex::gpt-6.2-sol",
                "openai-codex::gpt-6.2-astra",
            };
            Assert.Equal(expected, ottoFavs);
            Assert.Equal(expected, defaultSiblingFavs);
            Assert.Equal(expected, heraldFavs);
            Assert.Equal(expected, ivyFavs);

            // Regular catalog shortlist still hides hidden models on bots that aren't currently using them.
            var heraldVisibleCodex = cache.Cached(keyHerald)!.Row("openai-codex")!.Models;
            Assert.DoesNotContain("gpt-6.1-terra", heraldVisibleCodex);
            Assert.DoesNotContain("gpt-6.2-sol", heraldVisibleCodex);
            Assert.Contains("gpt-6.2-astra", heraldVisibleCodex);
        }
        finally
        {
            ProviderPrefs.SetActive(saved);
        }
    }

    // ------------------------------------------------------------------ 2. File store

    [Fact]
    public void FileStorePreservesUnrelatedKeysNormalizesProfileRootAndRecoversCorruptAndStaleLocks()
    {
        var dir = TempDir();
        try
        {
            // Profile-root normalization: `<root>/profiles/otto` -> `<root>/ui-preferences.json`.
            var profileDir = Path.Combine(dir, "profiles", "otto");
            Directory.CreateDirectory(profileDir);
            var resolved = UiPreferencesFileStore.StoreFile(profileDir);
            Assert.Equal(Path.Combine(dir, UiPreferencesFileStore.FileName), resolved);

            // Write unrelated Desktop keys + favorites.
            var snap1 = UiPreferencesFileStore.Write(new Dictionary<string, string?>
            {
                ["hermes.desktop.theme"] = "obsidian",
                ["hermes.desktop.sidebar-width"] = "280",
                [UiPreferencesKeys.FavoriteModels] = """["openai-codex::gpt-6.1-terra"]""",
            }, seed: false, resolved);
            Assert.True(snap1.Exists);
            Assert.Equal(1, snap1.Revision);
            Assert.NotEmpty(snap1.Generation);

            // Updating favorites must preserve unrelated Desktop keys and generation.
            var snap2 = UiPreferencesFileStore.Write(new Dictionary<string, string?>
            {
                [UiPreferencesKeys.FavoriteModels] = """["openai-codex::gpt-6.1-terra","cursor::composer-2.5"]""",
            }, seed: false, resolved);
            Assert.Equal(2, snap2.Revision);
            Assert.Equal(snap1.Generation, snap2.Generation);
            Assert.Equal("obsidian", snap2.Values["hermes.desktop.theme"]);
            Assert.Equal("280", snap2.Values["hermes.desktop.sidebar-width"]);

            // Invalid prefix rejected.
            Assert.Throws<UiPreferencesFileException>(() =>
                UiPreferencesFileStore.Write(new Dictionary<string, string?> { ["evil.key"] = "1" }, seed: false, resolved));

            // Stale lock recovery (> 10s old).
            var lockDir = resolved + ".lock";
            Directory.CreateDirectory(lockDir);
            File.WriteAllText(Path.Combine(lockDir, "owner"), "99999-stale");
            Directory.SetLastWriteTimeUtc(lockDir, DateTime.UtcNow.AddSeconds(-30));

            var snap3 = UiPreferencesFileStore.Write(new Dictionary<string, string?>
            {
                [UiPreferencesKeys.CollapsedProviders] = """["openrouter"]""",
            }, seed: false, resolved);
            Assert.Equal(3, snap3.Revision);
            Assert.False(Directory.Exists(lockDir));

            // Corrupt JSON recovery backs up `.corrupt-*` and writes clean file.
            File.WriteAllText(resolved, "{not valid json");
            var snap4 = UiPreferencesFileStore.Write(new Dictionary<string, string?>
            {
                [UiPreferencesKeys.FavoriteModels] = """["cursor::composer-2.5"]""",
            }, seed: false, resolved);
            Assert.True(snap4.Exists);
            Assert.Contains(Directory.GetFiles(dir), f => Path.GetFileName(f).StartsWith("ui-preferences.json.corrupt-", StringComparison.Ordinal));
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    // ------------------------------------------------------------------ 3. Desktop visibility translation

    [Fact]
    public void DesktopVisibilityRoundTripsWithProviderPrefs()
    {
        var providers = SampleProviders();
        var desktopVisible = new HashSet<string>(StringComparer.Ordinal)
        {
            "openai-codex::gpt-6.1-terra",
            "openai-codex::gpt-6.2-sol",
            "openrouter::",
            "cursor::composer-2.5",
            "cursor::opus-5.5",
            "cursor::sonnet-5.5",
        };
        var desktopKnown = new HashSet<string>(StringComparer.Ordinal)
        {
            "openai-codex::gpt-6.1-terra",
            "openai-codex::gpt-6.2-sol",
            "openai-codex::gpt-6-luna",
            "openrouter::deepseek/deepseek-v4",
            "openrouter::qwen/qwen3-coder",
            "cursor::composer-2.5",
            "cursor::opus-5.5",
            "cursor::sonnet-5.5",
        };

        var prefs = new ProviderPrefs();
        prefs.SetProviderName("My Codex", "openai-codex");
        DesktopModelVisibility.ApplyToProviderPrefs(desktopVisible, desktopKnown, null, providers, prefs);

        Assert.True(prefs.IsOff("openrouter"));
        Assert.False(prefs.IsOff("openai-codex"));
        Assert.False(prefs.IsHidden("openai-codex", "gpt-6.1-terra"));
        Assert.False(prefs.IsHidden("openai-codex", "gpt-6.2-sol"));
        Assert.False(prefs.IsHidden("openai-codex", "gpt-6.2-sol-fast"));
        Assert.False(prefs.IsHidden("openai-codex", "gpt-6.2-astra")); // unseen defaults visible
        Assert.True(prefs.IsHidden("openai-codex", "gpt-6-luna"));
        Assert.Equal("My Codex", prefs.ProviderName("openai-codex"));

        var (exportedVis, exportedKnown) = DesktopModelVisibility.ExportFromProviderPrefs(prefs, providers, desktopVisible, desktopKnown);
        Assert.Equal(
            new HashSet<string>(StringComparer.Ordinal)
            {
                "openai-codex::gpt-6.1-terra",
                "openai-codex::gpt-6.2-sol",
                "openai-codex::gpt-6.2-astra",
                "openrouter::",
                "cursor::composer-2.5",
                "cursor::opus-5.5",
                "cursor::sonnet-5.5",
            },
            exportedVis);
        Assert.Contains("openai-codex::gpt-6.2-astra", exportedKnown!);
    }

    // ------------------------------------------------------------------ 4. HTTP /api/ui-preferences + 404 backoff

    [Fact]
    public async Task GatewayHttpChannelSyncsBidirectionallyAndDisablesAfter404()
    {
        var dir = TempDir();
        try
        {
            var storeFile = Path.Combine(dir, UiPreferencesFileStore.FileName);
            UiPreferencesFileStore.Write(new Dictionary<string, string?>
            {
                [UiPreferencesKeys.FavoriteModels] = """["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol"]""",
                [UiPreferencesKeys.CollapsedProviders] = """["openrouter"]""",
                [UiPreferencesKeys.ModelPresets] = """{"openai-codex::gpt-6.1-terra":{"effort":"high","fast":true,"serviceTier":"priority"}}""",
                [UiPreferencesKeys.VisibleModels] = """["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openrouter::","cursor::composer-2.5"]""",
                [UiPreferencesKeys.KnownModels] = """["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openai-codex::gpt-6.2-astra","openai-codex::gpt-6-luna","openrouter::deepseek/deepseek-v4","cursor::composer-2.5","cursor::opus-5.5","cursor::sonnet-5.5"]""",
            }, seed: false, storeFile);

            var headers = new HttpResponseMessage().Headers;
            var channel = new GatewayUiPreferencesChannel("https://otto.example.com|me", (method, path, body, _, _) =>
            {
                if (path != "/api/ui-preferences")
                    return Task.FromResult(new HttpAnswer(404, "{}", headers));
                UiPreferencesSnapshot snap;
                if (method == HttpMethod.Get)
                {
                    snap = UiPreferencesFileStore.Read(storeFile);
                }
                else
                {
                    var changes = new Dictionary<string, string?>(StringComparer.Ordinal);
                    foreach (var (k, v) in body?.Obj("values") ?? [])
                        changes[k] = J.AsString(v);
                    var seed = body?.Bool("seed") ?? false;
                    snap = UiPreferencesFileStore.Write(changes, seed, storeFile);
                }
                var vals = new JsonObject();
                foreach (var (k, v) in snap.Values) vals[k] = v;
                var json = new JsonObject
                {
                    ["exists"] = snap.Exists,
                    ["generation"] = snap.Generation,
                    ["revision"] = snap.Revision,
                    ["values"] = vals,
                };
                return Task.FromResult(new HttpAnswer(200, json.ToJsonString(), headers));
            });

            var accountId = "https://otto.example.com|me";
            var store = new MemoryStore();
            var modelPrefs = new ModelPrefs(accountId, store);
            var providerPrefs = new ProviderPrefsStore(Path.Combine(dir, "pp"));
            providerPrefs.Load(accountId);
            var cache = new ModelCatalogCache();
            cache.Store(new ModelOptions(SampleProviders()), new(accountId, "", "global"));

            using var sync = new UiPreferencesSync(accountId, modelPrefs, providerPrefs, cache, store, httpChannel: channel)
            {
                Debounce = TimeSpan.FromHours(1),
            };
            await sync.PullNowAsync(force: true);

            Assert.True(sync.GatewaySupported);
            Assert.Equal(["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol"], modelPrefs.Favorites);
            Assert.Equal(new HashSet<string> { "openrouter" }, modelPrefs.FoldedProviders);
            Assert.Equal(new ModelPreset("high", true), modelPrefs.Preset("openai-codex", "gpt-6.1-terra"));
            Assert.True(providerPrefs.Current.IsOff("openrouter"));
            Assert.True(providerPrefs.Current.IsHidden("cursor", "opus-5.5"));
            Assert.False(providerPrefs.Current.IsHidden("cursor", "composer-2.5"));

            modelPrefs.ToggleFavorite("cursor", "composer-2.5");
            providerPrefs.Update(p => p.SetOff(false, "openrouter"));
            await sync.FlushNowAsync();

            var disk = UiPreferencesFileStore.Read(storeFile);
            Assert.Equal(
                ["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol", "cursor::composer-2.5"],
                UiPreferencesMerge.DecodeStringArray(disk.Values[UiPreferencesKeys.FavoriteModels]));
            var diskVis = UiPreferencesMerge.DecodeVisibilitySet(disk.Values[UiPreferencesKeys.VisibleModels])!;
            Assert.DoesNotContain("openrouter::", diskVis);
            Assert.Contains("openrouter::deepseek/deepseek-v4", diskVis);

            // 404 gateway disables HTTP channel after a single probe.
            var probes = 0;
            var oldChannel = new GatewayUiPreferencesChannel("http://example.com:9119|me", (_, _, _, _, _) =>
            {
                probes++;
                return Task.FromResult(new HttpAnswer(404, "Not Found", headers));
            });
            using var oldSync = new UiPreferencesSync("http://example.com:9119|me",
                new ModelPrefs("http://example.com:9119|me", new MemoryStore()),
                new ProviderPrefsStore(Path.Combine(dir, "pp2")),
                cache, new MemoryStore(), httpChannel: oldChannel);
            await oldSync.PullNowAsync(force: true);
            await oldSync.PullNowAsync(force: true);
            Assert.False(oldSync.GatewaySupported);
            Assert.Equal(1, probes);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    // ------------------------------------------------------------------ 5. Full bridge: Desktop <-> Windows HQ <-> ui_meta <-> Mobile HQ

    [Fact]
    public async Task LocalDesktopFileBridgesThroughWindowsToSecondHqDevicePreservingUnrelatedSettings()
    {
        var dir = TempDir();
        try
        {
            var desktopDir = Path.Combine(dir, "hermes-home");
            Directory.CreateDirectory(desktopDir);
            var desktopFile = Path.Combine(desktopDir, UiPreferencesFileStore.FileName);
            UiPreferencesFileStore.Write(new Dictionary<string, string?>
            {
                ["hermes.desktop.theme"] = "aurora",
                [UiPreferencesKeys.FavoriteModels] = """["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol"]""",
                [UiPreferencesKeys.VisibleModels] = """["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openrouter::","cursor::composer-2.5"]""",
                [UiPreferencesKeys.KnownModels] = """["openai-codex::gpt-6.1-terra","openai-codex::gpt-6.2-sol","openai-codex::gpt-6.2-astra","openai-codex::gpt-6-luna","openrouter::deepseek/deepseek-v4","cursor::composer-2.5","cursor::opus-5.5","cursor::sonnet-5.5"]""",
            }, seed: false, desktopFile);

            var server = new FakeUiMetaServer();
            // Pre-seed an unrelated Swift app setting (theme skin) on the gateway to prove Windows never wipes it!
            server.Put("hermes-hq-sync.settings", new JsonObject
            {
                ["v"] = 1,
                ["at"] = 1000,
                ["by"] = "iPhone",
                ["data"] = new JsonObject
                {
                    ["hqn.theme.skin"] = new JsonObject
                    {
                        ["at"] = 1000,
                        ["v"] = new JsonObject { ["s"] = "midnight" },
                    },
                },
            });

            var accountId = "http://example.com:9119|me";

            // Device A: Windows PC with local `~/.hermes/ui-preferences.json` + Gateway ui_meta sync.
            var winStore = new MemoryStore();
            var winPrefs = new ModelPrefs(accountId, winStore);
            var winProviders = new ProviderPrefsStore(Path.Combine(dir, "win-pp"));
            winProviders.Load(accountId);
            var winCache = new ModelCatalogCache();
            winCache.Store(new ModelOptions(SampleProviders()), new(accountId, "", "global"));

            using var winGw = new ModelPrefsGatewaySync(server.HandleAsync, accountId, winPrefs, winProviders,
                Path.Combine(dir, "win-gw.json")) { Debounce = TimeSpan.FromHours(1) };
            using var winUi = new UiPreferencesSync(accountId, winPrefs, winProviders, winCache, winStore,
                localChannel: new LocalUiPreferencesChannel(desktopDir)) { Debounce = TimeSpan.FromHours(1) };
            winUi.Adopted += () => winGw.MarkLocalChanged();
            winGw.Adopted += () => winUi.LocalChanged();

            // Device B: Second HQ device (representing Mac/iOS using the exact same `ui_meta` format).
            var phoneStore = new MemoryStore();
            var phonePrefs = new ModelPrefs(accountId, phoneStore);
            var phoneProviders = new ProviderPrefsStore(Path.Combine(dir, "phone-pp"));
            phoneProviders.Load(accountId);
            using var phoneGw = new ModelPrefsGatewaySync(server.HandleAsync, accountId, phonePrefs, phoneProviders,
                Path.Combine(dir, "phone-gw.json")) { Debounce = TimeSpan.FromHours(1) };

            // Step 1: Windows pulls from Desktop file and pushes to gateway -> Phone adopts!
            await winUi.PullNowAsync(force: true);
            await winGw.SyncAsync();
            await phoneGw.SyncAsync();

            Assert.Equal(["openai-codex::gpt-6.1-terra", "openai-codex::gpt-6.2-sol"], phonePrefs.Favorites);
            Assert.True(phoneProviders.Current.IsOff("openrouter"));
            Assert.True(phoneProviders.Current.IsHidden("cursor", "opus-5.5"));

            // Verify unrelated Swift setting in `hermes-hq-sync.settings` stayed untouched!
            var gwSettings = server.Get("hermes-hq-sync.settings")!.Obj("data")!;
            Assert.Equal("midnight", gwSettings.Obj("hqn.theme.skin")!.Obj("v")!.Str("s"));

            // Step 2: Concurrent edits! Phone unstars `gpt-6.2-sol` & unhides `cursor::opus-5.5`;
            // meanwhile Windows stars `cursor::composer-2.5` -> 3-way merge keeps BOTH changes and writes back to Desktop!
            phonePrefs.ToggleFavorite("openai-codex", "gpt-6.2-sol");
            phoneProviders.Update(p => p.SetHidden(false, "cursor", "opus-5.5"));
            await phoneGw.SyncAsync();

            winPrefs.ToggleFavorite("cursor", "composer-2.5");
            await winGw.SyncAsync();
            await phoneGw.SyncAsync();
            await winUi.FlushNowAsync();

            Assert.Equal(["openai-codex::gpt-6.1-terra", "cursor::composer-2.5"], winPrefs.Favorites);
            Assert.Equal(["openai-codex::gpt-6.1-terra", "cursor::composer-2.5"], phonePrefs.Favorites);

            var finalDisk = UiPreferencesFileStore.Read(desktopFile);
            Assert.Equal("aurora", finalDisk.Values["hermes.desktop.theme"]);
            Assert.Equal(
                ["openai-codex::gpt-6.1-terra", "cursor::composer-2.5"],
                UiPreferencesMerge.DecodeStringArray(finalDisk.Values[UiPreferencesKeys.FavoriteModels]));
            var finalVis = UiPreferencesMerge.DecodeVisibilitySet(finalDisk.Values[UiPreferencesKeys.VisibleModels])!;
            Assert.Contains("cursor::opus-5.5", finalVis);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }
}
