using Hermes.Core;
using Hermes.Core.Capabilities;
using Hermes.Core.Net;
using Hermes.Core.Notifications;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace HermesHQ.Features.Capabilities;

/// Smooth third-party plugin update flow: once the user triggers an update, capability expansions (`accept: true`),
/// caution scan advisories (`force: true`; Hermes still blocks "dangerous" verdicts server-side), and new Python
/// dependencies (via `PluginUpdateConsent.ApplyAutoAsync`) are applied automatically with transient retries and no
/// extra per-plugin confirmation dialogs (port of App/Capabilities/PluginUpdates.swift).
internal static class PluginUpdateFlow
{
    private readonly record struct CopyOutcome(PluginUpdateCopyResult Result, bool Unchanged = false);

    /// Updates one plugin for `profile` with zero extra per-plugin confirmation prompts.
    /// First-party HQ plugins (`hermes-hq-*`) route to `AddOnUpdateDialog`.
    public static async Task UpdateSingleAsync(XamlRoot? root, CapabilitiesModel model, PluginInfo plugin, string profile)
    {
        if (AddOnChanges.IsHQPlugin(plugin.Name) && CapabilitiesServices.Client is { } client)
        {
            await AddOnUpdateDialog.ShowAsync(root, client, plugin.Name, plugin.Version);
            await model.ReloadPlugins();
            return;
        }

        if (model.Api is not { } api) return;

        var copy = await RunWithBusyDialogAsync(
            root,
            title: $"Updating {plugin.Title}…",
            detail: $"Updating {plugin.Title}",
            work: ct => UpdateCopyDirectAsync(api, profile, plugin, ct));

        if (copy.Result is PluginUpdateCopyResult.Computer(var packages))
        {
            var support = await PluginUpdateConsent.GetSupportAsync(api.Session);
            if (support.Offered)
            {
                IReadOnlyList<PluginScanFinding>? findings = null;
                IReadOnlyList<string>? caps = null;
                copy = await RunWithBusyDialogAsync(
                    root,
                    title: $"Updating {plugin.Title}…",
                    detail: $"Installing packages for {plugin.Title}",
                    work: async ct =>
                    {
                        var trimmed = packages.Trim();
                        var initial = new PluginUpdateConsent.Approved(
                            packages: trimmed.Length == 0 ? null : trimmed,
                            findings: findings,
                            capabilities: caps,
                            acceptCapabilities: true,
                            force: true);
                        var applied = await PluginUpdateConsent.ApplyAutoAsync(api.Session, profile, plugin.Name, initial, ct: ct);
                        return new CopyOutcome(applied.Result, applied.Unchanged);
                    });
            }
            else
            {
                await HandOffToMainBotAsync(root, api, [(plugin.Name, packages, [profile])], [plugin]);
                return;
            }
        }

        switch (copy.Result)
        {
            case PluginUpdateCopyResult.Done:
                PluginUpdateReminder.ClearNeedsComputer(api.Session.Account.Key, [plugin.Name]);
                if (copy.Unchanged)
                    PluginUpdateReminder.NoteConfirmedCurrent(api.Session.Account.Key, profile, plugin.Name, plugin.NewVersion);
                model.PluginNotice = copy.Unchanged ? $"{plugin.Title} is up to date." : $"{plugin.Title} updated.";
                await model.ReloadPlugins();
                break;
            case PluginUpdateCopyResult.DoneNeedsRestart:
                PluginUpdateReminder.ClearNeedsComputer(api.Session.Account.Key, [plugin.Name]);
                model.PluginNotice = $"{plugin.Title} updated. Restart your gateway to apply.";
                await model.ReloadPlugins();
                break;
            case PluginUpdateCopyResult.Declined:
                break;
            case PluginUpdateCopyResult.Failed(var reason):
                Kit.Fail(root, PluginUpdateWords.Couldnt([plugin.Name]), McpEntryMask.Phone.Text(reason));
                break;
        }
    }

    /// Runs an on-demand check across all visible bots and updates every outdated plugin cleanly in one pass.
    public static async Task CheckAndUpdateAllAsync(XamlRoot? root, CapabilitiesModel model)
    {
        if (model.Api is not { } api || CapabilitiesServices.Client is not { } client) return;

        var bots = CapabilitiesServices.Bots();
        var profiles = bots.Count > 0 ? bots.Select(b => b.Name).ToList() : [model.Profile];
        if (!profiles.Contains(model.Profile)) profiles.Insert(0, model.Profile);
        if (bots.Count > 0)
        {
            PluginUpdateReminder.Use(api.Session.Account.Key);
            PluginUpdateReminder.KeepProfiles(api.Session.Account.Key, profiles);
        }

        var lists = new Dictionary<string, List<PluginInfo>>(StringComparer.Ordinal);
        Exception? firstError = null;
        var cancelled = false;

        await RunWithBusyDialogAsync(
            root,
            title: "Checking for Updates…",
            detail: "Checking each bot’s plugins",
            work: async ct =>
            {
                if (await PluginUpdateConsent.IsAvailableAsync(api.Session, ct))
                    PluginUpdateReminder.ClearNeedsComputer(api.Session.Account.Key);

                foreach (var profile in profiles)
                {
                    if (ct.IsCancellationRequested) { cancelled = true; break; }
                    try
                    {
                        lists[profile] = await api.PluginsAsync(profile, ct);
                    }
                    catch (OperationCanceledException) { cancelled = true; break; }
                    catch (Exception ex)
                    {
                        firstError ??= ex;
                        if (CapabilitiesApi.IsTimeout(ex)) break;
                    }
                }
                return true;
            });

        if (cancelled) return;
        await model.ReloadPlugins();

        if (lists.Count == 0 && firstError != null)
        {
            Kit.Fail(root, "Couldn’t Check for Updates", McpEntryMask.Phone.Text(CapabilitiesWords.Detail(firstError)));
            return;
        }

        var outdated = new List<(string Profile, PluginInfo Plugin)>();
        foreach (var (profile, plugins) in lists)
        {
            foreach (var p in plugins)
            {
                if (!p.UpdateAvailable) continue;
                if (!AddOnChanges.IsHQPlugin(p.Name) && PluginUpdateReminder.NeedsComputer(p.Name, p.NewVersion))
                    continue;
                if (PluginUpdateReminder.IsConfirmedCurrent(profile, p.Name, p.NewVersion))
                    continue;
                outdated.Add((profile, p));
            }
        }

        if (outdated.Count == 0)
        {
            var upToDate = new ContentDialog
            {
                Title = "Plugins Are Up to Date",
                Content = Kit.Text("Every plugin on Hermes is at its newest version. Nothing to do.", 14),
                CloseButtonText = "OK",
                DefaultButton = ContentDialogButton.Close,
            };
            await Kit.Show(root, upToDate);
            return;
        }

        var distinctNames = PluginUpdateWords.Distinct(outdated.Select(o => o.Plugin.Name));
        var friendlyTitles = distinctNames.Select(AddOnChanges.DisplayTitle).ToList();
        var summaryLines = new StackPanel { Spacing = 6 };
        summaryLines.Children.Add(Kit.Text(PluginUpdateWords.Why(friendlyTitles), 13, secondary: true));
        foreach (var name in distinctNames)
        {
            var sample = outdated.First(o => o.Plugin.Name == name).Plugin;
            var target = DisplayUpdateVersion(sample);
            var versionWords = target != null ? $" ({sample.Version} → {target})" : "";
            summaryLines.Children.Add(Kit.Text($"• {AddOnChanges.DisplayTitle(name)}{versionWords}", 13));
        }

        var confirm = new ContentDialog
        {
            Title = PluginUpdateWords.Asking(friendlyTitles),
            Content = summaryLines,
            PrimaryButtonText = distinctNames.Count == 1 ? "Update" : "Update All",
            CloseButtonText = "Not Now",
            DefaultButton = ContentDialogButton.Primary,
        };
        if (await Kit.Show(root, confirm) != ContentDialogResult.Primary) return;

        // First-party HQ plugins get their unified release-note update sheet.
        var handledHq = new HashSet<string>(StringComparer.Ordinal);
        var thirdParty = new List<(string Profile, PluginInfo Plugin)>();
        foreach (var entry in outdated)
        {
            if (AddOnChanges.IsHQPlugin(entry.Plugin.Name))
            {
                if (handledHq.Add(entry.Plugin.Name))
                    await AddOnUpdateDialog.ShowAsync(root, client, entry.Plugin.Name, entry.Plugin.Version);
            }
            else
            {
                thirdParty.Add(entry);
            }
        }

        if (thirdParty.Count > 0)
        {
            await UpdateBatchThirdPartyAsync(root, model, api, thirdParty);
        }

        await model.ReloadPlugins();
    }

    private static async Task UpdateBatchThirdPartyAsync(
        XamlRoot? root,
        CapabilitiesModel model,
        CapabilitiesApi api,
        List<(string Profile, PluginInfo Plugin)> items)
    {
        var outcomes = new List<(string Profile, PluginInfo Plugin, CopyOutcome Outcome)>(items.Count);
        var computerOnly = new Dictionary<string, string>(StringComparer.Ordinal);
        var statusText = new TextBlock { Text = $"Updating {items.Count} {(items.Count == 1 ? "plugin" : "plugins")}…", TextWrapping = TextWrapping.Wrap };

        await RunWithBusyDialogAsync(
            root,
            title: items.Count == 1 ? $"Updating {items[0].Plugin.Title}…" : "Updating Plugins…",
            content: MakeProgressContent(statusText),
            work: async ct =>
            {
                for (var i = 0; i < items.Count; i++)
                {
                    if (ct.IsCancellationRequested) break;
                    var (profile, plugin) = items[i];
                    SetProgress(statusText, $"Updating {AddOnChanges.DisplayTitle(plugin.Name)} ({i + 1} of {items.Count})…");
                    CopyOutcome outcome;
                    if (computerOnly.TryGetValue(plugin.Name, out var knownPackages))
                    {
                        outcome = new CopyOutcome(new PluginUpdateCopyResult.Computer(knownPackages));
                    }
                    else
                    {
                        outcome = await UpdateCopyDirectAsync(api, profile, plugin, ct);
                        if (outcome.Result is PluginUpdateCopyResult.Computer(var pkgs))
                            computerOnly[plugin.Name] = pkgs;
                    }
                    outcomes.Add((profile, plugin, outcome));
                }

                var heldIndices = new List<int>();
                for (var i = 0; i < outcomes.Count; i++)
                {
                    if (outcomes[i].Outcome.Result is PluginUpdateCopyResult.Computer)
                        heldIndices.Add(i);
                }

                if (heldIndices.Count > 0 && !ct.IsCancellationRequested && await PluginUpdateConsent.IsAvailableAsync(api.Session, ct))
                {
                    var cachedFindings = new Dictionary<string, IReadOnlyList<PluginScanFinding>?>(StringComparer.Ordinal);
                    var cachedCaps = new Dictionary<string, IReadOnlyList<string>?>(StringComparer.Ordinal);
                    for (var idx = 0; idx < heldIndices.Count; idx++)
                    {
                        if (ct.IsCancellationRequested) break;
                        var at = heldIndices[idx];
                        var (profile, plugin, prev) = outcomes[at];
                        var packages = ((PluginUpdateCopyResult.Computer)prev.Result).Packages;
                        SetProgress(statusText, $"Installing packages for {AddOnChanges.DisplayTitle(plugin.Name)} ({idx + 1} of {heldIndices.Count})…");
                        cachedFindings.TryGetValue(plugin.Name, out var findings);
                        cachedCaps.TryGetValue(plugin.Name, out var caps);
                        var trimmed = packages.Trim();
                        var initial = new PluginUpdateConsent.Approved(
                            packages: trimmed.Length == 0 ? null : trimmed,
                            findings: findings,
                            capabilities: caps,
                            acceptCapabilities: true,
                            force: true);
                        var applied = await PluginUpdateConsent.ApplyAutoAsync(api.Session, profile, plugin.Name, initial, ct: ct);
                        if (applied.Approved.Findings != null) cachedFindings[plugin.Name] = applied.Approved.Findings;
                        if (applied.Approved.Capabilities != null) cachedCaps[plugin.Name] = applied.Approved.Capabilities;
                        outcomes[at] = (profile, plugin, new CopyOutcome(applied.Result, applied.Unchanged));
                    }
                }
                return true;
            });

        var done = outcomes.Where(o => o.Outcome.Result is PluginUpdateCopyResult.Done or PluginUpdateCopyResult.DoneNeedsRestart).ToList();
        var needsRestart = outcomes.Any(o => o.Outcome.Result is PluginUpdateCopyResult.DoneNeedsRestart);
        var failed = outcomes.Where(o => o.Outcome.Result is PluginUpdateCopyResult.Failed).ToList();
        var computer = outcomes.Where(o => o.Outcome.Result is PluginUpdateCopyResult.Computer).ToList();

        if (done.Count > 0)
        {
            PluginUpdateReminder.ClearNeedsComputer(
                api.Session.Account.Key,
                PluginUpdateWords.Distinct(done.Select(d => d.Plugin.Name)));
            var unchangedEntries = done
                .Where(d => d.Outcome.Unchanged)
                .Select(d => (d.Profile, d.Plugin.Name, d.Plugin.NewVersion))
                .ToList();
            if (unchangedEntries.Count > 0)
                PluginUpdateReminder.NoteConfirmedCurrent(api.Session.Account.Key, unchangedEntries);
            var updatedNames = PluginUpdateWords.Distinct(done.Select(d => d.Plugin.Name));
            var label = updatedNames.Count == 1 ? AddOnChanges.DisplayTitle(updatedNames[0]) : $"{updatedNames.Count} plugins";
            model.PluginNotice = needsRestart
                ? $"{label} updated. Restart your gateway to apply."
                : $"{label} updated.";
            model.Notify();
        }

        if (computer.Count > 0)
        {
            var names = PluginUpdateWords.Distinct(computer.Select(c => c.Plugin.Name));
            var rows = names.Select(name =>
            {
                var copies = computer.Where(c => c.Plugin.Name == name).ToList();
                var pkgs = ((PluginUpdateCopyResult.Computer)copies[0].Outcome.Result).Packages;
                var profs = (IReadOnlyList<string>)PluginUpdateWords.Distinct(copies.Select(c => c.Profile));
                return (name, pkgs, profs);
            }).ToList();
            var plugins = names.Select(name => computer.First(c => c.Plugin.Name == name).Plugin).ToList();
            await HandOffToMainBotAsync(root, api, rows, plugins);
        }
        else if (failed.Count > 0)
        {
            var failedNames = PluginUpdateWords.Distinct(failed.Select(f => f.Plugin.Name));
            var firstReason = ((PluginUpdateCopyResult.Failed)failed[0].Outcome.Result).Reason;
            Kit.Fail(root, PluginUpdateWords.Couldnt(failedNames), McpEntryMask.Phone.Text(firstReason));
        }
    }

    private static async Task<CopyOutcome> UpdateCopyDirectAsync(
        CapabilitiesApi api,
        string profile,
        PluginInfo plugin,
        CancellationToken ct,
        int attempts = 4)
    {
        var lastError = "";
        for (var attempt = 0; attempt < Math.Max(1, attempts); attempt++)
        {
            try
            {
                ct.ThrowIfCancellationRequested();
                var result = await api.PluginAsync(new PluginAction.Update(plugin.Name, Accept: true, Force: true), profile);
                if (result.ScanBlocked)
                    return new CopyOutcome(new PluginUpdateCopyResult.Failed(PluginUpdateWords.ScanBlocked));
                if (!result.Ok)
                    return new CopyOutcome(new PluginUpdateCopyResult.Failed("Hermes didn’t apply the update."));
                return new CopyOutcome(
                    result.NeedsRestart ? new PluginUpdateCopyResult.DoneNeedsRestart() : new PluginUpdateCopyResult.Done(),
                    result.Unchanged);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                return new CopyOutcome(new PluginUpdateCopyResult.Declined());
            }
            catch (GatewayException rpc) when (rpc.Code == "rpc" && PluginUpdateWords.IsForComputer(rpc.Message))
            {
                return new CopyOutcome(new PluginUpdateCopyResult.Computer(PluginUpdateWords.PackagesIn(rpc.Message)));
            }
            catch (Exception ex)
            {
                if (!PluginUpdateConsent.IsRetryableUpdateError(ex))
                    return new CopyOutcome(new PluginUpdateCopyResult.Failed(McpEntryMask.Phone.Text(CapabilitiesWords.Detail(ex))));
                lastError = McpEntryMask.Phone.Text(CapabilitiesWords.Detail(ex));
                if (attempt + 1 < attempts)
                    await Task.Delay(TimeSpan.FromSeconds(attempt == 0 ? 2 : 4), ct);
            }
        }
        return new CopyOutcome(new PluginUpdateCopyResult.Failed(lastError.Length > 0 ? lastError : "Hermes didn’t apply the update."));
    }

    /// Clean update target label for a plugin: never displays a raw Git commit SHA.
    public static string? DisplayUpdateVersion(PluginInfo plugin)
    {
        if (plugin.NewVersion is { Length: > 0 } raw && !AddOnChanges.IsCommitSha(raw))
            return raw;
        if (AddOnChanges.IsHQPlugin(plugin.Name))
        {
            var known = AddOnChanges.BestTargetVersion(
                AddOnChanges.Newest(AddOnChanges.BuiltInChanges(plugin.Name, plugin.Version, limit: 1)),
                null,
                plugin.Name);
            if (!string.IsNullOrEmpty(known) && !AddOnChanges.IsCommitSha(known)
                && (string.IsNullOrWhiteSpace(plugin.Version) || !AddOnChanges.VersionAtLeast(plugin.Version, known)))
                return known;
        }
        return null;
    }

    private static async Task HandOffToMainBotAsync(
        XamlRoot? root,
        CapabilitiesApi api,
        IReadOnlyList<(string Name, string Packages, IReadOnlyList<string> Profiles)> rows,
        IReadOnlyList<PluginInfo> plugins)
    {
        foreach (var p in plugins)
            PluginUpdateReminder.NoteNeedsComputer(api.Session.Account.Key, p.Name, p.NewVersion);

        var names = rows.Select(r => r.Name).ToList();
        var packages = rows.Select(r => r.Packages).ToList();
        var bots = CapabilitiesServices.Bots();
        var mainBot = bots.FirstOrDefault(b => b.Name == "default") ?? bots.FirstOrDefault();
        var botName = mainBot?.DisplayName ?? "Hermes";
        var promptDialog = new ContentDialog
        {
            Title = PluginUpdateWords.AddsPackages(names),
            Content = Kit.Text(PluginUpdateWords.NeedsBot(names, packages, botName), 14),
            PrimaryButtonText = mainBot != null ? PluginUpdateWords.AskBot(botName, names.Count) : "",
            CloseButtonText = "OK",
            DefaultButton = mainBot != null ? ContentDialogButton.Primary : ContentDialogButton.Close,
        };
        if (await Kit.Show(root, promptDialog) == ContentDialogResult.Primary && mainBot != null && CapabilitiesServices.Client is { } client)
        {
            try
            {
                var chatId = await client.BotChatIdAsync(mainBot);
                var prompt = PluginUpdateWords.BotUpdatePrompt(rows);
                Navigator.Go(new ChatDestination(mainBot.Name, chatId, mainBot.DisplayName, prompt));
            }
            catch (Exception ex)
            {
                AppLog.Note("plugins", $"could not open bot chat for plugin update: {CapabilitiesWords.Detail(ex)}");
                Kit.Fail(root, $"Couldn’t Ask {botName}", McpEntryMask.Phone.Text(CapabilitiesWords.Detail(ex)));
            }
        }
    }

    private static StackPanel MakeProgressContent(TextBlock label)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        panel.Children.Add(new ProgressRing { IsActive = true, Width = 20, Height = 20 });
        panel.Children.Add(label);
        return panel;
    }

    private static void SetProgress(TextBlock label, string text)
    {
        try { label.DispatcherQueue?.TryEnqueue(() => label.Text = text); }
        catch (Exception) { }
    }

    private static Task<T> RunWithBusyDialogAsync<T>(XamlRoot? root, string title, string detail, Func<CancellationToken, Task<T>> work) =>
        RunWithBusyDialogAsync(root, title, Kit.Busy(detail), work);

    private static async Task<T> RunWithBusyDialogAsync<T>(XamlRoot? root, string title, object content, Func<CancellationToken, Task<T>> work)
    {
        var busy = new ContentDialog
        {
            Title = title,
            Content = content,
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        using var cts = new CancellationTokenSource();
        busy.Closed += (_, _) => { try { cts.Cancel(); } catch (ObjectDisposedException) { } };

        var task = Task.Run(() => work(cts.Token));
        if (root != null && !task.IsCompleted)
        {
            var opened = false;
            var finished = false;
            busy.Opened += (_, _) =>
            {
                opened = true;
                if (finished) { try { busy.Hide(); } catch (Exception) { } }
            };
            var showTask = Kit.Show(root, busy);
            _ = task.ContinueWith(_ =>
            {
                try
                {
                    busy.DispatcherQueue?.TryEnqueue(() =>
                    {
                        finished = true;
                        if (opened) { try { busy.Hide(); } catch (Exception) { } }
                    });
                }
                catch (Exception) { }
            });
            await showTask;
        }
        return await task;
    }
}
