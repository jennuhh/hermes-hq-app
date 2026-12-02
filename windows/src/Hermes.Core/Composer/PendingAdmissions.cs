using System.Text.Json.Nodes;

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

    /// Hide `display_kind == "hidden"` and `terminal` rows from visible queue cards while preserving `Automation` and `Client`.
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
