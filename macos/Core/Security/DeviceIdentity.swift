import CryptoKit
import Foundation
import Security

/// Persistent local device cryptographic identity (ECDSA P-256 + self-signed X.509 cert).
public struct DeviceIdentity: Sendable {
    public let privateKey: P256.Signing.PrivateKey
    public let certificateDER: Data
    public let deviceId: String

    public init(privateKey: P256.Signing.PrivateKey, certificateDER: Data) {
        self.privateKey = privateKey
        self.certificateDER = certificateDER
        self.deviceId = X509CertificateBuilder.spkiFingerprintHex(for: privateKey.publicKey)
    }

    public var shortFingerprint: String {
        String(deviceId.prefix(16))
    }

    public func makeSecCertificate() -> SecCertificate? {
        SecCertificateCreateWithData(nil, certificateDER as CFData)
    }

    public func makeSecPrivateKey() -> SecKey? {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256
        ]
        return SecKeyCreateWithData(privateKey.x963Representation as CFData, attributes as CFDictionary, nil)
    }
}

public protocol DeviceIdentityStore: Sendable {
    func loadOrCreateIdentity(deviceName: String) throws -> DeviceIdentity
}

/// Production identity store backed by macOS Keychain (falls back to Application Support file only if Keychain entitlement is missing in unsigned CLI runs).
public final class KeychainDeviceIdentityStore: DeviceIdentityStore, @unchecked Sendable {
    private let service = "local.conduit.device-identity"
    private let account = "primary-p256-x963"
    private let certAccount = "primary-x509-der"
    private let fallbackDirectory: URL

    public init(appSupportSubdirectory: String = "Conduit") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fallbackDirectory = base.appendingPathComponent(appSupportSubdirectory, isDirectory: true)
    }

    public func loadOrCreateIdentity(deviceName: String) throws -> DeviceIdentity {
        if let existing = try loadFromKeychain() {
            ensureIdentityRegisteredInKeychain(existing, label: deviceName)
            return existing
        }
        if let fallback = try loadFromFallbackFile() {
            return fallback
        }

        let newKey = P256.Signing.PrivateKey()
        let certDER = try X509CertificateBuilder.createSelfSignedCertificateDER(
            privateKey: newKey,
            commonName: "Conduit-\(X509CertificateBuilder.spkiFingerprintHex(for: newKey.publicKey).prefix(12))"
        )
        let identity = DeviceIdentity(privateKey: newKey, certificateDER: certDER)

        if !saveToKeychain(identity, label: deviceName) {
            try saveToFallbackFile(identity)
        }
        return identity
    }

    /// Resolves a `SecIdentity` from macOS Keychain for TLS 1.3 client/server authentication.
    public func resolveSecIdentity(for identity: DeviceIdentity) -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let identities = result as? [SecIdentity] else {
            return nil
        }

        for secIdentity in identities {
            var certRef: SecCertificate?
            if SecIdentityCopyCertificate(secIdentity, &certRef) == errSecSuccess,
               let cert = certRef,
               X509CertificateBuilder.spkiFingerprintHex(for: cert) == identity.deviceId {
                return secIdentity
            }
        }
        return nil
    }

    private func loadFromKeychain() throws -> DeviceIdentity? {
        guard let keyData = readGenericPassword(account: account),
              let certData = readGenericPassword(account: certAccount),
              let privateKey = try? P256.Signing.PrivateKey(x963Representation: keyData) else {
            return nil
        }
        return DeviceIdentity(privateKey: privateKey, certificateDER: certData)
    }

    private func saveToKeychain(_ identity: DeviceIdentity, label: String) -> Bool {
        let keySaved = writeGenericPassword(identity.privateKey.x963Representation, account: account)
        let certSaved = writeGenericPassword(identity.certificateDER, account: certAccount)
        if keySaved && certSaved {
            ensureIdentityRegisteredInKeychain(identity, label: label)
            return true
        }
        return false
    }

    private func ensureIdentityRegisteredInKeychain(_ identity: DeviceIdentity, label: String) {
        guard resolveSecIdentity(for: identity) == nil,
              let secKey = identity.makeSecPrivateKey(),
              let secCert = identity.makeSecCertificate() else {
            return
        }

        let keyAttrs: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: secKey,
            kSecAttrLabel as String: "Conduit Device Key (\(label))",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        _ = SecItemAdd(keyAttrs as CFDictionary, nil)

        let certAttrs: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: secCert,
            kSecAttrLabel as String: "Conduit Device Cert (\(label))"
        ]
        _ = SecItemAdd(certAttrs as CFDictionary, nil)
    }

    private func readGenericPassword(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private func writeGenericPassword(_ data: Data, account: String) -> Bool {
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    private func loadFromFallbackFile() throws -> DeviceIdentity? {
        let keyURL = fallbackDirectory.appendingPathComponent("identity.x963")
        let certURL = fallbackDirectory.appendingPathComponent("identity.der")
        guard FileManager.default.fileExists(atPath: keyURL.path),
              FileManager.default.fileExists(atPath: certURL.path) else {
            return nil
        }
        let keyData = try Data(contentsOf: keyURL)
        let certData = try Data(contentsOf: certURL)
        let privateKey = try P256.Signing.PrivateKey(x963Representation: keyData)
        return DeviceIdentity(privateKey: privateKey, certificateDER: certData)
    }

    private func saveToFallbackFile(_ identity: DeviceIdentity) throws {
        try FileManager.default.createDirectory(at: fallbackDirectory, withIntermediateDirectories: true)
        let keyURL = fallbackDirectory.appendingPathComponent("identity.x963")
        let certURL = fallbackDirectory.appendingPathComponent("identity.der")
        try identity.privateKey.x963Representation.write(to: keyURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        try identity.certificateDER.write(to: certURL, options: .atomic)
    }
}

/// In-memory identity store for unit & protocol tests.
public final class EphemeralDeviceIdentityStore: DeviceIdentityStore, @unchecked Sendable {
    private var cached: DeviceIdentity?
    private let lock = NSLock()

    public init() {}

    public func loadOrCreateIdentity(deviceName: String) throws -> DeviceIdentity {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let key = P256.Signing.PrivateKey()
        let cert = try X509CertificateBuilder.createSelfSignedCertificateDER(
            privateKey: key,
            commonName: deviceName
        )
        let identity = DeviceIdentity(privateKey: key, certificateDER: cert)
        cached = identity
        return identity
    }
}
