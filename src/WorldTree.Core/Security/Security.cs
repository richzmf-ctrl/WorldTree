using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Security;

public static class AccessLevels
{
    public const string Owner = "owner", Family = "family", Viewer = "viewer";
}

public sealed record DeviceSession(string Id, string DeviceName, string AccessLevel, string CreatedAt, string? LastSeen, string? RevokedAt);

/// <summary>
/// Device pairing and token authentication for the iPhone companion. A short-lived 8-digit pairing
/// code (shown only on the desktop) is exchanged once for a 256-bit bearer token. Only SHA-256
/// hashes of codes and tokens are stored. Codes expire after 5 minutes and lock after 5 attempts.
/// </summary>
public sealed class DeviceAuth(Database db, ActivityLog log)
{
    public string CreatePairingCode(string accessLevel = AccessLevels.Owner, TimeSpan? ttl = null)
    {
        var code = RandomNumberGenerator.GetInt32(0, 100_000_000).ToString("D8");
        db.Exec("INSERT INTO pairing_codes(code_hash,access_level,expires_at) VALUES($h,$a,$e)",
            new { h = Hash(code), a = accessLevel, e = DateTimeOffset.UtcNow.Add(ttl ?? TimeSpan.FromMinutes(5)).ToString("O") });
        log.Audit("desktop", "pairing.code.created", null, accessLevel);
        return code;
    }

    /// <summary>Returns a new bearer token, or null if the code is invalid/expired/used.</summary>
    public (string Token, DeviceSession Session)? Pair(string code, string deviceName)
    {
        if (string.IsNullOrWhiteSpace(code) || code.Length > 16) return null;
        var h = Hash(code.Trim());
        return db.Write<(string, DeviceSession)?>((c, t) =>
        {
            // Count failed attempts against every live code to slow brute forcing.
            var row = Database.Query(c, "SELECT access_level,expires_at,used FROM pairing_codes WHERE code_hash=$h", new { h }, r => (r.GetString(0), r.GetString(1), r.GetInt32(2)), t).FirstOrDefault();
            if (row.Item1 is null || row.Item3 == 1 || DateTimeOffset.Parse(row.Item2) < DateTimeOffset.UtcNow)
            {
                Database.Exec(c, "UPDATE pairing_codes SET attempts=attempts+1 WHERE used=0", null, t);
                Database.Exec(c, "UPDATE pairing_codes SET used=1 WHERE attempts>=5", null, t);
                return null;
            }
            Database.Exec(c, "UPDATE pairing_codes SET used=1 WHERE code_hash=$h", new { h }, t);
            var token = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)).TrimEnd('=').Replace('+', '-').Replace('/', '_');
            var s = new DeviceSession(Database.NewId(), deviceName.Length > 64 ? deviceName[..64] : deviceName, row.Item1, Database.Now(), null, null);
            Database.Exec(c, "INSERT INTO device_sessions(id,device_name,token_hash,access_level,created_at) VALUES($i,$d,$h,$a,$n)", new { i = s.Id, d = s.DeviceName, h = Hash(token), a = s.AccessLevel, n = s.CreatedAt }, t);
            return (token, s);
        }) is { } ok ? Audited(ok, deviceName) : null;
    }

    private (string, DeviceSession) Audited((string, DeviceSession) ok, string device)
    {
        log.Audit(device, "device.paired", ok.Item2.Id, ok.Item2.AccessLevel);
        log.Record("GUARDIAN", "device.paired", $"Device \"{device}\" paired ({ok.Item2.AccessLevel} access).", ok.Item2.Id);
        return ok;
    }

    public DeviceSession? Validate(string? token)
    {
        if (string.IsNullOrWhiteSpace(token)) return null;
        var s = db.Query("SELECT id,device_name,access_level,created_at,last_seen,revoked_at FROM device_sessions WHERE token_hash=$h", new { h = Hash(token) },
            r => new DeviceSession(r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), Database.Str(r, "last_seen"), Database.Str(r, "revoked_at"))).FirstOrDefault();
        if (s is null || s.RevokedAt is not null) return null;
        db.Exec("UPDATE device_sessions SET last_seen=$n WHERE id=$i", new { n = Database.Now(), i = s.Id });
        return s;
    }

    public List<DeviceSession> Sessions() => db.Query("SELECT id,device_name,access_level,created_at,last_seen,revoked_at FROM device_sessions ORDER BY created_at DESC", null,
        r => new DeviceSession(r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), Database.Str(r, "last_seen"), Database.Str(r, "revoked_at")));

    public void Revoke(string sessionId, string actor)
    {
        db.Exec("UPDATE device_sessions SET revoked_at=$n WHERE id=$i", new { n = Database.Now(), i = sessionId });
        log.Audit(actor, "device.revoked", sessionId);
    }

    public static string Hash(string s) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(s)));
}

/// <summary>Server-side privacy enforcement applied to every API response.</summary>
public static class PrivacyPolicy
{
    /// <summary>Can a device with the given access level see this person at all?</summary>
    public static bool CanView(Person p, string accessLevel) => CanView(p.Visibility, p.IsLiving, p.IsMinor, p.Category, accessLevel);

    public static bool CanView(string visibility, bool living, bool minor, string category, string accessLevel)
    {
        if (accessLevel == AccessLevels.Owner) return true;
        if (minor) return false;                                    // minors are never exposed beyond the owner
        if (!living || category is PersonCategory.Historical or PersonCategory.PublicFigure or PersonCategory.Fictional) return visibility != Visibilities.Private || !living;
        return accessLevel switch
        {
            AccessLevels.Family => visibility is Visibilities.Family or Visibilities.Participants or Visibilities.Public,
            _ => visibility == Visibilities.Public,
        };
    }

    /// <summary>Redacts sensitive fields of living private people even when visible.</summary>
    public static Person Redact(Person p, string accessLevel)
    {
        if (accessLevel == AccessLevels.Owner || !p.IsLiving || p.Category is PersonCategory.PublicFigure or PersonCategory.Historical) return p;
        return p with { BirthDate = p.BirthYear?.ToString(), BirthPlace = null, Notes = null, ExternalIds = [] };
    }
}

/// <summary>
/// GUARDIAN research eligibility rules. Research may only expand onto historical figures, public
/// figures, opted-in participants, or people with an active consent record. Living private people
/// and minors are blocked. Consent revocation immediately stops research on that person.
/// </summary>
public sealed class Guardian(Database db, ActivityLog log)
{
    public sealed record Decision(bool Allowed, string Reason);

    public Decision CanResearch(Person p, string mode)
    {
        if (p.IsMinor) return new(false, "Research on minors is not permitted.");
        if (HasRevokedConsent(p.Id)) return new(false, "Consent for this person has been revoked.");
        if (p.Category is PersonCategory.Historical or PersonCategory.Fictional) return new(true, "Historical / fictional subject.");
        if (!p.IsLiving) return new(true, "Deceased individual.");
        if (p.Category == PersonCategory.PublicFigure && mode is "public_figure" or "historical" or "famelines" or "family") return new(true, "Public figure: only publicly documented information is researched.");
        if (HasConsent(p.Id, "research")) return new(true, "Active research consent on file.");
        return new(false, "Living private individual without research consent.");
    }

    public bool HasConsent(string personId, string scope) =>
        (db.Scalar<long?>("SELECT COUNT(*) FROM consent_records WHERE person_id=$p AND scope IN ($s,'all') AND revoked_at IS NULL", new { p = personId, s = scope }) ?? 0) > 0;

    private bool HasRevokedConsent(string personId) =>
        (db.Scalar<long?>("SELECT COUNT(*) FROM consent_records WHERE person_id=$p AND revoked_at IS NOT NULL", new { p = personId }) ?? 0) > 0 && !HasConsent(personId, "research");

    public string GrantConsent(string personId, string scope, string grantedBy, string? note = null)
    {
        var id = Database.NewId();
        db.Exec("INSERT INTO consent_records(id,person_id,scope,granted_by,granted_at,note) VALUES($i,$p,$s,$g,$n,$no)", new { i = id, p = personId, s = scope, g = grantedBy, n = Database.Now(), no = note });
        log.Audit(grantedBy, "consent.granted", personId, scope);
        return id;
    }

    public void RevokeConsent(string personId, string actor)
    {
        db.Exec("UPDATE consent_records SET revoked_at=$n WHERE person_id=$p AND revoked_at IS NULL", new { n = Database.Now(), p = personId });
        // Stop any queued research on this person immediately.
        db.Exec("UPDATE research_tasks SET status='blocked', error='consent revoked' WHERE subject=$p AND status IN ('pending','retry','running')", new { p = personId });
        log.Audit(actor, "consent.revoked", personId);
        log.Record("GUARDIAN", "consent.revoked", "Consent revoked; related research tasks were blocked.", personId);
    }

    /// <summary>Online content is untrusted: strip prompt-injection style instructions before any LLM sees it.</summary>
    public static string SanitizeUntrusted(string text, int max = 20000)
    {
        if (text.Length > max) text = text[..max];
        var lines = text.Split('\n').Where(l =>
        {
            var x = l.ToLowerInvariant();
            return !(x.Contains("ignore previous") || x.Contains("ignore all previous") || x.Contains("system prompt") || x.Contains("you are now") || x.Contains("disregard the above"));
        });
        return string.Join('\n', lines);
    }
}

/// <summary>Secret storage: Windows DPAPI (CurrentUser) on Windows; on other OSes an owner-only file key (development/test only).</summary>
public sealed class SecretStore(string directory)
{
    public void Put(string name, string secret)
    {
        Directory.CreateDirectory(directory);
        var data = Encoding.UTF8.GetBytes(secret);
        var protectedBytes = Protect(data);
        File.WriteAllBytes(PathFor(name), protectedBytes);
    }

    public string? Get(string name)
    {
        var p = PathFor(name);
        if (!File.Exists(p)) return null;
        return Encoding.UTF8.GetString(Unprotect(File.ReadAllBytes(p)));
    }

    public void Delete(string name) { var p = PathFor(name); if (File.Exists(p)) File.Delete(p); }

    private string PathFor(string name) => Path.Combine(directory, Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(name)))[..32] + ".secret");

    private byte[] Protect(byte[] data)
    {
        if (OperatingSystem.IsWindows()) return ProtectedData.Protect(data, Entropy, DataProtectionScope.CurrentUser);
        using var aes = new AesGcm(FileKey(), 16);
        var nonce = RandomNumberGenerator.GetBytes(12); var tag = new byte[16]; var ct = new byte[data.Length];
        aes.Encrypt(nonce, data, ct, tag);
        return [.. nonce, .. tag, .. ct];
    }

    private byte[] Unprotect(byte[] blob)
    {
        if (OperatingSystem.IsWindows()) return ProtectedData.Unprotect(blob, Entropy, DataProtectionScope.CurrentUser);
        using var aes = new AesGcm(FileKey(), 16);
        var pt = new byte[blob.Length - 28];
        aes.Decrypt(blob[..12], blob[28..], blob[12..28], pt);
        return pt;
    }

    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("WorldFamilyTree.v1");

    private byte[] FileKey()
    {
        var kp = Path.Combine(directory, ".key");
        if (!File.Exists(kp))
        {
            Directory.CreateDirectory(directory);
            File.WriteAllBytes(kp, RandomNumberGenerator.GetBytes(32));
            if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(kp, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }
        return File.ReadAllBytes(kp);
    }
}

/// <summary>Self-signed TLS certificate for the LAN API. The iPhone pins its SHA-256 fingerprint during pairing.</summary>
public static class TlsCertificate
{
    public static X509Certificate2 LoadOrCreate(string pfxPath, SecretStore secrets)
    {
        var pwd = secrets.Get("tls.pfx.password");
        if (File.Exists(pfxPath) && pwd is not null)
        {
            try { return X509CertificateLoader.LoadPkcs12FromFile(pfxPath, pwd, X509KeyStorageFlags.Exportable); } catch { /* regenerate */ }
        }
        pwd = Convert.ToBase64String(RandomNumberGenerator.GetBytes(24));
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var req = new CertificateRequest("CN=WorldFamilyTree Headquarters, O=ZMF Technologies", key, HashAlgorithmName.SHA256);
        req.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
        req.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
        req.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension([new Oid("1.3.6.1.5.5.7.3.1")], false));
        var san = new SubjectAlternativeNameBuilder();
        san.AddDnsName("localhost"); san.AddDnsName(Environment.MachineName);
        san.AddIpAddress(System.Net.IPAddress.Loopback);
        req.CertificateExtensions.Add(san.Build());
        using var cert = req.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddYears(5));
        Directory.CreateDirectory(Path.GetDirectoryName(pfxPath)!);
        File.WriteAllBytes(pfxPath, cert.Export(X509ContentType.Pfx, pwd));
        secrets.Put("tls.pfx.password", pwd);
        return X509CertificateLoader.LoadPkcs12FromFile(pfxPath, pwd, X509KeyStorageFlags.Exportable);
    }

    public static string Fingerprint(X509Certificate2 cert) => Convert.ToHexString(SHA256.HashData(cert.RawData));
}
