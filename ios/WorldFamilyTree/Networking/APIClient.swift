import Foundation
import CryptoKit
import Security

// MARK: - Keychain

/// Device token and pinned certificate live in the iOS Keychain (this device only, after first unlock).
enum Keychain {
    private static let service = "com.zmftechnologies.worldfamilytree"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

// MARK: - Certificate pinning

/// Accepts the headquarters' self-signed certificate ONLY if its SHA-256 fingerprint equals the pinned one
/// (the fingerprint shown on the PC's Mobile Devices page). With no pin yet, the connection is refused but the
/// presented fingerprint is recorded so the user can compare it with the PC before trusting it.
final class PinningDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _pinned: String?
    private var _lastSeen: String?

    var pinned: String? { get { lock.withLock { _pinned } } set { lock.withLock { _pinned = newValue?.uppercased().replacingOccurrences(of: ":", with: "") } } }
    var lastSeen: String? { lock.withLock { _lastSeen } }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            completionHandler(.performDefaultHandling, nil); return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let fp = SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined()
        lock.withLock { _lastSeen = fp }
        if let p = pinned, p == fp {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

// MARK: - API client

enum APIError: LocalizedError {
    case notPaired, http(Int, String), untrustedCertificate(String?), offline(String)
    var errorDescription: String? {
        switch self {
        case .notPaired: return "This iPhone is not paired with a headquarters PC."
        case let .http(code, msg): return code == 401 ? "Access revoked or expired — pair again." : "HQ error \(code): \(msg)"
        case let .untrustedCertificate(fp): return "Certificate not trusted. Presented fingerprint: \(fp ?? "none")"
        case let .offline(msg): return "Headquarters offline: \(msg)"
        }
    }
}

final class APIClient: @unchecked Sendable {
    static let shared = APIClient()

    let pinning = PinningDelegate()
    private(set) lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg, delegate: pinning, delegateQueue: nil)
    }()

    var host: String? { didSet { UserDefaults.standard.set(host, forKey: "hq.host") } }
    var port: Int { didSet { UserDefaults.standard.set(port, forKey: "hq.port") } }
    var token: String? { didSet { Keychain.set(token, for: "token") } }
    var pinnedFingerprint: String? { didSet { Keychain.set(pinnedFingerprint, for: "pin"); pinning.pinned = pinnedFingerprint } }

    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    private init() {
        host = UserDefaults.standard.string(forKey: "hq.host")
        let p = UserDefaults.standard.integer(forKey: "hq.port")
        port = p == 0 ? 5780 : p
        token = Keychain.get("token")
        pinnedFingerprint = Keychain.get("pin")
        pinning.pinned = pinnedFingerprint
    }

    var isPaired: Bool { host != nil && token != nil && pinnedFingerprint != nil }

    func baseURL(scheme: String = "https") -> URL? {
        guard let host, !host.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.port = port
        return c.url
    }

    func unpair() {
        token = nil
        pinnedFingerprint = nil
        OfflineCache.clear()
    }

    // MARK: pairing

    /// Connects without trusting anything and returns the certificate fingerprint presented by the server,
    /// so the user can compare it against the one shown on the PC.
    func probeFingerprint(host: String, port: Int) async -> String? {
        self.host = host
        self.port = port
        let probe = PinningDelegate()
        let s = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
        defer { s.invalidateAndCancel() }
        guard let url = baseURL()?.appendingPathComponent("api/health") else { return nil }
        _ = try? await s.data(from: url)
        return probe.lastSeen
    }

    func pair(code: String, fingerprint: String, deviceName: String) async throws -> PairResponse {
        pinnedFingerprint = fingerprint
        struct Body: Encodable { let code: String; let deviceName: String }
        let r: PairResponse = try await send("POST", "api/pair", body: Body(code: code, deviceName: deviceName), auth: false)
        token = r.token
        UserDefaults.standard.set(r.accessLevel, forKey: "hq.access")
        return r
    }

    // MARK: requests

    func get<T: Decodable>(_ path: String, query: [String: String?] = [:], cache: Bool = true) async throws -> (T, Bool) {
        let key = path + "?" + query.compactMap { k, v in v.map { "\(k)=\($0)" } }.sorted().joined(separator: "&")
        do {
            let data = try await raw("GET", path, query: query, body: nil, auth: true)
            if cache { OfflineCache.store(data, for: key) }
            return (try decoder.decode(T.self, from: data), false)
        } catch let e as APIError {
            if case .http = e { throw e }
            if cache, let data = OfflineCache.load(for: key), let v = try? decoder.decode(T.self, from: data) { return (v, true) }
            throw e
        }
    }

    func fetch<T: Decodable>(_ path: String, query: [String: String?] = [:]) async throws -> T {
        try await get(path, query: query).0
    }

    @discardableResult
    func send<T: Decodable>(_ method: String, _ path: String, body: (any Encodable)? = nil, auth: Bool = true) async throws -> T {
        let data = try await raw(method, path, query: [:], body: body.map { try encoder.encode(AnyEncodable($0)) }, auth: auth)
        return try decoder.decode(T.self, from: data)
    }

    func post(_ path: String, body: (any Encodable)? = nil) async throws {
        _ = try await raw("POST", path, query: [:], body: body.map { try encoder.encode(AnyEncodable($0)) }, auth: true)
    }

    private func raw(_ method: String, _ path: String, query: [String: String?], body: Data?, auth: Bool) async throws -> Data {
        guard let base = baseURL() else { throw APIError.notPaired }
        if auth && token == nil { throw APIError.notPaired }
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        let items = query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        if !items.isEmpty { comps.queryItems = items }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        if auth, let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch let e as URLError where e.code == .cancelled || e.code == .serverCertificateUntrusted || e.code == .secureConnectionFailed {
            if pinning.lastSeen != nil && pinning.lastSeen != pinnedFingerprint { throw APIError.untrustedCertificate(pinning.lastSeen) }
            throw APIError.offline(e.localizedDescription)
        }
        catch { throw APIError.offline(error.localizedDescription) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: code)
            throw APIError.http(code, msg)
        }
        return data.isEmpty ? Data("{}".utf8) : data
    }

    func webSocketRequest() -> URLRequest? {
        guard let base = baseURL(scheme: "wss"), let token else { return nil }
        var req = URLRequest(url: base.appendingPathComponent("api/live"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return req
    }
}

struct Empty: Codable {}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ v: any Encodable) { value = v }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

// MARK: - Offline cache

/// Last successful response per endpoint, kept in Caches so the app stays usable when HQ is offline.
enum OfflineCache {
    private static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("hq-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static func file(_ key: String) -> URL {
        let h = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(h + ".json")
    }
    static func store(_ data: Data, for key: String) { try? data.write(to: file(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    static func load(for key: String) -> Data? { try? Data(contentsOf: file(key)) }
    static func clear() { try? FileManager.default.removeItem(at: dir) }
}
