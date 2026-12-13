using Hermes.Core.PhoneCalls;
using HermesHQ.Features.Kanban;
using HermesHQ.Services;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using static HermesHQ.Features.Kanban.PageKit;

namespace HermesHQ.Features.PhoneCalls;

/// Dedicated Phone Call window (`PhoneCallScreen.swift` + `PhoneCallView.swift` port):
/// New Call form -> Review step -> Ringing -> Live (transcript + `ask_owner` prompt + Hang Up + message field)
/// -> Summary & Transcript view.
public sealed class PhoneCallWindow : Window
{
    private static PhoneCallWindow? _open;

    private readonly PhoneCallController _controller;
    private readonly DispatcherQueue _ui = DispatcherQueue.GetForCurrentThread();
    private readonly DispatcherTimer _tickTimer = new() { Interval = TimeSpan.FromSeconds(1) };

    private string? _viewingCallId;
    private PhoneStartIntent? _reviewed;
    private bool _callingOwner;
    private bool _sendResult = true;
    private string _greeting = "";
    private string? _replyQuestion;
    private TextBox? _replyBox;
    private Button? _sendWhisper;
    private bool _showTranscript;
    private bool _closed;
    private TextBlock? _activeStatusText;
    private string _replyDraft = "";
    private string _whisperDraft = "";

    // Form draft state
    private string _toText = "";
    private string _nameText = "";
    private string _goalText = "";
    private PhoneVoicemailChoice _voicemail = PhoneVoicemailChoice.HangUp;
    private string? _chatProfile;
    private string? _chatSessionId;
    private string? _formError;

    private readonly Grid _root = new();
    private readonly StackPanel _body = new() { Spacing = 12, Padding = new Thickness(20, 12, 20, 20) };
    private readonly Border _footer = new() { Padding = new Thickness(16, 10, 16, 14), BorderThickness = new Thickness(0, 1, 0, 0) };
    private readonly TextBlock _headerTitle = Text("Phone Call", 16, bold: true, wrap: false);

    public static void Show(PhoneCallController controller, PhoneStartIntent? prefill = null, string? callId = null, bool startInReview = false)
    {
        if (_open != null)
        {
            _open.ApplyStart(prefill, callId, startInReview);
            _open.Activate();
            return;
        }
        var win = new PhoneCallWindow(controller, prefill, callId, startInReview);
        _open = win;
        win.Closed += (_, _) =>
        {
            if (_open == win) _open = null;
        };
        win.Activate();
    }

    internal static void CloseOpen() => _open?.Close();

    private PhoneCallWindow(PhoneCallController controller, PhoneStartIntent? prefill, string? callId, bool startInReview)
    {
        _controller = controller;
        Title = "Hermes Phone Call";
        AppWindow.Resize(new Windows.Graphics.SizeInt32(520, 700));

        var bar = new Grid { Padding = new Thickness(16, 12, 16, 8), ColumnSpacing = 8 };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.Children.Add(_headerTitle);

        var settingsBtn = Quiet("Settings…", () => _ = PhoneCallsFeature.OpenSettingsAsync(_root.XamlRoot));
        Grid.SetColumn(settingsBtn, 1);
        bar.Children.Add(settingsBtn);

        _footer.BorderBrush = Brush("DividerStrokeColorDefaultBrush");

        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.Children.Add(bar);

        _scroller = new ScrollViewer { Content = _body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Grid.SetRow(_scroller, 1);
        _root.Children.Add(_scroller);
        Grid.SetRow(_footer, 2);
        _root.Children.Add(_footer);
        _root.RequestedTheme = Features.Settings.ThemeService.Dark ? ElementTheme.Dark : ElementTheme.Light;
        void OnThemeChanged() => DispatcherQueue.TryEnqueue(() =>
        {
            if (!_closed) _root.RequestedTheme = Features.Settings.ThemeService.Dark ? ElementTheme.Dark : ElementTheme.Light;
        });
        Features.Settings.ThemeService.Changed += OnThemeChanged;
        Content = _root;

        _controller.Changed += OnControllerChanged;
        _tickTimer.Tick += (_, _) => UpdateActiveElapsed();
        Closed += (_, _) =>
        {
            _closed = true;
            Features.Settings.ThemeService.Changed -= OnThemeChanged;
            _tickTimer.Stop();
            _controller.Changed -= OnControllerChanged;
        };

        ApplyStart(prefill, callId, startInReview);
    }

    private void ApplyStart(PhoneStartIntent? prefill, string? callId, bool startInReview)
    {
        _formError = null;
        _showTranscript = false;
        _reviewed = null;
        _scroller?.ChangeView(null, 0, null, true);
        if (callId != null)
        {
            _viewingCallId = callId;
        }
        else if (prefill != null)
        {
            _viewingCallId = null;
            _toText = prefill.To;
            _nameText = prefill.TargetName ?? "";
            _goalText = prefill.Goal;
            _voicemail = prefill.Voicemail;
            _chatProfile = prefill.ChatProfile;
            _chatSessionId = prefill.ChatSessionId;
            _callingOwner = prefill.CallingOwner;
            _sendResult = prefill.SendResult;
            _greeting = prefill.Greeting ?? "";
            if (startInReview && _controller.IsReady) ReviewDraft();
        }
        else if (_controller.ActiveCall != null)
        {
            _viewingCallId = _controller.ActiveCall.Id;
        }
        Render();
    }

    private void OnControllerChanged()
    {
        if (_closed || AppShutdown.Stopping) return;
        _ui.TryEnqueue(() => { if (!_closed && !AppShutdown.Stopping) Render(); });
    }

    private void UpdateActiveElapsed()
    {
        if (_closed || AppShutdown.Stopping) return;
        if (_controller.ActiveCall is { IsActive: true } call && _activeStatusText != null)
            _activeStatusText.Text = ActiveStatusLabel(call, DateTimeOffset.UtcNow);
    }

    private static string ActiveStatusLabel(PhoneCallRecord call, DateTimeOffset now)
    {
        var timer = PhoneFormatting.FormatTimer(call.Elapsed(now));
        return call.State switch
        {
            PhoneCallState.Dialing => "Dialing…",
            PhoneCallState.Ringing => "Ringing…",
            PhoneCallState.OnHold => $"On Hold · {timer}",
            PhoneCallState.Ending => "Ending call…",
            _ => call.VoicemailDetected ? $"Voicemail · {timer}" : $"Connected · {timer}",
        };
    }

    private ScrollViewer? _scroller;
    private Grid? _whisperDock;
    private TextBox? _whisperBox;
    private string? _lastActiveSignature;

    private string ActiveCallSignature(PhoneCallRecord call)
    {
        var last = call.Lines.Count > 0 ? call.Lines[^1] : null;
        return $"{call.Id}|{call.State}|{(call.IsMuted ? '1' : '0')}|{(call.VoicemailDetected ? '1' : '0')}|{call.PendingQuestion?.ToolCallId}|{call.Lines.Count}|{last?.Id}|{last?.Text}|{call.Error}|{call.WatchIssue}|{_controller.Sending}";
    }

    private void Render()
    {
        if (_closed || AppShutdown.Stopping) return;

        var active = _controller.ActiveCall;
        if (active is { IsActive: true })
        {
            _viewingCallId = active.Id;
            if (!_tickTimer.IsEnabled) _tickTimer.Start();
            var sig = ActiveCallSignature(active);
            if (sig == _lastActiveSignature && _body.Children.Count > 0)
            {
                UpdateActiveElapsed();
                return;
            }
            var prevOffset = _scroller?.VerticalOffset ?? 0;
            var atBottom = prevOffset >= (_scroller?.ScrollableHeight ?? 0) - 12;
            var question = active.PendingQuestion?.ToolCallId;
            var changedQuestion = _replyQuestion != question;
            if (changedQuestion) { _replyDraft = ""; _replyQuestion = question; }
            var restoreFocus = !changedQuestion && _replyBox is { FocusState: not FocusState.Unfocused };
            var cursor = _replyBox?.SelectionStart ?? 0;
            _replyBox = null;
            _lastActiveSignature = sig;
            _activeStatusText = null;
            _body.Children.Clear();
            RenderActiveCall(active);
            if (restoreFocus && _replyBox != null)
            {
                _replyBox.Focus(FocusState.Programmatic);
                _replyBox.SelectionStart = Math.Min(cursor, _replyBox.Text.Length);
            }
            _ui.TryEnqueue(() =>
            {
                if (_closed || _scroller == null || _lastActiveSignature != sig) return;
                var target = changedQuestion && question != null ? 0 : atBottom && question == null ? _scroller.ScrollableHeight : prevOffset;
                _scroller.ChangeView(null, target, null, disableAnimation: true);
            });
            return;
        }

        _lastActiveSignature = null;
        _activeStatusText = null;
        _body.Children.Clear();
        _footer.Child = null;
        _footer.Visibility = Visibility.Collapsed;
        _whisperDock = null;
        _whisperBox = _replyBox = null;
        _sendWhisper = null;
        _replyQuestion = null;
        _whisperDraft = _replyDraft = "";

        _tickTimer.Stop();

        if (_viewingCallId != null && _controller.FindCall(_viewingCallId) is { IsDone: true } finished)
        {
            RenderSummary(finished);
            return;
        }

        if (_reviewed is { } reviewed && reviewed.ReviewedRevision != _controller.SetupRevision)
        {
            _reviewed = null;
            _formError = "Phone settings changed. Review the call again before dialing.";
        }
        if (_reviewed is { } intent) RenderReviewForm(intent);
        else RenderComposeForm();
    }

    private void RenderComposeForm()
    {
        _headerTitle.Text = "New Phone Call";
        if (!_controller.IsReady)
        {
            var setupNotice = new StackPanel { Spacing = 8 };
            setupNotice.Children.Add(Text("Finish Phone Setup", 14, bold: true));
            setupNotice.Children.Add(Text("Connect your samplehost API key, outbound number, voice connection, and AI assistant to place calls.", 13, color: Secondary));
            setupNotice.Children.Add(Push("Open Phone Settings…", () => _ = PhoneCallsFeature.OpenSettingsAsync(_root.XamlRoot), accent: true));
            _body.Children.Add(Card(setupNotice, 12));
        }

        if (_formError != null) _body.Children.Add(Text(_formError, 14, color: Critical));
        var who = new ComboBox { Header = "Who are you calling?", HorizontalAlignment = HorizontalAlignment.Stretch };
        who.Items.Add("Someone else");
        who.Items.Add("Myself");
        who.SelectedIndex = _callingOwner ? 1 : 0;
        who.SelectionChanged += (_, _) => _callingOwner = who.SelectedIndex == 1;
        AutomationProperties.SetAutomationId(who, "phone.form.who");
        _body.Children.Add(who);
        void Field(string label, string id, string value, string hint, Action<string> write, bool multiline = false)
        {
            var field = new TextBox
            {
                Header = label, Text = value, PlaceholderText = hint, AcceptsReturn = multiline,
                TextWrapping = multiline ? TextWrapping.Wrap : TextWrapping.NoWrap, MinHeight = multiline ? 78 : 32,
            };
            AutomationProperties.SetAutomationId(field, "phone.form." + id);
            field.TextChanged += (_, _) => write(field.Text);
            _body.Children.Add(field);
        }
        Field("Phone number with country code", "to", _toText, "+1 212 555 0142", s => _toText = s);
        Field("Name (optional)", "name", _nameText, "Dentist’s office", s => _nameText = s);
        Field("Purpose and what to ask", "goal", _goalText, "Ask about appointments on Tuesday morning.", s => _goalText = s, true);
        Field("Opening line (optional)", "greeting", _greeting, "Use an automatic introduction", s => _greeting = s);

        _body.Children.Add(Header("If Voicemail Answers"));
        var vmStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16 };
        var hang = new RadioButton { Content = "Hang up", GroupName = "phone-vm", IsChecked = _voicemail == PhoneVoicemailChoice.HangUp };
        var leave = new RadioButton { Content = "Leave a message", GroupName = "phone-vm", IsChecked = _voicemail == PhoneVoicemailChoice.LeaveMessage };
        hang.Checked += (_, _) => _voicemail = PhoneVoicemailChoice.HangUp;
        leave.Checked += (_, _) => _voicemail = PhoneVoicemailChoice.LeaveMessage;
        vmStack.Children.Add(hang);
        vmStack.Children.Add(leave);
        _body.Children.Add(vmStack);

        var reviewBtn = Push("Review Call", () =>
        {
            ReviewDraft();
            _scroller?.ChangeView(null, 0, null, true);
            Render();
        }, accent: true);
        reviewBtn.IsEnabled = _controller.IsReady && !_controller.ChangingSetup;
        AutomationProperties.SetAutomationId(reviewBtn, "phone.form.review");
        reviewBtn.HorizontalAlignment = HorizontalAlignment.Right;
        _footer.Child = reviewBtn;
        _footer.Visibility = Visibility.Visible;
    }

    private void ReviewDraft()
    {
        _formError = null;
        try
        {
            _reviewed = _controller.Review(new PhoneStartIntent(_toText, _goalText, _nameText, _voicemail,
                _chatProfile, _chatSessionId, _callingOwner, _greeting, _sendResult));
        }
        catch (Exception ex)
        {
            _reviewed = null;
            _formError = PhoneMessages.Format(ex);
        }
    }

    private void RenderReviewForm(PhoneStartIntent intent)
    {
        _headerTitle.Text = "Review Call";
        var setup = intent.ReviewedSetup!;
        if (_formError != null) _body.Children.Add(Text(_formError, 14, color: Critical));
        var summary = new StackPanel { Spacing = 8 };
        var number = PhoneFormatting.FormatShown(intent.To);
        summary.Children.Add(Text(intent.TargetName ?? (intent.CallingOwner ? "Myself" : number), 18, bold: true));
        if (intent.TargetName != null || intent.CallingOwner) summary.Children.Add(Text(number, 15));
        summary.Children.Add(Text($"From {PhoneFormatting.FormatShown(setup.FromNumber)}", 13, color: Secondary));
        summary.Children.Add(Header("Purpose"));
        summary.Children.Add(Text(intent.Goal));
        summary.Children.Add(Header("Opening Line"));
        summary.Children.Add(Text(intent.OpeningLine));
        summary.Children.Add(Header("If Voicemail Answers"));
        summary.Children.Add(Text(intent.Voicemail == PhoneVoicemailChoice.LeaveMessage ? "Leave a message" : "Hang up"));
        summary.Children.Add(Text(setup.RecordCalls ? "Recording on" : "Recording off", bold: true));
        _body.Children.Add(Card(summary, 14));
        if (setup.SendResultsToChat && !string.IsNullOrWhiteSpace(intent.ChatSessionId) && !string.IsNullOrWhiteSpace(intent.ChatProfile))
        {
            var send = new CheckBox { Content = "Send results to the original chat", IsChecked = intent.SendResult };
            AutomationProperties.SetAutomationId(send, "phone.review.results");
            send.Checked += (_, _) => { _sendResult = true; _reviewed = intent with { SendResult = true }; };
            send.Unchecked += (_, _) => { _sendResult = false; _reviewed = intent with { SendResult = false }; };
            _body.Children.Add(send);
            _body.Children.Add(Text("Includes the number, purpose, outcome, summary and your answers.", 13, color: Secondary));
        }
        else _body.Children.Add(Text("Results stay out of chat.", 13, color: Secondary));
        _body.Children.Add(Text("samplehost receives the call details and bills your account. Stay in HQ to answer questions. Calls end after 30 minutes.", 13, color: Secondary));

        var actions = new Grid();
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actions.Children.Add(Quiet("Edit", () => { _reviewed = null; _formError = null; Render(); }));
        var callBtn = Push("Place Call", () => _ = DialFromReviewAsync(), accent: true);
        callBtn.IsEnabled = _controller.IsReady && !_controller.ChangingSetup;
        AutomationProperties.SetAutomationId(callBtn, "phone.review.call");
        Grid.SetColumn(callBtn, 2);
        actions.Children.Add(callBtn);
        _footer.Child = actions;
        _footer.Visibility = Visibility.Visible;
    }

    private async Task DialFromReviewAsync()
    {
        _formError = null;
        try
        {
            if (_reviewed is not { } intent || _controller.ActiveCall is { IsActive: true }) return;
            var call = await _controller.DialAsync(intent);
            _viewingCallId = call.Id;
            _reviewed = null;
            Render();
        }
        catch (Exception ex)
        {
            _formError = PhoneMessages.Format(ex, PhoneCallsFeature.KeyStore.ReadKey(_controller.AccountId));
            _scroller?.ChangeView(null, 0, null, true);
            Render();
        }
    }

    private async Task EndCallAsync(PhoneCallRecord call)
    {
        if (call.IsLive && !await ConfirmAsync(_root.XamlRoot, "End this call?",
            "This disconnects the assistant and the person on the line.", "Hang Up", "Keep Calling")) return;
        if (!_closed && _controller.ActiveCall is { IsActive: true } current && current.Id == call.Id)
            await _controller.HangupAsync(PhoneLocalEnd.YouHungUp);
    }

    private async Task ReplyAsync(PhoneQuestion question, string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        if (await _controller.AnswerQuestionAsync(question.ToolCallId, text) && _replyQuestion == question.ToolCallId)
            _replyDraft = "";
    }

    private async Task WhisperAsync()
    {
        var draft = _whisperDraft;
        if (string.IsNullOrWhiteSpace(draft)) return;
        if (await _controller.TellAssistantAsync(draft) && _whisperDraft == draft)
        {
            _whisperDraft = "";
            if (_whisperBox != null) _whisperBox.Text = "";
        }
    }

    private void RenderActiveCall(PhoneCallRecord call)
    {
        var now = DateTimeOffset.UtcNow;
        _headerTitle.Text = call.DisplayTarget;

        // Status hero card
        var hero = new StackPanel { Spacing = 8 };
        var statusRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var stateColor = call.PendingQuestion != null ? Red : call.IsLive ? Green : Blue;
        statusRow.Children.Add(Dot(stateColor, 10));
        _activeStatusText = Text(ActiveStatusLabel(call, now), 15, bold: true);
        statusRow.Children.Add(_activeStatusText);
        hero.Children.Add(statusRow);
        hero.Children.Add(Text(PhoneFormatting.FormatShown(call.To), 12, color: Secondary));
        var goal = Text(call.Goal, 13, color: Secondary);
        if (call.Goal.Length > 180)
        {
            var expanded = new Expander { Header = "Purpose", Content = goal, HorizontalAlignment = HorizontalAlignment.Stretch };
            hero.Children.Add(expanded);
        }
        else hero.Children.Add(goal);
        if (call.Error != null) hero.Children.Add(Text(call.Error, 14, color: Critical));
        if (call.WatchIssue != null)
            hero.Children.Add(Text("Call updates are delayed. " + call.WatchIssue + " HQ will retry automatically.", 13, color: Caution));

        // Live call controls: Mute, Hold, Hang Up
        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 6, 0, 0) };
        if (call.IsLive && _controller.SupportsMediaControls)
        {
            var muteBtn = Push(call.IsMuted ? "Unmute" : "Mute", () => _ = _controller.ToggleMuteAsync());
            var holdBtn = Push(call.IsOnHold ? "Resume" : "Hold", () => _ = _controller.ToggleHoldAsync());
            controls.Children.Add(muteBtn);
            controls.Children.Add(holdBtn);
        }
        var hangupBtn = Push(call.State == PhoneCallState.Ending ? "Ending…" : call.IsLive ? "Hang Up" : "Cancel Call",
            () => _ = EndCallAsync(call));
        hangupBtn.IsEnabled = call.State != PhoneCallState.Ending;
        hangupBtn.Foreground = Critical;
        AutomationProperties.SetAutomationId(hangupBtn, "phone.live.hangup");
        controls.Children.Add(hangupBtn);
        hero.Children.Add(controls);
        _body.Children.Add(Card(hero, 14));

        // `ask_owner` question card when assistant pauses for input
        if (call.IsLive && call.PendingQuestion is { } q)
        {
            var qStack = new StackPanel { Spacing = 8 };
            qStack.Children.Add(Text("Assistant needs your answer", 12, bold: true, color: Critical));
            qStack.Children.Add(Text(q.Question, 15, bold: true));

            if (q.Choices.Count > 0)
            {
                var choicesRow = new StackPanel { Spacing = 6 };
                foreach (var choice in q.Choices)
                {
                    var c = choice;
                    var choiceButton = Push(c, () => _ = ReplyAsync(q, c), accent: true);
                    choiceButton.Content = Text(c);
                    choiceButton.IsEnabled = !_controller.Sending;
                    choicesRow.Children.Add(choiceButton);
                }
                qStack.Children.Add(choicesRow);
            }

            var replyGrid = new Grid { ColumnSpacing = 8 };
            replyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            replyGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var replyBox = _replyBox = new TextBox { PlaceholderText = "Type an answer…", Text = _replyDraft };
            AutomationProperties.SetName(replyBox, "Your answer");
            replyBox.TextChanged += (_, _) => { if (_replyBox == replyBox) _replyDraft = replyBox.Text; };
            replyGrid.Children.Add(replyBox);
            var sendAns = Push("Reply", () => _ = ReplyAsync(q, replyBox.Text), accent: true);
            sendAns.IsEnabled = !_controller.Sending && !string.IsNullOrWhiteSpace(replyBox.Text);
            replyBox.TextChanged += (_, _) => sendAns.IsEnabled = !_controller.Sending && !string.IsNullOrWhiteSpace(replyBox.Text);
            Grid.SetColumn(sendAns, 1);
            replyGrid.Children.Add(sendAns);
            qStack.Children.Add(replyGrid);

            var qCard = Card(qStack, 12);
            qCard.BorderBrush = Critical;
            _body.Children.Add(qCard);
        }

        // Live transcript stream
        _body.Children.Add(Header("Live Transcript"));
        if (call.Lines.Count == 0)
        {
            _body.Children.Add(Text(call.IsLive ? "Listening for speech…" : "Waiting for answer…", 13, color: Secondary));
        }
        else
        {
            foreach (var line in call.Lines)
                _body.Children.Add(TranscriptBubble(line, call.DisplayTarget));
        }

        // Bottom whisper dock ("Tell the assistant") — reused across polls so typing never loses focus.
        if (call.IsLive)
        {
            if (_whisperDock == null)
            {
                var dock = new Grid { ColumnSpacing = 8 };
                dock.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                dock.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var box = _whisperBox = new TextBox { PlaceholderText = "Tell the assistant something…", Text = _whisperDraft };
                AutomationProperties.SetName(box, "Tell the assistant");
                var sendBtn = _sendWhisper = Push("Send", () => _ = WhisperAsync());
                box.TextChanged += (_, _) =>
                {
                    if (_whisperBox != box) return;
                    _whisperDraft = box.Text;
                    sendBtn.IsEnabled = !_controller.Sending && !string.IsNullOrWhiteSpace(box.Text);
                };
                dock.Children.Add(box);
                Grid.SetColumn(sendBtn, 1);
                dock.Children.Add(sendBtn);
                _whisperDock = dock;
            }
            if (_sendWhisper != null) _sendWhisper.IsEnabled = !_controller.Sending && !string.IsNullOrWhiteSpace(_whisperDraft);
            if (!ReferenceEquals(_footer.Child, _whisperDock)) _footer.Child = _whisperDock;
            _footer.Visibility = Visibility.Visible;
        }
        else
        {
            _footer.Child = null;
            _footer.Visibility = Visibility.Collapsed;
        }
    }

    private void RenderSummary(PhoneCallRecord call)
    {
        var now = DateTimeOffset.UtcNow;
        if (_controller.HistorySaveFailed) _body.Children.Add(PhoneCallsFeature.HistoryWarning(_controller));
        _headerTitle.Text = _showTranscript ? "Transcript" : call.DisplayTarget;

        if (_showTranscript)
        {
            _body.Children.Add(Quiet("‹ Back to Summary", () => { _showTranscript = false; Render(); }));
            if (call.Lines.Count == 0)
                _body.Children.Add(Text("No transcript was captured for this call.", 13, color: Secondary));
            else
                foreach (var line in call.Lines) _body.Children.Add(TranscriptBubble(line, call.DisplayTarget));
            return;
        }

        var titleCard = new StackPanel { Spacing = 6 };
        titleCard.Children.Add(Text(PhoneCallPresentation.Title(call), 18, bold: true));
        titleCard.Children.Add(Text(PhoneCallPresentation.WhatHappened(call), 14));
        _body.Children.Add(Card(titleCard, 14));

        if (call.QAs.Count > 0)
        {
            _body.Children.Add(Header("Questions Answered"));
            var qaStack = new StackPanel { Spacing = 6 };
            foreach (var qa in call.QAs)
            {
                qaStack.Children.Add(Text("Q: " + qa.Question, 13, bold: true));
                qaStack.Children.Add(Text("A: " + qa.Answer, 13, color: Secondary));
            }
            _body.Children.Add(Card(qaStack, 12));
        }

        _body.Children.Add(Header("Call Details"));
        var factsStack = new StackPanel { Spacing = 6 };
        foreach (var (label, value) in PhoneCallPresentation.Facts(call, now))
        {
            var row = new Grid { ColumnSpacing = 10 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.Children.Add(Text(label, 12, color: Secondary));
            var val = Text(value, 13);
            Grid.SetColumn(val, 1);
            row.Children.Add(val);
            factsStack.Children.Add(row);
        }
        _body.Children.Add(Card(factsStack, 12));

        var actions = new StackPanel { Spacing = 8 };
        if (call.Lines.Count > 0)
            actions.Children.Add(Push($"Transcript ({call.Lines.Count})", () => { _showTranscript = true; Render(); }));
        actions.Children.Add(Push("Call Again", () =>
        {
            ApplyStart(new PhoneStartIntent(call.To, call.Goal, call.TargetName, call.Voicemail, call.ChatProfile, call.ChatSessionId,
                call.CallingOwner, call.Greeting, call.ResultDelivery != PhoneResultDeliveryState.Skipped), null, startInReview: true);
        }, accent: true));
        if (call.Outcome?.Kind == PhoneOutcomeKind.Voicemail && call.Voicemail == PhoneVoicemailChoice.HangUp)
        {
            actions.Children.Add(Push("Leave a Message", () =>
            {
                ApplyStart(new PhoneStartIntent(call.To, call.Goal, call.TargetName, PhoneVoicemailChoice.LeaveMessage, call.ChatProfile, call.ChatSessionId,
                call.CallingOwner, call.Greeting, call.ResultDelivery != PhoneResultDeliveryState.Skipped), null, startInReview: true);
            }));
        }
        actions.Children.Add(Quiet("Copy Summary & Transcript", () =>
        {
            var key = PhoneCallsFeature.KeyStore.ReadKey(_controller.AccountId);
            Copy(PhoneCallPresentation.ShareText(call, key));
        }));
        _body.Children.Add(actions);

        var doneBtn = Push("Done", Close);
        doneBtn.HorizontalAlignment = HorizontalAlignment.Right;
        _footer.Child = doneBtn;
        _footer.Visibility = Visibility.Visible;
    }

    private static FrameworkElement TranscriptBubble(PhoneTranscriptLine line, string remoteLabel)
    {
        var who = line.Speaker switch
        {
            PhoneSpeaker.Assistant => "Assistant",
            PhoneSpeaker.Them => remoteLabel,
            PhoneSpeaker.You => line.Pending ? "You (sending…)" : "You",
            _ => "System",
        };
        var accentColor = line.Speaker switch
        {
            PhoneSpeaker.You => Blue,
            PhoneSpeaker.Assistant => Green,
            _ => Rgb(0x8E, 0x8E, 0x93),
        };
        var stack = new StackPanel { Spacing = 2 };
        stack.Children.Add(Text(who, 11, bold: true, color: Solid(accentColor)));
        stack.Children.Add(Text(line.Text, 13));
        return Card(stack, 9);
    }
}
