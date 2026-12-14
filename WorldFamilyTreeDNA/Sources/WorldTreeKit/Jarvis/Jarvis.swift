import Foundation

public enum MemoryKind: String, CaseIterable, Codable, Sendable {
    case discovery, assignment, confirmed, rejected, missing, conflict, dnaMatch, document, famous, preference, conversation
    public var label: String {
        switch self {
        case .discovery: return "Discoveries"
        case .assignment: return "Research assignments"
        case .confirmed: return "Confirmed ancestors"
        case .rejected: return "Rejected hypotheses"
        case .missing: return "Missing relatives"
        case .conflict: return "Conflicting information"
        case .dnaMatch: return "DNA matches"
        case .document: return "Historical documents"
        case .famous: return "Famous connections"
        case .preference: return "Research preferences"
        case .conversation: return "Conversation"
        }
    }
}

public struct MemoryItem: Identifiable, Sendable {
    public var id: String
    public var kind: MemoryKind
    public var subject: String
    public var content: String
    public var refType: String?
    public var refId: String?
    public var createdAt: Date
}

extension WorldStore {
    public func remember(kind: MemoryKind, subject: String, content: String, refType: String? = nil, refId: String? = nil) throws {
        try db.run("INSERT INTO jarvis_memory (id, kind, subject, content, ref_type, ref_id, created_at) VALUES (?,?,?,?,?,?,?)",
                   WTID.make(), kind.rawValue, subject, content, refType, refId, nowString)
    }

    public func memory(kinds: [MemoryKind]? = nil, limit: Int = 100) throws -> [MemoryItem] {
        var sql = "SELECT * FROM jarvis_memory"
        var p: [SQLBindable] = []
        if let kinds { sql += " WHERE kind IN (\(Array(repeating: "?", count: kinds.count).joined(separator: ",")))"; p = kinds.map(\.rawValue) }
        sql += " ORDER BY created_at DESC LIMIT ?"
        p.append(limit)
        return try db.query(sql, params: p).map {
            MemoryItem(id: $0.text("id"), kind: MemoryKind(rawValue: $0.text("kind")) ?? .conversation, subject: $0.text("subject"), content: $0.text("content"),
                       refType: $0.string("ref_type"), refId: $0.string("ref_id"), createdAt: ISO8601.date($0.text("created_at")) ?? Date())
        }
    }

    public func forget(_ id: String) throws { try db.run("DELETE FROM jarvis_memory WHERE id = ?", id) }
}

/// A J.A.R.V.I.S. answer. `facts` are statements taken from the database with the record they came from;
/// the text never contains a fact that is not in `facts` or derived by a deterministic calculation.
public struct JarvisReply: Sendable {
    public struct Fact: Sendable, Identifiable {
        public var id: String { "\(refType ?? "")|\(refId ?? "")|\(statement)" }
        public var statement: String
        public var refType: String?
        public var refId: String?
    }
    public enum Link: Sendable, Hashable { case person(String), famous(String), match(String), mission(String), evidence, discovery }
    public var text: String
    public var facts: [Fact] = []
    public var links: [Link] = []
    public var missionsCreated: [String] = []
    public var intent: String
}

/// J.A.R.V.I.S. — the genealogy companion. It understands research commands, answers from the local database,
/// runs deterministic engines (relationships, ThruLines, FameLines, EvidenceLock) and creates research missions.
/// An optional on-device language model may rephrase replies in the app, but never supplies facts.
public final class Jarvis: @unchecked Sendable {
    let store: WorldStore
    let missions: MissionEngine?
    let wikidata: WikidataClient?

    public init(store: WorldStore, missions: MissionEngine?, wikidata: WikidataClient? = nil) {
        self.store = store; self.missions = missions; self.wikidata = wikidata
    }

    var root: String? { store.setting("root.person") }

    public static let examples = [
        "Research my entire family tree.", "Find my missing biological ancestors.", "Find everyone famous who is related to me.",
        "Research every American president.", "Find my connection to European royalty.", "Research my ancestors before the year 1500.",
        "Search for my connections to Ancient Egypt.", "Find famous actors who share a common ancestor with me.",
        "Investigate DNA match <name>.", "Find additional evidence for <person>.", "Explain exactly how I am related to <person>.",
        "Continue researching.", "What do you remember?",
    ]

    public func handle(_ input: String) async throws -> JarvisReply {
        let text = input.trimmed
        try store.remember(kind: .conversation, subject: "You", content: text)
        let reply = try await route(text)
        try store.remember(kind: .conversation, subject: "J.A.R.V.I.S.", content: reply.text)
        return reply
    }

    func match(_ text: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    func requireRoot() throws -> String {
        guard let r = root, try store.person(r) != nil else {
            throw StoreError.invalid("Choose who you are first: open Family Tree, select your own profile and tap “Set as me”.")
        }
        return r
    }

    func findPerson(_ name: String) throws -> Person? {
        let cleaned = name.trimmingCharacters(in: CharacterSet(charactersIn: " .?!\"'")).replacingOccurrences(of: "^(my |the )", with: "", options: [.regularExpression, .caseInsensitive])
        let hits = try store.searchPersons(cleaned, limit: 20)
        let refTree = store.setting("fame.referenceTree")
        let norm = cleaned.normalizedForMatching
        return hits.first { Self.fullKey($0) == norm && $0.treeId != refTree } ?? hits.first { Self.fullKey($0) == norm }
            ?? hits.first { $0.treeId != refTree } ?? hits.first
    }

    static func fullKey(_ p: Person) -> String { "\(p.givenName) \(p.surname)".normalizedForMatching }

    func newMission(_ title: String, _ kind: MissionKind, _ dept: Department, _ params: [String: String], into reply: inout JarvisReply) throws {
        if let existing = try store.missions(states: [.queued, .running, .paused]).first(where: { $0.kind == kind && $0.params == params }) {
            reply.links.append(.mission(existing.id))
            return
        }
        let m = try store.createMission(title: title, kind: kind, department: dept, params: params)
        reply.missionsCreated.append(m.id)
        reply.links.append(.mission(m.id))
    }

    func onlineNote() -> String {
        store.boolSetting("research.online") ? "" : "\nOnline research is off, so missions that need outside sources will wait until you enable it in Settings → Privacy."
    }

    func route(_ t: String) async throws -> JarvisReply {
        let lower = t.lowercased()

        // Relationship explanation.
        if let m = match(t, #"(?:how\s+(?:am\s+i|are\s+we)|explain.*how\s+i\s+am)\s+related\s+to\s+(.+)"#) ?? match(t, #"relationship\s+(?:to|with)\s+(.+)"#) {
            return try explainRelationship(to: m[1])
        }
        // DNA match investigation.
        if let m = match(t, #"(?:investigate|analy[sz]e|review)\s+(?:this\s+)?(?:dna\s+)?match\s+(?:named\s+|with\s+)?(.+)"#) {
            return try investigateMatch(m[1])
        }
        if lower.contains("dna match") && (lower.contains("all") || lower.contains("every")) {
            var r = JarvisReply(text: "", intent: "dnaMatchReview")
            let root = try requireRoot()
            try newMission("Research all imported DNA matches", .dnaMatchReview, .dna, ["root": root], into: &r)
            let n = try store.db.count("SELECT COUNT(*) FROM dna_matches")
            r.text = "I've queued a review of all \(n) DNA match(es): each one is run through ThruLines against your tree."
            return r
        }
        // Additional evidence.
        if let m = match(t, #"(?:find|search\s+for|look\s+for)\s+(?:additional|more|new)?\s*(?:evidence|records|sources|documents)\s+(?:for|about|on)\s+(.+)"#) {
            return try evidenceSearch(m[1])
        }
        // Ancestors before a year.
        if let m = match(t, #"ancestors?\s+(?:born\s+)?before\s+(?:the\s+year\s+)?(\d{1,4})"#), let year = Int(m[1]) {
            return try ancestorsBefore(year)
        }
        if lower.contains("president") { return try collectionMission(names: ["Presidents of the United States"], engine: .president, intent: "presidents") }
        if lower.contains("royal") || lower.contains("monarch") || lower.contains("king") || lower.contains("queen") || lower.contains("nobility") {
            return try collectionMission(names: ["Monarchs of England", "House of Windsor", "Kings of France", "Holy Roman Emperors"], engine: .royal, intent: "royal")
        }
        if lower.contains("egypt") || lower.contains("pharaoh") { return try collectionMission(names: ["Pharaohs of Egypt"], engine: .ancient, intent: "ancientEgypt") }
        if lower.contains("roman") || lower.contains("ancient") || lower.contains("greek") {
            return try collectionMission(names: ["Roman emperors", "Ancient philosophers"], engine: .ancient, intent: "ancient")
        }
        if lower.contains("bible") || lower.contains("biblical") {
            return try collectionMission(names: ["Figures in the Bible (textual genealogy)"], engine: .biblical, intent: "biblical")
        }
        if lower.contains("actor") || lower.contains("actress") || lower.contains("hollywood") || lower.contains("marvel") || lower.contains("mcu") {
            let names = lower.contains("marvel") || lower.contains("mcu") ? ["Marvel Cinematic Universe cast"] : ["Marvel Cinematic Universe cast", "Film actors (most documented)"]
            return try collectionMission(names: names, engine: .hollywood, intent: "hollywood")
        }
        if lower.contains("famous") || lower.contains("celebrit") {
            return try famousOverview()
        }
        if lower.contains("missing") || lower.contains("unknown parent") || lower.contains("biological ancestor") {
            return try missingAncestors()
        }
        if lower.contains("research") && (lower.contains("tree") || lower.contains("family")) {
            return try researchTree()
        }
        if lower.contains("verify") || lower.contains("check my tree") || lower.contains("contradiction") || lower.contains("conflict") {
            var r = JarvisReply(text: "", intent: "verify")
            try newMission("Verify every relationship in my tree", .verifyTree, .evidenceVerification, [:], into: &r)
            r.text = "EvidenceLock will check every relationship for impossible dates, circular ancestry, contradictory parentage and unsupported links. Findings appear in Evidence Center."
            return r
        }
        if lower.contains("continue") || lower.contains("resume") || lower.contains("keep researching") {
            let paused = try store.missions(states: [.paused, .failed])
            for m in paused { try missions?.resume(m.id) }
            let active = try store.missions(states: [.queued, .running])
            return JarvisReply(text: "Resuming research: \(active.count) mission(s) queued. I work while the app is open and in the short background windows iOS grants; progress is saved after every step." + onlineNote(),
                               links: active.map { .mission($0.id) }, intent: "resume")
        }
        if lower.contains("remember") || lower.contains("memory") || lower.contains("previous discover") {
            let items = try store.memory(kinds: MemoryKind.allCases.filter { $0 != .conversation }, limit: 12)
            if items.isEmpty { return JarvisReply(text: "I have no stored discoveries or assignments yet.", intent: "memory") }
            return JarvisReply(text: "Here is what I have on record:\n" + items.map { "• [\($0.kind.label)] \($0.subject): \($0.content)" }.joined(separator: "\n"),
                               facts: items.map { .init(statement: $0.content, refType: $0.refType, refId: $0.refId) }, intent: "memory")
        }
        if lower.contains("status") || lower.contains("progress") || lower.contains("working on") || lower.contains("what are you doing") {
            let ms = try store.missions(states: [.queued, .running, .paused])
            if ms.isEmpty { return JarvisReply(text: "No research missions are active.", intent: "status") }
            return JarvisReply(text: ms.map { "• \($0.title): \($0.state.rawValue), \(Int($0.progress * 100))% — \($0.searches) searches, \($0.discoveries) discoveries" }.joined(separator: "\n"),
                               links: ms.map { .mission($0.id) }, intent: "status")
        }
        if lower.contains("how many") || lower.contains("statistic") || lower.contains("summary") {
            let s = try store.statistics()
            return JarvisReply(text: "Your database holds \(s.persons) people, \(s.relationships) relationships, \(s.sources) sources and \(s.citations) citations; \(s.dnaMatches) DNA matches; \(s.famousIndexed) notable people indexed (\(s.famousResearched) with researched ancestry); \(s.openFlags) open EvidenceLock finding(s)." + (s.oldestBirthYear.map { " Your earliest dated ancestor-tree birth year is \($0 < 0 ? "\(-$0) BCE" : String($0))." } ?? ""),
                               intent: "stats")
        }
        if let m = match(t, #"(?:connection|related|relationship)\s+to\s+(.+)"#) {
            return try await famousConnection(m[1])
        }
        if let m = match(t, #"(?:who\s+(?:is|was)|tell\s+me\s+about)\s+(.+)"#) {
            return try describePerson(m[1])
        }
        return JarvisReply(text: "I can research your tree, DNA matches and famous connections using the records on this device and authorised sources. Try:\n" +
                           Self.examples.map { "• \($0)" }.joined(separator: "\n"), intent: "help")
    }

    // MARK: Intents

    func explainRelationship(to name: String) throws -> JarvisReply {
        let root = try requireRoot()
        guard let target = try findPerson(name) else { return JarvisReply(text: "I couldn't find anyone called “\(name.trimmed)” in your records.", intent: "relationship") }
        let graph = try FamilyGraph.load(from: store)
        let res = RelationshipEngine(graph: graph).relationship(from: root, to: target.id)
        var r = JarvisReply(text: "", intent: "relationship")
        r.links = [.person(target.id)]
        guard let p = res.primary else {
            r.text = res.kind == .marriage ? "\(target.displayName) is your \(res.label). \(res.marriageVia ?? "")" : "I found no documented connection between you and \(target.displayName)."
            return r
        }
        let names = p.personIds.compactMap { graph.node($0).map { graph.nodes[$0].name } }
        let ca = p.commonAncestorIds.compactMap { graph.node($0).map { graph.nodes[$0].name } }.joined(separator: " and ")
        var lines = ["\(target.displayName) is your \(res.label)."]
        if p.generationsA > 0 && p.generationsB > 0 {
            lines.append("Common ancestor\(p.commonAncestorIds.count > 1 ? "s" : ""): \(ca) — \(p.generationsA) generation(s) above you and \(p.generationsB) above \(target.displayName).")
        }
        lines.append("Path: " + names.joined(separator: " → "))
        lines.append("Evidence: the weakest link is “\(p.status.label)”." + (p.layers.isEmpty ? "" : " The path uses \(p.layers.map(\.label).joined(separator: ", ")) links, so it is not proven biological ancestry."))
        if !res.alternatives.isEmpty { lines.append("There \(res.alternatives.count == 1 ? "is 1 other path" : "are \(res.alternatives.count) other paths"): " + res.alternatives.map(\.label).joined(separator: "; ") + ".") }
        r.text = lines.joined(separator: "\n")
        r.facts = zip(p.relationshipIds, p.relationshipIds.indices).map { rid, i in .init(statement: "Link \(i + 1) of the path", refType: "relationship", refId: rid) }
        return r
    }

    func investigateMatch(_ name: String) throws -> JarvisReply {
        let root = try requireRoot()
        guard let m = try store.match(named: name.trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))) else {
            return JarvisReply(text: "No DNA match named “\(name.trimmed)” has been imported or recorded.", intent: "dnaMatch")
        }
        let rep = try ThruLinesEngine(store: store).analyse(matchId: m.id, rootPersonId: root)
        var lines = ["\(m.name) shares \(String(format: "%.0f", m.sharedCM)) cM with you."]
        let est = rep.estimates.prefix(4).map { "\($0.model.symmetricLabel) (model range \(Int($0.simulatedRange.lowerBound))–\(Int($0.simulatedRange.upperBound)) cM)" }
        lines.append("Relationships consistent with that amount (inheritance model, not calibrated): " + est.joined(separator: "; ") + ".")
        lines.append(rep.message)
        for s in rep.suggestions.prefix(3) {
            lines.append("• \(s.ancestorName): \(m.name) would be your \(s.relationshipLabel) — \(s.tier.label).")
        }
        if !rep.researchGaps.isEmpty { lines.append("Research gaps: " + rep.researchGaps.prefix(3).joined(separator: " ")) }
        try store.remember(kind: .dnaMatch, subject: m.name, content: rep.suggestions.first.map { "Possible common ancestor \($0.ancestorName) (\($0.tier.label))" } ?? rep.message,
                           refType: "match", refId: m.id)
        return JarvisReply(text: lines.joined(separator: "\n"), links: [.match(m.id)], intent: "dnaMatch")
    }

    func evidenceSearch(_ name: String) throws -> JarvisReply {
        guard let p = try findPerson(name) else { return JarvisReply(text: "I couldn't find “\(name.trimmed)” in your records.", intent: "evidence") }
        var r = JarvisReply(text: "", intent: "evidence")
        r.links = [.person(p.id)]
        if Privacy.isPresumedLiving(p, now: store.clock.now()) {
            r.text = "\(p.displayName) may be living, so I won't search outside sources for them. I can only use what is already on your device."
            return r
        }
        try newMission("Find additional evidence for \(p.displayName)", .recordSearch, .documentAnalysis, ["personId": p.id], into: &r)
        let cites = try store.citations(subjectType: .person, subjectId: p.id).count
        r.text = "\(p.displayName) (\(p.lifespan)) currently has \(cites) citation(s). I've queued searches of Wikidata, Wikipedia, the Library of Congress, Chronicling America, the Internet Archive and WikiTree using only their name and birth year. Results are saved as leads in Research History; nothing is added to your tree until you attach a record." + onlineNote()
        return r
    }

    func ancestorsBefore(_ year: Int) throws -> JarvisReply {
        let root = try requireRoot()
        let graph = try FamilyGraph.load(from: store)
        guard let r = graph.node(root) else { throw StoreError.notFound("root") }
        let anc = graph.ancestors(of: r, filter: .familial).depth
        let early = anc.keys.filter { (graph.nodes[$0].birthYear ?? Int.max) < year }.sorted { (graph.nodes[$0].birthYear ?? 0) < (graph.nodes[$1].birthYear ?? 0) }
        var reply = JarvisReply(text: "", intent: "ancestorsBefore")
        if early.isEmpty {
            reply.text = "None of your documented ancestors has a recorded birth year before \(year). Your tree reaches \(anc.values.max() ?? 0) generation(s) back. I can look for missing parents at the top of your tree."
            try newMission("Research missing ancestors", .ancestorRecovery, .genealogy, ["root": root], into: &reply)
            return reply
        }
        reply.text = "\(early.count) documented ancestor(s) were born before \(year):\n" + early.prefix(12).map {
            let n = graph.nodes[$0]; return "• \(n.name) (b. \(n.birthYear.map { $0 < 0 ? "\(-$0) BCE" : String($0) } ?? "?")), \(anc[$0]!) generations back"
        }.joined(separator: "\n")
        reply.links = early.prefix(12).map { .person(graph.nodes[$0].id) }
        return reply
    }

    func collectionMission(names: [String], engine: FameEngine, intent: String) throws -> JarvisReply {
        let fame = FameLinesEngine(store: store)
        try fame.seedBuiltinCollections()
        var r = JarvisReply(text: "", intent: intent)
        let cols = try store.collections(engine: engine).filter { names.contains($0.name) }
        for c in cols {
            try newMission("Index \(c.name)", .indexCollection, engine == .president ? .presidential : engine == .royal ? .royal : engine == .hollywood ? .celebrity : engine == .biblical ? .biblical : .ancientHistory,
                           ["collectionId": c.id, "maxPeople": engine == .president ? "60" : "100"], into: &r)
        }
        var lines = ["\(engine.title): I've queued indexing of " + cols.map(\.name).joined(separator: ", ") + " from Wikidata, followed by a comparison with your tree."]
        if let root {
            let found = try store.fameResults(root: root, verdicts: [.related, .potential, .nonHistorical], engine: engine, limit: 10)
            if found.isEmpty { lines.append("No \(engine.title) connections are documented in your tree yet.") }
            for (res, f) in found {
                lines.append("• \(f.name): \(res.label) (\(res.verdict == .related ? res.status.label : res.verdict.label))")
                r.links.append(.famous(f.id))
            }
        }
        if engine == .biblical || engine == .ancient {
            lines.append("Traditional, textual, legendary and mythological genealogies are kept separate and are never presented as proven biological ancestry.")
        }
        lines.append("A connection can only appear once your documented tree and theirs reach the same ancestor; I don't fill gaps with invented people.")
        r.text = lines.joined(separator: "\n") + onlineNote()
        return r
    }

    func famousOverview() throws -> JarvisReply {
        let root = try requireRoot()
        var r = JarvisReply(text: "", intent: "famous")
        try newMission("Find everyone famous related to me", .fameScan, .famousRelatives, ["root": root], into: &r)
        let cov = try store.fameCoverage(root: root)
        let found = try store.fameResults(root: root, verdicts: [.related, .potential], limit: 10)
        var lines = ["I'm comparing your tree with all \(cov.totalIndexed) notable people indexed on this device."]
        if found.isEmpty { lines.append("So far no documented connection has been found.") }
        for (res, f) in found { lines.append("• \(f.name): \(res.label) — \(res.verdict == .related ? res.status.label : res.verdict.label)"); r.links.append(.famous(f.id)) }
        lines.append(cov.statement)
        r.text = lines.joined(separator: "\n")
        return r
    }

    func missingAncestors() throws -> JarvisReply {
        let root = try requireRoot()
        let graph = try FamilyGraph.load(from: store)
        guard let rn = graph.node(root) else { throw StoreError.notFound("root") }
        let anc = graph.ancestors(of: rn, filter: .biological).depth
        let gaps = anc.filter { graph.parents[$0.key].filter { $0.parentType.isGenetic }.count < 2 }.sorted { $0.value < $1.value }
        var r = JarvisReply(text: "", intent: "missing")
        try newMission("Find my missing biological ancestors", .ancestorRecovery, .biologicalFamily, ["root": root], into: &r)
        let list = gaps.prefix(8).map { "• \(graph.nodes[$0.key].name) (generation \($0.value)): \(2 - graph.parents[$0.key].filter { $0.parentType.isGenetic }.count) parent(s) unknown" }
        r.text = "\(gaps.count) of your biological ancestors have at least one unknown parent:\n" + list.joined(separator: "\n") +
            "\nI'll look for candidates in your other trees and in public records. Candidates go to the Ancestor Recovery workspace — never straight into your verified tree." + onlineNote()
        for (n, _) in gaps.prefix(20) { try store.remember(kind: .missing, subject: graph.nodes[n].name, content: "Missing parent(s)", refType: "person", refId: graph.nodes[n].id) }
        return r
    }

    func researchTree() throws -> JarvisReply {
        let root = try requireRoot()
        var r = JarvisReply(text: "", intent: "researchTree")
        try newMission("Research missing ancestors", .ancestorRecovery, .genealogy, ["root": root], into: &r)
        try newMission("Verify every relationship in my tree", .verifyTree, .evidenceVerification, [:], into: &r)
        try newMission("Detect duplicate people", .duplicateScan, .duplicateDetection, [:], into: &r)
        try newMission("Find everyone famous related to me", .fameScan, .famousRelatives, ["root": root], into: &r)
        let s = try store.statistics()
        r.text = "Starting a full research programme on your \(s.persons)-person database: missing ancestors, EvidenceLock verification, duplicate detection and a FameLines comparison. Follow it in Discovery Center." + onlineNote()
        return r
    }

    func describePerson(_ name: String) throws -> JarvisReply {
        guard let p = try findPerson(name) else { return JarvisReply(text: "I couldn't find “\(name.trimmed)” in your records.", intent: "person") }
        let parents = try store.parentEdges(of: p.id).compactMap { e in try store.person(e.personA).map { "\($0.displayName) (\(e.parentType.label.lowercased()), \(e.status.shortLabel.lowercased()))" } }
        let cites = try store.citations(subjectType: .person, subjectId: p.id).count
        var lines = ["\(p.displayName)\(p.lifespan.isEmpty ? "" : " (\(p.lifespan))")."]
        if let bp = p.birthPlace { lines.append("Born in \(bp).") }
        if let dp = p.deathPlace { lines.append("Died in \(dp).") }
        lines.append(parents.isEmpty ? "No parents are recorded." : "Parents: " + parents.joined(separator: "; ") + ".")
        lines.append("\(cites) citation(s) on file.")
        if let f = try store.famous(personId: p.id) { lines.append("Indexed in FameLines: \(f.profession ?? f.description ?? f.name).") }
        return JarvisReply(text: lines.joined(separator: "\n"), facts: [.init(statement: p.displayName, refType: "person", refId: p.id)], links: [.person(p.id)], intent: "person")
    }

    func famousConnection(_ name: String) async throws -> JarvisReply {
        let root = try requireRoot()
        let clean = name.trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
        if let f = try store.famousPeople(search: clean, limit: 1).first {
            let res = try FameLinesEngine(store: store).scan(root: root, famousIds: [f.id]).first!
            var r = JarvisReply(text: "\(f.name): \(res.label). Status: \(res.verdict == .related ? res.status.label : res.verdict.label)." +
                                (res.missingEvidence.isEmpty ? "" : "\nMissing evidence:\n" + res.missingEvidence.prefix(5).map { "• \($0)" }.joined(separator: "\n")),
                                links: [.famous(f.id)], intent: "famousConnection")
            if f.researchStatus == "indexed" {
                try newMission("Research the ancestry of \(f.name)", .famousAncestry, .famousRelatives, ["famousId": f.id, "maxPeople": "500"], into: &r)
                r.text += "\nI've queued research into \(f.name)'s documented ancestry to look for a shared ancestor." + onlineNote()
            }
            return r
        }
        guard let wikidata, store.boolSetting("research.online") else {
            return JarvisReply(text: "“\(clean)” is not in the famous index yet. Turn on online research so I can look them up on Wikidata.", intent: "famousConnection")
        }
        guard let hit = try await wikidata.search(clean, limit: 5).first, let wp = try await wikidata.people([hit.qid]).first(where: { $0.isHuman }) else {
            return JarvisReply(text: "Wikidata has no person matching “\(clean)”.", intent: "famousConnection")
        }
        let labels = try await wikidata.labels(wp.occupationQids.prefix(3) + wp.citizenshipQids.prefix(1) + [wp.birthPlaceQid, wp.deathPlaceQid].compactMap { $0 })
        let f = try FameLinesEngine(store: store).index(wp, engine: .general, labels: labels)
        var r = JarvisReply(text: "", links: [.famous(f.id)], intent: "famousConnection")
        try newMission("Research the ancestry of \(f.name)", .famousAncestry, .famousRelatives, ["famousId": f.id, "maxPeople": "500"], into: &r)
        r.text = "I've added \(f.name) (\(wp.description ?? wp.qid)) to the famous index from Wikidata and queued research into their documented ancestry. When it finishes I'll compare it with your tree."
        r.facts = [.init(statement: "\(f.name) — Wikidata \(wp.qid)", refType: "famous", refId: f.id)]
        return r
    }
}
