using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.Insights;
using Hermes.Core.Net;

namespace Hermes.Core.Settings;

// MARK: - Keys & Snapshots (matching NousResearch/hermes-agent v0.23.6)

public static class UiPreferencesKeys
{
    public const string FavoriteModels = "hermes.desktop.favorite-models";
    public const string VisibleModels = "hermes.desktop.visible-models";
    public const string KnownModels = "hermes.desktop.known-models";
    public const string CollapsedProviders = "hermes.desktop.collapsed-providers";
    public const string ModelPresets = "hermes.desktop.model-presets";

    public static readonly string[] ManagedModelKeys =
    [
        FavoriteModels,
        VisibleModels,
        KnownModels,
        CollapsedProviders,
        ModelPresets,
    ];

    public static readonly string[] AllowedPrefixes =
    [
        "hermes.desktop.",
        "hermes.webapp.",
    ];
}

public sealed record UiPreferencesSnapshot(
    bool Exists,
    string Generation,
    int Revision,
    IReadOnlyDictionary<string, string> Values)
{
    public static readonly UiPreferencesSnapshot Missing =
        new(false, "", 0, new Dictionary<string, string>(StringComparer.Ordinal));
}

// MARK: - Upstream-Compatible 3-Way Merge (apps/desktop/src/lib/ui-preferences/merge.ts)

public static class UiPreferencesMerge
{
    public static List<string> UnionList(IEnumerable<string> primary, IEnumerable<string> secondary)
    {
        var outList = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in primary)
            if (seen.Add(item)) outList.Add(item);
        foreach (var item in secondary)
            if (seen.Add(item)) outList.Add(item);
        return outList;
    }

    /// 3-way list rebase: preserves remote additions/removals and replays local additions/removals since `baseList`.
    public static List<string> RebaseList(
        IReadOnlyList<string> baseList,
        IReadOnlyList<string> local,
        IReadOnlyList<string> remote)
    {
        var baseSet = new HashSet<string>(baseList, StringComparer.Ordinal);
        var localSet = new HashSet<string>(local, StringComparer.Ordinal);
        var removedLocally = new HashSet<string>(baseSet.Where(x => !localSet.Contains(x)), StringComparer.Ordinal);
        var addedLocally = local.Where(x => !baseSet.Contains(x)).ToList();

        var outList = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in remote)
        {
            if (removedLocally.Contains(item)) continue;
            if (seen.Add(item)) outList.Add(item);
        }
        foreach (var item in addedLocally)
        {
            if (seen.Add(item)) outList.Add(item);
        }
        return outList;
    }

    /// 3-way record rebase: preserves remote edits/deletions while applying local changes since `baseRecord`.
    public static Dictionary<string, JsonNode> RebaseRecord(
        IReadOnlyDictionary<string, JsonNode> baseRecord,
        IReadOnlyDictionary<string, JsonNode> local,
        IReadOnlyDictionary<string, JsonNode> remote)
    {
        var outMap = new Dictionary<string, JsonNode>(StringComparer.Ordinal);
        foreach (var (k, v) in remote) outMap[k] = v.DeepClone();
        var keys = new HashSet<string>(baseRecord.Keys, StringComparer.Ordinal);
        keys.UnionWith(local.Keys);
        foreach (var key in keys)
        {
            var hadBase = baseRecord.TryGetValue(key, out var bv);
            var hadLocal = local.TryGetValue(key, out var lv);
            if (hadBase && !hadLocal)
            {
                outMap.Remove(key);
            }
            else if (hadLocal && (!hadBase || !JsonNode.DeepEquals(lv, bv)))
            {
                outMap[key] = lv!.DeepClone();
            }
        }
        return outMap;
    }

    public static string RebaseJsonString(string? baseRaw, string? localRaw, string remoteRaw)
    {
        if (localRaw == null) return remoteRaw;
        if (DecodeStringArray(remoteRaw) is { } remoteArr)
        {
            var localArr = DecodeStringArray(localRaw);
            if (localArr == null) return remoteRaw;
            var baseArr = DecodeStringArray(baseRaw);
            var merged = baseArr == null
                ? UnionList(remoteArr, localArr)
                : RebaseList(baseArr, localArr, remoteArr);
            return EncodeStringArray(merged);
        }
        if (DecodeJsonObject(remoteRaw) is { } remoteObj)
        {
            var localObj = DecodeJsonObject(localRaw);
            if (localObj == null) return remoteRaw;
            var baseObj = DecodeJsonObject(baseRaw) ?? new Dictionary<string, JsonNode>(StringComparer.Ordinal);
            var merged = RebaseRecord(baseObj, localObj, remoteObj);
            return EncodeJsonObject(merged);
        }
        return baseRaw != null && localRaw != baseRaw ? localRaw : remoteRaw;
    }

    public static List<string>? DecodeStringArray(string? raw)
    {
        if (string.IsNullOrEmpty(raw)) return null;
        if (J.Parse(raw) is not JsonArray arr) return null;
        var outList = new List<string>(arr.Count);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in arr)
        {
            if (J.AsString(item) is { Length: > 0 } s && seen.Add(s)) outList.Add(s);
        }
        return outList;
    }

    public static string EncodeStringArray(IEnumerable<string> items)
    {
        var arr = new JsonArray();
        foreach (var item in items) arr.Add(item);
        return arr.ToJsonString();
    }

    public static HashSet<string>? DecodeVisibilitySet(string? raw)
    {
        var arr = DecodeStringArray(raw);
        return arr == null ? null : new HashSet<string>(arr, StringComparer.Ordinal);
    }

    public static Dictionary<string, JsonNode>? DecodeJsonObject(string? raw)
    {
        if (string.IsNullOrEmpty(raw)) return null;
        if (J.Parse(raw) is not JsonObject obj) return null;
        var map = new Dictionary<string, JsonNode>(StringComparer.Ordinal);
        foreach (var (k, v) in obj)
            if (v != null) map[k] = v.DeepClone();
        return map;
    }

    public static string EncodeJsonObject(IReadOnlyDictionary<string, JsonNode> map)
    {
        var obj = new JsonObject();
        foreach (var (k, v) in map.OrderBy(kv => kv.Key, StringComparer.Ordinal))
            obj[k] = v.DeepClone();
        return obj.ToJsonString();
    }
}

// MARK: - Desktop Model Visibility <-> HQ ProviderPrefs Translation

/// Exact port of `apps/desktop/src/store/model-visibility.ts`.
public static class DesktopModelVisibility
{
    public static string ProviderSentinel(string provider) => $"{provider}::";

    public static List<string> CollapseModelFamilies(IReadOnlyList<string> models)
    {
        var set = new HashSet<string>(models, StringComparer.Ordinal);
        var outList = new List<string>(models.Count);
        foreach (var id in models)
        {
            if (id.EndsWith("-fast", StringComparison.OrdinalIgnoreCase) && id.Length > 5)
            {
                var baseId = id[..^5];
                if (set.Contains(baseId)) continue;
            }
            outList.Add(id);
        }
        return outList;
    }

    public static string CanonicalFamilyId(string modelId, IReadOnlySet<string> providerModels)
    {
        if (modelId.EndsWith("-fast", StringComparison.OrdinalIgnoreCase) && modelId.Length > 5)
        {
            var baseId = modelId[..^5];
            if (providerModels.Contains(baseId)) return baseId;
        }
        return modelId;
    }

    public static (HashSet<string> Visible, HashSet<string> Known) ResolveVisibleKeys(
        IReadOnlyList<ModelProviderRow> providers,
        HashSet<string>? storedVisible,
        HashSet<string>? storedKnown)
    {
        var collapsedByProvider = new List<(string Slug, List<string> Models)>(providers.Count);
        var allCurrentKeys = new HashSet<string>(StringComparer.Ordinal);
        foreach (var row in providers)
        {
            var collapsed = CollapseModelFamilies(row.Models);
            collapsedByProvider.Add((row.Slug, collapsed));
            foreach (var model in collapsed) allCurrentKeys.Add(ModelPrefs.Key(row.Slug, model));
        }

        if (storedVisible == null)
            return (allCurrentKeys, allCurrentKeys);

        var known = storedKnown != null ? new HashSet<string>(storedKnown, StringComparer.Ordinal) : new HashSet<string>(StringComparer.Ordinal);
        if (storedKnown == null)
        {
            foreach (var (slug, models) in collapsedByProvider)
            {
                var providerPrefix = slug + "::";
                var hasEntry = storedVisible.Any(k => k == providerPrefix || k.StartsWith(providerPrefix, StringComparison.Ordinal));
                if (!hasEntry) continue;
                foreach (var model in models) known.Add(ModelPrefs.Key(slug, model));
            }
        }

        var visible = new HashSet<string>(StringComparer.Ordinal);
        foreach (var key in storedVisible)
        {
            if (key.EndsWith("::", StringComparison.Ordinal) || allCurrentKeys.Contains(key))
                visible.Add(key);
        }
        foreach (var key in allCurrentKeys)
        {
            if (!known.Contains(key))
            {
                var sep = key.IndexOf("::", StringComparison.Ordinal);
                var slug = sep > 0 ? key[..sep] : "";
                if (!storedVisible.Contains(ProviderSentinel(slug))) visible.Add(key);
            }
        }

        var updatedKnown = new HashSet<string>(known, StringComparer.Ordinal);
        updatedKnown.UnionWith(allCurrentKeys);
        return (visible, updatedKnown);
    }

    /// Applies Desktop `visible-models` / `known-models` onto `ProviderPrefs` while preserving HQ-only renames & extras.
    public static void ApplyToProviderPrefs(
        HashSet<string>? visible,
        HashSet<string>? known,
        HashSet<string>? previousVisible,
        IReadOnlyList<ModelProviderRow> providers,
        ProviderPrefs prefs)
    {
        if (providers.Count == 0) return;
        if (visible == null)
        {
            if (previousVisible != null)
            {
                foreach (var row in providers)
                {
                    prefs.SetOff(false, row.Slug);
                    prefs.SetHidden(false, row.Slug, row.Models);
                }
            }
            return;
        }

        var (resolved, _) = ResolveVisibleKeys(providers, visible, known);
        foreach (var row in providers)
        {
            var sentinel = ProviderSentinel(row.Slug);
            var collapsed = CollapseModelFamilies(row.Models);
            if (resolved.Contains(sentinel))
            {
                prefs.SetOff(true, row.Slug);
                continue;
            }
            prefs.SetOff(false, row.Slug);
            var modelSet = new HashSet<string>(row.Models, StringComparer.Ordinal);
            var visibleFamilies = new HashSet<string>(StringComparer.Ordinal);
            foreach (var model in collapsed)
                if (resolved.Contains(ModelPrefs.Key(row.Slug, model))) visibleFamilies.Add(model);

            if (collapsed.Count > 0 && visibleFamilies.Count == 0)
            {
                prefs.SetOff(true, row.Slug);
                continue;
            }
            foreach (var model in row.Models)
            {
                var family = CanonicalFamilyId(model, modelSet);
                prefs.SetHidden(!visibleFamilies.Contains(family), row.Slug, model);
            }
        }
    }

    /// Exports HQ `ProviderPrefs` visibility state back into Desktop `visible-models` & `known-models` sets,
    /// preserving keys for providers absent from `providers`.
    public static (HashSet<string>? Visible, HashSet<string>? Known) ExportFromProviderPrefs(
        ProviderPrefs prefs,
        IReadOnlyList<ModelProviderRow> providers,
        HashSet<string>? existingVisible,
        HashSet<string>? existingKnown)
    {
        if (providers.Count == 0) return (existingVisible, existingKnown);

        var knownSlugs = new HashSet<string>(providers.Select(r => r.Slug), StringComparer.Ordinal);
        var nextVisible = new HashSet<string>(StringComparer.Ordinal);
        var nextKnown = new HashSet<string>(existingKnown ?? [], StringComparer.Ordinal);

        if (existingVisible != null)
        {
            foreach (var entry in existingVisible)
            {
                var sep = entry.IndexOf("::", StringComparison.Ordinal);
                if (sep <= 0) continue;
                var slug = entry[..sep];
                if (!knownSlugs.Contains(slug)) nextVisible.Add(entry);
            }
        }

        var anyHiddenOrOff = false;
        foreach (var row in providers)
        {
            var collapsed = CollapseModelFamilies(row.Models);
            foreach (var model in collapsed) nextKnown.Add(ModelPrefs.Key(row.Slug, model));

            if (prefs.IsOff(row.Slug))
            {
                anyHiddenOrOff = true;
                nextVisible.Add(ProviderSentinel(row.Slug));
                continue;
            }
            var shown = new List<string>();
            foreach (var model in collapsed)
            {
                if (prefs.IsHidden(row.Slug, model)) anyHiddenOrOff = true;
                else shown.Add(ModelPrefs.Key(row.Slug, model));
            }
            if (shown.Count == 0 && collapsed.Count > 0)
            {
                anyHiddenOrOff = true;
                nextVisible.Add(ProviderSentinel(row.Slug));
            }
            else
            {
                foreach (var k in shown) nextVisible.Add(k);
            }
        }

        if (!anyHiddenOrOff && existingVisible == null)
            return (null, existingKnown);

        return (nextVisible, nextKnown);
    }
}

// MARK: - Local File Store (byte-compatible with hermes_cli/ui_preferences.py & electron/ui-preferences.ts)

public sealed class UiPreferencesFileException(string message) : Exception(message);

public static class UiPreferencesFileStore
{
    public const string FileName = "ui-preferences.json";
    public const int MaxKeyChars = 256;
    public const int MaxValueChars = 65_536;
    public const int MaxKeys = 128;
    public const int MaxTotalChars = 262_144;

    private static readonly TimeSpan LockWait = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan LockStale = TimeSpan.FromSeconds(10);
    private const int LockPollMs = 20;
    private static readonly object ProcessLock = new();

    public readonly record struct FileStat(long LastWriteUtcTicks, long Size);

    /// Resolves `<HERMES_ROOT>/ui-preferences.json` from `HERMES_HOME` or `%USERPROFILE%\.hermes`.
    public static string DefaultStoreFile()
    {
        var env = Environment.GetEnvironmentVariable("HERMES_HOME")?.Trim();
        var root = !string.IsNullOrEmpty(env)
            ? env
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".hermes");
        return StoreFile(root);
    }

    /// Resolves `ui-preferences.json` for a Hermes root or profile directory (following upstream's rule that
    /// `<root>/profiles/<name>` shares `<root>/ui-preferences.json`).
    public static string StoreFile(string directoryOrFile)
    {
        var full = Path.GetFullPath(directoryOrFile.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
        if (string.Equals(Path.GetFileName(full), FileName, StringComparison.OrdinalIgnoreCase))
            return full;
        var parent = Path.GetDirectoryName(full);
        if (!string.IsNullOrEmpty(parent)
            && string.Equals(Path.GetFileName(parent), "profiles", StringComparison.OrdinalIgnoreCase))
        {
            var grandParent = Path.GetDirectoryName(parent);
            if (!string.IsNullOrEmpty(grandParent)) full = grandParent;
        }
        return Path.Combine(full, FileName);
    }

    public static FileStat? Stat(string filePath)
    {
        try
        {
            var info = new FileInfo(filePath);
            if (!info.Exists) return null;
            return new FileStat(info.LastWriteTimeUtc.Ticks, info.Length);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    public static UiPreferencesSnapshot Read(string filePath) => ReadRaw(filePath).Snapshot;

    private static (UiPreferencesSnapshot Snapshot, bool Corrupt) ReadRaw(string filePath)
    {
        byte[] bytes;
        try
        {
            bytes = File.ReadAllBytes(filePath);
        }
        catch (FileNotFoundException)
        {
            return (UiPreferencesSnapshot.Missing, false);
        }
        catch (DirectoryNotFoundException)
        {
            return (UiPreferencesSnapshot.Missing, false);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new UiPreferencesFileException("busy: " + e.Message);
        }

        // Strip UTF-8 BOM if present.
        var text = (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
            ? Encoding.UTF8.GetString(bytes, 3, bytes.Length - 3)
            : Encoding.UTF8.GetString(bytes);

        if (J.Parse(text) is not JsonObject parsed)
            return (UiPreferencesSnapshot.Missing, true);

        var revision = (int)(parsed.Int("revision") ?? 0);
        var generation = parsed.Str("generation") ?? "";
        var values = new Dictionary<string, string>(StringComparer.Ordinal);
        if (parsed.Obj("values") is { } rawValues)
        {
            foreach (var (k, v) in rawValues)
                if (J.AsString(v) is { } s) values[k] = s;
        }
        return (new UiPreferencesSnapshot(true, generation, revision, values), false);
    }

    /// Merges `changes` per key (`null` deletes; `seed == true` only inserts absent keys) under the shared
    /// `<store>.lock` directory lock and replaces atomically. Preserves all unrelated keys untouched.
    public static UiPreferencesSnapshot Write(
        IReadOnlyDictionary<string, string?> changes,
        bool seed,
        string filePath)
    {
        foreach (var (key, value) in changes)
        {
            if (key.Length > MaxKeyChars || !UiPreferencesKeys.AllowedPrefixes.Any(p => key.StartsWith(p, StringComparison.Ordinal)))
                throw new UiPreferencesFileException($"invalid key: {key}");
            if (value != null && value.Length > MaxValueChars)
                throw new UiPreferencesFileException($"value too large: {key}");
        }

        var dir = Path.GetDirectoryName(filePath)!;
        Directory.CreateDirectory(dir);

        return WithStoreLock(filePath, stillOurs =>
        {
            var (current, corrupt) = ReadRaw(filePath);
            var values = new Dictionary<string, string>(current.Values, StringComparer.Ordinal);
            foreach (var (key, value) in changes)
            {
                if (seed)
                {
                    if (value != null && !values.ContainsKey(key)) values[key] = value;
                }
                else if (value != null)
                {
                    values[key] = value;
                }
                else
                {
                    values.Remove(key);
                }
            }

            var totalChars = values.Sum(kv => kv.Key.Length + kv.Value.Length);
            if (values.Count > MaxKeys || totalChars > MaxTotalChars)
                throw new UiPreferencesFileException("store full");

            if (DictionariesEqual(values, current.Values) && (current.Exists || values.Count == 0))
                return current;

            var revision = current.Revision + 1;
            var generation = string.IsNullOrEmpty(current.Generation) ? RandomHex(8) : current.Generation;
            if (!stillOurs()) throw new UiPreferencesFileException("lock lost");

            if (corrupt)
            {
                var ms = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                var backup = Path.Combine(dir, $"{Path.GetFileName(filePath)}.corrupt-{ms}");
                try { File.Copy(filePath, backup, overwrite: true); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }

            var valsObj = new JsonObject();
            foreach (var (k, v) in values.OrderBy(kv => kv.Key, StringComparer.Ordinal))
                valsObj[k] = v;
            var payload = new JsonObject
            {
                ["generation"] = generation,
                ["revision"] = revision,
                ["values"] = valsObj,
                ["version"] = 1,
            };
            var encoded = payload.ToJsonString();
            var tmp = Path.Combine(dir, $".{Path.GetFileName(filePath)}.tmp-{RandomHex(6)}");
            File.WriteAllText(tmp, encoded, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
            try
            {
                File.Move(tmp, filePath, overwrite: true);
            }
            catch
            {
                try { File.Delete(tmp); } catch { }
                throw;
            }
            return new UiPreferencesSnapshot(true, generation, revision, values);
        });
    }

    private static bool DictionariesEqual(IReadOnlyDictionary<string, string> a, IReadOnlyDictionary<string, string> b)
    {
        if (a.Count != b.Count) return false;
        foreach (var (k, v) in a)
            if (!b.TryGetValue(k, out var bv) || bv != v) return false;
        return true;
    }

    private static T WithStoreLock<T>(string filePath, Func<Func<bool>, T> body)
    {
        var lockDir = filePath + ".lock";
        var ownerFile = Path.Combine(lockDir, "owner");
        var token = $"{Environment.ProcessId}-{RandomHex(8)}";
        var deadline = DateTimeOffset.UtcNow + LockWait;

        bool Owns()
        {
            try { return File.Exists(ownerFile) && File.ReadAllText(ownerFile) == token; }
            catch { return false; }
        }

        void BreakIfStale()
        {
            try
            {
                if (!Directory.Exists(lockDir)) return;
                var mtime = Directory.GetLastWriteTimeUtc(lockDir);
                if (DateTime.UtcNow - mtime <= LockStale) return;
                try { File.Delete(ownerFile); } catch { }
                try { Directory.Delete(lockDir, recursive: false); } catch { }
            }
            catch { }
        }

        lock (ProcessLock)
        {
            while (true)
            {
                var created = TryCreateDirectoryAtomic(lockDir, out var alreadyExists);
                if (created) break;
                if (alreadyExists)
                {
                    BreakIfStale();
                    if (DateTimeOffset.UtcNow > deadline)
                        throw new UiPreferencesFileException("busy: lock timeout");
                    Thread.Sleep(LockPollMs);
                    continue;
                }
                throw new UiPreferencesFileException("busy: lock create failed");
            }
            try
            {
                File.WriteAllText(ownerFile, token, new UTF8Encoding(false));
                return body(Owns);
            }
            finally
            {
                if (Owns())
                {
                    try { File.Delete(ownerFile); } catch { }
                    try { Directory.Delete(lockDir, recursive: false); } catch { }
                }
            }
        }
    }

    /// Creates a directory atomically: returns true ONLY if this call created it (sets `alreadyExists` on EEXIST).
    private static bool TryCreateDirectoryAtomic(string path, out bool alreadyExists)
    {
        if (OperatingSystem.IsWindows())
        {
            if (CreateDirectoryW(path, IntPtr.Zero))
            {
                alreadyExists = false;
                return true;
            }
            alreadyExists = Marshal.GetLastWin32Error() == 183; // ERROR_ALREADY_EXISTS
            return false;
        }
        else
        {
            if (UnixMkdir(path, 0x1C0 /* 0700 */) == 0)
            {
                alreadyExists = false;
                return true;
            }
            var err = Marshal.GetLastPInvokeError();
            alreadyExists = err == 17; // EEXIST on Linux & macOS
            return false;
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateDirectoryW(string lpPathName, IntPtr lpSecurityAttributes);

    [DllImport("libc", EntryPoint = "mkdir", SetLastError = true)]
    private static extern int UnixMkdir(string pathname, uint mode);

    private static string RandomHex(int bytes)
    {
        Span<byte> raw = stackalloc byte[bytes];
        RandomNumberGenerator.Fill(raw);
        return Convert.ToHexString(raw).ToLowerInvariant();
    }
}

// MARK: - Channel Abstraction

public enum UiPreferencesChannelFailure { Unsupported, Unauthorized, Busy, Failed }

public sealed class UiPreferencesChannelException(UiPreferencesChannelFailure kind, string? message = null)
    : Exception(message ?? kind.ToString())
{
    public UiPreferencesChannelFailure Kind { get; } = kind;
}

public interface IUiPreferencesChannel
{
    string ChannelId { get; }
    Task<UiPreferencesSnapshot> ReadAsync(CancellationToken ct = default);
    Task<UiPreferencesSnapshot> PatchAsync(IReadOnlyDictionary<string, string?> values, bool seed, CancellationToken ct = default);
    UiPreferencesFileStore.FileStat? QuickStat();
}

/// Syncs with `/api/ui-preferences` on gateways where the Webapp surface is mounted (Hermes Cloud & Webapp-enabled
/// self-hosted gateways). Automatically marks itself unsupported on 404/405/501.
public sealed class GatewayUiPreferencesChannel : IUiPreferencesChannel
{
    public delegate Task<HttpAnswer> SendHttp(HttpMethod method, string path, JsonNode? body, TimeSpan timeout, CancellationToken ct);

    private readonly SendHttp _send;
    public string ChannelId { get; }

    public GatewayUiPreferencesChannel(GatewaySession session)
        : this(session.Account.Key, (m, p, b, t, ct) => session.SendAsync(m, p, null, b, t, ct: ct)) { }

    public GatewayUiPreferencesChannel(string accountKey, SendHttp send)
    {
        ChannelId = "http:" + accountKey;
        _send = send;
    }

    public UiPreferencesFileStore.FileStat? QuickStat() => null;

    public async Task<UiPreferencesSnapshot> ReadAsync(CancellationToken ct = default)
    {
        var answer = await _send(HttpMethod.Get, "/api/ui-preferences", null, TimeSpan.FromSeconds(15), ct);
        return ParseResponse(answer);
    }

    public async Task<UiPreferencesSnapshot> PatchAsync(IReadOnlyDictionary<string, string?> values, bool seed, CancellationToken ct = default)
    {
        var obj = new JsonObject();
        foreach (var (k, v) in values) obj[k] = v == null ? null : JsonValue.Create(v);
        var body = new JsonObject { ["values"] = obj, ["seed"] = seed };
        var answer = await _send(HttpMethod.Patch, "/api/ui-preferences", body, TimeSpan.FromSeconds(15), ct);
        return ParseResponse(answer);
    }

    private static UiPreferencesSnapshot ParseResponse(HttpAnswer answer)
    {
        if (answer.Status is 404 or 405 or 501)
            throw new UiPreferencesChannelException(UiPreferencesChannelFailure.Unsupported);
        if (answer.Status is 401 or 403)
            throw new UiPreferencesChannelException(UiPreferencesChannelFailure.Unauthorized);
        if (answer.Status is 409 or 423 or 503)
            throw new UiPreferencesChannelException(UiPreferencesChannelFailure.Busy);
        if (!answer.Ok)
            throw new UiPreferencesChannelException(UiPreferencesChannelFailure.Failed, $"HTTP {answer.Status}");
        if (answer.Json is not JsonObject root)
            throw new UiPreferencesChannelException(UiPreferencesChannelFailure.Failed, "non-JSON body");
        var exists = root.Bool("exists") ?? true;
        var generation = root.Str("generation") ?? "";
        var revision = (int)(root.Int("revision") ?? 0);
        var values = new Dictionary<string, string>(StringComparer.Ordinal);
        if (root.Obj("values") is { } raw)
        {
            foreach (var (k, v) in raw)
                if (J.AsString(v) is { } s) values[k] = s;
        }
        return new UiPreferencesSnapshot(exists, generation, revision, values);
    }
}

/// Syncs directly with a local Hermes Desktop `ui-preferences.json` on disk (`~/.hermes/ui-preferences.json`).
public sealed class LocalUiPreferencesChannel : IUiPreferencesChannel
{
    public string FilePath { get; }
    public string ChannelId => "file:" + FilePath;

    public LocalUiPreferencesChannel(string? fileOrRootPath = null)
    {
        FilePath = string.IsNullOrEmpty(fileOrRootPath)
            ? UiPreferencesFileStore.DefaultStoreFile()
            : UiPreferencesFileStore.StoreFile(fileOrRootPath);
    }

    public UiPreferencesFileStore.FileStat? QuickStat() => UiPreferencesFileStore.Stat(FilePath);

    public Task<UiPreferencesSnapshot> ReadAsync(CancellationToken ct = default) =>
        Task.Run(() =>
        {
            try { return UiPreferencesFileStore.Read(FilePath); }
            catch (UiPreferencesFileException e) { throw new UiPreferencesChannelException(UiPreferencesChannelFailure.Busy, e.Message); }
        }, ct);

    public Task<UiPreferencesSnapshot> PatchAsync(IReadOnlyDictionary<string, string?> values, bool seed, CancellationToken ct = default) =>
        Task.Run(() =>
        {
            try { return UiPreferencesFileStore.Write(values, seed, FilePath); }
            catch (UiPreferencesFileException e) { throw new UiPreferencesChannelException(UiPreferencesChannelFailure.Busy, e.Message); }
        }, ct);
}

// MARK: - Gateway `ui_meta` Sync for Model Prefs & Provider Prefs (Cross-Device HQ <-> Mac/iOS/Windows)

/// Wire-compatible with Swift `GatewaySync` + `SettingsSync` (`hermes-hq-sync.settings`) and
/// `ProviderPrefsStore` (`hermes-hq-sync.providers`). Syncs model favorites, folded providers,
/// presets, recents, favorite commands, and provider visibility/renames between Windows, Mac, and iOS
/// while preserving every unrelated setting key in `hermes-hq-sync.settings` untouched.
public sealed class ModelPrefsGatewaySync : IDisposable
{
    public const string SettingsDoc = "settings";
    public const string ProvidersDoc = "providers";
    public const string AccountToken = "{account}";

    private static readonly (string WebKey, bool AsJsonData)[] SyncedModelKeys =
    [
        (ModelPrefs.FavoritesKey, true),
        (ModelPrefs.PresetsKey, true),
        (ModelPrefs.RecentsKey, true),
        (ModelPrefs.FoldedKey, false),
        (ModelPrefs.CommandFavoritesKey, false),
    ];

    private readonly TileSync.Rpc _rpc;
    private readonly string _accountId;
    private readonly ModelPrefs _modelPrefs;
    private readonly ProviderPrefsStore _providerPrefs;
    private readonly string? _statePath;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private readonly object _debounceLock = new();
    private CancellationTokenSource? _debounceCts;
    private JsonObject _state;
    private Dictionary<string, double> _stamps;
    private Dictionary<string, JsonNode?> _lastLocal;
    private bool _adopting;
    private bool _disposed;

    public Func<double> NowMs { get; set; } = () => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
    public TimeSpan Debounce { get; set; } = TimeSpan.FromMilliseconds(1500);
    public bool CantWrite { get; private set; }
    public int Writes { get; private set; }

    public event Action? Adopted;

    public ModelPrefsGatewaySync(
        TileSync.Rpc rpc,
        string accountId,
        ModelPrefs modelPrefs,
        ProviderPrefsStore providerPrefs,
        string? statePath = null)
    {
        _rpc = rpc;
        _accountId = accountId;
        _modelPrefs = modelPrefs;
        _providerPrefs = providerPrefs;
        _statePath = statePath;
        _state = (statePath != null && File.Exists(statePath) ? J.Parse(File.ReadAllText(statePath)) as JsonObject : null) ?? [];
        if (_providerPrefs.StartedEmpty) _state.Remove(ProvidersDoc);
        _stamps = ReadStamps(_state.Obj("stamps"));
        _lastLocal = SnapshotLocalEncoded();
        foreach (var (k, v) in _lastLocal)
            if (v != null && !_stamps.ContainsKey(k)) _stamps[k] = 1; // unstamped sentinel (matches SettingsSync.unstamped)

        ModelPrefs.Changed += OnModelPrefsChanged;
        _providerPrefs.Changed += OnProviderPrefsChanged;
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        ModelPrefs.Changed -= OnModelPrefsChanged;
        _providerPrefs.Changed -= OnProviderPrefsChanged;
        lock (_debounceLock)
        {
            _debounceCts?.Cancel();
            _debounceCts?.Dispose();
            _debounceCts = null;
        }
    }

    public static void ForgetState(string statePath)
    {
        try { if (File.Exists(statePath)) File.Delete(statePath); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private void OnModelPrefsChanged(string accountId)
    {
        if (_adopting || _disposed || accountId != _accountId) return;
        ScanLocalSettingsAndSchedule();
    }

    private void OnProviderPrefsChanged()
    {
        if (_adopting || _disposed) return;
        CantWrite = false;
        SetDoc(ProvidersDoc, pending: true);
        SchedulePush();
    }

    public void MarkLocalChanged()
    {
        if (_adopting || _disposed) return;
        ScanLocalSettings();
        CantWrite = false;
        SetDoc(SettingsDoc, pending: true);
        SetDoc(ProvidersDoc, pending: true);
        SchedulePush();
    }

    private void ScanLocalSettingsAndSchedule()
    {
        if (ScanLocalSettings())
        {
            CantWrite = false;
            SetDoc(SettingsDoc, pending: true);
            SchedulePush();
        }
    }

    private bool ScanLocalSettings()
    {
        var next = SnapshotLocalEncoded();
        var changed = false;
        var now = NowMs();
        foreach (var (key, nextVal) in next)
        {
            _lastLocal.TryGetValue(key, out var prevVal);
            if (!JsonNode.DeepEquals(nextVal, prevVal))
            {
                _stamps.TryGetValue(key, out var prevStamp);
                _stamps[key] = Math.Max(now, prevStamp + 1);
                changed = true;
            }
        }
        if (changed)
        {
            _lastLocal = next;
            PersistStamps();
        }
        return changed;
    }

    public void SchedulePush(TimeSpan? delay = null)
    {
        if (_adopting || _disposed) return;
        CancellationToken token;
        lock (_debounceLock)
        {
            _debounceCts?.Cancel();
            _debounceCts?.Dispose();
            _debounceCts = new CancellationTokenSource();
            token = _debounceCts.Token;
        }
        var wait = delay ?? Debounce;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(wait, token).ConfigureAwait(false);
                if (!token.IsCancellationRequested && !_disposed)
                    await SyncAsync(token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) { }
            catch (Exception) { }
        });
    }

    public async Task<bool> SyncAsync(CancellationToken ct = default)
    {
        if (_disposed) return false;
        ScanLocalSettings();
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var row = await ReadDefaultRowAsync(ct).ConfigureAwait(false);
            if (row == null) return false;
            var changed = Pull(row);
            if ((Pending(SettingsDoc) || Pending(ProvidersDoc)) && !CantWrite)
                await PublishAsync(row, ct).ConfigureAwait(false);
            if (changed) Adopted?.Invoke();
            return changed;
        }
        finally
        {
            _gate.Release();
        }
    }

    public Task FlushNowAsync(CancellationToken ct = default) => SyncAsync(ct);

    private async Task<JsonNode?> ReadDefaultRowAsync(CancellationToken ct)
    {
        var list = await _rpc("profiles.list", new JsonObject { ["include_sessions"] = false }, TimeSpan.FromSeconds(20), ct).ConfigureAwait(false);
        var rows = list.Arr("profiles")?.OfType<JsonNode>().ToList() ?? [];
        return rows.FirstOrDefault(r => r.Str("name") == "default") ?? rows.FirstOrDefault(r => r.Bool("is_default") == true);
    }

    private bool Pull(JsonNode row)
    {
        var changed = false;
        var uiMeta = row.Obj("ui_meta");

        // 1. Settings document (model keys only; preserve unrelated keys)
        var settingsEnv = TileSync.Envelope.From(uiMeta?.Get(TileSync.KeyPrefix + SettingsDoc));
        if (settingsEnv == null)
        {
            if (_lastLocal.Values.Any(v => v != null) && !Pending(SettingsDoc))
                SetDoc(SettingsDoc, pending: true);
        }
        else if (settingsEnv.At > Base(SettingsDoc) && !Pending(SettingsDoc))
        {
            var merge = Base(SettingsDoc) == 0 ? TileSyncMerge.FirstContact : TileSyncMerge.Replace;
            var (adopted, needPush) = AdoptSettings(settingsEnv.Data, merge, Known(SettingsDoc));
            changed |= adopted;
            SetDoc(SettingsDoc, baseAt: settingsEnv.At, pending: needPush, known: settingsEnv.Data);
        }

        // 2. Providers document
        var providersEnv = TileSync.Envelope.From(uiMeta?.Get(TileSync.KeyPrefix + ProvidersDoc));
        if (providersEnv == null)
        {
            if (!_providerPrefs.Current.IsEmpty && !Pending(ProvidersDoc))
                SetDoc(ProvidersDoc, pending: true);
        }
        else if (providersEnv.At > Base(ProvidersDoc) && !Pending(ProvidersDoc))
        {
            var merge = Base(ProvidersDoc) == 0 ? TileSyncMerge.FirstContact : TileSyncMerge.Replace;
            _adopting = true;
            bool adopted;
            try { adopted = _providerPrefs.AdoptSynced(providersEnv.Data, merge, Known(ProvidersDoc)); }
            finally { _adopting = false; }
            changed |= adopted;
            var localVal = _providerPrefs.SyncValue();
            SetDoc(ProvidersDoc, baseAt: providersEnv.At, pending: !JsonNode.DeepEquals(localVal, providersEnv.Data), known: providersEnv.Data);
        }

        return changed;
    }

    private async Task PublishAsync(JsonNode row, CancellationToken ct)
    {
        var profileName = row.Str("name") ?? "default";
        var supportsSwap = row.Obj("ui_meta_revisions") != null;
        var uiMeta = row.Obj("ui_meta");
        var meta = new JsonObject();
        var expected = new JsonObject();
        var written = new Dictionary<string, (double At, JsonNode Value)>(StringComparer.Ordinal);
        var total = 0;

        foreach (var doc in new[] { SettingsDoc, ProvidersDoc })
        {
            if (!Pending(doc)) continue;
            var key = TileSync.KeyPrefix + doc;
            var remote = TileSync.Envelope.From(uiMeta?.Get(key));
            if (remote != null && remote.At > Base(doc))
            {
                var merge = Base(doc) == 0 ? TileSyncMerge.FirstContact : TileSyncMerge.Rebase;
                if (doc == SettingsDoc)
                {
                    var (adopted, _) = AdoptSettings(remote.Data, merge, Known(doc));
                    if (adopted) Adopted?.Invoke();
                }
                else
                {
                    _adopting = true;
                    bool adopted;
                    try { adopted = _providerPrefs.AdoptSynced(remote.Data, merge, Known(doc)); }
                    finally { _adopting = false; }
                    if (adopted) Adopted?.Invoke();
                }
                SetDoc(doc, baseAt: remote.At);
            }

            JsonNode value = doc == SettingsDoc
                ? BuildSettingsPayload(remote?.Data as JsonObject)
                : _providerPrefs.SyncValue();

            if (remote != null && JsonNode.DeepEquals(remote.Data, value))
            {
                SetDoc(doc, baseAt: remote.At, pending: false, known: value);
                continue;
            }
            var at = Math.Max(NowMs(), Math.Max((remote?.At ?? 0) + 1, Base(doc) + 1));
            var json = new TileSync.Envelope(at, TileSync.DeviceName, value).Json;
            var size = Encoding.UTF8.GetByteCount(json.ToJsonString());
            if (size > TileSync.MaxBytes) { SetDoc(doc, pending: false, known: value); continue; }
            if (total + size > TileSync.MaxBytes) continue;
            total += size;
            meta[key] = json;
            expected[key] = row.Obj("ui_meta_revisions")?.Int(key) ?? 0;
            written[doc] = (at, value);
        }

        if (meta.Count == 0) return;
        var p = new JsonObject { ["name"] = profileName, ["ui_meta"] = meta };
        if (supportsSwap) p["ui_meta_expected_revisions"] = expected;
        try
        {
            await _rpc("profiles.configure", p, TimeSpan.FromSeconds(20), ct).ConfigureAwait(false);
            Writes++;
            foreach (var (doc, (at, val)) in written)
                SetDoc(doc, baseAt: at, pending: false, known: val);
        }
        catch (GatewayException e) when (e.Code == "rpc" && e.RpcCode is -32601 or 4000)
        {
            CantWrite = true;
        }
        catch (GatewayException)
        {
            // Conflict or transient failure: stay pending for next sync cycle.
        }
    }

    // ------------------------------------------------------------------ settings wire codec & 3-way merge

    private static string SyncedKey(string webKey) => $"{webKey}|{AccountToken}";

    private Dictionary<string, JsonNode?> SnapshotLocalEncoded()
    {
        var map = new Dictionary<string, JsonNode?>(StringComparer.Ordinal);
        foreach (var (webKey, asData) in SyncedModelKeys)
        {
            map[SyncedKey(webKey)] = EncodeLocalModelKey(webKey, asData);
        }
        return map;
    }

    private JsonNode? EncodeLocalModelKey(string webKey, bool asData)
    {
        switch (webKey)
        {
            case ModelPrefs.FavoritesKey:
            {
                var favs = _modelPrefs.Favorites;
                if (favs.Count == 0) return null;
                return EncodeDataBox(UiPreferencesMerge.EncodeStringArray(favs));
            }
            case ModelPrefs.PresetsKey:
            {
                var all = _modelPrefs.AllPresets();
                if (all.Count == 0) return null;
                var obj = new JsonObject();
                foreach (var (k, p) in all.OrderBy(kv => kv.Key, StringComparer.Ordinal))
                {
                    var item = new JsonObject();
                    if (p.Effort != null) item["effort"] = p.Effort;
                    if (p.Fast != null) item["fast"] = p.Fast;
                    if (item.Count > 0) obj[k] = item;
                }
                return obj.Count == 0 ? null : EncodeDataBox(obj.ToJsonString());
            }
            case ModelPrefs.RecentsKey:
            {
                var recents = _modelPrefs.Recents;
                if (recents.Count == 0) return null;
                var arr = new JsonArray();
                foreach (var m in recents)
                {
                    var o = new JsonObject { ["id"] = m.Id, ["name"] = m.Name, ["provider"] = m.Provider };
                    if (m.ProviderName != null) o["providerName"] = m.ProviderName;
                    arr.Add(o);
                }
                return EncodeDataBox(arr.ToJsonString());
            }
            case ModelPrefs.FoldedKey:
            {
                var folded = _modelPrefs.FoldedProviders.Order(StringComparer.Ordinal).ToList();
                return folded.Count == 0 ? null : EncodeStringArrayBox(folded);
            }
            case ModelPrefs.CommandFavoritesKey:
            {
                var cmds = _modelPrefs.FavoriteCommands;
                return cmds.Count == 0 ? null : EncodeStringArrayBox(cmds);
            }
            default:
                return null;
        }
    }

    private static JsonObject EncodeDataBox(string jsonText) =>
        new() { ["d"] = Convert.ToBase64String(Encoding.UTF8.GetBytes(jsonText)) };

    private static string? DecodeDataBox(JsonNode? node)
    {
        if (node is not JsonObject o) return null;
        if (o.Str("d") is { } b64)
        {
            try { return Encoding.UTF8.GetString(Convert.FromBase64String(b64)); }
            catch (FormatException) { return null; }
        }
        return o.Str("s");
    }

    private static JsonObject EncodeStringArrayBox(IEnumerable<string> values)
    {
        var arr = new JsonArray();
        foreach (var v in values) arr.Add(new JsonObject { ["s"] = v });
        return new JsonObject { ["a"] = arr };
    }

    private static List<string>? DecodeStringArrayBox(JsonNode? node)
    {
        if (node is not JsonObject o || o.Arr("a") is not { } arr) return null;
        var outList = new List<string>(arr.Count);
        foreach (var item in arr)
            if (item is JsonObject io && io.Str("s") is { Length: > 0 } s) outList.Add(s);
        return outList;
    }

    /// Merges only our 5 model/composer keys into a clone of the remote settings object so every other Swift setting
    /// (themes, voice, notifications, etc.) stays untouched.
    private JsonObject BuildSettingsPayload(JsonObject? remoteSettings)
    {
        var payload = remoteSettings != null ? (JsonObject)remoteSettings.DeepClone() : new JsonObject();
        var local = SnapshotLocalEncoded();
        foreach (var (key, val) in local)
        {
            if (val == null && !_stamps.ContainsKey(key)) continue;
            payload[key] = new JsonObject
            {
                ["at"] = _stamps.GetValueOrDefault(key, 0),
                ["v"] = val?.DeepClone(),
            };
        }
        return payload;
    }

    private (bool Adopted, bool NeedsPush) AdoptSettings(JsonNode remoteNode, TileSyncMerge merge, JsonNode? baseNode)
    {
        if (remoteNode is not JsonObject remoteMap) return (false, false);
        var baseMap = baseNode as JsonObject;
        var adoptedAny = false;
        var needsPush = false;
        var now = NowMs();

        _adopting = true;
        try
        {
            foreach (var (webKey, asData) in SyncedModelKeys)
            {
                var key = SyncedKey(webKey);
                if (remoteMap.Obj(key) is not { } entry) continue;
                var remoteAt = entry.Num("at") ?? 0;
                var remoteVal = entry.Get("v");
                var localAt = _stamps.GetValueOrDefault(key, 0);
                _lastLocal.TryGetValue(key, out var localVal);
                var baseVal = baseMap?.Obj(key)?.Get("v");

                var (chosenVal, chosenStamp) = MergeModelSetting(
                    webKey, asData, merge, baseMap != null, baseVal, localVal, localAt, remoteVal, remoteAt, now);
                if (chosenStamp == null) continue;

                _stamps[key] = chosenStamp.Value;
                if (!JsonNode.DeepEquals(chosenVal, remoteVal)) needsPush = true;
                if (JsonNode.DeepEquals(chosenVal, localVal)) continue;

                ApplyEncodedModelKey(webKey, chosenVal);
                adoptedAny = true;
            }
        }
        finally
        {
            _adopting = false;
        }

        _lastLocal = SnapshotLocalEncoded();
        PersistStamps();
        if (adoptedAny) ModelPrefs.NotifyChanged(_accountId);
        return (adoptedAny, needsPush);
    }

    private static (JsonNode? Val, double? Stamp) MergeModelSetting(
        string webKey, bool asData, TileSyncMerge merge, bool hasBase,
        JsonNode? baseVal, JsonNode? localVal, double localAt, JsonNode? remoteVal, double remoteAt, double now)
    {
        switch (merge)
        {
            case TileSyncMerge.Replace:
            {
                var remoteChangedOnly = hasBase && JsonNode.DeepEquals(localVal, baseVal) && !JsonNode.DeepEquals(remoteVal, baseVal);
                if (!(remoteAt > localAt || (localAt <= 1 && remoteAt >= localAt) || remoteChangedOnly))
                    return (null, null);
                return (remoteVal?.DeepClone(), Math.Max(remoteAt, remoteChangedOnly ? localAt : remoteAt));
            }
            case TileSyncMerge.FirstContact:
            {
                if (localVal == null)
                    return remoteVal == null ? (null, null) : (remoteVal.DeepClone(), remoteAt);
                if (remoteVal == null)
                    return (localVal.DeepClone(), Math.Max(now, Math.Max(remoteAt + 1, localAt)));
                if (JsonNode.DeepEquals(localVal, remoteVal))
                    return (remoteVal.DeepClone(), Math.Max(remoteAt, localAt));
                var merged = UnionModelValue(webKey, asData, localVal, remoteVal);
                var stamp = JsonNode.DeepEquals(merged, remoteVal)
                    ? Math.Max(remoteAt, localAt)
                    : Math.Max(now, Math.Max(remoteAt + 1, localAt + 1));
                return (merged, stamp);
            }
            default: // Rebase
            {
                var localChanged = !JsonNode.DeepEquals(localVal, baseVal);
                var remoteChanged = !JsonNode.DeepEquals(remoteVal, baseVal);
                if (!localChanged && remoteChanged)
                    return (remoteVal?.DeepClone(), Math.Max(remoteAt, localAt));
                if (localChanged && !remoteChanged)
                    return (localVal?.DeepClone(), Math.Max(now, Math.Max(remoteAt + 1, localAt)));
                if (!localChanged && !remoteChanged)
                    return (null, null);
                var merged = RebaseModelValue(webKey, asData, baseVal, localVal, remoteVal);
                var stamp = JsonNode.DeepEquals(merged, remoteVal)
                    ? Math.Max(remoteAt, localAt)
                    : Math.Max(now, Math.Max(remoteAt + 1, localAt + 1));
                return (merged, stamp);
            }
        }
    }

    private static JsonNode? UnionModelValue(string webKey, bool asData, JsonNode localVal, JsonNode remoteVal)
    {
        if (webKey == ModelPrefs.FavoritesKey)
        {
            var l = UiPreferencesMerge.DecodeStringArray(DecodeDataBox(localVal)) ?? [];
            var r = UiPreferencesMerge.DecodeStringArray(DecodeDataBox(remoteVal)) ?? [];
            var u = UiPreferencesMerge.UnionList(r, l);
            return u.Count == 0 ? null : EncodeDataBox(UiPreferencesMerge.EncodeStringArray(u));
        }
        if (webKey == ModelPrefs.PresetsKey)
        {
            var l = UiPreferencesMerge.DecodeJsonObject(DecodeDataBox(localVal)) ?? [];
            var r = UiPreferencesMerge.DecodeJsonObject(DecodeDataBox(remoteVal)) ?? [];
            var m = UiPreferencesMerge.RebaseRecord(new Dictionary<string, JsonNode>(), l, r);
            return m.Count == 0 ? null : EncodeDataBox(UiPreferencesMerge.EncodeJsonObject(m));
        }
        if (webKey == ModelPrefs.RecentsKey)
        {
            return MergeRecentsBoxes(localVal, remoteVal);
        }
        if (!asData)
        {
            var l = DecodeStringArrayBox(localVal) ?? [];
            var r = DecodeStringArrayBox(remoteVal) ?? [];
            var u = UiPreferencesMerge.UnionList(r, l);
            return u.Count == 0 ? null : EncodeStringArrayBox(u);
        }
        return remoteVal.DeepClone();
    }

    private static JsonNode? RebaseModelValue(string webKey, bool asData, JsonNode? baseVal, JsonNode? localVal, JsonNode? remoteVal)
    {
        if (webKey == ModelPrefs.FavoritesKey)
        {
            var b = UiPreferencesMerge.DecodeStringArray(DecodeDataBox(baseVal)) ?? [];
            var l = UiPreferencesMerge.DecodeStringArray(DecodeDataBox(localVal)) ?? [];
            var r = UiPreferencesMerge.DecodeStringArray(DecodeDataBox(remoteVal)) ?? [];
            var m = UiPreferencesMerge.RebaseList(b, l, r);
            return m.Count == 0 ? null : EncodeDataBox(UiPreferencesMerge.EncodeStringArray(m));
        }
        if (webKey == ModelPrefs.PresetsKey)
        {
            var b = UiPreferencesMerge.DecodeJsonObject(DecodeDataBox(baseVal)) ?? [];
            var l = UiPreferencesMerge.DecodeJsonObject(DecodeDataBox(localVal)) ?? [];
            var r = UiPreferencesMerge.DecodeJsonObject(DecodeDataBox(remoteVal)) ?? [];
            var m = UiPreferencesMerge.RebaseRecord(b, l, r);
            return m.Count == 0 ? null : EncodeDataBox(UiPreferencesMerge.EncodeJsonObject(m));
        }
        if (webKey == ModelPrefs.RecentsKey)
        {
            return MergeRecentsBoxes(localVal, remoteVal);
        }
        if (!asData)
        {
            var b = DecodeStringArrayBox(baseVal) ?? [];
            var l = DecodeStringArrayBox(localVal) ?? [];
            var r = DecodeStringArrayBox(remoteVal) ?? [];
            var m = UiPreferencesMerge.RebaseList(b, l, r);
            return m.Count == 0 ? null : EncodeStringArrayBox(m);
        }
        return localVal?.DeepClone() ?? remoteVal?.DeepClone();
    }

    private static JsonNode? MergeRecentsBoxes(JsonNode? localVal, JsonNode? remoteVal)
    {
        static List<JsonObject> Parse(JsonNode? box)
        {
            var raw = DecodeDataBox(box);
            if (raw == null || J.Parse(raw) is not JsonArray arr) return [];
            return [.. arr.OfType<JsonObject>()];
        }
        var outArr = new JsonArray();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in Parse(localVal).Concat(Parse(remoteVal)))
        {
            var id = item.Str("id");
            var prov = item.Str("provider");
            if (string.IsNullOrEmpty(id) || string.IsNullOrEmpty(prov)) continue;
            if (!seen.Add($"{prov}::{id}")) continue;
            outArr.Add(item.DeepClone());
            if (outArr.Count >= ModelPrefs.RecentsLimit) break;
        }
        return outArr.Count == 0 ? null : EncodeDataBox(outArr.ToJsonString());
    }

    private void ApplyEncodedModelKey(string webKey, JsonNode? encoded)
    {
        switch (webKey)
        {
            case ModelPrefs.FavoritesKey:
                _modelPrefs.SetFavorites(UiPreferencesMerge.DecodeStringArray(DecodeDataBox(encoded)) ?? [], notify: false);
                break;
            case ModelPrefs.PresetsKey:
            {
                var raw = DecodeDataBox(encoded);
                var next = new Dictionary<string, ModelPreset>(StringComparer.Ordinal);
                if (raw != null && J.Parse(raw) is JsonObject obj)
                {
                    foreach (var (k, v) in obj)
                    {
                        if (v is not JsonObject po) continue;
                        var fast = po.Bool("fast") ?? (po.Str("serviceTier") is { Length: > 0 } t ? t != "normal" : (bool?)null);
                        next[k] = new ModelPreset(po.Str("effort"), fast);
                    }
                }
                _modelPrefs.SetAllPresets(next, notify: false);
                break;
            }
            case ModelPrefs.RecentsKey:
            {
                var raw = DecodeDataBox(encoded);
                var list = new List<ModelChoice>();
                if (raw != null && J.Parse(raw) is JsonArray arr)
                {
                    foreach (var item in arr.OfType<JsonObject>())
                    {
                        if (item.Str("id") is { } id && item.Str("name") is { } name && item.Str("provider") is { } prov)
                            list.Add(new ModelChoice(id, name, prov, item.Str("providerName")));
                    }
                }
                _modelPrefs.SetRecents(list, notify: false);
                break;
            }
            case ModelPrefs.FoldedKey:
                _modelPrefs.SetFoldedProviders(DecodeStringArrayBox(encoded) ?? [], notify: false);
                break;
            case ModelPrefs.CommandFavoritesKey:
            {
                // Rewrite command favorites silently via reflection-free helper: clear & re-set using ModelPrefs.
                // (No direct setter needed if we write via SetFavorites/etc.; let's support via dedicated setter.)
                var cmds = DecodeStringArrayBox(encoded) ?? [];
                ApplyCommandFavorites(cmds);
                break;
            }
        }
    }

    private void ApplyCommandFavorites(IReadOnlyList<string> cmds)
    {
        var current = _modelPrefs.FavoriteCommands;
        if (current.SequenceEqual(cmds, StringComparer.Ordinal)) return;
        // Toggle out removed, toggle in added (note: _adopting suppresses our own listener).
        foreach (var existing in current.Where(c => !cmds.Contains(c, StringComparer.Ordinal)).ToList())
            _modelPrefs.ToggleFavoriteCommand(existing);
        foreach (var added in cmds.Where(c => !_modelPrefs.FavoriteCommands.Contains(c, StringComparer.Ordinal)))
            _modelPrefs.ToggleFavoriteCommand(added);
    }

    // ------------------------------------------------------------------ state persistence

    private double Base(string doc) => _state.Obj(doc).Num("base") ?? 0;
    private bool Pending(string doc) => _state.Obj(doc).Bool("pending") ?? false;
    private JsonNode? Known(string doc) => _state.Obj(doc)?.Get("known");

    private void SetDoc(string doc, double? baseAt = null, bool? pending = null, JsonNode? known = null)
    {
        var o = _state.Obj(doc) ?? new JsonObject();
        if (baseAt != null) o["base"] = baseAt;
        if (pending != null) o["pending"] = pending;
        if (known != null) o["known"] = known.DeepClone();
        _state[doc] = o;
        SaveState();
    }

    private void PersistStamps()
    {
        var s = new JsonObject();
        foreach (var (k, v) in _stamps) s[k] = v;
        _state["stamps"] = s;
        SaveState();
    }

    private static Dictionary<string, double> ReadStamps(JsonObject? obj)
    {
        var map = new Dictionary<string, double>(StringComparer.Ordinal);
        if (obj == null) return map;
        foreach (var (k, _) in obj)
            if (obj.Num(k) is { } n) map[k] = n;
        return map;
    }

    private void SaveState()
    {
        if (_statePath == null) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_statePath)!);
            var tmp = _statePath + ".tmp";
            File.WriteAllText(tmp, _state.ToJsonString());
            File.Move(tmp, _statePath, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

// MARK: - Bidirectional Coordinator (HQ <-> Native Hermes Desktop & Webapp)

public sealed class UiPreferencesSync : IDisposable
{
    private readonly string _accountId;
    private readonly ModelPrefs _modelPrefs;
    private readonly ProviderPrefsStore _providerPrefs;
    private readonly ModelCatalogCache _catalogCache;
    private readonly IKeyValueStore _baselineStore;
    private readonly IUiPreferencesChannel? _httpChannel;
    private readonly IUiPreferencesChannel? _localChannel;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private readonly object _timerLock = new();

    private CancellationTokenSource? _pushCts;
    private CancellationTokenSource? _pollCts;
    private bool _applyingRemote;
    private bool _pendingPush;
    private bool _disposed;

    private string? _lastGeneration;
    private int _lastRevision = -1;
    private UiPreferencesFileStore.FileStat? _lastLocalStat;
    private Dictionary<string, string> _baselineValues;
    private bool _hasSyncedOnce;
    private (HashSet<string>? Visible, HashSet<string>? Known)? _pendingVisibility;

    public bool? GatewaySupported { get; private set; }
    public bool HasLocalChannel => _localChannel != null;
    public TimeSpan Debounce { get; set; } = TimeSpan.FromMilliseconds(1200);
    public TimeSpan PollInterval { get; set; } = TimeSpan.FromSeconds(5);

    /// Called after remote preferences were adopted into HQ (so `ModelPrefsGatewaySync` can forward them to mobile).
    public event Action? Adopted;

    public UiPreferencesSync(
        string accountId,
        ModelPrefs modelPrefs,
        ProviderPrefsStore providerPrefs,
        ModelCatalogCache catalogCache,
        IKeyValueStore baselineStore,
        IUiPreferencesChannel? httpChannel = null,
        IUiPreferencesChannel? localChannel = null)
    {
        _accountId = accountId;
        _modelPrefs = modelPrefs;
        _providerPrefs = providerPrefs;
        _catalogCache = catalogCache;
        _baselineStore = baselineStore;
        _httpChannel = httpChannel;
        _localChannel = localChannel;
        _baselineValues = LoadBaseline();
        _hasSyncedOnce = _baselineStore.Get(SyncedFlagKey) == "1";

        ModelPrefs.Changed += OnModelPrefsChanged;
        _providerPrefs.Changed += OnProviderPrefsChanged;
        _catalogCache.CatalogStored += OnCatalogStored;
    }

    private string BaselineKey => $"hq.uiPrefs.baseline|{_accountId}";
    private string SyncedFlagKey => $"hq.uiPrefs.synced|{_accountId}";

    public void Start()
    {
        if (_disposed) return;
        _ = PullNowAsync(force: true);
        if (_localChannel != null) StartPollLoop();
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        ModelPrefs.Changed -= OnModelPrefsChanged;
        _providerPrefs.Changed -= OnProviderPrefsChanged;
        _catalogCache.CatalogStored -= OnCatalogStored;
        lock (_timerLock)
        {
            _pushCts?.Cancel();
            _pushCts?.Dispose();
            _pushCts = null;
            _pollCts?.Cancel();
            _pollCts?.Dispose();
            _pollCts = null;
        }
    }

    public static void Forget(string accountId, IKeyValueStore baselineStore)
    {
        baselineStore.Set($"hq.uiPrefs.baseline|{accountId}", null);
        baselineStore.Set($"hq.uiPrefs.synced|{accountId}", null);
    }

    public void LocalChanged()
    {
        if (_applyingRemote || _disposed) return;
        _pendingPush = true;
        SchedulePush();
    }

    private void OnModelPrefsChanged(string accountId)
    {
        if (accountId == _accountId) LocalChanged();
    }

    private void OnProviderPrefsChanged() => LocalChanged();

    private void OnCatalogStored(string accountId)
    {
        if (accountId != _accountId || _disposed) return;
        if (_pendingVisibility is not { } pending) return;
        var providers = _catalogCache.RawProviders(_accountId);
        if (providers.Count == 0) return;
        _pendingVisibility = null;
        var prevVis = UiPreferencesMerge.DecodeVisibilitySet(_baselineValues.GetValueOrDefault(UiPreferencesKeys.VisibleModels));
        _applyingRemote = true;
        try
        {
            _providerPrefs.Update(p =>
                DesktopModelVisibility.ApplyToProviderPrefs(pending.Visible, pending.Known, prevVis, providers, p));
        }
        finally
        {
            _applyingRemote = false;
        }
        Adopted?.Invoke();
    }

    private void StartPollLoop()
    {
        lock (_timerLock)
        {
            _pollCts?.Cancel();
            _pollCts?.Dispose();
            _pollCts = new CancellationTokenSource();
            var ct = _pollCts.Token;
            _ = Task.Run(async () =>
            {
                while (!ct.IsCancellationRequested && !_disposed)
                {
                    try { await Task.Delay(PollInterval, ct).ConfigureAwait(false); }
                    catch (OperationCanceledException) { break; }
                    if (ct.IsCancellationRequested || _disposed) break;
                    await PullNowAsync(force: false, ct).ConfigureAwait(false);
                }
            });
        }
    }

    private void SchedulePush()
    {
        CancellationToken ct;
        lock (_timerLock)
        {
            _pushCts?.Cancel();
            _pushCts?.Dispose();
            _pushCts = new CancellationTokenSource();
            ct = _pushCts.Token;
        }
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(Debounce, ct).ConfigureAwait(false);
                if (!ct.IsCancellationRequested && !_disposed)
                    await FlushNowAsync(ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) { }
            catch (Exception) { }
        });
    }

    public async Task PullNowAsync(bool force = false, CancellationToken ct = default)
    {
        if (_disposed) return;
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            await ReconcileLockedAsync(pushLocal: _pendingPush, forceRead: force, ct).ConfigureAwait(false);
        }
        finally
        {
            _gate.Release();
        }
    }

    public async Task FlushNowAsync(CancellationToken ct = default)
    {
        if (_disposed) return;
        lock (_timerLock)
        {
            _pushCts?.Cancel();
            _pushCts?.Dispose();
            _pushCts = null;
        }
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            await ReconcileLockedAsync(pushLocal: true, forceRead: true, ct).ConfigureAwait(false);
        }
        finally
        {
            _gate.Release();
        }
    }

    private List<IUiPreferencesChannel> ActiveChannels()
    {
        var channels = new List<IUiPreferencesChannel>(2);
        if (_httpChannel != null && GatewaySupported != false) channels.Add(_httpChannel);
        if (_localChannel != null) channels.Add(_localChannel);
        return channels;
    }

    private async Task ReconcileLockedAsync(bool pushLocal, bool forceRead, CancellationToken ct)
    {
        var channels = ActiveChannels();
        if (channels.Count == 0) return;

        foreach (var channel in channels)
        {
            var isHttp = ReferenceEquals(channel, _httpChannel);
            if (!forceRead && !pushLocal && !isHttp)
            {
                var stat = channel.QuickStat();
                if (stat == _lastLocalStat && _hasSyncedOnce) continue;
            }

            UiPreferencesSnapshot snap;
            try
            {
                snap = await channel.ReadAsync(ct).ConfigureAwait(false);
                if (isHttp) GatewaySupported = true;
                else _lastLocalStat = channel.QuickStat();
            }
            catch (UiPreferencesChannelException e) when (e.Kind == UiPreferencesChannelFailure.Unsupported && isHttp)
            {
                GatewaySupported = false;
                continue;
            }
            catch (Exception)
            {
                continue;
            }

            var remoteChanged = !_hasSyncedOnce
                || !snap.Exists
                || snap.Generation != _lastGeneration
                || snap.Revision != _lastRevision;

            var localMap = ExportLocalManagedValues();

            if (!snap.Exists)
            {
                if (localMap.Count > 0)
                {
                    var seedPayload = localMap.ToDictionary(kv => kv.Key, kv => (string?)kv.Value, StringComparer.Ordinal);
                    try
                    {
                        var seeded = await channel.PatchAsync(seedPayload, seed: true, ct).ConfigureAwait(false);
                        RecordBaseline(seeded, isHttp ? null : channel.QuickStat());
                        _pendingPush = false;
                    }
                    catch (Exception) { }
                }
                else
                {
                    RecordBaseline(snap, isHttp ? null : channel.QuickStat());
                    _pendingPush = false;
                }
                continue;
            }

            var desired = new Dictionary<string, string?>(StringComparer.Ordinal);
            var changedKeys = new Dictionary<string, string?>(StringComparer.Ordinal);
            var hadRemoteUpdates = false;
            var providers = _catalogCache.RawProviders(_accountId);

            foreach (var key in UiPreferencesKeys.ManagedModelKeys)
            {
                if (providers.Count == 0 && key is UiPreferencesKeys.VisibleModels or UiPreferencesKeys.KnownModels)
                {
                    if (snap.Values.TryGetValue(key, out var rv)) desired[key] = rv;
                    continue;
                }

                string? baseVal = null;
                if (_hasSyncedOnce && _baselineValues.TryGetValue(key, out var storedBase))
                    baseVal = storedBase;
                localMap.TryGetValue(key, out var localVal);
                snap.Values.TryGetValue(key, out var remoteVal);

                string? merged;
                if (!_hasSyncedOnce)
                {
                    if (localVal == null) merged = remoteVal;
                    else if (remoteVal == null) merged = localVal;
                    else if (localVal == remoteVal) merged = remoteVal;
                    else merged = UiPreferencesMerge.RebaseJsonString(null, localVal, remoteVal);
                }
                else
                {
                    var localDirty = localVal != baseVal;
                    var remoteDirty = remoteVal != baseVal;
                    if (!localDirty && !remoteDirty) merged = remoteVal;
                    else if (localDirty && !remoteDirty) merged = localVal;
                    else if (!localDirty && remoteDirty) merged = remoteVal;
                    else if (localVal == remoteVal) merged = remoteVal;
                    else if (remoteVal == null) merged = localVal;
                    else merged = UiPreferencesMerge.RebaseJsonString(baseVal, localVal, remoteVal);
                }

                desired[key] = merged;
                if (merged != localVal) hadRemoteUpdates = true;
                if (merged != remoteVal) changedKeys[key] = merged;
            }

            if (hadRemoteUpdates || (remoteChanged && !_hasSyncedOnce))
            {
                ApplyMergedToHq(desired, snap.Values, providers);
            }

            if (changedKeys.Count > 0 && (pushLocal || !_hasSyncedOnce || hadRemoteUpdates))
            {
                try
                {
                    var updated = await channel.PatchAsync(changedKeys, seed: false, ct).ConfigureAwait(false);
                    RecordBaseline(updated, isHttp ? null : channel.QuickStat());
                    _pendingPush = false;
                }
                catch (UiPreferencesChannelException e) when (e.Kind == UiPreferencesChannelFailure.Unsupported && isHttp)
                {
                    GatewaySupported = false;
                }
                catch (Exception) { }
            }
            else
            {
                RecordBaseline(snap, isHttp ? null : channel.QuickStat());
                _pendingPush = false;
            }
        }
    }

    private Dictionary<string, string> ExportLocalManagedValues()
    {
        var outMap = new Dictionary<string, string>(StringComparer.Ordinal);

        var favs = _modelPrefs.Favorites;
        if (favs.Count > 0 || _baselineValues.ContainsKey(UiPreferencesKeys.FavoriteModels))
            outMap[UiPreferencesKeys.FavoriteModels] = UiPreferencesMerge.EncodeStringArray(favs);

        var folded = _modelPrefs.FoldedProviders.Order(StringComparer.Ordinal).ToList();
        if (folded.Count > 0 || _baselineValues.ContainsKey(UiPreferencesKeys.CollapsedProviders))
            outMap[UiPreferencesKeys.CollapsedProviders] = UiPreferencesMerge.EncodeStringArray(folded);

        var presets = _modelPrefs.AllPresets();
        var basePresets = UiPreferencesMerge.DecodeJsonObject(_baselineValues.GetValueOrDefault(UiPreferencesKeys.ModelPresets)) ?? [];
        if (presets.Count > 0 || _baselineValues.ContainsKey(UiPreferencesKeys.ModelPresets))
        {
            var encoded = new Dictionary<string, JsonNode>(StringComparer.Ordinal);
            foreach (var (key, preset) in presets)
            {
                var obj = basePresets.TryGetValue(key, out var existing) && existing is JsonObject eo
                    ? (JsonObject)eo.DeepClone()
                    : new JsonObject();
                if (preset.Effort != null) obj["effort"] = preset.Effort;
                else obj.Remove("effort");
                if (preset.Fast is { } fast)
                {
                    obj["fast"] = fast;
                    obj["serviceTier"] = fast ? "priority" : "normal";
                }
                else
                {
                    obj.Remove("fast");
                    obj.Remove("serviceTier");
                }
                if (obj.Count > 0) encoded[key] = obj;
            }
            outMap[UiPreferencesKeys.ModelPresets] = UiPreferencesMerge.EncodeJsonObject(encoded);
        }

        var providers = _catalogCache.RawProviders(_accountId);
        if (providers.Count > 0)
        {
            var existingVis = UiPreferencesMerge.DecodeVisibilitySet(_baselineValues.GetValueOrDefault(UiPreferencesKeys.VisibleModels));
            var existingKnown = UiPreferencesMerge.DecodeVisibilitySet(_baselineValues.GetValueOrDefault(UiPreferencesKeys.KnownModels));
            var (vis, known) = DesktopModelVisibility.ExportFromProviderPrefs(_providerPrefs.Current, providers, existingVis, existingKnown);
            if (vis != null)
                outMap[UiPreferencesKeys.VisibleModels] = UiPreferencesMerge.EncodeStringArray(vis.Order(StringComparer.Ordinal));
            if (known != null)
                outMap[UiPreferencesKeys.KnownModels] = UiPreferencesMerge.EncodeStringArray(known.Order(StringComparer.Ordinal));
        }

        return outMap;
    }

    private void ApplyMergedToHq(
        IReadOnlyDictionary<string, string?> desired,
        IReadOnlyDictionary<string, string> remoteValues,
        IReadOnlyList<ModelProviderRow> providers)
    {
        var changedAny = false;
        _applyingRemote = true;
        try
        {
            if (desired.TryGetValue(UiPreferencesKeys.FavoriteModels, out var favRaw))
            {
                var next = UiPreferencesMerge.DecodeStringArray(favRaw) ?? [];
                if (!_modelPrefs.Favorites.SequenceEqual(next, StringComparer.Ordinal))
                {
                    _modelPrefs.SetFavorites(next, notify: false);
                    changedAny = true;
                }
            }

            if (desired.TryGetValue(UiPreferencesKeys.CollapsedProviders, out var colRaw))
            {
                var next = new HashSet<string>(UiPreferencesMerge.DecodeStringArray(colRaw) ?? [], StringComparer.Ordinal);
                if (!_modelPrefs.FoldedProviders.SetEquals(next))
                {
                    _modelPrefs.SetFoldedProviders(next, notify: false);
                    changedAny = true;
                }
            }

            if (desired.TryGetValue(UiPreferencesKeys.ModelPresets, out var preRaw))
            {
                var decoded = UiPreferencesMerge.DecodeJsonObject(preRaw) ?? [];
                var next = new Dictionary<string, ModelPreset>(StringComparer.Ordinal);
                foreach (var (k, v) in decoded)
                {
                    if (v is not JsonObject po) continue;
                    var effort = po.Str("effort");
                    var fast = po.Bool("fast") ?? (po.Str("serviceTier") is { Length: > 0 } tier ? tier != "normal" : (bool?)null);
                    if (effort != null || fast != null) next[k] = new ModelPreset(effort, fast);
                }
                var cur = _modelPrefs.AllPresets();
                if (cur.Count != next.Count || cur.Any(kv => !next.TryGetValue(kv.Key, out var nv) || nv != kv.Value))
                {
                    _modelPrefs.SetAllPresets(next, notify: false);
                    changedAny = true;
                }
            }

            var visRaw = desired.GetValueOrDefault(UiPreferencesKeys.VisibleModels) ?? remoteValues.GetValueOrDefault(UiPreferencesKeys.VisibleModels);
            var knownRaw = desired.GetValueOrDefault(UiPreferencesKeys.KnownModels) ?? remoteValues.GetValueOrDefault(UiPreferencesKeys.KnownModels);
            var visSet = UiPreferencesMerge.DecodeVisibilitySet(visRaw);
            var knownSet = UiPreferencesMerge.DecodeVisibilitySet(knownRaw);
            var prevVis = UiPreferencesMerge.DecodeVisibilitySet(_baselineValues.GetValueOrDefault(UiPreferencesKeys.VisibleModels));

            if (providers.Count > 0)
            {
                _pendingVisibility = null;
                var before = _providerPrefs.Current;
                var after = before.Clone();
                DesktopModelVisibility.ApplyToProviderPrefs(visSet, knownSet, prevVis, providers, after);
                if (!after.Equals(before))
                {
                    _providerPrefs.Replace(after, notifyLocalChange: false);
                    changedAny = true;
                }
            }
            else if (visSet != null)
            {
                _pendingVisibility = (visSet, knownSet);
            }
        }
        finally
        {
            _applyingRemote = false;
        }

        if (changedAny)
        {
            ModelPrefs.NotifyChanged(_accountId);
            Adopted?.Invoke();
        }
    }

    private void RecordBaseline(UiPreferencesSnapshot snap, UiPreferencesFileStore.FileStat? localStat)
    {
        _lastGeneration = snap.Generation;
        _lastRevision = snap.Revision;
        if (localStat != null) _lastLocalStat = localStat;
        _hasSyncedOnce = true;

        var filtered = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var key in UiPreferencesKeys.ManagedModelKeys)
            if (snap.Values.TryGetValue(key, out var val)) filtered[key] = val;
        _baselineValues = filtered;

        var obj = new JsonObject();
        foreach (var (k, v) in filtered) obj[k] = v;
        _baselineStore.Set(BaselineKey, obj.ToJsonString());
        _baselineStore.Set(SyncedFlagKey, "1");
    }

    private Dictionary<string, string> LoadBaseline()
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        if (_baselineStore.Get(BaselineKey) is not { } raw || J.Parse(raw) is not JsonObject obj) return map;
        foreach (var (k, v) in obj)
            if (J.AsString(v) is { } s) map[k] = s;
        return map;
    }
}
