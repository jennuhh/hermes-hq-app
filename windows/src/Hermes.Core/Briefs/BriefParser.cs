using System.Diagnostics.CodeAnalysis;
using Hermes.Core.Model;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Briefs;

/// Parsed result of a cron output message delivered into Bot Chat.
public sealed record ParsedBrief(string JobName, string Body);

/// Matches cron job deliveries by the leading `[Cronjob "` marker prefix, parsing the job name
/// from between the first two double quotes and stripping the marker header from the body.
public static class BriefParser
{
    public const string MarkerPrefix = "[Cronjob \"";

    private static readonly TranscriptRx JobIdLine = new(@"^\(job_id: [^)\n]*\)[ \t]*\r?\n");
    private static readonly TranscriptRx RuleLine = new(@"^-{3,}[ \t]*\r?\n");
    private static readonly TranscriptRx FooterLine = new(@"\r?\n+(?:To stop or manage this job, send me a new message[^\n]*|Note: The agent cannot see this message[^\n]*)\s*$");

    /// Returns true if the text starts with the cronjob marker prefix and contains a valid quoted job name.
    public static bool IsCronOutput(string? text) => TryParse(text) != null;

    /// Returns true if the message's text is classified as cron output.
    public static bool IsCronOutput(ChatMessage message) => TryParse(message.Text) != null;

    /// Parses a cron output message. Matches the leading `[Cronjob "` prefix (ignoring leading whitespace),
    /// extracts the job name between the first two double quotes, and strips the marker line from the body.
    public static ParsedBrief? TryParse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var trimmed = text.TrimStart();
        if (!trimmed.StartsWith(MarkerPrefix, StringComparison.Ordinal))
        {
            if (CronDeliveries.Parse(trimmed) is { } delivery)
            {
                var job = delivery.Job.Trim();
                if (job.Length == 0 || job.Contains('\n') || job.Contains('\r')) return null;
                var cleaned = CronDeliveries.WithoutJobLead(delivery.Body, job);
                return new ParsedBrief(job, cleaned);
            }
            return null;
        }

        var nameStart = MarkerPrefix.Length;
        var nameEnd = trimmed.IndexOf('"', nameStart);
        if (nameEnd <= nameStart) return null;

        var jobName = trimmed[nameStart..nameEnd].Trim();
        if (jobName.Length == 0 || jobName.Contains('\n') || jobName.Contains('\r')) return null;

        var afterQuote = nameEnd + 1;
        var closeBracket = trimmed.IndexOf(']', afterQuote);
        string body;
        if (closeBracket >= 0)
        {
            body = trimmed[(closeBracket + 1)..];
        }
        else
        {
            var newline = trimmed.IndexOf('\n', afterQuote);
            body = newline >= 0 ? trimmed[(newline + 1)..] : "";
        }

        body = body.TrimStart('\r', '\n', ' ', '\t');
        body = JobIdLine.Replace(body, "");
        body = RuleLine.Replace(body, "");
        body = FooterLine.Replace("\n" + body, "");
        body = body.Trim();
        body = CronDeliveries.WithoutJobLead(body, jobName);

        return new ParsedBrief(jobName, body);
    }

    /// Extracts the response body from a cron run markdown document (`## Response`, falling back to `## Error` or
    /// `## Script Error`, or `JobWords.RunDocumentFirst`).
    public static string ExtractResponseFromRunDocument(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return "";

        var response = ExtractMarkdownSection(text, "Response");
        if (!string.IsNullOrWhiteSpace(response)) return response;

        var error = ExtractMarkdownSection(text, "Error");
        if (!string.IsNullOrWhiteSpace(error)) return error;

        var scriptError = ExtractMarkdownSection(text, "Script Error");
        if (!string.IsNullOrWhiteSpace(scriptError)) return scriptError;

        return Hermes.Core.Jobs.JobWords.RunDocumentFirst(text).Trim();
    }

    /// Finds the last non-empty, non-silent assistant message in a session transcript.
    public static string ExtractAssistantBrief(IReadOnlyList<ChatMessage> messages)
    {
        for (var i = messages.Count - 1; i >= 0; i--)
        {
            if (messages[i].Role != Role.Assistant) continue;
            var trimmed = messages[i].Text.Trim();
            if (trimmed.Length > 0 && !TimelineNotes.IsSilentWords(trimmed))
                return trimmed;
        }
        return "";
    }

    private static string? ExtractMarkdownSection(string text, string headingTitle)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n');
        var target = "## " + headingTitle;
        var start = -1;
        for (var i = 0; i < lines.Length; i++)
        {
            if (string.Equals(lines[i].Trim(), target, StringComparison.OrdinalIgnoreCase))
            {
                start = i + 1;
                break;
            }
        }
        if (start < 0) return null;

        var end = lines.Length;
        for (var i = start; i < lines.Length; i++)
        {
            if (lines[i].StartsWith("## ", StringComparison.Ordinal))
            {
                end = i;
                break;
            }
        }
        return string.Join('\n', lines[start..end]).Trim();
    }
}

/// Whitelist of cron job names that stay in the main Bot Chat transcript instead of being routed to Briefs.
public static class BriefWhitelist
{
    /// Default whitelisted jobs. "Proactivity" must stay in main chat so its interactive turn
    /// renders task-deck cards inline.
    public static readonly IReadOnlyList<string> DefaultJobs = ["Proactivity"];

    public static bool IsWhitelisted(string? jobName, IEnumerable<string>? whitelist = null)
    {
        if (string.IsNullOrWhiteSpace(jobName)) return false;
        var target = jobName.Trim();
        foreach (var entry in whitelist ?? DefaultJobs)
        {
            if (!string.IsNullOrWhiteSpace(entry)
                && string.Equals(target, entry.Trim(), StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    /// True when the message is a cron delivery that should be routed to Briefs (not kept in main chat).
    public static bool ShouldRouteToBriefs(ChatMessage message, [NotNullWhen(true)] out ParsedBrief? parsed, IEnumerable<string>? whitelist = null)
    {
        if (BriefParser.TryParse(message.Text) is { } p && !IsWhitelisted(p.JobName, whitelist))
        {
            parsed = p;
            return true;
        }
        parsed = null;
        return false;
    }
}
