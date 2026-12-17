using Hermes.Core.Bots;
using Hermes.Core.Briefs;
using Hermes.Core.SelfImprovement;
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
using Windows.UI;

namespace HermesHQ.Features.Briefs;

/// Briefs pane: scheduled cron output grouped by job name (newest first), collapsible per job,
/// with consecutive quiet deliveries collapsed into expandable digest rows and per-job unread badges.
[Microsoft.UI.Xaml.Data.Bindable]
public sealed partial class BriefsPage : Page
{
    private readonly Grid _header;
    private readonly InfoBar _triageNotice;
    private readonly ProgressRing _syncRing;
    private readonly Button _markAllButton;
    private readonly Button _refreshButton;
    private readonly ScrollViewer _scroller;
    private readonly StackPanel _groupsPanel;
    private readonly StackPanel _emptyState;
    private readonly ProgressRing _emptyRing;
    private readonly FontIcon _emptyIcon;
    private readonly TextBlock _emptyTitle;
    private readonly TextBlock _emptySubtitle;

    private readonly HashSet<string> _collapsedJobs = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _expandedDigests = new(StringComparer.Ordinal);
    private readonly HashSet<string> _expandedEntries = new(StringComparer.Ordinal);
    private readonly HashSet<string> _expandedReviewedEntries = new(StringComparer.Ordinal);
    private readonly HashSet<string> _loadingEntries = new(StringComparer.Ordinal);
    private readonly HashSet<string> _markingEntries = new(StringComparer.Ordinal);
    private string _triageFilter = "all";
    private BriefsStore? _store;
    private bool _open;
    private bool Owns(BriefsStore? store) => _open && !AppShutdown.Stopping && store != null &&
        ReferenceEquals(_store, store) && ReferenceEquals(store, BriefsHub.Current);
    private IDisposable? _veil;

    public BriefsPage()
    {
        NavigationCacheMode = NavigationCacheMode.Disabled;
        Background = ThemeBrushes.Get("HQPageBrush");

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        _header = new Grid { Padding = PageBar.Padding(14, 10) };
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var title = new TextBlock { Text = "Briefs", VerticalAlignment = VerticalAlignment.Center };
        PageBar.Title(title, "briefs");
        _header.Children.Add(title);

        _syncRing = new ProgressRing
        {
            Width = 14,
            Height = 14,
            IsActive = false,
            Visibility = Visibility.Collapsed,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 8, 0),
        };
        Grid.SetColumn(_syncRing, 1);
        _header.Children.Add(_syncRing);

        _markAllButton = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Content = new TextBlock { Text = "Mark all read", FontSize = 12.5 },
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(0, 0, 4, 0),
        };
        AutomationProperties.SetAutomationId(_markAllButton, "briefs.mark-all-read");
        _markAllButton.Click += (_, _) => { if (Owns(_store)) _store?.MarkAllRead(); };
        Grid.SetColumn(_markAllButton, 2);
        _header.Children.Add(_markAllButton);

        _refreshButton = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Content = new FontIcon { Glyph = "\uE72C", FontSize = 14 },
        };
        AutomationProperties.SetAutomationId(_refreshButton, "briefs.refresh");
        AutomationProperties.SetName(_refreshButton, "Refresh briefs");
        ToolTipService.SetToolTip(_refreshButton, "Refresh briefs");
        _refreshButton.Click += (_, _) => _ = BriefsHub.RefreshAsync(force: true);
        Grid.SetColumn(_refreshButton, 3);
        _header.Children.Add(_refreshButton);
        root.Children.Add(_header);

        _triageNotice = new InfoBar
        {
            IsOpen = false,
            IsClosable = true,
            Severity = InfoBarSeverity.Informational,
            Margin = new Thickness(20, 4, 20, 4),
        };
        Grid.SetRow(_triageNotice, 1);
        root.Children.Add(_triageNotice);

        _groupsPanel = new StackPanel
        {
            Spacing = 12,
            MaxWidth = 900,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(20, 8, 20, 28),
        };

        _emptyRing = new ProgressRing
        {
            Width = 24,
            Height = 24,
            IsActive = false,
            Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        _emptyIcon = new FontIcon
        {
            Glyph = "\uE8A1",
            FontSize = 32,
            Foreground = ThemeBrushes.Get("HQLabel3Brush"),
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        _emptyTitle = new TextBlock
        {
            Text = "No briefs yet",
            FontSize = 16,
            FontWeight = FontWeights.SemiBold,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        _emptySubtitle = new TextBlock
        {
            Text = "Scheduled cron job outputs and routed bot briefs appear here, grouped by job.",
            FontSize = 13,
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Center,
            MaxWidth = 380,
            Foreground = ThemeBrushes.Get("HQLabel2Brush"),
        };

        _emptyState = new StackPanel
        {
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(32, 80, 32, 32),
            Visibility = Visibility.Collapsed,
            Children = { _emptyRing, _emptyIcon, _emptyTitle, _emptySubtitle },
        };

        var bodyHost = new Grid();
        bodyHost.Children.Add(_groupsPanel);
        bodyHost.Children.Add(_emptyState);

        _scroller = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = bodyHost,
        };
        Grid.SetRow(_scroller, 2);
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
        if (AppShutdown.Stopping) return;
        if (DispatcherQueue.HasThreadAccess)
        {
            ApplyBackdrop();
            Render();
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            if (AppShutdown.Stopping) return;
            ApplyBackdrop();
            Render();
        });
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        _open = true;
        AppState.ClientChanged -= OnClientChanged;
        AppState.ClientChanged += OnClientChanged;
        BriefsHub.SyncStateChanged -= OnSyncStateChanged;
        BriefsHub.SyncStateChanged += OnSyncStateChanged;
        AttachStore(BriefsHub.Current);
        Render();
        _ = BriefsHub.RefreshAsync(force: false);
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        _open = false;
        AppState.ClientChanged -= OnClientChanged;
        BriefsHub.SyncStateChanged -= OnSyncStateChanged;
        // Detach before marking read so the leaving page does not queue an extra Render().
        var leaving = _store;
        AttachStore(null);
        // Leaving Briefs marks everything shown during this visit as read, so only newer entries
        // light up per-job unread badges on the next visit.
        if (leaving != null && ReferenceEquals(leaving, BriefsHub.Current)) leaving.MarkAllRead();
    }

    private void OnClientChanged(Hermes.Core.HermesClient? client)
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_open || AppShutdown.Stopping || !ReferenceEquals(client, AppState.Client)) return;
            AttachStore(BriefsHub.Current);
            Render();
            _ = BriefsHub.RefreshAsync(force: false);
        });
    }

    private void OnSyncStateChanged()
    {
        if (AppShutdown.Stopping || !_open) return;
        if (DispatcherQueue.HasThreadAccess)
        {
            Render();
            return;
        }
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_open && !AppShutdown.Stopping) Render();
        });
    }

    private void AttachStore(BriefsStore? store)
    {
        if (ReferenceEquals(_store, store)) return;
        if (_store != null) _store.Changed -= OnStoreChanged;
        _collapsedJobs.Clear();
        _expandedDigests.Clear();
        _store = store;
        if (_store != null) _store.Changed += OnStoreChanged;
    }

    private void OnStoreChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (Owns(_store)) Render();
        });
    }

    private void Render()
    {
        var syncing = BriefsHub.IsSyncing;
        _syncRing.IsActive = syncing;
        _syncRing.Visibility = syncing ? Visibility.Visible : Visibility.Collapsed;
        _refreshButton.IsEnabled = !syncing;

        _groupsPanel.Children.Clear();
        var active = Owns(_store) ? _store : null;
        var groups = active?.Groups() ?? [];
        var totalUnread = active?.TotalUnreadCount ?? 0;
        _markAllButton.Visibility = totalUnread > 0 ? Visibility.Visible : Visibility.Collapsed;

        if (groups.Count == 0)
        {
            _emptyRing.IsActive = syncing;
            _emptyRing.Visibility = syncing ? Visibility.Visible : Visibility.Collapsed;
            _emptyIcon.Visibility = syncing ? Visibility.Collapsed : Visibility.Visible;
            _emptyTitle.Text = syncing ? "Loading briefs…" : "No briefs yet";
            _emptySubtitle.Text = syncing
                ? "Fetching recent scheduled job runs from your gateway."
                : "Scheduled cron job outputs and routed bot briefs appear here, grouped by job.";
            _emptyState.Visibility = Visibility.Visible;
            return;
        }
        _emptyRing.IsActive = false;
        _emptyState.Visibility = Visibility.Collapsed;

        var triages = BriefsHub.HouseholdTriages;
        if (BriefsHub.HouseholdMounted || triages.Count > 0)
        {
            var flaggedCount = triages.Count(t => t.Flagged);
            var reviewedCount = triages.Count(t => t.IsReviewed);
            var bar = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                Children =
                {
                    MakeTriageFilterPill("All", "all"),
                    MakeTriageFilterPill("Needs attention", "unreviewed"),
                    MakeTriageFilterPill(flaggedCount > 0 ? $"Flagged ({flaggedCount})" : "Flagged", "flagged"),
                    MakeTriageFilterPill(reviewedCount > 0 ? $"Reviewed ({reviewedCount})" : "Reviewed", "reviewed"),
                },
            };
            if (!BriefsHub.HouseholdWriteEnabled)
            {
                bar.Children.Add(new TextBlock
                {
                    Text = "· Triage sync read-only (write_disabled)",
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center,
                    Foreground = ThemeBrushes.Get("HQLabel3Brush"),
                    Margin = new Thickness(4, 0, 0, 0),
                });
            }
            _groupsPanel.Children.Add(bar);
        }

        foreach (var group in groups)
        {
            if (BuildJobGroupCard(group, triages) is { } card)
                _groupsPanel.Children.Add(card);
        }
    }

    private Button MakeTriageFilterPill(string label, string key)
    {
        var active = string.Equals(_triageFilter, key, StringComparison.Ordinal);
        var btn = new Button
        {
            Content = label,
            FontSize = 12,
            Padding = new Thickness(10, 4, 10, 4),
            CornerRadius = new CornerRadius(12),
            Style = active
                ? Application.Current.Resources["AccentButtonStyle"] as Style
                : Application.Current.Resources["QuietButtonStyle"] as Style,
        };
        btn.Click += (_, _) =>
        {
            if (_triageFilter == key) return;
            _triageFilter = key;
            Render();
        };
        return btn;
    }

    private Border? BuildJobGroupCard(BriefJobGroup group, IReadOnlyList<HouseholdBriefTriage> triages)
    {
        var visibleRows = new List<BriefRow>();
        foreach (var row in group.Rows)
        {
            if (_triageFilter == "all" || triages.Count == 0)
            {
                visibleRows.Add(row);
                continue;
            }
            if (row is BriefSingleRow single)
            {
                var t = HouseholdViewHelpers.MatchBrief(single.Entry, triages);
                var keep = _triageFilter switch
                {
                    "flagged" => t?.Flagged == true,
                    "reviewed" => t?.IsReviewed == true,
                    "unreviewed" => t == null || !t.IsReviewed || t.Flagged,
                    _ => true,
                };
                if (keep) visibleRows.Add(row);
            }
            else if (_triageFilter != "flagged")
            {
                visibleRows.Add(row);
            }
        }
        if (visibleRows.Count == 0) return null;

        var collapsed = _collapsedJobs.Contains(group.JobName);

        var cardStack = new StackPanel();
        cardStack.Children.Add(BuildGroupHeader(group, collapsed));

        if (!collapsed)
        {
            var rowsPanel = new StackPanel();
            for (var i = 0; i < visibleRows.Count; i++)
            {
                rowsPanel.Children.Add(new Border
                {
                    Height = 1,
                    Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
                });
                rowsPanel.Children.Add(visibleRows[i] switch
                {
                    BriefDigestRow digest => BuildDigestRow(digest, triages),
                    BriefSingleRow single => BuildEntryRow(single.Entry, indented: false, triages),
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
        var store = _store;
        headerButton.Click += (_, _) =>
        {
            if (!Owns(store)) return;
            if (!_collapsedJobs.Add(group.JobName)) _collapsedJobs.Remove(group.JobName);
            store?.MarkJobRead(group.JobName);
            Render();
        };
        return headerButton;
    }

    private UIElement BuildDigestRow(BriefDigestRow digest, IReadOnlyList<HouseholdBriefTriage> triages)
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
        var store = _store;
        button.Click += (_, _) =>
        {
            if (!Owns(store)) return;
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
                container.Children.Add(BuildEntryRow(entry, indented: true, triages));
            }
        }

        return container;
    }

    private UIElement BuildEntryRow(BriefEntry entry, bool indented, IReadOnlyList<HouseholdBriefTriage> triages)
    {
        var triage = HouseholdViewHelpers.MatchBrief(entry, triages);
        var isFlagged = triage?.Flagged == true;
        var isReviewed = triage?.IsReviewed == true;
        var amber = Color.FromArgb(255, 0xFF, 0xB3, 0x47);

        // Reviewed, non-flagged briefs collapse/dim into a one-line curated verdict chip until expanded.
        if (isReviewed && !isFlagged && !_expandedReviewedEntries.Contains(entry.Id))
        {
            var verdictLabel = !string.IsNullOrWhiteSpace(triage!.Verdict) ? triage.Verdict! : "Reviewed";
            var collapsedRow = new Grid { ColumnSpacing = 8, Padding = new Thickness(indented ? 28 : 14, 8, 14, 8), Opacity = 0.68 };
            collapsedRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            collapsedRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            collapsedRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            collapsedRow.Children.Add(new FontIcon { Glyph = "\uE73E", FontSize = 11, Foreground = ThemeBrushes.Get("HQLabel3Brush"), VerticalAlignment = VerticalAlignment.Center });
            var label = new TextBlock
            {
                Text = $"Reviewed by Limen · {verdictLabel} · {ListTime.Format(entry.Timestamp)}",
                FontSize = 12,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = ThemeBrushes.Get("HQLabel2Brush"),
            };
            Grid.SetColumn(label, 1);
            collapsedRow.Children.Add(label);
            var expandBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(6, 2, 6, 2),
                Content = new TextBlock { Text = "Expand", FontSize = 11.5, Foreground = ThemeBrushes.Get("HQLabel2Brush") },
            };
            expandBtn.Click += (_, _) =>
            {
                _expandedReviewedEntries.Add(entry.Id);
                Render();
            };
            Grid.SetColumn(expandBtn, 2);
            collapsedRow.Children.Add(expandBtn);
            return collapsedRow;
        }

        var grid = new Grid
        {
            Padding = new Thickness(indented ? 28 : 14, 10, 14, 10),
            RowSpacing = 4,
            Opacity = isReviewed && !isFlagged ? 0.78 : 1.0,
        };
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var metaStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        metaStack.Children.Add(new TextBlock
        {
            Text = ListTime.Format(entry.Timestamp),
            FontSize = 11.5,
            Foreground = ThemeBrushes.Get("HQLabel3Brush"),
            VerticalAlignment = VerticalAlignment.Center,
        });
        if (isFlagged)
        {
            metaStack.Children.Add(new Border
            {
                Padding = new Thickness(6, 1, 6, 1),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(Color.FromArgb(42, amber.R, amber.G, amber.B)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(145, amber.R, amber.G, amber.B)),
                BorderThickness = new Thickness(1),
                Child = new TextBlock { Text = "Flagged", FontSize = 10.5, FontWeight = FontWeights.SemiBold, Foreground = new SolidColorBrush(amber) },
            });
        }
        if (isReviewed)
        {
            var verdictText = !string.IsNullOrWhiteSpace(triage!.Verdict) ? $"Reviewed · {triage.Verdict}" : "Reviewed";
            metaStack.Children.Add(new TextBlock
            {
                Text = verdictText,
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = ThemeBrushes.Get("HQLabel3Brush"),
            });
        }
        header.Children.Add(metaStack);

        var actions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            VerticalAlignment = VerticalAlignment.Center,
        };

        if (BriefsHub.HouseholdMounted)
        {
            var marking = _markingEntries.Contains(entry.Id);
            var canonicalId = HouseholdViewHelpers.CanonicalBriefId(entry);

            var reviewBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(6, 2, 6, 2),
                IsEnabled = !marking,
                Content = new TextBlock
                {
                    Text = isReviewed ? "Collapse" : "Mark reviewed",
                    FontSize = 11.5,
                    Foreground = ThemeBrushes.Get("HQLabel2Brush"),
                },
            };
            reviewBtn.Click += async (_, _) =>
            {
                if (isReviewed && !isFlagged)
                {
                    _expandedReviewedEntries.Remove(entry.Id);
                    Render();
                    return;
                }
                await MarkBriefFromUiAsync(entry.Id, canonicalId, verdict: "reviewed", flagged: isFlagged);
            };
            actions.Children.Add(reviewBtn);

            var flagBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(6, 2, 6, 2),
                IsEnabled = !marking,
                Content = new TextBlock
                {
                    Text = isFlagged ? "Unflag" : "Flag",
                    FontSize = 11.5,
                    Foreground = isFlagged ? new SolidColorBrush(amber) : ThemeBrushes.Get("HQLabel2Brush"),
                },
            };
            flagBtn.Click += async (_, _) =>
                await MarkBriefFromUiAsync(entry.Id, canonicalId, verdict: triage?.Verdict ?? "flagged", flagged: !isFlagged);
            actions.Children.Add(flagBtn);
        }

        if (!entry.IsFullBody && (!string.IsNullOrWhiteSpace(entry.DocumentPath) || !string.IsNullOrWhiteSpace(entry.SessionId)))
        {
            var loading = _loadingEntries.Contains(entry.Id);
            var loadBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(6, 2, 6, 2),
                IsEnabled = !loading,
                Content = new TextBlock
                {
                    Text = loading ? "Loading…" : "Load full brief",
                    FontSize = 11.5,
                    Foreground = ThemeBrushes.Get(loading ? "HQLabel3Brush" : "AccentFillColorDefaultBrush"),
                },
            };
            loadBtn.Click += async (_, _) =>
            {
                if (!_loadingEntries.Add(entry.Id)) return;
                Render();
                try
                {
                    var ok = await BriefsHub.LoadFullBodyAsync(entry);
                    if (ok) _expandedEntries.Add(entry.Id);
                }
                finally
                {
                    _loadingEntries.Remove(entry.Id);
                    if (!AppShutdown.Stopping) Render();
                }
            };
            actions.Children.Add(loadBtn);
        }

        if (!string.IsNullOrWhiteSpace(entry.SessionId) && string.IsNullOrWhiteSpace(entry.DocumentPath))
        {
            var openChatBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(6, 2, 6, 2),
                Content = new TextBlock
                {
                    Text = "Open chat ›",
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
                },
            };
            openChatBtn.Click += (_, _) =>
                Navigator.Go(new ChatDestination(entry.Profile, entry.SessionId, entry.JobName));
            actions.Children.Add(openChatBtn);
        }

        if (actions.Children.Count > 0)
        {
            Grid.SetColumn(actions, 1);
            header.Children.Add(actions);
        }
        grid.Children.Add(header);

        var hasBody = !string.IsNullOrWhiteSpace(entry.Body);
        var fullBody = hasBody ? entry.Body.Trim() : "(no output)";
        var isLong = hasBody && IsLongBody(fullBody);
        var isExpanded = _expandedEntries.Contains(entry.Id);
        var displayBody = isLong && !isExpanded ? TruncatePreview(fullBody, maxChars: 600, maxLines: 8) : fullBody;

        var body = new TextBlock
        {
            Text = displayBody,
            FontSize = 13.5,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            Foreground = ThemeBrushes.Get(hasBody ? "HQLabelBrush" : "HQLabel3Brush"),
        };
        Grid.SetRow(body, 1);
        grid.Children.Add(body);

        if (isLong)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var toggleBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(0, 2, 0, 2),
                HorizontalAlignment = HorizontalAlignment.Left,
                Content = new TextBlock
                {
                    Text = isExpanded ? "Show less" : "Show full brief",
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
                },
            };
            toggleBtn.Click += (_, _) =>
            {
                if (!_expandedEntries.Add(entry.Id)) _expandedEntries.Remove(entry.Id);
                Render();
            };
            Grid.SetRow(toggleBtn, 2);
            grid.Children.Add(toggleBtn);
        }

        if (isFlagged)
        {
            return new Border
            {
                BorderThickness = new Thickness(3, 0, 0, 0),
                BorderBrush = new SolidColorBrush(amber),
                Child = grid,
            };
        }

        return grid;
    }

    private async Task MarkBriefFromUiAsync(string entryId, string briefId, string verdict, bool flagged)
    {
        if (!_markingEntries.Add(entryId)) return;
        Render();
        try
        {
            var res = await BriefsHub.MarkBriefAsync(briefId, verdict, flagged);
            if (!_open || AppShutdown.Stopping) return;
            _triageNotice.Severity = res.Succeeded
                ? InfoBarSeverity.Success
                : res.WriteDisabled ? InfoBarSeverity.Informational : InfoBarSeverity.Warning;
            _triageNotice.Message = res.Message;
            _triageNotice.IsOpen = true;
        }
        finally
        {
            _markingEntries.Remove(entryId);
            if (_open && !AppShutdown.Stopping) Render();
        }
    }

    private static bool IsLongBody(string text)
    {
        if (text.Length > 600) return true;
        var lines = 1;
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] == '\n' && ++lines > 8) return true;
        }
        return false;
    }

    private static string TruncatePreview(string text, int maxChars, int maxLines)
    {
        var cut = Math.Min(text.Length, maxChars);
        var lines = 1;
        for (var i = 0; i < cut; i++)
        {
            if (text[i] == '\n' && ++lines > maxLines)
            {
                cut = i;
                break;
            }
        }
        var slice = text[..cut].TrimEnd();
        return slice.Length < text.Length ? slice + "…" : slice;
    }
}
