using System.Text.Json.Nodes;
using Hermes.Core.Model;
using Hermes.Core.SelfImprovement;
using Hermes.Core.Shell;
using Xunit;

namespace Hermes.Core.Tests;

public class SelfImprovementTests
{
    [Fact]
    public void Detector_IdentifiesMemoryAndSkillWritesAndIgnoresReads()
    {
        var memoryCall = new ToolCall(
            Id: "tc-1",
            Name: "memory",
            ArgsText: "action=add target=memory content='Prefers concise answers'",
            Summary: "Saved preference to memory",
            State: ToolState.Done,
            ArgsJson: """{"action":"add","target":"memory","content":"Prefers concise answers"}""");

        var msg = new ChatMessage("m1", Role.Assistant, [new ToolPart(memoryCall), new TextPart("Got it.")], DateTimeOffset.UtcNow);
        var detected = SelfImprovementDetector.Detect(msg);
        Assert.NotNull(detected);
        Assert.Equal(SelfImprovementKind.MemoryUpdated, detected.Kind);
        Assert.Equal("Self-improvement review · Memory updated", detected.ChipLabel);

        // Staged/pending write upgrades chip to Pending approval.
        var stagedCall = memoryCall with
        {
            ResultText = "Proposal staged to ~/.hermes/pending/memory/item-1.json (awaiting review).",
        };
        var stagedDetected = SelfImprovementDetector.Detect(msg with { Parts = [new ToolPart(stagedCall)] });
        Assert.NotNull(stagedDetected);
        Assert.Equal(SelfImprovementKind.PendingApproval, stagedDetected.Kind);
        Assert.Equal("Self-improvement review · Pending approval", stagedDetected.ChipLabel);

        // Streaming turn does not show footer chip yet.
        Assert.Null(SelfImprovementDetector.Detect(msg with { IsStreaming = true }));

        // Read-only memory / search calls do not trigger self-improvement chip.
        var readCall = new ToolCall("tc-2", "memory", null, null, ToolState.Done, ArgsJson: """{"action":"read"}""");
        var searchCall = new ToolCall("tc-3", "session_search", "query=notes", null, ToolState.Done);
        Assert.Null(SelfImprovementDetector.Detect(msg with { Parts = [new ToolPart(readCall), new ToolPart(searchCall)] }));

        // Skill write triggers SkillUpdated.
        var skillEdit = new ToolCall("tc-4", "skill_manage", "patch my-skill", "Updated skill guide", ToolState.Done,
            ArgsJson: """{"action":"patch","name":"my-skill"}""");
        var skillDetected = SelfImprovementDetector.Detect(msg with { Parts = [new ToolPart(skillEdit)] });
        Assert.NotNull(skillDetected);
        Assert.Equal(SelfImprovementKind.SkillUpdated, skillDetected.Kind);
        Assert.Equal("Self-improvement review · Skill updated", skillDetected.ChipLabel);
    }

    [Fact]
    public void ProposalParse_ExtractsFieldsAndFallsBackCleanly()
    {
        const string json = """
            {
              "id": "prop-42",
              "title": "Remember build SDK location",
              "target": "USER.md",
              "action": "replace",
              "previous_content": "Old note",
              "content": "Use user-local .NET 9 SDK on Windows builds.",
              "reason": "Observed across two sessions",
              "status": "pending",
              "created_at": "2026-12-13T14:00:00Z"
            }
            """;

        var parsed = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/prop-42.json", "prop-42.json", json);
        Assert.Equal("prop-42", parsed.Id);
        Assert.Equal("Remember build SDK location", parsed.Title);
        Assert.Equal("USER.md", parsed.Target);
        Assert.Equal("replace", parsed.Action);
        Assert.Equal("Old note", parsed.PreviousContent);
        Assert.Equal("Use user-local .NET 9 SDK on Windows builds.", parsed.Content);
        Assert.Equal("Observed across two sessions", parsed.Reason);
        Assert.True(parsed.NeedsReview);
        Assert.NotNull(parsed.CreatedAt);

        // Minimal / unexpected JSON schema never throws or drops content.
        var minimal = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/note.json", "note.json", """{"foo":"bar"}""");
        Assert.Equal("note", minimal.Id);
        Assert.Contains("foo", minimal.Content);
        Assert.True(minimal.NeedsReview);
    }

    [Fact]
    public void Wire_InfersHomePendingPathSafely()
    {
        Assert.Equal("/home/otto/.hermes/pending/memory", SelfImprovementWire.InferHomePendingPath("/home/otto/projects/app"));
        Assert.Equal("/Users/me/.hermes/pending/memory", SelfImprovementWire.InferHomePendingPath("/Users/me/Desktop"));
        Assert.Equal("/root/.hermes/pending/memory", SelfImprovementWire.InferHomePendingPath("/root/work"));
        Assert.Null(SelfImprovementWire.InferHomePendingPath(""));
    }

    [Fact]
    public void SelfImprovementPageIsRegisteredAndBindable()
    {
        var dir = AppContext.BaseDirectory;
        while (!File.Exists(Path.Combine(dir, "HermesHQ.sln")))
            dir = Path.GetDirectoryName(dir) ?? throw new InvalidOperationException("Windows solution not found");
        var app = Path.Combine(dir, "src", "HermesHQ.Windows");

        var places = File.ReadAllText(Path.Combine(app, "Shell", "Places.cs"));
        Assert.Contains("\"self-improvement\"", places);

        var registry = File.ReadAllText(Path.Combine(app, "Shell", "FeatureRegistry.cs"));
        Assert.Contains("SelfImprovementFeature.Register();", registry);

        var feature = File.ReadAllText(Path.Combine(app, "Features", "SelfImprovement", "SelfImprovementFeature.cs"));
        Assert.Contains("Places.Register(\"self-improvement\", typeof(SelfImprovementPage));", feature);

        var page = File.ReadAllText(Path.Combine(app, "Features", "SelfImprovement", "SelfImprovementPage.cs"));
        Assert.Contains("[Microsoft.UI.Xaml.Data.Bindable]\npublic sealed partial class SelfImprovementPage : Page", page.Replace("\r\n", "\n"));

        Assert.Contains("self-improvement", SidebarToolGroups.GroupedToolIds);
    }
}
