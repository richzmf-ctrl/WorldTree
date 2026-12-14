import XCTest
@testable import WorldTreeKit

final class GenealogyDateTests: XCTestCase {
    func testParsesGedcomForms() {
        let d = GenealogyDate.parse("12 MAR 1850")!
        XCTAssertEqual([d.year, d.month, d.day], [1850, 3, 12]); XCTAssertEqual(d.qualifier, .exact)
        XCTAssertEqual(GenealogyDate.parse("ABT 1852")?.qualifier, .about)
        let b = GenealogyDate.parse("BET 1925 AND 1930")!
        XCTAssertEqual(b.qualifier, .between); XCTAssertEqual(b.year2, 1930); XCTAssertEqual(b.bestYear, 1927)
        XCTAssertEqual(GenealogyDate.parse("44 B.C.")?.year, -44)
        XCTAssertEqual(GenealogyDate.parse("44 BCE")?.year, -44)
        XCTAssertEqual(GenealogyDate.parse("@#DJULIAN@ 1 JAN 1700/01")?.calendar, "JULIAN")
        XCTAssertEqual(GenealogyDate.parse("JULIAN 1 JAN 20")?.year, 20)
        XCTAssertEqual(GenealogyDate.parse("1850-03-12")?.day, 12)
        XCTAssertEqual(GenealogyDate.parse("(in the spring)")?.qualifier, .phrase)
        XCTAssertNil(GenealogyDate.parse("  "))
    }

    func testRoundTripDialects() {
        let d = GenealogyDate.parse("ABT 44 B.C.")!
        XCTAssertEqual(d.gedcomValue(version7: false), "ABT 44 B.C.")
        XCTAssertEqual(d.gedcomValue(version7: true), "ABT 44 BCE")
        XCTAssertEqual(GenealogyDate.parse("FROM 1900 TO 1910")!.gedcomValue(version7: true), "FROM 1900 TO 1910")
    }

    func testKinshipLabels() {
        XCTAssertEqual(Kinship.label(generationsA: 1, generationsB: 0, sexB: .female, half: false), "mother")
        XCTAssertEqual(Kinship.label(generationsA: 3, generationsB: 0, sexB: .male, half: false), "great-grandfather")
        XCTAssertEqual(Kinship.label(generationsA: 12, generationsB: 0, sexB: .male, half: false), "10th great-grandfather")
        XCTAssertEqual(Kinship.label(generationsA: 0, generationsB: 2, sexB: .female, half: false), "granddaughter")
        XCTAssertEqual(Kinship.label(generationsA: 1, generationsB: 1, sexB: .male, half: true), "half-brother")
        XCTAssertEqual(Kinship.label(generationsA: 2, generationsB: 1, sexB: .female, half: false), "aunt")
        XCTAssertEqual(Kinship.label(generationsA: 1, generationsB: 3, sexB: .male, half: false), "great-nephew")
        XCTAssertEqual(Kinship.label(generationsA: 4, generationsB: 4, sexB: .unknown, half: false), "3rd cousin")
        XCTAssertEqual(Kinship.label(generationsA: 9, generationsB: 7, sexB: .unknown, half: false), "6th cousin twice removed")
        XCTAssertEqual(Kinship.label(generationsA: 8, generationsB: 11, sexB: .unknown, half: false), "7th cousin 3 times removed")
        XCTAssertEqual(Kinship.label(generationsA: 21, generationsB: 21, sexB: .unknown, half: false), "20th cousin")
        XCTAssertEqual(Kinship.label(generationsA: 23, generationsB: 22, sexB: .unknown, half: false), "21st cousin once removed")
        XCTAssertEqual(ordinal(112), "112th"); XCTAssertEqual(ordinal(22), "22nd")
    }

    func testSimilarity() {
        XCTAssertEqual(Similarity.soundex("Robert"), "R163")
        XCTAssertEqual(Similarity.soundex("Rupert"), "R163")
        XCTAssertEqual(Similarity.soundex("Ashcraft"), "A261")
        XCTAssertGreaterThan(Similarity.jaroWinkler("martha", "marhta"), 0.95)
        XCTAssertEqual("Zoë  O'Brien".normalizedForMatching, "zoe o brien")
    }
}

final class GedcomTests: XCTestCase {
    func testImport551PreservesEverything() throws {
        let s = try makeStore()
        let rep = try GedcomImporter(store: s).importData(try Fixture.data("synthetic-family-5.5.1.ged"), options: .init(treeName: "Fixture"))
        XCTAssertEqual(rep.version, "5.5.1")
        XCTAssertEqual(rep.individuals, 8)
        XCTAssertEqual(rep.families, 4)
        XCTAssertEqual(rep.adoptiveLinks, 2)
        XCTAssertEqual(rep.rejectedLinks.count, 1, "the Gus/Hal loop must be rejected")
        XCTAssertGreaterThanOrEqual(rep.customStructuresPreserved, 1)
        let people = try s.persons(treeId: rep.treeId)
        let adam = people.first { $0.givenName == "Adam" }!
        XCTAssertEqual(adam.birthDate?.day, 12)
        XCTAssertEqual(adam.birthPlace, "Springfield, Ohio, USA")
        XCTAssertTrue(adam.notes!.contains("continued with CONC\nand continued"))
        XCTAssertTrue(adam.notes!.contains("Shared note: this family is fictional."))
        XCTAssertTrue(adam.extraGedcom.contains("1 _CUSTOM Preserved custom value"))
        XCTAssertTrue(adam.extraGedcom.contains("2 _SUBCUSTOM Nested custom value"))
        XCTAssertEqual(adam.uid, "7F3A9C10-0001-4000-8000-000000000001")
        XCTAssertFalse(adam.living)
        XCTAssertEqual(people.first { $0.givenName == "Beth" }!.birthSurname, "Maiden")
        let fay = people.first { $0.givenName == "Fay" }!
        XCTAssertTrue(try s.parentEdges(of: fay.id).allSatisfy { $0.parentType == .adoptive })
        let carl = people.first { $0.givenName == "Carl" }!
        // Birth citation (QUAY 3 → primary) on Adam; Carl's birth source supports his parent links.
        XCTAssertEqual(try s.citations(subjectType: .person, subjectId: adam.id).count, 1)
        let carlParents = try s.parentEdges(of: carl.id)
        XCTAssertEqual(carlParents.count, 2)
        XCTAssertEqual(try s.citations(subjectType: .relationship, subjectId: carlParents[0].id).count, 1)
        XCTAssertEqual(try s.events(of: adam.id).first?.type, "OCCU")
        let marr = try s.partnerEdges(of: adam.id).first!
        XCTAssertEqual(marr.startDate?.month, 6)
        XCTAssertEqual(try FamilyGraph.load(from: s, treeIds: [rep.treeId]).findCycles().count, 0)
    }

    func testImportGedcom7() throws {
        let s = try makeStore()
        let rep = try GedcomImporter(store: s).importData(try Fixture.data("synthetic-v7.ged"), options: .init(treeName: "Seven"))
        XCTAssertEqual(rep.version, "7.0")
        let people = try s.persons(treeId: rep.treeId)
        let ivo = people.first { $0.givenName == "Ivo" }!
        XCTAssertEqual(ivo.birthDate?.year, -44)
        XCTAssertEqual(ivo.deathDate?.calendar, "JULIAN")
        XCTAssertEqual(ivo.externalIds["wikidata"], "Q999999901")
        XCTAssertEqual(ivo.uid, "11111111-2222-3333-4444-555555555555")
        let kit = people.first { $0.givenName == "Kit" }!
        XCTAssertEqual(kit.sex, .other)
        XCTAssertTrue(try s.parentEdges(of: kit.id).allSatisfy { $0.parentType == .foster })
    }

    func testExportRoundTripBothVersions() throws {
        let s = try makeStore()
        let rep = try GedcomImporter(store: s).importData(try Fixture.data("synthetic-family-5.5.1.ged"), options: .init(treeName: "Fixture"))
        for v in GedcomExportOptions.Version.allCases {
            let text = try GedcomExporter(store: s).export(treeId: rep.treeId, options: .init(version: v))
            XCTAssertTrue(text.hasPrefix("0 HEAD\n1 GEDC\n2 VERS \(v.rawValue)"))
            XCTAssertTrue(text.hasSuffix("0 TRLR\n"))
            let doc = try GedcomParser.parse(text: text)
            XCTAssertEqual(doc.version, v.rawValue)
            let s2 = try makeStore()
            let rep2 = try GedcomImporter(store: s2).importDocument(doc, options: .init(treeName: "Round trip"))
            XCTAssertEqual(rep2.individuals, rep.individuals)
            XCTAssertEqual(rep2.parentLinks, rep.parentLinks, "version \(v.rawValue)")
            XCTAssertEqual(rep2.adoptiveLinks, rep.adoptiveLinks)
            let adam2 = try s2.persons(treeId: rep2.treeId).first { $0.givenName == "Adam" }!
            XCTAssertEqual(adam2.birthDate?.day, 12)
            XCTAssertTrue(adam2.extraGedcom.contains("1 _CUSTOM Preserved custom value"))
            XCTAssertEqual(adam2.uid, "7F3A9C10-0001-4000-8000-000000000001")
            XCTAssertEqual(try s2.db.count("SELECT COUNT(*) FROM sources WHERE title = 'Fixture Parish Register (synthetic)'"), 1)
        }
    }

    func testExportScopesAndLivingRedaction() throws {
        let s = try makeStore()
        let ids = try DemoDataset.load(into: s)
        let g = try FamilyGraph.load(from: s, treeIds: [ids.tree])
        let bio = ExportScope.biologicalRelatives(of: ids.root, graph: g)
        XCTAssertFalse(bio.contains(ids.people["jamie"]!), "adopted sibling is not a biological relative")
        XCTAssertTrue(bio.contains(ids.people["edward"]!))
        let text = try GedcomExporter(store: s).export(treeId: ids.tree, options: .init(personIds: bio))
        XCTAssertTrue(text.contains("1 NAME Living /Sample/"), "living people are redacted by default")
        XCTAssertFalse(text.contains("Jamie"))
        let verified = ExportScope.verifiedAncestors(of: ids.root, graph: g)
        XCTAssertTrue(verified.contains(ids.people["john"]!))
        XCTAssertFalse(verified.contains(ids.people["robert"]!), "Robert's link rests only on a user tree")
    }

    func testGedZipRoundTrip() throws {
        let ged = try Fixture.data("synthetic-v7.ged")
        let zip = GedZip.write([.init(name: "gedcom.ged", data: ged), .init(name: "media/photo.txt", data: Data("synthetic".utf8))])
        XCTAssertTrue(GedZip.isZip(zip))
        let (g, media) = try GedZip.gedcom(in: zip)
        XCTAssertEqual(g, ged)
        XCTAssertEqual(media.first?.name, "media/photo.txt")
        XCTAssertEqual(GedZip.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testRejectsNonGedcom() {
        XCTAssertThrowsError(try GedcomParser.parse(text: "hello world\nthis is not gedcom"))
    }

    func testImportProposesMergesAgainstExistingTree() throws {
        let s = try makeStore()
        let a = try GedcomImporter(store: s).importData(try Fixture.data("synthetic-family-5.5.1.ged"), options: .init(treeName: "First"))
        let b = try GedcomImporter(store: s).importData(try Fixture.data("synthetic-family-5.5.1.ged"), options: .init(treeName: "Second", compareWithTrees: [a.treeId]))
        XCTAssertGreaterThanOrEqual(b.mergeProposals, 6)
        let proposals = try s.candidates(kind: .merge)
        XCTAssertTrue(proposals.allSatisfy { $0.state == .pending }, "merges wait for approval")
    }
}
