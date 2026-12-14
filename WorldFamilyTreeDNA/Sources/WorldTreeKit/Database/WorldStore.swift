import Foundation

public enum StoreError: Error, CustomStringConvertible, Equatable {
    case notFound(String)
    case circularAncestry(String)
    case selfRelationship
    case aiGeneratedEvidence
    case invalid(String)
    public var description: String {
        switch self {
        case .notFound(let s): return "Not found: \(s)"
        case .circularAncestry(let s): return "Rejected: circular ancestry — \(s)"
        case .selfRelationship: return "A person cannot be related to themselves."
        case .aiGeneratedEvidence: return "Rejected: an AI-generated statement cannot be used as supporting evidence."
        case .invalid(let s): return s
        }
    }
}

/// The local WorldTree database: people, relationships, evidence, DNA, FameLines, missions and J.A.R.V.I.S. memory.
public final class WorldStore: @unchecked Sendable {
    public let db: SQLiteDatabase
    public let clock: Clock

    public init(db: SQLiteDatabase, clock: Clock = .system) throws {
        self.db = db
        self.clock = clock
        try Schema.migrate(db)
    }

    public convenience init(path: String, clock: Clock = .system) throws {
        try self.init(db: try SQLiteDatabase(path: path), clock: clock)
    }

    public static func inMemory(clock: Clock = .system) throws -> WorldStore {
        try WorldStore(db: try SQLiteDatabase.inMemory(), clock: clock)
    }

    var nowString: String { ISO8601.string(clock.now()) }

    // MARK: Trees

    @discardableResult
    public func createTree(name: String, kind: TreeKind, isDemo: Bool = false) throws -> FamilyTree {
        let t = FamilyTree(name: name, kind: kind, createdAt: clock.now(), isDemo: isDemo)
        try db.run("INSERT INTO trees (id, name, kind, root_person_id, is_demo, created_at) VALUES (?,?,?,?,?,?)",
                   t.id, t.name, t.kind.rawValue, t.rootPersonId, isDemo, ISO8601.string(t.createdAt))
        return t
    }

    private func tree(from r: Row) -> FamilyTree {
        FamilyTree(id: r.text("id"), name: r.text("name"), kind: TreeKind(rawValue: r.text("kind")) ?? .personal,
                   rootPersonId: r.string("root_person_id"), createdAt: ISO8601.date(r.text("created_at")) ?? Date(), isDemo: r.bool("is_demo"))
    }

    public func trees() throws -> [FamilyTree] {
        try db.query("SELECT * FROM trees ORDER BY created_at").map(tree(from:))
    }

    public func tree(_ id: String) throws -> FamilyTree? {
        try db.query("SELECT * FROM trees WHERE id = ?", id).first.map(tree(from:))
    }

    public func renameTree(_ id: String, name: String) throws {
        try db.run("UPDATE trees SET name = ? WHERE id = ?", name, id)
    }

    public func setRoot(treeId: String, personId: String?) throws {
        try db.run("UPDATE trees SET root_person_id = ? WHERE id = ?", personId, treeId)
    }

    public func deleteTree(_ id: String) throws {
        try db.transaction {
            try db.run("UPDATE dna_matches SET tree_id = NULL, match_person_id = NULL WHERE tree_id = ?", id)
            try db.run("DELETE FROM trees WHERE id = ?", id)
        }
    }

    // MARK: People

    static func nameKey(_ given: String, _ surname: String) -> String {
        "\(surname) \(given)".normalizedForMatching
    }

    public func insert(_ p: Person) throws {
        try db.run("""
            INSERT INTO persons (id, tree_id, given_name, surname, birth_surname, sex, birth_date, birth_year, birth_sort, birth_place,
              death_date, death_year, death_place, living, notes, gedcom_xref, uid, external_ids, wikidata_id, layer, is_demo, extra_gedcom,
              name_key, soundex, created_at, updated_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, params: personParams(p, includeId: true))
    }

    private func personParams(_ p: Person, includeId: Bool) -> [SQLBindable] {
        var v: [SQLBindable] = []
        if includeId { v.append(p.id) }
        v += [p.treeId, p.givenName, p.surname, p.birthSurname, p.sex.rawValue, p.birthDate?.original, p.birthDate?.bestYear,
              p.birthDate?.sortKey, p.birthPlace, p.deathDate?.original, p.deathDate?.bestYear, p.deathPlace, p.living, p.notes,
              p.gedcomXref, p.uid, JSON.encode(p.externalIds), p.externalIds["wikidata"], p.layer.rawValue, p.isDemo,
              JSON.encode(p.extraGedcom), Self.nameKey(p.givenName, p.surname), Similarity.soundex(p.surname),
              ISO8601.string(p.createdAt), ISO8601.string(p.updatedAt)]
        return v
    }

    public func update(_ p: Person) throws {
        var q = p
        q.updatedAt = clock.now()
        var params = personParams(q, includeId: false)
        params.removeLast(2) // created_at / updated_at handled below
        params.append(ISO8601.string(q.updatedAt))
        params.append(q.id)
        let changed = try db.run("""
            UPDATE persons SET tree_id=?, given_name=?, surname=?, birth_surname=?, sex=?, birth_date=?, birth_year=?, birth_sort=?, birth_place=?,
              death_date=?, death_year=?, death_place=?, living=?, notes=?, gedcom_xref=?, uid=?, external_ids=?, wikidata_id=?, layer=?, is_demo=?,
              extra_gedcom=?, name_key=?, soundex=?, updated_at=? WHERE id=?
            """, params: params)
        if changed == 0 { throw StoreError.notFound("person \(p.id)") }
    }

    public func deletePerson(_ id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM citations WHERE subject_type = 'relationship' AND subject_id IN (SELECT id FROM relationships WHERE person_a = ? OR person_b = ?)", id, id)
            try db.run("DELETE FROM citations WHERE subject_type = 'person' AND subject_id = ?", id)
            try db.run("DELETE FROM persons WHERE id = ?", id)
        }
    }

    static func person(from r: Row) -> Person {
        Person(id: r.text("id"), treeId: r.text("tree_id"), givenName: r.text("given_name"), surname: r.text("surname"),
               birthSurname: r.string("birth_surname"), sex: Sex(rawValue: r.text("sex")) ?? .unknown,
               birthDate: GenealogyDate.parse(r.string("birth_date")), birthPlace: r.string("birth_place"),
               deathDate: GenealogyDate.parse(r.string("death_date")), deathPlace: r.string("death_place"),
               living: r.bool("living"), notes: r.string("notes"), gedcomXref: r.string("gedcom_xref"), uid: r.string("uid"),
               externalIds: JSON.decode([String: String].self, r.string("external_ids")) ?? [:],
               layer: HistoricityLayer(rawValue: r.text("layer")) ?? .documented, isDemo: r.bool("is_demo"),
               extraGedcom: JSON.decode([String].self, r.string("extra_gedcom")) ?? [],
               createdAt: ISO8601.date(r.text("created_at")) ?? Date(), updatedAt: ISO8601.date(r.text("updated_at")) ?? Date())
    }

    public func person(_ id: String) throws -> Person? {
        try db.query("SELECT * FROM persons WHERE id = ?", id).first.map(Self.person(from:))
    }

    public func persons(ids: [String]) throws -> [Person] {
        var out: [Person] = []
        for chunk in stride(from: 0, to: ids.count, by: 500) {
            let slice = Array(ids[chunk..<min(ids.count, chunk + 500)])
            let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
            out += try db.query("SELECT * FROM persons WHERE id IN (\(marks))", params: slice).map(Self.person(from:))
        }
        return out
    }

    public func persons(treeId: String, limit: Int = .max, offset: Int = 0) throws -> [Person] {
        try db.query("SELECT * FROM persons WHERE tree_id = ? ORDER BY surname, given_name LIMIT ? OFFSET ?", treeId, min(limit, Int(Int32.max)), offset)
            .map(Self.person(from:))
    }

    public func personCount(treeId: String? = nil) throws -> Int {
        if let treeId { return try db.count("SELECT COUNT(*) FROM persons WHERE tree_id = ?", treeId) }
        return try db.count("SELECT COUNT(*) FROM persons")
    }

    /// Name search across trees (prefix and Soundex). Paginated.
    public func searchPersons(_ text: String, treeIds: [String]? = nil, limit: Int = 50, offset: Int = 0) throws -> [Person] {
        let norm = text.normalizedForMatching
        guard !norm.isEmpty else { return [] }
        let tokens = norm.split(separator: " ").map(String.init)
        var clauses: [String] = []
        var params: [SQLBindable] = []
        for t in tokens {
            clauses.append("(name_key LIKE ? OR soundex = ?)")
            params.append("%\(t)%")
            params.append(Similarity.soundex(t))
        }
        var sql = "SELECT * FROM persons WHERE " + clauses.joined(separator: " AND ")
        if let treeIds, !treeIds.isEmpty {
            sql += " AND tree_id IN (\(Array(repeating: "?", count: treeIds.count).joined(separator: ",")))"
            params += treeIds as [SQLBindable]
        }
        sql += " ORDER BY (name_key LIKE ?) DESC, birth_year LIMIT ? OFFSET ?"
        params.append("%\(norm)%")
        params.append(limit)
        params.append(offset)
        return try db.query(sql, params: params).map(Self.person(from:))
    }

    public func person(wikidataId: String) throws -> Person? {
        try db.query("SELECT * FROM persons WHERE wikidata_id = ? LIMIT 1", wikidataId).first.map(Self.person(from:))
    }

    // MARK: Relationships

    static func relationship(from r: Row) -> Relationship {
        Relationship(id: r.text("id"), treeId: r.text("tree_id"), kind: RelationshipKind(rawValue: r.text("kind")) ?? .parentChild,
                     personA: r.text("person_a"), personB: r.text("person_b"),
                     parentType: ParentType(rawValue: r.text("parent_type")) ?? .unknown,
                     status: EvidenceStatus(rawValue: r.text("status")) ?? .unverified,
                     layer: HistoricityLayer(rawValue: r.text("layer")) ?? .documented, partnerType: r.string("partner_type"),
                     startDate: GenealogyDate.parse(r.string("start_date")), startPlace: r.string("start_place"),
                     endDate: GenealogyDate.parse(r.string("end_date")), notes: r.string("notes"), userConfirmed: r.bool("user_confirmed"),
                     createdAt: ISO8601.date(r.text("created_at")) ?? Date())
    }

    /// Inserts a relationship without graph checks (bulk import). Use `addParent` for interactive edits.
    public func insertRelationship(_ r: Relationship) throws {
        if r.personA == r.personB { throw StoreError.selfRelationship }
        try db.run("""
            INSERT OR IGNORE INTO relationships (id, tree_id, kind, person_a, person_b, parent_type, status, layer, partner_type,
              start_date, start_place, end_date, notes, user_confirmed, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, r.id, r.treeId, r.kind.rawValue, r.personA, r.personB, r.parentType.rawValue, r.status.rawValue, r.layer.rawValue,
                   r.partnerType, r.startDate?.original, r.startPlace, r.endDate?.original, r.notes, r.userConfirmed, ISO8601.string(r.createdAt))
    }

    /// True when `ancestorCandidate` is `person` or one of their ancestors (any parent type).
    public func isAncestor(_ ancestorCandidate: String, of person: String) throws -> Bool {
        if ancestorCandidate == person { return true }
        var seen: Set<String> = [person]
        var frontier = [person]
        while !frontier.isEmpty {
            var next: [String] = []
            for id in frontier {
                for r in try db.query("SELECT person_a FROM relationships WHERE kind = 'parent' AND person_b = ?", id) {
                    let p = r.text("person_a")
                    if p == ancestorCandidate { return true }
                    if seen.insert(p).inserted { next.append(p) }
                }
            }
            frontier = next
        }
        return false
    }

    /// Adds a parent→child relationship after rejecting circular ancestry.
    @discardableResult
    public func addParent(_ parentId: String, child childId: String, type: ParentType = .biological, status: EvidenceStatus = .unverified,
                          layer: HistoricityLayer = .documented, treeId: String? = nil) throws -> Relationship {
        if parentId == childId { throw StoreError.selfRelationship }
        guard let child = try person(childId) else { throw StoreError.notFound("child \(childId)") }
        guard try person(parentId) != nil else { throw StoreError.notFound("parent \(parentId)") }
        if try isAncestor(childId, of: parentId) {
            throw StoreError.circularAncestry("the proposed child is already an ancestor of the proposed parent")
        }
        let r = Relationship(treeId: treeId ?? child.treeId, kind: .parentChild, personA: parentId, personB: childId, parentType: type,
                             status: status, layer: layer, createdAt: clock.now())
        try insertRelationship(r)
        return try db.query("SELECT * FROM relationships WHERE kind='parent' AND person_a=? AND person_b=? AND parent_type=?", parentId, childId, type.rawValue)
            .first.map(Self.relationship(from:)) ?? r
    }

    @discardableResult
    public func addPartner(_ a: String, _ b: String, type: String = "married", start: GenealogyDate? = nil, place: String? = nil,
                           status: EvidenceStatus = .unverified) throws -> Relationship {
        guard let pa = try person(a) else { throw StoreError.notFound(a) }
        guard try person(b) != nil else { throw StoreError.notFound(b) }
        if let existing = try db.query("SELECT * FROM relationships WHERE kind='partner' AND ((person_a=? AND person_b=?) OR (person_a=? AND person_b=?))", a, b, b, a).first {
            return Self.relationship(from: existing)
        }
        let r = Relationship(treeId: pa.treeId, kind: .partner, personA: a, personB: b, status: status, partnerType: type, startDate: start,
                             startPlace: place, createdAt: clock.now())
        try insertRelationship(r)
        return r
    }

    public func updateRelationship(_ r: Relationship) throws {
        try db.run("""
            UPDATE relationships SET parent_type=?, status=?, layer=?, partner_type=?, start_date=?, start_place=?, end_date=?, notes=?, user_confirmed=?
            WHERE id=?
            """, r.parentType.rawValue, r.status.rawValue, r.layer.rawValue, r.partnerType, r.startDate?.original, r.startPlace,
                   r.endDate?.original, r.notes, r.userConfirmed, r.id)
    }

    public func deleteRelationship(_ id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM citations WHERE subject_type = 'relationship' AND subject_id = ?", id)
            try db.run("DELETE FROM relationships WHERE id = ?", id)
        }
    }

    public func relationship(_ id: String) throws -> Relationship? {
        try db.query("SELECT * FROM relationships WHERE id = ?", id).first.map(Self.relationship(from:))
    }

    public func relationships(of personId: String) throws -> [Relationship] {
        try db.query("SELECT * FROM relationships WHERE person_a = ? OR person_b = ?", personId, personId).map(Self.relationship(from:))
    }

    public func relationships(treeId: String) throws -> [Relationship] {
        try db.query("SELECT * FROM relationships WHERE tree_id = ?", treeId).map(Self.relationship(from:))
    }

    public func parentEdges(of childId: String) throws -> [Relationship] {
        try db.query("SELECT * FROM relationships WHERE kind='parent' AND person_b = ?", childId).map(Self.relationship(from:))
    }

    public func childEdges(of parentId: String) throws -> [Relationship] {
        try db.query("SELECT * FROM relationships WHERE kind='parent' AND person_a = ?", parentId).map(Self.relationship(from:))
    }

    public func partnerEdges(of personId: String) throws -> [Relationship] {
        try db.query("SELECT * FROM relationships WHERE kind='partner' AND (person_a = ? OR person_b = ?)", personId, personId).map(Self.relationship(from:))
    }

    public func relationshipCount() throws -> Int { try db.count("SELECT COUNT(*) FROM relationships") }

    // MARK: Events

    public func insert(_ e: LifeEvent) throws {
        try db.run("INSERT INTO events (id, person_id, type, date, year, place, detail) VALUES (?,?,?,?,?,?,?)",
                   e.id, e.personId, e.type, e.date?.original, e.date?.bestYear, e.place, e.detail)
    }

    public func events(of personId: String) throws -> [LifeEvent] {
        try db.query("SELECT * FROM events WHERE person_id = ? ORDER BY year", personId).map {
            LifeEvent(id: $0.text("id"), personId: $0.text("person_id"), type: $0.text("type"), date: GenealogyDate.parse($0.string("date")),
                      place: $0.string("place"), detail: $0.string("detail"))
        }
    }

    public func deleteEvent(_ id: String) throws { try db.run("DELETE FROM events WHERE id = ?", id) }

    // MARK: Settings

    public func setting(_ key: String) -> String? {
        (try? db.query("SELECT value FROM settings WHERE key = ?", key).first?.string("value")) ?? nil
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        if let value { try db.run("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, value) }
        else { try db.run("DELETE FROM settings WHERE key = ?", key) }
    }

    public func boolSetting(_ key: String, default def: Bool = false) -> Bool {
        setting(key).map { $0 == "1" || $0 == "true" } ?? def
    }

    // MARK: Statistics

    public struct Statistics: Sendable {
        public var trees = 0, persons = 0, relationships = 0, sources = 0, citations = 0, dnaKits = 0, dnaMatches = 0
        public var famousIndexed = 0, famousResearched = 0, missionsActive = 0, pendingCandidates = 0, openFlags = 0, mediaItems = 0
        public var oldestBirthYear: Int?
        public init() {}
    }

    public func statistics() throws -> Statistics {
        var s = Statistics()
        s.trees = try db.count("SELECT COUNT(*) FROM trees")
        s.persons = try db.count("SELECT COUNT(*) FROM persons")
        s.relationships = try db.count("SELECT COUNT(*) FROM relationships")
        s.sources = try db.count("SELECT COUNT(*) FROM sources")
        s.citations = try db.count("SELECT COUNT(*) FROM citations")
        s.dnaKits = try db.count("SELECT COUNT(*) FROM dna_kits")
        s.dnaMatches = try db.count("SELECT COUNT(*) FROM dna_matches")
        s.famousIndexed = try db.count("SELECT COUNT(*) FROM famous_people")
        s.famousResearched = try db.count("SELECT COUNT(*) FROM famous_people WHERE research_status <> 'indexed'")
        s.missionsActive = try db.count("SELECT COUNT(*) FROM missions WHERE state IN ('queued','running','paused')")
        s.pendingCandidates = try db.count("SELECT COUNT(*) FROM candidates WHERE state = 'pending'")
        s.openFlags = try db.count("SELECT COUNT(*) FROM evidence_flags WHERE resolved = 0")
        s.mediaItems = try db.count("SELECT COUNT(*) FROM media")
        s.oldestBirthYear = try db.scalar("SELECT MIN(birth_year) FROM persons p JOIN trees t ON t.id = p.tree_id WHERE t.kind IN ('personal','biological','adoptive','combined')").int
        return s
    }

    /// Complete data deletion (Settings → Delete all data). Files in the vault are removed by the app layer.
    public func deleteAllData() throws {
        try db.transaction {
            for t in ["mission_events", "missions", "fame_results", "fame_hypotheses", "famous_collection_members", "famous_collections",
                      "famous_people", "dna_segments", "dna_shared_matches", "dna_matches", "dna_kits", "candidates", "merge_log",
                      "identity_links", "media", "evidence_flags", "citations", "sources", "events", "relationships", "persons", "trees",
                      "research_results", "jarvis_memory", "notifications", "http_cache", "outbound_log", "settings"] {
                try db.run("DELETE FROM \(t)")
            }
        }
        try db.execute("VACUUM")
    }
}
