using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using Hermes.Core.Bots;
using Hermes.Core.Net;
using Hermes.Core.Sessions;

namespace Hermes.Core.Chat;

/// [authority] Branching a chat on a gateway-hosted Hermes's session authority (HermesKit/Chat/BranchMutation.swift):
/// the owner blocks legacy `session.branch` and `session.branch_stored` (-32601 unknown_method). Branches travel as
/// revision- and generation-fenced `session.mutate {operation: "branch", payload: {[through_message_id, title]}}`.
public static class BranchMutation
{
    private sealed record PendingIdentity(string RequestId, long Revision, long Generation);

    private static readonly ConcurrentDictionary<string, PendingIdentity> Pending = new();

    /// Clear any cached pending branch identity (tests).
    public static void ResetPending() => Pending.Clear();

    /// JSON-RPC refusal that the backend does not serve the legacy branch verb.
    public static bool IsMissingMethod(GatewayException e) =>
        e.RpcCode == -32601
        || e.Message.Contains("method not found", StringComparison.OrdinalIgnoreCase)
        || e.Message.Contains("unknown method", StringComparison.OrdinalIgnoreCase);

    private static bool IsFenceRefusal(GatewayException e)
    {
        var reason = J.Parse(e.Body ?? "").Str("reason") ?? e.Message;
        return reason is "revision_conflict" or "stale_generation";
    }

    private static bool IsDeliveryUnconfirmed(GatewayException e) =>
        e.Code == "timeout" || e.IsConnectionLost;

    /// Branches `sessionId` using an open chat's `HermesClient`.
    public static Task<ChatBranchResult> SendAsync(HermesClient client, string sessionId, string? profile,
        long? throughMessageId = null, string? title = null, TimeSpan? timeout = null, CancellationToken ct = default) =>
        SendCoreAsync(
            client.AccountId,
            (method, p, t, c) => client.Rpc.RequestAsync(method, p, t, c),
            async (ownerId, prof, c) =>
            {
                try
                {
                    var query = prof is { Length: > 0 } ? new[] { new KeyValuePair<string, string>("profile", prof) } : null;
                    return await client.Session.GetJsonAsync(SessionWrite.PathOf(ownerId) + "/mutation-snapshot", query, ct: c);
                }
                catch (GatewayException e) when (e.Status is 404 or 405) { return null; }
            },
            sessionId, profile, throughMessageId, title, timeout ?? TimeSpan.FromSeconds(60), ct);

    /// Branches `sessionId` using the sidebar store's `IListsGateway`.
    public static Task<ChatBranchResult> SendAsync(IListsGateway gw, string sessionId, string? profile,
        long? throughMessageId = null, string? title = null, TimeSpan? timeout = null, CancellationToken ct = default) =>
        SendCoreAsync(
            gw.AccountId,
            (method, p, t, c) => gw.CallAsync(method, p, t, c),
            async (ownerId, prof, c) =>
            {
                var query = prof is { Length: > 0 } ? new[] { new KeyValuePair<string, string>("profile", prof) } : null;
                var snap = await gw.RestAsync(HttpMethod.Get, SessionWrite.PathOf(ownerId) + "/mutation-snapshot", query, null, c);
                return snap.Ok ? snap.Json : null;
            },
            sessionId, profile, throughMessageId, title, timeout ?? TimeSpan.FromSeconds(60), ct);

    private static async Task<ChatBranchResult> SendCoreAsync(
        string accountId,
        Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> callAsync,
        Func<string, string?, CancellationToken, Task<JsonNode?>> snapshotAsync,
        string sessionId,
        string? profile,
        long? throughMessageId,
        string? title,
        TimeSpan timeout,
        CancellationToken ct)
    {
        var resumeParams = new JsonObject { ["session_id"] = sessionId, ["omit_messages"] = true };
        if (profile is { Length: > 0 }) resumeParams["profile"] = profile;
        var resumed = await callAsync("session.resume", resumeParams, TimeSpan.FromSeconds(20), ct);
        var ownerId = resumed.Text("session_id") ?? sessionId;

        var payload = new JsonObject();
        if (throughMessageId is { } row and > 0) payload["through_message_id"] = row;
        var cleanTitle = title?.Trim();
        if (cleanTitle is { Length: > 0 }) payload["title"] = cleanTitle;

        var key = string.Join('\u001f', accountId, profile ?? "", ownerId,
            throughMessageId?.ToString() ?? "all", cleanTitle ?? "");
        if (!Pending.TryGetValue(key, out var fences))
        {
            fences = await ResolveFencesAsync(resumed, ownerId, profile, snapshotAsync, ct);
            Pending[key] = fences;
        }

        for (var attempt = 0; attempt < 2; attempt++)
        {
            var p = new JsonObject
            {
                ["session_id"] = ownerId,
                ["request_id"] = fences.RequestId,
                ["expected_revision"] = fences.Revision,
                ["expected_generation"] = fences.Generation,
                ["operation"] = "branch",
                ["payload"] = payload.DeepClone(),
            };
            if (profile is { Length: > 0 }) p["profile"] = profile;
            try
            {
                var answer = await callAsync("session.mutate", p, timeout, ct);
                Pending.TryRemove(key, out _);
                // `session_id` in a `session.mutate` receipt is the PARENT; the new chat is `branched_session_id`.
                var childId = answer.Text("branched_session_id")
                    ?? throw new GatewayException("branch", ChatActionWords.BranchShape);
                return new ChatBranchResult(childId, childId);
            }
            catch (GatewayException e) when (IsDeliveryUnconfirmed(e))
            {
                // Outcome unknown: keep Pending[key] so Try Again replays the same request_id and fences.
                throw;
            }
            catch (GatewayException e) when (attempt == 0 && IsFenceRefusal(e))
            {
                Pending.TryRemove(key, out _);
                fences = await UpdatedFencesAsync(e, fences, ownerId, profile, snapshotAsync, ct);
                Pending[key] = fences;
            }
            catch (GatewayException)
            {
                Pending.TryRemove(key, out _);
                throw;
            }
        }
        throw new GatewayException("rpc", "revision_conflict", rpcCode: 4001);
    }

    private static async Task<PendingIdentity> ResolveFencesAsync(
        JsonNode resumed,
        string ownerId,
        string? profile,
        Func<string, string?, CancellationToken, Task<JsonNode?>> snapshotAsync,
        CancellationToken ct)
    {
        var revision = NonNegativeInt(resumed, "revision");
        var generation = NonNegativeInt(resumed, "execution_generation");
        if (revision == null || generation == null)
        {
            var snap = await snapshotAsync(ownerId, profile, ct);
            if (snap?.Bool("exists") == true)
            {
                revision ??= NonNegativeInt(snap, "runtime_revision");
                generation ??= NonNegativeInt(snap, "runtime_generation");
            }
        }
        if (revision is not { } rev || generation is not { } gen)
            throw new GatewayException("branch", "This chat isn’t ready to branch yet. Try again in a moment.");
        return new PendingIdentity(Guid.NewGuid().ToString("D"), rev, gen);
    }

    private static async Task<PendingIdentity> UpdatedFencesAsync(
        GatewayException error,
        PendingIdentity current,
        string ownerId,
        string? profile,
        Func<string, string?, CancellationToken, Task<JsonNode?>> snapshotAsync,
        CancellationToken ct)
    {
        var data = J.Parse(error.Body ?? "");
        if (NonNegativeInt(data, "revision") is { } rev)
        {
            var gen = NonNegativeInt(data, "execution_generation") ?? current.Generation;
            return new PendingIdentity(Guid.NewGuid().ToString("D"), rev, gen);
        }
        var snap = await snapshotAsync(ownerId, profile, ct);
        if (snap?.Bool("exists") == true
            && NonNegativeInt(snap, "runtime_revision") is { } snapRev
            && NonNegativeInt(snap, "runtime_generation") is { } snapGen)
        {
            return new PendingIdentity(Guid.NewGuid().ToString("D"), snapRev, snapGen);
        }
        throw error;
    }

    private static long? NonNegativeInt(JsonNode? node, string key) =>
        node.Int(key) is { } n and >= 0 ? n : null;
}
