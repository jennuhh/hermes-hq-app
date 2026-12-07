using Hermes.Core.Notifications;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

public class DesktopPresenceRulesTests
{
    private sealed class MemoryPreferences : IPreferences
    {
        private readonly Dictionary<string, string> _values = new(StringComparer.Ordinal);
        public string? Get(string key) => _values.TryGetValue(key, out var v) ? v : null;
        public void Set(string key, string? value)
        {
            if (value == null) _values.Remove(key);
            else _values[key] = value;
        }
    }

    [Fact]
    public void AllChatsKeepsPresenceWhileWorkingInOtherDesktopAppsUntilIdle()
    {
        var chat = new ViewingChat("s-1", "limen");

        // Foreground active = false (e.g. user is in Chrome), appOpen = true, idle = 15s -> keeps wildcard quiet.
        var shown = ViewingRules.Shown(
            active: false,
            chat: chat,
            mode: DesktopPresenceMode.AllChats,
            idleSeconds: 15,
            appOpen: true);
        Assert.Equal(ViewingRules.AllChatsTarget, shown);

        // Once system idle passes DesktopIdleSeconds (120s), presence drops.
        Assert.Null(ViewingRules.Shown(
            active: false,
            chat: chat,
            mode: DesktopPresenceMode.AllChats,
            idleSeconds: 121,
            appOpen: true));

        // When app is closing/closed, clears immediately.
        Assert.Null(ViewingRules.Shown(
            active: true,
            chat: chat,
            mode: DesktopPresenceMode.AllChats,
            idleSeconds: 5,
            appOpen: false));
    }

    [Fact]
    public void CurrentChatHonorsFocusGraceWindow()
    {
        var chat = new ViewingChat("s-1", "limen");

        // 10s after losing window focus -> within 45s grace window -> stays reported.
        Assert.Equal(chat, ViewingRules.Shown(
            active: false,
            chat: chat,
            mode: DesktopPresenceMode.CurrentChat,
            idleSeconds: 10,
            appOpen: true,
            inactiveSeconds: 10));

        // 60s after losing window focus -> past 45s grace window -> clears.
        Assert.Null(ViewingRules.Shown(
            active: false,
            chat: chat,
            mode: DesktopPresenceMode.CurrentChat,
            idleSeconds: 10,
            appOpen: true,
            inactiveSeconds: 60));
    }

    [Fact]
    public void OptInAtDeskOverridesOffModeAndPersists()
    {
        var prefs = new MemoryPreferences();
        Assert.False(DesktopPresencePrefs.LoadAtDesk(prefs));
        DesktopPresencePrefs.SaveAtDesk(prefs, true);
        Assert.True(DesktopPresencePrefs.LoadAtDesk(prefs));

        // Even if DesktopPresenceMode is Off and Hermes is unfocused, explicit opt-in At Desk holds wildcard quiet until 300s idle.
        Assert.Equal(ViewingRules.AllChatsTarget, ViewingRules.Shown(
            active: false,
            chat: null,
            mode: DesktopPresenceMode.Off,
            idleSeconds: 180,
            appOpen: true,
            atDesk: true));

        Assert.Null(ViewingRules.Shown(
            active: false,
            chat: null,
            mode: DesktopPresenceMode.Off,
            idleSeconds: 301,
            appOpen: true,
            atDesk: true));
    }

    [Fact]
    public void ShouldSendReportSuppressesNonHeartbeatBursts()
    {
        var now = DateTimeOffset.UtcNow;
        var target = ViewingRules.AllChatsTarget;

        // Same target sent 1s ago on non-heartbeat poke -> skip PUT storm
        Assert.False(ViewingRules.ShouldSendReport(target, target, now.AddSeconds(-1), now, isHeartbeat: false));

        // Heartbeat tick -> allow refresh
        Assert.True(ViewingRules.ShouldSendReport(target, target, now.AddSeconds(-1), now, isHeartbeat: true));

        // Target changed -> allow immediately
        Assert.True(ViewingRules.ShouldSendReport(new ViewingChat("s-2", "limen"), target, now.AddSeconds(-1), now, isHeartbeat: false));

        // Nearly beat interval elapsed -> allow
        Assert.True(ViewingRules.ShouldSendReport(target, target, now.AddSeconds(-19), now, isHeartbeat: false));
    }
}
