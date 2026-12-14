import Foundation

/// Identifier helpers. Identifiers are random UUID strings; GEDCOM xrefs are kept separately.
public enum WTID {
    public static func make() -> String { UUID().uuidString.lowercased() }
}

/// Injectable clock so tests are deterministic.
public struct Clock: Sendable {
    public var now: @Sendable () -> Date
    public init(now: @escaping @Sendable () -> Date) { self.now = now }
    public static let system = Clock { Date() }
    public static func fixed(_ d: Date) -> Clock { Clock { d } }
}

public enum ISO8601 {
    private static let fmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let lock = NSLock()
    public static func string(_ d: Date) -> String { lock.lock(); defer { lock.unlock() }; return fmt.string(from: d) }
    public static func date(_ s: String) -> Date? { lock.lock(); defer { lock.unlock() }; return fmt.date(from: s) }
}

/// Compact JSON helpers for columns that hold structured data.
public enum JSON {
    public static func encode<T: Encodable>(_ v: T) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        guard let d = try? e.encode(v) else { return "null" }
        return String(decoding: d, as: UTF8.self)
    }
    public static func decode<T: Decodable>(_ type: T.Type, _ s: String?) -> T? {
        guard let s, let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    public static func object(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }
}

/// Deterministic, platform-independent pseudo-random generator (SplitMix64).
/// Used by the DNA inheritance simulation so results are identical on every device.
public struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform double in [0, 1).
    public mutating func unit() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
    /// Poisson-distributed integer (Knuth's method; fine for small means such as crossovers per chromosome).
    public mutating func poisson(_ mean: Double) -> Int {
        let l = exp(-mean)
        var k = 0
        var p = 1.0
        repeat { k += 1; p *= unit() } while p > l
        return k - 1
    }
}

/// English ordinals: 1st, 2nd, 3rd, 4th, 11th, 12th, 13th, 21st, 102nd …
public func ordinal(_ n: Int) -> String {
    let mod100 = n % 100
    let suffix: String
    if (11...13).contains(mod100) { suffix = "th" }
    else {
        switch n % 10 {
        case 1: suffix = "st"
        case 2: suffix = "nd"
        case 3: suffix = "rd"
        default: suffix = "th"
        }
    }
    return "\(n)\(suffix)"
}

/// "once", "twice", "3 times" — used in "removed" labels.
public func timesWord(_ n: Int) -> String {
    switch n {
    case 1: return "once"
    case 2: return "twice"
    default: return "\(n) times"
    }
}

extension String {
    /// Lower-cased, diacritics removed, punctuation collapsed to single spaces.
    public var normalizedForMatching: String {
        // Fast path for plain ASCII (the common case; Foundation folding is slow on large trees).
        if self.utf8.allSatisfy({ $0 < 128 }) {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(self.utf8.count)
            var lastSpace = true
            for b in self.utf8 {
                if (b >= 48 && b <= 57) || (b >= 97 && b <= 122) { bytes.append(b); lastSpace = false }
                else if b >= 65 && b <= 90 { bytes.append(b + 32); lastSpace = false }
                else if !lastSpace { bytes.append(32); lastSpace = true }
            }
            if bytes.last == 32 { bytes.removeLast() }
            return String(decoding: bytes, as: UTF8.self)
        }
        let folded = self.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        var lastSpace = true
        for ch in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) {
                out.unicodeScalars.append(ch)
                lastSpace = false
            } else if !lastSpace {
                out.append(" ")
                lastSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    public var nilIfEmpty: String? { let t = trimmed; return t.isEmpty ? nil : t }
}

/// Name and text similarity measures used by the identity matcher.
public enum Similarity {
    /// Jaro–Winkler similarity in [0, 1].
    public static func jaroWinkler(_ a: String, _ b: String) -> Double {
        let s1 = Array(a), s2 = Array(b)
        if s1.isEmpty && s2.isEmpty { return 1 }
        if s1.isEmpty || s2.isEmpty { return 0 }
        let window = max(0, max(s1.count, s2.count) / 2 - 1)
        var m1 = [Bool](repeating: false, count: s1.count)
        var m2 = [Bool](repeating: false, count: s2.count)
        var matches = 0
        for i in 0..<s1.count {
            let lo = max(0, i - window), hi = min(s2.count - 1, i + window)
            if lo > hi { continue }
            for j in lo...hi where !m2[j] && s1[i] == s2[j] {
                m1[i] = true; m2[j] = true; matches += 1; break
            }
        }
        if matches == 0 { return 0 }
        var t = 0, k = 0
        for i in 0..<s1.count where m1[i] {
            while !m2[k] { k += 1 }
            if s1[i] != s2[k] { t += 1 }
            k += 1
        }
        let m = Double(matches)
        let jaro = (m / Double(s1.count) + m / Double(s2.count) + (m - Double(t) / 2) / m) / 3
        var prefix = 0
        for i in 0..<min(4, min(s1.count, s2.count)) { if s1[i] == s2[i] { prefix += 1 } else { break } }
        return jaro + Double(prefix) * 0.1 * (1 - jaro)
    }

    /// American Soundex code (e.g. "Robert" → "R163").
    public static func soundex(_ s: String) -> String {
        let letters = Array(s.normalizedForMatching.uppercased().filter { $0.isLetter && $0.isASCII })
        guard let first = letters.first else { return "" }
        func code(_ c: Character) -> Character? {
            switch c {
            case "B", "F", "P", "V": return "1"
            case "C", "G", "J", "K", "Q", "S", "X", "Z": return "2"
            case "D", "T": return "3"
            case "L": return "4"
            case "M", "N": return "5"
            case "R": return "6"
            default: return nil
            }
        }
        var out = String(first)
        var last = code(first)
        for c in letters.dropFirst() {
            let cd = code(c)
            if let cd, cd != last { out.append(cd) }
            if c != "H" && c != "W" { last = cd }
            if out.count == 4 { break }
        }
        while out.count < 4 { out.append("0") }
        return out
    }

    /// Token-set overlap (Jaccard) of two place strings.
    public static func placeOverlap(_ a: String?, _ b: String?) -> Double? {
        guard let a = a?.normalizedForMatching, let b = b?.normalizedForMatching, !a.isEmpty, !b.isEmpty else { return nil }
        let ta = Set(a.split(separator: " ").map(String.init)), tb = Set(b.split(separator: " ").map(String.init))
        let inter = ta.intersection(tb).count
        let union = ta.union(tb).count
        return union == 0 ? nil : Double(inter) / Double(union)
    }
}

/// Simple per-key rate limiter (minimum interval between requests to the same host).
public actor RateLimiter {
    private var last: [String: Date] = [:]
    private let interval: TimeInterval
    public init(minimumInterval: TimeInterval) { interval = minimumInterval }
    public func wait(for key: String) async {
        let now = Date()
        if let l = last[key] {
            let delta = now.timeIntervalSince(l)
            if delta < interval {
                let ns = UInt64((interval - delta) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
            }
        }
        last[key] = Date()
    }
}
