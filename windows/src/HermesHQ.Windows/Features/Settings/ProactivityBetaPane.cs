using System.Text.Json.Nodes;
using Hermes.Core.Capabilities;
using Hermes.Core.Settings;
using HermesHQ.Features.Capabilities;
using HermesHQ.Features.Transcript;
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
///   2. Today (metrics strip, Check In Now, Open Items & History).
///   3. When It Checks In (Speak Up + Pause Until Tomorrow, Pace, Morning, Midday, Night-Before, Daytime Heads-Ups,
///      Active Days, Quiet Hours).
///   4. How It Reaches You (Where It Tells You, Extra Nudges a Day).
///   5. What It Watches (What It May Read, Watch For & Leave Alone, read-only promise), then Advanced.
/// [proactivity-080] Speak Up is one switch (How It Speaks Up is gone; Put Overdue Items First moved to Advanced),
/// midday and the night-before heads-up are a switch and a time on their own rows, schedule trouble says which timer
/// and offers Try Again, Check In Now offers Open Chat, and a plugin older than `ProactivityBeta.MinimumVersion` shows
/// one Update Proactivity state.
internal static class ProactivityBetaPane
{
    /// The Settings row's glyph (Segoe Fluent "Brightness": a sun, as the Mac's sunrise).
    public const string Glyph = "";

    private const string GOpenPage = "", GClock = "", GCalendar = "", GLooks = "",
        GQuiet = "", GMessage = "", GTrack = "", GShield = "", GWarn = "",
        GPace = "", GBolt = "", GSearch = "", GSliders = "", GPause = "",
        GApps = "", GPeople = "", GCheck = "", GUpdate = "", GList = "",
        GRepeat = "", GChip = "", GTerminal = "", GHourglass = "";

    private enum PhaseKind { Loading, NotInstalled, NeedsRestart, Ready, Failed }
    private enum FeedbackPlace { Setup, Main, RightNow, Schedule, Limits, Sources, Delivery, Guidance, Advanced }

    /// A line under a section, and the button it offers ([proactivity-080]: Open Chat after Check In Now, Check In Now
    /// after turning it on).
    private sealed record Notice(string Words, InfoBarSeverity Severity, FeedbackPlace Place, string? ActionTitle = null, Action? ActionRun = null);

    /// Keeps the chosen bot across subpage push/pop round-trips on Windows SettingsPage.
    private static string? s_lastProfile;

    /// The bot the pane opens on: the main bot, else the first one shown.
    public static string DefaultProfile()
    {
        var bots = BotChoices();
        return bots.FirstOrDefault(b => b.Id == "default").Id ?? (bots.Count > 0 ? bots[0].Id : "default");
    }

    /// [proactivity-080] The Settings root row's value from the last status seen for the main bot: "On · Next 8:00 AM",
    /// "Paused", "Off", or blank before any.
    public static string? RootRowValue() => ProactivityRowCache.Value(AppState.Client?.AccountId, DefaultProfile());

    /// [proactivity-080] The pane for a Settings search hit on one of its subpages: the subpage opens over it once,
    /// after the status loads. Back rebuilds the pane through this same maker, so the subpage is asked for only once.
    public static Func<FrameworkElement> Opening(SettingsPage page, string subpage)
    {
        string? pending = subpage;
        return () =>
        {
            var once = pending;
            pending = null;
            return Make(page, once);
        };
    }

    public static FrameworkElement Make(SettingsPage page, string? subpageToOpen = null)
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
        Notice? feedback = null;
        var pendingSubpage = subpageToOpen;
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
            // [proactivity-080] The Settings root row reads the last status seen ("On · Next 8:00 AM", "Paused", "Off").
            ProactivityRowCache.Note(cur, AppState.Client?.AccountId, profile);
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

        /// Says `words` under `place`. A notice clears itself after 4 seconds (10 with a button to reach); an error
        /// stays until the next action.
        void Say(string words, FeedbackPlace place, InfoBarSeverity severity = InfoBarSeverity.Success,
            string? actionTitle = null, Action? actionRun = null)
        {
            feedbackSerial++;
            var serial = feedbackSerial;
            feedback = new Notice(words, severity, place, actionTitle, actionRun);
            feedbackTimer?.Stop();
            if (severity != InfoBarSeverity.Error && Queue() is { } q)
            {
                feedbackTimer = q.CreateTimer();
                feedbackTimer.Interval = TimeSpan.FromSeconds(actionRun == null ? 4 : 10);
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
                // [proactivity-080] Settings search asked for a subpage: open it over the pane now the status is in.
                if (pendingSubpage != null) Dispatch(OpenPendingSubpage);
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
                PluginResult result;
                try
                {
                    result = await caps.PluginAsync(new PluginAction.Install(ProactivityBeta.PluginSource, false, true, null), profile);
                }
                catch (Exception ex) when (CapabilitiesWords.IsCautionScanBlock(ex))
                {
                    AppLog.Note("proactivity", "install: retrying first-party HQ plugin past caution scan");
                    result = await caps.PluginAsync(new PluginAction.Install(ProactivityBeta.PluginSource, true, true, null), profile);
                }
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

        /// [proactivity-080] A plugin older than the minimum: the add-on update sheet, then a fresh read.
        async Task UpdatePluginAsync(string currentVersion)
        {
            if (IsPending("update") || AppState.Client is not { } client) return;
            BumpPending("update", 1);
            ClearFeedback();
            Dispatch(RequestDraw);
            try
            {
                await AddOnUpdateDialog.ShowAsync(host.XamlRoot ?? page.XamlRoot, client, ProactivityBeta.PluginName, currentVersion);
            }
            catch (Exception ex)
            {
                Say(ProactivityBetaApi.ErrorWords(ex, "Couldn’t update Proactivity."), FeedbackPlace.Main, InfoBarSeverity.Error);
            }
            finally
            {
                BumpPending("update", -1);
            }
            await RefreshAsync();
        }

        void EnqueueSet(string key, JsonNode? value, FeedbackPlace place, Func<ProactivityStatus, ProactivityStatus> apply,
            string? note = null, InfoBarSeverity noteSeverity = InfoBarSeverity.Success, int debounceMs = 0,
            Action<ProactivityStatus>? saved = null) =>
            EnqueuePatch(new JsonObject { [key] = value?.DeepClone() }, key, place, apply, note, noteSeverity, debounceMs, saved);

        // Serializes PATCH calls so rapid edits never reorder or roll back to an unsaved optimistic state. `saved` runs
        // with the gateway's answer (after `note`, in its place).
        void EnqueuePatch(JsonObject fields, string pendingKey, FeedbackPlace place, Func<ProactivityStatus, ProactivityStatus> apply,
            string? note = null, InfoBarSeverity noteSeverity = InfoBarSeverity.Success, int debounceMs = 0,
            Action<ProactivityStatus>? saved = null)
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
                        saved?.Invoke(updated);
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

        /// Turns Proactivity on or off. On, it says when the first check-in is (and that the first scan started) and
        /// offers Check In Now.
        void SetEnabled(bool on)
        {
            var name = BotName();
            Action<ProactivityStatus>? saved = null;
            if (on)
            {
                saved = updated =>
                {
                    if (!updated.Enabled) return;
                    var words = ProactivityBeta.TurnedOnWords(updated, name);
                    if (updated.IsObserveOnly) Say(words, FeedbackPlace.Main);
                    else Say(words, FeedbackPlace.Main, actionTitle: ProactivityBeta.CheckInNowTitle, actionRun: () => _ = CheckInAsync());
                };
            }
            EnqueueSet("enabled", on, FeedbackPlace.Main, x => x with { Enabled = on },
                on ? null : $"Off for {name}.", InfoBarSeverity.Informational, saved: saved);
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
                Say($"{ProactivityBeta.CheckInStartedWords}.", FeedbackPlace.RightNow,
                    actionTitle: ProactivityBeta.OpenChatTitle, actionRun: () => _ = OpenChatAsync());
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
                // [proactivity-080] A manual check-in is never retried, so its failure never says it will be.
                Say(ProactivityBetaApi.CheckInErrorWords(ex), FeedbackPlace.RightNow, InfoBarSeverity.Error);
            }
            finally
            {
                BumpPending("checkin", -1);
                Dispatch(RequestDraw);
            }
        }

        /// Open Chat: the bot's chat opens and Settings steps aside (as the add-on update sheet opens the main bot's).
        async Task OpenChatAsync()
        {
            if (AppState.Client is not { } client) return;
            var bot = client.Bots?.FirstOrDefault(b => b.Name == profile);
            if (bot == null)
            {
                Say("Couldn’t open this bot’s chat.", FeedbackPlace.RightNow, InfoBarSeverity.Error);
                Dispatch(RequestDraw);
                return;
            }
            try
            {
                var chatId = await client.BotChatIdAsync(bot);
                Navigator.Go(new ChatDestination(bot.Name, chatId, bot.DisplayName));
                SettingsWindow.CloseOpen();
            }
            catch (Exception ex)
            {
                Say(ProactivityBetaApi.ErrorWords(ex, "Couldn’t open this bot’s chat."), FeedbackPlace.RightNow, InfoBarSeverity.Error);
                Dispatch(RequestDraw);
            }
        }

        // ---------------------------------------------------------------- Speak Up & Pause [proactivity-080]

        // The mode Speak Up puts back when turned on again: the last one it had ("prep" or "full"), kept on this computer.
        string SpeakUpKey() => $"proactivity.speakUpMode.{AppState.Client?.AccountId ?? ""}|{profile}";
        string RememberedOnMode() => FilePreferences.Shared.Get(SpeakUpKey()) == "full" ? "full" : "prep";

        void SetSpeakUp(bool on)
        {
            if (status is not { } s) return;
            string mode;
            if (on)
            {
                mode = RememberedOnMode();
            }
            else
            {
                if (!s.IsObserveOnly) FilePreferences.Shared.Set(SpeakUpKey(), s.AutonomyMode);
                mode = "observe";
            }
            EnqueueSet("autonomy_mode", mode, FeedbackPlace.Schedule, x => x with { AutonomyMode = mode });
        }

        void SetOverdueFirst(bool on)
        {
            var mode = ProactivityBeta.SpeakUpMode(true, on);
            FilePreferences.Shared.Set(SpeakUpKey(), mode);
            EnqueueSet("autonomy_mode", mode, FeedbackPlace.Advanced, x => x with { AutonomyMode = mode });
        }

        void PauseUntilTomorrow()
        {
            if (status is not { } s) return;
            var midnight = ProactivityBeta.NextMidnight(s, DateTimeOffset.UtcNow);
            EnqueueSet("paused_until", "tomorrow", FeedbackPlace.Schedule, x => x with { PausedUntil = midnight });
        }

        void Resume() => EnqueueSet("paused_until", "", FeedbackPlace.Schedule, x => x with { PausedUntil = null });

        /// Try Again on a refused timer: the same setting saved again, which makes the plugin set its timers again.
        void RetrySchedule(ProactivityScheduleProblem problem)
        {
            if (status is not { } s) return;
            var fields = problem.Job switch
            {
                "midday" => new JsonObject { ["midday_checkin"] = s.MiddayCheckin },
                "evening" => new JsonObject { ["evening_lookahead"] = s.EveningLookahead },
                "radar" => new JsonObject { ["live_radar_hours"] = s.LiveRadarHours },
                _ => new JsonObject { ["morning_checkin"] = s.MorningCheckin },
            };
            EnqueuePatch(fields, "schedule-retry", FeedbackPlace.Main, x => x, saved: updated =>
            {
                if (ProactivityBeta.ScheduleProblem(updated) is { } still)
                    Say($"{ProactivityBeta.ScheduleTroubleWords(still)}{(still.CanRetry ? " again" : "")}.", FeedbackPlace.Main, InfoBarSeverity.Error);
                else
                    Say("Timer set.", FeedbackPlace.Main);
            });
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
            if (f.ActionTitle is { } actionTitle && f.ActionRun is { } actionRun)
            {
                // [proactivity-080] "Open Chat" after Check In Now, "Check In Now" after turning it on.
                var action = new Button { Content = actionTitle };
                AutomationProperties.SetAutomationId(action, "proactivity.notice-action");
                action.Click += (_, _) => actionRun();
                bar.ActionButton = action;
            }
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

        /// [proactivity-080] The timer Hermes would not set, with Try Again when trying again can help.
        UIElement ScheduleTroubleBar(ProactivityScheduleProblem problem)
        {
            var bar = new InfoBar
            {
                IsOpen = true,
                IsClosable = false,
                Message = $"{ProactivityBeta.ScheduleTroubleWords(problem)}. Check In Now still works.",
                Severity = InfoBarSeverity.Warning,
            };
            AutomationProperties.SetAutomationId(bar, "proactivity.schedule-trouble");
            if (problem.CanRetry && feedback?.ActionRun == null)
            {
                var retry = new Button { Content = ProactivityBeta.TryAgainTitle, IsEnabled = !IsPending("schedule-retry") };
                AutomationProperties.SetAutomationId(retry, "proactivity.schedule-retry");
                retry.Click += (_, _) => RetrySchedule(problem);
                bar.ActionButton = retry;
            }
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
                Glyph = "", FontSize = 11,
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

        /// [proactivity-080] A whole row that does one thing when clicked (Pause Until Tomorrow, Update Proactivity),
        /// with a ring while it is saving.
        Button ActionRow(string? glyph, string title, string? note, Action run, string id, bool busy)
        {
            UIElement? trailing = busy ? new ProgressRing { IsActive = true, Width = 16, Height = 16 } : null;
            var row = Kit.Row(glyph, title, note, trailing, id);
            var button = new Button
            {
                Content = row, Padding = new Thickness(0), HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(0), Tag = id, IsEnabled = !busy,
            };
            AutomationProperties.SetName(button, title);
            AutomationProperties.SetAutomationId(button, id);
            button.Click += (_, _) => run();
            return button;
        }

        UIElement TimeRow(string glyph, string title, string key, string current, FeedbackPlace place,
            Func<ProactivityStatus, string, ProactivityStatus> apply, string id, bool enabled = true) =>
            Kit.Picker(glyph, title, null,
                ProactivityBeta.HalfHours(current).Select(t => (ProactivityBeta.ClockWords(t), t)).ToList(), current,
                next => { if (next != current) EnqueueSet(key, next, place, s => apply(s, next)); },
                id, enabled: enabled);

        /// [proactivity-080] A switch and, while it is on, its time, on one row (Midday Check-In, Night-Before Heads-Up).
        UIElement SwitchTimeRow(string glyph, string title, string? note, bool isOn, string time, bool warnTime, string id,
            Action<bool> setOn, Action<string> setTime)
        {
            var trailing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            if (isOn)
            {
                var options = ProactivityBeta.HalfHours(time);
                var box = new ComboBox
                {
                    MinWidth = 110,
                    MaxWidth = Kit.DefaultPickerMaxWidth,
                    VerticalAlignment = VerticalAlignment.Center,
                    CornerRadius = new CornerRadius(ThemeService.State.ShapeRadius(ShapeRole.Control, 6)),
                };
                foreach (var t in options) box.Items.Add(ProactivityBeta.ClockWords(t));
                box.SelectedIndex = Math.Max(0, options.IndexOf(time));
                if (warnTime) box.Foreground = Kit.B("SystemFillColorCautionBrush");
                WatchDropDown(box);
                AutomationProperties.SetName(box, $"{title} Time");
                AutomationProperties.SetAutomationId(box, $"{id}-time");
                box.SelectionChanged += (_, _) =>
                {
                    if (box.SelectedIndex < 0 || box.SelectedIndex >= options.Count) return;
                    var next = options[box.SelectedIndex];
                    if (next != time) setTime(next);
                };
                trailing.Children.Add(box);
            }
            var toggle = new ToggleSwitch { IsOn = isOn, OnContent = "", OffContent = "", MinWidth = 0, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetName(toggle, title);
            AutomationProperties.SetAutomationId(toggle, id);
            toggle.Toggled += (_, _) => { if (toggle.IsOn != isOn) setOn(toggle.IsOn); };
            trailing.Children.Add(toggle);
            return Kit.Row(glyph, title, note, trailing, id + ".row");
        }

        /// A number with spin buttons, saved 400 ms after the last change (Extra Nudges a Day and Advanced's counts).
        UIElement NumberRow(string? glyph, string title, string? note, int value, int min, int max, string key, FeedbackPlace place,
            Func<ProactivityStatus, int, ProactivityStatus> apply, string id)
        {
            var box = new NumberBox
            {
                Minimum = min, Maximum = max, Value = value, Width = 96, SmallChange = 1, LargeChange = 1,
                SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact,
            };
            AutomationProperties.SetName(box, title);
            AutomationProperties.SetAutomationId(box, id);
            box.ValueChanged += (_, e) =>
            {
                if (double.IsNaN(e.NewValue)) { box.Value = value; return; }
                var next = Math.Clamp((int)Math.Round(e.NewValue), min, max);
                if (next != value) EnqueueSet(key, next, place, x => apply(x, next), debounceMs: 400);
            };
            return Kit.Row(glyph, title, note, Busy(box, IsPending(key)), id + ".row");
        }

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
                AutomationProperties.SetName(valBlock, $"{label}, {value}");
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
            // [proactivity-080] The same label shown and spoken: "Nudges Today" (or "Suggestions Today").
            var today = Metric(ProactivityBeta.MessagesTodayWords(s), ProactivityBeta.UsageTodayLabel(s),
                "TextFillColorPrimaryBrush", "proactivity.messages-today");

            grid.Children.Add(waiting);
            var sep1 = Sep(); Grid.SetColumn(sep1, 1); grid.Children.Add(sep1);
            Grid.SetColumn(open, 2); grid.Children.Add(open);
            var sep2 = Sep(); Grid.SetColumn(sep2, 3); grid.Children.Add(sep2);
            Grid.SetColumn(today, 4); grid.Children.Add(today);
            outer.Children.Add(grid);

            var lastParts = new List<string> { ProactivityBeta.ChatsScannedWords(s.LastCheckAt) };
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
            AutomationProperties.SetAutomationId(lastBlock, "proactivity.chats-scanned");
            AutomationProperties.SetName(lastBlock, $"{ProactivityBeta.ChatsScannedLabel}, {ProactivityBeta.LastLookedWords(s.LastCheckAt)}");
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

        /// What it does, then what it reads (the disclosure every turn-on screen shows).
        UIElement PitchSection() => Kit.Section("What It Does", ProactivityBeta.Disclosure,
            Kit.Row(GTrack, "Keeps Track", "Notices what you’ve left open in your chats: replies you owe, deadlines, trips."),
            Kit.Row(Glyph, "Morning Check-Ins", $"One calm message in {BotName()}’s chat each morning with what needs you."),
            Kit.Row(GShield, "Read-Only, Always", "It only reads; it never sends, books or changes anything for you."));

        void OpenWebPage()
        {
            var target = PluginPagesService.PageFor(ProactivityBeta.PluginName, profile) ?? ProactivityBeta.FallbackPage;
            PluginPagesService.Open(target, profile);
        }

        UIElement OpenItemsRow(string note) =>
            NavNoteRow(GOpenPage, ProactivityBeta.OpenItemsHistoryTitle, note, null, OpenWebPage, "proactivity.open-page");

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
                // [proactivity-080] Its days are the main pane's Active Days, for every check-in and heads-up.
                sections.Add(Kit.Section("Timing", $"{ProactivityBeta.ClockZoneNote(s)} Its days are the main page’s Active Days.",
                    TimeRow(GClock, "Time", "checkin_time", s.CheckinTime, FeedbackPlace.Schedule, (x, v) => x with { CheckinTime = v }, "proactivity.checkin-time"),
                    Kit.Toggle(GCheck, "Say So on a Quiet Morning", "Send a one-line all-clear when nothing needs you.", s.MorningAllClear,
                        on => EnqueueSet("morning_all_clear", on, FeedbackPlace.Schedule, x => x with { MorningAllClear = on }),
                        "proactivity.morning-all-clear")));
                // [proactivity-080] Only while it posts (not with Speak Up off or only on the Proactivity page).
                if (ProactivityBeta.QuietClashes(s).Morning)
                    sections.Add(WarningBar(ProactivityBeta.QuietClashWords(s, "morning")));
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
                    $"{ProactivityBeta.QuietHoursRuleWords} {ProactivityBeta.ClockZoneNote(s)}",
                    TimeRow(GQuiet, "Quiet From", "quiet_start", s.QuietStart, FeedbackPlace.Schedule, (x, v) => x with { QuietStart = v }, "proactivity.quiet-start"),
                    TimeRow(Glyph, "Quiet Until", "quiet_end", s.QuietEnd, FeedbackPlace.Schedule, (x, v) => x with { QuietEnd = v }, "proactivity.quiet-end")),
            };
            if (s.QuietHoursActive)
                sections.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Informational, Message = $"Quiet hours are active right now until {ProactivityBeta.ClockWords(s.QuietEnd)}." });
            // [proactivity-080] What happens to every check-in and heads-up set inside quiet hours.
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
                Kit.Toggle(GApps, "Connected Apps", $"Calendar, email, docs, and chat apps connected to {BotName()}. Needed for Daytime Heads-Ups.",
                    s.ScoutToolsEnabled, on => EnqueueSet("scout_tools_enabled", on, FeedbackPlace.Sources, x => x with { ScoutToolsEnabled = on }),
                    "proactivity.source-apps"),
            };
            if (IsMainBot())
            {
                rows.Add(Kit.Toggle(GPeople, "Your Other Bots", "Summarizes unanswered updates from your other bots so you hear everything in one place.",
                    s.WatchAllBots, on => EnqueueSet("watch_all_bots", on, FeedbackPlace.Sources, x => x with { WatchAllBots = on }),
                    "proactivity.source-bots"));
            }
            if (ProactivityBeta.Supports(s, ProactivityBeta.GBrainVersion))
            {
                rows.Add(Kit.Toggle(GChip, ProactivityBeta.GBrainSourceTitle, ProactivityBeta.GBrainSourceSubtitle(s.GBrainAvailable),
                    s.GBrainEnabled, on => EnqueueSet("gbrain_enabled", on, FeedbackPlace.Sources, x => x with { GBrainEnabled = on }),
                    "proactivity.source-gbrain", enabled: (s.GBrainAvailable || s.GBrainEnabled) && !CapabilitiesServices.ReadOnly));
            }
            return Kit.Page(
                Kit.Section("Sources", ProactivityBeta.Disclosure, [.. rows]),
                FeedbackBar(FeedbackPlace.Sources));
        });

        FrameworkElement DeliverySubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            // [proactivity-080] Only the pick changes here; where finds really go (`inbox`) waits for the plugin's
            // answer, which may fall back (no chat delivery, no Ideas).
            var placeRows = ProactivityBeta.PlaceChoices(BotName())
                .Select(c => RadioChoiceRow(c, string.Equals(s.FindsGoTo, c.Value, StringComparison.OrdinalIgnoreCase), () =>
                    EnqueueSet("finds_go_to", c.Value, FeedbackPlace.Delivery, x => x with { FindsGoTo = c.Value }),
                    $"proactivity.place.{c.Value}"))
                .ToArray();
            var sections = new List<UIElement?> { Kit.Section("Delivery", null, placeRows) };
            if (!IsPending("finds_go_to") && ProactivityBeta.DeliveryNote(s) is { } deliveryNote)
            {
                var noteBar = new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Informational, Message = deliveryNote };
                AutomationProperties.SetAutomationId(noteBar, "proactivity.delivery-note");
                sections.Add(noteBar);
            }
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

        /// [proactivity-080] Put Overdue Items First and the plugin's finer settings, so the web page's Settings tab
        /// isn't needed inside HQ. Each row is a plugin setting saved through the same queue as the main pane.
        FrameworkElement AdvancedSubpage() => SubpageHost(() =>
        {
            if (status is not { } s) return Kit.Page();
            var sections = new List<UIElement?>
            {
                Kit.Section("Check-Ins", null,
                    Kit.Toggle(GWarn, ProactivityBeta.OverdueFirstTitle,
                        s.IsObserveOnly ? "Turn on Speak Up first." : "Marks overdue items time-sensitive and brings them up first.",
                        s.OverdueFirst, SetOverdueFirst, "proactivity.overdue-first", enabled: !s.IsObserveOnly)),
                // Saves and errors from every row on this page show here, at the top, where they are seen.
                FeedbackBar(FeedbackPlace.Advanced),
                Kit.Section("In Chats", null,
                    Kit.Toggle(GPace, "Go One Step Further in Chats", "Does the one obvious read-only check in its reply instead of only suggesting it.",
                        s.InTurnEnabled, on => EnqueueSet("in_turn_enabled", on, FeedbackPlace.Advanced, x => x with { InTurnEnabled = on }),
                        "proactivity.in-turn"),
                    NumberRow(GList, "Open Items per Message", "The most it brings into one ordinary reply", s.MaxContextLoops, 0, 8,
                        "max_context_loops", FeedbackPlace.Advanced, (x, v) => x with { MaxContextLoops = v }, "proactivity.max_context_loops"),
                    Kit.Toggle(GRepeat, "Notice Repeated Requests",
                        "Suggests turning something you ask for again and again into a skill or a scheduled job.",
                        s.PatternDetection, on => EnqueueSet("pattern_detection_enabled", on, FeedbackPlace.Advanced, x => x with { PatternDetection = on }),
                        "proactivity.pattern-detection")),
                Kit.Section("Hourly Chat Check", null,
                    Kit.Toggle(GClock, "Hourly Chat Check", "Reads new messages each hour to keep open items current. It never posts.",
                        s.IdleSweepEnabled, on => EnqueueSet("idle_sweep_enabled", on, FeedbackPlace.Advanced, x => x with { IdleSweepEnabled = on }),
                        "proactivity.idle-sweep"),
                    Kit.Toggle(GChip, "Let the Hourly Check Use a Small Model", "Off: fixed rules only, at no model cost.",
                        s.AllowLlmInSweep, on => EnqueueSet("allow_llm_in_sweep", on, FeedbackPlace.Advanced, x => x with { AllowLlmInSweep = on }),
                        "proactivity.sweep-model", enabled: s.IdleSweepEnabled),
                    Kit.Toggle(GMessage, "Read Your Recent 1:1 Chats",
                        $"Private chats with {BotName()}. Never group chats, scheduled jobs or helper agents.",
                        s.ScanRecentChats, on => EnqueueSet("scan_recent_chats", on, FeedbackPlace.Advanced, x => x with { ScanRecentChats = on }),
                        "proactivity.scan-chats"),
                    Kit.Picker(GClock, "Initial Chat Lookback", "How far back the first scan reads",
                        ProactivityBeta.LookbackChoices(s.ScanLookbackHours).Select(h => (ProactivityBeta.LookbackWords(h), h)).ToList(),
                        s.ScanLookbackHours,
                        next =>
                        {
                            if (next != s.ScanLookbackHours)
                                EnqueueSet("scan_lookback_hours", next, FeedbackPlace.Advanced, x => x with { ScanLookbackHours = next });
                        },
                        "proactivity.lookback"),
                    NumberRow(GHourglass, "Days Before a Stale Nudge",
                        "How long something you’re waiting on sits quiet before a check-in mentions it", s.StaleWaitingDays, 1, 30,
                        "stale_waiting_days", FeedbackPlace.Advanced, (x, v) => x with { StaleWaitingDays = v }, "proactivity.stale_waiting_days")),
                Kit.Section("Reading", null,
                    Kit.Toggle(GTerminal, ProactivityBeta.ReadMailCalendarTitle,
                        "Lets check-ins run a few read-only command-line tools. Never a shell, never a write.",
                        s.CliReadEnabled, on => EnqueueSet("cli_read_enabled", on, FeedbackPlace.Advanced, x => x with { CliReadEnabled = on }),
                        "proactivity.cli-read")),
            };

            // Teammate Bots (`watch_bots`): the other bots whose unanswered reports its check-ins read. None picked: the
            // main bot reads every other bot (What It May Read › Your Other Bots), another bot reads only itself.
            var others = bots.Where(b => b.Id != profile).ToList();
            if (others.Count > 0)
            {
                var teammateRows = others.Select(b => (UIElement?)Kit.Toggle(GPeople, b.Name, null, s.WatchBots.Contains(b.Id), on =>
                {
                    var names = s.WatchBots.Where(n => n != b.Id).ToList();
                    if (on) names.Add(b.Id);
                    var picked = new JsonArray(names.Select(n => (JsonNode?)JsonValue.Create(n)).ToArray());
                    EnqueueSet("watch_bots", picked, FeedbackPlace.Advanced, x => x with { WatchBots = names });
                }, $"proactivity.teammate.{b.Id}")).ToArray();
                sections.Add(Kit.Section("Teammate Bots",
                    IsMainBot()
                        ? "None picked: it reads all your other bots while Your Other Bots is on. Pick some to read only those."
                        : $"None picked: it reads only {BotName()}. Pick bots to include your chats with them and their unanswered reports.",
                    teammateRows));
            }
            return Kit.Page([.. sections]);
        });

        /// Settings search asked for a subpage: open it over the pane once the status is in.
        void OpenPendingSubpage()
        {
            if (pendingSubpage is not { } subpage || status == null) return;
            pendingSubpage = null;
            switch (subpage)
            {
                case "morning": OpenSubpage("Morning Check-In", MorningSubpage); break;
                case "quiet-hours": OpenSubpage("Quiet Hours", QuietHoursSubpage); break;
                case "sources": OpenSubpage("What It May Read", SourcesSubpage); break;
                case "delivery": OpenSubpage("Where It Tells You", DeliverySubpage); break;
                case "guidance": OpenSubpage("Watch For & Leave Alone", GuidanceSubpage); break;
                case "advanced": OpenSubpage("Advanced", AdvancedSubpage); break;
                case "history": OpenWebPage(); break;
            }
        }

        // ---------------------------------------------------------------- Main Page Draw

        /// [proactivity-080] A plugin older than `MinimumVersion`: one way forward instead of settings it may not have.
        UIElement OutdatedSection(ProactivityStatus s)
        {
            var updating = IsPending("update");
            return Kit.Section(null,
                $"These settings need Proactivity {ProactivityBeta.MinimumVersion} or newer. Until then, use its own page.",
                ActionRow(GUpdate, updating ? "Updating Proactivity…" : ProactivityBeta.UpdateProactivityTitle,
                    $"{BotName()} has version {s.Version}.", () => _ = UpdatePluginAsync(s.Version), "proactivity.update-needed", updating));
        }

        /// Pause Until Tomorrow, or, while paused, the state and Resume.
        UIElement PauseRow(ProactivityStatus s)
        {
            var busy = IsPending("paused_until");
            if (ProactivityBeta.PausedWords(s) is { } paused)
            {
                var resume = Kit.Push(ProactivityBeta.ResumeTitle, Resume);
                resume.IsEnabled = !busy;
                AutomationProperties.SetAutomationId(resume, "proactivity.resume");
                return Kit.Row(GPause, paused, null, Busy(resume, busy), "proactivity.paused");
            }
            return ActionRow(GPause, ProactivityBeta.PauseUntilTomorrowTitle, "Keeps track, posts nothing until midnight",
                PauseUntilTomorrow, "proactivity.pause", busy);
        }

        void AddTimingRows(List<UIElement?> rows, ProactivityStatus s, ProactivityQuietClashes clashes)
        {
            var pace = ProactivityBeta.PaceFor(s);
            var paceChoices = (pace == ProactivityPace.Custom
                ? ProactivityBeta.PacePresets.Append(ProactivityPace.Custom)
                : ProactivityBeta.PacePresets)
                .Select(p => (ProactivityBeta.PaceTitle(p), p)).ToList();
            rows.Add(Kit.Picker(GPace, "Pace", ProactivityBeta.PaceDetail(pace), paceChoices, pace,
                next =>
                {
                    if (next != pace && ProactivityBeta.PaceFields(next) is { } fields)
                        EnqueuePatch(fields, "pace", FeedbackPlace.Schedule, x => ProactivityBeta.ApplyPace(x, next), $"Pace set to {ProactivityBeta.PaceTitle(next)}.");
                }, "proactivity.pace"));
            rows.Add(NavNoteRow(Glyph, "Morning Check-In", clashes.Morning ? ProactivityBeta.QuietClashWords(s, "morning") : null, ProactivityBeta.MorningSummary(s),
                () => OpenSubpage("Morning Check-In", MorningSubpage), "proactivity.morning-row", warnValue: clashes.Morning));
            rows.Add(SwitchTimeRow(GClock, "Midday Check-In", clashes.Midday ? ProactivityBeta.QuietClashWords(s, "midday") : null, s.MiddayCheckin, s.MiddayTime, clashes.Midday,
                "proactivity.midday",
                on => EnqueueSet("midday_checkin", on, FeedbackPlace.Schedule, x => x with { MiddayCheckin = on }),
                time => EnqueueSet("midday_time", time, FeedbackPlace.Schedule, x => x with { MiddayTime = time })));
            if (ProactivityBeta.Supports(s, ProactivityBeta.NightBeforeVersion))
            {
                rows.Add(SwitchTimeRow(GQuiet, ProactivityBeta.NightBeforeTitle,
                    clashes.Evening ? ProactivityBeta.QuietClashWords(s, "evening") : "Only when something early tomorrow needs it",
                    s.EveningLookahead, s.EveningTime, clashes.Evening, "proactivity.night-before",
                    on => EnqueueSet("evening_lookahead", on, FeedbackPlace.Schedule, x => x with { EveningLookahead = on }),
                    time => EnqueueSet("evening_time", time, FeedbackPlace.Schedule, x => x with { EveningTime = time })));
            }
            if (!s.ScoutToolsEnabled)
            {
                rows.Add(NavNoteRow(GLooks, ProactivityBeta.DaytimeHeadsUpsTitle, "Needs Connected Apps", "Off",
                    () => OpenSubpage("What It May Read", SourcesSubpage), "proactivity.daytime-looks"));
            }
            else
            {
                // Held while today's extra nudges are used up (0.8): "Paused until tomorrow".
                var held = s.LiveRadarHours > 0 && s.NudgesPausedUntil is { } heldUntil && heldUntil > DateTimeOffset.UtcNow;
                rows.Add(Kit.Picker(GLooks, ProactivityBeta.DaytimeHeadsUpsTitle, held ? ProactivityBeta.PausedUntilTomorrowWords : "Between check-ins",
                    ProactivityBeta.LookChoices.Select(l => (l.Title, l.Value)).ToList(), s.LiveRadarHours,
                    next => { if (next != s.LiveRadarHours) EnqueueSet("live_radar_hours", next, FeedbackPlace.Schedule, x => x with { LiveRadarHours = next }); },
                    "proactivity.daytime-looks"));
            }
            rows.Add(Kit.Picker(GCalendar, ProactivityBeta.ActiveDaysTitle, "For every check-in and heads-up",
                ProactivityBeta.DayChoices.Select(d => (d.Title, d.Value)).ToList(), s.CheckinDays,
                next => { if (next != s.CheckinDays) EnqueueSet("checkin_days", next, FeedbackPlace.Schedule, x => x with { CheckinDays = next }); },
                "proactivity.checkin-days"));
        }

        void DrawReady(List<UIElement?> sections, ProactivityStatus s)
        {
            // 1. Unified Identity & Power card
            sections.Add(Kit.Section(null, null,
                HeaderRow(),
                Kit.Toggle(Glyph, $"Proactivity for {BotName()}",
                    s.Enabled ? null : "Turn on to track open items and check in.",
                    s.Enabled, SetEnabled, "proactivity.enable-toggle")));
            if (ProactivityBeta.ScheduleProblem(s) is { } problem) sections.Add(ScheduleTroubleBar(problem));
            sections.Add(FeedbackBar(FeedbackPlace.Main));

            if (ProactivityBeta.NeedsUpdate(s) || !s.Enabled)
            {
                if (ProactivityBeta.NeedsUpdate(s)) sections.Add(OutdatedSection(s));
                sections.Add(PitchSection());
                sections.Add(Kit.Section(null, null, OpenItemsRow("Past items and check-in history")));
                return;
            }

            // 2. Today
            var checking = IsPending("checkin") || s.CheckingInNow;
            var checkInBtn = Kit.Push(checking ? "Checking In…" : ProactivityBeta.CheckInNowTitle, () => _ = CheckInAsync());
            checkInBtn.IsEnabled = !checking;
            AutomationProperties.SetAutomationId(checkInBtn, "proactivity.checkin-now");
            sections.Add(Kit.Section(ProactivityBeta.SectionTitle.Today,
                s.MissedCheckin is { } missed ? ProactivityBeta.MissedCheckinWords(missed) : null,
                MetricsStrip(s),
                Kit.Row(GBolt, checking ? "Checking In…" : ProactivityBeta.CheckInNowTitle, $"Post a check-in in {BotName()}’s chat right away",
                    Busy(checkInBtn, checking), "proactivity.checkin-now.row"),
                OpenItemsRow("Cards, open items and check-in history")));
            sections.Add(FeedbackBar(FeedbackPlace.RightNow));

            // 3. When It Checks In (Speak Up, times + quiet hours, so a clash shows next to both)
            var speaking = !s.IsObserveOnly;
            var clashes = ProactivityBeta.QuietClashes(s);
            var whenRows = new List<UIElement?>
            {
                Kit.Toggle(GMessage, ProactivityBeta.SpeakUpTitle,
                    ProactivityBeta.SpeakUpSubtitle(s, BotName()),
                    speaking, SetSpeakUp, "proactivity.speak-up"),
            };
            if (speaking)
            {
                if (ProactivityBeta.Supports(s, ProactivityBeta.PauseVersion)) whenRows.Add(PauseRow(s));
                AddTimingRows(whenRows, s, clashes);
            }
            whenRows.Add(NavNoteRow(GQuiet, "Quiet Hours",
                s.QuietHoursActive ? $"Active until {ProactivityBeta.ClockWords(s.QuietEnd)}" : null,
                ProactivityBeta.QuietHoursSummary(s),
                () => OpenSubpage("Quiet Hours", QuietHoursSubpage), "proactivity.quiet-hours-row",
                warnValue: clashes.Any));
            sections.Add(Kit.Section(ProactivityBeta.SectionTitle.When,
                speaking ? $"{ProactivityBeta.ClockZoneNote(s)} Nothing arrives during quiet hours." : ProactivityBeta.SpeakUpOffFooter,
                [.. whenRows]));
            sections.Add(FeedbackBar(FeedbackPlace.Schedule));

            // 4. How It Reaches You
            sections.Add(Kit.Section(ProactivityBeta.SectionTitle.Reach, null,
                // [proactivity-080] What really happens, when it isn't the pick (and not while a change is saving).
                NavNoteRow(GMessage, "Where It Tells You",
                    IsPending("finds_go_to") ? null : ProactivityBeta.DeliveryNote(s),
                    ProactivityBeta.PlaceWords(s.FindsGoTo, BotName()),
                    () => OpenSubpage("Where It Tells You", DeliverySubpage), "proactivity.delivery-row"),
                NumberRow(GMessage, ProactivityBeta.ExtraNudgesTitle, ProactivityBeta.ExtraNudgesSubtitle, s.MessagesLimit24h, 0, 10,
                    "daily_message_budget", FeedbackPlace.Limits, (x, v) => x with { MessagesLimit24h = v }, "proactivity.messages-a-day")));
            sections.Add(FeedbackBar(FeedbackPlace.Limits));

            // 5. What It Watches
            sections.Add(Kit.Section(ProactivityBeta.SectionTitle.Watch,
                "Read-only, always. It never sends, books or changes anything for you.",
                NavNoteRow(GSearch, "What It May Read",
                    ProactivityBeta.SourcesList(s, IsMainBot()),
                    ProactivityBeta.SourcesSummary(s, IsMainBot()),
                    () => OpenSubpage("What It May Read", SourcesSubpage), "proactivity.sources-row"),
                NavNoteRow(GTrack, "Watch For & Leave Alone",
                    ProactivityBeta.GuidanceSubtitle(s, BotName()), null,
                    () => OpenSubpage("Watch For & Leave Alone", GuidanceSubpage), "proactivity.guidance-row")));

            // 6. Advanced
            sections.Add(Kit.Section(null, null,
                NavNoteRow(GSliders, "Advanced", "Overdue items, the hourly chat check, reading tools", null,
                    () => OpenSubpage("Advanced", AdvancedSubpage), "proactivity.advanced-row")));
        }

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
                    sections.Add(PitchSection());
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
                    DrawReady(sections, s);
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
