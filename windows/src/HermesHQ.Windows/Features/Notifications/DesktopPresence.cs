using System.Net.WebSockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core;
using Hermes.Core.Net;
using Hermes.Core.Notifications;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;
using Microsoft.UI.Dispatching;

namespace HermesHQ.Features.Notifications;

/// Reports desktop activity / currently open chat to `hermes-hq-push` so phone APNs reply alerts stay quiet while
/// you are actively using Hermes HQ on this PC (port of Mac `ViewingBeat.swift`, extended with live WebSocket
/// presence and desktop-wide `AllChats` suppression).
internal sealed class DesktopPresence
{
    private readonly Func<HermesClient?> _client;
    private readonly Func<bool> _inFront;
    private readonly Func<ViewingChat?> _openChat;
    private readonly Func<bool> _appOpen;
    private readonly string _deviceId;

    private DispatcherQueue? _ui;
    private DispatcherQueueTimer? _timer;
    private DispatcherQueueTimer? _pokeTimer;
    private ViewingChat? _reported;
    private ViewingChat? _lastOpenChat;
    private DateTimeOffset _lastReportedAt = DateTimeOffset.MinValue;
    private DateTimeOffset? _inactiveSince;
    private bool _sending;
    private bool _again;
    private int _generation;
    private DateTimeOffset _httpAbsentUntil = DateTimeOffset.MinValue;
    private DateTimeOffset _wsAbsentUntil = DateTimeOffset.MinValue;
    private DateTimeOffset _allUnsupportedUntil = DateTimeOffset.MinValue;

    private readonly SemaphoreSlim _wsLock = new(1, 1);
    private ClientWebSocket? _ws;
    private Uri? _wsUri;

    public DesktopPresence(
        Func<HermesClient?> client,
        Func<bool> inFront,
        Func<ViewingChat?> openChat,
        Func<bool>? appOpen = null)
    {
        _client = client;
        _inFront = inFront;
        _openChat = openChat;
        _appOpen = appOpen ?? (() => !AppShutdown.Stopping);
        _deviceId = DesktopPresencePrefs.DeviceId(FilePreferences.Shared);
    }

    public void Poke()
    {
        if (AppShutdown.Stopping) return;
        _ui ??= DispatcherQueue.GetForCurrentThread() ?? App.Window?.DispatcherQueue;
        if (_ui == null) return;
        if (!_ui.HasThreadAccess) { _ui.TryEnqueue(Poke); return; }

        if (_timer == null)
        {
            _timer = _ui.CreateTimer();
            _timer.Interval = TimeSpan.FromSeconds(ViewingRules.BeatSeconds);
            _timer.IsRepeating = true;
            _timer.Tick += (_, _) => Tick(isHeartbeat: true);
        }
        if (!_timer.IsRunning) _timer.Start();

        if (_pokeTimer == null)
        {
            _pokeTimer = _ui.CreateTimer();
            _pokeTimer.Interval = TimeSpan.FromMilliseconds(300);
            _pokeTimer.IsRepeating = false;
            _pokeTimer.Tick += (_, _) => Tick(isHeartbeat: false);
        }
        _pokeTimer.Stop();
        _pokeTimer.Start();
    }

    public void Reset()
    {
        Interlocked.Increment(ref _generation);
        _timer?.Stop();
        _pokeTimer?.Stop();
        _reported = null;
        _lastOpenChat = null;
        _lastReportedAt = DateTimeOffset.MinValue;
        _inactiveSince = null;
        _httpAbsentUntil = DateTimeOffset.MinValue;
        _wsAbsentUntil = DateTimeOffset.MinValue;
        _allUnsupportedUntil = DateTimeOffset.MinValue;
        _ = CloseSocketAsync();
    }

    public void StopForQuit()
    {
        Interlocked.Increment(ref _generation);
        _timer?.Stop();
        _timer = null;
        _pokeTimer?.Stop();
        _pokeTimer = null;
        var hadReport = _reported != null;
        _reported = null;
        _lastOpenChat = null;
        _lastReportedAt = DateTimeOffset.MinValue;
        _inactiveSince = null;
        if (hadReport && _client() is { } client)
            _ = ClearQuietlyAsync(client);
        _ = CloseSocketAsync();
    }

    private void Tick(bool isHeartbeat)
    {
        if (AppShutdown.Stopping) return;
        if (_sending) { _again = true; return; }
        var client = _client();
        if (client == null) { _timer?.Stop(); return; }

        var now = DateTimeOffset.UtcNow;
        var mode = DesktopPresencePrefs.Load(FilePreferences.Shared);
        var atDesk = DesktopPresencePrefs.LoadAtDesk(FilePreferences.Shared);
        var openChat = _openChat();
        if (openChat != null) _lastOpenChat = openChat;
        var active = _inFront();
        var appOpen = _appOpen();
        if (active) _inactiveSince = null;
        else _inactiveSince ??= now;
        var inactiveSeconds = _inactiveSince is { } since ? (now - since).TotalSeconds : (double?)null;

        var idle = IdleSeconds();
        var wildcardSupported = now >= _allUnsupportedUntil;
        var effectiveAtDesk = atDesk && wildcardSupported;
        var effectiveMode = (mode == DesktopPresenceMode.AllChats || (atDesk && !wildcardSupported)) && !wildcardSupported
            ? DesktopPresenceMode.CurrentChat
            : mode;
        var fallbackChat = openChat ?? (atDesk || mode == DesktopPresenceMode.AllChats ? _lastOpenChat : null);
        var shown = ViewingRules.Shown(active, fallbackChat, effectiveMode, idle, appOpen, effectiveAtDesk, inactiveSeconds);
        var step = ViewingRules.Step(shown, _reported);

        if (step.Kind == ViewingStepKind.Nothing)
        {
            var pastGrace = inactiveSeconds is null or > ViewingRules.FocusGraceSeconds;
            if (!appOpen || (!atDesk && mode == DesktopPresenceMode.Off)
                || (!atDesk && mode == DesktopPresenceMode.CurrentChat && ((!active && pastGrace) || openChat == null) && _reported == null))
                _timer?.Stop();
            return;
        }

        if (step.Kind == ViewingStepKind.Report && step.Chat is { } nextChat
            && !ViewingRules.ShouldSendReport(nextChat, _reported, _lastReportedAt, now, isHeartbeat))
        {
            return;
        }

        _sending = true;
        var gen = Volatile.Read(ref _generation);
        _ = RunStepAsync(client, step, fallbackChat, gen);
    }

    private async Task RunStepAsync(HermesClient client, ViewingStep step, ViewingChat? fallbackChat, int gen)
    {
        try
        {
            if (step.Kind == ViewingStepKind.Report && step.Chat is { } chat)
            {
                var ok = await SendReportAsync(client, chat, gen).ConfigureAwait(false);
                // If an older hermes-hq-push refused wildcard '*', remember for an hour and retry with open chat if any.
                if (!ok && Volatile.Read(ref _generation) == gen && chat == ViewingRules.AllChatsTarget && DateTimeOffset.UtcNow < _allUnsupportedUntil && fallbackChat != null)
                {
                    chat = fallbackChat;
                    ok = await SendReportAsync(client, chat, gen).ConfigureAwait(false);
                }
                if (Volatile.Read(ref _generation) == gen)
                {
                    _reported = ok ? chat : null;
                    if (ok) _lastReportedAt = DateTimeOffset.UtcNow;
                }
            }
            else if (step.Kind == ViewingStepKind.Clear)
            {
                await SendClearAsync(client, gen).ConfigureAwait(false);
                if (Volatile.Read(ref _generation) == gen)
                {
                    _reported = null;
                    _lastReportedAt = DateTimeOffset.MinValue;
                }
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            AppLog.Note("notify", $"desktop presence step failed: {ex.GetType().Name}");
        }
        finally
        {
            _ui?.TryEnqueue(() =>
            {
                _sending = false;
                if (_again && !AppShutdown.Stopping) { _again = false; Tick(isHeartbeat: false); }
            });
        }
    }

    private async Task<bool> SendReportAsync(HermesClient client, ViewingChat chat, int gen)
    {
        if (DateTimeOffset.UtcNow >= _wsAbsentUntil)
        {
            var payload = new JsonObject
            {
                ["active"] = true,
                ["session"] = chat.Session,
                ["profile"] = chat.Profile,
                ["ttl"] = ViewingRules.WsTtlSeconds,
            };
            var wsResult = await TrySendWsAsync(client, payload, gen).ConfigureAwait(false);
            if (wsResult == WsResult.Ok) return true;
            if (wsResult == WsResult.InvalidWildcard && Volatile.Read(ref _generation) == gen)
            {
                _allUnsupportedUntil = DateTimeOffset.UtcNow.AddHours(1);
                return false;
            }
        }

        if (Volatile.Read(ref _generation) != gen || DateTimeOffset.UtcNow < _httpAbsentUntil) return false;
        try
        {
            var body = new JsonObject
            {
                ["session"] = chat.Session,
                ["profile"] = chat.Profile,
                ["ttl"] = ViewingRules.TtlSeconds,
            };
            var ans = await client.Session.SendAsync(
                HttpMethod.Put,
                ViewingRules.ViewingRoute(_deviceId),
                body: body,
                timeout: TimeSpan.FromSeconds(10)).ConfigureAwait(false);
            if (Volatile.Read(ref _generation) == gen)
            {
                if (ans.Status is 404 or 405 or 501)
                    _httpAbsentUntil = DateTimeOffset.UtcNow.AddHours(1);
                else if (ans.Status == 400 && chat == ViewingRules.AllChatsTarget)
                    _allUnsupportedUntil = DateTimeOffset.UtcNow.AddHours(1);
            }
            return ans.Ok;
        }
        catch (GatewayException ex) when (ex.Status is 404 or 405 or 501)
        {
            if (Volatile.Read(ref _generation) == gen) _httpAbsentUntil = DateTimeOffset.UtcNow.AddHours(1);
            return false;
        }
        catch (GatewayException ex) when (ex.Status == 400 && chat == ViewingRules.AllChatsTarget)
        {
            if (Volatile.Read(ref _generation) == gen) _allUnsupportedUntil = DateTimeOffset.UtcNow.AddHours(1);
            return false;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private async Task SendClearAsync(HermesClient client, int gen)
    {
        if (_ws is { State: WebSocketState.Open })
        {
            var payload = new JsonObject { ["active"] = false };
            var wsResult = await TrySendWsAsync(client, payload, gen).ConfigureAwait(false);
            await CloseSocketAsync().ConfigureAwait(false);
            if (wsResult == WsResult.Ok) return;
        }
        await ClearQuietlyAsync(client).ConfigureAwait(false);
    }

    private async Task ClearQuietlyAsync(HermesClient client)
    {
        if (DateTimeOffset.UtcNow < _httpAbsentUntil) return;
        try
        {
            await client.Session.SendAsync(
                HttpMethod.Delete,
                ViewingRules.ViewingRoute(_deviceId),
                timeout: TimeSpan.FromSeconds(5)).ConfigureAwait(false);
        }
        catch (Exception) { }
    }

    private enum WsResult { Ok, Unavailable, InvalidWildcard }

    private async Task<WsResult> TrySendWsAsync(HermesClient client, JsonObject payload, int gen)
    {
        var baseUri = ViewingRules.ViewingSocketUri(client.Session.Address.Base, _deviceId, client.Session.Address.BasePath);
        if (baseUri == null) return WsResult.Unavailable;

        await _wsLock.WaitAsync().ConfigureAwait(false);
        try
        {
            if (Volatile.Read(ref _generation) != gen) return WsResult.Unavailable;
            if (_ws == null || _ws.State != WebSocketState.Open || _wsUri != baseUri)
            {
                await DisposeSocketLockedAsync().ConfigureAwait(false);
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(8));
                string? ticket = null;
                try { ticket = await client.Session.MintTicketAsync(TimeSpan.FromSeconds(5), cts.Token).ConfigureAwait(false); }
                catch (Exception) { }
                if (Volatile.Read(ref _generation) != gen) return WsResult.Unavailable;
                var connectUri = ViewingRules.ViewingSocketUri(client.Session.Address.Base, _deviceId, client.Session.Address.BasePath, ticket);
                if (connectUri == null) return WsResult.Unavailable;

                var ws = new ClientWebSocket();
                ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(20);
                ws.Options.KeepAliveTimeout = TimeSpan.FromSeconds(45);
                if (client.Session.CookieHeader(connectUri) is { Length: > 0 } cookie)
                    ws.Options.SetRequestHeader("Cookie", cookie);
                try
                {
                    await ws.ConnectAsync(connectUri, cts.Token).ConfigureAwait(false);
                }
                catch (WebSocketException)
                {
                    ws.Dispose();
                    if (Volatile.Read(ref _generation) == gen)
                        _wsAbsentUntil = DateTimeOffset.UtcNow.AddSeconds(60);
                    return WsResult.Unavailable;
                }
                catch (Exception)
                {
                    ws.Dispose();
                    return WsResult.Unavailable;
                }
                _ws = ws;
                _wsUri = baseUri;
            }

            var bytes = Encoding.UTF8.GetBytes(payload.ToJsonString());
            using var sendCts = new CancellationTokenSource(TimeSpan.FromSeconds(5));
            await _ws.SendAsync(bytes, WebSocketMessageType.Text, endOfMessage: true, sendCts.Token).ConfigureAwait(false);

            // Read the short JSON acknowledgement so the server's close or error is observed promptly.
            var buf = new byte[512];
            var recv = await _ws.ReceiveAsync(buf, sendCts.Token).ConfigureAwait(false);
            if (recv.MessageType == WebSocketMessageType.Close)
            {
                await DisposeSocketLockedAsync().ConfigureAwait(false);
                return WsResult.Unavailable;
            }
            var replyText = Encoding.UTF8.GetString(buf, 0, recv.Count);
            if (JsonNode.Parse(replyText) is JsonObject obj && obj["ok"]?.GetValue<bool>() == false)
            {
                if (payload["session"]?.GetValue<string>() == "*") return WsResult.InvalidWildcard;
                return WsResult.Unavailable;
            }
            return WsResult.Ok;
        }
        catch (Exception)
        {
            await DisposeSocketLockedAsync().ConfigureAwait(false);
            return WsResult.Unavailable;
        }
        finally
        {
            _wsLock.Release();
        }
    }

    private async Task CloseSocketAsync()
    {
        await _wsLock.WaitAsync().ConfigureAwait(false);
        try { await DisposeSocketLockedAsync().ConfigureAwait(false); }
        finally { _wsLock.Release(); }
    }

    private async Task DisposeSocketLockedAsync()
    {
        if (_ws == null) return;
        var ws = _ws;
        _ws = null;
        _wsUri = null;
        try
        {
            if (ws.State == WebSocketState.Open)
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                await ws.CloseAsync(WebSocketCloseStatus.NormalClosure, "away", cts.Token).ConfigureAwait(false);
            }
        }
        catch (Exception) { }
        finally { ws.Dispose(); }
    }

    // ------------------------------------------------------------------ Windows idle time (GetLastInputInfo)

    [StructLayout(LayoutKind.Sequential)]
    private struct LASTINPUTINFO
    {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    private static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

    private static double? IdleSeconds()
    {
        try
        {
            var info = new LASTINPUTINFO { cbSize = (uint)Marshal.SizeOf<LASTINPUTINFO>() };
            if (!GetLastInputInfo(ref info)) return null;
            var now = unchecked((uint)Environment.TickCount64);
            var elapsedMs = unchecked(now - info.dwTime);
            return elapsedMs / 1000.0;
        }
        catch (Exception)
        {
            return null;
        }
    }
}
