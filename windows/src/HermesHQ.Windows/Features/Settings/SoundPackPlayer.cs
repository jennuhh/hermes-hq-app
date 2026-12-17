using Hermes.Core.Settings;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;
using Windows.Media.Core;
using Windows.Media.Playback;

namespace HermesHQ.Features.Settings;

/// Plays custom local Sound Pack files (.wav, .mp3, .m4a, .ogg, .flac) per app event with volume control,
/// falling back to the built-in synth `CompletionCue` for `ReplyComplete` when no custom file is set.
internal static class SoundPackPlayer
{
    public static SoundPackPrefs Prefs { get; } = new(FilePreferences.Shared);
    public static string SoundsFolder => Path.Combine(AppPaths.Root, "sounds");

    private static MediaPlayer? _player;
    private static MediaSource? _playing;

    public static string? ResolveCustomSoundPath(SoundPackEvent evt)
    {
        var file = Prefs.GetFileName(evt);
        if (string.IsNullOrWhiteSpace(file)) return null;
        var full = Path.Combine(SoundsFolder, file);
        return File.Exists(full) ? full : null;
    }

    public static void PlayEvent(SoundPackEvent evt, int builtInFallbackVariant = -1)
    {
        if (AppShutdown.Stopping) return;
        if (ResolveCustomSoundPath(evt) is { } path)
        {
            PlayFile(path);
            return;
        }
        if (builtInFallbackVariant >= 0)
            CompletionCue.Play(builtInFallbackVariant);
    }

    public static void PlayFile(string fullPath)
    {
        if (AppShutdown.Stopping || string.IsNullOrWhiteSpace(fullPath) || !File.Exists(fullPath)) return;
        try
        {
            _player ??= new MediaPlayer { AudioCategory = MediaPlayerAudioCategory.SoundEffects };
            _player.Volume = Math.Clamp(Prefs.Volume / 100.0, 0.0, 1.0);
            var next = MediaSource.CreateFromUri(new Uri(fullPath));
            try { _player.Source = next; }
            catch { next.Dispose(); throw; }
            var previous = _playing;
            _playing = next;
            previous?.Dispose();
            _player.Play();
        }
        catch (Exception x)
        {
            AppLog.Note("sound", $"custom sound failed: {x.GetType().Name}");
        }
    }

    internal static void StopForQuit()
    {
        var player = _player;
        var playing = _playing;
        _player = null;
        _playing = null;
        try { player?.Dispose(); }
        finally { playing?.Dispose(); }
    }
}
