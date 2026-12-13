using Hermes.Core.Coding;
using Hermes.Core.Sessions;
using HermesHQ.Features.Coding;
using HermesHQ.Features.Settings;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace HermesHQ.Features.Sessions;

/// Activity never changes the project mark. A saved emoji or swatch takes precedence over automatic initials.
internal static class ProjectMark
{
    private static readonly (byte R, byte G, byte B)[] Tints =
        [(122, 77, 184), (36, 133, 128), (173, 71, 97), (66, 133, 89), (148, 82, 158), (92, 112, 138)];

    public static Border Make(string key, string title, double size, double fontSize)
    {
        var home = key == SessionProjects.HomeKey;
        var look = home ? new ProjectLook() : CodingFeature.GetStore().SettingsFor(key).Look;
        var (r, g, b) = Tints[ProjectDirectory.TintIndex(key)];
        var customTint = false;
        foreach (var color in RepoPathHelpers.Swatches)
            if (string.Equals(color.Key, look.Color, StringComparison.OrdinalIgnoreCase))
            {
                (r, g, b) = (color.R, color.G, color.B);
                customTint = true;
            }
        var mark = look.Emoji ?? ProjectDirectory.Initials(title);
        var contrast = ThemeService.SystemHighContrast || ThemeService.State.HighContrast;
        var fill = customTint ? (ThemeService.Dark ? 85 : 38) : (ThemeService.Dark ? 48 : 22);
        return new Border
        {
            VerticalAlignment = VerticalAlignment.Center, Width = size, Height = size,
            CornerRadius = new CornerRadius(size * 0.24),
            Background = home || contrast ? ThemeBrushes.Get("SubtleFillColorSecondaryBrush")
                : new SolidColorBrush(Color.FromArgb((byte)fill, r, g, b)),
            Child = home || mark.Length == 0
                ? new FontIcon { Glyph = home ? "\uE80F" : "\uE8B7", FontSize = fontSize }
                : new TextBlock
                {
                    Text = mark, FontSize = fontSize, FontWeight = FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center,
                    HorizontalAlignment = HorizontalAlignment.Center, Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
                },
        };
    }
}
