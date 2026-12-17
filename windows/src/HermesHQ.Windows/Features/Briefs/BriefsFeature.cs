using Hermes.Core;
using Hermes.Core.Briefs;
using Hermes.Core.Model;
using Hermes.Core.SelfImprovement;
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
        BriefsHub.Drop(accountKey);
        MainChatDeclutter.Forget(FilePreferences.Shared, accountKey);
        // The old cache replaced punctuation with underscores. Different accounts could resolve
        // to that same file, so do not import it into an account or leave it behind on sign-out.
        var legacy = string.Concat(accountKey.Select(c => char.IsLetterOrDigit(c) ? c : '_'));
        foreach (var path in new[] { BriefsHub.CachePath(accountKey), System.IO.Path.Combine(AppPaths.Root, "briefs", $"{legacy}.json") })
        {
            try { File.Delete(path); File.Delete(path + ".tmp"); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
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
        if (BriefsHub.DeclutterFor(ctx.Session.Client) is not { } prefs) return;
        string Scope() => prefs.Scope(ctx.Session.Profile, ctx.Session.StoredId);
        var closed = false;
        bool Active() => !closed && !AppShutdown.Stopping && ReferenceEquals(ctx.Session.Client, AppState.Client);
        var toggle = new ToggleMenuFlyoutItem
        {
            Text = "Presence Mode",
            IsChecked = PresenceMode.IsEnabled,
            Icon = new FontIcon { Glyph = "\uE708" },
        };
        AutomationProperties.SetAutomationId(toggle, "chat.more.presence-mode");
        toggle.Click += (_, _) => { if (Active()) PresenceMode.IsEnabled = toggle.IsChecked; };

        var atDeskToggle = new ToggleMenuFlyoutItem
        {
            Text = "At Desk",
            IsChecked = NotificationsFeature.AtDesk,
            Icon = new FontIcon { Glyph = "\uE7F4" },
        };
        AutomationProperties.SetAutomationId(atDeskToggle, "chat.more.at-desk");
        atDeskToggle.Click += (_, _) => { if (Active()) NotificationsFeature.SetAtDesk(atDeskToggle.IsChecked); };

        var clearTidy = new MenuFlyoutItem
        {
            Text = "Clear Tidy Divider",
            Icon = new FontIcon { Glyph = "\uE74D" },
            IsEnabled = prefs.Get(Scope()).Tidy != null,
        };
        AutomationProperties.SetAutomationId(clearTidy, "chat.more.clear-tidy");
        clearTidy.Click += (_, _) => { if (Active()) prefs.SetTidyMark(Scope(), null); };

        if (ctx.MoreMenu.Items.Count > 0)
            ctx.MoreMenu.Items.Add(new MenuFlyoutSeparator());
        ctx.MoreMenu.Items.Add(toggle);
        ctx.MoreMenu.Items.Add(atDeskToggle);
        ctx.MoreMenu.Items.Add(clearTidy);

        void SyncTidy(string scope) { if (scope == Scope()) Sync(); }
        void SessionResolved(string from, string to) => Sync();
        void Sync()
        {
            if (!Active()) return;
            ui.TryEnqueue(() =>
            {
                if (Active())
                {
                    toggle.IsChecked = PresenceMode.IsEnabled;
                    atDeskToggle.IsChecked = NotificationsFeature.AtDesk;
                    clearTidy.IsEnabled = prefs.Get(Scope()).Tidy != null;
                }
            });
        }
        PresenceMode.Changed += Sync;
        NotificationsFeature.AtDeskChanged += Sync;
        MainChatDeclutter.TidyChanged += SyncTidy;
        ctx.Session.StoredIdResolved += SessionResolved;
        ctx.Closed += () =>
        {
            closed = true;
            PresenceMode.Changed -= Sync;
            NotificationsFeature.AtDeskChanged -= Sync;
            MainChatDeclutter.TidyChanged -= SyncTidy;
            ctx.Session.StoredIdResolved -= SessionResolved;
        };
    }

    private static void AttachSinceAwayBanner(ChatContext ctx)
    {
        if (!ctx.IsBotChat || ctx.TopBanner is not { } host) return;
        var ui = ctx.Page.DispatcherQueue;
        var session = ctx.Session;
        if (BriefsHub.DeclutterFor(session.Client) is not { } prefs ||
            BriefsHub.For(session.Client) is not { } store) return;
        Border? currentCard = null;
        var closed = false;
        bool Active() => !closed && !AppShutdown.Stopping && ReferenceEquals(session.Client, AppState.Client);

        void RemoveOwnCard()
        {
            if (currentCard != null)
            {
                host.Children.Remove(currentCard);
                currentCard = null;
                if (host.Children.Count == 0) host.Visibility = Visibility.Collapsed;
            }
        }

        void RenderBanner()
        {
            if (closed || AppShutdown.Stopping) return;
            RemoveOwnCard();
            if (!Active()) return;
            var sessionId = session.StoredId;
            var scope = prefs.Scope(session.Profile, sessionId);
            var state = prefs.Get(scope);
            var summary = SinceYouWereHere.Build(
                store.Groups().SelectMany(g => g.Entries).ToList(),
                state.LastSeen, state.DismissedThrough, DateTimeOffset.UtcNow,
                session.Profile, sessionId);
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
                if (!Active() || session.StoredId != sessionId) return;
                prefs.Dismiss(scope, summary.LatestTimestamp);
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
            dismissBtn.Click += (_, _) =>
            {
                if (Active() && session.StoredId == sessionId) prefs.Dismiss(scope, summary.LatestTimestamp);
            };

            Grid.SetColumn(openBtn, 0);
            Grid.SetColumn(dismissBtn, 1);
            grid.Children.Add(openBtn);
            grid.Children.Add(dismissBtn);

            var liquid = LiquidGlass.IsActive;
            var dark = HermesHQ.Features.Settings.ThemeService.Dark;
            var card = new Border
            {
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(6, 4, 6, 4),
                Background = liquid ? LiquidGlass.BackdropBrush(LiquidGlassKind.Pill, dark) : ThemeBrushes.Get("HQSoftCardBrush"),
                BorderBrush = liquid ? LiquidGlass.PrismaticRimBrush(dark, accent: true) : ThemeBrushes.Get("HQSoftCardStrokeBrush"),
                BorderThickness = new Thickness(liquid ? 1.25 : 1),
                Shadow = liquid ? new ThemeShadow() : null,
                Translation = liquid ? new System.Numerics.Vector3(0, 0, 14) : default,
                Child = grid,
            };
            AutomationProperties.SetAutomationId(card, "chat.since-you-were-here");
            host.Visibility = Visibility.Visible;
            currentCard = card;
            host.Children.Add(card);
        }

        void Refresh()
        {
            if (closed || AppShutdown.Stopping) return;
            if (ui.HasThreadAccess) RenderBanner();
            else ui.TryEnqueue(RenderBanner);
        }

        // The chat owns only the store it opened with. Switching clients removes its banner,
        // never reattaches the old page to the next account, and invalidates queued callbacks.
        void SessionResolved(string from, string to) => Refresh();
        void ClientChanged(HermesClient? _) => Refresh();
        store.Changed += Refresh;
        prefs.Dismissed += Refresh;
        session.StoredIdResolved += SessionResolved;
        AppState.ClientChanged += ClientChanged;
        Refresh();

        ctx.Closed += () =>
        {
            closed = true;
            store.Changed -= Refresh;
            prefs.Dismissed -= Refresh;
            session.StoredIdResolved -= SessionResolved;
            AppState.ClientChanged -= ClientChanged;
            RemoveOwnCard();
            if (ReferenceEquals(session.Client, AppState.Client))
                prefs.RecordSeen(prefs.Scope(session.Profile, session.StoredId), DateTimeOffset.UtcNow);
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
        var client = AppState.Client;
        clear.Click += (_, _) =>
        {
            if (ReferenceEquals(client, AppState.Client)) MainChatDeclutter.RequestClearArchive(archive.Scope);
        };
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
    private static readonly TimeSpan RefreshCooldown = TimeSpan.FromSeconds(30);
    private static HermesClient? _client;
    private static BriefsStore? _store;
    private static BriefsGatewaySync? _sync;
    private static Task? _inFlightSync;
    private static DateTimeOffset _lastRefreshStarted;
    private static DispatcherQueue? _ui;

    public static bool IsSyncing { get; private set; }
    public static string? LastSyncError { get; private set; }
    public static event Action? SyncStateChanged;

    private static MainChatDeclutter? _declutter;
    private static IReadOnlyList<HouseholdBriefTriage> _householdTriages = [];
    private static bool _householdMounted;
    private static bool _householdWriteEnabled;

    public static IReadOnlyList<HouseholdBriefTriage> HouseholdTriages { get { lock (Gate) return _householdTriages; } }
    public static bool HouseholdMounted { get { lock (Gate) return _householdMounted; } }
    public static bool HouseholdWriteEnabled { get { lock (Gate) return _householdWriteEnabled; } }

    public static async Task<HouseholdWriteResult> MarkBriefAsync(string briefId, string verdict, bool flagged)
    {
        HermesClient? client;
        lock (Gate) client = _client ?? AppState.Client;
        if (client == null)
            return new HouseholdWriteResult(false, false, false, false, "Connect to a gateway first.");

        var res = await LimenHouseholdWire.MarkBriefAsync(client.Session, briefId, verdict, flagged, CancellationToken.None);
        if (res.Succeeded && res.BriefRow is { } updated)
        {
            lock (Gate)
            {
                if (ReferenceEquals(_client, client))
                {
                    var next = _householdTriages.Where(t => !string.Equals(t.BriefId, updated.BriefId, StringComparison.OrdinalIgnoreCase)).ToList();
                    next.Insert(0, updated);
                    _householdTriages = next;
                }
            }
            NotifySyncStateChanged();
        }
        return res;
    }

    public static string CachePath(string accountKey)
    {
        return System.IO.Path.Combine(AppPaths.Root, "briefs", $"account-{MainChatDeclutter.AccountHash(accountKey)}.json");
    }

    public static BriefsStore? Current => For(AppState.Client);

    internal static int? LoadedUnreadCount(HermesClient client)
    {
        lock (Gate) return _client == client ? _store?.TotalUnreadCount : null;
    }

    internal static MainChatDeclutter? DeclutterFor(HermesClient client)
    {
        lock (Gate) return For(client) != null ? _declutter : null;
    }

    public static BriefsStore? For(HermesClient? client)
    {
        lock (Gate)
        {
            if (client == null || !ReferenceEquals(client, AppState.Client)) return null;
            if (_client == client && _store != null) return _store;
            DropLocked();
            _ui ??= DispatcherQueue.GetForCurrentThread();
            _client = client;
            _store = new BriefsStore(CachePath(client.AccountId));
            _store.Changed += OnStoreChanged;
            _sync = new BriefsGatewaySync(client);
            _declutter = new MainChatDeclutter(FilePreferences.Shared, client.AccountId);
            return _store;
        }
    }

    public static void Use(HermesClient? client)
    {
        if (!ReferenceEquals(client, AppState.Client)) return;
        if (client == null) Drop();
        else For(client);
        OnStoreChanged();
    }

    public static void Drop(string? accountKey = null)
    {
        lock (Gate)
        {
            if (accountKey == null || _client?.AccountId == accountKey) DropLocked();
        }
    }

    public static Task RefreshAsync(bool force = false)
    {
        if (AppShutdown.Stopping) return Task.CompletedTask;
        BriefsStore? store;
        BriefsGatewaySync? sync;
        Task task;
        lock (Gate)
        {
            if (_client == null || _store == null || _sync == null)
            {
                if (AppState.Client is not { } active) return Task.CompletedTask;
                For(active);
            }
            store = _store;
            sync = _sync;
            if (store == null || sync == null) return Task.CompletedTask;
            if (_inFlightSync is { IsCompleted: false } running) return running;
            var now = DateTimeOffset.UtcNow;
            if (!force && now - _lastRefreshStarted < RefreshCooldown) return Task.CompletedTask;
            _lastRefreshStarted = now;
            IsSyncing = true;
            LastSyncError = null;
            NotifySyncStateChanged();
            task = RunSyncAsync(sync, store);
            _inFlightSync = task;
        }
        return task;
    }

    public static async Task<bool> LoadFullBodyAsync(BriefEntry entry)
    {
        if (AppShutdown.Stopping) return false;
        BriefsStore? store;
        BriefsGatewaySync? sync;
        lock (Gate)
        {
            if (_client == null || _store == null || _sync == null)
            {
                if (AppState.Client is not { } active) return false;
                For(active);
            }
            store = _store;
            sync = _sync;
        }
        if (store == null || sync == null) return false;
        try
        {
            return await Task.Run(() => sync.LoadFullBodyAsync(store, entry)).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            AppLog.Error("briefs", ex);
            return false;
        }
    }

    private static async Task RunSyncAsync(BriefsGatewaySync sync, BriefsStore store)
    {
        try
        {
            var client = _client;
            await Task.Run(() => sync.SyncAsync(store)).ConfigureAwait(false);
            if (client != null)
            {
                var statusTask = LimenHouseholdWire.GetStatusAsync(client.Session, CancellationToken.None);
                var briefsTask = LimenHouseholdWire.GetBriefsAsync(client.Session, CancellationToken.None);
                await Task.WhenAll(statusTask, briefsTask).ConfigureAwait(false);
                lock (Gate)
                {
                    if (ReferenceEquals(_client, client))
                    {
                        _householdMounted = statusTask.Result != null || briefsTask.Result != null;
                        _householdWriteEnabled = statusTask.Result?.WriteEnabled == true;
                        _householdTriages = briefsTask.Result ?? [];
                    }
                }
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            AppLog.Error("briefs", ex);
            lock (Gate) LastSyncError = ex.Message;
        }
        finally
        {
            lock (Gate)
            {
                if (ReferenceEquals(_store, store)) IsSyncing = false;
            }
            NotifySyncStateChanged();
        }
    }

    private static void DropLocked()
    {
        if (_store != null) _store.Changed -= OnStoreChanged;
        _declutter?.Dispose();
        _declutter = null;
        _store = null;
        _client = null;
        _sync = null;
        _inFlightSync = null;
        _lastRefreshStarted = default;
        IsSyncing = false;
        LastSyncError = null;
        _householdTriages = [];
        _householdMounted = false;
        _householdWriteEnabled = false;
    }

    private static void OnStoreChanged()
    {
        if (AppShutdown.Stopping) return;
        var ui = _ui ?? DispatcherQueue.GetForCurrentThread();
        if (ui == null || ui.HasThreadAccess) Places.InvalidateBadges();
        else ui.TryEnqueue(() => { if (!AppShutdown.Stopping) Places.InvalidateBadges(); });
    }

    private static void NotifySyncStateChanged()
    {
        if (AppShutdown.Stopping) return;
        var ui = _ui ?? DispatcherQueue.GetForCurrentThread();
        if (ui == null || ui.HasThreadAccess) SyncStateChanged?.Invoke();
        else ui.TryEnqueue(() => { if (!AppShutdown.Stopping) SyncStateChanged?.Invoke(); });
    }
}
