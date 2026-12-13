using Hermes.Core.Chat;
using Hermes.Core.Rpc;
using Hermes.Core.Voice;
using HermesHQ.Controls;
using HermesHQ.Features.Bots;
using HermesHQ.Pages;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.UI.ViewManagement;
using HermesCoreIntro = Hermes.Core.Chat.ChatIntro;

namespace HermesHQ.Features.ChatIntro;

/// [WIN-CHAT-INTRO] Ready empty chats can center the real composer and offer editable drafts.
/// A compact pane keeps the ordinary intro. The greeting switch controls both presentations.
internal static class ChatIntroFeature
{
    public static void Register() => ChatExtensions.OnOpen.Add(Attach);

    private static void Attach(ChatContext ctx)
    {
        if (ctx.Page is not ChatPage page) return;
        var view = new IntroView(ctx, page);
        ctx.TranscriptEmpty.Children.Add(view.Root);
        page.StartFooterHost.Children.Add(view.Below);
        var closed = false;
        var posted = 0;
        void Update()
        {
            if (Interlocked.Exchange(ref posted, 1) != 0) return;
            page.DispatcherQueue.TryEnqueue(() =>
            {
                Interlocked.Exchange(ref posted, 0);
                if (!closed) view.Update();
            });
        }
        void StartChanged() { if (view.Mode == ChatIntroMode.Empty) Update(); }
        void Resize(object sender, SizeChangedEventArgs args) => StartChanged();
        void Online(ConnectionState _) => Update();
        void Talk(TalkState _) => Update();
        void Dictation(DictationState _) => Update();
        void Titled(string _) => Update();
        var hub = ListsHub.Current;
        ctx.TranscriptChanged += Update;
        page.StartChanged += StartChanged;
        ctx.TranscriptEmpty.SizeChanged += Resize;
        ctx.Session.Client.Rpc.StateChanged += Online;
        ctx.Session.Outgoing.Changed += Update;
        ctx.WaitsOnUserChanged += Update;
        Voice.DictationFeature.Controller.Changed += Dictation;
        Voice.TalkFeature.Controller.StateChanged += Talk;
        HermesCoreIntro.Changed += Update;
        ctx.Session.TitleChanged += Titled;
        if (hub != null) hub.Changed += Update;   // the roster arrives (or a bot is renamed) after the chat opens
        ctx.Closed += () =>
        {
            closed = true;
            ctx.TranscriptChanged -= Update;
            page.StartChanged -= StartChanged;
            ctx.TranscriptEmpty.SizeChanged -= Resize;
            ctx.Session.Client.Rpc.StateChanged -= Online;
            ctx.Session.Outgoing.Changed -= Update;
            ctx.WaitsOnUserChanged -= Update;
            Voice.DictationFeature.Controller.Changed -= Dictation;
            Voice.TalkFeature.Controller.StateChanged -= Talk;
            HermesCoreIntro.Changed -= Update;
            ctx.Session.TitleChanged -= Titled;
            if (hub != null) hub.Changed -= Update;
        };
        view.Update();
    }

    private sealed class IntroView
    {
        private readonly ChatContext _ctx;
        private readonly ChatPage _page;
        private readonly UISettings _ui = new();
        private readonly StarterCards _cards;
        private bool _centered;
        public readonly StackPanel Below = new() { VerticalAlignment = VerticalAlignment.Top, Spacing = 12 };
        private readonly StackPanel _actions = new() { HorizontalAlignment = HorizontalAlignment.Center, Spacing = 8 };
        private readonly TextBlock _greeting = new()
        {
            Text = ChatStarter.Greeting, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, FontSize = 26,
            TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, Visibility = Visibility.Collapsed
        };
        public readonly Grid Root = new() { IsHitTestVisible = true };
        private readonly StackPanel _stack = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Spacing = 10, MaxWidth = 520, Margin = new Thickness(24, 0, 24, 40) };
        private readonly BotHead _head = new() { Width = 80, Height = 80, HorizontalAlignment = HorizontalAlignment.Center };
        private readonly TextBlock _title = new() { FontSize = 22, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap };
        private readonly TextBlock _role = new() { FontSize = 14, HorizontalAlignment = HorizontalAlignment.Center, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxLines = 2 };
        private readonly TextBlock _body = new() { HorizontalAlignment = HorizontalAlignment.Center, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap };
        private readonly Button _info = new() { HorizontalAlignment = HorizontalAlignment.Center, CornerRadius = new CornerRadius(16), Padding = new Thickness(18, 8, 18, 8), MinHeight = 36 };
        private readonly HyperlinkButton _name = new() { HorizontalAlignment = HorizontalAlignment.Center, MinHeight = 36 };
        /// [settings] Off: nothing drawn, but not silent.
        private readonly TextBlock _off = new() { Text = HermesCoreIntro.OffLabel, Opacity = 0, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        public ChatIntroMode Mode { get; private set; } = ChatIntroMode.None;

        public IntroView(ChatContext ctx, ChatPage page)
        {
            _ctx = ctx;
            _page = page;
            _cards = new StarterCards(Pick);
            Below.Children.Add(_cards.View);
            AutomationProperties.SetAutomationId(_greeting, "chat.start.greeting");
            var secondary = ThemeBrushes.Get("TextFillColorSecondaryBrush");
            _role.Foreground = secondary;
            _body.Foreground = secondary;
            AutomationProperties.SetAutomationId(_stack, "chat.intro");
            AutomationProperties.SetAutomationId(_title, "chat.intro.title");
            AutomationProperties.SetAutomationId(_role, "chat.intro.role");
            AutomationProperties.SetAutomationId(_body, "chat.intro.body");
            AutomationProperties.SetAutomationId(_off, "chat.intro.off");
            AutomationProperties.SetName(_off, HermesCoreIntro.OffLabel);
            AutomationProperties.SetAccessibilityView(_head, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            _info.Content = new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 6,
                Children = { new FontIcon { Glyph = "\uE946", FontSize = 14 }, new TextBlock { Text = "Bot Info", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold } },
            };
            AutomationProperties.SetAutomationId(_info, "chat.intro.info");
            AutomationProperties.SetName(_info, "Bot Info");
            _info.Click += (_, _) => ShowInfo();
            _name.Content = new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 5,
                Children = { new FontIcon { Glyph = "\uE70F", FontSize = 13 }, new TextBlock { Text = "Name Chat" } },
            };
            AutomationProperties.SetAutomationId(_name, "chat.intro.name");
            AutomationProperties.SetName(_name, "Name Chat");
            AutomationProperties.SetHelpText(_name, "Names this chat");
            _name.Click += (_, _) => { AppLog.Note("chatui", "intro Name Chat tapped"); _ = Transcript.TranscriptFeature.RenameAsync(_ctx); };
            _actions.Children.Add(_info);
            _actions.Children.Add(_name);
            foreach (var el in new UIElement[] { _head, _greeting, _title, _role, _body, _actions }) _stack.Children.Add(el);
            Root.Children.Add(_stack);
            Root.Children.Add(_off);
            Root.Visibility = Visibility.Collapsed;
        }

        private BotRowRef? Row() => ListsHub.Current?.Bots.Bot(_ctx.Session.Profile) is { } row ? new BotRowRef(row) : null;

        private ChatIntroMode CurrentMode() =>
            HermesCoreIntro.ModeFor(_ctx.RowCount(), _ctx.HasHiddenRows(), room: false, _ctx.OpenPhase, HermesCoreIntro.IsOn);

        private bool Ready(ChatIntroMode mode)
        {
            if (!mode.ShowsIntro()) return false;
            var session = _ctx.Session;
            return ChatStart.CanOffer(mode, session.Client.Rpc.State == ConnectionState.Open, session.Busy || session.StopTerminalPending,
                _ctx.WaitsOnUser || _ctx.Dock.Content != null,
                session.HasQueuedMessages || session.Outgoing.Items.Count != 0 || session.Outgoing.ServerItems.Count != 0,
                _page.CanStart(_ctx) && !session.HasOlder && session.Messages.Count == 0);
        }

        private StarterLayout Layout()
        {
            var space = _ctx.TranscriptEmpty;
            return ChatStart.Layout(space.ActualWidth - 24, space.ActualHeight + (_centered ? _page.StartFooterHost.ActualHeight : 0), _ui.TextScaleFactor);
        }

        private IReadOnlyList<ChatStarter> Suggestions(BotRowRef? row, StarterLayout layout)
        {
            var scope = _ctx.Session.MemoScope ?? _ctx.Session.DraftScope;
            if (layout == StarterLayout.Off || !ChatStart.CanInsert(_centered, _ctx.Composer.Text,
                _ctx.HasDraftContent.Any(has => has()), _ctx.HoldsSend.Any(holds => holds()),
                Voice.DictationFeature.Controller.IsActiveIn(scope) || Voice.TalkFeature.Controller.IsActiveIn(scope)))
                return [];
            return ChatStarter.Suggestions(HermesCoreIntro.BotName(row?.Name, _ctx.Session.Profile), row?.Role, row?.About, _page.StartInProject);
        }

        private void Pick(ChatStarter item)
        {
            // Revalidate at activation: a saved draft, attachment or bot change may have arrived since layout.
            if (!_centered || !Ready(CurrentMode()) || !Suggestions(Row(), Layout()).Contains(item)) return;
            var session = _ctx.Session;
            if (Attachments.AttachmentsFeature.CenterFor(session.Client).GetDraft(session.DraftScope).Text.Length > 0) return;
            var box = _ctx.Composer;
            box.Text = item.Draft;
            box.SelectionStart = item.Draft.Length;
            box.SelectionLength = 0;
            box.Focus(FocusState.Programmatic);
        }

        private void Center(bool center)
        {
            if (center == _centered) return;
            _centered = center;
            _stack.VerticalAlignment = center ? VerticalAlignment.Bottom : VerticalAlignment.Center;
            _stack.Margin = new Thickness(24, 0, 24, center ? 18 : 40);
            _stack.Spacing = center ? 6 : 10;
            _head.Width = _head.Height = center ? 56 : 80;
            _title.FontSize = center ? 14 : 22;
            _title.MaxLines = center ? 1 : 0;
            _role.MaxLines = center ? 1 : 2;
            _greeting.Visibility = center ? Visibility.Visible : Visibility.Collapsed;
            (center ? _stack : Below).Children.Remove(_actions);
            _actions.Orientation = center ? Orientation.Horizontal : Orientation.Vertical;
            (center ? Below : _stack).Children.Add(_actions);
        }

        public void Update()
        {
            var mode = CurrentMode();
            if (mode != Mode) AppLog.Note("chatui", $"intro {Mode} -> {mode}");
            Mode = mode;
            Root.Visibility = mode is ChatIntroMode.Empty or ChatIntroMode.Blank ? Visibility.Visible : Visibility.Collapsed;
            _stack.Visibility = mode == ChatIntroMode.Empty ? Visibility.Visible : Visibility.Collapsed;
            _off.Visibility = mode == ChatIntroMode.Blank ? Visibility.Visible : Visibility.Collapsed;
            var ready = Ready(mode);
            var layout = ready ? Layout() : StarterLayout.Off;
            _page.FitStartComposer(ready, layout != StarterLayout.Off);
            Center(layout != StarterLayout.Off);
            var row = mode == ChatIntroMode.Empty ? Row() : null;
            var items = _centered ? Suggestions(row, layout) : [];
            _cards.Show(items.Count > 0 ? layout : StarterLayout.Off, items);
            if (mode != ChatIntroMode.Empty) return;
            var name = HermesCoreIntro.BotName(row?.Name, _ctx.Session.Profile);
            _head.DisplayName = _ctx.Session.Profile;
            _head.Bot = row?.Model;
            _title.Text = name;
            var lines = HermesCoreIntro.Lines(name, row?.Role, row?.About);
            _role.Text = lines.Role ?? "";
            _role.Visibility = lines.Role == null ? Visibility.Collapsed : Visibility.Visible;
            _body.Text = HermesCoreIntro.Body(lines);
            _body.FontSize = lines.About == null ? 14 : 12;
            _body.Visibility = _centered && lines.About == null ? Visibility.Collapsed : Visibility.Visible;
            _body.MaxLines = _centered ? 2 : lines.About == null ? 0 : 4;
            _info.Visibility = row != null && ShellBotActions() != null ? Visibility.Visible : Visibility.Collapsed;
            _name.Visibility = HermesCoreIntro.CanName(_ctx.Session.Title) ? Visibility.Visible : Visibility.Collapsed;
        }

        private static BotActions? ShellBotActions() => Pages.ShellPage.Current?.Actions;

        private void ShowInfo()
        {
            if (ListsHub.Current?.Bots.Bot(_ctx.Session.Profile) is { } row && ShellBotActions() is { } actions)
                _ = actions.ShowInfoAsync(row);
        }
    }

    /// The roster row's parts the intro draws (BotRow; its description is the Mac's `rowDescription`).
    private sealed record BotRowRef(string Name, string? Role, string? About, Hermes.Core.Model.Bot? Model)
    {
        public BotRowRef(Hermes.Core.Bots.BotRow row) : this(row.Name, row.Role, row.Model.Description, row.Model) { }
    }
}
