using System.Net;
using System.Net.Http.Json;
using System.Text.Json.Nodes;
using WorldTree.Core.Domain;
using WorldTree.Core.Graph;
using WorldTree.Core.Identity;
using WorldTree.Core.Media;
using WorldTree.Core.Research;
using WorldTree.Core.Security;
using WorldTree.Server;

namespace WorldTree.Tests;

public class IdentityTests
{
    [Fact]
    public void Detects_duplicates_merges_and_reverses()
    {
        using var env = new TestEnv();
        var x = env.ImportFamily();
        // Second tree contains Frank again with a slightly different name + same dates + same father
        var frank2 = env.App.Store.AddPerson(new Person { GivenName = "Franklin", Surname = "Fixture", DisplayName = "Franklin Fixture", Sex = "M", BirthYear = 1900, DeathYear = 1970, IsTestFixture = true });
        var carl2 = env.App.Store.AddPerson(new Person { DisplayName = "Carl Fixture", GivenName = "Carl", Surname = "Fixture", Sex = "M", BirthYear = 1875, DeathYear = 1940, IsTestFixture = true });
        env.Parent(carl2, frank2, RelStatus.Unverified);
        var nameOnly = env.App.Store.AddPerson(new Person { DisplayName = "Frank Fixture", GivenName = "Frank", Surname = "Fixture", Sex = "M", BirthYear = 1801, IsTestFixture = true });

        var cmp = env.App.Identity.Compare(env.App.Store.GetPerson(x["@I7@"])!, env.App.Store.GetPerson(frank2.Id)!);
        Assert.Equal(MatchClass.Strong, cmp.Classification);
        var conflicting = env.App.Identity.Compare(env.App.Store.GetPerson(x["@I7@"])!, env.App.Store.GetPerson(nameOnly.Id)!);
        Assert.Equal(MatchClass.Conflicting, conflicting.Classification);  // same name, impossible dates → never merged
        var bare = env.App.Store.AddPerson(new Person { DisplayName = "Frank Fixture", IsTestFixture = true });
        Assert.Equal(MatchClass.Insufficient, env.App.Identity.Compare(env.App.Store.GetPerson(x["@I7@"])!, env.App.Store.GetPerson(bare.Id)!).Classification);

        env.App.Identity.ScanForDuplicates();
        var cand = env.App.Identity.Candidates().First(c => new[] { c.AId, c.BId }.Contains(frank2.Id) && new[] { c.AId, c.BId }.Contains(x["@I7@"]));
        var relsBefore = env.App.Store.RelationshipsOf(x["@I7@"]).Count;
        var mergeId = env.App.Identity.Merge(x["@I7@"], frank2.Id, "test", cand.Id);
        Assert.Equal(x["@I7@"], env.App.Store.GetPerson(frank2.Id)!.Id);              // follows merge pointer
        Assert.Equal(relsBefore + 1, env.App.Store.RelationshipsOf(x["@I7@"]).Count);   // carl2 edge re-pointed
        Assert.DoesNotContain(env.App.Store.AllPeople(), p => p.Id == frank2.Id);

        env.App.Identity.ReverseMerge(mergeId, "test");
        Assert.Equal(frank2.Id, env.App.Store.GetPerson(frank2.Id)!.Id);
        Assert.Equal(relsBefore, env.App.Store.RelationshipsOf(x["@I7@"]).Count);
        Assert.Single(env.App.Store.RelationshipsOf(frank2.Id));
        Assert.Equal("open", env.App.Identity.Candidates().First(c => c.Id == cand.Id).Status);
        Assert.Throws<InvalidOperationException>(() => env.App.Identity.ReverseMerge(mergeId, "test"));
    }

    [Fact]
    public void Exact_shared_identifier_is_recognised()
    {
        using var env = new TestEnv();
        var a = env.App.Store.AddPerson(new Person { DisplayName = "Shared Id A", ExternalIds = new() { ["wikidata"] = "Q9000010" } });
        var b = env.App.Store.AddPerson(new Person { DisplayName = "Totally Different", ExternalIds = new() { ["wikidata"] = "Q9000010" } });
        Assert.Equal(MatchClass.ExactVerified, env.App.Identity.Compare(env.App.Store.GetPerson(a.Id)!, env.App.Store.GetPerson(b.Id)!).Classification);
    }
}

public class ResearchTests
{
    private static async Task Drain(WorldTree.Core.WorldTreeApp app, int max = 200)
    {
        for (var i = 0; i < max && await app.Research.RunOneAsync(); i++) { }
    }

    [Fact]
    public async Task FameLines_research_extends_ancestry_and_traces_famous_line_then_engine_reports_it()
    {
        using var env = new TestEnv(withFakeWikidata: true);
        var root = env.App.Store.AddPerson(new Person { DisplayName = "Zed Fixture", IsLiving = true, BirthYear = 1995, IsTestFixture = true });
        var mom = env.App.Store.AddPerson(new Person { DisplayName = "Yara Fixture", BirthYear = 1965, DeathYear = 2020, IsTestFixture = true });
        var walter = env.App.Store.AddPerson(new Person { DisplayName = "Walter Fixture", BirthYear = 1890, DeathYear = 1960, IsTestFixture = true });
        env.Parent(mom, root); env.Parent(walter, mom);
        env.App.RootPersonId = root.Id;

        var runId = env.App.Research.CreateRun(new ResearchRunSpec { Title = "FameLines test", Mode = ResearchModes.FameLines, RootPersonId = root.Id, MaxDepth = 0, MaxPeople = 100 });
        await Drain(env.App);
        var run = env.App.Research.Runs().Single(r => r.Id == runId);
        Assert.Equal("completed", run.Status);
        Assert.True(run.PeopleAdded >= 3);
        Assert.DoesNotContain(env.App.Store.AllPeople(), p => p.DisplayName == "Living Private Kid"); // never added (minor/private)

        var r = new FameLinesEngine(GraphSnapshot.Load(env.App.Db)).Discover(root.Id);
        var star = r.Lines.SelectMany(l => l.FamousRelatives).Single(f => f.Name == "Famous Star");
        Assert.Equal("first cousin twice removed", star.Relationship); // Zed↑Yara↑Walter↑Old↑Ancient(4) ↓Middle↓Star(2)
        Assert.True(star.Provisional);                                   // database facts are unverified until corroborated/approved
        Assert.Contains(env.App.Log.Recent(500), e => e.Kind == "famelines.line");
    }

    [Fact]
    public async Task Interrupted_task_resumes_after_restart_and_transient_failures_retry()
    {
        using var env = new TestEnv(withFakeWikidata: true);
        var runId = env.App.Research.CreateRun(new ResearchRunSpec { Title = "resume", Mode = ResearchModes.Family, RootWikidataKey = "Q9000010", MaxDepth = 2 });
        // Simulate a crash mid-task: lease the task (mark running) and restart the app without completing it.
        env.App.Db.Exec("UPDATE research_tasks SET status='running', lease_owner='crashed-process' WHERE run_id=$r", new { r = runId });
        var app = env.Restart();
        Assert.Equal(1, app.Research.RecoverInterrupted());
        env.Fake!.FailNext = true;
        Assert.True(await app.Research.RunOneAsync());          // fails transiently → retry scheduled
        Assert.Equal("retry", app.Research.Tasks(runId).Single(t => t.Subject == "Q9000010").Status);
        app.Db.Exec("UPDATE research_tasks SET next_attempt_at=$n WHERE status='retry'", new { n = DateTimeOffset.UtcNow.AddSeconds(-1).ToString("O") });
        await Drain(app);
        var run = app.Research.Runs().Single(r => r.Id == runId);
        Assert.Equal("completed", run.Status);
        Assert.NotNull(app.Store.FindByExternalId("wikidata", "Q9000011"));     // depth 1
        Assert.NotNull(app.Store.FindByExternalId("wikidata", "Q9000012"));     // depth 2
        Assert.All(app.Research.Tasks(runId), t => Assert.True(t.Depth <= 2));  // boundary respected
        Assert.Contains(app.Log.Recent(200), e => e.Kind == "recovery");
    }

    [Fact]
    public void Guardian_blocks_living_private_people_minors_and_unknown_sources()
    {
        using var env = new TestEnv(withFakeWikidata: true);
        var priv = env.App.Store.AddPerson(new Person { DisplayName = "Living Private Person", IsLiving = true, BirthYear = 1980 });
        Assert.Throws<UnauthorizedAccessException>(() => env.App.Research.CreateRun(new ResearchRunSpec { Mode = ResearchModes.Family, RootPersonId = priv.Id }));
        var minor = env.App.Store.AddPerson(new Person { DisplayName = "Young Fixture", IsLiving = true, BirthYear = DateTime.UtcNow.Year - 10, Category = PersonCategory.PublicFigure });
        Assert.True(env.App.Store.GetPerson(minor.Id)!.IsMinor);
        Assert.False(env.App.Guardian.CanResearch(env.App.Store.GetPerson(minor.Id)!, ResearchModes.PublicFigure).Allowed);
        Assert.Throws<InvalidOperationException>(() => env.App.Research.CreateRun(new ResearchRunSpec { RootName = "x", AllowedSources = ["ancestry"] }));
        // consent: granted → allowed; revoked → blocked again
        env.App.Guardian.GrantConsent(priv.Id, "research", "test");
        Assert.True(env.App.Guardian.CanResearch(env.App.Store.GetPerson(priv.Id)!, ResearchModes.Community).Allowed);
        env.App.Guardian.RevokeConsent(priv.Id, "test");
        Assert.False(env.App.Guardian.CanResearch(env.App.Store.GetPerson(priv.Id)!, ResearchModes.Community).Allowed);
    }

    [Fact]
    public void Veritas_counts_independent_sources_and_detects_contradictions()
    {
        using var env = new TestEnv();
        var a = env.P("Ver Parent", "M", 1900, 1950); var b = env.P("Ver Child", "F", 1890, 1960);
        var rel = env.App.Store.AddRelationship(new Relationship { FromId = a.Id, ToId = b.Id, Type = RelTypes.BiologicalParent, Category = "biological", Status = RelStatus.Unverified,
            SourceId = env.App.Store.AddSource(new Source { Title = "Site A copy", Url = "https://a.example/1", Kind = SourceKinds.UserTree, OriginKey = "register-1" }).Id });
        env.App.Store.AddRelationship(rel with { Id = Guid.NewGuid().ToString(), SourceId = env.App.Store.AddSource(new Source { Title = "Site B copy", Url = "https://b.example/2", Kind = SourceKinds.UserTree, OriginKey = "register-1" }).Id });
        Assert.Equal(1, env.App.Store.IndependentSourceCount(rel.Id));   // two copies of the same record = one source
        Assert.Contains(env.App.Veritas.DetectContradictions(), c => c.Kind == "child_before_parent");
        Assert.Equal(0, env.App.Veritas.PromoteCorroborated());
    }
}

public class SocialAndMediaTests
{
    [Fact]
    public void Instagram_export_import_computes_mutual_follows_without_claiming_friendship()
    {
        using var env = new TestEnv();
        var r = env.App.Social.ImportInstagramExport(TestEnv.Fixture("instagram"), "fixture_me");
        Assert.Equal(3, r.Followers);
        Assert.Equal(3, r.Following);
        Assert.Equal(2, r.Mutual);
        var mutual = env.App.Social.Contacts(mutualOnly: true);
        Assert.Equal(new[] { "fixture_alice", "fixture_bob" }, mutual.Select(c => c.Handle));
        Assert.Equal(0, env.App.Db.Scalar<long>("SELECT COUNT(*) FROM relationships WHERE type='confirmed_friend'"));
        var me = env.P("Fixture Me", living: true);
        var pid = env.App.Social.LinkToPerson(mutual[0].Id, me.Id, confirmedFriend: false);
        var rels = env.App.Store.RelationshipsOf(pid);
        Assert.Single(rels);
        Assert.Equal(RelTypes.MutualFollow, rels[0].Type);
        env.App.Social.Disconnect("instagram", deleteImportedData: true);
        Assert.Empty(env.App.Social.Contacts());
    }

    [Fact]
    public void Statement_extractor_finds_explicit_claims_and_flags_gossip()
    {
        var s = StatementExtractor.Extract([
            new TextSegment("Martin Fixture is my cousin. We grew up together.", 62),
            new TextSegment("Rumor has it that Lena Weiss is the sister of Otto Kranz.", 90),
            new TextSegment("Thomas Fixture, son of Albert Fixture and Clara Sample, was born in 1902.")], speaker: "Peter Fixture");
        Assert.Contains(s, x => x.Subject == "Peter Fixture" && x.Object == "Martin Fixture" && x.Relation == "cousin" && x.Timestamp == "00:01:02" && !x.Speculative);
        Assert.Contains(s, x => x.Relation == "sister" && x.Speculative);
        Assert.Contains(s, x => x.Subject == "Albert Fixture" && x.Object == "Thomas Fixture" && x.Relation == "child");
        Assert.Contains(s, x => x.Subject == "Clara Sample" && x.Object == "Thomas Fixture");
    }

    [Fact]
    public void Media_leads_are_proposed_never_verified_and_require_permission()
    {
        using var env = new TestEnv();
        var albert = env.P("Albert Fixture", "M", 1870, 1940); var thomas = env.P("Thomas Fixture", "M", 1902, 1980);
        var asset = env.App.Media.Register("Synthetic certificate", null, null, "image", MediaPermissions.OwnContent);
        var (st, leads) = env.App.Media.CreateLeads([new TextSegment("Thomas Fixture, son of Albert Fixture and Clara Sample, was born in 1902.")], null, asset);
        Assert.Equal(1, leads);   // Clara is unknown → evidence only, no edge
        var rel = env.App.Store.RelationshipsOf(thomas.Id).Single();
        Assert.Equal(RelStatus.Proposed, rel.Status);
        Assert.Equal(albert.Id, rel.FromId);
        var unknown = env.App.Media.Register("Unknown rights clip", "/nonexistent.mp4", null, "video", MediaPermissions.Unknown);
        Assert.ThrowsAsync<UnauthorizedAccessException>(() => env.App.Media.AnalyzeAsync(unknown.Id)).Wait();
    }
}

public class SandboxTests
{
    private static async Task<(TestEnv, WorldTree.Core.Evolution.SkillSandbox)> Sb()
    {
        var env = new TestEnv();
        await Task.CompletedTask;
        return (env, env.App.Evolution.Sandbox);
    }

    [Fact]
    public async Task Template_skills_pass_in_sandbox_install_and_rollback()
    {
        var (env, sb) = await Sb();
        using var _ = env;
        if (!sb.Available) return; // reported as skipped in the build report when Python is absent
        foreach (var s in env.App.Evolution.All())
        {
            var t = await env.App.Evolution.TestAsync(s.Id);
            Assert.True(t.InstallStatus == "tested_passed", $"{s.Name}: {t.TestResults}");
            env.App.Evolution.Install(s.Id, "test");
        }
        var res = await env.App.Evolution.InvokeAsync("roman_numeral_dates", JsonNode.Parse("""{"text":"MDCCCL"}""")!);
        Assert.Equal(1850, res.Output!["year"]!.GetValue<int>());
        var v2 = env.App.Evolution.Propose(new() { Name = "roman_numeral_dates", Version = "1.1.0", Description = "v2", Code = "def run(input):\n    return {'year': 0}\n", Tests = [new(JsonNode.Parse("{}")!, JsonNode.Parse("""{"year":0}""")!)] });
        await env.App.Evolution.TestAsync(v2.Id);
        env.App.Evolution.Install(v2.Id, "test");
        Assert.Equal("1.1.0", env.App.Evolution.Installed("roman_numeral_dates")!.Version);
        env.App.Evolution.Rollback("roman_numeral_dates", "test");
        Assert.Equal("1.0.0", env.App.Evolution.Installed("roman_numeral_dates")!.Version);
    }

    [Theory]
    [InlineData("import os\ndef run(input):\n    return os.listdir('/')", "import of 'os'")]
    [InlineData("def run(input):\n    return open('/etc/passwd').read()", "use of 'open'")]
    [InlineData("def run(input):\n    return [c.__name__ for c in ().__class__.__base__.__subclasses__()]", "access to")]
    [InlineData("import json\ndef run(input):\n    m = json.decoder.re.__dict__\n    return 1", null)]
    [InlineData("import re\ndef run(input):\n    import socket\n    return 1", "import of 'socket'")]
    public async Task Malicious_skills_are_rejected_statically(string code, string? expected)
    {
        var (env, sb) = await Sb();
        using var _ = env;
        if (!sb.Available) return;
        var r = await sb.RunAsync(code, JsonNode.Parse("{}")!, ["compute"]);
        if (expected is null) { Assert.True(r.Ok || r.Violation is not null); return; }
        Assert.False(r.Ok);
        Assert.Contains(expected, r.Violation ?? r.Error);
    }

    [Fact]
    public async Task Runtime_audit_hook_blocks_escape_via_allowed_module_internals_and_timeouts()
    {
        var (env, sb) = await Sb();
        using var _ = env;
        if (!sb.Available) return;
        // json.decoder exposes the 're' module; re imports 'enum'/'functools' etc. Try to reach 'os' via a module attribute chain.
        var code = "import json\ndef run(input):\n    o = json.decoder.re.enum.sys.modules['os']\n    return o.listdir('/')";
        var r = await sb.RunAsync(code, JsonNode.Parse("{}")!, ["compute"]);
        Assert.False(r.Ok);
        Assert.NotNull(r.Violation);
        sb.Timeout = TimeSpan.FromSeconds(2);
        var loop = await sb.RunAsync("def run(input):\n    while True:\n        pass", JsonNode.Parse("{}")!, ["compute"]);
        Assert.Equal("timeout", loop.Violation);
        // Dynamic import of a network module through builtins.__dict__ is caught at runtime by the audit hook.
        var net = await sb.RunAsync("import json\ndef run(input):\n    b = json.decoder.re.enum.sys.modules['builtins'].__dict__['__import__']\n    s = b('socket')\n    return 1", JsonNode.Parse("{}")!, ["compute"]);
        Assert.False(net.Ok);
        Assert.Contains("denied", net.Violation);
        // Writing a file through the io module is blocked too.
        var write = await sb.RunAsync("import json\ndef run(input):\n    io = json.decoder.re.enum.sys.modules['io']\n    io.open('pwned.txt','w').write('x')\n    return 1", JsonNode.Parse("{}")!, ["compute"]);
        Assert.False(write.Ok);
        Assert.Contains("file access denied", write.Violation);
    }
}

public class ServerTests
{
    [Fact]
    public async Task Pairing_auth_privacy_and_authorization_are_enforced_by_the_server()
    {
        using var env = new TestEnv();
        var x = env.ImportFamily();
        env.App.RootPersonId = x["@I15@"];
        var historical = env.P("Public Historical Figure", "M", 1800, 1870, PersonCategory.Historical);
        var port = Random.Shared.Next(30000, 45000);
        await using var web = HqServer.Build(env.App, new ServerOptions { Port = port, UseTls = false, BindLan = false });
        await web.StartAsync();
        using var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{port}") };

        Assert.Equal(HttpStatusCode.OK, (await http.GetAsync("/api/health")).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await http.GetAsync("/api/people")).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await http.PostAsJsonAsync("/api/pair", new { code = "00000000", deviceName = "attacker" })).StatusCode);

        var ownerCode = env.App.Devices.CreatePairingCode(AccessLevels.Owner);
        var owner = await (await http.PostAsJsonAsync("/api/pair", new { code = ownerCode, deviceName = "Test iPhone 16 Pro" })).Content.ReadFromJsonAsync<JsonNode>();
        var viewerCode = env.App.Devices.CreatePairingCode(AccessLevels.Viewer);
        var viewer = await (await http.PostAsJsonAsync("/api/pair", new { code = viewerCode, deviceName = "Viewer" })).Content.ReadFromJsonAsync<JsonNode>();
        Assert.Equal(HttpStatusCode.Unauthorized, (await http.PostAsJsonAsync("/api/pair", new { code = ownerCode, deviceName = "replay" })).StatusCode); // single use

        HttpRequestMessage Req(HttpMethod m, string url, JsonNode tok, object? body = null)
        {
            var r = new HttpRequestMessage(m, url);
            r.Headers.Authorization = new("Bearer", tok["token"]!.GetValue<string>());
            if (body is not null) r.Content = JsonContent.Create(body);
            return r;
        }
        // Owner retrieves private family profiles from Windows HQ
        var ownerPeople = await (await http.SendAsync(Req(HttpMethod.Get, "/api/people?limit=100", owner!))).Content.ReadFromJsonAsync<JsonArray>();
        Assert.Contains(ownerPeople!, p => p!["name"]!.GetValue<string>() == "Ned Fixture");
        // Viewer: living private people are invisible; public historical figure visible
        var viewerPeople = await (await http.SendAsync(Req(HttpMethod.Get, "/api/people?limit=100", viewer!))).Content.ReadFromJsonAsync<JsonArray>();
        Assert.DoesNotContain(viewerPeople!, p => p!["name"]!.GetValue<string>() == "Ned Fixture");
        Assert.Contains(viewerPeople!, p => p!["name"]!.GetValue<string>() == "Public Historical Figure");
        Assert.Equal(HttpStatusCode.NotFound, (await http.SendAsync(Req(HttpMethod.Get, "/api/people/" + x["@I15@"], viewer!))).StatusCode);
        // Viewer cannot start research or approve findings (server-side authorization)
        Assert.Equal(HttpStatusCode.Forbidden, (await http.SendAsync(Req(HttpMethod.Post, "/api/research/runs", viewer!, new { title = "x", mode = "family", rootName = "Someone" }))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await http.SendAsync(Req(HttpMethod.Post, "/api/research/pause-all", viewer!))).StatusCode);
        // Owner: unauthorized research on a living private person is blocked by GUARDIAN
        Assert.Equal(HttpStatusCode.Forbidden, (await http.SendAsync(Req(HttpMethod.Post, "/api/research/runs", owner!, new { title = "x", mode = "family", rootPersonId = x["@I15@"] }))).StatusCode);
        // Relationship + perspective from the phone
        var rel = await (await http.SendAsync(Req(HttpMethod.Get, $"/api/relationship?target={x["@I16@"]}", owner!))).Content.ReadFromJsonAsync<JsonNode>();
        Assert.Equal("third cousin", rel!["findings"]![0]!["label"]!.GetValue<string>());
        Assert.Equal(HttpStatusCode.OK, (await http.SendAsync(Req(HttpMethod.Post, "/api/perspective", owner!, new { personId = x["@I7@"] }))).StatusCode);
        var rel2 = await (await http.SendAsync(Req(HttpMethod.Get, $"/api/relationship?target={x["@I8@"]}", owner!))).Content.ReadFromJsonAsync<JsonNode>();
        Assert.Equal("first cousin", rel2!["findings"]![0]!["label"]!.GetValue<string>());
        var fame = await (await http.SendAsync(Req(HttpMethod.Get, "/api/famelines", owner!))).Content.ReadFromJsonAsync<JsonNode>();
        Assert.NotNull(fame!["ancestorsExplored"]);
        // Revoked device is locked out immediately
        env.App.Devices.Revoke(viewer!["sessionId"]!.GetValue<string>(), "test");
        Assert.Equal(HttpStatusCode.Unauthorized, (await http.SendAsync(Req(HttpMethod.Get, "/api/stats", viewer!))).StatusCode);
        // Live WebSocket delivers real activity
        using var ws = new System.Net.WebSockets.ClientWebSocket();
        await ws.ConnectAsync(new Uri($"ws://127.0.0.1:{port}/api/live?token={owner!["token"]}"), default);
        var buf = new byte[65536];
        var hello = await ws.ReceiveAsync(buf, default);
        Assert.Contains("hello", System.Text.Encoding.UTF8.GetString(buf, 0, hello.Count));
        env.App.Log.Record("CORE", "test.event", "A real event for the live feed.");
        var ev = await ws.ReceiveAsync(buf, new CancellationTokenSource(5000).Token);
        Assert.Contains("A real event for the live feed.", System.Text.Encoding.UTF8.GetString(buf, 0, ev.Count));
        await web.StopAsync();
    }
}

public class BackupTests
{
    [Fact]
    public void Json_backup_restores_into_empty_database()
    {
        using var env = new TestEnv();
        env.ImportFamily();
        var path = Path.Combine(env.Dir, "backup.json.gz");
        env.App.Backup.ExportJson(path);
        using var env2 = new TestEnv();
        WorldTree.Core.Research.BackupService.RestoreJson(path, env2.App.Db);
        Assert.Equal(env.App.Store.Stats()["individuals"], env2.App.Store.Stats()["individuals"]);
        Assert.Single(env2.App.Store.Search("Paula Kranz"));
        Assert.Equal("ok", env2.App.Backup.CheckAndRecover());
    }
}

public class LiveSourceTests
{
    /// <summary>Real network test against Wikidata. Runs when WT_LIVE_TESTS=1 (enabled in CI where the network is open).</summary>
    [Fact]
    public async Task Wikidata_returns_real_results()
    {
        if (Environment.GetEnvironmentVariable("WT_LIVE_TESTS") != "1") return;
        var wd = new WikidataClient();
        var e = (await wd.GetEntitiesAsync(["Q9682"]))["Q9682"]; // Elizabeth II
        Assert.Contains("Elizabeth", e.Name);
        Assert.Contains(e.Links, l => l.Property == "P22" && l.TargetKey == "Q280856"); // father: George VI
        var hits = await wd.SearchAsync("Ada Lovelace");
        Assert.Contains(hits, h => h.Key == "Q7259");
        using var env = new TestEnv();
        env.App.Research.CreateRun(new ResearchRunSpec { Title = "live", Mode = ResearchModes.Family, RootWikidataKey = "Q7259", MaxDepth = 1, MaxPeople = 20 });
        for (var i = 0; i < 20 && await env.App.Research.RunOneAsync(); i++) { }
        var ada = env.App.Store.FindByExternalId("wikidata", "Q7259");
        Assert.NotNull(ada);
        var byron = env.App.Store.FindByExternalId("wikidata", "Q5679"); // Lord Byron, her father
        Assert.NotNull(byron);
        var r = new RelationshipCalculator(GraphSnapshot.Load(env.App.Db)).Calculate(ada!, byron!);
        Assert.Equal("father", r.Findings[0].Label);
    }
}
