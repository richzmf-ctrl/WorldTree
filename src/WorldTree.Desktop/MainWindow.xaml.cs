using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using WorldTree.Desktop.Pages;

namespace WorldTree.Desktop;

public partial class MainWindow : Window
{
    public static MainWindow? Instance { get; private set; }
    private readonly Dictionary<string, Func<UserControl>> _pages;
    private readonly DispatcherTimer _statusTimer = new() { Interval = TimeSpan.FromSeconds(3) };

    public static readonly string[] NavOrder =
    [
        "Dashboard", "World Tree", "My Family Tree", "FameLines", "Friends", "People", "Celebrity Network", "Historical Network",
        "Connections", "Research Center", "Visual Intelligence", "Connected Accounts", "Sources", "Duplicate Manager",
        "JARVIS", "Evolution Lab", "Mobile Devices", "Settings",
    ];

    public MainWindow()
    {
        InitializeComponent();
        Instance = this;
        _pages = new()
        {
            ["Dashboard"] = () => new DashboardPage(),
            ["World Tree"] = () => new GraphPage("World Graph", "all", null),
            ["My Family Tree"] = () => new FamilyTreePage(),
            ["FameLines"] = () => new FameLinesPage(),
            ["Friends"] = () => new FriendsPage(),
            ["People"] = () => new PeoplePage(),
            ["Celebrity Network"] = () => new GraphPage("Celebrity Network", "professional", "public_figure"),
            ["Historical Network"] = () => new GraphPage("Historical Network", "historical", "historical"),
            ["Connections"] = () => new ConnectionsPage(),
            ["Research Center"] = () => new ResearchPage(),
            ["Visual Intelligence"] = () => new VisualIntelligencePage(),
            ["Connected Accounts"] = () => new AccountsPage(),
            ["Sources"] = () => new SourcesPage(),
            ["Duplicate Manager"] = () => new DuplicatesPage(),
            ["JARVIS"] = () => new JarvisPage(),
            ["Evolution Lab"] = () => new EvolutionPage(),
            ["Mobile Devices"] = () => new DevicesPage(),
            ["Settings"] = () => new SettingsPage(),
        };
        foreach (var n in NavOrder) Nav.Items.Add(new ListBoxItem { Content = n, Padding = new Thickness(10, 7, 10, 7), Foreground = (System.Windows.Media.Brush)FindResource("Fg"), FontSize = 14 });
        Nav.SelectedIndex = 0;
        RefreshPerspective();
        _statusTimer.Tick += (_, _) => UpdateStatus();
        _statusTimer.Start();
        UpdateStatus();
        Closing += (s, e) =>
        {
            if (App.ExitRequested) return;
            e.Cancel = true;      // keep running in the tray; research continues while the PC is on
            Hide();
        };
    }

    private void Nav_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (Nav.SelectedItem is ListBoxItem item) Navigate((string)item.Content);
    }

    public void Navigate(string page, Action<UserControl>? configure = null)
    {
        var ctl = _pages[page]();
        configure?.Invoke(ctl);
        PageHost.Content = ctl;
        var idx = Array.IndexOf(NavOrder, page);
        if (Nav.SelectedIndex != idx) { Nav.SelectionChanged -= Nav_SelectionChanged; Nav.SelectedIndex = idx; Nav.SelectionChanged += Nav_SelectionChanged; }
    }

    public void OpenProfile(string personId) => Navigate("People", c => ((PeoplePage)c).ShowPerson(personId));

    // ------------------------------------------------------------------ perspective
    public static string? Perspective
    {
        get => App.Hq.App.Store.GetSetting("perspective.desktop") is { Length: > 0 } p ? p : App.Hq.App.RootPersonId;
        set { App.Hq.App.Store.SetSetting("perspective.desktop", value ?? ""); Instance?.RefreshPerspective(); }
    }

    public void RefreshPerspective()
    {
        var id = Perspective;
        var name = id is null ? null : App.Hq.App.Store.GetPerson(id)?.DisplayName;
        PerspectiveText.Text = name ?? "(none — import a GEDCOM and choose your profile in My Family Tree)";
        ReturnBtn.IsEnabled = id is not null && id != App.Hq.App.RootPersonId;
    }

    private void Return_Click(object sender, RoutedEventArgs e) { Perspective = App.Hq.App.RootPersonId; Navigate(NavOrder[Math.Max(0, Nav.SelectedIndex)]); }
    private void Theme_Click(object sender, RoutedEventArgs e)
    {
        var t = Theme.Current == "dark" ? "light" : "dark";
        Theme.Apply(t);
        App.Hq.App.Store.SetSetting("ui.theme", t);
    }

    private void UpdateStatus()
    {
        var hq = App.Hq;
        var hb = hq.App.Store.GetSetting("hq.heartbeat");
        HqStatus.Text = $"HQ online · workers {hq.App.Research.WorkerCount}{(hq.App.Research.GloballyPaused ? " (paused)" : "")}\n" +
                        $"Mobile API: {(hq.Server is null ? "off" : $"https :{hq.Port}")}\nAI worker: {hq.WorkerStatus}\n" +
                        $"Heartbeat: {(hb is null ? "—" : DateTimeOffset.Parse(hb).ToLocalTime().ToString("HH:mm:ss"))}";
    }
}
