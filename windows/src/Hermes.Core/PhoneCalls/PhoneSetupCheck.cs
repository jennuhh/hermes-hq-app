namespace Hermes.Core.PhoneCalls;

public enum PhoneSetupCheckState
{
    Pass,
    Warn,
    Fail,
    Unknown,
}

public sealed record PhoneSetupCheckRow(
    string Id,
    string Title,
    PhoneSetupCheckState State,
    string Detail,
    string? Fix = null);

/// Raw samplehost read results fed into `PhoneSetupCheck.Evaluate`.
public sealed record PhoneSetupCheckReads
{
    public IReadOnlyList<samplehostNumber>? Numbers { get; init; }
    public samplehostCallControlApp? Connection { get; init; }
    /// True when `GET /v2/call_control_applications/{id}` returned HTTP 404 (TeXML / SIP / missing app, H6).
    public bool ConnectionNotFound { get; init; }
    public samplehostVoiceProfile? VoiceProfile { get; init; }
    public samplehostAssistantDetail? Assistant { get; init; }
    /// True when `GET /v2/ai/assistants/{id}` returned HTTP 404 (H6).
    public bool AssistantNotFound { get; init; }
    public samplehostBalance? Balance { get; init; }
    public string? KeyError { get; init; }
    public bool KeyUnconfirmed { get; init; }
    public bool ProfileNotFound { get; init; }
    public string? DestinationNumber { get; init; }
}

/// samplehost calling diagnostic checklist (`App/PhoneCalls/PhoneSetupCheck.swift` port, H6/H14 hardened).
public static class PhoneSetupCheck
{
    public const decimal MinRecommendedBalance = 1.00m;

    public static IReadOnlyList<PhoneSetupCheckRow> Evaluate(PhoneSetup setup, bool hasKey, PhoneSetupCheckReads reads)
    {
        var rows = new List<PhoneSetupCheckRow>();

        // 1. API Key
        if (!hasKey)
        {
            rows.Add(new("key", "samplehost API Key", PhoneSetupCheckState.Fail, "No samplehost API key saved.", "Paste your samplehost v2 API key in Phone Settings."));
            return rows;
        }
        if (!string.IsNullOrWhiteSpace(reads.KeyError))
        {
            rows.Add(new("key", "samplehost API Key", reads.KeyUnconfirmed ? PhoneSetupCheckState.Unknown : PhoneSetupCheckState.Fail,
                reads.KeyError!, reads.KeyUnconfirmed ? "Try the check again in a moment." : "Review the key and its permissions in samplehost."));
            return rows;
        }
        rows.Add(new("key", "samplehost API Key", PhoneSetupCheckState.Pass, "Connected to samplehost."));

        // 2. From Number (H14: checks status == "active" and connection_id == setup.ConnectionId)
        if (!PhoneFormatting.IsE164(setup.FromNumber))
        {
            rows.Add(new("from", "From Number", PhoneSetupCheckState.Fail, "No outbound phone number selected.", "Choose one of your samplehost numbers."));
        }
        else if (reads.Numbers == null)
        {
            rows.Add(new("from", "From Number", PhoneSetupCheckState.Unknown, "Couldn’t check your From number right now."));
        }
        else if (reads.Numbers.FirstOrDefault(n => string.Equals(n.PhoneNumber, setup.FromNumber, StringComparison.Ordinal)) is not { } matchedNumber)
        {
            rows.Add(new("from", "From Number", PhoneSetupCheckState.Fail, $"{PhoneFormatting.FormatShown(setup.FromNumber)} wasn’t found on this account.", "Pick an active number from your samplehost account."));
        }
        else if (matchedNumber.Status != null && !string.Equals(matchedNumber.Status, "active", StringComparison.OrdinalIgnoreCase))
        {
            rows.Add(new("from", "From Number", PhoneSetupCheckState.Fail,
                $"{PhoneFormatting.FormatShown(setup.FromNumber)} isn’t active ({matchedNumber.Status}).",
                "Wait until samplehost shows it as active, or choose another number."));
        }
        else if (!string.IsNullOrWhiteSpace(setup.ConnectionId)
            && !string.Equals(matchedNumber.ConnectionId, setup.ConnectionId, StringComparison.Ordinal))
        {
            rows.Add(new("from", "From Number", PhoneSetupCheckState.Fail,
                $"{PhoneFormatting.FormatShown(setup.FromNumber)} isn’t on the voice connection you chose.",
                "Confirm the number assignment and choose Save and Link, or change it in the samplehost portal."));
        }
        else
        {
            rows.Add(new("from", "From Number", PhoneSetupCheckState.Pass,
                $"{PhoneFormatting.FormatShown(setup.FromNumber)} is active and on your voice connection."));
        }

        // 3. Voice Connection (Call Control App; H6 404 -> TeXML/SIP fail; H14 invalid/nil webhook -> fail)
        if (string.IsNullOrWhiteSpace(setup.ConnectionId))
        {
            rows.Add(new("connection", "Voice Connection", PhoneSetupCheckState.Fail, "No Voice API (Call Control) application selected.", "Click Create Voice Connection in Phone Settings."));
        }
        else if (reads.ConnectionNotFound)
        {
            rows.Add(new("connection", "Voice Connection", PhoneSetupCheckState.Fail,
                "The voice connection isn’t a Voice API (Call Control) application — TeXML and SIP connections can’t place calls here.",
                "Click Fix Voice Connection or choose a Voice API application in Phone Settings."));
        }
        else if (reads.Connection == null)
        {
            rows.Add(new("connection", "Voice Connection", PhoneSetupCheckState.Unknown, "Couldn’t inspect Call Control application."));
        }
        else if (!reads.Connection.Active)
        {
            rows.Add(new("connection", "Voice Connection", PhoneSetupCheckState.Fail, $"{reads.Connection.Name} is inactive.", "Click Fix Voice Connection or enable the Call Control application in samplehost."));
        }
        else if (!samplehostApi.HasValidWebhookUrl(reads.Connection.WebhookEventUrl))
        {
            rows.Add(new("connection", "Voice Connection", PhoneSetupCheckState.Fail,
                "The voice connection has no valid https:// webhook URL, so samplehost won’t place calls on it.",
                "Click Fix Voice Connection or set an https:// webhook URL in the samplehost portal (Voice › Programmable Voice › Voice API)."));
        }
        else
        {
            rows.Add(new("connection", "Voice Connection", PhoneSetupCheckState.Pass, $"{reads.Connection.Name} is an active Call Control application."));
        }

        // 4. Outbound Voice Profile & Allowed Country
        if (reads.Connection != null && string.IsNullOrWhiteSpace(reads.Connection.OutboundVoiceProfileId))
        {
            rows.Add(new("profile", "Outbound Voice Profile", PhoneSetupCheckState.Fail, "No outbound voice profile attached.", "Click Fix Voice Connection or attach an Outbound Voice Profile to your Call Control app in samplehost."));
        }
        else if (reads.ProfileNotFound)
        {
            rows.Add(new("profile", "Outbound Voice Profile", PhoneSetupCheckState.Fail, "The linked profile is missing.", "Choose another connection or attach a profile in samplehost."));
        }
        else if (reads.VoiceProfile == null)
        {
            rows.Add(new("profile", "Outbound Voice Profile", PhoneSetupCheckState.Unknown, "Couldn’t read outbound voice profile."));
        }
        else if (!reads.VoiceProfile.Enabled)
        {
            rows.Add(new("profile", "Outbound Voice Profile", PhoneSetupCheckState.Fail, $"{reads.VoiceProfile.Name} is disabled.", "Enable the Outbound Voice Profile in samplehost."));
        }
        else
        {
            var specific = !string.IsNullOrWhiteSpace(reads.DestinationNumber);
            var country = specific ? CountryOf(reads.DestinationNumber)
                : reads.Numbers?.FirstOrDefault(n => n.PhoneNumber == setup.FromNumber)?.Country;
            var allowed = reads.VoiceProfile.WhitelistedDestinations;
            var restricted = country != null && allowed.Count > 0 && !allowed.Contains(country, StringComparer.OrdinalIgnoreCase);
            if (specific && restricted)
            {
                rows.Add(new("profile", "Allowed Countries", PhoneSetupCheckState.Fail,
                    $"Calls to {country} aren’t enabled on {reads.VoiceProfile.Name}.",
                    "Review the allowed destinations in samplehost."));
            }
            else
            {
                rows.Add(new("profile", "Outbound Voice Profile", PhoneSetupCheckState.Pass, $"{reads.VoiceProfile.Name} is enabled."));
                if (restricted)
                    rows.Add(new("countries", "Allowed Countries", PhoneSetupCheckState.Warn,
                        $"Calls to your number’s country ({country}) may be restricted. Other destinations can still work.",
                        "Check the destination country before dialing."));
            }
        }

        // 5. AI Assistant Telephony (H6 404 -> fail)
        if (string.IsNullOrWhiteSpace(setup.AssistantId))
        {
            rows.Add(new("assistant", "AI Assistant", PhoneSetupCheckState.Fail, "No AI Assistant selected.", "Pick or create a phone assistant in Phone Settings."));
        }
        else if (reads.AssistantNotFound)
        {
            rows.Add(new("assistant", "AI Assistant", PhoneSetupCheckState.Fail, "The chosen assistant isn’t on this samplehost account.", "Pick or create an AI Assistant in Phone Settings."));
        }
        else if (reads.Assistant == null)
        {
            rows.Add(new("assistant", "AI Assistant", PhoneSetupCheckState.Unknown, "Couldn’t inspect the selected AI Assistant right now."));
        }
        else if (!reads.Assistant.TelephonyEnabled)
        {
            rows.Add(new("assistant", "Assistant Telephony", PhoneSetupCheckState.Fail, $"{reads.Assistant.Name} isn’t configured for phone calls.", "Enable Telephony on this assistant."));
        }
        else
        {
            rows.Add(new("assistant", "Assistant Telephony", PhoneSetupCheckState.Pass, $"{reads.Assistant.Name} ready for calls."));
        }

        // 6. Assistant Model check (GPT-Live / Realtime warning from Mac PhoneSetupCheck)
        if (reads.Assistant?.Model is { Length: > 0 } model)
        {
            var isLiveWarn = model.Contains("realtime", StringComparison.OrdinalIgnoreCase)
                || model.Contains("gpt-live", StringComparison.OrdinalIgnoreCase)
                || model.Contains("gpt-4o-mini-realtime", StringComparison.OrdinalIgnoreCase);
            rows.Add(new("model", "Assistant Model",
                isLiveWarn ? PhoneSetupCheckState.Warn : PhoneSetupCheckState.Pass,
                isLiveWarn ? $"{model} may speak over a question that needs your input." : model,
                isLiveWarn ? "Consider switching to a standard tool-calling model if mid-call questions miss." : null));
        }

        // 7. Recording preference sync
        if (reads.Assistant != null)
        {
            var synced = reads.Assistant.RecordingEnabled == setup.RecordCalls;
            rows.Add(new("recording", "Call Recording Sync",
                synced ? PhoneSetupCheckState.Pass : PhoneSetupCheckState.Warn,
                synced
                    ? (setup.RecordCalls ? "Recording enabled." : "Recording off.")
                    : "The assistant’s recording setting differs. HQ will apply your preference before dialing."));
        }

        // 8. Assistant call quality tuning (H14)
        if (reads.Assistant?.CallQualityIssues is { Count: > 0 } qualityIssues)
        {
            rows.Add(new("voice", "Assistant Call Quality", PhoneSetupCheckState.Warn,
                $"Assistant call settings can be tuned for smoother conversations ({string.Join("; ", qualityIssues)}).",
                "Click Optimize assistant for calls in Phone Settings."));
        }

        // 9. Balance check
        if (reads.Balance == null)
        {
            rows.Add(new("balance", "Account Balance", PhoneSetupCheckState.Unknown, "Couldn’t read account balance."));
        }
        else if (reads.Balance.Amount < MinRecommendedBalance)
        {
            rows.Add(new("balance", "Account Balance", PhoneSetupCheckState.Warn,
                $"Low balance: {reads.Balance.Amount:F2} {reads.Balance.Currency}.",
                "Add credit in the samplehost billing portal so calls don’t drop."));
        }
        else
        {
            rows.Add(new("balance", "Account Balance", PhoneSetupCheckState.Pass,
                $"{reads.Balance.Amount:F2} {reads.Balance.Currency} available."));
        }

        return rows;
    }

    public static async Task<IReadOnlyList<PhoneSetupCheckRow>> RunAsync(
        IsamplehostApi api,
        string? apiKey,
        PhoneSetup setup,
        string? destinationNumber = null,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(apiKey))
            return Evaluate(setup, hasKey: false, new PhoneSetupCheckReads { DestinationNumber = destinationNumber });

        IReadOnlyList<samplehostNumber> numbers;
        try { numbers = await api.AllPhoneNumbersAsync(apiKey, ct); }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            return Evaluate(setup, hasKey: true, new PhoneSetupCheckReads
            {
                KeyError = PhoneMessages.Format(ex, apiKey),
                KeyUnconfirmed = ex is not samplehostException { Kind: samplehostErrorKind.Unauthorized or samplehostErrorKind.Forbidden },
                DestinationNumber = destinationNumber,
            });
        }

        async Task<(T? Value, bool Missing)> Inspect<T>(Func<Task<T?>> fetch) where T : class
        {
            try { return (await fetch(), false); }
            catch (samplehostException ex) when (ex.IsNotFound) { return (null, true); }
            catch (Exception) when (!ct.IsCancellationRequested) { return (null, false); }
        }

        var balance = Inspect(() => api.BalanceAsync(apiKey, ct));
        var assistant = Inspect(() => string.IsNullOrWhiteSpace(setup.AssistantId)
            ? Task.FromResult<samplehostAssistantDetail?>(null) : api.AssistantAsync(apiKey, setup.AssistantId, ct));
        var app = await Inspect(() => string.IsNullOrWhiteSpace(setup.ConnectionId)
            ? Task.FromResult<samplehostCallControlApp?>(null) : api.CallControlAppAsync(apiKey, setup.ConnectionId, ct));
        var profileId = app.Value?.OutboundVoiceProfileId;
        var profile = await Inspect(() => string.IsNullOrWhiteSpace(profileId)
            ? Task.FromResult<samplehostVoiceProfile?>(null) : api.VoiceProfileAsync(apiKey, profileId, ct));
        var detail = await assistant;
        var credit = await balance;
        ct.ThrowIfCancellationRequested();
        return Evaluate(setup, hasKey: true, new PhoneSetupCheckReads
        {
            Numbers = numbers,
            Connection = app.Value,
            ConnectionNotFound = app.Missing,
            VoiceProfile = profile.Value,
            ProfileNotFound = profile.Missing,
            Assistant = detail.Value,
            AssistantNotFound = detail.Missing,
            Balance = credit.Value,
            DestinationNumber = destinationNumber,
        });
    }

    /// Maps an E.164 prefix to its ISO-3166 alpha-2 country code for samplehost whitelist checks.
    public static string? CountryOf(string? e164)
    {
        if (!PhoneFormatting.IsE164(e164)) return null;
        var s = e164!.Trim();
        if (s.StartsWith("+1", StringComparison.Ordinal)) return "US";
        if (s.StartsWith("+44", StringComparison.Ordinal)) return "GB";
        if (s.StartsWith("+61", StringComparison.Ordinal)) return "AU";
        if (s.StartsWith("+49", StringComparison.Ordinal)) return "DE";
        if (s.StartsWith("+33", StringComparison.Ordinal)) return "FR";
        if (s.StartsWith("+81", StringComparison.Ordinal)) return "JP";
        if (s.StartsWith("+34", StringComparison.Ordinal)) return "ES";
        if (s.StartsWith("+39", StringComparison.Ordinal)) return "IT";
        if (s.StartsWith("+31", StringComparison.Ordinal)) return "NL";
        if (s.StartsWith("+46", StringComparison.Ordinal)) return "SE";
        if (s.StartsWith("+41", StringComparison.Ordinal)) return "CH";
        if (s.StartsWith("+52", StringComparison.Ordinal)) return "MX";
        if (s.StartsWith("+55", StringComparison.Ordinal)) return "BR";
        if (s.StartsWith("+91", StringComparison.Ordinal)) return "IN";
        return null;
    }
}
