using System.Text.Json.Nodes;
using Hermes.Core.Settings;

namespace Hermes.Core.Tests;

public sealed class RealBrowserProfileTests
{
    private sealed class FakeConfigApi(JsonObject initial) : IGatewayConfigApi
    {
        public List<JsonObject> Saves { get; } = [];
        private JsonObject _current = (JsonObject)initial.DeepClone();

        public Task<JsonNode> ConfigAsync(CancellationToken ct = default) => Task.FromResult<JsonNode>(_current.DeepClone());
        public Task<JsonNode> DefaultsAsync(CancellationToken ct = default) => Task.FromResult<JsonNode>(new JsonObject());
        public Task SaveConfigAsync(JsonObject patch, CancellationToken ct = default)
        {
            Saves.Add((JsonObject)patch.DeepClone());
            _current = (JsonObject)ConfigPath.Merge(_current, patch)!;
            return Task.CompletedTask;
        }
    }

    [Fact]
    public void IdentifiesManagedLocalCdpOnly()
    {
        Assert.True(RealBrowserProfile.IsManagedLocalCdp("http://127.0.0.1:9222"));
        Assert.True(RealBrowserProfile.IsManagedLocalCdp("http://localhost:9223/"));
        Assert.True(RealBrowserProfile.IsManagedLocalCdp("ws://127.0.0.1:9222"));
        Assert.True(RealBrowserProfile.IsManagedLocalCdp("http://[::1]:9222"));

        Assert.False(RealBrowserProfile.IsManagedLocalCdp(""));
        Assert.False(RealBrowserProfile.IsManagedLocalCdp("http://127.0.0.1"));
        Assert.False(RealBrowserProfile.IsManagedLocalCdp("ws://127.0.0.1:9222/devtools/browser/abc"));
        Assert.False(RealBrowserProfile.IsManagedLocalCdp("http://192.0.2.10:9222"));
    }

    [Fact]
    public async Task EnablingRealProfileClearsManagedLoopbackCdpAndDisablingRestoresIt()
    {
        var api = new FakeConfigApi(new JsonObject
        {
            ["browser"] = new JsonObject
            {
                ["use_real_profile"] = false,
                ["cdp_url"] = "http://127.0.0.1:9222",
            },
        });
        var store = new GatewayConfigStore(api) { Debounce = TimeSpan.FromMilliseconds(10) };
        await store.LoadAsync();

        store.Set(RealBrowserProfile.Key, JsonValue.Create(true));
        await store.Flush();

        Assert.Single(api.Saves);
        Assert.Equal(true, ConfigPath.Get(api.Saves[0], "browser.use_real_profile")?.GetValue<bool>());
        Assert.Equal("", ConfigPath.Get(api.Saves[0], "browser.cdp_url")?.GetValue<string>());

        store.Set(RealBrowserProfile.Key, JsonValue.Create(false));
        await store.Flush();

        Assert.Equal(2, api.Saves.Count);
        Assert.Equal(false, ConfigPath.Get(api.Saves[1], "browser.use_real_profile")?.GetValue<bool>());
        Assert.Equal("http://127.0.0.1:9222", ConfigPath.Get(api.Saves[1], "browser.cdp_url")?.GetValue<string>());
    }

    [Fact]
    public async Task EnablingRealProfilePreservesCustomRemoteCdp()
    {
        var api = new FakeConfigApi(new JsonObject
        {
            ["browser"] = new JsonObject
            {
                ["use_real_profile"] = false,
                ["cdp_url"] = "http://192.0.2.10:9222",
            },
        });
        var store = new GatewayConfigStore(api) { Debounce = TimeSpan.FromMilliseconds(10) };
        await store.LoadAsync();

        store.Set(RealBrowserProfile.Key, JsonValue.Create(true));
        await store.Flush();

        Assert.Single(api.Saves);
        Assert.Equal(true, ConfigPath.Get(api.Saves[0], "browser.use_real_profile")?.GetValue<bool>());
        Assert.Null(ConfigPath.Get(api.Saves[0], "browser.cdp_url"));
    }
}
