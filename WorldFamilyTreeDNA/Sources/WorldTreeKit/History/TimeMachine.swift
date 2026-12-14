import Foundation

/// Family History Time Machine: the family at a chosen year.
public enum TimelineMode: String, CaseIterable, Sendable {
    case modern, earlyAmerican, medieval, ancient, traditional
    public var title: String {
        switch self {
        case .modern: return "Modern history"
        case .earlyAmerican: return "Early American history"
        case .medieval: return "Medieval history"
        case .ancient: return "Ancient history"
        case .traditional: return "Biblical & traditional chronology"
        }
    }
    public var range: ClosedRange<Int> {
        switch self {
        case .modern: return 1800...2026
        case .earlyAmerican: return 1600...1800
        case .medieval: return 500...1500
        case .ancient: return -3000...500
        case .traditional: return -4000...100
        }
    }
    /// Traditional chronology shows only textual/traditional records and is labelled as not documented history.
    public var isDocumentedHistory: Bool { self != .traditional }
}

/// A dated reference event (well-established history) shown alongside the family timeline.
public struct HistoricalEvent: Sendable, Identifiable {
    public var id: String { "\(year)-\(title)" }
    public var year: Int
    public var title: String
    public var region: String
    public var reference: String
}

public enum ReferenceTimeline {
    public static let events: [HistoricalEvent] = [
        .init(year: -2560, title: "Great Pyramid of Giza completed (approximate)", region: "Egypt", reference: "https://en.wikipedia.org/wiki/Great_Pyramid_of_Giza"),
        .init(year: -776, title: "First recorded ancient Olympic Games", region: "Greece", reference: "https://en.wikipedia.org/wiki/Ancient_Olympic_Games"),
        .init(year: -509, title: "Roman Republic established (traditional date)", region: "Rome", reference: "https://en.wikipedia.org/wiki/Roman_Republic"),
        .init(year: -44, title: "Assassination of Julius Caesar", region: "Rome", reference: "https://en.wikipedia.org/wiki/Assassination_of_Julius_Caesar"),
        .init(year: -27, title: "Augustus becomes first Roman emperor", region: "Rome", reference: "https://en.wikipedia.org/wiki/Augustus"),
        .init(year: 476, title: "End of the Western Roman Empire", region: "Europe", reference: "https://en.wikipedia.org/wiki/Fall_of_the_Western_Roman_Empire"),
        .init(year: 800, title: "Charlemagne crowned emperor", region: "Europe", reference: "https://en.wikipedia.org/wiki/Charlemagne"),
        .init(year: 1066, title: "Norman conquest of England", region: "England", reference: "https://en.wikipedia.org/wiki/Norman_Conquest"),
        .init(year: 1215, title: "Magna Carta sealed", region: "England", reference: "https://en.wikipedia.org/wiki/Magna_Carta"),
        .init(year: 1347, title: "Black Death reaches Europe", region: "Europe", reference: "https://en.wikipedia.org/wiki/Black_Death"),
        .init(year: 1453, title: "Fall of Constantinople", region: "Europe/Asia", reference: "https://en.wikipedia.org/wiki/Fall_of_Constantinople"),
        .init(year: 1492, title: "Columbus's first voyage to the Americas", region: "Atlantic", reference: "https://en.wikipedia.org/wiki/Voyages_of_Christopher_Columbus"),
        .init(year: 1517, title: "Protestant Reformation begins", region: "Europe", reference: "https://en.wikipedia.org/wiki/Reformation"),
        .init(year: 1607, title: "Jamestown founded", region: "North America", reference: "https://en.wikipedia.org/wiki/Jamestown,_Virginia"),
        .init(year: 1620, title: "Mayflower arrives at Plymouth", region: "North America", reference: "https://en.wikipedia.org/wiki/Mayflower"),
        .init(year: 1688, title: "Glorious Revolution", region: "England", reference: "https://en.wikipedia.org/wiki/Glorious_Revolution"),
        .init(year: 1707, title: "Acts of Union create Great Britain", region: "Britain", reference: "https://en.wikipedia.org/wiki/Acts_of_Union_1707"),
        .init(year: 1776, title: "U.S. Declaration of Independence", region: "North America", reference: "https://en.wikipedia.org/wiki/United_States_Declaration_of_Independence"),
        .init(year: 1789, title: "French Revolution begins", region: "France", reference: "https://en.wikipedia.org/wiki/French_Revolution"),
        .init(year: 1790, title: "First U.S. federal census", region: "United States", reference: "https://en.wikipedia.org/wiki/1790_United_States_census"),
        .init(year: 1815, title: "Battle of Waterloo", region: "Europe", reference: "https://en.wikipedia.org/wiki/Battle_of_Waterloo"),
        .init(year: 1841, title: "First modern UK census with names of all household members", region: "United Kingdom", reference: "https://en.wikipedia.org/wiki/1841_United_Kingdom_census"),
        .init(year: 1845, title: "Great Famine in Ireland begins", region: "Ireland", reference: "https://en.wikipedia.org/wiki/Great_Famine_(Ireland)"),
        .init(year: 1861, title: "American Civil War begins", region: "United States", reference: "https://en.wikipedia.org/wiki/American_Civil_War"),
        .init(year: 1865, title: "American Civil War ends; slavery abolished (13th Amendment)", region: "United States", reference: "https://en.wikipedia.org/wiki/Thirteenth_Amendment_to_the_United_States_Constitution"),
        .init(year: 1871, title: "Unification of Germany", region: "Germany", reference: "https://en.wikipedia.org/wiki/Unification_of_Germany"),
        .init(year: 1892, title: "Ellis Island immigration station opens", region: "United States", reference: "https://en.wikipedia.org/wiki/Ellis_Island"),
        .init(year: 1914, title: "First World War begins", region: "World", reference: "https://en.wikipedia.org/wiki/World_War_I"),
        .init(year: 1918, title: "Influenza pandemic", region: "World", reference: "https://en.wikipedia.org/wiki/1918_flu_pandemic"),
        .init(year: 1929, title: "Wall Street Crash; Great Depression", region: "World", reference: "https://en.wikipedia.org/wiki/Great_Depression"),
        .init(year: 1939, title: "Second World War begins", region: "World", reference: "https://en.wikipedia.org/wiki/World_War_II"),
        .init(year: 1945, title: "Second World War ends", region: "World", reference: "https://en.wikipedia.org/wiki/World_War_II"),
        .init(year: 1969, title: "Apollo 11 Moon landing", region: "World", reference: "https://en.wikipedia.org/wiki/Apollo_11"),
        .init(year: 1989, title: "Fall of the Berlin Wall", region: "Germany", reference: "https://en.wikipedia.org/wiki/Fall_of_the_Berlin_Wall"),
    ]
}

public struct TimeMachineSnapshot: Sendable {
    public struct Living: Sendable, Identifiable {
        public var id: String { personId }
        public var personId: String
        public var name: String
        public var age: Int?
        public var generation: Int?
        public var place: String?
        public var surname: String
    }
    public struct Happening: Sendable, Identifiable {
        public var id: String { "\(kind)-\(personId)-\(detail)" }
        public var kind: String
        public var personId: String
        public var detail: String
    }
    public var year: Int
    public var mode: TimelineMode
    public var alive: [Living]
    public var happenings: [Happening]
    public var surnames: [String: Int]
    public var places: [String: Int]
    public var generationsAlive: Int
    public var reference: [HistoricalEvent]
    public var note: String
}

public enum TimeMachine {
    /// Who was alive in `year`, what happened, and where the family lived. Only recorded dates are used:
    /// people with no birth year are left out (shown in the count note), and nobody is placed by guesswork.
    public static func snapshot(store: WorldStore, root: String?, year: Int, mode: TimelineMode, maxLifespan: Int = 100) throws -> TimeMachineSnapshot {
        let graph = try FamilyGraph.load(from: store)
        var generation: [Int: Int] = [:]
        var scope: Set<Int>
        if let root, let r = graph.node(root) {
            let a = graph.ancestors(of: r, filter: .familial).depth
            let d = graph.descendants(of: r, filter: .familial).depth
            for (k, v) in a { generation[k] = v }
            for (k, v) in d where generation[k] == nil { generation[k] = -v }
            scope = Set(a.keys).union(d.keys)
        } else {
            scope = Set(0..<graph.count)
        }
        let refTree = store.setting("fame.referenceTree")
        var alive: [TimeMachineSnapshot.Living] = []
        var happenings: [TimeMachineSnapshot.Happening] = []
        var undated = 0
        var surnames: [String: Int] = [:], places: [String: Int] = [:]
        let ids = scope.map { graph.nodes[$0].id }
        let persons = try store.persons(ids: ids)
        for p in persons where p.treeId != refTree || root == nil {
            let layerOK = mode.isDocumentedHistory ? (p.layer == .documented || p.layer == .disputed) : (p.layer == .textual || p.layer == .traditional)
            guard layerOK else { continue }
            guard let b = p.birthDate?.bestYear else { undated += 1; continue }
            let d = p.deathDate?.bestYear ?? (p.living ? Int.max : b + maxLifespan)
            if b == year { happenings.append(.init(kind: "birth", personId: p.id, detail: "\(p.displayName) born\(p.birthPlace.map { " in \($0)" } ?? "")")) }
            if p.deathDate?.bestYear == year { happenings.append(.init(kind: "death", personId: p.id, detail: "\(p.displayName) died\(p.deathPlace.map { " in \($0)" } ?? "")")) }
            if b <= year && year <= d {
                let n = graph.node(p.id)
                alive.append(.init(personId: p.id, name: p.displayName, age: year - b, generation: n.flatMap { generation[$0] },
                                   place: p.birthPlace, surname: p.surname))
                if !p.surname.isEmpty { surnames[p.surname, default: 0] += 1 }
                if let pl = p.birthPlace { places[pl, default: 0] += 1 }
            }
        }
        // Marriages and other events in that year.
        let idSet = Set(ids)
        for r in try store.db.query("SELECT person_a, person_b, start_date, start_place FROM relationships WHERE kind = 'partner' AND start_date IS NOT NULL") {
            guard idSet.contains(r.text("person_a")) || idSet.contains(r.text("person_b")),
                  GenealogyDate.parse(r.string("start_date"))?.bestYear == year,
                  let a = try store.person(r.text("person_a")), let b = try store.person(r.text("person_b")) else { continue }
            happenings.append(.init(kind: "marriage", personId: a.id, detail: "\(a.displayName) married \(b.displayName)\(r.string("start_place").map { " in \($0)" } ?? "")"))
        }
        for r in try store.db.query("SELECT person_id, type, place, detail FROM events WHERE year = ?", year) where idSet.contains(r.text("person_id")) {
            if let p = try store.person(r.text("person_id")) {
                happenings.append(.init(kind: r.text("type").lowercased(), personId: p.id, detail: "\(p.displayName): \(r.text("type").capitalized)\(r.string("place").map { " — \($0)" } ?? "")\(r.string("detail").map { " (\($0))" } ?? "")"))
            }
        }
        let gens = Set(alive.compactMap(\.generation)).count
        let ref = mode.isDocumentedHistory ? ReferenceTimeline.events.filter { abs($0.year - year) <= 10 } : []
        var note = "Ages use recorded birth years; people without a death date are assumed to have lived at most \(maxLifespan) years."
        if undated > 0 { note += " \(undated) relative(s) without a birth year are not shown." }
        if !mode.isDocumentedHistory { note = "Traditional and textual chronology — not documented history. " + note }
        return TimeMachineSnapshot(year: year, mode: mode, alive: alive.sorted { ($0.generation ?? 0, $0.name) > ($1.generation ?? 0, $1.name) },
                                   happenings: happenings, surnames: surnames, places: places, generationsAlive: gens, reference: ref, note: note)
    }
}

/// Family Migration Atlas data (coordinates are resolved by the app with the user's permission).
public struct AtlasPlace: Sendable, Identifiable, Hashable {
    public var id: String { name }
    public var name: String
    public var people: Int
    public var earliestYear: Int?
    public var latestYear: Int?
    public var surnames: [String]
}

public struct AtlasRoute: Sendable, Identifiable, Hashable {
    public var id: String { "\(personId)|\(from)|\(to)" }
    public var personId: String
    public var personName: String
    public var from: String
    public var to: String
    public var year: Int?
    public var kind: String   // "lifetime" (birth → death/residence) or "generation" (parent's birthplace → child's)
}

public enum MigrationAtlas {
    public struct Filter: Sendable {
        public var surname: String?
        public var branchRoot: String?
        public var person: String?
        public var period: ClosedRange<Int>?
        public init(surname: String? = nil, branchRoot: String? = nil, person: String? = nil, period: ClosedRange<Int>? = nil) {
            self.surname = surname; self.branchRoot = branchRoot; self.person = person; self.period = period
        }
    }

    public static func build(store: WorldStore, treeIds: [String], filter: Filter = Filter()) throws -> (places: [AtlasPlace], routes: [AtlasRoute]) {
        var persons: [Person] = []
        for t in treeIds { persons += try store.persons(treeId: t) }
        if let s = filter.surname?.normalizedForMatching, !s.isEmpty { persons = persons.filter { $0.surname.normalizedForMatching == s } }
        if let b = filter.branchRoot {
            let g = try FamilyGraph.load(from: store, treeIds: treeIds)
            let ids = ExportScope.ancestors(of: b, graph: g).union(ExportScope.descendants(of: b, graph: g))
            persons = persons.filter { ids.contains($0.id) }
        }
        if let p = filter.person { persons = persons.filter { $0.id == p } }
        if let period = filter.period { persons = persons.filter { ($0.birthDate?.bestYear).map(period.contains) ?? false } }
        let byId = Dictionary(uniqueKeysWithValues: persons.map { ($0.id, $0) })
        var agg: [String: (n: Int, lo: Int?, hi: Int?, s: Set<String>)] = [:]
        func add(_ place: String?, _ year: Int?, _ surname: String) {
            guard let place = place?.nilIfEmpty else { return }
            var a = agg[place] ?? (0, nil, nil, [])
            a.n += 1
            if let y = year { a.lo = min(a.lo ?? y, y); a.hi = max(a.hi ?? y, y) }
            if !surname.isEmpty { a.s.insert(surname) }
            agg[place] = a
        }
        var routes: [AtlasRoute] = []
        for p in persons {
            add(p.birthPlace, p.birthDate?.bestYear, p.surname)
            add(p.deathPlace, p.deathDate?.bestYear, p.surname)
            let events = try store.events(of: p.id).filter { $0.place != nil }
            for e in events { add(e.place, e.date?.bestYear, p.surname) }
            let stops = ([(p.birthPlace, p.birthDate?.bestYear)] + events.map { ($0.place, $0.date?.bestYear) } + [(p.deathPlace, p.deathDate?.bestYear)])
                .compactMap { s -> (String, Int?)? in s.0.map { ($0, s.1) } }
            for i in 0..<max(0, stops.count - 1) where stops[i].0 != stops[i + 1].0 {
                routes.append(AtlasRoute(personId: p.id, personName: p.displayName, from: stops[i].0, to: stops[i + 1].0, year: stops[i + 1].1, kind: "lifetime"))
            }
            for e in try store.parentEdges(of: p.id) {
                guard let parent = byId[e.personA], let from = parent.birthPlace, let to = p.birthPlace, from != to else { continue }
                routes.append(AtlasRoute(personId: p.id, personName: p.displayName, from: from, to: to, year: p.birthDate?.bestYear, kind: "generation"))
            }
        }
        let places = agg.map { AtlasPlace(name: $0.key, people: $0.value.n, earliestYear: $0.value.lo, latestYear: $0.value.hi, surnames: $0.value.s.sorted()) }
            .sorted { $0.people > $1.people }
        return (places, Array(Set(routes)).sorted { ($0.year ?? 0) < ($1.year ?? 0) })
    }

    // Geocoding cache (place text → coordinate and how precise the match is).
    public static func cachedCoordinate(store: WorldStore, place: String) -> (lat: Double, lon: Double, precision: String)? {
        guard let v = store.setting("geo:" + place.normalizedForMatching) else { return nil }
        let p = v.split(separator: ",")
        guard p.count >= 3, let a = Double(p[0]), let b = Double(p[1]) else { return nil }
        return (a, b, String(p[2]))
    }
    public static func cacheCoordinate(store: WorldStore, place: String, lat: Double, lon: Double, precision: String) throws {
        try store.setSetting("geo:" + place.normalizedForMatching, "\(lat),\(lon),\(precision)")
    }
}
