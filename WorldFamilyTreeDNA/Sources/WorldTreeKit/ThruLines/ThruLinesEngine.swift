import Foundation

/// How strongly a ThruLines suggestion is supported. These tiers are kept strictly apart:
/// a paper trail is never described as DNA-confirmed.
public enum ThruLinesTier: String, Sendable, Codable {
    /// The trees connect and the documented links are strong/verified on both sides, and the shared cM fits.
    case documentedAndDNAConsistent
    /// Close relationship (≤ 6 meioses) whose cM fits: DNA reliably reflects relationships this close.
    case geneticallySupported
    /// The trees suggest a connection and the cM fits, but DNA at this distance cannot single out this relationship.
    case dnaConsistentPaperTrail
    /// The trees suggest a connection, but the shared cM is outside the model range for it.
    case inconsistentWithDNA

    public var label: String {
        switch self {
        case .documentedAndDNAConsistent: return "Genealogically documented · DNA consistent"
        case .geneticallySupported: return "Genetically supported (close relationship)"
        case .dnaConsistentPaperTrail: return "Paper-trail hypothesis · DNA consistent, not confirming"
        case .inconsistentWithDNA: return "Paper-trail hypothesis · shared DNA does not fit"
        }
    }
}

public struct ThruLinesSuggestion: Identifiable, Sendable {
    public var id: String { "\(userAncestorId)|\(matchAncestorId)" }
    public var userAncestorId: String
    public var matchAncestorId: String
    public var ancestorName: String
    public var generationsUser: Int
    public var generationsMatch: Int
    public var fullRelationship: Bool
    /// What the match is to the user, if the hypothesis is right.
    public var relationshipLabel: String
    public var dnaCompatible: Bool
    public var modelRange: ClosedRange<Double>
    public var modelMean: Double
    /// How the two ancestor records were matched: "same record", "confirmed identity link" or a scored comparison.
    public var identityBasis: String
    public var identityScore: Int
    public var userPath: [String]
    public var matchPath: [String]
    public var userPathStatus: EvidenceStatus
    public var matchPathStatus: EvidenceStatus
    public var tier: ThruLinesTier
    public var notes: [String]
}

public struct ThruLinesReport: Sendable {
    public var match: DNAMatch
    public var estimates: [RelationshipEstimate]
    public var suggestions: [ThruLinesSuggestion]
    /// Where research could connect the trees when no common ancestor is found yet.
    public var researchGaps: [String]
    public var searchedGenerations: Int?
    public var message: String
}

/// ThruLines AI: finds potential common ancestors between the user's tree and a DNA match's tree,
/// builds both lines of descent and checks the relationship against the shared cM.
public struct ThruLinesEngine {
    let store: WorldStore
    public init(store: WorldStore) { self.store = store }

    /// - Parameter deep: when true there is no generation limit; otherwise the search stops two generations beyond the
    ///   most distant relationship the shared cM allows.
    public func analyse(matchId: String, rootPersonId: String, deep: Bool = false) throws -> ThruLinesReport {
        guard let match = try store.match(matchId) else { throw StoreError.notFound("DNA match \(matchId)") }
        let estimates = RelationshipEstimator.estimate(sharedCM: match.sharedCM, maxResults: 12)
        let limit: Int? = deep ? nil : (estimates.filter(\.withinRange).map { max($0.model.generationsA, $0.model.generationsB) }.max() ?? 6) + 2
        guard let mp = match.matchPersonId, match.treeId != nil else {
            return ThruLinesReport(match: match, estimates: estimates, suggestions: [], researchGaps: [],
                                   searchedGenerations: limit,
                                   message: "This match has no family tree linked yet. Import the tree they shared with you (GEDCOM) or enter their known ancestors, then link the match to their own profile in it.")
        }
        let graph = try FamilyGraph.load(from: store)
        guard let ru = graph.node(rootPersonId), let rm = graph.node(mp) else { throw StoreError.notFound("root or match person") }
        let filter = FamilyGraph.EdgeFilter.biological
        let A = graph.ancestors(of: ru, filter: filter, maxDepth: limit ?? .max)
        let B = graph.ancestors(of: rm, filter: filter, maxDepth: limit ?? .max)

        var pairs: [(u: Int, m: Int, basis: String, score: Int)] = []
        // 1) Nodes shared by both ancestries (same record, or records joined by a confirmed identity link).
        let sharedNodes = Set(A.depth.keys).intersection(B.depth.keys).subtracting([ru, rm])
        let lowestShared = sharedNodes.filter { c in !graph.children[c].contains { filter.allows($0) && sharedNodes.contains($0.other) } }
        for c in lowestShared {
            let basis = graph.members[c].count > 1 ? "confirmed identity link" : "same record"
            pairs.append((c, c, basis, IdentityMatcher.strongThreshold))
        }
        // 2) Different records that may be the same ancestor (scored; blocked by Soundex of surname).
        let userAnc = Array(A.depth.keys.filter { $0 != ru && !sharedNodes.contains($0) })
        let matchAnc = Array(B.depth.keys.filter { $0 != rm && !sharedNodes.contains($0) })
        let personsU = Dictionary(uniqueKeysWithValues: try store.persons(ids: userAnc.map { graph.nodes[$0].id }).map { ($0.id, $0) })
        let personsM = Dictionary(uniqueKeysWithValues: try store.persons(ids: matchAnc.map { graph.nodes[$0].id }).map { ($0.id, $0) })
        var block: [String: [Int]] = [:]
        for m in matchAnc { if let p = personsM[graph.nodes[m].id] { block[Similarity.soundex(p.surname), default: []].append(m) } }
        for u in userAnc {
            guard let pu = personsU[graph.nodes[u].id] else { continue }
            for m in block[Similarity.soundex(pu.surname)] ?? [] {
                guard let pm = personsM[graph.nodes[m].id] else { continue }
                let s = IdentityMatcher.score(pu, pm)
                if s.points >= IdentityMatcher.possibleThreshold {
                    pairs.append((u, m, "record comparison: " + s.reasons.joined(separator: ", ") + (s.contradictions.isEmpty ? "" : "; against: " + s.contradictions.joined(separator: ", ")), s.points))
                }
            }
        }
        // Keep only the lowest pairs: drop a pair if a child on both lines is also paired.
        let pairSet = Set(pairs.map { "\($0.u)|\($0.m)" })
        pairs = pairs.filter { p in
            !graph.children[p.u].contains { cu in filter.allows(cu) && A.depth[cu.other] != nil &&
                graph.children[p.m].contains { cm in filter.allows(cm) && B.depth[cm.other] != nil && pairSet.contains("\(cu.other)|\(cm.other)") } }
        }

        var suggestions: [ThruLinesSuggestion] = []
        var usedAsPartner = Set<String>()
        for p in pairs.sorted(by: { (A.depth[$0.u]! + B.depth[$0.m]!, -$0.score) < (A.depth[$1.u]! + B.depth[$1.m]!, -$1.score) }) {
            if usedAsPartner.contains("\(p.u)|\(p.m)") { continue }
            let du = A.depth[p.u]!, dm = B.depth[p.m]!
            // Full relationship when the ancestor's partner on the user's line is also paired with the partner on the match's line.
            var full = false
            if let cu = A.via[p.u], let cm = B.via[p.m] {
                let partnersU = graph.parents[cu].filter { $0.other != p.u && filter.allows($0) }.map(\.other)
                let partnersM = graph.parents[cm].filter { $0.other != p.m && filter.allows($0) }.map(\.other)
                for x in partnersU { for y in partnersM where pairSet.contains("\(x)|\(y)") { full = true; usedAsPartner.insert("\(x)|\(y)") } }
            }
            let compat = RelationshipEstimator.isCompatible(sharedCM: match.sharedCM, generationsA: du, generationsB: dm, full: full)
            let pathU = lineage(from: ru, to: p.u, via: A.via, graph: graph)
            let pathM = lineage(from: rm, to: p.m, via: B.via, graph: graph)
            let stU = pathStatus(pathU, graph: graph, filter: filter)
            let stM = pathStatus(pathM, graph: graph, filter: filter)
            let documented = [EvidenceStatus.verified, .strong].contains(stU) && [EvidenceStatus.verified, .strong].contains(stM) && p.score >= IdentityMatcher.strongThreshold
            let tier: ThruLinesTier = !compat.compatible ? .inconsistentWithDNA
                : documented ? .documentedAndDNAConsistent
                : du + dm <= 6 ? .geneticallySupported : .dnaConsistentPaperTrail
            var notes: [String] = []
            if !full { notes.append("Only one common ancestor was matched; if their partner is also shared this would be a full (not half) relationship.") }
            if du + dm >= 12 { notes.append("At this distance most true relatives share no detectable DNA, so a DNA match cannot confirm this particular path.") }
            if !compat.compatible { notes.append(String(format: "%.0f cM is outside the model range %.0f–%.0f cM for this relationship.", match.sharedCM, compat.range.lowerBound, compat.range.upperBound)) }
            if stU > .strong || stM > .strong { notes.append("Some links on the lines of descent are not yet supported by records; see Evidence Center.") }
            suggestions.append(ThruLinesSuggestion(
                userAncestorId: graph.nodes[p.u].id, matchAncestorId: graph.nodes[p.m].id, ancestorName: graph.nodes[p.u].name,
                generationsUser: du, generationsMatch: dm, fullRelationship: full,
                relationshipLabel: Kinship.label(generationsA: du, generationsB: dm, sexB: .unknown, half: !full),
                dnaCompatible: compat.compatible, modelRange: compat.range, modelMean: compat.mean, identityBasis: p.basis, identityScore: p.score,
                userPath: pathU.map { graph.nodes[$0].id }, matchPath: pathM.map { graph.nodes[$0].id },
                userPathStatus: stU, matchPathStatus: stM, tier: tier, notes: notes))
        }
        let order: [ThruLinesTier] = [.documentedAndDNAConsistent, .geneticallySupported, .dnaConsistentPaperTrail, .inconsistentWithDNA]
        suggestions.sort { (order.firstIndex(of: $0.tier)!, $0.generationsUser + $0.generationsMatch) < (order.firstIndex(of: $1.tier)!, $1.generationsUser + $1.generationsMatch) }

        var gaps: [String] = []
        if suggestions.isEmpty {
            let maxG = limit ?? 12
            for (side, start, D) in [("your", ru, A), ("the match's", rm, B)] {
                let missing = D.depth.filter { $0.value < maxG && graph.parents[$0.key].filter { filter.allows($0) }.count < 2 }
                    .sorted { $0.value < $1.value }.prefix(6)
                for (n, d) in missing where n != start || d == 0 {
                    gaps.append("\(side.capitalized) line: \(graph.nodes[n].name) (generation \(d)) has \(graph.parents[n].filter { filter.allows($0) }.count) documented parent(s).")
                }
            }
        }
        let msg = suggestions.isEmpty
            ? "No common ancestor was found within \(limit.map { "\($0) generations" } ?? "the documented trees"). Extending either tree at the gaps below may reveal the connection."
            : "\(suggestions.count) potential common-ancestor path(s) found. Paper-trail paths are hypotheses until records support every link."
        return ThruLinesReport(match: match, estimates: estimates, suggestions: suggestions, researchGaps: gaps, searchedGenerations: limit, message: msg)
    }

    func lineage(from start: Int, to ancestor: Int, via: [Int: Int], graph: FamilyGraph) -> [Int] {
        var seq = [ancestor]
        var cur = ancestor
        while cur != start, let n = via[cur] { seq.append(n); cur = n }
        return seq.reversed()
    }

    func pathStatus(_ path: [Int], graph: FamilyGraph, filter: FamilyGraph.EdgeFilter) -> EvidenceStatus {
        var worst = EvidenceStatus.verified
        for i in 0..<max(0, path.count - 1) {
            if let e = graph.edge(parent: path[i + 1], child: path[i], filter: filter) { worst = max(worst, e.status) }
        }
        return path.count <= 1 ? .verified : worst
    }
}
