import Foundation

/// Chromosome reference data.
public enum ChromosomeMap {
    /// GRCh37 (hg19) chromosome lengths in base pairs, 1–22 and X (index 23).
    public static let grch37Length: [Int: Int] = [
        1: 249_250_621, 2: 243_199_373, 3: 198_022_430, 4: 191_154_276, 5: 180_915_260, 6: 171_115_067, 7: 159_138_663,
        8: 146_364_022, 9: 141_213_431, 10: 135_534_747, 11: 135_006_516, 12: 133_851_895, 13: 115_169_878, 14: 107_349_540,
        15: 102_531_392, 16: 90_354_753, 17: 81_195_210, 18: 78_077_248, 19: 59_128_983, 20: 63_025_520, 21: 48_129_895,
        22: 51_304_566, 23: 155_270_560,
    ]
    /// Approximate sex-averaged genetic lengths in centimorgans (autosomes). These are rounded values of published
    /// sex-averaged maps; they are used for whole-chromosome simulation and for a uniform bp→cM conversion.
    /// Real recombination rates vary along each chromosome, so converted segment lengths are approximate.
    public static let approxCM: [Int: Double] = [
        1: 278, 2: 263, 3: 224, 4: 214, 5: 209, 6: 193, 7: 184, 8: 171, 9: 166, 10: 181, 11: 158, 12: 175,
        13: 125, 14: 120, 15: 141, 16: 134, 17: 128, 18: 126, 19: 107, 20: 108, 21: 62, 22: 72,
    ]
    public static var autosomalCM: Double { approxCM.values.reduce(0, +) }

    public static func centimorgans(chromosome: Int, start: Int, end: Int) -> Double {
        guard let bp = grch37Length[chromosome], let cm = approxCM[chromosome], end > start else { return 0 }
        return Double(end - start) / Double(bp) * cm
    }

    public static func label(_ c: Int) -> String {
        switch c { case 23: return "X"; case 24: return "Y"; case 25: return "XY"; case 26: return "MT"; default: return String(c) }
    }
    public static func number(_ s: String) -> Int? {
        let t = s.uppercased().replacingOccurrences(of: "CHR", with: "")
        switch t { case "X": return 23; case "Y": return 24; case "XY", "PAR": return 25; case "MT", "M": return 26; default: return Int(t) }
    }
}

/// One genotype call.
public struct SNPCall: Equatable, Sendable {
    public var chromosome: UInt8
    public var position: UInt32
    public var allele1: UInt8   // ASCII A/C/G/T/D/I, or "-" for no call
    public var allele2: UInt8
    public var isNoCall: Bool { allele1 == 45 || allele1 == 48 || allele1 == 0 } // '-' or '0'
    public var isHomozygous: Bool { allele1 == allele2 }
}

public struct RawDNAValidation: Sendable {
    public var vendor: String
    public var build: String
    public var buildSource: String
    public var linesRead = 0
    public var snps = 0
    public var noCalls = 0
    public var invalidLines = 0
    public var duplicatePositions = 0
    public var perChromosome: [String: Int] = [:]
    public var xHeterozygous = 0
    public var xCalls = 0
    public var yCalls = 0
    public var mtCalls = 0
    public var problems: [String] = []
    public var noCallRate: Double { snps == 0 ? 0 : Double(noCalls) / Double(snps) }
    public var isUsable: Bool { snps >= 10_000 && noCallRate < 0.2 && problems.allSatisfy { !$0.hasPrefix("Unusable") } }
}

public enum RawDNAError: Error, CustomStringConvertible {
    case unrecognisedFormat, empty
    public var description: String {
        switch self {
        case .unrecognisedFormat: return "This file is not a recognised raw DNA format (AncestryDNA, 23andMe, MyHeritage, FamilyTreeDNA, Living DNA or a 4-column genotype file)."
        case .empty: return "The file contains no genotype calls."
        }
    }
}

/// Parses consumer raw-DNA downloads. Everything runs on the device; the file is never uploaded.
public enum RawDNAParser {
    public struct Result: Sendable {
        public var calls: [SNPCall]
        public var validation: RawDNAValidation
    }

    public static func detectVendor(header: String, firstDataLine: String) -> String {
        let h = header.lowercased()
        if h.contains("23andme") { return "23andMe" }
        if h.contains("ancestrydna") || firstDataLine.lowercased().hasPrefix("rsid\tchromosome\tposition\tallele1\tallele2") { return "AncestryDNA" }
        if h.contains("myheritage") { return "MyHeritage" }
        if h.contains("living dna") || h.contains("livingdna") { return "Living DNA" }
        if firstDataLine.uppercased().replacingOccurrences(of: "\"", with: "").hasPrefix("RSID,CHROMOSOME,POSITION,RESULT") { return "FamilyTreeDNA" }
        return "Generic genotype file"
    }

    public static func detectBuild(header: String) -> (String, String) {
        let h = header.lowercased()
        if h.contains("grch38") || h.contains("build 38") || h.contains("hg38") { return ("GRCh38", "declared in file header") }
        if h.contains("grch37") || h.contains("build 37") || h.contains("hg19") || h.contains("build37") { return ("GRCh37", "declared in file header") }
        if h.contains("build 36") || h.contains("hg18") || h.contains("ncbi36") { return ("NCBI36", "declared in file header") }
        return ("unknown", "not stated in the file")
    }

    public static func parse(data: Data) throws -> Result {
        guard !data.isEmpty else { throw RawDNAError.empty }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw RawDNAError.unrecognisedFormat }
        return try parse(text: text)
    }

    static func validAllele(_ b: UInt8) -> Bool { b == 65 || b == 67 || b == 71 || b == 84 || b == 68 || b == 73 || b == 45 } // A C G T D I -

    static func uint32(_ f: ArraySlice<UInt8>) -> UInt32? {
        guard !f.isEmpty, f.count <= 10 else { return nil }
        var v: UInt64 = 0
        for b in f { guard b >= 48 && b <= 57 else { return nil }; v = v * 10 + UInt64(b - 48) }
        return v <= UInt64(UInt32.max) ? UInt32(v) : nil
    }

    static func chromosome(_ f: ArraySlice<UInt8>) -> Int? {
        if let n = uint32(f), n >= 1 && n <= 26 { return Int(n) }
        guard let n = ChromosomeMap.number(String(decoding: f, as: UTF8.self)), (1...26).contains(n) else { return nil }
        return n
    }

    public static func parse(text: String) throws -> Result {
        var header = ""
        var calls: [SNPCall] = []
        calls.reserveCapacity(700_000)
        var v = RawDNAValidation(vendor: "", build: "", buildSource: "")
        var firstData: String?
        var columns: Int?
        var seen = Set<UInt64>()
        var perChrom: [Int: Int] = [:]
        for lineSub in text.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            v.linesRead += 1
            if lineSub.hasPrefix("#") { if header.count < 20_000 { header += lineSub + "\n" }; continue }
            if firstData == nil {
                firstData = String(lineSub)
                v.vendor = detectVendor(header: header, firstDataLine: String(lineSub))
                let lower = lineSub.lowercased()
                if lower.hasPrefix("rsid") || lower.hasPrefix("\"rsid") { continue } // column header row
            }
            // Byte-level field split (files have ~650,000 lines).
            let bytes = Array(lineSub.utf8)
            let sep: UInt8 = bytes.contains(9) ? 9 : 44
            var fields: [ArraySlice<UInt8>] = []
            fields.reserveCapacity(5)
            var start = 0
            for i in 0...bytes.count where i == bytes.count || bytes[i] == sep {
                var lo = start, hi = i
                while lo < hi && (bytes[lo] == 34 || bytes[lo] == 32) { lo += 1 }
                while hi > lo && (bytes[hi - 1] == 34 || bytes[hi - 1] == 32) { hi -= 1 }
                fields.append(bytes[lo..<hi])
                start = i + 1
            }
            guard fields.count >= 4, let chrom = Self.chromosome(fields[1]), let pos = Self.uint32(fields[2]) else { v.invalidLines += 1; continue }
            columns = columns ?? fields.count
            var a1: UInt8 = 45, a2: UInt8 = 45
            if fields.count >= 5 && columns! >= 5 {
                // AncestryDNA: separate allele columns; "0" is a no-call.
                let x = fields[3].first ?? 45, y = fields[4].first ?? 45
                a1 = x == 48 ? 45 : x; a2 = y == 48 ? 45 : y
            } else {
                let g = fields[3]
                if g.count == 2 { a1 = g[g.startIndex]; a2 = g[g.startIndex + 1] }
                else if g.count == 1 { a1 = g[g.startIndex]; a2 = a1 } // hemizygous X/Y/MT calls
            }
            guard Self.validAllele(a1) && Self.validAllele(a2) else { v.invalidLines += 1; continue }
            let key = UInt64(chrom) << 32 | UInt64(pos)
            if !seen.insert(key).inserted { v.duplicatePositions += 1; continue }
            let call = SNPCall(chromosome: UInt8(chrom), position: pos, allele1: a1, allele2: a2)
            calls.append(call)
            perChrom[chrom, default: 0] += 1
            if call.isNoCall { v.noCalls += 1 }
            switch chrom {
            case 23: if !call.isNoCall { v.xCalls += 1; if !call.isHomozygous { v.xHeterozygous += 1 } }
            case 24: if !call.isNoCall { v.yCalls += 1 }
            case 26: if !call.isNoCall { v.mtCalls += 1 }
            default: break
            }
        }
        guard !calls.isEmpty else { throw firstData == nil ? RawDNAError.empty : RawDNAError.unrecognisedFormat }
        if v.vendor.isEmpty { v.vendor = detectVendor(header: header, firstDataLine: firstData ?? "") }
        (v.build, v.buildSource) = detectBuild(header: header)
        if v.build == "unknown" && ["23andMe", "AncestryDNA", "MyHeritage", "FamilyTreeDNA"].contains(v.vendor) {
            v.problems.append("The genome build is not stated in the file. Most consumer downloads use GRCh37, but this was not assumed.")
        }
        v.snps = calls.count
        v.perChromosome = Dictionary(uniqueKeysWithValues: perChrom.map { (ChromosomeMap.label($0.key), $0.value) })
        let autosomes = (1...22).filter { (perChrom[$0] ?? 0) > 0 }.count
        if autosomes < 22 { v.problems.append("Unusable for matching: only \(autosomes) of 22 autosomes contain calls.") }
        if v.snps < 10_000 { v.problems.append("Unusable for matching: only \(v.snps) SNPs (consumer files normally contain 500,000–700,000).") }
        if v.noCallRate >= 0.2 { v.problems.append("Unusable for matching: \(Int(v.noCallRate * 100))% of calls are no-calls.") }
        if v.invalidLines > 0 { v.problems.append("\(v.invalidLines) line(s) could not be read and were skipped.") }
        if v.duplicatePositions > 0 { v.problems.append("\(v.duplicatePositions) duplicate position(s) were ignored.") }
        calls.sort { ($0.chromosome, $0.position) < ($1.chromosome, $1.position) }
        return Result(calls: calls, validation: v)
    }

    /// Compact binary form (7 bytes per call) for encrypted storage in the vault.
    public static func pack(_ calls: [SNPCall]) -> Data {
        var d = Data(capacity: calls.count * 7 + 8)
        d.append(contentsOf: Array("WFTDNA1\0".utf8))
        for c in calls {
            d.append(c.chromosome)
            withUnsafeBytes(of: c.position.littleEndian) { d.append(contentsOf: $0) }
            d.append(c.allele1); d.append(c.allele2)
        }
        return d
    }

    public static func unpack(_ d: Data) -> [SNPCall]? {
        let b = [UInt8](d)
        guard b.count >= 8, Array(b[0..<7]) == Array("WFTDNA1".utf8) else { return nil }
        var out: [SNPCall] = []
        out.reserveCapacity((b.count - 8) / 7)
        var i = 8
        while i + 7 <= b.count {
            let pos = UInt32(b[i + 1]) | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3]) << 16 | UInt32(b[i + 4]) << 24
            out.append(SNPCall(chromosome: b[i], position: pos, allele1: b[i + 5], allele2: b[i + 6]))
            i += 7
        }
        return out
    }
}

/// One-to-one comparison of two raw DNA files (both with recorded consent), finding half-identical regions:
/// runs of SNPs with no opposite-homozygous calls (e.g. AA vs GG). This is the standard technique used by
/// third-party comparison tools. Segment lengths use the approximate uniform bp→cM conversion above.
public enum KitComparison {
    public struct Options: Sendable {
        public var minimumCM = 7.0
        public var minimumSNPs = 500
        public init(minimumCM: Double = 7.0, minimumSNPs: Int = 500) { self.minimumCM = minimumCM; self.minimumSNPs = minimumSNPs }
    }
    public struct Segment: Equatable, Sendable { public var chromosome: Int; public var start: Int; public var end: Int; public var snps: Int; public var cm: Double }
    public struct Result: Sendable {
        public var segments: [Segment]
        public var totalCM: Double
        public var longestCM: Double
        public var overlappingSNPs: Int
        public var warnings: [String]
    }

    public static func compare(_ a: [SNPCall], _ b: [SNPCall], buildA: String, buildB: String, options: Options = Options()) -> Result {
        var warnings: [String] = []
        if buildA != buildB || buildA == "unknown" {
            warnings.append("The two files use different or unknown genome builds (\(buildA) / \(buildB)); positions may not line up and results can be wrong.")
        }
        if buildA != "GRCh37" { warnings.append("cM lengths are approximated using GRCh37 chromosome sizes.") }
        var i = 0, j = 0
        var segments: [Segment] = []
        var overlap = 0
        var runChrom = -1, runStart = 0, runEnd = 0, runSNPs = 0
        func closeRun() {
            guard runChrom > 0, runChrom <= 22, runSNPs >= options.minimumSNPs else { return }
            let cm = ChromosomeMap.centimorgans(chromosome: runChrom, start: runStart, end: runEnd)
            if cm >= options.minimumCM { segments.append(Segment(chromosome: runChrom, start: runStart, end: runEnd, snps: runSNPs, cm: cm)) }
        }
        while i < a.count && j < b.count {
            let x = a[i], y = b[j]
            if (x.chromosome, x.position) < (y.chromosome, y.position) { i += 1; continue }
            if (y.chromosome, y.position) < (x.chromosome, x.position) { j += 1; continue }
            i += 1; j += 1
            guard x.chromosome <= 22, !x.isNoCall, !y.isNoCall else { continue }
            overlap += 1
            let chrom = Int(x.chromosome)
            if chrom != runChrom { closeRun(); runChrom = chrom; runStart = Int(x.position); runEnd = runStart; runSNPs = 0 }
            let oppositeHomozygous = x.isHomozygous && y.isHomozygous && x.allele1 != y.allele1
            if oppositeHomozygous {
                closeRun()
                runStart = Int(x.position); runEnd = runStart; runSNPs = 0
            } else {
                runEnd = Int(x.position); runSNPs += 1
            }
        }
        closeRun()
        if overlap < 100_000 { warnings.append("Only \(overlap) SNPs overlap between the files; small segments may be false positives or missed.") }
        return Result(segments: segments, totalCM: segments.reduce(0) { $0 + $1.cm }, longestCM: segments.map(\.cm).max() ?? 0,
                      overlappingSNPs: overlap, warnings: warnings)
    }
}
