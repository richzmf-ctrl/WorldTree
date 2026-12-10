import Foundation

// Codable mirrors of the headquarters API (camelCase JSON). Field names match WorldTree.Server/HqServer.cs.

struct Health: Codable { let name: String; let version: String; let heartbeat: String?; let researchPaused: Bool; let workers: Int }
struct PairResponse: Codable { let token: String; let sessionId: String; let accessLevel: String; let rootPersonId: String? }

struct PersonDTO: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let givenName: String?
    let surname: String?
    let sex: String
    let birthDate: String?
    let birthPlace: String?
    let deathDate: String?
    let deathPlace: String?
    let birthYear: Int?
    let deathYear: Int?
    let isLiving: Bool
    let category: String
    let layer: String
    let visibility: String
    let occupation: String?
    let summary: String?
    let isTestFixture: Bool
    let alternateNames: [String]
    let externalIds: [String: String]

    var years: String {
        switch (birthYear, deathYear) {
        case (nil, nil): return isLiving ? "living" : ""
        case let (b?, nil): return isLiving ? "b. \(Fmt.year(b))" : "\(Fmt.year(b))–?"
        case let (nil, d?): return "d. \(Fmt.year(d))"
        case let (b?, d?): return "\(Fmt.year(b))–\(Fmt.year(d))"
        }
    }
}

enum Fmt {
    static func year(_ y: Int) -> String { y < 0 ? "\(-y) BC" : "\(y)" }
}

struct SourceRef: Codable, Hashable { let title: String?; let url: String?; let kind: String? }
struct RelView: Codable, Identifiable, Hashable {
    let id: String; let type: String; let category: String; let status: String; let layer: String
    let detail: String?; let startDate: String?; let endDate: String?
    let direction: String; let otherId: String; let otherName: String?; let label: String
    let sources: [SourceRef]; let independentSources: Int
}
struct ParticipationDTO: Codable, Identifiable, Hashable { let id: String; let kind: String; let name: String; let role: String? }
struct EvidenceDTO: Codable, Identifiable, Hashable { let id: String; let claim: String; let quote: String?; let extractedBy: String; let status: String }
struct PersonDetail: Codable { let person: PersonDTO; let relationships: [RelView]; let participations: [ParticipationDTO]; let evidence: [EvidenceDTO] }

struct ChainStep: Codable, Hashable { let personId: String; let name: String; let edgeId: String?; let edgeType: String?; let edgeStatus: String?; let stepLabel: String? }
struct KinshipFinding: Codable, Hashable {
    let kind: String; let label: String; let generationsUp: Int?; let generationsDown: Int?
    let commonAncestorIds: [String]; let commonAncestorNames: [String]; let chain: [ChainStep]; let provisional: Bool; let notes: [String]
}
struct RelationshipResult: Codable { let perspectiveId: String; let perspectiveName: String; let targetId: String; let targetName: String; let found: Bool; let summary: String; let findings: [KinshipFinding] }

struct PathLink: Codable, Hashable { let fromId: String; let toId: String; let kind: String; let type: String; let category: String; let label: String; let status: String }
struct ConnectionPath: Codable, Hashable { let steps: Int; let personIds: [String]; let names: [String]; let links: [PathLink]; let classification: String; let containsUnverified: Bool }
struct PathFinderResult: Codable { let fromId: String; let toId: String; let mode: String; let found: Bool; let message: String; let paths: [ConnectionPath] }

struct FamousRelative: Codable, Hashable, Identifiable {
    var id: String { personId }
    let personId: String; let name: String; let category: String; let occupation: String?
    let birthYear: Int?; let deathYear: Int?; let relationship: String; let generationsDownFromAncestor: Int
    let throughAncestorCouple: Bool; let half: Bool; let lineFromAncestor: [ChainStep]; let provisional: Bool; let layer: String
}
struct FameLineAncestor: Codable, Hashable, Identifiable {
    var id: String { ancestorId }
    let ancestorId: String; let ancestorName: String; let spouseId: String?; let spouseName: String?
    let generation: Int; let ancestorLabel: String; let isFamousAncestor: Bool
    let lineFromRoot: [ChainStep]; let lineProvisional: Bool; let famousRelatives: [FamousRelative]
}
struct FrontierPerson: Codable, Hashable, Identifiable { let id: String; let name: String; let generation: Int }
struct FameLinesResponse: Codable {
    let rootId: String; let rootName: String; let ancestorsExplored: Int; let deepestGeneration: Int
    let descendantsScanned: Int; let famousCount: Int; let lines: [FameLineAncestor]; let frontier: [FrontierPerson]
}

struct GraphNode: Codable, Hashable, Identifiable {
    let id: String; let name: String; let sex: String; let category: String; let layer: String
    let birthYear: Int?; let deathYear: Int?; let generation: Int; let isEntity: Bool; let entityKind: String?
}
struct GraphLink: Codable, Hashable { let from: String; let to: String; let type: String; let category: String; let status: String; let label: String? }
struct GraphView: Codable { let focusId: String; let nodes: [GraphNode]; let links: [GraphLink]; let truncated: Bool }

struct StatsResponse: Codable { let stats: [String: Int]; let workers: Int; let tasksCompletedThisSession: Int; let researchPaused: Bool; let heartbeat: String? }
struct ActivityEvent: Codable, Identifiable, Hashable { let id: Int; let ts: String; let department: String; let kind: String; let message: String; let ref: String? }

struct HardwareProfile: Codable { let os: String; let logicalCores: Int; let totalRamGb: Double; let gpuName: String?; let gpuVramGb: Double?; let cudaCapable: Bool; let diskFreeGb: Double; let diskTotalGb: Double }
struct SystemMetrics: Codable { let cpuPercent: Double; let ramUsedGb: Double; let ramTotalGb: Double; let gpuPercent: Double?; let gpuMemUsedGb: Double?; let diskFreeGb: Double; let processRamMb: Double; let ts: String }
struct PerformancePreset: Codable { let name: String; let workers: Int; let reasoningModel: String; let visionModel: String; let whisperModel: String; let videoFrameSampleSeconds: Int; let notes: String }
struct SystemResponse: Codable { let hardware: HardwareProfile; let metrics: SystemMetrics; let preset: PerformancePreset; let benchmark: String? }

struct ResearchRun: Codable, Identifiable, Hashable {
    let id: String; let title: String; let mode: String; let rootSubject: String; let maxDepth: Int; let maxPeople: Int; let status: String
    let peopleAdded: Int; let relationshipsAdded: Int; let tasksDone: Int; let pending: Int; let running: Int; let failed: Int
    let stopReason: String?; let startedAt: String; let finishedAt: String?; let requestedBy: String
}
struct ResearchTask: Codable, Identifiable, Hashable { let id: String; let runId: String; let kind: String; let subject: String; let depth: Int; let status: String; let attempts: Int; let error: String?; let result: String?; let updatedAt: String }
struct ResearchRunSpec: Codable {
    var title: String; var mode: String; var rootPersonId: String?; var rootWikidataKey: String?; var rootName: String?
    var maxDepth: Int; var maxPeople: Int; var timeLimitMinutes: Int
}

struct RelationshipDTO: Codable, Hashable { let id: String; let fromId: String; let toId: String; let type: String; let category: String; let status: String; let layer: String; let confidence: Double; let detail: String? }
struct SourceDTO: Codable, Hashable { let id: String; let title: String; let url: String?; let kind: String; let citation: String? }
struct Finding: Codable, Identifiable, Hashable {
    var id: String { relationship.id }
    let relationship: RelationshipDTO; let fromName: String; let toName: String; let independentSources: Int; let sources: [SourceDTO]; let evidence: [EvidenceDTO]
}
struct IdentityCandidate: Codable, Identifiable, Hashable { let id: String; let aId: String; let bId: String; let aName: String; let bName: String; let score: Double; let classification: String; let reasons: [String]; let status: String }
struct MergeRecord: Codable, Identifiable, Hashable { let id: String; let survivorId: String; let mergedId: String; let mergedAt: String; let reversedAt: String?; let survivorName: String?; let mergedName: String? }
struct Contradiction: Codable, Hashable { let kind: String; let personId: String; let personName: String; let detail: String }

struct JarvisStep: Codable, Hashable { let department: String; let action: String; let detail: String }
struct JarvisReply: Codable { let answer: String; let intent: String; let plan: [JarvisStep]; let usedLanguageModel: Bool }
struct Department: Codable, Identifiable, Hashable { var id: String { code }; let code: String; let name: String; let role: String; let tools: [String] }
struct SkillDTO: Codable, Identifiable, Hashable {
    let id: String; let name: String; let version: String; let description: String; let permissions: [String]; let dependencies: [String]
    let testResults: String?; let securityStatus: String; let compatibility: String; let installStatus: String; let origin: String; let errorCount: Int; let createdAt: String?
}
struct DevLogEntry: Codable, Hashable { let ts: String; let kind: String; let title: String; let detail: String? }
struct PerspectiveResponse: Codable { let perspectiveId: String?; let perspectiveName: String?; let rootPersonId: String? }
struct RunCreated: Codable { let runId: String }
struct PausedResponse: Codable { let paused: Bool }
struct MergeCreated: Codable { let mergeId: String }

/// Message pushed over /api/live (WebSocket).
struct LiveMessage: Codable {
    let type: String
    let event: ActivityEvent?
    let paused: Bool?
    let stats: [String: Int]?
}
