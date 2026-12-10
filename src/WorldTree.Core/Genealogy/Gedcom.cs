using System.Text;
using System.Text.RegularExpressions;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Genealogy;

/// <summary>A GEDCOM structure line with children (level-based tree).</summary>
public sealed class GedNode
{
    public int Level { get; init; }
    public string? XRef { get; init; }
    public string Tag { get; init; } = "";
    public string? Value { get; set; }
    public List<GedNode> Children { get; } = [];
    public string Raw { get; set; } = "";

    public GedNode? Child(string tag) => Children.FirstOrDefault(c => c.Tag == tag);
    public IEnumerable<GedNode> All(string tag) => Children.Where(c => c.Tag == tag);
    public string? Val(string tag) => Child(tag)?.Value;
}

public sealed record GedcomDocument(string Version, string? Charset, List<GedNode> Records)
{
    public IEnumerable<GedNode> Of(string tag) => Records.Where(r => r.Tag == tag);
}

/// <summary>Parser for GEDCOM 5.5, 5.5.1 and 7.0 (line grammar, CONC/CONT, @@ escapes, BOM).</summary>
public static partial class GedcomParser
{
    [GeneratedRegex(@"^\s*(\d+)\s+(?:(@[^@]+@)\s+)?([A-Za-z0-9_]+)(?:\s(.*))?$")]
    private static partial Regex LineRx();

    public static GedcomDocument Parse(Stream stream)
    {
        using var ms = new MemoryStream();
        stream.CopyTo(ms);
        var bytes = ms.ToArray();
        string text;
        if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) text = Encoding.Unicode.GetString(bytes, 2, bytes.Length - 2);
        else if (bytes.Length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) text = Encoding.BigEndianUnicode.GetString(bytes, 2, bytes.Length - 2);
        else
        {
            try { text = new UTF8Encoding(false, true).GetString(bytes); }
            catch (DecoderFallbackException) { text = Encoding.Latin1.GetString(bytes); } // ANSEL/ANSI files: best-effort; flagged in stats
        }
        return Parse(text.TrimStart('﻿'));
    }

    public static GedcomDocument Parse(string text)
    {
        var records = new List<GedNode>();
        var stack = new Stack<GedNode>();
        var lineNo = 0;
        foreach (var rawLine in text.Split(["\r\n", "\n", "\r"], StringSplitOptions.None))
        {
            lineNo++;
            if (string.IsNullOrWhiteSpace(rawLine)) continue;
            var m = LineRx().Match(rawLine);
            if (!m.Success) throw new FormatException($"GEDCOM line {lineNo} is malformed: '{Trunc(rawLine)}'");
            var level = int.Parse(m.Groups[1].Value);
            var tag = m.Groups[3].Value.ToUpperInvariant();
            var value = m.Groups[4].Success ? m.Groups[4].Value : null;
            if (value is not null && value.StartsWith("@@")) value = value[1..];

            while (stack.Count > 0 && stack.Peek().Level >= level) stack.Pop();
            if (tag is "CONC" or "CONT" && stack.Count > 0)
            {
                var parent = stack.Peek();
                parent.Value = (parent.Value ?? "") + (tag == "CONT" ? "\n" : "") + (value ?? "");
                Root(stack).Raw += rawLine + "\n";
                continue;
            }
            var node = new GedNode { Level = level, XRef = m.Groups[2].Success ? m.Groups[2].Value : null, Tag = tag, Value = value, Raw = rawLine + "\n" };
            if (level == 0) records.Add(node);
            else if (stack.Count == 0) throw new FormatException($"GEDCOM line {lineNo}: level {level} without a parent record.");
            else { stack.Peek().Children.Add(node); Root(stack).Raw += rawLine + "\n"; }
            stack.Push(node);
        }
        var head = records.FirstOrDefault(r => r.Tag == "HEAD") ?? throw new FormatException("Not a GEDCOM file: missing HEAD record.");
        var version = head.Child("GEDC")?.Val("VERS") ?? "unknown";
        return new GedcomDocument(version, head.Val("CHAR"), records);
    }

    private static GedNode Root(Stack<GedNode> s) => s.Last();
    private static string Trunc(string s) => s.Length > 80 ? s[..80] + "…" : s;
}

public sealed record GedcomImportResult(string BatchId, string Version, int Individuals, int Families, int Relationships, int Sources, int Notes, int MediaRefs, List<string> Warnings, Dictionary<string, string> XrefToPerson);

public sealed class GedcomImporter(GraphStore store)
{
    public GedcomImportResult Import(Stream stream, string fileName, bool markAsTestFixture = false, string visibility = Visibilities.Private)
    {
        var doc = GedcomParser.Parse(stream);
        var warnings = new List<string>();
        if (doc.Charset is { } cs && cs.Equals("ANSEL", StringComparison.OrdinalIgnoreCase))
            warnings.Add("File declares ANSEL encoding; diacritics were decoded best-effort and should be reviewed.");
        var batchId = Database.NewId();
        var xrefToPerson = new Dictionary<string, string>();
        var sourceMap = new Dictionary<string, string>();
        int rels = 0, notes = 0, media = 0, fams = 0;
        var thisYear = DateTime.UtcNow.Year;

        store.Db.Write((c, t) =>
        {
            Database.Exec(c, "INSERT INTO import_batches(id,kind,file_name,version,created_at) VALUES($i,'gedcom',$f,$v,$n)", new { i = batchId, f = fileName, v = doc.Version, n = Database.Now() }, t);
            var fileSource = store.AddSource(new Source { Title = $"GEDCOM import: {fileName}", Kind = SourceKinds.UserTree, Citation = $"GEDCOM {doc.Version}", OriginKey = "gedcom:" + batchId }, c, t);

            foreach (var s in doc.Of("SOUR"))
            {
                var title = s.Val("TITL") ?? s.Val("ABBR") ?? s.XRef ?? "Untitled source";
                var src = store.AddSource(new Source { Title = title, Kind = SourceKinds.Secondary, Citation = string.Join("; ", new[] { s.Val("AUTH"), s.Val("PUBL") }.Where(x => x is not null)), OriginKey = "gedcom-sour:" + title.ToLowerInvariant() }, c, t);
                if (s.XRef is not null) sourceMap[s.XRef] = src.Id;
                Database.Exec(c, "INSERT OR IGNORE INTO import_records(batch_id,xref,record_type,raw) VALUES($b,$x,'SOUR',$r)", new { b = batchId, x = s.XRef ?? Database.NewId(), r = s.Raw }, t);
            }

            foreach (var indi in doc.Of("INDI"))
            {
                var nameNode = indi.Child("NAME");
                var (given, surname, display) = SplitName(nameNode);
                var alt = indi.All("NAME").Skip(1).Select(n => SplitName(n).Display).ToList();
                if (nameNode?.Val("NICK") is { } nick) alt.Add(nick);
                var birth = indi.Child("BIRT") ?? indi.Child("CHR") ?? indi.Child("BAPM");
                var death = indi.Child("DEAT") ?? indi.Child("BURI");
                var by = DateParsing.Year(birth?.Val("DATE"));
                var living = indi.Child("DEAT") is null && indi.Child("BURI") is null && (by is null ? false : thisYear - by < 110);
                var sex = (indi.Val("SEX") ?? "U").ToUpperInvariant() switch { "M" => "M", "F" => "F", "X" => "X", _ => "U" };
                var ext = new Dictionary<string, string>();
                foreach (var tag in new[] { "_UID", "UID", "RFN", "AFN", "_FSFTID", "_WIKITREE" })
                    if (indi.Val(tag) is { } v) ext["gedcom:" + tag.TrimStart('_').ToLowerInvariant()] = v.Trim();
                foreach (var exid in indi.All("EXID"))
                    if (exid.Value is { } v) ext["gedcom:exid:" + (exid.Val("TYPE") ?? "unknown")] = v.Trim();
                foreach (var refn in indi.All("REFN"))
                    if (refn.Value is { } v) ext["gedcom:refn" + (refn.Val("TYPE") is { } ty ? ":" + ty : "")] = v.Trim();
                var noteTexts = indi.All("NOTE").Select(n => n.Value is not null && n.Value.StartsWith('@') ? doc.Records.FirstOrDefault(r => r.XRef == n.Value)?.Value : n.Value).Where(n => !string.IsNullOrWhiteSpace(n)).ToList();
                notes += noteTexts.Count;
                media += indi.All("OBJE").Count();
                var p = store.AddPerson(new Person
                {
                    GivenName = given, Surname = surname, DisplayName = display, Sex = sex,
                    BirthDate = birth?.Val("DATE"), BirthPlace = birth?.Val("PLAC"),
                    DeathDate = death?.Val("DATE"), DeathPlace = death?.Val("PLAC"),
                    IsLiving = living, Visibility = visibility, Occupation = indi.Val("OCCU"),
                    Notes = noteTexts.Count > 0 ? string.Join("\n\n", noteTexts) : null,
                    IsTestFixture = markAsTestFixture, AlternateNames = alt, ExternalIds = ext,
                }, c, t);
                if (indi.XRef is not null)
                {
                    xrefToPerson[indi.XRef] = p.Id;
                    Database.Exec(c, "INSERT OR IGNORE INTO external_ids(person_id,system,value,verified) VALUES($p,$s,$v,0)", new { p = p.Id, s = "gedcom-xref:" + batchId, v = indi.XRef }, t);
                    Database.Exec(c, "INSERT OR IGNORE INTO import_records(batch_id,xref,record_type,raw,person_id) VALUES($b,$x,'INDI',$r,$p)", new { b = batchId, x = indi.XRef, r = indi.Raw, p = p.Id }, t);
                }
                foreach (var sref in indi.All("SOUR").Select(s => s.Value).OfType<string>().Where(sourceMap.ContainsKey))
                    Database.Exec(c, "INSERT INTO evidence(id,source_id,person_id,claim,extracted_by,status,created_at) VALUES($i,$s,$p,'Cited for individual in imported GEDCOM','gedcom-import','imported',$n)",
                        new { i = Database.NewId(), s = sourceMap[sref], p = p.Id, n = Database.Now() }, t);
            }

            // Pedigree (PEDI) per child-family link lives on the INDI.FAMC node.
            var pedi = new Dictionary<(string Child, string Fam), string>();
            foreach (var indi in doc.Of("INDI"))
                foreach (var famc in indi.All("FAMC"))
                    if (indi.XRef is not null && famc.Value is not null)
                    {
                        var kind = (famc.Val("PEDI") ?? "birth").ToLowerInvariant();
                        if (indi.Child("ADOP") is { } adop && adop.Child("FAMC")?.Value == famc.Value) kind = "adopted";
                        pedi[(indi.XRef, famc.Value)] = kind;
                    }

            foreach (var fam in doc.Of("FAM"))
            {
                fams++;
                Database.Exec(c, "INSERT OR IGNORE INTO import_records(batch_id,xref,record_type,raw) VALUES($b,$x,'FAM',$r)", new { b = batchId, x = fam.XRef ?? Database.NewId(), r = fam.Raw }, t);
                var parents = new[] { fam.Val("HUSB"), fam.Val("WIFE") }.Where(x => x is not null && xrefToPerson.ContainsKey(x)).Select(x => xrefToPerson[x!]).ToList();
                var famSource = fam.All("SOUR").Select(s => s.Value).OfType<string>().Where(sourceMap.ContainsKey).Select(x => sourceMap[x]).FirstOrDefault() ?? fileSource.Id;
                if (parents.Count == 2)
                {
                    var marr = fam.Child("MARR");
                    var divorced = fam.Child("DIV") is not null;
                    store.AddRelationship(new Relationship
                    {
                        FromId = parents[0], ToId = parents[1], Type = divorced ? RelTypes.FormerSpouse : RelTypes.Spouse, Category = "legal",
                        Status = RelStatus.Unverified, StartDate = marr?.Val("DATE"), Detail = marr?.Val("PLAC"), SourceId = famSource, CreatedBy = "gedcom-import", Confidence = 0.6,
                    }, c, t);
                    rels++;
                }
                foreach (var chRef in fam.All("CHIL").Select(x => x.Value).OfType<string>())
                {
                    if (!xrefToPerson.TryGetValue(chRef, out var childId)) { warnings.Add($"Family {fam.XRef} references missing child {chRef}."); continue; }
                    var chNode = fam.All("CHIL").First(x => x.Value == chRef);
                    var kind = pedi.GetValueOrDefault((chRef, fam.XRef ?? ""), "birth");
                    // GEDCOM 5.5.1 _FREL/_MREL (FTM/Ancestry extension)
                    foreach (var parentId in parents)
                    {
                        var isHusb = fam.Val("HUSB") is { } h && xrefToPerson.GetValueOrDefault(h) == parentId;
                        var ext = chNode.Val(isHusb ? "_FREL" : "_MREL")?.ToLowerInvariant();
                        var k = ext ?? kind;
                        var type = k switch
                        {
                            "adopted" => RelTypes.AdoptiveParent,
                            "foster" => RelTypes.FosterParent,
                            "step" => RelTypes.StepParent,
                            _ => RelTypes.BiologicalParent, // "birth", "natural", unknown
                        };
                        store.AddRelationship(new Relationship
                        {
                            FromId = parentId, ToId = childId, Type = type, Category = RelTypes.CategoryOf(type), Status = RelStatus.Unverified,
                            SourceId = famSource, CreatedBy = "gedcom-import", Confidence = 0.6,
                            Detail = k is "birth" or "natural" ? null : $"GEDCOM pedigree: {k}",
                        }, c, t);
                        rels++;
                    }
                }
            }
            Database.Exec(c, "UPDATE import_batches SET stats=$s WHERE id=$i", new { i = batchId, s = GraphStore.Json(new { individuals = xrefToPerson.Count, families = fams, relationships = rels, warnings }) }, t);
        });
        store.Log.Record("ARCHIVE", "gedcom.import", $"Imported GEDCOM {doc.Version} \"{fileName}\": {xrefToPerson.Count} individuals, {fams} families, {rels} relationships.", batchId);
        store.Log.Audit("user", "gedcom.import", batchId, fileName);
        return new GedcomImportResult(batchId, doc.Version, xrefToPerson.Count, fams, rels, sourceMap.Count, notes, media, warnings, xrefToPerson);
    }

    public static (string? Given, string? Surname, string Display) SplitName(GedNode? n)
    {
        if (n?.Value is null) return (n?.Val("GIVN"), n?.Val("SURN"), $"{n?.Val("GIVN")} {n?.Val("SURN")}".Trim());
        var v = n.Value;
        var i = v.IndexOf('/');
        string? given, surname;
        if (i >= 0)
        {
            var j = v.IndexOf('/', i + 1);
            given = v[..i].Trim();
            surname = (j > i ? v[(i + 1)..j] : v[(i + 1)..]).Trim();
            var suffix = j > i ? v[(j + 1)..].Trim() : "";
            var disp = string.Join(" ", new[] { given, surname, suffix }.Where(s => !string.IsNullOrEmpty(s)));
            return (n.Val("GIVN") ?? NullIfEmpty(given), n.Val("SURN") ?? NullIfEmpty(surname), disp);
        }
        return (n.Val("GIVN") ?? v.Trim(), n.Val("SURN"), v.Trim());
    }

    private static string? NullIfEmpty(string? s) => string.IsNullOrWhiteSpace(s) ? null : s;
}

/// <summary>Writes GEDCOM 5.5.1 (UTF-8). Families are reconstructed from parent/spouse edges.</summary>
public sealed class GedcomExporter(GraphStore store)
{
    public string Export(IEnumerable<string>? personIds = null, bool excludeLivingPrivate = false)
    {
        var people = store.AllPeople();
        if (personIds is not null) { var set = personIds.ToHashSet(); people = people.Where(p => set.Contains(p.Id)).ToList(); }
        if (excludeLivingPrivate) people = people.Where(p => !(p.IsLiving && p.Visibility == Visibilities.Private)).ToList();
        var ids = people.Select((p, i) => (p.Id, X: $"@I{i + 1}@")).ToDictionary(x => x.Id, x => x.X);
        var rels = store.Db.Query("SELECT * FROM relationships WHERE status<>'rejected'", null, GraphStore.MapRel)
            .Where(r => ids.ContainsKey(r.FromId) && ids.ContainsKey(r.ToId)).ToList();

        // Families: key = sorted parent set (couple) per child; plus childless couples.
        var parentTypes = new HashSet<string> { RelTypes.BiologicalParent, RelTypes.AdoptiveParent, RelTypes.StepParent, RelTypes.FosterParent };
        var childParents = rels.Where(r => parentTypes.Contains(r.Type)).GroupBy(r => r.ToId).ToDictionary(g => g.Key, g => g.ToList());
        var families = new Dictionary<string, (List<string> Parents, List<(string Child, Dictionary<string, string> Pedi)> Kids, Relationship? Marriage)>();
        string FamKey(IEnumerable<string> ps) => string.Join("+", ps.OrderBy(x => x));
        foreach (var (child, pr) in childParents)
        {
            var key = FamKey(pr.Select(p => p.FromId).Distinct());
            if (!families.TryGetValue(key, out var f)) families[key] = f = (pr.Select(p => p.FromId).Distinct().ToList(), [], null);
            f.Kids.Add((child, pr.ToDictionary(p => p.FromId, p => p.Type)));
        }
        foreach (var m in rels.Where(r => r.Type is RelTypes.Spouse or RelTypes.FormerSpouse))
        {
            var key = FamKey([m.FromId, m.ToId]);
            if (families.TryGetValue(key, out var f)) families[key] = f with { Marriage = m };
            else families[key] = ([m.FromId, m.ToId], [], m);
        }
        var famX = families.Keys.Select((k, i) => (k, X: $"@F{i + 1}@")).ToDictionary(x => x.k, x => x.X);

        var sb = new StringBuilder();
        sb.Append("0 HEAD\n1 SOUR WORLDFAMILYTREE\n2 VERS 0.1.0\n2 NAME WorldFamilyTree\n2 CORP ZMF Technologies\n1 GEDC\n2 VERS 5.5.1\n2 FORM LINEAGE-LINKED\n1 CHAR UTF-8\n");
        sb.Append($"1 DATE {DateTime.UtcNow:dd MMM yyyy}".ToUpperInvariant()).Append('\n');
        foreach (var p in people)
        {
            sb.Append($"0 {ids[p.Id]} INDI\n");
            sb.Append($"1 NAME {Esc(p.GivenName ?? p.DisplayName)} /{Esc(p.Surname ?? "")}/\n");
            if (p.GivenName is not null) sb.Append($"2 GIVN {Esc(p.GivenName)}\n");
            if (p.Surname is not null) sb.Append($"2 SURN {Esc(p.Surname)}\n");
            foreach (var a in p.AlternateNames) sb.Append($"1 NAME {Esc(a)}\n2 TYPE aka\n");
            sb.Append($"1 SEX {(p.Sex is "M" or "F" or "X" ? p.Sex : "U")}\n");
            if (p.BirthDate is not null || p.BirthPlace is not null) { sb.Append("1 BIRT\n"); if (p.BirthDate is not null) sb.Append($"2 DATE {Esc(p.BirthDate)}\n"); if (p.BirthPlace is not null) sb.Append($"2 PLAC {Esc(p.BirthPlace)}\n"); }
            if (p.DeathDate is not null || p.DeathPlace is not null) { sb.Append("1 DEAT\n"); if (p.DeathDate is not null) sb.Append($"2 DATE {Esc(p.DeathDate)}\n"); if (p.DeathPlace is not null) sb.Append($"2 PLAC {Esc(p.DeathPlace)}\n"); }
            else if (!p.IsLiving) sb.Append("1 DEAT Y\n");
            if (p.Occupation is not null) sb.Append($"1 OCCU {Esc(p.Occupation)}\n");
            sb.Append($"1 _UID {p.Id}\n");
            if (p.Notes is not null) AppendMultiline(sb, 1, "NOTE", p.Notes);
            foreach (var (k, f) in families)
            {
                if (f.Parents.Contains(p.Id)) sb.Append($"1 FAMS {famX[k]}\n");
                var kid = f.Kids.FirstOrDefault(x => x.Child == p.Id);
                if (kid.Child is not null)
                {
                    sb.Append($"1 FAMC {famX[k]}\n");
                    var types = kid.Pedi.Values.Distinct().ToList();
                    if (types.Count == 1 && types[0] != RelTypes.BiologicalParent)
                        sb.Append("2 PEDI ").Append(types[0] switch { RelTypes.AdoptiveParent => "adopted", RelTypes.FosterParent => "foster", _ => "step" }).Append('\n');
                }
            }
        }
        var sexOf = people.ToDictionary(p => p.Id, p => p.Sex);
        foreach (var (k, f) in families)
        {
            sb.Append($"0 {famX[k]} FAM\n");
            var ordered = f.Parents.OrderBy(x => sexOf.GetValueOrDefault(x) == "F" ? 1 : 0).ToList();
            if (ordered.Count > 0) sb.Append($"1 HUSB {ids[ordered[0]]}\n");
            if (ordered.Count > 1) sb.Append($"1 WIFE {ids[ordered[1]]}\n");
            foreach (var (child, pedi) in f.Kids)
            {
                sb.Append($"1 CHIL {ids[child]}\n");
                foreach (var (par, type) in pedi)
                    if (type != RelTypes.BiologicalParent && ordered.IndexOf(par) is var idx and >= 0)
                        sb.Append(idx == 0 ? "2 _FREL " : "2 _MREL ").Append(type == RelTypes.AdoptiveParent ? "Adopted" : type == RelTypes.FosterParent ? "Foster" : "Step").Append('\n');
            }
            if (f.Marriage is { } m)
            {
                sb.Append("1 MARR\n");
                if (m.StartDate is not null) sb.Append($"2 DATE {Esc(m.StartDate)}\n");
                if (m.Type == RelTypes.FormerSpouse) sb.Append("1 DIV Y\n");
            }
        }
        sb.Append("0 TRLR\n");
        return sb.ToString();
    }

    private static string Esc(string s) => s.Replace("@", "@@").Replace("\n", " ");
    private static void AppendMultiline(StringBuilder sb, int level, string tag, string text)
    {
        var lines = text.Replace("\r", "").Split('\n');
        sb.Append($"{level} {tag} {lines[0].Replace("@", "@@")}\n");
        foreach (var l in lines.Skip(1)) sb.Append($"{level + 1} CONT {l.Replace("@", "@@")}\n");
    }
}
