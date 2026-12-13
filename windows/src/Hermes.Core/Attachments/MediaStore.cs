using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using Hermes.Core.Net;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Attachments;

/// One account's chat media on disk (HermesKit/Media/MediaLoader.swift, MediaStore.swift; spec 1x-attachments §8):
/// gateway pictures over GET /api/fs/download with the account's auth (`session_id` only for a relative path), at
/// most 3 downloads at once, written to disk (never buffered in memory) under a ceiling — Largest Attachment for
/// pictures, 512 MB for file previews; https pictures from the public internet only, with no cookies or bearer; your
/// own sends seeded from this PC's copy so the stored row shows the same picture with no download. LRU by bytes, 256 MiB.
public sealed class MediaStore(GatewaySession session, string root)
{
    public const long FileCeiling = 512L << 20;
    public const long MaxTotalBytes = 256L << 20;
    internal long CacheBudget { get; init; } = MaxTotalBytes;

    private sealed class Flight(CancellationTokenSource cts, Lazy<Task<string>> work)
    {
        public CancellationTokenSource Cts { get; } = cts;
        public int Waiters;
        public bool Abandoned;
        public Lazy<Task<string>> Work { get; } = work;
    }

    private readonly SemaphoreSlim _slots = new(3, 3);
    private readonly ConcurrentDictionary<string, Flight> _flights = new();
    private int _purgeGeneration;
    private string AccountKey => session.Account.Key;

    internal int InFlightCount => _flights.Count;

    public string Root => root;

    /// The download query (spec §8.2): `session_id` only for a relative path.
    public static List<KeyValuePair<string, string>> DownloadQuery(string path, string profile, string? sessionId)
    {
        var q = new List<KeyValuePair<string, string>> { new("path", path) };
        if (profile.Length > 0) q.Add(new("profile", profile));
        if (!string.IsNullOrEmpty(sessionId) && IsRelative(path)) q.Add(new("session_id", sessionId));
        return q;
    }

    /// Doesn't start with /, ~, file:, \\ or a drive letter.
    public static bool IsRelative(string path)
    {
        if (path.StartsWith('/') || path.StartsWith('~') || path.StartsWith("file:", StringComparison.OrdinalIgnoreCase)
            || path.StartsWith(@"\\")) return false;
        return !(path.Length >= 3 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] is '\\' or '/');
    }

    /// "g|<account>|<profile>|<path>": a gateway path's cache key.
    public string GatewayKey(string profile, string path) => $"g|{AccountKey}|{profile}|{path}";

    private static string Hash(string key) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(key))).ToLowerInvariant();

    private string OriginalPath(string key, string name)
    {
        var ext = MediaKinds.Ext(name);
        return Path.Combine(root, "originals", Hash(key) + (ext.Length is > 0 and <= 8 ? "." + ext : ""));
    }

    /// The name a gateway file is kept under (MediaStore.fileName(_:path:)): the name it was opened by, with the path's
    /// own type when that name lacks it. A bot's label ("Demo video" for /…/demo.mp4) or a pin's title otherwise lands
    /// as a file with no type, which nothing opens as a video.
    public static string KeptName(string name, string path)
    {
        var own = MediaKinds.NameOfPath(path, false);
        var trimmed = (name ?? "").Trim();
        if (trimmed.Length == 0) return own;
        var type = MediaKinds.Ext(own);
        if (type.Length == 0 || type.Contains(' ') || MediaKinds.Ext(trimmed) == type) return name!;
        return trimmed + "." + own[(own.LastIndexOf('.') + 1)..];   // the path's own spelling
    }

    private string FilePath(string key, string name) => Path.Combine(root, "files", Hash(key), SafeLocalName(name));

    private static readonly HashSet<string> WindowsReservedNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    internal static string SafeLocalName(string name)
    {
        var bad = Path.GetInvalidFileNameChars().Concat(['\\', '/', ':', '*', '?', '"', '<', '>', '|']).ToHashSet();
        var s = string.Concat((name ?? "").Where(c => !bad.Contains(c) && !char.IsControl(c))).Trim().TrimEnd('.', ' ');
        if (s.Length == 0 || s is "." or "..") return "file";
        var dot = s.IndexOf('.');
        var stem = (dot >= 0 ? s[..dot] : s).TrimEnd(' ');
        if (stem.Length > 0 && WindowsReservedNames.Contains(stem)) s = "_" + s;
        return s;
    }

    /// A picture's original on this PC: your own copy, the inline store, the cache, or a download.
    public Task<string> ImageAsync(MessageAttachment a, string profile, string? storedSessionId, CancellationToken ct = default)
    {
        switch (a.Source)
        {
            case AttachmentSource.Local l when File.Exists(l.LocalPath): return Task.FromResult(l.LocalPath);
            case AttachmentSource.Local when a.UploadedPath is { } up: return GatewayImageAsync(up, a.Name, profile, storedSessionId, ct);
            case AttachmentSource.Inline i:
                var inline = InlineMediaStore.PathFor(i.MediaKey);
                return File.Exists(inline) ? Task.FromResult(inline) : Task.FromException<string>(new MediaLoadException(MediaLoadException.Kinds.NotFound));
            case AttachmentSource.Remote r: return RemoteImageAsync(r.Url, ct);
            case AttachmentSource.Gateway g: return GatewayImageAsync(g.Path, a.Name, profile, storedSessionId, ct);
            case AttachmentSource.TooLarge: return Task.FromException<string>(new MediaLoadException(MediaLoadException.Kinds.TooLarge));
            default: return Task.FromException<string>(new MediaLoadException(MediaLoadException.Kinds.Unavailable));
        }
    }

    /// The cached original of a gateway picture, or null (no download).
    public string? CachedImage(string profile, string path)
    {
        var file = OriginalPath(GatewayKey(profile, path), path);
        return File.Exists(file) ? file : null;
    }

    public Task<string> GatewayImageAsync(string path, string name, string profile, string? storedSessionId, CancellationToken ct = default)
    {
        var key = GatewayKey(profile, path);
        var target = OriginalPath(key, path);
        if (File.Exists(target)) { Touch(target); return Task.FromResult(target); }
        return Join(key, ct, flightCt => DownloadAsync(path, profile, storedSessionId, target, AttachmentLimit.Bytes, null, flightCt));
    }

    /// A file behind a gateway path, downloaded (512 MB ceiling) for a preview or share; progress (received, expected).
    /// `fresh` (MediaLoader.file(fresh:keptOnFailure:)) downloads again even when a copy is kept — a page a bot
    /// rewrites in place — and falls back to the kept copy when that fails, unless `keptOnFailure` is false.
    public async Task<string> GatewayFileAsync(string path, string name, string profile, string? storedSessionId,
        Action<long, long>? progress = null, CancellationToken ct = default, bool fresh = false, bool keptOnFailure = true)
    {
        var key = GatewayKey(profile, path);
        var target = FilePath(key, KeptName(name, path));
        if (fresh && CachedFile(profile, path, name) is { } kept)
        {
            try { return await Join("f|" + key, ct, flightCt => DownloadAsync(path, profile, storedSessionId, target, FileCeiling, progress, flightCt)); }
            catch (OperationCanceledException) { throw; }
            catch (MediaLoadException) when (keptOnFailure) { return kept; }   // the download left the kept copy whole
        }
        if (CachedFile(profile, path, name) is { } hit) { Touch(hit); return hit; }
        return await Join("f|" + key, ct, flightCt => DownloadAsync(path, profile, storedSessionId, target, FileCeiling, progress, flightCt));
    }

    /// The kept copy of a gateway file (a picture's original serves too), or null; no download.
    public string? CachedFile(string profile, string path, string name)
    {
        var target = FilePath(GatewayKey(profile, path), KeptName(name, path));
        return File.Exists(target) ? target : CachedImage(profile, path);
    }

    /// A page card's picture's read (PageSnapshots.read): the page from the bot's computer again, since the bot may
    /// have rewritten it; null when it's gone from the gateway; the kept copy when the read fails for any other reason
    /// (null with none).
    public async Task<string?> PagePictureFileAsync(string path, string name, string profile, string? storedSessionId,
        CancellationToken ct = default)
    {
        try { return await GatewayFileAsync(path, name, profile, storedSessionId, null, ct, fresh: true, keptOnFailure: false); }
        catch (MediaLoadException e) when (e.Kind == MediaLoadException.Kinds.NotFound) { return null; }
        catch (MediaLoadException) { return CachedFile(profile, path, name); }
    }

    private async Task<string> Join(string key, CancellationToken callerCt, Func<CancellationToken, Task<string>> make)
    {
        callerCt.ThrowIfCancellationRequested();
        var purgeGen = Volatile.Read(ref _purgeGeneration);
        while (true)
        {
            var flight = _flights.GetOrAdd(key, _ =>
            {
                var flightCts = new CancellationTokenSource();
                Flight? self = null;
                self = new Flight(flightCts, new Lazy<Task<string>>(async () =>
                {
                    try
                    {
                        await _slots.WaitAsync(flightCts.Token).ConfigureAwait(false);
                        string result;
                        try { result = await make(flightCts.Token).ConfigureAwait(false); }
                        finally { _slots.Release(); }
                        if (Volatile.Read(ref _purgeGeneration) != purgeGen)
                        {
                            TryDeleteFile(result);
                            throw new OperationCanceledException(flightCts.Token);
                        }
                        Track(result);
                        return result;
                    }
                    finally
                    {
                        _flights.TryRemove(new KeyValuePair<string, Flight>(key, self!));
                        flightCts.Dispose();
                    }
                }));
                return self;
            });
            bool abandoned;
            lock (flight)
            {
                abandoned = flight.Abandoned;
                if (!abandoned) flight.Waiters++;
            }
            var work = flight.Work.Value;
            if (abandoned)
            {
                // Let the old writer close its partial file before a new request opens it.
                try { await work.WaitAsync(callerCt).ConfigureAwait(false); }
                catch (Exception) when (!callerCt.IsCancellationRequested) { }
                callerCt.ThrowIfCancellationRequested();
                if (purgeGen != Volatile.Read(ref _purgeGeneration)) throw new OperationCanceledException();
                continue;
            }
            try { return await work.WaitAsync(callerCt).ConfigureAwait(false); }
            finally
            {
                bool cancel;
                lock (flight)
                {
                    cancel = --flight.Waiters == 0 && !work.IsCompleted;
                    if (cancel) flight.Abandoned = true;
                }
                if (cancel)
                {
                    _ = work.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
                    try { flight.Cts.Cancel(); } catch (ObjectDisposedException) { }
                }
            }
        }
    }

    private async Task<string> DownloadAsync(string path, string profile, string? sessionId, string target, long ceiling,
        Action<long, long>? progress, CancellationToken ct)
    {
        try
        {
            await session.DownloadToFileAsync("/api/fs/download", DownloadQuery(path, profile, sessionId), target, ceiling, progress, ct);
            ct.ThrowIfCancellationRequested();
            return target;
        }
        catch (GatewayException) when (ct.IsCancellationRequested) { throw new OperationCanceledException(ct); }
        catch (GatewayException e) { throw Map(e); }
    }

    public static MediaLoadException Map(GatewayException e) => new(e.Code switch
    {
        "too-large" => MediaLoadException.Kinds.TooLarge,
        "http" => e.Status switch
        {
            404 or 400 or 409 => MediaLoadException.Kinds.NotFound,
            403 => MediaLoadException.Kinds.Forbidden,
            _ => MediaLoadException.Kinds.Unreachable,
        },
        _ => MediaLoadException.Kinds.Unreachable,
    });

    /// Your sent picture or file goes in under its gateway path (spec §6.4 step 7), so the stored row finds it at once.
    public void Seed(string profile, string gatewayPath, string localFile, string name, bool image)
    {
        var key = GatewayKey(profile, gatewayPath);
        var target = image ? OriginalPath(key, gatewayPath) : FilePath(key, name);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.Copy(localFile, target, overwrite: true);
            Track(target);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// Cancels all tracked in-flight downloads and removes all cached media on disk (H21).
    public void Purge()
    {
        Interlocked.Increment(ref _purgeGeneration);
        foreach (var kv in _flights.ToArray())
        {
            if (_flights.TryRemove(kv))
            {
                try { kv.Value.Cts.Cancel(); } catch (ObjectDisposedException) { }
            }
        }
        lock (_indexGate) _files = null;
        try { Directory.Delete(root, recursive: true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private static void TryDeleteFile(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private void Touch(string file)
    {
        try
        {
            var now = DateTime.UtcNow;
            File.SetLastWriteTimeUtc(file, now);
            lock (_indexGate) if (_files != null && _files.TryGetValue(file, out var entry)) _files[file] = (entry.Bytes, now);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // Oversized previews live for an hour after last use, outside the reusable cache
    // budget. Keep the path valid through handoff. Account purge covers both classes.
    private readonly object _indexGate = new();
    private Dictionary<string, (long Bytes, DateTime Used)>? _files;
    private long _bytes;
    private DateTime _nextScan;

    private void Track(string path)
    {
        lock (_indexGate)
        {
            try
            {
                var now = DateTime.UtcNow;
                if (_files == null || now >= _nextScan)
                {
                    _files = new(StringComparer.OrdinalIgnoreCase);
                    _bytes = 0;
                    foreach (var file in new DirectoryInfo(root).EnumerateFiles("*", SearchOption.AllDirectories))
                    {
                        if (file.Name.EndsWith(".partial")) continue;
                        if (file.Length > CacheBudget && file.FullName != path && now - file.LastWriteTimeUtc > TimeSpan.FromHours(1))
                        {
                            TryDeleteFile(file.FullName);
                            continue;
                        }
                        _files[file.FullName] = (file.Length, file.LastWriteTimeUtc);
                        if (file.Length <= CacheBudget) _bytes += file.Length;
                    }
                    _nextScan = now.AddMinutes(10);
                }
                var info = new FileInfo(path);
                if (_files.TryGetValue(info.FullName, out var old) && old.Bytes <= CacheBudget) _bytes -= old.Bytes;
                _files[info.FullName] = (info.Length, now);
                if (info.Length <= CacheBudget) _bytes += info.Length;
                if (_bytes <= CacheBudget) return;
                foreach (var (file, entry) in _files.OrderBy(pair => pair.Value.Used))
                {
                    if (entry.Bytes > CacheBudget || file == info.FullName) continue;
                    TryDeleteFile(file);
                    if (File.Exists(file)) continue;
                    _files.Remove(file);
                    _bytes -= entry.Bytes;
                    if (_bytes <= CacheBudget) break;
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { _files = null; }
        }
    }

    // ------------------------------------------------------------------ remote https pictures (spec §8.4)

    internal static SocketsHttpHandler CreateDefaultPublicHandler() =>
        PublicHostPolicy.CreatePublicSocketsHandler(
            connectTimeout: TimeSpan.FromSeconds(20),
            maxConnectionsPerServer: 4,
            onRefused: _ => new MediaLoadException(MediaLoadException.Kinds.Forbidden));

    private static readonly HttpClient Public = new(CreateDefaultPublicHandler()) { Timeout = TimeSpan.FromSeconds(60) };
    private HttpClient? _remoteClientForTests;

    internal void SetRemoteHandlerForTests(HttpMessageHandler handler) =>
        _remoteClientForTests = new HttpClient(handler, disposeHandler: false) { Timeout = TimeSpan.FromSeconds(60) };

    private async Task<string> RemoteImageAsync(Uri url, CancellationToken ct)
    {
        var key = "r|" + url.AbsoluteUri;
        var target = OriginalPath(key, url.AbsolutePath);
        if (File.Exists(target)) { Touch(target); return target; }
        return await Join(key, ct, async flightCt =>
        {
            var client = _remoteClientForTests ?? Public;
            var current = url;
            for (var hop = 0; hop <= 5; hop++)
            {
                if (!PublicHostPolicy.PublicHttps(current)) throw new MediaLoadException(MediaLoadException.Kinds.Forbidden);
                using var req = new HttpRequestMessage(HttpMethod.Get, current);
                req.Headers.Accept.ParseAdd("image/*");
                HttpResponseMessage res;
                try { res = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, flightCt); }
                catch (MediaLoadException) { throw; }
                catch (HttpRequestException e) when (e.InnerException is MediaLoadException mle) { throw mle; }
                catch (HttpRequestException) { throw new MediaLoadException(MediaLoadException.Kinds.Unreachable); }
                using (res)
                {
                    if ((int)res.StatusCode is >= 300 and < 400 && res.Headers.Location is { } next)
                    {
                        current = next.IsAbsoluteUri ? next : new Uri(current, next);
                        continue;
                    }
                    if (!res.IsSuccessStatusCode) throw new MediaLoadException(MediaLoadException.Kinds.NotFound);
                    var type = res.Content.Headers.ContentType?.MediaType ?? "";
                    if (!type.StartsWith("image/", StringComparison.OrdinalIgnoreCase)
                        || type.Equals("image/svg+xml", StringComparison.OrdinalIgnoreCase)
                        || type.Contains("svg", StringComparison.OrdinalIgnoreCase))
                        throw new MediaLoadException(MediaLoadException.Kinds.NotImage);
                    if (res.Content.Headers.ContentLength > InlineMediaStore.MaxBytes) throw new MediaLoadException(MediaLoadException.Kinds.TooLarge);
                    Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                    var partial = target + ".partial";
                    try
                    {
                        await using (var input = await res.Content.ReadAsStreamAsync(flightCt))
                        await using (var output = File.Create(partial))
                        {
                            var buffer = new byte[64 * 1024];
                            long got = 0;
                            int n;
                            while ((n = await input.ReadAsync(buffer, flightCt)) > 0)
                            {
                                got += n;
                                if (got > InlineMediaStore.MaxBytes) throw new MediaLoadException(MediaLoadException.Kinds.TooLarge);
                                await output.WriteAsync(buffer.AsMemory(0, n), flightCt);
                            }
                        }
                        flightCt.ThrowIfCancellationRequested();
                        File.Move(partial, target, overwrite: true);
                        return target;
                    }
                    catch
                    {
                        TryDeleteFile(partial);
                        throw;
                    }
                }
            }
            throw new MediaLoadException(MediaLoadException.Kinds.Unreachable);
        });
    }

    /// https only, and a host that resolves only to public addresses (delegated to `PublicHostPolicy`): nothing in a
    /// message makes this PC fetch a LAN, Tailscale, NAT64, 6to4, Teredo, `.internal`, `.home.arpa`, or single-label address.
    public static async Task<bool> IsPublicAsync(Uri url, CancellationToken ct = default)
    {
        if (!PublicHostPolicy.PublicHttps(url)) return false;
        var host = url.IdnHost.Trim('[', ']').TrimEnd('.');
        IPAddress[] addresses;
        if (IPAddress.TryParse(host, out var literal)) addresses = [literal];
        else
        {
            try { addresses = await Dns.GetHostAddressesAsync(host, ct); }
            catch (SocketException) { return false; }
        }
        return addresses.Length > 0 && addresses.All(PublicHostPolicy.PublicAddress);
    }

    public static bool IsPublicAddress(IPAddress ip) => PublicHostPolicy.PublicAddress(ip);
}
