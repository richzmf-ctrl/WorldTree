using WorldTree.Core.Data;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Graph;

public sealed record Edge(string Id, string From, string To, string Type, string Category, string Status, string Layer);

public sealed class GraphFilter
{
    /// <summary>Statuses whose edges may be traversed. Proposed (un-reviewed AI findings) and disputed are excluded by default.</summary>
    public HashSet<string> Statuses { get; init; } = [RelStatus.Verified, RelStatus.Unverified];
    /// <summary>Evidence layers that may be traversed. Mythology/legend never mixes into documented ancestry unless asked.</summary>
    public HashSet<string> Layers { get; init; } = [EvidenceLayer.Documented];
    public HashSet<string>? Categories { get; init; }
    public bool IncludeEntities { get; init; } = true;

    public static GraphFilter Documented() => new();
    public static GraphFilter WithLeads() => new() { Statuses = [RelStatus.Verified, RelStatus.Unverified, RelStatus.Proposed] };
    public static GraphFilter AllLayers() => new() { Layers = [.. EvidenceLayer.All] };
}

/// <summary>
/// Immutable in-memory adjacency built from the indexed edge table. All relationship maths and
/// graph searches run here — the language model is never asked to invent a chain.
/// </summary>
public sealed class GraphSnapshot
{
    public Dictionary<string, PersonNode> People { get; } = [];
    public Dictionary<string, List<Edge>> Out { get; } = [];
    public Dictionary<string, List<Edge>> In { get; } = [];
    public Dictionary<string, List<(string EntityId, string Role)>> PersonEntities { get; } = [];
    public Dictionary<string, List<(string PersonId, string Role)>> EntityPeople { get; } = [];
    public Dictionary<string, (string Kind, string Name)> Entities { get; } = [];
    public GraphFilter Filter { get; }

    public sealed record PersonNode(string Id, string Name, string Sex, string Category, string Layer, int? BirthYear, int? DeathYear, string Visibility, bool IsLiving, bool IsMinor);

    private GraphSnapshot(GraphFilter f) => Filter = f;

    public static GraphSnapshot Load(Database db, GraphFilter? filter = null)
    {
        var f = filter ?? GraphFilter.Documented();
        var g = new GraphSnapshot(f);
        using var c = db.Open();
        foreach (var p in Database.Query(c, "SELECT id,display_name,sex,category,layer,birth_year,death_year,visibility,is_living,is_minor FROM persons WHERE merged_into IS NULL", null,
                     r => new PersonNode(r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), r.GetString(4),
                         r.IsDBNull(5) ? null : r.GetInt32(5), r.IsDBNull(6) ? null : r.GetInt32(6), r.GetString(7), r.GetInt32(8) == 1, r.GetInt32(9) == 1)))
            g.People[p.Id] = p;
        foreach (var e in Database.Query(c, "SELECT id,from_id,to_id,type,category,status,layer FROM relationships", null,
                     r => new Edge(r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), r.GetString(4), r.GetString(5), r.GetString(6))))
        {
            if (!f.Statuses.Contains(e.Status) || !f.Layers.Contains(e.Layer)) continue;
            if (f.Categories is not null && !f.Categories.Contains(e.Category)) continue;
            if (!g.People.ContainsKey(e.From) || !g.People.ContainsKey(e.To)) continue;
            Add(g.Out, e.From, e);
            Add(g.In, e.To, e);
        }
        if (f.IncludeEntities)
        {
            foreach (var (id, kind, name) in Database.Query(c, "SELECT id,kind,name FROM entities", null, r => (r.GetString(0), r.GetString(1), r.GetString(2))))
                g.Entities[id] = (kind, name);
            foreach (var (pid, eid, role, status) in Database.Query(c, "SELECT person_id,entity_id,role,status FROM participations", null, r => (r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3))))
            {
                if (!f.Statuses.Contains(status) || !g.People.ContainsKey(pid)) continue;
                AddL(g.PersonEntities, pid, (eid, role));
                AddL(g.EntityPeople, eid, (pid, role));
            }
        }
        return g;
    }

    private static void Add(Dictionary<string, List<Edge>> d, string k, Edge e) { if (!d.TryGetValue(k, out var l)) d[k] = l = []; l.Add(e); }
    private static void AddL<T>(Dictionary<string, List<T>> d, string k, T v) { if (!d.TryGetValue(k, out var l)) d[k] = l = []; l.Add(v); }

    public IEnumerable<Edge> OutEdges(string id) => Out.TryGetValue(id, out var l) ? l : [];
    public IEnumerable<Edge> InEdges(string id) => In.TryGetValue(id, out var l) ? l : [];

    /// <summary>Parents of <paramref name="child"/> via the allowed parent edge types.</summary>
    public IEnumerable<(string Parent, Edge Edge)> Parents(string child, ISet<string> parentTypes) =>
        InEdges(child).Where(e => parentTypes.Contains(e.Type)).Select(e => (e.From, e));

    public IEnumerable<(string Child, Edge Edge)> Children(string parent, ISet<string> parentTypes) =>
        OutEdges(parent).Where(e => parentTypes.Contains(e.Type)).Select(e => (e.To, e));

    public IEnumerable<(string Other, Edge Edge)> Undirected(string id, string type) =>
        OutEdges(id).Where(e => e.Type == type).Select(e => (e.To, e)).Concat(InEdges(id).Where(e => e.Type == type).Select(e => (e.From, e)));

    public string Name(string id) => People.TryGetValue(id, out var p) ? p.Name : "(unknown)";
    public string Sex(string id) => People.TryGetValue(id, out var p) ? p.Sex : "U";
}
