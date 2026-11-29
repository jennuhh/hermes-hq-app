using Hermes.Core.Kanban;
using Hermes.Core.Voice;

namespace Hermes.Core.Tests;

/// Dictation in Kanban comments on Windows: pure draft insertion and availability helpers, full `DictationController`
/// round-trip under a Kanban scope, isolation from chat dictation, and source wiring in `KanbanTaskPanel.cs`.
public sealed class KanbanCommentDictationTests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"hq-kanban-dictation-{Guid.NewGuid():N}");

    public KanbanCommentDictationTests() => Directory.CreateDirectory(_tempDir);

    public void Dispose()
    {
        try { if (Directory.Exists(_tempDir)) Directory.Delete(_tempDir, recursive: true); } catch (IOException) { }
    }

    private sealed class FakeCapture(string tempDir) : IDictationCapturing
    {
        public MemoMicPermission Permission { get; set; } = MemoMicPermission.Granted;
        public int SampleRate => 16000;
        public Task<bool> RequestPermissionAsync() => Task.FromResult(true);
        public event Action<double, double>? LevelChanged;
        public event Action<short[]>? PcmCaptured;
        public event Action<DictationCaptureError, string>? Interrupted;
        public int Cancelled { get; private set; }

        public Task StartAsync(double limitSeconds, CancellationToken ct = default) => Task.CompletedTask;
        public void EmitLevel(double level, double seconds) => LevelChanged?.Invoke(level, seconds);
        public void EmitPcm(short[] pcm) => PcmCaptured?.Invoke(pcm);
        public void EmitInterrupt(DictationCaptureError err, string msg) => Interrupted?.Invoke(err, msg);

        public Task<DictationTake?> StopAsync(bool cancel)
        {
            if (cancel) { Cancelled++; return Task.FromResult<DictationTake?>(null); }
            var file = Path.Combine(tempDir, $"take-{Guid.NewGuid():N}.wav");
            File.WriteAllBytes(file, TalkWave.EncodeWav([1000, -1000, 2000, -2000], 16000));
            return Task.FromResult<DictationTake?>(new DictationTake(file, "audio/wav", 1.5));
        }

        public void Dispose() { }
    }

    private sealed class FakeGateway(string transcript) : IVoiceGateway
    {
        public TalkConfig Config { get; set; } = TalkConfig.Default;
        public Task<TalkConfig> ConfigAsync(string? profile, CancellationToken ct = default) => Task.FromResult(Config);
        public Task<string> TranscribeAsync(byte[] audio, string mime, string? profile, CancellationToken ct = default) => Task.FromResult(transcript);
        public Task<SpeechClip> SpeakAsync(string text, string? voice, string? profile, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<LiveVoiceStatus> LiveStatusAsync(string? profile, CancellationToken ct = default) => Task.FromResult(LiveVoiceStatus.Unavailable);
        public Task<VoiceLease> LiveSessionAsync(string? profile, string? voice, CancellationToken ct = default) => throw new NotSupportedException();
        public Task<GrokLiveStatus> GrokStatusAsync(string? profile, CancellationToken ct = default) => Task.FromResult(GrokLiveStatus.Unavailable);
        public Task<GrokLiveSession> GrokSessionAsync(string? profile, string? voice, CancellationToken ct = default) => throw new NotSupportedException();
    }

    [Fact]
    public void InsertDictationSpacesCleanlyAtEdgesMiddleAndSelection()
    {
        Assert.Equal(("check the build", 15), KanbanCommentDraft.InsertDictation("", 0, 0, "  check the build  "));
        Assert.Equal(("Note: check the build", 21), KanbanCommentDraft.InsertDictation("Note:", 5, 0, "check the build"));
        Assert.Equal(("Note: check the build", 21), KanbanCommentDraft.InsertDictation("Note: ", 6, 0, "check the build"));
        Assert.Equal(("Line 1\ncheck the build", 22), KanbanCommentDraft.InsertDictation("Line 1\n", 7, 0, "check the build"));
        Assert.Equal(("Hello brave world", 12), KanbanCommentDraft.InsertDictation("Hello world", 6, 0, "brave"));
        Assert.Equal(("Hello otto", 10), KanbanCommentDraft.InsertDictation("Hello ivy", 6, 3, "otto"));
        Assert.Equal(("Keep me", 7), KanbanCommentDraft.InsertDictation("Keep me", 99, 0, "   "));
    }

    [Fact]
    public void CanDictateRequiresWritableGatewayClientIdleSendAndNoOtherDictation()
    {
        Assert.True(KanbanCommentDraft.CanDictate(readOnlyGateway: false, hasClient: true, sending: false, dictatingElsewhere: false, dictatingHere: false));
        Assert.False(KanbanCommentDraft.CanDictate(readOnlyGateway: true, hasClient: true, sending: false, dictatingElsewhere: false, dictatingHere: false));
        Assert.False(KanbanCommentDraft.CanDictate(readOnlyGateway: false, hasClient: false, sending: false, dictatingElsewhere: false, dictatingHere: false));
        Assert.False(KanbanCommentDraft.CanDictate(readOnlyGateway: false, hasClient: true, sending: true, dictatingElsewhere: false, dictatingHere: false));
        Assert.False(KanbanCommentDraft.CanDictate(readOnlyGateway: false, hasClient: true, sending: false, dictatingElsewhere: true, dictatingHere: false));
        Assert.False(KanbanCommentDraft.CanDictate(readOnlyGateway: false, hasClient: true, sending: false, dictatingElsewhere: false, dictatingHere: true));
    }

    [Fact]
    public async Task KanbanScopeDictationDeliversOnlyToItsTaskAndCancelsCleanly()
    {
        var capture = new FakeCapture(_tempDir);
        var gateway = new FakeGateway("deploy after tests pass");
        using var ctrl = new DictationController(capture, gateway);

        var scope1 = "kanban|acct1|default|t_1|0";
        var scope2 = "kanban|acct1|default|t_2|1";
        var draft1 = "Please";
        var draft2 = "";

        ctrl.Completed += (scope, text) =>
        {
            if (scope == scope1) (draft1, _) = KanbanCommentDraft.InsertDictation(draft1, draft1.Length, 0, text);
            if (scope == scope2) (draft2, _) = KanbanCommentDraft.InsertDictation(draft2, draft2.Length, 0, text);
        };

        await ctrl.StartAsync(scope1);
        Assert.True(ctrl.IsActiveIn(scope1));
        Assert.False(ctrl.IsActiveIn(scope2));

        await ctrl.DoneAsync();
        Assert.Equal("Please Deploy after tests pass", draft1);
        Assert.Equal("", draft2);

        // Cancelling when switching to another task delivers nothing.
        await ctrl.StartAsync(scope1);
        Assert.True(ctrl.IsActiveIn(scope1));
        ctrl.Cancel();
        Assert.False(ctrl.IsActive);
        Assert.Equal("Please Deploy after tests pass", draft1);
    }

    private static string WinSource(params string[] relative)
    {
        var dir = AppContext.BaseDirectory;
        while (!File.Exists(Path.Combine(dir, "HermesHQ.sln")))
            dir = Path.GetDirectoryName(dir) ?? throw new InvalidOperationException("no windows dir");
        return File.ReadAllText(Path.Combine([dir, "src", "HermesHQ.Windows", .. relative]));
    }

    [Fact]
    public void KanbanTaskPanelWiresDictationControlsAndLifecycleGuards()
    {
        var panel = WinSource("Features", "Kanban", "KanbanTaskPanel.cs");
        Assert.Contains("kanban.task.dictate", panel);
        Assert.Contains("DictationRowView", panel);
        Assert.Contains("MemoNoticeCardView", panel);
        Assert.Contains("DictationFeature.StartDictation(DictationScope)", panel);
        Assert.Contains("DictationFeature.InsertAtCaret(_commentBox, text)", panel);
        Assert.Contains("CancelDictationHere();", panel);
        Assert.Contains("KanbanCommentDraft.CanDictate(", panel);
    }
}
