using Hermes.Core.Chat;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace HermesHQ.Features.ChatIntro;

/// Native buttons retain keyboard, pointer-over, high contrast and Narrator behavior.
internal sealed class StarterCards(Action<ChatStarter> pick)
{
    public readonly Grid View = new() { ColumnSpacing = 12, RowSpacing = 8, Visibility = Visibility.Collapsed };
    private IReadOnlyList<ChatStarter> _items = [];
    private StarterLayout _layout;

    public void Show(StarterLayout layout, IReadOnlyList<ChatStarter> items)
    {
        if (layout == _layout && _items.SequenceEqual(items)) return;
        _layout = layout;
        _items = items;
        View.Children.Clear();
        View.ColumnDefinitions.Clear();
        View.RowDefinitions.Clear();
        View.Visibility = layout == StarterLayout.Off ? Visibility.Collapsed : Visibility.Visible;
        if (layout == StarterLayout.Off) return;

        var compact = layout == StarterLayout.Rows;
        for (var i = 0; i < items.Count; i++)
        {
            var button = Card(items[i], i, compact);
            if (compact)
            {
                View.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                Grid.SetRow(button, i);
            }
            else
            {
                View.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                Grid.SetColumn(button, i);
            }
            View.Children.Add(button);
        }
    }

    private Button Card(ChatStarter item, int index, bool compact)
    {
        var tint = index switch
        {
            0 => "SystemFillColorCautionBrush",
            1 => "SystemFillColorSuccessBrush",
            _ => "AccentTextFillColorPrimaryBrush"
        };
        var content = new Grid();
        content.Children.Add(new FontIcon
        {
            Glyph = item.Glyph, FontSize = 18, Foreground = ThemeBrushes.Get(tint),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = compact ? VerticalAlignment.Center : VerticalAlignment.Top
        });
        content.Children.Add(new TextBlock
        {
            Text = "↗", FontSize = 15, Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = compact ? VerticalAlignment.Center : VerticalAlignment.Top
        });
        content.Children.Add(new TextBlock
        {
            Text = item.Title, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap, VerticalAlignment = compact ? VerticalAlignment.Center : VerticalAlignment.Bottom,
            Margin = compact ? new Thickness(30, 0, 20, 0) : new Thickness(0, 30, 0, 0)
        });
        var button = new Button
        {
            Content = content, CornerRadius = new CornerRadius(12), MinHeight = compact ? 46 : 84,
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            Padding = compact ? new Thickness(14, 8, 14, 8) : new Thickness(14, 12, 14, 12),
            Background = ThemeBrushes.Get("CardBackgroundFillColorDefaultBrush"),
            BorderBrush = ThemeBrushes.Get("CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1)
        };
        AutomationProperties.SetAutomationId(button, $"chat.intro.starter.{index}");
        AutomationProperties.SetName(button, item.Title);
        AutomationProperties.SetHelpText(button, "Inserts an editable draft. " + item.Draft);
        ToolTipService.SetToolTip(button, item.Draft);
        button.Click += (_, _) => pick(item);
        return button;
    }
}
