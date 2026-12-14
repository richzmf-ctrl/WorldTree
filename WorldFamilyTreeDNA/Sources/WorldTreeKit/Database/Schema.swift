import Foundation

/// The WorldTree database schema. Migrations are append-only; `PRAGMA user_version` records the applied version.
enum Schema {
    static let migrations: [String] = [
        // v1 — V0.1.0
        """
        CREATE TABLE trees (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, root_person_id TEXT,
            is_demo INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);

        CREATE TABLE persons (
            id TEXT PRIMARY KEY, tree_id TEXT NOT NULL REFERENCES trees(id) ON DELETE CASCADE,
            given_name TEXT NOT NULL DEFAULT '', surname TEXT NOT NULL DEFAULT '', birth_surname TEXT,
            sex TEXT NOT NULL DEFAULT 'U',
            birth_date TEXT, birth_year INTEGER, birth_sort INTEGER, birth_place TEXT,
            death_date TEXT, death_year INTEGER, death_place TEXT,
            living INTEGER NOT NULL DEFAULT 0, notes TEXT, gedcom_xref TEXT, uid TEXT,
            external_ids TEXT NOT NULL DEFAULT '{}', wikidata_id TEXT, layer TEXT NOT NULL DEFAULT 'documented',
            is_demo INTEGER NOT NULL DEFAULT 0, extra_gedcom TEXT NOT NULL DEFAULT '[]',
            name_key TEXT NOT NULL DEFAULT '', soundex TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
        CREATE INDEX idx_persons_tree ON persons(tree_id);
        CREATE INDEX idx_persons_name ON persons(name_key);
        CREATE INDEX idx_persons_soundex ON persons(soundex, birth_year);
        CREATE INDEX idx_persons_birth ON persons(birth_year);
        CREATE INDEX idx_persons_wikidata ON persons(wikidata_id);

        CREATE TABLE relationships (
            id TEXT PRIMARY KEY, tree_id TEXT NOT NULL REFERENCES trees(id) ON DELETE CASCADE, kind TEXT NOT NULL,
            person_a TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE,
            person_b TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE,
            parent_type TEXT NOT NULL DEFAULT 'biological', status TEXT NOT NULL DEFAULT 'unverified',
            layer TEXT NOT NULL DEFAULT 'documented', partner_type TEXT,
            start_date TEXT, start_place TEXT, end_date TEXT, notes TEXT,
            user_confirmed INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);
        CREATE INDEX idx_rel_a ON relationships(person_a, kind);
        CREATE INDEX idx_rel_b ON relationships(person_b, kind);
        CREATE INDEX idx_rel_tree ON relationships(tree_id);
        CREATE UNIQUE INDEX idx_rel_unique ON relationships(kind, person_a, person_b, parent_type);

        CREATE TABLE events (
            id TEXT PRIMARY KEY, person_id TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE,
            type TEXT NOT NULL, date TEXT, year INTEGER, place TEXT, detail TEXT);
        CREATE INDEX idx_events_person ON events(person_id);

        CREATE TABLE sources (
            id TEXT PRIMARY KEY, title TEXT NOT NULL, author TEXT, publisher TEXT, url TEXT, record_id TEXT,
            publication_date TEXT, repository TEXT, reliability TEXT NOT NULL, license TEXT, origin TEXT NOT NULL,
            retrieved_at TEXT, gedcom_xref TEXT, created_at TEXT NOT NULL);
        CREATE INDEX idx_sources_record ON sources(origin, record_id);

        CREATE TABLE citations (
            id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
            subject_type TEXT NOT NULL, subject_id TEXT NOT NULL, page TEXT, excerpt TEXT,
            supports INTEGER NOT NULL DEFAULT 1, note TEXT, created_at TEXT NOT NULL);
        CREATE INDEX idx_citations_subject ON citations(subject_type, subject_id);

        CREATE TABLE evidence_flags (
            id TEXT PRIMARY KEY, code TEXT NOT NULL, severity TEXT NOT NULL, subject_type TEXT NOT NULL,
            subject_id TEXT NOT NULL, message TEXT NOT NULL, related_ids TEXT NOT NULL DEFAULT '[]',
            resolved INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);
        CREATE INDEX idx_flags_subject ON evidence_flags(subject_type, subject_id);

        CREATE TABLE media (
            id TEXT PRIMARY KEY, person_id TEXT REFERENCES persons(id) ON DELETE SET NULL, kind TEXT NOT NULL,
            title TEXT NOT NULL, stored_file TEXT, original_name TEXT, sha256 TEXT, ocr_text TEXT, provenance TEXT,
            created_at TEXT NOT NULL);

        CREATE TABLE identity_links (
            id TEXT PRIMARY KEY, person_a TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE,
            person_b TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE, score INTEGER NOT NULL,
            state TEXT NOT NULL, rationale TEXT NOT NULL, created_at TEXT NOT NULL);
        CREATE UNIQUE INDEX idx_identity_pair ON identity_links(person_a, person_b);

        CREATE TABLE merge_log (
            id TEXT PRIMARY KEY, kept_id TEXT NOT NULL, removed_id TEXT NOT NULL, snapshot TEXT NOT NULL,
            undone INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);

        CREATE TABLE candidates (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, state TEXT NOT NULL, subject_id TEXT, title TEXT NOT NULL,
            rationale TEXT NOT NULL, payload TEXT NOT NULL DEFAULT '{}', source_id TEXT, created_at TEXT NOT NULL);
        CREATE INDEX idx_candidates_state ON candidates(state, kind);

        CREATE TABLE dna_kits (
            id TEXT PRIMARY KEY, label TEXT NOT NULL, person_id TEXT, vendor TEXT NOT NULL, build TEXT NOT NULL,
            snp_count INTEGER NOT NULL, nocall_count INTEGER NOT NULL, chromosome_counts TEXT NOT NULL,
            sha256 TEXT NOT NULL, stored_file TEXT, consent INTEGER NOT NULL, is_demo INTEGER NOT NULL DEFAULT 0,
            imported_at TEXT NOT NULL);

        CREATE TABLE dna_matches (
            id TEXT PRIMARY KEY, kit_id TEXT REFERENCES dna_kits(id) ON DELETE SET NULL, name TEXT NOT NULL,
            shared_cm REAL NOT NULL, segment_count INTEGER, longest_cm REAL, side TEXT NOT NULL DEFAULT 'unknown',
            side_confirmed INTEGER NOT NULL DEFAULT 0, origin TEXT NOT NULL, vendor TEXT, notes TEXT,
            tree_id TEXT REFERENCES trees(id) ON DELETE SET NULL, match_person_id TEXT,
            is_demo INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);
        CREATE INDEX idx_matches_cm ON dna_matches(shared_cm DESC);

        CREATE TABLE dna_shared_matches (
            match_a TEXT NOT NULL REFERENCES dna_matches(id) ON DELETE CASCADE,
            match_b TEXT NOT NULL REFERENCES dna_matches(id) ON DELETE CASCADE,
            shared_cm REAL, PRIMARY KEY (match_a, match_b));

        CREATE TABLE dna_segments (
            id TEXT PRIMARY KEY, match_id TEXT NOT NULL REFERENCES dna_matches(id) ON DELETE CASCADE,
            chromosome TEXT NOT NULL, start_pos INTEGER NOT NULL, end_pos INTEGER NOT NULL, cm REAL NOT NULL, snps INTEGER);
        CREATE INDEX idx_segments_match ON dna_segments(match_id);

        CREATE TABLE famous_people (
            id TEXT PRIMARY KEY, person_id TEXT NOT NULL REFERENCES persons(id) ON DELETE CASCADE, name TEXT NOT NULL,
            wikidata_id TEXT, birth TEXT, death TEXT, era TEXT, nationality TEXT, profession TEXT,
            categories TEXT NOT NULL DEFAULT '[]', description TEXT, research_status TEXT NOT NULL DEFAULT 'indexed',
            ancestors_found INTEGER NOT NULL DEFAULT 0, last_researched TEXT, portrait_url TEXT, portrait_license TEXT,
            layer TEXT NOT NULL DEFAULT 'documented', is_demo INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);
        CREATE UNIQUE INDEX idx_famous_wikidata ON famous_people(wikidata_id) WHERE wikidata_id IS NOT NULL;
        CREATE INDEX idx_famous_person ON famous_people(person_id);

        CREATE TABLE famous_collections (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, engine TEXT NOT NULL, kind TEXT NOT NULL,
            query TEXT NOT NULL DEFAULT '{}', builtin INTEGER NOT NULL DEFAULT 0, last_indexed TEXT, created_at TEXT NOT NULL);
        CREATE TABLE famous_collection_members (
            collection_id TEXT NOT NULL REFERENCES famous_collections(id) ON DELETE CASCADE,
            famous_id TEXT NOT NULL REFERENCES famous_people(id) ON DELETE CASCADE,
            PRIMARY KEY (collection_id, famous_id));

        CREATE TABLE fame_results (
            famous_id TEXT NOT NULL REFERENCES famous_people(id) ON DELETE CASCADE, root_person_id TEXT NOT NULL,
            status TEXT NOT NULL, verdict TEXT NOT NULL, label TEXT NOT NULL, common_ancestors TEXT NOT NULL DEFAULT '[]',
            generations_root INTEGER, generations_famous INTEGER, paths TEXT NOT NULL DEFAULT '[]',
            missing_evidence TEXT NOT NULL DEFAULT '[]', computed_at TEXT NOT NULL,
            PRIMARY KEY (famous_id, root_person_id));

        CREATE TABLE fame_hypotheses (
            id TEXT PRIMARY KEY, famous_id TEXT NOT NULL REFERENCES famous_people(id) ON DELETE CASCADE,
            claim TEXT NOT NULL, claimed_ancestor_id TEXT, status TEXT NOT NULL, evaluation TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL, evaluated_at TEXT);

        CREATE TABLE missions (
            id TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL, department TEXT NOT NULL,
            priority INTEGER NOT NULL DEFAULT 1, state TEXT NOT NULL, params TEXT NOT NULL DEFAULT '{}',
            cursor TEXT NOT NULL DEFAULT '{}', progress REAL NOT NULL DEFAULT 0, steps INTEGER NOT NULL DEFAULT 0,
            searches INTEGER NOT NULL DEFAULT 0, discoveries INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
            network_bytes INTEGER NOT NULL DEFAULT 0, cpu_ms INTEGER NOT NULL DEFAULT 0, last_error TEXT,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL, completed_at TEXT);
        CREATE INDEX idx_missions_state ON missions(state, priority DESC);

        CREATE TABLE mission_events (
            id TEXT PRIMARY KEY, mission_id TEXT NOT NULL REFERENCES missions(id) ON DELETE CASCADE,
            at TEXT NOT NULL, kind TEXT NOT NULL, department TEXT, message TEXT NOT NULL,
            ref_type TEXT, ref_id TEXT, data TEXT NOT NULL DEFAULT '{}');
        CREATE INDEX idx_mission_events ON mission_events(mission_id, at);

        CREATE TABLE research_results (
            id TEXT PRIMARY KEY, mission_id TEXT, provider TEXT NOT NULL, query TEXT NOT NULL, title TEXT NOT NULL,
            url TEXT, record_id TEXT, snippet TEXT, date TEXT, retrieved_at TEXT NOT NULL,
            saved_source_id TEXT, subject_person_id TEXT);
        CREATE INDEX idx_research_results ON research_results(provider, record_id);

        CREATE TABLE jarvis_memory (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, subject TEXT NOT NULL, content TEXT NOT NULL,
            ref_type TEXT, ref_id TEXT, created_at TEXT NOT NULL);
        CREATE INDEX idx_memory_kind ON jarvis_memory(kind, created_at);

        CREATE TABLE notifications (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
            ref_type TEXT, ref_id TEXT, created_at TEXT NOT NULL, delivered INTEGER NOT NULL DEFAULT 0, read INTEGER NOT NULL DEFAULT 0);

        CREATE TABLE http_cache (
            url TEXT PRIMARY KEY, status INTEGER NOT NULL, body BLOB NOT NULL, fetched_at TEXT NOT NULL);

        CREATE TABLE outbound_log (
            id TEXT PRIMARY KEY, at TEXT NOT NULL, host TEXT NOT NULL, purpose TEXT NOT NULL, detail TEXT NOT NULL,
            bytes INTEGER NOT NULL DEFAULT 0, status INTEGER);

        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """,
    ]

    static func migrate(_ db: SQLiteDatabase) throws {
        let current = db.userVersion
        guard current < migrations.count else { return }
        for v in current..<migrations.count {
            try db.transaction {
                try db.execute(migrations[v])
                try db.setUserVersion(v + 1)
            }
        }
    }
}
