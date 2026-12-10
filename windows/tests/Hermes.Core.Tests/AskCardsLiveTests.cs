using System.Text.Json.Nodes;
using Hermes.Core.Asks;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Rpc;
using Xunit;

namespace Hermes.Core.Tests;

public class AskCardsLiveTests
{
    [Fact]
    public void LiveToolStartWithArgsProducesParseableAskCard()
    {
        var transcript = new Transcript();
        transcript.AddLocalUser("Check my inbox");
        transcript.Apply(new RpcEvent("tool.start", "s1", new JsonObject
        {
            ["tool_id"] = "tc-1",
            ["name"] = "ask_to_act",
            ["args"] = new JsonObject
            {
                ["question"] = "Reply to Otto about Tuesday?",
                ["choices"] = new JsonArray("Yes", "No"),
                ["app"] = "Gmail",
                ["from"] = "Otto",
            },
        }, 1));
        transcript.Apply(new RpcEvent("tool.complete", "s1", new JsonObject
        {
            ["tool_id"] = "tc-1",
            ["name"] = "ask_to_act",
            ["result"] = "{\"ask\":\"waiting\"}",
        }, 2));

        var tool = Assert.Single(transcript.Messages[^1].Tools);
        var parsed = AskCards.Parse(tool);
        Assert.NotNull(parsed);
        Assert.Equal("Reply to Otto about Tuesday?", parsed!.Question);
        Assert.Equal(["Yes", "No"], parsed.Choices);
        Assert.Equal("Gmail", parsed.App);
    }

    [Fact]
    public void LiveToolCompleteWithArgumentsUpgradesShortStartPreviewIntoAskCard()
    {
        var transcript = new Transcript();
        transcript.AddLocalUser("Send follow-up");
        transcript.Apply(new RpcEvent("tool.start", "s1", new JsonObject
        {
            ["tool_id"] = "tc-2",
            ["name"] = "ask_to_act",
            ["args_text"] = "ask_to_act",
        }, 1));
        transcript.Apply(new RpcEvent("tool.complete", "s1", new JsonObject
        {
            ["tool_id"] = "tc-2",
            ["name"] = "ask_to_act",
            ["arguments"] = new JsonObject
            {
                ["question"] = "Archive the thread?",
                ["choices"] = new JsonArray("Archive", "Keep"),
                ["then"] = "It leaves the inbox.",
            },
            ["result"] = "{\"ask\":\"waiting\"}",
        }, 2));

        var tool = Assert.Single(transcript.Messages[^1].Tools);
        var parsed = AskCards.Parse(tool);
        Assert.NotNull(parsed);
        Assert.Equal("Archive the thread?", parsed!.Question);
        Assert.Equal(["Archive", "Keep"], parsed.Choices);
        Assert.Equal("It leaves the inbox.", parsed.Then);
    }
}
