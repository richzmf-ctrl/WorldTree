import Foundation

/// The 25 research departments coordinated by J.A.R.V.I.S. They share one engine and one set of tools;
/// each department is a specialisation that produces structured, inspectable findings (mission events).
public enum Department: String, CaseIterable, Codable, Sendable {
    case genealogy, dna, biologicalFamily, adoption, famousRelatives, royal, ancientHistory, biblical, medieval, modernHistory,
         celebrity, presidential, documentAnalysis, census, birthRecords, marriageRecords, deathRecords, immigration, surname,
         historicalGeography, duplicateDetection, relationshipMath, evidenceVerification, contradictions, planning

    public var title: String {
        switch self {
        case .genealogy: return "Genealogy Research"
        case .dna: return "DNA Analysis"
        case .biologicalFamily: return "Biological Family Discovery"
        case .adoption: return "Adoption Research"
        case .famousRelatives: return "Famous Relative Discovery"
        case .royal: return "Royal Genealogy"
        case .ancientHistory: return "Ancient History"
        case .biblical: return "Biblical Genealogy"
        case .medieval: return "Medieval History"
        case .modernHistory: return "Modern History"
        case .celebrity: return "Celebrity Research"
        case .presidential: return "Presidential Genealogy"
        case .documentAnalysis: return "Historical Document Analysis"
        case .census: return "Census Research"
        case .birthRecords: return "Birth Record Research"
        case .marriageRecords: return "Marriage Record Research"
        case .deathRecords: return "Death Record Research"
        case .immigration: return "Immigration Research"
        case .surname: return "Surname Research"
        case .historicalGeography: return "Historical Geography"
        case .duplicateDetection: return "Duplicate Identity Detection"
        case .relationshipMath: return "Relationship Mathematics"
        case .evidenceVerification: return "Evidence Verification"
        case .contradictions: return "Contradiction Investigation"
        case .planning: return "Research Planning and Scheduling"
        }
    }

    /// The tools this department uses (all real, local or authorised sources).
    public var tools: String {
        switch self {
        case .genealogy: return "Tree gap analysis, WikiTree public profiles, Internet Archive books"
        case .dna: return "Raw-file parser, inheritance model, kit comparison, match clustering"
        case .biologicalFamily: return "ThruLines analysis restricted to biological links"
        case .adoption: return "Separate biological/adoptive views, DNA match review"
        case .famousRelatives: return "FameLines comparison across the famous index"
        case .royal: return "RoyalLines collections from Wikidata (positions, royal houses)"
        case .ancientHistory: return "AncientLines collections; documented vs legendary layers"
        case .biblical: return "Textual genealogies kept in a separate layer"
        case .medieval: return "Wikidata ancestry expansion before 1500"
        case .modernHistory: return "Library of Congress, Chronicling America"
        case .celebrity: return "HollywoodLines collections (cast lists, awards)"
        case .presidential: return "PresidentLines collections (positions held)"
        case .documentAnalysis: return "On-device text recognition and fact extraction (Family Vault)"
        case .census: return "Internet Archive and LOC searches with census terms"
        case .birthRecords: return "Record searches with birth terms; EvidenceLock birth checks"
        case .marriageRecords: return "Record searches with marriage terms"
        case .deathRecords: return "Record searches with death and obituary terms"
        case .immigration: return "Chronicling America, Internet Archive passenger lists"
        case .surname: return "Surname searches across sources; Soundex grouping"
        case .historicalGeography: return "Migration Atlas, jurisdiction anachronism checks"
        case .duplicateDetection: return "Identity scoring and merge proposals"
        case .relationshipMath: return "Lowest-common-ancestor engine, cycle detection"
        case .evidenceVerification: return "EvidenceLock status rules and consistency checks"
        case .contradictions: return "Conflicting-evidence and impossible-timeline review"
        case .planning: return "Mission queue, priorities, iOS background scheduling"
        }
    }
}

public enum MissionKind: String, CaseIterable, Codable, Sendable {
    case famousAncestry, indexCollection, fameScan, verifyTree, ancestorRecovery, recordSearch, dnaMatchReview, duplicateScan, identityLinking
    public var needsNetwork: Bool { [.famousAncestry, .indexCollection, .ancestorRecovery, .recordSearch].contains(self) }
}

public enum MissionState: String, Codable, Sendable { case queued, running, paused, completed, cancelled, failed }

public struct Mission: Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var kind: MissionKind
    public var department: Department
    public var priority: Int
    public var state: MissionState
    public var params: [String: String]
    public var cursor: String
    public var progress: Double
    public var steps: Int
    public var searches: Int
    public var discoveries: Int
    public var failures: Int
    public var networkBytes: Int
    public var cpuMs: Int
    public var lastError: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?
}

public struct MissionEvent: Identifiable, Sendable {
    public enum Kind: String, Sendable { case search, discovery, pending, failure, note }
    public var id: String
    public var missionId: String
    public var at: Date
    public var kind: Kind
    public var department: Department?
    public var message: String
    public var refType: String?
    public var refId: String?
}

extension WorldStore {
    static func mission(from r: Row) -> Mission {
        Mission(id: r.text("id"), title: r.text("title"), kind: MissionKind(rawValue: r.text("kind")) ?? .recordSearch,
                department: Department(rawValue: r.text("department")) ?? .planning, priority: r.int("priority") ?? 1,
                state: MissionState(rawValue: r.text("state")) ?? .queued, params: JSON.decode([String: String].self, r.string("params")) ?? [:],
                cursor: r.text("cursor"), progress: r.double("progress") ?? 0, steps: r.int("steps") ?? 0, searches: r.int("searches") ?? 0,
                discoveries: r.int("discoveries") ?? 0, failures: r.int("failures") ?? 0, networkBytes: r.int("network_bytes") ?? 0,
                cpuMs: r.int("cpu_ms") ?? 0, lastError: r.string("last_error"), createdAt: ISO8601.date(r.text("created_at")) ?? Date(),
                updatedAt: ISO8601.date(r.text("updated_at")) ?? Date(), completedAt: r.string("completed_at").flatMap(ISO8601.date))
    }

    @discardableResult
    public func createMission(title: String, kind: MissionKind, department: Department, params: [String: String], priority: Int = 1) throws -> Mission {
        let id = WTID.make()
        try db.run("""
            INSERT INTO missions (id, title, kind, department, priority, state, params, cursor, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?)
            """, id, title, kind.rawValue, department.rawValue, priority, MissionState.queued.rawValue, JSON.encode(params), "{}", nowString, nowString)
        try remember(kind: .assignment, subject: title, content: "Mission created: \(title) (\(department.title))", refType: "mission", refId: id)
        return try mission(id)!
    }

    public func mission(_ id: String) throws -> Mission? {
        try db.query("SELECT * FROM missions WHERE id = ?", id).first.map(Self.mission(from:))
    }

    public func missions(states: [MissionState]? = nil, limit: Int = 200) throws -> [Mission] {
        if let states {
            return try db.query("SELECT * FROM missions WHERE state IN (\(Array(repeating: "?", count: states.count).joined(separator: ","))) ORDER BY priority DESC, created_at LIMIT ?",
                                params: states.map(\.rawValue) + [limit]).map(Self.mission(from:))
        }
        return try db.query("SELECT * FROM missions ORDER BY updated_at DESC LIMIT ?", limit).map(Self.mission(from:))
    }

    public func setMissionState(_ id: String, _ state: MissionState, error: String? = nil) throws {
        let done = state == .completed || state == .cancelled || state == .failed
        try db.run("UPDATE missions SET state = ?, last_error = COALESCE(?, last_error), updated_at = ?, completed_at = CASE WHEN ? THEN ? ELSE completed_at END WHERE id = ?",
                   state.rawValue, error, nowString, done, nowString, id)
    }

    public func setMissionPriority(_ id: String, _ p: Int) throws { try db.run("UPDATE missions SET priority = ? WHERE id = ?", p, id) }

    func saveMissionProgress(_ m: Mission) throws {
        try db.run("""
            UPDATE missions SET cursor=?, progress=?, steps=?, searches=?, discoveries=?, failures=?, network_bytes=?, cpu_ms=?, updated_at=? WHERE id=?
            """, m.cursor, m.progress, m.steps, m.searches, m.discoveries, m.failures, m.networkBytes, m.cpuMs, nowString, m.id)
    }

    public func addMissionEvent(_ missionId: String, _ kind: MissionEvent.Kind, _ message: String, department: Department? = nil, refType: String? = nil, refId: String? = nil) throws {
        try db.run("INSERT INTO mission_events (id, mission_id, at, kind, department, message, ref_type, ref_id) VALUES (?,?,?,?,?,?,?,?)",
                   WTID.make(), missionId, nowString, kind.rawValue, department?.rawValue, message, refType, refId)
    }

    public func missionEvents(_ missionId: String? = nil, kinds: [MissionEvent.Kind]? = nil, limit: Int = 300) throws -> [MissionEvent] {
        var sql = "SELECT * FROM mission_events WHERE 1=1"
        var p: [SQLBindable] = []
        if let missionId { sql += " AND mission_id = ?"; p.append(missionId) }
        if let kinds { sql += " AND kind IN (\(Array(repeating: "?", count: kinds.count).joined(separator: ",")))"; p += kinds.map(\.rawValue) as [SQLBindable] }
        sql += " ORDER BY at DESC LIMIT ?"
        p.append(limit)
        return try db.query(sql, params: p).map {
            MissionEvent(id: $0.text("id"), missionId: $0.text("mission_id"), at: ISO8601.date($0.text("at")) ?? Date(),
                         kind: MissionEvent.Kind(rawValue: $0.text("kind")) ?? .note, department: $0.string("department").flatMap(Department.init(rawValue:)),
                         message: $0.text("message"), refType: $0.string("ref_type"), refId: $0.string("ref_id"))
        }
    }

    /// After a restart, missions that were running are put back in the queue so they resume from their saved cursor.
    public func recoverInterruptedMissions() throws -> Int {
        try db.run("UPDATE missions SET state = 'queued', updated_at = ? WHERE state = 'running'", nowString)
    }
}

/// Conditions under which research should pause (supplied by the app: Low Power Mode, thermal state, network).
public struct ResourcePolicy: Sendable {
    public var pauseReason: @Sendable () -> String?
    public var networkAvailable: @Sendable () -> Bool
    public init(pauseReason: @escaping @Sendable () -> String? = { nil }, networkAvailable: @escaping @Sendable () -> Bool = { true }) {
        self.pauseReason = pauseReason; self.networkAvailable = networkAvailable
    }
}

/// Runs missions one step at a time. Every step saves the cursor, so research survives app termination and
/// resumes when the app is reopened or iOS grants background time. iOS does not allow unrestricted background
/// processing: background steps run only inside the windows the system grants.
public final class MissionEngine: @unchecked Sendable {
    let store: WorldStore
    let http: ResearchHTTP
    public var policy: ResourcePolicy
    public var naraAPIKey: String?
    public var onChange: (@Sendable () -> Void)?

    public init(store: WorldStore, http: ResearchHTTP, policy: ResourcePolicy = ResourcePolicy()) {
        self.store = store; self.http = http; self.policy = policy
    }

    var root: String? {
        if let r = store.setting("root.person") { return r }
        return (try? store.trees())?.first { $0.kind == .personal || $0.kind == .biological || $0.kind == .combined }?.rootPersonId
    }

    /// The next mission to work on, if any can run now.
    public func nextRunnable() throws -> Mission? {
        let online = http.onlineAllowed && policy.networkAvailable()
        return try store.missions(states: [.running, .queued]).first { online || !$0.kind.needsNetwork }
    }

    /// Runs steps until `deadline`, cancellation, a pause condition or no work remains. Returns the number of steps run.
    @discardableResult
    public func run(until deadline: Date) async -> Int {
        var steps = 0
        while Date() < deadline && !Task.isCancelled {
            if let reason = policy.pauseReason() {
                if let m = try? nextRunnable() { try? store.addMissionEvent(m.id, .note, "Research paused: \(reason)") }
                break
            }
            guard let m = try? nextRunnable() else { break }
            await step(m.id)
            steps += 1
        }
        return steps
    }

    /// Executes one step of a mission.
    public func step(_ missionId: String) async {
        guard var m = try? store.mission(missionId), m.state == .queued || m.state == .running else { return }
        try? store.setMissionState(m.id, .running)
        let started = Date()
        let bytesBefore = http.bytesReceived
        do {
            let finished = try await runStep(&m)
            m.steps += 1
            m.cpuMs += Int(Date().timeIntervalSince(started) * 1000)
            m.networkBytes += http.bytesReceived - bytesBefore
            try store.saveMissionProgress(m)
            if finished {
                m.progress = 1
                try store.saveMissionProgress(m)
                try store.setMissionState(m.id, .completed)
                try store.addMissionEvent(m.id, .note, "Mission completed: \(m.searches) searches, \(m.discoveries) discoveries, \(m.failures) source failures.", department: m.department)
                try store.addNotification(kind: "mission-complete", title: "Research mission complete", body: "\(m.title): \(m.discoveries) discoveries.",
                                          refType: "mission", refId: m.id)
                try store.remember(kind: .discovery, subject: m.title, content: "Completed with \(m.discoveries) discoveries.", refType: "mission", refId: m.id)
            }
        } catch is CancellationError {
            try? store.setMissionState(m.id, .queued)
        } catch let e as ResearchError where e == .onlineResearchDisabled {
            try? store.setMissionState(m.id, .paused, error: e.description)
            try? store.addMissionEvent(m.id, .failure, e.description, department: m.department)
        } catch {
            m.failures += 1
            m.steps += 1
            try? store.saveMissionProgress(m)
            try? store.addMissionEvent(m.id, .failure, "\(error)", department: m.department)
            // Three consecutive step failures stop the mission; it can be resumed later.
            let recent = (try? store.missionEvents(m.id, limit: 3)) ?? []
            if recent.count == 3 && recent.allSatisfy({ $0.kind == .failure }) {
                try? store.setMissionState(m.id, .failed, error: "\(error)")
            } else {
                try? store.setMissionState(m.id, .queued, error: "\(error)")
            }
        }
        onChange?()
    }

    public func pause(_ id: String) throws { try store.setMissionState(id, .paused) }
    public func resume(_ id: String) throws { try store.setMissionState(id, .queued) }
    public func cancel(_ id: String) throws { try store.setMissionState(id, .cancelled) }

    // MARK: Runners

    struct OffsetCursor: Codable { var offset = 0 }
    struct QueueCursor: Codable { var queue: [String]? ; var index = 0 }

    func runStep(_ m: inout Mission) async throws -> Bool {
        let wikidata = WikidataClient(http: http)
        switch m.kind {
        case .famousAncestry:
            guard let fid = m.params["famousId"], let f = try store.famous(fid) else { throw StoreError.notFound("famous person") }
            var cur = JSON.decode(FameLinesEngine.ExpansionCursor.self, m.cursor) ?? {
                FameLinesEngine.ExpansionCursor(rootQid: f.wikidataId ?? "")
            }()
            if f.wikidataId == nil { try store.addMissionEvent(m.id, .note, "\(f.name) has no Wikidata identifier; ancestry can only come from imported trees."); return true }
            let maxPeople = Int(m.params["maxPeople"] ?? "500") ?? 500
            let r = try await FameLinesEngine(store: store).expandAncestry(famousId: fid, cursor: &cur, client: wikidata)
            m.searches += 1
            m.cursor = JSON.encode(cur)
            if r.added > 0 { try store.addMissionEvent(m.id, .search, "Wikidata: \(r.added) new ancestor record(s) for \(f.name); \(cur.frontier.count) still queued.", department: m.department) }
            m.progress = r.done ? 1 : min(0.99, Double(cur.processed) / Double(max(cur.processed + cur.frontier.count, 1)))
            let limitReached = maxPeople > 0 && cur.processed >= maxPeople
            if r.done || limitReached {
                if limitReached && !r.done { try store.addMissionEvent(m.id, .note, "Stopped at the mission's limit of \(maxPeople) people; \(cur.frontier.count) ancestors remain queued. Create a new mission to continue.", department: m.department) }
                if let root {
                    let res = try FameLinesEngine(store: store).scan(root: root, famousIds: [fid]).first!
                    if res.verdict == .related || res.verdict == .potential {
                        m.discoveries += 1
                        try store.addMissionEvent(m.id, .discovery, "\(f.name): \(res.label) (\(res.verdict.label); \(res.status.label)).", department: m.department, refType: "famous", refId: fid)
                    } else {
                        try store.addMissionEvent(m.id, .note, "\(f.name): \(res.label).", department: m.department, refType: "famous", refId: fid)
                    }
                }
                return true
            }
            return false

        case .indexCollection:
            guard let cid = m.params["collectionId"] else { throw StoreError.notFound("collection") }
            var cur = JSON.decode(OffsetCursor.self, m.cursor) ?? OffsetCursor()
            let max = Int(m.params["maxPeople"] ?? "100") ?? 100
            let page = min(50, max - cur.offset)
            let n = try await FameLinesEngine(store: store).indexCollectionPage(cid, offset: cur.offset, pageSize: page, client: wikidata)
            m.searches += 1
            cur.offset += n
            m.cursor = JSON.encode(cur)
            m.progress = min(1, Double(cur.offset) / Double(max))
            try store.addMissionEvent(m.id, .search, "Indexed \(n) notable people (total \(cur.offset)).", department: m.department, refType: "collection", refId: cid)
            if n == 0 || cur.offset >= max {
                if let root {
                    let ids = try store.members(of: cid).map(\.id)
                    let res = try FameLinesEngine(store: store).scan(root: root, famousIds: ids)
                    let hits = res.filter { $0.verdict == .related || $0.verdict == .potential }
                    m.discoveries += hits.count
                    try store.addMissionEvent(m.id, .note, "Compared \(ids.count) indexed people with your tree: \(hits.count) connection(s). Research their ancestry to reach further back.", department: m.department)
                }
                return true
            }
            return false

        case .fameScan:
            guard let root = m.params["root"] ?? root else { throw StoreError.invalid("Choose your root person first.") }
            var cur = JSON.decode(OffsetCursor.self, m.cursor) ?? OffsetCursor()
            let engineFilter = m.params["engine"].flatMap(FameEngine.init(rawValue:))
            let batch = try store.famousPeople(engine: engineFilter, limit: 200, offset: cur.offset)
            let total = try store.famousPeople(engine: engineFilter, limit: 1_000_000).count
            if !batch.isEmpty {
                let res = try FameLinesEngine(store: store).scan(root: root, famousIds: batch.map(\.id))
                for (r, f) in zip(res, batch) where r.verdict == .related || r.verdict == .potential {
                    m.discoveries += 1
                    try store.addMissionEvent(m.id, .discovery, "\(f.name): \(r.label) — \(r.verdict.label) (\(r.status.label)).", department: .famousRelatives, refType: "famous", refId: f.id)
                }
            }
            cur.offset += batch.count
            m.cursor = JSON.encode(cur)
            m.progress = total == 0 ? 1 : Double(cur.offset) / Double(total)
            return batch.count < 200

        case .verifyTree:
            let trees = m.params["treeIds"].map { $0.split(separator: ",").map(String.init) }
            let flags = try EvidenceLock.verify(store: store, treeIds: trees)
            let impossible = flags.filter { $0.severity == .impossible }.count
            let errors = flags.filter { $0.severity == .error }.count
            m.discoveries += impossible + errors
            try store.addMissionEvent(m.id, .note, "EvidenceLock checked the tree: \(impossible) impossible, \(errors) error, \(flags.count - impossible - errors) warning/info finding(s).", department: .evidenceVerification)
            for f in flags.prefix(50) where f.severity == .impossible || f.severity == .error {
                try store.addMissionEvent(m.id, .pending, f.message, department: .contradictions, refType: f.subjectType.rawValue, refId: f.subjectId)
            }
            if impossible + errors > 0 {
                try store.addNotification(kind: "conflict", title: "Conflicting family information", body: "\(impossible + errors) problem(s) need review in Evidence Center.", refType: "mission", refId: m.id)
            }
            return true

        case .duplicateScan:
            let trees = m.params["treeIds"].map { $0.split(separator: ",").map(String.init) }
            let n = try IdentityMatcher(store: store).proposeMerges(treeIds: trees)
            m.discoveries += n
            try store.addMissionEvent(m.id, .note, "\(n) possible duplicate pair(s) proposed for your review.", department: .duplicateDetection)
            return true

        case .identityLinking:
            let trees = (m.params["treeIds"] ?? "").split(separator: ",").map(String.init)
            let n = try FameLinesEngine(store: store).proposeIdentityLinks(userTreeIds: trees)
            m.discoveries += n
            try store.addMissionEvent(m.id, .note, "\(n) identity link(s) between your tree and research records proposed (confirm them in Evidence Center).", department: .duplicateDetection)
            return true

        case .dnaMatchReview:
            guard let root = m.params["root"] ?? root else { throw StoreError.invalid("Choose your root person first.") }
            var cur = JSON.decode(OffsetCursor.self, m.cursor) ?? OffsetCursor()
            let batch = try store.matches(limit: 10, offset: cur.offset)
            let total = try store.db.count("SELECT COUNT(*) FROM dna_matches")
            for match in batch {
                let rep = try ThruLinesEngine(store: store).analyse(matchId: match.id, rootPersonId: root, deep: m.params["deep"] == "1")
                if let best = rep.suggestions.first, best.tier != .inconsistentWithDNA {
                    m.discoveries += 1
                    try store.addMissionEvent(m.id, .discovery, "\(match.name) (\(Int(match.sharedCM)) cM): possible common ancestor \(best.ancestorName) — \(best.relationshipLabel); \(best.tier.label).",
                                              department: .dna, refType: "match", refId: match.id)
                    try store.addNotification(kind: "common-ancestor", title: "Potential common ancestor", body: "\(match.name) may connect through \(best.ancestorName). \(best.tier.label).", refType: "match", refId: match.id)
                } else if match.sharedCM >= 90 && match.treeId == nil {
                    try store.addMissionEvent(m.id, .pending, "\(match.name) shares \(Int(match.sharedCM)) cM (likely within 2nd–3rd cousin range) but has no linked tree.", department: .dna, refType: "match", refId: match.id)
                    try store.addNotification(kind: "dna-investigate", title: "DNA match requiring investigation", body: "\(match.name) shares \(Int(match.sharedCM)) cM; link their tree to find the common ancestor.", refType: "match", refId: match.id)
                }
            }
            cur.offset += batch.count
            m.cursor = JSON.encode(cur)
            m.progress = total == 0 ? 1 : Double(cur.offset) / Double(total)
            return batch.count < 10

        case .ancestorRecovery:
            guard let root = m.params["root"] ?? root else { throw StoreError.invalid("Choose your root person first.") }
            var cur = JSON.decode(QueueCursor.self, m.cursor) ?? QueueCursor()
            if cur.queue == nil {
                // Build the work list: ancestors (not living) with fewer than two recorded biological parents, nearest first.
                let g = try FamilyGraph.load(from: store)
                guard let r = g.node(root) else { throw StoreError.notFound("root") }
                let anc = g.ancestors(of: r, filter: .biological).depth.sorted { $0.value < $1.value }
                cur.queue = anc.filter { g.parents[$0.key].filter { $0.parentType.isGenetic }.count < 2 }.map { g.nodes[$0.key].id }
                try store.addMissionEvent(m.id, .note, "\(cur.queue!.count) ancestor(s) have missing parents.", department: .genealogy)
            }
            let queue = cur.queue ?? []
            guard cur.index < queue.count else { return true }
            let pid = queue[cur.index]
            cur.index += 1
            m.cursor = JSON.encode(cur)
            m.progress = Double(cur.index) / Double(max(queue.count, 1))
            guard let p = try store.person(pid) else { return cur.index >= queue.count }
            // Local evidence first: other trees that contain the same person with parents.
            for (q, s) in try IdentityMatcher(store: store).candidates(for: p, excludeTree: p.treeId, limit: 3) {
                let parents = try store.parentEdges(of: q.id).compactMap { try store.person($0.personA) }
                guard !parents.isEmpty else { continue }
                let key = "parents-of:\(p.id):\(q.id)"
                if try store.candidateExists(kind: .parentLink, subjectId: p.id, key: key) { continue }
                try store.addCandidate(ResearchCandidate(kind: .parentLink, subjectId: p.id, title: key,
                    rationale: "Another tree has \(q.displayName) (\(s.points) points: \(s.reasons.joined(separator: ", "))) with parents " +
                        parents.map { "\($0.displayName) (\($0.lifespan))" }.joined(separator: " and ") + ". Review before adding.",
                    payload: ["matchedPerson": q.id, "parents": parents.map(\.id).joined(separator: ",")]))
                m.discoveries += 1
                try store.addMissionEvent(m.id, .discovery, "Candidate parents for \(p.displayName) found in another tree (pending your review).", department: .genealogy, refType: "person", refId: p.id)
            }
            // Then public record searches (never for living people).
            do { try Privacy.assertResearchable(p, store: store) } catch {
                try store.addMissionEvent(m.id, .note, "\(error)", department: .genealogy)
                return cur.index >= queue.count
            }
            let query = Privacy.redactedQuery(for: p)
            let sources = RecordSources(http: http, naraAPIKey: naraAPIKey)
            for provider in [ResearchProvider.wikiTree, .internetArchive, .chroniclingAmerica] {
                do {
                    let hits = try await sources.search(provider, query: query, limit: 5)
                    m.searches += 1
                    for h in hits {
                        let rid = try store.saveResearchResult(h, query: query, missionId: m.id, personId: p.id)
                        let key = "lead:\(provider.rawValue):\(h.recordId)"
                        if try store.candidateExists(kind: .recordLead, subjectId: p.id, key: key) { continue }
                        try store.addCandidate(ResearchCandidate(kind: .recordLead, subjectId: p.id, title: key,
                            rationale: "\(provider.name): “\(h.title)” \(h.snippet.map { "— \($0.prefix(160))" } ?? ""). A lead only until you review the record.",
                            payload: ["resultId": rid, "url": h.url]))
                    }
                    if !hits.isEmpty {
                        try store.addMissionEvent(m.id, .search, "\(provider.name): \(hits.count) record lead(s) for \(p.displayName).", department: .genealogy, refType: "person", refId: p.id)
                    }
                } catch let e as ResearchError where e == .onlineResearchDisabled {
                    throw e
                } catch {
                    m.failures += 1
                    try store.addMissionEvent(m.id, .failure, "\(provider.name): \(error)", department: .genealogy)
                }
            }
            return cur.index >= queue.count

        case .recordSearch:
            let query: String
            var personId: String?
            if let pid = m.params["personId"], let p = try store.person(pid) {
                try Privacy.assertResearchable(p, store: store)
                query = (m.params["terms"].map { Privacy.redactedQuery(for: p) + " " + $0 }) ?? Privacy.redactedQuery(for: p)
                personId = pid
            } else if let q = m.params["query"] {
                query = q
            } else { throw StoreError.invalid("No search query") }
            let providers = (m.params["providers"] ?? "wikidata,wikipedia,libraryOfCongress,chroniclingAmerica,internetArchive,wikiTree")
                .split(separator: ",").compactMap { ResearchProvider(rawValue: String($0)) }
            var cur = JSON.decode(OffsetCursor.self, m.cursor) ?? OffsetCursor()
            guard cur.offset < providers.count else { return true }
            let provider = providers[cur.offset]
            cur.offset += 1
            m.cursor = JSON.encode(cur)
            m.progress = Double(cur.offset) / Double(providers.count)
            do {
                let hits = try await RecordSources(http: http, naraAPIKey: naraAPIKey).search(provider, query: query, limit: 10)
                m.searches += 1
                for h in hits { try store.saveResearchResult(h, query: query, missionId: m.id, personId: personId) }
                try store.addMissionEvent(m.id, .search, "\(provider.name): \(hits.count) result(s) for “\(query)”.", department: m.department)
            } catch let e as ResearchError where e == .onlineResearchDisabled {
                throw e
            } catch {
                m.failures += 1
                try store.addMissionEvent(m.id, .failure, "\(provider.name): \(error)", department: m.department)
            }
            return cur.offset >= providers.count
        }
    }
}
