using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json.Nodes;

namespace Hermes.Core.PhoneCalls;

/// Direct samplehost v2 signaling contract (`App/PhoneCalls/samplehostClient.swift` port).
public interface IsamplehostApi
{
    Task<IReadOnlyList<samplehostNumber>> PhoneNumbersAsync(string apiKey, CancellationToken ct = default);
    Task<IReadOnlyList<samplehostNumber>> AllPhoneNumbersAsync(string apiKey, CancellationToken ct = default);
    Task<IReadOnlyList<samplehostAssistant>> AssistantsAsync(string apiKey, CancellationToken ct = default);
    Task<samplehostAssistant> CreateAssistantAsync(string apiKey, string name, string ownerName, string? voice = null, CancellationToken ct = default);
    Task<samplehostAssistant> CreateDedicatedAssistantAsync(string apiKey, string name, string ownerName, string? voice,
        string requestId, CancellationToken ct = default) => CreateAssistantAsync(apiKey, name, ownerName, voice, ct);
    Task<samplehostAssistantDetail?> AssistantAsync(string apiKey, string assistantId, CancellationToken ct = default);
    Task UpdateTelephonyAsync(string apiKey, string assistantId, bool enabled, CancellationToken ct = default);
    Task MatchRecordingAsync(string apiKey, string assistantId, bool recordCalls, CancellationToken ct = default);
    Task<samplehostDialed> DialAsync(string apiKey, PhoneDialRequest request, CancellationToken ct = default);
    Task<string?> ConversationIdAsync(string apiKey, string callControlId, CancellationToken ct = default);
    Task<IReadOnlyList<samplehostMessage>> MessagesAsync(string apiKey, string conversationId, CancellationToken ct = default);
    Task<samplehostConversationInsight?> ConversationSummaryAsync(string apiKey, string conversationId, CancellationToken ct = default);
    Task DeliverAnswerAsync(string apiKey, string callControlId, string toolCallId, string answer, CancellationToken ct = default);
    Task DeliverAnswerAsync(string apiKey, string callControlId, IReadOnlyList<string> toolCallIds,
        string answer, string commandId, CancellationToken ct = default) =>
        DeliverAnswerAsync(apiKey, callControlId, toolCallIds[0], answer, ct);
    Task SendOwnerMessageAsync(string apiKey, string callControlId, string text, CancellationToken ct = default);
    Task SendOwnerMessageAsync(string apiKey, string callControlId, string text, string commandId, CancellationToken ct = default) =>
        SendOwnerMessageAsync(apiKey, callControlId, text, ct);
    Task HangupAsync(string apiKey, string callControlId, string commandId, CancellationToken ct = default) =>
        HangupAsync(apiKey, callControlId, ct);
    bool SupportsMediaControls => false;
    Task SetMuteAsync(string apiKey, string callControlId, bool muted, CancellationToken ct = default);
    Task SetHoldAsync(string apiKey, string callControlId, bool onHold, CancellationToken ct = default);
    Task HangupAsync(string apiKey, string callControlId, CancellationToken ct = default);
    Task<samplehostCallStatus?> CallStatusAsync(string apiKey, string callControlId, CancellationToken ct = default);
    Task<IReadOnlyList<PhoneCallEvent>> CallEventsAsync(string apiKey, string callLegId, CancellationToken ct = default);
    Task<samplehostBalance?> BalanceAsync(string apiKey, CancellationToken ct = default);
    Task<samplehostCallControlApp?> CallControlAppAsync(string apiKey, string connectionId, CancellationToken ct = default);
    Task<samplehostVoiceProfile?> VoiceProfileAsync(string apiKey, string profileId, CancellationToken ct = default);

    // samplehost setup guidance & provisioning endpoints (default implementations preserve test-double compatibility).
    Task<IReadOnlyList<samplehostCallControlAppSummary>> CallControlAppsAsync(string apiKey, CancellationToken ct = default) =>
        Task.FromResult<IReadOnlyList<samplehostCallControlAppSummary>>([]);

    Task<IReadOnlyList<samplehostVoiceProfile>> VoiceProfilesAsync(string apiKey, CancellationToken ct = default) =>
        Task.FromResult<IReadOnlyList<samplehostVoiceProfile>>([]);

    Task<samplehostVoiceProfile> CreateVoiceProfileAsync(
        string apiKey,
        string name = PhoneLimits.VoiceProfileName,
        string country = "US",
        CancellationToken ct = default) =>
        throw new NotSupportedException("CreateVoiceProfileAsync is not implemented by this IsamplehostApi.");

    Task<string> EnsureVoiceProfileAsync(string apiKey, string country = "US", CancellationToken ct = default) =>
        throw new NotSupportedException("EnsureVoiceProfileAsync is not implemented by this IsamplehostApi.");

    Task<samplehostCallControlAppSummary> CreateCallControlAppAsync(
        string apiKey,
        string outboundProfileId,
        string name = PhoneLimits.VoiceAppName,
        string webhookUrl = PhoneLimits.VoiceWebhookUrl,
        CancellationToken ct = default) =>
        throw new NotSupportedException("CreateCallControlAppAsync is not implemented by this IsamplehostApi.");

    Task<samplehostCallControlApp> UpdateCallControlAppAsync(
        string apiKey,
        string id,
        string name,
        string webhookUrl,
        string outboundProfileId,
        CancellationToken ct = default) =>
        throw new NotSupportedException("UpdateCallControlAppAsync is not implemented by this IsamplehostApi.");

    Task<samplehostNumber> AssignNumberConnectionAsync(
        string apiKey,
        samplehostNumber expected,
        string connectionId,
        CancellationToken ct = default) =>
        throw new NotSupportedException("AssignNumberConnectionAsync is not implemented by this IsamplehostApi.");

    Task<(samplehostCallControlAppSummary App, samplehostNumber? UpdatedNumber)> ProvisionVoiceConnectionAsync(
        string apiKey,
        samplehostNumber? number,
        string webhookUrl = PhoneLimits.VoiceWebhookUrl,
        CancellationToken ct = default) =>
        throw new NotSupportedException("ProvisionVoiceConnectionAsync is not implemented by this IsamplehostApi.");

    Task<(string ConnectionId, string ConnectionName, samplehostNumber? UpdatedNumber)> RepairVoiceConnectionAsync(
        string apiKey,
        string? connectionId,
        samplehostNumber? number,
        string webhookUrl = PhoneLimits.VoiceWebhookUrl,
        CancellationToken ct = default) =>
        throw new NotSupportedException("RepairVoiceConnectionAsync is not implemented by this IsamplehostApi.");

    Task PrepareAssistantForCallAsync(string apiKey, string assistantId, bool recording, CancellationToken ct = default) =>
        MatchRecordingAsync(apiKey, assistantId, recording, ct);

    Task OptimizeAssistantAsync(string apiKey, string assistantId, bool recording, CancellationToken ct = default) =>
        MatchRecordingAsync(apiKey, assistantId, recording, ct);
}

/// Live samplehost v2 REST client. Never follows redirects, enforces `samplehostEndpoint.IsAllowed`, and redacts keys.
public sealed class samplehostApi : IsamplehostApi, IDisposable
{
    private readonly HttpClient _http;
    private readonly Uri _baseUri;
    private readonly bool _ownsClient;

    public samplehostApi(Uri? baseUri = null, bool allowLoopback = false, HttpMessageHandler? handler = null)
    {
        var target = baseUri ?? samplehostEndpoint.Production;
        if (!samplehostEndpoint.IsAllowed(target, allowLoopback))
            throw new samplehostException(samplehostErrorKind.RejectedHost, "Refused to connect samplehost client to a non-samplehost host.");

        _baseUri = new Uri(target.AbsoluteUri.TrimEnd('/') + "/");
        if (handler != null)
        {
            _http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(25) };
            _ownsClient = true;
        }
        else
        {
            _http = new HttpClient(new SocketsHttpHandler
            {
                AllowAutoRedirect = false,
                UseCookies = false,
                ConnectTimeout = TimeSpan.FromSeconds(15),
            })
            { Timeout = TimeSpan.FromSeconds(25) };
            _ownsClient = true;
        }
    }

    public void Dispose()
    {
        if (_ownsClient) _http.Dispose();
    }

    /// True when `raw` is an `https://` URL with a dotted host, as samplehost requires on Call Control `webhook_event_url`.
    public static bool HasValidWebhookUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var trimmed = raw.Trim();
        if (trimmed.Any(char.IsWhiteSpace)) return false;
        return Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)
            && string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)
            && !string.IsNullOrEmpty(uri.Host)
            && uri.Host.Contains('.', StringComparison.Ordinal)
            && !uri.Host.EndsWith('.') && !uri.Host.Contains("..", StringComparison.Ordinal)
            && uri.UserInfo.Length == 0 && uri.Fragment.Length == 0 && uri.Port > 0;
    }

    private static samplehostException Incomplete() =>
        new(samplehostErrorKind.InvalidResponse, "samplehost returned an incomplete response. Refresh and try again.");

    // An incomplete inventory must not be mistaken for an empty account.
    private async Task<IReadOnlyList<JsonNode?>> PagesAsync(string apiKey, string path, CancellationToken ct,
        int size = 250, int maxPages = 100, bool newestOnly = false)
    {
        var items = new List<JsonNode?>();
        for (var page = 1; ; page++)
        {
            var query = $"?page[size]={size}" + (page == 1 ? "" : $"&page[number]={page}");
            var json = await SendJsonAsync(apiKey, HttpMethod.Get, path + query, null, null, ct);
            var data = json.Arr("data") ?? throw Incomplete();
            items.AddRange(data);
            var total = json.Obj("meta").Int("total_pages") ?? 1;
            if (page >= total || (newestOnly && page >= maxPages)) return items;
            if (data.Count == 0 || page >= maxPages) throw Incomplete();
        }
    }

    public async Task<IReadOnlyList<samplehostNumber>> PhoneNumbersAsync(string apiKey, CancellationToken ct = default)
        => (await AllPhoneNumbersAsync(apiKey, ct))
            .Where(n => n.Status == null || string.Equals(n.Status, "active", StringComparison.OrdinalIgnoreCase))
            .ToList();

    public async Task<IReadOnlyList<samplehostNumber>> AllPhoneNumbersAsync(string apiKey, CancellationToken ct = default)
        => ParseNumbers(await PagesAsync(apiKey, "phone_numbers", ct));

    public async Task<IReadOnlyList<samplehostAssistant>> AssistantsAsync(string apiKey, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get, "ai/assistants", null, null, ct);
        var list = new List<samplehostAssistant>();
        foreach (var item in json.Arr("data") ?? throw Incomplete())
        {
            var id = item.Text("id");
            if (id == null) continue;
            list.Add(new samplehostAssistant(id, item.Text("name") ?? "Phone Assistant", item.Text("model"), item.Obj("voice_settings").Text("voice")));
        }
        return list;
    }

    public Task<samplehostAssistant> CreateAssistantAsync(string apiKey, string name, string ownerName, string? voice = null, CancellationToken ct = default)
        => CreateDedicatedAssistantAsync(apiKey, name, ownerName, voice, Guid.NewGuid().ToString(), ct);

    public async Task<samplehostAssistant> CreateDedicatedAssistantAsync(string apiKey, string name, string ownerName, string? voice,
        string requestId, CancellationToken ct = default)
    {
        var body = new JsonObject
        {
            ["name"] = string.IsNullOrWhiteSpace(name) ? PhoneAskOwner.AssistantName : name.Trim(),
            ["instructions"] = PhoneAskOwner.Instructions(ownerName),
            ["greeting"] = PhoneAskOwner.StoredGreeting,
            ["enabled_features"] = new JsonArray("telephony"),
            ["transcription"] = PhoneAskOwner.RecommendedTranscription(),
            ["interruption_settings"] = PhoneAskOwner.RecommendedInterruption(),
            ["telephony_settings"] = PhoneAskOwner.RecommendedTelephony(recording: false),
        };
        if (!string.IsNullOrWhiteSpace(voice))
            body["voice_settings"] = new JsonObject { ["voice"] = voice.Trim() };

        var json = await SendJsonAsync(apiKey, HttpMethod.Post, "ai/assistants", body,
            new Dictionary<string, string> { ["Idempotency-Key"] = requestId }, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        var id = data.Text("id") ?? throw new samplehostException(samplehostErrorKind.InvalidResponse, "samplehost did not return an assistant id.");
        return new samplehostAssistant(id, data.Text("name") ?? name, data.Text("model"), data.Obj("voice_settings").Text("voice"));
    }

    public async Task<samplehostAssistantDetail?> AssistantAsync(string apiKey, string assistantId, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get, $"ai/assistants/{Uri.EscapeDataString(assistantId)}", null, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        if (data?.Text("id") is not { } id || id != assistantId) throw Incomplete();
        var features = (data.Arr("enabled_features") ?? []).Select(J.AsString).OfType<string>().ToList();
        var featureSet = features.ToHashSet(StringComparer.OrdinalIgnoreCase);
        var telephony = data.Obj("telephony_settings");
        var recording = telephony?.Obj("recording_settings")?.Bool("enabled")
            ?? telephony?.Bool("recording_enabled")
            ?? telephony?.Obj("recording")?.Bool("enabled")
            ?? (telephony != null);
        return new samplehostAssistantDetail(
            Id: id,
            Name: data.Text("name") ?? "Phone Assistant",
            Model: data.Text("model"),
            TelephonyEnabled: featureSet.Contains("telephony") && telephony != null,
            RecordingEnabled: recording,
            Voice: data.Obj("voice_settings").Text("voice"),
            TranscriptionModel: data.Obj("transcription").Text("model"),
            InterruptionEnabled: data.Obj("interruption_settings")?.Bool("enable"),
            UserIdleTimeoutSecs: (int?)telephony?.Int("user_idle_timeout_secs"),
            UserIdleReplySecs: (int?)telephony?.Int("user_idle_reply_secs"),
            GreetingDelayMs: (int?)telephony?.Int("greeting_delay_ms"),
            NoiseSuppression: telephony.Text("noise_suppression"),
            Greeting: data.Str("greeting"),
            EnabledFeatures: features,
            TelephonySettingsJson: telephony?.ToJsonString());
    }

    public async Task UpdateTelephonyAsync(string apiKey, string assistantId, bool enabled, CancellationToken ct = default)
    {
        var detail = await AssistantAsync(apiKey, assistantId, ct) ?? throw Incomplete();
        if (detail.TelephonyEnabled == enabled) return;
        var features = new JsonArray();
        foreach (var item in detail.EnabledFeatures ?? [])
            if (!string.Equals(item, "telephony", StringComparison.OrdinalIgnoreCase)) features.Add(item);
        if (enabled) features.Add("telephony");
        await SendJsonAsync(apiKey, HttpMethod.Post, $"ai/assistants/{Uri.EscapeDataString(assistantId)}",
            new JsonObject { ["enabled_features"] = features }, null, ct);
    }

    private static void SetRecording(JsonObject telephony, bool enabled)
    {
        if (telephony["recording_settings"] is JsonObject settings) settings["enabled"] = enabled;
        else telephony["recording_settings"] = new JsonObject { ["enabled"] = enabled };
    }

    public async Task MatchRecordingAsync(string apiKey, string assistantId, bool recordCalls, CancellationToken ct = default)
    {
        var detail = await AssistantAsync(apiKey, assistantId, ct) ?? throw Incomplete();
        if (!detail.TelephonyEnabled || detail.TelephonySettingsJson == null ||
            J.Parse(detail.TelephonySettingsJson) is not JsonObject telephony)
            throw new samplehostException(samplehostErrorKind.HttpError, "Enable telephony on this assistant or choose another one.");
        if (detail.RecordingEnabled == recordCalls) return;
        SetRecording(telephony, recordCalls);
        await SendJsonAsync(apiKey, HttpMethod.Post, $"ai/assistants/{Uri.EscapeDataString(assistantId)}",
            new JsonObject { ["telephony_settings"] = telephony }, null, ct);
        var verified = await AssistantAsync(apiKey, assistantId, ct);
        if (verified?.TelephonyEnabled != true || verified.TelephonySettingsJson == null || verified.RecordingEnabled != recordCalls)
            throw new samplehostException(samplehostErrorKind.InvalidResponse, "samplehost didn’t confirm the recording preference. Check your assistant.");
    }

    // Never change speech, interruption, model or greeting settings just to make a call.
    public Task PrepareAssistantForCallAsync(string apiKey, string assistantId, bool recording, CancellationToken ct = default)
        => MatchRecordingAsync(apiKey, assistantId, recording, ct);

    /// Upgrades an existing assistant with fluid telephony defaults (`deepgram/flux`, `aicoustics` noise suppression,
    /// `greeting_delay_ms: 400`, `interruption_settings`, `user_idle_reply_secs: 5`) while preserving existing
    /// `telephony_settings` keys (such as `default_texml_app_id`).
    public async Task OptimizeAssistantAsync(string apiKey, string assistantId, bool recording, CancellationToken ct = default)
    {
        var detail = await AssistantAsync(apiKey, assistantId, ct)
            ?? throw new samplehostException(samplehostErrorKind.NotFound, "The chosen assistant isn’t on this samplehost account.", 404);
        await ApplyOptimizationAsync(apiKey, detail, assistantId, recording, ct);
    }

    private Task ApplyOptimizationAsync(string apiKey, samplehostAssistantDetail detail, string assistantId, bool recording, CancellationToken ct)
    {
        var features = new List<string>(detail.EnabledFeatures ?? []);
        if (!features.Contains("telephony", StringComparer.OrdinalIgnoreCase)) features.Add("telephony");
        var featuresArr = new JsonArray();
        foreach (var f in features) featuresArr.Add(f);

        var telephony = (detail.TelephonySettingsJson is { Length: > 0 } raw ? J.Parse(raw) as JsonObject : null) ?? new JsonObject();
        telephony["noise_suppression"] = "aicoustics";
        telephony["greeting_delay_ms"] = 400;
        telephony["time_limit_secs"] = PhoneLimits.MaxCallSeconds;
        telephony["user_idle_timeout_secs"] = 180;
        telephony["user_idle_reply_secs"] = 5;
        SetRecording(telephony, recording);

        var body = new JsonObject
        {
            ["enabled_features"] = featuresArr,
            ["transcription"] = PhoneAskOwner.RecommendedTranscription(),
            ["interruption_settings"] = PhoneAskOwner.RecommendedInterruption(),
            ["telephony_settings"] = telephony,
        };
        return SendJsonAsync(apiKey, HttpMethod.Post, $"ai/assistants/{Uri.EscapeDataString(assistantId)}", body, null, ct);
    }

    public async Task<samplehostDialed> DialAsync(string apiKey, PhoneDialRequest request, CancellationToken ct = default)
    {
        var voicemail = request.Voicemail == PhoneVoicemailChoice.LeaveMessage
            ? "On voicemail, leave a concise message after the beep. Use only facts provided and then hang up."
            : "On voicemail, use the hangup tool immediately without leaving a message.";
        var target = string.IsNullOrWhiteSpace(request.TargetName) ? "" : $"\nRecipient: {request.TargetName.Trim()}";
        var body = new JsonObject
        {
            ["to"] = request.To,
            ["from"] = request.From,
            ["connection_id"] = request.ConnectionId,
            ["timeout_secs"] = PhoneLimits.RingTimeoutSeconds,
            ["time_limit_secs"] = PhoneLimits.MaxCallSeconds,
            ["command_id"] = request.IdempotencyKey,
            ["answering_machine_detection"] = "premium",
            ["assistant"] = new JsonObject
            {
                ["id"] = request.AssistantId,
                ["greeting"] = request.OpeningLine,
                ["instructions"] = PhoneAskOwner.Instructions(request.OwnerName, request.CallingOwner)
                    + $"{target}\nGoal: {request.Goal.Trim()}\n{voicemail}",
                ["tools"] = PhoneAskOwner.Tools(),
            },
        };
        var headers = new Dictionary<string, string> { ["Idempotency-Key"] = request.IdempotencyKey };
        var json = await SendJsonAsync(apiKey, HttpMethod.Post, "calls", body, headers, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        var controlId = data.Text("call_control_id") ?? throw new samplehostException(samplehostErrorKind.InvalidResponse, "samplehost did not return a call_control_id.");
        var legId = data.Text("call_leg_id") ?? "";
        return new samplehostDialed(controlId, legId, data.Text("call_session_id"));
    }

    public async Task<string?> ConversationIdAsync(string apiKey, string callControlId, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get,
            $"ai/conversations?metadata-%3Ecall_control_id=eq.{Uri.EscapeDataString(callControlId)}&limit=1", null, null, ct);
        var match = (json.Arr("data") ?? throw Incomplete()).FirstOrDefault();
        if (match?.Obj("metadata").Text("call_control_id") is { } control && control != callControlId) throw Incomplete();
        return match?.Text("id");
    }

    public async Task<IReadOnlyList<samplehostMessage>> MessagesAsync(string apiKey, string conversationId, CancellationToken ct = default)
    {
        var items = await PagesAsync(apiKey, $"ai/conversations/{Uri.EscapeDataString(conversationId)}/messages", ct,
            size: 100, maxPages: 5, newestOnly: true);
        var list = new List<samplehostMessage>();
        var idx = 0;
        foreach (var item in items)
        {
            var id = item.Text("id") ?? $"msg-{items.Count - idx++}";
            var role = item.Text("role") ?? "assistant";
            var text = item.Str("text") ?? item.Str("content") ?? "";
            var createdAt = PhoneCallEvent.ParseTimestamp(item.Str("created_at"));
            var toolCalls = new List<samplehostToolCall>();
            foreach (var tc in item.Arr("tool_calls") ?? [])
            {
                var tcId = tc.Text("id") ?? "";
                var fn = tc.Obj("function");
                var name = fn.Text("name") ?? tc.Text("name") ?? "";
                var args = fn.Str("arguments") ?? tc.Str("arguments") ?? "{}";
                if (name.Length > 0) toolCalls.Add(new samplehostToolCall(tcId, name, args));
            }
            list.Add(new samplehostMessage(id, role, text, createdAt, toolCalls, item.Text("tool_call_id")));
        }
        // samplehost returns newest first. Stable ordering also handles equal timestamps.
        list.Reverse();
        return list.OrderBy(m => m.CreatedAt).ToList();
    }

    public async Task<samplehostConversationInsight?> ConversationSummaryAsync(string apiKey, string conversationId, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get,
            $"ai/conversations/{Uri.EscapeDataString(conversationId)}/conversations-insights", null, null, ct);
        foreach (var row in json.Arr("data") ?? [])
        {
            if (row.Text("status") is { } status && !status.Equals("completed", StringComparison.OrdinalIgnoreCase)) continue;
            var summary = row.Arr("conversation_insights")?.Select(i => i.Text("result")).FirstOrDefault(s => !string.IsNullOrWhiteSpace(s))
                ?? row.Text("result") ?? row.Text("summary");
            if (!string.IsNullOrWhiteSpace(summary))
                return new samplehostConversationInsight(PhoneMessages.Redact(summary, apiKey), PhoneCallEvent.ParseTimestamp(row.Str("created_at")));
        }
        return json.Obj("data").Text("summary") is { } value ? new samplehostConversationInsight(PhoneMessages.Redact(value, apiKey)) : null;
    }

    public Task DeliverAnswerAsync(string apiKey, string callControlId, string toolCallId, string answer, CancellationToken ct = default)
        => DeliverAnswerAsync(apiKey, callControlId, [toolCallId], answer, Guid.NewGuid().ToString(), ct);

    public Task DeliverAnswerAsync(string apiKey, string callControlId, IReadOnlyList<string> toolCallIds,
        string answer, string commandId, CancellationToken ct = default)
    {
        var messages = new JsonArray();
        foreach (var id in toolCallIds.Distinct(StringComparer.Ordinal))
        {
            messages.Add(new JsonObject
            {
                ["role"] = "tool",
                ["tool_call_id"] = id,
                ["content"] = $"{PhoneAskOwner.AnswerPrefix} (ref {id}): {answer.Trim()}",
            });
        }
        messages.Add(new JsonObject
        {
            ["role"] = "system",
            ["content"] = $"{PhoneAskOwner.AnswerPrefix}: {answer.Trim()}. Tell the person now, then continue.",
        });
        return AddMessagesAsync(apiKey, callControlId, messages, commandId, ct);
    }

    public Task SendOwnerMessageAsync(string apiKey, string callControlId, string text, CancellationToken ct = default)
        => SendOwnerMessageAsync(apiKey, callControlId, text, Guid.NewGuid().ToString(), ct);

    public Task SendOwnerMessageAsync(string apiKey, string callControlId, string text, string commandId, CancellationToken ct = default)
        => AddMessagesAsync(apiKey, callControlId, new JsonArray(new JsonObject
        {
            ["role"] = "system", ["content"] = PhoneAskOwner.OwnerMessagePrefix + text.Trim(),
        }), commandId, ct);

    private Task AddMessagesAsync(string apiKey, string callControlId, JsonArray messages, string commandId, CancellationToken ct)
        => SendJsonAsync(apiKey, HttpMethod.Post, $"calls/{Uri.EscapeDataString(callControlId)}/actions/ai_assistant_add_messages",
            new JsonObject { ["messages"] = messages, ["trigger_response"] = true, ["command_id"] = commandId }, null, ct);

    // Conference media controls do not apply to a direct assistant call.
    public Task SetMuteAsync(string apiKey, string callControlId, bool muted, CancellationToken ct = default)
        => throw new NotSupportedException("Mute is unavailable on a direct assistant call.");

    public Task SetHoldAsync(string apiKey, string callControlId, bool onHold, CancellationToken ct = default)
        => throw new NotSupportedException("Hold is unavailable on a direct assistant call.");

    public Task HangupAsync(string apiKey, string callControlId, CancellationToken ct = default)
        => HangupAsync(apiKey, callControlId, Guid.NewGuid().ToString(), ct);

    public async Task HangupAsync(string apiKey, string callControlId, string commandId, CancellationToken ct = default)
    {
        try
        {
            await SendJsonAsync(apiKey, HttpMethod.Post, $"calls/{Uri.EscapeDataString(callControlId)}/actions/hangup",
                new JsonObject { ["command_id"] = commandId }, null, ct);
        }
        catch (samplehostException ex) when (ex.Kind == samplehostErrorKind.CallEnded) { }
    }

    public async Task<samplehostCallStatus?> CallStatusAsync(string apiKey, string callControlId, CancellationToken ct = default)
    {
        JsonNode? json;
        try
        {
            json = await SendJsonAsync(apiKey, HttpMethod.Get, $"calls/{Uri.EscapeDataString(callControlId)}", null, null, ct);
        }
        catch (samplehostException ex) when (ex.IsNotFound)
        {
            // H6: HTTP 404 (empty or JSON error body) means samplehost no longer knows the call (ended).
            return null;
        }
        var data = json.Obj("data") ?? json as JsonObject;
        if (data == null || data.Text("call_control_id") is { } other && other != callControlId) throw Incomplete();
        var endedAt = PhoneCallEvent.ParseTimestamp(data.Str("ended_at") ?? data.Str("end_time"));
        var alive = data.Bool("is_alive") ?? (endedAt != null || data.Int("call_duration") != null ? false : throw Incomplete());
        return new samplehostCallStatus(
            CallControlId: callControlId,
            IsAlive: alive,
            State: data.Text("state") ?? (alive ? "ringing" : "ended"),
            HangupCause: data.Text("hangup_cause"),
            AnsweredAt: PhoneCallEvent.ParseTimestamp(data.Str("answered_at")),
            EndedAt: endedAt);
    }

    public async Task<IReadOnlyList<PhoneCallEvent>> CallEventsAsync(string apiKey, string callLegId, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get,
            $"call_events?filter[leg_id]={Uri.EscapeDataString(callLegId)}&filter[type]=webhook&page[size]=50", null, null, ct);
        var list = new List<PhoneCallEvent>();
        foreach (var item in json.Arr("data") ?? [])
        {
            var type = item.Text("name") ?? item.Text("event_type") ?? item.Obj("payload").Text("event_type") ?? "";
            if (type.Length == 0) continue;
            var meta = item.Obj("payload").Obj("payload") ?? item.Obj("payload") ?? item.Obj("metadata");
            list.Add(new PhoneCallEvent(
                Type: type,
                At: PhoneCallEvent.ParseTimestamp(item.Str("event_timestamp") ?? item.Str("occurred_at")),
                HangupCause: meta.Text("hangup_cause") ?? item.Text("hangup_cause"),
                SipCode: meta.Text("sip_hangup_cause") ?? meta.Text("sip_code"),
                MachineResult: meta.Text("result") ?? meta.Text("machine_detection_result"),
                Summary: meta.Text("summary")));
        }
        return list;
    }

    public async Task<samplehostBalance?> BalanceAsync(string apiKey, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get, "balance", null, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        if (data?.Num("balance") is not { } num) return null;
        return new samplehostBalance((decimal)num, data.Text("currency") ?? "USD");
    }

    public async Task<IReadOnlyList<samplehostCallControlAppSummary>> CallControlAppsAsync(string apiKey, CancellationToken ct = default)
    {
        var list = new List<samplehostCallControlAppSummary>();
        foreach (var item in await PagesAsync(apiKey, "call_control_applications", ct))
        {
            var id = item.Text("id");
            if (id == null) continue;
            var active = item.Bool("active");
            list.Add(new samplehostCallControlAppSummary(
                Id: id,
                ApplicationName: item.Text("application_name"),
                Active: active,
                WebhookEventUrl: item.Text("webhook_event_url"),
                OutboundVoiceProfileId: item.Obj("outbound").Text("outbound_voice_profile_id")));
        }
        return list;
    }

    public async Task<samplehostCallControlApp?> CallControlAppAsync(string apiKey, string connectionId, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get, $"call_control_applications/{Uri.EscapeDataString(connectionId)}", null, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        if (data?.Text("id") is not { } id || id != connectionId) throw Incomplete();
        var outbound = data.Obj("outbound");
        return new samplehostCallControlApp(
            Id: id,
            Name: data.Text("application_name") ?? "Voice Connection",
            OutboundVoiceProfileId: outbound.Text("outbound_voice_profile_id"),
            Active: data.Bool("active") ?? true,
            WebhookEventUrl: data.Text("webhook_event_url"));
    }

    public async Task<IReadOnlyList<samplehostVoiceProfile>> VoiceProfilesAsync(string apiKey, CancellationToken ct = default)
    {
        var list = new List<samplehostVoiceProfile>();
        foreach (var item in await PagesAsync(apiKey, "outbound_voice_profiles", ct))
        {
            var id = item.Text("id");
            if (id == null) continue;
            var allowed = (item.Arr("whitelisted_destinations") ?? []).Select(J.AsString).OfType<string>().ToList();
            list.Add(new samplehostVoiceProfile(id, item.Text("name") ?? "Voice Profile", allowed, item.Bool("enabled") ?? true));
        }
        return list;
    }

    public async Task<samplehostVoiceProfile?> VoiceProfileAsync(string apiKey, string profileId, CancellationToken ct = default)
    {
        var json = await SendJsonAsync(apiKey, HttpMethod.Get, $"outbound_voice_profiles/{Uri.EscapeDataString(profileId)}", null, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        if (data?.Text("id") is not { } id || id != profileId || data.Bool("enabled") == null) throw Incomplete();
        var allowed = (data.Arr("whitelisted_destinations") ?? []).Select(J.AsString).OfType<string>().ToList();
        return new samplehostVoiceProfile(id, data.Text("name") ?? "Voice Profile", allowed, data.Bool("enabled") ?? true);
    }

    public async Task<samplehostVoiceProfile> CreateVoiceProfileAsync(
        string apiKey,
        string name = PhoneLimits.VoiceProfileName,
        string country = "US",
        CancellationToken ct = default)
    {
        var normalized = string.IsNullOrWhiteSpace(country) ? "US" : country.Trim().ToUpperInvariant();
        var withDestinations = new JsonObject
        {
            ["name"] = string.IsNullOrWhiteSpace(name) ? PhoneLimits.VoiceProfileName : name.Trim(),
            ["traffic_type"] = "conversational",
            ["enabled"] = true,
            ["whitelisted_destinations"] = new JsonArray(normalized),
        };
        var json = await SendJsonAsync(apiKey, HttpMethod.Post, "outbound_voice_profiles", withDestinations, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        var id = data.Text("id") ?? throw new samplehostException(samplehostErrorKind.InvalidResponse, "samplehost did not return an outbound voice profile id.");
        var allowed = (data.Arr("whitelisted_destinations") ?? []).Select(J.AsString).OfType<string>().ToList();
        return new samplehostVoiceProfile(id, data.Text("name") ?? name, allowed, data.Bool("enabled") ?? true);
    }

    public async Task<string> EnsureVoiceProfileAsync(string apiKey, string country = "US", CancellationToken ct = default)
    {
        var target = (country ?? "").Trim().ToUpperInvariant();
        var existing = await VoiceProfilesAsync(apiKey, ct);
        var match = existing.FirstOrDefault(p =>
            !string.IsNullOrWhiteSpace(p.Id)
            && p.Enabled
            && (p.WhitelistedDestinations.Count == 0
                || target.Length == 0
                || p.WhitelistedDestinations.Contains(target, StringComparer.OrdinalIgnoreCase)));
        if (match != null) return match.Id;

        var created = await CreateVoiceProfileAsync(apiKey, PhoneLimits.VoiceProfileName, target.Length == 0 ? "US" : target, ct);
        if (!string.IsNullOrWhiteSpace(created.Id) && created.Enabled) return created.Id;
        throw new samplehostException(samplehostErrorKind.HttpError, "Couldn’t create an outbound voice profile in samplehost.");
    }

    public async Task<samplehostCallControlAppSummary> CreateCallControlAppAsync(
        string apiKey,
        string outboundProfileId,
        string name = PhoneLimits.VoiceAppName,
        string webhookUrl = PhoneLimits.VoiceWebhookUrl,
        CancellationToken ct = default)
    {
        RequireWebhook(webhookUrl);
        var body = new JsonObject
        {
            ["application_name"] = string.IsNullOrWhiteSpace(name) ? PhoneLimits.VoiceAppName : name.Trim(),
            ["active"] = true,
            ["webhook_api_version"] = "2",
            ["webhook_event_url"] = webhookUrl,
            ["outbound"] = new JsonObject { ["outbound_voice_profile_id"] = outboundProfileId },
        };
        var json = await SendJsonAsync(apiKey, HttpMethod.Post, "call_control_applications", body, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        var id = data.Text("id") ?? throw new samplehostException(samplehostErrorKind.InvalidResponse, "samplehost did not return a Call Control application id.");
        return new samplehostCallControlAppSummary(
            Id: id,
            ApplicationName: data.Text("application_name") ?? name,
            Active: data.Bool("active") ?? true,
            WebhookEventUrl: data.Text("webhook_event_url"),
            OutboundVoiceProfileId: data.Obj("outbound").Text("outbound_voice_profile_id"));
    }

    public async Task<samplehostCallControlApp> UpdateCallControlAppAsync(
        string apiKey,
        string id,
        string name,
        string webhookUrl,
        string outboundProfileId,
        CancellationToken ct = default)
    {
        RequireWebhook(webhookUrl);
        var body = new JsonObject
        {
            ["application_name"] = string.IsNullOrWhiteSpace(name) ? PhoneLimits.VoiceAppName : name.Trim(),
            ["active"] = true,
            ["webhook_api_version"] = "2",
            ["webhook_event_url"] = webhookUrl,
            ["outbound"] = new JsonObject { ["outbound_voice_profile_id"] = outboundProfileId },
        };
        var json = await SendJsonAsync(apiKey, HttpMethod.Patch, $"call_control_applications/{Uri.EscapeDataString(id)}", body, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        return new samplehostCallControlApp(
            Id: data.Text("id") ?? throw Incomplete(),
            Name: data.Text("application_name") ?? name,
            OutboundVoiceProfileId: data.Obj("outbound").Text("outbound_voice_profile_id"),
            Active: data.Bool("active") ?? true,
            WebhookEventUrl: data.Text("webhook_event_url"));
    }

    public async Task<samplehostNumber> AssignNumberConnectionAsync(
        string apiKey,
        samplehostNumber expected,
        string connectionId,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(expected.Id) || string.IsNullOrWhiteSpace(connectionId)) throw Incomplete();
        var numberId = expected.Id;
        var path = $"phone_numbers/{Uri.EscapeDataString(numberId)}";
        // Consent to move a number only covers the routing the user saw in the picker.
        var current = await SendJsonAsync(apiKey, HttpMethod.Get, path, null, null, ct);
        var live = current.Obj("data") ?? current as JsonObject;
        var route = live.Text("connection_id");
        if (live.Text("id") != numberId || live.Text("phone_number") != expected.PhoneNumber ||
            live.Text("status") != "active" || (route != expected.ConnectionId && route != connectionId))
            throw new samplehostException(samplehostErrorKind.HttpError,
                "This number or its routing changed in samplehost. Refresh your numbers before linking it.");
        if (route == connectionId) return expected with { ConnectionId = route, ConnectionName = live.Text("connection_name") };

        var body = new JsonObject { ["connection_id"] = connectionId };
        var json = await SendJsonAsync(apiKey, HttpMethod.Patch, path, body, null, ct);
        var data = json.Obj("data") ?? json as JsonObject;
        if (data.Text("id") != numberId || data.Text("connection_id") != connectionId ||
            data.Text("phone_number") is not { } phone || phone != expected.PhoneNumber ||
            data.Text("status") is not (null or "active"))
            throw new samplehostException(samplehostErrorKind.InvalidResponse, "samplehost didn’t confirm the number link. Refresh and check it.");
        return new samplehostNumber(phone, connectionId, data.Text("connection_name"), data.Text("status"), numberId,
            data.Text("country_iso_alpha2"));
    }

    private static void RequireWebhook(string webhookUrl)
    {
        if (!HasValidWebhookUrl(webhookUrl))
            throw new samplehostException(samplehostErrorKind.HttpError, "Enter an HTTPS webhook URL you control, without sign-in details or a fragment.");
    }

    private async Task<samplehostNumber?> LinkAsync(string apiKey, samplehostNumber? number, string connectionId, CancellationToken ct)
    {
        if (number == null || number.ConnectionId == connectionId) return null;
        if (string.IsNullOrWhiteSpace(number.Id) || string.IsNullOrWhiteSpace(connectionId)) throw Incomplete();
        return await AssignNumberConnectionAsync(apiKey, number, connectionId, ct);
    }

    public async Task<(samplehostCallControlAppSummary App, samplehostNumber? UpdatedNumber)> ProvisionVoiceConnectionAsync(
        string apiKey,
        samplehostNumber? number,
        string webhookUrl = PhoneLimits.VoiceWebhookUrl,
        CancellationToken ct = default)
    {
        RequireWebhook(webhookUrl);
        var country = number?.Country ?? "US";
        var profileId = await EnsureVoiceProfileAsync(apiKey, country, ct);
        var app = await CreateCallControlAppAsync(apiKey, profileId, PhoneLimits.VoiceAppName, webhookUrl, ct);
        if (PhoneConnectionResolver.NeedsFix(app) || app.OutboundVoiceProfileId != profileId) throw Incomplete();
        return (app, await LinkAsync(apiKey, number, app.Id, ct));
    }

    /// Repairs an existing voice connection (H15: explicit custom webhook URL overrides stale saved URL; default
    /// placeholder preserves an existing valid `https://` URL, otherwise falls back to `PhoneLimits.VoiceWebhookUrl`).
    public async Task<(string ConnectionId, string ConnectionName, samplehostNumber? UpdatedNumber)> RepairVoiceConnectionAsync(
        string apiKey,
        string? connectionId,
        samplehostNumber? number,
        string webhookUrl = PhoneLimits.VoiceWebhookUrl,
        CancellationToken ct = default)
    {
        RequireWebhook(webhookUrl);
        var country = number?.Country ?? "US";
        samplehostCallControlApp? existing = null;
        if (!string.IsNullOrWhiteSpace(connectionId))
        {
            try { existing = await CallControlAppAsync(apiKey, connectionId!, ct); }
            catch (samplehostException ex) when (ex.IsNotFound) { existing = null; }
        }

        if (existing != null)
        {
            var existingProfileId = existing.OutboundVoiceProfileId ?? "";
            string profileId;
            samplehostVoiceProfile? prof = null;
            if (!string.IsNullOrWhiteSpace(existingProfileId))
            {
                try { prof = await VoiceProfileAsync(apiKey, existingProfileId, ct); }
                catch (samplehostException ex) when (ex.IsNotFound) { prof = null; }
            }
            profileId = prof is { Enabled: true } ? existingProfileId : await EnsureVoiceProfileAsync(apiKey, country, ct);

            var hasCustomWebhook = !string.Equals(webhookUrl, PhoneLimits.VoiceWebhookUrl, StringComparison.Ordinal)
                && HasValidWebhookUrl(webhookUrl);
            string effectiveWebhook;
            if (hasCustomWebhook)
                effectiveWebhook = webhookUrl;
            else if (HasValidWebhookUrl(existing.WebhookEventUrl))
                effectiveWebhook = existing.WebhookEventUrl!;
            else
                effectiveWebhook = webhookUrl;

            var name = string.IsNullOrWhiteSpace(existing.Name) ? PhoneLimits.VoiceAppName : existing.Name;
            var updated = await UpdateCallControlAppAsync(apiKey, existing.Id, name, effectiveWebhook, profileId, ct);
            if (updated.Id != existing.Id || !updated.Active || !HasValidWebhookUrl(updated.WebhookEventUrl)
                || updated.OutboundVoiceProfileId != profileId) throw Incomplete();
            return (existing.Id, name, await LinkAsync(apiKey, number, existing.Id, ct));
        }

        var existingApps = await CallControlAppsAsync(apiKey, ct);
        var usable = existingApps.Where(a => !PhoneConnectionResolver.NeedsFix(a)).ToList();
        var ready = usable.FirstOrDefault(a => a.Id == number?.ConnectionId) ?? (usable.Count == 1 ? usable[0] : null);
        if (ready != null)
            return (ready.Id, ready.ApplicationName ?? ready.Id, await LinkAsync(apiKey, number, ready.Id, ct));
        if (existingApps.Count > 0)
            throw new samplehostException(samplehostErrorKind.HttpError, "Select a Voice API connection in Phone Settings and try again.");

        var provisioned = await ProvisionVoiceConnectionAsync(apiKey, number, webhookUrl, ct);
        return (provisioned.App.Id,
            string.IsNullOrWhiteSpace(provisioned.App.ApplicationName) ? provisioned.App.Id : provisioned.App.ApplicationName!,
            provisioned.UpdatedNumber);
    }

    /// Maps an HTTP error status and samplehost/FastAPI JSON error body into a redacted `samplehostException` (H6).
    public static samplehostException BuildFailure(HttpStatusCode statusCode, string rawBody, string? apiKey)
    {
        var parsed = string.IsNullOrWhiteSpace(rawBody) ? null : J.Parse(rawBody);
        var errors = parsed.Arr("errors");
        if (errors != null && errors.Any(e => string.Equals(e.Text("code") ?? e.Int("code")?.ToString(), "90018", StringComparison.Ordinal)))
            return new samplehostException(samplehostErrorKind.CallEnded, "This call has already ended.", (int)statusCode);

        var detail = ExtractErrorDetail(parsed, apiKey);
        var kind = statusCode switch
        {
            HttpStatusCode.Unauthorized => samplehostErrorKind.Unauthorized,
            HttpStatusCode.Forbidden => samplehostErrorKind.Forbidden,
            HttpStatusCode.NotFound => samplehostErrorKind.NotFound,
            HttpStatusCode.PaymentRequired => samplehostErrorKind.PaymentRequired,
            HttpStatusCode.TooManyRequests => samplehostErrorKind.RateLimited,
            >= HttpStatusCode.InternalServerError => samplehostErrorKind.ServerError,
            _ => samplehostErrorKind.HttpError,
        };
        var message = detail ?? $"samplehost answered {(int)statusCode}.";
        return new samplehostException(kind, PhoneMessages.Redact(message, apiKey), (int)statusCode);
    }

    private async Task<JsonNode?> SendJsonAsync(
        string apiKey,
        HttpMethod method,
        string relativePath,
        JsonObject? body,
        IReadOnlyDictionary<string, string>? extraHeaders,
        CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(apiKey))
            throw new samplehostException(samplehostErrorKind.NoKey, "samplehost API key is missing.");

        if (apiKey.Trim().Any(c => c is < (char)33 or > (char)126))
            throw new samplehostException(samplehostErrorKind.Unauthorized, "Paste just the samplehost API key.");
        var uri = new Uri(_baseUri, relativePath);
        if (!_baseUri.IsBaseOf(uri) || relativePath.Split('?')[0].Split('/').Any(segment => segment is "" or "." or ".."))
            throw new samplehostException(samplehostErrorKind.RejectedHost, "Invalid samplehost request address.");
        using var req = new HttpRequestMessage(method, uri);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey.Trim());
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (extraHeaders != null)
        {
            foreach (var (k, v) in extraHeaders) req.Headers.TryAddWithoutValidation(k, v);
        }
        if (body != null)
            req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");

        HttpResponseMessage resp;
        try
        {
            resp = await _http.SendAsync(req, ct);
        }
        catch (HttpRequestException ex)
        {
            throw new samplehostException(samplehostErrorKind.Network, PhoneMessages.Redact(ex.Message, apiKey), null, ex);
        }

        using (resp)
        {
            var raw = await resp.Content.ReadAsStringAsync(ct);
            if ((int)resp.StatusCode is >= 300 and < 400)
                throw new samplehostException(samplehostErrorKind.RejectedHost, "samplehost returned an unexpected redirect.", (int)resp.StatusCode);

            if (!resp.IsSuccessStatusCode)
                throw BuildFailure(resp.StatusCode, raw, apiKey);

            if (string.IsNullOrWhiteSpace(raw)) return null;
            return J.Parse(raw) ?? throw Incomplete();
        }
    }

    private static string? ExtractErrorDetail(JsonNode? parsed, string? apiKey)
    {
        if (parsed == null) return null;
        var words = new List<string>();
        foreach (var err in parsed.Arr("errors") ?? [])
        {
            var piece = err.Text("detail") ?? err.Text("title");
            if (!string.IsNullOrWhiteSpace(piece)) words.Add(piece!.Trim());
        }
        if (words.Count == 0 && parsed.Text("detail") is { Length: > 0 } strDetail)
            words.Add(strDetail.Trim());
        if (words.Count == 0)
        {
            foreach (var item in parsed.Arr("detail") ?? [])
            {
                var msg = item.Text("msg");
                if (!string.IsNullOrWhiteSpace(msg)) words.Add(msg!.Trim());
            }
        }
        if (words.Count == 0 && parsed.Text("message") is { Length: > 0 } msgField)
            words.Add(msgField.Trim());
        if (words.Count == 0) return null;
        var combined = PhoneMessages.Redact(string.Join(" ", words), apiKey);
        return combined.Length > 300 ? combined[..300] : combined;
    }

    private static IReadOnlyList<samplehostNumber> ParseNumbers(IReadOnlyList<JsonNode?> arr)
    {
        var list = new List<samplehostNumber>();
        foreach (var item in arr)
        {
            var phone = item.Text("phone_number");
            if (phone == null) continue;
            list.Add(new samplehostNumber(
                PhoneNumber: phone,
                ConnectionId: item.Text("connection_id"),
                ConnectionName: item.Text("connection_name"),
                Status: item.Text("status"),
                Id: item.Text("id"),
                CountryIsoAlpha2: item.Text("country_iso_alpha2")));
        }
        return list;
    }
}
