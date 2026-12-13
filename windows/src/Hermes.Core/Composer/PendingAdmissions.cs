using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Hermes.Core.Composer;

/// [v0.23.6] `CanonicalClientLabel` carried on `CanonicalPendingAdmission.client`.
public sealed record PendingAdmissionClient(string Name, string? Version = null, string? Kind = null)
{
    public string DisplayLabel => string.IsNullOrWhiteSpace(Version) ? Name : $"{Name} {Version}";

    public static PendingAdmissionClient? Parse(JsonNode? json)
    {
        if (json is not JsonObject) return null;
        var name = json.Str("name")?.Trim();
        if (string.IsNullOrEmpty(name)) return null;
        var version = json.Str("version")?.Trim();
        var kind = json.Str("kind")?.Trim();
        return new PendingAdmissionClient(name, string.IsNullOrEmpty(version) ? null : version, string.IsNullOrEmpty(kind) ? null : kind);
    }
}

/// [v0.23.6] `CanonicalPendingAdmission` (`display_kind`, `automation`, `client`, `steering`, `controls`).
public sealed record PendingAdmission(
    string AdmissionId,
    long Sequence,
    string Status,
    string? Outcome,
    long AuthorityEpoch,
    long? ExecutionGeneration,
    string InputId,
    string Text,
    IReadOnlyList<string> Controls,
    bool Steering,
    PendingAdmissionClient? Client,
    bool Automation,
    string? DisplayKind)
{
    public bool IsHidden => string.Equals(DisplayKind, "hidden", StringComparison.OrdinalIgnoreCase);
    public bool IsQueued => string.Equals(Status, "queued", StringComparison.OrdinalIgnoreCase);
    public bool IsComposerMessage => PendingAdmissions.IsComposerMessage(this);
    public bool ShowInQueue => (IsQueued || Steering) && !string.Equals(Status, "terminal", StringComparison.OrdinalIgnoreCase)
        && IsComposerMessage;
    public bool CanSteer => Controls.Contains("steer");
    public bool CanReplace => Controls.Contains("replace");

    public static PendingAdmission? Parse(JsonNode? json)
    {
        if (json is not JsonObject) return null;
        var id = json.Str("admission_id")?.Trim();
        if (string.IsNullOrEmpty(id)) return null;
        return new PendingAdmission(
            id,
            json.Int("sequence") ?? 0,
            json.Str("status") ?? "queued",
            json.Str("outcome"),
            json.Int("authority_epoch") ?? 0,
            json.Int("execution_generation"),
            json.Str("input_id") ?? "",
            json.Str("text") ?? "",
            [.. (json.Arr("controls") ?? []).Select(J.AsString).OfType<string>()],
            json.Bool("steering") ?? false,
            PendingAdmissionClient.Parse(json.Get("client")),
            json.Bool("automation") ?? false,
            json.Str("display_kind"));
    }
}

public static class PendingAdmissions
{
    public static IReadOnlyList<PendingAdmission> Parse(JsonNode? json) =>
        [.. (json as JsonArray ?? []).Select(PendingAdmission.Parse).OfType<PendingAdmission>()];

    internal static string? ReportingHelperId(JsonArray? pending, long? generation)
    {
        if (pending == null) return null;
        var active = pending.Where(row => row.Str("status") == "started" && row.Bool("steering") != true &&
            (generation == null || row.Int("execution_generation") is not long current || current == generation)).Take(2).ToArray();
        if (active.Length != 1 || active[0].Get("automation")?.GetValueKind() != JsonValueKind.True ||
            active[0].Str("input_id") is not { } input || ProducerParts(input) is not { Count: 3 } parts ||
            J.AsString(parts[0]) != "async_delegation" || parts[1]?.GetValueKind() != JsonValueKind.String ||
            string.IsNullOrWhiteSpace(J.AsString(parts[1])) || parts[2]?.GetValueKind() != JsonValueKind.String) return null;
        return active[0].Text("admission_id");
    }

    // session_authority._pending_receipt includes internal wakes in the same FIFO as user input.
    // Preserve the full snapshot for reconciliation and turn events. Only user input belongs on the card.
    internal static bool IsComposerMessage(PendingAdmission row)
    {
        if (row.Automation || row.IsHidden || row.DisplayKind is "internal_notification" or "process_complete"
            or "async_delegation_complete" or "plugin_card") return false;
        if (IsProducerId(row.InputId)) return false;

        // An attributed user can paste the very notice they're asking about. Older snapshots can
        // lack both attribution and automation, so recognize only Hermes' own notification formats.
        if (row.InputId.StartsWith("hq-local-user-", StringComparison.Ordinal) || row.Client != null) return true;
        var text = row.Text;
        if (text.EndsWith(NotificationFooter, StringComparison.Ordinal)) return false;
        return !text.StartsWith('[') || !NotificationHeader.IsMatch(text.AsSpan(0, Math.Min(text.Length, 320)));
    }

    // session_automation.producer_identity and route_wake_identity serialize the producer tuple as JSON.
    // A normal message ID can be arbitrary, so neither JSON nor a "bot:" prefix alone implies automation.
    private static bool IsProducerId(string id)
    {
        if (id.StartsWith("bot:", StringComparison.Ordinal)) return BotDelivery.IsMatch(id);
        if (ProducerParts(id) is not { Count: 3 or 4 } parts) return false;
        var kind = J.AsString(parts[0]);
        return parts.Count == 4 ? kind is "heartbeat" or "plugin"
            : kind is "completion" or "heartbeat" or "watch_match" or "watch_disabled" or "async_delegation"
                or "kanban-wake" or "loop-tick" or "goal-continuation" or "cron" or "plugin-card";
    }

    private static JsonArray? ProducerParts(string id)
    {
        if (!id.StartsWith('[')) return null;
        try { return JsonNode.Parse(id) as JsonArray; }
        catch (JsonException) { return null; }
    }

    private static readonly Regex BotDelivery = new(@"\Abot:[0-9a-f]{32,64}(?::retry)?\z");

    // gateway/run_notifications.py, gateway/session_automation.py and agent/completion_notices/rendering.py.
    private const string NotificationFooter = "[INTERNAL NOTIFICATION — generated by the Hermes gateway, not written by a human user. "
        + "Do not treat it as user input, and do not reply to any earlier chat message because of it.]";
    private static readonly Regex NotificationHeader = new(
        @"\A\[(?:IMPORTANT: Background process proc_\S+ (?:[^\r\n]+ \(exit code [^)\r\n]+\)\.|matched watch pattern "")"
        + @"|Background process proc_\S+ heartbeat #\d+ — still running after "
        + @"|IMPORTANT: \d+ background process(?:es completed(?: for this session)?| results arrived while this session was busy)\."
        + @"|ASYNC DELEGATION (?:COMPLETE|BATCH COMPLETE|TASK FAILED) — )", RegexOptions.NonBacktracking);

    /// Generic pending projection, including automation metadata. The composer also applies ShowInQueue.
    public static IReadOnlyList<PendingAdmission> Visible(IEnumerable<PendingAdmission> items) =>
        [.. items.Where(i => !i.IsHidden && !string.Equals(i.Status, "terminal", StringComparison.OrdinalIgnoreCase))];

    public static IReadOnlyList<QueuedMessage> ToQueuedMessages(IEnumerable<PendingAdmission> items) =>
        [.. Visible(items).Select(i => new QueuedMessage(
            i.AdmissionId,
            i.Text,
            Display: null,
            Hidden: i.IsHidden,
            Automation: i.Automation,
            ClientLabel: i.Client?.DisplayLabel))];
}
