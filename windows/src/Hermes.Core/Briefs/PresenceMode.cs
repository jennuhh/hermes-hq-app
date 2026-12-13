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
        IEnumerable<string>? whitelist = null,
        string? tidyBeforeMessageId = null,
        string? tidyCutoffLabel = null,
        bool revealArchived = false,
        IReadOnlySet<string>? expandedFoldRuns = null)
    {
        var visible = new List<ChatMessage>(rawMessages.Count);
        var routedBriefs = new List<(ChatMessage, ParsedBrief)>();
        var hiddenCount = 0;
        var firstHiddenInsertIndex = -1;
        var lastTriggerWasNonHuman = false;

        for (var i = 0; i < rawMessages.Count; i++)
        {
            var m = rawMessages[i];
            // 1. Check cron output marker first.
            if (BriefParser.TryParse(m.Text) is { } parsed)
            {
                lastTriggerWasNonHuman = true;
                if (!BriefWhitelist.IsWhitelisted(parsed.JobName, whitelist))
                {
                    var assistantReply = FindFollowingAssistantBrief(rawMessages, i);
                    if (assistantReply.Length > 0
                        && (string.IsNullOrWhiteSpace(parsed.Body) || assistantReply.Length > parsed.Body.Length))
                    {
                        parsed = parsed with { Body = assistantReply };
                    }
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

        // 3. Apply "Tidy From Here" archive divider without mutating raw messages.
        var foldStartIndex = 0;
        if (!string.IsNullOrEmpty(tidyBeforeMessageId))
        {
            var cutIdx = visible.FindIndex(m => string.Equals(m.Id, tidyBeforeMessageId, StringComparison.Ordinal));
            if (cutIdx >= 0)
            {
                var archivedCount = 0;
                for (var i = 0; i <= cutIdx; i++)
                {
                    if (visible[i].Id != PresenceMode.DividerMessageId)
                        archivedCount++;
                }
                if (archivedCount > 0)
                {
                    var archiveDivider = new ChatMessage(
                        Id: MainChatDeclutter.ArchiveDividerMessageId,
                        Role: Role.System,
                        Parts: [new ArchiveDividerPart(scope, archivedCount, tidyCutoffLabel ?? "earlier", revealArchived)]);
                    if (!revealArchived)
                    {
                        visible.RemoveRange(0, cutIdx + 1);
                        visible.Insert(0, archiveDivider);
                        foldStartIndex = 1;
                    }
                    else
                    {
                        visible.Insert(cutIdx + 1, archiveDivider);
                        foldStartIndex = 0;
                    }
                }
            }
        }

        // 4. Fold consecutive system/task-notification runs into compact inline chips when Presence Mode is OFF.
        if (!presenceMode && foldStartIndex < visible.Count)
        {
            var folded = new List<ChatMessage>(visible.Count);
            for (var k = 0; k < foldStartIndex; k++) folded.Add(visible[k]);

            var idx = foldStartIndex;
            while (idx < visible.Count)
            {
                var cur = visible[idx];
                if (!IsFoldableDeclutterNotice(cur))
                {
                    folded.Add(cur);
                    idx++;
                    continue;
                }

                var runEnd = idx + 1;
                while (runEnd < visible.Count && IsFoldableDeclutterNotice(visible[runEnd]))
                    runEnd++;

                var runCount = runEnd - idx;
                var anyTaskNote = false;
                var allTaskNotes = true;
                for (var j = idx; j < runEnd; j++)
                {
                    if (IsTaskNotificationText(visible[j].Text)) anyTaskNote = true;
                    else allTaskNotes = false;
                }

                if (runCount >= 2 || (runCount == 1 && allTaskNotes))
                {
                    var runKey = $"{MainChatDeclutter.FoldRunMessagePrefix}{cur.Id}";
                    var isExpanded = expandedFoldRuns != null && expandedFoldRuns.Contains(runKey);
                    var summary = allTaskNotes
                        ? (runCount == 1 ? "1 task notification" : $"{runCount} task notifications")
                        : anyTaskNote
                            ? $"{runCount} system & task notices"
                            : $"{runCount} system notices";
                    folded.Add(new ChatMessage(
                        Id: runKey,
                        Role: Role.System,
                        Parts: [new FoldedRunPart(scope, runKey, runCount, summary, isExpanded)],
                        Timestamp: cur.Timestamp));
                    if (isExpanded)
                    {
                        for (var j = idx; j < runEnd; j++) folded.Add(visible[j]);
                    }
                }
                else
                {
                    for (var j = idx; j < runEnd; j++) folded.Add(visible[j]);
                }

                idx = runEnd;
            }
            visible = folded;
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
            || trimmed.StartsWith("Cronjob Response: ", StringComparison.Ordinal)
            || IsTaskNotificationText(trimmed);
    }

    private static bool IsFoldableDeclutterNotice(ChatMessage m)
    {
        if (m.Parts is [SystemTurnsDividerPart] or [ArchiveDividerPart] or [FoldedRunPart]) return false;
        if (m.Role == Role.System)
            return m.Error == null
                && m.ContentRefusedNotice == null
                && m.PluginCard == null
                && !m.Id.StartsWith(ProviderWait.NoticeIdPrefix, StringComparison.Ordinal)
                && !m.Parts.Any(p => p is SlashOutputPart or SideResultPart);
        if (m.Role == Role.User)
            return IsTaskNotificationText(m.Text);
        return false;
    }

    private static bool IsTaskNotificationText(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return false;
        var trimmed = text.TrimStart();
        return trimmed.StartsWith("[Task notification", StringComparison.OrdinalIgnoreCase)
            || trimmed.StartsWith("[Task update", StringComparison.OrdinalIgnoreCase)
            || trimmed.StartsWith("Task opened:", StringComparison.OrdinalIgnoreCase)
            || trimmed.StartsWith("Task notification:", StringComparison.OrdinalIgnoreCase);
    }

    private static string FindFollowingAssistantBrief(IReadOnlyList<ChatMessage> messages, int triggerIndex)
    {
        List<string>? parts = null;
        for (var j = triggerIndex + 1; j < messages.Count; j++)
        {
            var next = messages[j];
            if (next.Role == Role.User || BriefParser.TryParse(next.Text) != null) break;
            if (next.Role == Role.Assistant)
            {
                var trimmed = next.Text.Trim();
                if (trimmed.Length > 0 && !TimelineNotes.IsSilentWords(trimmed))
                {
                    parts ??= [];
                    parts.Add(trimmed);
                }
            }
        }
        return parts is { Count: > 0 } ? string.Join("\n\n", parts) : "";
    }
}
