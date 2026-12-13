using System.Net;
using System.Net.Sockets;
using System.Text.RegularExpressions;

namespace Hermes.Core.Transcripts;

/// Which hosts a URL found in a transcript may be fetched from (HermesKit/Net/PublicHostPolicy.swift): a bot's reply can
/// be written by a prompt injection, so a link title or icon comes only from the public internet over https, never this
/// PC's LAN, the gateway's Tailscale network, loopback, or a name that resolves to one.
public static partial class PublicHostPolicy
{
    private static readonly string[] LocalSuffixes = [".local", ".localhost", ".internal", ".home.arpa", ".ts.net"];

    [GeneratedRegex("^(0x[0-9a-f]*|[0-9]+)$")]
    private static partial Regex NumericLabel();

    /// A public https URL by its spelling: https, no user info, a dotted name that is not a local, Tailscale or reserved
    /// suffix, and (for a numeric host) a plain public dotted quad. Names still need `ResolvesPublic`.
    public static bool PublicHttps(Uri? url)
    {
        if (url is null || !url.IsAbsoluteUri || !string.Equals(url.Scheme, "https", StringComparison.OrdinalIgnoreCase)
            || url.UserInfo.Length > 0) return false;
        var host = url.IdnHost.TrimEnd('.').ToLowerInvariant();
        if (host.Length == 0 || !host.Contains('.') || host.Contains(':') || url.HostNameType == UriHostNameType.IPv6) return false;
        if (LocalSuffixes.Any(s => host.EndsWith(s, StringComparison.Ordinal))) return false;
        var labels = host.Split('.');
        if (labels.Any(l => l.Length == 0)) return false;
        // A numeric last label is an address, never a name (127.1, 0x7f.1, 10.0.1): only a plain dotted quad is read.
        if (!NumericLabel().IsMatch(labels[^1])) return true;
        var octets = labels
            .Where(l => l.Length <= 3 && !(l.Length > 1 && l.StartsWith('0')) && byte.TryParse(l, out _))
            .Select(byte.Parse).ToArray();
        return labels.Length == 4 && octets.Length == 4 && PublicAddress(octets);
    }

    /// True if `host` is a non-local, multi-label DNS name (not single-label, not `.local`/`.localhost`/`.internal`/`.home.arpa`/`.ts.net`).
    public static bool IsPublicHostName(string? host)
    {
        if (string.IsNullOrWhiteSpace(host)) return false;
        var trimmed = host.TrimEnd('.').ToLowerInvariant();
        if (trimmed.Length == 0 || !trimmed.Contains('.') || trimmed.Contains(':')) return false;
        if (LocalSuffixes.Any(s => trimmed.EndsWith(s, StringComparison.Ordinal))) return false;
        return !trimmed.Split('.').Any(l => l.Length == 0);
    }

    /// A globally routable address (4 or 16 bytes): never loopback, private, CGNAT/Tailscale, link-local, ULA, multicast,
    /// NAT64 (`64:ff9b::/96` and `64:ff9b:1::/48`), 6to4 (`2002::/16`), Teredo (`2001::/32`), IPv4-compatible (`::a.b.c.d`),
    /// documentation or reserved space. IPv4-mapped (`::ffff:a.b.c.d`) addresses are judged by their IPv4.
    public static bool PublicAddress(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length == 4)
        {
            var (a, b, c) = (bytes[0], bytes[1], bytes[2]);
            return !(a == 0 || a == 10 || a == 127 || a >= 224 || (a == 100 && b is >= 64 and <= 127) || (a == 169 && b == 254)
                     || (a == 172 && b is >= 16 and <= 31) || (a == 192 && b == 168) || (a == 192 && b == 0 && (c == 0 || c == 2))
                     || (a == 198 && b is >= 18 and <= 19) || (a == 198 && b == 51 && c == 100) || (a == 203 && b == 0 && c == 113));
        }
        if (bytes.Length != 16) return false;
        var v4 = bytes[12..];
        // IPv4-mapped IPv6 (::ffff:a.b.c.d): judge by embedded IPv4.
        if (!bytes[..10].ContainsAnyExcept((byte)0) && bytes[10] == 0xff && bytes[11] == 0xff)
            return PublicAddress(v4);
        // Unspecified (::), loopback (::1), and deprecated IPv4-compatible IPv6 (::a.b.c.d, ::/96).
        if (!bytes[..12].ContainsAnyExcept((byte)0)) return false;
        // RFC 2765 IPv4-translated (::ffff:0:0:0/96).
        if (!bytes[..8].ContainsAnyExcept((byte)0) && bytes[8] == 0xff && bytes[9] == 0xff && bytes[10] == 0 && bytes[11] == 0)
            return false;
        // NAT64 well-known prefix (64:ff9b::/96) and local-use NAT64 prefix (64:ff9b:1::/48).
        if (bytes[0] == 0 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b)
        {
            if (!bytes[4..12].ContainsAnyExcept((byte)0)) return false;
            if (bytes[4] == 0 && bytes[5] == 0x01) return false;
        }
        // 6to4 (2002::/16) and Teredo (2001::/32).
        if (bytes[0] == 0x20 && bytes[1] == 0x02) return false;
        if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00) return false;
        var (x, y) = (bytes[0], bytes[1]);
        return !((x & 0xfe) == 0xfc || (x == 0xfe && (y & 0x80) == 0x80) || x == 0xff
                 || (x == 0x20 && y == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8)
                 || (x == 0x20 && y == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x02 && bytes[4] == 0x00 && bytes[5] == 0x00)
                 || (x == 0x01 && y == 0 && !bytes[2..8].ContainsAnyExcept((byte)0)));
    }

    public static bool PublicAddress(IPAddress address) => PublicAddress(address.GetAddressBytes());

    /// Shared hardened `SocketsHttpHandler` for fetching untrusted public HTTPS resources: disables proxy and redirects,
    /// strips cookies/credentials, resolves DNS once inside `ConnectCallback`, validates EVERY returned IP with
    /// `PublicAddress`, and opens the TCP socket directly to the validated IP addresses (eliminating DNS rebinding TOCTOU).
    public static SocketsHttpHandler CreatePublicSocketsHandler(
        TimeSpan? connectTimeout = null,
        int? maxConnectionsPerServer = null,
        Func<string, Exception>? onRefused = null) =>
        CreatePublicSocketsHandler(connectTimeout, maxConnectionsPerServer, resolve: null, connect: null, onRefused: onRefused);

    internal static SocketsHttpHandler CreatePublicSocketsHandler(
        TimeSpan? connectTimeout,
        int? maxConnectionsPerServer,
        Func<string, CancellationToken, Task<IPAddress[]>>? resolve,
        Func<IPAddress[], int, CancellationToken, ValueTask<Stream>>? connect,
        Func<string, Exception>? onRefused)
    {
        var handler = new SocketsHttpHandler
        {
            UseProxy = false,
            AllowAutoRedirect = false,
            UseCookies = false,
            Credentials = null,
            PreAuthenticate = false,
            ConnectTimeout = connectTimeout ?? TimeSpan.FromSeconds(15),
        };
        if (maxConnectionsPerServer is { } max)
            handler.MaxConnectionsPerServer = max;
        handler.ConnectCallback = (context, ct) => ConnectPublicAsync(context, ct, resolve, connect, onRefused);
        return handler;
    }

    internal static async ValueTask<Stream> ConnectPublicAsync(
        SocketsHttpConnectionContext context,
        CancellationToken ct,
        Func<string, CancellationToken, Task<IPAddress[]>>? resolve = null,
        Func<IPAddress[], int, CancellationToken, ValueTask<Stream>>? connect = null,
        Func<string, Exception>? onRefused = null)
    {
        Exception Refused(string reason) => onRefused?.Invoke(reason) ?? new HttpRequestException(reason);

        var rawHost = context.DnsEndPoint.Host;
        var trimmed = rawHost.Trim('[', ']').TrimEnd('.').ToLowerInvariant();
        if (trimmed.Length == 0)
            throw Refused("not a public host");

        IPAddress[] addresses;
        if (IPAddress.TryParse(trimmed, out var literal))
        {
            addresses = [literal];
        }
        else
        {
            if (!IsPublicHostName(trimmed))
                throw Refused("not a public host");
            try
            {
                addresses = resolve != null
                    ? await resolve(trimmed, ct).ConfigureAwait(false)
                    : await Dns.GetHostAddressesAsync(trimmed, ct).ConfigureAwait(false);
            }
            catch (SocketException)
            {
                throw Refused("host could not be resolved");
            }
        }

        if (addresses.Length == 0 || !addresses.All(PublicAddress))
            throw Refused("peer is not public");

        if (connect != null)
            return await connect(addresses, context.DnsEndPoint.Port, ct).ConfigureAwait(false);

        var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
        try
        {
            await socket.ConnectAsync(addresses, context.DnsEndPoint.Port, ct).ConfigureAwait(false);
            return new NetworkStream(socket, ownsSocket: true);
        }
        catch
        {
            socket.Dispose();
            throw;
        }
    }

    /// A public https URL whose host resolves, on this PC, only to public addresses (a LAN or split-horizon name is never
    /// fetched).
    public static async Task<bool> AllowedAsync(Uri? url, PublicHosts? hosts = null)
    {
        if (!PublicHttps(url)) return false;
        return await (hosts ?? PublicHosts.Shared).ResolvesPublicAsync(url!.IdnHost);
    }

    /// Host lookups with a small verdict cache (`resolve` is swappable for tests): a verdict is kept for a minute (a
    /// failed lookup for ten seconds), and a caller gives up after `timeout` (the answer is then no).
    public sealed class PublicHosts(Func<string, CancellationToken, Task<byte[][]>>? resolve = null, TimeSpan? timeout = null)
    {
        public static readonly PublicHosts Shared = new();
        private readonly Func<string, CancellationToken, Task<byte[][]>> _resolve = resolve ?? Lookup;
        private readonly TimeSpan _timeout = timeout ?? TimeSpan.FromSeconds(5);
        private readonly Lock _lock = new();
        private readonly Dictionary<string, (bool Public, DateTime Until)> _verdicts = [];
        private readonly Dictionary<string, Task<bool>> _waiting = [];

        public async Task<bool> ResolvesPublicAsync(string host)
        {
            var key = host.ToLowerInvariant();
            Task<bool> check;
            lock (_lock)
            {
                if (_verdicts.TryGetValue(key, out var known) && known.Until > DateTime.UtcNow) return known.Public;
                if (!_waiting.TryGetValue(key, out check!))
                {
                    check = Task.Run(() => Check(key));
                    _waiting[key] = check;
                }
            }
            var done = await Task.WhenAny(check, Task.Delay(_timeout));
            return done == check && await check;
        }

        private async Task<bool> Check(string key)
        {
            byte[][] addresses;
            try { addresses = await _resolve(key, CancellationToken.None); }
            catch (Exception) { addresses = []; }
            var verdict = addresses.Length > 0 && addresses.All(a => PublicAddress(a));
            lock (_lock)
            {
                _verdicts[key] = (verdict, DateTime.UtcNow + TimeSpan.FromSeconds(addresses.Length == 0 ? 10 : 60));
                if (_verdicts.Count > 256)
                    foreach (var stale in _verdicts.Where(v => v.Value.Until <= DateTime.UtcNow).Select(v => v.Key).ToList())
                        _verdicts.Remove(stale);
                _waiting.Remove(key);
            }
            return verdict;
        }

        public static async Task<byte[][]> Lookup(string host, CancellationToken ct)
        {
            try
            {
                var found = await Dns.GetHostAddressesAsync(host, ct);
                return [.. found.Where(a => a.AddressFamily is AddressFamily.InterNetwork or AddressFamily.InterNetworkV6)
                    .Select(a => a.GetAddressBytes())];
            }
            catch (SocketException) { return []; }
        }
    }
}
