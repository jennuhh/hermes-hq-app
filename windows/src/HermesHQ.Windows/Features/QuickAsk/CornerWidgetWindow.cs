using Hermes.Core;
using Hermes.Core.Artifacts;
using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Insights;
using Hermes.Core.Net;
using Hermes.Core.Rpc;
using Hermes.Core.SelfImprovement;
using Hermes.Core.Settings;
using Hermes.Core.Shell;
using HermesHQ.Features.Briefs;
using HermesHQ.Features.SelfImprovement;
using HermesHQ.Features.Settings;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Graphics;
using Windows.UI;

namespace HermesHQ.Features.QuickAsk;

/// Pinned always-on-top Limen-first desktop corner widget (`Ctrl+Alt+W`).
/// Shows live `~/.hermes/limen/now.md` status line, FalkorDB daily node delta when present,
/// F3 silence-detector prompt cache countdown (re-anchored per message), pending Self-Improvement count,
/// and one-click triggers for Quick Ask, Region Screenshot, Self-Improvement, Briefs, and Macros.
internal sealed class CornerWidgetWindow : Window
{
    private const string FramePrefKey = "hq.cornerWidget.frame";
    private static readonly Color LiminalAmber = Color.FromArgb(255, 0xFF, 0xB3, 0x47);

    private static CornerWidgetWindow? _instance;

    private readonly Grid _root = new();
    private readonly Border _border;
    private readonly Grid _dragBar;
    private readonly Ellipse _amberDot;
    private readonly TextBlock _limenLineText;
    private readonly TextBlock _brainDeltaText;
    private readonly Border _brainDeltaPill;
    private readonly TextBlock _liveStatusText;
    private readonly TextBlock _cacheText;
    private readonly Border _cachePill;
    private readonly TextBlock _pendingText;
    private readonly Button _pendingBtn;
    private readonly Button _refreshBtn;
    private readonly Button _hideBtn;

    private readonly DispatcherTimer _pollTimer = new() { Interval = TimeSpan.FromSeconds(60) };
    private readonly DispatcherTimer _cacheTimer = new();

    private ChatSession? _session;
    private string? _limenNowLine;
    private string? _brainDelta;
    private bool _polling;
    private bool _isVisible;
    private bool _closingForQuit;
    private bool _hasSavedPos;

    public static bool IsVisible => _instance is { _isVisible: true };

    public static void Toggle()
    {
        if (AppShutdown.Stopping) return;
        if (_instance is { _isVisible: true } open)
        {
            open.HideWidget();
            return;
        }
        EnsureInstance().ShowWidget();
    }

    public static void Show()
    {
        if (AppShutdown.Stopping) return;
        EnsureInstance().ShowWidget();
    }

    public static void CloseForQuit()
    {
        var inst = _instance;
        _instance = null;
        if (inst == null) return;
        inst._closingForQuit = true;
        try { inst.Close(); } catch { }
    }

    private static CornerWidgetWindow EnsureInstance() => _instance ??= new CornerWidgetWindow();

    private CornerWidgetWindow()
    {
        Title = "Limen Corner Widget — Hermes HQ";
        ExtendsContentIntoTitleBar = true;

        var layout = new Grid { Padding = new Thickness(12, 8, 12, 10), RowSpacing = 8 };
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // header
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Limen line
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // pills row
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // quick triggers

        // Header strip
        var header = new Grid { ColumnSpacing = 6 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        _amberDot = new Ellipse
        {
            Width = 9,
            Height = 9,
            Fill = new SolidColorBrush(LiminalAmber),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var titleRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 7,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                _amberDot,
                new TextBlock
                {
                    Text = "Limen",
                    FontSize = 13,
                    FontWeight = FontWeights.SemiBold,
                    VerticalAlignment = VerticalAlignment.Center,
                },
            },
        };
        header.Children.Add(titleRow);

        _dragBar = new Grid
        {
            Background = new SolidColorBrush(Colors.Transparent),
            MinHeight = 24,
        };
        Grid.SetColumn(_dragBar, 1);
        header.Children.Add(_dragBar);

        _refreshBtn = MakeTinyIcon("\uE72C", "Refresh live status", () => _ = PollServerStateAsync(force: true));
        _hideBtn = MakeTinyIcon("\uE711", "Hide Corner Widget (Ctrl+Alt+W)", HideWidget);
        var hdrBtns = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 2,
            Children = { _refreshBtn, _hideBtn },
        };
        Grid.SetColumn(hdrBtns, 2);
        header.Children.Add(hdrBtns);
        Grid.SetRow(header, 0);
        layout.Children.Add(header);

        // Limen ambient presence line (from ~/.hermes/limen/now.md)
        _limenLineText = new TextBlock
        {
            Text = "Connecting…",
            FontSize = 13,
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 2,
            TextTrimming = TextTrimming.CharacterEllipsis,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        };
        _liveStatusText = new TextBlock
        {
            FontSize = 11.5,
            Foreground = new SolidColorBrush(LiminalAmber),
            Visibility = Visibility.Collapsed,
        };
        var limenBox = new Border
        {
            Padding = new Thickness(10, 8, 10, 8),
            CornerRadius = new CornerRadius(9),
            BorderThickness = new Thickness(1),
            Background = ThemeBrushes.Get("HQSoftCardBrush"),
            BorderBrush = new SolidColorBrush(Color.FromArgb(120, LiminalAmber.R, LiminalAmber.G, LiminalAmber.B)),
            Child = new StackPanel { Spacing = 3, Children = { _limenLineText, _liveStatusText } },
        };
        Grid.SetRow(limenBox, 1);
        layout.Children.Add(limenBox);

        // Live metrics row: FalkorDB brain delta, F3 cache countdown, pending Self-Improvement count
        _brainDeltaText = new TextBlock { FontSize = 11.5, FontWeight = FontWeights.SemiBold };
        _brainDeltaPill = MakeMetricPill(_brainDeltaText);
        _brainDeltaPill.Visibility = Visibility.Collapsed;

        _cacheText = new TextBlock { FontSize = 11.5, FontWeight = FontWeights.SemiBold };
        _cachePill = MakeMetricPill(_cacheText);
        _cachePill.Visibility = Visibility.Collapsed;

        _pendingText = new TextBlock { FontSize = 11.5, FontWeight = FontWeights.SemiBold };
        _pendingBtn = new Button
        {
            Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
            Padding = new Thickness(8, 3, 8, 3),
            CornerRadius = new CornerRadius(7),
            Content = _pendingText,
            Visibility = Visibility.Collapsed,
        };
        _pendingBtn.Click += (_, _) => OpenPlaceInMain("self-improvement");

        var metricsWrap = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children = { _cachePill, _brainDeltaPill, _pendingBtn },
        };
        var metricsScroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = metricsWrap,
        };
        Grid.SetRow(metricsScroll, 2);
        layout.Children.Add(metricsScroll);

        // Quick action triggers
        var triggers = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            Children =
            {
                MakeTrigger("\uE945", "Ask", "Quick Ask (Ctrl+Shift+Space)", QuickAskWindow.Toggle),
                MakeTrigger("\uE722", "Snip", "Region Screenshot (Ctrl+Alt+S)", () => _ = CaptureFromWidgetAsync()),
                MakeTrigger("\uE9D9", "Review", "Open Self-Improvement", () => OpenPlaceInMain("self-improvement")),
                MakeTrigger("\uE8A1", "Briefs", "Open Briefs", () => OpenPlaceInMain("briefs")),
                MakeTrigger("\uE735", "Macros", "Open Macros & Layouts", () => { App.Window?.SummonToFront(); SettingsWindows.Show("macros-layouts"); }),
            },
        };
        Grid.SetRow(triggers, 3);
        layout.Children.Add(triggers);

        _border = new Border
        {
            BorderThickness = new Thickness(1),
            BorderBrush = new SolidColorBrush(Color.FromArgb(135, LiminalAmber.R, LiminalAmber.G, LiminalAmber.B)),
            Child = layout,
        };
        _root.Children.Add(_border);
        Content = _root;
        SetTitleBar(_dragBar);

        if (AppWindow.Presenter is OverlappedPresenter p)
        {
            p.SetBorderAndTitleBar(true, false);
            p.IsAlwaysOnTop = true;
            p.IsResizable = true;
            p.IsMinimizable = false;
            p.IsMaximizable = false;
        }
        AppWindow.IsShownInSwitchers = false;

        RestoreOrPlaceDefault();
        ApplyTheme();

        _pollTimer.Tick += (_, _) => _ = PollServerStateAsync(force: false);
        _cacheTimer.Tick += (_, _) =>
        {
            _cacheTimer.Stop();
            if (_isVisible && !AppShutdown.Stopping) RenderMetrics();
        };

        AppWindow.Changed += (_, e) =>
        {
            if (e.DidPositionChange && _isVisible && !AppShutdown.Stopping)
                PersistPosition();
        };

        BottomStatusBar.ActiveSessionChanged += OnActiveSessionChanged;
        SelfImprovementHub.Changed += OnHubSignal;
        BriefsHub.SyncStateChanged += OnHubSignal;
        AppState.ClientChanged += OnClientChanged;
        ThemeService.Changed += OnLookChanged;
        BackdropPrefs.Changed += OnLookChanged;

        AppWindow.Closing += (_, e) =>
        {
            if (!_closingForQuit && !AppShutdown.Stopping)
            {
                e.Cancel = true;
                HideWidget();
            }
        };

        Closed += (_, _) =>
        {
            _pollTimer.Stop();
            _cacheTimer.Stop();
            DetachSession();
            BottomStatusBar.ActiveSessionChanged -= OnActiveSessionChanged;
            SelfImprovementHub.Changed -= OnHubSignal;
            BriefsHub.SyncStateChanged -= OnHubSignal;
            AppState.ClientChanged -= OnClientChanged;
            ThemeService.Changed -= OnLookChanged;
            BackdropPrefs.Changed -= OnLookChanged;
            if (_instance == this) _instance = null;
        };

        AttachSession(BottomStatusBar.ActiveSession);
    }

    private void ShowWidget()
    {
        if (!_hasSavedPos) RestoreOrPlaceDefault();
        AppWindow.Show(true);
        _isVisible = true;
        _pollTimer.Start();
        AttachSession(BottomStatusBar.ActiveSession);
        RenderMetrics();
        _ = PollServerStateAsync(force: true);
    }

    private void HideWidget()
    {
        _isVisible = false;
        _pollTimer.Stop();
        _cacheTimer.Stop();
        try { AppWindow.Hide(); } catch { }
    }

    private void RestoreOrPlaceDefault()
    {
        try
        {
            var area = DisplayArea.Primary;
            var work = area.WorkArea;
            var saved = SettingsWindowLayout.Decode(FilePreferences.Shared.Get(FramePrefKey), minimumWidth: 260, minimumHeight: 190);
            if (saved is { } f)
            {
                var clamped = FileWindowPlacement.Inside(f, new WindowFrame(work.X, work.Y, work.Width, work.Height));
                AppWindow.MoveAndResize(new RectInt32(
                    (int)Math.Round(clamped.X), (int)Math.Round(clamped.Y),
                    (int)Math.Round(clamped.Width), (int)Math.Round(clamped.Height)));
                _hasSavedPos = true;
                return;
            }
            var def = CornerWidgetLayout.ComputeBottomRight(work.X, work.Y, work.Width, work.Height);
            AppWindow.MoveAndResize(new RectInt32(def.X, def.Y, def.Width, def.Height));
        }
        catch { }
    }

    private void PersistPosition()
    {
        try
        {
            var pos = AppWindow.Position;
            var size = AppWindow.Size;
            if (size.Width < 240 || size.Height < 180) return;
            _hasSavedPos = true;
            FilePreferences.Shared.Set(FramePrefKey, SettingsWindowLayout.Encode(new WindowFrame(pos.X, pos.Y, size.Width, size.Height)), defer: true);
        }
        catch { }
    }

    private void OnActiveSessionChanged(ChatSession? session)
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            AttachSession(session);
            RenderMetrics();
        });
    }

    private void AttachSession(ChatSession? session)
    {
        if (ReferenceEquals(_session, session)) return;
        DetachSession();
        _session = session;
        if (_session != null)
        {
            _session.UsageChanged += OnSessionUsageChanged;
            _session.InfoChanged += OnSessionInfoChanged;
            _session.TurnEnded += OnSessionTurnEnded;
            _session.Changed += OnHubSignal;
            _session.RunningChanged += OnSessionRunningChanged;
        }
    }

    private void DetachSession()
    {
        if (_session == null) return;
        _session.UsageChanged -= OnSessionUsageChanged;
        _session.InfoChanged -= OnSessionInfoChanged;
        _session.TurnEnded -= OnSessionTurnEnded;
        _session.Changed -= OnHubSignal;
        _session.RunningChanged -= OnSessionRunningChanged;
        _session = null;
    }

    private void OnSessionUsageChanged(SessionUsageSnapshot _) => PostRender();
    private void OnSessionInfoChanged(System.Text.Json.Nodes.JsonNode _) => PostRender();
    private void OnSessionTurnEnded(bool _) => PostRender();
    private void OnSessionRunningChanged(bool _) => PostRender();
    private void OnHubSignal() => PostRender();

    private void OnClientChanged(HermesClient? nextClient)
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            _limenNowLine = null;
            _brainDelta = null;
            RenderMetrics();
            if (_isVisible) _ = PollServerStateAsync(force: true);
        });
    }

    private void OnLookChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(ApplyTheme);
    }

    private void PostRender()
    {
        if (AppShutdown.Stopping || !_isVisible) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_isVisible && !AppShutdown.Stopping) RenderMetrics();
        });
    }

    private async Task PollServerStateAsync(bool force)
    {
        if (_polling || AppShutdown.Stopping) return;
        var client = AppState.Client;
        if (client == null || client.Rpc.State != ConnectionState.Open)
        {
            DispatcherQueue.TryEnqueue(RenderMetrics);
            return;
        }

        _polling = true;
        try
        {
            var candidates = new List<string> { LimenNowParser.RelativePath };
            string? hermesHome = null;
            try
            {
                var status = await client.Session.GetJsonAsync("/api/status", timeout: TimeSpan.FromSeconds(6));
                if (status.Str("hermes_home") is { Length: > 0 } hh)
                {
                    hermesHome = hh.TrimEnd('/', '\\');
                    candidates.Add(LimenNowParser.CombineNowPath(hermesHome));
                }
            }
            catch { }

            string? parsedNow = null;
            foreach (var path in candidates)
            {
                try
                {
                    var resp = await client.Session.SendAsync(HttpMethod.Get, "/api/fs/read-text", [new("path", path)], null, TimeSpan.FromSeconds(8));
                    if (resp.Status is >= 200 and < 300)
                    {
                        var text = J.Parse(resp.Body).Str("text");
                        parsedNow = LimenNowParser.ExtractLine(text);
                        if (!string.IsNullOrWhiteSpace(parsedNow)) break;
                    }
                }
                catch { }
            }
            _limenNowLine = parsedNow;

            // Optional FalkorDB brain tile delta: inspect pinned brain tile or ~/dashboards/*brain*.html if present (never fabricate).
            string? delta = null;
            try
            {
                var tileCandidates = new List<string>();
                if (!string.IsNullOrWhiteSpace(hermesHome))
                    tileCandidates.Add($"{hermesHome}/dashboards");
                tileCandidates.Add("~/dashboards");

                foreach (var dir in tileCandidates)
                {
                    var listResp = await client.Session.SendAsync(HttpMethod.Get, "/api/fs/list", [new("path", dir)], null, TimeSpan.FromSeconds(6));
                    if (listResp.Status is < 200 or >= 300) continue;
                    var entries = J.Parse(listResp.Body).Arr("entries") ?? [];
                    foreach (var entry in entries)
                    {
                        var name = entry.Str("name") ?? "";
                        var path = entry.Str("path") ?? "";
                        if (string.IsNullOrWhiteSpace(path)) continue;
                        if (!name.Contains("brain", StringComparison.OrdinalIgnoreCase) && !name.Contains("falkor", StringComparison.OrdinalIgnoreCase))
                            continue;
                        var fileResp = await client.Session.SendAsync(HttpMethod.Get, "/api/fs/read-text", [new("path", path)], null, TimeSpan.FromSeconds(8));
                        if (fileResp.Status is >= 200 and < 300)
                        {
                            delta = BrainDeltaParser.ExtractDailyDelta(J.Parse(fileResp.Body).Str("text"));
                            if (delta != null) break;
                        }
                    }
                    if (delta != null) break;
                }
            }
            catch { }
            _brainDelta = delta;
        }
        finally
        {
            _polling = false;
            PostRender();
        }
    }

    private void RenderMetrics()
    {
        var client = AppState.Client;
        if (client == null || client.Rpc.State != ConnectionState.Open)
        {
            _limenLineText.Text = client == null ? "Not connected to gateway" : "Gateway reconnecting…";
        }
        else
        {
            _limenLineText.Text = !string.IsNullOrWhiteSpace(_limenNowLine)
                ? _limenNowLine
                : "No live line in ~/.hermes/limen/now.md";
        }

        // Live active turn status
        if (_session is { Busy: true } sess)
        {
            var last = sess.Messages.LastOrDefault(m => m.Role == Hermes.Core.Model.Role.Assistant);
            var tool = last?.Tools.LastOrDefault(t => t.State == Hermes.Core.Model.ToolState.Running)?.Name;
            _liveStatusText.Text = !string.IsNullOrWhiteSpace(tool) ? $"Running {tool}…" : "Thinking…";
            _liveStatusText.Visibility = Visibility.Visible;
        }
        else
        {
            _liveStatusText.Visibility = Visibility.Collapsed;
        }

        // F3 silence-detector prompt cache countdown (re-anchors per message via session.Usage.CacheWarmUntil; never fabricated)
        var now = DateTimeOffset.UtcNow;
        var warmUntil = _session?.Usage?.CacheWarmUntil ?? _session?.CacheWarmUntil;
        var cacheSeg = StatusBarFormatter.FormatCacheCountdown(warmUntil, now);
        if (cacheSeg is { } seg)
        {
            _cacheText.Text = seg.Text;
            ToolTipService.SetToolTip(_cachePill, seg.Tooltip);
            _cachePill.Visibility = Visibility.Visible;
            ScheduleCacheTick(warmUntil, now);
        }
        else
        {
            _cachePill.Visibility = Visibility.Collapsed;
            _cacheTimer.Stop();
        }

        // FalkorDB daily brain delta (shown only when real tile data exists)
        if (!string.IsNullOrWhiteSpace(_brainDelta))
        {
            _brainDeltaText.Text = _brainDelta;
            _brainDeltaPill.Visibility = Visibility.Visible;
        }
        else
        {
            _brainDeltaPill.Visibility = Visibility.Collapsed;
        }

        // Pending self-improvement count
        var pending = SelfImprovementHub.PendingCount;
        if (pending > 0)
        {
            _pendingText.Text = $"{pending} pending review";
            _pendingBtn.Visibility = Visibility.Visible;
        }
        else
        {
            _pendingBtn.Visibility = Visibility.Collapsed;
        }
    }

    private void ScheduleCacheTick(double? warmUntil, DateTimeOffset now)
    {
        if (warmUntil is not { } until || PromptCacheClock.IsLive(until, now) != true)
        {
            _cacheTimer.Stop();
            return;
        }
        var next = PromptCacheClock.NextChangeAt(until, now);
        var waitMs = Math.Clamp((next - now).TotalMilliseconds + 250.0, 1_000.0, 30_000.0);
        _cacheTimer.Interval = TimeSpan.FromMilliseconds(waitMs);
        if (!_cacheTimer.IsEnabled) _cacheTimer.Start();
    }

    private async Task CaptureFromWidgetAsync()
    {
        var pngPath = await RegionCaptureWindow.CaptureRegionAsync();
        if (!string.IsNullOrWhiteSpace(pngPath))
            QuickAskWindow.ShowWithFile(pngPath);
    }

    private static void OpenPlaceInMain(string placeId)
    {
        App.Window?.SummonToFront();
        Navigator.Open(placeId);
    }

    private void ApplyTheme()
    {
        _root.RequestedTheme = ThemeService.Dark ? ElementTheme.Dark : ElementTheme.Light;
        GlassShell.ApplyWindowBackdrop(this, _root);
        _root.Background = BackdropPainter.CreateBrush(BackdropPlace.App) ?? ThemeBrushes.Get("HQPageBrush");
    }

    private static Border MakeMetricPill(TextBlock text) => new()
    {
        Padding = new Thickness(8, 3, 8, 3),
        CornerRadius = new CornerRadius(7),
        Background = ThemeBrushes.Get("SubtleFillColorSecondaryBrush"),
        Child = text,
    };

    private static Button MakeTinyIcon(string glyph, string tooltip, Action onClick)
    {
        var btn = new Button
        {
            Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
            Width = 24,
            Height = 24,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            Content = new FontIcon { Glyph = glyph, FontSize = 11 },
        };
        ToolTipService.SetToolTip(btn, tooltip);
        AutomationProperties.SetName(btn, tooltip);
        btn.Click += (_, _) => onClick();
        return btn;
    }

    private static Button MakeTrigger(string glyph, string label, string tooltip, Action onClick)
    {
        var btn = new Button
        {
            Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
            Padding = new Thickness(7, 4, 7, 4),
            CornerRadius = new CornerRadius(7),
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                Children =
                {
                    new FontIcon { Glyph = glyph, FontSize = 11 },
                    new TextBlock { Text = label, FontSize = 11.5 },
                },
            },
        };
        ToolTipService.SetToolTip(btn, tooltip);
        AutomationProperties.SetName(btn, tooltip);
        btn.Click += (_, _) => onClick();
        return btn;
    }
}
