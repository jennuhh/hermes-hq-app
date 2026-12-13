using Hermes.Core.Chat;

namespace Hermes.Core.Composer;

/// A message waiting for the running reply to finish. Automatic text follow-ups stay in the conversation
/// even when the gateway needs to wait. Deliberate queue entries and paused work use the queue card.
/// `Display`: what the bubble shows (a skill's invocation); `Text`: what prompt.submit carries. `Hidden`: a goal
/// continuation (no bubble). `AttachmentCount`/`AttachedLabel`: what the attachments feature put beside the words.
public sealed record QueuedMessage(string Id, string Text, string? Display = null, bool Hidden = false,
    int AttachmentCount = 0, string? AttachedLabel = null, object? Payload = null,
    bool Automation = false, string? ClientLabel = null);

/// What a steer into the running reply came to (HermesKit ReplySteerOutcome).
public enum SteerOutcome { Redirected, NextTurn, Failed, Unconfirmed }

public enum SendMode { Auto, Steer, Queue }

public readonly record struct QueueReceipt(SendOutcome Outcome, string? AdmissionId = null, bool Started = false);

/// What the queue needs from the open chat. ChatSession implements it and tests use a fake.
public interface IQueueHost
{
    /// A reply is running (or a send is out).
    bool Busy { get; }
    /// Typed words may go into the running reply now (no Stop unwinding, nothing waiting on another process).
    bool CanSteerNow { get; }
    bool ReportingHelper => false;
    /// The optimistic bubble, busy at once, then prompt.submit (with `queued:true` for queue drains).
    Task<SendOutcome> SendAsync(QueuedMessage message, bool queued);
    /// Stop, locally first (the chat raises its own Stopped, which parks the queue).
    void Stop();
    /// The pending bubble under the running reply; returns its local id.
    string BeginSteer(string shown);
    string BeginTypedSteer(QueuedMessage row) => BeginSteer(row.Text);
    /// `session.redirect` for that bubble; `unsupported` is set when the gateway can't (4010, -32601).
    Task<(SteerOutcome Outcome, bool Unsupported)> FinishSteerAsync(string localId, string text);
    /// [v1.0.0] Releases a server-held queue (`prompt.resume_queue`) when the user clicks Resume.
    Task<bool> ResumeServerQueueAsync() => Task.FromResult(false);
    bool CanQueueOnServer => false;
    Task<QueueReceipt> QueueOnServerAsync(QueuedMessage message) => Task.FromResult(new QueueReceipt(SendOutcome.NotSent));
    void MarkQueueUnconfirmed(QueuedMessage message) { }
    void InlineStarted(string admissionId, string inputId, string text) { }
    Task<System.Text.Json.Nodes.JsonNode?> ControlQueueAsync(string id, bool steer) =>
        Task.FromResult<System.Text.Json.Nodes.JsonNode?>(null);
}

/// The chat's queue (HermesKit/Chat/LiveChatSession.swift "Queue", +QueueEdit.swift, Contracts+composer.swift):
/// sends while a reply runs wait here, Send Now steers or sends, Stop parks it, Resume un-parks, Edit holds a row.
/// Thread-safe; Changed fires on whatever thread changed it.
public sealed partial class ComposerQueue
{
    private readonly IQueueHost _host;
    private readonly object _lock = new();
    private readonly List<QueuedMessage> _items = [];
    private readonly HashSet<string> _steering = [];
    private CancellationTokenSource? _drain;
    private Task _typedSteers = Task.CompletedTask;
    private int _stopEpoch;
    private SendMode? _sendChoice;
    private bool _delivering;

    /// After a turn's message.complete, how long the queue waits for `session.info running:false` before draining.
    public TimeSpan DrainFallback { get; set; } = TimeSpan.FromMilliseconds(1500);

    public ComposerQueue(IQueueHost host)
    {
        _host = host;
        Changed += RefreshInlineMessages;
    }

    public event Action? Changed;
    /// "Couldn’t add this to the running reply…" and the like: the screen shows it under the title.
    public event Action<string>? Notice;
    /// A normal text or memo follow-up reached the running reply. One-message overrides never qualify.
    public event Action? DefaultSteerAccepted;
    /// [WIN-MEMO-SEND-HOST] A row left the queue by the card's Remove (`discarded` false: its words go back to the field)
    /// or Delete (true: nothing comes back). A memo row's recording goes back to the draft chip, or leaves the PC.
    public event Action<QueuedMessage, bool>? Taken;

    public IReadOnlyList<QueuedMessage> Items { get { lock (_lock) return [.. _items]; } }
    public bool Parked { get; private set; }
    public string? EditingId { get; private set; }
    /// The gateway said it cannot redirect (4010, -32601): Send Now is not offered while busy from then on.
    public bool RedirectUnsupported { get; private set; }
    /// The setting is read for each send. An explicit Steer never inherits Auto's model guidance.
    public static SendMode PreferredMode => Settings.ChatPrefs.SendWhileBusy switch
    {
        "queue" => SendMode.Queue,
        "steer" => SendMode.Steer,
        _ => SendMode.Auto,
    };

    public static SendMode Alternate(SendMode mode) => mode == SendMode.Queue ? SendMode.Steer : SendMode.Queue;

    public static IReadOnlyList<SendMode> SendOptions(string text, bool busy)
    {
        if (string.IsNullOrWhiteSpace(text) || SteerRule.IsSlashCommand(text.Trim())) return [];
        return busy ? [SendMode.Auto, SendMode.Steer, SendMode.Queue] : [SendMode.Auto, SendMode.Steer];
    }

    public bool QueuesNextSend
    {
        get => (_sendChoice ?? PreferredMode) == SendMode.Queue;
        set => _sendChoice = value ? SendMode.Queue : SendMode.Steer;
    }

    public void WithAlternateSend(Action send) => WithSendMode(Alternate(PreferredMode), send);

    /// The page may intercept the send (editing, a blocked tray, a command). Never leak the override.
    public void WithSendMode(SendMode mode, Action send)
    {
        _sendChoice = mode;
        try { send(); }
        finally { _sendChoice = null; }
    }

    internal SendMode TakeSendMode(out Action? onSteered)
    {
        var choice = _sendChoice ?? PreferredMode;
        onSteered = _sendChoice == null && choice == SendMode.Steer ? DefaultSteerAccepted : null;
        _sendChoice = null;
        return choice;
    }

    public bool IsSending(string id) { lock (_lock) return _steering.Contains(id) || _submitting == id; }

    // Preserve the presentation across an authority snapshot, including on another HQ device.
    private const string InlinePrefix = "queued-inline-";
    private const string AutoPrefix = InlinePrefix + "auto-";
    internal static bool IsInlineLocalId(string localId) =>
        localId.StartsWith("local-user-" + InlinePrefix, StringComparison.Ordinal);
    internal static bool IsInlineSubmission(string? inputId) =>
        inputId?.StartsWith("hq-local-user-" + InlinePrefix, StringComparison.Ordinal) == true;
    internal static bool IsAutoSubmission(string? inputId) =>
        inputId?.StartsWith("hq-local-user-" + AutoPrefix, StringComparison.Ordinal) == true;
    private static bool IsInline(QueuedMessage item) => item.Id.StartsWith(InlinePrefix, StringComparison.Ordinal);
    private static string NextId(SendMode mode = SendMode.Queue) => (mode switch
    {
        SendMode.Auto => AutoPrefix,
        SendMode.Steer => InlinePrefix,
        _ => "queued-",
    }) + Guid.NewGuid().ToString("N");

    // ------------------------------------------------------------------ sending

    /// Typed words go into the running reply instead of waiting behind it (desktop parity, owner 2026-10-28).
    public bool SteersTyped(string text, string? display, int attachments)
    {
        var t = text.Trim();
        return _host.Busy && _host.CanSteerNow && !RedirectUnsupported && display == null && attachments == 0
            && t.Length > 0 && !SteerRule.IsSlashCommand(t);
    }

    /// A send from the composer (`sendAfterOpen`): steers into a running reply, waits in line, or goes now.
    /// `steer` false: the caller already decided it doesn't go into the running reply (a voice memo, its `payload`,
    /// which may carry no words).
    public void Send(string text, string? display = null, int attachments = 0, string? attachedLabel = null, object? payload = null,
        bool steer = true)
    {
        var mode = TakeSendMode(out var onSteered);
        if (text.Trim().Length == 0 && attachments == 0 && payload == null) return;
        var inline = mode != SendMode.Queue && steer && display == null && attachments == 0 && payload == null
            && !SteerRule.IsSlashCommand(text.Trim());
        // A redirect replaces a helper's report. Auto can instead submit a separate, inline follow-up.
        if (inline && !(mode == SendMode.Auto && _host.ReportingHelper) && InlineMessages.Count == 0 && SteersTyped(text, display, attachments))
        {
            SteerTyped(text, mode, onSteered);
            return;
        }
        SendOrWait(new QueuedMessage(NextId(inline ? mode : SendMode.Queue), text, display, false, attachments, attachedLabel, payload));
    }

    internal void SendMemoOrWait(Voice.MemoFile memo, string typed, bool inline) =>
        SendOrWait(new QueuedMessage(NextId(inline ? SendMode.Auto : SendMode.Queue), typed, Payload: memo));

    private void SendOrWait(QueuedMessage message)
    {
        bool waitInLine;
        lock (_lock)
        {
            // A fresh message is fresh intent: a park left by an earlier Stop never holds it back.
            waitInLine = _host.Busy || _delivering || (_items.Count > 0 && !Parked);
            Parked = false;
            if (waitInLine) _items.Add(message);
            else _delivering = true;
        }
        if (waitInLine)
        {
            Changed?.Invoke();
            DrainHead();
            return;
        }
        Changed?.Invoke();
        _ = Deliver(message, queued: false);
    }

    /// Queues a hidden goal continuation behind the running reply (1x-activity §6.4).
    public void EnqueueHidden(string text, string? display)
    {
        lock (_lock) _items.Add(new QueuedMessage(NextId(), text, display, Hidden: true));
        Changed?.Invoke();
        if (!_host.Busy) DrainHead();
    }

    private async Task Deliver(QueuedMessage message, bool queued)
    {
        var epoch = Volatile.Read(ref _stopEpoch);
        SendOutcome outcome;
        try { outcome = await _host.SendAsync(message, queued); }
        catch (Exception) { outcome = SendOutcome.Refused; }
        var deferred = outcome == SendOutcome.Deferred;
        lock (_lock)
        {
            _delivering = false;
            if ((deferred || (queued && outcome == SendOutcome.NotSent)) && _items.All(m => m.Id != message.Id))
                _items.Insert(0, message);
        }
        if (deferred && epoch == Volatile.Read(ref _stopEpoch))
        {
            Changed?.Invoke();
            ScheduleDrain(DrainFallback);
            return;
        }
        // An offline, refused or unconfirmed send never cascades through the rest of the queue.
        if (outcome != SendOutcome.Accepted) Park();
        else DrainHead();
    }

    // ------------------------------------------------------------------ the turn's end, Stop

    /// The reply ended. `confirmed`: the gateway said it is idle (session.info running:false); otherwise the queue
    /// waits a moment for that before draining anyway (`queued:true` keeps a still-running turn from being interrupted).
    public void TurnEnded(bool confirmed) => ScheduleDrain(confirmed ? TimeSpan.Zero : DrainFallback);

    /// Stop halts the queue too (the web parks it); Send Now, Resume or a fresh send un-parks it.
    public void Stopped()
    {
        Interlocked.Increment(ref _stopEpoch);
        Park();
    }

    public void Park()
    {
        lock (_lock)
        {
            if (_items.Count == 0 || Parked) return;
            Parked = true;
            _drain?.Cancel();
            _drain = null;
        }
        Changed?.Invoke();
    }

    public void ScheduleDrain(TimeSpan delay)
    {
        CancellationTokenSource cts;
        lock (_lock)
        {
            if (_items.Count == 0 || Parked) return;
            _drain?.Cancel();
            cts = _drain = new CancellationTokenSource();
        }
        _ = Task.Run(async () =>
        {
            try { if (delay > TimeSpan.Zero) await Task.Delay(delay, cts.Token); }
            catch (OperationCanceledException) { return; }
            if (cts.IsCancellationRequested) return;
            DrainHead();
        });
    }

    /// Only the head can be admitted. A local-only row, refusal, edit or Stop holds everything behind it.
    public void DrainHead()
    {
        QueuedMessage next;
        bool busy;
        var epoch = Volatile.Read(ref _stopEpoch);
        lock (_lock)
        {
            if (_items.Count == 0 || Parked || _delivering || _items[0].Id == EditingId ||
                _steering.Count > 0 || _serverHeld || _submitting != null) return;
            next = _items[0];
            busy = _host.Busy;
            if (busy)
            {
                if (!_host.CanQueueOnServer || next.Id == _refusedWhileBusy ||
                    next.Display != null || next.Payload != null || !SteerRule.Steerable(next)) return;
                _submitting = next.Id;
            }
            else
            {
                _refusedWhileBusy = null;
                _items.RemoveAt(0);
                _delivering = true;
            }
            _drain?.Cancel();
            _drain = null;
        }
        // Install the real optimistic bubble before withdrawing the waiting projection.
        if (!busy) _ = Deliver(next, queued: true);
        Changed?.Invoke();
        if (busy) _ = AdmitAsync(next, epoch);
    }

    // ------------------------------------------------------------------ the card's actions

    /// Send Now on an idle chat (or Stop and Send on a busy one): it moves to the head; a running reply is stopped so it
    /// goes out when the turn unwinds.
    public void SendNow(string id)
    {
        bool busy;
        lock (_lock)
        {
            var at = _items.FindIndex(m => m.Id == id);
            if (at < 0 || !CanActOnRow) return;
            var item = _items[at];
            _items.RemoveAt(at);
            _items.Insert(0, item);
            busy = _host.Busy;
        }
        if (busy)
        {
            _host.Stop();
            lock (_lock) Parked = false;
            Changed?.Invoke();
            ScheduleDrain(TimeSpan.Zero);
        }
        else
        {
            lock (_lock) Parked = false;
            Changed?.Invoke();
            DrainHead();
        }
    }

    /// Whether Send Now may steer this row into the running reply.
    public bool CanSteer(string id)
    {
        lock (_lock)
        {
            if (!CanActOnRow || !_host.CanSteerNow || RedirectUnsupported) return false;
            var item = _items.Find(m => m.Id == id);
            return item != null && SteerRule.Steerable(item);
        }
    }

    /// Whether the card offers Send Now for a row: idle, or busy and steerable (busy otherwise: only Stop and Send).
    public bool CanSendNow(QueuedMessage item)
    {
        lock (_lock) return CanActOnRow && (!_host.Busy || CanSteer(item.Id));
    }

    private bool CanActOnRow => !Parked && !_serverHeld && EditingId == null && _submitting == null && _steering.Count == 0;

    public bool CanStopAndSend { get { lock (_lock) return CanActOnRow && _host.Busy; } }

    /// The card's Send Now: steers while a reply runs, else sends now.
    public async Task SendNowFromCard(string id)
    {
        if (_host.Busy)
        {
            if (!CanSteer(id)) return; // a second press while the first is out must not become Stop and Send
            await SteerQueued(id);
        }
        else SendNow(id);
    }

    /// The row leaves the queue on `redirected`/`queued`; a refusal keeps the row and says so.
    public async Task<bool> SteerQueued(string id)
    {
        QueuedMessage? item;
        lock (_lock)
        {
            item = _items.Find(m => m.Id == id);
            if (item == null || !CanSteer(id)) item = null;
            else _steering.Add(id);
        }
        if (item == null)
        {
            if (!_host.Busy) SendNow(id);
            return false;
        }
        Changed?.Invoke();
        try
        {
            var local = _host.BeginSteer(item.Display ?? item.Text);
            var (outcome, unsupported) = await _host.FinishSteerAsync(local, item.Text);
            if (unsupported) RedirectUnsupported = true;
            if (outcome == SteerOutcome.Failed)
            {
                Notice?.Invoke(SteerRule.FailedNotice);
                return false;
            }
            lock (_lock)
            {
                _items.RemoveAll(m => m.Id == id);
                if (_items.Count == 0) Parked = false;
            }
            return outcome != SteerOutcome.Unconfirmed;
        }
        finally
        {
            lock (_lock) _steering.Remove(id);
            Changed?.Invoke();
            if (!_host.Busy) DrainHead();
        }
    }

    /// Typed words steered into the running reply in typing order. If the agent cannot take one,
    /// keep it inline until it starts, unless Stop intervenes and pauses the queue.
    public void SteerTyped(string text) => SteerTyped(text, SendMode.Steer);

    private void SteerTyped(string text, SendMode mode, Action? onSteered = null)
    {
        var epoch = Volatile.Read(ref _stopEpoch);
        var row = new QueuedMessage(NextId(mode), text);
        var local = _host.BeginTypedSteer(row);
        lock (_lock)
        {
            var previous = _typedSteers;
            _typedSteers = Task.Run(async () =>
            {
                await previous;
                var (outcome, unsupported) = await _host.FinishSteerAsync(local, text);
                if (unsupported) RedirectUnsupported = true;
                if (outcome == SteerOutcome.Redirected) onSteered?.Invoke();
                if (outcome != SteerOutcome.Failed) return;
                NotTaken(row, epoch);
            });
        }
    }

    /// A refusal can arrive after Stop. Add and park the row together so a drain can't take it in between.
    private void NotTaken(QueuedMessage row, int epoch)
    {
        bool stopped;
        lock (_lock)
        {
            _items.Add(row);
            stopped = Parked = Volatile.Read(ref _stopEpoch) != epoch;
        }
        Changed?.Invoke();
        if (stopped) return;
        if (_host.Busy && !IsInline(row)) Notice?.Invoke(SteerRule.FailedNotice);
        DrainHead();
    }

    // ------------------------------------------------------------------ [WIN-MEMO-SEND-HOST] a memo into the running reply

    /// A voice memo steered into the running reply (LiveChatSession+Memo.swift `steerMemo`): its bubble is already up
    /// (`local`) and its staging started (`staged`, in parallel with any steer still out); it goes after those, in
    /// sending order. `Prompt` null and not `Withdrawn`: staging failed. Not taken, or staging failed: `notTaken` runs
    /// and `row` (the memo as a queue item) joins the queue as turned-down typed words do, so nothing recorded is lost.
    /// Withdrawn by Stop: nothing (the memo is the draft chip already). Returns the chain's step (tests await it).
    public Task SteerStaged(string local, Task<(string? Prompt, bool Withdrawn)> staged, string typed, object payload,
        Action<bool> taken, Action? onSteered = null)
    {
        var epoch = Volatile.Read(ref _stopEpoch);
        lock (_lock)
        {
            var previous = _typedSteers;
            _typedSteers = Task.Run(async () =>
            {
                var (prompt, withdrawn) = await staged;
                await previous;   // an earlier steer goes in first
                if (withdrawn) return;
                if (prompt != null)
                {
                    var (outcome, unsupported) = await _host.FinishSteerAsync(local, prompt);
                    if (unsupported) RedirectUnsupported = true;
                    if (outcome == SteerOutcome.Unconfirmed) return; // its bubble and recording were kept by the session
                    if (outcome != SteerOutcome.Failed)
                    {
                        taken(true);
                        if (outcome == SteerOutcome.Redirected) onSteered?.Invoke();
                        return;
                    }
                }
                taken(false);
                NotTaken(new QueuedMessage(NextId(), typed, Payload: payload), epoch);
            });
            return _typedSteers;
        }
    }

    /// Takes a message out of the queue and returns its words (a hidden goal continuation returns nil).
    public string? Remove(string id)
    {
        QueuedMessage? item;
        lock (_lock)
        {
            item = _items.Find(m => m.Id == id);
            if (item == null || IsSending(id)) return null;
            _items.Remove(item);
            if (_items.Count == 0) Parked = false;
        }
        Changed?.Invoke();
        Taken?.Invoke(item, false);
        return item.Hidden ? null : item.Display ?? item.Text;
    }

    /// Delete: the row is thrown away; nothing comes back to the field.
    public void Discard(string id)
    {
        bool wasHeld;
        QueuedMessage? item;
        lock (_lock)
        {
            item = _items.Find(m => m.Id == id);
            if (item == null || IsSending(id)) return;
            _items.Remove(item);
            wasHeld = EditingId == id;
            if (wasHeld) EditingId = null;
            if (_items.Count == 0) Parked = false;
        }
        Changed?.Invoke();
        Taken?.Invoke(item, true);
        if (wasHeld && !_host.Busy) DrainHead();
    }

    /// [WIN-MEMO-SEND-HOST] A row leaves with its chat (a queued memo handed back as a draft): no Taken, no drain.
    public void Drop(string id)
    {
        lock (_lock)
        {
            if (_items.RemoveAll(m => m.Id == id) == 0) return;
            if (_items.Count == 0) Parked = false;
        }
        Changed?.Invoke();
    }

    /// Resume on a paused queue: idle, the head goes now; a reply running, the turn's end drains it.
    public void Resume()
    {
        lock (_lock)
        {
            if (!Parked && _items.Count == 0 && !_serverHeld) return;
            Parked = false;
        }
        if (ServerHeld) _ = ResumeHeldAsync();
        Changed?.Invoke();
        DrainHead();
    }

    /// A Return in the empty field while idle: the head goes now. Returns whether a message went out.
    public bool SendNextQueued()
    {
        int count;
        lock (_lock) count = _items.Count;
        if (EmptyReturnRule.Decide(_host.Busy, count, Parked, canAct: true) != EmptyReturn.SendNext) return false;
        DrainHead();
        return true;
    }

    /// The empty-field Return as the Mac decides it (ChatViewController.hardwareReturnInEmptyField).
    public EmptyReturn EmptyReturnNow(bool canAct = true)
    {
        QueuedMessage? head;
        int count;
        lock (_lock)
        {
            if (EditingId != null || (_items.Count > 0 && IsInline(_items[0]))) return EmptyReturn.Nothing;
            count = _items.Count;
            head = count > 0 ? _items[0] : null;
        }
        var rule = EmptyReturnRule.Decide(_host.Busy, count, Parked, canAct);
        switch (rule)
        {
            case EmptyReturn.SendNext: SendNextQueued(); break;
            case EmptyReturn.SendNowHead when head != null: _ = SendNowFromCard(head.Id); break;
        }
        return rule;
    }

    // ------------------------------------------------------------------ Edit (spec §15.5)

    /// Whether Edit is offered for a row: its typed words; not a goal continuation, not going out now.
    public bool CanEdit(string id)
    {
        lock (_lock)
        {
            var item = _items.Find(m => m.Id == id);
            return item != null && !item.Hidden && item.Display == null && !IsSending(id);
        }
    }

    /// Holds the row for an edit and returns its words; null when it can't be edited.
    public string? BeginEdit(string id)
    {
        string text;
        lock (_lock)
        {
            if (EditingId != null && EditingId != id) return null;
            var item = _items.Find(m => m.Id == id);
            if (item == null || item.Hidden || item.Display != null || IsSending(id)) return null;
            EditingId = id;
            text = item.Text;
        }
        Changed?.Invoke();
        return text;
    }

    /// Save: the row's words become `text` in place (same id, same position) and the hold ends. False when it is gone.
    public bool SaveEdit(string id, string text)
    {
        bool saved;
        lock (_lock)
        {
            var at = _items.FindIndex(m => m.Id == id);
            saved = at >= 0;
            if (saved) _items[at] = _items[at] with { Text = text };
        }
        EndEdit();
        return saved;
    }

    /// Cancel (or Save done): the hold ends and the queue goes on.
    public void EndEdit()
    {
        lock (_lock)
        {
            if (EditingId == null) return;
            EditingId = null;
        }
        Changed?.Invoke();
        if (!_host.Busy) DrainHead();
    }
}
