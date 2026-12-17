using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Briefs;
using Hermes.Core.Net;
using Hermes.Core.SelfImprovement;
using Xunit;

namespace Hermes.Core.Tests;

public sealed class Phase6HouseholdTests
{
    private sealed class FakeHandler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public List<(HttpMethod Method, string PathAndQuery, string? Body)> Requests { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var body = request.Content != null ? await request.Content.ReadAsStringAsync(cancellationToken) : null;
            Requests.Add((request.Method, request.RequestUri?.PathAndQuery ?? "", body));
            return respond(request);
        }
    }

    private static GatewaySession MakeSession(FakeHandler handler)
    {
        var account = new StoredAccount("https://example.com:9119", "otto",
            Cookies: [new SavedCookie("hermes_session_at", "tok-test", "example.com", "/", null, true)]);
        return new GatewaySession(
            GatewayAddress.Validated(account.Url),
            account,
            new MemoryTokenStore(),
            handler);
    }

    private static HttpResponseMessage JsonResp(HttpStatusCode code, string json) =>
        new(code) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    [Fact]
    public void ParseStatus_ParsesLiveHouseholdReceipt()
    {
        var raw = """
            {"ok":true,"plugin":"limen-household","version":"0.1.0",
             "caps":{"memory":{"limit":120000,"used":119923},"user":{"limit":54000,"used":52995}},
             "counts":{"live_claims":309,"staged":0,"briefs_triaged":0},
             "write_enabled":false}
            """;

        var status = LimenHouseholdWire.ParseStatus(JsonNode.Parse(raw));
        Assert.NotNull(status);
        Assert.True(status!.Ok);
        Assert.Equal("limen-household", status.Plugin);
        Assert.Equal("0.1.0", status.Version);
        Assert.Equal(120000, status.MemoryCap!.Limit);
        Assert.Equal(119923, status.MemoryCap.Used);
        Assert.Equal(54000, status.UserCap!.Limit);
        Assert.Equal(52995, status.UserCap.Used);
        Assert.Equal(309, status.LiveClaimsCount);
        Assert.False(status.WriteEnabled);
    }

    [Fact]
    public void ParseClaims_AndLongSupersedesChainWindowing_Handles756ClaimHistorySafely()
    {
        var chainJson = string.Join(",", Enumerable.Range(1, 756).Select(i => $"\"c_{i:x8}\""));
        var raw = $$"""
            [
              {"index":1,"target":"memory","chars":393,"claim_id":"c_84e20c5681cd",
               "supersedes_chain":[{{chainJson}}],"protected":false,"text":"Live context entry"},
              {"index":2,"target":"user","chars":120,"claim_id":"c_99aabbccdd",
               "supersedes_chain":[],"protected":true,"text":"Protected user claim"}
            ]
            """;

        var cards = LimenHouseholdWire.ParseClaims(JsonNode.Parse(raw));
        Assert.Equal(2, cards.Count);
        Assert.Equal(756, cards[0].SupersedesChain.Count);
        Assert.False(cards[0].Protected);
        Assert.Equal("756 prior claims", HouseholdViewHelpers.FormatChainBadge(cards[0].SupersedesChain.Count));
        Assert.True(cards[1].Protected);

        var lineage = Enumerable.Range(1, 756)
            .Select(i => new HouseholdLineageEntry($"c_{i:x8}", $"2026-10-19T{i % 24:00}:00:00Z", "supersede", null, $"Version {i}", null))
            .ToList();
        var (visible, hidden, oldest) = HouseholdViewHelpers.SliceLineageNewestFirst(lineage, takeNewest: 15);
        Assert.Equal(15, visible.Count);
        Assert.Equal("c_000002f4", visible[0].Id); // 756 in hex
        Assert.Equal(741, hidden);
        Assert.NotNull(oldest);
        Assert.Equal("c_00000001", oldest!.Id);
    }

    [Fact]
    public async Task ApplyActionAsync_StopsOn409WriteDisabled_NeverFallsBackToRawFileWrite()
    {
        var fsWriteAttempted = false;
        var handler = new FakeHandler(req =>
        {
            var path = req.RequestUri!.AbsolutePath;
            if (path.EndsWith("/api/plugins/limen-household/pending/p-1/apply", StringComparison.Ordinal))
                return JsonResp(HttpStatusCode.Conflict, """{"error":"write_disabled"}""");
            if (path.Contains("/api/fs/write-text", StringComparison.Ordinal))
                fsWriteAttempted = true;
            return JsonResp(HttpStatusCode.NotFound, """{"error":"not_found"}""");
        });

        var session = MakeSession(handler);
        var proposal = SelfImprovementProposal.Parse("~/.hermes/pending/memory/p-1.json", "p-1.json",
            """{"id":"p-1","subsystem":"memory","action":"add","target":"user","content":"Test"}""");

        var res = await SelfImprovementWire.ApplyActionAsync(session, proposal, approve: true, CancellationToken.None);
        Assert.False(res.Succeeded);
        Assert.Contains("write_disabled", res.Message, StringComparison.OrdinalIgnoreCase);
        Assert.False(fsWriteAttempted);
    }

    [Fact]
    public void ParseWriteResponses_Handles200ReceiptsAnd409PreflightAndDiscard()
    {
        var applyOk = LimenHouseholdWire.ParsePendingApplyResponse(200,
            """{"applied_ops":[{"kind":"supersede","target":"memory"}],"publish":"ok","verify":"clean","backups":"/tmp/bak"}""");
        Assert.True(applyOk.Succeeded);
        Assert.Contains("publish: ok", applyOk.Message);
        Assert.Contains("verify: clean", applyOk.Message);

        var preflight = LimenHouseholdWire.ParsePendingApplyResponse(409,
            """{"error":"preflight_failed","reason":"USER.md drifted from claims.jsonl"}""");
        Assert.False(preflight.Succeeded);
        Assert.True(preflight.PreflightFailed);
        Assert.Contains("drifted", preflight.Message);

        var discardOk = LimenHouseholdWire.ParsePendingDiscardResponse(200,
            """{"id":"p-1","discarded":true,"path":"~/.hermes/pending/memory/rejected/p-1.json"}""");
        Assert.True(discardOk.Succeeded);
        Assert.Contains("recoverable", discardOk.Message);

        var markLocked = LimenHouseholdWire.ParseBriefMarkResponse(409, """{"error":"write_disabled"}""");
        Assert.False(markLocked.Succeeded);
        Assert.True(markLocked.WriteDisabled);
    }

    [Fact]
    public void BriefMatcher_MatchesByIdOrDocumentPathStem()
    {
        var entry = new BriefEntry(
            Id: "brief-1",
            JobName: "Morning Digest",
            Body: "All quiet.",
            Timestamp: DateTimeOffset.UtcNow,
            Profile: "default",
            SessionId: "s1",
            DocumentPath: "/home/otto/.hermes/briefs/2026-12-17-morning.md",
            IsFullBody: true);

        IReadOnlyList<HouseholdBriefTriage> triages =
        [
            new("2026-12-17-morning", "/home/otto/.hermes/briefs/2026-12-17-morning.md", "2026-12-17T14:00:00Z", "reviewed", Flagged: true),
        ];

        var matched = HouseholdViewHelpers.MatchBrief(entry, triages);
        Assert.NotNull(matched);
        Assert.True(matched!.IsReviewed);
        Assert.True(matched.Flagged);
        Assert.Equal("reviewed", matched.Verdict);
    }
}
