using System.Text.Json.Nodes;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Net;

namespace Hermes.Core.Composer;

public sealed partial class ComposerQueue
{
    // Rows owned by Hermes never enter the local FIFO. A snapshot can beat the RPC receipt,
    // including one in which the admission has already started. Match by input_id, never text.
    private string? _submitting;
    private string? _refusedWhileBusy;
    private readonly List<PendingAdmission> _server = [];
    private readonly Dictionary<string, bool> _transitioned = [];
    private readonly HashSet<string> _controls = [];
    private bool _serverHeld;
    private bool _resuming;

    public bool ServerHeld { get { lock (_lock) return _serverHeld; } }
    internal bool Resuming { get { lock (_lock) return _resuming; } }
    internal bool HasServerWork { get { lock (_lock) return _server.Count > 0 || _submitting != null; } }
    public IReadOnlyList<QueuedMessage> ServerItems
    {
        get
        {
            lock (_lock)
                return [.. _server.Where(r => r.ShowInQueue && (Parked || _serverHeld || !IsInlineSubmission(r.InputId)))
                    .Select(r => new QueuedMessage(r.AdmissionId, r.Text, Automation: r.Automation,
                    ClientLabel: r.Client?.DisplayLabel, AttachedLabel: r.Steering || _controls.Contains(r.AdmissionId)
                        ? "Sending…" : null))];
        }
    }

    public (IReadOnlyList<QueuedMessage> Server, IReadOnlyList<QueuedMessage> Local, bool Paused) CardItems
    {
        get
        {
            lock (_lock)
            {
                var paused = Parked || _serverHeld;
                return (ServerItems, [.. _items.Where(row => paused || !IsInline(row))], paused);
            }
        }
    }

    // Waiting rows are a projection, never part of the running reply, history or retry store.
    // Publish an immutable snapshot so reading a transcript never takes the queue lock inside the chat lock.
    private volatile ChatMessage[] _inlineMessages = [];
    internal IReadOnlyList<ChatMessage> InlineMessages => _inlineMessages;
    internal event Action? InlineChanged;

    private void RefreshInlineMessages()
    {
        lock (_lock)
        {
            var next = new List<ChatMessage>();
            void Add(string localId, string text)
            {
                if (next.Any(m => m.Id == localId)) return;
                next.Add(_inlineMessages.FirstOrDefault(m => m.Id == localId && m.Text == text)
                    ?? new ChatMessage(localId, Role.User, [new TextPart(text)], DateTimeOffset.Now, IsPending: true)
                        { WaitingForReply = true });
            }
            if (!Parked && !_serverHeld)
            {
                foreach (var row in _server)
                    if (row.ShowInQueue && IsInlineSubmission(row.InputId)) Add(row.InputId[3..], row.Text);
                foreach (var row in _items)
                    if (IsInline(row)) Add("local-user-" + row.Id, row.Payload is Voice.MemoFile memo
                        ? Voice.MemoText.Optimistic(memo.Path, row.Text, memo.Words) : row.Text);
            }
            if (next.SequenceEqual(_inlineMessages)) return;
            _inlineMessages = [.. next];
        }
        InlineChanged?.Invoke();
    }

    private static string InputId(QueuedMessage row) => AuthorityWire.SubmissionId("local-user-" + row.Id);

    internal void ApplyServerSnapshot(JsonArray? pending, bool? held)
    {
        if (pending == null && held == null) return;
        List<PendingAdmission> started = [];
        lock (_lock)
        {
            if (held.HasValue) _serverHeld = held.Value;
            if (pending != null)
            {
                var rows = PendingAdmissions.Parse(pending);
                started = [.. rows.Where(row => row.Status == "started" && !row.Steering && row.IsComposerMessage
                    && IsInlineSubmission(row.InputId) && _inlineMessages.Any(m => m.Id == row.InputId[3..]))];
                var inputs = rows.Select(row => row.InputId).ToHashSet(StringComparer.Ordinal);
                _items.RemoveAll(item => inputs.Contains(InputId(item)));
                _server.Clear();
                _server.AddRange(rows.Where(r => !r.IsHidden && (r.IsQueued || r.Steering)));
            }
        }
        foreach (var row in started) _host.InlineStarted(row.AdmissionId, row.InputId, row.Text);
        Changed?.Invoke();
    }

    internal PendingAdmission? AdmissionLeftQueue(string id, bool started)
    {
        PendingAdmission? row;
        lock (_lock)
        {
            if (_submitting != null) _transitioned[id] = started;
            row = _server.Find(r => r.AdmissionId == id);
            if (row == null) return null;
            _server.Remove(row);
        }
        if (started && row.IsComposerMessage && IsInlineSubmission(row.InputId))
            _host.InlineStarted(id, row.InputId, row.Text);
        Changed?.Invoke();
        return row;
    }

    private async Task AdmitAsync(QueuedMessage row, int epoch)
    {
        var receipt = epoch == Volatile.Read(ref _stopEpoch) && _host.CanQueueOnServer
            ? await _host.QueueOnServerAsync(row) : new QueueReceipt(SendOutcome.NotSent);
        var unconfirmed = false;
        var deferred = false;
        var started = false;
        lock (_lock)
        {
            _submitting = null;
            // A snapshot naming this submission already took ownership, even if the RPC reply got lost.
            if (_items.Count > 0 && _items[0].Id == row.Id)
            {
                if (receipt.Outcome == SendOutcome.NotSent) _refusedWhileBusy = row.Id;
                else if (receipt.Outcome == SendOutcome.Deferred) deferred = true;
                else
                {
                    _items.RemoveAt(0);
                    unconfirmed = receipt.Outcome == SendOutcome.Unconfirmed;
                    if (receipt.AdmissionId is { } id && !_server.Any(m => m.AdmissionId == id))
                    {
                        if (!_transitioned.TryGetValue(id, out started))
                        {
                            started = receipt.Started;
                            if (!started) _server.Add(new PendingAdmission(id, 0, "queued", null, 0, null, InputId(row), row.Text, [], false, null, false, null));
                        }
                    }
                }
            }
            _transitioned.Clear();
        }
        if (unconfirmed) _host.MarkQueueUnconfirmed(row);
        if (started && IsInline(row) && receipt.AdmissionId is { } admission)
            _host.InlineStarted(admission, InputId(row), row.Text);
        Changed?.Invoke();
        if (deferred) ScheduleDrain(DrainFallback);
        else DrainHead();
    }

    public bool CanControlServerItem(string id, bool steer)
    {
        lock (_lock)
            return !_controls.Contains(id) && _server.Find(r => r.AdmissionId == id) is
                { IsQueued: true, IsComposerMessage: true, Steering: false } row &&
                (Parked || _serverHeld || !IsInlineSubmission(row.InputId)) &&
                (steer ? row.CanSteer && _host.CanSteerNow && !_serverHeld && !Parked && EditingId == null
                    : row.InputId.StartsWith("hq-local-user-queued-", StringComparison.Ordinal));
    }

    public async Task ControlServerItemAsync(string id, bool steer)
    {
        PendingAdmission row;
        lock (_lock)
        {
            if (!CanControlServerItem(id, steer)) return;
            row = _server.First(r => r.AdmissionId == id);
            _controls.Add(id);
        }
        Changed?.Invoke();
        try
        {
            var result = await _host.ControlQueueAsync(id, steer);
            if (result.Text("admission_id") != id)
            {
                Notice?.Invoke("Couldn’t confirm this change. Check the queue.");
                return;
            }
            lock (_lock)
            {
                // A newer snapshot, if one came first, wins.
                var index = _server.FindIndex(item => ReferenceEquals(item, row));
                if (index < 0) return;
                if (result.Str("status") == "terminal") _server.RemoveAt(index);
                else if (steer && result.Str("status") == "started") _server[index] = row with { Steering = true };
            }
        }
        finally
        {
            lock (_lock) _controls.Remove(id);
            Changed?.Invoke();
        }
    }

    private async Task ResumeHeldAsync()
    {
        lock (_lock)
        {
            if (_resuming) return;
            _resuming = true;
        }
        try
        {
            if (!await _host.ResumeServerQueueAsync())
            {
                Notice?.Invoke("Couldn’t resume the queue. Try again.");
                return;
            }
            lock (_lock) _serverHeld = false;
            DrainHead();
        }
        finally
        {
            lock (_lock) _resuming = false;
            Changed?.Invoke();
        }
    }
}
