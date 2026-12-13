using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Hermes.Core.Browser;
using HermesHQ.Services;

namespace HermesHQ.Features.Browser;

/// A browser snapshot contains complete URLs. Store only DPAPI-protected data, scoped by account and profile.
internal sealed class PreviewStorage(string account, string profile)
{
    private static readonly DpapiLastPageProtector Protector = new();
    private static string Hash(string key) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(key)));
    private static string Folder(string id) => Path.Combine(AppPaths.Root, "browser-tabs", Hash(id));
    private readonly string _path = Path.Combine(Folder(account), Hash(profile) + ".dat");

    public PreviewWorkspace.Snapshot? Read()
    {
        try
        {
            if (File.Exists(_path) && Protector.Unprotect(File.ReadAllBytes(_path)) is { } bytes)
                return JsonSerializer.Deserialize<PreviewWorkspace.Snapshot>(bytes);
        }
        catch (Exception e) { AppLog.Note("preview", $"restore failed ({e.GetType().Name})"); }
        return null;
    }

    public void Write(PreviewWorkspace workspace)
    {
        try
        {
            var encrypted = Protector.Protect(JsonSerializer.SerializeToUtf8Bytes(workspace.Save()));
            Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
            File.WriteAllBytes(_path + ".new", encrypted);
            File.Move(_path + ".new", _path, overwrite: true);
        }
        catch (Exception e) { AppLog.Note("preview", $"save failed ({e.GetType().Name})"); }
    }

    public static void Purge(string accountId)
    {
        try { if (Directory.Exists(Folder(accountId))) Directory.Delete(Folder(accountId), recursive: true); }
        catch (IOException e) { AppLog.Note("preview", $"purge failed ({e.GetType().Name})"); }
        catch (UnauthorizedAccessException) { AppLog.Note("preview", "couldn’t purge preview data"); }
    }
}
