import Foundation

/// A person as described by Wikidata (CC0 data).
public struct WikidataPerson: Sendable, Equatable {
    public var qid: String
    public var label: String
    public var description: String?
    public var sex: Sex
    public var birth: GenealogyDate?
    public var death: GenealogyDate?
    public var birthPlaceQid: String?
    public var deathPlaceQid: String?
    public var fatherQids: [String]
    public var motherQids: [String]
    public var spouseQids: [String]
    public var childQids: [String]
    public var occupationQids: [String]
    public var citizenshipQids: [String]
    public var familyQids: [String]
    public var instanceOf: [String]
    public var imageFile: String?
    public var sitelinks: Int
    public var enwikiTitle: String?
    public var isHuman: Bool { instanceOf.contains("Q5") }
    public var url: String { "https://www.wikidata.org/wiki/\(qid)" }
}

/// Wikidata API client (wbsearchentities, wbgetentities and the SPARQL query service).
public struct WikidataClient {
    let http: ResearchHTTP
    public init(http: ResearchHTTP) { self.http = http }

    static let api = "https://www.wikidata.org/w/api.php"
    static let sparqlEndpoint = "https://query.wikidata.org/sparql"

    public struct SearchHit: Sendable, Equatable { public var qid: String; public var label: String; public var description: String? }

    public func search(_ text: String, limit: Int = 10) async throws -> [SearchHit] {
        var c = URLComponents(string: Self.api)!
        c.queryItems = [.init(name: "action", value: "wbsearchentities"), .init(name: "search", value: text), .init(name: "language", value: "en"),
                        .init(name: "uselang", value: "en"), .init(name: "type", value: "item"), .init(name: "limit", value: String(limit)),
                        .init(name: "format", value: "json")]
        let obj = try await http.json(c.url!, purpose: "Wikidata search")
        guard let d = obj as? [String: Any], let hits = d["search"] as? [[String: Any]] else { throw ResearchError.badResponse("Wikidata") }
        return hits.compactMap { h in
            guard let id = h["id"] as? String else { return nil }
            return SearchHit(qid: id, label: (h["label"] as? String) ?? id, description: h["description"] as? String)
        }
    }

    /// Resolves a label to an item, preferring a result whose description contains `hint`.
    public func resolve(_ label: String, hint: String?) async throws -> SearchHit? {
        let hits = try await search(label, limit: 10)
        if let hint, let h = hits.first(where: { ($0.description ?? "").lowercased().contains(hint.lowercased()) }) { return h }
        return hits.first
    }

    /// Fetches up to 50 entities per request.
    public func entities(_ qids: [String]) async throws -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for chunk in stride(from: 0, to: qids.count, by: 50) {
            let ids = qids[chunk..<min(qids.count, chunk + 50)].joined(separator: "|")
            var c = URLComponents(string: Self.api)!
            c.queryItems = [.init(name: "action", value: "wbgetentities"), .init(name: "ids", value: ids),
                            .init(name: "props", value: "labels|descriptions|claims|sitelinks"), .init(name: "languages", value: "en"),
                            .init(name: "format", value: "json")]
            let obj = try await http.json(c.url!, purpose: "Wikidata entities")
            guard let d = obj as? [String: Any], let ents = d["entities"] as? [String: [String: Any]] else { throw ResearchError.badResponse("Wikidata") }
            for (k, v) in ents where v["missing"] == nil { out[k] = v }
        }
        return out
    }

    public func people(_ qids: [String]) async throws -> [WikidataPerson] {
        try await entities(qids).values.map(Self.parsePerson).sorted { $0.qid < $1.qid }
    }

    /// English labels for arbitrary items (places, occupations).
    public func labels(_ qids: [String]) async throws -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in try await entities(Array(Set(qids))) {
            out[k] = ((v["labels"] as? [String: Any])?["en"] as? [String: Any])?["value"] as? String ?? k
        }
        return out
    }

    /// Runs a SPARQL query and returns the bindings as plain strings (entity URIs reduced to Q-ids).
    public func sparql(_ query: String) async throws -> [[String: String]] {
        var c = URLComponents(string: Self.sparqlEndpoint)!
        c.queryItems = [.init(name: "query", value: query), .init(name: "format", value: "json")]
        let obj = try await http.json(c.url!, purpose: "Wikidata query service", headers: ["Accept": "application/sparql-results+json"])
        guard let d = obj as? [String: Any], let res = d["results"] as? [String: Any], let b = res["bindings"] as? [[String: Any]] else {
            throw ResearchError.badResponse("Wikidata query service")
        }
        return b.map { row in
            var out: [String: String] = [:]
            for (k, v) in row {
                guard let vv = (v as? [String: Any])?["value"] as? String else { continue }
                out[k] = vv.hasPrefix("http://www.wikidata.org/entity/") ? String(vv.dropFirst("http://www.wikidata.org/entity/".count)) : vv
            }
            return out
        }
    }

    // MARK: Parsing

    static func claimIds(_ claims: [String: Any], _ p: String) -> [String] {
        ((claims[p] as? [[String: Any]]) ?? []).compactMap { c in
            if (c["rank"] as? String) == "deprecated" { return nil }
            let dv = ((c["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"]
            return (dv as? [String: Any])?["id"] as? String
        }
    }

    static func claimTime(_ claims: [String: Any], _ p: String) -> GenealogyDate? {
        let list = ((claims[p] as? [[String: Any]]) ?? []).filter { ($0["rank"] as? String) != "deprecated" }
        let best = list.first { ($0["rank"] as? String) == "preferred" } ?? list.first
        guard let v = ((best?["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? [String: Any],
              let time = v["time"] as? String else { return nil }
        return parseTime(time, precision: v["precision"] as? Int ?? 9, calendarModel: v["calendarmodel"] as? String)
    }

    /// "+1732-02-22T00:00:00Z" with precision 11 (day) / 10 (month) / 9 (year) / 8 (decade) / 7 (century).
    public static func parseTime(_ time: String, precision: Int, calendarModel: String?) -> GenealogyDate? {
        let negative = time.hasPrefix("-")
        let body = time.drop { $0 == "+" || $0 == "-" }
        let parts = body.split(separator: "T").first?.split(separator: "-") ?? []
        guard parts.count >= 3, var y = Int(parts[0]) else { return nil }
        if negative { y = -y }
        let m = Int(parts[1]).flatMap { $0 == 0 ? nil : $0 }
        let d = Int(parts[2]).flatMap { $0 == 0 ? nil : $0 }
        let cal = (calendarModel ?? "").hasSuffix("Q1985786") ? "JULIAN" : "GREGORIAN"
        switch precision {
        case 11...: return GenealogyDate(original: GenealogyDate(original: "", year: y, month: m, day: d).gedcomValue(version7: true), year: y, month: m, day: d, calendar: cal)
        case 10: return GenealogyDate(original: GenealogyDate(original: "", year: y, month: m).gedcomValue(version7: true), year: y, month: m, calendar: cal)
        case 9: return GenealogyDate(original: y < 0 ? "\(-y) BCE" : "\(y)", year: y, calendar: cal)
        case 8: return GenealogyDate(original: "ABT \(y < 0 ? "\(-y) BCE" : "\(y)")", qualifier: .about, year: y, calendar: cal)
        default: return GenealogyDate(original: "EST \(y < 0 ? "\(-y) BCE" : "\(y)")", qualifier: .estimated, year: y, calendar: cal)
        }
    }

    static func parsePerson(_ e: [String: Any]) -> WikidataPerson {
        let qid = e["id"] as? String ?? ""
        let claims = e["claims"] as? [String: Any] ?? [:]
        let label = ((e["labels"] as? [String: Any])?["en"] as? [String: Any])?["value"] as? String ?? qid
        let desc = ((e["descriptions"] as? [String: Any])?["en"] as? [String: Any])?["value"] as? String
        let sexIds = claimIds(claims, "P21")
        let sex: Sex = sexIds.contains("Q6581097") || sexIds.contains("Q2449503") ? .male
            : sexIds.contains("Q6581072") || sexIds.contains("Q1052281") ? .female : sexIds.isEmpty ? .unknown : .other
        let image = ((((claims["P18"] as? [[String: Any]])?.first)?["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] as? String
        let sitelinks = e["sitelinks"] as? [String: Any] ?? [:]
        return WikidataPerson(qid: qid, label: label, description: desc, sex: sex,
                              birth: claimTime(claims, "P569"), death: claimTime(claims, "P570"),
                              birthPlaceQid: claimIds(claims, "P19").first, deathPlaceQid: claimIds(claims, "P20").first,
                              fatherQids: claimIds(claims, "P22"), motherQids: claimIds(claims, "P25"), spouseQids: claimIds(claims, "P26"),
                              childQids: claimIds(claims, "P40"), occupationQids: claimIds(claims, "P106"), citizenshipQids: claimIds(claims, "P27"),
                              familyQids: claimIds(claims, "P53"), instanceOf: claimIds(claims, "P31"), imageFile: image, sitelinks: sitelinks.count,
                              enwikiTitle: (sitelinks["enwiki"] as? [String: Any])?["title"] as? String)
    }
}
