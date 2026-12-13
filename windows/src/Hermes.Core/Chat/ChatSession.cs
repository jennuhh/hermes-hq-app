using System.Text.Json.Nodes;
using Hermes.Core.Model;
using Hermes.Core.Net;
using Hermes.Core.Rpc;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Chat;

/// One open chat (HermesKit/Chat/LiveChatSession.swift, M1 scope): cached rows first, then the REST tail, a
/// session.resume to bind the socket, prompt.submit, the streamed reply, and Stop. Changed fires on a background
/// thread; the UI marshals it to its own.
public sealed partial class ChatSession : IAsyncDisposable
{
    private readonly HermesClient _client;
    private readonly Transcript _t = new();
    private readonly ConversationGuidance _guidance = new();
    private readonly object _lock = new();
    private readonly SemaphoreSlim _resumeGate = new(1, 1);
    private string? _runtimeId;
    private long _nextOffset;
    private bool _hasOlder = true;
    private bool _stopPending;
    private bool _stopPendingHoldsQueue;
    // H17: generation counter & active LoadOlder CTS so RefreshAsync / ReplaceWithHistory cancels stale older-page loads.
    private int _historyGeneration;
    private int _refreshVersion, _appliedVersion;
    private readonly CancellationTokenSource _viewLifetime = new();
    private Timer? _notifyTimer;
    private long _nextNotification;
    private CancellationTokenSource? _olderCts;
    // M20: per-turn generation & isolated stop-terminal waiters so timed-out/concurrent stops never hang or clobber new turns.
    private int _turnGeneration;
    private bool _stopTerminalPending;
    private readonly List<TaskCompletionSource<bool>> _stopTerminalWaiters = [];
    private bool? _reactionsMirrored;

    public bool ReactionsMissing { get; private set; }

    public string AccountId => _client.AccountId;
    public bool PhoneCallingReady { get; set; }
    public string Profile { get; }
    public string StoredId { get; private set; }
    public string Title { get; private set; }

    /// 363ae6c33 (#613): newly started listed chat keeps a deterministic PendingScope until its first send.
    public bool StartsNew { get; set; }
    public bool ListsWhenStarted { get; set; }
    public string? PendingScope { get; set; }
    public bool HasQueuedMessages { get; set; }

    /// Deterministic unsent-draft key for a newly started chat (App/AppModel.swift `pendingScope`, #613):
    /// `"new"` or `"new|<cleanFolder>"`.
    public static string MakePendingScope(string? folder)
    {
        var clean = (folder ?? "").Trim();
        return clean.Length == 0 ? "new" : $"new|{clean}";
    }

    /// True while a LoadOlderAsync request is currently in flight (H17).
    public bool IsLoadingOlder { get; private set; }
    /// How long `session.interrupt` waits for a gateway answer (M20; tests shorten it).
    public TimeSpan InterruptTimeout { get; set; } = TimeSpan.FromSeconds(40);
    /// Default wait window for `WaitForStopTerminalAsync` (M20).
    public TimeSpan StopHoldWindow { get; set; } = TimeSpan.FromSeconds(6);
    /// True after StopAsync ran for a live runtime until the stopped turn's terminal event arrives (M20).
    public bool StopTerminalPending { get { lock (_lock) return _stopTerminalPending; } }

    public event Action? Changed;
    /// [questions] Raised (on a background thread) each time session.resume binds a runtime id.
    public event Action<string>? RuntimeBound;
    /// [questions] Stop was pressed and the turn hasn't started again: requests for it are refused (spec 1x §2.3).
    public bool TurnInterrupted { get; private set; }
    /// Every stream event of this chat, after the transcript took it (features fold their own state: the activity
    /// shelf, reasoning timing). Raised on a background thread.
    public event Action<RpcEvent>? EventApplied;
    /// The chat was renamed (Rename…).
    public event Action<string>? TitleChanged;
    /// The runtime session id on the gateway, once bound (steer, stop a helper, react).
    public string? RuntimeId => _runtimeId;
    /// The last read of earlier messages failed; Try Again calls LoadOlderAsync again (§4.2).
    public bool OlderFailed { get; private set; }
    /// [transcript] A send the gateway refused or that never left: the one "Couldn’t Send" card at the composer (§6.3;
    /// 93f984bb1 LiveChatSession `sendFailure`). Typed and memo refusals both set it, the latest wins. Cleared only where
    /// the Mac clears it: the card's ✕ (DismissSendFailure), and a fresh typed send (not a queue drain, not a memo send).
    public SendFailure? SendFailure { get; private set; }

    /// The card's ✕, or its Try Again with nothing to send again (`dismissSendFailure`).
    public void DismissSendFailure()
    {
        if (SendFailure == null) return;
        SendFailure = null;
        Changed?.Invoke();
    }

    /// The card's Try Again sends what is in the field now; with no words and no attachments there is nothing to send
    /// again and the card just goes (ChatViewController `sendFailureCard.onPrimary`; a memo draft chip doesn't count).
    public static bool TryAgainSends(string fieldText, bool hasAttachments) => fieldText.Trim().Length > 0 || hasAttachments;

    /// A refusal: the card says why (`refuseSend`'s `sendFailure = SendFailure.make(reason:)`).
    /// [WIN-PROBLEM-CARD-REST] One card: when the chat is locked (a resume or a submit refused it during this send),
    /// the problem card names the way on and no "Couldn’t Send" shows as well (`sendFailure = nil   // one card`).
    private void SetSendFailure(string reason) =>
        SendFailure = SessionProblem?.Primary == Transcripts.SessionProblemPrimary.NewChat ? null : Transcripts.SendFailure.Make(reason);

    /// [WIN-SEND-REFUSE-WITHDRAW] A refused typed send's words go back to the field, with why (93f984bb1
    /// LiveChatSession `onDraftReturned` from `refuseSend`): the gateway's reason, or "Your message wasn’t sent." when it
    /// gave none. The words are what the bubble showed (a skill's invocation, not its body). Raised on a background
    /// thread; the composer applies it with ReturnedDraft (typing done meanwhile is never overwritten).
    public event Action<string, string>? DraftReturned;

    /// The field after a send's words come back (AppModel's `onDraftReturned`, [transcript] §6.3): an empty field takes
    /// them; else they go before what was typed meanwhile, unless the field already holds them (or starts with them).
    public static string ReturnedDraft(string typed, string returned)
    {
        if (typed.Length == 0) return returned;
        if (returned.Length > 0 && typed != returned && !typed.StartsWith(returned + "\n", StringComparison.Ordinal))
            return returned + "\n" + typed;
        return typed;
    }

    /// `refuseSend`: the optimistic bubble goes (no bubble left behind and no error card: one failure, one place), the
    /// chat settles, the "Couldn’t Send" card says why, and the words go back to the field. The queue parks on the
    /// Refused outcome (ComposerQueue.Deliver), so a refusal never cascades through the rest of it.
    private void RefuseSend(string localId, string? draft, string text, string reason)
    {
        lock (_lock)
        {
            _t.Withdraw(localId);
            if (_turnPrompt == text) { _turnPrompt = null; _turnStarted = null; }   // no turn ran: nothing to time
        }
        SetSendFailure(draft == null ? "Couldn’t send the call result. Reopen this chat to try again." : reason);
        Changed?.Invoke();
        if (draft != null) DraftReturned?.Invoke(draft, reason.Length == 0 ? NotSentWords : reason);
    }

    // [transcript] How long each turn took (§6.6), by the prompt's row id (or local id) — kept for the app's run.
    private static readonly Dictionary<string, double> TurnMarks = [];
    private DateTimeOffset? _turnStarted;
    private string? _turnPrompt;
    // [transcript] "Waking up…" while a cold bot starts (§6.5), "Still waking up…" after 20 s.
    private DateTimeOffset? _resumeStarted;
    public static readonly TimeSpan StillWakingAfter = TimeSpan.FromSeconds(20);
    /// [composer] The chat's live info: `session.resume`'s `info` and each `session.info` payload (model, provider,
    /// reasoning_effort, fast, yolo, cwd, usage). On a background thread.
    public event Action<JsonNode>? InfoChanged;
    /// [v0.23.6] Epoch seconds until this session's prompt cache stays warm (`cache_warm_until` / `prompt_cache_warm_until`).
    public double? CacheWarmUntil { get; private set; }
    /// Live context window fill, prompt-cache hit rate, and cache TTL snapshot for this chat.
    public Hermes.Core.Shell.SessionUsageSnapshot? Usage { get; private set; }
    public event Action<Hermes.Core.Shell.SessionUsageSnapshot>? UsageChanged;

    private void ApplyUsagePayload(JsonNode? payload)
    {
        if (payload == null) return;
        CacheWarmUntil = Hermes.Core.Composer.PromptCacheClock.MergeWarmUntil(CacheWarmUntil, payload);
        var next = Hermes.Core.Shell.SessionUsageSnapshot.Merge(Usage, payload);
        if (next != null && next != Usage)
        {
            Usage = next;
            if (next.CacheWarmUntil is { } w) CacheWarmUntil = w;
            UsageChanged?.Invoke(next);
        }
        else if (Usage != null && CacheWarmUntil != Usage.CacheWarmUntil)
        {
            Usage = Usage with { CacheWarmUntil = CacheWarmUntil };
            UsageChanged?.Invoke(Usage);
        }
    }

    /// Queries `session.usage` for the bound runtime id to populate context usage, cache hit rate, and cache TTL.
    public async Task RefreshUsageAsync(CancellationToken ct = default)
    {
        var r = _runtimeId;
        if (_closed || string.IsNullOrEmpty(r) || _client.Rpc.State != ConnectionState.Open) return;
        try
        {
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _viewLifetime.Token);
            var answer = await _client.Rpc.RequestAsync("session.usage",
                new JsonObject { ["session_id"] = r, ["profile"] = Profile }, TimeSpan.FromSeconds(15), linked.Token);
            ApplyUsagePayload(answer);
        }
        catch (GatewayException) { }
        catch (OperationCanceledException) { }
    }
    /// [v1.0.0] True once a snapshot advertises `queue_held` (proving `session.interrupt hold_queue` + `prompt.resume_queue`).
    public bool QueueHoldSupported { get; private set; }
    /// [v1.0.0] True when the server holds queued prompts after a Stop until resumed or a new message arrives.
    public bool ServerQueueHeld { get; private set; }

    public void ApplyQueueHeld(JsonNode? snapshot)
    {
        if (snapshot is not JsonObject obj || !obj.ContainsKey("queue_held") || obj.Bool("queue_held") is not { } held) return;
        QueueHoldSupported = true;
        ServerQueueHeld = held;
    }

    /// [v1.0.0] Releases queued input held on the server (`prompt.resume_queue`). Returns false on older gateways (-32601).
    public async Task<bool> ResumeQueueAsync(CancellationToken ct = default)
    {
        var rid = _runtimeId;
        var epoch = Volatile.Read(ref _stopEpoch);
        if (!QueueHoldSupported || string.IsNullOrEmpty(rid)) return false;
        try
        {
            await _client.Rpc.RequestAsync("prompt.resume_queue",
                new JsonObject { ["session_id"] = rid, ["profile"] = Profile }, TimeSpan.FromSeconds(15), ct);
            if (_runtimeId != rid || epoch != Volatile.Read(ref _stopEpoch)) return false;
            ServerQueueHeld = false;
            ResumeServerStream();
            return true;
        }
        catch (GatewayException e) when (e.RpcCode == -32601)
        {
            QueueHoldSupported = false;
            return false;
        }
        catch (GatewayException)
        {
            return false;
        }
    }
    /// [composer] A reply ended. True when the gateway said it is idle (`session.info running:false`); false at
    /// `message.complete` or an error, when the queue waits a moment for that.
    public event Action<bool>? TurnEnded;
    /// [composer] Stop was pressed (the queue parks).
    public event Action? Stopped;
    /// [WIN-OWN-TURN-ROWS] A turn of ours began (true: the send's own bubble, a stream frame, a resume that found one
    /// running) or ended (false), as the Mac's `onRunningChange`: Busy as it stands after a Changed that moved it. Raised
    /// on the thread that changed it.
    public event Action<bool>? RunningChanged;
    /// [WIN-OWN-TURN-ROWS] The resume named the chat's stored id as another than it had (`onStoredIdResolved`): (from, to).
    public event Action<string, string>? StoredIdResolved;
    private int _reportedRunning;

    private void ReportRunning()
    {
        var now = Busy ? 1 : 0;
        if (Interlocked.Exchange(ref _reportedRunning, now) != now) RunningChanged?.Invoke(now == 1);
    }

    /// Follows a gateway-resolved or compacted stored session id, migrating local draft scope and notifying listeners.
    public bool AdoptCompactedId(string? resolved)
    {
        var next = resolved?.Trim();
        if (string.IsNullOrEmpty(next)) return false;
        string from;
        string draftScopeBefore;
        lock (_lock)
        {
            if (next == StoredId) return false;
            from = StoredId;
            draftScopeBefore = DraftScope;
            StoredId = next;
        }
        MigrateDraftScope(draftScopeBefore);
        StoredIdResolved?.Invoke(from, next);   // [WIN-OWN-TURN-ROWS]
        return true;
    }

    public ChatSession(HermesClient client, string profile, string storedId, string title)
    {
        _client = client;
        Profile = profile;
        StoredId = storedId;
        Title = title;
        _openedId = storedId;
        Outgoing = new Composer.ComposerQueue(this);
        Outgoing.InlineChanged += InlineChanged;
        TurnEnded += Outgoing.TurnEnded;
        Stopped += Outgoing.Stopped;
        client.Rpc.Event += OnEvent;
        client.Rpc.Reconnected += OnReconnected;
        ChatDisplaySettings.Changed += OnDisplaySettingsChanged;
        Changed += ReportRunning;   // [WIN-OWN-TURN-ROWS] first, so RunningChanged comes before the screen's redraw
    }

    private void OnDisplaySettingsChanged()
    {
        if (!_closed && _runtimeId != null && ChatDisplaySettings.ReactionsTouched)
            _ = MirrorReactionsSwitchAsync();
    }

    private void InlineChanged() => Changed?.Invoke();

    public IReadOnlyList<ChatMessage> Messages
    {
        get
        {
            lock (_lock)
            {
                var waiting = Outgoing.InlineMessages;
                if (waiting.Count == 0) return [.. _t.Messages];
                return _t.WithWaiting(waiting);
            }
        }
    }
    public string? ActiveVerificationMessageId
    {
        get
        {
            ChatMessage? latest;
            lock (_lock) latest = VerificationCodePrompt.LatestTurn(_t.Messages);
            return VerificationCodePrompt.ActiveId(latest);
        }
    }
    public bool Busy { get { lock (_lock) return _t.Busy; } }
    public string? Status
    {
        get
        {
            lock (_lock)
            {
                if (_waitingForOwner is { } waiting) return waiting.Status;   // [WIN-OWNER-WAIT]
                if (_t.Status != null || _t.Busy) return _t.Status;
                if (_resumeStarted is { } since && _runtimeId == null)
                    return DateTimeOffset.Now - since >= StillWakingAfter ? "Still waking up…" : "Waking up…";
                // [WIN-EXTERNAL-TURN] Another process's turn (a bot's message, Telegram, a job's hand-off).
                if (ExternalWork != null) return ExternalTurn.StatusWords;
                return null;
            }
        }
    }

    /// How long the turn started by `prompt` (a user message) took, when this app saw it run (TurnMarks, §6.6).
    public double? TurnSeconds(ChatMessage prompt)
    {
        lock (TurnMarks) return TurnMarks.TryGetValue(MarkKey(prompt), out var s) ? s : null;
    }

    private string MarkKey(ChatMessage prompt) =>
        $"{_client.AccountId}\u0001{Profile}\u0001{StoredId}\u0001{(prompt.RowId is { } r ? r.ToString() : prompt.Text)}";
    public bool HasOlder => _hasOlder;

    /// Paints the cache, then reads the newest page and binds the socket. A chat this app just started
    /// (StartedChats, the Mac's `startsNew`) has no stored rows yet: only the resume runs.
    public async Task OpenAsync(CancellationToken ct = default)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _viewLifetime.Token);
        ct = linked.Token;
        var id = StoredId;
        var fresh = StartedChats.Take(Profile, id);
        if (fresh) StartsNew = true;
        var previous = Volatile.Read(ref _appliedVersion);
        var cacheRead = Task.Run(() => _client.Cache?.Read(_client.AccountId, Profile, id), ct);
        var bind = ResumeAsync(ct);
        // Observe resume even when history fails before the await below.
        _ = bind.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
        var history = fresh ? null : RefreshAsync(ct);
        if (history == null || await Task.WhenAny(history, cacheRead) == cacheRead || !history.IsCompletedSuccessfully)
        {
            if (await cacheRead.WaitAsync(ct) is { Count: > 0 } cached)
            {
                var applied = false;
                lock (_lock)
                {
                    if (!_closed && !ct.IsCancellationRequested && StoredId == id && previous == _appliedVersion)
                    {
                        _t.ReplaceWithHistory(SentTitles.Applied(cached));
                        applied = true;
                    }
                }
                if (applied)
                {
                    RestoreLostSends();
                    Changed?.Invoke();
                }
            }
        }
        if (fresh && Messages.Count == 0)
        {
            CancelOlderHistory();
            _hasOlder = false;
            Changed?.Invoke();
        }
        else
        {
            try { await (history ?? RefreshAsync(ct)); }
            catch (GatewayException) { OpenFailed = true; throw; }   // [WIN-PROBLEM-CARD-REST] the Mac's `openError`
        }
        try { await bind; } catch (GatewayException) { /* the first send resumes again */ }
        ct.ThrowIfCancellationRequested();
        OpenSettled();
    }

    /// Bumps the history generation and cancels any in-flight LoadOlderAsync so stale older pages cannot overwrite
    /// `_nextOffset` / `_hasOlder` or prepend out-of-date rows (H17).
    private void CancelOlderHistory()
    {
        CancellationTokenSource? cts;
        bool wasLoading;
        lock (_lock)
        {
            _historyGeneration++;
            cts = _olderCts;
            _olderCts = null;
            wasLoading = IsLoadingOlder;
            IsLoadingOlder = false;
        }
        if (cts != null)
        {
            try { cts.Cancel(); } catch (ObjectDisposedException) { }
        }
        if (wasLoading) Changed?.Invoke();
    }

    /// Re-reads the newest page (REST is the transcript authority).
    public async Task RefreshAsync(CancellationToken ct = default)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _viewLifetime.Token);
        var id = StoredId;
        var version = Interlocked.Increment(ref _refreshVersion);
        CancelOlderHistory();
        var page = await _client.HistoryAsync(Profile, id, 24, 0, linked.Token);
        linked.Token.ThrowIfCancellationRequested();
        CancelOlderHistory();
        lock (_lock)
        {
            if (_closed || id != StoredId || version < _appliedVersion) return;
        }
        if (AdoptCompactedId(page.SessionId)) id = StoredId;
        lock (_lock)
        {
            if (_closed || id != StoredId || version < _appliedVersion) return;
            _appliedVersion = version;
            _nextOffset = page.NextOffset;
            _hasOlder = page.PossiblyTruncated;
            _t.ReplaceWithHistory(SentTitles.Applied(page.Messages));   // [WIN-SENT-TITLES] keeps its title
        }
        CancelOlderHistory();
        // [WIN-LOST-SEND-MARKER/RESTORE] a marked send the page now holds did arrive and goes (`settleLostSends`); every
        // other one this screen does not show comes back where it was said (`restoreLostSends`, as applyFirstPage)
        RestoreLostSends();
        Changed?.Invoke();
        lock (_lock)
        {
            if (_closed || version != _appliedVersion || id != StoredId) return;
            if (_client.Cache is FileTranscriptCache disk) disk.ScheduleWrite(_client.AccountId, Profile, id, page.Messages);
            else _client.Cache?.Write(_client.AccountId, Profile, id, page.Messages);
        }
        NoteStoredRows(page);   // [WIN-EXTERNAL-TURN] rows written by another process? (`checkExternalWork("new rows")`)
    }

    public async Task LoadOlderAsync(CancellationToken ct = default)
    {
        int generation;
        long offset;
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct);
        CancellationTokenSource? previous;
        lock (_lock)
        {
            if (!_hasOlder || IsLoadingOlder) return;
            generation = _historyGeneration;
            offset = _nextOffset;
            previous = _olderCts;
            _olderCts = linked;
            IsLoadingOlder = true;
        }
        if (previous != null)
        {
            try { previous.Cancel(); } catch (ObjectDisposedException) { }
        }
        HistoryPage page;
        try
        {
            page = await _client.HistoryAsync(Profile, StoredId, 60, offset, linked.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            // Superseded by RefreshAsync / ReplaceWithHistory (H17): discard silently.
            return;
        }
        catch (GatewayException)
        {
            lock (_lock)
            {
                if (generation != _historyGeneration) return;
                OlderFailed = true;
            }
            Changed?.Invoke();
            throw;
        }
        finally
        {
            lock (_lock)
            {
                if (ReferenceEquals(_olderCts, linked))
                {
                    _olderCts = null;
                    IsLoadingOlder = false;
                }
            }
        }
        lock (_lock)
        {
            if (generation != _historyGeneration) return;
            OlderFailed = false;
            _nextOffset = page.NextOffset;
            _hasOlder = page.PossiblyTruncated && page.Messages.Count > 0;
            _t.PrependHistory(SentTitles.Applied(page.Messages));   // [WIN-SENT-TITLES] older rows too
        }
        Changed?.Invoke();
    }

    private async Task<string> ResumeAsync(CancellationToken ct)
    {
        await _resumeGate.WaitAsync(ct);
        try
        {
            if (_runtimeId != null) return _runtimeId;
            _resumeStarted ??= DateTimeOffset.Now;
            using var still = new Timer(_ => Changed?.Invoke(), null, StillWakingAfter + TimeSpan.FromMilliseconds(50), Timeout.InfiniteTimeSpan);
            try {
            JsonNode res;
            try
            {
                try { res = await Resume(ct); }
                catch (GatewayException e) when (e.Code is "timeout" or "offline"
                    || (e.RpcCode == 4007 && e.Message.Contains("no longer live")))
                { res = await Resume(ct); }
            }
            catch (GatewayException e) { NoteResumeFailed(e); throw; }   // [WIN-COMPOSER-CARD-IDS] "Couldn’t reopen this chat"
            NoteResumed();   // [WIN-COMPOSER-CARD-IDS] the chat came back
            _runtimeId = res.Text("session_id") ?? throw new GatewayException("rpc", "The gateway didn't open the chat.");
            AdoptCompactedId(res.Text("session_key") ?? res.Text("resumed"));
            // [WIN-INFLIGHT-GRAFT] running, the inflight and queued prompts, a lost send that arrived after all
            ApplyQueueSnapshot(res, bindingRuntime: true);
            if (GraftInflight(res, resuming: res.Str("status") == "resuming")) _ = RefreshQuietly();
            Changed?.Invoke();
            RuntimeBound?.Invoke(_runtimeId);
            _ = MirrorReactionsSwitchAsync();
            if (res.Obj("info") is { } info)
            {
                Cwd = info.Str("cwd") ?? Cwd;
                ApplyUsagePayload(info);
                InfoChanged?.Invoke(info);
            }
            ApplyUsagePayload(res);
            if (Usage?.ContextMax == null) _ = RefreshUsageAsync();
            return _runtimeId;
            } finally { _resumeStarted = null; }
        }
        finally { _resumeGate.Release(); }
    }

    private Task<JsonNode> Resume(CancellationToken ct) => _client.Rpc.RequestAsync("session.resume", new JsonObject
    {
        ["session_id"] = StoredId, ["cols"] = 96, ["source"] = "desktop", ["defer_history"] = true,
        ["omit_messages"] = true, ["profile"] = Profile,
    }, ResumeTimeout, ct);

    /// How long one `session.resume` waits for its answer (the waking resume's two minutes; tests shorten it).
    public TimeSpan ResumeTimeout { get; set; } = TimeSpan.FromSeconds(120);

    /// [composer] Binds the socket to this chat if it isn't (session-scoped calls resume first).
    public Task<string> EnsureRuntimeAsync(CancellationToken ct = default) => ResumeAsync(ct);

    /// [composer] A session-scoped call refused 4001 (stale runtime): the next call resumes.
    public void ForgetRuntime() => _runtimeId = null;

    /// Sends one message. A timeout or socket loss after sending is never resent: the bubble says "Delivery unconfirmed".
    /// [composer] `queued`: a queue drain (`prompt.submit queued:true` waits behind a turn still unwinding).
    /// `display`: what the bubble shows when it isn't the text sent (a skill's invocation).
    public Task<SendOutcome> SendAsync(string text, CancellationToken ct = default, bool queued = false, string? display = null) =>
        SendCoreAsync(text, ct, queued, display, queueId: null);

    /// A call result belongs to the history entry. A rejected send must never put private call details
    /// into the user's composer or leave two independent ways to retry the same message.
    public Task<SendOutcome> SendPhoneResultAsync(string text, CancellationToken ct = default) =>
        SendCoreAsync(text, ct, queued: false, display: null, queueId: null, returnToComposer: false);

    private async Task<SendOutcome> SendCoreAsync(string text, CancellationToken ct, bool queued, string? display, string? queueId,
        bool returnToComposer = true)
    {
        text = text.Trim();
        if (text.Length == 0) return SendOutcome.Refused;
        // [WIN-SENT-TITLES] A titled request whose title came back to the field (a refused send, or its queue row taken
        // out to edit) and is sent again goes out as the request it stands for, in the main bot's chat only.
        if (display == null && Profile == "default" && SentTitles.Prompt(text) is { } prompt)
        {
            display = text;
            text = prompt.Trim();
        }
        // §6.2, §6.3: a fresh send answers the card about the last one (`sendAfterOpen`); a queue drain doesn't.
        if (!queued) { SendFailure = null; ClearProblemForSend(); }
        var draftScopeBefore = DraftScope;
        ChatMessage local;
        lock (_lock)
        {
            _turnGeneration++;
            local = _t.AddLocalUser(display?.Trim() is { Length: > 0 } shown ? shown : text, [], queueId);
            _stopPending = false;
        }
        MigrateDraftScope(draftScopeBefore);
        StopTerminalReached();
        AnchorTurn(local.Id, text);   // [WIN-INFLIGHT-GRAFT] the turn's prompt, by the words that went out
        TurnInterrupted = false;
        _turnStarted = DateTimeOffset.Now;
        _turnPrompt = text;
        Changed?.Invoke();
        EndExternalIfOursRuns();   // [WIN-EXTERNAL-TURN] a turn of ours started
        var draft = !returnToComposer ? null : display?.Trim() is { Length: > 0 } words ? words : text;
        // [WIN-OWNER-WAIT] A refusal because another Hermes process holds the chat waits for it, then sends
        // (ChatSession+OwnerWait.cs; the Mac's submit loop with its `ownerDeadline`).
        var wait = BeginOwnerWaitRun(local.Id);
        var submitted = false; // past this point a timeout or drop means "maybe delivered": never resend
        var resumed = false;
        GatewayException? firstStale = null;
        try
        {
            while (true)
            {
                var runtime = _runtimeId ?? await ResumeAsync(ct);
                JsonNode res;
                try
                {
                    submitted = true;
                    try { res = await Submit(runtime, text, ct, queued, localId: local.Id); }
                    catch (GatewayException e) when (e.RpcCode == 4009 && !IsChatLocked(e))
                    {
                        res = await RetryBusy(runtime, text, ct, queued, local.Id, queueId == null ? null : (wait, e));
                    }
                }
                catch (GatewayException e) when (e.Code == "rpc")
                {
                    submitted = false;   // refused: nothing ran
                    var (step, why) = await OwnerRefusalAsync(wait, e, photos: false);
                    if (step is OwnerStep.NotOwner or OwnerStep.Refuse && DeferBusySend(queueId, wait, e, text))
                        return SendOutcome.Deferred;
                    switch (step)
                    {
                        case OwnerStep.Retry:
                            resumed = false;   // the chat answered on the runtime in hand: a later reap may resume again
                            firstStale = null;
                            continue;
                        case OwnerStep.Stopped:
                            WithdrawStoppedSend(local.Id, draft, text);
                            return SendOutcome.Refused;
                        case OwnerStep.Locked:
                            RefuseSend(local.Id, draft, text, why);
                            ShowChatLocked(why);
                            return SendOutcome.Refused;
                        case OwnerStep.Unconfirmed:
                            return MarkUnconfirmed(local.Id);
                        case OwnerStep.Refuse:
                            RefuseSend(local.Id, draft, text, why);
                            return SendOutcome.Refused;
                    }
                    // 4001 and 4007: a stale runtime resumes once and the send goes once more.
                    if (e.RpcCode is 4001 or 4007 && !resumed)
                    {
                        resumed = true;
                        firstStale = e;
                        _runtimeId = null;
                        continue;
                    }
                    RefuseSend(local.Id, draft, text, e.RpcCode is 4001 or 4007 ? (firstStale ?? e).Message : e.Message);
                    return SendOutcome.Refused;
                }
                catch (GatewayException e) when (e.IsNotConnected && wait.Waiting)
                {
                    submitted = false;   // [WIN-SEND-NOTSENT-REFUSE] never went out: the owner wait goes on while the link is away
                    switch (await OwnerLinkAwayAsync(wait, e))
                    {
                        case OwnerStep.Retry:
                            continue;
                        case OwnerStep.Stopped:
                            WithdrawStoppedSend(local.Id, draft, text);
                            return SendOutcome.Refused;
                    }
                    RefuseSend(local.Id, draft, text, e.Message);
                    return SendOutcome.Refused;
                }
                EndOwnerWait(wait);
                lock (_lock) _t.MarkSent(local.Id, res.Int("user_row_id"));
                break;
            }
        }
        catch (GatewayException e)
        {
            EndOwnerWait(wait);
            // [WIN-SEND-NOTSENT-REFUSE] Only a call that may have gone out (no answer in time, or the socket closed before
            // the gateway answered: `isTimeout || isConnectionLost`) is "Delivery unconfirmed". One that never went out
            // (`isNotConnected`: no socket, the socket wait ran out) is refused and handed back: safe to send again.
            if (submitted && MayHaveGoneOut(e)) return MarkUnconfirmed(local.Id);
            if (queued && e.IsNotConnected)
            {
                lock (_lock)
                {
                    _t.Withdraw(local.Id);
                    if (_turnPrompt == text) { _turnPrompt = null; _turnStarted = null; }
                }
                Changed?.Invoke();
                return SendOutcome.NotSent;
            }
            RefuseSend(local.Id, draft, text, e.Message);
            return SendOutcome.Refused;
        }
        Changed?.Invoke();
        return SendOutcome.Accepted;
    }

    /// [WIN-SEND-NOTSENT-REFUSE] `error.isTimeout || error.isConnectionLost` (LiveChatSession.swift at 93f984bb1): the
    /// request may have reached the gateway. A not-sent one (`isNotConnected`) and any other "offline" never did.
    internal static bool MayHaveGoneOut(GatewayException e) => e.Code == "timeout" || e.IsConnectionLost;

    /// Maybe delivered: the bubble keeps its mark, never withdrawn, never the card, never resent (04 §2.5).
    private SendOutcome MarkUnconfirmed(string localId)
    {
        lock (_lock) _t.MarkFailed(localId, UnconfirmedMark);
        NoteLostSend(localId, memo: false);   // [WIN-LOST-SEND-MARKER] its Sessions row says "Not Delivered:"
        Changed?.Invoke();
        return SendOutcome.Unconfirmed;
    }

    /// [authority] `localId` is the send's own bubble: its `submission_id` ("hq-" + localId) stays the same through every
    /// retry of that send, so a session authority replays one admission rather than adding a turn (LiveChatSession.swift
    /// send). The plain sidecar never sees the key: RpcConnection strips it there (AuthorityWire).
    private Task<JsonNode> Submit(string runtime, string text, CancellationToken ct, bool queued = false, JsonObject? extra = null,
        string? localId = null)
    {
        var p = new JsonObject { ["session_id"] = runtime, ["text"] = text, ["profile"] = Profile };
        if (localId != null) p["submission_id"] = AuthorityWire.SubmissionId(localId);
        if (queued) p["queued"] = true;
        // [chat actions] A rewind's keys (RewindParams.Make): truncate before a stored user row.
        if (extra != null) foreach (var (k, v) in extra) p[k] = v?.DeepClone();
        return SubmitPrompt(p, TimeSpan.FromSeconds(1800), ct, allowAuto: extra == null);
    }

    private async Task<JsonNode> SubmitPrompt(JsonObject prompt, TimeSpan timeout, CancellationToken ct = default,
        bool allowAuto = true)
    {
        var store = Settings.ChatPrefs.Store;
        var receipt = allowAuto && _client.Rpc.SessionAuthority && QueueHoldSupported
            ? _guidance.Apply(prompt, _client.AccountId, Profile, StoredId, store) : null;
        var result = await _client.Rpc.RequestAsync("prompt.submit", prompt, timeout, ct);
        if (receipt != null) _guidance.Accepted(receipt, store, result);
        return result;
    }

    internal TimeSpan BusyRetryWindow { get; set; } = TimeSpan.FromSeconds(6);

    /// 4009: retry every 150 ms for up to 6 s. A composer can then keep this attempt in its queue.
    private async Task<JsonNode> RetryBusy(string runtime, string text, CancellationToken ct, bool queued = false,
        string? localId = null, (OwnerWaitRun Run, GatewayException Refusal)? composer = null)
    {
        var until = DateTimeOffset.UtcNow + BusyRetryWindow;
        while (true)
        {
            await Task.Delay(150, ct);
            if (composer is { } attempt && (_closed || StoppedSince(attempt.Run))) throw attempt.Refusal;
            try { return await Submit(runtime, text, ct, queued, localId: localId); }
            catch (GatewayException e) when (e.RpcCode == 4009 && DateTimeOffset.UtcNow < until) { }
        }
    }

    /// Waits until the stopped turn reaches a terminal event or `limit` expires. Each waiter owns its own timeout so an
    /// earlier waiter's cancelled timer can never wake or clobber a subsequent waiter (M20).
    public async Task<bool> WaitForStopTerminalAsync(TimeSpan? limit = null, CancellationToken ct = default)
    {
        TaskCompletionSource<bool> waiter;
        lock (_lock)
        {
            if (!_stopTerminalPending) return true;
            waiter = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            _stopTerminalWaiters.Add(waiter);
        }
        var timeout = limit ?? StopHoldWindow;
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        if (timeout >= TimeSpan.Zero && timeout != Timeout.InfiniteTimeSpan) cts.CancelAfter(timeout);
        using var reg = cts.Token.Register(() =>
        {
            lock (_lock) _stopTerminalWaiters.Remove(waiter);
            waiter.TrySetResult(false);
        });
        return await waiter.Task;
    }

    /// Marks the stopped turn's terminal event reached and wakes all waiting callers (M20).
    public void StopTerminalReached()
    {
        List<TaskCompletionSource<bool>> waiters;
        lock (_lock)
        {
            _stopTerminalPending = false;
            _stopPending = false;
            if (_stopTerminalWaiters.Count == 0) return;
            waiters = [.. _stopTerminalWaiters];
            _stopTerminalWaiters.Clear();
        }
        foreach (var w in waiters) w.TrySetResult(true);
    }

    /// Stop: local first, then session.interrupt (InterruptTimeout, default 40 s). If it doesn't land, interrupt again
    /// on the next message.start — unless a newer turn or newer Stop has already superseded it (M20).
    public Task StopAsync() => StopAsync(holdQueue: true);

    private async Task StopAsync(bool holdQueue)
    {
        // [WIN-MEMO-SEND-HOST] A memo still staging comes back as the draft; nothing reached the gateway (ChatSession+Memo.cs).
        if (MemoStopWhileStaging()) return;
        StopAttachmentSends(); // increments _stopEpoch and withdraws a send still uploading or attaching (ChatSession+Attachments.cs)
        var stopEpoch = Volatile.Read(ref _stopEpoch);
        int turnGen;
        string? runtime;
        lock (_lock)
        {
            turnGen = _turnGeneration;
            _t.Stop();
            runtime = _runtimeId;
            if (runtime != null) _stopTerminalPending = true;
        }
        TurnInterrupted = true;
        Changed?.Invoke();
        Stopped?.Invoke();
        if (runtime == null)
        {
            StopTerminalReached();
            return;
        }
        try
        {
            var interruptParams = new JsonObject { ["session_id"] = runtime, ["profile"] = Profile };
            if (holdQueue && QueueHoldSupported) interruptParams["hold_queue"] = true;
            await _client.Rpc.RequestAsync("session.interrupt", interruptParams, InterruptTimeout);
            if (holdQueue && QueueHoldSupported && Volatile.Read(ref _stopEpoch) == stopEpoch && _turnGeneration == turnGen)
            {
                ServerQueueHeld = true;
                if (Outgoing.HasServerWork) Outgoing.ApplyServerSnapshot(null, true);
            }
        }
        catch (GatewayException e) when (e.RpcCode is 4001 or 4007)
        {
            lock (_lock)
            {
                if (_runtimeId == runtime && _turnGeneration == turnGen) _runtimeId = null;
            }
            if (Volatile.Read(ref _stopEpoch) == stopEpoch) StopTerminalReached();
        }
        catch (GatewayException)
        {
            lock (_lock)
            {
                if (_turnGeneration == turnGen && Volatile.Read(ref _stopEpoch) == stopEpoch)
                {
                    _stopPending = true;
                    _stopPendingHoldsQueue = holdQueue;
                }
            }
        }
    }

    private void OnEvent(RpcEvent e)
    {
        if (e.Type == "session.reclaimed" && e.Payload.Text("session_id") == _runtimeId) { _runtimeId = null; StopTerminalReached(); return; }
        if (e.SessionId.Length == 0 || e.SessionId != _runtimeId)
        {
            if (e.Type == "hq.replay_truncated" && e.SessionId == _runtimeId) _ = RefreshQuietly();
            return;
        }
        if (_client.Rpc.SessionAuthority && ConsumeAdmissionEvent(e)) return;
        JsonObject? pendingInterrupt = null;
        lock (_lock)
        {
            if (_stopPending && e.Type == "message.start" && _runtimeId is { } r)
            {
                _stopPending = false;
                pendingInterrupt = new JsonObject { ["session_id"] = r, ["profile"] = Profile };
                if (_stopPendingHoldsQueue && QueueHoldSupported) pendingInterrupt["hold_queue"] = true;
            }
        }
        if (pendingInterrupt != null) _ = _client.Rpc.RequestAsync("session.interrupt", pendingInterrupt, InterruptTimeout);
        if (e.Type == "session.resume_progress" && e.Payload.Str("status") == "failed") { _runtimeId = null; StopTerminalReached(); return; }
        if (e.Type == "session.info" && e.Payload is JsonObject info)
        {
            AdoptCompactedId(info.Text("stored_session_id") ?? info.Text("session_key"));
            ApplyQueueSnapshot(info);
            Cwd = info.Str("cwd") ?? Cwd;
            ApplyUsagePayload(info);
            InfoChanged?.Invoke(info);
        }
        if (e.Type is "session.usage" or "message.complete" && e.Payload != null)
        {
            ApplyUsagePayload(e.Payload);
        }
        Transcript.Outcome outcome;
        lock (_lock)
        {
            outcome = _t.Apply(e);
            if (outcome == Transcript.Outcome.TurnEnded) _reportingHelper = false;
        }
        if (e.Type == "message.start" && _client.Rpc.SessionAuthority) Outgoing.DrainHead();
        EventApplied?.Invoke(e);
        if (outcome == Transcript.Outcome.Problem)
        {
            StopTerminalReached();
            string? words;
            lock (_lock) words = _t.ProblemText;
            RaiseProblem(words ?? "");
            return;
        }
        if (outcome == Transcript.Outcome.None)
        {
            if (e.Type is "message.complete" or "error" || (e.Type == "session.info" && e.Payload.Bool("running") == false && !Busy))
                StopTerminalReached();
            if (e.Type == "session.info" && e.Payload.Bool("running") == false && !Busy) TurnEnded?.Invoke(true);
            return;
        }
        if (outcome == Transcript.Outcome.TurnEnded) MarkTurn();
        EndExternalIfOursRuns();   // [WIN-EXTERNAL-TURN] our own turn's frames say what runs from here
        if (e.Type is "message.delta" or "reasoning.delta") NotifyStream();
        else Changed?.Invoke();
        if (outcome == Transcript.Outcome.TurnEnded)
        {
            TurnInterrupted = false; // the stopped turn's end arrived: later turns get their cards
            StopTerminalReached();
            TurnEnded?.Invoke(e.Type == "session.info");
            _ = RefreshQuietly();
            _ = RefreshUsageAsync();
        }
    }

    private void OnReconnected(bool restarted)
    {
        // Re-bind the open chat after every reconnect; a still-live session comes back with the same runtime id.
        if (restarted) _runtimeId = null;
        _ = Task.Run(async () =>
        {
            var read = false;
            try
            {
                if (_runtimeId is { } r)
                {
                    try
                    {
                        var snapshot = await _client.Rpc.RequestAsync("session.activate", new JsonObject
                        { ["session_id"] = r, ["cols"] = 96, ["omit_messages"] = true, ["profile"] = Profile },
                            TimeSpan.FromSeconds(30));
                        // [WIN-INFLIGHT-GRAFT] another turn than ours runs now: ours is sealed and read afresh; then
                        // running, the inflight and queued prompts, a lost send that arrived after all
                        ApplyQueueSnapshot(snapshot, bindingRuntime: true);
                        read |= EndOwnTurnIfAnotherRuns(snapshot);
                        read |= GraftInflight(snapshot);
                    }
                    catch (GatewayException e) when (e.RpcCode is 4001 or 4007) { _runtimeId = null; }
                }
                await ResumeAsync(CancellationToken.None);
                if (restarted || read) await RefreshAsync();
            }
            catch (GatewayException) { }
        });
    }

    /// The turn ended: its length goes on the prompt that started it (by row id once sent, else its words).
    private void MarkTurn()
    {
        if (_turnStarted is not { } started || _turnPrompt is not { } prompt) return;
        _turnStarted = null;
        ChatMessage? user;
        lock (_lock) user = _t.Messages.LastOrDefault(m => m.Role == Role.User && m.Text == prompt);
        if (user == null) return;
        var seconds = (DateTimeOffset.Now - started).TotalSeconds;
        lock (TurnMarks)
        {
            TurnMarks[MarkKey(user)] = seconds;
            TurnMarks[MarkKey(user with { RowId = null })] = seconds;
            if (TurnMarks.Count > 400) TurnMarks.Remove(TurnMarks.Keys.First());
        }
    }

    /// A call on this chat's runtime session (resumed first): `session_id` and `profile` are added to `params`.
    public async Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, CancellationToken ct = default)
    {
        var runtime = await ResumeAsync(ct);
        parameters["session_id"] = runtime;
        parameters["profile"] = Profile;
        return await _client.Rpc.RequestAsync(method, parameters, timeout, ct);
    }

    /// Renames the chat (`session.title` on its runtime, as SessionWrite's socket path); returns the stored title.
    public async Task<string> RenameAsync(string title, CancellationToken ct = default)
    {
        var typed = title.Trim();
        var answer = await CallAsync("session.title", new JsonObject { ["title"] = typed }, TimeSpan.FromSeconds(20), ct);
        Title = answer.Text("title") ?? typed;
        TitleChanged?.Invoke(Title);
        return Title;
    }

    /// The message can take a Tapback from you now: Message Reactions is on, the gateway supports `message.react`,
    /// the message is stored (or the newest of its role, which the gateway resolves via `newest_role`), and settled.
    public bool CanReact(string messageId)
    {
        if (!ChatDisplaySettings.Reactions || ReactionsMissing) return false;
        lock (_lock)
        {
            var m = _t.Messages.LastOrDefault(x => x.Id == messageId);
            if (m == null || m.Role == Role.System || m.IsStreaming || m.IsPending || m.Error != null) return false;
            return (m.ReactionRow ?? m.RowId) != null || _t.Messages.LastOrDefault(x => x.Role == m.Role)?.Id == messageId;
        }
    }

    /// Your Tapback (`message.react`): `emoji` replaces your previous one; your current one (or null) removes it.
    /// Drawn at once; the gateway's list wins when it answers; a refusal puts the old list back.
    public async Task ReactAsync(string messageId, string? emoji, CancellationToken ct = default)
    {
        ChatMessage? m;
        lock (_lock) m = _t.Messages.LastOrDefault(x => x.Id == messageId);
        if (m == null) return;
        var before = m.Reactions ?? [];
        var mine = before.FirstOrDefault(r => r.IsMine)?.Emoji;
        var sent = emoji == mine ? null : emoji;
        var optimistic = Hermes.Core.Transcripts.MessageReactions.Applying(before, sent);
        lock (_lock) _t.SetReactions(messageId, optimistic);
        Changed?.Invoke();
        _ = MirrorReactionsSwitchAsync();
        try
        {
            var p = new JsonObject { ["emoji"] = sent, ["author"] = "user" };
            if ((m.ReactionRow ?? m.RowId) is { } row) p["row_id"] = row;
            else p["newest_role"] = m.Role == Role.User ? "user" : "assistant";
            var answer = await CallAsync("message.react", p, TimeSpan.FromSeconds(10), SessionNeed.ResumeFirst, ct);
            var resolvedRow = answer.Int("row_id") is { } r and > 0 ? r : (long?)null;
            var finalReactions = answer.Get("reactions") is JsonArray
                ? Hermes.Core.Transcripts.MessageReactions.Decode(answer.Get("reactions"))
                : optimistic;
            lock (_lock) _t.SetReactions(messageId, finalReactions, resolvedRow);
        }
        catch (GatewayException e)
        {
            if (e.RpcCode == -32601) ReactionsMissing = true;
            lock (_lock) _t.SetReactions(messageId, before);
            Changed?.Invoke();
            throw;
        }
        catch
        {
            lock (_lock) _t.SetReactions(messageId, before);
            Changed?.Invoke();
            throw;
        }
        Changed?.Invoke();
    }

    /// Writes the Message Reactions switch to this chat's bot (`display.message_reactions`), once per bot and value,
    /// only after the user has toggled the setting.
    public async Task MirrorReactionsSwitchAsync(CancellationToken ct = default)
    {
        if (_closed || !ChatDisplaySettings.ReactionsTouched || _runtimeId == null) return;
        var on = ChatDisplaySettings.Reactions;
        var bot = $"{_client.AccountId}|{Profile}";
        if (_reactionsMirrored == on || ChatDisplaySettings.ReactionsWritten(bot) == on) return;
        _reactionsMirrored = on;
        try
        {
            await CallAsync("config.set", new JsonObject
            {
                ["key"] = ChatDisplaySettings.ReactionsConfigKey,
                ["value"] = on ? "true" : "false",
            }, TimeSpan.FromSeconds(10), SessionNeed.Required, ct);
            ChatDisplaySettings.NoteReactionsWritten(bot, on);
        }
        catch
        {
            if (_reactionsMirrored == on) _reactionsMirrored = null;
        }
    }

    private async Task RefreshQuietly()
    {
        try { await RefreshAsync(); } catch (GatewayException) { } catch (OperationCanceledException) when (_closed) { }
    }

    // ------------------------------------------------------------------ [composer] steers, local rows, session calls

    /// Seals the live reply where it stands and adds the pending bubble under it (the desktop's
    /// `appendMidTurnUserMessage`). Returns the bubble's local id.
    public string BeginSteer(string shown) => BeginSteer(shown, null);

    private string BeginSteer(string shown, string? queueId)
    {
        string id;
        lock (_lock)
        {
            id = _t.BeginSteer(shown, queueId);
            _steerTargets[id] = (Volatile.Read(ref _stopEpoch), _turnGeneration, _activeAdmission,
                _runtimeId is { } runtime && _client.Rpc.SessionAuthority ? _client.Rpc.GenerationOf(runtime) : null);
        }
        Changed?.Invoke();
        return id;
    }

    private bool _steerUnsupported;

    /// A steer targets the original turn even if the socket reconnects while waiting to send. Only the legacy
    /// sidecar retries after a stale runtime. An authority refusal may instead name a stale generation.
    /// `Unsupported`: the gateway can't redirect (4010, -32601).
    public async Task<(Composer.SteerOutcome Outcome, bool Unsupported)> RedirectAsync(string localId, string text)
    {
        (int Epoch, int Turn, string? Admission, long? Generation) target;
        lock (_lock)
            if (!_steerTargets.Remove(localId, out target)) return (Composer.SteerOutcome.Failed, false);
        var inline = Composer.ComposerQueue.IsInlineLocalId(localId);
        bool SameTurn()
        {
            lock (_lock)
                return CanSteerNow && target.Epoch == Volatile.Read(ref _stopEpoch) && target.Turn == _turnGeneration &&
                    (!inline || (!Outgoing.RedirectUnsupported && Outgoing.InlineMessages.Count == 0)) &&
                    (target.Admission == null || target.Admission == _activeAdmission);
        }
        GatewayException? failure = null;
        for (var attempt = 0; attempt < 2; attempt++)
        {
            if (!SameTurn()) break;
            string runtime;
            try { runtime = await ResumeAsync(CancellationToken.None); }
            catch (GatewayException) { break; }
            if (!SameTurn()) break;
            var authority = _client.Rpc.SessionAuthority;
            var fallback = false;
            try
            {
                var request = new JsonObject { ["session_id"] = runtime, ["text"] = text, ["profile"] = Profile };
                if (authority && target.Generation is { } generation) request["execution_generation"] = generation;
                var res = await _client.Rpc.RequestAsync("session.redirect", request, TimeSpan.FromSeconds(20));
                var status = res.Str("status") ?? "";
                if (status == "redirected" || res.Bool("voice_stopped") == true)
                {
                    lock (_lock) _t.SteerTaken(localId);
                    Changed?.Invoke();
                    return (Composer.SteerOutcome.Redirected, false);
                }
                if (status == "queued")
                {
                    lock (_lock) _t.SteerNextTurn(localId);
                    Changed?.Invoke();
                    return (Composer.SteerOutcome.NextTurn, false);
                }
                // On an authority a live agent can report rejection *after* delivery. Only
                // delivered:false proves that the correction may become another prompt.
                if (res.Bool("delivered") != false && (authority || status != "rejected" || res.Bool("delivered") == true))
                    return UnconfirmedSteer(localId);
                // During startup the authority can still accept a correction at its next model call.
                // Never retry a lost acknowledgement or let the next generation receive this steer.
                if (inline && authority && !_steerUnsupported && status == "rejected" && res.Bool("delivered") == false
                    && target.Generation is > 0 && (AuthorityWire.Generation(res) ?? target.Generation) == target.Generation
                    && _runtimeId == runtime && _client.Rpc.SessionAuthority
                    && _client.Rpc.GenerationOf(runtime) == target.Generation && SameTurn())
                {
                    fallback = true;
                    var result = await _client.Rpc.RequestAsync("session.steer", request, TimeSpan.FromSeconds(20));
                    if (result.Str("status") is "queued" or "redirected")
                    {
                        // "queued" here means the running agent's next model call, not a new turn.
                        lock (_lock) _t.SteerTaken(localId);
                        Changed?.Invoke();
                        return (Composer.SteerOutcome.Redirected, false);
                    }
                    if (result.Bool("delivered") != false) return UnconfirmedSteer(localId);
                }
                failure = null;
                break;
            }
            catch (GatewayException e)
            {
                if (MayHaveGoneOut(e) || IsOwnerUnconfirmed(e) ||
                    (authority && (e.RpcCode is -32603 or >= 5000 || RefusalReason(e) == "runtime_draining")))
                    return UnconfirmedSteer(localId);
                if (fallback && e.RpcCode is 4010 or -32601) { _steerUnsupported = true; break; }
                failure = e;
                if (!authority && e.RpcCode == 4001 && attempt == 0 && _runtimeId == runtime) { _runtimeId = null; continue; }
                break;
            }
        }
        lock (_lock) _t.SteerFailed(localId);
        if (!inline || target.Epoch != Volatile.Read(ref _stopEpoch)) Changed?.Invoke();
        return (Composer.SteerOutcome.Failed, failure is { RpcCode: 4010 or -32601 });
    }

    /// Typed words may go into the running reply now: a reply runs and no Stop is unwinding.
    public bool CanSteerNow
    {
        get { lock (_lock) return _t.Busy && !_t.StopUnwinding && !_stopTerminalPending && !TurnInterrupted
                && !ServerQueueHeld && !_t.Preparing && _waitingForOwner == null; }
    }

    private (Composer.SteerOutcome, bool) UnconfirmedSteer(string localId)
    {
        var memo = MemoSendFinished(localId, MemoSendOutcome.Unconfirmed) != null;
        lock (_lock) _t.SteerUnconfirmed(localId);
        NoteLostSend(localId, memo);
        Changed?.Invoke();
        return (Composer.SteerOutcome.Unconfirmed, false);
    }

    /// A local row (a slash command's output): never cached, kept across history reads.
    public string AddLocalRow(Role role, ChatPart part)
    {
        string id;
        lock (_lock) id = _t.AddLocal(role, part);
        Changed?.Invoke();
        return id;
    }

    /// Replaces a local row's part, or removes the row (null).
    public void UpdateLocalRow(string id, ChatPart? part)
    {
        lock (_lock) _t.ReplaceLocal(id, part);
        Changed?.Invoke();
    }

    /// A session-scoped call (spec 1x §0; LiveChatSession+Menus.swift `sessionCall`): `session_id` (when bound) and
    /// `profile` are added; a stale runtime (4001) resumes once and sends once more.
    public async Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, SessionNeed need,
        CancellationToken ct = default)
    {
        if (_runtimeId == null)
        {
            switch (need)
            {
                case SessionNeed.Required: throw new GatewayException("loading", "This chat is still loading. Try again when it is ready.");
                case SessionNeed.ResumeFirst: await ResumeAsync(ct); break;
            }
        }
        var resumed = false;
        while (true)
        {
            var runtime = _runtimeId;
            var p = (JsonObject)parameters.DeepClone();
            if (runtime != null) p["session_id"] = runtime;
            p["profile"] = Profile;
            try { return await _client.Rpc.RequestAsync(method, p, timeout, ct); }
            catch (GatewayException e) when (e.RpcCode == 4001 && !resumed && runtime != null)
            {
                resumed = true;
                _runtimeId = null;
                var stale = e;
                try { await ResumeAsync(ct); }
                catch (GatewayException) { System.Runtime.ExceptionServices.ExceptionDispatchInfo.Throw(stale); }
            }
        }
    }

    // Deliver the leading token immediately and at most one trailing update per frame.
    // The event stream itself remains lossless for the activity log.
    private void NotifyStream()
    {
        lock (_lock)
        {
            if (_closed) return;
            var now = Environment.TickCount64;
            if (now < _nextNotification)
            {
                (_notifyTimer ??= new Timer(_ => NotifyStream())).Change((int)(_nextNotification - now), Timeout.Infinite);
                return;
            }
            _notifyTimer?.Change(Timeout.Infinite, Timeout.Infinite);
            _nextNotification = now + 33;
        }
        Changed?.Invoke();
    }

    public ValueTask DisposeAsync()
    {
        _closed = true;
        Outgoing.InlineChanged -= InlineChanged;
        TurnEnded -= Outgoing.TurnEnded;
        Stopped -= Outgoing.Stopped;
        _viewLifetime.Cancel();
        lock (_lock) _notifyTimer?.Dispose();
        CancelOlderHistory();
        List<TaskCompletionSource<bool>> waiters;
        lock (_lock)
        {
            _stopTerminalPending = false;
            waiters = [.. _stopTerminalWaiters];
            _stopTerminalWaiters.Clear();
        }
        foreach (var w in waiters) w.TrySetResult(false);
        EndExternalWork("screen off");   // [WIN-EXTERNAL-TURN] off screen nothing reads the rows
        _client.Rpc.Event -= OnEvent;
        _client.Rpc.Reconnected -= OnReconnected;
        ChatDisplaySettings.Changed -= OnDisplaySettingsChanged;
        return ValueTask.CompletedTask;
    }
}

/// A composer may defer a known busy refusal. Only unconfirmed attempts might have reached the gateway
/// without a receipt, so they are never automatically retried.
public enum SendOutcome { Accepted, Refused, Unconfirmed, NotSent, Deferred }

/// [composer] What a session-scoped call does without a runtime id (HermesKit SessionCallRuntime).
public enum SessionNeed
{
    /// Resume the chat first (the slash dispatcher).
    ResumeFirst,
    /// Fail with "This chat is still loading." (model writes).
    Required,
    /// Send without `session_id` (`model.options`, `commands.catalog`).
    Optional,
}
