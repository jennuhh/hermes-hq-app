using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Jobs;
using Hermes.Core.Net;
using Xunit;

namespace Hermes.Core.Tests;

public class JobsListCacheTests
{
    private sealed class MemoryTokenStore : ITokenStore
    {
        private string? _json;
        public string? Read() => _json;
        public void Write(string json) => _json = json;
        public void Delete() => _json = null;
    }

    [Fact]
    public async Task SingleCallerFailureDoesNotLeakUnobservedTaskExceptionAndRetriesCleanly()
    {
        var unobserved = new List<Exception>();
        EventHandler<UnobservedTaskExceptionEventArgs> handler = (_, args) =>
        {
            lock (unobserved) unobserved.Add(args.Exception);
            args.SetObserved();
        };

        TaskScheduler.UnobservedTaskException += handler;
        try
        {
            const string url = "http://127.0.0.1:9999";
            await using var session = new GatewaySession(
                GatewayAddress.Validated(url),
                new StoredAccount(url, "test"),
                new MemoryTokenStore());
            var cache = JobsListCache.For(session);

            await Assert.ThrowsAsync<GatewayException>(() =>
                cache.ReadAsync("default", () => Task.FromException<JsonNode?>(
                    new GatewayException("offline", "Can't reach the gateway."))));

            await Task.Delay(50);
            GC.Collect();
            GC.WaitForPendingFinalizers();
            GC.Collect();

            lock (unobserved)
            {
                Assert.Empty(unobserved);
            }

            var calls = 0;
            var ok = await cache.ReadAsync("default", () =>
            {
                calls++;
                return Task.FromResult<JsonNode?>(new JsonObject());
            });
            Assert.NotNull(ok);
            Assert.Equal(1, calls);
        }
        finally
        {
            TaskScheduler.UnobservedTaskException -= handler;
        }
    }
}
