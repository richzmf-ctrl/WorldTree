using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;
using WorldTree.Core.Genealogy;
using WorldTree.Core.Graph;
using WorldTree.Core.Research;
using WorldTree.Core.SystemInfo;

namespace WorldTree.Desktop.Pages;

// =====================================================================================  DASHBOARD
public sealed class DashboardPage : UserControl
{
    private readonly WrapPanel _tiles = new();
    private readonly WrapPanel _system = new();
    private readonly ObservableCollection<string> _events = [];
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(4) };
    private readonly Queue<(DateTime T, long Done)> _rate = new();

    public DashboardPage()
    {
        var list = new ListBox { ItemsSource = _events, Height = 360 };
        Content = Ui.Page(Ui.H1("Live Research Command Center"),
            Ui.Muted("Every number and event below comes from the master database and the running workers. Nothing is simulated."),
            Ui.H2("World tree"), _tiles, Ui.H2("Headquarters hardware"), _system,
            Ui.H2("Live activity timeline"), list);
        foreach (var e in App.Hq.App.Log.Recent(150)) _events.Add(Fmt(e));
        void OnEvent(ActivityEvent e) => Dispatcher.BeginInvoke(() => { _events.Insert(0, Fmt(e)); if (_events.Count > 400) _events.RemoveAt(_events.Count - 1); });
        App.Hq.App.Log.Published += OnEvent;
        Unloaded += (_, _) => { App.Hq.App.Log.Published -= OnEvent; _timer.Stop(); };
        _timer.Tick += (_, _) => Refresh();
        _timer.Start();
        Refresh();
    }

    private static string Fmt(ActivityEvent e) => $"{DateTimeOffset.Parse(e.Ts).ToLocalTime():MMM dd HH:mm:ss}   [{e.Department}]   {e.Message}";

    private void Refresh()
    {
        var s = App.Hq.App.Store.Stats();
        _tiles.Children.Clear();
        void T(string k, string label) => _tiles.Children.Add(Ui.Tile(label, s[k].ToString("N0")));
        T("individuals", "Total individuals");
        T("family_connections", "Family connections");
        T("professional_connections", "Professional connections");
        T("social_connections", "Authorized social connections");
        T("historical_connections", "Historical connections");
        T("verified_relationships", "Verified relationships");
        T("unverified_relationships", "Unverified / proposed");
        T("duplicate_candidates", "Duplicate candidates");
        T("pending_tasks", "Pending research tasks");
        T("completed_assignments", "Completed assignments");
        T("skills_installed", "AI skills installed");
        _tiles.Children.Add(Ui.Tile("Active research workers", $"{App.Hq.App.Research.WorkerCount}", App.Hq.App.Research.GloballyPaused ? "paused" : s["running_tasks"] + " task(s) running"));
        var done = Interlocked.Read(ref App.Hq.App.Research.TasksCompletedThisSession);
        _rate.Enqueue((DateTime.UtcNow, done));
        while (_rate.Count > 30) _rate.Dequeue();
        var (t0, d0) = _rate.Peek();
        var perMin = (DateTime.UtcNow - t0).TotalMinutes > 0.05 ? (done - d0) / (DateTime.UtcNow - t0).TotalMinutes : 0;
        _tiles.Children.Add(Ui.Tile("Processing speed", $"{perMin:0.0}/min", $"{done} tasks this session"));
        if (s["test_fixtures"] > 0) _tiles.Children.Add(Ui.Tile("Test fixture profiles", s["test_fixtures"].ToString("N0"), "synthetic — not real records"));

        var m = Optimizer.Sample(App.Hq.App.Paths.DataDir);
        _system.Children.Clear();
        _system.Children.Add(Ui.Tile("CPU usage", $"{m.CpuPercent:0}%"));
        _system.Children.Add(Ui.Tile("RAM usage", $"{m.RamUsedGb:0.0} / {m.RamTotalGb:0.0} GB", $"HQ process {m.ProcessRamMb:0} MB"));
        _system.Children.Add(Ui.Tile("GPU usage", m.GpuPercent is null ? "n/a" : $"{m.GpuPercent:0}%", m.GpuPercent is null ? "nvidia-smi not available" : $"{m.GpuMemUsedGb:0.0} GB VRAM used"));
        var dbSize = new FileInfo(App.Hq.App.Paths.Database).Length / 1048576.0;
        _system.Children.Add(Ui.Tile("Storage", $"{dbSize:0.0} MB DB", $"{m.DiskFreeGb:0} GB free on disk"));
    }
}

// =====================================================================================  GRAPH EXPLORERS
public sealed class GraphPage : UserControl
{
    private readonly GraphCanvas _canvas = new() { Height = 640 };
    private readonly ComboBox _mode;
    private readonly ComboBox _depth = Ui.Combo(["1", "2", "3"], "2");
    private readonly CheckBox _leads = new() { Content = "Include unverified research leads" };
    private readonly CheckBox _traditions = new() { Content = "Include disputed / traditional / legendary / mythological / fictional layers" };
    private readonly TextBlock _info = Ui.Muted("");
    private string? _focus;
    private readonly string? _categoryHint;

    public GraphPage(string title, string mode, string? categoryHint)
    {
        _categoryHint = categoryHint;
        _mode = Ui.Combo([PathModes.All, PathModes.Biological, PathModes.Family, PathModes.Social, PathModes.Professional, PathModes.Historical], mode);
        _canvas.NodeClicked += (id, entity) => { if (!entity) { _focus = id; Load(); } };
        _canvas.NodeDoubleClicked += id => MainWindow.Instance?.OpenProfile(id);
        var picker = Ui.PersonPicker("Centre the graph on…", p => { _focus = p.Id; Load(); });
        var legend = Ui.Wrap(Ui.Badge("biological", Theme.CategoryColor("biological")), Ui.Badge("marriage / legal", Theme.CategoryColor("legal")), Ui.Badge("social", Theme.CategoryColor("social")),
            Ui.Badge("professional", Theme.CategoryColor("professional")), Ui.Badge("shared production/event", Theme.CategoryColor("shared")), Ui.Badge("historical", Theme.CategoryColor("historical")),
            Ui.Badge("dashed = proposed/disputed", Colors.Gray));
        var border = new Border { Child = _canvas, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8) };
        border.SetResourceReference(Border.BorderBrushProperty, "Border");
        border.SetResourceReference(Border.BackgroundProperty, "Panel");
        Content = Ui.Page(Ui.H1(title),
            Ui.Muted(categoryHint switch
            {
                "public_figure" => "Publicly documented Hollywood, music and professional networks. Shared productions are separate entities (squares) — co-appearing is not friendship.",
                "historical" => "Historical families, rulers, dynasties and succession. Each branch keeps its evidentiary layer.",
                _ => "Interconnected network of eligible individuals and organisations. Click a node to recentre (progressive loading); double-click to open the profile.",
            }),
            Ui.Row(picker), Ui.Wrap(Ui.Muted("Mode "), _mode, Ui.Muted(" Depth "), _depth, _leads, _traditions, Ui.Btn("Reload", Load), Ui.Btn("Centre on my perspective", () => { _focus = MainWindow.Perspective; Load(); }, true)),
            legend, _info, border);
        _focus = MainWindow.Perspective ?? FirstOfCategory();
        Loaded += (_, _) => Load();
    }

    private string? FirstOfCategory() => _categoryHint is null ? null :
        App.Hq.App.Db.Scalar<string>("SELECT id FROM persons WHERE category=$c AND merged_into IS NULL ORDER BY updated_at DESC LIMIT 1", new { c = _categoryHint });

    private void Load()
    {
        if (_focus is null) { _info.Text = "Choose a person to centre the graph."; return; }
        var f = PathModes.Filter((string)_mode.SelectedItem, false, _leads.IsChecked == true, _traditions.IsChecked == true ? EvidenceLayer.All : null);
        var g = GraphSnapshot.Load(App.Hq.App.Db, f);
        if (!g.People.ContainsKey(_focus)) { _info.Text = "That person is not in the selected layers."; return; }
        var view = TreeBuilder.Neighborhood(g, _focus, int.Parse((string)_depth.SelectedItem), 400);
        _canvas.SetView(view);
        _info.Text = $"Centred on {g.Name(_focus)} — {view.Nodes.Count} nodes, {view.Links.Count} links loaded (of {g.People.Count:N0} people in the selected layers).";
    }
}

// =====================================================================================  MY FAMILY TREE (genealogy mode)
public sealed class FamilyTreePage : UserControl
{
    private readonly GraphCanvas _canvas = new() { Height = 620, Layered = true };
    private readonly ComboBox _up = Ui.Combo(["2", "3", "4", "6", "8", "12", "20"], "4");
    private readonly ComboBox _down = Ui.Combo(["0", "1", "2", "3", "4"], "2");
    private readonly TextBlock _info = Ui.Muted("");
    private string? _focus;

    public FamilyTreePage()
    {
        _canvas.NodeClicked += (id, _) => { _focus = id; Load(); };
        _canvas.NodeDoubleClicked += id => MainWindow.Instance?.OpenProfile(id);
        var border = new Border { Child = _canvas, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8) };
        border.SetResourceReference(Border.BorderBrushProperty, "Border"); border.SetResourceReference(Border.BackgroundProperty, "Panel");
        Content = Ui.Page(Ui.H1("My Family Tree"),
            Ui.Muted("Traditional pedigree: generations as rows, ancestors above, descendants below. Imported relationships stay 'unverified' until corroborated or approved."),
            Ui.Wrap(Ui.Btn("Import GEDCOM (5.5 / 5.5.1 / 7)…", Import), Ui.Btn("Export GEDCOM…", Export, true), Ui.Btn("JSON backup…", Backup, true),
                Ui.Btn("Set selected person as ME (root)", SetRoot, true)),
            Ui.PersonPicker("Show tree for…", p => { _focus = p.Id; Load(); }),
            Ui.Wrap(Ui.Muted("Generations up "), _up, Ui.Muted(" down "), _down, Ui.Btn("Reload", Load, true)),
            _info, border);
        _focus = MainWindow.Perspective;
        Loaded += (_, _) => Load();
    }

    private void Import()
    {
        var dlg = new OpenFileDialog { Filter = "GEDCOM (*.ged)|*.ged|All files|*.*" };
        if (dlg.ShowDialog() != true) return;
        var r = App.Hq.App.ImportGedcom(dlg.FileName);
        MessageBox.Show($"Imported GEDCOM {r.Version}: {r.Individuals} individuals, {r.Families} families, {r.Relationships} relationships, {r.Sources} sources, {r.MediaRefs} media references." +
                        (r.Warnings.Count > 0 ? "\n\nWarnings:\n" + string.Join("\n", r.Warnings.Take(10)) : "") +
                        "\n\nNow pick your own profile and press 'Set selected person as ME'. Duplicate candidates were queued in the Duplicate Manager.", "GEDCOM import");
        _focus ??= r.XrefToPerson.Values.FirstOrDefault();
        Load();
    }

    private void Export()
    {
        var dlg = new SaveFileDialog { Filter = "GEDCOM (*.ged)|*.ged", FileName = "WorldFamilyTree-export.ged" };
        if (dlg.ShowDialog() != true) return;
        var exclude = MessageBox.Show("Exclude living private people from the export?", "Privacy", MessageBoxButton.YesNo) == MessageBoxResult.Yes;
        File.WriteAllText(dlg.FileName, new GedcomExporter(App.Hq.App.Store).Export(excludeLivingPrivate: exclude), new System.Text.UTF8Encoding(false));
        App.Hq.App.Log.Audit("user", "gedcom.export", dlg.FileName);
    }

    private void Backup()
    {
        var dlg = new SaveFileDialog { Filter = "Compressed JSON backup (*.json.gz)|*.json.gz", FileName = $"WorldFamilyTree-{DateTime.Now:yyyyMMdd-HHmm}.json.gz" };
        if (dlg.ShowDialog() != true) return;
        App.Hq.App.Backup.ExportJson(dlg.FileName);
        MessageBox.Show("Backup written. Keep it somewhere safe — it contains private family data.", "Backup");
    }

    private void SetRoot()
    {
        if (_focus is null) return;
        App.Hq.App.RootPersonId = _focus;
        MainWindow.Perspective = _focus;
        MessageBox.Show($"{App.Hq.App.Store.GetPerson(_focus)?.DisplayName} is now your root profile and default perspective.", "Root profile");
    }

    private void Load()
    {
        if (_focus is null) { _info.Text = "Import a GEDCOM or choose a person."; return; }
        var g = GraphSnapshot.Load(App.Hq.App.Db, GraphFilter.WithLeads());
        if (!g.People.ContainsKey(_focus)) return;
        var v = TreeBuilder.Build(g, _focus, int.Parse((string)_up.SelectedItem), int.Parse((string)_down.SelectedItem));
        _canvas.SetView(v);
        _info.Text = $"{g.Name(_focus)} — {v.Nodes.Count} people shown. Click to recentre, double-click to open the profile.";
    }
}

// =====================================================================================  FAMELINES
public sealed class FameLinesPage : UserControl
{
    private readonly StackPanel _results = new();
    private readonly TextBlock _summary = Ui.Text("", 14, true);
    private readonly CheckBox _traditions = new() { Content = "Include traditional / legendary lines (clearly labelled)" };
    private string? _root;

    public FameLinesPage()
    {
        Content = Ui.Page(Ui.H1("FameLines™ — ThruLines for famous people"),
            Ui.Muted("Instead of DNA matches, FameLines walks every documented ancestor in your tree with NO generation limit — past your 5th great-grandparents and as far as the records go — " +
                     "and shows each famous person (public figures and historical figures) who descends from one of those ancestors, with both lines of descent. " +
                     "Every link shows its evidence status; nothing is guessed."),
            Ui.PersonPicker("Root person (defaults to the current perspective)", p => { _root = p.Id; Run(); }),
            Ui.Wrap(_traditions, Ui.Btn("Discover FameLines", Run), Ui.Btn("Extend FameLines — research ancestry upward without limit", Extend, true)),
            _summary, _results);
        _root = MainWindow.Perspective;
        Loaded += (_, _) => Run();
    }

    private void Extend()
    {
        if (_root is null) return;
        var id = App.Hq.App.Research.CreateRun(new ResearchRunSpec
        {
            Title = "FameLines: extend ancestry of " + App.Hq.App.Store.GetPerson(_root)?.DisplayName, Mode = ResearchModes.FameLines, RootPersonId = _root,
            MaxDepth = 0, MaxPeople = 5000, DailyTaskBudget = 5000, TimeLimitMinutes = 60 * 24 * 7,
        });
        MessageBox.Show("FameLines research started. It identifies end-of-line deceased ancestors in Wikidata, keeps climbing generation after generation, " +
                        "and traces lines down to famous descendants. Watch progress in the Research Center; results appear here as they are found.", "FameLines");
    }

    private void Run()
    {
        _results.Children.Clear();
        if (_root is null) { _summary.Text = "Choose a root person (or set your profile in My Family Tree)."; return; }
        var filter = _traditions.IsChecked == true ? GraphFilter.AllLayers() : GraphFilter.Documented();
        var r = new FameLinesEngine(GraphSnapshot.Load(App.Hq.App.Db, filter)).Discover(_root);
        _summary.Text = $"{r.RootName}: {r.AncestorsExplored:N0} ancestors explored · deepest generation {r.DeepestGeneration} ({Kinship.AncestorLabel(r.DeepestGeneration)}) · " +
                        $"{r.FamousRelativeCount} famous connection(s) · {r.Frontier.Count} end-of-line ancestors on the research frontier.";
        if (r.FamousRelativeCount == 0) _results.Children.Add(Ui.Muted(RelationshipResult.NoConnection + " Extend FameLines to research further back."));
        foreach (var line in r.Lines)
        {
            var sp = new StackPanel();
            sp.Children.Add(Ui.Text($"{line.AncestorName}{(line.SpouseName is null ? "" : " & " + line.SpouseName)}", 16, true));
            sp.Children.Add(Ui.Muted($"Your {line.AncestorLabel} · generation {line.Generation}{(line.LineProvisional ? " · line contains unverified links" : "")}"));
            sp.Children.Add(Ui.Muted("Your line: " + string.Join(" → ", line.LineFromRoot.Select(s => s.Name))));
            if (line.IsFamousAncestor) sp.Children.Add(Ui.Badge("★ famous ancestor", Color.FromRgb(0xF0, 0xC7, 0x5A)));
            foreach (var f in line.FamousRelatives)
            {
                var fr = new StackPanel { Margin = new Thickness(12, 8, 0, 0) };
                var head = Ui.Wrap(Ui.Text($"★ {f.Name} {(f.BirthYear is null ? "" : $"({f.BirthYear}–{f.DeathYear})")}", 14, true),
                    Ui.Badge(f.Relationship, Color.FromRgb(0x4D, 0xA3, 0xFF)), Ui.Badge(f.Category.Replace('_', ' '), Theme.PersonColor(f.Category)),
                    Ui.Badge(f.Provisional ? "provisional" : "verified line", f.Provisional ? Ui.StatusColor("unverified") : Ui.StatusColor("verified")));
                if (f.Half) head.Children.Add(Ui.Badge("half relationship", Colors.Orange));
                fr.Children.Add(head);
                fr.Children.Add(Ui.Muted("Their line: " + string.Join(" → ", f.LineFromAncestor.Select(s => s.Name))));
                var open = Ui.Btn("Open profile", () => MainWindow.Instance?.OpenProfile(f.PersonId), true);
                var calc = Ui.Btn("Full relationship proof", () => MainWindow.Instance?.Navigate("Connections", c => ((ConnectionsPage)c).Calculate(_root!, f.PersonId)), true);
                fr.Children.Add(Ui.Row(open, calc));
                sp.Children.Add(fr);
            }
            _results.Children.Add(Ui.Card(sp));
        }
        if (r.Frontier.Count > 0)
            _results.Children.Add(Ui.Card(Ui.Stack(Ui.H2("Research frontier"), Ui.Muted("End-of-line ancestors without recorded parents. FameLines research continues from here:"),
                Ui.Text(string.Join("\n", r.Frontier.Take(25).Select(f => $"• {f.Name} — {Kinship.AncestorLabel(f.Generation)} (generation {f.Generation})"))))));
    }
}

// =====================================================================================  CONNECTIONS (calculator + PathFinder)
public sealed class ConnectionsPage : UserControl
{
    private string? _a, _b, _pa, _pb;
    private readonly StackPanel _calcOut = new();
    private readonly StackPanel _pathOut = new();
    private readonly ComboBox _mode = Ui.Combo([PathModes.All, PathModes.Biological, PathModes.Family, PathModes.Social, PathModes.Professional, PathModes.Historical]);
    private readonly CheckBox _documented = new() { Content = "Documented (verified) connections only" };
    private readonly CheckBox _leads = new() { Content = "Include unverified research leads" };

    public ConnectionsPage()
    {
        _a = MainWindow.Perspective;
        Content = Ui.Page(Ui.H1("Connections"),
            Ui.H2("Exact relationship calculator"),
            Ui.Muted("Blood relationships use biological parent→child links and lowest-common-ancestor maths. Adoption, marriage, step and in-law relationships are reported separately."),
            Ui.Wrap(Ui.PersonPicker("Perspective person (defaults to current perspective)", p => _a = p.Id), Ui.PersonPicker("Target person", p => _b = p.Id)),
            Ui.Wrap(Ui.Btn("Calculate", () => { if (_a is not null && _b is not null) Calculate(_a, _b); }), Ui.Btn("Use as current perspective", () => { if (_a is not null) MainWindow.Perspective = _a; }, true)),
            _calcOut,
            Ui.H2("PathFinder — six degrees of separation"),
            Ui.Muted("Graph search over supported links only. A professional or social path is never presented as a family relationship."),
            Ui.Wrap(Ui.PersonPicker("Person A", p => _pa = p.Id), Ui.PersonPicker("Person B", p => _pb = p.Id)),
            Ui.Wrap(Ui.Muted("Filter "), _mode, _documented, _leads, Ui.Btn("Find paths", FindPaths)),
            _pathOut);
    }

    public void Calculate(string a, string b)
    {
        _a = a; _b = b;
        _calcOut.Children.Clear();
        var r = new RelationshipCalculator(GraphSnapshot.Load(App.Hq.App.Db)).Calculate(a, b);
        _calcOut.Children.Add(Ui.Card(Ui.Stack(Ui.Text(r.Summary, 15, true))));
        foreach (var f in r.Findings)
        {
            var sp = Ui.Stack(Ui.Wrap(Ui.Text(f.Label, 15, true), Ui.Badge(f.Kind, Theme.CategoryColor(f.Kind == "blood" ? "biological" : "legal")), Ui.Badge(f.Provisional ? "provisional" : "verified chain", Ui.StatusColor(f.Provisional ? "unverified" : "verified"))));
            if (f.CommonAncestorNames.Count > 0) sp.Children.Add(Ui.Muted($"Shared ancestor(s): {string.Join(" & ", f.CommonAncestorNames)} — {f.GenerationsUp} generation(s) up from {r.PerspectiveName}, {f.GenerationsDown} down to {r.TargetName}."));
            sp.Children.Add(Ui.Text(string.Join("\n", f.Chain.Select(s => $"• {s.Name}{(s.StepLabel is null or "start" ? "" : " — " + s.StepLabel)}{(s.EdgeStatus is null ? "" : $"  [{s.EdgeStatus}]")}"))));
            foreach (var n in f.Notes) sp.Children.Add(Ui.Muted("Note: " + n));
            _calcOut.Children.Add(Ui.Card(sp));
        }
    }

    private void FindPaths()
    {
        _pathOut.Children.Clear();
        if (_pa is null || _pb is null) return;
        var mode = (string)_mode.SelectedItem;
        var r = new PathFinder(GraphSnapshot.Load(App.Hq.App.Db, PathModes.Filter(mode, _documented.IsChecked == true, _leads.IsChecked == true))).Find(_pa, _pb, mode, 4);
        _pathOut.Children.Add(Ui.Text(r.Message, 14, true));
        var i = 0;
        foreach (var p in r.Paths)
        {
            var sp = Ui.Stack(Ui.Wrap(Ui.Text(i++ == 0 ? $"Shortest: {p.Steps} step(s)" : $"Alternative: {p.Steps} step(s)", 14, true), Ui.Badge(p.Classification, Colors.SkyBlue),
                p.ContainsUnverified ? Ui.Badge("contains unverified links", Ui.StatusColor("unverified")) : Ui.Badge("all links verified", Ui.StatusColor("verified"))));
            for (var k = 0; k < p.Links.Count; k++)
                sp.Children.Add(Ui.Text($"{p.Names[k]}  —{p.Links[k].Label}→  {p.Names[k + 1]}   [{p.Links[k].Category}, {p.Links[k].Status}]"));
            _pathOut.Children.Add(Ui.Card(sp));
        }
    }
}
