import Foundation

/// Demonstration data. Every person, record and DNA match here is fictional and marked `isDemo`; the trees are
/// named “(synthetic demonstration data)” and the app shows a DEMO badge wherever they appear. Nothing here is a
/// real discovery. It exists so features can be explored before importing a real tree, and for acceptance tests.
public enum DemoDataset {
    public struct IDs: Sendable {
        public var tree = "", referenceTree = "", matchTree = ""
        public var root = ""
        public var people: [String: String] = [:]
        public var famous: [String: String] = [:]
        public var matches: [String: String] = [:]
        public var hypothesis = ""
    }

    @discardableResult
    public static func load(into store: WorldStore) throws -> IDs {
        var ids = IDs()
        try store.db.transaction {
            let tree = try store.createTree(name: "Sample family (synthetic demonstration data)", kind: .demo, isDemo: true)
            let ref = try store.createTree(name: "Demonstration reference tree (synthetic)", kind: .demo, isDemo: true)
            let mtree = try store.createTree(name: "Taylor Brooke's tree (synthetic DNA match tree)", kind: .match, isDemo: true)
            ids.tree = tree.id; ids.referenceTree = ref.id; ids.matchTree = mtree.id
            let now = store.clock.now()

            func person(_ key: String, _ tree: String, _ given: String, _ surname: String, _ sex: Sex, _ birth: String?, _ death: String?, place: String? = nil,
                        living: Bool = false, layer: HistoricityLayer = .documented) throws -> String {
                let p = Person(treeId: tree, givenName: given, surname: surname, sex: sex, birthDate: GenealogyDate.parse(birth), birthPlace: place,
                               deathDate: GenealogyDate.parse(death), living: living, notes: "Synthetic demonstration person.", layer: layer, isDemo: true,
                               createdAt: now, updatedAt: now)
                try store.insert(p)
                ids.people[key] = p.id
                return p.id
            }
            let register = try store.addSource(Source(title: "Demo Parish Register (synthetic)", reliability: .primary, origin: "demo", createdAt: now))
            let census = try store.addSource(Source(title: "Demo 1880 Census Extract (synthetic)", reliability: .primary, origin: "demo", createdAt: now))
            let history = try store.addSource(Source(title: "Demo County History (synthetic)", reliability: .secondary, origin: "demo", createdAt: now))
            let userTree = try store.addSource(Source(title: "Demo online family tree (synthetic)", reliability: .userTree, origin: "demo", createdAt: now))

            func parent(_ p: String, _ c: String, _ type: ParentType = .biological, sources: [Source] = [], layer: HistoricityLayer = .documented) throws {
                let r = try store.addParent(ids.people[p]!, child: ids.people[c]!, type: type, layer: layer)
                for s in sources { try store.cite(Citation(sourceId: s.id, subjectType: .relationship, subjectId: r.id, page: "demo", createdAt: now)) }
            }
            func couple(_ a: String, _ b: String, _ year: String? = nil) throws {
                try store.addPartner(ids.people[a]!, ids.people[b]!, start: GenealogyDate.parse(year))
            }

            let t = tree.id
            ids.root = try person("alex", t, "Alex", "Sample", .other, "1990", nil, place: "Springfield, Ohio, USA", living: true)
            _ = try person("jamie", t, "Jamie", "Sample", .female, "1995", nil, living: true)
            _ = try person("jordan", t, "Jordan", "Sample", .male, "1960", nil, place: "Dayton, Ohio, USA", living: true)
            _ = try person("morgan", t, "Morgan", "Rivera", .female, "1962", nil, place: "San Antonio, Texas, USA", living: true)
            _ = try person("samuel", t, "Samuel", "Sample", .male, "12 MAR 1930", "2001", place: "Dayton, Ohio, USA")
            _ = try person("ruth", t, "Ruth", "Holloway", .female, "1933", "2010", place: "Columbus, Ohio, USA")
            _ = try person("luis", t, "Luis", "Rivera", .male, "1935", "1999", place: "San Antonio, Texas, USA")
            _ = try person("ana", t, "Ana", "Castell", .female, "1938", "2015", place: "Monterrey, Nuevo León, Mexico")
            _ = try person("thomas", t, "Thomas", "Sample", .male, "1900", "1970", place: "Cincinnati, Ohio, USA")
            _ = try person("clara", t, "Clara", "Weaver", .female, "1903", "1985", place: "Cincinnati, Ohio, USA")
            _ = try person("henry", t, "Henry", "Sample", .male, "1870", "1940", place: "Liverpool, Lancashire, England")
            _ = try person("mary", t, "Mary", "Ashford", .female, "1874", "1950", place: "Liverpool, Lancashire, England")
            _ = try person("william", t, "William", "Sample", .male, "1840", "1910", place: "Chester, Cheshire, England")
            _ = try person("ellen", t, "Ellen", "Brooke", .female, "1845", "1915", place: "Chester, Cheshire, England")
            _ = try person("john", t, "John", "Sample", .male, "1810", "1880", place: "York, Yorkshire, England")
            _ = try person("sarah", t, "Sarah", "Penn", .female, "1815", "1890", place: "York, Yorkshire, England")
            _ = try person("edward", t, "Edward", "Sample", .male, "1780", "1850", place: "York, Yorkshire, England")
            _ = try person("anne", t, "Anne", "Gale", .female, "1785", "1860", place: "Leeds, Yorkshire, England")
            _ = try person("robert", t, "Robert", "Gale", .male, "1750", "1820", place: "Leeds, Yorkshire, England")

            try parent("jordan", "alex", sources: [register]); try parent("morgan", "alex", sources: [register])
            try parent("jordan", "jamie", .adoptive, sources: [history]); try parent("morgan", "jamie", .adoptive, sources: [history])
            try parent("samuel", "jordan", sources: [register, census]); try parent("ruth", "jordan", sources: [register])
            try parent("luis", "morgan", sources: [register]); try parent("ana", "morgan", sources: [history])
            try parent("thomas", "samuel", sources: [register, census]); try parent("clara", "samuel", sources: [register, census])
            try parent("henry", "thomas", sources: [census, history]); try parent("mary", "thomas", sources: [census])
            try parent("william", "henry", sources: [register, history]); try parent("ellen", "henry", sources: [register])
            try parent("john", "william", sources: [register, census]); try parent("sarah", "william", sources: [register])
            try parent("edward", "john", sources: [register, history]); try parent("anne", "john", sources: [register, history])
            try parent("robert", "anne", sources: [userTree])
            try couple("jordan", "morgan", "1988"); try couple("samuel", "ruth", "1955"); try couple("luis", "ana", "1958")
            try couple("thomas", "clara", "1925"); try couple("henry", "mary", "1898"); try couple("william", "ellen", "1868")
            try couple("john", "sarah", "1838"); try couple("edward", "anne", "1806")

            // Reference tree: a separately recorded branch descending from Edward Sample and Anne Gale.
            let r = ref.id
            _ = try person("edward_ref", r, "Edward", "Sample", .male, "1780", "1850", place: "York, Yorkshire, England")
            _ = try person("anne_ref", r, "Anne", "Gale", .female, "1785", "1860", place: "Leeds, England")
            _ = try person("margaret", r, "Margaret", "Sample", .female, "1812", "1885", place: "York, Yorkshire, England")
            _ = try person("arthur", r, "Arthur", "Demonstra", .male, "1840", "1900", place: "London, England")
            _ = try person("rosalind", r, "Rosalind", "Demonstra", .female, "1870", "1940", place: "London, England")
            _ = try person("fabricius", r, "Fabricius", "Demo", .male, "-120", "-60", place: "Demo Province")
            _ = try person("aurel", r, "Aurel", "the Legendary", .male, "1200", "1260", layer: .legendary)
            _ = try person("victor", r, "Victor", "Nearmatch", .male, "1788", "1851", place: "Leeds, England")
            _ = try person("gale_ref", r, "Robert", "Gale", .male, "1751", "1820", place: "Leeds, Yorkshire, England")
            try parent("edward_ref", "margaret", sources: [register, history]); try parent("anne_ref", "margaret", sources: [register])
            try parent("margaret", "arthur", sources: [register, census]); try parent("arthur", "rosalind", sources: [register, history])
            try parent("aurel", "robert", layer: .legendary)
            try parent("gale_ref", "victor", sources: [history])
            // Same people recorded twice: confirmed identity links (the user reviewed them) …
            try store.proposeIdentityLink(ids.people["edward"]!, ids.people["edward_ref"]!, score: 135, rationale: "Demo: same name, dates and place (confirmed)", state: .confirmed)
            try store.proposeIdentityLink(ids.people["anne"]!, ids.people["anne_ref"]!, score: 120, rationale: "Demo: same name and dates (confirmed)", state: .confirmed)
            // … and one that is only proposed.
            try store.proposeIdentityLink(ids.people["robert"]!, ids.people["gale_ref"]!, score: 85, rationale: "Demo: similar name, birth year within 1 (not yet confirmed)")

            for (key, name, engine, prof, layer) in [("rosalind", "Rosalind Demonstra", FameEngine.royal, "Fictional demo noblewoman", HistoricityLayer.documented),
                                                     ("fabricius", "Fabricius Demo", .ancient, "Fictional demo emperor", .documented),
                                                     ("aurel", "Aurel the Legendary", .royal, "Fictional demo legendary king", .legendary),
                                                     ("victor", "Victor Nearmatch", .hollywood, "Fictional demo stage actor", .documented)] {
                let f = try store.upsert(FamousPerson(personId: ids.people[key]!, name: name, birth: try store.person(ids.people[key]!)?.birthDate?.display,
                                                      death: try store.person(ids.people[key]!)?.deathDate?.display,
                                                      era: FamousPerson.era(forYear: try store.person(ids.people[key]!)?.birthDate?.bestYear),
                                                      profession: prof, categories: [engine.rawValue, "demo"], description: "Synthetic demonstration figure — not a real person.",
                                                      layer: layer, isDemo: true))
                ids.famous[key] = f.id
            }
            ids.hypothesis = try store.addHypothesis(famousId: ids.famous["fabricius"]!, claim: "Family legend (demo): we descend from Emperor Fabricius.",
                                                     claimedAncestorId: nil).id

            // DNA match tree: Taylor Brooke descends from Thomas Sample and Clara Weaver (separate records).
            let m = mtree.id
            _ = try person("taylor", m, "Taylor", "Brooke", .female, "1985", nil, living: true)
            _ = try person("pat", m, "Pat", "Brooke", .male, "1958", nil, living: true)
            _ = try person("edith", m, "Edith", "Sample", .female, "1928", "2010", place: "Cincinnati, Ohio, USA")
            _ = try person("thomas_m", m, "Thomas", "Sample", .male, "1900", "1970", place: "Cincinnati, Ohio, USA")
            _ = try person("clara_m", m, "Clara", "Weaver", .female, "1903", "1985", place: "Cincinnati, Ohio")
            try parent("pat", "taylor", sources: [userTree]); try parent("edith", "pat", sources: [userTree])
            try parent("thomas_m", "edith", sources: [userTree]); try parent("clara_m", "edith", sources: [userTree])

            let taylor = DNAMatch(name: "Taylor Brooke (demo)", sharedCM: 212, segmentCount: 9, longestSegmentCM: 48, side: .paternal, sideConfirmed: false,
                                  origin: "demo", vendor: "Demo", notes: "Synthetic demonstration match.", treeId: m, matchPersonId: ids.people["taylor"], isDemo: true, createdAt: now)
            let sam = DNAMatch(name: "Sam Weaver (demo)", sharedCM: 141, segmentCount: 7, longestSegmentCM: 31, side: .paternal, sideConfirmed: true, origin: "demo", isDemo: true, createdAt: now)
            let dana = DNAMatch(name: "Dana Castell (demo)", sharedCM: 166, segmentCount: 8, longestSegmentCM: 40, side: .maternal, sideConfirmed: true, origin: "demo", isDemo: true, createdAt: now)
            let casey = DNAMatch(name: "Casey Lane (demo)", sharedCM: 38, segmentCount: 2, longestSegmentCM: 22, origin: "demo", isDemo: true, createdAt: now)
            for x in [taylor, sam, dana, casey] { try store.insert(x); ids.matches[x.name] = x.id }
            try store.addSharedMatch(taylor.id, sam.id, sharedCM: 60)
            for (chr, s, e, cm) in [("3", 12_000_000, 40_000_000, 31.0), ("7", 90_000_000, 140_000_000, 48.0), ("12", 5_000_000, 25_000_000, 22.0)] {
                try store.insert(DNASegment(matchId: taylor.id, chromosome: chr, start: s, end: e, centimorgans: cm, snps: 4000))
            }
            try store.setRoot(treeId: t, personId: ids.root)
        }
        return ids
    }

    /// Removes every demonstration tree and record.
    public static func remove(from store: WorldStore) throws {
        try store.db.transaction {
            try store.db.run("DELETE FROM dna_matches WHERE is_demo = 1")
            try store.db.run("DELETE FROM famous_people WHERE is_demo = 1")
            try store.db.run("DELETE FROM sources WHERE origin = 'demo'")
            try store.db.run("DELETE FROM trees WHERE is_demo = 1")
            if let r = store.setting("root.person"), try store.person(r) == nil { try store.setSetting("root.person", nil) }
        }
    }
}

/// Synthetic data for performance measurement (never shown as real family history).
public enum SyntheticData {
    /// Inserts `count` people in one tree as a multi-generation population: every person in generation g > 0
    /// has two parents chosen at random from generation g-1, which produces heavy pedigree collapse.
    static let syllables = ["al", "ber", "cor", "dan", "el", "fen", "gar", "hol", "is", "jor", "ken", "lam", "mor", "nel", "or", "pen", "quin", "ros", "sal", "tor"]
    static let givens = ["John", "Mary", "William", "Elizabeth", "James", "Sarah", "Thomas", "Anne", "George", "Margaret", "Henry", "Catherine",
                         "Robert", "Jane", "Edward", "Alice", "Charles", "Emma", "Richard", "Hannah"]

    @discardableResult
    public static func populate(_ store: WorldStore, count: Int, generations: Int = 20, seed: UInt64 = 42) throws -> (treeId: String, newest: [String]) {
        var rng = SplitMix64(seed: seed)
        let tree = try store.createTree(name: "Synthetic benchmark (\(count) people)", kind: .demo, isDemo: true)
        let perGen = max(2, count / generations)
        var gens: [[(id: String, male: Bool)]] = []
        let now = store.clock.now()
        try store.db.transaction {
            var made = 0
            var fathers: [(id: String, male: Bool)] = [], mothers: [(id: String, male: Bool)] = []
            for g in 0..<generations {
                var current: [(String, Bool)] = []
                let n = g == generations - 1 ? count - made : min(perGen, count - made)
                for i in 0..<max(0, n) {
                    let male = i % 2 == 0
                    let year = 1000 + g * 30 + Int(rng.next() % 10)
                    let k = Int(rng.next() % 500)
                    let p = Person(treeId: tree.id, givenName: "\(givens[Int(rng.next() % UInt64(givens.count))]) \(made)",
                                   surname: syllables[k % 20].capitalized + syllables[(k / 20) % 20] + syllables[(k / 7) % 20], sex: male ? .male : .female,
                                   birthDate: .year(year), deathDate: .year(year + 60), isDemo: true, createdAt: now, updatedAt: now)
                    try store.insert(p)
                    if g > 0 {
                        if let f = fathers.randomElement(using: &rng), let m = mothers.randomElement(using: &rng) {
                            try store.insertRelationship(Relationship(treeId: tree.id, kind: .parentChild, personA: f.id, personB: p.id, createdAt: now))
                            try store.insertRelationship(Relationship(treeId: tree.id, kind: .parentChild, personA: m.id, personB: p.id, createdAt: now))
                        }
                    }
                    current.append((p.id, male))
                    made += 1
                }
                gens.append(current.map { (id: $0.0, male: $0.1) })
                fathers = gens.last!.filter { $0.male }; mothers = gens.last!.filter { !$0.male }
            }
        }
        return (tree.id, gens.last?.map(\.id) ?? [])
    }

    /// A GEDCOM 5.5.1 file with `count` individuals in families (for import benchmarks).
    public static func gedcom(count: Int, seed: UInt64 = 7) -> String {
        var rng = SplitMix64(seed: seed)
        var lines = ["0 HEAD", "1 GEDC", "2 VERS 5.5.1", "2 FORM LINEAGE-LINKED", "1 CHAR UTF-8", "1 NOTE SYNTHETIC BENCHMARK DATA"]
        var fams: [String] = []
        let couples = count / 4
        for i in 0..<count {
            let year = 1700 + Int(rng.next() % 250)
            lines += ["0 @I\(i)@ INDI", "1 NAME Person\(i) /Family\(i % 997)/", "1 SEX \(i % 2 == 0 ? "M" : "F")", "1 BIRT", "2 DATE \(1 + Int(rng.next() % 28)) MAR \(year)",
                      "2 PLAC Town\(i % 300), County\(i % 40), Country", "1 DEAT", "2 DATE \(year + 60)"]
        }
        for f in 0..<couples {
            let h = 2 * f, w = 2 * f + 1
            var fam = ["0 @F\(f)@ FAM", "1 HUSB @I\(h)@", "1 WIFE @I\(w)@", "1 MARR", "2 DATE 1780"]
            let c1 = count / 2 + f
            if c1 < count { fam.append("1 CHIL @I\(c1)@") }
            fams += fam
        }
        return (lines + fams + ["0 TRLR"]).joined(separator: "\n") + "\n"
    }
}
