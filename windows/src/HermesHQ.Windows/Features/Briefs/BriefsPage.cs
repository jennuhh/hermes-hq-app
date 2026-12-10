using Hermes.Core.Bots;
using Hermes.Core.Briefs;
using Hermes.Core.Settings;
using HermesHQ.Features.Settings;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;

namespace HermesHQ.Features.Briefs;

/// Briefs pane: scheduled cron output grouped by job name (newest first), collapsible per job,
/// with consecutive quiet deliveries collapsed into expandable digest rows and per-job unread badges.
public sealed partial class BriefsPage : Page
{
    private readonly Grid _header;
    private readonly Button _markAllButton;
    private readonly ScrollViewer _scroller;
    private readonly StackPanel _groupsPanel;
    private readonly StackPanel _emptyState;

    private readonly HashSet<string> _collapsedJobs = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _expandedDigests = new(StringComparer.Ordinal);
    private BriefsStore? _store;
    private IDisposable? _veil;

    public BriefsPage()
    {
        NavigationCacheMode = NavigationCacheMode.Disabled;
        Background = ThemeBrushes.Get("HQPageBrush");

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        _header = new Grid { Padding = PageBar.Padding(14, 10) };
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var title = new TextBlock { Text = "Briefs", VerticalAlignment = VerticalAlignment.Center };
        PageBar.Title(title, "briefs");
        _header.Children.Add(title);

        _markAllButton = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Content = new TextBlock { Text = "Mark all read", FontSize = 12.5 },
            Visibility = Visibility.Collapsed,
        };
        AutomationProperties.SetAutomationId(_markAllButton, "briefs.mark-all-read");
        _markAllButton.Click += (_, _) => _store?.MarkAllRead();
        Grid.SetColumn(_markAllButton, 1);
        _header.Children.Add(_markAllButton);
        root.Children.Add(_header);

        _groupsPanel = new StackPanel
        {
            Spacing = 12,
            MaxWidth = 900,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(20, 8, 20, 28),
        };

        _emptyState = new StackPanel
        {
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(32, 80, 32, 32),
            Visibility = Visibility.Collapsed,
            Children =
            {
                new FontIcon
                {
                    Glyph = "\uE8A1",
                    FontSize = 32,
                    Foreground = ThemeBrushes.Get("HQLabel3Brush"),
                    HorizontalAlignment = HorizontalAlignment.Center,
                },
                new TextBlock
                {
                    Text = "No briefs yet",
                    FontSize = 16,
                    FontWeight = FontWeights.SemiBold,
                    HorizontalAlignment = HorizontalAlignment.Center,
                },
                new TextBlock
                {
                    Text = "Scheduled cron job deliveries routed out of Bot Chat will appear here, grouped by job.",
                    FontSize = 13,
                    TextWrapping = TextWrapping.Wrap,
                    TextAlignment = TextAlignment.Center,
                    MaxWidth = 380,
                    Foreground = ThemeBrushes.Get("HQLabel2Brush"),
                },
            },
        };

        var bodyHost = new Grid();
        bodyHost.Children.Add(_groupsPanel);
        bodyHost.Children.Add(_emptyState);

        _scroller = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = bodyHost,
        };
        Grid.SetRow(_scroller, 1);
        root.Children.Add(_scroller);

        Content = root;

        Loaded += (_, _) =>
        {
            _veil ??= PageBar.AttachScrollVeil(_header, _scroller);
            ApplyBackdrop();
            ThemeService.Changed -= OnLookChanged;
            ThemeService.Changed += OnLookChanged;
            BackdropPrefs.Changed -= OnLookChanged;
            BackdropPrefs.Changed += OnLookChanged;
        };
        Unloaded += (_, _) =>
        {
            ThemeService.Changed -= OnLookChanged;
            BackdropPrefs.Changed -= OnLookChanged;
            _veil?.Dispose();
            _veil = null;
        };
    }

    private void ApplyBackdrop()
    {
        Background = BackdropPainter.CreateBrush(BackdropPlace.App) ?? ThemeBrushes.Get("HQPageBrush");
    }

    private void OnLookChanged()
    {
        ApplyBackdrop();
        Render();
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        AppState.ClientChanged -= OnClientChanged;
        AppState.ClientChanged += OnClientChanged;
        AttachStore(BriefsHub.Current);
        Render();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        AppState.ClientChanged -= OnClientChanged;
        // Detach before marking read so the leaving page does not queue an extra Render().
        var leaving = _store;
        AttachStore(null);
        // Leaving Briefs marks everything shown during this visit as read, so only newer entries
        // light up per-job unread badges on the next visit.
        leaving?.MarkAllRead();
    }

    private void OnClientChanged(Hermes.Core.HermesClient? _)
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (AppShutdown.Stopping) return;
            AttachStore(BriefsHub.Current);
            Render();
        });
    }

    private void AttachStore(BriefsStore? store)
    {
        if (ReferenceEquals(_store, store)) return;
        if (_store != null) _store.Changed -= OnStoreChanged;
        _store = store;
        if (_store != null) _store.Changed += OnStoreChanged;
    }

    private void OnStoreChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!AppShutdown.Stopping) Render();
        });
    }

    private void Render()
    {
        _groupsPanel.Children.Clear();
        var groups = _store?.Groups() ?? [];
        var totalUnread = _store?.TotalUnreadCount ?? 0;
        _markAllButton.Visibility = totalUnread > 0 ? Visibility.Visible : Visibility.Collapsed;

        if (groups.Count == 0)
        {
            _emptyState.Visibility = Visibility.Visible;
            return;
        }
        _emptyState.Visibility = Visibility.Collapsed;

        foreach (var group in groups)
            _groupsPanel.Children.Add(BuildJobGroupCard(group));
    }

    private Border BuildJobGroupCard(BriefJobGroup group)
    {
        var collapsed = _collapsedJobs.Contains(group.JobName);

        var cardStack = new StackPanel();
        cardStack.Children.Add(BuildGroupHeader(group, collapsed));

        if (!collapsed)
        {
            var rowsPanel = new StackPanel();
            for (var i = 0; i < group.Rows.Count; i++)
            {
                rowsPanel.Children.Add(new Border
                {
                    Height = 1,
                    Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
                });
                rowsPanel.Children.Add(group.Rows[i] switch
                {
                    BriefDigestRow digest => BuildDigestRow(digest),
                    BriefSingleRow single => BuildEntryRow(single.Entry, indented: false),
                    _ => new Grid(),
                });
            }
            cardStack.Children.Add(rowsPanel);
        }

        return new Border
        {
            Background = ThemeBrushes.Get("HQSoftCardBrush"),
            BorderBrush = ThemeBrushes.Get("HQSoftCardStrokeBrush"),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Child = cardStack,
        };
    }

    private Button BuildGroupHeader(BriefJobGroup group, bool collapsed)
    {
        var grid = new Grid { ColumnSpacing = 10, Padding = new Thickness(14, 10, 14, 10) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var chevron = new FontIcon
        {
            Glyph = collapsed ? "\uE76C" : "\uE70D",
            FontSize = 10,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = ThemeBrushes.Get("HQLabel2Brush"),
        };
        grid.Children.Add(chevron);

        var titleStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        titleStack.Children.Add(new TextBlock
        {
            Text = group.JobName,
            FontSize = 14,
            FontWeight = FontWeights.SemiBold,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        });
        if (group.UnreadCount > 0)
        {
            titleStack.Children.Add(new Border
            {
                Background = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(6, 1, 6, 1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = group.UnreadCount == 1 ? "1 new" : $"{group.UnreadCount} new",
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeBrushes.Get("TextOnAccentFillColorPrimaryBrush"),
                },
            });
        }
        Grid.SetColumn(titleStack, 1);
        grid.Children.Add(titleStack);

        var meta = new TextBlock
        {
            Text = $"{group.Entries.Count} · {ListTime.Format(group.LatestTimestamp)}",
            FontSize = 12,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = ThemeBrushes.Get("HQLabel2Brush"),
        };
        Grid.SetColumn(meta, 2);
        grid.Children.Add(meta);

        var headerButton = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(10, 10, collapsed ? 10 : 0, collapsed ? 10 : 0),
            Content = grid,
        };
        AutomationProperties.SetName(headerButton, group.UnreadCount > 0
            ? $"{group.JobName}, {group.UnreadCount} new"
            : group.JobName);
        headerButton.Click += (_, _) =>
        {
            if (!_collapsedJobs.Add(group.JobName)) _collapsedJobs.Remove(group.JobName);
            _store?.MarkJobRead(group.JobName);
            Render();
        };
        return headerButton;
    }

    private UIElement BuildDigestRow(BriefDigestRow digest)
    {
        var expanded = _expandedDigests.Contains(digest.CollapseKey);
        var container = new StackPanel();

        var grid = new Grid { ColumnSpacing = 8, Padding = new Thickness(14, 9, 14, 9) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        grid.Children.Add(new FontIcon
        {
            Glyph = expanded ? "\uE70D" : "\uE76C",
            FontSize = 9,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = ThemeBrushes.Get("HQLabel3Brush"),
        });

        var summary = new TextBlock
        {
            Text = digest.Summary,
            FontSize = 13,
            Foreground = ThemeBrushes.Get("HQLabel2Brush"),
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        Grid.SetColumn(summary, 1);
        grid.Children.Add(summary);

        var time = new TextBlock
        {
            Text = ListTime.Format(digest.LatestTimestamp),
            FontSize = 11.5,
            Foreground = ThemeBrushes.Get("HQLabel3Brush"),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(time, 2);
        grid.Children.Add(time);

        var button = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(0),
            Content = grid,
        };
        AutomationProperties.SetName(button, digest.Summary);
        button.Click += (_, _) =>
        {
            if (!_expandedDigests.Add(digest.CollapseKey)) _expandedDigests.Remove(digest.CollapseKey);
            Render();
        };
        container.Children.Add(button);

        if (expanded)
        {
            foreach (var entry in digest.Entries)
            {
                container.Children.Add(new Border
                {
                    Height = 1,
                    Margin = new Thickness(28, 0, 0, 0),
                    Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
                    Opacity = 0.5,
                });
                container.Children.Add(BuildEntryRow(entry, indented: true));
            }
        }

        return container;
    }

    private static Grid BuildEntryRow(BriefEntry entry, bool indented)
    {
        var grid = new Grid
        {
            Padding = new Thickness(indented ? 28 : 14, 10, 14, 10),
            RowSpacing = 4,
        };
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var time = new TextBlock
        {
            Text = ListTime.Format(entry.Timestamp),
            FontSize = 11.5,
            Foreground = ThemeBrushes.Get("HQLabel3Brush"),
        };
        grid.Children.Add(time);

        var body = new TextBlock
        {
            Text = string.IsNullOrWhiteSpace(entry.Body) ? "(no output)" : entry.Body,
            FontSize = 13.5,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            Foreground = ThemeBrushes.Get(string.IsNullOrWhiteSpace(entry.Body) ? "HQLabel3Brush" : "HQLabelBrush"),
        };
        Grid.SetRow(body, 1);
        grid.Children.Add(body);
        return grid;
    }
}
