import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimal transport so research code can be tested with recorded responses.
public protocol HTTPTransport: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> (data: Data, status: Int, headers: [String: String])
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    public init(timeout: TimeInterval = 30) {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = timeout
        session = URLSession(configuration: c)
    }
    public func get(_ url: URL, headers: [String: String]) async throws -> (data: Data, status: Int, headers: [String: String]) {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp): (Data, URLResponse?) = try await withCheckedThrowingContinuation { cont in
            session.dataTask(with: req) { d, r, e in
                if let e { cont.resume(throwing: e) } else { cont.resume(returning: (d ?? Data(), r)) }
            }.resume()
        }
        let http = resp as? HTTPURLResponse
        var h: [String: String] = [:]
        for (k, v) in http?.allHeaderFields ?? [:] { h[String(describing: k).lowercased()] = String(describing: v) }
        return (data, http?.statusCode ?? 0, h)
    }
}

public enum ResearchError: Error, CustomStringConvertible, Equatable {
    case onlineResearchDisabled
    case blockedLivingPerson(String)
    case http(Int, String)
    case unavailable(String)
    case badResponse(String)
    case requiresCredentials(String)
    public var description: String {
        switch self {
        case .onlineResearchDisabled: return "Online research is off. Turn it on in Settings → Privacy to let J.A.R.V.I.S. contact research sources."
        case .blockedLivingPerson(let n): return "\(n) may be living. Living people in your tree are never sent to outside research services."
        case .http(let c, let h): return "\(h) answered with HTTP \(c)."
        case .unavailable(let s): return "\(s) could not be reached."
        case .badResponse(let s): return "Unexpected response from \(s)."
        case .requiresCredentials(let s): return "\(s) needs your own API key (Settings → Research sources)."
        }
    }
}

/// The single gateway for all outbound research traffic. It enforces the user's consent, rate limits each host,
/// retries transient failures with backoff (honouring Retry-After), caches responses for offline use and keeps an
/// outbound log of every request (host, purpose, query) that the user can inspect in Settings.
public final class ResearchHTTP: @unchecked Sendable {
    public static let userAgent = "WorldFamilyTreeDNA/0.1.0 (iOS genealogy research app; ZMF Technologies)"
    let store: WorldStore
    let transport: HTTPTransport
    let limiter: RateLimiter
    public var maxRetries = 3
    public var cacheTTL: TimeInterval = 7 * 24 * 3600
    private let statsLock = NSLock()
    public private(set) var bytesReceived = 0
    public private(set) var requests = 0

    public init(store: WorldStore, transport: HTTPTransport = URLSessionTransport(), minimumInterval: TimeInterval = 1.0) {
        self.store = store; self.transport = transport; self.limiter = RateLimiter(minimumInterval: minimumInterval)
    }

    public var onlineAllowed: Bool { store.boolSetting("research.online", default: false) }

    public func json(_ url: URL, purpose: String, headers: [String: String] = [:], useCache: Bool = true) async throws -> Any {
        let data = try await get(url, purpose: purpose, headers: headers, useCache: useCache)
        guard let obj = JSON.object(data) else { throw ResearchError.badResponse(url.host ?? "source") }
        return obj
    }

    public func get(_ url: URL, purpose: String, headers: [String: String] = [:], useCache: Bool = true) async throws -> Data {
        let key = url.absoluteString
        if useCache, let row = try store.db.query("SELECT body, fetched_at FROM http_cache WHERE url = ?", key).first,
           let at = ISO8601.date(row.text("fetched_at")), store.clock.now().timeIntervalSince(at) < cacheTTL, let body = row["body"].data {
            return body
        }
        guard onlineAllowed else {
            // Offline: serve a stale cached copy if we have one.
            if let body = try store.db.query("SELECT body FROM http_cache WHERE url = ?", key).first?["body"].data { return body }
            throw ResearchError.onlineResearchDisabled
        }
        let host = url.host ?? "unknown"
        var attempt = 0
        var h = headers
        h["User-Agent"] = Self.userAgent
        if h["Accept"] == nil { h["Accept"] = "application/json" }
        while true {
            await limiter.wait(for: host)
            do {
                let (data, status, rh) = try await transport.get(url, headers: h)
                count(bytes: data.count)
                try log(host: host, purpose: purpose, detail: url.query ?? url.path, bytes: data.count, status: status)
                if status == 200 {
                    try store.db.run("INSERT OR REPLACE INTO http_cache (url, status, body, fetched_at) VALUES (?,?,?,?)", key, status, data, store.nowString)
                    return data
                }
                if (status == 429 || status >= 500) && attempt < maxRetries {
                    attempt += 1
                    let retryAfter = rh["retry-after"].flatMap(Double.init) ?? pow(2, Double(attempt))
                    try await Task.sleep(nanoseconds: UInt64(min(retryAfter, 60) * 1_000_000_000))
                    continue
                }
                throw ResearchError.http(status, host)
            } catch let e as ResearchError {
                throw e
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if attempt < maxRetries {
                    attempt += 1
                    try log(host: host, purpose: purpose, detail: "network error: \(error.localizedDescription)", bytes: 0, status: nil)
                    try await Task.sleep(nanoseconds: UInt64(pow(2, Double(attempt)) * 1_000_000_000))
                    continue
                }
                throw ResearchError.unavailable(host)
            }
        }
    }

    private func count(bytes: Int) { statsLock.lock(); bytesReceived += bytes; requests += 1; statsLock.unlock() }

    func log(host: String, purpose: String, detail: String, bytes: Int, status: Int?) throws {
        try store.db.run("INSERT INTO outbound_log (id, at, host, purpose, detail, bytes, status) VALUES (?,?,?,?,?,?,?)",
                         WTID.make(), store.nowString, host, purpose, String(detail.prefix(500)), bytes, status)
    }

    public func outboundLog(limit: Int = 200) throws -> [(at: String, host: String, purpose: String, detail: String, status: Int?)] {
        try store.db.query("SELECT * FROM outbound_log ORDER BY at DESC LIMIT ?", limit).map {
            ($0.text("at"), $0.text("host"), $0.text("purpose"), $0.text("detail"), $0.int("status"))
        }
    }
}

/// Privacy rules applied before any person is used in an outbound query.
public enum Privacy {
    /// Living people (explicitly, or presumed: no death record and born within the last 100 years or undated).
    public static func isPresumedLiving(_ p: Person, now: Date = Date()) -> Bool {
        if p.living { return true }
        if p.deathDate != nil { return false }
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        guard let b = p.birthDate?.bestYear else { return false }
        return year - b < 100
    }

    /// Throws if the person must not be sent to outside services.
    public static func assertResearchable(_ p: Person, store: WorldStore) throws {
        let famous = try store.db.count("SELECT COUNT(*) FROM famous_people WHERE person_id = ?", p.id) > 0
        if !famous && isPresumedLiving(p, now: store.clock.now()) { throw ResearchError.blockedLivingPerson(p.displayName) }
    }

    /// The minimal query used for a record search: name and approximate years only (no places, notes or relatives).
    public static func redactedQuery(for p: Person) -> String {
        var q = "\(p.givenName.split(separator: " ").first ?? "") \(p.surname)".trimmed
        if let b = p.birthDate?.bestYear { q += " \(b)" }
        return q
    }
}
