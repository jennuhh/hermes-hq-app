using System.IO.Compression;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Capabilities;
using Hermes.Core.Composer;
using Hermes.Core.Net;
using Hermes.Core.PhoneCalls;
using Hermes.Core.Settings;
using Hermes.Core.Updates;
using Hermes.Core.Voice;
using Xunit;

namespace Hermes.Core.Tests;

/// Comprehensive unit & regression tests for Wave 1 Windows Core & Services security fixes:
/// - SEC-H01 / WCA-01: Plugin update consent & TOCTOU verification fail-closed
/// - SEC-H02 / WCA-07 + PAR-02: Grok Live & GPT Live WebSocket wss:// + host pinning + no UserInfo
/// - SEC-H15 + SEC-M19 / WCA-02 + WUW-07 + WCA-03: Updater mandatory SHA256SUMS, Authenticode, GitHub host allowlist, safe ZIP extraction, static parameterized PS script
/// - SEC-H03 / PAR-03: samplehost key, call history & setup purge on Sign Out / Remove Gateway
/// - SEC-H13 / WCA-05: OAuth URL validation (https://, empty UserInfo)
public sealed class WindowsCoreSecurityFixesTests
{
    private static string RepoWindowsRoot()
    {
        var dir = AppContext.BaseDirectory;
        while (dir != null && !File.Exists(Path.Combine(dir, "HermesHQ.sln")))
            dir = Directory.GetParent(dir)?.FullName;
        Assert.NotNull(dir);
        return dir!;
    }

    private static string ReadRepoFile(params string[] parts) =>
        File.ReadAllText(Path.Combine([RepoWindowsRoot(), .. parts])).ReplaceLineEndings("\n");

    private static HttpResponseMessage JsonResponse(HttpStatusCode status, string json) =>
        new(status) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    private static GatewaySession MakeSession(Func<HttpRequestMessage, HttpResponseMessage> responder)
    {
        const string url = "https://gw.example";
        var handler = new StubHandler(responder);
        var account = new StoredAccount(url, "demo");
        return new GatewaySession(GatewayAddress.FromTyped(url), account, new MemoryTokenStore(), handler);
    }

    private sealed class StubHandler(Func<HttpRequestMessage, HttpResponseMessage> responder) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(responder(request));
    }

    // ---------------------------------------------------------------- SEC-H01 / WCA-01

    [Theory]
    [InlineData("""{"state":"failed","held":{"kind":"capabilities","changed":false,"now":["Shell: exec"]}}""")]
    [InlineData("""{"state":"failed","held":{"kind":"capabilities","changed":true,"now":["Shell: exec"]}}""")]
    [InlineData("""{"state":"failed","held":{"kind":"findings","changed":false,"now":[["high","exec","a.py",1]]}}""")]
    [InlineData("""{"state":"failed","held":{"kind":"findings","changed":true,"now":[["high","exec","a.py",1]]}}""")]
    [InlineData("""{"state":"failed","held":{"kind":"packages","changed":false,"now":"evil-pkg"}}""")]
    [InlineData("""{"state":"failed","held":{"kind":"packages","changed":true,"now":"evil-pkg"}}""")]
    public async Task PluginUpdateConsentWithoutCallbackFailsClosedOnAnyHeldPrompt(string heldJobJson)
    {
        var posts = 0;
        using var session = MakeSession(req =>
        {
            if (req.Method == HttpMethod.Post && req.RequestUri!.AbsolutePath == PluginUpdateConsent.Route)
            {
                posts++;
                return JsonResponse(HttpStatusCode.OK, """{"job":"j-1"}""");
            }
            return JsonResponse(HttpStatusCode.OK, heldJobJson);
        });

        var result = await PluginUpdateConsent.ApplyAsync(
            session,
            "default",
            "example-plugin",
            new PluginUpdateConsent.Approved(packages: "initial-pkg"),
            pollInterval: TimeSpan.FromMilliseconds(1),
            maxLooks: 5);

        var failed = Assert.IsType<PluginUpdateCopyResult.Failed>(result);
        Assert.Equal(PluginUpdateWords.ChangedSince, failed.Reason);
        Assert.Equal(1, posts); // Never silently re-submitted!
    }

    [Theory]
    [InlineData("""{"state":"failed","held":{"kind":"capabilities","changed":true,"now":["Shell: exec"]}}""")]
    [InlineData("""{"state":"failed","held":{"kind":"findings","changed":true,"now":[["high","exec","a.py",1]]}}""")]
    [InlineData("""{"state":"failed","held":{"kind":"packages","changed":true,"now":"mutated-pkg"}}""")]
    public async Task PluginUpdateConsentFailsClosedOnChangedTrueEvenWithInteractiveCallback(string heldJobJson)
    {
        var posts = 0;
        var callbackCalled = false;
        using var session = MakeSession(req =>
        {
            if (req.Method == HttpMethod.Post && req.RequestUri!.AbsolutePath == PluginUpdateConsent.Route)
            {
                posts++;
                return JsonResponse(HttpStatusCode.OK, """{"job":"j-1"}""");
            }
            return JsonResponse(HttpStatusCode.OK, heldJobJson);
        });

        var outcome = await PluginUpdateConsent.ApplyAutoAsync(
            session,
            "default",
            "example-plugin",
            new PluginUpdateConsent.Approved(packages: "initial-pkg"),
            pollInterval: TimeSpan.FromMilliseconds(1),
            retryDelay: TimeSpan.FromMilliseconds(1),
            maxLooks: 5,
            confirmHeld: (_, _) => { callbackCalled = true; return Task.FromResult(true); });

        var failed = Assert.IsType<PluginUpdateCopyResult.Failed>(outcome.Result);
        Assert.Equal(PluginUpdateWords.ChangedSince, failed.Reason);
        Assert.Equal(1, posts);
        Assert.False(callbackCalled);
    }

    [Fact]
    public async Task PluginUpdateConsentDeclinedStopsAndDoesNotResubmit()
    {
        var posts = 0;
        using var session = MakeSession(req =>
        {
            if (req.Method == HttpMethod.Post && req.RequestUri!.AbsolutePath == PluginUpdateConsent.Route)
            {
                posts++;
                return JsonResponse(HttpStatusCode.OK, """{"job":"j-1"}""");
            }
            return JsonResponse(HttpStatusCode.OK, """{"state":"failed","held":{"kind":"capabilities","changed":false,"now":["Tools: run_shell"]}}""");
        });

        var outcome = await PluginUpdateConsent.ApplyAutoAsync(
            session,
            "default",
            "example-plugin",
            new PluginUpdateConsent.Approved(packages: "safe-pkg"),
            pollInterval: TimeSpan.FromMilliseconds(1),
            retryDelay: TimeSpan.FromMilliseconds(1),
            maxLooks: 5,
            confirmHeld: (_, _) => Task.FromResult(false));

        Assert.IsType<PluginUpdateCopyResult.Declined>(outcome.Result);
        Assert.Equal(1, posts);
        Assert.False(outcome.Approved.AcceptCapabilities);
        Assert.False(outcome.Approved.Force);
    }

    [Fact]
    public async Task PluginUpdateConsentInteractiveApprovalOnlySetsApprovedFlag()
    {
        var bodies = new List<JsonObject>();
        using var session = MakeSession(req =>
        {
            if (req.Method == HttpMethod.Post && req.RequestUri!.AbsolutePath == PluginUpdateConsent.Route)
            {
                var text = req.Content!.ReadAsStringAsync().GetAwaiter().GetResult();
                bodies.Add((JsonObject)JsonNode.Parse(text)!);
                return JsonResponse(HttpStatusCode.OK, $$"""{"job":"j-{{bodies.Count}}"}""");
            }
            if (req.RequestUri!.AbsolutePath.EndsWith("/j-1", StringComparison.Ordinal))
                return JsonResponse(HttpStatusCode.OK, """{"state":"failed","held":{"kind":"capabilities","changed":false,"now":["Tools: read_notes"]}}""");
            return JsonResponse(HttpStatusCode.OK, """{"state":"done","unchanged":false}""");
        });

        var outcome = await PluginUpdateConsent.ApplyAutoAsync(
            session,
            "default",
            "notes",
            new PluginUpdateConsent.Approved(packages: "pyyaml"),
            pollInterval: TimeSpan.FromMilliseconds(1),
            retryDelay: TimeSpan.FromMilliseconds(1),
            maxLooks: 5,
            confirmHeld: (prompt, _) =>
            {
                var caps = Assert.IsType<PluginUpdateConsent.HeldPrompt.Capabilities>(prompt);
                Assert.Equal(["Tools: read_notes"], caps.Value);
                Assert.False(caps.Changed);
                return Task.FromResult(true);
            });

        Assert.IsType<PluginUpdateCopyResult.DoneNeedsRestart>(outcome.Result);
        Assert.Equal(2, bodies.Count);
        Assert.False(bodies[0]["accept_capabilities"]!.GetValue<bool>());
        Assert.False(bodies[0]["force"]!.GetValue<bool>());
        Assert.True(bodies[1]["accept_capabilities"]!.GetValue<bool>());
        Assert.False(bodies[1]["force"]!.GetValue<bool>()); // Force was NOT blindly enabled!
    }

    [Fact]
    public void PluginUpdateFlowNeverAutoAcceptsOrAutoForcesWithoutUserConfirmation()
    {
        var src = ReadRepoFile("src", "HermesHQ.Windows", "Features", "Capabilities", "PluginUpdateFlow.cs");
        Assert.DoesNotContain("Accept: true, Force: true", src);
        Assert.DoesNotContain("acceptCapabilities: true,\n                            force: true", src);
        Assert.Contains("new PluginAction.Update(plugin.Name, Accept: accept, Force: force)", src);
        Assert.Contains("ConfirmCapabilitiesAsync", src);
        Assert.Contains("ConfirmFindingsAsync", src);
        Assert.Contains("ConfirmPackagesAsync", src);
        Assert.Contains("Changed: false", src);
    }

    // ---------------------------------------------------------------- SEC-H02 / WCA-07 + PAR-02

    [Theory]
    [InlineData("wss://api.x.ai/v1/realtime", true)]
    [InlineData("wss://api.x.ai:443/v1/realtime?model=grok", true)]
    [InlineData("ws://api.x.ai/v1/realtime", false)]
    [InlineData("https://api.x.ai/v1/realtime", false)]
    [InlineData("wss://evil.example/v1/realtime", false)]
    [InlineData("wss://api.x.ai.evil.example/v1/realtime", false)]
    [InlineData("wss://user:pass@api.x.ai/v1/realtime", false)]
    [InlineData("wss://@api.x.ai/v1/realtime", false)]
    [InlineData("ws://127.0.0.1:8765/realtime", false)]
    public void GrokLiveSessionParseEnforcesWssHostPinAndNoUserInfo(string rawUrl, bool shouldAccept)
    {
        var node = new JsonObject
        {
            ["client_secret"] = "eph-secret",
            ["ws_url"] = rawUrl,
            ["voice"] = "Ara",
        };
        var parsed = GrokLiveSession.Parse(node);
        if (shouldAccept)
        {
            Assert.NotNull(parsed);
            Assert.Equal(new Uri(rawUrl), parsed!.WebSocketUrl);
        }
        else
        {
            Assert.Null(parsed);
        }
    }

    [Theory]
    [InlineData("wss://api.openai.com/v1/realtime?model=gpt-4o-realtime", true)]
    [InlineData("wss://api.openai.com:443/v1/realtime", true)]
    [InlineData("ws://api.openai.com/v1/realtime", false)]
    [InlineData("https://api.openai.com/v1/realtime", false)]
    [InlineData("wss://evil.example/v1/realtime", false)]
    [InlineData("wss://api.openai.com.evil.example/v1/realtime", false)]
    [InlineData("wss://user:pass@api.openai.com/v1/realtime", false)]
    [InlineData("wss://@api.openai.com/v1/realtime", false)]
    [InlineData("ws://127.0.0.1:8765/realtime", false)]
    public void VoiceWireParseLeaseEnforcesWssHostPinAndNoUserInfo(string rawUrl, bool shouldAccept)
    {
        var node = new JsonObject
        {
            ["client_secret"] = "eph-token",
            ["ws_url"] = rawUrl,
            ["model"] = "gpt-4o-realtime",
        };
        var lease = VoiceWire.ParseLease(node);
        if (shouldAccept)
        {
            Assert.NotNull(lease);
            Assert.Equal(new Uri(rawUrl), lease!.Endpoint);
        }
        else
        {
            Assert.Null(lease);
        }
    }

    [Fact]
    public void LiveVoiceParsersAllowOmittedEndpointAndDebugLoopbackOptIn()
    {
        var grokDefault = GrokLiveSession.Parse(new JsonObject { ["client_secret"] = "sec" });
        Assert.NotNull(grokDefault);
        Assert.Equal(GrokLiveSession.DefaultEndpoint, grokDefault!.WebSocketUrl);

        var gptDefault = VoiceWire.ParseLease(new JsonObject { ["client_secret"] = "sec" });
        Assert.NotNull(gptDefault);
        Assert.Null(gptDefault!.Endpoint);

#if DEBUG
        var debugLoopback = new Uri("ws://127.0.0.1:9999/v1/realtime");
        Assert.False(LiveVoiceEndpoints.IsAllowedGrok(debugLoopback));
        Assert.True(LiveVoiceEndpoints.IsAllowedGrok(debugLoopback, allowDebugLoopback: true));
        Assert.False(LiveVoiceEndpoints.IsAllowedOpenAi(debugLoopback));
        Assert.True(LiveVoiceEndpoints.IsAllowedOpenAi(debugLoopback, allowDebugLoopback: true));
        Assert.False(LiveVoiceEndpoints.IsAllowedOpenAi(new Uri("ws://user@127.0.0.1:9999/v1/realtime"), allowDebugLoopback: true));
#endif
    }

    [Fact]
    public void WindowsLiveVoiceTransportValidatesEndpointsBeforeSendingBearerToken()
    {
        var src = ReadRepoFile("src", "HermesHQ.Windows", "Features", "Voice", "WindowsVoiceAudio.cs");
        Assert.Contains("LiveVoiceEndpoints.IsAllowedGrok(endpoint)", src);
        Assert.Contains("LiveVoiceEndpoints.IsAllowedOpenAi(endpoint)", src);
    }

    // ---------------------------------------------------------------- SEC-H15 + SEC-M19 / WCA-02 + WUW-07 + WCA-03

    [Theory]
    [InlineData("https://github.com/mrcharlesiv/hermes-hq-app/releases/download/win-v1.0.0/HermesHQ-win-x64.zip", true)]
    [InlineData("https://objects.githubusercontent.com/github-production-release-asset/123", true)]
    [InlineData("https://release-assets.githubusercontent.com/github-production-release-asset/123", true)]
    [InlineData("https://api.github.com/repos/mrcharlesiv/hermes-hq-app/releases", true)]
    [InlineData("http://github.com/mrcharlesiv/hermes-hq-app/releases/download/win-v1.0.0/HermesHQ-win-x64.zip", false)]
    [InlineData("https://example.invalid/HermesHQ-win-x64.zip", false)]
    [InlineData("https://github.com.evil.example/HermesHQ-win-x64.zip", false)]
    [InlineData("https://user:pass@github.com/mrcharlesiv/hermes-hq-app/releases", false)]
    [InlineData("https://@github.com/mrcharlesiv/hermes-hq-app/releases", false)]
    [InlineData("file:///C:/Windows/System32/calc.exe", false)]
    [InlineData("javascript:alert(1)", false)]
    public void WindowsAppUpdaterAllowlistsOnlyGitHubHttpsUrlsWithoutUserInfo(string url, bool expected)
    {
        Assert.Equal(expected, WindowsAppUpdater.IsAllowedGitHubUrl(url));
    }

    [Fact]
    public void PickLatestReleaseDropsUntrustedAssetUrlsAndSanitizesHtmlUrl()
    {
        const string json = """
        [
          {
            "tag_name": "win-v9.9.9",
            "draft": false,
            "prerelease": false,
            "html_url": "file:///C:/Windows/notepad.exe",
            "assets": [
              { "name": "HermesHQ-win-x64.zip", "browser_download_url": "https://evil.example/HermesHQ-win-x64.zip", "size": 100 },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/mrcharlesiv/hermes-hq-app/releases/download/win-v9.9.9/SHA256SUMS.txt", "size": 100 }
            ]
          },
          {
            "tag_name": "win-v1.0.0",
            "draft": false,
            "prerelease": false,
            "html_url": "javascript:alert(1)",
            "assets": [
              { "name": "HermesHQ-win-x64.zip", "browser_download_url": "https://github.com/mrcharlesiv/hermes-hq-app/releases/download/win-v1.0.0/HermesHQ-win-x64.zip", "size": 100 },
              { "name": "SHA256SUMS.txt", "browser_download_url": "https://objects.githubusercontent.com/sums/SHA256SUMS.txt", "size": 100 }
            ]
          }
        ]
        """;

        var picked = WindowsAppUpdater.PickLatestRelease(json, Architecture.X64);
        Assert.NotNull(picked);
        Assert.Equal("win-v1.0.0", picked!.Tag);
        Assert.Equal(WindowsAppUpdater.ReleasesPageUrl, picked.HtmlUrl);
    }

    [Fact]
    public async Task DownloadAndStageAsyncRequiresMandatoryChecksumsAndAuthenticodeAndBlocksBadRedirects()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), "hermes-sec-upd-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempRoot);
        try
        {
            // Build a valid test zip containing HermesHQ.exe
            var srcDir = Path.Combine(tempRoot, "src");
            Directory.CreateDirectory(srcDir);
            File.WriteAllText(Path.Combine(srcDir, "HermesHQ.exe"), "stub-exe");
            var sampleZip = Path.Combine(tempRoot, "sample.zip");
            ZipFile.CreateFromDirectory(srcDir, sampleZip);
            var zipBytes = File.ReadAllBytes(sampleZip);
            var zipSha = Convert.ToHexString(SHA256.HashData(zipBytes)).ToLowerInvariant();
            var sumsText = $"{zipSha}  HermesHQ-win-x64.zip\n";

            var zipAsset = new WindowsReleaseAsset("HermesHQ-win-x64.zip", "https://github.com/mrcharlesiv/hermes-hq-app/releases/download/win-v1.2.3/HermesHQ-win-x64.zip", zipBytes.Length);
            var sumAsset = new WindowsReleaseAsset("SHA256SUMS.txt", "https://github.com/mrcharlesiv/hermes-hq-app/releases/download/win-v1.2.3/SHA256SUMS.txt", sumsText.Length);

            using var http = new HttpClient(new StubHandler(req =>
            {
                var u = req.RequestUri!.AbsoluteUri;
                if (u.EndsWith("HermesHQ-win-x64.zip", StringComparison.Ordinal) && u.Contains("github.com", StringComparison.Ordinal))
                {
                    var redirect = new HttpResponseMessage(HttpStatusCode.Found);
                    redirect.Headers.Location = new Uri("https://objects.githubusercontent.com/assets/HermesHQ-win-x64.zip");
                    return redirect;
                }
                if (u == "https://objects.githubusercontent.com/assets/HermesHQ-win-x64.zip")
                    return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(zipBytes) };
                if (u.EndsWith("SHA256SUMS.txt", StringComparison.Ordinal))
                    return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(sumsText, Encoding.UTF8, "text/plain") };
                return new HttpResponseMessage(HttpStatusCode.NotFound);
            }));

            // 1. Missing SHA256SUMS.txt fails closed immediately
            var noSumsRelease = new WindowsReleaseInfo("win-v1.2.3", new Version(1, 2, 3), "1.2.3", "", WindowsAppUpdater.ReleasesPageUrl, zipAsset, null, null);
            await Assert.ThrowsAsync<InvalidDataException>(() =>
                WindowsAppUpdater.DownloadAndStageAsync(http, noSumsRelease, Path.Combine(tempRoot, "u1"), signatureVerifier: _ => new AuthenticodeResult(true)));

            // 2. Failed Authenticode signature fails closed AND cleans up staging directory
            var fullRelease = noSumsRelease with { ChecksumsAsset = sumAsset };
            var u2Root = Path.Combine(tempRoot, "u2");
            await Assert.ThrowsAsync<InvalidDataException>(() =>
                WindowsAppUpdater.DownloadAndStageAsync(http, fullRelease, u2Root, signatureVerifier: _ => new AuthenticodeResult(false, "Unsigned binary.")));
            Assert.False(Directory.Exists(Path.Combine(u2Root, "1.2.3")));

            // 3. Valid redirect to objects.githubusercontent.com + valid SHA256 + valid Authenticode succeeds
            var verifiedPath = "";
            var u3Root = Path.Combine(tempRoot, "u3");
            var staged = await WindowsAppUpdater.DownloadAndStageAsync(
                http,
                fullRelease,
                u3Root,
                signatureVerifier: p => { verifiedPath = p; return new AuthenticodeResult(true, Subject: "CN=Hermes"); });
            Assert.Equal(Path.Combine(staged.ContentDir, "HermesHQ.exe"), verifiedPath);
            Assert.True(File.Exists(verifiedPath));

            // 4. Redirect to untrusted host fails closed
            using var evilRedirectHttp = new HttpClient(new StubHandler(_ =>
            {
                var r = new HttpResponseMessage(HttpStatusCode.Found);
                r.Headers.Location = new Uri("https://evil.example/HermesHQ-win-x64.zip");
                return r;
            }));
            await Assert.ThrowsAsync<InvalidDataException>(() =>
                WindowsAppUpdater.DownloadAndStageAsync(evilRedirectHttp, fullRelease, Path.Combine(tempRoot, "u4"), signatureVerifier: _ => new AuthenticodeResult(true)));

            // 5. Default Authenticode verifier fails closed on unsigned / non-Windows binaries
            if (!OperatingSystem.IsWindows())
            {
                await Assert.ThrowsAsync<InvalidDataException>(() =>
                    WindowsAppUpdater.DownloadAndStageAsync(http, fullRelease, Path.Combine(tempRoot, "u5")));
            }
            Assert.False(WindowsAppUpdater.VerifyAuthenticodeSignature(Path.Combine(tempRoot, "missing.exe")).IsValid);

            // 6. CheckForUpdateAsync rejects non-GitHub feed URLs before sending any request
            var badCheck = await WindowsAppUpdater.CheckForUpdateAsync(http, new Version(0, 1, 0), Architecture.X64, "https://evil.example/releases");
            Assert.Equal(UpdateStatus.Failed, badCheck.Status);
        }
        finally
        {
            Directory.Delete(tempRoot, recursive: true);
        }
    }

    [Fact]
    public void ExtractZipSafelyRejectsTraversalSymlinksEntryCapAndByteCap()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), "hermes-zip-sec-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempRoot);
        try
        {
            // 1. Zip Slip traversal entry
            var slipZip = Path.Combine(tempRoot, "slip.zip");
            using (var z = ZipFile.Open(slipZip, ZipArchiveMode.Create))
            {
                var e = z.CreateEntry("../escape.txt");
                using var w = new StreamWriter(e.Open());
                w.Write("escaped");
            }
            Assert.Throws<InvalidDataException>(() => WindowsAppUpdater.ExtractZipSafely(slipZip, Path.Combine(tempRoot, "out-slip")));

            // 2. Unix symlink entry (S_IFLNK = 0xA000 << 16)
            var symZip = Path.Combine(tempRoot, "sym.zip");
            using (var z = ZipFile.Open(symZip, ZipArchiveMode.Create))
            {
                var e = z.CreateEntry("link.txt");
                e.ExternalAttributes = unchecked((int)(0xA1FFu << 16));
                using var w = new StreamWriter(e.Open());
                w.Write("/etc/passwd");
            }
            Assert.Throws<InvalidDataException>(() => WindowsAppUpdater.ExtractZipSafely(symZip, Path.Combine(tempRoot, "out-sym")));

            // 3. Windows reparse point entry (0x0400)
            var repZip = Path.Combine(tempRoot, "rep.zip");
            using (var z = ZipFile.Open(repZip, ZipArchiveMode.Create))
            {
                var e = z.CreateEntry("junction.txt");
                e.ExternalAttributes = 0x0400;
                using var w = new StreamWriter(e.Open());
                w.Write("x");
            }
            Assert.Throws<InvalidDataException>(() => WindowsAppUpdater.ExtractZipSafely(repZip, Path.Combine(tempRoot, "out-rep")));

            // 4. Entry count cap
            var manyZip = Path.Combine(tempRoot, "many.zip");
            using (var z = ZipFile.Open(manyZip, ZipArchiveMode.Create))
            {
                for (var i = 0; i < 6; i++)
                {
                    var e = z.CreateEntry($"f{i}.txt");
                    using var w = new StreamWriter(e.Open());
                    w.Write("ok");
                }
            }
            Assert.Throws<InvalidDataException>(() => WindowsAppUpdater.ExtractZipSafely(manyZip, Path.Combine(tempRoot, "out-many"), maxEntries: 5));

            // 5. Total uncompressed byte cap
            var bigZip = Path.Combine(tempRoot, "big.zip");
            using (var z = ZipFile.Open(bigZip, ZipArchiveMode.Create))
            {
                var e = z.CreateEntry("big.bin");
                using var s = e.Open();
                s.Write(new byte[4096]);
            }
            Assert.Throws<InvalidDataException>(() => WindowsAppUpdater.ExtractZipSafely(bigZip, Path.Combine(tempRoot, "out-big"), maxTotalBytes: 1024));
        }
        finally
        {
            Directory.Delete(tempRoot, recursive: true);
        }
    }

    [Theory]
    [InlineData("HermesHQ\u2019;calc;")]
    [InlineData("dir with spaces")]
    [InlineData("bad[wildcard]")]
    [InlineData("semi;colon")]
    public void ResolveStagedContentRootRejectsDisallowedSubdirectoryNames(string badFolder)
    {
        var root = Path.Combine(Path.GetTempPath(), "hermes-root-sec-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var sub = Path.Combine(root, badFolder);
            Directory.CreateDirectory(sub);
            File.WriteAllText(Path.Combine(sub, "HermesHQ.exe"), "stub");
            Assert.Throws<InvalidDataException>(() => WindowsAppUpdater.ResolveStagedContentRoot(root));
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void WindowsUpdateServiceAndInstallScriptEnforceHardenedUpdaterControls()
    {
        var svc = ReadRepoFile("src", "HermesHQ.Windows", "Services", "WindowsUpdateService.cs");
        Assert.Contains("AllowAutoRedirect = false", svc);
        Assert.Contains("VerifyAuthenticodeSignature", svc);
        Assert.Contains("ResolveWindowsPowerShellPath()", svc);
        Assert.Contains("psi.ArgumentList.Add(arg)", svc);
        Assert.Contains("WindowsAppUpdater.BuildApplyScript()", svc);
        Assert.DoesNotContain("FileName = \"powershell.exe\"", svc);

        var ps1 = ReadRepoFile("scripts", "install-latest.ps1");
        Assert.Contains("if (-not $sumAsset)", ps1);
        Assert.Contains("Get-AuthenticodeSignature -LiteralPath $stagedExe", ps1);
        Assert.Contains("$sig.Status -ne 'Valid'", ps1);
        Assert.Contains("Expand-ZipSafely", ps1);
        Assert.DoesNotContain("Expand-Archive", ps1);
        Assert.Contains("Assert-AllowedGitHubUrl", ps1);
        Assert.Contains("[uint32]([int64]$entry.ExternalAttributes -band [int64]0xFFFFFFFF)", ps1);
        Assert.DoesNotContain("[uint32]$entry.ExternalAttributes", ps1);
        Assert.Contains("Assert-NoReparsePointsOnPath -RootFull $rootFull -TargetFull $destFull", ps1);
    }

    // ---------------------------------------------------------------- SEC-H03 / PAR-03

    private sealed class DelayedHangupsamplehostApi : IsamplehostApi
    {
        public TaskCompletionSource<bool> HangupGate { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public TaskCompletionSource<bool> StatusGate { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public string? LastHangupKey { get; private set; }
        public string? LastHangupControlId { get; private set; }

        public Task<IReadOnlyList<samplehostNumber>> PhoneNumbersAsync(string apiKey, CancellationToken ct = default) => Task.FromResult<IReadOnlyList<samplehostNumber>>([]);
        public Task<IReadOnlyList<samplehostNumber>> AllPhoneNumbersAsync(string apiKey, CancellationToken ct = default) => Task.FromResult<IReadOnlyList<samplehostNumber>>([]);
        public Task<IReadOnlyList<samplehostAssistant>> AssistantsAsync(string apiKey, CancellationToken ct = default) => Task.FromResult<IReadOnlyList<samplehostAssistant>>([]);
        public Task<samplehostAssistant> CreateAssistantAsync(string apiKey, string name, string ownerName, string? voice = null, CancellationToken ct = default) => throw new NotImplementedException();
        public Task<samplehostAssistantDetail?> AssistantAsync(string apiKey, string assistantId, CancellationToken ct = default) => Task.FromResult<samplehostAssistantDetail?>(null);
        public Task UpdateTelephonyAsync(string apiKey, string assistantId, bool enabled, CancellationToken ct = default) => Task.CompletedTask;
        public Task MatchRecordingAsync(string apiKey, string assistantId, bool recordCalls, CancellationToken ct = default) => Task.CompletedTask;
        public Task<samplehostDialed> DialAsync(string apiKey, PhoneDialRequest request, CancellationToken ct = default) =>
            Task.FromResult(new samplehostDialed("ctrl-123", "leg-123"));
        public Task<string?> ConversationIdAsync(string apiKey, string callControlId, CancellationToken ct = default) => Task.FromResult<string?>(null);
        public Task<IReadOnlyList<samplehostMessage>> MessagesAsync(string apiKey, string conversationId, CancellationToken ct = default) => Task.FromResult<IReadOnlyList<samplehostMessage>>([]);
        public Task<samplehostConversationInsight?> ConversationSummaryAsync(string apiKey, string conversationId, CancellationToken ct = default) => Task.FromResult<samplehostConversationInsight?>(null);
        public Task DeliverAnswerAsync(string apiKey, string conversationId, string toolCallId, string answer, CancellationToken ct = default) => Task.CompletedTask;
        public Task SendOwnerMessageAsync(string apiKey, string conversationId, string text, CancellationToken ct = default) => Task.CompletedTask;
        public Task SetMuteAsync(string apiKey, string callControlId, bool muted, CancellationToken ct = default) => Task.CompletedTask;
        public Task SetHoldAsync(string apiKey, string callControlId, bool onHold, CancellationToken ct = default) => Task.CompletedTask;
        public async Task HangupAsync(string apiKey, string callControlId, CancellationToken ct = default)
        {
            LastHangupKey = apiKey;
            LastHangupControlId = callControlId;
            await HangupGate.Task.WaitAsync(ct);
        }
        public async Task<samplehostCallStatus?> CallStatusAsync(string apiKey, string callControlId, CancellationToken ct = default)
        {
            await StatusGate.Task.WaitAsync(ct);
            return new samplehostCallStatus(callControlId, IsAlive: false, State: "ended");
        }
        public Task<IReadOnlyList<PhoneCallEvent>> CallEventsAsync(string apiKey, string callLegId, CancellationToken ct = default) => Task.FromResult<IReadOnlyList<PhoneCallEvent>>([]);
        public Task<samplehostBalance?> BalanceAsync(string apiKey, CancellationToken ct = default) => Task.FromResult<samplehostBalance?>(null);
        public Task<samplehostCallControlApp?> CallControlAppAsync(string apiKey, string connectionId, CancellationToken ct = default) => Task.FromResult<samplehostCallControlApp?>(null);
        public Task<samplehostVoiceProfile?> VoiceProfileAsync(string apiKey, string profileId, CancellationToken ct = default) => Task.FromResult<samplehostVoiceProfile?>(null);
    }

    [Fact]
    public async Task PhoneCallsPurgeDuringActiveCallNeverRewritesHistoryAfterAsyncHangupOrPoll()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), "hermes-phone-purge-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempRoot);
        try
        {
            const string accountId = "acct-signout-race-test";
            var api = new DelayedHangupsamplehostApi();
            var keys = new MemoryPhoneKeyStore();
            var history = new FilePhoneHistoryStore(tempRoot);
            var setupStore = new JsonFileStore(Path.Combine(tempRoot, "phone-setup.json"));

            keys.SaveKey(accountId, "KEY_TEST_123");
            history.Save(accountId, [new PhoneCallRecord
            {
                Id = "prior-1",
                AccountId = accountId,
                To = "+15550100123",
                Goal = "Prior call",
                State = PhoneCallState.Ended,
                ChatProfile = "default",
                ChatSessionId = "s1",
                ResultDelivery = PhoneResultDeliveryState.Pending,
            }]);
            var controller = new PhoneCallController(accountId, api, keys, history, setupStore);
            controller.SaveSetup(new PhoneSetup { FromNumber = "+15550100999", ConnectionId = "conn-1", AssistantId = "asst-1" });

            // Start an active call and an in-flight status poll + pending delivery
            var active = await controller.DialAsync(new PhoneStartIntent("+15550100456", "Active call"));
            Assert.True(active.IsActive);
            var inflightPoll = controller.RefreshActiveAsync();
            var deliverGate = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            var inflightDeliver = controller.DeliverPendingResultsAsync((_, _, _) => deliverGate.Task);

            // Sign out while the call is active and poll/delivery are in flight
            var purgeTask = controller.PurgeAndEndAsync();

            // Synchronously wiped before async hangup resolves
            Assert.False(controller.HasApiKey);
            Assert.Empty(controller.History);
            Assert.False(controller.Setup.HasRequiredFields);
            Assert.False(File.Exists(history.FilePathFor(accountId)));

            // Now let the remote hangup, in-flight poll, and in-flight delivery complete
            api.HangupGate.SetResult(true);
            api.StatusGate.SetResult(true);
            deliverGate.SetResult(true);
            await Task.WhenAll(purgeTask, inflightPoll, inflightDeliver);

            // Remote hangup received the captured key & control id, and NO history/setup was re-written to disk
            Assert.Equal("KEY_TEST_123", api.LastHangupKey);
            Assert.Equal("ctrl-123", api.LastHangupControlId);
            Assert.False(File.Exists(history.FilePathFor(accountId)));
            Assert.Empty(controller.History);

            var reloaded = new PhoneCallController(accountId, api, keys, history, setupStore);
            Assert.False(reloaded.HasApiKey);
            Assert.Empty(reloaded.History);
            Assert.False(reloaded.Setup.HasRequiredFields);
        }
        finally
        {
            Directory.Delete(tempRoot, recursive: true);
        }

        var feature = ReadRepoFile("src", "HermesHQ.Windows", "Features", "PhoneCalls", "PhoneCallsFeature.cs");
        Assert.Contains("public static void SignedOut(string accountId)", feature);
        Assert.Contains("old.PurgeAndEndAsync();", feature);
        Assert.Contains("SharedKeys.DeleteKey(accountId);", feature);
        Assert.Contains("SharedHistory.Clear(accountId);", feature);
        Assert.Contains("SharedSetupStore.Set(\"phone.setup.\" + accountId, null);", feature);

        var appState = ReadRepoFile("src", "HermesHQ.Windows", "Services", "AppState.cs");
        Assert.Contains("Features.PhoneCalls.PhoneCallsFeature.SignedOut(key);", appState);

        var manage = ReadRepoFile("src", "HermesHQ.Windows", "Features", "Gateways", "ManageGatewaysView.cs");
        Assert.Contains("AppState.Gateways.RemoveAsync(row.Key, AppState.Purge)", manage);
    }

    // ---------------------------------------------------------------- SEC-H13 / WCA-05

    [Theory]
    [InlineData("https://auth.example.com/authorize?client_id=abc", true)]
    [InlineData("http://auth.example.com/authorize", false)]
    [InlineData("file:///C:/Windows/win.ini", false)]
    [InlineData("ms-msdt:/id PCWDiagnostic", false)]
    [InlineData("search-ms:query=passwords", false)]
    [InlineData("smb://attacker.example/share", false)]
    [InlineData("javascript:alert(1)", false)]
    [InlineData("https://user:pass@auth.example.com/authorize", false)]
    [InlineData("https://@auth.example.com/authorize", false)]
    [InlineData("not a url", false)]
    public void OAuthStartSessionDisconnectAndProviderRowValidateHttpsWithoutUserInfo(string candidate, bool shouldAccept)
    {
        var startAuth = OAuthStartSession.Parse(new JsonObject { ["session_id"] = "s1", ["auth_url"] = candidate });
        Assert.NotNull(startAuth);
        Assert.Equal(shouldAccept ? candidate : null, startAuth!.AuthUrl);

        var startComplete = OAuthStartSession.Parse(new JsonObject { ["session_id"] = "s2", ["verification_uri_complete"] = candidate });
        Assert.NotNull(startComplete);
        Assert.Equal(shouldAccept ? candidate : null, startComplete!.AuthUrl);

        var startUri = OAuthStartSession.Parse(new JsonObject { ["session_id"] = "s3", ["verification_uri"] = candidate });
        Assert.NotNull(startUri);
        Assert.Equal(shouldAccept ? candidate : null, startUri!.AuthUrl);

        var disc = OAuthDisconnectResult.Parse(new JsonObject { ["connections_url"] = candidate }, "demo", "disconnect");
        Assert.Equal(shouldAccept ? candidate : null, disc.ConnectionsUrl);

        var row = OAuthProviderRow.Parse(new JsonObject
        {
            ["id"] = "demo",
            ["name"] = "Demo",
            ["docs_url"] = candidate,
            ["connections_url"] = candidate,
            ["links"] = new JsonArray(new JsonObject { ["label"] = "Portal", ["url"] = candidate }),
        });
        Assert.NotNull(row);
        Assert.Equal(shouldAccept ? candidate : null, row!.DocsUrl);
        Assert.Equal(shouldAccept ? candidate : null, row.ConnectionsUrl);
        Assert.Equal(shouldAccept ? 1 : 0, row.Links.Count);
    }
}
