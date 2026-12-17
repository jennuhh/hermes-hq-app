using System.Text.Json.Nodes;
using Hermes.Core.Asks;
using Hermes.Core.Chat;
using Hermes.Core.Jobs;
using Hermes.Core.Model;
using Hermes.Core.Notifications;
using Hermes.Core.Rpc;
using Xunit;

namespace Hermes.Core.Tests;

public sealed class Phase7ClientFixesTests
{
    [Fact]
    public void Bug6_LiveAskToActSurvivesTranscriptRefetch_UntilAnsweredOrPersisted()
    {
        var t = new Transcript();
        t.AddLocalUser("Check if we should ship");

        var argsJson = """{"question":"Ship the build now?","choices":["Yes","Wait"],"app":"Hermes"}""";
        var askId = AskCards.Parse((JsonObject)JsonNode.Parse(argsJson)!)!.Id;

        t.Apply(new RpcEvent("message.start", "rt-1", new JsonObject(), 1));
        t.Apply(new RpcEvent("tool.start", "rt-1", new JsonObject
        {
            ["tool_id"] = "call_ask_1",
            ["name"] = AskCards.Tool,
            ["arguments"] = JsonNode.Parse(argsJson),
        }, 2));
        t.Apply(new RpcEvent("tool.complete", "rt-1", new JsonObject
        {
            ["tool_id"] = "call_ask_1",
            ["result"] = new JsonObject { ["ask"] = "waiting", ["id"] = askId },
        }, 3));
        t.Apply(new RpcEvent("message.complete", "rt-1", new JsonObject { ["text"] = "" }, 4));

        Assert.False(t.Busy);

        // Simulate GET /api/sessions/{id}/messages returning stored history WITHOUT the pending ask_to_act.
        var refetchedPage = new List<ChatMessage>
        {
            new("stored-1", Role.User, [new TextPart("Check if we should ship")], DateTimeOffset.UtcNow, RowId: 1),
        };
        t.ReplaceWithHistory(refetchedPage);

        // Card must still be present and parseable after refetch.
        var pinnedAsk = t.Messages
            .Where(m => m.Role == Role.Assistant)
            .SelectMany(m => m.Tools)
            .Select(AskCards.Parse)
            .FirstOrDefault(a => a?.Id == askId);
        Assert.NotNull(pinnedAsk);
        Assert.Equal("Ship the build now?", pinnedAsk!.Question);

        // A second refetch still without the ask keeps it pinned (no duplicate rows).
        t.ReplaceWithHistory(refetchedPage);
        var askCount = t.Messages
            .Where(m => m.Role == Role.Assistant)
            .SelectMany(m => m.Tools)
            .Count(c => AskCards.Parse(c)?.Id == askId);
        Assert.Equal(1, askCount);

        // Once the user answers the ask in history, the synthetic pinned ask retires cleanly.
        var answeredPage = new List<ChatMessage>(refetchedPage)
        {
            new("stored-2", Role.User, [new TextPart($"[Hermes HQ ask {askId}: 1]\nYes.")], DateTimeOffset.UtcNow, RowId: 2),
        };
        t.ReplaceWithHistory(answeredPage);
        Assert.DoesNotContain(t.Messages, m => m.Id.StartsWith(Transcript.LocalAskPrefix, StringComparison.Ordinal));
    }

    [Fact]
    public void Bug6_StoredAskWithMissingArgs_IsHydratedFromLiveAskOnRefetch()
    {
        var t = new Transcript();
        var argsJson = """{"question":"Approve restart?","choices":["Restart","Cancel"]}""";
        var askId = AskCards.Parse((JsonObject)JsonNode.Parse(argsJson)!)!.Id;

        t.Apply(new RpcEvent("message.start", "rt-1", new JsonObject(), 1));
        t.Apply(new RpcEvent("tool.start", "rt-1", new JsonObject
        {
            ["tool_id"] = "call_ask_2",
            ["name"] = AskCards.Tool,
            ["arguments"] = JsonNode.Parse(argsJson),
        }, 2));
        t.Apply(new RpcEvent("message.complete", "rt-1", new JsonObject(), 3));

        // Server returns the assistant message with tool_id=call_ask_2 but empty/stripped args.
        var pageWithStrippedArgs = new List<ChatMessage>
        {
            new("stored-asst", Role.Assistant,
                [new ToolPart(new ToolCall("call_ask_2", AskCards.Tool, null, null, ToolState.Done, ArgsJson: null))],
                DateTimeOffset.UtcNow, RowId: 10),
        };
        t.ReplaceWithHistory(pageWithStrippedArgs);

        var restored = Assert.Single(t.Messages);
        Assert.Equal("stored-asst", restored.Id);
        var parsed = AskCards.Parse(restored.Tools.First());
        Assert.NotNull(parsed);
        Assert.Equal(askId, parsed!.Id);
    }

    [Fact]
    public void Bug6_HistoryFoldWholeCardArgsJson_HandlesStringifiedJsonArguments()
    {
        var strNode = JsonValue.Create("""{"question":"Proceed?","choices":["Yes","No"]}""");
        var whole = HistoryFold.WholeCardArgsJson(AskCards.Tool, strNode);
        Assert.NotNull(whole);
        var parsed = AskCards.Parse(new ToolCall("t1", AskCards.Tool, null, null, ToolState.Done, ArgsJson: whole));
        Assert.NotNull(parsed);
        Assert.Equal("Proceed?", parsed!.Question);
    }

    [Fact]
    public async Task Bug7_JobsListCache_CancelledCallerDoesNotLeaveUnobservedTaskException()
    {
        var cache = new JobsListCache();
        var fetchGate = new TaskCompletionSource<JsonNode?>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var cts = new CancellationTokenSource();

        var readTask = cache.ReadAsync("jobs", () => fetchGate.Task, cts.Token);
        cts.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => readTask);

        // Now fail the underlying fetch after the caller already cancelled and detached.
        fetchGate.SetException(new HttpRequestException("Can't reach the gateway"));
        await Task.Delay(50);

        // Verify next caller can retry cleanly (slot cleared in finally) without hanging.
        var next = await cache.ReadAsync("jobs", () => Task.FromResult<JsonNode?>(new JsonObject { ["ok"] = true }));
        Assert.NotNull(next);
    }

    [Fact]
    public void Bug11_ViewingRules_UsesStickyTtlAcrossShortReconnectGaps()
    {
        Assert.True(ViewingRules.TtlSeconds >= 60.0);
        Assert.True(ViewingRules.WsTtlSeconds >= 90.0);
        Assert.True(ViewingRules.BeatSeconds < ViewingRules.TtlSeconds);
    }
}
