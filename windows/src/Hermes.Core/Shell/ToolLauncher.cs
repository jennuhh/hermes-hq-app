using Hermes.Core.BotPages;
using Hermes.Core.Settings;

namespace Hermes.Core.Shell;

/// All Tools uses the sidebar's groups when browsing and Open Quickly's ranking when filtering.
/// The caller supplies only registered routes in the current layout.
public sealed class ToolLauncher
{
    private readonly List<MoreSearch.Item> _items = [];
    private readonly IReadOnlyList<SidebarToolGroups.Group> _groups;
    private IReadOnlyList<string> _visible = [];
    private int _index = -1;
    public IReadOnlyList<SidebarToolGroups.Group> Groups { get; private set; } = [];
    public string? MarkedId => _index >= 0 ? _visible[_index] : null;
    public string? OpenId => MarkedId ?? _visible.FirstOrDefault();

    public ToolLauncher(IEnumerable<MoreSearch.Item> tools)
    {
        var entries = tools.DistinctBy(p => p.Id).ToDictionary(p => p.Id);
        var shortcuts = MoreSearch.SettingsShown(SettingsSearch.Index).ToLookup(e => SettingsSearch.SidebarPlace(e.Target));
        _groups = SidebarToolGroups.Partition([.. entries.Keys]);
        foreach (var group in _groups)
        foreach (var id in group.PlaceIds)
        {
            var item = entries[id];
            _items.Add(MoreSearch.WithPlaceAliases(item with
            {
                Detail = group.Title,
                Keywords = [.. item.Words, .. MoreSearch.MorePageWords.GetValueOrDefault(id) ?? []],
            }, shortcuts[id]));
        }
        Filter("");
    }

    public void Filter(string query)
    {
        var searching = MoreSearch.Normalize(query).Length != 0;
        var results = searching ? MoreSearch.Rank(_items, query) : _items;
        _visible = [.. results.Select(item => item.Id)];
        _index = searching && _visible.Count > 0 ? 0 : -1;
        Groups = !searching ? _groups : _visible.Count == 0 ? [] :
            [new SidebarToolGroups.Group("results", "Results", _visible)];
    }

    public void Move(int step)
    {
        if (_visible.Count == 0) return;
        if (_index < 0) _index = step > 0 ? 0 : _visible.Count - 1;
        else _index = (_index + step + _visible.Count) % _visible.Count;
    }
}
