import Foundation

/// An in-memory, index-based view of the knowledge graph used for traversal. It is built from the
/// database on demand (one query per table) and supports hundreds of thousands of people.
/// Confirmed identity links merge duplicate records of the same historical person into one node.
public final class FamilyGraph: @unchecked Sendable {
    public struct Node: Sendable {
        public let id: String
        public let treeId: String
        public let name: String
        public let sex: Sex
        public let birthYear: Int?
        public let deathYear: Int?
        public let layer: HistoricityLayer
    }

    public struct Edge: Sendable {
        public let other: Int
        public let relationshipId: String
        public let parentType: ParentType
        public let status: EvidenceStatus
        public let layer: HistoricityLayer
    }

    /// Which edges a traversal may use.
    public struct EdgeFilter: Sendable {
        public var parentTypes: Set<ParentType>
        public var excludedStatuses: Set<EvidenceStatus>
        public var excludedLayers: Set<HistoricityLayer>
        public init(parentTypes: Set<ParentType>, excludedStatuses: Set<EvidenceStatus> = [.disproven], excludedLayers: Set<HistoricityLayer> = []) {
            self.parentTypes = parentTypes; self.excludedStatuses = excludedStatuses; self.excludedLayers = excludedLayers
        }
        /// Genetic descent (biological and unrecorded parentage), excluding disproven links.
        public static let biological = EdgeFilter(parentTypes: [.biological, .unknown])
        /// Biological plus adoptive and foster parentage.
        public static let familial = EdgeFilter(parentTypes: [.biological, .unknown, .adoptive, .foster, .guardian])
        /// Documented history only: no legendary, mythological, traditional or textual links.
        public static let documentedBiological = EdgeFilter(parentTypes: [.biological, .unknown], excludedLayers: [.legendary, .mythological, .traditional, .textual])

        @inline(__always) public func allows(_ e: Edge) -> Bool {
            parentTypes.contains(e.parentType) && !excludedStatuses.contains(e.status) && !excludedLayers.contains(e.layer)
        }
    }

    public private(set) var nodes: [Node] = []
    public private(set) var index: [String: Int] = [:]
    public private(set) var parents: [[Edge]] = []
    public private(set) var children: [[Edge]] = []
    public private(set) var partners: [[Edge]] = []
    /// Representative node for every person id (identity-merged ids map to the same node).
    public private(set) var members: [[String]] = []
    /// Nodes created by merging through a link that is only *proposed* (not confirmed by the user).
    public private(set) var provisionalMerges: Set<Int> = []

    public var count: Int { nodes.count }

    public init() {}

    public func node(_ id: String) -> Int? { index[id] }

    /// Builds the graph from the store. `treeIds == nil` loads every tree.
    public static func load(from store: WorldStore, treeIds: [String]? = nil, includeProposedIdentityLinks: Bool = false) throws -> FamilyGraph {
        let g = FamilyGraph()
        var treeClause = ""
        var params: [SQLBindable] = []
        if let treeIds {
            guard !treeIds.isEmpty else { return g }
            treeClause = " WHERE tree_id IN (\(Array(repeating: "?", count: treeIds.count).joined(separator: ",")))"
            params = treeIds
        }
        var rawIds: [String] = []
        var rawNodes: [Node] = []
        try store.db.forEach("SELECT id, tree_id, given_name, surname, sex, birth_year, death_year, layer FROM persons" + treeClause, params: params) { r in
            let name = [r.text("given_name"), r.text("surname")].filter { !$0.isEmpty }.joined(separator: " ")
            rawIds.append(r.text("id"))
            rawNodes.append(Node(id: r.text("id"), treeId: r.text("tree_id"), name: name.isEmpty ? "Unnamed person" : name,
                                 sex: Sex(rawValue: r.text("sex")) ?? .unknown, birthYear: r.int("birth_year"), deathYear: r.int("death_year"),
                                 layer: HistoricityLayer(rawValue: r.text("layer")) ?? .documented))
        }
        var rawIndex: [String: Int] = [:]
        rawIndex.reserveCapacity(rawIds.count)
        for (i, id) in rawIds.enumerated() { rawIndex[id] = i }

        // Union-find over identity links.
        var parent = Array(0..<rawIds.count)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        var provisionalRaw: [Int] = []
        let states = includeProposedIdentityLinks ? ["confirmed", "proposed"] : ["confirmed"]
        for st in states {
            try store.db.forEach("SELECT person_a, person_b FROM identity_links WHERE state = ?", params: [st]) { r in
                guard let a = rawIndex[r.text("person_a")], let b = rawIndex[r.text("person_b")] else { return }
                let ra = find(a), rb = find(b)
                if ra != rb {
                    parent[max(ra, rb)] = min(ra, rb)
                    if st == "proposed" { provisionalRaw.append(min(ra, rb)) }
                }
            }
        }
        var repToNode: [Int: Int] = [:]
        for i in 0..<rawIds.count {
            let rep = find(i)
            if let n = repToNode[rep] {
                g.index[rawIds[i]] = n
                g.members[n].append(rawIds[i])
            } else {
                let n = g.nodes.count
                repToNode[rep] = n
                g.nodes.append(rawNodes[rep])
                g.members.append([rawIds[i]])
                g.index[rawIds[i]] = n
            }
        }
        for r in provisionalRaw { if let n = repToNode[find(r)] { g.provisionalMerges.insert(n) } }
        g.parents = Array(repeating: [], count: g.nodes.count)
        g.children = Array(repeating: [], count: g.nodes.count)
        g.partners = Array(repeating: [], count: g.nodes.count)

        try store.db.forEach("SELECT id, kind, person_a, person_b, parent_type, status, layer FROM relationships" + treeClause, params: params) { r in
            guard let a = g.index[r.text("person_a")], let b = g.index[r.text("person_b")], a != b else { return }
            let pt = ParentType(rawValue: r.text("parent_type")) ?? .unknown
            let st = EvidenceStatus(rawValue: r.text("status")) ?? .unverified
            let ly = HistoricityLayer(rawValue: r.text("layer")) ?? .documented
            let rid = r.text("id")
            if r.text("kind") == "parent" {
                g.parents[b].append(Edge(other: a, relationshipId: rid, parentType: pt, status: st, layer: ly))
                g.children[a].append(Edge(other: b, relationshipId: rid, parentType: pt, status: st, layer: ly))
            } else {
                g.partners[a].append(Edge(other: b, relationshipId: rid, parentType: pt, status: st, layer: ly))
                g.partners[b].append(Edge(other: a, relationshipId: rid, parentType: pt, status: st, layer: ly))
            }
        }
        return g
    }

    /// Builds a graph directly (tests and synthetic benchmarks).
    public static func build(nodes: [Node], parentEdges: [(parent: String, child: String, type: ParentType)], partnerEdges: [(String, String)] = []) -> FamilyGraph {
        let g = FamilyGraph()
        for n in nodes { g.index[n.id] = g.nodes.count; g.nodes.append(n); g.members.append([n.id]) }
        g.parents = Array(repeating: [], count: g.nodes.count)
        g.children = Array(repeating: [], count: g.nodes.count)
        g.partners = Array(repeating: [], count: g.nodes.count)
        for (i, e) in parentEdges.enumerated() {
            guard let p = g.index[e.parent], let c = g.index[e.child] else { continue }
            g.parents[c].append(Edge(other: p, relationshipId: "e\(i)", parentType: e.type, status: .unverified, layer: .documented))
            g.children[p].append(Edge(other: c, relationshipId: "e\(i)", parentType: e.type, status: .unverified, layer: .documented))
        }
        for (i, e) in partnerEdges.enumerated() {
            guard let a = g.index[e.0], let b = g.index[e.1] else { continue }
            g.partners[a].append(Edge(other: b, relationshipId: "m\(i)", parentType: .unknown, status: .unverified, layer: .documented))
            g.partners[b].append(Edge(other: a, relationshipId: "m\(i)", parentType: .unknown, status: .unverified, layer: .documented))
        }
        return g
    }

    // MARK: Traversal

    /// Breadth-first ancestor search with no generation limit. Pedigree collapse is handled by visiting each
    /// ancestor once at its shortest distance. Returns depth and the child through which each ancestor was reached.
    public func ancestors(of start: Int, filter: EdgeFilter = .biological, maxDepth: Int = .max) -> (depth: [Int: Int], via: [Int: Int]) {
        var depth: [Int: Int] = [start: 0]
        var via: [Int: Int] = [:]
        var frontier = [start]
        var d = 0
        while !frontier.isEmpty && d < maxDepth {
            d += 1
            var next: [Int] = []
            for n in frontier {
                for e in parents[n] where filter.allows(e) && depth[e.other] == nil {
                    depth[e.other] = d
                    via[e.other] = n
                    next.append(e.other)
                }
            }
            frontier = next
        }
        return (depth, via)
    }

    /// Breadth-first descendant search.
    public func descendants(of start: Int, filter: EdgeFilter = .biological, maxDepth: Int = .max) -> (depth: [Int: Int], via: [Int: Int]) {
        var depth: [Int: Int] = [start: 0]
        var via: [Int: Int] = [:]
        var frontier = [start]
        var d = 0
        while !frontier.isEmpty && d < maxDepth {
            d += 1
            var next: [Int] = []
            for n in frontier {
                for e in children[n] where filter.allows(e) && depth[e.other] == nil {
                    depth[e.other] = d
                    via[e.other] = n
                    next.append(e.other)
                }
            }
            frontier = next
        }
        return (depth, via)
    }

    public func edge(parent p: Int, child c: Int, filter: EdgeFilter? = nil) -> Edge? {
        parents[c].first { $0.other == p && (filter?.allows($0) ?? true) }
    }

    /// Every cycle in parent→child links (circular ancestry). Uses an iterative three-colour DFS.
    public func findCycles(limit: Int = 50) -> [[String]] {
        var color = [UInt8](repeating: 0, count: nodes.count) // 0 white, 1 grey, 2 black
        var cycles: [[String]] = []
        for s in 0..<nodes.count where color[s] == 0 {
            var stack: [(node: Int, next: Int)] = [(s, 0)]
            var path: [Int] = [s]
            color[s] = 1
            while let top = stack.last {
                let ps = parents[top.node]
                if top.next < ps.count {
                    stack[stack.count - 1].next += 1
                    let p = ps[top.next].other
                    if color[p] == 0 {
                        color[p] = 1
                        stack.append((p, 0))
                        path.append(p)
                    } else if color[p] == 1 {
                        if let i = path.firstIndex(of: p) {
                            cycles.append(path[i...].map { nodes[$0].id })
                            if cycles.count >= limit { return cycles }
                        }
                    }
                } else {
                    color[top.node] = 2
                    stack.removeLast()
                    path.removeLast()
                }
            }
        }
        return cycles
    }

    /// Number of generations of documented ancestry above a person (longest shortest-path depth).
    public func generationDepth(of n: Int, filter: EdgeFilter = .biological) -> Int {
        ancestors(of: n, filter: filter).depth.values.max() ?? 0
    }
}
