import Foundation

/// One way two people are connected through common ancestry.
public struct KinshipPath: Equatable, Sendable, Codable {
    /// The lowest common ancestor(s) of this path (two when the path runs through a couple → "full" relationship).
    public var commonAncestorIds: [String]
    /// Generations from A up to the common ancestor, and from B up to it.
    public var generationsA: Int
    public var generationsB: Int
    public var isHalf: Bool
    /// True when only one common ancestor is known but a child of that ancestor on the path has an unrecorded
    /// second parent, so full vs half cannot be decided from the tree. The label then omits "half-".
    public var halfUndetermined: Bool = false
    /// What B is to A ("3rd cousin twice removed", "great-grandmother", …).
    public var label: String
    /// Person ids from A up to the common ancestor and down to B.
    public var personIds: [String]
    public var relationshipIds: [String]
    /// The weakest evidence status among the path's links.
    public var status: EvidenceStatus
    /// Non-documented history layers the path passes through (legendary, mythological …).
    public var layers: [HistoricityLayer]
    /// True when the path joins two records only through an identity link that the user has not confirmed.
    public var usesProvisionalIdentity: Bool
    public var parentTypes: [ParentType]

    public var cousinDegree: Int? { min(generationsA, generationsB) >= 2 ? min(generationsA, generationsB) - 1 : nil }
    public var removal: Int { abs(generationsA - generationsB) }
    public var meioses: Int { generationsA + generationsB }
    public var isDocumentedHistory: Bool { layers.isEmpty }
}

public struct RelationshipResult: Equatable, Sendable {
    public enum Kind: String, Sendable { case same, blood, adoptive, marriage, none }
    public var kind: Kind
    /// What B is to A.
    public var label: String
    public var primary: KinshipPath?
    /// Further independent paths (pedigree collapse, double cousins, multiple descents).
    public var alternatives: [KinshipPath]
    /// For marriage connections: the explanation chain ("spouse of your 2nd cousin").
    public var marriageVia: String?

    public var allPaths: [KinshipPath] { (primary.map { [$0] } ?? []) + alternatives }
}

/// Relationship mathematics: lowest common ancestors, cousin degree and removal, half/full,
/// adoptive and marriage connections — with no generation limit.
public struct RelationshipEngine {
    public let graph: FamilyGraph
    public init(graph: FamilyGraph) { self.graph = graph }

    // MARK: Public API

    public func relationship(from a: String, to b: String, includeMarriage: Bool = true) -> RelationshipResult {
        guard let ia = graph.node(a), let ib = graph.node(b) else {
            return RelationshipResult(kind: .none, label: "Not in the same knowledge graph", primary: nil, alternatives: [])
        }
        return relationship(ia, ib, includeMarriage: includeMarriage)
    }

    public func relationship(_ ia: Int, _ ib: Int, includeMarriage: Bool = true,
                             precomputedA: (depth: [Int: Int], via: [Int: Int])? = nil) -> RelationshipResult {
        if ia == ib { return RelationshipResult(kind: .same, label: "Same person", primary: nil, alternatives: []) }
        let bio = kinshipPaths(ia, ib, filter: .biological, precomputedA: precomputedA)
        if let first = bio.first {
            return RelationshipResult(kind: .blood, label: first.label, primary: first, alternatives: Array(bio.dropFirst()))
        }
        let fam = kinshipPaths(ia, ib, filter: .familial)
        if let first = fam.first {
            var p = first
            p.label = "adoptive " + p.label
            let alts = fam.dropFirst().map { q -> KinshipPath in var q = q; q.label = "adoptive " + q.label; return q }
            return RelationshipResult(kind: .adoptive, label: p.label, primary: p, alternatives: Array(alts))
        }
        if includeMarriage, let m = marriageConnection(ia, ib) { return m }
        return RelationshipResult(kind: .none, label: "No documented relationship found", primary: nil, alternatives: [])
    }

    /// All common-ancestry paths between two nodes, closest first.
    public func kinshipPaths(_ ia: Int, _ ib: Int, filter: FamilyGraph.EdgeFilter,
                             precomputedA: (depth: [Int: Int], via: [Int: Int])? = nil, maxPaths: Int = 12) -> [KinshipPath] {
        let A = precomputedA ?? graph.ancestors(of: ia, filter: filter)
        let B = graph.ancestors(of: ib, filter: filter)
        // Common ancestors (including either person themselves for direct lines).
        let (small, large) = A.depth.count <= B.depth.count ? (A.depth, B.depth) : (B.depth, A.depth)
        var common = Set<Int>()
        for k in small.keys where large[k] != nil { common.insert(k) }
        if common.isEmpty { return [] }
        // Lowest common ancestors: no child (through allowed edges) is itself a common ancestor.
        let lowest = common.filter { c in !graph.children[c].contains { filter.allows($0) && common.contains($0.other) } }

        // Group couples: two LCAs at the same distances who share a child on both lines form one "full" relationship.
        var used = Set<Int>()
        var groups: [[Int]] = []
        let sorted = lowest.sorted { (A.depth[$0]! + B.depth[$0]!, $0) < (A.depth[$1]! + B.depth[$1]!, $1) }
        for c in sorted where !used.contains(c) {
            used.insert(c)
            var group = [c]
            let da = A.depth[c]!, db = B.depth[c]!
            if da > 0 && db > 0 {
                let childA = A.via[c], childB = B.via[c]
                for o in graph.partners[c].map({ $0.other }) + coParents(of: c, filter: filter) {
                    guard !used.contains(o), lowest.contains(o), A.depth[o] == da, B.depth[o] == db else { continue }
                    // Must be a parent of the same child on both lines.
                    let okA = childA.map { ch in graph.parents[ch].contains { $0.other == o && filter.allows($0) } } ?? false
                    let okB = childB.map { ch in graph.parents[ch].contains { $0.other == o && filter.allows($0) } } ?? false
                    if okA && okB { group.append(o); used.insert(o); break }
                }
            }
            groups.append(group)
            if groups.count >= maxPaths { break }
        }

        return groups.map { group in
            let c = group[0]
            let da = A.depth[c]!, db = B.depth[c]!
            let upA = chain(from: ia, to: c, via: A.via)   // ia … c
            let upB = chain(from: ib, to: c, via: B.via)   // ib … c
            let ids = upA.map { graph.nodes[$0].id } + upB.reversed().dropFirst().map { graph.nodes[$0].id }
            var relIds: [String] = []
            var statuses: [EvidenceStatus] = []
            var layers = Set<HistoricityLayer>()
            var types: [ParentType] = []
            var provisional = false
            for seq in [upA, upB] {
                for i in 0..<(max(0, seq.count - 1)) {
                    if let e = graph.edge(parent: seq[i + 1], child: seq[i], filter: filter) {
                        relIds.append(e.relationshipId)
                        statuses.append(e.status)
                        types.append(e.parentType)
                        if e.layer != .documented { layers.insert(e.layer) }
                    }
                }
                for n in seq where graph.provisionalMerges.contains(n) { provisional = true }
            }
            for n in upA + upB where graph.nodes[n].layer != .documented { layers.insert(graph.nodes[n].layer) }
            var half = da > 0 && db > 0 && group.count == 1
            var undetermined = false
            if half {
                // Half only when both children of the common ancestor have their other parent recorded (and they differ).
                let kids = [upA[upA.count - 2], upB[upB.count - 2]]
                if kids.contains(where: { k in graph.parents[k].filter { filter.allows($0) }.count < 2 }) { half = false; undetermined = true }
            }
            let label = Kinship.label(generationsA: da, generationsB: db, sexB: graph.nodes[ib].sex, half: half)
            return KinshipPath(commonAncestorIds: group.map { graph.nodes[$0].id }, generationsA: da, generationsB: db, isHalf: half,
                               halfUndetermined: undetermined, label: label, personIds: ids, relationshipIds: relIds, status: statuses.max() ?? .unverified,
                               layers: layers.sorted { $0.rawValue < $1.rawValue }, usesProvisionalIdentity: provisional, parentTypes: types)
        }
    }

    /// Other parents of `c`'s children (co-parents), expressed as node indices.
    private func coParents(of c: Int, filter: FamilyGraph.EdgeFilter) -> [Int] {
        var out: [Int] = []
        for ch in graph.children[c] where filter.allows(ch) {
            for p in graph.parents[ch.other] where p.other != c && filter.allows(p) { out.append(p.other) }
        }
        return out
    }

    private func chain(from start: Int, to ancestor: Int, via: [Int: Int]) -> [Int] {
        var seq = [ancestor]
        var cur = ancestor
        while cur != start, let next = via[cur] { seq.append(next); cur = next }
        return seq.reversed()
    }

    // MARK: Marriage and step relationships

    private func marriageConnection(_ ia: Int, _ ib: Int) -> RelationshipResult? {
        let sexB = graph.nodes[ib].sex
        // Direct partners.
        if graph.partners[ia].contains(where: { $0.other == ib }) {
            return RelationshipResult(kind: .marriage, label: sexB == .male ? "husband / partner" : sexB == .female ? "wife / partner" : "spouse / partner",
                                      primary: nil, alternatives: [], marriageVia: "Direct partnership")
        }
        // Step-parent: B is a partner of A's parent.
        for p in graph.parents[ia] where FamilyGraph.EdgeFilter.familial.allows(p) {
            if graph.partners[p.other].contains(where: { $0.other == ib }) {
                let l = sexB == .male ? "stepfather" : sexB == .female ? "stepmother" : "step-parent"
                return RelationshipResult(kind: .marriage, label: l, primary: nil, alternatives: [], marriageVia: "Partner of \(graph.nodes[p.other].name)")
            }
        }
        // Step-child: A is a partner of B's parent.
        for p in graph.parents[ib] where FamilyGraph.EdgeFilter.familial.allows(p) {
            if graph.partners[p.other].contains(where: { $0.other == ia }) {
                let l = sexB == .male ? "stepson" : sexB == .female ? "stepdaughter" : "stepchild"
                return RelationshipResult(kind: .marriage, label: l, primary: nil, alternatives: [], marriageVia: "Child of your partner \(graph.nodes[p.other].name)")
            }
        }
        // B is a blood relative of A's partner ("… of your spouse", parent-in-law, sibling-in-law …).
        for sp in graph.partners[ia] {
            let paths = kinshipPaths(sp.other, ib, filter: .biological, maxPaths: 1)
            if let p = paths.first {
                let l = inLawLabel(p, sexB: sexB) ?? "\(p.label) of your partner \(graph.nodes[sp.other].name)"
                return RelationshipResult(kind: .marriage, label: l, primary: p, alternatives: [],
                                          marriageVia: "\(graph.nodes[ib].name) is the \(p.label) of \(graph.nodes[sp.other].name), your partner")
            }
        }
        // B is the partner of one of A's blood relatives.
        for sp in graph.partners[ib] {
            let paths = kinshipPaths(ia, sp.other, filter: .biological, maxPaths: 1)
            if let p = paths.first {
                var l = "partner of your \(p.label)"
                if p.generationsA == 1 && p.generationsB == 1 { l = sexB == .male ? "brother-in-law" : sexB == .female ? "sister-in-law" : "sibling-in-law" }
                if p.generationsA == 0 && p.generationsB == 1 { l = sexB == .male ? "son-in-law" : sexB == .female ? "daughter-in-law" : "child-in-law" }
                return RelationshipResult(kind: .marriage, label: l, primary: p, alternatives: [],
                                          marriageVia: "Partner of \(graph.nodes[sp.other].name), your \(p.label)")
            }
        }
        return nil
    }

    private func inLawLabel(_ p: KinshipPath, sexB: Sex) -> String? {
        switch (p.generationsA, p.generationsB) {
        case (1, 0): return sexB == .male ? "father-in-law" : sexB == .female ? "mother-in-law" : "parent-in-law"
        case (1, 1): return sexB == .male ? "brother-in-law" : sexB == .female ? "sister-in-law" : "sibling-in-law"
        default: return nil
        }
    }
}

/// English kinship terms for any generation distance.
public enum Kinship {
    /// What B is to A, given generations from A and from B up to the common ancestor.
    public static func label(generationsA a: Int, generationsB b: Int, sexB: Sex, half: Bool) -> String {
        func g(_ m: String, _ f: String, _ n: String) -> String { sexB == .male ? m : sexB == .female ? f : n }
        let h = half ? "half-" : ""
        switch (a, b) {
        case (0, 0): return "same person"
        case (_, 0):
            // B is A's ancestor.
            let base = g("father", "mother", "parent")
            return greatPrefix(a, base: base)
        case (0, _):
            let base = g("son", "daughter", "child")
            return greatPrefix(b, base: base)
        case (1, 1): return h + g("brother", "sister", "sibling")
        case (_, 1):
            // B is a sibling of A's ancestor: aunt/uncle line.
            let base = g("uncle", "aunt", "aunt/uncle")
            return h + auntPrefix(a, base: base)
        case (1, _):
            let base = g("nephew", "niece", "niece/nephew")
            return h + auntPrefix(b, base: base)
        default:
            let degree = min(a, b) - 1
            let removed = abs(a - b)
            var s = "\(h)\(ordinal(degree)) cousin"
            if removed > 0 { s += " \(timesWord(removed)) removed" }
            return s
        }
    }

    /// 1 → parent, 2 → grandparent, 3 → great-grandparent, 4 → 2nd great-grandparent, n → (n-2)th great-grandparent.
    static func greatPrefix(_ n: Int, base: String) -> String {
        switch n {
        case 1: return base
        case 2: return "grand" + base
        case 3: return "great-grand" + base
        default: return "\(ordinal(n - 2)) great-grand" + base
        }
    }

    /// 2 → aunt, 3 → great-aunt, 4 → 2nd great-aunt …
    static func auntPrefix(_ n: Int, base: String) -> String {
        switch n {
        case 2: return base
        case 3: return "great-" + base
        default: return "\(ordinal(n - 2)) great-" + base
        }
    }
}
