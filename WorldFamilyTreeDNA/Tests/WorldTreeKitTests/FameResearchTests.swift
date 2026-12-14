import XCTest
@testable import WorldTreeKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class FameLinesTests: XCTestCase {
    func testDemoVerdictsAreHonest() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        let results = try FameLinesEngine(store: s).scan(root: ids.root)
        func r(_ key: String) -> FameResult { results.first { $0.famousId == ids.famous[key] }! }

        let rosalind = r("rosalind")
        XCTAssertEqual(rosalind.verdict, .related, "documented path through confirmed identity links")
        XCTAssertEqual(rosalind.commonAncestorIds.count, 2)
        XCTAssertTrue(rosalind.label.contains("cousin"), rosalind.label)
        XCTAssertNotEqual(rosalind.status, .verified, "Edward & Anne's own parentage chain is not fully primary-sourced")

        let victor = r("victor")
        XCTAssertEqual(victor.verdict, .potential, "only connects through an unconfirmed identity link")
        XCTAssertFalse(victor.missingEvidence.isEmpty)

        let aurel = r("aurel")
        XCTAssertEqual(aurel.verdict, .nonHistorical, "legendary links are never presented as proven ancestry")
        XCTAssertNotEqual(aurel.status, .verified)

        XCTAssertEqual(r("fabricius").verdict, .none)
        // Discovery notification only for the real (documented/potential) connections, worded as needing evidence.
        let notes = try s.notifications()
        func noted(_ k: String) -> Bool { notes.contains { $0.refId?.hasPrefix(ids.famous[k]!) == true } }
        XCTAssertFalse(noted("fabricius")); XCTAssertFalse(noted("aurel"))
        XCTAssertTrue(noted("victor")); XCTAssertTrue(noted("rosalind"))
        XCTAssertTrue(notes.contains { $0.body.contains("Additional evidence is required") })

        // Family-legend hypothesis with no documented path is evaluated, not accepted.
        let h = try FameLinesEngine(store: s).evaluate(hypothesisId: ids.hypothesis, root: ids.root)
        XCTAssertTrue([.insufficient, .unverified].contains(h.status), "\(h.status)")

        let cov = try s.fameCoverage(root: ids.root)
        XCTAssertEqual(cov.totalIndexed, 4)
        XCTAssertTrue(cov.statement.contains("small fraction"))
    }

    func testConfirmingTheLinkUpgradesPotential() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        let link = try s.identityLinks().first { $0.state == .proposed }!
        try s.setIdentityLink(link.id, state: .confirmed)
        let v = try FameLinesEngine(store: s).scan(root: ids.root, famousIds: [ids.famous["victor"]!]).first!
        XCTAssertEqual(v.verdict, .related)
        XCTAssertEqual(v.label, "6th great-uncle", "Victor is a son of Robert Gale; his mother is unrecorded")
        XCTAssertTrue(v.paths.first?.halfUndetermined ?? false, "full vs half sibling cannot be decided without Victor's mother")
    }

    func testDemoRemoval() throws {
        let s = try makeStore()
        _ = try DemoDataset.load(into: s)
        try DemoDataset.remove(from: s)
        XCTAssertEqual(try s.statistics().persons, 0)
        XCTAssertEqual(try s.matches().count, 0)
        XCTAssertEqual(try s.famousPeople().count, 0)
    }

    func testBuiltinCollectionsQueries() throws {
        let s = try makeStore()
        try FameLinesEngine(store: s).seedBuiltinCollections()
        let cols = try s.collections()
        XCTAssertGreaterThanOrEqual(cols.count, 25)
        let pres = try XCTUnwrap(cols.first { $0.engine == .president && $0.kind == .position })
        let q = FameLinesEngine.sparql(for: pres, qid: "Q11696", limit: 50, offset: 0)
        XCTAssertTrue(q.contains("wdt:P39") || q.contains("p:P39"), q)
        XCTAssertTrue(q.contains("LIMIT 50"))
        XCTAssertTrue(cols.contains { $0.engine == .biblical && $0.query["layer"] == HistoricityLayer.textual.rawValue })
    }
}

final class ResearchTests: XCTestCase {
    func testExpandsAncestryFromWikidataWithCitations() async throws {
        let s = try makeStore(online: true)
        let mock = try MockTransport.wikidata()
        let http = ResearchHTTP(store: s, transport: mock, minimumInterval: 0)
        let client = WikidataClient(http: http)
        let engine = FameLinesEngine(store: s)
        let wp = try await client.people(["Q900000001"]).first!
        XCTAssertEqual(wp.label, "Fixture Famous")
        XCTAssertEqual(wp.sex, .female)
        XCTAssertEqual(wp.fatherQids, ["Q900000002"])
        let f = try engine.index(wp, engine: .general, labels: [:])
        var cursor = FameLinesEngine.ExpansionCursor(rootQid: "Q900000001")
        var rounds = 0
        while true {
            let r = try await engine.expandAncestry(famousId: f.id, cursor: &cursor, client: client, batch: 2)
            rounds += 1
            if r.done || rounds > 10 { break }
        }
        XCTAssertLessThanOrEqual(rounds, 3)
        let gf = try XCTUnwrap(try s.person(wikidataId: "Q900000004"))
        XCTAssertEqual(gf.birthDate?.bestYear, -44)
        let refTree = try engine.referenceTreeId()
        let g = try FamilyGraph.load(from: s, treeIds: [refTree])
        XCTAssertEqual(g.ancestors(of: g.node(f.personId)!, filter: .familial).depth.count - 1, 3)
        let fatherLink = try s.parentEdges(of: f.personId).first { $0.personA == (try! s.person(wikidataId: "Q900000002")!.id) }!
        let cites = try s.citations(subjectType: .relationship, subjectId: fatherLink.id)
        XCTAssertEqual(cites.count, 1)
        let src = try s.source(cites[0].sourceId)!
        XCTAssertEqual(src.reliability, .crowdSourced, "Wikidata is a lead, not primary proof")
        XCTAssertEqual(src.url, "https://www.wikidata.org/wiki/Q900000001#P22")
        XCTAssertNotEqual(fatherLink.status, .verified)
        XCTAssertFalse(try http.outboundLog().isEmpty)
        // EvidenceLock notices the impossible fixture date (grandfather born 44 BCE, father 1870).
        let flags = try EvidenceLock.check(store: s, treeIds: [refTree])
        XCTAssertTrue(flags.contains { $0.code == "parent-too-old" || $0.code == "lifespan" || $0.code.contains("parent") }, "\(flags.map(\.code))")
    }

    func testConsentGateAndOfflineCache() async throws {
        let s = try makeStore(online: false)
        let mock = try MockTransport.wikidata()
        let http = ResearchHTTP(store: s, transport: mock, minimumInterval: 0)
        do { _ = try await WikidataClient(http: http).people(["Q900000001"]); XCTFail("must not go online without consent") }
        catch let e as ResearchError { XCTAssertEqual(e, .onlineResearchDisabled) }
        XCTAssertTrue(mock.requests.isEmpty)
        try s.setSetting("research.online", "1")
        _ = try await WikidataClient(http: http).people(["Q900000001"])
        XCTAssertEqual(mock.requests.count, 1)
        try s.setSetting("research.online", "0")
        let again = try await WikidataClient(http: http).people(["Q900000001"])
        XCTAssertEqual(again.first?.label, "Fixture Famous", "cached copy is served offline")
        XCTAssertEqual(mock.requests.count, 1)
    }

    func testRetriesAfter429() async throws {
        let s = try makeStore(online: true)
        let mock = MockTransport()
        var calls = 0
        mock.on("loc.gov") { _ in
            calls += 1
            if calls == 1 { return (429, Data(), ["retry-after": "0"]) }
            let body = #"{"results":[{"title":"Synthetic newspaper page","url":"https://www.loc.gov/item/synthetic/","id":"https://www.loc.gov/item/synthetic/","date":"1901-02-03","description":["Fixture"]}]}"#
            return (200, Data(body.utf8), [:])
        }
        let http = ResearchHTTP(store: s, transport: mock, minimumInterval: 0)
        let recs = try await RecordSources(http: http).search(.chroniclingAmerica, query: "Sample Cincinnati")
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(recs.first?.title, "Synthetic newspaper page")
        XCTAssertEqual(recs.first?.provider, .chroniclingAmerica)
        XCTAssertTrue(mock.requests[0].absoluteString.contains("collections/chronicling-america"))
        let id = try s.saveResearchResult(recs[0], query: "Sample Cincinnati", missionId: nil, personId: nil)
        XCTAssertEqual(try s.researchResults().first?.id, id)
    }

    func testInternetArchiveAndCredentialedSources() async throws {
        let s = try makeStore(online: true)
        let mock = MockTransport()
        mock.on("archive.org/advancedsearch") { _ in
            (200, Data(#"{"response":{"docs":[{"identifier":"synthetic-county-history","title":"Synthetic County History","year":"1888"}]}}"#.utf8), [:])
        }
        let src = RecordSources(http: ResearchHTTP(store: s, transport: mock, minimumInterval: 0))
        let ia = try await src.search(.internetArchive, query: "county history")
        XCTAssertEqual(ia.first?.url, "https://archive.org/details/synthetic-county-history")
        do { _ = try await src.search(.familySearch, query: "x"); XCTFail() } catch let e as ResearchError {
            if case .requiresCredentials = e {} else { XCTFail("\(e)") }
        }
        do { _ = try await src.search(.nationalArchives, query: "x"); XCTFail() } catch let e as ResearchError {
            if case .requiresCredentials = e {} else { XCTFail("\(e)") }
        }
        XCTAssertFalse(ResearchProvider.familySearch.isAvailable)
    }

    func testLivingPeopleAreNeverSearched() throws {
        let s = try makeStore()
        let t = try s.createTree(name: "t", kind: .personal).id
        let living = try s.person(try addPerson(s, t, "Pat", "Private", birth: "1980"))!
        XCTAssertTrue(Privacy.isPresumedLiving(living))
        XCTAssertThrowsError(try Privacy.assertResearchable(living, store: s))
        let old = try s.person(try addPerson(s, t, "Hannah Louise", "Elder", birth: "12 MAR 1850", death: "1920"))!
        XCTAssertNoThrow(try Privacy.assertResearchable(old, store: s))
        XCTAssertEqual(Privacy.redactedQuery(for: old), "Hannah Elder 1850")
    }

    func testWikidataTimeParsing() {
        XCTAssertEqual(WikidataClient.parseTime("+1732-02-22T00:00:00Z", precision: 11, calendarModel: nil)?.bestYear, 1732)
        XCTAssertEqual(WikidataClient.parseTime("-0069-00-00T00:00:00Z", precision: 9, calendarModel: nil)?.bestYear, -69)
        let decade = WikidataClient.parseTime("+1850-00-00T00:00:00Z", precision: 8, calendarModel: nil)
        XCTAssertNotEqual(decade?.qualifier, .exact, "decade precision is not an exact year")
    }

    /// Live network test against the real Wikidata API. Runs only when WFT_LIVE_TESTS=1 (CI sets it).
    func testLiveWikidata() async throws {
        guard ProcessInfo.processInfo.environment["WFT_LIVE_TESTS"] == "1" else { throw XCTSkip("Set WFT_LIVE_TESTS=1 to run live research tests") }
        let s = try makeStore(online: true)
        let client = WikidataClient(http: ResearchHTTP(store: s))
        let washington = try await client.people(["Q23"]).first
        XCTAssertEqual(washington?.label, "George Washington")
        XCTAssertEqual(washington?.birth?.bestYear, 1732)
        XCTAssertFalse(washington?.fatherQids.isEmpty ?? true)
    }
}
