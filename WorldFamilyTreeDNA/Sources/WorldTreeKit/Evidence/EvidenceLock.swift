import Foundation

/// ZMF EvidenceLock: evidence-status rules and historical consistency checks.
///
/// Status rules (explainable categories, not probabilities):
/// - **disproven** / **insufficient**: only set explicitly (by the user or a completed search that found nothing).
/// - **conflicting**: at least one supporting and one contradicting citation from sources that can count as evidence.
/// - **verified**: two or more independent supporting sources, at least one of them a primary record;
///   or one primary record plus explicit user confirmation.
/// - **strong**: one primary record, or two or more independent secondary sources.
/// - **partial**: at least one secondary, derivative or crowd-sourced database source.
/// - **unverified**: only user-contributed trees, unknown sources, or no evidence at all.
/// AI-generated sources are ignored entirely: they can never raise a status.
public enum EvidenceLock {
    public static func status(evidence: [(supports: Bool, reliability: SourceReliability, sourceId: String)], userConfirmed: Bool) -> EvidenceStatus {
        let usable = evidence.filter { $0.reliability.canSupport }
        let supporting = usable.filter { $0.supports }
        let contradicting = usable.filter { !$0.supports && $0.reliability != .userTree && $0.reliability != .unknown }
        if !supporting.isEmpty && !contradicting.isEmpty { return .conflicting }
        if supporting.isEmpty && !contradicting.isEmpty { return .conflicting }
        var bySource: [String: SourceReliability] = [:]
        for s in supporting { bySource[s.sourceId] = s.reliability }
        let primaries = bySource.values.filter { $0 == .primary }.count
        let secondaries = bySource.values.filter { $0 == .secondary }.count
        let weaker = bySource.values.filter { $0 == .derivative || $0 == .crowdSourced }.count
        let independent = primaries + secondaries + weaker
        if primaries >= 1 && independent >= 2 { return .verified }
        if primaries >= 1 && userConfirmed { return .verified }
        if primaries >= 1 || secondaries >= 2 { return .strong }
        if secondaries + weaker >= 1 { return .partial }
        return .unverified
    }

    /// How the status was reached, for the evidence card.
    public static func explanation(for status: EvidenceStatus) -> String {
        switch status {
        case .verified: return "Two or more independent supporting sources including a primary record (or a primary record you confirmed)."
        case .strong: return "Supported by a primary record, or by two independent secondary sources."
        case .partial: return "Supported only by secondary, derivative or crowd-sourced sources."
        case .unverified: return "No independent evidence yet: only user-contributed trees, unknown sources or nothing."
        case .conflicting: return "Sources disagree; at least one record contradicts this claim."
        case .insufficient: return "Research found no records that could confirm or refute this claim."
        case .disproven: return "Marked as disproven; it is excluded from relationship calculations."
        }
    }

    // MARK: Consistency checks

    /// Jurisdictions whose names did not exist before a given year. Used only for low-severity anachronism notes:
    /// genealogists often record modern place names on purpose.
    static let jurisdictionSince: [(String, Int)] = [
        ("united states", 1776), ("usa", 1776), ("u s a", 1776), ("canada", 1867), ("germany", 1871), ("italy", 1861),
        ("belgium", 1830), ("australia", 1901), ("new zealand", 1841), ("south africa", 1910), ("yugoslavia", 1918),
        ("czechoslovakia", 1918), ("poland", 1918), ("ireland republic", 1922), ("pakistan", 1947), ("israel", 1948),
        ("united kingdom", 1707), ("great britain", 1707), ("mexico", 1821), ("brazil", 1822), ("argentina", 1816),
    ]

    public struct Options: Sendable {
        public var minParentAge = 12
        public var maxMotherAge = 60
        public var maxFatherAge = 90
        public var maxLifespan = 122
        public var ancientThresholdYear = 500
        public init() {}
    }

    /// Runs every check over the given trees and returns flags (does not write them).
    public static func check(store: WorldStore, treeIds: [String]? = nil, options: Options = Options()) throws -> [EvidenceFlag] {
        var flags: [EvidenceFlag] = []
        let graph = try FamilyGraph.load(from: store, treeIds: treeIds)
        let nodes = graph.nodes

        // Circular ancestry.
        for cycle in graph.findCycles() {
            let names = cycle.compactMap { graph.node($0).map { nodes[$0].name } }.joined(separator: " → ")
            flags.append(EvidenceFlag(code: "circular-ancestry", severity: .impossible, subjectType: .person, subjectId: cycle[0],
                                      message: "Circular ancestry: \(names) → back to the start. A person cannot be their own ancestor.", relatedIds: cycle))
        }

        // Exact dates are needed for some checks; load them for people that have relationships.
        var birth: [Int: GenealogyDate] = [:]
        var death: [Int: GenealogyDate] = [:]
        var places: [Int: String] = [:]
        var params: [SQLBindable] = []
        var clause = ""
        if let treeIds, !treeIds.isEmpty {
            clause = " WHERE tree_id IN (\(Array(repeating: "?", count: treeIds.count).joined(separator: ",")))"
            params = treeIds
        }
        try store.db.forEach("SELECT id, birth_date, death_date, birth_place FROM persons" + clause, params: params) { r in
            guard let n = graph.node(r.text("id")) else { return }
            if let b = GenealogyDate.parse(r.string("birth_date")) { birth[n] = b }
            if let d = GenealogyDate.parse(r.string("death_date")) { death[n] = d }
            if let p = r.string("birth_place") { places[n] = p }
        }

        for n in 0..<nodes.count {
            let pid = nodes[n].id
            let b = birth[n], d = death[n]
            // Death before birth; implausible lifespan.
            if let bl = b?.earliestYear, let dl = d?.latestYear, dl < bl {
                flags.append(EvidenceFlag(code: "death-before-birth", severity: .impossible, subjectType: .person, subjectId: pid,
                                          message: "\(nodes[n].name) died (\(d!.display)) before being born (\(b!.display))."))
            } else if let bl = b?.latestYear, let de = d?.earliestYear, de - bl > options.maxLifespan {
                flags.append(EvidenceFlag(code: "lifespan", severity: .error, subjectType: .person, subjectId: pid,
                                          message: "\(nodes[n].name) would have lived at least \(de - bl) years, more than the documented human maximum."))
            }
            // Anachronistic jurisdiction names.
            if let place = places[n]?.normalizedForMatching, let by = b?.latestYear {
                for (name, since) in jurisdictionSince where by < since && (place.hasSuffix(" " + name) || place == name) {
                    flags.append(EvidenceFlag(code: "anachronistic-place", severity: .info, subjectType: .person, subjectId: pid,
                                              message: "Birthplace “\(places[n]!)” names a jurisdiction that did not exist until \(since); the record gives \(b!.display). Consider the historical name."))
                    break
                }
            }

            // Parent checks.
            let parentEdges = graph.parents[n].filter { $0.status != .disproven }
            let bioParents = parentEdges.filter { $0.parentType == .biological }
            if bioParents.count > 2 {
                flags.append(EvidenceFlag(code: "contradictory-parentage", severity: .error, subjectType: .person, subjectId: pid,
                                          message: "\(nodes[n].name) has \(bioParents.count) biological parents recorded. At most two can be correct.",
                                          relatedIds: bioParents.map { nodes[$0.other].id }))
            }
            let bioMothers = bioParents.filter { nodes[$0.other].sex == .female }
            let bioFathers = bioParents.filter { nodes[$0.other].sex == .male }
            if bioMothers.count > 1 || bioFathers.count > 1 {
                flags.append(EvidenceFlag(code: "contradictory-parentage", severity: .error, subjectType: .person, subjectId: pid,
                                          message: "\(nodes[n].name) has more than one biological \(bioMothers.count > 1 ? "mother" : "father") recorded.",
                                          relatedIds: (bioMothers.count > 1 ? bioMothers : bioFathers).map { nodes[$0.other].id }))
            }
            for e in parentEdges {
                let p = e.other
                let pb = birth[p], pd = death[p]
                let parentName = nodes[p].name
                if let cb = b?.latestYear, let ppb = pb?.earliestYear, ppb > cb {
                    flags.append(EvidenceFlag(code: "parent-born-after-child", severity: .impossible, subjectType: .relationship, subjectId: e.relationshipId,
                                              message: "Parent \(parentName) (born \(pb!.display)) was born after child \(nodes[n].name) (born \(b!.display)).",
                                              relatedIds: [nodes[p].id, pid]))
                    continue
                }
                guard e.parentType.isGenetic else { continue }
                if let cb = b?.latestYear, let ppb = pb?.earliestYear, cb - ppb < options.minParentAge {
                    flags.append(EvidenceFlag(code: "parent-too-young", severity: .error, subjectType: .relationship, subjectId: e.relationshipId,
                                              message: "\(parentName) would have been at most \(cb - ppb) years old when \(nodes[n].name) was born.",
                                              relatedIds: [nodes[p].id, pid]))
                }
                if let ce = b?.earliestYear, let ppl = pb?.latestYear {
                    let age = ce - ppl
                    let maxAge = nodes[p].sex == .female ? options.maxMotherAge : options.maxFatherAge
                    if age > maxAge {
                        flags.append(EvidenceFlag(code: "parent-too-old", severity: .error, subjectType: .relationship, subjectId: e.relationshipId,
                                                  message: "\(parentName) would have been at least \(age) years old when \(nodes[n].name) was born.",
                                                  relatedIds: [nodes[p].id, pid]))
                    }
                }
                if let ce = b?.earliestYear, let pdl = pd?.latestYear {
                    // Mothers cannot give birth after death; fathers can be dead up to ~1 year before the birth.
                    let limit = nodes[p].sex == .female ? 0 : 1
                    if ce - pdl > limit {
                        flags.append(EvidenceFlag(code: "born-after-parent-death", severity: .impossible, subjectType: .relationship, subjectId: e.relationshipId,
                                                  message: "\(nodes[n].name) (born \(b!.display)) was born after \(parentName) died (\(pd!.display)).",
                                                  relatedIds: [nodes[p].id, pid]))
                    }
                }
                // Unsupported ancient / legendary links.
                if let pby = pb?.bestYear ?? nodes[p].birthYear, pby < options.ancientThresholdYear, e.status == .unverified {
                    flags.append(EvidenceFlag(code: "unverified-ancient-lineage", severity: .warning, subjectType: .relationship, subjectId: e.relationshipId,
                                              message: "The link from \(nodes[n].name) to \(parentName) (born \(pby < 0 ? "\(-pby) BCE" : "\(pby)")) has no supporting evidence. Ancient lineages are commonly copied without sources.",
                                              relatedIds: [nodes[p].id, pid]))
                }
                if e.layer == .legendary || e.layer == .mythological {
                    flags.append(EvidenceFlag(code: "non-historical-link", severity: .warning, subjectType: .relationship, subjectId: e.relationshipId,
                                              message: "The link from \(nodes[n].name) to \(parentName) is \(e.layer.label.lowercased()). It is never counted as biological ancestry.",
                                              relatedIds: [nodes[p].id, pid]))
                }
            }
        }

        // Unsupported famous connections and copied trees: links whose only evidence is user trees.
        try store.db.forEach("""
            SELECT r.id, r.person_a, r.person_b,
              SUM(CASE WHEN s.reliability IN ('primary','secondary','derivative','crowdSourced') AND c.supports = 1 THEN 1 ELSE 0 END) AS good,
              SUM(CASE WHEN s.reliability = 'userTree' THEN 1 ELSE 0 END) AS trees
            FROM relationships r JOIN citations c ON c.subject_type = 'relationship' AND c.subject_id = r.id JOIN sources s ON s.id = c.source_id
            WHERE r.kind = 'parent' GROUP BY r.id HAVING good = 0 AND trees > 0
            """) { r in
            guard graph.node(r.text("person_b")) != nil else { return }
            flags.append(EvidenceFlag(code: "copied-tree-only", severity: .warning, subjectType: .relationship, subjectId: r.text("id"),
                                      message: "This parent–child link rests only on user-contributed trees. Treat it as a lead until a record supports it.",
                                      relatedIds: [r.text("person_a"), r.text("person_b")]))
        }
        try store.db.forEach("""
            SELECT f.name, f.person_id, f.categories FROM famous_people f
            WHERE f.categories LIKE '%royal%' OR f.categories LIKE '%ancient%'
            """) { r in
            guard let n = graph.node(r.text("person_id")) else { return }
            for e in graph.children[n] where e.status == .unverified && graph.nodes[e.other].treeId != graph.nodes[n].treeId {
                flags.append(EvidenceFlag(code: "unsupported-royal-connection", severity: .warning, subjectType: .relationship, subjectId: e.relationshipId,
                                          message: "\(r.text("name")) is linked as a parent of \(graph.nodes[e.other].name) in a different tree without supporting evidence.",
                                          relatedIds: [graph.nodes[e.other].id, r.text("person_id")]))
            }
        }

        // Duplicate identities within the same tree.
        flags += try IdentityMatcher(store: store).duplicateFlags(treeIds: treeIds)
        return flags
    }

    /// Runs the checks and stores the result (replacing previous unresolved flags).
    @discardableResult
    public static func verify(store: WorldStore, treeIds: [String]? = nil) throws -> [EvidenceFlag] {
        let flags = try check(store: store, treeIds: treeIds)
        try store.replaceFlags(flags)
        return flags
    }
}
