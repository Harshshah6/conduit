import CryptoKit
import Foundation
import Security

public enum PairingCryptoError: Error, LocalizedError {
    case invitationExpired
    case invalidURI
    case invalidNonce
    case invalidSignature
    case invalidCertificate

    public var errorDescription: String? {
        switch self {
        case .invitationExpired: return "QR pairing invitation has expired."
        case .invalidURI: return "Invalid Conduit pairing URI."
        case .invalidNonce: return "Pairing nonce mismatch or replay detected."
        case .invalidSignature: return "Peer pairing signature verification failed."
        case .invalidCertificate: return "Peer certificate does not match claimed device ID."
        }
    }
}

public struct PairingInvitation: Equatable, Sendable {
    public let version: Int
    public let macFingerprintPrefix: String
    public let ephemeralPublicKeyBase64: String
    public let nonceBase64: String
    public let endpoints: [String] // host:port
    public let expiresAtEpochSec: Int64

    public func toURI() -> String {
        var components = URLComponents()
        components.scheme = "conduit"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: String(version)),
            URLQueryItem(name: "fp", value: macFingerprintPrefix),
            URLQueryItem(name: "epk", value: ephemeralPublicKeyBase64),
            URLQueryItem(name: "n", value: nonceBase64),
            URLQueryItem(name: "addrs", value: endpoints.joined(separator: ",")),
            URLQueryItem(name: "exp", value: String(expiresAtEpochSec))
        ]
        return components.string ?? ""
    }

    public static func parse(uri: String) throws -> PairingInvitation {
        guard let components = URLComponents(string: uri),
              components.scheme == "conduit",
              components.host == "pair",
              let items = components.queryItems else {
            throw PairingCryptoError.invalidURI
        }

        let map = Dictionary(items.compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { first, _ in first })

        guard let vStr = map["v"], let version = Int(vStr),
              let fp = map["fp"],
              let epk = map["epk"],
              let nonce = map["n"],
              let addrs = map["addrs"],
              let expStr = map["exp"], let exp = Int64(expStr) else {
            throw PairingCryptoError.invalidURI
        }

        return PairingInvitation(
            version: version,
            macFingerprintPrefix: fp,
            ephemeralPublicKeyBase64: epk,
            nonceBase64: nonce,
            endpoints: addrs.split(separator: ",").map(String.init),
            expiresAtEpochSec: exp
        )
    }
}

/// Implements X25519 ephemeral pairing + HKDF 6-digit SAS derivation + ECDSA P-256 transcript signing.
public final class EphemeralPairingSession: @unchecked Sendable {
    public let macEphemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey
    public let nonce: Data
    public let invitation: PairingInvitation
    private var consumed = false

    public init(
        macIdentity: DeviceIdentity,
        endpoints: [String],
        ttlSeconds: TimeInterval = 90
    ) {
        let eph = Curve25519.KeyAgreement.PrivateKey()
        var nonceBytes = Data(count: 16)
        _ = nonceBytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }

        self.macEphemeralPrivateKey = eph
        self.nonce = nonceBytes
        self.invitation = PairingInvitation(
            version: 1,
            macFingerprintPrefix: String(macIdentity.deviceId.prefix(32)),
            ephemeralPublicKeyBase64: eph.publicKey.rawRepresentation.base64URLEncodedString(),
            nonceBase64: nonceBytes.base64URLEncodedString(),
            endpoints: endpoints,
            expiresAtEpochSec: Int64(Date().addingTimeInterval(ttlSeconds).timeIntervalSince1970)
        )
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        Int64(now.timeIntervalSince1970) > invitation.expiresAtEpochSec
    }

    /// Validates an incoming `pair.request` from Android and derives the 6-digit SAS verification code.
    public func verifyAndDeriveSAS(
        request: PairRequestPayload,
        now: Date = Date()
    ) throws -> (sasCode: String, peerCertificateDER: Data) {
        guard !isExpired(at: now) else {
            throw PairingCryptoError.invitationExpired
        }
        guard !consumed,
              let reqNonce = Data(base64OrBase64URLEncoded: request.nonceBase64),
              reqNonce == nonce else {
            throw PairingCryptoError.invalidNonce
        }
        consumed = true

        guard let certDER = Data(base64Encoded: request.certificateDerBase64),
              let secCert = SecCertificateCreateWithData(nil, certDER as CFData),
              let spkiHex = X509CertificateBuilder.spkiFingerprintHex(for: secCert),
              spkiHex == request.deviceId,
              let secPubKey = SecCertificateCopyKey(secCert),
              let x963 = SecKeyCopyExternalRepresentation(secPubKey, nil) as Data?,
              let peerSigningPub = try? P256.Signing.PublicKey(x963Representation: x963) else {
            throw PairingCryptoError.invalidCertificate
        }

        guard let peerEphBytes = Data(base64OrBase64URLEncoded: request.ephemeralPublicKeyBase64),
              let peerEphPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerEphBytes) else {
            throw PairingCryptoError.invalidURI
        }

        // Verify signature over transcript: nonce || macEphemeralPub || peerEphemeralPub
        let transcript = nonce + macEphemeralPrivateKey.publicKey.rawRepresentation + peerEphPub.rawRepresentation
        guard let sigData = Data(base64Encoded: request.signatureBase64) else {
            throw PairingCryptoError.invalidSignature
        }

        let isValidSig: Bool
        if let rawSig = try? P256.Signing.ECDSASignature(rawRepresentation: sigData) {
            isValidSig = peerSigningPub.isValidSignature(rawSig, for: transcript)
        } else if let derSig = try? P256.Signing.ECDSASignature(derRepresentation: sigData) {
            isValidSig = peerSigningPub.isValidSignature(derSig, for: transcript)
        } else {
            isValidSig = false
        }

        guard isValidSig else {
            throw PairingCryptoError.invalidSignature
        }

        let sharedSecret = try macEphemeralPrivateKey.sharedSecretFromKeyAgreement(with: peerEphPub)
        let sas = Self.deriveSixDigitSAS(sharedSecret: sharedSecret, nonce: nonce)
        return (sas, certDER)
    }

    public func makePairAccept(
        macIdentity: DeviceIdentity,
        macName: String,
        peerEphemeralPublicKeyBase64: String
    ) throws -> PairAcceptPayload {
        guard let peerEphBytes = Data(base64OrBase64URLEncoded: peerEphemeralPublicKeyBase64) else {
            throw PairingCryptoError.invalidURI
        }
        let transcript = nonce + macEphemeralPrivateKey.publicKey.rawRepresentation + peerEphBytes
        let sig = try macIdentity.privateKey.signature(for: transcript)
        return PairAcceptPayload(
            deviceId: macIdentity.deviceId,
            deviceName: macName,
            certificateDerBase64: macIdentity.certificateDER.base64EncodedString(),
            signatureBase64: sig.derRepresentation.base64EncodedString()
        )
    }

    public static func deriveSixDigitSAS(sharedSecret: SharedSecret, nonce: Data) -> String {
        let derived = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: nonce,
            sharedInfo: Data("conduit-pair-v1".utf8),
            outputByteCount: 4
        )
        let bytes = derived.withUnsafeBytes { Array($0) }
        let value = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        return String(format: "%06d", value % 1_000_000)
    }
}

public extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64OrBase64URLEncoded string: String) {
        var normalized = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder > 0 {
            normalized.append(String(repeating: "=", count: 4 - remainder))
        }
        self.init(base64Encoded: normalized)
    }
}
