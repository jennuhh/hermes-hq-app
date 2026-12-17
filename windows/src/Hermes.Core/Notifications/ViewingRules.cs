using System.Security.Cryptography;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Notifications;

/// How desktop presence quiets phone push alerts while you are actively using Hermes HQ on this PC.
/// - CurrentChat: matches Mac ViewingRules (quiets replies for the currently open chat only; works on hermes-hq-push 0.9.66+).
/// - AllChats: quiets all reply pushes while actively using desktop (uses wildcard '*' on hermes-hq-push with viewingAll/viewingWs,
///   automatically falling back to CurrentChat on older add-ons).
/// - Off: always alert phone even while active at desktop.
public enum DesktopPresenceMode
{
    CurrentChat,
    AllChats,
    Off,
}

public sealed record ViewingChat(string Session, string Profile);

public enum ViewingStepKind { Nothing, Report, Clear }

public readonly record struct ViewingStep(ViewingStepKind Kind, ViewingChat? Chat = null);

public static class DesktopPresencePrefs
{
    public const string ModeKey = "hqn.notifications.desktopPresence";
    public const string DeviceIdKey = "hqn.notifications.deviceId";
    public const string AtDeskKey = "hqn.notifications.atDesk";

    public static bool LoadAtDesk(IPreferences prefs) => prefs.Get(AtDeskKey) == "true";

    public static void SaveAtDesk(IPreferences prefs, bool on) => prefs.Set(AtDeskKey, on ? "true" : null);

    public static DesktopPresenceMode Load(IPreferences prefs) => prefs.Get(ModeKey) switch
    {
        "all" => DesktopPresenceMode.AllChats,
        "off" => DesktopPresenceMode.Off,
        _ => DesktopPresenceMode.CurrentChat,
    };

    public static void Save(IPreferences prefs, DesktopPresenceMode mode)
    {
        prefs.Set(ModeKey, mode switch
        {
            DesktopPresenceMode.AllChats => "all",
            DesktopPresenceMode.Off => "off",
            _ => "current",
        });
    }

    public static string Title(DesktopPresenceMode mode) => mode switch
    {
        DesktopPresenceMode.CurrentChat => "Current Chat",
        DesktopPresenceMode.AllChats => "All Chats",
        _ => "Off",
    };

    public static string Caption(DesktopPresenceMode mode) => mode switch
    {
        DesktopPresenceMode.CurrentChat => "Mute phone reply alerts for the chat open on this PC.",
        DesktopPresenceMode.AllChats => "Mute all phone reply alerts while you are active on this PC (approvals still alert).",
        _ => "Always send phone reply alerts even while using this PC.",
    };

    /// Stable per-PC identifier matching hermes-hq-push's `check_device_id` (`[A-Za-z0-9._-]{8,128}`).
    public static string DeviceId(IPreferences prefs)
    {
        var existing = prefs.Get(DeviceIdKey);
        if (!string.IsNullOrWhiteSpace(existing) && existing.Length >= 8) return existing;
        var fresh = "win-" + Convert.ToHexString(RandomNumberGenerator.GetBytes(8)).ToLowerInvariant();
        prefs.Set(DeviceIdKey, fresh);
        return fresh;
    }
}

/// Port of Mac/iOS `HermesKit/Push/ViewingRules.swift` extended with desktop-wide (`AllChats`) presence
/// and WebSocket URI helper for `/api/plugins/hermes-hq-push/viewing/{device_id}`.
public static class ViewingRules
{
    public const double TtlSeconds = 90.0;
    public const double WsTtlSeconds = 120.0;
    public const double BeatSeconds = 20.0;
    public const double DesktopIdleSeconds = 120.0;
    public const double AtDeskIdleSeconds = 300.0;
    public const double FocusGraceSeconds = 45.0;

    public static readonly ViewingChat AllChatsTarget = new("*", "*");

    /// Returns what to report right now, or null if this PC should not suppress phone alerts.
    public static ViewingChat? Shown(bool active, ViewingChat? chat, DesktopPresenceMode mode, double? idleSeconds) =>
        Shown(active, chat, mode, idleSeconds, appOpen: active, atDesk: false, inactiveSeconds: null);

    /// Extended desktop presence rule: supports opt-in At Desk mode, background active PC in AllChats mode,
    /// and a short focus-loss grace window in CurrentChat mode.
    public static ViewingChat? Shown(
        bool active,
        ViewingChat? chat,
        DesktopPresenceMode mode,
        double? idleSeconds,
        bool appOpen,
        bool atDesk = false,
        double? inactiveSeconds = null)
    {
        if (!appOpen) return null;
        if (atDesk) return idleSeconds is > AtDeskIdleSeconds ? null : AllChatsTarget;
        if (mode == DesktopPresenceMode.Off) return null;
        if (idleSeconds is > DesktopIdleSeconds) return null;
        if (mode == DesktopPresenceMode.AllChats) return AllChatsTarget;
        var inGrace = active || (inactiveSeconds is >= 0 and <= FocusGraceSeconds);
        if (inGrace && chat is { Session.Length: > 0, Profile.Length: > 0 }) return chat;
        return null;
    }

    /// Suppresses duplicate non-heartbeat PUT/WS reports fired in rapid succession by window-change bursts.
    public static bool ShouldSendReport(
        ViewingChat shown,
        ViewingChat? reported,
        DateTimeOffset lastReportedAt,
        DateTimeOffset now,
        bool isHeartbeat) =>
        isHeartbeat || reported != shown || (now - lastReportedAt).TotalSeconds >= BeatSeconds - 2.0;

    /// What to send on this tick: report every beat while active, or clear once when no longer active.
    public static ViewingStep Step(ViewingChat? shown, ViewingChat? reported)
    {
        if (shown != null) return new ViewingStep(ViewingStepKind.Report, shown);
        return reported == null ? new ViewingStep(ViewingStepKind.Nothing) : new ViewingStep(ViewingStepKind.Clear);
    }

    public static string ViewingRoute(string deviceId) =>
        $"{PushPolicy.PluginRoute}/viewing/{Uri.EscapeDataString(deviceId)}";

    public static Uri? ViewingSocketUri(Uri? gatewayBase, string deviceId, string? basePath = null, string? ticket = null)
    {
        if (gatewayBase == null || string.IsNullOrWhiteSpace(deviceId)) return null;
        var scheme = gatewayBase.Scheme.ToLowerInvariant() switch
        {
            "https" => "wss",
            "http" => "ws",
            _ => null,
        };
        if (scheme == null) return null;
        var prefix = basePath ?? gatewayBase.AbsolutePath;
        var trimmedPrefix = string.IsNullOrEmpty(prefix) || prefix == "/" ? "" : prefix.TrimEnd('/');
        var url = $"{scheme}://{gatewayBase.Authority}{trimmedPrefix}{ViewingRoute(deviceId)}";
        if (!string.IsNullOrEmpty(ticket))
            url += $"?ticket={Uri.EscapeDataString(ticket)}";
        return new Uri(url);
    }
}
