using Hermes.Core;
using Hermes.Core.Briefs;
using Hermes.Core.Model;
using HermesHQ.Features.Notifications;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace HermesHQ.Features.Briefs;

/// Briefs surface: routes non-whitelisted scheduled cron output out of Bot Chat into a dedicated
/// Briefs sidebar destination, and provides the Presence Mode toggle + collapsed system-turns divider.
public static class BriefsFeature
{
    private static bool _registered;

    public static void Register()
    {
        if (_registered) return;
        _registered = true;

        PresenceMode.Store = FilePreferences.Shared;
        MainChatDeclutter.Store = FilePreferences.Shared;
        SinceYouWereHere.Store = FilePreferences.Shared;
        Places.Register("briefs", typeof(BriefsPage));

        var place = Places.Get("briefs");
        place.Badge = MakeSidebarBadge;
        place.BadgeAccessibility = () =>
        {
            var unread = BriefsHub.Current?.TotalUnreadCount ?? 0;
            return unread > 0 ? $"{unread} unread" : null;
        };

        ChatExtensions.PartRenderers[typeof(SystemTurnsDividerPart)] = RenderPresenceDivider;
        ChatExtensions.PartRenderers[typeof(ArchiveDividerPart)] = RenderArchiveDivider;
        ChatExtensions.PartRenderers[typeof(FoldedRunPart)] = RenderFoldedRunChip;
        ChatExtensions.OnOpen.Add(AttachPresenceMenu);
        ChatExtensions.OnOpen.Add(AttachSinceAwayBanner);

        AppState.ClientChanged += BriefsHub.Use;
        if (AppState.Client is { } client) BriefsHub.Use(client);
    }

    /// Sign Out / Remove Gateway: drop the hub and delete cached briefs for this account.
    public static void SignedOut(string accountKey)
    {
        BriefsHub.Drop();
        var path = BriefsHub.CachePath(accountKey);
        try { if (File.Exists(path)) File.Delete(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static FrameworkElement? MakeSidebarBadge(bool rail)
    {
        var unread = BriefsHub.Current?.TotalUnreadCount ?? 0;
        if (unread <= 0) return null;

        if (rail)
        {
            return new Ellipse
            {
                Width = 8,
                Height = 8,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, -2, -3, 0),
                Fill = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
                IsHitTestVisible = false,
            };
        }

        return new Border
        {
            Background = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
            CornerRadius = new CornerRadius(9),
            Padding = new Thickness(6, 1, 6, 1),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock
            {
                Text = unread > 99 ? "99+" : unread.ToString(),
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeBrushes.Get("TextOnAccentFillColorPrimaryBrush"),
            },
        };
    }

    private static void AttachPresenceMenu(ChatContext ctx)
    {
        var ui = ctx.Page.DispatcherQueue;
        var scope = $"{ctx.Session.Profile}|{ctx.Session.StoredId}";
        var toggle = new ToggleMenuFlyoutItem
        {
            Text = "Presence Mode",
            IsChecked = PresenceMode.IsEnabled,
            Icon = new FontIcon { Glyph = "\uE708" },
        };
        AutomationProperties.SetAutomationId(toggle, "chat.more.presence-mode");
        toggle.Click += (_, _) => PresenceMode.IsEnabled = toggle.IsChecked;

        var atDeskToggle = new ToggleMenuFlyoutItem
        {
            Text = "At Desk",
            IsChecked = NotificationsFeature.AtDesk,
            Icon = new FontIcon { Glyph = "\uE7F4" },
        };
        AutomationProperties.SetAutomationId(atDeskToggle, "chat.more.at-desk");
        atDeskToggle.Click += (_, _) => NotificationsFeature.SetAtDesk(atDeskToggle.IsChecked);

        var clearTidy = new MenuFlyoutItem
        {
            Text = "Clear Tidy Divider",
            Icon = new FontIcon { Glyph = "\uE74D" },
            IsEnabled = MainChatDeclutter.GetTidyMark(scope) != null,
        };
        AutomationProperties.SetAutomationId(clearTidy, "chat.more.clear-tidy");
        clearTidy.Click += (_, _) => MainChatDeclutter.ClearTidyMark(scope);

        if (ctx.MoreMenu.Items.Count > 0)
            ctx.MoreMenu.Items.Add(new MenuFlyoutSeparator());
        ctx.MoreMenu.Items.Add(toggle);
        ctx.MoreMenu.Items.Add(atDeskToggle);
        ctx.MoreMenu.Items.Add(clearTidy);

        var closed = false;
        void Sync()
        {
            if (closed || AppShutdown.Stopping) return;
            ui.TryEnqueue(() =>
            {
                if (!closed && !AppShutdown.Stopping)
                {
                    toggle.IsChecked = PresenceMode.IsEnabled;
                    atDeskToggle.IsChecked = NotificationsFeature.AtDesk;
                    clearTidy.IsEnabled = MainChatDeclutter.GetTidyMark(scope) != null;
                }
            });
        }
        PresenceMode.Changed += Sync;
        NotificationsFeature.AtDeskChanged += Sync;
        MainChatDeclutter.Changed += Sync;
        ctx.Closed += () =>
        {
            closed = true;
            PresenceMode.Changed -= Sync;
            NotificationsFeature.AtDeskChanged -= Sync;
            MainChatDeclutter.Changed -= Sync;
        };
    }

    private static void AttachSinceAwayBanner(ChatContext ctx)
    {
        if (!ctx.IsBotChat || ctx.TopBanner is not { } host) return;
        var ui = ctx.Page.DispatcherQueue;
        var scope = $"{ctx.Session.Profile}|{ctx.Session.StoredId}";
        var initialLastSeen = SinceYouWereHere.GetLastSeen(scope);
        BriefsStore? subscribedStore = null;
        Border? currentCard = null;
        var closed = false;

        void RemoveOwnCard()
        {
            if (currentCard != null)
            {
                host.Children.Remove(currentCard);
                currentCard = null;
            }
        }

        void RenderBanner()
        {
            if (closed || AppShutdown.Stopping) return;
            RemoveOwnCard();
            var s = subscribedStore ?? BriefsHub.Current;
            if (s == null) return;
            var entries = s.Groups().SelectMany(g => g.Entries).ToList();
            var summary = SinceYouWereHere.Build(
                entries,
                initialLastSeen,
                SinceYouWereHere.GetDismissedAt(scope),
                DateTimeOffset.UtcNow,
                profile: ctx.Session.Profile);
            if (summary == null) return;

            var grid = new Grid { ColumnSpacing = 8 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var openBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(8, 4, 8, 4),
                CornerRadius = new CornerRadius(10),
            };
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var icon = new FontIcon
            {
                Glyph = "\uE823",
                FontSize = 12,
                Foreground = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
                VerticalAlignment = VerticalAlignment.Center,
            };
            var lineText = new TextBlock
            {
                Text = summary.Line,
                FontSize = 12,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxLines = 1,
                Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
                VerticalAlignment = VerticalAlignment.Center,
            };
            var openLabel = new TextBlock
            {
                Text = "Open Briefs ›",
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeBrushes.Get("AccentFillColorDefaultBrush"),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(icon, 0);
            Grid.SetColumn(lineText, 1);
            Grid.SetColumn(openLabel, 2);
            row.Children.Add(icon);
            row.Children.Add(lineText);
            row.Children.Add(openLabel);
            openBtn.Content = row;
            openBtn.Click += (_, _) =>
            {
                SinceYouWereHere.Dismiss(scope, summary.LatestTimestamp);
                Navigator.Go(new PlaceDestination("briefs"));
            };

            var dismissBtn = new Button
            {
                Style = Application.Current.Resources["QuietButtonStyle"] as Style,
                Padding = new Thickness(6, 4, 6, 4),
                CornerRadius = new CornerRadius(10),
                Content = new FontIcon
                {
                    Glyph = "\uE711",
                    FontSize = 10,
                    Foreground = ThemeBrushes.Get("HQLabel2Brush"),
                },
            };
            AutomationProperties.SetName(dismissBtn, "Dismiss since you were here summary");
            dismissBtn.Click += (_, _) => SinceYouWereHere.Dismiss(scope, summary.LatestTimestamp);

            Grid.SetColumn(openBtn, 0);
            Grid.SetColumn(dismissBtn, 1);
            grid.Children.Add(openBtn);
            grid.Children.Add(dismissBtn);

            var card = new Border
            {
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(6, 4, 6, 4),
                Background = ThemeBrushes.Get("HQSoftCardBrush"),
                BorderBrush = ThemeBrushes.Get("HQSoftCardStrokeBrush"),
                BorderThickness = new Thickness(1),
                Child = grid,
            };
            AutomationProperties.SetAutomationId(card, "chat.since-you-were-here");
            currentCard = card;
            host.Children.Add(card);
        }

        void Refresh()
        {
            if (closed || AppShutdown.Stopping) return;
            if (ui.HasThreadAccess) RenderBanner();
            else ui.TryEnqueue(RenderBanner);
        }

        void AttachStore(BriefsStore? next)
        {
            if (ReferenceEquals(subscribedStore, next)) return;
            if (subscribedStore != null) subscribedStore.Changed -= Refresh;
            subscribedStore = next;
            if (subscribedStore != null) subscribedStore.Changed += Refresh;
        }

        void OnHubChanged(BriefsStore? next)
        {
            if (closed || AppShutdown.Stopping) return;
            AttachStore(next);
            Refresh();
        }

        AttachStore(BriefsHub.Current);
        BriefsHub.CurrentChanged += OnHubChanged;
        SinceYouWereHere.Changed += Refresh;
        Refresh();

        ctx.Closed += () =>
        {
            closed = true;
            BriefsHub.CurrentChanged -= OnHubChanged;
            AttachStore(null);
            SinceYouWereHere.Changed -= Refresh;
            RemoveOwnCard();
            SinceYouWereHere.RecordSeen(scope, DateTimeOffset.UtcNow);
        };
    }

    private static UIElement RenderPresenceDivider(ChatPart part, ChatMessage message)
    {
        var divider = (SystemTurnsDividerPart)part;
        var grid = new Grid
        {
            MaxWidth = Hermes.Core.Settings.ChatVisualTokens.Column,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(16, 10, 16, 10),
            ColumnSpacing = 10,
        };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var leftLine = new Border
        {
            Height = 1,
            VerticalAlignment = VerticalAlignment.Center,
            Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
        };
        var rightLine = new Border
        {
            Height = 1,
            VerticalAlignment = VerticalAlignment.Center,
            Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
        };

        var button = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Padding = new Thickness(10, 4, 10, 4),
            CornerRadius = new CornerRadius(12),
            Content = new TextBlock
            {
                Text = divider.Label,
                FontSize = 12,
                Foreground = ThemeBrushes.Get("HQLabel2Brush"),
            },
        };
        AutomationProperties.SetAutomationId(button, "chat.presence.divider");
        AutomationProperties.SetName(button, divider.Label);
        button.Click += (_, _) => PresenceMode.RequestToggleDivider(divider.Scope);

        Grid.SetColumn(leftLine, 0);
        Grid.SetColumn(button, 1);
        Grid.SetColumn(rightLine, 2);
        grid.Children.Add(leftLine);
        grid.Children.Add(button);
        grid.Children.Add(rightLine);
        return grid;
    }

    private static UIElement RenderArchiveDivider(ChatPart part, ChatMessage message)
    {
        var archive = (ArchiveDividerPart)part;
        var grid = new Grid
        {
            MaxWidth = Hermes.Core.Settings.ChatVisualTokens.Column,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(16, 10, 16, 10),
            ColumnSpacing = 10,
        };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var leftLine = new Border
        {
            Height = 1,
            VerticalAlignment = VerticalAlignment.Center,
            Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
        };
        var rightLine = new Border
        {
            Height = 1,
            VerticalAlignment = VerticalAlignment.Center,
            Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
        };

        var pill = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        var toggle = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Padding = new Thickness(10, 4, 10, 4),
            CornerRadius = new CornerRadius(12),
            Content = new TextBlock
            {
                Text = archive.Label,
                FontSize = 12,
                Foreground = ThemeBrushes.Get("HQLabel2Brush"),
            },
        };
        AutomationProperties.SetAutomationId(toggle, "chat.archive.divider");
        AutomationProperties.SetName(toggle, archive.Label);
        toggle.Click += (_, _) => MainChatDeclutter.RequestToggleArchive(archive.Scope);

        var clear = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Padding = new Thickness(6, 4, 6, 4),
            CornerRadius = new CornerRadius(10),
            Content = new FontIcon
            {
                Glyph = "\uE711",
                FontSize = 10,
                Foreground = ThemeBrushes.Get("HQLabel2Brush"),
            },
        };
        clear.Click += (_, _) => MainChatDeclutter.ClearTidyMark(archive.Scope);
        ToolTipService.SetToolTip(clear, "Clear tidy divider");
        AutomationProperties.SetName(clear, "Clear tidy divider");

        pill.Children.Add(toggle);
        pill.Children.Add(clear);

        Grid.SetColumn(leftLine, 0);
        Grid.SetColumn(pill, 1);
        Grid.SetColumn(rightLine, 2);
        grid.Children.Add(leftLine);
        grid.Children.Add(pill);
        grid.Children.Add(rightLine);
        return grid;
    }

    private static UIElement RenderFoldedRunChip(ChatPart part, ChatMessage message)
    {
        var chip = (FoldedRunPart)part;
        var button = new Button
        {
            Style = Application.Current.Resources["QuietButtonStyle"] as Style,
            Padding = new Thickness(10, 3, 10, 3),
            CornerRadius = new CornerRadius(12),
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(16, 4, 16, 4),
            Content = new TextBlock
            {
                Text = chip.Label,
                FontSize = 12,
                Foreground = ThemeBrushes.Get("HQLabel2Brush"),
            },
        };
        AutomationProperties.SetAutomationId(button, $"chat.fold.{chip.RunKey}");
        AutomationProperties.SetName(button, chip.Label);
        button.Click += (_, _) => MainChatDeclutter.RequestToggleFoldRun(chip.Scope, chip.RunKey);
        return button;
    }
}

/// Shared per-account hub owning `BriefsStore` across page navigations and chats.
public static class BriefsHub
{
    private static readonly object Gate = new();
    private static HermesClient? _client;
    private static BriefsStore? _store;
    private static DispatcherQueue? _ui;

    public static event Action<BriefsStore?>? CurrentChanged;

    public static string CachePath(string accountKey)
    {
        var safe = string.Concat(accountKey.Select(c => char.IsLetterOrDigit(c) ? c : '_'));
        return System.IO.Path.Combine(AppPaths.Root, "briefs", $"{safe}.json");
    }

    public static BriefsStore? Current => For(AppState.Client);

    public static BriefsStore? For(HermesClient? client)
    {
        if (client == null) return null;
        BriefsStore? created = null;
        lock (Gate)
        {
            if (_client == client && _store != null) return _store;
            DropLocked();
            _ui ??= DispatcherQueue.GetForCurrentThread();
            _client = client;
            _store = new BriefsStore(CachePath(client.AccountId));
            _store.Changed += OnStoreChanged;
            created = _store;
        }
        CurrentChanged?.Invoke(created);
        return created;
    }

    public static void Use(HermesClient? client)
    {
        if (client == null) Drop();
        else For(client);
        OnStoreChanged();
    }

    public static void Drop()
    {
        var hadStore = false;
        lock (Gate)
        {
            hadStore = _store != null;
            DropLocked();
        }
        if (hadStore) CurrentChanged?.Invoke(null);
    }

    private static void DropLocked()
    {
        if (_store != null) _store.Changed -= OnStoreChanged;
        _store = null;
        _client = null;
    }

    private static void OnStoreChanged()
    {
        if (AppShutdown.Stopping) return;
        var ui = _ui ?? DispatcherQueue.GetForCurrentThread();
        if (ui == null || ui.HasThreadAccess) Places.InvalidateBadges();
        else ui.TryEnqueue(() => { if (!AppShutdown.Stopping) Places.InvalidateBadges(); });
    }
}
