import Foundation

/// FameLines AI: compares the user's documented ancestry with the documented ancestry of notable people.
/// No link is ever invented: a connection exists only where both trees reach the same ancestor through recorded
/// parent–child links (or records the user has confirmed are the same person).
public struct FameLinesEngine {
    let store: WorldStore
    public init(store: WorldStore) { self.store = store }

    // MARK: Comparison

    /// Compares `root` with the given famous people (all indexed people when nil) and saves the results.
    @discardableResult
    public func scan(root: String, famousIds: [String]? = nil, graph prebuilt: FamilyGraph? = nil) throws -> [FameResult] {
        let graph = try prebuilt ?? FamilyGraph.load(from: store, includeProposedIdentityLinks: true)
        guard let ru = graph.node(root) else { throw StoreError.notFound("root person \(root)") }
        let engine = RelationshipEngine(graph: graph)
        let ancestorsOfRoot = graph.ancestors(of: ru, filter: .biological)
        let list: [FamousPerson] = try famousIds.map { try $0.compactMap { try store.famous($0) } } ?? store.famousPeople(limit: 1_000_000)
        var out: [FameResult] = []
        for f in list {
            let r = compare(root: ru, famous: f, graph: graph, engine: engine, rootAncestors: ancestorsOfRoot)
            let previous = try store.fameResult(famousId: f.id, root: root)
            try store.save(r)
            out.append(r)
            if (r.verdict == .related || r.verdict == .potential) && previous?.verdict != r.verdict {
                let isRoyal = f.categories.contains(FameEngine.royal.rawValue)
                try store.addNotification(kind: isRoyal ? "royal-connection" : "famous-candidate",
                                          title: r.verdict == .related ? "Documented connection to \(f.name)" : "Potential connection to \(f.name)",
                                          body: r.verdict == .related
                                            ? "J.A.R.V.I.S. found a documented path: \(f.name) is your \(r.label). Evidence status: \(r.status.label)."
                                            : "J.A.R.V.I.S. has discovered a potential common ancestor connecting your family tree to \(f.name). Additional evidence is required.",
                                          refType: "fame", refId: "\(f.id)|\(r.verdict.rawValue)")
            }
        }
        return out
    }

    func compare(root ru: Int, famous f: FamousPerson, graph: FamilyGraph, engine: RelationshipEngine,
                 rootAncestors: (depth: [Int: Int], via: [Int: Int])) -> FameResult {
        let now = store.clock.now()
        let rootId = graph.nodes[ru].id
        guard let fn = graph.node(f.personId) else {
            return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .none, status: .insufficient, label: FameVerdict.none.label,
                              commonAncestorIds: [], generationsRoot: nil, generationsFamous: nil, paths: [], missingEvidence: [], computedAt: now)
        }
        let rel = engine.relationship(ru, fn, includeMarriage: true, precomputedA: rootAncestors)
        switch rel.kind {
        case .same:
            return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .related, status: .verified, label: "yourself", commonAncestorIds: [],
                              generationsRoot: 0, generationsFamous: 0, paths: [], missingEvidence: [], computedAt: now)
        case .none:
            return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .none, status: .insufficient, label: FameVerdict.none.label,
                              commonAncestorIds: [], generationsRoot: nil, generationsFamous: nil, paths: [], missingEvidence: [], computedAt: now)
        case .marriage:
            return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .marriage, status: rel.primary?.status ?? .unverified,
                              label: "\(rel.label) (through marriage — not a blood relative)", commonAncestorIds: rel.primary?.commonAncestorIds ?? [],
                              generationsRoot: nil, generationsFamous: nil, paths: rel.allPaths, missingEvidence: [], computedAt: now)
        case .adoptive:
            let p = rel.primary!
            return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .adoptive, status: p.status, label: rel.label,
                              commonAncestorIds: p.commonAncestorIds, generationsRoot: p.generationsA, generationsFamous: p.generationsB,
                              paths: rel.allPaths, missingEvidence: missing(p, graph), computedAt: now)
        case .blood:
            // Prefer the shortest path that stays within documented history.
            let paths = rel.allPaths
            let documented = paths.filter { $0.isDocumentedHistory && !$0.usesProvisionalIdentity }
            let provisional = paths.filter { $0.isDocumentedHistory && $0.usesProvisionalIdentity }
            if let best = documented.min(by: { ($0.meioses, $0.status.rank) < ($1.meioses, $1.status.rank) }) {
                let ordered = [best] + paths.filter { $0 != best }
                return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .related, status: best.status, label: best.label,
                                  commonAncestorIds: best.commonAncestorIds, generationsRoot: best.generationsA, generationsFamous: best.generationsB,
                                  paths: ordered, missingEvidence: missing(best, graph), computedAt: now)
            }
            if let best = provisional.min(by: { $0.meioses < $1.meioses }) {
                var m = missing(best, graph)
                m.insert("The path joins two records that may describe the same ancestor; confirm or reject the identity link in Evidence Center.", at: 0)
                return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .potential, status: .unverified, label: "possible \(best.label)",
                                  commonAncestorIds: best.commonAncestorIds, generationsRoot: best.generationsA, generationsFamous: best.generationsB,
                                  paths: [best] + paths.filter { $0 != best }, missingEvidence: m, computedAt: now)
            }
            let best = paths.min { $0.meioses < $1.meioses }!
            let layers = best.layers.map(\.label).joined(separator: ", ")
            return FameResult(famousId: f.id, rootPersonId: rootId, verdict: .nonHistorical, status: .unverified,
                              label: "\(best.label) through \(layers.lowercased()) links — not proven biological ancestry",
                              commonAncestorIds: best.commonAncestorIds, generationsRoot: best.generationsA, generationsFamous: best.generationsB,
                              paths: paths, missingEvidence: ["This path depends on \(layers.lowercased()) genealogy, which cannot establish biological descent."] + missing(best, graph),
                              computedAt: now)
        }
    }

    func missing(_ p: KinshipPath, _ g: FamilyGraph) -> [String] {
        var out: [String] = []
        let ids = p.personIds
        // Walk the path: up from root to the common ancestor, then down to the famous person.
        for i in 0..<max(0, ids.count - 1) {
            guard let a = g.node(ids[i]), let b = g.node(ids[i + 1]) else { continue }
            let e = g.edge(parent: b, child: a) ?? g.edge(parent: a, child: b)
            guard let e, [.unverified, .insufficient, .conflicting, .partial].contains(e.status) else { continue }
            let (parent, child) = g.edge(parent: b, child: a) != nil ? (b, a) : (a, b)
            out.append("\(g.nodes[parent].name) → \(g.nodes[child].name): \(e.status.label)")
        }
        return out
    }

    // MARK: Hypotheses

    /// Evaluates a claimed famous connection ("we descend from X through Y"). Never upgrades a claim beyond what
    /// the recorded links support.
    @discardableResult
    public func evaluate(hypothesisId: String, root: String) throws -> FameHypothesis {
        guard let h = try store.hypotheses().first(where: { $0.id == hypothesisId }), let f = try store.famous(h.famousId) else {
            throw StoreError.notFound("hypothesis \(hypothesisId)")
        }
        let r = try scan(root: root, famousIds: [f.id]).first!
        var status: EvidenceStatus
        var text: String
        switch r.verdict {
        case .none:
            status = .insufficient
            text = "Unsupported: no documented path connects you to \(f.name). The claim cannot be accepted until every generation is linked by records."
        case .nonHistorical:
            status = .unverified
            text = "Unsupported as biological ancestry: the only path relies on traditional, textual, legendary or mythological links."
        case .potential:
            status = .unverified
            text = "Unconfirmed: a path exists only if records you have not confirmed describe the same person. \(r.missingEvidence.count) item(s) need evidence."
        case .marriage:
            status = .unverified
            text = "Not a blood relationship: the connection runs through a marriage (\(r.label))."
        case .adoptive:
            status = r.status
            text = "Adoptive connection only: \(r.label)."
        case .related:
            status = r.status
            if let claimed = h.claimedAncestorId, !(r.paths.contains { $0.commonAncestorIds.contains(claimed) || $0.personIds.contains(claimed) }) {
                status = .unverified
                text = "A documented path exists (\(r.label)), but not through the claimed ancestor. The claimed route is unsupported."
            } else if r.missingEvidence.isEmpty && [.verified, .strong].contains(r.status) {
                text = "Supported: \(f.name) is your \(r.label). Every link on the path has record support (\(r.status.label))."
            } else {
                text = "Path found (\(r.label)) but \(r.missingEvidence.count) link(s) lack sufficient evidence; status \(r.status.label)."
            }
        }
        try store.updateHypothesis(h.id, status: status, evaluation: text)
        return try store.hypotheses(famousId: f.id).first { $0.id == h.id }!
    }

    // MARK: Index building from Wikidata

    public func referenceTreeId() throws -> String {
        if let id = store.setting("fame.referenceTree"), try store.tree(id) != nil { return id }
        let t = try store.createTree(name: "FameLines reference (Wikidata, CC0)", kind: .reference)
        try store.setSetting("fame.referenceTree", t.id)
        return t.id
    }

    /// Creates or updates a reference-tree person from Wikidata, with a citation to the Wikidata item.
    @discardableResult
    func upsertPerson(_ wp: WikidataPerson, layer: HistoricityLayer, labels: [String: String]) throws -> Person {
        let tree = try referenceTreeId()
        let parts = wp.label.split(separator: " ")
        let given = parts.count > 1 ? parts.dropLast().joined(separator: " ") : wp.label
        let surname = parts.count > 1 ? String(parts.last!) : ""
        var p: Person
        if let existing = try store.person(wikidataId: wp.qid) {
            p = existing
            p.birthDate = wp.birth ?? p.birthDate; p.deathDate = wp.death ?? p.deathDate
            if p.sex == .unknown { p.sex = wp.sex }
            try store.update(p)
        } else {
            p = Person(treeId: tree, givenName: given, surname: surname, sex: wp.sex, birthDate: wp.birth,
                       birthPlace: wp.birthPlaceQid.flatMap { labels[$0] }, deathDate: wp.death, deathPlace: wp.deathPlaceQid.flatMap { labels[$0] },
                       living: false, notes: wp.description, externalIds: ["wikidata": wp.qid], layer: wp.isHuman ? layer : (layer == .documented ? .legendary : layer),
                       createdAt: store.clock.now(), updatedAt: store.clock.now())
            try store.insert(p)
            let src = try store.addSource(wikidataSource(wp.qid, wp.label))
            try store.cite(Citation(sourceId: src.id, subjectType: .person, subjectId: p.id, page: wp.qid, excerpt: wp.description, createdAt: store.clock.now()))
        }
        return p
    }

    func wikidataSource(_ qid: String, _ label: String) -> Source {
        Source(title: "Wikidata: \(label) (\(qid))", publisher: "Wikidata", url: "https://www.wikidata.org/wiki/\(qid)", recordId: qid,
               reliability: .crowdSourced, license: "CC0", origin: "wikidata", retrievedAt: store.clock.now(), createdAt: store.clock.now())
    }

    /// Adds a famous person to the index from a Wikidata record.
    @discardableResult
    public func index(_ wp: WikidataPerson, engine: FameEngine, extraCategories: [String] = [], layer: HistoricityLayer = .documented,
                      labels: [String: String]) throws -> FamousPerson {
        let p = try upsertPerson(wp, layer: layer, labels: labels)
        let profession = wp.occupationQids.prefix(3).compactMap { labels[$0] }.joined(separator: ", ").nilIfEmpty
        let nationality = wp.citizenshipQids.first.flatMap { labels[$0] }
        let portrait = wp.imageFile.map { "https://commons.wikimedia.org/wiki/Special:FilePath/\($0.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0)?width=400" }
        return try store.upsert(FamousPerson(personId: p.id, name: wp.label, wikidataId: wp.qid, birth: wp.birth?.display, death: wp.death?.display,
                                             era: FamousPerson.era(forYear: wp.birth?.bestYear), nationality: nationality, profession: profession,
                                             categories: [engine.rawValue] + extraCategories, description: wp.description, portraitURL: portrait,
                                             portraitLicense: portrait == nil ? nil : "Wikimedia Commons — licence shown on the file page",
                                             layer: p.layer))
    }

    /// One step of ancestry expansion for a famous person (breadth-first through Wikidata father/mother statements).
    /// The cursor is persisted by the mission engine so research resumes exactly where it stopped.
    public struct ExpansionCursor: Codable, Sendable {
        public var frontier: [Item]
        public var processed: Int
        public var visited: [String]
        public struct Item: Codable, Sendable { public var qid: String; public var childQid: String? }
        public init(rootQid: String) { frontier = [Item(qid: rootQid, childQid: nil)]; processed = 0; visited = [] }
    }

    public func expandAncestry(famousId: String, cursor: inout ExpansionCursor, client: WikidataClient, batch: Int = 25) async throws -> (added: Int, done: Bool) {
        guard let f = try store.famous(famousId) else { throw StoreError.notFound("famous \(famousId)") }
        let layer = f.layer
        let take = Array(cursor.frontier.prefix(batch))
        cursor.frontier.removeFirst(take.count)
        let qids = Array(Set(take.map(\.qid)))
        let people = try await client.people(qids)
        let labels = try await client.labels(people.flatMap { [$0.birthPlaceQid, $0.deathPlaceQid].compactMap { $0 } })
        var byQid: [String: Person] = [:]
        var added = 0
        for wp in people {
            let isNew = try store.person(wikidataId: wp.qid) == nil
            byQid[wp.qid] = try upsertPerson(wp, layer: layer, labels: labels)
            if isNew { added += 1 }
            var visited = Set(cursor.visited)
            for parent in wp.fatherQids + wp.motherQids where !visited.contains(parent) {
                cursor.frontier.append(.init(qid: parent, childQid: wp.qid))
                visited.insert(parent)
            }
            cursor.visited = Array(visited)
        }
        for item in take {
            guard let childQ = item.childQid, let parent = try byQid[item.qid] ?? store.person(wikidataId: item.qid),
                  let child = try store.person(wikidataId: childQ) else { continue }
            if try store.isAncestor(child.id, of: parent.id) { continue } // never create circular ancestry from bad data
            let childWP = people.first { $0.qid == childQ }
            let property = parent.sex == .female ? "P25" : "P22"
            let rel = try store.addParent(parent.id, child: child.id, type: .biological, status: .unverified,
                                          layer: parent.layer == .documented && child.layer == .documented ? .documented : (parent.layer != .documented ? parent.layer : child.layer))
            let src = try store.addSource(Source(title: "Wikidata: \(childWP?.label ?? child.displayName) (\(childQ)), \(property == "P22" ? "father" : "mother")",
                                                 publisher: "Wikidata", url: "https://www.wikidata.org/wiki/\(childQ)#\(property)", recordId: "\(childQ)#\(property)",
                                                 reliability: .crowdSourced, license: "CC0", origin: "wikidata", retrievedAt: store.clock.now(), createdAt: store.clock.now()))
            if try store.citations(subjectType: .relationship, subjectId: rel.id).isEmpty {
                try store.cite(Citation(sourceId: src.id, subjectType: .relationship, subjectId: rel.id, page: property,
                                        note: "Wikidata statement \(property); crowd-sourced", createdAt: store.clock.now()))
            }
        }
        cursor.processed += take.count
        let done = cursor.frontier.isEmpty
        let graph = try FamilyGraph.load(from: store, treeIds: [try referenceTreeId()])
        let count = graph.node(f.personId).map { graph.ancestors(of: $0, filter: .familial).depth.count - 1 } ?? 0
        try store.updateFamousResearch(f.id, status: done ? "exhausted" : "partial", ancestorsFound: count)
        return (added, done)
    }

    /// SPARQL for one page of a collection.
    public static func sparql(for c: FameCollection, qid: String, limit: Int, offset: Int) -> String {
        let pattern: String
        switch c.kind {
        case .position: pattern = "?p p:P39/ps:P39 wd:\(qid) ."
        case .occupation: pattern = "?p wdt:P106 wd:\(qid) ; wdt:P31 wd:Q5 ."
        case .castOfSeries: pattern = "?work wdt:P179|wdt:P361 wd:\(qid) . ?work wdt:P161 ?p ."
        case .castOfWork: pattern = "wd:\(qid) wdt:P161 ?p ."
        case .family: pattern = "?p wdt:P53 wd:\(qid) ."
        case .award: pattern = "?p wdt:P166 wd:\(qid) ."
        case .presentInWork: pattern = "?p wdt:P1441 wd:\(qid) ."
        case .narrative: pattern = "?p wdt:P1080 wd:\(qid) ."
        case .manual: pattern = "VALUES ?p { wd:\(qid) }"
        }
        var filter = ""
        if let before = c.query["bornBefore"].flatMap(Int.init) {
            filter = "OPTIONAL { ?p wdt:P569 ?b } FILTER(!BOUND(?b) || YEAR(?b) < \(before))"
        }
        return """
        SELECT DISTINCT ?p ?sl WHERE { \(pattern) ?p wikibase:sitelinks ?sl . \(filter) }
        ORDER BY DESC(?sl) LIMIT \(limit) OFFSET \(offset)
        """
    }

    /// Indexes one page of a collection. Returns the number of people indexed (0 when the collection is complete).
    public func indexCollectionPage(_ collectionId: String, offset: Int, pageSize: Int = 50, client: WikidataClient) async throws -> Int {
        guard var c = try store.collection(collectionId) else { throw StoreError.notFound("collection") }
        var qid = c.query["qid"]
        if qid == nil, let label = c.query["label"] {
            guard let hit = try await client.resolve(label, hint: c.query["hint"]) else { throw ResearchError.badResponse("Wikidata (no item for \(label))") }
            qid = hit.qid
            c.query["qid"] = hit.qid
            c.query["resolvedLabel"] = "\(hit.label) — \(hit.description ?? "")"
            try store.updateCollection(c)
        }
        guard let qid else { return 0 }
        let rows = try await client.sparql(Self.sparql(for: c, qid: qid, limit: pageSize, offset: offset))
        let qids = rows.compactMap { $0["p"] }.filter { $0.hasPrefix("Q") }
        guard !qids.isEmpty else {
            c.lastIndexed = store.clock.now(); try store.updateCollection(c)
            return 0
        }
        let people = try await client.people(qids)
        let labels = try await client.labels(people.flatMap { $0.occupationQids.prefix(3) + $0.citizenshipQids.prefix(1) + [$0.birthPlaceQid, $0.deathPlaceQid].compactMap { $0 } })
        let layer = c.query["layer"].flatMap(HistoricityLayer.init(rawValue:)) ?? (c.engine == .biblical ? .textual : .documented)
        for wp in people {
            let f = try index(wp, engine: c.engine, extraCategories: [c.name], layer: layer, labels: labels)
            try store.addMember(collection: c.id, famous: f.id)
        }
        c.lastIndexed = store.clock.now()
        try store.updateCollection(c)
        return people.count
    }

    /// Built-in collections (filled on demand from Wikidata; nothing is pre-loaded or invented).
    public static let builtinCollections: [(String, FameEngine, FameCollection.Kind, [String: String])] = [
        ("Presidents of the United States", .president, .position, ["label": "President of the United States", "hint": "head of state"]),
        ("Prime Ministers of the United Kingdom", .president, .position, ["label": "Prime Minister of the United Kingdom", "hint": "head of"]),
        ("Prime Ministers of Canada", .president, .position, ["label": "Prime Minister of Canada", "hint": "head of"]),
        ("Monarchs of England", .royal, .position, ["label": "monarch of England", "hint": "England"]),
        ("Monarchs of the United Kingdom", .royal, .position, ["label": "monarch of the United Kingdom", "hint": ""]),
        ("Kings of France", .royal, .position, ["label": "King of France", "hint": "France"]),
        ("Holy Roman Emperors", .royal, .position, ["label": "Holy Roman Emperor", "hint": ""]),
        ("House of Windsor", .royal, .family, ["label": "House of Windsor", "hint": "royal house"]),
        ("House of Habsburg", .royal, .family, ["label": "House of Habsburg", "hint": ""]),
        ("House of Tudor", .royal, .family, ["label": "House of Tudor", "hint": ""]),
        ("Pharaohs of Egypt", .ancient, .position, ["label": "pharaoh", "hint": "Egypt"]),
        ("Roman emperors", .ancient, .position, ["label": "Roman emperor", "hint": "Roman"]),
        ("Ancient philosophers", .ancient, .occupation, ["label": "philosopher", "hint": "", "bornBefore": "500"]),
        ("Greek mythology (mythological figures)", .ancient, .narrative, ["label": "Greek mythology", "hint": "", "layer": "mythological"]),
        ("Figures in the Bible (textual genealogy)", .biblical, .presentInWork, ["label": "Bible", "hint": "sacred", "layer": "textual"]),
        ("Marvel Cinematic Universe cast", .hollywood, .castOfSeries, ["label": "Marvel Cinematic Universe", "hint": "franchise"]),
        ("DC Extended Universe cast", .hollywood, .castOfSeries, ["label": "DC Extended Universe", "hint": "franchise"]),
        ("The Hunger Games films cast", .hollywood, .castOfSeries, ["label": "The Hunger Games", "hint": "film series"]),
        ("Percy Jackson films cast", .hollywood, .castOfSeries, ["label": "Percy Jackson", "hint": "film series"]),
        ("Percy Jackson and the Olympians (TV) cast", .hollywood, .castOfWork, ["label": "Percy Jackson and the Olympians", "hint": "television series"]),
        ("Once Upon a Time cast", .hollywood, .castOfWork, ["label": "Once Upon a Time", "hint": "television series"]),
        ("Disney Legends", .hollywood, .award, ["label": "Disney Legends", "hint": ""]),
        ("Film actors (most documented)", .hollywood, .occupation, ["label": "film actor", "hint": ""]),
        ("Singers (most documented)", .hollywood, .occupation, ["label": "singer", "hint": ""]),
        ("YouTubers", .general, .occupation, ["label": "YouTuber", "hint": ""]),
        ("Nobel Prize in Physics laureates", .general, .award, ["label": "Nobel Prize in Physics", "hint": ""]),
        ("Inventors", .general, .occupation, ["label": "inventor", "hint": ""]),
        ("Explorers", .general, .occupation, ["label": "explorer", "hint": ""]),
        ("Writers (most documented)", .general, .occupation, ["label": "writer", "hint": ""]),
        ("Kennedy family", .dynasty, .family, ["label": "Kennedy family", "hint": "family"]),
        ("House of Medici", .dynasty, .family, ["label": "House of Medici", "hint": ""]),
    ]

    public func seedBuiltinCollections() throws {
        guard try store.db.count("SELECT COUNT(*) FROM famous_collections WHERE builtin = 1") == 0 else { return }
        for (name, engine, kind, q) in Self.builtinCollections {
            try store.addCollection(FameCollection(name: name, engine: engine, kind: kind, query: q, builtin: true))
        }
    }

    // MARK: Identity linking

    /// Compares people in the user's trees with reference-tree people and stores identity-link proposals.
    /// Links are confirmed automatically only when both records carry the same Wikidata identifier.
    @discardableResult
    public func proposeIdentityLinks(userTreeIds: [String], limit: Int = 2000) throws -> Int {
        let ref = try referenceTreeId()
        let matcher = IdentityMatcher(store: store)
        var n = 0
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: store.clock.now())
        for tid in userTreeIds {
            for p in try store.persons(treeId: tid) where !Privacy.isPresumedLiving(p, now: store.clock.now()) {
                if let b = p.birthDate?.bestYear, currentYear - b < 100 { continue }
                for (q, s) in try matcher.candidates(for: p, inTrees: [ref], limit: 3) {
                    let same = p.externalIds["wikidata"] != nil && p.externalIds["wikidata"] == q.externalIds["wikidata"]
                    try store.proposeIdentityLink(p.id, q.id, score: s.points, rationale: (s.reasons + s.contradictions).joined(separator: "; "),
                                                  state: same ? .confirmed : .proposed)
                    n += 1
                    if n >= limit { return n }
                }
            }
        }
        return n
    }
}
