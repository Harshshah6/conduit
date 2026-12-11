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

/// Production identity store backed by macOS Keychain so `SecIdentity` is natively resolved by `Network.framework`.
public final class KeychainDeviceIdentityStore: DeviceIdentityStore, @unchecked Sendable {
    private let service = "local.conduit.device-identity.v2"
    private let account = "primary-p256-x963"
    private let certAccount = "primary-x509-der"
    private let keyTag = Data("local.conduit.identity.key.v2".utf8)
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
            ensureIdentityRegisteredInKeychain(fallback, label: deviceName)
            return fallback
        }

        // Generate a permanent Keychain ECDSA P-256 key when possible so Keychain binds SecKey + SecCertificate into SecIdentity.
        let newKey: P256.Signing.PrivateKey
        if let permanentKey = generatePermanentKeychainP256Key(label: "Conduit Device Key (\(deviceName))"),
           let x963 = SecKeyCopyExternalRepresentation(permanentKey, nil) as Data?,
           let cryptoKey = try? P256.Signing.PrivateKey(x963Representation: x963) {
            newKey = cryptoKey
        } else {
            newKey = P256.Signing.PrivateKey()
        }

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

    private func generatePermanentKeychainP256Key(label: String) -> SecKey? {
        // Clean any stale key with the same application tag first.
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: keyTag
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrLabel as String: label,
                kSecAttrIsExtractable as String: true
            ]
        ]
        var error: Unmanaged<CFError>?
        return SecKeyCreateRandomKey(attributes as CFDictionary, &error)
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
        if resolveSecIdentity(for: identity) != nil {
            return
        }

        // Ensure certificate is added to login Keychain with matching public key hash.
        if let secCert = identity.makeSecCertificate() {
            let certAttrs: [String: Any] = [
                kSecClass as String: kSecClassCertificate,
                kSecValueRef as String: secCert,
                kSecAttrLabel as String: "Conduit Device Cert (\(label))"
            ]
            _ = SecItemAdd(certAttrs as CFDictionary, nil)
        }

        if resolveSecIdentity(for: identity) != nil {
            return
        }

        // If the private key wasn't already permanent in Keychain, import it with matching application label (SHA-1 of X963 pubkey).
        if let secKey = identity.makeSecPrivateKey() {
            let pubHash = Data(Insecure.SHA1.hash(data: identity.privateKey.publicKey.x963Representation))
            let keyAttrs: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecValueRef as String: secKey,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrApplicationLabel as String: pubHash,
                kSecAttrIsPermanent as String: true,
                kSecAttrLabel as String: "Conduit Device Key (\(label))"
            ]
            _ = SecItemAdd(keyAttrs as CFDictionary, nil)
        }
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
