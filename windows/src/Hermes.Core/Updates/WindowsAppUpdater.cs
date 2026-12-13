using System.Globalization;
using System.IO.Compression;
using System.Net;
using System.Net.Http.Headers;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Hermes.Core.Updates;

public enum UpdateStatus
{
    UpToDate,
    UpdateAvailable,
    Failed,
}

public sealed record WindowsReleaseAsset(string Name, string DownloadUrl, long SizeBytes);

public sealed record WindowsReleaseInfo(
    string Tag,
    Version Version,
    string Name,
    string Notes,
    string HtmlUrl,
    WindowsReleaseAsset ZipAsset,
    WindowsReleaseAsset? ChecksumsAsset,
    DateTimeOffset? PublishedAt);

public sealed record UpdateCheckResult(
    UpdateStatus Status,
    Version CurrentVersion,
    WindowsReleaseInfo? Release,
    string? ErrorMessage = null);

public sealed record StagedWindowsUpdate(
    WindowsReleaseInfo Release,
    string ContentDir,
    string StagingDir);

public sealed record AuthenticodeResult(
    bool IsValid,
    string? ErrorMessage = null,
    string? Subject = null,
    string? Thumbprint = null);

public delegate AuthenticodeResult AuthenticodeVerifier(string filePath);

/// Checks GitHub Releases for newer Windows builds of Hermes HQ, enforces allowlisted GitHub HTTPS URLs,
/// verifies mandatory SHA-256 checksums and Windows Authenticode signatures, safely extracts the archive
/// with size/entry/traversal/symlink guards, and provides a static parameterized PowerShell swap script.
public static partial class WindowsAppUpdater
{
    public const string DefaultReleasesApiUrl = "https://api.github.com/repos/mrcharlesiv/hermes-hq-app/releases?per_page=20";
    public const string ReleasesPageUrl = "https://github.com/mrcharlesiv/hermes-hq-app/releases";
    public const string WinTagPrefix = "win-v";
    public const string ChecksumsAssetName = "SHA256SUMS.txt";
    public const string DefaultExeName = "HermesHQ.exe";

    public const long DefaultMaxZipDownloadBytes = 512L * 1024 * 1024;
    public const long DefaultMaxChecksumsBytes = 1024L * 1024;
    public const long DefaultMaxExtractBytes = 512L * 1024 * 1024;
    public const int DefaultMaxExtractEntries = 5_000;
    private const int MaxRedirects = 5;

    private static readonly HashSet<string> AllowedGitHubHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "api.github.com",
    };

    [GeneratedRegex("^[A-Za-z0-9._-]+$", RegexOptions.CultureInvariant)]
    private static partial Regex SafeSegmentRegex();

    public static bool IsSafePathSegment(string? name) =>
        !string.IsNullOrEmpty(name)
        && name != "."
        && name != ".."
        && SafeSegmentRegex().IsMatch(name);

    /// Returns true only for `https://` URLs with empty `UserInfo`, no `@` in authority,
    /// no control/whitespace characters, and an allowlisted GitHub release host.
    public static bool IsAllowedGitHubUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return false;
        var trimmed = raw.Trim();
        foreach (var ch in trimmed)
        {
            if (char.IsControl(ch) || char.IsWhiteSpace(ch)) return false;
        }
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)) return false;
        if (!string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)) return false;
        if (!string.IsNullOrEmpty(uri.UserInfo)) return false;

        var schemeEnd = trimmed.IndexOf("://", StringComparison.Ordinal);
        if (schemeEnd >= 0)
        {
            var authStart = schemeEnd + 3;
            var authEnd = trimmed.IndexOfAny(['/', '?', '#'], authStart);
            var rawAuth = authEnd >= 0 ? trimmed[authStart..authEnd] : trimmed[authStart..];
            if (rawAuth.Contains('@')) return false;
        }

        return AllowedGitHubHosts.Contains(uri.Host);
    }

    /// Parses a version string such as "0.1.2", "v0.1.2", "win-v0.2.0", or "0.1.2.0" into a
    /// normalized 3-part Version (Major.Minor.Build). Returns 0.0.0 when blank or invalid.
    public static Version ParseVersion(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return new Version(0, 0, 0);
        var text = raw.Trim();
        if (text.StartsWith(WinTagPrefix, StringComparison.OrdinalIgnoreCase))
            text = text[WinTagPrefix.Length..];
        else if (text.StartsWith('v') || text.StartsWith('V'))
            text = text[1..];

        var suffix = text.IndexOfAny(['-', '+']);
        if (suffix >= 0) text = text[..suffix];

        var parts = text.Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length < 2) return new Version(0, 0, 0);
        if (!int.TryParse(parts[0], out var major) || major < 0) return new Version(0, 0, 0);
        if (!int.TryParse(parts[1], out var minor) || minor < 0) return new Version(0, 0, 0);
        var build = 0;
        if (parts.Length >= 3 && (!int.TryParse(parts[2], out build) || build < 0))
            return new Version(0, 0, 0);
        return new Version(major, minor, build);
    }

    public static Version Normalize(Version version) =>
        new(Math.Max(0, version.Major), Math.Max(0, version.Minor), Math.Max(0, version.Build));

    public static bool IsNewer(Version candidate, Version current) =>
        Normalize(candidate) > Normalize(current);

    public static string ExpectedZipAssetName(Architecture arch) =>
        arch == Architecture.Arm64 ? "HermesHQ-win-arm64.zip" : "HermesHQ-win-x64.zip";

    public static string ArchitectureToken(Architecture arch) =>
        arch == Architecture.Arm64 ? "win-arm64" : "win-x64";

    /// Picks the highest-version published Windows release matching `arch` from GitHub's
    /// `/releases` array (or a single release JSON object). Assets with untrusted URLs are dropped,
    /// and untrusted `html_url` values fall back to `ReleasesPageUrl`.
    public static WindowsReleaseInfo? PickLatestRelease(string releasesJson, Architecture arch, bool includePrereleases = false)
    {
        if (string.IsNullOrWhiteSpace(releasesJson)) return null;
        JsonNode? root;
        try { root = JsonNode.Parse(releasesJson); }
        catch (JsonException) { return null; }

        IEnumerable<JsonObject> items = root switch
        {
            JsonArray arr => arr.OfType<JsonObject>(),
            JsonObject obj => [obj],
            _ => [],
        };

        var exactName = ExpectedZipAssetName(arch);
        var archToken = ArchitectureToken(arch);
        WindowsReleaseInfo? best = null;

        foreach (var item in items)
        {
            if (JsonBool(item, "draft")) continue;
            if (!includePrereleases && JsonBool(item, "prerelease")) continue;

            var tag = JsonStr(item, "tag_name")?.Trim() ?? "";
            var version = ParseVersion(tag);
            if (version == new Version(0, 0, 0)) continue;

            var assets = ParseAssets(item["assets"] as JsonArray);
            var zip = assets.FirstOrDefault(a => string.Equals(a.Name, exactName, StringComparison.OrdinalIgnoreCase))
                      ?? assets.FirstOrDefault(a =>
                          a.Name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase) &&
                          a.Name.Contains(archToken, StringComparison.OrdinalIgnoreCase));
            if (zip == null) continue;

            var checksums = assets.FirstOrDefault(a =>
                string.Equals(a.Name, ChecksumsAssetName, StringComparison.OrdinalIgnoreCase));

            var name = JsonStr(item, "name")?.Trim();
            if (string.IsNullOrEmpty(name)) name = $"Hermes HQ {version.ToString(3)}";
            var notes = JsonStr(item, "body") ?? "";
            var rawHtmlUrl = JsonStr(item, "html_url")?.Trim();
            var htmlUrl = IsAllowedGitHubUrl(rawHtmlUrl) ? rawHtmlUrl! : ReleasesPageUrl;

            DateTimeOffset? publishedAt = null;
            if (JsonStr(item, "published_at") is { Length: > 0 } pubText
                && DateTimeOffset.TryParse(pubText, out var parsedDate))
            {
                publishedAt = parsedDate;
            }

            var candidate = new WindowsReleaseInfo(tag, version, name, notes, htmlUrl, zip, checksums, publishedAt);
            if (best == null || IsNewer(candidate.Version, best.Version))
                best = candidate;
        }

        return best;
    }

    private static bool JsonBool(JsonObject obj, string key) =>
        obj[key] is JsonValue v && v.TryGetValue<bool>(out var b) && b;

    private static string? JsonStr(JsonObject obj, string key) =>
        obj[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    private static List<WindowsReleaseAsset> ParseAssets(JsonArray? array)
    {
        var result = new List<WindowsReleaseAsset>();
        if (array == null) return result;
        foreach (var node in array)
        {
            if (node is not JsonObject obj) continue;
            var name = JsonStr(obj, "name")?.Trim();
            var url = JsonStr(obj, "browser_download_url")?.Trim();
            if (string.IsNullOrEmpty(name) || !IsAllowedGitHubUrl(url)) continue;
            long size = 0;
            if (obj["size"] is JsonValue sizeVal && sizeVal.TryGetValue<long>(out var parsedSize))
                size = parsedSize;
            result.Add(new WindowsReleaseAsset(name, url!, size));
        }
        return result;
    }

    /// Parses a standard SHA256SUMS.txt file (`<64-hex>  <filename>` or `<64-hex> *<filename>`)
    /// and returns the expected lowercase SHA-256 hex digest for `fileName`, or null if absent.
    public static string? ParseChecksumForFile(string checksumsText, string fileName)
    {
        if (string.IsNullOrWhiteSpace(checksumsText) || string.IsNullOrWhiteSpace(fileName))
            return null;
        var targetName = Path.GetFileName(fileName.Trim());
        foreach (var rawLine in checksumsText.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var line = rawLine.Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            var sep = line.IndexOfAny([' ', '\t']);
            if (sep <= 0) continue;
            var hex = line[..sep].Trim();
            if (!IsHexSha256(hex)) continue;
            var rest = line[(sep + 1)..].Trim().TrimStart('*').Trim();
            if (rest.Length == 0) continue;
            if (string.Equals(Path.GetFileName(rest), targetName, StringComparison.OrdinalIgnoreCase))
                return hex.ToLowerInvariant();
        }
        return null;
    }

    private static bool IsHexSha256(string value)
    {
        if (value.Length != 64) return false;
        foreach (var c in value)
        {
            var ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
            if (!ok) return false;
        }
        return true;
    }

    public static bool VerifyFileSha256(string filePath, string expectedHex)
    {
        if (!File.Exists(filePath) || string.IsNullOrWhiteSpace(expectedHex)) return false;
        var cleanExpected = expectedHex.Trim();
        if (!IsHexSha256(cleanExpected)) return false;
        using var stream = File.OpenRead(filePath);
        var hash = SHA256.HashData(stream);
        var actual = Convert.ToHexString(hash).ToLowerInvariant();
        return string.Equals(actual, cleanExpected, StringComparison.OrdinalIgnoreCase);
    }

    public static bool IsDirectoryWritable(string directoryPath)
    {
        if (string.IsNullOrWhiteSpace(directoryPath) || !Directory.Exists(directoryPath))
            return false;
        var probe = Path.Combine(directoryPath, $".hermes-update-probe-{Guid.NewGuid():N}.tmp");
        try
        {
            using (File.Create(probe)) { }
            File.Delete(probe);
            return true;
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException)
        {
            return false;
        }
    }

    /// Extracts a ZIP archive safely into `extractDir`, enforcing a total uncompressed byte ceiling,
    /// entry count limit, canonical Zip Slip containment, and symlink/reparse-point rejection.
    public static void ExtractZipSafely(
        string zipPath,
        string extractDir,
        long maxTotalBytes = DefaultMaxExtractBytes,
        int maxEntries = DefaultMaxExtractEntries)
    {
        if (maxTotalBytes <= 0) throw new ArgumentOutOfRangeException(nameof(maxTotalBytes));
        if (maxEntries <= 0) throw new ArgumentOutOfRangeException(nameof(maxEntries));

        Directory.CreateDirectory(extractDir);
        var rootFull = Path.GetFullPath(extractDir);
        if (IsReparsePoint(rootFull))
            throw new InvalidDataException("Update staging directory must not be a symbolic link or reparse point.");
        var rootWithSep = rootFull.EndsWith(Path.DirectorySeparatorChar)
            ? rootFull
            : rootFull + Path.DirectorySeparatorChar;
        var pathComparison = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;

        using var archive = ZipFile.OpenRead(zipPath);
        if (archive.Entries.Count > maxEntries)
            throw new InvalidDataException($"Update archive exceeds maximum allowed entry count ({maxEntries}).");

        long totalWritten = 0;
        var buffer = new byte[81920];

        foreach (var entry in archive.Entries)
        {
            if (IsZipEntrySymlinkOrReparse(entry))
                throw new InvalidDataException($"Update archive contains a disallowed symbolic link or reparse entry: '{entry.FullName}'.");

            var rawName = entry.FullName;
            if (string.IsNullOrEmpty(rawName) || rawName.Contains('\0') || rawName.Contains(':'))
                throw new InvalidDataException($"Update archive contains an invalid entry path: '{rawName}'.");
            if (rawName.StartsWith('/') || rawName.StartsWith('\\'))
                throw new InvalidDataException($"Update archive contains a rooted entry path: '{rawName}'.");

            var normalized = rawName.Replace('\\', '/');
            var isDirectory = normalized.EndsWith('/');
            var segments = normalized.Split('/', StringSplitOptions.RemoveEmptyEntries);
            foreach (var seg in segments)
            {
                if (seg == "..")
                    throw new InvalidDataException($"Update archive contains a path traversal entry: '{rawName}'.");
                foreach (var ch in seg)
                {
                    if (char.IsControl(ch))
                        throw new InvalidDataException($"Update archive contains control characters in entry path: '{rawName}'.");
                }
            }

            if (segments.Length == 0)
            {
                if (isDirectory) continue;
                throw new InvalidDataException("Update archive contains an empty file entry path.");
            }

            var relative = Path.Combine(segments);
            var destFull = Path.GetFullPath(Path.Combine(rootFull, relative));
            var inside = destFull.StartsWith(rootWithSep, pathComparison);
            if (!inside && !(isDirectory && string.Equals(destFull, rootFull, pathComparison)))
                throw new InvalidDataException($"Update archive entry escapes extraction root: '{rawName}'.");

            if (isDirectory)
            {
                EnsureNoReparsePointsOnPath(rootFull, destFull);
                Directory.CreateDirectory(destFull);
                continue;
            }

            if (entry.Length < 0 || totalWritten + entry.Length > maxTotalBytes)
                throw new InvalidDataException($"Update archive exceeds maximum allowed uncompressed size ({maxTotalBytes} bytes).");

            var parentDir = Path.GetDirectoryName(destFull)!;
            EnsureNoReparsePointsOnPath(rootFull, parentDir);
            Directory.CreateDirectory(parentDir);

            if (File.Exists(destFull) && IsReparsePoint(destFull))
                throw new InvalidDataException($"Refused to overwrite symbolic link or reparse point: '{rawName}'.");

            using var entryStream = entry.Open();
            using var fileStream = new FileStream(destFull, FileMode.Create, FileAccess.Write, FileShare.None);
            int read;
            while ((read = entryStream.Read(buffer, 0, buffer.Length)) > 0)
            {
                totalWritten += read;
                if (totalWritten > maxTotalBytes)
                    throw new InvalidDataException($"Update archive exceeds maximum allowed uncompressed size ({maxTotalBytes} bytes).");
                fileStream.Write(buffer, 0, read);
            }
        }
    }

    private static bool IsZipEntrySymlinkOrReparse(ZipArchiveEntry entry)
    {
        var ext = unchecked((uint)entry.ExternalAttributes);
        var unixMode = (ext >> 16) & 0xF000;
        if (unixMode == 0xA000) return true; // S_IFLNK
        const uint winReparsePoint = 0x0400;
        if ((ext & winReparsePoint) != 0) return true;
        return false;
    }

    private static bool IsReparsePoint(string path)
    {
        try
        {
            if (!File.Exists(path) && !Directory.Exists(path)) return false;
            return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    private static void EnsureNoReparsePointsOnPath(string rootFull, string targetDirFull)
    {
        var comparison = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        var current = targetDirFull;
        while (!string.IsNullOrEmpty(current) && !string.Equals(current, rootFull, comparison))
        {
            if (IsReparsePoint(current))
                throw new InvalidDataException("Update extraction path traverses a symbolic link or reparse point.");
            var parent = Path.GetDirectoryName(current);
            if (string.IsNullOrEmpty(parent) || string.Equals(parent, current, comparison)) break;
            current = parent;
        }
    }

    /// Finds the directory inside `extractedDir` that directly contains `HermesHQ.exe`
    /// (supports both flat archives and archives with a single allowlisted top-level folder).
    public static string ResolveStagedContentRoot(string extractedDir, string exeName = DefaultExeName)
    {
        if (!IsSafePathSegment(exeName))
            throw new InvalidDataException($"Invalid executable name: '{exeName}'.");
        if (File.Exists(Path.Combine(extractedDir, exeName)))
            return extractedDir;
        var subdirs = Directory.GetDirectories(extractedDir);
        if (subdirs.Length == 1)
        {
            var subName = Path.GetFileName(subdirs[0]);
            if (!IsSafePathSegment(subName))
                throw new InvalidDataException($"Update archive contains a disallowed root folder name: '{subName}'.");
            if (IsReparsePoint(subdirs[0]))
                throw new InvalidDataException("Update archive root folder must not be a symbolic link or reparse point.");
            if (File.Exists(Path.Combine(subdirs[0], exeName)))
                return subdirs[0];
        }
        throw new InvalidDataException($"Update archive does not contain {exeName}.");
    }

    /// Verifies the Windows Authenticode signature on `filePath` via `WinVerifyTrust` and checks
    /// the signer certificate (optionally pinning `expectedSubject` and/or `expectedThumbprint`).
    /// Fails closed on non-Windows platforms unless a custom verifier delegate is injected.
    public static AuthenticodeResult VerifyAuthenticodeSignature(
        string filePath,
        string? expectedSubject = null,
        string? expectedThumbprint = null)
    {
        if (!File.Exists(filePath))
            return new AuthenticodeResult(false, "Signed executable was not found.");

        if (!OperatingSystem.IsWindows())
            return new AuthenticodeResult(false, "Authenticode signature verification is only supported on Windows.");

        var trustStatus = WinVerifyTrustFile(filePath);
        if (trustStatus != 0)
            return new AuthenticodeResult(false, $"Authenticode signature verification failed (0x{trustStatus:X8}).");

        try
        {
#pragma warning disable SYSLIB0057 // CreateFromSignedFile is the Authenticode PE signer extraction API on Windows
            using var baseCert = X509Certificate.CreateFromSignedFile(filePath);
            using var cert = new X509Certificate2(baseCert);
#pragma warning restore SYSLIB0057
            var subject = cert.Subject?.Trim() ?? "";
            var thumbprint = cert.Thumbprint?.Trim() ?? "";
            if (subject.Length == 0 || thumbprint.Length == 0)
                return new AuthenticodeResult(false, "Authenticode signer certificate is missing subject or thumbprint.");

            if (!string.IsNullOrWhiteSpace(expectedThumbprint)
                && !string.Equals(thumbprint, expectedThumbprint.Trim(), StringComparison.OrdinalIgnoreCase))
            {
                return new AuthenticodeResult(
                    false,
                    "Authenticode signer certificate thumbprint does not match the expected publisher.",
                    subject,
                    thumbprint);
            }

            if (!string.IsNullOrWhiteSpace(expectedSubject)
                && !string.Equals(subject, expectedSubject.Trim(), StringComparison.Ordinal))
            {
                return new AuthenticodeResult(
                    false,
                    "Authenticode signer publisher does not match the installed application.",
                    subject,
                    thumbprint);
            }

            return new AuthenticodeResult(true, null, subject, thumbprint);
        }
        catch (CryptographicException ex)
        {
            return new AuthenticodeResult(false, $"Couldn’t inspect Authenticode signer certificate: {ex.Message}");
        }
    }

    /// Returns the verified publisher subject of the currently running executable on Windows,
    /// or null if the running binary is not validly Authenticode-signed (e.g., unsigned dev build).
    public static string? TryGetVerifiedPublisherSubject(string? exePath = null)
    {
        if (!OperatingSystem.IsWindows()) return null;
        var target = exePath ?? Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(target) || !File.Exists(target)) return null;
        var res = VerifyAuthenticodeSignature(target);
        return res.IsValid ? res.Subject : null;
    }

    /// Resolves the full system path to Windows PowerShell 5.1 (`%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`).
    public static string ResolveWindowsPowerShellPath()
    {
        var systemRoot = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        if (string.IsNullOrWhiteSpace(systemRoot))
            systemRoot = Environment.GetEnvironmentVariable("SystemRoot");
        if (string.IsNullOrWhiteSpace(systemRoot))
            systemRoot = @"C:\Windows";
        return Path.Combine(systemRoot, "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
    }

    /// Returns a static, parameterized PowerShell script that waits for the current HermesHQ process
    /// to exit, copies the staged update over the install folder using `-LiteralPath`, relaunches
    /// `HermesHQ.exe`, and removes the staging directory. No paths are ever interpolated into script text.
    public static string BuildApplyScript() =>
        """
        param(
            [Parameter(Mandatory = $true)][int]$WaitPid,
            [Parameter(Mandatory = $true)][string]$StagedDir,
            [Parameter(Mandatory = $true)][string]$InstallDir,
            [Parameter(Mandatory = $true)][string]$StagingRoot,
            [string]$ExeName = 'HermesHQ.exe'
        )

        $ErrorActionPreference = 'Stop'

        if ($ExeName -notmatch '^[A-Za-z0-9._-]+$' -or $ExeName -eq '.' -or $ExeName -eq '..') {
            exit 1
        }

        # Wait up to 30 seconds for HermesHQ.exe to exit cleanly
        for ($i = 0; $i -lt 120; $i++) {
            if (-not (Get-Process -Id $WaitPid -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Milliseconds 250
        }
        Start-Sleep -Milliseconds 350

        # Copy staged files into the install directory with brief retries for releasing handles
        $copied = $false
        for ($attempt = 0; $attempt -lt 10 -and -not $copied; $attempt++) {
            try {
                foreach ($item in Get-ChildItem -LiteralPath $StagedDir -Force) {
                    Copy-Item -LiteralPath $item.FullName -Destination $InstallDir -Recurse -Force
                }
                $copied = $true
            } catch {
                Start-Sleep -Milliseconds 500
            }
        }
        if (-not $copied) { exit 1 }

        # Relaunch the updated app
        $exePath = Join-Path -Path $InstallDir -ChildPath $ExeName
        if (Test-Path -LiteralPath $exePath) {
            Start-Process -FilePath $exePath -WorkingDirectory $InstallDir
        }

        # Clean up temporary staging folder
        Remove-Item -LiteralPath $StagingRoot -Recurse -Force -ErrorAction SilentlyContinue
        """.ReplaceLineEndings("\n");

    /// Builds the argument list passed to `ProcessStartInfo.ArgumentList` for `powershell.exe`
    /// so paths are never interpolated into shell or PowerShell script syntax.
    public static IReadOnlyList<string> BuildApplyArguments(
        string scriptPath,
        int waitPid,
        string stagedDir,
        string installDir,
        string stagingRoot,
        string exeName = DefaultExeName)
    {
        if (!IsSafePathSegment(exeName))
            throw new ArgumentException($"Invalid executable name: '{exeName}'.", nameof(exeName));
        return
        [
            "-NoProfile",
            "-ExecutionPolicy", "Bypass",
            "-WindowStyle", "Hidden",
            "-File", scriptPath,
            "-WaitPid", waitPid.ToString(CultureInfo.InvariantCulture),
            "-StagedDir", stagedDir,
            "-InstallDir", installDir,
            "-StagingRoot", stagingRoot,
            "-ExeName", exeName,
        ];
    }

    public static async Task<UpdateCheckResult> CheckForUpdateAsync(
        HttpClient http,
        Version currentVersion,
        Architecture arch,
        string? apiUrl = null,
        CancellationToken ct = default)
    {
        var normalizedCurrent = Normalize(currentVersion);
        var targetUrl = apiUrl ?? DefaultReleasesApiUrl;
        if (!IsAllowedGitHubUrl(targetUrl))
            return new UpdateCheckResult(UpdateStatus.Failed, normalizedCurrent, null, "Update feed URL is not an allowlisted GitHub HTTPS endpoint.");

        try
        {
            using var resp = await SendGitHubGetAsync(
                http,
                targetUrl,
                normalizedCurrent.ToString(3),
                accept: "application/vnd.github+json",
                completionOption: HttpCompletionOption.ResponseContentRead,
                ct: ct);
            if ((int)resp.StatusCode == 404)
                return new UpdateCheckResult(UpdateStatus.UpToDate, normalizedCurrent, null);
            if (!resp.IsSuccessStatusCode)
                return new UpdateCheckResult(UpdateStatus.Failed, normalizedCurrent, null, $"GitHub returned HTTP {(int)resp.StatusCode}.");

            var json = await resp.Content.ReadAsStringAsync(ct);
            var latest = PickLatestRelease(json, arch);
            if (latest == null || !IsNewer(latest.Version, normalizedCurrent))
                return new UpdateCheckResult(UpdateStatus.UpToDate, normalizedCurrent, latest);

            return new UpdateCheckResult(UpdateStatus.UpdateAvailable, normalizedCurrent, latest);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or JsonException or InvalidDataException)
        {
            return new UpdateCheckResult(UpdateStatus.Failed, normalizedCurrent, null, "Couldn’t reach GitHub to check for updates.");
        }
    }

    public static async Task<StagedWindowsUpdate> DownloadAndStageAsync(
        HttpClient http,
        WindowsReleaseInfo release,
        string updatesRoot,
        IProgress<double>? progress = null,
        CancellationToken ct = default,
        AuthenticodeVerifier? signatureVerifier = null,
        long maxExtractBytes = DefaultMaxExtractBytes,
        int maxExtractEntries = DefaultMaxExtractEntries)
    {
        if (release.ChecksumsAsset == null)
            throw new InvalidDataException($"Update release {release.Tag} is missing {ChecksumsAssetName}; refusing unverified update.");
        if (!IsAllowedGitHubUrl(release.ZipAsset.DownloadUrl))
            throw new InvalidDataException("Update package URL is not an allowlisted GitHub HTTPS endpoint.");
        if (!IsAllowedGitHubUrl(release.ChecksumsAsset.DownloadUrl))
            throw new InvalidDataException("Update checksums URL is not an allowlisted GitHub HTTPS endpoint.");

        var zipFileName = Path.GetFileName(release.ZipAsset.Name);
        if (!IsSafePathSegment(zipFileName))
            throw new InvalidDataException($"Update package filename is invalid: '{release.ZipAsset.Name}'.");

        var stagingDir = Path.Combine(updatesRoot, release.Version.ToString(3));
        if (Directory.Exists(stagingDir))
            Directory.Delete(stagingDir, recursive: true);
        Directory.CreateDirectory(stagingDir);

        var zipPath = Path.Combine(stagingDir, zipFileName);
        try
        {
            progress?.Report(0.0);

            using (var resp = await SendGitHubGetAsync(
                http,
                release.ZipAsset.DownloadUrl,
                release.Version.ToString(3),
                accept: null,
                completionOption: HttpCompletionOption.ResponseHeadersRead,
                ct: ct))
            {
                resp.EnsureSuccessStatusCode();

                var totalBytes = resp.Content.Headers.ContentLength ?? release.ZipAsset.SizeBytes;
                if (totalBytes > DefaultMaxZipDownloadBytes)
                    throw new InvalidDataException($"Update archive exceeds maximum allowed download size ({DefaultMaxZipDownloadBytes} bytes).");

                await using var remote = await resp.Content.ReadAsStreamAsync(ct);
                await using var local = File.Create(zipPath);
                var buffer = new byte[81920];
                long copied = 0;
                int read;
                while ((read = await remote.ReadAsync(buffer, ct)) > 0)
                {
                    copied += read;
                    if (copied > DefaultMaxZipDownloadBytes)
                        throw new InvalidDataException($"Update archive exceeds maximum allowed download size ({DefaultMaxZipDownloadBytes} bytes).");
                    await local.WriteAsync(buffer.AsMemory(0, read), ct);
                    if (totalBytes > 0)
                        progress?.Report(Math.Min(0.90, 0.90 * copied / totalBytes));
                }
            }

            progress?.Report(0.92);
            string sumsText;
            using (var sumResp = await SendGitHubGetAsync(
                http,
                release.ChecksumsAsset.DownloadUrl,
                release.Version.ToString(3),
                accept: null,
                completionOption: HttpCompletionOption.ResponseHeadersRead,
                ct: ct))
            {
                sumResp.EnsureSuccessStatusCode();
                sumsText = await ReadBoundedTextAsync(sumResp.Content, DefaultMaxChecksumsBytes, ct);
            }

            var expected = ParseChecksumForFile(sumsText, release.ZipAsset.Name);
            if (expected == null || !VerifyFileSha256(zipPath, expected))
                throw new InvalidDataException("Downloaded update failed SHA-256 integrity verification.");

            progress?.Report(0.95);
            var extractDir = Path.Combine(stagingDir, "extracted");
            ExtractZipSafely(zipPath, extractDir, maxExtractBytes, maxExtractEntries);
            var contentRoot = ResolveStagedContentRoot(extractDir);

            progress?.Report(0.98);
            var exePath = Path.Combine(contentRoot, DefaultExeName);
            var verifier = signatureVerifier ?? (path => VerifyAuthenticodeSignature(path));
            var sig = verifier(exePath);
            if (!sig.IsValid)
                throw new InvalidDataException(sig.ErrorMessage ?? "Downloaded update failed Authenticode signature verification.");

            progress?.Report(1.0);
            return new StagedWindowsUpdate(release, contentRoot, stagingDir);
        }
        catch
        {
            try { if (Directory.Exists(stagingDir)) Directory.Delete(stagingDir, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            throw;
        }
    }

    private static async Task<HttpResponseMessage> SendGitHubGetAsync(
        HttpClient http,
        string url,
        string versionTag,
        string? accept,
        HttpCompletionOption completionOption,
        CancellationToken ct)
    {
        var currentUrl = url;
        for (var hop = 0; hop <= MaxRedirects; hop++)
        {
            if (!IsAllowedGitHubUrl(currentUrl))
                throw new InvalidDataException("Refused redirect to non-GitHub or insecure update URL.");

            using var req = new HttpRequestMessage(HttpMethod.Get, currentUrl);
            req.Headers.UserAgent.Add(new ProductInfoHeaderValue("HermesHQ-Windows", versionTag));
            if (!string.IsNullOrEmpty(accept))
                req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue(accept));

            var resp = await http.SendAsync(req, completionOption, ct);
            if (IsRedirect(resp.StatusCode) && resp.Headers.Location is { } loc)
            {
                var next = loc.IsAbsoluteUri ? loc : new Uri(new Uri(currentUrl), loc);
                resp.Dispose();
                if (hop == MaxRedirects)
                    throw new InvalidDataException("Update download exceeded maximum redirect count.");
                currentUrl = next.AbsoluteUri;
                continue;
            }
            return resp;
        }
        throw new InvalidDataException("Update download exceeded maximum redirect count.");
    }

    private static bool IsRedirect(HttpStatusCode status) =>
        status is HttpStatusCode.MovedPermanently
            or HttpStatusCode.Found
            or HttpStatusCode.SeeOther
            or HttpStatusCode.TemporaryRedirect
            or HttpStatusCode.PermanentRedirect;

    private static async Task<string> ReadBoundedTextAsync(HttpContent content, long maxBytes, CancellationToken ct)
    {
        if (content.Headers.ContentLength is { } len && len > maxBytes)
            throw new InvalidDataException("Checksums file exceeds maximum allowed size.");
        await using var stream = await content.ReadAsStreamAsync(ct);
        using var ms = new MemoryStream();
        var buffer = new byte[16384];
        long total = 0;
        int read;
        while ((read = await stream.ReadAsync(buffer, ct)) > 0)
        {
            total += read;
            if (total > maxBytes)
                throw new InvalidDataException("Checksums file exceeds maximum allowed size.");
            ms.Write(buffer, 0, read);
        }
        return Encoding.UTF8.GetString(ms.ToArray());
    }

    // ---------------------------------------------------------------- WinVerifyTrust P/Invoke (Windows only)

    private static readonly Guid WintrustActionGenericVerifyV2 = new("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");

    private const uint WtdUiNone = 2;
    private const uint WtdRevokeWholeChain = 1;
    private const uint WtdChoiceFile = 1;
    private const uint WtdStateActionVerify = 1;
    private const uint WtdStateActionClose = 2;
    private const uint WtdRevocationCheckChain = 0x00000040;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WinTrustFileInfo
    {
        public uint cbStruct;
        public IntPtr pcwszFilePath;
        public IntPtr hFile;
        public IntPtr pgKnownSubject;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WinTrustData
    {
        public uint cbStruct;
        public IntPtr pPolicyCallbackData;
        public IntPtr pSIPClientData;
        public uint dwUIChoice;
        public uint fdwRevocationChecks;
        public uint dwUnionChoice;
        public IntPtr pFile;
        public uint dwStateAction;
        public IntPtr hWVTStateData;
        public IntPtr pwszURLReference;
        public uint dwProvFlags;
        public uint dwUIContext;
        public IntPtr pSignatureSettings;
    }

    [DllImport("wintrust.dll", ExactSpelling = true, SetLastError = false, CharSet = CharSet.Unicode)]
    private static extern uint WinVerifyTrust(IntPtr hwnd, ref Guid pgActionID, ref WinTrustData pWVTData);

    private static uint WinVerifyTrustFile(string filePath)
    {
        var filePathPtr = IntPtr.Zero;
        var fileInfoPtr = IntPtr.Zero;
        var actionId = WintrustActionGenericVerifyV2;
        var data = default(WinTrustData);
        try
        {
            filePathPtr = Marshal.StringToCoTaskMemUni(filePath);
            var fileInfo = new WinTrustFileInfo
            {
                cbStruct = (uint)Marshal.SizeOf<WinTrustFileInfo>(),
                pcwszFilePath = filePathPtr,
                hFile = IntPtr.Zero,
                pgKnownSubject = IntPtr.Zero,
            };
            fileInfoPtr = Marshal.AllocCoTaskMem(Marshal.SizeOf<WinTrustFileInfo>());
            Marshal.StructureToPtr(fileInfo, fileInfoPtr, false);

            data = new WinTrustData
            {
                cbStruct = (uint)Marshal.SizeOf<WinTrustData>(),
                dwUIChoice = WtdUiNone,
                fdwRevocationChecks = WtdRevokeWholeChain,
                dwUnionChoice = WtdChoiceFile,
                pFile = fileInfoPtr,
                dwStateAction = WtdStateActionVerify,
                dwProvFlags = WtdRevocationCheckChain,
            };

            return WinVerifyTrust(IntPtr.Zero, ref actionId, ref data);
        }
        finally
        {
            if (data.hWVTStateData != IntPtr.Zero)
            {
                data.dwStateAction = WtdStateActionClose;
                _ = WinVerifyTrust(IntPtr.Zero, ref actionId, ref data);
            }
            if (fileInfoPtr != IntPtr.Zero) Marshal.FreeCoTaskMem(fileInfoPtr);
            if (filePathPtr != IntPtr.Zero) Marshal.FreeCoTaskMem(filePathPtr);
        }
    }
}
