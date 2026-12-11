using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Insights;

namespace Hermes.Core.Composer;

/// Per-account provider/model display customizations and visibility shortlists
/// (HermesKit/Settings/ProviderPrefs.swift). Keyed by trimmed lowercased provider slug and
/// `provider::model`. Turning a whole provider off is stored as `provider::*` inside `Hidden`.
public sealed class ProviderPrefs : IEquatable<ProviderPrefs>
{
    public const string EveryModel = "*";

    public Dictionary<string, string> ProviderNames { get; }
    public Dictionary<string, string> ModelNames { get; }
    public HashSet<string> Hidden { get; }
    public Dictionary<string, List<string>> Extras { get; }

    public ProviderPrefs()
    {
        ProviderNames = new(StringComparer.Ordinal);
        ModelNames = new(StringComparer.Ordinal);
        Hidden = new(StringComparer.Ordinal);
        Extras = new(StringComparer.Ordinal);
    }

    private ProviderPrefs(
        Dictionary<string, string> providerNames,
        Dictionary<string, string> modelNames,
        HashSet<string> hidden,
        Dictionary<string, List<string>> extras)
    {
        ProviderNames = providerNames;
        ModelNames = modelNames;
        Hidden = hidden;
        Extras = extras;
    }

    public bool IsEmpty => ProviderNames.Count == 0 && ModelNames.Count == 0 && Hidden.Count == 0 && Extras.Count == 0;

    public ProviderPrefs Clone() => new(
        new Dictionary<string, string>(ProviderNames, StringComparer.Ordinal),
        new Dictionary<string, string>(ModelNames, StringComparer.Ordinal),
        new HashSet<string>(Hidden, StringComparer.Ordinal),
        Extras.ToDictionary(kv => kv.Key, kv => new List<string>(kv.Value), StringComparer.Ordinal));

    // ------------------------------------------------------------------ keys

    public static string ProviderKey(string provider) => provider.Trim().ToLowerInvariant();

    public static string ModelKey(string provider, string model) => $"{ProviderKey(provider)}::{model.Trim()}";

    public static string OffKey(string provider) => ModelKey(provider, EveryModel);

    public static string EndpointSlug(string id)
    {
        var normalized = id.Trim().ToLowerInvariant().Replace(' ', '-');
        return normalized.StartsWith("custom:", StringComparison.Ordinal) ? normalized : $"custom:{normalized}";
    }

    // ------------------------------------------------------------------ reading

    public string? ProviderName(string provider) => ProviderNames.GetValueOrDefault(ProviderKey(provider));

    public string? ModelName(string provider, string model) => ModelNames.GetValueOrDefault(ModelKey(provider, model));

    public string? ModelNameAnyProvider(string model)
    {
        var trimmed = model.Trim();
        if (trimmed.Length == 0 || ModelNames.Count == 0) return null;
        var suffix = "::" + trimmed;
        string? found = null;
        foreach (var (key, value) in ModelNames)
        {
            if (!key.EndsWith(suffix, StringComparison.Ordinal)) continue;
            if (found != null && found != value) return null;
            found = value;
        }
        return found;
    }

    public bool IsHidden(string provider, string model) => Hidden.Contains(ModelKey(provider, model));

    public bool IsOff(string provider) => Hidden.Count > 0 && Hidden.Contains(OffKey(provider));

    public HashSet<string> OffProviders
    {
        get
        {
            const string suffix = "::" + EveryModel;
            var result = new HashSet<string>(StringComparer.Ordinal);
            foreach (var entry in Hidden)
            {
                if (entry.EndsWith(suffix, StringComparison.Ordinal))
                    result.Add(entry[..^suffix.Length]);
            }
            return result;
        }
    }

    public IReadOnlyList<string> ExtraModels(string provider) =>
        Extras.TryGetValue(ProviderKey(provider), out var list) ? list : [];

    /// Models offered in menus: provider's own plus extras, minus hidden (except `keep`).
    public List<string> VisibleModels(string provider, IEnumerable<string> models, string? keep = null)
    {
        if (IsOff(provider))
            return string.IsNullOrEmpty(keep) ? [] : [keep];
        var result = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var model in models.Concat(ExtraModels(provider)))
        {
            if (!seen.Add(model)) continue;
            if (IsHidden(provider, model) && model != keep) continue;
            result.Add(model);
        }
        return result;
    }

    // ------------------------------------------------------------------ writing

    public void SetProviderName(string? name, string provider, string? original = null)
    {
        var key = ProviderKey(provider);
        var trimmed = (name ?? "").Trim();
        if (trimmed.Length == 0 || trimmed == original) ProviderNames.Remove(key);
        else ProviderNames[key] = trimmed;
    }

    public void SetModelName(string? name, string provider, string model, string? original = null)
    {
        var key = ModelKey(provider, model);
        var trimmed = (name ?? "").Trim();
        if (trimmed.Length == 0 || trimmed == original) ModelNames.Remove(key);
        else ModelNames[key] = trimmed;
    }

    public void SetHidden(bool hide, string provider, string model)
    {
        var key = ModelKey(provider, model);
        if (hide) Hidden.Add(key);
        else Hidden.Remove(key);
    }

    public void SetHidden(bool hide, string provider, IEnumerable<string> models)
    {
        foreach (var model in models) SetHidden(hide, provider, model);
    }

    public void SetOff(bool off, string provider)
    {
        var key = OffKey(provider);
        if (off) Hidden.Add(key);
        else Hidden.Remove(key);
    }

    public void AddExtra(string model, string provider)
    {
        var trimmed = model.Trim();
        if (trimmed.Length == 0) return;
        var key = ProviderKey(provider);
        if (!Extras.TryGetValue(key, out var list))
        {
            list = [];
            Extras[key] = list;
        }
        if (!list.Contains(trimmed, StringComparer.Ordinal)) list.Add(trimmed);
        Hidden.Remove(ModelKey(provider, trimmed));
    }

    public void RemoveExtra(string model, string provider)
    {
        var key = ProviderKey(provider);
        if (Extras.TryGetValue(key, out var list))
        {
            list.RemoveAll(m => m == model);
            if (list.Count == 0) Extras.Remove(key);
        }
        ModelNames.Remove(ModelKey(provider, model));
        Hidden.Remove(ModelKey(provider, model));
    }

    public void Forget(string provider)
    {
        var key = ProviderKey(provider);
        var prefix = key + "::";
        ProviderNames.Remove(key);
        Extras.Remove(key);
        foreach (var k in ModelNames.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToList())
            ModelNames.Remove(k);
        Hidden.RemoveWhere(k => k.StartsWith(prefix, StringComparison.Ordinal));
    }

    // ------------------------------------------------------------------ active account snapshot

    private static readonly object ActiveLock = new();
    private static ProviderPrefs _active = new();
    private static int _activeVersion;

    public static ProviderPrefs Active
    {
        get { lock (ActiveLock) return _active.Clone(); }
    }

    public static int Version
    {
        get { lock (ActiveLock) return _activeVersion; }
    }

    public static void SetActive(ProviderPrefs prefs)
    {
        lock (ActiveLock)
        {
            if (_active.Equals(prefs)) return;
            _active = prefs.Clone();
            _activeVersion++;
        }
    }

    // ------------------------------------------------------------------ sync JSON & 3-way merge

    public JsonObject ToJson()
    {
        var providers = new JsonObject();
        foreach (var (k, v) in ProviderNames.OrderBy(p => p.Key, StringComparer.Ordinal))
            providers[k] = v;
        var models = new JsonObject();
        foreach (var (k, v) in ModelNames.OrderBy(p => p.Key, StringComparer.Ordinal))
            models[k] = v;
        var hidden = new JsonArray();
        foreach (var h in Hidden.OrderBy(x => x, StringComparer.Ordinal))
            hidden.Add(h);
        var extra = new JsonObject();
        foreach (var (k, list) in Extras.OrderBy(p => p.Key, StringComparer.Ordinal))
        {
            var arr = new JsonArray();
            foreach (var item in list) arr.Add(item);
            extra[k] = arr;
        }
        return new JsonObject
        {
            ["providers"] = providers,
            ["models"] = models,
            ["hidden"] = hidden,
            ["extra"] = extra,
        };
    }

    public static ProviderPrefs FromJson(JsonNode? json)
    {
        var prefs = new ProviderPrefs();
        if (json is not JsonObject obj) return prefs;
        if (obj.Obj("providers") is { } providers)
        {
            foreach (var (k, v) in providers)
                if (J.AsString(v) is { Length: > 0 } name) prefs.ProviderNames[k] = name;
        }
        if (obj.Obj("models") is { } models)
        {
            foreach (var (k, v) in models)
                if (J.AsString(v) is { Length: > 0 } name) prefs.ModelNames[k] = name;
        }
        if (obj.Arr("hidden") is { } hidden)
        {
            foreach (var item in hidden)
                if (J.AsString(item) is { Length: > 0 } key) prefs.Hidden.Add(key);
        }
        if (obj.Obj("extra") is { } extra)
        {
            foreach (var (k, v) in extra)
            {
                if (v is not JsonArray arr) continue;
                var list = arr.Select(J.AsString).OfType<string>().Where(s => s.Length > 0).ToList();
                if (list.Count > 0) prefs.Extras[k] = list;
            }
        }
        return prefs;
    }

    private Dictionary<string, string> Flatten()
    {
        var flat = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var (k, v) in ProviderNames) flat["p\0" + k] = v;
        foreach (var (k, v) in ModelNames) flat["m\0" + k] = v;
        foreach (var k in Hidden) flat["h\0" + k] = "1";
        foreach (var (provider, list) in Extras)
            for (var i = 0; i < list.Count; i++)
                flat[$"x\0{provider}\0{list[i]}"] = i.ToString(System.Globalization.CultureInfo.InvariantCulture);
        return flat;
    }

    private static ProviderPrefs FromFlat(Dictionary<string, string> flat, ProviderPrefs[] order)
    {
        var prefs = new ProviderPrefs();
        var extraRows = new Dictionary<string, List<(int Order, string Model)>>(StringComparer.Ordinal);
        foreach (var (key, value) in flat)
        {
            var parts = key.Split('\0');
            if (parts.Length < 2) continue;
            switch (parts[0])
            {
                case "p": prefs.ProviderNames[parts[1]] = value; break;
                case "m": prefs.ModelNames[parts[1]] = value; break;
                case "h": prefs.Hidden.Add(parts[1]); break;
                case "x" when parts.Length == 3:
                    if (!extraRows.TryGetValue(parts[1], out var rows))
                    {
                        rows = [];
                        extraRows[parts[1]] = rows;
                    }
                    rows.Add((int.TryParse(value, out var n) ? n : 0, parts[2]));
                    break;
            }
        }
        foreach (var (provider, rows) in extraRows)
        {
            var known = order.SelectMany(o => o.ExtraModels(provider)).ToList();
            rows.Sort((a, b) =>
            {
                var ia = known.IndexOf(a.Model);
                var ib = known.IndexOf(b.Model);
                if (ia < 0) ia = int.MaxValue;
                if (ib < 0) ib = int.MaxValue;
                if (ia != ib) return ia.CompareTo(ib);
                var ord = a.Order.CompareTo(b.Order);
                return ord != 0 ? ord : StringComparer.Ordinal.Compare(a.Model, b.Model);
            });
            prefs.Extras[provider] = [.. rows.Select(r => r.Model)];
        }
        return prefs;
    }

    public static ProviderPrefs Merged(ProviderPrefs local, ProviderPrefs remote, ProviderPrefs? basePrefs, TileSyncMerge merge)
    {
        switch (merge)
        {
            case TileSyncMerge.Replace:
                return remote.Clone();
            case TileSyncMerge.FirstContact:
            {
                var flat = remote.Flatten();
                foreach (var (k, v) in local.Flatten()) flat[k] = v;
                return FromFlat(flat, [local, remote]);
            }
            default: // Rebase
            {
                var mine = local.Flatten();
                var theirs = remote.Flatten();
                var before = (basePrefs ?? new ProviderPrefs()).Flatten();
                var keys = new HashSet<string>(mine.Keys, StringComparer.Ordinal);
                keys.UnionWith(theirs.Keys);
                keys.UnionWith(before.Keys);
                var merged = new Dictionary<string, string>(StringComparer.Ordinal);
                foreach (var key in keys)
                {
                    var hasMine = mine.TryGetValue(key, out var mv);
                    var hasBefore = before.TryGetValue(key, out var bv);
                    var mineChanged = hasMine != hasBefore || (hasMine && mv != bv);
                    if (mineChanged)
                    {
                        if (hasMine && mv != null) merged[key] = mv;
                    }
                    else if (theirs.TryGetValue(key, out var tv))
                    {
                        merged[key] = tv;
                    }
                }
                return FromFlat(merged, [local, remote]);
            }
        }
    }

    // ------------------------------------------------------------------ equality

    public bool Equals(ProviderPrefs? other)
    {
        if (other is null) return false;
        if (ReferenceEquals(this, other)) return true;
        if (ProviderNames.Count != other.ProviderNames.Count
            || ModelNames.Count != other.ModelNames.Count
            || Hidden.Count != other.Hidden.Count
            || Extras.Count != other.Extras.Count) return false;
        foreach (var (k, v) in ProviderNames)
            if (!other.ProviderNames.TryGetValue(k, out var ov) || ov != v) return false;
        foreach (var (k, v) in ModelNames)
            if (!other.ModelNames.TryGetValue(k, out var ov) || ov != v) return false;
        if (!Hidden.SetEquals(other.Hidden)) return false;
        foreach (var (k, v) in Extras)
            if (!other.Extras.TryGetValue(k, out var ov) || !v.SequenceEqual(ov, StringComparer.Ordinal)) return false;
        return true;
    }

    public override bool Equals(object? obj) => obj is ProviderPrefs p && Equals(p);

    public override int GetHashCode() =>
        HashCode.Combine(ProviderNames.Count, ModelNames.Count, Hidden.Count, Extras.Count);
}

/// Per-account disk store for `ProviderPrefs` (`HermesKit/Settings/ProviderPrefs.swift` `ProviderPrefsStore`).
public sealed class ProviderPrefsStore
{
    public static event Action<string>? ActiveChanged;

    private readonly string _directory;
    private readonly object _lock = new();
    private string _accountId = "";
    private ProviderPrefs _current = new();
    private bool _startedEmpty = true;

    public event Action? Changed;

    public ProviderPrefsStore(string directory)
    {
        _directory = directory;
    }

    public string AccountId { get { lock (_lock) return _accountId; } }
    public bool StartedEmpty { get { lock (_lock) return _startedEmpty; } }
    public ProviderPrefs Current { get { lock (_lock) return _current.Clone(); } }

    public void Load(string accountId)
    {
        ProviderPrefs loaded;
        bool startedEmpty;
        lock (_lock)
        {
            _accountId = accountId;
            var path = FilePath(accountId);
            if (!string.IsNullOrEmpty(accountId) && File.Exists(path))
            {
                try
                {
                    loaded = ProviderPrefs.FromJson(J.Parse(File.ReadAllText(path)));
                    startedEmpty = false;
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    loaded = new ProviderPrefs();
                    startedEmpty = true;
                }
            }
            else
            {
                loaded = new ProviderPrefs();
                startedEmpty = true;
            }
            _current = loaded;
            _startedEmpty = startedEmpty;
            ProviderPrefs.SetActive(loaded);
        }
        ActiveChanged?.Invoke(accountId);
    }

    public void Update(Action<ProviderPrefs> mutate)
    {
        string accountId;
        lock (_lock)
        {
            var next = _current.Clone();
            mutate(next);
            if (next.Equals(_current)) return;
            _current = next;
            _startedEmpty = false;
            accountId = _accountId;
            ProviderPrefs.SetActive(next);
            SaveLocked(accountId, next);
        }
        Changed?.Invoke();
        ActiveChanged?.Invoke(accountId);
    }

    public void Replace(ProviderPrefs next, bool notifyLocalChange = true)
    {
        string accountId;
        lock (_lock)
        {
            if (next.Equals(_current)) return;
            _current = next.Clone();
            _startedEmpty = false;
            accountId = _accountId;
            ProviderPrefs.SetActive(_current);
            SaveLocked(accountId, _current);
        }
        if (notifyLocalChange) Changed?.Invoke();
        ActiveChanged?.Invoke(accountId);
    }

    public JsonObject SyncValue()
    {
        lock (_lock) return _current.ToJson();
    }

    public bool AdoptSynced(JsonNode? remoteJson, TileSyncMerge merge, JsonNode? baseJson = null)
    {
        var remote = ProviderPrefs.FromJson(remoteJson);
        var basePrefs = baseJson != null ? ProviderPrefs.FromJson(baseJson) : null;
        string accountId;
        bool changed;
        lock (_lock)
        {
            var merged = ProviderPrefs.Merged(_current, remote, basePrefs, merge);
            changed = !merged.Equals(_current);
            _current = merged;
            _startedEmpty = false;
            accountId = _accountId;
            ProviderPrefs.SetActive(_current);
            SaveLocked(accountId, _current);
        }
        if (changed) ActiveChanged?.Invoke(accountId);
        return changed;
    }

    public void Forget(string accountId)
    {
        var path = FilePath(accountId);
        try { if (File.Exists(path)) File.Delete(path); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        bool wasActive;
        lock (_lock)
        {
            wasActive = _accountId == accountId;
            if (wasActive)
            {
                _current = new ProviderPrefs();
                _startedEmpty = true;
                ProviderPrefs.SetActive(_current);
            }
        }
        if (wasActive) ActiveChanged?.Invoke(accountId);
    }

    private string FilePath(string accountId)
    {
        var hash = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(accountId))).ToLowerInvariant()[..16];
        return Path.Combine(_directory, hash + ".json");
    }

    private void SaveLocked(string accountId, ProviderPrefs prefs)
    {
        if (string.IsNullOrEmpty(accountId)) return;
        try
        {
            Directory.CreateDirectory(_directory);
            var path = FilePath(accountId);
            var tmp = path + ".tmp";
            File.WriteAllText(tmp, prefs.ToJson().ToJsonString());
            File.Move(tmp, path, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
