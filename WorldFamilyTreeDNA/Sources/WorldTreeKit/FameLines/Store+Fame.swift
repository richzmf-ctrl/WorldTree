import Foundation

extension WorldStore {
    static func famous(from r: Row) -> FamousPerson {
        FamousPerson(id: r.text("id"), personId: r.text("person_id"), name: r.text("name"), wikidataId: r.string("wikidata_id"), birth: r.string("birth"),
                     death: r.string("death"), era: r.string("era"), nationality: r.string("nationality"), profession: r.string("profession"),
                     categories: JSON.decode([String].self, r.string("categories")) ?? [], description: r.string("description"),
                     researchStatus: r.text("research_status"), ancestorsFound: r.int("ancestors_found") ?? 0,
                     lastResearched: r.string("last_researched").flatMap(ISO8601.date), portraitURL: r.string("portrait_url"),
                     portraitLicense: r.string("portrait_license"), layer: HistoricityLayer(rawValue: r.text("layer")) ?? .documented, isDemo: r.bool("is_demo"))
    }

    /// Inserts or updates (by Wikidata id when present).
    @discardableResult
    public func upsert(_ f: FamousPerson) throws -> FamousPerson {
        var f = f
        if let q = f.wikidataId, let existing = try db.query("SELECT * FROM famous_people WHERE wikidata_id = ?", q).first.map(Self.famous(from:)) {
            f.id = existing.id
            f.categories = Array(Set(existing.categories + f.categories)).sorted()
            f.researchStatus = existing.researchStatus
            f.ancestorsFound = existing.ancestorsFound
            f.lastResearched = existing.lastResearched
        }
        try db.run("""
            INSERT INTO famous_people (id, person_id, name, wikidata_id, birth, death, era, nationality, profession, categories, description, research_status,
              ancestors_found, last_researched, portrait_url, portrait_license, layer, is_demo, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET person_id=excluded.person_id, name=excluded.name, birth=excluded.birth, death=excluded.death, era=excluded.era,
              nationality=excluded.nationality, profession=excluded.profession, categories=excluded.categories, description=excluded.description,
              research_status=excluded.research_status, ancestors_found=excluded.ancestors_found, last_researched=excluded.last_researched,
              portrait_url=excluded.portrait_url, portrait_license=excluded.portrait_license, layer=excluded.layer
            """, f.id, f.personId, f.name, f.wikidataId, f.birth, f.death, f.era, f.nationality, f.profession, JSON.encode(f.categories), f.description,
                   f.researchStatus, f.ancestorsFound, f.lastResearched.map(ISO8601.string), f.portraitURL, f.portraitLicense, f.layer.rawValue, f.isDemo, nowString)
        return f
    }

    public func famous(_ id: String) throws -> FamousPerson? {
        try db.query("SELECT * FROM famous_people WHERE id = ?", id).first.map(Self.famous(from:))
    }

    public func famous(personId: String) throws -> FamousPerson? {
        try db.query("SELECT * FROM famous_people WHERE person_id = ?", personId).first.map(Self.famous(from:))
    }

    public func famousPeople(engine: FameEngine? = nil, search: String? = nil, limit: Int = 200, offset: Int = 0) throws -> [FamousPerson] {
        var sql = "SELECT * FROM famous_people WHERE 1=1"
        var p: [SQLBindable] = []
        if let engine { sql += " AND categories LIKE ?"; p.append("%\"\(engine.rawValue)\"%") }
        if let s = search?.nilIfEmpty { sql += " AND (name LIKE ? OR profession LIKE ? OR description LIKE ?)"; p += ["%\(s)%", "%\(s)%", "%\(s)%"] }
        sql += " ORDER BY name LIMIT ? OFFSET ?"
        p += [limit, offset]
        return try db.query(sql, params: p).map(Self.famous(from:))
    }

    public func updateFamousResearch(_ id: String, status: String, ancestorsFound: Int) throws {
        try db.run("UPDATE famous_people SET research_status = ?, ancestors_found = ?, last_researched = ? WHERE id = ?", status, ancestorsFound, nowString, id)
    }

    // MARK: Collections

    static func collection(from r: Row, count: Int) -> FameCollection {
        FameCollection(id: r.text("id"), name: r.text("name"), engine: FameEngine(rawValue: r.text("engine")) ?? .general,
                       kind: FameCollection.Kind(rawValue: r.text("kind")) ?? .manual, query: JSON.decode([String: String].self, r.string("query")) ?? [:],
                       builtin: r.bool("builtin"), lastIndexed: r.string("last_indexed").flatMap(ISO8601.date), memberCount: count)
    }

    @discardableResult
    public func addCollection(_ c: FameCollection) throws -> FameCollection {
        try db.run("INSERT INTO famous_collections (id, name, engine, kind, query, builtin, last_indexed, created_at) VALUES (?,?,?,?,?,?,?,?)",
                   c.id, c.name, c.engine.rawValue, c.kind.rawValue, JSON.encode(c.query), c.builtin, c.lastIndexed.map(ISO8601.string), nowString)
        return c
    }

    public func updateCollection(_ c: FameCollection) throws {
        try db.run("UPDATE famous_collections SET name=?, query=?, last_indexed=? WHERE id=?", c.name, JSON.encode(c.query), c.lastIndexed.map(ISO8601.string), c.id)
    }

    public func collections(engine: FameEngine? = nil) throws -> [FameCollection] {
        let rows = engine == nil ? try db.query("SELECT * FROM famous_collections ORDER BY builtin DESC, name")
                                 : try db.query("SELECT * FROM famous_collections WHERE engine = ? ORDER BY builtin DESC, name", engine!.rawValue)
        return try rows.map { r in
            Self.collection(from: r, count: try db.count("SELECT COUNT(*) FROM famous_collection_members WHERE collection_id = ?", r.text("id")))
        }
    }

    public func collection(_ id: String) throws -> FameCollection? {
        try db.query("SELECT * FROM famous_collections WHERE id = ?", id).first.map {
            Self.collection(from: $0, count: try db.count("SELECT COUNT(*) FROM famous_collection_members WHERE collection_id = ?", id))
        }
    }

    public func addMember(collection: String, famous: String) throws {
        try db.run("INSERT OR IGNORE INTO famous_collection_members (collection_id, famous_id) VALUES (?,?)", collection, famous)
    }

    public func members(of collection: String) throws -> [FamousPerson] {
        try db.query("SELECT f.* FROM famous_people f JOIN famous_collection_members m ON m.famous_id = f.id WHERE m.collection_id = ? ORDER BY f.name", collection)
            .map(Self.famous(from:))
    }

    public func deleteCollection(_ id: String) throws { try db.run("DELETE FROM famous_collections WHERE id = ? AND builtin = 0", id) }

    // MARK: Results and hypotheses

    public func save(_ r: FameResult) throws {
        try db.run("""
            INSERT OR REPLACE INTO fame_results (famous_id, root_person_id, status, verdict, label, common_ancestors, generations_root, generations_famous,
              paths, missing_evidence, computed_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """, r.famousId, r.rootPersonId, r.status.rawValue, r.verdict.rawValue, r.label, JSON.encode(r.commonAncestorIds), r.generationsRoot,
                   r.generationsFamous, JSON.encode(r.paths), JSON.encode(r.missingEvidence), ISO8601.string(r.computedAt))
    }

    static func fameResult(from r: Row) -> FameResult {
        FameResult(famousId: r.text("famous_id"), rootPersonId: r.text("root_person_id"), verdict: FameVerdict(rawValue: r.text("verdict")) ?? .none,
                   status: EvidenceStatus(rawValue: r.text("status")) ?? .unverified, label: r.text("label"),
                   commonAncestorIds: JSON.decode([String].self, r.string("common_ancestors")) ?? [], generationsRoot: r.int("generations_root"),
                   generationsFamous: r.int("generations_famous"), paths: JSON.decode([KinshipPath].self, r.string("paths")) ?? [],
                   missingEvidence: JSON.decode([String].self, r.string("missing_evidence")) ?? [], computedAt: ISO8601.date(r.text("computed_at")) ?? Date())
    }

    public func fameResult(famousId: String, root: String) throws -> FameResult? {
        try db.query("SELECT * FROM fame_results WHERE famous_id = ? AND root_person_id = ?", famousId, root).first.map(Self.fameResult(from:))
    }

    /// Discoveries for the FameLines dashboard (connections first, nearest first).
    public func fameResults(root: String, verdicts: [FameVerdict] = [.related, .potential, .nonHistorical, .adoptive, .marriage], engine: FameEngine? = nil,
                            limit: Int = 500) throws -> [(FameResult, FamousPerson)] {
        var sql = """
            SELECT r.*, f.id AS f_id FROM fame_results r JOIN famous_people f ON f.id = r.famous_id
            WHERE r.root_person_id = ? AND r.verdict IN (\(Array(repeating: "?", count: verdicts.count).joined(separator: ",")))
            """
        var p: [SQLBindable] = [root]
        p += verdicts.map(\.rawValue) as [SQLBindable]
        if let engine { sql += " AND f.categories LIKE ?"; p.append("%\"\(engine.rawValue)\"%") }
        sql += " ORDER BY CASE r.verdict WHEN 'related' THEN 0 WHEN 'potential' THEN 1 WHEN 'adoptive' THEN 2 WHEN 'marriage' THEN 3 ELSE 4 END, (IFNULL(r.generations_root,99) + IFNULL(r.generations_famous,99)) LIMIT ?"
        p.append(limit)
        return try db.query(sql, params: p).compactMap { r in
            guard let f = try famous(r.text("f_id")) else { return nil }
            return (Self.fameResult(from: r), f)
        }
    }

    @discardableResult
    public func addHypothesis(famousId: String, claim: String, claimedAncestorId: String?) throws -> FameHypothesis {
        let h = FameHypothesis(id: WTID.make(), famousId: famousId, claim: claim, claimedAncestorId: claimedAncestorId, status: .unverified,
                               evaluation: "Not yet evaluated.", createdAt: clock.now(), evaluatedAt: nil)
        try db.run("INSERT INTO fame_hypotheses (id, famous_id, claim, claimed_ancestor_id, status, evaluation, created_at) VALUES (?,?,?,?,?,?,?)",
                   h.id, h.famousId, h.claim, h.claimedAncestorId, h.status.rawValue, h.evaluation, ISO8601.string(h.createdAt))
        return h
    }

    public func updateHypothesis(_ id: String, status: EvidenceStatus, evaluation: String) throws {
        try db.run("UPDATE fame_hypotheses SET status = ?, evaluation = ?, evaluated_at = ? WHERE id = ?", status.rawValue, evaluation, nowString, id)
    }

    public func hypotheses(famousId: String? = nil) throws -> [FameHypothesis] {
        let rows = famousId == nil ? try db.query("SELECT * FROM fame_hypotheses ORDER BY created_at DESC")
                                   : try db.query("SELECT * FROM fame_hypotheses WHERE famous_id = ? ORDER BY created_at DESC", famousId!)
        return rows.map {
            FameHypothesis(id: $0.text("id"), famousId: $0.text("famous_id"), claim: $0.text("claim"), claimedAncestorId: $0.string("claimed_ancestor_id"),
                           status: EvidenceStatus(rawValue: $0.text("status")) ?? .unverified, evaluation: $0.text("evaluation"),
                           createdAt: ISO8601.date($0.text("created_at")) ?? Date(), evaluatedAt: $0.string("evaluated_at").flatMap(ISO8601.date))
        }
    }

    public func fameCoverage(root: String?) throws -> FameCoverage {
        var rows: [FameCoverage.Row] = []
        for e in FameEngine.allCases {
            let like = "%\"\(e.rawValue)\"%"
            let indexed = try db.count("SELECT COUNT(*) FROM famous_people WHERE categories LIKE ?", like)
            let researched = try db.count("SELECT COUNT(*) FROM famous_people WHERE categories LIKE ? AND research_status <> 'indexed'", like)
            var compared = 0, connections = 0
            if let root {
                compared = try db.count("SELECT COUNT(*) FROM fame_results r JOIN famous_people f ON f.id = r.famous_id WHERE r.root_person_id = ? AND f.categories LIKE ?", root, like)
                connections = try db.count("SELECT COUNT(*) FROM fame_results r JOIN famous_people f ON f.id = r.famous_id WHERE r.root_person_id = ? AND f.categories LIKE ? AND r.verdict IN ('related','potential')", root, like)
            }
            rows.append(.init(engine: e, indexed: indexed, ancestryResearched: researched, compared: compared, connections: connections))
        }
        let total = try db.count("SELECT COUNT(*) FROM famous_people")
        let cols = try db.count("SELECT COUNT(*) FROM famous_collections")
        let statement = "\(total) notable \(total == 1 ? "person is" : "people are") indexed on this device. This is a small fraction of all notable people; " +
            "coverage grows only as you index collections and research their ancestry. A missing connection may simply mean the index or the documented trees do not reach it yet."
        return FameCoverage(rows: rows, totalIndexed: total, collections: cols, statement: statement)
    }

    // MARK: Notifications (only for real discoveries)

    @discardableResult
    public func addNotification(kind: String, title: String, body: String, refType: String?, refId: String?) throws -> Bool {
        if let refId, try db.count("SELECT COUNT(*) FROM notifications WHERE kind = ? AND ref_id = ?", kind, refId) > 0 { return false }
        try db.run("INSERT INTO notifications (id, kind, title, body, ref_type, ref_id, created_at) VALUES (?,?,?,?,?,?,?)",
                   WTID.make(), kind, title, body, refType, refId, nowString)
        return true
    }

    public func undeliveredNotifications() throws -> [(id: String, kind: String, title: String, body: String, refType: String?, refId: String?)] {
        try db.query("SELECT * FROM notifications WHERE delivered = 0 ORDER BY created_at").map {
            ($0.text("id"), $0.text("kind"), $0.text("title"), $0.text("body"), $0.string("ref_type"), $0.string("ref_id"))
        }
    }

    public func notifications(limit: Int = 100) throws -> [(id: String, kind: String, title: String, body: String, refType: String?, refId: String?, at: String, read: Bool)] {
        try db.query("SELECT * FROM notifications ORDER BY created_at DESC LIMIT ?", limit).map {
            ($0.text("id"), $0.text("kind"), $0.text("title"), $0.text("body"), $0.string("ref_type"), $0.string("ref_id"), $0.text("created_at"), $0.bool("read"))
        }
    }

    public func markNotificationDelivered(_ id: String) throws { try db.run("UPDATE notifications SET delivered = 1 WHERE id = ?", id) }
    public func markNotificationRead(_ id: String) throws { try db.run("UPDATE notifications SET read = 1 WHERE id = ?", id) }
}
