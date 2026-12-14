import Foundation
#if canImport(Compression)
import Compression
#endif

/// GEDZIP (GEDCOM 7 zip package: `gedcom.ged` plus media files).
/// Reading supports stored entries everywhere and deflated entries on Apple platforms (Compression framework).
/// Writing produces stored (uncompressed) entries, which every zip reader accepts.
public enum GedZip {
    public struct Entry { public var name: String; public var data: Data; public init(name: String, data: Data) { self.name = name; self.data = data } }

    public enum Failure: Error, CustomStringConvertible {
        case notZip, unsupportedCompression(Int), corrupt(String), noGedcom
        public var description: String {
            switch self {
            case .notZip: return "Not a zip / GEDZIP file."
            case .unsupportedCompression(let m): return "Unsupported zip compression method \(m) on this platform."
            case .corrupt(let s): return "Damaged zip file: \(s)"
            case .noGedcom: return "The GEDZIP package does not contain gedcom.ged."
            }
        }
    }

    static func u16(_ d: [UInt8], _ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
    static func u32(_ d: [UInt8], _ o: Int) -> Int { u16(d, o) | u16(d, o + 2) << 16 }

    public static func isZip(_ data: Data) -> Bool { data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]) }

    /// Reads all entries using the central directory.
    public static func read(_ data: Data) throws -> [Entry] {
        let b = [UInt8](data)
        guard b.count >= 22, isZip(data) else { throw Failure.notZip }
        // End of central directory record.
        var eocd = -1
        var i = b.count - 22
        while i >= max(0, b.count - 65_557) {
            if b[i] == 0x50 && b[i + 1] == 0x4B && b[i + 2] == 0x05 && b[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw Failure.corrupt("no central directory") }
        let count = u16(b, eocd + 10)
        var p = u32(b, eocd + 16)
        var out: [Entry] = []
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(b, p) == 0x0201_4B50 else { throw Failure.corrupt("bad central directory entry") }
            let method = u16(b, p + 10)
            let csize = u32(b, p + 20)
            let usize = u32(b, p + 24)
            let nlen = u16(b, p + 28), xlen = u16(b, p + 30), clen = u16(b, p + 32)
            let local = u32(b, p + 42)
            let name = String(decoding: b[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
            p += 46 + nlen + xlen + clen
            guard local + 30 <= b.count else { throw Failure.corrupt("bad local header") }
            let start = local + 30 + u16(b, local + 26) + u16(b, local + 28)
            guard start + csize <= b.count else { throw Failure.corrupt("truncated entry \(name)") }
            let raw = Data(b[start..<(start + csize)])
            if name.hasSuffix("/") { continue }
            switch method {
            case 0: out.append(Entry(name: name, data: raw))
            case 8:
                #if canImport(Compression)
                var dst = [UInt8](repeating: 0, count: max(usize, 1))
                let n = raw.withUnsafeBytes { src -> Int in
                    compression_decode_buffer(&dst, dst.count, src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
                }
                guard n == usize else { throw Failure.corrupt("could not inflate \(name)") }
                out.append(Entry(name: name, data: Data(dst.prefix(n))))
                #else
                throw Failure.unsupportedCompression(method)
                #endif
            default: throw Failure.unsupportedCompression(method)
            }
        }
        return out
    }

    /// The GEDCOM text inside a GEDZIP package.
    public static func gedcom(in data: Data) throws -> (gedcom: Data, media: [Entry]) {
        let entries = try read(data)
        guard let ged = entries.first(where: { $0.name.lowercased() == "gedcom.ged" }) ?? entries.first(where: { $0.name.lowercased().hasSuffix(".ged") }) else {
            throw Failure.noGedcom
        }
        return (ged.data, entries.filter { $0.name != ged.name })
    }

    static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in d { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    /// Writes a stored zip archive.
    public static func write(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        for e in entries {
            let name = Data(e.name.utf8)
            let crc = crc32(e.data)
            let offset = UInt32(out.count)
            out.append(contentsOf: le32(0x0403_4B50) + le16(20) + le16(0x0800) + le16(0) + le16(0) + le16(0x21))
            out.append(contentsOf: le32(crc) + le32(UInt32(e.data.count)) + le32(UInt32(e.data.count)) + le16(name.count) + le16(0))
            out.append(name); out.append(e.data)
            central.append(contentsOf: le32(0x0201_4B50) + le16(20) + le16(20) + le16(0x0800) + le16(0) + le16(0) + le16(0x21))
            central.append(contentsOf: le32(crc) + le32(UInt32(e.data.count)) + le32(UInt32(e.data.count)) + le16(name.count) + le16(0) + le16(0))
            central.append(contentsOf: le16(0) + le16(0) + le32(0) + le32(offset))
            central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.append(contentsOf: le32(0x0605_4B50) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count))
        out.append(contentsOf: le32(UInt32(central.count)) + le32(cdOffset) + le16(0))
        return out
    }
}
