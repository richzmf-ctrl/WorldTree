using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using WorldTree.Core.Data;
using WorldTree.Core.Domain;
using WorldTree.Core.Graph;
using WorldTree.Core.Media;
using WorldTree.Core.Research;
using WorldTree.Core.Social;

namespace WorldTree.Desktop.Pages;

// =====================================================================================  PEOPLE + PROFILE
public sealed class PeoplePage : UserControl
{
    private readonly StackPanel _profile = new();
    private readonly ListBox _results = new() { Height = 220 };
    private readonly TextBox _q = Ui.Input("Search names, alternate names, places, occupations…", 420);

    public PeoplePage()
    {
        _q.TextChanged += (_, _) => Search();
        _results.SelectionChanged += (_, _) => { if (_results.SelectedItem is ListBoxItem { Tag: Person p }) ShowPerson(p.Id); };
        Content = Ui.Page(Ui.H1("People"), Ui.Muted("Full-text search across the world tree (autocomplete). Unknown facts stay unknown — profiles show only stored, sourced information."),
            Ui.Row(_q, Ui.Btn("Add person manually", AddPerson, true)), _results, _profile);
        Search();
    }

    private void Search()
    {
        _results.Items.Clear();
        foreach (var p in App.Hq.App.Store.Search(_q.Text, 60))
            _results.Items.Add(new ListBoxItem { Content = $"{p.DisplayName} {Ui.Years(p)}   · {p.Category.Replace('_', ' ')} · {p.Layer}{(p.IsTestFixture ? " · TEST FIXTURE" : "")}", Tag = p });
    }

    private void AddPerson()
    {
        var name = Microsoft.VisualBasic.Interaction.InputBox("Full name of the person:", "Add person", "");
        if (string.IsNullOrWhiteSpace(name)) return;
        var p = App.Hq.App.Store.AddPerson(new Person { DisplayName = name.Trim(), Visibility = Visibilities.Private });
        App.Hq.App.Log.Audit("user", "person.created", p.Id);
        ShowPerson(p.Id);
    }

    public void ShowPerson(string id)
    {
        var app = App.Hq.App;
        var p = app.Store.GetPerson(id);
        _profile.Children.Clear();
        if (p is null) return;
        var g = GraphSnapshot.Load(app.Db, GraphFilter.WithLeads());

        // Overview
        var ov = Ui.Stack(Ui.Wrap(Ui.Text(p.DisplayName, 22, true), Ui.Badge(p.Category.Replace('_', ' '), Theme.PersonColor(p.Category)), Ui.Badge("layer: " + p.Layer, Colors.SkyBlue),
                Ui.Badge("visibility: " + p.Visibility, Colors.LightGray)),
            Ui.Text($"Born: {p.BirthDate ?? "unknown"}{(p.BirthPlace is null ? "" : ", " + p.BirthPlace)}"),
            Ui.Text($"Died: {p.DeathDate ?? (p.IsLiving ? "living" : "unknown")}{(p.DeathPlace is null ? "" : ", " + p.DeathPlace)}"));
        if (p.Occupation is not null) ov.Children.Add(Ui.Text("Description / occupation: " + p.Occupation));
        if (p.AlternateNames.Count > 0) ov.Children.Add(Ui.Muted("Also known as: " + string.Join(", ", p.AlternateNames)));
        if (p.ExternalIds.Count > 0) ov.Children.Add(Ui.Muted("Identifiers: " + string.Join(", ", p.ExternalIds.Where(k => !k.Key.StartsWith("gedcom-xref")).Select(k => $"{k.Key}={k.Value}"))));
        if (p.IsMinor) ov.Children.Add(Ui.Badge("MINOR — protected; never shared or researched", Colors.OrangeRed));
        if (p.IsTestFixture) ov.Children.Add(Ui.Badge("TEST FIXTURE — synthetic data", Colors.Orange));
        if (p.Notes is not null) ov.Children.Add(Ui.Muted("Notes: " + p.Notes));
        var rels = app.Store.RelationshipsOf(p.Id);
        ov.Children.Add(Ui.Muted($"Evidence-backed summary: {rels.Count} recorded relationship(s) ({rels.Count(r => r.Status == RelStatus.Verified)} verified, {rels.Count(r => r.Status == RelStatus.Proposed)} awaiting review)."));
        ov.Children.Add(Ui.Wrap(
            Ui.Btn("Set as current perspective", () => MainWindow.Perspective = p.Id),
            Ui.Btn("Relationship to my perspective", () => MainWindow.Instance?.Navigate("Connections", c => ((ConnectionsPage)c).Calculate(MainWindow.Perspective ?? p.Id, p.Id)), true),
            Ui.Btn("FameLines from this person", () => { MainWindow.Perspective = p.Id; MainWindow.Instance?.Navigate("FameLines"); }, true),
            Ui.Btn("Research this person", () => Research(p), true)));
        _profile.Children.Add(Ui.Card(ov));

        // Family / known relationships
        var fam = new StackPanel();
        foreach (var r in rels.OrderBy(r => r.Category))
        {
            var other = r.FromId == p.Id ? r.ToId : r.FromId;
            var label = r.Type switch
            {
                RelTypes.BiologicalParent => r.FromId == p.Id ? "parent of" : "child of",
                RelTypes.AdoptiveParent => r.FromId == p.Id ? "adoptive parent of" : "adopted child of",
                _ => RelTypes.Catalog.TryGetValue(r.Type, out var m) ? m.Label : r.Type,
            };
            var srcs = app.Store.SourcesForRelationship(r.Id);
            var row = Ui.Wrap(Ui.Badge(r.Category, Theme.CategoryColor(r.Category)), Ui.Text($"{label} "), new TextBlock { Text = g.Name(other), FontWeight = FontWeights.SemiBold, Cursor = System.Windows.Input.Cursors.Hand, Tag = other },
                Ui.Badge(r.Status, Ui.StatusColor(r.Status)), Ui.Muted($"  {app.Store.IndependentSourceCount(r.Id)} independent source(s): {string.Join("; ", srcs.Select(s => s.Title).Take(3))}"));
            ((TextBlock)row.Children[2]).MouseLeftButtonUp += (_, _) => ShowPerson(other);
            fam.Children.Add(row);
        }
        if (rels.Count == 0) fam.Children.Add(Ui.Muted("No relationships recorded."));
        _profile.Children.Add(Ui.Card(Ui.Stack(Ui.H2("Known relationships (family · social · professional · historical)"), fam)));

        // Productions & organisations
        var parts = app.Store.ParticipationsOf(p.Id);
        if (parts.Count > 0)
            _profile.Children.Add(Ui.Card(Ui.Stack(Ui.H2("Public productions, organisations, schools & events"),
                Ui.Text(string.Join("\n", parts.Select(x => $"• {x.Entity.Name} ({x.Entity.Kind}) — {x.Role}"))))));

        // Evidence & research history
        var ev = app.Store.EvidenceFor(personId: p.Id);
        if (ev.Count > 0)
            _profile.Children.Add(Ui.Card(Ui.Stack(Ui.H2("Source records & evidence"),
                Ui.Text(string.Join("\n", ev.Take(30).Select(e => $"• [{e.Status}] {e.Claim}{(e.Quote is null ? "" : $" — “{e.Quote}”")}{(e.TimestampRef is null ? "" : " @" + e.TimestampRef)} ({e.ExtractedBy})"))))));
        var contradictions = app.Veritas.DetectContradictions().Where(c => c.PersonId == p.Id).ToList();
        if (contradictions.Count > 0)
            _profile.Children.Add(Ui.Card(Ui.Stack(Ui.H2("Conflicting evidence"), Ui.Text(string.Join("\n", contradictions.Select(c => $"⚠ {c.Kind}: {c.Detail}"))))));

        // Privacy settings
        var vis = Ui.Combo([Visibilities.Private, Visibilities.Family, Visibilities.Participants, Visibilities.Public], p.Visibility);
        var cat = Ui.Combo([PersonCategory.Private, PersonCategory.Participant, PersonCategory.PublicFigure, PersonCategory.Historical, PersonCategory.Fictional], p.Category);
        var layer = Ui.Combo(EvidenceLayer.All, p.Layer);
        var living = new CheckBox { Content = "Living", IsChecked = p.IsLiving };
        _profile.Children.Add(Ui.Card(Ui.Stack(Ui.H2("Privacy settings"),
            Ui.Muted("Enforced on the server for every paired device. Living private people are visible only to owner-level devices; minors are never shared."),
            Ui.Wrap(Ui.Muted("Visibility "), vis, Ui.Muted(" Category "), cat, Ui.Muted(" Evidence layer "), layer, living),
            Ui.Wrap(Ui.Btn("Save", () =>
                {
                    app.Store.UpdatePerson(p with { Visibility = (string)vis.SelectedItem, Category = (string)cat.SelectedItem, Layer = (string)layer.SelectedItem, IsLiving = living.IsChecked == true });
                    app.Log.Audit("user", "person.privacy", p.Id, $"{vis.SelectedItem}/{cat.SelectedItem}/{layer.SelectedItem}");
                    ShowPerson(p.Id);
                }),
                Ui.Btn("Record research consent (opt-in participant)", () => { app.Guardian.GrantConsent(p.Id, "research", "user", "Recorded by owner on behalf of a consenting participant"); MessageBox.Show("Consent recorded."); }, true),
                Ui.Btn("Revoke consent & stop research", () => app.Guardian.RevokeConsent(p.Id, "user"), true)))));
    }

    private static void Research(Person p)
    {
        try
        {
            var mode = p.Category is PersonCategory.PublicFigure ? ResearchModes.PublicFigure : p.Category == PersonCategory.Historical ? ResearchModes.Historical : ResearchModes.Family;
            App.Hq.App.Research.CreateRun(new ResearchRunSpec { Title = "Research " + p.DisplayName, Mode = mode, RootPersonId = p.Id, RootName = p.ExternalIds.ContainsKey("wikidata") ? null : p.DisplayName });
            MessageBox.Show("Research assignment queued. Follow it in the Research Center.", "Research");
        }
        catch (UnauthorizedAccessException ex) { MessageBox.Show(ex.Message, "GUARDIAN"); }
    }
}

// =====================================================================================  FRIENDS
public sealed class FriendsPage : UserControl
{
    private readonly DataGrid _grid = Ui.Grid(null, 380);
    private readonly ComboBox _group = Ui.Combo(new[] { "(all)" }.Concat(SocialCenter.Groups));
    private readonly CheckBox _mutual = new() { Content = "Mutual follows only" };

    public FriendsPage()
    {
        _group.SelectionChanged += (_, _) => Load(); _mutual.Checked += (_, _) => Load(); _mutual.Unchecked += (_, _) => Load();
        var groupSet = Ui.Combo(SocialCenter.Groups, "confirmed_friend");
        Content = Ui.Page(Ui.H1("Friends"),
            Ui.Muted("Built only from YOUR OWN official data exports. A mutual follow is shown as a mutual follow — it is never assumed to be a close friend or relative. " +
                     "Nobody else's network is crawled or monitored."),
            Ui.Wrap(Ui.Btn("Import Instagram data export (zip or folder)…", ImportInstagram), Ui.Btn("Import CSV (handle,display_name,follows_me,i_follow)…", ImportCsv, true)),
            Ui.Wrap(Ui.Muted("Group "), _group, _mutual),
            _grid,
            Ui.Wrap(Ui.Muted("Selected contact → "), groupSet, Ui.Btn("Set group", () => { foreach (SocialContact c in _grid.SelectedItems) App.Hq.App.Social.SetGroup(c.Id, (string)groupSet.SelectedItem); Load(); }, true),
                Ui.Btn("Link to my tree as mutual follow", () => Link(false), true), Ui.Btn("Link as CONFIRMED friend", () => Link(true), true)));
        Load();
    }

    private void Load()
    {
        var g = (string)_group.SelectedItem;
        _grid.ItemsSource = App.Hq.App.Social.Contacts(g == "(all)" ? null : g, _mutual.IsChecked == true);
    }

    private void Link(bool confirmed)
    {
        var root = App.Hq.App.RootPersonId;
        if (root is null) { MessageBox.Show("Choose your own profile first (My Family Tree → Set as ME)."); return; }
        foreach (SocialContact c in _grid.SelectedItems) App.Hq.App.Social.LinkToPerson(c.Id, root, confirmed);
        Load();
    }

    private void ImportInstagram()
    {
        var dlg = new OpenFileDialog { Filter = "Instagram export (*.zip;*.json)|*.zip;*.json|All files|*.*" };
        if (dlg.ShowDialog() != true) return;
        var r = App.Hq.App.Social.ImportInstagramExport(dlg.FileName);
        MessageBox.Show($"Instagram export imported: {r.Followers} followers, {r.Following} following, {r.Mutual} mutual follows.", "Friends");
        Load();
    }

    private void ImportCsv()
    {
        var dlg = new OpenFileDialog { Filter = "CSV (*.csv)|*.csv" };
        if (dlg.ShowDialog() != true) return;
        var platform = Microsoft.VisualBasic.Interaction.InputBox("Platform name (e.g. linkedin, x, tiktok):", "CSV import", "linkedin");
        if (string.IsNullOrWhiteSpace(platform)) return;
        if (!Platforms.All.Any(p => p.Platform == platform)) { MessageBox.Show("Unknown platform."); return; }
        var r = App.Hq.App.Social.ImportCsv(platform, dlg.FileName);
        MessageBox.Show($"{r.Followers} followers / {r.Following} following / {r.Mutual} mutual imported.");
        Load();
    }
}

// =====================================================================================  RESEARCH CENTER
public sealed class ResearchPage : UserControl
{
    private readonly DataGrid _runs = Ui.Grid(null, 220);
    private readonly DataGrid _tasks = Ui.Grid(null, 200);
    private readonly StackPanel _findings = new();
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(3) };

    public ResearchPage()
    {
        var subject = Ui.Input("Name or Wikidata Q-id (e.g. Q7259)", 300);
        var mode = Ui.Combo([ResearchModes.Family, ResearchModes.FameLines, ResearchModes.PublicFigure, ResearchModes.Historical, ResearchModes.Community]);
        var depth = Ui.Input("Max depth (0 = unlimited)", 70); depth.Text = "3";
        var people = Ui.Input("Max individuals", 80); people.Text = "250";
        var budget = Ui.Input("Daily task budget", 80); budget.Text = "2000";
        var hours = Ui.Input("Time limit (hours)", 60); hours.Text = "8";
        _runs.SelectionChanged += (_, _) => LoadTasks();
        Content = Ui.Page(Ui.H1("Research Center"),
            Ui.Muted("Persistent, resumable assignments. Workers keep running while this window is closed (tray) and resume after a restart. " +
                     "Research stops when it reaches a boundary, when consent is revoked, or when the required evidence cannot be obtained. If the PC sleeps or is off, nothing runs."),
            Ui.H2("New assignment"),
            Ui.Wrap(subject, mode),
            Ui.Wrap(Ui.Muted("Depth"), depth, Ui.Muted("Max people"), people, Ui.Muted("Daily budget"), budget, Ui.Muted("Hours"), hours),
            Ui.Wrap(Ui.Btn("Start research", () =>
            {
                var s = subject.Text.Trim();
                var isQ = System.Text.RegularExpressions.Regex.IsMatch(s, @"^Q\d+$");
                App.Hq.App.Research.CreateRun(new ResearchRunSpec
                {
                    Title = "Research " + s, Mode = (string)mode.SelectedItem, RootWikidataKey = isQ ? s : null, RootName = isQ ? null : s,
                    MaxDepth = int.Parse(depth.Text), MaxPeople = int.Parse(people.Text), DailyTaskBudget = int.Parse(budget.Text), TimeLimitMinutes = (int)(double.Parse(hours.Text) * 60),
                });
                Load();
            }), Ui.Btn("Pause ALL research", () => App.Hq.App.Research.GloballyPaused = true, true), Ui.Btn("Resume ALL research", () => App.Hq.App.Research.GloballyPaused = false, true)),
            Ui.H2("Assignments"), _runs,
            Ui.Wrap(Ui.Btn("Pause selected", () => Act("paused"), true), Ui.Btn("Resume selected", () => Act("active"), true), Ui.Btn("Stop selected", () => Act("stopped"), true)),
            Ui.H2("Tasks of selected assignment"), _tasks,
            Ui.H2("Findings awaiting review (VERITAS)"), _findings);
        _timer.Tick += (_, _) => Load();
        _timer.Start();
        Unloaded += (_, _) => _timer.Stop();
        Load(); LoadFindings();
    }

    private void Act(string status)
    {
        if (_runs.SelectedItem is ResearchRun r) { App.Hq.App.Research.SetRunStatus(r.Id, status, "desktop"); Load(); }
    }

    private void Load()
    {
        var sel = (_runs.SelectedItem as ResearchRun)?.Id;
        _runs.ItemsSource = App.Hq.App.Research.Runs();
        if (sel is not null) _runs.SelectedItem = ((IEnumerable<ResearchRun>)_runs.ItemsSource).FirstOrDefault(r => r.Id == sel);
    }

    private void LoadTasks() { if (_runs.SelectedItem is ResearchRun r) _tasks.ItemsSource = App.Hq.App.Research.Tasks(r.Id); }

    private void LoadFindings()
    {
        _findings.Children.Clear();
        var list = App.Hq.App.Veritas.PendingFindings(100);
        if (list.Count == 0) _findings.Children.Add(Ui.Muted("No proposed findings. (Database facts from Wikidata are recorded as 'unverified' with their source; statements from media are 'proposed' and need review.)"));
        foreach (var f in list)
        {
            var label = RelTypes.Catalog.TryGetValue(f.Relationship.Type, out var m) ? m.Label : f.Relationship.Type;
            _findings.Children.Add(Ui.Card(Ui.Stack(
                Ui.Text($"{f.FromName} — {label} — {f.ToName}", 14, true),
                Ui.Muted($"{f.IndependentSources} independent source(s): {string.Join("; ", f.Sources.Select(s => s.Title))}"),
                Ui.Text(string.Join("\n", f.Evidence.Select(e => $"“{e.Quote}” {(e.TimestampRef is null ? "" : "@" + e.TimestampRef)}"))),
                Ui.Row(Ui.Btn("Approve", () => { App.Hq.App.Veritas.Decide(f.Relationship.Id, true, "desktop"); LoadFindings(); }),
                       Ui.Btn("Reject", () => { App.Hq.App.Veritas.Decide(f.Relationship.Id, false, "desktop"); LoadFindings(); }, true)))));
        }
    }
}

// =====================================================================================  VISUAL INTELLIGENCE / MULTIMEDIA HUB
public sealed class VisualIntelligencePage : UserControl
{
    private readonly DataGrid _grid = Ui.Grid(null, 220);
    private readonly StackPanel _out = new();

    public VisualIntelligencePage()
    {
        var perm = Ui.Combo(MediaPermissions.Processable.Append(MediaPermissions.Unknown), MediaPermissions.OwnContent);
        var speaker = Ui.Input("Speaker (from credits/caption — never from a face)", 320);
        var url = Ui.Input("Official source URL (optional, for attribution)", 360);
        Content = Ui.Page(Ui.H1("Visual Intelligence — Project ALLSEEING"),
            Ui.Muted("Local OCR, document layout, PDF text, frame sampling and speech transcription via the JARVIS AI worker. Only files you are authorised to analyse; protected streams are never downloaded. " +
                     "JARVIS never identifies people from faces and never infers kinship from resemblance or co-appearance. Statements become research leads awaiting review."),
            Ui.Wrap(Ui.Muted("Processing permission"), perm, speaker, url),
            Ui.Wrap(Ui.BtnAsync("Add & analyse file…", async () =>
            {
                var dlg = new OpenFileDialog { Filter = "Media & documents|*.png;*.jpg;*.jpeg;*.tif;*.tiff;*.bmp;*.pdf;*.wav;*.mp3;*.m4a;*.flac;*.mp4;*.mov;*.mkv;*.webm;*.txt|All files|*.*" };
                if (dlg.ShowDialog() != true) return;
                var ext = Path.GetExtension(dlg.FileName).ToLowerInvariant();
                var kind = ext == ".pdf" ? "pdf" : ext is ".wav" or ".mp3" or ".m4a" or ".flac" ? "audio" : ext is ".mp4" or ".mov" or ".mkv" or ".webm" ? "video" : ext == ".txt" ? "text" : "image";
                var a = App.Hq.App.Media.Register(Path.GetFileName(dlg.FileName), dlg.FileName, string.IsNullOrWhiteSpace(url.Text) ? null : url.Text, kind, (string)perm.SelectedItem);
                Load();
                var (asset, statements, leads) = await App.Hq.App.Media.AnalyzeAsync(a.Id, string.IsNullOrWhiteSpace(speaker.Text) ? null : speaker.Text.Trim());
                Show(asset, statements, leads);
                Load();
            })),
            Ui.H2("Media research sessions"), _grid, _out);
        _grid.SelectionChanged += (_, _) => { if (_grid.SelectedItem is MediaAsset m) Show(m, null, null); };
        Load();
    }

    private void Load() => _grid.ItemsSource = App.Hq.App.Media.All().Select(m => m).ToList();

    private void Show(MediaAsset a, List<ExtractedStatement>? st, int? leads)
    {
        _out.Children.Clear();
        var sp = Ui.Stack(Ui.Text(a.Title, 16, true), Ui.Muted($"Type: {a.Kind} · Permission: {a.Permission} · Status: {a.Status} ({a.Progress:P0}){(a.Url is null ? "" : " · " + a.Url)}"));
        if (a.Error is not null) sp.Children.Add(Ui.Badge("Error: " + a.Error, Colors.OrangeRed));
        if (a.OcrText is not null) { sp.Children.Add(Ui.H2("Visible text (OCR)")); sp.Children.Add(new TextBox { Text = a.OcrText, IsReadOnly = true, Height = 160, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }); }
        if (a.Transcript is not null) { sp.Children.Add(Ui.H2("Transcript")); sp.Children.Add(new TextBox { Text = a.Transcript, IsReadOnly = true, Height = 120, TextWrapping = TextWrapping.Wrap }); }
        if (st is not null)
        {
            sp.Children.Add(Ui.H2($"Extracted statements ({st.Count}) · candidate discoveries: {leads}"));
            foreach (var s in st) sp.Children.Add(Ui.Wrap(Ui.Text($"{s.Subject} → {s.Relation} → {s.Object}"), Ui.Badge(s.Speculative ? "speculation — not a lead" : "explicit statement", s.Speculative ? Colors.OrangeRed : Colors.LightGreen), Ui.Muted(s.Timestamp is null ? "" : "@" + s.Timestamp)));
        }
        _out.Children.Add(Ui.Card(sp));
    }
}

// =====================================================================================  CONNECTED ACCOUNTS
public sealed class AccountsPage : UserControl
{
    public AccountsPage()
    {
        var list = new StackPanel();
        foreach (var a in App.Hq.App.Social.AccountsWithCapabilities())
        {
            var platform = a.Platform;
            var sp = Ui.Stack(Ui.Wrap(Ui.Text(platform.ToUpperInvariant(), 15, true), Ui.Badge(a.AccountConnected ? "account connected" : "not connected", a.AccountConnected ? Colors.LightGreen : Colors.Gray),
                    Ui.Badge(a.DataImportAvailable ? "data import available" : "integration unavailable in V0.1.0", a.DataImportAvailable ? Colors.SkyBlue : Colors.Gray),
                    Ui.Badge(a.PermissionsRestricted ? "permissions restricted by platform" : "API access", Colors.Orange)),
                Ui.Muted("Authorized information: " + a.AuthorizedInformation + " · Media access: " + a.MediaAccess + " · Contact list: " + a.ContactListAccess),
                Ui.Muted("How to export: " + a.ExportInstructions),
                Ui.Muted("Limitations: " + a.Limitations),
                Ui.Row(Ui.Btn("Disconnect", () => App.Hq.App.Social.Disconnect(platform, false), true),
                       Ui.Btn("Disconnect & delete imported data", () => { if (MessageBox.Show("Delete all imported data for " + platform + "?", "Confirm", MessageBoxButton.YesNo) == MessageBoxResult.Yes) App.Hq.App.Social.Disconnect(platform, true); }, true)));
            list.Children.Add(Ui.Card(sp));
        }
        Content = Ui.Page(Ui.H1("Connected Accounts"),
            Ui.Muted("Each integration reports what the platform genuinely allows. Connecting an account never grants access to other people's private information. " +
                     "Passwords are never requested or stored; OAuth tokens (when used) are stored with Windows DPAPI. Platform restrictions, private accounts, CAPTCHAs and rate limits are never bypassed."),
            list);
    }
}

// =====================================================================================  SOURCES
public sealed class SourcesPage : UserControl
{
    public SourcesPage()
    {
        var db = App.Hq.App.Db;
        var sources = db.Query("SELECT s.title, s.kind, s.url, s.origin_key, (SELECT COUNT(*) FROM relationship_sources rs WHERE rs.source_id=s.id) AS claims FROM sources s ORDER BY claims DESC LIMIT 500", null,
            r => new { Title = r.GetString(0), Kind = r.GetString(1), Url = Database.Str(r, "url"), Origin = Database.Str(r, "origin_key"), Claims = r.GetInt64(4) });
        var failures = db.Query("SELECT adapter, subject, error, at FROM source_failures ORDER BY id DESC LIMIT 200", null,
            r => new { Adapter = r.GetString(0), Subject = Database.Str(r, "subject"), Error = r.GetString(2), At = r.GetString(3) });
        Content = Ui.Page(Ui.H1("Sources"),
            Ui.Muted("Original records are prioritised over copied family trees. Sources sharing the same underlying origin are counted once — repeated copies are not independent confirmation."),
            Ui.H2("Research source capabilities"), Ui.Grid(SourceRegistry.All, 260),
            Ui.H2("Sources in the world tree"), Ui.Grid(sources, 300),
            Ui.H2("Recorded source failures"), Ui.Grid(failures, 180),
            Ui.H2("Contradictions (VERITAS)"), Ui.Grid(App.Hq.App.Veritas.DetectContradictions().Select(c => new { c.Kind, c.PersonName, c.Detail }).ToList(), 200));
    }
}

// =====================================================================================  DUPLICATE MANAGER
public sealed class DuplicatesPage : UserControl
{
    private readonly StackPanel _list = new();
    private readonly DataGrid _history = Ui.Grid(null, 200);

    public DuplicatesPage()
    {
        Content = Ui.Page(Ui.H1("Duplicate Manager — WORLDTREE IDENTITY CORE"),
            Ui.Muted("Profiles are never merged because of a shared name or resemblance. Each candidate shows the evidence used. Every merge stores a full snapshot and can be reversed."),
            Ui.Row(Ui.Btn("Scan for duplicates now", () => { App.Hq.App.Identity.ScanForDuplicates(); Load(); })),
            _list, Ui.H2("Merge history"), _history,
            Ui.Row(Ui.Btn("Reverse selected merge", () =>
            {
                if (_history.SelectedItem is null) return;
                var id = (string)_history.SelectedItem.GetType().GetProperty("Id")!.GetValue(_history.SelectedItem)!;
                App.Hq.App.Identity.ReverseMerge(id, "desktop"); Load();
            }, true)));
        Load();
    }

    private void Load()
    {
        _list.Children.Clear();
        var store = App.Hq.App.Store;
        var cands = App.Hq.App.Identity.Candidates();
        if (cands.Count == 0) _list.Children.Add(Ui.Muted("No open duplicate candidates."));
        foreach (var c in cands.Take(100))
        {
            var a = store.GetPerson(c.AId, false)!; var b = store.GetPerson(c.BId, false)!;
            string Desc(Person p) => $"{p.DisplayName} {Ui.Years(p)}\nBorn: {p.BirthDate ?? "?"} {p.BirthPlace}\nDied: {p.DeathDate ?? "?"} {p.DeathPlace}\n{store.RelationshipsOf(p.Id).Count} relationships";
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition()); grid.ColumnDefinitions.Add(new ColumnDefinition());
            var left = Ui.Text(Desc(a)); var right = Ui.Text(Desc(b)); Grid.SetColumn(right, 1);
            grid.Children.Add(left); grid.Children.Add(right);
            _list.Children.Add(Ui.Card(Ui.Stack(
                Ui.Wrap(Ui.Badge(c.Classification.Replace('_', ' '), c.Classification.Contains("strong") || c.Classification.Contains("exact") ? Colors.LightGreen : Colors.Orange), Ui.Muted($"score {c.Score:0.00}")),
                grid, Ui.Muted("Evidence: " + string.Join(" · ", c.Reasons)),
                Ui.Row(Ui.Btn("Merge (keep left)", () => { App.Hq.App.Identity.Merge(c.AId, c.BId, "desktop", c.Id); Load(); }),
                       Ui.Btn("Merge (keep right)", () => { App.Hq.App.Identity.Merge(c.BId, c.AId, "desktop", c.Id); Load(); }, true),
                       Ui.Btn("Confirmed distinct people", () => { App.Hq.App.Identity.MarkDistinct(c.Id, "desktop"); Load(); }, true)))));
        }
        _history.ItemsSource = App.Hq.App.Identity.MergeHistory().Select(m => new { m.Id, Survivor = store.GetPerson(m.SurvivorId, false)?.DisplayName, Merged = store.GetPerson(m.MergedId, false)?.DisplayName, m.MergedAt, m.ReversedAt }).ToList();
    }
}
