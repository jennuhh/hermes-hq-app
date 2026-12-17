using System.Runtime.InteropServices.WindowsRuntime;
using Hermes.Core.Capture;
using HermesHQ.Services;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.Graphics;
using Windows.System;
using Windows.UI;

namespace HermesHQ.Features.QuickAsk;

/// Fullscreen borderless frozen-frame region screenshot overlay.
/// Click-drag a rectangle to crop and save a PNG; press Esc or right-click to cancel.
internal sealed class RegionCaptureWindow : Window
{
    private static RegionCaptureWindow? _active;

    private readonly DesktopSnapshot _snapshot;
    private readonly TaskCompletionSource<string?> _tcs = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly CrosshairGrid _root = new();
    private readonly Canvas _canvas = new();
    private readonly Rectangle _dimFull;
    private readonly Rectangle _dimTop;
    private readonly Rectangle _dimBottom;
    private readonly Rectangle _dimLeft;
    private readonly Rectangle _dimRight;
    private readonly Border _selectionBox;
    private readonly Border _hintPill;
    private readonly Border _sizePill;
    private readonly TextBlock _sizeLabel;

    private bool _dragging;
    private Point _start;
    private Point _current;
    private bool _completed;

    private sealed class CrosshairGrid : Grid
    {
        public CrosshairGrid()
        {
            ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.Cross);
        }
    }

    public static Task<string?> CaptureRegionAsync()
    {
        if (AppShutdown.Stopping || _active != null)
            return Task.FromResult<string?>(null);

        var snapshot = ScreenRegionCapture.CaptureVirtualDesktop();
        if (snapshot == null)
            return Task.FromResult<string?>(null);

        var win = new RegionCaptureWindow(snapshot);
        _active = win;
        win.Activate();
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(win);
        GlobalHotkey.BringToFront(hwnd);
        return win._tcs.Task;
    }

    public static void CloseForQuit()
    {
        var active = _active;
        _active = null;
        if (active == null) return;
        try
        {
            active.Complete(null);
            active.Close();
        }
        catch { }
    }

    private RegionCaptureWindow(DesktopSnapshot snapshot)
    {
        _snapshot = snapshot;
        Title = "Capture Region — Hermes HQ";
        ExtendsContentIntoTitleBar = true;

        var wb = new WriteableBitmap(snapshot.Width, snapshot.Height);
        using (var pixelStream = wb.PixelBuffer.AsStream())
            pixelStream.Write(snapshot.BgraPixels, 0, snapshot.BgraPixels.Length);

        var frozenImage = new Image
        {
            Source = wb,
            Stretch = Stretch.Fill,
            IsHitTestVisible = false,
        };
        _root.Children.Add(frozenImage);

        var dimBrush = new SolidColorBrush(Color.FromArgb(118, 0, 0, 0));
        _dimFull = new Rectangle { Fill = dimBrush, IsHitTestVisible = false };
        _dimTop = new Rectangle { Fill = dimBrush, Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        _dimBottom = new Rectangle { Fill = dimBrush, Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        _dimLeft = new Rectangle { Fill = dimBrush, Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        _dimRight = new Rectangle { Fill = dimBrush, Visibility = Visibility.Collapsed, IsHitTestVisible = false };

        _selectionBox = new Border
        {
            BorderThickness = new Thickness(2),
            BorderBrush = new SolidColorBrush(Color.FromArgb(255, 255, 255, 255)),
            Background = new SolidColorBrush(Colors.Transparent),
            Visibility = Visibility.Collapsed,
            IsHitTestVisible = false,
        };

        _sizeLabel = new TextBlock
        {
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Colors.White),
        };
        _sizePill = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(215, 20, 20, 24)),
            CornerRadius = new CornerRadius(6),
            Padding = new Thickness(8, 3, 8, 3),
            Visibility = Visibility.Collapsed,
            IsHitTestVisible = false,
            Child = _sizeLabel,
        };

        _hintPill = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(215, 20, 20, 24)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(70, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(14, 7, 14, 7),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 28, 0, 0),
            IsHitTestVisible = false,
            Child = new TextBlock
            {
                Text = "Drag to capture a region · Esc or right-click to cancel",
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(Colors.White),
            },
        };

        _canvas.Children.Add(_dimTop);
        _canvas.Children.Add(_dimBottom);
        _canvas.Children.Add(_dimLeft);
        _canvas.Children.Add(_dimRight);
        _canvas.Children.Add(_selectionBox);
        _canvas.Children.Add(_sizePill);

        _root.Children.Add(_dimFull);
        _root.Children.Add(_canvas);
        _root.Children.Add(_hintPill);
        _root.IsTabStop = true;

        _root.PointerPressed += OnPointerPressed;
        _root.PointerMoved += OnPointerMoved;
        _root.PointerReleased += OnPointerReleased;
        _root.RightTapped += (_, _) => CancelAndClose();
        _root.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                CancelAndClose();
            }
        };
        _root.Loaded += (_, _) => _root.Focus(FocusState.Programmatic);

        Content = _root;

        if (AppWindow.Presenter is OverlappedPresenter p)
        {
            p.SetBorderAndTitleBar(false, false);
            p.IsAlwaysOnTop = true;
            p.IsResizable = false;
            p.IsMinimizable = false;
            p.IsMaximizable = false;
        }
        AppWindow.IsShownInSwitchers = false;
        AppWindow.MoveAndResize(new RectInt32(snapshot.X, snapshot.Y, snapshot.Width, snapshot.Height));

        Closed += (_, _) =>
        {
            if (_active == this) _active = null;
            Complete(null);
        };
    }

    private void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        var pt = e.GetCurrentPoint(_root);
        if (pt.Properties.IsRightButtonPressed)
        {
            CancelAndClose();
            return;
        }
        if (!pt.Properties.IsLeftButtonPressed) return;

        _dragging = true;
        _start = pt.Position;
        _current = _start;
        _root.CapturePointer(e.Pointer);
        _hintPill.Visibility = Visibility.Collapsed;
        _dimFull.Visibility = Visibility.Collapsed;
        _dimTop.Visibility = Visibility.Visible;
        _dimBottom.Visibility = Visibility.Visible;
        _dimLeft.Visibility = Visibility.Visible;
        _dimRight.Visibility = Visibility.Visible;
        _selectionBox.Visibility = Visibility.Visible;
        _sizePill.Visibility = Visibility.Visible;
        UpdateSelectionVisual();
    }

    private void OnPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_dragging) return;
        _current = e.GetCurrentPoint(_root).Position;
        UpdateSelectionVisual();
    }

    private async void OnPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!_dragging) return;
        _dragging = false;
        _current = e.GetCurrentPoint(_root).Position;
        try { _root.ReleasePointerCapture(e.Pointer); } catch { }

        var w = _root.ActualWidth;
        var h = _root.ActualHeight;
        if (w <= 0 || h <= 0)
        {
            CancelAndClose();
            return;
        }

        var rect = ScreenRegionRect.FromDrag(
            _start.X, _start.Y, _current.X, _current.Y,
            _snapshot.Width / w, _snapshot.Height / h,
            _snapshot.Width, _snapshot.Height);

        if (!rect.IsValid)
        {
            CancelAndClose();
            return;
        }

        try
        {
            var cropped = ScreenRegionCropper.CropBgra32(_snapshot.BgraPixels, _snapshot.Width, _snapshot.Height, rect);
            var pngPath = await ScreenRegionCapture.SaveBgraAsPngAsync(cropped, rect.Width, rect.Height);
            Complete(pngPath);
        }
        catch (Exception ex)
        {
            AppLog.Error("capture", ex);
            Complete(null);
        }
        finally
        {
            try { Close(); } catch { }
        }
    }

    private void UpdateSelectionVisual()
    {
        var totalW = Math.Max(1, _root.ActualWidth);
        var totalH = Math.Max(1, _root.ActualHeight);

        var left = Math.Clamp(Math.Min(_start.X, _current.X), 0, totalW);
        var top = Math.Clamp(Math.Min(_start.Y, _current.Y), 0, totalH);
        var right = Math.Clamp(Math.Max(_start.X, _current.X), 0, totalW);
        var bottom = Math.Clamp(Math.Max(_start.Y, _current.Y), 0, totalH);
        var selW = Math.Max(0, right - left);
        var selH = Math.Max(0, bottom - top);

        // 4 surrounding dim masks leaving the dragged rectangle fully bright.
        Canvas.SetLeft(_dimTop, 0);
        Canvas.SetTop(_dimTop, 0);
        _dimTop.Width = totalW;
        _dimTop.Height = top;

        Canvas.SetLeft(_dimBottom, 0);
        Canvas.SetTop(_dimBottom, bottom);
        _dimBottom.Width = totalW;
        _dimBottom.Height = Math.Max(0, totalH - bottom);

        Canvas.SetLeft(_dimLeft, 0);
        Canvas.SetTop(_dimLeft, top);
        _dimLeft.Width = left;
        _dimLeft.Height = selH;

        Canvas.SetLeft(_dimRight, right);
        Canvas.SetTop(_dimRight, top);
        _dimRight.Width = Math.Max(0, totalW - right);
        _dimRight.Height = selH;

        Canvas.SetLeft(_selectionBox, left);
        Canvas.SetTop(_selectionBox, top);
        _selectionBox.Width = selW;
        _selectionBox.Height = selH;

        var pxW = (int)Math.Round(selW * (_snapshot.Width / totalW));
        var pxH = (int)Math.Round(selH * (_snapshot.Height / totalH));
        _sizeLabel.Text = $"{pxW} × {pxH} px";

        var pillY = top >= 34 ? top - 30 : Math.Min(totalH - 32, bottom + 8);
        var pillX = Math.Clamp(left, 8, Math.Max(8, totalW - 110));
        Canvas.SetLeft(_sizePill, pillX);
        Canvas.SetTop(_sizePill, pillY);
    }

    private void CancelAndClose()
    {
        Complete(null);
        try { Close(); } catch { }
    }

    private void Complete(string? path)
    {
        if (_completed) return;
        _completed = true;
        _tcs.TrySetResult(path);
    }
}
