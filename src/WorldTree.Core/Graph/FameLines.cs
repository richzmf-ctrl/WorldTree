using WorldTree.Core.Domain;

namespace WorldTree.Core.Graph;

/// <summary>A famous (public-figure or historical) relative reached through one of the root's ancestors.</summary>
public sealed record FamousRelative
{
    public required string PersonId { get; init; }
    public required string Name { get; init; }
    public required string Category { get; init; }
    public string? Occupation { get; init; }
    public int? BirthYear { get; init; }
    public int? DeathYear { get; init; }
    public required string Relationship { get; init; }        // "7th cousin twice removed"
    public int GenerationsDownFromAncestor { get; init; }
    public bool ThroughAncestorCouple { get; init; }
    public bool Half { get; init; }
    /// <summary>Line from the shared ancestor down to the famous person (ancestor first).</summary>
    public List<ChainStep> LineFromAncestor { get; init; } = [];
    public bool Provisional { get; init; }
    public string Layer { get; init; } = EvidenceLayer.Documented;
}

/// <summary>One shared ancestor (or ancestor couple) and every famous relative descending from it.</summary>
public sealed record FameLineAncestor
{
    public required string AncestorId { get; init; }
    public required string AncestorName { get; init; }
    public string? SpouseId { get; init; }
    public string? SpouseName { get; init; }
    public int Generation { get; init; }                       // 1 = parent of root
    public required string AncestorLabel { get; init; }        // "9th great-grandfather"
    public bool IsFamousAncestor { get; init; }
    /// <summary>Line from the root up to this ancestor (root first).</summary>
    public List<ChainStep> LineFromRoot { get; init; } = [];
    public bool LineProvisional { get; init; }
    public List<FamousRelative> FamousRelatives { get; init; } = [];
}

public sealed record FameLinesResult
{
    public required string RootId { get; init; }
    public required string RootName { get; init; }
    public int AncestorsExplored { get; init; }
    public int DeepestGeneration { get; init; }
    public int DescendantsScanned { get; init; }
    public List<FameLineAncestor> Lines { get; init; } = [];
    /// <summary>End-of-line ancestors with no recorded parents — where research should push next. FameLines never stops by design: these are the frontier.</summary>
    public List<(string Id, string Name, int Generation)> Frontier { get; init; } = [];
    public int FamousRelativeCount => Lines.Sum(l => l.FamousRelatives.Count) + Lines.Count(l => l.IsFamousAncestor);
}

/// <summary>
/// FAMELINES — "ThruLines for famous people". Instead of DNA matches, FameLines walks every
/// documented ancestor of the root person with NO generation ceiling (a 5th great-grandparent is
/// not a stopping point; neither is a 40th), and for each ancestor finds the famous people
/// (public figures and historical figures) who descend from that ancestor, showing both lines:
/// root → ancestor and ancestor → famous relative.
///
/// Correctness: ancestors are processed from the nearest generation outward and each descendant is
/// claimed by the nearest shared ancestor, which is exactly the lowest-common-ancestor rule, so the
/// cousin label for each famous person is the closest supported relationship. The walk is
/// cycle-safe (visited sets), linear in the size of the reachable family graph, and never invents
/// missing people — it only follows edges that exist in the selected evidence layers.
/// </summary>
public sealed class FameLinesEngine(GraphSnapshot g)
{
    private static readonly HashSet<string> Bio = [RelTypes.BiologicalParent];
    public static readonly HashSet<string> FamousCategories = [PersonCategory.PublicFigure, PersonCategory.Historical];

    public FameLinesResult Discover(string rootId, int? maxGenerations = null, int maxDescendantsScanned = 5_000_000)
    {
        if (!g.People.TryGetValue(rootId, out var root))
            return new FameLinesResult { RootId = rootId, RootName = "(not accessible)" };

        var anc = RelationshipCalculator.Ancestors(g, rootId, Bio);
        var ordered = anc.Where(kv => kv.Key != rootId && (maxGenerations is null || kv.Value.Gen <= maxGenerations))
                         .OrderBy(kv => kv.Value.Gen).ThenBy(kv => g.Name(kv.Key)).ToList();

        // Claim root and all of root's ancestors so descendant walks only enter collateral branches.
        var claimed = new HashSet<string>(anc.Keys);
        var byAncestor = new Dictionary<string, FameLineAncestor>();
        var scanned = 0;

        foreach (var (aId, (gen, _, _)) in ordered)
        {
            var aNode = g.People[aId];
            var relatives = new List<FamousRelative>();
            // Co-ancestor: another ancestor at the same generation who shares a child on root's line.
            var lineChild = anc[aId].Via;
            string? spouse = lineChild is null ? null : g.Parents(lineChild, Bio).Select(x => x.Parent).FirstOrDefault(x => x != aId && anc.TryGetValue(x, out var v) && v.Gen == gen);

            // Downward BFS into collateral branches not claimed by a nearer ancestor.
            var q = new Queue<(string Id, int Depth)>();
            var back = new Dictionary<string, (string Parent, Edge E)>();
            foreach (var (child, e) in g.Children(aId, Bio))
            {
                if (claimed.Contains(child)) continue;
                claimed.Add(child); back[child] = (aId, e); q.Enqueue((child, 1));
            }
            while (q.Count > 0 && scanned < maxDescendantsScanned)
            {
                var (cur, depth) = q.Dequeue();
                scanned++;
                var node = g.People[cur];
                if (FamousCategories.Contains(node.Category))
                {
                    var line = new List<ChainStep>();
                    var walk = cur;
                    while (walk != aId) { var (par, e) = back[walk]; line.Add(new ChainStep(walk, g.Name(walk), e.Id, e.Type, e.Status, "child of " + g.Name(par))); walk = par; }
                    line.Add(new ChainStep(aId, g.Name(aId), null, null, null, "shared ancestor"));
                    line.Reverse();
                    // Half relationship: the first child on the famous line descends from only one of an ancestor couple.
                    var firstChild = line.Count > 1 ? line[1].PersonId : cur;
                    var fromCouple = spouse is not null && g.Parents(firstChild, Bio).Any(x => x.Parent == spouse);
                    var knownParents = g.Parents(firstChild, Bio).Count();
                    var half = spouse is not null && !fromCouple && knownParents >= 2;
                    relatives.Add(new FamousRelative
                    {
                        PersonId = cur, Name = node.Name, Category = node.Category, BirthYear = node.BirthYear, DeathYear = node.DeathYear,
                        Relationship = Kinship.Name(gen, depth, node.Sex, half),
                        GenerationsDownFromAncestor = depth, ThroughAncestorCouple = fromCouple, Half = half,
                        LineFromAncestor = line,
                        Provisional = line.Any(s => s.EdgeStatus is not null && s.EdgeStatus != RelStatus.Verified),
                        Layer = node.Layer,
                    });
                }
                foreach (var (child, e) in g.Children(cur, Bio))
                {
                    if (claimed.Contains(child)) continue;
                    claimed.Add(child); back[child] = (cur, e); q.Enqueue((child, depth + 1));
                }
            }

            var isFamous = FamousCategories.Contains(aNode.Category);
            if (relatives.Count == 0 && !isFamous) continue;
            // Each ancestor gets its own card. Full relatives through a couple appear on the first-processed
            // partner's card (flagged ThroughAncestorCouple); the partner's card holds only that partner's other lines (half relatives).
            byAncestor[aId] = BuildAncestorCard(rootId, anc, aId, spouse, gen, isFamous, relatives);
        }

        var frontier = anc.Where(kv => kv.Key != rootId && !g.Parents(kv.Key, Bio).Any())
                          .Select(kv => (kv.Key, g.Name(kv.Key), kv.Value.Gen)).OrderByDescending(x => x.Gen).ToList();

        return new FameLinesResult
        {
            RootId = rootId,
            RootName = root.Name,
            AncestorsExplored = ordered.Count,
            DeepestGeneration = ordered.Count == 0 ? 0 : ordered.Max(o => o.Value.Gen),
            DescendantsScanned = scanned,
            Lines = byAncestor.Values.OrderBy(l => l.Generation).ThenBy(l => l.AncestorName).ToList(),
            Frontier = frontier,
        };
    }

    private FameLineAncestor BuildAncestorCard(string rootId, Dictionary<string, (int Gen, string? Via, Edge? Edge)> anc, string aId, string? spouse, int gen, bool isFamous, List<FamousRelative> relatives)
    {
        var line = new List<ChainStep>();
        var cur = aId;
        while (cur != rootId) { var (gg, via, e) = anc[cur]; line.Add(new ChainStep(cur, g.Name(cur), e?.Id, e?.Type, e?.Status, Kinship.AncestorLabel(gg, g.Sex(cur)))); cur = via!; }
        line.Add(new ChainStep(rootId, g.Name(rootId), null, null, null, "root"));
        line.Reverse();
        return new FameLineAncestor
        {
            AncestorId = aId,
            AncestorName = g.Name(aId),
            SpouseId = spouse,
            SpouseName = spouse is null ? null : g.Name(spouse),
            Generation = gen,
            AncestorLabel = Kinship.AncestorLabel(gen, g.Sex(aId)),
            IsFamousAncestor = isFamous,
            LineFromRoot = line,
            LineProvisional = line.Any(s => s.EdgeStatus is not null && s.EdgeStatus != RelStatus.Verified),
            FamousRelatives = relatives,
        };
    }
}
