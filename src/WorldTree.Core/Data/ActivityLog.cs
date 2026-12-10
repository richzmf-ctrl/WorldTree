using System.Globalization;
using System.Text.RegularExpressions;

namespace WorldTree.Core.Data;

public sealed record ActivityEvent(long Id, string Ts, string Department, string Kind, string Message, string? Ref);
public sealed record AuditEvent(long Id, string Ts, string Actor, string Action, string? Target, string? Detail);

/// <summary>
/// Persistent activity timeline + audit log. Every event shown in the Command Center or on the
/// iPhone LIVE tab is written here by the component that actually did the work; subscribers
/// (WebSocket clients, desktop UI) are notified after the row is committed.
/// </summary>
public sealed class ActivityLog(Database db)
{
    public event Action<ActivityEvent>? Published;

    public ActivityEvent Record(string department, string kind, string message, string? reference = null)
    {
        var ts = Database.Now();
        var id = db.Write((c, t) =>
        {
            Database.Exec(c, "INSERT INTO activity_events(ts,department,kind,message,ref) VALUES($ts,$d,$k,$m,$r)", new { ts, d = department, k = kind, m = message, r = reference }, t);
            return Database.Scalar<long>(c, "SELECT last_insert_rowid()", null, t);
        });
        var ev = new ActivityEvent(id, ts, department, kind, message, reference);
        try { Published?.Invoke(ev); } catch { /* subscribers must not break the writer */ }
        return ev;
    }

    public List<ActivityEvent> Recent(int limit = 100, long afterId = 0) => db.Query(
        "SELECT id,ts,department,kind,message,ref FROM activity_events WHERE id>$a ORDER BY id DESC LIMIT $l",
        new { a = afterId, l = limit },
        r => new ActivityEvent(r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetString(3), r.GetString(4), r.IsDBNull(5) ? null : r.GetString(5)));

    public void Audit(string actor, string action, string? target = null, string? detail = null) =>
        db.Exec("INSERT INTO audit_events(ts,actor,action,target,detail) VALUES($ts,$a,$ac,$t,$d)", new { ts = Database.Now(), a = actor, ac = action, t = target, d = detail });

    public List<AuditEvent> AuditTrail(int limit = 200) => db.Query(
        "SELECT id,ts,actor,action,target,detail FROM audit_events ORDER BY id DESC LIMIT $l", new { l = limit },
        r => new AuditEvent(r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetString(3), Database.Str(r, "target"), Database.Str(r, "detail")));

    /// <summary>Development log entries (features, test runs, blockers) shown on the mobile Evolution tab.</summary>
    public void DevLog(string kind, string title, string? detail = null) =>
        db.Exec("INSERT INTO dev_log(ts,kind,title,detail) VALUES($ts,$k,$t,$d)", new { ts = Database.Now(), k = kind, t = title, d = detail });
}

public static partial class DateParsing
{
    [GeneratedRegex(@"(?<!\d)(\d{3,4})(?!\d)")]
    private static partial Regex YearRx();

    /// <summary>Extracts a year from GEDCOM-style or free text dates ("ABT 1850", "12 MAR 1901", "1901-03-12", "BET 1700 AND 1710").</summary>
    public static int? Year(string? date)
    {
        if (string.IsNullOrWhiteSpace(date)) return null;
        var m = YearRx().Match(date);
        if (!m.Success) return null;
        var y = int.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture);
        if (date.Contains("BC", StringComparison.OrdinalIgnoreCase) || date.Contains("B.C.", StringComparison.OrdinalIgnoreCase)) y = -y;
        return y;
    }
}
