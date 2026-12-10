using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Data;

/// <summary>Repository for people, relationship edges, entities, sources and evidence.</summary>
public sealed partial class GraphStore(Database db, ActivityLog log)
{
    public Database Db => db;
    public ActivityLog Log => log;

    // ---------------------------------------------------------------- persons
    public Person AddPerson(Person p, SqliteConnection? c = null, SqliteTransaction? tx = null)
    {
        p = Normalize(p);
        void Do(SqliteConnection cn, SqliteTransaction t)
        {
            Database.Exec(cn, """
                INSERT INTO persons(id,given_name,surname,display_name,sex,birth_date,birth_place,death_date,death_place,birth_year,death_year,
                  is_living,is_minor,category,layer,visibility,occupation,summary,notes,is_test_fixture,created_at,updated_at)
                VALUES($Id,$GivenName,$Surname,$DisplayName,$Sex,$BirthDate,$BirthPlace,$DeathDate,$DeathPlace,$BirthYear,$DeathYear,
                  $IsLiving,$IsMinor,$Category,$Layer,$Visibility,$Occupation,$Summary,$Notes,$IsTestFixture,$Now,$Now)
                """, Args(p), t);
            foreach (var n in p.AlternateNames.Distinct())
                Database.Exec(cn, "INSERT INTO person_names(person_id,name,kind) VALUES($p,$n,'alternate')", new { p = p.Id, n }, t);
            foreach (var (sys, val) in p.ExternalIds)
                Database.Exec(cn, "INSERT OR IGNORE INTO external_ids(person_id,system,value,verified) VALUES($p,$s,$v,1)", new { p = p.Id, s = sys, v = val }, t);
            IndexFts(cn, t, p);
        }
        if (c is not null && tx is not null) Do(c, tx); else db.Write(Do);
        return p;
    }

    public void UpdatePerson(Person p)
    {
        p = Normalize(p);
        db.Write((c, t) =>
        {
            Database.Exec(c, """
                UPDATE persons SET given_name=$GivenName,surname=$Surname,display_name=$DisplayName,sex=$Sex,birth_date=$BirthDate,birth_place=$BirthPlace,
                  death_date=$DeathDate,death_place=$DeathPlace,birth_year=$BirthYear,death_year=$DeathYear,is_living=$IsLiving,is_minor=$IsMinor,
                  category=$Category,layer=$Layer,visibility=$Visibility,occupation=$Occupation,summary=$Summary,notes=$Notes,updated_at=$Now WHERE id=$Id
                """, Args(p), t);
            IndexFts(c, t, p);
        });
    }

    private static Dictionary<string, object?> Args(Person p) => new()
    {
        ["Id"] = p.Id, ["GivenName"] = p.GivenName, ["Surname"] = p.Surname, ["DisplayName"] = p.DisplayName, ["Sex"] = p.Sex,
        ["BirthDate"] = p.BirthDate, ["BirthPlace"] = p.BirthPlace, ["DeathDate"] = p.DeathDate, ["DeathPlace"] = p.DeathPlace,
        ["BirthYear"] = p.BirthYear, ["DeathYear"] = p.DeathYear, ["IsLiving"] = p.IsLiving ? 1 : 0, ["IsMinor"] = p.IsMinor ? 1 : 0,
        ["Category"] = p.Category, ["Layer"] = p.Layer, ["Visibility"] = p.Visibility, ["Occupation"] = p.Occupation,
        ["Summary"] = p.Summary, ["Notes"] = p.Notes, ["IsTestFixture"] = p.IsTestFixture ? 1 : 0, ["Now"] = Database.Now(),
    };

    internal static void IndexFts(SqliteConnection c, SqliteTransaction t, Person p)
    {
        Database.Exec(c, "DELETE FROM persons_fts WHERE person_id=$id", new { id = p.Id }, t);
        var alts = Database.Query(c, "SELECT name FROM person_names WHERE person_id=$id", new { id = p.Id }, r => r.GetString(0), t);
        Database.Exec(c, "INSERT INTO persons_fts(person_id,names,places,occupation) VALUES($id,$n,$pl,$o)", new
        {
            id = p.Id,
            n = string.Join(" ", new[] { p.DisplayName, p.GivenName, p.Surname }.Concat(alts).Where(s => !string.IsNullOrWhiteSpace(s))),
            pl = string.Join(" ", new[] { p.BirthPlace, p.DeathPlace }.Where(s => !string.IsNullOrWhiteSpace(s))),
            o = p.Occupation ?? ""
        }, t);
    }

    public static Person Normalize(Person p)
    {
        var display = string.IsNullOrWhiteSpace(p.DisplayName) ? $"{p.GivenName} {p.Surname}".Trim() : p.DisplayName.Trim();
        if (display.Length == 0) display = "(unknown name)";
        var by = p.BirthYear ?? DateParsing.Year(p.BirthDate);
        var dy = p.DeathYear ?? DateParsing.Year(p.DeathDate);
        var minor = p.IsMinor || (p.IsLiving && by is int y && DateTime.UtcNow.Year - y < 18);
        return p with { DisplayName = display, BirthYear = by, DeathYear = dy, IsMinor = minor };
    }

    public Person? GetPerson(string id, bool followMerge = true)
    {
        using var c = db.Open();
        return GetPerson(c, id, followMerge);
    }

    public Person? GetPerson(SqliteConnection c, string id, bool followMerge = true, SqliteTransaction? tx = null)
    {
        for (var hops = 0; hops < 16; hops++)
        {
            var p = Database.Query(c, "SELECT * FROM persons WHERE id=$id", new { id }, MapPerson, tx).FirstOrDefault();
            if (p is null) return null;
            if (followMerge && p.MergedInto is not null) { id = p.MergedInto; continue; }
            var names = Database.Query(c, "SELECT name FROM person_names WHERE person_id=$id", new { id }, r => r.GetString(0), tx);
            var ext = Database.Query(c, "SELECT system,value FROM external_ids WHERE person_id=$id", new { id }, r => (r.GetString(0), r.GetString(1)), tx);
            return p with { AlternateNames = names, ExternalIds = ext.GroupBy(e => e.Item1).ToDictionary(g => g.Key, g => g.First().Item2) };
        }
        return null;
    }

    public static Person MapPerson(SqliteDataReader r) => new()
    {
        Id = r.GetString(r.GetOrdinal("id")),
        GivenName = Database.Str(r, "given_name"),
        Surname = Database.Str(r, "surname"),
        DisplayName = Database.Str(r, "display_name") ?? "",
        Sex = Database.Str(r, "sex") ?? "U",
        BirthDate = Database.Str(r, "birth_date"),
        BirthPlace = Database.Str(r, "birth_place"),
        DeathDate = Database.Str(r, "death_date"),
        DeathPlace = Database.Str(r, "death_place"),
        BirthYear = r.IsDBNull(r.GetOrdinal("birth_year")) ? null : (int)Database.Long(r, "birth_year"),
        DeathYear = r.IsDBNull(r.GetOrdinal("death_year")) ? null : (int)Database.Long(r, "death_year"),
        IsLiving = Database.Long(r, "is_living") == 1,
        IsMinor = Database.Long(r, "is_minor") == 1,
        Category = Database.Str(r, "category") ?? PersonCategory.Private,
        Layer = Database.Str(r, "layer") ?? EvidenceLayer.Documented,
        Visibility = Database.Str(r, "visibility") ?? Visibilities.Private,
        Occupation = Database.Str(r, "occupation"),
        Summary = Database.Str(r, "summary"),
        Notes = Database.Str(r, "notes"),
        IsTestFixture = Database.Long(r, "is_test_fixture") == 1,
        MergedInto = Database.Str(r, "merged_into"),
    };

    public string? FindByExternalId(string system, string value) =>
        db.Scalar<string>("SELECT e.person_id FROM external_ids e JOIN persons p ON p.id=e.person_id WHERE e.system=$s AND e.value=$v ORDER BY p.merged_into IS NOT NULL LIMIT 1", new { s = system, v = value }) is { } id
            ? GetPerson(id)?.Id : null;

    public string? FindByExternalId(SqliteConnection c, SqliteTransaction t, string system, string value)
    {
        var id = Database.Scalar<string>(c, "SELECT person_id FROM external_ids WHERE system=$s AND value=$v LIMIT 1", new { s = system, v = value }, t);
        return id is null ? null : GetPerson(c, id, true, t)?.Id;
    }

    public void AddExternalId(string personId, string system, string value, bool verified = true) =>
        db.Exec("INSERT OR IGNORE INTO external_ids(person_id,system,value,verified) VALUES($p,$s,$v,$x)", new { p = personId, s = system, v = value, x = verified ? 1 : 0 });

    public List<Person> Search(string query, int limit = 25, bool includeFixtures = true)
    {
        var terms = WordRx().Matches(query ?? "").Select(m => m.Value.Replace("\"", "")).Where(s => s.Length > 0).ToList();
        if (terms.Count == 0)
            return db.Query($"SELECT * FROM persons WHERE merged_into IS NULL {(includeFixtures ? "" : "AND is_test_fixture=0")} ORDER BY display_name LIMIT $l", new { l = limit }, MapPerson);
        var match = string.Join(" AND ", terms.Select(t => $"\"{t}\"*"));
        return db.Query($"""
            SELECT p.* FROM persons_fts f JOIN persons p ON p.id=f.person_id
            WHERE persons_fts MATCH $m AND p.merged_into IS NULL {(includeFixtures ? "" : "AND p.is_test_fixture=0")}
            ORDER BY bm25(persons_fts) LIMIT $l
            """, new { m = match, l = limit }, MapPerson);
    }

    [GeneratedRegex(@"[\p{L}\p{N}']+")]
    private static partial Regex WordRx();

    public List<Person> AllPeople(int limit = 100000) =>
        db.Query("SELECT * FROM persons WHERE merged_into IS NULL ORDER BY display_name LIMIT $l", new { l = limit }, MapPerson);

    // ---------------------------------------------------------------- relationships
    public Relationship AddRelationship(Relationship r, SqliteConnection? c = null, SqliteTransaction? tx = null)
    {
        if (r.FromId == r.ToId) throw new ArgumentException("A person cannot be related to themselves.");
        if (string.IsNullOrEmpty(r.Category)) r = r with { Category = RelTypes.CategoryOf(r.Type) };
        Relationship? result = null;
        void Do(SqliteConnection cn, SqliteTransaction t)
        {
            // Undirected types are stored once; avoid duplicates for both directions and for identical directed edges.
            var directed = RelTypes.Catalog.TryGetValue(r.Type, out var meta) ? meta.Directed : false;
            var existing = Database.Scalar<string>(cn, directed
                ? "SELECT id FROM relationships WHERE from_id=$f AND to_id=$t AND type=$ty AND status<>'rejected'"
                : "SELECT id FROM relationships WHERE ((from_id=$f AND to_id=$t) OR (from_id=$t AND to_id=$f)) AND type=$ty AND status<>'rejected'",
                new { f = r.FromId, t = r.ToId, ty = r.Type }, t);
            if (existing is not null)
            {
                if (r.SourceId is not null)
                    Database.Exec(cn, "INSERT OR IGNORE INTO relationship_sources(relationship_id,source_id) VALUES($r,$s)", new { r = existing, s = r.SourceId }, t);
                result = r with { Id = existing };
                return;
            }
            Database.Exec(cn, """
                INSERT INTO relationships(id,from_id,to_id,type,category,status,layer,confidence,detail,start_date,end_date,source_id,created_by,created_at,updated_at)
                VALUES($Id,$FromId,$ToId,$Type,$Category,$Status,$Layer,$Confidence,$Detail,$StartDate,$EndDate,$SourceId,$CreatedBy,$n,$n)
                """, new Dictionary<string, object?>
            {
                ["Id"] = r.Id, ["FromId"] = r.FromId, ["ToId"] = r.ToId, ["Type"] = r.Type, ["Category"] = r.Category, ["Status"] = r.Status,
                ["Layer"] = r.Layer, ["Confidence"] = r.Confidence, ["Detail"] = r.Detail, ["StartDate"] = r.StartDate, ["EndDate"] = r.EndDate,
                ["SourceId"] = r.SourceId, ["CreatedBy"] = r.CreatedBy, ["n"] = Database.Now()
            }, t);
            if (r.SourceId is not null)
                Database.Exec(cn, "INSERT OR IGNORE INTO relationship_sources(relationship_id,source_id) VALUES($r,$s)", new { r = r.Id, s = r.SourceId }, t);
            result = r;
        }
        if (c is not null && tx is not null) Do(c, tx); else db.Write(Do);
        return result!;
    }

    public bool IsNew(Relationship requested, Relationship stored) => requested.Id == stored.Id;

    public void SetRelationshipStatus(string id, string status, string actor)
    {
        db.Exec("UPDATE relationships SET status=$s, updated_at=$n WHERE id=$id", new { s = status, n = Database.Now(), id });
        log.Audit(actor, "relationship.status", id, status);
    }

    public static Relationship MapRel(SqliteDataReader r) => new()
    {
        Id = r.GetString(r.GetOrdinal("id")),
        FromId = r.GetString(r.GetOrdinal("from_id")),
        ToId = r.GetString(r.GetOrdinal("to_id")),
        Type = r.GetString(r.GetOrdinal("type")),
        Category = r.GetString(r.GetOrdinal("category")),
        Status = r.GetString(r.GetOrdinal("status")),
        Layer = r.GetString(r.GetOrdinal("layer")),
        Confidence = Database.Dbl(r, "confidence"),
        Detail = Database.Str(r, "detail"),
        StartDate = Database.Str(r, "start_date"),
        EndDate = Database.Str(r, "end_date"),
        SourceId = Database.Str(r, "source_id"),
        CreatedBy = Database.Str(r, "created_by") ?? "user",
    };

    public List<Relationship> RelationshipsOf(string personId) =>
        db.Query("SELECT * FROM relationships WHERE (from_id=$p OR to_id=$p) AND status<>'rejected'", new { p = personId }, MapRel);

    public Relationship? GetRelationship(string id) => db.Query("SELECT * FROM relationships WHERE id=$id", new { id }, MapRel).FirstOrDefault();

    public List<Relationship> RelationshipsByStatus(string status, int limit = 200) =>
        db.Query("SELECT * FROM relationships WHERE status=$s ORDER BY created_at DESC LIMIT $l", new { s = status, l = limit }, MapRel);

    // ---------------------------------------------------------------- sources & evidence
    public Source AddSource(Source s, SqliteConnection? c = null, SqliteTransaction? tx = null)
    {
        Source result = s;
        void Do(SqliteConnection cn, SqliteTransaction t)
        {
            if (s.Url is not null)
            {
                var existing = Database.Scalar<string>(cn, "SELECT id FROM sources WHERE url=$u AND title=$ti LIMIT 1", new { u = s.Url, ti = s.Title }, t);
                if (existing is not null) { result = s with { Id = existing }; return; }
            }
            Database.Exec(cn, "INSERT INTO sources(id,title,url,kind,citation,origin_key,access_policy,retrieved_at) VALUES($i,$ti,$u,$k,$c,$o,$a,$n)",
                new { i = s.Id, ti = s.Title, u = s.Url, k = s.Kind, c = s.Citation, o = s.OriginKey ?? s.Url ?? s.Id, a = s.AccessPolicy, n = Database.Now() }, t);
        }
        if (c is not null && tx is not null) Do(c, tx); else db.Write(Do);
        return result;
    }

    public List<Source> SourcesForRelationship(string relId) => db.Query("""
        SELECT s.* FROM sources s JOIN relationship_sources rs ON rs.source_id=s.id WHERE rs.relationship_id=$r
        """, new { r = relId }, MapSource);

    public static Source MapSource(SqliteDataReader r) => new()
    {
        Id = r.GetString(r.GetOrdinal("id")), Title = r.GetString(r.GetOrdinal("title")), Url = Database.Str(r, "url"),
        Kind = r.GetString(r.GetOrdinal("kind")), Citation = Database.Str(r, "citation"), OriginKey = Database.Str(r, "origin_key"), AccessPolicy = Database.Str(r, "access_policy")
    };

    /// <summary>Counts independent confirmations: sources that share an origin key count once.</summary>
    public int IndependentSourceCount(string relId) =>
        (int)(db.Scalar<long?>("SELECT COUNT(DISTINCT COALESCE(s.origin_key,s.id)) FROM sources s JOIN relationship_sources rs ON rs.source_id=s.id WHERE rs.relationship_id=$r", new { r = relId }) ?? 0);

    public Evidence AddEvidence(Evidence e)
    {
        db.Exec("INSERT INTO evidence(id,source_id,person_id,relationship_id,claim,quote,timestamp_ref,extracted_by,status,created_at) VALUES($Id,$SourceId,$PersonId,$RelationshipId,$Claim,$Quote,$TimestampRef,$ExtractedBy,$Status,$n)",
            new Dictionary<string, object?> { ["Id"] = e.Id, ["SourceId"] = e.SourceId, ["PersonId"] = e.PersonId, ["RelationshipId"] = e.RelationshipId, ["Claim"] = e.Claim, ["Quote"] = e.Quote, ["TimestampRef"] = e.TimestampRef, ["ExtractedBy"] = e.ExtractedBy, ["Status"] = e.Status, ["n"] = Database.Now() });
        return e;
    }

    public List<Evidence> EvidenceFor(string? personId = null, string? relId = null) => db.Query(
        "SELECT * FROM evidence WHERE ($p IS NULL OR person_id=$p) AND ($r IS NULL OR relationship_id=$r) ORDER BY created_at DESC LIMIT 500",
        new { p = personId, r = relId },
        r => new Evidence(r.GetString(0), Database.Str(r, "source_id"), Database.Str(r, "person_id"), Database.Str(r, "relationship_id"), Database.Str(r, "claim")!, Database.Str(r, "quote"), Database.Str(r, "timestamp_ref"), Database.Str(r, "extracted_by")!, Database.Str(r, "status")!));

    // ---------------------------------------------------------------- entities (productions, organisations, schools, events)
    public GraphEntity UpsertEntity(string kind, string name, int? year, string? externalKey, SqliteConnection? c = null, SqliteTransaction? tx = null)
    {
        GraphEntity? res = null;
        void Do(SqliteConnection cn, SqliteTransaction t)
        {
            if (externalKey is not null && Database.Scalar<string>(cn, "SELECT id FROM entities WHERE external_key=$k", new { k = externalKey }, t) is { } id)
            { res = new GraphEntity(id, kind, name, year, externalKey); return; }
            var nid = Database.NewId();
            Database.Exec(cn, "INSERT INTO entities(id,kind,name,year,external_key,created_at) VALUES($i,$k,$n,$y,$e,$t)", new { i = nid, k = kind, n = name, y = year, e = externalKey, t = Database.Now() }, t);
            res = new GraphEntity(nid, kind, name, year, externalKey);
        }
        if (c is not null && tx is not null) Do(c, tx); else db.Write(Do);
        return res!;
    }

    public bool AddParticipation(string personId, string entityId, string role, string status, string? sourceId, SqliteConnection? c = null, SqliteTransaction? tx = null)
    {
        int n = 0;
        void Do(SqliteConnection cn, SqliteTransaction t) => n = Database.Exec(cn,
            "INSERT OR IGNORE INTO participations(id,person_id,entity_id,role,status,source_id,created_at) VALUES($i,$p,$e,$r,$s,$src,$t)",
            new { i = Database.NewId(), p = personId, e = entityId, r = role, s = status, src = sourceId, t = Database.Now() }, t);
        if (c is not null && tx is not null) Do(c, tx); else db.Write(Do);
        return n > 0;
    }

    public List<(GraphEntity Entity, string Role)> ParticipationsOf(string personId) => db.Query("""
        SELECT e.id,e.kind,e.name,e.year,e.external_key,p.role FROM participations p JOIN entities e ON e.id=p.entity_id WHERE p.person_id=$p
        """, new { p = personId }, r => (new GraphEntity(r.GetString(0), r.GetString(1), r.GetString(2), r.IsDBNull(3) ? null : r.GetInt32(3), Database.Str(r, "external_key")), r.GetString(5)));

    // ---------------------------------------------------------------- stats
    public Dictionary<string, long> Stats()
    {
        using var c = db.Open();
        long S(string sql) => Database.Scalar<long?>(c, sql) ?? 0;
        return new()
        {
            ["individuals"] = S("SELECT COUNT(*) FROM persons WHERE merged_into IS NULL"),
            ["test_fixtures"] = S("SELECT COUNT(*) FROM persons WHERE merged_into IS NULL AND is_test_fixture=1"),
            ["family_connections"] = S("SELECT COUNT(*) FROM relationships WHERE category IN ('biological','legal') AND status<>'rejected'"),
            ["professional_connections"] = S("SELECT COUNT(*) FROM relationships WHERE category='professional' AND status<>'rejected'") + S("SELECT COUNT(*) FROM participations"),
            ["social_connections"] = S("SELECT COUNT(*) FROM relationships WHERE category='social' AND status<>'rejected'"),
            ["historical_connections"] = S("SELECT COUNT(*) FROM relationships WHERE category='historical' AND status<>'rejected'"),
            ["verified_relationships"] = S("SELECT COUNT(*) FROM relationships WHERE status='verified'"),
            ["unverified_relationships"] = S("SELECT COUNT(*) FROM relationships WHERE status IN ('unverified','proposed','disputed')"),
            ["proposed_findings"] = S("SELECT COUNT(*) FROM relationships WHERE status='proposed'"),
            ["duplicate_candidates"] = S("SELECT COUNT(*) FROM identity_candidates WHERE status='open'"),
            ["sources"] = S("SELECT COUNT(*) FROM sources"),
            ["entities"] = S("SELECT COUNT(*) FROM entities"),
            ["pending_tasks"] = S("SELECT COUNT(*) FROM research_tasks WHERE status IN ('pending','retry')"),
            ["running_tasks"] = S("SELECT COUNT(*) FROM research_tasks WHERE status='running'"),
            ["completed_assignments"] = S("SELECT COUNT(*) FROM research_runs WHERE status='completed'"),
            ["active_assignments"] = S("SELECT COUNT(*) FROM research_runs WHERE status='active'"),
            ["skills_installed"] = S("SELECT COUNT(*) FROM skills WHERE install_status='installed'"),
            ["media_assets"] = S("SELECT COUNT(*) FROM media_assets"),
        };
    }

    public string? GetSetting(string key) => db.Scalar<string>("SELECT value FROM settings WHERE key=$k", new { k = key });
    public void SetSetting(string key, string value) => db.Exec("INSERT INTO settings(key,value) VALUES($k,$v) ON CONFLICT(key) DO UPDATE SET value=excluded.value", new { k = key, v = value });

    public static string Json(object o) => JsonSerializer.Serialize(o, JsonOpts);
    public static readonly JsonSerializerOptions JsonOpts = new(JsonSerializerDefaults.Web);
}
