using System.Net;
using System.Text.Json.Nodes;
using WorldTree.Core.Domain;

namespace WorldTree.Core.Research;

/// <summary>What a source permits, checked before every automated request.</summary>
public sealed record SourceCapability(string Name, string Category, bool AutomatedAccessAllowed, bool Implemented, bool RequiresAuthorization, string Terms, string Notes);

public static class SourceRegistry
{
    /// <summary>Honest capability table. Only sources with documented machine access are automated.</summary>
    public static readonly List<SourceCapability> All =
    [
        new("wikidata", "database", true, true, false, "CC0 data; Wikimedia API etiquette (descriptive User-Agent, rate limiting, Retry-After/maxlag backoff).", "Implemented: entity fetch, search, SPARQL (descendants, filmography)."),
        new("wikipedia", "tertiary", true, false, false, "CC BY-SA; MediaWiki API.", "Planned: summaries for profile overviews (attribution required)."),
        new("familysearch", "original_record", false, false, true, "Requires an approved FamilySearch developer key and user OAuth.", "Not automated in V0.1.0. Import a GEDCOM exported from FamilySearch instead."),
        new("wikitree", "user_tree", false, false, true, "WikiTree API access is limited; respect their terms.", "Not automated in V0.1.0. GEDCOM import supported."),
        new("geni", "user_tree", false, false, true, "Requires Geni API app registration + OAuth.", "Not automated in V0.1.0."),
        new("ancestry", "user_tree", false, false, true, "No public API; automated extraction is not permitted.", "Export a GEDCOM from Ancestry and import it."),
        new("ethnicelebs", "tertiary", false, false, false, "No documented API; automated scraping not assumed permitted.", "Use manually as a research lead; not a confirmation source."),
        new("local_documents", "original_record", true, true, false, "User-supplied files the user is authorized to analyze.", "Implemented via the JARVIS VISION worker (OCR/PDF/audio)."),
        new("gedcom", "user_tree", true, true, false, "User-supplied GEDCOM files.", "Implemented (5.5 / 5.5.1 / 7.0)."),
    ];

    public static SourceCapability? Get(string name) => All.FirstOrDefault(s => s.Name == name);
}

/// <summary>A person record as returned by an external source.</summary>
public sealed record ExternalPerson
{
    public required string Key { get; init; }                 // e.g. Q9682
    public required string Name { get; init; }
    public List<string> Aliases { get; init; } = [];
    public string? Description { get; init; }
    public string Sex { get; init; } = "U";
    public string? BirthDate { get; init; }
    public string? DeathDate { get; init; }
    public string? BirthPlaceKey { get; init; }
    public string? Occupation { get; init; }
    public bool IsHuman { get; init; }
    public string Layer { get; init; } = EvidenceLayer.Documented;
    public int Sitelinks { get; init; }
    public List<ExternalLink> Links { get; init; } = [];
    public List<ExternalParticipation> Participations { get; init; } = [];
    public string Url => $"https://www.wikidata.org/wiki/{Key}";
}

public sealed record ExternalLink(string Property, string TargetKey, string Type, string? Detail, string? Start, string? End);
public sealed record ExternalParticipation(string EntityKey, string EntityKind, string Role);

/// <summary>Minimal Wikidata client (Wikibase REST/Action API + SPARQL). Treats all fetched text as untrusted data.</summary>
public sealed class WikidataClient
{
    private readonly HttpClient _http;
    private readonly SemaphoreSlim _rate = new(1, 1);
    private DateTime _last = DateTime.MinValue;
    public TimeSpan MinInterval { get; set; } = TimeSpan.FromMilliseconds(250);
    public string ApiBase { get; init; } = "https://www.wikidata.org/w/api.php";
    public string SparqlBase { get; init; } = "https://query.wikidata.org/sparql";

    public const string UserAgent = "WorldFamilyTree/0.1.0 (ZMF Technologies; https://github.com/richzmf-ctrl/worldtree) dotnet-HttpClient";

    public WikidataClient(HttpClient? http = null)
    {
        _http = http ?? new HttpClient(new SocketsHttpHandler { AutomaticDecompression = DecompressionMethods.All, PooledConnectionLifetime = TimeSpan.FromMinutes(5) });
        _http.Timeout = TimeSpan.FromSeconds(60);
        if (!_http.DefaultRequestHeaders.UserAgent.Any()) _http.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent", UserAgent);
    }

    /// <summary>Wikimedia etiquette: when replication lag exceeds maxlag the API asks clients to back off and retry.
    /// We honour Retry-After (capped) up to <see cref="MaxLagRetries"/> times before reporting a transient failure.</summary>
    public int MaxLagRetries { get; init; } = 4;

    private async Task<JsonNode> GetJson(string url, CancellationToken ct)
    {
        for (var attempt = 0; ; attempt++)
        {
            await _rate.WaitAsync(ct);
            try
            {
                var wait = MinInterval - (DateTime.UtcNow - _last);
                if (wait > TimeSpan.Zero) await Task.Delay(wait, ct);
                _last = DateTime.UtcNow;
            }
            finally { _rate.Release(); }
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            req.Headers.Accept.ParseAdd("application/json");
            req.Headers.Accept.ParseAdd("application/sparql-results+json");
            using var res = await _http.SendAsync(req, ct);
            if (res.StatusCode == HttpStatusCode.TooManyRequests || (int)res.StatusCode >= 500)
                throw new TransientSourceException($"Wikidata returned {(int)res.StatusCode}", res.Headers.RetryAfter?.Delta);
            res.EnsureSuccessStatusCode();
            var body = await res.Content.ReadAsStringAsync(ct);
            var node = JsonNode.Parse(body) ?? throw new InvalidDataException("Empty response");
            if (node["error"]?["code"]?.GetValue<string>() != "maxlag") return node;
            var retryAfter = res.Headers.RetryAfter?.Delta ?? TimeSpan.FromSeconds(5);
            if (attempt >= MaxLagRetries) throw new TransientSourceException($"Wikidata maxlag (replication lag {node["error"]?["lag"]?.ToString() ?? "?"}s)", retryAfter);
            await Task.Delay(retryAfter > TimeSpan.FromSeconds(15) ? TimeSpan.FromSeconds(15) : retryAfter, ct);
        }
    }

    public async Task<List<(string Key, string Label, string? Description)>> SearchAsync(string text, int limit = 10, CancellationToken ct = default)
    {
        var url = $"{ApiBase}?action=wbsearchentities&format=json&language=en&type=item&limit={limit}&search={Uri.EscapeDataString(text)}";
        var j = await GetJson(url, ct);
        return (j["search"]?.AsArray() ?? []).Select(x => (x!["id"]!.GetValue<string>(), x["label"]?.GetValue<string>() ?? "", x["description"]?.GetValue<string>())).ToList();
    }

    /// <summary>Fetches up to 50 entities in one call.</summary>
    public async Task<Dictionary<string, ExternalPerson>> GetEntitiesAsync(IEnumerable<string> keys, CancellationToken ct = default)
    {
        var result = new Dictionary<string, ExternalPerson>();
        foreach (var chunk in keys.Distinct().Chunk(50))
        {
            var url = $"{ApiBase}?action=wbgetentities&format=json&languages=en&props=labels|aliases|descriptions|claims|sitelinks&ids={string.Join("|", chunk)}";
            var j = await GetJson(url, ct);
            foreach (var (k, v) in j["entities"]?.AsObject() ?? [])
                if (v is not null && v["missing"] is null) result[k] = ParseEntity(k, v);
        }
        return result;
    }

    public async Task<Dictionary<string, string>> LabelsAsync(IEnumerable<string> keys, CancellationToken ct = default)
    {
        var res = new Dictionary<string, string>();
        foreach (var chunk in keys.Distinct().Chunk(50))
        {
            var j = await GetJson($"{ApiBase}?action=wbgetentities&format=json&languages=en&props=labels&ids={string.Join("|", chunk)}", ct);
            foreach (var (k, v) in j["entities"]?.AsObject() ?? [])
                res[k] = v?["labels"]?["en"]?["value"]?.GetValue<string>() ?? k;
        }
        return res;
    }

    public async Task<List<(string Key, string Label, int Sitelinks)>> SparqlPeopleAsync(string query, CancellationToken ct = default)
    {
        var j = await GetJson($"{SparqlBase}?format=json&query={Uri.EscapeDataString(query)}", ct);
        var list = new List<(string, string, int)>();
        foreach (var b in j["results"]?["bindings"]?.AsArray() ?? [])
        {
            var uri = b?["item"]?["value"]?.GetValue<string>();
            if (uri is null) continue;
            var key = uri[(uri.LastIndexOf('/') + 1)..];
            var label = b?["itemLabel"]?["value"]?.GetValue<string>() ?? key;
            var sl = int.TryParse(b?["sitelinks"]?["value"]?.GetValue<string>(), out var n) ? n : 0;
            list.Add((key, label, sl));
        }
        return list;
    }

    /// <summary>Famous (≥ minSitelinks) descendants of an ancestor via transitive father/mother paths.</summary>
    public Task<List<(string Key, string Label, int Sitelinks)>> FamousDescendantsAsync(string ancestorKey, int minSitelinks = 20, int limit = 40, CancellationToken ct = default) =>
        SparqlPeopleAsync($$"""
            SELECT ?item ?itemLabel ?sitelinks WHERE {
              ?item (wdt:P22|wdt:P25)+ wd:{{ancestorKey}} .
              ?item wikibase:sitelinks ?sitelinks .
              FILTER(?sitelinks >= {{minSitelinks}})
              SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
            } ORDER BY DESC(?sitelinks) LIMIT {{limit}}
            """, ct);

    /// <summary>Productions where the person is a credited cast member or director.</summary>
    public Task<List<(string Key, string Label, int Sitelinks)>> FilmographyAsync(string personKey, int limit = 60, CancellationToken ct = default) =>
        SparqlPeopleAsync($$"""
            SELECT ?item ?itemLabel ?sitelinks WHERE {
              { ?item wdt:P161 wd:{{personKey}} } UNION { ?item wdt:P57 wd:{{personKey}} } UNION { ?item wdt:P162 wd:{{personKey}} }
              ?item wikibase:sitelinks ?sitelinks .
              SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
            } ORDER BY DESC(?sitelinks) LIMIT {{limit}}
            """, ct);

    private static readonly Dictionary<string, string> LayerByClass = new()
    {
        ["Q5"] = EvidenceLayer.Documented,
        ["Q15632617"] = EvidenceLayer.Fictional,      // fictional human
        ["Q95074"] = EvidenceLayer.Fictional,         // fictional character
        ["Q4271324"] = EvidenceLayer.Mythological,    // mythical character
        ["Q22988604"] = EvidenceLayer.Mythological,   // mythological Greek character
        ["Q178885"] = EvidenceLayer.Mythological,     // deity
        ["Q20643955"] = EvidenceLayer.Traditional,    // human biblical figure
        ["Q21070568"] = EvidenceLayer.Legendary,      // human who may be fictional
        ["Q13002315"] = EvidenceLayer.Legendary,      // legendary figure
    };

    public static ExternalPerson ParseEntity(string key, JsonNode e)
    {
        var claims = e["claims"]?.AsObject();
        IEnumerable<JsonNode> Stmts(string p) => (claims?[p]?.AsArray() ?? []).OfType<JsonNode>().Where(s => s["rank"]?.GetValue<string>() != "deprecated");
        string? Item(JsonNode s) => s["mainsnak"]?["datavalue"]?["value"]?["id"]?.GetValue<string>();
        string? Time(JsonNode s) => s["mainsnak"]?["datavalue"]?["value"]?["time"]?.GetValue<string>();
        string? QualItem(JsonNode s, string q) => s["qualifiers"]?[q]?.AsArray().FirstOrDefault()?["datavalue"]?["value"]?["id"]?.GetValue<string>();
        string? QualTime(JsonNode s, string q) => s["qualifiers"]?[q]?.AsArray().FirstOrDefault()?["datavalue"]?["value"]?["time"]?.GetValue<string>();

        var classes = Stmts("P31").Select(Item).OfType<string>().ToList();
        var layer = classes.Select(c => LayerByClass.GetValueOrDefault(c)).FirstOrDefault(l => l is not null && l != EvidenceLayer.Documented)
                    ?? (classes.Contains("Q5") ? EvidenceLayer.Documented : EvidenceLayer.Documented);
        var links = new List<ExternalLink>();
        foreach (var s in Stmts("P22")) if (Item(s) is { } k) links.Add(new("P22", k, QualItem(s, "P1039") is null ? RelTypes.BiologicalParent : RelTypes.AdoptiveParent, "father", null, null));
        foreach (var s in Stmts("P25")) if (Item(s) is { } k) links.Add(new("P25", k, QualItem(s, "P1039") is null ? RelTypes.BiologicalParent : RelTypes.AdoptiveParent, "mother", null, null));
        foreach (var s in Stmts("P40")) if (Item(s) is { } k) links.Add(new("P40", k, RelTypes.BiologicalParent, "child", null, null));
        foreach (var s in Stmts("P26"))
            if (Item(s) is { } k)
            {
                var endCause = QualItem(s, "P1534");
                var divorced = endCause is "Q93190" or "Q1052858"; // divorce, annulment
                links.Add(new("P26", k, divorced ? RelTypes.FormerSpouse : RelTypes.Spouse, null, Clean(QualTime(s, "P580")), Clean(QualTime(s, "P582"))));
            }
        foreach (var s in Stmts("P3373")) if (Item(s) is { } k) links.Add(new("P3373", k, RelTypes.Sibling, null, null, null));
        foreach (var s in Stmts("P1038")) if (Item(s) is { } k) links.Add(new("P1038", k, RelTypes.DocumentedRelative, QualItem(s, "P1039"), null, null));
        foreach (var s in Stmts("P1327")) if (Item(s) is { } k) links.Add(new("P1327", k, RelTypes.Coworker, "professional partner", null, null));
        foreach (var s in Stmts("P1066")) if (Item(s) is { } k) links.Add(new("P1066", k, RelTypes.HistoricalAssociate, "student of", null, null));
        foreach (var s in Stmts("P39"))
        {   // position held: predecessor/successor qualifiers form succession edges
            if (QualItem(s, "P1365") is { } pred) links.Add(new("P39/P1365", pred, RelTypes.Successor, "predecessor in " + Item(s), Clean(QualTime(s, "P580")), null));
            if (QualItem(s, "P1366") is { } succ) links.Add(new("P39/P1366", succ, RelTypes.Successor, "successor in " + Item(s), null, Clean(QualTime(s, "P582"))));
        }
        var parts = new List<ExternalParticipation>();
        foreach (var s in Stmts("P69")) if (Item(s) is { } k) parts.Add(new(k, "school", "student"));
        foreach (var s in Stmts("P108")) if (Item(s) is { } k) parts.Add(new(k, "organization", "employee"));
        foreach (var s in Stmts("P463")) if (Item(s) is { } k) parts.Add(new(k, "organization", "member"));
        foreach (var s in Stmts("P54")) if (Item(s) is { } k) parts.Add(new(k, "organization", "team member"));
        foreach (var s in Stmts("P1344")) if (Item(s) is { } k) parts.Add(new(k, "event", "participant"));

        var sex = Stmts("P21").Select(Item).FirstOrDefault() switch { "Q6581097" => "M", "Q6581072" => "F", null => "U", _ => "X" };
        return new ExternalPerson
        {
            Key = key,
            Name = e["labels"]?["en"]?["value"]?.GetValue<string>() ?? e["labels"]?.AsObject().FirstOrDefault().Value?["value"]?.GetValue<string>() ?? key,
            Aliases = (e["aliases"]?["en"]?.AsArray() ?? []).Select(a => a?["value"]?.GetValue<string>()).OfType<string>().Take(10).ToList(),
            Description = e["descriptions"]?["en"]?["value"]?.GetValue<string>(),
            Sex = sex,
            BirthDate = Clean(Stmts("P569").Select(Time).FirstOrDefault()),
            DeathDate = Clean(Stmts("P570").Select(Time).FirstOrDefault()),
            IsHuman = classes.Contains("Q5") || layer != EvidenceLayer.Documented,
            Layer = layer,
            Sitelinks = e["sitelinks"]?.AsObject().Count ?? 0,
            Links = links,
            Participations = parts,
        };
    }

    /// <summary>"+1926-04-21T00:00:00Z" → "1926-04-21"; "-0069-00-00..." → "69 BC".</summary>
    public static string? Clean(string? t)
    {
        if (string.IsNullOrEmpty(t)) return null;
        var bc = t.StartsWith('-');
        var s = t.TrimStart('+', '-');
        var datePart = s.Split('T')[0];
        var bits = datePart.Split('-');
        if (bits.Length < 3) return datePart;
        var y = bits[0].TrimStart('0'); if (y.Length == 0) y = "0";
        var res = bits[1] == "00" ? y : bits[2] == "00" ? $"{y}-{bits[1]}" : $"{y}-{bits[1]}-{bits[2]}";
        return bc ? $"{y} BC" : res;
    }
}

public sealed class TransientSourceException(string message, TimeSpan? retryAfter = null) : Exception(message)
{
    public TimeSpan? RetryAfter { get; } = retryAfter;
}
