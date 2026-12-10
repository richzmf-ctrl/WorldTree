using System.Text.Json;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;
using WorldTree.Core.Identity;
using WorldTree.Core.Security;

namespace WorldTree.Core.Research;

public static class ResearchModes
{
    public const string Family = "family";              // parents, children, spouses (genealogy)
    public const string FameLines = "famelines";        // unlimited ancestry upward + famous-descendant line tracing
    public const string PublicFigure = "public_figure"; // family + professional / productions
    public const string Historical = "historical";      // family + succession / historical associations
    public const string Community = "community";        // opted-in participants only (consent required)
}

public sealed record ResearchRunSpec
{
    public string Title { get; init; } = "Research assignment";
    public string Mode { get; init; } = ResearchModes.Family;
    public string? RootPersonId { get; init; }
    public string? RootWikidataKey { get; init; }
    public string? RootName { get; init; }
    /// <summary>0 = unlimited depth (FameLines default). People/time/budget limits still apply.</summary>
    public int MaxDepth { get; init; } = 3;
    public int MaxPeople { get; init; } = 250;
    public List<string> AllowedSources { get; init; } = ["wikidata"];
    public int DailyTaskBudget { get; init; } = 2000;
    public int TimeLimitMinutes { get; init; } = 480;
    public int FamousMinSitelinks { get; init; } = 20;
    public string RequestedBy { get; init; } = "desktop";
}

public sealed record ResearchRun(string Id, string Title, string Mode, string RootSubject, int MaxDepth, int MaxPeople, string Status, int PeopleAdded, int RelationshipsAdded, int TasksDone, int Pending, int Running, int Failed, string? StopReason, string StartedAt, string? FinishedAt, string RequestedBy);
public sealed record ResearchTask(string Id, string RunId, string Kind, string Subject, int Depth, string Status, int Attempts, string? Error, string? Result, string UpdatedAt);

/// <summary>
/// Persistent, resumable research queue and worker pool. Tasks live in SQLite; a worker leases a
/// task atomically, runs it, and commits its results + the run counters in one transaction (the
/// checkpoint). On startup, tasks left 'running' by a crash/restart are returned to the queue.
/// Boundaries (depth, people, time, daily budget, source allow-list, GUARDIAN eligibility) are
/// enforced on every task, and a (run, kind, subject) uniqueness constraint prevents loops.
/// </summary>
public sealed class ResearchEngine : IDisposable
{
    private readonly GraphStore _store;
    private readonly Guardian _guardian;
    private readonly WikidataClient _wd;
    private readonly string _workerId = Environment.MachineName + ":" + Environment.ProcessId;
    private CancellationTokenSource? _cts;
    private readonly List<Task> _workers = [];
    public int WorkerCount { get; private set; }
    public bool IsRunning => _cts is { IsCancellationRequested: false };
    public long TasksCompletedThisSession;
    public event Action? Changed;

    public ResearchEngine(GraphStore store, Guardian guardian, WikidataClient wd)
    {
        _store = store; _guardian = guardian; _wd = wd;
    }

    // ------------------------------------------------------------------ assignments
    public string CreateRun(ResearchRunSpec spec)
    {
        foreach (var s in spec.AllowedSources)
        {
            var cap = SourceRegistry.Get(s) ?? throw new ArgumentException($"Unknown source '{s}'.");
            if (!cap.AutomatedAccessAllowed || !cap.Implemented) throw new InvalidOperationException($"Source '{s}' does not permit/implement automated research: {cap.Notes}");
        }
        string subject; string kind;
        if (spec.RootPersonId is not null)
        {
            var p = _store.GetPerson(spec.RootPersonId) ?? throw new KeyNotFoundException("Root person not found.");
            var d = _guardian.CanResearch(p, spec.Mode);
            if (!d.Allowed && !(spec.Mode == ResearchModes.FameLines && p.Visibility != "public"))
            {
                // FameLines on the owner's own private tree: the private root itself is never sent anywhere;
                // research starts from its eligible (deceased) ancestors instead.
                _store.Log.Audit(spec.RequestedBy, "research.blocked", p.Id, d.Reason);
                throw new UnauthorizedAccessException("GUARDIAN blocked this assignment: " + d.Reason);
            }
            subject = p.Id; kind = "local";
        }
        else if (spec.RootWikidataKey is not null) { subject = spec.RootWikidataKey; kind = "expand"; }
        else if (spec.RootName is not null) { subject = spec.RootName; kind = "search"; }
        else throw new ArgumentException("A research root is required.");

        var runId = Database.NewId();
        _store.Db.Write((c, t) =>
        {
            Database.Exec(c, """
                INSERT INTO research_runs(id,title,mode,root_subject,max_depth,max_people,allowed_sources,daily_task_budget,time_limit_minutes,status,requested_by,started_at)
                VALUES($i,$ti,$m,$r,$d,$p,$s,$b,$tl,'active',$rb,$n)
                """, new { i = runId, ti = spec.Title, m = spec.Mode, r = subject, d = spec.MaxDepth, p = spec.MaxPeople, s = JsonSerializer.Serialize(spec.AllowedSources), b = spec.DailyTaskBudget, tl = spec.TimeLimitMinutes, rb = spec.RequestedBy, n = Database.Now() }, t);
            Database.Exec(c, "INSERT INTO settings(key,value) VALUES($k,$v) ON CONFLICT(key) DO UPDATE SET value=excluded.value", new { k = "run.famousMin." + runId, v = spec.FamousMinSitelinks.ToString() }, t);
            Enqueue(c, t, runId, kind, subject, 0, 10);
        });
        _store.Log.Record("CORE", "run.created", $"Research assignment \"{spec.Title}\" created ({spec.Mode}).", runId);
        _store.Log.Audit(spec.RequestedBy, "research.create", runId, spec.Mode);
        Changed?.Invoke();
        return runId;
    }

    private static bool Enqueue(Microsoft.Data.Sqlite.SqliteConnection c, Microsoft.Data.Sqlite.SqliteTransaction t, string runId, string kind, string subject, int depth, int priority) =>
        Database.Exec(c, "INSERT OR IGNORE INTO research_tasks(id,run_id,kind,subject,depth,priority,status,created_at,updated_at) VALUES($i,$r,$k,$s,$d,$p,'pending',$n,$n)",
            new { i = Database.NewId(), r = runId, k = kind, s = subject, d = depth, p = priority, n = Database.Now() }, t) > 0;

    public void SetRunStatus(string runId, string status, string actor, string? reason = null)
    {
        _store.Db.Exec("UPDATE research_runs SET status=$s, stop_reason=COALESCE($r,stop_reason), finished_at=CASE WHEN $s IN ('completed','stopped') THEN $n ELSE finished_at END WHERE id=$i",
            new { s = status, r = reason, n = Database.Now(), i = runId });
        _store.Log.Record("CORE", "run." + status, $"Research assignment {status}{(reason is null ? "" : ": " + reason)}.", runId);
        _store.Log.Audit(actor, "research." + status, runId, reason);
        Changed?.Invoke();
    }

    public bool GloballyPaused
    {
        get => _store.GetSetting("research.paused") == "1";
        set { _store.SetSetting("research.paused", value ? "1" : "0"); _store.Log.Record("CORE", value ? "research.paused" : "research.resumed", value ? "All research paused." : "Research resumed."); Changed?.Invoke(); }
    }

    public List<ResearchRun> Runs(int limit = 50) => _store.Db.Query("""
        SELECT r.*, (SELECT COUNT(*) FROM research_tasks t WHERE t.run_id=r.id AND t.status IN ('pending','retry')) AS pend,
                    (SELECT COUNT(*) FROM research_tasks t WHERE t.run_id=r.id AND t.status='running') AS runn,
                    (SELECT COUNT(*) FROM research_tasks t WHERE t.run_id=r.id AND t.status IN ('failed','blocked')) AS fail
        FROM research_runs r ORDER BY r.started_at DESC LIMIT $l
        """, new { l = limit }, r => new ResearchRun(r.GetString(0), Database.Str(r, "title")!, Database.Str(r, "mode")!, Database.Str(r, "root_subject")!,
            (int)Database.Long(r, "max_depth"), (int)Database.Long(r, "max_people"), Database.Str(r, "status")!, (int)Database.Long(r, "people_added"),
            (int)Database.Long(r, "relationships_added"), (int)Database.Long(r, "tasks_done"), (int)Database.Long(r, "pend"), (int)Database.Long(r, "runn"), (int)Database.Long(r, "fail"),
            Database.Str(r, "stop_reason"), Database.Str(r, "started_at")!, Database.Str(r, "finished_at"), Database.Str(r, "requested_by")!));

    public List<ResearchTask> Tasks(string runId, int limit = 200) => _store.Db.Query(
        "SELECT id,run_id,kind,subject,depth,status,attempts,error,result,updated_at FROM research_tasks WHERE run_id=$r ORDER BY updated_at DESC LIMIT $l",
        new { r = runId, l = limit }, r => new ResearchTask(r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), r.GetInt32(4), r.GetString(5), r.GetInt32(6), Database.Str(r, "error"), Database.Str(r, "result"), r.GetString(9)));

    // ------------------------------------------------------------------ worker pool
    /// <summary>Returns tasks orphaned by a crash/restart to the queue. Called once at startup.</summary>
    public int RecoverInterrupted()
    {
        var n = _store.Db.Exec("UPDATE research_tasks SET status='pending', lease_owner=NULL, updated_at=$n WHERE status='running'", new { n = Database.Now() });
        if (n > 0) _store.Log.Record("CORE", "recovery", $"Resumed {n} research task(s) interrupted by a shutdown or restart.");
        return n;
    }

    public void Start(int workers)
    {
        Stop();
        RecoverInterrupted();
        WorkerCount = Math.Max(1, workers);
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        for (var i = 0; i < WorkerCount; i++) _workers.Add(Task.Run(() => WorkerLoop(ct), ct));
        _store.Log.Record("OPTIMIZER", "workers.started", $"{WorkerCount} research worker(s) started.");
    }

    public void Stop()
    {
        if (_cts is null) return;
        _cts.Cancel();
        try { Task.WaitAll([.. _workers], TimeSpan.FromSeconds(10)); } catch { /* cancelled */ }
        _workers.Clear();
        _cts.Dispose(); _cts = null;
        // Anything still marked running by this process goes back to the queue.
        _store.Db.Exec("UPDATE research_tasks SET status='pending', lease_owner=NULL WHERE status='running' AND lease_owner=$w", new { w = _workerId });
    }

    private async Task WorkerLoop(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            bool worked = false;
            try
            {
                _store.SetSetting("hq.heartbeat", Database.Now());
                if (!GloballyPaused) worked = await RunOneAsync(ct);
            }
            catch (OperationCanceledException) { break; }
            catch (Exception ex) { _store.Log.Record("CORE", "worker.error", "Worker error: " + ex.Message); }
            if (!worked) { try { await Task.Delay(1500, ct); } catch (OperationCanceledException) { break; } }
        }
    }

    /// <summary>Leases and executes one task. Returns false when nothing was runnable.</summary>
    public async Task<bool> RunOneAsync(CancellationToken ct = default)
    {
        EnforceRunBoundaries();
        var task = Lease();
        if (task is null) return false;
        var (id, runId, kind, subject, depth, attempts) = task.Value;
        var run = Runs(500).First(r => r.Id == runId);
        try
        {
            var result = await ExecuteAsync(run, kind, subject, depth, ct);
            _store.Db.Write((c, t) =>
            {
                Database.Exec(c, "UPDATE research_tasks SET status='done', result=$res, error=NULL, lease_owner=NULL, updated_at=$n WHERE id=$i", new { i = id, res = result, n = Database.Now() }, t);
                Database.Exec(c, "UPDATE research_runs SET tasks_done=tasks_done+1 WHERE id=$r", new { r = runId }, t);
            });
            Interlocked.Increment(ref TasksCompletedThisSession);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            _store.Db.Exec("UPDATE research_tasks SET status='pending', lease_owner=NULL WHERE id=$i", new { i = id });
            throw;
        }
        catch (Exception ex) when (ex is TransientSourceException or HttpRequestException or TaskCanceledException)
        {
            var retry = attempts + 1 < 5;
            var delay = (ex as TransientSourceException)?.RetryAfter ?? TimeSpan.FromSeconds(Math.Pow(4, attempts + 1));
            _store.Db.Exec("UPDATE research_tasks SET status=$s, attempts=attempts+1, error=$e, next_attempt_at=$na, lease_owner=NULL, updated_at=$n WHERE id=$i",
                new { s = retry ? "retry" : "failed", e = ex.Message, na = DateTimeOffset.UtcNow.Add(delay).ToString("O"), n = Database.Now(), i = id });
            _store.Db.Exec("INSERT INTO source_failures(adapter,subject,error,at) VALUES('wikidata',$s,$e,$n)", new { s = subject, e = ex.Message, n = Database.Now() });
            _store.Log.Record("ARCHIVE", "source.failure", $"Source request failed ({ex.Message}); {(retry ? "will retry" : "giving up")}.", runId);
        }
        catch (Exception ex)
        {
            _store.Db.Exec("UPDATE research_tasks SET status='failed', attempts=attempts+1, error=$e, lease_owner=NULL, updated_at=$n WHERE id=$i", new { e = ex.Message, n = Database.Now(), i = id });
            _store.Log.Record("CORE", "task.failed", $"Research task failed: {ex.Message}", runId);
        }
        CompleteRunsIfDrained();
        Changed?.Invoke();
        return true;
    }

    private (string Id, string RunId, string Kind, string Subject, int Depth, int Attempts)? Lease() => _store.Db.Write((c, t) =>
        Database.Query(c, """
            UPDATE research_tasks SET status='running', lease_owner=$w, updated_at=$n
            WHERE id = (SELECT t.id FROM research_tasks t JOIN research_runs r ON r.id=t.run_id
                        WHERE r.status='active' AND (t.status='pending' OR (t.status='retry' AND t.next_attempt_at <= $n))
                        ORDER BY t.priority DESC, t.depth ASC, t.created_at ASC LIMIT 1)
            RETURNING id, run_id, kind, subject, depth, attempts
            """, new { w = _workerId, n = Database.Now() }, r => (r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3), r.GetInt32(4), r.GetInt32(5)), t)
        .Select(x => ((string, string, string, string, int, int)?)x).FirstOrDefault());

    private void EnforceRunBoundaries()
    {
        foreach (var run in Runs(200).Where(r => r.Status == "active"))
        {
            var spec = _store.Db.Query("SELECT time_limit_minutes, daily_task_budget FROM research_runs WHERE id=$i", new { i = run.Id }, r => (r.GetInt32(0), r.GetInt32(1))).First();
            if (DateTimeOffset.Parse(run.StartedAt).AddMinutes(spec.Item1) < DateTimeOffset.UtcNow) { SetRunStatus(run.Id, "stopped", "system", "time limit reached"); continue; }
            var today = DateTime.UtcNow.ToString("yyyy-MM-dd");
            var doneToday = _store.Db.Scalar<long?>("SELECT COUNT(*) FROM research_tasks WHERE run_id=$r AND status='done' AND substr(updated_at,1,10)=$d", new { r = run.Id, d = today }) ?? 0;
            if (doneToday >= spec.Item2) { SetRunStatus(run.Id, "paused", "system", "daily processing budget reached; resume tomorrow or raise the budget"); continue; }
            if (run.PeopleAdded >= run.MaxPeople) SetRunStatus(run.Id, "completed", "system", "maximum individuals reached");
        }
    }

    private void CompleteRunsIfDrained()
    {
        foreach (var run in Runs(200).Where(r => r.Status == "active" && r.Pending == 0 && r.Running == 0))
        {
            SetRunStatus(run.Id, "completed", "system", run.TasksDone == 0 ? "required evidence could not be obtained" : "all eligible branches researched within the boundaries");
            _store.Log.Record("CORE", "run.completed.notify", $"Research complete: \"{run.Title}\" — {run.PeopleAdded} people, {run.RelationshipsAdded} relationships added.", run.Id);
        }
    }

    // ------------------------------------------------------------------ task execution
    private int FamousMin(string runId) => int.TryParse(_store.GetSetting("run.famousMin." + runId), out var n) ? n : 20;

    private async Task<string> ExecuteAsync(ResearchRun run, string kind, string subject, int depth, CancellationToken ct)
    {
        switch (kind)
        {
            case "local":
            {   // Start from a local person: use its Wikidata id, or eligible ancestors for FameLines.
                var p = _store.GetPerson(subject)!;
                if (p.ExternalIds.TryGetValue("wikidata", out var q))
                {
                    _store.Db.Write((c, t) => Enqueue(c, t, run.Id, "expand", q, depth, 10));
                    return $"linked to {q}";
                }
                var g = Graph.GraphSnapshot.Load(_store.Db);
                var ancestors = Graph.RelationshipCalculator.Ancestors(g, p.Id, new HashSet<string> { RelTypes.BiologicalParent });
                var queued = 0;
                foreach (var (aid, (gen, _, _)) in ancestors.Where(a => a.Key != p.Id))
                {
                    var ap = _store.GetPerson(aid)!;
                    if (ap.ExternalIds.TryGetValue("wikidata", out var aq)) { _store.Db.Write((c, t) => Enqueue(c, t, run.Id, "expand", aq, gen, 9)); queued++; }
                    else if (!ap.IsLiving && !g.Parents(aid, new HashSet<string> { RelTypes.BiologicalParent }).Any())
                    {   // end-of-line deceased ancestor: try to identify it in Wikidata (frontier extension)
                        _store.Db.Write((c, t) => Enqueue(c, t, run.Id, "resolve", aid, gen, 8)); queued++;
                    }
                }
                _store.Log.Record("ANCESTRY", "frontier", $"Queued {queued} ancestor research task(s) from {p.DisplayName}'s tree (deepest frontier first).", run.Id);
                return $"queued {queued} ancestors";
            }
            case "search":
            {
                var hits = await _wd.SearchAsync(subject, 5, ct);
                var ents = await _wd.GetEntitiesAsync(hits.Select(h => h.Key), ct);
                var humans = ents.Values.Where(e => e.IsHuman).OrderByDescending(e => e.Sitelinks).ToList();
                if (humans.Count == 0) return "no matching human found";
                var top = humans[0];
                if (humans.Count > 1 && humans[1].Sitelinks * 3 > top.Sitelinks)
                    _store.Log.Record("IDENTITY", "ambiguous", $"\"{subject}\" is ambiguous ({humans.Count} candidates); researching the best-documented match {top.Name} ({top.Key}). Review the identity if this is wrong.", run.Id);
                _store.Db.Write((c, t) => Enqueue(c, t, run.Id, "expand", top.Key, depth, 10));
                return $"resolved to {top.Key}";
            }
            case "resolve":
                return await ResolveLocalAsync(run, subject, depth, ct);
            case "expand":
                return await ExpandAsync(run, subject, depth, ct);
            case "famous_descendants":
            {
                var hits = await _wd.FamousDescendantsAsync(subject, FamousMin(run.Id), 40, ct);
                var n = 0;
                _store.Db.Write((c, t) => { foreach (var h in hits) if (Enqueue(c, t, run.Id, "trace_line", h.Key + "|" + subject, depth, 5)) n++; });
                if (hits.Count > 0) _store.Log.Record("PATHFINDER", "famelines.hits", $"FameLines: {hits.Count} famous descendant(s) found for an ancestor (e.g. {string.Join(", ", hits.Take(3).Select(h => h.Label))}). Tracing lines.", run.Id);
                return $"{hits.Count} famous descendants";
            }
            case "trace_line":
                return await TraceLineAsync(run, subject, ct);
            case "filmography":
            {
                var hits = await _wd.FilmographyAsync(subject, 60, ct);
                var pid = _store.FindByExternalId("wikidata", subject);
                if (pid is null) return "person not local";
                var src = _store.AddSource(new Source { Title = "Wikidata filmography query", Url = $"https://www.wikidata.org/wiki/{subject}", Kind = SourceKinds.Database, OriginKey = "wikidata:" + subject });
                foreach (var h in hits)
                {
                    var ent = _store.UpsertEntity("production", h.Label, null, "wikidata:" + h.Key);
                    _store.AddParticipation(pid, ent.Id, "credited", RelStatus.Unverified, src.Id);
                }
                if (hits.Count > 0) _store.Log.Record("HOLLYWOOD", "credits", $"Added {hits.Count} production credit(s) for {_store.GetPerson(pid)?.DisplayName}.", run.Id);
                return $"{hits.Count} productions";
            }
            default:
                throw new InvalidOperationException($"Unknown task kind '{kind}'.");
        }
    }

    private async Task<string> ResolveLocalAsync(ResearchRun run, string personId, int depth, CancellationToken ct)
    {
        var p = _store.GetPerson(personId);
        if (p is null) return "person missing";
        var decision = _guardian.CanResearch(p, run.Mode);
        if (!decision.Allowed) { _store.Log.Record("GUARDIAN", "blocked", $"Skipped a profile: {decision.Reason}", run.Id); return "blocked: " + decision.Reason; }
        var hits = await _wd.SearchAsync(p.DisplayName, 7, ct);
        var ents = await _wd.GetEntitiesAsync(hits.Select(h => h.Key), ct);
        var matches = ents.Values.Where(e => e.IsHuman).Select(e => (e, cmp: CompareExternal(p, e))).Where(x => x.cmp >= 0.8).OrderByDescending(x => x.cmp).ToList();
        if (matches.Count == 1 || (matches.Count > 1 && matches[0].cmp - matches[1].cmp > 0.15))
        {
            var m = matches[0].e;
            _store.AddExternalId(p.Id, "wikidata", m.Key, verified: false);
            _store.AddEvidence(new Evidence(Database.NewId(), null, p.Id, null, $"Identified as Wikidata {m.Key} ({m.Description}) by name + dates", null, null, "IDENTITY", "candidate"));
            _store.Log.Record("IDENTITY", "resolved", $"Matched {p.DisplayName} to Wikidata {m.Key} using name and life dates.", run.Id);
            _store.Db.Write((c, t) => Enqueue(c, t, run.Id, "expand", m.Key, depth, 9));
            return $"matched {m.Key}";
        }
        return matches.Count == 0 ? "no confident match" : "ambiguous — needs review";
    }

    /// <summary>Name + life-date agreement. Name alone is never enough (requires at least one matching date).</summary>
    private static double CompareExternal(Person p, ExternalPerson e)
    {
        var name = new[] { e.Name }.Concat(e.Aliases).Max(n => Similarity.JaroWinkler(IdentityCore.Norm(n), IdentityCore.Norm(p.DisplayName)));
        var by = DateParsing.Year(e.BirthDate); var dy = DateParsing.Year(e.DeathDate);
        var dateOk = (p.BirthYear is int a && by is int b && Math.Abs(a - b) <= 1) || (p.DeathYear is int c2 && dy is int d && Math.Abs(c2 - d) <= 1);
        var dateConflict = (p.BirthYear is int a2 && by is int b2 && Math.Abs(a2 - b2) > 3);
        if (!dateOk || dateConflict) return 0;
        return name;
    }

    private (string Category, bool Living, bool Minor) Classify(ExternalPerson e)
    {
        var by = DateParsing.Year(e.BirthDate);
        var living = e.DeathDate is null && e.Layer == EvidenceLayer.Documented && (by is null || DateTime.UtcNow.Year - by < 110);
        var minor = living && by is int y && DateTime.UtcNow.Year - y < 18;
        var cat = e.Layer is EvidenceLayer.Fictional or EvidenceLayer.Mythological ? PersonCategory.Fictional
            : living ? (e.Sitelinks >= 3 ? PersonCategory.PublicFigure : PersonCategory.Private)
            : (e.Sitelinks >= 3 ? PersonCategory.Historical : PersonCategory.Private);
        return (cat, living, minor);
    }

    /// <summary>Adds/updates a person from Wikidata. Living non-notable people and minors are never added.</summary>
    private (string? Id, bool Created) UpsertExternal(ResearchRun run, ExternalPerson e)
    {
        var (cat, living, minor) = Classify(e);
        if (minor || (living && cat == PersonCategory.Private)) return (null, false);
        var existing = _store.FindByExternalId("wikidata", e.Key);
        if (existing is not null) return (existing, false);
        var p = _store.AddPerson(new Person
        {
            DisplayName = e.Name, Sex = e.Sex, BirthDate = e.BirthDate, DeathDate = e.DeathDate, IsLiving = living,
            Category = cat, Layer = e.Layer, Visibility = Visibilities.Public, Occupation = e.Description,
            Summary = e.Description is null ? null : $"Wikidata description: {e.Description}",
            AlternateNames = e.Aliases, ExternalIds = new() { ["wikidata"] = e.Key },
        });
        _store.Db.Exec("UPDATE research_runs SET people_added=people_added+1 WHERE id=$r", new { r = run.Id });
        return (p.Id, true);
    }

    private async Task<string> ExpandAsync(ResearchRun run, string key, int depth, CancellationToken ct)
    {
        var self = (await _wd.GetEntitiesAsync([key], ct)).GetValueOrDefault(key);
        if (self is null) return "entity missing";
        var (selfId, created) = UpsertExternal(run, self);
        if (selfId is null) { _store.Log.Record("GUARDIAN", "skipped", "Skipped a living private individual or minor found in a public database.", run.Id); return "skipped (privacy)"; }
        var selfPerson = _store.GetPerson(selfId)!;
        var decision = _guardian.CanResearch(selfPerson, run.Mode);
        if (!decision.Allowed) return "blocked: " + decision.Reason;
        if (created) _store.Log.Record("ANCESTRY", "person.added", $"Researching {self.Name} ({self.Key}).", run.Id);

        var source = _store.AddSource(new Source { Title = $"Wikidata: {self.Name} ({self.Key})", Url = self.Url, Kind = SourceKinds.Database, OriginKey = "wikidata:" + self.Key, AccessPolicy = "CC0" });
        var wantTypes = run.Mode switch
        {
            ResearchModes.FameLines => new HashSet<string> { "P22", "P25", "P26" },
            ResearchModes.Family => ["P22", "P25", "P40", "P26", "P3373"],
            ResearchModes.Historical => ["P22", "P25", "P40", "P26", "P3373", "P1038", "P39/P1365", "P39/P1366", "P1066"],
            _ => ["P22", "P25", "P40", "P26", "P3373", "P1038", "P1327", "P1066", "P39/P1365", "P39/P1366"],
        };
        var links = self.Links.Where(l => wantTypes.Contains(l.Property)).ToList();
        var others = links.Count == 0 ? [] : await _wd.GetEntitiesAsync(links.Select(l => l.TargetKey), ct);
        int relsAdded = 0, nextQueued = 0;
        var unlimited = run.MaxDepth <= 0;
        foreach (var l in links)
        {
            if (!others.TryGetValue(l.TargetKey, out var o) || !o.IsHuman) continue;
            var (oid, _) = UpsertExternal(run, o);
            if (oid is null) continue;
            var (from, to) = l.Property switch
            {
                "P22" or "P25" => (oid, selfId),                     // other is parent of self
                "P40" => (selfId, oid),                               // self is parent of other
                "P39/P1365" => (oid, selfId),                         // predecessor → succeeded by self
                "P39/P1366" => (selfId, oid),
                _ => (selfId, oid),
            };
            var layer = new[] { self.Layer, o.Layer }.FirstOrDefault(x => x != EvidenceLayer.Documented) ?? EvidenceLayer.Documented;
            var req = new Relationship
            {
                FromId = from, ToId = to, Type = l.Type, Category = RelTypes.CategoryOf(l.Type), Status = RelStatus.Unverified, Layer = layer,
                Confidence = 0.7, Detail = l.Detail is null ? $"Wikidata {l.Property}" : $"Wikidata {l.Property}: {l.Detail}", StartDate = l.Start, EndDate = l.End,
                SourceId = source.Id, CreatedBy = "research:wikidata",
            };
            if (_store.AddRelationship(req).Id == req.Id) relsAdded++;

            // Queue the next hop according to mode and depth boundary.
            var goesUp = l.Property is "P22" or "P25";
            var allowed = run.Mode switch
            {
                ResearchModes.FameLines => goesUp || l.Property == "P26",
                _ => true,
            };
            if (!allowed) continue;
            var nextDepth = depth + 1;
            if (!unlimited && nextDepth > run.MaxDepth) continue;
            var priority = goesUp ? 6 : 3;
            if (run.Mode == ResearchModes.FameLines && l.Property == "P26") continue; // spouses are recorded, not expanded, in FameLines
            if (_store.Db.Write((c, t) => Enqueue(c, t, run.Id, "expand", o.Key, nextDepth, priority))) nextQueued++;
        }
        if (relsAdded > 0)
        {
            _store.Db.Exec("UPDATE research_runs SET relationships_added=relationships_added+$n WHERE id=$r", new { n = relsAdded, r = run.Id });
            _store.Log.Record("ANCESTRY", "branch.added", $"{relsAdded} documented relationship(s) recorded for {self.Name}.", run.Id);
        }
        // Participations (schools, organisations, events) as separate entities — never as friendships.
        if (run.Mode is ResearchModes.PublicFigure or ResearchModes.Historical && self.Participations.Count > 0)
        {
            var labels = await _wd.LabelsAsync(self.Participations.Select(p => p.EntityKey), ct);
            foreach (var p in self.Participations)
            {
                var ent = _store.UpsertEntity(p.EntityKind, labels.GetValueOrDefault(p.EntityKey, p.EntityKey), null, "wikidata:" + p.EntityKey);
                _store.AddParticipation(selfId, ent.Id, p.Role, RelStatus.Unverified, source.Id);
            }
        }
        if (run.Mode == ResearchModes.PublicFigure && selfPerson.Category == PersonCategory.PublicFigure)
            _store.Db.Write((c, t) => Enqueue(c, t, run.Id, "filmography", self.Key, depth, 2));
        if (run.Mode == ResearchModes.FameLines)
            _store.Db.Write((c, t) => Enqueue(c, t, run.Id, "famous_descendants", self.Key, depth, 4));
        return $"{relsAdded} relationships, {nextQueued} next";
    }

    /// <summary>Walks upward from a famous person until the shared ancestor is reached, adding every intermediate generation.</summary>
    private async Task<string> TraceLineAsync(ResearchRun run, string subject, CancellationToken ct)
    {
        var parts = subject.Split('|');
        var (famous, ancestor) = (parts[0], parts[1]);
        var back = new Dictionary<string, (string Child, ExternalLink Link)>();
        var frontier = new List<string> { famous };
        var seen = new HashSet<string> { famous };
        var cache = new Dictionary<string, ExternalPerson>();
        for (var gen = 0; gen < 120 && frontier.Count > 0 && !seen.Contains(ancestor); gen++)
        {
            var ents = await _wd.GetEntitiesAsync(frontier, ct);
            foreach (var (k, v) in ents) cache[k] = v;
            var next = new List<string>();
            foreach (var k in frontier)
                if (cache.TryGetValue(k, out var e))
                    foreach (var l in e.Links.Where(l => l.Property is "P22" or "P25"))
                        if (seen.Add(l.TargetKey)) { back[l.TargetKey] = (k, l); next.Add(l.TargetKey); }
            if (seen.Count > 3000) break;
            frontier = next;
        }
        if (!back.ContainsKey(ancestor)) return "line not found within limits";
        // Build chain ancestor → famous
        var chain = new List<string> { ancestor };
        var cur = ancestor;
        while (cur != famous) { cur = back[cur].Child; chain.Add(cur); }
        var missing = chain.Where(k => !cache.ContainsKey(k)).ToList();
        if (missing.Count > 0) foreach (var (k, v) in await _wd.GetEntitiesAsync(missing, ct)) cache[k] = v;
        string? prevId = null; var added = 0;
        foreach (var k in chain)
        {
            var (id, _) = UpsertExternal(run, cache[k]);
            if (id is null) return "line passes through a living private individual — not recorded";
            if (prevId is not null)
            {
                var src = _store.AddSource(new Source { Title = $"Wikidata: {cache[k].Name} ({k})", Url = cache[k].Url, Kind = SourceKinds.Database, OriginKey = "wikidata:" + k, AccessPolicy = "CC0" });
                _store.AddRelationship(new Relationship { FromId = prevId, ToId = id, Type = RelTypes.BiologicalParent, Category = "biological", Status = RelStatus.Unverified, Confidence = 0.7, SourceId = src.Id, CreatedBy = "research:wikidata", Detail = "Wikidata P22/P25 (FameLines trace)" });
                added++;
            }
            prevId = id;
        }
        _store.Db.Exec("UPDATE research_runs SET relationships_added=relationships_added+$n WHERE id=$r", new { n = added, r = run.Id });
        _store.Log.Record("PATHFINDER", "famelines.line", $"FameLines: traced {chain.Count - 1} generation(s) from {cache[ancestor].Name} down to {cache[famous].Name}.", run.Id);
        return $"traced {chain.Count - 1} generations";
    }

    public void Dispose() => Stop();
}
