using System.Globalization;
using System.Runtime.InteropServices;
using Hermes.Core.Settings;
using Hermes.Core.Shell;
using HermesHQ.Features.Settings;
using HermesHQ.Features.Transcript;
using HermesHQ.Pages;
using HermesHQ.Services;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.System;

namespace HermesHQ.Shell;

/// Standalone tear-off window hosting any registered sidebar `Place` (Jobs, Favorites, Tasks, Briefs, etc.).
public sealed class PlaceWindow : Window
{
    private const double TitleBarHeight = 38;
    private const string FrameKeyPrefix = "hq.placeWindow.frame.";

    private static readonly Dictionary<string, PlaceWindow> OpenWindows = new(StringComparer.Ordinal);
    private static Microsoft.UI.Dispatching.DispatcherQueue? _ui;
    private static bool _clientHooked;

    private readonly Place _place;
    private readonly Grid _root = new();
    private readonly Border _canvas = new();
    private readonly Frame _frame = new();
    private readonly Button _dockBtn;
    private readonly Button _pinBtn;
    private readonly FontIcon _pinIcon;
    private bool _keeps;
    private bool _pinned;

    public static event Action<string>? DockToTopBarRequested;
    public static event Action<string?>? DragStateChanged;

    public static string? ActiveDragPlaceId { get; private set; }
    public static string? ActiveDragTabId { get; private set; }

    public static void BeginDrag(string placeId, string? tabId = null)
    {
        ActiveDragPlaceId = placeId;
        ActiveDragTabId = tabId;
        DragStateChanged?.Invoke(placeId);
    }

    public static void EndDrag()
    {
        if (ActiveDragPlaceId == null && ActiveDragTabId == null) return;
        ActiveDragPlaceId = null;
        ActiveDragTabId = null;
        DragStateChanged?.Invoke(null);
    }

    public static bool Open(string placeId, PointInt32? dropAt = null, object? argument = null)
    {
        if (AppShutdown.Stopping || AppState.Client == null || string.IsNullOrWhiteSpace(placeId))
            return false;

        if (string.Equals(placeId, "settings", StringComparison.Ordinal))
        {
            SettingsWindows.Show(argument as string);
            return true;
        }

        var place = Places.All.FirstOrDefault(p => string.Equals(p.Id, placeId, StringComparison.Ordinal));
        if (place == null) return false;

        _ui ??= App.Window?.DispatcherQueue ?? Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        EnsureClientHook();

        if (OpenWindows.TryGetValue(place.Id, out var existing))
        {
            if (dropAt is { } pt)
                existing.MoveNearDrop(pt);
            existing.AppWindow.Show(true);
            existing.Activate();
            return true;
        }

        var cascade = OpenWindows.Count;
        var win = new PlaceWindow(place, dropAt, argument, cascade);
        OpenWindows[place.Id] = win;
        win.Activate();
        AppLog.Note("shell", $"place window opened: {place.Id}");
        return true;
    }

    public static int CloseAllForQuit()
    {
        var open = OpenWindows.ToList();
        var closed = 0;
        foreach (var (id, win) in open)
        {
            if (win.DispatcherQueue is { HasThreadAccess: false } dq)
            {
                dq.TryEnqueue(() =>
                {
                    OpenWindows.Remove(id);
                    try { win.Close(); }
                    catch (Exception) { }
                });
                continue;
            }
            OpenWindows.Remove(id);
            try
            {
                win.Close();
                closed++;
            }
            catch (Exception) { }
        }
        return closed;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT
    {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out POINT lpPoint);

    public static PointInt32? GetCursorScreenPosition() =>
        GetCursorPos(out var pt) ? new PointInt32(pt.X, pt.Y) : null;

    private static void EnsureClientHook()
    {
        if (_clientHooked) return;
        _clientHooked = true;
        PlaceWindows.CloseAll = CloseAllForQuit;
        AppState.ClientChanged += client =>
        {
            if (client != null || AppShutdown.Stopping) return;
            var ui = _ui ?? App.Window?.DispatcherQueue;
            if (ui == null || ui.HasThreadAccess)
                CloseAllForQuit();
            else
                ui.TryEnqueue(() => { if (!AppShutdown.Stopping) CloseAllForQuit(); });
        };
    }

    private PlaceWindow(Place place, PointInt32? dropAt, object? argument, int cascadeIndex)
    {
        _place = place;
        Title = $"{place.Title} — Hermes HQ";
        ExtendsContentIntoTitleBar = true;

        _root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(TitleBarHeight) });
        _root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Top bar: drag strip on left, Dock + Pin actions right beside system caption buttons
        var topBar = new Grid();
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var dragStrip = new Grid
        {
            Background = new SolidColorBrush(Colors.Transparent),
            Padding = new Thickness(14, 0, 8, 0),
        };
        var titleRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
        };
        titleRow.Children.Add(new FontIcon { Glyph = place.Glyph, FontSize = 13 });
        titleRow.Children.Add(new TextBlock
        {
            Text = place.Title,
            FontSize = 13,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        dragStrip.Children.Add(titleRow);
        Grid.SetColumn(dragStrip, 0);
        topBar.Children.Add(dragStrip);

        _dockBtn = new Button
        {
            Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
            Width = 30,
            Height = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(7),
            Content = new FontIcon { Glyph = "\uE8A9", FontSize = 13 },
        };
        ToolTipService.SetToolTip(_dockBtn, "Dock into Top Bar");
        AutomationProperties.SetName(_dockBtn, "Dock into Top Bar");
        _dockBtn.Click += (_, _) =>
        {
            DockToTopBarRequested?.Invoke(_place.Id);
            Close();
        };

        _pinIcon = new FontIcon { Glyph = "\uE718", FontSize = 13 };
        _pinBtn = new Button
        {
            Style = ThemeBrushes.Res<Style>("QuietButtonStyle"),
            Width = 30,
            Height = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(7),
            Content = _pinIcon,
        };
        ToolTipService.SetToolTip(_pinBtn, "Pin Window on Top");
        AutomationProperties.SetName(_pinBtn, "Pin Window on Top");
        _pinBtn.Click += (_, _) => ToggleAlwaysOnTop();

        var actions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 144, 0),
        };
        actions.Children.Add(_dockBtn);
        actions.Children.Add(_pinBtn);
        Grid.SetColumn(actions, 1);
        topBar.Children.Add(actions);

        Grid.SetRow(topBar, 0);
        _root.Children.Add(topBar);

        _canvas.Child = _frame;
        Grid.SetRow(_canvas, 1);
        _root.Children.Add(_canvas);

        AutomationProperties.SetAutomationId(_root, $"place.window.{place.Id}");
        Content = _root;
        SetTitleBar(dragStrip);

        AddShortcuts();
        PlaceBounds(dropAt, cascadeIndex);
        ApplyThemeAndSurface();
        ThemeService.Changed += OnThemeChanged;
        WindowTransparency.Changed += OnThemeChanged;
        BackdropPrefs.Changed += OnThemeChanged;

        try
        {
            _frame.Navigate(place.Page, new PlaceArgs(place, argument));
        }
        catch (Exception ex)
        {
            AppLog.Note("shell", $"place window couldn't open {place.Id}: {ex.Message}");
            _frame.Navigate(typeof(PlaceholderPage), new PlaceArgs(place, ex));
        }

        AppWindow.Changed += (_, e) =>
        {
            if (e.DidPositionChange || e.DidSizeChange) SaveBounds();
        };

        Closed += (_, _) =>
        {
            ThemeService.Changed -= OnThemeChanged;
            WindowTransparency.Changed -= OnThemeChanged;
            BackdropPrefs.Changed -= OnThemeChanged;
            TeardownContent();
            OpenWindows.Remove(_place.Id);
        };
    }

    private void ToggleAlwaysOnTop()
    {
        if (AppWindow.Presenter is not OverlappedPresenter p) return;
        _pinned = !p.IsAlwaysOnTop;
        p.IsAlwaysOnTop = _pinned;
        _pinIcon.Foreground = ThemeBrushes.Get(_pinned ? "AccentTextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush");
        ToolTipService.SetToolTip(_pinBtn, _pinned ? "Unpin Window from Top" : "Pin Window on Top");
    }

    private void OnThemeChanged()
    {
        if (AppShutdown.Stopping) return;
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (!AppShutdown.Stopping) ApplyThemeAndSurface();
        });
    }

    private void ApplyThemeAndSurface()
    {
        if (App.Window?.Content is FrameworkElement main) _root.RequestedTheme = main.RequestedTheme;
        if (ThemeService.State.DesktopLook && ThemeService.State.Skin.SansFamily is { } family)
            _frame.FontFamily = new FontFamily(family);
        else
            _frame.ClearValue(Control.FontFamilyProperty);

        GlassShell.ApplyWindowBackdrop(this, _root);
        var appBackdrop = BackdropPainter.CreateBrush(BackdropPlace.App);
        GlassShell.StyleCanvas(_canvas, appBackdrop);
    }

    private void PlaceBounds(PointInt32? dropAt, int cascadeIndex)
    {
        try
        {
            var scale = App.Window?.Content?.XamlRoot?.RasterizationScale ?? 1.0;
            var saved = LoadFrame(_place.Id);
            (int X, int Y, int W, int H)? main = App.Window is { } w
                ? (w.AppWindow.Position.X, w.AppWindow.Position.Y, w.AppWindow.Size.Width, w.AppWindow.Size.Height)
                : null;

            DisplayArea areaOf;
            if (dropAt is { } pt)
                areaOf = DisplayArea.GetFromPoint(pt, DisplayAreaFallback.Nearest);
            else if (saved is { } s)
                areaOf = DisplayArea.GetFromRect(new RectInt32(s.X, s.Y, s.W, s.H), DisplayAreaFallback.Nearest);
            else if (App.Window is { } mw)
                areaOf = DisplayArea.GetFromWindowId(mw.AppWindow.Id, DisplayAreaFallback.Nearest);
            else
                areaOf = DisplayArea.Primary;

            var work = areaOf.WorkArea;
            var defaultW = (int)Math.Round(820 * scale);
            var defaultH = (int)Math.Round(640 * scale);
            var minW = (int)Math.Round(480 * scale);
            var minH = (int)Math.Round(380 * scale);

            var frame = PlaceWindowPlacement.ComputeFrame(
                dropAt?.X,
                dropAt?.Y,
                dropAt != null ? null : saved,
                main,
                (work.X, work.Y, work.Width, work.Height),
                defaultW,
                defaultH,
                minW,
                minH,
                cascadeIndex);

            AppWindow.MoveAndResize(new RectInt32(frame.X, frame.Y, frame.Width, frame.Height));
            if (AppWindow.Presenter is OverlappedPresenter p)
            {
                p.PreferredMinimumWidth = minW;
                p.PreferredMinimumHeight = minH;
            }
        }
        catch (Exception ex)
        {
            AppLog.Note("shell", $"place window placement failed: {ex.GetType().Name}");
        }
        _keeps = true;
    }

    private void MoveNearDrop(PointInt32 dropAt)
    {
        try
        {
            var area = DisplayArea.GetFromPoint(dropAt, DisplayAreaFallback.Nearest).WorkArea;
            var cur = (AppWindow.Position.X, AppWindow.Position.Y, AppWindow.Size.Width, AppWindow.Size.Height);
            var next = PlaceWindowPlacement.ComputeFrame(
                dropAt.X,
                dropAt.Y,
                saved: null,
                mainWin: null,
                workArea: (area.X, area.Y, area.Width, area.Height),
                defaultWidth: Math.Max(480, cur.Width),
                defaultHeight: Math.Max(380, cur.Height));
            AppWindow.Move(new PointInt32(next.X, next.Y));
        }
        catch (Exception) { }
    }

    private void SaveBounds()
    {
        if (!_keeps || AppWindow.Presenter is OverlappedPresenter { State: not OverlappedPresenterState.Restored })
            return;
        var w = AppWindow.Size.Width;
        var h = AppWindow.Size.Height;
        if (w <= 0 || h <= 0) return;
        FilePreferences.Shared.Set(
            FrameKeyPrefix + _place.Id,
            $"{AppWindow.Position.X.ToString(CultureInfo.InvariantCulture)},{AppWindow.Position.Y.ToString(CultureInfo.InvariantCulture)},{w.ToString(CultureInfo.InvariantCulture)},{h.ToString(CultureInfo.InvariantCulture)}");
    }

    private static (int X, int Y, int W, int H)? LoadFrame(string placeId)
    {
        var raw = FilePreferences.Shared.Get(FrameKeyPrefix + placeId);
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var parts = raw.Split(',');
        if (parts.Length != 4) return null;
        if (int.TryParse(parts[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out var x)
            && int.TryParse(parts[1], NumberStyles.Integer, CultureInfo.InvariantCulture, out var y)
            && int.TryParse(parts[2], NumberStyles.Integer, CultureInfo.InvariantCulture, out var w)
            && int.TryParse(parts[3], NumberStyles.Integer, CultureInfo.InvariantCulture, out var h)
            && w > 0 && h > 0)
            return (x, y, w, h);
        return null;
    }

    private void AddShortcuts()
    {
        var close = new KeyboardAccelerator { Key = VirtualKey.W, Modifiers = VirtualKeyModifiers.Control };
        close.Invoked += (_, e) => { e.Handled = true; Close(); };
        _root.KeyboardAccelerators.Add(close);
        _root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    private void TeardownContent()
    {
        try
        {
            try
            {
                if (_frame.Content != null && _frame.Content is not EmptyPane)
                    _frame.Navigate(typeof(EmptyPane));
            }
            catch (Exception) { }

            UiTree.DeactivateProgressRings(_root);
            var views = new List<WebView2>();
            CollectWebViews(_root, views);
            foreach (var v in views)
            {
                try { v.Close(); } catch (Exception) { }
            }

            try { _frame.Content = null; } catch (Exception) { }
        }
        catch (Exception) { }
    }

    private static void CollectWebViews(DependencyObject node, List<WebView2> found)
    {
        if (node is WebView2 wv) { found.Add(wv); return; }
        var count = VisualTreeHelper.GetChildrenCount(node);
        for (var i = 0; i < count; i++) CollectWebViews(VisualTreeHelper.GetChild(node, i), found);
    }
}
