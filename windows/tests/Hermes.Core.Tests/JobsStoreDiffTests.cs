using System.Text.Json.Nodes;
using Hermes.Core.Jobs;

namespace Hermes.Core.Tests;

public class JobsStoreDiffTests
{
    private sealed class FakeApi() : JobsApi(null!)
    {
        public List<(string Method, string Path)> Calls { get; } = [];
        public Func<HttpMethod, string, JsonNode?> Answer { get; set; } = (_, _) => null;

        public override Task<JsonNode?> SendAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, TimeSpan? timeout = null, CancellationToken ct = default)
        {
            lock (Calls) Calls.Add((method.Method, path));
            return Task.FromResult(Answer(method, path));
        }
    }

    [Fact]
    public async Task UnorderedListMatchingSortedJobsDoesNotNotifyOrRePollWorking()
    {
        var api = new FakeApi
        {
            // Intentionally unsorted server order ("Zeta" before "Alpha")
            Answer = (_, path) => path == JobsApi.ListPath
                ? JsonNode.Parse("""[{"id":"2","name":"Zeta job"},{"id":"1","name":"Alpha job"}]""")
                : path == JobsApi.BotWorkingPath
                    ? JsonNode.Parse("""{"jobs":[{"profile":"default","id":"1","status":"claimed"}]}""")
                    : null,
        };
        using var store = new JobsStore(api);

        await store.RefreshAsync();
        Assert.Equal(["Alpha job", "Zeta job"], store.Jobs.Select(j => j.Name ?? "").ToArray());
        Assert.Equal(1, api.Calls.Count(c => c.Path == JobsApi.BotWorkingPath));

        var changedCount = 0;
        store.Changed += () => Interlocked.Increment(ref changedCount);

        // Bypass the 15s JobsListCache so the server actually returns the unsorted list again —
        // must still not notify or re-poll cron/working.
        api.ForgetList("all");
        await store.RefreshAsync();
        Assert.Equal(2, api.Calls.Count(c => c.Path == JobsApi.ListPath));
        Assert.Equal(0, changedCount);
        Assert.Equal(1, api.Calls.Count(c => c.Path == JobsApi.BotWorkingPath));
    }

    [Fact]
    public async Task ActualJobStateChangeFiresChangedNotification()
    {
        var status = "idle";
        var api = new FakeApi
        {
            Answer = (_, path) => path == JobsApi.ListPath
                ? JsonNode.Parse($$"""[{"id":"2","name":"Zeta job"},{"id":"1","name":"Alpha job","last_status":"{{status}}"}]""")
                : path == JobsApi.BotWorkingPath
                    ? JsonNode.Parse("""{"jobs":[]}""")
                    : null,
        };
        using var store = new JobsStore(api);

        await store.RefreshAsync();

        var changedCount = 0;
        store.Changed += () => Interlocked.Increment(ref changedCount);

        status = "ok";
        api.ForgetList("all");
        await store.RefreshAsync();
        Assert.True(changedCount >= 1);
    }
}
