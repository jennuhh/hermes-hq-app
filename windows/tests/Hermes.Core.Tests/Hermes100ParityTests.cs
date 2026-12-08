using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Activity;
using Hermes.Core.Auth;
using Hermes.Core.Bots;
using Hermes.Core.Capabilities;
using Hermes.Core.Chat;
using Hermes.Core.Cloud;
using Hermes.Core.Composer;
using Hermes.Core.Device;
using Hermes.Core.Groups;
using Hermes.Core.Insights;
using Hermes.Core.Jobs;
using Hermes.Core.Net;
using Hermes.Core.Notifications;
using Hermes.Core.Questions;
using Hermes.Core.Rpc;
using Hermes.Core.Sessions;
using Hermes.Core.Settings;
using Hermes.Core.Workspace;

namespace Hermes.Core.Tests;

/// Hermes Agent v1.0.0 parity + stress tests across Hermes.Core (all 16 checklist items including Windows-only device.* bridge).
public sealed class Hermes100ParityTests
{
    private sealed class StubHttpHandler(Func<HttpRequestMessage, HttpResponseMessage> handler) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(handler(request));
    }

    private static GatewaySession MakeSession(Func<HttpRequestMessage, HttpResponseMessage> handler)
    {
        var address = GatewayAddress.Validated("https://example.com");
        var account = new StoredAccount("https://example.com", "demo");
        return new GatewaySession(address, account, new MemoryTokenStore(), new StubHttpHandler(handler));
    }

    private static HttpResponseMessage JsonResp(HttpStatusCode code, string json) =>
        new(code) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    private sealed class FakeListsGateway(
        Func<string, JsonObject, Task<JsonNode>> call,
        Func<HttpMethod, string, IEnumerable<KeyValuePair<string, string>>?, JsonNode?, Task<RestAnswer>>? rest = null) : IListsGateway
    {
        public string AccountId => "win-v100";
        public bool SupportsProjectSessionsPaging { get; set; }
        public List<(string Method, JsonObject Params)> Calls { get; } = [];
        public List<(HttpMethod Method, string Path, JsonNode? Body)> Rests { get; } = [];

        public Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, CancellationToken ct = default)
        {
            Calls.Add((method, (JsonObject)parameters.DeepClone()));
            return call(method, parameters);
        }

        public Task<RestAnswer> RestAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, CancellationToken ct = default)
        {
            Rests.Add((method, path, body?.DeepClone()));
            return rest != null ? rest(method, path, query, body) : Task.FromResult(new RestAnswer(200, "{}"));
        }
    }

    private sealed class FakeGatewayRest(Func<HttpMethod, string, IEnumerable<KeyValuePair<string, string>>?, JsonNode?, Task<JsonNode?>> fn) : IGatewayRest
    {
        public Task<JsonNode?> JsonAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query, JsonNode? body,
            TimeSpan timeout, CancellationToken ct = default) => fn(method, path, query, body);
    }

    private sealed class FakeWorkspaceRest(
        Func<string, IReadOnlyList<KeyValuePair<string, string>>, (int, string)> get,
        Func<string, IReadOnlyList<KeyValuePair<string, string>>, JsonNode, (int, string)>? post = null) : IWorkspaceRest
    {
        public Task<(int Status, string Body)> GetAsync(string path, IReadOnlyList<KeyValuePair<string, string>> query, CancellationToken ct) =>
            Task.FromResult(get(path, query));
        public Task DownloadToFileAsync(string path, IReadOnlyList<KeyValuePair<string, string>> query, string file, long ceiling, CancellationToken ct) =>
            Task.CompletedTask;
        public Task<(int Status, string Body)> PostJsonAsync(string path, IReadOnlyList<KeyValuePair<string, string>> query, JsonNode body, CancellationToken ct) =>
            Task.FromResult(post != null ? post(path, query, body) : (501, "{}"));
    }

    private sealed class FakeCommandRunner(Func<DeviceExecCommand, CancellationToken, Task<DeviceExecOutput>> run) : IDeviceCommandRunner
    {
        public Task<DeviceExecOutput> RunAsync(DeviceExecCommand command, CancellationToken ct) => run(command, ct);
    }

    // ------------------------------------------------------------------ P0 (#1-#4)

    [Fact]
    public async Task P0_RemovedMcpCatalog410AndEmptyEntries()
    {
        using var session = MakeSession(req =>
        {
            if (req.Method == HttpMethod.Get && req.RequestUri!.AbsolutePath == "/api/mcp/catalog")
                return JsonResp(HttpStatusCode.OK, """{"entries":[],"diagnostics":[]}""");
            if (req.Method == HttpMethod.Post && req.RequestUri!.AbsolutePath == "/api/mcp/catalog/install")
                return JsonResp(HttpStatusCode.Gone, """{"detail":"The MCP catalog was removed."}""");
            return JsonResp(HttpStatusCode.NotFound, "{}");
        });
        await using var rpc = new RpcConnection(session);
        var api = new CapabilitiesApi(session, rpc);

        Assert.Null(await api.McpCatalogAsync("otto"));
        var ex = await Assert.ThrowsAsync<CapabilityException>(() => api.InstallCatalogAsync("github", new Dictionary<string, string>(), "otto"));
        Assert.Equal("Catalog Removed", ex.Title);
        Assert.Equal(McpCatalog.CatalogRemovedReason, ex.Reason);
    }

    [Fact]
    public void P0_AuthorityWireHoldQueueAndClientHelloContract()
    {
        var raw = new JsonObject { ["session_id"] = "s1", ["hold_queue"] = true };
        var (_, stripped) = AuthorityWire.Adapt("session.interrupt", raw, authority: false, generation: 3);
        Assert.Null(stripped["hold_queue"]);
        Assert.Null(stripped["execution_generation"]);

        var (_, kept) = AuthorityWire.Adapt("session.interrupt", raw, authority: true, generation: 3);
        Assert.Equal(true, kept.Bool("hold_queue"));
        Assert.Equal(3, kept.Int("execution_generation"));

        var helloParams = ClientHelloWire.BuildParams(
            serverRequests: true,
            device: new JsonObject { ["device_id"] = "win-1", ["mode"] = "off" },
            replayEpoch: "ep-9",
            watermarks: new Dictionary<string, long> { ["s1"] = 42 },
            sessionEpochs: new Dictionary<string, string> { ["s1"] = "ep-9" });
        Assert.Equal("ep-9", helloParams.Str("replay_epoch"));
        Assert.Equal(42, helloParams.Obj("watermarks").Int("s1"));
        Assert.Equal("off", helloParams.Obj("capabilities").Obj("device").Str("mode"));

        var parsed = ClientHelloResult.Parse(J.Parse("""
            {
              "capabilities_result": {
                "server_requests": ["approval", "device.authorize"],
                "declines_not_shown": true,
                "canonical_clarify_batch": true,
                "client_activity": true,
                "project_sessions_paging": true,
                "device_bridge": true
              },
              "skin_etag": "etag-win-1",
              "per_session_replay": [{
                "session_id": "s1",
                "events": [{"type": "message.delta", "seq": 43, "payload": {"text": "ok"}}],
                "latest_seq": 43,
                "truncated": false,
                "snapshot_required": false
              }],
              "open_requests": [{"id": "req-1", "method": "approval", "params": {"session_id": "s1"}}]
            }
            """));
        Assert.NotNull(parsed);
        Assert.True(parsed!.Capabilities.ProjectSessionsPaging);
        Assert.True(parsed.Capabilities.DeviceBridge);
        Assert.Equal("etag-win-1", parsed.SkinEtag);
        Assert.Single(parsed.PerSessionReplay);
        Assert.Single(parsed.OpenRequests);
    }

    [Fact]
    public void P0_ErrorSurfaceAndSubscriptionPaidPlan()
    {
        var payload = J.Parse("""
            {
              "message": "Usage limit reached",
              "code": "quota_exceeded",
              "error_surface": {
                "layer": "billing",
                "code": "quota_exceeded",
                "retryable": false,
                "provider": "nous",
                "model": "hermes-4",
                "resets_at": 1800000000,
                "billing_url": "https://portal.example.com/billing",
                "org_id": "org-acme",
                "usage_limit": {"used": 50, "limit": 50, "unit": "credits"}
              }
            }
            """);
        var surface = ChatErrorSurface.FromErrorPayload(payload);
        Assert.NotNull(surface);
        Assert.Equal("billing", surface!.Layer);
        Assert.Equal("quota_exceeded", surface.Code);
        Assert.Equal("https://portal.example.com/billing", surface.BillingUrl);
        Assert.Equal("org-acme", surface.OrgId);

        var sub = SubscriptionPlanState.Parse(J.Parse("""{"ok":true,"logged_in":true,"paid_plan":true,"org_name":"Acme","portal_url":"https://portal.example.com/manage"}"""));
        Assert.NotNull(sub);
        Assert.True(sub!.PaidPlan);
        Assert.Equal("Acme", sub.OrgName);
        Assert.Equal("https://portal.example.com/manage", sub.PortalUrl);

        var turnEnd = TurnEnd.From(new RpcEvent("error", "s1", payload, null));
        Assert.NotNull(turnEnd);
        Assert.True(turnEnd!.Failed);
        Assert.NotEmpty(turnEnd.Text);
    }

    // ------------------------------------------------------------------ P1 (#5-#11)

    [Fact]
    public async Task P1_McpAtomicToolFiltersRefreshProbeAnnotationsAndPathSafeOAuth()
    {
        string? seenPutPath = null;
        string? seenAuthPath = null;
        using var session = MakeSession(req =>
        {
            var p = req.RequestUri!.AbsolutePath;
            if (req.Method == HttpMethod.Get && p == "/api/config")
                return JsonResp(HttpStatusCode.OK, """{"mcp_servers":{}}""");
            if (req.Method == HttpMethod.Put && p == "/api/mcp/servers/plugin-srv/tools")
            {
                seenPutPath = p;
                return JsonResp(HttpStatusCode.OK, """{"ok":true,"name":"plugin-srv","tools":{"exclude":["danger"]}}""");
            }
            if (req.Method == HttpMethod.Post && p == "/api/mcp/servers/acme/my%20srv/auth")
            {
                seenAuthPath = p;
                return JsonResp(HttpStatusCode.OK, """{"flow_id":"fl-1","status":"authorization_required","authorization_url":"https://auth.example.com"}""");
            }
            if (req.Method == HttpMethod.Get && p == "/api/mcp/oauth/flows/fl-1")
                return JsonResp(HttpStatusCode.OK, """{"flow_id":"fl-1","status":"completed","tools":["search"]}""");
            return JsonResp(HttpStatusCode.NotFound, "{}");
        });
        await using var rpc = new RpcConnection(session);
        var api = new CapabilitiesApi(session, rpc);
        var rpcCalls = new List<(string Method, JsonObject Params)>();
        api.RpcOverride = (method, p, _, _) =>
        {
            rpcCalls.Add((method, (JsonObject)p.DeepClone()));
            if (method == "mcp.servers.test")
            {
                if (p.Bool("refresh") == true && p.Str("name") == "legacy")
                    throw new GatewayException("rpc", "unknown field refresh", rpcCode: 4000);
                return Task.FromResult<JsonNode>(J.Parse("""
                    {"ok":true,"oauth_needed":false,"prompts":1,"resources":2,"tools":[
                      {"name":"delete_all","description":"Destructive","schema_chars":512,
                       "annotations":{"readOnlyHint":false,"destructiveHint":true}}
                    ]}
                    """)!);
            }
            if (method == "plugins.manage" && p.Str("action") == "check")
            {
                return Task.FromResult<JsonNode>(J.Parse("""
                    {"ok":true,"check_results":[
                      {"name":"kanban","class":"catalog","current":"1.0","latest":"1.1","update_available":true,"reason":"Update available"}
                    ]}
                    """)!);
            }
            return Task.FromResult<JsonNode>(new JsonObject { ["ok"] = true });
        };

        var probe = await api.McpTestAsync("acme/my srv", "otto", refresh: true);
        Assert.True(probe.Ok);
        Assert.Equal(512, probe.Tools[0].SchemaChars);
        Assert.True(probe.Tools[0].Annotations?.DestructiveHint);

        var legacyProbe = await api.McpTestAsync("legacy", "otto", refresh: true);
        Assert.True(legacyProbe.Ok);
        Assert.Equal(2, rpcCalls.Count(c => c.Method == "mcp.servers.test" && c.Params.Str("name") == "legacy"));

        var outcome = await api.SaveToolRulesAsync("plugin-srv", ["danger"], ["read", "danger"], "otto");
        Assert.IsType<ToolRulesOutcome.Saved>(outcome);
        Assert.Equal("/api/mcp/servers/plugin-srv/tools", seenPutPath);

        var flow = await api.McpDashboardAuthStartAsync("acme/my srv", "otto");
        Assert.Equal("/api/mcp/servers/acme/my%20srv/auth", seenAuthPath);
        Assert.Equal("fl-1", flow.FlowId);
        var polled = await api.McpDashboardAuthStatusAsync("fl-1", "otto");
        Assert.Equal("completed", polled.Status);

        var checks = await api.CheckPluginsAsync("otto");
        Assert.Single(checks);
        Assert.Equal("kanban", checks[0].Name);
        Assert.True(checks[0].UpdateAvailable);
    }

    [Fact]
    public async Task P1_StructuredUpdateActiveWorkCancelAndForceEscalate()
    {
        var rest = new FakeGatewayRest((method, path, _, body) =>
        {
            if (method == HttpMethod.Get && path == "/api/hermes/update/active-work")
                return Task.FromResult(J.Parse("""{"active_work":[{"profile":"otto","label":"Active turn"}],"count":1}"""));
            if (method == HttpMethod.Post && path == "/api/hermes/update")
                return Task.FromResult<JsonNode?>(new JsonObject
                {
                    ["ok"] = true, ["name"] = "hermes-update", ["action_id"] = "act-7",
                    ["forced"] = body.Bool("force") ?? false, ["already_running"] = body.Bool("escalate") ?? false,
                });
            if (method == HttpMethod.Post && path == "/api/hermes/update/cancel")
                return Task.FromResult(J.Parse("""{"ok":true,"cancelled":true,"pending_exit":true}"""));
            if (method == HttpMethod.Get && path == "/api/actions/hermes-update/status")
                return Task.FromResult(J.Parse("""{"name":"hermes-update","running":true,"action_id":"act-7","waiting_for_idle":true,"can_cancel":true,"wait_remaining_s":90,"active_work":[{"profile":"otto","label":"Active turn"}],"lines":[]}"""));
            return Task.FromResult<JsonNode?>(null);
        });
        var api = new HermesUpdateApi(rest);
        var work = await api.ActiveWorkAsync();
        Assert.True(work.IsBusy);
        var started = await api.StartDetailedAsync(force: false);
        Assert.Equal("act-7", started.ActionId);
        var st = await api.StatusAsync("hermes-update", "act-7");
        var progress = new HermesUpdateProgress();
        progress.Read(st);
        Assert.True(progress.WaitingForIdle);
        Assert.True(progress.CanCancel);
        Assert.Equal(HermesUpdateLog.Stage.Drain, progress.Stage);
        var escalated = await api.StartDetailedAsync(force: true, escalate: true, actionId: "act-7");
        Assert.True(escalated.Forced && escalated.AlreadyRunning);
        var cancel = await api.CancelAsync("act-7");
        Assert.True(cancel.Cancelled && cancel.PendingExit);
    }

    [Fact]
    public async Task P1_DeltaSyncProjectPagingModelsGroupsVaultAndConfigIssues()
    {
        var gw = new FakeListsGateway((method, p) =>
        {
            if (method == "projects.tree")
            {
                return Task.FromResult<JsonNode>(J.Parse("""
                    {"projects":[{"id":"p1","label":"Demo","path":"/tmp/demo","hasMore":true,"nextCursor":"c2","sessionCount":8,"shelfSessions":[{"id":"s-pin"}],"repos":[]}]}
                    """)!);
            }
            if (method == "projects.project_sessions")
            {
                return Task.FromResult<JsonNode>(J.Parse("""
                    {"project":{"id":"p1","repos":[{"id":"r1","label":"demo","path":"/tmp/demo","sessionCount":1,
                     "groups":[{"id":"main","label":"main","isMain":true,"sessionCount":1,"sessions":[{"id":"s9","title":"Paged","project_id":"p1"}]}]}]},
                     "hasMore":false,"nextCursor":null,"sessionCount":1}
                    """)!);
            }
            if (method == "session.create")
                return Task.FromResult<JsonNode>(new JsonObject { ["stored_session_id"] = "s-created" });
            return Task.FromResult<JsonNode>(new JsonObject { ["ok"] = true });
        });
        var store = new SessionStore(gw, new MemoryDeviceStore()) { BotOrder = ["otto"] };

        Assert.True(store.ApplySessionsChangedDelta(new JsonObject()));
        var delta = J.Parse("""{"broadcast_id":"b1","changes":[{"profile":"otto","seq":2,"deleted_ids":["s-del"],"full_refresh":false,"tree_changed":true}]}""");
        Assert.True(store.ApplySessionsChangedDelta(delta));
        Assert.False(store.ApplySessionsChangedDelta(delta));

        gw.SupportsProjectSessionsPaging = false;
        await store.LoadProjectsAsync(force: true, perProjectLimit: 5, pinnedIds: ["s-pin"]);
        Assert.Null(gw.Calls.Last(c => c.Method == "projects.tree").Params["per_project_limit"]);

        gw.SupportsProjectSessionsPaging = true;
        await store.LoadProjectsAsync(force: true, perProjectLimit: 5, pinnedIds: ["s-pin"]);
        Assert.Equal(5, gw.Calls.Last(c => c.Method == "projects.tree").Params.Int("per_project_limit"));
        Assert.Equal("c2", store.ProjectsByProfile["otto"][0].NextCursor);

        var page = await store.LoadProjectSessionsAsync("otto", "p1", limit: 10, cursor: "c2", pinnedIds: ["s-pin"]);
        Assert.Equal("s9", page.Sessions[0].Id);
        Assert.Equal("p1", page.Sessions[0].ProjectId);

        var newId = await store.NewChatAsync("otto", "/tmp/demo", "p1");
        Assert.Equal("s-created", newId);
        Assert.Equal("p1", gw.Calls.Last(c => c.Method == "session.create").Params.Str("project_id"));

        // ModelCapabilities + custom endpoint context_length: null clear
        var opts = ModelOptions.Parse(J.Parse("""
            {"model":"m1","provider":"acme","providers":[{"slug":"acme","name":"Acme","models":["m1"],
             "capabilities":{"m1":{"fast":true,"ultrafast":true,"reasoning":true,"can_disable_reasoning":false,"context_window":256000,"reasoning_efforts":["low","max"]}}}]}
            """));
        var caps = opts.CapabilitiesOf("acme", "m1");
        Assert.Equal(256000, caps?.ContextWindow);
        Assert.Equal(["low", "max"], caps?.SupportedReasoningEfforts);

        var epBody = new CustomEndpointDraft("ep-1", "Local", "https://api.example.com/v1", "m1", ClearContextLength: true).ToBody();
        Assert.True(epBody.ContainsKey("context_length"));
        Assert.Null(epBody["context_length"]);

        // groups.members.update & vault.update
        JsonObject? capturedMembers = null;
        var roomsApi = new HostedRoomsApi((method, p, _, _) =>
        {
            if (method == "groups.members.update") capturedMembers = (JsonObject)p.DeepClone();
            return Task.FromResult<JsonNode>(new JsonObject { ["ok"] = true });
        });
        await roomsApi.UpdateMembersAsync("otto", "room-1", 4, [new JsonObject { ["member_id"] = "m1", ["profile"] = "ivy" }], eventId: "ev-1");
        Assert.Equal(4, capturedMembers.Int("expected_revision"));
        Assert.Equal("ev-1", capturedMembers.Str("event_id"));

        JsonObject? capturedVault = null;
        var vaultApi = new VaultApi((method, p, _, _) =>
        {
            if (method == "vault.update") capturedVault = (JsonObject)p.DeepClone();
            return Task.FromResult<JsonNode>(new JsonObject { ["id"] = "v-1" });
        });
        var vid = await vaultApi.UpdateAsync("v-1", label: "Example", origin: "https://example.com", secret: new JsonObject { ["username"] = "demo" }, profile: "otto");
        Assert.Equal("v-1", vid);
        Assert.Null(capturedVault.Obj("secret")?["password"]);

        // GET /api/config/issues
        using var cfgSession = MakeSession(_ => JsonResp(HttpStatusCode.OK, """{"issues":[{"severity":"error","message":"Bad URL","hint":"Use https://"}]}"""));
        var issues = await new ConfigIssuesApi(cfgSession).FetchAsync("otto");
        Assert.Single(issues);
        Assert.True(issues[0].IsError);
        Assert.Equal("Use https://", issues[0].Hint);
    }

    // ------------------------------------------------------------------ P2 (#12-#15)

    [Fact]
    public async Task P2_RosterTasksHistoryWorktreesFsExportPreviewsPruneCronAndCloud()
    {
        var work = WorkingLedgerWatch.ParseRosterWork(J.Parse("""
            {"sessions":[{"session_id":"s1","subagents":1,"background":0,
              "tasks":[{"subagent_id":"sub-1","goal":"Build app","status":"running","started_at":1700000000}]}]}
            """));
        Assert.Single(work["s1"].Tasks);
        Assert.Equal("Build app", work["s1"].Tasks[0].Goal);

        var snap = SessionHistorySnapshot.Parse(J.Parse("""{"count":4,"messages":[],"fork_after_row_id":19}"""));
        Assert.Equal(19, snap.ForkAfterRowId);

        using var session = MakeSession(req =>
        {
            var p = req.RequestUri!.AbsolutePath;
            return p switch
            {
                "/api/sessions/s1/messages/77" => JsonResp(HttpStatusCode.OK, """{"message":{"id":77,"role":"assistant","content":"FULL"}}"""),
                "/api/profiles/otto/export/download" => new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent([0x1F, 0x8B, 0x08, 0x00]) },
                "/api/git/github-pr" => JsonResp(HttpStatusCode.OK, """{"owner":"acme","repo":"demo","number":7,"title":"PR 7","state":"open"}"""),
                "/api/linear/issue" => JsonResp(HttpStatusCode.OK, """{"workspace":"acme","identifier":"ENG-7","title":"Issue 7","state":"Todo","labels":["v1"]}"""),
                "/api/cloud/machines" => JsonResp(HttpStatusCode.OK, """{"loggedIn":true,"machines":[{"id":"ag-1","name":"Demo","status":"running"}]}"""),
                "/api/cloud/agents/ag-1/token" => JsonResp(HttpStatusCode.OK, """{"token":"tok-fresh","expiresAt":1800000000}"""),
                _ => JsonResp(HttpStatusCode.NotFound, "{}"),
            };
        });
        await using var client = new HermesClient(session);
        var fullMsg = await client.FetchMessageAsync("otto", "s1", 77);
        Assert.Equal("FULL", fullMsg.Str("content"));

        var archive = await ProfileExportApi.DownloadAsync(session, "otto");
        Assert.Equal("otto-export.tar.gz", archive.Filename);
        Assert.Equal((byte)0x1F, archive.Data[0]);

        var wts = await new SessionWorktreesApi((_, _, _, _) =>
            Task.FromResult<JsonNode>(J.Parse("""{"worktrees":[{"path":"/tmp/wt","branch":"main","repo":"/tmp/r"}]}""")!))
            .FetchAsync("s1", "otto");
        Assert.Single(wts);
        Assert.Equal("main", wts[0].Branch);

        var ws = new ChatWorkspace(new FakeWorkspaceRest(
            (path, _) => path switch
            {
                "/api/status" => (200, """{"fs_rename":true,"fs_rename_pending":false}"""),
                "/api/fs/stat" => (200, """{"path":"/tmp/b.txt","size":42,"stamp":"st-1"}"""),
                _ => (404, "{}"),
            },
            (_, _, _) => (200, """{"ok":true,"path":"/tmp/b.txt"}""")), "otto");
        Assert.True((await ws.RenameCapabilityAsync()).Supported);
        Assert.Equal("/tmp/b.txt", await ws.RenameAsync("/tmp/a.txt", "b.txt"));
        Assert.Equal(42, (await ws.StatAsync("/tmp/b.txt"))?.Size);

        var previews = new LinkPreviewApi(session);
        Assert.Equal("PR 7", (await previews.GetGitHubPRAsync("acme", "demo", 7))?.Title);
        Assert.Equal("ENG-7", (await previews.GetLinearIssueAsync("acme", "ENG-7"))?.Identifier);

        var pruned = await new SessionPruneApi((_, _, _, _) =>
            Task.FromResult<JsonNode>(J.Parse("""{"deleted":2,"skipped":1,"skipped_ids":["s-pin"]}""")!))
            .PruneAsync(ids: ["s1", "s2", "s-pin"], empty: true);
        Assert.Equal(2, pruned.Deleted);
        Assert.Equal(["s-pin"], pruned.SkippedIds);

        var bp = Blueprint.Parse(J.Parse("""
            {"key":"brief","title":"Brief","fields":[{"name":"time","type":"time","default":"09:00"},{"name":"deliver","type":"enum","default":"origin"}],
             "prefill":{"time":"06:45","deliver":"origin"}}
            """))!;
        var vals = JobBlueprints.InitialValues(bp);
        Assert.Equal("06:45", vals["time"]);
        Assert.Equal("local", vals["deliver"]);

        var cloud = new GatewayCloudApi(session);
        Assert.Single((await cloud.MachinesAsync()).Machines);
        Assert.Equal("tok-fresh", (await cloud.MintAgentTokenAsync("ag-1", rejectedToken: "old"))?.Token);
    }

    // ------------------------------------------------------------------ P2 (#16 Windows-only device.* bridge)

    [Fact]
    public async Task P2_WindowsDeviceBridgeLifecycleGrantExecCancelAndRelease()
    {
        var now = new DateTimeOffset(2026, 12, 8, 12, 0, 0, TimeSpan.Zero);
        var env = new UserDeviceEnvironment(
            Os: "windows", OsVersion: "10.0.26100", Arch: "x64", Hostname: "demo-pc", Username: "demo",
            Home: @"C:\Users\demo", Shell: @"C:\Program Files\Git\bin\bash.exe", ShellAvailable: true,
            Cwd: @"C:\Users\demo", TempDir: @"C:\Temp", ComputerUse: false, AppVersion: "1.0.0");

        var execStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var execCancelled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var runner = new FakeCommandRunner(async (cmd, ct) =>
        {
            if (cmd.Command == "sleep 60")
            {
                execStarted.TrySetResult();
                try { await Task.Delay(TimeSpan.FromSeconds(30), ct); }
                catch (OperationCanceledException) { execCancelled.TrySetResult(); return new DeviceExecOutput("cancelled", 130, false); }
            }
            return new DeviceExecOutput($"ran:{cmd.Command}", 0, false);
        });

        using var bridge = new DeviceBridge(deviceId: "win-demo-1", environment: env, runner: runner, now: () => now);

        // 1. Default mode is Off -> UserDeviceOff descriptor and authorize denied
        var offDesc = bridge.BuildDescriptor();
        Assert.Equal("off", offDesc.Str("mode"));
        Assert.Null(offDesc["shell"]);
        var (offAuth, _, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["tool"] = "terminal", ["summary"] = "echo hi",
        });
        Assert.True(offAuth.Bool("denied"));

        // 2. Ask mode with interactive approval -> mints single-use grant; second exec fails after consumption
        bridge.Mode = DeviceBridgeMode.Ask;
        var askDesc = bridge.BuildDescriptor();
        Assert.Equal("ask", askDesc.Str("mode"));
        Assert.Equal("windows", askDesc.Str("os"));
        Assert.True(askDesc.Bool("shell_available"));
        bridge.AuthorizePromptAsync = (prompt, _) => Task.FromResult(new DeviceAuthorizeDecision(true, Scope: "once", ExpiresInSeconds: 60));

        var (authRes, authErr, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["tool"] = "terminal", ["summary"] = "echo ok",
        });
        Assert.Null(authErr);
        var onceGrant = authRes.Str("grant")!;
        Assert.Equal("once", authRes.Str("scope"));

        var (execRes, execErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["exec_id"] = "ex-1",
            ["grant"] = onceGrant, ["command"] = "echo ok", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Null(execErr);
        Assert.Equal("ran:echo ok", execRes.Str("output"));
        Assert.Equal(0, execRes.Int("exit_code"));

        // Reusing a consumed `once` grant must fail with 4003
        var (_, reuseErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["exec_id"] = "ex-2",
            ["grant"] = onceGrant, ["command"] = "echo again", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, reuseErr);

        // 3. Always mode -> mints session grant, supports cancel & release
        bridge.Mode = DeviceBridgeMode.Always;
        var (alwaysAuth, _, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["tool"] = "terminal", ["summary"] = "sleep",
        });
        var sessionGrant = alwaysAuth.Str("grant")!;
        Assert.Equal("session", alwaysAuth.Str("scope"));

        var slowTask = bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["exec_id"] = "ex-slow",
            ["grant"] = sessionGrant, ["command"] = "sleep 60", ["login"] = false, ["timeout_s"] = 60,
        });
        await execStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var (cancelRes, _, _) = await bridge.HandleRequestAsync("device.cancel", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["exec_id"] = "ex-slow",
        });
        Assert.True(cancelRes.Bool("cancelled"));
        await execCancelled.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var (slowRes, _, _) = await slowTask;
        Assert.Equal(130, slowRes.Int("exit_code"));

        // Release revokes the session grant cleanly
        var (relRes, _, _) = await bridge.HandleRequestAsync("device.release", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["grant"] = sessionGrant,
        });
        Assert.True(relRes.Bool("released"));
        var (_, afterReleaseErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-demo-1", ["exec_id"] = "ex-3",
            ["grant"] = sessionGrant, ["command"] = "echo nope", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, afterReleaseErr);

        // DetectPosixShell reports false when Git Bash isn't installed on Windows
        var (_, missingWinShell) = UserDeviceEnvironment.DetectPosixShell("windows", _ => false);
        Assert.False(missingWinShell);
        var (foundWinShell, hasWinShell) = UserDeviceEnvironment.DetectPosixShell("windows", p => p.EndsWith(@"Git\bin\bash.exe", StringComparison.OrdinalIgnoreCase));
        Assert.True(hasWinShell);
        Assert.Contains("bash.exe", foundWinShell);
    }
}
