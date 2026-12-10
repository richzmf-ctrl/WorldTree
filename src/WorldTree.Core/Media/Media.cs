using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Media;

public static class MediaPermissions
{
    public const string OwnContent = "own_content", PublicDomain = "public_domain", Licensed = "licensed", PlatformPermitted = "platform_permitted", Unknown = "unknown";
    public static readonly string[] Processable = [OwnContent, PublicDomain, Licensed, PlatformPermitted];
}

public sealed record MediaAsset(string Id, string Title, string? Path, string? Url, string Kind, string Permission, string Status, double Progress, string? OcrText, string? Transcript, string? Analysis, string? Error, string CreatedAt);

public sealed record TextSegment(string Text, double? StartSeconds = null, double? EndSeconds = null);

public sealed record ExtractedStatement(string Subject, string Object, string Relation, string Quote, string? Timestamp, bool Speculative, string Pattern);

/// <summary>
/// Pulls explicitly stated relationships out of text (OCR output, transcripts, captions, documents).
/// It only extracts what is literally stated; hedged statements (rumour, "I think", "allegedly") are
/// flagged speculative and never become candidate facts. No inference from appearance or co-occurrence.
/// </summary>
public static partial class StatementExtractor
{
    private const string Name = @"((?:[A-Z][a-zA-Z'\-]+|[A-Z]\.)(?:\s+(?:[A-Z][a-zA-Z'\-]+|[A-Z]\.|de|van|von|da|del|la|le|of)){1,4})";
    private const string Kin = @"(father|mother|son|daughter|brother|sister|half-brother|half-sister|cousin|second cousin|third cousin|grandfather|grandmother|grandson|granddaughter|uncle|aunt|nephew|niece|husband|wife|stepfather|stepmother|stepson|stepdaughter|godfather|godmother|great-grandfather|great-grandmother|great-uncle|great-aunt|father-in-law|mother-in-law|brother-in-law|sister-in-law|ancestor|descendant)";

    [GeneratedRegex(Name + @"\s+(?:is|was)\s+(?:my|our)\s+" + Kin + @"\b")] private static partial Regex IsMy();
    [GeneratedRegex(@"\b(?:my|our)\s+" + Kin + @",?\s+" + Name)] private static partial Regex MyKinName();
    [GeneratedRegex(Name + @"\s+(?:is|was)\s+(?:the\s+)?" + Kin + @"\s+of\s+" + Name)] private static partial Regex IsKinOf();
    [GeneratedRegex(Name + @",?\s+(?:the\s+)?(son|daughter|child)\s+of\s+" + Name + @"(?:\s+and\s+" + Name + ")?")] private static partial Regex ChildOf();
    [GeneratedRegex(Name + @"\s+(?:married|wed|was married to|is married to)\s+" + Name)] private static partial Regex Married();
    [GeneratedRegex(Name + @"\s+and\s+" + Name + @"\s+(?:are|were)\s+(cousins|siblings|brothers|sisters|married|spouses)")] private static partial Regex AreKin();
    [GeneratedRegex(@"\b(rumou?r(?:s|ed)?|allegedly|supposedly|reportedly|i think|i believe|might be|may be|maybe|possibly|probably|gossip|speculat\w*|unconfirmed|claims? to be)\b", RegexOptions.IgnoreCase)] private static partial Regex Hedge();

    public static List<ExtractedStatement> Extract(IEnumerable<TextSegment> segments, string? speaker = null)
    {
        var res = new List<ExtractedStatement>();
        foreach (var seg in segments)
        {
            var ts = seg.StartSeconds is double s ? TimeSpan.FromSeconds(s).ToString(@"hh\:mm\:ss") : null;
            foreach (var sentence in Regex.Split(seg.Text.Replace('\n', ' '), @"(?<=[.!?;])\s+"))
            {
                var hedged = Hedge().IsMatch(sentence);
                void Add(string subj, string obj, string rel, string pattern) => res.Add(new(subj.Trim(), obj.Trim(), rel.ToLowerInvariant(), sentence.Trim(), ts, hedged, pattern));
                foreach (Match m in IsMy().Matches(sentence)) if (speaker is not null) Add(speaker, m.Groups[1].Value, m.Groups[2].Value, "X is my KIN");
                foreach (Match m in MyKinName().Matches(sentence)) if (speaker is not null) Add(speaker, m.Groups[2].Value, m.Groups[1].Value, "my KIN X");
                foreach (Match m in IsKinOf().Matches(sentence)) Add(m.Groups[3].Value, m.Groups[1].Value, m.Groups[2].Value, "X is KIN of Y");
                foreach (Match m in ChildOf().Matches(sentence))
                {
                    Add(m.Groups[3].Value, m.Groups[1].Value, "child", "X, son/daughter of Y");
                    if (m.Groups[4].Success) Add(m.Groups[4].Value, m.Groups[1].Value, "child", "X, son/daughter of Y and Z");
                }
                foreach (Match m in Married().Matches(sentence)) Add(m.Groups[1].Value, m.Groups[2].Value, "spouse", "X married Y");
                foreach (Match m in AreKin().Matches(sentence))
                    Add(m.Groups[1].Value, m.Groups[2].Value, m.Groups[3].Value switch { "married" or "spouses" => "spouse", "cousins" => "cousin", _ => "sibling" }, "X and Y are KIN");
            }
        }
        return res.DistinctBy(r => (r.Subject, r.Object, r.Relation, r.Timestamp)).ToList();
    }
}

/// <summary>Client for the local JARVIS AI worker (Python: OCR, document layout, ASR, frame sampling).</summary>
public sealed class VisionWorkerClient(HttpClient http, string baseUrl, string? token)
{
    public string BaseUrl => baseUrl;

    public async Task<JsonNode?> HealthAsync(CancellationToken ct = default)
    {
        try
        {
            using var req = Req(HttpMethod.Get, "/health");
            using var res = await http.SendAsync(req, ct);
            return res.IsSuccessStatusCode ? JsonNode.Parse(await res.Content.ReadAsStringAsync(ct)) : null;
        }
        catch (Exception) { return null; }
    }

    public async Task<JsonNode> AnalyzeAsync(string path, string kind, CancellationToken ct = default)
    {
        using var req = Req(HttpMethod.Post, "/analyze");
        req.Content = JsonContent.Create(new { path, kind });
        using var res = await http.SendAsync(req, ct);
        var body = await res.Content.ReadAsStringAsync(ct);
        if (!res.IsSuccessStatusCode) throw new InvalidOperationException($"AI worker error {(int)res.StatusCode}: {body}");
        return JsonNode.Parse(body)!;
    }

    public async Task<JsonNode> RunSkillAsync(object payload, CancellationToken ct = default)
    {
        using var req = Req(HttpMethod.Post, "/skills/run");
        req.Content = JsonContent.Create(payload);
        using var res = await http.SendAsync(req, ct);
        return JsonNode.Parse(await res.Content.ReadAsStringAsync(ct))!;
    }

    private HttpRequestMessage Req(HttpMethod m, string path)
    {
        var r = new HttpRequestMessage(m, baseUrl.TrimEnd('/') + path);
        if (token is not null) r.Headers.Authorization = new("Bearer", token);
        return r;
    }
}

/// <summary>
/// Multimedia Research Hub + Project ALLSEEING coordination: registers permitted media, sends it to
/// the local AI worker, stores OCR/transcripts with timestamps, and turns explicit statements into
/// evidence-backed research leads (status "proposed" — never auto-verified).
/// </summary>
public sealed class MediaService(GraphStore store, VisionWorkerClient? worker)
{
    public MediaAsset Register(string title, string? path, string? url, string kind, string permission)
    {
        if (!MediaPermissions.Processable.Contains(permission) && permission != MediaPermissions.Unknown) throw new ArgumentException("Unknown permission value.");
        string? sha = null;
        if (path is not null && File.Exists(path)) { using var fs = File.OpenRead(path); sha = Convert.ToHexString(SHA256.HashData(fs)); }
        var id = Database.NewId();
        store.Db.Exec("INSERT INTO media_assets(id,title,path,url,kind,sha256,permission,status,created_at,updated_at) VALUES($i,$t,$p,$u,$k,$s,$pe,$st,$n,$n)",
            new { i = id, t = title, p = path, u = url, k = kind, s = sha, pe = permission, st = permission == MediaPermissions.Unknown ? "awaiting_permission" : "registered", n = Database.Now() });
        store.Log.Record("MEDIA", "media.registered", $"Media registered: \"{title}\" ({kind}, permission: {permission}).", id);
        return Get(id)!;
    }

    public MediaAsset? Get(string id) => store.Db.Query("SELECT * FROM media_assets WHERE id=$i", new { i = id }, Map).FirstOrDefault();
    public List<MediaAsset> All(int limit = 200) => store.Db.Query("SELECT * FROM media_assets ORDER BY created_at DESC LIMIT $l", new { l = limit }, Map);

    private static MediaAsset Map(Microsoft.Data.Sqlite.SqliteDataReader r) => new(r.GetString(0), Database.Str(r, "title")!, Database.Str(r, "path"), Database.Str(r, "url"), Database.Str(r, "kind")!,
        Database.Str(r, "permission")!, Database.Str(r, "status")!, Database.Dbl(r, "progress"), Database.Str(r, "ocr_text"), Database.Str(r, "transcript"), Database.Str(r, "analysis"), Database.Str(r, "error"), Database.Str(r, "created_at")!);

    private void Progress(string id, string status, double p, string? err = null) =>
        store.Db.Exec("UPDATE media_assets SET status=$s, progress=$p, error=$e, updated_at=$n WHERE id=$i", new { s = status, p, e = err, n = Database.Now(), i = id });

    /// <summary>Runs perception on the asset and extracts statements. <paramref name="speaker"/> is an explicitly supplied identity (credits/caption), never a face match.</summary>
    public async Task<(MediaAsset Asset, List<ExtractedStatement> Statements, int LeadsCreated)> AnalyzeAsync(string id, string? speaker = null, CancellationToken ct = default)
    {
        var a = Get(id) ?? throw new KeyNotFoundException("media");
        if (!MediaPermissions.Processable.Contains(a.Permission))
            throw new UnauthorizedAccessException("Processing permission has not been confirmed for this media.");
        if (a.Path is null) throw new InvalidOperationException("Only local files you are authorised to analyse can be processed. Streams are not downloaded.");
        if (worker is null) throw new InvalidOperationException("The JARVIS AI worker is not running. Start it from Settings → AI Worker.");
        Progress(id, "processing", 0.1);
        store.Log.Record("VISION", "analysis.started", $"Analysing \"{a.Title}\".", id);
        try
        {
            var result = await worker.AnalyzeAsync(a.Path, a.Kind, ct);
            var segments = new List<TextSegment>();
            foreach (var s in result["segments"]?.AsArray() ?? [])
                segments.Add(new TextSegment(s!["text"]!.GetValue<string>(), s["start"]?.GetValue<double>(), s["end"]?.GetValue<double>()));
            var ocr = result["ocr_text"]?.GetValue<string>();
            var transcript = result["transcript"]?.GetValue<string>();
            if (segments.Count == 0 && (ocr ?? transcript) is { } txt) segments.Add(new TextSegment(txt));
            store.Db.Exec("UPDATE media_assets SET ocr_text=$o, transcript=$t, analysis=$a WHERE id=$i", new { o = ocr, t = transcript, a = result.ToJsonString(), i = id });
            Progress(id, "extracting", 0.8);
            var (statements, leads) = CreateLeads(segments, speaker, a);
            Progress(id, "complete", 1.0);
            store.Log.Record(a.Kind is "audio" or "video" ? "AUDITION" : "VISION", "analysis.completed",
                $"Analysis of \"{a.Title}\" completed: {statements.Count} explicit statement(s), {leads} research lead(s).", id);
            return (Get(id)!, statements, leads);
        }
        catch (Exception ex)
        {
            Progress(id, "failed", 0, ex.Message);
            store.Log.Record("VISION", "analysis.failed", $"Analysis failed for \"{a.Title}\": {ex.Message}", id);
            throw;
        }
    }

    /// <summary>Statement → evidence + proposed relationship (only when both people resolve unambiguously to existing profiles).</summary>
    public (List<ExtractedStatement>, int) CreateLeads(List<TextSegment> segments, string? speaker, MediaAsset a)
    {
        var statements = StatementExtractor.Extract(segments, speaker);
        var src = store.AddSource(new Source { Title = a.Title, Url = a.Url ?? (a.Path is null ? null : "file:" + Path.GetFileName(a.Path)), Kind = SourceKinds.Media, OriginKey = "media:" + (a.Url ?? a.Id) });
        var leads = 0;
        foreach (var st in statements)
        {
            var subj = Resolve(st.Subject); var obj = Resolve(st.Object);
            string? relId = null;
            if (!st.Speculative && subj is not null && obj is not null && subj != obj)
            {
                var (type, from, to) = st.Relation switch
                {
                    "spouse" or "husband" or "wife" => (RelTypes.Spouse, subj, obj),
                    "child" or "son" or "daughter" => (RelTypes.BiologicalParent, subj, obj),       // subject is the parent
                    "father" or "mother" => (RelTypes.BiologicalParent, obj, subj),                  // object is the parent of subject
                    "stepfather" or "stepmother" => (RelTypes.StepParent, obj, subj),
                    "godfather" or "godmother" => (RelTypes.Godparent, obj, subj),
                    _ => (RelTypes.DocumentedRelative, subj, obj),
                };
                var r = store.AddRelationship(new Relationship
                {
                    FromId = from, ToId = to, Type = type, Category = RelTypes.CategoryOf(type), Status = RelStatus.Proposed, Confidence = 0.4,
                    Detail = $"Stated in media: \"{st.Relation}\"", SourceId = src.Id, CreatedBy = "research:media",
                });
                relId = r.Id; leads++;
            }
            store.AddEvidence(new Evidence(Database.NewId(), src.Id, subj, relId, $"{st.Subject} → {st.Object}: {st.Relation}", st.Quote, st.Timestamp,
                "MEDIA/" + st.Pattern, st.Speculative ? "speculative" : relId is null ? "unresolved_names" : "candidate"));
        }
        return (statements, leads);
    }

    private string? Resolve(string name)
    {
        var hits = store.Search(name, 3).Where(p => Identity.Similarity.JaroWinkler(Identity.IdentityCore.Norm(p.DisplayName), Identity.IdentityCore.Norm(name)) > 0.95).ToList();
        return hits.Count == 1 ? hits[0].Id : null; // ambiguous or unknown names never become edges
    }

    public void Delete(string id)
    {
        store.Db.Exec("DELETE FROM media_assets WHERE id=$i", new { i = id });
        store.Log.Audit("user", "media.deleted", id);
    }
}
