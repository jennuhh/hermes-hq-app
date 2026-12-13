using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.PhoneCalls;
using HermesHQ.Features.Kanban;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using static HermesHQ.Features.Kanban.PageKit;

namespace HermesHQ.Features.PhoneCalls;

/// Entry points for Phone Calls: place registration, chat chip, proposal/result cards, call window, history, and settings.
/// Hook `PhoneCallsFeature.Register()` from `FeatureRegistry.RegisterAll()`.
public static class PhoneCallsFeature
{
    public const string HistoryPlaceId = "phone-calls";

    private static bool _registered;
    private static readonly samplehostApi SharedApi = new();
    private static readonly IPhoneKeyStore SharedKeys = Automation.AppOnly || Automation.Enabled ? new MemoryPhoneKeyStore() : new WindowsPhoneKeyStore();
    private static readonly FilePhoneHistoryStore SharedHistory = new(AppPaths.Root,
        OperatingSystem.IsWindows() ? new DpapiPhoneHistoryProtector() : null);
    private static readonly JsonFileStore SharedSetupStore = new(System.IO.Path.Combine(AppPaths.Root, "phone-setup.json"));
    private static string? _controllerAccount;
    private static PhoneCallController? _controller;
    private static DispatcherTimer? _pollTimer;

    // Poll for the life of the account, even when the call window is closed.
    private static void WatchCall()
    {
        if (_controller?.NeedsMonitoring != true || AppShutdown.Stopping)
        {
            _pollTimer?.Stop();
            return;
        }
        if (_pollTimer == null)
        {
            _pollTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2.5) };
            _pollTimer.Tick += (_, _) => _ = UpdateCallAsync();
        }
        if (!_pollTimer.IsEnabled) _pollTimer.Start();
    }

    private static async Task UpdateCallAsync()
    {
        if (AppShutdown.Stopping || _controller is not { } controller) return;
        try { await Task.WhenAll(controller.RefreshActiveAsync(), controller.RefreshFinishedAsync()); }
        catch (Exception ex) { AppLog.Note("phone", $"call update failed ({ex.GetType().Name})"); }
    }

    private static void StopWatching()
    {
        _pollTimer?.Stop();
        if (_controller != null) _controller.Changed -= WatchCall;
    }

    /// Registers Phone Calls history page and chat hooks (live call chip, composer note, ⋯ menu, result delivery).
    public static void Register()
    {
        if (_registered) return;
        _registered = true;

        var existing = Places.All.FirstOrDefault(p => p.Id == HistoryPlaceId);
        if (existing != null) existing.Page = typeof(PhoneHistoryPage);
        else Places.All.Add(new Place(HistoryPlaceId, "Phone Calls", "\uE717", Places.Tools, typeof(PhoneHistoryPage),
            ["phone", "calls", "samplehost", "voice", "dial", "voicemail"]));

        AppState.ClientChanged += OnClientChanged;

        ChatExtensions.OnOpen.Add(AttachToChat);
    }

    private static void OnClientChanged(Hermes.Core.HermesClient? client)
    {
        if (client != null && _controllerAccount == client.AccountId) return;
        StopWatching();
        PhoneCallWindow.CloseOpen();
        var old = _controller;
        _controller = null;
        _controllerAccount = null;
        if (old != null) _ = old.DeactivateAsync();
        if (client != null) _ = GetController(); // Resume a call before its chat or window is opened.
    }

    internal static void CloseForQuit()
    {
        AppState.ClientChanged -= OnClientChanged;
        StopWatching();
        PhoneCallWindow.CloseOpen();
        var old = _controller;
        _controller = null;
        _controllerAccount = null;
        if (old != null) _ = old.DeactivateAsync();
    }

    /// Removes this account's samplehost API key, call history, and persisted phone setup (Sign Out / Remove Gateway).
    public static void SignedOut(string accountId)
    {
        if (string.IsNullOrWhiteSpace(accountId)) return;
        if (_controller != null && string.Equals(_controllerAccount, accountId, StringComparison.Ordinal))
        {
            StopWatching();
            PhoneCallWindow.CloseOpen();
            var old = _controller;
            _controller = null;
            _controllerAccount = null;
            // Synchronously marks the controller purged and clears keys/history/setup before any async hangup,
            // preventing in-flight hangups, polls, or result deliveries from re-writing purged history to disk.
            _ = old.PurgeAndEndAsync();
            return;
        }
        SharedKeys.DeleteKey(accountId);
        SharedHistory.Clear(accountId);
        SharedSetupStore.Set("phone.setup." + accountId, null);
    }

    /// Returns the active account's `PhoneCallController`.
    public static PhoneCallController GetController()
    {
        var accountId = AppState.Client?.AccountId ?? "local";
        if (_controller != null && _controllerAccount == accountId) return _controller;
        _controller = new PhoneCallController(accountId, SharedApi, SharedKeys, SharedHistory, SharedSetupStore);
        _controllerAccount = accountId;
        _controller.Changed += WatchCall;
        WatchCall();
        return _controller;
    }

    internal static IsamplehostApi Api => SharedApi;
    internal static IPhoneKeyStore KeyStore => SharedKeys;

    internal static FrameworkElement HistoryWarning(PhoneCallController controller, Action? refresh = null)
    {
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(Text("Call history couldn’t be saved", 14, bold: true));
        panel.Children.Add(Text("Recent changes, including deletions, may be lost when you close HQ. Check available storage and try again.", 13));
        var retry = Quiet("Retry Save", () =>
        {
            controller.RetryHistorySave();
            refresh?.Invoke();
        });
        AutomationProperties.SetAutomationId(retry, "phone.history.retry");
        panel.Children.Add(retry);
        return panel;
    }

    public static void OpenHistoryPage() => Navigator.Open(HistoryPlaceId);

    public static void OpenCallWindow(PhoneStartIntent? prefill = null, string? callId = null, bool startInReview = false) =>
        PhoneCallWindow.Show(GetController(), prefill, callId, startInReview);

    public static Task OpenSettingsAsync(XamlRoot? root) =>
        PhoneSettingsDialog.PresentAsync(root, GetController(), SharedApi, SharedKeys);

    /// Both inline links and standalone cards open the exact same review for the originating chat.
    internal static void ReviewProposal(PhoneProposal proposal, ChatSession session)
    {
        if (AppState.Client?.AccountId != session.AccountId) return;
        OpenCallWindow(new PhoneStartIntent(proposal.To, proposal.Goal, proposal.Name, proposal.Voicemail,
            session.Profile, session.StoredId, proposal.CallingOwner, proposal.Greeting), startInReview: true);
    }

    /// Builds a live in-chat phone call status chip (`PhoneChatChip.swift` port).
    public static FrameworkElement BuildChatChip(PhoneCallController? controller = null) =>
        new PhoneChatChipControl(controller ?? GetController());

    /// Builds an in-chat call proposal card (`PhoneChatCards.swift` port).
    internal static FrameworkElement BuildProposalCard(PhoneProposal proposal, ChatSession session)
    {
        var stack = new StackPanel { Spacing = 6 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(new FontIcon { Glyph = "\uE717", FontSize = 15, Foreground = Accent });
        head.Children.Add(Text(string.IsNullOrWhiteSpace(proposal.Name) ? PhoneFormatting.FormatShown(proposal.To) : proposal.Name!, 14, bold: true));
        stack.Children.Add(head);

        if (!string.IsNullOrWhiteSpace(proposal.Name))
            stack.Children.Add(Text(PhoneFormatting.FormatShown(proposal.To), 12, color: Secondary));

        stack.Children.Add(Text(proposal.Goal, 13));

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 4, 0, 0) };
        actions.Children.Add(Push("Review Call", () => ReviewProposal(proposal, session), accent: true));
        stack.Children.Add(actions);

        var card = Card(stack, 12);
        AutomationProperties.SetAutomationId(card, "phone.proposal-card");
        return card;
    }

    public static FrameworkElement? ResultInChat(ChatSession session, string text)
    {
        if (AppState.Client?.AccountId != session.AccountId || PhoneResultCard.TryParse(text) is not { Fingerprint: { } fp } result) return null;
        var controller = GetController();
        var call = controller.History.FirstOrDefault(c => c.ChatProfile == session.Profile && c.ChatSessionId == session.StoredId
            && PhoneResultMessage.Fingerprint(c) == fp);
        if (call == null || PhoneResultMessage.Format(call, SharedKeys.ReadKey(session.AccountId)).Trim() != text.Trim()) return null;
        return BuildResultCard(result, call.Id);
    }

    /// Builds an in-chat finished call summary card (`PhoneChatCards.swift` port).
    public static FrameworkElement BuildResultCard(PhoneResultCard result, string? callId = null)
    {
        var accountId = AppState.Client?.AccountId;
        var stack = new StackPanel { Spacing = 4 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(new FontIcon { Glyph = "\uE717", FontSize = 14, Foreground = Secondary });
        head.Children.Add(Text(result.Target, 14, bold: true));
        stack.Children.Add(head);
        if (!string.IsNullOrEmpty(result.OutcomeLine))
            stack.Children.Add(Text(result.OutcomeLine, 12, bold: true, color: Secondary));
        if (!string.IsNullOrEmpty(result.Summary))
            stack.Children.Add(Text(result.Summary, 13));
        else if (!string.IsNullOrEmpty(result.Goal))
            stack.Children.Add(Text(result.Goal, 13, color: Secondary));

        var openBtn = Quiet("Open Call History", () =>
        {
            if (AppState.Client?.AccountId != accountId) return;
            if (!string.IsNullOrEmpty(callId)) OpenCallWindow(callId: callId);
            else OpenHistoryPage();
        });
        openBtn.HorizontalAlignment = HorizontalAlignment.Left;
        stack.Children.Add(openBtn);

        var card = Card(stack, 12);
        AutomationProperties.SetAutomationId(card, "phone.result-card");
        return card;
    }

    private static void AttachToChat(ChatContext ctx)
    {
        var controller = GetController();
        if (controller.AccountId != ctx.Session.AccountId) return;
        var chip = new PhoneChatChipControl(controller, ctx.Session);
        ctx.Shelf.Children.Add(chip);

        // Chat ⋯ menu entries
        var callItem = new MenuFlyoutItem { Text = "Place Phone Call…", Icon = new FontIcon { Glyph = "\uE717" } };
        callItem.Click += (_, _) =>
        {
            if (controller != _controller) return;
            OpenCallWindow(new PhoneStartIntent("", "", ChatProfile: ctx.Session.Profile, ChatSessionId: ctx.Session.StoredId));
        };
        ctx.MoreMenu.Items.Add(callItem);

        var historyItem = new MenuFlyoutItem { Text = "Phone Call History", Icon = new FontIcon { Glyph = "\uE81C" } };
        historyItem.Click += (_, _) => OpenHistoryPage();
        ctx.MoreMenu.Items.Add(historyItem);

        var settingsItem = new MenuFlyoutItem { Text = "Phone Settings…", Icon = new FontIcon { Glyph = "\uE713" } };
        settingsItem.Click += (_, _) => _ = OpenSettingsAsync(ctx.Page.XamlRoot);
        ctx.MoreMenu.Items.Add(settingsItem);

        var closed = false;
        bool Current() => !closed && !AppShutdown.Stopping && controller == _controller
            && AppState.Client?.AccountId == controller.AccountId;

        // A refusal changes the transcript too. Retry that result only on a fresh chat open.
        var attempted = new HashSet<string>(StringComparer.Ordinal);
        bool Eligible(PhoneCallRecord call) => call.ResultDelivery == PhoneResultDeliveryState.Pending
            && call.DetailsDeadline == null && call.ChatProfile == ctx.Session.Profile
            && call.ChatSessionId == ctx.Session.StoredId && !attempted.Contains(call.Id);

        async Task DeliverAsync()
        {
            if (!Current() || controller.HistorySaveFailed || ctx.OpenPhase != ChatOpenPhase.Open ||
                ctx.Session.Busy || !controller.History.Any(Eligible)) return;
            string? submitting = null;
            try
            {
                await controller.DeliverResultsAsync(async (profile, sessionId, message) =>
                {
                    if (submitting != null) attempted.Add(submitting);
                    if (!Current() || ctx.Session.Busy || profile != ctx.Session.Profile || sessionId != ctx.Session.StoredId)
                        return PhoneResultDeliveryState.Pending;
                    return await ctx.Session.SendPhoneResultAsync(message) switch
                    {
                        SendOutcome.Accepted => PhoneResultDeliveryState.Delivered,
                        SendOutcome.Unconfirmed => PhoneResultDeliveryState.Unconfirmed,
                        _ => PhoneResultDeliveryState.Pending,
                    };
                }, shouldBegin: call =>
                {
                    if (!Current() || ctx.Session.Busy || !Eligible(call)) return false;
                    submitting = call.Id;
                    return true;
                });
            }
            catch (Exception ex) { AppLog.Note("phone", $"chat result delayed ({ex.GetType().Name})"); }
        }

        void OnControllerChanged()
        {
            if (!Current()) return;
            ctx.Session.PhoneCallingReady = controller.IsReady;
            callItem.Visibility = controller.IsReady ? Visibility.Visible : Visibility.Collapsed;
            callItem.Text = controller.ActiveCall is { IsActive: true } ? "Open Current Call" : "Place Phone Call…";
            TryDelivery();
        }
        void TryDelivery() => _ = DeliverAsync();
        controller.Changed += OnControllerChanged;
        ctx.TranscriptChanged += TryDelivery;
        OnControllerChanged();

        ctx.Closed += () =>
        {
            closed = true;
            ctx.Session.PhoneCallingReady = false;
            controller.Changed -= OnControllerChanged;
            ctx.TranscriptChanged -= TryDelivery;
            chip.Dispose();
            ctx.Shelf.Children.Remove(chip);
        };
    }

    private sealed class PhoneChatChipControl : UserControl, IDisposable
    {
        private readonly PhoneCallController _controller;
        private readonly ChatSession? _session;
        private readonly DispatcherQueue _ui = DispatcherQueue.GetForCurrentThread();
        private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(1) };
        private readonly Border _frame;
        private readonly TextBlock _label = Text("", 13, bold: true, wrap: false);
        private readonly Microsoft.UI.Xaml.Shapes.Ellipse _dot = Dot(Green, 8);
        private string? _callId;
        private bool _disposed;

        public PhoneChatChipControl(PhoneCallController controller, ChatSession? session = null)
        {
            _controller = controller;
            _session = session;
            Margin = new Thickness(0, 0, 0, 6);
            HorizontalAlignment = HorizontalAlignment.Left;
            Visibility = Visibility.Collapsed;
            AutomationProperties.SetAutomationId(this, "phone.chat-chip");

            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(_dot);
            row.Children.Add(_label);
            row.Children.Add(Text("Open ›", 12, color: Secondary, wrap: false));
            _frame = new Border
            {
                CornerRadius = new CornerRadius(16),
                Padding = new Thickness(12, 6, 12, 6),
                BorderThickness = new Thickness(1),
                Child = row,
            };
            Content = _frame;

            Tapped += (_, _) => PhoneCallWindow.Show(_controller, callId: _callId);
            _controller.Changed += OnChanged;
            _timer.Tick += (_, _) => Refresh();
            Refresh();
        }

        private void OnChanged()
        {
            if (_disposed || AppShutdown.Stopping) return;
            _ui.TryEnqueue(Refresh);
        }

        private void Refresh()
        {
            if (_disposed || AppShutdown.Stopping) return;
            var active = _controller.ActiveCall;
            if (_session != null && (active?.ChatProfile != _session.Profile || active?.ChatSessionId != _session.StoredId))
                active = null;
            var state = PhoneChipWords.From(active, DateTimeOffset.UtcNow);
            Visibility = state.Visible ? Visibility.Visible : Visibility.Collapsed;
            _callId = state.CallId;
            if (!state.Visible)
            {
                _timer.Stop();
                return;
            }
            if (!_timer.IsEnabled) _timer.Start();
            _label.Text = state.Text;
            var color = state.NeedsAttention ? Red : state.IsLive ? Green : Blue;
            _dot.Fill = Solid(color);
            _frame.Background = new SolidColorBrush(Color.FromArgb(26, color.R, color.G, color.B));
            _frame.BorderBrush = Solid(color);
            _frame.BorderThickness = new Thickness(1);
            AutomationProperties.SetName(this, state.Text);
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _timer.Stop();
            _controller.Changed -= OnChanged;
        }
    }
}
