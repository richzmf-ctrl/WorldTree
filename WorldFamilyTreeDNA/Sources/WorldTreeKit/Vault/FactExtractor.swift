import Foundation

/// A fact found in a document's recognised text. Always a candidate for user review, never applied automatically.
public struct ExtractedFact: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case name, date, place, relationship }
    public var id: String { "\(kind.rawValue):\(value)" }
    public var kind: Kind
    public var value: String
    public var context: String
    public init(kind: Kind, value: String, context: String) { self.kind = kind; self.value = value; self.context = context }
}

/// Rule-based extraction of names, dates, places and stated relationships from document text (OCR output).
/// The app adds Apple Natural Language name/place tagging on top of these rules.
public enum FactExtractor {
    static let months = "January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec"

    static func all(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    static func context(_ text: String, _ needle: String) -> String {
        guard let r = text.range(of: needle) else { return needle }
        let lo = text.index(r.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let hi = text.index(r.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
        return text[lo..<hi].replacingOccurrences(of: "\n", with: " ").trimmed
    }

    public static func extract(_ text: String) -> [ExtractedFact] {
        var out: [ExtractedFact] = []
        var seen = Set<String>()
        func add(_ k: ExtractedFact.Kind, _ v: String) {
            let v = v.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:"))
            guard !v.isEmpty, seen.insert("\(k.rawValue):\(v.lowercased())").inserted else { return }
            out.append(ExtractedFact(kind: k, value: v, context: context(text, v)))
        }
        let name = #"([A-Z][a-z]+(?:\s+[A-Z]\.?)?(?:\s+[A-Z][a-z]+){1,3})"#
        // Dates: "12 March 1850", "March 12, 1850", "12/03/1850", "1850-03-12".
        for m in all(#"\b(\d{1,2}\s+(?:"# + months + #")\.?,?\s+\d{3,4})\b"#, in: text, options: [.caseInsensitive]) { add(.date, m[1]) }
        for m in all(#"\b((?:"# + months + #")\.?\s+\d{1,2},?\s+\d{3,4})\b"#, in: text, options: [.caseInsensitive]) { add(.date, m[1]) }
        for m in all(#"\b(\d{4}-\d{2}-\d{2})\b"#, in: text) { add(.date, m[1]) }
        // Labelled fields common on certificates.
        for m in all(#"(?im)^\s*(?:name|full name|name of (?:child|deceased|bride|groom))\s*[:\-]\s*(.+)$"#, in: text) { add(.name, m[1]) }
        for m in all(#"(?im)^\s*(?:father|father's name|name of father)\s*[:\-]\s*(.+)$"#, in: text) { add(.relationship, "Father: " + m[1].trimmed); add(.name, m[1]) }
        for m in all(#"(?im)^\s*(?:mother|mother's name|name of mother|mother's maiden name)\s*[:\-]\s*(.+)$"#, in: text) { add(.relationship, "Mother: " + m[1].trimmed); add(.name, m[1]) }
        for m in all(#"(?im)^\s*(?:place of (?:birth|death|marriage)|birthplace|born at|residence)\s*[:\-]\s*(.+)$"#, in: text) { add(.place, m[1]) }
        for m in all(#"(?im)^\s*(?:date of (?:birth|death|marriage)|born|died)\s*[:\-]\s*(.+)$"#, in: text) { add(.date, m[1]) }
        // Narrative phrases.
        for m in all(#"\b(?:son|daughter|child)\s+of\s+"# + name + #"(?:\s+and\s+"# + name + ")?", in: text) {
            add(.relationship, "Child of \(m[1])" + (m[2].isEmpty ? "" : " and \(m[2])"))
            add(.name, m[1]); if !m[2].isEmpty { add(.name, m[2]) }
        }
        for m in all(#"\b(?:married|wife of|husband of|widow of)\s+"# + name, in: text) { add(.relationship, "Partner: \(m[1])"); add(.name, m[1]) }
        for m in all(#"\b(?:born|died|baptized|buried|resided|living)\s+(?:in|at)\s+([A-Z][A-Za-z\.\- ]+(?:,\s*[A-Z][A-Za-z\.\- ]+){0,3})"#, in: text) { add(.place, m[1]) }
        return out
    }
}
