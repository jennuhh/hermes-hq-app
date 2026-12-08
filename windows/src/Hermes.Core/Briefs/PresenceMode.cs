using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Model;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Briefs;

/// Synthetic chat part rendered as a single divider row when Presence Mode is ON.
public sealed record SystemTurnsDividerPart(string Scope, int HiddenCount, bool Expanded) : ChatPart
{
    public string Label => Expanded
        ? $"{HiddenCount} system {(HiddenCount == 1 ? "turn" : "turns")} shown · hide"
        : $"{HiddenCount} system {(HiddenCount == 1 ? "turn" : "turns")} hidden · show";
}

/// Persisted local toggle for Presence Mode in Bot Chat.
/// ON: all non-human messages (cron output + system/agent-session turns) collapse behind a single divider row.
/// OFF: normal transcript (non-whitelisted cron output still routes to Briefs).
public static class PresenceMode
{
    public const string PreferenceKey = "hq.chat.presenceMode";
    public const string DividerMessageId = "local-presence-divider";

    public static IPreferences? Store { get; set; }
    public static event Action? Changed;
    public static event Action<string>? DividerToggleRequested;

    public static bool IsEnabled
    {
        get => Store?.Get(PreferenceKey) == "true";
        set
        {
            if (IsEnabled == value) return;
            Store?.Set(PreferenceKey, value ? "true" : null);
            Changed?.Invoke();
        }
    }

    public static void RequestToggleDivider(string scope) => DividerToggleRequested?.Invoke(scope);
}

/// Result of projecting a ChatSession's raw messages for main-chat display and Briefs routing.
public sealed record TranscriptProjection(
    IReadOnlyList<ChatMessage> VisibleMessages,
    IReadOnlyList<(ChatMessage Message, ParsedBrief Brief)> RoutedBriefs,
    int HiddenSystemTurnCount);

/// Pure projection from raw `ChatSession.Messages` to the main chat's visible messages and Briefs entries.
/// Never mutates the underlying session messages, so toggling Presence Mode never loses or duplicates messages.
public static class TranscriptFilter
{
    public static TranscriptProjection Project(
        IReadOnlyList<ChatMessage> rawMessages,
        string scope,
        bool presenceMode,
        bool revealSystemTurns,
        IEnumerable<string>? whitelist = null)
    {
        var visible = new List<ChatMessage>(rawMessages.Count);
        var routedBriefs = new List<(ChatMessage, ParsedBrief)>();
        var hiddenCount = 0;
        var firstHiddenInsertIndex = -1;
        var lastTriggerWasNonHuman = false;

        foreach (var m in rawMessages)
        {
            // 1. Check cron output marker first.
            if (BriefParser.TryParse(m.Text) is { } parsed)
            {
                lastTriggerWasNonHuman = true;
                if (!BriefWhitelist.IsWhitelisted(parsed.JobName, whitelist))
                {
                    routedBriefs.Add((m, parsed));
                    continue; // Never appears in main chat.
                }

                // Whitelisted cron job (e.g. "Proactivity"): stays in main chat normally;
                // collapsed under Presence Mode ON unless expanded.
                if (presenceMode)
                {
                    hiddenCount++;
                    if (firstHiddenInsertIndex < 0) firstHiddenInsertIndex = visible.Count;
                    if (revealSystemTurns) visible.Add(m);
                }
                else
                {
                    visible.Add(m);
                }
                continue;
            }

            // 2. Classify non-cron messages into human vs non-human (system / agent-session turns).
            var isNonHuman = ClassifyNonHuman(m, ref lastTriggerWasNonHuman);
            if (!isNonHuman || !presenceMode)
            {
                visible.Add(m);
                continue;
            }

            hiddenCount++;
            if (firstHiddenInsertIndex < 0) firstHiddenInsertIndex = visible.Count;
            if (revealSystemTurns) visible.Add(m);
        }

        if (presenceMode && hiddenCount > 0)
        {
            var insertAt = firstHiddenInsertIndex >= 0 ? firstHiddenInsertIndex : 0;
            var divider = new ChatMessage(
                Id: PresenceMode.DividerMessageId,
                Role: Role.System,
                Parts: [new SystemTurnsDividerPart(scope, hiddenCount, revealSystemTurns)]);
            visible.Insert(insertAt, divider);
        }

        return new TranscriptProjection(visible, routedBriefs, hiddenCount);
    }

    private static bool ClassifyNonHuman(ChatMessage m, ref bool lastTriggerWasNonHuman)
    {
        switch (m.Role)
        {
            case Role.User:
                if (m.Sender != null || m.ReplyToOurDM || m.Job != null || IsSystemInjectedUserText(m.Text))
                {
                    lastTriggerWasNonHuman = true;
                    return true;
                }
                lastTriggerWasNonHuman = false;
                return false;

            case Role.System:
                // Keep user-facing send/turn error cards, safety refusal notices, provider-fallback notices,
                // and user-invoked slash/side outputs visible without flipping the following assistant reply
                // into a non-human turn.
                if (m.Error != null
                    || m.ContentRefusedNotice != null
                    || m.Id.StartsWith(ProviderWait.NoticeIdPrefix, StringComparison.Ordinal)
                    || m.Parts.Any(p => p is SlashOutputPart or SideResultPart))
                    return false;
                // System notices / wakes / delegations / plugin cards from non-human turns.
                if (m.Job != null || m.PluginCard == null || lastTriggerWasNonHuman)
                {
                    if (m.PluginCard == null) lastTriggerWasNonHuman = true;
                    return true;
                }
                return false;

            case Role.Assistant:
                // Assistant turns triggered by a cron/system/non-human event are agent-session turns.
                if (lastTriggerWasNonHuman || m.Job != null)
                    return true;
                return false;

            default:
                return false;
        }
    }

    private static bool IsSystemInjectedUserText(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return false;
        var trimmed = text.TrimStart();
        return trimmed.StartsWith("[IMPORTANT:", StringComparison.Ordinal)
            || trimmed.StartsWith("[ASYNC DELEGATION", StringComparison.Ordinal)
            || trimmed.StartsWith("[System:", StringComparison.Ordinal)
            || trimmed.StartsWith("[Cron delivery: ", StringComparison.Ordinal)
            || trimmed.StartsWith("Cronjob Response: ", StringComparison.Ordinal);
    }
}
