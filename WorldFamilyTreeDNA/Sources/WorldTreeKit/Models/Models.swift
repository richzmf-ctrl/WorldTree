import Foundation

public enum Sex: String, Codable, CaseIterable, Sendable {
    case male = "M", female = "F", unknown = "U", other = "X"
    public var label: String {
        switch self { case .male: return "Male"; case .female: return "Female"; case .unknown: return "Unknown"; case .other: return "Other" }
    }
}

/// How a parent is related to a child.
public enum ParentType: String, Codable, CaseIterable, Sendable {
    case biological, adoptive, step, foster, guardian, sealing, unknown
    public var label: String { rawValue.capitalized }
    /// Edges that carry genetic inheritance. `unknown` is treated as biological for calculations
    /// but is reported as "parentage type not recorded".
    public var isGenetic: Bool { self == .biological || self == .unknown }
}

/// Evidence status of a relationship, a discovery or a path. These are categories, not probabilities.
public enum EvidenceStatus: String, Codable, CaseIterable, Sendable, Comparable {
    case verified, strong, partial, unverified, conflicting, insufficient, disproven

    public var label: String {
        switch self {
        case .verified: return "Verified documentary path"
        case .strong: return "Strongly supported hypothesis"
        case .partial: return "Partially documented"
        case .unverified: return "Unverified"
        case .conflicting: return "Conflicting evidence"
        case .insufficient: return "Insufficient records"
        case .disproven: return "Disproven"
        }
    }
    public var shortLabel: String {
        switch self {
        case .verified: return "Verified"
        case .strong: return "Strong"
        case .partial: return "Partial"
        case .unverified: return "Unverified"
        case .conflicting: return "Conflicting"
        case .insufficient: return "Insufficient"
        case .disproven: return "Disproven"
        }
    }
    /// Rank from strongest (0) to weakest; the weakest link determines a path's status.
    public var rank: Int { EvidenceStatus.allCases.firstIndex(of: self)! }
    public static func < (a: EvidenceStatus, b: EvidenceStatus) -> Bool { a.rank < b.rank }
}

/// Which kind of history a record belongs to. Only `documented` can ever count as proven biological ancestry.
public enum HistoricityLayer: String, Codable, CaseIterable, Sendable {
    case documented, disputed, textual, traditional, legendary, mythological
    public var label: String {
        switch self {
        case .documented: return "Historically documented"
        case .disputed: return "Disputed identity"
        case .textual: return "Textual genealogy"
        case .traditional: return "Religious / traditional"
        case .legendary: return "Legendary"
        case .mythological: return "Mythological"
        }
    }
}

public enum TreeKind: String, Codable, CaseIterable, Sendable {
    case personal, biological, adoptive, combined, reference, match, demo
    public var label: String {
        switch self {
        case .personal: return "Family tree"
        case .biological: return "Biological tree"
        case .adoptive: return "Adoptive tree"
        case .combined: return "Combined WorldTree"
        case .reference: return "Reference tree (research sources)"
        case .match: return "DNA match's tree"
        case .demo: return "Demonstration data"
        }
    }
}

public struct FamilyTree: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: TreeKind
    public var rootPersonId: String?
    public var createdAt: Date
    public var isDemo: Bool
    public init(id: String = WTID.make(), name: String, kind: TreeKind, rootPersonId: String? = nil, createdAt: Date = Date(), isDemo: Bool = false) {
        self.id = id; self.name = name; self.kind = kind; self.rootPersonId = rootPersonId; self.createdAt = createdAt; self.isDemo = isDemo
    }
}

public struct Person: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var treeId: String
    public var givenName: String
    public var surname: String
    public var birthSurname: String?
    public var sex: Sex
    public var birthDate: GenealogyDate?
    public var birthPlace: String?
    public var deathDate: GenealogyDate?
    public var deathPlace: String?
    /// Explicitly marked living, or presumed living (see `Privacy.isPresumedLiving`).
    public var living: Bool
    public var notes: String?
    public var gedcomXref: String?
    public var uid: String?
    /// External identifiers: "wikidata" → "Q42", "wikitree" → "Smith-123", "familysearch" → "KWZ1-ABC".
    public var externalIds: [String: String]
    public var layer: HistoricityLayer
    public var isDemo: Bool
    /// Unrecognised GEDCOM structures, preserved for export.
    public var extraGedcom: [String]
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = WTID.make(), treeId: String, givenName: String, surname: String, birthSurname: String? = nil, sex: Sex = .unknown,
                birthDate: GenealogyDate? = nil, birthPlace: String? = nil, deathDate: GenealogyDate? = nil, deathPlace: String? = nil,
                living: Bool = false, notes: String? = nil, gedcomXref: String? = nil, uid: String? = nil, externalIds: [String: String] = [:],
                layer: HistoricityLayer = .documented, isDemo: Bool = false, extraGedcom: [String] = [], createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id; self.treeId = treeId; self.givenName = givenName; self.surname = surname; self.birthSurname = birthSurname; self.sex = sex
        self.birthDate = birthDate; self.birthPlace = birthPlace; self.deathDate = deathDate; self.deathPlace = deathPlace; self.living = living
        self.notes = notes; self.gedcomXref = gedcomXref; self.uid = uid; self.externalIds = externalIds; self.layer = layer; self.isDemo = isDemo
        self.extraGedcom = extraGedcom; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    public var displayName: String {
        let n = [givenName, surname].filter { !$0.isEmpty }.joined(separator: " ")
        return n.isEmpty ? "Unnamed person" : n
    }
    public var lifespan: String {
        let b = birthDate?.display ?? ""
        let d = deathDate?.display ?? (living ? "living" : "")
        if b.isEmpty && d.isEmpty { return "" }
        return "\(b.isEmpty ? "?" : b) – \(d)"
    }
}

public enum RelationshipKind: String, Codable, Sendable { case parentChild = "parent", partner }

/// A parent→child edge or a partnership. Every relationship can carry citations (EvidenceLock).
public struct Relationship: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var treeId: String
    public var kind: RelationshipKind
    /// Parent (for parentChild) or first partner.
    public var personA: String
    /// Child (for parentChild) or second partner.
    public var personB: String
    public var parentType: ParentType
    public var status: EvidenceStatus
    public var layer: HistoricityLayer
    /// Partnership type for `.partner`: "married", "partner", "divorced", "unknown".
    public var partnerType: String?
    public var startDate: GenealogyDate?
    public var startPlace: String?
    public var endDate: GenealogyDate?
    public var notes: String?
    public var userConfirmed: Bool
    public var createdAt: Date

    public init(id: String = WTID.make(), treeId: String, kind: RelationshipKind, personA: String, personB: String, parentType: ParentType = .biological,
                status: EvidenceStatus = .unverified, layer: HistoricityLayer = .documented, partnerType: String? = nil, startDate: GenealogyDate? = nil,
                startPlace: String? = nil, endDate: GenealogyDate? = nil, notes: String? = nil, userConfirmed: Bool = false, createdAt: Date = Date()) {
        self.id = id; self.treeId = treeId; self.kind = kind; self.personA = personA; self.personB = personB; self.parentType = parentType
        self.status = status; self.layer = layer; self.partnerType = partnerType; self.startDate = startDate; self.startPlace = startPlace
        self.endDate = endDate; self.notes = notes; self.userConfirmed = userConfirmed; self.createdAt = createdAt
    }
}

/// Life events other than birth and death (census, residence, immigration, occupation, burial …).
public struct LifeEvent: Identifiable, Equatable, Sendable {
    public var id: String
    public var personId: String
    public var type: String
    public var date: GenealogyDate?
    public var place: String?
    public var detail: String?
    public init(id: String = WTID.make(), personId: String, type: String, date: GenealogyDate? = nil, place: String? = nil, detail: String? = nil) {
        self.id = id; self.personId = personId; self.type = type; self.date = date; self.place = place; self.detail = detail
    }
}

/// How much a source can be relied on. `aiGenerated` can never support a claim (EvidenceLock rule).
public enum SourceReliability: String, Codable, CaseIterable, Sendable {
    case primary, secondary, derivative, crowdSourced, userTree, aiGenerated, unknown
    public var label: String {
        switch self {
        case .primary: return "Primary record"
        case .secondary: return "Secondary source"
        case .derivative: return "Derivative / transcription"
        case .crowdSourced: return "Crowd-sourced database"
        case .userTree: return "User-contributed tree (lead only)"
        case .aiGenerated: return "AI-generated (not evidence)"
        case .unknown: return "Unknown reliability"
        }
    }
    public var canSupport: Bool { self != .aiGenerated }
}

public struct Source: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var author: String?
    public var publisher: String?
    public var url: String?
    public var recordId: String?
    public var publicationDate: String?
    public var repository: String?
    public var reliability: SourceReliability
    public var license: String?
    public var origin: String
    public var retrievedAt: Date?
    public var gedcomXref: String?
    public var createdAt: Date
    public init(id: String = WTID.make(), title: String, author: String? = nil, publisher: String? = nil, url: String? = nil, recordId: String? = nil,
                publicationDate: String? = nil, repository: String? = nil, reliability: SourceReliability = .unknown, license: String? = nil,
                origin: String = "manual", retrievedAt: Date? = nil, gedcomXref: String? = nil, createdAt: Date = Date()) {
        self.id = id; self.title = title; self.author = author; self.publisher = publisher; self.url = url; self.recordId = recordId
        self.publicationDate = publicationDate; self.repository = repository; self.reliability = reliability; self.license = license
        self.origin = origin; self.retrievedAt = retrievedAt; self.gedcomXref = gedcomXref; self.createdAt = createdAt
    }
}

public enum SubjectType: String, Codable, Sendable { case person, relationship, event, famous, match, media }

/// Links a source to a claim. `supports == false` means the source contradicts the claim.
public struct Citation: Identifiable, Equatable, Sendable {
    public var id: String
    public var sourceId: String
    public var subjectType: SubjectType
    public var subjectId: String
    public var page: String?
    public var excerpt: String?
    public var supports: Bool
    public var note: String?
    public var createdAt: Date
    public init(id: String = WTID.make(), sourceId: String, subjectType: SubjectType, subjectId: String, page: String? = nil, excerpt: String? = nil,
                supports: Bool = true, note: String? = nil, createdAt: Date = Date()) {
        self.id = id; self.sourceId = sourceId; self.subjectType = subjectType; self.subjectId = subjectId; self.page = page
        self.excerpt = excerpt; self.supports = supports; self.note = note; self.createdAt = createdAt
    }
}

public struct EvidenceFlag: Identifiable, Equatable, Sendable {
    public enum Severity: String, Codable, Sendable { case impossible, error, warning, info }
    public var id: String
    public var code: String
    public var severity: Severity
    public var subjectType: SubjectType
    public var subjectId: String
    public var message: String
    public var relatedIds: [String]
    public init(id: String = WTID.make(), code: String, severity: Severity, subjectType: SubjectType, subjectId: String, message: String, relatedIds: [String] = []) {
        self.id = id; self.code = code; self.severity = severity; self.subjectType = subjectType; self.subjectId = subjectId
        self.message = message; self.relatedIds = relatedIds
    }
}

public struct MediaItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var personId: String?
    public var kind: String          // photo, birthCertificate, deathCertificate, marriageCertificate, census, immigration, letter, newspaper, story, dnaFile, gedcom, note
    public var title: String
    public var storedFile: String?   // file name inside the encrypted vault directory
    public var originalName: String?
    public var sha256: String?
    public var ocrText: String?
    public var provenance: String?
    public var createdAt: Date
    public init(id: String = WTID.make(), personId: String? = nil, kind: String, title: String, storedFile: String? = nil, originalName: String? = nil,
                sha256: String? = nil, ocrText: String? = nil, provenance: String? = nil, createdAt: Date = Date()) {
        self.id = id; self.personId = personId; self.kind = kind; self.title = title; self.storedFile = storedFile; self.originalName = originalName
        self.sha256 = sha256; self.ocrText = ocrText; self.provenance = provenance; self.createdAt = createdAt
    }
}

/// A proposed identity link: two person records that may describe the same historical individual.
public struct IdentityLink: Identifiable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case proposed, confirmed, rejected }
    public var id: String
    public var personA: String
    public var personB: String
    public var score: Int
    public var state: State
    public var rationale: String
    public var createdAt: Date
    public init(id: String = WTID.make(), personA: String, personB: String, score: Int, state: State = .proposed, rationale: String, createdAt: Date = Date()) {
        self.id = id; self.personA = personA; self.personB = personB; self.score = score; self.state = state; self.rationale = rationale; self.createdAt = createdAt
    }
}

/// A research candidate kept out of the verified tree until the user accepts it (Ancestor Recovery workspace).
public struct ResearchCandidate: Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case person, parentLink, merge, recordLead, extractedFact }
    public enum State: String, Codable, Sendable { case pending, accepted, rejected }
    public var id: String
    public var kind: Kind
    public var state: State
    public var subjectId: String?
    public var title: String
    public var rationale: String
    public var payload: [String: String]
    public var sourceId: String?
    public var createdAt: Date
    public init(id: String = WTID.make(), kind: Kind, state: State = .pending, subjectId: String? = nil, title: String, rationale: String,
                payload: [String: String] = [:], sourceId: String? = nil, createdAt: Date = Date()) {
        self.id = id; self.kind = kind; self.state = state; self.subjectId = subjectId; self.title = title; self.rationale = rationale
        self.payload = payload; self.sourceId = sourceId; self.createdAt = createdAt
    }
}
