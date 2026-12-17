using System.Text.Json.Nodes;
using Hermes.Core;
using Hermes.Core.Attachments;
using Hermes.Core.Capture;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Settings;
using HermesHQ.Features.Attachments;
using HermesHQ.Features.QuickActions;
using HermesHQ.Features.Settings;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.Storage;
using Windows.System;
using Windows.UI.Core;

namespace HermesHQ.Features.QuickAsk;

/// Compact floating always-on-top Quick-Ask overlay (`Ctrl+Shift+Space`).
/// Supports bot selection, streaming replies, drag-and-drop / clipboard / region screenshots,
/// and one-click pop-out into the full chat window.
internal sealed class QuickAskWindow : Window
{
    private const string BotPrefKey = "hq.quickAsk.bot";

    private static QuickAskWindow? _instance;

    private readonly Grid _root = new();
    private readonly Border _shellBorder;
    private readonly Grid _dragBar;
    private readonly ComboBox _botPicker;
    private readonly Button _captureBtn;
    private readonly Button _clipboardBtn;
    private readonly Button _newChatBtn;
    private readonly Button _popOutBtn;
    private readonly Button _closeBtn;
    private readonly StackPanel _attachmentsStrip;
    private readonly TextBox _input;
    private readonly Button _sendBtn;
    private readonly FontIcon _sendIcon;
    private readonly Border _replyCard;
    private readonly ProgressRing _replyRing;
    private readonly TextBlock _replyStatus;
    private readonly Button _copyReplyBtn;
    private readonly Button _openReplyChatBtn;
    private readonly ScrollViewer _replyScroller;
    private readonly TextBlock _replyText;
    private readonly TextBlock _noticeText;

    private readonly List<PickedItem> _pendingFiles = [];
    private readonly List<string> _tempDirs = [];
    private IReadOnlyList<Bot> _bots = [];
    private bool _syncingBots;
    private bool _forceNewChat;
    private bool _expanded;
    private bool _isVisible;
    private bool _closingForQuit;

    private ChatSession? _activeSession;
    private bool _ownsSession;
    private string? _activeBotName;
    private string? _activeSessionTitle;
    private int _baselineMessageCount;

    public static bool IsVisible => _instance is { _isVisible: true };

    public static void Toggle()
    {
        if (AppShutdown.Stopping) return;
        if (_instance is { _isVisible: true } open)
        {
            var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(open);
            if (GlobalHotkey.IsForeground(hwnd))
            {
                open.HideOverlay();
                return;
            }
            open.ShowOverlay();
            return;
        }
        EnsureInstance().ShowOverlay();
    }

    public static void Show()
    {
        if (AppShutdown.Stopping) return;
        EnsureInstance().ShowOverlay();
    }

    public static void ShowWithFile(string filePath, PickSource source = PickSource.Clipboard)
    {
        if (AppShutdown.Stopping || string.IsNullOrWhiteSpace(filePath)) return;
        var win = EnsureInstance();
        win.AddPendingFile(filePath, source);
        win.ShowOverlay();
    }

    public static void CloseForQuit()
    {
        var inst = _instance;
        _instance = null;
        if (inst == null) return;
        inst._closingForQuit = true;
        try { inst.Close(); } catch { }
    }

    private static QuickAskWindow EnsureInstance()
    {
        if (_instance != null) return _instance;
        _instance = new QuickAskWindow();
        return _instance;
    }

    private QuickAskWindow()
    {
        Title = "Quick Ask — Hermes HQ";
        ExtendsContentIntoTitleBar = true;

        var layout = new Grid { Padding = new Thickness(14, 10, 14, 14), RowSpacing = 8 };
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // header
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // notice
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // attachments
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // input
        layout.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // reply card

        // Header bar (draggable strip + bot picker + quick tools)
        var header = new Grid { ColumnSpacing = 6 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        _botPicker = new ComboBox
        {
            MinWidth = 148,
            MaxWidth = 220,
            VerticalAlignment = VerticalAlignment.Center,
            FontSize = 12.5,
        };
        AutomationProperties.SetName(_botPicker, "Choose bot");
        _botPicker.SelectionChanged += OnBotSelectionChanged;

        var leftBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                new FontIcon { Glyph = "\uE945", FontSize = 14, Foreground = ThemeBrushes.Get("AccentTextFillColorPrimaryBrush") },
                _botPicker,
            },
        };
        header.Children.Add(leftBar);

        _dragBar = new Grid
        {
            Background = new SolidColorBrush(Colors.Transparent),
            MinHeight = 30,
        };
        Grid.SetColumn(_dragBar, 1);
        header.Children.Add(_dragBar);

        _captureBtn = MakeToolButton("\uE722", "Region Screenshot (Ctrl+Alt+S)", () => _ = CaptureRegionIntoOverlayAsync());
        _clipboardBtn = MakeToolButton("\uE77F", "Grab Clipboard (Image, File, or Text)", () => _ = GrabClipboardAsync());
        _newChatBtn = MakeToolButton("\uE710", "Start Fresh Quick Chat", ResetConversation);
        _popOutBtn = MakeToolButton("\uE8A7", "Open in Full Chat Window", OpenInMainWindow);
        _closeBtn = MakeToolButton("\uE711", "Hide Quick Ask (Esc)", HideOverlay);

        var rightBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 2,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { _captureBtn, _clipboardBtn, _newChatBtn, _popOutBtn, _closeBtn },
        };
        Grid.SetColumn(rightBar, 2);
        header.Children.Add(rightBar);

        Grid.SetRow(header, 0);
        layout.Children.Add(header);

        _noticeText = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            Visibility = Visibility.Collapsed,
        };
        Grid.SetRow(_noticeText, 1);
        layout.Children.Add(_noticeText);

        _attachmentsStrip = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Visibility = Visibility.Collapsed,
        };
        var attachScroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = _attachmentsStrip,
        };
        Grid.SetRow(attachScroll, 2);
        layout.Children.Add(attachScroll);

        // Input row
        var inputRow = new Grid { ColumnSpacing = 8 };
        inputRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        inputRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        _input = new TextBox
        {
            PlaceholderText = "Ask anything… (Enter to send, Shift+Enter for new line, Esc to hide)",
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 42,
            MaxHeight = 120,
            FontSize = 13.5,
        };
        ScrollViewer.SetVerticalScrollBarVisibility(_input, ScrollBarVisibility.Auto);
        AutomationProperties.SetName(_input, "Quick Ask message");
        _input.PreviewKeyDown += OnInputPreviewKeyDown;
        _input.Paste += OnInputPaste;
        _input.TextChanged += (_, _) => UpdateSendButtonState();
        inputRow.Children.Add(_input);

        _sendIcon = new FontIcon { Glyph = "\uE724", FontSize = 14 };
        _sendBtn = new Button
        {
            Style = ThemeBrushes.Res<Style>("AccentButtonStyle"),
            Content = _sendIcon,
            Width = 42,
            Height = 42,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(10),
            VerticalAlignment = VerticalAlignment.Bottom,
            IsEnabled = false,
        };
        ToolTipService.SetToolTip(_sendBtn, "Send (Enter)");
        AutomationProperties.SetName(_sendBtn, "Send Quick Ask");
        _sendBtn.Click += async (_, _) => await OnSendOrStopAsync();
        Grid.SetColumn(_sendBtn, 1);
        inputRow.Children.Add(_sendBtn);

        Grid.SetRow(inputRow, 3);
        layout.Children.Add(inputRow);

        // Streaming reply card (hidden until first send)
        _replyRing = new ProgressRing
        {
            Width = 14,
            Height = 14,
            IsActive = false,
            Visibility = Visibility.Collapsed,
            VerticalAlignment = VerticalAlignment.Center,
        };
        _replyStatus = new TextBlock
        {
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
        };

        _copyReplyBtn = MakeCompactActionButton("Copy", CopyReply);
        _openReplyChatBtn = MakeCompactActionButton("Open in Chat", OpenInMainWindow);

        var replyHeader = new Grid();
        replyHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        replyHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        replyHeader.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { _replyRing, _replyStatus },
        });
        var replyActions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            Children = { _copyReplyBtn, _openReplyChatBtn },
        };
        Grid.SetColumn(replyActions, 1);
        replyHeader.Children.Add(replyActions);

        _replyText = new TextBlock
        {
            FontSize = 13.5,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
        };
        _replyScroller = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = _replyText,
        };

        var replyGrid = new Grid { RowSpacing = 8 };
        replyGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        replyGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        replyGrid.Children.Add(replyHeader);
        Grid.SetRow(_replyScroller, 1);
        replyGrid.Children.Add(_replyScroller);

        _replyCard = new Border
        {
            Padding = new Thickness(12, 10, 12, 10),
            CornerRadius = new CornerRadius(10),
            BorderThickness = new Thickness(1),
            Background = ThemeBrushes.Get("HQSoftCardBrush"),
            BorderBrush = ThemeBrushes.Get("HQSoftCardStrokeBrush"),
            Visibility = Visibility.Collapsed,
            Child = replyGrid,
        };
        Grid.SetRow(_replyCard, 4);
        layout.Children.Add(_replyCard);

        _shellBorder = new Border
        {
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"),
            Child = layout,
        };
        _root.Children.Add(_shellBorder);
        _root.AllowDrop = true;
        _root.DragOver += OnDragOver;
        _root.Drop += OnDrop;
        _root.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                HideOverlay();
            }
        };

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

        ApplyThemeAndBackdrop();
        ThemeService.Changed += OnLookChanged;
        BackdropPrefs.Changed += OnLookChanged;
        AppState.ClientChanged += OnClientChanged;

        AppWindow.Closing += (_, e) =>
        {
            if (!_closingForQuit && !AppShutdown.Stopping)
            {
                e.Cancel = true;
                HideOverlay();
            }
        };

        Closed += (_, _) =>
        {
            ThemeService.Changed -= OnLookChanged;
            BackdropPrefs.Changed -= OnLookChanged;
            AppState.ClientChanged -= OnClientChanged;
            DetachSession();
            CleanTempDirs();
            if (_instance == this) _instance = null;
        };
    }

    private void ShowOverlay()
    {
        RefreshBots();
        PositionOnActiveDisplay(preservePositionIfVisible: _isVisible);
        AppWindow.Show(true);
        _isVisible = true;
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        GlobalHotkey.BringToFront(hwnd);
        Activate();
        DispatcherQueue.TryEnqueue(() =>
        {
            _input.Focus(FocusState.Programmatic);
            _input.SelectionStart = _input.Text.Length;
        });
    }

    private void HideOverlay()
    {
        _isVisible = false;
        try { AppWindow.Hide(); } catch { }
    }

    private void PositionOnActiveDisplay(bool preservePositionIfVisible)
    {
        try
        {
            var pt = PlaceWindow.GetCursorScreenPosition();
            var area = pt is { } cursor
                ? DisplayArea.GetFromPoint(cursor, DisplayAreaFallback.Primary)
                : DisplayArea.Primary;
            var work = area.WorkArea;
            var bounds = QuickAskLayout.ComputeBounds(
                work.X, work.Y, work.Width, work.Height,
                expanded: _expanded,
                hasAttachments: _pendingFiles.Count > 0);

            if (preservePositionIfVisible)
            {
                var curPos = AppWindow.Position;
                var curSize = AppWindow.Size;
                var w = Math.Max(curSize.Width, bounds.Width);
                var h = bounds.Height;
                var y = curPos.Y;
                if (y + h > work.Y + work.Height - QuickAskLayout.Margin)
                    y = Math.Max(work.Y + QuickAskLayout.Margin, work.Y + work.Height - h - QuickAskLayout.Margin);
                AppWindow.MoveAndResize(new RectInt32(curPos.X, y, w, h));
            }
            else
            {
                AppWindow.MoveAndResize(new RectInt32(bounds.X, bounds.Y, bounds.Width, bounds.Height));
            }
        }
        catch { }
    }

    private void RefreshBots()
    {
        var client = AppState.Client;
        var bots = client?.Bots ?? [];
        _bots = bots;

        _syncingBots = true;
        try
        {
            _botPicker.Items.Clear();
            if (bots.Count == 0)
            {
                _botPicker.Items.Add(new ComboBoxItem { Content = client == null ? "Not connected" : "Default", Tag = "default" });
                _botPicker.SelectedIndex = 0;
                if (client != null)
                {
                    _ = Task.Run(async () =>
                    {
                        try
                        {
                            await client.BotsAsync();
                            DispatcherQueue.TryEnqueue(RefreshBots);
                        }
                        catch { }
                    });
                }
                return;
            }

            var saved = FilePreferences.Shared.Get(BotPrefKey);
            var targetName = _activeBotName ?? saved;
            var selectedIdx = 0;
            for (var i = 0; i < bots.Count; i++)
            {
                var b = bots[i];
                _botPicker.Items.Add(new ComboBoxItem { Content = b.DisplayName, Tag = b.Name });
                if (!string.IsNullOrWhiteSpace(targetName) && string.Equals(b.Name, targetName, StringComparison.OrdinalIgnoreCase))
                    selectedIdx = i;
                else if (string.IsNullOrWhiteSpace(targetName) && b.IsDefault)
                    selectedIdx = i;
            }
            _botPicker.SelectedIndex = selectedIdx;
            _activeBotName = bots[selectedIdx].Name;
        }
        finally
        {
            _syncingBots = false;
        }
    }

    private void OnBotSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_syncingBots) return;
        if (_botPicker.SelectedItem is ComboBoxItem { Tag: string botName }
            && !string.Equals(botName, _activeBotName, StringComparison.OrdinalIgnoreCase))
        {
            _activeBotName = botName;
            FilePreferences.Shared.Set(BotPrefKey, botName);
            DetachSession();
            _replyCard.Visibility = Visibility.Collapsed;
            _expanded = false;
            PositionOnActiveDisplay(preservePositionIfVisible: _isVisible);
            UpdateSendButtonState();
        }
    }

    private void ResetConversation()
    {
        DetachSession();
        _forceNewChat = true;
        _replyCard.Visibility = Visibility.Collapsed;
        _replyText.Text = "";
        _replyStatus.Text = "";
        _noticeText.Visibility = Visibility.Collapsed;
        _expanded = false;
        PositionOnActiveDisplay(preservePositionIfVisible: _isVisible);
        UpdateSendButtonState();
        _input.Focus(FocusState.Programmatic);
    }

    private void OnInputPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Escape)
        {
            e.Handled = true;
            HideOverlay();
            return;
        }
        if (e.Key == VirtualKey.Enter)
        {
            var shift = (InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift) & CoreVirtualKeyStates.Down) != 0;
            if (!shift)
            {
                e.Handled = true;
                _ = OnSendOrStopAsync();
            }
        }
    }

    private void OnInputPaste(object sender, TextControlPasteEventArgs e)
    {
        try
        {
            var content = Clipboard.GetContent();
            var hasFiles = content.Contains(StandardDataFormats.StorageItems);
            var hasBitmap = !hasFiles && content.Contains(StandardDataFormats.Bitmap);
            var hasText = hasBitmap && content.Contains(StandardDataFormats.Text);
            if ((hasFiles || hasBitmap) && !hasText)
            {
                e.Handled = true;
                _ = GrabClipboardAsync();
            }
        }
        catch { }
    }

    private async Task OnSendOrStopAsync()
    {
        if (_activeSession is { Busy: true } busySession)
        {
            try { await busySession.StopAsync(); }
            catch (Exception ex) { AppLog.Error("quick-ask", ex); }
            return;
        }

        var text = _input.Text.Trim();
        if (text.Length == 0 && _pendingFiles.Count == 0) return;

        var client = AppState.Client;
        if (client == null)
        {
            ShowNotice("Connect to a gateway first.");
            return;
        }

        HideNotice();
        _expanded = true;
        _replyCard.Visibility = Visibility.Visible;
        _replyRing.IsActive = true;
        _replyRing.Visibility = Visibility.Visible;
        _replyStatus.Text = "Sending…";
        _replyText.Text = "";
        PositionOnActiveDisplay(preservePositionIfVisible: true);

        try
        {
            var bot = ResolveSelectedBot(client);
            var profile = bot?.Name ?? _activeBotName ?? "default";
            var title = bot?.DisplayName ?? profile;
            var session = await EnsureSessionAsync(client, bot, profile, title);
            if (session == null)
            {
                ShowNotice("Couldn't open a chat session for this bot.");
                return;
            }

            _baselineMessageCount = session.Messages.Count;
            _input.Text = "";
            var filesToSend = _pendingFiles.ToList();
            _pendingFiles.Clear();
            RenderAttachmentsStrip();
            UpdateSendButtonState();

            if (filesToSend.Count > 0)
            {
                var center = AttachmentsFeature.CenterFor(client);
                var problems = await center.AddPicksAsync(session.DraftScope, session.Profile, filesToSend);
                if (problems.Count > 0) ShowNotice(problems[0]);
                center.SetText(session.DraftScope, session.Profile, text);
                var (words, draftAttachments) = center.TakeForSend(session.DraftScope);
                if (draftAttachments.Count > 0)
                    await session.SendAsync(words, draftAttachments, center);
                else if (words.Length > 0)
                    await session.SendAsync(words);
            }
            else
            {
                await session.SendAsync(text);
            }

            RenderReplyFromSession();
        }
        catch (Exception ex)
        {
            AppLog.Error("quick-ask", ex);
            _replyRing.IsActive = false;
            _replyRing.Visibility = Visibility.Collapsed;
            _replyStatus.Text = "Couldn't send";
            ShowNotice(ex.Message);
        }
        finally
        {
            UpdateSendButtonState();
        }
    }

    private Bot? ResolveSelectedBot(HermesClient client)
    {
        var bots = client.Bots ?? _bots;
        if (bots.Count == 0) return null;
        if (!string.IsNullOrWhiteSpace(_activeBotName))
        {
            var match = bots.FirstOrDefault(b => string.Equals(b.Name, _activeBotName, StringComparison.OrdinalIgnoreCase));
            if (match != null) return match;
        }
        return bots.FirstOrDefault(b => b.IsDefault) ?? bots[0];
    }

    private async Task<ChatSession?> EnsureSessionAsync(HermesClient client, Bot? bot, string profile, string title)
    {
        if (_activeSession != null && !_forceNewChat
            && ReferenceEquals(_activeSession.Client, client)
            && string.Equals(_activeSession.Profile, profile, StringComparison.OrdinalIgnoreCase))
        {
            return _activeSession;
        }

        DetachSession();
        string storedId;
        if (_forceNewChat || bot == null)
        {
            _forceNewChat = false;
            var made = await Hermes.Core.Settings.SessionCreate.CallAsync(
                client.Rpc.RequestAsync,
                new JsonObject { ["profile"] = profile, ["title"] = "Quick Ask" },
                profile,
                TimeSpan.FromSeconds(30));
            storedId = made.Text("stored_session_id") ?? made.Text("session_id") ?? "";
            if (string.IsNullOrEmpty(storedId)) return null;
            title = "Quick Ask";
        }
        else
        {
            storedId = await client.BotChatIdAsync(bot);
        }

        var openExisting = QuickActionsFeature.FindOpenChat(profile, storedId);
        if (openExisting != null)
        {
            _activeSession = openExisting.Session;
            _ownsSession = false;
        }
        else
        {
            var created = client.OpenChat(profile, storedId, title);
            _activeSession = created;
            _ownsSession = true;
            await created.OpenAsync();
        }

        _activeSessionTitle = title;
        _activeSession.Changed += OnSessionChanged;
        _activeSession.RunningChanged += OnSessionRunningChanged;
        return _activeSession;
    }

    private void OnSessionChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(RenderReplyFromSession);
    }

    private void OnSessionRunningChanged(bool _)
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            RenderReplyFromSession();
            UpdateSendButtonState();
        });
    }

    private void RenderReplyFromSession()
    {
        if (_activeSession == null || AppShutdown.Stopping) return;
        var state = QuickAskTranscript.ExtractReply(_activeSession.Messages, _baselineMessageCount, _activeSession.Busy);

        _replyRing.IsActive = state.IsStreaming;
        _replyRing.Visibility = state.IsStreaming ? Visibility.Visible : Visibility.Collapsed;
        _replyStatus.Text = state.Status ?? (state.HasReply ? "Done" : "");
        _replyText.Text = state.Text.Length > 0 ? state.Text : (state.Error ?? "");
        _copyReplyBtn.IsEnabled = state.Text.Length > 0;

        if (state.HasReply || state.IsStreaming)
        {
            if (!_expanded)
            {
                _expanded = true;
                PositionOnActiveDisplay(preservePositionIfVisible: true);
            }
            _replyCard.Visibility = Visibility.Visible;
            _replyScroller.ChangeView(null, _replyScroller.ScrollableHeight, null, disableAnimation: true);
        }
        UpdateSendButtonState();
    }

    private void UpdateSendButtonState()
    {
        var busy = _activeSession?.Busy == true;
        _sendIcon.Glyph = busy ? "\uE71A" : "\uE724";
        ToolTipService.SetToolTip(_sendBtn, busy ? "Stop reply" : "Send (Enter)");
        _sendBtn.IsEnabled = busy || !string.IsNullOrWhiteSpace(_input.Text) || _pendingFiles.Count > 0;
    }

    private async Task CaptureRegionIntoOverlayAsync()
    {
        HideOverlay();
        await Task.Delay(140);
        var pngPath = await RegionCaptureWindow.CaptureRegionAsync();
        if (!string.IsNullOrWhiteSpace(pngPath))
            AddPendingFile(pngPath, PickSource.Clipboard);
        ShowOverlay();
    }

    private async Task GrabClipboardAsync()
    {
        var res = await ScreenRegionCapture.CaptureClipboardAsync();
        if (!string.IsNullOrWhiteSpace(res.TempDirToClean))
            _tempDirs.Add(res.TempDirToClean);

        if (res.Files.Count > 0)
        {
            HideNotice();
            foreach (var f in res.Files)
                _pendingFiles.Add(f);
            RenderAttachmentsStrip();
            UpdateSendButtonState();
            PositionOnActiveDisplay(preservePositionIfVisible: _isVisible);
            return;
        }

        if (!string.IsNullOrWhiteSpace(res.Text))
        {
            HideNotice();
            var existing = _input.Text;
            _input.Text = string.IsNullOrWhiteSpace(existing) ? res.Text : $"{existing}\n{res.Text}";
            _input.SelectionStart = _input.Text.Length;
            _input.Focus(FocusState.Programmatic);
            UpdateSendButtonState();
            return;
        }

        if (!string.IsNullOrWhiteSpace(res.Note))
            ShowNotice(res.Note);
    }

    private void AddPendingFile(string filePath, PickSource source)
    {
        var dir = Path.GetDirectoryName(filePath);
        if (!string.IsNullOrEmpty(dir) && (Path.GetFileName(dir).StartsWith("HQNCapture-", StringComparison.Ordinal)
            || Path.GetFileName(dir).StartsWith("HQNClip-", StringComparison.Ordinal)))
        {
            _tempDirs.Add(dir);
        }
        _pendingFiles.Add(new PickedItem(filePath, Path.GetFileName(filePath), source));
        RenderAttachmentsStrip();
        UpdateSendButtonState();
    }

    private void RenderAttachmentsStrip()
    {
        _attachmentsStrip.Children.Clear();
        if (_pendingFiles.Count == 0)
        {
            _attachmentsStrip.Visibility = Visibility.Collapsed;
            return;
        }

        _attachmentsStrip.Visibility = Visibility.Visible;
        for (var i = 0; i < _pendingFiles.Count; i++)
        {
            var idx = i;
            var item = _pendingFiles[idx];
            var remove = new Button
            {
                Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
                Content = new FontIcon { Glyph = "\uE711", FontSize = 10 },
                Padding = new Thickness(4, 2, 4, 2),
                MinWidth = 20,
                MinHeight = 20,
            };
            AutomationProperties.SetName(remove, $"Remove {item.Name}");
            remove.Click += (_, _) =>
            {
                if (idx < _pendingFiles.Count) _pendingFiles.RemoveAt(idx);
                RenderAttachmentsStrip();
                UpdateSendButtonState();
            };

            var chip = new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(8, 3, 4, 3),
                BorderThickness = new Thickness(1),
                Background = ThemeBrushes.Get("HQSoftCardBrush"),
                BorderBrush = ThemeBrushes.Get("HQSoftCardStrokeBrush"),
                Child = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 6,
                    VerticalAlignment = VerticalAlignment.Center,
                    Children =
                    {
                        new FontIcon { Glyph = MediaKinds.Kind(item.Name) == MediaKind.Image ? "\uEB9F" : "\uE8A5", FontSize = 12 },
                        new TextBlock { Text = item.Name, FontSize = 12, MaxWidth = 150, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center },
                        remove,
                    },
                },
            };
            _attachmentsStrip.Children.Add(chip);
        }
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        try
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            e.Handled = true;
            e.AcceptedOperation = DataPackageOperation.Copy;
            e.DragUIOverride.Caption = "Attach to Quick Ask";
            e.DragUIOverride.IsCaptionVisible = true;
        }
        catch { }
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        try
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            e.Handled = true;
            var deferral = e.GetDeferral();
            try
            {
                var items = await e.DataView.GetStorageItemsAsync();
                foreach (var file in items.OfType<StorageFile>())
                {
                    if (!string.IsNullOrEmpty(file.Path))
                        _pendingFiles.Add(new PickedItem(file.Path, file.Name, PickSource.File));
                }
                RenderAttachmentsStrip();
                UpdateSendButtonState();
                PositionOnActiveDisplay(preservePositionIfVisible: _isVisible);
            }
            finally { deferral.Complete(); }
        }
        catch (Exception ex) { AppLog.Error("quick-ask", ex); }
    }

    private void CopyReply()
    {
        if (string.IsNullOrEmpty(_replyText.Text)) return;
        try
        {
            var pkg = new DataPackage();
            pkg.SetText(_replyText.Text);
            Clipboard.SetContent(pkg);
            ShowNotice("Copied reply to clipboard.");
        }
        catch { }
    }

    private void OpenInMainWindow()
    {
        var session = _activeSession;
        var title = _activeSessionTitle ?? _activeBotName ?? "Chat";
        HideOverlay();
        App.Window?.SummonToFront();
        if (session != null)
        {
            Navigator.Go(new ChatDestination(session.Profile, session.StoredId, title));
        }
    }

    private void ShowNotice(string text)
    {
        _noticeText.Text = text;
        _noticeText.Visibility = Visibility.Visible;
    }

    private void HideNotice()
    {
        _noticeText.Text = "";
        _noticeText.Visibility = Visibility.Collapsed;
    }

    private void OnClientChanged(HermesClient? _)
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            DetachSession();
            RefreshBots();
        });
    }

    private void OnLookChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue.TryEnqueue(ApplyThemeAndBackdrop);
    }

    private void ApplyThemeAndBackdrop()
    {
        _root.RequestedTheme = ThemeService.Dark ? ElementTheme.Dark : ElementTheme.Light;
        GlassShell.ApplyWindowBackdrop(this, _root);
        _root.Background = BackdropPainter.CreateBrush(BackdropPlace.App) ?? ThemeBrushes.Get("HQPageBrush");
        _replyCard.Background = ThemeBrushes.Get("HQSoftCardBrush");
        _replyCard.BorderBrush = ThemeBrushes.Get("HQSoftCardStrokeBrush");
    }

    private void DetachSession()
    {
        if (_activeSession == null) return;
        var prev = _activeSession;
        var owned = _ownsSession;
        _activeSession = null;
        _ownsSession = false;
        prev.Changed -= OnSessionChanged;
        prev.RunningChanged -= OnSessionRunningChanged;
        if (owned) _ = prev.DisposeAsync();
    }

    private void CleanTempDirs()
    {
        foreach (var dir in _tempDirs)
        {
            try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); }
            catch { }
        }
        _tempDirs.Clear();
    }

    private static Button MakeToolButton(string glyph, string tooltip, Action onClick)
    {
        var btn = new Button
        {
            Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
            Width = 30,
            Height = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(7),
            Content = new FontIcon { Glyph = glyph, FontSize = 13 },
        };
        ToolTipService.SetToolTip(btn, tooltip);
        AutomationProperties.SetName(btn, tooltip);
        btn.Click += (_, _) => onClick();
        return btn;
    }

    private static Button MakeCompactActionButton(string label, Action onClick)
    {
        var btn = new Button
        {
            Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
            Padding = new Thickness(8, 3, 8, 3),
            FontSize = 11.5,
            Content = label,
        };
        btn.Click += (_, _) => onClick();
        return btn;
    }
}
