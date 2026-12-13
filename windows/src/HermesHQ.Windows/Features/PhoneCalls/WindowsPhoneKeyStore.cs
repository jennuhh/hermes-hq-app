using System.Security.Cryptography;
using System.Text;
using Hermes.Core.PhoneCalls;
using Windows.Security.Credentials;

namespace HermesHQ.Features.PhoneCalls;

/// Windows Credential Locker secret store for per-account samplehost API keys (mirroring `PhoneKeychain` on macOS).
internal sealed class WindowsPhoneKeyStore : IPhoneKeyStore
{
    private const string Resource = "ai.hermes.hqwindows.phone.samplehost";
    private const int ElementNotFound = unchecked((int)0x80070490);
    private PasswordVault? _vault;

    private PasswordVault? Vault()
    {
        if (_vault != null) return _vault;
        try { return _vault = new PasswordVault(); }
        catch (Exception) { return null; }
    }

    private static string UserFor(string accountId) =>
        "samplehost-" + Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(accountId)))[..24];

    public string? ReadKey(string accountId) => TryReadKey(accountId, out var key) ? key : null;

    public bool TryReadKey(string accountId, out string? value)
    {
        value = null;
        try
        {
            if (Vault() is not { } vault) return false;
            var cred = vault.Retrieve(Resource, UserFor(accountId));
            cred.RetrievePassword();
            if (string.IsNullOrWhiteSpace(cred.Password)) return false;
            value = cred.Password;
            return true;
        }
        catch (Exception ex) when (ex.HResult == ElementNotFound) { return true; }
        catch (Exception) { return false; }
    }

    public void SaveKey(string accountId, string apiKey)
    {
        var clean = apiKey.Trim();
        if (clean.Length == 0) throw new ArgumentException("Paste your samplehost API key first.");
        var vault = Vault() ?? throw new InvalidOperationException("Windows Credential Locker isn’t available. Try again.");
        // Add updates the same resource/user pair. Never delete a working key before saving its replacement.
        try
        {
            vault.Add(new PasswordCredential(Resource, UserFor(accountId), clean));
            if (ReadKey(accountId) != clean) throw new InvalidOperationException();
        }
        catch (Exception)
        {
            throw new InvalidOperationException("Windows couldn’t save this key. Check Credential Locker and try again.");
        }
    }

    public void DeleteKey(string accountId) => TryDeleteKey(accountId);

    public bool TryDeleteKey(string accountId)
    {
        try
        {
            if (Vault() is not { } vault) return false;
            var cred = vault.Retrieve(Resource, UserFor(accountId));
            vault.Remove(cred);
            return true;
        }
        catch (Exception ex) when (ex.HResult == ElementNotFound) { return true; }
        catch (Exception) { return false; }
    }
}
