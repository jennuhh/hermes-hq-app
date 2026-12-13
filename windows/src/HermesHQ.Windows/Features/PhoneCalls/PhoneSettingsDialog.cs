using Hermes.Core.PhoneCalls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using static HermesHQ.Features.Kanban.PageKit;

namespace HermesHQ.Features.PhoneCalls;

/// Keeps the WinUI interaction state separate from provider reads, approvals and persistence.
public static class PhoneSettingsDialog
{
    private static readonly string[] VoicePresets =
    [
        "samplehost.KokoroTTS.af_heart",
        "samplehost.KokoroTTS.am_adam",
        "samplehost.NaturalHD.astra",
        "samplehost.NaturalHD.orion",
    ];

    public static Task PresentAsync(XamlRoot? root, PhoneCallController controller, IsamplehostApi api, IPhoneKeyStore keys) =>
        new Editor(root, controller, api, keys).PresentAsync();

    private sealed class Editor(XamlRoot? root, PhoneCallController controller, IsamplehostApi api, IPhoneKeyStore keys)
    {
        private readonly PhoneSettingsSession _session = new(controller, api, keys);
        private readonly StackPanel _body = new() { Spacing = 10 };
        private readonly ScrollViewer _scroll = new() { MaxHeight = 560, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        private readonly ContentDialog _dialog = new() { Title = "Phone & Voice Settings", CloseButtonText = "Close" };
        private readonly PasswordBox _key = new() { Header = "samplehost API key", PasswordRevealMode = PasswordRevealMode.Hidden };
        private TextBlock? _status;
        private Button? _connect;
        private TextBlock? _keyHint;
        private bool _replacing;
        private bool _openGuide;
        private bool _approvedLink;
        private string? _activity;
        private string? _error;
        private string? _notice;
        private string _webhook = "";
        private IReadOnlyList<PhoneSetupCheckRow>? _diagnostics;
        private (string Title, string Message, string Action, Func<Task> Run)? _confirmation;
        private bool? _hasStoredKey;
        private bool Locked => _activity != null || controller.ChangingSetup || controller.ActiveCall is { IsActive: true };

        public async Task PresentAsync()
        {
            _scroll.Content = _body;
            _dialog.Content = _scroll;
            _dialog.PrimaryButtonClick += SaveClicked;
            _dialog.Closing += (_, args) => args.Cancel = _activity != null;
            AutomationProperties.SetAutomationId(_key, "phone.settings.key");
            _key.PasswordChanged += (_, _) => ValidateKey();
            _key.KeyDown += (_, args) =>
            {
                if (args.Key == global::Windows.System.VirtualKey.Enter && _connect?.IsEnabled == true)
                {
                    args.Handled = true;
                    VerifyKey();
                }
            };
            Render();
            if (_hasStoredKey == true) _ = RefreshAsync();
            // Only one ContentDialog may own a XamlRoot. Preserve the draft across a trip to the guide.
            do
            {
                _openGuide = false;
                await ShowAsync(root, _dialog);
                _key.Password = "";
                if (!_openGuide) break;
                await PhoneGuideDialog.PresentAsync(root);
                Render();
            } while (true);
        }

        private async void SaveClicked(ContentDialog sender, ContentDialogButtonClickEventArgs args)
        {
            var deferral = args.GetDeferral();
            try { args.Cancel = !await RunAsync("Saving call settings…", () => _session.SaveAsync(_approvedLink)); }
            finally { deferral.Complete(); }
        }

        private async Task<bool> RunAsync(string title, Func<Task> run, string? success = null, string? inputKey = null)
        {
            if (_activity != null) return false;
            _error = _notice = null;
            _activity = title;
            _diagnostics = null;
            _confirmation = null;
            Render(top: true);
            try
            {
                await run();
                _notice = success;
                _approvedLink = false;
                return true;
            }
            catch (Exception ex)
            {
                _error = PhoneMessages.Format(ex, inputKey ?? keys.ReadKey(controller.AccountId));
                return false;
            }
            finally
            {
                _activity = null;
                Render(top: true);
            }
        }

        private Task RefreshAsync() => RunAsync("Checking your samplehost account…", () => _session.RefreshAsync());

        private void Ask(string title, string message, string action, Func<Task> run)
        {
            _confirmation = (title, message, action, run);
            _error = _notice = null;
            Render(top: true);
        }

        private string Status() => _activity ?? (_hasStoredKey == null ? "Can’t Access Credential Locker"
            : !_hasStoredKey.Value ? "Not Connected"
            : _session.Inventory == null ? "Couldn’t Check Setup"
            : _session.Ready ? "Ready"
            : controller.SetupNeedsAttention ? "Setup Needs Attention"
            : !controller.Setup.HasRequiredFields ? "Finish Setup"
            : _session.Changed ? "Unsaved Changes" : "Couldn’t Check Setup");

        private void UpdateSave()
        {
            var visible = _hasStoredKey == true && !_replacing && _confirmation == null && _session.Inventory != null;
            _dialog.PrimaryButtonText = visible ? (_session.NeedsLink ? "Save and Link" : "Save") : "";
            _dialog.IsPrimaryButtonEnabled = visible && !Locked && _session.CanSave && (!_session.NeedsLink || _approvedLink);
            _dialog.CloseButtonText = visible && _session.Changed ? "Cancel" : "Close";
            if (_status != null) _status.Text = Status();
        }

        private void Changed()
        {
            _approvedLink = false;
            _diagnostics = null;
            _error = _notice = null;
            Render();
        }

        private void Render(bool top = false)
        {
            _body.Children.Clear();
            _connect = null;
            _keyHint = null;
            _hasStoredKey = _session.HasStoredKey;
            if (top) _scroll.ChangeView(null, 0, null, true);
            _status = Text(Status(), 17, bold: true);
            AutomationProperties.SetAutomationId(_status, "phone.settings.status");
            _body.Children.Add(_status);
            UpdateSave();
            if (_activity != null)
            {
                _body.Children.Add(new ProgressBar { IsIndeterminate = true });
                return;
            }
            if (_hasStoredKey == null)
            {
                _body.Children.Add(Text("HQ couldn’t read your saved key. Check Windows Credential Locker and try again."));
                _body.Children.Add(ActionButton("Try Again", "retry-key", () =>
                {
                    Render(top: true);
                    if (_hasStoredKey == true) _ = RefreshAsync();
                }));
                return;
            }
            if (controller.HistorySaveFailed) _body.Children.Add(PhoneCallsFeature.HistoryWarning(controller, () => Render()));
            if (_confirmation is { } confirm)
            {
                _body.Children.Add(Text(confirm.Title, 16, bold: true));
                _body.Children.Add(Text(confirm.Message));
                _body.Children.Add(Push(confirm.Action, () => _ = confirm.Run()));
                _body.Children.Add(Quiet("Cancel", () => { _confirmation = null; Render(); }));
                return;
            }
            if (_error != null)
            {
                var error = Text(_error, 14, color: Critical);
                AutomationProperties.SetAutomationId(error, "phone.settings.error");
                _body.Children.Add(error);
            }
            if (_notice != null) _body.Children.Add(Text(_notice, color: Success));
            if (Locked) _body.Children.Add(Text("Finish the current call before changing your calling setup.", color: Secondary));
            if (_diagnostics != null) RenderDiagnostics(_diagnostics);
            if (!_hasStoredKey.Value || _replacing) RenderKey();
            else
            {
                if (_session.Inventory is { } inventory) RenderChoices(inventory);
                RenderSharing();
                RenderAccount();
            }
            _body.Children.Add(ActionButton("Setup & How to Use", "guide", () => { _openGuide = true; _dialog.Hide(); }));
        }

        private void ValidateKey()
        {
            if (_connect == null || _keyHint == null) return;
            var valid = PhoneSettingsSession.CleanedKey(_key.Password) != null;
            _connect.IsEnabled = valid && !Locked;
            _keyHint.Visibility = _key.Password.Length > 0 && !valid ? Visibility.Visible : Visibility.Collapsed;
        }

        private void VerifyKey()
        {
            if (_connect?.IsEnabled != true || Locked) return;
            var input = _key.Password;
            _ = RunAsync("Verifying key…", async () =>
            {
                await _session.ConnectAsync(input);
                _key.Password = "";
                _webhook = "";
                _replacing = false;
            }, "Key verified and saved in Windows Credential Locker.", input);
        }

        private void RenderKey()
        {
            _body.Children.Add(Text(_replacing
                ? "Your current key and settings stay in place until the new key is verified. Your call history stays on this device."
                : "Use a samplehost API key, a voice number and a phone assistant. Calls are billed to your samplehost account."));
            _body.Children.Add(_key);
            _keyHint = Text("Paste just the key, without spaces or the word Bearer.", 13, color: Critical);
            _body.Children.Add(_keyHint);
            _connect = ActionButton(_replacing ? "Verify and Replace Key" : "Connect", "connect", VerifyKey, accent: true);
            ValidateKey();
            _body.Children.Add(_connect);
            if (_replacing) _body.Children.Add(Quiet("Cancel", () =>
            {
                _key.Password = "";
                _replacing = false;
                Changed();
            }));
            _body.Children.Add(Text("HQ sends the key directly to samplehost to check your account. Connecting doesn’t create or change anything in samplehost.", 13, color: Secondary));
            _body.Children.Add(new HyperlinkButton { Content = "Open samplehost Portal", NavigateUri = new Uri("https://portal.samplehost.invalid/") });
        }

        private void RenderChoices(PhoneInventory inventory)
        {
            if (_session.Ready)
                _body.Children.Add(Text("In a chat, choose More › Place Phone Call or ask your bot to prepare a call."));
            _body.Children.Add(Header("Calling Setup"));
            if (inventory.Numbers.Count == 0)
                _body.Children.Add(Text("Get an active voice number in samplehost, then refresh here."));
            else
                Picker("From number", "from", inventory.Numbers.Select(n => (n.PhoneNumber, PhoneFormatting.FormatShown(n.PhoneNumber))),
                    _session.Draft.FromNumber, id => _session.SelectNumber(inventory.Numbers.First(n => n.PhoneNumber == id)));

            if (inventory.Apps.Count > 0)
                Picker("Voice API connection", "connection", inventory.Apps.Select(a => (a.Id, (a.ApplicationName ?? a.Id) + (a.Active == false ? " (off)" : ""))),
                    _session.Draft.ConnectionId, id => _session.Draft = _session.Draft with { ConnectionId = id });
            if (PhoneConnectionResolver.NonCallControlWarning(_session.Number, _session.Draft.ConnectionId, inventory.Apps) is { } warning)
            {
                var note = Text(warning, 13, color: Caution);
                AutomationProperties.SetAutomationId(note, "phone.settings.texml-warning");
                _body.Children.Add(note);
            }

            var profileFailed = _diagnostics?.Any(row => row.Id == "profile" && row.State == PhoneSetupCheckState.Fail) == true;
            var repair = _session.App is { } app && (PhoneConnectionResolver.NeedsFix(app) || profileFailed);
            if (_session.Number != null && (inventory.Apps.Count == 0 || repair)) RenderConnection(repair);
            else if (_session.NeedsLink)
            {
                var approval = new CheckBox
                {
                    Content = Text($"Link {PhoneFormatting.FormatShown(_session.Draft.FromNumber)} to {_session.App?.ApplicationName ?? _session.App?.Id}. This changes where samplehost routes incoming calls."),
                    IsChecked = _approvedLink, IsEnabled = !Locked,
                };
                AutomationProperties.SetAutomationId(approval, "phone.settings.approve-link");
                approval.Checked += (_, _) => { _approvedLink = true; UpdateSave(); };
                approval.Unchecked += (_, _) => { _approvedLink = false; UpdateSave(); };
                _body.Children.Add(approval);
            }

            if (inventory.Assistants.Count > 0)
                Picker("AI assistant", "assistant", inventory.Assistants.Select(a => (a.Id, a.Name)),
                    _session.Draft.AssistantId, id => _session.Draft = _session.Draft with { AssistantId = id });
            else _body.Children.Add(Text("Create an assistant to speak on your calls."));
            var name = new TextBox { Header = "Your name (optional)", Text = _session.Draft.OwnerName,
                IsEnabled = !Locked, MaxLength = PhoneLimits.MaxNameChars };
            AutomationProperties.SetAutomationId(name, "phone.settings.name");
            name.TextChanged += (_, _) => { _session.Draft = _session.Draft with { OwnerName = name.Text }; UpdateSave(); };
            _body.Children.Add(name);
            if (!inventory.Assistants.Any(a => a.Name == PhoneAskOwner.AssistantName))
            {
                Picker("Voice for a new assistant", "voice",
                    new[] { ("", "Assistant default") }.Concat(VoicePresets.Select(v => (v, v))),
                    _session.Draft.PreferredVoice ?? "", id => _session.Draft = _session.Draft with { PreferredVoice = id == "" ? null : id });
                _body.Children.Add(ActionButton("Create Assistant", "create-assistant",
                    () => _ = RunAsync("Creating assistant…", () => _session.CreateAssistantAsync(), "Created a phone assistant in samplehost."), !Locked));
            }

            var record = new ToggleSwitch { Header = "Record calls", IsOn = _session.Draft.RecordCalls, IsEnabled = !Locked };
            AutomationProperties.SetAutomationId(record, "phone.settings.record");
            record.Toggled += (_, _) => { _session.Draft = _session.Draft with { RecordCalls = record.IsOn }; UpdateSave(); };
            _body.Children.Add(record);
            _body.Children.Add(Text("Saving applies recording to this samplehost assistant wherever it’s used. A dedicated assistant keeps other calls separate. Obtain any required consent.", 13, color: Secondary));
        }

        private void RenderConnection(bool repair)
        {
            _body.Children.Add(Text(repair ? "This connection needs to be active with a valid webhook and an outbound voice profile."
                : "Create a Voice API connection to use this number."));
            var webhook = new TextBox { Header = "Custom HTTPS webhook (optional)", Text = _webhook, IsEnabled = !Locked };
            AutomationProperties.SetAutomationId(webhook, "phone.settings.webhook-url");
            webhook.TextChanged += (_, _) => _webhook = webhook.Text;
            _body.Children.Add(webhook);
            _body.Children.Add(Text("Leave blank to keep a valid webhook or use HQ’s default. A custom URL receives call events from samplehost. Use only a server you control.", 13, color: Secondary));
            var title = repair ? "Fix Voice Connection" : "Create Voice Connection";
            _body.Children.Add(ActionButton(title, repair ? "fix-connection" : "create-connection", () =>
                Ask(title + "?", (repair ? "Activate this samplehost application and repair its webhook. HQ may link a different outbound profile if the current one is missing or disabled." : "Create a samplehost Voice API application and configure outbound calling.")
                    + (!repair || _session.NeedsLink ? $" This changes where incoming calls to {PhoneFormatting.FormatShown(_session.Draft.FromNumber)} are routed." : ""),
                    repair ? "Repair" : "Create and Link", () => RunAsync("Configuring voice connection…",
                        () => _session.ConfigureConnectionAsync(repair, _webhook), "Connection updated. Check your selections before saving.")), !Locked));
        }

        private void RenderSharing()
        {
            _body.Children.Add(Header("Chat Results"));
            var sharing = new ToggleSwitch { Header = "Send call results to the original chat", IsOn = _session.Draft.SendResultsToChat,
                IsEnabled = !controller.ChangingSetup && controller.ActiveCall?.State != PhoneCallState.Dialing };
            AutomationProperties.SetAutomationId(sharing, "phone.settings.results");
            sharing.Toggled += (_, _) =>
            {
                try { _session.SetSharing(sharing.IsOn); UpdateSave(); }
                catch (Exception ex) { _error = PhoneMessages.Format(ex); Render(top: true); }
            };
            _body.Children.Add(sharing);
            _body.Children.Add(Text("Turning this off immediately cancels unsent results. You can also opt out when reviewing a call.", 13, color: Secondary));
        }

        private void RenderAccount()
        {
            _body.Children.Add(Header("Account & Tools"));
            _body.Children.Add(ActionButton("Refresh from samplehost", "refresh", () => _ = RefreshAsync()));
            _body.Children.Add(ActionButton("Check My Setup", "check",
                () => _ = RunAsync("Checking your selections…", async () => _diagnostics = await _session.CheckAsync())));
            if (_session.Ready)
                _body.Children.Add(ActionButton("Optimize Assistant for Calls", "optimize", () =>
                    Ask("Optimize this assistant?", "This changes transcription, interruption handling, call timing, noise suppression and recording on the selected samplehost assistant wherever it’s used. Your custom greeting is preserved.",
                        "Optimize", () => RunAsync("Optimizing assistant…", () => _session.OptimizeAsync(), "Assistant updated.")), !Locked));
            _body.Children.Add(ActionButton("Replace API Key", "replace", () =>
            {
                _replacing = true;
                _key.Password = "";
                _error = _notice = null;
                _diagnostics = null;
                Render(top: true);
                _key.Focus(FocusState.Programmatic);
            }, !Locked));
            var disconnect = ActionButton("Disconnect", "disconnect", () => Ask("Disconnect samplehost?",
                "Remove this account’s key, settings, call history and unsent results from this device. Data already in chats and samplehost stays there.", "Disconnect",
                () => RunAsync("Disconnecting…", () => { _session.Disconnect(); _webhook = ""; return Task.CompletedTask; })), !Locked);
            disconnect.Foreground = Critical;
            _body.Children.Add(disconnect);
        }

        private void RenderDiagnostics(IReadOnlyList<PhoneSetupCheckRow> rows)
        {
            _body.Children.Add(Header("Setup Check"));
            foreach (var row in rows.OrderBy(r => r.State == PhoneSetupCheckState.Fail ? 0 : r.State == PhoneSetupCheckState.Pass ? 2 : 1))
            {
                var content = new StackPanel { Spacing = 4 };
                var label = row.State switch { PhoneSetupCheckState.Pass => "Passed", PhoneSetupCheckState.Warn => "Review",
                    PhoneSetupCheckState.Fail => "Needs attention", _ => "Couldn’t check" };
                content.Children.Add(Text($"{row.Title} · {label}", 14, bold: true));
                content.Children.Add(Text(row.Detail, 13, color: Secondary));
                if (row.Fix != null) content.Children.Add(Text(row.Fix, 13));
                _body.Children.Add(Card(content));
            }
        }

        private void Picker(string label, string id, IEnumerable<(string Id, string Label)> options, string? selected, Action<string> choose)
        {
            var picker = new ComboBox { Header = label, PlaceholderText = "Choose…", HorizontalAlignment = HorizontalAlignment.Stretch, IsEnabled = !Locked };
            AutomationProperties.SetAutomationId(picker, "phone.settings." + id);
            foreach (var option in options)
            {
                var item = new ComboBoxItem { Content = option.Label, Tag = option.Id };
                picker.Items.Add(item);
                if (option.Id == selected) picker.SelectedItem = item;
            }
            picker.SelectionChanged += (_, _) =>
            {
                if (picker.SelectedItem is not ComboBoxItem { Tag: string value } || value == selected) return;
                choose(value);
                Changed();
            };
            _body.Children.Add(picker);
        }

        private static Button ActionButton(string title, string id, Action action, bool enabled = true, bool accent = false)
        {
            var button = Push(title, action, accent);
            button.IsEnabled = enabled;
            AutomationProperties.SetAutomationId(button, "phone.settings." + id);
            return button;
        }
    }
}
