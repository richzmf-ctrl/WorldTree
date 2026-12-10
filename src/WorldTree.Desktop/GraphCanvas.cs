using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using WorldTree.Core.Graph;

namespace WorldTree.Desktop;

/// <summary>
/// Hardware-accelerated graph renderer (DrawingContext). Supports two layouts: layered genealogy
/// (generation rows) and force-directed world graph. Pan with drag, zoom with the wheel, click a
/// node to expand/recentre, double-click to open the profile. Only the loaded neighbourhood is drawn.
/// </summary>
public sealed class GraphCanvas : FrameworkElement
{
    private GraphView? _view;
    private readonly Dictionary<string, Point> _pos = [];
    private double _zoom = 1; private Vector _pan;
    private Point? _dragStart; private Vector _panStart;
    private DateTime _lastClick;
    public bool Layered { get; set; }
    public event Action<string, bool>? NodeClicked; // (id, isEntity)
    public event Action<string>? NodeDoubleClicked;
    public string? Highlight { get; set; }

    public GraphCanvas()
    {
        ClipToBounds = true;
        Focusable = true;
        MouseWheel += (_, e) => { var f = e.Delta > 0 ? 1.15 : 1 / 1.15; var m = e.GetPosition(this); _pan = (Vector)m - ((Vector)m - _pan) * f; _zoom *= f; InvalidateVisual(); };
        MouseLeftButtonDown += OnDown;
        MouseMove += (_, e) => { if (_dragStart is { } s && e.LeftButton == MouseButtonState.Pressed) { _pan = _panStart + (e.GetPosition(this) - s); InvalidateVisual(); } };
        MouseLeftButtonUp += (_, _) => { _dragStart = null; ReleaseMouseCapture(); };
    }

    public void SetView(GraphView view)
    {
        _view = view;
        _pos.Clear();
        if (Layered) LayoutLayered(); else LayoutForce();
        _zoom = 1; _pan = new Vector(ActualWidth / 2, ActualHeight / 2);
        InvalidateVisual();
    }

    private void LayoutLayered()
    {
        foreach (var gen in _view!.Nodes.GroupBy(n => n.Generation).OrderBy(g => g.Key))
        {
            var row = gen.OrderBy(n => n.Name).ToList();
            for (var i = 0; i < row.Count; i++) _pos[row[i].Id] = new Point((i - (row.Count - 1) / 2.0) * 170, gen.Key * 110);
        }
    }

    private void LayoutForce()
    {
        var nodes = _view!.Nodes;
        var rnd = new Random(42);
        foreach (var n in nodes) _pos[n.Id] = n.Id == _view.FocusId ? new Point(0, 0) : new Point(rnd.NextDouble() * 600 - 300, rnd.NextDouble() * 600 - 300);
        var links = _view.Links.Where(l => _pos.ContainsKey(l.From) && _pos.ContainsKey(l.To)).ToList();
        var k = 90.0; var temp = 60.0;
        var ids = nodes.Select(n => n.Id).ToArray();
        var iterations = nodes.Count > 600 ? 60 : 220;
        for (var it = 0; it < iterations; it++)
        {
            var disp = ids.ToDictionary(i => i, _ => new Vector());
            for (var i = 0; i < ids.Length; i++)
                for (var j = i + 1; j < ids.Length; j++)
                {
                    var d = _pos[ids[i]] - _pos[ids[j]];
                    var len = Math.Max(d.Length, 0.01);
                    var f = k * k / len;
                    var v = d / len * f;
                    disp[ids[i]] += v; disp[ids[j]] -= v;
                }
            foreach (var l in links)
            {
                var d = _pos[l.From] - _pos[l.To];
                var len = Math.Max(d.Length, 0.01);
                var v = d / len * (len * len / k);
                disp[l.From] -= v; disp[l.To] += v;
            }
            foreach (var id in ids)
            {
                if (id == _view.FocusId) continue;
                var d = disp[id]; var len = Math.Max(d.Length, 0.01);
                _pos[id] += d / len * Math.Min(len, temp);
            }
            temp *= 0.97;
        }
    }

    private Point Screen(Point p) => new(p.X * _zoom + _pan.X, p.Y * _zoom + _pan.Y);

    protected override void OnRender(DrawingContext dc)
    {
        dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, ActualWidth, ActualHeight));
        if (_view is null) return;
        if (_pan == default) _pan = new Vector(ActualWidth / 2, ActualHeight / 2);
        foreach (var l in _view.Links)
        {
            if (!_pos.TryGetValue(l.From, out var a) || !_pos.TryGetValue(l.To, out var b)) continue;
            var c = Theme.CategoryColor(l.Category);
            var pen = new Pen(new SolidColorBrush(Color.FromArgb(l.Status == "verified" ? (byte)230 : (byte)140, c.R, c.G, c.B)), l.Status == "verified" ? 2 : 1.3);
            if (l.Status is "proposed" or "disputed") pen.DashStyle = DashStyles.Dash;
            dc.DrawLine(pen, Screen(a), Screen(b));
        }
        var tf = new Typeface("Segoe UI");
        var fg = (Brush)Application.Current.Resources["Fg"];
        foreach (var n in _view.Nodes)
        {
            var p = Screen(_pos[n.Id]);
            if (p.X < -100 || p.Y < -60 || p.X > ActualWidth + 100 || p.Y > ActualHeight + 60) continue;
            var col = Theme.PersonColor(n.IsEntity ? n.EntityKind ?? "organization" : n.Category);
            var r = (n.Id == _view.FocusId ? 13 : 9) * Math.Clamp(_zoom, 0.6, 1.6);
            var outline = new Pen(n.Id == Highlight || n.Id == _view.FocusId ? Brushes.White : new SolidColorBrush(Color.FromArgb(160, 255, 255, 255)), n.Id == _view.FocusId ? 3 : 1);
            if (n.IsEntity) dc.DrawRectangle(new SolidColorBrush(col), outline, new Rect(p.X - r, p.Y - r, r * 2, r * 2));
            else dc.DrawEllipse(new SolidColorBrush(col), outline, p, r, r);
            if (_zoom > 0.45)
            {
                var label = n.Name + (n.BirthYear is not null || n.DeathYear is not null ? $" ({n.BirthYear?.ToString() ?? "?"}–{n.DeathYear?.ToString() ?? ""})" : "");
                var ft = new FormattedText(label, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, tf, 11 * Math.Clamp(_zoom, 0.8, 1.3), fg, 1.25);
                dc.DrawText(ft, new Point(p.X - ft.Width / 2, p.Y + r + 2));
            }
        }
        if (_view.Truncated)
            dc.DrawText(new FormattedText("Showing a limited neighbourhood — click a node to load more.", CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, tf, 12, fg, 1.25), new Point(10, 10));
    }

    private void OnDown(object sender, MouseButtonEventArgs e)
    {
        Focus();
        var m = e.GetPosition(this);
        var hit = _view?.Nodes.FirstOrDefault(n => _pos.TryGetValue(n.Id, out var p) && (Screen(p) - m).Length < 14);
        if (hit is not null)
        {
            var dbl = (DateTime.Now - _lastClick).TotalMilliseconds < 350;
            _lastClick = DateTime.Now;
            if (dbl && !hit.IsEntity) NodeDoubleClicked?.Invoke(hit.Id);
            else NodeClicked?.Invoke(hit.Id, hit.IsEntity);
            return;
        }
        _dragStart = m; _panStart = _pan; CaptureMouse();
    }
}
