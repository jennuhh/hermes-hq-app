using Hermes.Core.BotPages;
using Hermes.Core.Shell;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace HermesHQ.Shell;

/// A second view of the shell's tools. Return the action after the dialog closes so the
/// destination can present its own UI and the shell can recheck the active account.
internal sealed class AllToolsPanel
{
    internal sealed record Choice(string Id, bool Pin);
    private const string ViewKey = "allToolsView";
    private readonly ContentDialog _dialog = new();
    private readonly Grid _body = new() { RowSpacing = 14 };
    private readonly TextBox _filter = new() { PlaceholderText = "Filter tools", CornerRadius = new(8) };
    private readonly StackPanel _groups = new() { Spacing = 18, Margin = new(2, 2, 12, 4) };
    private readonly ScrollViewer _scroll = new() { HorizontalScrollMode = ScrollMode.Disabled, IsTabStop = false };
    private readonly Button _switch;
    private readonly ToolLauncher _launcher;
    private readonly IReadOnlyDictionary<string, string> _details;
    private readonly Dictionary<string, Button> _buttons = [];
    private Choice? _choice;
    private bool _list = FilePreferences.Shared.Get(ViewKey) == "list";
    private int _columns;

    internal AllToolsPanel(IEnumerable<Place> tools, IReadOnlyDictionary<string, string> details)
    {
        _launcher = new(tools.Select(p => new MoreSearch.Item(p.Id, p.Title, Keywords: p.Keywords)));
        _details = details;
        _dialog.Resources["ContentDialogMaxWidth"] = 730d;
        _dialog.Content = _body;
        AutomationProperties.SetName(_dialog, "All Tools");
        AutomationProperties.SetAutomationId(_dialog, "all-tools");
        _body.RowDefinitions.Add(new() { Height = GridLength.Auto });
        _body.RowDefinitions.Add(new() { Height = GridLength.Auto });
        _body.RowDefinitions.Add(new() { Height = new(1, GridUnitType.Star) });

        var header = new Grid { ColumnSpacing = 6 };
        header.ColumnDefinitions.Add(new());
        header.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        header.Children.Add(new TextBlock
        {
            Text = "All Tools", FontSize = 22, FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
        });
        _switch = IconButton("all-tools.view", "List view", "\uEA37", () =>
        {
            _list = !_list;
            FilePreferences.Shared.Set(ViewKey, _list ? "list" : "grid");
            LayoutTools();
        });
        var close = IconButton("all-tools.close", "Close", "\uE711", Dismiss);
        Grid.SetColumn(_switch, 1);
        Grid.SetColumn(close, 2);
        header.Children.Add(_switch);
        header.Children.Add(close);
        _body.Children.Add(header);

        AutomationProperties.SetAutomationId(_filter, "all-tools.filter");
        AutomationProperties.SetName(_filter, "Filter tools");
        _filter.TextChanged += (_, _) => { _launcher.Filter(_filter.Text); DrawGroups(announce: true); };
        _filter.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is VirtualKey.Up or VirtualKey.Down)
            {
                e.Handled = true;
                _launcher.Move(e.Key == VirtualKey.Down ? 1 : -1);
                Highlight(announce: true);
            }
            else if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                if (_launcher.OpenId is { } id) Select(id, false);
            }
        };
        Grid.SetRow(_filter, 1);
        _body.Children.Add(_filter);
        _scroll.Content = _groups;
        Grid.SetRow(_scroll, 2);
        _body.Children.Add(_scroll);
        _dialog.Opened += (_, _) => _filter.Focus(FocusState.Programmatic);
    }

    internal async Task<Choice?> ShowAsync(XamlRoot root)
    {
        void Resize(XamlRoot sender, XamlRootChangedEventArgs? args)
        {
            _body.Width = Math.Clamp(sender.Size.Width - 112, 220, 660);
            _body.Height = Math.Clamp(sender.Size.Height - 148, 180, 565);
            LayoutTools();
        }
        Resize(root, null);
        root.Changed += Resize;
        try { await SafeDialog.ShowAsync(root, _dialog); }
        finally { root.Changed -= Resize; }
        return _choice;
    }

    internal void Dismiss()
    {
        _choice = null;
        _dialog.Hide();
    }

    private void Select(string id, bool pin)
    {
        _choice = new(id, pin);
        _dialog.Hide();
    }

    private void LayoutTools()
    {
        var narrow = _body.Width < 400;
        _switch.Visibility = narrow ? Visibility.Collapsed : Visibility.Visible;
        var columns = narrow || _list ? 1 : _body.Width < 600 ? 2 : 3;
        if (_columns == columns) return;
        _columns = columns;
        SetIcon(_switch, _list ? "Grid view" : "List view", _list ? "\uE80A" : "\uEA37");
        DrawGroups();
    }

    private void DrawGroups(bool announce = false)
    {
        _buttons.Clear();
        _groups.Children.Clear();
        _scroll.ChangeView(null, 0, null, true);
        if (_launcher.Groups.Count == 0)
            _groups.Children.Add(new TextBlock { Text = "No tools found", Foreground = ThemeBrushes.Get("HQLabel2Brush") });
        foreach (var group in _launcher.Groups)
        {
            var section = new StackPanel { Spacing = 8 };
            section.Children.Add(new TextBlock { Text = group.Title, FontSize = 14, FontWeight = FontWeights.SemiBold });
            var grid = new Grid { ColumnSpacing = 10, RowSpacing = _columns == 1 ? 4 : 10 };
            for (var i = 0; i < _columns; i++) grid.ColumnDefinitions.Add(new());
            for (var i = 0; i < group.PlaceIds.Count; i++)
            {
                if (i % _columns == 0) grid.RowDefinitions.Add(new() { Height = GridLength.Auto });
                var tile = Tile(Places.Get(group.PlaceIds[i]));
                Grid.SetColumn(tile, i % _columns);
                Grid.SetRow(tile, i / _columns);
                grid.Children.Add(tile);
            }
            section.Children.Add(grid);
            _groups.Children.Add(section);
        }
        Highlight(announce);
    }

    private void Highlight(bool announce)
    {
        foreach (var (id, button) in _buttons)
        {
            var active = id == _launcher.MarkedId;
            button.BorderBrush = ThemeBrushes.Get(active ? "HQTintBrush" : "CardStrokeColorDefaultBrush");
            if (active) button.StartBringIntoView();
        }
        if (!announce) return;
        var spoken = _launcher.MarkedId is { } key ? AutomationProperties.GetName(_buttons[key]) :
            _buttons.Count == 0 ? "No tools found" : $"{_buttons.Count} tools";
        (FrameworkElementAutomationPeer.FromElement(_filter) ?? FrameworkElementAutomationPeer.CreatePeerForElement(_filter))?
            .RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.ImportantMostRecent,
                spoken, "all-tools.mark");
    }

    private Grid Tile(Place place)
    {
        var list = _columns == 1;
        var detail = _details.GetValueOrDefault(place.Id);
        var tile = new Grid();
        var content = new Grid { ColumnSpacing = 12, RowSpacing = 8 };
        if (list)
        {
            content.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
            content.ColumnDefinitions.Add(new());
        }
        else
        {
            content.RowDefinitions.Add(new() { Height = GridLength.Auto });
            content.RowDefinitions.Add(new() { Height = GridLength.Auto });
        }
        var tint = place.Id switch
        {
            "quick-actions" or "files" or "briefs" => "HQOrangeBrush",
            "tasks" or "review" or "usage" => "HQGreenBrush",
            "terminal" or "command-center" => "HQLabel2Brush",
            _ => "HQTintBrush",
        };
        content.Children.Add(new FontIcon
        {
            Glyph = place.Glyph, FontSize = list ? 17 : 21, Foreground = ThemeBrushes.Get(tint),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center,
        });
        var labels = new StackPanel { Spacing = 2 };
        if (list) Grid.SetColumn(labels, 1);
        else Grid.SetRow(labels, 1);
        labels.Children.Add(new TextBlock
        {
            Text = place.Title, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap,
        });
        if (detail != null) labels.Children.Add(new TextBlock
        {
            Text = detail, FontSize = 12, Foreground = ThemeBrushes.Get("HQLabel2Brush"),
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        content.Children.Add(labels);
        var open = new Button
        {
            Content = content, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = list ? VerticalAlignment.Center : VerticalAlignment.Top,
            Padding = list ? new(14, 7, 42, 7) : new(14, 13, 12, 12), CornerRadius = new(10),
            Background = ThemeBrushes.Get("CardBackgroundFillColorDefaultBrush"), MinHeight = list ? 44 : 96,
        };
        AutomationProperties.SetAutomationId(open, "all-tools.open." + place.Id);
        AutomationProperties.SetName(open, detail == null ? place.Title : $"{place.Title}, {detail}");
        open.Click += (_, _) => Select(place.Id, false);
        _buttons[place.Id] = open;
        tile.Children.Add(open);
        // Keep Pin a separate tab stop and hit target. Opening a tool never changes Places.
        var pin = IconButton("all-tools.pin." + place.Id, $"Move {place.Title} to Places", "\uE718",
            () => Select(place.Id, true));
        pin.HorizontalAlignment = HorizontalAlignment.Right;
        pin.VerticalAlignment = list ? VerticalAlignment.Center : VerticalAlignment.Top;
        pin.Margin = new(0, list ? 0 : 5, 5, 0);
        tile.Children.Add(pin);
        return tile;
    }

    private static Button IconButton(string id, string name, string glyph, Action click)
    {
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            Padding = new(0), Width = 32, Height = 32, Foreground = ThemeBrushes.Get("HQLabel2Brush"),
        };
        AutomationProperties.SetAutomationId(button, id);
        SetIcon(button, name, glyph);
        button.Click += (_, _) => click();
        return button;
    }

    private static void SetIcon(Button button, string name, string glyph)
    {
        button.Content = new FontIcon { Glyph = glyph, FontSize = 14 };
        ToolTipService.SetToolTip(button, name);
        AutomationProperties.SetName(button, name);
    }
}
