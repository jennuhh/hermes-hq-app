using System.Net;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Artifacts;
using Hermes.Core.Auth;
using Hermes.Core.Net;
using Hermes.Core.PhoneCalls;
using Hermes.Core.Settings;
using Hermes.Core.Shell;
using Hermes.Core.Transcripts;
using Hermes.Typeset;

namespace Hermes.Core.Tests;

public class WindowsWave3SecurityTests
{
    private static string TempDir([CallerMemberName] string name = "")
    {
        var dir = Path.Combine(Path.GetTempPath(), "hqw-wave3-" + name + "-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(dir);
        return dir;
    }

    // ------------------------------------------------------------------ WCA-09: ArtifactIndex.PurgeAsync

    [Fact]
    public async Task Wca09_ArtifactIndexPurgeAsyncDeletesPersistedFileAndCancelsQueuedSaves()
    {
        var dir = TempDir();
        try
        {
            var path = Path.Combine(dir, "artifacts-index.json");
            var index = new ArtifactIndex(path) { SaveInterval = TimeSpan.Zero };
            var row = new ArtifactSessionRow { Id = "s-1", Profile = "default", Title = "Demo chat", MessageCount = 2, LastActive = 1000 };
            var artifact = new ArtifactRecord
            {
                Id = "default\u001Fs-1:https://example.com/doc",
                Kind = ArtifactKind.Link,
                Value = "https://example.com/doc",
                Href = "https://example.com/doc",
                Label = "Doc",
                SessionId = "s-1",
                Profile = "default",
                SessionTitle = "Demo chat",
                Timestamp = 1000,
            };

            await index.RunAsync([row], (_, _) => Task.FromResult(new List<ArtifactRecord> { artifact }), ["default"]);
            await index.FlushAsync();
            Assert.True(File.Exists(path));
            Assert.Single(index.Entries);

            // Queue a stale temp artifact alongside the index, then purge.
            File.WriteAllText(path + ".tmp", "stale");
            await index.PurgeAsync();

            Assert.Empty(index.Entries);
            Assert.False(File.Exists(path));
            Assert.False(File.Exists(path + ".tmp"));
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    // ------------------------------------------------------------------ WCA-09: NousRenewals.ForgetAccount

    [Fact]
    public async Task Wca09_NousRenewalsForgetAccountPurgesSpentSupersededAndUnsavedForTargetAccountOnly()
    {
        var renewals = new NousRenewals();
        var oldA = new NousTokens("acc-a-1", "ref-a-1", 1000, "user-a", 900);
        var newA = new NousTokens("acc-a-2", "ref-a-2", 5000, "user-a", 1000);
        var oldB = new NousTokens("acc-b-1", "ref-b-1", 1000, "user-b", 900);
        var newB = new NousTokens("acc-b-2", "ref-b-2", 5000, "user-b", 1000);

        var keepCalls = 0;
        await renewals.RenewAsync("acct-a", oldA,
            _ => Task.FromResult<NousRenewals.Outcome>(new NousRenewals.Outcome.Tokens(newA)),
            (_, _) => { keepCalls++; return false; }); // leave unsaved entry for acct-a too
        await renewals.RenewAsync("acct-b", oldB,
            _ => Task.FromResult<NousRenewals.Outcome>(new NousRenewals.Outcome.Tokens(newB)),
            (_, _) => true);

        Assert.True(renewals.IsSpent(oldA));
        Assert.True(renewals.IsSuperseded(oldA));
        Assert.True(renewals.IsSpent(oldB));
        Assert.True(renewals.IsSuperseded(oldB));

        renewals.ForgetAccount("acct-a", "user-a");

        Assert.False(renewals.IsSpent(oldA));
        Assert.False(renewals.IsSuperseded(oldA));
        Assert.Equal(oldA, renewals.Latest(oldA));

        // Account B's tracking remains intact.
        Assert.True(renewals.IsSpent(oldB));
        Assert.True(renewals.IsSuperseded(oldB));
        Assert.Equal(newB, renewals.Latest(oldB));

        // Unsaved retry for acct-a must not fire after ForgetAccount.
        var beforeRetry = keepCalls;
        renewals.RetryUnsaved();
        Assert.Equal(beforeRetry, keepCalls);
    }

    [Fact]
    public async Task Wca09_GatewaySessionSignOutAndEndSessionPurgeRenewalsCache()
    {
        var renewals = new NousRenewals();
        var oldPair = new NousTokens("acc-1", "ref-1", 100, "user-signout", 50);
        var newPair = new NousTokens("acc-2", "ref-2", 9_999_999_999, "user-signout", 100);
        var gw = GatewayAddress.Validated("http://127.0.0.1:9");
        var account = new StoredAccount(gw.ToString(), "nous:user-signout", Nous: newPair);
        var store = new MemoryTokenStore();
        var savedAccounts = new SavedAccounts();
        savedAccounts.Upsert(account);
        store.Write(savedAccounts.ToJson());

        await renewals.RenewAsync(account.Key, oldPair,
            _ => Task.FromResult<NousRenewals.Outcome>(new NousRenewals.Outcome.Tokens(newPair)),
            (_, _) => true);
        Assert.True(renewals.IsSpent(oldPair));
        Assert.True(renewals.IsSuperseded(oldPair));

        using var session = new GatewaySession(gw, account, store, new StubHandler(_ => JsonResponse(200, "{}")), renewals: renewals);
        await session.SignOutAsync();

        Assert.False(renewals.IsSpent(oldPair));
        Assert.False(renewals.IsSuperseded(oldPair));
        Assert.Null(session.Account.Nous);
    }

    // ------------------------------------------------------------------ WCA-09: FilePhoneHistoryStore Protection & Migration

    private sealed class XorPhoneProtector(byte key) : IPhoneHistoryProtector
    {
        public byte[] Protect(byte[] plain) => [.. plain.Select(b => (byte)(b ^ key))];
        public byte[]? Unprotect(byte[] stored) => [.. stored.Select(b => (byte)(b ^ key))];
    }

    private sealed class UnsupportedPhoneProtector : IPhoneHistoryProtector
    {
        public byte[] Protect(byte[] plain) => throw new PlatformNotSupportedException();
        public byte[]? Unprotect(byte[] stored) => null;
    }

    [Fact]
    public void Wca09_PhoneHistoryStoreSealsAtRestAndMigratesLegacyPlaintextJson()
    {
        var dir = TempDir();
        try
        {
            var sample = new PhoneCallRecord
            {
                Id = "call-1",
                AccountId = "acct-demo",
                To = "+15550100",
                TargetName = "Front Desk",
                Goal = "Confirm Tuesday appointment",
                State = PhoneCallState.Ended,
                Summary = "Confirmed for 10:00 AM",
            };

            // 1. Legacy plaintext JSON remains readable when opening with a protector.
            var plainStore = new FilePhoneHistoryStore(dir);
            plainStore.Save("acct-demo", [sample]);
            var filePath = plainStore.FilePathFor("acct-demo");
            var legacyBytes = File.ReadAllBytes(filePath);
            Assert.Contains("Confirm Tuesday appointment", Encoding.UTF8.GetString(legacyBytes));

            var protector = new XorPhoneProtector(0x5A);
            var sealedStore = new FilePhoneHistoryStore(dir, protector);
            var migrated = sealedStore.Load("acct-demo");
            Assert.Single(migrated);
            Assert.Equal("+15550100", migrated[0].To);
            Assert.Equal("Confirm Tuesday appointment", migrated[0].Goal);

            // 2. Saving with protector writes sealed header + opaque bytes (no plaintext phone number/goal on disk).
            sealedStore.Save("acct-demo", [sample]);
            var diskBytes = File.ReadAllBytes(filePath);
            Assert.True(diskBytes.AsSpan().StartsWith("HQPH1\0"u8));
            Assert.DoesNotContain("+15550100", Encoding.UTF8.GetString(diskBytes));
            Assert.DoesNotContain("Confirm Tuesday appointment", Encoding.UTF8.GetString(diskBytes));

            // 3. Round-trip load with same protector succeeds; wrong protector / no protector returns empty safely.
            var reloaded = sealedStore.Load("acct-demo");
            Assert.Single(reloaded);
            Assert.Equal("Confirmed for 10:00 AM", reloaded[0].Summary);
            Assert.Empty(new FilePhoneHistoryStore(dir).Load("acct-demo"));
            Assert.Empty(new FilePhoneHistoryStore(dir, new XorPhoneProtector(0xA5)).Load("acct-demo"));

            // 4. An unavailable protector must not create a plaintext file or overwrite sealed history.
            var unavailable = new FilePhoneHistoryStore(dir, new UnsupportedPhoneProtector());
            Assert.False(unavailable.Save("acct-fallback", [sample]));
            Assert.False(File.Exists(unavailable.FilePathFor("acct-fallback")));
            Assert.False(unavailable.Save("acct-demo", []));
            Assert.Single(sealedStore.Load("acct-demo"));
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    // ------------------------------------------------------------------ WCA-10: LoopbackRelay state + cap & SignIn iss

    [Fact]
    public async Task Wca10_LoopbackRelayRejectsBadStateWith400WithoutSettlingAndSurvivesMoreThanFourHits()
    {
        const string expectedState = "state-expected-9f8e7d6c";
        using var relay = new LoopbackRelay(expectedState);
        var wait = relay.WaitAsync(CancellationToken.None);
        using var http = new HttpClient();

        // 6 spoofed/stray hits (more than the old 4-connection DoS cap) must not settle or kill the relay.
        for (var i = 0; i < 6; i++)
        {
            var bad = await http.GetAsync(relay.RedirectUri + $"?error=cancelled&state=wrong-{i}");
            Assert.Equal(HttpStatusCode.BadRequest, bad.StatusCode);
            Assert.False(wait.IsCompleted);
        }
        var missingState = await http.GetAsync(relay.RedirectUri + "?code=injected");
        Assert.Equal(HttpStatusCode.BadRequest, missingState.StatusCode);
        Assert.False(wait.IsCompleted);

        // Matching state succeeds with 200 OK and settles the relay.
        var ok = await http.GetAsync(relay.RedirectUri + $"?code=real-code&state={expectedState}&iss=https%3A%2F%2Fgw.example.com");
        Assert.Equal(HttpStatusCode.OK, ok.StatusCode);
        var cb = await wait;
        Assert.Equal("real-code", cb.Code);
        Assert.Equal(expectedState, cb.State);
        Assert.Equal("https://gw.example.com", cb.Iss);
    }

    [Theory]
    [InlineData(null, "https://gw.example.com", true)]
    [InlineData("", "https://gw.example.com", true)]
    [InlineData("https://gw.example.com", "https://gw.example.com", true)]
    [InlineData("https://gw.example.com/", "https://gw.example.com", true)]
    [InlineData("https://gw.example.com", "https://gw.example.com/hermes", true)]
    [InlineData("https://gw.example.com/hermes", "https://gw.example.com/hermes", true)]
    [InlineData("https://gw.example.com/hermes/", "https://gw.example.com/hermes", true)]
    [InlineData("https://evil.example.com", "https://gw.example.com", false)]
    [InlineData("http://gw.example.com", "https://gw.example.com", false)]
    [InlineData("https://gw.example.com:8443", "https://gw.example.com", false)]
    [InlineData("https://user@gw.example.com", "https://gw.example.com", false)]
    [InlineData("https://gw.example.com?x=1", "https://gw.example.com", false)]
    [InlineData("https://gw.example.com#frag", "https://gw.example.com", false)]
    [InlineData("https://gw.example.com/other", "https://gw.example.com/hermes", false)]
    [InlineData("not-a-url", "https://gw.example.com", false)]
    public void Wca10_NousProtocolSameIssuerValidatesOriginAndBasePath(string? iss, string gatewayUrl, bool expected)
    {
        var gw = GatewayAddress.Validated(gatewayUrl);
        Assert.Equal(expected, NousProtocol.SameIssuer(iss, gw));
    }

    [Fact]
    public async Task Wca10_SignInNousAsyncRejectsMismatchedIssuerBeforeTokenExchange()
    {
        var tokenExchangeCalled = false;
        var gw = GatewayAddress.Validated("https://gw.example.com");
        var store = new MemoryTokenStore();
        var signIn = new SignIn(store, () => new StubHandler(req =>
        {
            if (req.RequestUri!.AbsolutePath == "/api/status")
                return JsonResponse(200, """{"auth_required":true,"auth_providers":["nous"],"auth_flows":["native_pkce"]}""");
            if (req.RequestUri.AbsolutePath == "/auth/native/token")
            {
                tokenExchangeCalled = true;
                return JsonResponse(200, """{"access_token":"a","refresh_token":"r","user_id":"u1","provider":"nous","expires_at":9999999999}""");
            }
            return JsonResponse(200, """{"user":"u1"}""");
        }));

        var ex = await Assert.ThrowsAsync<GatewayException>(() => signIn.NousAsync(gw, async authUrl =>
        {
            var q = LoopbackRelay.ParseQuery(authUrl.Query.TrimStart('?'));
            using var http = new HttpClient();
            await http.GetAsync($"{q["redirect_uri"]}?code=ok-code&state={Uri.EscapeDataString(q["state"])}&iss=https%3A%2F%2Fevil.example.com");
        }));

        Assert.Equal("nous-failed", ex.Code);
        Assert.False(tokenExchangeCalled);
    }

    // ------------------------------------------------------------------ WCA-11: CredentialPool, SettingsFile, MathEngine

    [Theory]
    [InlineData("openai")]
    [InlineData("anthropic; whoami")]
    [InlineData("anthropic && calc")]
    [InlineData("../evil")]
    [InlineData("")]
    public void Wca11_OAuthAddCommandRejectsNonOAuthOrInjectedProviders(string providerId)
    {
        Assert.Throws<ArgumentException>(() => CredentialPoolSupport.OAuthAddCommand(providerId, "Work"));
    }

    [Fact]
    public void Wca11_SettingsFileScrubsExpandedProviderKeyShapesAndPemPrivateKeys()
    {
        var fakeGoogle = "AIza" + new string('A', 35);
        var fakeAws = "AKIA" + "0123456789ABCDEF";
        var fakeAwsTemp = "ASIA" + "FEDCBA9876543210";
        var fakeGhPat = "github_pat_" + new string('a', 32);
        var fakeGitLab = "glpat-" + new string('b', 22);
        var fakeXai = "xai-" + new string('c', 24);
        var fakeGroq = "gsk_" + new string('d', 24);
        var fakeHf = "hf_" + new string('e', 24);
        var fakePem = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC\n-----END PRIVATE KEY-----";

        var config = new JsonObject
        {
            ["notes"] = new JsonObject
            {
                ["google"] = $"use {fakeGoogle} here",
                ["aws"] = $"id {fakeAws} and {fakeAwsTemp}",
                ["gh"] = fakeGhPat,
                ["gl"] = fakeGitLab,
                ["xai"] = fakeXai,
                ["groq"] = fakeGroq,
                ["hf"] = fakeHf,
                ["pem"] = fakePem,
                ["safe"] = "regular descriptive text for otto",
            },
        };

        var redacted = Encoding.UTF8.GetString(SettingsFile.FileData(config));
        foreach (var secret in new[] { fakeGoogle, fakeAws, fakeAwsTemp, fakeGhPat, fakeGitLab, fakeXai, fakeGroq, fakeHf, "BEGIN PRIVATE KEY", "MIIEvQIBADAN" })
            Assert.DoesNotContain(secret, redacted);
        Assert.Contains(SettingsFile.Placeholder, redacted);
        Assert.Contains("regular descriptive text for otto", redacted);
    }

    [Fact]
    public void Wca11_MathEngineEnforcesBitmapDimensionsInputLengthAndRecursionDepth()
    {
        // Oversized bitmap bounds return null without allocating huge buffers.
        var hugeFit = new MathFit("x", false, 17, 5000, 20, 0);
        Assert.Null(MathEngine.Draw(hugeFit, new MathColor(0, 0, 0), 1));

        // Large scale pushing a normal formula past MaxBitmapDimension returns null.
        var normalFit = MathTypeset.Fit("x^2 + 1", false, 17, MathEngine.Measurer)!;
        Assert.NotNull(MathEngine.Draw(normalFit, new MathColor(0, 0, 0), 1));
        Assert.Null(MathEngine.Draw(normalFit, new MathColor(0, 0, 0), 1000));

        // Direct input length > MaxInputLength returns null.
        var tooLong = string.Join("+", Enumerable.Repeat("x", 1500)); // 2999 chars
        Assert.True(tooLong.Length > MathEngine.MaxInputLength);
        Assert.Null(MathEngine.Measure(tooLong, 17, false));

        // Deeply nested \pmod macro recursion is bounded (no StackOverflowException).
        var deepPmod = "x";
        for (var i = 0; i < MathEngine.MaxRecursionDepth + 5; i++)
            deepPmod = $@"\pmod{{{deepPmod}}}";
        Assert.Null(MathEngine.Measure(deepPmod, 17, false));

        // Deeply nested LaTeX fractions are bounded in AsSwiftMath (no StackOverflowException).
        var deepFrac = "x";
        for (var i = 0; i < MathEngine.MaxRecursionDepth + 5; i++)
            deepFrac = $@"\frac{{1}}{{{deepFrac}}}";
        Assert.Null(MathEngine.Measure(deepFrac, 17, false));
    }

    // ------------------------------------------------------------------ WUW-09: AppTempFiles, ZoneIdentifier, ExplorerLaunch

    [Fact]
    public void Wuw09_AppTempFilesPurgesAppOwnedFoldersAndLogZipsOnly()
    {
        var root = TempDir();
        try
        {
            string[] dirsToPurge =
            [
                "HQNShare-0001", "HQNTileImage-0002", "HQNTiles-0003", "HQNMarkup-0004",
                "HQNPaste-0005", "HermesHQ-logs-0006", "HermesHQPages", "command-center-share",
            ];
            foreach (var d in dirsToPurge)
            {
                var full = Path.Combine(root, d);
                Directory.CreateDirectory(full);
                File.WriteAllText(Path.Combine(full, "sensitive.txt"), "demo");
            }
            var logZip = Path.Combine(root, "Hermes HQ Logs 2026-12-11 10.00.00.zip");
            File.WriteAllText(logZip, "zip-bytes");

            var keepDir = Path.Combine(root, "UnrelatedApp-123");
            Directory.CreateDirectory(keepDir);
            var keepFile = Path.Combine(root, "unrelated.txt");
            File.WriteAllText(keepFile, "keep");

            var removed = AppTempFiles.Purge(root);

            Assert.Equal(dirsToPurge.Length + 1, removed);
            foreach (var d in dirsToPurge)
                Assert.False(Directory.Exists(Path.Combine(root, d)));
            Assert.False(File.Exists(logZip));
            Assert.True(Directory.Exists(keepDir));
            Assert.True(File.Exists(keepFile));
        }
        finally
        {
            if (Directory.Exists(root)) Directory.Delete(root, true);
        }
    }

    [Fact]
    public void Wuw09_ZoneIdentifierAndExplorerLaunchAreSafe()
    {
        var dir = TempDir();
        try
        {
            var file = Path.Combine(dir, "report.pdf");
            File.WriteAllText(file, "pdf");

            string? writtenPath = null;
            string? writtenBody = null;
            Assert.True(ZoneIdentifier.TryMarkInternet(file, (p, b) => { writtenPath = p; writtenBody = b; }));
            Assert.Equal(Path.GetFullPath(file) + ":Zone.Identifier", writtenPath);
            Assert.Equal("[ZoneTransfer]\r\nZoneId=3\r\n", writtenBody);

            Assert.False(ZoneIdentifier.TryMarkInternet(Path.Combine(dir, "missing.pdf"), (_, _) => { }));
            Assert.Null(ZoneIdentifier.StreamPath(file + ":already"));

            var zipPath = Path.Combine(dir, "Hermes HQ Logs \"quoted\" & 1.zip");
            var psi = ExplorerLaunch.SelectFile(zipPath, @"C:\Windows");
            Assert.Equal(Path.Combine(@"C:\Windows", "explorer.exe"), psi.FileName);
            Assert.False(psi.UseShellExecute);
            Assert.Empty(psi.Arguments);
            Assert.Equal(["/select,", zipPath], psi.ArgumentList);
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    // ------------------------------------------------------------------ WUW-10: Shipping release automation gating contract

    [Fact]
    public void Wuw10_ShippingReleaseGatesAutomationHarnessWithoutBreakingCiDefaults()
    {
        var repoWindows = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "..", "..", "..", ".."));
        var csproj = File.ReadAllText(Path.Combine(repoWindows, "src", "HermesHQ.Windows", "HermesHQ.Windows.csproj"));
        Assert.Contains("HermesShipRelease", csproj);
        Assert.Contains("HERMES_SHIP_RELEASE", csproj);
        Assert.Contains(@"Compile Remove=""Services\ProofWalks*.cs""", csproj);
        Assert.Contains(@"Compile Remove=""Services\ReplyQuietReadback*.cs""", csproj);
        Assert.Contains(@"Compile Remove=""Features\Kanban\KanbanWalks.cs""", csproj);

        var buildPs1 = File.ReadAllText(Path.Combine(repoWindows, "scripts", "build.ps1"));
        Assert.Contains("-p:HermesShipRelease=true", buildPs1);
    }

    private sealed class StubHandler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(respond(request));
    }

    private static HttpResponseMessage JsonResponse(int status, string json) =>
        new((HttpStatusCode)status) { Content = new StringContent(json, Encoding.UTF8, "application/json") };
}
