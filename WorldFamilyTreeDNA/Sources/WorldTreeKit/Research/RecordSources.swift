import Foundation

/// One search hit from an outside source. Hits are leads: they become evidence only when the user (or a rule
/// with a primary record) attaches them as a citation.
public struct ResearchRecord: Sendable, Equatable, Identifiable {
    public var id: String { "\(provider)|\(recordId)" }
    public var provider: ResearchProvider
    public var title: String
    public var url: String
    public var recordId: String
    public var snippet: String?
    public var date: String?
}

public enum ResearchProvider: String, CaseIterable, Sendable, Codable {
    case wikidata, wikipedia, libraryOfCongress, chroniclingAmerica, internetArchive, wikiTree, nationalArchives, familySearch

    public var name: String {
        switch self {
        case .wikidata: return "Wikidata"
        case .wikipedia: return "Wikipedia"
        case .libraryOfCongress: return "Library of Congress"
        case .chroniclingAmerica: return "Chronicling America (LOC newspapers)"
        case .internetArchive: return "Internet Archive"
        case .wikiTree: return "WikiTree"
        case .nationalArchives: return "U.S. National Archives catalog"
        case .familySearch: return "FamilySearch"
        }
    }
    /// What the source requires and how its data may be used.
    public var terms: String {
        switch self {
        case .wikidata: return "Free, no account. Data is CC0. Crowd-sourced: treated as partial evidence."
        case .wikipedia: return "Free, no account. Text CC BY-SA; used for biographies, not as proof of parentage."
        case .libraryOfCongress: return "Free public JSON API, no account. Rights vary per item."
        case .chroniclingAmerica: return "Free, no account. Historic U.S. newspapers 1756–1963 via loc.gov."
        case .internetArchive: return "Free, no account. Public-domain genealogy books and records; rights vary per item."
        case .wikiTree: return "Free public API for public profiles. User-contributed tree: leads only."
        case .nationalArchives: return "Requires your own free API key from NARA (Settings → Research sources). Experimental."
        case .familySearch: return "Requires FamilySearch developer approval and user sign-in (OAuth). Not available in this version."
        }
    }
    public var reliability: SourceReliability {
        switch self {
        case .wikidata: return .crowdSourced
        case .wikiTree, .familySearch: return .userTree
        case .wikipedia: return .secondary
        case .libraryOfCongress, .chroniclingAmerica, .internetArchive, .nationalArchives: return .unknown
        }
    }
    public var isAvailable: Bool { self != .familySearch }
    public var host: String {
        switch self {
        case .wikidata: return "www.wikidata.org"
        case .wikipedia: return "en.wikipedia.org"
        case .libraryOfCongress, .chroniclingAmerica: return "www.loc.gov"
        case .internetArchive: return "archive.org"
        case .wikiTree: return "api.wikitree.com"
        case .nationalArchives: return "catalog.archives.gov"
        case .familySearch: return "api.familysearch.org"
        }
    }
}

/// Search clients for the supported public sources.
public struct RecordSources {
    let http: ResearchHTTP
    /// Optional key for the NARA catalog API, read from the Keychain by the app.
    public var naraAPIKey: String?
    public init(http: ResearchHTTP, naraAPIKey: String? = nil) { self.http = http; self.naraAPIKey = naraAPIKey }

    public func search(_ provider: ResearchProvider, query: String, limit: Int = 20) async throws -> [ResearchRecord] {
        switch provider {
        case .wikidata:
            return try await WikidataClient(http: http).search(query, limit: limit).map {
                ResearchRecord(provider: .wikidata, title: $0.label, url: "https://www.wikidata.org/wiki/\($0.qid)", recordId: $0.qid, snippet: $0.description, date: nil)
            }
        case .wikipedia: return try await wikipedia(query, limit: limit)
        case .libraryOfCongress: return try await loc(query, collection: nil, limit: limit)
        case .chroniclingAmerica: return try await loc(query, collection: "chronicling-america", limit: limit)
        case .internetArchive: return try await internetArchive(query, limit: limit)
        case .wikiTree: return try await wikiTreeSearch(query, limit: limit)
        case .nationalArchives: return try await nara(query, limit: limit)
        case .familySearch: throw ResearchError.requiresCredentials("FamilySearch")
        }
    }

    func wikipedia(_ q: String, limit: Int) async throws -> [ResearchRecord] {
        var c = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        c.queryItems = [.init(name: "action", value: "query"), .init(name: "list", value: "search"), .init(name: "srsearch", value: q),
                        .init(name: "srlimit", value: String(limit)), .init(name: "format", value: "json")]
        let obj = try await http.json(c.url!, purpose: "Wikipedia search")
        guard let hits = ((obj as? [String: Any])?["query"] as? [String: Any])?["search"] as? [[String: Any]] else { throw ResearchError.badResponse("Wikipedia") }
        return hits.compactMap { h in
            guard let title = h["title"] as? String else { return nil }
            let snippet = (h["snippet"] as? String)?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let path = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            return ResearchRecord(provider: .wikipedia, title: title, url: "https://en.wikipedia.org/wiki/\(path)",
                                  recordId: String(h["pageid"] as? Int ?? 0), snippet: snippet, date: nil)
        }
    }

    /// Plain-text summary of a Wikipedia article (REST API).
    public func wikipediaSummary(title: String) async throws -> (extract: String, url: String, thumbnail: String?) {
        let path = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
        let obj = try await http.json(URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(path)")!, purpose: "Wikipedia summary")
        guard let d = obj as? [String: Any], let ex = d["extract"] as? String else { throw ResearchError.badResponse("Wikipedia") }
        let url = (((d["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String) ?? "https://en.wikipedia.org/wiki/\(path)"
        return (ex, url, (d["thumbnail"] as? [String: Any])?["source"] as? String)
    }

    func loc(_ q: String, collection: String?, limit: Int) async throws -> [ResearchRecord] {
        let base = collection.map { "https://www.loc.gov/collections/\($0)/" } ?? "https://www.loc.gov/search/"
        var c = URLComponents(string: base)!
        c.queryItems = [.init(name: "q", value: q), .init(name: "fo", value: "json"), .init(name: "c", value: String(limit))]
        let obj = try await http.json(c.url!, purpose: collection == nil ? "Library of Congress search" : "Chronicling America search")
        guard let results = (obj as? [String: Any])?["results"] as? [[String: Any]] else { throw ResearchError.badResponse("loc.gov") }
        return results.compactMap { r in
            guard let title = r["title"] as? String, let url = (r["url"] as? String) ?? (r["id"] as? String) else { return nil }
            let desc = (r["description"] as? [String])?.first ?? (r["description"] as? String)
            return ResearchRecord(provider: collection == nil ? .libraryOfCongress : .chroniclingAmerica, title: title, url: url,
                                  recordId: (r["id"] as? String) ?? url, snippet: desc, date: r["date"] as? String)
        }
    }

    func internetArchive(_ q: String, limit: Int) async throws -> [ResearchRecord] {
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [.init(name: "q", value: q), .init(name: "fl[]", value: "identifier"), .init(name: "fl[]", value: "title"),
                        .init(name: "fl[]", value: "year"), .init(name: "fl[]", value: "creator"), .init(name: "fl[]", value: "description"),
                        .init(name: "rows", value: String(limit)), .init(name: "page", value: "1"), .init(name: "output", value: "json")]
        let obj = try await http.json(c.url!, purpose: "Internet Archive search")
        guard let docs = ((obj as? [String: Any])?["response"] as? [String: Any])?["docs"] as? [[String: Any]] else { throw ResearchError.badResponse("Internet Archive") }
        return docs.compactMap { d in
            guard let id = d["identifier"] as? String else { return nil }
            let title = (d["title"] as? String) ?? id
            let desc = (d["description"] as? String) ?? (d["description"] as? [String])?.first
            let year = (d["year"] as? String) ?? (d["year"] as? Int).map(String.init)
            return ResearchRecord(provider: .internetArchive, title: title, url: "https://archive.org/details/\(id)", recordId: id,
                                  snippet: desc.map { String($0.prefix(300)) }, date: year)
        }
    }

    static let wikiTreeAppId = "WorldFamilyTreeDNA"

    func wikiTreeSearch(_ q: String, limit: Int) async throws -> [ResearchRecord] {
        let parts = q.split(separator: " ").map(String.init)
        let year = parts.last.flatMap { Int($0) }
        let names = year == nil ? parts : Array(parts.dropLast())
        var c = URLComponents(string: "https://api.wikitree.com/api.php")!
        var items: [URLQueryItem] = [.init(name: "action", value: "searchPerson"), .init(name: "appId", value: Self.wikiTreeAppId),
                                     .init(name: "LastName", value: names.last ?? q), .init(name: "limit", value: String(limit)),
                                     .init(name: "fields", value: "Id,Name,FirstName,LastNameAtBirth,BirthDate,DeathDate,BirthLocation")]
        if names.count > 1 { items.append(.init(name: "FirstName", value: names.first)) }
        if let year { items.append(.init(name: "BirthDate", value: "\(year)")); items.append(.init(name: "dateInclude", value: "both")) }
        c.queryItems = items
        let obj = try await http.json(c.url!, purpose: "WikiTree public profile search")
        let arr = (obj as? [[String: Any]]) ?? ((obj as? [String: Any]).map { [$0] } ?? [])
        var out: [ResearchRecord] = []
        for block in arr {
            for m in (block["matches"] as? [[String: Any]]) ?? [] {
                guard let key = m["Name"] as? String else { continue }
                let name = [m["FirstName"] as? String, m["LastNameAtBirth"] as? String].compactMap { $0 }.joined(separator: " ")
                let life = [m["BirthDate"] as? String, m["DeathDate"] as? String].compactMap { $0 }.joined(separator: " – ")
                out.append(ResearchRecord(provider: .wikiTree, title: name.isEmpty ? key : name, url: "https://www.wikitree.com/wiki/\(key)", recordId: key,
                                          snippet: [life, m["BirthLocation"] as? String].compactMap { $0?.nilIfEmpty }.joined(separator: " · "), date: m["BirthDate"] as? String))
            }
        }
        return out
    }

    /// Public WikiTree profile with parents (leads only: WikiTree is a user-contributed tree).
    public func wikiTreeProfile(_ key: String) async throws -> [String: Any] {
        var c = URLComponents(string: "https://api.wikitree.com/api.php")!
        c.queryItems = [.init(name: "action", value: "getProfile"), .init(name: "key", value: key), .init(name: "appId", value: Self.wikiTreeAppId),
                        .init(name: "fields", value: "Id,Name,FirstName,LastNameAtBirth,BirthDate,DeathDate,BirthLocation,DeathLocation,Gender,Father,Mother,Privacy")]
        let obj = try await http.json(c.url!, purpose: "WikiTree public profile")
        guard let first = (obj as? [[String: Any]])?.first, let p = first["profile"] as? [String: Any] else { throw ResearchError.badResponse("WikiTree") }
        return p
    }

    func nara(_ q: String, limit: Int) async throws -> [ResearchRecord] {
        guard let key = naraAPIKey, !key.isEmpty else { throw ResearchError.requiresCredentials("The National Archives catalog") }
        var c = URLComponents(string: "https://catalog.archives.gov/api/v2/records/search")!
        c.queryItems = [.init(name: "q", value: q), .init(name: "limit", value: String(limit))]
        let obj = try await http.json(c.url!, purpose: "NARA catalog search", headers: ["x-api-key": key])
        let hits = (((obj as? [String: Any])?["body"] as? [String: Any])?["hits"] as? [String: Any])?["hits"] as? [[String: Any]] ?? []
        return hits.compactMap { h in
            let rec = (h["_source"] as? [String: Any])?["record"] as? [String: Any]
            guard let title = rec?["title"] as? String else { return nil }
            let naId = (rec?["naId"] as? Int).map(String.init) ?? (rec?["naId"] as? String) ?? (h["_id"] as? String) ?? title
            return ResearchRecord(provider: .nationalArchives, title: title, url: "https://catalog.archives.gov/id/\(naId)", recordId: naId,
                                  snippet: rec?["scopeAndContentNote"] as? String, date: nil)
        }
    }
}

extension WorldStore {
    /// Saves a search hit (research history). Returns its id.
    @discardableResult
    public func saveResearchResult(_ r: ResearchRecord, query: String, missionId: String?, personId: String?) throws -> String {
        if let existing = try db.query("SELECT id FROM research_results WHERE provider = ? AND record_id = ? AND IFNULL(subject_person_id,'') = ?",
                                       r.provider.rawValue, r.recordId, personId ?? "").first?.string("id") { return existing }
        let id = WTID.make()
        try db.run("""
            INSERT INTO research_results (id, mission_id, provider, query, title, url, record_id, snippet, date, retrieved_at, subject_person_id)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """, id, missionId, r.provider.rawValue, query, r.title, r.url, r.recordId, r.snippet, r.date, nowString, personId)
        return id
    }

    /// Turns a saved search hit into a source and cites it for a person or relationship (user action).
    @discardableResult
    public func citeResearchResult(_ resultId: String, subjectType: SubjectType, subjectId: String, reliability: SourceReliability? = nil, note: String? = nil) throws -> Citation {
        guard let r = try db.query("SELECT * FROM research_results WHERE id = ?", resultId).first else { throw StoreError.notFound("research result") }
        let provider = ResearchProvider(rawValue: r.text("provider")) ?? .wikidata
        let src = try addSource(Source(title: r.text("title"), publisher: provider.name, url: r.string("url"), recordId: r.string("record_id"),
                                       publicationDate: r.string("date"), reliability: reliability ?? provider.reliability,
                                       license: provider == .wikidata ? "CC0" : nil, origin: provider.rawValue,
                                       retrievedAt: ISO8601.date(r.text("retrieved_at")), createdAt: clock.now()))
        try db.run("UPDATE research_results SET saved_source_id = ? WHERE id = ?", src.id, resultId)
        return try cite(Citation(sourceId: src.id, subjectType: subjectType, subjectId: subjectId, excerpt: r.string("snippet"), note: note, createdAt: clock.now()))
    }

    public func researchResults(personId: String? = nil, limit: Int = 200, offset: Int = 0) throws -> [(id: String, record: ResearchRecord, query: String, retrievedAt: String, saved: Bool)] {
        let rows = personId == nil
            ? try db.query("SELECT * FROM research_results ORDER BY retrieved_at DESC LIMIT ? OFFSET ?", limit, offset)
            : try db.query("SELECT * FROM research_results WHERE subject_person_id = ? ORDER BY retrieved_at DESC LIMIT ? OFFSET ?", personId!, limit, offset)
        return rows.map {
            ($0.text("id"), ResearchRecord(provider: ResearchProvider(rawValue: $0.text("provider")) ?? .wikidata, title: $0.text("title"), url: $0.text("url"),
                                           recordId: $0.text("record_id"), snippet: $0.string("snippet"), date: $0.string("date")),
             $0.text("query"), $0.text("retrieved_at"), $0.string("saved_source_id") != nil)
        }
    }
}
