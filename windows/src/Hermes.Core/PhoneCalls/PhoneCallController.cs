using Hermes.Core.Composer;

namespace Hermes.Core.PhoneCalls;

/// Parameters for initiating a phone call.
public sealed record PhoneStartIntent(
    string To,
    string Goal,
    string? TargetName = null,
    PhoneVoicemailChoice Voicemail = PhoneVoicemailChoice.HangUp,
    string? ChatProfile = null,
    string? ChatSessionId = null,
    bool CallingOwner = false,
    string? Greeting = null,
    bool SendResult = true,
    PhoneSetup? ReviewedSetup = null,
    int? ReviewedRevision = null)
{
    public string OpeningLine => ReviewedSetup is { } setup
        ? PhoneAskOwner.Greeting(setup.OwnerName, setup.RecordCalls, CallingOwner, Greeting)
        : "";
}

/// Keeps one stable samplehost `Idempotency-Key` across retries of the same dial intent (`PhoneStartRetry`).
public sealed class PhoneStartRetry
{
    private PhoneStartIntent? _signature;
    private string? _key;

    public string KeyFor(PhoneStartIntent intent)
    {
        if (_signature != intent || _key == null)
        {
            _signature = intent;
            _key = Guid.NewGuid().ToString();
        }
        return _key;
    }

    public void Reset()
    {
        _signature = null;
        _key = null;
    }
}

/// Per-account phone call state machine & signaling controller (`App/PhoneCalls/PhoneCallController.swift` port).
public sealed class PhoneCallController
{
    private readonly string _accountId;
    private readonly IsamplehostApi _api;
    private readonly IPhoneKeyStore _keys;
    private readonly IPhoneHistoryStore _historyStore;
    private readonly IKeyValueStore? _setupStore;
    private readonly Func<DateTimeOffset> _clock;
    private readonly PhoneStartRetry _retry = new();

    private readonly List<PhoneCallRecord> _history = [];
    private readonly List<PhoneTranscriptLine> _pendingOwnerLines = [];
    private readonly Dictionary<string, string> _localAnswers = new(StringComparer.Ordinal);
    private PhoneSetup _setup = new();
    private volatile bool _purged;
    private bool _detached;
    private bool _changingSetup;
    private bool _seenAlive;
    private int _refreshing;
    private int _readingDetails;
    private int _delivering;
    private int _sending;
    private string _hangupCommand = Guid.NewGuid().ToString();
    private (string? ToolId, string Words, string Command)? _lastMessage;
    public int SetupRevision { get; private set; }
    public bool ChangingSetup => _changingSetup;
    public bool SupportsMediaControls => _api.SupportsMediaControls;
    public bool Sending => _sending != 0;
    public bool SetupNeedsAttention { get; private set; }

    public event Action? Changed;

    public PhoneCallController(
        string accountId,
        IsamplehostApi api,
        IPhoneKeyStore keys,
        IPhoneHistoryStore historyStore,
        IKeyValueStore? setupStore = null,
        Func<DateTimeOffset>? clock = null)
    {
        _accountId = accountId;
        _api = api;
        _keys = keys;
        _historyStore = historyStore;
        _setupStore = setupStore;
        _clock = clock ?? (() => DateTimeOffset.UtcNow);

        LoadSetup();
        var saved = _historyStore.Load(_accountId).Where(c => c.AccountId == _accountId).ToList();
        _history.AddRange(saved.Where(c => c.IsDone));
        ActiveCall = saved.FirstOrDefault(c => c.IsActive && !string.IsNullOrWhiteSpace(c.CallControlId));
        if (ActiveCall is { State: PhoneCallState.Ending } ending)
            ActiveCall = ending with { State = ending.AnsweredAt == null ? PhoneCallState.Ringing : PhoneCallState.Connected };
        if (!_setup.SendResultsToChat) CancelUnsent();
    }

    public string AccountId => _accountId;
    public PhoneSetup Setup => _setup;
    public bool HasApiKey => !string.IsNullOrWhiteSpace(_keys.ReadKey(_accountId));
    public bool IsReady => !_purged && !_detached && !SetupNeedsAttention && HasApiKey && _setup.HasRequiredFields;
    public PhoneCallRecord? ActiveCall { get; private set; }
    public IReadOnlyList<PhoneCallRecord> History => _history;
    public bool HistorySaveFailed { get; private set; }
    public bool NeedsMonitoring => !_purged && !_detached
        && (ActiveCall is { IsActive: true } || _history.Any(c => c.DetailsDeadline != null));

    private void RequireIdle()
    {
        if (_purged || _detached) throw new OperationCanceledException("This account is no longer active.");
        if (_changingSetup || ActiveCall is { IsActive: true })
            throw new InvalidOperationException("Finish the current call or setup change first.");
    }

    public void SaveApiKey(string apiKey)
    {
        RequireIdle();
        if (!_keys.TryReadKey(_accountId, out var previous))
            throw new InvalidOperationException("Windows couldn’t access Credential Locker. Try again.");
        _keys.SaveKey(_accountId, apiKey.Trim());
        if (previous != null && previous != apiKey.Trim()) StoreSetup(ClearSelection(_setup));
        SetupRevision++;
        _retry.Reset();
        Changed?.Invoke();
    }

    internal static PhoneSetup ClearSelection(PhoneSetup setup) =>
        setup with { FromNumber = null, ConnectionId = null, AssistantId = null };

    public void RemoveApiKey()
    {
        RequireIdle();
        if (!_keys.TryDeleteKey(_accountId))
            throw new InvalidOperationException("Windows couldn’t remove the key from Credential Locker. Try again.");
        CancelUnsent();
        StoreSetup(new PhoneSetup());
        SetupNeedsAttention = false;
        Changed?.Invoke();
    }

    public void SaveSetup(PhoneSetup setup)
    {
        RequireIdle();
        StoreSetup(setup);
        SetupNeedsAttention = false;
        Changed?.Invoke();
    }

    private void StoreSetup(PhoneSetup setup)
    {
        _setupStore?.Set(SetupStorageKey, setup.ToJson().ToJsonString());
        _setup = setup;
        SetupRevision++;
        _retry.Reset();
        if (!setup.SendResultsToChat) CancelUnsent();
    }

    public void SetSharing(bool enabled)
    {
        if (_purged || _detached || _changingSetup || ActiveCall?.State == PhoneCallState.Dialing)
            throw new InvalidOperationException("Wait for the current change to finish.");
        StoreSetup(_setup with { SendResultsToChat = enabled });
        Changed?.Invoke();
    }

    private int _sharingRevoked;

    private void CancelUnsent()
    {
        _sharingRevoked++;
        if (ActiveCall is { IsActive: true } active) ActiveCall = active with { ResultDelivery = PhoneResultDeliveryState.Skipped };
        for (var i = 0; i < _history.Count; i++)
            if (_history[i].ResultDelivery == PhoneResultDeliveryState.Pending)
                _history[i] = _history[i] with { ResultDelivery = PhoneResultDeliveryState.Skipped };
        if (ActiveCall is { IsActive: false } finished)
            ActiveCall = _history.FirstOrDefault(c => c.Id == finished.Id);
        Persist();
    }

    private bool Persist()
    {
        if (_purged || _detached && !HasApiKey) return false;
        bool ok;
        if (ActiveCall is { IsActive: true, CallControlId.Length: > 0 } active)
            ok = _historyStore.Save(_accountId, [active, .. _history.Where(c => c.Id != active.Id)]);
        else if (_history.Count > 0) ok = _historyStore.Save(_accountId, _history);
        else ok = _historyStore.Clear(_accountId);
        HistorySaveFailed = !ok;
        return ok;
    }

    public void RetryHistorySave()
    {
        if (!HistorySaveFailed || _purged || _detached) return;
        Persist();
        Changed?.Invoke();
    }

    internal async Task ChangeSetupAsync(int expectedRevision, Func<Task> work)
    {
        RequireIdle();
        CheckSetup(expectedRevision);
        _changingSetup = true;
        try { await work(); }
        finally { _changingSetup = false; Changed?.Invoke(); }
    }

    internal void CheckSetup(int revision)
    {
        if (_purged || _detached || SetupRevision != revision)
            throw new InvalidOperationException("Phone settings changed. Reopen Phone Settings and try again.");
    }

    internal void CommitSetup(int revision, PhoneSetup setup, string? verifiedKey = null)
    {
        CheckSetup(revision);
        if (!_keys.TryReadKey(_accountId, out var previousKey))
            throw new InvalidOperationException("Windows couldn’t access Credential Locker. Try again.");
        if (verifiedKey != null) _keys.SaveKey(_accountId, verifiedKey);
        try { StoreSetup(setup); }
        catch
        {
            if (verifiedKey != null)
            {
                if (previousKey == null) _keys.DeleteKey(_accountId);
                else _keys.SaveKey(_accountId, previousKey);
            }
            throw;
        }
        SetupNeedsAttention = false;
    }

    internal void SetSetupProblem(int revision, bool problem)
    {
        if (_purged || SetupRevision != revision || SetupNeedsAttention == problem) return;
        SetupNeedsAttention = problem;
        Changed?.Invoke();
    }

    public PhoneCallRecord? FindCall(string callId) =>
        ActiveCall?.Id == callId ? ActiveCall : _history.FirstOrDefault(c => c.Id == callId);

    public PhoneStartIntent Review(PhoneStartIntent intent)
    {
        if (intent.ReviewedRevision is { } revision) CheckSetup(revision);
        if (intent.ReviewedSetup != null && intent.ReviewedSetup != _setup)
            throw new InvalidOperationException("Phone settings changed. Please review the call again.");
        if (!HasApiKey) throw new samplehostException(samplehostErrorKind.NoKey, "Add your samplehost API key in Phone Settings first.");
        if (!_setup.HasRequiredFields || SetupNeedsAttention)
            throw new InvalidOperationException("Check your number, voice connection and assistant in Phone Settings before calling.");
        var to = PhoneFormatting.NormalizeDestination(intent.To, _setup.FromNumber!.StartsWith("+1", StringComparison.Ordinal) ? "1" : "")
            ?? throw new ArgumentException("Enter the full phone number with country code.");
        var goal = intent.Goal.Trim();
        if (goal.Length == 0 || goal.Length > PhoneLimits.MaxGoalChars)
            throw new ArgumentException($"Describe the purpose in up to {PhoneLimits.MaxGoalChars} characters.");
        var targetName = intent.TargetName?.Trim();
        if (targetName is { Length: > PhoneLimits.MaxNameChars } || targetName?.Any(char.IsControl) == true)
            throw new ArgumentException($"Use a name of up to {PhoneLimits.MaxNameChars} characters on one line.");
        var greeting = intent.Greeting?.Trim();
        if (greeting is { Length: > PhoneLimits.MaxGreetingChars })
            throw new ArgumentException($"Keep your opening line to {PhoneLimits.MaxGreetingChars} characters.");
        return intent with
        {
            To = to, Goal = goal, TargetName = string.IsNullOrEmpty(targetName) ? null : targetName, Greeting = greeting,
            ReviewedSetup = _setup, ReviewedRevision = SetupRevision,
            SendResult = intent.SendResult && _setup.SendResultsToChat && !string.IsNullOrWhiteSpace(intent.ChatProfile)
                && !string.IsNullOrWhiteSpace(intent.ChatSessionId),
        };
    }

    public async Task<PhoneCallRecord> DialAsync(PhoneStartIntent intent, CancellationToken ct = default)
    {
        RequireIdle();
        intent = Review(intent);
        var apiKey = _keys.ReadKey(_accountId) ?? throw new samplehostException(samplehostErrorKind.NoKey, "Missing samplehost key.");
        var to = intent.To;
        var goal = intent.Goal;
        var targetName = intent.TargetName;
        _seenAlive = false;
        _hangupCommand = Guid.NewGuid().ToString();
        _lastMessage = null;
        _pendingOwnerLines.Clear();
        _localAnswers.Clear();

        var call = new PhoneCallRecord
        {
            Id = Guid.NewGuid().ToString("N")[..12],
            AccountId = _accountId,
            To = to,
            TargetName = string.IsNullOrEmpty(targetName) ? null : targetName,
            Goal = goal,
            CallingOwner = intent.CallingOwner, Greeting = intent.Greeting,
            Voicemail = intent.Voicemail,
            State = PhoneCallState.Dialing,
            StartedAt = _clock(),
            ChatProfile = intent.ChatProfile,
            ChatSessionId = intent.ChatSessionId,
            ResultDelivery = intent.SendResult ? PhoneResultDeliveryState.None : PhoneResultDeliveryState.Skipped,
        };
        ActiveCall = call;
        Changed?.Invoke();

        try
        {
            // Match assistant recording setting before dialing (`PhoneCallController.swift` invariant).
            await _api.PrepareAssistantForCallAsync(apiKey, _setup.AssistantId!, _setup.RecordCalls, ct);
            ct.ThrowIfCancellationRequested();
            CheckSetup(intent.ReviewedRevision!.Value);
            if (ActiveCall?.Id != call.Id || ActiveCall.State != PhoneCallState.Dialing)
                throw new OperationCanceledException("Call canceled.");

            var req = new PhoneDialRequest(
                To: to,
                From: _setup.FromNumber!,
                ConnectionId: _setup.ConnectionId!,
                AssistantId: _setup.AssistantId!,
                Goal: goal,
                TargetName: call.TargetName,
                Voicemail: intent.Voicemail,
                OwnerName: _setup.OwnerName,
                Record: _setup.RecordCalls,
                IdempotencyKey: _retry.KeyFor(intent),
                CallingOwner: intent.CallingOwner, Greeting: intent.Greeting);

            var dialed = await _api.DialAsync(apiKey, req, ct);
            _retry.Reset();
            if (_purged || ActiveCall?.Id != call.Id)
            {
                if (!string.IsNullOrWhiteSpace(dialed.CallControlId))
                {
                    try { await _api.HangupAsync(apiKey, dialed.CallControlId, CancellationToken.None); }
                    catch (Exception) { }
                }
                throw new OperationCanceledException("Account has been signed out.");
            }
            var canceled = ActiveCall.State == PhoneCallState.Ending;
            ActiveCall = call with
            {
                State = PhoneCallState.Ringing,
                CallControlId = dialed.CallControlId,
                CallLegId = dialed.CallLegId,
            };
            Persist();
            if (canceled) return await HangupAsync(PhoneLocalEnd.YouHungUp, CancellationToken.None) ?? throw new OperationCanceledException();
            Changed?.Invoke();
            return ActiveCall;
        }
        catch
        {
            // A rejected preflight is not a completed call and must not send a result.
            if (ActiveCall?.Id == call.Id && ActiveCall.CallControlId == null)
            {
                ActiveCall = null;
                Changed?.Invoke();
            }
            throw;
        }
    }

    // A status check, transcript read and event read can complete in any order. A poll must
    // never bring back a call ended by the owner, or overwrite a newer answer or whisper.
    public async Task<PhoneCallRecord?> RefreshActiveAsync(CancellationToken ct = default)
    {
        if (_purged || ActiveCall is not { IsActive: true } call || call.State == PhoneCallState.Ending ||
            string.IsNullOrWhiteSpace(call.CallControlId) || Interlocked.Exchange(ref _refreshing, 1) != 0)
            return _purged ? null : ActiveCall;
        try
        {
            var key = _keys.ReadKey(_accountId);
            if (string.IsNullOrWhiteSpace(key)) return call;
            var id = call.CallControlId;
            var statusRead = ReadAsync(() => _api.CallStatusAsync(key, id, ct), ct);
            var eventRead = ReadAsync(() => string.IsNullOrWhiteSpace(call.CallLegId)
                ? Task.FromResult<IReadOnlyList<PhoneCallEvent>>([]) : _api.CallEventsAsync(key, call.CallLegId, ct), ct);
            var conversation = await ReadAsync(async () =>
            {
                var convId = call.ConversationId ?? await _api.ConversationIdAsync(key, id, ct);
                var messages = convId == null ? null : await _api.MessagesAsync(key, convId, ct);
                return (Id: convId, Messages: messages);
            }, ct);
            var (status, statusError) = await statusRead;
            var (log, _) = await eventRead;
            if (_purged || ActiveCall is not { IsActive: true } current || current.Id != call.Id
                || current.State == PhoneCallState.Ending) return ActiveCall;
            var now = _clock();
            var events = log ?? [];
            var conv = conversation.Value.Id ?? current.ConversationId;
            var transcript = conversation.Value.Messages is { } messages
                ? PhoneTranscript.Read(messages, _pendingOwnerLines, _localAnswers) : null;
            var lines = transcript?.Lines ?? current.Lines;
            var answeredAt = current.AnsweredAt ?? status?.AnsweredAt
                ?? events.FirstOrDefault(e => e.Type == "call.answered")?.At
                ?? (status?.State is "active" or "answered" or "connected" || conv != null || lines.Count > 0 ? now : (DateTimeOffset?)null);
            if (status?.IsAlive == true) _seenAlive = true;
            var issue = statusError ?? conversation.Error;
            var updated = current with
            {
                State = current.IsOnHold ? PhoneCallState.OnHold : answeredAt != null ? PhoneCallState.Connected : PhoneCallState.Ringing,
                ConversationId = conv,
                AnsweredAt = answeredAt,
                Lines = lines,
                PendingQuestion = transcript == null ? current.PendingQuestion : transcript.PendingQuestion,
                QAs = transcript?.QAs ?? current.QAs,
                VoicemailDetected = current.VoicemailDetected || events.Any(PhoneVerdict.IsVoicemailEvent),
                WatchIssue = issue == null ? null : PhoneMessages.Format(issue, key),
            };
            var ended = events.Any(e => e.Type == "call.hangup") || status is { IsAlive: false }
                || (statusError == null && status == null && (_seenAlive || answeredAt != null ||
                    (now - call.StartedAt).TotalSeconds > PhoneLimits.RingTimeoutSeconds + 10));
            if (ended)
            {
                var summary = current.Summary;
                if (conv != null)
                {
                    var insight = await ReadAsync(() => _api.ConversationSummaryAsync(key, conv, ct), ct);
                    summary = insight.Value?.Summary ?? summary;
                }
                if (_purged || ActiveCall?.Id != current.Id || !ActiveCall.IsActive || ActiveCall.State == PhoneCallState.Ending)
                    return ActiveCall;
                if (ActiveCall != current)
                    updated = updated with { Lines = ActiveCall.Lines, QAs = ActiveCall.QAs, ResultDelivery = ActiveCall.ResultDelivery };
                var outcome = PhoneVerdict.Derive(events, status, current.LocalEnd, updated.Lines, answeredAt != null);
                updated = updated with
                {
                    Summary = summary, EndedAt = status?.EndedAt ?? now,
                    VoicemailDetected = updated.VoicemailDetected || outcome.Kind == PhoneOutcomeKind.Voicemail,
                };
                FinalizeCall(updated, outcome, current.LocalEnd);
                return ActiveCall;
            }

            ActiveCall = updated;
            if (events.Any(e => e.Type == "call.conversation.start_failed" ||
                    e.Type == "call.conversation.ended" && e.At != null && (now - e.At.Value).TotalSeconds >= 15))
                return await HangupAsync(PhoneLocalEnd.AssistantStopped, ct);
            if (answeredAt != null && (now - answeredAt.Value).TotalSeconds >= PhoneLimits.MaxCallSeconds)
                return await HangupAsync(PhoneLocalEnd.SafetyStop, ct);
            if (answeredAt == null && (now - call.StartedAt).TotalSeconds >= PhoneLimits.RingTimeoutSeconds)
                return await HangupAsync(PhoneLocalEnd.RingTimeout, ct);
            if (current.State != updated.State || current.ConversationId != conv || !current.Lines.SequenceEqual(updated.Lines)
                || current.VoicemailDetected != updated.VoicemailDetected || !current.QAs.SequenceEqual(updated.QAs))
                Persist();
            Changed?.Invoke();
            return ActiveCall;
        }
        finally { Interlocked.Exchange(ref _refreshing, 0); }
    }

    private static async Task<(T? Value, Exception? Error)> ReadAsync<T>(Func<Task<T>> read, CancellationToken ct)
    {
        try { return (await read(), null); }
        catch (Exception ex) when (!ct.IsCancellationRequested) { return (default, ex); }
    }

    public Task<bool> AnswerQuestionAsync(string toolCallId, string answer, CancellationToken ct = default) =>
        SendAsync(toolCallId, answer, ct);

    public Task<bool> TellAssistantAsync(string instruction, CancellationToken ct = default) =>
        SendAsync(null, instruction, ct);

    private async Task<bool> SendAsync(string? toolCallId, string text, CancellationToken ct)
    {
        var clean = text.Trim();
        if (clean.Length == 0 || ActiveCall is not { IsLive: true } call || string.IsNullOrWhiteSpace(call.CallControlId)
            || toolCallId != null && call.PendingQuestion?.ToolCallId != toolCallId) return false;
        var key = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(key) || Interlocked.Exchange(ref _sending, 1) != 0) return false;
        var command = _lastMessage is { } last && last.ToolId == toolCallId && last.Words == clean ? last.Command : Guid.NewGuid().ToString();
        _lastMessage = (toolCallId, clean, command);
        try
        {
            Changed?.Invoke();
            if (toolCallId == null)
                await _api.SendOwnerMessageAsync(key, call.CallControlId, clean, command, ct);
            else
                await _api.DeliverAnswerAsync(key, call.CallControlId, call.PendingQuestion!.ToolCallIds, clean, command, ct);

            if (_purged || ActiveCall is not { IsLive: true } current || current.Id != call.Id) return false;
            _lastMessage = null;
            var line = new PhoneTranscriptLine("you-" + Guid.NewGuid().ToString("N")[..8], PhoneSpeaker.You, clean, _clock(), Pending: true);
            _pendingOwnerLines.Add(line);
            if (toolCallId != null)
                foreach (var id in call.PendingQuestion!.ToolCallIds) _localAnswers[id] = clean;
            var qas = current.QAs;
            if (toolCallId != null && !qas.Any(pair => pair.Question == call.PendingQuestion!.Question))
                qas = [.. qas, new PhoneQA(call.PendingQuestion!.Question, clean)];
            ActiveCall = current with
            {
                PendingQuestion = current.PendingQuestion?.ToolCallId == toolCallId ? null : current.PendingQuestion,
                QAs = qas, Lines = [.. current.Lines, line], Error = null,
            };
            Persist();
            return true;
        }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            if (!_purged && ActiveCall is { IsLive: true } current && current.Id == call.Id)
                ActiveCall = current with { Error = "Message didn’t send. " + PhoneMessages.Format(ex, key) };
            return false;
        }
        finally
        {
            Interlocked.Exchange(ref _sending, 0);
            if (!_purged) Changed?.Invoke();
        }
    }

    public async Task ToggleMuteAsync(CancellationToken ct = default)
    {
        if (ActiveCall is not { IsLive: true } call || string.IsNullOrWhiteSpace(call.CallControlId)) return;
        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey)) return;

        var nextMuted = !call.IsMuted;
        try
        {
            await _api.SetMuteAsync(apiKey, call.CallControlId, nextMuted, ct);
            if (ActiveCall is { IsLive: true } cur && cur.Id == call.Id)
            {
                ActiveCall = cur with { IsMuted = nextMuted };
                Changed?.Invoke();
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (ActiveCall is { IsLive: true } cur && cur.Id == call.Id)
            {
                ActiveCall = cur with { Error = PhoneMessages.Format(ex, apiKey) };
                Changed?.Invoke();
            }
        }
    }

    public async Task ToggleHoldAsync(CancellationToken ct = default)
    {
        if (ActiveCall is not { IsLive: true } call || string.IsNullOrWhiteSpace(call.CallControlId)) return;
        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey)) return;

        var nextHold = !call.IsOnHold;
        try
        {
            await _api.SetHoldAsync(apiKey, call.CallControlId, nextHold, ct);
            if (ActiveCall is { IsLive: true } cur && cur.Id == call.Id)
            {
                ActiveCall = cur with { State = nextHold ? PhoneCallState.OnHold : PhoneCallState.Connected };
                Changed?.Invoke();
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (ActiveCall is { IsLive: true } cur && cur.Id == call.Id)
            {
                ActiveCall = cur with { Error = PhoneMessages.Format(ex, apiKey) };
                Changed?.Invoke();
            }
        }
    }

    public async Task<PhoneCallRecord?> HangupAsync(PhoneLocalEnd localEnd = PhoneLocalEnd.YouHungUp, CancellationToken ct = default)
    {
        if (_purged || ActiveCall is not { IsActive: true } call || call.State == PhoneCallState.Ending)
            return _purged ? null : ActiveCall;
        ActiveCall = call with { State = PhoneCallState.Ending, LocalEnd = localEnd };
        Changed?.Invoke();
        // A cancel while Dial is awaiting the network is completed by that same operation.
        if (call.CallControlId == null && call.State == PhoneCallState.Dialing) return ActiveCall;
        var apiKey = _keys.ReadKey(_accountId);
        try
        {
            if (string.IsNullOrWhiteSpace(apiKey) || string.IsNullOrWhiteSpace(call.CallControlId))
                throw new InvalidOperationException("Open samplehost to check this call.");
            await _api.HangupAsync(apiKey, call.CallControlId, _hangupCommand, ct);
        }
        catch (samplehostException ex) when (ex.Kind == samplehostErrorKind.CallEnded) { }
        catch (Exception ex)
        {
            if (!_purged && ActiveCall?.Id == call.Id && ActiveCall.State == PhoneCallState.Ending)
            {
                ActiveCall = call with
                {
                    Error = "Couldn’t end the call. It may still be billed. " + PhoneMessages.Format(ex, apiKey),
                    ResultDelivery = ActiveCall.ResultDelivery,
                };
                Changed?.Invoke();
            }
            if (ct.IsCancellationRequested) throw;
            return ActiveCall;
        }
        if (_purged || ActiveCall?.Id != call.Id) return ActiveCall;

        var outcome = localEnd == PhoneLocalEnd.AssistantStopped
            ? PhoneOutcome.CouldNotConnect("Voice assistant stopped")
            : localEnd == PhoneLocalEnd.RingTimeout && call.AnsweredAt == null
                ? PhoneOutcome.NoAnswer
                : call.VoicemailDetected ? PhoneOutcome.Voicemail : PhoneOutcome.Finished;
        return FinalizeCall(ActiveCall, outcome, localEnd);
    }

    /// samplehost may publish the final words and insight after a hangup. Keep a short, persisted
    /// catch-up window. Never rediscover a deleted record or override a newer privacy decision.
    public async Task RefreshFinishedAsync(CancellationToken ct = default)
    {
        if (_purged || _detached || !_history.Any(c => c.DetailsDeadline != null)
            || Interlocked.Exchange(ref _readingDetails, 1) != 0) return;
        try
        {
            var key = _keys.ReadKey(_accountId);
            var revision = SetupRevision;
            foreach (var call in _history.Where(c => c.DetailsDeadline != null).ToList())
            {
                if (_purged || _detached || SetupRevision != revision) return;
                if (!_history.Contains(call)) continue;
                var conv = call.ConversationId;
                var lines = call.Lines;
                var summary = call.Summary;
                var answers = call.QAs;
                var deadline = call.DetailsDeadline!.Value;
                var remaining = deadline - _clock();
                if (remaining > TimeSpan.Zero && !string.IsNullOrWhiteSpace(key) && call.CallControlId != null)
                {
                    using var budget = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    budget.CancelAfter(remaining > TimeSpan.FromSeconds(10) ? TimeSpan.FromSeconds(10) : remaining);
                    try
                    {
                        conv ??= await _api.ConversationIdAsync(key, call.CallControlId, budget.Token);
                        if (conv != null)
                        {
                            var transcriptRead = ReadAsync(() => _api.MessagesAsync(key, conv, budget.Token), ct);
                            var insight = await ReadAsync(() => _api.ConversationSummaryAsync(key, conv, budget.Token), ct);
                            if ((await transcriptRead).Value is { Count: > 0 } messages)
                            {
                                var pending = call.Lines.Where(l => l.Speaker == PhoneSpeaker.You && l.Pending).ToArray();
                                var snapshot = PhoneTranscript.Read(messages, pending);
                                if (snapshot.Lines.Count >= lines.Count) lines = snapshot.Lines;
                                answers = [.. call.QAs.Concat(snapshot.QAs).DistinctBy(a => a.Question)];
                            }
                            summary = insight.Value?.Summary ?? summary;
                        }
                    }
                    catch (Exception) when (!ct.IsCancellationRequested) { /* finish with local details at the deadline */ }
                }
                ct.ThrowIfCancellationRequested();
                if (_purged || _detached || SetupRevision != revision) return;
                var index = _history.IndexOf(call);
                if (index < 0) continue;
                var done = summary != null || _clock() >= deadline || string.IsNullOrWhiteSpace(key);
                if (!done && call.ConversationId == conv && call.Lines.SequenceEqual(lines) && call.QAs.SequenceEqual(answers)) continue;
                var updated = call with
                {
                    ConversationId = conv, Summary = summary, Lines = lines, QAs = answers,
                    DetailsDeadline = done ? null : deadline,
                };
                _history[index] = updated;
                if (ActiveCall?.Id == call.Id) ActiveCall = updated;
                Persist();
                Changed?.Invoke();
            }
        }
        finally { Interlocked.Exchange(ref _readingDetails, 0); }
    }

    public Task<int> DeliverPendingResultsAsync(Func<string, string, string, Task<bool>> sendToChat, CancellationToken ct = default) =>
        DeliverResultsAsync(async (profile, session, text) => await sendToChat(profile, session, text)
            ? PhoneResultDeliveryState.Delivered : PhoneResultDeliveryState.Pending, ct);

    public async Task<int> DeliverResultsAsync(Func<string, string, string, Task<PhoneResultDeliveryState>> sendToChat,
        CancellationToken ct = default, Func<PhoneCallRecord, bool>? shouldBegin = null)
    {
        if (_purged || _detached || HistorySaveFailed || !_setup.SendResultsToChat || !_history.Any(c => c.ResultDelivery == PhoneResultDeliveryState.Pending)
            || Interlocked.Exchange(ref _delivering, 1) != 0) return 0;
        var delivered = 0;
        var changed = false;
        var consent = _sharingRevoked;
        try
        {
            var key = _keys.ReadKey(_accountId);
            if (string.IsNullOrWhiteSpace(key)) return 0;
            var pending = _history.Where(c => c.ResultDelivery == PhoneResultDeliveryState.Pending && c.DetailsDeadline == null).Reverse().ToList();
            foreach (var call in pending)
            {
                if (_purged || _detached || consent != _sharingRevoked) break;
                ct.ThrowIfCancellationRequested();
                if (!_history.Contains(call) || shouldBegin?.Invoke(call) == false) continue;
                if (string.IsNullOrWhiteSpace(call.ChatProfile) || string.IsNullOrWhiteSpace(call.ChatSessionId))
                {
                    changed |= SetDelivery(call.Id, PhoneResultDeliveryState.Skipped);
                    continue;
                }

                // A crash or account switch after submission must never replay sensitive details.
                // Only a definite refusal restores Pending, and only while consent is unchanged.
                var message = PhoneResultMessage.Format(call, key);
                changed = true;
                if (!SetDelivery(call.Id, PhoneResultDeliveryState.Unconfirmed)) break;
                var state = await sendToChat(call.ChatProfile, call.ChatSessionId, message);
                if (_purged || _detached) break;
                if (state == PhoneResultDeliveryState.Pending && consent != _sharingRevoked)
                    state = PhoneResultDeliveryState.Skipped;
                if (!SetDelivery(call.Id, state)) continue;
                if (state is PhoneResultDeliveryState.Delivered or PhoneResultDeliveryState.Unconfirmed) delivered++;
            }
        }
        finally
        {
            Interlocked.Exchange(ref _delivering, 0);
            if (changed && !_purged && !_detached) Changed?.Invoke();
        }
        return delivered;
    }

    private bool SetDelivery(string id, PhoneResultDeliveryState state)
    {
        var index = _history.FindIndex(c => c.Id == id);
        if (index < 0) return false; // Deleted while awaiting the chat.
        if (_history[index].ResultDelivery == state) return true;
        var previous = _history[index];
        var next = previous with { ResultDelivery = state };
        _history[index] = next;
        if (ActiveCall?.Id == id) ActiveCall = next;
        if (!Persist() && previous.ResultDelivery == PhoneResultDeliveryState.Pending &&
            state == PhoneResultDeliveryState.Unconfirmed)
        {
            // Do not send if the durable copy still says this result can be submitted.
            _history[index] = previous;
            if (ActiveCall?.Id == id) ActiveCall = previous;
            return false;
        }
        return true;
    }

    public bool DeleteCall(string callId)
    {
        if (_purged) return false;
        var removed = _history.RemoveAll(c => c.Id == callId) > 0;
        if (removed)
        {
            if (ActiveCall is { IsDone: true } ended && ended.Id == callId) ActiveCall = null;
            Persist();
            Changed?.Invoke();
        }
        return removed;
    }

    public void ClearHistory()
    {
        _history.Clear();
        if (ActiveCall?.IsDone == true) ActiveCall = null;
        Persist();
        Changed?.Invoke();
    }

    public Task DeactivateAsync()
    {
        _detached = true;
        return EndAllAsync();
    }

    public async Task EndAllAsync()
    {
        if (ActiveCall is { IsActive: true })
            await HangupAsync(PhoneLocalEnd.YouHungUp);
    }

    /// Synchronously marks this controller purged, wipes API key, call history, and phone setup
    /// from memory and disk so no in-flight hangup/poll/delivery can re-persist deleted data,
    /// then sends a best-effort hangup for any active call using the captured key.
    public async Task PurgeAndEndAsync(CancellationToken ct = default)
    {
        _purged = true;
        var active = ActiveCall;
        var apiKey = _keys.ReadKey(_accountId);

        ActiveCall = null;
        _history.Clear();
        _pendingOwnerLines.Clear();
        _localAnswers.Clear();
        _setup = new PhoneSetup();

        _keys.DeleteKey(_accountId);
        _historyStore.Clear(_accountId);
        _setupStore?.Set(SetupStorageKey, null);
        Changed?.Invoke();

        if (active is { IsActive: true }
            && !string.IsNullOrWhiteSpace(apiKey)
            && !string.IsNullOrWhiteSpace(active.CallControlId))
        {
            try { await _api.HangupAsync(apiKey, active.CallControlId, ct); }
            catch (Exception) { /* best-effort remote hangup on sign-out */ }
        }
    }

    private PhoneCallRecord FinalizeCall(PhoneCallRecord call, PhoneOutcome outcome, PhoneLocalEnd localEnd, string? error = null)
    {
        var shouldDeliver = call.ResultDelivery != PhoneResultDeliveryState.Skipped && _setup.SendResultsToChat
            && !string.IsNullOrWhiteSpace(call.ChatProfile)
            && !string.IsNullOrWhiteSpace(call.ChatSessionId);

        var finalized = call with
        {
            State = PhoneCallState.Ended,
            EndedAt = call.EndedAt ?? _clock(),
            DetailsDeadline = call.Summary == null && (call.ConversationId != null || call.AnsweredAt != null)
                ? _clock().AddSeconds(10) : null,
            Outcome = outcome,
            LocalEnd = localEnd,
            PendingQuestion = null,
            Error = error,
            WatchIssue = null,
            ResultDelivery = shouldDeliver ? PhoneResultDeliveryState.Pending : PhoneResultDeliveryState.Skipped,
        };

        if (_purged)
        {
            _history.Clear();
            _pendingOwnerLines.Clear();
            _localAnswers.Clear();
            return finalized;
        }

        _history.RemoveAll(c => c.Id == finalized.Id);
        _history.Insert(0, finalized);
        if (_history.Count > PhoneLimits.MaxHistoryCalls)
            _history.RemoveRange(PhoneLimits.MaxHistoryCalls, _history.Count - PhoneLimits.MaxHistoryCalls);
        ActiveCall = finalized;
        Persist();
        _pendingOwnerLines.Clear();
        _localAnswers.Clear();
        Changed?.Invoke();
        return finalized;
    }

    private string SetupStorageKey => "phone.setup." + _accountId;

    private void LoadSetup()
    {
        if (_setupStore?.Get(SetupStorageKey) is { Length: > 0 } raw && J.Parse(raw) is { } node)
            _setup = PhoneSetup.FromJson(node);
    }
}
