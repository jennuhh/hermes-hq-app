using System.Text.Json;
using Hermes.Core.Transcripts;
using HermesHQ.Services;

namespace HermesHQ.Features.Transcript;

/// The device's display preferences (the Mac's UserDefaults): one JSON file under LocalAppData\HermesHQ. An
/// unpackaged app has no ApplicationData, so this stands in for it. Values are strings; a null removes the key.
public sealed class FilePreferences : IPreferences
{
    private readonly string _path;
    private readonly object _lock = new();
    private Dictionary<string, string> _values;

    public FilePreferences(string path)
    {
        _path = path;
        try { _values = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path)) ?? []; }
        catch (Exception x) when (x is IOException or JsonException or UnauthorizedAccessException) { _values = []; }
    }

    public static FilePreferences Shared { get; } = new(Path.Combine(AppPaths.Root, "preferences.json"));

    public string? Get(string key)
    {
        lock (_lock) return _values.GetValueOrDefault(key);
    }

    private readonly object _writer = new();
    private System.Threading.Timer? _deferred;
    private bool _dirty;

    public void Set(string key, string? value) => Set(key, value, defer: false);

    public void Set(string key, string? value, bool defer)
    {
        lock (_lock)
        {
            if (_values.GetValueOrDefault(key) == value && !_dirty) return;
            if (value == null) _values.Remove(key); else _values[key] = value;
            _dirty = true;
            if (defer)
            {
                (_deferred ??= new System.Threading.Timer(_ => Flush())).Change(250, System.Threading.Timeout.Infinite);
                return;
            }
        }
        Flush();
    }

    public void Flush()
    {
        lock (_writer)
        {
            string json;
            lock (_lock)
            {
                if (!_dirty) return;
                _dirty = false;
                json = JsonSerializer.Serialize(_values);
            }
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
                File.WriteAllText(_path + ".tmp", json);
                File.Move(_path + ".tmp", _path, overwrite: true);
            }
            catch (Exception x) when (x is IOException or UnauthorizedAccessException)
            {
                lock (_lock) _dirty = true;
                AppLog.Note("prefs", "couldn't save");
            }
        }
    }
}
