using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Hermes.Core.LocalModels;

public enum VramFitStatus
{
    FitsVram,
    HybridOffload,
    HeavyOffload,
}

public sealed record LocalGgufModel(
    string FileName,
    string FullPath,
    long SizeBytes,
    string QuantTag,
    VramFitStatus VramFit,
    string VramFitLabel,
    double? LastBenchTokPerSec);

public sealed record LocalSseDelta(
    string? Content,
    string? ReasoningContent,
    bool Done,
    double? PredictedPerSecond,
    int? PredictedTokens,
    int? PromptTokens);

public sealed record LocalHealthStatus(bool Ready, bool Loading, string Label);

public sealed record LocalSlotsMetrics(int ContextUsed, int ContextMax);

/// Scans a local folder on disk for `.gguf` weights only (never downloads models).
public static partial class LocalModelsScanner
{
    public const string DefaultLabDir = @"E:\limen-lab";
    public const long DefaultGpuVramBytes = 8L * 1024 * 1024 * 1024; // 8 GiB RTX 4060

    public static IReadOnlyList<LocalGgufModel> ScanDirectory(
        string? directory,
        IReadOnlyDictionary<string, double>? benchByFile = null,
        long gpuVramBytes = DefaultGpuVramBytes)
    {
        if (string.IsNullOrWhiteSpace(directory) || !Directory.Exists(directory))
            return [];

        var results = new List<LocalGgufModel>();
        try
        {
            foreach (var file in Directory.EnumerateFiles(directory, "*.gguf", SearchOption.TopDirectoryOnly))
            {
                try
                {
                    var info = new FileInfo(file);
                    var name = info.Name;
                    var quant = ExtractQuantTag(name);
                    var (fit, fitLabel) = EvaluateVramFit(info.Length, gpuVramBytes);
                    double? bench = benchByFile != null && benchByFile.TryGetValue(name, out var tps) ? tps : null;
                    results.Add(new LocalGgufModel(name, info.FullName, info.Length, quant, fit, fitLabel, bench));
                }
                catch { }
            }
        }
        catch { }

        return results
            .OrderBy(m => m.FileName, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    public static string ExtractQuantTag(string fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName)) return "GGUF";
        var stem = Path.GetFileNameWithoutExtension(fileName);
        var match = QuantRx().Match(stem);
        return match.Success ? match.Value.ToUpperInvariant() : "GGUF";
    }

    public static (VramFitStatus Status, string Label) EvaluateVramFit(long sizeBytes, long gpuVramBytes = DefaultGpuVramBytes)
    {
        if (gpuVramBytes <= 0) return (VramFitStatus.HybridOffload, "Hybrid GPU+CPU");
        var ratio = (double)sizeBytes / gpuVramBytes;
        if (ratio <= 0.82)
            return (VramFitStatus.FitsVram, "Fits 8GB VRAM");
        if (ratio <= 2.60)
            return (VramFitStatus.HybridOffload, "Hybrid GPU+CPU");
        return (VramFitStatus.HeavyOffload, "Heavy CPU offload");
    }

    public static string FormatSize(long bytes)
    {
        if (bytes >= 1024L * 1024 * 1024)
            return $"{bytes / (1024.0 * 1024 * 1024):0.0} GB";
        if (bytes >= 1024L * 1024)
            return $"{bytes / (1024.0 * 1024):0.0} MB";
        return $"{bytes:N0} B";
    }

    [GeneratedRegex(@"(?:UD-)?(?:IQ[1-4]_(?:XXS|XS|S|M|NL)|Q[2-8]_(?:K_(?:XL|L|M|S|XS)|0|1|K)|F16|BF16|F32|MXFP4)", RegexOptions.IgnoreCase)]
    private static partial Regex QuantRx();
}

/// Builds the tuned hybrid launch arguments for native Windows `llama-server.exe`.
/// Keeps `-ngl 99 --n-cpu-moe 999 -fa 1` strictly intact (never `-ngl 999`).
public static class LocalLlamaArgs
{
    public const string DefaultHost = "127.0.0.1";
    public const int DefaultPort = 8080;

    public static IReadOnlyList<string> BuildArgumentList(string modelPath, int port = DefaultPort)
    {
        return
        [
            "-m", modelPath,
            "-ngl", "99",
            "--n-cpu-moe", "999",
            "-fa", "1",
            "--host", DefaultHost,
            "--port", port.ToString(CultureInfo.InvariantCulture),
        ];
    }

    public static string BuildCommandLine(string modelPath, int port = DefaultPort) =>
        $"-m \"{modelPath}\" -ngl 99 --n-cpu-moe 999 -fa 1 --host {DefaultHost} --port {port.ToString(CultureInfo.InvariantCulture)}";

    public static Uri BaseUri(int port = DefaultPort) =>
        new($"http://{DefaultHost}:{port.ToString(CultureInfo.InvariantCulture)}");
}

/// Persists last measured generation speed (`tok/s`) per GGUF filename.
public sealed class LocalBenchStore
{
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true };
    private readonly string _path;
    private readonly object _gate = new();
    private Dictionary<string, double>? _cache;

    public LocalBenchStore(string path)
    {
        _path = path;
    }

    public IReadOnlyDictionary<string, double> Snapshot()
    {
        lock (_gate)
        {
            EnsureLoadedLocked();
            return new Dictionary<string, double>(_cache!, StringComparer.OrdinalIgnoreCase);
        }
    }

    public void Record(string fileName, double tokPerSec)
    {
        if (string.IsNullOrWhiteSpace(fileName) || double.IsNaN(tokPerSec) || double.IsInfinity(tokPerSec) || tokPerSec <= 0)
            return;
        lock (_gate)
        {
            EnsureLoadedLocked();
            _cache![fileName.Trim()] = Math.Round(tokPerSec, 1);
            SaveLocked();
        }
    }

    private void EnsureLoadedLocked()
    {
        if (_cache != null) return;
        try
        {
            if (File.Exists(_path))
            {
                var parsed = JsonSerializer.Deserialize<Dictionary<string, double>>(File.ReadAllText(_path));
                if (parsed != null)
                {
                    _cache = new Dictionary<string, double>(parsed, StringComparer.OrdinalIgnoreCase);
                    return;
                }
            }
        }
        catch { }
        _cache = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase);
    }

    private void SaveLocked()
    {
        try
        {
            var dir = Path.GetDirectoryName(_path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = _path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(_cache, JsonOpts));
            File.Move(tmp, _path, overwrite: true);
        }
        catch { }
    }
}

/// Parses OpenAI-compatible SSE chunks and llama.cpp health/slot payloads directly from `127.0.0.1:8080`.
public static class LocalChatSseParser
{
    public static LocalSseDelta? ParseLine(string? rawLine)
    {
        if (string.IsNullOrWhiteSpace(rawLine)) return null;
        var line = rawLine.Trim();
        if (!line.StartsWith("data:", StringComparison.Ordinal)) return null;
        var payload = line[5..].Trim();
        if (payload.Length == 0) return null;
        if (string.Equals(payload, "[DONE]", StringComparison.Ordinal))
            return new LocalSseDelta(null, null, Done: true, null, null, null);

        try
        {
            var root = JsonNode.Parse(payload) as JsonObject;
            if (root == null) return null;

            string? content = null;
            string? reasoning = null;
            if (root["choices"] is JsonArray choices && choices.Count > 0 && choices[0] is JsonObject first)
            {
                var delta = first["delta"] as JsonObject ?? first["message"] as JsonObject;
                content = delta?["content"]?.GetValue<string>();
                reasoning = delta?["reasoning_content"]?.GetValue<string>();
            }

            double? tps = null;
            int? predicted = null;
            int? prompt = null;

            if (root["timings"] is JsonObject timings)
            {
                if (timings["predicted_per_second"] is JsonValue v && v.TryGetValue(out double d) && d > 0)
                    tps = d;
                if (timings["predicted_n"] is JsonValue pn && pn.TryGetValue(out int pni))
                    predicted = pni;
                if (timings["prompt_n"] is JsonValue pr && pr.TryGetValue(out int pri))
                    prompt = pri;
            }

            if (root["usage"] is JsonObject usage)
            {
                if (predicted == null && usage["completion_tokens"] is JsonValue ct && ct.TryGetValue(out int cti))
                    predicted = cti;
                if (prompt == null && usage["prompt_tokens"] is JsonValue pt && pt.TryGetValue(out int pti))
                    prompt = pti;
            }

            return new LocalSseDelta(content, reasoning, Done: false, tps, predicted, prompt);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static LocalHealthStatus ParseHealth(string? body, int statusCode)
    {
        if (statusCode == 200)
        {
            try
            {
                var status = (JsonNode.Parse(body ?? "") as JsonObject)?["status"]?.GetValue<string>();
                if (string.Equals(status, "ok", StringComparison.OrdinalIgnoreCase) || string.IsNullOrWhiteSpace(status))
                    return new LocalHealthStatus(Ready: true, Loading: false, "Ready on 127.0.0.1:8080");
            }
            catch { }
            return new LocalHealthStatus(Ready: true, Loading: false, "Ready on 127.0.0.1:8080");
        }
        if (statusCode == 503)
            return new LocalHealthStatus(Ready: false, Loading: true, "Loading model…");
        return new LocalHealthStatus(Ready: false, Loading: false, "Server offline");
    }

    public static LocalSlotsMetrics? ParseSlots(string? body)
    {
        if (string.IsNullOrWhiteSpace(body)) return null;
        try
        {
            if (JsonNode.Parse(body) is not JsonArray arr || arr.Count == 0 || arr[0] is not JsonObject slot)
                return null;
            var nCtx = slot["n_ctx"] is JsonValue ctxV && ctxV.TryGetValue(out int ctx) ? ctx : 0;
            var used = 0;
            if (slot["n_past"] is JsonValue np && np.TryGetValue(out int npi))
                used = npi;
            else if (slot["next_token"] is JsonArray nt && nt.Count > 0 && nt[0] is JsonObject ntObj && ntObj["n_decoded"] is JsonValue nd && nd.TryGetValue(out int ndi))
                used = ndi;
            else if (slot["n_decoded"] is JsonValue nd2 && nd2.TryGetValue(out int ndi2))
                used = ndi2;
            return nCtx > 0 ? new LocalSlotsMetrics(used, nCtx) : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
