using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Settings;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace HermesHQ.Features.Composer;

/// The Send button's context menu in the main chat and in a thread. Each action sends once.
internal static class SendModeMenu
{
    public static bool Show(Button button, ChatSession session, string text, Action send)
    {
        if (!button.IsEnabled || session.Outgoing.EditingId != null) return false;
        var busy = session.Busy || session.ExternalWorking;
        var options = ComposerQueue.SendOptions(text, busy);
        if (options.Count == 0) return false;
        var chosen = ComposerQueue.PreferredMode;
        var alternate = ComposerQueue.Alternate(chosen);
        var menu = new MenuFlyout();
        foreach (var mode in options)
        {
            var action = new MenuFlyoutItem
            {
                Text = mode.ToString(),
                KeyboardAcceleratorTextOverride = mode == chosen ? "Enter" : mode == alternate ? "Ctrl+Enter" : "",
            };
            AutomationProperties.SetAutomationId(action, "composer.send." + mode.ToString().ToLowerInvariant());
            var detail = mode.Explanation(busy);
            AutomationProperties.SetHelpText(action, detail);
            ToolTipService.SetToolTip(action, detail);
            action.Click += (_, _) => session.Outgoing.WithSendMode(mode, send);
            menu.Items.Add(action);
        }
        menu.ShowAt(button);
        return true;
    }
}
