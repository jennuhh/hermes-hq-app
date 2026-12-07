using System.Net.WebSockets;
using System.Text;
using Hermes.Core.Net;

namespace Hermes.Core.Kanban;

/// The Kanban `/events` WebSocket, behind an interface so tests can drive frames, closes and HTTP refusals cleanly
/// (HermesKit/Pages/KanbanEventsSocket.swift).
public interface IKanbanEventsSocket
{
    Task<string> ReceiveAsync(CancellationToken ct);
    void Close();
    /// WebSocket close code from the gateway (null when no close frame was seen).
    int? CloseCode { get; }
    /// HTTP status when the upgrade never became a WebSocket (null once open).
    int? RefusedStatus { get; }
}

/// The socket over ClientWebSocket with built-in protocol keepalive pings.
public sealed class ClientKanbanEventsSocket : IKanbanEventsSocket
{
    private readonly ClientWebSocket _ws;
    private int _closed;

    private ClientKanbanEventsSocket(ClientWebSocket ws) => _ws = ws;

    public int? CloseCode { get; private set; }
    public int? RefusedStatus { get; private set; }

    /// Dials `url`. A refused upgrade (403/404/405/501) comes back as a socket whose first receive fails with
    /// `RefusedStatus` set, so the store handles it cleanly and falls back to polling.
    public static async Task<IKanbanEventsSocket> ConnectAsync(Uri url, string? cookie, CancellationToken ct)
    {
        var ws = new ClientWebSocket();
        ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(20);
        ws.Options.KeepAliveTimeout = TimeSpan.FromSeconds(45);
        ws.Options.CollectHttpResponseDetails = true;
        if (cookie != null) ws.Options.SetRequestHeader("Cookie", cookie);
        using var t = CancellationTokenSource.CreateLinkedTokenSource(ct);
        t.CancelAfter(TimeSpan.FromSeconds(15));
        try
        {
            await ws.ConnectAsync(url, t.Token);
        }
        catch (WebSocketException) when (ws.HttpStatusCode is var s && (int)s is >= 300 and < 600)
        {
            var refused = new RefusedSocket((int)ws.HttpStatusCode);
            ws.Dispose();
            return refused;
        }
        catch
        {
            ws.Dispose();
            throw;
        }
        return new ClientKanbanEventsSocket(ws);
    }

    public async Task<string> ReceiveAsync(CancellationToken ct)
    {
        var buffer = new byte[16 * 1024];
        using var whole = new MemoryStream();
        while (true)
        {
            WebSocketReceiveResult r;
            try { r = await _ws.ReceiveAsync(buffer, ct); }
            catch (Exception) when (!ct.IsCancellationRequested) { NoteClose(); throw; }
            if (r.MessageType == WebSocketMessageType.Close)
            {
                NoteClose();
                throw new WebSocketException("closed");
            }
            whole.Write(buffer, 0, r.Count);
            if (whole.Length > KanbanEventsWire.MaxMessage) throw new WebSocketException("message too large");
            if (!r.EndOfMessage) continue;
            return Encoding.UTF8.GetString(whole.ToArray());
        }
    }

    private void NoteClose()
    {
        if (_ws.CloseStatus is { } code) CloseCode = (int)code;
    }

    public void Close()
    {
        if (Interlocked.Exchange(ref _closed, 1) == 1) return;
        try { _ws.Abort(); } catch (Exception) { }
        _ws.Dispose();
    }

    private sealed class RefusedSocket(int status) : IKanbanEventsSocket
    {
        public Task<string> ReceiveAsync(CancellationToken ct) => Task.FromException<string>(new WebSocketException($"HTTP {status}"));
        public void Close() { }
        public int? CloseCode => null;
        public int? RefusedStatus => status;
    }
}

/// Dials the Kanban `/events` socket for a signed-in gateway: a fresh single-use ticket per socket
/// (`LiveGatewayClient.kanbanEventsSocket`).
public static class KanbanEventsDialer
{
    public static Func<IReadOnlyList<KeyValuePair<string, string>>, CancellationToken, Task<IKanbanEventsSocket>> For(GatewaySession session) =>
        async (query, ct) =>
        {
            var ticket = await session.MintTicketAsync(TimeSpan.FromSeconds(10), ct);
            var url = KanbanEventsWire.SocketUrl(session.Address.Base, session.Address.BasePath, query, ticket)
                ?? throw new GatewayException("invalid-url", "That doesn’t look like a gateway address.");
            return await ClientKanbanEventsSocket.ConnectAsync(url, session.CookieHeader(url), ct);
        };
}
