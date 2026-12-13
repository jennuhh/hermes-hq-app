using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Artifacts;
using Hermes.Core.Attachments;
using Hermes.Core.Auth;
using Hermes.Core.Device;
using Hermes.Core.Net;
using Hermes.Core.Transcripts;
using Hermes.Core.Voice;

namespace Hermes.Core.Tests;

/// Regression tests for Wave 2 Windows Core Medium security findings:
/// - SEC-M18 (WCA-06): DNS rebinding SSRF, UseProxy=false, IPv6 ranges & SVG in RemoteImageFetch & MediaStore
/// - SEC-M20 (WCA-04): DeviceBridge concurrent "once" grant replay, command/tool binding & UNC cwd SMB leak
/// - SEC-M21 (WCA-08): MemoFiles path canonicalization, ADS/executable extensions, download cap & Windows reserved names
public sealed class WindowsWave2SecurityTests
{
    // ------------------------------------------------------------------ SEC-M18 / WCA-06

    [Theory]
    [InlineData("127.0.0.1")]
    [InlineData("10.0.0.1")]
    [InlineData("172.16.0.1")]
    [InlineData("192.168.1.1")]
    [InlineData("100.64.0.1")]            // CGNAT / Tailscale
    [InlineData("100.127.255.254")]       // CGNAT / Tailscale upper bound
    [InlineData("169.254.169.254")]       // link-local / metadata
    [InlineData("::1")]                   // IPv6 loopback
    [InlineData("::")]                    // IPv6 unspecified
    [InlineData("fc00::1")]               // ULA
    [InlineData("fd7a:115c:a1e0::1")]     // ULA (Tailscale)
    [InlineData("fe80::1")]               // link-local
    [InlineData("fec0::1")]               // site-local
    [InlineData("ff02::1")]               // multicast
    [InlineData("64:ff9b::10.0.0.1")]     // NAT64 well-known (private)
    [InlineData("64:ff9b::93.184.216.34")]// NAT64 well-known (64:ff9b::/96 blocked)
    [InlineData("64:ff9b:1::1")]          // NAT64 local-use (64:ff9b:1::/48)
    [InlineData("64:ff9b:1:abcd::93.184.216.34")]
    [InlineData("2002:0a00:0001::1")]     // 6to4 (private)
    [InlineData("2002:5db8:d822::1")]     // 6to4 (2002::/16 blocked)
    [InlineData("2001:0000:4136:e378:8000:63bf:3fff:fdd2")] // Teredo (2001::/32)
    [InlineData("::10.0.0.1")]            // IPv4-compatible IPv6 (private)
    [InlineData("::127.0.0.1")]           // IPv4-compatible IPv6 (loopback)
    [InlineData("::93.184.216.34")]       // IPv4-compatible IPv6 (::/96 blocked)
    [InlineData("::ffff:127.0.0.1")]      // IPv4-mapped loopback
    [InlineData("::ffff:100.64.0.1")]     // IPv4-mapped CGNAT
    public void PublicHostPolicy_BlocksNonPublicAndSpecialIPv6Ranges(string ip)
    {
        var parsed = IPAddress.Parse(ip);
        Assert.False(PublicHostPolicy.PublicAddress(parsed), ip);
        Assert.False(RemoteImageFetch.IsPublic(parsed), ip);
        Assert.False(MediaStore.IsPublicAddress(parsed), ip);
    }

    [Theory]
    [InlineData("93.184.216.34")]
    [InlineData("1.1.1.1")]
    [InlineData("2606:2800:220:1::1")]
    [InlineData("::ffff:93.184.216.34")]
    public void PublicHostPolicy_AllowsGenuinePublicAddresses(string ip)
    {
        var parsed = IPAddress.Parse(ip);
        Assert.True(PublicHostPolicy.PublicAddress(parsed), ip);
        Assert.True(RemoteImageFetch.IsPublic(parsed), ip);
        Assert.True(MediaStore.IsPublicAddress(parsed), ip);
    }

    [Theory]
    [InlineData("https://db.internal/img.png")]
    [InlineData("https://db.internal./img.png")]
    [InlineData("https://router.home.arpa/img.png")]
    [InlineData("https://router.home.arpa./img.png")]
    [InlineData("https://printer.local/img.png")]
    [InlineData("https://box.tail1234.ts.net/img.png")]
    [InlineData("https://intranet/img.png")]
    [InlineData("https://intranet./img.png")]
    [InlineData("https://localhost/img.png")]
    [InlineData("http://example.com/img.png")]
    [InlineData("https://user:pass@example.com/img.png")]
    [InlineData("https://[64:ff9b::93.184.216.34]/img.png")]
    public async Task PublicHostPolicy_AndFetchers_RejectInternalHomeArpaAndSingleLabelHosts(string rawUrl)
    {
        var uri = new Uri(rawUrl);
        Assert.False(PublicHostPolicy.PublicHttps(uri), rawUrl);
        Assert.False(await RemoteImageFetch.IsPublicAsync(uri), rawUrl);
        Assert.False(await MediaStore.IsPublicAsync(uri), rawUrl);
    }

    [Fact]
    public void RemoteImageFetch_And_MediaStore_DefaultHandlers_DisableProxyRedirectsCookiesAndPinConnectCallback()
    {
        using var remoteHandler = RemoteImageFetch.CreateDefaultHandler();
        Assert.False(remoteHandler.UseProxy);
        Assert.False(remoteHandler.AllowAutoRedirect);
        Assert.False(remoteHandler.UseCookies);
        Assert.NotNull(remoteHandler.ConnectCallback);

        using var mediaHandler = MediaStore.CreateDefaultPublicHandler();
        Assert.False(mediaHandler.UseProxy);
        Assert.False(mediaHandler.AllowAutoRedirect);
        Assert.False(mediaHandler.UseCookies);
        Assert.NotNull(mediaHandler.ConnectCallback);
    }

    [Fact]
    public async Task CreatePublicSocketsHandler_ResolvesDnsOnceAndRejectsReboundOrPrivateAddresses()
    {
        var resolveCalls = 0;
        var connectCalled = false;
        IPAddress[]? connectedAddresses = null;

        // 1. Mixed public + private DNS answer must be refused before any socket opens.
        using var mixedHandler = PublicHostPolicy.CreatePublicSocketsHandler(
            connectTimeout: TimeSpan.FromSeconds(5),
            maxConnectionsPerServer: 2,
            resolve: (_, _) =>
            {
                resolveCalls++;
                return Task.FromResult(new[] { IPAddress.Parse("93.184.216.34"), IPAddress.Parse("100.64.0.1") });
            },
            connect: (ips, _, _) =>
            {
                connectCalled = true;
                connectedAddresses = ips;
                return ValueTask.FromResult<Stream>(new MemoryStream());
            },
            onRefused: reason => new RemoteImageRefusedException(reason));

        var ex = await Assert.ThrowsAsync<RemoteImageRefusedException>(() =>
            RemoteImageFetch.FetchAsync("https://rebind.example.com/pic.png", mixedHandler));
        Assert.Equal(1, resolveCalls);
        Assert.False(connectCalled);
        Assert.Equal("peer is not public", ex.Reason);

        // 2. NAT64 / Teredo DNS answer must be refused before any socket opens.
        resolveCalls = 0;
        using var ipv6TunnelHandler = PublicHostPolicy.CreatePublicSocketsHandler(
            connectTimeout: TimeSpan.FromSeconds(5),
            maxConnectionsPerServer: 2,
            resolve: (_, _) =>
            {
                resolveCalls++;
                return Task.FromResult(new[] { IPAddress.Parse("64:ff9b:1::1") });
            },
            connect: (_, _, _) =>
            {
                connectCalled = true;
                return ValueTask.FromResult<Stream>(new MemoryStream());
            },
            onRefused: reason => new RemoteImageRefusedException(reason));

        await Assert.ThrowsAsync<RemoteImageRefusedException>(() =>
            RemoteImageFetch.FetchAsync("https://nat64.example.com/pic.png", ipv6TunnelHandler));
        Assert.Equal(1, resolveCalls);
        Assert.False(connectCalled);

        // 3. Valid public DNS answer resolves ONCE and passes those exact IPs directly to connect.
        resolveCalls = 0;
        var expectedIp = IPAddress.Parse("93.184.216.34");
        var probeConnect = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var publicHandler = PublicHostPolicy.CreatePublicSocketsHandler(
            connectTimeout: TimeSpan.FromSeconds(5),
            maxConnectionsPerServer: 2,
            resolve: (_, _) =>
            {
                resolveCalls++;
                return Task.FromResult(new[] { expectedIp });
            },
            connect: (ips, port, _) =>
            {
                connectCalled = true;
                connectedAddresses = ips;
                Assert.Equal(443, port);
                probeConnect.TrySetResult();
                throw new IOException("synthetic-stop-after-ip-check");
            },
            onRefused: reason => new RemoteImageRefusedException(reason));

        await Assert.ThrowsAsync<RemoteImageRefusedException>(() =>
            RemoteImageFetch.FetchAsync("https://cdn.example.com/pic.png", publicHandler));
        Assert.True(probeConnect.Task.IsCompleted);
        Assert.Equal(1, resolveCalls);
        Assert.True(connectCalled);
        Assert.Equal([expectedIp], connectedAddresses);
    }

    [Theory]
    [InlineData("image/svg+xml")]
    [InlineData("IMAGE/SVG+XML")]
    [InlineData("image/svg")]
    public async Task RemoteImageFetch_RejectsSvgPayloads(string mediaType)
    {
        using var handler = new StubHttpHandler(_ =>
        {
            var resp = new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new ByteArrayContent("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"u8.ToArray()),
            };
            resp.Content.Headers.ContentType = new MediaTypeHeaderValue(mediaType);
            return resp;
        });

        var ex = await Assert.ThrowsAsync<RemoteImageRefusedException>(() =>
            RemoteImageFetch.FetchAsync("https://cdn.example.com/logo.svg", handler));
        Assert.Equal("not an image", ex.Reason);
    }

    [Fact]
    public async Task RemoteImageFetch_AllowsRasterImageAndRejectsPrivateRedirect()
    {
        var png = new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
        using var okHandler = new StubHttpHandler(_ =>
        {
            var resp = new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(png) };
            resp.Content.Headers.ContentType = new MediaTypeHeaderValue("image/png");
            return resp;
        });
        var fetched = await RemoteImageFetch.FetchAsync("https://cdn.example.com/ok.png", okHandler);
        Assert.Equal(png, fetched);

        using var redirectHandler = new StubHttpHandler(_ =>
        {
            var resp = new HttpResponseMessage(HttpStatusCode.Redirect);
            resp.Headers.Location = new Uri("https://db.internal/secret.png");
            return resp;
        });
        var refused = await Assert.ThrowsAsync<RemoteImageRefusedException>(() =>
            RemoteImageFetch.FetchAsync("https://cdn.example.com/hop.png", redirectHandler));
        Assert.Equal("redirect refused", refused.Reason);
    }

    [Fact]
    public async Task MediaStore_RemoteImage_RejectsSvgCaseInsensitivelyAndSingleLabelHost()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"w2-media-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            await using var session = new GatewaySession(
                GatewayAddress.Validated("https://gateway.example.com"),
                new StoredAccount("https://gateway.example.com", "demo"),
                new MemoryTokenStore());
            var store = new MediaStore(session, dir);
            using var svgHandler = new StubHttpHandler(_ =>
            {
                var resp = new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new ByteArrayContent("<svg></svg>"u8.ToArray()),
                };
                resp.Content.Headers.ContentType = new MediaTypeHeaderValue("IMAGE/SVG+XML");
                return resp;
            });
            store.SetRemoteHandlerForTests(svgHandler);

            var svgAttachment = new MessageAttachment(
                AttachmentKind.Image, new AttachmentSource.Remote(new Uri("https://cdn.example.com/logo.svg")), "logo.svg");
            var svgErr = await Assert.ThrowsAsync<MediaLoadException>(() =>
                store.ImageAsync(svgAttachment, "default", null));
            Assert.Equal(MediaLoadException.Kinds.NotImage, svgErr.Kind);

            var singleLabel = new MessageAttachment(
                AttachmentKind.Image, new AttachmentSource.Remote(new Uri("https://intranet/a.png")), "internal.png");
            var forbidden = await Assert.ThrowsAsync<MediaLoadException>(() =>
                store.ImageAsync(singleLabel, "default", null));
            Assert.Equal(MediaLoadException.Kinds.Forbidden, forbidden.Kind);
        }
        finally { try { Directory.Delete(dir, true); } catch (IOException) { } }
    }

    // ------------------------------------------------------------------ SEC-M20 / WCA-04

    [Fact]
    public async Task DeviceBridge_ConcurrentOnceGrantReplay_ExecutesAtMostOnce()
    {
        var now = new DateTimeOffset(2026, 12, 11, 12, 0, 0, TimeSpan.Zero);
        var env = DemoWindowsEnv();
        var runnerInvocations = 0;
        var releaseFirst = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var firstEntered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var runner = new DelegateCommandRunner(async (cmd, ct) =>
        {
            Interlocked.Increment(ref runnerInvocations);
            firstEntered.TrySetResult();
            await releaseFirst.Task.WaitAsync(TimeSpan.FromSeconds(5), ct);
            return new DeviceExecOutput($"ran:{cmd.Command}", 0, false);
        });

        using var bridge = new DeviceBridge(deviceId: "win-w2-1", environment: env, runner: runner, now: () => now)
        {
            Mode = DeviceBridgeMode.Ask,
            AuthorizePromptAsync = (_, _) => Task.FromResult(new DeviceAuthorizeDecision(true, Scope: "once", ExpiresInSeconds: 60)),
        };

        var (authRes, authErr, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1",
            ["device_id"] = "win-w2-1",
            ["tool"] = "terminal",
            ["summary"] = "echo hello",
        });
        Assert.Null(authErr);
        var onceGrant = authRes.Str("grant")!;

        // Launch 8 concurrent device.exec calls with distinct exec_ids referencing the exact same "once" grant.
        var startBarrier = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var tasks = Enumerable.Range(1, 8).Select(i => Task.Run(async () =>
        {
            await startBarrier.Task;
            return await bridge.HandleRequestAsync("device.exec", new JsonObject
            {
                ["session_id"] = "s1",
                ["device_id"] = "win-w2-1",
                ["exec_id"] = $"ex-race-{i}",
                ["grant"] = onceGrant,
                ["command"] = "echo hello",
                ["login"] = false,
                ["timeout_s"] = 30,
            });
        })).ToArray();

        startBarrier.SetResult();
        await firstEntered.Task.WaitAsync(TimeSpan.FromSeconds(5));
        // Even while the winning command is still running, all other contenders must already be rejected without entering runner.
        Assert.Equal(1, Volatile.Read(ref runnerInvocations));
        releaseFirst.SetResult();

        var results = await Task.WhenAll(tasks);
        Assert.Equal(1, runnerInvocations);
        Assert.Single(results, r => r.ErrorCode is null && r.Result.Str("output") == "ran:echo hello");
        Assert.Equal(7, results.Count(r => r.ErrorCode == 4003));
    }

    [Fact]
    public async Task DeviceBridge_OnceGrant_BindsApprovedCommandAndTool()
    {
        var now = new DateTimeOffset(2026, 12, 11, 12, 0, 0, TimeSpan.Zero);
        var env = DemoWindowsEnv();
        var runs = new List<string>();
        var runner = new DelegateCommandRunner((cmd, _) =>
        {
            runs.Add(cmd.Command);
            return Task.FromResult(new DeviceExecOutput($"ok:{cmd.Command}", 0, false));
        });

        using var bridge = new DeviceBridge(deviceId: "win-w2-2", environment: env, runner: runner, now: () => now)
        {
            Mode = DeviceBridgeMode.Ask,
            AuthorizePromptAsync = (_, _) => Task.FromResult(new DeviceAuthorizeDecision(true, Scope: "once", ExpiresInSeconds: 60)),
        };

        var (authRes, authErr, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1",
            ["device_id"] = "win-w2-2",
            ["tool"] = "terminal",
            ["summary"] = "git status",
            ["tool_call_id"] = "call-42",
        });
        Assert.Null(authErr);
        var grant = authRes.Str("grant")!;

        // 1. Different command must be rejected with 4003 (runner never called).
        var (_, wrongCmdErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-w2-2", ["exec_id"] = "ex-bad-1",
            ["grant"] = grant, ["command"] = "whoami && id", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, wrongCmdErr);
        Assert.Empty(runs);

        // 2. Different tool name must be rejected with 4003.
        var (_, wrongToolErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-w2-2", ["exec_id"] = "ex-bad-2",
            ["grant"] = grant, ["tool"] = "files", ["command"] = "git status", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, wrongToolErr);
        Assert.Empty(runs);

        // 3. Different tool_call_id must be rejected with 4003.
        var (_, wrongCallErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-w2-2", ["exec_id"] = "ex-bad-3",
            ["grant"] = grant, ["tool_call_id"] = "call-99", ["command"] = "git status", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Equal(4003, wrongCallErr);
        Assert.Empty(runs);

        // 4. Matching command succeeds and consumes the grant.
        var (okRes, okErr, _) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-w2-2", ["exec_id"] = "ex-good",
            ["grant"] = grant, ["tool"] = "terminal", ["tool_call_id"] = "call-42",
            ["command"] = "git status", ["login"] = false, ["timeout_s"] = 30,
        });
        Assert.Null(okErr);
        Assert.Equal("ok:git status", okRes.Str("output"));
        Assert.Equal(["git status"], runs);
    }

    [Theory]
    [InlineData(@"\\attacker.example\share")]
    [InlineData(@"//attacker.example/share")]
    [InlineData(@"\\?\C:\Users\demo")]
    [InlineData(@"\\.\pipe\demo")]
    [InlineData(@"\\?\UNC\attacker.example\share")]
    [InlineData(@"\/attacker.example/share")]
    [InlineData(@"/\attacker.example\share")]
    [InlineData(@"   \\attacker.example\share")]
    public async Task DeviceBridge_And_ProcessRunner_RejectUncAndWindowsDeviceWorkingDirectories(string badCwd)
    {
        Assert.True(ProcessDeviceCommandRunner.IsUnsafeWorkingDirectory(badCwd));

        // Direct ProcessDeviceCommandRunner rejection BEFORE Directory.Exists / Process.Start
        var directRunner = new ProcessDeviceCommandRunner();
        var cmd = new DeviceExecCommand("s1", "ex-unc", "echo hi", "/bin/sh", false, 5, null, badCwd, 4096);
        await Assert.ThrowsAsync<ArgumentException>(() => directRunner.RunAsync(cmd, CancellationToken.None));

        // DeviceBridge.HandleExecAsync rejection without invoking runner
        var invoked = false;
        using var bridge = new DeviceBridge(
            deviceId: "win-w2-3",
            environment: DemoWindowsEnv(),
            runner: new DelegateCommandRunner((_, _) =>
            {
                invoked = true;
                return Task.FromResult(new DeviceExecOutput("should-not-run", 0, false));
            }))
        {
            Mode = DeviceBridgeMode.Always,
        };
        var (auth, _, _) = await bridge.HandleRequestAsync("device.authorize", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-w2-3", ["tool"] = "terminal", ["summary"] = "echo hi",
        });
        var grant = auth.Str("grant")!;

        var (_, errCode, errMsg) = await bridge.HandleRequestAsync("device.exec", new JsonObject
        {
            ["session_id"] = "s1", ["device_id"] = "win-w2-3", ["exec_id"] = "ex-unc-rpc",
            ["grant"] = grant, ["command"] = "echo hi", ["cwd"] = badCwd, ["login"] = false, ["timeout_s"] = 10,
        });
        Assert.Equal(4000, errCode);
        Assert.Contains("UNC", errMsg ?? "", StringComparison.OrdinalIgnoreCase);
        Assert.False(invoked);
    }

    // ------------------------------------------------------------------ SEC-M21 / WCA-08

    [Fact]
    public void MemoPaths_And_PlaybackCache_BlockTraversalUncAndEscapeAttempts()
    {
        var root = Path.Combine(Path.GetTempPath(), $"w2-memos-{Guid.NewGuid():N}");
        var support = Path.Combine(root, "support");
        var caches = Path.Combine(root, "caches");
        var outsideFile = Path.Combine(root, "outside-secret.txt");
        Directory.CreateDirectory(support);
        Directory.CreateDirectory(caches);
        File.WriteAllText(outsideFile, "keep-me");
        try
        {
            var paths = new MemoPaths(support, caches);
            var key = MemoPaths.AccountKey("acct-demo");
            var cache = new MemoPlaybackCache(paths, key);

            // Traversal via / and \ must fail IsLocal and NEVER delete outside files via Remove.
            var slashEscape = paths.MemosRoot + "/../outside-secret.txt";
            var backslashEscape = paths.MemosRoot + @"\..\outside-secret.txt";
            var deepEscape = Path.Combine(paths.Memos(key), "..", "..", "..", "outside-secret.txt");
            var siblingPrefix = paths.MemosRoot + "-evil/voice-memo.m4a";
            var uncPath = @"\\attacker.example\share\memos\voice-memo.m4a";

            Assert.False(paths.IsLocal(slashEscape));
            Assert.False(paths.IsLocal(backslashEscape));
            Assert.False(paths.IsLocal(deepEscape));
            Assert.False(paths.IsLocal(siblingPrefix));
            Assert.False(paths.IsLocal(uncPath));
            Assert.False(paths.IsLocal("//attacker.example/share/memos/a.m4a"));

            paths.Remove(slashEscape);
            paths.Remove(backslashEscape);
            paths.Remove(deepEscape);
            Assert.True(File.Exists(outsideFile), "MemoPaths.Remove must never delete outside MemosRoot");

            // Rebase must reject traversal, rooted escapes, UNC paths, and external files.
            Assert.Equal("", paths.Rebase("/old/memos/../../outside-secret.txt"));
            Assert.Equal("", paths.Rebase(@"\old\memos\..\..\outside-secret.txt"));
            Assert.Equal("", paths.Rebase(@"/old/memos/C:\Windows\win.ini"));
            Assert.Equal("", paths.Rebase(uncPath));
            Assert.Equal("", paths.Rebase(outsideFile));

            // MemoPlaybackCache.Local must reject traversal out of MemosRoot and Path.GetTempPath().
            Assert.Null(cache.Local(slashEscape));
            Assert.Null(cache.Local(backslashEscape));
            var tempTraversal = Path.TrimEndingDirectorySeparator(Path.GetTempPath()) + "/../etc/hosts";
            Assert.Null(cache.Local(tempTraversal));
            Assert.Null(cache.Local(Path.TrimEndingDirectorySeparator(Path.GetTempPath()) + @"\..\etc\hosts"));
        }
        finally { try { Directory.Delete(root, true); } catch (IOException) { } }
    }

    [Fact]
    public void MemoPlaybackCache_PathExtension_And_CacheUrl_RejectAdsAndExecutableExtensions()
    {
        var root = Path.Combine(Path.GetTempPath(), $"w2-ext-{Guid.NewGuid():N}");
        var paths = new MemoPaths(Path.Combine(root, "support"), Path.Combine(root, "caches"));
        var cache = new MemoPlaybackCache(paths, MemoPaths.AccountKey("acct-ext"));

        // Allowlisted audio extensions pass (including Windows backslashes and uppercase).
        foreach (var ext in new[] { "m4a", "mp3", "wav", "ogg", "opus", "webm", "aac", "flac" })
        {
            Assert.Equal(ext, MemoPlaybackCache.PathExtension($"/g/voice.{ext.ToUpperInvariant()}"));
            Assert.Equal(ext, MemoPlaybackCache.PathExtension($@"C:\memos\voice.{ext}"));
            Assert.EndsWith("." + ext, cache.CacheUrl($"/g/voice.{ext}"));
        }

        // Disallowed executable extensions and NTFS ADS colons are rejected and default to .m4a in CacheUrl.
        foreach (var malicious in new[]
                 {
                     "/g/payload.exe",
                     @"C:\drop\payload.bat",
                     "/g/script.ps1",
                     "/g/memo.m4a:Zone.Identifier",
                     "/g/memo.wav:hidden",
                     @"\g\evil.cmd",
                     "/g/bad.m4a*?",
                 })
        {
            Assert.Equal("", MemoPlaybackCache.PathExtension(malicious));
            var cached = cache.CacheUrl(malicious);
            Assert.EndsWith(".m4a", cached);
            Assert.DoesNotContain(":", Path.GetFileName(cached));
        }

        // No extension stays extensionless (matches Mac layout).
        Assert.Equal("", MemoPlaybackCache.PathExtension("/g/noext"));
        Assert.Equal(Path.Combine(cache.Folder, MemoPaths.Hex("/g/noext")), cache.CacheUrl("/g/noext"));
    }

    [Fact]
    public async Task MemoPlaybackCache_FetchAsync_EnforcesDownloadSizeCeiling()
    {
        Assert.Equal(50L << 20, MemoPlaybackCache.DefaultMaxDownloadBytes);

        var root = Path.Combine(Path.GetTempPath(), $"w2-cap-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        try
        {
            var paths = new MemoPaths(Path.Combine(root, "support"), Path.Combine(root, "caches"));
            var cache = new MemoPlaybackCache(paths, MemoPaths.AccountKey("acct-cap"), maxDownloadBytes: 1024);

            // 1. Custom IMemoGateway returning > MaxDownloadBytes is rejected with too-large.
            var fakeClient = new OversizedMemoGateway(new byte[2048]);
            var err = await Assert.ThrowsAsync<GatewayException>(() =>
                cache.FetchAsync("/gateway/huge.m4a", "default", fakeClient));
            Assert.Equal("too-large", err.Code);
            Assert.Equal(0, cache.FileCount);

            // 2. Streaming HermesMemoGateway path enforces MaxDownloadBytes via DownloadToFileAsync.
            using var streamHandler = new StubHttpHandler(_ => new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new ByteArrayContent(new byte[2048]),
            });
            await using var session = new GatewaySession(
                GatewayAddress.Validated("https://gateway.example.com"),
                new StoredAccount("https://gateway.example.com", "demo"),
                new MemoryTokenStore(),
                streamHandler);
            var liveGateway = new HermesMemoGateway(session, () => "acct-cap");
            var streamErr = await Assert.ThrowsAsync<GatewayException>(() =>
                cache.FetchAsync("/gateway/huge-stream.m4a", "default", liveGateway));
            Assert.Equal("too-large", streamErr.Code);
            Assert.Equal(0, cache.FileCount);
        }
        finally { try { Directory.Delete(root, true); } catch (IOException) { } }
    }

    [Theory]
    [InlineData(".")]
    [InlineData("..")]
    [InlineData("...")]
    [InlineData(".. ")]
    [InlineData("CON")]
    [InlineData("con")]
    [InlineData("PRN")]
    [InlineData("AUX")]
    [InlineData("NUL")]
    [InlineData("COM1")]
    [InlineData("COM9")]
    [InlineData("LPT1")]
    [InlineData("LPT9")]
    [InlineData("CON.tar.gz")]
    [InlineData("nul.txt")]
    [InlineData("COM1 .log")]
    [InlineData("report.pdf...")]
    [InlineData("report.pdf   ")]
    [InlineData("bad*name?with<chars>|and:colon.txt")]
    public void PreviewPath_SafeName_And_SafeLocalName_NeutralizeReservedNamesTraversalAndInvalidChars(string raw)
    {
        var reserved = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
        };
        var forbiddenChars = new[] { '*', '?', '<', '>', '|', ':', '"', '/', '\\' };

        void AssertSafeFileName(string fileName)
        {
            Assert.False(string.IsNullOrWhiteSpace(fileName), $"empty for '{raw}'");
            Assert.NotEqual(".", fileName);
            Assert.NotEqual("..", fileName);
            Assert.False(fileName.EndsWith('.') || fileName.EndsWith(' '), $"trailing dot/space in '{fileName}' for '{raw}'");
            foreach (var bad in forbiddenChars)
                Assert.DoesNotContain(bad, fileName);
            var dot = fileName.IndexOf('.');
            var stem = (dot >= 0 ? fileName[..dot] : fileName).TrimEnd(' ');
            Assert.DoesNotContain(stem, reserved);
        }

        var record = new ArtifactRecord
        {
            Id = "id-1",
            Kind = ArtifactKind.File,
            Value = "/gateway/" + raw,
            Href = "/gateway/" + raw,
            Label = raw,
            SessionId = "s1",
            Profile = "default",
            SessionTitle = "Demo",
            Timestamp = 1,
        };
        var previewPath = ArtifactFiles.PreviewPath("/root", record);
        AssertSafeFileName(Path.GetFileName(previewPath));
        AssertSafeFileName(AttachmentCenter.SafeName(raw));
        AssertSafeFileName(MediaStore.SafeLocalName(raw));
    }

    // ------------------------------------------------------------------ Helpers

    private static UserDeviceEnvironment DemoWindowsEnv() => new(
        Os: "windows", OsVersion: "11.0", Arch: "x64", Hostname: "demo-pc", Username: "demo",
        Home: @"C:\Users\demo", Shell: @"C:\Program Files\Git\bin\bash.exe", ShellAvailable: true,
        Cwd: @"C:\Users\demo", TempDir: @"C:\Temp", ComputerUse: false, AppVersion: "1.0.2");

    private sealed class DelegateCommandRunner(Func<DeviceExecCommand, CancellationToken, Task<DeviceExecOutput>> run) : IDeviceCommandRunner
    {
        public Task<DeviceExecOutput> RunAsync(DeviceExecCommand command, CancellationToken ct) => run(command, ct);
    }

    private sealed class StubHttpHandler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(respond(request));
    }

    private sealed class OversizedMemoGateway(byte[] payload) : IMemoGateway
    {
        public string AccountId => "acct-cap";
        public Task<byte[]> RestAsync(string method, string path, IReadOnlyList<KeyValuePair<string, string>> query, byte[]? body, CancellationToken ct) =>
            Task.FromResult(payload);
        public Task<byte[]> ConfigDataAsync(IReadOnlyList<KeyValuePair<string, string>> query, TimeSpan maxAge, CancellationToken ct) =>
            Task.FromResult("{}"u8.ToArray());
    }
}
