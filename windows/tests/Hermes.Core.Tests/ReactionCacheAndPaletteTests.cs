using System.Text.Json;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

public class ReactionCacheAndPaletteTests
{
    [Fact]
    public void FileTranscriptCacheRoundTripsReactionsAndReadsLegacyFormat()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), "hermes-rx-cache-" + Guid.NewGuid().ToString("N"));
        try
        {
            var cache = new FileTranscriptCache(tempRoot);
            IReadOnlyList<MessageReaction> reactions =
            [
                new("😂", "user", 1700000100),
                new("🎉", "agent", 1700000200),
            ];
            var msg = new ChatMessage(
                "stored-row-42-assistant",
                Role.Assistant,
                [new TextPart("Good call")],
                DateTimeOffset.FromUnixTimeSeconds(1700000000),
                RowId: 42,
                Reactions: reactions,
                ReactionRow: 43);

            cache.Write("acct-1", "limen", "s-1", [msg]);
            var readBack = cache.Read("acct-1", "limen", "s-1");
            Assert.NotNull(readBack);
            var restored = Assert.Single(readBack!);
            Assert.Equal(43, restored.ReactionRow);
            Assert.NotNull(restored.Reactions);
            Assert.Equal(2, restored.Reactions!.Count);
            Assert.Equal("😂", restored.Reactions[0].Emoji);
            Assert.Equal("🎉", restored.Reactions[1].Emoji);

            // Legacy payload without Reactions/ReactionRow properties must still deserialize cleanly.
            var files = Directory.GetFiles(tempRoot, "*.json", SearchOption.AllDirectories);
            Assert.Single(files);
            var legacyJson = "[{\"Id\":\"m1\",\"Role\":0,\"Parts\":[{\"Kind\":\"text\",\"Text\":\"Hi\",\"Tool\":null}],\"Timestamp\":null,\"RowId\":1,\"Interrupted\":false}]";
            File.WriteAllText(files[0], legacyJson);
            var legacyRead = cache.Read("acct-1", "limen", "s-1");
            Assert.NotNull(legacyRead);
            Assert.Null(legacyRead![0].Reactions);
            Assert.Null(legacyRead[0].ReactionRow);
        }
        finally
        {
            if (Directory.Exists(tempRoot)) Directory.Delete(tempRoot, recursive: true);
        }
    }

    [Fact]
    public void ExtendedPaletteEntriesAllHaveNames()
    {
        Assert.NotEmpty(MessageReactions.Extended);
        foreach (var emoji in MessageReactions.Extended)
        {
            var name = MessageReactions.Name(emoji);
            Assert.False(string.IsNullOrWhiteSpace(name));
            Assert.NotEqual(emoji, name);
        }
    }
}
