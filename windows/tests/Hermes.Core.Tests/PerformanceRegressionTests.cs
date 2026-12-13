using System.Net;
using System.Text.Json.Nodes;
using Hermes.Core.Attachments;
using Hermes.Core.Auth;
using Hermes.Core.Bots;
using Hermes.Core.Capabilities;
using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Gateways;
using Hermes.Core.Model;
using Hermes.Core.Net;
using Hermes.Core.Rpc;
using Hermes.Core.Sessions;
using Hermes.Core.Shell;

namespace Hermes.Core.Tests;

public sealed partial class AttachmentRefusalTests
{
    [Fact]
    public async Task LaunchHandsTheFullRosterToAnEmptyListStore()
    {
        await using var rig = new Rig();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        await rig.Client.Rpc.WhenReadyAsync(timeout.Token);
        rig.Socket.OnCall((method, p, attempt) => method == "profiles.list"
            ? Fixture.Load("demo-profiles-list.json")["result"]?.DeepClone() ?? Fixture.Load("demo-profiles-list.json")
            : Loopback.Default(method, p, attempt));
        await rig.Client.BotsAsync(timeout.Token);
        var store = new BotStore(new ClientGateway(rig.Client), new MemoryDeviceStore());
        await store.RefreshAsync(timeout.Token);
        Assert.True(store.HasRoster);
        Assert.Single(rig.Socket.Calls("profiles.list"));
        await store.RefreshAsync(timeout.Token);
        Assert.Equal(2, rig.Socket.Calls("profiles.list").Count);
    }

    [Fact]
    public async Task ShellJoiningASlowLaunchDoesNotSendASecondFullRead()
    {
        await using var rig = new Rig();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        await rig.Client.Rpc.WhenReadyAsync(timeout.Token);
        rig.Socket.HoldCalls("profiles.list");
        rig.Socket.OnCall((method, p, attempt) => method == "profiles.list"
            ? new JsonObject { ["profiles"] = new JsonArray() } : Loopback.Default(method, p, attempt));
        var first = rig.Client.BotsAsync(timeout.Token);
        Assert.True(await Until(() => rig.Socket.Calls("profiles.list").Count > 0, 5));
        var store = new BotStore(new ClientGateway(rig.Client), new MemoryDeviceStore());
        var shell = store.RefreshAsync(timeout.Token);
        rig.Socket.Release();
        await Task.WhenAll(first, shell);
        Assert.Single(rig.Socket.Calls("profiles.list"), p => !p.ContainsKey("include_sessions"));
        Assert.True(store.HasRoster);
    }

    private sealed class PausedCache : ITranscriptCache
    {
        public readonly ManualResetEventSlim Resume = new();
        public readonly TaskCompletionSource Started = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public readonly TaskCompletionSource Finished = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public IReadOnlyList<ChatMessage> Read(string account, string profile, string id)
        {
            Started.SetResult();
            Resume.Wait(TimeSpan.FromSeconds(8));
            Finished.SetResult();
            return [new ChatMessage("stale", Role.User, [new TextPart("old")])];
        }
        public void Write(string account, string profile, string id, IReadOnlyList<ChatMessage> messages) { }
        public void Purge(string account) { }
    }

    [Fact]
    public async Task ASlowCacheDoesNotDelayLiveHistoryOrReplaceItWhenItFinishes()
    {
        var cache = new PausedCache();
        await using var rig = new Rig(cache: cache);
        rig.Socket.History = """{"messages":[{"id":8,"role":"user","content":"current"}]}""";
        var open = rig.Chat.OpenAsync();
        try
        {
            await cache.Started.Task.WaitAsync(TimeSpan.FromSeconds(5));
            await open.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.Equal("current", rig.Chat.Messages.Single().Text);
        }
        finally { cache.Resume.Set(); }
        await cache.Finished.Task.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.Equal("current", rig.Chat.Messages.Single().Text);
    }

    [Fact]
    public async Task TypingABurstDefersPersistenceAndCloseFlushesTheLatestDraft()
    {
        await using var rig = new Rig();
        for (int i = 1; i <= 2000; i++) rig.Center.SetText(rig.Scope, "ivy", i.ToString());
        var path = Path.Combine(rig.Folder, "account", "drafts.json");
        Assert.False(File.Exists(path));
        rig.Center.Dispose();
        Assert.Equal("2000", JsonNode.Parse(File.ReadAllText(path))!["chats"]![rig.Scope]!["text"]!.GetValue<string>());
    }
}

public sealed class PerformanceRegressionTests : IDisposable
{
    private readonly DirectoryInfo _temp = Directory.CreateTempSubdirectory("hq-perf-fixture-");
    public void Dispose() { if (Directory.Exists(_temp.FullName)) _temp.Delete(true); }

    [Fact]
    public void ThousandsOfTokensStayLinearAndPublishedMessagesRemainImmutable()
    {
        var transcript = new Transcript();
        var delta = new RpcEvent("message.delta", "fixture", new JsonObject { ["text"] = "abcdefghijklmnop" }, null);
        transcript.Apply(delta);
        var original = transcript.Messages.Single();
        var before = GC.GetAllocatedBytesForCurrentThread();
        for (var i = 1; i < 4096; i++) transcript.Apply(delta);
        var message = transcript.Messages.Single();
        var allocated = GC.GetAllocatedBytesForCurrentThread() - before;
        Assert.InRange(allocated, 0, 4_000_000);
        Assert.Equal(65536, message.Text.Length);
        Assert.Equal(16, original.Text.Length);
        Assert.Equal(original.Revision + 4095, message.Revision);
        transcript.Apply(delta with { Type = "reasoning.delta" });
        transcript.Apply(delta);
        transcript.Apply(delta with { Type = "message.complete", Payload = new JsonObject() });
        var settled = transcript.Messages.Single();
        Assert.False(settled.IsStreaming);
        Assert.IsType<ReasoningPart>(settled.Parts[1]);
        Assert.Equal("abcdefghijklmnop", Assert.IsType<TextPart>(settled.Parts.Last()).Text);
    }

    [Fact]
    public void PromptCacheInvalidatesOnRevisionAndReplyEvenWithTheSameMessageId()
    {
        var first = new ChatMessage("same", Role.Assistant, [new TextPart("Please send me the verification code.")]);
        var after = first with { Parts = [new TextPart("Done.")], Revision = 1 };
        for (var i = 0; i < 100; i++) Assert.Equal("same", VerificationCodePrompt.ActiveMessageId([first]));
        Assert.Null(VerificationCodePrompt.ActiveMessageId([after]));
        Assert.Null(VerificationCodePrompt.ActiveMessageId([first, new ChatMessage("reply", Role.User, [])]));
    }

    [Fact]
    public void OneSearchRefreshProjectsEachVisibleRowOnce()
    {
        var store = new SessionStore(new FakeGateway(), new MemoryDeviceStore());
        var rows = Enumerable.Range(0, 300).Select(i => new SidebarSessionRow
        {
            Id = $"chat-{i}", Profile = $"profile-{i % 10}", Source = "desktop", Title = $"Chat {i}",
            Preview = "An ordinary planning message", LastActive = 1700000000 + i, MessageCount = 9
        }).ToList();
        store.Apply(new SidebarPayload(rows, [], [], []));
        int projected = 0;
        store.PendingLine = (_, _) => { projected++; return null; };
        var input = store.Input();
        var filter = store.FilterState(input);
        Assert.Equal(300, store.Search("planning", input, filter).Count);
        Assert.Equal(300, projected);
    }

    [Fact]
    public async Task FailedConnectorRetriesStatusOnlyAndLeavesHealthyProfilesAlone()
    {
        var failed = new ConnectorSweep();
        var healthy = new ConnectorSweep();
        var now = DateTimeOffset.UtcNow;
        int lists = 0, statuses = 0;
        Task<List<McpServer>> List()
        {
            lists++;
            return Task.FromResult<List<McpServer>>([new("sample", "http", true, "config", null)]);
        }
        Task<Dictionary<string, (string, int)>> Status(bool ok)
        {
            statuses++;
            return Task.FromResult(new Dictionary<string, (string, int)> { ["sample"] = (ok ? "ready" : "failed", 1) });
        }
        await healthy.ReadAsync(List, () => Status(true), default, () => now);
        await failed.ReadAsync(List, () => Status(false), default, () => now);
        now = now.AddSeconds(12);
        Assert.Null(await healthy.ReadAsync(List, () => Status(true), default, () => now));
        Assert.NotNull(await failed.ReadAsync(List, () => Status(false), default, () => now));
        Assert.Equal(now.AddSeconds(24), failed.Next);
        Assert.Equal(2, lists);
        Assert.Equal(3, statuses);
    }

    [Fact]
    public void UnchangedPreferenceAndMissingRemovalDoNotRewriteTheFile()
    {
        var path = Path.Combine(_temp.FullName, "prefs.json");
        var prefs = new JsonFileStore(path);
        prefs.Set("missing", null);
        Assert.False(File.Exists(path));
        prefs.Set("example", "value");
        File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddHours(-2));
        var written = File.GetLastWriteTimeUtc(path);
        prefs.Set("example", "value");
        Assert.Equal(written, File.GetLastWriteTimeUtc(path));
    }

    private sealed class CountedStore(string initial) : ITokenStore
    {
        public int Reads;
        public string Read() { Reads++; return initial; }
        public void Write(string json) => throw new NotSupportedException();
        public void Delete() => throw new NotSupportedException();
    }

    [Fact]
    public void RestoreSeedsTheHubAndCookieListsStayIsolated()
    {
        var saved = new SavedAccounts();
        saved.Upsert(new StoredAccount("https://example.com", "example",
            [new SavedCookie("fixture", "synthetic", "example.com", "/", null, true)]));
        var tokens = new CountedStore(saved.ToJson());
        var restore = Assert.IsType<SignIn.RestoreState.SignedIn>(new SignIn(tokens).Restore());
        using var session = restore.Session;
        var hub = new GatewayHub(tokens, new MemoryParkedRosters());
        hub.AccountsChanged(restore);
        Assert.Single(hub.Rows);
        hub.Saved().Accounts.Single().Cookies!.Clear();
        Assert.Single(hub.Saved().Accounts.Single().Cookies!);
        Assert.Equal(1, tokens.Reads);
        hub.AccountsChanged();
        Assert.Equal(2, tokens.Reads);
    }

    private sealed class WaitingProjects : IListsGateway
    {
        public string AccountId => "fixture";
        public readonly List<string> Calls = [];
        public readonly TaskCompletionSource Resume = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public async Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, CancellationToken ct = default)
        {
            Calls.Add(parameters.Str("profile")!);
            await Resume.Task.WaitAsync(ct);
            return new JsonObject();
        }

        public Task<RestAnswer> RestAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, CancellationToken ct = default) => throw new NotSupportedException();
    }

    [Fact]
    public async Task ProjectDiscoveryBoundsItsFirstWaveAndPrioritizesTheSelectedOwner()
    {
        var gateway = new WaitingProjects();
        var store = new SessionStore(gateway, new MemoryDeviceStore())
        {
            BotOrder = ["one", "two", "three", "four", "five", "six", "seven"],
            Selected = ("seven", "example")
        };
        var requests = store.LoadProjectsAsync();
        Assert.Equal(["seven", "one", "two"], gateway.Calls);
        gateway.Resume.SetResult();
        await requests;
        Assert.Equal(7, gateway.Calls.Distinct().Count());
        await store.LoadProjectsAsync();
        Assert.Equal(7, gateway.Calls.Count);
    }

    [Fact]
    public void QueuedCacheWritesCoalesceFollowRenamesAndCannotResurrectAfterPurge()
    {
        var cache = new FileTranscriptCache(_temp.FullName);
        for (int i = 0; i < 100; i++)
            cache.ScheduleWrite("a", "one", "chat", [new ChatMessage(i.ToString(), Role.User, [new TextPart(i.ToString())])]);
        cache.RenameProfile("a", "one", "two");
        Assert.Equal("99", cache.Read("a", "two", "chat")!.Single().Text);
        cache.ScheduleWrite("a", "two", "chat", [new ChatMessage("new", Role.User, [])]);
        cache.Purge("a");
        cache.Flush();
        Assert.Null(cache.Read("a", "two", "chat"));
    }

    [Fact]
    public void TranscriptEvictionKeepsRecentlyReadEntriesAcrossOverwrites()
    {
        var cache = new FileTranscriptCache(_temp.FullName);
        for (var i = 0; i < 64; i++) cache.Write("a", "one", i.ToString(), [new ChatMessage(i.ToString(), Role.User, [])]);
        Assert.NotNull(cache.Read("a", "one", "0"));
        cache.Write("a", "one", "1", [new ChatMessage("new", Role.User, [])]);
        cache.Write("a", "one", "64", [new ChatMessage("added", Role.User, [])]);
        Assert.Equal(64, _temp.EnumerateFiles("*.json", SearchOption.AllDirectories).Count());
        Assert.NotNull(cache.Read("a", "one", "0"));
        Assert.Equal("new", cache.Read("a", "one", "1")!.Single().Id);
        Assert.NotNull(cache.Read("a", "one", "64"));
    }

    [Fact]
    public void StartupCleanupPreservesNewFilesAndSharedDirectories()
    {
        var old = _temp.CreateSubdirectory("HQNShare-old");
        var shared = _temp.CreateSubdirectory("HermesHQPages");
        var live = Path.Combine(shared.FullName, "live.html");
        File.WriteAllText(live, "fixture");
        var cutoff = DateTime.UtcNow.AddHours(-1);
        old.LastWriteTimeUtc = cutoff.AddMinutes(-1);
        shared.LastWriteTimeUtc = cutoff.AddMinutes(-1);
        Assert.Equal(1, AppTempFiles.Purge(_temp.FullName, cutoff));
        Assert.True(File.Exists(live));
    }

    private sealed class SyntheticMedia : HttpMessageHandler
    {
        public int Size;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(new byte[Size]) });
    }

    [Fact]
    public async Task OversizedHandoffKeepsTheNewAndOlderFileAndReportsFinalProgress()
    {
        var handler = new SyntheticMedia { Size = 1024 };
        const string address = "https://example.com";
        using var session = new GatewaySession(GatewayAddress.Validated(address), new StoredAccount(address, "demo"),
            new MemoryTokenStore(), handler);
        var store = new MediaStore(session, _temp.FullName) { CacheBudget = 2 << 20 };
        var previous = await store.GatewayFileAsync("/small", "small", "demo", null);
        handler.Size = 4 << 20;
        var progress = new List<long>();
        var large = await store.GatewayFileAsync("/large", "large", "demo", null, (bytes, _) => progress.Add(bytes));
        Assert.Equal(handler.Size, new FileInfo(large).Length);
        Assert.True(File.Exists(previous));
        Assert.Equal(handler.Size, progress.Last());
        Assert.True(progress.Count < 64);
        store.Purge();
        Assert.False(File.Exists(large));
    }

    [Fact]
    public async Task SharedDownloadCancelsOnlyAfterTheLastWaiterLeaves()
    {
        var handler = new PausedDownload();
        const string address = "https://example.com";
        using var session = new GatewaySession(GatewayAddress.Validated(address), new StoredAccount(address, "demo"),
            new MemoryTokenStore(), handler);
        var store = new MediaStore(session, _temp.FullName);
        using var first = new CancellationTokenSource();
        using var second = new CancellationTokenSource();
        var a = store.GatewayFileAsync("/file", "file", "demo", null, ct: first.Token);
        await handler.Started.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var b = store.GatewayFileAsync("/file", "file", "demo", null, ct: second.Token);
        first.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => a);
        Assert.False(handler.Stopped.Task.IsCompleted);
        second.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => b);
        await handler.Stopped.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(1, handler.Calls);
    }

    private sealed class PausedDownload : HttpMessageHandler
    {
        public int Calls;
        public readonly TaskCompletionSource Started = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public readonly TaskCompletionSource Stopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Interlocked.Increment(ref Calls);
            Started.TrySetResult();
            try { await Task.Delay(Timeout.Infinite, ct); }
            finally { Stopped.TrySetResult(); }
            return new HttpResponseMessage(HttpStatusCode.OK);
        }
    }
}
