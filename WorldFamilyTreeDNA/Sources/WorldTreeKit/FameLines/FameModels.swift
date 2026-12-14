import Foundation

/// The specialised FameLines engines. They share one genealogy engine and differ only in which people they index.
public enum FameEngine: String, CaseIterable, Sendable, Codable {
    case royal, hollywood, president, ancient, biblical, dynasty, general
    public var title: String {
        switch self {
        case .royal: return "RoyalLines"
        case .hollywood: return "HollywoodLines"
        case .president: return "PresidentLines"
        case .ancient: return "AncientLines"
        case .biblical: return "BiblicalLines"
        case .dynasty: return "DynastyLines"
        case .general: return "FameLines"
        }
    }
    public var subtitle: String {
        switch self {
        case .royal: return "Monarchs, royal houses and medieval nobility"
        case .hollywood: return "Actors, musicians and entertainment collections"
        case .president: return "Presidents, prime ministers and political leaders"
        case .ancient: return "Egypt, Rome, Greece, Mesopotamia — documented and legendary kept apart"
        case .biblical: return "Textual genealogies and traditions — never presented as proven ancestry"
        case .dynasty: return "Political dynasties and historic family networks"
        case .general: return "Scientists, authors, athletes, explorers and other public figures"
        }
    }
    public var symbol: String {
        switch self {
        case .royal: return "crown"
        case .hollywood: return "film"
        case .president: return "building.columns"
        case .ancient: return "scroll"
        case .biblical: return "book.closed"
        case .dynasty: return "person.3.sequence"
        case .general: return "star"
        }
    }
}

public struct FamousPerson: Identifiable, Equatable, Sendable {
    public var id: String
    public var personId: String
    public var name: String
    public var wikidataId: String?
    public var birth: String?
    public var death: String?
    public var era: String?
    public var nationality: String?
    public var profession: String?
    public var categories: [String]
    public var description: String?
    /// indexed → ancestry researched (partial/expanded) → exhausted (no further documented parents found).
    public var researchStatus: String
    public var ancestorsFound: Int
    public var lastResearched: Date?
    public var portraitURL: String?
    public var portraitLicense: String?
    public var layer: HistoricityLayer
    public var isDemo: Bool
    public init(id: String = WTID.make(), personId: String, name: String, wikidataId: String? = nil, birth: String? = nil, death: String? = nil,
                era: String? = nil, nationality: String? = nil, profession: String? = nil, categories: [String] = [], description: String? = nil,
                researchStatus: String = "indexed", ancestorsFound: Int = 0, lastResearched: Date? = nil, portraitURL: String? = nil,
                portraitLicense: String? = nil, layer: HistoricityLayer = .documented, isDemo: Bool = false) {
        self.id = id; self.personId = personId; self.name = name; self.wikidataId = wikidataId; self.birth = birth; self.death = death
        self.era = era; self.nationality = nationality; self.profession = profession; self.categories = categories; self.description = description
        self.researchStatus = researchStatus; self.ancestorsFound = ancestorsFound; self.lastResearched = lastResearched
        self.portraitURL = portraitURL; self.portraitLicense = portraitLicense; self.layer = layer; self.isDemo = isDemo
    }

    /// Historical era from a birth year.
    public static func era(forYear y: Int?) -> String? {
        guard let y else { return nil }
        switch y {
        case ..<(-3000): return "Prehistory"
        case (-3000)..<(-500): return "Ancient (Bronze & Iron Age)"
        case (-500)..<500: return "Classical antiquity"
        case 500..<1500: return "Medieval"
        case 1500..<1800: return "Early modern"
        case 1800..<1900: return "19th century"
        case 1900..<2000: return "20th century"
        default: return "21st century"
        }
    }
}

public struct FameCollection: Identifiable, Equatable, Sendable {
    /// How a collection is filled from Wikidata.
    public enum Kind: String, Codable, Sendable {
        case position          // holders of a position (P39)
        case occupation        // people with an occupation (P106), most-linked first
        case castOfSeries      // cast (P161) of works in a series/franchise (P179/P361)
        case castOfWork        // cast (P161) of one work
        case family            // members of a family / royal house (P53)
        case award             // recipients of an award (P166)
        case presentInWork     // characters present in a work (P1441) — textual/traditional figures
        case narrative         // figures from a narrative universe (P1080) — mythology
        case manual            // added by the user
    }
    public var id: String
    public var name: String
    public var engine: FameEngine
    public var kind: Kind
    /// "label" (item to resolve), "hint" (description filter), "qid" once resolved, "bornBefore" (year), "layer".
    public var query: [String: String]
    public var builtin: Bool
    public var lastIndexed: Date?
    public var memberCount: Int
    public init(id: String = WTID.make(), name: String, engine: FameEngine, kind: Kind, query: [String: String], builtin: Bool = false,
                lastIndexed: Date? = nil, memberCount: Int = 0) {
        self.id = id; self.name = name; self.engine = engine; self.kind = kind; self.query = query; self.builtin = builtin
        self.lastIndexed = lastIndexed; self.memberCount = memberCount
    }
}

/// Outcome of comparing the user's tree with one famous person.
public enum FameVerdict: String, Codable, Sendable {
    case related          // documented biological path (status tells how well supported)
    case potential        // path exists only through an identity link the user has not confirmed
    case nonHistorical    // path uses legendary / mythological / textual / traditional links only
    case adoptive         // adoptive family connection
    case marriage         // relationship through marriage, not biological
    case none             // no documented connection found
    public var label: String {
        switch self {
        case .related: return "Documented relationship"
        case .potential: return "Potential connection requiring additional research"
        case .nonHistorical: return "Traditional or legendary connection — not proven ancestry"
        case .adoptive: return "Adoptive family connection"
        case .marriage: return "Relationship through marriage"
        case .none: return "No documented connection found"
        }
    }
}

public struct FameResult: Sendable, Identifiable {
    public var id: String { famousId }
    public var famousId: String
    public var rootPersonId: String
    public var verdict: FameVerdict
    public var status: EvidenceStatus
    public var label: String
    public var commonAncestorIds: [String]
    public var generationsRoot: Int?
    public var generationsFamous: Int?
    public var paths: [KinshipPath]
    public var missingEvidence: [String]
    public var computedAt: Date
}

public struct FameHypothesis: Identifiable, Sendable {
    public var id: String
    public var famousId: String
    public var claim: String
    public var claimedAncestorId: String?
    public var status: EvidenceStatus
    public var evaluation: String
    public var createdAt: Date
    public var evaluatedAt: Date?
}

public struct FameCoverage: Sendable {
    public struct Row: Sendable, Identifiable {
        public var id: String { engine.rawValue }
        public var engine: FameEngine
        public var indexed: Int
        public var ancestryResearched: Int
        public var compared: Int
        public var connections: Int
    }
    public var rows: [Row]
    public var totalIndexed: Int
    public var collections: Int
    /// A plain statement that coverage is incomplete.
    public var statement: String
}
