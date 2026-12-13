using System.Security.Cryptography;
using System.Text;

namespace Hermes.Core.Kanban;

/// Safe local cache path construction for gateway-sourced Kanban attachments (SEC-H11 / WUW-01):
/// never passes raw `attachment.Id` into `Path.Combine`; hashes the ID with SHA-256, sanitizes the
/// filename against traversal and Windows reserved device names, enforces canonical base-directory
/// containment, and rejects symlinks/junctions/reparse points.
public static class KanbanPaths
{
    private const int HashHexLength = 32;
    private const int MaxFilenameLength = 120;

    private static readonly HashSet<string> WindowsReservedNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    private static readonly HashSet<char> ForbiddenFileChars =
    [
        .. Path.GetInvalidFileNameChars(),
        '<', '>', ':', '"', '/', '\\', '|', '?', '*',
    ];

    /// Deterministic, filesystem-safe directory segment for an attachment ID: 32 lowercase hex chars of SHA-256.
    public static string AttachmentDirectorySegment(string attachmentId)
    {
        if (string.IsNullOrWhiteSpace(attachmentId))
            throw new ArgumentException("Attachment ID must not be empty.", nameof(attachmentId));
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(attachmentId));
        return Convert.ToHexStringLower(hash)[..HashHexLength];
    }

    /// Sanitizes an untrusted attachment filename into a single safe filename segment:
    /// strips path separators/control characters, neutralizes `.`/`..` and Windows reserved device names.
    public static string SafeFilename(string? rawFilename)
    {
        if (string.IsNullOrWhiteSpace(rawFilename)) return "attachment";

        var last = rawFilename.Replace('\\', '/').Split('/', StringSplitOptions.RemoveEmptyEntries).LastOrDefault() ?? "";
        var sb = new StringBuilder(last.Length);
        foreach (var ch in last)
        {
            if (char.IsControl(ch)) continue;
            sb.Append(ForbiddenFileChars.Contains(ch) ? '_' : ch);
        }

        // Trim whitespace and leading/trailing dots (Windows strips trailing dots/spaces).
        var cleaned = sb.ToString().Trim().Trim('.');
        if (cleaned.Length == 0 || cleaned is "." or "..") return "attachment";

        // Guard Windows reserved device names (e.g. "CON", "NUL.txt", "COM1.pdf").
        var stem = Path.GetFileNameWithoutExtension(cleaned);
        if (WindowsReservedNames.Contains(cleaned) || WindowsReservedNames.Contains(stem))
            cleaned = "_" + cleaned;

        if (cleaned.Length > MaxFilenameLength)
        {
            var ext = Path.GetExtension(cleaned);
            if (ext.Length > 0 && ext.Length <= 16 && ext.Length < MaxFilenameLength - 1)
                cleaned = cleaned[..(MaxFilenameLength - ext.Length)].TrimEnd('.', ' ') + ext;
            else
                cleaned = cleaned[..MaxFilenameLength].TrimEnd('.', ' ');
            if (cleaned.Length == 0 || cleaned is "." or "..") return "attachment";
        }

        return cleaned;
    }

    /// Computes the canonical attachment directory and file path strictly contained inside `baseDir`.
    /// Does not touch the filesystem.
    public static (string DirectoryPath, string FilePath) ResolveAttachmentPath(string baseDir, string attachmentId, string? filename)
    {
        if (string.IsNullOrWhiteSpace(baseDir))
            throw new ArgumentException("Base directory must not be empty.", nameof(baseDir));

        var canonicalBase = NormalizeDirectory(baseDir);
        var basePrefix = canonicalBase + Path.DirectorySeparatorChar;
        var segment = AttachmentDirectorySegment(attachmentId);
        var safeName = SafeFilename(filename);

        var dir = Path.GetFullPath(Path.Combine(canonicalBase, segment));
        if (!dir.StartsWith(basePrefix, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Attachment directory escaped base cache directory.");

        var dirPrefix = dir + Path.DirectorySeparatorChar;
        var file = Path.GetFullPath(Path.Combine(dir, safeName));
        if (!file.StartsWith(dirPrefix, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Attachment file escaped attachment cache directory.");

        return (dir, file);
    }

    /// Validates, ensures no reparse points/symlinks along the path from `baseDir` down to the target file,
    /// creates the attachment subdirectory, and returns the canonical target file path.
    public static string PrepareAttachmentFile(string baseDir, string attachmentId, string? filename)
    {
        var canonicalBase = NormalizeDirectory(baseDir);
        var (dir, file) = ResolveAttachmentPath(canonicalBase, attachmentId, filename);

        AssertNotReparsePointIfExists(canonicalBase);
        Directory.CreateDirectory(canonicalBase);
        AssertNotReparsePointIfExists(canonicalBase);

        AssertNotReparsePointIfExists(dir);
        Directory.CreateDirectory(dir);
        AssertNotReparsePointIfExists(dir);

        AssertNotReparsePointIfExists(file);
        return file;
    }

    /// Verifies an existing file path stays strictly inside `baseDir` and that neither the file nor
    /// its parent directories under `baseDir` are symlinks/junctions/reparse points.
    public static void AssertSafeExistingFile(string baseDir, string filePath)
    {
        var canonicalBase = NormalizeDirectory(baseDir);
        var basePrefix = canonicalBase + Path.DirectorySeparatorChar;
        var canonicalFile = Path.GetFullPath(filePath);
        if (!canonicalFile.StartsWith(basePrefix, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("Attachment path escaped base cache directory.");

        AssertNotReparsePointIfExists(canonicalBase);
        var parent = Path.GetDirectoryName(canonicalFile);
        while (!string.IsNullOrEmpty(parent) && parent.StartsWith(basePrefix, StringComparison.OrdinalIgnoreCase))
        {
            AssertNotReparsePointIfExists(parent);
            var next = Path.GetDirectoryName(parent);
            if (string.Equals(next, parent, StringComparison.OrdinalIgnoreCase)) break;
            parent = next;
        }
        AssertNotReparsePointIfExists(canonicalFile);
    }

    /// Throws `InvalidOperationException` if `path` exists and is a symlink, junction, or reparse point.
    public static void AssertNotReparsePointIfExists(string path)
    {
        if (File.Exists(path))
        {
            var info = new FileInfo(path);
            if ((info.Attributes & FileAttributes.ReparsePoint) != 0 || info.LinkTarget != null)
                throw new InvalidOperationException("Refusing to access symlink or reparse point.");
            return;
        }
        if (Directory.Exists(path))
        {
            var info = new DirectoryInfo(path);
            if ((info.Attributes & FileAttributes.ReparsePoint) != 0 || info.LinkTarget != null)
                throw new InvalidOperationException("Refusing to traverse symlink or reparse point.");
        }
    }

    private static string NormalizeDirectory(string dir)
    {
        var full = Path.GetFullPath(dir);
        return full.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
    }
}
