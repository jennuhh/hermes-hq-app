using Hermes.Core;
using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Gateways;
using Hermes.Core.Insights;
using Hermes.Core.Net;
using Hermes.Core.Rpc;
using Hermes.Core.Settings;
using Hermes.Core.Shell;
using HermesHQ.Features.SelfImprovement;
using HermesHQ.Features.Settings;
using HermesHQ.Pages;
using HermesHQ.Services;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace HermesHQ.Shell;

/// Live ambient bottom status bar for the main shell window (F3):
/// connection host + health, working folder, optional host RAM (only when gateway exposes it),
/// active chat context fill, live prompt-cache countdown + hit rate, and inline client/backend versions.
public sealed class BottomStatusBar : UserControl
{
    private readonly Border _chrome;
    private readonly Button _connectionBtn;
    private readonly Ellipse _connectionDot;
    private readonly TextBlock _connectionText;

    private readonly Border _sepFolder = Separator();
    private readonly Button _folderBtn;
    private readonly TextBlock _folderText;

    private readonly Border _sepRam = Separator();
    private readonly Button _ramBtn;
    private readonly TextBlock _ramText;

    private readonly Border _sepAmbient = Separator();
    private readonly Button _ambientBtn;
    private readonly Ellipse _ambientDot;
    private readonly TextBlock _ambientText;
    private readonly HashSet<string> _openApprovalIds = new(StringComparer.Ordinal);
    private AmbientStatusState _ambientState = AmbientStatusRules.Compute(false, null, 0, 0);

    private readonly Button _contextBtn;
    private readonly TextBlock _contextText;

    private readonly Border _sepCache = Separator();
    private readonly Button _cacheBtn;
    private readonly Ellipse _cacheDot;
    private readonly TextBlock _cacheText;

    private readonly Border _sepHit = Separator();
    private readonly Button _hitBtn;
    private readonly TextBlock _hitText;

    private readonly Border _sepVersions = Separator();
    private readonly Button _versionsBtn;
    private readonly TextBlock _versionsText;

    private readonly DispatcherTimer _cacheTimer = new();
    private HermesClient? _client;
    private ChatSession? _session;
    private CancellationTokenSource? _gatewayPollCts;

    private string? _backendVersion;
    private bool _backendUpdateAvailable;
    private HostRamSnapshot? _hostRam;
    private string? _defaultCwd;
    private DateTimeOffset _lastGatewayPoll = DateTimeOffset.MinValue;
    private bool _detached;
    private bool _globalsHooked;

    private static bool _hookedChatOpen;
    private static ChatContext? _activeChatContext;
    private static ChatSession? _activeSession;
    internal static ChatSession? ActiveSession => _activeSession;
    internal static event Action<ChatSession?>? ActiveSessionChanged;

    private static void EnsureChatHook()
    {
        if (_hookedChatOpen) return;
        _hookedChatOpen = true;
        ChatExtensions.OnOpen.Add(ctx =>
        {
            _activeChatContext = ctx;
            _activeSession = ctx.Session;
            ActiveSessionChanged?.Invoke(ctx.Session);
            ctx.Closed += () =>
            {
                if (ReferenceEquals(_activeChatContext, ctx))
                {
                    _activeChatContext = null;
                    _activeSession = null;
                    ActiveSessionChanged?.Invoke(null);
                }
            };
        });
    }

    public BottomStatusBar()
    {
        HorizontalContentAlignment = HorizontalAlignment.Stretch;

        (_connectionBtn, _connectionDot, _connectionText) = MakeDotChip(
            "shell.status.connection",
            "Gateway connection status",
            () => Navigator.Open("command-center"));

        (_folderBtn, _folderText) = MakeIconChip(
            "shell.status.folder",
            "\uE8B7",
            "Working folder",
            () => Navigator.Open("files"));

        (_ramBtn, _ramText) = MakeIconChip(
            "shell.status.ram",
            "\uE964",
            "Backend host RAM",
            () => Navigator.Open("command-center"));

        (_ambientBtn, _ambientDot, _ambientText) = MakeDotChip(
            "shell.status.ambient",
            "Live status",
            OnAmbientClicked);
        _ambientBtn.Visibility = Visibility.Collapsed;
        _sepAmbient.Visibility = Visibility.Collapsed;

        (_contextBtn, _contextText) = MakeTextChip(
            "shell.status.context",
            "Live chat context window",
            () => Navigator.Open("usage"));

        (_cacheBtn, _cacheDot, _cacheText) = MakeDotChip(
            "shell.status.cache",
            "Prompt cache live status",
            () => Navigator.Open("usage"));

        (_hitBtn, _hitText) = MakeTextChip(
            "shell.status.cache-hit",
            "Prompt cache hit rate",
            () => Navigator.Open("usage"));

        (_versionsBtn, _versionsText) = MakeTextChip(
            "shell.status.versions",
            "Client and backend versions",
            OpenVersionsTarget);

        var left = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { _connectionBtn, _sepFolder, _folderBtn, _sepRam, _ramBtn, _sepAmbient, _ambientBtn },
        };

        var right = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children = { _contextBtn, _sepCache, _cacheBtn, _sepHit, _hitBtn, _sepVersions, _versionsBtn },
        };

        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(left, 0);
        Grid.SetColumn(right, 1);
        grid.Children.Add(left);
        grid.Children.Add(right);
        _chrome = new Border
        {
            MinHeight = 26,
            Padding = new Thickness(10, 2, 10, 2),
            BorderThickness = new Thickness(0, 1, 0, 0),
            Child = grid,
        };
        Content = _chrome;

        _cacheTimer.Tick += (_, _) => OnCacheTimerTick();
        HookGlobals();
        Loaded += (_, _) =>
        {
            ApplySurface();
            Render();
        };

        ApplySurface();
        Render();
    }

    public void Attach(HermesClient? client)
    {
        _detached = false;
        HookGlobals();
        SetSession(_activeSession);
        if (ReferenceEquals(_client, client))
        {
            TriggerGatewayPoll(force: false);
            Render();
            return;
        }
        if (_client != null)
        {
            _client.Rpc.StateChanged -= OnConnectionStateChanged;
            _client.Questions.Arrived -= OnQuestionArrived;
            _client.Questions.Removed -= OnQuestionsRemoved;
        }

        _client = client;
        _openApprovalIds.Clear();
        _backendVersion = null;
        _backendUpdateAvailable = false;
        _hostRam = null;
        _defaultCwd = null;
        _lastGatewayPoll = DateTimeOffset.MinValue;

        if (_client != null)
        {
            _client.Rpc.StateChanged += OnConnectionStateChanged;
            _client.Questions.Arrived += OnQuestionArrived;
            _client.Questions.Removed += OnQuestionsRemoved;
            if (_client.Rpc.State == ConnectionState.Open)
                TriggerGatewayPoll(force: true);
        }
        Render();
    }

    public void SetSession(ChatSession? session)
    {
        if (ReferenceEquals(_session, session))
        {
            Render();
            return;
        }
        UnsubscribeSession();
        _session = session;
        if (_session != null)
        {
            _session.UsageChanged += OnSessionUsageChanged;
            _session.InfoChanged += OnSessionInfoChanged;
            _session.TurnEnded += OnSessionTurnEnded;
            _session.Changed += OnAmbientSignalChanged;
            _session.RunningChanged += OnSessionRunningChanged;
            if (_session.Usage?.ContextMax == null && _session.Client.Rpc.State == ConnectionState.Open)
                _ = _session.RefreshUsageAsync();
        }
        Render();
    }

    public void Detach()
    {
        if (_detached) return;
        _detached = true;
        _cacheTimer.Stop();
        CancelGatewayPoll();
        UnsubscribeSession();
        if (_client != null)
        {
            _client.Rpc.StateChanged -= OnConnectionStateChanged;
            _client.Questions.Arrived -= OnQuestionArrived;
            _client.Questions.Removed -= OnQuestionsRemoved;
            _openApprovalIds.Clear();
            _client = null;
        }
        UnhookGlobals();
    }

    private void HookGlobals()
    {
        EnsureChatHook();
        if (_globalsHooked) return;
        _globalsHooked = true;
        ActiveSessionChanged += OnActiveSessionChanged;
        WindowsUpdateService.Changed += OnUpdateChanged;
        ThemeService.Changed += OnThemeChanged;
        WindowTransparency.Changed += OnThemeChanged;
        SelfImprovementHub.Changed += OnAmbientSignalChanged;
    }

    private void UnhookGlobals()
    {
        if (!_globalsHooked) return;
        _globalsHooked = false;
        ActiveSessionChanged -= OnActiveSessionChanged;
        WindowsUpdateService.Changed -= OnUpdateChanged;
        ThemeService.Changed -= OnThemeChanged;
        WindowTransparency.Changed -= OnThemeChanged;
        SelfImprovementHub.Changed -= OnAmbientSignalChanged;
    }

    private void UnsubscribeSession()
    {
        if (_session == null) return;
        _session.UsageChanged -= OnSessionUsageChanged;
        _session.InfoChanged -= OnSessionInfoChanged;
        _session.TurnEnded -= OnSessionTurnEnded;
        _session.Changed -= OnAmbientSignalChanged;
        _session.RunningChanged -= OnSessionRunningChanged;
        _session = null;
    }

    private void OnAmbientSignalChanged() => PostRender();
    private void OnSessionRunningChanged(bool _) => PostRender();

    private void OnQuestionArrived(string id, Hermes.Core.Questions.PromptKind _, string __, string? ___)
    {
        lock (_openApprovalIds) _openApprovalIds.Add(id);
        PostRender();
    }

    private void OnQuestionsRemoved(IReadOnlySet<string> ids)
    {
        lock (_openApprovalIds) _openApprovalIds.ExceptWith(ids);
        PostRender();
    }

    private void OnAmbientClicked()
    {
        if (!string.IsNullOrWhiteSpace(_ambientState.TargetPlace))
            Navigator.Open(_ambientState.TargetPlace);
    }

    private void CancelGatewayPoll()
    {
        var cts = _gatewayPollCts;
        _gatewayPollCts = null;
        if (cts == null) return;
        try { cts.Cancel(); } catch (ObjectDisposedException) { }
        cts.Dispose();
    }

    private void OnActiveSessionChanged(ChatSession? session)
    {
        if (_detached || AppShutdown.Stopping) return;
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (!_detached && !AppShutdown.Stopping)
                SetSession(session);
        });
    }

    private void OnConnectionStateChanged(ConnectionState state)
    {
        if (_detached || AppShutdown.Stopping) return;
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (_detached || AppShutdown.Stopping) return;
            if (state == ConnectionState.Open)
                TriggerGatewayPoll(force: true);
            Render();
        });
    }

    private void OnSessionUsageChanged(SessionUsageSnapshot snapshot) => PostRender();
    private void OnSessionInfoChanged(System.Text.Json.Nodes.JsonNode info) => PostRender();

    private void OnSessionTurnEnded(bool endedByInfo)
    {
        PostRender();
        if (!_detached && !AppShutdown.Stopping && _session is { } s)
            _ = s.RefreshUsageAsync();
    }

    private void OnUpdateChanged() => PostRender();

    private void OnThemeChanged()
    {
        if (_detached || AppShutdown.Stopping) return;
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (_detached || AppShutdown.Stopping) return;
            ApplySurface();
            Render();
        });
    }

    private void PostRender()
    {
        if (_detached || AppShutdown.Stopping) return;
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (!_detached && !AppShutdown.Stopping) Render();
        });
    }

    private void OnCacheTimerTick()
    {
        _cacheTimer.Stop();
        if (_detached || AppShutdown.Stopping) return;
        Render();
    }

    private void TriggerGatewayPoll(bool force)
    {
        if (_detached || AppShutdown.Stopping || _client is not { } client) return;
        if (!force && DateTimeOffset.UtcNow - _lastGatewayPoll < TimeSpan.FromSeconds(45)) return;
        _lastGatewayPoll = DateTimeOffset.UtcNow;

        CancelGatewayPoll();
        var cts = new CancellationTokenSource();
        _gatewayPollCts = cts;
        var token = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                var status = await client.Session.GetJsonAsync("/api/status", timeout: TimeSpan.FromSeconds(10), ct: token);
                if (token.IsCancellationRequested || _detached || !ReferenceEquals(_client, client)) return;

                var ver = SettingsWords.Version(status) ?? status.Str("version");
                var ram = HostRamSnapshot.TryParseFromStatus(status);

                string? cwd = null;
                try
                {
                    var cwdJson = await client.Session.GetJsonAsync("/api/fs/default-cwd", timeout: TimeSpan.FromSeconds(8), ct: token);
                    cwd = cwdJson.Str("cwd");
                }
                catch { }

                var backendUpdate = false;
                try
                {
                    var updateJson = await client.Session.GetJsonAsync("/api/hermes/update/check", timeout: TimeSpan.FromSeconds(8), ct: token);
                    backendUpdate = HermesUpdateCheck.Parse(updateJson).UpdateAvailable;
                }
                catch { }

                if (token.IsCancellationRequested || _detached || !ReferenceEquals(_client, client)) return;
                DispatcherQueue?.TryEnqueue(() =>
                {
                    if (_detached || AppShutdown.Stopping || !ReferenceEquals(_client, client)) return;
                    _backendVersion = ver ?? _backendVersion;
                    _hostRam = ram;
                    if (!string.IsNullOrWhiteSpace(cwd)) _defaultCwd = cwd;
                    _backendUpdateAvailable = backendUpdate;
                    Render();
                });
            }
            catch (OperationCanceledException) { }
            catch (Exception ex) when (ex is GatewayException or HttpRequestException)
            {
                AppLog.Note("statusbar", $"gateway poll failed: {ex.GetType().Name}");
            }
        }, token);
    }

    private void Render()
    {
        if (_detached || AppShutdown.Stopping) return;

        var hostPort = _client == null ? null : GatewayNaming.Host(_client.Session.Address.Base, port: true);
        var rpcState = _client?.Rpc.State ?? ConnectionState.Offline;
        var (connText, connTip, toneState) = StatusBarFormatter.FormatConnection(hostPort, rpcState);
        _connectionText.Text = connText;
        ToolTipService.SetToolTip(_connectionBtn, connTip);
        AutomationProperties.SetName(_connectionBtn, connText);
        _connectionDot.Fill = ThemeBrushes.Get(toneState switch
        {
            ConnectionState.Open => "SystemFillColorSuccessBrush",
            ConnectionState.Offline => "SystemFillColorCautionBrush",
            _ => "SystemFillColorNeutralBrush",
        });

        var folder = StatusBarFormatter.FormatFolder(_session?.Cwd ?? _defaultCwd);
        SetSegment(_folderBtn, _folderText, _sepFolder, folder);

        var ram = StatusBarFormatter.FormatHostRam(_hostRam);
        SetSegment(_ramBtn, _ramText, _sepRam, ram);

        var usage = _session?.Usage;
        var warmUntil = usage?.CacheWarmUntil ?? _session?.CacheWarmUntil;
        var now = DateTimeOffset.UtcNow;

        var context = StatusBarFormatter.FormatContext(usage);
        SetSegment(_contextBtn, _contextText, null, context);

        var cache = StatusBarFormatter.FormatCacheCountdown(warmUntil, now);
        SetSegment(_cacheBtn, _cacheText, _sepCache, cache, leadingVisible: context != null);
        if (cache != null)
            _cacheDot.Fill = ThemeBrushes.Get("SystemFillColorSuccessBrush");

        var hit = StatusBarFormatter.FormatCacheHitRate(usage);
        SetSegment(_hitBtn, _hitText, _sepHit, hit, leadingVisible: context != null || cache != null);

        var clientUpdate = WindowsUpdateService.State == WindowsUpdateUiState.Available;
        var versions = StatusBarFormatter.FormatVersions(
            SettingsFeature.AppVersion,
            clientUpdate,
            _backendVersion,
            _backendUpdateAvailable);
        if (versions is { } ver)
        {
            _versionsText.Text = ver.Text;
            _versionsText.Foreground = ThemeBrushes.Get(ver.HasUpdate
                ? "AccentTextFillColorPrimaryBrush"
                : "TextFillColorSecondaryBrush");
            ToolTipService.SetToolTip(_versionsBtn, ver.Tooltip);
            AutomationProperties.SetName(_versionsBtn, ver.Text);
            _versionsBtn.Visibility = Visibility.Visible;
            _sepVersions.Visibility = context != null || cache != null || hit != null
                ? Visibility.Visible
                : Visibility.Collapsed;
        }
        else
        {
            _versionsBtn.Visibility = Visibility.Collapsed;
            _sepVersions.Visibility = Visibility.Collapsed;
        }

        UpdateCacheTimer(warmUntil, now);
        UpdateAmbientStatus();
    }

    private void UpdateAmbientStatus()
    {
        string? runningTool = null;
        if (_session is { Busy: true } sess)
        {
            var lastAssistant = sess.Messages.LastOrDefault(m => m.Role == Hermes.Core.Model.Role.Assistant);
            runningTool = lastAssistant?.Tools.LastOrDefault(t => t.State == Hermes.Core.Model.ToolState.Running)?.Name;
        }
        int openApprovals;
        lock (_openApprovalIds) openApprovals = _openApprovalIds.Count;
        var pendingReview = SelfImprovementHub.PendingCount;
        var next = AmbientStatusRules.Compute(_session?.Busy == true, runningTool, openApprovals, pendingReview);
        _ambientState = next;

        if (next.Kind == AmbientStatusKind.Idle || string.IsNullOrWhiteSpace(next.Label))
        {
            _ambientBtn.Visibility = Visibility.Collapsed;
            _sepAmbient.Visibility = Visibility.Collapsed;
        }
        else
        {
            var accent = ThemeService.ToColor(Rgba.Hex(next.AccentHex));
            _ambientDot.Fill = new SolidColorBrush(accent);
            _ambientText.Text = next.Label;
            _ambientText.Foreground = new SolidColorBrush(accent);
            ToolTipService.SetToolTip(_ambientBtn, next.TargetPlace != null ? $"Open {next.Label}" : next.Label);
            _ambientBtn.Visibility = Visibility.Visible;
            _sepAmbient.Visibility = Visibility.Visible;
        }

        ApplySurface();
    }

    private void UpdateCacheTimer(double? warmUntil, DateTimeOffset now)
    {
        if (warmUntil is not { } until || PromptCacheClock.IsLive(until, now) != true)
        {
            if (_cacheTimer.IsEnabled) _cacheTimer.Stop();
            return;
        }
        var next = PromptCacheClock.NextChangeAt(until, now);
        var waitMs = Math.Clamp((next - now).TotalMilliseconds + 250.0, 1_000.0, 30_000.0);
        _cacheTimer.Interval = TimeSpan.FromMilliseconds(waitMs);
        if (!_cacheTimer.IsEnabled) _cacheTimer.Start();
    }

    private void OpenVersionsTarget()
    {
        if (WindowsUpdateService.State == WindowsUpdateUiState.Available)
            SettingsWindows.Show("about");
        else
            Navigator.Open("command-center");
    }

    private void ApplySurface()
    {
        if (AppShutdown.Stopping) return;
        if (_ambientState.Kind != AmbientStatusKind.Idle && !ThemeService.SystemHighContrast)
        {
            var dark = ThemeService.Dark;
            var bgBase = ThemeService.ToColor(Rgba.Hex(dark ? _ambientState.DarkBgHex : _ambientState.LightBgHex));
            var borderBase = ThemeService.ToColor(Rgba.Hex(_ambientState.AccentHex));
            var bgAlpha = (byte)(GlassShell.IsTransparencyEffective ? 115 : 195);
            _chrome.Background = new SolidColorBrush(Windows.UI.Color.FromArgb(bgAlpha, bgBase.R, bgBase.G, bgBase.B));
            _chrome.BorderBrush = new SolidColorBrush(Windows.UI.Color.FromArgb(130, borderBase.R, borderBase.G, borderBase.B));
            return;
        }
        _chrome.BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush");
        _chrome.Background = GlassShell.IsTransparencyEffective
            ? new SolidColorBrush(Microsoft.UI.Colors.Transparent)
            : ThemeBrushes.Get("HQSidebarPanelBrush");
    }

    private static void SetSegment(
        Button button,
        TextBlock label,
        Border? separator,
        StatusBarSegment? segment,
        bool leadingVisible = true)
    {
        if (segment is { } seg)
        {
            label.Text = seg.Text;
            ToolTipService.SetToolTip(button, seg.Tooltip);
            AutomationProperties.SetName(button, seg.Text);
            button.Visibility = Visibility.Visible;
            if (separator != null)
                separator.Visibility = leadingVisible ? Visibility.Visible : Visibility.Collapsed;
        }
        else
        {
            button.Visibility = Visibility.Collapsed;
            if (separator != null)
                separator.Visibility = Visibility.Collapsed;
        }
    }

    private static Border Separator() => new()
    {
        Width = 1,
        Height = 11,
        VerticalAlignment = VerticalAlignment.Center,
        Background = ThemeBrushes.Get("DividerStrokeColorDefaultBrush"),
        Opacity = 0.65,
    };

    private static (Button Btn, TextBlock Text) MakeTextChip(string automationId, string fallbackName, Action onClick)
    {
        var text = MakeLabel();
        var btn = MakeButton(text, automationId, fallbackName, onClick);
        return (btn, text);
    }

    private static (Button Btn, TextBlock Text) MakeIconChip(string automationId, string glyph, string fallbackName, Action onClick)
    {
        var icon = new FontIcon
        {
            Glyph = glyph,
            FontSize = 11,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var text = MakeLabel();
        var stack = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 5,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { icon, text },
        };
        var btn = MakeButton(stack, automationId, fallbackName, onClick);
        return (btn, text);
    }

    private static (Button Btn, Ellipse Dot, TextBlock Text) MakeDotChip(string automationId, string fallbackName, Action onClick)
    {
        var dot = new Ellipse
        {
            Width = 6,
            Height = 6,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var text = MakeLabel();
        var stack = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 5,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { dot, text },
        };
        var btn = MakeButton(stack, automationId, fallbackName, onClick);
        return (btn, dot, text);
    }

    private static TextBlock MakeLabel() => new()
    {
        FontSize = 11.5,
        Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        TextTrimming = TextTrimming.CharacterEllipsis,
        VerticalAlignment = VerticalAlignment.Center,
    };

    private static Button MakeButton(UIElement content, string automationId, string fallbackName, Action onClick)
    {
        var btn = new Button
        {
            Content = content,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(5, 2, 5, 2),
            MinHeight = 0,
            MinWidth = 0,
            CornerRadius = new CornerRadius(4),
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetAutomationId(btn, automationId);
        AutomationProperties.SetName(btn, fallbackName);
        btn.Click += (_, _) => onClick();
        return btn;
    }
}
