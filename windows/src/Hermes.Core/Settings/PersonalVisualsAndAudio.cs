using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Settings;

public sealed record BotVisualStyle(string Profile, string? BackdropPresetId, string? CustomAvatarFileName)
{
    public bool IsDefault => string.IsNullOrWhiteSpace(BackdropPresetId) && string.IsNullOrWhiteSpace(CustomAvatarFileName);
}

/// Per-bot visual overrides: per-bot chat backdrop preset (pastel ombré / solid / classic)
/// and local animated or static custom avatar file (GIF / WebP / PNG / JPG).
public sealed class BotVisualPrefs(IPreferences prefs)
{
    public const string StorageKey = "hq.personal.botVisuals.v1";
    public const string Target = "bot-styles";
    public const string Title = "Bot Themes & Avatars";

    public static event Action<string>? Changed;

    public static void NotifyChanged(string profile) => Changed?.Invoke(profile);

    public static bool IsAnimatedAvatar(string? fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName)) return false;
        var ext = Path.GetExtension(fileName).ToLowerInvariant();
        return ext is ".gif" or ".webp";
    }

    public static bool IsSupportedAvatarExtension(string? fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName)) return false;
        var ext = Path.GetExtension(fileName).ToLowerInvariant();
        return ext is ".gif" or ".webp" or ".png" or ".jpg" or ".jpeg";
    }

    public BotVisualStyle Get(string? profile)
    {
        var key = NormalizeProfile(profile);
        if (key == null) return new BotVisualStyle("", null, null);
        var map = LoadMap();
        return map.TryGetValue(key, out var style)
            ? style
            : new BotVisualStyle(key, null, null);
    }

    public IReadOnlyDictionary<string, BotVisualStyle> All() => LoadMap();

    public void SetBackdropPreset(string profile, string? presetId)
    {
        var key = NormalizeProfile(profile);
        if (key == null) return;
        var clean = string.IsNullOrWhiteSpace(presetId) ? null : presetId.Trim();
        var map = LoadMap();
        var cur = map.TryGetValue(key, out var existing) ? existing : new BotVisualStyle(key, null, null);
        var next = cur with { BackdropPresetId = clean };
        UpdateMap(map, key, next);
    }

    public void SetCustomAvatar(string profile, string? fileName)
    {
        var key = NormalizeProfile(profile);
        if (key == null) return;
        var clean = string.IsNullOrWhiteSpace(fileName) ? null : Path.GetFileName(fileName.Trim());
        var map = LoadMap();
        var cur = map.TryGetValue(key, out var existing) ? existing : new BotVisualStyle(key, null, null);
        var next = cur with { CustomAvatarFileName = clean };
        UpdateMap(map, key, next);
    }

    public void ResetBot(string profile)
    {
        var key = NormalizeProfile(profile);
        if (key == null) return;
        var map = LoadMap();
        if (map.Remove(key))
        {
            SaveMap(map);
            Changed?.Invoke(key);
        }
    }

    public string Summary()
    {
        var count = LoadMap().Count;
        return count == 0 ? "Default" : count == 1 ? "1 customized" : $"{count} customized";
    }

    private void UpdateMap(Dictionary<string, BotVisualStyle> map, string key, BotVisualStyle next)
    {
        if (next.IsDefault) map.Remove(key);
        else map[key] = next;
        SaveMap(map);
        Changed?.Invoke(key);
    }

    private Dictionary<string, BotVisualStyle> LoadMap()
    {
        var result = new Dictionary<string, BotVisualStyle>(StringComparer.OrdinalIgnoreCase);
        var raw = prefs.Get(StorageKey);
        if (string.IsNullOrWhiteSpace(raw)) return result;
        try
        {
            if (JsonNode.Parse(raw) is not JsonObject root) return result;
            foreach (var (k, v) in root)
            {
                if (v is not JsonObject obj) continue;
                var profile = NormalizeProfile(k);
                if (profile == null) continue;
                var backdrop = obj["backdrop"]?.GetValue<string>();
                var avatar = obj["avatar"]?.GetValue<string>();
                var style = new BotVisualStyle(
                    profile,
                    string.IsNullOrWhiteSpace(backdrop) ? null : backdrop.Trim(),
                    string.IsNullOrWhiteSpace(avatar) ? null : Path.GetFileName(avatar.Trim()));
                if (!style.IsDefault) result[profile] = style;
            }
        }
        catch (JsonException) { }
        return result;
    }

    private void SaveMap(Dictionary<string, BotVisualStyle> map)
    {
        if (map.Count == 0)
        {
            prefs.Set(StorageKey, null);
            return;
        }
        var root = new JsonObject();
        foreach (var (k, s) in map.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase))
        {
            var entry = new JsonObject();
            if (!string.IsNullOrWhiteSpace(s.BackdropPresetId)) entry["backdrop"] = s.BackdropPresetId;
            if (!string.IsNullOrWhiteSpace(s.CustomAvatarFileName)) entry["avatar"] = s.CustomAvatarFileName;
            if (entry.Count > 0) root[k] = entry;
        }
        prefs.Set(StorageKey, root.ToJsonString());
    }

    private static string? NormalizeProfile(string? profile) =>
        string.IsNullOrWhiteSpace(profile) ? null : profile.Trim().ToLowerInvariant();
}

public enum SoundPackEvent
{
    ReplyComplete,
    ApprovalNeeded,
    BriefArrived,
    VoiceStart,
    VoiceStop,
}

public sealed record SoundPackEventInfo(SoundPackEvent Event, string Key, string Label, string Subtitle);

public static class SoundPackCatalog
{
    public static readonly IReadOnlyList<SoundPackEventInfo> All =
    [
        new(SoundPackEvent.ReplyComplete, "reply_complete", "Reply Complete", "Plays when a bot finishes replying while the app is open."),
        new(SoundPackEvent.ApprovalNeeded, "approval_needed", "Approval Needed", "Plays when a bot asks for permission or input."),
        new(SoundPackEvent.BriefArrived, "brief_arrived", "Brief Arrived", "Plays when a new scheduled brief lands."),
        new(SoundPackEvent.VoiceStart, "voice_start", "Voice Start", "Plays when Push-to-Talk or voice recording starts."),
        new(SoundPackEvent.VoiceStop, "voice_stop", "Voice Stop", "Plays when Push-to-Talk or voice recording stops."),
    ];

    public static SoundPackEventInfo Info(SoundPackEvent evt) =>
        All.First(x => x.Event == evt);

    public static bool IsSupportedAudioExtension(string? fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName)) return false;
        var ext = Path.GetExtension(fileName).ToLowerInvariant();
        return ext is ".wav" or ".mp3" or ".m4a" or ".ogg" or ".flac";
    }
}

/// Custom local audio cues per event (.wav, .mp3, .m4a, .ogg, .flac) + volume control.
public sealed class SoundPackPrefs(IPreferences prefs)
{
    public const string StorageKey = "hq.personal.soundPack.v1";
    public const string VolumeKey = "hq.personal.soundPack.volume";
    public const string Target = "sound-packs";
    public const string Title = "Custom Sound Packs";
    public const int DefaultVolume = 85;

    public static event Action? Changed;

    public int Volume
    {
        get
        {
            var raw = prefs.Get(VolumeKey);
            return int.TryParse(raw, out var v) ? Math.Clamp(v, 0, 100) : DefaultVolume;
        }
        set
        {
            prefs.Set(VolumeKey, Math.Clamp(value, 0, 100).ToString());
            Changed?.Invoke();
        }
    }

    public string? GetFileName(SoundPackEvent evt)
    {
        var map = LoadMap();
        var key = SoundPackCatalog.Info(evt).Key;
        return map.TryGetValue(key, out var file) ? file : null;
    }

    public void SetFileName(SoundPackEvent evt, string? fileName)
    {
        var map = LoadMap();
        var key = SoundPackCatalog.Info(evt).Key;
        var clean = string.IsNullOrWhiteSpace(fileName) ? null : Path.GetFileName(fileName.Trim());
        if (clean == null) map.Remove(key);
        else map[key] = clean;
        SaveMap(map);
        Changed?.Invoke();
    }

    public void ResetAll()
    {
        prefs.Set(StorageKey, null);
        prefs.Set(VolumeKey, DefaultVolume.ToString());
        Changed?.Invoke();
    }

    public string Summary()
    {
        var count = LoadMap().Count;
        return count == 0 ? "Built-in" : count == 1 ? "1 custom sound" : $"{count} custom sounds";
    }

    private Dictionary<string, string> LoadMap()
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var raw = prefs.Get(StorageKey);
        if (string.IsNullOrWhiteSpace(raw)) return map;
        try
        {
            if (JsonNode.Parse(raw) is not JsonObject root) return map;
            foreach (var (k, v) in root)
            {
                if (v?.GetValue<string>() is { Length: > 0 } f)
                    map[k] = Path.GetFileName(f.Trim());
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
        var root = new JsonObject();
        foreach (var (k, v) in map.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase))
            root[k] = v;
        prefs.Set(StorageKey, root.ToJsonString());
    }
}

public enum AmbientStatusKind
{
    Idle,
    Thinking,
    RunningTool,
    WaitingApproval,
    PendingReview,
}

public sealed record AmbientStatusState(
    AmbientStatusKind Kind,
    string? Label,
    string? TargetPlace,
    uint LightBgHex,
    uint DarkBgHex,
    uint AccentHex);

/// Computes live ambient tinting for the bottom status bar from active bot/approval/review state.
public static class AmbientStatusRules
{
    public static AmbientStatusState Compute(
        bool sessionBusy,
        string? runningToolName,
        int openApprovals,
        int pendingSelfImprovements)
    {
        if (openApprovals > 0)
        {
            var label = openApprovals == 1 ? "Approval needed" : $"{openApprovals} approvals needed";
            return new AmbientStatusState(
                AmbientStatusKind.WaitingApproval,
                label,
                TargetPlace: null,
                LightBgHex: 0xFDE8D3,
                DarkBgHex: 0x4A311D,
                AccentHex: 0xD97706);
        }

        if (sessionBusy)
        {
            if (!string.IsNullOrWhiteSpace(runningToolName))
            {
                return new AmbientStatusState(
                    AmbientStatusKind.RunningTool,
                    $"Running {runningToolName.Trim()}…",
                    TargetPlace: null,
                    LightBgHex: 0xE6E0FA,
                    DarkBgHex: 0x2F2749,
                    AccentHex: 0x7C3AED);
            }
            return new AmbientStatusState(
                AmbientStatusKind.Thinking,
                "Thinking…",
                TargetPlace: null,
                LightBgHex: 0xEAE4FB,
                DarkBgHex: 0x2D2645,
                AccentHex: 0x8B5CF6);
        }

        if (pendingSelfImprovements > 0)
        {
            var label = pendingSelfImprovements == 1
                ? "1 pending review"
                : $"{pendingSelfImprovements} pending review";
            return new AmbientStatusState(
                AmbientStatusKind.PendingReview,
                label,
                TargetPlace: "self-improvement",
                LightBgHex: 0xFCE4EE,
                DarkBgHex: 0x462436,
                AccentHex: 0xDB2777);
        }

        return new AmbientStatusState(AmbientStatusKind.Idle, null, null, 0, 0, 0);
    }
}
