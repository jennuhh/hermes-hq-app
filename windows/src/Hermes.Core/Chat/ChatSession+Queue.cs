using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.Model;
using Hermes.Core.Net;

namespace Hermes.Core.Chat;

// A thread keeps listening when its dialog is closed. The same queue follows that session across
// windows, so closing the dialog neither cancels the drain nor installs a second one on reopen.
public sealed partial class ChatSession : IQueueHost
{
    public ComposerQueue Outgoing { get; }
    private string? _activeAdmission;
    private bool _reportingHelper;
    internal bool ReportingHelper { get { lock (_lock) return _reportingHelper && _t.Busy; } }
    bool IQueueHost.ReportingHelper => ReportingHelper;
    private readonly Dictionary<string, (int Epoch, int Turn, string? Admission, long? Generation)> _steerTargets = [];
    internal Func<QueuedMessage, bool, Task<SendOutcome>>? QueueSender { get; set; }

    bool IQueueHost.Busy => Busy || (_client.Rpc.SessionAuthority && ExternalWorking);
    Task<SendOutcome> IQueueHost.SendAsync(QueuedMessage message, bool queued) =>
        _closed ? Task.FromResult(SendOutcome.NotSent)
        : message.Payload is Voice.MemoFile memo ? SendMemoCoreAsync(memo, message.Text, queued, null, null,
            ComposerQueue.IsInlineLocalId("local-user-" + message.Id) ? message.Id : null)
        : message.Payload != null && QueueSender is { } sender ? sender(message, queued)
            : SendCoreAsync(message.Text, CancellationToken.None, queued, message.Display,
                message.Display == null && message.Payload == null && SteerRule.Steerable(message) ? message.Id : null);

    // Only Stop and Send interrupts through this hook. A plain Stop must hold the queue.
    void IQueueHost.Stop() => _ = StopAsync(holdQueue: false);
    string IQueueHost.BeginTypedSteer(QueuedMessage row) => BeginSteer(row.Text, row.Id);
    Task<(Composer.SteerOutcome Outcome, bool Unsupported)> IQueueHost.FinishSteerAsync(string localId, string text) =>
        RedirectAsync(localId, text);
    Task<bool> IQueueHost.ResumeServerQueueAsync() => ResumeQueueAsync();
    bool IQueueHost.CanQueueOnServer
    {
        get { lock (_lock) return !_closed && _client.Rpc.SessionAuthority && _runtimeId != null && QueueHoldSupported && !ServerQueueHeld
            && !_stopTerminalPending && !TurnInterrupted && WaitingForOwner == null && !_t.Preparing; }
    }

    // The gateway explicitly refused this attempt. Keep the same submission ID and one local
    // copy at the FIFO head. Direct callers and messages with staged content keep their own policy.
    private bool DeferBusySend(string? queueId, OwnerWaitRun run, GatewayException e, string text)
    {
        if (queueId == null || _closed || StoppedSince(run) || IsChatLocked(e) || IsOwnerUnconfirmed(e)
            || _client.Rpc.State != Rpc.ConnectionState.Open) return false;
        if (e.RpcCode != 4009 && !WaitsForOwner(e)
            && !(_client.Rpc.SessionAuthority && (RefusalReason(e) ?? e.Message) == "queue_full")) return false;
        lock (_lock)
        {
            if (!_t.Messages.Any(m => m.Id == run.LocalId && m.IsPending) || StoppedSince(run)) return false;
            _t.Withdraw(run.LocalId);
            if (_turnPrompt == text) { _turnPrompt = null; _turnStarted = null; }
        }
        // An automatic send is about to reappear with the same ID in the waiting projection.
        if (!ComposerQueue.IsInlineLocalId(run.LocalId)) Changed?.Invoke();
        return true;
    }

    private void ApplyQueueSnapshot(JsonNode snapshot, bool bindingRuntime = false)
    {
        ApplyQueueHeld(snapshot);
        if (!_client.Rpc.SessionAuthority) return;
        var pending = snapshot.Arr("pending");
        lock (_lock)
        {
            if (snapshot.Bool("running") == false) _reportingHelper = false;
            else if (bindingRuntime)
            {
                // A resume can miss message.start. Only the authority's active automation admission
                // identifies a report; a queued helper or user-supplied text must never opt the turn in.
                var report = PendingAdmissions.ReportingHelperId(pending, snapshot.Int("execution_generation"));
                _reportingHelper = report != null || (_reportingHelper && _activeAdmission != null &&
                    pending?.Any(row => row.Str("status") == "started" && row.Text("admission_id") == _activeAdmission) == true);
                if (report != null) _activeAdmission = report;
            }
        }
        Outgoing.ApplyServerSnapshot(pending, snapshot.Bool("queue_held"));
        if (pending == null) return;
        foreach (var row in pending)
        {
            if (row.Str("status") == "started" && row.Bool("steering") != true && row.Text("admission_id") is { } active)
                _guidance.Started(active, Settings.ChatPrefs.Store);
            if (row.Str("input_id") is not { } input || !input.StartsWith("hq-local-user-queued-", StringComparison.Ordinal)) continue;
            var localId = input[3..];
            ClearLostSend(localId);
            lock (_lock)
            {
                if (!_t.Messages.Any(m => m.Id == localId && m.Error == UnconfirmedMark)) continue;
                _t.Remove(localId);
            }
            Changed?.Invoke();
        }
    }

    // Do not call SendAsync here. It starts a new local turn, replacing the current reply's
    // anchor, duration and stop state. Only the authority can start this follow-up.
    async Task<QueueReceipt> IQueueHost.QueueOnServerAsync(QueuedMessage message)
    {
        if (_runtimeId is not { } runtime || !_client.Rpc.SessionAuthority) return new(SendOutcome.NotSent);
        try
        {
            var prompt = new JsonObject
            {
                ["session_id"] = runtime, ["profile"] = Profile, ["text"] = message.Text,
                ["queued"] = true, ["submission_id"] = AuthorityWire.SubmissionId("local-user-" + message.Id)
            };
            var receipt = await SubmitPrompt(prompt, TimeSpan.FromSeconds(20));
            if (receipt.Bool("voice_stopped") == true) return new(SendOutcome.Accepted);
            var status = receipt.Text("status");
            if (receipt.Text("admission_id") is not { } id || status is not ("queued" or "started" or "terminal"))
                return new(SendOutcome.Unconfirmed);
            return new(SendOutcome.Accepted, status == "terminal" ? null : id, Started: status == "started");
        }
        catch (GatewayException e)
        {
            if (e.Code == "rpc" && (RefusalReason(e) ?? e.Message) == "queue_full") return new(SendOutcome.Deferred);
            return new(MayHaveGoneOut(e) || IsOwnerUnconfirmed(e) || e.RpcCode is -32603 or >= 5000 ||
                RefusalReason(e) == "runtime_draining" ? SendOutcome.Unconfirmed : SendOutcome.NotSent);
        }
    }

    private void ResumeServerStream()
    {
        lock (_lock)
        {
            TurnInterrupted = false;
            _t.ResumeQueue();
        }
        StopTerminalReached();
    }

    // Queue-only completions belong to a separate admission. They must not seal the active answer.
    private bool ConsumeAdmissionEvent(Rpc.RpcEvent e)
    {
        if (e.Type is not ("message.start" or "message.complete")) return false;
        var id = e.AdmissionId ?? e.Payload.Text("admission_id");
        if (e.Type == "message.start" && id != null) _guidance.Started(id, Settings.ChatPrefs.Store);
        var removed = id != null ? Outgoing.AdmissionLeftQueue(id, e.Type == "message.start") : null;
        // The first resumed message can arrive before prompt.resume_queue returns.
        if (e.Type == "message.start" && removed != null && (!ServerQueueHeld || Outgoing.Resuming))
            ResumeServerStream();
        lock (_lock)
        {
            if (e.Type == "message.start")
            {
                _reportingHelper = e.Payload.Str("display_kind") == "async_delegation_complete" ||
                    (_reportingHelper && id != null && id == _activeAdmission);
                _activeAdmission = id;
                if (removed is { IsComposerMessage: true } && !TurnInterrupted && removed.InputId.StartsWith("hq-local-user-queued-", StringComparison.Ordinal)
                    && !_t.Messages.Any(m => m.Id == removed.InputId[3..]))
                    _t.AddGrafted(Transcript.QueuedPrefix, removed.Text, DateTimeOffset.Now);
            }
            else
            {
                var outcome = e.Payload.Str("outcome");
                if (id != null && (outcome == "steered" ||
                    (outcome == "cancelled" && e.Generation == null && _activeAdmission != id) ||
                    (_activeAdmission != null && _activeAdmission != id))) return true;
                _activeAdmission = null;
                _reportingHelper = false;
            }
        }
        return false;
    }

    void IQueueHost.InlineStarted(string admissionId, string inputId, string text)
    {
        var id = inputId[3..];
        var resuming = Outgoing.Resuming;
        lock (_lock)
        {
            if ((TurnInterrupted && !resuming) || _t.Messages.Any(m => m.Id == id)) return;
            var at = Outgoing.InlineMessages.FirstOrDefault(m => m.Id == id)?.Timestamp ?? DateTimeOffset.Now;
            // message.start may have opened the reply before the admission receipt arrived.
            var index = _t.Messages.Count;
            if (_activeAdmission == admissionId && index > 0 && _t.Messages[^1] is { IsStreaming: true, Role: Role.Assistant })
                index--;
            _t.Insert(new ChatMessage(id, Role.User, [new TextPart(text)], at), index);
        }
    }

    async Task<JsonNode?> IQueueHost.ControlQueueAsync(string id, bool steer)
    {
        if (!_client.Rpc.SessionAuthority || _runtimeId is not { } runtime) return null;
        try
        {
            return await _client.Rpc.RequestAsync(steer ? "prompt.steer_queued" : "prompt.cancel", new JsonObject
            {
                ["session_id"] = runtime, ["profile"] = Profile, ["admission_id"] = id
            }, TimeSpan.FromSeconds(15));
        }
        catch (GatewayException) { return null; }
    }

    void IQueueHost.MarkQueueUnconfirmed(QueuedMessage message)
    {
        var id = "local-user-" + message.Id;
        lock (_lock)
            _t.Insert(new ChatMessage(id, Role.User, [new TextPart(message.Text)], DateTimeOffset.Now,
                Error: UnconfirmedMark), _t.Messages.Count);
        NoteLostSend(id, memo: false);
        Changed?.Invoke();
    }
}
