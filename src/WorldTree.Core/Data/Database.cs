using Microsoft.Data.Sqlite;

namespace WorldTree.Core.Data;

/// <summary>
/// SQLite-backed master database. One connection per operation (connection pooling is enabled
/// by Microsoft.Data.Sqlite), WAL journaling so the research workers and the API can read while
/// a writer is active. All schema changes go through <see cref="Migrations"/>.
/// </summary>
public sealed class Database
{
    public string Path { get; }
    private readonly string _cs;
    private static readonly SemaphoreSlim WriteGate = new(1, 1);

    public Database(string path)
    {
        Path = path;
        var dir = System.IO.Path.GetDirectoryName(System.IO.Path.GetFullPath(path));
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        _cs = new SqliteConnectionStringBuilder
        {
            DataSource = path,
            Mode = SqliteOpenMode.ReadWriteCreate,
            Cache = SqliteCacheMode.Default,
            Pooling = true,
            DefaultTimeout = 30
        }.ToString();
        using var c = Open();
        Exec(c, "PRAGMA journal_mode=WAL;");
        Migrations.Apply(this);
    }

    public SqliteConnection Open()
    {
        var c = new SqliteConnection(_cs);
        c.Open();
        using var cmd = c.CreateCommand();
        cmd.CommandText = "PRAGMA foreign_keys=ON; PRAGMA busy_timeout=30000; PRAGMA synchronous=NORMAL;";
        cmd.ExecuteNonQuery();
        return c;
    }

    public static int Exec(SqliteConnection c, string sql, object? args = null, SqliteTransaction? tx = null)
    {
        using var cmd = c.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = sql;
        Bind(cmd, args);
        return cmd.ExecuteNonQuery();
    }

    public int Exec(string sql, object? args = null)
    {
        using var c = Open();
        return Exec(c, sql, args);
    }

    public T? Scalar<T>(string sql, object? args = null)
    {
        using var c = Open();
        return Scalar<T>(c, sql, args);
    }

    public static T? Scalar<T>(SqliteConnection c, string sql, object? args = null, SqliteTransaction? tx = null)
    {
        using var cmd = c.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = sql;
        Bind(cmd, args);
        var v = cmd.ExecuteScalar();
        if (v is null || v is DBNull) return default;
        var t = Nullable.GetUnderlyingType(typeof(T)) ?? typeof(T);
        return (T)Convert.ChangeType(v, t);
    }

    public List<T> Query<T>(string sql, object? args, Func<SqliteDataReader, T> map)
    {
        using var c = Open();
        return Query(c, sql, args, map);
    }

    public static List<T> Query<T>(SqliteConnection c, string sql, object? args, Func<SqliteDataReader, T> map, SqliteTransaction? tx = null)
    {
        using var cmd = c.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = sql;
        Bind(cmd, args);
        using var r = cmd.ExecuteReader();
        var list = new List<T>();
        while (r.Read()) list.Add(map(r));
        return list;
    }

    /// <summary>Runs a write transaction. Writes are serialized in-process to avoid SQLITE_BUSY storms.</summary>
    public T Write<T>(Func<SqliteConnection, SqliteTransaction, T> work)
    {
        WriteGate.Wait();
        try
        {
            using var c = Open();
            using var tx = c.BeginTransaction();
            var result = work(c, tx);
            tx.Commit();
            return result;
        }
        finally { WriteGate.Release(); }
    }

    public void Write(Action<SqliteConnection, SqliteTransaction> work) => Write<object?>((c, t) => { work(c, t); return null; });

    internal static void Bind(SqliteCommand cmd, object? args)
    {
        if (args is null) return;
        if (args is IDictionary<string, object?> dict)
        {
            foreach (var kv in dict) cmd.Parameters.AddWithValue("$" + kv.Key, kv.Value ?? DBNull.Value);
            return;
        }
        foreach (var p in args.GetType().GetProperties())
        {
            var v = p.GetValue(args);
            if (v is Enum e) v = e.ToString();
            if (v is bool b) v = b ? 1 : 0;
            if (v is DateTimeOffset d) v = d.ToString("O");
            cmd.Parameters.AddWithValue("$" + p.Name, v ?? DBNull.Value);
        }
    }

    public static string NewId() => Guid.NewGuid().ToString();
    public static string Now() => DateTimeOffset.UtcNow.ToString("O");

    /// <summary>Online, consistent copy of the live database (SQLite backup API).</summary>
    public void BackupTo(string destination)
    {
        if (File.Exists(destination)) File.Delete(destination);
        using var src = Open();
        using var dst = new SqliteConnection($"Data Source={destination};Pooling=False");
        dst.Open();
        src.BackupDatabase(dst);
    }

    public string IntegrityCheck() => Scalar<string>("PRAGMA integrity_check;") ?? "unknown";

    public static string? Str(SqliteDataReader r, string col) { var i = r.GetOrdinal(col); return r.IsDBNull(i) ? null : r.GetString(i); }
    public static long Long(SqliteDataReader r, string col) { var i = r.GetOrdinal(col); return r.IsDBNull(i) ? 0 : r.GetInt64(i); }
    public static double Dbl(SqliteDataReader r, string col) { var i = r.GetOrdinal(col); return r.IsDBNull(i) ? 0 : r.GetDouble(i); }
}
