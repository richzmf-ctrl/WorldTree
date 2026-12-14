import XCTest
@testable import WorldTreeKit

final class RawDNATests: XCTestCase {
    func testParsesVendorFormats() throws {
        for (fmt, vendor) in [("23andMe", "23andMe"), ("AncestryDNA", "AncestryDNA"), ("MyHeritage", "MyHeritage")] {
            let (text, _) = syntheticRawDNA(format: fmt)
            let r = try RawDNAParser.parse(text: text)
            XCTAssertEqual(r.validation.vendor, vendor)
            XCTAssertEqual(r.validation.build, "GRCh37")
            XCTAssertEqual(r.validation.snps, 22 * 600 + 50)
            XCTAssertEqual(r.validation.perChromosome["1"], 600)
            XCTAssertEqual(r.validation.perChromosome["X"], 50)
            XCTAssertTrue(r.validation.isUsable, "\(fmt): \(r.validation.problems)")
        }
    }

    func testValidationReportsProblems() throws {
        let text = "# 23andMe SYNTHETIC\nrs1\t1\t100\tAG\nrs2\t1\t200\t--\nrs3\t1\t300\tZZ\nrs1\t1\t100\tAG\n"
        let r = try RawDNAParser.parse(text: text)
        XCTAssertEqual(r.validation.snps, 2)
        XCTAssertEqual(r.validation.noCalls, 1)
        XCTAssertEqual(r.validation.invalidLines, 1)
        XCTAssertEqual(r.validation.duplicatePositions, 1)
        XCTAssertEqual(r.validation.build, "unknown")
        XCTAssertFalse(r.validation.isUsable)
        XCTAssertThrowsError(try RawDNAParser.parse(text: "name,age\nbob,4\n"))
    }

    func testPackRoundTrip() throws {
        let r = try RawDNAParser.parse(text: syntheticRawDNA(format: "23andMe").text)
        XCTAssertEqual(RawDNAParser.unpack(RawDNAParser.pack(r.calls)), r.calls)
    }

    func testKitComparisonFindsSharedSegment() throws {
        let a = syntheticRawDNA(format: "23andMe", seed: 11)
        var b = syntheticRawDNA(format: "23andMe", seed: 99).rows
        // Make chromosome 7 identical (a half-identical region), everything else unrelated.
        for i in b.indices where b[i][1] == "7" { b[i][3] = a.rows[i][3] }
        let textB = (["# 23andMe SYNTHETIC", "# build 37"] + b.map { $0.joined(separator: "\t") }).joined(separator: "\n")
        let ka = try RawDNAParser.parse(text: a.text), kb = try RawDNAParser.parse(text: textB)
        let res = KitComparison.compare(ka.calls, kb.calls, buildA: "GRCh37", buildB: "GRCh37", options: .init(minimumCM: 7, minimumSNPs: 300))
        XCTAssertEqual(res.segments.count, 1)
        XCTAssertEqual(res.segments.first?.chromosome, 7)
        XCTAssertEqual(res.totalCM, 184, accuracy: 3)
    }
}

final class SharedDNAModelTests: XCTestCase {
    let model = SharedDNAModel(thresholdCM: 7, trials: 600)

    func testSimulationMatchesTheory() {
        let L = ChromosomeMap.autosomalCM
        XCTAssertEqual(model.distribution(RelationshipModel(1, 0)).mean, L, accuracy: 1, "parent/child share one whole haplotype")
        let sib = model.distribution(RelationshipModel(1, 1)).mean
        XCTAssertEqual(sib / L, 0.75, accuracy: 0.05, "full siblings share at least one copy across ~3/4 of the genome")
        XCTAssertEqual(model.distribution(RelationshipModel(2, 0)).mean / L, 0.5, accuracy: 0.04)
        XCTAssertEqual(model.distribution(RelationshipModel(2, 2)).mean / L, 0.25, accuracy: 0.04, "first cousins: 2 × (1/2)^4 of the diploid genome")
        let third = model.distribution(RelationshipModel(4, 4))
        XCTAssertGreaterThan(third.probabilityNoMatch, 0.0)
        XCTAssertLessThan(third.mean, 120)
    }

    func testEstimatorRanksRelationships() {
        let est = RelationshipEstimator.estimate(sharedCM: 3500, model: model)
        XCTAssertEqual(est.first?.model, RelationshipModel(1, 0))
        let cousin = RelationshipEstimator.estimate(sharedCM: 880, model: model)
        XCTAssertTrue(cousin.prefix(5).contains { $0.model == RelationshipModel(2, 2) }, "\(cousin.map(\.model.symmetricLabel))")
        XCTAssertFalse(cousin.contains { $0.model == RelationshipModel(1, 0) })
        XCTAssertTrue(RelationshipEstimator.isCompatible(sharedCM: 212, generationsA: 3, generationsB: 3, full: true, model: model).compatible)
        XCTAssertFalse(RelationshipEstimator.isCompatible(sharedCM: 2000, generationsA: 3, generationsB: 3, full: true, model: model).compatible)
    }

    func testCacheRoundTrip() {
        let a = SharedDNAModel(trials: 100)
        let d = a.distribution(RelationshipModel(2, 2))
        let b = SharedDNAModel(trials: 100)
        XCTAssertEqual(b.importCache(a.exportCache()), 1)
        XCTAssertEqual(b.distribution(RelationshipModel(2, 2)).mean, d.mean, accuracy: 0.01)
        XCTAssertEqual(SharedDNAModel(trials: 200).importCache(a.exportCache()), 0, "different trial counts are not mixed")
    }

    func testDeterministic() {
        let a = SharedDNAModel(trials: 200).distribution(RelationshipModel(3, 3)).samples
        let b = SharedDNAModel(trials: 200).distribution(RelationshipModel(3, 3)).samples
        XCTAssertEqual(a, b)
    }
}

final class MatchImportTests: XCTestCase {
    func testCSVImportsAndClustering() throws {
        let s = try makeStore()
        XCTAssertThrowsError(try s.importMatchesCSV(try Fixture.text("synthetic-matches.csv"), vendor: "Fixture", consentRecorded: false))
        let rep = try s.importMatchesCSV(try Fixture.text("synthetic-matches.csv"), vendor: "Fixture", consentRecorded: true)
        XCTAssertEqual(rep.imported, 4); XCTAssertEqual(rep.skipped, 1)
        let one = try s.match(named: "Fixture Match One")!
        XCTAssertEqual(one.sharedCM, 1750); XCTAssertEqual(one.side, .paternal); XCTAssertTrue(one.sideConfirmed)
        XCTAssertEqual(try s.importSharedMatchesCSV(try Fixture.text("synthetic-shared.csv")).sharedPairs, 2)
        let segs = try s.importSegmentsCSV(try Fixture.text("synthetic-segments.csv"), consentRecorded: true)
        XCTAssertEqual(segs.segments, 2)
        XCTAssertEqual(try s.segments(matchId: try s.match(named: "Fixture Match Two")!.id).count, 2)
        let leeds = try MatchClustering.leeds(store: s)
        let two = try s.match(named: "Fixture Match Two")!.id, three = try s.match(named: "Fixture Match Three")!.id
        XCTAssertTrue(leeds.contains { Set($0.matchIds) == [two, three] })
        let four = leeds.first { $0.matchIds.contains(try! s.match(named: "Fixture Match Four")!.id) }!
        XCTAssertEqual(four.suggestedSide, .maternal)
        // A manual entry.
        try s.insert(DNAMatch(name: "Manual Entry", sharedCM: 55, origin: "manual"))
        XCTAssertEqual(try s.matches().count, 5)
    }

    func testCSVQuotes() {
        let rows = CSV.parse("a,b\n\"x, y\",\"he said \"\"hi\"\"\"\n")
        XCTAssertEqual(rows[1], ["x, y", "he said \"hi\""])
    }
}

final class ThruLinesTests: XCTestCase {
    func testSuggestsCommonAncestorFromMatchTree() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        let rep = try ThruLinesEngine(store: s).analyse(matchId: ids.matches["Taylor Brooke (demo)"]!, rootPersonId: ids.root)
        let best = try XCTUnwrap(rep.suggestions.first)
        let pairs: Set<String> = ["\(ids.people["thomas"]!)|\(ids.people["thomas_m"]!)", "\(ids.people["clara"]!)|\(ids.people["clara_m"]!)"]
        XCTAssertTrue(pairs.contains(best.id), "the common ancestors are Thomas Sample and Clara Weaver")
        XCTAssertEqual(rep.suggestions.count, 1, "the couple is reported once, as a full relationship")
        XCTAssertTrue(best.fullRelationship, "Clara Weaver is matched on both sides too")
        XCTAssertEqual(best.relationshipLabel, "2nd cousin")
        XCTAssertTrue(best.dnaCompatible)
        XCTAssertEqual(best.tier, .geneticallySupported)
        XCTAssertEqual(best.userPath.first, ids.root)
        XCTAssertEqual(best.matchPath.first, ids.people["taylor"])
        XCTAssertNotEqual(best.tier, .documentedAndDNAConsistent, "the match's side rests on a user tree")
    }

    func testNoTreeExplainsWhatIsNeeded() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        let rep = try ThruLinesEngine(store: s).analyse(matchId: ids.matches["Casey Lane (demo)"]!, rootPersonId: ids.root)
        XCTAssertTrue(rep.suggestions.isEmpty)
        XCTAssertTrue(rep.message.contains("no family tree"))
        XCTAssertFalse(rep.estimates.isEmpty)
    }

    func testInconsistentDNAIsFlagged() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        var m = try s.match(ids.matches["Taylor Brooke (demo)"]!)!
        m.sharedCM = 2600
        try s.update(m)
        let rep = try ThruLinesEngine(store: s).analyse(matchId: m.id, rootPersonId: ids.root)
        XCTAssertEqual(rep.suggestions.first?.tier, .inconsistentWithDNA)
    }
}
