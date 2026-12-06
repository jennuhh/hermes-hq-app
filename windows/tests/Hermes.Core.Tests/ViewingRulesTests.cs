using Hermes.Core.Notifications;
using Hermes.Core.Transcripts;
using Xunit;

namespace Hermes.Core.Tests;

public sealed class ViewingRulesTests
{
    private sealed class MemPrefs : IPreferences
    {
        private readonly Dictionary<string, string> _map = [];
        public string? Get(string key) => _map.TryGetValue(key, out var v) ? v : null;
        public void Set(string key, string? value)
        {
            if (value == null) _map.Remove(key);
            else _map[key] = value;
        }
    }

    [Fact]
    public void CurrentChatReportsOpenChatWhenActiveAndNotIdle()
    {
        var chat = new ViewingChat("chat-1", "hermes");
        Assert.Equal(chat, ViewingRules.Shown(active: true, chat, DesktopPresenceMode.CurrentChat, idleSeconds: 10));
        Assert.Null(ViewingRules.Shown(active: true, chat: null, DesktopPresenceMode.CurrentChat, idleSeconds: 10));
        Assert.Null(ViewingRules.Shown(active: false, chat, DesktopPresenceMode.CurrentChat, idleSeconds: 10));
    }

    [Fact]
    public void AllChatsReportsWildcardEvenWithoutOpenChat()
    {
        Assert.Equal(ViewingRules.AllChatsTarget, ViewingRules.Shown(active: true, chat: null, DesktopPresenceMode.AllChats, idleSeconds: 5));
        Assert.Null(ViewingRules.Shown(active: false, chat: null, DesktopPresenceMode.AllChats, idleSeconds: 5));
    }

    [Fact]
    public void IdlePastThresholdClearsPresence()
    {
        var chat = new ViewingChat("chat-1", "hermes");
        Assert.Null(ViewingRules.Shown(active: true, chat, DesktopPresenceMode.CurrentChat, idleSeconds: 121));
        Assert.Null(ViewingRules.Shown(active: true, chat, DesktopPresenceMode.AllChats, idleSeconds: 125));
        Assert.Equal(chat, ViewingRules.Shown(active: true, chat, DesktopPresenceMode.CurrentChat, idleSeconds: 120));
    }

    [Fact]
    public void OffModeNeverReports()
    {
        var chat = new ViewingChat("chat-1", "hermes");
        Assert.Null(ViewingRules.Shown(active: true, chat, DesktopPresenceMode.Off, idleSeconds: 0));
    }

    [Fact]
    public void StepTransitionsMatchMacRules()
    {
        var chat = new ViewingChat("chat-1", "hermes");
        Assert.Equal(new ViewingStep(ViewingStepKind.Nothing), ViewingRules.Step(null, null));
        Assert.Equal(new ViewingStep(ViewingStepKind.Report, chat), ViewingRules.Step(chat, null));
        Assert.Equal(new ViewingStep(ViewingStepKind.Report, chat), ViewingRules.Step(chat, chat));
        Assert.Equal(new ViewingStep(ViewingStepKind.Clear), ViewingRules.Step(null, chat));
    }

    [Fact]
    public void PrefsRoundTripAndGenerateStableDeviceId()
    {
        var prefs = new MemPrefs();
        Assert.Equal(DesktopPresenceMode.CurrentChat, DesktopPresencePrefs.Load(prefs));
        DesktopPresencePrefs.Save(prefs, DesktopPresenceMode.AllChats);
        Assert.Equal(DesktopPresenceMode.AllChats, DesktopPresencePrefs.Load(prefs));
        DesktopPresencePrefs.Save(prefs, DesktopPresenceMode.Off);
        Assert.Equal(DesktopPresenceMode.Off, DesktopPresencePrefs.Load(prefs));

        var id1 = DesktopPresencePrefs.DeviceId(prefs);
        var id2 = DesktopPresencePrefs.DeviceId(prefs);
        Assert.Equal(id1, id2);
        Assert.StartsWith("win-", id1);
        Assert.InRange(id1.Length, 8, 128);
    }

    [Fact]
    public void ViewingSocketUriMapsHttpAndHttpsToWsAndWss()
    {
        var wss = ViewingRules.ViewingSocketUri(new Uri("https://example.test:9119/"), "win-12345678");
        Assert.Equal("wss://example.test:9119/api/plugins/hermes-hq-push/viewing/win-12345678", wss?.AbsoluteUri);

        var ws = ViewingRules.ViewingSocketUri(new Uri("http://127.0.0.1:9119"), "win-12345678");
        Assert.Equal("ws://127.0.0.1:9119/api/plugins/hermes-hq-push/viewing/win-12345678", ws?.AbsoluteUri);

        var defaultPortWithBasePath = ViewingRules.ViewingSocketUri(new Uri("https://example.test"), "win-12345678", "/hermes/", "tkt+1");
        Assert.Equal("wss://example.test/hermes/api/plugins/hermes-hq-push/viewing/win-12345678?ticket=tkt%2B1", defaultPortWithBasePath?.AbsoluteUri);
    }
}
