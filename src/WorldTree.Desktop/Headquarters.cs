using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Microsoft.AspNetCore.Builder;
using WorldTree.Core;
using WorldTree.Core.Evolution;
using WorldTree.Core.Security;
using WorldTree.Core.SystemInfo;
using WorldTree.Server;

namespace WorldTree.Desktop;

/// <summary>
/// The running headquarters: database, research workers, the iPhone API (TLS, LAN/VPN only),
/// the local Python AI worker process, research schedule and the keep-awake guard. Used by both
/// the windowed app and the --background / --headless modes.
/// </summary>
public sealed class Headquarters : IAsyncDisposable
{
    public WorldTreeApp App { get; }
    public WebApplication? Server { get; private set; }
    public string? ServerError { get; private set; }
    public int Port { get; }
    public string? TlsFingerprint { get; private set; }
    public Process? WorkerProcess { get; private set; }
    public string WorkerStatus { get; private set; } = "not started";
    private Timer? _scheduleTimer;

    public Headquarters(AppPaths? paths = null)
    {
        App = new WorldTreeApp(paths ?? AppPaths.Default());
        Port = int.TryParse(App.Store.GetSetting("server.port"), out var p) ? p : 5780;
    }

    public async Task StartAsync(bool startServer = true)
    {
        App.Backup.CheckAndRecover();
        StartResearch();
        if (startServer) await StartServerAsync();
        StartWorker();
        _scheduleTimer = new Timer(_ => ApplySchedule(), null, TimeSpan.FromSeconds(5), TimeSpan.FromMinutes(1));
        App.Log.Record("CORE", "hq.online", $"Headquarters online. Research workers: {App.Research.WorkerCount}. Mobile API: {(Server is null ? "off" : "port " + Port)}.");
    }

    public string Preset => App.Store.GetSetting("performance.preset") ?? "balanced";

    public void StartResearch()
    {
        var hw = Optimizer.Detect(App.Paths.DataDir);
        var preset = Optimizer.Preset(Preset, hw);
        var workers = int.TryParse(App.Store.GetSetting("research.workers"), out var w) && w > 0 ? w : preset.Workers;
        App.Research.Start(workers);
    }

    public void SetPreset(string preset)
    {
        App.Store.SetSetting("performance.preset", preset);
        App.Store.SetSetting("research.workers", "0");
        StartResearch();
        App.Log.Record("OPTIMIZER", "preset", $"Performance preset changed to {preset.ToUpperInvariant()}.");
    }

    public async Task StartServerAsync()
    {
        try
        {
            if (App.Store.GetSetting("server.enabled") == "0") { ServerError = "Mobile API disabled in Settings."; return; }
            Server = HqServer.Build(App, new ServerOptions { Port = Port, UseTls = true, BindLan = App.Store.GetSetting("server.lan") != "0" });
            await Server.StartAsync();
            TlsFingerprint = TlsCertificate.Fingerprint(TlsCertificate.LoadOrCreate(App.Paths.Tls, App.Secrets));
            ServerError = null;
        }
        catch (Exception ex) { ServerError = ex.Message; Server = null; App.Log.Record("GUARDIAN", "server.error", "Mobile API could not start: " + ex.Message); }
    }

    public async Task StopServerAsync()
    {
        if (Server is null) return;
        await Server.StopAsync();
        await Server.DisposeAsync();
        Server = null;
    }

    /// <summary>Launches the embedded Python AI worker on loopback with a random bearer token.</summary>
    public void StartWorker()
    {
        try
        {
            StopWorker();
            var python = App.Store.GetSetting("python.path") ?? SkillSandbox.FindPython();
            if (python is null) { WorkerStatus = "Python 3 not found — install Python 3.10+ to enable VISION/AUDITION."; return; }
            var script = App.ExtractWorkerScript();
            var token = App.Secrets.Get("worker.token")!;
            var psi = new ProcessStartInfo(python) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
            psi.ArgumentList.Add(script); psi.ArgumentList.Add("serve"); psi.ArgumentList.Add("--port"); psi.ArgumentList.Add("8765");
            psi.Environment["WFT_WORKER_TOKEN"] = token;
            if (App.Store.GetSetting("vision.model") is { Length: > 0 } vm) psi.Environment["WFT_VISION_MODEL"] = vm;
            if (App.Store.GetSetting("whisper.model") is { Length: > 0 } wm) psi.Environment["WFT_WHISPER_MODEL"] = wm;
            WorkerProcess = Process.Start(psi);
            WorkerStatus = WorkerProcess is null ? "failed to start" : $"running (pid {WorkerProcess.Id})";
            App.Log.Record("VISION", "worker.started", "JARVIS AI worker started on 127.0.0.1:8765.");
        }
        catch (Exception ex) { WorkerStatus = "error: " + ex.Message; }
    }

    public void StopWorker()
    {
        try { if (WorkerProcess is { HasExited: false }) WorkerProcess.Kill(true); } catch { }
        WorkerProcess = null;
    }

    /// <summary>Operating schedule: research runs only inside the configured hours (if set). Honest about sleep: if the PC sleeps, nothing runs.</summary>
    private void ApplySchedule()
    {
        try
        {
            var start = App.Store.GetSetting("schedule.start"); var end = App.Store.GetSetting("schedule.end");
            var keepAwake = App.Store.GetSetting("power.keepAwake") == "1";
            bool inside = true;
            if (TimeSpan.TryParse(start, out var s) && TimeSpan.TryParse(end, out var e) && s != e)
            {
                var now = DateTime.Now.TimeOfDay;
                inside = s < e ? now >= s && now < e : now >= s || now < e;
            }
            if (!inside && App.Research.IsRunning) { App.Research.Stop(); App.Log.Record("OPTIMIZER", "schedule", "Outside the research schedule — workers paused."); }
            if (inside && !App.Research.IsRunning) StartResearch();
            var busy = App.Research.IsRunning && (App.Store.Stats()["pending_tasks"] > 0);
            if (OperatingSystem.IsWindows())
                SetThreadExecutionState(keepAwake && busy ? ES_CONTINUOUS | ES_SYSTEM_REQUIRED : ES_CONTINUOUS);
        }
        catch { }
    }

    private const uint ES_CONTINUOUS = 0x80000000, ES_SYSTEM_REQUIRED = 0x00000001;
    [DllImport("kernel32.dll")] private static extern uint SetThreadExecutionState(uint flags);

    public static List<string> LanAddresses() =>
        NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
            .SelectMany(n => n.GetIPProperties().UnicastAddresses.Select(a => (n.Name, a.Address)))
            .Where(x => x.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(x.Address))
            .Select(x => $"{x.Address} ({x.Name})").ToList();

    public async ValueTask DisposeAsync()
    {
        _scheduleTimer?.Dispose();
        App.Research.Stop();
        StopWorker();
        await StopServerAsync();
        App.Log.Record("CORE", "hq.offline", "Headquarters shutting down — research paused until the next start.");
        App.Dispose();
    }
}
