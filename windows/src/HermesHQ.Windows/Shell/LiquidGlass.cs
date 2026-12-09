using System.Numerics;
using System.Runtime.CompilerServices;
using Hermes.Core.Settings;
using HermesHQ.Features.Settings;
using HermesHQ.Services;
using Microsoft.UI;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace HermesHQ.Shell;

public enum LiquidGlassKind
{
    Composer,
    Pill,
    Header,
    UserBubble,
    AssistantBubble,
    Chip,
    ModelChip,
    Dialog,
}

/// Native WinUI 3 Liquid Glass surface & interaction helpers: live GPU backdrop blur (`AcrylicBrush`),
/// prismatic specular rim gradients, cursor-following radial glint overlays, and spring physics.
public static class LiquidGlass
{
    private sealed class SpringState
    {
        public float HoverScale;
        public float PressScale;
        public bool Hovered;
        public bool Pressed;
    }

    private sealed class GlintState
    {
        public required Border Overlay;
        public required RadialGradientBrush Brush;
        public bool Dark;
        public bool Enabled;
    }

    private static readonly ConditionalWeakTable<FrameworkElement, SpringState> Springs = new();
    private static readonly ConditionalWeakTable<Panel, GlintState> Glints = new();

    public static bool IsActive =>
        !Automation.Enabled
        && !ThemeService.SystemHighContrast
        && !GlassShell.SystemReduceTransparency
        && !ThemeService.State.DesktopLook
        && ThemeService.State.AppliedBubbleStyle == BubbleStyle.Glass;

    private static bool AnimationsAllowed
    {
        get
        {
            if (GlassShell.SystemReduceTransparency) return false;
            try { return new global::Windows.UI.ViewManagement.UISettings().AnimationsEnabled; }
            catch { return true; }
        }
    }

    public static Brush BackdropBrush(LiquidGlassKind kind, bool dark)
    {
        var (tint, opacity, luminosity, fallback) = (kind, dark) switch
        {
            (LiquidGlassKind.Composer, false) => (Color.FromArgb(255, 0xFC, 0xF9, 0xFF), 0.24, 0.54, Color.FromArgb(255, 0xF9, 0xF5, 0xFE)),
            (LiquidGlassKind.Composer, true) => (Color.FromArgb(255, 0x2B, 0x23, 0x44), 0.36, 0.52, Color.FromArgb(255, 0x28, 0x21, 0x3E)),

            (LiquidGlassKind.Pill, false) => (Colors.White, 0.22, 0.50, Color.FromArgb(255, 0xF7, 0xF3, 0xFD)),
            (LiquidGlassKind.Pill, true) => (Color.FromArgb(255, 0x26, 0x1F, 0x3E), 0.34, 0.50, Color.FromArgb(255, 0x26, 0x1F, 0x3E)),

            (LiquidGlassKind.Header, false) => (Colors.White, 0.14, 0.32, Color.FromArgb(255, 0xF5, 0xF0, 0xFC)),
            (LiquidGlassKind.Header, true) => (Color.FromArgb(255, 0x1A, 0x15, 0x2B), 0.24, 0.36, Color.FromArgb(255, 0x1A, 0x15, 0x2B)),

            (LiquidGlassKind.UserBubble, false) => (Color.FromArgb(255, 0xD2, 0xBE, 0xFA), 0.36, 0.58, Color.FromArgb(255, 0xDD, 0xD0, 0xFB)),
            (LiquidGlassKind.UserBubble, true) => (Color.FromArgb(255, 0x5E, 0x46, 0x98), 0.42, 0.54, Color.FromArgb(255, 0x5C, 0x46, 0x90)),

            (LiquidGlassKind.AssistantBubble, false) => (Colors.White, 0.30, 0.66, Color.FromArgb(255, 0xFB, 0xF8, 0xFF)),
            (LiquidGlassKind.AssistantBubble, true) => (Color.FromArgb(255, 0x26, 0x1F, 0x3E), 0.40, 0.58, Color.FromArgb(255, 0x2A, 0x23, 0x42)),

            (LiquidGlassKind.Chip, false) => (Colors.White, 0.28, 0.62, Color.FromArgb(255, 0xF6, 0xF1, 0xFE)),
            (LiquidGlassKind.Chip, true) => (Color.FromArgb(255, 0x3F, 0x33, 0x66), 0.38, 0.56, Color.FromArgb(255, 0x3A, 0x30, 0x59)),

            (LiquidGlassKind.ModelChip, false) => (Color.FromArgb(255, 0xE6, 0xD9, 0xFC), 0.36, 0.62, Color.FromArgb(255, 0xEF, 0xE7, 0xFD)),
            (LiquidGlassKind.ModelChip, true) => (Color.FromArgb(255, 0x4A, 0x39, 0x7A), 0.46, 0.56, Color.FromArgb(255, 0x3E, 0x30, 0x66)),

            (LiquidGlassKind.Dialog, false) => (Color.FromArgb(255, 0xF8, 0xF4, 0xFE), 0.52, 0.78, Color.FromArgb(255, 0xF6, 0xF1, 0xFD)),
            _ => (Color.FromArgb(255, 0x22, 0x1B, 0x38), 0.62, 0.72, Color.FromArgb(255, 0x20, 0x1A, 0x34)),
        };

        return new AcrylicBrush
        {
            TintColor = tint,
            TintOpacity = opacity,
            TintLuminosityOpacity = luminosity,
            FallbackColor = fallback,
            AlwaysUseFallback = false,
        };
    }

    public static LinearGradientBrush PrismaticRimBrush(bool dark, bool accent = false)
    {
        var rim = new LinearGradientBrush
        {
            StartPoint = new global::Windows.Foundation.Point(0.06, 0.0),
            EndPoint = new global::Windows.Foundation.Point(0.94, 1.0),
        };
        if (dark)
        {
            rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.52)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.22, Color = ThemeService.ToColor(Rgba.Hex(0x9AE4FF, 0.30)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.50, Color = ThemeService.ToColor(Rgba.White.Alpha(0.10)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.78, Color = ThemeService.ToColor(Rgba.Hex(0xE5A8FF, 0.28)) });
            rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x140D26, 0.42)) });
        }
        else
        {
            rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.98)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.20, Color = ThemeService.ToColor(Rgba.Hex(0xCBEFFF, 0.78)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.48, Color = ThemeService.ToColor(Rgba.White.Alpha(0.24)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.76, Color = ThemeService.ToColor(Rgba.Hex(0xF3CEFF, 0.72)) });
            rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(accent ? 0xA88BE6u : 0xBDA9E8u, accent ? 0.58 : 0.48)) });
        }
        return rim;
    }

    public static LinearGradientBrush BubbleRimBrush(bool dark, bool mine)
    {
        var rim = new LinearGradientBrush
        {
            StartPoint = new global::Windows.Foundation.Point(0.5, 0.0),
            EndPoint = new global::Windows.Foundation.Point(0.5, 1.0),
        };
        if (dark)
        {
            if (mine)
            {
                rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.Hex(0xDECFFF, 0.30)) });
                rim.GradientStops.Add(new GradientStop { Offset = 0.48, Color = ThemeService.ToColor(Rgba.Hex(0x9F84DE, 0.16)) });
                rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x160F29, 0.36)) });
            }
            else
            {
                rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.26)) });
                rim.GradientStops.Add(new GradientStop { Offset = 0.48, Color = ThemeService.ToColor(Rgba.White.Alpha(0.10)) });
                rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x140D26, 0.38)) });
            }
        }
        else
        {
            if (mine)
            {
                rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.Hex(0xF6F0FF, 0.44)) });
                rim.GradientStops.Add(new GradientStop { Offset = 0.48, Color = ThemeService.ToColor(Rgba.Hex(0xCBB7F5, 0.26)) });
                rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x9E84D9, 0.34)) });
            }
            else
            {
                rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.56)) });
                rim.GradientStops.Add(new GradientStop { Offset = 0.48, Color = ThemeService.ToColor(Rgba.Hex(0xE8E0F7, 0.24)) });
                rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0xC2B2E6, 0.30)) });
            }
        }
        return rim;
    }

    public static LinearGradientBrush SoftHeaderBrush(bool dark)
    {
        var mist = new LinearGradientBrush
        {
            StartPoint = new global::Windows.Foundation.Point(0.5, 0.0),
            EndPoint = new global::Windows.Foundation.Point(0.5, 1.0),
        };
        if (dark)
        {
            mist.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.Hex(0x1D1730, 0.62)) });
            mist.GradientStops.Add(new GradientStop { Offset = 0.55, Color = ThemeService.ToColor(Rgba.Hex(0x1B152C, 0.30)) });
            mist.GradientStops.Add(new GradientStop { Offset = 0.88, Color = ThemeService.ToColor(Rgba.Hex(0x1A152B, 0.06)) });
            mist.GradientStops.Add(new GradientStop { Offset = 1.00, Color = Colors.Transparent });
        }
        else
        {
            mist.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.Hex(0xFCF9FF, 0.56)) });
            mist.GradientStops.Add(new GradientStop { Offset = 0.55, Color = ThemeService.ToColor(Rgba.Hex(0xFAF6FF, 0.28)) });
            mist.GradientStops.Add(new GradientStop { Offset = 0.88, Color = ThemeService.ToColor(Rgba.Hex(0xFAF6FF, 0.06)) });
            mist.GradientStops.Add(new GradientStop { Offset = 1.00, Color = Colors.Transparent });
        }
        return mist;
    }

    public static LinearGradientBrush SoftDividerBrush(bool dark)
    {
        var edge = new LinearGradientBrush
        {
            StartPoint = new global::Windows.Foundation.Point(0.0, 0.5),
            EndPoint = new global::Windows.Foundation.Point(1.0, 0.5),
        };
        if (dark)
        {
            edge.GradientStops.Add(new GradientStop { Offset = 0.00, Color = Colors.Transparent });
            edge.GradientStops.Add(new GradientStop { Offset = 0.15, Color = ThemeService.ToColor(Rgba.White.Alpha(0.14)) });
            edge.GradientStops.Add(new GradientStop { Offset = 0.50, Color = ThemeService.ToColor(Rgba.Hex(0xB69CEB, 0.22)) });
            edge.GradientStops.Add(new GradientStop { Offset = 0.85, Color = ThemeService.ToColor(Rgba.White.Alpha(0.14)) });
            edge.GradientStops.Add(new GradientStop { Offset = 1.00, Color = Colors.Transparent });
        }
        else
        {
            edge.GradientStops.Add(new GradientStop { Offset = 0.00, Color = Colors.Transparent });
            edge.GradientStops.Add(new GradientStop { Offset = 0.15, Color = ThemeService.ToColor(Rgba.Hex(0xFFFFFF, 0.36)) });
            edge.GradientStops.Add(new GradientStop { Offset = 0.50, Color = ThemeService.ToColor(Rgba.Hex(0xCFC0EE, 0.34)) });
            edge.GradientStops.Add(new GradientStop { Offset = 0.85, Color = ThemeService.ToColor(Rgba.Hex(0xFFFFFF, 0.36)) });
            edge.GradientStops.Add(new GradientStop { Offset = 1.00, Color = Colors.Transparent });
        }
        return edge;
    }

    public static void AttachSpring(FrameworkElement target, float hoverScale = 1.024f, float pressScale = 0.965f)
    {
        if (Springs.TryGetValue(target, out var existing))
        {
            existing.HoverScale = hoverScale;
            existing.PressScale = pressScale;
            return;
        }

        var state = new SpringState { HoverScale = hoverScale, PressScale = pressScale };
        Springs.Add(target, state);

        void SyncCenter()
        {
            try
            {
                if (target.ActualWidth <= 0 || target.ActualHeight <= 0) return;
                ElementCompositionPreview.GetElementVisual(target).CenterPoint =
                    new Vector3((float)(target.ActualWidth * 0.5), (float)(target.ActualHeight * 0.5), 0f);
            }
            catch { }
        }

        void AnimateTo(float targetScale)
        {
            if (AppShutdown.Stopping || !AnimationsAllowed || !IsActive)
            {
                try
                {
                    ElementCompositionPreview.GetElementVisual(target).Scale = Vector3.One;
                }
                catch { }
                return;
            }
            try
            {
                SyncCenter();
                var visual = ElementCompositionPreview.GetElementVisual(target);
                var spring = visual.Compositor.CreateSpringVector3Animation();
                spring.FinalValue = new Vector3(targetScale, targetScale, 1f);
                spring.DampingRatio = 0.56f;
                spring.Period = TimeSpan.FromMilliseconds(46);
                visual.StartAnimation("Scale", spring);
            }
            catch { }
        }

        void Update()
        {
            var scale = state.Pressed ? state.PressScale : state.Hovered ? state.HoverScale : 1f;
            AnimateTo(scale);
        }

        target.Loaded += (_, _) => SyncCenter();
        target.SizeChanged += (_, _) => SyncCenter();
        target.PointerEntered += (_, _) => { state.Hovered = true; Update(); };
        target.PointerExited += (_, _) => { state.Hovered = false; state.Pressed = false; Update(); };
        target.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) =>
        {
            state.Pressed = true;
            Update();
        }), handledEventsToo: true);
        target.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) =>
        {
            state.Pressed = false;
            Update();
        }), handledEventsToo: true);
        target.PointerCaptureLost += (_, _) => { state.Pressed = false; Update(); };
    }

    public static void AttachCursorGlint(
        FrameworkElement pointerHost,
        Panel overlayHost,
        bool dark,
        CornerRadius radius,
        bool enabled = true)
    {
        if (!Glints.TryGetValue(overlayHost, out var state))
        {
            var brush = CreateGlintBrush(dark);
            var overlay = new Border
            {
                IsHitTestVisible = false,
                CornerRadius = radius,
                Background = brush,
                Opacity = 0,
            };
            if (overlayHost is Grid g)
            {
                Grid.SetRow(overlay, 0);
                Grid.SetColumn(overlay, 0);
                Grid.SetRowSpan(overlay, Math.Max(1, g.RowDefinitions.Count));
                Grid.SetColumnSpan(overlay, Math.Max(1, g.ColumnDefinitions.Count));
            }
            overlayHost.Children.Add(overlay);
            state = new GlintState { Overlay = overlay, Brush = brush, Dark = dark, Enabled = enabled };
            Glints.Add(overlayHost, state);

            pointerHost.PointerMoved += (_, e) =>
            {
                if (!state.Enabled || AppShutdown.Stopping || !AnimationsAllowed)
                {
                    if (state.Overlay.Opacity != 0) state.Overlay.Opacity = 0;
                    return;
                }
                var w = pointerHost.ActualWidth;
                var h = pointerHost.ActualHeight;
                if (w <= 1 || h <= 1) return;
                var pos = e.GetCurrentPoint(pointerHost).Position;
                var pt = new global::Windows.Foundation.Point(
                    Math.Clamp(pos.X / w, 0, 1),
                    Math.Clamp(pos.Y / h, 0, 1));
                state.Brush.Center = pt;
                state.Brush.GradientOrigin = pt;
                state.Overlay.Opacity = 1;
            };
            pointerHost.PointerExited += (_, _) => state.Overlay.Opacity = 0;
        }
        else
        {
            state.Overlay.CornerRadius = radius;
            if (state.Dark != dark)
            {
                state.Dark = dark;
                state.Brush = CreateGlintBrush(dark);
                state.Overlay.Background = state.Brush;
            }
        }

        state.Enabled = enabled;
        state.Overlay.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;
        if (!enabled) state.Overlay.Opacity = 0;
    }

    private static RadialGradientBrush CreateGlintBrush(bool dark)
    {
        var brush = new RadialGradientBrush
        {
            MappingMode = BrushMappingMode.RelativeToBoundingBox,
            RadiusX = 0.42,
            RadiusY = 0.85,
            Center = new global::Windows.Foundation.Point(0.5, 0.5),
            GradientOrigin = new global::Windows.Foundation.Point(0.5, 0.5),
        };
        if (dark)
        {
            brush.GradientStops.Add(new GradientStop { Offset = 0.0, Color = ThemeService.ToColor(Rgba.White.Alpha(0.20)) });
            brush.GradientStops.Add(new GradientStop { Offset = 0.45, Color = ThemeService.ToColor(Rgba.Hex(0xCBB3FF, 0.10)) });
            brush.GradientStops.Add(new GradientStop { Offset = 1.0, Color = Colors.Transparent });
        }
        else
        {
            brush.GradientStops.Add(new GradientStop { Offset = 0.0, Color = ThemeService.ToColor(Rgba.White.Alpha(0.36)) });
            brush.GradientStops.Add(new GradientStop { Offset = 0.45, Color = ThemeService.ToColor(Rgba.Hex(0xE2F6FF, 0.15)) });
            brush.GradientStops.Add(new GradientStop { Offset = 1.0, Color = Colors.Transparent });
        }
        return brush;
    }
}
