namespace WorldTree.Core.Data;

/// <summary>
/// Forward-only, versioned schema migrations. Each migration runs in its own transaction and is
/// recorded in schema_migrations, so upgrading an existing database is safe and idempotent.
/// The relational layout (persons + indexed relationship edge table) is deliberately portable to
/// PostgreSQL / a graph database once a local SQLite file reaches practical limits.
/// </summary>
public static class Migrations
{
    public static readonly (int Version, string Name, string Sql)[] All =
    [
        (1, "core-graph", """
        CREATE TABLE persons (
            id TEXT PRIMARY KEY,
            given_name TEXT, surname TEXT, display_name TEXT NOT NULL,
            sex TEXT NOT NULL DEFAULT 'U',
            birth_date TEXT, birth_place TEXT, death_date TEXT, death_place TEXT,
            birth_year INTEGER, death_year INTEGER,
            is_living INTEGER NOT NULL DEFAULT 0,
            is_minor INTEGER NOT NULL DEFAULT 0,
            category TEXT NOT NULL DEFAULT 'private',      -- private | public_figure | historical | participant | fictional
            layer TEXT NOT NULL DEFAULT 'documented',       -- documented | disputed | traditional | legendary | mythological | fictional
            visibility TEXT NOT NULL DEFAULT 'private',     -- private | family | participants | public
            occupation TEXT, summary TEXT, notes TEXT, photo_path TEXT,
            is_test_fixture INTEGER NOT NULL DEFAULT 0,
            merged_into TEXT,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL
        );
        CREATE INDEX ix_persons_surname ON persons(surname);
        CREATE INDEX ix_persons_merged ON persons(merged_into);
        CREATE TABLE person_names (person_id TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE, name TEXT NOT NULL, kind TEXT NOT NULL DEFAULT 'alternate');
        CREATE INDEX ix_person_names ON person_names(person_id);
        CREATE TABLE external_ids (person_id TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE, system TEXT NOT NULL, value TEXT NOT NULL, verified INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(system, value, person_id));
        CREATE INDEX ix_external_ids_person ON external_ids(person_id);

        CREATE TABLE sources (
            id TEXT PRIMARY KEY, title TEXT NOT NULL, url TEXT, kind TEXT NOT NULL,   -- original_record | secondary | tertiary | user_tree | media | database
            citation TEXT, origin_key TEXT,  -- identifies the underlying original; copies of the same record share it
            access_policy TEXT, retrieved_at TEXT NOT NULL, raw TEXT
        );
        CREATE TABLE relationships (
            id TEXT PRIMARY KEY,
            from_id TEXT NOT NULL REFERENCES persons(id),
            to_id TEXT NOT NULL REFERENCES persons(id),
            type TEXT NOT NULL,           -- biological_parent | adoptive_parent | step_parent | spouse | former_spouse | godparent | sibling | confirmed_friend | mutual_follow | ...
            category TEXT NOT NULL,       -- biological | legal | social | professional | historical | shared
            status TEXT NOT NULL,         -- proposed | unverified | verified | disputed | rejected
            layer TEXT NOT NULL DEFAULT 'documented',
            confidence REAL NOT NULL DEFAULT 0.5,
            detail TEXT, start_date TEXT, end_date TEXT,
            source_id TEXT REFERENCES sources(id),
            created_by TEXT NOT NULL DEFAULT 'user',
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL
        );
        CREATE INDEX ix_rel_from ON relationships(from_id, type);
        CREATE INDEX ix_rel_to ON relationships(to_id, type);
        CREATE INDEX ix_rel_status ON relationships(status);
        CREATE TABLE relationship_sources (relationship_id TEXT NOT NULL REFERENCES relationships(id) ON DELETE CASCADE, source_id TEXT NOT NULL REFERENCES sources(id), PRIMARY KEY(relationship_id, source_id));

        CREATE TABLE entities (id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, year INTEGER, external_key TEXT, layer TEXT NOT NULL DEFAULT 'documented', created_at TEXT NOT NULL);
        CREATE UNIQUE INDEX ux_entities_key ON entities(external_key) WHERE external_key IS NOT NULL;
        CREATE TABLE participations (id TEXT PRIMARY KEY, person_id TEXT NOT NULL REFERENCES persons(id), entity_id TEXT NOT NULL REFERENCES entities(id), role TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'unverified', source_id TEXT REFERENCES sources(id), created_at TEXT NOT NULL, UNIQUE(person_id, entity_id, role));
        CREATE INDEX ix_part_entity ON participations(entity_id);

        CREATE TABLE evidence (
            id TEXT PRIMARY KEY, source_id TEXT REFERENCES sources(id), person_id TEXT, relationship_id TEXT,
            claim TEXT NOT NULL, quote TEXT, timestamp_ref TEXT, extracted_by TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'candidate', created_at TEXT NOT NULL
        );
        CREATE INDEX ix_evidence_rel ON evidence(relationship_id);
        CREATE INDEX ix_evidence_person ON evidence(person_id);

        CREATE VIRTUAL TABLE persons_fts USING fts5(person_id UNINDEXED, names, places, occupation, tokenize='unicode61 remove_diacritics 2');
        """),
        (2, "import-identity-merge", """
        CREATE TABLE import_batches (id TEXT PRIMARY KEY, kind TEXT NOT NULL, file_name TEXT, version TEXT, stats TEXT, created_at TEXT NOT NULL);
        CREATE TABLE import_records (batch_id TEXT NOT NULL REFERENCES import_batches(id) ON DELETE CASCADE, xref TEXT NOT NULL, record_type TEXT NOT NULL, raw TEXT NOT NULL, person_id TEXT, PRIMARY KEY(batch_id, xref));
        CREATE TABLE identity_candidates (
            id TEXT PRIMARY KEY, a_id TEXT NOT NULL, b_id TEXT NOT NULL, score REAL NOT NULL, classification TEXT NOT NULL,
            reasons TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'open', created_at TEXT NOT NULL, decided_at TEXT, UNIQUE(a_id, b_id)
        );
        CREATE TABLE merge_history (id TEXT PRIMARY KEY, survivor_id TEXT NOT NULL, merged_id TEXT NOT NULL, snapshot TEXT NOT NULL, merged_at TEXT NOT NULL, reversed_at TEXT, actor TEXT NOT NULL);
        """),
        (3, "research", """
        CREATE TABLE research_runs (
            id TEXT PRIMARY KEY, title TEXT NOT NULL, mode TEXT NOT NULL, root_subject TEXT NOT NULL,
            max_depth INTEGER NOT NULL, max_people INTEGER NOT NULL, allowed_sources TEXT NOT NULL,
            daily_task_budget INTEGER NOT NULL, time_limit_minutes INTEGER NOT NULL,
            status TEXT NOT NULL, people_added INTEGER NOT NULL DEFAULT 0, relationships_added INTEGER NOT NULL DEFAULT 0,
            tasks_done INTEGER NOT NULL DEFAULT 0, stop_reason TEXT, requested_by TEXT NOT NULL DEFAULT 'desktop',
            started_at TEXT NOT NULL, finished_at TEXT
        );
        CREATE TABLE research_tasks (
            id TEXT PRIMARY KEY, run_id TEXT NOT NULL REFERENCES research_runs(id) ON DELETE CASCADE,
            kind TEXT NOT NULL, subject TEXT NOT NULL, depth INTEGER NOT NULL, priority INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, next_attempt_at TEXT, checkpoint TEXT,
            result TEXT, error TEXT, lease_owner TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
            UNIQUE(run_id, kind, subject)
        );
        CREATE INDEX ix_tasks_status ON research_tasks(status, priority DESC, created_at);
        CREATE TABLE source_failures (id INTEGER PRIMARY KEY AUTOINCREMENT, adapter TEXT NOT NULL, subject TEXT, error TEXT NOT NULL, at TEXT NOT NULL);
        CREATE TABLE activity_events (id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT NOT NULL, department TEXT NOT NULL, kind TEXT NOT NULL, message TEXT NOT NULL, ref TEXT);
        CREATE TABLE audit_events (id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT NOT NULL, actor TEXT NOT NULL, action TEXT NOT NULL, target TEXT, detail TEXT);
        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """),
        (4, "media-social-consent", """
        CREATE TABLE media_assets (
            id TEXT PRIMARY KEY, title TEXT NOT NULL, path TEXT, url TEXT, kind TEXT NOT NULL, sha256 TEXT,
            permission TEXT NOT NULL, status TEXT NOT NULL, progress REAL NOT NULL DEFAULT 0, ocr_text TEXT, transcript TEXT,
            analysis TEXT, error TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
        );
        CREATE TABLE connected_accounts (id TEXT PRIMARY KEY, platform TEXT NOT NULL, handle TEXT, status TEXT NOT NULL, capabilities TEXT NOT NULL, token_ref TEXT, connected_at TEXT, imported_at TEXT);
        CREATE TABLE social_contacts (
            id TEXT PRIMARY KEY, account_id TEXT NOT NULL REFERENCES connected_accounts(id) ON DELETE CASCADE, handle TEXT NOT NULL,
            display_name TEXT, follows_me INTEGER NOT NULL DEFAULT 0, i_follow INTEGER NOT NULL DEFAULT 0,
            person_id TEXT, group_label TEXT NOT NULL DEFAULT 'unsorted', created_at TEXT NOT NULL, UNIQUE(account_id, handle)
        );
        CREATE TABLE consent_records (id TEXT PRIMARY KEY, person_id TEXT NOT NULL, scope TEXT NOT NULL, granted_by TEXT NOT NULL, granted_at TEXT NOT NULL, revoked_at TEXT, note TEXT);
        CREATE INDEX ix_consent_person ON consent_records(person_id);
        """),
        (5, "jarvis-skills-devices", """
        CREATE TABLE skills (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, version TEXT NOT NULL, description TEXT NOT NULL,
            permissions TEXT NOT NULL, dependencies TEXT NOT NULL, entry_code TEXT NOT NULL, tests TEXT NOT NULL,
            test_results TEXT, security_status TEXT NOT NULL, compatibility TEXT NOT NULL, install_status TEXT NOT NULL,
            origin TEXT NOT NULL, created_at TEXT NOT NULL, installed_at TEXT, error_count INTEGER NOT NULL DEFAULT 0,
            UNIQUE(name, version)
        );
        CREATE TABLE jarvis_memory (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, key TEXT, content TEXT NOT NULL, created_at TEXT NOT NULL);
        CREATE INDEX ix_memory_kind ON jarvis_memory(kind, key);
        CREATE TABLE device_sessions (id TEXT PRIMARY KEY, device_name TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE, access_level TEXT NOT NULL, created_at TEXT NOT NULL, last_seen TEXT, revoked_at TEXT);
        CREATE TABLE pairing_codes (code_hash TEXT PRIMARY KEY, access_level TEXT NOT NULL, expires_at TEXT NOT NULL, used INTEGER NOT NULL DEFAULT 0, attempts INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE dev_log (id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT NOT NULL, kind TEXT NOT NULL, title TEXT NOT NULL, detail TEXT);
        """),
    ];

    public static int CurrentVersion(Database db)
    {
        using var c = db.Open();
        Database.Exec(c, "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at TEXT NOT NULL);");
        return (int)(Database.Scalar<long?>(c, "SELECT MAX(version) FROM schema_migrations") ?? 0);
    }

    public static void Apply(Database db)
    {
        var current = CurrentVersion(db);
        foreach (var (version, name, sql) in All.Where(m => m.Version > current).OrderBy(m => m.Version))
        {
            using var c = db.Open();
            using var tx = c.BeginTransaction();
            Database.Exec(c, sql, null, tx);
            Database.Exec(c, "INSERT INTO schema_migrations(version,name,applied_at) VALUES($v,$n,$t)", new { v = version, n = name, t = Database.Now() }, tx);
            tx.Commit();
        }
    }
}
