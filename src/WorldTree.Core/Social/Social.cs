using System.IO.Compression;
using System.Text.Json;
using System.Text.Json.Nodes;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;
using WorldTree.Core.Security;

namespace WorldTree.Core.Social;

/// <summary>What each platform genuinely allows a personal application to do (as of this release).</summary>
public sealed record PlatformCapability(string Platform, bool OAuthAvailable, bool FollowerListViaApi, bool ExportImportSupported, string ExportInstructions, string Limitations);

public static class Platforms
{
    public static readonly List<PlatformCapability> All =
    [
        new("instagram", true, false, true, "Instagram app → Accounts Center → Your information and permissions → Download your information → select Followers and following, format JSON.", "The Instagram API does not expose follower/following lists to third-party apps. Use the official data export."),
        new("facebook", true, false, true, "Accounts Center → Download your information → Connections → Friends, format JSON.", "Graph API does not return a user's friends list beyond friends who also use the app. Use the data export."),
        new("x", true, false, true, "Settings → Your account → Download an archive of your data. Import following.js / follower.js.", "Follower lists via API require a paid tier; archive contains account IDs (handles resolved only if present)."),
        new("youtube", true, false, false, "Google Takeout → YouTube → subscriptions.csv (channels you subscribe to).", "Subscriber identities are not available to channel owners; subscriptions you made can be imported (one-way, not mutual)."),
        new("twitch", true, true, false, "—", "Helix API lists accounts you follow with user OAuth; follower list requires broadcaster scope. Not implemented in V0.1.0."),
        new("tiktok", true, false, false, "Settings → Account → Download your data (JSON).", "Export importer planned; API does not expose follower lists to third-party apps."),
        new("reddit", true, false, false, "reddit.com/settings/data-request", "Reddit has no mutual-follow graph for most users. Not implemented."),
        new("threads", true, false, false, "Instagram Accounts Center export.", "Not implemented in V0.1.0."),
        new("linkedin", true, false, true, "Settings → Data privacy → Get a copy of your data → Connections (Connections.csv).", "LinkedIn API does not provide connections to third-party apps; use Connections.csv (imported as confirmed mutual connections)."),
    ];
}

public sealed record SocialContact(string Id, string AccountId, string Handle, string? DisplayName, bool FollowsMe, bool IFollow, string? PersonId, string Group)
{
    public bool Mutual => FollowsMe && IFollow;
}

public sealed record SocialImportResult(string AccountId, string Platform, int Followers, int Following, int Mutual, List<string> FilesRead);

/// <summary>
/// Connected Accounts &amp; Friends. Only the user's own exported data is read. Mutual follows are
/// presented as mutual follows — never auto-promoted to friendship or kinship. No scraping, no
/// recursive traversal of anyone else's network.
/// </summary>
public sealed class SocialCenter(GraphStore store, SecretStore secrets)
{
    public List<object> AccountsWithCapabilities()
    {
        var accounts = store.Db.Query("SELECT id,platform,handle,status,capabilities,connected_at,imported_at FROM connected_accounts", null,
            r => new { id = r.GetString(0), platform = r.GetString(1), handle = Database.Str(r, "handle"), status = r.GetString(3), capabilities = r.GetString(4), connectedAt = Database.Str(r, "connected_at"), importedAt = Database.Str(r, "imported_at") });
        return Platforms.All.Select(p =>
        {
            var acc = accounts.FirstOrDefault(a => a.platform == p.Platform);
            return (object)new
            {
                platform = p.Platform,
                accountConnected = acc is not null,
                handle = acc?.handle,
                status = acc?.status ?? "not connected",
                authorizedInformation = acc is null ? "none" : "your own exported followers/following lists",
                mediaAccess = "not available in V0.1.0",
                contactListAccess = p.FollowerListViaApi ? "available via API (not implemented)" : "not available via API",
                dataImportAvailable = p.ExportImportSupported,
                permissionsRestricted = !p.FollowerListViaApi,
                integrationAvailable = p.ExportImportSupported,
                exportInstructions = p.ExportInstructions,
                limitations = p.Limitations,
                importedAt = acc?.importedAt,
                accountId = acc?.id,
            };
        }).ToList();
    }

    private string EnsureAccount(string platform, string? handle)
    {
        var id = store.Db.Scalar<string>("SELECT id FROM connected_accounts WHERE platform=$p", new { p = platform });
        if (id is not null) { store.Db.Exec("UPDATE connected_accounts SET imported_at=$n, handle=COALESCE($h,handle) WHERE id=$i", new { n = Database.Now(), h = handle, i = id }); return id; }
        id = Database.NewId();
        store.Db.Exec("INSERT INTO connected_accounts(id,platform,handle,status,capabilities,connected_at,imported_at) VALUES($i,$p,$h,'export-imported',$c,$n,$n)",
            new { i = id, p = platform, h = handle, c = JsonSerializer.Serialize(Platforms.All.First(x => x.Platform == platform)), n = Database.Now() });
        return id;
    }

    /// <summary>Stores an OAuth token for a platform in OS-protected storage (DPAPI on Windows). Raw passwords are never accepted.</summary>
    public void StoreOAuthToken(string platform, string accessToken)
    {
        var accountId = EnsureAccount(platform, null);
        secrets.Put("oauth:" + platform, accessToken);
        store.Db.Exec("UPDATE connected_accounts SET token_ref=$t, status='oauth-connected' WHERE id=$i", new { t = "oauth:" + platform, i = accountId });
        store.Log.Audit("user", "account.token.stored", platform);
    }

    /// <summary>Disconnects an account: deletes the stored token and (optionally) every imported contact.</summary>
    public void Disconnect(string platform, bool deleteImportedData)
    {
        secrets.Delete("oauth:" + platform);
        var id = store.Db.Scalar<string>("SELECT id FROM connected_accounts WHERE platform=$p", new { p = platform });
        if (id is null) return;
        if (deleteImportedData)
        {
            store.Db.Exec("DELETE FROM relationships WHERE type='mutual_follow' AND detail=$d", new { d = "import:" + platform });
            store.Db.Exec("DELETE FROM connected_accounts WHERE id=$i", new { i = id }); // cascades to social_contacts
        }
        else store.Db.Exec("UPDATE connected_accounts SET status='disconnected', token_ref=NULL WHERE id=$i", new { i = id });
        store.Log.Audit("user", deleteImportedData ? "account.deleted" : "account.disconnected", platform);
        store.Log.Record("GUARDIAN", "account.disconnected", $"{platform} disconnected{(deleteImportedData ? " and imported data deleted" : "")}.");
    }

    /// <summary>Imports an Instagram data export (zip or extracted folder or individual JSON files).</summary>
    public SocialImportResult ImportInstagramExport(string path, string? myHandle = null)
    {
        var files = new List<(string Name, string Json)>();
        if (File.Exists(path) && path.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
        {
            using var zip = ZipFile.OpenRead(path);
            foreach (var e in zip.Entries.Where(e => e.Name.StartsWith("followers") && e.Name.EndsWith(".json") || e.Name == "following.json"))
            {
                if (e.Length > 200_000_000) throw new InvalidDataException("Export file too large.");
                using var sr = new StreamReader(e.Open());
                files.Add((e.FullName, sr.ReadToEnd()));
            }
        }
        else if (Directory.Exists(path))
        {
            foreach (var f in Directory.EnumerateFiles(path, "*.json", SearchOption.AllDirectories).Where(f => Path.GetFileName(f) is var n && (n.StartsWith("followers") || n == "following.json")))
                files.Add((f, File.ReadAllText(f)));
        }
        else if (File.Exists(path)) files.Add((path, File.ReadAllText(path)));
        else throw new FileNotFoundException("Export not found", path);

        var followers = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var following = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, json) in files)
        {
            var node = JsonNode.Parse(json);
            var isFollowing = Path.GetFileName(name).StartsWith("following");
            JsonArray? items = node switch
            {
                JsonArray a => a,
                JsonObject o => o["relationships_following"]?.AsArray() ?? o["relationships_followers"]?.AsArray(),
                _ => null,
            };
            foreach (var item in items ?? [])
            {
                var sld = item?["string_list_data"]?.AsArray().FirstOrDefault();
                var handle = sld?["value"]?.GetValue<string>() ?? item?["title"]?.GetValue<string>()
                             ?? sld?["href"]?.GetValue<string>()?.TrimEnd('/').Split('/').Last();
                if (string.IsNullOrWhiteSpace(handle)) continue;
                (isFollowing ? following : followers).Add(handle.Trim().TrimStart('@'));
            }
        }
        return StoreContacts("instagram", myHandle, followers, following, files.Select(f => Path.GetFileName(f.Name)).ToList());
    }

    /// <summary>Generic CSV: handle,display_name,follows_me,i_follow (e.g. LinkedIn Connections.csv converted, or other exports).</summary>
    public SocialImportResult ImportCsv(string platform, string csvPath)
    {
        var followers = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var following = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var names = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var line in File.ReadLines(csvPath).Skip(1))
        {
            var cols = line.Split(',');
            if (cols.Length < 1 || string.IsNullOrWhiteSpace(cols[0])) continue;
            var h = cols[0].Trim().TrimStart('@');
            if (cols.Length > 1 && cols[1].Trim().Length > 0) names[h] = cols[1].Trim();
            var fm = cols.Length > 2 && cols[2].Trim() is "1" or "true" or "yes";
            var ifo = cols.Length > 3 && cols[3].Trim() is "1" or "true" or "yes";
            if (platform == "linkedin" && cols.Length <= 2) { fm = ifo = true; } // LinkedIn connections are mutual by definition
            if (fm) followers.Add(h);
            if (ifo) following.Add(h);
        }
        return StoreContacts(platform, null, followers, following, [Path.GetFileName(csvPath)], names);
    }

    private SocialImportResult StoreContacts(string platform, string? myHandle, HashSet<string> followers, HashSet<string> following, List<string> files, Dictionary<string, string>? names = null)
    {
        var accountId = EnsureAccount(platform, myHandle);
        store.Db.Write((c, t) =>
        {
            foreach (var h in followers.Union(following, StringComparer.OrdinalIgnoreCase))
                Database.Exec(c, """
                    INSERT INTO social_contacts(id,account_id,handle,display_name,follows_me,i_follow,group_label,created_at) VALUES($i,$a,$h,$d,$fm,$if,$g,$n)
                    ON CONFLICT(account_id,handle) DO UPDATE SET follows_me=excluded.follows_me, i_follow=excluded.i_follow, display_name=COALESCE(excluded.display_name, social_contacts.display_name)
                    """, new { i = Database.NewId(), a = accountId, h, d = names?.GetValueOrDefault(h), fm = followers.Contains(h) ? 1 : 0, @if = following.Contains(h) ? 1 : 0, g = followers.Contains(h) && following.Contains(h) ? "mutual" : "unsorted", n = Database.Now() }, t);
        });
        var mutual = followers.Intersect(following, StringComparer.OrdinalIgnoreCase).Count();
        store.Log.Record("SOCIAL", "export.imported", $"Imported {platform} export: {followers.Count} followers, {following.Count} following, {mutual} mutual follows.", accountId);
        store.Log.Audit("user", "social.import", platform, $"{followers.Count}/{following.Count}");
        return new SocialImportResult(accountId, platform, followers.Count, following.Count, mutual, files);
    }

    public List<SocialContact> Contacts(string? group = null, bool mutualOnly = false, int limit = 5000) => store.Db.Query("""
        SELECT id,account_id,handle,display_name,follows_me,i_follow,person_id,group_label FROM social_contacts
        WHERE ($g IS NULL OR group_label=$g) AND ($m=0 OR (follows_me=1 AND i_follow=1)) ORDER BY handle LIMIT $l
        """, new { g = group, m = mutualOnly ? 1 : 0, l = limit },
        r => new SocialContact(r.GetString(0), r.GetString(1), r.GetString(2), Database.Str(r, "display_name"), r.GetInt32(4) == 1, r.GetInt32(5) == 1, Database.Str(r, "person_id"), r.GetString(7)));

    public static readonly string[] Groups = ["mutual", "confirmed_friend", "family", "professional", "public_figure", "pending", "unverified", "unsorted"];

    public void SetGroup(string contactId, string group)
    {
        if (!Groups.Contains(group) && !group.StartsWith("custom:")) throw new ArgumentException("Unknown group");
        store.Db.Exec("UPDATE social_contacts SET group_label=$g WHERE id=$i", new { g = group, i = contactId });
    }

    /// <summary>
    /// Links a contact to a world-tree profile. Creates a private, consent-scoped participant profile if needed.
    /// The edge type reflects only what the user confirms: mutual follow by default; "confirmed_friend" only when the user says so.
    /// </summary>
    public string LinkToPerson(string contactId, string rootPersonId, bool confirmedFriend, string? existingPersonId = null)
    {
        var contact = store.Db.Query("SELECT handle,display_name,follows_me,i_follow,account_id FROM social_contacts WHERE id=$i", new { i = contactId },
            r => (Handle: r.GetString(0), Name: Database.Str(r, "display_name"), FM: r.GetInt32(2) == 1, IF: r.GetInt32(3) == 1, Acc: r.GetString(4))).First();
        var platform = store.Db.Scalar<string>("SELECT platform FROM connected_accounts WHERE id=$i", new { i = contact.Acc })!;
        var pid = existingPersonId ?? store.AddPerson(new Person
        {
            DisplayName = contact.Name ?? "@" + contact.Handle, IsLiving = true, Category = PersonCategory.Participant,
            Visibility = Visibilities.Private, ExternalIds = new() { [platform] = contact.Handle },
        }).Id;
        store.Db.Exec("UPDATE social_contacts SET person_id=$p, group_label=CASE WHEN $cf=1 THEN 'confirmed_friend' ELSE group_label END WHERE id=$i", new { p = pid, cf = confirmedFriend ? 1 : 0, i = contactId });
        if (contact.FM && contact.IF)
            store.AddRelationship(new Relationship { FromId = rootPersonId, ToId = pid, Type = RelTypes.MutualFollow, Category = "social", Status = RelStatus.Verified, Detail = "import:" + platform, CreatedBy = "social-import", Confidence = 1 });
        if (confirmedFriend)
            store.AddRelationship(new Relationship { FromId = rootPersonId, ToId = pid, Type = RelTypes.ConfirmedFriend, Category = "social", Status = RelStatus.Verified, Detail = "confirmed by user", CreatedBy = "user", Confidence = 1 });
        store.Log.Audit("user", "social.link", pid, platform);
        return pid;
    }
}
