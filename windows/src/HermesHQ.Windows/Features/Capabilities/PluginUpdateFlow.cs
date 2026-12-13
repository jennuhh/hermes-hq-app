using Hermes.Core;
using Hermes.Core.Capabilities;
using Hermes.Core.Net;
using Hermes.Core.Notifications;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace HermesHQ.Features.Capabilities;

/// Third-party plugin update flow: starts every update without pre-approving capability expansions or
/// caution scan advisories (`Accept: false, Force: false`), and requires explicit interactive user
/// confirmation displaying exact new capabilities, scan findings, and Python packages before applying.
internal static class PluginUpdateFlow
{
    private readonly record struct CopyOutcome(PluginUpdateCopyResult Result, bool Unchanged = false);

    /// Updates one plugin for `profile`, prompting for explicit user consent whenever the update
    /// declares new host capabilities, security-scan caution findings, or new Python packages.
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
            work: ct => UpdateCopyDirectAsync(api, profile, plugin, ct, accept: false, force: false));

        copy = await ResolveInteractiveOutcomeAsync(root, api, profile, plugin, copy, addonOffered: null);

        if (copy.Result is PluginUpdateCopyResult.Computer(var packages))
        {
            await HandOffToMainBotAsync(root, api, [(plugin.Name, packages, [profile])], [plugin]);
            return;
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
        var cancelled = false;

        await RunWithBusyDialogAsync(
            root,
            title: items.Count == 1 ? $"Updating {items[0].Plugin.Title}…" : "Updating Plugins…",
            content: MakeProgressContent(statusText),
            work: async ct =>
            {
                for (var i = 0; i < items.Count; i++)
                {
                    if (ct.IsCancellationRequested) { cancelled = true; break; }
                    var (profile, plugin) = items[i];
                    SetProgress(statusText, $"Updating {AddOnChanges.DisplayTitle(plugin.Name)} ({i + 1} of {items.Count})…");
                    CopyOutcome outcome;
                    if (computerOnly.TryGetValue(plugin.Name, out var knownPackages))
                    {
                        outcome = new CopyOutcome(new PluginUpdateCopyResult.Computer(knownPackages));
                    }
                    else
                    {
                        outcome = await UpdateCopyDirectAsync(api, profile, plugin, ct, accept: false, force: false);
                        if (outcome.Result is PluginUpdateCopyResult.Computer(var pkgs))
                            computerOnly[plugin.Name] = pkgs;
                    }
                    outcomes.Add((profile, plugin, outcome));
                }
                return true;
            });

        if (!cancelled)
        {
            bool? addonOffered = null;
            for (var i = 0; i < outcomes.Count; i++)
            {
                var (profile, plugin, prev) = outcomes[i];
                if (prev.Result is not (PluginUpdateCopyResult.Consent or PluginUpdateCopyResult.Caution or PluginUpdateCopyResult.Computer))
                    continue;
                if (prev.Result is PluginUpdateCopyResult.Computer && addonOffered == null)
                    addonOffered = (await PluginUpdateConsent.GetSupportAsync(api.Session)).Offered;
                var resolved = await ResolveInteractiveOutcomeAsync(root, api, profile, plugin, prev, addonOffered);
                outcomes[i] = (profile, plugin, resolved);
            }
        }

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

    private static async Task<CopyOutcome> ResolveInteractiveOutcomeAsync(
        XamlRoot? root,
        CapabilitiesApi api,
        string profile,
        PluginInfo plugin,
        CopyOutcome current,
        bool? addonOffered)
    {
        var accept = false;
        var force = false;
        IReadOnlyList<string>? approvedCapabilities = null;
        IReadOnlyList<PluginScanFinding>? approvedFindings = null;

        for (var round = 0; round < 3; round++)
        {
            switch (current.Result)
            {
                case PluginUpdateCopyResult.Consent(var lines):
                    if (accept)
                        return new CopyOutcome(new PluginUpdateCopyResult.Failed(PluginUpdateWords.ChangedSince));
                    if (!await ConfirmCapabilitiesAsync(root, plugin.Title, lines))
                        return new CopyOutcome(new PluginUpdateCopyResult.Declined());
                    accept = true;
                    approvedCapabilities = lines;
                    current = await RunWithBusyDialogAsync(
                        root,
                        title: $"Updating {plugin.Title}…",
                        detail: $"Updating {plugin.Title}",
                        work: ct => UpdateCopyDirectAsync(api, profile, plugin, ct, accept: accept, force: force));
                    continue;

                case PluginUpdateCopyResult.Caution(var findings, var found):
                    if (force)
                        return new CopyOutcome(new PluginUpdateCopyResult.Failed(PluginUpdateWords.ChangedSince));
                    if (!await ConfirmFindingsAsync(root, plugin.Title, findings, found))
                        return new CopyOutcome(new PluginUpdateCopyResult.Declined());
                    force = true;
                    approvedFindings = found.Count > 0 ? found : null;
                    current = await RunWithBusyDialogAsync(
                        root,
                        title: $"Updating {plugin.Title}…",
                        detail: $"Updating {plugin.Title}",
                        work: ct => UpdateCopyDirectAsync(api, profile, plugin, ct, accept: accept, force: force));
                    continue;

                case PluginUpdateCopyResult.Computer(var packages):
                    var offered = addonOffered ?? (await PluginUpdateConsent.GetSupportAsync(api.Session)).Offered;
                    if (!offered)
                        return current;
                    if (!await ConfirmPackagesAsync(root, plugin.Title, packages))
                        return new CopyOutcome(new PluginUpdateCopyResult.Declined());
                    var trimmed = packages.Trim();
                    var initial = new PluginUpdateConsent.Approved(
                        packages: trimmed.Length == 0 ? null : trimmed,
                        findings: approvedFindings,
                        capabilities: approvedCapabilities,
                        acceptCapabilities: accept,
                        force: force);
                    return await ApplyConsentAddonInteractivelyAsync(root, api.Session, profile, plugin, initial);

                default:
                    return current;
            }
        }

        return new CopyOutcome(new PluginUpdateCopyResult.Failed(PluginUpdateWords.ChangedSince));
    }

    private static async Task<CopyOutcome> ApplyConsentAddonInteractivelyAsync(
        XamlRoot? root,
        GatewaySession session,
        string profile,
        PluginInfo plugin,
        PluginUpdateConsent.Approved initial)
    {
        var approved = initial;
        var confirmedKinds = new HashSet<string>(StringComparer.Ordinal);

        for (var round = 0; round < 4; round++)
        {
            var outcome = await RunWithBusyDialogAsync(
                root,
                title: $"Updating {plugin.Title}…",
                detail: $"Installing packages for {plugin.Title}",
                work: ct => PluginUpdateConsent.RunWithTransientRetriesAsync(session, profile, plugin.Name, approved, ct: ct));

            switch (outcome)
            {
                case PluginUpdateConsent.JobOutcome.Done(var unchanged):
                    return new CopyOutcome(
                        unchanged ? new PluginUpdateCopyResult.Done() : new PluginUpdateCopyResult.DoneNeedsRestart(),
                        unchanged);

                case PluginUpdateConsent.JobOutcome.Held(var prompt):
                    switch (prompt)
                    {
                        case PluginUpdateConsent.HeldPrompt.Capabilities(var lines, Changed: false)
                            when (approved.Capabilities == null || !approved.Capabilities.SequenceEqual(lines, StringComparer.Ordinal))
                                 && confirmedKinds.Add("capabilities"):
                            if (!await ConfirmCapabilitiesAsync(root, plugin.Title, lines))
                                return new CopyOutcome(new PluginUpdateCopyResult.Declined());
                            approved = new PluginUpdateConsent.Approved(
                                approved.Packages, approved.Findings, lines, acceptCapabilities: true, force: approved.Force);
                            continue;

                        case PluginUpdateConsent.HeldPrompt.Findings(var findings, Changed: false)
                            when (approved.Findings == null || !approved.Findings.SequenceEqual(findings))
                                 && confirmedKinds.Add("findings"):
                            if (!await ConfirmFindingsAsync(root, plugin.Title, [], findings))
                                return new CopyOutcome(new PluginUpdateCopyResult.Declined());
                            approved = new PluginUpdateConsent.Approved(
                                approved.Packages, findings, approved.Capabilities, acceptCapabilities: approved.AcceptCapabilities, force: true);
                            continue;

                        case PluginUpdateConsent.HeldPrompt.Packages(var pkgs, Changed: false)
                            when !string.Equals(approved.Packages, pkgs, StringComparison.Ordinal)
                                 && confirmedKinds.Add("packages"):
                            if (!await ConfirmPackagesAsync(root, plugin.Title, pkgs))
                                return new CopyOutcome(new PluginUpdateCopyResult.Declined());
                            approved = new PluginUpdateConsent.Approved(
                                pkgs, approved.Findings, approved.Capabilities, acceptCapabilities: approved.AcceptCapabilities, force: approved.Force);
                            continue;

                        default:
                            return new CopyOutcome(new PluginUpdateCopyResult.Failed(PluginUpdateWords.ChangedSince));
                    }

                case PluginUpdateConsent.JobOutcome.Restarted:
                    return new CopyOutcome(new PluginUpdateCopyResult.Failed("Hermes restarted before the update finished. Try again."));

                case PluginUpdateConsent.JobOutcome.Failed(var reason):
                    return new CopyOutcome(new PluginUpdateCopyResult.Failed(reason));
            }
        }

        return new CopyOutcome(new PluginUpdateCopyResult.Failed(PluginUpdateWords.ChangedSince));
    }

    private static async Task<bool> ConfirmCapabilitiesAsync(XamlRoot? root, string pluginTitle, IReadOnlyList<string> capabilities)
    {
        if (root == null) return false;
        var body = new StackPanel { Spacing = 8 };
        body.Children.Add(Kit.Text(
            $"The update for {pluginTitle} requests new host capabilities. Review and confirm before updating:",
            13, secondary: true));
        if (capabilities.Count == 0)
        {
            body.Children.Add(Kit.Text("• Additional host capabilities (details not provided by gateway)", 13));
        }
        else
        {
            foreach (var cap in capabilities)
                body.Children.Add(Kit.Text($"• {McpEntryMask.Phone.Text(cap)}", 13));
        }
        var dialog = new ContentDialog
        {
            Title = $"Approve Capabilities for {pluginTitle}?",
            Content = new ScrollViewer { Content = body, MaxHeight = 320, HorizontalScrollMode = ScrollMode.Disabled },
            PrimaryButtonText = "Allow & Update",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        return await Kit.Show(root, dialog) == ContentDialogResult.Primary;
    }

    private static async Task<bool> ConfirmFindingsAsync(
        XamlRoot? root,
        string pluginTitle,
        IReadOnlyList<string> summaryLines,
        IReadOnlyList<PluginScanFinding> structured)
    {
        if (root == null) return false;
        var body = new StackPanel { Spacing = 8 };
        body.Children.Add(Kit.Text(
            $"Hermes’s security scan flagged caution findings in the update for {pluginTitle}. Review before continuing:",
            13, secondary: true));

        var lines = new List<string>();
        foreach (var f in structured)
        {
            var sev = string.IsNullOrWhiteSpace(f.Severity) ? "caution" : f.Severity;
            var cat = string.IsNullOrWhiteSpace(f.Category) ? "finding" : f.Category;
            var loc = string.IsNullOrWhiteSpace(f.File)
                ? ""
                : f.Line is { } ln ? $" ({f.File}:{ln})" : $" ({f.File})";
            lines.Add($"[{sev}] {cat}{loc}");
        }
        if (lines.Count == 0)
            lines.AddRange(summaryLines);
        if (lines.Count == 0)
            lines.Add("Security scan caution advisory (details not provided by gateway).");

        foreach (var line in lines)
            body.Children.Add(Kit.Text($"• {McpEntryMask.Phone.Text(line)}", 13));

        var dialog = new ContentDialog
        {
            Title = $"Security Caution for {pluginTitle}",
            Content = new ScrollViewer { Content = body, MaxHeight = 320, HorizontalScrollMode = ScrollMode.Disabled },
            PrimaryButtonText = "Update Anyway",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        return await Kit.Show(root, dialog) == ContentDialogResult.Primary;
    }

    private static async Task<bool> ConfirmPackagesAsync(XamlRoot? root, string pluginTitle, string packages)
    {
        if (root == null) return false;
        var body = new StackPanel { Spacing = 8 };
        body.Children.Add(Kit.Text(
            $"The update for {pluginTitle} adds Python packages that will be installed on Hermes’s computer:",
            13, secondary: true));
        var display = string.IsNullOrWhiteSpace(packages)
            ? "(package list not provided by gateway)"
            : McpEntryMask.Phone.Text(packages.Trim());
        body.Children.Add(Kit.Text($"• {display}", 13));

        var dialog = new ContentDialog
        {
            Title = $"Install Python Packages for {pluginTitle}?",
            Content = new ScrollViewer { Content = body, MaxHeight = 320, HorizontalScrollMode = ScrollMode.Disabled },
            PrimaryButtonText = "Install & Update",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        return await Kit.Show(root, dialog) == ContentDialogResult.Primary;
    }

    private static async Task<CopyOutcome> UpdateCopyDirectAsync(
        CapabilitiesApi api,
        string profile,
        PluginInfo plugin,
        CancellationToken ct,
        bool accept = false,
        bool force = false,
        int attempts = 4)
    {
        var lastError = "";
        for (var attempt = 0; attempt < Math.Max(1, attempts); attempt++)
        {
            try
            {
                ct.ThrowIfCancellationRequested();
                var result = await api.PluginAsync(new PluginAction.Update(plugin.Name, Accept: accept, Force: force), profile);
                if (result.ConsentRequired)
                    return new CopyOutcome(new PluginUpdateCopyResult.Consent(result.DeltaLines));
                if (result.ScanBlocked)
                {
                    if (string.Equals(result.ScanVerdict, "caution", StringComparison.OrdinalIgnoreCase))
                        return new CopyOutcome(new PluginUpdateCopyResult.Caution(result.ScanFindings, []));
                    return new CopyOutcome(new PluginUpdateCopyResult.Failed(PluginUpdateWords.ScanBlocked));
                }
                if (!result.Ok)
                {
                    if (string.Equals(result.ScanVerdict, "caution", StringComparison.OrdinalIgnoreCase))
                        return new CopyOutcome(new PluginUpdateCopyResult.Caution(result.ScanFindings, []));
                    return new CopyOutcome(new PluginUpdateCopyResult.Failed("Hermes didn’t apply the update."));
                }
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
            catch (Exception ex) when (CapabilitiesWords.IsCautionScanBlock(ex))
            {
                return new CopyOutcome(new PluginUpdateCopyResult.Caution([McpEntryMask.Phone.Text(CapabilitiesWords.Detail(ex))], []));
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
