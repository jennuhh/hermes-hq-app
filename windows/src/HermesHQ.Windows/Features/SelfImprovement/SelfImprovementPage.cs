using System.Globalization;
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

namespace HermesHQ.Features.SelfImprovement;

/// Self-Improvement Review pane (F4): displays staged memory proposals (`~/.hermes/pending/memory/*.json` or
/// `/api/memory/pending`), recently observed memory/skill updates, and the needs-review triage queue with
/// explicit Approve and Discard actions.
[Microsoft.UI.Xaml.Data.Bindable]
public sealed partial class SelfImprovementPage : Page
{
    private enum SectionTab { PendingReview, RecentlyUpdated, NeedsReview }

    private readonly Grid _header;
    private readonly ProgressRing _syncRing;
    private readonly Button _refreshButton;
    private readonly InfoBar _feedbackBar;
    private readonly Button _tabPending;
    private readonly Button _tabRecent;
    private readonly Button _tabNeedsReview;
    private readonly TextBlock _tabPendingText;
    private readonly TextBlock _tabRecentText;
    private readonly TextBlock _tabNeedsReviewText;
    private readonly ScrollViewer _scroller;
    private readonly StackPanel _itemsPanel;
    private readonly StackPanel _emptyState;
    private readonly FontIcon _emptyIcon;
    private readonly TextBlock _emptyTitle;
    private readonly TextBlock _emptySubtitle;
    private readonly HashSet<string> _actingIds = new(StringComparer.Ordinal);
    private IDisposable? _veil;
    private bool _open;
    private SectionTab _tab = SectionTab.PendingReview;
    private string? _actionMessage;
    private InfoBarSeverity _actionSeverity = InfoBarSeverity.Informational;

    public SelfImprovementPage()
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

        var title = new TextBlock { Text = "Self-Improvement", VerticalAlignment = VerticalAlignment.Center };
        PageBar.Title(title, "self-improvement");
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

        _refreshButton = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Content = new FontIcon { Glyph = "\uE72C", FontSize = 14 },
        };
        AutomationProperties.SetAutomationId(_refreshButton, "self-improvement.refresh");
        AutomationProperties.SetName(_refreshButton, "Refresh self-improvement review");
        ToolTipService.SetToolTip(_refreshButton, "Refresh staged memory proposals");
        _refreshButton.Click += (_, _) => _ = SelfImprovementHub.RefreshAsync(force: true);
        Grid.SetColumn(_refreshButton, 2);
        _header.Children.Add(_refreshButton);
        root.Children.Add(_header);

        (_tabPending, _tabPendingText) = MakeTabButton("self-improvement.tab.pending", "Pending Review", () => SelectTab(SectionTab.PendingReview));
        (_tabRecent, _tabRecentText) = MakeTabButton("self-improvement.tab.recent", "Recently Updated", () => SelectTab(SectionTab.RecentlyUpdated));
        (_tabNeedsReview, _tabNeedsReviewText) = MakeTabButton("self-improvement.tab.needs-review", "Needs Review", () => SelectTab(SectionTab.NeedsReview));

        var tabBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            MaxWidth = 860,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(24, 6, 24, 6),
            Children = { _tabPending, _tabRecent, _tabNeedsReview },
        };
        Grid.SetRow(tabBar, 1);
        root.Children.Add(tabBar);

        _feedbackBar = new InfoBar
        {
            IsOpen = false,
            IsClosable = true,
            Margin = new Thickness(0, 0, 0, 8),
        };
        _feedbackBar.Closed += (_, _) => _actionMessage = null;

        _itemsPanel = new StackPanel { Spacing = 10 };

        _emptyIcon = new FontIcon
        {
            Glyph = "\uE9D9",
            FontSize = 32,
            Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
        };
        _emptyTitle = new TextBlock
        {
            FontSize = 16,
            FontWeight = FontWeights.SemiBold,
            HorizontalAlignment = HorizontalAlignment.Center,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        };
        _emptySubtitle = new TextBlock
        {
            FontSize = 13,
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Center,
            MaxWidth = 440,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        };
        _emptyState = new StackPanel
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Spacing = 8,
            Margin = new Thickness(24, 56, 24, 24),
            Children = { _emptyIcon, _emptyTitle, _emptySubtitle },
        };

        var bodyHost = new StackPanel
        {
            MaxWidth = 860,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(24, 8, 24, 28),
            Spacing = 6,
            Children = { _feedbackBar, _itemsPanel, _emptyState },
        };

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

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        _open = true;
        AppState.ClientChanged -= OnClientChanged;
        AppState.ClientChanged += OnClientChanged;
        SelfImprovementHub.Changed -= OnHubChanged;
        SelfImprovementHub.Changed += OnHubChanged;
        Render();
        _ = SelfImprovementHub.RefreshAsync(force: true);
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        _open = false;
        AppState.ClientChanged -= OnClientChanged;
        SelfImprovementHub.Changed -= OnHubChanged;
    }

    private void OnClientChanged(Hermes.Core.HermesClient? client)
    {
        PostRender();
        if (_open) _ = SelfImprovementHub.RefreshAsync(force: true);
    }

    private void OnHubChanged() => PostRender();

    private void OnLookChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (AppShutdown.Stopping) return;
            ApplyBackdrop();
            Render();
        });
    }

    private void PostRender()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_open && !AppShutdown.Stopping) Render();
        });
    }

    private void ApplyBackdrop()
    {
        Background = BackdropPainter.CreateBrush(BackdropPlace.App) ?? ThemeBrushes.Get("HQPageBrush");
    }

    private void SelectTab(SectionTab tab)
    {
        if (_tab == tab) return;
        _tab = tab;
        Render();
    }

    private void Render()
    {
        if (AppShutdown.Stopping) return;

        var proposals = SelfImprovementHub.Proposals;
        var needsReview = proposals.Where(p => p.NeedsReview).ToList();
        var recent = SelfImprovementHub.RecentUpdates;

        var loading = SelfImprovementHub.IsLoading;
        _syncRing.IsActive = loading;
        _syncRing.Visibility = loading ? Visibility.Visible : Visibility.Collapsed;

        _tabPendingText.Text = proposals.Count > 0 ? $"Pending Review ({proposals.Count})" : "Pending Review";
        _tabRecentText.Text = recent.Count > 0 ? $"Recently Updated ({recent.Count})" : "Recently Updated";
        _tabNeedsReviewText.Text = needsReview.Count > 0 ? $"Needs Review ({needsReview.Count})" : "Needs Review";

        StyleTab(_tabPending, _tabPendingText, _tab == SectionTab.PendingReview);
        StyleTab(_tabRecent, _tabRecentText, _tab == SectionTab.RecentlyUpdated);
        StyleTab(_tabNeedsReview, _tabNeedsReviewText, _tab == SectionTab.NeedsReview);

        if (!string.IsNullOrWhiteSpace(_actionMessage))
        {
            _feedbackBar.Severity = _actionSeverity;
            _feedbackBar.Message = _actionMessage;
            _feedbackBar.IsOpen = true;
        }
        else if (SelfImprovementHub.LoadSource == PendingLoadSource.Offline)
        {
            _feedbackBar.Severity = InfoBarSeverity.Warning;
            _feedbackBar.Message = SelfImprovementHub.StatusNote ?? "Gateway is offline.";
            _feedbackBar.IsOpen = true;
        }
        else if (SelfImprovementHub.LoadSource == PendingLoadSource.Error && !string.IsNullOrWhiteSpace(SelfImprovementHub.StatusNote))
        {
            _feedbackBar.Severity = InfoBarSeverity.Error;
            _feedbackBar.Message = SelfImprovementHub.StatusNote;
            _feedbackBar.IsOpen = true;
        }
        else
        {
            _feedbackBar.IsOpen = false;
        }

        _itemsPanel.Children.Clear();
        switch (_tab)
        {
            case SectionTab.PendingReview:
                RenderProposalList(proposals,
                    emptyTitle: "No pending memory proposals",
                    emptySubtitle: SelfImprovementHub.StatusNote
                        ?? "When self-improvement stages memory writes to ~/.hermes/pending/memory, they appear here for approval.");
                break;

            case SectionTab.RecentlyUpdated:
                RenderRecentList(recent);
                break;

            case SectionTab.NeedsReview:
                RenderProposalList(needsReview,
                    emptyTitle: "Nothing waiting in Needs Review",
                    emptySubtitle: "Proposals flagged for explicit human approval will appear in this queue.");
                break;
        }
    }

    private void RenderProposalList(IReadOnlyList<SelfImprovementProposal> list, string emptyTitle, string emptySubtitle)
    {
        if (list.Count == 0)
        {
            _emptyIcon.Glyph = "\uE9D9";
            _emptyTitle.Text = emptyTitle;
            _emptySubtitle.Text = emptySubtitle;
            _emptyState.Visibility = Visibility.Visible;
            return;
        }

        _emptyState.Visibility = Visibility.Collapsed;
        foreach (var p in list)
            _itemsPanel.Children.Add(BuildProposalCard(p));
    }

    private void RenderRecentList(IReadOnlyList<SelfImprovementUpdateEntry> list)
    {
        if (list.Count == 0)
        {
            _emptyIcon.Glyph = "\uE81C";
            _emptyTitle.Text = "No recent self-improvement updates";
            _emptySubtitle.Text = "Completed turns that write to memory or skills appear here, along with a direct link back to the chat.";
            _emptyState.Visibility = Visibility.Visible;
            return;
        }

        _emptyState.Visibility = Visibility.Collapsed;
        foreach (var entry in list)
            _itemsPanel.Children.Add(BuildRecentCard(entry));
    }

    private FrameworkElement BuildProposalCard(SelfImprovementProposal p)
    {
        var busy = _actingIds.Contains(p.Id);

        var title = new TextBlock
        {
            Text = p.Title,
            FontSize = 14.5,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        };

        var metaParts = new List<string> { p.Action, p.Target };
        if (p.CreatedAt is { } at)
            metaParts.Add(at.ToLocalTime().ToString("g", CultureInfo.CurrentCulture));
        if (!string.IsNullOrWhiteSpace(p.FileName))
            metaParts.Add(p.FileName);

        var meta = new TextBlock
        {
            Text = string.Join(" · ", metaParts.Where(s => !string.IsNullOrWhiteSpace(s))),
            FontSize = 12,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            TextWrapping = TextWrapping.Wrap,
        };

        var stack = new StackPanel { Spacing = 8 };
        stack.Children.Add(new StackPanel { Spacing = 2, Children = { title, meta } });

        if (!string.IsNullOrWhiteSpace(p.Reason))
        {
            stack.Children.Add(new TextBlock
            {
                Text = p.Reason,
                FontSize = 12.5,
                TextWrapping = TextWrapping.Wrap,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            });
        }

        if (!string.IsNullOrWhiteSpace(p.PreviousContent))
        {
            stack.Children.Add(MakeContentBox("Current", p.PreviousContent, subtle: true));
            stack.Children.Add(MakeContentBox("Proposed", p.Content, subtle: false));
        }
        else
        {
            stack.Children.Add(MakeContentBox(null, p.Content, subtle: false));
        }

        var approveBtn = new Button
        {
            Content = busy ? "Working…" : "Approve",
            IsEnabled = !busy,
            Style = Application.Current.Resources["AccentButtonStyle"] as Style,
        };
        AutomationProperties.SetAutomationId(approveBtn, $"self-improvement.approve.{p.Id}");
        AutomationProperties.SetName(approveBtn, $"Approve {p.Title}");
        approveBtn.Click += async (_, _) => await ActAsync(p, approve: true);

        var discardBtn = new Button
        {
            Content = "Discard",
            IsEnabled = !busy,
        };
        AutomationProperties.SetAutomationId(discardBtn, $"self-improvement.discard.{p.Id}");
        AutomationProperties.SetName(discardBtn, $"Discard {p.Title}");
        discardBtn.Click += async (_, _) => await ActAsync(p, approve: false);

        var actions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            Margin = new Thickness(0, 2, 0, 0),
            Children = { approveBtn, discardBtn },
        };
        stack.Children.Add(actions);

        return WrapCard(stack);
    }

    private FrameworkElement BuildRecentCard(SelfImprovementUpdateEntry entry)
    {
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var label = new TextBlock
        {
            Text = entry.Label,
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var stamp = new TextBlock
        {
            Text = entry.At.ToLocalTime().ToString("g", CultureInfo.CurrentCulture),
            FontSize = 12,
            Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(stamp, 1);
        head.Children.Add(label);
        head.Children.Add(stamp);

        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(head);

        if (!string.IsNullOrWhiteSpace(entry.Detail))
        {
            stack.Children.Add(new TextBlock
            {
                Text = entry.Detail,
                FontSize = 13,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            });
        }

        if (!string.IsNullOrWhiteSpace(entry.SessionId))
        {
            var openChat = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(8, 4, 8, 4),
                Content = new TextBlock
                {
                    Text = $"Open chat: {entry.SessionTitle}",
                    FontSize = 12,
                    Foreground = ThemeBrushes.Get("AccentTextFillColorPrimaryBrush"),
                },
            };
            AutomationProperties.SetName(openChat, $"Open chat {entry.SessionTitle}");
            openChat.Click += (_, _) => Navigator.Go(new ChatDestination(entry.Profile, entry.SessionId, entry.SessionTitle));
            stack.Children.Add(openChat);
        }

        return WrapCard(stack);
    }

    private async Task ActAsync(SelfImprovementProposal p, bool approve)
    {
        if (!_actingIds.Add(p.Id)) return;
        Render();
        try
        {
            var result = await SelfImprovementHub.ActOnProposalAsync(p, approve);
            _actionMessage = result.Message;
            _actionSeverity = result.Succeeded
                ? InfoBarSeverity.Success
                : result.EndpointUnavailable
                    ? InfoBarSeverity.Informational
                    : InfoBarSeverity.Error;
        }
        finally
        {
            _actingIds.Remove(p.Id);
            if (_open) Render();
        }
    }

    private static FrameworkElement MakeContentBox(string? heading, string text, bool subtle)
    {
        var stack = new StackPanel { Spacing = 4 };
        if (!string.IsNullOrWhiteSpace(heading))
        {
            stack.Children.Add(new TextBlock
            {
                Text = heading,
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeBrushes.Get("TextFillColorTertiaryBrush"),
            });
        }
        stack.Children.Add(new TextBlock
        {
            Text = text,
            FontSize = 12.5,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            Foreground = ThemeBrushes.Get(subtle ? "TextFillColorSecondaryBrush" : "TextFillColorPrimaryBrush"),
        });

        return new Border
        {
            Padding = new Thickness(12, 10, 12, 10),
            CornerRadius = new CornerRadius(8),
            Background = ThemeBrushes.Get(subtle ? "SubtleFillColorTertiaryBrush" : "LayerFillColorDefaultBrush"),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
            BorderThickness = new Thickness(1),
            Child = stack,
        };
    }

    private static Border WrapCard(UIElement child) => new()
    {
        Padding = new Thickness(16, 14, 16, 14),
        CornerRadius = new CornerRadius(12),
        BorderThickness = new Thickness(1),
        Background = ThemeBrushes.Get("HQSoftCardBrush"),
        BorderBrush = ThemeBrushes.Get("HQSoftCardStrokeBrush"),
        Child = child,
    };

    private static (Button Button, TextBlock Label) MakeTabButton(string automationId, string text, Action onClick)
    {
        var label = new TextBlock { Text = text, FontSize = 12.5 };
        var btn = new Button
        {
            Content = label,
            Padding = new Thickness(12, 6, 12, 6),
            CornerRadius = new CornerRadius(8),
            BorderThickness = new Thickness(1),
        };
        AutomationProperties.SetAutomationId(btn, automationId);
        AutomationProperties.SetName(btn, text);
        btn.Click += (_, _) => onClick();
        return (btn, label);
    }

    private static void StyleTab(Button btn, TextBlock label, bool active)
    {
        btn.Background = active
            ? ThemeBrushes.Get("SubtleFillColorSecondaryBrush")
            : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        btn.BorderBrush = active
            ? ThemeBrushes.Get("CardStrokeColorDefaultBrush")
            : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        label.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
        label.Foreground = ThemeBrushes.Get(active ? "TextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush");
    }
}
