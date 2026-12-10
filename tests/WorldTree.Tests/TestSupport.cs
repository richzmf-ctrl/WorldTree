using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using WorldTree.Core;
using WorldTree.Core.Domain;

namespace WorldTree.Tests;

/// <summary>Creates an isolated data directory + app per test. All data here is synthetic test fixture data.</summary>
public sealed class TestEnv : IDisposable
{
    public string Dir { get; } = Directory.CreateTempSubdirectory("wft-test-").FullName;
    public WorldTreeApp App { get; private set; }
    public FakeWikidata? Fake { get; }

    public TestEnv(bool withFakeWikidata = false)
    {
        Fake = withFakeWikidata ? new FakeWikidata() : null;
        App = new WorldTreeApp(new AppPaths(Dir), Fake);
        App.Wikidata.MinInterval = TimeSpan.Zero;
    }

    /// <summary>Simulates closing and restarting the application on the same data directory.</summary>
    public WorldTreeApp Restart()
    {
        App.Dispose();
        App = new WorldTreeApp(new AppPaths(Dir), Fake);
        App.Wikidata.MinInterval = TimeSpan.Zero;
        return App;
    }

    public static string Fixture(string name) => Path.Combine(AppContext.BaseDirectory, "Fixtures", name);

    public Dictionary<string, string> ImportFamily()
    {
        var r = App.ImportGedcom(Fixture("fixture-family-5.5.1.ged"), fixture: true);
        return r.XrefToPerson;
    }

    public Person P(string name, string sex = "U", int? born = null, int? died = null, string category = PersonCategory.Private, string layer = EvidenceLayer.Documented, bool living = false) =>
        App.Store.AddPerson(new Person { DisplayName = name, Sex = sex, BirthYear = born, DeathYear = died, Category = category, Layer = layer, IsLiving = living, IsTestFixture = true, Visibility = Visibilities.Public });

    public void Parent(Person parent, Person child, string status = RelStatus.Verified, string type = RelTypes.BiologicalParent, string layer = EvidenceLayer.Documented) =>
        App.Store.AddRelationship(new Relationship { FromId = parent.Id, ToId = child.Id, Type = type, Category = RelTypes.CategoryOf(type), Status = status, Layer = layer });

    public void Link(Person a, Person b, string type, string status = RelStatus.Verified) =>
        App.Store.AddRelationship(new Relationship { FromId = a.Id, ToId = b.Id, Type = type, Category = RelTypes.CategoryOf(type), Status = status });

    public void Dispose()
    {
        App.Dispose();
        Microsoft.Data.Sqlite.SqliteConnection.ClearAllPools();
        try { Directory.Delete(Dir, true); } catch { }
    }
}

/// <summary>
/// Offline stand-in for the Wikidata API with a tiny SYNTHETIC world (Q9000xxx ids do not refer to real items).
/// Lets the research engine be tested deterministically; a separate live test hits the real service.
/// </summary>
public sealed class FakeWikidata : HttpMessageHandler
{
    public int Requests;
    public bool FailNext;
    public readonly Dictionary<string, JsonObject> Entities = new();
    public readonly Dictionary<string, List<(string Key, string Label, int Sitelinks)>> Descendants = new();

    public FakeWikidata()
    {
        Add("Q9000010", "Walter Fixture", "M", "+1890-05-01T00:00:00Z", "+1960-01-01T00:00:00Z", 0, father: "Q9000011");
        Add("Q9000011", "Old Fixture", "M", "+1860-00-00T00:00:00Z", "+1930-00-00T00:00:00Z", 1, father: "Q9000012");
        Add("Q9000012", "Ancient Fixture", "M", "+1830-00-00T00:00:00Z", "+1900-00-00T00:00:00Z", 4, children: ["Q9000011", "Q9000021"]);
        Add("Q9000021", "Middle Daughter", "F", "+1865-00-00T00:00:00Z", "+1940-00-00T00:00:00Z", 0, father: "Q9000012");
        Add("Q9000020", "Famous Star", "F", "+1890-00-00T00:00:00Z", "+1970-00-00T00:00:00Z", 50, mother: "Q9000021");
        Add("Q9000030", "Living Private Kid", "M", "+2015-00-00T00:00:00Z", null, 0, father: "Q9000020");
        Descendants["Q9000012"] = [("Q9000020", "Famous Star", 50)];
    }

    public void Add(string q, string label, string sex, string? birth, string? death, int sitelinks, string? father = null, string? mother = null, string[]? children = null)
    {
        var claims = new JsonObject
        {
            ["P31"] = new JsonArray(Item("Q5")),
            ["P21"] = new JsonArray(Item(sex == "M" ? "Q6581097" : "Q6581072")),
        };
        if (birth is not null) claims["P569"] = new JsonArray(Time(birth));
        if (death is not null) claims["P570"] = new JsonArray(Time(death));
        if (father is not null) claims["P22"] = new JsonArray(Item(father));
        if (mother is not null) claims["P25"] = new JsonArray(Item(mother));
        if (children is not null) claims["P40"] = new JsonArray(children.Select(c => (JsonNode)Item(c)).ToArray());
        var sl = new JsonObject();
        for (var i = 0; i < sitelinks; i++) sl[$"wiki{i}"] = new JsonObject { ["title"] = label };
        Entities[q] = new JsonObject
        {
            ["id"] = q, ["labels"] = new JsonObject { ["en"] = new JsonObject { ["value"] = label } },
            ["descriptions"] = new JsonObject { ["en"] = new JsonObject { ["value"] = "synthetic test fixture person" } },
            ["claims"] = claims, ["sitelinks"] = sl,
        };
    }

    private static JsonObject Item(string q) => new() { ["rank"] = "normal", ["mainsnak"] = new JsonObject { ["datavalue"] = new JsonObject { ["value"] = new JsonObject { ["id"] = q } } } };
    private static JsonObject Time(string t) => new() { ["rank"] = "normal", ["mainsnak"] = new JsonObject { ["datavalue"] = new JsonObject { ["value"] = new JsonObject { ["time"] = t } } } };

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Interlocked.Increment(ref Requests);
        if (FailNext) { FailNext = false; return Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable)); }
        var q = System.Web.HttpUtility.ParseQueryString(request.RequestUri!.Query);
        JsonNode body;
        if (request.RequestUri.AbsolutePath.EndsWith("sparql"))
        {
            var query = q["query"]!;
            var anc = Descendants.Keys.FirstOrDefault(k => query.Contains("wd:" + k + " ."));
            var rows = new JsonArray();
            if (anc is not null)
                foreach (var (k, l, s) in Descendants[anc])
                    rows.Add(new JsonObject { ["item"] = new JsonObject { ["value"] = "http://www.wikidata.org/entity/" + k }, ["itemLabel"] = new JsonObject { ["value"] = l }, ["sitelinks"] = new JsonObject { ["value"] = s.ToString() } });
            body = new JsonObject { ["results"] = new JsonObject { ["bindings"] = rows } };
        }
        else if (q["action"] == "wbsearchentities")
        {
            var term = q["search"]!.ToLowerInvariant();
            body = new JsonObject { ["search"] = new JsonArray(Entities.Where(e => e.Value["labels"]!["en"]!["value"]!.GetValue<string>().ToLowerInvariant().Contains(term))
                .Select(e => (JsonNode)new JsonObject { ["id"] = e.Key, ["label"] = e.Value["labels"]!["en"]!["value"]!.GetValue<string>() }).ToArray()) };
        }
        else
        {
            var ents = new JsonObject();
            foreach (var id in q["ids"]!.Split('|'))
                ents[id] = Entities.TryGetValue(id, out var e) ? e.DeepClone() : new JsonObject { ["id"] = id, ["missing"] = "" };
            body = new JsonObject { ["entities"] = ents };
        }
        return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json") });
    }
}
