import XCTest
@testable import WorldTreeKit

/// Builds small synthetic families and checks relationship mathematics.
final class RelationshipTests: XCTestCase {
    var s: WorldStore!
    var t = ""
    override func setUpWithError() throws { s = try makeStore(); t = try s.createTree(name: "Rel", kind: .personal).id }

    func p(_ n: String, _ sex: Sex = .unknown, _ b: String? = nil) throws -> String { try addPerson(s, t, n, "Test", sex, birth: b) }
    func child(of a: String, _ b: String?, _ n: String, _ sex: Sex = .unknown, type: ParentType = .biological) throws -> String {
        let c = try p(n, sex)
        try s.addParent(a, child: c, type: type)
        if let b { try s.addParent(b, child: c, type: type); try s.addPartner(a, b) }
        return c
    }
    func rel(_ a: String, _ b: String) throws -> RelationshipResult { RelationshipEngine(graph: try FamilyGraph.load(from: s)).relationship(from: a, to: b) }

    func testCousinsSiblingsHalfAndDirect() throws {
        let gf = try p("GF", .male), gm = try p("GM", .female)
        let a = try child(of: gf, gm, "A", .male), b = try child(of: gf, gm, "B", .female)
        let a1 = try child(of: a, nil, "A1"), b1 = try child(of: b, nil, "B1", .female)
        let a2 = try child(of: a1, nil, "A2"), b2 = try child(of: b1, nil, "B2")
        XCTAssertEqual(try rel(a, b).label, "sister")
        XCTAssertEqual(try rel(a1, b1).label, "1st cousin")
        XCTAssertEqual(try rel(a2, b1).label, "1st cousin once removed")
        XCTAssertEqual(try rel(a2, b2).label, "2nd cousin")
        XCTAssertEqual(try rel(a2, gm).label, "great-grandmother")
        XCTAssertEqual(try rel(gf, b2).label, "great-grandchild")
        XCTAssertEqual(try rel(a1, b).label, "aunt")
        XCTAssertEqual(try rel(b, a2).label, "great-niece/nephew")
        let r = try rel(a2, b2)
        XCTAssertEqual(Set(r.primary!.commonAncestorIds), [gf, gm], "full cousins share a couple")
        XCTAssertEqual(r.primary!.personIds.first, a2); XCTAssertEqual(r.primary!.personIds.last, b2)
        // Half relationships: new partner of GF.
        let gm2 = try p("GM2", .female)
        let h = try child(of: gf, gm2, "H", .male)
        XCTAssertEqual(try rel(a, h).label, "half-brother")
        let h1 = try child(of: h, nil, "H1")
        XCTAssertEqual(try rel(a1, h1).label, "half-1st cousin")
    }

    func testDeepGenerationsNoLimit() throws {
        // Two lines of 30 generations from one couple: 29th cousins.
        let top = try p("Top", .male), topW = try p("TopW", .female)
        var l = try child(of: top, topW, "L0"), r = try child(of: top, topW, "R0")
        for i in 1..<30 { l = try child(of: l, nil, "L\(i)"); r = try child(of: r, nil, "R\(i)") }
        let res = try rel(l, r)
        XCTAssertEqual(res.label, "29th cousin")
        XCTAssertEqual(res.primary?.generationsA, 30)
        XCTAssertEqual(try rel(l, top).label, "28th great-grandfather")
    }

    func testPedigreeCollapseAndDoubleCousins() throws {
        // Two brothers marry two sisters: their children are double first cousins (two independent couples).
        let f1 = try p("F1", .male), m1 = try p("M1", .female), f2 = try p("F2", .male), m2 = try p("M2", .female)
        let bro1 = try child(of: f1, m1, "Bro1", .male), bro2 = try child(of: f1, m1, "Bro2", .male)
        let sis1 = try child(of: f2, m2, "Sis1", .female), sis2 = try child(of: f2, m2, "Sis2", .female)
        let c1 = try child(of: bro1, sis1, "C1"), c2 = try child(of: bro2, sis2, "C2")
        let r = try rel(c1, c2)
        XCTAssertEqual(r.label, "1st cousin")
        XCTAssertEqual(r.alternatives.count, 1, "double first cousins have two independent paths")
        XCTAssertEqual(r.alternatives[0].label, "1st cousin")
        // Cousin marriage: child of C1 × C2 reaches F1 by two routes but F1 appears once.
        let x = try child(of: c1, c2, "X")
        let anc = try FamilyGraph.load(from: s).ancestors(of: try FamilyGraph.load(from: s).node(x)!)
        XCTAssertEqual(anc.depth.count, 11, "X + 2 parents + 4 grandparents + 4 great-grandparents, each counted once")
    }

    func testAdoptiveStepAndMarriage() throws {
        let dad = try p("Dad", .male), mom = try p("Mom", .female)
        let kid = try child(of: dad, mom, "Kid", .female)
        let adopted = try child(of: dad, mom, "Adopted", .male, type: .adoptive)
        XCTAssertEqual(try rel(kid, adopted).label, "adoptive brother")
        XCTAssertEqual(try rel(kid, adopted).kind, .adoptive)
        let stepMom = try p("StepMom", .female)
        try s.addPartner(dad, stepMom)
        XCTAssertEqual(try rel(kid, stepMom).label, "stepmother")
        XCTAssertEqual(try rel(kid, stepMom).kind, .marriage)
        let spouse = try p("Spouse", .male)
        try s.addPartner(kid, spouse)
        XCTAssertEqual(try rel(mom, spouse).label, "son-in-law")
        XCTAssertEqual(try rel(spouse, dad).label, "father-in-law")
        let stranger = try p("Stranger")
        XCTAssertEqual(try rel(kid, stranger).kind, .none)
    }

    func testCircularAncestryRejected() throws {
        let a = try p("A"), b = try child(of: a, nil, "B"), c = try child(of: b, nil, "C")
        XCTAssertThrowsError(try s.addParent(c, child: a)) { e in
            guard case StoreError.circularAncestry = e else { return XCTFail("\(e)") }
        }
        XCTAssertThrowsError(try s.addParent(a, child: a))
        XCTAssertEqual(try FamilyGraph.load(from: s).findCycles().count, 0)
    }

    func testDisprovenLinksAreIgnored() throws {
        let a = try p("A"), b = try child(of: a, nil, "B"), c = try child(of: a, nil, "C")
        var e = try s.parentEdges(of: c).first!
        e.status = .disproven
        try s.updateRelationship(e)
        XCTAssertEqual(try rel(b, c).kind, .none)
    }

    func testChangingRootDoesNotChangeData() throws {
        let a = try p("A"), b = try child(of: a, nil, "B")
        let before = try s.relationshipCount()
        try s.setRoot(treeId: t, personId: b)
        try s.setRoot(treeId: t, personId: a)
        XCTAssertEqual(try s.relationshipCount(), before)
        XCTAssertEqual(try rel(b, a).label, "parent")
        XCTAssertEqual(try rel(a, b).label, "child")
    }
}

final class EvidenceLockTests: XCTestCase {
    func testStatusRules() {
        typealias E = (supports: Bool, reliability: SourceReliability, sourceId: String)
        func st(_ e: [E], _ c: Bool = false) -> EvidenceStatus { EvidenceLock.status(evidence: e, userConfirmed: c) }
        XCTAssertEqual(st([]), .unverified)
        XCTAssertEqual(st([(true, .userTree, "a")]), .unverified)
        XCTAssertEqual(st([(true, .crowdSourced, "a")]), .partial)
        XCTAssertEqual(st([(true, .secondary, "a"), (true, .secondary, "b")]), .strong)
        XCTAssertEqual(st([(true, .primary, "a")]), .strong)
        XCTAssertEqual(st([(true, .primary, "a")], true), .verified)
        XCTAssertEqual(st([(true, .primary, "a"), (true, .secondary, "b")]), .verified)
        XCTAssertEqual(st([(true, .primary, "a"), (true, .primary, "a")]), .strong, "the same source twice is not independent")
        XCTAssertEqual(st([(true, .primary, "a"), (false, .primary, "b")]), .conflicting)
        XCTAssertEqual(st([(true, .aiGenerated, "a"), (true, .aiGenerated, "b")]), .unverified)
    }

    func testAIGeneratedEvidenceIsRejected() throws {
        let s = try makeStore()
        let t = try s.createTree(name: "T", kind: .personal).id
        let a = try addPerson(s, t, "A"), b = try addPerson(s, t, "B")
        let r = try s.addParent(a, child: b)
        let ai = try s.addSource(Source(title: "J.A.R.V.I.S. suggestion", reliability: .aiGenerated, origin: "ai"))
        XCTAssertThrowsError(try s.cite(Citation(sourceId: ai.id, subjectType: .relationship, subjectId: r.id))) { e in
            XCTAssertEqual(e as? StoreError, .aiGeneratedEvidence)
        }
        let primary = try s.addSource(Source(title: "Birth register", reliability: .primary, origin: "manual"))
        let other = try s.addSource(Source(title: "Census", reliability: .primary, origin: "manual"))
        try s.cite(Citation(sourceId: primary.id, subjectType: .relationship, subjectId: r.id))
        XCTAssertEqual(try s.relationship(r.id)?.status, .strong)
        try s.cite(Citation(sourceId: other.id, subjectType: .relationship, subjectId: r.id))
        XCTAssertEqual(try s.relationship(r.id)?.status, .verified)
    }

    func testDetectsImpossibleRelationships() throws {
        let s = try makeStore()
        let t = try s.createTree(name: "T", kind: .personal).id
        let parent = try addPerson(s, t, "Late", "Parent", .male, birth: "1900", death: "1960")
        let kid = try addPerson(s, t, "Early", "Child", .male, birth: "1880", death: "1950")
        try s.addParent(parent, child: kid)
        let mom = try addPerson(s, t, "Dead", "Mother", .female, birth: "1850", death: "1880")
        let posthumous = try addPerson(s, t, "Posthumous", "Child", .female, birth: "1885", death: "1950")
        try s.addParent(mom, child: posthumous)
        _ = try addPerson(s, t, "Backwards", "Dates", .male, birth: "1900", death: "1850")
        _ = try addPerson(s, t, "Too", "Old", .male, birth: "1700", death: "1890")
        let kid2 = try addPerson(s, t, "Many", "Parents", .male, birth: "1900", death: "1970")
        for i in 0..<3 { try s.addParent(try addPerson(s, t, "Dad\(i)", "X", .male, birth: "1870", death: "1940"), child: kid2) }
        _ = try addPerson(s, t, "Anachronism", "Born", .male, birth: "1750", death: "1800")
        try s.db.run("UPDATE persons SET birth_place = 'Boston, Massachusetts, USA' WHERE given_name = 'Anachronism'")
        let codes = Set(try EvidenceLock.verify(store: s).map(\.code))
        for c in ["parent-born-after-child", "born-after-parent-death", "death-before-birth", "lifespan", "contradictory-parentage", "anachronistic-place"] {
            XCTAssertTrue(codes.contains(c), "missing \(c) in \(codes)")
        }
        XCTAssertFalse(try s.openFlags().isEmpty)
    }

    func testFlagsCircularAncestryInsertedBehindTheEngine() throws {
        let s = try makeStore()
        let t = try s.createTree(name: "T", kind: .personal).id
        let a = try addPerson(s, t, "A"), b = try addPerson(s, t, "B")
        try s.addParent(a, child: b)
        // Bypass the interactive check (as a damaged import could) and make sure EvidenceLock still catches it.
        try s.insertRelationship(Relationship(treeId: t, kind: .parentChild, personA: b, personB: a))
        let flags = try EvidenceLock.check(store: s)
        XCTAssertTrue(flags.contains { $0.code == "circular-ancestry" && $0.severity == .impossible })
    }
}

final class IdentityTests: XCTestCase {
    func testScoringIsExplained() {
        let a = Person(treeId: "t", givenName: "Mary Ann", surname: "Smith", sex: .female, birthDate: .parse("1850"), birthPlace: "York, England")
        let b = Person(treeId: "t", givenName: "Mary", surname: "Smith", sex: .female, birthDate: .parse("1851"), birthPlace: "York, Yorkshire, England")
        let s = IdentityMatcher.score(a, b)
        XCTAssertGreaterThanOrEqual(s.points, IdentityMatcher.possibleThreshold)
        XCTAssertFalse(s.reasons.isEmpty)
        let c = Person(treeId: "t", givenName: "Mary", surname: "Smith", sex: .male, birthDate: .parse("1890"))
        XCTAssertLessThan(IdentityMatcher.score(a, c).points, IdentityMatcher.possibleThreshold)
        XCTAssertFalse(IdentityMatcher.score(a, c).contradictions.isEmpty)
    }

    func testMergeAndExactUndo() throws {
        let s = try makeStore()
        let t = try s.createTree(name: "T", kind: .personal).id
        let parent = try addPerson(s, t, "Pat", "Doe", .male, birth: "1820")
        let a = try addPerson(s, t, "John", "Doe", .male, birth: "1850")
        let b = try addPerson(s, t, "John", "Doe", .male, birth: "1850", death: "1910")
        let kid = try addPerson(s, t, "Kid", "Doe", .male, birth: "1880")
        try s.addParent(parent, child: a); try s.addParent(parent, child: b); try s.addParent(b, child: kid)
        let src = try s.addSource(Source(title: "Register", reliability: .primary))
        try s.cite(Citation(sourceId: src.id, subjectType: .person, subjectId: b))
        let matcher = IdentityMatcher(store: s)
        XCTAssertEqual(try matcher.duplicatePairs().count, 1)
        XCTAssertEqual(try matcher.proposeMerges(), 1)
        let log = try matcher.merge(keep: a, remove: b)
        XCTAssertNil(try s.person(b))
        XCTAssertEqual(try s.person(a)?.deathDate?.year, 1910, "empty fields filled from the merged record")
        XCTAssertEqual(try s.parentEdges(of: a).count, 1, "duplicate parent link collapsed")
        XCTAssertEqual(try s.childEdges(of: a).first?.personB, kid)
        XCTAssertEqual(try s.citations(subjectType: .person, subjectId: a).count, 1)
        try matcher.undoMerge(log)
        XCTAssertNotNil(try s.person(b))
        XCTAssertNil(try s.person(a)?.deathDate)
        XCTAssertEqual(try s.childEdges(of: b).first?.personB, kid)
        XCTAssertEqual(try s.parentEdges(of: b).count, 1)
        XCTAssertEqual(try s.citations(subjectType: .person, subjectId: b).count, 1)
    }
}
