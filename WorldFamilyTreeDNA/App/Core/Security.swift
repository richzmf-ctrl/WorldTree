import Foundation
import Security
import CryptoKit
import LocalAuthentication

/// Keychain storage (this device only, available after first unlock so background research can read API keys).
enum Keychain {
    static let naraKey = "nara.apiKey"
    static let vaultKey = "vault.key"
    static let service = "com.zmftechnologies.worldfamilytreedna"

    static func set(_ data: Data, for account: String) {
        delete(account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: data,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func data(for account: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func setString(_ s: String?, for account: String) {
        if let s, !s.isEmpty { set(Data(s.utf8), for: account) } else { delete(account) }
    }

    static func string(for account: String) -> String? { data(for: account).map { String(decoding: $0, as: UTF8.self) } }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

/// AES-GCM encryption for vault documents and raw DNA genotype files.
enum VaultCrypto {
    static func key() -> SymmetricKey {
        if let d = Keychain.data(for: Keychain.vaultKey), d.count == 32 { return SymmetricKey(data: d) }
        let k = SymmetricKey(size: .bits256)
        Keychain.set(k.withUnsafeBytes { Data($0) }, for: Keychain.vaultKey)
        return k
    }

    static func encrypt(_ data: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key()).combined else { throw CocoaError(.coderInvalidValue) }
        return combined
    }

    static func decrypt(_ data: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key())
    }

    /// Encrypts and writes a file with complete Data Protection. Returns the stored file name.
    static func store(_ data: Data, in dir: URL, ext: String = "bin") throws -> String {
        let name = UUID().uuidString + "." + ext
        try encrypt(data).write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
        return name
    }

    static func load(_ name: String, in dir: URL) throws -> Data {
        try decrypt(Data(contentsOf: dir.appendingPathComponent(name)))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Face ID / passcode lock.
enum Biometrics {
    static var kindLabel: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    static var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    static func authenticate(reason: String) async -> Bool {
        let ctx = LAContext()
        do { return try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) } catch { return false }
    }
}
