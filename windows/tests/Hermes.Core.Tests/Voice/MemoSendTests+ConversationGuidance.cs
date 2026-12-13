using System.Text.Json.Nodes;
using Hermes.Core.Chat;
using Hermes.Core.Composer;

namespace Hermes.Core.Tests.Voice;

public sealed partial class MemoSendTests
{
    [Fact]
    public void RestoredSteerShowsOnlyTheTypedWordsAndLeavesQuotedExamplesAlone()
    {
        const string words = "Please use room B.\nKeep the same time.";
        const string envelope = "[OUT-OF-BAND USER MESSAGE — fixture]\n" + words + "\n[/OUT-OF-BAND USER MESSAGE]";
        var rows = HistoryFold.Fold([
            new JsonObject { ["role"] = "user", ["display_kind"] = "steer", ["content"] = envelope },
            new JsonObject { ["role"] = "user", ["content"] = envelope },
            new JsonObject { ["role"] = "user", ["display_kind"] = "steer", ["content"] = "Already clean" }
        ]);
        Assert.Equal(new[] { words, envelope, "Already clean" }, rows.Select(row => row.Text));
    }

    [Theory]
    [InlineData(true, true, SendMode.Auto, true)]
    [InlineData(true, true, SendMode.Steer, false)]
    [InlineData(false, true, SendMode.Auto, false)]
    [InlineData(true, false, SendMode.Auto, false)]
    [InlineData(true, true, SendMode.Queue, false)]
    public async Task ConversationGuidanceGoesOnEligiblePlainTextOnly(bool authority, bool modern, SendMode mode, bool eligible)
    {
        await using var rig = new Rig(_stores, stored: Guid.NewGuid().ToString("N"),
            authority: authority, respond: (method, p, attempt) => method == "session.resume" && modern
            ? new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false }
            : Loopback.Default(method, p, attempt));
        await rig.Ready();
        rig.Chat.Outgoing.WithSendMode(mode, () => rig.Composer.Send("Compare the options"));
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        var first = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Equal("Compare the options", first.Str("text"));
        Assert.Equal(eligible, first.ContainsKey("api_text"));
        if (!eligible) return;
        Assert.StartsWith("[Hermes HQ", first.Str("api_text"));
        Assert.EndsWith("\n\nCompare the options", first.Str("api_text"));
        Assert.Contains("delegate_task", first.Str("api_text"));
        await rig.Socket.Emit("message.start", new JsonObject());
        await rig.Socket.Emit("message.delta", new JsonObject { ["text"] = "Working" });
        rig.Chat.Outgoing.WithSendMode(mode, () => rig.Composer.Send("Use the short list"));
        Assert.True(await Until(() => rig.Socket.Calls("session.redirect").Count == 1));
        var redirect = Assert.Single(rig.Socket.Calls("session.redirect"));
        Assert.Equal("Use the short list", redirect.Str("text"));
        Assert.False(redirect.ContainsKey("api_text"));
    }

    [Fact]
    public async Task SwitchingModesMarksOnlyAutoWithoutInterruptingOrChangingChats()
    {
        await using var rig = new Rig(_stores, stored: Guid.NewGuid().ToString("N"),
            authority: true, respond: (method, p, attempt) => method switch
            {
                "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
                "prompt.submit" => BusyReceipt($"run-{attempt}"),
                _ => Loopback.Default(method, p, attempt)
            });
        await rig.Ready();
        SendMode[] modes = [SendMode.Steer, SendMode.Queue, SendMode.Auto, SendMode.Steer, SendMode.Queue, SendMode.Auto];
        for (int i = 0; i < modes.Length; i++)
        {
            var words = "Check room " + i;
            rig.Chat.Outgoing.WithSendMode(modes[i], () => rig.Composer.Send(words));
            Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == i + 1
                && rig.Chat.Messages.Any(m => m.Text == words && !m.IsPending)));
            var prompt = rig.Socket.Calls("prompt.submit")[i];
            Assert.Equal(words, prompt.Str("text"));
            if (modes[i] == SendMode.Auto)
            {
                var model = prompt.Str("api_text");
                Assert.NotNull(model);
                Assert.StartsWith("[Hermes HQ Auto]", model);
                Assert.EndsWith("\n\n" + words, model);
                Assert.Equal(i == 2, model.Contains("delegate_task"));
            }
            else Assert.False(prompt.ContainsKey("api_text"));
            await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = $"run-{i + 1}" });
            await rig.Socket.Emit("message.complete", new JsonObject { ["text"] = "Checked." });
            await rig.Socket.Emit("session.info", new JsonObject { ["running"] = false });
            Assert.True(await Until(() => !rig.Chat.Busy));
        }
        Assert.Single(rig.Socket.Calls("prompt.submit").Select(p => p.Str("session_id")).Distinct());
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
    }

    [Theory]
    [InlineData(SendMode.Auto)]
    [InlineData(SendMode.Steer)]
    [InlineData(SendMode.Queue)]
    public async Task DelayedFollowUpKeepsItsMode(SendMode mode)
    {
        await using var rig = new Rig(_stores, stored: Guid.NewGuid().ToString("N"), authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false,
                ["execution_generation"] = 42 },
            "prompt.submit" => BusyReceipt("waiting"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Chat.Outgoing.WithSendMode(mode, () => rig.Composer.Send("Use room C"));
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        var prompt = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Equal(mode == SendMode.Queue ? 0 : 1, rig.Socket.Calls("session.redirect").Count);
        Assert.Equal("Use room C", prompt.Str("text"));
        Assert.Equal(mode == SendMode.Auto, prompt.ContainsKey("api_text"));
        Assert.Equal(mode == SendMode.Queue, rig.Chat.Outgoing.InlineMessages.Count == 0);
    }

    [Fact]
    public void GuidanceReceiptIsScopedAndRecordedOnlyAfterAcceptance()
    {
        var prefs = new MemoryPrefs();
        static JsonObject Prompt(string text = "Compare") => new()
        {
            ["text"] = text, ["submission_id"] = "hq-local-user-queued-inline-auto-example"
        };
        string? Apply(JsonObject p, string account = "a", string profile = "p", string id = "s") =>
            new ConversationGuidance().Apply(p, account, profile, id, prefs);
        Assert.Null(Apply(Prompt("/help")));
        Assert.Null(Apply(Prompt(new string('é', 500_000))));
        var seeded = Prompt();
        seeded["api_text"] = "thread context";
        Assert.Null(Apply(seeded));
        Assert.Equal("thread context", seeded.Str("api_text"));
        Assert.NotNull(Apply(Prompt()));
        var receipt = Apply(Prompt("Retry"));
        Assert.NotNull(receipt);
        var guidance = new ConversationGuidance();
        foreach (var status in new[] { "queued", "unknown", "terminal" })
            guidance.Accepted(receipt, prefs, new JsonObject { ["status"] = status });
        guidance.Accepted(receipt, prefs, new JsonObject { ["voice_stopped"] = true, ["status"] = "started" });
        guidance.Accepted(receipt, prefs, new JsonObject());
        Assert.NotNull(Apply(Prompt("Still eligible")));
        guidance.Accepted(receipt, prefs, BusyReceipt("waiting"));
        guidance.Started("another", prefs);
        Assert.NotNull(Apply(Prompt("Unrelated turn")));
        guidance.Started("waiting", prefs);
        var again = Prompt();
        Assert.Null(Apply(again));
        Assert.Equal("[Hermes HQ Auto]\n\nCompare", again.Str("api_text"));
        Assert.NotNull(Apply(Prompt(), account: "b"));
        Assert.NotNull(Apply(Prompt(), profile: "q"));
        Assert.NotNull(Apply(Prompt(), id: "other"));
        var early = Apply(Prompt(), id: "early");
        Assert.NotNull(early);
        guidance.Started("early", prefs);
        guidance.Accepted(early, prefs, BusyReceipt("early"));
        Assert.Null(Apply(Prompt(), id: "early"));
    }
}
