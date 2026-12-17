using System.Text.Json;
using Hermes.Core.LocalModels;
using HermesHQ.Features.Settings;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;
using Windows.UI;

namespace HermesHQ.Features.LocalModels;

[Microsoft.UI.Xaml.Data.Bindable]
public sealed class LocalModelsPage : Page
{
    private const string LabDirPrefKey = "hq.localModels.labDir";

    private readonly TextBox _dirBox;
    private readonly StackPanel _rosterList = new() { Spacing = 6 };
    private readonly TextBlock _rosterEmpty;

    private readonly Ellipse _statusDot;
    private readonly TextBlock _statusLabel;
    private readonly TextBlock _metricsLabel;
    private readonly Button _serveStopBtn;
    private readonly Button _retryBtn;
    private readonly InfoBar _crashBar;

    private readonly WebView2 _chatWebView = new();
    private readonly ScrollViewer _fallbackScroll;
    private readonly StackPanel _fallbackMessages = new() { Spacing = 10, Padding = new Thickness(12) };
    private readonly TextBox _composer;
    private readonly Button _sendBtn;
    private readonly Button _clearBtn;

    private readonly List<(string Role, string Content)> _history = [];
    private IReadOnlyList<LocalGgufModel> _models = [];
    private string? _selectedModelPath;
    private CancellationTokenSource? _streamCts;
    private bool _streaming;
    private bool _webReady;
    private bool _unloaded;

    private static LocalLlamaServerController Controller => LocalModelsFeature.Controller;

    public LocalModelsPage()
    {
        var root = new Grid { Padding = new Thickness(16), RowSpacing = 12 };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // fixed LOCAL banner
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // split pane

        // Fixed privacy banner
        var bannerGrid = new Grid { ColumnSpacing = 10 };
        bannerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bannerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var bannerIcon = new FontIcon
        {
            Glyph = "\uE72E",
            FontSize = 14,
            Foreground = new SolidColorBrush(Color.FromArgb(255, 0x3F, 0xB9, 0x50)),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var bannerText = new StackPanel
        {
            Spacing = 2,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                new TextBlock
                {
                    Text = "LOCAL — your data never leaves this PC",
                    FontSize = 13,
                    FontWeight = FontWeights.SemiBold,
                    TextWrapping = TextWrapping.Wrap,
                },
                new TextBlock
                {
                    Text = "Direct 127.0.0.1:8080 · No gateway · No cloud fallback",
                    FontSize = 12,
                    Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                    TextWrapping = TextWrapping.Wrap,
                },
            },
        };
        bannerGrid.Children.Add(bannerIcon);
        Grid.SetColumn(bannerText, 1);
        bannerGrid.Children.Add(bannerText);

        var banner = new Border
        {
            Padding = new Thickness(14, 9, 14, 9),
            CornerRadius = new CornerRadius(10),
            BorderThickness = new Thickness(1),
            Background = new SolidColorBrush(Color.FromArgb(42, 0x2E, 0xA0, 0x43)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(140, 0x2E, 0xA0, 0x43)),
            Child = bannerGrid,
        };
        Grid.SetRow(banner, 0);
        root.Children.Add(banner);

        var split = new Grid { ColumnSpacing = 14 };
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.32, GridUnitType.Star), MinWidth = 220, MaxWidth = 360 });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.68, GridUnitType.Star), MinWidth = 300 });

        // Left: Roster panel
        var savedDir = FilePreferences.Shared.Get(LabDirPrefKey);
        _dirBox = new TextBox
        {
            Text = string.IsNullOrWhiteSpace(savedDir) ? LocalModelsScanner.DefaultLabDir : savedDir,
            PlaceholderText = LocalModelsScanner.DefaultLabDir,
            FontSize = 12,
        };
        var refreshBtn = new Button
        {
            Content = new FontIcon { Glyph = "\uE72C", FontSize = 13 },
            Padding = new Thickness(8, 6, 8, 6),
        };
        ToolTipService.SetToolTip(refreshBtn, "Rescan local folder for .gguf models");
        AutomationProperties.SetName(refreshBtn, "Rescan local models");
        refreshBtn.Click += (_, _) => ScanRoster();

        var dirRow = new Grid { ColumnSpacing = 6 };
        dirRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        dirRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        dirRow.Children.Add(_dirBox);
        Grid.SetColumn(refreshBtn, 1);
        dirRow.Children.Add(refreshBtn);

        _rosterEmpty = new TextBlock
        {
            Text = "No .gguf models found in this folder.",
            FontSize = 12.5,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            Visibility = Visibility.Collapsed,
        };

        var rosterScroll = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = new StackPanel { Spacing = 8, Children = { _rosterEmpty, _rosterList } },
        };

        var rosterGrid = new Grid { RowSpacing = 10 };
        rosterGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rosterGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rosterGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        rosterGrid.Children.Add(new StackPanel
        {
            Spacing = 2,
            Children =
            {
                new TextBlock { Text = "On-Disk Models", FontSize = 15, FontWeight = FontWeights.SemiBold },
                new TextBlock
                {
                    Text = "Disk scan only · Hybrid RTX 4060 8GB (-ngl 99 --n-cpu-moe 999 -fa 1)",
                    FontSize = 11.5,
                    TextWrapping = TextWrapping.Wrap,
                    Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                },
            },
        });
        Grid.SetRow(dirRow, 1);
        rosterGrid.Children.Add(dirRow);
        Grid.SetRow(rosterScroll, 2);
        rosterGrid.Children.Add(rosterScroll);

        var rosterCard = new Border
        {
            Padding = new Thickness(12),
            CornerRadius = new CornerRadius(12),
            BorderThickness = new Thickness(1),
            Background = ThemeBrushes.Get("HQSoftCardBrush"),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
            Child = rosterGrid,
        };
        Grid.SetColumn(rosterCard, 0);
        split.Children.Add(rosterCard);

        // Right: Serve/Stop controls + Local Chat lane
        var right = new Grid { RowSpacing = 10 };
        right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // server bar
        right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // crash infobar
        right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // chat viewport
        right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // composer

        _statusDot = new Ellipse { Width = 9, Height = 9, VerticalAlignment = VerticalAlignment.Center };
        _statusLabel = new TextBlock { FontSize = 13, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
        _metricsLabel = new TextBlock
        {
            FontSize = 12,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };

        _serveStopBtn = new Button
        {
            Content = "Serve",
            Style = ThemeBrushes.Res<Style>("AccentButtonStyle"),
            MinWidth = 84,
        };
        _serveStopBtn.Click += async (_, _) => await OnServeOrStopAsync();

        _retryBtn = new Button
        {
            Content = "Retry",
            Visibility = Visibility.Collapsed,
        };
        _retryBtn.Click += async (_, _) => await OnRetryServeAsync();

        var serverBarGrid = new Grid { ColumnSpacing = 10 };
        serverBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        serverBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var statusStack = new StackPanel
        {
            Spacing = 2,
            Children =
            {
                new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    Children = { _statusDot, _statusLabel },
                },
                _metricsLabel,
            },
        };
        serverBarGrid.Children.Add(statusStack);

        var serverActions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { _retryBtn, _serveStopBtn },
        };
        Grid.SetColumn(serverActions, 1);
        serverBarGrid.Children.Add(serverActions);

        var serverBar = new Border
        {
            Padding = new Thickness(12, 10, 12, 10),
            CornerRadius = new CornerRadius(12),
            BorderThickness = new Thickness(1),
            Background = ThemeBrushes.Get("HQSoftCardBrush"),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
            Child = serverBarGrid,
        };
        Grid.SetRow(serverBar, 0);
        right.Children.Add(serverBar);

        _crashBar = new InfoBar
        {
            IsOpen = false,
            IsClosable = false,
            Severity = InfoBarSeverity.Error,
            Title = "Local server stopped unexpectedly",
        };
        Grid.SetRow(_crashBar, 1);
        right.Children.Add(_crashBar);

        // Chat viewport (WebView2 primary + fallback ScrollViewer)
        _fallbackScroll = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = _fallbackMessages,
        };
        _chatWebView.DefaultBackgroundColor = Colors.Transparent;
        _chatWebView.Visibility = Visibility.Collapsed;

        var chatHost = new Border
        {
            CornerRadius = new CornerRadius(12),
            BorderThickness = new Thickness(1),
            Background = ThemeBrushes.Get("HQSoftCardBrush"),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
            Child = new Grid { Children = { _fallbackScroll, _chatWebView } },
        };
        Grid.SetRow(chatHost, 2);
        right.Children.Add(chatHost);

        // Composer row
        _composer = new TextBox
        {
            PlaceholderText = "Chat locally via 127.0.0.1:8080… (Enter to send, Shift+Enter for new line)",
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 44,
            MaxHeight = 130,
        };
        _composer.PreviewKeyDown += OnComposerPreviewKeyDown;

        _sendBtn = new Button
        {
            Content = "Send",
            Style = ThemeBrushes.Res<Style>("AccentButtonStyle"),
            Height = 40,
            MinWidth = 76,
            VerticalAlignment = VerticalAlignment.Bottom,
        };
        _sendBtn.Click += async (_, _) => await OnSendOrStopStreamAsync();

        _clearBtn = new Button
        {
            Content = "Clear",
            Height = 40,
            VerticalAlignment = VerticalAlignment.Bottom,
        };
        _clearBtn.Click += (_, _) => ClearChat();

        var composerGrid = new Grid { ColumnSpacing = 8 };
        composerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        composerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        composerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        composerGrid.Children.Add(_composer);
        Grid.SetColumn(_sendBtn, 1);
        composerGrid.Children.Add(_sendBtn);
        Grid.SetColumn(_clearBtn, 2);
        composerGrid.Children.Add(_clearBtn);
        Grid.SetRow(composerGrid, 3);
        right.Children.Add(composerGrid);

        Grid.SetColumn(right, 1);
        split.Children.Add(right);

        Grid.SetRow(split, 1);
        root.Children.Add(split);
        Content = root;

        Loaded += async (_, _) =>
        {
            _unloaded = false;
            Controller.Changed += OnControllerChanged;
            ThemeService.Changed += OnThemeChanged;
            ScanRoster();
            RenderServerState();
            await InitWebViewAsync();
            RenderChat();
        };
        Unloaded += (_, _) =>
        {
            _unloaded = true;
            Controller.Changed -= OnControllerChanged;
            ThemeService.Changed -= OnThemeChanged;
            CancelStream();
        };
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        CancelStream();
    }

    private void OnControllerChanged()
    {
        if (_unloaded || AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_unloaded || AppShutdown.Stopping) return;
            RenderServerState();
            ScanRoster(preserveSelection: true);
        });
    }

    private void OnThemeChanged()
    {
        if (_unloaded || AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_unloaded && !AppShutdown.Stopping && _webReady)
                _ = PushThemeToWebViewAsync();
        });
    }

    private void ScanRoster(bool preserveSelection = false)
    {
        var dir = _dirBox.Text.Trim();
        if (dir.Length == 0) dir = LocalModelsScanner.DefaultLabDir;
        FilePreferences.Shared.Set(LabDirPrefKey, dir);

        var benches = Controller.BenchStore.Snapshot();
        _models = LocalModelsScanner.ScanDirectory(dir, benches);

        if (!preserveSelection || string.IsNullOrWhiteSpace(_selectedModelPath) || !_models.Any(m => string.Equals(m.FullPath, _selectedModelPath, StringComparison.OrdinalIgnoreCase)))
        {
            var runningPath = Controller.Snapshot().ModelPath;
            _selectedModelPath = runningPath != null && _models.Any(m => string.Equals(m.FullPath, runningPath, StringComparison.OrdinalIgnoreCase))
                ? runningPath
                : _models.FirstOrDefault()?.FullPath;
        }

        _rosterList.Children.Clear();
        _rosterEmpty.Visibility = _models.Count == 0 ? Visibility.Visible : Visibility.Collapsed;

        var activeRunningPath = Controller.Snapshot().ModelPath;
        foreach (var model in _models)
        {
            var m = model;
            var selected = string.Equals(m.FullPath, _selectedModelPath, StringComparison.OrdinalIgnoreCase);
            var running = Controller.Snapshot().State is LocalServerState.Ready or LocalServerState.Starting
                && string.Equals(m.FullPath, activeRunningPath, StringComparison.OrdinalIgnoreCase);

            var fitColor = m.VramFit switch
            {
                VramFitStatus.FitsVram => Color.FromArgb(255, 0x3F, 0xB9, 0x50),
                VramFitStatus.HybridOffload => Color.FromArgb(255, 0xFF, 0xB3, 0x47),
                _ => Color.FromArgb(255, 0xF8, 0x51, 0x49),
            };

            var badges = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            badges.Children.Add(MakePill(m.QuantTag, ThemeBrushes.Get("SubtleFillColorSecondaryBrush"), ThemeBrushes.Get("TextFillColorPrimaryBrush")));
            badges.Children.Add(MakePill(LocalModelsScanner.FormatSize(m.SizeBytes), ThemeBrushes.Get("SubtleFillColorSecondaryBrush"), ThemeBrushes.Get("TextFillColorSecondaryBrush")));
            badges.Children.Add(MakePill(m.VramFitLabel, new SolidColorBrush(Color.FromArgb(40, fitColor.R, fitColor.G, fitColor.B)), new SolidColorBrush(fitColor)));

            var cardBody = new StackPanel
            {
                Spacing = 5,
                Children =
                {
                    new TextBlock
                    {
                        Text = m.FileName,
                        FontSize = 12.5,
                        FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                        TextWrapping = TextWrapping.Wrap,
                    },
                    badges,
                },
            };

            var footParts = new List<string>();
            if (m.LastBenchTokPerSec is { } tps) footParts.Add($"Last bench: {tps:0.0} tok/s");
            if (running) footParts.Add("Serving now");
            if (footParts.Count > 0)
            {
                cardBody.Children.Add(new TextBlock
                {
                    Text = string.Join(" · ", footParts),
                    FontSize = 11.5,
                    Foreground = ThemeBrushes.Get(running ? "AccentTextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush"),
                });
            }

            var btn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(10, 8, 10, 8),
                CornerRadius = new CornerRadius(9),
                BorderThickness = new Thickness(selected ? 1.5 : 1),
                BorderBrush = ThemeBrushes.Get(selected ? "AccentTextFillColorPrimaryBrush" : "CardStrokeColorDefaultBrush"),
                Background = ThemeBrushes.Get(selected ? "SubtleFillColorSecondaryBrush" : "SubtleFillColorTransparentBrush"),
                Content = cardBody,
            };
            btn.Click += (_, _) =>
            {
                _selectedModelPath = m.FullPath;
                ScanRoster(preserveSelection: true);
                RenderServerState();
            };
            _rosterList.Children.Add(btn);
        }
    }

    private void RenderServerState()
    {
        var snap = Controller.Snapshot();
        var (dotColor, btnLabel) = snap.State switch
        {
            LocalServerState.Ready => (Color.FromArgb(255, 0x3F, 0xB9, 0x50), "Stop"),
            LocalServerState.Starting => (Color.FromArgb(255, 0xFF, 0xB3, 0x47), "Stop"),
            LocalServerState.Crashed => (Color.FromArgb(255, 0xF8, 0x51, 0x49), "Serve"),
            _ => (Color.FromArgb(255, 0x8B, 0x94, 0x9E), "Serve"),
        };

        _statusDot.Fill = new SolidColorBrush(dotColor);
        var modelName = snap.ModelFileName ?? (string.IsNullOrWhiteSpace(_selectedModelPath) ? "No model selected" : System.IO.Path.GetFileName(_selectedModelPath));
        _statusLabel.Text = $"{snap.StatusText} · {modelName}";

        var parts = new List<string>();
        if (snap.OwnedPid is { } pid) parts.Add($"PID {pid}");
        if (snap.LastTokPerSec is { } tps) parts.Add($"{tps:0.0} tok/s");
        parts.Add($"{snap.TotalTokensServed:N0} tokens served");
        if (snap.ContextMax > 0) parts.Add($"ctx {snap.ContextUsed:N0}/{snap.ContextMax:N0}");
        _metricsLabel.Text = string.Join(" · ", parts);

        _serveStopBtn.Content = btnLabel;
        _serveStopBtn.IsEnabled = snap.State is LocalServerState.Ready or LocalServerState.Starting || !string.IsNullOrWhiteSpace(_selectedModelPath);
        _retryBtn.Visibility = snap.State == LocalServerState.Crashed ? Visibility.Visible : Visibility.Collapsed;

        _crashBar.IsOpen = snap.State == LocalServerState.Crashed && !string.IsNullOrWhiteSpace(snap.CrashDetail);
        _crashBar.Message = snap.CrashDetail ?? "";

        _sendBtn.Content = _streaming ? "Stop" : "Send";
        _sendBtn.IsEnabled = _streaming || snap.State == LocalServerState.Ready;
    }

    private async Task OnServeOrStopAsync()
    {
        var snap = Controller.Snapshot();
        if (snap.State is LocalServerState.Ready or LocalServerState.Starting)
        {
            CancelStream();
            Controller.Stop();
            return;
        }
        if (string.IsNullOrWhiteSpace(_selectedModelPath)) return;
        var dir = _dirBox.Text.Trim();
        if (dir.Length == 0) dir = LocalModelsScanner.DefaultLabDir;
        await Controller.StartAsync(dir, _selectedModelPath);
    }

    private async Task OnRetryServeAsync()
    {
        var path = Controller.Snapshot().ModelPath ?? _selectedModelPath;
        if (string.IsNullOrWhiteSpace(path)) return;
        var dir = _dirBox.Text.Trim();
        if (dir.Length == 0) dir = LocalModelsScanner.DefaultLabDir;
        await Controller.StartAsync(dir, path);
    }

    private void OnComposerPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key != VirtualKey.Enter) return;
        var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (!shift)
        {
            e.Handled = true;
            _ = OnSendOrStopStreamAsync();
        }
    }

    private async Task OnSendOrStopStreamAsync()
    {
        if (_streaming)
        {
            CancelStream();
            return;
        }

        var prompt = _composer.Text.Trim();
        if (prompt.Length == 0) return;

        if (Controller.Snapshot().State != LocalServerState.Ready)
            return;

        _composer.Text = "";
        _history.Add(("user", prompt));
        var assistantIdx = _history.Count;
        _history.Add(("assistant", ""));
        RenderChat();

        CancelStream();
        var cts = new CancellationTokenSource();
        _streamCts = cts;
        _streaming = true;
        RenderServerState();

        try
        {
            var requestHistory = _history.Take(assistantIdx).ToList();
            var (reply, _, _) = await Controller.StreamChatAsync(
                requestHistory,
                partial =>
                {
                    DispatcherQueue.TryEnqueue(() =>
                    {
                        if (_unloaded || assistantIdx >= _history.Count) return;
                        _history[assistantIdx] = ("assistant", partial);
                        RenderChat();
                    });
                },
                cts.Token);

            if (!_unloaded && assistantIdx < _history.Count)
            {
                _history[assistantIdx] = ("assistant", reply);
                RenderChat();
            }
        }
        catch (OperationCanceledException)
        {
            if (!_unloaded && assistantIdx < _history.Count && string.IsNullOrWhiteSpace(_history[assistantIdx].Content))
            {
                _history[assistantIdx] = ("assistant", "[stopped]");
                RenderChat();
            }
        }
        catch (Exception ex)
        {
            if (!_unloaded && assistantIdx < _history.Count)
            {
                _history[assistantIdx] = ("assistant", $"[Local server error: {ex.Message}]");
                RenderChat();
            }
        }
        finally
        {
            _streaming = false;
            if (ReferenceEquals(_streamCts, cts)) _streamCts = null;
            cts.Dispose();
            if (!_unloaded) RenderServerState();
        }
    }

    private void ClearChat()
    {
        CancelStream();
        _history.Clear();
        RenderChat();
    }

    private void CancelStream()
    {
        var cts = _streamCts;
        _streamCts = null;
        if (cts == null) return;
        try { cts.Cancel(); } catch { }
    }

    private async Task InitWebViewAsync()
    {
        if (_webReady || _unloaded) return;
        try
        {
            await _chatWebView.EnsureCoreWebView2Async();
            if (_unloaded) return;
            _chatWebView.CoreWebView2.Settings.AreDefaultContextMenusEnabled = true;
            _chatWebView.CoreWebView2.Settings.AreDevToolsEnabled = false;
            _chatWebView.NavigateToString(BuildLocalChatHtml(ThemeService.Dark));
            _webReady = true;
            _chatWebView.Visibility = Visibility.Visible;
            _fallbackScroll.Visibility = Visibility.Collapsed;
            _chatWebView.NavigationCompleted += (_, _) => RenderChat();
        }
        catch
        {
            _webReady = false;
            _chatWebView.Visibility = Visibility.Collapsed;
            _fallbackScroll.Visibility = Visibility.Visible;
        }
    }

    private async Task PushThemeToWebViewAsync()
    {
        if (!_webReady || _unloaded) return;
        try
        {
            var isDark = ThemeService.Dark ? "true" : "false";
            await _chatWebView.ExecuteScriptAsync($"window.setLocalTheme && window.setLocalTheme({isDark});");
        }
        catch { }
    }

    private void RenderChat()
    {
        if (_webReady && !_unloaded)
        {
            var payload = JsonSerializer.Serialize(_history.Select(m => new { role = m.Role, content = m.Content }));
            _ = _chatWebView.ExecuteScriptAsync($"window.renderLocalMessages && window.renderLocalMessages({payload});");
            return;
        }

        _fallbackMessages.Children.Clear();
        if (_history.Count == 0)
        {
            _fallbackMessages.Children.Add(new TextBlock
            {
                Text = "Start a local model and send a message. Traffic stays strictly on 127.0.0.1:8080.",
                FontSize = 13,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            });
            return;
        }
        foreach (var (role, content) in _history)
        {
            var isUser = role == "user";
            _fallbackMessages.Children.Add(new Border
            {
                Padding = new Thickness(12, 8, 12, 8),
                CornerRadius = new CornerRadius(10),
                HorizontalAlignment = isUser ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                MaxWidth = 680,
                Background = ThemeBrushes.Get(isUser ? "HQMeBubbleBrush" : "HQBotBubbleBrush"),
                Child = new TextBlock
                {
                    Text = string.IsNullOrEmpty(content) ? "…" : content,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                    FontSize = 13.5,
                },
            });
        }
        _fallbackScroll.ChangeView(null, _fallbackScroll.ScrollableHeight, null, disableAnimation: true);
    }

    private static Border MakePill(string text, Brush bg, Brush fg) => new()
    {
        Padding = new Thickness(6, 2, 6, 2),
        CornerRadius = new CornerRadius(6),
        Background = bg,
        Child = new TextBlock { Text = text, FontSize = 11, FontWeight = FontWeights.Medium, Foreground = fg },
    };

    private static string BuildLocalChatHtml(bool dark) => $$"""
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8" />
        <style>
          :root {
            --bg: transparent;
            --fg: {{(dark ? "#eef0f3" : "#18181b")}};
            --muted: {{(dark ? "#9ca3af" : "#6b7280")}};
            --botBg: {{(dark ? "rgba(255,255,255,0.07)" : "rgba(0,0,0,0.05)")}};
            --userBg: {{(dark ? "rgba(255,179,71,0.20)" : "rgba(255,179,71,0.24)")}};
            --codeBg: {{(dark ? "rgba(0,0,0,0.35)" : "rgba(0,0,0,0.07)")}};
          }
          body {
            margin: 0; padding: 14px; background: var(--bg); color: var(--fg);
            font-family: "Segoe UI Variable Text", "Segoe UI", sans-serif; font-size: 14px; line-height: 1.5;
          }
          #wrap { display: flex; flex-direction: column; gap: 10px; }
          .empty { color: var(--muted); font-size: 13px; padding: 18px 8px; text-align: center; }
          .msg { max-width: 84%; padding: 10px 13px; border-radius: 12px; white-space: pre-wrap; word-break: break-word; }
          .msg.user { align-self: flex-end; background: var(--userBg); }
          .msg.assistant { align-self: flex-start; background: var(--botBg); }
          pre { background: var(--codeBg); padding: 10px; border-radius: 8px; overflow-x: auto; white-space: pre; }
          code { font-family: "Cascadia Code", Consolas, monospace; font-size: 12.5px; }
        </style>
        </head>
        <body>
          <div id="wrap"><div class="empty">Select a model on the left, click Serve, and chat offline on 127.0.0.1:8080.</div></div>
          <script>
            function esc(s) {
              return (s || "").replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;");
            }
            function renderMd(raw) {
              if (!raw) return "…";
              let out = esc(raw);
              out = out.replace(/```([\s\S]*?)```/g, (_, c) => "<pre><code>" + c.trim() + "</code></pre>");
              out = out.replace(/`([^`\n]+)`/g, "<code>$1</code>");
              out = out.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
              return out;
            }
            window.setLocalTheme = function(isDark) {
              const r = document.documentElement.style;
              r.setProperty('--fg', isDark ? '#eef0f3' : '#18181b');
              r.setProperty('--muted', isDark ? '#9ca3af' : '#6b7280');
              r.setProperty('--botBg', isDark ? 'rgba(255,255,255,0.07)' : 'rgba(0,0,0,0.05)');
              r.setProperty('--userBg', isDark ? 'rgba(255,179,71,0.20)' : 'rgba(255,179,71,0.24)');
              r.setProperty('--codeBg', isDark ? 'rgba(0,0,0,0.35)' : 'rgba(0,0,0,0.07)');
            };
            window.renderLocalMessages = function(items) {
              const wrap = document.getElementById('wrap');
              if (!items || items.length === 0) {
                wrap.innerHTML = '<div class="empty">Select a model on the left, click Serve, and chat offline on 127.0.0.1:8080.</div>';
                return;
              }
              wrap.innerHTML = items.map(m =>
                '<div class="msg ' + (m.role === 'user' ? 'user' : 'assistant') + '">' + renderMd(m.content) + '</div>'
              ).join('');
              window.scrollTo(0, document.body.scrollHeight);
            };
          </script>
        </body>
        </html>
        """;
}
