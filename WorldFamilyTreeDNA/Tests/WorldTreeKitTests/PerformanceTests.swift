import XCTest
@testable import WorldTreeKit

/// Measured performance on synthetic data. Sizes come from WFT_PERF_SIZES (default "1000,10000"); CI also runs
/// 50000 and 100000. Results are printed as `PERF <metric> <people> <value>` lines and collected into the docs
/// by hand from real runs only. Thresholds below are generous sanity bounds, not promises.
final class PerformanceTests: XCTestCase {
    var sizes: [Int] {
        (ProcessInfo.processInfo.environment["WFT_PERF_SIZES"] ?? "1000,10000").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    func time<T>(_ label: String, _ n: Int, _ body: () throws -> T) rethrows -> T {
        let t0 = Date()
        let r = try body()
        let ms = Date().timeIntervalSince(t0) * 1000
        print(String(format: "PERF %@ %d %.1f ms", label, n, ms))
        return r
    }

    func testTreeScale() throws {
        for n in sizes {
            let path = tempDBPath()
            defer { for ext in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + ext) } }
            let s = try WorldStore(path: path)
            let (tree, newest) = try time("insert-people+links", n) { try SyntheticData.populate(s, count: n, generations: 25) }
            let graph = try time("graph-load", n) { try FamilyGraph.load(from: s, treeIds: [tree]) }
            XCTAssertEqual(graph.count, n)
            let leaf = graph.node(newest[0])!
            let anc = time("ancestors-all-generations", n) { graph.ancestors(of: leaf, filter: .biological) }
            XCTAssertGreaterThan(anc.depth.count, 24, "pedigree reaches the earliest generation")
            let engine = RelationshipEngine(graph: graph)
            let r = time("relationship-query", n) { engine.relationship(from: newest[0], to: newest[newest.count - 1]) }
            XCTAssertNotEqual(r.kind, .none)
            _ = time("cycle-check", n) { graph.findCycles() }
            _ = try time("name-search", n) { try s.searchPersons("Thomas", limit: 50) }
            _ = try time("evidencelock-check", n) { try EvidenceLock.check(store: s, treeIds: [tree]) }
            try s.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
            print("PERF db-size(checkpointed) \(n) \(bytes) bytes")
        }
    }

    func testGedcomScale() throws {
        for n in sizes {
            let s = try makeStore()
            let text = SyntheticData.gedcom(count: n)
            let rep = try time("gedcom-import", n) { try GedcomImporter(store: s).importData(Data(text.utf8), options: .init(treeName: "Bench")) }
            XCTAssertEqual(rep.individuals, n)
            let out = try time("gedcom-export", n) { try GedcomExporter(store: s).export(treeId: rep.treeId, options: .init()) }
            XCTAssertTrue(out.hasPrefix("0 HEAD"))
            _ = try time("duplicate-scan", n) { try IdentityMatcher(store: s).duplicatePairs(treeIds: [rep.treeId]) }
        }
    }

    func testDNAModelCost() throws {
        let m = SharedDNAModel(trials: 1500)
        _ = time("dna-model-catalog-1500-trials", SharedDNAModel.catalog.count) { RelationshipEstimator.estimate(sharedCM: 212, model: m) }
        let (text, _) = syntheticRawDNA(format: "23andMe", perChromosome: 30_000)
        let kit = try time("raw-dna-parse", 22 * 30_000) { try RawDNAParser.parse(text: text) }
        _ = time("kit-compare", kit.calls.count) { KitComparison.compare(kit.calls, kit.calls, buildA: "GRCh37", buildB: "GRCh37") }
    }
}
