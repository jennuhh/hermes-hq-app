using System.Collections.Concurrent;
using System.Text.Json.Nodes;

namespace Hermes.Core.Composer;

/// A model as the menus show it (HermesKit `ModelChoice`, the web's `TitleModel`).
public sealed record ModelChoice(string Id, string Name, string Provider, string? ProviderName = null)
{
    /// The `provider::model` key favourites and presets use.
    public string Key => ModelPrefs.Key(Provider, Id);
}

public sealed record ModelCapabilities(
    bool? Fast,
    bool? Reasoning,
    bool? CanDisableReasoning,
    bool? Ultrafast = null,
    bool? Daybreak = null,
    int? ContextWindow = null,
    IReadOnlyList<string>? ReasoningEfforts = null)
{
    /// Normalized non-empty reasoning efforts when advertised by the gateway (null when absent).
    public IReadOnlyList<string>? SupportedReasoningEfforts
    {
        get
        {
            if (ReasoningEfforts is null) return null;
            var cleaned = ReasoningEfforts.Select(s => s.Trim()).Where(s => s.Length > 0).ToList();
            return cleaned.Count == 0 ? null : cleaned;
        }
    }
}

/// One provider of the gateway's model catalog (`model.options`, spec 1x §3.1; HermesKit/Chat/ModelCatalog.swift).
public sealed record ModelProviderRow
{
    public required string Slug { get; init; }
    public string Name { get; init; } = "";
    public IReadOnlyList<string> Models { get; init; } = [];
    public IReadOnlyList<string> Aliases { get; init; } = [];
    public IReadOnlyDictionary<string, ModelCapabilities> Capabilities { get; init; } = new Dictionary<string, ModelCapabilities>();
    /// False for a provider listed but not signed in; null when the gateway says nothing.
    public bool? Authenticated { get; init; }
    /// ⋯ › Model Prices: the gateway's $/Mtok per model.
    public IReadOnlyDictionary<string, ModelPrice> Pricing { get; init; } = new Dictionary<string, ModelPrice>();
    public bool PricingPending { get; init; }
    /// [v0.23.6] Nous entitlement cache still warming (`free_tier_pending`).
    public bool FreeTierPending { get; init; }
    /// ⋯ › Usage & Limits: subscription windows, a usage-window plan, a rate limit.
    public ProviderUsage? Usage { get; init; }
    public PlanUsage? Plan { get; init; }
    public ProviderLimit? Limit { get; init; }
    /// [v0.23.6] Window-plan cost multipliers against a base model (`usage_basis`, `usage_basis_name`, `usage_free_models`, `usage_multipliers`).
    public string? UsageBasis { get; init; }
    public string? UsageBasisName { get; init; }
    public IReadOnlyList<string> UsageFreeModels { get; init; } = [];
    public IReadOnlyDictionary<string, double> UsageMultipliers { get; init; } = new Dictionary<string, double>();
    /// Custom provider name from `ProviderPrefs` (when renamed in HQ).
    public string? CustomName { get; init; }
    /// Custom per-model display names from `ProviderPrefs`.
    public IReadOnlyDictionary<string, string> CustomModelNames { get; init; } = new Dictionary<string, string>();

    /// A row matches a slug by slug, display name, or alias (case-insensitive fallback on slug/aliases).
    public bool Matches(string provider) =>
        provider.Length > 0 && (
            Slug == provider || Name == provider || Aliases.Contains(provider)
            || Slug.Equals(provider, StringComparison.OrdinalIgnoreCase)
            || Aliases.Any(a => a.Equals(provider, StringComparison.OrdinalIgnoreCase)));
}

/// `ModelOptionsResult` (only the fields the menus read).
public sealed record ModelOptions(IReadOnlyList<ModelProviderRow> Providers, string Model = "", string Provider = "")
{
    public static ModelOptions Parse(JsonNode? json)
    {
        var providers = new List<ModelProviderRow>();
        foreach (var row in json.Arr("providers") ?? [])
        {
            if (row.Str("slug") is not { } slug) continue;
            var caps = new Dictionary<string, ModelCapabilities>();
            foreach (var (id, v) in row.Obj("capabilities") ?? [])
            {
                var ctx = v.Int("context_window") is { } cw and > 0 ? (int)cw : (int?)null;
                IReadOnlyList<string>? efforts = v.Arr("reasoning_efforts") is { } ea
                    ? [.. ea.Select(J.AsString).OfType<string>()] : null;
                caps[id] = new ModelCapabilities(
                    v.Bool("fast"),
                    v.Bool("reasoning"),
                    v.Bool("can_disable_reasoning"),
                    v.Bool("ultrafast"),
                    v.Bool("daybreak"),
                    ctx,
                    efforts);
            }
            var pricing = new Dictionary<string, ModelPrice>();
            foreach (var (id, v) in row.Obj("pricing") ?? [])
                if (ModelPrice.Parse(v) is { } price) pricing[id] = price;
            var multipliers = new Dictionary<string, double>();
            if (row.Obj("usage_multipliers") is { } multObj)
                foreach (var (id, _) in multObj)
                    if (multObj.Num(id) is { } num && double.IsFinite(num) && num > 0) multipliers[id] = num;
            providers.Add(new ModelProviderRow
            {
                Slug = slug,
                Name = row.Str("name") ?? "",
                Models = [.. (row.Arr("models") ?? []).Select(J.AsString).OfType<string>()],
                Aliases = [.. (row.Arr("aliases") ?? []).Select(J.AsString).OfType<string>()],
                Capabilities = caps,
                Authenticated = row.Bool("authenticated"),
                Pricing = pricing,
                PricingPending = row.Bool("pricing_pending") ?? false,
                FreeTierPending = row.Bool("free_tier_pending") ?? false,
                Usage = ProviderUsage.Parse(row.Get("usage")),
                Plan = PlanUsage.Parse(row.Get("plan_usage")),
                Limit = ProviderLimit.Parse(row.Get("limit")),
                UsageBasis = row.Str("usage_basis"),
                UsageBasisName = row.Str("usage_basis_name"),
                UsageFreeModels = [.. (row.Arr("usage_free_models") ?? []).Select(J.AsString).OfType<string>()],
                UsageMultipliers = multipliers,
            });
        }
        return new ModelOptions(providers, json.Str("model") ?? "", json.Str("provider") ?? "");
    }

    public ModelProviderRow? Row(string provider) => Providers.FirstOrDefault(r => r.Matches(provider));

    /// The catalog's capabilities for a pick, null while it doesn't say (callers then assume reasoning).
    public ModelCapabilities? CapabilitiesOf(string provider, string model) =>
        Row(provider) is { } r && r.Capabilities.TryGetValue(model, out var c) ? c : null;

    public ModelChoice Describe(string id, string provider) => DescribeWith(id, provider, Row(provider));

    /// A model as the menus show it (`describe`, S:ui-chat/title-menu.ts:152-156).
    public static ModelChoice DescribeWith(string id, string provider, ModelProviderRow? row)
    {
        var slug = row?.Slug ?? provider;
        string display;
        if (row != null && row.CustomModelNames.TryGetValue(id, out var customModel) && customModel.Length > 0)
            display = customModel;
        else if (ProviderPrefs.Active.ModelName(slug, id) is { Length: > 0 } activeModel)
            display = activeModel;
        else
            display = ModelNames.DisplayModelName(id);
        var customProvider = row?.CustomName ?? ProviderPrefs.Active.ProviderName(slug);
        var rowName = row?.Name ?? "";
        var fallback = ModelNames.ProviderDisplayName(provider);
        var source = !string.IsNullOrEmpty(customProvider) ? customProvider
            : rowName.Length > 0 ? rowName
            : fallback.Length > 0 ? fallback : provider;
        return new ModelChoice(id, display.Length == 0 ? "Model" : display, slug, ModelNames.PlainProviderName(source));
    }

    /// Applies provider/model renames, extra hand-added models, and hidden/provider-off shortlist filters
    /// (keeping the active chat's current model visible so the current selection never blanks out).
    public ModelOptions Applying(ProviderPrefs prefs)
    {
        if (prefs.IsEmpty) return this;
        var next = new List<ModelProviderRow>(Providers.Count);
        foreach (var row in Providers)
        {
            var pKey = ProviderPrefs.ProviderKey(row.Slug);
            var keep = row.Matches(Provider) ? Model : null;
            if (prefs.IsOff(row.Slug) && string.IsNullOrEmpty(keep)) continue;
            var visible = prefs.VisibleModels(row.Slug, row.Models, keep);
            var names = new Dictionary<string, string>(StringComparer.Ordinal);
            var prefix = pKey + "::";
            foreach (var (mk, mv) in prefs.ModelNames)
                if (mk.StartsWith(prefix, StringComparison.Ordinal)) names[mk[prefix.Length..]] = mv;
            next.Add(row with
            {
                CustomName = prefs.ProviderNames.GetValueOrDefault(pKey),
                Models = visible,
                CustomModelNames = names,
            });
        }
        return this with { Providers = next };
    }

    /// Applies custom provider/model names and extra models WITHOUT hiding hidden models or turned-off providers,
    /// so starred Favorites resolve identically across every bot regardless of which model is currently active.
    public ModelOptions ApplyingFavoriteDisplay(ProviderPrefs prefs)
    {
        if (prefs.IsEmpty) return this;
        var next = new List<ModelProviderRow>(Providers.Count);
        foreach (var row in Providers)
        {
            var pKey = ProviderPrefs.ProviderKey(row.Slug);
            var combined = new List<string>(row.Models.Count);
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var m in row.Models.Concat(prefs.ExtraModels(row.Slug)))
                if (seen.Add(m)) combined.Add(m);
            var names = new Dictionary<string, string>(StringComparer.Ordinal);
            var prefix = pKey + "::";
            foreach (var (mk, mv) in prefs.ModelNames)
                if (mk.StartsWith(prefix, StringComparison.Ordinal)) names[mk[prefix.Length..]] = mv;
            next.Add(row with
            {
                CustomName = prefs.ProviderNames.GetValueOrDefault(pKey),
                Models = combined,
                CustomModelNames = names,
            });
        }
        return this with { Providers = next };
    }

    /// [v0.23.6] Mirror of upstream `keepWarmNousRow` (`apps/desktop/src/lib/query-client.ts`).
    public static (ModelOptions Options, ModelProviderRow? Warm) KeepingWarmNous(ModelProviderRow? warm, ModelOptions next)
    {
        static bool IsPending(ModelProviderRow r) => r.Slug == "nous" && (r.PricingPending || r.FreeTierPending);
        var freshWarm = next.Providers.FirstOrDefault(r => r.Slug == "nous" && r.UsageMultipliers.Count > 0 && !IsPending(r));
        if (freshWarm != null) return (next, freshWarm);
        if (warm == null || !next.Providers.Any(IsPending)) return (next, warm);
        var merged = next.Providers.Select(row =>
        {
            if (!IsPending(row)) return row;
            var plan = row.Plan;
            if (plan != null && warm.Plan?.SubscriptionModelIds is { Count: > 0 } subIds)
                plan = plan with { SubscriptionModelIds = subIds };
            return row with
            {
                UsageMultipliers = warm.UsageMultipliers,
                UsageBasis = warm.UsageBasis,
                UsageBasisName = warm.UsageBasisName,
                UsageFreeModels = warm.UsageFreeModels,
                Pricing = warm.Pricing,
                Plan = plan,
            };
        }).ToList();
        return (next with { Providers = merged }, warm);
    }

    /// Every catalog model, in catalog order.
    public IReadOnlyList<ModelChoice> Choices =>
        [.. Providers.SelectMany(r => r.Models.Select(m => DescribeWith(m, r.Slug, r)))];
}

/// One provider's rows in the Models list.
public sealed record ModelSection(string Provider, string Title, IReadOnlyList<ModelChoice> Models);

/// One row of the Models sheet, in words (ModelSheetViewController.swift's ModelRowCell): the model's name (its id when
/// the catalog sent no name, so a row is never blank), the tick on the current one, the star, and what a screen reader
/// says for the row and its star.
public sealed record ModelRowWords(string Title, bool Current, bool Starred, string AccessibleName, string StarName, string Tip);

public static class ModelSheetModel
{
    public const string FavoritesTitle = "Favorites";

    /// The catalog by provider, filtered by `query`: one row per id or display name within a provider; the chat's
    /// current model wins its name's place.
    public static IReadOnlyList<ModelSection> Sections(IEnumerable<ModelChoice> models, string query,
        (string Id, string Provider)? current)
    {
        var words = query.ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        bool IsCurrent(ModelChoice m) => current is { } c && m.Id == c.Id && m.Provider == c.Provider;
        var order = new List<string>();
        var sections = new Dictionary<string, (string Title, List<ModelChoice> Models, Dictionary<string, int> Twins)>();
        foreach (var model in models)
        {
            if (words.Length > 0)
            {
                var text = $"{model.Id} {model.Name} {model.Provider} {model.ProviderName}".ToLowerInvariant();
                if (!words.All(text.Contains)) continue;
            }
            if (!sections.TryGetValue(model.Provider, out var section))
            {
                order.Add(model.Provider);
                var title = string.IsNullOrEmpty(model.ProviderName) ? model.Provider : model.ProviderName;
                section = (title, [], []);
                sections[model.Provider] = section;
            }
            var nameKey = "name:" + model.Name.Trim().ToLowerInvariant();
            if (section.Twins.TryGetValue("id:" + model.Id, out var twin) || section.Twins.TryGetValue(nameKey, out twin))
            {
                if (IsCurrent(model) && !IsCurrent(section.Models[twin])) section.Models[twin] = model;
            }
            else
            {
                section.Twins["id:" + model.Id] = section.Models.Count;
                section.Twins[nameKey] = section.Models.Count;
                section.Models.Add(model);
            }
        }
        return [.. order.Select(k => new ModelSection(k, sections[k].Title, sections[k].Models))];
    }

    /// The words a model's row shows: its name, marked when it is the chat's current model.
    public static ModelRowWords Row(ModelChoice model, ModelChoice current, bool starred)
    {
        var title = model.Name.Trim() is { Length: > 0 } name ? name : model.Id;
        var isCurrent = model.Id == current.Id && model.Provider == current.Provider;
        return new ModelRowWords(title, isCurrent, starred, isCurrent ? $"{title}, Current" : title, $"Favorite {title}", model.Id);
    }

    /// The catalog's rows for the starred keys, in starred order; a star the catalog lacks shows nothing.
    public static IReadOnlyList<ModelChoice> FavoriteRows(IEnumerable<ModelChoice> models, IEnumerable<string> keys)
    {
        var byKey = new Dictionary<string, ModelChoice>(StringComparer.Ordinal);
        var byLower = new Dictionary<string, ModelChoice>(StringComparer.Ordinal);
        foreach (var m in models)
        {
            byKey.TryAdd(m.Key, m);
            byLower.TryAdd(ModelPrefs.LowercasedKey(m.Key), m);
        }
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var result = new List<ModelChoice>();
        foreach (var key in keys)
        {
            var match = byKey.GetValueOrDefault(key) ?? byLower.GetValueOrDefault(ModelPrefs.LowercasedKey(key));
            if (match != null && seen.Add(match.Key)) result.Add(match);
        }
        return result;
    }

    /// Resolves starred keys against `options` supporting provider aliases and case-insensitive provider slugs.
    public static IReadOnlyList<ModelChoice> FavoriteRows(ModelOptions options, IEnumerable<string> keys)
    {
        var byKey = new Dictionary<string, ModelChoice>(StringComparer.Ordinal);
        var byLower = new Dictionary<string, ModelChoice>(StringComparer.Ordinal);
        foreach (var m in options.Choices)
        {
            byKey.TryAdd(m.Key, m);
            byLower.TryAdd(ModelPrefs.LowercasedKey(m.Key), m);
        }
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var result = new List<ModelChoice>();
        foreach (var key in keys)
        {
            var match = byKey.GetValueOrDefault(key) ?? byLower.GetValueOrDefault(ModelPrefs.LowercasedKey(key));
            if (match == null)
            {
                var at = key.IndexOf("::", StringComparison.Ordinal);
                if (at > 0)
                {
                    var prov = key[..at];
                    var modelId = key[(at + 2)..];
                    if (options.Row(prov) is { } row && row.Models.Contains(modelId, StringComparer.Ordinal))
                        match = ModelOptions.DescribeWith(modelId, row.Slug, row);
                }
            }
            if (match != null && seen.Add(match.Key)) result.Add(match);
        }
        return result;
    }

    /// Favourites before a catalog is cached: each `provider::model` key described from the key alone.
    public static IReadOnlyList<ModelChoice> FavoritesFromKeys(IEnumerable<string> keys) =>
    [
        .. keys.Select(key =>
        {
            var at = key.IndexOf("::", StringComparison.Ordinal);
            return at > 0 ? ModelOptions.DescribeWith(key[(at + 2)..], key[..at], null) : null;
        }).OfType<ModelChoice>(),
    ];
}

/// The catalog cache (spec 1x §3.1: memory only, fresh for 30 s), per account, profile and runtime id.
public sealed class ModelCatalogCache
{
    public static ModelCatalogCache Shared { get; } = new();
    public static readonly TimeSpan FreshFor = TimeSpan.FromSeconds(30);

    public readonly record struct Key(string Account, string Profile, string Scope);

    private sealed record Entry(ModelOptions Options, DateTimeOffset At, bool Stale = false);

    private readonly ConcurrentDictionary<Key, Entry> _entries = new();
    private readonly ConcurrentDictionary<Key, ModelProviderRow> _warmNous = new();
    private readonly ConcurrentDictionary<Key, bool> _failed = new();
    private readonly ConcurrentDictionary<(string, string), string> _profileEfforts = new();

    /// Raised with the account id whenever a catalog snapshot is stored.
    public event Action<string>? CatalogStored;

    public ModelOptions? RawCached(Key key) => _entries.TryGetValue(key, out var e) ? e.Options : null;

    public ModelOptions? Cached(Key key) => _entries.TryGetValue(key, out var e) ? e.Options.Applying(ProviderPrefs.Active) : null;

    /// Catalog with custom names & extras applied, WITHOUT hidden/provider-off filtering (for Favorites resolution).
    public ModelOptions? FavoriteCatalog(Key key) =>
        _entries.TryGetValue(key, out var e) ? e.Options.ApplyingFavoriteDisplay(ProviderPrefs.Active) : null;

    /// The newest catalog cached for another chat of the same account and normalized profile ("" == "default").
    public ModelOptions? Sibling(Key key)
    {
        var targetProfile = ModelPrefs.NormalizeProfile(key.Profile);
        var raw = _entries.Where(p => p.Key.Account == key.Account && ModelPrefs.NormalizeProfile(p.Key.Profile) == targetProfile)
            .OrderByDescending(p => p.Value.At).Select(p => p.Value.Options).FirstOrDefault();
        return raw?.Applying(ProviderPrefs.Active);
    }

    public ModelOptions? SiblingFavoriteCatalog(Key key)
    {
        var targetProfile = ModelPrefs.NormalizeProfile(key.Profile);
        var raw = _entries.Where(p => p.Key.Account == key.Account && ModelPrefs.NormalizeProfile(p.Key.Profile) == targetProfile)
            .OrderByDescending(p => p.Value.At).Select(p => p.Value.Options).FirstOrDefault();
        return raw?.ApplyingFavoriteDisplay(ProviderPrefs.Active);
    }

    /// Deduplicated raw provider rows across all cached catalogs for `account` (used for Desktop visibility sync).
    public IReadOnlyList<ModelProviderRow> RawProviders(string account)
    {
        var bySlug = new Dictionary<string, ModelProviderRow>(StringComparer.Ordinal);
        var order = new List<string>();
        foreach (var entry in _entries.Where(p => p.Key.Account == account).OrderByDescending(p => p.Value.At))
        {
            foreach (var row in entry.Value.Options.Providers)
            {
                if (!bySlug.TryGetValue(row.Slug, out var existing))
                {
                    bySlug[row.Slug] = row;
                    order.Add(row.Slug);
                }
                else
                {
                    var merged = new List<string>(existing.Models);
                    var seen = new HashSet<string>(existing.Models, StringComparer.Ordinal);
                    foreach (var m in row.Models)
                        if (seen.Add(m)) merged.Add(m);
                    if (merged.Count != existing.Models.Count)
                        bySlug[row.Slug] = existing with { Models = merged };
                }
            }
        }
        return [.. order.Select(s => bySlug[s])];
    }

    public ModelOptions? Fresh(Key key, DateTimeOffset? now = null) =>
        _entries.TryGetValue(key, out var e) && !e.Stale && (now ?? DateTimeOffset.UtcNow) - e.At < FreshFor
            ? e.Options.Applying(ProviderPrefs.Active) : null;

    public void Store(ModelOptions options, Key key)
    {
        _warmNous.TryGetValue(key, out var priorWarm);
        priorWarm ??= _entries.TryGetValue(key, out var prev)
            ? prev.Options.Providers.FirstOrDefault(r => r.Slug == "nous" && r.UsageMultipliers.Count > 0 && !r.PricingPending && !r.FreeTierPending)
            : null;
        var (resolved, warm) = ModelOptions.KeepingWarmNous(priorWarm, options);
        if (warm != null) _warmNous[key] = warm;
        _entries[key] = new Entry(resolved, DateTimeOffset.UtcNow);
        CatalogStored?.Invoke(key.Account);
    }

    /// A live switch's answer: the next load asks again.
    public void MarkStale(Key key)
    {
        if (_entries.TryGetValue(key, out var e)) _entries[key] = e with { Stale = true };
    }

    /// Paints a pick into the cached answer, so `current()` reads it at once.
    public void Paint(Key key, string model, string provider)
    {
        if (_entries.TryGetValue(key, out var e)) _entries[key] = e with { Options = e.Options with { Model = model, Provider = provider } };
    }

    public bool LoadFailed(Key key) => _failed.ContainsKey(key);
    public void SetLoadFailed(bool failed, Key key)
    {
        if (failed) _failed[key] = true; else _failed.TryRemove(key, out _);
    }

    public string? ProfileEffort(string account, string profile) => _profileEfforts.GetValueOrDefault((account, profile));
    public void StoreProfileEffort(string account, string profile, string value) => _profileEfforts[(account, profile)] = value;

    public void Forget(string account)
    {
        foreach (var k in _entries.Keys.Where(k => k.Account == account)) _entries.TryRemove(k, out _);
        foreach (var k in _warmNous.Keys.Where(k => k.Account == account)) _warmNous.TryRemove(k, out _);
        foreach (var k in _failed.Keys.Where(k => k.Account == account)) _failed.TryRemove(k, out _);
        foreach (var k in _profileEfforts.Keys.Where(k => k.Item1 == account)) _profileEfforts.TryRemove(k, out _);
    }
}
