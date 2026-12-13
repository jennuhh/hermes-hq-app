using Hermes.Core.Chat;
using Xunit;

namespace Hermes.Core.Tests;

public class ChatStarterTests
{
    [Theory]
    [InlineData("Hermes", null, null, false, "Plan my day", "Compare my options")]
    [InlineData("Ivy", "Planning and writing", null, false, "Plan my day", "Draft a project update")]
    [InlineData("Eli", "Software developer", null, true, "Review recent changes", "Make a test plan")]
    [InlineData("Eli", "Researcher", null, true, "Pick the next step", "Summarize this project")]
    [InlineData("Eli", null, "Analysis, RESEARCH", false, "Compare my options", "Check a claim")]
    [InlineData("Notes", null, null, false, "Summarize my notes", "Find action items")]
    [InlineData("Ivy", "Editor", null, false, "Draft a project update", "Polish a draft")]
    [InlineData("Barcode", null, null, false, "Plan my day", "Compare my options")]
    public void ThreeDistinctEditableDraftsUseOnlyThisContext(string bot, string? role, string? about, bool project, string first, string second)
    {
        var cards = ChatStarter.Suggestions(bot, role, about + " private-placeholder", project);
        Assert.Equal(3, cards.Select(c => c.Title).Distinct().Count());
        Assert.Equal(first, cards[0].Title);
        Assert.Equal(second, cards[1].Title);
        Assert.All(cards, card =>
        {
            Assert.NotEmpty(card.Draft);
            Assert.DoesNotContain("private-placeholder", card.Draft);
            Assert.DoesNotContain("private-placeholder", card.Title);
            Assert.DoesNotContain("\n", card.Draft);
        });
    }

    [Fact]
    public void StartGivesWayToHistoryErrorsPromptsQueuesAndTheGreetingSwitch()
    {
        foreach (var phase in Enum.GetValues<ChatIntroMode>())
            Assert.Equal(phase == ChatIntroMode.Empty, ChatStart.CanOffer(phase, true, false, false, false, true));
        Assert.False(ChatStart.CanOffer(ChatIntroMode.Empty, false, false, false, false, true));
        Assert.False(ChatStart.CanOffer(ChatIntroMode.Empty, true, true, false, false, true));
        Assert.False(ChatStart.CanOffer(ChatIntroMode.Empty, true, false, true, false, true));
        Assert.False(ChatStart.CanOffer(ChatIntroMode.Empty, true, false, false, true, true));
        Assert.False(ChatStart.CanOffer(ChatIntroMode.Empty, true, false, false, false, false));
    }

    [Fact]
    public void AStaleClickCannotReplaceAnyDraftOrActiveRecording()
    {
        Assert.True(ChatStart.CanInsert(true, "", false, false, false));
        Assert.False(ChatStart.CanInsert(false, "", false, false, false));
        Assert.False(ChatStart.CanInsert(true, " ", false, false, false));
        Assert.False(ChatStart.CanInsert(true, "my note", false, false, false));
        Assert.False(ChatStart.CanInsert(true, "", true, false, false));
        Assert.False(ChatStart.CanInsert(true, "", false, true, false));
        Assert.False(ChatStart.CanInsert(true, "", false, false, true));
    }

    [Theory]
    [InlineData(880, 660, 1, StarterLayout.Cards)]
    [InlineData(385, 620, 1, StarterLayout.Rows)]
    [InlineData(385, 440, 1, StarterLayout.Off)]
    [InlineData(820, 840, 1.5, StarterLayout.Rows)]
    [InlineData(880, 660, 1.5, StarterLayout.Off)]
    [InlineData(250, 740, 1, StarterLayout.Off)]
    public void StartFitsThePaneAndTextSize(double width, double height, double scale, StarterLayout expected) =>
        Assert.Equal(expected, ChatStart.Layout(width, height, scale));
}
