using System.Text.Json.Nodes;
using Hermes.Core.Rpc;

namespace Hermes.Core.Settings;

/// Metadata-only local or external password-manager vault item (`vault.list`).
public sealed record VaultItemSummary(string Id, string Label, string Kind, string? Origin, string? Username, string? Source)
{
    public static VaultItemSummary? Read(JsonNode? node)
    {
        if (node is not JsonObject o) return null;
        var id = o.Str("id")?.Trim();
        var label = o.Str("label")?.Trim();
        if (string.IsNullOrEmpty(id) && string.IsNullOrEmpty(label)) return null;
        return new VaultItemSummary(
            id ?? label ?? "",
            string.IsNullOrEmpty(label) ? (id ?? "") : label,
            o.Str("kind")?.Trim() ?? "login",
            o.Str("origin")?.Trim(),
            o.Str("username")?.Trim(),
            o.Str("source")?.Trim());
    }
}

/// [v1.0.0] Local vault RPC wrapper (`vault.list`, `vault.add`, `vault.update`, `vault.remove`).
/// `UpdateAsync` preserves any stored secret field (such as `password`) that is omitted from `secret`.
public sealed class VaultApi(Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> call)
{
    public VaultApi(RpcConnection rpc) : this((m, p, t, c) => rpc.RequestAsync(m, p, t, c)) { }

    public async Task<List<VaultItemSummary>> ListAsync(string? profile = null, CancellationToken ct = default)
    {
        var p = new JsonObject();
        if (!string.IsNullOrWhiteSpace(profile)) p["profile"] = profile.Trim();
        var res = await call("vault.list", p, TimeSpan.FromSeconds(20), ct);
        return [.. (res.Arr("items") ?? []).Select(VaultItemSummary.Read).OfType<VaultItemSummary>()];
    }

    public async Task<string> AddAsync(string kind, string label, JsonObject secret, string? origin = null,
        string? profile = null, CancellationToken ct = default)
    {
        var p = new JsonObject
        {
            ["kind"] = kind,
            ["label"] = label,
            ["secret"] = secret.DeepClone(),
        };
        if (!string.IsNullOrWhiteSpace(profile)) p["profile"] = profile.Trim();
        if (!string.IsNullOrWhiteSpace(origin)) p["origin"] = origin.Trim();
        var res = await call("vault.add", p, TimeSpan.FromSeconds(20), ct);
        return res.Str("id")?.Trim() ?? "";
    }

    /// Edits a local vault item in place (`vault.update`). Omitted fields — including an omitted `password` inside
    /// `secret` — preserve their stored values on the gateway.
    public async Task<string> UpdateAsync(string? id, string? label = null, string? origin = null,
        JsonObject? secret = null, string? profile = null, CancellationToken ct = default)
    {
        var p = new JsonObject();
        if (!string.IsNullOrWhiteSpace(profile)) p["profile"] = profile.Trim();
        if (!string.IsNullOrWhiteSpace(id)) p["id"] = id.Trim();
        if (label != null) p["label"] = label;
        if (origin != null) p["origin"] = origin;
        if (secret != null) p["secret"] = secret.DeepClone();
        var res = await call("vault.update", p, TimeSpan.FromSeconds(20), ct);
        return res.Str("id")?.Trim() ?? id ?? "";
    }

    public Task RemoveAsync(string id, string? profile = null, CancellationToken ct = default)
    {
        var p = new JsonObject { ["id"] = id };
        if (!string.IsNullOrWhiteSpace(profile)) p["profile"] = profile.Trim();
        return call("vault.remove", p, TimeSpan.FromSeconds(20), ct);
    }
}
