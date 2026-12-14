import Foundation

/// A genealogical date as written in records and GEDCOM files: exact, approximate, bounded or a range.
/// Years before the common era are stored as negative numbers (44 BC → -44).
public struct GenealogyDate: Equatable, Codable, Sendable {
    public enum Qualifier: String, Codable, Sendable {
        case exact, about, calculated, estimated, before, after, between, from, to, fromTo, interpreted, phrase
    }

    public var original: String
    public var qualifier: Qualifier
    public var year: Int?
    public var month: Int?
    public var day: Int?
    public var year2: Int?
    public var month2: Int?
    public var day2: Int?
    public var calendar: String
    public var phrase: String?

    public init(original: String, qualifier: Qualifier = .exact, year: Int? = nil, month: Int? = nil, day: Int? = nil,
                year2: Int? = nil, month2: Int? = nil, day2: Int? = nil, calendar: String = "GREGORIAN", phrase: String? = nil) {
        self.original = original; self.qualifier = qualifier; self.year = year; self.month = month; self.day = day
        self.year2 = year2; self.month2 = month2; self.day2 = day2; self.calendar = calendar; self.phrase = phrase
    }

    /// A single year (exact).
    public static func year(_ y: Int) -> GenealogyDate { GenealogyDate(original: y < 0 ? "\(-y) BCE" : "\(y)", year: y) }

    static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
    static let monthNames = ["JANUARY", "FEBRUARY", "MARCH", "APRIL", "MAY", "JUNE", "JULY", "AUGUST", "SEPTEMBER", "OCTOBER", "NOVEMBER", "DECEMBER"]

    /// Parses GEDCOM 5.5 / 5.5.1 / 7 date values plus ISO "YYYY-MM-DD". Returns nil only for empty input;
    /// unparseable text is kept as a `.phrase` so nothing from the record is lost.
    public static func parse(_ raw: String?) -> GenealogyDate? {
        guard let raw = raw?.trimmed, !raw.isEmpty else { return nil }
        var text = raw.uppercased()
        var calendar = "GREGORIAN"
        var phrase: String?

        // GEDCOM 5.5.1 phrase in parentheses: "INT 1850 (about the time of the flood)" or "(unknown)".
        if let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"), open < close {
            phrase = String(raw[raw.index(after: open)..<close]).trimmed
            text = String(text[..<open]).trimmed
            if text.isEmpty { return GenealogyDate(original: raw, qualifier: .phrase, phrase: phrase) }
        }
        // Calendar escapes: 5.5.1 "@#DJULIAN@", 7.0 "JULIAN".
        for (esc, name) in [("@#DGREGORIAN@", "GREGORIAN"), ("@#DJULIAN@", "JULIAN"), ("@#DHEBREW@", "HEBREW"), ("@#DFRENCH R@", "FRENCH_R"),
                            ("GREGORIAN ", "GREGORIAN"), ("JULIAN ", "JULIAN"), ("HEBREW ", "HEBREW"), ("FRENCH_R ", "FRENCH_R")] {
            if let r = text.range(of: esc) { calendar = name; text.removeSubrange(r); text = text.trimmed }
        }

        // ISO 8601 date (not GEDCOM, but common in user input and CSV exports).
        let isoParts = text.split(separator: "-").map(String.init)
        if isoParts.count == 3, let y = Int(isoParts[0]), isoParts[0].count == 4, let m = Int(isoParts[1]), let d = Int(isoParts[2]), (1...12).contains(m), (1...31).contains(d) {
            return GenealogyDate(original: raw, qualifier: .exact, year: y, month: m, day: d, calendar: calendar)
        }

        var tokens = text.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return GenealogyDate(original: raw, qualifier: .phrase, calendar: calendar, phrase: phrase ?? raw) }

        func takeQualifier() -> Qualifier? {
            guard let t = tokens.first else { return nil }
            let q: Qualifier?
            switch t {
            case "ABT", "ABOUT", "CIRCA", "C.", "CA", "CA.", "C", "~": q = .about
            case "CAL": q = .calculated
            case "EST": q = .estimated
            case "BEF", "BEFORE", "<": q = .before
            case "AFT", "AFTER", ">": q = .after
            case "BET", "BETWEEN": q = .between
            case "FROM": q = .from
            case "TO": q = .to
            case "INT": q = .interpreted
            default: q = nil
            }
            if q != nil { tokens.removeFirst() }
            return q
        }

        func parseSimple(_ toks: [String]) -> (y: Int?, m: Int?, d: Int?)? {
            var toks = toks
            var bc = false
            if let last = toks.last, ["B.C.", "BC", "BCE", "B.C.E."].contains(last) { bc = true; toks.removeLast() }
            if let last = toks.last, ["AD", "A.D.", "CE"].contains(last) { toks.removeLast() }
            guard !toks.isEmpty, toks.count <= 3 else { return nil }
            // Year (allow dual dating "1700/01").
            let ytok = toks.removeLast()
            let ybase = ytok.split(separator: "/").first.map(String.init) ?? ytok
            guard var y = Int(ybase) else { return nil }
            if bc { y = -y }
            var m: Int?, d: Int?
            if let mt = toks.popLast() {
                if let i = months.firstIndex(of: mt) { m = i + 1 }
                else if let i = monthNames.firstIndex(of: mt) { m = i + 1 }
                else { return nil }
            }
            if let dt = toks.popLast() {
                guard let dv = Int(dt), (1...31).contains(dv) else { return nil }
                d = dv
            }
            return (y, m, d)
        }

        let q = takeQualifier() ?? .exact
        switch q {
        case .between, .from:
            let sepWord = q == .between ? "AND" : "TO"
            if let sep = tokens.firstIndex(of: sepWord) {
                let a = parseSimple(Array(tokens[..<sep])), b = parseSimple(Array(tokens[(sep + 1)...]))
                if let a, let b {
                    return GenealogyDate(original: raw, qualifier: q == .between ? .between : .fromTo, year: a.y, month: a.m, day: a.d,
                                         year2: b.y, month2: b.m, day2: b.d, calendar: calendar, phrase: phrase)
                }
            } else if q == .from, let a = parseSimple(tokens) {
                return GenealogyDate(original: raw, qualifier: .from, year: a.y, month: a.m, day: a.d, calendar: calendar, phrase: phrase)
            }
        default:
            if let a = parseSimple(tokens) {
                return GenealogyDate(original: raw, qualifier: q, year: a.y, month: a.m, day: a.d, calendar: calendar, phrase: phrase)
            }
        }
        return GenealogyDate(original: raw, qualifier: .phrase, calendar: calendar, phrase: phrase ?? raw)
    }

    /// Best single-year estimate (midpoint of ranges).
    public var bestYear: Int? {
        switch qualifier {
        case .between, .fromTo:
            if let y = year, let y2 = year2 { return (y + y2) / 2 }
            return year ?? year2
        default: return year
        }
    }

    /// Conservative bounds used by consistency checks so approximate dates are not over-flagged.
    public var earliestYear: Int? {
        guard let y = year else { return nil }
        switch qualifier {
        case .before, .to: return nil
        case .about, .estimated, .calculated, .interpreted: return y - 5
        default: return y
        }
    }

    public var latestYear: Int? {
        switch qualifier {
        case .after, .from: return nil
        case .between, .fromTo: return year2 ?? year
        case .about, .estimated, .calculated, .interpreted: return year.map { $0 + 5 }
        default: return year
        }
    }

    /// Sort key: YYYYMMDD with BCE years negative.
    public var sortKey: Int? {
        guard let y = bestYear else { return nil }
        let base = y * 10000 + (month ?? 0) * 100 + (day ?? 0)
        return base
    }

    public var isExactDay: Bool { qualifier == .exact && year != nil && month != nil && day != nil }

    private func simple(_ y: Int?, _ m: Int?, _ d: Int?, gedcom7: Bool) -> String {
        guard let y else { return "" }
        var parts: [String] = []
        if let d { parts.append(String(d)) }
        if let m, (1...12).contains(m) { parts.append(Self.months[m - 1]) }
        if y < 0 { parts.append("\(-y)"); parts.append(gedcom7 ? "BCE" : "B.C.") } else { parts.append(String(y)) }
        return parts.joined(separator: " ")
    }

    /// GEDCOM value in the requested dialect.
    public func gedcomValue(version7: Bool) -> String {
        let cal: String
        if calendar == "GREGORIAN" { cal = "" }
        else { cal = version7 ? "\(calendar) " : "@#D\(calendar.replacingOccurrences(of: "_", with: " "))@ " }
        let a = simple(year, month, day, gedcom7: version7)
        let b = simple(year2, month2, day2, gedcom7: version7)
        let v: String
        switch qualifier {
        case .exact: v = cal + a
        case .about: v = "ABT " + cal + a
        case .calculated: v = "CAL " + cal + a
        case .estimated: v = "EST " + cal + a
        case .before: v = "BEF " + cal + a
        case .after: v = "AFT " + cal + a
        case .between: v = "BET " + cal + a + " AND " + cal + b
        case .from: v = "FROM " + cal + a
        case .to: v = "TO " + cal + a
        case .fromTo: v = "FROM " + cal + a + " TO " + cal + b
        case .interpreted: v = version7 ? (cal + a) : "INT " + cal + a + " (\(phrase ?? original))"
        case .phrase: return version7 ? "" : "(\(phrase ?? original))"
        }
        return v
    }

    /// Human-readable form for the interface.
    public var display: String {
        if qualifier == .phrase { return phrase ?? original }
        func fmt(_ y: Int?, _ m: Int?, _ d: Int?) -> String {
            guard let y else { return "?" }
            var s = y < 0 ? "\(-y) BCE" : String(y)
            if let m, (1...12).contains(m) {
                let name = Self.monthNames[m - 1].capitalized
                s = d.map { "\($0) \(name) \(s)" } ?? "\(name) \(s)"
            }
            return s
        }
        let a = fmt(year, month, day)
        switch qualifier {
        case .exact: return a
        case .about: return "about \(a)"
        case .calculated: return "calculated \(a)"
        case .estimated: return "estimated \(a)"
        case .before: return "before \(a)"
        case .after: return "after \(a)"
        case .between: return "between \(a) and \(fmt(year2, month2, day2))"
        case .from: return "from \(a)"
        case .to: return "to \(a)"
        case .fromTo: return "\(a) – \(fmt(year2, month2, day2))"
        case .interpreted: return "\(a) (interpreted)"
        case .phrase: return phrase ?? original
        }
    }
}
