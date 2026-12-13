using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.Gateways;
using Hermes.Core.Net;
using Hermes.Core.Settings;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace HermesHQ.Features.Settings;

/// Settings › Hermes › Provider Accounts (App/Settings/Config/ProviderAccountsSection.swift):
/// manages multiple Claude / provider logins and backup API keys (`GET`/`POST`/`DELETE /api/credentials/pool`)
/// plus the automatic switching rule (`credential_pool_strategies.<provider>` via `GatewayConfigStore`).
internal static class ProviderAccountsPane
{
    public const string Target = "provider-accounts";
    public const string Title = "Provider Accounts";

    public static FrameworkElement Make(GatewayConfigStore store)
    {
        if (AppState.Client is not { } client)
        {
            return Kit.Page(Kit.Section(Title,
                "Connect to your gateway to manage multiple Claude and provider accounts.",
                Kit.Row(null, "Not connected to a gateway.")));
        }

        var api = new CredentialPoolApi(client.Session);
        var oauthApi = new OAuthProvidersApi(client.Session);
        var ui = DispatcherQueue.GetForCurrentThread();
        var host = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var loading = true;
        var unsupported = false;
        string? loadError = null;
        string? actionError = null;
        IReadOnlyList<CredentialPoolProvider> pools = [];
        IReadOnlyList<OAuthProviderRow> oauthRows = [];
        ModelOptions? catalog = null;

        async Task ReloadAsync()
        {
            loading = pools.Count == 0 && oauthRows.Count == 0;
            loadError = null;
            ui.TryEnqueue(Draw);
            try
            {
                var poolTask = api.ListPoolsAsync();
                var catalogTask = api.LoadUsageCatalogAsync();
                var configTask = store.LoadAsync();
                var oauthTask = LoadOAuthQuietlyAsync();
                await Task.WhenAll(poolTask, catalogTask, configTask, oauthTask);
                pools = poolTask.Result;
                catalog = catalogTask.Result;
                oauthRows = oauthTask.Result;
                unsupported = false;
            }
            catch (GatewayException gx) when (gx.Code == "http" && gx.Status == 404)
            {
                unsupported = true;
                pools = [];
                oauthRows = await LoadOAuthQuietlyAsync();
            }
            catch (Exception x) when (x is GatewayException or HttpRequestException or OperationCanceledException)
            {
                AppLog.Note("settings", $"credential pool load failed: {x.GetType().Name}");
                loadError = SettingsErrorText.Load(x);
            }
            finally
            {
                loading = false;
                ui.TryEnqueue(Draw);
            }
        }

        async Task<IReadOnlyList<OAuthProviderRow>> LoadOAuthQuietlyAsync()
        {
            try { return await oauthApi.ListAsync(); }
            catch (Exception) { return []; }
        }

        OAuthProviderRow? OAuthFor(string providerId)
        {
            var key = CredentialPoolSupport.PoolKey(providerId);
            return oauthRows.FirstOrDefault(r =>
                string.Equals(r.Id, providerId, StringComparison.OrdinalIgnoreCase)
                || string.Equals(CredentialPoolSupport.PoolKey(r.Id), key, StringComparison.OrdinalIgnoreCase));
        }

        async Task SignInPkceAsync(OAuthProviderRow account)
        {
            if (host.XamlRoot is not { } root) return;
            OAuthStartSession started;
            try { started = await oauthApi.StartAsync(account.Id); }
            catch (Exception x)
            {
                actionError = SettingsErrorText.Save(x);
                ui.TryEnqueue(Draw);
                return;
            }
            var safeAuthUri = SafeUriPolicy.TryExternalHttps(started.AuthUrl, out var parsedAuth) ? parsedAuth : null;
            if (safeAuthUri != null) _ = SafeLauncher.TryOpenHttpsAsync(safeAuthUri);

            var cts = new CancellationTokenSource();
            var completed = false;
            var codeBox = new TextBox { Header = "Authorization Code or Callback URL", PlaceholderText = "Paste callback URL or code…" };
            var statusLine = new TextBlock { Text = "Complete sign-in in your browser, or paste the callback URL / code below.", FontSize = 12, TextWrapping = TextWrapping.Wrap, Foreground = Kit.B("TextFillColorSecondaryBrush") };
            var body = new StackPanel { Spacing = 10, MinWidth = 420 };
            if (safeAuthUri is { } openUrl)
            {
                var openBtn = new Button { Content = "Open Sign-In Page in Browser" };
                openBtn.Click += (_, _) => _ = SafeLauncher.TryOpenHttpsAsync(openUrl);
                body.Children.Add(openBtn);
            }
            if (started.UserCode is { Length: > 0 } uc)
                body.Children.Add(new TextBlock { Text = $"Verification code: {uc}", FontWeight = FontWeights.SemiBold });
            body.Children.Add(codeBox);
            body.Children.Add(statusLine);

            var dialog = new ContentDialog
            {
                Title = $"{account.EffectiveSignInLabel} — {account.Name}",
                Content = body,
                PrimaryButtonText = "Complete Sign-In",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Primary,
                IsPrimaryButtonEnabled = false,
            };
            codeBox.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = codeBox.Text.Trim().Length > 0;

            _ = Task.Run(async () =>
            {
                while (!cts.IsCancellationRequested && !completed)
                {
                    try { await Task.Delay(TimeSpan.FromSeconds(2), cts.Token); } catch (OperationCanceledException) { break; }
                    try
                    {
                        var poll = await oauthApi.PollAsync(account.Id, started.SessionId, cts.Token);
                        if (poll.IsApproved)
                        {
                            completed = true;
                            ui.TryEnqueue(() => dialog.Hide());
                            break;
                        }
                        if (!poll.IsPending)
                        {
                            var msg = poll.Message ?? poll.Error ?? $"Sign-in did not complete ({poll.Status}).";
                            ui.TryEnqueue(() => statusLine.Text = msg);
                            break;
                        }
                    }
                    catch (Exception) { }
                }
            });

            var result = await SafeDialog.ShowAsync(root, dialog);
            cts.Cancel();
            if (completed)
            {
                await ReloadAsync();
                return;
            }
            if (result == ContentDialogResult.Primary && codeBox.Text.Trim() is { Length: > 0 } pasted)
            {
                try
                {
                    var submit = await oauthApi.SubmitAsync(account.Id, started.SessionId, pasted);
                    if (submit.IsApproved) { await ReloadAsync(); return; }
                    actionError = submit.Message ?? submit.Error ?? $"Sign-in was not accepted ({submit.Status}).";
                    ui.TryEnqueue(Draw);
                    return;
                }
                catch (Exception x)
                {
                    actionError = SettingsErrorText.Save(x);
                    ui.TryEnqueue(Draw);
                    return;
                }
            }
            _ = oauthApi.CancelAsync(started.SessionId);
        }

        async Task DisconnectOAuthAsync(OAuthProviderRow account, string mode, string title, string message, string action)
        {
            if (host.XamlRoot is not { } root) return;
            var confirm = new ContentDialog
            {
                Title = title,
                Content = message,
                PrimaryButtonText = action,
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await SafeDialog.ShowAsync(root, confirm) != ContentDialogResult.Primary) return;
            try
            {
                actionError = null;
                await oauthApi.DisconnectAsync(account.Id, mode: mode);
                await ReloadAsync();
            }
            catch (Exception x)
            {
                actionError = SettingsErrorText.Save(x);
                ui.TryEnqueue(Draw);
            }
        }

        IReadOnlyList<UsageAccount> UsageFor(string providerId)
        {
            if (catalog == null) return [];
            var key = CredentialPoolSupport.PoolKey(providerId);
            var row = catalog.Providers.FirstOrDefault(p => CredentialPoolSupport.PoolKey(p.Slug) == key);
            return row?.Usage?.Accounts ?? [];
        }

        async Task AddAccountAsync(string providerId, string providerTitle, int existingCount)
        {
            if (host.XamlRoot is not { } root) return;
            var canOAuth = CredentialPoolSupport.SupportsOAuthAdd(providerId);
            var canKey = CredentialPoolSupport.SupportsApiKeyAdd(providerId);
            var useOAuth = canOAuth && CredentialPoolSupport.PoolKey(providerId) != "openrouter";

            var dialog = new ContentDialog
            {
                Title = existingCount == 0 ? $"Add {providerTitle} Account" : "Add Backup Account",
                PrimaryButtonText = useOAuth ? "Sign In in Terminal" : "Add API Key",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Primary,
            };

            var body = new StackPanel { Spacing = 12, MinWidth = 420 };
            var modePanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
            var oauthRadio = new RadioButton { Content = CredentialPoolSupport.OAuthAccountTitle(providerId), GroupName = "pool-add-mode", IsChecked = useOAuth };
            var keyRadio = new RadioButton { Content = "API Key", GroupName = "pool-add-mode", IsChecked = !useOAuth };
            if (canOAuth && canKey)
            {
                modePanel.Children.Add(oauthRadio);
                modePanel.Children.Add(keyRadio);
                body.Children.Add(modePanel);
            }

            var labelBox = new TextBox { Header = "Account Name (optional)", PlaceholderText = "e.g. Work, Personal, Team" };
            AutomationProperties.SetAutomationId(labelBox, "add-account.label");
            body.Children.Add(labelBox);

            // OAuth flow section
            var oauthBox = new StackPanel { Spacing = 8 };
            oauthBox.Children.Add(new TextBlock
            {
                Text = CredentialPoolSupport.OAuthSignInDetail(providerId),
                FontSize = 12, TextWrapping = TextWrapping.Wrap,
                Foreground = Kit.B("TextFillColorSecondaryBrush"),
            });
            var cmdText = new TextBlock
            {
                FontFamily = new FontFamily("Consolas"), FontSize = 12, TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true, Foreground = Kit.B("TextFillColorPrimaryBrush"),
            };
            void UpdateCmd() => cmdText.Text = CredentialPoolSupport.OAuthAddCommand(providerId, labelBox.Text);
            UpdateCmd();
            labelBox.TextChanged += (_, _) => UpdateCmd();
            var copyBtn = new Button { Content = "Copy", Padding = new Thickness(10, 4, 10, 4) };
            copyBtn.Click += async (_, _) =>
            {
                if (!SafeClipboard.TrySetText(cmdText.Text)) return;
                copyBtn.Content = "Copied";
                await Task.Delay(1500);
                copyBtn.Content = "Copy";
            };
            var cmdGrid = new Grid { ColumnSpacing = 8 };
            cmdGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cmdGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            cmdGrid.Children.Add(cmdText);
            Grid.SetColumn(copyBtn, 1);
            cmdGrid.Children.Add(copyBtn);
            oauthBox.Children.Add(new Border
            {
                Child = cmdGrid, Padding = new Thickness(10, 8, 10, 8), CornerRadius = new CornerRadius(6),
                Background = Kit.B("HQGroupedBrush"), BorderBrush = Kit.B("CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
            });
            body.Children.Add(oauthBox);

            // API key flow section
            var keyBox = new StackPanel { Spacing = 8 };
            var secretBox = new PasswordBox
            {
                Header = $"{providerTitle} API Key",
                PlaceholderText = CredentialPoolSupport.PoolKey(providerId) == "anthropic" ? "sk-ant-api03-..." : "Paste API key",
            };
            AutomationProperties.SetAutomationId(secretBox, "add-account.api-key");
            keyBox.Children.Add(secretBox);
            keyBox.Children.Add(new TextBlock
            {
                Text = $"Saved directly in {providerTitle}’s rotation on {HostWord.Phrase}, never stored in Hermes HQ.",
                FontSize = 12, TextWrapping = TextWrapping.Wrap,
                Foreground = Kit.B("TextFillColorSecondaryBrush"),
            });
            body.Children.Add(keyBox);

            var errorText = new TextBlock
            {
                FontSize = 12, TextWrapping = TextWrapping.Wrap,
                Foreground = Kit.B("SystemFillColorCriticalBrush"),
                Visibility = Visibility.Collapsed,
            };
            body.Children.Add(errorText);

            void SyncMode()
            {
                var oauth = canOAuth && (oauthRadio.IsChecked == true || !canKey);
                oauthBox.Visibility = oauth ? Visibility.Visible : Visibility.Collapsed;
                keyBox.Visibility = oauth ? Visibility.Collapsed : Visibility.Visible;
                dialog.PrimaryButtonText = oauth ? "Sign In in Terminal" : "Add API Key";
                dialog.IsPrimaryButtonEnabled = oauth || secretBox.Password.Trim().Length > 0;
            }
            oauthRadio.Checked += (_, _) => SyncMode();
            keyRadio.Checked += (_, _) => SyncMode();
            secretBox.PasswordChanged += (_, _) => SyncMode();
            SyncMode();

            dialog.Content = body;
            dialog.PrimaryButtonClick += async (_, args) =>
            {
                var oauth = canOAuth && (oauthRadio.IsChecked == true || !canKey);
                if (oauth)
                {
                    var command = CredentialPoolSupport.OAuthAddCommand(providerId, labelBox.Text);
                    Workspace.TerminalPage.OpenWithCommand(command);
                    return;
                }
                var deferral = args.GetDeferral();
                try
                {
                    errorText.Visibility = Visibility.Collapsed;
                    await api.AddApiKeyAsync(CredentialPoolSupport.PoolKey(providerId), secretBox.Password.Trim(), labelBox.Text);
                    AppLog.Note("settings", $"credential pool key added ({CredentialPoolSupport.PoolKey(providerId)})");
                }
                catch (Exception x)
                {
                    AppLog.Note("settings", $"credential pool add failed: {x.GetType().Name}");
                    errorText.Text = SettingsErrorText.Save(x);
                    errorText.Visibility = Visibility.Visible;
                    args.Cancel = true;
                }
                finally
                {
                    deferral.Complete();
                }
            };

            if (await SafeDialog.ShowAsync(root, dialog) == ContentDialogResult.Primary)
                await ReloadAsync();
        }

        async Task RemoveAccountAsync(string providerId, string providerTitle, CredentialPoolAccountView view)
        {
            if (host.XamlRoot is not { } root) return;
            var confirm = new ContentDialog
            {
                Title = $"Remove {view.DisplayName}?",
                Content = $"Hermes removes this credential from {providerTitle}’s rotation on {HostWord.Phrase}.",
                PrimaryButtonText = "Remove",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await SafeDialog.ShowAsync(root, confirm) != ContentDialogResult.Primary) return;
            try
            {
                actionError = null;
                await api.RemoveEntryAsync(CredentialPoolSupport.PoolKey(providerId), view.Entry.Index);
                AppLog.Note("settings", $"credential pool entry removed ({CredentialPoolSupport.PoolKey(providerId)})");
                await ReloadAsync();
            }
            catch (Exception x)
            {
                AppLog.Note("settings", $"credential pool remove failed: {x.GetType().Name}");
                actionError = SettingsErrorText.Save(x);
                ui.TryEnqueue(Draw);
            }
        }

        FrameworkElement ProviderSection(string providerId, IReadOnlyList<CredentialPoolEntry> entries)
        {
            var title = CredentialPoolSupport.ProviderDisplayTitle(providerId);
            var views = CredentialPoolSupport.AccountViews(providerId, entries, UsageFor(providerId));
            var pooled = views.Count >= 2;
            var rows = new List<UIElement>();

            if (views.Count == 0)
            {
                rows.Add(Kit.Row(null, "No accounts added yet."));
            }
            else
            {
                foreach (var item in views)
                {
                    var captured = item;
                    rows.Add(AccountRow(item, showActive: pooled, onRemove: () => _ = RemoveAccountAsync(providerId, title, captured)));
                }
            }

            var addTitle = views.Count switch
            {
                0 => "Add an account or API key",
                1 => "Add a second account for automatic failover",
                _ => "Add another account or backup API key",
            };
            var addButtonText = views.Count switch
            {
                0 => "Add Account…",
                1 => "Add Backup…",
                _ => "Add Another…",
            };
            var addBtn = Kit.Push(addButtonText, () => _ = AddAccountAsync(providerId, title, views.Count));
            AutomationProperties.SetAutomationId(addBtn, $"provider-accounts.add.{providerId}");
            rows.Add(Kit.Row("\uE710", addTitle, null, addBtn, $"row:pool-add-{providerId}"));

            if (OAuthFor(providerId) is { } oauth)
            {
                if (oauth.Inherited)
                    rows.Add(Kit.Row("\uE946", "Inherited from Default Profile", oauth.Subtitle ?? $"Shared from the default profile on {HostWord.Phrase}"));
                if (oauth.PlanNotice is { } notice)
                    rows.Add(Kit.Row(null, notice));
                if (oauth.IsSavedModelCompletion)
                    rows.Add(Kit.Row("\uE946", "OAuth Sign-In Discontinued", $"OAuth sign-in for {oauth.Name} has been discontinued. Saved model configuration remains available via API key."));
                if (oauth.IsPkce)
                {
                    var pkceBtn = Kit.Push(oauth.EffectiveSignInLabel, () => _ = SignInPkceAsync(oauth));
                    AutomationProperties.SetAutomationId(pkceBtn, $"provider-accounts.pkce.{oauth.Id}");
                    rows.Add(Kit.Row("\uE774", oauth.EffectiveSignInLabel, oauth.Subtitle, pkceBtn));
                }
                if (oauth.Connected && !oauth.CanSignOut && oauth.DisconnectHint is { } hint)
                    rows.Add(Kit.Row(null, hint));
                if (oauth.ConnectionsUrl is { } connUrl && SafeUriPolicy.TryExternalHttp(connUrl, out var safeConnUrl))
                {
                    var openConn = Kit.Push("Open", () => _ = SafeLauncher.TryOpenHttpAsync(safeConnUrl));
                    rows.Add(Kit.Row("\uE8A7", oauth.ConnectionsLabel ?? "Manage Connections", null, openConn));
                }
                foreach (var link in oauth.Links)
                {
                    if (!SafeUriPolicy.TryExternalHttp(link.Url, out var safeLinkUrl)) continue;
                    var openLink = Kit.Push("Open", () => _ = SafeLauncher.TryOpenHttpAsync(safeLinkUrl));
                    rows.Add(Kit.Row("\uE71B", link.Label, null, openLink));
                }
                if (oauth.Connected && oauth.CanSignOut && oauth.SplitSignOut)
                {
                    var signOutBtn = Kit.Push(oauth.EffectiveSignOutLabel, () => _ = DisconnectOAuthAsync(
                        oauth, "sign_out", $"{oauth.EffectiveSignOutLabel}?",
                        oauth.SignOutConfirm ?? $"Sign out on {HostWord.Phrase} without revoking the provider grant.",
                        oauth.EffectiveSignOutLabel));
                    rows.Add(Kit.Row(null, oauth.EffectiveSignOutLabel, "Keep provider grant", signOutBtn));
                    var disconnectBtn = Kit.Push(oauth.EffectiveDisconnectLabel, () => _ = DisconnectOAuthAsync(
                        oauth, "disconnect", $"{oauth.EffectiveDisconnectLabel}?",
                        oauth.DisconnectConfirm ?? $"Sign out and revoke the OAuth grant for {oauth.Name}.",
                        oauth.EffectiveDisconnectLabel));
                    rows.Add(Kit.Row(null, oauth.EffectiveDisconnectLabel, "Revoke provider grant", disconnectBtn));
                }
            }

            if (pooled)
            {
                var current = CredentialPoolSupport.Strategy(providerId, store.Config);
                rows.Add(Kit.Picker(null, "When an Account Runs Out", current.Detail(),
                    CredentialPoolStrategyText.PickerOptions, current,
                    picked =>
                    {
                        store.Set(CredentialPoolSupport.StrategyConfigKey(providerId), JsonValue.Create(picked.WireName()));
                        ui.TryEnqueue(Draw);
                    },
                    $"provider-accounts.strategy.{providerId}"));
            }

            var headerText = pooled ? $"{title} · Auto-Switch" : title;
            var footer = CredentialPoolSupport.SectionFooter(title, views.Count, HostWord.Phrase);
            return Kit.Section(headerText, footer, [.. rows]);
        }

        UIElement AccountRow(CredentialPoolAccountView item, bool showActive, Action onRemove)
        {
            var dotBrush = item.Tone switch
            {
                CredentialPoolAccountTone.Ready => Kit.B("HQGreenBrush"),
                CredentialPoolAccountTone.Expired => Kit.B("SystemFillColorCriticalBrush"),
                _ => Kit.B("HQOrangeBrush"),
            };

            var content = new StackPanel { Spacing = 4, Padding = new Thickness(14, 10, 14, 10) };
            var top = new Grid { ColumnSpacing = 8 };
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var titleLine = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            titleLine.Children.Add(new Ellipse { Width = 8, Height = 8, Fill = dotBrush, VerticalAlignment = VerticalAlignment.Center });
            titleLine.Children.Add(new TextBlock { Text = item.DisplayName, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
            titleLine.Children.Add(Badge(item.KindBadge, Kit.B("HQPressedBrush"), Kit.B("TextFillColorSecondaryBrush")));
            if (showActive && item.IsPrimary)
                titleLine.Children.Add(Badge("Active", Kit.B("HQPressedBrush"), Kit.B("HQGreenBrush")));
            top.Children.Add(titleLine);

            var removeBtn = Kit.Push("Remove", onRemove, destructive: true);
            AutomationProperties.SetAutomationId(removeBtn, $"provider-account.remove.{item.Entry.Id}");
            Grid.SetColumn(removeBtn, 1);
            top.Children.Add(removeBtn);
            content.Children.Add(top);

            content.Children.Add(new TextBlock
            {
                Text = item.DetailLine, FontSize = 12, TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(16, 0, 0, 0),
                Foreground = item.Tone is CredentialPoolAccountTone.Limited or CredentialPoolAccountTone.Expired
                    ? dotBrush : Kit.B("TextFillColorSecondaryBrush"),
            });

            if (item.LeftFraction is { } left)
            {
                var bar = new ProgressBar
                {
                    Value = left * 100.0, Maximum = 100.0, Margin = new Thickness(16, 2, 0, 0),
                };
                if (left < 0.1) bar.Foreground = Kit.B("SystemFillColorCriticalBrush");
                else if (left < 0.25) bar.Foreground = Kit.B("SystemFillColorCautionBrush");
                content.Children.Add(bar);
            }

            AutomationProperties.SetAutomationId(content, $"provider-account.{item.Entry.Id}");
            return content;
        }

        static Border Badge(string text, Brush background, Brush foreground) => new()
        {
            CornerRadius = new CornerRadius(9),
            Padding = new Thickness(7, 1, 7, 2),
            Background = background,
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock { Text = text, FontSize = 11, FontWeight = FontWeights.SemiBold, Foreground = foreground },
        };

        void Draw()
        {
            var sections = new List<UIElement?>();
            if (actionError != null)
            {
                sections.Add(Kit.Section(null, null,
                    Kit.Row("\uE7BA", "Couldn’t Update Account", actionError,
                        Kit.Push("Dismiss", () => { actionError = null; Draw(); }))));
            }
            if (loading)
            {
                sections.Add(Kit.Section(null, null,
                    Kit.Row(null, "Loading accounts…", null, new ProgressRing { IsActive = true, Width = 18, Height = 18 })));
            }
            else if (unsupported)
            {
                sections.Add(Kit.Section("Claude (Anthropic)",
                    "Update Hermes on your gateway to v0.23.5 or newer to manage multiple accounts from Hermes HQ.",
                    Kit.Row(null, "Multi-account pools need a newer Hermes gateway.")));
            }
            else if (loadError != null)
            {
                sections.Add(Kit.Section(null, null,
                    Kit.Row(null, "Couldn’t Load Accounts", loadError,
                        Kit.Push("Try Again", () => _ = ReloadAsync()))));
            }
            else
            {
                // Always lead with Claude (Anthropic) so adding a second Claude account is immediately one click away.
                var byKey = new Dictionary<string, List<CredentialPoolEntry>>(StringComparer.OrdinalIgnoreCase);
                foreach (var p in pools)
                {
                    var key = CredentialPoolSupport.PoolKey(p.Provider);
                    if (!byKey.TryGetValue(key, out var list)) byKey[key] = list = [];
                    list.AddRange(p.Entries);
                }
                byKey.TryGetValue("anthropic", out var claudeEntries);
                sections.Add(ProviderSection("anthropic", claudeEntries ?? []));
                foreach (var (key, list) in byKey.OrderBy(kv => kv.Key, StringComparer.OrdinalIgnoreCase))
                {
                    if (key == "anthropic") continue;
                    sections.Add(ProviderSection(key, list));
                }
            }
            host.Content = Kit.Page([.. sections]);
        }

        void OnConfigChanged() => ui.TryEnqueue(Draw);
        store.Changed += OnConfigChanged;
        host.Unloaded += (_, _) =>
        {
            store.Changed -= OnConfigChanged;
            _ = store.Flush();
        };

        Draw();
        _ = ReloadAsync();
        return host;
    }
}
