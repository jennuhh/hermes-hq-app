using System.Text.RegularExpressions;

namespace Hermes.Core.Chat;

/// App/Chat/ChatStarters.swift. Match whole words in this bot's introduction only. Neither its
/// description nor the project's path or another chat's text is ever interpolated into a draft.
public sealed record ChatStarter(string Title, string Glyph, string Draft)
{
    public const string Greeting = "Where should we start?";

    public static IReadOnlyList<ChatStarter> Suggestions(string bot, string? role, string? about, bool inProject)
    {
        var plan = new ChatStarter("Plan my day", "\uE9D5",
            "Help me plan today. Ask what’s on my list, then suggest what to tackle first and why.");
        var update = new ChatStarter("Draft a project update", "\uE715",
            "Help me write a short project update. Ask what changed, what’s blocked and what comes next.");
        var notes = new ChatStarter("Summarize my notes", "\uE8A5",
            "Summarize the notes I share into key decisions, open questions and next steps.");
        var compare = new ChatStarter("Compare my options", "\uE89F",
            "Help me compare my options. Ask what I’m choosing between and which tradeoffs matter most.");
        var words = Regex.Split($"{bot} {role} {about}", @"[^\p{L}]+").ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (words.Overlaps(["code", "coding", "developer", "engineering", "builds", "software"]))
            return [
                new("Review recent changes", "\uE943", "Review recent changes in this project. Flag possible regressions and missing tests. Leave the files unchanged."),
                new("Make a test plan", "\uE9D5", "Help me design a test plan for a change. Ask about the feature and the risks first."),
                new("Explain the code", "\uE8A5", "Walk me through the code I share. Explain the main flow, assumptions and edge cases.")
            ];
        if (inProject)
            return [
                new("Pick the next step", "\uE9D5", "Help me decide what to do next on this project. Ask what matters most and suggest a concrete first step."),
                new("Summarize this project", "\uE8B7", "Give me an overview of this project, its main files and what I should read first."),
                update
            ];
        if (words.Overlaps(["research", "researcher", "analysis", "analyst", "reading"]))
            return [compare, new("Check a claim", "\uE721", "Help me check a claim. Ask me for the claim and its source, then separate the evidence from assumptions."), notes];
        if (words.Overlaps(["notes", "meetings", "notetaker"]))
            return [notes, new("Find action items", "\uE9D5", "Turn the notes I share into action items. Include owners and dates only when the notes mention them."), update];
        if (words.Overlaps(["writing", "write", "writer", "editor", "email", "replies"]))
            return words.Contains("planning") ? [plan, update, notes]
                : [update, new("Polish a draft", "\uE70F", "Help me tighten a draft while keeping my voice. Ask me for the text and who will read it."), notes];
        return [plan, compare, notes];
    }
}

public enum StarterLayout { Off, Cards, Rows }

/// The free height excludes the title bar, composer, and shelf. A star row on each side
/// of the composer gives the intro and its controls equal space (App/Mac/MacChatStarters.swift).
public static class ChatStart
{
    public const double MaxWidth = 700;

    public static StarterLayout Layout(double width, double freeHeight, double textScale)
    {
        var scale = Math.Max(1, textScale);
        if (width < 270 * scale || freeHeight < 454 * scale) return StarterLayout.Off;
        if (Math.Min(MaxWidth, width) >= 588 * scale) return StarterLayout.Cards;
        return freeHeight >= 514 * scale ? StarterLayout.Rows : StarterLayout.Off;
    }

    public static bool CanOffer(ChatIntroMode mode, bool online, bool busy, bool waiting, bool queued, bool editable) =>
        mode.ShowsIntro() && online && !busy && !waiting && !queued && editable;

    // A press may outlive its button. Even whitespace is an existing draft.
    public static bool CanInsert(bool offered, string text, bool hasAttachment, bool preparing, bool voiceActive) =>
        offered && text.Length == 0 && !hasAttachment && !preparing && !voiceActive;
}
