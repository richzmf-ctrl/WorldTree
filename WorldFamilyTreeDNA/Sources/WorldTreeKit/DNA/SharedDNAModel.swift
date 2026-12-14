import Foundation

/// A genealogical relationship described by generations to the common ancestor(s).
public struct RelationshipModel: Hashable, Sendable, Codable {
    public var generationsA: Int
    public var generationsB: Int
    /// Two common ancestors (a couple) or one.
    public var full: Bool
    public init(_ a: Int, _ b: Int, full: Bool = true) { generationsA = a; generationsB = b; self.full = b == 0 ? false : full }
    public var meioses: Int { generationsA + generationsB }
    public var label: String {
        Kinship.label(generationsA: generationsA, generationsB: generationsB, sexB: .unknown, half: !full && generationsB > 0)
            .replacingOccurrences(of: "parent", with: "parent/child")
            .replacingOccurrences(of: "parent/child/child", with: "parent/child")
    }
    /// Symmetric description used in DNA ranges ("grandparent / grandchild", "1st cousin once removed").
    public var symmetricLabel: String {
        if generationsB == 0 {
            let up = Kinship.label(generationsA: generationsA, generationsB: 0, sexB: .unknown, half: false)
            let down = Kinship.label(generationsA: 0, generationsB: generationsA, sexB: .unknown, half: false)
            return "\(up) / \(down)"
        }
        let a = max(generationsA, generationsB), b = min(generationsA, generationsB)
        let l = Kinship.label(generationsA: a, generationsB: b, sexB: .unknown, half: !full)
        if b == 1 && a > 1 {
            let n = Kinship.label(generationsA: b, generationsB: a, sexB: .unknown, half: !full)
            return "\(l) / \(n)"
        }
        return l
    }
}

/// Distribution of shared autosomal DNA for one relationship, produced by simulation.
public struct SharedDNADistribution: Sendable {
    public var model: RelationshipModel
    public var samples: [Double]   // sorted, detected cM (segments ≥ threshold)
    public var mean: Double { samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count) }
    public func percentile(_ p: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let idx = min(samples.count - 1, max(0, Int((Double(samples.count - 1) * p).rounded())))
        return samples[idx]
    }
    /// Fraction of simulated pairs sharing no detectable segment.
    public var probabilityNoMatch: Double { samples.isEmpty ? 1 : Double(samples.filter { $0 == 0 }.count) / Double(samples.count) }
}

/// Models how much DNA relatives share by simulating inheritance.
///
/// Method: each autosome is modelled with its approximate genetic length; crossovers per meiosis are Poisson with
/// mean = length/100 (Haldane, no interference) at uniform positions. Founder haplotypes are labelled; DNA is
/// "shared" wherever the two relatives carry a copy of the same founder haplotype (counted once, as testing
/// companies do). Only segments of at least `thresholdCM` are counted. The result is a model, not an empirical
/// survey: real distributions differ somewhat (sex-specific maps, crossover interference, detection errors,
/// endogamy). Every number shown in the app is labelled as model-based.
public final class SharedDNAModel: @unchecked Sendable {
    public let thresholdCM: Double
    public let trials: Int
    public let seed: UInt64
    private var cache: [RelationshipModel: SharedDNADistribution] = [:]
    private let lock = NSLock()

    public init(thresholdCM: Double = 7, trials: Int = 1500, seed: UInt64 = 0x5EED_2026) {
        self.thresholdCM = thresholdCM; self.trials = trials; self.seed = seed
    }

    public static let shared = SharedDNAModel()

    /// Relationships considered by the estimator.
    public static let catalog: [RelationshipModel] = {
        var out: [RelationshipModel] = [RelationshipModel(1, 0), RelationshipModel(1, 1), RelationshipModel(1, 1, full: false),
                                        RelationshipModel(2, 0), RelationshipModel(2, 1), RelationshipModel(2, 1, full: false),
                                        RelationshipModel(3, 0), RelationshipModel(3, 1), RelationshipModel(4, 0)]
        for g in 2...9 {
            out.append(RelationshipModel(g, g))
            if g <= 5 { out.append(RelationshipModel(g, g, full: false)) }
            out.append(RelationshipModel(g + 1, g))
            if g <= 5 { out.append(RelationshipModel(g + 2, g)) }
        }
        return out
    }()

    public func distribution(_ m: RelationshipModel) -> SharedDNADistribution {
        lock.lock(); defer { lock.unlock() }
        if let d = cache[m] { return d }
        var rng = SplitMix64(seed: seed &+ UInt64(m.generationsA * 1000 + m.generationsB * 10 + (m.full ? 1 : 0)))
        var samples: [Double] = []
        samples.reserveCapacity(trials)
        for _ in 0..<trials { samples.append(simulatePair(m, &rng).total) }
        samples.sort()
        let d = SharedDNADistribution(model: m, samples: samples)
        cache[m] = d
        return d
    }

    /// Versioned key for persisting simulated distributions (bump when the simulation changes).
    public var cacheKey: String { "dnamodel.v1.\(Int(thresholdCM)).\(trials).\(seed)" }

    /// Serialises every computed distribution (Float32 samples) so the one-off simulation cost is paid once per install.
    public func exportCache() -> Data {
        lock.lock(); defer { lock.unlock() }
        var out = Data()
        for (m, d) in cache {
            var header = [Int32(m.generationsA), Int32(m.generationsB), m.full ? 1 : 0, Int32(d.samples.count)]
            out.append(Data(bytes: &header, count: 16))
            var f = d.samples.map { Float32($0) }
            out.append(Data(bytes: &f, count: f.count * 4))
        }
        return out
    }

    /// Loads distributions saved by `exportCache()`. Malformed data is ignored.
    @discardableResult
    public func importCache(_ data: Data) -> Int {
        let bytes = [UInt8](data)
        var i = 0, n = 0
        func int32(_ at: Int) -> Int32 { bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Int32.self) } }
        lock.lock(); defer { lock.unlock() }
        while i + 16 <= bytes.count {
            let a = Int(int32(i)), b = Int(int32(i + 4)), full = int32(i + 8) == 1, count = Int(int32(i + 12))
            i += 16
            guard count == trials, a >= 0, b >= 0, i + count * 4 <= bytes.count else { break }
            let samples = (0..<count).map { k in Double(bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i + k * 4, as: Float32.self) }) }
            i += count * 4
            let m = RelationshipModel(a, b, full: full)
            cache[m] = SharedDNADistribution(model: m, samples: samples)
            n += 1
        }
        return n
    }

    /// True once every catalogued relationship has been simulated (estimates are then instant).
    public var isWarm: Bool { lock.lock(); defer { lock.unlock() }; return Self.catalog.allSatisfy { cache[$0] != nil } }

    /// Simulates the estimator's whole catalogue (a few seconds the first time).
    public func warmUp() { for m in Self.catalog { _ = distribution(m) } }

    // MARK: Simulation

    /// Haplotype as sorted intervals [start, end) carrying a founder label (0 = unrelated DNA).
    typealias Hap = [(start: Double, end: Double, label: Int)]

    func meiosis(_ h1: Hap, _ h2: Hap, length: Double, _ rng: inout SplitMix64) -> Hap {
        let k = rng.poisson(length / 100)
        var cuts: [Double] = (0..<k).map { _ in rng.unit() * length }
        cuts.sort()
        var bounds = [0.0] + cuts + [length]
        bounds = bounds.reduce(into: [Double]()) { if $0.last != $1 { $0.append($1) } }
        var useFirst = rng.next() & 1 == 0
        var out: Hap = []
        for i in 0..<(bounds.count - 1) {
            let lo = bounds[i], hi = bounds[i + 1]
            for seg in (useFirst ? h1 : h2) where seg.end > lo && seg.start < hi {
                let s = max(lo, seg.start), e = min(hi, seg.end)
                if let last = out.last, last.label == seg.label, abs(last.end - s) < 1e-9 { out[out.count - 1].end = e }
                else { out.append((s, e, seg.label)) }
            }
            useFirst.toggle()
        }
        return out
    }

    /// Descends `gens` generations from the founders and returns the descendant's two haplotypes.
    func descend(gens: Int, founders: [Hap], length: Double, _ rng: inout SplitMix64) -> (Hap, Hap) {
        let unrelated: Hap = [(0, length, 0)]
        if gens == 0 { return (founders[0], founders[1]) }
        var h1 = meiosis(founders[0], founders[1], length: length, &rng)
        var h2 = founders.count == 4 ? meiosis(founders[2], founders[3], length: length, &rng) : unrelated
        for _ in 1..<gens {
            let next = meiosis(h1, h2, length: length, &rng)
            h1 = next; h2 = unrelated
        }
        return (h1, h2)
    }

    func simulatePair(_ m: RelationshipModel, _ rng: inout SplitMix64) -> (total: Double, segments: Int, longest: Double) {
        var total = 0.0, segs = 0, longest = 0.0
        for chrom in 1...22 {
            let L = ChromosomeMap.approxCM[chrom]!
            let founders: [Hap] = m.full ? [[(0, L, 1)], [(0, L, 2)], [(0, L, 3)], [(0, L, 4)]] : [[(0, L, 1)], [(0, L, 2)]]
            let a = descend(gens: m.generationsA, founders: founders, length: L, &rng)
            let b = descend(gens: m.generationsB, founders: founders, length: L, &rng)
            // Sweep the elementary intervals of the four haplotypes in order (all are sorted and cover [0, L)).
            let haps = [a.0, a.1, b.0, b.1]
            var idx = [0, 0, 0, 0]
            var x = 0.0
            var runStart: Double?
            var runEnd = 0.0
            func close() {
                if let s = runStart {
                    let len = runEnd - s
                    if len >= thresholdCM { total += len; segs += 1; longest = max(longest, len) }
                }
                runStart = nil
            }
            while x < L - 1e-12 {
                var next = L
                var lab = [0, 0, 0, 0]
                for k in 0..<4 {
                    let h = haps[k]
                    while idx[k] < h.count && h[idx[k]].end <= x + 1e-12 { idx[k] += 1 }
                    if idx[k] < h.count, h[idx[k]].start <= x + 1e-12 {
                        lab[k] = h[idx[k]].label; next = min(next, h[idx[k]].end)
                    } else if idx[k] < h.count {
                        next = min(next, h[idx[k]].start)
                    }
                }
                let shared = (lab[0] != 0 && (lab[0] == lab[2] || lab[0] == lab[3])) || (lab[1] != 0 && (lab[1] == lab[2] || lab[1] == lab[3]))
                if shared {
                    if runStart == nil { runStart = x }
                    runEnd = next
                } else { close() }
                x = next
            }
            close()
        }
        return (total, segs, longest)
    }
}

/// Relationship estimation from total shared cM.
public struct RelationshipEstimate: Sendable, Identifiable {
    public var id: String { model.symmetricLabel }
    public var model: RelationshipModel
    public var simulatedMean: Double
    public var simulatedRange: ClosedRange<Double>   // 0.5th–99.5th percentile
    public var withinRange: Bool
    /// Relative likelihood under the simulation model with equal weight per listed relationship.
    /// Not a calibrated probability.
    public var relativeLikelihood: Double
}

public enum RelationshipEstimator {
    /// Ranks catalogued relationships by how well they explain `sharedCM`.
    public static func estimate(sharedCM: Double, model: SharedDNAModel = .shared, maxResults: Int = 8) -> [RelationshipEstimate] {
        var out: [RelationshipEstimate] = []
        for m in SharedDNAModel.catalog {
            let d = model.distribution(m)
            let lo = d.percentile(0.005), hi = d.percentile(0.995)
            // Kernel density at the observation (Gaussian kernel, bandwidth scaled to the distribution's spread).
            let spread = max(5, (d.percentile(0.84) - d.percentile(0.16)) / 2)
            let h = max(4, 1.06 * spread * pow(Double(d.samples.count), -0.2))
            var dens = 0.0
            if sharedCM <= 0 {
                dens = d.probabilityNoMatch
            } else {
                for s in d.samples where s > 0 { let z = (sharedCM - s) / h; dens += exp(-0.5 * z * z) }
                dens /= Double(d.samples.count) * h * 2.5066
            }
            out.append(RelationshipEstimate(model: m, simulatedMean: d.mean, simulatedRange: lo...hi,
                                            withinRange: sharedCM >= lo && sharedCM <= hi, relativeLikelihood: dens))
        }
        let total = out.reduce(0) { $0 + $1.relativeLikelihood }
        if total > 0 { for i in out.indices { out[i].relativeLikelihood /= total } }
        return Array(out.filter { $0.withinRange || $0.relativeLikelihood > 0.001 }
            .sorted { $0.relativeLikelihood > $1.relativeLikelihood }.prefix(maxResults))
    }

    /// Whether a genealogical relationship (from a family tree) is compatible with an observed amount of shared DNA.
    public static func isCompatible(sharedCM: Double, generationsA: Int, generationsB: Int, full: Bool, model: SharedDNAModel = .shared) -> (compatible: Bool, range: ClosedRange<Double>, mean: Double) {
        let m = RelationshipModel(generationsA, generationsB, full: full)
        let d = model.distribution(m)
        let lo = d.percentile(0.005), hi = d.percentile(0.995)
        return (sharedCM >= lo && sharedCM <= hi, lo...hi, d.mean)
    }
}
