using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Hermes.Core.Capture;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Shell;

/// Parses the server's `~/.hermes/limen/now.md` canonical live-state card.
/// Never fabricates status text when the file is empty or absent.
public static class LimenNowParser
{
    public const string RelativePath = "~/.hermes/limen/now.md";

    public static string? ExtractLine(string? markdown)
    {
        if (string.IsNullOrWhiteSpace(markdown)) return null;
        var norm = markdown.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        var lines = norm.Split('\n');

        var inFrontmatter = false;
        for (var i = 0; i < lines.Length; i++)
        {
            var raw = lines[i].Trim();
            if (i == 0 && raw == "---")
            {
                inFrontmatter = true;
                continue;
            }
            if (inFrontmatter)
            {
                if (raw == "---") inFrontmatter = false;
                continue;
            }
            if (raw.Length == 0 || raw.StartsWith("<!--", StringComparison.Ordinal))
                continue;

            // Strip leading markdown heading / quote / bullet markers.
            var cleaned = raw.TrimStart('#', '>', '-', '*', ' ');
            // Skip pure metadata headings like "Now" or "Status" if a body line follows.
            if (cleaned.Equals("now", StringComparison.OrdinalIgnoreCase)
                || cleaned.Equals("status", StringComparison.OrdinalIgnoreCase)
                || cleaned.Equals("limen now", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            if (cleaned.Length > 0)
                return cleaned.Length > 140 ? cleaned[..139] + "…" : cleaned;
        }
        return null;
    }

    public static string CombineNowPath(string hermesHome)
    {
        var trimmed = hermesHome.TrimEnd('/', '\\');
        var sep = trimmed.Length >= 3 && char.IsLetter(trimmed[0]) && trimmed[1] == ':' && trimmed[2] == '\\' && !trimmed.Contains('/')
            ? '\\' : '/';
        return $"{trimmed}{sep}limen{sep}now.md";
    }
}

/// Extracts a daily node-count delta from existing FalkorDB brain tile HTML/JSON without fabricating data.
public static partial class BrainDeltaParser
{
    public static string? ExtractDailyDelta(string? tileContent)
    {
        if (string.IsNullOrWhiteSpace(tileContent)) return null;

        // 1. Structured JSON fields inside `<script type="application/json">` or tile payloads.
        var jsonMatch = JsonDeltaRx().Match(tileContent);
        if (jsonMatch.Success && int.TryParse(jsonMatch.Groups[1].Value, out var n))
            return FormatDelta(n);

        // 2. Rendered text patterns like "+14 nodes", "-2 nodes", "+14 today".
        var textMatch = TextDeltaRx().Match(tileContent);
        if (textMatch.Success && int.TryParse(textMatch.Groups[1].Value, out var t))
            return FormatDelta(t);

        return null;
    }

    private static string FormatDelta(int delta) =>
        delta > 0 ? $"+{delta:N0} nodes today"
            : delta < 0 ? $"{delta:N0} nodes today"
            : "0 nodes today";

    [GeneratedRegex(@"""(?:daily_node_delta|nodes_delta|node_delta|daily_delta|delta_nodes)""\s*:\s*([+-]?\d+)", RegexOptions.IgnoreCase)]
    private static partial Regex JsonDeltaRx();

    [GeneratedRegex(@"([+-]\d+)\s*(?:nodes?|entities|claims)\b", RegexOptions.IgnoreCase)]
    private static partial Regex TextDeltaRx();
}

/// Placement math for the pinned corner mini-widget window.
public static class CornerWidgetLayout
{
    public const int DefaultWidth = 328;
    public const int DefaultHeight = 264;
    public const int Margin = 20;

    public static ScreenRegionRect ComputeBottomRight(int workX, int workY, int workWidth, int workHeight)
    {
        var w = Math.Min(DefaultWidth, Math.Max(260, workWidth - Margin * 2));
        var h = Math.Min(DefaultHeight, Math.Max(200, workHeight - Margin * 2));
        var x = workX + workWidth - w - Margin;
        var y = workY + workHeight - h - Margin;
        return new ScreenRegionRect(Math.Max(workX, x), Math.Max(workY, y), w, h);
    }
}

public enum PersonalMacroKind
{
    SendPrompt,
    OpenPlace,
    OpenFolder,
    LaunchApp,
    RunScript,
    Chain,
}

public sealed record PersonalMacro(
    string Id,
    string Name,
    PersonalMacroKind Kind,
    string Payload,
    string? BotProfile = null,
    IReadOnlyList<string>? ChainMacroIds = null);

/// File-backed store for personal prompt macros, chained routines, and local Windows actions.
public sealed class PersonalMacroStore
{
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true };
    private readonly string _path;
    private readonly object _gate = new();
    private List<PersonalMacro>? _cache;

    public static event Action? Changed;

    public PersonalMacroStore(string path)
    {
        _path = path;
    }

    public IReadOnlyList<PersonalMacro> List()
    {
        lock (_gate)
        {
            EnsureLoadedLocked();
            return [.. _cache!];
        }
    }

    public PersonalMacro Save(PersonalMacro macro)
    {
        var clean = macro with
        {
            Id = string.IsNullOrWhiteSpace(macro.Id) ? Guid.NewGuid().ToString("N")[..10] : macro.Id.Trim(),
            Name = macro.Name.Trim(),
            Payload = macro.Payload.Trim(),
        };
        lock (_gate)
        {
            EnsureLoadedLocked();
            var idx = _cache!.FindIndex(m => string.Equals(m.Id, clean.Id, StringComparison.Ordinal));
            if (idx >= 0) _cache[idx] = clean;
            else _cache.Add(clean);
            SaveLocked();
        }
        Changed?.Invoke();
        return clean;
    }

    public bool Delete(string id)
    {
        lock (_gate)
        {
            EnsureLoadedLocked();
            var removed = _cache!.RemoveAll(m => string.Equals(m.Id, id, StringComparison.Ordinal)) > 0;
            if (removed) SaveLocked();
            if (removed) Changed?.Invoke();
            return removed;
        }
    }

    private void EnsureLoadedLocked()
    {
        if (_cache != null) return;
        try
        {
            if (File.Exists(_path))
            {
                _cache = JsonSerializer.Deserialize<List<PersonalMacro>>(File.ReadAllText(_path)) ?? [];
                return;
            }
        }
        catch { }
        _cache = [];
    }

    private void SaveLocked()
    {
        try
        {
            var dir = Path.GetDirectoryName(_path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = _path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(_cache, JsonOpts));
            File.Move(tmp, _path, overwrite: true);
        }
        catch { }
    }
}

public sealed record SavedPlaceWindowFrame(string PlaceId, int X, int Y, int Width, int Height);

public sealed record SavedWindowLayout(
    string Id,
    string Name,
    int MainX,
    int MainY,
    int MainWidth,
    int MainHeight,
    bool CornerWidgetOpen,
    IReadOnlyList<SavedPlaceWindowFrame> PlaceWindows,
    DateTimeOffset SavedAt);

/// File-backed store for named multi-window desktop layouts.
public sealed class WindowLayoutStore
{
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true };
    private readonly string _path;
    private readonly object _gate = new();
    private List<SavedWindowLayout>? _cache;

    public static event Action? Changed;

    public WindowLayoutStore(string path)
    {
        _path = path;
    }

    public IReadOnlyList<SavedWindowLayout> List()
    {
        lock (_gate)
        {
            EnsureLoadedLocked();
            return [.. _cache!];
        }
    }

    public SavedWindowLayout Save(SavedWindowLayout layout)
    {
        var clean = layout with
        {
            Id = string.IsNullOrWhiteSpace(layout.Id) ? Guid.NewGuid().ToString("N")[..10] : layout.Id.Trim(),
            Name = layout.Name.Trim(),
        };
        lock (_gate)
        {
            EnsureLoadedLocked();
            var idx = _cache!.FindIndex(l =>
                string.Equals(l.Id, clean.Id, StringComparison.Ordinal)
                || string.Equals(l.Name, clean.Name, StringComparison.OrdinalIgnoreCase));
            if (idx >= 0) _cache[idx] = clean;
            else _cache.Insert(0, clean);
            SaveLocked();
        }
        Changed?.Invoke();
        return clean;
    }

    public bool Delete(string id)
    {
        lock (_gate)
        {
            EnsureLoadedLocked();
            var removed = _cache!.RemoveAll(l => string.Equals(l.Id, id, StringComparison.Ordinal)) > 0;
            if (removed) SaveLocked();
            if (removed) Changed?.Invoke();
            return removed;
        }
    }

    private void EnsureLoadedLocked()
    {
        if (_cache != null) return;
        try
        {
            if (File.Exists(_path))
            {
                _cache = JsonSerializer.Deserialize<List<SavedWindowLayout>>(File.ReadAllText(_path)) ?? [];
                return;
            }
        }
        catch { }
        _cache = [];
    }

    private void SaveLocked()
    {
        try
        {
            var dir = Path.GetDirectoryName(_path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = _path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(_cache, JsonOpts));
            File.Move(tmp, _path, overwrite: true);
        }
        catch { }
    }
}

/// Custom display names for sidebar places (paired with SidebarLayout hide/show & ordering).
public sealed class SidebarCustomLabelsPrefs(IPreferences prefs)
{
    public const string StorageKey = "hq.personal.sidebarLabels.v1";
    public static event Action? Changed;

    public string? GetLabel(string placeId)
    {
        if (string.IsNullOrWhiteSpace(placeId)) return null;
        var map = LoadMap();
        return map.TryGetValue(placeId, out var label) ? label : null;
    }

    public void SetLabel(string placeId, string? customLabel)
    {
        if (string.IsNullOrWhiteSpace(placeId)) return;
        var map = LoadMap();
        var clean = string.IsNullOrWhiteSpace(customLabel) ? null : customLabel.Trim();
        if (clean == null) map.Remove(placeId);
        else map[placeId] = clean;
        SaveMap(map);
        Changed?.Invoke();
    }

    public void ResetAll()
    {
        prefs.Set(StorageKey, null);
        Changed?.Invoke();
    }

    private Dictionary<string, string> LoadMap()
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var raw = prefs.Get(StorageKey);
        if (string.IsNullOrWhiteSpace(raw)) return map;
        try
        {
            if (JsonNode.Parse(raw) is not JsonObject obj) return map;
            foreach (var (k, v) in obj)
            {
                if (v?.GetValue<string>() is { Length: > 0 } s) map[k] = s.Trim();
            }
        }
        catch (JsonException) { }
        return map;
    }

    private void SaveMap(Dictionary<string, string> map)
    {
        if (map.Count == 0)
        {
            prefs.Set(StorageKey, null);
            return;
        }
        var obj = new JsonObject();
        foreach (var (k, v) in map.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase))
            obj[k] = v;
        prefs.Set(StorageKey, obj.ToJsonString());
    }
}
