using System.Text.Json.Nodes;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Net;
using Hermes.Core.Questions;
using Hermes.Core.Rpc;

namespace Hermes.Core;

/// [WIN-EXTERNAL-TURN] NewestStoredAt / NewestRowId: the newest stored row's time and id among the rows read (a folded
/// turn carries its first row's time, so the messages alone understate them).
/// [v1.0.0] NextCursor (`pagination.next_cursor`) & ForkAfterRowId (`fork_after_row_id`).
public sealed record HistoryPage(IReadOnlyList<ChatMessage> Messages, long NextOffset, bool PossiblyTruncated,
    DateTimeOffset? NewestStoredAt = null, long? NewestRowId = null, string? NextCursor = null, long? ForkAfterRowId = null,
    string? SessionId = null);

/// [v1.0.0] Decoded RPC `session.history` answer (`SessionHistoryResult`), including `fork_after_row_id`.
public sealed record SessionHistorySnapshot(int Count, IReadOnlyList<JsonNode> Messages, long? ForkAfterRowId)
{
    public static SessionHistorySnapshot Parse(JsonNode? json)
    {
        var messages = (json.Arr("messages") ?? []).OfType<JsonNode>().ToList();
        var count = (int)(json.Int("count") ?? messages.Count);
        var fork = json.Int("fork_after_row_id") is { } f and > 0 ? f : (long?)null;
        return new SessionHistorySnapshot(count, messages, fork);
    }
}

/// Everything for one signed-in account: REST, the socket, bots, sessions, history.
public sealed class HermesClient : IAsyncDisposable, IDisposable
{
    private readonly SemaphoreSlim _rosterGate = new(1, 1);
    private int _pageSeq;

    public GatewaySession Session { get; }
    public RpcConnection Rpc { get; }
    public ITranscriptCache? Cache { get; }
    /// [questions] The account's open approvals, questions and password prompts (spec 1x §3.2). Wired before the socket
    /// starts, so nothing the gateway asks arrives before it listens.
    public QuestionCenter Questions { get; }
    /// [v1.0.0] Optional Windows-only opt-in `device.*` execution bridge attached via `AttachDeviceBridge`.
    public Device.DeviceBridge? DeviceBridge { get; private set; }
    public string AccountId => Session.Account.Key;

    public void AttachDeviceBridge(Device.DeviceBridge bridge)
    {
        DeviceBridge?.Detach();
        DeviceBridge = bridge;
        bridge.Attach(Rpc, Questions);
    }

    public HermesClient(GatewaySession session, ITranscriptCache? cache = null)
    {
        Session = session;
        Cache = cache;
        Rpc = new RpcConnection(session);
        Questions = new QuestionCenter(new RpcQuestionTransport(Rpc, session));
        Questions.Attach(Rpc);
        Rpc.Start();
    }

    /// The last roster read (null until the first answer), and when it came. The launch screen waits on it, and a read
    /// that queued behind one that just finished takes its answer instead of asking again.
    public IReadOnlyList<Bot>? Bots { get; private set; }
    public DateTimeOffset BotsReadAt { get; private set; }
    /// A roster read answered (on a background thread).
    public event Action? BotsChanged;

    internal sealed record RosterRead(JsonNode Raw, IReadOnlyList<Bot> Bots, DateTimeOffset Issued, DateTimeOffset ReadAt, int Socket);
    private volatile RosterRead? _roster;
    internal bool HasLaunchRoster => _roster is { } read && read.Socket == Rpc.SocketEpoch
        && DateTimeOffset.UtcNow - read.ReadAt < TimeSpan.FromSeconds(5);

    /// All full reads share one flight. The shell may also consume the just-finished
    /// launch response once. Preserve its original issue time for local write fences.
    public async Task<IReadOnlyList<Bot>> BotsAsync(CancellationToken ct = default) =>
        (await ReadRosterAsync(false, TimeSpan.FromSeconds(120), ct)).Bots;

    internal async Task<RosterRead> ReadRosterAsync(bool launch, TimeSpan timeout, CancellationToken ct,
        DateTimeOffset? requestedAt = null)
    {
        var asked = requestedAt ?? DateTimeOffset.UtcNow;
        await _rosterGate.WaitAsync(ct);
        try
        {
            if (_roster is { } read && read.Socket == Rpc.SocketEpoch
                && (read.ReadAt >= asked || (launch && HasLaunchRoster))) return read;
            var issued = DateTimeOffset.UtcNow;
            var socket = Rpc.SocketEpoch;
            var raw = await Rpc.RequestAsync("profiles.list", new JsonObject(), timeout, ct);
            var bots = Roster.Parse(raw);
            Bots = bots;
            BotsReadAt = DateTimeOffset.UtcNow;
            var result = new RosterRead(raw, bots, issued, BotsReadAt, socket);
            _roster = result;
            BotsChanged?.Invoke();
            return result;
        }
        finally { _rosterGate.Release(); }
    }

    /// [launch] One roster read once the socket is open, for the launch screen (it starts the first list's 5 s).
    public void StartFirstRead()
    {
        if (_firstRead) return;
        _firstRead = true;
        _ = Task.Run(async () =>
        {
            try { await BotsAsync(); } catch (Exception) { /* the sidebar's own poll reads and reports */ }
        });
    }
    private bool _firstRead;

    public async Task<Sidebar> SessionsAsync(CancellationToken ct = default) =>
        Sidebar.Parse(await Session.GetJsonAsync("/api/profiles/sessions/sidebar", Sidebar.Query, ct: ct));

    /// The bot's own chat: canonical_session, else the "Bot Chat" lookup, else create it.
    public async Task<string> BotChatIdAsync(Bot bot, CancellationToken ct = default)
    {
        if (bot.Canonical is { } c) return c.OpenId;
        var list = await Rpc.RequestAsync("session.list", new JsonObject
        {
            ["profile"] = bot.Name, ["title"] = Bot.BotChatTitle, ["limit"] = 200, ["include_hidden"] = true,
        }, TimeSpan.FromSeconds(30), ct);
        var hit = list.Arr("sessions")?.FirstOrDefault(s => (s.Text("root_title") ?? s.Text("title")) == Bot.BotChatTitle);
        if (hit != null) return hit.Text("resolved_id") ?? hit.Text("id")!;

        var made = await Settings.SessionCreate.CallAsync(Rpc.RequestAsync, new JsonObject
        {
            ["profile"] = bot.Name, ["title"] = Bot.BotChatTitle, ["hidden"] = true, ["follow_profile_config"] = true,
        }, bot.Name, TimeSpan.FromSeconds(60), ct: ct);
        var stored = made.Text("stored_session_id") ?? made.Text("session_id")!;
        if (made.Text("session_id") is { } runtime)
        {
            try
            {
                await Rpc.RequestAsync("session.title", new JsonObject
                { ["session_id"] = runtime, ["title"] = Bot.BotChatTitle, ["profile"] = bot.Name }, TimeSpan.FromSeconds(30), ct);
            }
            catch (GatewayException e) when (e.Message.Contains("already in use"))
            {
                return await BotChatIdAsync(bot, ct); // another device made it first
            }
        }
        return stored;
    }

    /// GET /api/sessions/{id}/messages, newest first page, always with order and include_compacted.
    public Task<HistoryPage> HistoryAsync(string profile, string storedId, int limit, long offset,
        CancellationToken ct = default) =>
        HistoryAsync(profile, storedId, limit, offset, null, ct);

    /// [v1.0.0] Cursor-paged history read (`before_cursor` omits `offset` as required by v1.0.0).
    public async Task<HistoryPage> HistoryAsync(string profile, string storedId, int limit, long offset,
        string? beforeCursor, CancellationToken ct = default)
    {
        var q = new List<KeyValuePair<string, string>> { new("profile", profile), new("limit", limit.ToString()) };
        if (!string.IsNullOrWhiteSpace(beforeCursor)) q.Add(new("before_cursor", beforeCursor));
        else if (offset > 0) q.Add(new("offset", offset.ToString()));
        q.Add(new("order", "latest"));
        q.Add(new("include_compacted", "true"));
        var j = await Session.GetJsonAsync($"/api/sessions/{Uri.EscapeDataString(storedId)}/messages", q, ct: ct);
        var rows = j.Arr("messages") ?? [];
        var p = j.Obj("pagination");
        var returned = p.Int("returned") ?? rows.Count;
        var off = p.Int("offset") ?? offset;
        var truncated = j.Bool("has_more") ?? p.Bool("has_more")
            ?? ((j.Int("total") ?? p.Int("total")) is { } total ? off + returned < total : returned * 2 >= limit);
        var next = j.Int("next_offset") ?? p.Int("next_offset") ?? off + rows.Count;
        var nextCursor = p.Text("next_cursor") ?? j.Text("next_cursor");
        var forkAfter = j.Int("fork_after_row_id") is { } f and > 0 ? f : (long?)null;
        var sessionId = j.Text("session_id");
        DateTimeOffset? newest = null;
        long? newestRow = null;
        foreach (var row in rows)
        {
            if (row.UnixTime("timestamp") is { } at && (newest is not { } n || at > n)) newest = at;
            if ((row.Int("row_id") ?? row.Int("id")) is { } id && (newestRow is not { } r || id > r)) newestRow = id;
        }
        return new HistoryPage(HistoryFold.Fold(rows, Interlocked.Increment(ref _pageSeq)), next, truncated, newest, newestRow, nextCursor, forkAfter, sessionId);
    }

    /// [v1.0.0] Fetches one display-visible message row with full, untruncated content
    /// (`GET /api/sessions/{session_id}/messages/{message_id}`). Returns null on HTTP 404.
    public async Task<JsonNode?> FetchMessageAsync(string profile, string storedId, long messageId,
        bool inlineImages = true, CancellationToken ct = default)
    {
        if (messageId < 1) return null;
        var q = new List<KeyValuePair<string, string>>();
        if (!string.IsNullOrWhiteSpace(profile)) q.Add(new("profile", profile));
        if (!inlineImages) q.Add(new("inline_images", "false"));
        var answer = await Session.SendAsync(HttpMethod.Get,
            $"/api/sessions/{Uri.EscapeDataString(storedId)}/messages/{messageId}", q, ct: ct).ConfigureAwait(false);
        if (answer.Status == 404) return null;
        if (!answer.Ok) throw GatewaySession.HttpError(answer);
        return answer.Json?.Get("message")?.DeepClone();
    }

    /// [WIN-MEMO-SEND-WIRE] The memo pipeline's REST over this account's session (the Mac's chat `client` as
    /// GatewayClient/GatewayTransfers): every chat this client opens sends its memos through it.
    public Voice.HermesMemoGateway MemoGateway => _memoGateway ??= new Voice.HermesMemoGateway(this);
    private Voice.HermesMemoGateway? _memoGateway;

    /// [WIN-LOST-SEND-MARKER] Where this account's chats keep sends that may never have arrived (the app's one store,
    /// AppModel's `chat.lostSends = LostSends.shared`); null keeps nothing.
    public Sessions.LostSends? LostSends { get; init; }

    /// [WIN-SENT-TITLES] Requests sent with a short title for their bubble (the Mac's `LiveChatSession.sentTitles`
    /// static): the app passes its one list (SentTitles.Shared); a client made without one keeps its own.
    public SentTitles SentTitles { get; init; } = new();

    public ChatSession OpenChat(string profile, string storedId, string title) =>
        new(this, profile, storedId, title) { MemoGateway = MemoGateway, LostSends = LostSends };

    public async ValueTask DisposeAsync()
    {
        DeviceBridge?.Dispose();
        Questions.Dispose();
        await Rpc.DisposeAsync();
        await Session.SettleRenewalAsync();
        Session.Dispose();
    }

    /// Synchronous teardown for non-async callers: settles any in-flight Nous renewal before disposing the HTTP
    /// transport so a rotated refresh token is never lost mid-flight (LiveGatewayClient.swift `shutdown`).
    public void Dispose()
    {
        DeviceBridge?.Dispose();
        Questions.Dispose();
        _ = DisposeBackgroundAsync();
    }

    private async Task DisposeBackgroundAsync()
    {
        try
        {
            await Rpc.DisposeAsync().ConfigureAwait(false);
            await Session.SettleRenewalAsync().ConfigureAwait(false);
        }
        catch (Exception) { }
        finally { Session.Dispose(); }
    }
}

/// The on-disk transcript cache (newest 40 messages per chat). The app supplies a file-backed one.
public interface ITranscriptCache
{
    IReadOnlyList<ChatMessage>? Read(string account, string profile, string storedId);
    void Write(string account, string profile, string storedId, IReadOnlyList<ChatMessage> messages);
    void Purge(string account);
}
