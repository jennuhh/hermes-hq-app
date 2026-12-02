using Hermes.Core.Jobs;
using HermesHQ.Services;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace HermesHQ.Features.Jobs;

/// [v0.23.6] Cron Inbox (`inbox.list` / `inbox.read`): view scheduled job deliveries, toggle read/unread,
/// and open any finished run to continue in place (or inspect a still-running run view-only until it finishes).
internal sealed class CronInboxView : Grid
{
    private readonly DispatcherQueue _ui = DispatcherQueue.GetForCurrentThread();
    private readonly CronInboxStore _store;
    private readonly Func<string?> _profile;
    private readonly Action<CronInboxItem> _onOpen;
    private readonly StackPanel _list = new() { Spacing = 4, Padding = new Thickness(16, 4, 16, 20) };
    private readonly Button _allBtn, _unreadBtn;
    private bool _unreadOnly;

    public CronInboxView(CronInboxStore store, Func<string?> profile, Action<CronInboxItem> onOpen)
    {
        _store = store;
        _profile = profile;
        _onOpen = onOpen;

        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var header = new Grid { Padding = new Thickness(16, 12, 16, 8), ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var title = JobsUi.Text("Inbox", 18, bold: true, wrap: false);
        title.VerticalAlignment = VerticalAlignment.Center;
        header.Children.Add(title);

        var filterPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        _allBtn = new Button { Content = "All", Padding = new Thickness(10, 4, 10, 4), CornerRadius = new CornerRadius(6) };
        _unreadBtn = new Button { Content = "Unread", Padding = new Thickness(10, 4, 10, 4), CornerRadius = new CornerRadius(6) };
        AutomationProperties.SetAutomationId(_allBtn, "cron-inbox.filter.all");
        AutomationProperties.SetAutomationId(_unreadBtn, "cron-inbox.filter.unread");
        _allBtn.Click += (_, _) => { _unreadOnly = false; Render(); };
        _unreadBtn.Click += (_, _) => { _unreadOnly = true; Render(); };
        filterPanel.Children.Add(_allBtn);
        filterPanel.Children.Add(_unreadBtn);
        Grid.SetColumn(filterPanel, 1);
        header.Children.Add(filterPanel);

        var refresh = JobsUi.Quiet(JobsUi.Glyph("\uE72C", 14), "Refresh Inbox", (_, _) => _ = _store.RefreshAsync(_profile()));
        AutomationProperties.SetAutomationId(refresh, "cron-inbox.refresh");
        Grid.SetColumn(refresh, 2);
        header.Children.Add(refresh);

        Children.Add(header);

        var scroll = new ScrollViewer { Content = _list };
        Grid.SetRow(scroll, 1);
        Children.Add(scroll);
        AutomationProperties.SetAutomationId(this, "cron-inbox.view");

        Loaded += (_, _) =>
        {
            _store.Changed -= OnStoreChanged;
            _store.Changed += OnStoreChanged;
            Render();
            _ = _store.RefreshAsync(_profile());
        };
        Unloaded += (_, _) => _store.Changed -= OnStoreChanged;
    }

    private void OnStoreChanged()
    {
        if (AppShutdown.Stopping) return;
        _ui.TryEnqueue(() =>
        {
            if (!AppShutdown.Stopping && IsLoaded) Render();
        });
    }

    public void Render()
    {
        _unreadBtn.Content = _store.UnreadCount > 0 ? $"Unread ({_store.UnreadCount})" : "Unread";
        var activeBg = JobsUi.Brush("SubtleFillColorSecondaryBrush");
        var clearBg = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        _allBtn.Background = _unreadOnly ? clearBg : activeBg;
        _unreadBtn.Background = _unreadOnly ? activeBg : clearBg;

        _list.Children.Clear();
        var visible = _unreadOnly ? _store.Items.Where(i => i.Unread).ToList() : _store.Items.ToList();

        if (_store.LoadError is { } err && _store.Items.Count == 0)
        {
            var errBox = new StackPanel { Spacing = 4, Margin = new Thickness(0, 16, 0, 0) };
            errBox.Children.Add(JobsUi.Text("Couldn’t Load Inbox", 15, bold: true));
            errBox.Children.Add(JobsUi.Text(err, 13, JobsUi.Secondary));
            _list.Children.Add(JobsUi.Card(errBox));
            return;
        }

        if (visible.Count == 0)
        {
            var empty = new StackPanel { Spacing = 4, Margin = new Thickness(0, 16, 0, 0) };
            empty.Children.Add(JobsUi.Text(_unreadOnly ? "All Caught Up" : "No Inbox Deliveries Yet", 15, bold: true));
            empty.Children.Add(JobsUi.Text(
                _unreadOnly
                    ? "You have no unread scheduled job deliveries."
                    : "Scheduled jobs delivering to Inbox will appear here.",
                13, JobsUi.Secondary));
            _list.Children.Add(JobsUi.Card(empty));
            return;
        }

        foreach (var item in visible)
        {
            _list.Children.Add(BuildRow(item));
        }
    }

    private Button BuildRow(CronInboxItem item)
    {
        var grid = new Grid { ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var dot = new Ellipse
        {
            Width = 8,
            Height = 8,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 6, 0, 0),
            Fill = item.Unread ? JobsUi.Accent : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        grid.Children.Add(dot);

        var body = new StackPanel { Spacing = 3 };
        var top = new Grid { ColumnSpacing = 6 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var name = JobsUi.Text(item.JobName, 14, bold: item.Unread, wrap: false);
        top.Children.Add(name);

        if (item.Running)
        {
            var badge = new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(8, 1, 8, 2),
                Background = JobsUi.Brush("SubtleFillColorSecondaryBrush"),
                Child = JobsUi.Text("Running", 11, JobsUi.Accent, bold: true, wrap: false),
            };
            Grid.SetColumn(badge, 1);
            top.Children.Add(badge);
        }

        if (item.DeliveredAt > 0)
        {
            var age = FormatAge(item.DeliveredDate, DateTimeOffset.Now);
            var time = JobsUi.Text(age, 12, JobsUi.Secondary, wrap: false);
            Grid.SetColumn(time, 2);
            top.Children.Add(time);
        }

        body.Children.Add(top);
        if (item.Preview.Length > 0)
        {
            body.Children.Add(JobsUi.Text(item.Preview, 12, JobsUi.Secondary, maxLines: 2));
        }

        Grid.SetColumn(body, 1);
        grid.Children.Add(body);

        var btn = new Button
        {
            Content = grid,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(12, 10, 12, 10),
            CornerRadius = new CornerRadius(8),
            BorderThickness = new Thickness(1),
            BorderBrush = JobsUi.Brush("HQSoftCardStrokeBrush"),
            Background = JobsUi.Brush("HQSoftCardBrush"),
        };
        AutomationProperties.SetAutomationId(btn, "cron-inbox.row." + item.SessionId);
        AutomationProperties.SetName(btn, item.JobName + (item.Unread ? ", unread" : "") + (item.Running ? ", running" : ""));

        btn.Click += (_, _) =>
        {
            if (item.Unread) _ = _store.SetReadAsync(item.SessionId, read: true, profile: item.Profile);
            _onOpen(item);
        };

        var flyout = new MenuFlyout();
        var toggle = new MenuFlyoutItem { Text = item.Unread ? "Mark Read" : "Mark Unread" };
        toggle.Click += (_, _) => _ = _store.SetReadAsync(item.SessionId, read: item.Unread, profile: item.Profile);
        flyout.Items.Add(toggle);
        btn.ContextFlyout = flyout;
        return btn;
    }

    private static string FormatAge(DateTimeOffset when, DateTimeOffset now)
    {
        var delta = now - when;
        if (delta.TotalSeconds < 60) return "just now";
        if (delta.TotalMinutes < 60) return $"{(int)delta.TotalMinutes}m ago";
        if (delta.TotalHours < 24) return $"{(int)delta.TotalHours}h ago";
        if (delta.TotalDays < 7) return $"{(int)delta.TotalDays}d ago";
        return when.ToLocalTime().ToString("MMM d");
    }
}
