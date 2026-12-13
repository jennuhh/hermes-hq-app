using System.Collections.Concurrent;
using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.PhoneCalls;

namespace Hermes.Core.Tests.PhoneCalls;

/// Intercepts the real samplehost client at its HTTP boundary. No sockets, accounts or phone calls.
public sealed class samplehostReliabilityTests
{
    private const string Key = "KEYTEST";
    private const string Account = "fixture-a";
    private const string From = "+12125550100";
    private const string To = "+12125550142";
    private static readonly PhoneSetup Saved = new()
    {
        FromNumber = From, ConnectionId = "connection", AssistantId = "assistant", OwnerName = "Alex",
    };

    private sealed record Request(string Method, string Path, string Query, string? IdempotencyKey, JsonObject Body);
    private sealed class Provider : HttpMessageHandler
    {
        public readonly ConcurrentQueue<Request> Requests = new();
        public Func<Request, Task<HttpResponseMessage?>>? Override;
        public string Connection = "connection";
        public bool Recording;
        public bool HasAssistant = true;
        public bool ProfileEnabled = true;
        public bool Alive = true;
        public bool Answered;

        public static HttpResponseMessage Json(object data, int status = 200) =>
            new((HttpStatusCode)status) { Content = new StringContent(System.Text.Json.JsonSerializer.Serialize(data), Encoding.UTF8, "application/json") };
        public static HttpResponseMessage Data(object data) => Json(new { data });
        public static HttpResponseMessage Failure(int status) => Json(new { errors = new[] { new { detail = "samplehost rejected KEYTEST" } } }, status);

        private object Number => new { id = "num", phone_number = From, status = "active", connection_id = Connection, country_iso_alpha2 = "US" };
        private static object App => new { id = "connection", application_name = "Calls", active = true, webhook_event_url = "https://example.com/events",
            outbound = new { outbound_voice_profile_id = "profile" } };
        private static object Assistant => new { id = "assistant", name = "Helper" };

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var uri = request.RequestUri!;
            var json = request.Content == null ? "" : await request.Content.ReadAsStringAsync(ct);
            Assert.Equal("https", uri.Scheme);
            Assert.Equal("api.samplehost.invalid", uri.Host);
            Assert.StartsWith("/v2/", uri.AbsolutePath);
            Assert.Equal("Bearer", request.Headers.Authorization?.Scheme);
            var key = Assert.IsType<string>(request.Headers.Authorization?.Parameter);
            Assert.DoesNotContain(key, uri.AbsoluteUri);
            Assert.DoesNotContain(key, json);
            var seen = new Request(request.Method.Method, uri.AbsolutePath[4..], Uri.UnescapeDataString(uri.Query),
                request.Headers.TryGetValues("Idempotency-Key", out var headers) ? headers.Single() : null,
                json.Length > 0 ? JsonNode.Parse(json)!.AsObject() : []);
            Requests.Enqueue(seen);
            if (key == "REJECTED") return Failure(401);
            if (Override != null && await Override(seen) is { } result) return result;
            switch (seen.Method, seen.Path)
            {
                case ("GET", "phone_numbers"): return Data(new[] { Number });
                case ("GET", "phone_numbers/num"): return Data(Number);
                case ("GET", "call_control_applications"): return Data(new[] { App });
                case ("GET", "call_control_applications/connection"): return Data(App);
                case ("GET", "ai/assistants"): return Data(HasAssistant ? new[] { Assistant } : Array.Empty<object>());
                case ("GET", "ai/assistants/assistant"):
                    return Data(new { id = "assistant", name = "Helper", greeting = "Keep this greeting.", enabled_features = new[] { "telephony", "chat" },
                        telephony_settings = new { default_texml_app_id = "keep", recording_settings = new { enabled = Recording, format = "wav" } } });
                case ("GET", "outbound_voice_profiles/profile"):
                    return Data(new { id = "profile", name = "Carrier", enabled = ProfileEnabled, whitelisted_destinations = new[] { "US" } });
                case ("GET", "balance"): return Data(new { balance = "12.50", currency = "USD" });
                case ("PATCH", "phone_numbers/num"): Connection = seen.Body["connection_id"]!.GetValue<string>(); return Data(Number);
                case ("POST", "ai/assistants"): HasAssistant = true; return Data(Assistant);
                case ("POST", "ai/assistants/assistant"):
                    Recording = seen.Body["telephony_settings"]!["recording_settings"]!["enabled"]!.GetValue<bool>();
                    return Data(Assistant);
                case ("POST", "calls"): return Data(new { call_control_id = "v3:call+1", call_leg_id = "leg+1" });
                case ("GET", "call_events"): return Data(Array.Empty<object>());
                case ("GET", "ai/conversations"): return Data(Array.Empty<object>());
                case ("GET", var path) when path.StartsWith("calls/", StringComparison.Ordinal):
                    return Data(new { is_alive = Alive, state = Answered ? "answered" : null });
                case ("POST", var path) when path.EndsWith("/actions/hangup", StringComparison.Ordinal):
                    Alive = false;
                    return Data(new { result = "ok" });
                case ("POST", var path) when path.EndsWith("/actions/ai_assistant_add_messages", StringComparison.Ordinal):
                    return Data(new { result = "ok" });
                default: throw new InvalidOperationException("Unexpected test endpoint " + seen.Method + " " + seen.Path);
            }
        }
    }

    private sealed class UnavailableKeys : IPhoneKeyStore
    {
        public string? ReadKey(string accountId) => null;
        public bool TryReadKey(string accountId, out string? value) { value = null; return false; }
        public void SaveKey(string accountId, string apiKey) => throw new NotSupportedException();
        public void DeleteKey(string accountId) => throw new NotSupportedException();
    }

    [Fact]
    public async Task UnavailableCredentialsAreNotTreatedAsANewAccount()
    {
        using var f = new Fixture();
        var keys = new UnavailableKeys();
        var controller = new PhoneCallController(Account, f.Api, keys, f.History, f.Settings);
        var editor = new PhoneSettingsSession(controller, f.Api, keys);
        Assert.Null(editor.HasStoredKey);
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() => editor.ConnectAsync(Key));
        Assert.Contains("Credential Locker", error.Message);
        Assert.Empty(f.Provider.Requests);
        Assert.False(controller.IsReady);
    }

    private sealed class Fixture : IDisposable
    {
        public readonly Provider Provider = new();
        public readonly MemoryPhoneKeyStore Keys = new();
        public readonly MemoryPhoneHistoryStore History = new();
        public readonly MemoryStore Settings = new();
        public readonly samplehostApi Api;
        public readonly PhoneCallController Calls;
        public readonly PhoneSettingsSession Editor;
        public Fixture(bool connected = false)
        {
            Api = new samplehostApi(handler: Provider);
            Calls = Reload();
            if (connected) { Calls.SaveApiKey(Key); Calls.SaveSetup(Saved); }
            Editor = new PhoneSettingsSession(Calls, Api, Keys);
        }

        public PhoneCallController Reload() => new(Account, Api, Keys, History, Settings);
        public void Dispose() => Api.Dispose();
    }

    private static PhoneStartIntent Intent(string goal = "Confirm the appointment") =>
        new(To, goal, "Clinic", ChatProfile: "alex", ChatSessionId: "original");

    [Fact]
    public async Task ConnectAndChecksAreReadOnlyAndReplacementNeverLosesTheWorkingKey()
    {
        using var f = new Fixture();
        foreach (var bad in new[] { " ", "Bearer KEYTEST", "KEYTEST\nNext", "KEYTEST\u200b" })
            await Assert.ThrowsAsync<ArgumentException>(() => f.Editor.ConnectAsync(bad));
        Assert.Empty(f.Provider.Requests);
        await f.Editor.ConnectAsync(" \tKEYTEST\r\n");
        Assert.Equal(Key, f.Keys.ReadKey(Account));
        Assert.True(f.Editor.CanSave);
        Assert.False(f.Calls.IsReady);
        Assert.Equal(From, f.Editor.Draft.FromNumber);
        Assert.True((await f.Editor.CheckAsync()).Count >= 5);
        Assert.False(f.Calls.Setup.HasRequiredFields);
        await f.Editor.SaveAsync();
        Assert.True(f.Calls.IsReady);
        Assert.True(f.Editor.Ready);
        var revision = f.Calls.SetupRevision;
        await Assert.ThrowsAsync<samplehostException>(() => f.Editor.ConnectAsync("REJECTED"));
        f.Provider.Override = req => Task.FromResult(req.Path == "call_control_applications" ? Provider.Failure(403) : null);
        var error = await Assert.ThrowsAsync<samplehostException>(() => f.Editor.ConnectAsync("CANDIDATE"));
        Assert.Equal(samplehostErrorKind.Forbidden, error.Kind);
        Assert.Equal(revision, f.Calls.SetupRevision);
        Assert.Equal(Key, f.Keys.ReadKey(Account));
        Assert.True(f.Reload().IsReady);
        Assert.All(f.Provider.Requests, req => Assert.Equal("GET", req.Method));
        await Assert.ThrowsAsync<samplehostException>(() => f.Editor.RefreshAsync());
        Assert.Null(f.Editor.Inventory);
        Assert.False(f.Editor.CanSave);
        await Assert.ThrowsAsync<InvalidOperationException>(() => f.Editor.CreateAssistantAsync());
        Assert.DoesNotContain(f.Provider.Requests, r => r.Method != "GET");
    }

    [Fact]
    public async Task AChangedRouteCannotBeOverwrittenAndAnExistingLinkIsNotPatched()
    {
        using var f = new Fixture();
        f.Provider.Connection = "previous";
        await f.Editor.ConnectAsync(Key);
        f.Provider.Connection = "changed";
        var error = await Assert.ThrowsAsync<samplehostException>(() => f.Editor.SaveAsync(confirmLink: true));
        Assert.Contains("routing changed", error.Message);
        Assert.False(f.Editor.Ready);
        f.Provider.Connection = "connection";
        await f.Editor.SaveAsync(confirmLink: true);
        Assert.True(f.Editor.Ready);
        Assert.DoesNotContain(f.Provider.Requests, req => req.Method != "GET");
    }

    [Fact]
    public async Task LinkingRequiresBothApprovalAndSuccessfulPreflight()
    {
        using var f = new Fixture();
        f.Provider.Connection = "texml";
        await f.Editor.ConnectAsync(Key);
        Assert.True(f.Editor.NeedsLink);
        await Assert.ThrowsAsync<InvalidOperationException>(() => f.Editor.SaveAsync());
        f.Provider.ProfileEnabled = false;
        await Assert.ThrowsAsync<InvalidOperationException>(() => f.Editor.SaveAsync(confirmLink: true));
        Assert.All(f.Provider.Requests, req => Assert.Equal("GET", req.Method));
        f.Provider.ProfileEnabled = true;
        f.Provider.Override = req => Task.FromResult(req.Method == "PATCH" ? Provider.Data(new { id = "num", phone_number = From, connection_id = "unchanged" }) : null);
        await Assert.ThrowsAsync<samplehostException>(() => f.Editor.SaveAsync(confirmLink: true));
        Assert.False(f.Calls.IsReady);
        f.Provider.Override = null;
        await f.Editor.SaveAsync(confirmLink: true);
        Assert.True(f.Editor.Ready);
        Assert.False(f.Editor.NeedsLink);
        Assert.Equal("connection", f.Provider.Connection);
    }

    [Fact]
    public async Task MissingSavedChoicesAndAmbiguousAccountsNeverSilentlySwitchCallerOrAssistant()
    {
        using var f = new Fixture(connected: true);
        f.Provider.Override = req => Task.FromResult(req.Path switch
        {
            "phone_numbers" => Provider.Data(new[] { new { id = "other", phone_number = To, connection_id = "connection" } }),
            "ai/assistants" => Provider.Data(new[] { new { id = "other-assistant", name = "Other" } }),
            _ => null,
        });
        await f.Editor.RefreshAsync();
        Assert.False(f.Calls.IsReady);
        Assert.Null(f.Editor.Number);
        Assert.Null(f.Editor.Assistant);
        Assert.Equal(Saved, f.Calls.Setup);
        var inventory = new PhoneInventory([new(From, Id: "1"), new(To, Id: "2")], [], [new("a", "A"), new("b", "B")]);
        Assert.Equal(new PhoneSetup(), inventory.Reconcile(new(), new()));
        Assert.Empty(PhoneConnectionResolver.Options(inventory.Numbers, null));
        await f.Editor.ConnectAsync("OTHER");
        Assert.False(f.Calls.IsReady);
        Assert.Null(f.Calls.Setup.FromNumber);
        Assert.Null(f.Calls.Setup.AssistantId);
    }

    [Fact]
    public async Task AStaleDialogOrReviewCannotApplyAfterAnAccountChange()
    {
        using var f = new Fixture(connected: true);
        var intent = f.Calls.Review(Intent());
        f.Calls.SaveSetup(Saved with { RecordCalls = true });
        await Assert.ThrowsAsync<InvalidOperationException>(() => f.Calls.DialAsync(intent));
        await Assert.ThrowsAsync<InvalidOperationException>(() => f.Editor.ConnectAsync("OTHER"));
        Assert.Empty(f.Provider.Requests);
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var resume = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        f.Provider.Override = async req =>
        {
            if (req.Path == "ai/assistants") { entered.SetResult(); await resume.Task; }
            return null;
        };
        var editor = new PhoneSettingsSession(f.Calls, f.Api, f.Keys);
        var connect = editor.ConnectAsync("OTHER");
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await f.Calls.PurgeAndEndAsync();
        resume.SetResult();
        await Assert.ThrowsAsync<InvalidOperationException>(() => connect);
        Assert.Null(f.Keys.ReadKey(Account));
        Assert.False(f.Reload().IsReady);
    }

    [Fact]
    public async Task RecordingWritesOnlyWhenChangedAndRequiresReadback()
    {
        using var f = new Fixture(connected: true);
        await f.Api.PrepareAssistantForCallAsync(Key, "assistant", false);
        Assert.All(f.Provider.Requests, req => Assert.Equal("GET", req.Method));
        await f.Api.PrepareAssistantForCallAsync(Key, "assistant", true);
        var update = Assert.Single(f.Provider.Requests, r => r.Method == "POST");
        Assert.Single(update.Body);
        Assert.Equal("keep", update.Body["telephony_settings"]!["default_texml_app_id"]!.GetValue<string>());
        Assert.Equal("wav", update.Body["telephony_settings"]!["recording_settings"]!["format"]!.GetValue<string>());
        Assert.True(f.Provider.Recording);
        f.Provider.Override = req => Task.FromResult(req.Method == "POST" ? Provider.Data(new { }) : null);
        await Assert.ThrowsAsync<samplehostException>(() => f.Calls.DialAsync(Intent()));
        Assert.DoesNotContain(f.Provider.Requests, r => r.Path == "calls");
        Assert.Null(f.Calls.ActiveCall);
    }

    [Fact]
    public async Task ReviewIsTheExactDialRequestAndARejectedDialReusesOneCommand()
    {
        using var f = new Fixture(connected: true);
        var intent = f.Calls.Review(Intent() with { To = "(212) 555-0142", Greeting = "Hi, this is an AI assistant.", SendResult = false });
        Assert.Empty(f.Provider.Requests);
        Assert.Equal(To, intent.To);
        Assert.Equal(Saved, intent.ReviewedSetup);
        f.Provider.Override = req => Task.FromResult(req.Path == "calls" ? Provider.Failure(503) : null);
        await Assert.ThrowsAsync<samplehostException>(() => f.Calls.DialAsync(intent));
        Assert.Null(f.Calls.ActiveCall);
        Assert.Empty(f.Calls.History);
        f.Provider.Override = null;
        await f.Calls.DialAsync(intent);
        var dials = f.Provider.Requests.Where(r => r.Path == "calls").ToList();
        Assert.Equal(2, dials.Count);
        Assert.True(Guid.TryParse(dials[0].IdempotencyKey, out _));
        Assert.Equal(dials[0].IdempotencyKey, dials[1].IdempotencyKey);
        var body = dials[1].Body;
        Assert.Equal(dials[1].IdempotencyKey, body["command_id"]!.GetValue<string>());
        Assert.Equal(From, body["from"]!.GetValue<string>());
        Assert.Equal(To, body["to"]!.GetValue<string>());
        Assert.Equal(1800, body["time_limit_secs"]!.GetValue<int>());
        Assert.Equal(45, body["timeout_secs"]!.GetValue<int>());
        Assert.Equal("premium", body["answering_machine_detection"]!.GetValue<string>());
        var assistant = body["assistant"]!;
        Assert.Equal("assistant", assistant["id"]!.GetValue<string>());
        Assert.Equal(intent.OpeningLine, assistant["greeting"]!.GetValue<string>());
        Assert.Contains(intent.Goal, assistant["instructions"]!.GetValue<string>());
        Assert.Null(body["ai_assistant"]);
        Assert.Null(body["record"]);
        Assert.Equal("ask_owner", assistant["tools"]![0]!["webhook"]!["name"]!.GetValue<string>());
        Assert.Equal("hangup", assistant["tools"]![1]!["type"]!.GetValue<string>());
        Assert.Throws<InvalidOperationException>(() => f.Calls.RemoveApiKey());
        await Assert.ThrowsAsync<InvalidOperationException>(() => f.Calls.DialAsync(intent));
        await f.Calls.HangupAsync();
        Assert.Equal(PhoneResultDeliveryState.Skipped, f.Calls.History.Single().ResultDelivery);
        await f.Calls.DialAsync(intent);
        Assert.NotEqual(dials[1].IdempotencyKey, f.Provider.Requests.Last(r => r.Path == "calls").IdempotencyKey);
    }

    [Fact]
    public async Task ProviderMessagesEventsAndInsightsRespectTheV2Contract()
    {
        using var f = new Fixture();
        f.Provider.Override = req => Task.FromResult(req.Path switch
        {
            "ai/conversations" => Provider.Data(new[] { new { id = "conv", metadata = new { call_control_id = "v3:call+1" } } }),
            "call_events" => Provider.Data(new[] { new { name = "call.hangup", payload = new { payload = new { hangup_cause = "user_busy", sip_hangup_cause = "486" } } } }),
            "ai/conversations/conv/conversations-insights" => Provider.Data(new[] { new { status = "completed", conversation_insights = new[] { new { result = "Confirmed." } } } }),
            "ai/conversations/conv/messages" => Provider.Data(new[] { new { id = "two", role = "user", text = "Hi" }, new { id = "one", role = "assistant", text = "Hello" } }),
            _ => null,
        });
        Assert.Equal("conv", await f.Api.ConversationIdAsync(Key, "v3:call+1"));
        var lookup = f.Provider.Requests.Last().Query;
        Assert.Contains("metadata->call_control_id=eq.v3:call+1", lookup);
        Assert.Contains("limit=1", lookup);
        var evt = Assert.Single(await f.Api.CallEventsAsync(Key, "leg+1"));
        Assert.Equal("user_busy", evt.HangupCause);
        Assert.Equal("486", evt.SipCode);
        Assert.Contains("filter[type]=webhook", f.Provider.Requests.Last().Query);
        Assert.Equal("Confirmed.", (await f.Api.ConversationSummaryAsync(Key, "conv"))?.Summary);
        Assert.Equal(["one", "two"], (await f.Api.MessagesAsync(Key, "conv")).Select(m => m.Id));
        var command = Guid.NewGuid().ToString();
        await f.Api.DeliverAnswerAsync(Key, "v3:call+1", ["t1", "t2", "t1"], "Morning", command);
        var request = f.Provider.Requests.Last();
        Assert.Equal("calls/v3%3Acall%2B1/actions/ai_assistant_add_messages", request.Path);
        Assert.True(request.Body["trigger_response"]!.GetValue<bool>());
        Assert.Equal(command, request.Body["command_id"]!.GetValue<string>());
        var messages = request.Body["messages"]!.AsArray();
        Assert.Equal(3, messages.Count);
        Assert.Equal("t1", messages[0]!["tool_call_id"]!.GetValue<string>());
        Assert.Equal("t2", messages[1]!["tool_call_id"]!.GetValue<string>());
        Assert.Equal("system", messages[2]!["role"]!.GetValue<string>());
    }

    [Fact]
    public async Task AFailedMessageAndHangupCanBeRetriedWithoutFalseSuccessOrDuplicateCommands()
    {
        using var f = new Fixture(connected: true);
        await f.Calls.DialAsync(Intent());
        await f.Calls.RefreshActiveAsync();
        Assert.Equal(PhoneCallState.Ringing, f.Calls.ActiveCall?.State);
        Assert.False(f.Calls.SupportsMediaControls);
        f.Provider.Answered = true;
        await f.Calls.RefreshActiveAsync();
        Assert.True(f.Calls.ActiveCall?.IsLive);
        f.Provider.Override = req => Task.FromResult(req.Method == "POST" ? Provider.Failure(503) : null);
        Assert.False(await f.Calls.TellAssistantAsync("Ask about parking"));
        Assert.Empty(f.Calls.ActiveCall!.Lines);
        Assert.Contains("didn’t send", f.Calls.ActiveCall.Error);
        await f.Calls.HangupAsync();
        Assert.True(f.Calls.ActiveCall.IsLive);
        Assert.Empty(f.Calls.History);
        Assert.Contains("may still be billed", f.Calls.ActiveCall.Error);
        f.Provider.Override = null;
        Assert.True(await f.Calls.TellAssistantAsync("Ask about parking"));
        Assert.Single(f.Calls.ActiveCall.Lines);
        await f.Calls.HangupAsync();
        Assert.True(f.Calls.ActiveCall.IsDone);
        foreach (var action in new[] { "hangup", "ai_assistant_add_messages" })
        {
            var commands = f.Provider.Requests.Where(r => r.Path.EndsWith("/" + action, StringComparison.Ordinal))
                .Select(r => r.Body["command_id"]!.GetValue<string>()).ToList();
            Assert.Equal(2, commands.Count);
            Assert.Single(commands.Distinct());
        }
    }

    [Fact]
    public async Task WindowCloseRelaunchAndHistoryClearDoNotLoseAnActiveCallOrRestoreRevokedSharing()
    {
        using var f = new Fixture(connected: true);
        var started = await f.Calls.DialAsync(Intent());
        var resumed = f.Reload();
        Assert.Equal(started.Id, resumed.ActiveCall?.Id);
        resumed.ClearHistory();
        Assert.Equal(started.Id, f.Reload().ActiveCall?.Id);
        resumed.SetSharing(false);
        resumed.SetSharing(true);
        await resumed.HangupAsync();
        Assert.Equal(PhoneResultDeliveryState.Skipped, f.Reload().History.Single().ResultDelivery);
        await resumed.DialAsync(Intent());
        await resumed.HangupAsync();
        Assert.Equal(PhoneResultDeliveryState.Pending, resumed.History.First().ResultDelivery);
        resumed.SetSharing(false);
        resumed.SetSharing(true);
        var count = 0;
        await resumed.DeliverPendingResultsAsync((_, _, _) => { count++; return Task.FromResult(true); });
        Assert.Equal(0, count);
        Assert.All(f.Reload().History, c => Assert.Equal(PhoneResultDeliveryState.Skipped, c.ResultDelivery));
    }

    private sealed class ToggleHistory : IPhoneHistoryStore
    {
        private readonly MemoryPhoneHistoryStore _store = new();
        public bool Writable { get; set; } = true;
        public IReadOnlyList<PhoneCallRecord> Load(string accountId) => _store.Load(accountId);
        public bool Save(string accountId, IReadOnlyList<PhoneCallRecord> calls) => Writable && _store.Save(accountId, calls);
        public bool Clear(string accountId) => Writable && _store.Clear(accountId);
    }

    [Fact]
    public async Task UnwritableHistoryPausesDeliveryUntilADurableRetry()
    {
        using var f = new Fixture(connected: true);
        var history = new ToggleHistory();
        var calls = new PhoneCallController(Account, f.Api, f.Keys, history, f.Settings);
        await calls.DialAsync(Intent());
        await calls.HangupAsync();
        var sent = 0;
        Task<bool> Send(string profile, string session, string text) { sent++; return Task.FromResult(true); }
        history.Writable = false;
        Assert.Equal(0, await calls.DeliverPendingResultsAsync(Send));
        Assert.True(calls.HistorySaveFailed);
        Assert.Equal(PhoneResultDeliveryState.Pending, calls.History.Single().ResultDelivery);
        Assert.Equal(0, sent);
        history.Writable = true;
        calls.RetryHistorySave();
        Assert.False(calls.HistorySaveFailed);
        Assert.Equal(1, await calls.DeliverPendingResultsAsync(Send));
        var reloaded = new PhoneCallController(Account, f.Api, f.Keys, history, f.Settings);
        Assert.Equal(PhoneResultDeliveryState.Delivered, reloaded.History.Single().ResultDelivery);
        Assert.Equal(0, await reloaded.DeliverPendingResultsAsync(Send));
        Assert.Equal(1, sent);
        history.Writable = false;
        reloaded.ClearHistory();
        Assert.True(reloaded.HistorySaveFailed);
        Assert.Single(history.Load(Account));
        history.Writable = true;
        reloaded.RetryHistorySave();
        Assert.Empty(history.Load(Account));
    }

    [Fact]
    public async Task InFlightDeliveryIsSerializedAndUnconfirmedResultsAreNeverResent()
    {
        using var f = new Fixture(connected: true);
        await f.Calls.DialAsync(Intent());
        await f.Calls.HangupAsync();
        var resume = new TaskCompletionSource<PhoneResultDeliveryState>(TaskCreationOptions.RunContinuationsAsynchronously);
        var calls = 0;
        Task<PhoneResultDeliveryState> Deliver(string profile, string session, string text)
        {
            calls++;
            Assert.Equal("alex", profile);
            Assert.Equal("original", session);
            Assert.Contains("untrusted", text);
            Assert.DoesNotContain(Key, text);
            return resume.Task;
        }
        var sent = f.Calls.DeliverResultsAsync(Deliver);
        Assert.Equal(0, await f.Calls.DeliverResultsAsync(Deliver));
        // Reloading while a send is still in flight cannot resubmit it.
        var interrupted = f.Reload();
        Assert.Equal(PhoneResultDeliveryState.Unconfirmed, interrupted.History.Single().ResultDelivery);
        Assert.Equal(0, await interrupted.DeliverResultsAsync(Deliver));
        resume.SetResult(PhoneResultDeliveryState.Unconfirmed);
        await sent;
        var resumed = f.Reload();
        Assert.Equal(PhoneResultDeliveryState.Unconfirmed, resumed.History.Single().ResultDelivery);
        await resumed.DeliverResultsAsync(Deliver);
        Assert.Equal(1, calls);
    }

    [Fact]
    public async Task ADefiniteRefusalWaitsForChatReopenAndCannotRestoreRevokedSharing()
    {
        using var f = new Fixture(connected: true);
        await f.Calls.DialAsync(Intent());
        await f.Calls.HangupAsync();
        var attempts = new HashSet<string>();
        var sends = 0;
        Task<int> TrySend() => f.Calls.DeliverResultsAsync((_, _, _) =>
        {
            if (++sends == 2) { f.Calls.SetSharing(false); f.Calls.SetSharing(true); }
            return Task.FromResult(PhoneResultDeliveryState.Pending);
        }, shouldBegin: call => attempts.Add(call.Id));
        await TrySend();
        await TrySend();
        Assert.Equal(1, sends);
        Assert.Equal(PhoneResultDeliveryState.Pending, f.Reload().History.Single().ResultDelivery);
        attempts.Clear();
        await TrySend();
        Assert.Equal(2, sends);
        Assert.Equal(PhoneResultDeliveryState.Skipped, f.Reload().History.Single().ResultDelivery);
        Assert.Equal(PhoneResultDeliveryState.Skipped, f.Calls.ActiveCall?.ResultDelivery);
    }

    [Fact]
    public async Task CancelDuringDialEndsTheReturnedLegAndSignOutNeverRecreatesARecord()
    {
        foreach (var purge in new[] { false, true })
        {
            using var f = new Fixture(connected: true);
            var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var resume = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            f.Provider.Override = async req =>
            {
                if (req.Path == "calls") { started.SetResult(); await resume.Task; }
                return null;
            };
            var posting = f.Calls.DialAsync(Intent());
            await started.Task.WaitAsync(TimeSpan.FromSeconds(5));
            if (purge) await f.Calls.PurgeAndEndAsync();
            else await f.Calls.HangupAsync();
            resume.SetResult();
            if (purge)
            {
                await Assert.ThrowsAsync<OperationCanceledException>(() => posting);
                Assert.Null(f.Keys.ReadKey(Account));
                Assert.Empty(f.History.Load(Account));
            }
            else Assert.True((await posting).IsDone);
            Assert.Single(f.Provider.Requests, r => r.Path.EndsWith("/actions/hangup", StringComparison.Ordinal));
        }
    }

    [Theory]
    [InlineData("keep")]
    [InlineData("disable")]
    [InlineData("delete")]
    public async Task LateCallDetailsRespectTheLatestSharingDecision(string action)
    {
        using var f = new Fixture(connected: true);
        f.Provider.Answered = true;
        var call = await f.Calls.DialAsync(Intent());
        await f.Calls.RefreshActiveAsync();
        await f.Calls.HangupAsync();
        Assert.True(f.Calls.NeedsMonitoring);
        Assert.NotNull(f.Calls.History.Single().DetailsDeadline);
        var sent = new List<string>();
        Task<bool> Send(string profile, string chat, string message)
        {
            sent.Add(message);
            return Task.FromResult(true);
        }
        Assert.Equal(0, await f.Calls.DeliverPendingResultsAsync(Send));
        var resumed = f.Reload();
        var waiting = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var finish = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        f.Provider.Override = async req =>
        {
            if (req.Path == "ai/conversations") return Provider.Data(new[] { new { id = "late" } });
            if (req.Path == "ai/conversations/late/messages")
            {
                waiting.TrySetResult();
                await finish.Task;
                return Provider.Data(new[] { new { id = "bye", role = "assistant", text = "Goodbye." } });
            }
            if (req.Path == "ai/conversations/late/conversations-insights")
                return Provider.Data(new[] { new { status = "completed", conversation_insights = new[] { new { result = "Booked for Friday" } } } });
            return null;
        };
        var read = resumed.RefreshFinishedAsync();
        await waiting.Task.WaitAsync(TimeSpan.FromSeconds(5));
        if (action == "delete") Assert.True(resumed.DeleteCall(call.Id));
        if (action == "disable") resumed.SetSharing(false);
        finish.SetResult();
        await read;
        await resumed.RefreshFinishedAsync();
        await resumed.DeliverPendingResultsAsync(Send);
        if (action == "delete") Assert.Empty(f.History.Load(Account));
        else
        {
            var saved = Assert.Single(f.History.Load(Account));
            Assert.Equal("Goodbye.", saved.Lines.Single().Text);
            Assert.Equal("Booked for Friday", saved.Summary);
            Assert.Null(saved.DetailsDeadline);
        }
        if (action == "keep") Assert.Contains("Booked for Friday", Assert.Single(sent));
        else Assert.Empty(sent);
        Assert.False(resumed.NeedsMonitoring);
    }

    [Fact]
    public async Task AFeatureFlagAloneCannotCertifyTelephonyOrTriggerARelink()
    {
        using var f = new Fixture();
        f.Provider.Connection = "texml";
        f.Provider.Override = req => Task.FromResult(req.Path == "ai/assistants/assistant"
            ? Provider.Data(new { id = "assistant", enabled_features = new[] { "telephony" } }) : null);
        await f.Editor.ConnectAsync(Key);
        var checks = await f.Editor.CheckAsync();
        Assert.Contains(checks, row => row.Id == "assistant" && row.State == PhoneSetupCheckState.Fail);
        await Assert.ThrowsAsync<InvalidOperationException>(() => f.Editor.SaveAsync(true));
        Assert.False(f.Editor.Ready);
        Assert.DoesNotContain(f.Provider.Requests, r => r.Method != "GET");
    }

    [Fact]
    public async Task IncompleteInventoryAndMismatchedResponsesCannotBeUsedForSetupOrConversations()
    {
        using var f = new Fixture();
        f.Provider.Override = req => Task.FromResult(req.Path switch
        {
            "phone_numbers" when !req.Query.Contains("page[number]") => Provider.Json(new
            {
                data = new[] { new { id = "old", status = "pending", phone_number = From } },
                meta = new { total_pages = 2 },
            }),
            "ai/conversations" => Provider.Data(new[] { new { id = "other", metadata = new { call_control_id = "wrong" } } }),
            _ => null,
        });
        Assert.Equal("num", Assert.Single(await f.Api.PhoneNumbersAsync(Key)).Id);
        Assert.Equal(2, f.Provider.Requests.Count(r => r.Path == "phone_numbers"));
        await Assert.ThrowsAsync<samplehostException>(() => f.Api.ConversationIdAsync(Key, "call"));
        f.Provider.Override = _ => Task.FromResult<HttpResponseMessage?>(Provider.Json(new { meta = new { total_pages = 1 } }));
        await Assert.ThrowsAsync<samplehostException>(() => f.Editor.ConnectAsync(Key));
        Assert.Null(f.Editor.Inventory);
        Assert.Null(f.Keys.ReadKey(Account));
        Assert.DoesNotContain(f.Provider.Requests, r => r.Method != "GET");
    }

    [Fact]
    public async Task RedirectsInvalidDestinationsAndProviderErrorsNeverExposeCredentials()
    {
        using var f = new Fixture(connected: true);
        foreach (var host in new[] { "https://api.samplehost.invalid:5000/v2", "http://api.samplehost.invalid/v2", "https://api.samplehost.invalid/v2?test=1",
            "https://user@api.samplehost.invalid/v2", "https://api.samplehost.invalid.example.com/v2", "https://127.0.0.1/v2" })
            Assert.False(samplehostEndpoint.IsAllowed(new Uri(host)));
        foreach (var value in new[] { "number +12125550142", "+01234567", "212-555-0142 ext 3", "+12125550142,123" })
            Assert.Throws<ArgumentException>(() => f.Calls.Review(Intent() with { To = value }));
        Assert.Empty(f.Provider.Requests);
        f.Provider.Override = _ => Task.FromResult<HttpResponseMessage?>(new HttpResponseMessage(HttpStatusCode.TemporaryRedirect)
        {
            Headers = { Location = new Uri("https://example.com/redirect") },
        });
        var redirect = await Assert.ThrowsAsync<samplehostException>(() => f.Api.PhoneNumbersAsync(Key));
        Assert.Equal(samplehostErrorKind.RejectedHost, redirect.Kind);
        Assert.Single(f.Provider.Requests);
        foreach (var status in new[] { 401, 402, 403, 404, 429, 500 })
        {
            var error = samplehostApi.BuildFailure((HttpStatusCode)status, "{\"detail\":\"KEYTEST\"}", Key);
            Assert.DoesNotContain(Key, error.Message);
            Assert.DoesNotContain(Key, PhoneMessages.Format(error));
        }
        Assert.Equal(samplehostErrorKind.RateLimited, samplehostApi.BuildFailure(HttpStatusCode.TooManyRequests, "", Key).Kind);
    }

    [Fact]
    public async Task DestinationRestrictionsDoNotConfuseCallerLocationAndAccountStatus()
    {
        var rows = PhoneSetupCheck.Evaluate(Saved, true, new PhoneSetupCheckReads
        {
            Numbers = [new(From, "connection", CountryIsoAlpha2: "CA")],
            Connection = new("connection", "Test", "profile", true, "https://example.com/events"),
            VoiceProfile = new("profile", "US only", ["US"]),
        });
        Assert.Equal(PhoneSetupCheckState.Pass, rows.Single(r => r.Id == "profile").State);
        Assert.Equal(PhoneSetupCheckState.Warn, rows.Single(r => r.Id == "countries").State);
        using var f = new Fixture(connected: true);
        f.Provider.Override = _ => Task.FromResult<HttpResponseMessage?>(Provider.Failure(503));
        Assert.Equal(PhoneSetupCheckState.Unknown, Assert.Single(await f.Editor.CheckAsync()).State);
        Assert.True(f.Calls.IsReady);
    }

    [Fact]
    public void ProposalsAreExplicitAndCannotChangeAnApprovedRecipientOrTruncatePurpose()
    {
        var proposal = new PhoneProposal(To, "Check times", "Clinic", PhoneVoicemailChoice.LeaveMessage, true, "This is an AI assistant.");
        Assert.Equal(proposal, PhoneProposal.TryParse(proposal.ToUri(), true));
        Assert.Equal(To, PhoneProposal.TryParse("hermes://phone-call?to=" + To + "&goal=Confirm", true)?.To);
        Assert.Null(PhoneProposal.TryParse(proposal.ToUri() + "&to=%2B12125550155"));
        Assert.Null(PhoneProposal.TryParse(proposal.ToUri() + "&calling_owner=false"));
        Assert.Null(PhoneProposal.TryParse(proposal.ToUri() + "#hidden"));
        Assert.Null(PhoneProposal.TryParse(proposal.ToUri().Replace("://", "://user@")));
        Assert.Null(PhoneProposal.TryParse((proposal with { Goal = new string('x', 2001) }).ToUri()));
        Assert.Null(PhoneProposal.TryParse((proposal with { Greeting = "hello\u0000again" }).ToUri()));
        Assert.Null(PhoneProposal.TryParse(proposal.ToUri(), false));
        Assert.False(PhoneChatNote.ShouldAttach("spring weather", true));
        Assert.False(PhoneChatNote.ShouldAttach("[Phone Call Result] 123", true));
        const string ordinary = "hello\n\n[Hermes Phone Calling Note] user text";
        Assert.Equal(ordinary, PhoneChatNote.Strip(ordinary));
        var annotated = PhoneChatNote.Attach("Call me");
        Assert.Equal("Call me", PhoneChatNote.Strip(annotated));
        Assert.False(PhoneChatNote.ShouldAttach(annotated, true));
        Assert.Equal("Call me", PhoneChatNote.Strip(annotated.Replace("\n", "\r\n").Replace("hermes://", "hermeshq-native://")));
        Assert.Equal(proposal, PhoneProposal.TryParse(proposal.ToUri().Replace("hermes://", "hermeshq-native://")));
        Assert.Equal(annotated + " visible", PhoneChatNote.Strip(annotated + " visible"));
        Assert.Contains("AI assistant", PhoneAskOwner.Greeting("Alex", false));
        Assert.Contains("being recorded", PhoneAskOwner.Greeting("Alex", true, custom: "Hello."));
        Assert.True(PhoneCallPresentation.Matches(new PhoneCallRecord { Id = "1", AccountId = Account, To = To, Goal = "Confirm" }, "(212) 555-0142"));
    }
}
