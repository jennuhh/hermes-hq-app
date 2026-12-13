using Hermes.Core;
using Hermes.Core.Attachments;
using Hermes.Core.Browser;
using Hermes.Core.Questions;
using Hermes.Core.Rpc;
using Hermes.Core.Transcripts;
using HermesHQ.Features.Attachments;
using HermesHQ.Features.Insights;
using HermesHQ.Features.Transcript;
using HermesHQ.Features.Workspace;
using HermesHQ.Pages;
using HermesHQ.Services;
using HermesHQ.Shell;
using DispatcherQueue = Microsoft.UI.Dispatching.DispatcherQueue;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Tab = Hermes.Core.Browser.PreviewWorkspace.Tab;

namespace HermesHQ.Features.Browser;

/// Chat-owned browser workspace. The bot's streamed Watch Browser remains a separate viewer.
internal sealed class PreviewPanel
{
    private readonly ChatContext _ctx;
    private readonly ChatInspector _inspector;
    private readonly HermesClient _client;
    private readonly DispatcherQueue _ui;
    private readonly PreviewWorkspace _model;
    private readonly PreviewStorage _storage;
    private readonly Dictionary<Tab, PreviewTabView> _live = [];
    private readonly Grid _root = new();
    private readonly Grid _pages = new();
    private readonly StackPanel _tabs = new() { Orientation = Orientation.Horizontal, Spacing = 4 };
    private readonly StackPanel _recent = new() { Spacing = 2 };
    private readonly TextBox _address = new() { PlaceholderText = "Enter a web address", FontSize = 13, MinWidth = 60 };
    private readonly TextBlock _notice = W.Text("", 12, W.Secondary, wrap: true);
    private readonly Button _back, _forward, _reload, _pop;
    private readonly Button _share = new() { Padding = new Thickness(8, 4, 8, 4), FontSize = 12 };
    private readonly Button _more = W.BarButton("\uE712", "Browser options", "preview.options");
    private readonly MenuFlyout _options = new();
    private readonly FrameworkElement _start;
    private PreviewTabWindow? _window;
    private bool _docked, _closed;
    private string? _tabFingerprint;
    private Tab? Active => _model.Active;
    private PreviewTabView? Current => Active is { } tab ? _live.GetValueOrDefault(tab) : null;
    private bool Attached => !_closed && !AppShutdown.Stopping && _client == AppState.Client && ChatPage.Current == _ctx.Page;
    private bool Visible => Attached && _root.IsLoaded && _root.XamlRoot?.IsHostVisible == true && (_window != null ||
        (_docked && _inspector.CurrentTab == ChatInspector.Tab.Browser && _ctx.IsInspectorShown()));
    private bool LocalGateway => LinkTargets.IsLoopback(_client.Session.Address.Base.Host);

    internal static void Attach(ChatContext ctx)
    {
        if (AppState.Client is { } client && ChatInspector.FromView(ctx.Inspector.Content) is { } inspector)
            _ = new PreviewPanel(ctx, inspector, client);
    }

    private PreviewPanel(ChatContext ctx, ChatInspector inspector, HermesClient client)
    {
        _ctx = ctx;
        _inspector = inspector;
        _client = client;
        _ui = ctx.Page.DispatcherQueue;
        _storage = new(client.AccountId, ctx.Session.Profile);
        _model = new(ctx.Session.StoredId, _storage.Read());
        _root.Background = W.Res<Brush>("HQPageBrush");
        AutomationProperties.SetAutomationId(_root, "preview.panel");
        _start = W.State("rectangle.on.rectangle", "New Tab",
            "Open a website or a development server on this PC. Share a tab when you want Hermes to read and control it.",
            ("Enter Address", FocusAddress), id: "preview.start");
        _pages.Children.Add(_start);
        var scroll = new ScrollViewer
        {
            Content = _tabs, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            HorizontalScrollMode = ScrollMode.Enabled, VerticalScrollMode = ScrollMode.Disabled,
        };
        var add = Button("\uE710", "New Tab (Ctrl+T)", "new", () => Open(null));
        _pop = Button("\uE8A7", "Pop Out Browser", "pop", PopOut);
        Row(0, scroll, add, _pop);

        _back = Button("\uE72B", "Back", "back", () => { if (Current?.Web.CanGoBack == true) Current.Web.GoBack(); });
        _forward = Button("\uE72A", "Forward", "forward", () => { if (Current?.Web.CanGoForward == true) Current.Web.GoForward(); });
        _reload = Button("\uE72C", "Reload", "reload", Reload);
        AutomationProperties.SetName(_address, "Web address");
        AutomationProperties.SetAutomationId(_address, "preview.address");
        _address.KeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Enter) return;
            e.Handled = true;
            if (PreviewTarget.Parse(_address.Text, allowLoopback: true) is not PreviewTarget.Page page)
            {
                Tell("Enter an HTTP or HTTPS address without a username or password.");
                return;
            }
            if (Active is not { } tab) return;
            tab.Url = page.Url;
            tab.Title = "";
            tab.Shared = false;
            Tell("");
            Navigate(tab);
            _storage.Write(_model);
            _address.SelectAll();
        };
        _share.Click += (_, _) =>
        {
            if (Active is not { } tab) return;
            tab.Shared = !tab.Shared;
            Tell(tab.Shared ? "Hermes can read and control this tab. Select Shared to stop." : "Hermes no longer has access to this tab.");
            Sync();
        };
        _more.Flyout = _options;
        _options.Opening += (_, _) => FillOptions();
        Row(3, _back, _forward, _reload, _address, _share, _more);
        _notice.Margin = new Thickness(10, 3, 10, 6);
        _notice.Visibility = Visibility.Collapsed;
        AddRow(_notice, GridLength.Auto);
        AddRow(_pages, new GridLength(1, GridUnitType.Star));

        _inspector.ConfigureBrowser(() => Open(null));
        if (ctx.Page is ChatPage chat) chat.PreviewLink = PreviewLink;
        var menu = new MenuFlyoutItem { Text = "Browser", Icon = W.Glyph("\uE774") };
        AutomationProperties.SetAutomationId(menu, "chat-menu.preview");
        menu.Click += (_, _) => Reveal();
        ctx.MoreMenu.Items.Add(menu);
        var header = Button("\uE774", "Browser (Ctrl+Alt+B)", "show", Reveal);
        header.IsTabStop = false; // The same action is in Chat Actions and has a keyboard shortcut.
        ctx.HeaderTrailing.Children.Add(header);
        ctx.Shelf.Children.Add(_recent);
        ShowSuggestions();
        ctx.Page.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        _root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        var shortcut = new KeyboardAccelerator { Key = VirtualKey.B, Modifiers = VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu };
        shortcut.Invoked += (_, e) => { e.Handled = true; Reveal(); };
        ctx.Page.KeyboardAccelerators.Add(shortcut);
        Shortcut(VirtualKey.T, () => Open(null));
        Shortcut(VirtualKey.L, FocusAddress);
        Shortcut(VirtualKey.R, Reload);
        Shortcut(VirtualKey.W, () => { if (Active != null) Close(Active); });

        ctx.Session.EventApplied += OnEvent;
        ctx.Session.StoredIdResolved += OnResolved;
        client.Questions.PreviewHandler = AnswerAsync;
        AppState.ClientChanged += ClientChanged;
        ctx.Closed += () =>
        {
            ctx.Page.KeyboardAccelerators.Remove(shortcut);
            ctx.HeaderTrailing.Children.Remove(header);
            ctx.MoreMenu.Items.Remove(menu);
            ctx.Shelf.Children.Remove(_recent);
            Dispose();
        };
    }

    private void ClientChanged(HermesClient? client)
    {
        if (_client != client) Dispose();
    }

    private void Dispose()
    {
        if (_closed) return;
        _closed = true;
        AppState.ClientChanged -= ClientChanged;
        _ctx.Session.EventApplied -= OnEvent;
        _ctx.Session.StoredIdResolved -= OnResolved;
        if (_ctx.Page is ChatPage chat && chat.PreviewLink == PreviewLink) chat.PreviewLink = null;
        if (_client.Questions.PreviewHandler == AnswerAsync) _client.Questions.PreviewHandler = null;
        _window?.Close();
        foreach (var view in _live.Values) view.Dispose();
        _live.Clear();
    }

    private static Button Button(string icon, string title, string id, Action action)
    {
        var button = W.BarButton(icon, title, "preview." + id);
        button.MinWidth = 28;
        button.Padding = new Thickness(6, 4, 6, 4);
        button.Click += (_, _) => action();
        return button;
    }

    private void Shortcut(VirtualKey key, Action action)
    {
        var binding = new KeyboardAccelerator { Key = key, Modifiers = VirtualKeyModifiers.Control, ScopeOwner = _root };
        binding.Invoked += (_, e) => { if (Visible) { e.Handled = true; action(); } };
        _root.KeyboardAccelerators.Add(binding);
    }

    private void Row(int flexible, params FrameworkElement[] elements)
    {
        var row = new Grid { ColumnSpacing = 3, Padding = new Thickness(6, 4, 6, 4) };
        for (var i = 0; i < elements.Length; i++)
        {
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = i == flexible ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
            Grid.SetColumn(elements[i], i);
            row.Children.Add(elements[i]);
        }
        AddRow(row, GridLength.Auto);
    }
    private void AddRow(FrameworkElement child, GridLength height)
    {
        Grid.SetRow(child, _root.RowDefinitions.Count);
        _root.RowDefinitions.Add(new RowDefinition { Height = height });
        _root.Children.Add(child);
    }

    private void FocusAddress()
    {
        _address.Focus(FocusState.Programmatic);
        _address.SelectAll();
    }

    private void Tell(string text)
    {
        _notice.Text = text;
        _notice.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void FillOptions()
    {
        _options.Items.Clear();
        if (Active is not { } tab) return;
        void Item(string text, Action action, bool enabled = true)
        {
            var item = new MenuFlyoutItem { Text = text, IsEnabled = enabled };
            item.Click += (_, _) => { if (Active == tab && Attached) action(); };
            _options.Items.Add(item);
        }
        if (_model.Tabs.Skip(1).Any())
        {
            var jump = new MenuFlyoutSubItem { Text = "Switch Tab" };
            foreach (var other in _model.Tabs)
            {
                var entry = new MenuFlyoutItem { Text = TabTitle(other), IsEnabled = other != tab };
                ToolTipService.SetToolTip(entry, other.Url?.AbsoluteUri ?? "New Tab");
                entry.Click += (_, _) => { if (Attached && _model.Tabs.Contains(other)) Select(other); };
                jump.Items.Add(entry);
            }
            _options.Items.Add(jump);
        }
        if (tab.Url is not { } url) return;
        Item(tab.Pinned ? "Unpin from Other Chats" : "Pin Across This Bot’s Chats", () =>
        {
            _model.TogglePin(tab);
            _storage.Write(_model);
            Sync();
        });
        Item("Ask Hermes About This Page", () =>
        {
            tab.Shared = true;
            Tell("Hermes can read and control this tab. Select Shared to stop.");
            Sync();
            Draft($"Look at {url.AbsoluteUri} in this chat’s preview. ");
        });
        Item("Attach Screenshot", () => _ = CaptureAsync(false), Current?.Ready == true);
        Item("Mark Up Screenshot…", () => _ = CaptureAsync(true), Current?.Ready == true);
        Item("Copy Link", () => SafeClipboard.TrySetText(url.AbsoluteUri));
        Item("Open in Default Browser", () => _ = SafeLauncher.TryOpenHttpAsync(url), Hermes.Core.Net.SafeUriPolicy.TryExternalHttp(url, out _));
    }

    private void Draft(string text)
    {
        var box = _ctx.Composer;
        box.Text = (box.Text.Length > 0 ? box.Text + "\n" : "") + text;
        box.SelectionStart = box.Text.Length;
        box.Focus(FocusState.Programmatic);
    }

    private async Task CaptureAsync(bool annotate)
    {
        if (!Visible || Current is not { Ready: true } page || _root.XamlRoot is not { } root
            || ChatAttachments.Current is not { } chat || MediaContext.Current?.Session != _ctx.Session) return;
        var path = Path.Combine(Path.GetTempPath(), "HQPreview-" + Guid.NewGuid().ToString("N") + ".png");
        string? flattened = null;
        try
        {
            var bytes = await TileWeb.CapturePngAsync(page.Web);
            if (bytes == null) { Tell("Couldn’t capture this page."); return; }
            if (!Attached || Current != page) return;
            await File.WriteAllBytesAsync(path, bytes);
            if (!Attached) return;
            if (annotate)
            {
                var result = await ImageMarkupDialog.ShowAsync(root, path, "Preview.png", _window ?? (Window?)App.Window);
                if (result == null) return;
                flattened = result.FlattenedPath;
                if (!Attached) return;
                if (result.Prompt.Length > 0) Draft(result.Prompt);
            }
            if (Attached && ChatAttachments.Current == chat)
                await chat.AddPickedFilesAsync([new PickedItem(flattened ?? path, "Preview.png", PickSource.Photo)]);
        }
        catch (Exception e)
        {
            AppLog.Note("preview", $"capture failed ({e.GetType().Name})");
            if (Attached) Tell("Couldn’t attach the screenshot.");
        }
        finally
        {
            try { File.Delete(path); if (flattened != null) File.Delete(flattened); }
            catch (Exception e) { AppLog.Note("preview", $"cleanup failed ({e.GetType().Name})"); }
        }
    }

    private void Reveal()
    {
        if (!Attached) return;
        if (Active == null) { Open(null); return; }
        if (_window != null) _window.Activate();
        else
        {
            if (!_docked)
            {
                _docked = true;
                _inspector.SetBrowser(_root);
            }
            else _inspector.Show(ChatInspector.Tab.Browser);
            _ctx.ShowInspector(true);
        }
        ShowActive();
    }

    private void PopOut()
    {
        if (_window != null) { _window.Close(); return; }
        _inspector.SetBrowser(null);
        _docked = false;
        _window = new PreviewTabWindow(_root, () =>
        {
            _window = null;
            ToolTipService.SetToolTip(_pop, "Pop Out Browser");
            AutomationProperties.SetName(_pop, "Pop Out Browser");
            if (Attached && Active != null) Reveal();
        });
        ToolTipService.SetToolTip(_pop, "Dock Beside Chat");
        AutomationProperties.SetName(_pop, "Dock Beside Chat");
        _window.Activate();
    }

    private void Open(Uri? url, bool fromAgent = false, string? label = null)
    {
        if (!Attached) return;
        var tab = _model.Open(url, fromAgent);
        if (tab == null)
        {
            Reveal();
            Tell($"Close a tab first. This workspace holds {PreviewWorkspace.Limit} browser tabs.");
            return;
        }
        if (!string.IsNullOrEmpty(label)) tab.Title = label;
        Tell("");
        var existing = _live.ContainsKey(tab);
        Reveal();
        if (existing && fromAgent) Reload();
        if (url == null) _ui.TryEnqueue(() => { if (Visible && Active == tab) FocusAddress(); });
    }

    private void Select(Tab tab)
    {
        _model.Select(tab);
        Tell("");
        ShowActive();
    }

    private void ShowActive()
    {
        if (Active is not { } tab) return;
        foreach (var (other, page) in _live) page.Web.Visibility = tab == other ? Visibility.Visible : Visibility.Collapsed;
        if (tab.Url != null && !_live.ContainsKey(tab)) Navigate(tab);
        _address.Text = tab.Url?.AbsoluteUri ?? "";
        if (Current is { Error.Length: > 0 } active) Tell(active.Error);
        _storage.Write(_model);
        Sync();
    }

    private void Reload()
    {
        if (Active is not { Url: not null } tab) return;
        Tell("");
        if (Current is { Ready: true } view && view.Error.Length == 0) view.Web.Reload();
        else Navigate(tab);
    }

    private void Navigate(Tab tab)
    {
        if (tab.Url == null) return;
        if (!_live.TryGetValue(tab, out var page))
        {
            page = new PreviewTabView(tab, () =>
            {
                if (!Attached || !_live.TryGetValue(tab, out var changed)) return;
                if (tab == Active && changed.Error.Length > 0) Tell(changed.Error);
                if (tab == Active && _address.FocusState == FocusState.Unfocused) _address.Text = tab.Url?.AbsoluteUri ?? "";
                Sync();
            }, () => { if (Attached) _storage.Write(_model); }, url => Open(url));
            _live[tab] = page;
            _pages.Children.Add(page.Web);
        }
        _ = page.NavigateAsync(tab.Url);
        Sync();
    }

    private void Close(Tab tab)
    {
        _model.Close(tab);
        if (_live.Remove(tab, out var view))
        {
            _pages.Children.Remove(view.Web);
            view.Dispose();
        }
        if (Active != null) { ShowActive(); return; }
        _window?.Close();
        if (_docked) _inspector.SetBrowser(null);
        _docked = false;
        _storage.Write(_model);
    }

    private static string TabTitle(Tab tab) => tab.Title.Length > 0 ? tab.Title : tab.Url == null ? "New Tab" : PreviewTabRules.Site(tab.Url);

    private void Sync()
    {
        var active = Active;
        _start.Visibility = active?.Url == null ? Visibility.Visible : Visibility.Collapsed;
        _more.IsEnabled = active?.Url != null || _model.Tabs.Skip(1).Any();
        _reload.IsEnabled = _share.IsEnabled = active?.Url != null;
        _share.Content = active?.Shared == true ? "Shared" : "Share";
        ToolTipService.SetToolTip(_share, active?.Shared == true ? "Stop sharing this tab with Hermes" : "Let Hermes read and control this tab");
        _back.IsEnabled = Current?.Web.CoreWebView2?.CanGoBack == true;
        _forward.IsEnabled = Current?.Web.CoreWebView2?.CanGoForward == true;
        var signature = string.Join(";", _model.Tabs.Select(t => $"{t.Id}:{active == t}:{t.Pinned}:{t.Title}:{t.Url?.AbsoluteUri}"));
        if (_tabFingerprint == signature) return;
        _tabFingerprint = signature;
        _tabs.Children.Clear();
        foreach (var tab in _model.Tabs)
        {
            var title = TabTitle(tab);
            var label = W.Text(title, 12, tab == active ? W.Accent : W.Secondary, bold: tab == active);
            label.MaxWidth = 150;
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            row.Children.Add(W.Glyph(tab.Pinned ? "\uE718" : "\uE774", 12, tab == active ? W.Accent : W.Secondary));
            row.Children.Add(label);
            var select = new Button { Content = row, Padding = new Thickness(7, 3, 7, 3) };
            AutomationProperties.SetName(select, (tab.Pinned ? "Pinned " : "") + title);
            ToolTipService.SetToolTip(select, tab.Url?.AbsoluteUri ?? "New Tab");
            select.Click += (_, _) => Select(tab);
            _tabs.Children.Add(select);
            _tabs.Children.Add(Button("\uE711", "Close " + title, "close", () => Close(tab)));
            if (tab == active) select.Loaded += (_, _) => select.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false });
        }
    }

    private void OnResolved(string from, string to) => _ui.TryEnqueue(() =>
    {
        if (!Attached) return;
        _model.Adopt(to);
        _storage.Write(_model);
    });

    private void OnEvent(RpcEvent e)
    {
        if (e.Replayed || e.Type is not ("preview.open" or "preview.close" or "tool.complete")) return;
        var value = e.Payload.Text("url");
        if (e.Type == "tool.complete")
        {
            if (e.Payload.Text("error") is not (null or "false") || e.Payload.Bool("success") == false) return;
            var result = e.Payload.Get("result");
            if (result.Bool("success") == false) return;
            var text = e.Payload.Text("result_text") ?? J.AsString(result) ?? result?.ToJsonString() ?? e.Payload.Text("summary");
            var urls = PreviewWorkspace.DevelopmentUrls(text).TakeLast(4).ToArray();
            if (urls.Length > 0) _ui.TryEnqueue(() =>
            {
                if (!Attached || _ctx.Session.RuntimeId != e.SessionId) return;
                foreach (var url in urls) _model.Suggest(url);
                ShowSuggestions();
                _storage.Write(_model);
            });
            return;
        }
        _ui.TryEnqueue(() =>
        {
            if (!Attached || e.SessionId.Length == 0 || e.SessionId != _ctx.Session.RuntimeId) return;
            if (e.Type == "preview.close")
            {
                if (value == null)
                {
                    if (Active?.Shared != true) return;
                    if (_window != null) _window.Close();
                    if (_docked && _inspector.CurrentTab == ChatInspector.Tab.Browser) _ctx.ShowInspector(false);
                }
                else if (_model.Tabs.FirstOrDefault(t => t.Shared && t.Url != null && PreviewTabRules.Matches(t.Url, value)) is { } tab)
                    Close(tab);
                return;
            }
            if (value == null) return;
            _model.Suggest(value);
            ShowSuggestions();
            ShowTarget(value, fromAgent: true, e.Payload.Text("label"));
        });
    }

    private void PreviewLink(Uri url) => ShowTarget(url.AbsoluteUri, fromAgent: false);

    private void ShowTarget(string value, bool fromAgent, string? label = null)
    {
        if (!Attached) return;
        switch (PreviewTarget.Parse(value, allowLoopback: LocalGateway))
        {
            case PreviewTarget.Page page:
                Open(page.Url, fromAgent, label);
                break;
            case PreviewTarget.File file:
                // Never auto-launch a file from a gateway event. Offer the existing file viewer after a click.
                var item = new Button { Content = "Preview " + Path.GetFileName(file.Path) };
                item.Click += (_, _) =>
                {
                    if (!Attached || MediaContext.Current?.Session != _ctx.Session) return;
                    _ = AttachmentRenderers.FileRow.OpenGatewayFileAsync(
                        new MessageAttachment(AttachmentKind.File, new AttachmentSource.Gateway(file.Path), Path.GetFileName(file.Path)),
                        _ctx.Page.XamlRoot, null);
                };
                _recent.Children.Add(item);
                break;
            case PreviewTarget.Unreachable:
                Reveal();
                Tell(PreviewTarget.Parse(value, allowLoopback: true) is PreviewTarget.Page
                    ? "This server is on the gateway computer. Use Watch Browser there, or enter an address this PC can reach."
                    : "This address can’t be opened in the browser.");
                break;
        }
    }

    private void ShowSuggestions()
    {
        _recent.Children.Clear();
        foreach (var address in _model.Recent)
        {
            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var title = W.Text(address, 12, W.Accent);
            var open = new Button
            {
                Content = title, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
                Style = W.Res<Style>("QuietButtonStyle"), Padding = new Thickness(8, 2, 8, 2),
            };
            ToolTipService.SetToolTip(open, address);
            AutomationProperties.SetName(open, "Preview " + address);
            open.Click += (_, _) => ShowTarget(address, fromAgent: false);
            row.Children.Add(open);
            var dismiss = Button("\uE711", "Dismiss preview link", "dismiss", () =>
            {
                _model.Dismiss(address);
                ShowSuggestions();
                _storage.Write(_model);
            });
            Grid.SetColumn(dismiss, 1);
            row.Children.Add(dismiss);
            _recent.Children.Add(row);
        }
    }

    private Task<string?> AnswerAsync(ServerRequest request)
    {
        var completion = new TaskCompletionSource<string?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var expires = Environment.TickCount64 + 9000;
        if (!_ui.TryEnqueue(async () =>
        {
            bool Here() => Visible && Environment.TickCount64 < expires &&
                (request.SessionId == _ctx.Session.RuntimeId || request.SessionId == _ctx.Session.StoredId);
            try
            {
                if (Here() && Active?.Shared == true && Current is { } page)
                {
                    var result = await page.AnswerAsync(request.Method == "preview.read", request.Params);
                    if (Here() && page == Current && Active?.Shared == true) completion.TrySetResult(result);
                }
            }
            catch (Exception e) { AppLog.Note("preview", $"request failed ({e.GetType().Name})"); }
            finally { completion.TrySetResult(null); }
        })) completion.TrySetResult(null);
        return completion.Task;
    }
}
