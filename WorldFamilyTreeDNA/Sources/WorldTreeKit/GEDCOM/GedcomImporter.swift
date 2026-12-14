import Foundation

public struct GedcomImportOptions: Sendable {
    public var treeName: String
    public var treeKind: TreeKind
    public var isDemo: Bool
    /// Sources cited on a child's birth or baptism are also attached (as review-required support) to the child's parent links.
    public var birthSourcesSupportParentage: Bool
    /// After import, compare the new tree with these trees and store merge proposals for review.
    public var compareWithTrees: [String]
    public init(treeName: String, treeKind: TreeKind = .personal, isDemo: Bool = false, birthSourcesSupportParentage: Bool = true, compareWithTrees: [String] = []) {
        self.treeName = treeName; self.treeKind = treeKind; self.isDemo = isDemo
        self.birthSourcesSupportParentage = birthSourcesSupportParentage; self.compareWithTrees = compareWithTrees
    }
}

public struct GedcomImportReport: Sendable {
    public var treeId = ""
    public var version = ""
    public var sourceSystem: String?
    public var individuals = 0
    public var families = 0
    public var parentLinks = 0
    public var partnerships = 0
    public var sources = 0
    public var citations = 0
    public var events = 0
    public var mediaReferences = 0
    public var customStructuresPreserved = 0
    public var adoptiveLinks = 0
    public var rejectedLinks: [String] = []
    public var mergeProposals = 0
    public var warnings: [String] = []
    public var durationMs = 0
}

/// Imports GEDCOM 5.5, 5.5.1 and 7.0 into a new tree, preserving sources, notes, media references,
/// adoption information and custom tags. Large files are written in batched transactions.
public final class GedcomImporter {
    let store: WorldStore
    public var progress: ((Double) -> Void)?
    public init(store: WorldStore) { self.store = store }

    static let eventTags: Set<String> = ["CHR", "BAPM", "BURI", "CREM", "CENS", "RESI", "IMMI", "EMIG", "NATU", "OCCU", "EDUC", "RELI", "TITL",
                                         "GRAD", "RETI", "PROB", "WILL", "EVEN", "CONF", "FCOM", "ORDN", "MILI", "_MILT", "DSCR", "NATI", "PROP", "SSN", "FACT", "ADOP"]
    static let handledIndi: Set<String> = ["NAME", "SEX", "BIRT", "DEAT", "FAMC", "FAMS", "NOTE", "SOUR", "OBJE", "_UID", "UID", "REFN", "EXID", "RIN",
                                           "CHAN", "SNOTE", "RESN", "WWW", "_WIKIDATA", "_WIKITREE", "_FSFTID"]

    public func importData(_ data: Data, options: GedcomImportOptions) throws -> GedcomImportReport {
        let doc = try GedcomParser.parse(data: data)
        return try importDocument(doc, options: options)
    }

    public func importDocument(_ doc: GedcomDocument, options: GedcomImportOptions) throws -> GedcomImportReport {
        let started = Date()
        var report = GedcomImportReport()
        report.version = doc.version
        report.sourceSystem = doc.sourceSystem
        report.warnings = doc.warnings
        let tree = try store.createTree(name: options.treeName, kind: options.treeKind, isDemo: options.isDemo)
        report.treeId = tree.id
        let now = store.clock.now()
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: now)

        var noteRecords: [String: String] = [:]
        var repoNames: [String: String] = [:]
        var sourceIds: [String: String] = [:]
        var personIds: [String: String] = [:]
        var mediaFiles: [String: (file: String, title: String?)] = [:]
        for r in doc.records {
            guard let x = r.xref else { continue }
            switch r.tag {
            case "NOTE", "SNOTE": noteRecords[x] = r.value ?? ""
            case "REPO": repoNames[x] = r.value("NAME")
            case "OBJE": if let f = r.first("FILE")?.value { mediaFiles[x] = (f, r.value("FILE.TITL") ?? r.value("TITL")) }
            default: break
            }
        }
        func noteText(_ n: GedcomNode) -> String {
            if let p = n.pointer { return noteRecords[p] ?? "" }
            return n.value ?? ""
        }

        let db = store.db
        let total = Double(max(1, doc.records.count))
        var processed = 0
        func tick() {
            processed += 1
            if processed % 500 == 0 { progress?(Double(processed) / total * 0.95) }
        }

        // Pass 1: sources and individuals (batched transactions).
        let batch = 2000
        var pendingCitations: [(subjectType: SubjectType, subjectKey: String, node: GedcomNode, note: String?)] = []
        var birthCitationsByChild: [String: [GedcomNode]] = [:]
        var famcInfo: [(child: String, fam: String, pedi: String?)] = []
        var adoptions: [(child: String, fam: String, by: String)] = []

        let sourceRecords = doc.records.filter { $0.tag == "SOUR" }
        try db.transaction {
            for r in sourceRecords {
                guard let x = r.xref else { continue }
                let url = r.value("_URL") ?? r.value("WWW") ?? r.value("DATA.WWW")
                let repo = r.first("REPO").flatMap { $0.pointer.flatMap { repoNames[$0] } ?? $0.value }
                let s = Source(title: r.value("TITL") ?? r.value("ABBR") ?? "Untitled source \(x)", author: r.value("AUTH"), publisher: r.value("PUBL"),
                               url: url, recordId: nil, publicationDate: r.value("DATA.DATE"), repository: repo,
                               reliability: .unknown, origin: "gedcom", gedcomXref: x, createdAt: now)
                try store.addSource(s)
                sourceIds[x] = s.id
                report.sources += 1
                tick()
            }
        }

        let indis = doc.records.filter { $0.tag == "INDI" }
        for start in stride(from: 0, to: indis.count, by: batch) {
            try db.transaction {
                for r in indis[start..<min(indis.count, start + batch)] {
                    guard let x = r.xref else { report.warnings.append("Individual without identifier on line \(r.line) skipped."); continue }
                    var given = "", surname = ""
                    var birthSurname: String?
                    let names = r.all("NAME")
                    if let n = names.first {
                        (given, surname) = Self.splitName(n.value ?? "")
                        if let g = n.value("GIVN") { given = g }
                        if let s = n.value("SURN") { surname = s }
                    }
                    for n in names.dropFirst() {
                        let t = (n.value("TYPE") ?? "").uppercased()
                        if t == "BIRTH" || t == "MAIDEN" { birthSurname = Self.splitName(n.value ?? "").1 }
                    }
                    let sex: Sex = {
                        switch (r.value("SEX") ?? "").uppercased().prefix(1) {
                        case "M": return .male
                        case "F": return .female
                        case "X": return .other
                        default: return .unknown
                        }
                    }()
                    let birt = r.first("BIRT"), deat = r.first("DEAT")
                    let bd = GenealogyDate.parse(birt?.value("DATE"))
                    let dd = GenealogyDate.parse(deat?.value("DATE"))
                    var ext: [String: String] = [:]
                    for e in r.all("EXID") + r.all("REFN") {
                        let type = (e.value("TYPE") ?? "").lowercased()
                        if type.contains("wikidata") { ext["wikidata"] = e.value?.components(separatedBy: "/").last }
                        else if type.contains("wikitree") { ext["wikitree"] = e.value?.components(separatedBy: "/").last }
                        else if type.contains("familysearch") { ext["familysearch"] = e.value?.components(separatedBy: "/").last }
                    }
                    if let w = r.value("_WIKIDATA") { ext["wikidata"] = w }
                    if let w = r.value("_WIKITREE") { ext["wikitree"] = w }
                    if let f = r.value("_FSFTID") { ext["familysearch"] = f }
                    // Presumed living: no death record and no birth date older than 110 years.
                    let hasDeath = deat != nil || r.first("BURI") != nil || r.first("CREM") != nil
                    let living = !hasDeath && (bd?.bestYear.map { currentYear - $0 < 110 } ?? true)
                    var notes: [String] = r.all("NOTE").map(noteText) + r.all("SNOTE").map(noteText)
                    if let resn = r.value("RESN") { notes.append("Restriction notice: \(resn)") }
                    var extra: [String] = []
                    for c in r.children where c.tag.hasPrefix("_") && !Self.handledIndi.contains(c.tag) {
                        extra += c.lines(base: c.level - 1)
                        report.customStructuresPreserved += 1
                    }
                    let p = Person(treeId: tree.id, givenName: given.trimmed, surname: surname.trimmed, birthSurname: birthSurname, sex: sex,
                                   birthDate: bd, birthPlace: birt?.value("PLAC")?.nilIfEmpty, deathDate: dd, deathPlace: deat?.value("PLAC")?.nilIfEmpty,
                                   living: living, notes: notes.isEmpty ? nil : notes.joined(separator: "\n\n"), gedcomXref: x,
                                   uid: r.value("_UID") ?? r.value("UID"), externalIds: ext, isDemo: options.isDemo, extraGedcom: extra,
                                   createdAt: now, updatedAt: now)
                    try store.insert(p)
                    personIds[x] = p.id
                    report.individuals += 1

                    // Events, citations, media.
                    for c in r.children where Self.eventTags.contains(c.tag) {
                        var type = c.tag
                        if c.tag == "EVEN" || c.tag == "FACT", let t = c.value("TYPE") { type = t }
                        let detail = [c.value, c.value("TYPE"), c.first("NOTE").map(noteText)].compactMap { $0?.nilIfEmpty }.joined(separator: " — ")
                        try store.insert(LifeEvent(personId: p.id, type: type, date: GenealogyDate.parse(c.value("DATE")), place: c.value("PLAC")?.nilIfEmpty,
                                                   detail: detail.isEmpty ? nil : detail))
                        report.events += 1
                        for s in c.all("SOUR") { pendingCitations.append((.person, x, s, "\(type) event")) }
                        if c.tag == "ADOP", let famc = c.first("FAMC"), let fam = famc.pointer {
                            adoptions.append((x, fam, (famc.value("ADOP") ?? "BOTH").uppercased()))
                        }
                    }
                    for s in r.all("SOUR") { pendingCitations.append((.person, x, s, nil)) }
                    for ev in [birt, deat].compactMap({ $0 }) {
                        for s in ev.all("SOUR") { pendingCitations.append((.person, x, s, ev.tag == "BIRT" ? "birth" : "death")) }
                    }
                    if let birt { birthCitationsByChild[x, default: []] += birt.all("SOUR") }
                    for c in r.all("CHR") + r.all("BAPM") { birthCitationsByChild[x, default: []] += c.all("SOUR") }
                    for o in r.all("OBJE") {
                        let file = o.pointer.flatMap { mediaFiles[$0]?.file } ?? o.value("FILE")
                        let title = o.pointer.flatMap { mediaFiles[$0]?.title } ?? o.value("FILE.TITL") ?? o.value("TITL")
                        if let file {
                            try store.insert(MediaItem(personId: p.id, kind: "reference", title: title ?? (file as NSString).lastPathComponent,
                                                       originalName: file, provenance: "Media reference in imported GEDCOM (\(options.treeName)); file not included", createdAt: now))
                            report.mediaReferences += 1
                        }
                    }
                    for f in r.all("FAMC") {
                        guard let fam = f.pointer else { continue }
                        famcInfo.append((x, fam, f.value("PEDI")))
                    }
                    tick()
                }
            }
        }

        // Pass 2: families → parent links and partnerships.
        var pediByChildFam: [String: String] = [:]
        for f in famcInfo { if let p = f.pedi { pediByChildFam["\(f.child)|\(f.fam)"] = p.lowercased() } }
        var adoptBy: [String: String] = [:]
        for a in adoptions { adoptBy["\(a.child)|\(a.fam)"] = a.by }

        let fams = doc.records.filter { $0.tag == "FAM" }
        var famPartner: [String: String] = [:]
        for start in stride(from: 0, to: fams.count, by: batch) {
            try db.transaction {
                for f in fams[start..<min(fams.count, start + batch)] {
                    guard let fx = f.xref else { continue }
                    report.families += 1
                    let husb = f.first("HUSB")?.pointer.flatMap { personIds[$0] }
                    let wife = f.first("WIFE")?.pointer.flatMap { personIds[$0] }
                    if let h = husb, let w = wife {
                        let marr = f.first("MARR"), div = f.first("DIV")
                        let rel = Relationship(treeId: tree.id, kind: .partner, personA: h, personB: w,
                                               partnerType: div != nil ? "divorced" : (marr != nil ? "married" : "partner"),
                                               startDate: GenealogyDate.parse(marr?.value("DATE")), startPlace: marr?.value("PLAC")?.nilIfEmpty,
                                               endDate: GenealogyDate.parse(div?.value("DATE")),
                                               notes: f.all("NOTE").map(noteText).joined(separator: "\n\n").nilIfEmpty, createdAt: now)
                        try store.insertRelationship(rel)
                        famPartner[fx] = rel.id
                        report.partnerships += 1
                        for s in f.all("SOUR") + (marr?.all("SOUR") ?? []) { pendingCitations.append((.relationship, rel.id, s, "family record")) }
                    }
                    for c in f.all("CHIL") {
                        guard let cx = c.pointer, let child = personIds[cx] else { continue }
                        let pedi = pediByChildFam["\(cx)|\(fx)"]
                        for (parentId, role, frel) in [(husb, "HUSB", c.value("_FREL")), (wife, "WIFE", c.value("_MREL"))] {
                            guard let parentId else { continue }
                            var type = Self.parentType(pedi: pedi, frel: frel)
                            if let by = adoptBy["\(cx)|\(fx)"], by == "BOTH" || by == role { type = .adoptive }
                            if type == .adoptive { report.adoptiveLinks += 1 }
                            let rel = Relationship(treeId: tree.id, kind: .parentChild, personA: parentId, personB: child, parentType: type,
                                                   status: .unverified, createdAt: now)
                            try store.insertRelationship(rel)
                            report.parentLinks += 1
                            if options.birthSourcesSupportParentage {
                                for s in birthCitationsByChild[cx] ?? [] {
                                    pendingCitations.append((.relationship, rel.id, s, "Cited on the child's birth/baptism in the imported GEDCOM; review whether the record names this parent."))
                                }
                            }
                        }
                    }
                    tick()
                }
            }
        }

        // Reject circular ancestry: break every cycle at its closing link (checked once on the whole tree, which stays fast on large files).
        var guardCount = 0
        while guardCount < 1000 {
            let cycles = try FamilyGraph.load(from: store, treeIds: [tree.id]).findCycles(limit: 1)
            guard let cycle = cycles.first, let first = cycle.first, let last = cycle.last else { break }
            let parentName = try store.person(first).map { "\($0.displayName) [\($0.gedcomXref ?? "")]" } ?? first
            let childName = try store.person(last).map { "\($0.displayName) [\($0.gedcomXref ?? "")]" } ?? last
            try db.run("DELETE FROM relationships WHERE kind = 'parent' AND person_a = ? AND person_b = ?", first, last)
            report.parentLinks -= 1
            report.rejectedLinks.append("Circular ancestry rejected: the link making \(parentName) a parent of \(childName) would make a person their own ancestor.")
            guardCount += 1
        }

        // Pass 3: citations.
        try db.transaction {
            for pc in pendingCitations {
                let subjectId: String
                if pc.subjectType == .person { guard let id = personIds[pc.subjectKey] else { continue }; subjectId = id }
                else { subjectId = pc.subjectKey }
                var sourceId: String?
                if let p = pc.node.pointer { sourceId = sourceIds[p] }
                else if let title = pc.node.value?.nilIfEmpty {
                    // Inline source citation (no SOUR record).
                    let s = try store.addSource(Source(title: title, origin: "gedcom", createdAt: now))
                    sourceId = s.id
                }
                guard let sid = sourceId else { continue }
                let page = pc.node.value("PAGE")
                let quote = pc.node.value("DATA.TEXT") ?? pc.node.value("TEXT")
                if let q = pc.node.value("QUAY"), let src = try store.source(sid), src.reliability == .unknown {
                    let rel: SourceReliability = q == "3" ? .primary : q == "2" ? .secondary : q == "1" ? .derivative : .unknown
                    try db.run("UPDATE sources SET reliability = ? WHERE id = ?", rel.rawValue, sid)
                }
                try store.cite(Citation(sourceId: sid, subjectType: pc.subjectType, subjectId: subjectId, page: page, excerpt: quote,
                                        note: pc.note, createdAt: now), recomputeStatus: false)
                report.citations += 1
            }
            for r in try store.relationships(treeId: tree.id) where r.kind == .parentChild || r.kind == .partner {
                try store.recomputeRelationshipStatus(r.id)
            }
        }

        if !options.compareWithTrees.isEmpty {
            report.mergeProposals = try proposeCrossTreeMerges(newTree: tree.id, existing: options.compareWithTrees)
        }
        if let first = indis.first?.xref, let root = personIds[first] { try store.setRoot(treeId: tree.id, personId: root) }
        progress?(1)
        report.durationMs = Int(Date().timeIntervalSince(started) * 1000)
        return report
    }

    /// Compares every person in the new tree with existing trees and stores merge proposals for approval.
    func proposeCrossTreeMerges(newTree: String, existing: [String]) throws -> Int {
        let matcher = IdentityMatcher(store: store)
        var n = 0
        for p in try store.persons(treeId: newTree) {
            for (q, s) in try matcher.candidates(for: p, inTrees: existing, limit: 3) {
                let key = "merge:\(q.id):\(p.id)"
                if try store.candidateExists(kind: .merge, subjectId: q.id, key: key) { continue }
                try store.addCandidate(ResearchCandidate(kind: .merge, subjectId: q.id, title: key,
                    rationale: "Imported \(p.displayName) (\(p.lifespan)) may be existing \(q.displayName) (\(q.lifespan)): \(s.points) points — " +
                        (s.reasons + s.contradictions).joined(separator: "; "),
                    payload: ["keep": q.id, "remove": p.id, "points": String(s.points), "contradictions": s.contradictions.joined(separator: "; ")]))
                n += 1
            }
        }
        return n
    }

    static func parentType(pedi: String?, frel: String?) -> ParentType {
        let v = (pedi ?? frel ?? "").lowercased()
        switch v {
        case "birth", "natural", "biological": return .biological
        case "adopted", "adoptive": return .adoptive
        case "foster": return .foster
        case "sealing": return .sealing
        case "step", "stepchild": return .step
        case "guardian", "guardianship": return .guardian
        case "": return .biological
        default: return .unknown
        }
    }

    /// "John Quincy /Adams/ Jr." → ("John Quincy", "Adams").
    static func splitName(_ raw: String) -> (String, String) {
        let parts = raw.components(separatedBy: "/")
        if parts.count >= 3 {
            let given = (parts[0] + " " + parts[2...].joined(separator: " ")).trimmed
            return (given.replacingOccurrences(of: "  ", with: " "), parts[1].trimmed)
        }
        return (raw.trimmed, "")
    }
}
