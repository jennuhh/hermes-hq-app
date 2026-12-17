using System.Diagnostics;
using Hermes.Core.Shell;
using HermesHQ.Features.QuickActions;
using HermesHQ.Features.Settings;
using HermesHQ.Services;
using HermesHQ.Shell;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;

namespace HermesHQ.Features.QuickAsk;

/// Settings › General › Macros & Layouts:
/// - Saved prompt macros, chained routines, and local Windows actions (open folder, app, or script)
/// - Named multi-window desktop layouts (main window + open PlaceWindows + Corner Widget)
internal static class MacrosAndLayoutsPane
{
    public const string Target = "macros-layouts";
    public const string Title = "Macros & Layouts";

    public static PersonalMacroStore Macros { get; } = new(Path.Combine(AppPaths.Root, "personal-macros.json"));
    public static WindowLayoutStore Layouts { get; } = new(Path.Combine(AppPaths.Root, "window-layouts.json"));

    public static FrameworkElement Make()
    {
        var host = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var disposed = false;
        string? feedback = null;

        void Draw()
        {
            if (disposed) return;

            var macroRows = new List<UIElement>();
            var macros = Macros.List();
            if (macros.Count == 0)
            {
                macroRows.Add(new TextBlock
                {
                    Text = "No macros yet. Add a saved prompt, sidebar shortcut, or local Windows folder/app/script below.",
                    FontSize = 12.5,
                    Margin = new Thickness(14, 12, 14, 12),
                    TextWrapping = TextWrapping.Wrap,
                    Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                });
            }
            else
            {
                foreach (var m in macros)
                {
                    var macro = m;
                    var runBtn = new Button
                    {
                        Content = "Run",
                        FontSize = 12,
                        Style = ThemeBrushes.Res<Style>("AccentButtonStyle"),
                    };
                    runBtn.Click += async (_, _) =>
                    {
                        feedback = await ExecuteMacroAsync(macro);
                        if (!disposed) Draw();
                    };

                    var delBtn = new Button { Content = "Delete", FontSize = 12 };
                    delBtn.Click += (_, _) =>
                    {
                        Macros.Delete(macro.Id);
                        Draw();
                    };

                    var trailing = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 6,
                        VerticalAlignment = VerticalAlignment.Center,
                        Children = { runBtn, delBtn },
                    };

                    macroRows.Add(Kit.Row(
                        GlyphFor(macro.Kind),
                        macro.Name,
                        $"{LabelFor(macro.Kind)} · {macro.Payload}",
                        trailing,
                        $"row:macro:{macro.Id}"));
                }
            }

            // Inline add macro builder
            var nameBox = new TextBox { PlaceholderText = "Macro name (e.g. Morning check-in, Open Lab folder)" };
            var kindBox = new ComboBox { MinWidth = 170 };
            var kinds = new[]
            {
                (PersonalMacroKind.SendPrompt, "Send Prompt"),
                (PersonalMacroKind.OpenPlace, "Open App Page"),
                (PersonalMacroKind.OpenFolder, "Open Local Folder"),
                (PersonalMacroKind.LaunchApp, "Launch Local App"),
                (PersonalMacroKind.RunScript, "Run Local Script"),
            };
            foreach (var (_, lbl) in kinds) kindBox.Items.Add(lbl);
            kindBox.SelectedIndex = 0;

            var payloadBox = new TextBox
            {
                PlaceholderText = "Prompt text, place id (e.g. briefs, self-improvement, local-models), or full local path",
                AcceptsReturn = false,
            };
            var addMacroBtn = new Button
            {
                Content = "Add Macro",
                Style = ThemeBrushes.Res<Style>("AccentButtonStyle"),
            };
            addMacroBtn.Click += (_, _) =>
            {
                if (string.IsNullOrWhiteSpace(nameBox.Text) || string.IsNullOrWhiteSpace(payloadBox.Text))
                {
                    feedback = "Enter both a macro name and a prompt/path.";
                    Draw();
                    return;
                }
                var k = kinds[Math.Clamp(kindBox.SelectedIndex, 0, kinds.Length - 1)].Item1;
                Macros.Save(new PersonalMacro("", nameBox.Text, k, payloadBox.Text));
                feedback = $"Saved macro \"{nameBox.Text.Trim()}\".";
                Draw();
            };

            var addMacroCard = new StackPanel
            {
                Spacing = 8,
                Padding = new Thickness(14, 12, 14, 12),
                Children =
                {
                    new TextBlock { Text = "New Macro", FontSize = 13.5, FontWeight = FontWeights.SemiBold },
                    new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { nameBox, kindBox } },
                    payloadBox,
                    addMacroBtn,
                },
            };

            // Multi-window layouts section
            var layoutRows = new List<UIElement>();
            var savedLayouts = Layouts.List();
            if (savedLayouts.Count == 0)
            {
                layoutRows.Add(new TextBlock
                {
                    Text = "No saved layouts yet. Arrange your main window, tear-off place windows, and corner widget, then save below.",
                    FontSize = 12.5,
                    Margin = new Thickness(14, 12, 14, 12),
                    TextWrapping = TextWrapping.Wrap,
                    Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                });
            }
            else
            {
                foreach (var l in savedLayouts)
                {
                    var lay = l;
                    var applyBtn = new Button
                    {
                        Content = "Restore",
                        FontSize = 12,
                        Style = ThemeBrushes.Res<Style>("AccentButtonStyle"),
                    };
                    applyBtn.Click += (_, _) =>
                    {
                        RestoreLayout(lay);
                        feedback = $"Restored layout \"{lay.Name}\".";
                        Draw();
                    };
                    var delBtn = new Button { Content = "Delete", FontSize = 12 };
                    delBtn.Click += (_, _) =>
                    {
                        Layouts.Delete(lay.Id);
                        Draw();
                    };

                    var desc = $"{lay.MainWidth}×{lay.MainHeight} · {lay.PlaceWindows.Count} pop-out window{(lay.PlaceWindows.Count == 1 ? "" : "s")}"
                        + (lay.CornerWidgetOpen ? " · Corner widget on" : "");
                    layoutRows.Add(Kit.Row(
                        "\uE737",
                        lay.Name,
                        desc,
                        new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { applyBtn, delBtn } },
                        $"row:layout:{lay.Id}"));
                }
            }

            var layoutNameBox = new TextBox { PlaceholderText = "Layout name (e.g. Daily Focus, Coding Desk)", MinWidth = 220 };
            var saveLayoutBtn = new Button
            {
                Content = "Save Current Layout",
                Style = ThemeBrushes.Res<Style>("AccentButtonStyle"),
            };
            saveLayoutBtn.Click += (_, _) =>
            {
                var name = layoutNameBox.Text.Trim();
                if (name.Length == 0)
                {
                    feedback = "Enter a name for the layout.";
                    Draw();
                    return;
                }
                if (CaptureCurrentLayout(name) is { } captured)
                {
                    Layouts.Save(captured);
                    feedback = $"Saved layout \"{captured.Name}\".";
                    Draw();
                }
            };
            var saveLayoutRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 8,
                Padding = new Thickness(14, 12, 14, 12),
                Children = { layoutNameBox, saveLayoutBtn },
            };

            var feedbackBanner = !string.IsNullOrWhiteSpace(feedback)
                ? new InfoBar { IsOpen = true, IsClosable = true, Severity = InfoBarSeverity.Informational, Message = feedback }
                : null;

            host.Content = Kit.Page(
                feedbackBanner,
                Kit.Section("Prompt Macros & Local Actions", null, [.. macroRows, addMacroCard]),
                Kit.Section("Saved Window Layouts", "Captures your main window frame, any open tear-off Place windows, and whether the Limen Corner Widget is pinned.", [.. layoutRows, saveLayoutRow]));
        }

        host.Unloaded += (_, _) => disposed = true;
        Draw();
        return host;
    }

    public static async Task<string> ExecuteMacroAsync(PersonalMacro macro)
    {
        try
        {
            switch (macro.Kind)
            {
                case PersonalMacroKind.SendPrompt:
                {
                    var client = AppState.Client;
                    if (client == null) return "Connect to a gateway first.";
                    var bots = client.Bots ?? [];
                    var bot = !string.IsNullOrWhiteSpace(macro.BotProfile)
                        ? bots.FirstOrDefault(b => string.Equals(b.Name, macro.BotProfile, StringComparison.OrdinalIgnoreCase))
                        : bots.FirstOrDefault(b => b.IsDefault) ?? bots.FirstOrDefault();
                    if (bot == null) return "No bot available to receive this macro.";
                    var chatId = await client.BotChatIdAsync(bot);
                    if (QuickActionsFeature.FindOpenChat(bot.Name, chatId) is { } openChat)
                    {
                        await openChat.Session.SendAsync(macro.Payload);
                    }
                    else
                    {
                        await using var session = client.OpenChat(bot.Name, chatId, bot.DisplayName);
                        await session.OpenAsync();
                        await session.SendAsync(macro.Payload);
                    }
                    return $"Sent \"{macro.Name}\" to {bot.DisplayName}.";
                }

                case PersonalMacroKind.OpenPlace:
                    App.Window?.SummonToFront();
                    Navigator.Open(macro.Payload.Trim());
                    return $"Opened {macro.Payload.Trim()}.";

                case PersonalMacroKind.OpenFolder:
                case PersonalMacroKind.LaunchApp:
                case PersonalMacroKind.RunScript:
                {
                    var target = macro.Payload.Trim().Trim('"');
                    Process.Start(new ProcessStartInfo(target) { UseShellExecute = true });
                    return $"Launched {macro.Name}.";
                }

                case PersonalMacroKind.Chain:
                {
                    var all = Macros.List().ToDictionary(x => x.Id, StringComparer.Ordinal);
                    var ran = 0;
                    foreach (var stepId in macro.ChainMacroIds ?? [])
                    {
                        if (all.TryGetValue(stepId, out var step) && step.Kind != PersonalMacroKind.Chain)
                        {
                            await ExecuteMacroAsync(step);
                            ran++;
                        }
                    }
                    return $"Ran {ran} macro step{(ran == 1 ? "" : "s")}.";
                }

                default:
                    return "Unknown macro kind.";
            }
        }
        catch (Exception ex)
        {
            AppLog.Error("macros", ex);
            return $"Couldn't run \"{macro.Name}\": {ex.Message}";
        }
    }

    private static SavedWindowLayout? CaptureCurrentLayout(string name)
    {
        var main = App.Window;
        if (main == null) return null;
        var pos = main.AppWindow.Position;
        var size = main.AppWindow.Size;
        var places = PlaceWindow.SnapshotOpen();
        return new SavedWindowLayout(
            Id: "",
            Name: name,
            MainX: pos.X,
            MainY: pos.Y,
            MainWidth: size.Width,
            MainHeight: size.Height,
            CornerWidgetOpen: CornerWidgetWindow.IsVisible,
            PlaceWindows: places,
            SavedAt: DateTimeOffset.UtcNow);
    }

    private static void RestoreLayout(SavedWindowLayout layout)
    {
        if (App.Window is { } main)
        {
            main.AppWindow.MoveAndResize(new RectInt32(layout.MainX, layout.MainY, layout.MainWidth, layout.MainHeight));
            main.SummonToFront();
        }
        foreach (var pw in layout.PlaceWindows)
            PlaceWindow.OpenWithFrame(pw.PlaceId, pw.X, pw.Y, pw.Width, pw.Height);
        if (layout.CornerWidgetOpen)
            CornerWidgetWindow.Show();
    }

    private static string GlyphFor(PersonalMacroKind kind) => kind switch
    {
        PersonalMacroKind.SendPrompt => "\uE8BD",
        PersonalMacroKind.OpenPlace => "\uE8A7",
        PersonalMacroKind.OpenFolder => "\uE8B7",
        PersonalMacroKind.LaunchApp => "\uE756",
        PersonalMacroKind.RunScript => "\uE756",
        PersonalMacroKind.Chain => "\uE71B",
        _ => "\uE735",
    };

    private static string LabelFor(PersonalMacroKind kind) => kind switch
    {
        PersonalMacroKind.SendPrompt => "Prompt",
        PersonalMacroKind.OpenPlace => "App Page",
        PersonalMacroKind.OpenFolder => "Folder",
        PersonalMacroKind.LaunchApp => "App",
        PersonalMacroKind.RunScript => "Script",
        PersonalMacroKind.Chain => "Chain",
        _ => "Action",
    };
}
