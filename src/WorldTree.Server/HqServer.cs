using System.Net;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using WorldTree.Core;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;
using WorldTree.Core.Graph;
using WorldTree.Core.Jarvis;
using WorldTree.Core.Research;
using WorldTree.Core.Security;
using WorldTree.Core.SystemInfo;

namespace WorldTree.Server;

public sealed record ServerOptions
{
    public int Port { get; init; } = 5780;
    public bool UseTls { get; init; } = true;
    /// <summary>Listen on the LAN (and VPN interfaces such as WireGuard/Tailscale). False = loopback only.</summary>
    public bool BindLan { get; init; } = true;
}

/// <summary>
/// Headquarters API for the iPhone companion. Never intended for the public internet: bind to LAN /
/// private VPN only. All endpoints except /api/health and /api/pair require a device bearer token;
/// privacy rules are enforced here, on the server, for every person returned.
/// </summary>
public static class HqServer
{
    public static WebApplication Build(WorldTreeApp app, ServerOptions opt)
    {
        var builder = WebApplication.CreateSlimBuilder();
        builder.Logging.ClearProviders();
        builder.Services.ConfigureHttpJsonOptions(o => { o.SerializerOptions.PropertyNamingPolicy = JsonNamingPolicy.CamelCase; o.SerializerOptions.IncludeFields = true; });
        builder.WebHost.ConfigureKestrel(k =>
        {
            k.Limits.MaxRequestBodySize = 2_000_000;
            var ip = opt.BindLan ? IPAddress.Any : IPAddress.Loopback;
            k.Listen(ip, opt.Port, lo =>
            {
                lo.Protocols = HttpProtocols.Http1AndHttp2;
                if (opt.UseTls) lo.UseHttps(TlsCertificate.LoadOrCreate(app.Paths.Tls, app.Secrets));
            });
        });
        builder.WebHost.UseKestrelHttpsConfiguration();
        var web = builder.Build();
        web.UseWebSockets(new WebSocketOptions { KeepAliveInterval = TimeSpan.FromSeconds(20) });
        Map(web, app);
        return web;
    }

    private const string SessionKey = "wft.session";

    private static DeviceSession S(HttpContext c) => (DeviceSession)c.Items[SessionKey]!;
    private static bool Owner(HttpContext c) => S(c).AccessLevel == AccessLevels.Owner;
    private static IResult Forbidden(string why) => Results.Json(new { error = why }, statusCode: 403);

    public static void Map(WebApplication web, WorldTreeApp app)
    {
        // ---------------------------------------------------------------- authentication middleware
        var pairAttempts = new Dictionary<string, (int Count, DateTime Window)>();
        web.Use(async (ctx, next) =>
        {
            var path = ctx.Request.Path.Value ?? "";
            if (!path.StartsWith("/api/") || path == "/api/health" || path == "/api/pair") { await next(); return; }
            var token = ctx.Request.Headers.Authorization.ToString() is var h && h.StartsWith("Bearer ") ? h[7..] : ctx.Request.Query["token"].ToString();
            var session = app.Devices.Validate(token);
            if (session is null) { ctx.Response.StatusCode = 401; await ctx.Response.WriteAsJsonAsync(new { error = "unauthorized" }); return; }
            ctx.Items[SessionKey] = session;
            await next();
        });

        web.MapGet("/api/health", () => Results.Ok(new
        {
            name = "WorldFamilyTree Headquarters", version = WorldTreeApp.Version, time = DateTimeOffset.UtcNow,
            heartbeat = app.Store.GetSetting("hq.heartbeat"), researchPaused = app.Research.GloballyPaused, workers = app.Research.WorkerCount,
        }));

        web.MapPost("/api/pair", (PairRequest req, HttpContext ctx) =>
        {
            var ip = ctx.Connection.RemoteIpAddress?.ToString() ?? "?";
            lock (pairAttempts)
            {
                var (count, window) = pairAttempts.GetValueOrDefault(ip, (0, DateTime.UtcNow));
                if (DateTime.UtcNow - window > TimeSpan.FromMinutes(10)) (count, window) = (0, DateTime.UtcNow);
                if (count >= 10) return Results.Json(new { error = "too many attempts" }, statusCode: 429);
                pairAttempts[ip] = (count + 1, window);
            }
            var r = app.Devices.Pair(req.Code, string.IsNullOrWhiteSpace(req.DeviceName) ? "iPhone" : req.DeviceName);
            return r is null ? Results.Json(new { error = "invalid or expired pairing code" }, statusCode: 401)
                : Results.Ok(new { token = r.Value.Token, sessionId = r.Value.Session.Id, accessLevel = r.Value.Session.AccessLevel, rootPersonId = app.RootPersonId });
        });

        // ---------------------------------------------------------------- dashboard
        web.MapGet("/api/stats", () => Results.Ok(new
        {
            stats = app.Store.Stats(),
            workers = app.Research.WorkerCount,
            tasksCompletedThisSession = Interlocked.Read(ref app.Research.TasksCompletedThisSession),
            researchPaused = app.Research.GloballyPaused,
            heartbeat = app.Store.GetSetting("hq.heartbeat"),
        }));
        web.MapGet("/api/activity", (long? after, int? limit) => Results.Ok(app.Log.Recent(Math.Clamp(limit ?? 100, 1, 500), after ?? 0)));
        web.MapGet("/api/system", () =>
        {
            var hw = Optimizer.Detect(app.Paths.DataDir);
            var presetName = app.Store.GetSetting("performance.preset") ?? "balanced";
            return Results.Ok(new { hardware = hw, metrics = Optimizer.Sample(app.Paths.DataDir), preset = Optimizer.Preset(presetName, hw), benchmark = app.Store.GetSetting("benchmark.last") });
        });
        web.MapGet("/api/devlog", () => Results.Ok(app.Db.Query("SELECT ts,kind,title,detail FROM dev_log ORDER BY id DESC LIMIT 200", null,
            r => new { ts = r.GetString(0), kind = r.GetString(1), title = r.GetString(2), detail = Database.Str(r, "detail") })));
        web.MapGet("/api/departments", () => Results.Ok(Departments.All));
        web.MapGet("/api/sources/capabilities", () => Results.Ok(SourceRegistry.All));

        // ---------------------------------------------------------------- people (privacy enforced)
        web.MapGet("/api/people", (string? q, int? limit, HttpContext ctx) =>
        {
            var lvl = S(ctx).AccessLevel;
            var people = app.Store.Search(q ?? "", Math.Clamp(limit ?? 50, 1, 200) * 2).Where(p => PrivacyPolicy.CanView(p, lvl)).Take(limit ?? 50).Select(p => PersonDto.From(PrivacyPolicy.Redact(p, lvl)));
            return Results.Ok(people);
        });
        web.MapGet("/api/people/{id}", (string id, HttpContext ctx) =>
        {
            var lvl = S(ctx).AccessLevel;
            var p = app.Store.GetPerson(id);
            if (p is null || !PrivacyPolicy.CanView(p, lvl)) return Results.NotFound(new { error = "not found or not permitted" });
            var g = GraphSnapshot.Load(app.Db, GraphFilter.WithLeads());
            var rels = app.Store.RelationshipsOf(p.Id).Where(r => Visible(app, r.FromId == p.Id ? r.ToId : r.FromId, lvl))
                .Select(r => new
                {
                    r.Id, r.Type, r.Category, r.Status, r.Layer, r.Detail, r.StartDate, r.EndDate, direction = r.FromId == p.Id ? "out" : "in",
                    otherId = r.FromId == p.Id ? r.ToId : r.FromId, otherName = g.Name(r.FromId == p.Id ? r.ToId : r.FromId),
                    label = Describe(r, p.Id), sources = app.Store.SourcesForRelationship(r.Id).Select(s => new { s.Title, s.Url, s.Kind }),
                    independentSources = app.Store.IndependentSourceCount(r.Id),
                });
            return Results.Ok(new
            {
                person = PersonDto.From(PrivacyPolicy.Redact(p, lvl)),
                relationships = rels,
                participations = app.Store.ParticipationsOf(p.Id).Select(x => new { x.Entity.Id, x.Entity.Kind, x.Entity.Name, x.Role }),
                evidence = lvl == AccessLevels.Owner ? app.Store.EvidenceFor(personId: p.Id).Take(100).ToList() : [],
            });
        });
        web.MapGet("/api/people/{id}/tree", (string id, int? up, int? down, HttpContext ctx) =>
        {
            var lvl = S(ctx).AccessLevel;
            var g = GraphSnapshot.Load(app.Db);
            if (!g.People.ContainsKey(id) || !Visible(app, id, lvl)) return Results.NotFound();
            return Results.Ok(TreeBuilder.Build(g, id, Math.Clamp(up ?? 4, 0, 40), Math.Clamp(down ?? 2, 0, 10), pid => Visible(app, pid, lvl)));
        });
        web.MapGet("/api/graph/{id}", (string id, int? depth, string? mode, int? max, HttpContext ctx) =>
        {
            var lvl = S(ctx).AccessLevel;
            var g = GraphSnapshot.Load(app.Db, PathModes.Filter(mode ?? PathModes.All, false, true));
            if (!g.People.ContainsKey(id) || !Visible(app, id, lvl)) return Results.NotFound();
            return Results.Ok(TreeBuilder.Neighborhood(g, id, Math.Clamp(depth ?? 2, 1, 4), Math.Clamp(max ?? 300, 10, 2000), pid => Visible(app, pid, lvl)));
        });

        // ---------------------------------------------------------------- perspective, relationships, paths, famelines
        web.MapGet("/api/perspective", (HttpContext ctx) =>
        {
            var pid = app.Store.GetSetting("perspective." + S(ctx).Id) ?? app.RootPersonId;
            return Results.Ok(new { perspectiveId = pid, perspectiveName = pid is null ? null : app.Store.GetPerson(pid)?.DisplayName, rootPersonId = app.RootPersonId });
        });
        web.MapPost("/api/perspective", (PerspectiveRequest req, HttpContext ctx) =>
        {
            var p = req.PersonId is null ? null : app.Store.GetPerson(req.PersonId);
            if (req.PersonId is not null && (p is null || !PrivacyPolicy.CanView(p, S(ctx).AccessLevel))) return Forbidden("person not accessible");
            // Perspective is a per-device view setting: it never modifies the master graph or grants extra access.
            app.Store.SetSetting("perspective." + S(ctx).Id, req.PersonId ?? app.RootPersonId ?? "");
            return Results.Ok(new { perspectiveId = req.PersonId ?? app.RootPersonId, perspectiveName = p?.DisplayName });
        });
        web.MapGet("/api/relationship", (string? perspective, string target, HttpContext ctx) =>
        {
            var lvl = S(ctx).AccessLevel;
            var persp = perspective ?? app.Store.GetSetting("perspective." + S(ctx).Id) ?? app.RootPersonId;
            if (persp is null) return Results.BadRequest(new { error = "No perspective selected" });
            if (!Visible(app, persp, lvl) || !Visible(app, target, lvl)) return Forbidden("person not accessible");
            var r = new RelationshipCalculator(GraphSnapshot.Load(app.Db)).Calculate(persp, target);
            return Results.Ok(Filter(r, app, lvl));
        });
        web.MapGet("/api/path", (string from, string to, string? mode, bool? documentedOnly, bool? includeLeads, HttpContext ctx) =>
        {
            var lvl = S(ctx).AccessLevel;
            if (!Visible(app, from, lvl) || !Visible(app, to, lvl)) return Forbidden("person not accessible");
            var m = mode ?? PathModes.All;
            var res = new PathFinder(GraphSnapshot.Load(app.Db, PathModes.Filter(m, documentedOnly ?? false, includeLeads ?? false))).Find(from, to, m);
            var paths = res.Paths.Where(p => p.PersonIds.All(id => Visible(app, id, lvl))).ToList();
            return Results.Ok(res with { Paths = paths, Found = paths.Count > 0, Message = paths.Count > 0 ? res.Message : RelationshipResult.NoConnection });
        });
        web.MapGet("/api/famelines", (string? root, bool? includeTraditions, HttpContext ctx) =>
        {
            var lvl = S(ctx).AccessLevel;
            var r = root ?? app.Store.GetSetting("perspective." + S(ctx).Id) ?? app.RootPersonId;
            if (r is null) return Results.BadRequest(new { error = "No root person selected" });
            if (!Visible(app, r, lvl)) return Forbidden("person not accessible");
            var filter = includeTraditions == true ? GraphFilter.AllLayers() : GraphFilter.Documented();
            var res = new FameLinesEngine(GraphSnapshot.Load(app.Db, filter)).Discover(r);
            var lines = res.Lines.Where(l => Visible(app, l.AncestorId, lvl)).Select(l => l with { FamousRelatives = l.FamousRelatives.Where(f => f.LineFromAncestor.All(s => Visible(app, s.PersonId, lvl))).ToList() }).ToList();
            return Results.Ok(new { res.RootId, res.RootName, res.AncestorsExplored, res.DeepestGeneration, res.DescendantsScanned, famousCount = lines.Sum(l => l.FamousRelatives.Count) + lines.Count(l => l.IsFamousAncestor), lines, frontier = res.Frontier.Select(f => new { id = f.Id, name = f.Name, generation = f.Generation }) });
        });
        web.MapPost("/api/famelines/extend", (PerspectiveRequest req, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            var root = req.PersonId ?? app.RootPersonId;
            if (root is null) return Results.BadRequest(new { error = "No root person" });
            try
            {
                var id = app.Research.CreateRun(new ResearchRunSpec { Title = "FameLines: extend ancestry of " + app.Store.GetPerson(root)?.DisplayName, Mode = ResearchModes.FameLines, RootPersonId = root, MaxDepth = 0, MaxPeople = 5000, RequestedBy = "iphone:" + S(ctx).DeviceName });
                return Results.Ok(new { runId = id });
            }
            catch (Exception ex) { return Results.BadRequest(new { error = ex.Message }); }
        });

        // ---------------------------------------------------------------- research
        web.MapGet("/api/research/runs", () => Results.Ok(app.Research.Runs()));
        web.MapGet("/api/research/runs/{id}/tasks", (string id) => Results.Ok(app.Research.Tasks(id)));
        web.MapPost("/api/research/runs", (ResearchRunSpec spec, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            try { return Results.Ok(new { runId = app.Research.CreateRun(spec with { RequestedBy = "iphone:" + S(ctx).DeviceName }) }); }
            catch (UnauthorizedAccessException ex) { return Forbidden(ex.Message); }
            catch (Exception ex) { return Results.BadRequest(new { error = ex.Message }); }
        });
        web.MapPost("/api/research/runs/{id}/{action}", (string id, string action, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            var status = action switch { "pause" => "paused", "resume" => "active", "stop" => "stopped", _ => null };
            if (status is null) return Results.BadRequest();
            app.Research.SetRunStatus(id, status, "iphone:" + S(ctx).DeviceName);
            return Results.Ok();
        });
        web.MapPost("/api/research/{action}", (string action, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            if (action is not ("pause-all" or "resume-all")) return Results.BadRequest();
            app.Research.GloballyPaused = action == "pause-all";
            return Results.Ok(new { paused = app.Research.GloballyPaused });
        });

        // ---------------------------------------------------------------- review: findings, duplicates, merges
        web.MapGet("/api/findings", (HttpContext ctx) => Results.Ok(app.Veritas.PendingFindings().Concat(app.Veritas.RecentResearchFindings(50)).DistinctBy(f => f.Relationship.Id)
            .Where(f => Visible(app, f.Relationship.FromId, S(ctx).AccessLevel) && Visible(app, f.Relationship.ToId, S(ctx).AccessLevel))));
        web.MapPost("/api/findings/{id}/{decision}", (string id, string decision, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            app.Veritas.Decide(id, decision == "approve", "iphone:" + S(ctx).DeviceName);
            return Results.Ok();
        });
        web.MapGet("/api/duplicates", (HttpContext ctx) => Owner(ctx) ? Results.Ok(app.Identity.Candidates()) : Forbidden("owner access required"));
        web.MapPost("/api/duplicates/{id}/merge", (string id, MergeRequest req, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            var c = app.Identity.Candidates().FirstOrDefault(x => x.Id == id);
            if (c is null) return Results.NotFound();
            var survivor = req.SurvivorId ?? c.AId;
            var merged = survivor == c.AId ? c.BId : c.AId;
            return Results.Ok(new { mergeId = app.Identity.Merge(survivor, merged, "iphone:" + S(ctx).DeviceName, id) });
        });
        web.MapPost("/api/duplicates/{id}/distinct", (string id, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            app.Identity.MarkDistinct(id, "iphone:" + S(ctx).DeviceName); return Results.Ok();
        });
        web.MapGet("/api/merges", (HttpContext ctx) => Owner(ctx) ? Results.Ok(app.Identity.MergeHistory().Select(m => new { id = m.Id, survivorId = m.SurvivorId, mergedId = m.MergedId, mergedAt = m.MergedAt, reversedAt = m.ReversedAt, survivorName = app.Store.GetPerson(m.SurvivorId, false)?.DisplayName, mergedName = app.Store.GetPerson(m.MergedId, false)?.DisplayName })) : Forbidden("owner access required"));
        web.MapPost("/api/merges/{id}/reverse", (string id, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            app.Identity.ReverseMerge(id, "iphone:" + S(ctx).DeviceName); return Results.Ok();
        });
        web.MapGet("/api/contradictions", () => Results.Ok(app.Veritas.DetectContradictions().Take(200)));

        // ---------------------------------------------------------------- JARVIS, skills, media
        web.MapPost("/api/jarvis", async (JarvisRequest req, HttpContext ctx) =>
        {
            var s = S(ctx);
            if (s.AccessLevel != AccessLevels.Owner && req.Text.TrimStart().StartsWith("research", StringComparison.OrdinalIgnoreCase)) return Forbidden("owner access required to start research");
            var persp = app.Store.GetSetting("perspective." + s.Id) ?? app.RootPersonId;
            var r = await app.Jarvis.HandleAsync(req.Text, persp, "iphone:" + s.DeviceName, s.AccessLevel, ctx.RequestAborted);
            return Results.Ok(new { r.Answer, r.Intent, r.Plan, r.UsedLanguageModel });
        });
        web.MapGet("/api/jarvis/memory", (HttpContext ctx) => Owner(ctx) ? Results.Ok(app.Jarvis.Memory().Select(m => new { m.Kind, m.Key, m.Content, m.At })) : Forbidden("owner access required"));
        web.MapGet("/api/skills", () => Results.Ok(app.Evolution.All().Select(SkillDto.From)));
        web.MapGet("/api/skills/gaps", () => Results.Ok(app.Evolution.CapabilityGaps()));
        web.MapPost("/api/skills/{id}/{action}", async (string id, string action, HttpContext ctx) =>
        {
            if (!Owner(ctx)) return Forbidden("owner access required");
            var actor = "iphone:" + S(ctx).DeviceName;
            switch (action)
            {
                case "test": return Results.Ok(SkillDto.From(await app.Evolution.TestAsync(id, ctx.RequestAborted)));
                case "install": try { return Results.Ok(SkillDto.From(app.Evolution.Install(id, actor))); } catch (InvalidOperationException ex) { return Results.BadRequest(new { error = ex.Message }); }
                case "reject": app.Evolution.Reject(id, actor); return Results.Ok();
                case "rollback": return Results.Ok(app.Evolution.Rollback(id, actor) is { } m ? SkillDto.From(m) : null);
                default: return Results.BadRequest();
            }
        });
        web.MapGet("/api/media", () => Results.Ok(app.Media.All().Select(m => new { m.Id, m.Title, m.Kind, m.Url, m.Permission, m.Status, m.Progress, m.Error, m.CreatedAt, hasTranscript = m.Transcript is not null, hasOcr = m.OcrText is not null })));
        web.MapGet("/api/social/accounts", (HttpContext ctx) => Owner(ctx) ? Results.Ok(app.Social.AccountsWithCapabilities()) : Forbidden("owner access required"));
        web.MapGet("/api/social/contacts", (bool? mutual, string? group, HttpContext ctx) => Owner(ctx) ? Results.Ok(app.Social.Contacts(group, mutual ?? false, 2000)) : Forbidden("owner access required"));

        // ---------------------------------------------------------------- live updates (WebSocket + SSE)
        web.Map("/api/live", async (HttpContext ctx) =>
        {
            if (!ctx.WebSockets.IsWebSocketRequest) { ctx.Response.StatusCode = 400; return; }
            using var ws = await ctx.WebSockets.AcceptWebSocketAsync();
            var ch = Channel.CreateBounded<ActivityEvent>(new BoundedChannelOptions(500) { FullMode = BoundedChannelFullMode.DropOldest });
            void Handler(ActivityEvent e) => ch.Writer.TryWrite(e);
            app.Log.Published += Handler;
            try
            {
                var hello = JsonSerializer.SerializeToUtf8Bytes(new { type = "hello", stats = app.Store.Stats() }, GraphStore.JsonOpts);
                await ws.SendAsync(hello, WebSocketMessageType.Text, true, ctx.RequestAborted);
                var recv = ws.ReceiveAsync(new byte[256], ctx.RequestAborted);
                while (ws.State == WebSocketState.Open)
                {
                    var read = ch.Reader.WaitToReadAsync(ctx.RequestAborted).AsTask();
                    var done = await Task.WhenAny(read, recv, Task.Delay(TimeSpan.FromSeconds(15), ctx.RequestAborted));
                    if (done == recv) break;
                    if (done == read)
                        while (ch.Reader.TryRead(out var e))
                            await ws.SendAsync(JsonSerializer.SerializeToUtf8Bytes(new { type = "activity", @event = e }, GraphStore.JsonOpts), WebSocketMessageType.Text, true, ctx.RequestAborted);
                    else
                        await ws.SendAsync(JsonSerializer.SerializeToUtf8Bytes(new { type = "heartbeat", ts = DateTimeOffset.UtcNow, paused = app.Research.GloballyPaused }, GraphStore.JsonOpts), WebSocketMessageType.Text, true, ctx.RequestAborted);
                }
            }
            catch (Exception) { /* client went away */ }
            finally { app.Log.Published -= Handler; }
        });
        web.MapGet("/api/live/sse", async (HttpContext ctx) =>
        {
            ctx.Response.Headers.ContentType = "text/event-stream";
            ctx.Response.Headers.CacheControl = "no-cache";
            var ch = Channel.CreateBounded<ActivityEvent>(500);
            void Handler(ActivityEvent e) => ch.Writer.TryWrite(e);
            app.Log.Published += Handler;
            try
            {
                await foreach (var e in ch.Reader.ReadAllAsync(ctx.RequestAborted))
                {
                    await ctx.Response.WriteAsync($"id: {e.Id}\nevent: activity\ndata: {JsonSerializer.Serialize(e, GraphStore.JsonOpts)}\n\n", ctx.RequestAborted);
                    await ctx.Response.Body.FlushAsync(ctx.RequestAborted);
                }
            }
            catch (OperationCanceledException) { }
            finally { app.Log.Published -= Handler; }
        });
    }

    private static bool Visible(WorldTreeApp app, string personId, string level)
    {
        if (level == AccessLevels.Owner) return true;
        var p = app.Store.GetPerson(personId);
        return p is not null && PrivacyPolicy.CanView(p, level);
    }

    private static RelationshipResult Filter(RelationshipResult r, WorldTreeApp app, string lvl) =>
        lvl == AccessLevels.Owner ? r : r with { Findings = r.Findings.Where(f => f.Chain.All(s => Visible(app, s.PersonId, lvl)) && f.CommonAncestorIds.All(a => Visible(app, a, lvl))).ToList() };

    private static string Describe(Relationship r, string selfId)
    {
        var outward = r.FromId == selfId;
        return r.Type switch
        {
            RelTypes.BiologicalParent => outward ? "parent of" : "child of",
            RelTypes.AdoptiveParent => outward ? "adoptive parent of" : "adopted child of",
            RelTypes.StepParent => outward ? "stepparent of" : "stepchild of",
            RelTypes.Godparent => outward ? "godparent of" : "godchild of",
            RelTypes.Successor => outward ? "was succeeded by" : "succeeded",
            _ => RelTypes.Catalog.TryGetValue(r.Type, out var m) ? m.Label : r.Type,
        };
    }
}

public sealed record PairRequest(string Code, string? DeviceName);
public sealed record PerspectiveRequest(string? PersonId);
public sealed record MergeRequest(string? SurvivorId);
public sealed record JarvisRequest(string Text);

public sealed record PersonDto(string Id, string Name, string? GivenName, string? Surname, string Sex, string? BirthDate, string? BirthPlace, string? DeathDate, string? DeathPlace,
    int? BirthYear, int? DeathYear, bool IsLiving, string Category, string Layer, string Visibility, string? Occupation, string? Summary, bool IsTestFixture, List<string> AlternateNames, Dictionary<string, string> ExternalIds)
{
    public static PersonDto From(Person p) => new(p.Id, p.DisplayName, p.GivenName, p.Surname, p.Sex, p.BirthDate, p.BirthPlace, p.DeathDate, p.DeathPlace, p.BirthYear, p.DeathYear,
        p.IsLiving, p.Category, p.Layer, p.Visibility, p.Occupation, p.Summary, p.IsTestFixture, p.AlternateNames, p.ExternalIds.Where(k => !k.Key.StartsWith("gedcom-xref")).ToDictionary());
}

public sealed record SkillDto(string Id, string Name, string Version, string Description, List<string> Permissions, List<string> Dependencies, string? TestResults, string SecurityStatus, string Compatibility, string InstallStatus, string Origin, int ErrorCount, string? CreatedAt)
{
    public static SkillDto From(Core.Evolution.SkillManifest m) => new(m.Id, m.Name, m.Version, m.Description, m.Permissions, m.Dependencies, m.TestResults, m.SecurityStatus, m.Compatibility, m.InstallStatus, m.Origin, m.ErrorCount, m.CreatedAt);
}
