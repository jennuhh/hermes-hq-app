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
        Places.Register("briefs", typeof(BriefsPage));

        var place = Places.Get("briefs");
        place.Badge = MakeSidebarBadge;
        place.BadgeAccessibility = () =>
        {
            var unread = BriefsHub.Current?.TotalUnreadCount ?? 0;
            return unread > 0 ? $"{unread} unread" : null;
        };

        ChatExtensions.PartRenderers[typeof(SystemTurnsDividerPart)] = RenderPresenceDivider;
        ChatExtensions.OnOpen.Add(AttachPresenceMenu);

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

        if (ctx.MoreMenu.Items.Count > 0)
            ctx.MoreMenu.Items.Add(new MenuFlyoutSeparator());
        ctx.MoreMenu.Items.Add(toggle);
        ctx.MoreMenu.Items.Add(atDeskToggle);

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
                }
            });
        }
        PresenceMode.Changed += Sync;
        NotificationsFeature.AtDeskChanged += Sync;
        ctx.Closed += () =>
        {
            closed = true;
            PresenceMode.Changed -= Sync;
            NotificationsFeature.AtDeskChanged -= Sync;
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
}

/// Shared per-account hub owning `BriefsStore` across page navigations and chats.
public static class BriefsHub
{
    private static readonly object Gate = new();
    private static HermesClient? _client;
    private static BriefsStore? _store;
    private static DispatcherQueue? _ui;

    public static string CachePath(string accountKey)
    {
        var safe = string.Concat(accountKey.Select(c => char.IsLetterOrDigit(c) ? c : '_'));
        return System.IO.Path.Combine(AppPaths.Root, "briefs", $"{safe}.json");
    }

    public static BriefsStore? Current => For(AppState.Client);

    public static BriefsStore? For(HermesClient? client)
    {
        if (client == null) return null;
        lock (Gate)
        {
            if (_client == client && _store != null) return _store;
            DropLocked();
            _ui ??= DispatcherQueue.GetForCurrentThread();
            _client = client;
            _store = new BriefsStore(CachePath(client.AccountId));
            _store.Changed += OnStoreChanged;
            return _store;
        }
    }

    public static void Use(HermesClient? client)
    {
        if (client == null) Drop();
        else For(client);
        OnStoreChanged();
    }

    public static void Drop()
    {
        lock (Gate) DropLocked();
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
