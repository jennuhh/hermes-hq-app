using System.Text.Json.Nodes;
using Hermes.Core.Net;

namespace Hermes.Core.Cloud;

/// Structured error returned by `/api/cloud/*` (`{ detail: { code, message } }`).
public sealed class GatewayCloudException(int status, string? code, string message) : Exception(message)
{
    public int Status { get; } = status;
    public string? Code { get; } = code;

    public static GatewayCloudException From(HttpAnswer answer)
    {
        if (answer.Json is JsonObject root)
        {
            if (root.Obj("detail") is { } d)
                return new GatewayCloudException(answer.Status, d.Text("code"), d.Text("message") ?? $"The gateway answered {answer.Status}.");
            if (root.Text("detail") is { } s)
                return new GatewayCloudException(answer.Status, null, s);
        }
        return new GatewayCloudException(answer.Status, null, $"The gateway answered {answer.Status}.");
    }
}

/// One Hermes Cloud machine / agent row returned by `/api/cloud/machines` or `/api/cloud/agents`.
public sealed record CloudMachineAgent(string Id, string Name, string Status, string? Url, string? AccountId, string? OrgId)
{
    public static CloudMachineAgent? Read(JsonNode? node)
    {
        if (node is not JsonObject o) return null;
        var id = o.Text("agent_id") ?? o.Text("id");
        if (string.IsNullOrEmpty(id)) return null;
        return new CloudMachineAgent(
            id,
            o.Text("name") ?? o.Text("label") ?? id,
            o.Text("status") ?? o.Text("state") ?? "unknown",
            o.Text("url") ?? o.Text("gateway_url"),
            o.Text("account_id") ?? o.Text("accountId"),
            o.Text("org_id") ?? o.Text("orgId"));
    }
}

/// Snapshot returned by `GET /api/cloud/machines` and `POST /api/cloud/machines/refresh`.
public sealed record CloudMachinesSnapshot(string? AccountId, bool LoggedIn, IReadOnlyList<CloudMachineAgent> Machines, bool Stale)
{
    public static CloudMachinesSnapshot Read(JsonNode? node)
    {
        var rows = ((node.Arr("machines") ?? node.Arr("agents")) ?? [])
            .Select(CloudMachineAgent.Read)
            .OfType<CloudMachineAgent>()
            .ToList();
        return new CloudMachinesSnapshot(
            node.Text("account_id") ?? node.Text("accountId"),
            node.Bool("logged_in") ?? node.Bool("loggedIn") ?? rows.Count > 0,
            rows,
            node.Bool("stale") ?? false);
    }
}

/// Result of `POST /api/cloud/agents/{agent_id}/start` or `.../connect`.
public sealed record CloudAgentConnectResult(string Status, string? Url, bool Ready)
{
    public static CloudAgentConnectResult Read(JsonNode? node)
    {
        var status = node.Text("status") ?? node.Text("state") ?? "ok";
        return new CloudAgentConnectResult(
            status,
            node.Text("url") ?? node.Text("gateway_url"),
            node.Bool("ready") ?? status is "running" or "connected" or "ok");
    }
}

/// Machine pass returned by `POST /api/cloud/agents/{agent_id}/token`.
public sealed record CloudAgentMachineToken(string Token, double? ExpiresAt, string? Url)
{
    public static CloudAgentMachineToken? Read(JsonNode? node)
    {
        var token = node.Text("token") ?? node.Text("access_token");
        if (string.IsNullOrEmpty(token)) return null;
        return new CloudAgentMachineToken(
            token,
            node.Num("expires_at") ?? node.Num("expiresAt"),
            node.Text("url") ?? node.Text("gateway_url"));
    }
}

/// [v1.0.0] Gateway-backed Hermes Cloud bridge (`/api/cloud/machines*`, `/api/cloud/agents/{id}/{start,connect,token}`).
public sealed class GatewayCloudApi(GatewaySession session)
{
    private async Task<JsonNode?> CallAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
        JsonNode? body = null, CancellationToken ct = default)
    {
        var a = await session.SendAsync(method, path, query, body, TimeSpan.FromSeconds(30), ct: ct).ConfigureAwait(false);
        if (!a.Ok) throw GatewayCloudException.From(a);
        return a.Json;
    }

    public async Task<CloudMachinesSnapshot> MachinesAsync(CancellationToken ct = default) =>
        CloudMachinesSnapshot.Read(await CallAsync(HttpMethod.Get, "/api/cloud/machines", ct: ct).ConfigureAwait(false));

    public async Task<CloudMachinesSnapshot> RefreshMachinesAsync(string? accountId = null, CancellationToken ct = default)
    {
        JsonObject? body = string.IsNullOrWhiteSpace(accountId) ? null : new JsonObject { ["accountId"] = accountId.Trim() };
        return CloudMachinesSnapshot.Read(await CallAsync(HttpMethod.Post, "/api/cloud/machines/refresh", body: body, ct: ct).ConfigureAwait(false));
    }

    public async Task<List<CloudMachineAgent>> DiscoverAgentsAsync(string? org = null, string? account = null, CancellationToken ct = default)
    {
        var q = new List<KeyValuePair<string, string>>();
        if (!string.IsNullOrWhiteSpace(org)) q.Add(new("org", org.Trim()));
        if (!string.IsNullOrWhiteSpace(account)) q.Add(new("account", account.Trim()));
        var json = await CallAsync(HttpMethod.Get, "/api/cloud/agents", q, ct: ct).ConfigureAwait(false);
        var arr = json.Arr("agents") ?? json.Arr("machines") ?? json as JsonArray ?? [];
        return [.. arr.Select(CloudMachineAgent.Read).OfType<CloudMachineAgent>()];
    }

    public async Task<CloudAgentConnectResult> StartAgentAsync(string agentId, string? account = null, CancellationToken ct = default)
    {
        var q = string.IsNullOrWhiteSpace(account) ? null : new[] { KeyValuePair.Create("account", account.Trim()) };
        return CloudAgentConnectResult.Read(await CallAsync(HttpMethod.Post, $"/api/cloud/agents/{Uri.EscapeDataString(agentId)}/start", q, ct: ct).ConfigureAwait(false));
    }

    public async Task<CloudAgentConnectResult> ConnectAgentAsync(string agentId, string? account = null, CancellationToken ct = default)
    {
        var q = string.IsNullOrWhiteSpace(account) ? null : new[] { KeyValuePair.Create("account", account.Trim()) };
        return CloudAgentConnectResult.Read(await CallAsync(HttpMethod.Post, $"/api/cloud/agents/{Uri.EscapeDataString(agentId)}/connect", q, ct: ct).ConfigureAwait(false));
    }

    /// Mints or retrieves a cached agent-audience machine token (`POST /api/cloud/agents/{agent_id}/token`).
    /// Pass `rejectedToken` after a 401 from the remote agent to force re-minting.
    public async Task<CloudAgentMachineToken?> MintAgentTokenAsync(string agentId, string? account = null,
        string? rejectedToken = null, CancellationToken ct = default)
    {
        var q = string.IsNullOrWhiteSpace(account) ? null : new[] { KeyValuePair.Create("account", account.Trim()) };
        JsonObject? body = string.IsNullOrWhiteSpace(rejectedToken) ? null : new JsonObject { ["rejectedToken"] = rejectedToken.Trim() };
        return CloudAgentMachineToken.Read(await CallAsync(HttpMethod.Post, $"/api/cloud/agents/{Uri.EscapeDataString(agentId)}/token", q, body, ct).ConfigureAwait(false));
    }
}
