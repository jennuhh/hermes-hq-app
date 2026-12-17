using Hermes.Core.Settings;
using Hermes.Core.Transcripts;
using Xunit;

namespace Hermes.Core.Tests;

public class PersonalVisualsAndAudioTests
{
    [Fact]
    public void BotVisualPrefs_PersistsBackdropAndAvatarPerBotAndDetectsAnimatedFormats()
    {
        var store = new MemoryPreferences();
        var prefs = new BotVisualPrefs(store);

        Assert.Equal("Default", prefs.Summary());
        Assert.True(prefs.Get("otto").IsDefault);

        prefs.SetBackdropPreset("Otto", "ombreBlushLavender");
        prefs.SetCustomAvatar("otto", "otto-loop.gif");

        var reloaded = new BotVisualPrefs(store);
        var style = reloaded.Get("OTTO");
        Assert.Equal("ombreBlushLavender", style.BackdropPresetId);
        Assert.Equal("otto-loop.gif", style.CustomAvatarFileName);
        Assert.Equal("1 customized", reloaded.Summary());

        Assert.True(BotVisualPrefs.IsAnimatedAvatar("otto-loop.gif"));
        Assert.True(BotVisualPrefs.IsAnimatedAvatar("badge.WEBP"));
        Assert.False(BotVisualPrefs.IsAnimatedAvatar("still.png"));
        Assert.True(BotVisualPrefs.IsSupportedAvatarExtension("still.png"));
        Assert.False(BotVisualPrefs.IsSupportedAvatarExtension("readme.txt"));

        reloaded.ResetBot("otto");
        Assert.True(new BotVisualPrefs(store).Get("otto").IsDefault);
        Assert.Equal("Default", new BotVisualPrefs(store).Summary());
    }

    [Fact]
    public void SoundPackPrefs_PersistsCustomAudioPerEventAndClampsVolume()
    {
        var store = new MemoryPreferences();
        var prefs = new SoundPackPrefs(store);

        Assert.Equal(SoundPackPrefs.DefaultVolume, prefs.Volume);
        Assert.Equal("Built-in", prefs.Summary());

        prefs.Volume = 140;
        Assert.Equal(100, prefs.Volume);
        prefs.Volume = -10;
        Assert.Equal(0, prefs.Volume);
        prefs.Volume = 72;

        prefs.SetFileName(SoundPackEvent.ReplyComplete, "chime.mp3");
        prefs.SetFileName(SoundPackEvent.ApprovalNeeded, "ping.wav");

        var reloaded = new SoundPackPrefs(store);
        Assert.Equal(72, reloaded.Volume);
        Assert.Equal("chime.mp3", reloaded.GetFileName(SoundPackEvent.ReplyComplete));
        Assert.Equal("ping.wav", reloaded.GetFileName(SoundPackEvent.ApprovalNeeded));
        Assert.Null(reloaded.GetFileName(SoundPackEvent.BriefArrived));
        Assert.Equal("2 custom sounds", reloaded.Summary());

        Assert.True(SoundPackCatalog.IsSupportedAudioExtension("ding.wav"));
        Assert.True(SoundPackCatalog.IsSupportedAudioExtension("chime.MP3"));
        Assert.True(SoundPackCatalog.IsSupportedAudioExtension("tone.m4a"));
        Assert.False(SoundPackCatalog.IsSupportedAudioExtension("notes.md"));

        reloaded.ResetAll();
        Assert.Equal("Built-in", new SoundPackPrefs(store).Summary());
        Assert.Equal(SoundPackPrefs.DefaultVolume, new SoundPackPrefs(store).Volume);
    }

    [Fact]
    public void AmbientStatusRules_PrioritizesApprovalsThenActiveWorkThenPendingReview()
    {
        var idle = AmbientStatusRules.Compute(sessionBusy: false, runningToolName: null, openApprovals: 0, pendingSelfImprovements: 0);
        Assert.Equal(AmbientStatusKind.Idle, idle.Kind);
        Assert.Null(idle.Label);

        var pending = AmbientStatusRules.Compute(sessionBusy: false, runningToolName: null, openApprovals: 0, pendingSelfImprovements: 2);
        Assert.Equal(AmbientStatusKind.PendingReview, pending.Kind);
        Assert.Equal("2 pending review", pending.Label);
        Assert.Equal("self-improvement", pending.TargetPlace);

        var thinking = AmbientStatusRules.Compute(sessionBusy: true, runningToolName: null, openApprovals: 0, pendingSelfImprovements: 2);
        Assert.Equal(AmbientStatusKind.Thinking, thinking.Kind);
        Assert.Equal("Thinking…", thinking.Label);

        var tool = AmbientStatusRules.Compute(sessionBusy: true, runningToolName: "web_search", openApprovals: 0, pendingSelfImprovements: 2);
        Assert.Equal(AmbientStatusKind.RunningTool, tool.Kind);
        Assert.Equal("Running web_search…", tool.Label);

        var approval = AmbientStatusRules.Compute(sessionBusy: true, runningToolName: "web_search", openApprovals: 1, pendingSelfImprovements: 2);
        Assert.Equal(AmbientStatusKind.WaitingApproval, approval.Kind);
        Assert.Equal("Approval needed", approval.Label);
    }

    private sealed class MemoryPreferences : IPreferences
    {
        private readonly Dictionary<string, string> _data = new(StringComparer.Ordinal);
        public string? Get(string key) => _data.TryGetValue(key, out var v) ? v : null;
        public void Set(string key, string? value)
        {
            if (value == null) _data.Remove(key);
            else _data[key] = value;
        }
    }
}
