using WorldTree.Core.Domain;

namespace WorldTree.Core.Graph;

public sealed record PathLink(string FromId, string ToId, string Kind, string Type, string Category, string Label, string Status, string? EdgeId, string? EntityId);
public sealed record ConnectionPath(int Steps, List<string> PersonIds, List<string> Names, List<PathLink> Links, string Classification, bool ContainsUnverified);
public sealed record PathFinderResult(string FromId, string ToId, string Mode, bool Found, string Message, List<ConnectionPath> Paths);

public static class PathModes
{
    public const string Biological = "biological", Family = "family", Social = "social", Professional = "professional", Historical = "historical", All = "all";

    public static GraphFilter Filter(string mode, bool documentedOnly, bool includeLeads, IEnumerable<string>? layers = null)
    {
        HashSet<string> statuses = documentedOnly ? [RelStatus.Verified] : [RelStatus.Verified, RelStatus.Unverified];
        if (includeLeads) statuses.Add(RelStatus.Proposed);
        HashSet<string>? cats = mode switch
        {
            Biological => ["biological"],
            Family => ["biological", "legal"],
            Social => ["social"],
            Professional => ["professional"],
            Historical => ["historical"],
            _ => null,
        };
        return new GraphFilter
        {
            Statuses = statuses,
            Categories = cats,
            Layers = layers is null ? [EvidenceLayer.Documented] : [.. layers],
            IncludeEntities = mode is Professional or All,
        };
    }
}

/// <summary>
/// Six-degrees PathFinder: breadth-first search for the shortest supported path plus Yen's
/// algorithm for alternative paths. Shared participation in a production/organisation/event is a
/// distinct "shared" link and is never reported as friendship or kinship.
/// </summary>
public sealed class PathFinder(GraphSnapshot g)
{
    public const int MaxBfsNodes = 2_000_000;

    public PathFinderResult Find(string from, string to, string mode, int alternatives = 3)
    {
        if (!g.People.ContainsKey(from) || !g.People.ContainsKey(to))
            return new(from, to, mode, false, "Person not accessible with the current filters.", []);
        var paths = new List<ConnectionPath>();
        var first = Bfs(from, to, [], []);
        if (first is null) return new(from, to, mode, false, RelationshipResult.NoConnection, []);
        paths.Add(ToPath(first));

        // Yen's k-shortest simple paths (unweighted).
        var candidates = new List<List<PathLink>>();
        var accepted = new List<List<PathLink>> { first };
        for (var k = 1; k <= alternatives; k++)
        {
            var prev = accepted[^1];
            for (var i = 0; i < prev.Count; i++)
            {
                var spurNode = i == 0 ? from : prev[i - 1].ToId;
                var root = prev.Take(i).ToList();
                var bannedLinks = new HashSet<string>();
                foreach (var p in accepted.Concat(candidates))
                    if (p.Count > i && SamePrefix(p, root)) bannedLinks.Add(LinkKey(p[i]));
                var bannedNodes = new HashSet<string>(root.Select(l => l.FromId));
                var spur = Bfs(spurNode, to, bannedLinks, bannedNodes);
                if (spur is null) continue;
                var total = root.Concat(spur).ToList();
                if (!accepted.Concat(candidates).Any(p => SameLinks(p, total))) candidates.Add(total);
            }
            if (candidates.Count == 0) break;
            var best = candidates.OrderBy(c => c.Count).First();
            candidates.Remove(best);
            accepted.Add(best);
            paths.Add(ToPath(best));
        }
        var msg = $"Shortest supported connection: {paths[0].Steps} step(s) — {paths[0].Classification}.";
        return new(from, to, mode, true, msg, paths);
    }

    private static string LinkKey(PathLink l) => $"{l.FromId}|{l.ToId}|{l.EdgeId ?? l.EntityId}";
    private static bool SamePrefix(List<PathLink> p, List<PathLink> root) => root.Select(LinkKey).SequenceEqual(p.Take(root.Count).Select(LinkKey));
    private static bool SameLinks(List<PathLink> a, List<PathLink> b) => a.Count == b.Count && a.Select(LinkKey).SequenceEqual(b.Select(LinkKey));

    public IEnumerable<PathLink> Neighbors(string id)
    {
        foreach (var e in g.OutEdges(id)) yield return Link(id, e.To, e, forward: true);
        foreach (var e in g.InEdges(id)) yield return Link(id, e.From, e, forward: false);
        if (g.PersonEntities.TryGetValue(id, out var ents))
            foreach (var (eid, role) in ents)
                if (g.EntityPeople.TryGetValue(eid, out var people))
                    foreach (var (pid, role2) in people)
                        if (pid != id)
                        {
                            var (kind, name) = g.Entities[eid];
                            yield return new PathLink(id, pid, "shared", "shared_" + kind, "shared", $"both took part in {kind} \"{name}\" ({role} / {role2})", RelStatus.Unverified, null, eid);
                        }
    }

    private PathLink Link(string self, string other, Edge e, bool forward)
    {
        var label = e.Type switch
        {
            RelTypes.BiologicalParent => forward ? "biological parent of" : "biological child of",
            RelTypes.AdoptiveParent => forward ? "adoptive parent of" : "adopted child of",
            RelTypes.StepParent => forward ? "stepparent of" : "stepchild of",
            RelTypes.Godparent => forward ? "godparent of" : "godchild of",
            RelTypes.Successor => forward ? "succeeded" : "was succeeded by",
            RelTypes.Directed => forward ? "directed" : "was directed by",
            RelTypes.Produced => forward ? "produced work of" : "had work produced by",
            _ => RelTypes.Catalog.TryGetValue(e.Type, out var m) ? m.Label + " of" : e.Type,
        };
        return new PathLink(self, other, "edge", e.Type, e.Category, label, e.Status, e.Id, null);
    }

    private List<PathLink>? Bfs(string from, string to, HashSet<string> bannedLinks, HashSet<string> bannedNodes)
    {
        if (from == to) return [];
        var prev = new Dictionary<string, PathLink> ();
        var seen = new HashSet<string> { from };
        var q = new Queue<string>();
        q.Enqueue(from);
        while (q.Count > 0 && seen.Count < MaxBfsNodes)
        {
            var cur = q.Dequeue();
            foreach (var link in Neighbors(cur))
            {
                if (seen.Contains(link.ToId) || bannedNodes.Contains(link.ToId) || bannedLinks.Contains(LinkKey(link))) continue;
                seen.Add(link.ToId);
                prev[link.ToId] = link;
                if (link.ToId == to)
                {
                    var path = new List<PathLink>();
                    var n = to;
                    while (n != from) { var l = prev[n]; path.Add(l); n = l.FromId; }
                    path.Reverse();
                    return path;
                }
                q.Enqueue(link.ToId);
            }
        }
        return null;
    }

    private ConnectionPath ToPath(List<PathLink> links)
    {
        var ids = new List<string> { links.Count > 0 ? links[0].FromId : "" };
        ids.AddRange(links.Select(l => l.ToId));
        var cats = links.Select(l => l.Category).Distinct().ToList();
        var classification = cats.All(c => c == "biological") ? "genealogical (blood) connection"
            : cats.All(c => c is "biological" or "legal") ? "family connection (includes marriage/legal links)"
            : cats.All(c => c is "professional" or "shared") ? "professional / shared-work connection — not a family or personal relationship"
            : cats.All(c => c == "social") ? "social connection"
            : cats.All(c => c == "historical") ? "historical connection"
            : "mixed connection (" + string.Join(", ", cats) + ") — not a blood relationship";
        return new ConnectionPath(links.Count, ids, ids.Select(g.Name).ToList(), links, classification, links.Any(l => l.Status != RelStatus.Verified));
    }
}
