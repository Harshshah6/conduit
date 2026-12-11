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

/// Production identity store using an app-private Keychain (`conduit_v5.keychain-db` with 0600 local unlock)
/// and an explicit no-prompt ACL so ad-hoc/dev rebuilds sign TLS 1.3 handshakes without password dialogs.
public final class KeychainDeviceIdentityStore: DeviceIdentityStore, @unchecked Sendable {
    private let keyTag = Data("local.conduit.identity.key.v5".utf8)
    private let storageDirectory: URL
    private let lock = NSLock()
    private var cachedKeychain: SecKeychain?

    public init(appSupportSubdirectory: String = "Conduit") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.storageDirectory = base.appendingPathComponent(appSupportSubdirectory, isDirectory: true)
    }

    public func loadOrCreateIdentity(deviceName: String) throws -> DeviceIdentity {
        let keychain = try openOrCreateAppKeychain()

        if let existing = try loadFromDisk() {
            ensureKeyInAppKeychain(keychain: keychain, identity: existing, label: deviceName)
            return existing
        }

        let access = makeNoPromptAccess()
        var privateKeyAttrs: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: keyTag,
            kSecAttrLabel as String: "Conduit Device Key (\(deviceName))",
            kSecAttrIsExtractable as String: true
        ]
        if let access {
            privateKeyAttrs[kSecAttrAccess as String] = access
        }

        let genAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecUseKeychain as String: keychain,
            kSecPrivateKeyAttrs as String: privateKeyAttrs
        ]

        let cryptoKey: P256.Signing.PrivateKey
        var err: Unmanaged<CFError>?
        if let secKey = SecKeyCreateRandomKey(genAttrs as CFDictionary, &err),
           let x963 = SecKeyCopyExternalRepresentation(secKey, nil) as Data?,
           let parsed = try? P256.Signing.PrivateKey(x963Representation: x963) {
            cryptoKey = parsed
        } else {
            cryptoKey = P256.Signing.PrivateKey()
        }

        let certDER = try X509CertificateBuilder.createSelfSignedCertificateDER(
            privateKey: cryptoKey,
            commonName: "Conduit-\(X509CertificateBuilder.spkiFingerprintHex(for: cryptoKey.publicKey).prefix(12))"
        )
        let identity = DeviceIdentity(privateKey: cryptoKey, certificateDER: certDER)
        try saveToDisk(identity)
        ensureKeyInAppKeychain(keychain: keychain, identity: identity, label: deviceName)
        return identity
    }

    /// Resolves a `SecIdentity` from the app-private Keychain for TLS 1.3 client/server authentication.
    public func resolveSecIdentity(for identity: DeviceIdentity) -> SecIdentity? {
        guard let keychain = try? openOrCreateAppKeychain(),
              let secCert = identity.makeSecCertificate() else {
            return nil
        }

        var secIdentity: SecIdentity?
        let status = SecIdentityCreateWithCertificate(keychain, secCert, &secIdentity)
        if status == errSecSuccess, let secIdentity {
            return secIdentity
        }
        return nil
    }

    private func makeNoPromptAccess() -> SecAccess? {
        var access: SecAccess?
        guard SecAccessCreate("Conduit" as CFString, [] as CFArray, &access) == errSecSuccess,
              let access else {
            return nil
        }
        var aclList: CFArray?
        if SecAccessCopyACLList(access, &aclList) == errSecSuccess,
           let acls = aclList as? [SecACL] {
            for acl in acls {
                _ = SecACLSetContents(acl, nil, "Conduit" as CFString, SecKeychainPromptSelector())
            }
        }
        return access
    }

    private func openOrCreateAppKeychain() throws -> SecKeychain {
        lock.lock()
        defer { lock.unlock() }

        if let cachedKeychain {
            return cachedKeychain
        }

        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let kcURL = storageDirectory.appendingPathComponent("conduit_v5.keychain-db")
        let secretURL = storageDirectory.appendingPathComponent(".kc_secret")

        let password: String
        if FileManager.default.fileExists(atPath: secretURL.path),
           let existing = try? String(contentsOf: secretURL, encoding: .utf8),
           !existing.isEmpty {
            password = existing
        } else {
            var bytes = [UInt8](repeating: 0, count: 24)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            password = Data(bytes).base64EncodedString()
            try password.write(to: secretURL, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secretURL.path)
        }

        let pwData = Data(password.utf8)
        var kc: SecKeychain?
        if FileManager.default.fileExists(atPath: kcURL.path) {
            _ = SecKeychainOpen(kcURL.path, &kc)
        } else {
            _ = pwData.withUnsafeBytes { raw in
                SecKeychainCreate(kcURL.path, UInt32(pwData.count), raw.baseAddress, false, nil, &kc)
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kcURL.path)
        }

        if let kc {
            _ = pwData.withUnsafeBytes { raw in
                SecKeychainUnlock(kc, UInt32(pwData.count), raw.baseAddress, true)
            }
            cachedKeychain = kc
            return kc
        }

        throw NSError(domain: "ConduitIdentity", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unable to open app Keychain"])
    }

    private func ensureKeyInAppKeychain(keychain: SecKeychain, identity: DeviceIdentity, label: String) {
        if resolveSecIdentity(for: identity) != nil {
            return
        }

        let access = makeNoPromptAccess()

        if let secCert = identity.makeSecCertificate() {
            var certAttrs: [String: Any] = [
                kSecClass as String: kSecClassCertificate,
                kSecUseKeychain as String: keychain,
                kSecValueRef as String: secCert,
                kSecAttrLabel as String: "Conduit Device Cert (\(label))"
            ]
            if let access {
                certAttrs[kSecAttrAccess as String] = access
            }
            _ = SecItemAdd(certAttrs as CFDictionary, nil)
        }

        if let secKey = identity.makeSecPrivateKey() {
            let pubHash = Data(Insecure.SHA1.hash(data: identity.privateKey.publicKey.x963Representation))
            var keyAttrs: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecUseKeychain as String: keychain,
                kSecValueRef as String: secKey,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrApplicationLabel as String: pubHash,
                kSecAttrIsPermanent as String: true,
                kSecAttrLabel as String: "Conduit Device Key (\(label))"
            ]
            if let access {
                keyAttrs[kSecAttrAccess as String] = access
            }
            _ = SecItemAdd(keyAttrs as CFDictionary, nil)
        }
    }

    private func loadFromDisk() throws -> DeviceIdentity? {
        let keyURL = storageDirectory.appendingPathComponent("identity_v5.x963")
        let certURL = storageDirectory.appendingPathComponent("identity_v5.der")
        guard FileManager.default.fileExists(atPath: keyURL.path),
              FileManager.default.fileExists(atPath: certURL.path) else {
            return nil
        }
        let keyData = try Data(contentsOf: keyURL)
        let certData = try Data(contentsOf: certURL)
        let privateKey = try P256.Signing.PrivateKey(x963Representation: keyData)
        return DeviceIdentity(privateKey: privateKey, certificateDER: certData)
    }

    private func saveToDisk(_ identity: DeviceIdentity) throws {
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        let keyURL = storageDirectory.appendingPathComponent("identity_v5.x963")
        let certURL = storageDirectory.appendingPathComponent("identity_v5.der")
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
