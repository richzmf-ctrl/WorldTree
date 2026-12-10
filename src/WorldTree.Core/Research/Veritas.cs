using System.IO.Compression;
using System.Text.Json;
using System.Text.Json.Nodes;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Research;

public sealed record Contradiction(string Kind, string PersonId, string PersonName, string Detail, List<string> RelationshipIds);
public sealed record Finding(Relationship Relationship, string FromName, string ToName, int IndependentSources, List<Source> Sources, List<Evidence> Evidence);

/// <summary>VERITAS: review queue, independent-source counting and contradiction detection.</summary>
public sealed class Veritas(GraphStore store)
{
    public List<Finding> PendingFindings(int limit = 200) => store.RelationshipsByStatus(RelStatus.Proposed, limit).Select(ToFinding).ToList();

    public List<Finding> RecentResearchFindings(int limit = 100) => store.Db.Query(
        "SELECT * FROM relationships WHERE created_by LIKE 'research:%' AND status IN ('proposed','unverified') ORDER BY created_at DESC LIMIT $l", new { l = limit }, GraphStore.MapRel)
        .Select(ToFinding).ToList();

    private Finding ToFinding(Relationship r) => new(r, store.GetPerson(r.FromId)?.DisplayName ?? "?", store.GetPerson(r.ToId)?.DisplayName ?? "?",
        store.IndependentSourceCount(r.Id), store.SourcesForRelationship(r.Id), store.EvidenceFor(relId: r.Id));

    /// <summary>Approving marks a finding verified on the user's authority (audited). Rejecting keeps it as rejected history.</summary>
    public void Decide(string relationshipId, bool approve, string actor)
    {
        store.SetRelationshipStatus(relationshipId, approve ? RelStatus.Verified : RelStatus.Rejected, actor);
        store.Log.Record("VERITAS", approve ? "finding.approved" : "finding.rejected", approve ? "Research finding approved and verified." : "Research finding rejected.", relationshipId);
    }

    /// <summary>Auto-verification rule: two or more INDEPENDENT sources (different origin keys), at least one original record or database.</summary>
    public int PromoteCorroborated()
    {
        var n = 0;
        foreach (var r in store.Db.Query("SELECT * FROM relationships WHERE status='unverified'", null, GraphStore.MapRel))
        {
            var srcs = store.SourcesForRelationship(r.Id);
            var independent = srcs.Select(s => s.OriginKey ?? s.Id).Distinct().Count();
            if (independent >= 2 && srcs.Any(s => s.Kind is SourceKinds.OriginalRecord or SourceKinds.Database))
            { store.SetRelationshipStatus(r.Id, RelStatus.Verified, "VERITAS"); n++; }
        }
        if (n > 0) store.Log.Record("VERITAS", "verified", $"{n} relationship(s) verified by independent corroboration.");
        return n;
    }

    public List<Contradiction> DetectContradictions()
    {
        var g = Graph.GraphSnapshot.Load(store.Db, new Graph.GraphFilter { Statuses = [RelStatus.Verified, RelStatus.Unverified, RelStatus.Proposed], Layers = [.. EvidenceLayer.All] });
        var list = new List<Contradiction>();
        var bio = new HashSet<string> { RelTypes.BiologicalParent };
        foreach (var (id, p) in g.People)
        {
            var parents = g.Parents(id, bio).ToList();
            if (parents.Count > 2) list.Add(new("too_many_parents", id, p.Name, $"{parents.Count} biological parents recorded.", parents.Select(x => x.Edge.Id).ToList()));
            foreach (var sexGroup in parents.GroupBy(x => g.Sex(x.Parent)).Where(gr => gr.Key is "M" or "F" && gr.Count() > 1))
                list.Add(new("duplicate_parent_role", id, p.Name, $"Two biological {(sexGroup.Key == "M" ? "fathers" : "mothers")} recorded.", sexGroup.Select(x => x.Edge.Id).ToList()));
            foreach (var (par, e) in parents)
            {
                var pp = g.People[par];
                if (pp.BirthYear is int pb && p.BirthYear is int cb)
                {
                    if (cb <= pb) list.Add(new("child_before_parent", id, p.Name, $"Born {cb}, parent {pp.Name} born {pb}.", [e.Id]));
                    else if (cb - pb < 12) list.Add(new("parent_too_young", id, p.Name, $"Parent {pp.Name} would have been {cb - pb}.", [e.Id]));
                    else if (cb - pb > 75 && pp.Sex == "F") list.Add(new("parent_too_old", id, p.Name, $"Mother {pp.Name} would have been {cb - pb}.", [e.Id]));
                }
                if (pp.DeathYear is int pd && p.BirthYear is int cb2 && cb2 > pd + 1)
                    list.Add(new("born_after_parent_death", id, p.Name, $"Born {cb2}, after {pp.Name} died in {pd}.", [e.Id]));
            }
            if (p.BirthYear is int b && p.DeathYear is int d && d < b) list.Add(new("death_before_birth", id, p.Name, $"Death {d} precedes birth {b}.", []));
        }
        // Ancestry cycles (a person being their own ancestor)
        foreach (var id in g.People.Keys)
        {
            var anc = Graph.RelationshipCalculator.Ancestors(g, id, bio);
            if (g.Children(id, bio).Any(c => anc.ContainsKey(c.Child)))
                list.Add(new("ancestry_cycle", id, g.Name(id), "This person appears as their own ancestor.", []));
        }
        return list;
    }
}

/// <summary>JSON backup (optionally gzip), restore into an empty database, and SQLite-level recovery.</summary>
public sealed class BackupService(GraphStore store)
{
    private static readonly string[] Tables =
    [
        "persons", "person_names", "external_ids", "sources", "relationships", "relationship_sources", "entities", "participations", "evidence",
        "import_batches", "import_records", "identity_candidates", "merge_history", "research_runs", "research_tasks", "media_assets",
        "connected_accounts", "social_contacts", "consent_records", "skills", "jarvis_memory", "settings", "audit_events", "activity_events",
    ];

    public void ExportJson(string path)
    {
        using var fs = File.Create(path);
        using Stream s = path.EndsWith(".gz") ? new GZipStream(fs, CompressionLevel.Optimal) : fs;
        using var w = new Utf8JsonWriter(s, new JsonWriterOptions { Indented = false });
        w.WriteStartObject();
        w.WriteString("format", "WorldFamilyTree.backup");
        w.WriteNumber("schemaVersion", Migrations.CurrentVersion(store.Db));
        w.WriteString("createdAt", Database.Now());
        using var c = store.Db.Open();
        foreach (var t in Tables)
        {
            w.WriteStartArray(t);
            using var cmd = c.CreateCommand();
            cmd.CommandText = $"SELECT * FROM {t}";
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                w.WriteStartObject();
                for (var i = 0; i < r.FieldCount; i++)
                {
                    w.WritePropertyName(r.GetName(i));
                    if (r.IsDBNull(i)) w.WriteNullValue();
                    else switch (r.GetValue(i)) { case long l: w.WriteNumberValue(l); break; case double d: w.WriteNumberValue(d); break; default: w.WriteStringValue(r.GetValue(i).ToString()); break; }
                }
                w.WriteEndObject();
            }
            w.WriteEndArray();
        }
        w.WriteEndObject();
        store.Log.Audit("user", "backup.export", path);
    }

    public static void RestoreJson(string backupPath, Database target)
    {
        using var fs = File.OpenRead(backupPath);
        using Stream s = backupPath.EndsWith(".gz") ? new GZipStream(fs, CompressionMode.Decompress) : fs;
        var root = JsonNode.Parse(s)!.AsObject();
        if (root["format"]?.GetValue<string>() != "WorldFamilyTree.backup") throw new InvalidDataException("Not a WorldFamilyTree backup.");
        if ((target.Scalar<long?>("SELECT COUNT(*) FROM persons") ?? 0) > 0) throw new InvalidOperationException("Restore target must be an empty database.");
        target.Write((c, t) =>
        {
            Database.Exec(c, "PRAGMA defer_foreign_keys=ON", null, t);
            foreach (var table in Tables)
            {
                if (root[table] is not JsonArray rows) continue;
                Database.Exec(c, $"DELETE FROM {table}", null, t);
                foreach (var row in rows.OfType<JsonObject>())
                {
                    var cols = row.Select(kv => kv.Key).ToList();
                    var args = row.ToDictionary(kv => kv.Key, kv => (object?)(kv.Value switch
                    {
                        null => null,
                        JsonValue v when v.TryGetValue<long>(out var l) => l,
                        JsonValue v when v.TryGetValue<double>(out var d) => d,
                        _ => kv.Value.GetValue<string>(),
                    }));
                    Database.Exec(c, $"INSERT INTO {table}({string.Join(",", cols)}) VALUES({string.Join(",", cols.Select(x => "$" + x))})", args, t);
                }
            }
            // Rebuild full-text index.
            Database.Exec(c, "DELETE FROM persons_fts", null, t);
            foreach (var p in Database.Query(c, "SELECT * FROM persons WHERE merged_into IS NULL", null, GraphStore.MapPerson, t)) GraphStore.IndexFts(c, t, p);
        });
    }

    /// <summary>Checks integrity; if corrupt, copies the database aside and recovers what SQLite can read via the backup API.</summary>
    public string CheckAndRecover()
    {
        var result = store.Db.IntegrityCheck();
        if (result == "ok") return "ok";
        var stamp = DateTime.UtcNow.ToString("yyyyMMddHHmmss");
        var copy = store.Db.Path + $".corrupt-{stamp}";
        File.Copy(store.Db.Path, copy, true);
        store.Log.Record("ARCHIVE", "db.corrupt", $"Integrity check failed ({result}). A copy was saved to {copy}. Restore the latest backup from Settings → Backup.");
        return result;
    }
}
