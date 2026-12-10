using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using WorldTree.Core.Domain;

namespace WorldTree.Desktop;

/// <summary>Small code-first UI kit so every page shares the same look.</summary>
public static class Ui
{
    public static Brush Res(string key) => (Brush)Application.Current.Resources[key];

    public static TextBlock H1(string t) => new() { Text = t, FontSize = 24, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 0, 0, 4) };
    public static TextBlock H2(string t) => new() { Text = t, FontSize = 16, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 12, 0, 6), Foreground = Res("Gold") };
    public static TextBlock Muted(string t) => new() { Text = t, Foreground = Res("Muted"), Margin = new Thickness(0, 0, 0, 6) };
    public static TextBlock Text(string t, double size = 13, bool bold = false) => new() { Text = t, FontSize = size, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal };

    public static Button Btn(string text, Action onClick, bool secondary = false)
    {
        var b = new Button { Content = text };
        if (secondary) b.SetResourceReference(Control.BackgroundProperty, "Border");
        b.Click += async (_, _) =>
        {
            b.IsEnabled = false;
            try { onClick(); await Task.Yield(); }
            catch (Exception ex) { MessageBox.Show(ex.Message, "WorldFamilyTree", MessageBoxButton.OK, MessageBoxImage.Warning); }
            finally { b.IsEnabled = true; }
        };
        return b;
    }

    public static Button BtnAsync(string text, Func<Task> onClick, bool secondary = false)
    {
        var b = new Button { Content = text };
        if (secondary) b.SetResourceReference(Control.BackgroundProperty, "Border");
        b.Click += async (_, _) =>
        {
            b.IsEnabled = false;
            try { await onClick(); }
            catch (Exception ex) { MessageBox.Show(ex.Message, "WorldFamilyTree", MessageBoxButton.OK, MessageBoxImage.Warning); }
            finally { b.IsEnabled = true; }
        };
        return b;
    }

    public static TextBox Input(string placeholder = "", double width = 260)
    {
        var tb = new TextBox { Width = width, ToolTip = placeholder };
        return tb;
    }

    public static StackPanel Row(params UIElement[] items)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 2) };
        foreach (var i in items) sp.Children.Add(i);
        return sp;
    }

    public static WrapPanel Wrap(params UIElement[] items)
    {
        var wp = new WrapPanel { Margin = new Thickness(0, 2, 0, 2) };
        foreach (var i in items) wp.Children.Add(i);
        return wp;
    }

    public static StackPanel Stack(params UIElement[] items)
    {
        var sp = new StackPanel();
        foreach (var i in items) sp.Children.Add(i);
        return sp;
    }

    public static Border Card(UIElement content, double width = double.NaN)
    {
        var b = new Border { Child = content, CornerRadius = new CornerRadius(10), Padding = new Thickness(14), Margin = new Thickness(0, 0, 12, 12), BorderThickness = new Thickness(1), Width = width };
        b.SetResourceReference(Border.BackgroundProperty, "Card");
        b.SetResourceReference(Border.BorderBrushProperty, "Border");
        return b;
    }

    public static Border Tile(string label, string value, string? sub = null)
    {
        var sp = new StackPanel();
        sp.Children.Add(new TextBlock { Text = value, FontSize = 26, FontWeight = FontWeights.Bold });
        sp.Children.Add(Muted(label));
        if (sub is not null) sp.Children.Add(new TextBlock { Text = sub, FontSize = 11, Foreground = Res("Muted") });
        return Card(sp, 190);
    }

    public static ScrollViewer Page(params UIElement[] items)
    {
        var sp = Stack(items);
        sp.Margin = new Thickness(24, 18, 24, 24);
        return new ScrollViewer { Content = sp, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    }

    public static ComboBox Combo(IEnumerable<string> items, string? selected = null)
    {
        var c = new ComboBox();
        foreach (var i in items) c.Items.Add(i);
        c.SelectedItem = selected ?? items.FirstOrDefault();
        return c;
    }

    public static DataGrid Grid(object? items, double height = 300)
    {
        var g = new DataGrid { ItemsSource = items as System.Collections.IEnumerable, Height = height, Margin = new Thickness(0, 0, 0, 8) };
        return g;
    }

    public static Border Badge(string text, Color color)
    {
        return new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(60, color.R, color.G, color.B)), BorderBrush = new SolidColorBrush(color), BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8), Padding = new Thickness(6, 1, 6, 1), Margin = new Thickness(0, 0, 6, 2),
            Child = new TextBlock { Text = text, FontSize = 11, Foreground = new SolidColorBrush(color) },
        };
    }

    public static Color StatusColor(string status) => status switch
    {
        RelStatus.Verified => Color.FromRgb(0x4D, 0xD0, 0x8A),
        RelStatus.Unverified => Color.FromRgb(0xF0, 0xC7, 0x5A),
        RelStatus.Proposed => Color.FromRgb(0xFF, 0x8A, 0x47),
        RelStatus.Disputed => Color.FromRgb(0xFF, 0x5A, 0x5A),
        _ => Color.FromRgb(0xA0, 0xA0, 0xA0),
    };

    /// <summary>Person search box with live autocomplete. Calls <paramref name="picked"/> with the chosen person id.</summary>
    public static StackPanel PersonPicker(string label, Action<Person> picked, double width = 300)
    {
        var box = Input(label, width);
        var list = new ListBox { Width = width, MaxHeight = 180, Visibility = Visibility.Collapsed, Margin = new Thickness(0, 0, 0, 6) };
        var chosen = Muted("");
        box.TextChanged += (_, _) =>
        {
            var q = box.Text.Trim();
            if (q.Length < 2) { list.Visibility = Visibility.Collapsed; return; }
            list.Items.Clear();
            foreach (var p in App.Hq.App.Store.Search(q, 12))
                list.Items.Add(new ListBoxItem { Content = $"{p.DisplayName}  {Years(p)}", Tag = p });
            list.Visibility = list.Items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        };
        list.SelectionChanged += (_, _) =>
        {
            if (list.SelectedItem is ListBoxItem { Tag: Person p })
            {
                chosen.Text = "Selected: " + p.DisplayName;
                list.Visibility = Visibility.Collapsed;
                picked(p);
            }
        };
        return Stack(Muted(label), box, list, chosen);
    }

    public static string Years(Person p) => p.BirthYear is null && p.DeathYear is null ? "" : $"({p.BirthYear?.ToString() ?? "?"}–{(p.DeathYear?.ToString() ?? (p.IsLiving ? "" : "?"))})";
}
