import XCTest
@testable import WorldTreeKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class MissionTests: XCTestCase {
    func testFamousAncestryMissionResumesAfterRestart() async throws {
        let path = tempDBPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        var missionId = ""
        // Session 1: index a famous person, start a mission, run a single step, then "terminate" the app.
        do {
            let s = try WorldStore(path: path)
            try s.setSetting("research.online", "1")
            let http = ResearchHTTP(store: s, transport: try MockTransport.wikidata(), minimumInterval: 0)
            let wp = try await WikidataClient(http: http).people(["Q900000001"]).first!
            let f = try FameLinesEngine(store: s).index(wp, engine: .general, labels: [:])
            let m = try s.createMission(title: "Research Fixture Famous", kind: .famousAncestry, department: .famousRelatives, params: ["famousId": f.id])
            missionId = m.id
            let engine = MissionEngine(store: s, http: http)
            await engine.step(m.id)
            let after = try s.mission(m.id)!
            XCTAssertEqual(after.steps, 1)
            XCTAssertNotEqual(after.state, .completed)
            XCTAssertTrue(after.cursor.contains("Q900000002"), "the cursor persists the next ancestors to fetch")
            // Simulate termination mid-step: state left "running".
            try s.setMissionState(m.id, .running)
        }
        // Session 2: reopen the database file; the mission is recovered and finishes from its cursor.
        let s = try WorldStore(path: path)
        XCTAssertEqual(try s.recoverInterruptedMissions(), 1)
        XCTAssertEqual(try s.mission(missionId)?.state, .queued)
        let mock = try MockTransport.wikidata()
        let engine = MissionEngine(store: s, http: ResearchHTTP(store: s, transport: mock, minimumInterval: 0))
        let steps = await engine.run(until: Date().addingTimeInterval(30))
        XCTAssertGreaterThanOrEqual(steps, 1)
        let done = try s.mission(missionId)!
        XCTAssertEqual(done.state, .completed)
        XCTAssertFalse(mock.requests.contains { $0.absoluteString.contains("Q900000001") }, "resumed work does not refetch finished items")
        XCTAssertNotNil(try s.person(wikidataId: "Q900000004"))
        XCTAssertFalse(try s.missionEvents(missionId).isEmpty)
    }

    func testPauseResumeCancelAndOfflineWaiting() async throws {
        let s = try makeStore(online: false)
        let ids = try DemoDataset.load(into: s)
        try s.setSetting("root.person", ids.root)
        let engine = MissionEngine(store: s, http: ResearchHTTP(store: s, transport: MockTransport(), minimumInterval: 0))
        let net = try s.createMission(title: "Index presidents", kind: .indexCollection, department: .famousRelatives, params: ["collectionId": "x"])
        let local = try s.createMission(title: "Verify tree", kind: .verifyTree, department: .evidenceVerification, params: [:])
        XCTAssertEqual(try engine.nextRunnable()?.id, local.id, "network missions wait while online research is off")
        try engine.pause(local.id)
        XCTAssertNil(try engine.nextRunnable())
        try engine.resume(local.id)
        await engine.run(until: Date().addingTimeInterval(10))
        XCTAssertEqual(try s.mission(local.id)?.state, .completed)
        XCTAssertEqual(try s.mission(net.id)?.state, .queued)
        try engine.cancel(net.id)
        XCTAssertEqual(try s.mission(net.id)?.state, .cancelled)
        // Battery / thermal pause policy stops the loop before any step.
        let dup = try s.createMission(title: "Duplicates", kind: .duplicateScan, department: .duplicateDetection, params: [:])
        engine.policy = ResourcePolicy(pauseReason: { "Low Power Mode is on" })
        let n = await engine.run(until: Date().addingTimeInterval(5))
        XCTAssertEqual(n, 0)
        XCTAssertEqual(try s.mission(dup.id)?.state, .queued)
        XCTAssertEqual(Department.allCases.count, 25)
    }

    func testDNAMatchReviewMissionFindsDemoCommonAncestor() async throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        try s.setSetting("root.person", ids.root)
        let engine = MissionEngine(store: s, http: ResearchHTTP(store: s, transport: MockTransport(), minimumInterval: 0))
        let m = try s.createMission(title: "Review matches", kind: .dnaMatchReview, department: .dna, params: ["root": ids.root])
        await engine.run(until: Date().addingTimeInterval(300))
        XCTAssertEqual(try s.mission(m.id)?.state, .completed)
        let disc = try s.missionEvents(m.id, kinds: [.discovery])
        XCTAssertTrue(disc.contains { $0.refId == ids.matches["Taylor Brooke (demo)"] })
    }
}

final class JarvisTests: XCTestCase {
    func testAnswersFromTheDatabase() async throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        try s.setSetting("root.person", ids.root)
        let engine = MissionEngine(store: s, http: ResearchHTTP(store: s, transport: MockTransport(), minimumInterval: 0))
        let j = Jarvis(store: s, missions: engine)

        let rel = try await j.handle("Explain exactly how I am related to Rosalind Demonstra")
        XCTAssertEqual(rel.intent, "relationship")
        XCTAssertTrue(rel.text.contains("cousin"), rel.text)
        XCTAssertTrue(rel.facts.contains { $0.refType == "person" || $0.refType == "relationship" }, "facts trace back to records")

        let match = try await j.handle("Investigate DNA match Taylor Brooke")
        XCTAssertEqual(match.intent, "dnaMatch")
        XCTAssertTrue(match.text.contains("212"))
        XCTAssertTrue(match.text.contains("Thomas Sample") || match.text.contains("Clara Weaver"), match.text)

        let pres = try await j.handle("Research every American president.")
        XCTAssertFalse(pres.missionsCreated.isEmpty)
        XCTAssertTrue(pres.text.contains("Online research is off"))
        let again = try await j.handle("Research every American president.")
        XCTAssertTrue(again.missionsCreated.isEmpty, "an identical active mission is reused")

        let missing = try await j.handle("Find my missing biological ancestors.")
        XCTAssertFalse(missing.missionsCreated.isEmpty)

        let mem = try await j.handle("What do you remember?")
        XCTAssertEqual(mem.intent, "memory")
        XCTAssertTrue(mem.text.contains("Mission") || !mem.facts.isEmpty)

        let unknown = try await j.handle("How am I related to Nobody Atall")
        XCTAssertTrue(unknown.text.contains("couldn't find"))

        let help = try await j.handle("blorp")
        XCTAssertEqual(help.intent, "help")
    }

    func testRefusesToGuessWithoutRoot() async throws {
        let s = try makeStore()
        let j = Jarvis(store: s, missions: nil)
        do { _ = try await j.handle("Find my missing biological ancestors."); XCTFail("needs a root person") }
        catch let e as StoreError { if case .invalid(let msg) = e { XCTAssertTrue(msg.contains("Set as me")) } else { XCTFail("\(e)") } }
    }
}

final class HistoryVaultTests: XCTestCase {
    func testTimeMachineUsesRecordedDatesOnly() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        let snap = try TimeMachine.snapshot(store: s, root: ids.root, year: 1925, mode: .modern)
        let names = Set(snap.alive.map(\.name))
        XCTAssertTrue(names.contains("Thomas Sample"))
        XCTAssertTrue(names.contains("Henry Sample"))
        XCTAssertFalse(names.contains("Alex Sample"))
        XCTAssertTrue(snap.happenings.contains { $0.kind == "marriage" })
        XCTAssertGreaterThanOrEqual(snap.generationsAlive, 2)
        XCTAssertFalse(snap.reference.isEmpty)
        XCTAssertTrue(ReferenceTimeline.events.allSatisfy { $0.reference.hasPrefix("https://en.wikipedia.org/") })
    }

    func testAtlasRoutes() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        let atlas = try MigrationAtlas.build(store: s, treeIds: [ids.tree])
        XCTAssertTrue(atlas.places.contains { $0.name == "Liverpool, Lancashire, England" })
        XCTAssertTrue(atlas.routes.contains { $0.from.contains("Liverpool") && $0.to.contains("Cincinnati") && $0.kind == "generation" })
        let surname = try MigrationAtlas.build(store: s, treeIds: [ids.tree], filter: .init(surname: "Rivera"))
        XCTAssertTrue(surname.places.allSatisfy { $0.surnames.contains("Rivera") })
        try MigrationAtlas.cacheCoordinate(store: s, place: "Liverpool, Lancashire, England", lat: 53.41, lon: -2.98, precision: "city")
        XCTAssertEqual(MigrationAtlas.cachedCoordinate(store: s, place: "Liverpool, Lancashire, England")?.lat, 53.41)
    }

    func testFactExtractionFromCertificateText() {
        let text = """
        CERTIFICATE OF BIRTH (synthetic test document)
        Name of child: Hannah Louise Elder
        Date of birth: 12 March 1850
        Place of birth: Dayton, Ohio
        Hannah Louise, daughter of George Elder and Martha Fenn, was baptised on 3 April 1850.
        """
        let facts = FactExtractor.extract(text)
        XCTAssertTrue(facts.contains { $0.kind == .date && $0.value.contains("1850") })
        XCTAssertTrue(facts.contains { $0.kind == .place && $0.value.contains("Dayton") })
        XCTAssertTrue(facts.contains { $0.kind == .relationship && $0.value.contains("George Elder") && $0.value.contains("Martha Fenn") }, "\(facts)")
        XCTAssertTrue(facts.contains { $0.kind == .name && $0.value.contains("Hannah Louise Elder") })
    }
}

final class AncestorRecoveryTests: XCTestCase {
    func testRecoveryProposesThenUserAccepts() async throws {
        let s = try makeStore(online: false)
        let mine = try s.createTree(name: "Mine", kind: .personal).id
        let other = try s.createTree(name: "Cousin's GEDCOM", kind: .reference).id
        let me = try addPerson(s, mine, "Robin", "Sample", .female, birth: "1990", living: true)
        let gran = try addPerson(s, mine, "Hannah", "Elder", .female, birth: "12 MAR 1850", death: "1920")
        try s.addParent(gran, child: me)
        try s.setSetting("root.person", me)
        // The same Hannah in another tree, with parents.
        let h2 = try addPerson(s, other, "Hannah", "Elder", .female, birth: "12 MAR 1850", death: "1920")
        let g = try addPerson(s, other, "George", "Elder", .male, birth: "1820", death: "1890")
        try s.addParent(g, child: h2)
        let engine = MissionEngine(store: s, http: ResearchHTTP(store: s, transport: MockTransport(), minimumInterval: 0))
        let m = try s.createMission(title: "Recover", kind: .ancestorRecovery, department: .genealogy, params: ["root": me])
        for _ in 0..<4 { await engine.step(m.id) }
        XCTAssertEqual(try s.mission(m.id)?.state, .paused, "record searches wait for online research consent")
        let cands = try s.candidates(kind: .parentLink)
        XCTAssertEqual(cands.count, 1)
        guard cands.count == 1 else { return }
        // Nothing changed in the tree until the user accepts.
        var graph = try FamilyGraph.load(from: s)
        XCTAssertNil(graph.ancestors(of: graph.node(me)!).depth[graph.node(g)!])
        let outcome = try CandidateReview(store: s).accept(cands[0].id)
        guard case .identityLinked = outcome else { return XCTFail("\(outcome)") }
        graph = try FamilyGraph.load(from: s)
        XCTAssertEqual(graph.ancestors(of: graph.node(me)!).depth[graph.node(g)!], 2, "George is now reachable as a great-grandparent")
        XCTAssertThrowsError(try CandidateReview(store: s).accept(cands[0].id), "a candidate can be reviewed only once")
    }
}
