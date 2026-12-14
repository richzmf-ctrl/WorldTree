import Foundation

/// One GEDCOM structure: `level [@xref@] TAG [value]` with nested substructures.
public final class GedcomNode {
    public let level: Int
    public let xref: String?
    public let tag: String
    public var value: String?
    public var children: [GedcomNode] = []
    public let line: Int

    init(level: Int, xref: String?, tag: String, value: String?, line: Int) {
        self.level = level; self.xref = xref; self.tag = tag; self.value = value; self.line = line
    }

    public func first(_ tag: String) -> GedcomNode? { children.first { $0.tag == tag } }
    public func all(_ tag: String) -> [GedcomNode] { children.filter { $0.tag == tag } }
    public func value(_ path: String) -> String? {
        var node: GedcomNode? = self
        for t in path.split(separator: ".") { node = node?.first(String(t)) }
        return node?.value
    }
    /// Pointer value without the surrounding @ signs.
    public var pointer: String? {
        guard let v = value, v.hasPrefix("@"), v.hasSuffix("@"), v.count > 2 else { return nil }
        let inner = String(v.dropFirst().dropLast())
        return inner == "VOID" ? nil : inner
    }

    /// Serialises this node and its substructures with levels relative to `base`.
    func lines(base: Int = 0) -> [String] {
        var out = ["\(level - base) \(xref.map { "@\($0)@ " } ?? "")\(tag)\(value.map { " \($0)" } ?? "")"]
        for c in children { out += c.lines(base: base) }
        return out
    }
}

public struct GedcomDocument {
    public var header: GedcomNode?
    public var records: [GedcomNode]
    /// "5.5", "5.5.1", "7.0" … as declared in HEAD.GEDC.VERS.
    public var version: String
    public var characterSet: String
    public var warnings: [String]
    public var isVersion7: Bool { version.hasPrefix("7") }
    public var sourceSystem: String? { header?.value("SOUR") }
}

public enum GedcomError: Error, CustomStringConvertible {
    case empty, notGedcom(String), unreadableEncoding
    public var description: String {
        switch self {
        case .empty: return "The file is empty."
        case .notGedcom(let s): return "This is not a GEDCOM file: \(s)"
        case .unreadableEncoding: return "The file's text encoding could not be read."
        }
    }
}

public enum GedcomParser {
    /// Decodes the bytes: UTF-8 (with or without BOM), UTF-16 with BOM, otherwise ISO-8859-1.
    /// ANSEL (used by some older 5.5 files) is decoded as Latin-1 for its ASCII range and a warning is issued.
    public static func decode(_ data: Data, warnings: inout [String]) throws -> String {
        guard !data.isEmpty else { throw GedcomError.empty }
        let bytes = [UInt8](data.prefix(4))
        if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE { return String(data: data, encoding: .utf16LittleEndian).map { $0.trimmingBOM } ?? "" }
        if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF { return String(data: data, encoding: .utf16BigEndian).map { $0.trimmingBOM } ?? "" }
        if let s = String(data: data, encoding: .utf8) { return s.trimmingBOM }
        guard let s = String(data: data, encoding: .isoLatin1) else { throw GedcomError.unreadableEncoding }
        if s.prefix(2000).uppercased().contains("CHAR ANSEL") {
            warnings.append("This file declares the ANSEL character set. Plain letters were read correctly; accented letters may need checking.")
        } else {
            warnings.append("The file is not valid UTF-8; it was read as ISO-8859-1 (Latin-1).")
        }
        return s
    }

    public static func parse(data: Data) throws -> GedcomDocument {
        var warnings: [String] = []
        let text = try decode(data, warnings: &warnings)
        return try parse(text: text, warnings: warnings)
    }

    public static func parse(text: String, warnings initial: [String] = []) throws -> GedcomDocument {
        var warnings = initial
        var roots: [GedcomNode] = []
        var stack: [GedcomNode] = []
        var lineNo = 0
        var sawHead = false
        text.enumerateLines { raw, _ in
            lineNo += 1
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
            if line.isEmpty { return }
            // level
            var rest = Substring(line)
            guard let sp = rest.firstIndex(of: " "), let level = Int(rest[..<sp]) else {
                if warnings.count < 100 { warnings.append("Line \(lineNo): not a GEDCOM line, skipped.") }
                return
            }
            rest = rest[rest.index(after: sp)...].drop(while: { $0 == " " })
            var xref: String?
            if rest.hasPrefix("@"), let end = rest.dropFirst().firstIndex(of: "@") {
                xref = String(rest[rest.index(after: rest.startIndex)..<end])
                rest = rest[rest.index(after: end)...].drop(while: { $0 == " " })
            }
            let tag: String
            var value: String?
            if let sp2 = rest.firstIndex(of: " ") {
                tag = String(rest[..<sp2]).uppercased()
                value = String(rest[rest.index(after: sp2)...])
            } else {
                tag = String(rest).uppercased()
            }
            if var v = value, v.hasPrefix("@@") { v.removeFirst(); value = v } // GEDCOM 7 escape
            let node = GedcomNode(level: level, xref: xref, tag: tag, value: value, line: lineNo)
            if tag == "HEAD" { sawHead = true }
            while let top = stack.last, top.level >= level { stack.removeLast() }
            if level == 0 || stack.isEmpty {
                if level != 0 && warnings.count < 100 { warnings.append("Line \(lineNo): substructure without a parent record, kept as a record.") }
                roots.append(node)
            } else {
                stack.last!.children.append(node)
            }
            stack.append(node)
        }
        guard sawHead || roots.contains(where: { $0.tag == "INDI" }) else {
            throw GedcomError.notGedcom("no HEAD record and no individuals were found")
        }
        for r in roots { joinContinuations(r) }
        let header = roots.first { $0.tag == "HEAD" }
        let version = header?.value("GEDC.VERS") ?? "5.5.1"
        let charset = header?.value("CHAR") ?? (version.hasPrefix("7") ? "UTF-8" : "unspecified")
        let records = roots.filter { $0.tag != "HEAD" && $0.tag != "TRLR" }
        return GedcomDocument(header: header, records: records, version: version, characterSet: charset, warnings: warnings)
    }

    /// Folds CONC (no separator) and CONT (newline) into the parent value.
    static func joinContinuations(_ n: GedcomNode) {
        if n.children.contains(where: { $0.tag == "CONC" || $0.tag == "CONT" }) {
            var v = n.value ?? ""
            var kept: [GedcomNode] = []
            for c in n.children {
                if c.tag == "CONC" { v += c.value ?? "" }
                else if c.tag == "CONT" { v += "\n" + (c.value ?? "") }
                else { kept.append(c) }
            }
            n.value = v
            n.children = kept
        }
        for c in n.children { joinContinuations(c) }
    }
}

extension String {
    var trimmingBOM: String { hasPrefix("\u{FEFF}") ? String(dropFirst()) : self }
}
