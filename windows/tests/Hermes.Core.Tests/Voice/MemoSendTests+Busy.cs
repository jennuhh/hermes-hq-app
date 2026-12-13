using System.Text.Json.Nodes;
using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Model;
using Hermes.Core.Sessions;

namespace Hermes.Core.Tests.Voice;

// Run the real RPC and transcript folds against the in-process chat fixture.
public sealed partial class MemoSendTests
{
    private static JsonObject BusyReceipt(string id) => new() { ["admission_id"] = id, ["status"] = "queued" };

    private static JsonObject BusyRunning() => new()
    {
        ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false, ["running"] = true,
        ["execution_generation"] = 41
    };

    private static JsonObject HelperAdmission() => new()
    {
        ["status"] = "started", ["admission_id"] = "report", ["automation"] = true,
        ["input_id"] = """["async_delegation","helper-test",""]""", ["execution_generation"] = 41
    };

    [Fact]
    public void HelperReportRequiresAUniqueActiveAuthorityProducerOnResume()
    {
        static string? Identify(JsonObject row) => PendingAdmissions.ReportingHelperId(new JsonArray(row), 41);
        Assert.Equal("report", Identify(HelperAdmission()));
        Assert.Null(PendingAdmissions.ReportingHelperId(new JsonArray(HelperAdmission(), HelperAdmission()), 41));
        foreach (var field in new[] { "status", "admission_id", "automation", "input_id" })
        {
            var row = HelperAdmission();
            row.Remove(field);
            row["text"] = "async_delegation_complete";
            Assert.Null(Identify(row));
        }
        foreach (var value in new[] { "invalid", "[", """["completion","task",""]""", """["async_delegation","task"]""",
            """["async_delegation","",""]""", """["async_delegation","task",null]""", """["async_delegation","task","",1]""" })
        {
            var row = HelperAdmission();
            row["input_id"] = value;
            Assert.Null(Identify(row));
        }
        var queued = HelperAdmission();
        queued["status"] = "queued";
        Assert.Null(Identify(queued));
        var steering = HelperAdmission();
        steering["steering"] = true;
        Assert.Null(Identify(steering));
        var stale = HelperAdmission();
        stale["execution_generation"] = 40;
        Assert.Null(Identify(stale));
    }

    [Theory]
    [InlineData(SendMode.Auto, true)]
    [InlineData(SendMode.Auto, false)]
    [InlineData(SendMode.Steer, false)]
    [InlineData(SendMode.Queue, false)]
    public async Task HelperReportOnlyDefersAutoInline(SendMode mode, bool resume)
    {
        var running = BusyRunning();
        if (resume) running["pending"] = new JsonArray(HelperAdmission());
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => running.DeepClone(),
            "prompt.submit" => BusyReceipt("follow-up"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        if (!resume) await rig.Socket.Emit("message.start", new JsonObject
            { ["admission_id"] = "report", ["display_kind"] = "async_delegation_complete" });
        Assert.True(await Until(() => rig.Chat.ReportingHelper));
        await rig.Socket.Emit("message.delta", new JsonObject { ["text"] = "Report in progress" });
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Text == "Report in progress")));
        var queue = rig.Chat.Outgoing;
        queue.WithSendMode(mode, () => rig.Composer.Send("separate question"));
        if (mode == SendMode.Steer)
        {
            Assert.True(await Until(() => rig.Socket.Calls("session.redirect").Count == 1));
            Assert.Empty(rig.Socket.Calls("prompt.submit"));
            return;
        }
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1 && queue.Items.Count == 0));
        var submitted = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.True(submitted.Bool("queued"));
        Assert.Empty(rig.Socket.Calls("session.redirect"));
        Assert.Empty(rig.Socket.Calls("session.steer"));
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
        if (mode == SendMode.Queue)
        {
            Assert.Equal("separate question", Assert.Single(queue.CardItems.Server).Text);
            Assert.Empty(Users(rig));
            return;
        }
        Assert.True(ComposerQueue.IsAutoSubmission(submitted.Str("submission_id")));
        Assert.Empty(queue.CardItems.Server);
        var waiting = Assert.Single(rig.Chat.Messages, m => m.WaitingForReply);
        Assert.Equal(["separate question"], Users(rig));
        // Completion also refreshes stored history. Keep the fixture consistent with that event.
        rig.Socket.History = new JsonArray(new JsonObject { ["role"] = "assistant", ["content"] = "Report finished", ["row_id"] = 40 });
        await rig.Socket.Emit("message.complete", new JsonObject { ["admission_id"] = "report", ["text"] = "Report finished", ["row_id"] = 40 });
        Assert.True(await Until(() => !rig.Chat.ReportingHelper));
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "follow-up" });
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Id == waiting.Id && !m.IsPending)));
        Assert.Equal(["separate question"], Users(rig));
        Assert.Contains(rig.Chat.Messages, m => m.Text == "Report finished");
        queue.WithSendMode(SendMode.Auto, () => rig.Composer.Send("one correction"));
        Assert.True(await Until(() => rig.Socket.Calls("session.redirect").Count == 1));
    }

    [Fact]
    public async Task HelperReportKeepsAutoMemoPlayableAndDeliversItExactlyOnce()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        await rig.Socket.Emit("message.start", new JsonObject
            { ["admission_id"] = "report", ["display_kind"] = "async_delegation_complete" });
        Assert.True(await Until(() => rig.Chat.ReportingHelper));
        var memo = _stores.Recording(rig.Client.AccountId);
        var queue = rig.Chat.Outgoing;
        queue.WithSendMode(SendMode.Auto, () => rig.Composer.SendMemo(memo, ""));
        var shown = Assert.Single(rig.Chat.Messages, m => m.Role == Role.User);
        Assert.True(shown.WaitingForReply);
        Assert.Equal(memo.Path, MemoPathOf(shown));
        Assert.Empty(queue.CardItems.Local);
        Assert.Empty(rig.Chat.MemoSendIds);
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
        await rig.Socket.Emit("message.complete", new JsonObject { ["admission_id"] = "report", ["text"] = "Report finished" });
        await rig.Socket.Emit("session.info", new JsonObject { ["running"] = false });
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1 && rig.Chat.MemoSendIds.Count == 0));
        var submitted = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Equal("hq-" + shown.Id, submitted.Str("submission_id"));
        Assert.True(submitted.Bool("queued"));
        Assert.Contains("voice-memo.wav", submitted.Str("text"));
        Assert.Empty(rig.Socket.Calls("session.redirect"));
        Assert.Equal(shown.Id, Assert.Single(rig.Chat.Messages, m => m.Role == Role.User).Id);
        Assert.Empty(queue.Items);
    }

    [Fact]
    public async Task SlashQueueUsesTheNextTurnEvenInSteerMode()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            "prompt.submit" => BusyReceipt("follow-up"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        var queue = rig.Chat.Outgoing;
        const string prompt = "list the  files\nThen summarize";
        queue.WithSendMode(SendMode.Steer, () => rig.Composer.Send("/QUEUE   " + prompt + "  "));
        Assert.True(await Until(() => queue.ServerItems.Count == 1));
        Assert.Equal(prompt, Assert.Single(queue.CardItems.Server).Text);
        var submitted = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Equal(prompt, submitted.Str("text"));
        Assert.True(submitted.Bool("queued"));
        Assert.Empty(rig.Chat.Messages.SelectMany(m => m.Parts).OfType<SlashOutputPart>());
        rig.Composer.Send("/q");
        var status = Assert.Single(rig.Chat.Messages.SelectMany(m => m.Parts).OfType<SlashOutputPart>());
        Assert.Equal("/q", status.Command);
        Assert.StartsWith("1 message queued", status.Output);
        Assert.DoesNotContain(prompt, status.Output);
        Assert.True(rig.Chat.Busy);
        Assert.Empty(Users(rig));
        foreach (var method in new[] { "session.redirect", "session.steer", "session.interrupt", "slash.exec", "command.dispatch" })
            Assert.Empty(rig.Socket.Calls(method));
    }

    [Fact]
    public async Task SlashQueueStatusAndControlsLeaveLocalMessagesAlone()
    {
        await using var rig = new Rig(_stores);
        await rig.Ready();
        SlashOutputPart LastRow() => rig.Chat.Messages.SelectMany(m => m.Parts).OfType<SlashOutputPart>().Last();
        rig.Composer.Send("/queue   ");
        Assert.Equal("The queue is empty. Type /queue followed by a message.", LastRow().Output);
        rig.Composer.Send("/q add a note");
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        Assert.Equal("add a note", Assert.Single(rig.Socket.Calls("prompt.submit")).Str("text"));
        rig.Composer.Send("/q edit this file");
        rig.Composer.Send("/queue move 3 files");
        rig.Composer.Send("/queue list");
        Assert.StartsWith("2 messages queued", LastRow().Output);
        foreach (var action in new[] { "clear", "rm 1", "edit 1 new text", "move 1 2" })
        {
            rig.Composer.Send("/queue " + action);
            Assert.Equal("Manage queued messages above the message field.", LastRow().Output);
        }
        Assert.Equal(["edit this file", "move 3 files"], rig.Chat.Outgoing.CardItems.Local.Select(m => m.Text));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Socket.Calls("slash.exec"));
        Assert.Empty(rig.Socket.Calls("command.dispatch"));
    }

    [Fact]
    public async Task BusyQueuePreferenceKeepsEvenTheFirstPromptFreeOfGuidance()
    {
        var previous = Hermes.Core.Settings.ChatPrefs.Store;
        try
        {
            var prefs = new MemoryPrefs();
            prefs.Set(Hermes.Core.Settings.ChatPrefs.SendWhileBusyKey, "queue");
            Hermes.Core.Settings.ChatPrefs.Store = prefs;
            await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
            {
                "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
                "prompt.submit" => BusyReceipt($"a{attempt}"),
                _ => Loopback.Default(method, p, attempt)
            });
            await rig.Ready();
            rig.Composer.Send("work on this");
            Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
            rig.Composer.Send("then this");
            Assert.True(await Until(() => rig.Chat.Outgoing.CardItems.Server.Count == 1));
            Assert.Equal("then this", Assert.Single(rig.Chat.Outgoing.CardItems.Server).Text);
            Assert.Equal(["work on this"], Users(rig));
            Assert.Empty(rig.Socket.Calls("session.redirect"));
            Assert.All(rig.Socket.Calls("prompt.submit"), call =>
            {
                Assert.False(call.ContainsKey("api_text"));
                Assert.False(ComposerQueue.IsInlineSubmission(call.Str("submission_id")));
            });
        }
        finally { Hermes.Core.Settings.ChatPrefs.Store = previous; }
    }

    [Fact]
    public async Task BusyStartupSteersAtTheNextModelCallWithoutAnotherTurn()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            "session.steer" => new JsonObject { ["status"] = "queued" },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Composer.Send("what changed?");
        var original = Assert.Single(rig.Chat.Messages, m => m.Role == Role.User);
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Id == original.Id && !m.IsPending)));
        var redirect = Assert.Single(rig.Socket.Calls("session.redirect"));
        var steer = Assert.Single(rig.Socket.Calls("session.steer"));
        Assert.Equal(41, steer.Int("execution_generation"));
        Assert.True(JsonNode.DeepEquals(redirect, steer));
        Assert.Equal(["what changed?"], Users(rig));
        Assert.Null(Assert.Single(rig.Chat.Messages, m => m.Role == Role.User).Error);
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
        Assert.True(rig.Chat.Busy);
    }

    [Theory]
    [InlineData("redirect-error")]
    [InlineData("steer-error")]
    [InlineData("steer-unknown")]
    [InlineData("steer-dropped")]
    public async Task BusyUncertainSteerStopsAtOneCheckBubble(string failure)
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            "session.redirect" when failure == "redirect-error" => throw new Refuse(5000, "uncertain"),
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            "session.steer" when failure == "steer-error" => throw new Refuse(-32603, "uncertain"),
            "session.steer" when failure == "steer-dropped" => throw new DropLink(),
            "session.steer" => new JsonObject { ["status"] = "rejected" },
            _ => Loopback.Default(method, p, attempt)
        });
        rig.Chat.LostSends = new LostSends(LostFolder());
        await rig.Ready();
        rig.Composer.Send("only once");
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Error == ChatSession.UnconfirmedMark)));
        Assert.Equal(["only once"], Users(rig));
        Assert.Single(rig.Socket.Calls("session.redirect"));
        Assert.Equal(failure == "redirect-error" ? 0 : 1, rig.Socket.Calls("session.steer").Count);
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
    }

    [Fact]
    public async Task BusyStopDuringRedirectParksTheCorrectionWithoutTryingAnotherDelivery()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("session.redirect", TimeSpan.FromMilliseconds(200));
        rig.Composer.Send("check this too");
        Assert.True(await Until(() => rig.Socket.Calls("session.redirect").Count == 1));
        await rig.Chat.StopAsync();
        Assert.True(await Until(() => rig.Chat.Outgoing.Parked && rig.Chat.Outgoing.CardItems.Local.Count == 1));
        Assert.Equal("check this too", Assert.Single(rig.Chat.Outgoing.CardItems.Local).Text);
        Assert.Empty(Users(rig));
        Assert.Empty(rig.Socket.Calls("session.steer"));
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
    }

    [Fact]
    public async Task BusyInlineBurstSurvivesSnapshotAndStopWithoutDuplicatingOrOvertaking()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false,
                ["execution_generation"] = 42 },
            "prompt.submit" => BusyReceipt($"a{attempt}"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("session.redirect", TimeSpan.FromMilliseconds(120));
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(200));
        rig.Composer.Send("repeat");
        rig.Composer.Send("repeat");
        var queue = rig.Chat.Outgoing;
        var ids = rig.Chat.Messages.Where(m => m.Role == Role.User).Select(m => m.Id).ToArray();
        Assert.Equal(2, ids.Distinct().Count());
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1 && queue.InlineMessages.Count == 2));
        var first = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Equal("hq-" + ids[0], first.Str("submission_id"));
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a1", ["input_id"] = first.Str("submission_id"), ["text"] = "repeat" },
            new JsonObject { ["admission_id"] = "internal", ["automation"] = true, ["text"] = "process completed" }) });
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 2 && queue.Items.Count == 0));
        Assert.Empty(queue.CardItems.Server);
        Assert.Empty(queue.CardItems.Local);
        Assert.Equal(ids, rig.Chat.Messages.Where(m => m.WaitingForReply).Select(m => m.Id));
        Assert.Equal(["repeat", "repeat"], Users(rig));
        Assert.Single(rig.Socket.Calls("session.redirect"));
        Assert.Empty(rig.Socket.Calls("session.steer"));
        Assert.Equal("hq-" + ids[1], rig.Socket.Calls("prompt.submit")[1].Str("submission_id"));
        await rig.Chat.StopAsync();
        Assert.True(queue.CardItems.Paused);
        Assert.Equal(["a1", "a2"], queue.CardItems.Server.Select(m => m.Id));
        Assert.Empty(Users(rig));
        queue.Resume();
        Assert.True(await Until(() => queue.InlineMessages.Count == 2));
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "a1" });
        Assert.True(await Until(() => queue.InlineMessages.Count == 1));
        Assert.Equal(ids, rig.Chat.Messages.Where(m => m.Role == Role.User).Select(m => m.Id));
        Assert.Equal(ids[1], Assert.Single(rig.Chat.Messages, m => m.WaitingForReply).Id);
        Assert.Equal(2, rig.Socket.Calls("prompt.submit").Count);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task EnablingManualThreadsLeavesBusySendsInThisChat(bool authority)
    {
        await using var rig = new Rig(_stores, authority: authority);
        await rig.Ready();
        var store = new ThreadStore(rig.Client.AccountId);
        store.WireParent(rig.Chat);
        Assert.True(rig.Chat.SupportsThreads);
        Assert.Null(rig.Chat.OnBusyThreadSend);
        Assert.False(store.ShouldRouteToBusyThread(rig.Chat));
        rig.Chat.DisableThreads();
        Assert.False(rig.Chat.SupportsThreads);
    }

    [Fact]
    public async Task BusyThreadKeepsWorkingAndItsQueuedFollowUpSurvivesClosingTheComposer()
    {
        await using var rig = new Rig(_stores);
        await rig.Ready();
        rig.Chat.IsThread = true;
        await rig.Chat.SendAsync("first");
        rig.Chat.Outgoing.Send("correct this");
        Assert.True(await Until(() => rig.Socket.Calls("session.redirect").Count == 1));
        rig.Chat.Outgoing.WithAlternateSend(() => rig.Chat.Outgoing.Send("next"));
        Assert.Equal("next", Assert.Single(rig.Composer.Queue.Items).Text);
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
        rig.Composer.Dispose();
        await rig.Socket.Emit("message.complete", new JsonObject { ["text"] = "first done" });
        await rig.Socket.Emit("session.info", new JsonObject { ["running"] = false });
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 2));
        Assert.Equal("next", rig.Socket.Calls("prompt.submit")[1].Str("text"));
    }

    [Fact]
    public async Task BusyAuthorityAcceptsNowAndOnlyTheServerDrains()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
            "prompt.submit" => BusyReceipt($"a{attempt}"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        await rig.Chat.SendAsync("first");
        rig.Composer.Send("next", queue: true);
        var queue = rig.Composer.Queue;
        Assert.True(await Until(() => queue.ServerItems.Any(m => m.Id == "a2")));
        var submitted = rig.Socket.Calls("prompt.submit")[1];
        Assert.True(submitted.Bool("queued"));
        Assert.Equal("ivy", submitted.Str("profile"));
        Assert.Equal("next", submitted.Str("text"));
        Assert.StartsWith("hq-local-user-queued-", submitted.Str("submission_id"));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(queue.Items);
        Assert.Empty(rig.Socket.Calls("session.redirect"));
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
        Assert.Equal(["first"], Users(rig));

        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a1", ["status"] = "started", ["text"] = "first" },
            new JsonObject { ["admission_id"] = "a2", ["input_id"] = submitted.Str("submission_id"), ["text"] = "next" },
            new JsonObject { ["admission_id"] = "a3", ["display_kind"] = "hidden", ["text"] = "hidden" }),
            ["queue_held"] = true });
        Assert.True(await Until(() => queue.ServerHeld));
        Assert.Equal("next", Assert.Single(queue.ServerItems).Text);
        queue.Resume();
        Assert.True(await Until(() => !queue.ServerHeld));
        Assert.Single(rig.Socket.Calls("prompt.resume_queue"));
        await rig.Socket.Emit("message.complete", new JsonObject { ["text"] = "first done" });
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(), ["running"] = false });
        Assert.True(await Until(() => queue.ServerItems.Count == 0 && !rig.Chat.Busy));
        queue.DrainHead();
        Assert.Equal(2, rig.Socket.Calls("prompt.submit").Count);
    }

    [Fact]
    public async Task BusyAuthorityRestoresPendingFromSnapshotAndAcceptsExplicitlyUndeliveredCorrection()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true, ["queue_held"] = false,
                ["pending"] = new JsonArray(new JsonObject { ["admission_id"] = "old", ["text"] = "existing" }) },
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            "prompt.submit" => BusyReceipt("new"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        Assert.Equal("existing", Assert.Single(rig.Chat.Outgoing.ServerItems).Text);
        rig.Composer.Send("correction");
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1 &&
            rig.Chat.Outgoing.Items.Count == 0 && rig.Chat.Messages.Any(m => m.WaitingForReply)));
        Assert.True(Assert.Single(rig.Socket.Calls("prompt.submit")).Bool("queued"));
        Assert.Single(rig.Socket.Calls("session.redirect"));
        Assert.Empty(rig.Socket.Calls("session.steer"));
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Equal("existing", Assert.Single(rig.Chat.Outgoing.CardItems.Server).Text);
        var bubble = Assert.Single(rig.Chat.Messages, m => m.Role == Role.User);
        Assert.Equal("correction", bubble.Text);
        Assert.True(bubble.IsPending && bubble.WaitingForReply);
        Assert.Equal("hq-" + bubble.Id, Assert.Single(rig.Socket.Calls("prompt.submit")).Str("submission_id"));
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "new" });
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Id == bubble.Id && !m.IsPending)));
        Assert.Equal(["correction"], Users(rig));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
    }

    [Theory]
    [InlineData(false, true)]
    [InlineData(true, false)]
    public async Task BusyUnconfirmedRedirectNeverStartsASecondTurn(bool authority, bool drop)
    {
        await using var rig = new Rig(_stores, authority: authority);
        var store = new LostSends(LostFolder());
        rig.Chat.LostSends = store;
        rig.Socket.OnCall((method, p, attempt) => method == "session.redirect"
            ? drop ? throw new DropLink() : new JsonObject { ["status"] = "rejected" }
            : Loopback.Default(method, p, attempt));
        await rig.Ready();
        await rig.Chat.SendAsync("first");
        rig.Composer.Send("maybe already delivered");
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Text == "maybe already delivered"
            && m.Error == ChatSession.UnconfirmedMark && !m.IsPending)));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
        Assert.Single(rig.Socket.Calls("session.redirect"));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.True(await Until(() => store.Entries(rig.Client.AccountId, "ivy", LostStored).Count == 1));
        await using var reopened = await Reopen(rig, store, LostRows());
        Assert.Contains(reopened.Messages, m => m.Text == "maybe already delivered" && m.Error == ChatSession.UnconfirmedMark);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task BusyUnconfirmedQueueReceiptCanBeConfirmedByInputIdAfterReopening(bool deliberate)
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true, ["queue_held"] = false },
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            "prompt.submit" => new JsonObject { ["status"] = "unknown" },
            _ => Loopback.Default(method, p, attempt)
        });
        var store = new LostSends(LostFolder());
        rig.Chat.LostSends = store;
        await rig.Ready();
        Assert.True(rig.Chat.Busy && rig.Chat.QueueHoldSupported);
        rig.Composer.Send("next", queue: deliberate);
        Assert.True(await Until(() => store.Entries(rig.Client.AccountId, "ivy", LostStored).Count == 1));
        var input = Assert.Single(rig.Socket.Calls("prompt.submit")).Str("submission_id");
        await using var reopened = await Reopen(rig, store, LostRows());
        Assert.Contains(reopened.Messages, m => m.Text == "next" && m.Error == ChatSession.UnconfirmedMark);
        await reopened.EnsureRuntimeAsync();
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a2", ["input_id"] = input, ["text"] = "next" }) });
        Assert.True(await Until(() => (deliberate ? reopened.Outgoing.ServerItems.Count == 1 : reopened.Outgoing.InlineMessages.Count == 1)
            && !reopened.Messages.Any(m => m.Error == ChatSession.UnconfirmedMark)));
        Assert.Equal(deliberate ? 1 : 0, reopened.Outgoing.CardItems.Server.Count);
        Assert.Equal(deliberate ? 0 : 1, reopened.Messages.Count(m => m.Text == "next" && m.WaitingForReply));
        Assert.Empty(store.Entries(rig.Client.AccountId, "ivy", LostStored));
        Assert.Empty(reopened.Outgoing.Items);
        Assert.Single(rig.Socket.Calls("prompt.submit"));
    }

    [Theory]
    [InlineData("started")]
    [InlineData("message.start")]
    [InlineData("session.info")]
    public async Task BusyStartAndReceiptRacesPromoteOneInlineBubble(string first)
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => BusyRunning(),
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            "session.steer" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            "prompt.submit" when first == "started" => new JsonObject { ["admission_id"] = "a1", ["status"] = "started" },
            "prompt.submit" => BusyReceipt("a1"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(200));
        rig.Composer.Send("also check this");
        var id = Assert.Single(rig.Chat.Messages, m => m.Role == Role.User).Id;
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        Assert.Equal(id, Assert.Single(rig.Chat.Messages, m => m.WaitingForReply).Id);
        if (first == "message.start")
        {
            await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "a1" });
            await rig.Socket.Emit("message.delta", new JsonObject { ["text"] = "checking now" });
        }
        else if (first == "session.info")
        {
            await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
                new JsonObject { ["admission_id"] = "a1", ["status"] = "started",
                    ["input_id"] = "hq-" + id, ["text"] = "also check this" }) });
        }
        Assert.True(await Until(() => !rig.Chat.Outgoing.HasServerWork && rig.Chat.Messages.Any(m => m.Id == id && !m.IsPending)));
        Assert.Equal(["also check this"], Users(rig));
        Assert.Empty(rig.Chat.Outgoing.CardItems.Server);
        Assert.Empty(rig.Chat.Outgoing.CardItems.Local);
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        if (first == "message.start")
            Assert.Equal([Role.User, Role.Assistant], rig.Chat.Messages.Select(m => m.Role));
    }

    [Fact]
    public async Task BusyInternalAdmissionsNeverBecomeQueueCardsControlsOrUserBubbles()
    {
        const string raw = "[IMPORTANT: Background process proc_1 completed normally (exit code 0).\nCommand: npm test\nOutput:\nok]";
        static JsonObject Wake() => new() { ["admission_id"] = "wake", ["input_id"] = "hq-local-user-queued-wake",
            ["automation"] = true, ["text"] = "plugin result", ["controls"] = new JsonArray("steer") };
        static JsonObject Notice() => new() { ["admission_id"] = "notice", ["text"] = raw, ["controls"] = new JsonArray("steer") };
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method == "session.resume"
            ? new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = true,
                ["pending"] = new JsonArray(Wake(), Notice()) }
            : Loopback.Default(method, p, attempt));
        await rig.Ready();
        var queue = rig.Chat.Outgoing;
        Assert.True(queue.ServerHeld && queue.HasServerWork);
        Assert.Empty(queue.Items);
        Assert.Empty(queue.ServerItems);
        Assert.False(QueueWords.ShowsResume(queue.ServerItems.Count, queue.ServerHeld));

        await rig.Socket.Emit("session.info", new JsonObject { ["queue_held"] = false, ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "one", ["text"] = "from my phone", ["client"] = new JsonObject { ["name"] = "Phone" } },
            Wake(), Notice(),
            new JsonObject { ["admission_id"] = "two", ["text"] = "another message", ["controls"] = new JsonArray("steer") }) });
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "active" });
        Assert.True(await Until(() => !queue.ServerHeld && rig.Chat.Busy));
        Assert.Equal(["one", "two"], queue.ServerItems.Select(m => m.Id));
        Assert.Equal("Phone", queue.ServerItems[0].ClientLabel);
        Assert.True(queue.CanControlServerItem("two", steer: true));
        foreach (var id in new[] { "wake", "notice" })
        {
            Assert.False(queue.CanControlServerItem(id, steer: true));
            Assert.False(queue.CanControlServerItem(id, steer: false));
            await queue.ControlServerItemAsync(id, steer: true);
            await queue.ControlServerItemAsync(id, steer: false);
        }
        Assert.Empty(rig.Socket.Calls("prompt.cancel"));
        Assert.Empty(rig.Socket.Calls("prompt.steer_queued"));

        await rig.Socket.Emit("message.complete", new JsonObject { ["admission_id"] = "active" });
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "wake" });
        await rig.Socket.Emit("message.delta", new JsonObject { ["text"] = "still streaming" });
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Text == "still streaming" && m.IsStreaming)));
        Assert.Empty(Users(rig));
        Assert.Equal(["one", "two"], queue.ServerItems.Select(m => m.Id));
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
    }

    [Fact]
    public async Task BusyQueueControlsUseAdmissionIdsAndDoNotFinishAnotherReply()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
            "prompt.cancel" => new JsonObject { ["admission_id"] = "a2", ["status"] = "terminal" },
            "prompt.steer_queued" => new JsonObject { ["admission_id"] = "a3", ["status"] = "started" },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "a1" });
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a2", ["input_id"] = "hq-local-user-queued-one", ["text"] = "later" },
            new JsonObject { ["admission_id"] = "a3", ["input_id"] = "other-client", ["text"] = "now",
                ["controls"] = new JsonArray("steer") }) });
        var queue = rig.Chat.Outgoing;
        Assert.True(await Until(() => queue.ServerItems.Count == 2));
        Assert.False(queue.CanControlServerItem("a3", steer: false));
        Assert.False(queue.CanControlServerItem("a2", steer: true));
        await queue.ControlServerItemAsync("a2", steer: false);
        await queue.ControlServerItemAsync("a3", steer: true);
        Assert.Equal("a2", Assert.Single(rig.Socket.Calls("prompt.cancel")).Str("admission_id"));
        Assert.Equal("a3", Assert.Single(rig.Socket.Calls("prompt.steer_queued")).Str("admission_id"));
        await rig.Socket.Emit("message.complete", new JsonObject { ["admission_id"] = "a2", ["outcome"] = "cancelled" });
        await rig.Socket.Emit("message.complete", new JsonObject { ["admission_id"] = "a3", ["outcome"] = "steered" });
        Assert.True(await Until(() => queue.ServerItems.Count == 0));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
    }

    [Fact]
    public async Task BusyRefusalKeepsOneLocalCopyAndSameSubmissionIdOnDrain()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true },
            "prompt.submit" when attempt == 1 => throw new Refuse(4009, "busy"),
            "prompt.submit" => BusyReceipt("a2"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(200));
        rig.Composer.Send("try after the reply", queue: true);
        rig.Composer.Send("never skip the head", queue: true);
        var head = rig.Chat.Outgoing.Items[0];
        Assert.True(rig.Chat.Outgoing.IsSending(head.Id));
        Assert.True(await Until(() => !rig.Chat.Outgoing.IsSending(head.Id)));
        Assert.Equal(["try after the reply", "never skip the head"], rig.Chat.Outgoing.Items.Select(m => m.Text));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
        await rig.Socket.Emit("message.complete", new JsonObject { ["text"] = "done" });
        await rig.Socket.Emit("session.info", new JsonObject { ["running"] = false });
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 2));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Equal(calls[0].Str("submission_id"), calls[1].Str("submission_id"));
        Assert.Equal("never skip the head", Assert.Single(rig.Chat.Outgoing.Items).Text);
    }

    [Fact]
    public async Task BusyStaleGenerationNeverRedirectsIntoTheNextReply()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true, ["execution_generation"] = 41 },
            "session.redirect" => throw new Refuse(4001, "stale_generation"),
            "prompt.submit" => BusyReceipt("a2"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Composer.Send("for the first reply");
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1 &&
            rig.Chat.Outgoing.Items.Count == 0 && rig.Chat.Messages.Any(m => m.WaitingForReply)));
        Assert.Empty(rig.Chat.Outgoing.CardItems.Server);
        Assert.Empty(rig.Socket.Calls("session.steer"));
        Assert.Equal(41, Assert.Single(rig.Socket.Calls("session.redirect")).Int("execution_generation"));
        Assert.Single(rig.Socket.Calls("session.resume"));
        Assert.True(Assert.Single(rig.Socket.Calls("prompt.submit")).Bool("queued"));
    }

    [Fact]
    public async Task BusyBurstSubmitsOneAtATimeAndSnapshotCanBeatReceipt()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true },
            "prompt.submit" => BusyReceipt($"a{attempt}"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(300));
        rig.Composer.Send("repeat", queue: true);
        rig.Composer.Send("repeat", queue: true);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count >= 1));
        var first = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Equal(2, rig.Chat.Outgoing.Items.Count);
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a1", ["text"] = "repeat", ["input_id"] = first.Str("submission_id") }) });
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Count == 2));
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Equal(["a1", "a2"], rig.Chat.Outgoing.ServerItems.Select(i => i.Id));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Equal(2, calls.Count);
        Assert.NotEqual(calls[0].Str("submission_id"), calls[1].Str("submission_id"));
    }

    [Theory]
    [InlineData("busy")]
    [InlineData("owner")]
    [InlineData("queue_full")]
    public async Task BusyRefusedComposerHeadRetriesWithOneSubmissionId(string reason)
    {
        var refusals = reason == "busy" ? 2 : 1;
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
            "prompt.submit" when attempt <= refusals => throw reason switch
            {
                "busy" => new Refuse(4009, "busy"),
                "owner" => OwnerBusyRefusal("a rewind or attachment cannot join its queue"),
                _ => new Refuse(4001, "queue_full", new JsonObject { ["reason"] = "queue_full" }),
            },
            "prompt.submit" => BusyReceipt("accepted"),
            _ => Loopback.Default(method, p, attempt)
        });
        rig.Chat.OwnerWaitWindow = TimeSpan.Zero;
        rig.Chat.BusyRetryWindow = TimeSpan.Zero;
        rig.Chat.Outgoing.DrainFallback = TimeSpan.FromMilliseconds(500);
        await rig.Ready();
        rig.Composer.Send("keep this");
        Assert.True(await Until(() => rig.Chat.Outgoing.Items.Count == 1 && rig.Chat.Messages.Any(m => m.WaitingForReply)));
        Assert.Equal("keep this", Assert.Single(rig.Chat.Outgoing.Items).Text);
        Assert.Equal(["keep this"], Users(rig));
        Assert.Empty(rig.Chat.Outgoing.CardItems.Local);
        Assert.Empty(rig.Drafts);
        Assert.Null(rig.Chat.SendFailure);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == refusals + 1));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Single(calls.Select(p => p.Str("submission_id")).Distinct());
        Assert.True(calls[^1].Bool("queued"));
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Single(Users(rig));
    }

    [Fact]
    public async Task BusyFullAuthorityQueueRechecksTheHeadWhileTheReplyContinues()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false, ["running"] = true },
            "prompt.submit" when attempt == 1 => throw new Refuse(4001, "queue_full"),
            "prompt.submit" => BusyReceipt($"a{attempt}"),
            _ => Loopback.Default(method, p, attempt)
        });
        rig.Chat.Outgoing.DrainFallback = TimeSpan.FromMilliseconds(200);
        await rig.Ready();
        rig.Composer.Send("first", queue: true);
        rig.Composer.Send("second", queue: true);
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Count == 2));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Equal(["first", "first", "second"], calls.Select(p => p.Str("text")));
        Assert.Equal(calls[0].Str("submission_id"), calls[1].Str("submission_id"));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Drafts);
        Assert.Empty(rig.Chat.Outgoing.Items);
    }

    [Fact]
    public async Task BusyComposerStopCancelsTheShortRetryBeforeItSendsAgain()
    {
        await using var rig = new Rig(_stores);
        rig.Socket.OnCall((method, p, attempt) => method == "prompt.submit" ? throw new Refuse(4009, "busy")
            : Loopback.Default(method, p, attempt));
        await rig.Ready();
        rig.Composer.Send("cancel this");
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        await rig.Chat.StopAsync();
        Assert.True(await Until(() => rig.Drafts.Count == 1));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Chat.Outgoing.Items);
    }

    [Fact]
    public async Task BusyStopAndSendDoesNotHoldAcceptedServerWork()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true,
                ["queue_held"] = false, ["execution_generation"] = 3, ["pending"] = new JsonArray(
                    new JsonObject { ["admission_id"] = "a1", ["text"] = "already admitted" }) },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        var queue = rig.Chat.Outgoing;
        queue.Send("prompt", display: "title");
        queue.SendNow(Assert.Single(queue.Items).Id);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        Assert.False(Assert.Single(rig.Socket.Calls("session.interrupt")).ContainsKey("hold_queue"));
        Assert.Equal("already admitted", Assert.Single(queue.ServerItems).Text);
        Assert.False(queue.ServerHeld);
        Assert.False(rig.Chat.ServerQueueHeld);
    }

    [Fact]
    public async Task BusyResumeAfterStopStreamsTheNextAdmissionWithoutANewLocalSend()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true,
                ["queue_held"] = false, ["execution_generation"] = 3, ["pending"] = new JsonArray(
                    new JsonObject { ["admission_id"] = "a1", ["text"] = "on deck", ["input_id"] = "hq-local-user-queued-one" }) },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        await rig.Chat.StopAsync();
        Assert.True(rig.Chat.Outgoing.ServerHeld);
        Assert.True(Assert.Single(rig.Socket.Calls("session.interrupt")).Bool("hold_queue"));
        rig.Chat.Outgoing.Resume();
        Assert.True(await Until(() => !rig.Chat.Outgoing.ServerHeld));
        Assert.False(rig.Chat.TurnInterrupted);
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "a1" });
        await rig.Socket.Emit("message.delta", new JsonObject { ["text"] = "resumed reply" });
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Text == "resumed reply" && m.IsStreaming)));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
    }

    [Fact]
    public async Task BusyStopWhileAdmittingKeepsTheTailParked()
    {
        await using var rig = new Rig(_stores, authority: true, respond: (method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true },
            "prompt.submit" => BusyReceipt("a2"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(200));
        rig.Composer.Send("now", queue: true);
        rig.Composer.Send("later", queue: true);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        await rig.Chat.StopAsync();
        Assert.True(Assert.Single(rig.Socket.Calls("session.interrupt")).Bool("hold_queue"));
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Count == 1));
        Assert.True(rig.Chat.Outgoing.ServerHeld);
        Assert.True(rig.Chat.Outgoing.Parked);
        Assert.Equal("later", Assert.Single(rig.Chat.Outgoing.Items).Text);
        Assert.Single(rig.Socket.Calls("prompt.submit"));
    }
}
