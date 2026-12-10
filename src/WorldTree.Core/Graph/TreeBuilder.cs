using WorldTree.Core.Domain;

namespace WorldTree.Core.Graph;

public sealed record GraphNode(string Id, string Name, string Sex, string Category, string Layer, int? BirthYear, int? DeathYear, int Generation, bool IsEntity = false, string? EntityKind = null);
public sealed record GraphLink(string From, string To, string Type, string Category, string Status, string? Label);
public sealed record GraphView(string FocusId, List<GraphNode> Nodes, List<GraphLink> Links, bool Truncated);

/// <summary>Builds bounded, progressively-loadable views of the graph for the explorers (never the whole database).</summary>
public static class TreeBuilder
{
    private static readonly HashSet<string> Bio = [RelTypes.BiologicalParent, RelTypes.AdoptiveParent];

    /// <summary>Genealogy view: ancestors up to <paramref name="up"/> generations, descendants down to <paramref name="down"/>, plus spouses.</summary>
    public static GraphView Build(GraphSnapshot g, string focus, int up, int down, Func<string, bool>? visible = null, int maxNodes = 1500)
    {
        visible ??= _ => true;
        var gen = new Dictionary<string, int> { [focus] = 0 };
        var links = new List<GraphLink>();
        var q = new Queue<string>(); q.Enqueue(focus);
        while (q.Count > 0 && gen.Count < maxNodes)
        {
            var cur = q.Dequeue();
            if (gen[cur] > -up)
                foreach (var (p, e) in g.Parents(cur, Bio))
                {
                    if (!visible(p)) continue;
                    links.Add(new(p, cur, e.Type, e.Category, e.Status, null));
                    if (gen.TryAdd(p, gen[cur] - 1)) q.Enqueue(p);
                }
        }
        q.Enqueue(focus);
        var downSeen = new HashSet<string> { focus };
        while (q.Count > 0 && gen.Count < maxNodes)
        {
            var cur = q.Dequeue();
            if (gen[cur] < down)
                foreach (var (c, e) in g.Children(cur, Bio))
                {
                    if (!visible(c)) continue;
                    links.Add(new(cur, c, e.Type, e.Category, e.Status, null));
                    gen.TryAdd(c, gen[cur] + 1);
                    if (downSeen.Add(c)) q.Enqueue(c);
                }
        }
        foreach (var id in gen.Keys.ToList())
            foreach (var t in new[] { RelTypes.Spouse, RelTypes.FormerSpouse })
                foreach (var (s, e) in g.Undirected(id, t))
                {
                    if (!visible(s)) continue;
                    if (gen.TryAdd(s, gen[id])) { }
                    links.Add(new(e.From, e.To, e.Type, e.Category, e.Status, null));
                }
        var nodes = gen.Select(kv => Node(g, kv.Key, kv.Value)).ToList();
        return new GraphView(focus, nodes, links.DistinctBy(l => (l.From, l.To, l.Type)).ToList(), gen.Count >= maxNodes);
    }

    /// <summary>World-graph neighbourhood: BFS over every eligible edge type and shared entities, capped for progressive loading.</summary>
    public static GraphView Neighborhood(GraphSnapshot g, string focus, int depth, int maxNodes, Func<string, bool>? visible = null)
    {
        visible ??= _ => true;
        var dist = new Dictionary<string, int> { [focus] = 0 };
        var nodes = new List<GraphNode> { Node(g, focus, 0) };
        var links = new List<GraphLink>();
        var entityNodes = new HashSet<string>();
        var q = new Queue<string>(); q.Enqueue(focus);
        var truncated = false;
        while (q.Count > 0)
        {
            var cur = q.Dequeue();
            if (dist[cur] >= depth) continue;
            foreach (var e in g.OutEdges(cur).Concat(g.InEdges(cur)))
            {
                var other = e.From == cur ? e.To : e.From;
                if (!visible(other)) continue;
                links.Add(new(e.From, e.To, e.Type, e.Category, e.Status, RelTypes.Catalog.TryGetValue(e.Type, out var m) ? m.Label : e.Type));
                if (dist.ContainsKey(other)) continue;
                if (dist.Count >= maxNodes) { truncated = true; continue; }
                dist[other] = dist[cur] + 1; nodes.Add(Node(g, other, dist[other])); q.Enqueue(other);
            }
            if (g.PersonEntities.TryGetValue(cur, out var ents))
                foreach (var (eid, role) in ents)
                {
                    var (kind, name) = g.Entities[eid];
                    if (entityNodes.Add(eid)) nodes.Add(new GraphNode(eid, name, "U", kind, EvidenceLayer.Documented, null, null, dist[cur] + 1, true, kind));
                    links.Add(new(cur, eid, "participation", "shared", RelStatus.Unverified, role));
                    foreach (var (pid, role2) in g.EntityPeople.GetValueOrDefault(eid) ?? [])
                    {
                        if (pid == cur || !visible(pid)) continue;
                        links.Add(new(pid, eid, "participation", "shared", RelStatus.Unverified, role2));
                        if (dist.ContainsKey(pid)) continue;
                        if (dist.Count >= maxNodes) { truncated = true; continue; }
                        dist[pid] = dist[cur] + 2; nodes.Add(Node(g, pid, dist[pid])); q.Enqueue(pid);
                    }
                }
        }
        return new GraphView(focus, nodes, links.DistinctBy(l => (l.From, l.To, l.Type)).ToList(), truncated);
    }

    private static GraphNode Node(GraphSnapshot g, string id, int gen)
    {
        var p = g.People[id];
        return new GraphNode(id, p.Name, p.Sex, p.Category, p.Layer, p.BirthYear, p.DeathYear, gen);
    }
}
