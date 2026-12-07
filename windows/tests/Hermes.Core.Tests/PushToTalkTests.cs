using Hermes.Core.Chat;
using Hermes.Core.Transcripts;
using Hermes.Core.Voice;

namespace Hermes.Core.Tests;

public class PushToTalkTests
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

    private sealed class StubCapture : ITalkCapturing
    {
        public bool IsCapturing { get; private set; }
        public bool IsMuted { get; set; }
        public bool BargeInEnabled { get; set; }
        public int SampleRate => 16000;

        public event Action<double>? LevelChanged;
        public event Action? SpeechStarted;
        public event Action<TalkTake>? TakeCompleted;
        public event Action? BargeInDetected;
        public event Action<short[]>? PcmCaptured;
        public event Action<TalkCaptureError, string>? Failed;

        public Task StartAsync(CancellationToken ct = default)
        {
            IsCapturing = true;
            return Task.CompletedTask;
        }

        public TalkTake? FlushNow()
        {
            var wav = new byte[] { 1, 2, 3 };
            return new TalkTake(wav, 1.0, "hello world");
        }

        public void Stop() => IsCapturing = false;
        public void Dispose() { }
    }

    private sealed class StubSpeaker : ITalkSpeaker
    {
        public bool IsSpeaking { get; private set; }
        public event Action<double>? LevelChanged;
        public Task<TalkSpeechOutcome> SpeakAsync(string text, Func<string, CancellationToken, Task<SpeechClip>>? gatewaySpeak, CancellationToken ct = default) =>
            Task.FromResult(TalkSpeechOutcome.Completed);
        public void PlayPcmChunk(ReadOnlySpan<byte> pcm24k) { }
        public void FlushPcm() { }
        public void Stop() => IsSpeaking = false;
        public void Dispose() { }
    }

    private sealed class StubChatBridge : ITalkChatBridge
    {
        public string Scope => "limen|main";
        public string Profile => "limen";
        public string BotName => "Limen";
        public bool IsBusy { get; private set; }
        public List<string> SentTurns { get; } = [];
        public event Action? Changed;
        public SpokenReply? NewestReply() => null;
        public IReadOnlyList<(string Role, string Text)> RecentHistory(int maxMessages = 10) => [];
        public Task<SendOutcome> SendTurnAsync(string text, CancellationToken ct = default)
        {
            SentTurns.Add(text);
            return Task.FromResult(SendOutcome.Accepted);
        }
        public Task StopTurnAsync() => Task.CompletedTask;
    }

    [Fact]
    public async Task PushToTalkStartsMutedHoldUnmutesAndReleaseFlushesTurn()
    {
        var prefs = new MemoryPreferences();
        Assert.False(TalkPrefs.PushToTalk(prefs));
        TalkPrefs.SetPushToTalk(prefs, true);
        Assert.True(TalkPrefs.PushToTalk(prefs));

        var capture = new StubCapture();
        var speaker = new StubSpeaker();
        var chat = new StubChatBridge();
        using var ctrl = new TalkController(capture, speaker, prefs);

        await ctrl.StartAsync(chat, TalkEngine.Classic);
        Assert.True(ctrl.IsPushToTalk);
        Assert.False(ctrl.IsPttHeld);
        Assert.Equal(TalkStatus.Muted, ctrl.CurrentState.Status);
        Assert.False(capture.IsCapturing);

        ctrl.BeginPushToTalk();
        Assert.True(ctrl.IsPttHeld);
        Assert.Equal(TalkStatus.Listening, ctrl.CurrentState.Status);

        ctrl.EndPushToTalk();
        Assert.False(ctrl.IsPttHeld);
        Assert.Contains("hello world", chat.SentTurns);
    }

    [Fact]
    public async Task TogglingPushToTalkOnAndOffUpdatesActiveSessionMuteState()
    {
        var prefs = new MemoryPreferences();
        var capture = new StubCapture();
        var speaker = new StubSpeaker();
        var chat = new StubChatBridge();
        using var ctrl = new TalkController(capture, speaker, prefs);

        await ctrl.StartAsync(chat, TalkEngine.Classic);
        Assert.Equal(TalkStatus.Listening, ctrl.CurrentState.Status);

        ctrl.SetPushToTalk(true);
        Assert.True(ctrl.IsPushToTalk);
        Assert.Equal(TalkStatus.Muted, ctrl.CurrentState.Status);

        ctrl.SetPushToTalk(false);
        Assert.False(ctrl.IsPushToTalk);
        Assert.Equal(TalkStatus.Listening, ctrl.CurrentState.Status);
    }
}
