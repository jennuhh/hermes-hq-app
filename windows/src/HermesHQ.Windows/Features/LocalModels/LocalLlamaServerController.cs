using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.LocalModels;
using HermesHQ.Services;

namespace HermesHQ.Features.LocalModels;

public enum LocalServerState
{
    Stopped,
    Starting,
    Ready,
    Crashed,
}

public sealed record LocalServerTelemetry(
    LocalServerState State,
    string StatusText,
    string? ModelFileName,
    string? ModelPath,
    int? OwnedPid,
    double? LastTokPerSec,
    int TotalTokensServed,
    int ContextUsed,
    int ContextMax,
    string? CrashDetail);

/// Owns a single local `llama-server.exe` child process by PID and talks directly to `127.0.0.1:8080`.
/// Never uses `pkill`/kill-by-name, never touches the gateway, and never falls back to cloud providers.
internal sealed class LocalLlamaServerController
{
    private readonly object _gate = new();
    private readonly HttpClient _http;
    private readonly LocalBenchStore _benchStore;
    private readonly List<string> _recentOutput = [];

    private Process? _ownedProcess;
    private int? _ownedPid;
    private bool _stoppingIntentional;
    private string? _activeModelPath;
    private string? _activeModelFileName;
    private LocalServerState _state = LocalServerState.Stopped;
    private string _statusText = "Stopped";
    private string? _crashDetail;
    private double? _lastTokPerSec;
    private int _totalTokensServed;
    private int _contextUsed;
    private int _contextMax;
    private CancellationTokenSource? _healthCts;

    public event Action? Changed;

    public LocalBenchStore BenchStore => _benchStore;

    public LocalLlamaServerController(string benchStorePath)
    {
        _benchStore = new LocalBenchStore(benchStorePath);
        var handler = new SocketsHttpHandler
        {
            UseProxy = false,
            Proxy = null,
            PooledConnectionLifetime = TimeSpan.FromMinutes(2),
        };
        _http = new HttpClient(handler)
        {
            BaseAddress = LocalLlamaArgs.BaseUri(),
            Timeout = Timeout.InfiniteTimeSpan,
        };
    }

    public LocalServerTelemetry Snapshot()
    {
        lock (_gate)
        {
            return new LocalServerTelemetry(
                _state,
                _statusText,
                _activeModelFileName,
                _activeModelPath,
                _ownedPid,
                _lastTokPerSec,
                _totalTokensServed,
                _contextUsed,
                _contextMax,
                _crashDetail);
        }
    }

    public async Task<bool> StartAsync(string labDir, string modelPath)
    {
        Stop();

        var exePath = FindLlamaServerExe(labDir);
        if (exePath == null)
        {
            SetState(LocalServerState.Crashed, "llama-server.exe not found", $"Expected llama-server.exe inside {labDir}", modelPath);
            return false;
        }
        if (!File.Exists(modelPath))
        {
            SetState(LocalServerState.Crashed, "Model file missing", $"Model not found: {modelPath}", modelPath);
            return false;
        }

        lock (_gate)
        {
            _recentOutput.Clear();
            _stoppingIntentional = false;
            _activeModelPath = modelPath;
            _activeModelFileName = Path.GetFileName(modelPath);
            _crashDetail = null;
            _contextUsed = 0;
            _contextMax = 0;
            _state = LocalServerState.Starting;
            _statusText = "Starting llama-server…";
        }
        Changed?.Invoke();

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = exePath,
                WorkingDirectory = Path.GetDirectoryName(exePath) ?? labDir,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            foreach (var arg in LocalLlamaArgs.BuildArgumentList(modelPath))
                psi.ArgumentList.Add(arg);

            var proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
            proc.OutputDataReceived += (_, e) => AppendOutput(e.Data);
            proc.ErrorDataReceived += (_, e) => AppendOutput(e.Data);
            proc.Exited += (_, _) => OnProcessExited(proc);

            if (!proc.Start())
            {
                SetState(LocalServerState.Crashed, "Failed to start llama-server", "Process.Start returned false.", modelPath);
                return false;
            }

            proc.BeginOutputReadLine();
            proc.BeginErrorReadLine();

            lock (_gate)
            {
                _ownedProcess = proc;
                _ownedPid = proc.Id;
                _statusText = $"Loading model (PID {proc.Id})…";
            }
            AppLog.Note("local-models", $"started llama-server pid={proc.Id} args={LocalLlamaArgs.BuildCommandLine(modelPath)}");
            Changed?.Invoke();

            StartHealthMonitor();
            await PollMetricsOnceAsync();
            return true;
        }
        catch (Exception ex)
        {
            AppLog.Error("local-models", ex);
            SetState(LocalServerState.Crashed, "Launch error", ex.Message, modelPath);
            return false;
        }
    }

    /// Clean kill strictly by our own owned PID/Process handle — never kill-by-name.
    public void Stop()
    {
        CancelHealthMonitor();
        Process? toKill;
        int? pid;
        lock (_gate)
        {
            _stoppingIntentional = true;
            toKill = _ownedProcess;
            pid = _ownedPid;
            _ownedProcess = null;
            _ownedPid = null;
            _state = LocalServerState.Stopped;
            _statusText = "Stopped";
            _crashDetail = null;
        }

        if (toKill != null)
        {
            try
            {
                if (!toKill.HasExited)
                {
                    toKill.Kill(entireProcessTree: true);
                    toKill.WaitForExit(3000);
                }
                AppLog.Note("local-models", $"stopped owned llama-server pid={pid}");
            }
            catch (Exception ex)
            {
                AppLog.Note("local-models", $"stop owned pid={pid} note: {ex.Message}");
            }
            finally
            {
                try { toKill.Dispose(); } catch { }
            }
        }
        Changed?.Invoke();
    }

    public async Task PollMetricsOnceAsync(CancellationToken ct = default)
    {
        try
        {
            using var reqCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            reqCts.CancelAfter(TimeSpan.FromSeconds(3));
            using var healthResp = await _http.GetAsync("/health", reqCts.Token);
            var healthBody = await healthResp.Content.ReadAsStringAsync(reqCts.Token);
            var health = LocalChatSseParser.ParseHealth(healthBody, (int)healthResp.StatusCode);

            LocalSlotsMetrics? slots = null;
            if (health.Ready)
            {
                try
                {
                    using var slotResp = await _http.GetAsync("/slots", reqCts.Token);
                    if (slotResp.IsSuccessStatusCode)
                    {
                        var slotBody = await slotResp.Content.ReadAsStringAsync(reqCts.Token);
                        slots = LocalChatSseParser.ParseSlots(slotBody);
                    }
                }
                catch { }
            }

            lock (_gate)
            {
                if (_ownedProcess == null) return;
                if (health.Ready)
                {
                    _state = LocalServerState.Ready;
                    _statusText = health.Label;
                }
                else if (health.Loading && _state != LocalServerState.Crashed)
                {
                    _state = LocalServerState.Starting;
                    _statusText = health.Label;
                }
                if (slots != null)
                {
                    _contextUsed = slots.ContextUsed;
                    _contextMax = slots.ContextMax;
                }
            }
            Changed?.Invoke();
        }
        catch { }
    }

    /// Streams chat completions directly from `http://127.0.0.1:8080/v1/chat/completions` (zero gateway, zero cloud fallback).
    public async Task<(string Reply, double? TokPerSec, int Tokens)> StreamChatAsync(
        IReadOnlyList<(string Role, string Content)> history,
        Action<string> onContentDelta,
        CancellationToken ct)
    {
        var messages = new JsonArray();
        foreach (var (role, content) in history)
        {
            messages.Add(new JsonObject
            {
                ["role"] = role,
                ["content"] = content,
            });
        }

        var payload = new JsonObject
        {
            ["model"] = _activeModelFileName ?? "local-model",
            ["messages"] = messages,
            ["stream"] = true,
            ["timings_per_token"] = true,
            ["stream_options"] = new JsonObject { ["include_usage"] = true },
        };

        using var req = new HttpRequestMessage(HttpMethod.Post, "/v1/chat/completions")
        {
            Content = new StringContent(payload.ToJsonString(), Encoding.UTF8, "application/json"),
        };

        using var resp = await _http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
        if (!resp.IsSuccessStatusCode)
        {
            var errBody = await resp.Content.ReadAsStringAsync(ct);
            throw new InvalidOperationException($"Local server returned {(int)resp.StatusCode}: {errBody}");
        }

        var sb = new StringBuilder();
        var sw = Stopwatch.StartNew();
        double? reportedTps = null;
        int? reportedTokens = null;
        int? reportedPrompt = null;
        var chunkCount = 0;

        await using var stream = await resp.Content.ReadAsStreamAsync(ct);
        using var reader = new StreamReader(stream, Encoding.UTF8);

        while (!ct.IsCancellationRequested)
        {
            var line = await reader.ReadLineAsync(ct);
            if (line == null) break;
            var delta = LocalChatSseParser.ParseLine(line);
            if (delta == null) continue;
            if (delta.Done) break;

            if (!string.IsNullOrEmpty(delta.Content))
            {
                sb.Append(delta.Content);
                chunkCount++;
                onContentDelta(sb.ToString());
            }

            if (delta.PredictedPerSecond is { } tps && tps > 0) reportedTps = tps;
            if (delta.PredictedTokens is { } pt && pt > 0) reportedTokens = pt;
            if (delta.PromptTokens is { } pr && pr > 0) reportedPrompt = pr;
        }

        sw.Stop();
        var tokens = reportedTokens ?? Math.Max(chunkCount, sb.Length > 0 ? Math.Max(1, sb.Length / 4) : 0);
        var finalTps = reportedTps ?? (sw.Elapsed.TotalSeconds > 0.05 && tokens > 0 ? tokens / sw.Elapsed.TotalSeconds : (double?)null);

        lock (_gate)
        {
            if (finalTps is { } v && v > 0)
            {
                _lastTokPerSec = Math.Round(v, 1);
                if (!string.IsNullOrWhiteSpace(_activeModelFileName))
                    _benchStore.Record(_activeModelFileName, v);
            }
            _totalTokensServed += tokens;
            if (reportedPrompt is { } p && p > 0)
                _contextUsed = p + tokens;
        }
        Changed?.Invoke();
        _ = PollMetricsOnceAsync(CancellationToken.None);

        return (sb.ToString(), finalTps, tokens);
    }

    private void StartHealthMonitor()
    {
        CancelHealthMonitor();
        var cts = new CancellationTokenSource();
        _healthCts = cts;
        var token = cts.Token;

        _ = Task.Run(async () =>
        {
            while (!token.IsCancellationRequested)
            {
                await PollMetricsOnceAsync(token);
                var delayMs = Snapshot().State == LocalServerState.Ready ? 4000 : 1000;
                try { await Task.Delay(delayMs, token); }
                catch (OperationCanceledException) { break; }
            }
        }, token);
    }

    private void CancelHealthMonitor()
    {
        var cts = _healthCts;
        _healthCts = null;
        if (cts == null) return;
        try { cts.Cancel(); } catch { }
        cts.Dispose();
    }

    private void OnProcessExited(Process proc)
    {
        CancelHealthMonitor();
        lock (_gate)
        {
            if (!ReferenceEquals(_ownedProcess, proc)) return;
            var code = 0;
            try { code = proc.ExitCode; } catch { }
            _ownedProcess = null;
            _ownedPid = null;
            if (_stoppingIntentional)
            {
                _state = LocalServerState.Stopped;
                _statusText = "Stopped";
                _crashDetail = null;
            }
            else
            {
                _state = LocalServerState.Crashed;
                _statusText = $"Crashed (exit {code})";
                var tail = _recentOutput.Count > 0 ? string.Join("\n", _recentOutput.TakeLast(4)) : $"llama-server exited with code {code}.";
                _crashDetail = tail;
            }
        }
        try { proc.Dispose(); } catch { }
        Changed?.Invoke();
    }

    private void AppendOutput(string? line)
    {
        if (string.IsNullOrWhiteSpace(line)) return;
        lock (_gate)
        {
            _recentOutput.Add(line.Trim());
            if (_recentOutput.Count > 40)
                _recentOutput.RemoveRange(0, _recentOutput.Count - 40);
        }
    }

    private void SetState(LocalServerState state, string status, string? detail, string? modelPath)
    {
        lock (_gate)
        {
            _state = state;
            _statusText = status;
            _crashDetail = detail;
            if (modelPath != null)
            {
                _activeModelPath = modelPath;
                _activeModelFileName = Path.GetFileName(modelPath);
            }
        }
        Changed?.Invoke();
    }

    private static string? FindLlamaServerExe(string labDir)
    {
        if (string.IsNullOrWhiteSpace(labDir)) return null;
        string[] candidates =
        [
            Path.Combine(labDir, "llama-server.exe"),
            Path.Combine(labDir, "bin", "llama-server.exe"),
            Path.Combine(labDir, "build", "bin", "Release", "llama-server.exe"),
        ];
        return candidates.FirstOrDefault(File.Exists);
    }
}
