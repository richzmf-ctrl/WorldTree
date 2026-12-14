import Foundation

public struct GedcomExportOptions: Sendable {
    public enum Version: String, Sendable, CaseIterable { case v551 = "5.5.1", v70 = "7.0" }
    public var version: Version = .v551
    /// Only these people (nil = everyone in the tree).
    public var personIds: Set<String>?
    /// Living people are exported as "Living" with no dates or places unless this is true.
    public var includeLivingDetails = false
    public var includeNotes = true
    public var includeSources = true
    public var excludeNonHistoricalLinks = false
    public init(version: Version = .v551, personIds: Set<String>? = nil, includeLivingDetails: Bool = false) {
        self.version = version; self.personIds = personIds; self.includeLivingDetails = includeLivingDetails
    }
}

/// Export scopes offered in the interface.
public enum ExportScope {
    /// Biological relatives of a person: ancestors, descendants and the descendants of their ancestors (blood relatives).
    public static func biologicalRelatives(of id: String, graph: FamilyGraph) -> Set<String> {
        guard let n = graph.node(id) else { return [] }
        var out = Set<Int>()
        let anc = graph.ancestors(of: n, filter: .biological).depth.keys
        for a in anc {
            out.insert(a)
            out.formUnion(graph.descendants(of: a, filter: .biological).depth.keys)
        }
        return Set(out.flatMap { graph.members[$0] })
    }
    public static func ancestors(of id: String, graph: FamilyGraph, filter: FamilyGraph.EdgeFilter = .familial) -> Set<String> {
        guard let n = graph.node(id) else { return [] }
        return Set(graph.ancestors(of: n, filter: filter).depth.keys.flatMap { graph.members[$0] })
    }
    public static func descendants(of id: String, graph: FamilyGraph) -> Set<String> {
        guard let n = graph.node(id) else { return [] }
        return Set(graph.descendants(of: n, filter: .familial).depth.keys.flatMap { graph.members[$0] })
    }
    /// Ancestors whose every link on the way up is verified or strongly supported.
    public static func verifiedAncestors(of id: String, graph: FamilyGraph) -> Set<String> {
        let f = FamilyGraph.EdgeFilter(parentTypes: [.biological, .unknown], excludedStatuses: [.disproven, .unverified, .conflicting, .insufficient, .partial],
                                       excludedLayers: [.legendary, .mythological, .traditional, .textual, .disputed])
        return ancestors(of: id, graph: graph, filter: f)
    }
    /// Famous people in the index plus everyone on their documented paths to the root person.
    public static func famousRelatives(root: String, store: WorldStore, graph: FamilyGraph) throws -> Set<String> {
        var out = Set<String>()
        try store.db.forEach("SELECT paths FROM fame_results WHERE root_person_id = ? AND verdict IN ('related','potential')", params: [root]) { r in
            for p in JSON.decode([KinshipPath].self, r.string("paths")) ?? [] { out.formUnion(p.personIds) }
        }
        return out
    }
}

/// Writes GEDCOM 5.5.1 or 7.0. Families are rebuilt from parent and partner links.
public struct GedcomExporter {
    let store: WorldStore
    public init(store: WorldStore) { self.store = store }

    public func export(treeId: String, options: GedcomExportOptions = GedcomExportOptions()) throws -> String {
        let v7 = options.version == .v70
        var people = try store.persons(treeId: treeId)
        if let ids = options.personIds { people = people.filter { ids.contains($0.id) } }
        let included = Set(people.map(\.id))
        var rels = try store.relationships(treeId: treeId).filter { included.contains($0.personA) && included.contains($0.personB) }
        if options.excludeNonHistoricalLinks { rels = rels.filter { $0.layer == .documented || $0.layer == .disputed } }

        var xref: [String: String] = [:]
        for (i, p) in people.enumerated() { xref[p.id] = "I\(i + 1)" }
        let byId = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0) })

        // Families: one per (parent set, parentage class) plus childless partnerships.
        struct Fam { var parents: [String]; var children: [(String, ParentType, [String])]; var partner: Relationship?; var relIds: [String] }
        var fams: [String: Fam] = [:]
        var order: [String] = []
        let parentEdges = rels.filter { $0.kind == .parentChild }
        let byChild = Dictionary(grouping: parentEdges, by: \.personB)
        for (child, edges) in byChild.sorted(by: { $0.key < $1.key }) {
            let classes = Dictionary(grouping: edges) { $0.parentType.isGenetic ? "bio" : $0.parentType.rawValue }
            for (_, es) in classes.sorted(by: { $0.key < $1.key }) {
                for chunk in stride(from: 0, to: es.count, by: 2) {
                    let pair = Array(es[chunk..<min(es.count, chunk + 2)])
                    let key = pair.map(\.personA).sorted().joined(separator: "+")
                    if fams[key] == nil { fams[key] = Fam(parents: pair.map(\.personA).sorted(), children: [], partner: nil, relIds: []); order.append(key) }
                    fams[key]!.children.append((child, pair[0].parentType, pair.map(\.id)))
                }
            }
        }
        for r in rels where r.kind == .partner {
            let key = [r.personA, r.personB].sorted().joined(separator: "+")
            if fams[key] == nil { fams[key] = Fam(parents: [r.personA, r.personB].sorted(), children: [], partner: nil, relIds: []); order.append(key) }
            fams[key]!.partner = r
        }
        var famX: [String: String] = [:]
        for (i, k) in order.enumerated() { famX[k] = "F\(i + 1)" }

        // Sources used.
        var sourceX: [String: String] = [:]
        var sources: [Source] = []
        func citeLines(_ type: SubjectType, _ id: String, level: Int) throws -> [String] {
            guard options.includeSources else { return [] }
            var out: [String] = []
            for c in try store.citations(subjectType: type, subjectId: id) {
                guard let s = try store.source(c.sourceId) else { continue }
                if sourceX[s.id] == nil { sourceX[s.id] = "S\(sources.count + 1)"; sources.append(s) }
                out.append("\(level) SOUR @\(sourceX[s.id]!)@")
                if let p = c.page?.nilIfEmpty { out.append("\(level + 1) PAGE \(p)") }
                if let e = c.excerpt?.nilIfEmpty { out += ["\(level + 1) DATA", "\(level + 2) TEXT \(e)"] }
                if !c.supports { out.append("\(level + 1) NOTE This source contradicts the claim.") }
            }
            return out
        }

        var lines: [String] = ["0 HEAD", "1 GEDC", "2 VERS \(options.version.rawValue)"]
        if !v7 { lines += ["2 FORM LINEAGE-LINKED", "1 CHAR UTF-8"] }
        lines += ["1 SOUR WORLDFAMILYTREEDNA", "2 VERS 0.1.0", "2 NAME WorldFamilyTree DNA", "2 CORP ZMF Technologies"]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "d MMM yyyy"
        lines.append("1 DATE \(df.string(from: store.clock.now()).uppercased())")
        if let t = try store.tree(treeId), let root = t.rootPersonId, let rx = xref[root] { lines.append("1 _ROOT @\(rx)@") }

        let famsByChild: [String: [(String, ParentType)]] = {
            var m: [String: [(String, ParentType)]] = [:]
            for k in order { for c in fams[k]!.children { m[c.0, default: []].append((famX[k]!, c.1)) } }
            return m
        }()
        let famsByPartner: [String: [String]] = {
            var m: [String: [String]] = [:]
            for k in order { for p in fams[k]!.parents { m[p, default: []].append(famX[k]!) } }
            return m
        }()

        for p in people {
            let hide = p.living && !options.includeLivingDetails
            lines.append("0 @\(xref[p.id]!)@ INDI")
            if hide {
                lines.append("1 NAME Living /\(p.surname)/")
            } else {
                lines.append("1 NAME \(p.givenName) /\(p.surname)/".replacingOccurrences(of: "  ", with: " "))
                if !p.givenName.isEmpty { lines.append("2 GIVN \(p.givenName)") }
                if !p.surname.isEmpty { lines.append("2 SURN \(p.surname)") }
                if let bs = p.birthSurname { lines += ["1 NAME /\(bs)/", "2 TYPE \(v7 ? "BIRTH" : "birth")"] }
            }
            lines.append("1 SEX \(p.sex == .other && !v7 ? "U" : p.sex.rawValue)")
            if !hide {
                if p.birthDate != nil || p.birthPlace != nil {
                    lines.append("1 BIRT")
                    if let d = p.birthDate?.gedcomValue(version7: v7).nilIfEmpty { lines.append("2 DATE \(d)") }
                    if let pl = p.birthPlace { lines.append("2 PLAC \(pl)") }
                }
                if p.deathDate != nil || p.deathPlace != nil {
                    lines.append("1 DEAT")
                    if let d = p.deathDate?.gedcomValue(version7: v7).nilIfEmpty { lines.append("2 DATE \(d)") }
                    if let pl = p.deathPlace { lines.append("2 PLAC \(pl)") }
                } else if !p.living {
                    lines.append("1 DEAT Y")
                }
                for e in try store.events(of: p.id) {
                    let std = GedcomImporter.eventTags.contains(e.type)
                    lines.append(std ? "1 \(e.type)\(e.type == "OCCU" || e.type == "TITL" ? " " + (e.detail ?? "") : "")" : "1 EVEN \(e.detail ?? "")")
                    if !std { lines.append("2 TYPE \(e.type)") }
                    if let d = e.date?.gedcomValue(version7: v7).nilIfEmpty { lines.append("2 DATE \(d)") }
                    if let pl = e.place { lines.append("2 PLAC \(pl)") }
                }
                if options.includeNotes, let n = p.notes?.nilIfEmpty { lines += noteLines(n, level: 1, v7: v7) }
                lines += try citeLines(.person, p.id, level: 1)
                for (k, v) in p.externalIds.sorted(by: { $0.key < $1.key }) {
                    if v7 {
                        let base = k == "wikidata" ? "http://www.wikidata.org/entity/" : k == "wikitree" ? "https://www.wikitree.com/wiki/" : "https://www.familysearch.org/tree/person/"
                        lines += ["1 EXID \(v)", "2 TYPE \(base)"]
                    } else {
                        lines.append("1 _\(k.uppercased()) \(v)")
                    }
                }
                for l in p.extraGedcom { lines.append(l) }
            }
            if let u = p.uid { lines.append(v7 ? "1 UID \(u)" : "1 _UID \(u)") }
            for (fx, type) in famsByChild[p.id] ?? [] {
                lines.append("1 FAMC @\(fx)@")
                let pedi: String?
                switch type {
                case .biological: pedi = v7 ? "BIRTH" : "birth"
                case .adoptive: pedi = v7 ? "ADOPTED" : "adopted"
                case .foster: pedi = v7 ? "FOSTER" : "foster"
                case .sealing: pedi = v7 ? "SEALING" : "sealing"
                case .step, .guardian: pedi = v7 ? "OTHER" : nil
                case .unknown: pedi = nil
                }
                if let pedi { lines.append("2 PEDI \(pedi)") }
                if v7 && (type == .step || type == .guardian) { lines.append("3 PHRASE \(type.rawValue)") }
            }
            for fx in famsByPartner[p.id] ?? [] { lines.append("1 FAMS @\(fx)@") }
        }

        for k in order {
            let f = fams[k]!
            lines.append("0 @\(famX[k]!)@ FAM")
            let sorted = f.parents.sorted { (byId[$0]?.sex == .male ? 0 : 1) < (byId[$1]?.sex == .male ? 0 : 1) }
            if sorted.count == 2 {
                lines.append("1 HUSB @\(xref[sorted[0]]!)@")
                lines.append("1 WIFE @\(xref[sorted[1]]!)@")
            } else if let only = sorted.first {
                lines.append(byId[only]?.sex == .female ? "1 WIFE @\(xref[only]!)@" : "1 HUSB @\(xref[only]!)@")
            }
            if let r = f.partner {
                let hide = (byId[r.personA]?.living ?? false || byId[r.personB]?.living ?? false) && !options.includeLivingDetails
                if r.partnerType == "married" || r.partnerType == "divorced" || r.startDate != nil {
                    lines.append("1 MARR")
                    if !hide, let d = r.startDate?.gedcomValue(version7: v7).nilIfEmpty { lines.append("2 DATE \(d)") }
                    if !hide, let pl = r.startPlace { lines.append("2 PLAC \(pl)") }
                }
                if r.partnerType == "divorced" {
                    lines.append("1 DIV")
                    if !hide, let d = r.endDate?.gedcomValue(version7: v7).nilIfEmpty { lines.append("2 DATE \(d)") }
                }
                lines += try citeLines(.relationship, r.id, level: 1)
            }
            for c in f.children {
                lines.append("1 CHIL @\(xref[c.0]!)@")
            }
            // Evidence for individual parent–child links is kept as family-level citations naming the child.
            for c in f.children {
                for rid in c.2 {
                    let cl = try citeLines(.relationship, rid, level: 1)
                    if !cl.isEmpty {
                        lines += cl
                        lines.append("2 NOTE Supports the parentage of \(byId[c.0]?.displayName ?? "child").")
                    }
                }
            }
        }

        for s in sources {
            lines.append("0 @\(sourceX[s.id]!)@ SOUR")
            lines.append("1 TITL \(s.title)")
            if let a = s.author { lines.append("1 AUTH \(a)") }
            if let p = s.publisher { lines.append("1 PUBL \(p)") }
            if let u = s.url { lines.append(v7 ? "1 WWW \(u)" : "1 _URL \(u)") }
            if let r = s.recordId { lines += ["1 REFN \(r)", "2 TYPE \(s.origin)"] }
            if let r = s.repository { lines += noteLines("Repository: \(r)", level: 1, v7: v7) }
            if s.reliability != .unknown { lines += noteLines("Reliability: \(s.reliability.label)", level: 1, v7: v7) }
        }
        lines.append("0 TRLR")
        return wrap(lines, v7: v7).joined(separator: "\n") + "\n"
    }

    func noteLines(_ text: String, level: Int, v7: Bool) -> [String] {
        let parts = text.components(separatedBy: "\n")
        var out = ["\(level) NOTE \(parts[0])"]
        for p in parts.dropFirst() { out.append("\(level + 1) CONT \(p)") }
        return out
    }

    /// GEDCOM 5.5.1 lines are limited to 255 characters: long values are split with CONC (7.0 has no limit).
    func wrap(_ lines: [String], v7: Bool) -> [String] {
        var out: [String] = []
        for l in lines {
            if v7 || l.count <= 240 { out.append(l); continue }
            let parts = l.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let level = Int(parts[0]) else { out.append(l); continue }
            var value = Substring(parts[2])
            let head = "\(parts[0]) \(parts[1]) "
            var first = true
            while !value.isEmpty {
                let take = value.prefix(first ? 240 - head.count : 230)
                out.append(first ? head + take : "\(level + 1) CONC \(take)")
                value = value.dropFirst(take.count)
                first = false
            }
        }
        return out
    }
}
