using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;
using WorldTree.Core.Evolution;
using WorldTree.Core.Jarvis;
using WorldTree.Core.Security;
using WorldTree.Core.SystemInfo;

namespace WorldTree.Desktop.Pages;

// =====================================================================================  JARVIS
public sealed class JarvisPage : UserControl
{
    private readonly ObservableCollection<string> _chat = [];
    private readonly TextBlock _llm = Ui.Muted("Checking local language model…");

    public JarvisPage()
    {
        var input = Ui.Input("Ask JARVIS…", 640);
        var list = new ListBox { ItemsSource = _chat, Height = 380 };
        async Task Send()
        {
            var text = input.Text.Trim();
            if (text.Length == 0) return;
            input.Text = "";
            _chat.Add("YOU: " + text);
            var r = await App.Hq.App.Jarvis.HandleAsync(text, MainWindow.Perspective, "desktop");
            _chat.Add("JARVIS: " + r.Answer);
            _chat.Add("   plan: " + string.Join("  →  ", r.Plan.Select(p => $"{p.Department}:{p.Action}")) + (r.UsedLanguageModel ? "   (local LLM used for wording only)" : ""));
            list.ScrollIntoView(_chat[^1]);
        }
        input.KeyDown += async (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) await Send(); };
        var depts = new WrapPanel();
        foreach (var d in Departments.All)
            depts.Children.Add(Ui.Card(Ui.Stack(Ui.Text(d.Code, 13, true), Ui.Muted(d.Role)), 250));
        Content = Ui.Page(Ui.H1("J.A.R.V.I.S. — WORLDTREE Intelligence"),
            Ui.Muted("An orchestration system, not a chatbot: requests become plans executed by deterministic tools (graph maths, research queue, identity core, FameLines). " +
                     "An optional local model (Ollama / llama.cpp) is used only for language — it is never allowed to invent people or relationships."),
            _llm,
            Ui.Muted("Try: “How is Jack Fixture related to Lena Weiss”, “Path between A and B”, “Research the documented ancestry of Ada Lovelace”, “Show my famous relatives”, “Who is …”, “Find duplicates”, “Pause research”."),
            list, Ui.Row(input, Ui.BtnAsync("Send", Send)),
            Ui.H2("Intelligence departments"), depts);
        Loaded += async (_, _) =>
        {
            var models = await App.Hq.App.Ollama.ModelsAsync();
            _llm.Text = models.Count == 0 ? $"Local LLM: not detected at {App.Hq.App.Ollama.BaseUrl} (optional). JARVIS tools work without it."
                                          : $"Local LLM: Ollama with {models.Count} model(s): {string.Join(", ", models.Take(6))}. Active: {App.Hq.App.Ollama.Model ?? models[0]}";
        };
    }
}

// =====================================================================================  EVOLUTION LAB
public sealed class EvolutionPage : UserControl
{
    private readonly StackPanel _skills = new();

    public EvolutionPage()
    {
        var sb = App.Hq.App.Evolution.Sandbox;
        Content = Ui.Page(Ui.H1("JARVIS Evolution Lab"),
            Ui.Muted("Skills are small Python programs executed in an isolated sandbox (separate process, empty environment, timeout, static import checks and a runtime audit hook that blocks files, network, processes and introspection beyond granted permissions). " +
                     "Nothing installs without passing tests AND your approval. Every version is kept for rollback."),
            Ui.Muted(sb.Available ? $"Sandbox interpreter: {sb.PythonPath}" : "Python 3 not found — skills cannot be tested or run until Python 3.10+ is installed."),
            Ui.H2("Capability gaps recorded by JARVIS"),
            Ui.Text(string.Join("\n", App.Hq.App.Evolution.CapabilityGaps().Take(15).Select(g => "• " + g)) is { Length: > 0 } gaps ? gaps : "None yet."),
            Ui.H2("Skills"), _skills);
        Load();
    }

    private void Load()
    {
        _skills.Children.Clear();
        foreach (var s in App.Hq.App.Evolution.All())
        {
            var tests = s.TestResults is null ? "not tested" : JsonDocument.Parse(s.TestResults).RootElement is var r ? $"{r.GetProperty("passed")}/{r.GetProperty("total")} tests passed" : "";
            var sp = Ui.Stack(
                Ui.Wrap(Ui.Text($"{s.Name}  v{s.Version}", 15, true), Ui.Badge(s.InstallStatus, s.InstallStatus == "installed" ? Colors.LightGreen : Colors.Orange),
                    Ui.Badge("security: " + s.SecurityStatus, s.SecurityStatus == "passed" ? Colors.LightGreen : Colors.Orange), Ui.Badge(tests, Colors.SkyBlue)),
                Ui.Muted(s.Description),
                Ui.Muted($"Permissions: {string.Join(", ", s.Permissions)} · Dependencies: {(s.Dependencies.Count == 0 ? "python stdlib only" : string.Join(", ", s.Dependencies))} · Compatibility: {s.Compatibility} · Origin: {s.Origin} · Errors since install: {s.ErrorCount}"),
                new Expander { Header = "Show code", Content = new TextBox { Text = s.Code, IsReadOnly = true, FontFamily = new FontFamily("Consolas"), Height = 160, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } },
                Ui.Row(Ui.BtnAsync("Run tests in sandbox", async () => { await App.Hq.App.Evolution.TestAsync(s.Id); Load(); }),
                       Ui.Btn("Approve & install", () =>
                       {
                           if (MessageBox.Show($"Install {s.Name} v{s.Version} with permissions: {string.Join(", ", s.Permissions)}?", "Approve skill", MessageBoxButton.YesNo) == MessageBoxResult.Yes)
                           { App.Hq.App.Evolution.Install(s.Id, "desktop"); Load(); }
                       }, true),
                       Ui.Btn("Reject", () => { App.Hq.App.Evolution.Reject(s.Id, "desktop"); Load(); }, true),
                       Ui.Btn("Roll back to previous version", () => { App.Hq.App.Evolution.Rollback(s.Name, "desktop"); Load(); }, true)));
            _skills.Children.Add(Ui.Card(sp));
        }
    }
}

// =====================================================================================  MOBILE DEVICES
public sealed class DevicesPage : UserControl
{
    private readonly DataGrid _sessions = Ui.Grid(null, 220);
    private readonly TextBlock _code = new() { FontSize = 40, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 6, 0, 6) };

    public DevicesPage()
    {
        var hq = App.Hq;
        var level = Ui.Combo([AccessLevels.Owner, AccessLevels.Family, AccessLevels.Viewer]);
        var addrs = Headquarters.LanAddresses();
        Content = Ui.Page(Ui.H1("Mobile Devices"),
            Ui.Muted("The iPhone app talks only to this PC over TLS with certificate pinning, on your local network or through a private VPN (WireGuard or Tailscale). " +
                     "Never port-forward this service to the public internet."),
            Ui.Card(Ui.Stack(
                Ui.Text(hq.Server is null ? "Mobile API is OFF: " + hq.ServerError : $"Mobile API running on port {hq.Port} (HTTPS)", 14, true),
                Ui.Muted("Addresses to enter on the iPhone: " + (addrs.Count == 0 ? "no network" : string.Join(" · ", addrs))),
                Ui.Muted("Using Tailscale/WireGuard? Use this PC's VPN address (e.g. 100.x.y.z) from the list above."),
                Ui.Text("Certificate fingerprint (SHA-256) — compare on the phone when pairing:"),
                new TextBox { Text = Format(hq.TlsFingerprint), IsReadOnly = true, FontFamily = new FontFamily("Consolas"), TextWrapping = TextWrapping.Wrap })),
            Ui.H2("Pair a new iPhone"),
            Ui.Wrap(Ui.Muted("Access level "), level, Ui.Btn("Generate pairing code (valid 5 minutes, single use)", () =>
            {
                var c = hq.App.Devices.CreatePairingCode((string)level.SelectedItem);
                _code.Text = c[..4] + " " + c[4..];
            })),
            _code,
            Ui.H2("Paired devices"), _sessions,
            Ui.Row(Ui.Btn("Revoke selected device", () => { if (_sessions.SelectedItem is DeviceSession s) { hq.App.Devices.Revoke(s.Id, "desktop"); Load(); } }, true)));
        Load();
    }

    private static string Format(string? fp) => fp is null ? "(TLS not active)" : string.Join(":", Enumerable.Range(0, fp.Length / 2).Select(i => fp.Substring(i * 2, 2)));
    private void Load() => _sessions.ItemsSource = App.Hq.App.Devices.Sessions();
}

// =====================================================================================  SETTINGS
public sealed class SettingsPage : UserControl
{
    public SettingsPage()
    {
        var hq = App.Hq; var store = hq.App.Store;
        var hw = Optimizer.Detect(hq.App.Paths.DataDir);
        var preset = Ui.Combo(["eco", "balanced", "max"], hq.Preset);
        var p = Optimizer.Preset(hq.Preset, hw);
        var workers = Ui.Input("workers", 60); workers.Text = store.GetSetting("research.workers") is { } w && w != "0" ? w : p.Workers.ToString();
        var schedStart = Ui.Input("HH:mm", 70); schedStart.Text = store.GetSetting("schedule.start") ?? "";
        var schedEnd = Ui.Input("HH:mm", 70); schedEnd.Text = store.GetSetting("schedule.end") ?? "";
        var keepAwake = new CheckBox { Content = "Keep the PC awake while research tasks are pending", IsChecked = store.GetSetting("power.keepAwake") == "1" };
        var startup = new CheckBox { Content = "Start with Windows (in the tray)", IsChecked = App.StartsWithWindows() };
        var python = Ui.Input("python.exe path", 380); python.Text = store.GetSetting("python.path") ?? hq.App.Evolution.Sandbox.PythonPath ?? "";
        var ollamaUrl = Ui.Input("Ollama URL", 260); ollamaUrl.Text = store.GetSetting("ollama.url") ?? "http://127.0.0.1:11434";
        var ollamaModel = Ui.Input("model (e.g. " + p.ReasoningModel + ")", 260); ollamaModel.Text = store.GetSetting("ollama.model") ?? "";
        var vision = Ui.Input("vision model (e.g. " + p.VisionModel + ")", 260); vision.Text = store.GetSetting("vision.model") ?? "";
        var whisper = Ui.Input("faster-whisper model name or path", 260); whisper.Text = store.GetSetting("whisper.model") ?? "";
        var lan = new CheckBox { Content = "Allow LAN / VPN connections (off = this PC only)", IsChecked = store.GetSetting("server.lan") != "0" };
        var bench = Ui.Muted(store.GetSetting("benchmark.last") ?? "No benchmark run yet.");

        Content = Ui.Page(Ui.H1("Settings"),
            Ui.H2("Hardware & performance (OPTIMIZER)"),
            Ui.Muted($"Detected: {hw.Os} · {hw.LogicalCores} logical cores · {hw.TotalRamGb} GB RAM · GPU: {hw.GpuName ?? "no NVIDIA GPU detected"}{(hw.GpuVramGb is null ? "" : $" ({hw.GpuVramGb} GB)")} · {hw.DiskFreeGb} GB free"),
            Ui.Muted($"Preset {p.Name}: {p.Workers} worker(s); reasoning model {p.ReasoningModel}; vision {p.VisionModel}; speech {p.WhisperModel}; video frame every {p.VideoFrameSampleSeconds}s. {p.Notes}"),
            Ui.Muted("GT 1030-class GPUs have ~2 GB VRAM, so models run mainly on the CPU. Speeds are measured, not promised — run the benchmark."),
            Ui.Wrap(Ui.Muted("Preset "), preset, Ui.Muted(" Workers "), workers, Ui.Btn("Apply", () =>
            {
                hq.SetPreset((string)preset.SelectedItem);
                if (int.TryParse(workers.Text, out var n) && n > 0) { store.SetSetting("research.workers", n.ToString()); hq.StartResearch(); }
            })),
            Ui.Wrap(Ui.BtnAsync("Run benchmark", async () => bench.Text = await Benchmark.RunAsync(hq)), bench),
            Ui.H2("Background operation"),
            Ui.Muted("Closing the window keeps headquarters running in the tray. Research cannot continue while the PC is asleep or off — the iPhone shows HQ as offline."),
            Ui.Wrap(Ui.Muted("Research only between "), schedStart, Ui.Muted(" and "), schedEnd, Ui.Muted(" (blank = always)")), keepAwake, startup,
            Ui.Btn("Save background settings", () =>
            {
                store.SetSetting("schedule.start", schedStart.Text.Trim()); store.SetSetting("schedule.end", schedEnd.Text.Trim());
                store.SetSetting("power.keepAwake", keepAwake.IsChecked == true ? "1" : "0");
                App.SetStartWithWindows(startup.IsChecked == true);
            }),
            Ui.H2("Local AI (no paid APIs)"),
            Ui.Wrap(Ui.Muted("Python "), python, Ui.Muted("Ollama "), ollamaUrl, ollamaModel),
            Ui.Wrap(Ui.Muted("Vision model "), vision, Ui.Muted("Speech model "), whisper),
            Ui.Wrap(Ui.Btn("Save AI settings & restart worker", () =>
            {
                store.SetSetting("python.path", python.Text.Trim()); store.SetSetting("ollama.url", ollamaUrl.Text.Trim()); store.SetSetting("ollama.model", ollamaModel.Text.Trim());
                store.SetSetting("vision.model", vision.Text.Trim()); store.SetSetting("whisper.model", whisper.Text.Trim());
                hq.App.Ollama.Model = ollamaModel.Text.Trim() is { Length: > 0 } m ? m : null;
                hq.StartWorker();
            }), Ui.BtnAsync("Check AI worker", async () =>
            {
                var h = await hq.App.Worker.HealthAsync();
                MessageBox.Show(h?.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) ?? "Worker not reachable: " + hq.WorkerStatus, "AI worker");
            }, true), Ui.Btn("Install worker Python packages (pip)", () =>
            {
                if (MessageBox.Show("Run: python -m pip install --user opencv-python-headless pytesseract pypdf pocketsphinx numpy faster-whisper ?", "Install", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
                Process.Start(new ProcessStartInfo("cmd.exe", $"/k \"\"{python.Text}\" -m pip install --user opencv-python-headless pytesseract pypdf pocketsphinx numpy faster-whisper\"") { UseShellExecute = true });
            }, true)),
            Ui.Muted("System tools for OCR / media: winget install UB-Mannheim.TesseractOCR · winget install Gyan.FFmpeg · (optional) winget install Ollama.Ollama, then: ollama pull " + p.ReasoningModel),
            Ui.H2("Mobile API"),
            lan, Ui.Btn("Save & restart API", async () => { store.SetSetting("server.lan", lan.IsChecked == true ? "1" : "0"); await hq.StopServerAsync(); await hq.StartServerAsync(); }),
            Ui.H2("Data, backup & recovery"),
            Ui.Muted("Data folder: " + hq.App.Paths.DataDir),
            Ui.Wrap(Ui.Btn("Integrity check", () => MessageBox.Show("SQLite integrity: " + hq.App.Backup.CheckAndRecover())),
                Ui.Btn("Database snapshot (.db copy)…", () =>
                {
                    var dlg = new SaveFileDialog { FileName = $"worldtree-{DateTime.Now:yyyyMMdd-HHmm}.db" };
                    if (dlg.ShowDialog() == true) hq.App.Db.BackupTo(dlg.FileName);
                }, true),
                Ui.Btn("Open data folder", () => Process.Start(new ProcessStartInfo(hq.App.Paths.DataDir) { UseShellExecute = true }), true)),
            Ui.Muted("To restore a JSON backup: exit, rename the data folder, start again (empty database), then use Settings → Restore."),
            Ui.Btn("Restore JSON backup into this (empty) database…", () =>
            {
                var dlg = new OpenFileDialog { Filter = "WorldFamilyTree backup|*.json;*.json.gz" };
                if (dlg.ShowDialog() == true) { WorldTree.Core.Research.BackupService.RestoreJson(dlg.FileName, hq.App.Db); MessageBox.Show("Restored."); }
            }, true),
            Ui.H2("Audit log"), Ui.Grid(hq.App.Log.AuditTrail(300), 240));
    }
}

public static class Benchmark
{
    /// <summary>Measures real throughput on this machine: graph maths, database search and (if present) local LLM tokens/sec.</summary>
    public static async Task<string> RunAsync(Headquarters hq)
    {
        var sw = Stopwatch.StartNew();
        var g = WorldTree.Core.Graph.GraphSnapshot.Load(hq.App.Db);
        var load = sw.Elapsed.TotalMilliseconds;
        var ids = g.People.Keys.Take(200).ToList();
        sw.Restart();
        var calc = new WorldTree.Core.Graph.RelationshipCalculator(g); var n = 0;
        for (var i = 0; i + 1 < ids.Count && sw.ElapsedMilliseconds < 3000; i++) { calc.Calculate(ids[i], ids[i + 1]); n++; }
        var calcRate = n / Math.Max(sw.Elapsed.TotalSeconds, 0.001);
        sw.Restart();
        for (var i = 0; i < 50; i++) hq.App.Store.Search("a" + (char)('a' + i % 26), 20);
        var searchMs = sw.Elapsed.TotalMilliseconds / 50;
        string llm = "LLM: not available";
        try
        {
            if ((await hq.App.Ollama.ModelsAsync()).Count > 0)
            {
                var (_, tps) = await hq.App.Ollama.GenerateAsync("Count from one to twenty in words.", "Answer briefly.");
                llm = $"LLM: {tps:0.0} tokens/s ({hq.App.Ollama.Model ?? "default model"})";
            }
        }
        catch (Exception ex) { llm = "LLM benchmark failed: " + ex.Message; }
        var res = $"{DateTime.Now:g}: graph load {load:0} ms for {g.People.Count:N0} people · {calcRate:0} relationship calcs/s · search {searchMs:0.0} ms · {llm}";
        hq.App.Store.SetSetting("benchmark.last", res);
        hq.App.Log.Record("OPTIMIZER", "benchmark", "Benchmark: " + res);
        return res;
    }
}

// =====================================================================================  SMOKE TEST (CI on Windows)
public static class SmokeTest
{
    /// <summary>Starts a full headquarters on a temp data folder, imports a GEDCOM, renders every page, and exits with 0 on success.</summary>
    public static async Task<int> RunAsync()
    {
        var dir = Directory.CreateTempSubdirectory("wft-smoke-").FullName;
        var log = Path.Combine(Environment.CurrentDirectory, "smoke-test.log");
        var lines = new List<string>();
        try
        {
            Environment.SetEnvironmentVariable("WORLDTREE_DATA", dir);
            var hq = new Headquarters(new WorldTree.Core.AppPaths(dir));
            App.Hq = hq;
            Theme.Apply("dark");
            hq.App.Store.SetSetting("server.port", "57801");
            await hq.StartAsync(startServer: true);
            lines.Add($"HQ started. Server: {(hq.Server is null ? "off: " + hq.ServerError : "on")} fingerprint {hq.TlsFingerprint}");
            var ged = Environment.GetEnvironmentVariable("WFT_SMOKE_GEDCOM");
            if (ged is not null && File.Exists(ged))
            {
                var r = hq.App.ImportGedcom(ged, fixture: true);
                hq.App.RootPersonId = r.XrefToPerson.Values.Last();
                lines.Add($"GEDCOM imported: {r.Individuals} individuals");
            }
            var win = new MainWindow { WindowState = WindowState.Minimized, ShowInTaskbar = false };
            win.Show();
            foreach (var page in MainWindow.NavOrder)
            {
                win.Navigate(page);
                await Application.Current.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
                await Task.Delay(150);
                lines.Add("Rendered page: " + page);
            }
            App.ExitRequested = true;
            win.Close();
            await hq.DisposeAsync();
            lines.Add("SMOKE TEST PASSED");
            File.WriteAllLines(log, lines);
            return 0;
        }
        catch (Exception ex)
        {
            lines.Add("SMOKE TEST FAILED: " + ex);
            File.WriteAllLines(log, lines);
            return 1;
        }
    }
}
