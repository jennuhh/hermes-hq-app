using System.Text.Json.Nodes;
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
        public string NextWords { get; set; } = "hello world";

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
            return new TalkTake(wav, 1.0, NextWords);
        }

        public void EmitPcm(short[] pcm) => PcmCaptured?.Invoke(pcm);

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
        public string Scope => "otto|main";
        public string Profile => "otto";
        public string BotName => "Otto";
        public bool IsBusy { get; private set; }
        public SpokenReply? Reply { get; private set; }
        public List<string> SentTurns { get; } = [];
        public event Action? Changed;
        public SpokenReply? NewestReply() => Reply;
        public IReadOnlyList<(string Role, string Text)> RecentHistory(int maxMessages = 10) => [];
        public Task<SendOutcome> SendTurnAsync(string text, CancellationToken ct = default)
        {
            SentTurns.Add(text);
            IsBusy = true;
            return Task.FromResult(SendOutcome.Accepted);
        }
        public void CompleteReply(string id, string text)
        {
            Reply = new SpokenReply(id, text, Pending: false);
            IsBusy = false;
            Changed?.Invoke();
        }
        public Task StopTurnAsync() { IsBusy = false; return Task.CompletedTask; }
    }

    private sealed class StubVoiceGateway : IVoiceGateway
    {
        public TalkConfig Config { get; set; } = new(true, true, LiveOffered: true, GrokOffered: false);
        public Task<TalkConfig> ConfigAsync(string? profile, CancellationToken ct = default) => Task.FromResult(Config);
        public Task<string> TranscribeAsync(byte[] audio, string mime, string? profile, CancellationToken ct = default) => Task.FromResult("");
        public Task<SpeechClip> SpeakAsync(string text, string? voice, string? profile, CancellationToken ct = default) =>
            Task.FromResult(new SpeechClip([1, 2], "audio/wav", text));
        public Task<LiveVoiceStatus> LiveStatusAsync(string? profile, CancellationToken ct = default) =>
            Task.FromResult(new LiveVoiceStatus(true, true, "alloy", "gpt-4o-realtime"));
        public Task<VoiceLease> LiveSessionAsync(string? profile, string? voice, CancellationToken ct = default) =>
            Task.FromResult(new VoiceLease("tok", new Uri("wss://example.com/realtime"), "gpt-4o-realtime", voice ?? "alloy", null));
        public Task<GrokLiveStatus> GrokStatusAsync(string? profile, CancellationToken ct = default) =>
            Task.FromResult(GrokLiveStatus.Unavailable);
        public Task<GrokLiveSession> GrokSessionAsync(string? profile, string? voice, CancellationToken ct = default) =>
            throw new NotSupportedException();
    }

    private sealed class StubLiveTransport : ILiveVoiceTransport
    {
        public List<string> Controls { get; } = [];
        public List<byte[]> AudioSent { get; } = [];
        public event Action<LiveServerEvent>? EventReceived;

        public Task ConnectAsync(TalkEngine engine, VoiceLease? gptLease, GrokLiveSession? grokSession, string instructions,
            CancellationToken ct = default) => Task.CompletedTask;
        public Task SendAudioAsync(ReadOnlyMemory<byte> pcm24k, CancellationToken ct = default)
        {
            AudioSent.Add(pcm24k.ToArray());
            return Task.CompletedTask;
        }
        public Task SendControlAsync(string json, CancellationToken ct = default)
        {
            Controls.Add(json);
            return Task.CompletedTask;
        }
        public Task CloseAsync(CancellationToken ct = default) => Task.CompletedTask;
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
        public void Emit(LiveServerEvent ev) => EventReceived?.Invoke(ev);
    }

    [Fact]
    public async Task PushToTalkStartsMutedReMutesAfterCompletedReplyTurnAndHandlesTurnTwo()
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

        // Turn 1
        ctrl.BeginPushToTalk();
        Assert.True(ctrl.IsPttHeld);
        Assert.Equal(TalkStatus.Listening, ctrl.CurrentState.Status);

        ctrl.EndPushToTalk();
        Assert.False(ctrl.IsPttHeld);
        Assert.Contains("hello world", chat.SentTurns);

        // Bot reply completes & finishes speaking -> must re-mute instead of staying hot.
        chat.CompleteReply("r1", "All set.");
        await Task.Delay(50);

        Assert.Equal(TalkStatus.Muted, ctrl.CurrentState.Status);
        Assert.False(capture.IsCapturing);

        // Turn 2 still works in PTT mode.
        capture.NextWords = "second turn";
        ctrl.BeginPushToTalk();
        Assert.True(ctrl.IsPttHeld);
        Assert.Equal(TalkStatus.Listening, ctrl.CurrentState.Status);
        ctrl.EndPushToTalk();
        Assert.Contains("second turn", chat.SentTurns);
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

    [Fact]
    public async Task LivePushToTalkGuardsStartingDisablesServerVadAndSkipsEmptyCommit()
    {
        var prefs = new MemoryPreferences();
        TalkPrefs.SetPushToTalk(prefs, true);
        var capture = new StubCapture();
        var speaker = new StubSpeaker();
        var chat = new StubChatBridge();
        var gateway = new StubVoiceGateway();
        var transport = new StubLiveTransport();
        using var ctrl = new TalkController(capture, speaker, prefs, gateway, () => transport);

        await ctrl.StartAsync(chat, TalkEngine.GptLive);
        await Task.Delay(30);

        // While Status == Starting (before SessionReady), BeginPushToTalk must be ignored.
        Assert.Equal(TalkStatus.Starting, ctrl.CurrentState.Status);
        ctrl.BeginPushToTalk();
        Assert.False(ctrl.IsPttHeld);

        // Session.update disables server_vad for PTT.
        Assert.Contains(transport.Controls, json =>
        {
            var node = JsonNode.Parse(json);
            return node?["type"]?.GetValue<string>() == "session.update"
                && node["session"] is JsonObject s
                && s.ContainsKey("turn_detection")
                && s["turn_detection"] == null;
        });

        transport.Emit(new LiveServerEvent.SessionReady());
        Assert.Equal(TalkStatus.Muted, ctrl.CurrentState.Status);

        // Empty short tap does NOT emit input_audio_buffer.commit.
        ctrl.BeginPushToTalk();
        Assert.True(ctrl.IsPttHeld);
        Assert.Equal(TalkStatus.Listening, ctrl.CurrentState.Status);
        ctrl.EndPushToTalk();
        Assert.Equal(TalkStatus.Muted, ctrl.CurrentState.Status);
        Assert.DoesNotContain(transport.Controls, json => json.Contains("input_audio_buffer.commit", StringComparison.Ordinal));

        // Real utterance >= DefaultChunkBytes commits and requests response, then re-mutes.
        ctrl.BeginPushToTalk();
        capture.EmitPcm(new short[2400]); // 16k -> 24k resampled to 3600 samples = 7200 bytes (>= 4800)
        ctrl.EndPushToTalk();
        Assert.Equal(TalkStatus.Muted, ctrl.CurrentState.Status);
        Assert.Contains(transport.Controls, json => json.Contains("input_audio_buffer.commit", StringComparison.Ordinal));
        Assert.Contains(transport.Controls, json => json.Contains("response.create", StringComparison.Ordinal));
    }

    [Fact]
    public void LiveVoiceWireTreatsEmptyCommitInvalidRequestAsNonFatal()
    {
        var ev = LiveVoiceWire.ParseEvent("""
        {"type":"error","error":{"type":"invalid_request_error","code":"input_audio_buffer_commit_empty","message":"buffer too small"}}
        """);
        var err = Assert.IsType<LiveServerEvent.Error>(ev);
        Assert.False(err.Fatal);
    }
}
