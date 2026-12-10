using WorldTree.Core.Data;
using WorldTree.Core.Evolution;
using WorldTree.Core.Genealogy;
using WorldTree.Core.Identity;
using WorldTree.Core.Jarvis;
using WorldTree.Core.Media;
using WorldTree.Core.Research;
using WorldTree.Core.Security;
using WorldTree.Core.Social;

namespace WorldTree.Core;

public sealed record AppPaths(string DataDir)
{
    public string Database => Path.Combine(DataDir, "worldtree.db");
    public string Secrets => Path.Combine(DataDir, "secrets");
    public string Backups => Path.Combine(DataDir, "backups");
    public string Media => Path.Combine(DataDir, "media");
    public string Worker => Path.Combine(DataDir, "worker");
    public string Tls => Path.Combine(DataDir, "tls", "hq.pfx");

    public static AppPaths Default()
    {
        var env = Environment.GetEnvironmentVariable("WORLDTREE_DATA");
        var dir = env ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WorldFamilyTree");
        Directory.CreateDirectory(dir);
        return new AppPaths(dir);
    }
}

/// <summary>Composition root shared by the desktop app, the background service mode, the API host and tests.</summary>
public sealed class WorldTreeApp : IDisposable
{
    public const string Version = "0.1.0";
    public AppPaths Paths { get; }
    public Database Db { get; }
    public ActivityLog Log { get; }
    public GraphStore Store { get; }
    public Guardian Guardian { get; }
    public DeviceAuth Devices { get; }
    public SecretStore Secrets { get; }
    public IdentityCore Identity { get; }
    public ResearchEngine Research { get; }
    public Veritas Veritas { get; }
    public SocialCenter Social { get; }
    public MediaService Media { get; }
    public EvolutionLab Evolution { get; }
    public OllamaClient Ollama { get; }
    public JarvisOrchestrator Jarvis { get; }
    public BackupService Backup { get; }
    public WikidataClient Wikidata { get; }
    public VisionWorkerClient Worker { get; }
    public HttpClient Http { get; } = new() { Timeout = TimeSpan.FromMinutes(30) };

    public WorldTreeApp(AppPaths paths, HttpMessageHandler? wikidataHandler = null)
    {
        Paths = paths;
        Directory.CreateDirectory(paths.DataDir);
        Db = new Database(paths.Database);
        Log = new ActivityLog(Db);
        Store = new GraphStore(Db, Log);
        Guardian = new Guardian(Db, Log);
        Devices = new DeviceAuth(Db, Log);
        Secrets = new SecretStore(paths.Secrets);
        Identity = new IdentityCore(Store);
        Wikidata = new WikidataClient(wikidataHandler is null ? null : new HttpClient(wikidataHandler));
        Research = new ResearchEngine(Store, Guardian, Wikidata);
        Veritas = new Veritas(Store);
        Social = new SocialCenter(Store, Secrets);
        var workerToken = Secrets.Get("worker.token") ?? NewWorkerToken();
        Worker = new VisionWorkerClient(Http, Store.GetSetting("worker.url") ?? "http://127.0.0.1:8765", workerToken);
        Media = new MediaService(Store, Worker);
        Evolution = new EvolutionLab(Store, new SkillSandbox(paths.Worker, Store.GetSetting("python.path")));
        Ollama = new OllamaClient(Http, Store.GetSetting("ollama.url") ?? "http://127.0.0.1:11434") { Model = Store.GetSetting("ollama.model") };
        Jarvis = new JarvisOrchestrator(Store, Research, Identity, Ollama);
        Backup = new BackupService(Store);
        Evolution.SeedTemplates();
        if (Store.GetSetting("first.run") is null)
        {
            Store.SetSetting("first.run", Database.Now());
            Log.DevLog("release", "WorldFamilyTree V0.1.0 — The Beginning of the World Tree", "Initial database created.");
            Log.Record("CORE", "startup", "WorldFamilyTree headquarters initialised (V0.1.0).");
        }
    }

    private string NewWorkerToken()
    {
        var t = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(24));
        Secrets.Put("worker.token", t);
        return t;
    }

    public string? RootPersonId
    {
        get => Store.GetSetting("root.person");
        set { if (value is not null) { Store.SetSetting("root.person", value); Log.Audit("user", "root.set", value); } }
    }

    public GedcomImportResult ImportGedcom(string path, bool fixture = false)
    {
        using var fs = File.OpenRead(path);
        var r = new GedcomImporter(Store).Import(fs, Path.GetFileName(path), fixture);
        Identity.ScanForDuplicates(r.XrefToPerson.Values);
        return r;
    }

    /// <summary>Extracts the embedded Python AI worker so it can be launched next to the executable.</summary>
    public string ExtractWorkerScript()
    {
        Directory.CreateDirectory(Paths.Worker);
        var p = Path.Combine(Paths.Worker, "jarvis_worker.py");
        File.WriteAllText(p, SkillSandbox.EmbeddedResource("jarvis_worker.py"));
        return p;
    }

    public void Dispose() { Research.Dispose(); Http.Dispose(); }
}
