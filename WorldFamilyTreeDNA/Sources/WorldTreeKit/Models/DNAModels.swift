import Foundation

/// A raw-data DNA file the user imported (summary only; the genotypes stay in the encrypted vault).
public struct DNAKit: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var personId: String?
    public var vendor: String
    public var build: String
    public var snpCount: Int
    public var noCallCount: Int
    public var chromosomeCounts: [String: Int]
    public var sha256: String
    public var storedFile: String?
    public var consentRecorded: Bool
    public var isDemo: Bool
    public var importedAt: Date
    public init(id: String = WTID.make(), label: String, personId: String? = nil, vendor: String, build: String, snpCount: Int, noCallCount: Int,
                chromosomeCounts: [String: Int], sha256: String, storedFile: String? = nil, consentRecorded: Bool, isDemo: Bool = false, importedAt: Date = Date()) {
        self.id = id; self.label = label; self.personId = personId; self.vendor = vendor; self.build = build; self.snpCount = snpCount
        self.noCallCount = noCallCount; self.chromosomeCounts = chromosomeCounts; self.sha256 = sha256; self.storedFile = storedFile
        self.consentRecorded = consentRecorded; self.isDemo = isDemo; self.importedAt = importedAt
    }
}

public enum MatchSide: String, Codable, CaseIterable, Sendable {
    case maternal, paternal, both, unknown
    public var label: String { rawValue.capitalized }
}

/// A DNA match as reported by a testing company export or entered by the user.
public struct DNAMatch: Identifiable, Equatable, Sendable {
    public var id: String
    public var kitId: String?
    public var name: String
    public var sharedCM: Double
    public var segmentCount: Int?
    public var longestSegmentCM: Double?
    public var side: MatchSide
    /// The side the user has confirmed (as opposed to a cluster suggestion).
    public var sideConfirmed: Bool
    public var origin: String        // "csv-import", "manual", "kit-comparison", "demo"
    public var vendor: String?
    public var notes: String?
    /// The match's own family tree (imported GEDCOM or entered ancestors), and their node in it.
    public var treeId: String?
    public var matchPersonId: String?
    public var isDemo: Bool
    public var createdAt: Date
    public init(id: String = WTID.make(), kitId: String? = nil, name: String, sharedCM: Double, segmentCount: Int? = nil, longestSegmentCM: Double? = nil,
                side: MatchSide = .unknown, sideConfirmed: Bool = false, origin: String = "manual", vendor: String? = nil, notes: String? = nil,
                treeId: String? = nil, matchPersonId: String? = nil, isDemo: Bool = false, createdAt: Date = Date()) {
        self.id = id; self.kitId = kitId; self.name = name; self.sharedCM = sharedCM; self.segmentCount = segmentCount
        self.longestSegmentCM = longestSegmentCM; self.side = side; self.sideConfirmed = sideConfirmed; self.origin = origin; self.vendor = vendor
        self.notes = notes; self.treeId = treeId; self.matchPersonId = matchPersonId; self.isDemo = isDemo; self.createdAt = createdAt
    }
}

/// A shared (half-identical) DNA segment with a match.
public struct DNASegment: Identifiable, Equatable, Sendable {
    public var id: String
    public var matchId: String
    public var chromosome: String
    public var start: Int
    public var end: Int
    public var centimorgans: Double
    public var snps: Int?
    public init(id: String = WTID.make(), matchId: String, chromosome: String, start: Int, end: Int, centimorgans: Double, snps: Int? = nil) {
        self.id = id; self.matchId = matchId; self.chromosome = chromosome; self.start = start; self.end = end; self.centimorgans = centimorgans; self.snps = snps
    }
}
