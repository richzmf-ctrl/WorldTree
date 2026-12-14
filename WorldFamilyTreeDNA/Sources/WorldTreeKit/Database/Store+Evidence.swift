import Foundation

extension WorldStore {
    // MARK: Sources

    static func source(from r: Row) -> Source {
        Source(id: r.text("id"), title: r.text("title"), author: r.string("author"), publisher: r.string("publisher"), url: r.string("url"),
               recordId: r.string("record_id"), publicationDate: r.string("publication_date"), repository: r.string("repository"),
               reliability: SourceReliability(rawValue: r.text("reliability")) ?? .unknown, license: r.string("license"),
               origin: r.text("origin"), retrievedAt: r.string("retrieved_at").flatMap(ISO8601.date), gedcomXref: r.string("gedcom_xref"),
               createdAt: ISO8601.date(r.text("created_at")) ?? Date())
    }

    /// Adds a source, or returns the existing one with the same origin and record identifier.
    @discardableResult
    public func addSource(_ s: Source) throws -> Source {
        if let rid = s.recordId, let existing = try db.query("SELECT * FROM sources WHERE origin = ? AND record_id = ? LIMIT 1", s.origin, rid).first {
            return Self.source(from: existing)
        }
        try db.run("""
            INSERT INTO sources (id, title, author, publisher, url, record_id, publication_date, repository, reliability, license, origin,
              retrieved_at, gedcom_xref, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, s.id, s.title, s.author, s.publisher, s.url, s.recordId, s.publicationDate, s.repository, s.reliability.rawValue, s.license,
                   s.origin, s.retrievedAt.map(ISO8601.string), s.gedcomXref, ISO8601.string(s.createdAt))
        return s
    }

    public func source(_ id: String) throws -> Source? {
        try db.query("SELECT * FROM sources WHERE id = ?", id).first.map(Self.source(from:))
    }

    public func sources(limit: Int = 200, offset: Int = 0) throws -> [Source] {
        try db.query("SELECT * FROM sources ORDER BY created_at DESC LIMIT ? OFFSET ?", limit, offset).map(Self.source(from:))
    }

    // MARK: Citations

    static func citation(from r: Row) -> Citation {
        Citation(id: r.text("id"), sourceId: r.text("source_id"), subjectType: SubjectType(rawValue: r.text("subject_type")) ?? .person,
                 subjectId: r.text("subject_id"), page: r.string("page"), excerpt: r.string("excerpt"), supports: r.bool("supports"),
                 note: r.string("note"), createdAt: ISO8601.date(r.text("created_at")) ?? Date())
    }

    /// Attaches a source to a claim. EvidenceLock rule: AI-generated statements can never support a claim.
    @discardableResult
    public func cite(_ c: Citation, recomputeStatus: Bool = true) throws -> Citation {
        guard let src = try source(c.sourceId) else { throw StoreError.notFound("source \(c.sourceId)") }
        if !src.reliability.canSupport && c.supports { throw StoreError.aiGeneratedEvidence }
        try db.run("""
            INSERT INTO citations (id, source_id, subject_type, subject_id, page, excerpt, supports, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)
            """, c.id, c.sourceId, c.subjectType.rawValue, c.subjectId, c.page, c.excerpt, c.supports, c.note, ISO8601.string(c.createdAt))
        if recomputeStatus && c.subjectType == .relationship { try recomputeRelationshipStatus(c.subjectId) }
        return c
    }

    public func citations(subjectType: SubjectType, subjectId: String) throws -> [Citation] {
        try db.query("SELECT * FROM citations WHERE subject_type = ? AND subject_id = ?", subjectType.rawValue, subjectId).map(Self.citation(from:))
    }

    public func deleteCitation(_ id: String) throws {
        let c = try db.query("SELECT * FROM citations WHERE id = ?", id).first.map(Self.citation(from:))
        try db.run("DELETE FROM citations WHERE id = ?", id)
        if let c, c.subjectType == .relationship { try recomputeRelationshipStatus(c.subjectId) }
    }

    /// The evidence that a relationship rests on, with sources resolved.
    public func evidence(forRelationship id: String) throws -> [(Citation, Source)] {
        try citations(subjectType: .relationship, subjectId: id).compactMap { c in try source(c.sourceId).map { (c, $0) } }
    }

    /// Recomputes a relationship's status from its citations (see `EvidenceLock.status`). User-set `disproven`
    /// and `insufficient` are kept; everything else follows the evidence.
    @discardableResult
    public func recomputeRelationshipStatus(_ id: String) throws -> EvidenceStatus? {
        guard let rel = try relationship(id) else { return nil }
        if rel.status == .disproven || rel.status == .insufficient { return rel.status }
        let ev = try evidence(forRelationship: id)
        let status = EvidenceLock.status(evidence: ev.map { (supports: $0.0.supports, reliability: $0.1.reliability, sourceId: $0.1.id) },
                                         userConfirmed: rel.userConfirmed)
        if status != rel.status { try db.run("UPDATE relationships SET status = ? WHERE id = ?", status.rawValue, id) }
        return status
    }

    // MARK: Evidence flags

    public func replaceFlags(_ flags: [EvidenceFlag], scope: Set<String>? = nil) throws {
        try db.transaction {
            if let scope {
                for id in scope { try db.run("DELETE FROM evidence_flags WHERE subject_id = ? AND resolved = 0", id) }
            } else {
                try db.run("DELETE FROM evidence_flags WHERE resolved = 0")
            }
            for f in flags {
                try db.run("INSERT INTO evidence_flags (id, code, severity, subject_type, subject_id, message, related_ids, created_at) VALUES (?,?,?,?,?,?,?,?)",
                           f.id, f.code, f.severity.rawValue, f.subjectType.rawValue, f.subjectId, f.message, JSON.encode(f.relatedIds), nowString)
            }
        }
    }

    public func openFlags(limit: Int = 500) throws -> [EvidenceFlag] {
        try db.query("""
            SELECT * FROM evidence_flags WHERE resolved = 0
            ORDER BY CASE severity WHEN 'impossible' THEN 0 WHEN 'error' THEN 1 WHEN 'warning' THEN 2 ELSE 3 END, created_at LIMIT ?
            """, limit).map {
            EvidenceFlag(id: $0.text("id"), code: $0.text("code"), severity: EvidenceFlag.Severity(rawValue: $0.text("severity")) ?? .info,
                         subjectType: SubjectType(rawValue: $0.text("subject_type")) ?? .person, subjectId: $0.text("subject_id"),
                         message: $0.text("message"), relatedIds: JSON.decode([String].self, $0.string("related_ids")) ?? [])
        }
    }

    public func resolveFlag(_ id: String) throws { try db.run("UPDATE evidence_flags SET resolved = 1 WHERE id = ?", id) }

    // MARK: Media (Family Vault)

    public func insert(_ m: MediaItem) throws {
        try db.run("""
            INSERT INTO media (id, person_id, kind, title, stored_file, original_name, sha256, ocr_text, provenance, created_at) VALUES (?,?,?,?,?,?,?,?,?,?)
            """, m.id, m.personId, m.kind, m.title, m.storedFile, m.originalName, m.sha256, m.ocrText, m.provenance, ISO8601.string(m.createdAt))
    }

    public func updateMedia(_ m: MediaItem) throws {
        try db.run("UPDATE media SET person_id=?, kind=?, title=?, ocr_text=?, provenance=? WHERE id=?", m.personId, m.kind, m.title, m.ocrText, m.provenance, m.id)
    }

    public func media(personId: String? = nil) throws -> [MediaItem] {
        let rows = personId == nil ? try db.query("SELECT * FROM media ORDER BY created_at DESC")
                                   : try db.query("SELECT * FROM media WHERE person_id = ? ORDER BY created_at DESC", personId!)
        return rows.map {
            MediaItem(id: $0.text("id"), personId: $0.string("person_id"), kind: $0.text("kind"), title: $0.text("title"), storedFile: $0.string("stored_file"),
                      originalName: $0.string("original_name"), sha256: $0.string("sha256"), ocrText: $0.string("ocr_text"),
                      provenance: $0.string("provenance"), createdAt: ISO8601.date($0.text("created_at")) ?? Date())
        }
    }

    public func deleteMedia(_ id: String) throws { try db.run("DELETE FROM media WHERE id = ?", id) }

    // MARK: Identity links

    static func identityLink(from r: Row) -> IdentityLink {
        IdentityLink(id: r.text("id"), personA: r.text("person_a"), personB: r.text("person_b"), score: r.int("score") ?? 0,
                     state: IdentityLink.State(rawValue: r.text("state")) ?? .proposed, rationale: r.text("rationale"),
                     createdAt: ISO8601.date(r.text("created_at")) ?? Date())
    }

    @discardableResult
    public func proposeIdentityLink(_ a: String, _ b: String, score: Int, rationale: String, state: IdentityLink.State = .proposed) throws -> IdentityLink {
        let (x, y) = a < b ? (a, b) : (b, a)
        if let existing = try db.query("SELECT * FROM identity_links WHERE person_a = ? AND person_b = ?", x, y).first {
            return Self.identityLink(from: existing)
        }
        let l = IdentityLink(personA: x, personB: y, score: score, state: state, rationale: rationale, createdAt: clock.now())
        try db.run("INSERT INTO identity_links (id, person_a, person_b, score, state, rationale, created_at) VALUES (?,?,?,?,?,?,?)",
                   l.id, l.personA, l.personB, l.score, l.state.rawValue, l.rationale, ISO8601.string(l.createdAt))
        return l
    }

    public func setIdentityLink(_ id: String, state: IdentityLink.State) throws {
        try db.run("UPDATE identity_links SET state = ? WHERE id = ?", state.rawValue, id)
    }

    public func identityLinks(state: IdentityLink.State? = nil) throws -> [IdentityLink] {
        if let state { return try db.query("SELECT * FROM identity_links WHERE state = ? ORDER BY score DESC", state.rawValue).map(Self.identityLink(from:)) }
        return try db.query("SELECT * FROM identity_links ORDER BY score DESC").map(Self.identityLink(from:))
    }

    // MARK: Research candidates (Ancestor Recovery workspace, merge proposals, record leads)

    static func candidate(from r: Row) -> ResearchCandidate {
        ResearchCandidate(id: r.text("id"), kind: ResearchCandidate.Kind(rawValue: r.text("kind")) ?? .recordLead,
                          state: ResearchCandidate.State(rawValue: r.text("state")) ?? .pending, subjectId: r.string("subject_id"),
                          title: r.text("title"), rationale: r.text("rationale"),
                          payload: JSON.decode([String: String].self, r.string("payload")) ?? [:], sourceId: r.string("source_id"),
                          createdAt: ISO8601.date(r.text("created_at")) ?? Date())
    }

    @discardableResult
    public func addCandidate(_ c: ResearchCandidate) throws -> ResearchCandidate {
        try db.run("INSERT INTO candidates (id, kind, state, subject_id, title, rationale, payload, source_id, created_at) VALUES (?,?,?,?,?,?,?,?,?)",
                   c.id, c.kind.rawValue, c.state.rawValue, c.subjectId, c.title, c.rationale, JSON.encode(c.payload), c.sourceId, ISO8601.string(c.createdAt))
        return c
    }

    public func candidates(state: ResearchCandidate.State? = .pending, kind: ResearchCandidate.Kind? = nil, limit: Int = 200) throws -> [ResearchCandidate] {
        var sql = "SELECT * FROM candidates WHERE 1=1"
        var p: [SQLBindable] = []
        if let state { sql += " AND state = ?"; p.append(state.rawValue) }
        if let kind { sql += " AND kind = ?"; p.append(kind.rawValue) }
        sql += " ORDER BY created_at DESC LIMIT ?"
        p.append(limit)
        return try db.query(sql, params: p).map(Self.candidate(from:))
    }

    public func setCandidate(_ id: String, state: ResearchCandidate.State) throws {
        try db.run("UPDATE candidates SET state = ? WHERE id = ?", state.rawValue, id)
    }

    public func candidateExists(kind: ResearchCandidate.Kind, subjectId: String?, key: String) throws -> Bool {
        try db.count("SELECT COUNT(*) FROM candidates WHERE kind = ? AND IFNULL(subject_id,'') = ? AND title = ?", kind.rawValue, subjectId ?? "", key) > 0
    }
}
