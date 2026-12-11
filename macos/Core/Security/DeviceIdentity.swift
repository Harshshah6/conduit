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
}

public protocol DeviceIdentityStore: Sendable {
    func loadOrCreateIdentity(deviceName: String) throws -> DeviceIdentity
}

/// Production identity store using an app-private Keychain (`conduit_v6.keychain-db` with 0600 local unlock)
/// populated via `SecItemImport(..., accessRef)` so `applications: <null>` holds across ad-hoc/dev rebuilds.
public final class KeychainDeviceIdentityStore: DeviceIdentityStore, @unchecked Sendable {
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
            ensureKeyAndCertInAppKeychain(keychain: keychain, identity: existing, label: deviceName)
            return existing
        }

        let cryptoKey = P256.Signing.PrivateKey()
        let certDER = try X509CertificateBuilder.createSelfSignedCertificateDER(
            privateKey: cryptoKey,
            commonName: "Conduit-\(X509CertificateBuilder.spkiFingerprintHex(for: cryptoKey.publicKey).prefix(12))"
        )
        let identity = DeviceIdentity(privateKey: cryptoKey, certificateDER: certDER)
        try saveToDisk(identity)
        ensureKeyAndCertInAppKeychain(keychain: keychain, identity: identity, label: deviceName)
        return identity
    }

    /// Resolves a `SecIdentity` from the app-private Keychain for TLS 1.3 client/server authentication.
    public func resolveSecIdentity(for identity: DeviceIdentity) -> SecIdentity? {
        guard let keychain = try? openOrCreateAppKeychain(),
              let secCert = identity.makeSecCertificate() else {
            return nil
        }

        // Ensure keychain stays unlocked before every TLS handshake.
        unlockAppKeychain(keychain)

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
        let kcURL = storageDirectory.appendingPathComponent("conduit_v6.keychain-db")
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
            unlock(kc, passwordData: pwData)
            disableKeychainTimeout(at: kcURL.path)
            cachedKeychain = kc
            return kc
        }

        throw NSError(domain: "ConduitIdentity", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unable to open app Keychain"])
    }

    private func unlockAppKeychain(_ keychain: SecKeychain) {
        let secretURL = storageDirectory.appendingPathComponent(".kc_secret")
        if let pw = try? String(contentsOf: secretURL, encoding: .utf8), !pw.isEmpty {
            unlock(keychain, passwordData: Data(pw.utf8))
        }
    }

    private func unlock(_ keychain: SecKeychain, passwordData: Data) {
        _ = passwordData.withUnsafeBytes { raw in
            SecKeychainUnlock(keychain, UInt32(passwordData.count), raw.baseAddress, true)
        }
    }

    private func disableKeychainTimeout(at path: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["set-keychain-settings", path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }

    private func ensureKeyAndCertInAppKeychain(keychain: SecKeychain, identity: DeviceIdentity, label: String) {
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

        let sec1 = buildSEC1ECPrivateKeyDER(identity.privateKey)
        var format = SecExternalFormat.formatOpenSSL
        var itemType = SecExternalItemType.itemTypePrivateKey
        var params = SecItemImportExportKeyParameters()
        params.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
        if let access {
            params.accessRef = Unmanaged.passUnretained(access)
        }
        var importedItems: CFArray?
        _ = SecItemImport(sec1 as CFData, nil, &format, &itemType, [], &params, keychain, &importedItems)
    }

    /// Encodes a CryptoKit P-256 private key into SEC1 ECPrivateKey DER (`RFC 5915`) for `SecItemImport(.formatOpenSSL)`.
    private func buildSEC1ECPrivateKeyDER(_ key: P256.Signing.PrivateKey) -> Data {
        let priv = key.rawRepresentation // 32 bytes
        let pub = key.publicKey.x963Representation // 65 bytes
        let ver = Data([0x02, 0x01, 0x01])
        let privOctet = Data([0x04, UInt8(priv.count)]) + priv
        let oid = Data([0xA0, 0x0A, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07])
        let pubBit = Data([0xA1, UInt8(pub.count + 3), 0x03, UInt8(pub.count + 1), 0x00]) + pub
        let body = ver + privOctet + oid + pubBit
        return Data([0x30, UInt8(body.count)]) + body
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
