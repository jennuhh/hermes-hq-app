using Hermes.Core.Chat;
using Hermes.Core.Coding;
using Hermes.Core.Model;
using Hermes.Core.Net;
using Hermes.Core.Sessions;
using Hermes.Core.Settings;
using HermesHQ.Services;
using HermesHQ.Shell;
using HermesHQ.ViewModels;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;

namespace HermesHQ.Pages;

/// One chat. Enter sends, Shift+Enter adds a line, Esc stops a reply. Scrolling near the top reads older history.
public sealed partial class ChatPage : Page
{
    private ScrollViewer? _scroller;
    private bool _loadingOlder;
    private readonly ChatScrollPolicy _scrollPolicy = new();
    private bool _stickToEnd
    {
        get => _scrollPolicy.StickToEnd;
        set => _scrollPolicy.SetStickToEnd(value);
    }
    private readonly PointerEventHandler _messagesWheelHandler;
    private readonly PointerEventHandler _scrollerPressHandler;
    private string? _statusOverride; // a feature's words over "Replying…" (Waiting for your approval)
    private string? _dismissedCodeMessageId; // verification-code banner dismissed/sent for this assistant message id
    private ChatProjectBadge? _projectBadge;
    private bool _wasViewOnly;
    private bool _glassActive;
    private bool _composerFocused;

    private readonly Features.Composer.DirectComposerFit _composerFit;

    internal event Action? StartChanged;
    internal Grid StartFooterHost => StartFooter;
    internal bool StartInProject => _projectBadge != null;
    internal bool CanStart(ChatContext opening) =>
        Owns(opening) && !AppShutdown.Stopping && CurrentViewOnlyReason() == null &&
        _editBanner == null && _sendOverride == null && !SessionStripRules.IsTaskChatTitle(ChatTitle) &&
        Composer.IsEnabled && !Composer.IsReadOnly;

    // Keep focus, selection, keyboard accelerators and feature attachments on the same composer.
    internal void FitStartComposer(bool ready, bool center)
    {
        // Constrain the width independently of available height. Wrapping a long draft changes
        // the free height and must not cause an endless cycle between two composer widths.
        var width = ready ? ChatStart.MaxWidth + 24 : 900;
        if (ComposerHost.MaxWidth != width) ComposerHost.MaxWidth = width;
        if (center == (StartFooter.Visibility == Visibility.Visible)) return;
        StartSpace.Height = center ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        StartFooter.MaxWidth = ChatStart.MaxWidth;
        StartFooter.Visibility = center ? Visibility.Visible : Visibility.Collapsed;
    }

    public ChatPage()
    {
        InitializeComponent();
        SessionStripRules.Store ??= Features.Transcript.FilePreferences.Shared;
        _composerFit = new(ComposerRow, ComposerMetrics, Composer, ComposerModel);
        Composer.GotFocus += (_, _) => { App.Window?.DismissToolTips(); _composerFocused = true; UpdateComposerFocusBorder(); };
        Composer.LostFocus += (_, _) => { _composerFocused = false; UpdateComposerFocusBorder(); };
        SendButton.ContextRequested += (_, e) =>
        {
            if (_vm?.Session is not { } session || !CanSend() || CurrentViewOnlyReason() != null
                || _sendOverride != null || _context?.HasDraftContent.Any(has => has()) == true) return;
            e.Handled = Features.Composer.SendModeMenu.Show(SendButton, session, Composer.Text, () =>
            {
                if (_vm?.Session == session) Send();
            });
        };
        SessionTabs.OpenAllChatsRequested += OpenInspectorChats;
        SizeChanged += (_, _) => FitInspector();
        SessionTabs.NewChatRequested += StartNewChatFromStrip;
        CodeBanner.SendRequested += OnVerificationCodeSend;
        CodeBanner.DismissRequested += OnVerificationCodeDismiss;
        _messagesWheelHandler = OnMessagesPointerWheelChanged;
        _scrollerPressHandler = OnScrollerPointerPressed;
        Loaded += (_, _) =>
        {
            ApplyLook();
            Features.Settings.ThemeService.Changed -= ApplyLook;
            Features.Settings.ThemeService.Changed += ApplyLook;
            Hermes.Core.Settings.BackdropPrefs.Changed -= ApplyLook;
            Hermes.Core.Settings.BackdropPrefs.Changed += ApplyLook;
            Hermes.Core.Settings.BotVisualPrefs.Changed -= OnBotVisualChanged;
            Hermes.Core.Settings.BotVisualPrefs.Changed += OnBotVisualChanged;
            Messages.RemoveHandler(UIElement.PointerWheelChangedEvent, _messagesWheelHandler);
            Messages.AddHandler(UIElement.PointerWheelChangedEvent, _messagesWheelHandler, true);
            Messages.PreviewKeyDown -= OnMessagesPreviewKeyDown;
            Messages.PreviewKeyDown += OnMessagesPreviewKeyDown;
        };
        Unloaded += (_, _) =>
        {
            Features.Settings.ThemeService.Changed -= ApplyLook;
            Hermes.Core.Settings.BackdropPrefs.Changed -= ApplyLook;
            Hermes.Core.Settings.BotVisualPrefs.Changed -= OnBotVisualChanged;
            Messages.RemoveHandler(UIElement.PointerWheelChangedEvent, _messagesWheelHandler);
            Messages.PreviewKeyDown -= OnMessagesPreviewKeyDown;
            UnhookScroller();
        };
    }

    private void ApplyLook()
    {
        var state = Features.Settings.ThemeService.State;
        var dark = Features.Settings.ThemeService.Dark;
        var appBackdrop = Features.Settings.BackdropPainter.Prefs.Load(BackdropPlace.App);
        var chatBackdrop = Features.Settings.BackdropPainter.Prefs.Load(BackdropPlace.Chats);
        var hasChatBackdrop = chatBackdrop.EffectiveSource(appBackdrop) != null;
        var glass = !state.DesktopLook
            && !Features.Settings.ThemeService.SystemHighContrast
            && !GlassShell.SystemReduceTransparency
            && state.AppliedBubbleStyle == BubbleStyle.Glass
            && hasChatBackdrop;
        _glassActive = glass;

        if (glass)
        {
            HeaderBar.BorderThickness = new Thickness(0, 0, 0, 1);
            HeaderBar.Background = LiquidGlass.SoftHeaderBrush(dark);
            HeaderBar.BorderBrush = LiquidGlass.SoftDividerBrush(dark);
            TitleText.Foreground = new SolidColorBrush(Features.Settings.ThemeService.ToColor(
                dark ? Rgba.Hex(0xF0E9FA) : Rgba.Hex(0x342A4A)));

            Composer.UseSystemFocusVisuals = false;
            _composerFocused = Composer.FocusState != FocusState.Unfocused;
            ComposerBox.CornerRadius = new CornerRadius(26);
            ComposerBox.Padding = new Thickness(12, 7, 10, 7);
            ComposerBox.Background = LiquidGlass.BackdropBrush(LiquidGlassKind.Composer, dark);
            UpdateComposerFocusBorder();
            ComposerBox.Shadow = new ThemeShadow();
            ComposerBox.Translation = new System.Numerics.Vector3(0, 0, 22);

            ComposerModel.Background = LiquidGlass.InnerGlassBrush(dark, accent: true);
            ComposerModel.BorderBrush = LiquidGlass.BubbleRimBrush(dark, mine: true);
            ComposerModel.BorderThickness = new Thickness(1.0);
            ComposerModel.CornerRadius = new CornerRadius(16);
            ComposerModel.Padding = new Thickness(12, 5, 12, 5);
            ComposerModel.Shadow = null;
            ComposerModel.Translation = default;
            ComposerModel.Foreground = new SolidColorBrush(Features.Settings.ThemeService.ToColor(
                dark ? Rgba.Hex(0xEAE2FF) : Rgba.Hex(0x3D2E60)));
            ComposerModel.Resources["ButtonBackgroundPointerOver"] = new SolidColorBrush(Features.Settings.ThemeService.ToColor(
                dark ? Rgba.Hex(0x6D56AD, 0.46) : Rgba.Hex(0xDFD0FD, 0.56)));
            ComposerModel.Resources["ButtonBackgroundPressed"] = new SolidColorBrush(Features.Settings.ThemeService.ToColor(
                dark ? Rgba.Hex(0x523E8A, 0.54) : Rgba.Hex(0xCEBAFA, 0.62)));
            ComposerModel.Resources["ButtonBorderBrushPointerOver"] = LiquidGlass.BubbleRimBrush(dark, mine: true);
            ComposerModel.Resources["ButtonBorderBrushPressed"] = LiquidGlass.BubbleRimBrush(dark, mine: true);
            LiquidGlass.AttachSpring(ComposerModel, 1.035f, 0.95f);

            SendButton.Background = new SolidColorBrush(Features.Settings.ThemeService.ToColor(
                dark ? Rgba.Hex(0xA98CE8) : Rgba.Hex(0x9578D6)));
            SendButton.BorderBrush = LiquidGlass.PrismaticRimBrush(dark, accent: true);
            SendButton.BorderThickness = new Thickness(1);
            SendButton.Shadow = new ThemeShadow();
            SendButton.Translation = new System.Numerics.Vector3(0, 0, 10);
            LiquidGlass.AttachSpring(SendButton, 1.06f, 0.92f);
        }
        else
        {
            HeaderBar.BorderThickness = new Thickness(0, 0, 0, 1);
            HeaderBar.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            HeaderBar.BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush");
            TitleText.ClearValue(TextBlock.ForegroundProperty);

            Composer.UseSystemFocusVisuals = true;
            ComposerBox.CornerRadius = new CornerRadius(state.DesktopLook
                ? state.ShapeRadius(ShapeRole.Field, 18)
                : 20);
            ComposerBox.Padding = new Thickness(8, 4, 6, 4);
            ComposerBox.BorderThickness = new Thickness(1);
            ComposerBox.Background = ThemeBrushes.Get("ControlFillColorDefaultBrush");
            ComposerBox.BorderBrush = ThemeBrushes.Get("ControlStrokeColorDefaultBrush");
            ComposerBox.Shadow = null;
            ComposerBox.Translation = default;

            ComposerModel.Background = ThemeBrushes.Get("SubtleFillColorSecondaryBrush");
            ComposerModel.BorderThickness = new Thickness(0);
            ComposerModel.CornerRadius = new CornerRadius(14);
            ComposerModel.Padding = new Thickness(10, 4, 10, 4);
            ComposerModel.Shadow = null;
            ComposerModel.Translation = default;
            ComposerModel.ClearValue(Control.BorderBrushProperty);
            ComposerModel.ClearValue(Control.ForegroundProperty);
            ComposerModel.Resources.Remove("ButtonBackgroundPointerOver");
            ComposerModel.Resources.Remove("ButtonBackgroundPressed");
            ComposerModel.Resources.Remove("ButtonBorderBrushPointerOver");
            ComposerModel.Resources.Remove("ButtonBorderBrushPressed");

            SendButton.ClearValue(Control.BackgroundProperty);
            SendButton.ClearValue(Control.BorderBrushProperty);
            SendButton.ClearValue(Control.BorderThicknessProperty);
            SendButton.Shadow = null;
            SendButton.Translation = default;
        }

        Background = Features.Settings.BackdropPainter.CreateBrush(BackdropPlace.Chats, _context?.Session.Profile)
            ?? new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        UpdateProjectSubtitle(force: true);
    }

    private void OnBotVisualChanged(string profile)
    {
        if (_context == null || string.Equals(_context.Session.Profile, profile, StringComparison.OrdinalIgnoreCase))
            DispatcherQueue.TryEnqueue(ApplyLook);
    }

    private void UpdateComposerFocusBorder()
    {
        if (!_glassActive) return;
        var dark = Features.Settings.ThemeService.Dark;
        ComposerBox.BorderBrush = _composerFocused
            ? LiquidGlass.FocusRimBrush(dark)
            : LiquidGlass.PrismaticRimBrush(dark, accent: true);
        ComposerBox.BorderThickness = new Thickness(_composerFocused ? 1.35 : 1.1);
    }

    private void ComposerModel_Click(object sender, RoutedEventArgs e) => _context?.OpenModelPicker?.Invoke();

    public int MessageCount => _vm?.Items.Count ?? 0;
    public bool IsBusy => _vm?.Busy == true;
    internal bool HasActiveTurn => _vm?.Busy == true || _context?.Session.ExternalWorking == true;
    /// The open chat's stored id and title (the screenshot walks check `/new` put a new chat in this one's place).
    public string? StoredId { get; private set; }
    public string? ChatTitle { get; private set; }
    internal static event Action<string, string, string>? SessionIdRotated;
    internal void FollowCompactedId(string resolvedId) => _context?.Session.AdoptCompactedId(resolvedId);
    /// The chat's folder as its resume info and `session.info` give it (the Mac's `LiveChatSession.workingDirectory`);
    /// null until known. New Chat Here starts in the project holding it (Hermes.Core.Shell.NewChatHere).
    public string? LiveCwd => _context?.Session.Cwd;
    public void AutomationSend(string text) { Composer.Text = text; Send(); }

    protected override async void OnNavigatedTo(NavigationEventArgs e)
    {
        if (e.Parameter is not Args args || AppState.Client is not { } client)
        {
            LoadingRing.IsActive = false;
            return;
        }
        try
        {
            _statusOverride = null;
            _dismissedCodeMessageId = null;
            _projectBadge = null;
            _scrollPolicy.SetStickToEnd(true);
            CodeBanner.Hide();
            StoredId = args.StoredId;
            ChatTitle = args.Title;
            TitleText.Text = args.Title.ToUpperInvariant();
            ShowHeaderFace(args);
            _composerFit.SetTitle(args.Title);
            _composerFit.SetModel(null);
            var session = client.OpenChat(args.Profile, args.StoredId, args.Title);
            WirePendingDraftScope(session, args);
            var vm = new ChatViewModel(session, DispatcherQueue);
            var opening = new ChatContext
            {
                Session = session, Page = this, Shelf = Shelf, ComposerLeading = ComposerLeading,
                ComposerTrailing = ComposerTrailing, Dock = Dock, MoreMenu = MoreMenu, HeaderTrailing = HeaderTrailing, Inspector = Inspector,
                ShowInspector = ShowInspector, IsInspectorShown = () => InspectorShown, IsBotChat = args.BotChat, Composer = Composer,
                TranscriptFooter = TranscriptFooter, TranscriptOverlay = TranscriptOverlay, TopBanner = TopBanner, Transcript = Messages, TranscriptEmpty = TranscriptEmpty,
                RowCount = () => vm.Items.Count, HasHiddenRows = () => session.HasOlder,
                SetStatus = s => { if (_vm == vm) { _statusOverride = s; UpdateComposer(); } },
            };
            AttachOpening(opening, vm, args);
            opening.SetModelChip = name => { if (Owns(opening)) _composerFit.SetModel(name); };
            opening.RefreshComposer = () => { if (Owns(opening)) UpdateComposer(); };
            opening.Submit = () => { if (Owns(opening)) Send(); };
            var dockChange = Dock.RegisterPropertyChangedCallback(ContentControl.ContentProperty, (_, _) =>
            {
                if (!Owns(opening)) return;
                var docked = Dock.Content != null;
                Dock.Visibility = docked ? Visibility.Visible : Visibility.Collapsed;
                ComposerBox.Visibility = docked ? Visibility.Collapsed : Visibility.Visible;
                StartChanged?.Invoke();
                UpdateVerificationCodeBanner();
            });
            opening.Closed += () => Dock.UnregisterPropertyChangedCallback(ContentControl.ContentProperty, dockChange);
            foreach (var hook in ChatExtensions.OnOpen)
            {
                if (!Owns(opening)) return;
                try { hook(opening); }
                catch (Exception x) { AppLog.Error("chat-extension", x); }
            }
            if (!Owns(opening)) return;
            if (Features.Transcript.ChatInspector.FromView(Inspector.Content) is { } inspector)
            {
                inspector.IsBotChat = args.BotChat;
                inspector.HideRequested += () => ShowInspector(false);
                inspector.WidthChanged += FitInspector;
                opening.Closed += () => inspector.WidthChanged -= FitInspector;
            }
            MoreButton.Visibility = MoreMenu.Items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            InspectorToggle.Visibility = Inspector.Content != null ? Visibility.Visible : Visibility.Collapsed;

            // [mac-session-tabs] Configure the in-chat session strip and keep it + the project subtitle synced with ListsHub and live session info.
            var isTaskChat = SessionStripRules.IsTaskChatTitle(args.Title);
            SessionTabs.Configure(args.Profile, args.StoredId, args.BotChat, isTaskChat: isTaskChat, isGroupRoom: false);
            UpdateProjectSubtitle(force: true);
            UpdateVerificationCodeBanner();

            var hub = Features.Bots.ListsHub.Current;
            var codingStore = Features.Coding.CodingFeature.GetStore();
            void OnListsChanged()
            {
                if (AppShutdown.Stopping || !Owns(opening)) return;
                SessionTabs.Refresh();
                UpdateProjectSubtitle();
            }
            void OnCodingChanged() => DispatcherQueue.TryEnqueue(() =>
            {
                if (AppShutdown.Stopping || !Owns(opening)) return;
                UpdateProjectSubtitle(force: true);
            });
            void OnInfoChanged(System.Text.Json.Nodes.JsonNode _) => DispatcherQueue.TryEnqueue(() =>
            {
                if (AppShutdown.Stopping || !Owns(opening)) return;
                SyncPendingScopeFromCwd(session);
                UpdateProjectSubtitle();
            });
            void OnStoredIdResolved(string from, string resolved) => DispatcherQueue.TryEnqueue(() =>
            {
                if (AppShutdown.Stopping || !Owns(opening)) return;
                StoredId = resolved;
                SessionTabs.Configure(args.Profile, resolved, args.BotChat, isTaskChat: SessionStripRules.IsTaskChatTitle(ChatTitle), isGroupRoom: false);
                UpdateProjectSubtitle();
                SessionIdRotated?.Invoke(args.Profile, from, resolved);
            });
            void OnTranscriptChanged()
            {
                if (AppShutdown.Stopping || !Owns(opening)) return;
                UpdateVerificationCodeBanner();
            }
            void OnItemsMutating() => _scrollPolicy.NoteCollectionMutating(DateTimeOffset.UtcNow);
            if (hub != null) hub.Changed += OnListsChanged;
            codingStore.Changed += OnCodingChanged;
            session.InfoChanged += OnInfoChanged;
            session.StoredIdResolved += OnStoredIdResolved;
            opening.TranscriptChanged += OnTranscriptChanged;
            vm.ItemsMutating += OnItemsMutating;
            opening.Closed += () =>
            {
                if (hub != null) hub.Changed -= OnListsChanged;
                codingStore.Changed -= OnCodingChanged;
                session.InfoChanged -= OnInfoChanged;
                session.StoredIdResolved -= OnStoredIdResolved;
                opening.TranscriptChanged -= OnTranscriptChanged;
                vm.ItemsMutating -= OnItemsMutating;
            };

            Messages.ItemsSource = vm.Items;
            void MessagesLoaded(object sender, RoutedEventArgs e) { if (Owns(opening)) HookScroller(); }
            Messages.Loaded += MessagesLoaded;
            opening.Closed += () => Messages.Loaded -= MessagesLoaded;
            ShowPendingNotice();   // [chat actions] a branch opens saying "Branched into a new chat."
            if (args.Draft.Length > 0)   // [composer] /new's words, after the features hooked the box (its drawers see them)
            {
                Composer.Text = args.Draft;
                Composer.SelectionStart = args.Draft.Length;
            }
            // The message box has the keyboard as the chat opens. Before the page is in the window (a chat opened as a sheet
            // closes: New Chat With…) the focus doesn't take, so it is given again once the page has loaded.
            if (Composer.Focus(FocusState.Programmatic))
            {
                App.Window?.DismissToolTips();
            }
            else
            {
                void Again(object sender, RoutedEventArgs _)
                {
                    Loaded -= Again;
                    if (Owns(opening))
                    {
                        Composer.Focus(FocusState.Programmatic);
                        App.Window?.DismissToolTips();
                    }
                }
                Loaded += Again;
                opening.Closed += () => Loaded -= Again;
            }
            if (Owns(opening)) await FinishOpeningAsync(opening, vm, args);
        }
        catch (Exception ex) { AppLog.Error("chat", ex); LoadingRing.IsActive = false; }
    }

    /// 363ae6c33 (#613): freshly started listed sessions keep a deterministic `PendingScope` before `ChatExtensions.OnOpen`
    /// attaches `ChatAttachments`, so unsent drafts survive switching bots even when `session.create` assigns a fresh id.
    private static void WirePendingDraftScope(ChatSession session, Args args)
    {
        if (args.BotChat) return;
        if (!StartedChats.Take(args.Profile, args.StoredId)) return;
        // Re-note so `ChatSession.OpenAsync` still treats this first open as fresh (skips 404 REST history).
        StartedChats.Note(args.Profile, args.StoredId);
        var folder = Features.Bots.ListsHub.Current?.Sessions.Row(args.Profile, args.StoredId)?.Cwd;
        session.StartsNew = true;
        session.ListsWhenStarted = true;
        session.PendingScope = ChatSession.MakePendingScope(folder);
    }

    /// Refines `PendingScope` once `session.resume` / `session.info` supplies a folder for a still-empty new chat (#613).
    private void SyncPendingScopeFromCwd(ChatSession session)
    {
        if (!session.StartsNew || !session.ListsWhenStarted || session.Messages.Count > 0 || session.Busy || session.HasQueuedMessages)
            return;
        var nextScope = ChatSession.MakePendingScope(session.Cwd);
        if (nextScope == session.PendingScope) return;
        var before = session.DraftScope;
        session.PendingScope = nextScope;
        var after = session.DraftScope;
        if (before == after) return;
        var center = Features.Attachments.AttachmentsFeature.CenterFor(session.Client);
        var existing = center.GetDraft(after);
        if (Composer.Text.Length == 0 && existing.Text.Length > 0)
        {
            Composer.Text = existing.Text;
            Composer.SelectionStart = existing.Text.Length;
        }
        else
        {
            center.MoveDraft(before, after);
        }
    }

    /// Opens Inspector › Chats when the user clicks "All N" in `SessionStrip`.
    private void OpenInspectorChats()
    {
        ShowInspector(true);
        Features.Transcript.ChatInspector.FromView(Inspector.Content)?.OpenChats();
    }

    /// Starts a new chat with the current bot (in the current project's folder when applicable) from the strip's "+".
    private async void StartNewChatFromStrip()
    {
        try
        {
            if (_context is not { } ctx || Features.Bots.ListsHub.Current is not { } hub) return;
            var profile = ctx.Session.Profile;
            string? folder = null;
            if (!ctx.IsBotChat)
            {
                var cwd = ctx.Session.Cwd ?? hub.Sessions.Row(profile, ctx.Session.StoredId)?.Cwd;
                if (hub.Sessions.ProjectsByProfile.TryGetValue(profile, out var projects)
                    && SessionProject.OwnerOf(cwd, projects) is { } ownerId)
                {
                    folder = projects.FirstOrDefault(p => p.Id == ownerId)?.Root;
                }
            }
            string? id = null;
            await Features.Bots.Prompts.RunAsync(XamlRoot, "Couldn’t Start a New Chat", async () => id = await hub.Sessions.NewChatAsync(profile, folder));
            if (id != null) Navigator.Go(new ChatDestination(profile, id, "New Chat"));
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            AppLog.Note("chatui", $"start new chat failed: {ex.GetType().Name}");
        }
    }

    /// [new-chat-project] 643492b44: resolves and renders the project subtitle (emoji or colored folder glyph + project
    /// name) ahead of the header status text for non-BotChat project sessions (both empty New Chat and populated chats).
    private void UpdateProjectSubtitle(bool force = false)
    {
        ChatProjectBadge? next = null;
        if (_context is { } ctx && Features.Bots.ListsHub.Current is { } hub)
        {
            var session = ctx.Session;
            var isBotChat = ctx.IsBotChat || session.Title == Bot.BotChatTitle;
            var isTaskChat = SessionStripRules.IsTaskChatTitle(ChatTitle ?? session.Title);
            var cwd = session.Cwd ?? hub.Sessions.Row(session.Profile, session.StoredId)?.Cwd;
            var codingStore = Features.Coding.CodingFeature.GetStore();
            next = SessionStripRules.ResolveProjectBadge(
                session.Profile,
                cwd,
                hub.Sessions.ProjectsByProfile,
                hub.Sessions.ProjectEntries(),
                isBotChat: isBotChat,
                isTaskChat: isTaskChat,
                isGroupRoom: false,
                lookFor: key =>
                {
                    var look = codingStore.SettingsFor(key).Look;
                    return (look.Emoji, look.Color);
                });
        }

        if (!force && next == _projectBadge)
        {
            UpdateSubtitleSeparator();
            return;
        }
        _projectBadge = next;
        StartChanged?.Invoke();

        if (next == null)
        {
            ProjectSubtitle.Visibility = Visibility.Collapsed;
            ProjectEmoji.Visibility = Visibility.Collapsed;
            ProjectFolderIcon.Visibility = Visibility.Collapsed;
            UpdateSubtitleSeparator();
            return;
        }

        ProjectSubtitle.Visibility = Visibility.Visible;
        ProjectNameText.Text = next.Name;
        AutomationProperties.SetName(ProjectSubtitle, $"Project: {next.Name}");

        if (!string.IsNullOrWhiteSpace(next.Emoji))
        {
            ProjectEmoji.Text = next.Emoji;
            ProjectEmoji.Visibility = Visibility.Visible;
            ProjectFolderIcon.Visibility = Visibility.Collapsed;
        }
        else
        {
            ProjectEmoji.Visibility = Visibility.Collapsed;
            ProjectFolderIcon.Visibility = Visibility.Visible;
            ProjectFolderIcon.Foreground = ResolveProjectColorBrush(next.ColorKey);
        }

        UpdateSubtitleSeparator();
    }

    private void UpdateSubtitleSeparator() =>
        SubtitleDot.Visibility = ProjectSubtitle.Visibility == Visibility.Visible && StatusText.Text.Length > 0
            ? Visibility.Visible
            : Visibility.Collapsed;

    private static Brush ResolveProjectColorBrush(string? colorKey)
    {
        if (!string.IsNullOrWhiteSpace(colorKey))
        {
            foreach (var swatch in RepoPathHelpers.Swatches)
            {
                if (string.Equals(swatch.Key, colorKey, StringComparison.OrdinalIgnoreCase))
                    return Features.Settings.ThemeService.Ink(Color.FromArgb(0xFF, swatch.R, swatch.G, swatch.B));
            }
        }
        return ThemeBrushes.Get("TextFillColorSecondaryBrush");
    }

    /// 5cb604059: shows `VerificationCodeBanner` directly above the composer when the latest assistant message asks for
    /// a one-time verification code (unless dismissed for that message id, covered by a dock, or editing a message).
    private void UpdateVerificationCodeBanner()
    {
        if (_vm == null || Dock.Content != null || _editBanner != null)
        {
            if (CodeBanner.Visibility != Visibility.Collapsed) CodeBanner.Hide();
            return;
        }
        var activeId = _vm.Session.ActiveVerificationMessageId;
        var wantedId = activeId != null && activeId != _dismissedCodeMessageId ? activeId : null;
        if (wantedId != null)
            CodeBanner.Show(wantedId);
        else if (CodeBanner.Visibility != Visibility.Collapsed)
            CodeBanner.Hide();
    }

    private void OnVerificationCodeSend(string code)
    {
        var normalized = VerificationCodePrompt.Normalize(code);
        if (normalized.Length == 0 || _vm == null) return;
        _dismissedCodeMessageId = CodeBanner.MessageId;
        CodeBanner.Hide();
        LoadProblem.Visibility = Visibility.Collapsed;
        _stickToEnd = true;
        _ = _vm.Session.SendAsync(normalized);
        ScrollToEnd();
    }

    private void OnVerificationCodeDismiss()
    {
        _dismissedCodeMessageId = CodeBanner.MessageId;
        CodeBanner.Hide();
    }

    /// The bot's face left of the name (AppModel.makeChatScreen at 93f984bb1): the chat's own bot by its profile, in a
    /// bot's own chat only. It was drawn from the title, so a just-started "New Chat" wore that name's default head.
    private void ShowHeaderFace(Args args)
    {
        var face = Hermes.Core.Chat.ChatHeaderFace.For(args.Profile, args.Title, args.BotChat,
            p => HermesHQ.Features.Bots.ListsHub.Current?.Bots.Bot(p)?.Model);
        Head.Visibility = face == null ? Visibility.Collapsed : Visibility.Visible;
        if (face == null) return;
        Head.DisplayName = face.Profile;
        Head.Bot = face.Bot;
    }

    protected override async void OnNavigatedFrom(NavigationEventArgs e)
    {
        try
        {
            App.Window?.DismissToolTips();
            await DetachAsync(leaving: true);
        }
        catch (Exception ex) { AppLog.Error("chat", ex); }
    }

    private void HookScroller()
    {
        if (_scroller != null) return;
        _scroller = FindChild<ScrollViewer>(Messages);
        if (_scroller == null) return;
        _scroller.ViewChanged += OnViewChanged;
        _scroller.DirectManipulationStarted += OnDirectManipulationStarted;
        _scroller.DirectManipulationCompleted += OnDirectManipulationCompleted;
        _scroller.AddHandler(UIElement.PointerPressedEvent, _scrollerPressHandler, true);
    }

    private void UnhookScroller()
    {
        if (_scroller == null) return;
        _scroller.ViewChanged -= OnViewChanged;
        _scroller.DirectManipulationStarted -= OnDirectManipulationStarted;
        _scroller.DirectManipulationCompleted -= OnDirectManipulationCompleted;
        _scroller.RemoveHandler(UIElement.PointerPressedEvent, _scrollerPressHandler);
        _scroller = null;
    }

    private void OnDirectManipulationStarted(object? sender, object e) =>
        _scrollPolicy.SetDirectManipulation(true, DateTimeOffset.UtcNow);

    private void OnDirectManipulationCompleted(object? sender, object e) =>
        _scrollPolicy.SetDirectManipulation(false, DateTimeOffset.UtcNow);

    private void OnScrollerPointerPressed(object sender, PointerRoutedEventArgs e) =>
        _scrollPolicy.NoteUserInteraction(DateTimeOffset.UtcNow);

    private void OnMessagesPointerWheelChanged(object sender, PointerRoutedEventArgs e)
    {
        if (e.GetCurrentPoint(Messages).Properties.MouseWheelDelta > 0)
            _scrollPolicy.NoteUserScrollUp(DateTimeOffset.UtcNow);
        else
            _scrollPolicy.NoteUserInteraction(DateTimeOffset.UtcNow);
    }

    private void OnMessagesPreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key is VirtualKey.PageUp or VirtualKey.Up or VirtualKey.Home)
            _scrollPolicy.NoteUserScrollUp(DateTimeOffset.UtcNow);
    }

    private async void OnViewChanged(object? sender, ScrollViewerViewChangedEventArgs e)
    {
        try
        {
            if (_scroller == null) return;
            var decision = _scrollPolicy.OnViewChanged(
                _scroller.VerticalOffset,
                _scroller.ScrollableHeight,
                e.IsIntermediate,
                DateTimeOffset.UtcNow);
            if (decision.ShouldMarkSeen) MarkSeen();
            if (decision.ShouldFollowTail)
            {
                ScrollToEnd();
                return;
            }
            if (!decision.ShouldLoadOlder || _vm == null || _loadingOlder || !_vm.Session.HasOlder) return;
            _loadingOlder = true;
            try { await _vm.Session.LoadOlderAsync(); }
            catch (GatewayException x) { AppLog.Note("chat", $"older failed: {x.Code}"); }
            finally { _loadingOlder = false; }
        }
        catch (Exception ex) { AppLog.Error("chat", ex); }
    }

    /// [transcript] Landing on unread replies (§4.1): a chat reopened with replies you haven't seen opens at the first of
    /// them, not at the newest end; the newest message you saw at the end is remembered (TurnMarks.swift SeenStore).
    private void LandOrScrollToEnd()
    {
        if (_vm == null) { ScrollToEnd(); return; }
        var items = _vm.Items;
        var chat = $"{_vm.Session.Profile}\u0001{_vm.Session.StoredId}";
        var landing = Hermes.Core.Transcripts.SeenStore.Landing(Seen.MarkFor(chat),
            [.. items.Select(i => i.Id)], [.. items.Select(i => i.Role == Hermes.Core.Model.Role.Assistant)]);
        if (landing.Unseen && landing.FirstIndex < items.Count)
        {
            _stickToEnd = false;
            Messages.ScrollIntoView(items[landing.FirstIndex], ScrollIntoViewAlignment.Leading);
        }
        else ScrollToEnd();
    }

    /// What was last seen of each chat, kept across launches.
    private static readonly Hermes.Core.Transcripts.SeenStore Seen = new(
        LoadSeen(), entries => Features.Transcript.FilePreferences.Shared.Set(Hermes.Core.Transcripts.SeenStore.StorageKey,
            System.Text.Json.JsonSerializer.Serialize(entries.Select(e => new[] { e.Chat, e.Mark.NewestId, e.Mark.Count.ToString() }))));

    private static IEnumerable<Hermes.Core.Transcripts.SeenEntry> LoadSeen()
    {
        try
        {
            var raw = Features.Transcript.FilePreferences.Shared.Get(Hermes.Core.Transcripts.SeenStore.StorageKey);
            var rows = raw == null ? null : System.Text.Json.JsonSerializer.Deserialize<string[][]>(raw);
            return rows?.Where(r => r.Length == 3).Select(r => new Hermes.Core.Transcripts.SeenEntry(r[0],
                new Hermes.Core.Transcripts.SeenMark(r[1], int.TryParse(r[2], out var n) ? n : 0, DateTimeOffset.Now))).ToList() ?? [];
        }
        catch (System.Text.Json.JsonException) { return []; }
    }

    /// At the newest end: the reader has seen everything up to the last message.
    private void MarkSeen()
    {
        if (_vm is not { Items.Count: > 0 } vm) return;
        Seen.Mark($"{vm.Session.Profile}\u0001{vm.Session.StoredId}", vm.Items[^1].Id, vm.Items.Count);
    }

    private ChatViewModel? _following;
    private bool _followAgain;

    /// A single follow operation measures the virtualized tail after the next layout.
    /// A newer request updates its destination. User scroll and navigation cancel it.
    private async void ScrollToEnd()
    {
        if (_vm is not { Items.Count: > 0 } vm) return;
        _scrollPolicy.SetStickToEnd(true);
        if (_following == vm) { _followAgain = true; return; }
        _following = vm;
        _scrollPolicy.BeginProgrammaticScroll();
        try
        {
            bool Active() => !AppShutdown.Stopping && _vm == vm && _stickToEnd && vm.Items.Count != 0;
            do
            {
                _followAgain = false;
                var last = vm.Items[^1];
                if (Messages.ContainerFromItem(last) == null)
                    Messages.ScrollIntoView(last, ScrollIntoViewAlignment.Default);
                // Let WinUI measure and realize the requested container before reading its height.
                await Task.Delay(16);
                if (!Active()) return;
                Messages.UpdateLayout();
                HookScroller();
                if (_scroller != null && _scroller.VerticalOffset < _scroller.ScrollableHeight - 1)
                    _scroller.ChangeView(null, _scroller.ScrollableHeight, null, disableAnimation: true);
                await Task.Delay(32);
                if (!Active()) return;
                if (_scroller != null && _scroller.VerticalOffset < _scroller.ScrollableHeight - 1)
                    _scroller.ChangeView(null, _scroller.ScrollableHeight, null, disableAnimation: true);
            }
            while (_followAgain && Active());
        }
        catch (Exception ex) { AppLog.Error("chat", ex); }
        finally
        {
            _scrollPolicy.EndProgrammaticScroll(_scroller?.VerticalOffset ?? 0, _scroller?.ScrollableHeight ?? 0);
            if (_following == vm) _following = null;
        }
    }

    private void Composer_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (_context is { } ctx)
            foreach (var hook in ctx.ComposerKeys)
                if (hook(e)) { e.Handled = true; return; }
        if (e.Key == VirtualKey.Enter)
        {
            var shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
            if (shift) return; // a new line
            e.Handled = true;
            Send();
        }
        else if (e.Key == VirtualKey.Escape && _vm?.Busy == true)
        {
            e.Handled = true;
            _ = _vm.Session.StopAsync();
        }
    }

    private void Composer_TextChanged(object sender, TextChangedEventArgs e) => UpdateComposer();

    private void Send_Click(object sender, RoutedEventArgs e)
    {
        var hasDraft = Composer.Text.Trim().Length > 0 || _context?.HasDraftContent.Any(has => has()) == true;
        if (_vm?.Busy == true && !hasDraft) _ = _vm.Session.StopAsync();
        else Send();
    }

    private void Send()
    {
        if (_vm == null || CurrentViewOnlyReason() != null) return;
        if (!CanSend())
        {
            if (Composer.Text.Trim().Length == 0 && _context?.SendHandler is { } emptyHandler)
                emptyHandler(Composer.Text);
            return;
        }
        var typed = Composer.Text;
        // [chat actions] Edit's strip takes the next send as the edit (clear box first so SendEdit/Cancel can restore draft or failed edit).
        if (_sendOverride != null && typed.Trim().Length > 0)
        {
            Composer.Text = "";
            if (TakeEditSend(typed))
            {
                _stickToEnd = true;
                return;
            }
            Composer.Text = typed;
        }
        // Active Talk sessions can intercept typed stop phrases ("stop") even without a draft/attachment.
        if (_context != null && Features.Voice.TalkFeature.InterceptTypedSend(_context, typed))
        {
            Composer.Text = "";
            _stickToEnd = true;
            return;
        }
        // Photos/files in the tray, voice memos, Talk stop phrases, and proactive busy-chat thread routing take
        // priority when applicable; each handler returns false if it doesn't claim the send.
        var taken = _context?.SendHandlers.Any(take => take(typed)) == true;
        if (!taken && _context?.SendHandler is { } handler)
        {
            if (!handler(typed)) return;
            taken = true;
        }
        if (taken)
        {
            Composer.Text = "";
            LoadProblem.Visibility = Visibility.Collapsed;
            _stickToEnd = true;
            ScrollToEnd();
            return;
        }
        var text = Composer.Text;
        Composer.Text = "";
        LoadProblem.Visibility = Visibility.Collapsed;
        _stickToEnd = true;
        // The session also owns the queue before the composer feature has attached its handler.
        _vm.Session.Outgoing.Send(text);
        ScrollToEnd();
    }

    private string? CurrentViewOnlyReason()
    {
        var running = (_vm?.Busy == true) || _openedAsRunningInbox;
        return Hermes.Core.Jobs.CronInboxApi.ViewOnlyReason(_sessionSource, running);
    }

    private void UpdateComposer()
    {
        var busy = _vm?.Busy == true;
        if (_openedAsRunningInbox && !busy && _context?.OpenPhase == ChatOpenPhase.Open)
            _openedAsRunningInbox = false;
        var viewOnly = CurrentViewOnlyReason();
        Composer.IsReadOnly = viewOnly != null;
        Composer.IsEnabled = viewOnly == null;
        StartChanged?.Invoke();
        if (viewOnly != null)
        {
            _wasViewOnly = true;
            Composer.PlaceholderText = viewOnly;
            SendGlyph.Glyph = "\uE74A";
            ToolTipService.SetToolTip(SendButton, viewOnly);
            AutomationProperties.SetName(SendButton, "Send");
            SendButton.IsEnabled = false;
            StatusText.Text = _statusOverride ?? "Running scheduled job…";
            StatusText.Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush");
            UpdateSubtitleSeparator();
            UpdateVerificationCodeBanner();
            return;
        }
        if (_wasViewOnly)
        {
            _wasViewOnly = false;
            _composerFit.SetTitle(ChatTitle ?? "");
        }
        var hasDraft = Composer.Text.Trim().Length > 0 || _context?.HasDraftContent.Any(has => has()) == true;
        // [composer] While a reply runs, typed words or attachments go into it (Send); an empty box offers Stop.
        var stop = busy && !hasDraft;
        SendGlyph.Glyph = stop ? "\uE71A" : "\uE74A"; // Stop : Send (an up arrow, as the Mac's)
        ToolTipService.SetToolTip(SendButton, stop ? "Stop (Esc)" : "Send (Enter)");
        // [WIN-55] ComposerView.swift: `case .stop: accessibilityLabel = "Stop"`, `case .send, .disabled: … "Send"`.
        AutomationProperties.SetName(SendButton, stop ? "Stop" : "Send");
        SendButton.IsEnabled = busy || CanSend();
        StatusText.Text = _statusOverride ?? _vm?.Status ?? (busy ? "Replying…" : "");
        StatusText.Foreground = ThemeBrushes.Get(_statusOverride != null
            ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush");
        UpdateSubtitleSeparator();
        UpdateVerificationCodeBanner();
    }

    /// Typed words or a feature's draft (attachments), and nothing holding Send back (a photo still being prepared).
    private bool CanSend() =>
        (Composer.Text.Trim().Length > 0 || _context?.HasDraftContent.Any(has => has()) == true)
        && _context?.HoldsSend.Any(holds => holds()) != true;

    private const string InspectorWidthKey = "hqn.chat.inspectorWidth";
    private bool _draggingInspector;
    private double _inspectorDragStartX, _inspectorDragStartWidth;

    /// Focuses the message composer field (Ctrl+L).
    public void FocusComposer() => Composer.Focus(FocusState.Programmatic);

    private static double SavedInspectorWidth()
    {
        var raw = Features.Transcript.FilePreferences.Shared.Get(InspectorWidthKey);
        return double.TryParse(raw, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var w)
            ? Math.Clamp(w, 260, 560) : 300;
    }

    /// The inspector is open beside the chat (Help › Keyboard Shortcuts names Ctrl+I "Hide Inspector" then).
    internal bool InspectorShown => InspectorColumn.Width.Value > 0;
    internal Action<Uri>? PreviewLink { get; set; }

    private void FitInspector()
    {
        if (!InspectorShown || ActualWidth <= 0) return;
        var inspector = Features.Transcript.ChatInspector.FromView(Inspector.Content);
        var compact = ActualWidth < 660 && inspector != null;
        ChatBody.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        inspector?.SetCompact(compact);
        var width = inspector?.Expanded == true ? Math.Clamp(ActualWidth * 0.56, 340, 960) : 342;
        InspectorColumn.Width = new GridLength(compact ? ActualWidth : Math.Min(width, Math.Max(280, ActualWidth - 320)));
    }

    private void ShowInspector(bool show)
    {
        Inspector.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        InspectorColumn.Width = show ? new GridLength(SavedInspectorWidth()) : new GridLength(0);
        if (show) FitInspector();
        else ChatBody.Visibility = Visibility.Visible;
        InspectorToggle.IsChecked = show;
        if (show && Inspector.Content is FrameworkElement) _context?.RaiseTranscriptChanged();
    }

    private void InspectorGrip_PointerPressed(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (!InspectorShown) return;
        _draggingInspector = true;
        _inspectorDragStartX = e.GetCurrentPoint(this).Position.X;
        _inspectorDragStartWidth = InspectorColumn.ActualWidth > 0 ? InspectorColumn.ActualWidth : SavedInspectorWidth();
        InspectorGrip.CapturePointer(e.Pointer);
        e.Handled = true;
    }

    private void InspectorGrip_PointerMoved(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (!_draggingInspector) return;
        var dx = _inspectorDragStartX - e.GetCurrentPoint(this).Position.X;
        var next = Math.Clamp(_inspectorDragStartWidth + dx, 260, 560);
        InspectorColumn.Width = new GridLength(next);
        e.Handled = true;
    }

    private void InspectorGrip_PointerReleased(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e) => EndInspectorDrag(e.Pointer);
    private void InspectorGrip_PointerCaptureLost(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e) => EndInspectorDrag(null);

    private void EndInspectorDrag(Microsoft.UI.Xaml.Input.Pointer? pointer)
    {
        if (!_draggingInspector) return;
        _draggingInspector = false;
        if (pointer != null) InspectorGrip.ReleasePointerCapture(pointer);
        var w = Math.Clamp(InspectorColumn.ActualWidth, 260, 560);
        Features.Transcript.FilePreferences.Shared.Set(InspectorWidthKey, Math.Round(w).ToString(System.Globalization.CultureInfo.InvariantCulture));
    }

    private void InspectorToggle_Click(object sender, RoutedEventArgs e) => ShowInspector(InspectorToggle.IsChecked == true);

    private static T? FindChild<T>(DependencyObject root) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is T hit) return hit;
            if (FindChild<T>(child) is { } deeper) return deeper;
        }
        return null;
    }
}
