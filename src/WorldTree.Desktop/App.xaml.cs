using System.Windows;
using WorldTree.Desktop.Pages;
using System.Windows.Media;
using Microsoft.Win32;

namespace WorldTree.Desktop;

/// <summary>
/// Entry point. Modes:
///   (default)       windowed headquarters with tray icon; closing the window keeps research running in the tray
///   --background    start minimised to the tray (used by "Start with Windows")
///   --headless      no UI: database + research workers + mobile API (for a scheduled task / service wrapper)
///   --smoke-test    open every page once against a temporary database and exit 0/1 (CI)
/// </summary>
public partial class App : Application
{
    public static Headquarters Hq { get; internal set; } = null!;
    internal static bool SmokeMode;
    private System.Windows.Forms.NotifyIcon? _tray;
    private MainWindow? _main;
    public static bool ExitRequested;

    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var args = e.Args.Select(a => a.ToLowerInvariant()).ToHashSet();
        DispatcherUnhandledException += (_, ex) =>
        {
            try { Hq?.App.Log.Record("CORE", "ui.error", "Unhandled UI error: " + ex.Exception.Message); } catch { }
            if (SmokeMode) { Console.Error.WriteLine(ex.Exception); File.AppendAllText(Path.Combine(Environment.CurrentDirectory, "smoke-test.log"), "SMOKE TEST FAILED (UI): " + ex.Exception + "\n"); ex.Handled = true; Shutdown(1); return; }
            MessageBox.Show(ex.Exception.Message, "WorldFamilyTree", MessageBoxButton.OK, MessageBoxImage.Warning);
            ex.Handled = true;
        };

        if (args.Contains("--smoke-test")) { SmokeMode = true; Shutdown(await SmokeTest.RunAsync()); return; }

        var mutex = new Mutex(true, "ZMF.WorldFamilyTree.HQ", out var first);
        if (!first) { MessageBox.Show("WorldFamilyTree headquarters is already running (check the system tray).", "WorldFamilyTree"); Shutdown(0); return; }
        GC.KeepAlive(mutex);

        Hq = new Headquarters();
        Theme.Apply(Hq.App.Store.GetSetting("ui.theme") ?? "dark");
        await Hq.StartAsync();

        if (args.Contains("--headless")) return; // runs until the process is stopped

        _tray = new System.Windows.Forms.NotifyIcon
        {
            Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!) ?? System.Drawing.SystemIcons.Application,
            Text = "WorldFamilyTree — J.A.R.V.I.S. HQ",
            Visible = true,
            ContextMenuStrip = new System.Windows.Forms.ContextMenuStrip(),
        };
        _tray.ContextMenuStrip.Items.Add("Open WorldFamilyTree", null, (_, _) => ShowMain());
        _tray.ContextMenuStrip.Items.Add("Pause / resume research", null, (_, _) => Hq.App.Research.GloballyPaused = !Hq.App.Research.GloballyPaused);
        _tray.ContextMenuStrip.Items.Add("Exit (stops research)", null, async (_, _) => await ExitAsync());
        _tray.DoubleClick += (_, _) => ShowMain();
        Hq.App.Log.Published += ev =>
        {
            if (ev.Kind is "run.completed.notify" or "famelines.line")
                Dispatcher.Invoke(() => _tray?.ShowBalloonTip(4000, "WorldFamilyTree", ev.Message, System.Windows.Forms.ToolTipIcon.Info));
        };

        if (!args.Contains("--background")) ShowMain();
    }

    public void ShowMain()
    {
        _main ??= new MainWindow();
        _main.Show();
        if (_main.WindowState == WindowState.Minimized) _main.WindowState = WindowState.Normal;
        _main.Activate();
    }

    public async Task ExitAsync()
    {
        ExitRequested = true;
        _tray?.Dispose();
        _main?.Close();
        await Hq.DisposeAsync();
        Shutdown(0);
    }

    public static void SetStartWithWindows(bool enabled)
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", true)!;
        if (enabled) key.SetValue("WorldFamilyTree", $"\"{Environment.ProcessPath}\" --background");
        else key.DeleteValue("WorldFamilyTree", false);
    }

    public static bool StartsWithWindows()
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
        return key?.GetValue("WorldFamilyTree") is not null;
    }
}

public static class Theme
{
    public static string Current { get; private set; } = "dark";

    public static void Apply(string theme)
    {
        Current = theme;
        var r = Application.Current.Resources;
        void Set(string k, string hex) => r[k] = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
        if (theme == "light")
        {
            Set("Bg", "#F2F6FC"); Set("Panel", "#FFFFFF"); Set("Card", "#FFFFFF"); Set("Border", "#C9D6EA");
            Set("Fg", "#0B1B3A"); Set("Muted", "#4A5F86"); Set("Accent", "#1C64D8"); Set("Gold", "#A07400"); Set("InputBg", "#FFFFFF");
        }
        else
        {
            Set("Bg", "#0A1630"); Set("Panel", "#0F2045"); Set("Card", "#142A57"); Set("Border", "#23407A");
            Set("Fg", "#EAF2FF"); Set("Muted", "#9FB4D9"); Set("Accent", "#4DA3FF"); Set("Gold", "#F0C75A"); Set("InputBg", "#0B1A3A");
        }
    }

    /// <summary>Colour-coded relationship categories (consistent across desktop and iPhone).</summary>
    public static Color CategoryColor(string category) => category switch
    {
        "biological" => Color.FromRgb(0x4D, 0xD0, 0x8A),
        "legal" => Color.FromRgb(0x9B, 0x8C, 0xFF),
        "social" => Color.FromRgb(0xFF, 0x8A, 0xC8),
        "professional" => Color.FromRgb(0xFF, 0xB3, 0x47),
        "shared" => Color.FromRgb(0xFF, 0xD3, 0x6E),
        "historical" => Color.FromRgb(0x5C, 0xC8, 0xFF),
        _ => Color.FromRgb(0xA0, 0xA0, 0xA0),
    };

    public static Color PersonColor(string category) => category switch
    {
        "public_figure" => Color.FromRgb(0xF0, 0xC7, 0x5A),
        "historical" => Color.FromRgb(0x5C, 0xC8, 0xFF),
        "participant" => Color.FromRgb(0xFF, 0x8A, 0xC8),
        "fictional" => Color.FromRgb(0xB0, 0x8C, 0xFF),
        "organization" or "production" or "school" or "event" => Color.FromRgb(0xFF, 0xB3, 0x47),
        _ => Color.FromRgb(0x8F, 0xB4, 0xE8),
    };
}
