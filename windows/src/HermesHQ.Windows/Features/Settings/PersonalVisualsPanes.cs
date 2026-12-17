using Hermes.Core.Model;
using Hermes.Core.Settings;
using HermesHQ.Features.Heads;
using HermesHQ.Services;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Windows.Storage.Pickers;

namespace HermesHQ.Features.Settings;

/// Settings › Appearance › Bot Themes & Avatars:
/// per-bot chat backdrop preset (Pastel Ombré, Classic, Solids) and local animated GIF/WebP/image avatars.
internal static class BotStylesPane
{
    public static FrameworkElement Make()
    {
        var host = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var disposed = false;

        void Draw()
        {
            if (disposed) return;
            var bots = (AppState.Client?.Bots ?? [])
                .Select(b => (Bot: (Bot?)b, Name: b.Name, DisplayName: b.DisplayName))
                .ToList();
            if (bots.Count == 0)
                bots.Add((null, "default", "Default Bot"));

            var presets = new List<(string Label, string? Id)> { ("Default (inherit chat backdrop)", null) };
            foreach (var p in BackdropCatalog.Ombre)
                presets.Add(($"Pastel Ombré · {p.Label}", p.Id));
            foreach (var p in BackdropCatalog.Classic)
                presets.Add(($"Classic · {p.Label}", p.Id));
            foreach (var p in BackdropCatalog.Solids)
                presets.Add(($"Solid · {p.Label}", p.Id));

            var rows = new List<UIElement>(bots.Count);
            foreach (var bot in bots)
            {
                var profile = bot.Name;
                var style = BackdropPainter.BotVisuals.Get(profile);
                var hasAvatar = BackdropPainter.ResolveBotAvatarPath(profile) != null;

                var face = new HeadFace(bot.Bot, profile, 42);
                var nameBlock = new TextBlock
                {
                    Text = bot.DisplayName,
                    FontSize = 14,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeBrushes.Get("TextFillColorPrimaryBrush"),
                };

                var avatarTag = hasAvatar
                    ? (BotVisualPrefs.IsAnimatedAvatar(style.CustomAvatarFileName) ? "Animated avatar active" : "Custom avatar active")
                    : "Default avatar";
                var backdropLabel = style.BackdropPresetId != null
                    ? (BackdropCatalog.Find(style.BackdropPresetId)?.Label ?? style.BackdropPresetId)
                    : "Default backdrop";
                var subBlock = new TextBlock
                {
                    Text = $"{backdropLabel} · {avatarTag}",
                    FontSize = 12,
                    Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
                };

                var topRow = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 12,
                    VerticalAlignment = VerticalAlignment.Center,
                    Children =
                    {
                        face,
                        new StackPanel
                        {
                            Spacing = 2,
                            VerticalAlignment = VerticalAlignment.Center,
                            Children = { nameBlock, subBlock },
                        },
                    },
                };

                var picker = new ComboBox
                {
                    MinWidth = 220,
                    MaxWidth = 300,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                AutomationProperties.SetName(picker, $"{bot.DisplayName} chat backdrop");
                var selectedIdx = 0;
                for (var i = 0; i < presets.Count; i++)
                {
                    picker.Items.Add(presets[i].Label);
                    if (string.Equals(presets[i].Id, style.BackdropPresetId, StringComparison.OrdinalIgnoreCase))
                        selectedIdx = i;
                }
                picker.SelectedIndex = selectedIdx;
                picker.SelectionChanged += (_, _) =>
                {
                    if (picker.SelectedIndex < 0 || picker.SelectedIndex >= presets.Count) return;
                    var chosen = presets[picker.SelectedIndex].Id;
                    if (string.Equals(chosen, BackdropPainter.BotVisuals.Get(profile).BackdropPresetId, StringComparison.OrdinalIgnoreCase))
                        return;
                    BackdropPainter.BotVisuals.SetBackdropPreset(profile, chosen);
                    Draw();
                };

                var pickAvatarBtn = new Button
                {
                    Content = hasAvatar ? "Change Avatar…" : "Set GIF / Image…",
                    FontSize = 12,
                };
                pickAvatarBtn.Click += async (_, _) =>
                {
                    await PickBotAvatarAsync(profile);
                    if (!disposed) Draw();
                };

                var resetBtn = new Button
                {
                    Content = "Reset",
                    FontSize = 12,
                    IsEnabled = !style.IsDefault,
                };
                resetBtn.Click += (_, _) =>
                {
                    DeleteOldAvatarFile(BackdropPainter.BotVisuals.Get(profile).CustomAvatarFileName);
                    BackdropPainter.BotVisuals.ResetBot(profile);
                    Draw();
                };

                var controls = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    Margin = new Thickness(54, 4, 0, 0),
                    Children = { picker, pickAvatarBtn, resetBtn },
                };

                var card = new StackPanel
                {
                    Spacing = 6,
                    Padding = new Thickness(14, 12, 14, 12),
                    Children = { topRow, controls },
                };
                rows.Add(card);
            }

            host.Content = Kit.Page(
                Kit.Section(
                    BotVisualPrefs.Title,
                    "Give each bot its own Pastel Ombré chat backdrop and a custom static or animated GIF/WebP avatar. Switching to that bot's chat automatically applies its backdrop.",
                    [.. rows]));
        }

        void OnChanged(string _) => host.DispatcherQueue?.TryEnqueue(Draw);
        BotVisualPrefs.Changed += OnChanged;
        host.Unloaded += (_, _) =>
        {
            disposed = true;
            BotVisualPrefs.Changed -= OnChanged;
        };

        Draw();
        return host;
    }

    private static async Task PickBotAvatarAsync(string profile)
    {
        var window = App.Window;
        if (window == null) return;
        try
        {
            var picker = new FileOpenPicker(window.AppWindow.Id)
            {
                ViewMode = PickerViewMode.Thumbnail,
                SuggestedStartLocation = PickerLocationId.PicturesLibrary,
            };
            picker.FileTypeFilter.Add(".gif");
            picker.FileTypeFilter.Add(".webp");
            picker.FileTypeFilter.Add(".png");
            picker.FileTypeFilter.Add(".jpg");
            picker.FileTypeFilter.Add(".jpeg");

            var picked = await picker.PickSingleFileAsync();
            if (picked == null || string.IsNullOrWhiteSpace(picked.Path) || !File.Exists(picked.Path))
                return;
            if (!BotVisualPrefs.IsSupportedAvatarExtension(picked.Path))
                return;

            Directory.CreateDirectory(BackdropPainter.BotAvatarFolder);
            var ext = Path.GetExtension(picked.Path).ToLowerInvariant();
            var safeProfile = string.Concat(profile.Select(c => char.IsLetterOrDigit(c) ? c : '_'));
            var destName = $"{safeProfile}-{Guid.NewGuid().ToString("N")[..8]}{ext}";
            var destPath = Path.Combine(BackdropPainter.BotAvatarFolder, destName);
            File.Copy(picked.Path, destPath, overwrite: true);

            var oldFile = BackdropPainter.BotVisuals.Get(profile).CustomAvatarFileName;
            BackdropPainter.BotVisuals.SetCustomAvatar(profile, destName);
            DeleteOldAvatarFile(oldFile);
        }
        catch (Exception ex)
        {
            AppLog.Error("bot-styles", ex);
        }
    }

    private static void DeleteOldAvatarFile(string? fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName)) return;
        try
        {
            var full = Path.Combine(BackdropPainter.BotAvatarFolder, Path.GetFileName(fileName));
            if (File.Exists(full)) File.Delete(full);
        }
        catch { }
    }
}

/// Settings › General › Custom Sound Packs:
/// volume slider + per-event custom .wav/.mp3/.m4a/.ogg/.flac audio cues with inline preview.
internal static class SoundPacksPane
{
    public static FrameworkElement Make()
    {
        var host = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var disposed = false;

        void Draw()
        {
            if (disposed) return;
            var prefs = SoundPackPlayer.Prefs;

            var volLabel = new TextBlock
            {
                Text = $"{prefs.Volume}%",
                FontSize = 12.5,
                Width = 40,
                TextAlignment = TextAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = ThemeBrushes.Get("TextFillColorSecondaryBrush"),
            };
            var slider = new Slider
            {
                Minimum = 0,
                Maximum = 100,
                Value = prefs.Volume,
                Width = 180,
                VerticalAlignment = VerticalAlignment.Center,
            };
            slider.ValueChanged += (_, e) =>
            {
                var v = (int)Math.Round(e.NewValue);
                volLabel.Text = $"{v}%";
                if (v != prefs.Volume) prefs.Volume = v;
            };
            var volumeRow = Kit.Row(
                "\uE767",
                "Sound Pack Volume",
                "Applies to both custom sound pack files and built-in completion cues.",
                new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    Children = { slider, volLabel },
                },
                "row:sound-pack-volume");

            var eventRows = new List<UIElement>();
            foreach (var info in SoundPackCatalog.All)
            {
                var evt = info.Event;
                var file = prefs.GetFileName(evt);
                var resolved = SoundPackPlayer.ResolveCustomSoundPath(evt);
                var statusLabel = resolved != null
                    ? Path.GetFileName(resolved)
                    : evt == SoundPackEvent.ReplyComplete ? "Built-in synth" : "Off";

                var previewBtn = new Button
                {
                    Content = new FontIcon { Glyph = "\uE768", FontSize = 13 },
                    Padding = new Thickness(8, 5, 8, 5),
                    IsEnabled = resolved != null || evt == SoundPackEvent.ReplyComplete,
                };
                ToolTipService.SetToolTip(previewBtn, $"Preview {info.Label}");
                AutomationProperties.SetName(previewBtn, $"Preview {info.Label}");
                previewBtn.Click += (_, _) =>
                {
                    if (resolved != null) SoundPackPlayer.PlayFile(resolved);
                    else if (evt == SoundPackEvent.ReplyComplete)
                        CompletionCue.Preview(new CompletionSoundPrefs(Transcript.FilePreferences.Shared).Variant);
                };

                var pickBtn = new Button
                {
                    Content = resolved != null ? "Change…" : "Choose File…",
                    FontSize = 12,
                };
                pickBtn.Click += async (_, _) =>
                {
                    await PickAudioFileAsync(evt);
                    if (!disposed) Draw();
                };

                var clearBtn = new Button
                {
                    Content = "Reset",
                    FontSize = 12,
                    IsEnabled = !string.IsNullOrWhiteSpace(file),
                };
                clearBtn.Click += (_, _) =>
                {
                    DeleteOldSoundFile(file);
                    prefs.SetFileName(evt, null);
                    Draw();
                };

                var trailing = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 6,
                    VerticalAlignment = VerticalAlignment.Center,
                    Children = { previewBtn, pickBtn, clearBtn },
                };

                eventRows.Add(Kit.Row(
                    "\uE8D6",
                    info.Label,
                    $"{info.Subtitle} Current: {statusLabel}",
                    trailing,
                    $"row:sound-pack:{info.Key}"));
            }

            var resetAll = Kit.Push("Reset All Custom Sounds", () =>
            {
                foreach (var info in SoundPackCatalog.All)
                    DeleteOldSoundFile(prefs.GetFileName(info.Event));
                prefs.ResetAll();
                Draw();
            }, destructive: true);
            resetAll.HorizontalAlignment = HorizontalAlignment.Center;
            var resetWrap = new StackPanel { Padding = new Thickness(14, 10, 14, 10), Children = { resetAll } };

            host.Content = Kit.Page(
                Kit.Section("Volume", null, volumeRow),
                Kit.Section("Events", "Pick any local .wav, .mp3, .m4a, .ogg, or .flac file. Files are copied into your local Hermes HQ folder so they keep playing even if you move the original.", [.. eventRows]),
                Kit.Section(null, null, resetWrap));
        }

        void OnChanged() => host.DispatcherQueue?.TryEnqueue(Draw);
        SoundPackPrefs.Changed += OnChanged;
        host.Unloaded += (_, _) =>
        {
            disposed = true;
            SoundPackPrefs.Changed -= OnChanged;
        };

        Draw();
        return host;
    }

    private static async Task PickAudioFileAsync(SoundPackEvent evt)
    {
        var window = App.Window;
        if (window == null) return;
        try
        {
            var picker = new FileOpenPicker(window.AppWindow.Id)
            {
                ViewMode = PickerViewMode.List,
                SuggestedStartLocation = PickerLocationId.MusicLibrary,
            };
            picker.FileTypeFilter.Add(".wav");
            picker.FileTypeFilter.Add(".mp3");
            picker.FileTypeFilter.Add(".m4a");
            picker.FileTypeFilter.Add(".ogg");
            picker.FileTypeFilter.Add(".flac");

            var picked = await picker.PickSingleFileAsync();
            if (picked == null || string.IsNullOrWhiteSpace(picked.Path) || !File.Exists(picked.Path))
                return;
            if (!SoundPackCatalog.IsSupportedAudioExtension(picked.Path))
                return;

            Directory.CreateDirectory(SoundPackPlayer.SoundsFolder);
            var ext = Path.GetExtension(picked.Path).ToLowerInvariant();
            var key = SoundPackCatalog.Info(evt).Key;
            var destName = $"{key}-{Guid.NewGuid().ToString("N")[..8]}{ext}";
            var destPath = Path.Combine(SoundPackPlayer.SoundsFolder, destName);
            File.Copy(picked.Path, destPath, overwrite: true);

            var oldFile = SoundPackPlayer.Prefs.GetFileName(evt);
            SoundPackPlayer.Prefs.SetFileName(evt, destName);
            DeleteOldSoundFile(oldFile);
            SoundPackPlayer.PlayFile(destPath);
        }
        catch (Exception ex)
        {
            AppLog.Error("sound-packs", ex);
        }
    }

    private static void DeleteOldSoundFile(string? fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName)) return;
        try
        {
            var full = Path.Combine(SoundPackPlayer.SoundsFolder, Path.GetFileName(fileName));
            if (File.Exists(full)) File.Delete(full);
        }
        catch { }
    }
}
