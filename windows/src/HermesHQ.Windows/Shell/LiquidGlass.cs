using System.Numerics;
using System.Runtime.CompilerServices;
using Hermes.Core.Settings;
using HermesHQ.Features.Settings;
using HermesHQ.Services;
using Microsoft.UI;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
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

/// Native WinUI 3 translucent glass surface & spring interaction helpers: backdrop blur (`AcrylicBrush`),
/// top-sheen inner glass gradients, symmetric specular rims, and spring physics.
public static class LiquidGlass
{
    private sealed class SpringState
    {
        public float HoverScale;
        public float PressScale;
        public bool Hovered;
        public bool Pressed;
    }

    private static readonly ConditionalWeakTable<FrameworkElement, SpringState> Springs = new();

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
            (LiquidGlassKind.Composer, false) => (Color.FromArgb(255, 0xFC, 0xF9, 0xFF), 0.14, 0.34, Color.FromArgb(255, 0xF9, 0xF5, 0xFE)),
            (LiquidGlassKind.Composer, true) => (Color.FromArgb(255, 0x2B, 0x23, 0x44), 0.26, 0.40, Color.FromArgb(255, 0x28, 0x21, 0x3E)),

            (LiquidGlassKind.Pill, false) => (Colors.White, 0.12, 0.30, Color.FromArgb(255, 0xF7, 0xF3, 0xFD)),
            (LiquidGlassKind.Pill, true) => (Color.FromArgb(255, 0x26, 0x1F, 0x3E), 0.24, 0.38, Color.FromArgb(255, 0x26, 0x1F, 0x3E)),

            (LiquidGlassKind.Header, false) => (Colors.White, 0.10, 0.24, Color.FromArgb(255, 0xF5, 0xF0, 0xFC)),
            (LiquidGlassKind.Header, true) => (Color.FromArgb(255, 0x1A, 0x15, 0x2B), 0.20, 0.30, Color.FromArgb(255, 0x1A, 0x15, 0x2B)),

            (LiquidGlassKind.UserBubble, false) => (Color.FromArgb(255, 0xCB, 0xB4, 0xFA), 0.24, 0.40, Color.FromArgb(255, 0xDD, 0xD0, 0xFB)),
            (LiquidGlassKind.UserBubble, true) => (Color.FromArgb(255, 0x5E, 0x46, 0x98), 0.32, 0.42, Color.FromArgb(255, 0x5C, 0x46, 0x90)),

            (LiquidGlassKind.AssistantBubble, false) => (Colors.White, 0.22, 0.48, Color.FromArgb(255, 0xFB, 0xF8, 0xFF)),
            (LiquidGlassKind.AssistantBubble, true) => (Color.FromArgb(255, 0x26, 0x1F, 0x3E), 0.30, 0.46, Color.FromArgb(255, 0x2A, 0x23, 0x42)),

            (LiquidGlassKind.Chip, false) => (Colors.White, 0.16, 0.36, Color.FromArgb(255, 0xF6, 0xF1, 0xFE)),
            (LiquidGlassKind.Chip, true) => (Color.FromArgb(255, 0x3F, 0x33, 0x66), 0.28, 0.44, Color.FromArgb(255, 0x3A, 0x30, 0x59)),

            (LiquidGlassKind.ModelChip, false) => (Color.FromArgb(255, 0xE6, 0xD9, 0xFC), 0.22, 0.42, Color.FromArgb(255, 0xEF, 0xE7, 0xFD)),
            (LiquidGlassKind.ModelChip, true) => (Color.FromArgb(255, 0x4A, 0x39, 0x7A), 0.34, 0.44, Color.FromArgb(255, 0x3E, 0x30, 0x66)),

            (LiquidGlassKind.Dialog, false) => (Color.FromArgb(255, 0xFA, 0xF7, 0xFF), 0.34, 0.64, Color.FromArgb(255, 0xF6, 0xF1, 0xFD)),
            _ => (Color.FromArgb(255, 0x22, 0x1B, 0x38), 0.48, 0.62, Color.FromArgb(255, 0x20, 0x1A, 0x34)),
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

    public static LinearGradientBrush InnerGlassBrush(bool dark, bool accent = false)
    {
        var fill = new LinearGradientBrush
        {
            StartPoint = new global::Windows.Foundation.Point(0.5, 0.0),
            EndPoint = new global::Windows.Foundation.Point(0.5, 1.0),
        };
        if (dark)
        {
            if (accent)
            {
                fill.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.Hex(0x8C73C8, 0.34)) });
                fill.GradientStops.Add(new GradientStop { Offset = 0.48, Color = ThemeService.ToColor(Rgba.Hex(0x4E3D7E, 0.30)) });
                fill.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x36285C, 0.42)) });
            }
            else
            {
                fill.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.14)) });
                fill.GradientStops.Add(new GradientStop { Offset = 0.50, Color = ThemeService.ToColor(Rgba.Hex(0x2E254B, 0.32)) });
                fill.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x211A38, 0.40)) });
            }
        }
        else
        {
            if (accent)
            {
                fill.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.76)) });
                fill.GradientStops.Add(new GradientStop { Offset = 0.45, Color = ThemeService.ToColor(Rgba.Hex(0xEAE0FF, 0.34)) });
                fill.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0xD8C6FA, 0.44)) });
            }
            else
            {
                fill.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.72)) });
                fill.GradientStops.Add(new GradientStop { Offset = 0.50, Color = ThemeService.ToColor(Rgba.White.Alpha(0.30)) });
                fill.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0xEFE8FC, 0.38)) });
            }
        }
        return fill;
    }

    public static LinearGradientBrush PrismaticRimBrush(bool dark, bool accent = false)
    {
        var rim = new LinearGradientBrush
        {
            StartPoint = new global::Windows.Foundation.Point(0.5, 0.0),
            EndPoint = new global::Windows.Foundation.Point(0.5, 1.0),
        };
        if (dark)
        {
            rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.38)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.45, Color = ThemeService.ToColor(Rgba.White.Alpha(0.12)) });
            rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x140D26, 0.40)) });
        }
        else
        {
            rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.82)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.45, Color = ThemeService.ToColor(Rgba.White.Alpha(0.24)) });
            rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(accent ? 0xA88BE6u : 0xC4B4EAu, accent ? 0.42 : 0.34)) });
        }
        return rim;
    }

    public static LinearGradientBrush FocusRimBrush(bool dark)
    {
        var rim = new LinearGradientBrush
        {
            StartPoint = new global::Windows.Foundation.Point(0.5, 0.0),
            EndPoint = new global::Windows.Foundation.Point(0.5, 1.0),
        };
        if (dark)
        {
            rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.Hex(0xDECFFF, 0.62)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.45, Color = ThemeService.ToColor(Rgba.Hex(0xA88BE6, 0.45)) });
            rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x6B50AD, 0.56)) });
        }
        else
        {
            rim.GradientStops.Add(new GradientStop { Offset = 0.00, Color = ThemeService.ToColor(Rgba.White.Alpha(0.90)) });
            rim.GradientStops.Add(new GradientStop { Offset = 0.45, Color = ThemeService.ToColor(Rgba.Hex(0xBBA2F2, 0.72)) });
            rim.GradientStops.Add(new GradientStop { Offset = 1.00, Color = ThemeService.ToColor(Rgba.Hex(0x9C7CE0, 0.76)) });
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
                target.CenterPoint = new Vector3((float)(target.ActualWidth * 0.5), (float)(target.ActualHeight * 0.5), 0f);
            }
            catch { }
        }

        void AnimateTo(float targetScale)
        {
            if (AppShutdown.Stopping || !AnimationsAllowed || !IsActive)
            {
                try
                {
                    target.Scale = Vector3.One;
                }
                catch { }
                return;
            }
            try
            {
                SyncCenter();
                var spring = CompositionTarget.GetCompositorForCurrentThread().CreateSpringVector3Animation();
                spring.Target = "Scale";
                spring.FinalValue = new Vector3(targetScale, targetScale, 1f);
                spring.DampingRatio = 0.56f;
                spring.Period = TimeSpan.FromMilliseconds(46);
                target.StartAnimation(spring);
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
}
