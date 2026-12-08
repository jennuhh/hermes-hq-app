using System.Text.Json.Nodes;

namespace Hermes.Core.Rpc;

/// [v1.0.0] Parsed `ClientCapabilitiesResult` (including `project_sessions_paging` and `device_bridge`).
public sealed record ClientCapabilitiesSummary(
    IReadOnlyList<string> ServerRequests,
    bool DeclinesNotShown,
    bool CanonicalClarifyBatch,
    bool ClientActivity,
    bool ProjectSessionsPaging,
    bool DeviceBridge)
{
    public static readonly ClientCapabilitiesSummary Empty = new([], false, false, false, false, false);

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
            json.Bool("device_bridge") == true);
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
