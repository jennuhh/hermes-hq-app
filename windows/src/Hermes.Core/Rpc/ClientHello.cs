using System.Text.Json.Nodes;

namespace Hermes.Core.Rpc;

/// [v1.0.2] Parsed `ClientCapabilitiesResult` (including `client_activity_connection`, `project_sessions_paging`,
/// `device_bridge`, `device_bridge_profiles`, and `device_bridge_connections`).
public sealed record ClientCapabilitiesSummary(
    IReadOnlyList<string> ServerRequests,
    bool DeclinesNotShown,
    bool CanonicalClarifyBatch,
    bool ClientActivity,
    bool ProjectSessionsPaging,
    bool DeviceBridge,
    bool ClientActivityConnection = false,
    bool DeviceBridgeProfiles = false,
    bool DeviceBridgeConnections = false)
{
    public static readonly ClientCapabilitiesSummary Empty = new([], false, false, false, false, false, false, false, false);

    public static ClientCapabilitiesSummary Parse(JsonNode? json)
    {
        if (json is not JsonObject) return Empty;
        var reqs = (json.Arr("server_requests") ?? []).Select(J.AsString).OfType<string>().ToList();
        return new ClientCapabilitiesSummary(
            reqs,
            json.Bool("declines_not_shown") == true,
            json.Bool("canonical_clarify_batch") == true,
            json.Bool("client_activity") == true,
            json.Bool("project_sessions_paging") == true,
            json.Bool("device_bridge") == true,
            json.Bool("client_activity_connection") == true,
            json.Bool("device_bridge_profiles") == true,
            json.Bool("device_bridge_connections") == true);
    }
}

/// [v1.0.2] Parsed `SkinPayload` (including host-scoped multiplexed `profile`).
public sealed record GatewaySkinPayload(
    string Name,
    string? DisplayName,
    string? Profile,
    IReadOnlyDictionary<string, string> Colors,
    JsonObject Raw)
{
    public bool IsStock
    {
        get
        {
            var lower = Name.Trim().ToLowerInvariant();
            return lower.Length == 0 || lower is "default" or "stock";
        }
    }

    public static GatewaySkinPayload? Parse(JsonNode? json, string? fallbackProfile = null)
    {
        if (json is not JsonObject obj) return null;
        var name = obj.Text("name") ?? "";
        var displayName = obj.Text("display_name");
        var profile = obj.Text("profile") ?? fallbackProfile;
        var colors = new Dictionary<string, string>(StringComparer.Ordinal);
        if (obj.Obj("colors") is { } cObj)
        {
            foreach (var (k, v) in cObj)
                if (J.AsString(v)?.Trim() is { Length: > 0 } hex) colors[k] = hex;
        }
        return new GatewaySkinPayload(name, displayName, profile, colors, (JsonObject)obj.DeepClone());
    }
}

/// [v1.0.2] Tracks per-profile skins across host-scoped multiplexed `gateway.ready` (`skin_profile`, `profile_skins`)
/// and live `skin` events (`SkinPayload.profile`). Sibling profiles omitted from `profile_skins` on reconnect have
/// reverted to stock and are evicted.
public sealed class ProfileSkinRegistry
{
    private readonly object _gate = new();
    private string? _skinProfile;
    private string? _skinEtag;
    private Dictionary<string, GatewaySkinPayload> _skinsByProfile = new(StringComparer.Ordinal);

    public string? SkinProfile { get { lock (_gate) return _skinProfile; } }
    public string? SkinEtag { get { lock (_gate) return _skinEtag; } }

    public GatewaySkinPayload? SkinForProfile(string profile)
    {
        lock (_gate) return _skinsByProfile.TryGetValue(profile, out var s) ? s : null;
    }

    public IReadOnlyDictionary<string, GatewaySkinPayload> Snapshot()
    {
        lock (_gate) return new Dictionary<string, GatewaySkinPayload>(_skinsByProfile, StringComparer.Ordinal);
    }

    public void ReconcileReady(JsonNode? payload)
    {
        if (payload is not JsonObject) return;
        lock (_gate)
        {
            if (payload.Text("skin_etag") is { } etag) _skinEtag = etag;
            if (payload.Text("skin_profile") is { } sp) _skinProfile = sp;
            var activeProfile = payload.Text("skin_profile") ?? _skinProfile ?? "default";

            if (payload.Obj("profile_skins") is { } siblingObj)
            {
                var next = new Dictionary<string, GatewaySkinPayload>(StringComparer.Ordinal);
                foreach (var (profile, rawSkin) in siblingObj)
                {
                    if (GatewaySkinPayload.Parse(rawSkin, profile) is { IsStock: false } parsed)
                        next[profile] = parsed;
                }
                if (GatewaySkinPayload.Parse(payload.Get("skin"), activeProfile) is { IsStock: false } mainSkin)
                    next[mainSkin.Profile ?? activeProfile] = mainSkin;
                _skinsByProfile = next;
                return;
            }

            if (GatewaySkinPayload.Parse(payload.Get("skin"), activeProfile) is { } single)
            {
                var key = single.Profile ?? activeProfile;
                if (single.IsStock) _skinsByProfile.Remove(key);
                else _skinsByProfile[key] = single;
            }
        }
    }

    public void ApplySkinEvent(JsonNode? payload, string? defaultProfile = null)
    {
        lock (_gate)
        {
            var fallback = defaultProfile ?? _skinProfile ?? "default";
            if (GatewaySkinPayload.Parse(payload, fallback) is not { } parsed) return;
            var key = parsed.Profile ?? fallback;
            if (parsed.IsStock) _skinsByProfile.Remove(key);
            else _skinsByProfile[key] = parsed;
        }
    }
}

/// One session's batched replay slice inside `SessionResumedResult.per_session_replay`.
public sealed record SessionReplayWindow(
    string SessionId,
    IReadOnlyList<JsonNode> Events,
    long LatestSeq,
    long LastSequence,
    string Epoch,
    string ReplayEpoch,
    bool Truncated,
    bool SnapshotRequired,
    string? Error = null)
{
    public static SessionReplayWindow? Parse(JsonNode? json)
    {
        if (json is not JsonObject || json.Text("session_id") is not { } sid) return null;
        var events = (json.Arr("events") ?? []).OfType<JsonNode>().ToList();
        var latest = json.Int("latest_seq") ?? 0;
        var epoch = json.Str("epoch") ?? json.Str("replay_epoch") ?? "";
        return new SessionReplayWindow(
            sid,
            events,
            latest,
            json.Int("last_sequence") ?? latest,
            epoch,
            json.Str("replay_epoch") ?? epoch,
            json.Bool("truncated") == true,
            json.Bool("snapshot_required") == true,
            json.Text("error"));
    }
}

/// Parsed `SessionResumedResult` answered by `client.hello`.
public sealed record ClientHelloResult(
    ClientCapabilitiesSummary Capabilities,
    string? SkinEtag,
    IReadOnlyList<SessionReplayWindow> PerSessionReplay,
    IReadOnlyList<JsonNode> OpenRequests)
{
    public static ClientHelloResult? Parse(JsonNode? json)
    {
        if (json is not JsonObject o || o.Get("capabilities_result") == null) return null;
        var caps = ClientCapabilitiesSummary.Parse(o.Get("capabilities_result"));
        var replay = (o.Arr("per_session_replay") ?? []).Select(SessionReplayWindow.Parse).OfType<SessionReplayWindow>().ToList();
        var open = (o.Arr("open_requests") ?? []).OfType<JsonNode>().ToList();
        return new ClientHelloResult(caps, o.Text("skin_etag"), replay, open);
    }
}

/// [v1.0.0] Single-round-trip reconnect handshake (`client.hello` / `resumed_handshake`).
public static class ClientHelloWire
{
    public static JsonObject BuildParams(
        bool serverRequests,
        ClientIdentity? client = null,
        JsonObject? device = null,
        string? replayEpoch = null,
        IReadOnlyDictionary<string, long>? watermarks = null,
        IReadOnlyDictionary<string, string>? sessionEpochs = null,
        IReadOnlyDictionary<string, string>? sessionProfiles = null)
    {
        var caps = new JsonObject
        {
            ["server_requests"] = serverRequests,
            ["client"] = (client ?? ClientIdentity.Current()).ToJson(),
        };
        if (device != null) caps["device"] = device.DeepClone();

        var wm = new JsonObject();
        if (watermarks != null)
            foreach (var (sid, seq) in watermarks) wm[sid] = seq;

        var ep = new JsonObject();
        if (sessionEpochs != null)
            foreach (var (sid, val) in sessionEpochs)
                if (!string.IsNullOrEmpty(val)) ep[sid] = val;

        var pr = new JsonObject();
        if (sessionProfiles != null)
            foreach (var (sid, val) in sessionProfiles)
                if (!string.IsNullOrEmpty(val)) pr[sid] = val;

        var payload = new JsonObject
        {
            ["capabilities"] = caps,
            ["watermarks"] = wm,
            ["session_epochs"] = ep,
            ["session_profiles"] = pr,
        };
        if (!string.IsNullOrEmpty(replayEpoch)) payload["replay_epoch"] = replayEpoch;
        return payload;
    }
}
