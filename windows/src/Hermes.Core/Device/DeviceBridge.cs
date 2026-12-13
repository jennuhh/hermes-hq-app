using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Questions;
using Hermes.Core.Rpc;

namespace Hermes.Core.Device;

/// [v1.0.0] Windows-only opt-in mode for the `device.*` execution bridge (`UserDeviceDescriptor.mode` / `UserDeviceOff.mode`).
/// iOS and sandboxed Mac Catalyst never advertise `device`.
public enum DeviceBridgeMode
{
    Off,
    Ask,
    Always,
}

public static class DeviceBridgeModeWire
{
    public static string Wire(this DeviceBridgeMode mode) => mode switch
    {
        DeviceBridgeMode.Ask => "ask",
        DeviceBridgeMode.Always => "always",
        _ => "off",
    };

    public static DeviceBridgeMode Parse(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "ask" => DeviceBridgeMode.Ask,
        "always" => DeviceBridgeMode.Always,
        _ => DeviceBridgeMode.Off,
    };
}

/// Prompt payload delivered to the Windows UI when `device.authorize` arrives in `Ask` mode.
public sealed record DeviceAuthorizePrompt(
    string SessionId,
    string DeviceId,
    string Tool,
    string Summary,
    string? Detail,
    string? ToolCallId,
    string? Profile = null);

/// User decision returned to `DeviceBridge` from an interactive `device.authorize` prompt.
public sealed record DeviceAuthorizeDecision(
    bool Allowed,
    string Scope = "once",
    int? ExpiresInSeconds = 300,
    string? Reason = null);

/// Command execution request validated by `DeviceBridge` before invoking `IDeviceCommandRunner`.
public sealed record DeviceExecCommand(
    string SessionId,
    string ExecId,
    string Command,
    string Shell,
    bool Login,
    int TimeoutSeconds,
    string? Stdin,
    string? WorkingDirectory,
    int MaxOutputBytes);

/// Command execution output returned as `DeviceExecResult`.
public sealed record DeviceExecOutput(string Output, int ExitCode, bool Truncated);

/// Seam for shell process execution (default: `ProcessDeviceCommandRunner`; mocked in unit tests).
public interface IDeviceCommandRunner
{
    Task<DeviceExecOutput> RunAsync(DeviceExecCommand command, CancellationToken ct);
}

/// Real process runner for `device.exec`: pipes stdin, bounds output bytes, enforces timeout, and kills the entire process tree on cancel.
public sealed class ProcessDeviceCommandRunner : IDeviceCommandRunner
{
    /// Rejects UNC paths (`\\host\share`, `//host/share`, mixed-slash forms), Windows device/extended paths (`\\?\...`, `\\.\...`),
    /// and embedded NULs before any filesystem check (e.g. `Directory.Exists`) can trigger outbound SMB/NTLMv2 traffic.
    public static bool IsUnsafeWorkingDirectory(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        if (path.Contains('\0')) return true;
        var trimmed = path.TrimStart();
        return trimmed.Length >= 2 && (trimmed[0] is '\\' or '/') && (trimmed[1] is '\\' or '/');
    }

    public async Task<DeviceExecOutput> RunAsync(DeviceExecCommand command, CancellationToken ct)
    {
        if (IsUnsafeWorkingDirectory(command.WorkingDirectory))
            throw new ArgumentException("WorkingDirectory cannot be a UNC or Windows device path.", nameof(command));

        var psi = new ProcessStartInfo
        {
            FileName = command.Shell,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            RedirectStandardInput = true,
            UseShellExecute = false,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        if (command.Login) psi.ArgumentList.Add("-l");
        psi.ArgumentList.Add("-c");
        psi.ArgumentList.Add(command.Command);
        if (!string.IsNullOrWhiteSpace(command.WorkingDirectory) && Directory.Exists(command.WorkingDirectory))
            psi.WorkingDirectory = command.WorkingDirectory;

        using var proc = new Process { StartInfo = psi };
        if (!proc.Start())
            return new DeviceExecOutput("Failed to start shell process.", 1, false);

        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(TimeSpan.FromSeconds(Math.Clamp(command.TimeoutSeconds, 1, 600)));

        using var killReg = timeoutCts.Token.Register(() =>
        {
            try
            {
                if (!proc.HasExited) proc.Kill(entireProcessTree: true);
            }
            catch (Exception) { }
        });

        try
        {
            if (command.Stdin is not null)
                await proc.StandardInput.WriteAsync(command.Stdin.AsMemory(), timeoutCts.Token).ConfigureAwait(false);
            proc.StandardInput.Close();
        }
        catch (Exception)
        {
            try { proc.StandardInput.Close(); } catch (Exception) { }
        }

        var cap = Math.Max(1024, command.MaxOutputBytes);
        var buf = new StringBuilder();
        var bufGate = new object();
        var truncated = false;

        async Task DrainAsync(StreamReader reader)
        {
            var chunk = new char[4096];
            while (true)
            {
                int n;
                try { n = await reader.ReadAsync(chunk.AsMemory(), timeoutCts.Token).ConfigureAwait(false); }
                catch (OperationCanceledException) { break; }
                catch (IOException) { break; }
                if (n <= 0) break;
                lock (bufGate)
                {
                    var remaining = cap - buf.Length;
                    if (remaining > 0)
                    {
                        var take = Math.Min(remaining, n);
                        buf.Append(chunk, 0, take);
                        if (take < n) truncated = true;
                    }
                    else
                    {
                        truncated = true;
                    }
                }
            }
        }

        var outTask = DrainAsync(proc.StandardOutput);
        var errTask = DrainAsync(proc.StandardError);
        try
        {
            await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            try { if (!proc.HasExited) proc.Kill(entireProcessTree: true); } catch (Exception) { }
        }
        await Task.WhenAll(outTask, errTask).ConfigureAwait(false);

        string output;
        lock (bufGate) output = buf.ToString();
        var exitCode = proc.HasExited ? proc.ExitCode : 124;
        return new DeviceExecOutput(output, exitCode, truncated);
    }
}

/// Snapshot of the host environment advertised in `ClientCapabilitiesParams.device` (`UserDeviceDescriptor` / `UserDeviceOff`).
public sealed record UserDeviceEnvironment(
    string Os,
    string OsVersion,
    string Arch,
    string Hostname,
    string Username,
    string Home,
    string Shell,
    bool ShellAvailable,
    string Cwd,
    string TempDir,
    bool ComputerUse,
    string AppVersion)
{
    public static UserDeviceEnvironment Detect(string appVersion = "1.0.0", Func<string, bool>? fileExists = null)
    {
        var exists = fileExists ?? File.Exists;
        var os = OperatingSystem.IsWindows() ? "windows" : OperatingSystem.IsMacOS() ? "macos" : "linux";
        var arch = RuntimeInformation.OSArchitecture switch
        {
            Architecture.Arm64 => "arm64",
            Architecture.X64 => "x64",
            Architecture.X86 => "x86",
            _ => RuntimeInformation.OSArchitecture.ToString().ToLowerInvariant(),
        };
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (string.IsNullOrEmpty(home)) home = Environment.CurrentDirectory;
        var (shell, shellAvailable) = DetectPosixShell(os, exists);
        return new UserDeviceEnvironment(
            os,
            Environment.OSVersion.VersionString,
            arch,
            Environment.MachineName,
            Environment.UserName,
            home,
            shell,
            shellAvailable,
            home,
            Path.GetTempPath(),
            false,
            appVersion);
    }

    /// Detects a POSIX shell (Git Bash on Windows, `/bin/bash` or `/bin/sh` on POSIX hosts).
    public static (string Shell, bool Available) DetectPosixShell(string os, Func<string, bool> exists)
    {
        if (os == "windows")
        {
            var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            var candidates = new[]
            {
                string.IsNullOrEmpty(pf) ? "" : Path.Combine(pf, "Git", "bin", "bash.exe"),
                string.IsNullOrEmpty(pf) ? "" : Path.Combine(pf, "Git", "usr", "bin", "bash.exe"),
                string.IsNullOrEmpty(local) ? "" : Path.Combine(local, "Programs", "Git", "bin", "bash.exe"),
                @"C:\Program Files\Git\bin\bash.exe",
                @"C:\Program Files\Git\usr\bin\bash.exe",
            };
            foreach (var c in candidates)
            {
                if (!string.IsNullOrEmpty(c) && exists(c)) return (c, true);
            }
            return ("", false);
        }
        foreach (var c in new[] { "/bin/bash", "/usr/bin/bash", "/bin/sh" })
            if (exists(c)) return (c, true);
        return ("", false);
    }
}

/// [v1.0.0] Windows `device.*` bridge (`device.authorize`, `device.exec`, `device.cancel`, `device.release`).
/// Opt-in (`DeviceBridgeMode.Off` by default); validates device id, scoped grants, expiry, and process cancellation.
public sealed class DeviceBridge : IDisposable
{
    public const int DefaultMaxOutputBytes = 256 * 1024;
    public const int DefaultAlwaysGrantTtlSeconds = 3600;
    public const int DefaultAskGrantTtlSeconds = 300;

    private sealed class ActiveGrant(
        string sessionId,
        string scope,
        DateTimeOffset expiresAt,
        string? profile,
        string? approvedTool,
        string? approvedCommand,
        string? approvedSummary,
        string? approvedDetail,
        string? approvedToolCallId)
    {
        private int _consumed;

        public string SessionId { get; } = sessionId;
        public string Scope { get; } = scope;
        public DateTimeOffset ExpiresAt { get; } = expiresAt;
        public string? Profile { get; } = profile;
        public string? ApprovedTool { get; } = NormalizeToken(approvedTool);
        public string? ApprovedCommand { get; } = NormalizeCommand(approvedCommand);
        public string? ApprovedSummary { get; } = NormalizeCommand(approvedSummary);
        public string? ApprovedDetail { get; } = NormalizeCommand(approvedDetail);
        public string? ApprovedToolCallId { get; } = NormalizeToken(approvedToolCallId);

        /// Atomically claims a `"once"` grant so two concurrent `device.exec` calls can never both execute.
        public bool TryConsumeOnce() => Interlocked.CompareExchange(ref _consumed, 1, 0) == 0;

        public bool MatchesOnceApproval(string command, string? tool, string? toolCallId)
        {
            var normalizedTool = NormalizeToken(tool);
            if (!string.IsNullOrEmpty(normalizedTool) && !string.IsNullOrEmpty(ApprovedTool)
                && !string.Equals(normalizedTool, ApprovedTool, StringComparison.OrdinalIgnoreCase))
                return false;

            var normalizedCallId = NormalizeToken(toolCallId);
            if (!string.IsNullOrEmpty(normalizedCallId) && !string.IsNullOrEmpty(ApprovedToolCallId)
                && !string.Equals(normalizedCallId, ApprovedToolCallId, StringComparison.Ordinal))
                return false;

            var normalizedCommand = NormalizeCommand(command);
            if (string.IsNullOrEmpty(normalizedCommand)) return false;
            if (!string.IsNullOrEmpty(ApprovedCommand))
                return string.Equals(normalizedCommand, ApprovedCommand, StringComparison.Ordinal);
            if (!string.IsNullOrEmpty(ApprovedSummary) && string.Equals(normalizedCommand, ApprovedSummary, StringComparison.Ordinal))
                return true;
            if (!string.IsNullOrEmpty(ApprovedDetail) && string.Equals(normalizedCommand, ApprovedDetail, StringComparison.Ordinal))
                return true;
            return false;
        }

        private static string? NormalizeToken(string? value)
        {
            var trimmed = value?.Trim();
            return string.IsNullOrEmpty(trimmed) ? null : trimmed;
        }

        private static string? NormalizeCommand(string? value)
        {
            if (value is null) return null;
            var normalized = value.Replace("\r\n", "\n").Trim();
            return normalized.Length == 0 ? null : normalized;
        }
    }

    private readonly object _gate = new();
    private readonly IDeviceCommandRunner _runner;
    private readonly Func<DateTimeOffset> _now;
    private readonly ConcurrentDictionary<string, ActiveGrant> _grants = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, CancellationTokenSource> _running = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DeviceBridgeMode> _profileModes = new(StringComparer.Ordinal);
    private RpcConnection? _rpc;
    private QuestionCenter? _questions;
    private DeviceBridgeMode _mode = DeviceBridgeMode.Off;
    private string _connectionId = "local";

    public string DeviceId { get; }
    public UserDeviceEnvironment EnvironmentInfo { get; }
    public int MaxOutputBytes { get; set; } = DefaultMaxOutputBytes;

    /// [v1.0.2] Saved gateway connection id reported via `UserDeviceDescriptor.connection_id` when backend advertises
    /// `device_bridge_connections`. Defaults to `"local"`.
    public string ConnectionId
    {
        get { lock (_gate) return _connectionId; }
        set
        {
            var trimmed = (value ?? "").Trim();
            if (trimmed.Length > 128) trimmed = trimmed[..128];
            lock (_gate) _connectionId = trimmed.Length == 0 ? "local" : trimmed;
        }
    }

    /// Interactive approval callback invoked in `DeviceBridgeMode.Ask`. If null, authorization is denied safely.
    public Func<DeviceAuthorizePrompt, CancellationToken, Task<DeviceAuthorizeDecision>>? AuthorizePromptAsync { get; set; }

    public DeviceBridgeMode Mode
    {
        get { lock (_gate) return _mode; }
        set
        {
            lock (_gate) _mode = value;
            if (value == DeviceBridgeMode.Off) RevokeAllGrants();
        }
    }

    /// [v1.0.2] Sets or clears a per-agent execution mode override. Setting a profile to `Off` revokes its grants.
    public void SetProfileMode(string profile, DeviceBridgeMode? mode)
    {
        var key = (profile ?? "").Trim();
        if (key.Length == 0) return;
        if (key.Length > 128) key = key[..128];
        lock (_gate)
        {
            if (mode is { } m) _profileModes[key] = m;
            else _profileModes.Remove(key);
        }
        if (mode == DeviceBridgeMode.Off) RevokeProfileGrants(key);
    }

    /// [v1.0.2] Sorted list of profiles explicitly switched Off on this connection (`UserDeviceDescriptor.off_profiles`).
    public IReadOnlyList<string> OffProfiles
    {
        get
        {
            lock (_gate)
                return [.. _profileModes.Where(kv => kv.Value == DeviceBridgeMode.Off).Select(kv => kv.Key).OrderBy(k => k, StringComparer.Ordinal).Take(512)];
        }
    }

    /// [v1.0.2] Effective execution mode for `profile`. When `profile` is null/absent (a backend that cannot attribute
    /// the session), applies this machine's strictest setting across global `Mode` and all per-agent overrides.
    public DeviceBridgeMode EffectiveMode(string? profile)
    {
        lock (_gate)
        {
            if (_mode == DeviceBridgeMode.Off) return DeviceBridgeMode.Off;
            var key = profile?.Trim();
            if (!string.IsNullOrEmpty(key))
                return _profileModes.TryGetValue(key, out var overridden) ? overridden : _mode;
            var strictest = _mode;
            foreach (var m in _profileModes.Values)
            {
                if (StrictnessRank(m) < StrictnessRank(strictest)) strictest = m;
            }
            return strictest;
        }
    }

    private static int StrictnessRank(DeviceBridgeMode m) => m switch
    {
        DeviceBridgeMode.Off => 0,
        DeviceBridgeMode.Ask => 1,
        _ => 2,
    };

    /// [v1.0.2] Revokes every active grant associated with `profile`.
    public int RevokeProfileGrants(string profile)
    {
        var key = (profile ?? "").Trim();
        if (key.Length == 0) return 0;
        var removed = 0;
        foreach (var (grantKey, active) in _grants)
        {
            if (string.Equals(active.Profile, key, StringComparison.Ordinal) && _grants.TryRemove(grantKey, out _))
                removed++;
        }
        return removed;
    }

    /// [v1.0.2] Revokes every grant held across all agents on this connection (e.g. when a saved connection is removed).
    public int RevokeAllGrants()
    {
        var count = _grants.Count;
        _grants.Clear();
        return count;
    }

    public DeviceBridge(
        string? deviceId = null,
        UserDeviceEnvironment? environment = null,
        IDeviceCommandRunner? runner = null,
        Func<DateTimeOffset>? now = null)
    {
        DeviceId = string.IsNullOrWhiteSpace(deviceId) ? $"win-{Guid.NewGuid():N}" : deviceId.Trim();
        EnvironmentInfo = environment ?? UserDeviceEnvironment.Detect();
        _runner = runner ?? new ProcessDeviceCommandRunner();
        _now = now ?? (() => DateTimeOffset.UtcNow);
    }

    /// Builds `UserDeviceDescriptor` (when enabled) or `UserDeviceOff` (`{ device_id, mode: "off" }`).
    /// Gates `off_profiles` on `SupportsDeviceBridgeProfiles` and `connection_id` on `SupportsDeviceBridgeConnections`.
    public JsonObject BuildDescriptor() =>
        BuildDescriptor(_rpc?.SupportsDeviceBridgeProfiles == true, _rpc?.SupportsDeviceBridgeConnections == true);

    /// [v1.0.2] Builds `UserDeviceDescriptor` with explicit capability gating for `off_profiles` and `connection_id`.
    public JsonObject BuildDescriptor(bool includeOffProfiles, bool includeConnectionId)
    {
        var mode = Mode;
        if (mode == DeviceBridgeMode.Off)
        {
            return new JsonObject
            {
                ["device_id"] = DeviceId,
                ["mode"] = "off",
            };
        }
        var obj = new JsonObject
        {
            ["device_id"] = DeviceId,
            ["mode"] = mode.Wire(),
            ["os"] = EnvironmentInfo.Os,
            ["os_version"] = EnvironmentInfo.OsVersion,
            ["arch"] = EnvironmentInfo.Arch,
            ["hostname"] = EnvironmentInfo.Hostname,
            ["username"] = EnvironmentInfo.Username,
            ["home"] = EnvironmentInfo.Home,
            ["shell"] = EnvironmentInfo.Shell,
            ["shell_available"] = EnvironmentInfo.ShellAvailable,
            ["cwd"] = EnvironmentInfo.Cwd,
            ["temp_dir"] = EnvironmentInfo.TempDir,
            ["computer_use"] = EnvironmentInfo.ComputerUse,
            ["app_version"] = EnvironmentInfo.AppVersion,
        };
        if (includeOffProfiles)
        {
            var off = new JsonArray();
            foreach (var p in OffProfiles) off.Add(p);
            obj["off_profiles"] = off;
        }
        if (includeConnectionId)
        {
            obj["connection_id"] = ConnectionId;
        }
        return obj;
    }

    /// Wires this bridge onto `rpc` (advertises `DeviceDescriptorProvider` and listens for `device.*` server requests).
    public void Attach(RpcConnection rpc, QuestionCenter? questions = null)
    {
        Detach();
        _rpc = rpc;
        _questions = questions;
        if (questions != null) questions.HandlesDeviceBridge = true;
        rpc.DeviceDescriptorProvider = BuildDescriptor;
        rpc.ServerRequest += OnServerRequest;
        rpc.CapabilitiesChanged += OnCapabilitiesChanged;
    }

    public void Detach()
    {
        if (_rpc != null)
        {
            _rpc.ServerRequest -= OnServerRequest;
            _rpc.CapabilitiesChanged -= OnCapabilitiesChanged;
            if (_rpc.DeviceDescriptorProvider == BuildDescriptor) _rpc.DeviceDescriptorProvider = null;
            _rpc = null;
        }
        if (_questions != null)
        {
            _questions.HandlesDeviceBridge = false;
            _questions = null;
        }
    }

    private void OnCapabilitiesChanged(ClientCapabilitiesSummary summary)
    {
        var rpc = _rpc;
        if (rpc == null || Mode == DeviceBridgeMode.Off) return;
        if (!summary.DeviceBridgeProfiles && !summary.DeviceBridgeConnections) return;
        if (OffProfiles.Count == 0 && !summary.DeviceBridgeConnections) return;
        var descriptor = BuildDescriptor(summary.DeviceBridgeProfiles, summary.DeviceBridgeConnections);
        _ = Task.Run(async () =>
        {
            try
            {
                await rpc.RequestAsync("client.capabilities", new JsonObject { ["device"] = descriptor }, TimeSpan.FromSeconds(5))
                    .ConfigureAwait(false);
            }
            catch (Exception) { }
        });
    }

    public void Dispose()
    {
        Detach();
        foreach (var (_, cts) in _running)
        {
            try { cts.Cancel(); } catch (ObjectDisposedException) { }
        }
        _running.Clear();
        _grants.Clear();
    }

    private void OnServerRequest(ServerRequest request)
    {
        if (!request.Method.StartsWith("device.", StringComparison.Ordinal)) return;
        var rpc = _rpc;
        if (rpc == null) return;
        _ = Task.Run(async () =>
        {
            try
            {
                var (result, errorCode, errorMessage) = await HandleRequestAsync(request.Method, request.Params, CancellationToken.None)
                    .ConfigureAwait(false);
                if (errorCode is { } code)
                    await rpc.FailAsync(request.Id, code, errorMessage ?? "device request failed").ConfigureAwait(false);
                else
                    await rpc.RespondAsync(request.Id, result ?? new JsonObject()).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                try { await rpc.FailAsync(request.Id, -32603, ex.Message).ConfigureAwait(false); }
                catch (Exception) { }
            }
        });
    }

    /// Core dispatcher for `device.authorize`, `device.exec`, `device.cancel`, and `device.release`.
    /// Directly callable from unit tests without needing a live WebSocket.
    public Task<(JsonObject? Result, int? ErrorCode, string? ErrorMessage)> HandleRequestAsync(
        string method, JsonObject parameters, CancellationToken ct = default) => method switch
    {
        "device.authorize" => HandleAuthorizeAsync(parameters, ct),
        "device.exec" => HandleExecAsync(parameters, ct),
        "device.cancel" => Task.FromResult(HandleCancel(parameters)),
        "device.release" => Task.FromResult(HandleRelease(parameters)),
        _ => Task.FromResult<(JsonObject?, int?, string?)>((null, -32601, $"unknown device method: {method}")),
    };

    private async Task<(JsonObject?, int?, string?)> HandleAuthorizeAsync(JsonObject p, CancellationToken ct)
    {
        var sessionId = p.Text("session_id");
        var deviceId = p.Text("device_id");
        var tool = p.Text("tool");
        var summary = p.Text("summary");
        var profile = p.Text("profile");
        if (string.IsNullOrEmpty(sessionId) || string.IsNullOrEmpty(deviceId) || string.IsNullOrEmpty(tool) || string.IsNullOrEmpty(summary))
            return (null, 4000, "missing required device.authorize parameters");
        if (!string.Equals(deviceId, DeviceId, StringComparison.Ordinal))
            return (new JsonObject { ["denied"] = true, ["reason"] = "device_id mismatch" }, null, null);

        var mode = EffectiveMode(profile);
        if (mode == DeviceBridgeMode.Off)
            return (new JsonObject { ["denied"] = true, ["reason"] = profile is { Length: > 0 } ? $"device bridge is off for {profile}" : "device bridge is off" }, null, null);

        string scope;
        int ttl;
        if (mode == DeviceBridgeMode.Always)
        {
            scope = "session";
            ttl = DefaultAlwaysGrantTtlSeconds;
        }
        else
        {
            var promptCb = AuthorizePromptAsync;
            if (promptCb == null)
                return (new JsonObject { ["denied"] = true, ["reason"] = "no interactive approval handler available" }, null, null);
            var prompt = new DeviceAuthorizePrompt(sessionId, deviceId, tool, summary, p.Text("detail"), p.Text("tool_call_id"), profile);
            var decision = await promptCb(prompt, ct).ConfigureAwait(false);
            if (!decision.Allowed)
            {
                return (new JsonObject
                {
                    ["denied"] = true,
                    ["reason"] = string.IsNullOrWhiteSpace(decision.Reason) ? "denied by user" : decision.Reason,
                }, null, null);
            }
            scope = string.IsNullOrWhiteSpace(decision.Scope) ? "once" : decision.Scope.Trim().ToLowerInvariant();
            ttl = Math.Clamp(decision.ExpiresInSeconds ?? DefaultAskGrantTtlSeconds, 5, 86_400);
        }

        var grant = Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();
        _grants[GrantKey(sessionId, grant)] = new ActiveGrant(
            sessionId,
            scope,
            _now().AddSeconds(ttl),
            profile,
            tool,
            p.Str("command"),
            summary,
            p.Text("detail"),
            p.Text("tool_call_id"));
        return (new JsonObject
        {
            ["grant"] = grant,
            ["scope"] = scope,
            ["expires_in_s"] = ttl,
        }, null, null);
    }

    private async Task<(JsonObject?, int?, string?)> HandleExecAsync(JsonObject p, CancellationToken ct)
    {
        var sessionId = p.Text("session_id");
        var deviceId = p.Text("device_id");
        var execId = p.Text("exec_id");
        var grant = p.Text("grant");
        var command = p.Str("command");
        var profile = p.Text("profile");
        var cwd = p.Text("cwd");
        if (string.IsNullOrEmpty(sessionId) || string.IsNullOrEmpty(deviceId) || string.IsNullOrEmpty(execId)
            || string.IsNullOrEmpty(grant) || command is null)
            return (null, 4000, "missing required device.exec parameters");
        if (ProcessDeviceCommandRunner.IsUnsafeWorkingDirectory(cwd)
            || (cwd is null && ProcessDeviceCommandRunner.IsUnsafeWorkingDirectory(EnvironmentInfo.Cwd)))
            return (null, 4000, "working directory cannot be a UNC or Windows device path");
        if (!string.Equals(deviceId, DeviceId, StringComparison.Ordinal))
            return (null, 4003, "device_id mismatch");
        if (EffectiveMode(profile) == DeviceBridgeMode.Off)
            return (null, 4003, profile is { Length: > 0 } ? $"device bridge is off for {profile}" : "device bridge is off");
        if (!EnvironmentInfo.ShellAvailable || string.IsNullOrWhiteSpace(EnvironmentInfo.Shell))
            return (null, 4004, "no POSIX shell available on this device");

        var grantKey = GrantKey(sessionId, grant);
        if (!_grants.TryGetValue(grantKey, out var active) || active.ExpiresAt <= _now())
        {
            _grants.TryRemove(grantKey, out _);
            return (null, 4003, "invalid or expired device grant");
        }
        if (!string.IsNullOrEmpty(active.Profile))
        {
            if (!string.IsNullOrEmpty(profile) && !string.Equals(active.Profile, profile, StringComparison.Ordinal))
                return (null, 4003, "device grant profile mismatch");
            if (EffectiveMode(active.Profile) == DeviceBridgeMode.Off)
            {
                _grants.TryRemove(grantKey, out _);
                return (null, 4003, $"device bridge is off for {active.Profile}");
            }
        }
        if (active.Scope == "once" && !active.MatchesOnceApproval(command, p.Text("tool"), p.Text("tool_call_id")))
            return (null, 4003, "device grant does not match approved command or tool");

        var runKey = ExecKey(sessionId, execId);
        using var execCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        if (!_running.TryAdd(runKey, execCts))
            return (null, 4009, "exec_id is already running");

        try
        {
            if (active.Scope == "once")
            {
                if (!active.TryConsumeOnce())
                    return (null, 4003, "invalid or expired device grant");
                _grants.TryRemove(new KeyValuePair<string, ActiveGrant>(grantKey, active));
            }

            var login = p.Bool("login") ?? false;
            var timeoutS = Math.Clamp((int)(p.Int("timeout_s") ?? 60), 1, 600);
            var req = new DeviceExecCommand(
                sessionId,
                execId,
                command,
                EnvironmentInfo.Shell,
                login,
                timeoutS,
                p.Str("stdin"),
                cwd ?? EnvironmentInfo.Cwd,
                MaxOutputBytes);
            var result = await _runner.RunAsync(req, execCts.Token).ConfigureAwait(false);
            return (new JsonObject
            {
                ["output"] = result.Output,
                ["exit_code"] = result.ExitCode,
                ["truncated"] = result.Truncated,
            }, null, null);
        }
        finally
        {
            _running.TryRemove(runKey, out _);
        }
    }

    private (JsonObject?, int?, string?) HandleCancel(JsonObject p)
    {
        var sessionId = p.Text("session_id");
        var deviceId = p.Text("device_id");
        var execId = p.Text("exec_id");
        if (string.IsNullOrEmpty(sessionId) || string.IsNullOrEmpty(deviceId) || string.IsNullOrEmpty(execId))
            return (null, 4000, "missing required device.cancel parameters");
        if (!string.Equals(deviceId, DeviceId, StringComparison.Ordinal))
            return (new JsonObject { ["cancelled"] = false }, null, null);

        var runKey = ExecKey(sessionId, execId);
        if (_running.TryGetValue(runKey, out var cts))
        {
            try { cts.Cancel(); } catch (ObjectDisposedException) { }
            return (new JsonObject { ["cancelled"] = true }, null, null);
        }
        return (new JsonObject { ["cancelled"] = false }, null, null);
    }

    private (JsonObject?, int?, string?) HandleRelease(JsonObject p)
    {
        var sessionId = p.Text("session_id");
        var deviceId = p.Text("device_id");
        var grant = p.Text("grant");
        if (string.IsNullOrEmpty(sessionId) || string.IsNullOrEmpty(deviceId) || string.IsNullOrEmpty(grant))
            return (null, 4000, "missing required device.release parameters");
        if (!string.Equals(deviceId, DeviceId, StringComparison.Ordinal))
            return (new JsonObject { ["released"] = false }, null, null);

        var released = _grants.TryRemove(GrantKey(sessionId, grant), out _);
        return (new JsonObject { ["released"] = released }, null, null);
    }

    private static string GrantKey(string sessionId, string grant) => $"{sessionId}\u0000{grant}";
    private static string ExecKey(string sessionId, string execId) => $"{sessionId}\u0000{execId}";
}
