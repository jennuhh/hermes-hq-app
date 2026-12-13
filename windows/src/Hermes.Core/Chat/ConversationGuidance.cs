using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Composer;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Chat;

// Hermes replays api_content with its original row. Define the Auto tag once, then use
// only the tag for subsequent Auto prompts. Steer and Queue never opt in.
internal sealed class ConversationGuidance
{
    private const string Key = "hq.conversationGuidance.v2";
    private static readonly object Gate = new();
    private static readonly string? Note = ReadNote();
    private string? _accepted;
    private readonly Dictionary<string, string> _waiting = [];
    private readonly Queue<string> _starts = new();

    private static string? ReadNote()
    {
        using var stream = typeof(ConversationGuidance).Assembly.GetManifestResourceStream("Hermes.Core.Chat.ConversationGuidance.txt");
        if (stream == null) return null;
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd().Trim();
    }

    private static string[] Recent(IPreferences? store) => store?.Get(Key)?.Split('\n') ?? [];

    internal string? Apply(JsonObject prompt, string account, string profile, string session, IPreferences? store)
    {
        if (!ComposerQueue.IsAutoSubmission(prompt.Str("submission_id")) || prompt.ContainsKey("api_text")
            || prompt.Str("text") is not { } text || string.IsNullOrWhiteSpace(text)
            || SteerRule.IsSlashCommand(text.Trim()) || string.IsNullOrEmpty(Note)) return null;
        var scope = $"{Encoding.UTF8.GetByteCount(account)}:{account}{Encoding.UTF8.GetByteCount(profile)}:{profile}{session}";
        var receipt = Convert.ToBase64String(SHA256.HashData(Encoding.UTF8.GetBytes(scope)));
        bool seen;
        lock (Gate) seen = _accepted == receipt || Recent(store).Contains(receipt);
        var prefix = seen ? Note.Split('\n', 2)[0].TrimEnd() : Note;
        if (Encoding.UTF8.GetByteCount(text) + 2L + Encoding.UTF8.GetByteCount(prefix) > 1_000_000) return null;
        prompt["api_text"] = prefix + "\n\n" + text;
        return seen ? null : receipt;
    }

    internal void Accepted(string receipt, IPreferences? store, JsonNode result)
    {
        // The authority can return "queued" even when idle. Only a matching start confirms the note.
        if (result.Bool("voice_stopped") == true) return;
        var status = result.Str("status");
        lock (Gate)
        {
            if (status == "started" || (status == null && result.Int("user_row_id") > 0))
                RecordStart(receipt, store);
            else if (status == "queued" && result.Text("admission_id") is { } id)
            {
                if (_starts.Contains(id)) RecordStart(receipt, store);
                else
                {
                    _waiting[id] = receipt;
                    if (_waiting.Count > 32) _waiting.Remove(_waiting.Keys.First());
                }
            }
        }
    }

    internal void Started(string id, IPreferences? store)
    {
        lock (Gate)
        {
            if (_waiting.Remove(id, out var receipt)) RecordStart(receipt, store);
            else if (!_starts.Contains(id))
            {
                // The event can precede its RPC response.
                _starts.Enqueue(id);
                if (_starts.Count > 32) _starts.Dequeue();
            }
        }
    }

    private void RecordStart(string receipt, IPreferences? store)
    {
        _accepted = receipt;
        var recent = Recent(store);
        if (!recent.Contains(receipt)) store?.Set(Key, string.Join('\n', recent.Append(receipt).TakeLast(512)));
    }
}
