using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.BotPages;
using Hermes.Core.Capabilities;
using Hermes.Core.Composer;
using Hermes.Core.Device;
using Hermes.Core.Insights;
using Hermes.Core.Net;
using Hermes.Core.Rpc;

namespace Hermes.Core.Tests;

/// Hermes Agent v1.0.2 parity + stress tests across Hermes.Core:
///   1. Backend update channel selection (`POST /api/hermes/update/channel`, `channel_selectable`, `branch`,
///      404/405 handling, and `_checkGeneration` fencing against out-of-order `CheckAsync` replies).
///   2. Plugin install capability inspection & consent (`PluginCapabilityDisclosure`, `PluginCapabilityConsent`,
///      `plugins.manage` `inspect` / `inspect_catalog` / `inspected_sha` / `capability_consent`, pre-v1.0.2 null omission).
///   3. Session `approval_mode` & `terminal_backend` (`ChatComposer.ApplyInfo`).
///   4. MCP `ConnectionOperationTarget` diff, disable & remove cards (`ManagedWire.Operation` & sparse broadcast merge).
///   5. Multiplexed per-profile skins (`ProfileSkinRegistry`: `skin_profile`, `profile_skins` eviction, live `skin` events).
///   6. Connection-level presence gating (`ClientCapabilitiesSummary.ClientActivityConnection`,
///      `ClientActivityReport.RequiresConnectionPresence`).
///   7. Windows per-agent & per-connection `device.*` scoping (`DeviceBridge`: `off_profiles` / `connection_id` capability
///      gating, per-profile `Mode`, strictest-setting fallback when `profile` is null, scoped & bulk grant revocation).
///   8. Unfinished profile delete notices (`GET /api/profiles` `unfinished_deletes`).
public sealed class Hermes102ParityTests
{
    private sealed class StubHttpHandler(Func<HttpRequestMessage, HttpResponseMessage> handler) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(handler(request));
    }

    private sealed class FakeGatewayRest(Func<HttpMethod, string, IEnumerable<KeyValuePair<string, string>>?, JsonNode?, Task<JsonNode?>> fn) : IGatewayRest
    {
        public Task<JsonNode?> JsonAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query, JsonNode? body,
            TimeSpan timeout, CancellationToken ct = default) => fn(method, path, query, body);
    }

    private sealed class FakePagesGateway(Func<string, string, Task<string>> rest) : IPagesGateway
    {
        public Task<string> RestAsync(string method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, TimeSpan? timeout = null, CancellationToken ct = default) => rest(method, path);

        public Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, CancellationToken ct = default) =>
            Task.FromResult<JsonNode>(new JsonObject());
    }

    private sealed class FakeCommandRunner(Func<DeviceExecCommand, CancellationToken, Task<DeviceExecOutput>> run) : IDeviceCommandRunner
    {
        public Task<DeviceExecOutput> RunAsync(DeviceExecCommand command, CancellationToken ct) => run(command, ct);
    }

    private static GatewaySession MakeSession(Func<HttpRequestMessage, HttpResponseMessage>? handler = null)
    {
        var address = GatewayAddress.Validated("https://example.com");
        var account = new StoredAccount("https://example.com", "demo");
        return new GatewaySession(address, account, new MemoryTokenStore(),
            new StubHttpHandler(handler ?? (_ => new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{}", Encoding.UTF8, "application/json") })));
    }

    // ------------------------------------------------------------------ 1. Backend update channel selection

    [Fact]
    public void UpdateCheckParsesChannelSelectableAndBranchEvenWhenBehindIsNull()
    {
        var check = HermesUpdateCheck.Parse(J.Parse("""
            {
              "behind": 4,
              "update_available": true,
              "can_apply": true,
              "channel": "canary",
              "branch": "canary",
              "channel_selectable": true,
              "current_version": "1.0.0",
              "source_version": "1.0.2"
            }
            """));
        Assert.Equal("canary", check.Channel);
        Assert.Equal("canary", check.Branch);
        Assert.True(check.ChannelSelectable);
        Assert.Equal(4, check.Behind);

        var offline = HermesUpdateCheck.Parse(J.Parse("""
            {
              "behind": null,
              "update_available": false,
              "can_apply": false,
              "channel": "main",
              "branch": "main",
              "channel_selectable": true,
              "message": "Could not reach remote"
            }
            """));
        Assert.True(offline.CouldNotCheck);
        Assert.Equal("main", offline.Channel);
        Assert.Equal("main", offline.Branch);
        Assert.True(offline.ChannelSelectable);

        Assert.Equal(HermesUpdateChannel.Stable, HermesUpdateChannels.Parse(" STABLE "));
        Assert.Equal(HermesUpdateChannel.Canary, HermesUpdateChannels.Parse("Canary"));
        Assert.Equal(HermesUpdateChannel.Main, HermesUpdateChannels.Parse("main"));
        Assert.Null(HermesUpdateChannels.Parse("nightly"));
    }

    [Fact]
    public async Task UpdateApiSetChannelPostsBodyAndHandles404And405()
    {
        var recorded = new List<(HttpMethod Method, string Path, string? Profile, string? Channel)>();
        var rest = new FakeGatewayRest((method, path, query, body) =>
        {
            var profile = query?.FirstOrDefault(kv => kv.Key == "profile").Value;
            var channel = body.Text("channel");
            recorded.Add((method, path, profile, channel));
            if (path == "/api/hermes/update/channel" && channel == "canary")
            {
                return Task.FromResult<JsonNode?>(J.Parse("""
                    {
                      "behind": 2,
                      "update_available": true,
                      "can_apply": true,
                      "channel": "canary",
                      "branch": "canary",
                      "channel_selectable": true,
                      "current_version": "1.0.0",
                      "source_version": "1.0.2-canary.1"
                    }
                    """));
            }
            if (channel == "main") throw new GatewayException("http", "Not Found", 404);
            throw new GatewayException("http", "Method Not Allowed", 405);
        });

        var api = new HermesUpdateApi(rest);
        var check = await api.SetChannelAsync(HermesUpdateChannel.Canary, profile: "otto");
        Assert.Equal("canary", check.Channel);
        Assert.Equal("canary", check.Branch);
        Assert.True(check.ChannelSelectable);
        Assert.Single(recorded);
        Assert.Equal(HttpMethod.Post, recorded[0].Method);
        Assert.Equal("/api/hermes/update/channel", recorded[0].Path);
        Assert.Equal("otto", recorded[0].Profile);
        Assert.Equal("canary", recorded[0].Channel);

        var ex404 = await Assert.ThrowsAsync<GatewayException>(() => api.SetChannelAsync(HermesUpdateChannel.Main));
        Assert.Equal("unsupported", ex404.Code);
        Assert.Equal(404, ex404.Status);

        var ex405 = await Assert.ThrowsAsync<GatewayException>(() => api.SetChannelAsync(HermesUpdateChannel.Stable));
        Assert.Equal("unsupported", ex405.Code);
        Assert.Equal(405, ex405.Status);
    }

    [Fact]
    public async Task UpdateSelectChannelFencesStaleInFlightCheckReply()
    {
        var checkEntered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var staleCheckRelease = new TaskCompletionSource<JsonNode?>(TaskCreationOptions.RunContinuationsAsynchronously);

        var rest = new FakeGatewayRest(async (method, path, _, body) =>
        {
            if (method == HttpMethod.Get && path == "/api/hermes/update/check")
            {
                checkEntered.TrySetResult();
                return await staleCheckRelease.Task;
            }
            if (method == HttpMethod.Post && path == "/api/hermes/update/channel")
            {
                Assert.Equal("canary", body.Text("channel"));
                return J.Parse("""
                    {
                      "behind": 3,
                      "update_available": true,
                      "can_apply": true,
                      "channel": "canary",
                      "branch": "canary",
                      "channel_selectable": true,
                      "current_version": "1.0.0",
                      "source_version": "1.0.2"
                    }
                    """);
            }
            if (method == HttpMethod.Get && path == "/api/hermes/update/active-work")
            {
                return J.Parse("""{"active_work":[],"count":0}""");
            }
            return new JsonObject();
        });

        var update = new HermesUpdate("win-parity-102-race", "Demo", "Gateway in use · example.com", new HermesUpdateApi(rest));
        update.Check();
        await checkEntered.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(HermesUpdate.PhaseKind.Checking, update.Phase);

        // User switches channel while the older check is still suspended
        var saved = await update.SelectChannelAsync(HermesUpdateChannel.Canary);
        Assert.NotNull(saved);
        Assert.Equal("canary", update.Channel);
        Assert.Equal("canary", update.Branch);
        Assert.True(update.ChannelSelectable);
        Assert.True(update.CanSelectChannel);
        Assert.Equal(HermesUpdate.PhaseKind.Asking, update.Phase);
        Assert.Equal("1.0.2", update.To);

        // Release the stale check with outdated "stable" + up-to-date reply
        staleCheckRelease.TrySetResult(J.Parse("""
            {
              "behind": 0,
              "update_available": false,
              "can_apply": true,
              "channel": "stable",
              "branch": "main",
              "channel_selectable": true,
              "current_version": "1.0.0"
            }
            """));
        await Task.Delay(50);

        // Generation fence must keep the newer canary state intact
        Assert.Equal("canary", update.Channel);
        Assert.Equal("canary", update.Branch);
        Assert.Equal(HermesUpdate.PhaseKind.Asking, update.Phase);
        Assert.Equal("1.0.2", update.To);
    }

    // ------------------------------------------------------------------ 2. Plugin install capability consent

    [Fact]
    public void PluginCapabilityConsentWireAndPre102NullOmission()
    {
        var plainInstall = new PluginAction.Install("acme/plugin-demo", Force: false, Enable: true, Ref: null).Params("otto");
        Assert.Equal("install", plainInstall.Str("action"));
        Assert.Null(plainInstall["inspected_sha"]);
        Assert.Null(plainInstall["capability_consent"]);

        var plainCatalog = new PluginAction.InstallCatalog("demo-plugin", Enable: true).Params("otto");
        Assert.Equal("demo-plugin", plainCatalog.Str("catalog_name"));
        Assert.Null(plainCatalog["inspected_sha"]);
        Assert.Null(plainCatalog["capability_consent"]);

        var consent = new PluginCapabilityConsent("abcdef1234567890", "sha256-cap-hash-1");
        var consentedInstall = new PluginAction.Install("acme/plugin-demo", Force: false, Enable: true, Ref: "v1.2.0",
            InspectedSha: "abcdef1234567890", CapabilityConsent: consent).Params("otto");
        Assert.Equal("v1.2.0", consentedInstall.Str("ref"));
        Assert.Equal("abcdef1234567890", consentedInstall.Str("inspected_sha"));
        Assert.Equal("abcdef1234567890", consentedInstall.Obj("capability_consent").Str("sha"));
        Assert.Equal("sha256-cap-hash-1", consentedInstall.Obj("capability_consent").Str("hash"));

        var consentedCatalog = new PluginAction.InstallCatalog("demo-plugin", Enable: true,
            InspectedSha: "abcdef1234567890", CapabilityConsent: consent).Params("otto");
        Assert.Equal("abcdef1234567890", consentedCatalog.Str("inspected_sha"));
        Assert.Equal("sha256-cap-hash-1", consentedCatalog.Obj("capability_consent").Str("hash"));

        var inspect = new PluginAction.Inspect("acme/plugin-demo", "main").Params("otto");
        Assert.Equal("inspect", inspect.Str("action"));
        Assert.Equal("acme/plugin-demo", inspect.Str("identifier"));
        Assert.Equal("main", inspect.Str("ref"));

        var inspectCatalog = new PluginAction.InspectCatalog("demo-plugin").Params("otto");
        Assert.Equal("inspect", inspectCatalog.Str("action"));
        Assert.Equal("demo-plugin", inspectCatalog.Str("catalog_name"));

        var result = PluginResult.Read(J.Parse("""
            {
              "ok": true,
              "name": "demo-plugin",
              "sha": "1122334455667788",
              "capabilities": {
                "declared": ["shell.exec", "fs.write"],
                "hash": "cap-hash-99",
                "descriptions": {
                  "shell.exec": "Runs local commands on the host",
                  "fs.write": "Writes workspace files"
                }
              }
            }
            """));
        Assert.Equal("1122334455667788", result.Sha);
        Assert.NotNull(result.Capabilities);
        Assert.Equal(["shell.exec", "fs.write"], result.Capabilities!.Declared);
        Assert.Equal(
            ["shell.exec: Runs local commands on the host", "fs.write: Writes workspace files"],
            result.Capabilities.SummaryLines());
        Assert.Equal(new PluginCapabilityConsent("1122334455667788", "cap-hash-99"), result.CapabilityConsent);
    }

    // ------------------------------------------------------------------ 3. Session approval_mode & terminal_backend

    [Fact]
    public async Task ChatComposerApplyInfoUpdatesApprovalModeAndTerminalBackend()
    {
        using var session = MakeSession();
        await using var client = new HermesClient(session);
        await using var chat = client.OpenChat("otto", "s-102", "Demo Chat");
        using var composer = new ChatComposer(chat, new ModelPrefs(client.AccountId, new MemoryStore()));

        var changeEvents = 0;
        composer.StateChanged += () => changeEvents++;

        composer.ApplyInfo(J.Parse("""
            {
              "model": "hermes-4",
              "provider": "nous",
              "approval_mode": "SMART",
              "terminal_backend": "docker",
              "cwd": "/workspace/demo"
            }
            """)!);
        Assert.Equal("smart", composer.ModelState.ApprovalMode);
        Assert.Equal("docker", composer.TerminalBackend);
        Assert.Equal("/workspace/demo", composer.Cwd);
        Assert.Equal(1, changeEvents);

        // Sparse update preserves terminal_backend
        composer.ApplyInfo(J.Parse("""{"approval_mode": "off"}""")!);
        Assert.Equal("off", composer.ModelState.ApprovalMode);
        Assert.Equal("docker", composer.TerminalBackend);
        Assert.Equal(2, changeEvents);

        // Terminal backend alone triggers StateChanged
        composer.ApplyInfo(J.Parse("""{"terminal_backend": "ssh"}""")!);
        Assert.Equal("ssh", composer.TerminalBackend);
        Assert.Equal(3, changeEvents);
    }

    // ------------------------------------------------------------------ 4. MCP ConnectionOperationTarget cards

    [Fact]
    public void ManagedWireOperationDecodesMcpDiffDisableRemoveAndPreservesSparseBroadcast()
    {
        var initial = ManagedWire.Operation(J.Parse("""
            {
              "op_id": "op-mcp-1",
              "seq": 1,
              "deadline_at": 1800000000,
              "settled": false,
              "targets": [
                {
                  "name": "acme-mcp",
                  "state": "initiated",
                  "action": "install",
                  "detail": "Updating server",
                  "connect_url": "https://example.com/oauth/1",
                  "connection_id": "conn-1",
                  "launch": {
                    "kind": "stdio",
                    "target": "npx @acme/mcp@2.0",
                    "previous_target": "npx @acme/mcp@1.0",
                    "env": ["API_KEY"],
                    "cwd": "/srv/mcp"
                  },
                  "tools": ["search", "fetch"],
                  "tool_count": 12,
                  "tools_listing": "truncated",
                  "server_instructions": "Use search before fetch.",
                  "update": true,
                  "hint": "Review new binary version"
                },
                {
                  "name": "old-mcp",
                  "state": "pending",
                  "action": "disable",
                  "disabled": true
                },
                {
                  "name": "gone-mcp",
                  "state": "pending",
                  "action": "remove",
                  "removed": true
                }
              ]
            }
            """));
        Assert.NotNull(initial);
        var mcp = initial!.Target("acme-mcp")!;
        Assert.Equal(ConnectionTargetAction.Install, mcp.Action);
        Assert.NotNull(mcp.Launch);
        Assert.True(mcp.Launch!.HasTargetDiff);
        Assert.Equal("npx @acme/mcp@1.0", mcp.Launch.PreviousTarget);
        Assert.Equal(12, mcp.ToolCount);
        Assert.Equal(12, mcp.EffectiveToolCount);
        Assert.Equal("truncated", mcp.ToolsListing);
        Assert.Equal("Use search before fetch.", mcp.ServerInstructions);
        Assert.True(mcp.IsUpdate);
        Assert.Equal("Review new binary version", mcp.Hint);

        Assert.Equal(ConnectionTargetAction.Disable, initial.Target("old-mcp")!.Action);
        Assert.True(initial.Target("old-mcp")!.IsDisabled);
        Assert.Equal(ConnectionTargetAction.Remove, initial.Target("gone-mcp")!.Action);
        Assert.True(initial.Target("gone-mcp")!.IsRemoved);

        var sparse = ManagedWire.Operation(J.Parse("""
            {
              "op_id": "op-mcp-1",
              "seq": 2,
              "deadline_at": 1800000000,
              "settled": false,
              "targets": [
                {"name": "acme-mcp", "state": "initiated", "detail": "Waiting"}
              ]
            }
            """))!;
        var merged = initial.Applying(sparse, broadcast: true)!;
        var mergedMcp = merged.Target("acme-mcp")!;
        Assert.Equal("https://example.com/oauth/1", mergedMcp.ConnectUrl);
        Assert.Equal(ConnectionTargetAction.Install, mergedMcp.Action);
        Assert.Equal("npx @acme/mcp@1.0", mergedMcp.Launch!.PreviousTarget);
        Assert.Equal(12, mergedMcp.ToolCount);
        Assert.Equal("truncated", mergedMcp.ToolsListing);
        Assert.Equal("Use search before fetch.", mergedMcp.ServerInstructions);
    }

    // ------------------------------------------------------------------ 5 & 6. Per-profile skins & connection presence

    [Fact]
    public void CapabilitiesConnectionPresenceAndProfileSkinRegistry()
    {
        var caps = ClientCapabilitiesSummary.Parse(J.Parse("""
            {
              "server_requests": ["approval", "device.authorize"],
              "client_activity": true,
              "client_activity_connection": true,
              "device_bridge": true,
              "device_bridge_profiles": true,
              "device_bridge_connections": true
            }
            """));
        Assert.True(caps.ClientActivity);
        Assert.True(caps.ClientActivityConnection);
        Assert.True(caps.DeviceBridgeProfiles);
        Assert.True(caps.DeviceBridgeConnections);

        Assert.True(new ClientActivityReport([], 5, ClientActivityBasis.Page, CanAlert: true, Away: false).RequiresConnectionPresence);
        Assert.False(new ClientActivityReport(["s-1"], 5, ClientActivityBasis.Page, CanAlert: true, Away: false).RequiresConnectionPresence);
        Assert.False(new ClientActivityReport([], 0, ClientActivityBasis.Page, CanAlert: false, Away: true).RequiresConnectionPresence);

        var registry = new ProfileSkinRegistry();
        registry.ReconcileReady(J.Parse("""
            {
              "skin_etag": "etag-1",
              "skin_profile": "default",
              "skin": {"name": "obsidian", "display_name": "Obsidian", "colors": {"accent": "#112233"}},
              "profile_skins": {
                "otto": {"name": "forest", "display_name": "Forest"},
                "ivy": {"name": "sunset", "display_name": "Sunset"}
              }
            }
            """));
        Assert.Equal("etag-1", registry.SkinEtag);
        Assert.Equal("default", registry.SkinProfile);
        Assert.Equal("obsidian", registry.SkinForProfile("default")?.Name);
        Assert.Equal("forest", registry.SkinForProfile("otto")?.Name);
        Assert.Equal("sunset", registry.SkinForProfile("ivy")?.Name);

        // Reconnect: ivy reverted to stock (omitted from profile_skins) -> evicted
        registry.ReconcileReady(J.Parse("""
            {
              "skin_etag": "etag-2",
              "skin_profile": "default",
              "skin": {"name": "obsidian"},
              "profile_skins": {
                "otto": {"name": "forest"}
              }
            }
            """));
        Assert.Equal("forest", registry.SkinForProfile("otto")?.Name);
        Assert.Null(registry.SkinForProfile("ivy"));

        // Live skin event adds wren, then another reverts otto to stock
        registry.ApplySkinEvent(J.Parse("""{"name": "cobalt", "profile": "wren"}"""));
        Assert.Equal("cobalt", registry.SkinForProfile("wren")?.Name);
        registry.ApplySkinEvent(J.Parse("""{"name": "default", "profile": "otto"}"""));
        Assert.Null(registry.SkinForProfile("otto"));
        Assert.Equal("cobalt", registry.SkinForProfile("wren")?.Name);
    }

    // ------------------------------------------------------------------ 7. Windows DeviceBridge per-agent & per-connection scoping

    [Fact]
    public async Task DeviceBridgePerAgentScopingCapabilityGatingAndGrantRevocation()
    {
        var now = new DateTimeOffset(2026, 12, 11, 12, 0, 0, TimeSpan.Zero);
        var env = new UserDeviceEnvironment(
            Os: "windows", OsVersion: "11.0", Arch: "x64", Hostname: "workstation-demo", Username: "demo",
            Home: @"C:\Users\demo", Shell: @"C:\Program Files\Git\bin\bash.exe", ShellAvailable: true,
            Cwd: @"C:\Users\demo", TempDir: @"C:\Temp", ComputerUse: false, AppVersion: "1.0.2");

        var runner = new FakeCommandRunner((cmd, _) => Task.FromResult(new DeviceExecOutput($"ran:{cmd.Command}", 0, false)));
        using var bridge = new DeviceBridge(deviceId: "win-102-1", environment: env, runner: runner, now: () => now)
        {
            Mode = DeviceBridgeMode.Always,
            ConnectionId = "conn-work-1",
        };
        bridge.SetProfileMode("wren", DeviceBridgeMode.Off);
        bridge.SetProfileMode("otto", DeviceBridgeMode.Off);
        bridge.SetProfileMode("ivy", DeviceBridgeMode.Ask);

        // Capability-gated descriptor: pre-v1.0.2 omits BOTH off_profiles and connection_id
        var legacyDesc = bridge.BuildDescriptor(includeOffProfiles: false, includeConnectionId: false);
        Assert.Null(legacyDesc["off_profiles"]);
        Assert.Null(legacyDesc["connection_id"]);

        // Profile-capable gateway gets sorted off_profiles only
        var profileDesc = bridge.BuildDescriptor(includeOffProfiles: true, includeConnectionId: false);
        Assert.Equal(["otto", "wren"], profileDesc.Arr("off_profiles")!.Select(J.AsString).ToList());
        Assert.Null(profileDesc["connection_id"]);

        // Full v1.0.2 gateway gets both sorted off_profiles and connection_id
        var fullDesc = bridge.BuildDescriptor(includeOffProfiles: true, includeConnectionId: true);
        Assert.Equal(["otto", "wren"], fullDesc.Arr("off_profiles")!.Select(J.AsString).ToList());
        Assert.Equal("conn-work-1", fullDesc.Str("connection_id"));

        // Default ConnectionId fallback when cleared
        bridge.ConnectionId = "   ";
        Assert.Equal("local", bridge.ConnectionId);
        bridge.ConnectionId = new string('a', 200);
        Assert.Equal(128, bridge.ConnectionId.Length);

        // Strictest-setting fallback when profile is null/absent (otto is Off -> EffectiveMode(null) is Off)
        Assert.Equal(DeviceBridgeMode.Off, bridge.EffectiveMode(null));
        Assert.Equal(DeviceBridgeMode.Off, bridge.EffectiveMode("otto"));
        Assert.Equal(DeviceBridgeMode.Ask, bridge.EffectiveMode("ivy"));
        Assert.Equal(DeviceBridgeMode.Always, bridge.EffectiveMode("default"));

        // 1. Missing profile -> denied because strictest setting is Off
        var (missingProfAuth, _, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-102-1", ["tool"] = "terminal", ["summary"] = "echo unattributed",
        });
        Assert.True(missingProfAuth.Bool("denied"));

        // 2. Explicit profile="otto" (Off) -> denied
        var (ottoAuth, _, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-102-1", ["profile"] = "otto", ["tool"] = "terminal", ["summary"] = "echo otto",
        });
        Assert.True(ottoAuth.Bool("denied"));

        // 3. Explicit profile="ivy" (Ask) -> invokes AuthorizePromptAsync with prompt.Profile == "ivy"
        string? seenPromptProfile = null;
        bridge.AuthorizePromptAsync = (prompt, _) =>
        {
            seenPromptProfile = prompt.Profile;
            return Task.FromResult(new DeviceAuthorizeDecision(true, Scope: "session", ExpiresInSeconds: 300));
        };
        var (ivyAuth, ivyErr, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s-ivy", ["device_id"] = "win-102-1", ["profile"] = "ivy", ["tool"] = "terminal", ["summary"] = "echo ivy",
        });
        Assert.Null(ivyErr);
        Assert.Equal("ivy", seenPromptProfile);
        var ivyGrant = ivyAuth.Str("grant")!;

        // 4. Explicit profile="default" (inherits Always) -> auto-grants session scope
        var (defAuth, defErr, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s-def", ["device_id"] = "win-102-1", ["profile"] = "default", ["tool"] = "terminal", ["summary"] = "echo def",
        });
        Assert.Null(defErr);
        var defGrant = defAuth.Str("grant")!;

        // Cross-profile grant misuse must fail with 4003
        var (_, crossErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s-ivy", ["device_id"] = "win-102-1", ["profile"] = "default", ["exec_id"] = "ex-cross",
            ["grant"] = ivyGrant, ["command"] = "echo cross", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, crossErr);

        // Switching ivy Off revokes ivy's grant immediately without revoking default's grant
        bridge.SetProfileMode("ivy", DeviceBridgeMode.Off);
        var (_, ivyAfterOffErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s-ivy", ["device_id"] = "win-102-1", ["profile"] = "ivy", ["exec_id"] = "ex-ivy-off",
            ["grant"] = ivyGrant, ["command"] = "echo nope", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, ivyAfterOffErr);

        var (defExec, defExecErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s-def", ["device_id"] = "win-102-1", ["profile"] = "default", ["exec_id"] = "ex-def-ok",
            ["grant"] = defGrant, ["command"] = "echo ok", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Null(defExecErr);
        Assert.Equal("ran:echo ok", defExec.Str("output"));

        // Clearing all Off overrides leaves Ask as strictest setting for unattributed calls
        bridge.SetProfileMode("otto", null);
        bridge.SetProfileMode("wren", null);
        bridge.SetProfileMode("ivy", DeviceBridgeMode.Ask);
        Assert.Equal(DeviceBridgeMode.Ask, bridge.EffectiveMode(null));

        // RevokeAllGrants clears remaining grants (e.g. saved connection removed)
        Assert.True(bridge.RevokeAllGrants() >= 1);
        var (_, afterRevokeAllErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s-def", ["device_id"] = "win-102-1", ["profile"] = "default", ["exec_id"] = "ex-def-gone",
            ["grant"] = defGrant, ["command"] = "echo gone", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, afterRevokeAllErr);
    }

    // ------------------------------------------------------------------ 8. Unfinished profile delete notices

    [Fact]
    public async Task ProfilesApiListDetailedDecodesUnfinishedDeletes()
    {
        var gw = new FakePagesGateway((method, path) =>
        {
            Assert.Equal("GET", method);
            Assert.Equal("/api/profiles", path);
            return Task.FromResult("""
                {
                  "profiles": [
                    {"name": "default", "is_default": true, "model": "hermes-4"},
                    {"name": "otto", "model": "hermes-4"}
                  ],
                  "unfinished_deletes": [
                    {"name": "wren", "path": "/var/lib/hermes/profiles/wren", "message": "Previous delete interrupted; directory still exists."},
                    {"name": "wren", "path": "/var/lib/hermes/profiles/wren", "message": "Duplicate entry should be ignored."},
                    {"name": "", "message": "Malformed missing name"}
                  ]
                }
                """);
        });
        var api = new ProfilesApi(gw);
        var detailed = await api.ListDetailedAsync();
        Assert.Equal(["default", "otto"], detailed.Profiles.Select(p => p.Name).ToList());
        Assert.Single(detailed.UnfinishedDeletes);
        Assert.Equal("wren", detailed.UnfinishedDeletes[0].Name);
        Assert.Equal("/var/lib/hermes/profiles/wren", detailed.UnfinishedDeletes[0].Path);
        Assert.Equal("Previous delete interrupted; directory still exists.", detailed.UnfinishedDeletes[0].Message);

        var emptyGw = new FakePagesGateway((_, _) => Task.FromResult("""{"profiles":[],"unfinished_deletes":[{"name":"ivy","message":"Cleanup incomplete."}]}"""));
        var emptyDetailed = await new ProfilesApi(emptyGw).ListDetailedAsync();
        Assert.Empty(emptyDetailed.Profiles);
        Assert.Single(emptyDetailed.UnfinishedDeletes);
        Assert.Equal("ivy", emptyDetailed.UnfinishedDeletes[0].Name);
    }
}
