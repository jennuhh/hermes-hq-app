using System.Text.Json.Nodes;
using Hermes.Core.Asks;
using Hermes.Core.Chat;
using Hermes.Core.Model;

namespace Hermes.Core.Tests;

public class AskCardHistoryTests
{
    private static JsonObject SampleAskArgs(string question = "Start with the pilot group?") => new()
    {
        ["question"] = question,
        ["choices"] = new JsonArray("Yes", "Not yet"),
        ["then"] = "I'll post the update.",
        ["from"] = "Dana",
        ["app"] = "Slack",
    };

    [Fact]
    public void UnwrapDeferredCallHandlesAllSingleCallShapesAndRejectsBatches()
    {
        var askArgs = SampleAskArgs();

        // 1. calls array of 1
        var arrayShape = new JsonObject
        {
            ["calls"] = new JsonArray
            {
                new JsonObject { ["name"] = "ask_to_act", ["arguments"] = askArgs.DeepClone() },
            },
        };
        var u1 = HistoryFold.UnwrapDeferredCall("tool_call", arrayShape);
        Assert.NotNull(u1);
        Assert.Equal("ask_to_act", u1!.Value.Name);
        Assert.NotNull(AskCards.Parse((u1.Value.Args as JsonObject)!));

        // 2. calls single object
        var objShape = new JsonObject
        {
            ["calls"] = new JsonObject { ["name"] = "ask_to_act", ["arguments"] = askArgs.DeepClone() },
        };
        var u2 = HistoryFold.UnwrapDeferredCall("tool_call", objShape);
        Assert.NotNull(u2);
        Assert.Equal("ask_to_act", u2!.Value.Name);

        // 3. stringified calls + stringified inner arguments
        var strCallsShape = new JsonObject
        {
            ["calls"] = new JsonArray
            {
                new JsonObject { ["name"] = "ask_to_act", ["arguments"] = askArgs.ToJsonString() },
            }.ToJsonString(),
        };
        var u3 = HistoryFold.UnwrapDeferredCall("tool_call", strCallsShape);
        Assert.NotNull(u3);
        Assert.Equal("ask_to_act", u3!.Value.Name);
        Assert.Equal("Start with the pilot group?", (u3.Value.Args as JsonObject)?["question"]?.GetValue<string>());

        // 4. top-level {name, arguments}
        var topShape = new JsonObject { ["name"] = "ask_to_act", ["arguments"] = askArgs.DeepClone() };
        var u4 = HistoryFold.UnwrapDeferredCall("tool_call", topShape);
        Assert.NotNull(u4);
        Assert.Equal("ask_to_act", u4!.Value.Name);

        // Multi-call batch must NOT unwrap
        var multiShape = new JsonObject
        {
            ["calls"] = new JsonArray
            {
                new JsonObject { ["name"] = "ask_to_act", ["arguments"] = askArgs.DeepClone() },
                new JsonObject { ["name"] = "other_tool", ["arguments"] = new JsonObject() },
            },
        };
        Assert.Null(HistoryFold.UnwrapDeferredCall("tool_call", multiShape));
    }

    [Fact]
    public void FoldAndReplaceWithHistoryKeepDeferredAskCardParseable()
    {
        var argsWrapper = new JsonObject
        {
            ["calls"] = new JsonArray
            {
                new JsonObject
                {
                    ["name"] = "ask_to_act",
                    ["arguments"] = SampleAskArgs("Approve the live deployment?").ToJsonString(),
                },
            },
        };

        var rows = new JsonArray
        {
            new JsonObject
            {
                ["row_id"] = 10,
                ["role"] = "assistant",
                ["content"] = "",
                ["tool_calls"] = new JsonArray
                {
                    new JsonObject
                    {
                        ["id"] = "call_deferred_1",
                        ["type"] = "function",
                        ["function"] = new JsonObject
                        {
                            ["name"] = "tool_call",
                            ["arguments"] = argsWrapper.ToJsonString(),
                        },
                    },
                },
            },
            new JsonObject
            {
                ["row_id"] = 11,
                ["role"] = "tool",
                ["tool_call_id"] = "call_deferred_1",
                ["name"] = "ask_to_act",
                ["content"] = "{\"ask\":\"waiting\",\"id\":\"a-12345678\"}",
            },
        };

        var folded = HistoryFold.Fold(rows);
        Assert.Single(folded);
        var call = Assert.Single(folded[0].Tools);
        Assert.Equal("ask_to_act", call.Name);
        var parsed = AskCards.Parse(call);
        Assert.NotNull(parsed);
        Assert.Equal("Approve the live deployment?", parsed!.Question);

        var transcript = new Transcript();
        transcript.ReplaceWithHistory(folded);
        var liveCall = Assert.Single(transcript.Messages[0].Tools);
        Assert.NotNull(AskCards.Parse(liveCall));
    }
}
