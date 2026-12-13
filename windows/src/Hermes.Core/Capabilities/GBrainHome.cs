using Hermes.Core.BotPages;
using Hermes.Core.Notifications;

namespace Hermes.Core.Capabilities;

/// A permanent destination backed by the selected bot's dashboard, even before installation.
public static class GBrainHome
{
    public const string PlaceId = "gbrain";
    public const string PluginName = AddOnChanges.GBrainPluginName;
    public const string Source = AddOnChanges.DefaultRepo + "/" + PluginName;
    public const string Summary = "Search your knowledge base, follow links between pages and recall saved facts.";
    public const string Setup = "GBrain must be installed and initialized on the computer running Hermes. This plugin connects HQ to it.";
    public const string Disclosure = "The bot can search and read GBrain. Results may be sent to its model. GBrain may use its configured providers for hybrid search and sync. Bot writes and automatic recall are off by default.";

    public static bool Matches(string query) => string.IsNullOrWhiteSpace(query)
        || MoreSearch.Score(query, "GBrain", MoreSearch.PageKeywords[PlaceId], Summary) != null;

    // First-party plugins sit outside the Nous catalog, with their own install and disclosure.
    public static bool ShowIn(MarketplaceState state) => state.Kind != MarketplaceKind.Skills
        && state.Tiers.Count == 0 && (state.Categories.Count == 0 || state.Categories.Contains("memory"))
        && Matches(state.Trimmed);

    /// Prefer a visible bot with a page. A bot-specific shortcut never falls back to a different bot.
    public static string? InitialProfile(IEnumerable<PluginPageListed> listed, IReadOnlyList<string> visible, string? requested)
    {
        if (requested != null) return visible.Contains(requested) ? requested : null;
        var profiles = listed.FirstOrDefault(p => p.Page.Name == PluginName)?.Profiles;
        return visible.FirstOrDefault(p => profiles?.Contains(p) == true) ?? visible.FirstOrDefault();
    }

    /// A stale discovery cache can outlive a toggle. Read the real state before opening or offering installation.
    public static async Task<(PluginInfo? Plugin, IReadOnlyList<PluginDashboardPage>? Pages)> ReadAsync(
        CapabilitiesApi api, string profile, bool readOnly, CancellationToken ct)
    {
        var plugins = await api.PluginsAsync(profile, ct).ConfigureAwait(false);
        var plugin = plugins.FirstOrDefault(p => p.Name == PluginName);
        if (plugin is not { Enabled: true }) return (plugin, null);
        var dashboard = new DashboardPagesApi(api.Session);
        var pages = readOnly || api.ReadOnly
            ? await dashboard.ListAsync(profile, ct).ConfigureAwait(false)
            : await dashboard.PagesAsync(profile, new HashSet<string> { PluginName }, new HashSet<string>(), ct).ConfigureAwait(false);
        return (plugin, pages);
    }

    /// Called only after reading this bot's installed plugins. Never replace an existing installation.
    public static PluginAction? SetupAction(PluginInfo? plugin, bool readOnly) => readOnly ? null : plugin switch
    {
        null => new PluginAction.Install(Source, Force: false, Enable: true, Ref: null),
        { Name: PluginName, Enabled: false, Key: { } key } => new PluginAction.Toggle(key, true),
        _ => null,
    };
}
