using System.Globalization;
using System.Text;
using System.Text.Json;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Identity;

public static class MatchClass
{
    public const string ExactVerified = "exact_verified_identifier";
    public const string Strong = "strong_duplicate_candidate";
    public const string Possible = "possible_duplicate_candidate";
    public const string Insufficient = "insufficient_evidence";
    public const string Conflicting = "conflicting_identity";
    public const string Distinct = "confirmed_distinct";
}

public sealed record IdentityComparison(string AId, string BId, double Score, string Classification, List<string> Reasons);
public sealed record IdentityCandidate(string Id, string AId, string BId, string AName, string BName, double Score, string Classification, List<string> Reasons, string Status);

/// <summary>
/// WORLDTREE IDENTITY CORE. Scores whether two profiles describe the same human being using
/// names, alternate names, dates, places, parents, spouses, children, occupations and external
/// identifiers, and checks chronological consistency. Name similarity alone can never produce a
/// strong candidate. Merges are snapshot-based and fully reversible.
/// </summary>
public sealed class IdentityCore(GraphStore store)
{
    public IdentityComparison Compare(Person a, Person b)
    {
        var reasons = new List<string>();
        // 1. Shared verified external identifier → exact (unless contradicted by another id in the same system).
        foreach (var (sys, val) in a.ExternalIds)
        {
            if (sys.StartsWith("gedcom-xref")) continue;
            if (b.ExternalIds.TryGetValue(sys, out var bv))
            {
                if (bv == val) { reasons.Add($"Same verified identifier {sys}={val}"); return new(a.Id, b.Id, 1.0, MatchClass.ExactVerified, reasons); }
                if (sys is "wikidata" or "familysearch" or "wikitree") { reasons.Add($"Different {sys} identifiers ({val} vs {bv})"); return new(a.Id, b.Id, 0, MatchClass.Conflicting, reasons); }
            }
        }

        double score = 0; double evidence = 0;
        var nameSim = NameSimilarity(a, b);
        score += nameSim * 0.30; reasons.Add($"Name similarity {nameSim:0.00}");

        // Chronology
        bool conflict = false;
        if (a.BirthYear is int ab && b.BirthYear is int bb)
        {
            var d = Math.Abs(ab - bb);
            if (d == 0) { score += 0.20; evidence++; reasons.Add("Same birth year"); }
            else if (d <= 2) { score += 0.12; evidence++; reasons.Add($"Birth years within {d}"); }
            else if (d > 10) { conflict = true; reasons.Add($"Birth years differ by {d}"); }
        }
        if (a.DeathYear is int ad && b.DeathYear is int bd)
        {
            var d = Math.Abs(ad - bd);
            if (d == 0) { score += 0.12; evidence++; reasons.Add("Same death year"); }
            else if (d > 5) { conflict = true; reasons.Add($"Death years differ by {d}"); }
        }
        if (a.Sex is "M" or "F" && b.Sex is "M" or "F" && a.Sex != b.Sex) { conflict = true; reasons.Add("Recorded sex differs"); }
        if (Place(a.BirthPlace) is { } pa && Place(b.BirthPlace) is { } pb && (pa.Contains(pb) || pb.Contains(pa))) { score += 0.08; evidence++; reasons.Add("Compatible birth place"); }
        if (a.Occupation is not null && b.Occupation is not null && Norm(a.Occupation) == Norm(b.Occupation)) { score += 0.04; reasons.Add("Same occupation"); }

        // Family context
        var (pa1, sa1, ca1) = Family(a.Id); var (pb1, sb1, cb1) = Family(b.Id);
        var famOverlap = Overlap(pa1, pb1) + Overlap(sa1, sb1) + Overlap(ca1, cb1);
        if (famOverlap > 0) { score += Math.Min(0.3, famOverlap * 0.1); evidence += famOverlap; reasons.Add($"{famOverlap} matching relative name(s) (parents/spouses/children)"); }

        string cls;
        if (conflict) cls = nameSim > 0.85 ? MatchClass.Conflicting : MatchClass.Insufficient;
        else if (nameSim < 0.75) cls = MatchClass.Insufficient;
        else if (score >= 0.70 && evidence >= 2) cls = MatchClass.Strong;
        else if (score >= 0.45 && evidence >= 1) cls = MatchClass.Possible;
        else { cls = MatchClass.Insufficient; reasons.Add("Name match alone is not evidence of identity"); }
        return new(a.Id, b.Id, Math.Round(Math.Min(score, 0.99), 3), cls, reasons);
    }

    private (List<string> Parents, List<string> Spouses, List<string> Children) Family(string id)
    {
        var rels = store.RelationshipsOf(id);
        string N(string pid) => Norm(store.GetPerson(pid)?.DisplayName ?? "");
        return (
            rels.Where(r => r.ToId == id && RelTypes.IsParentType(r.Type)).Select(r => N(r.FromId)).ToList(),
            rels.Where(r => r.Type is RelTypes.Spouse or RelTypes.FormerSpouse).Select(r => N(r.FromId == id ? r.ToId : r.FromId)).ToList(),
            rels.Where(r => r.FromId == id && RelTypes.IsParentType(r.Type)).Select(r => N(r.ToId)).ToList());
    }

    private static int Overlap(List<string> a, List<string> b) => a.Count(x => x.Length > 0 && b.Any(y => Similarity.JaroWinkler(x, y) > 0.92));

    public static double NameSimilarity(Person a, Person b)
    {
        var an = new[] { a.DisplayName }.Concat(a.AlternateNames).Select(Norm).ToList();
        var bn = new[] { b.DisplayName }.Concat(b.AlternateNames).Select(Norm).ToList();
        var best = an.SelectMany(x => bn.Select(y => Similarity.JaroWinkler(x, y))).DefaultIfEmpty(0).Max();
        if (a.Surname is not null && b.Surname is not null && Similarity.Soundex(a.Surname) == Similarity.Soundex(b.Surname) && a.GivenName is not null && b.GivenName is not null)
            best = Math.Max(best, 0.5 + 0.5 * Similarity.JaroWinkler(Norm(a.GivenName), Norm(b.GivenName)) * 0.9);
        return best;
    }

    public static string Norm(string s)
    {
        var d = s.Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder();
        foreach (var ch in d)
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark && (char.IsLetterOrDigit(ch) || ch == ' ')) sb.Append(char.ToLowerInvariant(ch));
        return string.Join(' ', sb.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries));
    }

    private static string? Place(string? p) => string.IsNullOrWhiteSpace(p) ? null : Norm(p);

    /// <summary>Blocking + scoring scan for duplicate candidates. Blocking key: Soundex(surname)+first initial, or normalized display name.</summary>
    public int ScanForDuplicates(IEnumerable<string>? onlyIds = null)
    {
        var people = store.AllPeople();
        var focus = onlyIds?.ToHashSet();
        var blocks = people.GroupBy(p => (p.Surname is { Length: > 0 } s ? Similarity.Soundex(s) : "?") + ":" + (Norm(p.GivenName ?? p.DisplayName).FirstOrDefault()));
        var found = 0;
        foreach (var block in blocks)
        {
            var list = block.ToList();
            if (list.Count < 2 || list.Count > 2000) continue;
            for (var i = 0; i < list.Count; i++)
                for (var j = i + 1; j < list.Count; j++)
                {
                    var (a, b) = (list[i], list[j]);
                    if (focus is not null && !focus.Contains(a.Id) && !focus.Contains(b.Id)) continue;
                    var cmp = Compare(store.GetPerson(a.Id)!, store.GetPerson(b.Id)!);
                    if (cmp.Classification is MatchClass.Insufficient) continue;
                    var (x, y) = string.CompareOrdinal(a.Id, b.Id) < 0 ? (a.Id, b.Id) : (b.Id, a.Id);
                    var n = store.Db.Exec("""
                        INSERT INTO identity_candidates(id,a_id,b_id,score,classification,reasons,status,created_at) VALUES($i,$a,$b,$s,$c,$r,'open',$n)
                        ON CONFLICT(a_id,b_id) DO UPDATE SET score=excluded.score, classification=excluded.classification, reasons=excluded.reasons WHERE identity_candidates.status='open'
                        """, new { i = Database.NewId(), a = x, b = y, s = cmp.Score, c = cmp.Classification, r = JsonSerializer.Serialize(cmp.Reasons), n = Database.Now() });
                    found += n;
                }
        }
        if (found > 0) store.Log.Record("IDENTITY", "duplicates.scan", $"Potential duplicate scan found {found} candidate pair(s).");
        return found;
    }

    public List<IdentityCandidate> Candidates(string status = "open", int limit = 200) => store.Db.Query("""
        SELECT c.*, a.display_name AS an, b.display_name AS bn FROM identity_candidates c
        JOIN persons a ON a.id=c.a_id JOIN persons b ON b.id=c.b_id WHERE c.status=$s ORDER BY c.score DESC LIMIT $l
        """, new { s = status, l = limit },
        r => new IdentityCandidate(r.GetString(0), Database.Str(r, "a_id")!, Database.Str(r, "b_id")!, Database.Str(r, "an")!, Database.Str(r, "bn")!, Database.Dbl(r, "score"),
            Database.Str(r, "classification")!, JsonSerializer.Deserialize<List<string>>(Database.Str(r, "reasons")!)!, Database.Str(r, "status")!));

    public void MarkDistinct(string candidateId, string actor)
    {
        store.Db.Exec("UPDATE identity_candidates SET status='distinct', classification=$c, decided_at=$n WHERE id=$i", new { c = MatchClass.Distinct, n = Database.Now(), i = candidateId });
        store.Log.Audit(actor, "identity.distinct", candidateId);
    }

    /// <summary>
    /// Merges <paramref name="mergedId"/> into <paramref name="survivorId"/>. All edges, participations, evidence and identifiers are
    /// re-pointed; the merged profile is retained (merged_into) and a full JSON snapshot is stored so the merge can be reversed.
    /// </summary>
    public string Merge(string survivorId, string mergedId, string actor, string? candidateId = null)
    {
        if (survivorId == mergedId) throw new ArgumentException("Cannot merge a profile into itself.");
        var mergeId = Database.NewId();
        store.Db.Write((c, t) =>
        {
            var survivor = store.GetPerson(c, survivorId, false, t) ?? throw new KeyNotFoundException("survivor");
            var merged = store.GetPerson(c, mergedId, false, t) ?? throw new KeyNotFoundException("merged");
            if (survivor.MergedInto is not null || merged.MergedInto is not null) throw new InvalidOperationException("One of the profiles is already merged.");
            var relsFrom = Database.Query(c, "SELECT id FROM relationships WHERE from_id=$m", new { m = mergedId }, r => r.GetString(0), t);
            var relsTo = Database.Query(c, "SELECT id FROM relationships WHERE to_id=$m", new { m = mergedId }, r => r.GetString(0), t);
            var parts = Database.Query(c, "SELECT id FROM participations WHERE person_id=$m", new { m = mergedId }, r => r.GetString(0), t);
            var ev = Database.Query(c, "SELECT id FROM evidence WHERE person_id=$m", new { m = mergedId }, r => r.GetString(0), t);
            var ext = Database.Query(c, "SELECT system,value,verified FROM external_ids WHERE person_id=$m", new { m = mergedId }, r => new[] { r.GetString(0), r.GetString(1), r.GetInt32(2).ToString() }, t);
            var names = Database.Query(c, "SELECT name,kind FROM person_names WHERE person_id=$m", new { m = mergedId }, r => new[] { r.GetString(0), r.GetString(1) }, t);
            var addedNames = new List<string>();
            var snapshot = JsonSerializer.Serialize(new { survivor, merged, relsFrom, relsTo, parts, ev, ext, names, addedNames = (string[])[merged.DisplayName], candidateId });

            Database.Exec(c, "UPDATE relationships SET from_id=$s, updated_at=$n WHERE from_id=$m", new { s = survivorId, m = mergedId, n = Database.Now() }, t);
            Database.Exec(c, "UPDATE relationships SET to_id=$s, updated_at=$n WHERE to_id=$m", new { s = survivorId, m = mergedId, n = Database.Now() }, t);
            // Self-loops created by merging two related duplicates (e.g. both recorded as spouses of each other) are disputed, not deleted.
            Database.Exec(c, "UPDATE relationships SET status='disputed', detail=COALESCE(detail,'')||' [self-loop after merge]' WHERE from_id=to_id", null, t);
            Database.Exec(c, "UPDATE OR IGNORE participations SET person_id=$s WHERE person_id=$m", new { s = survivorId, m = mergedId }, t);
            Database.Exec(c, "UPDATE evidence SET person_id=$s WHERE person_id=$m", new { s = survivorId, m = mergedId }, t);
            Database.Exec(c, "INSERT OR IGNORE INTO external_ids(person_id,system,value,verified) SELECT $s,system,value,verified FROM external_ids WHERE person_id=$m", new { s = survivorId, m = mergedId }, t);
            if (!string.Equals(survivor.DisplayName, merged.DisplayName, StringComparison.OrdinalIgnoreCase))
                Database.Exec(c, "INSERT INTO person_names(person_id,name,kind) VALUES($s,$n,'merged')", new { s = survivorId, n = merged.DisplayName }, t);
            Database.Exec(c, "UPDATE persons SET merged_into=$s, updated_at=$n WHERE id=$m", new { s = survivorId, m = mergedId, n = Database.Now() }, t);
            Database.Exec(c, "DELETE FROM persons_fts WHERE person_id=$m", new { m = mergedId }, t);
            GraphStore.IndexFts(c, t, store.GetPerson(c, survivorId, false, t)!);
            Database.Exec(c, "INSERT INTO merge_history(id,survivor_id,merged_id,snapshot,merged_at,actor) VALUES($i,$s,$m,$snap,$n,$a)", new { i = mergeId, s = survivorId, m = mergedId, snap = snapshot, n = Database.Now(), a = actor }, t);
            if (candidateId is not null) Database.Exec(c, "UPDATE identity_candidates SET status='merged', decided_at=$n WHERE id=$i", new { i = candidateId, n = Database.Now() }, t);
        });
        store.Log.Record("IDENTITY", "merge", $"Merged duplicate profile into {store.GetPerson(survivorId)?.DisplayName}.", mergeId);
        store.Log.Audit(actor, "identity.merge", mergeId, $"{mergedId} -> {survivorId}");
        return mergeId;
    }

    public void ReverseMerge(string mergeId, string actor)
    {
        store.Db.Write((c, t) =>
        {
            var row = Database.Query(c, "SELECT survivor_id,merged_id,snapshot,reversed_at FROM merge_history WHERE id=$i", new { i = mergeId }, r => (r.GetString(0), r.GetString(1), r.GetString(2), Database.Str(r, "reversed_at")), t).FirstOrDefault();
            if (row.Item1 is null) throw new KeyNotFoundException("merge");
            if (row.Item4 is not null) throw new InvalidOperationException("Merge already reversed.");
            var (survivorId, mergedId, snapJson, _) = row;
            using var snap = JsonDocument.Parse(snapJson);
            var root = snap.RootElement;
            foreach (var id in root.GetProperty("relsFrom").EnumerateArray()) Database.Exec(c, "UPDATE relationships SET from_id=$m WHERE id=$i", new { m = mergedId, i = id.GetString() }, t);
            foreach (var id in root.GetProperty("relsTo").EnumerateArray()) Database.Exec(c, "UPDATE relationships SET to_id=$m WHERE id=$i", new { m = mergedId, i = id.GetString() }, t);
            Database.Exec(c, "UPDATE relationships SET detail=REPLACE(detail,' [self-loop after merge]',''), status='unverified' WHERE detail LIKE '%[self-loop after merge]%' AND from_id<>to_id", null, t);
            foreach (var id in root.GetProperty("parts").EnumerateArray()) Database.Exec(c, "UPDATE participations SET person_id=$m WHERE id=$i", new { m = mergedId, i = id.GetString() }, t);
            foreach (var id in root.GetProperty("ev").EnumerateArray()) Database.Exec(c, "UPDATE evidence SET person_id=$m WHERE id=$i", new { m = mergedId, i = id.GetString() }, t);
            // Remove identifiers copied onto the survivor that the survivor did not have before.
            var survivorExt = root.GetProperty("survivor").GetProperty("ExternalIds");
            foreach (var e in root.GetProperty("ext").EnumerateArray())
            {
                var sys = e[0].GetString()!; var val = e[1].GetString()!;
                var hadIt = survivorExt.TryGetProperty(sys, out var sv) && sv.GetString() == val;
                if (!hadIt) Database.Exec(c, "DELETE FROM external_ids WHERE person_id=$s AND system=$sy AND value=$v", new { s = survivorId, sy = sys, v = val }, t);
            }
            Database.Exec(c, "DELETE FROM person_names WHERE person_id=$s AND kind='merged' AND name=$n", new { s = survivorId, n = root.GetProperty("merged").GetProperty("DisplayName").GetString() }, t);
            Database.Exec(c, "UPDATE persons SET merged_into=NULL, updated_at=$n WHERE id=$m", new { m = mergedId, n = Database.Now() }, t);
            GraphStore.IndexFts(c, t, store.GetPerson(c, survivorId, false, t)!);
            GraphStore.IndexFts(c, t, store.GetPerson(c, mergedId, false, t)!);
            Database.Exec(c, "UPDATE merge_history SET reversed_at=$n WHERE id=$i", new { i = mergeId, n = Database.Now() }, t);
            if (root.TryGetProperty("candidateId", out var cid) && cid.ValueKind == JsonValueKind.String)
                Database.Exec(c, "UPDATE identity_candidates SET status='open', decided_at=NULL WHERE id=$i", new { i = cid.GetString() }, t);
        });
        store.Log.Record("IDENTITY", "merge.reversed", "A merge was reversed; both profiles restored.", mergeId);
        store.Log.Audit(actor, "identity.unmerge", mergeId);
    }

    public List<(string Id, string SurvivorId, string MergedId, string MergedAt, string? ReversedAt)> MergeHistory(int limit = 100) =>
        store.Db.Query("SELECT id,survivor_id,merged_id,merged_at,reversed_at FROM merge_history ORDER BY merged_at DESC LIMIT $l", new { l = limit },
            r => (r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), Database.Str(r, "reversed_at")));
}

public static class Similarity
{
    public static double JaroWinkler(string s1, string s2)
    {
        if (s1 == s2) return 1;
        if (s1.Length == 0 || s2.Length == 0) return 0;
        var range = Math.Max(0, Math.Max(s1.Length, s2.Length) / 2 - 1);
        var m1 = new bool[s1.Length]; var m2 = new bool[s2.Length];
        var matches = 0;
        for (var i = 0; i < s1.Length; i++)
            for (int j = Math.Max(0, i - range), end = Math.Min(i + range + 1, s2.Length); j < end; j++)
                if (!m2[j] && s1[i] == s2[j]) { m1[i] = m2[j] = true; matches++; break; }
        if (matches == 0) return 0;
        var t = 0; var k = 0;
        for (var i = 0; i < s1.Length; i++)
        {
            if (!m1[i]) continue;
            while (!m2[k]) k++;
            if (s1[i] != s2[k]) t++;
            k++;
        }
        var jaro = (matches / (double)s1.Length + matches / (double)s2.Length + (matches - t / 2.0) / matches) / 3.0;
        var prefix = 0;
        for (var i = 0; i < Math.Min(4, Math.Min(s1.Length, s2.Length)) && s1[i] == s2[i]; i++) prefix++;
        return jaro + prefix * 0.1 * (1 - jaro);
    }

    public static string Soundex(string s)
    {
        var letters = IdentityCore.Norm(s).Where(char.IsLetter).ToArray();
        if (letters.Length == 0) return "0000";
        static char Code(char c) => c switch
        {
            'b' or 'f' or 'p' or 'v' => '1',
            'c' or 'g' or 'j' or 'k' or 'q' or 's' or 'x' or 'z' => '2',
            'd' or 't' => '3', 'l' => '4', 'm' or 'n' => '5', 'r' => '6', _ => '0',
        };
        var sb = new StringBuilder().Append(char.ToUpperInvariant(letters[0]));
        var last = Code(letters[0]);
        foreach (var ch in letters.Skip(1))
        {
            var code = Code(ch);
            if (code != '0' && code != last) sb.Append(code);
            if (ch != 'h' && ch != 'w') last = code;
            if (sb.Length == 4) break;
        }
        return sb.ToString().PadRight(4, '0');
    }
}
