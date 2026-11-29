using System.Text.Json.Nodes;
using Hermes.Core.Net;

namespace Hermes.Core.Kanban;

public sealed record KanbanStoreTiming
{
    public TimeSpan Poll { get; init; } = TimeSpan.FromSeconds(30);
    /// Gentle backstop poll while `/events` is live (keeps relative ages fresh and catches board-level renames/deletes).
    public TimeSpan PollWhenLive { get; init; } = TimeSpan.FromSeconds(60);
    /// Coalesce bursts of `/events` frames into one board read.
    public TimeSpan EventCoalesce { get; init; } = TimeSpan.FromMilliseconds(350);
    /// Exponential backoff between failed `/events` reconnect attempts.
    public TimeSpan RetryBase { get; init; } = TimeSpan.FromSeconds(1);
    public TimeSpan RetryMax { get; init; } = TimeSpan.FromSeconds(30);
    public TimeSpan BoardsStale { get; init; } = TimeSpan.FromSeconds(30);
    public TimeSpan ProfilesStale { get; init; } = TimeSpan.FromSeconds(60);
    /// Skip a redundant reconnect board read when one landed this recently.
    public TimeSpan BoardFresh { get; init; } = TimeSpan.FromSeconds(5);
    /// The wait before a failed board read is asked once more (one quick retry, none after a timeout).
    public TimeSpan RetryDelay { get; init; } = TimeSpan.FromMilliseconds(1500);
    public static KanbanStoreTiming Standard { get; } = new();
}

/// A batch of live events received for a board (empty `TaskIds` means a full resync after reconnect).
public sealed record KanbanLiveBatch(string Board, IReadOnlySet<string> TaskIds, IReadOnlySet<string> Kinds, long? Cursor);

/// Where the chosen board is kept between launches (one per account).
public interface IKanbanPrefs
{
    string? Get(string key);
    void Set(string key, string? value);
}

public sealed class MemoryKanbanPrefs : IKanbanPrefs
{
    private readonly Dictionary<string, string?> _values = [];
    public string? Get(string key) => _values.GetValueOrDefault(key);
    public void Set(string key, string? value) => _values[key] = value;
}

/// The Kanban page's data (HermesKit/Pages/KanbanStore.swift; docs/spec/1x-pages.md §4): the chosen board, boards, bots
/// and the fallback assignee; optimistic writes that undo only the failed task (R21, §4.5); live updates over the
/// plugin's `/events` WebSocket while the page shows (with a backstop poll and automatic fallback to 30 s polling when
/// `/events` is unavailable); plus reads after each write and on a board switch.
///
/// One thread only, as the Mac's KanbanStore is @MainActor: call it from a thread with a SynchronizationContext that
/// runs posted work one at a time (the app's UI thread; MainLoop in the tests), and nothing here awaits with
/// ConfigureAwait(false), so every answer is put away on that thread and `Changed`, `WriteFailed`, `Notice` and
/// `LiveEvents` are raised there. Its state (the optimistic board, the board generation, the count of writes on their
/// way) is plain fields: called from a thread with no such context, two quick moves have their answers handled on pool
/// threads, along with the board reads that follow them and their `Changed` (KanbanStoreThreadTests). The dispatcher
/// nudge after a write is KanbanNudger's own, off this thread, and touches nothing here.
public sealed class KanbanStore
{
    public KanbanApi Api { get; }
    public string AccountId { get; }
    private readonly IKanbanPrefs _prefs;
    private readonly KanbanStoreTiming _timing;
    private readonly Func<IReadOnlyList<KeyValuePair<string, string>>, CancellationToken, Task<IKanbanEventsSocket>>? _dialEvents;
    public bool ReadOnlyGateway { get; set; }

    /// The board the user picked ('' = the server's current board).
    public string Slug { get; private set; }
    public KanbanBoards? Boards { get; private set; }
    /// The shown board's snapshot (optimistic edits applied).
    public KanbanBoard? Board { get; private set; }
    public string? BoardError { get; private set; }
    public bool LoadingBoard { get; private set; }
    public IReadOnlyList<KanbanProfile> Profiles { get; private set; } = [];
    /// `default_assignee` ('' when unset: an unassigned Ready task never runs).
    public string Fallback { get; private set; } = "";
    /// `resolved_default_assignee` (New Task's preselection).
    public string ResolvedDefault { get; private set; } = "default";
    /// True while the `/events` WebSocket for the current board is open.
    public bool EventsLive { get; private set; }
    public KanbanStoreTiming Timing => _timing;

    public event Action? Changed;
    /// A write failed: the gateway's detail (the board puts back only that task).
    public event Action<string>? WriteFailed;
    /// A write was refused before sending (read-only gateway, a locked status).
    public event Action<string>? Notice;
    /// Live events (or a reconnect resync) arrived for a board; task panels subscribe to reload live.
    public event Action<KanbanLiveBatch>? LiveEvents;

    private int _boardGeneration;
    private int _nextToken = 1;
    private int _writesInFlight;
    private DateTimeOffset? _boardsReadAt, _profilesReadAt, _boardReadOkAt;
    private bool _boardsInFlight, _profilesInFlight, _visible;
    private CancellationTokenSource? _poll;
    private CancellationTokenSource? _eventsCts;
    private IKanbanEventsSocket? _eventsSocket;
    private int _eventsGeneration;
    private long? _eventCursor, _boardEventId;
    private int _eventFailures;
    private bool _eventsUnsupported, _pendingBoardsRefresh;
    private bool _eventDirty, _eventRefreshRunning;
    private long? _lastEventRefreshTick;
    private CancellationTokenSource? _eventCoalesceCts;

    public static string SlugKey(string accountId) => "pages.kanbanBoard." + accountId;

    public KanbanStore(KanbanApi api, string accountId, IKanbanPrefs? prefs = null, KanbanStoreTiming? timing = null,
        Func<IReadOnlyList<KeyValuePair<string, string>>, CancellationToken, Task<IKanbanEventsSocket>>? dialEvents = null)
    {
        Api = api;
        AccountId = accountId;
        _prefs = prefs ?? new MemoryKanbanPrefs();
        _timing = timing ?? KanbanStoreTiming.Standard;
        _dialEvents = dialEvents;
        Slug = _prefs.Get(SlugKey(accountId)) ?? "";
    }

    // ------------------------------------------------------------------ derived

    /// The board key ('' resolves to the server's current slug when known).
    public string BoardKey => Slug.Length == 0 ? Boards?.Current ?? "" : Slug;
    public KanbanBoardMeta? CurrentMeta => Boards?.Boards.FirstOrDefault(b => b.Slug == BoardKey);
    public string BoardTitle => KanbanModel.BoardTitle(CurrentMeta?.Slug ?? BoardKey, CurrentMeta?.Name);
    /// The board button's picker: a menu up to eight boards, the pushed list beyond.
    public KanbanBoardPickerStyle BoardPickerStyle => KanbanBoardPicker.StyleFor(Boards?.Boards.Count ?? 0);
    public IReadOnlyList<KanbanBoardChoice> BoardChoices => KanbanBoardPicker.Choices(Boards, BoardKey);

    private void Raise() => Changed?.Invoke();

    // ------------------------------------------------------------------ visibility, polling and live events

    public void SetVisible(bool shown)
    {
        _visible = shown;
        _poll?.Cancel();
        _poll = null;
        if (!shown)
        {
            StopEvents();
            return;
        }
        StartPolling();
        RefreshLists(force: false);
        _ = LoadAndStartEventsAsync();
    }

    public void GatewayReady()
    {
        _eventsUnsupported = false;
        _eventFailures = 0;
        if (!_visible) return;
        var needsBoard = _boardReadOkAt is not { } ok || DateTimeOffset.UtcNow - ok >= _timing.BoardFresh;
        if (needsBoard)
            _ = ReconnectRefreshAsync();
        else
            RestartEventsIfNeeded();
        RefreshLists(force: false);
    }

    private async Task LoadAndStartEventsAsync()
    {
        await ReadBoardAsync();
        if (_visible) StartEventsIfNeeded();
    }

    private async Task ReconnectRefreshAsync()
    {
        await ReadBoardAsync();
        if (!_visible) return;
        LiveEvents?.Invoke(new KanbanLiveBatch(Slug, new HashSet<string>(), new HashSet<string> { "resync" }, _eventCursor));
        RestartEventsIfNeeded();
    }

    private void StartPolling()
    {
        _poll?.Cancel();
        var cts = _poll = new CancellationTokenSource();
        var gap = EventsLive ? _timing.PollWhenLive : _timing.Poll;
        _ = PollAsync(gap, cts.Token);
    }

    private async Task PollAsync(TimeSpan gap, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try { await Task.Delay(gap, ct); } catch (OperationCanceledException) { return; }
            if (_visible) await ReadBoardAsync();
        }
    }

    public void Stop()
    {
        _poll?.Cancel();
        _poll = null;
        StopEvents();
    }

    // ------------------------------------------------------------------ live `/events` stream

    private void StartEventsIfNeeded()
    {
        if (!_visible || _dialEvents == null || _eventsUnsupported || _eventsCts != null) return;
        var generation = ++_eventsGeneration;
        var board = Slug;
        var cts = _eventsCts = new CancellationTokenSource();
        _ = RunEventsAsync(generation, board, cts.Token);
    }

    private void RestartEventsIfNeeded()
    {
        if (!_visible || _dialEvents == null || _eventsUnsupported || EventsLive) return;
        StopEvents();
        StartEventsIfNeeded();
    }

    private void StopEvents()
    {
        _eventsGeneration++;
        _eventsCts?.Cancel();
        _eventsCts?.Dispose();
        _eventsCts = null;
        _eventsSocket?.Close();
        _eventsSocket = null;
        CancelEventCoalesce();
        _pendingBoardsRefresh = false;
        SetEventsLive(false);
    }

    private void SetEventsLive(bool live)
    {
        if (live == EventsLive) return;
        EventsLive = live;
        if (_visible) StartPolling();
    }

    private TimeSpan BackoffDelay(int attempt)
    {
        var factor = 1 << Math.Min(Math.Max(attempt - 1, 0), 5);
        var ms = _timing.RetryBase.TotalMilliseconds * factor;
        return TimeSpan.FromMilliseconds(Math.Min(ms, _timing.RetryMax.TotalMilliseconds));
    }

    private async Task RunEventsAsync(int generation, string board, CancellationToken ct)
    {
        try
        {
            while (!ct.IsCancellationRequested && generation == _eventsGeneration && _visible && !_eventsUnsupported && board == Slug)
            {
                if (_dialEvents == null) return;
                var since = _eventCursor;
                var query = KanbanEventsWire.Query(board, since);
                IKanbanEventsSocket? opened = null;
                var sawFrame = false;
                long? connectedAt = null;
                try
                {
                    var socket = await _dialEvents(query, ct);
                    opened = socket;
                    if (ct.IsCancellationRequested || generation != _eventsGeneration || !_visible || board != Slug)
                    {
                        socket.Close();
                        return;
                    }
                    _eventsSocket = socket;
                    var hadPriorFailure = _eventFailures > 0;
                    if (socket.RefusedStatus == null)
                    {
                        connectedAt = Environment.TickCount64;
                        SetEventsLive(true);
                        if (hadPriorFailure && since == null) MarkEventRefresh();
                    }
                    while (!ct.IsCancellationRequested && generation == _eventsGeneration && board == Slug)
                    {
                        var text = await socket.ReceiveAsync(ct);
                        if (generation != _eventsGeneration || board != Slug) break;
                        if (KanbanEventsWire.Parse(text) is not { } frame) continue;
                        sawFrame = true;
                        _eventFailures = 0;
                        SetEventsLive(true);
                        HandleEventsFrame(frame, board);
                    }
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    opened?.Close();
                    if (ReferenceEquals(_eventsSocket, opened)) _eventsSocket = null;
                    SetEventsLive(false);
                    return;
                }
                catch (Exception) { }

                var closeCode = opened?.CloseCode;
                var refusedStatus = opened?.RefusedStatus;
                opened?.Close();
                if (ReferenceEquals(_eventsSocket, opened)) _eventsSocket = null;
                SetEventsLive(false);

                if (ct.IsCancellationRequested || generation != _eventsGeneration || !_visible || board != Slug) return;

                switch (KanbanEventsWire.EndingFor(closeCode, refusedStatus))
                {
                    case KanbanEventsWire.EndingKind.Unsupported:
                        _eventsUnsupported = true;
                        return;
                    case KanbanEventsWire.EndingKind.PolicyViolation:
                        _ = ReadBoardsAsync();
                        _eventFailures++;
                        try { await Task.Delay(BackoffDelay(_eventFailures), ct); } catch (OperationCanceledException) { return; }
                        break;
                    case KanbanEventsWire.EndingKind.Retry:
                        var stableMs = Math.Min(_timing.RetryBase.TotalMilliseconds, 2000);
                        if (sawFrame || (connectedAt is { } at && Environment.TickCount64 - at >= stableMs))
                            _eventFailures = 1;
                        else
                            _eventFailures++;
                        try { await Task.Delay(BackoffDelay(_eventFailures), ct); } catch (OperationCanceledException) { return; }
                        break;
                }
            }
        }
        finally
        {
            if (generation == _eventsGeneration)
            {
                _eventsCts?.Dispose();
                _eventsCts = null;
                SetEventsLive(false);
            }
        }
    }

    private void HandleEventsFrame(KanbanEventsWire.Frame frame, string board)
    {
        if (frame.Cursor is { } cursor)
            _eventCursor = _eventCursor is { } current ? Math.Max(current, cursor) : cursor;
        if (frame.Events.Count == 0) return;

        var taskIds = new HashSet<string>(frame.Events.Select(e => e.TaskId).OfType<string>());
        var kinds = new HashSet<string>(frame.Events.Select(e => e.Kind));
        LiveEvents?.Invoke(new KanbanLiveBatch(board, taskIds, kinds, frame.Cursor));

        if (frame.Cursor is { } fc && _boardEventId is { } applied && fc <= applied)
            return;
        if (frame.Events.Any(e => e.ChangesBoardCounts))
            _pendingBoardsRefresh = true;
        MarkEventRefresh();
    }

    private void MarkEventRefresh()
    {
        _eventDirty = true;
        PumpEventRefresh();
    }

    private void CancelEventCoalesce()
    {
        _eventCoalesceCts?.Cancel();
        _eventCoalesceCts?.Dispose();
        _eventCoalesceCts = null;
        _eventDirty = false;
    }

    private void PumpEventRefresh()
    {
        if (!_eventDirty || _eventRefreshRunning || !_visible || _writesInFlight > 0) return;
        var gapMs = (long)_timing.EventCoalesce.TotalMilliseconds;
        var now = Environment.TickCount64;
        if (_lastEventRefreshTick is { } last && now - last < gapMs)
        {
            var wait = TimeSpan.FromMilliseconds(Math.Max(1, gapMs - (now - last)));
            _eventCoalesceCts?.Cancel();
            _eventCoalesceCts?.Dispose();
            var cts = _eventCoalesceCts = new CancellationTokenSource();
            _ = WaitAndPumpAsync(wait, cts);
            return;
        }
        _eventCoalesceCts?.Cancel();
        _eventCoalesceCts?.Dispose();
        _eventCoalesceCts = null;
        _eventDirty = false;
        _eventRefreshRunning = true;
        _lastEventRefreshTick = now;
        _ = RunEventRefreshAsync();
    }

    private async Task WaitAndPumpAsync(TimeSpan wait, CancellationTokenSource cts)
    {
        try { await Task.Delay(wait, cts.Token); }
        catch (OperationCanceledException) { return; }
        if (ReferenceEquals(_eventCoalesceCts, cts))
        {
            _eventCoalesceCts.Dispose();
            _eventCoalesceCts = null;
        }
        PumpEventRefresh();
    }

    private async Task RunEventRefreshAsync()
    {
        try
        {
            if (!_visible || _writesInFlight > 0) return;
            var refreshBoards = _pendingBoardsRefresh;
            _pendingBoardsRefresh = false;
            if (_eventCursor is { } cur && _boardEventId is { } applied && cur <= applied && !refreshBoards) return;
            await ReadBoardAsync();
            if (refreshBoards) await ReadBoardsAsync();
        }
        finally
        {
            _eventRefreshRunning = false;
            PumpEventRefresh();
        }
    }

    // ------------------------------------------------------------------ reads

    /// Board now; boards if > 30 s old; bots and fallback if > 60 s old (`force`: all of them).
    public void RefreshAll(bool force)
    {
        _ = ReadBoardAsync();
        RefreshLists(force);
    }

    /// Refresh (F5): every list again, and the board read awaited. The reason when that read failed while a board is
    /// still shown (it stays as saved), else null.
    public async Task<string?> RefreshAsync()
    {
        RefreshLists(force: true);
        var failure = await ReadBoardAsync();
        return Board != null ? failure : null;
    }

    private void RefreshLists(bool force)
    {
        var now = DateTimeOffset.UtcNow;
        if (force || (!_boardsInFlight && (_boardsReadAt is not { } b || now - b > _timing.BoardsStale))) _ = ReadBoardsAsync();
        if (force || (!_profilesInFlight && (_profilesReadAt is not { } p || now - p > _timing.ProfilesStale))) _ = ReadProfilesAsync();
    }

    /// The reason when this read failed; null when it landed or a newer read superseded it.
    public async Task<string?> ReadBoardAsync()
    {
        var generation = ++_boardGeneration;
        var slug = Slug;
        var previousBoardEventId = _boardEventId;
        LoadingBoard = true;
        if (Board == null) Raise();
        try
        {
            KanbanBoard fresh;
            try { fresh = await Api.BoardAsync(slug); }
            catch (GatewayException e) when (e is { Code: "http", Status: 502 or 503 or 504 })
            {
                // One quick retry for a gateway that hiccuped; none after a timeout or while it can't be reached.
                await Task.Delay(_timing.RetryDelay);
                fresh = await Api.BoardAsync(slug);
            }
            if (generation != _boardGeneration || slug != Slug) return null;
            Board = fresh;
            _boardReadOkAt = DateTimeOffset.UtcNow;
            BoardError = null;
            LoadingBoard = false;
            if (fresh.LatestEventId is { } latest)
            {
                _boardEventId = latest;
                if (previousBoardEventId is { } prev && latest < prev)
                    _eventCursor = latest;
                else
                    _eventCursor = _eventCursor is { } cur ? Math.Max(cur, latest) : latest;
                if (_eventCursor is { } c && latest >= c && !_pendingBoardsRefresh)
                    CancelEventCoalesce();
            }
            _lastEventRefreshTick = Environment.TickCount64;
            Raise();
            if (_eventCursor is { } cur2 && fresh.LatestEventId is { } lat2 && lat2 < cur2)
                MarkEventRefresh();
            else
                PumpEventRefresh();
            return null;
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            if (generation != _boardGeneration || slug != Slug) return null;
            _boardReadOkAt = null;
            BoardError = KanbanRest.Reason(e);
            LoadingBoard = false;
            Raise();
            return BoardError;
        }
    }

    public async Task ReadBoardsAsync()
    {
        _boardsInFlight = true;
        try
        {
            var fresh = await Api.BoardsAsync();
            Boards = fresh;
            _boardsReadAt = DateTimeOffset.UtcNow;
            // A picked board that no longer exists falls back to the current one.
            if (Slug.Length > 0 && !fresh.Boards.Any(b => b.Slug == Slug)) Select("");
            Raise();
        }
        catch (Exception) { }
        finally { _boardsInFlight = false; }
    }

    public async Task ReadProfilesAsync()
    {
        _profilesInFlight = true;
        try
        {
            var people = Api.ProfilesAsync();
            var orchestration = Api.OrchestrationAsync();
            try { Profiles = await people; _profilesReadAt = DateTimeOffset.UtcNow; } catch (Exception) { }
            try { (Fallback, ResolvedDefault) = await orchestration; } catch (Exception) { }
            Raise();
        }
        finally { _profilesInFlight = false; }
    }

    /// A board pick: the server's current board stores ''.
    public void Select(string next)
    {
        var stored = next == Boards?.Current ? "" : next;
        if (stored == Slug) return;
        StopEvents();
        _eventCursor = null;
        _boardEventId = null;
        _eventsUnsupported = false;
        _eventFailures = 0;
        Slug = stored;
        _boardReadOkAt = null;
        _prefs.Set(SlugKey(AccountId), stored);
        _boardGeneration++;
        BoardError = null;
        Board = null;
        Raise();
        _ = LoadAndStartEventsAsync();
    }

    private string ResolvedSlug(string slug) => string.IsNullOrEmpty(slug) ? BoardKey : slug;

    /// Renames a board optimistically; rolls back on gateway error and returns the gateway's reason (null on success).
    public async Task<string?> RenameBoardAsync(string slug, string name, CancellationToken ct = default)
    {
        var target = ResolvedSlug(slug);
        var title = name.Trim();
        if (target.Length == 0 || title.Length == 0) return null;
        if (ReadOnlyGateway) return KanbanRest.ReadOnlyNotice;
        var before = Boards;
        if (Boards is { } current)
        {
            Boards = current with { Boards = [.. current.Boards.Select(b => b.Slug == target ? b with { Name = title } : b)] };
            Raise();
        }
        try
        {
            await Api.RenameBoardAsync(target, title, ct);
            await ReadBoardsAsync();
            return null;
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            Boards = before;
            Raise();
            await ReadBoardsAsync();
            return KanbanRest.Reason(e);
        }
    }

    /// Deletes a non-default board optimistically; rolls back on gateway error and returns the reason (null on success).
    /// If the deleted board is currently shown, switches away to "default" (or the first remaining board).
    public async Task<string?> DeleteBoardAsync(string slug, CancellationToken ct = default)
    {
        var target = ResolvedSlug(slug);
        if (target.Length == 0) return null;
        if (!KanbanModel.CanDeleteBoard(target)) return KanbanModel.DefaultBoardKept;
        if (ReadOnlyGateway) return KanbanRest.ReadOnlyNotice;
        var before = Boards;
        var wasShown = BoardKey == target;
        var wasImplicit = Slug.Length == 0;
        if (Boards is { } current)
        {
            var remaining = current.Boards.Where(b => b.Slug != target).ToList();
            var nextCurrent = current.Current == target
                ? (remaining.Any(b => b.Slug == KanbanModel.DefaultBoardSlug)
                    ? KanbanModel.DefaultBoardSlug
                    : remaining.FirstOrDefault()?.Slug ?? "")
                : current.Current;
            Boards = current with { Current = nextCurrent, Boards = remaining };
            Raise();
        }
        try
        {
            await Api.DeleteBoardAsync(target, ct);
            await ReadBoardsAsync();
            if (wasShown)
            {
                var fallback = Boards?.Boards.Any(b => b.Slug == KanbanModel.DefaultBoardSlug) == true
                    ? KanbanModel.DefaultBoardSlug
                    : Boards?.Boards.FirstOrDefault()?.Slug ?? "";
                if (fallback != BoardKey)
                {
                    Select(fallback);
                }
                else if (wasImplicit)
                {
                    StopEvents();
                    _eventCursor = null;
                    _boardEventId = null;
                    _eventsUnsupported = false;
                    _eventFailures = 0;
                    _boardGeneration++;
                    BoardError = null;
                    Board = null;
                    Raise();
                    await ReadBoardAsync();
                    if (_visible) StartEventsIfNeeded();
                }
            }
            return null;
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            Boards = before;
            Raise();
            await ReadBoardsAsync();
            return KanbanRest.Reason(e);
        }
    }

    // ------------------------------------------------------------------ writes (optimistic, §4.5)

    private bool Refused()
    {
        if (!ReadOnlyGateway) return false;
        Notice?.Invoke(KanbanRest.ReadOnlyNotice);
        return true;
    }

    /// Apply `edit`, send `write` on the board it started on, then read the board and the boards list again whatever
    /// happens. A failure puts back only this task (R21). `failed`: the caller tells the failure itself (an alert with
    /// Try Again) in place of `WriteFailed`.
    private async Task<bool> Optimistic(string id, Func<KanbanBoard, int, KanbanBoard> edit, Func<string, Task> write,
        Action<string>? failed = null)
    {
        var started = Slug;
        _boardGeneration++;
        var token = ++_nextToken;
        var before = Board;
        var after = before == null ? null : edit(before, token);
        if (after != null) { Board = after; Raise(); }
        _writesInFlight++;
        try
        {
            await write(started);
            return true;
        }
        catch (Exception e)
        {
            if (before != null && after != null && Board is { } now && Slug == started)
            {
                Board = KanbanModel.RestoreTask(now, before, after, id);
                Raise();
            }
            var reason = KanbanRest.Reason(e);
            if (failed != null) failed(reason); else WriteFailed?.Invoke(reason);
            return false;
        }
        finally
        {
            // The board is read again once the last of quick writes has landed.
            if (--_writesInFlight == 0) _ = ReadBoardAsync();
            _ = ReadBoardsAsync();
        }
    }

    public async Task MoveAsync(KanbanTask task, string to, Action<string>? failed = null)
    {
        if (task.Status == to) return;
        if (KanbanModel.IsLocked(to)) { Notice?.Invoke(KanbanModel.LockedReason(to)); return; }
        if (Refused()) return;
        await Optimistic(task.Id, (b, t) => KanbanModel.MoveCard(b, task.Id, to, t),
            board => Api.PatchAsync(task.Id, new JsonObject { ["status"] = to }, board), failed);
    }

    /// "" unassigns (the gateway's reassign takes an empty profile as none).
    public async Task AssignAsync(KanbanTask task, string profile, Action<string>? failed = null)
    {
        var next = profile.Length == 0 ? null : profile;
        if (task.Assignee == next) return;
        if (Refused()) return;
        await Optimistic(task.Id, (b, t) => KanbanModel.EditCard(b, task.Id, t, x => x with { Assignee = next }),
            board => Api.ReassignAsync(task.Id, profile, board), failed);
    }

    /// Archive: removed at once; on success the caller shows the Undo pill. Returns the board it left (for Undo).
    public async Task<string?> ArchiveAsync(KanbanTask task, Action<string>? failed = null)
    {
        if (Refused()) return null;
        var started = Slug;
        var ok = await Optimistic(task.Id, (b, _) => KanbanModel.RemoveCard(b, task.Id),
            board => Api.PatchAsync(task.Id, new JsonObject { ["status"] = "archived" }, board), failed);
        return ok ? started : null;
    }

    /// Undo an archive on the board it left. Returns the gateway's reason when it failed (the caller offers Try Again).
    public async Task<string?> UnarchiveAsync(KanbanTask task, string status, string board)
    {
        string? failure = null;
        try { await Api.PatchAsync(task.Id, new JsonObject { ["status"] = status }, board); }
        catch (Exception e) { failure = KanbanRest.Reason(e); }
        await ReadBoardAsync();
        await ReadBoardsAsync();
        return failure;
    }

    public async Task<bool> DeleteAsync(KanbanTask task, Action<string>? failed = null)
    {
        if (Refused()) return false;
        return await Optimistic(task.Id, (b, _) => KanbanModel.RemoveCard(b, task.Id), board => Api.DeleteAsync(task.Id, board), failed);
    }

    /// New Task (§4.7). Throws with the gateway's reason; returns a warning to show, if any. `board`: the board New Task
    /// was opened on (default: the board showing now); the create and its move to Start In both go there.
    public async Task<string?> CreateAsync(string title, string body, string? assignee, int priority, IReadOnlyList<string> skills,
        string start, bool goalMode, string? board = null)
    {
        if (ReadOnlyGateway) throw new PagesMessageException(KanbanRest.ReadOnlyNotice);
        var fields = new JsonObject
        {
            ["title"] = title.Trim(), ["priority"] = priority, ["triage"] = start == "triage", ["goal_mode"] = goalMode,
        };
        if (body.Trim() is { Length: > 0 } details) fields["body"] = details;
        if (!string.IsNullOrEmpty(assignee)) fields["assignee"] = assignee;
        if (skills.Count > 0) fields["skills"] = new JsonArray([.. skills.Select(s => (JsonNode)JsonValue.Create(s)!)]);
        var started = board ?? Slug;
        var created = await Api.CreateAsync(fields, started);
        if (created.Task is { } made && made.Status != start)
        {
            try { await Api.PatchAsync(made.Id, new JsonObject { ["status"] = start }, started); } catch (Exception) { }
        }
        _ = ReadBoardAsync();
        _ = ReadBoardsAsync();
        return created.Warning;
    }

    public void Reset()
    {
        Stop();
        _eventCursor = null;
        _boardEventId = null;
        _eventsUnsupported = false;
        _eventFailures = 0;
        Board = null;
        Boards = null;
    }
}
