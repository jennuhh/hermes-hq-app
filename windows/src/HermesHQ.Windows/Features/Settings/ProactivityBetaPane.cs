using System.Text.Json.Nodes;
using Hermes.Core.Capabilities;
using Hermes.Core.Settings;
using HermesHQ.Features.Capabilities;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace HermesHQ.Features.Settings;

/// [proactivity-beta] Settings › General › Proactivity (Beta) (App/Settings/ProactivityBetaPage.swift).
/// [proactivity-settings] The front door, as on the Mac: a header that says the state in plain words with the bot
/// picker beside it, the switch and the way into the Proactivity page right under it, the everyday check-in settings
/// (each saves as it changes), what is waiting right now with Check In Now, and an InfoBar for what just happened.
/// Words come from `ProactivityBeta` (Hermes.Core/Settings/ProactivityBeta.cs), which the tests hold.
internal static class ProactivityBetaPane
{
    /// The Settings row's glyph (Segoe Fluent "Brightness": a sun, as the Mac's sunrise).
    public const string Glyph = "";

    private const string GOpenPage = "", GClock = "", GCalendar = "", GLooks = "",
        GQuiet = "", GMessage = "", GAlarm = "", GTrack = "", GShield = "", GWarn = "";

    private enum PhaseKind { Loading, NotInstalled, NeedsRestart, Ready, Failed }
    private enum FeedbackPlace { Setup, Main, Checkins, RightNow }

    public static FrameworkElement Make(SettingsPage page)
    {
        var host = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        AutomationProperties.SetAutomationId(host, "settings.proactivity-beta-page");

        var bots = BotChoices();
        var profile = bots.FirstOrDefault(b => b.Id == "default").Id ?? (bots.Count > 0 ? bots[0].Id : "default");
        var phase = PhaseKind.Loading;
        ProactivityStatus? status = null;
        ProactivityStatus? confirmedStatus = null;
        string? failedMessage = null;
        (string Words, InfoBarSeverity Severity, FeedbackPlace Place)? feedback = null;
        var feedbackSerial = 0;
        var editSerial = 0;
        var inFlightEdits = new List<(int Id, string Key, Func<ProactivityStatus, ProactivityStatus> Apply)>();
        var pendingCounts = new Dictionary<string, int>();
        var debouncedTimers = new Dictionary<string, DispatcherQueueTimer>();
        var saveChain = Task.CompletedTask;
        var openDropDowns = 0;
        var deferredDraw = false;
        var disposed = false;
        DispatcherQueueTimer? feedbackTimer = null;
        DispatcherQueueTimer? pollTimer = null;
        var pollTicks = 0;

        bool IsPending(string key) => pendingCounts.TryGetValue(key, out var count) && count > 0;
        void BumpPending(string key, int delta)
        {
            pendingCounts.TryGetValue(key, out var cur);
            var next = Math.Max(0, cur + delta);
            if (next == 0) pendingCounts.Remove(key);
            else pendingCounts[key] = next;
        }

        string BotName() => bots.FirstOrDefault(b => b.Id == profile).Name is { Length: > 0 } name
            ? name
            : (profile == "default" ? "Hermes" : DisplayName.Title(profile));

        void SetContent(FrameworkElement next)
        {
            if (disposed) return;
            UiTree.DeactivateProgressRings(host);
            host.Content = next;
        }

        void Dispatch(Action work)
        {
            if (disposed) return;
            if (host.DispatcherQueue is { } q) q.TryEnqueue(() => { if (!disposed) work(); });
            else work();
        }

        void RecomputeStatus()
        {
            if (confirmedStatus is not { } baseStatus) return;
            var cur = baseStatus;
            foreach (var edit in inFlightEdits) cur = edit.Apply(cur);
            status = cur;
            SyncPoll(cur);
        }

        void StopPoll()
        {
            pollTimer?.Stop();
            pollTimer = null;
            pollTicks = 0;
        }

        void SyncPoll(ProactivityStatus? s)
        {
            if (s is not { CheckingInNow: true })
            {
                StopPoll();
                return;
            }
            if (pollTimer != null || host.DispatcherQueue is not { } q) return;
            var asked = profile;
            pollTicks = 0;
            pollTimer = q.CreateTimer();
            pollTimer.Interval = TimeSpan.FromSeconds(5);
            pollTimer.IsRepeating = true;
            pollTimer.Tick += async (_, _) =>
            {
                if (disposed || asked != profile || ++pollTicks > 36 || AppState.Client is not { } client)
                {
                    StopPoll();
                    return;
                }
                try
                {
                    var fresh = await new ProactivityBetaApi(client.Session).StatusAsync(asked);
                    if (disposed || asked != profile) return;
                    confirmedStatus = fresh;
                    RecomputeStatus();
                    Dispatch(RequestDraw);
                }
                catch (Exception) { /* retry on next tick */ }
            };
            pollTimer.Start();
        }

        // A notice clears itself after 4 seconds; an error stays until the next action.
        void Say(string words, FeedbackPlace place, InfoBarSeverity severity = InfoBarSeverity.Success)
        {
            feedbackSerial++;
            var serial = feedbackSerial;
            feedback = (words, severity, place);
            feedbackTimer?.Stop();
            if (severity != InfoBarSeverity.Error && host.DispatcherQueue is { } q)
            {
                feedbackTimer = q.CreateTimer();
                feedbackTimer.Interval = TimeSpan.FromSeconds(4);
                feedbackTimer.IsRepeating = false;
                feedbackTimer.Tick += (_, _) =>
                {
                    if (serial != feedbackSerial || disposed) return;
                    feedback = null;
                    RequestDraw();
                };
                feedbackTimer.Start();
            }
        }

        void ClearFeedback()
        {
            feedbackSerial++;
            feedbackTimer?.Stop();
            feedback = null;
        }

        void RequestDraw()
        {
            if (disposed) return;
            if (openDropDowns > 0) { deferredDraw = true; return; }
            deferredDraw = false;
            Draw();
        }

        async Task RefreshAsync(bool blank = false)
        {
            if (AppState.Client is not { } client)
            {
                phase = PhaseKind.Failed;
                failedMessage = "Sign in to a gateway to set up Proactivity.";
                Dispatch(RequestDraw);
                return;
            }
            var asked = profile;
            if (blank || phase != PhaseKind.Ready)
            {
                phase = PhaseKind.Loading;
                Dispatch(RequestDraw);
            }

            var api = new ProactivityBetaApi(client.Session);
            try
            {
                var loaded = await api.StatusAsync(asked);
                if (asked != profile) return;
                confirmedStatus = loaded;
                phase = PhaseKind.Ready;
                RecomputeStatus();
                if (PluginPagesService.PageFor(ProactivityBeta.PluginName, asked) == null) PluginPagesService.Refresh();
                Dispatch(RequestDraw);
                return;
            }
            catch (Exception ex) when (!ProactivityBetaApi.IsRouteMissing(ex))
            {
                if (asked != profile) return;
                if (phase == PhaseKind.Ready) Say(ProactivityBetaApi.ErrorWords(ex), FeedbackPlace.Main, InfoBarSeverity.Error);
                else
                {
                    phase = PhaseKind.Failed;
                    failedMessage = ProactivityBetaApi.ErrorWords(ex);
                }
                Dispatch(RequestDraw);
                return;
            }
            catch (Exception)
            {
                // 404 on `/status`: check installed plugins to tell NeedsRestart from NotInstalled.
            }

            try
            {
                var caps = CapabilitiesServices.Api ?? new CapabilitiesApi(client.Session, client.Rpc);
                var installed = await caps.PluginsAsync(asked);
                if (asked != profile) return;
                if (ProactivityBetaApi.ClassifyMissingRoute(installed) == ProactivityMissingState.NeedsRestart)
                {
                    var found = installed.FirstOrDefault(ProactivityBetaApi.IsProactivityPlugin);
                    if (found is { Enabled: false })
                    {
                        try { await caps.PluginAsync(new PluginAction.Toggle(found.Key ?? found.Name, true), asked); }
                        catch (Exception) { /* best effort before restart */ }
                    }
                    phase = PhaseKind.NeedsRestart;
                }
                else
                {
                    phase = PhaseKind.NotInstalled;
                }
            }
            catch (Exception)
            {
                phase = PhaseKind.NotInstalled;
            }
            Dispatch(RequestDraw);
        }

        async Task InstallAsync()
        {
            if (IsPending("install") || AppState.Client is not { } client) return;
            BumpPending("install", 1);
            ClearFeedback();
            Dispatch(RequestDraw);
            try
            {
                var caps = CapabilitiesServices.Api ?? new CapabilitiesApi(client.Session, client.Rpc);
                var result = await caps.PluginAsync(new PluginAction.Install(ProactivityBeta.PluginSource, false, true, null), profile);
                if (result.ConsentRequired)
                {
                    Say($"Hermes asks to confirm this one in its terminal: hermes plugins install {ProactivityBeta.PluginSource} --enable",
                        FeedbackPlace.Setup, InfoBarSeverity.Error);
                    return;
                }
                if (!result.Ok && result.Name == null)
                {
                    Say(result.Warnings.FirstOrDefault() ?? "Couldn’t install Proactivity.", FeedbackPlace.Setup, InfoBarSeverity.Error);
                    return;
                }
                PluginPagesService.Refresh();
                await RefreshAsync();
                Say($"Installed for {BotName()}. It starts off, so turn it on when you’re ready.",
                    phase == PhaseKind.NeedsRestart ? FeedbackPlace.Setup : FeedbackPlace.Main);
            }
            catch (Exception ex)
            {
                Say(ProactivityBetaApi.ErrorWords(ex, "Couldn’t install Proactivity."), FeedbackPlace.Setup, InfoBarSeverity.Error);
            }
            finally
            {
                BumpPending("install", -1);
                Dispatch(RequestDraw);
            }
        }

        // Serializes PATCH calls so rapid edits never reorder or roll back to an unsaved optimistic state.
        void EnqueueSet(string key, JsonNode? value, FeedbackPlace place, Func<ProactivityStatus, ProactivityStatus> apply,
            string? note = null, InfoBarSeverity noteSeverity = InfoBarSeverity.Success, int debounceMs = 0)
        {
            if (confirmedStatus == null || AppState.Client is not { } client) return;
            if (feedback?.Severity == InfoBarSeverity.Error) ClearFeedback();
            var editId = ++editSerial;
            if (debouncedTimers.Remove(key, out var existingTimer))
            {
                existingTimer.Stop();
                inFlightEdits.RemoveAll(e => e.Key == key);
            }
            inFlightEdits.Add((editId, key, apply));
            RecomputeStatus();
            var asked = profile;
            Dispatch(RequestDraw);

            void Send()
            {
                if (disposed || asked != profile) return;
                BumpPending(key, 1);
                var previous = saveChain;
                saveChain = RunAsync();

                async Task RunAsync()
                {
                    try { await previous; } catch (Exception) { /* continue chain */ }
                    if (disposed || asked != profile) { BumpPending(key, -1); return; }
                    var api = new ProactivityBetaApi(client.Session);
                    try
                    {
                        var updated = await api.UpdateSettingsAsync(new JsonObject { [key] = value?.DeepClone() }, asked);
                        if (disposed || asked != profile) return;
                        confirmedStatus = updated;
                        inFlightEdits.RemoveAll(e => e.Id == editId);
                        RecomputeStatus();
                        if (note != null) Say(note, place, noteSeverity);
                    }
                    catch (Exception ex)
                    {
                        if (disposed || asked != profile) return;
                        inFlightEdits.RemoveAll(e => e.Id == editId);
                        RecomputeStatus();
                        Say(ProactivityBetaApi.ErrorWords(ex, "Couldn’t save that change."), place, InfoBarSeverity.Error);
                    }
                    finally
                    {
                        BumpPending(key, -1);
                        Dispatch(RequestDraw);
                    }
                }
            }

            if (debounceMs > 0 && host.DispatcherQueue is { } q)
            {
                var timer = q.CreateTimer();
                timer.Interval = TimeSpan.FromMilliseconds(debounceMs);
                timer.IsRepeating = false;
                timer.Tick += (_, _) =>
                {
                    debouncedTimers.Remove(key);
                    Send();
                };
                debouncedTimers[key] = timer;
                timer.Start();
            }
            else
            {
                Send();
            }
        }

        async Task CheckInAsync()
        {
            if (IsPending("checkin") || AppState.Client is not { } client) return;
            BumpPending("checkin", 1);
            if (feedback?.Severity == InfoBarSeverity.Error) ClearFeedback();
            var asked = profile;
            Dispatch(RequestDraw);
            var api = new ProactivityBetaApi(client.Session);
            try
            {
                await api.CheckInAsync(asked);
                if (asked != profile) return;
                Say($"Check-in started. Look in {BotName()}’s chat.", FeedbackPlace.RightNow);
                try
                {
                    confirmedStatus = await api.StatusAsync(asked);
                    RecomputeStatus();
                }
                catch (Exception) { /* the next refresh reads it */ }
            }
            catch (Exception ex)
            {
                if (asked != profile) return;
                Say(ProactivityBetaApi.ErrorWords(ex, "Couldn’t start a check-in."), FeedbackPlace.RightNow, InfoBarSeverity.Error);
            }
            finally
            {
                BumpPending("checkin", -1);
                Dispatch(RequestDraw);
            }
        }

        string MainBotName() =>
            AppState.Client?.Bots?.FirstOrDefault(b => b.IsDefault)?.DisplayName is { Length: > 0 } name ? name : "Your Main Bot";

        async Task AskMainBotToRestartAsync()
        {
            if (IsPending("restart") || AppState.Client is not { } client) return;
            BumpPending("restart", 1);
            ClearFeedback();
            Dispatch(RequestDraw);
            try
            {
                var mainBot = client.Bots?.FirstOrDefault(b => b.IsDefault) ?? client.Bots?.FirstOrDefault(b => b.Name == "default");
                if (mainBot == null)
                {
                    Say("Couldn’t find your main bot to ask for a restart.", FeedbackPlace.Setup, InfoBarSeverity.Error);
                    return;
                }
                var chatId = await client.BotChatIdAsync(mainBot);
                var prompt = ProactivityBetaApi.RestartPrompt(BotName());
                Navigator.Go(new ChatDestination(mainBot.Name, chatId, mainBot.DisplayName, Draft: prompt));
                Say($"Opened {mainBot.DisplayName}’s chat with a restart request. Click Check Again once Hermes is back.", FeedbackPlace.Setup);
            }
            catch (Exception ex)
            {
                Say(ProactivityBetaApi.ErrorWords(ex, "Couldn’t open your main bot’s chat."), FeedbackPlace.Setup, InfoBarSeverity.Error);
            }
            finally
            {
                BumpPending("restart", -1);
                Dispatch(RequestDraw);
            }
        }

        // ---------------------------------------------------------------- Drawing

        (string Glyph, string Ink, string Words, string Dot) Look()
        {
            switch (phase)
            {
                case PhaseKind.Loading: return (Glyph, "TextFillColorTertiaryBrush", "Checking…", "TextFillColorTertiaryBrush");
                case PhaseKind.NotInstalled: return (Glyph, "HQOrangeBrush", "Not installed", "TextFillColorTertiaryBrush");
                case PhaseKind.NeedsRestart: return (Glyph, "HQOrangeBrush", "Almost ready", "SystemFillColorCautionBrush");
                case PhaseKind.Failed: return (Glyph, "TextFillColorTertiaryBrush", "Can’t check right now", "SystemFillColorCriticalBrush");
            }
            if (status is not { } s) return (Glyph, "TextFillColorTertiaryBrush", "Checking…", "TextFillColorTertiaryBrush");
            var headline = ProactivityBeta.Headline(s);
            return headline.Tone switch
            {
                ProactivityTone.Off => (Glyph, "TextFillColorTertiaryBrush", headline.Words, "TextFillColorTertiaryBrush"),
                ProactivityTone.Warn => (GWarn, "SystemFillColorCautionBrush", headline.Words, "SystemFillColorCautionBrush"),
                ProactivityTone.Quiet => (GQuiet, "AccentFillColorDefaultBrush", headline.Words, "TextFillColorTertiaryBrush"),
                ProactivityTone.Busy => (Glyph, "HQOrangeBrush", headline.Words, "TextFillColorSecondaryBrush"),
                _ => (Glyph, "HQOrangeBrush", headline.Words, "SystemFillColorSuccessBrush"),
            };
        }

        void WatchDropDown(ComboBox combo)
        {
            combo.DropDownOpened += (_, _) => openDropDowns++;
            combo.DropDownClosed += (_, _) =>
            {
                openDropDowns = Math.Max(0, openDropDowns - 1);
                if (openDropDowns == 0 && deferredDraw) Dispatch(RequestDraw);
            };
        }

        UIElement Header()
        {
            var look = Look();
            var grid = new Grid { Padding = new Thickness(14, 14, 14, 14), ColumnSpacing = 14 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            // The 44 px tile: the glyph in the state's ink over a soft wash of the same ink (theme brushes only).
            var tile = new Grid { Width = 44, Height = 44, VerticalAlignment = VerticalAlignment.Center };
            tile.Children.Add(new Border { CornerRadius = new CornerRadius(10), Background = Kit.B(look.Ink), Opacity = 0.15 });
            tile.Children.Add(new FontIcon
            {
                Glyph = look.Glyph, FontSize = 20, Foreground = Kit.B(look.Ink),
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            });
            AutomationProperties.SetAccessibilityView(tile, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            grid.Children.Add(tile);

            var words = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            titleRow.Children.Add(new TextBlock { Text = "Proactivity", FontSize = 18, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
            titleRow.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(7, 1, 7, 2),
                VerticalAlignment = VerticalAlignment.Center,
                Background = Kit.B("SubtleFillColorSecondaryBrush"),
                Child = new TextBlock { Text = "Beta", FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = Kit.B("TextFillColorSecondaryBrush") },
            });
            words.Children.Add(titleRow);
            var statusLine = new Grid { ColumnSpacing = 6 };
            statusLine.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            statusLine.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            statusLine.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse { Width = 8, Height = 8, Fill = Kit.B(look.Dot), VerticalAlignment = VerticalAlignment.Center });
            var statusText = new TextBlock
            {
                Text = look.Words, FontSize = 13, TextWrapping = TextWrapping.Wrap,
                Foreground = Kit.B(look.Dot == "SystemFillColorCautionBrush" || look.Dot == "SystemFillColorCriticalBrush" ? look.Dot : "TextFillColorSecondaryBrush"),
            };
            AutomationProperties.SetAutomationId(statusText, "proactivity.status");
            Grid.SetColumn(statusText, 1);
            statusLine.Children.Add(statusText);
            words.Children.Add(statusLine);
            Grid.SetColumn(words, 1);
            grid.Children.Add(words);

            if (bots.Count > 1)
            {
                var picker = new ComboBox
                {
                    MinWidth = 120, MaxWidth = 200, VerticalAlignment = VerticalAlignment.Center,
                    CornerRadius = new CornerRadius(ThemeService.State.ShapeRadius(ShapeRole.Control, 6)),
                };
                WatchDropDown(picker);
                foreach (var b in bots) picker.Items.Add(b.Name);
                picker.SelectedIndex = Math.Max(0, bots.FindIndex(b => b.Id == profile));
                AutomationProperties.SetName(picker, "Bot");
                AutomationProperties.SetAutomationId(picker, "proactivity.bot-picker");
                picker.SelectionChanged += (_, _) =>
                {
                    if (picker.SelectedIndex < 0 || picker.SelectedIndex >= bots.Count) return;
                    var next = bots[picker.SelectedIndex].Id;
                    if (next == profile) return;
                    profile = next;
                    pendingCounts.Clear();
                    inFlightEdits.Clear();
                    foreach (var t in debouncedTimers.Values) t.Stop();
                    debouncedTimers.Clear();
                    StopPoll();
                    ClearFeedback();
                    status = null;
                    confirmedStatus = null;
                    _ = RefreshAsync(blank: true);
                };
                Grid.SetColumn(picker, 2);
                grid.Children.Add(picker);
            }
            return Kit.Section(null, null, grid);
        }

        UIElement? FeedbackBar(FeedbackPlace place)
        {
            if (feedback is not { } f || f.Place != place) return null;
            var bar = new InfoBar
            {
                IsOpen = true,
                IsClosable = true,
                Message = f.Words,
                Severity = f.Severity,
            };
            AutomationProperties.SetAutomationId(bar, f.Severity == InfoBarSeverity.Error ? "proactivity.error" : "proactivity.notice");
            bar.Closed += (_, _) => ClearFeedback();
            return bar;
        }

        Grid Busy(UIElement control, bool busy)
        {
            var wrap = new Grid { ColumnSpacing = 8 };
            wrap.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            wrap.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            if (control is FrameworkElement fe) fe.VerticalAlignment = VerticalAlignment.Center;
            wrap.Children.Add(control);
            if (busy)
            {
                var ring = new ProgressRing { IsActive = true, Width = 16, Height = 16, VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(ring, 1);
                wrap.Children.Add(ring);
            }
            return wrap;
        }

        UIElement TimeRow(string glyph, string title, string key, string current, Func<ProactivityStatus, string, ProactivityStatus> apply, string id, bool enabled = true) =>
            Kit.Picker(glyph, title, null,
                ProactivityBeta.HalfHours(current).Select(t => (ProactivityBeta.ClockWords(t), t)).ToList(), current,
                next => { if (next != current) EnqueueSet(key, next, FeedbackPlace.Checkins, s => apply(s, next)); },
                id, enabled: enabled);

        UIElement OpenPageRow(ProactivityStatus? s)
        {
            var target = PluginPagesService.PageFor(ProactivityBeta.PluginName, profile) ?? ProactivityBeta.FallbackPage;
            return Kit.Nav(GOpenPage, "Open Proactivity", ProactivityBeta.BridgeSummary(s),
                () => PluginPagesService.Open(target, profile), "proactivity.open-page");
        }

        void Draw()
        {
            var sections = new List<UIElement?> { Header() };

            switch (phase)
            {
                case PhaseKind.Loading:
                    var loadingRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Padding = new Thickness(14, 12, 14, 12) };
                    loadingRow.Children.Add(new ProgressRing { IsActive = true, Width = 18, Height = 18 });
                    loadingRow.Children.Add(new TextBlock { Text = "Checking Proactivity…", VerticalAlignment = VerticalAlignment.Center, Foreground = Kit.B("TextFillColorSecondaryBrush") });
                    AutomationProperties.SetAutomationId(loadingRow, "proactivity.loading");
                    sections.Add(Kit.Section(null, null, loadingRow));
                    break;

                case PhaseKind.NotInstalled:
                    sections.Add(Kit.Section(null, null,
                        Kit.Row(GTrack, "Keeps track", "Notices what’s left open in your chats, like a reply you promised or a date to keep."),
                        Kit.Row(Glyph, "Morning check-ins", $"One calm message in {BotName()}’s chat each morning with what needs you."),
                        Kit.Row(GShield, "Read-only, always", "It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you.")));
                    var installing = IsPending("install");
                    var installBtn = new Button
                    {
                        Content = installing ? "Installing…" : $"Install for {BotName()}",
                        Style = (Style)Application.Current.Resources["AccentButtonStyle"],
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        Padding = new Thickness(16, 8, 16, 8),
                        IsEnabled = !installing,
                        CornerRadius = new CornerRadius(ThemeService.State.ShapeRadius(ShapeRole.Control, 6)),
                    };
                    installBtn.Click += (_, _) => _ = InstallAsync();
                    AutomationProperties.SetAutomationId(installBtn, "proactivity.install");
                    var installWrap = new StackPanel { Spacing = 6 };
                    installWrap.Children.Add(installBtn);
                    installWrap.Children.Add(Kit.Footer("Starts off by default. You choose when to turn it on."));
                    sections.Add(installWrap);
                    sections.Add(FeedbackBar(FeedbackPlace.Setup));
                    break;

                case PhaseKind.NeedsRestart:
                    var restartInfo = new StackPanel { Spacing = 4, Padding = new Thickness(14, 12, 14, 12) };
                    restartInfo.Children.Add(new TextBlock { Text = "Hermes needs a restart to finish installing.", FontSize = 13, TextWrapping = TextWrapping.Wrap, Foreground = Kit.B("TextFillColorSecondaryBrush") });
                    var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Padding = new Thickness(14, 4, 14, 12) };
                    var askRestart = Kit.Push($"Ask {MainBotName()} to Restart Hermes", () => _ = AskMainBotToRestartAsync());
                    askRestart.IsEnabled = !IsPending("restart");
                    AutomationProperties.SetAutomationId(askRestart, "proactivity.ask-restart");
                    var checkAgain = Kit.Push("Check Again", () => _ = RefreshAsync());
                    AutomationProperties.SetAutomationId(checkAgain, "proactivity.check-again");
                    actions.Children.Add(askRestart);
                    actions.Children.Add(checkAgain);
                    sections.Add(Kit.Section(null, null, restartInfo, actions));
                    sections.Add(FeedbackBar(FeedbackPlace.Setup));
                    break;

                case PhaseKind.Failed:
                    var failWrap = new StackPanel { Spacing = 12, Padding = new Thickness(14, 18, 14, 18), HorizontalAlignment = HorizontalAlignment.Center };
                    failWrap.Children.Add(new TextBlock
                    {
                        Text = failedMessage ?? "Couldn’t reach Hermes.", TextWrapping = TextWrapping.Wrap,
                        TextAlignment = TextAlignment.Center, Foreground = Kit.B("TextFillColorSecondaryBrush"),
                    });
                    var retry = Kit.Push("Try Again", () => _ = RefreshAsync());
                    retry.HorizontalAlignment = HorizontalAlignment.Center;
                    AutomationProperties.SetAutomationId(retry, "proactivity.retry");
                    failWrap.Children.Add(retry);
                    sections.Add(Kit.Section(null, null, failWrap));
                    break;

                case PhaseKind.Ready when status is { } s:
                    var mainFooter = s.Enabled && ProactivityBeta.ScheduleTrouble(s)
                        ? "Hermes couldn’t set its timer for the morning check-in. Check In Now still works. It only reads and tells you."
                        : "It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you.";
                    sections.Add(Kit.Section(null, mainFooter,
                        Kit.Toggle(Glyph, $"On for {BotName()}", "Keeps track and checks in. Read-only.", s.Enabled,
                            on => EnqueueSet("enabled", on, FeedbackPlace.Main, x => x with { Enabled = on },
                                on ? $"On for {BotName()}." : $"Off for {BotName()}.",
                                on ? InfoBarSeverity.Success : InfoBarSeverity.Informational),
                            "proactivity.enable-toggle"),
                        OpenPageRow(s)));
                    sections.Add(FeedbackBar(FeedbackPlace.Main));

                    if (s.Enabled)
                    {
                        if (s.HasScheduleSettings)
                        {
                            var observeOnly = s.IsObserveOnly;
                            var messages = new NumberBox
                            {
                                Minimum = 0, Maximum = 10, Value = s.MessagesLimit24h, Width = 96, SmallChange = 1, LargeChange = 1,
                                SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact,
                            };
                            AutomationProperties.SetName(messages, "Messages a Day");
                            AutomationProperties.SetAutomationId(messages, "proactivity.messages-a-day");
                            messages.ValueChanged += (_, e) =>
                            {
                                if (double.IsNaN(e.NewValue)) { messages.Value = s.MessagesLimit24h; return; }
                                var next = Math.Clamp((int)Math.Round(e.NewValue), 0, 10);
                                if (next != s.MessagesLimit24h)
                                    EnqueueSet("daily_message_budget", next, FeedbackPlace.Checkins, x => x with { MessagesLimit24h = next }, debounceMs: 400);
                            };

                            var rows = new List<UIElement?>
                            {
                                Kit.Toggle(Glyph, "Morning Check-In", null, s.MorningCheckin,
                                    on => EnqueueSet("morning_checkin", on, FeedbackPlace.Checkins, x => x with { MorningCheckin = on }),
                                    "proactivity.morning-checkin", enabled: !observeOnly),
                            };
                            if (s.MorningCheckin && !observeOnly)
                            {
                                rows.Add(TimeRow(GClock, "Time", "checkin_time", s.CheckinTime, (x, v) => x with { CheckinTime = v }, "proactivity.checkin-time"));
                                rows.Add(Kit.Picker(GCalendar, "Days", null, ProactivityBeta.DayChoices.Select(d => (d.Title, d.Value)).ToList(), s.CheckinDays,
                                    next => { if (next != s.CheckinDays) EnqueueSet("checkin_days", next, FeedbackPlace.Checkins, x => x with { CheckinDays = next }); },
                                    "proactivity.checkin-days"));
                            }
                            if (!s.ScoutToolsEnabled)
                            {
                                var offRow = Kit.Row(GLooks, "Daytime Looks", "Needs Connected apps",
                                    new TextBlock { Text = "Off", VerticalAlignment = VerticalAlignment.Center, Foreground = Kit.B("TextFillColorSecondaryBrush") },
                                    "proactivity.daytime-looks");
                                offRow.Opacity = 0.6;
                                rows.Add(offRow);
                            }
                            else
                            {
                                rows.Add(Kit.Picker(GLooks, "Daytime Looks", null, ProactivityBeta.LookChoices.Select(l => (l.Title, l.Value)).ToList(), s.LiveRadarHours,
                                    next => { if (next != s.LiveRadarHours) EnqueueSet("live_radar_hours", next, FeedbackPlace.Checkins, x => x with { LiveRadarHours = next }); },
                                    "proactivity.daytime-looks", enabled: !observeOnly));
                            }
                            rows.Add(TimeRow(GQuiet, "Quiet From", "quiet_start", s.QuietStart, (x, v) => x with { QuietStart = v }, "proactivity.quiet-start"));
                            rows.Add(TimeRow(GQuiet, "Quiet Until", "quiet_end", s.QuietEnd, (x, v) => x with { QuietEnd = v }, "proactivity.quiet-end"));
                            rows.Add(Kit.Row(GMessage, "Messages a Day", null,
                                Busy(messages, IsPending("daily_message_budget")), "proactivity.messages-a-day.row"));
                            sections.Add(Kit.Section("Check-ins",
                                observeOnly
                                    ? "Set to keep track only. Change it on the Proactivity page."
                                    : "Nothing arrives in quiet hours. Daytime looks check for anything new between check-ins.",
                                [.. rows]));
                            sections.Add(FeedbackBar(FeedbackPlace.Checkins));
                        }

                        var checking = IsPending("checkin") || s.CheckingInNow;
                        var checkInBtn = Kit.Push(checking ? "Checking In…" : "Check In Now", () => _ = CheckInAsync());
                        checkInBtn.IsEnabled = !checking;
                        AutomationProperties.SetAutomationId(checkInBtn, "proactivity.checkin-now");
                        var checkInWrap = new StackPanel { Padding = new Thickness(14, 10, 14, 10) };
                        checkInWrap.Children.Add(Busy(checkInBtn, checking));
                        sections.Add(Kit.Section("Right Now",
                            $"Posts a check-in in {BotName()}’s chat right away. More settings live on the Proactivity page.",
                            Kit.Value("Waiting on You", s.Waiting == 0 ? "None" : s.Waiting.ToString(), "proactivity.waiting"),
                            Kit.Value("Open Items", ProactivityBeta.OpenItemsWords(s), "proactivity.open-items"),
                            Kit.Value(ProactivityBeta.UsageTodayLabel(s), ProactivityBeta.MessagesTodayWords(s), "proactivity.messages-today"),
                            Kit.Value("Last Looked", ProactivityBeta.LastLookedWords(s.LastCheckAt), "proactivity.last-looked"),
                            checkInWrap));
                        sections.Add(FeedbackBar(FeedbackPlace.RightNow));
                    }

                    var version = Kit.Footer($"{ProactivityBeta.PageLabel} {s.Version} · for {BotName()}");
                    version.HorizontalAlignment = HorizontalAlignment.Center;
                    AutomationProperties.SetAutomationId(version, "proactivity.version");
                    sections.Add(version);
                    break;
            }

            SetContent(Kit.Page([.. sections]));
        }

        void OnPagesChanged() => Dispatch(RequestDraw);
        PluginPagesService.Changed += OnPagesChanged;

        host.Unloaded += (_, _) =>
        {
            disposed = true;
            feedbackTimer?.Stop();
            StopPoll();
            foreach (var t in debouncedTimers.Values) t.Stop();
            debouncedTimers.Clear();
            PluginPagesService.Changed -= OnPagesChanged;
            UiTree.DeactivateProgressRings(host);
        };

        Draw();
        _ = RefreshAsync();
        return host;
    }

    private static List<(string Id, string Name)> BotChoices()
    {
        var visible = CapabilitiesServices.Bots().Select(b => (b.Name, b.DisplayName)).ToList();
        return visible.Count > 0 ? visible : [("default", "Hermes")];
    }
}
