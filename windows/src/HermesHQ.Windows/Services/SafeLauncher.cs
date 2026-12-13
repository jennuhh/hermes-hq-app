using Hermes.Core.Net;
using Windows.System;

namespace HermesHQ.Services;

/// Centralized safe external URI launcher (SEC-H13 / WUW-02):
/// enforces `SafeUriPolicy` (external HTTP/HTTPS or HTTPS-only, no UserInfo, no loopback, no exceptions on malformed input)
/// before invoking `Windows.System.Launcher.LaunchUriAsync`.
internal static class SafeLauncher
{
    public static async Task<bool> TryOpenHttpAsync(string? raw, bool allowDefaultHttpsPrefix = false)
    {
        if (!SafeUriPolicy.TryExternalHttp(raw, out var uri, allowDefaultHttpsPrefix) || uri == null)
        {
            AppLog.Note("launcher", "blocked unsafe external URI");
            return false;
        }
        return await LaunchValidatedAsync(uri);
    }

    public static async Task<bool> TryOpenHttpAsync(Uri? uri)
    {
        if (!SafeUriPolicy.TryExternalHttp(uri, out var safe) || safe == null)
        {
            AppLog.Note("launcher", "blocked unsafe external URI");
            return false;
        }
        return await LaunchValidatedAsync(safe);
    }

    public static async Task<bool> TryOpenHttpsAsync(string? raw)
    {
        if (!SafeUriPolicy.TryExternalHttps(raw, out var uri) || uri == null)
        {
            AppLog.Note("launcher", "blocked unsafe external HTTPS URI");
            return false;
        }
        return await LaunchValidatedAsync(uri);
    }

    public static async Task<bool> TryOpenHttpsAsync(Uri? uri)
    {
        if (!SafeUriPolicy.TryExternalHttps(uri, out var safe) || safe == null)
        {
            AppLog.Note("launcher", "blocked unsafe external HTTPS URI");
            return false;
        }
        return await LaunchValidatedAsync(safe);
    }

    private static async Task<bool> LaunchValidatedAsync(Uri uri)
    {
        try { return await Launcher.LaunchUriAsync(uri); }
        catch (Exception e)
        {
            AppLog.Note("launcher", $"launch failed: {e.GetType().Name}");
            return false;
        }
    }
}
