namespace Hermes.Core.PhoneCalls;

/// A failed read must never look like an empty account or an invitation to create a resource.
public sealed record PhoneInventory(
    IReadOnlyList<samplehostNumber> Numbers,
    IReadOnlyList<samplehostCallControlAppSummary> Apps,
    IReadOnlyList<samplehostAssistant> Assistants)
{
    public static async Task<PhoneInventory> ReadAsync(IsamplehostApi api, string key, CancellationToken ct)
    {
        var numbers = await api.PhoneNumbersAsync(key, ct);
        var apps = api.CallControlAppsAsync(key, ct);
        var assistants = api.AssistantsAsync(key, ct);
        await Task.WhenAll(apps, assistants);
        return new PhoneInventory(
            numbers.Where(n => !string.IsNullOrWhiteSpace(n.Id) && PhoneFormatting.IsE164(n.PhoneNumber)
                && (n.Status == null || n.Status.Equals("active", StringComparison.OrdinalIgnoreCase)))
                .DistinctBy(n => n.PhoneNumber).ToArray(),
            (await apps).Where(a => !string.IsNullOrWhiteSpace(a.Id)).DistinctBy(a => a.Id).ToArray(),
            (await assistants).Where(a => !string.IsNullOrWhiteSpace(a.Id)).DistinctBy(a => a.Id).ToArray());
    }

    public bool Matches(PhoneSetup setup) =>
        setup.HasRequiredFields && Numbers.Any(n => n.PhoneNumber == setup.FromNumber && n.ConnectionId == setup.ConnectionId)
        && Apps.Any(a => a.Id == setup.ConnectionId && !PhoneConnectionResolver.NeedsFix(a))
        && Assistants.Any(a => a.Id == setup.AssistantId);

    public PhoneSetup Reconcile(PhoneSetup draft, PhoneSetup saved)
    {
        var number = draft.FromNumber ?? (saved.FromNumber == null && Numbers.Count == 1 ? Numbers[0].PhoneNumber : null);
        var assistant = draft.AssistantId ?? (saved.AssistantId == null && Assistants.Count == 1 ? Assistants[0].Id : null);
        if (!Numbers.Any(n => n.PhoneNumber == number)) number = null;
        if (!Assistants.Any(a => a.Id == assistant)) assistant = null;
        var connection = draft.ConnectionId;
        if (!Apps.Any(a => a.Id == connection))
            connection = PhoneConnectionResolver.PreferredConnection(number ?? "", Numbers, Apps);
        return draft with { FromNumber = number, AssistantId = assistant, ConnectionId = NullIfEmpty(connection) };
    }

    private static string? NullIfEmpty(string? value) => string.IsNullOrWhiteSpace(value) ? null : value;

    public async Task VerifyAsync(IsamplehostApi api, string key, PhoneSetup setup, CancellationToken ct)
    {
        var app = Apps.FirstOrDefault(a => a.Id == setup.ConnectionId);
        if (app == null || PhoneConnectionResolver.NeedsFix(app) || !Assistants.Any(a => a.Id == setup.AssistantId))
            throw new InvalidOperationException("Choose a working Voice API connection and a phone assistant.");
        var profile = api.VoiceProfileAsync(key, app.OutboundVoiceProfileId!, ct);
        var assistant = api.AssistantAsync(key, setup.AssistantId!, ct);
        await Task.WhenAll(profile, assistant);
        if (await profile is not { Enabled: true } p || p.Id != app.OutboundVoiceProfileId)
            throw new InvalidOperationException("The outbound voice profile is unavailable. Enable it in samplehost or choose another connection.");
        if (await assistant is not { TelephonyEnabled: true } a || a.Id != setup.AssistantId)
            throw new InvalidOperationException("Enable telephony for this assistant in samplehost or choose another assistant.");
    }
}

/// One settings dialog. Credentials never enter the draft. Checking a draft is read-only.
/// A stale dialog cannot overwrite a newer setup, including a replacement key or a sign-out.
public sealed class PhoneSettingsSession(PhoneCallController controller, IsamplehostApi api, IPhoneKeyStore keys)
{
    private int _revision = controller.SetupRevision;
    private string _createId = Guid.NewGuid().ToString();
    public PhoneSetup Draft { get; set; } = controller.Setup;
    public PhoneInventory? Inventory { get; private set; }
    public bool Verified { get; private set; }
    public bool? HasStoredKey => keys.TryReadKey(controller.AccountId, out var value) ? !string.IsNullOrWhiteSpace(value) : null;
    public bool Changed => Draft != controller.Setup;
    public bool Ready => Verified && !Changed && !controller.SetupNeedsAttention && Inventory?.Matches(Draft) == true;
    public samplehostNumber? Number => Inventory?.Numbers.FirstOrDefault(n => n.PhoneNumber == Draft.FromNumber);
    public samplehostCallControlAppSummary? App => Inventory?.Apps.FirstOrDefault(a => a.Id == Draft.ConnectionId);
    public samplehostAssistant? Assistant => Inventory?.Assistants.FirstOrDefault(a => a.Id == Draft.AssistantId);
    public bool NeedsLink => Number != null && App != null && Number.ConnectionId != App.Id;
    public bool CanSave => Number != null && Assistant != null && App != null && !PhoneConnectionResolver.NeedsFix(App)
        && (Changed || NeedsLink || controller.SetupNeedsAttention);

    private string SavedKey()
    {
        controller.CheckSetup(_revision);
        if (!keys.TryReadKey(controller.AccountId, out var key))
            throw new InvalidOperationException("Windows couldn’t access Credential Locker. Try again.");
        return key ?? throw new samplehostException(samplehostErrorKind.NoKey, "Connect samplehost first.");
    }

    private void Commit(PhoneSetup setup, string? verifiedKey = null)
    {
        controller.CommitSetup(_revision, setup, verifiedKey);
        _revision = controller.SetupRevision;
        Draft = setup;
        Verified = setup.HasRequiredFields;
    }

    public static string? CleanedKey(string input)
    {
        var key = input.Trim(' ', '\t', '\r', '\n');
        return key.Length > 0 && key.All(c => c >= 33 && c <= 126) ? key : null;
    }

    public Task ConnectAsync(string input, CancellationToken ct = default) =>
        controller.ChangeSetupAsync(_revision, async () =>
        {
            var key = CleanedKey(input) ?? throw new ArgumentException("Paste just the API key, without spaces or the word Bearer.");
            if (HasStoredKey == null) throw new InvalidOperationException("Windows couldn’t access Credential Locker. Try again.");
            var inventory = await PhoneInventory.ReadAsync(api, key, ct);
            var setup = controller.Setup;
            if (inventory.Matches(setup)) await inventory.VerifyAsync(api, key, setup, ct);
            else setup = PhoneCallController.ClearSelection(setup);
            ct.ThrowIfCancellationRequested();
            Commit(setup, key);
            Inventory = inventory;
            Draft = inventory.Reconcile(setup, setup);
            _createId = Guid.NewGuid().ToString();
        });

    public async Task RefreshAsync(CancellationToken ct = default)
    {
        var key = SavedKey();
        var setup = controller.Setup;
        var revision = _revision;
        Verified = false;
        Inventory = null;
        try
        {
            var inventory = await PhoneInventory.ReadAsync(api, key, ct);
            controller.CheckSetup(revision);
            Inventory = inventory;
            Draft = inventory.Reconcile(Draft, setup);
            if (inventory.Matches(setup))
            {
                await inventory.VerifyAsync(api, key, setup, ct);
                controller.CheckSetup(revision);
                Verified = true;
                controller.SetSetupProblem(revision, false);
            }
            else if (setup.HasRequiredFields) controller.SetSetupProblem(revision, true);
        }
        catch (Exception ex) when (ex is InvalidOperationException
            or samplehostException { Kind: samplehostErrorKind.Unauthorized or samplehostErrorKind.Forbidden or samplehostErrorKind.NotFound })
        {
            controller.SetSetupProblem(revision, true);
            throw;
        }
    }

    public void SelectNumber(samplehostNumber number)
    {
        if (Inventory == null) return;
        var id = PhoneConnectionResolver.PreferredConnection(number.PhoneNumber, Inventory.Numbers, Inventory.Apps,
            Draft.ConnectionId ?? "");
        Draft = Draft with { FromNumber = number.PhoneNumber, ConnectionId = id.Length > 0 ? id : null };
    }

    public void SetSharing(bool enabled)
    {
        controller.CheckSetup(_revision);
        controller.SetSharing(enabled);
        _revision = controller.SetupRevision;
        Draft = Draft with { SendResultsToChat = enabled };
    }

    public void Disconnect()
    {
        controller.CheckSetup(_revision);
        controller.RemoveApiKey();
        controller.ClearHistory();
        _revision = controller.SetupRevision;
        Draft = controller.Setup;
        Inventory = null;
        Verified = false;
    }

    public Task SaveAsync(bool confirmLink = false, CancellationToken ct = default) =>
        controller.ChangeSetupAsync(_revision, () => SaveSelectionAsync(confirmLink, ct));

    private async Task SaveSelectionAsync(bool confirmLink, CancellationToken ct)
    {
        if (!CanSave || Inventory == null || Number is not { } number || App is not { } app)
            throw new InvalidOperationException("Choose a phone number, voice connection and assistant first.");
        if (NeedsLink && !confirmLink)
            throw new InvalidOperationException("Confirm the change to incoming call routing before saving.");
        var key = SavedKey();
        var next = Draft with { OwnerName = Draft.OwnerName.Trim() };
        if (next.OwnerName.Length > PhoneLimits.MaxNameChars || next.OwnerName.Any(char.IsControl))
            throw new ArgumentException($"Use a name of up to {PhoneLimits.MaxNameChars} characters on one line.");
        try
        {
            await Inventory.VerifyAsync(api, key, next, ct);
            controller.CheckSetup(_revision);
            if (number.ConnectionId != app.Id)
            {
                var updated = await api.AssignNumberConnectionAsync(key, number, app.Id, ct);
                controller.CheckSetup(_revision);
                if (updated.ConnectionId != app.Id || updated.PhoneNumber != number.PhoneNumber)
                    throw new InvalidOperationException("samplehost didn’t confirm the new number assignment. Refresh and try again.");
                Inventory = Inventory with { Numbers = Inventory.Numbers.Select(n => n.Id == number.Id ? updated : n).ToArray() };
            }
            await api.PrepareAssistantForCallAsync(key, next.AssistantId!, next.RecordCalls, ct);
            Commit(next);
        }
        catch
        {
            if (controller.Setup.HasRequiredFields && (controller.Setup.AssistantId == next.AssistantId
                || controller.Setup.FromNumber == next.FromNumber)) controller.SetSetupProblem(_revision, true);
            throw;
        }
    }

    public Task CreateAssistantAsync(CancellationToken ct = default) =>
        controller.ChangeSetupAsync(_revision, async () =>
        {
            var key = SavedKey();
            if (Inventory == null) throw new InvalidOperationException("Refresh your samplehost account first.");
            var created = await api.CreateDedicatedAssistantAsync(key, PhoneAskOwner.AssistantName, Draft.OwnerName.Trim(),
                Draft.PreferredVoice, _createId, ct);
            controller.CheckSetup(_revision);
            if (string.IsNullOrWhiteSpace(created.Id)) throw new InvalidOperationException("Refresh to check the new assistant.");
            if (!Inventory.Assistants.Any(a => a.Id == created.Id))
                Inventory = Inventory with { Assistants = [.. Inventory.Assistants, created] };
            Draft = Draft with { AssistantId = created.Id };
            if (!controller.Setup.HasRequiredFields && !NeedsLink && CanSave) await SaveSelectionAsync(false, ct);
        });

    public Task ConfigureConnectionAsync(bool repair, string webhook, CancellationToken ct = default) =>
        controller.ChangeSetupAsync(_revision, async () =>
        {
            var key = SavedKey();
            if (Inventory == null || Number is not { } number || (repair ? App == null : Inventory.Apps.Count > 0))
                throw new InvalidOperationException("Refresh and choose the number and voice connection first.");
            var url = string.IsNullOrWhiteSpace(webhook) ? PhoneLimits.VoiceWebhookUrl : webhook.Trim();
            if (!samplehostApi.HasValidWebhookUrl(url)) throw new ArgumentException("Use an HTTPS webhook URL you control.");
            try
            {
                var id = repair
                    ? (await api.RepairVoiceConnectionAsync(key, App!.Id, number, url, ct)).ConnectionId
                    : (await api.ProvisionVoiceConnectionAsync(key, number, url, ct)).App.Id;
                controller.CheckSetup(_revision);
                Draft = Draft with { ConnectionId = id };
            }
            catch
            {
                // The application may exist even if linking timed out. Require a read before any new create.
                Inventory = null;
                Verified = false;
                if (controller.Setup.HasRequiredFields && controller.Setup.FromNumber == number.PhoneNumber)
                    controller.SetSetupProblem(_revision, true);
                throw;
            }
            await RefreshAsync(ct);
        });

    public Task OptimizeAsync(CancellationToken ct = default) =>
        controller.ChangeSetupAsync(_revision, async () =>
        {
            if (Changed || !Ready) throw new InvalidOperationException("Save and verify your call settings first.");
            await api.OptimizeAssistantAsync(SavedKey(), Draft.AssistantId!, Draft.RecordCalls, ct);
            controller.CheckSetup(_revision);
        });

    public async Task<IReadOnlyList<PhoneSetupCheckRow>> CheckAsync(CancellationToken ct = default)
    {
        var setup = Draft;
        var revision = _revision;
        var rows = await PhoneSetupCheck.RunAsync(api, SavedKey(), setup, ct: ct);
        controller.CheckSetup(revision);
        if (setup == controller.Setup && setup.HasRequiredFields)
        {
            var required = rows.Where(r => r.Id is "key" or "from" or "connection" or "profile" or "assistant").ToList();
            if (required.Any(r => r.State == PhoneSetupCheckState.Fail)) controller.SetSetupProblem(revision, true);
            else if (required.Count == 5 && required.All(r => r.State == PhoneSetupCheckState.Pass))
            {
                Verified = true;
                controller.SetSetupProblem(revision, false);
            }
        }
        return rows;
    }
}
