using Hermes.Core.Capabilities;
using HermesHQ.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace HermesHQ.Features.Capabilities;

/// The first-use state of the GBrain tool. Switch to the real dashboard in the same place as soon
/// as the selected bot exposes it. Never infer "not installed" from a missing dashboard alone.
internal sealed class GBrainSetupScreen(string? requested, Action<PluginPageTarget> show) : Screen
{
    private readonly CapabilitiesApi? _api = CapabilitiesServices.Api;
    private readonly CancellationTokenSource _lifetime = new();
    private string? _profile = requested;
    private PluginInfo? _installed;
    private bool _checking = true, _changing;
    private string? _error;

    public override string Title => "GBrain";
    private bool Active => !_lifetime.IsCancellationRequested && _api == CapabilitiesServices.Api;
    private string BotName => CapabilitiesServices.BotName(_profile ?? "default");

    public static UIElement CatalogSection(CapabilitiesModel model)
    {
        var row = Kit.Row("GBrain", GBrainHome.Summary, leading: Kit.Tile(Places.Get(GBrainHome.PlaceId).Glyph, 34),
            trailing: Kit.Text(model.Plugins?.Any(p => p.Name == GBrainHome.PluginName) == true ? "Installed" : "Beta", 13, secondary: true),
            click: () => Navigator.Open(GBrainHome.PlaceId, model.Profile), chevron: true);
        AutomationProperties.SetAutomationId(row, "plugins.gbrain");
        return Kit.Section("From HQ", [row], "Made by HQ. This plugin is outside the catalog reviewed by Nous.");
    }

    public override void Shown() => _ = CheckAsync();
    public override void Hidden() => _lifetime.Cancel();

    public override Task RefreshAsync() => _changing || _checking ? Task.CompletedTask : CheckAsync();

    private async Task CheckAsync()
    {
        _checking = true;
        _error = null;
        _installed = null;
        Render();
        try
        {
            var visible = CapabilitiesServices.Bots().Select(b => b.Name).ToList();
            var candidate = GBrainHome.InitialProfile(PluginPagesService.Listed(), visible, _profile);
            if (_api == null || candidate == null)
            {
                _error = "Connect to a gateway with a visible bot to open GBrain.";
                return;
            }
            _profile = candidate;
            var (plugin, pages) = await GBrainHome.ReadAsync(_api, _profile, CapabilitiesServices.ReadOnly, _lifetime.Token);
            if (!Active) return;
            _installed = plugin;
            if (pages != null)
            {
                PluginPagesService.Note(pages, _profile);
                var bots = CapabilitiesServices.Bots();
                if (bots.Any(b => b.Name == _profile) && pages.FirstOrDefault(p => p.Name == GBrainHome.PluginName) is { } page)
                    show(new PluginPageTarget(page, _profile, BotName, bots.Select(b => (b.Name, b.DisplayName)).ToList()));
            }
        }
        catch (Exception e)
        {
            _error = CapabilitiesWords.IsUnknownMethod(e) ? CapabilitiesWords.PluginsTooOld : McpEntryMask.Phone.Text(CapabilitiesWords.Detail(e));
        }
        finally
        {
            _checking = false;
            if (Active) Render();
        }
    }

    private async Task ChangeAsync()
    {
        if (!Active || _api == null || _profile == null || _changing || _checking || PluginInstallScreen.Running ||
            GBrainHome.SetupAction(_installed, CapabilitiesServices.ReadOnly) is not { } action) return;
        _changing = PluginInstallScreen.Running = true;
        Render();
        try
        {
            var verb = "Turn On";
            var message = GBrainHome.Disclosure;
            if (action is PluginAction.Install install)
            {
                var inspection = await _api.InspectPluginAsync(install.Identifier, null, _profile, _lifetime.Token);
                if (!Active) return;
                if (inspection is { Ok: false })
                {
                    _error = McpEntryMask.Phone.Text(inspection.Error ?? "Hermes couldn’t check the GBrain plugin. Try again.");
                    return;
                }
                var lines = inspection?.Capabilities?.SummaryLines() ?? [];
                verb = lines.Count > 0 ? "Grant & Install" : "Install";
                message = $"Hermes will download and run {install.Identifier} on this gateway.\n\n" + message;
                if (lines.Count > 0) message += "\n\nRequested access\n• " + string.Join("\n• ", lines);
                action = install with { InspectedSha = inspection?.Sha, CapabilityConsent = inspection?.CapabilityConsent };
            }
            if (!await Kit.Confirm(Root, $"{(action is PluginAction.Install ? "Install" : "Turn On")} GBrain for {BotName}?", message, verb)) return;
            if (!Active || CapabilitiesServices.ReadOnly || !CapabilitiesServices.Bots().Any(b => b.Name == _profile)) return;
            var result = await _api.PluginAsync(action, _profile);
            if (!Active) return;
            if (result.ConsentRequired)
                _error = $"Hermes needs confirmation on the host. Run hermes plugins install {GBrainHome.Source} --enable for {BotName}.";
            else if (!result.Ok || result.ScanBlocked)
                _error = McpEntryMask.Phone.Text(result.Error ?? result.Warnings.FirstOrDefault() ?? "Hermes couldn’t enable GBrain.");
            else await CheckAsync();
        }
        catch (Exception e) { _error = McpEntryMask.Phone.Text(CapabilitiesWords.Detail(e)); }
        finally
        {
            _changing = PluginInstallScreen.Running = false;
            if (Active) Render();
        }
    }

    public override void Build(StackPanel page)
    {
        if (_checking || _changing)
        {
            var label = _changing ? "Setting up GBrain…" : "Checking for GBrain…";
            page.Children.Add(Kit.Section(null, [Kit.Row(label, leading: Kit.Spinner())]));
            return;
        }

        if (_profile != null && CapabilitiesServices.Bots().Any(b => b.Name == _profile))
            page.Children.Add(BotRow.Make(_profile, false, profile =>
            {
                _profile = profile;
                _ = CheckAsync();
            }));
        if (_error != null)
        {
            page.Children.Add(Kit.LoadError("Couldn’t Open GBrain", _error, () => _ = RefreshAsync()));
            return;
        }
        var rows = new List<UIElement>();
        if (_installed is { Enabled: true })
        {
            rows.Add(Kit.Plain($"GBrain is on for {BotName}, but its page isn’t visible. Check the dashboard’s hidden plugins. If you just installed it, restart Hermes and try again."));
            rows.Add(Kit.Pad(Kit.Button("Check Again", () => _ = RefreshAsync(), accent: true)));
        }
        else
        {
            rows.Add(Kit.Plain(_installed == null ? GBrainHome.Summary : $"The GBrain plugin is off for {BotName}.", secondary: false));
            rows.Add(Kit.Plain(GBrainHome.Setup));
            if (GBrainHome.SetupAction(_installed, CapabilitiesServices.ReadOnly) is { } action)
            {
                var label = action is PluginAction.Install ? "Install GBrain Plugin" : "Turn On GBrain";
                var button = Kit.Button(label, () => _ = ChangeAsync(), accent: true,
                    enabled: !PluginInstallScreen.Running, name: $"{label} for {BotName}");
                AutomationProperties.SetAutomationId(button, "gbrain.setup");
                rows.Add(Kit.Pad(button));
            }
            else rows.Add(Kit.Plain(CapabilitiesServices.ReadOnly ? "This gateway is read-only." : "Update Hermes to turn on this plugin."));
        }
        rows.Add(Kit.Row("Setup Instructions", trailing: Kit.Glyph(Kit.OpenOut), click: () =>
            Kit.Open($"https://github.com/{Hermes.Core.Notifications.AddOnChanges.DefaultRepo}/tree/main/{GBrainHome.PluginName}#readme")));
        page.Children.Add(Kit.Section("GBrain (Beta)", rows, GBrainHome.Disclosure));
    }
}
