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
using Microsoft.UI.Xaml.Media;

namespace HermesHQ.Features.Settings;

/// [proactivity-beta] Settings › General › Proactivity (Beta) (App/Settings/ProactivityBetaPage.swift).
/// [proactivity-settings] Mirrors the Apple page: one section per question a person asks.
///   1. Status card (bot picker, live status headline, master switch).
///   2. Today (metrics strip, Check In Now, Open Proactivity Dashboard).
///   3. When It Checks In (Pace, Morning, Midday, Daytime Looks, Quiet Hours, quiet-hours clash checks).
///   4. How It Reaches You (How It Speaks Up, Where It Tells You, Extra Messages).
///   5. What It Watches (What It May Read, Watch For & Leave Alone, read-only promise).
internal static class ProactivityBetaPane
{
    /// The Settings row's glyph (Segoe Fluent "Brightness": a sun, as the Mac's sunrise).
    public const string Glyph = "\uE706";

    private const string GOpenPage = "\uE7C4", GClock = "\uE823", GCalendar = "\uE787", GLooks = "\uE890",
        GQuiet = "\uE708", GMessage = "\uE8BD", GTrack = "\uE9D5", GShield = "\uE83D", GWarn = "\uE7BA",
        GPace = "\uE945", GBolt = "\uE945", GSearch = "\uE721", GSliders = "\uE9E9", GPause = "\uE769",
        GApps = "\uE71D", GPeople = "\uE716", GCheck = "\uE73E";

    private enum PhaseKind { Loading, NotInstalled, NeedsRestart, Ready, Failed }
    private enum FeedbackPlace { Setup, Main, RightNow, Schedule, Limits, Sources, Delivery, Guidance, Behavior }

    /// Keeps the chosen bot across subpage push/pop round-trips on Windows SettingsPage.
    private static string? s_lastProfile;

    public static FrameworkElement Make(SettingsPage page)
    {
        var host = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        AutomationProperties.SetAutomationId(host, "settings.proactivity-beta-page");

        var bots = BotChoices();
        var profile = (s_lastProfile != null && bots.Any(b => b.Id == s_lastProfile) ? s_lastProfile : null)
            ?? bots.FirstOrDefault(b => b.Id == "default").Id
            ?? (bots.Count > 0 ? bots[0].Id : "default");
        s_lastProfile = profile;
        var phase = PhaseKind.Loading;
        ProactivityStatus? status = null;
        ProactivityStatus? confirmedStatus = null;
        string? failedMessage = null;
        (string Words, InfoBarSeverity Severity, FeedbackPlace Place)? feedback = null;
        var feedbackSerial = 0;
        var editSerial = 0;
        var inFlightEdits = new List<(int Id, string Key, bool Dispatched, Func<ProactivityStatus, ProactivityStatus> Apply)>();
        var pendingCounts = new Dictionary<string, int>();
        var debouncedTimers = new Dictionary<string, (DispatcherQueueTimer Timer, Action Flush)>();
        var saveChain = Task.CompletedTask;
        var openDropDowns = 0;
        var deferredDraw = false;
        var disposed = false;
        var mainAttached = true;
        var pushingSubpage = false;
        var subpageListeners = new List<Action>();
        DispatcherQueueTimer? feedbackTimer = null;
        DispatcherQueueTimer? pollTimer = null;
        var pollTicks = 0;

        DispatcherQueue? Queue() => page.DispatcherQueue ?? host.DispatcherQueue;

        void DisposeIfIdle()
        {
            if (mainAttached || subpageListeners.Count > 0 || pushingSubpage) return;
            disposed = true;
            feedbackTimer?.Stop();
            StopPoll();
            foreach (var t in debouncedTimers.Values) t.Timer.Stop();
            debouncedTimers.Clear();
            PluginPagesService.Changed -= OnPagesChanged;
        }

        void OpenSubpage(string title, Func<FrameworkElement> make)
        {
            pushingSubpage = true;
            try { page.Push(title, make); }
            finally { pushingSubpage = false; }
        }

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

        bool IsMainBot() => string.Equals(profile?.Trim(), "default", StringComparison.OrdinalIgnoreCase);

        void SetContent(FrameworkElement next)
        {
            if (disposed || !mainAttached) return;
            UiTree.DeactivateProgressRings(host);
            host.Content = next;
        }

        void Dispatch(Action work)
        {
            if (disposed) return;
            if (Queue() is { } q) q.TryEnqueue(() => { if (!disposed) work(); });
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
            if (pollTimer != null || Queue() is not { } q) return;
            var asked = profile;
            pollTicks = 0;
            pollTimer = q.CreateTimer();
            pollTimer.Interval = TimeSpan.FromSeconds(5);
            pollTimer.IsRepeating = true;
            pollTimer.Tick += async (_, _) =>
            {
                if (disposed || AppShutdown.Stopping || asked != profile || ++pollTicks > 36 || AppState.Client is not { } client)
                {
                    StopPoll();
                    return;
                }
                try
                {
                    var fresh = await new ProactivityBetaApi(client.Session).StatusAsync(asked);
                    if (disposed || AppShutdown.Stopping || asked != profile) return;
                    confirmedStatus = fresh;
                    RecomputeStatus();
                    Dispatch(RequestDraw);
                }
                catch (Exception) { /* retry on next tick */ }
            };
            pollTimer.Start();
        }

        void Say(string words, FeedbackPlace place, InfoBarSeverity severity = InfoBarSeverity.Success)
        {
            feedbackSerial++;
            var serial = feedbackSerial;
            feedback = (words, severity, place);
            feedbackTimer?.Stop();
            if (severity != InfoBarSeverity.Error && Queue() is { } q)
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
            if (mainAttached) Draw();
            foreach (var listener in subpageListeners.ToArray()) listener();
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

        void EnqueueSet(string key, JsonNode? value, FeedbackPlace place, Func<ProactivityStatus, ProactivityStatus> apply,
            string? note = null, InfoBarSeverity noteSeverity = InfoBarSeverity.Success, int debounceMs = 0) =>
            EnqueuePatch(new JsonObject { [key] = value?.DeepClone() }, key, place, apply, note, noteSeverity, debounceMs);

        // Serializes PATCH calls so rapid edits never reorder or roll back to an unsaved optimistic state.
        void EnqueuePatch(JsonObject fields, string pendingKey, FeedbackPlace place, Func<ProactivityStatus, ProactivityStatus> apply,
            string? note = null, InfoBarSeverity noteSeverity = InfoBarSeverity.Success, int debounceMs = 0)
        {
            if (confirmedStatus == null || AppState.Client is not { } client) return;
            if (feedback?.Severity == InfoBarSeverity.Error) ClearFeedback();
            var editId = ++editSerial;
            if (debouncedTimers.Remove(pendingKey, out var existing))
            {
                existing.Timer.Stop();
                inFlightEdits.RemoveAll(e => e.Key == pendingKey && !e.Dispatched);
            }
            inFlightEdits.Add((editId, pendingKey, debounceMs == 0, apply));
            RecomputeStatus();
            var asked = profile;
            Dispatch(RequestDraw);

            void Send()
            {
                if (disposed || asked != profile) return;
                for (var i = 0; i < inFlightEdits.Count; i++)
                {
                    if (inFlightEdits[i].Id == editId)
                        inFlightEdits[i] = inFlightEdits[i] with { Dispatched = true };
                }
                BumpPending(pendingKey, 1);
                var previous = saveChain;
                saveChain = RunAsync();

                async Task RunAsync()
                {
                    try { await previous; } catch (Exception) { /* continue chain */ }
                    if (disposed || asked != profile) { BumpPending(pendingKey, -1); return; }
                    var api = new ProactivityBetaApi(client.Session);
                    try
                    {
                        var updated = await api.UpdateSettingsAsync(fields, asked);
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
                        BumpPending(pendingKey, -1);
                        Dispatch(RequestDraw);
                    }
                }
            }

            if (debounceMs > 0 && Queue() is { } q)
            {
                var timer = q.CreateTimer();
                timer.Interval = TimeSpan.FromMilliseconds(debounceMs);
                timer.IsRepeating = false;
                timer.Tick += (_, _) =>
                {
                    debouncedTimers.Remove(pendingKey);
                    Send();
                };
                debouncedTimers[pendingKey] = (timer, Send);
                timer.Start();
            }
            else
            {
                Send();
            }
        }

        void FlushPending(string key)
        {
            if (!debouncedTimers.Remove(key, out var pending)) return;
            pending.Timer.Stop();
            pending.Flush();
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

        // ---------------------------------------------------------------- Shared UI Helpers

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

        UIElement HeaderRow()
        {
            var look = Look();
            var grid = new Grid { Padding = new Thickness(14, 14, 14, 14), ColumnSpacing = 14 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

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
                    s_lastProfile = next;
                    pendingCounts.Clear();
                    inFlightEdits.Clear();
                    foreach (var t in debouncedTimers.Values) t.Timer.Stop();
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
            return grid;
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

        UIElement? WarningBar(string? message)
        {
            if (string.IsNullOrWhiteSpace(message)) return null;
            return new InfoBar
            {
                IsOpen = true,
                IsClosable = false,
                Message = message,
                Severity = InfoBarSeverity.Warning,
            };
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

        Button NavNoteRow(string? glyph, string title, string? note, string? value, Action open, string id, bool warnValue = false)
        {
            var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            if (!string.IsNullOrWhiteSpace(value))
            {
                trailing.Children.Add(new TextBlock
                {
                    Text = value,
                    MaxWidth = Kit.DefaultPickerMaxWidth,
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    Foreground = Kit.B(warnValue ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush"),
                    VerticalAlignment = VerticalAlignment.Center,
                });
            }
            trailing.Children.Add(new FontIcon
            {
                Glyph = "\uE76C", FontSize = 11,
                Foreground = Kit.B("TextFillColorTertiaryBrush"),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var row = Kit.Row(glyph, title, note, trailing, id);
            var button = new Button
            {
                Content = row, Padding = new Thickness(0), HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(0), Tag = id,
            };
            AutomationProperties.SetName(button, string.IsNullOrWhiteSpace(value) ? title : $"{title}, {value}");
            AutomationProperties.SetAutomationId(button, id);
            button.Click += (_, _) => open();
            return button;
        }

        UIElement TimeRow(string glyph, string title, string key, string current, FeedbackPlace place,
            Func<ProactivityStatus, string, ProactivityStatus> apply, string id, bool enabled = true) =>
            Kit.Picker(glyph, title, null,
                ProactivityBeta.HalfHours(current).Select(t => (ProactivityBeta.ClockWords(t), t)).ToList(), current,
                next => { if (next != current) EnqueueSet(key, next, place, s => apply(s, next)); },
                id, enabled: enabled);

        UIElement RadioChoiceRow(ProactivityChoice choice, bool selected, Action pick, string id)
        {
            var rb = new RadioButton
            {
                IsChecked = selected,
                GroupName = $"proactivity.radio.{id.Split('.')[1]}",
                MinWidth = 0,
                Padding = new Thickness(8, 2, 0, 2),
                Content = new StackPanel
                {
                    Spacing = 2,
                    Children =
                    {
                        new TextBlock { Text = choice.Title, Foreground = Kit.B("TextFillColorPrimaryBrush"), TextWrapping = TextWrapping.Wrap },
                        new TextBlock { Text = choice.Detail, FontSize = 12, Foreground = Kit.B("TextFillColorSecondaryBrush"), TextWrapping = TextWrapping.Wrap },
                    },
                },
            };
            AutomationProperties.SetName(rb, choice.Title);
            AutomationProperties.SetAutomationId(rb, id);
            rb.Checked += (_, _) => { if (!selected) pick(); };
            var wrap = new Border { Padding = new Thickness(14, 8, 14, 8), Child = rb };
            return wrap;
        }

        UIElement MetricsStrip(ProactivityStatus s)
        {
            var outer = new StackPanel { Padding = new Thickness(14, 12, 14, 12), Spacing = 10 };
            var grid = new Grid { ColumnSpacing = 12 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            FrameworkElement Metric(string value, string label, string valueBrush, string id)
            {
                var col = new StackPanel { Spacing = 2 };
                var valBlock = new TextBlock
                {
                    Text = value, FontSize = 18, FontWeight = FontWeights.SemiBold,
                    Foreground = Kit.B(valueBrush),
                };
                AutomationProperties.SetAutomationId(valBlock, id);
                col.Children.Add(valBlock);
                col.Children.Add(new TextBlock
                {
                    Text = label, FontSize = 12, Foreground = Kit.B("TextFillColorSecondaryBrush"),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                });
                return col;
            }

            FrameworkElement Sep() => new Border
            {
                Width = 1, Height = 28, VerticalAlignment = VerticalAlignment.Center,
                Background = Kit.B("DividerStrokeColorDefaultBrush"),
            };

            var waiting = Metric(s.Waiting == 0 ? "0" : s.Waiting.ToString(), "Waiting",
                s.Waiting > 0 ? "HQOrangeBrush" : "TextFillColorPrimaryBrush", "proactivity.waiting");
            var open = Metric(s.OpenLoops.ToString(), "Open Items", "TextFillColorPrimaryBrush", "proactivity.open-items");
            var today = Metric(ProactivityBeta.MessagesTodayWords(s), s.InboxToChat ? "Sent Today" : "Ideas Today",
                "TextFillColorPrimaryBrush", "proactivity.messages-today");

            grid.Children.Add(waiting);
            var sep1 = Sep(); Grid.SetColumn(sep1, 1); grid.Children.Add(sep1);
            Grid.SetColumn(open, 2); grid.Children.Add(open);
            var sep2 = Sep(); Grid.SetColumn(sep2, 3); grid.Children.Add(sep2);
            Grid.SetColumn(today, 4); grid.Children.Add(today);
            outer.Children.Add(grid);

            var lastParts = new List<string> { $"Last looked {ProactivityBeta.LastLookedWords(s.LastCheckAt)}" };
            if (s.SnoozedLoops > 0) lastParts.Add($"{s.SnoozedLoops} snoozed");
            if (!string.IsNullOrWhiteSpace(s.LastCheckSummary)) lastParts.Add(s.LastCheckSummary);
            var lastLine = string.Join(" · ", lastParts);
            var footRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            footRow.Children.Add(new FontIcon { Glyph = GClock, FontSize = 11, Foreground = Kit.B("TextFillColorTertiaryBrush"), VerticalAlignment = VerticalAlignment.Center });
            var lastBlock = new TextBlock
            {
                Text = lastLine, FontSize = 12, Foreground = Kit.B("TextFillColorSecondaryBrush"),
                TextTrimming = TextTrimming.CharacterEllipsis,
            };
            AutomationProperties.SetAutomationId(lastBlock, "proactivity.last-looked");
            footRow.Children.Add(lastBlock);
            outer.Children.Add(footRow);
            return outer;
        }

        FrameworkElement SubpageHost(Func<FrameworkElement> render, Action? onUnload = null)
        {
            var subHost = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
            void RedrawSub()
            {
                if (disposed) return;
                UiTree.DeactivateProgressRings(subHost);
                subHost.Content = render();
            }
            subpageListeners.Add(RedrawSub);
            RedrawSub();
            subHost.Unloaded += (_, _) =>
            {
                subpageListeners.Remove(RedrawSub);
                onUnload?.Invoke();
                UiTree.DeactivateProgressRings(subHost);
                DisposeIfIdle();
            };
            return subHost;
        }

        // ---------------------------------------------------------------- Subpages

        FrameworkElement MorningSubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            var sections = new List<UIElement?>
            {
                Kit.Section(null, null,
                    Kit.Toggle(Glyph, "Morning Check-In", $"One short summary in {BotName()}’s chat each morning.", s.MorningCheckin,
                        on => EnqueueSet("morning_checkin", on, FeedbackPlace.Schedule, x => x with { MorningCheckin = on }),
                        "proactivity.morning-checkin")),
            };
            if (s.MorningCheckin)
            {
                var rows = new List<UIElement?>
                {
                    TimeRow(GClock, "Time", "checkin_time", s.CheckinTime, FeedbackPlace.Schedule, (x, v) => x with { CheckinTime = v }, "proactivity.checkin-time"),
                    Kit.Picker(GCalendar, "Days", null, ProactivityBeta.DayChoices.Select(d => (d.Title, d.Value)).ToList(), s.CheckinDays,
                        next => { if (next != s.CheckinDays) EnqueueSet("checkin_days", next, FeedbackPlace.Schedule, x => x with { CheckinDays = next }); },
                        "proactivity.checkin-days"),
                };
                if (s.HasMorningAllClear)
                {
                    rows.Add(Kit.Toggle(GCheck, "Say So on a Quiet Morning", "Send a one-line all-clear when nothing needs you.", s.MorningAllClear,
                        on => EnqueueSet("morning_all_clear", on, FeedbackPlace.Schedule, x => x with { MorningAllClear = on }),
                        "proactivity.morning-all-clear"));
                }
                sections.Add(Kit.Section("Timing", ProactivityBeta.ClockZoneNote(s), [.. rows]));
                if (ProactivityBeta.IsInQuietHours(s.CheckinTime, s.QuietStart, s.QuietEnd))
                    sections.Add(WarningBar($"{ProactivityBeta.ClockWords(s.CheckinTime)} falls during quiet hours ({ProactivityBeta.QuietHoursSummary(s)}), so it may wait until quiet hours end."));
            }
            sections.Add(FeedbackBar(FeedbackPlace.Schedule));
            return Kit.Page([.. sections]);
        });

        FrameworkElement MiddaySubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            var sections = new List<UIElement?>
            {
                Kit.Section(null, null,
                    Kit.Toggle(Glyph, "Midday Check-In", "Optional weekday pulse. Stays silent if nothing new came in since morning.", s.MiddayCheckin,
                        on => EnqueueSet("midday_checkin", on, FeedbackPlace.Schedule, x => x with { MiddayCheckin = on }),
                        "proactivity.midday-checkin")),
            };
            if (s.MiddayCheckin)
            {
                sections.Add(Kit.Section("Timing", ProactivityBeta.ClockZoneNote(s),
                    TimeRow(GClock, "Time", "midday_time", s.MiddayTime, FeedbackPlace.Schedule, (x, v) => x with { MiddayTime = v }, "proactivity.midday-time"),
                    Kit.Value("Days", "Weekdays")));
                if (ProactivityBeta.IsInQuietHours(s.MiddayTime, s.QuietStart, s.QuietEnd))
                    sections.Add(WarningBar($"{ProactivityBeta.ClockWords(s.MiddayTime)} falls during quiet hours ({ProactivityBeta.QuietHoursSummary(s)})."));
            }
            sections.Add(FeedbackBar(FeedbackPlace.Schedule));
            return Kit.Page([.. sections]);
        });

        FrameworkElement QuietHoursSubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            var sections = new List<UIElement?>
            {
                Kit.Section("Quiet Window",
                    $"Nothing is sent during quiet hours. Anything found waits until quiet hours end. {ProactivityBeta.ClockZoneNote(s)}",
                    TimeRow(GQuiet, "Quiet From", "quiet_start", s.QuietStart, FeedbackPlace.Schedule, (x, v) => x with { QuietStart = v }, "proactivity.quiet-start"),
                    TimeRow(Glyph, "Quiet Until", "quiet_end", s.QuietEnd, FeedbackPlace.Schedule, (x, v) => x with { QuietEnd = v }, "proactivity.quiet-end")),
            };
            if (s.QuietHoursActive)
                sections.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Informational, Message = $"Quiet hours are active right now until {ProactivityBeta.ClockWords(s.QuietEnd)}." });
            sections.Add(WarningBar(ProactivityBeta.QuietOverlapNote(s)));
            sections.Add(FeedbackBar(FeedbackPlace.Schedule));
            return Kit.Page([.. sections]);
        });

        FrameworkElement SourcesSubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            var rows = new List<UIElement?>
            {
                Kit.Toggle(GMessage, "Your 1:1 Chats", $"Private chats with {BotName()}. Never group chats, scheduled jobs, or helper agents.",
                    s.ScanRecentChats, on => EnqueueSet("scan_recent_chats", on, FeedbackPlace.Sources, x => x with { ScanRecentChats = on }),
                    "proactivity.source-chats"),
                Kit.Toggle(GApps, "Connected Apps", $"Calendar, email, docs, and chat apps connected to {BotName()}. Enables Daytime Looks.",
                    s.ScoutToolsEnabled, on => EnqueueSet("scout_tools_enabled", on, FeedbackPlace.Sources, x => x with { ScoutToolsEnabled = on }),
                    "proactivity.source-apps"),
            };
            if (IsMainBot() && s.HasWatchAllBots)
            {
                rows.Add(Kit.Toggle(GPeople, "Your Other Bots", "Summarizes unanswered updates from your other bots so you hear everything in one place.",
                    s.WatchAllBots, on => EnqueueSet("watch_all_bots", on, FeedbackPlace.Sources, x => x with { WatchAllBots = on }),
                    "proactivity.source-bots"));
            }
            return Kit.Page(
                Kit.Section("Sources", "Read-only, always. Nothing is sent, booked, paid, posted or deleted without you.", [.. rows]),
                FeedbackBar(FeedbackPlace.Sources));
        });

        FrameworkElement DeliverySubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            var placeRows = ProactivityBeta.PlaceChoices(BotName())
                .Select(c => RadioChoiceRow(c, string.Equals(s.FindsGoTo, c.Value, StringComparison.OrdinalIgnoreCase), () =>
                    EnqueueSet("finds_go_to", c.Value, FeedbackPlace.Delivery,
                        x => x with { FindsGoTo = c.Value, InboxGoesTo = c.Value, InboxToChat = c.Value == "chat" }),
                    $"proactivity.place.{c.Value}"))
                .ToArray();
            var sections = new List<UIElement?> { Kit.Section("Delivery", null, placeRows) };
            if (string.Equals(s.FindsGoTo, "chat", StringComparison.OrdinalIgnoreCase))
            {
                sections.Add(Kit.Section("Before Messaging", null,
                    Kit.Toggle(GSearch, "Look Into It First", "Before messaging about something urgent, does a quick read-only lookup first.",
                        s.ChatLookup, on => EnqueueSet("chat_lookup", on, FeedbackPlace.Delivery, x => x with { ChatLookup = on }),
                        "proactivity.chat-lookup")));
            }
            sections.Add(FeedbackBar(FeedbackPlace.Delivery));
            return Kit.Page([.. sections]);
        });

        FrameworkElement GuidanceSubpage()
        {
            var focusBox = new TextBox
            {
                PlaceholderText = "Replies I owe people, anything with a date this week.",
                AcceptsReturn = true,
                Text = status?.FocusNote ?? "",
                TextWrapping = TextWrapping.Wrap,
                MinHeight = 76,
            };
            AutomationProperties.SetName(focusBox, "Watch for");
            AutomationProperties.SetAutomationId(focusBox, "proactivity.focus-note");
            focusBox.TextChanged += (_, _) =>
            {
                var trimmed = focusBox.Text.Trim();
                if (trimmed != (status?.FocusNote ?? ""))
                    EnqueueSet("focus_note", trimmed, FeedbackPlace.Guidance, x => x with { FocusNote = trimmed }, "Saved.", debounceMs: 800);
            };

            var skipBox = new TextBox
            {
                PlaceholderText = "Family plans, passing ideas, routine updates.",
                AcceptsReturn = true,
                Text = status?.SkipNote ?? "",
                TextWrapping = TextWrapping.Wrap,
                MinHeight = 76,
            };
            AutomationProperties.SetName(skipBox, "Leave alone");
            AutomationProperties.SetAutomationId(skipBox, "proactivity.skip-note");
            skipBox.TextChanged += (_, _) =>
            {
                var trimmed = skipBox.Text.Trim();
                if (trimmed != (status?.SkipNote ?? ""))
                    EnqueueSet("skip_note", trimmed, FeedbackPlace.Guidance, x => x with { SkipNote = trimmed }, "Saved.", debounceMs: 800);
            };

            StackPanel StarterButtons(IReadOnlyList<string> starters, TextBox target, string key, Func<ProactivityStatus, string, ProactivityStatus> apply)
            {
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(0, 4, 0, 0) };
                foreach (var starter in starters)
                {
                    var btn = Kit.Push($"+ {starter}", () =>
                    {
                        var next = ProactivityBeta.AppendStarter(starter, target.Text);
                        target.Text = next;
                        EnqueueSet(key, next, FeedbackPlace.Guidance, x => apply(x, next), "Saved.");
                    });
                    row.Children.Add(btn);
                }
                return row;
            }

            var focusWrap = new StackPanel { Padding = new Thickness(14, 12, 14, 12), Spacing = 6 };
            focusWrap.Children.Add(focusBox);
            focusWrap.Children.Add(StarterButtons(ProactivityBeta.WatchForStarters, focusBox, "focus_note", (x, v) => x with { FocusNote = v }));

            var skipWrap = new StackPanel { Padding = new Thickness(14, 12, 14, 12), Spacing = 6 };
            skipWrap.Children.Add(skipBox);
            skipWrap.Children.Add(StarterButtons(ProactivityBeta.LeaveAloneStarters, skipBox, "skip_note", (x, v) => x with { SkipNote = v }));

            Action keepAlive = () => { };
            subpageListeners.Add(keepAlive);
            var pageHost = Kit.Page(
                Kit.Section("Watch For", $"In your own words, what {BotName()} should look out for.", focusWrap),
                Kit.Section("Leave Alone", $"What {BotName()} should never bring up. Changes save automatically.", skipWrap));
            pageHost.Unloaded += (_, _) =>
            {
                FlushPending("focus_note");
                FlushPending("skip_note");
                subpageListeners.Remove(keepAlive);
                DisposeIfIdle();
            };
            return pageHost;
        }

        FrameworkElement BehaviorSubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            var modeRows = ProactivityBeta.ModeChoices
                .Select(c => RadioChoiceRow(c, string.Equals(s.AutonomyMode, c.Value, StringComparison.OrdinalIgnoreCase), () =>
                    EnqueueSet("autonomy_mode", c.Value, FeedbackPlace.Behavior, x => x with { AutonomyMode = c.Value }),
                    $"proactivity.mode.{c.Value}"))
                .ToArray();
            var sections = new List<UIElement?> { Kit.Section("Mode", null, modeRows) };
            if (s.HasInTurnEnabled)
            {
                sections.Add(Kit.Section("In Chats", null,
                    Kit.Toggle(GPace, "Go One Step Further in Chats", "Does the one obvious read-only check in your reply instead of only suggesting it.",
                        s.InTurnEnabled, on => EnqueueSet("in_turn_enabled", on, FeedbackPlace.Behavior, x => x with { InTurnEnabled = on }),
                        "proactivity.in-turn")));
            }
            sections.Add(FeedbackBar(FeedbackPlace.Behavior));
            return Kit.Page([.. sections]);
        });

        UIElement OpenDashboardRow(ProactivityStatus? s, string? noteOverride = null)
        {
            var target = PluginPagesService.PageFor(ProactivityBeta.PluginName, profile) ?? ProactivityBeta.FallbackPage;
            var note = noteOverride ?? "Open items, cards & history";
            return NavNoteRow(GOpenPage, "Open Proactivity Dashboard", note, null,
                () => PluginPagesService.Open(target, profile), "proactivity.open-page");
        }

        // ---------------------------------------------------------------- Main Page Draw

        void Draw()
        {
            var sections = new List<UIElement?>();

            switch (phase)
            {
                case PhaseKind.Loading:
                    sections.Add(Kit.Section(null, null, HeaderRow()));
                    var loadingRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Padding = new Thickness(14, 12, 14, 12) };
                    loadingRow.Children.Add(new ProgressRing { IsActive = true, Width = 18, Height = 18 });
                    loadingRow.Children.Add(new TextBlock { Text = "Checking Proactivity…", VerticalAlignment = VerticalAlignment.Center, Foreground = Kit.B("TextFillColorSecondaryBrush") });
                    AutomationProperties.SetAutomationId(loadingRow, "proactivity.loading");
                    sections.Add(Kit.Section(null, null, loadingRow));
                    break;

                case PhaseKind.NotInstalled:
                    sections.Add(Kit.Section(null, null, HeaderRow()));
                    sections.Add(Kit.Section("What It Does", null,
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
                    sections.Add(Kit.Section(null, null, HeaderRow()));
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
                    sections.Add(Kit.Section(null, null, HeaderRow()));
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
                    // 1. Unified Identity & Power card
                    var mainFooter = s.Enabled && ProactivityBeta.ScheduleTrouble(s)
                        ? "Hermes couldn’t set its timer for a scheduled check-in. Check In Now still works."
                        : (!s.Enabled ? "It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you." : null);
                    sections.Add(Kit.Section(null, mainFooter,
                        HeaderRow(),
                        Kit.Toggle(Glyph, $"On for {BotName()}",
                            s.Enabled ? null : "Turn on to track open items and check in.",
                            s.Enabled,
                            on => EnqueueSet("enabled", on, FeedbackPlace.Main, x => x with { Enabled = on },
                                on ? $"On for {BotName()}." : $"Off for {BotName()}.",
                                on ? InfoBarSeverity.Success : InfoBarSeverity.Informational),
                            "proactivity.enable-toggle")));
                    sections.Add(FeedbackBar(FeedbackPlace.Main));

                    if (!s.Enabled)
                    {
                        sections.Add(Kit.Section("What It Does", null,
                            Kit.Row(GTrack, "Keeps track", "Notices what’s left open in your chats, like a reply you promised or a date to keep."),
                            Kit.Row(Glyph, "Morning check-ins", $"One calm message in {BotName()}’s chat each morning with what needs you."),
                            Kit.Row(GShield, "Read-only, always", "It only reads and tells you. Nothing is sent, booked, paid, posted or deleted without you.")));
                        sections.Add(Kit.Section(null, null, OpenDashboardRow(s, "View past items and check-in history")));
                    }
                    else
                    {
                        // 2. Today
                        var checking = IsPending("checkin") || s.CheckingInNow;
                        var checkInBtn = Kit.Push(checking ? "Checking In…" : "Check In Now", () => _ = CheckInAsync());
                        checkInBtn.IsEnabled = !checking;
                        AutomationProperties.SetAutomationId(checkInBtn, "proactivity.checkin-now");
                        sections.Add(Kit.Section(ProactivityBeta.SectionTitle.Today, null,
                            MetricsStrip(s),
                            Kit.Row(GBolt, checking ? "Checking In…" : "Check In Now", $"Post a check-in in {BotName()}’s chat right away",
                                Busy(checkInBtn, checking), "proactivity.checkin-now.row"),
                            OpenDashboardRow(s)));
                        sections.Add(FeedbackBar(FeedbackPlace.RightNow));

                        // 3. When It Checks In (times + quiet hours, so a clash shows next to both)
                        var whenRows = new List<UIElement?>();
                        var morningOverlap = s.MorningCheckin && ProactivityBeta.IsInQuietHours(s.CheckinTime, s.QuietStart, s.QuietEnd);
                        var middayOverlap = s.MiddayCheckin && ProactivityBeta.IsInQuietHours(s.MiddayTime, s.QuietStart, s.QuietEnd);
                        if (s.HasScheduleSettings)
                        {
                            if (s.IsObserveOnly)
                            {
                                var resumeBtn = Kit.Push("Resume Scheduled Check-Ins", () =>
                                    EnqueueSet("autonomy_mode", "prep", FeedbackPlace.Schedule, x => x with { AutonomyMode = "prep" }, "Scheduled check-ins resumed."));
                                resumeBtn.IsEnabled = !IsPending("autonomy_mode");
                                AutomationProperties.SetAutomationId(resumeBtn, "proactivity.resume-checkins");
                                whenRows.Add(Kit.Row(GPause, "Check-Ins Are Paused", "How It Speaks Up is set to Keep Track Only.",
                                    Busy(resumeBtn, IsPending("autonomy_mode")), "proactivity.observe-notice"));
                            }
                            else
                            {
                                var pace = ProactivityBeta.PaceFor(s);
                                var paceChoices = (pace == ProactivityPace.Custom
                                    ? ProactivityBeta.PacePresets.Append(ProactivityPace.Custom)
                                    : ProactivityBeta.PacePresets)
                                    .Select(p => (ProactivityBeta.PaceTitle(p), p)).ToList();
                                whenRows.Add(Kit.Picker(GPace, "Pace", "Sets the times below", paceChoices, pace,
                                    next =>
                                    {
                                        if (next != pace && ProactivityBeta.PaceFields(next) is { } fields)
                                            EnqueuePatch(fields, "pace", FeedbackPlace.Schedule, x => ProactivityBeta.ApplyPace(x, next), $"Pace set to {ProactivityBeta.PaceTitle(next)}.");
                                    }, "proactivity.pace"));
                                whenRows.Add(NavNoteRow(Glyph, "Morning Check-In", null, ProactivityBeta.MorningSummary(s),
                                    () => OpenSubpage("Morning Check-In", MorningSubpage), "proactivity.morning-row", warnValue: morningOverlap));
                                whenRows.Add(NavNoteRow(GClock, "Midday Check-In", null, ProactivityBeta.MiddaySummary(s),
                                    () => OpenSubpage("Midday Check-In", MiddaySubpage), "proactivity.midday-row", warnValue: middayOverlap));
                                if (!s.ScoutToolsEnabled)
                                {
                                    whenRows.Add(NavNoteRow(GLooks, "Daytime Looks", "Needs Connected Apps", "Off",
                                        () => OpenSubpage("What It May Read", SourcesSubpage), "proactivity.daytime-looks"));
                                }
                                else
                                {
                                    whenRows.Add(Kit.Picker(GLooks, "Daytime Looks", "Between check-ins",
                                        ProactivityBeta.LookChoices.Select(l => (l.Title, l.Value)).ToList(), s.LiveRadarHours,
                                        next => { if (next != s.LiveRadarHours) EnqueueSet("live_radar_hours", next, FeedbackPlace.Schedule, x => x with { LiveRadarHours = next }); },
                                        "proactivity.daytime-looks"));
                                }
                            }
                        }
                        whenRows.Add(NavNoteRow(GQuiet, "Quiet Hours",
                            s.QuietHoursActive ? $"Active until {ProactivityBeta.ClockWords(s.QuietEnd)}" : null,
                            ProactivityBeta.QuietHoursSummary(s),
                            () => OpenSubpage("Quiet Hours", QuietHoursSubpage), "proactivity.quiet-hours-row",
                            warnValue: (morningOverlap || middayOverlap) && !s.IsObserveOnly));
                        sections.Add(Kit.Section(ProactivityBeta.SectionTitle.When,
                            s.HasScheduleSettings && !s.IsObserveOnly
                                ? $"{ProactivityBeta.ClockZoneNote(s)} Nothing arrives during quiet hours."
                                : "Nothing arrives during quiet hours.",
                            [.. whenRows]));
                        sections.Add(WarningBar(ProactivityBeta.QuietOverlapNote(s)));
                        sections.Add(FeedbackBar(FeedbackPlace.Schedule));

                        // 4. How It Reaches You
                        var reachRows = new List<UIElement?>
                        {
                            NavNoteRow(GSliders, "How It Speaks Up", null, ProactivityBeta.ModeShortWords(s.AutonomyMode),
                                () => OpenSubpage("How It Speaks Up", BehaviorSubpage), "proactivity.behavior-row"),
                        };
                        if (s.HasFindsGoTo)
                        {
                            reachRows.Add(NavNoteRow(GMessage, "Where It Tells You", null,
                                ProactivityBeta.PlaceWords(s.FindsGoTo, BotName()),
                                () => OpenSubpage("Where It Tells You", DeliverySubpage), "proactivity.delivery-row"));
                        }
                        if (s.HasScheduleSettings)
                        {
                            var messages = new NumberBox
                            {
                                Minimum = 0, Maximum = 10, Value = s.MessagesLimit24h, Width = 96, SmallChange = 1, LargeChange = 1,
                                SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact,
                            };
                            AutomationProperties.SetName(messages, "Extra Messages");
                            AutomationProperties.SetAutomationId(messages, "proactivity.messages-a-day");
                            messages.ValueChanged += (_, e) =>
                            {
                                if (double.IsNaN(e.NewValue)) { messages.Value = s.MessagesLimit24h; return; }
                                var next = Math.Clamp((int)Math.Round(e.NewValue), 0, 10);
                                if (next != s.MessagesLimit24h)
                                    EnqueueSet("daily_message_budget", next, FeedbackPlace.Limits, x => x with { MessagesLimit24h = next }, debounceMs: 400);
                            };
                            reachRows.Add(Kit.Row(GMessage, "Extra Messages", "Urgent nudges per day",
                                Busy(messages, IsPending("daily_message_budget")), "proactivity.messages-a-day.row"));
                        }
                        sections.Add(Kit.Section(ProactivityBeta.SectionTitle.Reach,
                            s.HasScheduleSettings ? "Scheduled check-ins don’t count toward Extra Messages." : null,
                            [.. reachRows]));
                        sections.Add(FeedbackBar(FeedbackPlace.Limits));

                        // 5. What It Watches
                        if (s.HasSourcesSettings || s.HasGuidanceNotes)
                        {
                            var watchRows = new List<UIElement?>();
                            if (s.HasSourcesSettings)
                            {
                                watchRows.Add(NavNoteRow(GSearch, "What It May Read",
                                    ProactivityBeta.SourcesList(s, IsMainBot()),
                                    ProactivityBeta.SourcesSummary(s, IsMainBot()),
                                    () => OpenSubpage("What It May Read", SourcesSubpage), "proactivity.sources-row"));
                            }
                            if (s.HasGuidanceNotes)
                            {
                                watchRows.Add(NavNoteRow(GTrack, "Watch For & Leave Alone",
                                    ProactivityBeta.GuidanceSubtitle(s, BotName()), null,
                                    () => OpenSubpage("Watch For & Leave Alone", GuidanceSubpage), "proactivity.guidance-row"));
                            }
                            sections.Add(Kit.Section(ProactivityBeta.SectionTitle.Watch,
                                "Read-only, always. Nothing is sent, booked, paid, posted or deleted without you.",
                                [.. watchRows]));
                        }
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
            mainAttached = false;
            UiTree.DeactivateProgressRings(host);
            DisposeIfIdle();
        };

        Draw();
        _ = RefreshAsync(blank: true);
        return host;
    }

    private static List<(string Id, string Name)> BotChoices()
    {
        var bots = AppState.Client?.Bots?
            .Where(b => !b.Hidden)
            .Select(b => (b.Name, b.DisplayName))
            .ToList() ?? [];
        return bots.Count > 0 ? bots : [("default", "Hermes")];
    }
}
