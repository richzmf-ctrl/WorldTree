import Foundation

/// Minimal RFC 4180 CSV reader (quotes, escaped quotes, commas/tabs/semicolons).
public enum CSV {
    public static func parse(_ text: String) -> [[String]] {
        let firstLine = text.prefix { $0 != "\n" }
        let delim: Character = firstLine.filter({ $0 == "\t" }).count > firstLine.filter({ $0 == "," }).count ? "\t"
            : firstLine.filter({ $0 == ";" }).count > firstLine.filter({ $0 == "," }).count ? ";" : ","
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var it = text.trimmingBOM.makeIterator()
        var pending: Character? = nil
        while let c = pending ?? it.next() {
            pending = nil
            if inQuotes {
                if c == "\"" {
                    if let n = it.next() { if n == "\"" { field.append("\"") } else { inQuotes = false; pending = n } }
                    else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" { inQuotes = true }
            else if c == delim { row.append(field); field = "" }
            else if c == "\n" || c == "\r\n" { row.append(field); field = ""; if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }; row = [] }
            else if c == "\r" { continue }
            else { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    /// Finds the index of the first header containing any of the given names (case-insensitive).
    static func column(_ header: [String], _ names: [String]) -> Int? {
        let h = header.map { $0.lowercased().trimmed }
        for n in names { if let i = h.firstIndex(of: n) { return i } }
        for n in names { if let i = h.firstIndex(where: { $0.contains(n) }) { return i } }
        return nil
    }
}

public struct MatchImportReport: Sendable {
    public var imported = 0
    public var skipped = 0
    public var segments = 0
    public var sharedPairs = 0
    public var problems: [String] = []
    public var description: String {
        var parts: [String] = []
        if imported > 0 { parts.append("\(imported) match(es) imported") }
        if segments > 0 { parts.append("\(segments) segment(s)") }
        if sharedPairs > 0 { parts.append("\(sharedPairs) shared-match pair(s)") }
        if skipped > 0 { parts.append("\(skipped) row(s) skipped") }
        let head = parts.isEmpty ? "Nothing imported" : parts.joined(separator: ", ")
        return problems.isEmpty ? head + "." : head + ". " + problems.prefix(3).joined(separator: " ")
    }
}

public enum MatchImportError: Error, CustomStringConvertible {
    case missingColumns(String)
    case consentRequired
    public var description: String {
        switch self {
        case .missingColumns(let s): return "The CSV is missing required columns: \(s)."
        case .consentRequired: return "Importing other people's genetic information requires recording that you are authorised to use it."
        }
    }
}

extension WorldStore {
    // MARK: Kits

    public func insert(_ k: DNAKit) throws {
        try db.run("""
            INSERT INTO dna_kits (id, label, person_id, vendor, build, snp_count, nocall_count, chromosome_counts, sha256, stored_file, consent, is_demo, imported_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, k.id, k.label, k.personId, k.vendor, k.build, k.snpCount, k.noCallCount, JSON.encode(k.chromosomeCounts), k.sha256, k.storedFile,
                   k.consentRecorded, k.isDemo, ISO8601.string(k.importedAt))
    }

    public func kits() throws -> [DNAKit] {
        try db.query("SELECT * FROM dna_kits ORDER BY imported_at").map {
            DNAKit(id: $0.text("id"), label: $0.text("label"), personId: $0.string("person_id"), vendor: $0.text("vendor"), build: $0.text("build"),
                   snpCount: $0.int("snp_count") ?? 0, noCallCount: $0.int("nocall_count") ?? 0,
                   chromosomeCounts: JSON.decode([String: Int].self, $0.string("chromosome_counts")) ?? [:], sha256: $0.text("sha256"),
                   storedFile: $0.string("stored_file"), consentRecorded: $0.bool("consent"), isDemo: $0.bool("is_demo"),
                   importedAt: ISO8601.date($0.text("imported_at")) ?? Date())
        }
    }

    public func deleteKit(_ id: String) throws { try db.run("DELETE FROM dna_kits WHERE id = ?", id) }

    // MARK: Matches

    static func match(from r: Row) -> DNAMatch {
        DNAMatch(id: r.text("id"), kitId: r.string("kit_id"), name: r.text("name"), sharedCM: r.double("shared_cm") ?? 0,
                 segmentCount: r.int("segment_count"), longestSegmentCM: r.double("longest_cm"), side: MatchSide(rawValue: r.text("side")) ?? .unknown,
                 sideConfirmed: r.bool("side_confirmed"), origin: r.text("origin"), vendor: r.string("vendor"), notes: r.string("notes"),
                 treeId: r.string("tree_id"), matchPersonId: r.string("match_person_id"), isDemo: r.bool("is_demo"),
                 createdAt: ISO8601.date(r.text("created_at")) ?? Date())
    }

    public func insert(_ m: DNAMatch) throws {
        try db.run("""
            INSERT INTO dna_matches (id, kit_id, name, shared_cm, segment_count, longest_cm, side, side_confirmed, origin, vendor, notes, tree_id,
              match_person_id, is_demo, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, m.id, m.kitId, m.name, m.sharedCM, m.segmentCount, m.longestSegmentCM, m.side.rawValue, m.sideConfirmed, m.origin, m.vendor,
                   m.notes, m.treeId, m.matchPersonId, m.isDemo, ISO8601.string(m.createdAt))
    }

    public func update(_ m: DNAMatch) throws {
        try db.run("""
            UPDATE dna_matches SET name=?, shared_cm=?, segment_count=?, longest_cm=?, side=?, side_confirmed=?, notes=?, tree_id=?, match_person_id=? WHERE id=?
            """, m.name, m.sharedCM, m.segmentCount, m.longestSegmentCM, m.side.rawValue, m.sideConfirmed, m.notes, m.treeId, m.matchPersonId, m.id)
    }

    public func matches(limit: Int = 1000, offset: Int = 0) throws -> [DNAMatch] {
        try db.query("SELECT * FROM dna_matches ORDER BY shared_cm DESC LIMIT ? OFFSET ?", limit, offset).map(Self.match(from:))
    }

    public func match(_ id: String) throws -> DNAMatch? {
        try db.query("SELECT * FROM dna_matches WHERE id = ?", id).first.map(Self.match(from:))
    }

    public func match(named name: String) throws -> DNAMatch? {
        try db.query("SELECT * FROM dna_matches WHERE lower(name) = lower(?) LIMIT 1", name).first.map(Self.match(from:))
            ?? db.query("SELECT * FROM dna_matches WHERE lower(name) LIKE lower(?) ORDER BY shared_cm DESC LIMIT 1", "%\(name)%").first.map(Self.match(from:))
    }

    public func deleteMatch(_ id: String) throws { try db.run("DELETE FROM dna_matches WHERE id = ?", id) }

    public func addSharedMatch(_ a: String, _ b: String, sharedCM: Double? = nil) throws {
        guard a != b else { return }
        let (x, y) = a < b ? (a, b) : (b, a)
        try db.run("INSERT OR REPLACE INTO dna_shared_matches (match_a, match_b, shared_cm) VALUES (?,?,?)", x, y, sharedCM)
    }

    public func sharedMatches(of id: String) throws -> [String] {
        try db.query("SELECT match_b AS o FROM dna_shared_matches WHERE match_a = ? UNION SELECT match_a AS o FROM dna_shared_matches WHERE match_b = ?", id, id)
            .map { $0.text("o") }
    }

    public func insert(_ s: DNASegment) throws {
        try db.run("INSERT INTO dna_segments (id, match_id, chromosome, start_pos, end_pos, cm, snps) VALUES (?,?,?,?,?,?,?)",
                   s.id, s.matchId, s.chromosome, s.start, s.end, s.centimorgans, s.snps)
    }

    public func segments(matchId: String? = nil) throws -> [DNASegment] {
        let rows = matchId == nil ? try db.query("SELECT * FROM dna_segments ORDER BY chromosome, start_pos")
                                  : try db.query("SELECT * FROM dna_segments WHERE match_id = ? ORDER BY start_pos", matchId!)
        return rows.map {
            DNASegment(id: $0.text("id"), matchId: $0.text("match_id"), chromosome: $0.text("chromosome"), start: $0.int("start_pos") ?? 0,
                       end: $0.int("end_pos") ?? 0, centimorgans: $0.double("cm") ?? 0, snps: $0.int("snps"))
        }
    }

    // MARK: CSV imports (authorised exports from testing companies or spreadsheets the user keeps)

    /// Imports a match list. Required columns: a name and a shared-cM column. Optional: segments, longest segment, side, notes.
    public func importMatchesCSV(_ text: String, vendor: String?, kitId: String? = nil, consentRecorded: Bool) throws -> MatchImportReport {
        guard consentRecorded else { throw MatchImportError.consentRequired }
        let rows = CSV.parse(text)
        guard let header = rows.first else { throw MatchImportError.missingColumns("header row") }
        guard let nameCol = CSV.column(header, ["name", "match name", "display name", "full name", "match"]) else { throw MatchImportError.missingColumns("name") }
        guard let cmCol = CSV.column(header, ["shared cm", "total cm", "shared centimorgans", "total centimorgans", "shared dna", "cm"]) else {
            throw MatchImportError.missingColumns("shared cM")
        }
        let segCol = CSV.column(header, ["shared segments", "segments", "# segments", "number of segments"])
        let longCol = CSV.column(header, ["longest segment", "largest segment", "longest block", "longest"])
        let sideCol = CSV.column(header, ["side", "maternal/paternal", "parent side", "parental side"])
        let noteCol = CSV.column(header, ["notes", "note", "comment"])
        var report = MatchImportReport()
        try db.transaction {
            for r in rows.dropFirst() {
                func cell(_ i: Int?) -> String? { i.flatMap { $0 < r.count ? r[$0].trimmed.nilIfEmpty : nil } }
                guard let name = cell(nameCol), let cmText = cell(cmCol),
                      let cm = Double(cmText.lowercased().replacingOccurrences(of: "cm", with: "").replacingOccurrences(of: ",", with: "").trimmed) else {
                    report.skipped += 1; continue
                }
                let sideText = (cell(sideCol) ?? "").lowercased()
                let side: MatchSide = sideText.contains("both") ? .both : sideText.hasPrefix("mat") || sideText == "mother" ? .maternal
                    : sideText.hasPrefix("pat") || sideText == "father" ? .paternal : .unknown
                try insert(DNAMatch(kitId: kitId, name: name, sharedCM: cm, segmentCount: cell(segCol).flatMap { Int($0) },
                                    longestSegmentCM: cell(longCol).flatMap { Double($0.lowercased().replacingOccurrences(of: "cm", with: "").trimmed) },
                                    side: side, sideConfirmed: side != .unknown, origin: "csv-import", vendor: vendor, notes: cell(noteCol), createdAt: clock.now()))
                report.imported += 1
            }
        }
        return report
    }

    /// Imports segment data: match name, chromosome, start, end, cM, (SNPs).
    public func importSegmentsCSV(_ text: String, consentRecorded: Bool) throws -> MatchImportReport {
        guard consentRecorded else { throw MatchImportError.consentRequired }
        let rows = CSV.parse(text)
        guard let h = rows.first, let nameCol = CSV.column(h, ["match name", "name", "match"]), let chrCol = CSV.column(h, ["chromosome", "chr"]),
              let startCol = CSV.column(h, ["start location", "start position", "start"]), let endCol = CSV.column(h, ["end location", "end position", "end"]),
              let cmCol = CSV.column(h, ["centimorgans", "length cm", "cm"]) else {
            throw MatchImportError.missingColumns("match name, chromosome, start, end, cM")
        }
        let snpCol = CSV.column(h, ["matching snps", "snps"])
        var report = MatchImportReport()
        var byName: [String: String] = [:]
        for m in try matches(limit: 100_000) { byName[m.name.lowercased()] = m.id }
        try db.transaction {
            for r in rows.dropFirst() {
                func cell(_ i: Int?) -> String? { i.flatMap { $0 < r.count ? r[$0].trimmed.nilIfEmpty : nil } }
                guard let name = cell(nameCol), let chr = cell(chrCol), let s = cell(startCol).flatMap({ Int($0.replacingOccurrences(of: ",", with: "")) }),
                      let e = cell(endCol).flatMap({ Int($0.replacingOccurrences(of: ",", with: "")) }), let cm = cell(cmCol).flatMap({ Double($0) }) else {
                    report.skipped += 1; continue
                }
                var mid = byName[name.lowercased()]
                if mid == nil {
                    let m = DNAMatch(name: name, sharedCM: 0, origin: "segment-import", createdAt: clock.now())
                    try insert(m); mid = m.id; byName[name.lowercased()] = m.id
                    report.problems.append("\(name) was not in the match list; added with 0 cM total (update it from the match list).")
                }
                try insert(DNASegment(matchId: mid!, chromosome: chr.uppercased().replacingOccurrences(of: "CHR", with: ""), start: s, end: e,
                                      centimorgans: cm, snps: cell(snpCol).flatMap { Int($0) }))
                report.segments += 1
            }
        }
        return report
    }

    /// Imports shared-match pairs: two match-name columns (e.g. "Match", "Shared match").
    public func importSharedMatchesCSV(_ text: String) throws -> MatchImportReport {
        let rows = CSV.parse(text)
        guard let h = rows.first, h.count >= 2 else { throw MatchImportError.missingColumns("two match-name columns") }
        var byName: [String: String] = [:]
        for m in try matches(limit: 100_000) { byName[m.name.lowercased()] = m.id }
        var report = MatchImportReport()
        let cmCol = CSV.column(h, ["shared cm", "cm"])
        try db.transaction {
            for r in rows.dropFirst() where r.count >= 2 {
                guard let a = byName[r[0].trimmed.lowercased()], let b = byName[r[1].trimmed.lowercased()] else {
                    report.skipped += 1; continue
                }
                try addSharedMatch(a, b, sharedCM: cmCol.flatMap { $0 < r.count ? Double(r[$0]) : nil })
                report.sharedPairs += 1
            }
        }
        return report
    }
}

/// DNA match organisation: clustering by shared matches and side suggestions.
public enum MatchClustering {
    public struct Cluster: Identifiable, Sendable {
        public var id: Int
        public var matchIds: [String]
        public var suggestedSide: MatchSide
        public var sideEvidence: String
    }

    /// Leeds-style clustering: matches in the 2nd–3rd cousin band (default 90–400 cM) are grouped with the
    /// in-band matches they share; each group usually represents one great-grandparent couple or grandparent line.
    public static func leeds(store: WorldStore, minCM: Double = 90, maxCM: Double = 400) throws -> [Cluster] {
        let all = try store.matches(limit: 100_000)
        let band = all.filter { $0.sharedCM >= minCM && $0.sharedCM <= maxCM }.sorted { $0.sharedCM > $1.sharedCM }
        let inBand = Set(band.map(\.id))
        var assigned = Set<String>()
        var clusters: [Cluster] = []
        for m in band where !assigned.contains(m.id) {
            var members = [m.id]
            assigned.insert(m.id)
            for o in try store.sharedMatches(of: m.id) where inBand.contains(o) && !assigned.contains(o) {
                members.append(o); assigned.insert(o)
            }
            clusters.append(Cluster(id: clusters.count + 1, matchIds: members, suggestedSide: .unknown, sideEvidence: ""))
        }
        return try assignSides(clusters, matches: all)
    }

    /// Connected components of the shared-match graph, ignoring very close matches (> maxCM) who share with everyone.
    public static func sharedMatchComponents(store: WorldStore, maxCM: Double = 1300, minSize: Int = 2) throws -> [Cluster] {
        let all = try store.matches(limit: 100_000).filter { $0.sharedCM <= maxCM }
        let ids = Set(all.map(\.id))
        var seen = Set<String>()
        var clusters: [Cluster] = []
        for m in all where !seen.contains(m.id) {
            var comp: [String] = []
            var stack = [m.id]
            seen.insert(m.id)
            while let x = stack.popLast() {
                comp.append(x)
                for o in try store.sharedMatches(of: x) where ids.contains(o) && seen.insert(o).inserted { stack.append(o) }
            }
            if comp.count >= minSize { clusters.append(Cluster(id: clusters.count + 1, matchIds: comp, suggestedSide: .unknown, sideEvidence: "")) }
        }
        return try assignSides(clusters, matches: try store.matches(limit: 100_000))
    }

    /// Suggests a side for a cluster when its members with a *confirmed* side all agree. Suggestions are never saved as confirmed.
    static func assignSides(_ clusters: [Cluster], matches: [DNAMatch]) throws -> [Cluster] {
        let byId = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
        return clusters.map { c in
            var c = c
            let confirmed = c.matchIds.compactMap { byId[$0] }.filter { $0.sideConfirmed && ($0.side == .maternal || $0.side == .paternal) }
            let sides = Set(confirmed.map(\.side))
            if sides.count == 1, let s = sides.first {
                c.suggestedSide = s
                c.sideEvidence = "Suggested from \(confirmed.count) member(s) with a confirmed \(s.rawValue) side: " + confirmed.map(\.name).joined(separator: ", ")
            } else if sides.count > 1 {
                c.sideEvidence = "Members with confirmed sides disagree (maternal and paternal); this cluster may mix lines or reflect endogamy."
            } else {
                c.sideEvidence = "No member has a confirmed side yet."
            }
            return c
        }
    }
}
