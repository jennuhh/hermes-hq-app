using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.Browser;
using Hermes.Core.Net;
using Hermes.Core.Questions;

namespace Hermes.Core.Tests.Browser;

public class PreviewWorkspaceTests
{
    [Fact]
    public void VariantsStayIndependentAndRestoreOnlyForTheOwningChat()
    {
        var book = new PreviewWorkspace("chat-a");
        var addresses = new[] { "http://127.0.0.1:8080/?v=1#room", "http://127.0.0.1:8080/?v=2#room",
            "http://127.0.0.1:8080/?v=1#sky", "http://127.0.0.1:5173/?v=1#room", "https://127.0.0.1:8080/?v=1#room" };
        foreach (var url in addresses) book.Open(new Uri(url), fromAgent: true);
        Assert.Equal(addresses, book.Tabs.Select(t => t.Url!.AbsoluteUri));
        var first = book.Tabs.First();
        Assert.Same(first, book.Open(new Uri(addresses[0]), fromAgent: true));
        book.TogglePin(first);
        book.Select(book.Tabs.Last());
        var serialized = JsonSerializer.Serialize(book.Save());
        var other = new PreviewWorkspace("chat-b", JsonSerializer.Deserialize<PreviewWorkspace.Snapshot>(serialized));
        Assert.Equal(first.Id, Assert.Single(other.Tabs).Id);
        Assert.False(other.Active!.Shared);
        var restored = new PreviewWorkspace("chat-a", other.Save());
        Assert.Equal(addresses.Last(), restored.Active!.Url!.AbsoluteUri);
        Assert.All(restored.Tabs, t => Assert.False(t.Shared));
        other.TogglePin(other.Active);
        Assert.Equal(4, new PreviewWorkspace("chat-a", other.Save()).Tabs.Count());
        Assert.Single(new PreviewWorkspace("chat-b", other.Save()).Tabs);
    }

    [Fact]
    public void NeverSilentlyReplaceAPrivateOrPinnedPage()
    {
        var book = new PreviewWorkspace("draft");
        var user = book.Open(new Uri("https://example.com"))!;
        book.TogglePin(user);
        var agent = book.Open(user.Url!, fromAgent: true);
        Assert.NotSame(user, agent);
        Assert.False(user.Shared);
        for (var i = 2; i < PreviewWorkspace.Limit; i++) book.Open(new Uri("https://example.com/" + i));
        Assert.Null(book.Open(null));
        Assert.True(user.Pinned);
        Assert.Same(agent, book.Open(user.Url!, fromAgent: true));
        book.Close(agent!);
        Assert.Same(user, book.Active);
        book.Adopt("stored");
        Assert.Equal(PreviewWorkspace.Limit - 1, new PreviewWorkspace("stored", book.Save()).Tabs.Count());
        Assert.Single(new PreviewWorkspace("draft", book.Save()).Tabs);
    }

    [Theory]
    [InlineData("localhost:3000/test")]
    [InlineData("http://[::1]:3000/test")]
    [InlineData("http://127.1:3000/test")]
    [InlineData("http://server.localhost:3000/test")]
    public void LoopbackIsExplicitAndTheGrantIsOriginBound(string address)
    {
        Assert.IsType<PreviewTarget.Unreachable>(PreviewTarget.Parse(address));
        var local = Assert.IsType<PreviewTarget.Page>(PreviewTarget.Parse(address, allowLoopback: true)).Url;
        Assert.Equal("http", local.Scheme);
        Assert.True(PreviewWorkspace.MatchesLocalOrigin(local, new Uri(local,"/draft").AbsoluteUri));
        Assert.False(PreviewWorkspace.MatchesLocalOrigin(null, local.AbsoluteUri));
        Assert.False(PreviewWorkspace.MatchesLocalOrigin(local, new UriBuilder(local) { Port = 3001 }.Uri.AbsoluteUri));
        Assert.False(PreviewWorkspace.MatchesLocalOrigin(local, "https://example.com"));
        Assert.False(WebViewSecurityPolicy.IsAllowedPreviewNavigation(local.AbsoluteUri));
    }

    [Theory]
    [InlineData("javascript:alert(1)")]
    [InlineData("https://name@example.com")]
    [InlineData("https://example.com\r\n/something")]
    [InlineData("file://example.com/path")]
    [InlineData("ms-settings://example")]
    public void NoActiveContentCredentialsOrRemoteFiles(string address) =>
        Assert.IsType<PreviewTarget.Unreachable>(PreviewTarget.Parse(address, allowLoopback: true));

    [Fact]
    public void SuggestionsAreDistinctBoundedDismissibleAndScoped()
    {
        var book = new PreviewWorkspace("chat-a");
        var urls = PreviewWorkspace.DevelopmentUrls("See http://localhost:4173/a?v=1#page, https://example.com " +
            "then http://127.0.0.1:3000/?v=2#sky and http://localhost.example.com/").ToList();
        Assert.Equal(["http://localhost:4173/a?v=1#page", "http://127.0.0.1:3000/?v=2#sky"], urls);
        foreach (var i in Enumerable.Range(0, 8)) book.Suggest("http://localhost:5173/?v=" + i);
        book.Suggest("http://localhost:5173/?v=5");
        Assert.Equal(4, book.Recent.Count);
        Assert.EndsWith("?v=5", book.Recent.Last());
        book.Dismiss(book.Recent.Last());
        Assert.Equal(3, book.Recent.Count);
        Assert.Empty(new PreviewWorkspace("chat-b", book.Save()).Recent);
        Assert.Equal(book.Recent, new PreviewWorkspace("chat-a", book.Save()).Recent);
    }

    [Fact]
    public void ActionsUseWhitelistedArgumentsAndNoGatewayScripts()
    {
        Assert.Null(PreviewActions.Script(new JsonObject { ["action"] = "vault" }, ""));
        Assert.Null(PreviewActions.Script(new JsonObject { ["action"] = "evaluate" }, ""));
        var script = PreviewActions.Script(new JsonObject { ["action"] = "type", ["text"] = "</script>",
            ["expression"] = "unexpectedCode", ["session_id"] = "hidden-id" }, "https://example.com");
        Assert.NotNull(script);
        Assert.DoesNotContain("unexpectedCode", script);
        Assert.DoesNotContain("hidden-id", script);
        Assert.DoesNotContain("</script>", script);
    }

    [Fact]
    public async Task OnlyLiveRequestsReachTheSurfaceAndAStaleAnswerDeclines()
    {
        var transport = new FakeQuestionTransport();
        using var center = new QuestionCenter(transport);
        var open = new TaskCompletionSource<string?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var calls = 0;
        center.PreviewHandler = request => { calls++; return open.Task; };
        var r = new ServerRequest("preview-1", "preview.act", new JsonObject(), "chat-a", false, 1);
        center.Delivered(r);
        center.Delivered(r);
        center.Delivered(r with { Id = "preview-2", Replayed = true });
        center.PreviewHandler = request => Task.FromResult<string?>("visible page");
        center.Delivered(r with { Id = "preview-3", Method = "preview.read" });
        open.SetResult("stale");
        for (var i = 0; i < 200 && transport.Frames.Count < 3; i++) await Task.Delay(10);
        Assert.Equal(1, calls);
        Assert.Equal(3, transport.Frames.Count);
        var frames = transport.Frames.ToDictionary(frame => frame.Str("id")!);
        Assert.Equal(4404, frames["preview-1"].Get("error").Int("code"));
        Assert.Equal(4404, frames["preview-2"].Get("error").Int("code"));
        Assert.Equal("visible page", frames["preview-3"].Get("result").Str("value"));
    }
}
