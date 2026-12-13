using System.Text.RegularExpressions;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Browser;

/// The durable state of one gateway/profile's browser. A tab belongs to one chat unless pinned.
/// The page's data, permissions, and agent access are never restored from disk.
public sealed class PreviewWorkspace
{
    public const int Limit = 8;
    public sealed record SavedTab(Guid Id, string Address, string Owner, bool Pinned);
    public sealed record Snapshot(List<SavedTab> Tabs, Dictionary<string, Guid> Selected, Dictionary<string, List<string>> Recent);
    public sealed class Tab
    {
        public required Guid Id { get; init; }
        public required string Owner { get; set; }
        public Uri? Url { get; set; }
        public bool Pinned { get; set; }
        public string Title { get; set; } = "";
        public bool Shared { get; set; }
    }

    private readonly List<Tab> _tabs = [];
    private readonly Dictionary<string, Guid> _selected = [];
    private readonly Dictionary<string, List<string>> _recent = [];
    private string _session;
    public IEnumerable<Tab> Tabs => _tabs.Where(t => t.Owner == _session || t.Pinned);
    public Tab? Active => Tabs.FirstOrDefault(t => t.Id == _selected.GetValueOrDefault(_session)) ?? Tabs.FirstOrDefault();
    public IReadOnlyList<string> Recent => _recent.TryGetValue(_session, out var items) ? items : [];

    public PreviewWorkspace(string session, Snapshot? saved = null)
    {
        _session = session;
        if (saved is not { Tabs: not null, Selected: not null, Recent: not null }) return;
        foreach (var t in saved.Tabs)
        {
            if (t is not { Address.Length: > 0, Owner.Length: > 0 } || t.Id == Guid.Empty || _tabs.Any(x => x.Id == t.Id)
                || PreviewTarget.Parse(t.Address, allowLoopback: true) is not PreviewTarget.Page page) continue;
            _tabs.Add(new Tab { Id = t.Id, Owner = t.Owner, Url = page.Url, Pinned = t.Pinned });
        }
        foreach (var (key, id) in saved.Selected) _selected[key] = id;
        foreach (var (key, urls) in saved.Recent)
            if (urls != null) _recent[key] = urls.Where(s => s is { Length: > 0 and <= 8192 }).TakeLast(4).ToList();
    }

    public Snapshot Save()
    {
        // Keep a bounded amount of history, always including this chat and all pins.
        var saved = _tabs.Where(t => t.Url != null && (t.Pinned || t.Owner == _session))
            .Concat(_tabs.Where(t => t.Url != null && !t.Pinned && t.Owner != _session).TakeLast(120))
            .Select(t => new SavedTab(t.Id, t.Url!.AbsoluteUri, t.Owner, t.Pinned)).ToList();
        return new(saved, _selected.TakeLast(128).ToDictionary(), _recent.TakeLast(64).ToDictionary());
    }

    public void Adopt(string session)
    {
        if (_session == session || session.Length == 0) return;
        foreach (var tab in _tabs.Where(t => t.Owner == _session)) tab.Owner = session;
        if (_selected.Remove(_session, out var id)) _selected[session] = id;
        if (_recent.Remove(_session, out var items)) _recent[session] = items;
        _session = session;
    }

    public Tab? Open(Uri? url, bool fromAgent = false)
    {
        // An agent open may never adopt a tab the user has kept private.
        var tab = url == null ? null : Tabs.FirstOrDefault(t => (!fromAgent || t.Shared)
            && t.Url != null && PreviewTabRules.SameUrl(t.Url, url));
        if (tab == null)
        {
            if (Tabs.Count() >= Limit) return null;
            tab = new Tab { Id = Guid.NewGuid(), Owner = _session, Url = url, Shared = fromAgent };
            _tabs.Add(tab);
        }
        Select(tab);
        return tab;
    }

    public void Select(Tab tab)
    {
        if (!Tabs.Contains(tab)) return;
        _selected.Remove(_session);
        _selected[_session] = tab.Id;
    }

    public void TogglePin(Tab tab)
    {
        if (!Tabs.Contains(tab) || tab.Url == null) return;
        tab.Pinned = !tab.Pinned;
        tab.Owner = _session;
    }

    public void Close(Tab tab)
    {
        var visible = Tabs.ToList();
        var index = visible.IndexOf(tab);
        if (index < 0) return;
        var selected = Active == tab;
        _tabs.Remove(tab);
        if (selected && visible.Count > 1) Select(visible[index == 0 ? 1 : index - 1]);
        else if (selected) _selected.Remove(_session);
    }

    public void Suggest(string address)
    {
        if (PreviewTarget.Parse(address, allowLoopback: true) is not PreviewTarget.Page page) return;
        if (!_recent.Remove(_session, out var items)) items = [];
        items.Remove(page.Url.AbsoluteUri);
        items.Add(page.Url.AbsoluteUri);
        if (items.Count > 4) items.RemoveAt(0);
        _recent[_session] = items;
    }
    public void Dismiss(string address) => _recent.GetValueOrDefault(_session)?.Remove(address);

    // Only development URLs from successful tool results. Do not mine ordinary chat messages.
    private static readonly Regex Local = new(
        """\bhttps?://[^\s<>"'`\\]+""",
        RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.NonBacktracking);

    public static IEnumerable<string> DevelopmentUrls(string? result)
    {
        if (string.IsNullOrEmpty(result)) yield break;
        foreach (Match match in Local.Matches(result[..Math.Min(32768, result.Length)]))
        {
            var raw = match.Value.TrimEnd('.', ',', ')', '}', ';');
            if (raw.EndsWith(']') && !raw.EndsWith("[::1]", StringComparison.Ordinal)) raw = raw.TrimEnd(']');
            if (PreviewTarget.Parse(raw, allowLoopback: true) is PreviewTarget.Page p && LinkTargets.IsLoopback(p.Url.Host))
                yield return p.Url.AbsoluteUri;
        }
    }

    // Ordinary links must still obey WebViewSecurityPolicy. A loopback grant is for exactly one origin
    // and is only issued for an explicit local address, never for a redirect from a public site.
    public static bool MatchesLocalOrigin(Uri? grant, string? raw) =>
        grant != null && LinkTargets.IsLoopback(grant.Host) && raw != null && raw.Contains("://", StringComparison.Ordinal)
        && PreviewTarget.Parse(raw, allowLoopback: true) is PreviewTarget.Page p
        && grant.Scheme == p.Url.Scheme && grant.IdnHost == p.Url.IdnHost && grant.Port == p.Url.Port;
}
