namespace Hermes.Core.Insights;

/// Validates prompts sent from interactive HTML tiles (`window.hermes.send` / `data-hermes-send`) before
/// presenting confirmation or dispatching to the bot (SEC-H04 Windows / WUW-05).
/// Rejects empty/oversized prompts, control/bidi-spoofing characters, and Hermes HQ internal protocol/system prefixes.
public static class TilePromptPolicy
{
    public readonly record struct ValidationResult(bool Allowed, string? NormalizedPrompt = null, string? Error = null);

    private static readonly string[] ForbiddenLinePrefixes =
    [
        "[hermes hq",
        "(hermes hq:",
        "[system:",
        "[system]",
        "[system note:",
        "[runtime note:",
        "[proactivity",
        "<memory-context",
        "<system>",
        "<|system|>",
        "<|im_start|>",
    ];

    private static readonly string[] ForbiddenSubstrings =
    [
        "[hermes hq ",
        "[hermes hq:",
        "(hermes hq:",
        "[system:",
        "[system note:",
        "[runtime note:",
        "<memory-context",
        "<|system|>",
        "<|im_start|>",
    ];

    public static ValidationResult Validate(string? rawPrompt)
    {
        if (string.IsNullOrWhiteSpace(rawPrompt))
            return new(false, null, "empty");

        var trimmed = rawPrompt.Trim();
        if (trimmed.Length == 0)
            return new(false, null, "empty");

        if (trimmed.Length > TileWords.MaxIntentLength)
            return new(false, null, "too_long");

        foreach (var ch in trimmed)
        {
            if (IsForbiddenControlOrBidi(ch))
                return new(false, null, "forbidden");
        }

        foreach (var sub in ForbiddenSubstrings)
        {
            if (trimmed.Contains(sub, StringComparison.OrdinalIgnoreCase))
                return new(false, null, "forbidden");
        }

        var lines = trimmed.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries);
        foreach (var line in lines)
        {
            var t = line.TrimStart();
            foreach (var prefix in ForbiddenLinePrefixes)
            {
                if (t.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                    return new(false, null, "forbidden");
            }
        }

        return new(true, trimmed, null);
    }

    private static bool IsForbiddenControlOrBidi(char ch)
    {
        // Reject NUL and C0/C1 control chars except tab/LF/CR.
        if ((ch < 0x20 && ch is not ('\t' or '\n' or '\r')) || ch is >= '\u007F' and <= '\u009F')
            return true;
        // Reject Unicode directional overrides/isolates/marks that can spoof confirmation dialogs.
        return ch is '\u061C'
            or '\u200E' or '\u200F'
            or (>= '\u202A' and <= '\u202E')
            or (>= '\u2066' and <= '\u2069');
    }
}
