using WorldTree.Core.Domain;

namespace WorldTree.Core.Graph;

public sealed record ChainStep(string PersonId, string Name, string? EdgeId, string? EdgeType, string? EdgeStatus, string? StepLabel);

public sealed record KinshipFinding
{
    public required string Kind { get; init; }          // blood | adoptive | marriage | step | in-law | legal | social
    public required string Label { get; init; }         // "first cousin once removed"
    public int? GenerationsUp { get; init; }
    public int? GenerationsDown { get; init; }
    public List<string> CommonAncestorIds { get; init; } = [];
    public List<string> CommonAncestorNames { get; init; } = [];
    public List<ChainStep> Chain { get; init; } = [];
    public bool Provisional { get; init; }              // some link is not verified
    public List<string> Notes { get; init; } = [];
}

public sealed record RelationshipResult(string PerspectiveId, string PerspectiveName, string TargetId, string TargetName, bool Found, string Summary, List<KinshipFinding> Findings)
{
    public const string NoConnection = "No supported connection currently found.";
}

/// <summary>
/// Exact relationship calculator. Blood relationships use only biological parent→child edges and
/// lowest-common-ancestor analysis; every alternative common-ancestor path is reported. Marriage,
/// step, in-law and adoptive relationships are reported separately and never relabelled as blood.
/// Missing people are never synthesised: if no path exists the result says so.
/// </summary>
public sealed class RelationshipCalculator(GraphSnapshot g)
{
    private static readonly HashSet<string> Bio = [RelTypes.BiologicalParent];
    private static readonly HashSet<string> BioAndAdoptive = [RelTypes.BiologicalParent, RelTypes.AdoptiveParent];

    public RelationshipResult Calculate(string perspectiveId, string targetId)
    {
        var findings = new List<KinshipFinding>();
        if (!g.People.ContainsKey(perspectiveId) || !g.People.ContainsKey(targetId))
            return new(perspectiveId, g.Name(perspectiveId), targetId, g.Name(targetId), false, "Person not accessible in the current graph.", findings);
        if (perspectiveId == targetId)
            return new(perspectiveId, g.Name(perspectiveId), targetId, g.Name(targetId), true, "Same person.", findings);

        var blood = BloodFindings(perspectiveId, targetId, Bio, "blood");
        findings.AddRange(blood);
        // Adoptive lineage: only add findings that actually route through an adoption edge.
        foreach (var f in BloodFindings(perspectiveId, targetId, BioAndAdoptive, "adoptive"))
            if (f.Chain.Any(s => s.EdgeType == RelTypes.AdoptiveParent) && !blood.Any(b => b.Label == f.Label))
                findings.Add(f with { Label = "adoptive " + f.Label, Notes = [.. f.Notes, "Path includes an adoption; this is a legal, not biological, relationship."] });
        findings.AddRange(DirectAndAffinal(perspectiveId, targetId, blood.Count > 0));

        var found = findings.Count > 0;
        var summary = found
            ? $"{g.Name(targetId)} is {g.Name(perspectiveId)}'s " + string.Join("; also ", findings.Select(f => f.Label + (f.Provisional ? " (provisional)" : "")).Distinct())
            : RelationshipResult.NoConnection;
        return new(perspectiveId, g.Name(perspectiveId), targetId, g.Name(targetId), found, summary, findings);
    }

    /// <summary>All ancestors with their minimum generation distance and a back-pointer for chain reconstruction. Unlimited depth; cycle-safe.</summary>
    public static Dictionary<string, (int Gen, string? Via, Edge? Edge)> Ancestors(GraphSnapshot g, string start, ISet<string> parentTypes)
    {
        var seen = new Dictionary<string, (int, string?, Edge?)> { [start] = (0, null, null) };
        var q = new Queue<string>();
        q.Enqueue(start);
        while (q.Count > 0)
        {
            var cur = q.Dequeue();
            var gen = seen[cur].Item1;
            foreach (var (parent, edge) in g.Parents(cur, parentTypes))
            {
                if (seen.ContainsKey(parent)) continue;
                seen[parent] = (gen + 1, cur, edge);
                q.Enqueue(parent);
            }
        }
        return seen;
    }

    private List<KinshipFinding> BloodFindings(string p, string t, ISet<string> types, string kind)
    {
        var ap = Ancestors(g, p, types);
        var at = Ancestors(g, t, types);
        var common = ap.Keys.Where(at.ContainsKey).ToHashSet();
        if (common.Count == 0) return [];

        // Lowest common ancestors: remove any common ancestor that is an ancestor of another common ancestor.
        var covered = new HashSet<string>();
        foreach (var ca in common)
            foreach (var anc in Ancestors(g, ca, types).Keys)
                if (anc != ca) covered.Add(anc);
        var lcas = common.Where(c => !covered.Contains(c)).ToList();

        // Group ancestor couples: same generation distances and same first children on both lines.
        var groups = lcas.GroupBy(ca =>
        {
            var (gp, _, _) = ap[ca]; var (gt, _, _) = at[ca];
            return (gp, gt, ChildOnLine(ap, ca), ChildOnLine(at, ca));
        });
        var list = new List<KinshipFinding>();
        foreach (var grp in groups.OrderBy(x => x.Key.gp + x.Key.gt))
        {
            var (up, down, childP, childT) = grp.Key;
            var ancestors = grp.ToList();
            bool half = false; var notes = new List<string>();
            if (up > 0 && down > 0 && ancestors.Count == 1)
            {
                var knownP = childP is null ? 0 : g.Parents(childP, types).Count();
                var knownT = childT is null ? 0 : g.Parents(childT, types).Count();
                if (knownP >= 2 && knownT >= 2) half = true;
                else notes.Add("Only one common ancestor is recorded; the other parent on at least one line is unknown, so half vs. full cannot be determined.");
            }
            var ca = ancestors[0];
            var chain = BuildChain(ap, at, ca, p, t);
            var provisional = chain.Any(s => s.EdgeStatus is not null && s.EdgeStatus != RelStatus.Verified);
            if (provisional) notes.Add("One or more links are not independently verified.");
            list.Add(new KinshipFinding
            {
                Kind = kind,
                Label = Kinship.Name(up, down, g.Sex(t), half),
                GenerationsUp = up,
                GenerationsDown = down,
                CommonAncestorIds = ancestors,
                CommonAncestorNames = ancestors.Select(g.Name).ToList(),
                Chain = chain,
                Provisional = provisional,
                Notes = notes,
            });
        }
        return list;
    }

    private static string? ChildOnLine(Dictionary<string, (int Gen, string? Via, Edge? Edge)> anc, string ca) => anc[ca].Via;

    private List<ChainStep> BuildChain(Dictionary<string, (int Gen, string? Via, Edge? Edge)> ap, Dictionary<string, (int Gen, string? Via, Edge? Edge)> at, string ca, string p, string t)
    {
        // p -> ... -> ca (upwards)
        var up = new List<ChainStep>();
        var cur = ca;
        var upNodes = new List<(string Id, Edge? E)>();
        while (cur != p) { var (_, via, e) = ap[cur]; upNodes.Add((cur, e)); cur = via!; }
        upNodes.Reverse();
        var steps = new List<ChainStep> { new(p, g.Name(p), null, null, null, "start") };
        var gen = 0;
        foreach (var (id, e) in upNodes) { gen++; steps.Add(new(id, g.Name(id), e?.Id, e?.Type, e?.Status, Kinship.AncestorLabel(gen, g.Sex(id)) + " of " + g.Name(p))); }
        // ca -> ... -> t (downwards)
        var down = new List<(string Id, Edge? E)>();
        cur = ca;
        while (cur != t) { var (_, via, e) = at[cur]; cur = via!; down.Add((cur, e)); }
        foreach (var (id, e) in down) steps.Add(new(id, g.Name(id), e?.Id, e?.Type, e?.Status, "child of " + g.Name(e?.From ?? "")));
        return steps;
    }

    private IEnumerable<KinshipFinding> DirectAndAffinal(string p, string t, bool hasBlood)
    {
        var res = new List<KinshipFinding>();
        KinshipFinding F(string kind, string label, params (string Id, Edge? E)[] path)
        {
            var chain = new List<ChainStep> { new(p, g.Name(p), null, null, null, "start") };
            chain.AddRange(path.Select(x => new ChainStep(x.Id, g.Name(x.Id), x.E?.Id, x.E?.Type, x.E?.Status, x.E is null ? null : RelTypes.Catalog.GetValueOrDefault(x.E.Type).Label)));
            return new KinshipFinding { Kind = kind, Label = label, Chain = chain, Provisional = path.Any(x => x.E is not null && x.E.Status != RelStatus.Verified) };
        }
        var sexT = g.Sex(t);
        string Gx(string m, string f, string n) => sexT == "M" ? m : sexT == "F" ? f : n;

        foreach (var (o, e) in g.Undirected(p, RelTypes.Spouse)) if (o == t) res.Add(F("marriage", Gx("husband", "wife", "spouse"), (t, e)));
        foreach (var (o, e) in g.Undirected(p, RelTypes.FormerSpouse)) if (o == t) res.Add(F("marriage", "former spouse", (t, e)));
        foreach (var (par, e) in g.Parents(p, new HashSet<string> { RelTypes.AdoptiveParent })) if (par == t) res.Add(F("adoptive", "adoptive " + Gx("father", "mother", "parent"), (t, e)));
        foreach (var (ch, e) in g.Children(p, new HashSet<string> { RelTypes.AdoptiveParent })) if (ch == t) res.Add(F("adoptive", "adopted " + Gx("son", "daughter", "child"), (t, e)));
        foreach (var (par, e) in g.Parents(p, new HashSet<string> { RelTypes.StepParent })) if (par == t) res.Add(F("step", "step" + Gx("father", "mother", "parent"), (t, e)));
        foreach (var (ch, e) in g.Children(p, new HashSet<string> { RelTypes.StepParent })) if (ch == t) res.Add(F("step", "step" + Gx("son", "daughter", "child"), (t, e)));
        foreach (var (par, e) in g.Parents(p, new HashSet<string> { RelTypes.Godparent })) if (par == t) res.Add(F("legal", Gx("godfather", "godmother", "godparent"), (t, e)));
        foreach (var (ch, e) in g.Children(p, new HashSet<string> { RelTypes.Godparent })) if (ch == t) res.Add(F("legal", "god" + Gx("son", "daughter", "child"), (t, e)));

        if (!hasBlood)
        {
            // Derived step-parent: spouse of a biological parent who is not themselves a parent.
            foreach (var (par, pe) in g.Parents(p, Bio))
                foreach (var (sp, se) in g.Undirected(par, RelTypes.Spouse))
                    if (sp == t && !g.Parents(p, Bio).Any(x => x.Parent == t) && !res.Any(r => r.Kind == "step"))
                        res.Add(F("step", "step" + Gx("father", "mother", "parent") + " (spouse of parent)", (par, pe), (t, se)));
            // Derived step-child: biological child of spouse who is not the perspective's own child.
            foreach (var (sp, se) in g.Undirected(p, RelTypes.Spouse))
                foreach (var (ch, ce) in g.Children(sp, Bio))
                    if (ch == t && !g.Children(p, Bio).Any(x => x.Child == t) && !res.Any(r => r.Kind == "step"))
                        res.Add(F("step", "step" + Gx("son", "daughter", "child") + " (child of spouse)", (sp, se), (t, ce)));
            // In-laws
            foreach (var (sp, se) in g.Undirected(p, RelTypes.Spouse))
            {
                foreach (var (par, pe) in g.Parents(sp, Bio)) if (par == t) res.Add(F("in-law", Gx("father", "mother", "parent") + "-in-law", (sp, se), (t, pe)));
                foreach (var sib in Siblings(sp)) if (sib.Id == t) res.Add(F("in-law", Gx("brother", "sister", "sibling") + "-in-law (spouse's sibling)", (sp, se), (t, sib.E)));
            }
            foreach (var (ch, ce) in g.Children(p, Bio))
                foreach (var (sp, se) in g.Undirected(ch, RelTypes.Spouse)) if (sp == t) res.Add(F("in-law", Gx("son", "daughter", "child") + "-in-law", (ch, ce), (t, se)));
            foreach (var sib in Siblings(p))
                foreach (var (sp, se) in g.Undirected(sib.Id, RelTypes.Spouse)) if (sp == t) res.Add(F("in-law", Gx("brother", "sister", "sibling") + "-in-law (sibling's spouse)", (sib.Id, sib.E), (t, se)));
        }
        // Explicit edges of other categories (social, professional, historical) are reported too but never as kinship.
        foreach (var e in g.OutEdges(p).Concat(g.InEdges(p)))
        {
            var other = e.From == p ? e.To : e.From;
            if (other != t) continue;
            if (e.Type is RelTypes.BiologicalParent or RelTypes.AdoptiveParent or RelTypes.StepParent or RelTypes.Godparent or RelTypes.Spouse or RelTypes.FormerSpouse) continue;
            res.Add(F(e.Category, RelTypes.Catalog.TryGetValue(e.Type, out var m) ? m.Label : e.Type, (t, e)));
        }
        return res;
    }

    private IEnumerable<(string Id, Edge? E)> Siblings(string id)
    {
        var parents = g.Parents(id, Bio).ToList();
        var seen = new HashSet<string>();
        foreach (var (par, _) in parents)
            foreach (var (ch, ce) in g.Children(par, Bio))
                if (ch != id && seen.Add(ch)) yield return (ch, ce);
        foreach (var (o, e) in g.Undirected(id, RelTypes.Sibling)) if (seen.Add(o)) yield return (o, e);
    }
}
