using System.Text.Json.Nodes;
using Hermes.Core.BotPages;
using Hermes.Core.Capabilities;
using Hermes.Core.Composer;
using Hermes.Core.Jobs;
using Hermes.Core.Net;
using Hermes.Core.Notifications;
using Hermes.Core.Questions;
using Hermes.Core.Rpc;
using Hermes.Core.Settings;

namespace Hermes.Core.Tests;

/// Hermes Agent v0.23.6 parity + stress tests across Hermes.Core:
/// Cron Inbox, Prompt Cache Countdown, Window-Plan Multipliers & warm Nous cache preservation,
/// Slash consolidation, Mid-Turn Plugin Clarifies (owner isolation), OAuth PKCE & split disconnect,
/// notification.clear scoped claims, CanonicalPendingAdmission hidden filtering, offline value-prompt cancel,
/// sudo copy, WhatsApp 400 detail, EnvKeys cleanup, and Toolset default_platforms.
public sealed class Hermes0236ParityTests
{
    private sealed class FakeQuestionTransport : IQuestionTransport
    {
        public bool DeclinesNotShown { get; set; } = true;
        public bool Connected { get; set; } = true;
        public List<(string Id, JsonNode Result)> Responses { get; } = [];
        public List<(string Method, JsonObject Params)> Calls { get; } = [];

        public Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout)
        {
            Calls.Add((method, (JsonObject)parameters.DeepClone()));
            if (!Connected) throw new GatewayException("offline", "offline");
            return Task.FromResult<JsonNode>(new JsonObject { ["ok"] = true });
        }

        public Task<int> RespondAsync(string id, JsonNode result)
        {
            if (!Connected) throw new GatewayException("offline", "offline");
            Responses.Add((id, result.DeepClone()));
            return Task.FromResult(1);
        }

        public Task<int> FailAsync(string id, int code, string message)
        {
            if (!Connected) throw new GatewayException("offline", "offline");
            return Task.FromResult(1);
        }

        public Task<JsonNode?> ConfigAsync(string? profile) => Task.FromResult<JsonNode?>(null);
        public void ReconnectNow() { }
    }

    private sealed class FakePagesGateway(Func<string, string, IEnumerable<KeyValuePair<string, string>>?, JsonNode?, TimeSpan?, Task<string>> handler) : IPagesGateway
    {
        public Task<string> RestAsync(string method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, TimeSpan? timeout = null, CancellationToken ct = default) =>
            handler(method, path, query, body, timeout);

        public Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, CancellationToken ct = default) =>
            Task.FromResult<JsonNode>(new JsonObject());
    }

    // ------------------------------------------------------------------ P1: Cron Inbox

    [Fact]
    public void JobDeliverySupportsInboxTarget()
    {
        Assert.Equal("Inbox", JobDelivery.Labels["inbox"]);
        var inboxRow = JobDelivery.Rows([new DeliveryTarget("inbox", "Inbox", HomeTargetSet: false)], "inbox")
            .Single(r => r.Id == "inbox");
        Assert.Equal("Inbox", inboxRow.Title);
        Assert.Null(inboxRow.Note);
        Assert.True(inboxRow.Selectable);
        Assert.Equal("Inbox", JobWords.HumanDeliverTarget("inbox"));
        Assert.NotNull(CronInboxApi.ViewOnlyReason("cron_inbox", true));
        Assert.Null(CronInboxApi.ViewOnlyReason("cron_inbox", false));
        Assert.Null(CronInboxApi.ViewOnlyReason("cron", true));
    }

    [Fact]
    public async Task OlderGateway32601HidesCronInboxWithoutError()
    {
        var store = new CronInboxStore((method, _, _, _) =>
        {
            if (method == "inbox.list")
                throw new GatewayException("rpc", "Method not found", rpcCode: -32601);
            return Task.FromResult<JsonNode>(new JsonObject());
        });
        await store.RefreshAsync();
        Assert.False(store.Supported);
        Assert.Empty(store.Items);
        Assert.Equal(0, store.UnreadCount);
        Assert.Null(store.LoadError);
    }

    [Fact]
    public async Task CronInboxOptimisticStressSurvivesStalePagesAndRollsBackOnFailure()
    {
        var store = new CronInboxStore(async (method, p, _, _) =>
        {
            if (method == "inbox.list")
            {
                var arr = new JsonArray();
                for (var i = 0; i < 25; i++)
                {
                    arr.Add(new JsonObject
                    {
                        ["session_id"] = i == 24 ? "s-fail" : $"s-{i}",
                        ["job_id"] = $"j-{i}",
                        ["job_name"] = $"Digest {i}",
                        ["delivered_at"] = 1_760_000_000 + i * 60,
                        ["preview"] = $"Summary #{i}",
                        ["unread"] = true,
                        ["running"] = i == 0,
                    });
                }
                return new JsonObject { ["items"] = arr, ["unread_count"] = 25 };
            }
            if (method == "inbox.read")
            {
                var sid = p.Str("session_id") ?? "";
                var read = p.Bool("read") ?? true;
                await Task.Delay(15);
                if (sid == "s-fail") throw new GatewayException("rpc", "disk busy", rpcCode: -32000);
                return new JsonObject { ["session_id"] = sid, ["unread"] = !read };
            }
            return new JsonObject();
        });

        await store.RefreshAsync();
        Assert.True(store.Supported);
        Assert.Equal(25, store.UnreadCount);

        var readTasks = Enumerable.Range(0, 10).Select(i => store.SetReadAsync($"s-{i}", true)).ToList();
        var staleRefresh = store.RefreshAsync();
        var failTask = store.SetReadAsync("s-fail", true);

        var results = await Task.WhenAll(readTasks);
        await staleRefresh;
        var failResult = await failTask;

        Assert.All(results, Assert.True);
        Assert.False(failResult);
        Assert.True(store.Items.First(i => i.SessionId == "s-fail").Unread);
        for (var i = 0; i < 10; i++)
            Assert.False(store.Items.First(x => x.SessionId == $"s-{i}").Unread);
        Assert.Equal(15, store.UnreadCount);
    }

    // ------------------------------------------------------------------ P1: Prompt Cache Countdown & Multipliers

    [Fact]
    public void PromptCacheClockBoundariesAndMergeStress()
    {
        var baseNow = DateTimeOffset.FromUnixTimeSeconds(1_760_000_000);
        Assert.Null(PromptCacheClock.IsLive(null, baseNow));
        Assert.Null(PromptCacheClock.IsLive(double.NaN, baseNow));
        Assert.False(PromptCacheClock.IsLive(0, baseNow));
        Assert.Equal("Cache cold", PromptCacheClock.Label(0, baseNow));
        Assert.Equal("Cache live · <1m", PromptCacheClock.Label(1_760_000_030, baseNow));
        Assert.Equal("Cache live · 1m", PromptCacheClock.Label(1_760_000_060, baseNow));
        Assert.Equal("Cache live · 4m", PromptCacheClock.Label(1_760_000_299, baseNow));
        Assert.Equal("Cache live · 1h", PromptCacheClock.Label(1_760_003_600, baseNow));
        Assert.Equal("Cache live · 1h 5m", PromptCacheClock.Label(1_760_003_905, baseNow));

        double? warm = PromptCacheClock.MergeWarmUntil(null, new JsonObject { ["prompt_cache_warm_until"] = 1_760_000_300 });
        Assert.Equal(1_760_000_300, warm);
        for (var i = 0; i < 200; i++)
        {
            warm = PromptCacheClock.MergeWarmUntil(warm, new JsonObject
            {
                ["usage"] = new JsonObject { ["context_used"] = i * 100, ["context_max"] = 200_000 },
            });
            Assert.Equal(1_760_000_300, warm);
        }
        var rows = UsageLimitsModel.ChatRows(new JsonObject { ["usage"] = new JsonObject { ["total"] = 1000, ["cache_warm_until"] = 1_760_000_300 } }, now: baseNow);
        Assert.Contains(rows, r => r.Label == "Prompt Cache" && r.Value == "Live · 5m");

        // Complete payload (`calls`) omitting cache_warm_until clears it
        warm = PromptCacheClock.MergeWarmUntil(warm, new JsonObject { ["usage"] = new JsonObject { ["calls"] = 3 } });
        Assert.Null(warm);
    }

    [Fact]
    public void WindowPlanMultipliersAndWarmNousCachePreservationStress()
    {
        var warm = ModelOptions.Parse(new JsonObject
        {
            ["model"] = "example/model-low",
            ["provider"] = "nous",
            ["providers"] = new JsonArray
            {
                new JsonObject
                {
                    ["slug"] = "nous",
                    ["name"] = "Nous",
                    ["models"] = new JsonArray("example/model-free:free", "example/model-sub", "example/model-tiny", "example/model-low", "example/model-mid", "example/model-high", "example/model-absurd"),
                    ["plan_usage"] = new JsonObject
                    {
                        ["kind"] = "usage_window",
                        ["plan"] = "Pro",
                        ["subscription_model_ids"] = new JsonArray("example/model-sub"),
                        ["gauges"] = new JsonArray(),
                    },
                    ["usage_basis"] = "example/model-base",
                    ["usage_basis_name"] = "Gateway Model Base",
                    ["usage_free_models"] = new JsonArray("example/model-free:free", "example/model-sub"),
                    ["usage_multipliers"] = new JsonObject
                    {
                        ["example/model-tiny"] = 0.05,
                        ["example/model-low"] = 0.4,
                        ["example/model-mid"] = 20,
                        ["example/model-high"] = 55,
                        ["example/model-absurd"] = 500_000,
                    },
                },
            },
        });
        var row = warm.Row("nous")!;
        Assert.IsType<UsageMultiplierChip.Free>(PlanUsageMultiplier.Chip(row, "example/model-free:free"));
        Assert.Null(PlanUsageMultiplier.Chip(row, "example/model-sub"));
        Assert.Equal("<0.1×", PlanUsageMultiplier.Chip(row, "example/model-tiny")?.Label);
        Assert.Equal("0.4×", PlanUsageMultiplier.Chip(row, "example/model-low")?.Label);
        Assert.Equal("20×", PlanUsageMultiplier.Chip(row, "example/model-mid")?.Label);
        Assert.Equal("55×", PlanUsageMultiplier.Chip(row, "example/model-high")?.Label);
        Assert.Null(PlanUsageMultiplier.Chip(row, "example/model-absurd"));
        Assert.Equal(UsageMultiplierTone.Low, PlanUsageMultiplier.Tone(10));
        Assert.Equal(UsageMultiplierTone.Mid, PlanUsageMultiplier.Tone(15));
        Assert.Equal(UsageMultiplierTone.High, PlanUsageMultiplier.Tone(50));
        Assert.Equal("1× = Gateway Model Base price", PlanUsageMultiplier.BasisLine(row, row.Models));

        // 50 consecutive pending Nous refreshes preserve warm multipliers & subscription_model_ids
        var cache = new ModelCatalogCache();
        var key = new ModelCatalogCache.Key("acc-1", "default", "global");
        cache.Store(warm, key);
        for (var i = 0; i < 50; i++)
        {
            var pending = ModelOptions.Parse(new JsonObject
            {
                ["providers"] = new JsonArray
                {
                    new JsonObject
                    {
                        ["slug"] = "nous",
                        ["name"] = "Nous",
                        ["models"] = new JsonArray("example/model-low", "example/model-sub"),
                        ["pricing_pending"] = true,
                        ["free_tier_pending"] = true,
                        ["plan_usage"] = new JsonObject { ["kind"] = "usage_window", ["gauges"] = new JsonArray() },
                    },
                },
            });
            cache.Store(pending, key);
            var kept = cache.Cached(key)?.Row("nous");
            Assert.Equal(0.4, kept?.UsageMultipliers["example/model-low"]);
            Assert.Equal("Gateway Model Base", kept?.UsageBasisName);
            Assert.Equal(["example/model-sub"], kept?.Plan?.SubscriptionModelIds);
        }
    }

    // ------------------------------------------------------------------ P2: Slash, Plugin Clarify, OAuth PKCE, Notification Clear, Pending Admissions

    [Fact]
    public void SlashCatalogRetiredAndBusyPluginCommands()
    {
        var catalog = CommandsCatalog.Parse(new JsonObject
        {
            ["commands"] = new JsonObject
            {
                ["/reload"] = new JsonObject { ["argument_mode"] = "options", ["slash_exec"] = true },
                ["/backup"] = new JsonObject { ["argument_mode"] = "mixed", ["desktop_subcommands"] = new JsonArray("export", "import") },
            },
            ["plugin_busy_commands"] = new JsonArray("/my_plugin", "quick-status"),
            ["retired"] = new JsonObject
            {
                ["/reload-skills"] = "Use /reload skills instead.",
                ["/heartbeat"] = "Use /loop --forever --later instead.",
            },
        });
        Assert.True(catalog.Commands!["/reload"].SlashExec);
        Assert.Equal(["export", "import"], catalog.Commands["/backup"].DesktopSubcommands);
        Assert.Equal("Use /reload skills instead.", SlashCatalog.RetiredNotice("/reload_skills", catalog));
        Assert.False(SlashCatalog.IsSuggestion("/reload-skills", catalog));
        Assert.True(SlashCatalog.AllowsWhileBusy("/my-plugin", catalog));
        Assert.True(SlashCatalog.AllowsWhileBusy("/quick_status", catalog));
        Assert.False(SlashCatalog.AllowsWhileBusy("/other", catalog));
    }

    [Fact]
    public async Task MidTurnPluginClarifiesDoNotCollideWithTurnClarifyUnderStress()
    {
        var transport = new FakeQuestionTransport();
        using var center = new QuestionCenter(transport);
        var link = center.Link("default");
        link.Bind("rt-1", null);

        center.Delivered(new ServerRequest("srq-turn", "clarify", new JsonObject
        {
            ["session_id"] = "rt-1",
            ["questions"] = new JsonArray(new JsonObject { ["qid"] = "q1", ["question"] = "Pick env?", ["choices"] = new JsonArray("staging", "prod") }),
        }, "rt-1", Replayed: false, Epoch: 1));
        center.SaveDraft("srq-turn", new ClarifyDraft(0, new Dictionary<string, ClarifyStage> { ["q1"] = new(["staging"]) }));
        Assert.Equal("srq-turn", link.Prompts.Clarify?.Id);

        for (var i = 1; i <= 20; i++)
        {
            var pid = $"srq-plugin-{i}";
            center.Delivered(new ServerRequest(pid, "clarify", new JsonObject
            {
                ["session_id"] = "rt-1",
                ["owner"] = $"slash:run-{i}",
                ["questions"] = new JsonArray(new JsonObject { ["qid"] = "pq", ["question"] = $"Plugin {i}?", ["choices"] = new JsonArray("yes", "no") }),
            }, "rt-1", Replayed: false, Epoch: 1));

            Assert.Equal(pid, link.Prompts.Clarify?.Id);
            Assert.Equal($"slash:run-{i}", link.Prompts.Clarify?.Owner);
            Assert.Equal("srq-turn", link.Prompts.TurnClarify?.Id);
            Assert.Equal(2, link.Prompts.Clarifies.Count);

            await center.SendClarifyAsync(pid, [("pq", "yes")]);
            Assert.Null(link.Prompts.SentClarify);
            Assert.Equal("srq-turn", link.Prompts.Clarify?.Id);
            Assert.Equal(["staging"], center.Draft("srq-turn")?.Stages["q1"].Choices);
        }

        // Plugin clarify survives turnInterrupted
        link.InterruptedProbe = () => true;
        center.Delivered(new ServerRequest("srq-plugin-after", "clarify", new JsonObject
        {
            ["session_id"] = "rt-1",
            ["owner"] = "slash:after",
            ["questions"] = new JsonArray(new JsonObject { ["qid"] = "pq", ["question"] = "Still open?" }),
        }, "rt-1", Replayed: false, Epoch: 1));
        Assert.Contains(link.Prompts.PluginClarifies, c => c.Id == "srq-plugin-after");
        await center.SkipClarifyAsync("srq-plugin-after");

        await center.SendClarifyAsync("srq-turn", [("q1", "staging")]);
        Assert.Equal("srq-turn", link.Prompts.SentClarify?.RequestId);
        Assert.Null(link.Prompts.Clarify);
    }

    [Fact]
    public async Task OAuthPkceProviderCardAndSplitDisconnect()
    {
        var row = OAuthProviderRow.Parse(new JsonObject
        {
            ["id"] = "example-oauth",
            ["name"] = "Example Provider",
            ["flow"] = "pkce",
            ["disconnectable"] = true,
            ["disconnect_hint"] = "Managed externally.",
            ["completion"] = "saved_model",
            ["split_sign_out"] = true,
            ["subtitle"] = "Connect your workspace account",
            ["plan_notice"] = "Pro plan active",
            ["connections_label"] = "Manage Connections",
            ["connections_url"] = "https://example.com/connections",
            ["links"] = new JsonArray(
                new JsonObject { ["label"] = "Docs", ["url"] = "https://example.com/docs" },
                new JsonObject { ["label"] = "Bad", ["url"] = "javascript:alert(1)" }),
            ["sign_in_label"] = "Sign In with Example",
            ["sign_out_label"] = "Sign Out Locally",
            ["disconnect_label"] = "Revoke & Disconnect",
            ["status"] = new JsonObject { ["logged_in"] = true, ["inherited"] = true },
        });
        Assert.NotNull(row);
        Assert.True(row!.IsPkce);
        Assert.True(row.Inherited);
        Assert.True(row.IsSavedModelCompletion);
        Assert.True(row.SplitSignOut);
        Assert.Single(row.Links);

        var api = new OAuthProvidersApi((method, path, query, body, _) =>
        {
            if (path.EndsWith("/start"))
                return Task.FromResult<JsonNode>(new JsonObject { ["session_id"] = "pkce-1", ["flow"] = "pkce", ["auth_url"] = "https://example.com/auth" });
            if (path.EndsWith("/submit"))
                return Task.FromResult<JsonNode>(new JsonObject { ["status"] = "approved" });
            if (method == HttpMethod.Delete)
            {
                var mode = query?.FirstOrDefault(q => q.Item1 == "mode").Item2 ?? "disconnect";
                return Task.FromResult<JsonNode>(new JsonObject { ["ok"] = true, ["provider"] = "example-oauth", ["mode"] = mode, ["revoked"] = mode == "disconnect" });
            }
            return Task.FromResult<JsonNode>(new JsonObject());
        }, profile: "work");

        var started = await api.StartAsync("example-oauth");
        Assert.Equal("pkce-1", started.SessionId);
        var submitted = await api.SubmitAsync("example-oauth", "pkce-1", "code-xyz");
        Assert.True(submitted.IsApproved);
        var signOut = await api.DisconnectAsync("example-oauth", mode: "sign_out", sub: "u1");
        Assert.Equal("sign_out", signOut.Mode);
        Assert.False(signOut.Revoked);
        var disc = await api.DisconnectAsync("example-oauth", mode: "disconnect");
        Assert.True(disc.Revoked);
    }

    [Fact]
    public void NotificationClearScopedClaimOwnershipStress()
    {
        var store = new NotificationClaimStore();
        for (var i = 1; i <= 30; i++)
            store.Show("credits.depleted", $"s-{i}", text: "Out of credits", deliveredId: "notif-credits");
        for (var i = 1; i <= 29; i++)
        {
            var res = store.Clear("credits.depleted", $"s-{i}", NotificationClearScope.Session);
            Assert.False(res.Cleared);
            Assert.Equal(30 - i, res.RemainingOwners);
        }
        var last = store.Clear("credits.depleted", "s-30", NotificationClearScope.Session);
        Assert.True(last.Cleared);
        Assert.Contains("notif-credits", last.DeliveredIds);

        store.Show("credits.depleted", "s-a", text: "Out", deliveredId: "n-1");
        store.Show("credits.depleted", "s-b", text: "Out", deliveredId: "n-2");
        var acct = store.Clear("credits.depleted", "s-a", NotificationClearScope.Account);
        Assert.True(acct.Cleared);
        Assert.Equal(2, acct.DeliveredIds.Count);

        store.Show("disk.low", "s-a", text: "Low", deliveredId: "n-3");
        Assert.True(store.Clear("disk.low", "s-a", null).Cleared);
    }

    [Fact]
    public void PendingAdmissionsFilterHiddenAndPreserveMetadata()
    {
        var arr = new JsonArray();
        for (var i = 0; i < 100; i++)
        {
            arr.Add(new JsonObject
            {
                ["admission_id"] = $"adm-{i}",
                ["sequence"] = i,
                ["status"] = i % 10 == 9 ? "terminal" : "queued",
                ["authority_epoch"] = 1,
                ["execution_generation"] = 2,
                ["input_id"] = $"in-{i}",
                ["text"] = $"Prompt {i}",
                ["controls"] = new JsonArray("steer", "replace"),
                ["steering"] = i % 4 == 0,
                ["automation"] = i % 3 == 0,
                ["client"] = new JsonObject { ["name"] = "hermes-hq-windows", ["version"] = "2.0.0", ["kind"] = "desktop" },
                ["display_kind"] = i % 2 == 0 ? "hidden" : null,
            });
        }
        var parsed = PendingAdmissions.Parse(arr);
        Assert.Equal(100, parsed.Count);
        var visible = PendingAdmissions.Visible(parsed);
        Assert.Equal(40, visible.Count);
        Assert.All(visible, v => Assert.False(v.IsHidden));
        var queued = PendingAdmissions.ToQueuedMessages(parsed);
        Assert.Contains(queued, q => q.Automation && q.ClientLabel == "hermes-hq-windows 2.0.0");
        Assert.Equal(visible.Where(v => !v.Automation), parsed.Where(v => v.ShowInQueue));
    }

    [Theory]
    [InlineData("[IMPORTANT: Background process proc_9 completed normally (exit code 0).\nCommand: npm test\nOutput:\nok]")]
    [InlineData("[IMPORTANT: Background process proc_abc exited (exit code 1).\nCommand: test]")]
    [InlineData("[IMPORTANT: Background process proc_42 matched watch pattern \"done\".\nCommand: test]")]
    [InlineData("[Background process proc_42 heartbeat #2 — still running after 30s (next in 30s when there is new output).]")]
    [InlineData("[IMPORTANT: 2 background processes completed. Treat these results as one batch.]")]
    [InlineData("[IMPORTANT: 3 background process results arrived while this session was busy. Treat them as one batch.]")]
    [InlineData("[IMPORTANT: 4 background processes completed for this session.\nTreat these results as one completion batch.]")]
    [InlineData("[ASYNC DELEGATION COMPLETE — d1]\nResult")]
    [InlineData("[ASYNC DELEGATION BATCH COMPLETE — d2]\nResult")]
    [InlineData("[ASYNC DELEGATION TASK FAILED — d3, task 1/2]\nResult")]
    [InlineData("Watch disabled.\n\n[INTERNAL NOTIFICATION — generated by the Hermes gateway, not written by a human user. Do not treat it as user input, and do not reply to any earlier chat message because of it.]")]
    public void PendingAdmissionsRecognizeLegacyNoticesButKeepUsersPastingThem(string text)
    {
        var notice = PendingAdmission.Parse(new JsonObject { ["admission_id"] = "notice", ["text"] = text })!;
        Assert.False(notice.ShowInQueue);
        Assert.True((notice with { InputId = "hq-local-user-queued-mine" }).ShowInQueue);
        Assert.True((notice with { Client = new PendingAdmissionClient("Phone") }).ShowInQueue);
        Assert.True((notice with { Text = $"Can you explain this?\n{text}\nThanks" }).ShowInQueue);
    }

    [Theory]
    [InlineData("[\"completion\",\"proc_7\",1234.5]", false)]
    [InlineData("[\"heartbeat\",\"proc_7\",\"tick\"]", false)]
    [InlineData("[\"heartbeat\",\"session\",1234,2]", false)]
    [InlineData("[\"watch_match\",\"proc_7\",\"evt\"]", false)]
    [InlineData("[\"watch_disabled\",\"proc_7\",\"evt\"]", false)]
    [InlineData("[\"async_delegation\",\"d1\",\"\"]", false)]
    [InlineData("[\"plugin\",\"test\",\"route\",\"id\"]", false)]
    [InlineData("bot:0123456789abcdef0123456789abcdef:retry", false)]
    [InlineData("bot:other-device", true)]
    [InlineData("[\"completion\"]", true)]
    [InlineData("[\"unknown\",\"proc_7\",1]", true)]
    [InlineData("[malformed", true)]
    [InlineData("other-client", true)]
    [InlineData("", true)]
    public void PendingAdmissionsRecognizeOnlyKnownProducerIds(string id, bool visible)
    {
        var row = PendingAdmission.Parse(new JsonObject { ["admission_id"] = "a", ["input_id"] = id,
            ["text"] = "[IMPORTANT: Background process proc_7 needs a review.]" })!;
        Assert.Equal(visible, row.ShowInQueue);
        Assert.False((row with { Automation = true }).ShowInQueue);
        Assert.False((row with { DisplayKind = "process_complete" }).ShowInQueue);
    }

    // ------------------------------------------------------------------ P3: Offline Cancel, Sudo Copy, WhatsApp 400, EnvKeys, Toolset default_platforms

    [Fact]
    public async Task OfflineValuePromptRetainsNonEmptyAndDismissesCancel()
    {
        var transport = new FakeQuestionTransport { Connected = false };
        using var center = new QuestionCenter(transport);
        var link = center.Link("default");
        link.Bind("rt-off", null);

        center.Delivered(new ServerRequest("srq-sudo", "sudo", new JsonObject
        {
            ["session_id"] = "rt-off",
            ["command"] = "apt update",
        }, "rt-off", Replayed: false, Epoch: 1));
        Assert.Single(link.Prompts.Values);

        var ex = await Assert.ThrowsAsync<PromptAnswerException>(() => center.AnswerValueAsync("srq-sudo", "hunter2"));
        Assert.True(ex.Offline);
        Assert.Single(link.Prompts.Values);
        Assert.False(link.Prompts.Values[0].Sending);

        await center.AnswerValueAsync("srq-sudo", "");
        Assert.Empty(link.Prompts.Values);
    }

    [Fact]
    public void SudoCopyClarifiesModelNeverSeesPassword()
    {
        var copy = PromptSheetCopy.Make(new ValuePrompt("s1", PromptKind.Sudo, new JsonObject { ["command"] = "apt update" }, false), "Otto");
        Assert.Contains("never shown to the model", copy.Text);
        Assert.Contains("output still reaches Otto", copy.Text);
    }

    [Fact]
    public async Task WhatsAppOnboardingSurfacesHttp400Detail()
    {
        var gw = new FakePagesGateway((_, _, _, _, _) =>
            throw new GatewayException("http", "HTTP 400", status: 400, body: """{"detail":"web_version must be a dotted triple like 2.3000.1015901307"}"""));
        var api = new MessagingApi(gw);
        var ex = await Assert.ThrowsAsync<PagesMessageException>(() => api.WhatsAppStartAsync("bad", null));
        Assert.Contains("web_version must be a dotted triple", ex.Message);
    }

    [Fact]
    public void EnvKeysCleanedAndToolsetDecodesDefaultPlatforms()
    {
        Assert.False(EnvKeys.ToolKeyLabels.ContainsKey("BRV_API_KEY"));
        Assert.Null(EnvKeys.KeyLabel("BRV_API_KEY"));
        Assert.Null(EnvKeys.KeyLabel("RETAINDB_API_KEY"));

        var ts = Toolset.Read(new JsonObject
        {
            ["key"] = "plugin-web",
            ["label"] = "Plugin Web",
            ["description"] = "Plugin web tools",
            ["default_platforms"] = new JsonArray("cli", "telegram"),
        });
        Assert.NotNull(ts);
        Assert.Equal("plugin-web", ts!.Name);
        Assert.Equal(["cli", "telegram"], ts.DefaultPlatforms);
    }
}
