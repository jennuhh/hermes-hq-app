using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core;
using Hermes.Core.Browser;
using Hermes.Core.Net;
using Hermes.Core.Transcripts;
using HermesHQ.Features.Settings;
using HermesHQ.Services;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.Graphics;

namespace HermesHQ.Features.Browser;

/// The popped-out panel still belongs to a chat. It is closed when that chat leaves the screen.
internal sealed class PreviewTabWindow : Window
{
    public static PreviewTabWindow? Showing { get; private set; }
    public static void CloseOpen() => Showing?.Close();

    public PreviewTabWindow(FrameworkElement content, Action redock)
    {
        Showing = this;
        Title = "Browser";
        Content = content;
        void Theme()
        {
            if (App.Window?.Content is FrameworkElement main) content.RequestedTheme = main.RequestedTheme;
        }
        Theme();
        ThemeService.Changed += Theme;
        try
        {
            var scale = App.Window?.Content?.XamlRoot?.RasterizationScale ?? 1;
            AppWindow.Resize(new SizeInt32((int)(1020 * scale), (int)(740 * scale)));
            if (AppWindow.Presenter is OverlappedPresenter p)
            {
                p.PreferredMinimumWidth = (int)(480 * scale);
                p.PreferredMinimumHeight = (int)(360 * scale);
            }
        }
        catch (Exception e) { AppLog.Note("preview", $"sizing failed ({e.GetType().Name})"); }
        Closed += (_, _) =>
        {
            ThemeService.Changed -= Theme;
            if (Showing == this) Showing = null;
            Content = null;
            redock();
        };
    }
}

/// One WebView per live tab. Only the selected page is exposed to desktop_preview and drive_preview.
/// Stale completions are ignored when a tab navigates again, loses focus or is disposed.
internal sealed class PreviewTabView(PreviewWorkspace.Tab tab, Action changed,
    Action addressChanged, Action<Uri> newTab) : IDisposable
{
    internal WebView2 Web { get; } = new();
    private Task? _initializing;
    private bool _closed, _loading;
    private int _version;
    private Uri? _localOrigin;
    private bool Alive => !_closed && !AppShutdown.Stopping;
    public bool Ready => Alive && !_loading && Web.CoreWebView2 != null;
    public string Error { get; private set; } = "";

    private async Task InitializeAsync()
    {
        var env = await WebViewEnv.GetAsync();
        if (!Alive) return;
        // An agent opening the same URL in a new tab must not inherit a private tab's sign-in.
        var options = WebViewEnv.CreateSurfaceOptions(env, WebViewEnv.PreviewProfile + "-" + tab.Id.ToString("N"), inPrivate: true);
        await Web.EnsureCoreWebView2Async(env, options);
        if (!Alive || Web.CoreWebView2 is not { } core) return;

        core.Settings.AreDevToolsEnabled = false;
        core.Settings.AreHostObjectsAllowed = false;
        core.Settings.IsWebMessageEnabled = false;
        core.Settings.AreDefaultContextMenusEnabled = false;
        core.Settings.AreBrowserAcceleratorKeysEnabled = false;
        core.Settings.IsStatusBarEnabled = false;
        core.Settings.AreDefaultScriptDialogsEnabled = false;
        core.Settings.IsPasswordAutosaveEnabled = false;
        core.Settings.IsGeneralAutofillEnabled = false;
        core.PermissionRequested += (_, a) => a.State = CoreWebView2PermissionState.Deny;
        core.DownloadStarting += (_, a) => a.Cancel = true;
        core.NavigationStarting += (_, args) =>
        {
            if (!Alive || (!WebViewSecurityPolicy.IsAllowedPreviewNavigation(args.Uri)
                && !PreviewWorkspace.MatchesLocalOrigin(_localOrigin, args.Uri)))
            {
                args.Cancel = true;
                return;
            }
            _loading = true;
        };
        core.FrameNavigationStarting += (_, args) =>
        {
            if (!WebViewSecurityPolicy.IsAllowedPreviewSubframe(args.Uri)
                && !PreviewWorkspace.MatchesLocalOrigin(_localOrigin, args.Uri)) args.Cancel = true;
        };
        core.NewWindowRequested += (_, args) =>
        {
            args.Handled = true;
            if (!Alive || !args.IsUserInitiated) return;
            if (WebViewSecurityPolicy.IsAllowedPreviewNavigation(args.Uri)
                || PreviewWorkspace.MatchesLocalOrigin(_localOrigin, args.Uri))
            {
                var url = new Uri(args.Uri);
                Web.DispatcherQueue.TryEnqueue(() => { if (Alive) newTab(url); });
            }
        };
        core.SourceChanged += (_, _) =>
        {
            if (!Alive || PreviewTarget.Parse(core.Source, allowLoopback: true) is not PreviewTarget.Page p) return;
            if (!LinkTargets.IsLoopback(p.Url.Host)) _localOrigin = null;
            if (tab.Url?.AbsoluteUri == p.Url.AbsoluteUri) return;
            tab.Url = p.Url;
            addressChanged();
            changed();
        };
        core.DocumentTitleChanged += (_, _) =>
        {
            if (!Alive) return;
            tab.Title = core.DocumentTitle;
            changed();
        };
        core.HistoryChanged += (_, _) => { if (Alive) changed(); };
        core.NavigationCompleted += (_, e) =>
        {
            if (!Alive || e.WebErrorStatus == CoreWebView2WebErrorStatus.OperationCanceled) return;
            _loading = false;
            Error = e.IsSuccess ? "" : "Couldn’t open the page. Check the address or restart its server, then reload.";
            changed();
        };
    }

    public async Task NavigateAsync(Uri url)
    {
        if (!Alive || PreviewTarget.Parse(url.AbsoluteUri, allowLoopback: true) is not PreviewTarget.Page) return;
        var version = ++_version;
        try
        {
            _loading = true;
            Error = "";
            if (_initializing == null || _initializing.IsFaulted) _initializing = InitializeAsync();
            await _initializing;
            if (!Alive || version != _version || Web.CoreWebView2 is not { } core) return;
            _localOrigin = LinkTargets.IsLoopback(url.Host) ? url : null;
            core.Navigate(url.AbsoluteUri);
        }
        catch (Exception e)
        {
            if (!Alive || version != _version) return;
            _loading = false;
            Error = "Couldn’t start the browser. Check Microsoft Edge WebView2 and try again.";
            AppLog.Note("preview", $"navigation failed ({e.GetType().Name})");
            changed();
        }
    }

    public async Task<string?> AnswerAsync(bool read, JsonObject parameters)
    {
        if (!Ready || !tab.Shared || tab.Url == null || Error.Length > 0) return null;
        var url = tab.Url.AbsoluteUri;
        if (!read)
        {
            var action = parameters.Str("action") ?? "";
            if (action is "back" or "forward" or "reload")
            {
                if (action == "reload") Web.Reload();
                else if (action == "back" && Web.CanGoBack) Web.GoBack();
                else if (action == "forward" && Web.CanGoForward) Web.GoForward();
                else return """{"success":false,"error":"No history in that direction."}""";
                return """{"success":true}""";
            }
            var script = PreviewActions.Script(parameters, url);
            if (script == null) return """{"success":false,"error":"This preview action is unavailable."}""";
            var result = await Web.ExecuteScriptAsync(script);
            return result.Length <= 128000 && result != "null" ? result : null;
        }

        var raw = await Web.ExecuteScriptAsync(
            "({url: location.href, title: document.title, text: document.body?.innerText || ''})");
        if (!Ready || !tab.Shared || tab.Url?.AbsoluteUri != url || raw == "null") return null;
        using var doc = JsonDocument.Parse(raw);
        var root = doc.RootElement;
        return PreviewTabRules.Answer(new PreviewPage(root.GetProperty("url").GetString() ?? "",
            root.GetProperty("title").GetString() ?? "", root.GetProperty("text").GetString() ?? ""),
            (int?)parameters.Int("start"), (int?)parameters.Int("count"));
    }

    public void Dispose()
    {
        if (_closed) return;
        _closed = true;
        try { Web.Close(); }
        catch (Exception e) { AppLog.Note("preview", $"close failed ({e.GetType().Name})"); }
    }
}
