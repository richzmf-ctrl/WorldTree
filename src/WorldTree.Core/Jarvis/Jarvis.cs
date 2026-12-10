using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;
using WorldTree.Core.Graph;
using WorldTree.Core.Identity;
using WorldTree.Core.Research;
using WorldTree.Core.Security;

namespace WorldTree.Core.Jarvis;

public sealed record Department(string Code, string Name, string Role, string[] Tools);

/// <summary>The twenty JARVIS departments: functional roles sharing a small set of local models and deterministic tools.</summary>
public static class Departments
{
    public static readonly Department[] All =
    [
        new("CORE", "Central reasoning", "Plans assignments, selects tools, coordinates departments.", ["planner", "memory", "ollama"]),
        new("VISION", "Visual intelligence", "Images, scanned documents, PDFs, video frames (OCR + layout + optional local VLM).", ["ai-worker:/analyze"]),
        new("AUDITION", "Audio", "Transcribes permitted audio with timestamps (whisper.cpp / faster-whisper / PocketSphinx).", ["ai-worker:/analyze"]),
        new("MEDIA", "Media research", "Permitted interviews/podcasts/documentaries → explicit statements → leads.", ["media-service", "statement-extractor"]),
        new("ANCESTRY", "Biological genealogy", "Parent/child/spouse research and GEDCOM lineage.", ["research-engine", "gedcom"]),
        new("IDENTITY", "Identity resolution", "Duplicate detection, reversible merges, external identifier linking.", ["identity-core"]),
        new("HOLLYWOOD", "Film & TV", "Credits and productions as separate entities (never friendships).", ["wikidata:filmography"]),
        new("MUSIC", "Music", "Bands, labels and documented collaborations.", ["wikidata:P463", "wikidata:P1327"]),
        new("SOCIAL", "Authorized social", "User's own exported follower/following data; mutual follows; consented links.", ["social-center"]),
        new("HISTORY", "History", "Historical individuals, events and associations.", ["wikidata"]),
        new("ROYAL", "Royalty", "Dynasties and succession (position held: predecessor/successor).", ["wikidata:P39"]),
        new("ANCIENT", "Ancient world", "Ancient genealogies with evidentiary layer classification.", ["wikidata", "layers"]),
        new("BIBLICAL", "Biblical tradition", "Biblical genealogies, kept in the 'traditional' layer.", ["layers"]),
        new("MYTHOS", "Mythology", "Mythological/legendary trees, kept in their own layers — never documented ancestry.", ["layers"]),
        new("ARCHIVE", "Records", "Imports, sources, original-record prioritisation, failure logs.", ["gedcom", "sources"]),
        new("PATHFINDER", "Graph exploration", "Exact relationship calculation, six-degrees search, FameLines.", ["relationship-calculator", "pathfinder", "famelines"]),
        new("VERITAS", "Verification", "Independent-source counting, contradiction detection, review queue.", ["veritas"]),
        new("EVOLUTION", "Skill development", "Proposes, sandbox-tests and versions new skills with approval.", ["evolution-lab", "sandbox"]),
        new("GUARDIAN", "Privacy & security", "Eligibility, consent, minors, audit, untrusted-content sanitising.", ["guardian", "audit"]),
        new("OPTIMIZER", "Performance", "Hardware detection, presets, throttling, benchmarks.", ["optimizer"]),
    ];
}

/// <summary>Optional local LLM backend (Ollama HTTP API). JARVIS works without it using deterministic tools.</summary>
public sealed class OllamaClient(HttpClient http, string baseUrl = "http://127.0.0.1:11434")
{
    public string BaseUrl => baseUrl;
    public string? Model { get; set; }

    public async Task<List<string>> ModelsAsync(CancellationToken ct = default)
    {
        try
        {
            var j = await http.GetFromJsonAsync<JsonNode>(baseUrl + "/api/tags", ct);
            return (j?["models"]?.AsArray() ?? []).Select(m => m?["name"]?.GetValue<string>()).OfType<string>().ToList();
        }
        catch { return []; }
    }

    public async Task<(string Text, double TokensPerSecond)> GenerateAsync(string prompt, string system, bool json = false, CancellationToken ct = default)
    {
        var model = Model ?? (await ModelsAsync(ct)).FirstOrDefault() ?? throw new InvalidOperationException("No local model installed in Ollama.");
        var body = new JsonObject { ["model"] = model, ["prompt"] = prompt, ["system"] = system, ["stream"] = false, ["options"] = new JsonObject { ["temperature"] = 0.1 } };
        if (json) body["format"] = "json";
        using var res = await http.PostAsJsonAsync(baseUrl + "/api/generate", body, ct);
        res.EnsureSuccessStatusCode();
        var j = await res.Content.ReadFromJsonAsync<JsonNode>(ct);
        var evalCount = j?["eval_count"]?.GetValue<double>() ?? 0; var evalNs = j?["eval_duration"]?.GetValue<double>() ?? 1;
        return (j?["response"]?.GetValue<string>() ?? "", evalCount / (evalNs / 1e9));
    }
}

public sealed record JarvisStep(string Department, string Action, string Detail);
public sealed record JarvisResponse(string Answer, string Intent, List<JarvisStep> Plan, object? Data, bool UsedLanguageModel);

/// <summary>
/// J.A.R.V.I.S. — WORLDTREE Intelligence orchestrator. Turns a request into a plan, routes each step
/// to a department's deterministic tool (graph maths, research queue, identity core, FameLines...),
/// records memory, and only uses the optional local LLM for language tasks — never to invent facts or
/// relationship chains. Unsupported requests become capability gaps for the Evolution Lab.
/// </summary>
public sealed partial class JarvisOrchestrator(GraphStore store, ResearchEngine research, IdentityCore identity, OllamaClient? llm)
{
    public async Task<JarvisResponse> HandleAsync(string text, string? perspectiveId, string actor, string accessLevel = AccessLevels.Owner, CancellationToken ct = default)
    {
        text = text.Trim();
        Remember("conversation", actor, text);
        var plan = new List<JarvisStep> { new("CORE", "parse", "Classify the request and choose tools.") };
        var lower = text.ToLowerInvariant();
        JarvisResponse resp;

        if (RelatedRx().Match(text) is { Success: true } rm)
            resp = Relationship(rm.Groups["a"].Value, rm.Groups["b"].Value, plan);
        else if (PathRx().Match(text) is { Success: true } pm)
            resp = Path(pm.Groups["a"].Value, pm.Groups["b"].Value, plan);
        else if (lower.Contains("famous") || lower.Contains("famelines") || lower.Contains("celebrit"))
            resp = Fame(perspectiveId, plan, text);
        else if (ResearchRx().Match(text) is { Success: true } rr)
            resp = Research(rr.Groups["who"].Value.Trim().TrimEnd('.', '?'), lower, plan, actor, perspectiveId);
        else if (lower.Contains("duplicate"))
        {
            plan.Add(new("IDENTITY", "scan", "Blocking + scoring duplicate scan."));
            var n = identity.ScanForDuplicates();
            resp = new($"Duplicate scan complete: {n} candidate pair(s) updated. {identity.Candidates().Count} open for review in the Duplicate Manager.", "duplicates", plan, null, false);
        }
        else if (lower.StartsWith("pause"))
        { research.GloballyPaused = true; plan.Add(new("CORE", "pause", "Pause research workers.")); resp = new("All research paused.", "pause", plan, null, false); }
        else if (lower.StartsWith("resume"))
        { research.GloballyPaused = false; plan.Add(new("CORE", "resume", "Resume research workers.")); resp = new("Research resumed.", "resume", plan, null, false); }
        else if (WhoRx().Match(text) is { Success: true } wm)
            resp = Profile(wm.Groups["who"].Value.Trim().TrimEnd('?', '.'), plan, accessLevel);
        else if (lower.Contains("stat") || lower.Contains("how many"))
        {
            plan.Add(new("CORE", "stats", "Read live counters from the master database."));
            var s = store.Stats();
            resp = new(string.Join("\n", s.Select(kv => $"{kv.Key.Replace('_', ' ')}: {kv.Value:N0}")), "stats", plan, s, false);
        }
        else resp = await FallbackAsync(text, plan, ct);

        Remember("outcome", resp.Intent, resp.Answer.Length > 2000 ? resp.Answer[..2000] : resp.Answer);
        store.Log.Record("CORE", "jarvis." + resp.Intent, $"JARVIS handled a request ({resp.Intent}).");
        return resp;
    }

    [GeneratedRegex(@"(?:how\s+(?:is|am|are)\s+)(?<a>.+?)\s+related\s+to\s+(?<b>.+?)\??$", RegexOptions.IgnoreCase)] private static partial Regex RelatedRx();
    [GeneratedRegex(@"(?:path|connection|connect|degrees?)\s+(?:between|from)\s+(?<a>.+?)\s+(?:and|to)\s+(?<b>.+?)\??$", RegexOptions.IgnoreCase)] private static partial Regex PathRx();
    [GeneratedRegex(@"^research\s+(?:the\s+)?(?:documented\s+)?(?:ancestry|family|tree|connections?)?\s*(?:of\s+)?(?<who>.+?)(?:\s+and\s+find.*)?$", RegexOptions.IgnoreCase)] private static partial Regex ResearchRx();
    [GeneratedRegex(@"^(?:who\s+(?:is|was)|tell\s+me\s+about|profile\s+of)\s+(?<who>.+)$", RegexOptions.IgnoreCase)] private static partial Regex WhoRx();

    private Person? ResolvePerson(string name, out string? note)
    {
        note = null;
        if (name.Trim().ToLowerInvariant() is "me" or "i" or "my" or "myself")
        {
            var root = store.GetSetting("root.person");
            return root is null ? null : store.GetPerson(root);
        }
        var hits = store.Search(name, 5);
        if (hits.Count == 0) { note = $"No accessible profile matches \"{name}\"."; return null; }
        var exact = hits.Where(h => IdentityCore.Norm(h.DisplayName) == IdentityCore.Norm(name)).ToList();
        if (exact.Count > 1) note = $"\"{name}\" matches {exact.Count} profiles; using the first. Open the profile to choose a different one.";
        return exact.FirstOrDefault() ?? hits[0];
    }

    private JarvisResponse Relationship(string a, string b, List<JarvisStep> plan)
    {
        plan.Add(new("IDENTITY", "resolve", $"Resolve \"{a}\" and \"{b}\" to profiles."));
        var pa = ResolvePerson(a, out var na); var pb = ResolvePerson(b, out var nb);
        if (pa is null || pb is null) return new(string.Join(" ", new[] { na, nb }.Where(x => x is not null)), "relationship", plan, null, false);
        plan.Add(new("PATHFINDER", "calculate", "Lowest-common-ancestor analysis over biological edges; affinal and adoptive checks."));
        var r = new RelationshipCalculator(GraphSnapshot.Load(store.Db)).Calculate(pb.Id, pa.Id);
        return new(r.Summary + (na is null ? "" : "\n" + na) + (nb is null ? "" : "\n" + nb), "relationship", plan, r, false);
    }

    private JarvisResponse Path(string a, string b, List<JarvisStep> plan)
    {
        var pa = ResolvePerson(a, out var na); var pb = ResolvePerson(b, out var nb);
        if (pa is null || pb is null) return new(string.Join(" ", new[] { na, nb }.Where(x => x is not null)), "path", plan, null, false);
        plan.Add(new("PATHFINDER", "search", "Breadth-first + Yen k-shortest paths across all eligible connection types."));
        var r = new PathFinder(GraphSnapshot.Load(store.Db, PathModes.Filter(PathModes.All, false, false))).Find(pa.Id, pb.Id, PathModes.All);
        var sb = new StringBuilder(r.Message);
        foreach (var p in r.Paths.Take(3)) sb.Append("\n• ").Append(string.Join(" → ", p.Names)).Append($"  [{p.Classification}]");
        return new(sb.ToString(), "path", plan, r, false);
    }

    private JarvisResponse Fame(string? perspectiveId, List<JarvisStep> plan, string text)
    {
        var root = perspectiveId ?? store.GetSetting("root.person");
        if (root is null) return new("Choose your root profile (My Family Tree → Set as me) so FameLines knows whose ancestry to walk.", "famelines", plan, null, false);
        plan.Add(new("PATHFINDER", "famelines", "Walk every ancestor (no generation limit) and collect famous descendants of each."));
        var r = new FameLinesEngine(GraphSnapshot.Load(store.Db)).Discover(root);
        var sb = new StringBuilder($"FameLines for {r.RootName}: {r.AncestorsExplored} ancestors explored (deepest: generation {r.DeepestGeneration}), {r.FamousRelativeCount} famous connection(s).");
        foreach (var l in r.Lines.Take(10))
        {
            if (l.IsFamousAncestor) sb.Append($"\n★ {l.AncestorName} — your {l.AncestorLabel} — is a famous ancestor.");
            foreach (var f in l.FamousRelatives.Take(5)) sb.Append($"\n• {f.Name} — your {f.Relationship}, through {l.AncestorName} ({l.AncestorLabel}){(f.Provisional ? " [provisional]" : "")}");
        }
        if (r.Frontier.Count > 0) sb.Append($"\nResearch frontier: {r.Frontier.Count} end-of-line ancestor(s). Say \"research famelines of me\" to keep pushing upward.");
        if (r.FamousRelativeCount == 0) sb.Append("\n" + RelationshipResult.NoConnection);
        return new(sb.ToString(), "famelines", plan, r, false);
    }

    private JarvisResponse Research(string who, string lower, List<JarvisStep> plan, string actor, string? perspectiveId)
    {
        var mode = lower.Contains("famelines") || lower.Contains("famous") ? ResearchModes.FameLines
            : lower.Contains("career") || lower.Contains("professional") || lower.Contains("film") ? ResearchModes.PublicFigure
            : lower.Contains("histor") || lower.Contains("dynast") || lower.Contains("royal") ? ResearchModes.Historical
            : ResearchModes.Family;
        plan.Add(new("GUARDIAN", "eligibility", "Check the subject is historical, public, deceased or consenting."));
        var local = ResolvePerson(who, out _);
        try
        {
            var spec = new ResearchRunSpec
            {
                Title = $"Research {who}", Mode = mode, RootPersonId = local?.Id, RootName = local is null ? who : null,
                MaxDepth = mode == ResearchModes.FameLines ? 0 : 3, MaxPeople = mode == ResearchModes.FameLines ? 2000 : 250, RequestedBy = actor,
            };
            var id = research.CreateRun(spec);
            plan.Add(new("ANCESTRY", "queue", $"Persistent research run created ({mode}). Workers process it in the background."));
            if (lower.Contains("connection") && lower.Contains("my"))
                plan.Add(new("PATHFINDER", "on-complete", "When branches are added, run the relationship calculator against your root profile."));
            Remember("assignment", id, who);
            return new($"Research assignment started for \"{who}\" in {mode} mode. Progress appears in the Research Center and on the LIVE tab; nothing is reported until it is actually found.", "research", plan, new { runId = id }, false);
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or InvalidOperationException or ArgumentException or KeyNotFoundException)
        {
            return new("Research not started: " + ex.Message, "research", plan, null, false);
        }
    }

    private JarvisResponse Profile(string who, List<JarvisStep> plan, string accessLevel)
    {
        var p = ResolvePerson(who, out var note);
        if (p is null || !PrivacyPolicy.CanView(p, accessLevel)) return new(note ?? "No accessible profile.", "profile", plan, null, false);
        plan.Add(new("VERITAS", "summarise", "Evidence-backed summary from stored facts only."));
        var rels = store.RelationshipsOf(p.Id);
        var sb = new StringBuilder($"{p.DisplayName}");
        if (p.BirthDate is not null || p.DeathDate is not null) sb.Append($" ({p.BirthDate ?? "?"} – {p.DeathDate ?? (p.IsLiving ? "living" : "?")})");
        sb.Append($". Layer: {p.Layer}. Category: {p.Category.Replace('_', ' ')}.");
        if (p.Occupation is not null) sb.Append($" Recorded description: {p.Occupation}.");
        sb.Append($" {rels.Count} recorded relationship(s), {rels.Count(r => r.Status == RelStatus.Verified)} verified.");
        sb.Append(" Unknown facts are left unknown.");
        return new(sb.ToString(), "profile", plan, p, false);
    }

    private async Task<JarvisResponse> FallbackAsync(string text, List<JarvisStep> plan, CancellationToken ct)
    {
        if (llm is not null && (await llm.ModelsAsync(ct)).Count > 0)
        {
            plan.Add(new("CORE", "llm", "Answer with the local model, grounded only in database statistics; no new facts are created."));
            var stats = store.Stats();
            var system = "You are JARVIS, the WorldFamilyTree research assistant. Answer briefly. You may ONLY state facts present in the CONTEXT. " +
                         "If the question requires genealogical facts not in CONTEXT, say the research has not found them and suggest a research assignment. Never invent people or relationships.";
            var (answer, _) = await llm.GenerateAsync($"CONTEXT: {JsonSerializer.Serialize(stats)}\nQUESTION: {Guardian.SanitizeUntrusted(text, 2000)}", system, false, ct);
            return new(answer.Trim(), "llm", plan, null, true);
        }
        Remember("capability_gap", null, text);
        plan.Add(new("EVOLUTION", "gap", "Record a capability gap for the Evolution Lab."));
        return new("I can't handle that request yet with my installed tools, and no local language model is configured. I've recorded it as a capability gap in the Evolution Lab. " +
                   "Try: \"How is A related to B\", \"Path between A and B\", \"Research the ancestry of X\", \"Show my famous relatives\", \"Who is X\", \"Find duplicates\".", "unsupported", plan, null, false);
    }

    private void Remember(string kind, string? key, string content) =>
        store.Db.Exec("INSERT INTO jarvis_memory(kind,key,content,created_at) VALUES($k,$key,$c,$n)", new { k = kind, key, c = content, n = Database.Now() });

    public List<(string Kind, string? Key, string Content, string At)> Memory(int limit = 100) =>
        store.Db.Query("SELECT kind,key,content,created_at FROM jarvis_memory ORDER BY id DESC LIMIT $l", new { l = limit }, r => (r.GetString(0), Database.Str(r, "key"), r.GetString(2), r.GetString(3)));
}
