using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Model;
using Hermes.Core.Net;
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

    [Fact]
    public void ProposalParse_UnwrapsHermesNestedBatchPayload()
    {
        const string json = """
            {
              "id": "a1b2c3d4",
              "subsystem": "memory",
              "action": "batch",
              "summary": "background review consolidation (batch on user): patch tea preference",
              "origin": "background_review",
              "created_at": 1797513657.35,
              "payload": {
                "action": "batch",
                "target": "user",
                "operations": [
                  {
                    "action": "patch",
                    "old_text": "Prefers green tea in the morning.",
                    "content": "Prefers green tea in the morning; switches to chamomile after 6 PM.",
                    "matched_entry": "Daily habits: early riser. Prefers green tea in the morning."
                  }
                ]
              }
            }
            """;

        var parsed = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/a1b2c3d4.json", "a1b2c3d4.json", json);
        Assert.Equal("a1b2c3d4", parsed.Id);
        Assert.Equal("USER.md", parsed.Target);
        Assert.Equal("batch", parsed.Action);
        Assert.Equal("Prefers green tea in the morning.", parsed.PreviousContent);
        Assert.Equal("Prefers green tea in the morning; switches to chamomile after 6 PM.", parsed.Content);
    }

    [Fact]
    public void MemoryProposalApplier_AppliesPatchAddReplaceRemoveAndDerivesPaths()
    {
        const string batchJson = """
            {
              "id": "b1",
              "subsystem": "memory",
              "action": "batch",
              "payload": {
                "action": "batch",
                "target": "user",
                "operations": [
                  {
                    "action": "patch",
                    "old_text": "Prefers green tea.",
                    "content": "Prefers green tea; chamomile at night.",
                    "matched_entry": "Daily routine: early riser. Prefers green tea."
                  },
                  {
                    "action": "add",
                    "content": "Uses keyboard shortcuts for navigation."
                  }
                ]
              }
            }
            """;

        var proposal = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/b1.json", "b1.json", batchJson);
        var (ops, parseErr) = MemoryProposalApplier.ParseOperations(proposal);
        Assert.Null(parseErr);
        Assert.NotNull(ops);
        Assert.Equal(2, ops.Count);

        var existing = "Daily routine: early riser. Prefers green tea.\n§\nTimezone is EST.";
        var (updated, applyErr) = MemoryProposalApplier.ApplyToMarkdown(existing, ops);
        Assert.Null(applyErr);
        Assert.Equal(
            "Daily routine: early riser. Prefers green tea; chamomile at night.\n§\nTimezone is EST.\n§\nUses keyboard shortcuts for navigation.",
            updated);

        // Replace and remove work cleanly.
        var replaceOps = new[]
        {
            new MemoryProposalOperation("replace", "MEMORY.md", "Timezone is UTC.", "Timezone is EST.", null),
            new MemoryProposalOperation("remove", "MEMORY.md", null, "Uses keyboard shortcuts", null),
        };
        var (afterReplace, replaceErr) = MemoryProposalApplier.ApplyToMarkdown(updated, replaceOps);
        Assert.Null(replaceErr);
        Assert.Equal("Daily routine: early riser. Prefers green tea; chamomile at night.\n§\nTimezone is UTC.", afterReplace);

        // Non-memory subsystem is rejected cleanly.
        var skillProposal = SelfImprovementProposal.Parse(
            "/home/otto/.hermes/pending/skills/s1.json",
            "s1.json",
            """{"id":"s1","subsystem":"skills","action":"patch","payload":{"content":"x"}}""");
        var (skillOps, skillErr) = MemoryProposalApplier.ParseOperations(skillProposal);
        Assert.Null(skillOps);
        Assert.NotNull(skillErr);

        // Path derivation handles default, named profile, and Windows paths.
        Assert.Equal("/home/otto/.hermes", MemoryProposalApplier.DeriveHermesHome("/home/otto/.hermes/pending/memory/b1.json"));
        Assert.Equal("/home/otto/.hermes/memories/USER.md", MemoryProposalApplier.CombineMemoryPath("/home/otto/.hermes", "USER.md"));
        Assert.Equal("/home/otto/.hermes/profiles/ivy", MemoryProposalApplier.DeriveHermesHome("/home/otto/.hermes/profiles/ivy/pending/memory/b1.json"));
        Assert.Equal(@"C:\Users\otto\.hermes", MemoryProposalApplier.DeriveHermesHome(@"C:\Users\otto\.hermes\pending\memory\b1.json"));
        Assert.Equal(@"C:\Users\otto\.hermes\memories\MEMORY.md", MemoryProposalApplier.CombineMemoryPath(@"C:\Users\otto\.hermes", "MEMORY.md"));
    }

    [Fact]
    public async Task ApplyAction_Tier1_UsesDedicatedRestEndpoint()
    {
        var seen = new List<string>();
        await using var session = MakeTestSession((req, _) =>
        {
            seen.Add($"{req.Method} {req.RequestUri!.AbsolutePath}");
            if (req.Method == HttpMethod.Post && req.RequestUri.AbsolutePath == "/api/memory/pending/p1/approve")
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        });

        var proposal = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/p1.json", "p1.json", """{"id":"p1","target":"user","action":"add","content":"Likes tea"}""");
        var res = await SelfImprovementWire.ApplyActionAsync(session, proposal, approve: true, CancellationToken.None);

        Assert.True(res.Succeeded);
        Assert.Equal(["POST /api/plugins/limen-household/pending/p1/apply", "POST /api/memory/pending/p1/approve"], seen);
    }

    [Fact]
    public async Task ApplyAction_Tier2_UsesSlashExecAndVerifiesStagedFileRemoved()
    {
        var rpcMethods = new List<string>();
        var fsWriteCalled = false;
        await using var session = MakeTestSession((req, _) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            if (path == "/api/fs/write-text") fsWriteCalled = true;
            if (path == "/api/fs/stat") return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
            return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        });

        Task<JsonNode> Rpc(string method, JsonObject p, TimeSpan _, CancellationToken __)
        {
            rpcMethods.Add(method == "slash.exec" ? $"{method}:{p.Str("command")}" : method);
            if (method == "session.resume")
                return Task.FromResult<JsonNode>(new JsonObject { ["session_id"] = "rt-1" });
            if (method == "slash.exec")
                return Task.FromResult<JsonNode>(new JsonObject { ["output"] = "Approved memory proposal p2." });
            throw new InvalidOperationException(method);
        }

        var proposal = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/p2.json", "p2.json", """{"id":"p2","target":"user","action":"add","content":"Likes coffee"}""");
        var res = await SelfImprovementWire.ApplyActionAsync(session, proposal, approve: true, Rpc, ("stored-1", "default"), CancellationToken.None);

        Assert.True(res.Succeeded);
        Assert.False(fsWriteCalled);
        Assert.Equal(["session.resume", "slash.exec:memory approve p2"], rpcMethods);
    }

    [Fact]
    public async Task ApplyAction_Tier3_FallsBackToFilesystemWhenSlashReportsMemoryStoreUnavailable()
    {
        string? writtenPath = null;
        string? writtenContent = null;
        string? renamedPath = null;
        string? renamedTo = null;

        await using var session = MakeTestSession((req, body) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            if (req.Method == HttpMethod.Post && path == "/api/memory/pending/c3e5/approve")
                return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
            if (req.Method == HttpMethod.Get && path == "/api/fs/read-text")
            {
                return JsonResponse(HttpStatusCode.OK, new JsonObject
                {
                    ["path"] = "/home/otto/.hermes/memories/USER.md",
                    ["text"] = "Work notes: builds on Windows. Prefers concise diffs.\n§\nLikes lo-fi playlists.",
                }.ToJsonString());
            }
            if (req.Method == HttpMethod.Post && path == "/api/fs/write-text")
            {
                var obj = JsonNode.Parse(body ?? "{}")!.AsObject();
                writtenPath = obj.Str("path");
                writtenContent = obj.Str("content");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            }
            if (req.Method == HttpMethod.Delete && path == "/api/files")
                return JsonResponse(HttpStatusCode.Forbidden, """{"detail":"Path outside uploads directory"}""");
            if (req.Method == HttpMethod.Post && path == "/api/fs/rename")
            {
                var obj = JsonNode.Parse(body ?? "{}")!.AsObject();
                renamedPath = obj.Str("path");
                renamedTo = obj.Str("name");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true,"path":"/home/otto/.hermes/pending/memory/c3e5.json.approved"}""");
            }
            return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        });

        Task<JsonNode> Rpc(string method, JsonObject _, TimeSpan __, CancellationToken ___)
        {
            if (method == "session.resume")
                return Task.FromResult<JsonNode>(new JsonObject { ["session_id"] = "rt-2" });
            if (method == "slash.exec")
                return Task.FromResult<JsonNode>(new JsonObject { ["output"] = "Failed to approve c3e5: memory store unavailable" });
            throw new InvalidOperationException(method);
        }

        const string proposalJson = """
            {
              "id": "c3e5",
              "subsystem": "memory",
              "action": "batch",
              "payload": {
                "action": "batch",
                "target": "user",
                "operations": [
                  {
                    "action": "patch",
                    "old_text": "Prefers concise diffs.",
                    "content": "Prefers concise diffs and direct peer tone.",
                    "matched_entry": "Work notes: builds on Windows. Prefers concise diffs."
                  }
                ]
              }
            }
            """;

        var proposal = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/c3e5.json", "c3e5.json", proposalJson);
        var res = await SelfImprovementWire.ApplyActionAsync(session, proposal, approve: true, Rpc, ("stored-2", "default"), CancellationToken.None);

        Assert.True(res.Succeeded);
        Assert.Contains("USER.md", res.Message);
        Assert.Equal("/home/otto/.hermes/memories/USER.md", writtenPath);
        Assert.Equal(
            "Work notes: builds on Windows. Prefers concise diffs and direct peer tone.\n§\nLikes lo-fi playlists.",
            writtenContent);
        Assert.Equal("/home/otto/.hermes/pending/memory/c3e5.json", renamedPath);
        Assert.Equal("c3e5.json.approved", renamedTo);
    }

    [Fact]
    public async Task ApplyAction_Tier3_DiscardRetiresViaRenameAndAbortLeavesFilesUntouched()
    {
        string? renamedTo = null;
        var writeCalled = false;

        await using var session = MakeTestSession((req, body) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            if (req.Method == HttpMethod.Post && path == "/api/fs/write-text")
                writeCalled = true;
            if (req.Method == HttpMethod.Delete && path == "/api/files")
                return JsonResponse(HttpStatusCode.Forbidden, """{"detail":"Path outside uploads directory"}""");
            if (req.Method == HttpMethod.Post && path == "/api/fs/rename")
            {
                renamedTo = JsonNode.Parse(body ?? "{}")!.AsObject().Str("name");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            }
            if (req.Method == HttpMethod.Get && path == "/api/fs/read-text")
                return JsonResponse(HttpStatusCode.OK, """{"path":"/home/otto/.hermes/memories/MEMORY.md","text":"Unrelated entry."}""");
            return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        });

        var proposal = SelfImprovementProposal.Parse(
            "/home/otto/.hermes/pending/memory/d9.json",
            "d9.json",
            """{"id":"d9","subsystem":"memory","target":"memory","action":"patch","old_text":"missing text","content":"replacement"}""");

        // Approve fails cleanly when old_text isn't found — never writes or retires the staged file.
        var approveRes = await SelfImprovementWire.ApplyActionAsync(session, proposal, approve: true, CancellationToken.None);
        Assert.False(approveRes.Succeeded);
        Assert.False(writeCalled);
        Assert.Null(renamedTo);

        // Discard succeeds by retiring via /api/fs/rename.
        var discardRes = await SelfImprovementWire.ApplyActionAsync(session, proposal, approve: false, CancellationToken.None);
        Assert.True(discardRes.Succeeded);
        Assert.Equal("d9.json.discarded", renamedTo);
    }

    [Fact]
    public void ProposalEditor_UpdatesNestedBatchAndFlatPayloadsCleanly()
    {
        const string batchJson = """
            {
              "id": "e1",
              "subsystem": "memory",
              "action": "batch",
              "payload": {
                "action": "batch",
                "target": "user",
                "operations": [
                  {
                    "action": "patch",
                    "old_text": "Prefers tea.",
                    "content": "Prefers green tea.",
                    "matched_entry": "Drinks: Prefers tea."
                  }
                ]
              }
            }
            """;

        var original = SelfImprovementProposal.Parse("/home/otto/.hermes/pending/memory/e1.json", "e1.json", batchJson);
        var editable = SelfImprovementProposalEditor.GetEditableText(original);
        Assert.False(editable.IsRawJson);
        Assert.Equal("Prefers green tea.", editable.Text);

        var (edited, err) = SelfImprovementProposalEditor.WithEditedText(original, "Prefers matcha.", isRawJson: false);
        Assert.Null(err);
        Assert.NotNull(edited);
        Assert.Equal("Prefers matcha.", edited.Content);
        Assert.Equal("Prefers tea.", edited.PreviousContent);

        var (ops, opErr) = MemoryProposalApplier.ParseOperations(edited);
        Assert.Null(opErr);
        Assert.NotNull(ops);
        Assert.Equal("Prefers matcha.", ops[0].Content);

        var (badJson, badErr) = SelfImprovementProposalEditor.WithEditedText(original, "{not json", isRawJson: true);
        Assert.Null(badJson);
        Assert.NotNull(badErr);
    }

    [Fact]
    public async Task ApplyAction_EditedProposal_SkipsRestAndSlashAndReturnsSnapshotDeltas()
    {
        var restOrSlashCalled = false;
        string? writtenContent = null;

        await using var session = MakeTestSession((req, body) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            if (path.StartsWith("/api/memory/pending/", StringComparison.Ordinal))
                restOrSlashCalled = true;
            if (req.Method == HttpMethod.Get && path == "/api/fs/read-text")
                return JsonResponse(HttpStatusCode.OK, """{"path":"/home/otto/.hermes/memories/USER.md","text":"Drinks: Prefers tea."}""");
            if (req.Method == HttpMethod.Post && path == "/api/fs/write-text")
            {
                writtenContent = JsonNode.Parse(body ?? "{}")!.AsObject().Str("content");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            }
            if (req.Method == HttpMethod.Delete && path == "/api/files")
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        });

        Task<JsonNode> Rpc(string _, JsonObject __, TimeSpan ___, CancellationToken ____)
        {
            restOrSlashCalled = true;
            return Task.FromResult<JsonNode>(new JsonObject { ["output"] = "ok" });
        }

        var original = SelfImprovementProposal.Parse(
            "/home/otto/.hermes/pending/memory/e2.json",
            "e2.json",
            """{"id":"e2","subsystem":"memory","target":"user","action":"patch","old_text":"Prefers tea.","content":"Prefers green tea."}""");
        var (edited, err) = SelfImprovementProposalEditor.WithEditedText(original, "Prefers iced oolong.", isRawJson: false);
        Assert.Null(err);

        var res = await SelfImprovementWire.ApplyActionAsync(
            session,
            edited!,
            approve: true,
            Rpc,
            ("s1", "default"),
            forceFilesystemApply: true,
            ct: CancellationToken.None);

        Assert.True(res.Succeeded);
        Assert.False(restOrSlashCalled);
        Assert.Equal("Drinks: Prefers iced oolong.", writtenContent);
        Assert.NotNull(res.AppliedChanges);
        var delta = Assert.Single(res.AppliedChanges);
        Assert.Equal("USER.md", delta.FileName);
        Assert.Equal("Drinks: Prefers tea.", delta.BeforeContent);
        Assert.Equal("Drinks: Prefers iced oolong.", delta.AfterContent);
    }

    [Fact]
    public void MemoryTextDiff_And_SnapshotStore_RoundTripCleanly()
    {
        var diff = MemoryTextDiff.ComputeLines("alpha\nbeta\ngamma", "alpha\nbeta updated\ngamma\ndelta", contextLines: 1);
        Assert.Contains(diff, d => d.Kind == MemoryDiffKind.Removed && d.Text == "beta");
        Assert.Contains(diff, d => d.Kind == MemoryDiffKind.Added && d.Text == "beta updated");
        Assert.Contains(diff, d => d.Kind == MemoryDiffKind.Added && d.Text == "delta");
        Assert.Empty(MemoryTextDiff.ComputeLines("same\ntext", "same\ntext"));

        var tempFile = Path.Combine(Path.GetTempPath(), $"hermes-snap-test-{Guid.NewGuid():N}.json");
        try
        {
            var store = new MemorySnapshotStore(tempFile);
            var s1 = store.Record("USER.md", "/home/otto/.hermes/memories/USER.md", "default", "Edit 1", "old1", "new1");
            var s2 = store.Record("SOUL.md", "/home/otto/.hermes/SOUL.md", "default", "Edit 2", "old2", "new2");

            var reloaded = new MemorySnapshotStore(tempFile);
            var list = reloaded.List();
            Assert.Equal(2, list.Count);
            Assert.Equal(s2.Id, list[0].Id);
            Assert.Equal(s1.Id, list[1].Id);

            Assert.True(reloaded.Delete(s1.Id));
            Assert.Single(new MemorySnapshotStore(tempFile).List());
        }
        finally
        {
            if (File.Exists(tempFile)) File.Delete(tempFile);
        }
    }

    [Fact]
    public async Task LiveMemoryWire_LoadsAndSavesUserMemoryAndSoulDocuments()
    {
        string? savedSoul = null;
        string? savedMemoryPath = null;
        string? savedMemoryBody = null;

        await using var session = MakeTestSession((req, body) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            var query = req.RequestUri.Query;
            if (req.Method == HttpMethod.Get && path == "/api/profiles")
            {
                return JsonResponse(HttpStatusCode.OK, """
                    {"profiles":[{"name":"default","path":"/home/otto/.hermes","is_default":true,"display_name":"Otto"}]}
                    """);
            }
            if (req.Method == HttpMethod.Get && path == "/api/config")
                return JsonResponse(HttpStatusCode.OK, """{"config":{"memory":{"user_char_limit":1500,"memory_char_limit":2500}}}""");
            if (req.Method == HttpMethod.Get && path == "/api/fs/read-text")
            {
                if (query.Contains("USER.md", StringComparison.Ordinal))
                    return JsonResponse(HttpStatusCode.OK, """{"path":"/home/otto/.hermes/memories/USER.md","text":"Entry one\n§\nEntry two"}""");
                if (query.Contains("MEMORY.md", StringComparison.Ordinal))
                    return JsonResponse(HttpStatusCode.OK, """{"path":"/home/otto/.hermes/memories/MEMORY.md","text":"Build note"}""");
            }
            if (req.Method == HttpMethod.Get && path == "/api/profiles/default/soul")
                return JsonResponse(HttpStatusCode.OK, """{"content":"Be direct and clear.","exists":true}""");
            if (req.Method == HttpMethod.Put && path == "/api/profiles/default/soul")
            {
                savedSoul = JsonNode.Parse(body ?? "{}")!.AsObject().Str("content");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            }
            if (req.Method == HttpMethod.Post && path == "/api/fs/write-text")
            {
                var obj = JsonNode.Parse(body ?? "{}")!.AsObject();
                savedMemoryPath = obj.Str("path");
                savedMemoryBody = obj.Str("content");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            }
            return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        });

        var loaded = await LiveMemoryWire.LoadAsync(session);
        Assert.Null(loaded.Error);
        Assert.Equal("default", loaded.ActiveProfile);
        Assert.NotNull(loaded.UserDoc);
        Assert.Equal(1500, loaded.UserDoc.CharLimit);
        Assert.Equal(2, MemoryProposalApplier.SplitEntries(loaded.UserDoc.Content).Count);
        Assert.NotNull(loaded.MemoryDoc);
        Assert.Equal(2500, loaded.MemoryDoc.CharLimit);
        Assert.NotNull(loaded.SoulDoc);
        Assert.Equal("Be direct and clear.", loaded.SoulDoc.Content);

        var (okUser, _) = await LiveMemoryWire.SaveAsync(session, loaded.UserDoc, "Entry one\n§\nEntry two\n§\nEntry three");
        Assert.True(okUser);
        Assert.Equal("/home/otto/.hermes/memories/USER.md", savedMemoryPath);
        Assert.Equal("Entry one\n§\nEntry two\n§\nEntry three", savedMemoryBody);

        var (okSoul, _) = await LiveMemoryWire.SaveAsync(session, loaded.SoulDoc, "Be direct, warm, and clear.");
        Assert.True(okSoul);
        Assert.Equal("Be direct, warm, and clear.", savedSoul);
    }

    private static GatewaySession MakeTestSession(Func<HttpRequestMessage, string?, HttpResponseMessage> handler)
    {
        var account = new StoredAccount("https://example.com:8642", "otto",
            Cookies: [new SavedCookie("hermes_session_at", "tok-test", "example.com", "/", null, true)]);
        return new GatewaySession(
            GatewayAddress.Validated(account.Url),
            account,
            new MemoryTokenStore(),
            new DelegateHandler(handler));
    }

    private static HttpResponseMessage JsonResponse(HttpStatusCode code, string json) =>
        new(code) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    private sealed class DelegateHandler(Func<HttpRequestMessage, string?, HttpResponseMessage> fn) : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var body = request.Content != null ? await request.Content.ReadAsStringAsync(cancellationToken) : null;
            return fn(request, body);
        }
    }
}
