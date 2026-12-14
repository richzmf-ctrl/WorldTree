import Foundation

/// Duplicate Identity Detection: scores whether two person records describe the same individual,
/// proposes merges and performs reversible merges.
///
/// The score is a transparent points total (not a probability). Each component is listed in `reasons`
/// so the user can see exactly why two records were paired. Thresholds: ≥ 70 "possible duplicate",
/// ≥ 100 "strong match". Contradictions (sex, dates far apart, different external identifiers) subtract points.
public struct IdentityMatcher {
    public let store: WorldStore
    public init(store: WorldStore) { self.store = store }

    public static let possibleThreshold = 70
    public static let strongThreshold = 100

    public struct Score: Sendable, Equatable {
        public var points: Int
        public var reasons: [String]
        public var contradictions: [String]
        public var level: String { points >= IdentityMatcher.strongThreshold ? "strong match" : points >= IdentityMatcher.possibleThreshold ? "possible duplicate" : "unlikely" }
    }

    /// Normalised matching keys for one person, computed once per person when scanning many pairs.
    public struct Keys: Sendable {
        let surname: String, birthSurname: String, given: [String], placeTokens: Set<String>, surnameSoundex: String
        public init(_ p: Person) {
            surname = p.surname.normalizedForMatching
            birthSurname = (p.birthSurname ?? "").normalizedForMatching
            given = p.givenName.normalizedForMatching.split(separator: " ").map(String.init)
            placeTokens = Set((p.birthPlace ?? "").normalizedForMatching.split(separator: " ").map(String.init))
            surnameSoundex = Similarity.soundex(p.surname)
        }
    }

    /// Scores two people. `parentNamesA/B` are normalised parent names, used when available.
    public static func score(_ a: Person, _ b: Person, parentNamesA: [String] = [], parentNamesB: [String] = []) -> Score {
        score(a, b, Keys(a), Keys(b), parentNamesA: parentNamesA, parentNamesB: parentNamesB)
    }

    public static func score(_ a: Person, _ b: Person, _ ka: Keys, _ kb: Keys, parentNamesA: [String] = [], parentNamesB: [String] = []) -> Score {
        var pts = 0
        var why: [String] = []
        var contra: [String] = []

        // External identifiers settle identity either way.
        for (k, va) in a.externalIds {
            if let vb = b.externalIds[k] {
                if va == vb { pts += 100; why.append("same \(k) identifier \(va) (+100)") }
                else { pts -= 100; contra.append("different \(k) identifiers \(va) / \(vb) (−100)") }
            }
        }
        if let ua = a.uid, let ub = b.uid, ua == ub { pts += 100; why.append("same GEDCOM _UID (+100)") }

        let sa = ka.surname, sb = kb.surname
        let altA = ka.birthSurname, altB = kb.birthSurname
        if !sa.isEmpty && !sb.isEmpty {
            if sa == sb || (!altA.isEmpty && altA == sb) || (!altB.isEmpty && altB == sa) { pts += 30; why.append("same surname (+30)") }
            else if Similarity.jaroWinkler(sa, sb) >= 0.9 { pts += 20; why.append("similar surname spelling (+20)") }
            else if ka.surnameSoundex == kb.surnameSoundex { pts += 10; why.append("surnames sound alike (+10)") }
            else { pts -= 15; contra.append("different surnames (−15)") }
        }
        let ga = ka.given, gb = kb.given
        if let fa = ga.first, let fb = gb.first {
            if fa == fb { pts += 25; why.append("same first given name (+25)") }
            else if Similarity.jaroWinkler(fa, fb) >= 0.9 { pts += 15; why.append("similar given name (+15)") }
            else if fa.first == fb.first && (fa.count == 1 || fb.count == 1) { pts += 5; why.append("matching initial (+5)") }
            else { pts -= 20; contra.append("different given names (−20)") }
        }
        if a.sex != .unknown && b.sex != .unknown && a.sex != b.sex && a.sex != .other && b.sex != .other {
            pts -= 50; contra.append("different sex recorded (−50)")
        }
        func yearScore(_ x: GenealogyDate?, _ y: GenealogyDate?, label: String, exact: Int, close: Int, far: Int) {
            guard let xa = x?.bestYear, let ya = y?.bestYear else { return }
            let d = abs(xa - ya)
            if d == 0 {
                if let xm = x?.month, let ym = y?.month, xm != ym { pts += close; why.append("\(label) year matches, month differs (+\(close))") }
                else { pts += exact; why.append("same \(label) year (+\(exact))") }
            } else if d <= 2 { pts += close; why.append("\(label) years within 2 (+\(close))") }
            else if d <= 5 { why.append("\(label) years within 5 (+0)") }
            else if d <= 15 { pts -= far; contra.append("\(label) years differ by \(d) (−\(far))") }
            else { pts -= far * 2; contra.append("\(label) years differ by \(d) (−\(far * 2))") }
        }
        yearScore(a.birthDate, b.birthDate, label: "birth", exact: 20, close: 10, far: 30)
        yearScore(a.deathDate, b.deathDate, label: "death", exact: 10, close: 5, far: 20)
        if !ka.placeTokens.isEmpty && !kb.placeTokens.isEmpty {
            let ov = Double(ka.placeTokens.intersection(kb.placeTokens).count) / Double(ka.placeTokens.union(kb.placeTokens).count)
            if ov >= 0.5 { pts += 10; why.append("birthplaces overlap (+10)") }
            else if ov == 0 { pts -= 5; contra.append("different birthplaces (−5)") }
        }
        let common = Set(parentNamesA).intersection(parentNamesB).count
        if common > 0 { pts += 15 * common; why.append("\(common) parent name(s) match (+\(15 * common))") }
        return Score(points: pts, reasons: why, contradictions: contra)
    }

    func parentNames(_ id: String) throws -> [String] {
        try store.db.query("SELECT p.given_name, p.surname FROM relationships r JOIN persons p ON p.id = r.person_a WHERE r.kind='parent' AND r.person_b = ?", id)
            .map { "\($0.text("given_name")) \($0.text("surname"))".normalizedForMatching }
    }

    /// Candidate matches for a person among other records (blocking by Soundex + birth window), best first.
    public func candidates(for p: Person, inTrees treeIds: [String]? = nil, excludeTree: String? = nil, minimum: Int = possibleThreshold, limit: Int = 10) throws -> [(Person, Score)] {
        var sql = "SELECT * FROM persons WHERE id <> ? AND (soundex = ? OR (birth_surname IS NOT NULL AND soundex = ?))"
        var params: [SQLBindable] = [p.id, Similarity.soundex(p.surname), Similarity.soundex(p.birthSurname ?? p.surname)]
        if let y = p.birthDate?.bestYear { sql += " AND (birth_year IS NULL OR birth_year BETWEEN ? AND ?)"; params += [y - 15, y + 15] }
        if let treeIds, !treeIds.isEmpty { sql += " AND tree_id IN (\(Array(repeating: "?", count: treeIds.count).joined(separator: ",")))"; params += treeIds as [SQLBindable] }
        if let excludeTree { sql += " AND tree_id <> ?"; params.append(excludeTree) }
        sql += " LIMIT 500"
        let mine = try parentNames(p.id)
        var out: [(Person, Score)] = []
        for r in try store.db.query(sql, params: params) {
            let q = WorldStore.person(from: r)
            let s = Self.score(p, q, parentNamesA: mine, parentNamesB: try parentNames(q.id))
            if s.points >= minimum { out.append((q, s)) }
        }
        return Array(out.sorted { $0.1.points > $1.1.points }.prefix(limit))
    }

    /// Pairs of probable duplicates within each tree.
    public func duplicatePairs(treeIds: [String]? = nil, minimum: Int = possibleThreshold, limit: Int = 500) throws -> [(Person, Person, Score)] {
        var clause = ""
        var params: [SQLBindable] = []
        if let treeIds, !treeIds.isEmpty { clause = " WHERE tree_id IN (\(Array(repeating: "?", count: treeIds.count).joined(separator: ",")))"; params = treeIds }
        var blocks: [String: [Person]] = [:]
        try store.db.forEach("SELECT * FROM persons" + clause, params: params) { r in
            let p = WorldStore.person(from: r)
            let first = p.givenName.normalizedForMatching.split(separator: " ").first.map(String.init) ?? ""
            blocks["\(p.treeId)|\(Similarity.soundex(p.surname))|\(first.prefix(1))", default: []].append(p)
        }
        var out: [(Person, Person, Score)] = []
        // Parent names for everyone in scope, in one query.
        var parentCache: [String: [String]] = [:]
        let relClause = clause.isEmpty ? "" : " AND r.tree_id IN (\(Array(repeating: "?", count: params.count).joined(separator: ",")))"
        try store.db.forEach("SELECT r.person_b, p.given_name, p.surname FROM relationships r JOIN persons p ON p.id = r.person_a WHERE r.kind = 'parent'" + relClause,
                             params: params) { r in
            parentCache[r.text("person_b"), default: []].append("\(r.text("given_name")) \(r.text("surname"))".normalizedForMatching)
        }
        func pn(_ id: String) throws -> [String] { parentCache[id] ?? [] }
        var keyCache: [String: Keys] = [:]
        func keys(_ p: Person) -> Keys {
            if let k = keyCache[p.id] { return k }
            let k = Keys(p); keyCache[p.id] = k; return k
        }
        for (_, group) in blocks where group.count > 1 {
            let g = group.sorted { ($0.birthDate?.bestYear ?? Int.min) < ($1.birthDate?.bestYear ?? Int.min) }
            for i in 0..<g.count {
                // Sorted by birth year: compare within a sliding window to stay near-linear on large trees.
                for j in (i + 1)..<min(g.count, i + 40) {
                    if let ya = g[i].birthDate?.bestYear, let yb = g[j].birthDate?.bestYear, yb - ya > 15 { break }
                    let s = Self.score(g[i], g[j], keys(g[i]), keys(g[j]), parentNamesA: try pn(g[i].id), parentNamesB: try pn(g[j].id))
                    if s.points >= minimum { out.append((g[i], g[j], s)) }
                    if out.count >= limit { return out }
                }
            }
        }
        return out.sorted { $0.2.points > $1.2.points }
    }

    func duplicateFlags(treeIds: [String]?) throws -> [EvidenceFlag] {
        try duplicatePairs(treeIds: treeIds, minimum: Self.strongThreshold, limit: 200).map { a, b, s in
            EvidenceFlag(code: "duplicate-identity", severity: .warning, subjectType: .person, subjectId: a.id,
                         message: "\(a.displayName) and \(b.displayName) may be the same person (\(s.points) points: \(s.reasons.joined(separator: ", "))).",
                         relatedIds: [a.id, b.id])
        }
    }

    /// Stores merge proposals for user review.
    @discardableResult
    public func proposeMerges(treeIds: [String]? = nil) throws -> Int {
        var n = 0
        for (a, b, s) in try duplicatePairs(treeIds: treeIds) {
            let key = "merge:\(min(a.id, b.id)):\(max(a.id, b.id))"
            if try store.candidateExists(kind: .merge, subjectId: a.id, key: key) { continue }
            try store.addCandidate(ResearchCandidate(kind: .merge, subjectId: a.id, title: key,
                rationale: "\(a.displayName) (\(a.lifespan)) and \(b.displayName) (\(b.lifespan)): \(s.points) points — " +
                    (s.reasons + s.contradictions).joined(separator: "; "),
                payload: ["keep": a.id, "remove": b.id, "points": String(s.points), "contradictions": s.contradictions.joined(separator: "; ")]))
            n += 1
        }
        return n
    }

    // MARK: Reversible merge

    struct MergeSnapshot: Codable {
        var keepBefore: Person
        var removed: Person
        var repointed: [Repoint]
        var removedDuplicates: [DuplicateRel]
        var personCitations: [String]
        var events: [String]
        var media: [String]
        var famous: [String]
        struct Repoint: Codable { var id: String; var personA: String; var personB: String }
        struct DuplicateRel: Codable { var relationship: Relationship; var survivorId: String; var citationIds: [String] }
    }

    /// Merges `removeId` into `keepId`. Empty fields of the kept record are filled from the removed one; every
    /// relationship, citation, event and media item is moved; the operation is logged and can be undone.
    @discardableResult
    public func merge(keep keepId: String, remove removeId: String) throws -> String {
        guard keepId != removeId else { throw StoreError.invalid("Cannot merge a person with themselves.") }
        guard var keep = try store.person(keepId) else { throw StoreError.notFound(keepId) }
        guard let removed = try store.person(removeId) else { throw StoreError.notFound(removeId) }
        // Merging must not create circular ancestry.
        if try store.isAncestor(keepId, of: removeId) || store.isAncestor(removeId, of: keepId) {
            throw StoreError.circularAncestry("one record is an ancestor of the other, so they cannot be the same person")
        }
        let db = store.db
        let logId = WTID.make()
        try db.transaction {
            var snap = MergeSnapshot(keepBefore: keep, removed: removed, repointed: [], removedDuplicates: [], personCitations: [], events: [], media: [], famous: [])
            for rel in try store.relationships(of: removeId) {
                let a = rel.personA == removeId ? keepId : rel.personA
                let b = rel.personB == removeId ? keepId : rel.personB
                if a == b {
                    // Relationship between the two merged records (cannot exist for parents; partners are dropped).
                    let cids = try db.query("SELECT id FROM citations WHERE subject_type='relationship' AND subject_id=?", rel.id).map { $0.text("id") }
                    snap.removedDuplicates.append(.init(relationship: rel, survivorId: "", citationIds: cids))
                    try db.run("DELETE FROM citations WHERE subject_type='relationship' AND subject_id=?", rel.id)
                    try db.run("DELETE FROM relationships WHERE id = ?", rel.id)
                    continue
                }
                let dup = try db.query("SELECT id FROM relationships WHERE kind=? AND person_a=? AND person_b=? AND parent_type=? AND id <> ?",
                                       rel.kind.rawValue, a, b, rel.parentType.rawValue, rel.id).first?.string("id")
                if let survivor = dup {
                    let cids = try db.query("SELECT id FROM citations WHERE subject_type='relationship' AND subject_id=?", rel.id).map { $0.text("id") }
                    try db.run("UPDATE citations SET subject_id = ? WHERE subject_type='relationship' AND subject_id = ?", survivor, rel.id)
                    try db.run("DELETE FROM relationships WHERE id = ?", rel.id)
                    snap.removedDuplicates.append(.init(relationship: rel, survivorId: survivor, citationIds: cids))
                } else {
                    try db.run("UPDATE relationships SET person_a = ?, person_b = ? WHERE id = ?", a, b, rel.id)
                    snap.repointed.append(.init(id: rel.id, personA: rel.personA, personB: rel.personB))
                }
            }
            snap.personCitations = try db.query("SELECT id FROM citations WHERE subject_type='person' AND subject_id=?", removeId).map { $0.text("id") }
            try db.run("UPDATE citations SET subject_id = ? WHERE subject_type='person' AND subject_id = ?", keepId, removeId)
            snap.events = try db.query("SELECT id FROM events WHERE person_id = ?", removeId).map { $0.text("id") }
            try db.run("UPDATE events SET person_id = ? WHERE person_id = ?", keepId, removeId)
            snap.media = try db.query("SELECT id FROM media WHERE person_id = ?", removeId).map { $0.text("id") }
            try db.run("UPDATE media SET person_id = ? WHERE person_id = ?", keepId, removeId)
            snap.famous = try db.query("SELECT id FROM famous_people WHERE person_id = ?", removeId).map { $0.text("id") }
            try db.run("UPDATE famous_people SET person_id = ? WHERE person_id = ?", keepId, removeId)

            if keep.birthDate == nil { keep.birthDate = removed.birthDate }
            if keep.birthPlace == nil { keep.birthPlace = removed.birthPlace }
            if keep.deathDate == nil { keep.deathDate = removed.deathDate }
            if keep.deathPlace == nil { keep.deathPlace = removed.deathPlace }
            if keep.sex == .unknown { keep.sex = removed.sex }
            if keep.birthSurname == nil { keep.birthSurname = removed.birthSurname }
            for (k, v) in removed.externalIds where keep.externalIds[k] == nil { keep.externalIds[k] = v }
            if let n = removed.notes, !n.isEmpty { keep.notes = [keep.notes, n].compactMap { $0 }.joined(separator: "\n\n") }
            keep.extraGedcom += removed.extraGedcom
            try store.update(keep)
            try db.run("DELETE FROM identity_links WHERE person_a = ? OR person_b = ?", removeId, removeId)
            try db.run("DELETE FROM persons WHERE id = ?", removeId)
            try db.run("INSERT INTO merge_log (id, kept_id, removed_id, snapshot, created_at) VALUES (?,?,?,?,?)",
                       logId, keepId, removeId, JSON.encode(snap), store.nowString)
        }
        return logId
    }

    /// Reverses a merge exactly.
    public func undoMerge(_ logId: String) throws {
        let db = store.db
        guard let row = try db.query("SELECT * FROM merge_log WHERE id = ? AND undone = 0", logId).first,
              let snap = JSON.decode(MergeSnapshot.self, row.string("snapshot")) else { throw StoreError.notFound("merge \(logId)") }
        let removeId = snap.removed.id
        try db.transaction {
            try store.insert(snap.removed)
            try store.update(snap.keepBefore)
            for r in snap.repointed { try db.run("UPDATE relationships SET person_a = ?, person_b = ? WHERE id = ?", r.personA, r.personB, r.id) }
            for d in snap.removedDuplicates {
                try store.insertRelationship(d.relationship)
                for c in d.citationIds { try db.run("UPDATE citations SET subject_id = ? WHERE id = ?", d.relationship.id, c) }
            }
            for c in snap.personCitations { try db.run("UPDATE citations SET subject_id = ? WHERE id = ?", removeId, c) }
            for e in snap.events { try db.run("UPDATE events SET person_id = ? WHERE id = ?", removeId, e) }
            for m in snap.media { try db.run("UPDATE media SET person_id = ? WHERE id = ?", removeId, m) }
            for f in snap.famous { try db.run("UPDATE famous_people SET person_id = ? WHERE id = ?", removeId, f) }
            try db.run("UPDATE merge_log SET undone = 1 WHERE id = ?", logId)
        }
    }

    public func mergeHistory() throws -> [(id: String, kept: String, removed: String, at: String, undone: Bool)] {
        try store.db.query("SELECT * FROM merge_log ORDER BY created_at DESC").map {
            let s = JSON.decode(MergeSnapshot.self, $0.string("snapshot"))
            return ($0.text("id"), s?.keepBefore.displayName ?? $0.text("kept_id"), s?.removed.displayName ?? $0.text("removed_id"), $0.text("created_at"), $0.bool("undone"))
        }
    }
}
