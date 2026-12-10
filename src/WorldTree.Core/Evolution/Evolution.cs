using System.Diagnostics;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Nodes;
using WorldTree.Core.Data;

namespace WorldTree.Core.Evolution;

public static class SkillPermissions
{
    /// <summary>Pure computation on the supplied input (always granted).</summary>
    public const string Compute = "compute";
    /// <summary>Read files explicitly passed in the input (paths are checked by the sandbox).</summary>
    public const string ReadInputFiles = "read_input_files";
    /// <summary>Network access to the Wikidata API only.</summary>
    public const string NetworkWikidata = "network:wikidata";
    public static readonly string[] All = [Compute, ReadInputFiles, NetworkWikidata];
}

public sealed record SkillTest(JsonNode Input, JsonNode Expected);

public sealed record SkillManifest
{
    public string Id { get; init; } = Database.NewId();
    public required string Name { get; init; }
    public required string Version { get; init; }
    public required string Description { get; init; }
    public List<string> Permissions { get; init; } = [SkillPermissions.Compute];
    public List<string> Dependencies { get; init; } = [];
    public required string Code { get; init; }
    public List<SkillTest> Tests { get; init; } = [];
    public string? TestResults { get; init; }
    public string SecurityStatus { get; init; } = "untested";
    public string Compatibility { get; init; } = "python>=3.9; WorldFamilyTree 0.1.x";
    public string InstallStatus { get; init; } = "proposed";   // proposed | tested_passed | tested_failed | installed | superseded | rolled_back | rejected | disabled
    public string Origin { get; init; } = "template";
    public int ErrorCount { get; init; }
    public string? CreatedAt { get; init; }
}

public sealed record SandboxResult(bool Ok, JsonNode? Output, string? Error, string? Violation, double Seconds);

/// <summary>
/// Restricted execution for JARVIS skills. Each run is a fresh, isolated Python process (-I -S,
/// empty environment, temp working directory, wall-clock timeout, memory limit on POSIX). The
/// runner (sandbox_runner.py, embedded in this assembly) statically rejects disallowed imports and
/// installs a PEP 578 audit hook that denies file, network, subprocess and ctypes access beyond the
/// skill's granted permissions. Skills cannot modify the application or read credentials.
/// </summary>
public sealed class SkillSandbox
{
    public string? PythonPath { get; }
    private readonly string _runnerPath;
    public TimeSpan Timeout { get; set; } = TimeSpan.FromSeconds(10);

    public SkillSandbox(string workDir, string? pythonPath = null)
    {
        PythonPath = pythonPath ?? FindPython();
        Directory.CreateDirectory(workDir);
        _runnerPath = Path.Combine(workDir, "sandbox_runner.py");
        File.WriteAllText(_runnerPath, EmbeddedResource("sandbox_runner.py"));
    }

    public bool Available => PythonPath is not null;

    public static string EmbeddedResource(string name)
    {
        var asm = typeof(SkillSandbox).Assembly;
        var res = asm.GetManifestResourceNames().First(n => n.EndsWith(name, StringComparison.Ordinal));
        using var s = asm.GetManifestResourceStream(res)!;
        using var r = new StreamReader(s);
        return r.ReadToEnd();
    }

    public static string? FindPython()
    {
        foreach (var candidate in OperatingSystem.IsWindows() ? new[] { "py", "python", "python3" } : ["python3", "python"])
        {
            try
            {
                var psi = new ProcessStartInfo(candidate, candidate == "py" ? "-3 -c \"import sys;print(sys.executable)\"" : "-c \"import sys;print(sys.executable)\"")
                { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true };
                using var p = Process.Start(psi)!;
                var outp = p.StandardOutput.ReadToEnd().Trim();
                if (p.WaitForExit(5000) && p.ExitCode == 0 && File.Exists(outp)) return outp;
            }
            catch { /* not installed */ }
        }
        return null;
    }

    public async Task<SandboxResult> RunAsync(string code, JsonNode input, IEnumerable<string> permissions, CancellationToken ct = default, IEnumerable<string>? allowedFiles = null)
    {
        if (PythonPath is null) return new(false, null, "Python 3 is not installed; skills cannot run. Install Python 3.9+ from python.org.", null, 0);
        var temp = Directory.CreateTempSubdirectory("wft-skill-");
        var sw = Stopwatch.StartNew();
        try
        {
            var psi = new ProcessStartInfo(PythonPath) { RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = temp.FullName };
            psi.ArgumentList.Add("-I"); psi.ArgumentList.Add("-S"); psi.ArgumentList.Add("-B");
            psi.ArgumentList.Add(_runnerPath);
            psi.Environment.Clear();
            if (OperatingSystem.IsWindows()) { psi.Environment["SYSTEMROOT"] = Environment.GetEnvironmentVariable("SYSTEMROOT") ?? @"C:\Windows"; }
            psi.Environment["PYTHONHASHSEED"] = "0";
            using var p = Process.Start(psi)!;
            var nonce = "WFT" + Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(12));
            var payload = JsonSerializer.Serialize(new { code, input, permissions = permissions.ToArray(), temp = temp.FullName, nonce, allowed_files = allowedFiles?.ToArray() ?? [] });
            await p.StandardInput.WriteAsync(payload);
            p.StandardInput.Close();
            var stdout = p.StandardOutput.ReadToEndAsync(ct);
            var stderr = p.StandardError.ReadToEndAsync(ct);
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(Timeout);
            try { await p.WaitForExitAsync(timeout.Token); }
            catch (OperationCanceledException)
            {
                try { p.Kill(true); } catch { }
                return new(false, null, $"Timed out after {Timeout.TotalSeconds:0}s", "timeout", sw.Elapsed.TotalSeconds);
            }
            var outText = await stdout; var errText = await stderr;
            JsonNode? res = null;
            var line = outText.Split('\n').LastOrDefault(l => l.StartsWith(nonce));
            try { if (line is not null) res = JsonNode.Parse(line[nonce.Length..]); } catch { }
            if (res is null) return new(false, null, "Sandbox produced no result. " + Trunc(errText), null, sw.Elapsed.TotalSeconds);
            return new(res["ok"]?.GetValue<bool>() == true, res["output"]?.DeepClone(), res["error"]?.GetValue<string>(), res["violation"]?.GetValue<string>(), sw.Elapsed.TotalSeconds);
        }
        finally { try { temp.Delete(true); } catch { } }
    }

    private static string Trunc(string s) => s.Length > 600 ? s[^600..] : s;
}

/// <summary>JARVIS Evolution Lab: proposes, tests, installs, versions, monitors and rolls back skills.</summary>
public sealed class EvolutionLab(GraphStore store, SkillSandbox sandbox)
{
    public SkillSandbox Sandbox => sandbox;

    public SkillManifest Propose(SkillManifest m)
    {
        foreach (var p in m.Permissions) if (!SkillPermissions.All.Contains(p)) throw new ArgumentException($"Permission '{p}' is not grantable to skills.");
        store.Db.Exec("""
            INSERT INTO skills(id,name,version,description,permissions,dependencies,entry_code,tests,security_status,compatibility,install_status,origin,created_at)
            VALUES($i,$n,$v,$d,$p,$dep,$c,$t,'untested',$comp,'proposed',$o,$now)
            """, new { i = m.Id, n = m.Name, v = m.Version, d = m.Description, p = JsonSerializer.Serialize(m.Permissions), dep = JsonSerializer.Serialize(m.Dependencies), c = m.Code,
                t = JsonSerializer.Serialize(m.Tests.Select(x => new { input = x.Input, expected = x.Expected })), comp = m.Compatibility, o = m.Origin, now = Database.Now() });
        store.Log.Record("EVOLUTION", "skill.proposed", $"New skill proposed: {m.Name} v{m.Version}.", m.Id);
        return Get(m.Id)!;
    }

    public SkillManifest? Get(string id) => store.Db.Query("SELECT * FROM skills WHERE id=$i", new { i = id }, Map).FirstOrDefault();
    public List<SkillManifest> All() => store.Db.Query("SELECT * FROM skills ORDER BY name, created_at DESC", null, Map);
    public SkillManifest? Installed(string name) => store.Db.Query("SELECT * FROM skills WHERE name=$n AND install_status='installed'", new { n = name }, Map).FirstOrDefault();

    private static SkillManifest Map(Microsoft.Data.Sqlite.SqliteDataReader r) => new()
    {
        Id = r.GetString(0), Name = Database.Str(r, "name")!, Version = Database.Str(r, "version")!, Description = Database.Str(r, "description")!,
        Permissions = JsonSerializer.Deserialize<List<string>>(Database.Str(r, "permissions")!)!,
        Dependencies = JsonSerializer.Deserialize<List<string>>(Database.Str(r, "dependencies")!)!,
        Code = Database.Str(r, "entry_code")!,
        Tests = (JsonNode.Parse(Database.Str(r, "tests")!)!.AsArray()).Select(t => new SkillTest(t!["input"]!.DeepClone(), t["expected"]!.DeepClone())).ToList(),
        TestResults = Database.Str(r, "test_results"), SecurityStatus = Database.Str(r, "security_status")!, Compatibility = Database.Str(r, "compatibility")!,
        InstallStatus = Database.Str(r, "install_status")!, Origin = Database.Str(r, "origin")!, ErrorCount = (int)Database.Long(r, "error_count"), CreatedAt = Database.Str(r, "created_at"),
    };

    /// <summary>Runs the skill's tests plus a containment probe inside the sandbox and records the results.</summary>
    public async Task<SkillManifest> TestAsync(string id, CancellationToken ct = default)
    {
        var m = Get(id) ?? throw new KeyNotFoundException("skill");
        var results = new JsonArray();
        var passed = 0; string security = "passed";
        foreach (var t in m.Tests)
        {
            var r = await sandbox.RunAsync(m.Code, t.Input, m.Permissions, ct);
            var ok = r.Ok && JsonNode.DeepEquals(r.Output, t.Expected);
            if (ok) passed++;
            if (r.Violation is not null && r.Violation != "timeout") security = "violation: " + r.Violation;
            results.Add(new JsonObject { ["input"] = t.Input.DeepClone(), ["expected"] = t.Expected.DeepClone(), ["output"] = r.Output?.DeepClone(), ["passed"] = ok, ["error"] = r.Error, ["seconds"] = Math.Round(r.Seconds, 3) });
        }
        var allPassed = m.Tests.Count > 0 && passed == m.Tests.Count && security == "passed";
        var status = allPassed ? "tested_passed" : "tested_failed";
        store.Db.Exec("UPDATE skills SET test_results=$r, security_status=$s, install_status=$st WHERE id=$i",
            new { r = new JsonObject { ["passed"] = passed, ["total"] = m.Tests.Count, ["cases"] = results, ["sandbox"] = sandbox.Available ? "python-isolated" : "unavailable" }.ToJsonString(), s = security, st = status, i = id });
        store.Log.Record("EVOLUTION", "skill.tested", $"Skill {m.Name} v{m.Version} {(allPassed ? "passed" : "failed")} testing ({passed}/{m.Tests.Count}).", id);
        return Get(id)!;
    }

    /// <summary>Installation requires explicit approval and a passing test run. Previous installed version is superseded (kept for rollback).</summary>
    public SkillManifest Install(string id, string approvedBy)
    {
        var m = Get(id) ?? throw new KeyNotFoundException("skill");
        if (m.InstallStatus != "tested_passed") throw new InvalidOperationException("Only skills that passed sandbox testing can be installed.");
        store.Db.Write((c, t) =>
        {
            Database.Exec(c, "UPDATE skills SET install_status='superseded' WHERE name=$n AND install_status='installed'", new { n = m.Name }, t);
            Database.Exec(c, "UPDATE skills SET install_status='installed', installed_at=$now WHERE id=$i", new { i = id, now = Database.Now() }, t);
        });
        store.Log.Audit(approvedBy, "skill.installed", id, $"{m.Name} v{m.Version} perms={string.Join(",", m.Permissions)}");
        store.Log.Record("EVOLUTION", "skill.installed", $"Skill {m.Name} v{m.Version} installed (approved by {approvedBy}).", id);
        return Get(id)!;
    }

    public void Reject(string id, string actor) { store.Db.Exec("UPDATE skills SET install_status='rejected' WHERE id=$i", new { i = id }); store.Log.Audit(actor, "skill.rejected", id); }

    /// <summary>Rolls back to the most recent superseded version of the same skill.</summary>
    public SkillManifest? Rollback(string name, string actor)
    {
        var current = Installed(name) ?? throw new InvalidOperationException("No installed version.");
        var prev = store.Db.Query("SELECT * FROM skills WHERE name=$n AND install_status='superseded' ORDER BY installed_at DESC LIMIT 1", new { n = name }, Map).FirstOrDefault();
        store.Db.Write((c, t) =>
        {
            Database.Exec(c, "UPDATE skills SET install_status='rolled_back' WHERE id=$i", new { i = current.Id }, t);
            if (prev is not null) Database.Exec(c, "UPDATE skills SET install_status='installed', installed_at=$n WHERE id=$i", new { i = prev.Id, n = Database.Now() }, t);
        });
        store.Log.Audit(actor, "skill.rollback", name, $"{current.Version} -> {prev?.Version ?? "none"}");
        store.Log.Record("EVOLUTION", "skill.rollback", $"Skill {name} rolled back from v{current.Version} to {(prev is null ? "no version" : "v" + prev.Version)}.");
        return prev;
    }

    /// <summary>Executes an installed skill for JARVIS. Failures are counted; 5 failures auto-disable the skill.</summary>
    public async Task<SandboxResult> InvokeAsync(string name, JsonNode input, CancellationToken ct = default)
    {
        var m = Installed(name) ?? throw new InvalidOperationException($"Skill '{name}' is not installed.");
        var r = await sandbox.RunAsync(m.Code, input, m.Permissions, ct);
        if (!r.Ok)
        {
            store.Db.Exec("UPDATE skills SET error_count=error_count+1, install_status=CASE WHEN error_count+1>=5 THEN 'disabled' ELSE install_status END WHERE id=$i", new { i = m.Id });
            store.Log.Record("EVOLUTION", "skill.error", $"Skill {name} v{m.Version} failed: {r.Error}", m.Id);
        }
        return r;
    }

    /// <summary>Seeds the lab with real, tested skill templates the first time it runs.</summary>
    public void SeedTemplates()
    {
        if (All().Count > 0) return;
        foreach (var t in SkillTemplates.All()) Propose(t);
    }

    public List<string> CapabilityGaps() => store.Db.Query("SELECT content FROM jarvis_memory WHERE kind='capability_gap' ORDER BY id DESC LIMIT 50", null, r => r.GetString(0));
}

public static class SkillTemplates
{
    private static JsonNode J(string s) => JsonNode.Parse(s)!;

    public static IEnumerable<SkillManifest> All() =>
    [
        new SkillManifest
        {
            Name = "roman_numeral_dates", Version = "1.0.0", Origin = "template",
            Description = "Interprets Roman-numeral years and regnal-style dates found in historical records (e.g. 'MDCCLXXVI' → 1776).",
            Code = """
                ROMAN = {'I':1,'V':5,'X':10,'L':50,'C':100,'D':500,'M':1000}
                def run(input):
                    text = input["text"].upper().replace(".", "").strip()
                    total, prev = 0, 0
                    for ch in reversed(text):
                        if ch not in ROMAN:
                            return {"error": "not a roman numeral: " + ch}
                        v = ROMAN[ch]
                        total = total - v if v < prev else total + v
                        prev = max(prev, v)
                    return {"year": total}
                """,
            Tests = [new(J("""{"text":"MDCCLXXVI"}"""), J("""{"year":1776}""")), new(J("""{"text":"mcmxliv"}"""), J("""{"year":1944}"""))],
        },
        new SkillManifest
        {
            Name = "julian_to_gregorian", Version = "1.0.0", Origin = "template",
            Description = "Converts Julian-calendar dates (common in records before 1582/1752) to the Gregorian calendar via Julian Day Numbers.",
            Code = """
                def jdn_julian(y, m, d):
                    a = (14 - m) // 12; y2 = y + 4800 - a; m2 = m + 12 * a - 3
                    return d + (153 * m2 + 2) // 5 + 365 * y2 + y2 // 4 - 32083
                def gregorian_from_jdn(j):
                    a = j + 32044; b = (4 * a + 3) // 146097; c = a - 146097 * b // 4
                    d = (4 * c + 3) // 1461; e = c - 1461 * d // 4; m = (5 * e + 2) // 153
                    return {"year": 100 * b + d - 4800 + m // 10, "month": m + 3 - 12 * (m // 10), "day": e - (153 * m + 2) // 5 + 1}
                def run(input):
                    return gregorian_from_jdn(jdn_julian(input["year"], input["month"], input["day"]))
                """,
            Tests = [new(J("""{"year":1752,"month":9,"day":2}"""), J("""{"year":1752,"month":9,"day":13}""")), new(J("""{"year":1564,"month":2,"day":15}"""), J("""{"year":1564,"month":2,"day":25}"""))],
        },
        new SkillManifest
        {
            Name = "surname_normalization", Version = "1.0.0", Origin = "template",
            Description = "Normalises historical surname spellings to a Soundex key plus common variant rules (e.g. Smyth/Smith, Froehlich/Frölich/Froelicher stem).",
            Code = """
                import unicodedata
                def strip(s):
                    s = s.replace("ö","oe").replace("ü","ue").replace("ä","ae").replace("ß","ss")
                    return "".join(c for c in unicodedata.normalize("NFD", s) if unicodedata.category(c) != "Mn").lower()
                def soundex(s):
                    codes = {**dict.fromkeys("bfpv","1"), **dict.fromkeys("cgjkqsxz","2"), **dict.fromkeys("dt","3"), "l":"4", **dict.fromkeys("mn","5"), "r":"6"}
                    s = "".join(c for c in s if c.isalpha())
                    if not s: return "0000"
                    out, last = s[0].upper(), codes.get(s[0], "")
                    for c in s[1:]:
                        code = codes.get(c, "")
                        if code and code != last: out += code
                        if c not in "hw": last = code
                    return (out + "000")[:4]
                def run(input):
                    n = strip(input["surname"]).replace("y", "i")
                    return {"normalized": n, "soundex": soundex(n)}
                """,
            Tests = [new(J("""{"surname":"Smyth"}"""), J("""{"normalized":"smith","soundex":"S530"}""")), new(J("""{"surname":"Fröhlich"}"""), J("""{"normalized":"froehlich","soundex":"F642"}"""))],
        },
        new SkillManifest
        {
            Name = "cousin_calculator_check", Version = "1.0.0", Origin = "template",
            Description = "Independent re-implementation of the cousin/removal formula used to cross-check PATHFINDER results.",
            Code = """
                def run(input):
                    up, down = input["up"], input["down"]
                    if up < 2 or down < 2: return {"label": None}
                    return {"degree": min(up, down) - 1, "removed": abs(up - down)}
                """,
            Tests = [new(J("""{"up":3,"down":2}"""), J("""{"degree":1,"removed":1}""")), new(J("""{"up":9,"down":11}"""), J("""{"degree":8,"removed":2}"""))],
        },
    ];
}
