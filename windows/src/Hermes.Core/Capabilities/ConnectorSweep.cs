namespace Hermes.Core.Capabilities;

/// One visible profile. A failing status retries independently of the connector
/// configuration. Retain the last good answer when either RPC is unavailable.
public sealed class ConnectorSweep
{
    private static readonly TimeSpan Period = TimeSpan.FromMinutes(10);
    private DateTimeOffset _listDue, _statusDue;
    private int _listFailures, _statusFailures;
    private List<McpServer>? _list;
    private Dictionary<string, (string Status, int Tools)>? _status;
    public DateTimeOffset Next => _listDue < _statusDue ? _listDue : _statusDue;

    private static TimeSpan Delay(ref int failures, bool failed)
    {
        if (!failed) { failures = 0; return Period; }
        failures = Math.Min(7, failures + 1);
        return TimeSpan.FromSeconds(Math.Min(Period.TotalSeconds,
            (ServerIssues.Debounce.TotalSeconds + 2) * (1 << (failures - 1))));
    }

    public async Task<List<McpServer>?> ReadAsync(Func<Task<List<McpServer>>> list,
        Func<Task<Dictionary<string, (string Status, int Tools)>>> status, CancellationToken ct,
        Func<DateTimeOffset>? clock = null)
    {
        clock ??= () => DateTimeOffset.UtcNow;
        var now = clock();
        var wantList = now >= _listDue;
        var wantStatus = now >= _statusDue;
        if (!wantList && !wantStatus) return null;
        var servers = wantList ? Read(list) : Task.FromResult(_list);
        var states = wantStatus ? Read(status) : Task.FromResult(_status);
        await Task.WhenAll(servers, states).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        var configured = await servers;
        var live = await states;
        if (wantList) _listDue = clock() + Delay(ref _listFailures, configured == null);
        _list = configured ?? _list;
        _status = live ?? _status;
        var merged = configured != null && live != null ? CapabilitiesApi.Fold(configured, live) : null;
        if (wantStatus) _statusDue = clock() + Delay(ref _statusFailures,
            live == null || merged?.Any(s => s.Enabled && s.Status == "failed") == true);
        return merged;

        static async Task<T?> Read<T>(Func<Task<T>> call) where T : class
        {
            try { return await call().ConfigureAwait(false); }
            catch (Exception) { return null; }
        }
    }
}
